-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9160_v2_member_shared_facts.sql -- BR-MEM-1: what a family member records does not change anybody else's figures
-- Independent review, round 1 (2026-12-25), findings F1 to F4. A rate, a price, a printed name and a person named in a record are
-- facts of the whole household; until now a member who may record one for their own entry set it for everybody.
--   F1 the household's rate of a day comes from the Owner or from the Bank of Canada. A member's settlement rate stays the record
--      of the member's own entry (RP-13 shows it there) and sets nobody's rate, their own reports included.
--   F2 a price a member records counts in the accounts they could post to when they recorded it (valuation.applies_to).
--   F3 a document is filed by a printed name only through what the Owner recorded: the persons who are members or whom the Owner
--      entered, and the other names the Owner gave them. The Owner alone records another name.
--   F4 a member names only themselves as holder, beneficial owner or taxpayer. A person the Owner already assigned to a payment
--      stays readable and may be sent again unchanged.
-- Rows recorded before this migration keep their meaning: a price without applies_to counts everywhere.
-- MODIFY table valuation (new column applies_to); replaced functions, each a copy of its last definition with the lines marked 9160:
--   fx_rate_at, fx_basis_at (9090); cmd_record_valuation (9012); q_investment_position, tax_pool_out (9070);
--   tax_names_resolve (9074); cmd_record_party_alias (9114); cmd_record_ownership (9112);
--   cmd_set_transaction_taxpayer, q_transaction_taxpayer (9110)
-- NEW nothing else

set role bnx_definer;


-- ------------------------------------------------------------------------------------------------- F1: the rate of a day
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
       and q.recorded_by in (select m.id from bnx.member m where m.role = 'owner')      -- 9160: the Owner's, never a member's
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
                       and (p_basis <> 'settlement' or q2.recorded_by in (select m.id from bnx.member m where m.role = 'owner'))   -- 9160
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
             and q.recorded_by in (select m.id from bnx.member m where m.role = 'owner')                          -- 9160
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

-- ---------------------------------------------------------------------------------------------- F2: where a price counts
-- null: every account of the household (recorded by the Owner). Otherwise the account-currencies its recorder could post to at that
-- moment; kept with the price, so that a report asked again at an earlier ledger version gives the same answer
alter table bnx.valuation add column applies_to uuid[];

create or replace function bnx.cmd_record_valuation(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; ins uuid; d date; p numeric; v bigint; nid uuid := gen_random_uuid();
        acs uuid[];                                                                                                   -- 9160
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'record_valuation', cmd); if rc is not null then return rc; end if;
  begin ins := (cmd->>'instrument_id')::uuid; d := (cmd->>'valuation_date')::date;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'instrument_id or valuation_date'); end;
  if not exists (select 1 from bnx.investment_lot l where l.instrument_id = ins and bnx.actor_can_post(a, l.account_currency_id)) then
    perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  p := bnx.fin_dec(cmd->>'price', 10, 18);
  if d is null or p is null or not exists (select 1 from bnx.currency where code = cmd->>'currency')
     or coalesce(cmd->>'source', '') !~ '^[A-Za-z0-9][A-Za-z0-9 ._:/-]{0,63}$' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'valuation_date, price, currency or source'); end if;
  if bnx.actor_limited(a) then                                                                                        -- 9160
    acs := array(select ac.id from bnx.account_currency ac where bnx.actor_can_post(a, ac.id) order by ac.id); end if;  -- 9160
  v := bnx.next_version();
  insert into bnx.valuation(id, instrument_id, valuation_date, price, currency, source, recorded_version, applies_to)   -- 9160
  values (nid, ins, d, p, cmd->>'currency', cmd->>'source', v, acs);
  perform bnx.audit(a, 'record_valuation', jsonb_build_object('valuation_id', nid, 'instrument_id', ins), cmd, v);
  return bnx.idem_end(a, 'record_valuation', cmd, jsonb_build_object('valuation_id', nid, 'ledger_version', v));
end $$;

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
       and (x.applies_to is null or acid = any(x.applies_to))                                                         -- 9160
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

