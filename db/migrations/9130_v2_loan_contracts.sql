-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9130_v2_loan_contracts.sql -- BR V2.2 BR-INV-4 (§12.10): the lender's contract of a loan the household owes, its repayment
-- schedule, the split of a payment and estimates; AT-BR-S50. docs/v2/BR_AST_Property_Loans.md.
--   Correction (older than this change): MODIFY bnx.r28_contract (9012): a linked payment of a loan the household only borrowed was
--       read with the sign of the cash account (negative), so q_r28_loan_position refused it (REJECT:INVALID_PAYMENT). A payment is
--       now positive on either side; a linked movement in the other direction (money received by the borrower) is still refused.
--   NEW bnx.loan_contract_event (class F, append-only): the contract as the lender wrote it, from a day on: kind of repayment
--       (level payment, equal principal, interest only by day), compounding (half-yearly, monthly), payment frequency,
--       amortization, end of the term, rates by date, the lender's own payment, property tax collected with the payment, and the
--       categories of interest and tax. A renewal is a second contract from a later day; the same day recorded again replaces it.
--       Nothing is assumed: a missing term is refused, a loan without a contract stays TERMS_UNVERIFIED.
--   NEW bnx.loan_payment_plan (class F, append-only): which draft proposes a payment of which loan and due date.
--   NEW calculation functions (immutable, no household data): loan_per_year, loan_due, loan_period_rate, loan_level_payment,
--       loan_day_interest, loan_contract_problem, loan_schedule. Period rate = (1 + rate/c)^(c/k) - 1 with c = 2 (half-yearly) or 12
--       (monthly) and k payments a year; accelerated payments are a half or a quarter of the monthly payment; interest is rounded
--       half up to the minor unit at every payment; the last payment clears the rest. A rate counts for the payment periods that
--       start on or after its day. Interest only: balance x rate x days / 365 per rate segment.
--   NEW helpers loan_contracts_at, loan_contract_json, loan_plan, loan_journals, loan_paid, loan_dues, loan_due_split.
--   NEW queries q_loans (every loan and loan account the reader sees), q_loan_schedule (plan beside what was paid, by calendar
--       year; one year in detail), q_loan_calculate (calculator: extra payments, renewal at another rate, early-ending estimate).
--   NEW commands cmd_record_loan_contract (app only, tier 2), cmd_draft_loan_payment (tier 1: a proposal with its split into
--       interest, principal and tax; posted only after approval in the app).
--   MODIFY bnx.rpt_b12 (9076): a loan row of RP-12 gets "contract" once a contract is recorded at the ledger version; without one the
--       result is unchanged, so a report saved before recomputes to the same bytes.
--   MODIFY bnx.q_upcoming (9078): adds "loan_items": loan payments due within 7 days or without a recorded payment, and terms that end
--       within 120 days. Nothing is posted or paid.
--   bnx.clean_start_class: both tables CLEAR.
--   The queries that walk corrections and payments run with jit off: compiling them took longer than running them (1 s against 10 ms).
set role bnx_definer;

-- ---------- MODIFY bnx.r28_contract (9012) ----------
create or replace function bnx.r28_contract(p_loan uuid, p_as_of date, p_v bigint, p_t timestamptz) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with ev as (
    select e.* from bnx.loan_term_event e
     where e.loan_id = p_loan and e.recorded_at <= p_t and e.retracts_event_seq is null
       and not exists (select 1 from bnx.loan_term_event x where x.loan_id = e.loan_id and x.retracts_event_seq = e.event_seq
                         and x.recorded_at <= p_t)),
  lastof as (select distinct on (term_kind) term_kind, value from ev where term_kind <> 'RATE' order by term_kind, event_seq desc),
  links as (
    select distinct on (k.journal_id) k.journal_id, k.cash_account_currency_id, k.event from bnx.loan_payment_link k
     where k.loan_id = p_loan and k.recorded_version <= p_v order by k.journal_id, k.seq desc),
  pay as (
    select je.transaction_date, ac.currency,
           -- 9130: a payment is positive: money received by the lender, money paid by the borrower; with both sides in the books
           -- the loan account's own movement says which way the money went
           case when ln.payable_account_currency_id is null then sum(jl.amount)                                          -- 9130
                when ln.receivable_account_currency_id is null then -sum(jl.amount)                                      -- 9130
                when coalesce((select sum(case when x.id = ln.payable_account_currency_id then ll.amount else -ll.amount end)   -- 9130
                                 from bnx.journal_line ll join bnx.account_currency x on x.ledger_account_id = ll.ledger_account_id
                                where ll.journal_id = k.journal_id
                                  and x.id in (ln.payable_account_currency_id, ln.receivable_account_currency_id)), 0) >= 0
                then abs(sum(jl.amount)) else -abs(sum(jl.amount)) end amount                                            -- 9130
      from links k
      join bnx.loan ln on ln.id = p_loan                                                                                -- 9130
      join bnx.visible_at(p_v) v on v.journal_id = k.journal_id
      join bnx.journal_entry je on je.id = k.journal_id
      join bnx.account_currency ac on ac.id = k.cash_account_currency_id
      join bnx.journal_line jl on jl.journal_id = k.journal_id and jl.ledger_account_id = ac.ledger_account_id
     where k.event = 'linked'
       and not exists (select 1 from bnx.journal_correction jc where jc.original_journal_id = k.journal_id and jc.recorded_version <= p_v)
     group by k.journal_id, je.transaction_date, ac.currency, ln.payable_account_currency_id, ln.receivable_account_currency_id)   -- 9130
  select jsonb_strip_nulls(jsonb_build_object(
           'currency', l.currency, 'principal', trim_scale(l.principal)::text, 'start', l.start_date::text, 'as_of', p_as_of::text,
           'due_date', l.due_date::text,
           'day_count', (select value->>'code' from lastof where term_kind = 'DAY_COUNT'),
           'period_rule', (select value->>'code' from lastof where term_kind = 'PERIOD_RULE'),
           'interest_model', (select value->>'code' from lastof where term_kind = 'INTEREST_MODEL'),
           'waterfall', (select value->>'code' from lastof where term_kind = 'WATERFALL'),
           'rounding', (select value from lastof where term_kind = 'ROUNDING'),
           'compounding', (select value from lastof where term_kind = 'COMPOUNDING')))
         || jsonb_build_object(
           'rates', coalesce((select jsonb_agg(jsonb_build_object('from', ev.effective_from::text, 'annual_rate', ev.value->>'annual_rate')
                                               order by ev.effective_from, ev.event_seq) from ev where ev.term_kind = 'RATE'), '[]'),
           'payments', coalesce((select jsonb_agg(jsonb_build_object('date', p.transaction_date::text, 'amount', trim_scale(p.amount)::text,
                                                                     'currency', p.currency) order by p.transaction_date) from pay p), '[]'))
    from bnx.loan l where l.id = p_loan
$$;

-- ---------- NEW bnx.loan_contract_event ----------
create table bnx.loan_contract_event(
  loan_id uuid not null references bnx.loan, seq int not null check (seq > 0),
  recorded_version bigint not null,
  event text not null check (event in ('recorded','withdrawn')),
  effective_from date not null,                               -- the regular payment periods start here (loan start or renewal)
  method text check (method in ('level_payment','equal_principal','interest_only_daily')),
  compounding text check (compounding in ('half_yearly','monthly')),
  frequency text check (frequency in ('monthly','semimonthly','biweekly','weekly','accelerated_biweekly','accelerated_weekly')),
  principal numeric(20,4) check (principal > 0),              -- owed on effective_from
  amortization_months int check (amortization_months between 1 and 600),
  term_end date check (term_end > effective_from),
  payment numeric(20,4) check (payment > 0),                  -- the lender's own regular payment, null: calculated
  tax_per_payment numeric(20,4) not null default 0 check (tax_per_payment >= 0),
  rates jsonb check (rates is null or jsonb_typeof(rates) = 'array'),   -- [{from, annual_rate}], 0.0525 = 5.25 percent
  payment_on_rate_change text check (payment_on_rate_change in ('keep','recalculate')),
  interest_category_id uuid references bnx.ledger_account, tax_category_id uuid references bnx.ledger_account,
  recorded_by uuid not null references bnx.member, recorded_at timestamptz not null default now(),
  primary key (loan_id, seq),
  check (event = 'withdrawn' or (method is not null and frequency is not null and principal is not null and rates is not null
                                 and interest_category_id is not null)),
  check (event = 'withdrawn' or (method = 'interest_only_daily') = (compounding is null and amortization_months is null)));
create trigger t_append_only before update or delete on bnx.loan_contract_event for each row execute function bnx.trg_append_only();
create trigger t_scope_flag_loan_contract_event before insert on bnx.loan_contract_event for each row execute function bnx.trg_scope_flag('loan_id');
insert into bnx.flag_enforcement_point values ('loan_contract_event','loan_id','INSERT','9130','bnx');

-- ---------- NEW bnx.loan_payment_plan ----------
create table bnx.loan_payment_plan(
  plan_id uuid primary key references bnx.posting_plan, loan_id uuid not null references bnx.loan, due_date date,
  recorded_by uuid not null references bnx.member, recorded_at timestamptz not null default now());
create index loan_payment_plan_loan on bnx.loan_payment_plan(loan_id);
create trigger t_append_only before update or delete on bnx.loan_payment_plan for each row execute function bnx.trg_append_only();
create trigger t_scope_flag_loan_payment_plan before insert on bnx.loan_payment_plan for each row execute function bnx.trg_scope_flag('loan_id');
insert into bnx.flag_enforcement_point values ('loan_payment_plan','loan_id','INSERT','9130','bnx');
insert into bnx.table_class values ('loan_contract_event','F'), ('loan_payment_plan','F');
insert into bnx.clean_start_class(table_name, disposition, business, reason) values
 ('bnx.loan_contract_event', 'CLEAR', true, 'contracts of cleared loans'),
 ('bnx.loan_payment_plan', 'CLEAR', true, 'proposals of cleared loan payments');

-- ================================================================================================================ calculation
create function bnx.loan_per_year(f text) returns int
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case f when 'monthly' then 12 when 'semimonthly' then 24 when 'biweekly' then 26 when 'accelerated_biweekly' then 26
                when 'weekly' then 52 when 'accelerated_weekly' then 52 end $$;

-- the I-th due date after P_START: months keep the day of the month (or its last day), semi-monthly adds 15 days in between
create function bnx.loan_due(p_start date, f text, i int) returns date
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case when f = 'monthly' then (p_start + make_interval(months => i))::date
              when f = 'semimonthly' then (p_start + make_interval(months => i / 2))::date + 15 * (i % 2)
              when f in ('biweekly','accelerated_biweekly') then p_start + 14 * i
              when f in ('weekly','accelerated_weekly') then p_start + 7 * i end $$;

-- the rate of one of K periods a year, 40 decimals
create function bnx.loan_period_rate(p_rate numeric, p_compounding text, k int) returns numeric
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select power((1 + p_rate / c)::numeric(60,40), (c / k)::numeric(60,40))::numeric(60,40) - 1
    from (select case p_compounding when 'half_yearly' then 2::numeric(60,40) when 'monthly' then 12::numeric(60,40) end c) x $$;

-- the level payment, rounded half up: over P_N periods, or for accelerated payments a half or a quarter of the monthly payment
-- over P_MONTHS months
create function bnx.loan_level_payment(p_principal numeric, p_rate numeric, p_compounding text, f text, p_n numeric, p_months numeric, p_mu int)
returns numeric
language plpgsql immutable set search_path = pg_catalog, pg_temp as $$
declare acc boolean := f like 'accelerated%'; n numeric := case when acc then p_months else p_n end; r numeric; x numeric;
begin
  r := bnx.loan_period_rate(p_rate, p_compounding, case when acc then 12 else bnx.loan_per_year(f) end);
  x := case when r = 0 then p_principal::numeric(80,40) / n
            else p_principal::numeric(80,40) * r / (1 - power(1 + r, -n::numeric(60,40))) end;
  return bnx.r28_round(case f when 'accelerated_biweekly' then x / 2 when 'accelerated_weekly' then x / 4 else x end, p_mu, 'HALF_UP');
end $$;

-- the annual rate in force on a day
create function bnx.loan_rate_at(p_rates jsonb, d date) returns numeric
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select (x->>'annual_rate')::numeric from jsonb_array_elements(p_rates) x where (x->>'from')::date <= d
   order by (x->>'from')::date desc limit 1 $$;

