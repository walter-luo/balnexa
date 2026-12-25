-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9131_v2_property.sql -- BR V2.2 BR-AST-1...3 (§12.10): the property record, its value over time, the loans secured on it, the
-- owned share and the rental result; AT-BR-S51. docs/v2/BR_AST_Property_Loans.md.
--   NEW bnx.property (class F): one property on one account-currency of the kind other asset.
--   NEW bnx.property_event (class F, append-only): the whole record at every change: name, city, province, country, kind of building, use over
--       time, the land part of the purchase price, sale. No street address: every text is checked (bnx.property_text_ok).
--   NEW bnx.property_value_event, bnx.property_cost_event, bnx.property_loan_event (class F, append-only): values (amount, day, source),
--       costs (purchase price, closing costs, improvements), linked loans; a later event of the same key replaces or withdraws it.
--   NEW bnx.journal_property_event (class F, append-only): the property a transaction belongs to (null: to none). A corrected
--       transaction keeps it; payments of a linked loan belong to the property without an entry here.
--   NEW helpers property_text_ok, property_problem, property_at, property_value_at, property_values_at, property_costs_at, property_loans_at,
--       property_assigned, property_journals, property_view, property_uses, property_rental, property_owners, property_for.
--   NEW queries q_properties, q_property. NEW commands (app only, tier 2) cmd_record_property, cmd_record_property_value, cmd_record_property_cost,
--       cmd_link_property_loan, cmd_set_transaction_property. None of them posts anything to the ledger.
--   MODIFY bnx.rpt_mkt (9076): also the properties of the scope: the latest confirmed value at the date beside the book value, not after the
--       sale; a property without a value is left out, so net worth counts it at cost.
--   MODIFY bnx.rpt_b01 (9076): a row of RP-01 with such a value also names its date and source, and the basis text says so; without one the
--       result is unchanged, so a report saved before recomputes to the same bytes.
--   MODIFY bnx.snapshot_status_reasons (9093): PRICE_CHANGED also after a property value or a sale recorded since, up to the report's date.
--   bnx.clean_start_class: every table CLEAR.
--   The queries that walk corrections and payments run with jit off: compiling them took longer than running them (1 s against 10 ms).
set role bnx_definer;

-- ================================================================================================================ tables
create table bnx.property(
  id uuid primary key, account_currency_id uuid not null unique references bnx.account_currency,
  created_by uuid not null references bnx.member, created_at timestamptz not null default now());
create trigger t_append_only before update or delete on bnx.property for each row execute function bnx.trg_append_only();
create trigger t_scope_flag_property before insert on bnx.property for each row execute function bnx.trg_scope_flag('account_currency_id');
insert into bnx.flag_enforcement_point values ('property','account_currency_id','INSERT','9131','bnx');

create table bnx.property_event(
  property_id uuid not null references bnx.property, seq int not null check (seq > 0), recorded_version bigint not null,
  name text not null, city text not null, region text, country char(2) not null check (country ~ '^[A-Z]{2}$'),
  building text not null check (building in ('detached','semi_detached','townhouse','condominium','multi_unit','land','other')),
  uses jsonb not null check (jsonb_typeof(uses) = 'array'),          -- [{from, use}] in order of the day
  land_cost numeric(20,4) check (land_cost >= 0),                    -- the land part of the purchase price
  sale_date date, sale_price numeric(20,4) check (sale_price >= 0),
  recorded_by uuid not null references bnx.member, recorded_at timestamptz not null default now(),
  primary key (property_id, seq), check ((sale_date is null) = (sale_price is null)));
create trigger t_append_only before update or delete on bnx.property_event for each row execute function bnx.trg_append_only();

create table bnx.property_value_event(
  property_id uuid not null references bnx.property, seq int not null check (seq > 0), recorded_version bigint not null,
  event text not null check (event in ('recorded','withdrawn')), valued_on date not null,
  source text not null check (source in ('appraisal','municipal_assessment','own_estimate')),
  amount numeric(20,4) check (amount > 0), note text,
  recorded_by uuid not null references bnx.member, recorded_at timestamptz not null default now(),
  primary key (property_id, seq), check ((event = 'withdrawn') = (amount is null)));
create trigger t_append_only before update or delete on bnx.property_value_event for each row execute function bnx.trg_append_only();

create table bnx.property_cost_event(
  property_id uuid not null references bnx.property, seq int not null check (seq > 0), recorded_version bigint not null,
  cost_id uuid not null, event text not null check (event in ('recorded','withdrawn')),
  kind text check (kind in ('purchase_price','closing_cost','improvement')), spent_on date, amount numeric(20,4) check (amount > 0), description text,
  recorded_by uuid not null references bnx.member, recorded_at timestamptz not null default now(),
  primary key (property_id, seq), check ((event = 'withdrawn') = (kind is null and spent_on is null and amount is null)));
create trigger t_append_only before update or delete on bnx.property_cost_event for each row execute function bnx.trg_append_only();

create table bnx.property_loan_event(
  property_id uuid not null references bnx.property, seq int not null check (seq > 0), recorded_version bigint not null,
  loan_id uuid not null references bnx.loan, event text not null check (event in ('linked','unlinked')),
  recorded_by uuid not null references bnx.member, recorded_at timestamptz not null default now(),
  primary key (property_id, seq));
create index property_loan_event_loan on bnx.property_loan_event(loan_id);
create trigger t_append_only before update or delete on bnx.property_loan_event for each row execute function bnx.trg_append_only();
create trigger t_scope_flag_property_loan_event before insert on bnx.property_loan_event for each row execute function bnx.trg_scope_flag('loan_id');
insert into bnx.flag_enforcement_point values ('property_loan_event','loan_id','INSERT','9131','bnx');

create table bnx.journal_property_event(
  journal_id uuid not null references bnx.journal_entry, recorded_version bigint not null, property_id uuid references bnx.property,   -- null: to none
  recorded_by uuid not null references bnx.member, recorded_at timestamptz not null default now(),
  primary key (journal_id, recorded_version));
create index journal_property_event_property on bnx.journal_property_event(property_id);
create trigger t_append_only before update or delete on bnx.journal_property_event for each row execute function bnx.trg_append_only();

insert into bnx.table_class values ('property','F'), ('property_event','F'), ('property_value_event','F'), ('property_cost_event','F'),
 ('property_loan_event','F'), ('journal_property_event','F');
insert into bnx.clean_start_class(table_name, disposition, business, reason) values
 ('bnx.property', 'CLEAR', true, 'properties on cleared accounts'),
 ('bnx.property_event', 'CLEAR', true, 'records of cleared properties'),
 ('bnx.property_value_event', 'CLEAR', true, 'values of cleared properties'),
 ('bnx.property_cost_event', 'CLEAR', true, 'costs of cleared properties'),
 ('bnx.property_loan_event', 'CLEAR', true, 'loans of cleared properties'),
 ('bnx.journal_property_event', 'CLEAR', true, 'the properties cleared transactions belonged to');

-- ================================================================================================================ the record at a ledger version
-- a short text without a street address, phone, account or government number (the rules of the daily log, 9089) and without a
-- house number before or after a French or Chinese street word
create function bnx.property_text_ok(p text, p_max int, p_required boolean) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case when coalesce(btrim(p), '') = '' then not p_required
              else length(p) <= p_max and p !~ '[[:cntrl:]]' and cardinality(bnx.oplog_text_problems(p)) = 0
                   and p !~* '\m[0-9]{1,6}[a-z]?,? +(bis +)?(rue|chemin|boulevard|boul|avenue|route|rang|place|montée|côte)\M'
                   and p !~ '[0-9]+ *(号|號|弄|栋|棟|单元|單元|室)' end $$;

