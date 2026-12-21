-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9090_v2_fx_reference_feed.sql -- BR V2.2 CR-10 (BR-ACC-7): the Bank of Canada daily reference rates; AT-BR-S38.
-- docs/v2/CR10_FX_Reference_Feed.md.
--   The Worker downloads the Bank of Canada Valet daily exchange rates on its backstop tick (apps/worker/src/dispatch.js,
--   fxFeedTick): at most one download per backstop tick, only when this database says one is due. The Worker never parses
--   or judges the response: it hands the HTTP status and the body text to bnx.wrk_record_fx_feed, which validates it and
--   records it all-or-nothing. Bank of Canada rates are "1 unit of the foreign currency converted into Canadian dollars",
--   so every quote is <currency> -> CAD; a pair without CAD is derived through CAD when it is read.
--   NEW bnx.fx_feed_series (class M, seeded): the currencies the Bank of Canada publishes in FX_RATES_DAILY that exist in
--       bnx.currency, with their Valet series name FX<ccy>CAD.
--   NEW bnx.fx_feed_run (class F, append-only): one row per download attempt: the expected publication date, the series
--       and window asked for, the outcome RECORDED, NO_NEW_DATA or FAILED with a reason code, counts, the date the window is
--       covered to, and the ledger version of the quotes it recorded. Only a run that was not FAILED covers its window.
--   MODIFY bnx.fx_quote: recorded_by may be null only for a quote of the download (evidence_ref names its fx_feed_run);
--       every other quote keeps its recording member.
--   NEW bnx.fx_feed_expected_date(now): the newest Bank of Canada business date whose rates should be published by now
--       (Monday to Friday, from 17:00 America/Toronto; holidays are not known in advance and simply return no data).
--   NEW bnx.fx_feed_plan(now) (internal): per currency in use (accounts and the reporting currency, without CAD): supported
--       or not, the date its rates are needed from (seven days before its earliest journal, never before 2017-01-03, the
--       first date of FX_RATES_DAILY; ten days before the expected date when it has no journal) and the window covered.
--   NEW bnx.wrk_fx_feed_due(p) (bnx_worker): {due, reason, request {series, start_date, end_date, expected_date}, unsupported}.
--       Forward gaps first (all series behind the expected date, one window), then one backward gap (one series, up to 366
--       days). Raises one Owner notice per unsupported currency (FX_FEED_UNSUPPORTED).
--   NEW bnx.wrk_record_fx_feed(p) (bnx_worker): validates the request and the Valet JSON and records one REFERENCE quote per
--       series and date (source "BoC Valet", evidence_ref {fx_feed_run, series}); an unchanged rate already recorded is not
--       recorded again, a changed one is recorded as a revision. Anything wrong records no quote at all and a FAILED run with
--       its reason (HTTP_STATUS, FETCH_FAILED, BODY_TOO_LARGE, NOT_JSON, NO_OBSERVATIONS, DATE_INVALID, DATE_OUTSIDE_REQUEST
--       (the request never ends after today, so a future date is outside it), DATE_DUPLICATE, VALUE_INVALID, VALUE_IMPLAUSIBLE, REQUEST_INVALID). The third FAILED run for one
--       expected date with no successful run since raises one Owner notice FX_FEED_FAILED for that date. A run that finds no
--       rate for the expected date within 24 hours of its publication time covers its window only to the day before, so a
--       delayed publication is fetched again on a later tick (a holiday is then covered the next day).
--   NEW bnx.fx_reference_leg / bnx.fx_reference_cross (internal): the reference rate of a pair without CAD derived through CAD
--       from the newest reference quote of each leg on or before the date: rate = (base->CAD) / (quote->CAD) at 10 decimals,
--       HALF_EVEN; rate date = the older leg's date; STALE when that is more than 7 days old or a leg is STALE; source names
--       both legs; cross_via CAD.
--   MODIFY bnx.fx_rate_at (9012) and bnx.fx_basis_at (9067): the reference step tries the derived cross after the direct and
--       inverse pair (marked "-- 9090"); settlement, override, tax and MISSING handling unchanged.
--   MODIFY bnx.snapshot_status_reasons (9075): FX_CHANGED only for a quote or an override dated on or before the saved
--       report's as-of date (a rate dated later cannot change it), so the daily download does not mark every saved report stale.
--   MODIFY bnx.oplog_line: source_kind FX_FEED; one operating-log line per download run (BR-BKP-4, S-33).
--   bnx.clean_start_class: fx_feed_series KEEP (reference seed), fx_feed_run CLEAR (it describes the cleared quotes).
-- Expand-only. No catalog change (Worker-only functions).
set role bnx_definer;