-- simple interest by day on [A, B), unrounded: actual days / 365, each day at the rate in force
create function bnx.loan_day_interest(p_balance numeric, p_rates jsonb, a date, b date) returns numeric
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select coalesce(bnx.r28_div(sum(p_balance * s.r * (least(b, coalesce(s.nxt, b)) - greatest(a, s.f))), 365), 0)
    from (select (x->>'from')::date f, (x->>'annual_rate')::numeric r, lead((x->>'from')::date) over (order by (x->>'from')::date) nxt
            from jsonb_array_elements(p_rates) x) s
   where s.f < b and coalesce(s.nxt, b) > a and b > a $$;

-- what is wrong with a contract: the name of the first field that is missing or not allowed, or null. Nothing is given a default.
create function bnx.loan_contract_problem(c jsonb, p_mu int) returns text
language plpgsql immutable set search_path = pg_catalog, pg_temp as $$
declare m text := c->>'method'; f text := c->>'frequency'; d date; prev date; x jsonb; t text; n int := 0;
begin
  if m is null or m not in ('level_payment','equal_principal','interest_only_daily') then return 'method'; end if;
  if m = 'interest_only_daily' then
    if c->>'compounding' is not null then return 'compounding'; end if;
  elsif coalesce(c->>'compounding', '') not in ('half_yearly','monthly') then return 'compounding'; end if;
  if bnx.loan_per_year(f) is null or (f like 'accelerated%' and m <> 'level_payment') then return 'frequency'; end if;
  begin d := (c->>'effective_from')::date; exception when others then return 'effective_from'; end;
  if d is null or d not between date '1900-01-01' and date '2200-01-01' then return 'effective_from'; end if;
  t := c->>'principal';
  if bnx.r28_dec(t) is null or bnx.r28_dec(t) <= 0 or bnx.r28_scale(t) > p_mu or length(t) > 18 then return 'principal'; end if;
  if m = 'interest_only_daily' then
    if c->>'amortization_months' is not null then return 'amortization_months'; end if;
  elsif coalesce(c->>'amortization_months', '') !~ '^[1-9][0-9]{0,2}$' or (c->>'amortization_months')::int > 600 then
    return 'amortization_months'; end if;
  begin
    if c->>'term_end' is not null and ((c->>'term_end')::date <= d or (c->>'term_end')::date > d + 36600) then return 'term_end'; end if;
  exception when others then return 'term_end'; end;
  t := c->>'payment';
  if t is not null and (m <> 'level_payment' or bnx.r28_dec(t) is null or bnx.r28_dec(t) <= 0 or bnx.r28_scale(t) > p_mu or length(t) > 18) then
    return 'payment'; end if;
  t := c->>'tax_per_payment';
  if t is not null and (bnx.r28_dec(t) is null or bnx.r28_dec(t) < 0 or bnx.r28_scale(t) > p_mu or length(t) > 18) then return 'tax_per_payment'; end if;
  if jsonb_typeof(c->'rates') is distinct from 'array' or jsonb_array_length(c->'rates') not between 1 and 60 then return 'rates'; end if;
  for x in select e from jsonb_array_elements(c->'rates') e loop
    begin
      if jsonb_typeof(x) <> 'object' or (x->>'from')::date is null or (prev is not null and (x->>'from')::date <= prev)
         or (n = 0 and (x->>'from')::date > d) then return 'rates'; end if;
      prev := (x->>'from')::date;
    exception when others then return 'rates'; end;
    t := x->>'annual_rate';
    if t is null or t !~ '^0(\.[0-9]{1,8})?$' then return 'rates'; end if;                      -- a fraction below 1: 0.0525
    n := n + 1;
  end loop;
  t := c->>'payment_on_rate_change';
  if t is not null and t not in ('keep','recalculate') or (m = 'level_payment' and n > 1 and t is null) then return 'payment_on_rate_change'; end if;
  return null;
end $$;

-- Every payment of a checked contract until the loan is paid off (interest only: until the term ends; without an end one year, or up to P_UNTIL).
-- C also takes extra_each, extra_yearly (with every K-th payment), lump_sum and lump_sum_date (with the first payment on or after it).
-- C.start_n (a projection from the ledger): START_N payments are made, C.principal is what is owed after them, C.payment what is
-- paid from then on. A payment within one minor unit of the calculated one is the calculated one: the last payment then clears the rest.
-- P_UNTIL: stop after the first payment on or after that day. NOTE: PAYMENT_TOO_LOW (the payment does not cover the interest; the
-- schedule stops there) or NOT_PAID_OFF (after 2600 payments).
create type bnx.loan_schedule_row as (n int, due date, annual_rate numeric, interest numeric, principal numeric, extra numeric,
                                      tax numeric, total numeric, balance numeric, note text);
create function bnx.loan_schedule(c jsonb, p_mu int, p_until date default null) returns setof bnx.loan_schedule_row
language plpgsql immutable set search_path = pg_catalog, pg_temp as $$
declare m text := c->>'method'; f text := c->>'frequency'; k int := bnx.loan_per_year(c->>'frequency'); n0 int := coalesce((c->>'start_n')::int, 0); start date := (c->>'effective_from')::date;
        rates jsonb := c->'rates'; bal numeric := (c->>'principal')::numeric; months int := (c->>'amortization_months')::int; nn int;
        own numeric := (c->>'payment')::numeric; tx numeric := coalesce((c->>'tax_per_payment')::numeric, 0);
        each_ numeric := coalesce((c->>'extra_each')::numeric, 0); yearly numeric := coalesce((c->>'extra_yearly')::numeric, 0);
        lump numeric := coalesce((c->>'lump_sum')::numeric, 0); lump_d date := (c->>'lump_sum_date')::date; te date := (c->>'term_end')::date;
        pay numeric; calc boolean; r numeric; cur numeric; pr numeric; prev date; w bnx.loan_schedule_row; i int; last boolean;
begin
  i := n0; prev := bnx.loan_due(start, f, n0);
  if m <> 'interest_only_daily' then
    nn := greatest(1, round(months::numeric / 12 * k));
    r := bnx.loan_rate_at(rates, prev); cur := r; pr := bnx.loan_period_rate(r, c->>'compounding', k);
    if m = 'level_payment' then
      pay := bnx.loan_level_payment(bal, r, c->>'compounding', f, greatest(1, nn - n0), greatest(1, months::numeric * greatest(1, nn - n0) / nn), p_mu);
      calc := own is null or abs(own - pay) <= 10::numeric ^ (-p_mu); pay := coalesce(own, pay);
    else pay := coalesce(own, bnx.r28_round(bal / greatest(1, nn - n0), p_mu, 'HALF_UP')); calc := own is null; end if;
  end if;
  loop
    i := i + 1; w := null; w.n := i; w.due := bnx.loan_due(start, f, i); w.tax := tx; w.extra := 0;
    r := bnx.loan_rate_at(rates, prev); w.annual_rate := r;
    if m = 'interest_only_daily' then
      exit when (te is not null and w.due > te) or (te is null and p_until is null and i > n0 + k) or i > n0 + 2600;
      w.interest := bnx.r28_round(bnx.loan_day_interest(bal, rates, prev, w.due), p_mu, 'HALF_UP'); w.principal := 0;
    else
      if r <> cur then                                                        -- a new rate from this period on
        cur := r; pr := bnx.loan_period_rate(r, c->>'compounding', k);
        if m = 'level_payment' then
          if c->>'payment_on_rate_change' = 'recalculate' then
            pay := bnx.loan_level_payment(bal, r, c->>'compounding', f, greatest(1, nn - i + 1), greatest(1, months::numeric * greatest(1, nn - i + 1) / nn), p_mu);
            calc := true;
          else calc := false; end if;
        end if;
      end if;
      w.interest := bnx.r28_round(bal * pr, p_mu, 'HALF_UP');
      last := i >= nn and calc;                                               -- only cents of rounding are left
      if m = 'equal_principal' then w.principal := case when last then bal else least(pay, bal) end;
      else
        w.principal := pay - w.interest;
        if w.principal <= 0 then w.principal := null; w.balance := bal; w.note := 'PAYMENT_TOO_LOW'; return next w; return; end if;
        if last or w.principal > bal then w.principal := bal; end if;
      end if;
    end if;
    w.extra := each_ + case when i % k = 0 then yearly else 0 end;
    if lump > 0 and w.due >= lump_d then w.extra := w.extra + lump; lump := 0; end if;
    w.extra := least(w.extra, bal - w.principal);
    bal := bal - w.principal - w.extra;
    w.total := w.interest + w.principal + w.extra + tx; w.balance := bal;
    if i = n0 + 2600 and bal > 0 and m <> 'interest_only_daily' then w.note := 'NOT_PAID_OFF'; end if;
    return next w;
    exit when bal <= 0 or i = n0 + 2600 or (p_until is not null and w.due >= p_until);
    prev := w.due;
  end loop;
end $$;

-- a schedule in a few figures
create function bnx.loan_schedule_summary(p_rows bnx.loan_schedule_row[], c jsonb, p_mu int) returns jsonb
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object(
    'status', coalesce(max(r.note), case when c->>'method' = 'interest_only_daily' and min(r.balance) > 0 then 'INTEREST_ONLY' else 'OK' end),
    'regular_payment', case when c->>'method' = 'level_payment'
                            then bnx.fin_money((array_agg(coalesce(r.interest + r.principal, (c->>'payment')::numeric) order by r.n))[1], p_mu) end,
    'first_payment', bnx.fin_money((array_agg(r.interest + r.principal order by r.n))[1], p_mu),
    'payments', count(*) filter (where r.note is distinct from 'PAYMENT_TOO_LOW'),
    'payoff_date', (max(r.due) filter (where r.balance = 0))::text,
    'total_interest', bnx.fin_money(coalesce(sum(r.interest) filter (where r.note is distinct from 'PAYMENT_TOO_LOW'), 0), p_mu),
    'total_principal', bnx.fin_money(coalesce(sum(r.principal + r.extra), 0), p_mu),
    'total_tax', bnx.fin_money(coalesce(sum(r.tax) filter (where r.note is distinct from 'PAYMENT_TOO_LOW'), 0), p_mu))
    from unnest(p_rows) r $$;
create function bnx.loan_schedule_years(p_rows bnx.loan_schedule_row[], p_mu int) returns jsonb
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('year', z.y, 'payments', z.n, 'interest', bnx.fin_money(z.i, p_mu), 'principal', bnx.fin_money(z.p, p_mu),
           'extra', bnx.fin_money(z.e, p_mu), 'tax', bnx.fin_money(z.t, p_mu), 'closing_balance', bnx.fin_money(z.b, p_mu)) order by z.y), '[]')
    from (select extract(year from r.due)::int y, count(*) n, sum(r.interest) i, sum(r.principal) p, sum(r.extra) e, sum(r.tax) t,
                 (array_agg(r.balance order by r.due desc, r.n desc))[1] b
            from unnest(p_rows) r where r.note is distinct from 'PAYMENT_TOO_LOW' group by 1) z $$;
create function bnx.loan_schedule_detail(p_rows bnx.loan_schedule_row[], p_year int, p_mu int) returns jsonb
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('n', r.n, 'due_date', r.due, 'annual_rate', trim_scale(r.annual_rate)::text,
           'interest', bnx.fin_money(r.interest, p_mu), 'principal', bnx.fin_money(r.principal, p_mu), 'extra', bnx.fin_money(r.extra, p_mu),
           'tax', bnx.fin_money(r.tax, p_mu), 'total', bnx.fin_money(r.total, p_mu), 'balance', bnx.fin_money(r.balance, p_mu)) order by r.due, r.n), '[]')
    from unnest(p_rows) r where extract(year from r.due) = p_year $$;

-- whole months from A to B, a started month counts
create function bnx.loan_months_between(a date, b date) returns int
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select greatest(0, ((extract(year from b) - extract(year from a)) * 12 + extract(month from b) - extract(month from a)
                      + case when extract(day from b) > extract(day from a) then 1 else 0 end)::int) $$;

-- ================================================================================================================ recorded loans
-- the contracts of a loan in effect at a ledger version, one per effective day (the one recorded last)
create function bnx.loan_contracts_at(p_loan uuid, p_v bigint) returns setof bnx.loan_contract_event
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select x.* from (select distinct on (e.effective_from) e.* from bnx.loan_contract_event e
                    where e.loan_id = p_loan and e.recorded_version <= p_v order by e.effective_from, e.seq desc) x
   where x.event = 'recorded' order by x.effective_from $$;
create function bnx.loan_contract_json(e bnx.loan_contract_event) returns jsonb
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('effective_from', e.effective_from, 'method', e.method, 'compounding', e.compounding, 'frequency', e.frequency,
    'principal', trim_scale(e.principal)::text, 'amortization_months', e.amortization_months, 'term_end', e.term_end,
    'payment', trim_scale(e.payment)::text, 'tax_per_payment', trim_scale(e.tax_per_payment)::text, 'rates', e.rates,
    'payment_on_rate_change', e.payment_on_rate_change) $$;

