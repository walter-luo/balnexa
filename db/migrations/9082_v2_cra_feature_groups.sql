-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9082_v2_cra_feature_groups.sql -- BR V2.1 WP10: configurable CRA functionality per instance (BR-INST-3, BR-TAX-6;
-- AT-BR-S16). docs/v2/WP10_Federation_Modules.md.
--   Owner decision 2026-12-16 20:18Z: a CRA master switch plus three feature groups per instance, all on by default:
--     slips        Canadian tax slips and their reconciliation (record_tax_slip, RP-16 tax income),
--     tax_package  RP-17 and the tax package (file_tax_document, tax_documents, create_tax_package, tax_package),
--     cost_pools   ACB cost pools and registered-account regimes (tax_cost_pools, record_tax_regime).
--   The master switch is the existing CRA module flag (configuration version, installer activation). A group is switched by
--   the Owner in the app (cmd_set_cra_features; stored as household settings). Off hides the group's tools in the app and
--   for AI hosts (they are refused with SCOPE_DISABLED and the catalog names their module flags, so the PWA menu and the MCP
--   tool list leave them out); it deletes nothing and changes no posted figure or other report.
--   NEW    bnx.cra_features(): the module flags and CRA groups in force, {Canada, International, CRA, CRA.slips,
--          CRA.tax_package, CRA.cost_pools} (a group is on only while CRA is on).
--   NEW    bnx.cra_require(group): SCOPE_DISABLED (detail CRA or CRA.<group>) unless the group is in force.
--   NEW    cmd_set_cra_features (Owner): turn groups on or off; audited.
--   MODIFY household_setting key CHECK (9004 household_setting_key_v2 -> v3): cra_slips, cra_tax_package, cra_cost_pools.
--   MODIFY cmd_record_tax_slip, q_rp16_tax_income (slips); cmd_create_tax_package, q_tax_package, cmd_file_tax_document,
--          q_tax_documents, rpt_b17 (RP-17) (tax_package); q_tax_cost_pools, cmd_record_tax_regime (cost_pools): the group
--          check after the tier check. cmd_create_tax_package and RP-17 expect no slips while the slips group is off (RP-17
--          flags SLIPS_HIDDEN). RP-16 inside q_report is refused through q_rp16_tax_income.
--   MODIFY q_whoami (9056): adds features (cra_features) so the app and the MCP server hide what is off.
-- Expand-only.
set role bnx_definer;

do $$
declare old text;
begin
  old := bnx.check_constraint_of('bnx.household_setting'::regclass, 'key');
  if old is null then raise exception 'CONSTRAINT_REPLACEMENT: no CHECK on bnx.household_setting.key'; end if;
  alter table bnx.household_setting add constraint household_setting_key_v3 check (key in (
    'require_dual_copy_before_approval','coverage_alert_hours','data_class','authorization_ref','plan_chunk_size',
    'retention_daily','retention_weekly','retention_monthly','cra_slips','cra_tax_package','cra_cost_pools')) not valid;
  alter table bnx.household_setting validate constraint household_setting_key_v3;
  execute format('alter table bnx.household_setting drop constraint %I', old);
end $$;

create function bnx.cra_features() returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare f jsonb; s jsonb; cra boolean;
begin
  select coalesce(jsonb_object_agg(x.flag_key, x.value = 'YES'), '{}') into f
    from bnx.instance_module_flag x join bnx.config_version_anchor c on c.config_version = x.config_version and c.state = 'ACTIVE';
  select coalesce(jsonb_object_agg(h.key, h.value), '{}') into s from bnx.household_setting h
   where h.key in ('cra_slips', 'cra_tax_package', 'cra_cost_pools');
  cra := coalesce((f->>'CRA')::boolean, false);
  return jsonb_build_object('Canada', coalesce((f->>'Canada')::boolean, false), 'International', coalesce((f->>'International')::boolean, false),
           'CRA', cra, 'CRA.slips', cra and coalesce((s->>'cra_slips')::boolean, true),
           'CRA.tax_package', cra and coalesce((s->>'cra_tax_package')::boolean, true),
           'CRA.cost_pools', cra and coalesce((s->>'cra_cost_pools')::boolean, true));