-- ---------- series published by the Bank of Canada (FX_RATES_DAILY, checked 2026-12-21) ----------
create table bnx.fx_feed_series(
  currency char(3) primary key references bnx.currency,
  series text not null unique check (series ~ '^FX[A-Z]{3}CAD$' and series = 'FX' || currency || 'CAD'),
  active boolean not null default true);
insert into bnx.table_class values ('fx_feed_series', 'M');
insert into bnx.migration_seeded_table(table_name, seeded_by, note)
values ('bnx.fx_feed_series', '9090', 'Bank of Canada FX_RATES_DAILY series (CR-10)');
insert into bnx.fx_feed_series(currency, series)
select c.code, 'FX' || c.code || 'CAD' from bnx.currency c
 where c.code in ('AUD','BRL','CNY','EUR','HKD','INR','IDR','JPY','MYR','MXN','NZD','NOK','PEN','PLN','SGD','ZAR','KRW','SEK',
                  'CHF','TWD','THB','TRY','GBP','USD');

-- ---------- download runs ----------
create table bnx.fx_feed_run(
  run_id uuid primary key,
  at timestamptz not null,
  expected_date date not null,
  series text[] not null check (cardinality(series) between 1 and 30),
  start_date date not null, end_date date not null check (end_date >= start_date and end_date - start_date <= 366),
  outcome text not null check (outcome in ('RECORDED','NO_NEW_DATA','FAILED')),
  reason text check (reason is null or reason ~ '^[A-Z_]{1,40}$'),
  http_status int check (http_status is null or http_status between 100 and 599),
  observations int not null default 0, recorded int not null default 0, revised int not null default 0,
  latest_date date, covered_to date, recorded_version bigint,
  recorded_at timestamptz not null default now(),
  check ((outcome = 'FAILED') = (reason is not null)),
  check ((outcome = 'FAILED') = (covered_to is null)),
  check (covered_to is null or covered_to between start_date - 1 and end_date),
  check ((recorded > 0) = (recorded_version is not null)),
  check (outcome <> 'RECORDED' or recorded > 0), check (outcome <> 'NO_NEW_DATA' or recorded = 0));
create index fx_feed_run_at on bnx.fx_feed_run(at);
create trigger t_append_only before update or delete on bnx.fx_feed_run for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('fx_feed_run', 'F');

insert into bnx.clean_start_class(table_name, disposition, business, reason) values
  ('bnx.fx_feed_series', 'KEEP', false, 'reference seed: Bank of Canada series'),
  ('bnx.fx_feed_run', 'CLEAR', true, 'download records of the cleared reference quotes');

-- ---------- MODIFY bnx.fx_quote: a downloaded quote names its run instead of a member ----------
alter table bnx.fx_quote alter column recorded_by drop not null;
alter table bnx.fx_quote add constraint fx_quote_recorded_by_v2 check (recorded_by is not null
  or (quality = 'REFERENCE' and source = 'BoC Valet' and evidence_ref ? 'fx_feed_run')) not valid;
alter table bnx.fx_quote validate constraint fx_quote_recorded_by_v2;

-- ---------- MODIFY bnx.oplog_line (9087): one line per download run ----------
do $$
declare old text;
begin
  old := bnx.check_constraint_of('bnx.oplog_line'::regclass, 'source_kind');
  alter table bnx.oplog_line add constraint oplog_line_source_kind_v2 check (source_kind in ('BACKUP','RESTORE_DRILL','FX_FEED')) not valid;
  alter table bnx.oplog_line validate constraint oplog_line_source_kind_v2;
  execute format('alter table bnx.oplog_line drop constraint %I', old);
end $$;

create function bnx.trg_oplog_fx_feed_run() returns trigger
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if bnx.restore_mode() then return new; end if;
  perform bnx.oplog_add('FX_FEED', new.run_id, new.at, new.outcome,
    concat_ws('; ', 'Bank of Canada ' || array_to_string(new.series, ','), new.start_date || '..' || new.end_date,
              'recorded ' || new.recorded, case when new.revised > 0 then 'revised ' || new.revised end,
              case when new.latest_date is not null then 'latest ' || new.latest_date end,
              case when new.outcome = 'FAILED' then 'reason ' || bnx.oplog_code(new.reason) end));
  return new;
end $$;
create trigger t_oplog after insert on bnx.fx_feed_run for each row execute function bnx.trg_oplog_fx_feed_run();