-- the first field that is missing or impossible, or null; C holds the fields of a property record as they were sent
create function bnx.property_problem(c jsonb, p_mu int) returns text
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare x jsonb; d date; prev date; t date := bnx.rcr_today();
begin
  if not bnx.property_text_ok(c->>'name', 80, true) then return 'name'; end if;
  if not bnx.property_text_ok(c->>'city', 80, true) or c->>'city' ~ '[0-9]' then return 'city'; end if;
  if not bnx.property_text_ok(c->>'region', 80, false) or c->>'region' ~ '[0-9]' then return 'region'; end if;
  if coalesce(c->>'country', '') !~ '^[A-Z]{2}$' then return 'country'; end if;
  if coalesce(c->>'building', '') not in ('detached','semi_detached','townhouse','condominium','multi_unit','land','other') then return 'building'; end if;
  if jsonb_typeof(c->'uses') is distinct from 'array' or jsonb_array_length(c->'uses') not between 1 and 50 then return 'uses'; end if;
  for x in select value from jsonb_array_elements(c->'uses') loop
    if jsonb_typeof(x) <> 'object' or coalesce(x->>'use', '') not in ('home','rental','second_home','land') then return 'uses'; end if;
    begin d := (x->>'from')::date; exception when others then return 'uses'; end;
    if d is null or d < date '1900-01-01' or d > t or d <= prev then return 'uses'; end if;
    prev := d;
  end loop;
  if c->>'land_cost' is not null and bnx.fin_dec(c->>'land_cost', p_mu, 12) is null then return 'land_cost'; end if;
  begin d := (c->>'sale_date')::date; exception when others then return 'sale_date'; end;
  if d is not null and (d > t or d < prev) then return 'sale_date'; end if;
  if (d is null) <> (c->>'sale_price' is null) or (d is not null and bnx.fin_dec(c->>'sale_price', p_mu, 12) is null) then return 'sale_price'; end if;
  return null;
end $$;

create function bnx.property_at(p_property uuid, p_v bigint) returns setof bnx.property_event
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select e.* from bnx.property_event e where e.property_id = p_property and e.recorded_version <= p_v order by e.seq desc limit 1 $$;

create function bnx.property_values_at(p_property uuid, p_d date, p_v bigint) returns setof bnx.property_value_event
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select (x.e).* from (select distinct on (e.valued_on, e.source) e from bnx.property_value_event e
                        where e.property_id = p_property and e.recorded_version <= p_v and e.valued_on <= p_d
                        order by e.valued_on, e.source, e.seq desc) x where (x.e).event = 'recorded' $$;

create function bnx.property_costs_at(p_property uuid, p_d date, p_v bigint) returns setof bnx.property_cost_event
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select (x.e).* from (select distinct on (e.cost_id) e from bnx.property_cost_event e
                        where e.property_id = p_property and e.recorded_version <= p_v order by e.cost_id, e.seq desc) x
   where (x.e).event = 'recorded' and (x.e).spent_on <= p_d $$;

create function bnx.property_loans_at(p_v bigint) returns table(property_id uuid, loan_id uuid)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select x.property_id, x.loan_id from (select distinct on (e.property_id, e.loan_id) e.property_id, e.loan_id, e.event from bnx.property_loan_event e
                                         where e.recorded_version <= p_v order by e.property_id, e.loan_id, e.seq desc) x where x.event = 'linked' $$;