-- the plan of a loan: each contract's payments up to the day the next contract starts; interest only without an end: one year from P_OPEN
-- (or from its start, when that is later)
create function bnx.loan_plan(p_loan uuid, p_v bigint, p_mu int, p_until date default null, p_open date default null) returns setof bnx.loan_schedule_row
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare e bnx.loan_contract_event[]; i int; nxt date; r bnx.loan_schedule_row;
begin
  e := array(select x from bnx.loan_contracts_at(p_loan, p_v) x);
  for i in 1 .. cardinality(e) loop
    nxt := case when i < cardinality(e) then (e[i+1]).effective_from end;
    for r in select * from bnx.loan_schedule(bnx.loan_contract_json(e[i]), p_mu, coalesce(least(nxt, p_until),
                 case when (e[i]).method = 'interest_only_daily' and (e[i]).term_end is null
                      then (greatest(p_open, (e[i]).effective_from) + interval '1 year')::date end)) loop
      exit when nxt is not null and r.due > nxt;
      return next r;
    end loop;
    exit when p_until is not null and nxt >= p_until;
  end loop;
end $$;

-- the posted transactions of a loan at a ledger version: every one that moves a loan account of it, a linked payment (9012), an
-- approved proposal of cmd_draft_loan_payment (also a revised one), and the corrections of these
create function bnx.loan_journals(p_loan uuid, p_v bigint) returns table(journal_id uuid, base_id uuid)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with recursive l as (select * from bnx.loan where id = p_loan),
  plans(id) as (select p.plan_id from bnx.loan_payment_plan p where p.loan_id = p_loan
                union select s.id from bnx.posting_plan s join plans on s.supersedes_plan_id = plans.id),
  b(id) as (select jl.journal_id from l join bnx.account_currency ac on ac.id in (l.payable_account_currency_id, l.receivable_account_currency_id)
              join bnx.journal_line jl on jl.ledger_account_id = ac.ledger_account_id
            union select k.journal_id from (select distinct on (x.journal_id) x.journal_id, x.event from bnx.loan_payment_link x
                                             where x.loan_id = p_loan and x.recorded_version <= p_v order by x.journal_id, x.seq desc) k where k.event = 'linked'
            union select je.id from bnx.journal_entry je join plans on plans.id = je.approval_plan_id),
  c(id) as (select id from b union select x.j from c join bnx.journal_correction jc on jc.original_journal_id = c.id and jc.recorded_version <= p_v
              cross join lateral (values (jc.reversal_journal_id), (jc.replacement_journal_id)) x(j) where x.j is not null)
  select c.id, coalesce((select jc.original_journal_id from bnx.journal_correction jc where jc.reversal_journal_id = c.id), c.id)
    from c join bnx.visible_at(p_v) v on v.journal_id = c.id
$$;

-- what was paid: per transaction the interest (lines in an interest category of any contract), principal (repayments on the loan account),
-- tax collected by the lender, and new borrowing. Only transactions whose accounts the reader sees. COUNTS: not corrected away.
create function bnx.loan_paid(p_loan uuid, p_vis uuid[], p_v bigint)
returns table(journal_id uuid, d date, interest numeric, principal numeric, tax numeric, borrowed numeric, counts boolean)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with l as (select * from bnx.loan where id = p_loan),
  la as (select ac.ledger_account_id id, case when ac.id = l.payable_account_currency_id then 1 else -1 end sg
           from l join bnx.account_currency ac on ac.id = coalesce(l.payable_account_currency_id, l.receivable_account_currency_id)),
  cat as (select distinct e.interest_category_id i, e.tax_category_id t from bnx.loan_contracts_at(p_loan, p_v) e),
  j as (select x.journal_id, x.base_id, je.transaction_date d from bnx.loan_journals(p_loan, p_v) x join bnx.journal_entry je on je.id = x.journal_id
         where bnx.effective_economic_type(x.base_id) <> 'opening_balance' and bnx.rpt_jvis(x.base_id, p_vis, p_vis)),
  m as (select j.journal_id, j.d, j.base_id,
               coalesce((select sum(jl.amount) from bnx.journal_line jl where jl.journal_id = j.journal_id and jl.ledger_account_id in (select i from cat)), 0) i,
               coalesce((select sum(jl.amount) from bnx.journal_line jl where jl.journal_id = j.journal_id and jl.ledger_account_id in (select t from cat)
                           and not jl.ledger_account_id in (select i from cat)), 0) t,
               coalesce((select sum(jl.amount * la.sg) from bnx.journal_line jl join la on la.id = jl.ledger_account_id where jl.journal_id = j.journal_id), 0) p,
               coalesce((select sum(jl.amount * la.sg) from bnx.journal_line jl join la on la.id = jl.ledger_account_id where jl.journal_id = j.base_id), 0) bp
          from j)
  select m.journal_id, m.d, m.i, case when m.bp > 0 then m.p else 0 end, m.t, case when m.bp < 0 then -m.p else 0 end,
         m.journal_id = m.base_id and not exists (select 1 from bnx.journal_correction jc where jc.original_journal_id = m.journal_id and jc.recorded_version <= p_v)
    from m
$$;

-- due dates and the payment recorded for each: a payment belongs to the due date nearest to it, at most half a period away; a proposal
-- of cmd_draft_loan_payment to the due date it names. A prepayment (no interest although interest is due) is no regular payment
create function bnx.loan_dues(p_loan uuid, p_rows bnx.loan_schedule_row[], p_vis uuid[], p_from date, p_to date, p_v bigint)
returns table(n int, due date, journal_id uuid, paid_on date)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with r as (select x.n, x.due, x.interest, x.due - coalesce(lag(x.due) over (order by x.due), x.due - 31) gap from unnest(p_rows) x),
  p as (select y.journal_id, y.d, coalesce((select lp.due_date from bnx.journal_entry je join bnx.loan_payment_plan lp on lp.plan_id = je.approval_plan_id
                                             where je.id = y.journal_id),
                                           (select r.due from r where abs(r.due - y.d) * 2 <= r.gap order by abs(r.due - y.d), r.due limit 1)) due
               , y.interest
          from bnx.loan_paid(p_loan, p_vis, p_v) y where y.counts and (y.principal > 0 or y.interest > 0)
           and not exists (select 1 from bnx.journal_entry je join bnx.loan_payment_plan lp on lp.plan_id = je.approval_plan_id
                            where je.id = y.journal_id and lp.due_date is null))
  select r.n, r.due, q.journal_id, q.d from r
    left join lateral (select p.journal_id, p.d from p where p.due = r.due and (p.interest > 0 or r.interest = 0) order by p.d, p.journal_id limit 1) q on true
   where r.due between p_from and p_to
$$;

-- the split of the payment due on P_DUE, on the ledger balance: interest of its period (by day for interest only), the tax of the contract
-- and the regular principal. BALANCE: owed on the day before P_ON (null when the account has no balance there).
create function bnx.loan_due_split(p_loan uuid, p_due date, p_on date, p_v bigint, p_mu int,
                                   out balance numeric, out annual_rate numeric, out interest numeric, out principal numeric, out tax numeric,
                                   out interest_category_id uuid, out tax_category_id uuid)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare e bnx.loan_contract_event; w bnx.loan_schedule_row; prev date; ac uuid; x numeric := 0; g date; ds date[]; bb bnx.balance_result;
begin
  select l.payable_account_currency_id into ac from bnx.loan l where l.id = p_loan;
  select c.* into e from bnx.loan_contracts_at(p_loan, p_v) c where c.effective_from < p_due order by c.effective_from desc limit 1;
  if e.loan_id is null then return; end if;
  select s.* into w from bnx.loan_schedule(bnx.loan_contract_json(e), p_mu, p_due) s where s.due = p_due;
  if w.n is null then return; end if;
  annual_rate := w.annual_rate; tax := e.tax_per_payment; interest_category_id := e.interest_category_id; tax_category_id := e.tax_category_id;
  bb := bnx.balance_at(ac, p_on - 1, p_v);
  if bb.status <> 'ok' then return; end if;
  balance := -bb.amount;
  prev := bnx.loan_due(e.effective_from, e.frequency, w.n - 1);
  if e.method = 'interest_only_daily' then
    ds := prev || array(select distinct l.d from bnx.rpt_acclines(array(select id from bnx.account_currency), array[ac], prev + 1, p_due - 1, p_v, 'posting') l
                         order by l.d);
    for i in 1 .. cardinality(ds) loop                                        -- one balance per stretch of days without a movement
      g := ds[i]; bb := bnx.balance_at(ac, g, p_v);                           -- a day before the opening counts at the balance paid on
      x := x + bnx.loan_day_interest(case when bb.status = 'ok' then -bb.amount else balance end, e.rates, g, coalesce(ds[i+1], p_due));
    end loop;
    interest := bnx.r28_round(x, p_mu, 'HALF_UP'); principal := 0;
  else
    interest := bnx.r28_round(balance * bnx.loan_period_rate(w.annual_rate, e.compounding, bnx.loan_per_year(e.frequency)), p_mu, 'HALF_UP');
    principal := least(greatest(case when e.method = 'level_payment' then w.interest + w.principal - interest else w.principal end, 0), balance);
  end if;
end $$;

-- the loan with its payable account, when the reader sees that account; otherwise NOT_AVAILABLE (no existence leak)
create function bnx.loan_for(a bnx.actor, p_id text) returns bnx.loan
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare l bnx.loan;
begin
  begin select * into l from bnx.loan where id = p_id::uuid;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'loan_id'); end;
  if l.id is null or l.payable_account_currency_id is null or not (l.payable_account_currency_id in (select bnx.actor_visible_acs(a))) then
    perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  perform bnx.pol_require_module_for_ac(l.payable_account_currency_id);
  return l;
end $$;

-- as_of and ledger_version of a query
create function bnx.loan_asof(p_as_of text, p_v text, out d date, out v bigint)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare vnow bigint;
begin
  select version into vnow from bnx.ledger_state;
  begin d := coalesce(p_as_of::date, bnx.rcr_today()); v := coalesce(p_v::bigint, vnow);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of or ledger_version'); end;
  if v < 0 or v > vnow or d not between date '1900-01-01' and date '2200-01-01' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of or ledger_version'); end if;
end $$;

-- from the ledger balance on P_D: the contract in force carried on with its regular payment. No row: nothing owed, no contract or no balance.
create function bnx.loan_projection(p_loan uuid, p_d date, p_v bigint, p_mu int) returns setof bnx.loan_schedule_row
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare e bnx.loan_contract_event; c jsonb; w bnx.loan_schedule_row; done int; bb bnx.balance_result;
begin
  select x.* into e from bnx.loan_contracts_at(p_loan, p_v) x where x.effective_from <= p_d order by x.effective_from desc limit 1;
  if e.loan_id is null then return; end if;
  bb := bnx.balance_at((select payable_account_currency_id from bnx.loan where id = p_loan), p_d, p_v);
  if bb.status <> 'ok' or bb.amount >= 0 then return; end if;
  c := bnx.loan_contract_json(e);
  done := coalesce((select max(s.n) from bnx.loan_schedule(c, p_mu, p_d) s where s.due <= p_d), 0);
  if e.method <> 'interest_only_daily' then
    select s.* into w from bnx.loan_schedule(c, p_mu, bnx.loan_due(e.effective_from, e.frequency, done + 1)) s where s.n = done + 1;
    if w.note = 'PAYMENT_TOO_LOW' then return; end if;
    -- the last planned payment is a rest, not the regular payment: take the one before it
    if w.n is null or (w.balance = 0 and done > 0) then
      select s.* into w from bnx.loan_schedule(c, p_mu, p_d) s where s.n <= done order by s.n desc limit 1; end if;
    if w.n is not null then c := c || jsonb_build_object('payment', (case when e.method = 'level_payment' then w.interest + w.principal else w.principal end)::text); end if;
  end if;
  return query select s.* from bnx.loan_schedule(c || jsonb_build_object('start_n', done, 'principal', (-bb.amount)::text), p_mu) s;
end $$;

