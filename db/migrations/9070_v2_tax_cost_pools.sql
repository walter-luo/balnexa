-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9070_v2_tax_cost_pools.sql -- BR V2.1 WP7: BR-INV-1, BR-INV-2, BR-ACC-10; AT-BR-S11. docs/v2/WP7_WP8_Company_Loans_FX.md.
-- Tax cost of identical property is kept apart from economic performance (q_investment_position stays per account).
--   ALTER  bnx.account_ownership_event.kind: also 'tax_allocation' (who is taxed on the account, with shares; recorded
--          with cmd_record_ownership like the other kinds; never assumed from the holders).
--   NEW    bnx.account_tax_regime_event (append-only, effective-dated): taxable or a registered plan per account;
--          bnx.tax_regime_at; cmd_record_tax_regime (tier 3, app only). No regime recorded = unknown, never taxable.
--   ALTER  bnx.investment_lot.cost nullable: a cost that is not known is declared (cost_unknown) and stays unknown.
--   ALTER  bnx.investment_lot_disposal.income_component: the interest included in proceeds (a maturity), evidenced by
--          the income lines of the CONFIRMED journal (INCOME_NOT_EVIDENCED otherwise).
--   MODIFY cmd_record_investment_lot, cmd_record_lot_disposal (9012) for the two columns ("-- 9070");
--          q_investment_position (9012): warning COST_UNKNOWN; cost_remaining and realized gains null, not absent, when a
--          lot's cost is unknown (curated output schemas of q_investment_position and q_f4_investments allow null).
--   NEW    q_tax_cost_pools (finance.read): AVERAGE_COST pools per taxpayer, instrument and the taxable regime in one
--          pool currency; outside-pool holdings with their reason; PARTIAL_SCOPE without figures.
--   NEW    q_investment_maturities (finance.read): expected versus actual proceeds, interest evidenced, unexplained.
-- Owner decisions applied (standing rule 2026-12-16, recorded in the WP7 doc): rule AVERAGE_COST only; tax allocation
-- required (no fallback to the beneficial owner); pools only for the taxable regime; proceeds net of income_component.
set role bnx_definer;

-- ---------- tax allocation: a third kind of ownership fact (BR-ACC-10) ----------
do $$
declare old text;
begin
  old := bnx.check_constraint_of('bnx.account_ownership_event'::regclass, 'kind');
  if old is null then raise exception 'CONSTRAINT_REPLACEMENT: no CHECK on account_ownership_event.kind'; end if;
  alter table bnx.account_ownership_event add constraint account_ownership_event_kind_v2
    check (kind in ('legal_owner','beneficial_owner','tax_allocation')) not valid;
  alter table bnx.account_ownership_event validate constraint account_ownership_event_kind_v2;
  execute format('alter table bnx.account_ownership_event drop constraint %I', old);
end $$;

-- ---------- NEW the tax regime of an account (taxable or a registered plan), effective-dated, append-only ----------
create table bnx.account_tax_regime_event(
  id uuid primary key, account_id uuid not null references bnx.account,
  regime text not null check (regime in ('taxable','tfsa','rrsp','rrif','resp','fhsa','lira','other_registered')),
  effective_from date not null,
  evidence_kind text not null check (evidence_kind in ('statement_header','member_declared','owner_confirmed','document')),
  evidence_ref jsonb check (evidence_ref is null or jsonb_typeof(evidence_ref) = 'object'),
  recorded_version bigint not null, actor uuid not null, recorded_at timestamptz not null default now());
create index atre_lookup on bnx.account_tax_regime_event(account_id, recorded_version, effective_from);
create trigger t_append_only before update or delete on bnx.account_tax_regime_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('account_tax_regime_event','F');
insert into bnx.flag_enforcement_point values ('account_tax_regime_event','account_id','INSERT','9070','bnx');
create trigger t_scope_flag_account_tax_regime_event before insert on bnx.account_tax_regime_event
  for each row execute function bnx.trg_scope_flag('account_id');

-- the regime in force on business date D as recorded at version V; null when none is recorded (never assumed taxable)
create function bnx.tax_regime_at(p_account uuid, p_date date, p_v bigint) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select e.regime from bnx.account_tax_regime_event e
   where e.account_id = p_account and e.recorded_version <= p_v and e.effective_from <= p_date
   order by e.effective_from desc, e.recorded_version desc, e.id desc limit 1
$$;

create function bnx.cmd_record_tax_regime(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; acc uuid; d date; v bigint; nid uuid := gen_random_uuid();
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'record_tax_regime', cmd); if rc is not null then return rc; end if;
  begin acc := (cmd->>'account_id')::uuid; d := (cmd->>'effective_from')::date;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_id or effective_from'); end;
  if not exists (select 1 from bnx.account x where x.id = acc and x.kind = 'investment') then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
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

-- ---------- lots with an unknown cost; income included in disposal proceeds ----------
alter table bnx.investment_lot alter column cost drop not null;
comment on column bnx.investment_lot.cost is 'null = cost unknown (declared with cost_unknown, 9070); never filled';
alter table bnx.investment_lot_disposal add column income_component numeric(20,4)
  check (income_component is null or (income_component >= 0 and income_component <= proceeds));
comment on column bnx.investment_lot_disposal.income_component is
  'part of the proceeds that is income (interest at maturity), not capital; for CONFIRMED proceeds evidenced by the journal''s income lines (9070)';

-- income credited by a journal in one currency (income lines carry negative amounts in ledger sign)
create function bnx.journal_income_credit(p_journal uuid, p_currency char(3)) returns numeric
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select -coalesce(sum(jl.amount), 0) from bnx.journal_line jl join bnx.ledger_account la on la.id = jl.ledger_account_id
   where jl.journal_id = p_journal and la.kind = 'income' and jl.currency = p_currency
$$;

