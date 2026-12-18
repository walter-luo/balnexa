-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9078_v2_recurring_series.sql -- BR V2.1 WP9 (CR-07, D5): recurring charges and upcoming bills (BR-RCR-1..3), report RP-20
-- and the PWA Home Upcoming list (BR-RPT-6, BR-PWA-4); AT-BR-S37 and RP-20 of AT-BR-S19. docs/v2/WP9_Reports.md.
-- A series is proposed (by an AI connection or in the app) from posted charges and, optionally, documents; it does nothing
-- until the Owner confirms it in the batch review. An expected occurrence is a forecast: no journal line, no balance
-- (BR-RCR-2, BR-ACC-12). The actual charge posts through normal intake by its own event type; the worker tick then matches
-- it to its series (the posted journal is never changed), flags a charge outside the tolerance and a missed occurrence once
-- each, and keeps one reminder per occurrence within the lead time (BR-RCR-3). Dates are calendar days in the household time
-- zone of the financial policy (BR-GEN-6, default America/Toronto); a tick at instant T works on the local date of T.
-- Defaults when a proposal names none (Owner decision card, standard option): tolerance 10 %, grace 5 days, lead 7 days.
--   NEW    bnx.recurring_series (append-only): what was proposed, with its source charges and documents.
--   NEW    bnx.recurring_series_event (append-only): PROPOSED, CONFIRMED (with the Owner's terms), REJECTED, PAUSED, RESUMED, ENDED.
--   NEW    bnx.recurring_match (append-only): an actual charge matched to one occurrence of a series, once.
--   NEW    bnx.recurring_flag (append-only): OUT_OF_TOLERANCE or MISSED, once per occurrence and kind.
--   NEW    bnx.recurring_reminder: one per occurrence; closed once (MATCHED, MISSED, PAUSED, ENDED) and never changed again.
--   NEW    bnx.q_recurring_candidates, bnx.cmd_propose_recurring_series, bnx.q_recurring_series (fin.recurring.*: AI and app),
--          bnx.cmd_review_recurring_series (the Owner's batch confirmation), bnx.cmd_set_recurring_series_status (Owner:
--          pause, resume, end), bnx.q_upcoming (Home Upcoming), bnx.wrk_recurring_tick (worker; the Worker calls it on
--          its backstop ticks, every three hours).
--   NEW    report definition RP-20/1 on bnx.q_report, its label and dependency classes; builder bnx.rpt_b20.
--   MODIFY bnx.q_report (9076): RP-20 (a point report; as_of defaults to today in the household time zone; filters status
--          and category_id).
-- Expand-only.
set role bnx_definer;

-- ================================================================================================================ tables
create table bnx.recurring_series(id uuid primary key default gen_random_uuid(),
  account_currency_id uuid not null references bnx.account_currency,
  payee text not null check (length(btrim(payee)) between 1 and 120), payee_key text not null check (payee_key <> ''),
  category_id uuid references bnx.ledger_account,
  cadence text not null check (cadence in ('weekly','monthly','quarterly','annual','interval')),
  interval_days int check (interval_days between 1 and 366), anchor_day int check (anchor_day between 1 and 31),
  first_due date not null, expected_amount numeric(20,4) not null check (expected_amount > 0),
  tolerance_pct numeric(5,2) not null check (tolerance_pct between 0 and 100),
  grace_days int not null check (grace_days between 0 and 60), lead_days int not null check (lead_days between 0 and 60),
  source_journal_ids uuid[] not null default '{}', source_document_ids uuid[] not null default '{}',
  proposed_by uuid not null references bnx.member, proposed_connection_id uuid, proposed_at timestamptz not null default now(),
  check ((cadence = 'interval') = (interval_days is not null)),
  check ((cadence in ('monthly','quarterly','annual')) = (anchor_day is not null)));
create trigger t_append_only before update or delete on bnx.recurring_series for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('recurring_series','E');

create table bnx.recurring_series_event(series_id uuid not null references bnx.recurring_series, seq int not null,
  kind text not null check (kind in ('PROPOSED','CONFIRMED','REJECTED','PAUSED','RESUMED','ENDED')),
  terms jsonb not null default '{}' check (jsonb_typeof(terms) = 'object'),
  by_member uuid not null references bnx.member, at timestamptz not null default now(), primary key (series_id, seq));
create trigger t_append_only before update or delete on bnx.recurring_series_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('recurring_series_event','E');

create table bnx.recurring_match(series_id uuid not null references bnx.recurring_series, due_date date not null,
  journal_id uuid not null unique references bnx.journal_entry, charge_date date not null, amount numeric(20,4) not null,
  within_tolerance boolean not null, matched_on date not null, matched_at timestamptz not null, primary key (series_id, due_date));
create trigger t_append_only before update or delete on bnx.recurring_match for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('recurring_match','E');

create table bnx.recurring_flag(series_id uuid not null references bnx.recurring_series, due_date date not null,
  kind text not null check (kind in ('OUT_OF_TOLERANCE','MISSED')), journal_id uuid references bnx.journal_entry,
  amount numeric(20,4), raised_on date not null, raised_at timestamptz not null, primary key (series_id, due_date, kind));
create trigger t_append_only before update or delete on bnx.recurring_flag for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('recurring_flag','E');

create table bnx.recurring_reminder(series_id uuid not null references bnx.recurring_series, due_date date not null,
  opened_on date not null, opened_at timestamptz not null, closed_on date, closed_at timestamptz,
  closed_reason text check (closed_reason in ('MATCHED','MISSED','PAUSED','ENDED')), primary key (series_id, due_date),
  check ((closed_on is null) = (closed_reason is null) and (closed_on is null) = (closed_at is null)));
-- a reminder is closed once and never changed otherwise; it is never deleted
create function bnx.trg_rcr_reminder_close() returns trigger
language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if tg_op <> 'UPDATE' or old.closed_on is not null
     or (new.series_id, new.due_date, new.opened_on, new.opened_at) is distinct from (old.series_id, old.due_date, old.opened_on, old.opened_at) then
    raise exception 'recurring_reminder: a reminder is closed once and is never changed otherwise' using errcode = 'P0409';
  end if;
  return new;
end $$;
create trigger t_close_once before update or delete on bnx.recurring_reminder for each row execute function bnx.trg_rcr_reminder_close();
insert into bnx.table_class values ('recurring_reminder','M');

-- ================================================================================================================ helpers
-- the payee key: the description in lower case without digits, punctuation and repeated spaces ("StreamCo #1234" = "streamco")
create function bnx.rcr_payee_key(p text) returns text
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select btrim(regexp_replace(lower(coalesce(p, '')), '[0-9[:punct:][:space:]]+', ' ', 'g'))
$$;

-- the occurrences of a schedule in [p_from, p_to]: weekly and interval count days from the first due date; monthly,
-- quarterly and annual step months from it, on the anchor day or the last day of a shorter month (31 = every month end)
create function bnx.rcr_dates(p_cad text, p_int int, p_anchor int, p_first date, p_from date, p_to date) returns setof date
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select o.due from (
    select case when p_cad in ('weekly', 'interval') then p_first + k * (case when p_cad = 'weekly' then 7 else p_int end)
                else make_date(extract(year from m.m)::int, extract(month from m.m)::int,
                               least(p_anchor, extract(day from (m.m + interval '1 month - 1 day'))::int)) end due
      from generate_series(0, case when p_cad in ('weekly', 'interval')
                                   then greatest(0, (p_to - p_first) / (case when p_cad = 'weekly' then 7 else p_int end)) + 1
                                   else greatest(0, ((extract(year from p_to) - extract(year from p_first)) * 12
                                                     + extract(month from p_to) - extract(month from p_first))::int
                                                    / (case p_cad when 'monthly' then 1 when 'quarterly' then 3 else 12 end)) + 1 end) k
      cross join lateral (select date_trunc('month', p_first::timestamp) + make_interval(months => k * (case p_cad when 'monthly' then 1
                                                                                                  when 'quarterly' then 3 else 12 end)) m) m
     where p_cad in ('weekly', 'interval', 'monthly', 'quarterly', 'annual')) o
   where o.due >= greatest(p_first, p_from) and o.due <= p_to
   order by o.due
$$;

-- every series as it stands now: the Owner's confirmed terms over the proposal, the status of the last event, and the first
-- occurrence that counts (the first due date, or the date the series was resumed from)
create function bnx.rcr_current() returns table(id uuid, account_currency_id uuid, payee text, payee_key text, cadence text,
  interval_days int, anchor_day int, first_due date, start_due date, expected_amount numeric, tolerance_pct numeric, grace_days int,
  lead_days int, category_id uuid, status text, source_journal_ids uuid[], source_document_ids uuid[], proposed_by uuid,
  proposed_connection_id uuid, proposed_at timestamptz, last_event_at timestamptz)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select s.id, s.account_currency_id, s.payee, s.payee_key, s.cadence, s.interval_days, s.anchor_day,
         coalesce((c.terms->>'first_due')::date, s.first_due),
         greatest(coalesce((c.terms->>'first_due')::date, s.first_due), coalesce((r.terms->>'next_due')::date, '-infinity'::date)),
         coalesce((c.terms->>'expected_amount')::numeric, s.expected_amount), coalesce((c.terms->>'tolerance_pct')::numeric, s.tolerance_pct),
         coalesce((c.terms->>'grace_days')::int, s.grace_days), coalesce((c.terms->>'lead_days')::int, s.lead_days),
         coalesce((c.terms->>'category_id')::uuid, s.category_id),
         case e.kind when 'PROPOSED' then 'PROPOSED' when 'CONFIRMED' then 'ACTIVE' when 'RESUMED' then 'ACTIVE' when 'PAUSED' then 'PAUSED'
                     when 'ENDED' then 'ENDED' else 'REJECTED' end,
         s.source_journal_ids, s.source_document_ids, s.proposed_by, s.proposed_connection_id, s.proposed_at, e.at
    from bnx.recurring_series s
    cross join lateral (select x.kind, x.at from bnx.recurring_series_event x where x.series_id = s.id order by x.seq desc limit 1) e
    left join lateral (select x.terms from bnx.recurring_series_event x where x.series_id = s.id and x.kind = 'CONFIRMED'
                        order by x.seq desc limit 1) c on true
    left join lateral (select x.terms from bnx.recurring_series_event x where x.series_id = s.id and x.kind = 'RESUMED'
                        order by x.seq desc limit 1) r on true
$$;

-- the charges of an account-currency at ledger version V, dated on or before D: journals that pay out of it (its lines
-- below zero) and spend (expense lines, net, above zero); the amount is what left the account-currency (a mortgage payment
-- is the whole payment, principal and interest), the payee key is that of the description
create function bnx.rcr_charges(p_ac uuid, p_v bigint, p_to date)
returns table(journal_id uuid, charge_date date, amount numeric, payee_key text, description text, economic_type text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select je.id, je.transaction_date, -sum(pl.amount), bnx.rcr_payee_key(je.description), je.description, je.economic_type::text
    from bnx.account_currency ac
    join bnx.journal_line pl on pl.ledger_account_id = ac.ledger_account_id and pl.amount < 0
    join bnx.journal_entry je on je.id = pl.journal_id and je.transaction_date <= p_to
    join bnx.visible_at(p_v) z on z.journal_id = je.id
   where ac.id = p_ac
     and (select sum(jl.amount) from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
           where jl.journal_id = je.id and la.kind = 'expense') > 0
   group by je.id, je.transaction_date, je.description, je.economic_type
$$;

-- a schedule a list of charge dates follows: weekly (7 days), monthly, quarterly or annual on one anchor day (31 when every
-- date is a month end); at least three dates, two for annual. None when the dates are irregular.
create function bnx.rcr_cadence(p_ds date[]) returns table(cadence text, interval_days int, anchor_day int)
language plpgsql immutable set search_path = pg_catalog, pg_temp as $$
declare n int := coalesce(cardinality(p_ds), 0); i int; anc int; step int; ok boolean; mends boolean := true; dd date;
begin
  if n < 2 then return; end if;
  ok := n >= 3;
  for i in 2..n loop if p_ds[i] - p_ds[i - 1] <> 7 then ok := false; end if; end loop;
  if ok then cadence := 'weekly'; interval_days := null; anchor_day := null; return next; return; end if;
  foreach dd in array p_ds loop
    if dd <> (date_trunc('month', dd::timestamp) + interval '1 month - 1 day')::date then mends := false; end if;
  end loop;
  anc := case when mends then 31 else (select max(extract(day from x))::int from unnest(p_ds) x) end;
  foreach step in array array[1, 3, 12] loop
    ok := n >= case when step = 12 then 2 else 3 end;
    for i in 1..n loop
      if extract(day from p_ds[i])::int <> least(anc, extract(day from (date_trunc('month', p_ds[i]::timestamp) + interval '1 month - 1 day'))::int)
         or (i > 1 and ((extract(year from p_ds[i]) - extract(year from p_ds[i - 1])) * 12
                        + extract(month from p_ds[i]) - extract(month from p_ds[i - 1]))::int <> step) then ok := false; end if;
    end loop;
    if ok then
      cadence := case step when 1 then 'monthly' when 3 then 'quarterly' else 'annual' end; interval_days := null; anchor_day := anc;
      return next; return;
    end if;
  end loop;
end $$;

create function bnx.rcr_today() returns date
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select (now() at time zone coalesce((bnx.financial_policy_current()).household_timezone, 'America/Toronto'))::date
$$;

-- one series as a row of the lists (q_recurring_series, the Review screen)
create function bnx.rcr_row(p_s uuid, p_vis uuid[], p_lang text) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('series_id', s.id, 'status', lower(s.status), 'payee', s.payee, 'account_currency_id', s.account_currency_id,
           'account_label', acc.label, 'currency', ac.currency, 'category_id', s.category_id,
           'category', case when s.category_id is not null then bnx.rpt_cat_label(s.category_id, p_lang, (select version from bnx.ledger_state)) end,
           'cadence', s.cadence, 'interval_days', s.interval_days, 'anchor_day', s.anchor_day, 'first_due', s.first_due,
           'start_due', s.start_due, 'expected_amount', bnx.rpt_m(s.expected_amount, ac.currency),
           'tolerance_pct', trim_scale(s.tolerance_pct)::text, 'grace_days', s.grace_days, 'lead_days', s.lead_days,
           'source_journal_ids', to_jsonb(array(select j from unnest(s.source_journal_ids) j
                                                 where bnx.rpt_jvis(j, p_vis, array[s.account_currency_id]) order by j)),
           'source_document_count', cardinality(s.source_document_ids),
           'proposed_by', case when s.proposed_connection_id is not null then 'ai' else 'app' end, 'proposed_at', s.proposed_at)
    from bnx.rcr_current() s join bnx.account_currency ac on ac.id = s.account_currency_id join bnx.account acc on acc.id = ac.account_id
   where s.id = p_s
$$;

-- the terms of a proposal or of the Owner's confirmation, checked; a key that is absent stays absent
create function bnx.rcr_terms(t jsonb, p_cur text) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare r jsonb := '{}'; amt numeric; mu int;
begin
  begin
    if t ? 'expected_amount' then
      amt := (t->>'expected_amount')::numeric; select minor_units into mu from bnx.currency where code = p_cur;
      if amt is null or amt <= 0 or amt <> round(amt, mu) then raise exception 'amount'; end if;
      r := r || jsonb_build_object('expected_amount', amt::text);
    end if;
    if t ? 'tolerance_pct' then
      if (t->>'tolerance_pct')::numeric is null or (t->>'tolerance_pct')::numeric not between 0 and 100 then raise exception 'tolerance'; end if;
      r := r || jsonb_build_object('tolerance_pct', ((t->>'tolerance_pct')::numeric)::text);
    end if;
    if t ? 'grace_days' then
      if (t->>'grace_days')::int is null or (t->>'grace_days')::int not between 0 and 60 then raise exception 'grace'; end if;
      r := r || jsonb_build_object('grace_days', (t->>'grace_days')::int);
    end if;
    if t ? 'lead_days' then
      if (t->>'lead_days')::int is null or (t->>'lead_days')::int not between 0 and 60 then raise exception 'lead'; end if;
      r := r || jsonb_build_object('lead_days', (t->>'lead_days')::int);
    end if;
    if t ? 'category_id' then
      if not exists (select 1 from bnx.ledger_account la where la.id = (t->>'category_id')::uuid and la.kind = 'expense' and la.currency = p_cur) then
        raise exception 'category'; end if;
      r := r || jsonb_build_object('category_id', t->>'category_id');
    end if;
    if t ? 'first_due' then r := r || jsonb_build_object('first_due', ((t->>'first_due')::date)::text); end if;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'expected_amount, tolerance_pct, grace_days, lead_days, category_id or first_due');
  end;
  return r;
end $$;

-- ================================================================================================================ AI and app
-- Recurring charges the posted history shows (BR-RCR-1): per account-currency and payee key, charges on a regular schedule
-- with amounts within 10 % of their median. Parameters, all optional: date_from, date_to (default: 400 days to today in the
-- household time zone), account_currency_id, ledger_version. A candidate names the series that already covers it, if any;
-- it is a suggestion for a proposal and never a series.
create function bnx.q_recurring_candidates(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d0 date; d1 date; acf uuid; vis uuid[]; sc uuid[]; g record; cd record;
        nd date; med numeric; out_ jsonb := '[]'; ex record;
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin
    d1 := coalesce((q->>'date_to')::date, bnx.rcr_today()); d0 := coalesce((q->>'date_from')::date, d1 - 400);
    acf := (q->>'account_currency_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'parameters'); end;
  if d0 > d1 or d1 - d0 > 3700 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date range'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  sc := array(select x from unnest(vis) x where acf is null or x = acf);
  for g in
    select c.ac, c.payee_key, min(c.description) payee, array_agg(c.journal_id order by c.charge_date, c.journal_id) js,
           array_agg(c.charge_date order by c.charge_date, c.journal_id) ds, array_agg(c.amount order by c.charge_date, c.journal_id) am,
           (select ac.currency from bnx.account_currency ac where ac.id = c.ac) cur
      from (select x.ac, ch.* from unnest(sc) x(ac) cross join lateral bnx.rcr_charges(x.ac, v, d1) ch
             where ch.charge_date >= d0 and bnx.rpt_jvis(ch.journal_id, vis, array[x.ac])) c
     group by c.ac, c.payee_key order by c.ac, c.payee_key
  loop
    select * into cd from bnx.rcr_cadence(g.ds);
    continue when cd.cadence is null;
    select percentile_cont(0.5) within group (order by x) into med from unnest(g.am) x;
    continue when exists (select 1 from unnest(g.am) x where abs(x - med) > med * 0.10);
    nd := (select o from bnx.rcr_dates(cd.cadence, cd.interval_days, cd.anchor_day, g.ds[1], g.ds[cardinality(g.ds)] + 1,
                                       g.ds[cardinality(g.ds)] + 400) o limit 1);
    select s.id, s.status into ex from bnx.rcr_current() s
     where s.account_currency_id = g.ac and s.payee_key = g.payee_key and s.cadence = cd.cadence
     order by (s.status = 'REJECTED'), s.proposed_at desc limit 1;
    out_ := out_ || jsonb_build_object('account_currency_id', g.ac, 'currency', g.cur, 'payee', g.payee, 'payee_key', g.payee_key,
              'cadence', cd.cadence, 'interval_days', cd.interval_days, 'anchor_day', cd.anchor_day, 'charges', cardinality(g.js),
              'first_charge', g.ds[1], 'last_charge', g.ds[cardinality(g.ds)], 'next_due', nd,
              'expected_amount', bnx.rpt_m(g.am[cardinality(g.am)], g.cur), 'source_journal_ids', to_jsonb(g.js),
              'series_id', ex.id, 'series_status', lower(ex.status));
  end loop;
  return jsonb_build_object('ledger_version', v, 'date_from', d0, 'date_to', d1, 'candidates', out_,
    'note', 'suggestions from posted charges; a series exists only after a proposal that the Owner confirms in the app');
end $$;

-- Propose a recurring series (BR-RCR-1). account_currency_id, payee, cadence (weekly | monthly | quarterly | annual | interval
-- with interval_days), first_due (an occurrence: monthly, quarterly and annual fall on anchor_day, default the day of
-- first_due, 31 = every month end), expected_amount, and the evidence: source_journal_ids (posted payments from that
-- account-currency to the payee, seen by the proposer) and/or source_document_ids. Optional: category_id (default: the one
-- category of the source charges), tolerance_pct (10), grace_days (5), lead_days (7). The same account-currency, payee and
-- cadence while a series is proposed, active or paused returns that series (duplicate = true) and adds nothing.
create function bnx.cmd_propose_recurring_series(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; v_ac uuid; v_cad text; v_iv int; v_anc int; v_fd date; v_payee text; v_pk text;
        v_cur text; v_cat uuid; v_js uuid[]; v_ds uuid[]; v_vis uuid[]; t jsonb; ex record; sid uuid; r jsonb;
begin
  perform bnx.require(a, 1);
  rc := bnx.idem_begin(a, 'propose_recurring_series', cmd); if rc is not null then return rc; end if;
  select version into v from bnx.ledger_state;
  begin
    v_ac := (cmd->>'account_currency_id')::uuid; v_cad := cmd->>'cadence'; v_iv := (cmd->>'interval_days')::int;
    v_anc := (cmd->>'anchor_day')::int; v_fd := (cmd->>'first_due')::date; v_cat := (cmd->>'category_id')::uuid;
    v_js := array(select distinct x::uuid from jsonb_array_elements_text(coalesce(cmd->'source_journal_ids', '[]')) x);
    v_ds := array(select distinct x::uuid from jsonb_array_elements_text(coalesce(cmd->'source_document_ids', '[]')) x);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'parameters'); end;
  v_vis := array(select bnx.actor_visible_acs(a));
  if v_ac is null or not v_ac = any(v_vis) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  select ac.currency into v_cur from bnx.account_currency ac where ac.id = v_ac;
  v_payee := btrim(coalesce(cmd->>'payee', '')); v_pk := bnx.rcr_payee_key(v_payee);
  if length(v_payee) not between 1 and 120 or v_pk = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'payee'); end if;
  if v_cad is null or v_cad not in ('weekly', 'monthly', 'quarterly', 'annual', 'interval') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'cadence'); end if;
  if (v_cad = 'interval') <> (v_iv is not null) or coalesce(v_iv, 1) not between 1 and 366 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'interval_days'); end if;
  if v_fd is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'first_due'); end if;
  v_anc := case when v_cad in ('monthly', 'quarterly', 'annual') then coalesce(v_anc, extract(day from v_fd)::int) end;
  if coalesce(v_anc, 1) not between 1 and 31 or not exists (select 1 from bnx.rcr_dates(v_cad, v_iv, v_anc, v_fd, v_fd, v_fd)) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'first_due is not on the schedule (anchor_day)'); end if;
  if not cmd ? 'expected_amount' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'expected_amount'); end if;
  t := bnx.rcr_terms(cmd - 'first_due', v_cur);
  if cardinality(v_js) + cardinality(v_ds) = 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'source_journal_ids or source_document_ids'); end if;
  -- every source charge is posted, seen by the proposer, and a payment from this account-currency to this payee
  if exists (select 1 from unnest(v_js) j
              where not exists (select 1 from bnx.rcr_charges(v_ac, v, 'infinity') c where c.journal_id = j and c.payee_key = v_pk)
                 or not bnx.rpt_jvis(j, v_vis, array[v_ac])) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'source_journal_ids (posted payments from the account-currency to the payee)'); end if;
  if (select count(*) from bnx.document d where d.id = any(v_ds)) <> cardinality(v_ds) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'source_document_ids'); end if;
  if v_cat is null and cardinality(v_js) > 0 then
    select min(jl.ledger_account_id::text)::uuid into v_cat from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
     where jl.journal_id = any(v_js) and la.kind = 'expense' having count(distinct jl.ledger_account_id) = 1;
  end if;
  select s.id, s.status into ex from bnx.rcr_current() s
   where s.account_currency_id = v_ac and s.payee_key = v_pk and s.cadence = v_cad and s.status in ('PROPOSED', 'ACTIVE', 'PAUSED') limit 1;
  if ex.id is not null then
    return bnx.idem_end(a, 'propose_recurring_series', cmd, jsonb_build_object('series_id', ex.id, 'status', lower(ex.status), 'duplicate', true));
  end if;
  insert into bnx.recurring_series(account_currency_id, payee, payee_key, category_id, cadence, interval_days, anchor_day, first_due,
                                   expected_amount, tolerance_pct, grace_days, lead_days, source_journal_ids, source_document_ids,
                                   proposed_by, proposed_connection_id)
  values (v_ac, v_payee, v_pk, v_cat, v_cad, v_iv, v_anc, v_fd, (t->>'expected_amount')::numeric, coalesce((t->>'tolerance_pct')::numeric, 10),
          coalesce((t->>'grace_days')::int, 5), coalesce((t->>'lead_days')::int, 7), v_js, v_ds, a.member_id, a.connection_id)
  returning id into sid;
  insert into bnx.recurring_series_event(series_id, seq, kind, by_member) values (sid, 1, 'PROPOSED', a.member_id);
  perform bnx.audit(a, 'propose_recurring_series', jsonb_build_object('series_id', sid, 'account_currency_id', v_ac, 'cadence', v_cad), cmd, null);
  r := jsonb_build_object('series_id', sid, 'status', 'proposed', 'duplicate', false);
  return bnx.idem_end(a, 'propose_recurring_series', cmd, r);