-- the value that counts for an account-currency at day D: the latest day, of one day the last recorded; none after the sale
create function bnx.property_value_at(p_ac uuid, p_d date, p_v bigint) returns table(property_id uuid, amount numeric, valued_on date, source text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select p.id, x.amount, x.valued_on, x.source from bnx.property p cross join lateral bnx.property_at(p.id, p_v) e
   cross join lateral (select v.* from bnx.property_values_at(p.id, p_d, p_v) v order by v.valued_on desc, v.seq desc limit 1) x
   where p.account_currency_id = p_ac and (e.sale_date is null or e.sale_date > p_d) $$;

-- ================================================================================================================ transactions of a property
-- every transaction with an entry of the Owner, or that corrects or reverses one: its property, null: to none
create function bnx.property_assigned(p_v bigint) returns table(journal_id uuid, property_id uuid)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with recursive ev as (select distinct on (e.journal_id) e.journal_id j, e.property_id p from bnx.journal_property_event e
                         where e.recorded_version <= p_v order by e.journal_id, e.recorded_version desc),
  d(j, p) as (select ev.j, ev.p from ev
              union all select c.replacement_journal_id, d.p from d join bnx.journal_correction c on c.original_journal_id = d.j and c.recorded_version <= p_v
               where c.replacement_journal_id is not null and not exists (select 1 from ev where ev.j = c.replacement_journal_id))
  select d.j, d.p from d
  union all select c.reversal_journal_id, d.p from d join bnx.journal_correction c on c.original_journal_id = d.j and c.recorded_version <= p_v $$;

-- the transactions of a property: the ones assigned to it, and the payments of its loans unless they are assigned elsewhere or
-- also pay the loan of another property
create function bnx.property_journals(p_property uuid, p_v bigint) returns table(journal_id uuid, basis text, loan_id uuid)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with a as materialized (select * from bnx.property_assigned(p_v)),
  k as materialized (select l.property_id, l.loan_id, j.journal_id from bnx.property_loans_at(p_v) l cross join lateral bnx.loan_journals(l.loan_id, p_v) j),
  mine as (select a.journal_id, 'ASSIGNED' basis from a where a.property_id = p_property
           union all select distinct k.journal_id, 'LOAN' from k
            where k.property_id = p_property and not exists (select 1 from a where a.journal_id = k.journal_id)
              and not exists (select 1 from k o where o.journal_id = k.journal_id and o.property_id <> p_property))
  select m.journal_id, m.basis, (select min(k.loan_id::text)::uuid from k where k.journal_id = m.journal_id and k.property_id = p_property)
    from mine m join bnx.visible_at(p_v) v on v.journal_id = m.journal_id $$;

create function bnx.journal_property_at(p_journal uuid, p_v bigint, out property_id uuid, out basis text)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare n int;
begin
  select a.property_id, 'ASSIGNED' into property_id, basis from bnx.property_assigned(p_v) a where a.journal_id = p_journal;
  if found then return; end if;
  select count(distinct l.property_id), min(l.property_id::text)::uuid into n, property_id
    from bnx.property_loans_at(p_v) l where exists (select 1 from bnx.loan_journals(l.loan_id, p_v) j where j.journal_id = p_journal);
  if n = 1 then basis := 'LOAN'; else property_id := null; basis := 'NONE'; end if;
end $$;

-- days per use between A and B
create function bnx.property_uses(e bnx.property_event, a date, b date) returns jsonb
language sql stable set search_path = pg_catalog, pg_temp as $$
  select coalesce(jsonb_object_agg(z.u, z.n), '{}') from (
    select x.u, sum(least(b, x.t, coalesce(e.sale_date, b)) - greatest(a, x.f) + 1)::int n
      from (select (y->>'from')::date f, y->>'use' u, coalesce(lead((y->>'from')::date) over (order by (y->>'from')::date) - 1, date '9999-12-31') t
              from jsonb_array_elements(e.uses) y) x
     where least(b, x.t, coalesce(e.sale_date, b)) >= greatest(a, x.f) group by x.u) z $$;

-- income, costs and loan interest of the property's transactions per calendar year (transaction date) and currency up to P_D; a year with
-- rental days and no transaction is a row of zeros. PARTIAL is set when a transaction or a loan is outside the reader's view.
create function bnx.property_rental(p_property uuid, p_vis uuid[], p_d date, p_v bigint, out years jsonb, out partial boolean)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare e bnx.property_event; cur text;
begin
  select * into e from bnx.property_at(p_property, p_v);
  select ac.currency into cur from bnx.property p join bnx.account_currency ac on ac.id = p.account_currency_id where p.id = p_property;
  with j as materialized (select x.*, je.transaction_date td, bnx.rpt_jvis(x.journal_id, p_vis, p_vis) seen
                            from bnx.property_journals(p_property, p_v) x join bnx.journal_entry je on je.id = x.journal_id where je.transaction_date <= p_d),
  l as (select extract(year from j.td)::int y, jl.currency cur, la.id la,
               case when la.kind = 'income' then 'income'
                    when j.loan_id is not null and not exists (select 1 from bnx.loan_contracts_at(j.loan_id, p_v) c where c.tax_category_id = la.id)
                     and (not exists (select 1 from bnx.loan_contracts_at(j.loan_id, p_v) c)
                          or exists (select 1 from bnx.loan_contracts_at(j.loan_id, p_v) c where c.interest_category_id = la.id)) then 'loan_interest'
                    else 'costs' end part, case when la.kind = 'income' then -jl.amount else jl.amount end amt
          from j join bnx.journal_line jl on jl.journal_id = j.journal_id join bnx.ledger_account la on la.id = jl.ledger_account_id
         where j.seen and la.kind in ('income','expense')),
  c as (select l.y, l.cur, l.part, l.la, sum(l.amt) amt from l group by 1, 2, 3, 4 having sum(l.amt) <> 0),
  ys as (select distinct l.y, l.cur from l
         union select g.y, cur from generate_series(extract(year from (e.uses->0->>'from')::date)::int, extract(year from least(p_d, coalesce(e.sale_date, p_d)))::int) g(y)
          where bnx.property_uses(e, make_date(g.y, 1, 1), least(make_date(g.y, 12, 31), p_d)) ? 'rental'),
  s as (select ys.y, ys.cur, coalesce(sum(c.amt) filter (where c.part = 'income'), 0) i, coalesce(sum(c.amt) filter (where c.part = 'costs'), 0) k,
               coalesce(sum(c.amt) filter (where c.part = 'loan_interest'), 0) n,
               coalesce(jsonb_agg(jsonb_build_object('part', c.part, 'category_id', c.la, 'name_en', g.name_en, 'name_zh', g.name_zh,
                                                     'amount', bnx.rpt_m(c.amt, ys.cur)) order by c.part, g.name_en, c.la) filter (where c.la is not null), '[]') cats
          from ys left join c on c.y = ys.y and c.cur = ys.cur left join lateral bnx.rpt_cat(c.la, p_v) g on true group by ys.y, ys.cur)
  select coalesce((select jsonb_agg(jsonb_build_object('year', s.y, 'currency', s.cur, 'income', bnx.rpt_m(s.i, s.cur), 'costs', bnx.rpt_m(s.k, s.cur),
                     'loan_interest', bnx.rpt_m(s.n, s.cur), 'result', bnx.rpt_m(s.i - s.k - s.n, s.cur),
                     'days', bnx.property_uses(e, make_date(s.y, 1, 1), least(make_date(s.y, 12, 31), p_d)), 'categories', s.cats) order by s.y, s.cur) from s), '[]'),
         exists (select 1 from j where not j.seen)
    into years, partial;
  partial := partial or exists (select 1 from bnx.property_loans_at(p_v) x join bnx.loan ln on ln.id = x.loan_id
                                 where x.property_id = p_property and not coalesce(ln.payable_account_currency_id = any(p_vis), false));
end $$;

-- ================================================================================================================ value, loans and owned share
create function bnx.property_view(p_property uuid, p_vis uuid[], p_d date, p_v bigint) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare p bnx.property; e bnx.property_event; val record; bal bnx.balance_result; cur text; mu int; lab text; cost numeric; base numeric; owed numeric := 0; r record;
        sold boolean; part boolean := false; unknown boolean := false; eq numeric; marks text[] := '{}'; ls jsonb := '[]'; lb bnx.balance_result; seen uuid[] := '{}';
begin
  select * into p from bnx.property where id = p_property;
  select * into e from bnx.property_at(p.id, p_v);
  select ac.currency, cu.minor_units, acc.label into cur, mu, lab from bnx.account_currency ac join bnx.currency cu on cu.code = ac.currency
    join bnx.account acc on acc.id = ac.account_id where ac.id = p.account_currency_id;
  sold := coalesce(e.sale_date <= p_d, false);
  bal := bnx.balance_at(p.account_currency_id, p_d, p_v);
  select * into val from bnx.property_value_at(p.account_currency_id, p_d, p_v);
  select sum(c.amount) into cost from bnx.property_costs_at(p.id, p_d, p_v) c;
  base := case when sold then null when val.amount is not null then val.amount when bal.status = 'ok' then bal.amount end;
  for r in select ln.id, ln.payable_account_currency_id ac, ln.start_date, acc.label from bnx.property_loans_at(p_v) x join bnx.loan ln on ln.id = x.loan_id
             join bnx.account_currency ac on ac.id = ln.payable_account_currency_id join bnx.account acc on acc.id = ac.account_id
            where x.property_id = p.id order by ln.start_date, ln.id loop
    if not (r.ac = any(p_vis)) then part := true; continue; end if;
    if r.start_date > p_d then continue; end if;
    lb := bnx.balance_at(r.ac, p_d, p_v);
    ls := ls || jsonb_build_array(jsonb_build_object('loan_id', r.id, 'account_currency_id', r.ac, 'account_label', r.label, 'start_date', r.start_date,
            'balance_status', lb.status, 'balance', case when lb.status = 'ok' then bnx.fin_money(-lb.amount, mu) end));
    if r.ac = any(seen) then continue; end if;                       -- two loans on one account: its balance counts once
    seen := seen || r.ac;
    if lb.status = 'ok' then owed := owed - lb.amount; else unknown := true; end if;
  end loop;
  eq := case when not unknown then base - owed end;
  if part then marks := marks || 'PARTIAL_SCOPE'::text; end if;
  if unknown then marks := marks || 'LOAN_BALANCE_UNKNOWN'::text; end if;
  if bal.status <> 'ok' then marks := marks || 'BOOK_UNKNOWN'::text; end if;
  if sold and bal.status = 'ok' and bal.amount <> 0 then marks := marks || 'BOOK_AFTER_SALE'::text; end if;
  return jsonb_build_object('property_id', p.id, 'account_currency_id', p.account_currency_id, 'account_label', lab, 'currency', cur, 'name', e.name, 'city', e.city,
    'region', e.region, 'country', e.country, 'building', e.building,
    'use', case when not sold then (select x->>'use' from jsonb_array_elements(e.uses) x where (x->>'from')::date <= p_d order by (x->>'from')::date desc limit 1) end,
    'sale', case when sold then jsonb_build_object('date', e.sale_date, 'price', bnx.fin_money(e.sale_price, mu)) end,
    'value', case when val.amount is not null then jsonb_build_object('amount', bnx.fin_money(val.amount, mu), 'valued_on', val.valued_on, 'source', val.source) end,
    'counts_at', case when sold then 'SOLD' when val.amount is not null then 'VALUE' when bal.status = 'ok' then 'COST' else 'UNKNOWN' end,
    'counted', bnx.fin_money(base, mu),
    'book_status', bal.status, 'book', case when bal.status = 'ok' then bnx.fin_money(bal.amount, mu) end,
    'recorded_cost', bnx.fin_money(cost, mu),
    'cost_difference', case when bal.status = 'ok' and not sold then bnx.fin_money(cost - bal.amount, mu) end,
    'change', case when val.amount is not null and (cost is not null or bal.status = 'ok') then bnx.fin_money(val.amount - coalesce(cost, bal.amount), mu) end,
    'change_against', case when val.amount is not null then case when cost is not null then 'RECORDED_COST' when bal.status = 'ok' then 'BOOK' end end,
    'loans', ls, 'owed', case when not unknown then bnx.fin_money(owed, mu) end,
    'owned', bnx.fin_money(eq, mu), 'owned_percent', case when base > 0 then bnx.r28_round(eq * 100 / base, 2, 'HALF_UP')::text end,
    'markers', to_jsonb(marks));
end $$;

-- the owners by the ownership records of the account at D; every part is rounded, the last owner takes the rest when the shares make 100
create function bnx.property_owners(p_property uuid, w jsonb, p_d date, p_v bigint) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare o record; out_ jsonb := '[]'; mu int; f text; x numeric; tot numeric; s jsonb := '{}'; i int := 0; n int; r jsonb;
begin
  select cu.minor_units into mu from bnx.currency cu where cu.code = w->>'currency';
  select count(*), sum(z.share) into n, tot from bnx.property p join bnx.account_currency ac on ac.id = p.account_currency_id
    cross join lateral bnx.ownership_at(ac.account_id, p_d, p_v) z where p.id = p_property and z.kind = 'legal_owner' and z.share > 0;
  for o in select z.party_id, z.share, y.display_name from bnx.property p join bnx.account_currency ac on ac.id = p.account_currency_id
             cross join lateral bnx.ownership_at(ac.account_id, p_d, p_v) z join bnx.party y on y.id = z.party_id
            where p.id = p_property and z.kind = 'legal_owner' and z.share > 0 order by y.display_name, z.party_id loop
    i := i + 1; r := jsonb_build_object('party_id', o.party_id, 'name', o.display_name, 'share', trim_scale(o.share)::text);
    foreach f in array array['counted', 'owed'] loop
      x := (w->>f)::numeric;
      x := case when i = n and tot = 100 then x - coalesce((s->>f)::numeric, 0) else bnx.r28_round(x * o.share / 100, mu, 'HALF_UP') end;
      s := s || jsonb_build_object(f, coalesce((s->>f)::numeric, 0) + x);
      r := r || jsonb_build_object(f, bnx.fin_money(x, mu));
    end loop;
    out_ := out_ || jsonb_build_array(r || jsonb_build_object('owned', bnx.fin_money((r->>'counted')::numeric - (r->>'owed')::numeric, mu)));
  end loop;
  return out_;
end $$;

-- ================================================================================================================ queries
create function bnx.property_for(a bnx.actor, p_id text) returns bnx.property
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare p bnx.property;
begin
  begin select * into p from bnx.property where id = p_id::uuid;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'property_id'); end;
  if p.id is null or not (p.account_currency_id in (select bnx.actor_visible_acs(a))) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  perform bnx.pol_require_module_for_ac(p.account_currency_id);
  return p;