-- ---------- MODIFY bnx.cmd_record_investment_lot (9012) ----------
create or replace function bnx.cmd_record_investment_lot(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; acid uuid; ins uuid; d date; j uuid; u numeric; c numeric; mu int; k text;
        cu boolean;                                                                                                     -- 9070
        v bigint; nid uuid := gen_random_uuid();
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'record_investment_lot', cmd); if rc is not null then return rc; end if;
  begin acid := (cmd->>'account_currency_id')::uuid; ins := (cmd->>'instrument_id')::uuid; d := (cmd->>'acquired_on')::date;
        j := (cmd->>'source_journal_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id, instrument_id, acquired_on or source_journal_id'); end;
  select acc.kind, cu.minor_units into k, mu from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
    join bnx.currency cu on cu.code = ac.currency where ac.id = acid;
  if k is null then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if not bnx.actor_can_post(a, acid) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  u := bnx.fin_dec(cmd->>'units', 8, 20); c := bnx.fin_dec(cmd->>'cost', mu, 16);
  -- 9070 (BR-INV-2): a cost that is not known is declared unknown (cost_unknown true, no cost); it is never filled
  begin cu := coalesce((cmd->>'cost_unknown')::boolean, false);                                                       -- 9070
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'cost_unknown'); end;                    -- 9070
  if cu and cmd ? 'cost' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'cost and cost_unknown'); end if;      -- 9070
  if k <> 'investment' or ins is null or d is null or u is null or u <= 0 or (c is null and not cu)                  -- 9070
     or (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'investment account, instrument_id, units, cost, acquired_on or evidence_ref'); end if;
  if j is not null and (not bnx.journal_counts_at(j, 9223372036854775807) or bnx.journal_movement(j, acid) is null) then
    perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  v := bnx.next_version();
  insert into bnx.investment_lot(id, account_currency_id, instrument_id, units, cost, acquired_on, source_journal_id, evidence_ref,
                                 recorded_by, recorded_version)
  values (nid, acid, ins, u, c, d, j, cmd->'evidence_ref', a.member_id, v);
  perform bnx.audit(a, 'record_investment_lot', jsonb_build_object('lot_id', nid), cmd, v);
  return bnx.idem_end(a, 'record_investment_lot', cmd, jsonb_build_object('lot_id', nid, 'ledger_version', v));
end $$;


-- ---------- MODIFY bnx.cmd_record_lot_disposal (9012) ----------
create or replace function bnx.cmd_record_lot_disposal(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; l bnx.investment_lot; sup bnx.investment_lot_disposal; d date; j uuid;
        u numeric; p numeric; mu int; pq text := cmd->>'proceeds_quality'; held numeric; v bigint; nid uuid := gen_random_uuid();
        inc numeric; cur char(3);                                                                                       -- 9070
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'record_lot_disposal', cmd); if rc is not null then return rc; end if;
  begin select * into l from bnx.investment_lot where id = (cmd->>'lot_id')::uuid; d := (cmd->>'disposed_on')::date;
        j := (cmd->>'journal_id')::uuid; select * into sup from bnx.investment_lot_disposal where id = (cmd->>'supersedes_disposal_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'lot_id, disposed_on, journal_id or supersedes_disposal_id'); end;
  if l.id is null then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if not bnx.actor_can_post(a, l.account_currency_id) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  perform 1 from bnx.investment_lot where id = l.id for update;              -- serialises disposals of one lot
  select cu.minor_units, ac.currency into mu, cur from bnx.account_currency ac join bnx.currency cu on cu.code = ac.currency  -- 9070
   where ac.id = l.account_currency_id;
  u := bnx.fin_dec(cmd->>'units', 8, 20); p := bnx.fin_dec(cmd->>'proceeds', mu, 16);
  if d is null or d < l.acquired_on or u is null or u <= 0 or p is null or coalesce(pq, '') not in ('ESTIMATED','CONFIRMED')
     or (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'units, proceeds, proceeds_quality, disposed_on or evidence_ref'); end if;
  -- 9070: income_component, the part of the proceeds that is income (interest paid at maturity), not capital
  if cmd ? 'income_component' then                                                                                     -- 9070
    inc := bnx.fin_dec(cmd->>'income_component', mu, 16);                                                             -- 9070
    if inc is null or inc < 0 or inc > p then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'income_component'); end if; -- 9070
  end if;                                                                                                              -- 9070
  if pq = 'CONFIRMED' and j is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'CONFIRMED proceeds need the posted journal'); end if;
  if j is not null and (not bnx.journal_counts_at(j, 9223372036854775807) or bnx.journal_movement(j, l.account_currency_id) is null) then
    perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if inc > 0 and j is not null and bnx.journal_income_credit(j, cur) < inc then                                         -- 9070
    perform bnx.fail('INCOME_NOT_EVIDENCED', 'P0422', 'income_component exceeds the income lines of the journal'); end if; -- 9070
  if cmd ? 'supersedes_disposal_id' then
    if sup.id is null or sup.lot_id <> l.id or sup.proceeds_quality <> 'ESTIMATED'
       or exists (select 1 from bnx.investment_lot_disposal s where s.supersedes_disposal_id = sup.id) then
      perform bnx.fail('SUPERSEDE_STATE', 'P0409'); end if;
  end if;
  select coalesce(sum(x.units), 0) into held from bnx.lot_disposals_at(l.id, 9223372036854775807) x where x.id is distinct from sup.id;
  if held + u > l.units then perform bnx.fail('UNITS_EXCEEDED', 'P0422'); end if;
  v := bnx.next_version();
  insert into bnx.investment_lot_disposal(id, lot_id, units, proceeds, disposed_on, proceeds_quality, journal_id, supersedes_disposal_id,
                                          evidence_ref, recorded_by, recorded_version, income_component)                -- 9070
  values (nid, l.id, u, p, d, pq, j, sup.id, cmd->'evidence_ref', a.member_id, v, inc);                                 -- 9070
  perform bnx.audit(a, 'record_lot_disposal', jsonb_build_object('disposal_id', nid, 'lot_id', l.id), cmd, v);
  return bnx.idem_end(a, 'record_lot_disposal', cmd, jsonb_build_object('disposal_id', nid, 'ledger_version', v));
end $$;


