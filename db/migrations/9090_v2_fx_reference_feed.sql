-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9090_v2_fx_reference_feed.sql -- BR V2.2 CR-10 (BR-ACC-7): the Bank of Canada daily reference rates; AT-BR-S38.
-- docs/v2/CR10_FX_Reference_Feed.md.
--   The Worker downloads the Bank of Canada Valet daily exchange rates on its backstop tick (apps/worker/src/dispatch.js,
--   fxFeedTick): at most one request per backstop tick, only when this database hands it a claim. The Worker never parses
--   or judges the response: it hands the HTTP status and the body text to bnx.wrk_record_fx_feed, which validates it and
--   records it all-or-nothing. Bank of Canada rates are "1 unit of the foreign currency converted into Canadian dollars",
--   so every quote is <currency> -> CAD; a pair without CAD is derived through CAD when it is read.
--   Valet facts this relies on (checked live 2026-12-21, EVIDENCE/fx_feed_live/): observations are {"d": date, "FX<ccy>CAD":
--   {"v": decimal text}, ...}; a date with no publication (weekend, holiday) is absent; a series the Bank does not publish on a
--   date is absent from that date; seriesDetail names every requested series with metadata.unit "Canadian dollars per ...".
--   NEW bnx.fx_feed_series (class M, seeded, immutable): the FX_RATES_DAILY series Balnexa downloads, with the first date the
--       Bank publishes it (PLN from 2026-05-01) and a known gap of the Bank's (MYR and THB: 2020-01-02..2026-04-30). RUB, SAR
--       and VND are not seeded: the Bank stopped them (2026-04-30, 2019-12-31). Only a series whose currency is in
--       bnx.currency is seeded: at 9090 that is AUD, CHF, CNY, EUR, GBP, HKD, JPY, SGD and USD; the migration that adds a
--       currency adds its series row too (the PLN/MYR/THB dates above are kept for that, and the AT-BR-S38 oracle models them).
--   NEW bnx.fx_feed_claim (class F, append-only): one row per request handed to the Worker; a download records only against
--       an unused claim, for exactly the claimed request, before it expires (expires_at exclusive, and ten minutes of the
--       database's own clock) and while no newer claim exists, so two ticks never both download and a late answer is refused.
--   NEW bnx.fx_feed_run (class F, append-only): one row per download attempt (its claim, outcome RECORDED, NO_NEW_DATA or
--       FAILED with a reason code, counts, the ledger version of the quotes it recorded).
--   NEW bnx.fx_feed_coverage (class F, append-only): per successful run and series, the window covered and the publication
--       dates on which the Bank gave no rate for that series (outside its known gap). Coverage is per series and only a
--       contiguous run of covered windows counts.
--   MODIFY bnx.fx_quote: recorded_by may be null only for a quote of the download; such a quote must name a RECORDED run of the
--       same version whose request held its series and its date (trigger); a member's quote never names a run.
--       NEW bnx.fx_bank_quote(q): that rule, the one test of "the Bank's quote" every read of a downloaded rate uses (reader,
--       calendar, plausibility, skip-or-revision, coverage), so a typed quote with the Bank's source name or a restored row
--       that breaks the rule is never taken as the Bank's. NEW bnx.fx_feed_provenance_problems(): the rows that break it, for
--       a restored database; the Executor's restore and restore drill fail on any (FX_PROVENANCE).
--   NEW bnx.fx_feed_expected_date(now): the newest Bank of Canada business date whose rates should be published by now
--       (Monday to Friday, from 17:00 America/Toronto; holidays are not known in advance and simply have no observation).
--   NEW bnx.fx_feed_plan(now) (internal): every currency of bnx.fx_feed_series (so a report in any of them converts) and
--       every other currency in use (accounts, reporting currencies; unsupported), without CAD; USD's daily rate is the
--       calendar of publication days: the date rates are needed from (seven days before the earliest journal of any currency, so a reporting
--       currency converts the whole history; ten days before the expected date when there is no journal; never before the
--       series' first date) and the contiguous window covered.
--   NEW bnx.wrk_fx_feed_due(p) (bnx_worker): {due, reason, request {series, start_date, end_date, expected_date, claim_id},
--       unsupported}. Forward gaps first (all series behind the expected date, one window, with USD), then one backward gap
--       (the series with the oldest need and every series whose coverage starts on the same date, with USD, up to 366 days).
--       Nothing while a claim is open (IN_PROGRESS) or after 30 claims in 24 hours (DAILY_LIMIT; backstop ticks give 8). Owner notices: FX_FEED_UNSUPPORTED (per currency), FX_FEED_HISTORY_UNAVAILABLE (per currency whose
--       needed history starts before the Bank's series), FX_FEED_BEHIND (a series in use more than two business days behind).
--   NEW bnx.wrk_record_fx_feed(p) (bnx_worker): validates the claim, the request and the Valet JSON and records one REFERENCE
--       quote per series and date (source "BoC Valet", evidence_ref {fx_feed_run, series}); an unchanged rate already recorded
--       is not recorded again, a changed one is recorded as a revision. Anything wrong records no quote at all and a FAILED
--       run with its reason (FETCH_FAILED, TIMEOUT, BODY_TOO_LARGE, HTTP_STATUS, NOT_JSON, NO_OBSERVATIONS, RESPONSE_UNEXPECTED,
--       SERIES_UNEXPECTED, DATE_INVALID, DATE_OUTSIDE_REQUEST, DATE_DUPLICATE, VALUE_INVALID, VALUE_IMPLAUSIBLE,
--       PUBLICATION_GAP). A request that is not the claim's is refused (REQUEST_INVALID) with nothing recorded. The third
--       consecutive FAILED run since the last success (a run that recorded rates or brought every series to its expected
--       date) raises one Owner notice FX_FEED_FAILED. Coverage advances only to a
--       confirmed date (a publication on or after it is known), so days after the last publication are requested again and
--       four weekdays without one fail the run (PUBLICATION_GAP), counted across requests from the last recorded publication.
--       A publication date (of the answer, or a date with a Bank rate of any series already recorded) without a series' rate in the answer or stored
--       is owed: of the last two weekdays it is requested again; an older one is a gap (FX_FEED_SERIES_GAP notice) and reads
--       carry the previous rate.
--   NEW bnx.fx_reference_pair / bnx.fx_reference_cross / bnx.fx_reference_step (internal). Owner decision 2026-12-21: reference
--       rates come only from the Bank of Canada download. A pair with CAD reads the newest downloaded quote in either
--       orientation; any other pair is derived through CAD from the newest downloaded quote of each leg on or before the date: rate = (base->CAD) / (quote->CAD) at 10 decimals,
--       HALF_EVEN; rate date = the older leg's date; STALE when that is more than 7 days old or a leg is STALE; source names
--       both legs; cross_via CAD.
--   MODIFY bnx.fx_rate_at (9012) and bnx.fx_basis_at (9067, reference basis only): the reference step above (marked
--       "-- 9090"); a holiday marker (MISSING) on the reference basis is cancelled only by a newer Bank quote of that date
--       (fx_bank_quote); override, settlement and tax handling unchanged.
--   MODIFY bnx.cmd_record_fx_quote (9067): a member's REFERENCE or STALE quote is refused (FX_REFERENCE_BANK_ONLY; a rate of
--       the Owner's own is an override).
--   MODIFY bnx.snapshot_status_reasons (9075): FX_CHANGED only for a quote or an override dated on or before the saved
--       report's own date: the as-of date of its stored result (the date the report normalised), else of its saved filters
--       (a rate dated later cannot change it). A report with neither (saved before 9075) has no known horizon and any later
--       quote or override marks it (BR-RPT-4 over-marking).
--   MODIFY bnx.cmd_create_report_snapshot (9076): the saved filters keep the report's own date as "as_of"; a raw "as_of"
--       parameter no longer replaces it.
--   MODIFY bnx.oplog_line: source_kind FX_FEED; one operating-log line per download run (BR-BKP-4, S-33).
--   bnx.clean_start_class: fx_feed_series KEEP (reference seed); fx_feed_claim, fx_feed_run, fx_feed_coverage CLEAR.
-- Expand-only. No catalog change (Worker-only functions). The Worker of V2.0-R02 does not accept schema 9090: the Worker of
-- this release is deployed before this migration runs (docs/v2/CR10_FX_Reference_Feed.md, deployment order).
set role bnx_definer;

-- ---------- series published by the Bank of Canada (FX_RATES_DAILY, checked live 2026-12-21) ----------
create table bnx.fx_feed_series(
  currency char(3) primary key references bnx.currency,
  series text not null unique check (series ~ '^FX[A-Z]{3}CAD$' and series = 'FX' || currency || 'CAD'),
  active boolean not null default true,
  available_from date not null default date '2017-01-03' check (available_from >= date '2017-01-03'),
  known_gap daterange check (known_gap is null or (not isempty(known_gap) and lower_inc(known_gap))));
create trigger t_append_only before update or delete on bnx.fx_feed_series for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('fx_feed_series', 'M');
insert into bnx.migration_seeded_table(table_name, seeded_by, note)
values ('bnx.fx_feed_series', '9090', 'Bank of Canada FX_RATES_DAILY series (CR-10)');
insert into bnx.fx_feed_series(currency, series, available_from, known_gap)
select c.code, 'FX' || c.code || 'CAD',
       case c.code when 'PLN' then date '2026-05-01' else date '2017-01-03' end,
       case when c.code in ('MYR','THB') then daterange(date '2020-01-02', date '2026-04-30', '[]') end
  from bnx.currency c
 where c.code in ('AUD','BRL','CNY','EUR','HKD','INR','IDR','JPY','MYR','MXN','NZD','NOK','PEN','PLN','SGD','ZAR','KRW','SEK',
                  'CHF','TWD','THB','TRY','GBP','USD');

-- ---------- claims, download runs and coverage ----------
create table bnx.fx_feed_claim(
  claim_id uuid primary key,
  at timestamptz not null, expires_at timestamptz not null check (expires_at > at),
  clock timestamptz not null default clock_timestamp(),       -- the database's own time of the claim (lease: 10 minutes)
  reason text not null check (reason in ('FORWARD','BACKFILL')),
  request jsonb not null check (jsonb_typeof(request) = 'object'));
create index fx_feed_claim_at on bnx.fx_feed_claim(at);
create trigger t_append_only before update or delete on bnx.fx_feed_claim for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('fx_feed_claim', 'F');

create table bnx.fx_feed_run(
  run_id uuid primary key,
  claim_id uuid not null unique references bnx.fx_feed_claim,
  at timestamptz not null,
  expected_date date not null,
  series text[] not null check (cardinality(series) between 1 and 30),
  start_date date not null, end_date date not null check (end_date >= start_date and end_date - start_date <= 366),
  outcome text not null check (outcome in ('RECORDED','NO_NEW_DATA','FAILED')),
  reason text check (reason is null or reason ~ '^[A-Z_]{1,40}$'),
  http_status int check (http_status is null or http_status between 100 and 599),
  observations int not null default 0, recorded int not null default 0, revised int not null default 0, gaps int not null default 0,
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

create table bnx.fx_feed_coverage(
  run_id uuid not null references bnx.fx_feed_run,
  series text not null references bnx.fx_feed_series(series),
  start_date date not null, covered_to date not null check (covered_to >= start_date - 1),
  gap_dates date[] not null default '{}',
  primary key (run_id, series));
create trigger t_append_only before update or delete on bnx.fx_feed_coverage for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('fx_feed_coverage', 'F');

insert into bnx.clean_start_class(table_name, disposition, business, reason) values
  ('bnx.fx_feed_series', 'KEEP', false, 'reference seed: Bank of Canada series'),
  ('bnx.fx_feed_claim', 'CLEAR', true, 'download requests of the cleared reference quotes'),
  ('bnx.fx_feed_run', 'CLEAR', true, 'download records of the cleared reference quotes'),
  ('bnx.fx_feed_coverage', 'CLEAR', true, 'download coverage of the cleared reference quotes');

-- ---------- MODIFY bnx.fx_quote: a downloaded quote names its run instead of a member ----------
alter table bnx.fx_quote alter column recorded_by drop not null;
alter table bnx.fx_quote add constraint fx_quote_recorded_by_v2 check (recorded_by is not null
  or (quality = 'REFERENCE' and source = 'BoC Valet' and evidence_ref ? 'fx_feed_run' and evidence_ref ? 'series')) not valid;
alter table bnx.fx_quote validate constraint fx_quote_recorded_by_v2;

-- the one Bank-provenance rule (re-review N8, N9): a stored quote is the Bank of Canada's only when it has no recorder, carries
-- the Bank's source and quality, is <currency> -> CAD under its own series, and names a RECORDED run of its own ledger version
-- whose request held its series and its date. Every read of a downloaded rate uses it: the reference reader, the publication
-- calendar, the plausibility check, the skip-or-revision check and per-series coverage. So a quote an earlier release let the
-- Owner type with the Bank's source name, or a restored row that breaks the rule, is never taken as the Bank's.
create function bnx.fx_bank_quote(q bnx.fx_quote) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce(q.recorded_by is null and q.source = 'BoC Valet' and q.quality = 'REFERENCE' and q.quote = 'CAD'
     and q.evidence_ref->>'series' = 'FX' || q.base || 'CAD'
     and exists (select 1 from bnx.fx_feed_run r
                  where r.run_id = case when q.evidence_ref->>'fx_feed_run' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                                        then (q.evidence_ref->>'fx_feed_run')::uuid end
                    and r.outcome = 'RECORDED' and r.recorded_version = q.recorded_version
                    and q.evidence_ref->>'series' = any(r.series) and q.as_of between r.start_date and r.end_date), false)
$$;

-- a quote without a recorder must be the Bank's by bnx.fx_bank_quote (above); a member's quote never names a run (a restore
-- loads the rows as they were: bnx.fx_feed_provenance_problems checks them afterwards)
create function bnx.trg_fx_quote_feed_run() returns trigger
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if bnx.restore_mode() then return new; end if;
  if new.recorded_by is not null then                              -- a member's quote never names a download
    if new.evidence_ref ? 'fx_feed_run' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'FX_FEED_RUN_REFERENCE'); end if;
    return new;
  end if;
  if not bnx.fx_bank_quote(new) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'FX_FEED_RUN_REFERENCE'); end if;
  return new;
end $$;
create trigger t_fx_feed_run before insert on bnx.fx_quote for each row execute function bnx.trg_fx_quote_feed_run();

-- the same rule over the stored rows (after a restore, which loads rows without the trigger): every quote that names a download
-- or has no recorder, and does not satisfy the rule; empty when all hold. The Executor's restore and restore drill fail on any
-- row here (apps/executor/bnx_exec/restore.py post_checks: FX_PROVENANCE)
create function bnx.fx_feed_provenance_problems() returns table(quote_id uuid, problem text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select q.id, case when q.recorded_by is not null then 'MEMBER_QUOTE_NAMES_RUN' else 'RUN_REFERENCE_INVALID' end
    from bnx.fx_quote q
   where (q.recorded_by is not null and q.evidence_ref ? 'fx_feed_run')
      or (q.recorded_by is null and not bnx.fx_bank_quote(q))
$$;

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
              case when new.gaps > 0 then 'gaps ' || new.gaps end,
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

-- weekdays in (p_from, p_to]
create function bnx.fx_feed_weekdays(p_from date, p_to date) returns int
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select count(*)::int from generate_series(p_from + 1, p_to, interval '1 day') g(d) where extract(isodow from d) < 6
$$;

-- the contiguous window of coverage of each series that reaches furthest forward
create function bnx.fx_feed_covered() returns table(series text, covered_from date, covered_to date)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with iv as (select c.series, c.start_date s, c.covered_to e from bnx.fx_feed_coverage c where c.covered_to >= c.start_date),
  m as (select iv.*, max(e) over (partition by iv.series order by s, e rows between unbounded preceding and 1 preceding) pe from iv),
  g as (select m.*, sum(case when pe is null or s > pe + 1 then 1 else 0 end) over (partition by m.series order by s, e) grp from m),
  isl as (select g.series, grp, min(s) f, max(e) t from g group by g.series, grp)
  select distinct on (isl.series) isl.series, isl.f, isl.t from isl order by isl.series, isl.t desc
$$;

-- per currency: every currency the Bank publishes and Balnexa knows (so a report in any of them converts without waiting), and
-- every other currency in use (unsupported): the date needed from (before the series' first date: not available) and the
-- window covered; USD, always listed, is the calendar of publication days
create function bnx.fx_feed_plan(p_now timestamptz)
returns table(currency char(3), in_use boolean, series text, need_from date, wanted_from date, covered_from date, covered_to date)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with used as (
    select ac.currency::text c from bnx.account_currency ac
    union select f.reporting_currency from (select reporting_currency from bnx.financial_policy order by version desc limit 1) f
    union select s.fx_policy->>'reporting_currency' from bnx.report_snapshot s where s.fx_policy ? 'reporting_currency'),
  listed as (select u.c, true in_use from used u where u.c is not null and u.c <> 'CAD'          -- in use (supported or not)
             union select s.currency::text, true from bnx.fx_feed_series s where s.active),            -- and every Bank currency
  w as (select coalesce((select min(je.transaction_date) from bnx.journal_entry je) - 7, bnx.fx_feed_expected_date(p_now) - 10) wanted)
  select l.c::char(3), l.in_use, s.series,
         case when s.series is not null then greatest(s.available_from, w.wanted) end,
         w.wanted, cv.covered_from, cv.covered_to
    from listed l cross join w left join bnx.fx_feed_series s on s.currency = l.c and s.active
    left join bnx.fx_feed_covered() cv on cv.series = s.series
$$;

create function bnx.wrk_fx_feed_due(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare at_ timestamptz; exp_ date; pl jsonb; unsup text[]; fwd record; bwd record; c record; lag_ int; rq jsonb; claim uuid;
        why text; kind text;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  if jsonb_typeof(p) is distinct from 'object' or exists (select 1 from jsonb_object_keys(p) k where k <> 'now') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'fx feed due'); end if;
  begin at_ := coalesce((p->>'now')::timestamptz, now()); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'now'); end;
  perform pg_advisory_xact_lock(hashtext('bnx.fx_feed'));          -- one claim at a time (two ticks never both download)
  exp_ := bnx.fx_feed_expected_date(at_);
  select coalesce(jsonb_agg(to_jsonb(x)), '[]') into pl from bnx.fx_feed_plan(at_) x;
  select coalesce(array_agg(x.currency::text order by x.currency), '{}') into unsup
    from jsonb_to_recordset(pl) x(currency text, in_use boolean, series text) where x.in_use and x.series is null;
  for c in select * from jsonb_to_recordset(pl) x(currency text, in_use boolean, series text, need_from date, wanted_from date,
                                                   covered_to date) where x.in_use order by x.currency loop
    if c.series is null then
      perform bnx.notify('EXCEPTION', 'FX_FEED_UNSUPPORTED:' || c.currency, true,
                         jsonb_build_object('kind', 'FX_FEED_UNSUPPORTED', 'record_key', c.currency));
    elsif c.wanted_from < c.need_from then                            -- history the Bank's series does not have
      perform bnx.notify('EXCEPTION', 'FX_FEED_HISTORY_UNAVAILABLE:' || c.currency || ':' || c.need_from, true,
                         jsonb_build_object('kind', 'FX_FEED_HISTORY_UNAVAILABLE', 'record_key', c.currency, 'document_date', c.need_from));
    end if;
    if c.series is not null and c.covered_to is not null then        -- a series in use more than two business days behind
      lag_ := bnx.fx_feed_weekdays(c.covered_to, exp_);
      if lag_ > 2 then
        perform bnx.notify('EXCEPTION', 'FX_FEED_BEHIND:' || exp_, true,
                           jsonb_build_object('kind', 'FX_FEED_BEHIND', 'record_key', exp_::text, 'count', lag_));
      end if;
    end if;
  end loop;
  if not exists (select 1 from jsonb_to_recordset(pl) x(in_use boolean, series text) where x.in_use) then
    return jsonb_build_object('due', false, 'reason', 'NO_FOREIGN_CURRENCY', 'unsupported', to_jsonb(unsup), 'expected_date', exp_);
  elsif not exists (select 1 from jsonb_to_recordset(pl) x(in_use boolean, series text) where x.in_use and x.series is not null) then
    return jsonb_build_object('due', false, 'reason', 'NO_SUPPORTED_CURRENCY', 'unsupported', to_jsonb(unsup), 'expected_date', exp_);
  end if;
  if exists (select 1 from bnx.fx_feed_claim k where k.expires_at > at_ and k.at <= at_
               and not exists (select 1 from bnx.fx_feed_run r where r.claim_id = k.claim_id)) then
    why := 'IN_PROGRESS';
  elsif (select count(*) from bnx.fx_feed_claim k where k.at > at_ - interval '24 hours' and k.at <= at_) >= 30 then
    why := 'DAILY_LIMIT';
  end if;
  -- forward: every series in use not covered to the expected date, from the oldest of their next dates (a new series: ten days
  -- back), with USD as the calendar
  select array_agg(x.series) s, min(case when x.covered_to is null then greatest(x.need_from, exp_ - 10) else x.covered_to + 1 end) d
    into fwd from jsonb_to_recordset(pl) x(in_use boolean, series text, need_from date, covered_to date)
   where x.in_use and x.series is not null and (x.covered_to is null or x.covered_to < exp_);
  if fwd.s is not null then
    kind := 'FORWARD';
    fwd.d := least(greatest(fwd.d, date '2017-01-03'), exp_);
    rq := jsonb_build_object('series', to_jsonb(array(select distinct e from unnest(fwd.s || 'FXUSDCAD'::text) e order by e)),
                             'start_date', fwd.d, 'end_date', least(exp_, fwd.d + 366), 'expected_date', exp_);
  else
    -- backward: the series with the oldest uncovered need, with every other series in use whose coverage starts on the same
    -- date and is short of its need (one request), one window of at most 366 days ending the day before that coverage
    select x.series s, x.need_from n, x.covered_from f into bwd
      from jsonb_to_recordset(pl) x(in_use boolean, series text, need_from date, covered_from date)
     where x.in_use and x.series is not null and x.covered_from > x.need_from order by x.need_from, x.series limit 1;
    if bwd.s is null then
      return jsonb_build_object('due', false, 'reason', 'UP_TO_DATE', 'unsupported', to_jsonb(unsup), 'expected_date', exp_);
    end if;
    kind := 'BACKFILL';
    rq := jsonb_build_object('series', to_jsonb(array(select distinct e from unnest(array(
                               select x.series from jsonb_to_recordset(pl) x(in_use boolean, series text, need_from date, covered_from date)
                                where x.in_use and x.series is not null and x.covered_from = bwd.f and x.covered_from > x.need_from)
                               || 'FXUSDCAD'::text) e order by e)),
                             'start_date', greatest(bwd.n, bwd.f - 367), 'end_date', bwd.f - 1, 'expected_date', exp_);
  end if;
  if why is not null then
    return jsonb_build_object('due', false, 'reason', why, 'unsupported', to_jsonb(unsup), 'expected_date', exp_);
  end if;
  claim := gen_random_uuid();
  rq := rq || jsonb_build_object('claim_id', claim);
  insert into bnx.fx_feed_claim(claim_id, at, expires_at, reason, request) values (claim, at_, at_ + interval '10 minutes', kind, rq);
  return jsonb_build_object('due', true, 'reason', kind, 'unsupported', to_jsonb(unsup), 'request', rq);
end $$;

-- ---------- record one download ----------
create function bnx.wrk_record_fx_feed(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare at_ timestamptz; rq jsonb := p->'request'; ser text[]; d0 date; d1 date; exp_ date; today_et date; st int; body jsonb;
        run uuid := gen_random_uuid(); reason text; o jsonb; d date; k text; vt text; r numeric; seen date[] := '{}'; pub date[] := '{}';
        rows_ jsonb := '[]'; n_obs int := 0; n_rec int := 0; n_rev int := 0; n_gap int := 0; latest date; cov date; covs date;
        v bigint; prev numeric; x record; fails int; alerted boolean := false; kl record; grace boolean; streak uuid;
        gaps_ date[]; has_v boolean; run_len int; covj jsonb := '[]'; cal date[]; dlim date; prevpub date; nextpub date; conf date;
        ug date; owed date[]; new_ jsonb := '[]';
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  if jsonb_typeof(p) is distinct from 'object' or exists (select 1 from jsonb_object_keys(p) k2 where k2 not in ('now','request','http_status','body','error'))
     or jsonb_typeof(rq) is distinct from 'object' or jsonb_typeof(rq->'series') is distinct from 'array'
     or exists (select 1 from jsonb_object_keys(rq) k2 where k2 not in ('series','start_date','end_date','expected_date','claim_id'))
     or exists (select 1 from jsonb_array_elements(rq->'series') e where jsonb_typeof(e) <> 'string') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'REQUEST_INVALID'); end if;
  begin
    at_ := coalesce((p->>'now')::timestamptz, now());
    select array_agg(e order by e) into ser from jsonb_array_elements_text(rq->'series') e;
    d0 := (rq->>'start_date')::date; d1 := (rq->>'end_date')::date; exp_ := (rq->>'expected_date')::date;
    st := (p->>'http_status')::int;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'REQUEST_INVALID');
  end;
  perform pg_advisory_xact_lock(hashtext('bnx.fx_feed'));
  today_et := (at_ at time zone 'America/Toronto')::date;
  -- the request must be exactly an open claim's (a Worker defect or a replay, never the Bank's): refused, nothing recorded
  select k.* into kl from bnx.fx_feed_claim k where k.claim_id = case when rq->>'claim_id' ~ '^[0-9a-f-]{36}$' then (rq->>'claim_id')::uuid end;
  -- the lease ends at expires_at (exclusive, as in wrk_fx_feed_due) and ten minutes of the database's own clock after the
  -- claim, whatever time the caller states; a claim followed by a newer one is stale
  if kl.claim_id is null or kl.request <> rq or at_ < kl.at or at_ >= kl.expires_at
     or clock_timestamp() >= kl.clock + interval '10 minutes'
     or exists (select 1 from bnx.fx_feed_claim k2 where k2.claim_id <> kl.claim_id and (k2.at > kl.at or k2.clock > kl.clock))
     or exists (select 1 from bnx.fx_feed_run r where r.claim_id = kl.claim_id)
     or ser is null or cardinality(ser) <> (select count(distinct e) from unnest(ser) e) or cardinality(ser) > 30
     or not 'FXUSDCAD' = any(ser)
     or exists (select 1 from unnest(ser) e where not exists (select 1 from bnx.fx_feed_series s where s.series = e and s.active))
     or d0 is null or d1 is null or exp_ is null or d1 < d0 or d1 - d0 > 366 or d0 < date '2017-01-03' or d1 > today_et or d1 > exp_
     or exp_ <> bnx.fx_feed_expected_date(at_) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'REQUEST_INVALID'); end if;
  if p ? 'error' then
    reason := case when p->>'error' in ('FETCH_FAILED','TIMEOUT','BODY_TOO_LARGE') then p->>'error' else 'FETCH_FAILED' end;
  elsif st is null or st <> 200 then
    reason := 'HTTP_STATUS';
  elsif jsonb_typeof(p->'body') is distinct from 'string' then
    reason := 'NOT_JSON';
  elsif octet_length(p->>'body') > 2000000 then
    reason := 'BODY_TOO_LARGE';
  else
    begin body := (p->>'body')::jsonb; exception when others then reason := 'NOT_JSON'; end;
  end if;
  if reason is null and (jsonb_typeof(body) is distinct from 'object' or jsonb_typeof(body->'observations') is distinct from 'array') then
    reason := 'NO_OBSERVATIONS';
  end if;
  -- the provider's own metadata: only these top-level keys; seriesDetail names exactly the requested series, in CAD per unit
  if reason is null and exists (select 1 from jsonb_object_keys(body) k2 where k2 not in ('observations','seriesDetail','terms','groupDetail')) then
    reason := 'RESPONSE_UNEXPECTED';
  end if;
  if reason is null and (jsonb_typeof(body->'seriesDetail') is distinct from 'object'
       or (select array_agg(k2 order by k2) from jsonb_object_keys(body->'seriesDetail') k2) is distinct from ser
       or exists (select 1 from unnest(ser) e where coalesce(body->'seriesDetail'->e->'metadata'->>'unit', '') not like 'Canadian dollars per %')) then
    reason := 'SERIES_UNEXPECTED';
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
      if exists (select 1 from jsonb_object_keys(o) k2 where k2 <> 'd' and not k2 = any(ser)) then reason := 'SERIES_UNEXPECTED'; exit obs; end if;
      has_v := false;
      foreach k in array ser loop
        continue when not (o ? k) or o->k = '{}'::jsonb;                       -- no rate for this series on this date
        if jsonb_typeof(o->k) <> 'object' or jsonb_typeof(o->k->'v') is distinct from 'string'
           or exists (select 1 from jsonb_object_keys(o->k) k2 where k2 <> 'v') then reason := 'VALUE_INVALID'; exit obs; end if;
        vt := o->k->>'v';
        if vt !~ '^[0-9]{1,8}(\.[0-9]{1,10})?$' then reason := 'VALUE_INVALID'; exit obs; end if;
        r := vt::numeric;
        if r <= 0 then reason := 'VALUE_INVALID'; exit obs; end if;
        rows_ := rows_ || jsonb_build_object('series', k, 'currency', substr(k, 3, 3), 'd', d, 'rate', r);
        has_v := true;
      end loop;
      if has_v then pub := pub || d; end if;                                  -- a publication date: at least one rate
    end loop;
  end if;
  -- the publication calendar: this answer's publication dates and every date with a Bank rate of any series already recorded
  -- around the window (a valid Bank observation proves the date was published, whichever series it is: fourth review N12).
  -- The Bank never closes four weekdays in a row: the count runs from the last publication before the window (so it spans
  -- consecutive requests) to the end of the window, and on to the next recorded publication after it. Within 24 hours of the
  -- expected date's publication time that date is not yet counted.
  grace := at_ < ((exp_ + 1)::timestamp + time '17:00') at time zone 'America/Toronto';
  dlim := case when d1 = exp_ and grace then d1 - 1 else d1 end;
  if reason is null then
    select coalesce(array_agg(z.pd order by z.pd), '{}') into cal from (
      select unnest(pub) pd
      union select q.as_of from bnx.fx_quote q
             where q.quote = 'CAD' and q.as_of between d0 - 14 and d1 + 14 and bnx.fx_bank_quote(q)) z;
    select max(u.pd) into prevpub from unnest(cal) u(pd) where u.pd < d0;
    select min(u.pd) into nextpub from unnest(cal) u(pd) where u.pd > dlim;
    run_len := 0;
    for d in select g::date from generate_series(coalesce(prevpub + 1, d0), coalesce(nextpub - 1, dlim), interval '1 day') g loop
      continue when extract(isodow from d) > 5;
      if d = any(cal) then run_len := 0; else run_len := run_len + 1; end if;
      if run_len >= 4 then reason := 'PUBLICATION_GAP'; exit; end if;
    end loop;
    -- confirmed: to the window's end when its last date is published; to dlim when a publication on or after dlim is known;
    -- otherwise only to the last publication in the window (the days after it are unresolved, a holiday or an outage, and are
    -- requested again on the next tick until a later publication confirms them)
    conf := case when d1 = any(cal) then d1
                 when nextpub is not null or dlim = any(cal) then dlim
                 else coalesce((select max(u.pd) from unnest(cal) u(pd) where u.pd between d0 and dlim), d0 - 1) end;
  end if;
  -- plausibility: within each series and date order, against the previous rate (the request's own or the newest recorded
  -- within 31 days before): a rate below half or above twice that rate is refused (a corrupted or shifted value)
  if reason is null then
    for x in select (e->>'currency')::char(3) c, (e->>'d')::date d, (e->>'rate')::numeric r,
                    lag((e->>'rate')::numeric) over (partition by e->>'currency' order by (e->>'d')::date) pr
               from jsonb_array_elements(rows_) e loop
      prev := coalesce(x.pr, (select q.rate from bnx.fx_quote q where q.base = x.c and q.quote = 'CAD' and q.as_of < x.d
                                and q.as_of >= x.d - 31 and bnx.fx_bank_quote(q)
                              order by q.as_of desc, q.recorded_version desc, q.id desc limit 1));
      if prev is not null and (x.r < prev / 2 or x.r > prev * 2) then reason := 'VALUE_IMPLAUSIBLE'; exit; end if;
    end loop;
  end if;
  if reason is not null then
    insert into bnx.fx_feed_run(run_id, claim_id, at, expected_date, series, start_date, end_date, outcome, reason, http_status)
    values (run, kl.claim_id, at_, exp_, ser, d0, d1, 'FAILED', reason, case when st between 100 and 599 then st end);
    -- consecutive failures since the last success, whatever the expected date: the third raises one notice per streak. A success
    -- recorded rates or brought every series' coverage to its expected date; an answer with nothing new that left coverage
    -- behind (a holiday, an outage, a late series) does not end a streak (review finding 5)
    select count(*), (array_agg(f.run_id order by f.at, f.recorded_at))[1] into fails, streak from bnx.fx_feed_run f
     where f.outcome = 'FAILED' and f.at > coalesce((select max(g.at) from bnx.fx_feed_run g
                                                       where g.outcome = 'RECORDED' or (g.outcome = 'NO_NEW_DATA' and g.covered_to >= g.expected_date)),
                                                    '-infinity');
    if fails >= 3 then
      alerted := bnx.notify('EXCEPTION', 'FX_FEED_FAILED:' || streak, true,
        jsonb_build_object('kind', 'FX_FEED_FAILED', 'record_key', exp_::text, 'caveat', reason, 'count', fails)) is not null;
    end if;
    return jsonb_build_object('run_id', run, 'outcome', 'FAILED', 'reason', reason, 'failures_in_a_row', fails, 'alerted', alerted);
  end if;
  n_obs := jsonb_array_length(rows_);
  select max((e->>'d')::date) into latest from jsonb_array_elements(rows_) e;
  -- what is new: a rate the Bank's stored quote of that date already has is skipped, a changed one is a revision
  for x in select e, (e->>'currency')::char(3) c, (e->>'d')::date d, (e->>'rate')::numeric r from jsonb_array_elements(rows_) e loop
    select q.rate into prev from bnx.fx_quote q where q.base = x.c and q.quote = 'CAD' and q.as_of = x.d and bnx.fx_bank_quote(q)
     order by q.recorded_version desc, q.id desc limit 1;
    continue when found and prev = x.r;
    if found then n_rev := n_rev + 1; end if;
    n_rec := n_rec + 1;
    new_ := new_ || x.e;
  end loop;
  if n_rec > 0 then v := bnx.next_version(); end if;
  -- coverage per series, up to the confirmed date. The series owes a rate for every publication date of the calendar in the
  -- window up to that date (this answer's, or a date with a Bank rate already recorded: N10, N12), from its first date and outside
  -- its known gap, that has neither its rate in this answer nor the Bank's stored quote. An owed date of the last two weekdays
  -- (to the expected date) is not yet a gap: coverage stops the day before and it is requested again; an older one is a gap
  foreach k in array ser loop
    select coalesce(array_agg(u.pd order by u.pd), '{}') into owed from unnest(cal) u(pd), bnx.fx_feed_series s
     where s.series = k and u.pd between d0 and conf and u.pd >= s.available_from
       and not (s.known_gap is not null and u.pd <@ s.known_gap)
       and not exists (select 1 from jsonb_array_elements(rows_) e where e->>'series' = k and (e->>'d')::date = u.pd)
       and not exists (select 1 from bnx.fx_quote q where q.base = substr(k, 3, 3) and q.quote = 'CAD' and q.as_of = u.pd
                          and bnx.fx_bank_quote(q));
    covs := conf;
    select min(u.pd) into ug from unnest(owed) u(pd) where bnx.fx_feed_weekdays(u.pd, exp_) < 2;
    if ug is not null then covs := ug - 1; end if;
    select coalesce(array_agg(u.pd order by u.pd), '{}') into gaps_ from unnest(owed) u(pd) where u.pd <= covs;
    covj := covj || jsonb_build_object('series', k, 'covered_to', covs, 'gap_dates', to_jsonb(gaps_));
    n_gap := n_gap + cardinality(gaps_);
  end loop;
  select min((e->>'covered_to')::date) into cov from jsonb_array_elements(covj) e;
  insert into bnx.fx_feed_run(run_id, claim_id, at, expected_date, series, start_date, end_date, outcome, http_status, observations,
                              recorded, revised, gaps, latest_date, covered_to, recorded_version)
  values (run, kl.claim_id, at_, exp_, ser, d0, d1, case when n_rec > 0 then 'RECORDED' else 'NO_NEW_DATA' end, st, n_obs, n_rec, n_rev,
          n_gap, latest, cov, v);
  insert into bnx.fx_feed_coverage(run_id, series, start_date, covered_to, gap_dates)
  select run, e->>'series', d0, (e->>'covered_to')::date, array(select jsonb_array_elements_text(e->'gap_dates')::date)
    from jsonb_array_elements(covj) e;
  for x in select (e->>'currency')::char(3) c, (e->>'d')::date d, (e->>'rate')::numeric r, e->>'series' s
             from jsonb_array_elements(new_) e order by 2, 1 loop
    insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, journal_id, recorded_by, recorded_version)
    values (gen_random_uuid(), x.c, 'CAD', x.r, x.d, 'BoC Valet', 'REFERENCE',
            jsonb_build_object('fx_feed_run', run, 'series', x.s), null, null, v);
  end loop;
  for x in select e->>'series' s, e->'gap_dates'->>0 g, jsonb_array_length(e->'gap_dates') n from jsonb_array_elements(covj) e
            where jsonb_array_length(e->'gap_dates') > 0 loop
    perform bnx.notify('EXCEPTION', 'FX_FEED_SERIES_GAP:' || x.s || ':' || x.g, true,
      jsonb_build_object('kind', 'FX_FEED_SERIES_GAP', 'record_key', substr(x.s, 3, 3), 'document_date', x.g, 'count', x.n));
  end loop;
  return jsonb_build_object('run_id', run, 'outcome', case when n_rec > 0 then 'RECORDED' else 'NO_NEW_DATA' end, 'observations', n_obs,
    'recorded', n_rec, 'revised', n_rev, 'gaps', n_gap, 'latest_date', latest, 'covered_to', cov, 'ledger_version', v,
    'coverage', (select jsonb_object_agg(e->>'series', e->'covered_to') from jsonb_array_elements(covj) e));