end $$;

-- The series the reader sees, one row each (BR-RCR-1). Optional: status (proposed | active | paused | ended | rejected),
-- account_currency_id, lang. The Review screen lists the proposed ones for the Owner's batch confirmation.
create function bnx.q_recurring_series(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); vis uuid[]; stf text := q->>'status'; acf uuid; lang text := coalesce(q->>'lang', 'en'); r jsonb;
begin
  perform bnx.require(a, 0);
  begin acf := (q->>'account_currency_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id'); end;
  if stf is not null and stf not in ('proposed', 'active', 'paused', 'ended', 'rejected') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'status'); end if;
  if lang not in ('en', 'zh-Hans') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'lang'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  select coalesce(jsonb_agg(bnx.rcr_row(s.id, vis, lang) order by s.proposed_at, s.id), '[]') into r
    from bnx.rcr_current() s where s.account_currency_id = any(vis) and (acf is null or s.account_currency_id = acf)
                               and (stf is null or lower(s.status) = stf);
  return jsonb_build_object('series', r, 'household_today', bnx.rcr_today());
end $$;

-- The Owner's batch review of proposed series (BR-RCR-1): decisions [{series_id, decision confirm | reject, and for confirm
-- optionally expected_amount, tolerance_pct, grace_days, lead_days, category_id, first_due}]. All or nothing; only a proposed
-- series can be decided. Nothing is a series until it is confirmed here, in the app.
create function bnx.cmd_review_recurring_series(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; role text; x jsonb; s record; t jsonb; res jsonb := '[]'; vis uuid[]; cur text; ids uuid[] := '{}';
        sid uuid; fd date;
begin
  role := bnx.require(a, 2);
  if role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'review_recurring_series', cmd); if rc is not null then return rc; end if;
  if jsonb_typeof(cmd->'decisions') is distinct from 'array' or jsonb_array_length(cmd->'decisions') not between 1 and 100 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'decisions'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.recurring'));
  vis := array(select bnx.actor_visible_acs(a));
  for x in select e from jsonb_array_elements(cmd->'decisions') e loop
    begin sid := (x->>'series_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'series_id'); end;
    if sid is null or sid = any(ids) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'series_id'); end if;
    ids := ids || sid;
    select c.* into s from bnx.rcr_current() c where c.id = sid;
    if s.id is null or not s.account_currency_id = any(vis) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
    if s.status <> 'PROPOSED' then perform bnx.fail('PROPOSAL_NOT_OPEN', 'P0409', lower(s.status)); end if;
    if x->>'decision' = 'confirm' then
      select ac.currency into cur from bnx.account_currency ac where ac.id = s.account_currency_id;
      t := bnx.rcr_terms(x - 'series_id' - 'decision', cur);
      if t ? 'first_due' then
        fd := (t->>'first_due')::date;
        if not exists (select 1 from bnx.rcr_dates(s.cadence, s.interval_days, s.anchor_day, fd, fd, fd)) then
          perform bnx.fail('VALIDATION_FAILED', 'P0422', 'first_due is not on the schedule (anchor_day)'); end if;
      end if;
      insert into bnx.recurring_series_event(series_id, seq, kind, terms, by_member)
      values (sid, (select max(seq) + 1 from bnx.recurring_series_event where series_id = sid), 'CONFIRMED', t, a.member_id);
      res := res || jsonb_build_object('series_id', sid, 'status', 'active');
    elsif x->>'decision' = 'reject' then
      insert into bnx.recurring_series_event(series_id, seq, kind, by_member)
      values (sid, (select max(seq) + 1 from bnx.recurring_series_event where series_id = sid), 'REJECTED', a.member_id);
      res := res || jsonb_build_object('series_id', sid, 'status', 'rejected');
    else
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'decision');
    end if;
  end loop;
  perform bnx.audit(a, 'review_recurring_series', jsonb_build_object('decisions', res), cmd, null);
  return bnx.idem_end(a, 'review_recurring_series', cmd, jsonb_build_object('results', res));
