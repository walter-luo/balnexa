-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9080_v2_ai_consent_subsets.sql -- BR V2.1 WP10: AI consent subsets (BR-MEM-4; AT-BR-S15 "deny unconsented currency,
-- class and taxpayer"). docs/v2/WP10_Federation_Modules.md.
--   Since 9009 a consent records three subsets (ai_connection_subset: account_currency, taxpayer, document_class), but only
--   the account-currency subset was enforced; the taxpayer and document-class subsets were recorded and never read, and
--   the tax tools answered any finance.read connection for every taxpayer.
--   NEW    bnx.ai_subset_values(actor, kind): the consented values of one subset of the actor's AI connection (null for the
--          app: a member is bound by grants, not by a consent).
--   NEW    bnx.ai_taxpayer_set(actor, taxpayer): an AI connection needs tax.read; a named taxpayer outside the taxpayer
--          subset is refused (SCOPE_NOT_CONSENTED); otherwise the consented taxpayers.
--   MODIFY q_rp16_tax_income (9072), q_tax_cost_pools (9072), q_tax_documents (9074): for an AI connection, scope tax.read
--          (was finance.read) and answers narrowed to the consented taxpayers, labelled CONSENT_SUBSET when not asked for one
--          taxpayer; q_tax_documents also narrowed to the consented document classes and takes an optional doc_class (a
--          class outside the consent is refused). The account-currency subset still applies as before (PARTIAL_SCOPE).
--          These three no longer need an account-currency subset: a tax.read consent may name taxpayers only.
--   MODIFY q_report (9076): RP-16 and RP-17 for an AI connection need tax.read and a consented taxpayer; RP-17 document rows
--          of classes outside the consent are left out (partial_view reason CONSENT_SUBSET).
--   MODIFY q_report_drill (9076): an AI connection drills only into tax documents of consented taxpayers and classes.
--   MODIFY cmd_approve_ai_connection (9057): taxpayer_ids must be persons of the household and need tax.read; document
--          classes are class codes; both are audited.
--   NEW    q_consent_choices (tier 2, app only): the persons and tax document classes the consent screen offers.
--   The app channel is unchanged.
-- Expand-only.
set role bnx_definer;

create function bnx.ai_subset_values(a bnx.actor, p_kind text) returns text[]
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  -- the taxpayer subset counts only with tax.read, the document-class subset only with tax.read or documents.read
  select case when a.channel = 'mcp' then coalesce((
    select array_agg(s.value order by s.value) from bnx.ai_connection_subset s join bnx.ai_connection c on c.id = s.connection_id
     where s.connection_id = a.connection_id and s.kind = p_kind and not c.legacy
       and (s.kind <> 'taxpayer' or 'tax.read' = any(c.scopes))
       and (s.kind <> 'document_class' or c.scopes && array['tax.read', 'documents.read'])), '{}') end
$$;