create or replace function bnx.tax_pool_out(p_party uuid, p_ins uuid, pc text, pmu int, d date, v bigint, units numeric, acb numeric,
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
     and (x.applies_to is null or accs <@ x.applies_to)                                    -- 9160: every account of the pool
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

-- --------------------------------------------------------------------------------------------- F3: whose name is printed
create or replace function bnx.tax_names_resolve(p_names text[], out parties uuid[], out reason text)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare n text; _key text; hit uuid[];
begin
  parties := '{}';
  foreach n in array p_names loop
    _key := bnx.name_key(n);
    hit := array(select distinct c.id from (
                   select p.id, bnx.name_key(p.display_name) k from bnx.party p where p.kind = 'person'
                   union all select p.id, bnx.name_key(x) from bnx.party p, unnest(p.aliases) x where p.kind = 'person'
                   union all select l.party_id, l.alias_key from bnx.party_alias l
                    where not exists (select 1 from bnx.party_alias m where m.party_id = l.party_id and m.alias_key = l.alias_key
                                         and m.recorded_by in (select m.id from bnx.member m where m.role = 'owner')      -- 9160
                                         and m.recorded_version > l.recorded_version)
                      and l.recorded_by in (select m.id from bnx.member m where m.role = 'owner')                         -- 9160
                      and l.event = 'set') c
                  join bnx.party who on who.id = c.id                                      -- 9160: a person a member entered is no answer
                   and (who.member_id is not null or who.created_by is null or who.created_by in (select m.id from bnx.member m where m.role = 'owner'))
                  where _key is not null and c.k = _key order by 1);
    if cardinality(hit) = 0 then reason := 'TAXPAYER_UNKNOWN'; parties := '{}'; return; end if;
    if cardinality(hit) > 1 and reason is null then reason := 'TAXPAYER_AMBIGUOUS'; end if;
    parties := array(select distinct x from unnest(parties || hit) x order by 1);
  end loop;
  if reason is not null then parties := '{}'; end if;
end $$;

create or replace function bnx.cmd_record_party_alias(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _p uuid; _k text; _ev text := coalesce(cmd->>'event', 'set'); v bigint;
        nid uuid := gen_random_uuid();
begin
  if bnx.require(a, 3) <> 'owner' then                              -- 9160: a name files documents for everybody
    perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner records the other names of a person'); end if;
  rc := bnx.idem_begin(a, 'record_party_alias', cmd); if rc is not null then return rc; end if;
  begin _p := (cmd->>'party_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'party_id'); end;
  _k := bnx.name_key(cmd->>'alias');
  if _p is null or not exists (select 1 from bnx.party where id = _p and kind = 'person') or _k is null
     or length(cmd->>'alias') > 200 or _ev not in ('set','ended') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'party_id (a person), alias or event'); end if;
  v := bnx.next_version();
  insert into bnx.party_alias(id, party_id, alias, alias_key, event, recorded_by, recorded_version)
  values (nid, _p, cmd->>'alias', _k, _ev, a.member_id, v);
  perform bnx.audit(a, 'record_party_alias', jsonb_build_object('party_id', _p, 'event', _ev), cmd, v);
  return bnx.idem_end(a, 'record_party_alias', cmd, jsonb_build_object('party_id', _p, 'event', _ev, 'ledger_version', v));
end $$;

-- ----------------------------------------------------------------------------------------------- F4: whom a member names
create or replace function bnx.cmd_record_ownership(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; e jsonb; sh numeric; role text;                      -- 9111
begin
  role := bnx.require(a, 2);                                                                                -- 9111: was 3
  rc := bnx.idem_begin(a, 'record_ownership', cmd); if rc is not null then return rc; end if;
  if not exists (select 1 from bnx.account where id = (cmd->>'account_id')::uuid) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if role <> 'owner' and not bnx.actor_sole_holder(a, (cmd->>'account_id')::uuid) then                      -- 9111
    if not exists (select 1 from bnx.account_currency ac where ac.account_id = (cmd->>'account_id')::uuid
                      and ac.id in (select bnx.actor_visible_acs(a))) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
    perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner records the holders of this account');
  end if;
  if jsonb_typeof(cmd->'events') is distinct from 'array' or jsonb_array_length(cmd->'events') = 0 then   -- 9040
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'events'); end if;                                     -- 9040
  for e in select * from jsonb_array_elements(cmd->'events') loop                                         -- 9086
    if jsonb_typeof(e) is distinct from 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'events'); end if;
    if coalesce(e->>'kind', '') not in ('legal_owner', 'beneficial_owner', 'tax_allocation') then                   -- 9088
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'kind'); end if;
    if coalesce(e->>'event', '') not in ('set', 'ended') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'event'); end if;
    if coalesce(e->>'party_id', '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       or not exists (select 1 from bnx.party where id = (e->>'party_id')::uuid)
       or (role <> 'owner' and not (e->>'party_id')::uuid in (select bnx.actor_own_persons(a))) then        -- 9160: was actor_persons
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'party_id'); end if;
    if coalesce(e->>'effective_from', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'effective_from'); end if;
    begin perform (e->>'effective_from')::date; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'effective_from'); end;
    if e->>'event' = 'set' then
      sh := bnx.dec(e, 'share');
      if sh <= 0 or sh > 100 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'share'); end if;
    elsif e ? 'share' and e->'share' <> 'null'::jsonb then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'share');
    end if;
  end loop;
  v := bnx.next_version();
  if exists (select 1 from jsonb_array_elements(cmd->'events') x join bnx.party p on p.id::text = x->>'party_id'      -- 9112: a Standard
              join bnx.account acc on acc.id = (cmd->>'account_id')::uuid                                            -- member holds
             where x->>'kind' = 'legal_owner' and x->>'event' = 'set' and p.member_id is not null                    -- Canadian accounts
               and not bnx.account_type_allows(p.member_id, acc.region_scope,                                        -- in CAD
                     (select array_agg(ac.currency::text) from bnx.account_currency ac where ac.account_id = acc.id))) then
    perform bnx.fail('ACCOUNT_TYPE_STANDARD', 'P0422', 'a holder of this account is a Standard (Canada) member: change the account type first'); end if;
  for e in select * from jsonb_array_elements(cmd->'events') loop
    begin
      insert into bnx.account_ownership_event(id, account_id, party_id, kind, event, share, effective_from, evidence_kind,
        recorded_version, actor)
      values (gen_random_uuid(), (cmd->>'account_id')::uuid, (e->>'party_id')::uuid, e->>'kind', e->>'event',
              case when e->>'event' = 'set' then bnx.dec(e, 'share') end, (e->>'effective_from')::date,
              coalesce(cmd->>'evidence_kind', case when role = 'owner' then 'owner_confirmed' else 'member_declared' end), v, a.member_id);
    exception when unique_violation then perform bnx.fail('OWNERSHIP_TIE', 'P0409');
    end;
  end loop;
  set constraints all immediate;   -- surface OWNERSHIP_OVER_100 inside the command
  perform bnx.grants_sync((cmd->>'account_id')::uuid, null);                                                -- 9111: access follows the holder
  perform bnx.audit(a, 'record_ownership', jsonb_build_object('account_id', cmd->>'account_id'), cmd, v);
  return bnx.idem_end(a, 'record_ownership', cmd, jsonb_build_object('ledger_version', v));