end $$;

create function bnx.q_properties(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp set jit = off as $$
declare a bnx.actor := bnx.resolve_actor(cred); t record; vis uuid[]; r record; items jsonb := '[]';
begin
  perform bnx.require(a, 0);
  select * into t from bnx.loan_asof(q->>'as_of', q->>'ledger_version');
  vis := array(select bnx.actor_visible_acs(a));
  for r in select p.id, p.account_currency_id ac, e.name from bnx.property p cross join lateral bnx.property_at(p.id, t.v) e
            where p.account_currency_id = any(vis) order by e.sale_date is not null and e.sale_date <= t.d, e.name, p.id loop
    items := items || jsonb_build_array(bnx.property_view(r.id, vis, t.d, t.v) || jsonb_build_object('can_change', bnx.actor_can_post(a, r.ac)));
  end loop;
  return jsonb_build_object('as_of', t.d, 'ledger_version', t.v, 'items', items,
    'totals', coalesce((select jsonb_object_agg(z.cur, jsonb_build_object('counted', case when z.c0 then bnx.rpt_m(z.c, z.cur) end,
                                 'owed', case when z.o0 then bnx.rpt_m(z.o, z.cur) end, 'owned', case when z.c0 and z.o0 then bnx.rpt_m(z.c - z.o, z.cur) end, 'partial', z.p))
        from (select i->>'currency' cur, sum((i->>'counted')::numeric) c, bool_and(i->>'counted' is not null) c0, sum((i->>'owed')::numeric) o,
                     bool_and(i->>'owed' is not null) o0, bool_or(i->'markers' ? 'PARTIAL_SCOPE') p
                from jsonb_array_elements(items) i where i->>'counts_at' <> 'SOLD' group by 1) z), '{}'),
    'accounts_without_record', coalesce((select jsonb_agg(jsonb_build_object('account_currency_id', ac.id, 'account_label', acc.label, 'currency', ac.currency,
                                 'can_change', bnx.actor_can_post(a, ac.id)) order by acc.label, ac.currency, ac.id)
        from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
       where acc.kind = 'other_asset' and ac.id = any(vis)
         and not exists (select 1 from bnx.property p join bnx.property_event e on e.property_id = p.id and e.recorded_version <= t.v where p.account_currency_id = ac.id)), '[]'));
end $$;

create function bnx.q_property(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp set jit = off as $$
declare a bnx.actor := bnx.resolve_actor(cred); t record; vis uuid[]; p bnx.property; e bnx.property_event; w jsonb; mu int; y int; rent record;
begin
  perform bnx.require(a, 0);
  p := bnx.property_for(a, q->>'property_id');
  select * into t from bnx.loan_asof(q->>'as_of', q->>'ledger_version');
  begin y := coalesce((q->>'detail_year')::int, extract(year from t.d)::int);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'detail_year'); end;
  if y not between 1900 and 2200 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'detail_year'); end if;
  select * into e from bnx.property_at(p.id, t.v);
  if e.property_id is null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  w := bnx.property_view(p.id, vis, t.d, t.v);
  select cu.minor_units into mu from bnx.currency cu where cu.code = w->>'currency';
  select * into rent from bnx.property_rental(p.id, vis, t.d, t.v);
  return jsonb_build_object('as_of', t.d, 'ledger_version', t.v, 'detail_year', y,
    'property', w || jsonb_build_object('can_change', bnx.actor_can_post(a, p.account_currency_id), 'uses', e.uses, 'land_cost', bnx.fin_money(e.land_cost, mu)),
    'owners', bnx.property_owners(p.id, w, t.d, t.v),
    'values', coalesce((select jsonb_agg(jsonb_build_object('valued_on', x.valued_on, 'source', x.source, 'amount', bnx.fin_money(x.amount, mu), 'note', x.note)
                          order by x.valued_on desc, x.seq desc) from bnx.property_values_at(p.id, t.d, t.v) x), '[]'),
    'costs', coalesce((select jsonb_agg(jsonb_build_object('cost_id', x.cost_id, 'kind', x.kind, 'spent_on', x.spent_on, 'amount', bnx.fin_money(x.amount, mu),
                          'description', x.description) order by x.spent_on, x.kind desc, x.seq) from bnx.property_costs_at(p.id, t.d, t.v) x), '[]'),
    'rental', jsonb_build_object('years', rent.years, 'partial', rent.partial,
                'basis', 'before depreciation; loan principal is not a cost; not split between uses; not a tax calculation'),
    'transactions', coalesce((select jsonb_agg(jsonb_build_object('journal_id', je.id, 'date', je.transaction_date, 'description', je.description, 'basis', x.basis,
                                 'amounts', l.amts) order by je.transaction_date, je.id)
        from bnx.property_journals(p.id, t.v) x join bnx.journal_entry je on je.id = x.journal_id
        cross join lateral (select coalesce(jsonb_object_agg(z.cur, bnx.rpt_m(z.s, z.cur)), '{}') amts
                              from (select jl.currency cur, -sum(jl.amount) s from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
                                     where jl.journal_id = je.id and la.kind in ('income','expense') group by 1) z) l
       where (l.amts <> '{}' or x.basis = 'ASSIGNED') and extract(year from je.transaction_date) = y and je.transaction_date <= t.d and bnx.rpt_jvis(je.id, vis, vis)
         and je.economic_type <> 'correction_reversal'
         and not exists (select 1 from bnx.journal_correction c where c.original_journal_id = je.id and c.recorded_version <= t.v)), '[]'));
end $$;

-- ================================================================================================================ commands (app only)
create function bnx.cmd_record_property(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; p bnx.property; cur bnx.property_event; ac uuid; k text; ccy text; mu int; c jsonb; bad text; v bigint; us jsonb;
        isnew boolean := cmd->>'property_id' is null;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'record_property', cmd); if rc is not null then return rc; end if;
  if isnew then
    begin ac := (cmd->>'account_currency_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id'); end;
    if ac is null or not (ac in (select bnx.actor_visible_acs(a))) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
    perform bnx.pol_require_module_for_ac(ac);
  else
    p := bnx.property_for(a, cmd->>'property_id'); ac := p.account_currency_id;
    if cmd->>'account_currency_id' is not null and cmd->>'account_currency_id' <> ac::text then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id'); end if;
  end if;
  if not bnx.actor_can_post(a, ac) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  select acc.kind, x.currency, cu.minor_units into k, ccy, mu from bnx.account_currency x join bnx.account acc on acc.id = x.account_id join bnx.currency cu on cu.code = x.currency
   where x.id = ac for update of x;
  if isnew then
    if k <> 'other_asset' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id'); end if;
    if exists (select 1 from bnx.property x where x.account_currency_id = ac) then perform bnx.fail('ALREADY_RECORDED', 'P0409', 'account_currency_id'); end if;
  end if;
  c := jsonb_build_object('name', cmd->>'name', 'city', cmd->>'city', 'region', cmd->>'region', 'country', cmd->>'country', 'building', cmd->>'building', 'uses', cmd->'uses',
         'land_cost', cmd->>'land_cost', 'sale_date', cmd->>'sale_date', 'sale_price', cmd->>'sale_price');
  bad := bnx.property_problem(c, mu);
  if bad is not null then perform bnx.fail('VALIDATION_FAILED', 'P0422', bad); end if;
  select jsonb_agg(jsonb_build_object('from', (x->>'from')::date, 'use', x->>'use') order by (x->>'from')::date) into us from jsonb_array_elements(cmd->'uses') x;
  if not isnew then
    select * into cur from bnx.property_at(p.id, 9223372036854775807);
    if (cur.name, cur.city, cur.region, cur.country::text, cur.building, cur.uses, cur.land_cost, cur.sale_date, cur.sale_price) is not distinct from
       (btrim(c->>'name'), btrim(c->>'city'), nullif(btrim(c->>'region'), ''), c->>'country', c->>'building', us, (c->>'land_cost')::numeric, (c->>'sale_date')::date, (c->>'sale_price')::numeric) then
      return bnx.idem_end(a, 'record_property', cmd, jsonb_build_object('property_id', p.id, 'changed', false, 'ledger_version', (select version from bnx.ledger_state))); end if;
  end if;
  v := bnx.next_version();
  if isnew then
    insert into bnx.property(id, account_currency_id, created_by) values (gen_random_uuid(), ac, a.member_id) returning * into p;
  end if;
  insert into bnx.property_event(property_id, seq, recorded_version, name, city, region, country, building, uses, land_cost, sale_date, sale_price, recorded_by)
  values (p.id, coalesce(cur.seq, 0) + 1, v, btrim(c->>'name'), btrim(c->>'city'), nullif(btrim(c->>'region'), ''), c->>'country', c->>'building', us,
          (c->>'land_cost')::numeric, (c->>'sale_date')::date, (c->>'sale_price')::numeric, a.member_id);
  perform bnx.audit(a, 'record_property', jsonb_build_object('property_id', p.id, 'account_currency_id', ac), cmd, v);
  return bnx.idem_end(a, 'record_property', cmd, jsonb_build_object('property_id', p.id, 'changed', true, 'ledger_version', v));