create function bnx.ai_taxpayer_set(a bnx.actor, p_taxpayer uuid) returns uuid[]
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare c record; s uuid[];
begin
  if a.channel is distinct from 'mcp' then return null; end if;
  select * into c from bnx.ai_connection where id = a.connection_id;
  if c.id is null or c.legacy or not ('tax.read' = any(c.scopes)) then perform bnx.fail('SCOPE_NOT_CONSENTED', 'P0403', 'tax.read'); end if;
  s := array(select x::uuid from unnest(bnx.ai_subset_values(a, 'taxpayer')) x
              where x ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  if p_taxpayer is not null and not p_taxpayer = any(s) then perform bnx.fail('SCOPE_NOT_CONSENTED', 'P0403', 'taxpayer'); end if;
  return s;
end $$;

create or replace function bnx.cmd_approve_ai_connection(cred jsonb, cmd jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); c uuid := gen_random_uuid(); code text := bnx.new_secret();
        acs uuid[]; scopes text[]; cl record; tp text[]; dc text[];
begin
  perform bnx.require(a, 2);
  select * into cl from bnx.oauth_client where client_id = cmd->>'client_id';
  if not found or not (coalesce(cmd->>'redirect_uri', '') = any(cl.redirect_uris)) then perform bnx.fail('INVALID_CLIENT', 'P0422'); end if;
  if coalesce(cmd->>'code_challenge','') !~ '^[A-Za-z0-9_-]{43}$' then perform bnx.fail('PKCE_REQUIRED', 'P0422'); end if;
  select coalesce(array_agg(x::uuid), '{}') into acs from jsonb_array_elements_text(coalesce(cmd->'account_currency_ids','[]')) x;
  select coalesce(array_agg(distinct x), '{}') into scopes from jsonb_array_elements_text(coalesce(cmd->'scopes','[]')) x;
  if cardinality(scopes) = 0 or scopes = array['offline_access'] then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'scopes'); end if;
  if scopes && array['read','propose'] then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'legacy scopes read/propose are not granted to new consents'); end if;
  if not (scopes <@ array['finance.read','finance.draft','documents.read','documents.propose','tax.read','tax.propose','reports.read',
                          'handoff.read','handoff.prepare','alerts.summary.read','offline_access','review.write']) then        -- 9055
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'unknown scope'); end if;
  -- 9057: review.write may be combined with finance.draft (one connection per AI host, the member chooses the role per
  --       conversation); independence stays in cmd_review_record: the connection that prepared a draft never reviews it.
  if scopes && array['finance.read','finance.draft','reports.read','review.write'] and cardinality(acs) = 0 then          -- 9055
    perform bnx.fail('SUBSET_REQUIRED', 'P0422', 'account_currency_ids'); end if;
  select coalesce(array_agg(x), '{}') into tp from jsonb_array_elements_text(coalesce(cmd->'taxpayer_ids','[]')) x;
  select coalesce(array_agg(x), '{}') into dc from jsonb_array_elements_text(coalesce(cmd->'document_classes','[]')) x;
  if 'tax.read' = any(scopes) and cardinality(tp) = 0 then perform bnx.fail('SUBSET_REQUIRED', 'P0422', 'taxpayer_ids'); end if;
  -- 9080 (BR-MEM-4): a taxpayer is a person of this household; a document class is a class code
  if exists (select 1 from unnest(tp) x where x !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                                          or not exists (select 1 from bnx.party p where p.id = x::uuid and p.kind = 'person')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_ids'); end if;
  if exists (select 1 from unnest(dc) x where x !~ '^[A-Za-z0-9_]{1,40}$') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'document_classes'); end if;
  if cardinality(tp) > 0 and not 'tax.read' = any(scopes) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_ids need tax.read'); end if;
  if 'documents.read' = any(scopes) and cardinality(dc) = 0 then perform bnx.fail('SUBSET_REQUIRED', 'P0422', 'document_classes'); end if;
  if exists (select 1 from unnest(acs) x where x not in (select bnx.actor_visible_acs(a))) then
    perform bnx.fail('NOT_VISIBLE', 'P0403');
  end if;
  insert into bnx.ai_connection(id, member_id, client_id, scopes, account_currency_ids, resource, host_profile)
  values (c, a.member_id, cl.client_id, scopes, acs, cmd->>'resource', cl.host_profile);
  insert into bnx.ai_connection_subset(connection_id, kind, value)
  select c, 'account_currency', x::text from unnest(acs) x
  union all select c, 'taxpayer', x from unnest(tp) x
  union all select c, 'document_class', x from unnest(dc) x;
  insert into bnx.oauth_code values (bnx.h(code), c, cmd->>'code_challenge', cmd->>'redirect_uri', now() + interval '2 minutes', null);
  perform bnx.audit(a, 'approve_ai_connection', jsonb_build_object('connection_id', c, 'client_id', cl.client_id,
          'scopes', scopes, 'account_currency_ids', acs, 'taxpayer_ids', tp, 'document_classes', dc), cmd, null);   -- 9080
  return jsonb_build_object('code', code, 'connection_id', c);
end $function$;

create or replace function bnx.q_rp16_tax_income(cred jsonb, q jsonb)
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

create or replace function bnx.q_tax_cost_pools(cred jsonb, q jsonb)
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