-- ---------- schedule ----------
-- the newest business date whose rates should be out by p_now: Bank of Canada publishes "once each business day by 16:30 ET";
-- 17:00 America/Toronto leaves a margin. Weekends are skipped; holidays are not known in advance.
create function bnx.fx_feed_expected_date(p_now timestamptz) returns date
language sql stable set search_path = pg_catalog, pg_temp as $$
  select max(d)::date from generate_series(((p_now at time zone 'America/Toronto')::date - 7)::timestamp,
                                           (p_now at time zone 'America/Toronto')::date::timestamp, interval '1 day') g(d)
   where extract(isodow from d) < 6
     and (d::date < (p_now at time zone 'America/Toronto')::date or (p_now at time zone 'America/Toronto')::time >= time '17:00')
$$;

-- per currency in use: support, the date needed from, and the window covered by successful runs
create function bnx.fx_feed_plan(p_now timestamptz) returns table(currency char(3), series text, need_from date, covered_from date, covered_to date)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with used as (
    select ac.currency c from bnx.account_currency ac
    union select f.reporting_currency from (select reporting_currency from bnx.financial_policy order by version desc limit 1) f),
  first_ as (
    select la.currency c, min(je.transaction_date) d from bnx.journal_entry je join bnx.journal_line jl on jl.journal_id = je.id
      join bnx.ledger_account la on la.id = jl.ledger_account_id group by la.currency)
  select u.c::char(3), s.series,
         case when s.series is null then null
              else greatest(date '2017-01-03', coalesce(fi.d - 7, bnx.fx_feed_expected_date(p_now) - 10)) end,
         (select min(r.start_date) from bnx.fx_feed_run r where r.outcome <> 'FAILED' and s.series = any(r.series)),
         (select max(r.covered_to) from bnx.fx_feed_run r where r.outcome <> 'FAILED' and s.series = any(r.series))
    from used u left join bnx.fx_feed_series s on s.currency = u.c and s.active left join first_ fi on fi.c = u.c
   where u.c <> 'CAD'
$$;

create function bnx.wrk_fx_feed_due(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare at_ timestamptz; exp_ date; unsup text[]; fwd record; bwd record; c text;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  if jsonb_typeof(p) is distinct from 'object' or exists (select 1 from jsonb_object_keys(p) k where k <> 'now') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'fx feed due'); end if;
  begin at_ := coalesce((p->>'now')::timestamptz, now()); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'now'); end;
  exp_ := bnx.fx_feed_expected_date(at_);
  select coalesce(array_agg(x.currency::text order by x.currency), '{}') into unsup from bnx.fx_feed_plan(at_) x where x.series is null;
  foreach c in array unsup loop
    perform bnx.notify('EXCEPTION', 'FX_FEED_UNSUPPORTED:' || c, true, jsonb_build_object('kind', 'FX_FEED_UNSUPPORTED', 'record_key', c));
  end loop;
  -- forward: every series not covered to the expected date, from the oldest of their next dates (a new series: 10 days back)
  select array_agg(x.series order by x.series) s,
         min(case when x.covered_to is null then exp_ - 10 else x.covered_to + 1 end) d
    into fwd from bnx.fx_feed_plan(at_) x
   where x.series is not null and (x.covered_to is null or x.covered_to < exp_);
  if fwd.s is not null then
    fwd.d := greatest(fwd.d, date '2017-01-03');
    return jsonb_build_object('due', true, 'reason', 'FORWARD', 'unsupported', to_jsonb(unsup), 'request', jsonb_build_object(
      'series', to_jsonb(fwd.s), 'start_date', fwd.d, 'end_date', least(exp_, fwd.d + 366), 'expected_date', exp_));
  end if;
  -- backward: the series with the oldest uncovered need, one window of at most 366 days ending the day before its coverage
  select x.series s, x.need_from n, x.covered_from f into bwd from bnx.fx_feed_plan(at_) x
   where x.series is not null and x.covered_from > x.need_from order by x.need_from, x.series limit 1;
  if bwd.s is not null then
    return jsonb_build_object('due', true, 'reason', 'BACKFILL', 'unsupported', to_jsonb(unsup), 'request', jsonb_build_object(
      'series', jsonb_build_array(bwd.s), 'start_date', greatest(bwd.n, bwd.f - 367), 'end_date', bwd.f - 1, 'expected_date', exp_));
  end if;
  return jsonb_build_object('due', false, 'unsupported', to_jsonb(unsup), 'expected_date', exp_,
    'reason', case when not exists (select 1 from bnx.fx_feed_plan(at_)) then 'NO_FOREIGN_CURRENCY'
                   when not exists (select 1 from bnx.fx_feed_plan(at_) x where x.series is not null) then 'NO_SUPPORTED_CURRENCY'
                   else 'UP_TO_DATE' end);
end $$;