end $$;

-- ---------- the reference quote of a pair: the Bank of Canada's, in either orientation ----------
-- Owner decision 2026-12-21 (CR-10, BR-ACC-7): reference rates come only from the Bank of Canada download; a rate the Owner
-- types is an override. The newest downloaded quote (recorded_by null, source BoC Valet) of base/quote or quote/base on or
-- before the date at version v; on one date the later recorded one; rate is base->quote (an inverse quote is 1/rate at 10
-- decimals, HALF_EVEN). The Bank publishes only <currency> -> CAD, so only a pair with CAD has one.
create function bnx.fx_reference_pair(p_base char(3), p_quote char(3), p_date date, p_v bigint)
returns table(rate numeric, as_of date, quality text, source text, quote_id uuid, inverse boolean)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare q bnx.fx_quote;
begin
  -- newest first; the first row that is the Bank's (bnx.fx_bank_quote) is the answer: rows are read lazily, in this order
  for q in select q2.* from bnx.fx_quote q2
            where ((q2.base = p_base and q2.quote = p_quote) or (q2.base = p_quote and q2.quote = p_base))
              and q2.as_of <= p_date and q2.quality = 'REFERENCE' and q2.recorded_version <= p_v
            order by q2.as_of desc, q2.recorded_version desc, (q2.base <> p_base), q2.id desc loop
    continue when not bnx.fx_bank_quote(q);
    rate := case when q.base = p_base then q.rate else bnx.r28_round(bnx.r28_div(1, q.rate), 10, 'HALF_EVEN') end;
    as_of := q.as_of; quality := q.quality; source := q.source; quote_id := q.id; inverse := q.base <> p_base;
    return next;
    return;
  end loop;
