-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9072_v2_tax_income_slips.sql -- BR V2.1 WP6: BR-TAX-1, BR-TAX-3, BR-INV-2; AT-BR-S27 (groundwork for AT-BR-S10).
-- docs/v2/WP6_Tax_Income_Slips.md. Tax facts are kept apart from the economic ledger: a slip is evidence, never income.
--   NEW    bnx.investment_distribution (append-only): a cash or reinvested distribution, or a return of capital, of one
--          instrument on one investment account-currency, with its tax character as evidenced (unknown stays unknown),
--          withholding, and the journal that carries it (income lines or the account movement must evidence it).
--          cmd_record_distribution (tier 2): a reinvested distribution creates its lot (cost = the amount reinvested).
--   MODIFY q_tax_cost_pools (9070): a return of capital reduces the pool's adjusted cost base; a base that would turn
--          negative is shown as ACB_NEGATIVE without figures (exceptional treatment: review, never applied silently).
--   MODIFY cmd_record_tax_regime (9070): also deposit accounts (a registered plan can be a savings deposit).
--   NEW    bnx.tax_slip (append-only): a tax slip as issued, per taxpayer, tax year, account and slip type, amounts by
--          tax character, optional explanations of differences, amended slips supersede; cmd_record_tax_slip (tier 3).
--   NEW    q_rp16_tax_income (finance.read, RP-16): banking and investment income of one tax year per taxpayer by tax
--          allocation, account, currency and character, in the original currency and on the tax FX basis; outside
--          (registered regime), review (unknown character, unknown regime, ambiguous account) and unresolved (no or
--          partial allocation) kept apart; returns of capital listed, not income; slips reconciled to ledger income.
-- Owner decisions applied (standing rule 2026-12-16, recorded in the WP6 doc): a tax year is the calendar year; an
-- account without a recorded regime is reviewed, never assumed taxable; foreign amounts on the 'tax' FX basis of the
-- income date (missing = FX_MISSING, never another basis); no threshold for an expected slip (any taxable income without
-- a slip is listed as missing evidence); a negative cost base is flagged for review and not reset.
set role bnx_definer;

-- ---------- NEW distributions and returns of capital (BR-INV-2, BR-TAX-1) ----------
create table bnx.investment_distribution(
  id uuid primary key, account_currency_id uuid not null references bnx.account_currency, instrument_id uuid not null,
  kind text not null check (kind in ('cash','reinvested','return_of_capital')),
  tax_character text not null check (tax_character in ('interest','eligible_dividend','other_dividend','foreign_income',
                                                       'capital_gain_distribution','other_income','return_of_capital','unknown')),
  paid_on date not null, amount numeric(20,4) not null check (amount > 0),
  withholding numeric(20,4) not null default 0 check (withholding >= 0 and withholding <= amount),
  units numeric(28,8) check (units > 0), lot_id uuid references bnx.investment_lot,
  journal_id uuid not null references bnx.journal_entry,
  evidence_ref jsonb check (evidence_ref is null or jsonb_typeof(evidence_ref) = 'object'),
  recorded_by uuid not null references bnx.member, recorded_version bigint not null, recorded_at timestamptz not null default now(),
  check ((kind = 'return_of_capital') = (tax_character = 'return_of_capital')),
  check ((kind = 'reinvested') = (units is not null and lot_id is not null)));
create index investment_distribution_ac on bnx.investment_distribution(account_currency_id, instrument_id, paid_on);
create index investment_distribution_j on bnx.investment_distribution(journal_id);
create trigger t_append_only before update or delete on bnx.investment_distribution for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('investment_distribution','F');
insert into bnx.flag_enforcement_point values ('investment_distribution','account_currency_id','INSERT','9072','bnx');
create trigger t_scope_flag_investment_distribution before insert on bnx.investment_distribution
  for each row execute function bnx.trg_scope_flag('account_currency_id');