end $$;

-- The Owner pauses, resumes or ends a series (BR-RCR-3): series_id, status paused | active | ended; resuming counts from
-- next_due (an occurrence; default the first one on or after today in the household time zone). Ended is final.
create function bnx.cmd_set_recurring_series_status(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; role text; s record; to_ text := cmd->>'status'; nd date; k text; t jsonb := '{}';
begin
  role := bnx.require(a, 2);
  if role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'set_recurring_series_status', cmd); if rc is not null then return rc; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.recurring'));
  begin
    select c.* into s from bnx.rcr_current() c where c.id = (cmd->>'series_id')::uuid;
    nd := (cmd->>'next_due')::date;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'series_id or next_due'); end;
  if s.id is null or not s.account_currency_id in (select bnx.actor_visible_acs(a)) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if to_ is null or to_ not in ('paused', 'active', 'ended') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'status'); end if;
  if s.status in ('PROPOSED', 'REJECTED', 'ENDED') or lower(s.status) = to_ then
    perform bnx.fail('SERIES_STATE', 'P0409', lower(s.status) || ' -> ' || to_); end if;
  if to_ = 'active' then
    nd := coalesce(nd, (select o from bnx.rcr_dates(s.cadence, s.interval_days, s.anchor_day, s.first_due, greatest(s.first_due, bnx.rcr_today()),
                                                     greatest(s.first_due, bnx.rcr_today()) + 400) o limit 1));
    if nd is null or not exists (select 1 from bnx.rcr_dates(s.cadence, s.interval_days, s.anchor_day, s.first_due, nd, nd)) then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'next_due is not on the schedule'); end if;
    t := jsonb_build_object('next_due', nd::text);
  end if;
  k := case to_ when 'paused' then 'PAUSED' when 'active' then 'RESUMED' else 'ENDED' end;
  insert into bnx.recurring_series_event(series_id, seq, kind, terms, by_member)
  values (s.id, (select max(seq) + 1 from bnx.recurring_series_event where series_id = s.id), k, t, a.member_id);
  perform bnx.audit(a, 'set_recurring_series_status', jsonb_build_object('series_id', s.id, 'status', to_) || t, cmd, null);
  return bnx.idem_end(a, 'set_recurring_series_status', cmd, jsonb_build_object('series_id', s.id, 'status', to_) || t);