create or replace function bnx.q_tax_documents(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; _p uuid; _y int; vis uuid[]; _partial boolean; warn text[] := '{}'; _docs jsonb;
        _set uuid[]; _cls text[]; _dc text;                                                             -- 9080
begin
  perform bnx.require(a, 0);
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

create or replace function bnx.q_report(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; code text := q->>'report_code'; def bnx.report_definition; kind text;
        d date; d0 date; d1 date; cmp text; rc text; lang text; md text; basis text; txt text; lim int; ty int; tp uuid; cat uuid;
        types jsonb; f jsonb; p jsonb; stf text; vis uuid[]; mvis uuid[]; sc uuid[]; acs uuid[]; b jsonb; na text[] := '{}'; flags text[] := '{}';
        gaps jsonb; unres jsonb; excl jsonb; pv text[] := '{}'; qual jsonb; title text; k text; applies text[];
        nb int;                                                                                          -- 9080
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
    if a.channel = 'mcp' then perform bnx.ai_taxpayer_set(a, tp); end if;                         -- 9080 (BR-MEM-4)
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
  -- 9080 (BR-MEM-4): an AI connection sees the RP-17 documents of the classes it was consented to
  if code = 'RP-17' and a.channel = 'mcp' then
    nb := jsonb_array_length(coalesce(b->'rows', '[]'));
    b := jsonb_set(b, '{rows}', coalesce((select jsonb_agg(x.r order by x.o) from jsonb_array_elements(coalesce(b->'rows', '[]')) with ordinality x(r, o)
                                          where x.r->>'row_kind' <> 'document' or x.r->>'doc_class' = any(bnx.ai_subset_values(a, 'document_class'))), '[]'));
    if jsonb_array_length(b->'rows') < nb then pv := array_append(pv, 'CONSENT_SUBSET'); end if;
  end if;                                                                                          -- 9080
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
end $function$;

create or replace function bnx.q_report_drill(cred jsonb, q jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; lang text; f jsonb; vis uuid[]; sc uuid[]; dr jsonb := q->'drill';
        js uuid[]; jout jsonb; sout jsonb; dout jsonb; sums jsonb; n int; partial boolean;
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  f := bnx.rpt_filters(q);
  begin
    perform (q->>'ledger_version')::bigint, (q->>'holder_party_id')::uuid, (q->>'taxpayer_party_id')::uuid, (q->>'institution_id')::uuid,
            q->>'currency', q->>'jurisdiction', (select count(*) from jsonb_array_elements_text(q->'account_ids'));
    d := coalesce((q->>'as_of')::date, (q->>'date_to')::date, current_date); lang := coalesce(q->>'lang', 'en');
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'parameters'); end;
  if lang not in ('en', 'zh-Hans') or jsonb_typeof(dr) is distinct from 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drill'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  sc := bnx.rpt_scope(vis, f, d, v);
  begin
    js := array(select distinct s.j from (
            select x::uuid j from jsonb_array_elements_text(case when jsonb_typeof(dr->'journals') = 'array' then dr->'journals' else '[]' end) x
            union all
            select jl.journal_id from bnx.visible_at(v) z join bnx.journal_line jl on jl.journal_id = z.journal_id
              join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(sc)
             where jsonb_typeof(dr->'acs') = 'array' and ac.id::text in (select jsonb_array_elements_text(dr->'acs'))
               and bnx.effective_posting_date(z.journal_id, v) between coalesce((dr->>'from')::date, '-infinity'::date)
                                                                  and coalesce((dr->>'to')::date, 'infinity'::date)
            union all
            select cj from jsonb_array_elements_text(case when jsonb_typeof(dr->'items') = 'array' then dr->'items' else '[]' end) it
              join bnx.clearing_item c on c.id = it::uuid and c.account_currency_id = any(sc)
              cross join lateral bnx.clearing_item_journals(c.id) cj) s);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drill'); end;
  -- a journal visible at the version that moves an account-currency in scope (or Unresolved Funds of one)
  js := array(select j from unnest(js) j
               where exists (select 1 from bnx.visible_at(v) z where z.journal_id = j)
                 and (exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                               where jl.journal_id = j and ac.id = any(sc))
                      or exists (select 1 from bnx.journal_line jl join bnx.clearing_item c on c.id = jl.clearing_item_id
                                  where jl.journal_id = j and c.account_currency_id = any(sc))));
  n := cardinality(js);
  select coalesce(jsonb_agg(bnx.rpt_journal_row(z.j, vis, lang, v) order by z.pd, z.no, z.j), '[]') into jout
    from (select j, bnx.effective_posting_date(j, v) pd, je.entry_no no from unnest(js) j join bnx.journal_entry je on je.id = j
           order by 2, 3, 1 limit 1000) z;
  select coalesce(jsonb_object_agg(z.cur, bnx.rpt_m(z.s, z.cur)), '{}') into sums
    from (select jl.currency cur, sum(jl.amount) s from unnest(js) j join bnx.journal_line jl on jl.journal_id = j
            join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id and ac.id = any(sc) group by 1) z;
  begin
    select coalesce(jsonb_agg(jsonb_build_object('statement_id', s.statement_id, 'document_id', s.document_id,
             'account_currency_id', s.account_currency_id, 'currency', s.currency, 'period_start', s.period_start, 'period_end', s.period_end,
             'opening_balance', bnx.rpt_m(s.opening_balance, s.currency), 'closing_balance', bnx.rpt_m(s.closing_balance, s.currency),
             'sign_convention', s.sign_convention, 'final', s.final) order by s.account_currency_id, s.period_start, s.statement_id), '[]')
      into sout from bnx.statement_period_at(v) s
     where s.account_currency_id = any(sc)
       and s.statement_id in (select x::uuid from jsonb_array_elements_text(case when jsonb_typeof(dr->'statements') = 'array' then dr->'statements' else '[]' end) x);
    partial := exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
                        where acc.state = 'active' and ac.id in (select bnx.pol_enabled_acs()) and not ac.id = any(vis));
    select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('tax_document_id', t.id, 'doc_class', t.doc_class, 'tax_year', t.tax_year,
             'jurisdiction', t.jurisdiction, 'issued_on', t.issued_on, 'account_id', t.account_id, 'issuer_name', t.issuer_name,
             'amount', bnx.rpt_m(t.amount, t.currency), 'currency', t.currency, 'evidence_ref', t.evidence_ref)) order by t.doc_class, t.issued_on, t.id), '[]')
      into dout from bnx.tax_documents_at(v) t
     where t.id in (select x::uuid from jsonb_array_elements_text(case when jsonb_typeof(dr->'documents') = 'array' then dr->'documents' else '[]' end) x)
       and case when t.account_id is not null then exists (select 1 from unnest(sc) x join bnx.account_currency ac on ac.id = x where ac.account_id = t.account_id)
                else not partial end
       -- 9080 (BR-MEM-4): an AI connection drills only into documents of consented taxpayers and classes
       and (a.channel is distinct from 'mcp' or (t.taxpayer_party_id::text = any(bnx.ai_subset_values(a, 'taxpayer'))
                                                and t.doc_class = any(bnx.ai_subset_values(a, 'document_class'))));
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drill'); end;
  return bnx.rpt_envelope(a, v, d, null, case when n > 1000 then array['LIMIT_REACHED'] else '{}' end) || jsonb_build_object(
    'report', 'RP-drill/1', 'lang', lang, 'drill', dr, 'filters_applied', f, 'journals', jout, 'journal_count', n,
    'sum_by_currency', sums, 'statements', sout, 'documents', dout, 'evidence_refs', '[]'::jsonb);