-- ---------- record one download ----------
create function bnx.wrk_record_fx_feed(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare at_ timestamptz; rq jsonb := p->'request'; ser text[]; d0 date; d1 date; exp_ date; today_et date; st int; body jsonb;
        run uuid := gen_random_uuid(); reason text; o jsonb; d date; k text; vt text; r numeric; seen date[] := '{}';
        rows_ jsonb := '[]'; n_obs int := 0; n_rec int := 0; n_rev int := 0; latest date; cov date; v bigint; prev numeric; x record;
        fails int; alerted boolean := false;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  if jsonb_typeof(p) is distinct from 'object' or exists (select 1 from jsonb_object_keys(p) k2 where k2 not in ('now','request','http_status','body','error'))
     or jsonb_typeof(rq) is distinct from 'object' or jsonb_typeof(rq->'series') is distinct from 'array' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'fx feed record'); end if;
  begin
    at_ := coalesce((p->>'now')::timestamptz, now());
    select array_agg(e order by e) into ser from jsonb_array_elements_text(rq->'series') e;
    d0 := (rq->>'start_date')::date; d1 := (rq->>'end_date')::date; exp_ := (rq->>'expected_date')::date;
    st := (p->>'http_status')::int;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'fx feed record');
  end;
  today_et := (at_ at time zone 'America/Toronto')::date;
  -- the request itself (a Worker defect, never the Bank's): refused, nothing recorded
  if ser is null or cardinality(ser) <> (select count(distinct e) from unnest(ser) e) or cardinality(ser) > 30
     or exists (select 1 from unnest(ser) e where not exists (select 1 from bnx.fx_feed_series s where s.series = e and s.active))
     or d0 is null or d1 is null or exp_ is null or d1 < d0 or d1 - d0 > 366 or d0 < date '2017-01-03' or d1 > today_et
     or exp_ <> bnx.fx_feed_expected_date(at_) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'REQUEST_INVALID'); end if;
  if p ? 'error' then
    reason := case when p->>'error' in ('FETCH_FAILED','TIMEOUT','BODY_TOO_LARGE') then p->>'error' else 'FETCH_FAILED' end;
  elsif st is null or st <> 200 then
    reason := 'HTTP_STATUS';
  elsif jsonb_typeof(p->'body') is distinct from 'string' then
    reason := 'NOT_JSON';
  elsif length(p->>'body') > 2000000 then
    reason := 'BODY_TOO_LARGE';
  else
    begin body := (p->>'body')::jsonb; exception when others then reason := 'NOT_JSON'; end;
  end if;
  if reason is null and (jsonb_typeof(body) is distinct from 'object' or jsonb_typeof(body->'observations') is distinct from 'array') then
    reason := 'NO_OBSERVATIONS';
  end if;
  if reason is null then
    <<obs>>
    for o in select e from jsonb_array_elements(body->'observations') e loop
      if jsonb_typeof(o) <> 'object' or jsonb_typeof(o->'d') is distinct from 'string' or o->>'d' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        reason := 'DATE_INVALID'; exit obs; end if;
      begin d := (o->>'d')::date; exception when others then reason := 'DATE_INVALID'; exit obs; end;
      if d < d0 or d > d1 then reason := 'DATE_OUTSIDE_REQUEST'; exit obs; end if;
      if d = any(seen) then reason := 'DATE_DUPLICATE'; exit obs; end if;
      seen := seen || d;
      foreach k in array ser loop
        continue when not (o ? k) or o->k = '{}'::jsonb;                       -- no rate for this series on this date
        if jsonb_typeof(o->k) <> 'object' or jsonb_typeof(o->k->'v') is distinct from 'string' then reason := 'VALUE_INVALID'; exit obs; end if;
        vt := o->k->>'v';
        if vt !~ '^[0-9]{1,8}(\.[0-9]{1,10})?$' then reason := 'VALUE_INVALID'; exit obs; end if;
        r := vt::numeric;
        if r <= 0 then reason := 'VALUE_INVALID'; exit obs; end if;
        rows_ := rows_ || jsonb_build_object('series', k, 'currency', substr(k, 3, 3), 'd', d, 'rate', r);
      end loop;
    end loop;
  end if;
  -- plausibility: within each series and date order, against the previous rate (the request's own or the newest recorded
  -- within 31 days before): a rate below half or above twice that rate is refused (a corrupted or shifted value)
  if reason is null then
    for x in select (e->>'currency')::char(3) c, (e->>'d')::date d, (e->>'rate')::numeric r,
                    lag((e->>'rate')::numeric) over (partition by e->>'currency' order by (e->>'d')::date) pr
               from jsonb_array_elements(rows_) e loop
      prev := coalesce(x.pr, (select q.rate from bnx.fx_quote q where q.base = x.c and q.quote = 'CAD' and q.quality = 'REFERENCE'
                                and q.source = 'BoC Valet' and q.as_of < x.d and q.as_of >= x.d - 31
                              order by q.as_of desc, q.recorded_version desc limit 1));
      if prev is not null and (x.r < prev / 2 or x.r > prev * 2) then reason := 'VALUE_IMPLAUSIBLE'; exit; end if;
    end loop;
  end if;
  if reason is not null then
    insert into bnx.fx_feed_run(run_id, at, expected_date, series, start_date, end_date, outcome, reason, http_status)
    values (run, at_, exp_, ser, d0, d1, 'FAILED', reason, case when st between 100 and 599 then st end);
    select count(*) into fails from bnx.fx_feed_run f where f.expected_date = exp_ and f.outcome = 'FAILED'
       and f.at > coalesce((select max(g.at) from bnx.fx_feed_run g where g.outcome <> 'FAILED'), '-infinity');
    if fails >= 3 then
      alerted := bnx.notify('EXCEPTION', 'FX_FEED_FAILED:' || exp_, true,
        jsonb_build_object('kind', 'FX_FEED_FAILED', 'record_key', exp_::text, 'caveat', reason, 'count', fails)) is not null;
    end if;
    return jsonb_build_object('run_id', run, 'outcome', 'FAILED', 'reason', reason, 'failures_for_date', fails, 'alerted', alerted);
  end if;
  n_obs := jsonb_array_length(rows_);
  select max((e->>'d')::date) into latest from jsonb_array_elements(rows_) e;
  for x in select (e->>'currency')::char(3) c, (e->>'d')::date d, (e->>'rate')::numeric r, e->>'series' s
             from jsonb_array_elements(rows_) e order by 2, 1 loop
    select q.rate into prev from bnx.fx_quote q where q.base = x.c and q.quote = 'CAD' and q.as_of = x.d and q.quality = 'REFERENCE'
       and q.source = 'BoC Valet' order by q.recorded_version desc, q.id desc limit 1;
    continue when found and prev = x.r;
    if found then n_rev := n_rev + 1; end if;
    if v is null then v := bnx.next_version(); end if;
    insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, journal_id, recorded_by, recorded_version)
    values (gen_random_uuid(), x.c, 'CAD', x.r, x.d, 'BoC Valet', 'REFERENCE',
            jsonb_build_object('fx_feed_run', run, 'series', x.s), null, null, v);
    n_rec := n_rec + 1;
  end loop;
  -- a delayed publication: no rate for the expected date within 24 h of its publication time -> fetched again later
  cov := d1;
  if d1 = exp_ and not exp_ = any(seen)
     and at_ < ((exp_ + 1)::timestamp + time '17:00') at time zone 'America/Toronto' then
    cov := d1 - 1;
  end if;
  insert into bnx.fx_feed_run(run_id, at, expected_date, series, start_date, end_date, outcome, http_status, observations, recorded,
                              revised, latest_date, covered_to, recorded_version)
  values (run, at_, exp_, ser, d0, d1, case when n_rec > 0 then 'RECORDED' else 'NO_NEW_DATA' end, st, n_obs, n_rec, n_rev, latest, cov, v);
  return jsonb_build_object('run_id', run, 'outcome', case when n_rec > 0 then 'RECORDED' else 'NO_NEW_DATA' end, 'observations', n_obs,
    'recorded', n_rec, 'revised', n_rev, 'latest_date', latest, 'covered_to', cov, 'ledger_version', v);