end $$;

-- Home Upcoming (BR-RCR-3, BR-RPT-6): the open reminders of active series the reader sees, by due date. The worker tick opens
-- a reminder once per occurrence within the lead time and closes it when the charge is matched, the occurrence is flagged
-- missed or the series ends; a paused series shows none. Optional: lang.
create function bnx.q_upcoming(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); vis uuid[]; lang text := coalesce(q->>'lang', 'en'); v bigint; items jsonb; tot jsonb;
begin
  perform bnx.require(a, 0);
  if lang not in ('en', 'zh-Hans') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'lang'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  select version into v from bnx.ledger_state;
  with u as (select s.id, s.payee, s.account_currency_id, s.category_id, s.expected_amount, r.due_date, r.opened_on, ac.currency, acc.label
               from bnx.recurring_reminder r join bnx.rcr_current() s on s.id = r.series_id
               join bnx.account_currency ac on ac.id = s.account_currency_id join bnx.account acc on acc.id = ac.account_id
              where r.closed_on is null and s.status = 'ACTIVE' and r.due_date >= s.start_due and s.account_currency_id = any(vis))
  select coalesce(jsonb_agg(jsonb_build_object('series_id', u.id, 'payee', u.payee, 'account_currency_id', u.account_currency_id,
           'account_label', u.label, 'currency', u.currency,
           'category', case when u.category_id is not null then bnx.rpt_cat_label(u.category_id, lang, v) end,
           'due_date', u.due_date, 'expected_amount', bnx.rpt_m(u.expected_amount, u.currency), 'reminded_on', u.opened_on)
           order by u.due_date, u.payee, u.id), '[]'),
         coalesce((select jsonb_object_agg(z.currency, jsonb_build_object('count', z.n, 'expected', bnx.rpt_m(z.s, z.currency)))
                     from (select currency, count(*) n, sum(expected_amount) s from u group by currency) z), '{}')
    into items, tot from u;
  return jsonb_build_object('items', items, 'totals', tot, 'household_today', bnx.rcr_today(),
    'note', 'expected charges are forecasts: nothing is posted or paid from this list');