end $$;

create function bnx.cmd_record_property_value(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; p bnx.property; e bnx.property_event; cur bnx.property_value_event; ev text := coalesce(cmd->>'event', 'recorded');
        d date; src text := cmd->>'source'; amt numeric; mu int; v bigint;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'record_property_value', cmd); if rc is not null then return rc; end if;
  p := bnx.property_for(a, cmd->>'property_id');
  if not bnx.actor_can_post(a, p.account_currency_id) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  select cu.minor_units into mu from bnx.account_currency x join bnx.currency cu on cu.code = x.currency where x.id = p.account_currency_id for update of x;
  select * into e from bnx.property_at(p.id, 9223372036854775807);
  if ev not in ('recorded','withdrawn') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'event'); end if;
  if coalesce(src, '') not in ('appraisal','municipal_assessment','own_estimate') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'source'); end if;
  begin d := (cmd->>'valued_on')::date; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'valued_on'); end;
  if d is null or d < date '1900-01-01' or d > bnx.rcr_today() or (ev = 'recorded' and d >= e.sale_date) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'valued_on'); end if;
  select x.* into cur from bnx.property_values_at(p.id, d, 9223372036854775807) x where x.valued_on = d and x.source = src;
  if ev = 'withdrawn' then
    if cur.property_id is null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  else
    amt := bnx.fin_dec(cmd->>'amount', mu, 12);
    if amt is null or amt <= 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'amount'); end if;
    if not bnx.property_text_ok(cmd->>'note', 200, false) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'note'); end if;
    if cur.amount = amt and cur.note is not distinct from nullif(btrim(cmd->>'note'), '') then
      return bnx.idem_end(a, 'record_property_value', cmd, jsonb_build_object('property_id', p.id, 'valued_on', d, 'source', src, 'event', ev, 'changed', false,
               'ledger_version', (select version from bnx.ledger_state))); end if;
  end if;
  v := bnx.next_version();
  insert into bnx.property_value_event(property_id, seq, recorded_version, event, valued_on, source, amount, note, recorded_by)
  values (p.id, coalesce((select max(x.seq) from bnx.property_value_event x where x.property_id = p.id), 0) + 1, v, ev, d, src, amt,
          case when ev = 'recorded' then nullif(btrim(cmd->>'note'), '') end, a.member_id);
  perform bnx.audit(a, 'record_property_value', jsonb_build_object('property_id', p.id, 'valued_on', d, 'source', src, 'event', ev), cmd, v);
  return bnx.idem_end(a, 'record_property_value', cmd, jsonb_build_object('property_id', p.id, 'valued_on', d, 'source', src, 'event', ev, 'changed', true, 'ledger_version', v));
end $$;

create function bnx.cmd_record_property_cost(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; p bnx.property; ev text := coalesce(cmd->>'event', 'recorded'); d date; k text := cmd->>'kind'; amt numeric; cid uuid;
        mu int; v bigint;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'record_property_cost', cmd); if rc is not null then return rc; end if;
  p := bnx.property_for(a, cmd->>'property_id');
  if not bnx.actor_can_post(a, p.account_currency_id) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  select cu.minor_units into mu from bnx.account_currency x join bnx.currency cu on cu.code = x.currency where x.id = p.account_currency_id for update of x;
  if ev not in ('recorded','withdrawn') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'event'); end if;
  if ev = 'withdrawn' then
    begin cid := (cmd->>'cost_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'cost_id'); end;
    if cid is null or not exists (select 1 from bnx.property_costs_at(p.id, date '9999-12-31', 9223372036854775807) x where x.cost_id = cid) then
      perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
    k := null;
  else
    if coalesce(k, '') not in ('purchase_price','closing_cost','improvement') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'kind'); end if;
    begin d := (cmd->>'spent_on')::date; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'spent_on'); end;
    if d is null or d < date '1900-01-01' or d > bnx.rcr_today() then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'spent_on'); end if;
    amt := bnx.fin_dec(cmd->>'amount', mu, 12);
    if amt is null or amt <= 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'amount'); end if;
    if not bnx.property_text_ok(cmd->>'description', 200, false) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'description'); end if;
    if k = 'purchase_price' and exists (select 1 from bnx.property_costs_at(p.id, date '9999-12-31', 9223372036854775807) x where x.kind = k) then
      perform bnx.fail('ALREADY_RECORDED', 'P0409', 'kind'); end if;
    cid := gen_random_uuid();
  end if;
  v := bnx.next_version();
  insert into bnx.property_cost_event(property_id, seq, recorded_version, cost_id, event, kind, spent_on, amount, description, recorded_by)
  values (p.id, coalesce((select max(x.seq) from bnx.property_cost_event x where x.property_id = p.id), 0) + 1, v, cid, ev, k, d, amt,
          case when ev = 'recorded' then nullif(btrim(cmd->>'description'), '') end, a.member_id);
  perform bnx.audit(a, 'record_property_cost', jsonb_build_object('property_id', p.id, 'cost_id', cid, 'event', ev), cmd, v);
  return bnx.idem_end(a, 'record_property_cost', cmd, jsonb_build_object('property_id', p.id, 'cost_id', cid, 'event', ev, 'ledger_version', v));
end $$;

create function bnx.cmd_link_property_loan(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; p bnx.property; l bnx.loan; ev text := coalesce(cmd->>'event', 'linked'); v bigint; ccy text; mine boolean;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'link_property_loan', cmd); if rc is not null then return rc; end if;
  p := bnx.property_for(a, cmd->>'property_id');
  l := bnx.loan_for(a, cmd->>'loan_id');
  if not bnx.actor_can_post(a, p.account_currency_id) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  perform bnx.r28_require_post(a, l);
  if ev not in ('linked','unlinked') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'event'); end if;
  perform 1 from bnx.account_currency x where x.id in (l.payable_account_currency_id, p.account_currency_id) order by x.id for update;
  select x.currency into ccy from bnx.account_currency x where x.id = p.account_currency_id;
  mine := exists (select 1 from bnx.property_loans_at(9223372036854775807) x where x.property_id = p.id and x.loan_id = l.id);
  if ev = 'linked' then
    if l.currency <> ccy then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'loan_id'); end if;
    -- one property per loan account: its balance is counted there and nowhere else
    if exists (select 1 from bnx.property_loans_at(9223372036854775807) x join bnx.loan o on o.id = x.loan_id
                where x.property_id <> p.id and o.payable_account_currency_id = l.payable_account_currency_id) then
      perform bnx.fail('ALREADY_RECORDED', 'P0409', 'loan_id'); end if;
  elsif not mine then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if ev = 'linked' and mine then
    return bnx.idem_end(a, 'link_property_loan', cmd, jsonb_build_object('property_id', p.id, 'loan_id', l.id, 'event', ev, 'changed', false,
             'ledger_version', (select version from bnx.ledger_state))); end if;
  v := bnx.next_version();
  insert into bnx.property_loan_event(property_id, seq, recorded_version, loan_id, event, recorded_by)
  values (p.id, coalesce((select max(x.seq) from bnx.property_loan_event x where x.property_id = p.id), 0) + 1, v, l.id, ev, a.member_id);
  perform bnx.audit(a, 'link_property_loan', jsonb_build_object('property_id', p.id, 'loan_id', l.id, 'event', ev), cmd, v);
  return bnx.idem_end(a, 'link_property_loan', cmd, jsonb_build_object('property_id', p.id, 'loan_id', l.id, 'event', ev, 'changed', true, 'ledger_version', v));
end $$;