end $$;

-- ---------- derived pairs through CAD ----------
-- the newest reference quote of one leg (direct or inverse) on or before the date at version v
create function bnx.fx_reference_leg(p_base char(3), p_quote char(3), p_date date, p_v bigint)
returns table(rate numeric, as_of date, quality text, source text, quote_id uuid)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare inv boolean; b char(3); c char(3); o record;
begin
  for inv in select unnest(array[false, true]) loop
    b := case when inv then p_quote else p_base end; c := case when inv then p_base else p_quote end;
    select q.id, q.rate, q.source, q.as_of, q.quality into o from bnx.fx_quote q
     where q.base = b and q.quote = c and q.as_of <= p_date and q.quality in ('REFERENCE','STALE') and q.recorded_version <= p_v
     order by q.as_of desc, q.recorded_version desc, q.id desc limit 1;
    if found then
      return query select case when inv then bnx.r28_div(1, o.rate) else o.rate end, o.as_of, o.quality, o.source, o.id;
      return;
    end if;
  end loop;
end $$;

-- base -> quote through CAD, or null when a leg is missing (or CAD is one side: that is the direct pair)
create function bnx.fx_reference_cross(p_base char(3), p_quote char(3), p_date date, p_v bigint) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare l1 record; l2 record; dmin date;
begin
  if p_base = 'CAD' or p_quote = 'CAD' or p_base = p_quote then return null; end if;
  select * into l1 from bnx.fx_reference_leg(p_base, 'CAD', p_date, p_v);
  if l1.rate is null then return null; end if;
  select * into l2 from bnx.fx_reference_leg(p_quote, 'CAD', p_date, p_v);
  if l2.rate is null then return null; end if;
  dmin := least(l1.as_of, l2.as_of);
  return jsonb_build_object('rate', trim_scale(bnx.r28_round(bnx.r28_div(l1.rate, l2.rate), 10, 'HALF_EVEN'))::text,
    'quality', case when l1.quality = 'STALE' or l2.quality = 'STALE' or p_date - dmin > 7 then 'STALE' else 'REFERENCE' end,
    'rate_date', dmin, 'source', left('cross via CAD: ' || l1.source || ' / ' || l2.source, 120), 'cross_via', 'CAD',
    'legs', jsonb_build_array(jsonb_build_object('pair', p_base || '/CAD', 'quote_id', l1.quote_id, 'rate_date', l1.as_of),
                              jsonb_build_object('pair', p_quote || '/CAD', 'quote_id', l2.quote_id, 'rate_date', l2.as_of)));