end $$;

-- ================================================================================================================ worker
-- The recurring tick (BR-RCR-2/3): at instant now (default the current time), on the local date of now in the household
-- time zone, for each active series: match the charges posted for it (each to the nearest open occurrence within the grace
-- days, once; the journal is not changed), flag a matched charge outside the tolerance and an occurrence with no charge by
-- the end of its grace days (once each, with an Owner notification), close the reminders of matched and missed occurrences,
-- and open a reminder for each open occurrence within the lead time (once). An ended series closes its open reminders.
create function bnx.wrk_recurring_tick(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare at_ timestamptz; tz text; ld date; v bigint; r_s record; r_c record; v_due date; tol numeric; k int;
        n_match int := 0; n_flag int := 0; n_open int := 0; n_close int := 0;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  if jsonb_typeof(p) is distinct from 'object' or exists (select 1 from jsonb_object_keys(p) x where x <> 'now') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'now'); end if;
  begin at_ := coalesce((p->>'now')::timestamptz, now()); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'now'); end;
  perform pg_advisory_xact_lock(hashtext('bnx.recurring'));
  tz := coalesce((bnx.financial_policy_current()).household_timezone, 'America/Toronto');
  ld := (at_ at time zone tz)::date;
  select version into v from bnx.ledger_state;
  for r_s in select * from bnx.rcr_current() c where c.status in ('ACTIVE', 'ENDED') order by c.proposed_at, c.id loop
    if r_s.status = 'ENDED' then
      update bnx.recurring_reminder set closed_on = ld, closed_at = at_, closed_reason = 'ENDED' where series_id = r_s.id and closed_on is null;
      get diagnostics k = row_count; n_close := n_close + k;
      continue;
    end if;
    tol := round(r_s.expected_amount * r_s.tolerance_pct / 100, 4);
    -- 1. match: each new charge to the nearest open occurrence within the grace days (the earlier one on a tie)
    for r_c in select c.* from bnx.rcr_charges(r_s.account_currency_id, v, ld) c
                where c.payee_key = r_s.payee_key and c.charge_date >= r_s.start_due - r_s.grace_days
                  and not exists (select 1 from bnx.recurring_match m where m.journal_id = c.journal_id)
                order by c.charge_date, c.journal_id loop
      v_due := (select o from bnx.rcr_dates(r_s.cadence, r_s.interval_days, r_s.anchor_day, r_s.first_due,
                                            greatest(r_s.start_due, r_c.charge_date - r_s.grace_days), r_c.charge_date + r_s.grace_days) o
                 where not exists (select 1 from bnx.recurring_match m where m.series_id = r_s.id and m.due_date = o)
                   and not exists (select 1 from bnx.recurring_flag f where f.series_id = r_s.id and f.due_date = o and f.kind = 'MISSED')
                 order by abs(o - r_c.charge_date), o limit 1);
      continue when v_due is null;
      insert into bnx.recurring_match(series_id, due_date, journal_id, charge_date, amount, within_tolerance, matched_on, matched_at)
      values (r_s.id, v_due, r_c.journal_id, r_c.charge_date, r_c.amount, abs(r_c.amount - r_s.expected_amount) <= tol, ld, at_);
      n_match := n_match + 1;
      if abs(r_c.amount - r_s.expected_amount) > tol then
        insert into bnx.recurring_flag(series_id, due_date, kind, journal_id, amount, raised_on, raised_at)
        values (r_s.id, v_due, 'OUT_OF_TOLERANCE', r_c.journal_id, r_c.amount, ld, at_) on conflict do nothing;
        if found then
          n_flag := n_flag + 1;
          perform bnx.notify('EXCEPTION', 'RCR_OUT_OF_TOLERANCE:' || r_s.id || ':' || v_due, true,
            jsonb_build_object('kind', 'RECURRING_OUT_OF_TOLERANCE', 'record_key', r_s.id || ':' || v_due, 'document_date', v_due::text,
                               'masked_subject', r_s.payee));
        end if;
      end if;
    end loop;
    -- 2. missed: no charge by the end of the grace days
    for v_due in select o from bnx.rcr_dates(r_s.cadence, r_s.interval_days, r_s.anchor_day, r_s.first_due, r_s.start_due, ld - r_s.grace_days - 1) o
                  where not exists (select 1 from bnx.recurring_match m where m.series_id = r_s.id and m.due_date = o)
                    and not exists (select 1 from bnx.recurring_flag f where f.series_id = r_s.id and f.due_date = o and f.kind = 'MISSED') loop
      insert into bnx.recurring_flag(series_id, due_date, kind, raised_on, raised_at) values (r_s.id, v_due, 'MISSED', ld, at_);
      n_flag := n_flag + 1;
      perform bnx.notify('EXCEPTION', 'RCR_MISSED:' || r_s.id || ':' || v_due, true,
        jsonb_build_object('kind', 'RECURRING_MISSED', 'record_key', r_s.id || ':' || v_due, 'document_date', v_due::text,
                           'masked_subject', r_s.payee));
    end loop;
    -- 3. close the reminders of matched and missed occurrences, and of those before the date a resumed series counts from
    update bnx.recurring_reminder r set closed_on = ld, closed_at = at_,
           closed_reason = case when exists (select 1 from bnx.recurring_match m where m.series_id = r.series_id and m.due_date = r.due_date) then 'MATCHED'
                                when exists (select 1 from bnx.recurring_flag f where f.series_id = r.series_id and f.due_date = r.due_date and f.kind = 'MISSED') then 'MISSED'
                                else 'PAUSED' end
     where r.series_id = r_s.id and r.closed_on is null
       and (r.due_date < r_s.start_due
            or exists (select 1 from bnx.recurring_match m where m.series_id = r.series_id and m.due_date = r.due_date)
            or exists (select 1 from bnx.recurring_flag f where f.series_id = r.series_id and f.due_date = r.due_date and f.kind = 'MISSED'));
    get diagnostics k = row_count; n_close := n_close + k;
    -- 4. one reminder per open occurrence within the lead time (due - lead <= today <= due + grace)
    insert into bnx.recurring_reminder(series_id, due_date, opened_on, opened_at)
    select r_s.id, o, ld, at_ from bnx.rcr_dates(r_s.cadence, r_s.interval_days, r_s.anchor_day, r_s.first_due,
                                                  greatest(r_s.start_due, ld - r_s.grace_days), ld + r_s.lead_days) o
     where not exists (select 1 from bnx.recurring_match m where m.series_id = r_s.id and m.due_date = o)
       and not exists (select 1 from bnx.recurring_flag f where f.series_id = r_s.id and f.due_date = o and f.kind = 'MISSED')
    on conflict do nothing;
    get diagnostics k = row_count; n_open := n_open + k;
  end loop;
  return jsonb_build_object('local_date', ld, 'time_zone', tz, 'ledger_version', v, 'matched', n_match, 'flagged', n_flag,
                            'reminders_opened', n_open, 'reminders_closed', n_close);
end $$;

-- ================================================================================================================ RP-20
insert into bnx.report_definition(report_id, version, query_function, parameters_schema, crosswalk) values
 ('RP-20', 1, 'bnx.q_report', '{"as_of":"date","status":"text","category_id":"uuid","ledger_version":"int","lang":"text"}', '{}');
insert into bnx.report_definition_dependency values ('RP-20', 1, '{ledger,ownership,coverage}');
insert into bnx.report_label(report_id, title_en, title_zh) values ('RP-20', 'Recurring charges and upcoming bills', '定期扣费与即将到期账单');