create function bnx.cmd_record_distribution(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _acid uuid; _ins uuid; _d date; _j uuid; _k text := cmd->>'kind';
        _ch text := cmd->>'tax_character'; _amt numeric; _wh numeric := 0; _u numeric; _mu int; _ak text; _cur char(3);
        _mv numeric; v bigint; nid uuid := gen_random_uuid(); _lot uuid;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'record_distribution', cmd); if rc is not null then return rc; end if;
  begin _acid := (cmd->>'account_currency_id')::uuid; _ins := (cmd->>'instrument_id')::uuid; _d := (cmd->>'paid_on')::date;
        _j := (cmd->>'journal_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id, instrument_id, paid_on or journal_id'); end;
  select acc.kind, cu.minor_units, ac.currency into _ak, _mu, _cur from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
    join bnx.currency cu on cu.code = ac.currency where ac.id = _acid;
  if _ak is null then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if not bnx.actor_can_post(a, _acid) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  _amt := bnx.fin_dec(cmd->>'amount', _mu, 16);
  if cmd ? 'withholding' then _wh := bnx.fin_dec(cmd->>'withholding', _mu, 16); end if;
  if cmd ? 'units' then _u := bnx.fin_dec(cmd->>'units', 8, 20); end if;
  if _ak <> 'investment' or _ins is null or _d is null or _j is null or _amt is null or _amt <= 0 or _wh is null or _wh > _amt
     or coalesce(_k, '') not in ('cash','reinvested','return_of_capital')
     or coalesce(_ch, '') not in ('interest','eligible_dividend','other_dividend','foreign_income','capital_gain_distribution',
                                  'other_income','return_of_capital','unknown')
     or (_k = 'return_of_capital') <> (_ch = 'return_of_capital') or (_k = 'return_of_capital' and _wh > 0)
     or (_k = 'reinvested') <> (_u is not null and _u > 0) or (_k <> 'reinvested' and cmd ? 'units')
     or (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'investment account, instrument_id, kind, tax_character, amount, withholding, units, paid_on or evidence_ref');
  end if;
  if not bnx.journal_counts_at(_j, 9223372036854775807) or bnx.journal_movement(_j, _acid) is null then
    perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  _mv := bnx.journal_movement(_j, _acid);
  -- the journal evidences the amount: income lines for a distribution, the account's outflow for a return of capital
  if _k in ('cash','reinvested') and bnx.journal_income_credit(_j, _cur) < _amt then
    perform bnx.fail('INCOME_NOT_EVIDENCED', 'P0422', 'the journal''s income lines are below the distribution'); end if;
  if _k = 'reinvested' and _mv < _amt - _wh then
    perform bnx.fail('MOVEMENT_NOT_EVIDENCED', 'P0422', 'the reinvested amount does not reach the account'); end if;
  if _k = 'return_of_capital' and _mv > -_amt then
    perform bnx.fail('MOVEMENT_NOT_EVIDENCED', 'P0422', 'the account does not return the capital in this journal'); end if;
  v := bnx.next_version();
  if _k = 'reinvested' then
    _lot := gen_random_uuid();
    insert into bnx.investment_lot(id, account_currency_id, instrument_id, units, cost, acquired_on, source_journal_id, evidence_ref,
                                   recorded_by, recorded_version)
    -- cost = what was reinvested (gross less withholding)
    values (_lot, _acid, _ins, _u, _amt - _wh, _d, _j, coalesce(cmd->'evidence_ref', '{}'::jsonb) || jsonb_build_object('distribution_id', nid),
            a.member_id, v);
  end if;
  insert into bnx.investment_distribution(id, account_currency_id, instrument_id, kind, tax_character, paid_on, amount, withholding,
                                          units, lot_id, journal_id, evidence_ref, recorded_by, recorded_version)
  values (nid, _acid, _ins, _k, _ch, _d, _amt, _wh, _u, _lot, _j, cmd->'evidence_ref', a.member_id, v);
  perform bnx.audit(a, 'record_distribution', jsonb_build_object('distribution_id', nid, 'kind', _k), cmd, v);
  return bnx.idem_end(a, 'record_distribution', cmd, jsonb_strip_nulls(jsonb_build_object('distribution_id', nid, 'lot_id', _lot,
                                                                                         'ledger_version', v)));
end $$;

-- ---------- MODIFY cmd_record_tax_regime (9070): investment and deposit accounts ----------
create or replace function bnx.cmd_record_tax_regime(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; acc uuid; d date; v bigint; nid uuid := gen_random_uuid();
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'record_tax_regime', cmd); if rc is not null then return rc; end if;
  begin acc := (cmd->>'account_id')::uuid; d := (cmd->>'effective_from')::date;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_id or effective_from'); end;
  if not exists (select 1 from bnx.account x where x.id = acc and x.kind in ('investment','bank_deposit')) then             -- 9072
    perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if d is null or coalesce(cmd->>'regime', '') not in ('taxable','tfsa','rrsp','rrif','resp','fhsa','lira','other_registered')
     or coalesce(cmd->>'evidence_kind', 'owner_confirmed') not in ('statement_header','member_declared','owner_confirmed','document')
     or (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'regime, effective_from, evidence_kind or evidence_ref'); end if;
  v := bnx.next_version();
  insert into bnx.account_tax_regime_event(id, account_id, regime, effective_from, evidence_kind, evidence_ref, recorded_version, actor)
  values (nid, acc, cmd->>'regime', d, coalesce(cmd->>'evidence_kind', 'owner_confirmed'), cmd->'evidence_ref', v, a.member_id);
  perform bnx.audit(a, 'record_tax_regime', jsonb_build_object('account_id', acc, 'regime', cmd->>'regime'), cmd, v);
  return bnx.idem_end(a, 'record_tax_regime', cmd, jsonb_build_object('event_id', nid, 'ledger_version', v));
end $$;

-- ---------- MODIFY q_tax_cost_pools (9070): returns of capital ----------
-- one pool row with its returns of capital; a negative base withholds the figures (review)
create function bnx.tax_pool_roc(p jsonb, p_roc numeric, p_acb numeric, pmu int, p_units numeric, p_accs uuid[]) returns jsonb
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case
    when p = '[]'::jsonb or p->0->>'status' in ('PARTIAL_SCOPE','UNITS_INCONSISTENT') then p
    when p_acb < 0 then jsonb_build_array(jsonb_build_object('taxpayer_party_id', p->0->'taxpayer_party_id', 'instrument_id', p->0->'instrument_id',
           'regime', 'taxable', 'status', 'ACB_NEGATIVE', 'warnings', '["ACB_NEGATIVE"]'::jsonb, 'units_held', trim_scale(p_units)::text,
           'account_currency_ids', to_jsonb(p_accs), 'return_of_capital', bnx.fin_money(p_roc, pmu)))
    when p_roc is distinct from 0 then jsonb_build_array(p->0 || jsonb_build_object('return_of_capital', bnx.fin_money(p_roc, pmu)))
    else p end
$$;