end $$;

-- ---------- MODIFY bnx.fx_rate_at (9012) ----------
create or replace function bnx.fx_rate_at(p_base char(3), p_quote char(3), p_date date, p_v bigint) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare inv boolean; b char(3); c char(3); o record; r numeric; miss record; x jsonb;                                -- 9090
begin
  if p_base = p_quote then
    return jsonb_build_object('base', p_base, 'quote', p_quote, 'date', p_date, 'rate', '1', 'quality', 'IDENTITY', 'inverse', false);
  end if;
  for inv in select unnest(array[false, true]) loop                           -- 1. override
    b := case when inv then p_quote else p_base end; c := case when inv then p_base else p_quote end;
    select e.id, e.rate into o from bnx.fx_override_event e
     where e.base = b and e.quote = c and e.rate_date = p_date and e.recorded_version <= p_v
     order by e.recorded_version desc, e.id desc limit 1;
    if found then
      r := case when inv then bnx.r28_round(bnx.r28_div(1, o.rate), 10, 'HALF_EVEN') else o.rate end;
      return jsonb_build_object('base', p_base, 'quote', p_quote, 'date', p_date, 'rate', trim_scale(r)::text, 'quality', 'OVERRIDE',
                                'rate_date', p_date, 'override_id', o.id, 'inverse', inv);
    end if;
  end loop;
  for inv in select unnest(array[false, true]) loop                           -- 2. evidenced settlement for that date
    b := case when inv then p_quote else p_base end; c := case when inv then p_base else p_quote end;
    select q.id, q.rate, q.source into o from bnx.fx_quote q
     where q.base = b and q.quote = c and q.as_of = p_date and q.quality = 'EVIDENCED_SETTLEMENT' and q.recorded_version <= p_v
       and (q.journal_id is null or bnx.journal_counts_at(q.journal_id, p_v))
     order by q.recorded_version desc, q.id desc limit 1;
    if found then
      r := case when inv then bnx.r28_round(bnx.r28_div(1, o.rate), 10, 'HALF_EVEN') else o.rate end;
      return jsonb_build_object('base', p_base, 'quote', p_quote, 'date', p_date, 'rate', trim_scale(r)::text,
                                'quality', 'EVIDENCED_SETTLEMENT', 'rate_date', p_date, 'quote_id', o.id, 'source', o.source, 'inverse', inv);
    end if;
  end loop;
  for inv in select unnest(array[false, true]) loop                           -- 3. reference on or before the date
    b := case when inv then p_quote else p_base end; c := case when inv then p_base else p_quote end;
    select q.id, q.rate, q.source, q.as_of, q.quality into o from bnx.fx_quote q
     where q.base = b and q.quote = c and q.as_of <= p_date and q.quality in ('REFERENCE','STALE') and q.recorded_version <= p_v
     order by q.as_of desc, q.recorded_version desc, q.id desc limit 1;
    if found then
      r := case when inv then bnx.r28_round(bnx.r28_div(1, o.rate), 10, 'HALF_EVEN') else o.rate end;
      return jsonb_build_object('base', p_base, 'quote', p_quote, 'date', p_date, 'rate', trim_scale(r)::text,
                                'quality', case when o.quality = 'STALE' or p_date - o.as_of > 7 then 'STALE' else 'REFERENCE' end,
                                'rate_date', o.as_of, 'quote_id', o.id, 'source', o.source, 'inverse', inv);
    end if;
  end loop;
  x := bnx.fx_reference_cross(p_base, p_quote, p_date, p_v);                  -- 9090: 3b. reference derived through CAD
  if x is not null then                                                                                                 -- 9090
    return jsonb_build_object('base', p_base, 'quote', p_quote, 'date', p_date, 'inverse', false) || x;                  -- 9090
  end if;                                                                                                               -- 9090
  select q.id, q.source into miss from bnx.fx_quote q                         -- 4. missing (a recorded MISSING names its source)
   where ((q.base = p_base and q.quote = p_quote) or (q.base = p_quote and q.quote = p_base)) and q.as_of = p_date
     and q.quality = 'MISSING' and q.recorded_version <= p_v order by q.recorded_version desc, q.id desc limit 1;
  return jsonb_strip_nulls(jsonb_build_object('base', p_base, 'quote', p_quote, 'date', p_date, 'quality', 'MISSING',
                                              'quote_id', miss.id, 'source', miss.source, 'inverse', false)) || '{"rate": null}';