create function bnx.cmd_set_transaction_property(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp set jit = off as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; j uuid; p bnx.property; v bigint; ac uuid; vis uuid[]; et text; e record;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'set_transaction_property', cmd); if rc is not null then return rc; end if;
  begin j := (cmd->>'journal_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'journal_id'); end;
  if not cmd ? 'property_id' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'property_id'); end if;
  if nullif(cmd->>'property_id', '') is not null then
    p := bnx.property_for(a, cmd->>'property_id');
    if not bnx.actor_can_post(a, p.account_currency_id) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  end if;
  vis := array(select bnx.actor_visible_acs(a));
  select je.economic_type::text into et from bnx.journal_entry je join bnx.visible_at(9223372036854775807) x on x.journal_id = je.id
   where je.id = j and bnx.rpt_jvis(je.id, vis, vis) for update of je;
  if not found then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  for ac in select x.id from bnx.journal_line jl join bnx.account_currency x on x.ledger_account_id = jl.ledger_account_id where jl.journal_id = j
            union select x from bnx.journal_unresolved_acs(j) x loop
    if not bnx.actor_can_post(a, ac) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  end loop;
  if exists (select 1 from bnx.journal_correction c where c.original_journal_id = j) then perform bnx.fail('ALREADY_CORRECTED', 'P0409'); end if;
  if et = 'correction_reversal' or not exists (select 1 from bnx.journal_line jl join bnx.ledger_account l on l.id = jl.ledger_account_id
                                                where jl.journal_id = j and l.kind in ('income','expense')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'journal_id'); end if;
  select * into e from bnx.journal_property_at(j, 9223372036854775807);
  if e.property_id is not distinct from p.id and (e.basis = 'ASSIGNED' or p.id is null) then
    return bnx.idem_end(a, 'set_transaction_property', cmd, jsonb_build_object('journal_id', j, 'property_id', p.id, 'changed', false,
             'ledger_version', (select version from bnx.ledger_state))); end if;
  v := bnx.next_version();
  insert into bnx.journal_property_event(journal_id, recorded_version, property_id, recorded_by) values (j, v, p.id, a.member_id);
  perform bnx.audit(a, 'set_transaction_property', jsonb_build_object('journal_id', j, 'property_id', p.id), cmd, v);
  return bnx.idem_end(a, 'set_transaction_property', cmd, jsonb_build_object('journal_id', j, 'property_id', p.id, 'changed', true, 'ledger_version', v));
end $$;

insert into bnx.function_scope values
 ('q_properties', 'finance.read', false, false, true, 'fin.property.list'),
 ('q_property', 'finance.read', false, false, true, 'fin.property.detail'),
 ('cmd_record_property', null, false, false, false, 'app only (tier 2)'),
 ('cmd_record_property_value', null, false, false, false, 'app only (tier 2)'),
 ('cmd_record_property_cost', null, false, false, false, 'app only (tier 2)'),
 ('cmd_link_property_loan', null, false, false, false, 'app only (tier 2)'),
 ('cmd_set_transaction_property', null, false, false, false, 'app only (tier 2)');