-- ---------- MODIFY bnx.q_investment_position (9012) ----------
create or replace function bnx.q_investment_position(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); acid uuid; as_of date; v bigint; vnow bigint; rc text; acr record; mu int; rmu int;
        ins uuid; l record; d record; val record; fx jsonb; fxn jsonb; rnow numeric; rnow_q text; racq numeric; rdisp numeric;
        out jsonb := '[]'; tw text[] := '{}'; w text[];
        u_acq numeric; c_acq numeric; u_disp numeric; alloc numeric; c_alloc numeric; rz_c numeric; rz_e numeric; pr_c numeric; pr_e numeric;
        lot_rem numeric; mv numeric; px numeric; nav text; rc_ok boolean; cost_rc numeric; rz_rc_c numeric; rz_rc_e numeric; rz_fx numeric;
        t_cost numeric := 0; t_mv numeric := 0; t_rzc numeric := 0; t_rze numeric := 0; t_mv_null boolean := false;
        t_cost_rc numeric := 0; t_mv_rc numeric := 0; t_rz_rc_c numeric := 0; t_rz_rc_e numeric := 0; t_fx_u numeric := 0; t_fx_r numeric := 0;
        t_rc_null boolean := false; rep jsonb;
begin
  perform bnx.require(a, 0);
  begin
    acid := (q->>'account_currency_id')::uuid; as_of := coalesce((q->>'as_of')::date, current_date);
    v := (q->>'ledger_version')::bigint; rc := q->>'reporting_currency';
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id, as_of, ledger_version or reporting_currency');
  end;
  select version into vnow from bnx.ledger_state;
  v := coalesce(v, vnow);
  if v > vnow or v < 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ledger_version'); end if;
  if rc is not null then
    select minor_units into rmu from bnx.currency where code = rc;
    if rmu is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  end if;
  select ac.id, ac.currency, acc.kind, cu.minor_units into acr from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
    join bnx.currency cu on cu.code = ac.currency where ac.id = acid;
  if acr.id is null or acr.kind <> 'investment' or not exists (select 1 from bnx.actor_visible_acs(a) x where x = acid) then
    perform bnx.fail('NOT_FOUND', 'P0404'); end if;                            -- no existence leak
  perform bnx.pol_require_module_for_ac(acid);
  mu := acr.minor_units;
  if rc is not null then
    fx := bnx.fx_rate_at(acr.currency, rc, as_of, v); rnow := (fx->>'rate')::numeric; rnow_q := fx->>'quality';
    if rnow_q = 'STALE' then tw := array_append(tw, 'FX_STALE'::text); end if;
  end if;
  for ins in select distinct x.instrument_id from bnx.investment_lot x
              where x.account_currency_id = acid and x.recorded_version <= v and x.acquired_on <= as_of order by 1 loop
    u_acq := 0; c_acq := 0; u_disp := 0; c_alloc := 0; rz_c := 0; rz_e := 0; pr_c := 0; pr_e := 0; w := '{}';
    rc_ok := rc is not null and rnow is not null; cost_rc := 0; rz_rc_c := 0; rz_rc_e := 0; rz_fx := 0;
    for l in select * from bnx.investment_lot x where x.account_currency_id = acid and x.instrument_id = ins and x.recorded_version <= v
                and x.acquired_on <= as_of order by x.acquired_on, x.id loop
      u_acq := u_acq + l.units; c_acq := c_acq + l.cost; lot_rem := l.cost;
      if l.cost is null and not ('COST_UNKNOWN' = any(w)) then w := array_append(w, 'COST_UNKNOWN'::text); end if;  -- 9070
      if rc_ok then
        racq := (bnx.fx_rate_at(acr.currency, rc, l.acquired_on, v)->>'rate')::numeric;
        if racq is null then rc_ok := false; end if;
      end if;
      for d in select * from bnx.lot_disposals_at(l.id, v) x where x.disposed_on <= as_of order by x.disposed_on, x.id loop
        alloc := bnx.r28_div(l.cost * d.units, l.units);                     -- cost of the disposed units, pro rata within the lot
        u_disp := u_disp + d.units; c_alloc := c_alloc + alloc; lot_rem := lot_rem - alloc;
        if d.proceeds_quality = 'CONFIRMED' then rz_c := rz_c + d.proceeds - alloc; pr_c := pr_c + d.proceeds;
        else rz_e := rz_e + d.proceeds - alloc; pr_e := pr_e + d.proceeds; end if;
        if rc_ok then
          rdisp := (bnx.fx_rate_at(acr.currency, rc, d.disposed_on, v)->>'rate')::numeric;
          if rdisp is null then rc_ok := false;
          else
            if d.proceeds_quality = 'CONFIRMED' then rz_rc_c := rz_rc_c + d.proceeds * rdisp - alloc * racq;
            else rz_rc_e := rz_rc_e + d.proceeds * rdisp - alloc * racq; end if;
            rz_fx := rz_fx + alloc * (rdisp - racq);
          end if;
        end if;
      end loop;
      if rc_ok then cost_rc := cost_rc + lot_rem * racq; end if;
    end loop;
    if pr_e > 0 or exists (select 1 from bnx.investment_lot x join bnx.lot_disposals_at(x.id, v) dd on true
                            where x.account_currency_id = acid and x.instrument_id = ins and dd.proceeds_quality = 'ESTIMATED'
                              and dd.disposed_on <= as_of and x.recorded_version <= v) then
      w := array_append(w, 'ESTIMATED_PROCEEDS'::text); end if;
    select x.* into val from bnx.valuation x where x.instrument_id = ins and x.valuation_date <= as_of and x.recorded_version <= v
     order by x.valuation_date desc, x.recorded_version desc, x.id desc limit 1;
    mv := null; nav := 'OK'; px := null;
    if u_acq - u_disp = 0 then nav := 'NO_UNITS_HELD'; mv := 0;
    elsif val.id is null then nav := 'MISSING_NAV'; w := array_append(w, 'MISSING_NAV'::text);
    else
      px := val.price;
      if val.currency <> acr.currency then
        fxn := bnx.fx_rate_at(val.currency, acr.currency, val.valuation_date, v);
        px := px * (fxn->>'rate')::numeric;
        if px is null then nav := 'NAV_FX_MISSING'; w := array_append(w, 'NAV_FX_MISSING'::text);
        elsif fxn->>'quality' = 'STALE' then w := array_append(w, 'NAV_FX_STALE'::text); end if;
      end if;
      if px is not null then
        mv := (u_acq - u_disp) * px;
        if as_of - val.valuation_date > 31 then nav := 'STALE_NAV'; w := array_append(w, 'STALE_NAV'::text); end if;
      end if;
    end if;
    t_cost := t_cost + (c_acq - c_alloc); t_rzc := t_rzc + rz_c; t_rze := t_rze + rz_e;
    if mv is null then t_mv_null := true; else t_mv := t_mv + mv; end if;
    rep := null;
    if rc is not null then
      if not rc_ok then w := array_append(w, 'FX_MISSING'::text); t_rc_null := true; end if;
      if rc_ok and mv is null then t_rc_null := true; end if;
      rep := jsonb_build_object('currency', rc,
        'cost_remaining', case when rc_ok then bnx.fin_money(cost_rc, rmu) end,
        'market_value', case when rc_ok and mv is not null then bnx.fin_money(mv * rnow, rmu) end,
        'unrealized', case when rc_ok and mv is not null then bnx.fin_money(mv * rnow - cost_rc, rmu) end,
        'unrealized_fx_effect', case when rc_ok then bnx.fin_money((c_acq - c_alloc) * rnow - cost_rc, rmu) end,
        'realized_confirmed', case when rc_ok then bnx.fin_money(rz_rc_c, rmu) end,
        'realized_estimated', case when rc_ok then bnx.fin_money(rz_rc_e, rmu) end,
        'realized_fx_effect', case when rc_ok then bnx.fin_money(rz_fx, rmu) end);
      if rc_ok then
        t_cost_rc := t_cost_rc + cost_rc; t_rz_rc_c := t_rz_rc_c + rz_rc_c; t_rz_rc_e := t_rz_rc_e + rz_rc_e; t_fx_r := t_fx_r + rz_fx;
        t_fx_u := t_fx_u + (c_acq - c_alloc) * rnow - cost_rc;
        if mv is not null then t_mv_rc := t_mv_rc + mv * rnow; end if;
      end if;
    end if;
    tw := tw || w;
    out := out || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
      'instrument_id', ins, 'units_held', trim_scale(u_acq - u_disp)::text, 'units_disposed', trim_scale(u_disp)::text,
      'valuation', jsonb_strip_nulls(jsonb_build_object('status', nav, 'price', trim_scale(val.price)::text, 'price_currency', val.currency,
                                                        'valuation_date', val.valuation_date, 'source', val.source, 'valuation_id', val.id)),
      'warnings', to_jsonb(w))) || jsonb_build_object(
      -- 9070: null (not absent) when a lot's cost is unknown
      'cost_remaining', bnx.fin_money(c_acq - c_alloc, mu),                                                                -- 9070
      'realized', jsonb_build_object('confirmed', bnx.fin_money(rz_c, mu), 'estimated', bnx.fin_money(rz_e, mu),           -- 9070
                                     'proceeds_confirmed', bnx.fin_money(pr_c, mu), 'proceeds_estimated', bnx.fin_money(pr_e, mu)),
      'market_value', bnx.fin_money(mv, mu), 'unrealized', case when mv is not null then bnx.fin_money(mv - (c_acq - c_alloc), mu) end,
      'reporting', rep));
  end loop;
  return jsonb_build_object('account_currency_id', acid, 'currency', acr.currency, 'as_of', as_of, 'ledger_version', v,
    'instruments', out,
    'totals', jsonb_build_object('cost_remaining', bnx.fin_money(t_cost, mu), 'realized_confirmed', bnx.fin_money(t_rzc, mu),
                                 'realized_estimated', bnx.fin_money(t_rze, mu),
                                 'market_value', case when not t_mv_null then bnx.fin_money(t_mv, mu) end,
                                 'unrealized', case when not t_mv_null then bnx.fin_money(t_mv - t_cost, mu) end),
    'reporting', case when rc is not null then jsonb_build_object('currency', rc, 'rate_as_of', fx->>'rate', 'rate_quality', rnow_q,
                                 'cost_remaining', case when not t_rc_null then bnx.fin_money(t_cost_rc, rmu) end,
                                 'market_value', case when not t_rc_null and not t_mv_null then bnx.fin_money(t_mv_rc, rmu) end,
                                 'unrealized', case when not t_rc_null and not t_mv_null then bnx.fin_money(t_mv_rc - t_cost_rc, rmu) end,
                                 'unrealized_fx_effect', case when not t_rc_null then bnx.fin_money(t_fx_u, rmu) end,
                                 'realized_confirmed', case when not t_rc_null then bnx.fin_money(t_rz_rc_c, rmu) end,
                                 'realized_estimated', case when not t_rc_null then bnx.fin_money(t_rz_rc_e, rmu) end,
                                 'realized_fx_effect', case when not t_rc_null then bnx.fin_money(t_fx_r, rmu) end) end,
    'warnings', coalesce((select to_jsonb(array_agg(distinct x order by x)) from unnest(tw) x), '[]'),
    'rounding', 'HALF_EVEN at output; exact numeric before',
    'fx_policy', case when rc is not null then 'bnx.fx_rate_at: OVERRIDE > EVIDENCED_SETTLEMENT > REFERENCE (STALE after 7 days) > MISSING' end);