end $$;

-- ---------- MODIFY bnx.fx_basis_at (9067) ----------
create or replace function bnx.fx_basis_at(p_base char(3), p_quote char(3), p_date date, p_v bigint, p_basis text) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare inv boolean; b char(3); c char(3); o record; r numeric; miss record; x jsonb;                                -- 9090
begin
  if p_base = p_quote then
    return jsonb_build_object('basis', p_basis, 'rate', '1', 'quality', 'IDENTITY', 'rate_date', p_date, 'inverse', false);
  end if;
  -- a holiday: a MISSING quote recorded for this exact date flags the basis; it is never filled from another day
  select q.id, q.source into miss from bnx.fx_quote q
   where ((q.base = p_base and q.quote = p_quote) or (q.base = p_quote and q.quote = p_base)) and q.as_of = p_date
     and q.quality = 'MISSING' and q.recorded_version <= p_v
     and not exists (select 1 from bnx.fx_quote q2 where q2.base = q.base and q2.quote = q.quote and q2.as_of = p_date
                       and q2.recorded_version > q.recorded_version and q2.recorded_version <= p_v
                       and q2.quality = case p_basis when 'settlement' then 'EVIDENCED_SETTLEMENT' when 'tax' then 'TAX' else 'REFERENCE' end)
   order by q.recorded_version desc, q.id desc limit 1;
  if miss.id is null then
    for inv in select unnest(array[false, true]) loop
      b := case when inv then p_quote else p_base end; c := case when inv then p_base else p_quote end;
      if p_basis = 'settlement' then
        select q.id, q.rate, q.source, q.as_of, q.quality into o from bnx.fx_quote q
         where q.base = b and q.quote = c and q.as_of = p_date and q.quality = 'EVIDENCED_SETTLEMENT' and q.recorded_version <= p_v
           and (q.journal_id is null or bnx.journal_counts_at(q.journal_id, p_v))
         order by q.recorded_version desc, q.id desc limit 1;
      elsif p_basis = 'tax' then
        select q.id, q.rate, q.source, q.as_of, q.quality into o from bnx.fx_quote q
         where q.base = b and q.quote = c and q.as_of = p_date and q.quality = 'TAX' and q.recorded_version <= p_v
         order by q.recorded_version desc, q.id desc limit 1;
      else
        select q.id, q.rate, q.source, q.as_of, q.quality into o from bnx.fx_quote q
         where q.base = b and q.quote = c and q.as_of <= p_date and q.quality in ('REFERENCE','STALE') and q.recorded_version <= p_v
         order by q.as_of desc, q.recorded_version desc, q.id desc limit 1;
      end if;
      if found then
        r := case when inv then bnx.r28_round(bnx.r28_div(1, o.rate), 10, 'HALF_EVEN') else o.rate end;
        return jsonb_build_object('basis', p_basis, 'rate', trim_scale(r)::text,
                 'quality', case when p_basis = 'reference' and (o.quality = 'STALE' or p_date - o.as_of > 7) then 'STALE' else o.quality end,
                 'rate_date', o.as_of, 'quote_id', o.id, 'source', o.source, 'inverse', inv);
      end if;
    end loop;
    if p_basis = 'reference' then                                                                                       -- 9090
      x := bnx.fx_reference_cross(p_base, p_quote, p_date, p_v);                                                         -- 9090
      if x is not null then return jsonb_build_object('basis', p_basis, 'inverse', false) || x; end if;                  -- 9090
    end if;                                                                                                             -- 9090
  end if;
  return jsonb_build_object('basis', p_basis, 'rate', null, 'quality', 'MISSING', 'rate_date', null,
                            'quote_id', miss.id, 'source', miss.source, 'holiday', miss.id is not null, 'inverse', false);