end $$;

-- base -> quote through CAD, or null when a leg is missing (or CAD is one side: that is the direct pair)
create function bnx.fx_reference_cross(p_base char(3), p_quote char(3), p_date date, p_v bigint) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare l1 record; l2 record; dmin date;
begin
  if p_base = 'CAD' or p_quote = 'CAD' or p_base = p_quote then return null; end if;
  select * into l1 from bnx.fx_reference_pair(p_base, 'CAD', p_date, p_v);
  if l1.rate is null then return null; end if;
  select * into l2 from bnx.fx_reference_pair(p_quote, 'CAD', p_date, p_v);
  if l2.rate is null then return null; end if;
  dmin := least(l1.as_of, l2.as_of);
  return jsonb_build_object('rate', trim_scale(bnx.r28_round(bnx.r28_div(l1.rate, l2.rate), 10, 'HALF_EVEN'))::text,
    'quality', case when l1.quality = 'STALE' or l2.quality = 'STALE' or p_date - dmin > 7 then 'STALE' else 'REFERENCE' end,
    'rate_date', dmin, 'source', left('cross via CAD: ' || l1.source || ' / ' || l2.source, 120), 'cross_via', 'CAD',
    'legs', jsonb_build_array(jsonb_build_object('pair', p_base || '/CAD', 'quote_id', l1.quote_id, 'rate_date', l1.as_of),
                              jsonb_build_object('pair', p_quote || '/CAD', 'quote_id', l2.quote_id, 'rate_date', l2.as_of)));