end $$;

create function bnx.cra_require(p_group text) returns void
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare f jsonb := bnx.cra_features();
begin
  if not (f->>'CRA')::boolean then perform bnx.fail('SCOPE_DISABLED', 'P0403', 'CRA'); end if;
  if not coalesce((f->>('CRA.' || p_group))::boolean, false) then perform bnx.fail('SCOPE_DISABLED', 'P0403', 'CRA.' || p_group); end if;
end $$;

-- The Owner turns CRA feature groups on or off (keys slips, tax_package, cost_pools; booleans; at least one). The master
-- switch stays the CRA module flag of the configuration version.
create function bnx.cmd_set_cra_features(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; rc jsonb; sl boolean; tp boolean; cp boolean; x record; ch jsonb := '{}';
begin
  role := bnx.require(a, 3);
  if role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'set_cra_features', cmd); if rc is not null then return rc; end if;
  begin sl := (cmd->>'slips')::boolean; tp := (cmd->>'tax_package')::boolean; cp := (cmd->>'cost_pools')::boolean;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'slips, tax_package or cost_pools'); end;
  if sl is null and tp is null and cp is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'slips, tax_package or cost_pools'); end if;
  for x in select * from (values (1, 'slips', sl), (2, 'tax_package', tp), (3, 'cost_pools', cp)) v(n, k, b) where v.b is not null order by v.n loop
    insert into bnx.household_setting values ('cra_' || x.k, to_jsonb(x.b), a.member_id, now())
      on conflict (key) do update set value = excluded.value, set_by = excluded.set_by, set_at = now();
    ch := ch || jsonb_build_object(x.k, x.b);
  end loop;
  perform bnx.audit(a, 'set_cra_features', ch, cmd, null);
  return bnx.idem_end(a, 'set_cra_features', cmd, jsonb_build_object('changed', ch, 'features', bnx.cra_features()));
end $$;