end $$;


-- ---------- NEW q_tax_cost_pools (BR-INV-2, AT-BR-S11) ----------
-- Identical property pooled per taxpayer, instrument and regime, in one pool currency (default CAD), by the rule given
-- (AVERAGE_COST, the only rule built: CRA identical properties). A lot or disposal enters the pool of each party that the
-- account's tax allocation names on its date, for that party's share; only the 'taxable' regime is pooled. Everything
-- else is listed outside the pools with its reason: no tax allocation (never assumed, never 50/50), an unallocated
-- share, no regime recorded, a registered regime. Proceeds enter the pool net of their income component (interest).
-- A pool built from an account the caller cannot see is shown without figures (PARTIAL_SCOPE); a pool with no visible
-- account is not shown. Unknown cost, a missing FX rate or a missing price leave the dependent figures null, never 0.
create function bnx.q_tax_cost_pools(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; pc text; pmu int; rule text; who uuid; ins_f uuid; vis uuid[];
        r record; k_party uuid; k_ins uuid; first boolean := true; warn text[] := '{}';
        units numeric; acb numeric; cost_unknown boolean; fx_missing boolean; inconsistent boolean; hidden boolean; shown boolean;
        rz_c numeric; rz_e numeric; pr_c numeric; pr_e numeric; consumed numeric; income numeric; gain_unknown boolean;
        accs uuid[]; evs jsonb; rate numeric; cu numeric; amt numeric; cons numeric; g numeric; frac numeric;
        pools jsonb := '[]'; outside jsonb := '[]'; val record; px numeric; mv numeric; vstat text; st text; pw text[];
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
       where l.recorded_version <= v and x.disposed_on <= d and (ins_f is null or l.instrument_id = ins_f))
    select ev.*, o.party_id, o.share
      from ev join bnx.ownership_at(ev.account_id, ev.dt, v) o on o.kind = 'tax_allocation'
     where bnx.tax_regime_at(ev.account_id, ev.dt, v) = 'taxable' and (who is null or o.party_id = who)
     order by o.party_id, ev.ins, ev.dt, (ev.k = 'disposal'), ev.rv, ev.lot_id, ev.disp_id
  loop
    if first or r.party_id <> k_party or r.ins <> k_ins then
      if not first then
        pools := pools || bnx.tax_pool_out(k_party, k_ins, pc, pmu, d, v, units, acb, cost_unknown, fx_missing, inconsistent, hidden, shown,
                                           gain_unknown, rz_c, rz_e, pr_c, pr_e, consumed, income, accs, evs);
      end if;
      first := false; k_party := r.party_id; k_ins := r.ins;
      units := 0; acb := 0; cost_unknown := false; fx_missing := false; inconsistent := false; hidden := false; shown := false;
      gain_unknown := false; rz_c := 0; rz_e := 0; pr_c := 0; pr_e := 0; consumed := 0; income := 0; accs := '{}'; evs := '[]';
    end if;
    if r.acid = any(vis) then shown := true; if not r.acid = any(accs) then accs := accs || r.acid; end if; else hidden := true; end if;
    frac := r.share / 100;
    rate := case when r.currency = pc then 1 else (bnx.fx_rate_at(r.currency, pc, r.dt, v)->>'rate')::numeric end;
    if rate is null then fx_missing := true; end if;
    cu := r.u * frac;
    if r.k = 'acquisition' then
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
    pools := pools || bnx.tax_pool_out(k_party, k_ins, pc, pmu, d, v, units, acb, cost_unknown, fx_missing, inconsistent, hidden, shown,
                                       gain_unknown, rz_c, rz_e, pr_c, pr_e, consumed, income, accs, evs);
  end if;
  select coalesce(array_agg(distinct w), '{}') into pw from jsonb_array_elements(pools) p, jsonb_array_elements_text(p->'warnings') w;
  return bnx.rpt_envelope(a, v, d, pc, warn || pw)
         || jsonb_build_object('rule', rule, 'pool_currency', pc, 'regime_pooled', 'taxable', 'pools', pools, 'outside_pools', outside,
                               'evidence_refs', '[]'::jsonb);