-- the due dates without a recorded payment (the last 12 up to P_D, after the opening of the account) and the next one
create function bnx.loan_open_dues(p_loan uuid, p_vis uuid[], p_d date, p_v bigint, p_mu int) returns table(due date, past boolean)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with r as (select array_agg(x) a from bnx.loan_plan(p_loan, p_v, p_mu, p_d + 62) x),
  o as (select ((bb.b).anchor).anchor_date op from (select bnx.balance_at((select payable_account_currency_id from bnx.loan where id = p_loan), p_d, p_v) b) bb),
  s as (select q.* from r, o, bnx.loan_dues(p_loan, r.a, p_vis, o.op + 1, p_d + 62, p_v) q)
  (select s.due, true from s where s.due <= p_d and s.journal_id is null and s.due in (select z.due from s z where z.due <= p_d order by z.due desc limit 12))
  union all (select s.due, false from s where s.due > p_d and s.journal_id is null order by s.due limit 1)
$$;

-- one payable loan with a contract, as the lists show it
create function bnx.loan_contract_view(p_loan uuid, p_vis uuid[], p_d date, p_v bigint, p_mu int) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare e bnx.loan_contract_event; l bnx.loan; proj bnx.loan_schedule_row[]; nx date; sp record; np jsonb; y0 date := date_trunc('year', p_d)::date;
        pd record; bal bnx.balance_result; hid boolean;
begin
  select * into l from bnx.loan where id = p_loan;
  select x.* into e from bnx.loan_contracts_at(p_loan, p_v) x where x.effective_from <= p_d order by x.effective_from desc limit 1;
  if e.loan_id is null then select x.* into e from bnx.loan_contracts_at(p_loan, p_v) x order by x.effective_from limit 1; end if;
  if e.loan_id is null then return null; end if;
  proj := array(select x from bnx.loan_projection(p_loan, p_d, p_v, p_mu) x);
  bal := bnx.balance_at(l.payable_account_currency_id, p_d, p_v);
  nx := case when bal.status = 'ok' and bal.amount < 0 then (select o.due from bnx.loan_open_dues(p_loan, p_vis, p_d, p_v, p_mu) o where not o.past) end;
  if nx is not null then
    select * into sp from bnx.loan_due_split(p_loan, nx, p_d + 1, p_v, p_mu);
    np := jsonb_build_object('due_date', nx, 'annual_rate', trim_scale(sp.annual_rate)::text, 'interest', bnx.fin_money(sp.interest, p_mu),
            'principal', bnx.fin_money(sp.principal, p_mu), 'tax', bnx.fin_money(sp.tax, p_mu),
            'total', bnx.fin_money(sp.interest + sp.principal + sp.tax, p_mu)); end if;
  select coalesce(sum(x.interest), 0) i, coalesce(sum(x.principal), 0) p, coalesce(sum(x.tax), 0) t into pd
    from bnx.loan_paid(p_loan, p_vis, p_v) x where x.d between y0 and p_d;
  hid := exists (select 1 from bnx.loan_journals(p_loan, p_v) j where not bnx.rpt_jvis(j.base_id, p_vis, p_vis)
                    and bnx.effective_economic_type(j.base_id) <> 'opening_balance');
  return jsonb_build_object(
    'contract', bnx.loan_contract_json(e) || jsonb_build_object('interest_category_id', e.interest_category_id, 'tax_category_id', e.tax_category_id),
    'annual_rate', trim_scale(bnx.loan_rate_at(e.rates, greatest(p_d, e.effective_from)))::text,
    'next_payment', np,
    'not_recorded', coalesce((select jsonb_agg(o.due order by o.due) from bnx.loan_open_dues(p_loan, p_vis, p_d, p_v, p_mu) o where o.past), '[]'),
    'term_end', e.term_end, 'days_to_term_end', e.term_end - p_d,
    'balance_at_term_end', case when e.term_end is not null and cardinality(proj) > 0 then
        bnx.fin_money(coalesce((select x.balance from unnest(proj) x where x.due <= e.term_end order by x.n desc limit 1), -bal.amount), p_mu) end,
    'payoff_date', (select max(x.due) from unnest(proj) x where x.balance = 0),
    'projection', case when bal.status = 'ok' and bal.amount >= 0 then 'PAID_OFF' when cardinality(proj) = 0 then 'NOT_COMPUTED'
                       when e.method = 'interest_only_daily' then 'INTEREST_ONLY'
                       else coalesce((select max(x.note) from unnest(proj) x), 'OK') end,
    'paid_in_year', jsonb_build_object('year', extract(year from p_d)::int, 'interest', bnx.fin_money(pd.i, p_mu),
                                       'principal', bnx.fin_money(pd.p, p_mu), 'tax', bnx.fin_money(pd.t, p_mu)),
    'markers', case when hid then '["PARTIAL_SCOPE"]'::jsonb else '[]'::jsonb end);
end $$;

-- the lender's last statement balance beside the ledger on the same day; a difference is shown, never corrected
create function bnx.loan_statement(p_ac uuid, p_d date, p_v bigint, p_mu int) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('date', z.d, 'balance', bnx.fin_money(z.owed, p_mu),
           'ledger_balance', case when (z.b).status = 'ok' then bnx.fin_money(-(z.b).amount, p_mu) end,
           'difference', case when (z.b).status = 'ok' then bnx.fin_money(z.owed + (z.b).amount, p_mu) end)
    from (select o.d, o.owed, bnx.balance_at(p_ac, o.d, p_v) b
            from (select (x.observed_at at time zone x.tz)::date d, case x.sign_convention when 'owed_positive' then x.amount else -x.amount end owed
                    from bnx.observations_at(p_ac, p_v) x where x.source = 'STATEMENT' and (x.observed_at at time zone x.tz)::date <= p_d
                   order by x.observed_at desc, x.event_seq desc limit 1) o) z $$;

-- ================================================================================================================ queries
-- every loan and every loan account the reader sees. CONTRACT: the lender's contract is recorded; SIMPLE: terms of a simple loan (9012);
-- TERMS_UNVERIFIED: nothing is known about the interest, and that is said. Optional: as_of (today), ledger_version.
create function bnx.q_loans(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp set jit = off as $$
declare a bnx.actor := bnx.resolve_actor(cred); t record; vis uuid[]; r record; it jsonb; items jsonb := '[]'; bal bnx.balance_result; st text; cv jsonb;
        ev jsonb; sg int;
begin
  perform bnx.require(a, 0);
  select * into t from bnx.loan_asof(q->>'as_of', q->>'ledger_version');
  vis := array(select bnx.actor_visible_acs(a));
  for r in select ac.id ac, ac.currency cur, acc.kind, acc.label, cu.minor_units mu, l.id loan_id, l.principal, l.start_date, l.maturity_date, l.due_date,
                  l.payable_account_currency_id pay, l.receivable_account_currency_id rec
             from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id join bnx.currency cu on cu.code = ac.currency
             left join bnx.loan l on ac.id in (l.payable_account_currency_id, l.receivable_account_currency_id)
            where acc.kind in ('loan_payable','loan_receivable') and ac.id = any(vis)
            order by acc.kind, acc.label, ac.currency, ac.id, l.start_date, l.id loop
    sg := case r.kind when 'loan_payable' then -1 else 1 end;
    bal := bnx.balance_at(r.ac, t.d, t.v);
    cv := case when r.loan_id is not null and r.kind = 'loan_payable' then bnx.loan_contract_view(r.loan_id, vis, t.d, t.v, r.mu) end;
    ev := case when r.loan_id is not null and cv is null then bnx.r28_evaluate(bnx.r28_contract(r.loan_id, t.d, t.v, clock_timestamp())) end;
    st := case when cv is not null then 'CONTRACT' when ev is not null and not ev ? 'refusal' then 'SIMPLE' else 'TERMS_UNVERIFIED' end;
    items := items || jsonb_build_array(jsonb_build_object(
      'loan_id', r.loan_id, 'account_currency_id', r.ac, 'account_label', r.label, 'currency', r.cur,
      'side', case r.kind when 'loan_payable' then 'owed' else 'lent' end, 'status', st,
      'balance_status', bal.status, 'balance', case when bal.status = 'ok' then bnx.fin_money(sg * bal.amount, r.mu) end,
      'opening_date', (bal.anchor).anchor_date, 'original_principal', bnx.fin_money(r.principal, r.mu), 'start_date', r.start_date,
      'can_change', bnx.actor_can_post(a, r.ac),
      'can_record_contract', r.loan_id is not null and r.kind = 'loan_payable' and r.rec is null and bnx.actor_can_post(a, r.ac),
      'loan', cv,
      'simple', case when st = 'SIMPLE' then jsonb_build_object('principal_outstanding', ev->>'principal_outstanding',
                  'interest_outstanding', ev->>'interest_outstanding', 'outstanding_total', ev->>'outstanding_total', 'due_date', r.due_date) end,
      'statement', case when r.kind = 'loan_payable' then bnx.loan_statement(r.ac, t.d, t.v, r.mu) end));
  end loop;
  return jsonb_build_object('as_of', t.d, 'ledger_version', t.v, 'items', items,
    'totals', coalesce((select jsonb_object_agg(z.cur, jsonb_build_object('owed', bnx.rpt_m(z.o, z.cur), 'lent', bnx.rpt_m(z.l, z.cur)))
                          from (select x.cur, coalesce(sum(x.b) filter (where x.side = 'owed'), 0) o, coalesce(sum(x.b) filter (where x.side = 'lent'), 0) l
                                  from (select distinct i->>'account_currency_id' ac, i->>'currency' cur, i->>'side' side, (i->>'balance')::numeric b
                                          from jsonb_array_elements(items) i) x group by x.cur) z), '{}'));
end $$;

-- the plan of one loan beside what was paid, by calendar year, and one year payment by payment. Optional: as_of, ledger_version,
-- detail_year (the year of as_of).
create function bnx.q_loan_schedule(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp set jit = off as $$
declare a bnx.actor := bnx.resolve_actor(cred); l bnx.loan; t record; vis uuid[]; mu int; pl bnx.loan_schedule_row[]; y int; cv jsonb; op date;
begin
  perform bnx.require(a, 0);
  l := bnx.loan_for(a, q->>'loan_id');
  select * into t from bnx.loan_asof(q->>'as_of', q->>'ledger_version');
  begin y := coalesce((q->>'detail_year')::int, extract(year from t.d)::int);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'detail_year'); end;
  if y not between 1900 and 2200 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'detail_year'); end if;
  select minor_units into mu from bnx.currency where code = l.currency;
  vis := array(select bnx.actor_visible_acs(a));
  cv := bnx.loan_contract_view(l.id, vis, t.d, t.v, mu);
  pl := array(select x from bnx.loan_plan(l.id, t.v, mu, null, t.d) x);
  op := (bnx.balance_at(l.payable_account_currency_id, t.d, t.v)).anchor.anchor_date;
  return jsonb_build_object('loan_id', l.id, 'currency', l.currency, 'as_of', t.d, 'ledger_version', t.v, 'opening_date', op,
    'status', case when cv is null then 'TERMS_UNVERIFIED' else 'CONTRACT' end, 'loan', cv, 'detail_year', y,
    'contracts', coalesce((select jsonb_agg(bnx.loan_contract_json(e) || jsonb_build_object('interest_category_id', e.interest_category_id,
                             'tax_category_id', e.tax_category_id, 'recorded_version', e.recorded_version) order by e.effective_from)
                             from bnx.loan_contracts_at(l.id, t.v) e), '[]'),
    'by_year', coalesce((
      select jsonb_agg(jsonb_build_object('year', z.y, 'planned_payments', z.n, 'planned_interest', bnx.fin_money(z.i, mu),
               'planned_principal', bnx.fin_money(z.p, mu), 'planned_tax', bnx.fin_money(z.tx, mu), 'planned_balance', bnx.fin_money(z.b, mu),
               'paid_interest', bnx.fin_money(z.pi, mu), 'paid_principal', bnx.fin_money(z.pp, mu), 'paid_tax', bnx.fin_money(z.pt, mu)) order by z.y)
        from (select coalesce(p.y, x.y) y, coalesce(p.n, 0) n, p.i, p.p, p.tx, p.b, x.pi, x.pp, x.pt
                from (select extract(year from r.due)::int y, count(*) n, sum(r.interest) i, sum(r.principal) p, sum(r.tax) tx,
                             (array_agg(r.balance order by r.due desc))[1] b
                        from unnest(pl) r where r.note is distinct from 'PAYMENT_TOO_LOW' group by 1) p
                full join (select extract(year from d.d)::int y, sum(d.interest) pi, sum(d.principal) pp, sum(d.tax) pt
                             from bnx.loan_paid(l.id, vis, t.v) d where d.d <= t.d group by 1) x on x.y = p.y) z), '[]'),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object('n', r.n, 'due_date', r.due, 'annual_rate', trim_scale(r.annual_rate)::text,
               'interest', bnx.fin_money(r.interest, mu), 'principal', bnx.fin_money(r.principal, mu), 'tax', bnx.fin_money(r.tax, mu),
               'total', bnx.fin_money(r.total, mu), 'balance', bnx.fin_money(r.balance, mu), 'note', r.note,
               'journal_id', m.journal_id, 'paid_on', m.paid_on,
               'paid_interest', case when m.journal_id is not null then bnx.fin_money(x.interest, mu) end,
               'paid_principal', case when m.journal_id is not null then bnx.fin_money(x.principal, mu) end,
               'state', case when m.journal_id is not null then 'RECORDED' when op is null or r.due <= op then 'BEFORE_OPENING'
                             when r.due <= t.d then 'NOT_RECORDED' else 'PLANNED' end) order by r.due)
        from unnest(pl) r
        left join bnx.loan_dues(l.id, pl, vis, make_date(y, 1, 1), make_date(y, 12, 31), t.v) m on m.due = r.due
        left join lateral (select d.interest, d.principal from bnx.loan_paid(l.id, vis, t.v) d where d.journal_id = m.journal_id) x on true
       where extract(year from r.due) = y), '[]'));