-- cmd_record_tax_slip: CRA group slips
CREATE OR REPLACE FUNCTION bnx.cmd_record_tax_slip(cred jsonb, cmd jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _p uuid; _y int; _acc uuid; _cur char(3); _mu int; _sup bnx.tax_slip;
        _disc uuid; _k text; _x text; v bigint; nid uuid := gen_random_uuid(); _amts jsonb := '{}';
begin
  perform bnx.require(a, 3);
  perform bnx.cra_require('slips');                                                                                   -- 9082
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
end $function$;

-- q_rp16_tax_income: CRA group slips
CREATE OR REPLACE FUNCTION bnx.q_rp16_tax_income(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; _y int; _d0 date; _d1 date; _rc text; _rmu int; _who uuid; vis uuid[];
        warn text[] := '{}'; _items jsonb; _slips jsonb := '[]'; s record; _chars text[]; _c text; _l numeric; _sl numeric;
        _diff jsonb; _unexpl boolean; _st text; _regime text; _out jsonb;
        _set uuid[];                                                                                    -- 9080
begin
  perform bnx.require(a, 0);
  perform bnx.cra_require('slips');                                                                                   -- 9082
  v := bnx.rpt_version(q);
  begin _y := (q->>'tax_year')::int; _who := (q->>'taxpayer_party_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year or taxpayer_party_id'); end;
  if _y is null or _y < 1990 or _y > 2100 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year'); end if;
  -- 9080 (BR-MEM-4): an AI connection reads the taxpayers it was consented to, a named one only if consented
  _set := case when _who is not null then array[_who] end;                                       -- 9080
  if a.channel = 'mcp' then                                                                        -- 9080
    _set := bnx.ai_taxpayer_set(a, _who);                                                          -- 9080
    if _who is null then warn := array_append(warn, 'CONSENT_SUBSET'::text); end if;               -- 9080
  end if;                                                                                          -- 9080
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
   where _set is null or r.party_id = any(_set)                                                    -- 9080
      or (r.party_id is null and (r.account_id is null
          or exists (select 1 from bnx.ownership_at(r.account_id, r.dt, v) ow where ow.kind = 'tax_allocation' and ow.party_id = any(_set))  -- 9080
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
                  and (_set is null or x.taxpayer_party_id = any(_set)))                                -- 9080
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
end $function$;

-- cmd_create_tax_package: CRA group tax_package
CREATE OR REPLACE FUNCTION bnx.cmd_create_tax_package(cred jsonb, cmd jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; _p uuid; _y int; _j text := coalesce(cmd->>'jurisdiction', 'CA'); v bigint;
        c jsonb; _lm jsonb; _ih bytea; _mh bytea; _ph bytea; _files jsonb; prev bnx.tax_package; nid uuid := gen_random_uuid(); out jsonb;
begin
  perform bnx.require(a, 3);
  perform bnx.cra_require('tax_package');                                                                             -- 9082
  rc := bnx.idem_begin(a, 'create_tax_package', cmd); if rc is not null then return rc; end if;
  begin _p := (cmd->>'taxpayer_party_id')::uuid; _y := (cmd->>'tax_year')::int;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id or tax_year'); end;
  if _p is null or not exists (select 1 from bnx.party where id = _p) or _y is null or _y < 1990 or _y > 2100
     or _j !~ '^[A-Z]{2}(-[A-Z0-9]{1,3})?$' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id, tax_year or jurisdiction'); end if;
  select version into v from bnx.ledger_state;
  -- RP-16's expected-but-missing slips of this taxpayer-year (CA only: RP-16 is the Canadian calendar-year report)
  if _j = 'CA' and (bnx.cra_features()->>'CRA.slips')::boolean then                                     -- 9082: slips hidden, none expected
    _lm := (select coalesce(jsonb_agg(s), '[]') from jsonb_array_elements(
              bnx.q_rp16_tax_income(cred, jsonb_build_object('tax_year', _y, 'taxpayer_party_id', _p, 'ledger_version', v))->'slips') s
             where s->>'status' = 'MISSING_EVIDENCE');
  end if;
  c := bnx.tax_package_content(_p, _y, _j, v, _lm);
  _ih := sha256(convert_to(c->>'index_csv', 'UTF8')); _mh := sha256(convert_to(c->>'missing_csv', 'UTF8'));
  _ph := sha256(_ih || _mh);
  _files := (select coalesce(jsonb_agg(r - 'issuer' - 'revision' - 'amount' - 'currency' order by n), '[]')
               from jsonb_array_elements(c->'rows') with ordinality x(r, n));
  -- unchanged inputs: the same package, never a second copy
  select * into prev from bnx.tax_package where taxpayer_party_id = _p and tax_year = _y and jurisdiction = _j
   order by recorded_version desc limit 1;
  if prev.id is not null and prev.package_sha256 = _ph then
    out := jsonb_build_object('package_id', prev.id, 'reused', true, 'ledger_version', prev.recorded_version);
  else
    v := bnx.next_version();
    insert into bnx.tax_package(id, taxpayer_party_id, tax_year, jurisdiction, index_csv, index_sha256, missing_csv, missing_sha256, files,
                                package_sha256, recorded_by, recorded_version)
    values (nid, _p, _y, _j, c->>'index_csv', _ih, c->>'missing_csv', _mh, _files, _ph, a.member_id, v);
    perform bnx.audit(a, 'create_tax_package', jsonb_build_object('package_id', nid, 'tax_year', _y, 'documents', jsonb_array_length(_files),
                                                                  'missing', jsonb_array_length(c->'missing')), cmd, v);
    out := jsonb_build_object('package_id', nid, 'reused', false, 'ledger_version', v);
  end if;
  out := out || jsonb_build_object('index_sha256', encode(_ih, 'hex'), 'missing_sha256', encode(_mh, 'hex'), 'package_sha256', encode(_ph, 'hex'),
                                   'documents', jsonb_array_length(_files), 'missing', jsonb_array_length(c->'missing'),
                                   'without_original', c->'without_original',
                                   'next_step', 'the Executor copies the originals into a restricted Drive folder; the Owner shares it');
  return bnx.idem_end(a, 'create_tax_package', cmd, out);
end $function$;

-- q_tax_package: CRA group tax_package
CREATE OR REPLACE FUNCTION bnx.q_tax_package(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; k bnx.tax_package; vis uuid[];
begin
  perform bnx.require(a, 0);
  perform bnx.cra_require('tax_package');                                                                             -- 9082
  v := bnx.rpt_version(q);
  vis := array(select bnx.actor_visible_acs(a));
  -- a package holds every document of a taxpayer-year: the full view (the Owner) only
  if exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
              where acc.state = 'active' and not ac.id = any(vis)) then
    perform bnx.fail('FORBIDDEN_SCOPE', 'P0403', 'a tax package needs the full view'); end if;
  begin select * into k from bnx.tax_package where id = (q->>'package_id')::uuid and recorded_version <= v;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'package_id'); end;
  if k.id is null then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  return bnx.rpt_envelope(a, v, current_date, null, '{}') || jsonb_build_object('report', 'BR-TAX-8/package', 'package_id', k.id,
           'taxpayer_party_id', k.taxpayer_party_id, 'tax_year', k.tax_year, 'jurisdiction', k.jurisdiction,
           'index_csv', k.index_csv, 'index_sha256', encode(k.index_sha256, 'hex'), 'missing_csv', k.missing_csv,
           'missing_sha256', encode(k.missing_sha256, 'hex'), 'package_sha256', encode(k.package_sha256, 'hex'), 'files', k.files,
           'evidence_refs', '[]'::jsonb);
end $function$;

-- cmd_file_tax_document: CRA group tax_package
CREATE OR REPLACE FUNCTION bnx.cmd_file_tax_document(cred jsonb, cmd jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; r jsonb; _disc uuid; _p uuid; _y int; _iss date; _inst uuid; _acc uuid;
        _rev uuid; _sup uuid; _names text[];
begin
  perform bnx.require(a, 3);
  perform bnx.cra_require('tax_package');                                                                             -- 9082
  rc := bnx.idem_begin(a, 'file_tax_document', cmd); if rc is not null then return rc; end if;
  begin _disc := (cmd->>'discovery_id')::uuid; _p := (cmd->>'taxpayer_party_id')::uuid; _y := (cmd->>'tax_year')::int;
        _iss := (cmd->>'issued_on')::date; _inst := (cmd->>'issuer_institution_id')::uuid; _acc := (cmd->>'account_id')::uuid;
        _rev := (cmd->>'revision_of')::uuid; _sup := (cmd->>'supersedes_id')::uuid;
        if cmd ? 'printed_names' then                                                                                   -- 9074
          if jsonb_typeof(cmd->'printed_names') <> 'array'
             or exists (select 1 from jsonb_array_elements(cmd->'printed_names') e where jsonb_typeof(e) <> 'string') then
            raise exception 'printed_names'; end if;
          _names := array(select e from jsonb_array_elements_text(cmd->'printed_names') e);
        end if;
        if (cmd ? 'evidence_ref' and jsonb_typeof(cmd->'evidence_ref') <> 'object') or (cmd ? 'amount' and jsonb_typeof(cmd->'amount') <> 'string')
           or (cmd ? 'issuer_name' and jsonb_typeof(cmd->'issuer_name') <> 'string') then raise exception 'types'; end if;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ids, tax_year, issued_on, printed_names or amount'); end;
  r := bnx.tax_file(_disc, cmd->'evidence_ref', cmd->>'doc_class', _p, _names, _y, cmd->>'jurisdiction', _iss, _inst, cmd->>'issuer_name',
                    _acc, cmd->>'amount', cmd->>'currency', _rev, _sup, a.member_id, 'app', false);
  perform bnx.audit(a, 'file_tax_document', jsonb_build_object('filings', jsonb_array_length(r->'filings'), 'doc_class', cmd->>'doc_class',
                                                               'state', r->>'state'), cmd, (r->>'ledger_version')::bigint);
  return bnx.idem_end(a, 'file_tax_document', cmd, r || jsonb_build_object('tax_document_id', r->'filings'->0->'tax_document_id'));
end $function$;

-- q_tax_documents: CRA group tax_package
CREATE OR REPLACE FUNCTION bnx.q_tax_documents(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; _p uuid; _y int; vis uuid[]; _partial boolean; warn text[] := '{}'; _docs jsonb;
        _set uuid[]; _cls text[]; _dc text;                                                             -- 9080
begin
  perform bnx.require(a, 0);
  perform bnx.cra_require('tax_package');                                                                             -- 9082
  v := bnx.rpt_version(q);
  begin _p := (q->>'taxpayer_party_id')::uuid; _y := (q->>'tax_year')::int;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id or tax_year'); end;
  _dc := q->>'doc_class';                                                                          -- 9080
  if _dc is not null and _dc !~ '^[A-Z0-9_]{1,40}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'doc_class'); end if;
  -- 9080 (BR-MEM-4): an AI connection reads only the taxpayers and document classes it was consented to; a named
  -- taxpayer or class outside the consent is refused, the rest of the index is narrowed and labelled CONSENT_SUBSET
  if a.channel = 'mcp' then
    _set := bnx.ai_taxpayer_set(a, _p);
    _cls := bnx.ai_subset_values(a, 'document_class');
    if _dc is not null and not _dc = any(_cls) then perform bnx.fail('SCOPE_NOT_CONSENTED', 'P0403', 'document_class'); end if;
    if _p is null or _dc is null then warn := array_append(warn, 'CONSENT_SUBSET'::text); end if;
  end if;                                                                                          -- 9080
  vis := array(select bnx.actor_visible_acs(a));
  _partial := exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
                       where acc.state = 'active' and not ac.id = any(vis));
  if _partial then warn := array_append(warn, 'PARTIAL_SCOPE'::text); end if;
  with d as (select x.* from bnx.tax_documents_at(v) x
              where (_p is null or x.taxpayer_party_id = _p) and (_y is null or x.tax_year = _y)
                and (_dc is null or x.doc_class = _dc)                                                -- 9080
                and (_set is null or x.taxpayer_party_id = any(_set))                                 -- 9080
                and (_cls is null or x.doc_class = any(_cls))                                         -- 9080
                -- a partial view: only filed documents tied to an account whose every account-currency it sees
                and (not _partial or (x.taxpayer_party_id is not null and x.tax_year is not null and x.account_id is not null
                      and not exists (select 1 from bnx.account_currency ac where ac.account_id = x.account_id and not ac.id = any(vis))))),
       r as (select d.*, bnx.tax_document_revision(d.id) revision, s.sha256, dc.original_name, dc.name_withheld
               from d left join bnx_doc.document_discovery dc on dc.id = d.discovery_id
               left join lateral (select * from bnx.doc_latest_scan(d.discovery_id)) s on d.discovery_id is not null)
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('tax_document_id', r.id, 'doc_class', r.doc_class,
           'state', case when r.taxpayer_party_id is null or r.tax_year is null then 'HELD_FOR_REVIEW' else 'FILED' end,
           'taxpayer_party_id', r.taxpayer_party_id, 'tax_year', r.tax_year, 'jurisdiction', r.jurisdiction, 'issued_on', r.issued_on,
           'issuer_institution_id', r.issuer_institution_id, 'account_id', r.account_id, 'amount', bnx.fin_money(r.amount, 4), 'currency', r.currency,
           'revision_of', r.revision_of, 'revision', r.revision, 'discovery_id', r.discovery_id,
           'issuer_name', r.issuer_name, 'hold_reason', r.hold_reason, 'recorded_via', r.recorded_via,                      -- 9074
           'printed_names', case when not _partial then to_jsonb(r.printed_names) end,                                     -- 9074
           'original_sha256', encode(r.sha256, 'hex'), 'original_name', case when not coalesce(r.name_withheld, false) then r.original_name end,
           'evidence_ref', r.evidence_ref))
           order by r.taxpayer_party_id nulls first, r.tax_year nulls first, r.doc_class, r.issued_on, r.recorded_version, r.id), '[]')
    into _docs from r;
  if exists (select 1 from jsonb_array_elements(_docs) e where e->>'state' = 'HELD_FOR_REVIEW') then
    warn := array_append(warn, 'HELD_FOR_REVIEW'::text); end if;
  return bnx.rpt_envelope(a, v, current_date, null, warn) || jsonb_build_object('report', 'BR-TAX-4/index', 'documents', _docs,
           'evidence_refs', '[]'::jsonb);
end $function$;

-- q_tax_cost_pools: CRA group cost_pools
CREATE OR REPLACE FUNCTION bnx.q_tax_cost_pools(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; pc text; pmu int; rule text; who uuid; ins_f uuid; vis uuid[];
        r record; k_party uuid; k_ins uuid; first boolean := true; warn text[] := '{}';
        units numeric; acb numeric; cost_unknown boolean; fx_missing boolean; inconsistent boolean; hidden boolean; shown boolean;
        rz_c numeric; rz_e numeric; pr_c numeric; pr_e numeric; consumed numeric; income numeric; gain_unknown boolean;
        accs uuid[]; evs jsonb; rate numeric; cu numeric; amt numeric; cons numeric; g numeric; frac numeric;
        pools jsonb := '[]'; outside jsonb := '[]'; val record; px numeric; mv numeric; vstat text; st text; pw text[];
        roc numeric; pool jsonb;                                                                                        -- 9072
        _set uuid[];                                                                                                    -- 9080
begin
  perform bnx.require(a, 0);
  perform bnx.cra_require('cost_pools');                                                                              -- 9082
  v := bnx.rpt_version(q);
  begin d := coalesce((q->>'as_of')::date, current_date); who := (q->>'taxpayer_party_id')::uuid; ins_f := (q->>'instrument_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of, taxpayer_party_id or instrument_id'); end;
  if a.channel = 'mcp' then                                                                          -- 9080 (BR-MEM-4)
    _set := bnx.ai_taxpayer_set(a, who);
    if who is null then warn := array_append(warn, 'CONSENT_SUBSET'::text); end if;
  end if;                                                                                            -- 9080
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
     where bnx.tax_regime_at(ev.account_id, ev.dt, v) = 'taxable' and (who is null or o.party_id = who) and (_set is null or o.party_id = any(_set))  -- 9080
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
end $function$;

-- cmd_record_tax_regime: CRA group cost_pools
CREATE OR REPLACE FUNCTION bnx.cmd_record_tax_regime(cred jsonb, cmd jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; acc uuid; d date; v bigint; nid uuid := gen_random_uuid();
begin
  perform bnx.require(a, 3);
  perform bnx.cra_require('cost_pools');                                                                              -- 9082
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
end $function$;

-- rpt_b17: CRA group tax_package
CREATE OR REPLACE FUNCTION bnx.rpt_b17(a bnx.actor, cred jsonb, p jsonb, sc uuid[], vis uuid[], v bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare ty int := (p->>'tax_year')::int; tp uuid := (p->>'taxpayer')::uuid; j text := coalesce(p->>'jurisdiction', 'CA');
        docs jsonb; lm jsonb; c jsonb; rows jsonb; miss jsonb; pkg jsonb;
begin
  perform bnx.cra_require('tax_package');                                                                        -- 9082
  docs := bnx.q_tax_documents(cred, jsonb_build_object('taxpayer_party_id', tp, 'tax_year', ty, 'ledger_version', v))->'documents';
  select coalesce(jsonb_agg(e order by e->>'doc_class', e->>'issued_on', e->>'tax_document_id'), '[]') into docs
    from jsonb_array_elements(docs) e
   where e->>'state' = 'FILED' and (e->>'jurisdiction' is null or e->>'jurisdiction' = j)
     and (e->>'account_id' is null or exists (select 1 from unnest(sc) x join bnx.account_currency ac on ac.id = x
                                               where ac.account_id = (e->>'account_id')::uuid));
  if j = 'CA' and (bnx.cra_features()->>'CRA.slips')::boolean then                                         -- 9082: slips hidden, none expected
    lm := (select coalesce(jsonb_agg(s), '[]') from jsonb_array_elements(
             bnx.rpt_call('bnx.q_rp16_tax_income', cred, jsonb_build_object('tax_year', ty, 'taxpayer_party_id', tp, 'ledger_version', v), sc)->'slips') s
            where s->>'status' = 'MISSING_EVIDENCE');
  end if;
  c := bnx.tax_package_content(tp, ty, j, v, lm);
  select coalesce(jsonb_agg(bnx.rpt_mfix(e, e->>'currency', array['amount'])
                            || jsonb_build_object('key', 'document|' || (e->>'tax_document_id'), 'row_kind', 'document',
           'drill', jsonb_build_object('documents', jsonb_build_array(e->>'tax_document_id')))), '[]') into rows from jsonb_array_elements(docs) e;
  select coalesce(jsonb_agg(e || jsonb_build_object('key', concat_ws('|', 'missing', e->>'basis', e->>'doc_class', e->>'issuer', e->>'account'),
           'row_kind', 'expected_missing') order by e->>'basis', e->>'doc_class', e->>'issuer', e->>'account'), '[]')
    into miss from jsonb_array_elements(coalesce(c->'missing', '[]')) e;
  select jsonb_build_object('tax_package_id', t.id, 'package_sha256', encode(t.package_sha256, 'hex'), 'recorded_version', t.recorded_version)
    into pkg from bnx.tax_package t where t.taxpayer_party_id = tp and t.tax_year = ty and t.jurisdiction = j and t.recorded_version <= v
   order by t.recorded_version desc limit 1;
  return jsonb_build_object('rows', rows || miss,
    'totals', jsonb_build_object('documents', jsonb_array_length(rows), 'expected_missing', jsonb_array_length(miss),
                'by_class', coalesce((select jsonb_object_agg(z.k, z.x) from (
                                select dc.k, jsonb_build_object('documents', sum(dc.n),
                                         'amounts', coalesce(jsonb_object_agg(dc.cur, bnx.rpt_m(dc.s, dc.cur)) filter (where dc.cur is not null and dc.s is not null), '{}')) x
                                  from (select e->>'doc_class' k, e->>'currency' cur, count(*) n, sum((e->>'amount')::numeric) s
                                          from jsonb_array_elements(rows) e group by 1, 2) dc group by dc.k) z), '{}')),
    'extras', jsonb_build_object('jurisdiction', j, 'tax_package', pkg, 'index_rows', jsonb_array_length(coalesce(c->'rows', '[]'))),
    'quality', '[]'::jsonb, 'flags', case when jsonb_array_length(miss) > 0 then '["EXPECTED_EVIDENCE_MISSING"]'::jsonb else '[]'::jsonb end
             || case when j = 'CA' and not (bnx.cra_features()->>'CRA.slips')::boolean then '["SLIPS_HIDDEN"]'::jsonb else '[]'::jsonb end,   -- 9082
    'basis', 'filed tax documents of the taxpayer and year (evidence for deductions, credits and carry-forwards, by document class; '
             || 'no tax rule is applied, BR-TAX-7), the slips expected but missing, and the latest tax package');
end $function$;

-- q_whoami: the module and CRA feature switches in force
CREATE OR REPLACE FUNCTION bnx.q_whoami(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); m record; idt record;                                                   -- 9056
begin
  perform bnx.require(a, 0);
  select * into m from bnx.member where id = a.member_id;
  select * into idt from bnx.instance_identity;                                                                          -- 9056
  return jsonb_build_object('member_id', m.id, 'display_name', m.display_name, 'role', m.role, 'channel', a.channel,
                            'connection_id', a.connection_id, 'scopes', to_jsonb(a.scopes), 'preference', m.preference,
                            'project_id', idt.project_id,                                                               -- 9056
                            'features', bnx.cra_features(),                                                             -- 9082
                            'data_class', (select value #>> '{}' from bnx.household_setting where key = 'data_class'));   -- 9056
end $function$;

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_create_tax_package(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_create_tax_package","description":"command create_tax_package","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"jurisdiction":{},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.tax_package"],"name":"pwa.create_tax_package","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/create_tax_package","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_file_tax_document(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_file_tax_document","description":"command file_tax_document","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"amount":{},"currency":{},"discovery_id":{"format":"uuid","type":"string"},"doc_class":{},"evidence_ref":{},"issued_on":{"format":"date","type":"string"},"issuer_institution_id":{"format":"uuid","type":"string"},"issuer_name":{},"jurisdiction":{},"printed_names":{"type":"array"},"revision_of":{"format":"uuid","type":"string"},"supersedes_id":{"format":"uuid","type":"string"},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.tax_package"],"name":"pwa.file_tax_document","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/file_tax_document","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_tax_regime(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_tax_regime","description":"command record_tax_regime","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"effective_from":{"format":"date","type":"string"},"evidence_kind":{},"evidence_ref":{},"regime":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.cost_pools"],"name":"pwa.record_tax_regime","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_tax_regime","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_tax_slip(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_tax_slip","description":"command record_tax_slip","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"amounts":{},"currency":{},"discovery_id":{"format":"uuid","type":"string"},"evidence_ref":{},"explained":{},"jurisdiction":{},"slip_type":{},"supersedes_slip_id":{"format":"uuid","type":"string"},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":["CRA","CRA.slips"],"name":"pwa.record_tax_slip","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_tax_slip","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_set_cra_features(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_cra_features","description":"The Owner turns CRA feature groups on or off: slips (Canadian slips and RP-16), tax_package (RP-17, filed tax documents and the tax package), cost_pools (ACB cost pools and registered-account regimes); off hides, deletes nothing (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"cost_pools":{"enum":[true,false,"true","false"],"type":["boolean","string"]},"slips":{"enum":[true,false,"true","false"],"type":["boolean","string"]},"tax_package":{"enum":[true,false,"true","false"],"type":["boolean","string"]}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_cra_features","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_cra_features","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_rp16_tax_income(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_rp16_tax_income","description":"query rp16_tax_income","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"reporting_currency":{},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":["CRA","CRA.slips"],"name":"fin.reports.tax_income","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/rp16_tax_income","risk_class":"RC-READ","scopes":["tax.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_tax_cost_pools(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_tax_cost_pools","description":"query tax_cost_pools","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"instrument_id":{"format":"uuid","type":"string"},"pool_currency":{},"rule":{},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":["CRA","CRA.cost_pools"],"name":"fin.investments.tax_cost_pools","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/tax_cost_pools","risk_class":"RC-READ","scopes":["tax.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_tax_documents(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_tax_documents","description":"query tax_documents","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"doc_class":{},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":["CRA","CRA.tax_package"],"name":"fin.tax.documents","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/tax_documents","risk_class":"RC-READ","scopes":["tax.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_tax_package(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_tax_package","description":"query tax_package","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"package_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":["CRA","CRA.tax_package"],"name":"pwa.tax_package","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/tax_package","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_whoami(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_whoami","description":"Who this connection acts for: member, role and consented scopes, and which Balnexa instance it is (project_id; data_class synthetic or real).","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":true,"read":true},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.whoami","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"channel":{"type":"string"},"connection_id":{"description":"The AI connection, for an AI host","type":["string","null"]},"data_class":{"description":"synthetic (test data only), owner_test or real (the household's real data)","type":["string","null"]},"display_name":{"type":["string","null"]},"features":{"description":"Module flags and CRA feature groups in force in this instance (Canada, International, CRA, CRA.slips, CRA.tax_package, CRA.cost_pools; true or false); a tool whose module_flags include one that is false is not listed and is refused SCOPE_DISABLED","type":"object"},"member_id":{"format":"uuid","type":"string"},"preference":{"type":["object","null"]},"project_id":{"description":"The Balnexa instance (household project) this connection belongs to","type":["string","null"]},"role":{"type":"string"},"scopes":{"items":{"type":"string"},"type":["array","null"]}},"required":["member_id","role","channel","scopes"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/whoami","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