end $$;

-- one pool's output row (q_tax_cost_pools); null when no visible account contributes (no existence leak)
create function bnx.tax_pool_out(p_party uuid, p_ins uuid, pc text, pmu int, d date, v bigint, units numeric, acb numeric,
                                 cost_unknown boolean, fx_missing boolean, inconsistent boolean, hidden boolean, shown boolean,
                                 gain_unknown boolean, rz_c numeric, rz_e numeric, pr_c numeric, pr_e numeric, consumed numeric,
                                 income numeric, accs uuid[], evs jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare val record; px numeric; mv numeric; vstat text; st text; w text[] := '{}'; known boolean;
begin
  if not shown then return '[]'::jsonb; end if;
  st := case when hidden then 'PARTIAL_SCOPE' when inconsistent then 'UNITS_INCONSISTENT' when fx_missing then 'FX_MISSING'
             when cost_unknown then 'COST_UNKNOWN' else 'OK' end;
  if st <> 'OK' then w := array_append(w, st); end if;
  if hidden or inconsistent then
    return jsonb_build_array(jsonb_build_object('taxpayer_party_id', p_party, 'instrument_id', p_ins, 'regime', 'taxable',
             'status', st, 'warnings', to_jsonb(w), 'account_currency_ids', to_jsonb(accs)));
  end if;
  select x.* into val from bnx.valuation x where x.instrument_id = p_ins and x.valuation_date <= d and x.recorded_version <= v
   order by x.valuation_date desc, x.recorded_version desc, x.id desc limit 1;
  if units = 0 then vstat := 'NO_UNITS_HELD'; mv := 0;
  elsif val.id is null then vstat := 'MISSING_PRICE'; w := array_append(w, 'MISSING_PRICE'::text);
  else
    px := val.price * case when val.currency = pc then 1 else (bnx.fx_rate_at(val.currency, pc, val.valuation_date, v)->>'rate')::numeric end;
    if px is null then vstat := 'PRICE_FX_MISSING'; w := array_append(w, 'PRICE_FX_MISSING'::text);
    else mv := units * px; vstat := case when d - val.valuation_date > 31 then 'STALE_PRICE' else 'OK' end;
         if vstat = 'STALE_PRICE' then w := array_append(w, 'STALE_PRICE'::text); end if;
    end if;
  end if;
  known := not fx_missing and not cost_unknown;
  return jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
    'taxpayer_party_id', p_party, 'instrument_id', p_ins, 'regime', 'taxable', 'status', st, 'units_held', trim_scale(units)::text,
    'account_currency_ids', to_jsonb(accs),
    'adjusted_cost_base', case when known then bnx.fin_money(acb, pmu) end,
    'acb_per_unit', case when known and units > 0 then trim_scale(bnx.r28_round(bnx.r28_div(acb, units), 6, 'HALF_EVEN'))::text end,
    'valuation', jsonb_strip_nulls(jsonb_build_object('status', vstat, 'price', trim_scale(val.price)::text, 'price_currency', val.currency,
                                                      'valuation_date', val.valuation_date, 'source', val.source, 'valuation_id', val.id)),
    'warnings', to_jsonb(w), 'events', evs))
    || jsonb_build_object(
    'market_value', case when not fx_missing then bnx.fin_money(mv, pmu) end,
    'unrealized', case when known and mv is not null then bnx.fin_money(mv - acb, pmu) end,
    'realized', jsonb_build_object(
       'confirmed', case when known and not gain_unknown then bnx.fin_money(rz_c, pmu) end,
       'estimated', case when known and not gain_unknown then bnx.fin_money(rz_e, pmu) end,
       'proceeds_confirmed', case when not fx_missing then bnx.fin_money(pr_c, pmu) end,
       'proceeds_estimated', case when not fx_missing then bnx.fin_money(pr_e, pmu) end,
       'cost_consumed', case when known then bnx.fin_money(consumed, pmu) end,
       'income_in_proceeds', case when not fx_missing then bnx.fin_money(income, pmu) end)));