end $$;

-- the calculator: nothing is read from the household and nothing is saved. Keys as in a contract, and extra_each, extra_yearly, lump_sum,
-- lump_sum_date; renewal_rate (with term_end); ending_date with comparison_rate and optionally balance (owed on that day); detail_year.
create function bnx.q_loan_calculate(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); mu int; c jsonb; bad text; k text; s bnx.loan_schedule_row[]; b bnx.loan_schedule_row[]; x jsonb; base jsonb;
        te date; ed date; y int; bal numeric; rr numeric; cr numeric; ml int; r numeric; ren jsonb; en jsonb; done int; nn int; f text; hasx boolean; tb numeric;
begin
  perform bnx.require(a, 0);
  select minor_units into mu from bnx.currency where code = q->>'currency';
  if mu is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'currency'); end if;
  c := jsonb_build_object('effective_from', q->>'effective_from', 'method', q->>'method', 'compounding', q->>'compounding', 'frequency', q->>'frequency',
         'principal', q->>'principal', 'amortization_months', q->>'amortization_months', 'term_end', q->>'term_end', 'payment', q->>'payment',
         'tax_per_payment', q->>'tax_per_payment', 'rates', q->'rates', 'payment_on_rate_change', q->>'payment_on_rate_change');
  bad := bnx.loan_contract_problem(c, mu);
  if bad is not null then perform bnx.fail('VALIDATION_FAILED', 'P0422', bad); end if;
  x := jsonb_strip_nulls(jsonb_build_object('extra_each', q->>'extra_each', 'extra_yearly', q->>'extra_yearly', 'lump_sum', q->>'lump_sum'));
  for k in select jsonb_object_keys(x) loop
    if bnx.fin_dec(x->>k, mu, 14) is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', k); end if; end loop;
  begin
    te := (q->>'term_end')::date; ed := (q->>'ending_date')::date; y := (q->>'detail_year')::int;
    if q->>'lump_sum' is not null then x := x || jsonb_build_object('lump_sum_date', (q->>'lump_sum_date')::date); end if;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'lump_sum_date, ending_date or detail_year'); end;
  if q->>'lump_sum' is not null and x->>'lump_sum_date' is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'lump_sum_date'); end if;
  foreach k in array array['renewal_rate','comparison_rate'] loop
    if (case k when 'renewal_rate' then q->>'renewal_rate' else q->>'comparison_rate' end) !~ '^0(\.[0-9]{1,8})?$' then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', k); end if; end loop;
  rr := (q->>'renewal_rate')::numeric; cr := (q->>'comparison_rate')::numeric; f := c->>'frequency';
  hasx := exists (select 1 from jsonb_each_text(x - 'lump_sum_date') e where e.value::numeric > 0);
  s := array(select w from bnx.loan_schedule(c || x, mu) w);
  if hasx then b := array(select w from bnx.loan_schedule(c, mu) w); base := bnx.loan_schedule_summary(b, c, mu); end if;
  if te is not null then
    tb := coalesce((select w.balance from unnest(s) w where w.due <= te order by w.n desc limit 1), (c->>'principal')::numeric); end if;
  if rr is not null then
    if te is null or c->>'method' <> 'level_payment' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'renewal_rate'); end if;
    done := coalesce((select max(w.n) from unnest(s) w where w.due <= te), 0);
    nn := greatest(1, round((c->>'amortization_months')::numeric / 12 * bnx.loan_per_year(f))) - done;
    ren := jsonb_build_object('annual_rate', trim_scale(rr)::text, 'balance', bnx.fin_money(tb, mu), 'remaining_payments', greatest(nn, 0),
             'regular_payment', case when tb > 0 and nn > 0 then bnx.fin_money(bnx.loan_level_payment(tb, rr, c->>'compounding', f, nn,
               (c->>'amortization_months')::numeric * nn / (nn + done), mu), mu) end);
  end if;
  if ed is not null then
    if te is null or ed >= te or ed < (c->>'effective_from')::date then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ending_date'); end if;
    if q->>'balance' is not null and bnx.fin_dec(q->>'balance', mu, 14) is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'balance'); end if;
    bal := coalesce((q->>'balance')::numeric, (select w.balance from unnest(s) w where w.due <= ed order by w.n desc limit 1), (c->>'principal')::numeric);
    r := bnx.loan_rate_at(c->'rates', ed); ml := bnx.loan_months_between(ed, te);
    en := jsonb_build_object('date', ed, 'balance', bnx.fin_money(bal, mu), 'months_left', ml, 'annual_rate', trim_scale(r)::text,
            'three_months_interest', bnx.fin_money(bnx.r28_round(bnx.r28_div(bal * r * 3, 12), mu, 'HALF_UP'), mu),
            'comparison_rate', trim_scale(cr)::text,
            'rate_difference', case when cr is not null then bnx.fin_money(bnx.r28_round(bnx.r28_div(greatest(r - cr, 0) * bal * ml, 12), mu, 'HALF_UP'), mu) end,
            'estimate', bnx.fin_money(greatest(bnx.r28_round(bnx.r28_div(bal * r * 3, 12), mu, 'HALF_UP'),
                                               coalesce(bnx.r28_round(bnx.r28_div(greatest(r - cr, 0) * bal * ml, 12), mu, 'HALF_UP'), 0)), mu),
            'rule', 'the larger of three months of interest and the rate difference for the rest of the term; the lender''s own figure decides');
  end if;
  return jsonb_build_object('currency', q->>'currency', 'estimate', true,
    'plan', bnx.loan_schedule_summary(s, c, mu), 'without_extra', base,
    'interest_saved', case when hasx and base->>'status' = 'OK' then
        bnx.fin_money((base->>'total_interest')::numeric - (bnx.loan_schedule_summary(s, c, mu)->>'total_interest')::numeric, mu) end,
    'payments_saved', case when hasx and base->>'status' = 'OK' then cardinality(b) - cardinality(s) end,
    'balance_at_term_end', bnx.fin_money(tb, mu), 'renewal', ren, 'early_ending', en,
    'by_year', bnx.loan_schedule_years(s, mu),
    'detail_year', y, 'rows', case when y is not null then bnx.loan_schedule_detail(s, y, mu) else '[]'::jsonb end);
end $$;

-- ================================================================================================================ commands
-- record the lender's contract from a day on, or withdraw the one of that day (event = withdrawn)
create function bnx.cmd_record_loan_contract(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; l bnx.loan; mu int; c jsonb; bad text; ev text := coalesce(cmd->>'event', 'recorded'); d date;
        cur bnx.loan_contract_event; ic uuid; tc uuid; v bigint; s int; rt jsonb;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'record_loan_contract', cmd); if rc is not null then return rc; end if;
  l := bnx.loan_for(a, cmd->>'loan_id');
  perform bnx.r28_require_post(a, l);
  if l.receivable_account_currency_id is not null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'loan_id'); end if;   -- a family loan: 9012
  if ev not in ('recorded','withdrawn') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'event'); end if;
  begin d := (cmd->>'effective_from')::date; ic := (cmd->>'interest_category_id')::uuid; tc := (cmd->>'tax_category_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'effective_from, interest_category_id or tax_category_id'); end;
  if d is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'effective_from'); end if;
  select minor_units into mu from bnx.currency where code = l.currency;
  perform 1 from bnx.loan where id = l.id for update;
  select e.* into cur from bnx.loan_contracts_at(l.id, 9223372036854775807) e where e.effective_from = d;
  if ev = 'withdrawn' then
    if cur.loan_id is null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  else
    c := jsonb_build_object('effective_from', d, 'method', cmd->>'method', 'compounding', cmd->>'compounding', 'frequency', cmd->>'frequency',
           'principal', cmd->>'principal', 'amortization_months', cmd->>'amortization_months', 'term_end', cmd->>'term_end', 'payment', cmd->>'payment',
           'tax_per_payment', cmd->>'tax_per_payment', 'rates', cmd->'rates', 'payment_on_rate_change', cmd->>'payment_on_rate_change');
    bad := bnx.loan_contract_problem(c, mu);
    if bad is null and d < l.start_date then bad := 'effective_from'; end if;
    if bad is null and not exists (select 1 from bnx.ledger_account la where la.id = ic and la.kind = 'expense' and la.currency = l.currency) then
      bad := 'interest_category_id'; end if;
    if bad is null and coalesce((cmd->>'tax_per_payment')::numeric, 0) > 0
       and (tc = ic or not exists (select 1 from bnx.ledger_account la where la.id = tc and la.kind = 'expense' and la.currency = l.currency)) then
      bad := 'tax_category_id'; end if;
    if bad is not null then perform bnx.fail('VALIDATION_FAILED', 'P0422', bad); end if;
    if exists (select 1 from bnx.loan_schedule(c, mu) x where x.note = 'PAYMENT_TOO_LOW') then perform bnx.fail('PAYMENT_TOO_LOW', 'P0422', 'payment'); end if;
    select jsonb_agg(jsonb_build_object('from', (x->>'from')::date, 'annual_rate', trim_scale((x->>'annual_rate')::numeric)::text) order by (x->>'from')::date)
      into rt from jsonb_array_elements(cmd->'rates') x;
    if cur.loan_id is not null and bnx.loan_contract_json(cur) = bnx.loan_contract_json(row(l.id, 1, 1, ev, d, c->>'method', c->>'compounding', c->>'frequency',
         (c->>'principal')::numeric, (c->>'amortization_months')::int, (c->>'term_end')::date, (c->>'payment')::numeric,
         coalesce((c->>'tax_per_payment')::numeric, 0), rt, c->>'payment_on_rate_change', ic, tc, a.member_id, now())::bnx.loan_contract_event)
       and cur.interest_category_id = ic and cur.tax_category_id is not distinct from tc then
      return bnx.idem_end(a, 'record_loan_contract', cmd, jsonb_build_object('loan_id', l.id, 'effective_from', d, 'event', ev, 'changed', false,
               'ledger_version', (select version from bnx.ledger_state))); end if;
  end if;
  v := bnx.next_version();
  s := coalesce((select max(seq) from bnx.loan_contract_event where loan_id = l.id), 0) + 1;
  if ev = 'withdrawn' then
    insert into bnx.loan_contract_event(loan_id, seq, recorded_version, event, effective_from, recorded_by) values (l.id, s, v, ev, d, a.member_id);
  else
    insert into bnx.loan_contract_event(loan_id, seq, recorded_version, event, effective_from, method, compounding, frequency, principal,
             amortization_months, term_end, payment, tax_per_payment, rates, payment_on_rate_change, interest_category_id, tax_category_id, recorded_by)
    values (l.id, s, v, ev, d, c->>'method', c->>'compounding', c->>'frequency', (c->>'principal')::numeric, (c->>'amortization_months')::int,
            (c->>'term_end')::date, (c->>'payment')::numeric, coalesce((c->>'tax_per_payment')::numeric, 0), rt, c->>'payment_on_rate_change', ic, tc, a.member_id);
  end if;
  perform bnx.audit(a, 'record_loan_contract', jsonb_build_object('loan_id', l.id, 'effective_from', d, 'event', ev), cmd, v);
  return bnx.idem_end(a, 'record_loan_contract', cmd, jsonb_build_object('loan_id', l.id, 'effective_from', d, 'event', ev, 'changed', true,
           'ledger_version', v));
end $$;