end $$;

create or replace function bnx.cmd_set_transaction_taxpayer(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; j uuid; p uuid; v bigint; ac uuid; vis uuid[]; et text; e record; r record;
begin
  perform bnx.require(a, 2);
  perform bnx.cra_require('tax_package');
  rc := bnx.idem_begin(a, 'set_transaction_taxpayer', cmd); if rc is not null then return rc; end if;
  begin j := (cmd->>'journal_id')::uuid; p := nullif(cmd->>'taxpayer_party_id', '')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'journal_id or taxpayer_party_id'); end;
  vis := array(select bnx.actor_visible_acs(a));
  select je.economic_type::text into et from bnx.journal_entry je join bnx.visible_at(9223372036854775807) x on x.journal_id = je.id
   where je.id = j and bnx.rpt_jvis(je.id, vis, vis) for update of je;
  if not found then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  for ac in select x.id from bnx.journal_line jl join bnx.account_currency x on x.ledger_account_id = jl.ledger_account_id where jl.journal_id = j
            union select c.account_currency_id from bnx.clearing_item_event ce join bnx.clearing_item c on c.id = ce.clearing_item_id
                   where ce.resolved_by_journal = j loop
    if not bnx.actor_can_post(a, ac) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  end loop;
  if exists (select 1 from bnx.journal_correction c where c.original_journal_id = j) then perform bnx.fail('ALREADY_CORRECTED', 'P0409'); end if;
  if et = 'correction_reversal' or not exists (select 1 from bnx.journal_line jl join bnx.ledger_account l on l.id = jl.ledger_account_id
                                                where jl.journal_id = j and l.kind = 'expense') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'journal_id'); end if;
  select * into r from bnx.journal_taxpayer_at(j, 9223372036854775807);                                             -- 9160: moved up
  if not cmd ? 'taxpayer_party_id' or (p is not null and not coalesce(r.basis = 'assigned' and r.party_id = p, false)  -- 9160: a member
       and not exists (select 1 from bnx.party x where x.id = p and x.kind = 'person'                               -- names themselves
                          and (not bnx.actor_limited(a) or x.id in (select bnx.actor_own_persons(a))))) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id'); end if;
  if (p is null and r.basis <> 'assigned') or (p is not null and r.basis = 'assigned' and r.party_id = p) then
    return bnx.idem_end(a, 'set_transaction_taxpayer', cmd, jsonb_build_object('journal_id', j, 'taxpayer_party_id', bnx.person_shown(a, r.party_id),  -- 9110
             'assignment_basis', r.basis, 'changed', false)); end if;
  v := bnx.next_version();
  insert into bnx.journal_taxpayer_event(journal_id, recorded_version, party_id, recorded_by) values (j, v, p, a.member_id);
  perform bnx.audit(a, 'set_transaction_taxpayer', jsonb_build_object('journal_id', j, 'taxpayer_party_id', p), cmd, v);
  select * into e from bnx.journal_taxpayer_at(j, v);
  return bnx.idem_end(a, 'set_transaction_taxpayer', cmd, jsonb_build_object('journal_id', j, 'taxpayer_party_id', bnx.person_shown(a, e.party_id),  -- 9110
           'assignment_basis', e.basis, 'changed', true, 'ledger_version', v));