-- ---------- RP-20 recurring charges and upcoming bills (BR-RCR-1..3) ----------
-- Series of the account-currencies in scope that the Owner confirmed (active, paused, ended; their status now), with the next
-- date, last matched charge and flags as of the report date; then the upcoming items: reminders open on that date.
-- Per native currency; expected amounts are forecasts and never journal lines. A matched charge whose journal the reader
-- does not see in full (a leg on an account outside the grants) stays out of the last charge, the drill-down and the flag's
-- amount; the series' own facts (next date, flags by kind and due date) do not depend on it.
-- the confirmed series of RP-20 in scope, with the filters
create function bnx.rpt_b20_series(p_sc uuid[], p_st text, p_cat uuid, p_v bigint)
returns table(id uuid, account_currency_id uuid, payee text, cadence text, interval_days int, anchor_day int, first_due date, start_due date,
              expected_amount numeric, tolerance_pct numeric, grace_days int, lead_days int, category_id uuid, status text, currency text,
              label text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select c.id, c.account_currency_id, c.payee, c.cadence, c.interval_days, c.anchor_day, c.first_due, c.start_due, c.expected_amount,
         c.tolerance_pct, c.grace_days, c.lead_days, c.category_id, c.status, ac.currency::text, acc.label
    from bnx.rcr_current() c join bnx.account_currency ac on ac.id = c.account_currency_id join bnx.account acc on acc.id = ac.account_id
   where c.account_currency_id = any(p_sc) and c.status in ('ACTIVE', 'PAUSED', 'ENDED')
     and (p_st is null or lower(c.status) = p_st)
     and (p_cat is null or c.category_id in (select bnx.rpt_cat_tree(p_cat, p_v)))
$$;

create function bnx.rpt_b20(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v_lang text := p->>'lang'; v_d date := (p->>'d')::date; v_st text := p->>'status'; v_cat uuid := (p->>'cat')::uuid;
        v_rows jsonb; v_up jsonb; v_tot jsonb;
begin
  with vj as (select z.journal_id from bnx.visible_at(v) z),
       ma as (select m.* from bnx.recurring_match m join bnx.rpt_b20_series(sc, v_st, v_cat, v) s on s.id = m.series_id
               where m.matched_on <= v_d and m.journal_id in (select journal_id from vj)),
       mt as (select ma.* from ma where bnx.rpt_jvis(ma.journal_id, vis, sc)),
       fl as (select f.* from bnx.recurring_flag f join bnx.rpt_b20_series(sc, v_st, v_cat, v) s on s.id = f.series_id where f.raised_on <= v_d),
       lc as (select distinct on (mt.series_id) mt.* from mt order by mt.series_id, mt.charge_date desc, mt.due_date desc),
       nx as (select s.id, (select o from bnx.rcr_dates(s.cadence, s.interval_days, s.anchor_day, s.first_due, s.start_due, s.start_due + 3700) o
                             where not exists (select 1 from ma where ma.series_id = s.id and ma.due_date = o)
                               and not exists (select 1 from fl where fl.series_id = s.id and fl.due_date = o and fl.kind = 'MISSED')
                             order by o limit 1) nd
                from bnx.rpt_b20_series(sc, v_st, v_cat, v) s where s.status <> 'ENDED')
  select coalesce(jsonb_agg(jsonb_build_object('key', s.id, 'row_kind', 'series', 'series_id', s.id, 'payee', s.payee,
           'account_currency_id', s.account_currency_id, 'account_label', s.label, 'currency', s.currency, 'category_id', s.category_id,
           'category', case when s.category_id is not null then bnx.rpt_cat_label(s.category_id, v_lang, v) end,
           'cadence', s.cadence, 'interval_days', s.interval_days, 'anchor_day', s.anchor_day,
           'expected_amount', bnx.rpt_m(s.expected_amount, s.currency), 'tolerance_pct', trim_scale(s.tolerance_pct)::text,
           'lead_days', s.lead_days, 'grace_days', s.grace_days, 'status', lower(s.status), 'next_date', nx.nd,
           'last_charge', case when lc.journal_id is not null then jsonb_build_object('journal_id', lc.journal_id, 'date', lc.charge_date,
                            'amount', bnx.rpt_m(lc.amount, s.currency), 'due_date', lc.due_date, 'within_tolerance', lc.within_tolerance) end,
           'flags', coalesce((select jsonb_agg(jsonb_build_object('kind', fl.kind, 'due_date', fl.due_date,
                                'amount', case when fl.journal_id in (select mt.journal_id from mt) then bnx.rpt_m(fl.amount, s.currency) end,
                                'journal_id', case when fl.journal_id in (select mt.journal_id from mt) then fl.journal_id end,
                                'raised_on', fl.raised_on) order by fl.due_date, fl.kind) from fl where fl.series_id = s.id), '[]'::jsonb),
           'drill', jsonb_build_object('journals', coalesce((select jsonb_agg(mt.journal_id order by mt.charge_date, mt.journal_id)
                                                               from mt where mt.series_id = s.id), '[]'::jsonb)))
           order by s.currency, s.payee, s.id), '[]')
    into v_rows from bnx.rpt_b20_series(sc, v_st, v_cat, v) s left join lc on lc.series_id = s.id left join nx on nx.id = s.id;
  select coalesce(jsonb_agg(jsonb_build_object('key', 'upcoming|' || s.id || '|' || r.due_date, 'row_kind', 'upcoming', 'series_id', s.id,
           'payee', s.payee, 'account_currency_id', s.account_currency_id, 'account_label', s.label, 'currency', s.currency,
           'category', case when s.category_id is not null then bnx.rpt_cat_label(s.category_id, v_lang, v) end,
           'due_date', r.due_date, 'expected_amount', bnx.rpt_m(s.expected_amount, s.currency), 'reminded_on', r.opened_on)
           order by r.due_date, s.payee, s.id), '[]')
    into v_up from bnx.recurring_reminder r join bnx.rpt_b20_series(sc, v_st, v_cat, v) s on s.id = r.series_id
   where s.status = 'ACTIVE' and r.due_date >= s.start_due and r.opened_on <= v_d and (r.closed_on is null or r.closed_on > v_d);
  select coalesce(jsonb_object_agg(z.currency, jsonb_build_object('series_active', z.na, 'series_paused', z.np, 'series_ended', z.ne,
           'upcoming_count', coalesce(u.n, 0), 'upcoming_expected', bnx.rpt_m(coalesce(u.s, 0), z.currency),
           'flags_out_of_tolerance', coalesce(f.nt, 0), 'flags_missed', coalesce(f.nm, 0))), '{}')
    into v_tot
    from (select currency, count(*) filter (where status = 'ACTIVE') na, count(*) filter (where status = 'PAUSED') np,
                 count(*) filter (where status = 'ENDED') ne from bnx.rpt_b20_series(sc, v_st, v_cat, v) group by currency) z
    left join (select x->>'currency' cur, count(*) n, sum((x->>'expected_amount')::numeric) s from jsonb_array_elements(v_up) x group by 1) u on u.cur = z.currency
    left join (select s.currency cur, count(*) filter (where f.kind = 'OUT_OF_TOLERANCE') nt, count(*) filter (where f.kind = 'MISSED') nm
                 from bnx.recurring_flag f join bnx.rpt_b20_series(sc, v_st, v_cat, v) s on s.id = f.series_id where f.raised_on <= v_d group by s.currency) f on f.cur = z.currency;
  return jsonb_build_object('rows', v_rows || v_up, 'totals', v_tot, 'quality', '[]'::jsonb, 'flags', '[]'::jsonb,
    'basis', 'confirmed series of the account-currencies in scope with their status now; next date, last matched charge, flags and '
             || 'open reminders as of the report date in the household time zone; expected amounts are forecasts, never journal lines');
end $$;

-- ================================================================================================================ q_report
-- MODIFY (9076): RP-20; otherwise the 9076 body unchanged.
-- Run one report of the catalog (BR-RPT-1/2/3). Parameters, all optional but report_code:
--   report_code RP-01 ... RP-18, RP-20 (9078); ledger_version; lang en | zh-Hans (labels and titles; amounts never change)
--   as_of (point reports RP-01, -03, -10, -13, -14, -15); date_from, date_to (period reports; default: 1 January of date_to's
--   year to date_to); compare month | year (RP-02, -05, -06, -07, -08; RP-02 defaults to month); reporting_currency (RP-01,
--   -03, -10, -11, -13, -16); tax_year and taxpayer_party_id (RP-16, -17); RP-04 only: mode list | calendar, date_basis
--   posting | transaction, text, economic_types, limit (default 500)
--   filters: holder_party_id, taxpayer_party_id, institution_id, account_ids, currency, jurisdiction; category_id (RP-04 ... -07,
--   RP-20); RP-20 only: status active | paused | ended; its as_of defaults to today in the household time zone (9078)
-- A parameter the report does not use is named in filters_not_applicable and ignored.
create or replace function bnx.q_report(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; code text := q->>'report_code'; def bnx.report_definition; kind text;
        d date; d0 date; d1 date; cmp text; rc text; lang text; md text; basis text; txt text; lim int; ty int; tp uuid; cat uuid;
        types jsonb; f jsonb; p jsonb; stf text; vis uuid[]; mvis uuid[]; sc uuid[]; acs uuid[]; b jsonb; na text[] := '{}'; flags text[] := '{}';
        gaps jsonb; unres jsonb; excl jsonb; pv text[] := '{}'; qual jsonb; title text; k text; applies text[];
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  -- the latest definition, or the one a saved report was taken with (its recompute must use the same version)
  if q ? 'definition_version' then
    begin select * into def from bnx.report_definition where report_id = code and version = (q->>'definition_version')::int;
    exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'definition_version'); end;
  else
    select * into def from bnx.report_definition where report_id = code order by version desc limit 1;
  end if;
  if def.report_id is null or def.query_function <> 'bnx.q_report' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'report_code'); end if;
  kind := case when code in ('RP-01', 'RP-03', 'RP-10', 'RP-13', 'RP-14', 'RP-15', 'RP-20') then 'point'
               when code in ('RP-16', 'RP-17') then 'tax' else 'period' end;
  f := bnx.rpt_filters(q);
  begin
    perform (q->>'ledger_version')::bigint, (q->>'holder_party_id')::uuid, (q->>'institution_id')::uuid, q->>'currency', q->>'jurisdiction',
            (select count(*) from jsonb_array_elements_text(q->'account_ids'));
    d := (q->>'as_of')::date; d0 := (q->>'date_from')::date; d1 := (q->>'date_to')::date;
    ty := (q->>'tax_year')::int; tp := (q->>'taxpayer_party_id')::uuid; cat := (q->>'category_id')::uuid;
    lim := coalesce((q->>'limit')::int, 500);
    cmp := q->>'compare'; rc := q->>'reporting_currency'; lang := coalesce(q->>'lang', 'en');
    md := coalesce(q->>'mode', 'list'); basis := coalesce(q->>'date_basis', 'posting'); txt := q->>'text'; stf := q->>'status';
    if q ? 'economic_types' then
      types := (select jsonb_agg(distinct x) from jsonb_array_elements_text(q->'economic_types') x);
    end if;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'parameters'); end;
  if cmp is not null and cmp not in ('month', 'year') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'compare'); end if;
  if rc is not null and not exists (select 1 from bnx.currency c where c.code = rc) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  if lang not in ('en', 'zh-Hans') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'lang'); end if;
  if md not in ('list', 'calendar') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'mode'); end if;
  if basis not in ('posting', 'transaction') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date_basis'); end if;
  if lim < 1 or lim > 5000 or length(coalesce(txt, '')) > 200 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'limit or text'); end if;
  if exists (select 1 from jsonb_array_elements_text(coalesce(types, '[]')) x
              where x not in (select r.economic_type::text from bnx.economic_type_rule r)) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'economic_types'); end if;
  -- what this report uses; the rest is named and ignored
  applies := array['report_code', 'ledger_version', 'lang', 'holder_party_id', 'taxpayer_party_id', 'institution_id', 'account_ids',
                   'currency', 'jurisdiction']
          || case kind when 'point' then array['as_of'] when 'tax' then array['tax_year'] else array['date_from', 'date_to', 'as_of'] end
          || case when code = 'RP-13' then array['date_from'] else '{}' end
          || case when code in ('RP-04', 'RP-05', 'RP-06', 'RP-07', 'RP-20') then array['category_id'] else '{}' end
          || case when code = 'RP-20' then array['status'] else '{}' end
          || case when code in ('RP-02', 'RP-05', 'RP-06', 'RP-07', 'RP-08') then array['compare'] else '{}' end
          || case when code in ('RP-01', 'RP-03', 'RP-10', 'RP-11', 'RP-13', 'RP-16') then array['reporting_currency'] else '{}' end
          || case when code = 'RP-04' then array['mode', 'date_basis', 'text', 'economic_types', 'limit'] else '{}' end;
  for k in select jsonb_object_keys(q) loop
    if not k = any(applies) then na := array_append(na, k); end if;
  end loop;
  na := array(select x from unnest(na) x order by x);
  if not 'category_id' = any(applies) then cat := null; end if;
  if not 'compare' = any(applies) then cmp := null; end if;
  if not 'reporting_currency' = any(applies) then rc := null; end if;
  if code = 'RP-02' then cmp := coalesce(cmp, 'month'); end if;
  if code <> 'RP-04' then md := null; basis := null; txt := null; types := null; lim := null; end if;
  if code <> 'RP-20' then stf := null; end if;
  if stf is not null and stf not in ('active', 'paused', 'ended') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'status'); end if;
  if kind = 'point' then
    d := coalesce(d, case when code = 'RP-20' then bnx.rcr_today() else current_date end); d1 := d; if code <> 'RP-13' then d0 := null; end if;
  elsif kind = 'period' then
    d1 := coalesce(d1, d, current_date); d0 := coalesce(d0, date_trunc('year', d1)::date); d := d1;
    if d0 > d1 or d1 - d0 > 3700 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'date range'); end if;
  else
    if ty is null or ty < 1990 or ty > 2100 or tp is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year and taxpayer_party_id'); end if;
    d0 := make_date(ty, 1, 1); d1 := make_date(ty, 12, 31); d := d1;
  end if;
  if cat is not null and not exists (select 1 from bnx.ledger_account la where la.id = cat and la.kind in ('income', 'expense')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'category_id'); end if;
  p := jsonb_strip_nulls(jsonb_build_object('d', d, 'd0', d0, 'd1', d1, 'cmp', cmp, 'rc', rc, 'lang', lang, 'tax_year', ty, 'taxpayer', tp,
         'mode', md, 'basis', basis, 'text', txt, 'types', types, 'limit', lim, 'cat', cat, 'jurisdiction', f->>'jurisdiction', 'status', stf));
  -- the scope: what the reader sees, narrowed by the filters at the report date
  vis := array(select bnx.actor_visible_acs(a));
  sc := bnx.rpt_scope(vis, f, d, v);
  b := case code
         when 'RP-01' then bnx.rpt_b01(a, cred, p, sc, vis, v) when 'RP-02' then bnx.rpt_b02(a, cred, p, sc, vis, v)
         when 'RP-03' then bnx.rpt_b03(a, cred, p, sc, vis, v) when 'RP-04' then bnx.rpt_b04(a, cred, p, sc, vis, v)
         when 'RP-05' then bnx.rpt_b05(a, cred, p, sc, vis, v) when 'RP-06' then bnx.rpt_b06(a, cred, p, sc, vis, v)
         when 'RP-07' then bnx.rpt_b07(a, cred, p, sc, vis, v) when 'RP-08' then bnx.rpt_b08(a, cred, p, sc, vis, v)
         when 'RP-09' then bnx.rpt_b09(a, cred, p, sc, vis, v) when 'RP-10' then bnx.rpt_b10(a, cred, p, sc, vis, v)
         when 'RP-11' then bnx.rpt_b11(a, cred, p, sc, vis, v) when 'RP-12' then bnx.rpt_b12(a, cred, p, sc, vis, v)
         when 'RP-13' then bnx.rpt_b13(a, cred, p, sc, vis, v) when 'RP-14' then bnx.rpt_b14(a, cred, p, sc, vis, v)
         when 'RP-15' then bnx.rpt_b15(a, cred, p, sc, vis, v) when 'RP-16' then bnx.rpt_b16(a, cred, p, sc, vis, v)
         when 'RP-17' then bnx.rpt_b17(a, cred, p, sc, vis, v) when 'RP-18' then bnx.rpt_b18(a, cred, p, sc, vis, v)
         when 'RP-20' then bnx.rpt_b20(a, cred, p, sc, vis, v) end;
  -- completeness (BR-RPT-3) over the account-currencies the report covers
  acs := case when b ? 'acs' then array(select x::uuid from jsonb_array_elements_text(b->'acs') x) else sc end;
  gaps := bnx.rpt_coverage(acs, case when kind = 'point' then null else d0 end, d1, v);
  select coalesce(jsonb_object_agg(u.currency, jsonb_build_object('unresolved_out', bnx.rpt_m(u.o, u.currency),
                    'unresolved_in', bnx.rpt_m(u.i, u.currency), 'open_items', u.n)), '{}')
    into unres from (select currency, coalesce(sum(exposure) filter (where exposure > 0), 0) o, coalesce(-sum(exposure) filter (where exposure < 0), 0) i,
                            count(*) n from bnx.unresolved_position(a, d1, v) where exposure <> 0 and account_currency_id = any(acs) group by currency) u;
  select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', x, 'reason', (bnx.balance_at(x, d1, v)).status) order by x), '[]')
    into excl from unnest(acs) x where (bnx.balance_at(x, d1, v)).status <> 'ok';
  if coalesce(current_setting('bnx.rpt_scope_limit', true), '') <> '' and coalesce(current_setting('bnx.rpt_pv_reasons', true), '') like 'R:%' then
    -- a recompute of a saved report (bnx.q_replay_snapshot): why the view was partial is a fact of the grants and consent
    -- at save time, which the ledger does not version; the saved labels are kept, the figures are recomputed
    pv := array(select x from unnest(string_to_array(substr(current_setting('bnx.rpt_pv_reasons', true), 3), ',')) x where x <> '');
  else
    mvis := array(select bnx.visible_account_currency_ids(a.member_id));
    if exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
                where acc.state = 'active' and ac.id in (select bnx.pol_enabled_acs()) and not ac.id = any(mvis)) then pv := array_append(pv, 'GRANTS'); end if;
    if exists (select 1 from unnest(mvis) x where not x = any(vis)) then pv := array_append(pv, 'CONSENT'); end if;
  end if;
  qual := coalesce(b->'quality', '[]');
  flags := array(select jsonb_array_elements_text(coalesce(b->'flags', '[]')));
  if jsonb_array_length(gaps) > 0 then flags := array_append(flags, 'COVERAGE_GAP'); end if;
  if unres <> '{}' then flags := array_append(flags, 'UNRESOLVED_FUNDS_OPEN'); end if;
  if jsonb_array_length(excl) > 0 then flags := array_append(flags, 'ACCOUNTS_EXCLUDED'); end if;
  if cardinality(pv) > 0 then flags := array_append(flags, 'PARTIAL_VIEW'); end if;
  flags := flags || array(select distinct case when e->>'kind' = 'fx' then 'FX_' || (e->>'status')
                                               when e->>'status' = 'STALE_NAV' then 'PRICE_STALE' when e->>'status' = 'MISSING_NAV' then 'PRICE_MISSING'
                                               when e->>'status' = 'NAV_FX_MISSING' then 'FX_MISSING' when e->>'status' = 'ESTIMATED' then 'ESTIMATED_PROCEEDS' end
                          from jsonb_array_elements(qual) e where e->>'kind' in ('fx', 'price', 'proceeds'));
  flags := array(select distinct x from unnest(flags) x where x is not null order by x);
  select case when lang = 'zh-Hans' then l.title_zh else l.title_en end into title from bnx.report_label l where l.report_id = code;
  return bnx.rpt_envelope(a, v, d, rc, flags) || jsonb_build_object(
    'report', code || '/' || def.version, 'report_code', code, 'definition_version', def.version, 'title', title, 'lang', lang,
    'params', jsonb_strip_nulls(jsonb_build_object('as_of', case when kind = 'point' then d end, 'date_from', d0,
                'date_to', case when kind <> 'point' then d1 end, 'compare', cmp, 'reporting_currency', rc, 'tax_year', ty,
                'taxpayer_party_id', case when kind = 'tax' then tp end, 'mode', md, 'date_basis', basis, 'text', txt,
                'economic_types', types, 'limit', lim, 'status', stf)),
    'filters_applied', f || jsonb_strip_nulls(jsonb_build_object('category_id', cat)), 'filters_not_applicable', to_jsonb(na),
    'scope_account_currency_ids', to_jsonb(sc),
    'rows', coalesce(b->'rows', '[]'), 'totals', coalesce(b->'totals', '{}'), 'reporting', b->'reporting',
    'extras', coalesce(b->'extras', '{}') || jsonb_strip_nulls(jsonb_build_object('matched', b->'matched')), 'basis', b->>'basis',
    'completeness', jsonb_build_object(
      'statement_coverage', jsonb_build_object('complete', jsonb_array_length(gaps) = 0, 'gaps', gaps),
      'unresolved_funds', unres, 'estimated_or_stale', qual, 'excluded_accounts', excl,
      'partial_view', jsonb_build_object('value', cardinality(pv) > 0, 'reasons', to_jsonb(pv)),
      'flags', to_jsonb(flags)),
    'evidence_refs', '[]'::jsonb);