-- ================================================================================================================ net worth reports
-- ---------- MODIFY bnx.rpt_mkt (9076) ----------
create or replace function bnx.rpt_mkt(cred jsonb, p_sc uuid[], p_d date, p_v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare x uuid; r jsonb; out jsonb := '{}'; h record;                                                             -- 9131
begin
  for x in select ac.id from unnest(p_sc) s join bnx.account_currency ac on ac.id = s join bnx.account acc on acc.id = ac.account_id
            where acc.kind = 'investment' and (bnx.balance_at(ac.id, p_d, p_v)).status = 'ok' order by ac.id loop
    r := bnx.rpt_call('bnx.q_investment_position', cred, jsonb_build_object('account_currency_id', x, 'as_of', p_d, 'ledger_version', p_v), p_sc);
    out := out || jsonb_build_object(x::text, jsonb_build_object('currency', r->>'currency',
             'market_value', r->'totals'->>'market_value', 'unrealized', r->'totals'->>'unrealized',
             'cost_remaining', r->'totals'->>'cost_remaining',
             'statuses', coalesce((select jsonb_agg(distinct i->'valuation'->>'status') from jsonb_array_elements(r->'instruments') i), '[]')));
  end loop;
  -- 9131: a property at its latest confirmed value; without one it is not listed here and counts at cost
  for h in select ac.id, ac.currency, (bnx.balance_at(ac.id, p_d, p_v)).amount book, pv.*
             from unnest(p_sc) s join bnx.account_currency ac on ac.id = s cross join lateral bnx.property_value_at(ac.id, p_d, p_v) pv
            where (bnx.balance_at(ac.id, p_d, p_v)).status = 'ok' order by ac.id loop
    out := out || jsonb_build_object(h.id::text, jsonb_build_object('currency', h.currency, 'market_value', h.amount::text, 'unrealized', (h.amount - h.book)::text,
             'cost_remaining', h.book::text, 'statuses', '[]'::jsonb, 'valued_on', h.valued_on, 'value_source', h.source));
  end loop;
  return out;
end $$;

-- ---------- MODIFY bnx.rpt_b01 (9076) ----------
create or replace function bnx.rpt_b01(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare d date := (p->>'d')::date; rc text := p->>'rc'; lang text := p->>'lang'; nw jsonb; mk jsonb; rows jsonb; tot jsonb := '{}';
        cur text; t jsonb; madj numeric; mnull boolean; fx jsonb; qual jsonb := '[]'; rep jsonb := '{}'; rsum numeric := 0;
        rmissing boolean := false; rmu int;
begin
  nw := bnx.rpt_nw(cred, sc, d, v);
  mk := bnx.rpt_mkt(cred, sc, d, v);
  select coalesce(jsonb_agg(bnx.rpt_acmeta((l->>'account_currency_id')::uuid, lang, d, v) || jsonb_build_object(
            'key', l->>'account_currency_id', 'status', l->>'status', 'class', l->>'presented_class',
            'amount', bnx.rpt_m((l->>'presented_amount')::numeric, l->>'currency'), 'eliminated_r28', l->'eliminated_r28',
            'market_value', bnx.rpt_m((mk->(l->>'account_currency_id')->>'market_value')::numeric, l->>'currency'),
            'unrealized', bnx.rpt_m((mk->(l->>'account_currency_id')->>'unrealized')::numeric, l->>'currency'),
            'drill', jsonb_build_object('acs', jsonb_build_array(l->>'account_currency_id'), 'to', d))
            || case when mk->(l->>'account_currency_id') ? 'valued_on' then                                              -- 9131
                 jsonb_build_object('valued_on', mk->(l->>'account_currency_id')->'valued_on', 'value_source', mk->(l->>'account_currency_id')->'value_source')
               else '{}' end
          order by l->>'currency', l->>'account_kind', l->>'account_currency_id'), '[]')
    into rows from jsonb_array_elements(nw->'lines') l;
  select coalesce(jsonb_agg(jsonb_build_object('kind', 'price', 'ref', e.k, 'status', s.st) order by e.k, s.st), '[]') into qual
    from jsonb_each(mk) e(k, x) cross join lateral jsonb_array_elements_text(x->'statuses') s(st)
   where s.st in ('STALE_NAV', 'MISSING_NAV', 'NAV_FX_MISSING');
  for cur, t in select key, value from jsonb_each(nw->'totals_by_currency') order by key loop
    select sum((x->>'unrealized')::numeric), bool_or(x->>'unrealized' is null) into madj, mnull
      from jsonb_each(mk) e(k, x) where x->>'currency' = cur;
    tot := tot || jsonb_build_object(cur, jsonb_build_object(
      'assets', bnx.rpt_m((t->>'assets')::numeric, cur), 'liabilities', bnx.rpt_m((t->>'liabilities')::numeric, cur),
      'known_net', bnx.rpt_m((t->>'known_net')::numeric, cur), 'eliminated_r28', bnx.rpt_m((t->>'eliminated_r28')::numeric, cur),
      'unresolved_out', bnx.rpt_m((t->>'unresolved_out')::numeric, cur), 'unresolved_in', bnx.rpt_m((t->>'unresolved_in')::numeric, cur),
      'provisional_net', bnx.rpt_m((t->>'provisional_net')::numeric, cur), 'complete', t->'complete',
      'market_adjustment', case when not coalesce(mnull, false) then bnx.rpt_m(coalesce(madj, 0), cur) end,
      'net_at_valuation', case when not coalesce(mnull, false) then bnx.rpt_m((t->>'known_net')::numeric + coalesce(madj, 0), cur) end));
    if rc is not null then
      fx := bnx.fx_rate_at(cur, rc, d, v);
      if bnx.rpt_fxq(cur, rc, fx) is not null then qual := qual || jsonb_build_array(bnx.rpt_fxq(cur, rc, fx)); end if;
      if fx->>'rate' is null then rmissing := true;
      else rsum := rsum + (t->>'known_net')::numeric * (fx->>'rate')::numeric; end if;
      rep := rep || jsonb_build_object(cur, jsonb_build_object('rate', fx->>'rate', 'rate_quality', fx->>'quality',
               'rate_date', fx->>'rate_date', 'known_net', bnx.rpt_m((t->>'known_net')::numeric * (fx->>'rate')::numeric, rc)));
    end if;
  end loop;
  return jsonb_build_object('rows', rows, 'totals', tot, 'quality', qual,
    'reporting', case when rc is not null then jsonb_build_object('currency', rc, 'by_currency', rep,
                   'known_net', case when not rmissing then bnx.rpt_m(rsum, rc) end) end,
    'flags', coalesce((select jsonb_agg(w) from jsonb_array_elements_text(nw->'scope_warnings') w where w = 'R28_COUNTERPART_NOT_VISIBLE'), '[]'),
    'basis', 'book value at the ledger version, positive for assets and for amounts owed; market value and unrealized gain of '
             || 'investments beside it (net_at_valuation = known_net + market_adjustment); Unresolved Funds beside the known net (BR-ACC-6)'
             || case when exists (select 1 from jsonb_each(mk) e(k, x) where x ? 'valued_on') then                          -- 9131
                  '; a property at its latest confirmed value, with its date and source, and at cost without one (BR-AST-2)' else '' end);
end $$;

-- ---------- MODIFY bnx.snapshot_status_reasons (9093) ----------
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
                         and least(bnx.effective_posting_date(je.id, x.vnow),
                                   case when 'tax_tag' = any(x.deps) then je.transaction_date end) <= x.d)       -- 9093
           or ('ledger' = any(x.deps) and not x.rbal                                       -- 9093: Unresolved Funds explained since
               and exists (select 1 from bnx.clearing_item_event e join bnx.clearing_item c on c.id = e.clearing_item_id
                             join bnx.journal_entry je on je.id = e.resolved_by_journal
                            where c.account_currency_id = any(s.projection_account_currency_ids)
                              and bnx.journal_counts_at(je.id, 9223372036854775807) and not bnx.journal_counts_at(je.id, s.ledger_version)
                              and least(bnx.effective_posting_date(je.id, x.vnow),
                                        case when 'tax_tag' = any(x.deps) then je.transaction_date end) <= x.d))
         then 'LEDGER_CHANGED_IN_SCOPE' end,
    case when 'ledger' = any(x.deps) and exists (select 1 from bnx.journal_correction jc join bnx.journal_line jl on jl.journal_id = jc.original_journal_id
                        join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                       where jc.recorded_version > s.ledger_version and ac.id = any(s.projection_account_currency_ids)
                         and least(bnx.effective_posting_date(jc.original_journal_id, s.ledger_version),
                                   case when 'tax_tag' = any(x.deps) then (select je.transaction_date from bnx.journal_entry je
                                                                            where je.id = jc.original_journal_id) end) <= x.d)   -- 9093
           or ('ledger' = any(x.deps) and not x.rbal                                       -- 9093: an explanation undone since
               and exists (select 1 from bnx.journal_correction jc join bnx.clearing_item_event e on e.resolved_by_journal = jc.original_journal_id
                             join bnx.clearing_item c on c.id = e.clearing_item_id join bnx.journal_entry je on je.id = jc.original_journal_id
                            where jc.recorded_version > s.ledger_version and c.account_currency_id = any(s.projection_account_currency_ids)
                              and bnx.journal_counts_at(je.id, s.ledger_version)
                              and least(bnx.effective_posting_date(je.id, s.ledger_version),
                                        case when 'tax_tag' = any(x.deps) then je.transaction_date end) <= x.d))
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
           or ('price' = any(x.deps) and exists (select 1 from bnx.property p where p.account_currency_id = any(s.projection_account_currency_ids)     -- 9131
                and (exists (select 1 from bnx.property_value_event e where e.property_id = p.id and e.recorded_version > s.ledger_version and e.valued_on <= x.d)
                     or exists (select 1 from bnx.property_event e where e.property_id = p.id and e.recorded_version > s.ledger_version
                                 and least(e.sale_date, (select o.sale_date from bnx.property_at(p.id, s.ledger_version) o)) <= x.d
                                 and e.sale_date is distinct from (select o.sale_date from bnx.property_at(p.id, s.ledger_version) o)))))
         then 'PRICE_CHANGED' end,
    case when not x.rbal and exists (select 1 from bnx.report_definition rd where rd.report_id = s.report_code
                         and rd.version > coalesce(nullif(split_part(s.report_definition_version, '/', 2), '')::int, 0))
         then 'DEFINITION_CHANGED' end,
    -- 9093 (BR-TAX-5): a tag of a category with spending of the report's year, or the person of a transaction of that year
    case when 'tax_tag' = any(x.deps)
          and (exists (select 1 from bnx.category_tax_tag_event t where t.recorded_version > s.ledger_version
                        and exists (select 1 from bnx.journal_line jl join bnx.journal_entry je on je.id = jl.journal_id
                                     where jl.ledger_account_id = t.category_id and extract(year from je.transaction_date) = extract(year from x.d)
                                       and bnx.rpt_jvis(je.id, s.projection_account_currency_ids, s.projection_account_currency_ids)))
               or exists (select 1 from bnx.journal_taxpayer_event t join bnx.journal_entry je on je.id = t.journal_id
                           where t.recorded_version > s.ledger_version and extract(year from je.transaction_date) = extract(year from x.d)
                             and bnx.rpt_jvis(je.id, s.projection_account_currency_ids, s.projection_account_currency_ids)))
         then 'TAX_TAG_CHANGED' end], null)
  from x
$$;