end $$;

create or replace function bnx.q_transaction_taxpayer(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); j uuid; vis uuid[]; r record;
begin
  perform bnx.require(a, 2);
  perform bnx.cra_require('tax_package');
  begin j := (q->>'journal_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'journal_id'); end;
  vis := array(select bnx.actor_visible_acs(a));
  if not exists (select 1 from bnx.visible_at(9223372036854775807) x where x.journal_id = j) or not bnx.rpt_jvis(j, vis, vis) then
    perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  select * into r from bnx.journal_taxpayer_at(j, 9223372036854775807);
  r.party_id := bnx.person_shown(a, r.party_id);                                                   -- 9110
  return jsonb_build_object('journal_id', j, 'taxpayer_party_id', r.party_id,
    'taxpayer_name', (select p.display_name from bnx.party p where p.id = r.party_id), 'assignment_basis', r.basis,
    'tax_tags', (select coalesce(jsonb_agg(t.code order by t.ord), '[]') from bnx.tax_tag t
                  where t.code in (select bnx.category_tax_tag_at(jl.ledger_account_id, 9223372036854775807) from bnx.journal_line jl
                                     join bnx.ledger_account l on l.id = jl.ledger_account_id and l.kind = 'expense' where jl.journal_id = j)),
    'taxpayers', (select coalesce(jsonb_agg(jsonb_build_object('party_id', p.id, 'display_name', p.display_name) order by p.display_name, p.id), '[]')
                    from bnx.party p where p.kind = 'person'                                       -- 9160: those the caller may name
                     and (not bnx.actor_limited(a) or p.id in (select bnx.actor_own_persons(a)) or (r.basis = 'assigned' and p.id = r.party_id))));
end $$;

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_record_party_alias(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_party_alias","description":"command record_party_alias","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"alias":{},"event":{},"party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_party_alias","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_party_alias","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