-- propose one payment of a loan, split into interest, principal and tax on the ledger balance; it is posted only after approval in the
-- app. The lender's own interest and tax, when known, go in interest and tax. principal_only: a prepayment without interest.
create function bnx.cmd_draft_loan_payment(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp set jit = off as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; l bnx.loan; mu int; cash record; d date; due_ date; amt numeric; i_ numeric; t_ numeric; p_ numeric;
        sp record; v bigint; vis uuid[]; po boolean; k text; bal bnx.balance_result; lines jsonb; r jsonb; la uuid; e bnx.loan_contract_event; reg numeric;
begin
  perform bnx.require(a, 1);
  rc := bnx.idem_begin(a, 'draft_loan_payment', cmd); if rc is not null then return rc; end if;
  l := bnx.loan_for(a, cmd->>'loan_id');
  if l.receivable_account_currency_id is not null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'loan_id'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.ledger'));                                       -- two proposals for one due date: the second one sees the first
  select minor_units into mu from bnx.currency where code = l.currency;
  vis := array(select bnx.actor_visible_acs(a));
  begin
    d := (cmd->>'payment_date')::date; due_ := (cmd->>'due_date')::date; po := coalesce((cmd->>'principal_only')::boolean, false);
    select ac.*, acc.kind into cash from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
     where ac.id = (cmd->>'cash_account_currency_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'payment_date, due_date, principal_only or cash_account_currency_id'); end;
  if cash.id is null or not cash.id = any(vis) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if cash.currency <> l.currency or cash.kind in ('loan_payable','loan_receivable','credit_card','investment','other_asset') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'cash_account_currency_id'); end if;
  if d is null or d < l.start_date or d > bnx.rcr_today() + 1 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'payment_date'); end if;
  amt := bnx.fin_dec(cmd->>'amount', mu, 14);
  if amt is null or amt <= 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'amount'); end if;
  if cmd->>'interest' is not null and bnx.fin_dec(cmd->>'interest', mu, 14) is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'interest'); end if;
  if cmd->>'tax' is not null and bnx.fin_dec(cmd->>'tax', mu, 14) is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax'); end if;
  if po and (cmd->>'interest' is not null or cmd->>'tax' is not null or due_ is not null) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'principal_only'); end if;
  select version into v from bnx.ledger_state;
  bal := bnx.balance_at(l.payable_account_currency_id, d - 1, v);
  if bal.status <> 'ok' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'payment_date'); end if;         -- before the opening balance
  select x.* into e from bnx.loan_contracts_at(l.id, v) x where x.effective_from <= d order by x.effective_from desc limit 1;
  if po then i_ := 0; t_ := 0; reg := 0;
  else
    if e.loan_id is null then perform bnx.fail('TERMS_UNVERIFIED', 'P0422', 'loan_id'); end if;
    if due_ is null then                                                                                    -- the due date nearest to the payment
      select q.due into due_ from bnx.loan_plan(l.id, v, mu, d + 62) q order by abs(q.due - d), q.due limit 1; end if;
    if due_ is null or not exists (select 1 from bnx.loan_plan(l.id, v, mu, due_) q where q.due = due_) then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'due_date'); end if;
    if exists (select 1 from bnx.loan_dues(l.id, array(select q from bnx.loan_plan(l.id, v, mu, due_ + 62) q), vis, due_, due_, v) x where x.journal_id is not null)
       or exists (select 1 from bnx.loan_payment_plan pp join bnx.posting_plan pl on pl.id = pp.plan_id
                   where pp.loan_id = l.id and pp.due_date = due_ and pl.state in ('draft','frozen','approved','executing','sealed')) then
      perform bnx.fail('ALREADY_RECORDED', 'P0409', 'due_date'); end if;
    select * into sp from bnx.loan_due_split(l.id, due_, d, v, mu);
    if sp.interest is null then perform bnx.fail('TERMS_UNVERIFIED', 'P0422', 'due_date'); end if;
    i_ := coalesce((cmd->>'interest')::numeric, sp.interest); t_ := coalesce((cmd->>'tax')::numeric, sp.tax); reg := sp.principal;
  end if;
  p_ := amt - i_ - t_;
  if p_ < 0 then perform bnx.fail('PAYMENT_TOO_LOW', 'P0422', 'amount'); end if;
  if p_ > -bal.amount then perform bnx.fail('LOAN_BALANCE_EXCEEDED', 'P0422', 'amount'); end if;
  if t_ > 0 and sp.tax_category_id is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax'); end if;
  if length(coalesce(cmd->>'description', '')) > 200 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'description'); end if;
  select ledger_account_id into la from bnx.account_currency where id = l.payable_account_currency_id;
  lines := jsonb_build_array(jsonb_build_object('ledger_account_id', cash.ledger_account_id, 'currency', l.currency, 'amount', bnx.fin_money(-amt, mu)))
           || case when p_ > 0 then jsonb_build_array(jsonb_build_object('ledger_account_id', la, 'currency', l.currency, 'amount', bnx.fin_money(p_, mu))) else '[]' end
           || case when i_ > 0 then jsonb_build_array(jsonb_build_object('ledger_account_id', sp.interest_category_id, 'currency', l.currency, 'amount', bnx.fin_money(i_, mu))) else '[]' end
           || case when t_ > 0 then jsonb_build_array(jsonb_build_object('ledger_account_id', sp.tax_category_id, 'currency', l.currency, 'amount', bnx.fin_money(t_, mu))) else '[]' end;
  r := bnx.plan_create(a, bnx.draft_kind(a, cash.id), jsonb_build_object('account_currency_id', cash.id, 'date_from', d, 'date_to', d,
         'items', jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('transaction_date', d,
            'description', coalesce(nullif(btrim(cmd->>'description'), ''), 'Loan payment'),
            'economic_type', case when p_ > 0 then 'loan_principal_repayment' else 'loan_interest' end, 'lines', lines,
            'source_fingerprint', cmd->>'source_fingerprint', 'evidence_sha256', cmd->>'evidence_sha256'))),
         'evidence_file_ids', coalesce(cmd->'evidence_file_ids', '[]')));
  insert into bnx.loan_payment_plan(plan_id, loan_id, due_date, recorded_by) values ((r->>'plan_id')::uuid, l.id, due_, a.member_id);
  r := r || jsonb_build_object('loan_id', l.id, 'due_date', due_, 'currency', l.currency, 'amount', bnx.fin_money(amt, mu),
         'interest', bnx.fin_money(i_, mu), 'principal', bnx.fin_money(p_, mu), 'tax', bnx.fin_money(t_, mu),
         'extra_principal', bnx.fin_money(greatest(p_ - reg, 0), mu), 'balance_before', bnx.fin_money(-bal.amount, mu),
         'balance_after', bnx.fin_money(-bal.amount - p_, mu),
         'interest_source', case when po then 'NONE' when cmd->>'interest' is not null then 'LENDER' else 'CALCULATED' end);
  perform bnx.audit(a, 'draft_loan_payment', jsonb_build_object('plan_id', r->>'plan_id', 'loan_id', l.id, 'due_date', due_), cmd, null);
  return bnx.idem_end(a, 'draft_loan_payment', cmd, r);
end $$;

insert into bnx.function_scope values
 ('q_loans', 'finance.read', false, false, true, 'fin.loans.list'),
 ('q_loan_schedule', 'finance.read', false, false, true, 'fin.loans.schedule'),
 ('q_loan_calculate', 'finance.read', false, false, false, 'fin.loans.calculate'),
 ('cmd_draft_loan_payment', 'finance.draft', false, true, true, 'fin.draft.create_loan_payment'),
 ('cmd_record_loan_contract', null, false, false, false, 'app only (tier 2)');

-- ---------- MODIFY bnx.rpt_b12 (9076): the contract of a loan ----------
-- what RP-12 adds to the row of a loan account: the contract in force at the end of the period and what it planned for the period;
-- nothing when no contract was recorded at this ledger version
create function bnx.loan_report_part(p_ac uuid, d0 date, d1 date, p_v bigint) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce((
    select jsonb_build_object('contract', jsonb_build_object('loan_id', z.id, 'effective_from', z.effective_from, 'method', z.method, 'frequency', z.frequency,
             'annual_rate', trim_scale(bnx.loan_rate_at(z.rates, greatest(d1, z.effective_from)))::text, 'term_end', z.term_end,
             'planned_interest', bnx.rpt_m(coalesce(p.i, 0), z.currency), 'planned_principal', bnx.rpt_m(coalesce(p.p, 0), z.currency)))
      from (select l.id, l.currency, cu.minor_units mu, e.effective_from, e.method, e.frequency, e.rates, e.term_end
              from bnx.loan l join bnx.currency cu on cu.code = l.currency cross join lateral bnx.loan_contracts_at(l.id, p_v) e
             where l.payable_account_currency_id = p_ac and e.effective_from <= d1 order by e.effective_from desc, l.id limit 1) z
      cross join lateral (select sum(r.interest) i, sum(r.principal) p from bnx.loan_plan(z.id, p_v, z.mu, d1) r
                           where r.due between d0 and d1 and r.note is distinct from 'PAYMENT_TOO_LOW') p), '{}') $$;