create or replace function bnx.q_tax_cost_pools(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; pc text; pmu int; rule text; who uuid; ins_f uuid; vis uuid[];
        r record; k_party uuid; k_ins uuid; first boolean := true; warn text[] := '{}';
        units numeric; acb numeric; cost_unknown boolean; fx_missing boolean; inconsistent boolean; hidden boolean; shown boolean;
        rz_c numeric; rz_e numeric; pr_c numeric; pr_e numeric; consumed numeric; income numeric; gain_unknown boolean;
        accs uuid[]; evs jsonb; rate numeric; cu numeric; amt numeric; cons numeric; g numeric; frac numeric;
        pools jsonb := '[]'; outside jsonb := '[]'; val record; px numeric; mv numeric; vstat text; st text; pw text[];
        roc numeric; pool jsonb;                                                                                        -- 9072
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin d := coalesce((q->>'as_of')::date, current_date); who := (q->>'taxpayer_party_id')::uuid; ins_f := (q->>'instrument_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of, taxpayer_party_id or instrument_id'); end;
  pc := coalesce(q->>'pool_currency', 'CAD'); rule := coalesce(q->>'rule', 'AVERAGE_COST');
  select minor_units into pmu from bnx.currency where code = pc;
  if pmu is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'pool_currency'); end if;
  if rule <> 'AVERAGE_COST' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'rule (built: AVERAGE_COST)'); end if;
  vis := array(select bnx.actor_visible_acs(a));

  -- outside the pools, visible account-currencies only
  with ev as (
    select l.account_currency_id acid, ac.account_id, l.instrument_id ins, l.acquired_on dt, l.units u, 1 sgn
      from bnx.investment_lot l join bnx.account_currency ac on ac.id = l.account_currency_id
     where l.recorded_version <= v and l.acquired_on <= d and (ins_f is null or l.instrument_id = ins_f)
    union all
    select l.account_currency_id, ac.account_id, l.instrument_id, x.disposed_on, x.units, -1
      from bnx.investment_lot l join bnx.account_currency ac on ac.id = l.account_currency_id
      cross join lateral bnx.lot_disposals_at(l.id, v) x
     where l.recorded_version <= v and x.disposed_on <= d and (ins_f is null or l.instrument_id = ins_f)),
  cl as (
    select ev.*, bnx.tax_regime_at(ev.account_id, ev.dt, v) regime,
           (select sum(o.share) from bnx.ownership_at(ev.account_id, ev.dt, v) o where o.kind = 'tax_allocation') alloc
      from ev where ev.acid = any(vis)),
  rs as (
    select acid, ins, 'TAX_ALLOCATION_UNKNOWN' reason, u * sgn uu from cl where alloc is null
    union all select acid, ins, 'UNALLOCATED_SHARE', u * sgn * (100 - alloc) / 100 from cl where alloc < 100
    union all select acid, ins, 'REGIME_UNKNOWN', u * sgn * coalesce(alloc, 100) / 100 from cl where regime is null and alloc is not null
    union all select acid, ins, 'NOT_TAXABLE_REGIME:' || regime, u * sgn * alloc / 100 from cl where regime <> 'taxable' and alloc is not null)
  select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', acid, 'instrument_id', ins, 'reason', reason,
                                               'units_held', trim_scale(s)::text) order by acid, ins, reason), '[]')
    into outside from (select acid, ins, reason, sum(uu) s from rs group by 1, 2, 3) z;
  if outside <> '[]' then warn := array_append(warn, 'HOLDINGS_OUTSIDE_POOLS'::text); end if;

  -- the pools: every in-scope event, in date order per (taxpayer, instrument); acquisitions before disposals on a date
  for r in
    with ev as (
      select 'acquisition' k, l.id lot_id, l.account_currency_id acid, ac.account_id, ac.currency, l.instrument_id ins, l.acquired_on dt,
             l.recorded_version rv, l.units u, l.cost amt, 0::numeric inc, null::text pq, null::uuid disp_id
        from bnx.investment_lot l join bnx.account_currency ac on ac.id = l.account_currency_id
       where l.recorded_version <= v and l.acquired_on <= d and (ins_f is null or l.instrument_id = ins_f)
      union all
      select 'disposal', l.id, l.account_currency_id, ac.account_id, ac.currency, l.instrument_id, x.disposed_on, x.recorded_version,
             x.units, x.proceeds, coalesce(x.income_component, 0), x.proceeds_quality, x.id
        from bnx.investment_lot l join bnx.account_currency ac on ac.id = l.account_currency_id
        cross join lateral bnx.lot_disposals_at(l.id, v) x
       where l.recorded_version <= v and x.disposed_on <= d and (ins_f is null or l.instrument_id = ins_f)
      union all                                                                                                         -- 9072
      select 'roc', null, x.account_currency_id, ac.account_id, ac.currency, x.instrument_id, x.paid_on, x.recorded_version, -- 9072
             0, x.amount, 0, null, x.id                                                                                 -- 9072
        from bnx.investment_distribution x join bnx.account_currency ac on ac.id = x.account_currency_id               -- 9072
       where x.kind = 'return_of_capital' and x.recorded_version <= v and x.paid_on <= d                                -- 9072
         and (ins_f is null or x.instrument_id = ins_f))                                                                -- 9072
    select ev.*, o.party_id, o.share
      from ev join bnx.ownership_at(ev.account_id, ev.dt, v) o on o.kind = 'tax_allocation'
     where bnx.tax_regime_at(ev.account_id, ev.dt, v) = 'taxable' and (who is null or o.party_id = who)
     order by o.party_id, ev.ins, ev.dt, case ev.k when 'acquisition' then 0 when 'roc' then 1 else 2 end, ev.rv, ev.lot_id, ev.disp_id -- 9072
  loop
    if first or r.party_id <> k_party or r.ins <> k_ins then
      if not first then
        pools := pools || bnx.tax_pool_roc(bnx.tax_pool_out(k_party, k_ins, pc, pmu, d, v, units, acb, cost_unknown, fx_missing,    -- 9072
                                           inconsistent, hidden, shown, gain_unknown, rz_c, rz_e, pr_c, pr_e, consumed, income, accs, evs),
                                           roc, acb, pmu, units, accs);                                                     -- 9072
      end if;
      first := false; k_party := r.party_id; k_ins := r.ins;
      units := 0; acb := 0; cost_unknown := false; fx_missing := false; inconsistent := false; hidden := false; shown := false;
      gain_unknown := false; rz_c := 0; rz_e := 0; pr_c := 0; pr_e := 0; consumed := 0; income := 0; accs := '{}'; evs := '[]';
      roc := 0;                                                                                                     -- 9072
    end if;
    if r.acid = any(vis) then shown := true; if not r.acid = any(accs) then accs := accs || r.acid; end if; else hidden := true; end if;
    frac := r.share / 100;
    rate := case when r.currency = pc then 1 else (bnx.fx_rate_at(r.currency, pc, r.dt, v)->>'rate')::numeric end;
    if rate is null then fx_missing := true; end if;
    cu := r.u * frac;
    if r.k = 'roc' then                                                                                                -- 9072
      -- a return of capital reduces the adjusted cost base; it is not income (BR-INV-2, AT-BR-S27)                       -- 9072
      amt := r.amt * frac * rate;                                                                                       -- 9072
      roc := roc + amt; acb := acb - amt;                                                                               -- 9072
      evs := evs || jsonb_build_array(jsonb_build_object('date', r.dt, 'kind', 'return_of_capital', 'account_currency_id', r.acid, -- 9072
                       'amount', bnx.fin_money(amt, pmu), 'distribution_id', r.disp_id));                              -- 9072
    elsif r.k = 'acquisition' then                                                                                      -- 9072
      if r.amt is null then cost_unknown := true; end if;
      amt := r.amt * frac * rate;
      units := units + cu; acb := acb + amt;
      evs := evs || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('date', r.dt, 'kind', r.k, 'account_currency_id', r.acid,
                       'units', trim_scale(cu)::text, 'cost', bnx.fin_money(amt, pmu))));
    else
      if cu > units then inconsistent := true; end if;
      amt := (r.amt - r.inc) * frac * rate;
      cons := case when units > 0 then bnx.r28_div(acb * cu, units) end;
      g := amt - cons;
      if g is null then gain_unknown := true; end if;
      consumed := consumed + cons; income := income + r.inc * frac * rate;
      if r.pq = 'CONFIRMED' then rz_c := rz_c + g; pr_c := pr_c + amt; else rz_e := rz_e + g; pr_e := pr_e + amt; end if;
      units := units - cu; acb := acb - cons;
      evs := evs || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('date', r.dt, 'kind', r.k, 'account_currency_id', r.acid,
                       'units', trim_scale(cu)::text, 'proceeds', bnx.fin_money(amt, pmu), 'income_component', bnx.fin_money(r.inc * frac * rate, pmu),
                       'proceeds_quality', r.pq, 'cost_consumed', bnx.fin_money(cons, pmu), 'gain', bnx.fin_money(g, pmu))));
    end if;
  end loop;
  if not first then
    pools := pools || bnx.tax_pool_roc(bnx.tax_pool_out(k_party, k_ins, pc, pmu, d, v, units, acb, cost_unknown, fx_missing,        -- 9072
                                       inconsistent, hidden, shown, gain_unknown, rz_c, rz_e, pr_c, pr_e, consumed, income, accs, evs),
                                       roc, acb, pmu, units, accs);                                                         -- 9072
  end if;
  select coalesce(array_agg(distinct w), '{}') into pw from jsonb_array_elements(pools) p, jsonb_array_elements_text(p->'warnings') w;
  return bnx.rpt_envelope(a, v, d, pc, warn || pw)
         || jsonb_build_object('rule', rule, 'pool_currency', pc, 'regime_pooled', 'taxable', 'pools', pools, 'outside_pools', outside,
                               'evidence_refs', '[]'::jsonb);