end $$;

-- the reference step of both readers: a pair with CAD reads the Bank's quote; any other pair is derived through CAD from the
-- Bank's two quotes; null when there is none
create function bnx.fx_reference_step(p_base char(3), p_quote char(3), p_date date, p_v bigint) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare o record; x jsonb;
begin
  if p_base <> 'CAD' and p_quote <> 'CAD' then
    x := bnx.fx_reference_cross(p_base, p_quote, p_date, p_v);
    return case when x is null then null else x || '{"inverse": false}' end;
  end if;
  select * into o from bnx.fx_reference_pair(p_base, p_quote, p_date, p_v);
  if o.as_of is null then return null; end if;
  return jsonb_build_object('rate', trim_scale(o.rate)::text,
    'quality', case when o.quality = 'STALE' or p_date - o.as_of > 7 then 'STALE' else 'REFERENCE' end,
    'rate_date', o.as_of, 'quote_id', o.quote_id, 'source', o.source, 'inverse', o.inverse);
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
  x := bnx.fx_reference_step(p_base, p_quote, p_date, p_v);                   -- 9090: 3. reference: the Bank's (via CAD) 
  if x is not null then                                                                                                 -- 9090
    return jsonb_build_object('base', p_base, 'quote', p_quote, 'date', p_date) || x;                                  -- 9090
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
                       and q2.quality = case p_basis when 'settlement' then 'EVIDENCED_SETTLEMENT' when 'tax' then 'TAX' else 'REFERENCE' end
                       and (p_basis in ('settlement', 'tax') or bnx.fx_bank_quote(q2)))                                -- 9090 (N14)
   order by q.recorded_version desc, q.id desc limit 1;
  if miss.id is null then
    if p_basis not in ('settlement', 'tax') then                                                                         -- 9090
      x := bnx.fx_reference_step(p_base, p_quote, p_date, p_v);                                                          -- 9090
      if x is not null then return jsonb_build_object('basis', p_basis) || x; end if;                                    -- 9090
    else                                                                                                                -- 9090
      for inv in select unnest(array[false, true]) loop
        b := case when inv then p_quote else p_base end; c := case when inv then p_base else p_quote end;
        if p_basis = 'settlement' then
          select q.id, q.rate, q.source, q.as_of, q.quality into o from bnx.fx_quote q
           where q.base = b and q.quote = c and q.as_of = p_date and q.quality = 'EVIDENCED_SETTLEMENT' and q.recorded_version <= p_v
             and (q.journal_id is null or bnx.journal_counts_at(q.journal_id, p_v))
           order by q.recorded_version desc, q.id desc limit 1;
        else
          select q.id, q.rate, q.source, q.as_of, q.quality into o from bnx.fx_quote q
           where q.base = b and q.quote = c and q.as_of = p_date and q.quality = 'TAX' and q.recorded_version <= p_v
           order by q.recorded_version desc, q.id desc limit 1;
        end if;
        if found then
          r := case when inv then bnx.r28_round(bnx.r28_div(1, o.rate), 10, 'HALF_EVEN') else o.rate end;
          return jsonb_build_object('basis', p_basis, 'rate', trim_scale(r)::text, 'quality', o.quality,
                   'rate_date', o.as_of, 'quote_id', o.id, 'source', o.source, 'inverse', inv);
        end if;
      end loop;
    end if;                                                                                                             -- 9090
  end if;
  return jsonb_build_object('basis', p_basis, 'rate', null, 'quality', 'MISSING', 'rate_date', null,
                            'quote_id', miss.id, 'source', miss.source, 'holiday', miss.id is not null, 'inverse', false);