end $$;

-- ---------- MODIFY bnx.snapshot_status_reasons (9075) ----------
create or replace function bnx.snapshot_status_reasons(s bnx.report_snapshot) returns text[]
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with x as (select coalesce((select r.depends_on from bnx.report_snapshot_result r where r.snapshot_id = s.id),
                             array['ledger','opening','ownership','fx']) deps,                         -- R-BAL/1: the 9013 set
                    s.report_code = 'R-BAL' rbal,
                    (s.filters->>'as_of')::date d,
                    (select version from bnx.ledger_state) vnow)
  select array_remove(array[
    case when 'ledger' = any(x.deps) and exists (select 1 from bnx.journal_entry je join bnx.journal_line jl on jl.journal_id = je.id
                        join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                       where ac.id = any(s.projection_account_currency_ids)
                         and bnx.journal_counts_at(je.id, 9223372036854775807) and not exists (select 1 from bnx.visible_at(s.ledger_version) v where v.journal_id = je.id)
                         and bnx.effective_posting_date(je.id, x.vnow) <= x.d)
         then 'LEDGER_CHANGED_IN_SCOPE' end,
    case when 'ledger' = any(x.deps) and exists (select 1 from bnx.journal_correction jc join bnx.journal_line jl on jl.journal_id = jc.original_journal_id
                        join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                       where jc.recorded_version > s.ledger_version and ac.id = any(s.projection_account_currency_ids)
                         and bnx.effective_posting_date(jc.original_journal_id, s.ledger_version) <= x.d)
         then 'BACKDATED_CORRECTION' end,
    case when x.rbal and exists (select 1 from bnx.opening_anchor_version o where o.account_currency_id = any(s.projection_account_currency_ids)
                        and o.valid_from_version > s.ledger_version) then 'ANCHOR_CHANGED' end,
    case when 'opening' = any(x.deps) and exists (select 1 from bnx.opening_anchor_version o where o.account_currency_id = any(s.projection_account_currency_ids)
                        and o.valid_from_version > s.ledger_version) then 'OPENING_REVISED' end,
    case when 'ownership' = any(x.deps) and exists (select 1 from bnx.account_ownership_event e join bnx.account_currency ac on ac.account_id = e.account_id
                       where ac.id = any(s.projection_account_currency_ids) and e.recorded_version > s.ledger_version
                         and (x.rbal or e.kind <> 'tax_allocation')) then 'OWNERSHIP_CHANGED' end,
    case when 'tax_allocation' = any(x.deps) and exists (select 1 from bnx.account_ownership_event e join bnx.account_currency ac on ac.account_id = e.account_id
                       where ac.id = any(s.projection_account_currency_ids) and e.recorded_version > s.ledger_version
                         and e.kind = 'tax_allocation') then 'TAX_ALLOCATION_CHANGED' end,
    case when 'coverage' = any(x.deps)
          and (exists (select 1 from bnx.statement_period_at(x.vnow) sp where sp.account_currency_id = any(s.projection_account_currency_ids)
                        and sp.last_event_version > s.ledger_version and sp.period_start <= x.d)   -- a statement of a period the report covers
               or exists (select 1 from bnx.tax_slip ts join bnx.account_currency ac on ac.account_id = ts.account_id
                           where ac.id = any(s.projection_account_currency_ids) and ts.recorded_version > s.ledger_version
                             and ts.tax_year <= extract(year from x.d)))
         then 'COVERAGE_CHANGED' end,
    case when s.fx_policy->>'mode' is distinct from 'native'                     -- R-BAL: always native (9013 behaviour)
          and (exists (select 1 from bnx.fx_quote f where f.recorded_version > s.ledger_version
                         and (x.d is null or f.as_of <= x.d))                                                         -- 9090
               or exists (select 1 from bnx.fx_override_event f where f.recorded_version > s.ledger_version
                         and (x.d is null or f.rate_date <= x.d)))                                                    -- 9090
         then 'FX_CHANGED' end,
    case when 'price' = any(x.deps) and exists (select 1 from bnx.valuation val where val.recorded_version > s.ledger_version
                         and val.instrument_id in (select l.instrument_id from bnx.investment_lot l where l.account_currency_id = any(s.projection_account_currency_ids)))
         then 'PRICE_CHANGED' end,
    case when not x.rbal and exists (select 1 from bnx.report_definition rd where rd.report_id = s.report_code
                         and rd.version > coalesce(nullif(split_part(s.report_definition_version, '/', 2), '')::int, 0))
         then 'DEFINITION_CHANGED' end], null)
  from x
$$;

select bnx.apply_grants();

reset role;