create or replace function bnx.rpt_b12(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d0 date := (p->>'d0')::date; d1 date := (p->>'d1')::date; lang text := p->>'lang'; rows jsonb; loans uuid[]; nw jsonb;
begin
  loans := array(select ac.id from unnest(sc) s join bnx.account_currency ac on ac.id = s join bnx.account acc on acc.id = ac.account_id
                  where acc.kind in ('loan_payable', 'loan_receivable') order by ac.id);
  nw := bnx.rpt_nw(cred, sc, d1, v);
  with l as (select x.account_currency_id ac, x.journal_id, x.amount from bnx.rpt_acclines(vis, loans, d0, d1, v, 'posting') x
              where x.economic_type <> 'opening_balance'),
       g as (select c ac, ac.currency cur, acc.kind, acc.id account_id,
                    coalesce(sum(l.amount) filter (where l.amount > 0), 0) up, coalesce(-sum(l.amount) filter (where l.amount < 0), 0) dn,
                    coalesce(jsonb_agg(distinct l.journal_id) filter (where l.journal_id is not null), '[]') js,
                    array_agg(distinct l.journal_id) filter (where l.journal_id is not null) ja
               from unnest(loans) c join bnx.account_currency ac on ac.id = c join bnx.account acc on acc.id = ac.account_id
               left join l on l.ac = c group by c, ac.currency, acc.kind, acc.id)
  select coalesce(jsonb_agg(bnx.rpt_acmeta(g.ac, lang, d1, v) || jsonb_build_object('key', g.ac,
           'status', (bnx.balance_at(g.ac, d1, v)).status,
           'balance', bnx.rpt_m(case when g.kind = 'loan_payable' then -1 else 1 end * (bnx.balance_at(g.ac, d1, v)).amount, g.cur),
           'principal_repaid', case when g.kind = 'loan_payable' then bnx.rpt_m(g.up, g.cur) end,
           'borrowed', case when g.kind = 'loan_payable' then bnx.rpt_m(g.dn, g.cur) end,
           'principal_collected', case when g.kind = 'loan_receivable' then bnx.rpt_m(g.dn, g.cur) end,
           'lent', case when g.kind = 'loan_receivable' then bnx.rpt_m(g.up, g.cur) end,
           'interest_and_charges', (select coalesce(jsonb_agg(jsonb_build_object('category_id', z.la, 'category', bnx.rpt_cat_label(z.la, lang, v),
                                                              'amount', bnx.rpt_m(z.s, g.cur)) order by bnx.rpt_cat_label(z.la, 'en', v)), '[]')
                                      from (select jl.ledger_account_id la, sum(case when la.kind = 'income' then -jl.amount else jl.amount end) s
                                              from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
                                             where jl.journal_id = any(g.ja) and jl.currency = g.cur
                                               and la.kind = case when g.kind = 'loan_payable' then 'expense' else 'income' end
                                             group by 1) z),
           'terms', (select jsonb_build_object('loan_id', ln.id, 'principal', bnx.rpt_m(ln.principal, ln.currency), 'start_date', ln.start_date,
                                               'maturity_date', ln.maturity_date)
                       from bnx.loan ln where g.ac in (ln.payable_account_currency_id, ln.receivable_account_currency_id) order by ln.created_at limit 1),
           'terms_status', case when exists (select 1 from bnx.loan ln where g.ac in (ln.payable_account_currency_id, ln.receivable_account_currency_id))
                                then 'DECLARED' else 'TERMS_UNVERIFIED' end,
           'eliminated_r28', coalesce((select (e->>'eliminated_r28')::boolean from jsonb_array_elements(nw->'lines') e
                                        where e->>'account_currency_id' = g.ac::text), false),
           'drill', jsonb_build_object('journals', g.js)) || bnx.loan_report_part(g.ac, d0, d1, v) order by g.cur, g.ac), '[]')   -- 9130
    into rows from g;
  return jsonb_build_object('rows', rows, 'acs', to_jsonb(loans), 'quality', '[]'::jsonb,
    'flags', case when exists (select 1 from jsonb_array_elements(rows) r where r->>'terms_status' = 'TERMS_UNVERIFIED')
                  then '["TERMS_UNVERIFIED"]'::jsonb else '[]'::jsonb end,
    'totals', coalesce((select jsonb_object_agg(z.cur, jsonb_build_object('owed', bnx.rpt_m(z.o, z.cur), 'receivable', bnx.rpt_m(z.r, z.cur)))
                          from (select r->>'currency' cur,
                                       coalesce(sum((r->>'balance')::numeric) filter (where r->>'account_kind' = 'loan_payable' and r->>'status' = 'ok'), 0) o,
                                       coalesce(sum((r->>'balance')::numeric) filter (where r->>'account_kind' = 'loan_receivable' and r->>'status' = 'ok'), 0) r
                                  from jsonb_array_elements(rows) r group by 1) z), '{}'),
    'basis', 'balance at the end of the period (owed positive); principal paid or collected and new borrowing in the period; '
             || 'interest and charges paid with the loan''s journals by category; declared terms (R28) or TERMS_UNVERIFIED, never zero');
end $$;

-- ---------- MODIFY bnx.q_upcoming (9078): loan payments and terms that end ----------
create or replace function bnx.q_upcoming(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp set jit = off as $$
declare a bnx.actor := bnx.resolve_actor(cred); vis uuid[]; lang text := coalesce(q->>'lang', 'en'); v bigint; items jsonb; tot jsonb; li jsonb;                                                            -- 9130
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
  select coalesce(jsonb_agg(z.o order by z.d, z.o->>'account_label', z.o->>'kind'), '[]') into li from (                                          -- 9130
    select x.due d, jsonb_build_object('kind', case when x.past then 'PAYMENT_NOT_RECORDED' else 'PAYMENT_DUE' end, 'loan_id', g.id, 'account_label', g.label,
             'account_currency_id', g.ac, 'currency', g.currency, 'due_date', x.due,
             'expected_amount', bnx.fin_money(s.interest + s.principal + s.tax, g.mu)) o
      from (select l.id, l.currency, l.payable_account_currency_id ac, acc.label, cu.minor_units mu from bnx.loan l
              join bnx.account_currency ac on ac.id = l.payable_account_currency_id join bnx.account acc on acc.id = ac.account_id
              join bnx.currency cu on cu.code = l.currency
             where ac.id = any(vis) and exists (select 1 from bnx.loan_contracts_at(l.id, v))
               and (bnx.balance_at(ac.id, bnx.rcr_today(), v)).amount < 0) g
      cross join lateral bnx.loan_open_dues(g.id, vis, bnx.rcr_today(), v, g.mu) x
      cross join lateral bnx.loan_due_split(g.id, x.due, least(x.due, bnx.rcr_today() + 1), v, g.mu) s
     where x.past or x.due <= bnx.rcr_today() + 7
    union all
    select e.term_end, jsonb_build_object('kind', 'TERM_END', 'loan_id', l.id, 'account_label', acc.label, 'account_currency_id', ac.id,
             'currency', l.currency, 'due_date', e.term_end, 'expected_amount', null)
      from bnx.loan l join bnx.account_currency ac on ac.id = l.payable_account_currency_id join bnx.account acc on acc.id = ac.account_id
      cross join lateral (select c.term_end from bnx.loan_contracts_at(l.id, v) c order by c.effective_from desc limit 1) e
     where ac.id = any(vis) and e.term_end between bnx.rcr_today() and bnx.rcr_today() + 120
       and (bnx.balance_at(ac.id, bnx.rcr_today(), v)).amount < 0) z;
  return jsonb_build_object('items', items, 'totals', tot, 'loan_items', li,                                                                       -- 9130
    'household_today', bnx.rcr_today(),
    'note', 'expected charges are forecasts: nothing is posted or paid from this list');
end $$;

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_draft_loan_payment(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_draft_loan_payment","description":"Propose a payment of a loan the household owes, split into interest, principal and property tax. Give the lender's interest from the statement when there is one; otherwise it is calculated from the recorded contract. Nothing is posted until it is approved in the Balnexa app, and no money is moved.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"amount":{"description":"The whole payment as it left the account","pattern":"^[0-9]{1,14}(\\.[0-9]{1,8})?$","type":["number","string"]},"cash_account_currency_id":{"description":"The account the payment left","format":"uuid","type":"string"},"description":{"description":"Short description; no account, card or government ID numbers","maxLength":200,"type":"string"},"due_date":{"description":"The due date it pays (default: the nearest one)","format":"date","type":"string"},"evidence_file_ids":{"items":{"type":"string"},"type":"array"},"evidence_sha256":{"description":"SHA-256 of the statement","type":"string"},"interest":{"description":"Interest from the lender's statement","pattern":"^[0-9]{1,14}(\\.[0-9]{1,8})?$","type":["number","string"]},"loan_id":{"description":"A declared loan the household owes","format":"uuid","type":"string"},"payment_date":{"format":"date","type":"string"},"principal_only":{"description":"An extra payment of principal only","type":"boolean"},"source_fingerprint":{"maxLength":128,"type":"string"},"tax":{"description":"Property tax collected with the payment","pattern":"^[0-9]{1,14}(\\.[0-9]{1,8})?$","type":["number","string"]}},"required":["loan_id","cash_account_currency_id","payment_date","amount"],"type":"object"},"kind":"command","legacy":{"propose":true,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":"ui://balnexa/cards/v1"},"module_flags":[],"name":"fin.draft.create_loan_payment","needs_ac_subset":true,"output_schema":{"additionalProperties":true,"properties":{"amount":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"balance_after":{"description":"After approval and posting","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"balance_before":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"due_date":{"format":"date","type":["string","null"]},"extra_principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"frozen_at_version":{"description":"Ledger version the draft was validated against","type":"integer"},"hold_reasons":{"description":"Why the draft cannot be approved yet; empty when none","items":{"type":"string"},"type":"array"},"interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"interest_source":{"description":"CALCULATED: from the recorded contract; say it is not the lender's own figure","enum":["NONE","LENDER","CALCULATED"],"type":"string"},"kind":{"description":"ai_draft when an AI host created it","enum":["ai_draft","member_draft"],"type":"string"},"loan_id":{"format":"uuid","type":"string"},"plan_hash":{"description":"Hash of this exact version; the approval in the Balnexa app binds to it","pattern":"^[0-9a-f]{32,128}$","type":"string"},"plan_id":{"description":"The draft (posting plan)","format":"uuid","type":"string"},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"replayed":{"description":"True when this answer replays an earlier call with the same idempotency key","type":"boolean"},"scope_digest":{"description":"Digest of the draft's scope (account-currency, date range, evidence)","pattern":"^[0-9a-f]{32,128}$","type":"string"},"tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"validation_result":{"additionalProperties":{"type":"string"},"description":"Validation checks V-01\u2026V-10: 'ok', 'n/a' or 'HOLD:<reason>'","type":"object"}},"required":["plan_id","plan_hash","scope_digest","kind","frozen_at_version","hold_reasons","validation_result","replayed","loan_id","due_date","currency","amount","interest","principal","tax","extra_principal","balance_before","balance_after","interest_source"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/draft_loan_payment","risk_class":"RC-DRAFT","scopes":["finance.draft"],"tier":1,"ui_profile":"draft_confirm","version":"1.0.0"}$c$;
comment on function bnx.cmd_record_loan_contract(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_loan_contract","description":"In the app only: record the lender's contract of a loan the household owes, from a day on: kind of repayment, compounding, frequency, amortization, end of the term, rates by date, the lender's own payment, property tax with the payment and the categories of interest and tax. A renewal is a second contract from a later day; the same day recorded again replaces it. Nothing is posted (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"amortization_months":{},"compounding":{},"effective_from":{"format":"date","type":"string"},"event":{},"frequency":{},"interest_category_id":{"format":"uuid","type":"string"},"loan_id":{},"method":{},"payment":{},"payment_on_rate_change":{},"principal":{},"rates":{"type":"array"},"tax_category_id":{"format":"uuid","type":"string"},"tax_per_payment":{"pattern":"^-?[0-9]{1,24}(\\.[0-9]{1,12})?$","type":["number","string"]},"term_end":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_loan_contract","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_loan_contract","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_loan_calculate(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_loan_calculate","description":"Loan calculator: repayment schedule, total interest, extra payments, renewal at another rate and an estimate for ending early, from terms you pass in. Reads no household data and changes nothing; every figure is an estimate.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"amortization_months":{"description":"Up to 600; leave out for interest_only_daily","pattern":"^[1-9][0-9]{0,2}$","type":["integer","string"]},"balance":{"description":"Balance on ending_date, if known","pattern":"^[0-9]{1,14}(\\.[0-9]{1,8})?$","type":["number","string"]},"comparison_rate":{"description":"The lender's rate for the rest of the term, for the rate difference","pattern":"^0(\\.[0-9]{1,8})?$","type":"string"},"compounding":{"description":"From the contract, never assumed; Canadian fixed-rate mortgages are usually half_yearly. Leave out for interest_only_daily","enum":["half_yearly","monthly"],"type":"string"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"detail_year":{"description":"Calendar year shown in detail (default: the year of as_of)","pattern":"^[0-9]{4}$","type":["integer","string"]},"effective_from":{"description":"Day the interest starts; the first payment follows one period later","format":"date","type":"string"},"ending_date":{"description":"Ends the loan on this day, before term_end","format":"date","type":"string"},"extra_each":{"description":"Extra principal with every payment","pattern":"^[0-9]{1,14}(\\.[0-9]{1,8})?$","type":["number","string"]},"extra_yearly":{"description":"Extra principal once a year","pattern":"^[0-9]{1,14}(\\.[0-9]{1,8})?$","type":["number","string"]},"frequency":{"enum":["monthly","semimonthly","biweekly","weekly","accelerated_biweekly","accelerated_weekly"],"type":"string"},"lump_sum":{"description":"One extra payment","pattern":"^[0-9]{1,14}(\\.[0-9]{1,8})?$","type":["number","string"]},"lump_sum_date":{"format":"date","type":"string"},"method":{"description":"level_payment: the same payment; equal_principal: the same principal; interest_only_daily: interest by the day","enum":["level_payment","equal_principal","interest_only_daily"],"type":"string"},"payment":{"description":"The lender's own payment, if it differs from the calculated one","pattern":"^[0-9]{1,14}(\\.[0-9]{1,8})?$","type":["number","string"]},"payment_on_rate_change":{"description":"Needed with more than one rate and level payments","enum":["keep","recalculate"],"type":"string"},"principal":{"description":"Amount borrowed or still owed","pattern":"^[0-9]{1,14}(\\.[0-9]{1,8})?$","type":["number","string"]},"rates":{"description":"Annual rates by date, the first from effective_from or earlier","items":{"properties":{"annual_rate":{"description":"Fraction: 0.05 is 5%","pattern":"^0(\\.[0-9]{1,8})?$","type":"string"},"from":{"format":"date","type":"string"}},"required":["from","annual_rate"],"type":"object"},"maxItems":60,"minItems":1,"type":"array"},"renewal_rate":{"description":"Rate after term_end, as a fraction","pattern":"^0(\\.[0-9]{1,8})?$","type":"string"},"tax_per_payment":{"description":"Property tax collected with each payment","pattern":"^[0-9]{1,14}(\\.[0-9]{1,8})?$","type":["number","string"]},"term_end":{"description":"End of the lender's term, if any","format":"date","type":"string"}},"required":["currency","principal","effective_from","method","frequency","rates"],"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.loans.calculate","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"balance_at_term_end":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"by_year":{"items":{"properties":{"closing_balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"extra":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"payments":{"type":"integer"},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"year":{"type":"integer"}},"required":["year","payments","interest","principal","extra","tax","closing_balance"],"type":"object"},"type":"array"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"detail_year":{"type":["integer","null"]},"early_ending":{"description":"Estimate only; the lender's own figure decides","properties":{"annual_rate":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"comparison_rate":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"date":{"format":"date","type":"string"},"estimate":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"months_left":{"type":"integer"},"rate_difference":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"rule":{"type":"string"},"three_months_interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"}},"required":["date","balance","months_left","annual_rate","three_months_interest","comparison_rate","rate_difference","estimate","rule"],"type":["object","null"]},"estimate":{"description":"Always true: say it is an estimate","type":"boolean"},"interest_saved":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"payments_saved":{"type":["integer","null"]},"plan":{"properties":{"first_payment":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"payments":{"type":"integer"},"payoff_date":{"format":"date","type":["string","null"]},"regular_payment":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"status":{"enum":["OK","INTEREST_ONLY","PAYMENT_TOO_LOW"],"type":"string"},"total_interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"total_principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"total_tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"}},"required":["status","regular_payment","first_payment","payments","payoff_date","total_interest","total_principal","total_tax"],"type":"object"},"renewal":{"properties":{"annual_rate":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"regular_payment":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"remaining_payments":{"type":"integer"}},"required":["annual_rate","balance","remaining_payments","regular_payment"],"type":["object","null"]},"rows":{"items":{"properties":{"annual_rate":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"due_date":{"format":"date","type":"string"},"extra":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"n":{"type":"integer"},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"total":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["n","due_date","annual_rate","interest","principal","extra","tax","total","balance"],"type":"object"},"type":"array"},"without_extra":{"description":"The same loan without the extra payments","properties":{"first_payment":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"payments":{"type":"integer"},"payoff_date":{"format":"date","type":["string","null"]},"regular_payment":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"status":{"enum":["OK","INTEREST_ONLY","PAYMENT_TOO_LOW"],"type":"string"},"total_interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"total_principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"total_tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"}},"required":["status","regular_payment","first_payment","payments","payoff_date","total_interest","total_principal","total_tax"],"type":["object","null"]}},"required":["currency","estimate","plan","without_extra","interest_saved","payments_saved","balance_at_term_end","renewal","early_ending","by_year","detail_year","rows"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/loan_calculate","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_loan_schedule(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_loan_schedule","description":"Repayment schedule of one loan beside what the ledger shows as paid, by calendar year, with one year in detail.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"description":"Date of the figures (default: today)","format":"date","type":"string"},"detail_year":{"description":"Calendar year shown in detail (default: the year of as_of)","pattern":"^[0-9]{4}$","type":["integer","string"]},"ledger_version":{"description":"Read at this ledger version (replay); default: current","pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"loan_id":{"description":"A declared loan","format":"uuid","type":"string"}},"required":["loan_id"],"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.loans.schedule","needs_ac_subset":true,"output_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"by_year":{"items":{"properties":{"paid_interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"paid_principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"paid_tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"planned_balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"planned_interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"planned_payments":{"type":"integer"},"planned_principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"planned_tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"year":{"type":"integer"}},"required":["year","planned_payments","planned_interest","planned_principal","planned_tax","planned_balance","paid_interest","paid_principal","paid_tax"],"type":"object"},"type":"array"},"contracts":{"description":"Every recorded contract; a renewal is a second one","items":{"properties":{"amortization_months":{"type":["integer","null"]},"compounding":{"description":"Null only for interest by the day","enum":["half_yearly","monthly",null],"type":["string","null"]},"effective_from":{"format":"date","type":"string"},"frequency":{"enum":["monthly","semimonthly","biweekly","weekly","accelerated_biweekly","accelerated_weekly"],"type":"string"},"interest_category_id":{"format":"uuid","type":["string","null"]},"method":{"enum":["level_payment","equal_principal","interest_only_daily"],"type":"string"},"payment":{"description":"The lender's own payment; null: calculated","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"payment_on_rate_change":{"enum":["keep","recalculate",null],"type":["string","null"]},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"rates":{"items":{"properties":{"annual_rate":{"description":"Fraction: 0.05 is 5%","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"from":{"format":"date","type":"string"}},"required":["from","annual_rate"],"type":"object"},"type":"array"},"recorded_version":{"type":"integer"},"tax_category_id":{"format":"uuid","type":["string","null"]},"tax_per_payment":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"term_end":{"format":"date","type":["string","null"]}},"required":["effective_from","method","compounding","frequency","principal","amortization_months","term_end","payment","tax_per_payment","rates","payment_on_rate_change","interest_category_id","tax_category_id","recorded_version"],"type":"object"},"type":"array"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"detail_year":{"type":"integer"},"ledger_version":{"description":"Cite this ledger version with every figure","type":"integer"},"loan":{"description":"The recorded contract and what follows from it; null when no contract is recorded: say the terms are unverified, never zero interest","properties":{"annual_rate":{"description":"Rate in force, as a fraction","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"balance_at_term_end":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"contract":{"properties":{"amortization_months":{"type":["integer","null"]},"compounding":{"description":"Null only for interest by the day","enum":["half_yearly","monthly",null],"type":["string","null"]},"effective_from":{"format":"date","type":"string"},"frequency":{"enum":["monthly","semimonthly","biweekly","weekly","accelerated_biweekly","accelerated_weekly"],"type":"string"},"interest_category_id":{"format":"uuid","type":["string","null"]},"method":{"enum":["level_payment","equal_principal","interest_only_daily"],"type":"string"},"payment":{"description":"The lender's own payment; null: calculated","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"payment_on_rate_change":{"enum":["keep","recalculate",null],"type":["string","null"]},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"rates":{"items":{"properties":{"annual_rate":{"description":"Fraction: 0.05 is 5%","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"from":{"format":"date","type":"string"}},"required":["from","annual_rate"],"type":"object"},"type":"array"},"tax_category_id":{"format":"uuid","type":["string","null"]},"tax_per_payment":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"term_end":{"format":"date","type":["string","null"]}},"required":["effective_from","method","compounding","frequency","principal","amortization_months","term_end","payment","tax_per_payment","rates","payment_on_rate_change","interest_category_id","tax_category_id"],"type":"object"},"days_to_term_end":{"type":["integer","null"]},"markers":{"description":"PARTIAL_SCOPE: the view does not cover everything, label the answer as partial","items":{"enum":["PARTIAL_SCOPE"],"type":"string"},"type":"array"},"next_payment":{"description":"The next payment as calculated from the contract; an estimate until it is posted","properties":{"annual_rate":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"due_date":{"format":"date","type":"string"},"interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"total":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["due_date","annual_rate","interest","principal","tax","total"],"type":["object","null"]},"not_recorded":{"description":"Due dates already passed without a recorded payment","items":{"format":"date","type":"string"},"type":"array"},"paid_in_year":{"description":"What the ledger shows as paid in the year of as_of","properties":{"interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"year":{"type":"integer"}},"required":["year","interest","principal","tax"],"type":"object"},"payoff_date":{"format":"date","type":["string","null"]},"projection":{"enum":["PAID_OFF","NOT_COMPUTED","INTEREST_ONLY","PAYMENT_TOO_LOW","OK"],"type":"string"},"term_end":{"format":"date","type":["string","null"]}},"required":["contract","annual_rate","next_payment","not_recorded","term_end","days_to_term_end","balance_at_term_end","payoff_date","projection","paid_in_year","markers"],"type":["object","null"]},"loan_id":{"format":"uuid","type":"string"},"opening_date":{"format":"date","type":["string","null"]},"rows":{"description":"The payments due in detail_year","items":{"properties":{"annual_rate":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"due_date":{"format":"date","type":"string"},"interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"journal_id":{"format":"uuid","type":["string","null"]},"n":{"type":"integer"},"note":{"type":["string","null"]},"paid_interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"paid_on":{"format":"date","type":["string","null"]},"paid_principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"state":{"enum":["RECORDED","BEFORE_OPENING","NOT_RECORDED","PLANNED"],"type":"string"},"tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"total":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["n","due_date","annual_rate","interest","principal","tax","total","balance","note","journal_id","paid_on","paid_interest","paid_principal","state"],"type":"object"},"type":"array"},"status":{"enum":["CONTRACT","TERMS_UNVERIFIED"],"type":"string"}},"required":["loan_id","currency","as_of","ledger_version","opening_date","status","loan","detail_year","contracts","by_year","rows"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/loan_schedule","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_loans(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_loans","description":"Loans and mortgages the connection sees: balance, contract, next payment, unrecorded due dates, end of the term and the lender's latest statement. Interest shown as next payment is calculated, not posted.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"description":"Date of the figures (default: today)","format":"date","type":"string"},"ledger_version":{"description":"Read at this ledger version (replay); default: current","pattern":"^-?[0-9]{1,18}$","type":["integer","string"]}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.loans.list","needs_ac_subset":true,"output_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"items":{"items":{"properties":{"account_currency_id":{"format":"uuid","type":"string"},"account_label":{"type":"string"},"balance":{"description":"Principal outstanding in the ledger; null when balance_status is not ok","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"balance_status":{"enum":["ok","NO_OPENING","BEFORE_OPENING"],"type":"string"},"can_change":{"type":"boolean"},"can_record_contract":{"type":"boolean"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"loan":{"description":"The recorded contract and what follows from it; null when no contract is recorded: say the terms are unverified, never zero interest","properties":{"annual_rate":{"description":"Rate in force, as a fraction","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"balance_at_term_end":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"contract":{"properties":{"amortization_months":{"type":["integer","null"]},"compounding":{"description":"Null only for interest by the day","enum":["half_yearly","monthly",null],"type":["string","null"]},"effective_from":{"format":"date","type":"string"},"frequency":{"enum":["monthly","semimonthly","biweekly","weekly","accelerated_biweekly","accelerated_weekly"],"type":"string"},"interest_category_id":{"format":"uuid","type":["string","null"]},"method":{"enum":["level_payment","equal_principal","interest_only_daily"],"type":"string"},"payment":{"description":"The lender's own payment; null: calculated","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"payment_on_rate_change":{"enum":["keep","recalculate",null],"type":["string","null"]},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"rates":{"items":{"properties":{"annual_rate":{"description":"Fraction: 0.05 is 5%","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"from":{"format":"date","type":"string"}},"required":["from","annual_rate"],"type":"object"},"type":"array"},"tax_category_id":{"format":"uuid","type":["string","null"]},"tax_per_payment":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"term_end":{"format":"date","type":["string","null"]}},"required":["effective_from","method","compounding","frequency","principal","amortization_months","term_end","payment","tax_per_payment","rates","payment_on_rate_change","interest_category_id","tax_category_id"],"type":"object"},"days_to_term_end":{"type":["integer","null"]},"markers":{"description":"PARTIAL_SCOPE: the view does not cover everything, label the answer as partial","items":{"enum":["PARTIAL_SCOPE"],"type":"string"},"type":"array"},"next_payment":{"description":"The next payment as calculated from the contract; an estimate until it is posted","properties":{"annual_rate":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"due_date":{"format":"date","type":"string"},"interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"total":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["due_date","annual_rate","interest","principal","tax","total"],"type":["object","null"]},"not_recorded":{"description":"Due dates already passed without a recorded payment","items":{"format":"date","type":"string"},"type":"array"},"paid_in_year":{"description":"What the ledger shows as paid in the year of as_of","properties":{"interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"tax":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"year":{"type":"integer"}},"required":["year","interest","principal","tax"],"type":"object"},"payoff_date":{"format":"date","type":["string","null"]},"projection":{"enum":["PAID_OFF","NOT_COMPUTED","INTEREST_ONLY","PAYMENT_TOO_LOW","OK"],"type":"string"},"term_end":{"format":"date","type":["string","null"]}},"required":["contract","annual_rate","next_payment","not_recorded","term_end","days_to_term_end","balance_at_term_end","payoff_date","projection","paid_in_year","markers"],"type":["object","null"]},"loan_id":{"description":"Null for a loan account without a declared loan","format":"uuid","type":["string","null"]},"opening_date":{"format":"date","type":["string","null"]},"original_principal":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"side":{"enum":["owed","lent"],"type":"string"},"simple":{"description":"A loan with simple interest terms (private loan)","properties":{"due_date":{"format":"date","type":["string","null"]},"interest_outstanding":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"outstanding_total":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"principal_outstanding":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"}},"required":["principal_outstanding","interest_outstanding","outstanding_total","due_date"],"type":["object","null"]},"start_date":{"format":"date","type":["string","null"]},"statement":{"properties":{"balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"date":{"format":"date","type":"string"},"difference":{"description":"Statement minus ledger; the lender's statement counts","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"ledger_balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["date","balance","ledger_balance","difference"],"type":["object","null"]},"status":{"description":"TERMS_UNVERIFIED: say so; it is never zero interest","enum":["CONTRACT","SIMPLE","TERMS_UNVERIFIED"],"type":"string"}},"required":["loan_id","account_currency_id","account_label","currency","side","status","balance_status","balance","opening_date","original_principal","start_date","can_change","can_record_contract","loan","simple","statement"],"type":"object"},"type":"array"},"ledger_version":{"description":"Cite this ledger version with every figure","type":"integer"},"totals":{"additionalProperties":{"properties":{"lent":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"owed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"}},"required":["owed","lent"],"type":"object"},"description":"Per currency, accounts with a known balance only","type":"object"}},"required":["as_of","ledger_version","items","totals"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/loans","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END
reset role;