select bnx.apply_grants();
-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_link_property_loan(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_link_property_loan","description":"In the app only: link a loan the household owes to a property, or remove the link (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"event":{},"loan_id":{},"property_id":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.link_property_loan","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/link_property_loan","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_property(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_property","description":"In the app only: record a property on an account for other assets, or change it: name, city, region, country (never a street address), kind of building, its uses by date, land cost and a sale. Posts nothing (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"building":{},"city":{},"country":{},"land_cost":{},"name":{},"property_id":{},"region":{},"sale_date":{},"sale_price":{},"uses":{"type":"array"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_property","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_property","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_property_cost(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_property_cost","description":"In the app only: record, change or remove one cost of a property: purchase price, closing cost or improvement. Posts nothing (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"amount":{},"cost_id":{"format":"uuid","type":"string"},"description":{},"event":{},"kind":{},"property_id":{},"spent_on":{"format":"date","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_property_cost","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_property_cost","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_property_value(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_property_value","description":"In the app only: record, replace or remove the value of a property on a day, with its source (appraisal, municipal assessment or own estimate). From its day on the property counts in net worth at this value (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"amount":{},"event":{},"note":{},"property_id":{},"source":{},"valued_on":{"format":"date","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_property_value","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_property_value","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_set_transaction_property(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_transaction_property","description":"In the app only: assign a transaction with income or spending to a property for its rental result, or remove the assignment (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"journal_id":{"format":"uuid","type":"string"},"property_id":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_transaction_property","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_transaction_property","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_properties(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_properties","description":"Homes, rental properties and land the connection sees: latest value, cost, loans on them and the part owned. No street address is kept.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"description":"Date of the figures (default: today)","format":"date","type":"string"},"ledger_version":{"description":"Read at this ledger version (replay); default: current","pattern":"^-?[0-9]{1,18}$","type":["integer","string"]}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.property.list","needs_ac_subset":true,"output_schema":{"additionalProperties":true,"properties":{"accounts_without_record":{"description":"Accounts for other assets that have no property record","items":{"properties":{"account_currency_id":{"format":"uuid","type":"string"},"account_label":{"type":"string"},"can_change":{"type":"boolean"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"}},"required":["account_currency_id","account_label","currency","can_change"],"type":"object"},"type":"array"},"as_of":{"format":"date","type":"string"},"items":{"items":{"properties":{"account_currency_id":{"format":"uuid","type":"string"},"account_label":{"type":"string"},"book":{"description":"Balance of the property's ledger account","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"book_status":{"enum":["ok","NO_OPENING","BEFORE_OPENING"],"type":"string"},"building":{"enum":["detached","semi_detached","townhouse","condominium","multi_unit","land","other"],"type":"string"},"can_change":{"type":"boolean"},"change":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"change_against":{"enum":["RECORDED_COST","BOOK",null],"type":["string","null"]},"city":{"type":["string","null"]},"cost_difference":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"counted":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"country":{"type":["string","null"]},"counts_at":{"description":"How the property counts in net worth: at its latest value, else at book cost","enum":["SOLD","VALUE","COST","UNKNOWN"],"type":"string"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"loans":{"items":{"properties":{"account_currency_id":{"format":"uuid","type":"string"},"account_label":{"type":"string"},"balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"balance_status":{"enum":["ok","NO_OPENING","BEFORE_OPENING"],"type":"string"},"loan_id":{"format":"uuid","type":"string"},"start_date":{"format":"date","type":"string"}},"required":["loan_id","account_currency_id","account_label","start_date","balance_status","balance"],"type":"object"},"type":"array"},"markers":{"description":"PARTIAL_SCOPE: the view does not cover everything, label the answer as partial","items":{"enum":["PARTIAL_SCOPE","LOAN_BALANCE_UNKNOWN","BOOK_UNKNOWN","BOOK_AFTER_SALE"],"type":"string"},"type":"array"},"name":{"type":"string"},"owed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"owned":{"description":"Counted value less the loans on it","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"owned_percent":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"property_id":{"format":"uuid","type":"string"},"recorded_cost":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"region":{"type":["string","null"]},"sale":{"properties":{"date":{"format":"date","type":"string"},"price":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["date","price"],"type":["object","null"]},"use":{"enum":["home","rental","second_home","land",null],"type":["string","null"]},"value":{"description":"The latest recorded value at the date","properties":{"amount":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"source":{"description":"own_estimate: say it is the owner's estimate","enum":["appraisal","municipal_assessment","own_estimate"],"type":"string"},"valued_on":{"format":"date","type":"string"}},"required":["amount","valued_on","source"],"type":["object","null"]}},"required":["property_id","account_currency_id","account_label","currency","name","city","region","country","building","use","sale","value","counts_at","counted","book_status","book","recorded_cost","cost_difference","change","change_against","loans","owed","owned","owned_percent","markers","can_change"],"type":"object"},"type":"array"},"ledger_version":{"description":"Cite this ledger version with every figure","type":"integer"},"totals":{"additionalProperties":{"properties":{"counted":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"owed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"owned":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"partial":{"type":"boolean"}},"required":["counted","owed","owned","partial"],"type":"object"},"description":"Per currency, without sold properties","type":"object"}},"required":["as_of","ledger_version","items","totals","accounts_without_record"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/properties","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_property(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_property","description":"One property: values, costs, loans, owners' shares, rental result by calendar year and its transactions in one year. The rental result is not a tax calculation.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"description":"Date of the figures (default: today)","format":"date","type":"string"},"detail_year":{"description":"Calendar year shown in detail (default: the year of as_of)","pattern":"^[0-9]{4}$","type":["integer","string"]},"ledger_version":{"description":"Read at this ledger version (replay); default: current","pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"property_id":{"description":"A property from fin.property.list","format":"uuid","type":"string"}},"required":["property_id"],"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.property.detail","needs_ac_subset":true,"output_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"costs":{"items":{"properties":{"amount":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"cost_id":{"format":"uuid","type":"string"},"description":{"type":["string","null"]},"kind":{"enum":["purchase_price","closing_cost","improvement"],"type":"string"},"spent_on":{"format":"date","type":"string"}},"required":["cost_id","kind","spent_on","amount","description"],"type":"object"},"type":"array"},"detail_year":{"type":"integer"},"ledger_version":{"description":"Cite this ledger version with every figure","type":"integer"},"owners":{"items":{"properties":{"counted":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"name":{"type":"string"},"owed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"owned":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"party_id":{"format":"uuid","type":"string"},"share":{"description":"Percent","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"}},"required":["party_id","name","share","counted","owed","owned"],"type":"object"},"type":"array"},"property":{"properties":{"account_currency_id":{"format":"uuid","type":"string"},"account_label":{"type":"string"},"book":{"description":"Balance of the property's ledger account","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"book_status":{"enum":["ok","NO_OPENING","BEFORE_OPENING"],"type":"string"},"building":{"enum":["detached","semi_detached","townhouse","condominium","multi_unit","land","other"],"type":"string"},"can_change":{"type":"boolean"},"change":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"change_against":{"enum":["RECORDED_COST","BOOK",null],"type":["string","null"]},"city":{"type":["string","null"]},"cost_difference":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"counted":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"country":{"type":["string","null"]},"counts_at":{"description":"How the property counts in net worth: at its latest value, else at book cost","enum":["SOLD","VALUE","COST","UNKNOWN"],"type":"string"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"land_cost":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"loans":{"items":{"properties":{"account_currency_id":{"format":"uuid","type":"string"},"account_label":{"type":"string"},"balance":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"balance_status":{"enum":["ok","NO_OPENING","BEFORE_OPENING"],"type":"string"},"loan_id":{"format":"uuid","type":"string"},"start_date":{"format":"date","type":"string"}},"required":["loan_id","account_currency_id","account_label","start_date","balance_status","balance"],"type":"object"},"type":"array"},"markers":{"description":"PARTIAL_SCOPE: the view does not cover everything, label the answer as partial","items":{"enum":["PARTIAL_SCOPE","LOAN_BALANCE_UNKNOWN","BOOK_UNKNOWN","BOOK_AFTER_SALE"],"type":"string"},"type":"array"},"name":{"type":"string"},"owed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"owned":{"description":"Counted value less the loans on it","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"owned_percent":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"property_id":{"format":"uuid","type":"string"},"recorded_cost":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"region":{"type":["string","null"]},"sale":{"properties":{"date":{"format":"date","type":"string"},"price":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["date","price"],"type":["object","null"]},"use":{"enum":["home","rental","second_home","land",null],"type":["string","null"]},"uses":{"items":{"properties":{"from":{"format":"date","type":"string"},"use":{"enum":["home","rental","second_home","land"],"type":"string"}},"required":["from","use"],"type":"object"},"type":"array"},"value":{"description":"The latest recorded value at the date","properties":{"amount":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"source":{"description":"own_estimate: say it is the owner's estimate","enum":["appraisal","municipal_assessment","own_estimate"],"type":"string"},"valued_on":{"format":"date","type":"string"}},"required":["amount","valued_on","source"],"type":["object","null"]}},"required":["property_id","account_currency_id","account_label","currency","name","city","region","country","building","use","sale","value","counts_at","counted","book_status","book","recorded_cost","cost_difference","change","change_against","loans","owed","owned","owned_percent","markers","can_change","uses","land_cost"],"type":"object"},"rental":{"properties":{"basis":{"type":"string"},"partial":{"description":"True: some entries are not visible, label the answer as partial","type":"boolean"},"years":{"items":{"properties":{"categories":{"items":{"properties":{"amount":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"category_id":{"format":"uuid","type":"string"},"name_en":{"type":["string","null"]},"name_zh":{"type":["string","null"]},"part":{"enum":["income","costs","loan_interest"],"type":"string"}},"required":["part","category_id","name_en","name_zh","amount"],"type":"object"},"type":"array"},"costs":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"days":{"additionalProperties":{"type":"integer"},"description":"Days per use in the year","type":"object"},"income":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"loan_interest":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"result":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"year":{"type":"integer"}},"required":["year","currency","income","costs","loan_interest","result","days","categories"],"type":"object"},"type":"array"}},"required":["years","partial","basis"],"type":"object"},"transactions":{"items":{"properties":{"amounts":{"additionalProperties":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"type":"object"},"basis":{"enum":["ASSIGNED","LOAN"],"type":"string"},"date":{"format":"date","type":"string"},"description":{"type":["string","null"]},"journal_id":{"format":"uuid","type":"string"}},"required":["journal_id","date","description","basis","amounts"],"type":"object"},"type":"array"},"values":{"items":{"properties":{"amount":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"note":{"type":["string","null"]},"source":{"enum":["appraisal","municipal_assessment","own_estimate"],"type":"string"},"valued_on":{"format":"date","type":"string"}},"required":["valued_on","source","amount","note"],"type":"object"},"type":"array"}},"required":["as_of","ledger_version","detail_year","property","owners","values","costs","rental","transactions"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/property","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END
reset role;