end $$;

-- ---------- NEW q_investment_maturities (BR-INV-1, RP-11 maturities; AT-BR-S11) ----------
-- Every maturity or redemption recorded first with ESTIMATED (expected) proceeds, on visible account-currencies: the
-- expected proceeds (the first estimate; the latest revision when it was revised), the CONFIRMED actual proceeds and
-- their journal, the difference, the interest included in the actual proceeds (income_component, evidenced by the
-- journal's income lines), and what of the difference that interest does not explain. Native currency of the account.
create function bnx.q_investment_maturities(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; acid uuid; vis uuid[]; r record; c bnx.investment_lot_disposal;
        last_est bnx.investment_lot_disposal; nx bnx.investment_lot_disposal; out jsonb := '[]'; st text; diff numeric; intr numeric;
        cost_u numeric; warn text[] := '{}';
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin d := coalesce((q->>'as_of')::date, current_date); acid := (q->>'account_currency_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of or account_currency_id'); end;
  vis := array(select bnx.actor_visible_acs(a));
  if acid is not null and not acid = any(vis) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  for r in select e.*, l.account_currency_id acid, l.instrument_id ins, l.cost lot_cost, l.units lot_units, ac.currency, cu.minor_units mu
             from bnx.investment_lot_disposal e join bnx.investment_lot l on l.id = e.lot_id
             join bnx.account_currency ac on ac.id = l.account_currency_id join bnx.currency cu on cu.code = ac.currency
            where e.supersedes_disposal_id is null and e.proceeds_quality = 'ESTIMATED' and e.recorded_version <= v
              and l.recorded_version <= v and l.account_currency_id = any(vis) and (acid is null or l.account_currency_id = acid)
            order by e.disposed_on, e.id loop
    last_est := null; c := null; nx := null;
    select * into nx from bnx.investment_lot_disposal s where s.supersedes_disposal_id = r.id and s.recorded_version <= v;
    while nx.id is not null loop
      if nx.proceeds_quality = 'CONFIRMED' then c := nx; exit; end if;
      last_est := nx;
      select * into nx from bnx.investment_lot_disposal s where s.supersedes_disposal_id = last_est.id and s.recorded_version <= v;
    end loop;
    cost_u := bnx.r28_div(r.lot_cost * r.units, r.lot_units);
    if c.id is null then
      st := case when coalesce(last_est.disposed_on, r.disposed_on) <= d then 'EXPECTED_OVERDUE' else 'EXPECTED' end;
      if st = 'EXPECTED_OVERDUE' then warn := array_append(warn, 'MATURITY_NOT_CONFIRMED'::text); end if;
      diff := null; intr := null;
    else
      diff := c.proceeds - coalesce(last_est.proceeds, r.proceeds); intr := coalesce(c.income_component, 0);
      st := case when diff = intr then 'CONFIRMED_EXPLAINED' else 'CONFIRMED_UNEXPLAINED' end;
      if st = 'CONFIRMED_UNEXPLAINED' then warn := array_append(warn, 'MATURITY_DIFFERENCE_UNEXPLAINED'::text); end if;
    end if;
    out := out || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
      'lot_id', r.lot_id, 'account_currency_id', r.acid, 'instrument_id', r.ins, 'currency', r.currency, 'status', st,
      'units', trim_scale(coalesce(c.units, r.units))::text, 'cost_of_units', bnx.fin_money(cost_u, r.mu),
      'expected', jsonb_build_object('proceeds', bnx.fin_money(r.proceeds, r.mu), 'date', r.disposed_on, 'disposal_id', r.id,
                                     'income_component', bnx.fin_money(r.income_component, r.mu)),
      'revised_expected', case when last_est.id is not null then jsonb_build_object('proceeds', bnx.fin_money(last_est.proceeds, r.mu),
                                     'date', last_est.disposed_on, 'disposal_id', last_est.id) end,
      'actual', case when c.id is not null then jsonb_build_object('proceeds', bnx.fin_money(c.proceeds, r.mu), 'date', c.disposed_on,
                                     'disposal_id', c.id, 'journal_id', c.journal_id) end,
      'difference', bnx.fin_money(diff, r.mu), 'interest_evidenced', bnx.fin_money(intr, r.mu),
      'unexplained_difference', bnx.fin_money(diff - intr, r.mu),
      'principal_returned', case when c.id is not null then bnx.fin_money(c.proceeds - intr, r.mu) end,
      'evidence_refs', case when c.journal_id is not null then jsonb_build_array(jsonb_build_object('journal_id', c.journal_id)) end)));
  end loop;
  return bnx.rpt_envelope(a, v, d, null, warn) || jsonb_build_object('maturities', out, 'evidence_refs',
           coalesce((select jsonb_agg(distinct e) from jsonb_array_elements(out) m, jsonb_array_elements(coalesce(m->'evidence_refs', '[]')) e), '[]'));
end $$;