end $$;

-- ---------- MODIFY bnx.cmd_record_fx_quote (9067) ----------
-- Owner decision 2026-12-21 (BR-ACC-7): reference rates come only from the Bank of Canada download. A REFERENCE or STALE quote
-- typed by a member is refused (FX_REFERENCE_BANK_ONLY; the Owner sets a rate of their own as an override, cmd_fx_override).
-- MISSING, EVIDENCED_SETTLEMENT and TAX are unchanged. Changed lines "-- 9090".
create or replace function bnx.cmd_record_fx_quote(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; qu text := cmd->>'quality'; r numeric; d date; j uuid; v bigint; nid uuid := gen_random_uuid();
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'record_fx_quote', cmd); if rc is not null then return rc; end if;
  begin d := (cmd->>'as_of')::date; j := (cmd->>'journal_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of or journal_id'); end;
  if d is null or coalesce(qu, '') not in ('REFERENCE','EVIDENCED_SETTLEMENT','MISSING','STALE','TAX')                  -- 9067
     or not exists (select 1 from bnx.currency where code = cmd->>'base') or not exists (select 1 from bnx.currency where code = cmd->>'quote')
     or cmd->>'base' = cmd->>'quote' or coalesce(cmd->>'source', '') !~ '^[A-Za-z0-9][A-Za-z0-9 ._:/-]{0,63}$'
     or (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'base, quote, as_of, quality, source or evidence_ref'); end if;
  if qu = 'MISSING' then
    if cmd ? 'rate' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'a MISSING quote has no rate'); end if;
  else
    r := bnx.fin_dec(cmd->>'rate', 10, 18);
    if r is null or r <= 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'rate'); end if;
  end if;
  if qu in ('REFERENCE','STALE') then                                                                                 -- 9090
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'FX_REFERENCE_BANK_ONLY');                                          -- 9090
  end if;                                                                                                               -- 9090
  if qu = 'EVIDENCED_SETTLEMENT' and not (cmd ? 'evidence_ref' or j is not null) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'a settlement rate needs evidence_ref or journal_id'); end if;
  if j is not null then
    if not bnx.journal_counts_at(j, 9223372036854775807)
       or not exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                       where jl.journal_id = j and bnx.actor_can_post(a, ac.id)) then
      perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  end if;
  v := bnx.next_version();
  insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, journal_id, recorded_by, recorded_version)
  values (nid, cmd->>'base', cmd->>'quote', r, d, cmd->>'source', qu, cmd->'evidence_ref', j, a.member_id, v);
  perform bnx.audit(a, 'record_fx_quote', jsonb_build_object('quote_id', nid), cmd, v);
  return bnx.idem_end(a, 'record_fx_quote', cmd, jsonb_build_object('quote_id', nid, 'ledger_version', v));