end $$;

-- ================================================================================================================ catalog
insert into bnx.function_scope(function_name, scope, legacy_read, legacy_propose, needs_ac_subset, note) values
 ('q_recurring_candidates', 'finance.read', false, false, true, 'fin.recurring.candidates'),
 ('cmd_propose_recurring_series', 'finance.draft', false, false, true, 'fin.recurring.propose'),
 ('q_recurring_series', 'finance.read', false, false, true, 'fin.recurring.list'),
 ('q_upcoming', 'finance.read', false, false, true, 'fin.recurring.upcoming');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_propose_recurring_series(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_propose_recurring_series","description":"Propose a subscription or recurring bill (BR-RCR-1) from posted charges or bills: payee, account-currency, cadence, first due date, expected amount; it stays proposed until the Owner confirms it in the app","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"anchor_day":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"cadence":{},"category_id":{"format":"uuid","type":"string"},"expected_amount":{},"first_due":{"format":"date","type":"string"},"interval_days":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"payee":{},"source_document_ids":{},"source_journal_ids":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"fin.recurring.propose","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/propose_recurring_series","risk_class":"RC-DRAFT","scopes":["finance.draft"],"tier":1,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_review_recurring_series(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_review_recurring_series","description":"The Owner's batch review of proposed recurring series: confirm (optionally with changed terms) or reject, all or nothing","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"decisions":{"type":"array"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.review_recurring_series","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/review_recurring_series","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_set_recurring_series_status(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_recurring_series_status","description":"The Owner pauses, resumes (from a next due date) or ends a recurring series; ended is final","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"next_due":{"format":"date","type":"string"},"series_id":{"format":"uuid","type":"string"},"status":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_recurring_series_status","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_recurring_series_status","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_recurring_candidates(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_recurring_candidates","description":"Recurring charges the posted history shows (BR-RCR-1): per account-currency and payee, a regular schedule with steady amounts, the next due date and the source journals; suggestions for a proposal, never a series","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"date_from":{"format":"date","type":"string"},"date_to":{"format":"date","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.recurring.candidates","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/recurring_candidates","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_recurring_series(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_recurring_series","description":"The recurring series the caller sees (proposed, active, paused, ended, rejected) with their terms and evidence","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"lang":{},"status":{}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.recurring.list","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/recurring_series","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_report(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_report","description":"Report catalog RP-01 to RP-18 and RP-20 (BR \u00a75.1): one report by report_code with its filters, en or zh-Hans titles, completeness flags and drill keys, at a ledger version","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_ids":{"type":"array"},"as_of":{"format":"date","type":"string"},"category_id":{"format":"uuid","type":"string"},"compare":{},"currency":{},"date_basis":{},"date_from":{"format":"date","type":"string"},"date_to":{"format":"date","type":"string"},"definition_version":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"economic_types":{"type":"array"},"holder_party_id":{"format":"uuid","type":"string"},"institution_id":{"format":"uuid","type":"string"},"jurisdiction":{},"lang":{},"ledger_version":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"limit":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"mode":{},"report_code":{},"reporting_currency":{},"status":{},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"},"text":{}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.catalog","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/report","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_upcoming(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_upcoming","description":"Home Upcoming (BR-RCR-3): the open reminders of active recurring series within their lead time, by due date; expected charges are forecasts and never post","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"lang":{}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.recurring.upcoming","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/upcoming","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