insert into bnx.function_scope values
 ('cmd_record_tax_regime', null, false, false, false, 'app only (tier 3)'),
 ('q_tax_cost_pools', 'finance.read', false, false, true, 'fin.investments.tax_cost_pools'),
 ('q_investment_maturities', 'finance.read', false, false, true, 'fin.investments.maturities');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_record_investment_lot(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_investment_lot","description":"command record_investment_lot","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"acquired_on":{"format":"date","type":"string"},"cost":{},"cost_unknown":{"enum":[true,false,"true","false"],"type":["boolean","string"]},"evidence_ref":{},"instrument_id":{"format":"uuid","type":"string"},"source_journal_id":{"format":"uuid","type":"string"},"units":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_investment_lot","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_investment_lot","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_lot_disposal(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_lot_disposal","description":"command record_lot_disposal","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"disposed_on":{"format":"date","type":"string"},"evidence_ref":{},"income_component":{},"journal_id":{"format":"uuid","type":"string"},"lot_id":{"format":"uuid","type":"string"},"proceeds":{},"proceeds_quality":{},"supersedes_disposal_id":{"format":"uuid","type":"string"},"units":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_lot_disposal","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_lot_disposal","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_tax_regime(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_tax_regime","description":"command record_tax_regime","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"effective_from":{"format":"date","type":"string"},"evidence_kind":{},"evidence_ref":{},"regime":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_tax_regime","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_tax_regime","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_f4_investments(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_f4_investments","description":"F4 investments: holdings, cost and unrealized results.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":true,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"description":"Date of the figures (default: today)","format":"date","type":"string"},"date_from":{"description":"First day, inclusive","format":"date","type":"string"},"reporting_currency":{"description":"ISO 4217 code for converted totals (default: the household's)"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.f4","needs_ac_subset":true,"output_schema":{"additionalProperties":true,"properties":{"accounts":{"description":"Investment accounts with positions and movements","items":{"properties":{"account_currency_id":{"format":"uuid","type":"string"},"as_of":{"format":"date","type":"string"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"fx_policy":{"type":["string","null"]},"instruments":{"items":{"properties":{"cost_remaining":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"instrument_id":{"format":"uuid","type":"string"},"market_value":{"description":"Null when there is no usable NAV (see valuation.status)","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized":{"description":"Estimated amounts rest on estimated proceeds; label them as estimates","properties":{"confirmed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"estimated":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"proceeds_confirmed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"proceeds_estimated":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"}},"required":["confirmed","estimated","proceeds_confirmed","proceeds_estimated"],"type":"object"},"reporting":{"properties":{"cost_remaining":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"market_value":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_confirmed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_estimated":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_fx_effect":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"unrealized":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"unrealized_fx_effect":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["currency","cost_remaining","market_value","unrealized","unrealized_fx_effect","realized_confirmed","realized_estimated","realized_fx_effect"],"type":["object","null"]},"units_disposed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"units_held":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"unrealized":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"valuation":{"properties":{"price":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"price_currency":{"pattern":"^[A-Z]{3}$","type":"string"},"source":{"type":"string"},"status":{"enum":["OK","NO_UNITS_HELD","MISSING_NAV","NAV_FX_MISSING","STALE_NAV"],"type":"string"},"valuation_date":{"format":"date","type":"string"},"valuation_id":{"format":"uuid","type":"string"}},"required":["status"],"type":"object"},"warnings":{"items":{"enum":["FX_STALE","FX_MISSING","ESTIMATED_PROCEEDS","MISSING_NAV","NAV_FX_MISSING","NAV_FX_STALE","STALE_NAV","COST_UNKNOWN"],"type":"string"},"type":"array"}},"required":["instrument_id","units_held","units_disposed","cost_remaining","realized","valuation","warnings","market_value","unrealized","reporting"],"type":"object"},"type":"array"},"ledger_version":{"description":"Cite this ledger version with every figure","type":"integer"},"movements":{"items":{"properties":{"corrected":{"description":"True when a later correction replaced or reversed this journal","type":"boolean"},"correction_of":{"description":"The journal this one reverses or replaces","format":"uuid","type":"string"},"description":{"type":"string"},"economic_type":{"type":"string"},"flow_class":{"enum":["OPERATING","TRANSFER","INVESTING","FINANCING","CARD_REPAYMENT","LOAN_PRINCIPAL","CORRECTION"],"type":"string"},"journal_id":{"format":"uuid","type":"string"},"lines":{"items":{"properties":{"account_currency_id":{"format":"uuid","type":"string"},"amount":{"description":"Signed decimal string","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"ledger_account":{"description":"Category or other non-account ledger","type":"string"},"ledger_kind":{"enum":["asset","liability","equity","income","expense","fx_trading","clearing"],"type":"string"},"masked":{"description":"A line on an account this connection may not see: no account or amount is given","type":"boolean"}},"required":["ledger_kind"],"type":"object"},"type":"array"},"origin_channel":{"enum":["pwa","plan","system_opening"],"type":"string"},"posting_date":{"format":"date","type":"string"},"source_txn_ids":{"items":{"format":"uuid","type":"string"},"type":"array"},"transaction_date":{"format":"date","type":"string"}},"required":["journal_id","posting_date","transaction_date","economic_type","flow_class","description","origin_channel","lines","corrected"],"type":"object"},"type":"array"},"reporting":{"description":"Converted totals; null when no reporting_currency was asked","properties":{"cost_remaining":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"market_value":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"rate_as_of":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"rate_quality":{"enum":["IDENTITY","OVERRIDE","EVIDENCED_SETTLEMENT","REFERENCE","STALE","MISSING",null],"type":["string","null"]},"realized_confirmed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_estimated":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_fx_effect":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"unrealized":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"unrealized_fx_effect":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["currency","rate_as_of","rate_quality","cost_remaining","market_value","unrealized","unrealized_fx_effect","realized_confirmed","realized_estimated","realized_fx_effect"],"type":["object","null"]},"rounding":{"type":"string"},"totals":{"properties":{"cost_remaining":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"market_value":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_confirmed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_estimated":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"unrealized":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["cost_remaining","realized_confirmed","realized_estimated","market_value","unrealized"],"type":"object"},"warnings":{"description":"Report each warning (stale or missing NAV, estimated proceeds)","items":{"enum":["FX_STALE","FX_MISSING","ESTIMATED_PROCEEDS","MISSING_NAV","NAV_FX_MISSING","NAV_FX_STALE","STALE_NAV","COST_UNKNOWN"],"type":"string"},"type":"array"}},"required":["account_currency_id","currency","as_of","ledger_version","instruments","totals","reporting","warnings","rounding","fx_policy","movements"],"type":"object"},"type":["array","null"]},"as_of":{"format":"date","type":["string","null"]},"evidence_refs":{"description":"Evidence to cite with the figures","type":["array","null"]},"fx_policy":{"description":"How amounts were converted","type":"string"},"fx_snapshot_ref":{"description":"The FX data version used","pattern":"^fx@[0-9]+$","type":"string"},"grants_digest":{"description":"Digest of the account-currencies this view covers","pattern":"^[0-9a-f]{32,128}$","type":"string"},"ledger_version":{"description":"Cite this ledger version with every figure","type":"integer"},"maturities":{"description":"Not modelled yet (see scope_warnings)","type":["array","null"]},"report":{"description":"Report family and definition version","pattern":"^F4/1$","type":"string"},"reporting_currency":{"description":"Currency of converted figures; null means native currencies only","type":["string","null"]},"rounding":{"type":"string"},"scope_warnings":{"description":"Not empty: label the answer as partial or incomplete","items":{"type":"string"},"type":"array"}},"required":["report","ledger_version","as_of","reporting_currency","fx_policy","fx_snapshot_ref","grants_digest","scope_warnings","rounding"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/f4_investments","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_investment_maturities(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_investment_maturities","description":"query investment_maturities","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"as_of":{"format":"date","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.investments.maturities","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/investment_maturities","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_investment_position(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_investment_position","description":"Holdings of one investment account-currency.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"description":"An account-currency the connection may see (from fin.balances.as_of)","format":"uuid","type":"string"},"as_of":{"description":"Date of the figures (default: today)","format":"date","type":"string"},"ledger_version":{"description":"Read at this ledger version (replay); default: current","pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"reporting_currency":{"description":"ISO 4217 code for converted totals (default: the household's)"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.investments.holdings","needs_ac_subset":true,"output_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"format":"uuid","type":"string"},"as_of":{"format":"date","type":"string"},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"fx_policy":{"type":["string","null"]},"instruments":{"items":{"properties":{"cost_remaining":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"instrument_id":{"format":"uuid","type":"string"},"market_value":{"description":"Null when there is no usable NAV (see valuation.status)","pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized":{"description":"Estimated amounts rest on estimated proceeds; label them as estimates","properties":{"confirmed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"estimated":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"proceeds_confirmed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"proceeds_estimated":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"}},"required":["confirmed","estimated","proceeds_confirmed","proceeds_estimated"],"type":"object"},"reporting":{"properties":{"cost_remaining":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"market_value":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_confirmed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_estimated":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_fx_effect":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"unrealized":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"unrealized_fx_effect":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["currency","cost_remaining","market_value","unrealized","unrealized_fx_effect","realized_confirmed","realized_estimated","realized_fx_effect"],"type":["object","null"]},"units_disposed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"units_held":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"unrealized":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"valuation":{"properties":{"price":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":"string"},"price_currency":{"pattern":"^[A-Z]{3}$","type":"string"},"source":{"type":"string"},"status":{"enum":["OK","NO_UNITS_HELD","MISSING_NAV","NAV_FX_MISSING","STALE_NAV"],"type":"string"},"valuation_date":{"format":"date","type":"string"},"valuation_id":{"format":"uuid","type":"string"}},"required":["status"],"type":"object"},"warnings":{"items":{"enum":["FX_STALE","FX_MISSING","ESTIMATED_PROCEEDS","MISSING_NAV","NAV_FX_MISSING","NAV_FX_STALE","STALE_NAV","COST_UNKNOWN"],"type":"string"},"type":"array"}},"required":["instrument_id","units_held","units_disposed","cost_remaining","realized","valuation","warnings","market_value","unrealized","reporting"],"type":"object"},"type":"array"},"ledger_version":{"description":"Cite this ledger version with every figure","type":"integer"},"reporting":{"description":"Converted totals; null when no reporting_currency was asked","properties":{"cost_remaining":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"currency":{"pattern":"^[A-Z]{3}$","type":"string"},"market_value":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"rate_as_of":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"rate_quality":{"enum":["IDENTITY","OVERRIDE","EVIDENCED_SETTLEMENT","REFERENCE","STALE","MISSING",null],"type":["string","null"]},"realized_confirmed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_estimated":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_fx_effect":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"unrealized":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"unrealized_fx_effect":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["currency","rate_as_of","rate_quality","cost_remaining","market_value","unrealized","unrealized_fx_effect","realized_confirmed","realized_estimated","realized_fx_effect"],"type":["object","null"]},"rounding":{"type":"string"},"totals":{"properties":{"cost_remaining":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"market_value":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_confirmed":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"realized_estimated":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]},"unrealized":{"pattern":"^-?[0-9]+(\\.[0-9]+)?$","type":["string","null"]}},"required":["cost_remaining","realized_confirmed","realized_estimated","market_value","unrealized"],"type":"object"},"warnings":{"description":"Report each warning (stale or missing NAV, estimated proceeds)","items":{"enum":["FX_STALE","FX_MISSING","ESTIMATED_PROCEEDS","MISSING_NAV","NAV_FX_MISSING","NAV_FX_STALE","STALE_NAV","COST_UNKNOWN"],"type":"string"},"type":"array"}},"required":["account_currency_id","currency","as_of","ledger_version","instruments","totals","reporting","warnings","rounding","fx_policy"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/investment_position","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_tax_cost_pools(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_tax_cost_pools","description":"query tax_cost_pools","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"instrument_id":{"format":"uuid","type":"string"},"pool_currency":{},"rule":{},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.investments.tax_cost_pools","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/tax_cost_pools","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