end $$;

-- ---------- MODIFY bnx.snapshot_status_reasons (9075) ----------
create or replace function bnx.snapshot_status_reasons(s bnx.report_snapshot) returns text[]
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with x as (select coalesce((select r.depends_on from bnx.report_snapshot_result r where r.snapshot_id = s.id),
                             array['ledger','opening','ownership','fx']) deps,                         -- R-BAL/1: the 9013 set
                    s.report_code = 'R-BAL' rbal,
                    -- the report's own date: the stored result's as-of date (the date the report normalised: a period
                    -- report's end, a tax report's year end), else the saved filters' (R-BAL, reports without a result)
                    coalesce((select (r.result->>'as_of')::date from bnx.report_snapshot_result r where r.snapshot_id = s.id),
                             (s.filters->>'as_of')::date) d,                                                     -- 9090 (N13)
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
                         and (x.d is null or f.as_of <= x.d))                                                                  -- 9090
               or exists (select 1 from bnx.fx_override_event f where f.recorded_version > s.ledger_version
                         and (x.d is null or f.rate_date <= x.d)))                                                             -- 9090
         then 'FX_CHANGED' end,
    case when 'price' = any(x.deps) and exists (select 1 from bnx.valuation val where val.recorded_version > s.ledger_version
                         and val.instrument_id in (select l.instrument_id from bnx.investment_lot l where l.account_currency_id = any(s.projection_account_currency_ids)))
         then 'PRICE_CHANGED' end,
    case when not x.rbal and exists (select 1 from bnx.report_definition rd where rd.report_id = s.report_code
                         and rd.version > coalesce(nullif(split_part(s.report_definition_version, '/', 2), '')::int, 0))
         then 'DEFINITION_CHANGED' end], null)
  from x