end $$;

-- ---------- NEW tax slips as issued (BR-TAX-1, BR-TAX-3) ----------
-- A slip is evidence that is reconciled to ledger income; it never creates income. Amounts by tax character as printed.
-- No government identifier is stored: the slip's original stays in the document pipeline of 9011 (discovery_id), whose
-- SIN-bearing classes need a declaration; nothing of it is copied into a column.
create table bnx.tax_slip(
  id uuid primary key, taxpayer_party_id uuid not null references bnx.party, tax_year int not null check (tax_year between 1990 and 2100),
  jurisdiction text not null check (jurisdiction ~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$'),
  slip_type text not null check (slip_type ~ '^[A-Z0-9_]{1,40}$'),              -- the document class of 9011 (T5, T3, T5008...)
  account_id uuid not null references bnx.account, currency char(3) not null references bnx.currency,
  amounts jsonb not null check (jsonb_typeof(amounts) = 'object'),
  explained jsonb check (explained is null or jsonb_typeof(explained) = 'object'),
  supersedes_slip_id uuid references bnx.tax_slip, discovery_id uuid references bnx_doc.document_discovery,
  evidence_ref jsonb check (evidence_ref is null or jsonb_typeof(evidence_ref) = 'object'),
  recorded_by uuid not null references bnx.member, recorded_version bigint not null, recorded_at timestamptz not null default now());
create index tax_slip_year on bnx.tax_slip(tax_year, taxpayer_party_id, account_id);
create trigger t_append_only before update or delete on bnx.tax_slip for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('tax_slip','E');
insert into bnx.flag_enforcement_point values ('tax_slip','account_id','INSERT','9072','bnx');
create trigger t_scope_flag_tax_slip before insert on bnx.tax_slip for each row execute function bnx.trg_scope_flag('account_id');

create function bnx.cmd_record_tax_slip(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _p uuid; _y int; _acc uuid; _cur char(3); _mu int; _sup bnx.tax_slip;
        _disc uuid; _k text; _x text; v bigint; nid uuid := gen_random_uuid(); _amts jsonb := '{}';
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'record_tax_slip', cmd); if rc is not null then return rc; end if;
  begin _p := (cmd->>'taxpayer_party_id')::uuid; _y := (cmd->>'tax_year')::int; _acc := (cmd->>'account_id')::uuid;
        _disc := (cmd->>'discovery_id')::uuid; select * into _sup from bnx.tax_slip where id = (cmd->>'supersedes_slip_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id, tax_year, account_id, discovery_id or supersedes_slip_id'); end;
  if not exists (select 1 from bnx.account x where x.id = _acc) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  _cur := cmd->>'currency';
  select minor_units into _mu from bnx.currency where code = _cur;
  if _p is null or not exists (select 1 from bnx.party where id = _p) or _y is null or _y < 1990 or _y > 2100 or _mu is null
     or coalesce(cmd->>'jurisdiction', 'CA') !~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$' or coalesce(cmd->>'slip_type', '') !~ '^[A-Z0-9_]{1,40}$'
     or jsonb_typeof(cmd->'amounts') is distinct from 'object' or cmd->'amounts' = '{}'::jsonb
     or (cmd ? 'explained' and jsonb_typeof(cmd->'explained') <> 'object')
     or (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object')
     or (_disc is not null and not exists (select 1 from bnx_doc.document_discovery where id = _disc))
     or (cmd ? 'supersedes_slip_id' and (_sup.id is null or _sup.taxpayer_party_id <> _p or _sup.tax_year <> _y or _sup.account_id <> _acc
                                         or _sup.slip_type <> cmd->>'slip_type')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer, tax_year, currency, jurisdiction, slip_type, amounts, explained, evidence or supersedes');
  end if;
  for _k, _x in select key, value from jsonb_each_text(cmd->'amounts') loop
    if _k not in ('interest','eligible_dividend','other_dividend','foreign_income','capital_gain_distribution','other_income',
                  'return_of_capital','withholding') or bnx.fin_dec(_x, _mu, 16) is null then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'amounts: tax character and amount'); end if;
    _amts := _amts || jsonb_build_object(_k, bnx.fin_dec(_x, _mu, 16)::text);
  end loop;
  for _k, _x in select key, value from jsonb_each_text(coalesce(cmd->'explained', '{}')) loop
    if not _amts ? _k or _x not in ('issuer_timing','issuer_reclassification','ledger_correction_pending','other_documented') then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'explained: a slip character and a reason code'); end if;
  end loop;
  v := bnx.next_version();
  insert into bnx.tax_slip(id, taxpayer_party_id, tax_year, jurisdiction, slip_type, account_id, currency, amounts, explained,
                           supersedes_slip_id, discovery_id, evidence_ref, recorded_by, recorded_version)
  values (nid, _p, _y, coalesce(cmd->>'jurisdiction', 'CA'), cmd->>'slip_type', _acc, _cur, _amts, cmd->'explained', _sup.id, _disc,
          cmd->'evidence_ref', a.member_id, v);
  perform bnx.audit(a, 'record_tax_slip', jsonb_build_object('slip_id', nid, 'tax_year', _y, 'slip_type', cmd->>'slip_type'), cmd, v);
  return bnx.idem_end(a, 'record_tax_slip', cmd, jsonb_build_object('slip_id', nid, 'ledger_version', v));
end $$;

-- ---------- NEW RP-16 annual banking and investment income for tax (BR-TAX-1, BR-TAX-3) ----------
-- Items of the calendar tax year from visible journals (every account line visible): a recorded distribution (its
-- character), the interest in a disposal's proceeds, else interest by economic type (interest_income; the interest of
-- a loan collected or repaid, on its receivable) and an unrecorded investment_income as character unknown. Each item
-- is classified by the account's tax regime and the tax allocation on its date; a share is never assumed.
create function bnx.q_rp16_tax_income(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; _y int; _d0 date; _d1 date; _rc text; _rmu int; _who uuid; vis uuid[];
        warn text[] := '{}'; _items jsonb; _slips jsonb := '[]'; s record; _chars text[]; _c text; _l numeric; _sl numeric;
        _diff jsonb; _unexpl boolean; _st text; _regime text; _out jsonb;
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin _y := (q->>'tax_year')::int; _who := (q->>'taxpayer_party_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year or taxpayer_party_id'); end;
  if _y is null or _y < 1990 or _y > 2100 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year'); end if;
  _rc := coalesce(q->>'reporting_currency', 'CAD');
  select minor_units into _rmu from bnx.currency where code = _rc;
  if _rmu is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  _d0 := make_date(_y, 1, 1); _d1 := make_date(_y, 12, 31);
  vis := array(select bnx.actor_visible_acs(a));
  if exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
              where acc.state = 'active' and not ac.id = any(vis)) then warn := array_append(warn, 'PARTIAL_SCOPE'::text); end if;

  with j as (select x.journal_id jid, bnx.effective_economic_type(x.journal_id) et, bnx.effective_posting_date(x.journal_id, v) dt
               from bnx.visible_at(v) x
              where bnx.effective_posting_date(x.journal_id, v) between _d0 and _d1 and bnx.rpt_journal_visible(a, x.journal_id)),
       acl as (select j.jid, ac.id acid, acc.kind akind from j join bnx.journal_line jl on jl.journal_id = j.jid
                 join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id join bnx.account acc on acc.id = ac.account_id
                group by 1, 2, 3),
       dd as (select x.* from bnx.investment_distribution x where x.recorded_version <= v and x.journal_id in (select jid from j)),
       dp as (select x.id, x.journal_id, l.account_currency_id acid, x.income_component
                from bnx.investment_lot_disposal x0 join bnx.investment_lot l on l.id = x0.lot_id
                cross join lateral bnx.lot_disposals_at(l.id, v) x
               where x.id = x0.id and x0.journal_id in (select jid from j) and coalesce(x.income_component, 0) > 0),
       it as (
         select j.jid, j.dt, dd.account_currency_id acid, dd.tax_character ch, dd.amount amt, dd.withholding wh, 'distribution' src, dd.id src_id
           from j join dd on dd.journal_id = j.jid
         union all
         select j.jid, j.dt, dp.acid, 'interest', dp.income_component, 0::numeric, 'disposal', dp.id from j join dp on dp.journal_id = j.jid
         union all
         select j.jid, j.dt,
                case when j.et in ('loan_principal_collected','intra_household_loan_repayment')
                     then (select (array_agg(acl.acid))[1] from acl where acl.jid = j.jid and acl.akind = 'loan_receivable' having count(*) = 1)
                     else (select (array_agg(acl.acid))[1] from acl where acl.jid = j.jid having count(*) = 1) end,
                case when j.et = 'investment_income' then 'unknown' else 'interest' end, null::numeric, 0::numeric, 'journal', j.jid
           from j where j.et in ('interest_income','investment_income','loan_principal_collected','intra_household_loan_repayment')
            and not exists (select 1 from dd where dd.journal_id = j.jid) and not exists (select 1 from dp where dp.journal_id = j.jid)),
       it2 as (select it.*, ac.account_id,
                      coalesce(ac.currency, (select min(jl.currency) from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
                                               where jl.journal_id = it.jid and la.kind = 'income')) cur
                 from it left join bnx.account_currency ac on ac.id = it.acid),
       it3 as (select it2.jid, it2.dt, it2.acid, it2.account_id, it2.ch, it2.cur, coalesce(it2.amt, bnx.journal_income_credit(it2.jid, it2.cur)) amt,
                      it2.wh, it2.src, it2.src_id, bnx.tax_regime_at(it2.account_id, it2.dt, v) regime,
                      (select sum(ow.share) from bnx.ownership_at(it2.account_id, it2.dt, v) ow where ow.kind = 'tax_allocation') alloc
                 from it2),
       cls as (select it3.*, case when it3.acid is null then 'review:INCOME_ACCOUNT_AMBIGUOUS'
                                  when it3.ch = 'unknown' then 'review:TAX_CHARACTER_UNKNOWN'
                                  when it3.regime is null then 'review:REGIME_UNKNOWN'
                                  when it3.regime <> 'taxable' then 'outside:NOT_TAXABLE_REGIME:' || it3.regime
                                  when it3.ch = 'return_of_capital' then 'roc'
                                  else 'taxable' end bucket
                 from it3 where it3.amt > 0),
       r as (select cls.bucket, cls.jid, cls.dt, cls.acid, cls.account_id, cls.ch, cls.cur, o.party_id, cls.amt * o.share / 100 amt,
                    cls.wh * o.share / 100 wh, cls.src, cls.src_id
               from cls join lateral (select ow.party_id, ow.share from bnx.ownership_at(cls.account_id, cls.dt, v) ow
                                       where ow.kind = 'tax_allocation') o on true
              where cls.bucket in ('taxable','roc')
             union all
             select case when cls.alloc is null then 'unresolved:TAX_ALLOCATION_UNKNOWN' else 'unresolved:UNALLOCATED_SHARE' end, cls.jid, cls.dt,
                    cls.acid, cls.account_id, cls.ch, cls.cur, null, cls.amt * (100 - coalesce(cls.alloc, 0)) / 100,
                    cls.wh * (100 - coalesce(cls.alloc, 0)) / 100, cls.src, cls.src_id
               from cls where cls.bucket in ('taxable','roc') and coalesce(cls.alloc, 0) < 100
             union all
             select cls.bucket, cls.jid, cls.dt, cls.acid, cls.account_id, cls.ch, cls.cur, null, cls.amt, cls.wh, cls.src, cls.src_id
               from cls where cls.bucket not in ('taxable','roc'))
  select coalesce(jsonb_agg(jsonb_build_object('bucket', r.bucket, 'jid', r.jid, 'dt', r.dt, 'acid', r.acid, 'account_id', r.account_id,
                  'ch', r.ch, 'cur', r.cur, 'party_id', r.party_id, 'amt', r.amt, 'wh', r.wh, 'src', r.src, 'src_id', r.src_id,
                  'rate', f.x->>'rate', 'rq', f.x->>'quality',
                  'conv', bnx.fx_convert(r.amt, (f.x->>'rate')::numeric, _rc), 'conv_wh', bnx.fx_convert(r.wh, (f.x->>'rate')::numeric, _rc))), '[]')
    into _items
    from r cross join lateral (select bnx.fx_basis_at(r.cur, _rc, r.dt, v, 'tax') x) f
   where _who is null or r.party_id = _who
      or (r.party_id is null and (r.account_id is null
          or exists (select 1 from bnx.ownership_at(r.account_id, r.dt, v) ow where ow.kind = 'tax_allocation' and ow.party_id = _who)
          or not exists (select 1 from bnx.ownership_at(r.account_id, r.dt, v) ow where ow.kind = 'tax_allocation')));

  if exists (select 1 from jsonb_array_elements(_items) e where e->>'rate' is null and e->>'bucket' = 'taxable') then
    warn := array_append(warn, 'FX_MISSING'::text); end if;
  if exists (select 1 from jsonb_array_elements(_items) e where e->>'bucket' like 'review:%') then warn := array_append(warn, 'REVIEW_REQUIRED'::text); end if;
  if exists (select 1 from jsonb_array_elements(_items) e where e->>'bucket' like 'unresolved:%') then warn := array_append(warn, 'ATTRIBUTION_UNRESOLVED'::text); end if;

  -- slips of the year on fully visible accounts: the first slip of a taxpayer, account and type is reconciled, a later
  -- one that does not supersede it is a DUPLICATE; amended slips replace the slip they supersede
  for s in
    with sl as (select x.* from bnx.tax_slip x where x.tax_year = _y and x.recorded_version <= v
                  and not exists (select 1 from bnx.tax_slip y where y.supersedes_slip_id = x.id and y.recorded_version <= v)
                  and not exists (select 1 from bnx.account_currency ac where ac.account_id = x.account_id and not ac.id = any(vis))
                  and (_who is null or x.taxpayer_party_id = _who))
    select sl.*, row_number() over w rn, first_value(sl.id) over w first_id from sl
    window w as (partition by sl.taxpayer_party_id, sl.account_id, sl.slip_type order by sl.recorded_version, sl.id)
    order by sl.taxpayer_party_id, sl.account_id, sl.slip_type, sl.recorded_version, sl.id
  loop
    if s.rn > 1 then
      _slips := _slips || jsonb_build_array(jsonb_build_object('slip_id', s.id, 'taxpayer_party_id', s.taxpayer_party_id, 'account_id', s.account_id,
                  'slip_type', s.slip_type, 'currency', s.currency, 'status', 'DUPLICATE', 'duplicate_of', s.first_id, 'differences', '[]'::jsonb));
      continue;
    end if;
    _regime := bnx.tax_regime_at(s.account_id, _d1, v);
    -- a journal of the year on this account that the actor cannot see whole: no comparison on a partial ledger
    if exists (select 1 from bnx.visible_at(v) x where bnx.effective_posting_date(x.journal_id, v) between _d0 and _d1
                  and exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                               where jl.journal_id = x.journal_id and ac.account_id = s.account_id)
                  and not bnx.rpt_journal_visible(a, x.journal_id)) then
      _slips := _slips || jsonb_build_array(jsonb_build_object('slip_id', s.id, 'taxpayer_party_id', s.taxpayer_party_id, 'account_id', s.account_id,
                  'slip_type', s.slip_type, 'currency', s.currency, 'status', 'PARTIAL_SCOPE', 'differences', '[]'::jsonb));
      continue;
    end if;
    _chars := array(select distinct k from (select jsonb_object_keys(s.amounts) k
                                             union select case when e->>'bucket' = 'roc' then 'return_of_capital' else e->>'ch' end
                                               from jsonb_array_elements(_items) e
                                              where e->>'bucket' in ('taxable','roc') and (e->>'party_id')::uuid = s.taxpayer_party_id
                                                and (e->>'account_id')::uuid = s.account_id and e->>'cur' = s.currency
                                             union select 'withholding' from jsonb_array_elements(_items) e
                                              where e->>'bucket' = 'taxable' and (e->>'party_id')::uuid = s.taxpayer_party_id
                                                and (e->>'account_id')::uuid = s.account_id and e->>'cur' = s.currency
                                                and (e->>'wh')::numeric > 0) z order by 1);
    _diff := '[]'; _unexpl := false;
    foreach _c in array _chars loop
      select coalesce(sum(case when _c = 'withholding' then (e->>'wh')::numeric else (e->>'amt')::numeric end), 0) into _l
        from jsonb_array_elements(_items) e
       where (e->>'party_id')::uuid = s.taxpayer_party_id and (e->>'account_id')::uuid = s.account_id and e->>'cur' = s.currency
         and ((_c = 'withholding' and e->>'bucket' = 'taxable') or (_c = 'return_of_capital' and e->>'bucket' = 'roc')
              or (_c not in ('withholding','return_of_capital') and e->>'bucket' = 'taxable' and e->>'ch' = _c));
      _sl := coalesce((s.amounts->>_c)::numeric, 0);
      if bnx.r28_round(_l, 4, 'HALF_EVEN') <> _sl then
        _diff := _diff || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('tax_character', _c, 'ledger', bnx.fin_money(_l, 4),
                   'slip', bnx.fin_money(_sl, 4), 'explained', s.explained->>_c)));
        if not coalesce(s.explained ? _c, false) then _unexpl := true; end if;
      end if;
    end loop;
    _st := case when _regime is not null and _regime <> 'taxable' then 'NOT_APPLICABLE'
                when s.discovery_id is null and s.evidence_ref is null then 'UNVERIFIED'
                when _diff = '[]'::jsonb then 'MATCHED' when not _unexpl then 'EXPLAINED_DIFFERENCE' else 'MISMATCH' end;
    _slips := _slips || jsonb_build_array(jsonb_build_object('slip_id', s.id, 'taxpayer_party_id', s.taxpayer_party_id, 'account_id', s.account_id,
                'slip_type', s.slip_type, 'currency', s.currency, 'status', _st, 'differences', _diff, 'supersedes_slip_id', s.supersedes_slip_id));
  end loop;
  -- expected but missing: taxable income of a taxpayer on an account with no slip of the year (no threshold assumed)
  select _slips || coalesce(jsonb_agg(jsonb_build_object('taxpayer_party_id', m.party_id, 'account_id', m.account_id, 'currency', m.cur,
                  'status', 'MISSING_EVIDENCE', 'ledger_income', bnx.fin_money(m.amt, 4), 'differences', '[]'::jsonb)
                  order by m.party_id, m.account_id, m.cur), '[]')
    into _slips
    from (select (e->>'party_id')::uuid party_id, (e->>'account_id')::uuid account_id, e->>'cur' cur, sum((e->>'amt')::numeric) amt
            from jsonb_array_elements(_items) e where e->>'bucket' = 'taxable' group by 1, 2, 3) m
   where not exists (select 1 from bnx.tax_slip x where x.tax_year = _y and x.recorded_version <= v and x.taxpayer_party_id = m.party_id
                        and x.account_id = m.account_id);
  if exists (select 1 from jsonb_array_elements(_slips) e where e->>'status' in ('MISSING_EVIDENCE','MISMATCH','DUPLICATE','UNVERIFIED')) then
    warn := array_append(warn, 'SLIP_RECONCILIATION_OPEN'::text); end if;

  with it as (select * from jsonb_to_recordset(_items) as x(bucket text, jid uuid, dt date, acid uuid, account_id uuid, ch text, cur text,
                                                             party_id uuid, amt numeric, wh numeric, src text, src_id uuid, rate text, rq text,
                                                             conv numeric, conv_wh numeric))
  select jsonb_build_object(
    'taxable', (select coalesce(jsonb_agg(jsonb_build_object('taxpayer_party_id', t.party_id, 'account_currency_id', t.acid, 'currency', t.cur,
                     'tax_character', t.ch, 'amount', bnx.fin_money(t.amt, 4), 'withholding', bnx.fin_money(t.wh, 4),
                     'amount_reporting', bnx.fin_money(t.conv, _rmu), 'withholding_reporting', bnx.fin_money(t.conv_wh, _rmu),
                     'fx_basis', 'tax', 'fx_quality', t.rq, 'journal_ids', t.jids) order by t.party_id, t.acid, t.ch), '[]')
                  from (select party_id, acid, cur, ch, sum(amt) amt, sum(wh) wh,
                               case when bool_and(conv is not null) then sum(conv) end conv, case when bool_and(conv is not null) then sum(conv_wh) end conv_wh,
                               case when bool_or(rate is null) then 'MISSING' else min(rq) end rq, jsonb_agg(distinct jid) jids
                          from it where bucket = 'taxable' group by 1, 2, 3, 4) t),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('taxpayer_party_id', t.party_id, 'tax_character', t.ch,
                     'amount_reporting', bnx.fin_money(t.conv, _rmu), 'withholding_reporting', bnx.fin_money(t.conv_wh, _rmu)) order by t.party_id, t.ch), '[]')
                 from (select party_id, ch, case when bool_and(conv is not null) then sum(conv) end conv,
                              case when bool_and(conv is not null) then sum(conv_wh) end conv_wh
                         from it where bucket = 'taxable' group by 1, 2) t),
    'return_of_capital', (select coalesce(jsonb_agg(jsonb_build_object('taxpayer_party_id', t.party_id, 'account_currency_id', t.acid,
                     'currency', t.cur, 'amount', bnx.fin_money(t.amt, 4), 'distribution_ids', t.ids) order by t.party_id, t.acid), '[]')
                 from (select party_id, acid, cur, sum(amt) amt, jsonb_agg(src_id order by dt, src_id) ids from it where bucket = 'roc' group by 1, 2, 3) t),
    'outside', (select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', t.acid, 'currency', t.cur, 'reason', t.reason,
                     'tax_character', t.ch, 'amount', bnx.fin_money(t.amt, 4)) order by t.acid, t.ch), '[]')
                 from (select acid, cur, substr(bucket, 9) reason, ch, sum(amt) amt from it where bucket like 'outside:%' group by 1, 2, 3, 4) t),
    'review', (select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', t.acid, 'currency', t.cur, 'reason', substr(t.bucket, 8),
                     'tax_character', t.ch, 'amount', bnx.fin_money(t.amt, 4), 'journal_id', t.jid, 'source', t.src)
                     order by t.dt, t.jid, t.ch), '[]')
                 from it t where t.bucket like 'review:%'),
    'unresolved', (select coalesce(jsonb_agg(jsonb_build_object('account_currency_id', t.acid, 'currency', t.cur, 'reason', t.reason,
                     'tax_character', t.ch, 'amount', bnx.fin_money(t.amt, 4)) order by t.acid, t.reason, t.ch), '[]')
                 from (select acid, cur, substr(bucket, 12) reason, ch, sum(amt) amt from it where bucket like 'unresolved:%' group by 1, 2, 3, 4) t),
    'evidence_refs', (select coalesce(jsonb_agg(distinct jsonb_build_object('journal_id', jid)), '[]') from it))
    into _out;
  return bnx.rpt_envelope(a, v, _d1, _rc, warn) || jsonb_build_object('report', 'RP-16', 'tax_year', _y, 'period',
           jsonb_build_object('date_from', _d0, 'date_to', _d1), 'taxpayer_party_id', _who, 'jurisdiction_basis', 'calendar tax year',
           'basis', 'ledger income by tax allocation and regime; slips reconciled, never added', 'slips', _slips) || _out;
end $$;

insert into bnx.function_scope values
 ('cmd_record_distribution', null, false, false, false, 'app only (tier 2)'),
 ('cmd_record_tax_slip', null, false, false, false, 'app only (tier 3)'),
 ('q_rp16_tax_income', 'finance.read', false, false, true, 'fin.reports.tax_income');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_record_distribution(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_distribution","description":"command record_distribution","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"amount":{},"evidence_ref":{},"instrument_id":{"format":"uuid","type":"string"},"journal_id":{"format":"uuid","type":"string"},"kind":{},"paid_on":{"format":"date","type":"string"},"tax_character":{},"units":{},"withholding":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_distribution","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_distribution","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_tax_slip(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_tax_slip","description":"command record_tax_slip","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"amounts":{},"currency":{},"discovery_id":{"format":"uuid","type":"string"},"evidence_ref":{},"explained":{},"jurisdiction":{},"slip_type":{},"supersedes_slip_id":{"format":"uuid","type":"string"},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_tax_slip","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_tax_slip","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_rp16_tax_income(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_rp16_tax_income","description":"query rp16_tax_income","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"reporting_currency":{},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.tax_income","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/rp16_tax_income","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