end $function$;

-- the choices the consent screen offers with tax.read: the household's persons and the tax document classes on file
create function bnx.q_consent_choices(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  perform bnx.require(a, 2);
  return jsonb_build_object(
    'taxpayers', (select coalesce(jsonb_agg(jsonb_build_object('party_id', p.id, 'display_name', p.display_name) order by p.display_name, p.id), '[]')
                    from bnx.party p where p.kind = 'person'),
    'document_classes', (select coalesce(jsonb_agg(x.doc_class order by x.doc_class), '[]')
                           from (select distinct t.doc_class from bnx.tax_document t) x));
end $$;

update bnx.function_scope set scope = 'tax.read', needs_ac_subset = false                                   -- 9080: tax.read + taxpayer subset
 where function_name in ('q_rp16_tax_income', 'q_tax_cost_pools', 'q_tax_documents');
insert into bnx.function_scope values ('q_consent_choices', null, false, false, false, 'app only (tier 2)');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.q_consent_choices(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_consent_choices","description":"The choices the AI-host consent screen offers with tax.read: the household's persons (taxpayers) and the tax document classes on file (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.consent_choices","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/consent_choices","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_rp16_tax_income(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_rp16_tax_income","description":"query rp16_tax_income","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"reporting_currency":{},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.tax_income","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/rp16_tax_income","risk_class":"RC-READ","scopes":["tax.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_tax_cost_pools(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_tax_cost_pools","description":"query tax_cost_pools","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"},"instrument_id":{"format":"uuid","type":"string"},"pool_currency":{},"rule":{},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.investments.tax_cost_pools","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/tax_cost_pools","risk_class":"RC-READ","scopes":["tax.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_tax_documents(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_tax_documents","description":"query tax_documents","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"doc_class":{},"tax_year":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"taxpayer_party_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.tax.documents","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/tax_documents","risk_class":"RC-READ","scopes":["tax.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