$$;

-- ---------- MODIFY bnx.cmd_create_report_snapshot (9076) ----------
-- Fourth review N13: a saved report's filters keep the report's own date as "as_of" (the date it normalised: the result's
-- as-of date, a period report's end, a tax report's year end). 9075/9076 put the raw params after it, so a raw "as_of"
-- (ignored by a period or tax report, or null) replaced it. The params as given stay in bnx.report_snapshot_result. Changed
-- line "-- 9090".
create or replace function bnx.cmd_create_report_snapshot(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); snap uuid := gen_random_uuid(); vnow bigint; v bigint; d date;
        vis uuid[]; req uuid[]; content_acs uuid[]; proj uuid[]; defv text; code text := cmd->>'report_code';
        def bnx.report_definition; deps text[]; params jsonb; res jsonb; dig bytea;
begin
  perform bnx.require(a, 0);
  if code is distinct from 'R-BAL' and not coalesce(code ~ '^RP-[0-9]{2}$', false) then
    perform bnx.fail('REPORT_NOT_IMPLEMENTED', 'P0422', code); end if;
  select version into vnow from bnx.ledger_state;
  begin v := coalesce((cmd->>'ledger_version')::bigint, vnow);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ledger_version'); end;
  if v < 0 or v > vnow then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ledger_version'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  if code = 'R-BAL' then
    select 'R-BAL/' || max(version) into defv from bnx.report_definition where report_id = 'R-BAL';
    d := coalesce((cmd->>'as_of')::date, current_date);
    if cmd ? 'account_currency_ids' then
      select coalesce(array_agg(x::uuid order by x::uuid), '{}') into req from jsonb_array_elements_text(cmd->'account_currency_ids') x;
      if not (req <@ vis) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;   -- no oracle on unseen accounts
    else
      req := array(select unnest(vis) order by 1);
    end if;
    req := array(select x from unnest(req) x where x in (select bnx.pol_scope_filter(a)) order by x);
    content_acs := array(select ac.id from bnx.account_currency ac order by ac.id);
    proj := array(select x from unnest(req) x order by x);
    insert into bnx.report_snapshot(id, report_code, filters_digest, ledger_version, report_definition_version, fx_policy,
      valuation_cutoff, content_account_currency_ids, content_sha256, projection_actor, projection_account_currency_ids,
      projection_sha256, canonicalization, projection_channel, projection_connection_id, projection_requested_acs, filters)
    values (snap, 'R-BAL', bnx.h(jsonb_build_object('as_of', d, 'acs', req)::text), v, defv, '{"mode":"native"}', null,
      content_acs, bnx.h(bnx.balance_rows(content_acs, d, v)::text), a.member_id, proj,
      bnx.h(bnx.balance_rows(proj, d, v)::text), 'jsonb-text/rows-sorted-by-account_currency_id',
      a.channel, a.connection_id, req, jsonb_build_object('as_of', d));
    perform bnx.audit(a, 'create_report_snapshot', jsonb_build_object('snapshot_id', snap), cmd, v);
    return jsonb_build_object('snapshot_id', snap, 'ledger_version', v, 'rows', bnx.balance_rows(proj, d, v), 'definition_version', defv,
                              'projection_sha256', encode(bnx.h(bnx.balance_rows(proj, d, v)::text), 'hex'));
  end if;
  -- 9075: an RP report of the catalog, at the ledger version, with its own params; the scope is everything this audience
  -- sees now (the saved grants); the report's own filters stay in params
  select * into def from bnx.report_definition where report_id = code order by version desc limit 1;
  if def.report_id is null then perform bnx.fail('REPORT_NOT_IMPLEMENTED', 'P0422', code); end if;
  select dd.depends_on into deps from bnx.report_definition_dependency dd where dd.report_id = def.report_id and dd.version = def.version;
  if deps is null then perform bnx.fail('REPORT_NOT_IMPLEMENTED', 'P0422', code); end if;
  params := coalesce(cmd->'params', '{}'::jsonb);
  if jsonb_typeof(params) <> 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'params'); end if;
  params := (params - 'ledger_version') || jsonb_build_object('ledger_version', v);
  if def.query_function = 'bnx.q_report' then params := (params - 'report_code') || jsonb_build_object('report_code', code, 'definition_version', def.version); end if;   -- 9076
  execute format('select %s($1, $2)', def.query_function::regproc) using cred, params into res;
  defv := def.report_id || '/' || def.version;
  begin d := coalesce((res->>'as_of')::date, (params->>'date_to')::date, (params->>'as_of')::date,
                      case when params ? 'tax_year' then make_date((params->>'tax_year')::int, 12, 31) end, current_date);
  exception when others then d := current_date; end;
  proj := array(select x from unnest(vis) x order by x);
  dig := bnx.h(res::text);
  insert into bnx.report_snapshot(id, report_code, filters_digest, ledger_version, report_definition_version, fx_policy,
    valuation_cutoff, content_account_currency_ids, content_sha256, projection_actor, projection_account_currency_ids,
    projection_sha256, canonicalization, projection_channel, projection_connection_id, projection_requested_acs, filters)
  values (snap, code, bnx.h(params::text), v, defv,
    case when 'fx' = any(deps) or params ? 'reporting_currency' then jsonb_build_object('mode', 'converted', 'reporting_currency', coalesce(params->>'reporting_currency', res->>'reporting_currency'))
         else '{"mode":"native"}'::jsonb end,
    case when 'price' = any(deps) then d end, proj, dig, a.member_id, proj, dig, 'jsonb-text/report-result',
    a.channel, a.connection_id, proj, (params - 'ledger_version') || jsonb_build_object('as_of', d));            -- 9090 (N13)
  insert into bnx.report_snapshot_result values (snap, params, res, dig, deps, v);
  perform bnx.audit(a, 'create_report_snapshot', jsonb_build_object('snapshot_id', snap, 'report_code', code), cmd, v);
  return jsonb_build_object('snapshot_id', snap, 'ledger_version', v, 'rows', '[]'::jsonb, 'definition_version', defv,
                            'report_code', code, 'result', res, 'result_sha256', encode(dig, 'hex'), 'projection_sha256', encode(dig, 'hex'));
end $$;

select bnx.apply_grants();

reset role;
