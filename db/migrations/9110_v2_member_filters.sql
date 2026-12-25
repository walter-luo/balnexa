-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9110_v2_member_filters.sql -- CR-FAM: what a member who is not the Owner may read and change (BR V2.3, BR-MEM-1)
-- Until now the household had one operator, and several functions answered every member alike. Before a member can be defined, each
-- function that a member can call is limited: account data by the account grants (unchanged), personal data by the person.
-- The Owner's answers do not change. Design: docs/v2/CR_FAM_Family_Members_Plan.md, task 1; the list of every function a member can
-- call, with its class, is tests/br/member_functions.json.
-- NEW actor_limited, actor_own_persons, actor_persons, person_shown, tax_limited, tax_account_own
-- MODIFY (create or replace; changed lines are marked 9110)
--   ai_taxpayer_set, ai_subset_values, ai_tax_all, q_rp16_tax_income, rpt_rp16_income_v2, q_tax_cost_pools, q_report,
--   q_tax_documents, q_tax_package, q_report_drill, q_citation_check, q_consent_choices, cmd_approve_ai_connection,
--   q_transaction_taxpayer, cmd_set_transaction_taxpayer, q_account_proposals, cmd_resolve_account_proposal,
--   cmd_propose_account, cmd_propose_account_from_statement, q_ai_sessions, cmd_ai_session_start, q_oplog_lines,
--   cmd_record_runtime_instructions, cmd_rollback_runtime_instructions, q_skill_copies, q_fx_valuation_runs,
--   q_clean_start_status, q_intake_coverage, q_intake_exceptions, q_notifications, cmd_notification_read,
--   cmd_create_category, cmd_set_category_tax_tag, cmd_record_fx_quote, cmd_post_transaction, cmd_onboarding_add_file,
--   plan_approve, cmd_approve_plan, cmd_approve_plan_set

set role bnx_definer;

-- ---------------------------------------------------------------------------------------------------- who is asking
-- everybody but the Owner reads and changes personal data (tax, proposals, sessions, notices) of their own only; the role admin
-- keeps the functions of tier 3, not the view of other people's data
create or replace function bnx.actor_limited(a bnx.actor) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce((select m.role <> 'owner' from bnx.member m where m.id = a.member_id), true) $$;

create or replace function bnx.actor_own_persons(a bnx.actor) returns setof uuid
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select p.id from bnx.party p where p.member_id = a.member_id and p.kind = 'person' $$;

-- the persons a member may be shown by name: themselves, those they entered, and the owners of the accounts they see
create or replace function bnx.actor_persons(a bnx.actor) returns setof uuid
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select p.id from bnx.party p
   where p.kind = 'person'
     and (not bnx.actor_limited(a) or p.member_id = a.member_id or p.created_by = a.member_id
          or exists (select 1 from bnx.account_ownership_event e join bnx.account_currency ac on ac.account_id = e.account_id
                      where e.party_id = p.id and ac.id in (select bnx.actor_visible_acs(a)))) $$;

create or replace function bnx.person_shown(a bnx.actor, p_party uuid) returns uuid
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select p_party where not bnx.actor_limited(a) or p_party in (select bnx.actor_persons(a)) $$;

-- a reader of tax data who does not read every person's: an AI connection (its consent) and every member but the Owner
create or replace function bnx.tax_limited(a bnx.actor) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select a.channel is not distinct from 'mcp' or bnx.actor_limited(a) $$;

-- may a member's slip be compared with the whole income of the account? Yes when every recorded owner of the year is one of
-- p_persons: the tax allocation where one is recorded, the legal owner otherwise. Nothing here depends on another person's slip
create or replace function bnx.tax_account_own(p_account uuid, p_year int, p_persons uuid[], p_v bigint) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with d as (select make_date(p_year, 1, 1) dt
             union select e.effective_from from bnx.account_ownership_event e
                    where e.account_id = p_account and e.recorded_version <= p_v
                      and e.effective_from between make_date(p_year, 1, 1) and make_date(p_year, 12, 31)),
       w as (select d.dt, o.party_id, o.kind from d cross join lateral bnx.ownership_at(p_account, d.dt, p_v) o
              where o.kind in ('tax_allocation', 'legal_owner')),
       u as (select w.party_id from w
              where w.kind = 'tax_allocation' or not exists (select 1 from w t where t.dt = w.dt and t.kind = 'tax_allocation'))
  select coalesce((select bool_and(u.party_id = any(p_persons)) from u), false) $$;

-- ---------------------------------------------------------------------------------------------------- tax data

create or replace function bnx.ai_taxpayer_set(a bnx.actor, p_taxpayer uuid) returns uuid[] language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare c record; s uuid[];
begin
  if a.channel is distinct from 'mcp' then
    if not bnx.actor_limited(a) then return null; end if;                                              -- 9110: the Owner in the app
    s := array(select bnx.actor_own_persons(a));                                                       -- 9110
    if p_taxpayer is not null and not p_taxpayer = any(s) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;  -- 9110
    return s;                                                                                          -- 9110
  end if;
  select * into c from bnx.ai_connection where id = a.connection_id;
  if c.id is null or c.legacy or not ('tax.read' = any(c.scopes)) then perform bnx.fail('SCOPE_NOT_CONSENTED', 'P0403', 'tax.read'); end if;
  s := array(select x::uuid from unnest(bnx.ai_subset_values(a, 'taxpayer')) x
              where x ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  if p_taxpayer is not null and not p_taxpayer = any(s) then perform bnx.fail('SCOPE_NOT_CONSENTED', 'P0403', 'taxpayer'); end if;
  return s;
end $$;

create or replace function bnx.ai_subset_values(a bnx.actor, p_kind text) returns text[] language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  -- the taxpayer subset counts only with tax.read, the document-class subset only with tax.read or documents.read
  select case when a.channel = 'mcp' then coalesce((
    select array_agg(s.value order by s.value) from bnx.ai_connection_subset s join bnx.ai_connection c on c.id = s.connection_id
     where s.connection_id = a.connection_id and s.kind = p_kind and not c.legacy
       and (s.kind <> 'taxpayer' or not bnx.actor_limited(a)                                                       -- 9110
            or exists (select 1 from bnx.actor_own_persons(a) x where x::text = s.value))                          -- 9110
       and (s.kind <> 'taxpayer' or 'tax.read' = any(c.scopes))
       and (s.kind <> 'document_class' or c.scopes && array['tax.read', 'documents.read'])), '{}') end $$;

create or replace function bnx.ai_tax_all(a bnx.actor) returns boolean language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select not bnx.actor_limited(a) and (a.channel is distinct from 'mcp'                                            -- 9110
      or not exists (select 1 from bnx.party p where p.kind = 'person' and not p.id::text = any(coalesce(bnx.ai_subset_values(a, 'taxpayer'), '{}'))))
$$;

create or replace function bnx.q_rp16_tax_income(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; _y int; _d0 date; _d1 date; _rc text; _rmu int; _who uuid; vis uuid[];
        warn text[] := '{}'; _items jsonb; _slips jsonb := '[]'; s record; _chars text[]; _c text; _l numeric; _sl numeric;
        _diff jsonb; _unexpl boolean; _st text; _regime text; _out jsonb;
        _set uuid[];                                                                                    -- 9080
        _led jsonb; _peers jsonb; _sub boolean; _gross numeric; _forms jsonb; _over boolean; _ov boolean;                  -- 9094
        _cmp boolean;                                                                                                    -- 9110
begin
  perform bnx.require(a, 0);
  perform bnx.cra_require('slips');                                                                                   -- 9082
  v := bnx.rpt_version(q);
  begin _y := (q->>'tax_year')::int; _who := (q->>'taxpayer_party_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year or taxpayer_party_id'); end;
  if _y is null or _y < 1990 or _y > 2100 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_year'); end if;
  -- 9080 (BR-MEM-4): an AI connection reads the taxpayers it was consented to, a named one only if consented
  _set := case when _who is not null then array[_who] end;                                       -- 9080
  if bnx.tax_limited(a) then                                                                       -- 9080, 9110
    _set := bnx.ai_taxpayer_set(a, _who);                                                          -- 9080
    if _who is not null then _set := array[_who]; end if;                                          -- 9094: the named one only, as in the app
  end if;                                                                                          -- 9080
  -- 9094: a connection that is not consented to every person: nothing in the reply may depend on a slip in another name
  _sub := not bnx.ai_tax_all(a);
  if a.channel = 'mcp' and (_sub or _who is null) then warn := array_append(warn, 'CONSENT_SUBSET'::text); end if;
  _rc := coalesce(q->>'reporting_currency', 'CAD');
  select minor_units into _rmu from bnx.currency where code = _rc;
  if _rmu is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  _d0 := make_date(_y, 1, 1); _d1 := make_date(_y, 12, 31);
  vis := array(select bnx.actor_visible_acs(a));
  if (_sub and a.channel <> 'mcp')                                                                                     -- 9110
     or exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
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
       -- 9094 (BR-TAX-2): the slips of the account and year decide whose taxable income it is, per currency and character. When
       -- several persons' slip amounts decide and the reader does not see every journal of the account, nothing is decided.
       own as materialized (
         select g.account_id, g.cur, g.ch,
                case when coalesce((o.x->>'by_amount')::boolean, false)
                          and exists (select 1 from bnx.visible_at(v) x where bnx.effective_posting_date(x.journal_id, v) between _d0 and _d1
                                         and exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                                                      where jl.journal_id = x.journal_id and ac.account_id = g.account_id)
                                         and not bnx.rpt_journal_visible(a, x.journal_id))
                     then jsonb_build_object('reason', 'SLIP_PARTIAL_SCOPE', 'named', o.x->'named') else o.x end x
           from (select account_id, cur, ch, sum(amt) amt from cls where bucket = 'taxable' group by 1, 2, 3) g
           cross join lateral (select bnx.tax_slip_owners(g.account_id, _y, g.cur, g.ch, g.amt, v) x) o),
       cl2 as (select cls.*, coalesce(own.x->>'basis', case when own.x is null then 'RECORDED_SHARE' end) basis, own.x->>'reason' why, own.x->'owners' owners,
                      (own.x->>'total')::numeric total, own.x->'named' named
                 from cls left join own on cls.bucket = 'taxable' and own.account_id = cls.account_id and own.cur = cls.cur and own.ch = cls.ch),
       r as (select cls.bucket, cls.jid, cls.dt, cls.acid, cls.account_id, cls.ch, cls.cur, (o->>'party_id')::uuid party_id,
                    cls.amt * (o->>'w')::numeric / cls.total amt, cls.wh * (o->>'w')::numeric / cls.total wh, cls.src, cls.src_id, cls.basis, cls.named
               from cl2 cls cross join lateral jsonb_array_elements(cls.owners) o
              where cls.bucket = 'taxable' and (o->>'w')::numeric > 0
             union all
             select 'unresolved:' || cls.why, cls.jid, cls.dt, cls.acid, cls.account_id, cls.ch, cls.cur, null, cls.amt, cls.wh, cls.src, cls.src_id,
                    null, cls.named from cl2 cls where cls.why is not null
             union all                                                                             -- 9094 end; RECORDED_SHARE as before
             select cls.bucket, cls.jid, cls.dt, cls.acid, cls.account_id, cls.ch, cls.cur, o.party_id, cls.amt * o.share / 100 amt,
                    cls.wh * o.share / 100 wh, cls.src, cls.src_id, cls.basis, null
               from cl2 cls join lateral (select ow.party_id, ow.share from bnx.ownership_at(cls.account_id, cls.dt, v) ow
                                       where ow.kind = 'tax_allocation') o on true
              where cls.bucket in ('taxable','roc') and cls.basis = 'RECORDED_SHARE'
             union all
             select case when cls.alloc is null then 'unresolved:TAX_ALLOCATION_UNKNOWN' else 'unresolved:UNALLOCATED_SHARE' end, cls.jid, cls.dt,
                    cls.acid, cls.account_id, cls.ch, cls.cur, null, cls.amt * (100 - coalesce(cls.alloc, 0)) / 100,
                    cls.wh * (100 - coalesce(cls.alloc, 0)) / 100, cls.src, cls.src_id, null, null
               from cl2 cls where cls.bucket in ('taxable','roc') and cls.basis = 'RECORDED_SHARE' and coalesce(cls.alloc, 0) < 100
             union all
             select cls.bucket, cls.jid, cls.dt, cls.acid, cls.account_id, cls.ch, cls.cur, null, cls.amt, cls.wh, cls.src, cls.src_id, null, null
               from cls where cls.bucket not in ('taxable','roc')),
       -- 9094: for such a connection, per account, currency and character: its persons' own part, and the rest in one neutral line
       -- when the account concerns them (own income, a recorded tax share of theirs or of nobody at a date, a slip that names them)
       sb as (select c.*, coalesce((select sum(r.amt) from r where r.bucket = 'taxable' and r.src = c.src and r.src_id = c.src_id
                                       and r.ch = c.ch and r.party_id = any(_set)), 0) mine
                from cls c where _sub and c.bucket = 'taxable'),
       sg as (select account_id, cur, ch from sb group by 1, 2, 3
              having sum(amt) > sum(mine)
                 and (sum(mine) > 0
                      or bool_or(exists (select 1 from bnx.ownership_at(sb.account_id, sb.dt, v) ow where ow.kind = 'tax_allocation' and ow.party_id = any(_set))
                                 or not exists (select 1 from bnx.ownership_at(sb.account_id, sb.dt, v) ow where ow.kind = 'tax_allocation'))
                      or exists (select 1 from bnx.tax_slips_at(_y, v) x where x.account_id = sb.account_id and x.named && _set))),
       r2 as (select r.* from r where not _sub or not (r.bucket like 'unresolved:%' and r.ch <> 'return_of_capital')
              union all
              select 'unresolved:OUTSIDE_CONSENT', sb.jid, sb.dt, sb.acid, sb.account_id, sb.ch, sb.cur, null, sb.amt - sb.mine, 0, sb.src, sb.src_id, null, null
                from sb join sg on sg.account_id = sb.account_id and sg.cur = sb.cur and sg.ch = sb.ch)
  select coalesce(jsonb_agg(jsonb_build_object('bucket', r.bucket, 'jid', r.jid, 'dt', r.dt, 'acid', r.acid, 'account_id', r.account_id,
                  'ch', r.ch, 'cur', r.cur, 'party_id', r.party_id, 'amt', r.amt, 'wh', r.wh, 'src', r.src, 'src_id', r.src_id,
                  'basis', case when not _sub then r.basis end,                                                      -- 9094
                  'rate', f.x->>'rate', 'rq', f.x->>'quality',
                  'conv', bnx.fx_convert(r.amt, (f.x->>'rate')::numeric, _rc), 'conv_wh', bnx.fx_convert(r.wh, (f.x->>'rate')::numeric, _rc))), '[]'),
         -- 9094: the account's own income of the year, whoever it belongs to: what a slip is compared with
         (select coalesce(jsonb_agg(jsonb_build_object('account_id', l.account_id, 'cur', l.cur, 'ch', l.ch, 'amt', l.amt, 'wh', l.wh)), '[]')
            from (select account_id, cur, case when bucket = 'roc' then 'return_of_capital' else ch end ch, sum(amt) amt,
                         sum(case when bucket = 'taxable' then wh else 0 end) wh
                    from cls where bucket in ('taxable','roc') group by 1, 2, 3) l)
    into _items, _led
    from r2 r cross join lateral (select bnx.fx_basis_at(r.cur, _rc, r.dt, v, 'tax') x) f             -- 9094: r2
   where _set is null or r.party_id = any(_set) or r.bucket = 'unresolved:OUTSIDE_CONSENT'          -- 9080, 9094
      or (r.party_id is null and r.named is not null                                              -- 9094
          and exists (select 1 from jsonb_array_elements_text(r.named) n where n::uuid = any(_set)))  -- 9094
      or (r.party_id is null and r.named is null and (r.account_id is null                        -- 9094
          or exists (select 1 from bnx.ownership_at(r.account_id, r.dt, v) ow where ow.kind = 'tax_allocation' and ow.party_id = any(_set))  -- 9080
          or not exists (select 1 from bnx.ownership_at(r.account_id, r.dt, v) ow where ow.kind = 'tax_allocation')));

  if exists (select 1 from jsonb_array_elements(_items) e where e->>'rate' is null and e->>'bucket' = 'taxable') then
    warn := array_append(warn, 'FX_MISSING'::text); end if;
  if exists (select 1 from jsonb_array_elements(_items) e where e->>'bucket' like 'review:%') then warn := array_append(warn, 'REVIEW_REQUIRED'::text); end if;
  if exists (select 1 from jsonb_array_elements(_items) e where e->>'bucket' like 'unresolved:%' and e->>'bucket' <> 'unresolved:OUTSIDE_CONSENT') then
    warn := array_append(warn, 'ATTRIBUTION_UNRESOLVED'::text); end if;
  if exists (select 1 from jsonb_array_elements(_items) e where e->>'bucket' = 'unresolved:OUTSIDE_CONSENT') then
    warn := array_append(warn, 'INCOME_OUTSIDE_CONSENT'::text); end if;                                         -- 9094

  -- slips of the year on fully visible accounts: the first slip of a taxpayer, account and type is reconciled, a later
  -- one that does not supersede it is a DUPLICATE; amended slips replace the slip they supersede
  for s in
    select sl.* from bnx.tax_slips_at(_y, v) sl                                                          -- 9094
     where not exists (select 1 from bnx.account_currency ac where ac.account_id = sl.account_id and not ac.id = any(vis))
       -- a connection not consented to every person reads the slip of a person named on it only: income a split gives to somebody
       -- else is that person's taxable income, the slip itself is not theirs
       and (_set is null or sl.named && _set or (not _sub
            and exists (select 1 from jsonb_array_elements(sl.split) o where (o->>'party_id')::uuid = any(_set))))
    order by sl.named, sl.account_id, sl.slip_type, sl.jurisdiction, sl.currency, sl.rn
  loop
    -- 9094: such a connection reads only the names it was consented to
    if _sub then
      s.named := array(select n from unnest(s.named) n where n = any(_set));
      if not s.taxpayer_party_id = any(_set) then s.taxpayer_party_id := s.named[1]; end if;
    end if;
    if s.rn > 1 then
      _slips := _slips || jsonb_build_array(jsonb_build_object('slip_id', s.id, 'taxpayer_party_id', s.taxpayer_party_id, 'account_id', s.account_id,
                  'slip_type', s.slip_type, 'jurisdiction', s.jurisdiction, 'currency', s.currency, 'status', 'DUPLICATE', 'duplicate_of', s.first_id, 'differences', '[]'::jsonb));
      continue;
    end if;
    _regime := bnx.tax_regime_at(s.account_id, _d1, v);
    -- a journal of the year on this account that the actor cannot see whole: no comparison on a partial ledger
    if exists (select 1 from bnx.visible_at(v) x where bnx.effective_posting_date(x.journal_id, v) between _d0 and _d1
                  and exists (select 1 from bnx.journal_line jl join bnx.account_currency ac on ac.ledger_account_id = jl.ledger_account_id
                               where jl.journal_id = x.journal_id and ac.account_id = s.account_id)
                  and not bnx.rpt_journal_visible(a, x.journal_id)) then
      _slips := _slips || jsonb_build_array(jsonb_build_object('slip_id', s.id, 'taxpayer_party_id', s.taxpayer_party_id, 'account_id', s.account_id,
                  'slip_type', s.slip_type, 'jurisdiction', s.jurisdiction, 'currency', s.currency, 'status', 'PARTIAL_SCOPE', 'differences', '[]'::jsonb));
      continue;
    end if;
    _diff := '[]'; _unexpl := false; _over := false;
    -- 9110: a member in the app whose account belongs to them alone gets the comparison, with their own slips
    _cmp := not _sub or (a.channel <> 'mcp' and bnx.tax_account_own(s.account_id, _y, _set, v));
    if _cmp then                                                                                                     -- 9094
      -- 9094: the slip is compared with the account's income of its currency less the other slips of the same class
      select coalesce(jsonb_agg(jsonb_build_object('form', x.jurisdiction || '|' || x.slip_type, 'amounts', x.amounts)), '[]') into _peers
        from bnx.tax_slips_at(_y, v) x where x.rn = 1 and x.account_id = s.account_id and x.currency = s.currency
         and (not _sub or x.named && _set);                                                                              -- 9110
      _chars := array(select distinct k from (select jsonb_object_keys(s.amounts) k
                                               union select e->>'ch' from jsonb_array_elements(_led) e
                                                where (e->>'account_id')::uuid = s.account_id and e->>'cur' = s.currency
                                               union select 'withholding' from jsonb_array_elements(_led) e
                                                where (e->>'account_id')::uuid = s.account_id and e->>'cur' = s.currency and (e->>'wh')::numeric > 0) z order by 1);
      foreach _c in array _chars loop
        select bnx.r28_round(coalesce(sum(case when _c = 'withholding' then (e->>'wh')::numeric when e->>'ch' = _c then (e->>'amt')::numeric else 0 end), 0), 4, 'HALF_EVEN')
          into _gross from jsonb_array_elements(_led) e where (e->>'account_id')::uuid = s.account_id and e->>'cur' = s.currency;
        -- each form's total of the character on this account
        select coalesce(jsonb_object_agg(z.form, z.t), '{}') into _forms
          from (select e->>'form' form, sum((e->'amounts'->>_c)::numeric) t from jsonb_array_elements(_peers) e where e->'amounts' ? _c group by 1) z;
        _sl := coalesce((s.amounts->>_c)::numeric, 0);
        _l := _gross - coalesce((_forms->>(s.jurisdiction || '|' || s.slip_type))::numeric, 0) + _sl;
        if _l <> _sl then
          -- no form shows the whole income and all of them together may: whether they overlap is not known
          select s.amounts ? _c and coalesce(max(z.value::numeric) < _gross and sum(z.value::numeric) >= _gross, false) into _ov from jsonb_each_text(_forms) z;
          _diff := _diff || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('tax_character', _c, 'ledger', bnx.fin_money(_l, 4),
                     'slip', bnx.fin_money(_sl, 4), 'explained', s.explained->>_c, 'overlap', case when _ov then 'UNKNOWN' end)));
          if coalesce(s.explained ? _c, false) then null; elsif _ov then _over := true; else _unexpl := true; end if;
        end if;
      end loop;
    end if;
    _st := case when _regime is not null and _regime <> 'taxable' then 'NOT_APPLICABLE'
                when s.discovery_id is null and s.evidence_ref is null then 'UNVERIFIED'
                when not _cmp then 'PARTIAL_SCOPE'                                                                       -- 9094
                when _diff = '[]'::jsonb then 'MATCHED' when _unexpl then 'MISMATCH' when _over then 'OVERLAP_UNKNOWN' else 'EXPLAINED_DIFFERENCE' end;
    _slips := _slips || jsonb_build_array(jsonb_build_object('slip_id', s.id, 'taxpayer_party_id', s.taxpayer_party_id, 'account_id', s.account_id,
                'slip_type', s.slip_type, 'jurisdiction', s.jurisdiction, 'currency', s.currency, 'status', _st, 'differences', _diff, 'supersedes_slip_id', s.supersedes_slip_id,
                'named_party_ids', to_jsonb(s.named), 'attribution_basis',                                                     -- 9094
                case when s.split is not null then 'SPLIT_INSTRUCTION' when s.owners is null then 'AWAITING_INSTRUCTION' else 'SLIP_NAME' end,
                'split', (select jsonb_agg(o) from jsonb_array_elements(s.split) o where not _sub or (o->>'party_id')::uuid = any(_set))));
  end loop;
  -- expected but missing: taxable income of a taxpayer on an account with no slip of the year (no threshold assumed); 9094: a
  -- slip in any name is the account's slip, since its name or the Owner's instruction decided the taxpayer
  select _slips || coalesce(jsonb_agg(jsonb_build_object('taxpayer_party_id', m.party_id, 'account_id', m.account_id, 'currency', m.cur,
                  'status', 'MISSING_EVIDENCE', 'ledger_income', bnx.fin_money(m.amt, 4), 'differences', '[]'::jsonb)
                  order by m.party_id, m.account_id, m.cur), '[]')
    into _slips
    from (select (e->>'party_id')::uuid party_id, (e->>'account_id')::uuid account_id, e->>'cur' cur, sum((e->>'amt')::numeric) amt
            from jsonb_array_elements(_items) e where e->>'bucket' = 'taxable' group by 1, 2, 3) m
   where not exists (select 1 from bnx.tax_slips_at(_y, v) x where x.account_id = m.account_id and (not _sub or x.named && _set));
  if exists (select 1 from jsonb_array_elements(_slips) e where e->>'status' in ('MISSING_EVIDENCE','MISMATCH','OVERLAP_UNKNOWN','DUPLICATE','UNVERIFIED')) then
    warn := array_append(warn, 'SLIP_RECONCILIATION_OPEN'::text); end if;

  with it as (select * from jsonb_to_recordset(_items) as x(bucket text, jid uuid, dt date, acid uuid, account_id uuid, ch text, cur text,
                                                             party_id uuid, amt numeric, wh numeric, src text, basis text, src_id uuid, rate text, rq text,
                                                             conv numeric, conv_wh numeric))
  select jsonb_build_object(
    'taxable', (select coalesce(jsonb_agg(jsonb_build_object('taxpayer_party_id', t.party_id, 'account_currency_id', t.acid, 'currency', t.cur,
                     'tax_character', t.ch, 'amount', bnx.fin_money(t.amt, 4), 'withholding', bnx.fin_money(t.wh, 4),
                     'amount_reporting', bnx.fin_money(t.conv, _rmu), 'withholding_reporting', bnx.fin_money(t.conv_wh, _rmu),
                     'fx_basis', 'tax', 'fx_quality', t.rq, 'attribution_basis', t.basis,
                     -- 9094: all journals of the account's character for such a connection: which are its persons' tells how it was decided
                     'journal_ids', case when _sub then (select jsonb_agg(distinct i.jid) from it i where i.acid = t.acid and i.ch = t.ch
                                                            and (i.bucket = 'taxable' or i.bucket = 'unresolved:OUTSIDE_CONSENT')) else t.jids end) order by t.party_id, t.acid, t.ch), '[]')
                  from (select party_id, acid, cur, ch, sum(amt) amt, sum(wh) wh, min(basis) basis,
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
           'basis', 'ledger income by the name on the slip or the recorded split, and regime; slips reconciled, never added', 'slips', _slips) || _out;
end $$;

create or replace function bnx.rpt_rp16_income_v2(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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
  if bnx.tax_limited(a) then                                                                       -- 9080, 9110
    _set := bnx.ai_taxpayer_set(a, _who);                                                          -- 9080
    if _who is null and a.channel = 'mcp' then warn := array_append(warn, 'CONSENT_SUBSET'::text); end if;               -- 9080
  end if;                                                                                          -- 9080
  _rc := coalesce(q->>'reporting_currency', 'CAD');
  select minor_units into _rmu from bnx.currency where code = _rc;
  if _rmu is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reporting_currency'); end if;
  _d0 := make_date(_y, 1, 1); _d1 := make_date(_y, 12, 31);
  vis := array(select bnx.actor_visible_acs(a));
  if (a.channel <> 'mcp' and bnx.actor_limited(a))                                                                     -- 9110
     or exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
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
end $$;

create or replace function bnx.q_tax_cost_pools(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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
  if bnx.tax_limited(a) then                                                                         -- 9110, 9080 (BR-MEM-4)
    _set := bnx.ai_taxpayer_set(a, who);
    if who is null and a.channel = 'mcp' then warn := array_append(warn, 'CONSENT_SUBSET'::text); end if;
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
end $$;

create or replace function bnx.q_report(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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
  -- 9093: an older definition answers only the recompute of a saved report (bnx.q_replay_snapshot, which checks the reader's
  -- access first and sets this label); its rules are not today's, consent included, so it is not a way to ask anew
  if exists (select 1 from bnx.report_definition x where x.report_id = code and x.version > def.version)
     and coalesce(current_setting('bnx.rpt_pv_reasons', true), '') not like 'R:%' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'definition_version: an older definition is only for saved reports'); end if;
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
    if bnx.tax_limited(a) then perform bnx.ai_taxpayer_set(a, tp); end if;                        -- 9110, 9080 (BR-MEM-4)
  end if;
  if cat is not null and not exists (select 1 from bnx.ledger_account la where la.id = cat and la.kind in ('income', 'expense')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'category_id'); end if;
  p := jsonb_strip_nulls(jsonb_build_object('d', d, 'd0', d0, 'd1', d1, 'cmp', cmp, 'rc', rc, 'lang', lang, 'tax_year', ty, 'taxpayer', tp,
         'mode', md, 'basis', basis, 'text', txt, 'types', types, 'limit', lim, 'cat', cat, 'jurisdiction', f->>'jurisdiction', 'status', stf))
       || jsonb_build_object('def_version', def.version, 'account_filters', f - 'taxpayer_party_id');                  -- 9093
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
    'scope_account_currency_ids', coalesce(b->'scope', to_jsonb(sc)),                                  -- 9093: RP-16/3, RP-17/2
    'rows', coalesce(b->'rows', '[]'), 'totals', coalesce(b->'totals', '{}'), 'reporting', b->'reporting',
    'extras', coalesce(b->'extras', '{}') || jsonb_strip_nulls(jsonb_build_object('matched', b->'matched')), 'basis', b->>'basis',
    'completeness', jsonb_build_object(
      'statement_coverage', jsonb_build_object('complete', jsonb_array_length(gaps) = 0, 'gaps', gaps),
      'unresolved_funds', unres, 'estimated_or_stale', qual, 'excluded_accounts', excl,
      'partial_view', jsonb_build_object('value', cardinality(pv) > 0, 'reasons', to_jsonb(pv)),
      'flags', to_jsonb(flags)),
    'evidence_refs', '[]'::jsonb);
end $$;

create or replace function bnx.q_tax_documents(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; _p uuid; _y int; vis uuid[]; _partial boolean; warn text[] := '{}'; _docs jsonb;
        _set uuid[]; _cls text[]; _dc text; _own boolean;                                                -- 9080, 9110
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
  _own := a.channel <> 'mcp' and bnx.actor_limited(a);                                              -- 9110: a member in the app
  if _own then _set := bnx.ai_taxpayer_set(a, _p); end if;                                          -- 9110
  if a.channel = 'mcp' then
    _set := bnx.ai_taxpayer_set(a, _p);
    _cls := bnx.ai_subset_values(a, 'document_class');
    if _dc is not null and not _dc = any(_cls) then perform bnx.fail('SCOPE_NOT_CONSENTED', 'P0403', 'document_class'); end if;
    if _p is null or _dc is null then warn := array_append(warn, 'CONSENT_SUBSET'::text); end if;
  end if;                                                                                          -- 9080
  vis := array(select bnx.actor_visible_acs(a));
  _partial := _own or exists (                                                                      -- 9110
select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
                       where acc.state = 'active' and not ac.id = any(vis));
  if _partial then warn := array_append(warn, 'PARTIAL_SCOPE'::text); end if;
  with d as (select x.* from bnx.tax_documents_at(v) x
              where (_p is null or x.taxpayer_party_id = _p) and (_y is null or x.tax_year = _y)
                and (_dc is null or x.doc_class = _dc)                                                -- 9080
                and (_set is null or x.taxpayer_party_id = any(_set))                                 -- 9080
                and (_cls is null or x.doc_class = any(_cls))                                         -- 9080
                -- a partial view: only filed documents tied to an account whose every account-currency it sees
                -- 9110: a member reads every filed document in their own name, on whatever account
                and (not _partial or (_own and x.tax_year is not null) or (x.taxpayer_party_id is not null and x.tax_year is not null and x.account_id is not null
                      and not exists (select 1 from bnx.account_currency ac where ac.account_id = x.account_id and not ac.id = any(vis))))),
       r as (select d.*, bnx.tax_document_revision(d.id) revision, s.sha256, dc.original_name, dc.name_withheld
               from d left join bnx_doc.document_discovery dc on dc.id = d.discovery_id
               left join lateral (select * from bnx.doc_latest_scan(d.discovery_id)) s on d.discovery_id is not null)
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('tax_document_id', r.id, 'doc_class', r.doc_class,
           'state', case when r.taxpayer_party_id is null or r.tax_year is null then 'HELD_FOR_REVIEW' else 'FILED' end,
           'taxpayer_party_id', r.taxpayer_party_id, 'tax_year', r.tax_year, 'jurisdiction', r.jurisdiction, 'issued_on', r.issued_on,
           'issuer_institution_id', r.issuer_institution_id, 'account_id',
             case when not _own or not exists (select 1 from bnx.account_currency ac where ac.account_id = r.account_id and not ac.id = any(vis))  -- 9110
                  then r.account_id end, 'amount', bnx.fin_money(r.amount, 4), 'currency', r.currency,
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
end $$;

create or replace function bnx.q_tax_package(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; k bnx.tax_package; vis uuid[];
begin
  perform bnx.require(a, 0);
  perform bnx.cra_require('tax_package');                                                                             -- 9082
  v := bnx.rpt_version(q);
  vis := array(select bnx.actor_visible_acs(a));
  -- a package holds every document of a taxpayer-year: the full view (the Owner) only
  -- 9110: a member reads the packages made for themselves, in the app
  if not (a.channel <> 'mcp' and bnx.actor_limited(a))
     and exists (select 1 from bnx.account_currency ac join bnx.account acc on acc.id = ac.account_id
              where acc.state = 'active' and not ac.id = any(vis)) then
    perform bnx.fail('FORBIDDEN_SCOPE', 'P0403', 'a tax package needs the full view'); end if;
  begin select * into k from bnx.tax_package where id = (q->>'package_id')::uuid and recorded_version <= v;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'package_id'); end;
  if k.id is null or (bnx.actor_limited(a) and not k.taxpayer_party_id in (select bnx.actor_own_persons(a))) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  return bnx.rpt_envelope(a, v, current_date, null, '{}') || jsonb_build_object('report', 'BR-TAX-8/package', 'package_id', k.id,
           'taxpayer_party_id', k.taxpayer_party_id, 'tax_year', k.tax_year, 'jurisdiction', k.jurisdiction,
           'index_csv', k.index_csv, 'index_sha256', encode(k.index_sha256, 'hex'), 'missing_csv', k.missing_csv,
           'missing_sha256', encode(k.missing_sha256, 'hex'), 'package_sha256', encode(k.package_sha256, 'hex'), 'files', k.files,
           'evidence_refs', '[]'::jsonb);
end $$;

create or replace function bnx.q_report_drill(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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
  -- 9093: rows of the tax reports are the taxpayer's on any account in the filters, not only those with a tax share at the date
  sc := bnx.rpt_scope(vis, case when dr->'any_taxpayer' = 'true'::jsonb then f - 'taxpayer_party_id' else f end, d, v);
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
                                  where jl.journal_id = j and c.account_currency_id = any(sc))
                      or exists (select 1 from bnx.journal_unresolved_acs(j) x where x = any(sc))));                               -- 9093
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
       and (not bnx.actor_limited(a) or t.taxpayer_party_id in (select bnx.actor_own_persons(a)))                     -- 9110
       -- 9080 (BR-MEM-4): an AI connection drills only into documents of consented taxpayers and classes
       and (a.channel is distinct from 'mcp' or (t.taxpayer_party_id::text = any(bnx.ai_subset_values(a, 'taxpayer'))
                                                and t.doc_class = any(bnx.ai_subset_values(a, 'document_class'))));
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drill'); end;
  return bnx.rpt_envelope(a, v, d, null, case when n > 1000 then array['LIMIT_REACHED'] else '{}' end) || jsonb_build_object(
    'report', 'RP-drill/1', 'lang', lang, 'drill', dr, 'filters_applied', f, 'journals', jout, 'journal_count', n,
    'sum_by_currency', sums, 'statements', sout, 'documents', dout, 'evidence_refs', '[]'::jsonb);
end $$;

create or replace function bnx.q_citation_check(cred jsonb, q jsonb) returns jsonb language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); ck text := q->>'claim_kind'; x jsonb; i int := 0; k text; rid uuid; lv bigint;
        cur_v bigint; probs jsonb := '[]'; has_lv boolean := false; has_rec boolean := false; has_tax boolean := false; refused boolean := false;
        tps uuid[]; classes text[]; tax_ok boolean := true; ok_ref boolean;
begin
  perform bnx.require(a, 0);
  if coalesce(ck, '') not in ('figure','tax') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'claim_kind'); end if;
  if jsonb_typeof(q->'citations') is distinct from 'array' or jsonb_array_length(q->'citations') > 50 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'citations'); end if;
  select version into cur_v from bnx.ledger_state;
  if bnx.tax_limited(a) then                                                                         -- 9110
    begin tps := bnx.ai_taxpayer_set(a, null); classes := bnx.ai_subset_values(a, 'document_class');
    exception when others then tax_ok := false; end;
  end if;
  for x in select * from jsonb_array_elements(q->'citations') loop
    i := i + 1;
    if jsonb_typeof(x) <> 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'citations[' || i || ']'); end if;
    k := x->>'kind';
    if k in ('operating_log','index_summary') then
      probs := probs || jsonb_build_object('index', i, 'kind', k, 'code', 'EVIDENCE_NOT_ACCEPTED',
        'note', case k when 'operating_log' then 'the operating log is never evidence for a figure (BR-AI-7)' else 'an index summary is never evidence' end);
      refused := true; continue;
    end if;
    if k = 'ledger_version' then
      begin lv := (x->>'id')::bigint; exception when others then lv := null; end;
      if lv is null or lv < 1 or lv > cur_v then probs := probs || jsonb_build_object('index', i, 'kind', k, 'code', 'NOT_FOUND');
      else has_lv := true; end if;
      continue;
    end if;
    if k not in ('statement','report_snapshot','tax_slip','tax_document') then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'citations[' || i || '].kind'); end if;
    begin rid := (x->>'id')::uuid; exception when others then rid := null; end;
    if rid is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'citations[' || i || '].id'); end if;
    ok_ref := case k
      when 'statement' then exists (select 1 from bnx.statement s where s.id = rid and s.account_currency_id in (select bnx.actor_visible_acs(a)))
      when 'report_snapshot' then exists (select 1 from bnx.report_snapshot r where r.id = rid
                                            and r.content_account_currency_ids <@ array(select bnx.actor_visible_acs(a)))
      when 'tax_slip' then tax_ok and exists (select 1 from bnx.tax_slip t where t.id = rid
                                                and (tps is null or t.taxpayer_party_id = any(tps)))                          -- 9110
      when 'tax_document' then tax_ok and exists (select 1 from bnx.tax_document t where t.id = rid
                                                    and (tps is null or t.taxpayer_party_id = any(tps))                         -- 9110
                                                    and (a.channel <> 'mcp' or t.doc_class = any(classes))) end;
    if not ok_ref then probs := probs || jsonb_build_object('index', i, 'kind', k, 'code', 'NOT_AVAILABLE'); continue; end if;
    has_rec := true;
    if k in ('tax_slip','tax_document') then has_tax := true; end if;
  end loop;
  if ck = 'figure' and not has_lv then probs := probs || jsonb_build_object('code', 'LEDGER_VERSION_REQUIRED'); end if;
  if ck = 'figure' and not has_rec then probs := probs || jsonb_build_object('code', 'RECORD_REQUIRED'); end if;
  if ck = 'tax' and not has_tax then probs := probs || jsonb_build_object('code', 'TAX_EVIDENCE_REQUIRED'); end if;
  return jsonb_build_object('claim_kind', ck, 'ledger_version', cur_v,
    'status', case when refused then 'REFUSED' when jsonb_array_length(probs) > 0 then 'UNCITED' else 'CITED' end,
    'problems', probs,
    'rule', case ck when 'figure' then 'a figure cites the ledger version and a Balnexa record that holds it'
                    else 'a tax claim cites a tax slip or tax document in Balnexa' end);
end $$;

create or replace function bnx.q_consent_choices(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  perform bnx.require(a, 2);
  return jsonb_build_object(
    'taxpayers', (select coalesce(jsonb_agg(jsonb_build_object('party_id', p.id, 'display_name', p.display_name) order by p.display_name, p.id), '[]')
                    from bnx.party p where p.kind = 'person' and (not bnx.actor_limited(a) or p.member_id = a.member_id)),        -- 9110
    'document_classes', (select coalesce(jsonb_agg(x.doc_class order by x.doc_class), '[]')
                           from (select distinct t.doc_class from bnx.tax_document t                                                -- 9110
                                  where not bnx.actor_limited(a) or t.taxpayer_party_id in (select bnx.actor_own_persons(a))) x));
end $$;

create or replace function bnx.cmd_approve_ai_connection(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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
                                          or not exists (select 1 from bnx.party p where p.id = x::uuid and p.kind = 'person'
                                                          and (not bnx.actor_limited(a) or p.member_id = a.member_id))) then  -- 9110: a member consents for themselves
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
                    from bnx.party p where p.id in (select bnx.actor_persons(a))));                -- 9110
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
  if not cmd ? 'taxpayer_party_id' or (p is not null and not p in (select bnx.actor_persons(a))) then        -- 9110
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'taxpayer_party_id'); end if;
  select * into r from bnx.journal_taxpayer_at(j, 9223372036854775807);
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

-- ---------------------------------------------------------------------------------------------------- account proposals

create or replace function bnx.q_account_proposals(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  perform bnx.require(a, 0);
  return jsonb_build_object('proposals', coalesce((select jsonb_agg(jsonb_build_object('proposal_id', p.id, 'state', p.state, 'confidence', p.confidence,
           'rule_codes', to_jsonb(p.rule_codes), 'identity_conflict', p.identity_conflict, 'institution_id', p.institution_id,
           'reference_display', p.reference_display, 'currencies', to_jsonb(p.currencies), 'holder_names', to_jsonb(p.holder_names),
           'signal_count', cardinality(p.signal_ids), 'match_trace', p.match_trace, 'account_id', p.account_id,
           'institution', i.name_en, 'institution_code', i.code, 'suggested_kind', p.suggested_kind,                      -- 9045
           'suggested_label', p.suggested_label, 'opening', p.opening, 'created_at', p.created_at,                        -- 9045
           'origin_client', o.display_name)                                                                               -- 9045
           order by case p.confidence when 'high' then 1 when 'medium' then 2 else 3 end, p.created_at, p.id)
      from bnx_intake.account_proposal p
      left join bnx.institution i on i.id = p.institution_id                                                              -- 9045
      left join bnx.ai_connection c on c.id = p.origin_connection_id                                                       -- 9045
      left join bnx.oauth_client o on o.client_id = c.client_id                                                            -- 9045
     where p.state = coalesce(q->>'state', p.state)
       and (not bnx.actor_limited(a) or p.created_by = a.member_id)                                                       -- 9110
       and (a.channel <> 'mcp' or p.origin_connection_id = a.connection_id)), '[]'));                                     -- 9045
end $$;

create or replace function bnx.cmd_resolve_account_proposal(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; p record; t record; r jsonb := '{}'; act text := cmd->>'action';
        acid uuid; granted boolean := false;                                                                              -- 9045
        pk text;                                                                                                          -- 9049
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'resolve_account_proposal', cmd); if rc is not null then return rc; end if;
  select * into p from bnx_intake.account_proposal where id = (cmd->>'proposal_id')::uuid for update;
  if not found or (bnx.actor_limited(a) and p.created_by is distinct from a.member_id) then                          -- 9110
    perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if p.state <> 'PROPOSED' then perform bnx.fail('PROPOSAL_NOT_OPEN', 'P0409', p.state); end if;
  -- the keys of the commands run below are derived from the proposal id without its digits: the SIN guard of their audit  -- 9049
  -- read 'acct-proposal-<uuid>' as free text and refused about 0.2% of approvals, every retry of that proposal too         -- 9049
  pk := translate(replace(p.id::text, '-', ''), '0123456789', 'ghijklmnop');                                         -- 9049
  if act = 'approve' then
    r := bnx.cmd_create_account(cred, jsonb_strip_nulls(jsonb_build_object('idempotency_key', 'acct-proposal-' || pk,  -- 9049
           'kind', coalesce(cmd->>'kind', p.suggested_kind), 'institution_id', coalesce(cmd->>'institution_id', p.institution_id::text),  -- 9045
           'label', coalesce(nullif(btrim(cmd->>'label'), ''), p.suggested_label),                                          -- 9045
           'currencies', to_jsonb(p.currencies), 'visibility', cmd->>'visibility', 'region_scope', cmd->>'region_scope',
           'masked_display', p.reference_display)));
    update bnx_intake.account_proposal set state = 'APPROVED', account_id = (r->>'account_id')::uuid, decided_by = a.member_id, decided_at = now()
     where id = p.id;
    acid := (r->'account_currencies'->0->>'account_currency_id')::uuid;                                                 -- 9045
    -- the first statement's opening balance becomes the opening anchor (the member may decline it)                    -- 9045
    if p.opening is not null and coalesce(cmd->>'set_opening', 'true') <> 'false' and acid is not null then            -- 9045
      perform bnx.cmd_set_opening(cred, jsonb_build_object('idempotency_key', 'acct-proposal-opening-' || pk,        -- 9049
        'account_currency_id', acid, 'anchor_date', p.opening->>'anchor_date', 'amount', p.opening->>'amount',         -- 9045
        'reason', 'opening balance of the first statement', 'certainty', 'declared'));                                  -- 9045
    end if;                                                                                                              -- 9045
    -- the AI connection that proposed the account may see it (second step: it submits the statement); default yes     -- 9045
    if p.origin_connection_id is not null and coalesce(cmd->>'grant_connection', 'true') <> 'false' then                -- 9045
      update bnx.ai_connection set account_currency_ids = array(select distinct x from unnest(account_currency_ids || -- 9045
               array(select (e->>'account_currency_id')::uuid from jsonb_array_elements(r->'account_currencies') e)) x) -- 9045
       where id = p.origin_connection_id and revoked_at is null and member_id = a.member_id;                            -- 9045
      if found then                                                                                                     -- 9045
        granted := true;                                                                                                 -- 9045
        insert into bnx.ai_connection_subset(connection_id, kind, value)                                                -- 9045
        select p.origin_connection_id, 'account_currency', e->>'account_currency_id'                                    -- 9045
          from jsonb_array_elements(r->'account_currencies') e on conflict do nothing;                                  -- 9045
      end if;                                                                                                            -- 9045
    end if;                                                                                                              -- 9045
  elsif act = 'reject' then
    update bnx_intake.account_proposal set state = 'REJECTED', decided_by = a.member_id, decided_at = now() where id = p.id;
  elsif act = 'merge' then
    select * into t from bnx_intake.account_proposal where id = (cmd->>'merge_into')::uuid for update;
    if t.id is null or t.state <> 'PROPOSED' or t.id = p.id or (bnx.actor_limited(a) and t.created_by is distinct from a.member_id) then  -- 9110
      perform bnx.fail('PROPOSAL_NOT_OPEN', 'P0409', 'merge target'); end if;
    update bnx_intake.account_proposal set signal_ids = array(select distinct unnest(t.signal_ids || p.signal_ids)),
           currencies = array(select distinct unnest(t.currencies || p.currencies) order by 1),
           holder_names = array(select distinct unnest(t.holder_names || p.holder_names) order by 1),
           rule_codes = array(select distinct unnest(t.rule_codes || p.rule_codes) order by 1),
           match_trace = t.match_trace || jsonb_build_object('merged_by_member', p.id) where id = t.id;
    update bnx_intake.account_proposal set state = 'MERGED', merged_into = t.id, decided_by = a.member_id, decided_at = now() where id = p.id;
  else perform bnx.fail('VALIDATION_FAILED', 'P0422', 'action');
  end if;
  -- 9047 (F-SIN-2): the merge target is a UUID under a key without an id token, so the SIN guard of bnx.audit read it as free
  -- text and refused about 0.1% of merges at random; it is audited as merge_into_id (the request itself is unchanged)
  perform bnx.audit(a, 'resolve_account_proposal', jsonb_build_object('proposal_id', p.id, 'action', act),
                    case when cmd ? 'merge_into' then (cmd - 'merge_into') || jsonb_build_object('merge_into_id', cmd->'merge_into')  -- 9047
                         else cmd end, null);                                                                                       -- 9047
  return bnx.idem_end(a, 'resolve_account_proposal', cmd, jsonb_build_object('proposal_id', p.id, 'action', act)
         || case when r ? 'account_id' then jsonb_build_object('account_id', r->>'account_id', 'account_currencies', r->'account_currencies',
                 'opening_set', p.opening is not null and coalesce(cmd->>'set_opening', 'true') <> 'false',              -- 9045
                 'connection_granted', granted) else '{}' end);                                                            -- 9045
end $$;

create or replace function bnx.cmd_propose_account(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; ids uuid[]; g record; hs text[]; out_ jsonb := '[]'; pid uuid; conf text; rules text[];
        trace jsonb; chain boolean; conflict boolean; s record;
begin
  perform bnx.require(a, 1);
  rc := bnx.idem_begin(a, 'propose_account', cmd); if rc is not null then return rc; end if;
  ids := array(select distinct (jsonb_array_elements_text(cmd->'signal_ids'))::uuid);
  if cardinality(ids) = 0 or (select count(*) from bnx_intake.account_identity_signal where id = any(ids)
                                      and (not bnx.actor_limited(a) or uploaded_by = a.member_id)) <> cardinality(ids) then      -- 9110
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'signal_ids'); end if;
  if exists (select 1 from bnx_intake.account_proposal p where p.state in ('PROPOSED','APPROVED') and p.signal_ids && ids) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'signal already in a proposal'); end if;
  -- grouping key: fingerprint (ID-1/2) > institution + masked reference with 4 visible digits + currency (ID-3/4) > none (ID-7).
  -- The last four alone never groups across institutions (ID-5); the uploader is not part of any key (ID-8).
  for g in
    with s as (select x.*, case
                 when x.reference_fingerprint is not null and x.institution_id is not null
                   then 'fp:' || x.institution_id || ':' || encode(x.reference_fingerprint, 'hex')
                 when x.institution_id is not null and length(regexp_replace(coalesce(x.masked_reference, ''), '[^0-9]', '', 'g')) = 4
                   then 'mt:' || x.institution_id || ':' || regexp_replace(x.masked_reference, '[^0-9]', '', 'g') || ':' || x.currency
                 else 'single:' || x.id end gk
                 from bnx_intake.account_identity_signal x where x.id = any(ids))
    select gk, array_agg(id order by period_start nulls last, id) sids, min(institution_id::text)::uuid inst,
           array_agg(distinct currency order by currency) curs, min(masked_reference) mref,
           count(distinct array_to_string(array(select unnest(holder_names) order by 1), '|')) filter (where cardinality(holder_names) > 0) nhs
      from s group by gk order by min(period_start) nulls last, gk
  loop
    conflict := false; chain := false; trace := jsonb_build_object('key_kind', split_part(g.gk, ':', 1), 'signals', to_jsonb(g.sids), 'ID-8', 'uploader not used');
    if g.gk like 'fp:%' then
      if g.nhs > 1 then conf := 'low'; rules := array['ID-2']; conflict := true; trace := trace || '{"identity_conflict":"different named holders"}';
      else conf := 'high'; rules := array['ID-1']; end if;
    elsif g.gk like 'mt:%' then
      -- chain link: closing of N = opening of N+1 on adjacent periods
      select exists (select 1 from (select x.closing_balance c, x.period_end e,
                                           lead(x.opening_balance) over w o, lead(x.period_start) over w ns
                                      from bnx_intake.account_identity_signal x where x.id = any(g.sids) window w as (order by x.period_start)) t
                      where t.o is not null and t.c = t.o and t.ns between t.e and t.e + 3) into chain;
      if g.nhs > 1 then conf := 'low'; rules := array['ID-2']; conflict := true; trace := trace || '{"identity_conflict":"different named holders"}';
      elsif chain then conf := 'high'; rules := array['ID-3'];
      else conf := 'medium'; rules := array['ID-4']; trace := trace || '{"review":"no statement chain link"}'; end if;
      if exists (select 1 from bnx_intake.account_identity_signal x where x.id = any(ids) and x.institution_id is distinct from g.inst
                  and regexp_replace(coalesce(x.masked_reference, ''), '[^0-9]', '', 'g') = split_part(g.gk, ':', 3)) then
        rules := array_append(rules, 'ID-5'); trace := trace || '{"ID-5":"same last four at another institution: not grouped"}'; end if;
    else
      conf := 'low'; rules := array['ID-7'];
    end if;
    insert into bnx_intake.account_proposal(confidence, rule_codes, match_trace, identity_conflict, institution_id, reference_display, holder_names,
                                            currencies, signal_ids, created_by)
    values (conf, rules, trace, conflict, g.inst, g.mref,
            array(select distinct h from bnx_intake.account_identity_signal x cross join unnest(x.holder_names) h where x.id = any(g.sids) order by h),
            g.curs, g.sids, a.member_id) returning id into pid;
    out_ := out_ || jsonb_build_object('proposal_id', pid, 'confidence', conf, 'rule_codes', to_jsonb(rules), 'identity_conflict', conflict,
                                       'signal_ids', to_jsonb(g.sids));
  end loop;
  perform bnx.audit(a, 'propose_account', jsonb_build_object('proposals', jsonb_array_length(out_)), cmd, null);
  return bnx.idem_end(a, 'propose_account', cmd, jsonb_build_object('proposals', out_));
end $$;

create or replace function bnx.cmd_propose_account_from_statement(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; ins record; kind text := cmd->>'kind'; l4 text := cmd->>'account_last4';
        cur text := cmd->>'currency'; sc text := cmd->>'sign_convention'; pf date; op numeric; lbl text; hs text[] := '{}';
        sid uuid; pid uuid; ex uuid; opening jsonb;
begin
  perform bnx.require(a, 1);
  rc := bnx.idem_begin(a, 'propose_account_from_statement', cmd); if rc is not null then return rc; end if;
  if coalesce(kind, '') not in ('bank_deposit','e_wallet','credit_card','investment','loan_payable','loan_receivable') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'kind'); end if;
  if not bnx.valid_account_last4(l4) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_last4'); end if;
  if not exists (select 1 from bnx.currency where code = cur) then perform bnx.fail('UNKNOWN_CURRENCY', 'P0422', cur); end if;
  begin
    select * into ins from bnx.institution where id = (cmd->>'institution_id')::uuid;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'institution_id'); end;
  if ins.id is null or ins.status not in ('ACTIVE_SEED','VERIFIED_ACTIVE') then perform bnx.fail('INSTITUTION_NOT_ELIGIBLE', 'P0422'); end if;
  lbl := nullif(btrim(coalesce(cmd->>'label', '')), '');
  if lbl is not null and length(lbl) > 80 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'label'); end if;
  lbl := coalesce(lbl, coalesce(ins.code, ins.name_en) || ' ' ||
         case kind when 'credit_card' then 'card' when 'bank_deposit' then 'account' else replace(kind, '_', ' ') end || ' ' || l4);
  if cmd ? 'holder_names' then
    if jsonb_typeof(cmd->'holder_names') <> 'array' or jsonb_array_length(cmd->'holder_names') > 4 then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'holder_names'); end if;
    hs := array(select btrim(x) from jsonb_array_elements_text(cmd->'holder_names') x where btrim(x) <> '');
    if exists (select 1 from unnest(hs) x where length(x) > 80 or x ~ '[0-9]{3}') then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'holder_names'); end if;
  end if;
  if cmd ? 'opening_balance' or cmd ? 'period_from' then
    begin pf := (cmd->>'period_from')::date; op := (cmd->>'opening_balance')::numeric;
    exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'period_from, opening_balance'); end;
    if pf is null or op is null or coalesce(sc, '') not in ('asset_positive','owed_positive') then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'period_from, opening_balance, sign_convention'); end if;
    perform bnx.assert_scale(op, cur, 'opening_balance');
    opening := jsonb_build_object('anchor_date', pf, 'amount', trim_scale(case when sc = 'owed_positive' then -op else op end)::text,
                                  'printed_opening', trim_scale(op)::text, 'sign_convention', sc);
  end if;
  -- an existing account (any of its references, 9061) is never proposed again; its existence is all the caller learns
  if exists (select 1 from bnx.account_candidates(ins.id, cur, l4)) then                                        -- 9061
    perform bnx.fail('ACCOUNT_EXISTS', 'P0409'); end if;
  select p.id into ex from bnx_intake.account_proposal p
   where p.state = 'PROPOSED' and p.institution_id = ins.id and cur = any(p.currencies)
     and bnx.reference_last4(p.reference_display, l4) = l4
     and (not bnx.actor_limited(a) or p.created_by = a.member_id)                                                  -- 9110
   order by p.created_at limit 1;
  if ex is not null then
    return bnx.idem_end(a, 'propose_account_from_statement', cmd, jsonb_build_object('proposal_id', ex, 'state', 'PROPOSED', 'existing', true));
  end if;
  insert into bnx_intake.account_identity_signal(institution_id, masked_reference, holder_names, currency, period_start, opening_balance, uploaded_by)
  values (ins.id, '****' || l4, hs, cur, pf, op, a.member_id) returning id into sid;
  insert into bnx_intake.account_proposal(confidence, rule_codes, match_trace, institution_id, reference_display, holder_names, currencies,
                                          signal_ids, created_by, suggested_kind, suggested_label, opening, origin_connection_id)
  values ('high', array['AI-STMT'], jsonb_build_object('source', 'ai_statement', 'channel', a.channel), ins.id, '•••• ' || l4, hs,
          array[cur]::char(3)[], array[sid], a.member_id, kind, lbl, opening, a.connection_id) returning id into pid;
  perform bnx.audit(a, 'propose_account_from_statement', jsonb_build_object('proposal_id', pid), cmd, null);
  return bnx.idem_end(a, 'propose_account_from_statement', cmd, jsonb_build_object('proposal_id', pid, 'state', 'PROPOSED', 'existing', false,
           'suggested_kind', kind, 'suggested_label', lbl, 'opening', opening));
end $$;

-- ---------------------------------------------------------------------------------------------------- AI sessions, operating log, instructions

create or replace function bnx.q_ai_sessions(cred jsonb, q jsonb) returns jsonb language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); lim int;
begin
  perform bnx.require(a, 0);
  begin lim := least(greatest(coalesce((q->>'limit')::int, 20), 1), 100); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'limit'); end;
  return jsonb_build_object('timezone', bnx.instance_tz(), 'current_month', bnx.instance_month(now()),
    'sessions', coalesce((select jsonb_agg(bnx.ai_session_row(s) order by s.started_at desc)
                          from (select * from bnx.ai_session x where not bnx.actor_limited(a) or x.member_id = a.member_id                -- 9110
                                 order by started_at desc limit lim) s), '[]'));
end $$;

create or replace function bnx.cmd_ai_session_start(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); c bnx.ai_connection; rc jsonb; m text; cur_m text; rev text; sha text; sid uuid;
        unf jsonb;
begin
  c := bnx.ai_session_actor(a);
  if exists (select 1 from jsonb_object_keys(cmd) k where k not in ('log_month','log_revision_id','log_export_sha256','idempotency_key')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'unknown field'); end if;
  m := cmd->>'log_month'; rev := cmd->>'log_revision_id'; sha := cmd->>'log_export_sha256';
  if coalesce(m, '') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'log_month'); end if;
  if coalesce(rev, '') !~ '^[A-Za-z0-9_-]{1,200}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'log_revision_id'); end if;
  if coalesce(sha, '') !~ '^[0-9a-f]{64}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'log_export_sha256'); end if;
  cur_m := bnx.instance_month(now());
  if m <> cur_m then
    perform bnx.fail('LOG_MONTH_MISMATCH', 'P0409', 'read the log of the current month in ' || bnx.instance_tz() || ': ' || cur_m);
  end if;
  rc := bnx.idem_begin(a, 'ai_session_start', cmd); if rc is not null then return rc; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.ai_session'));
  insert into bnx.ai_session(connection_id, host_profile, member_id, log_month, log_revision_id, log_export_sha256)
  values (a.connection_id, c.host_profile, a.member_id, m, rev, sha) returning session_id into sid;
  -- earlier sessions that never wrote their end: those of this connection, and any host's of the same member started more than 12 hours ago
  with u as (
    update bnx.ai_session s set ended_at = now(), end_state = 'UNFINISHED', unfinished_seen_by = sid
     where s.ended_at is null and s.session_id <> sid and s.member_id = a.member_id and (                    -- 9110: member_id
           s.connection_id = a.connection_id or s.started_at < now() - interval '12 hours')
    returning s.*)
  select coalesce(jsonb_agg(jsonb_build_object('session_id', u.session_id, 'host_profile', u.host_profile, 'started_at', u.started_at,
                                               'log_month', u.log_month) order by u.started_at), '[]') into unf from u;
  perform bnx.audit(a, 'ai_session_start', jsonb_build_object('session_id', sid, 'log_month', m, 'log_revision_id', rev,
                    'unfinished', jsonb_array_length(unf)), cmd, null);
  return bnx.idem_end(a, 'ai_session_start', cmd, jsonb_build_object('session_id', sid, 'log_month', m, 'timezone', bnx.instance_tz(),
    'unfinished', unf, 'log_doc_name', 'Balnexa_Daily_Log_' || m,
    'end_entry_parts', jsonb_build_array('Operating events', 'Current status', 'Open items', 'Unfinished work', 'Planned items')));
end $$;

create or replace function bnx.q_oplog_lines(cred jsonb, q jsonb) returns jsonb language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); lim int;
begin
  perform bnx.require(a, 0);
  begin lim := least(greatest(coalesce((q->>'limit')::int, 20), 1), 100); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'limit'); end;
  return jsonb_build_object('timezone', bnx.instance_tz(),
    'pending', (select count(*) from bnx.oplog_line where appended_at is null and not bnx.actor_limited(a)),       -- 9110: the Owner's log
    'lines', coalesce((select jsonb_agg(jsonb_build_object('line_id', l.line_id, 'source_kind', l.source_kind, 'source_id', l.source_id,
        'log_month', l.log_month, 'line', l.line, 'appended', l.appended_at is not null, 'doc_file_id', l.doc_file_id) order by l.occurred_at desc)
      from (select * from bnx.oplog_line where not bnx.actor_limited(a) order by occurred_at desc limit lim) l), '[]'));
end $$;

create or replace function bnx.cmd_record_runtime_instructions(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; via text; rc jsonb; fid text; rev text; sha text; knd text; ex_on date;
        cls text; rsn text; iss text; tst text; v int; ex bnx.runtime_instructions_version; cur bnx.runtime_instructions_event;
        curfid text; st text; res jsonb;
begin
  role := bnx.require(a, 1);
  via := case when a.connection_id is null then 'pwa' else 'mcp' end;
  if role <> 'owner' then                                                                          -- 9110: in every channel
    perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  if exists (select 1 from jsonb_object_keys(cmd) k where k not in ('drive_file_id','drive_revision_id','export_sha256','kind','expires_on',
                                                                    'change_class','reason','issue_ref','tests','idempotency_key')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'unknown field'); end if;
  fid := cmd->>'drive_file_id'; rev := cmd->>'drive_revision_id'; sha := cmd->>'export_sha256';
  if coalesce(fid, '') !~ '^[A-Za-z0-9_-]{10,200}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drive_file_id'); end if;
  if coalesce(rev, '') !~ '^[A-Za-z0-9_-]{1,200}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drive_revision_id'); end if;
  if coalesce(sha, '') !~ '^[0-9a-f]{64}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'export_sha256'); end if;
  knd := coalesce(cmd->>'kind', 'BASE');
  if knd not in ('BASE','TEMPORARY') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'kind'); end if;
  if knd = 'TEMPORARY' then
    begin ex_on := (cmd->>'expires_on')::date; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'expires_on'); end;
    if ex_on is null or ex_on < (now() at time zone bnx.instance_tz())::date or ex_on > (now() at time zone bnx.instance_tz())::date + 366 then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'expires_on: today or later, within a year (the end condition of a temporary instruction)');
    end if;
  elsif cmd ? 'expires_on' and jsonb_typeof(cmd->'expires_on') <> 'null' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'expires_on: only a TEMPORARY version ends');
  end if;
  cls := coalesce(cmd->>'change_class', 'ROUTINE');
  if cls not in ('ROUTINE','OWNER_APPROVAL') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'change_class'); end if;
  rsn := bnx.gov_text(cmd->'reason', 'reason', 500, true);
  iss := bnx.gov_text(cmd->'issue_ref', 'issue_ref', 24, false);
  if iss is not null and iss !~ '^(#[0-9]{1,7}|[A-Z][A-Z0-9]{1,15}-[0-9]{1,6})$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'issue_ref'); end if;
  tst := bnx.gov_text(cmd->'tests', 'tests', 500, false);
  if via = 'mcp' and iss is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'issue_ref: an AI change names its issue (BR-AI-2)'); end if;
  if via = 'mcp' and tst is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tests: an AI change names its tests (BR-AI-2)'); end if;
  rc := bnx.idem_begin(a, 'record_runtime_instructions', cmd); if rc is not null then return rc; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.runtime_instructions'));
  perform bnx.ri_housekeep(now());
  select * into ex from bnx.runtime_instructions_version where drive_file_id = fid and drive_revision_id = rev;
  if found then
    if ex.export_sha256 <> sha then
      perform bnx.fail('RI_IDENTITY_CONFLICT', 'P0409', 'this revision was recorded with another export SHA-256');
    end if;
    res := jsonb_build_object('version', ex.version, 'state', bnx.ri_state(ex.version, now()), 'already', true,
                              'active', bnx.ri_identity((bnx.ri_active_event(now(), null)).version, now()));
    return bnx.idem_end(a, 'record_runtime_instructions', cmd, res);
  end if;
  cur := bnx.ri_active_event(now(), null);
  if cur.version is not null and via = 'mcp' then
    select drive_file_id into curfid from bnx.runtime_instructions_version where version = cur.version;
    if curfid <> fid then
      perform bnx.fail('RI_OTHER_FILE', 'P0409', 'the runtime instructions are one file; only the Owner moves them to another file');
    end if;
  end if;
  select coalesce(max(version), 0) + 1 into v from bnx.runtime_instructions_version;
  insert into bnx.runtime_instructions_version(version, drive_file_id, drive_revision_id, export_sha256, kind, expires_on, change_class,
                                               reason, issue_ref, tests, recorded_by, recorded_via, connection_id)
  values (v, fid, rev, sha, knd, ex_on, cls, rsn, iss, tst, a.member_id, via, a.connection_id);
  if cls = 'OWNER_APPROVAL' and via = 'mcp' then
    insert into bnx.runtime_instructions_event(version, event, by_member) values (v, 'PENDING_OWNER', a.member_id);
    perform bnx.notify('EXCEPTION', 'RUNTIME_INSTRUCTIONS_APPROVAL:' || v, true,
                       jsonb_build_object('kind', 'RUNTIME_INSTRUCTIONS_APPROVAL', 'record_key', v::text), null);
    st := 'PENDING_OWNER';
  else
    insert into bnx.runtime_instructions_event(version, event, by_member) values (v, 'ACTIVATED', a.member_id);
    st := 'ACTIVE';
  end if;
  perform bnx.audit(a, 'record_runtime_instructions', jsonb_build_object('version', v, 'state', st, 'kind', knd, 'change_class', cls,
                    'drive_revision_id', rev, 'export_sha256', sha, 'issue_ref', iss), cmd, null);
  res := jsonb_build_object('version', v, 'state', st, 'already', false,
                            'active', bnx.ri_identity((bnx.ri_active_event(now(), null)).version, now()));
  return bnx.idem_end(a, 'record_runtime_instructions', cmd, res);
end $$;

create or replace function bnx.cmd_rollback_runtime_instructions(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; rc jsonb; tv int; rsn text; cur bnx.runtime_instructions_event;
        tgt bnx.runtime_instructions_version; prior bnx.runtime_instructions_event; res jsonb;
begin
  role := bnx.require(a, 1);
  if role <> 'owner' then                                                                          -- 9110: in every channel
    perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  if exists (select 1 from jsonb_object_keys(cmd) k where k not in ('to_version','reason','idempotency_key')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'unknown field'); end if;
  if cmd ? 'to_version' and jsonb_typeof(cmd->'to_version') <> 'null' then
    begin tv := (cmd->>'to_version')::int; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'to_version'); end;
    if tv is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'to_version'); end if;
  end if;
  rsn := bnx.gov_text(cmd->'reason', 'reason', 500, true);
  rc := bnx.idem_begin(a, 'rollback_runtime_instructions', cmd); if rc is not null then return rc; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.runtime_instructions'));
  perform bnx.ri_housekeep(now());
  cur := bnx.ri_active_event(now(), null);
  if cur.version is null then perform bnx.fail('NOTHING_TO_ROLL_BACK', 'P0409', 'no active version'); end if;
  if tv is null then
    prior := bnx.ri_active_event(now(), cur.seq);
    tv := prior.version;
    if tv is null then perform bnx.fail('NOTHING_TO_ROLL_BACK', 'P0409', 'no earlier version'); end if;
  end if;
  select * into tgt from bnx.runtime_instructions_version where version = tv;
  if not found then perform bnx.fail('NOT_FOUND', 'P0404', 'to_version'); end if;
  if tv = cur.version then perform bnx.fail('NOTHING_TO_ROLL_BACK', 'P0409', 'that version is the active one'); end if;
  if not exists (select 1 from bnx.runtime_instructions_event e where e.version = tv and e.event in ('ACTIVATED','APPROVED','ROLLED_BACK_TO')) then
    perform bnx.fail('RI_NEVER_ACTIVE', 'P0409', 'a rollback returns to a version that was active before'); end if;
  if bnx.ri_expired(tgt, now()) then perform bnx.fail('RI_EXPIRED', 'P0409', 'the temporary version already ended'); end if;
  insert into bnx.runtime_instructions_event(version, event, by_member, note) values (tv, 'ROLLED_BACK_TO', a.member_id, rsn);
  perform bnx.audit(a, 'rollback_runtime_instructions', jsonb_build_object('from_version', cur.version, 'to_version', tv), cmd, null);
  res := jsonb_build_object('from', bnx.ri_identity(cur.version, now()), 'to', bnx.ri_identity(tv, now()),
                            'active', bnx.ri_identity((bnx.ri_active_event(now(), null)).version, now()));
  return bnx.idem_end(a, 'rollback_runtime_instructions', cmd, res);
end $$;

create or replace function bnx.q_skill_copies(cred jsonb, q jsonb) returns jsonb language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  perform bnx.require(a, 0);
  return jsonb_build_object(
    'release', coalesce((select jsonb_agg(jsonb_build_object('name', r.name, 'version', r.version, 'status', r.status, 'sha256', r.sha256,
                                                             'release_version', r.release_version) order by r.name) from bnx.skill_release_current() r), '[]'),
    'hosts', coalesce((select jsonb_agg(jsonb_build_object('host_profile', x.host_profile, 'reported_at', x.reported_at, 'report', x.seq)
                                        || bnx.skill_copy_status(x.copies) order by x.host_profile)
                       from (select distinct on (s.host_profile) s.* from bnx.skill_copy_report s
                              where not bnx.actor_limited(a) or s.member_id = a.member_id order by s.host_profile, s.seq desc) x), '[]'));
end $$;

-- ---------------------------------------------------------------------------------------------------- household administration

create or replace function bnx.q_fx_valuation_runs(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  perform bnx.require(a, 0);
  if a.channel = 'mcp' then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403'); end if;
  return bnx.rpt_envelope(a, bnx.rpt_version(q), current_date, null, '{}') || jsonb_build_object('runs',
    (select coalesce(jsonb_agg(jsonb_build_object('run_id', r.id, 'base', r.base, 'quote', r.quote, 'rate_date', r.rate_date,
              'basis', r.basis, 'amount', trim_scale(r.amount)::text, 'original_rate', trim_scale(r.original_rate)::text,
              'original_quality', r.original_quality, 'original_source', r.original_source, 'original_rate_date', r.original_rate_date,
              'override_rate', trim_scale(r.override_rate)::text, 'reason', r.reason, 'result', trim_scale(r.result)::text,
              'actor', r.actor, 'recorded_version', r.recorded_version) order by r.recorded_version, r.recorded_at, r.id), '[]')
       from bnx.fx_valuation_run r where not bnx.actor_limited(a) or r.actor = a.member_id)         -- 9110
      , 'evidence_refs', '[]'::jsonb);
end $$;

create or replace function bnx.q_clean_start_status(cred jsonb, q jsonb) returns jsonb language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); cls jsonb;
begin
  perform bnx.require(a, 0);
  cls := bnx.clean_start_classification();
  return jsonb_build_object('at', now(), 'timezone', bnx.instance_tz(), 'hold', bnx.clean_start_hold(),
    'archive', bnx.clean_start_archive_state(), 'final_archive', bnx.clean_start_final_archive(false),
    'classification', jsonb_build_object('counts', cls->'counts', 'complete',
                        jsonb_array_length(cls->'unclassified') = 0 and jsonb_array_length(cls->'stale') = 0),
    'authorizations', coalesce((select jsonb_agg(bnx.owner_authorization_json(o, now()) order by o.recorded_at desc)
                                  from (select * from bnx.owner_authorization where not bnx.actor_limited(a) order by recorded_at desc limit 50) o), '[]'),
    'events', coalesce((select jsonb_agg(jsonb_build_object('seq', e.seq, 'step', e.step, 'at', e.at, 'auth_id', e.auth_id,
                                                            'backup_run_id', e.backup_run_id, 'drill_id', e.drill_id) order by e.seq desc)
                          from (select * from bnx.clean_start_event where not bnx.actor_limited(a) order by seq desc limit 50) e), '[]'));
end $$;

create or replace function bnx.q_intake_coverage(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; hrs int;
begin
  role := bnx.require(a, 0);
  hrs := coalesce((select (value::text)::int from bnx.household_setting where key = 'coverage_alert_hours'), 36);
  return jsonb_build_object(
    'index_sources', coalesce((select jsonb_agg(jsonb_build_object('source_id', s.source_id, 'adapter', s.adapter, 'enabled', s.enabled,
        'last_run_at', c.last_run_at, 'rows_seen', c.rows_seen, 'max_processed_date_seen', c.max_processed_date_seen,
        'coverage_declaration', c.coverage_declaration, 'failed_runs', coalesce(c.failed_runs, 0),
        'coverage_alert', s.enabled and (c.last_run_at is null or now() - c.last_run_at > make_interval(hours => hrs) or coalesce(c.failed_runs, 0) >= 3),
        'acks', (select coalesce(jsonb_object_agg(status, n), '{}') from (select status, count(*) n from bnx_intake.index_record_ack k
                  where k.source_id = s.source_id group by status) z)) order by s.source_id)
      from bnx_intake.external_index_source s left join bnx_intake.index_consumer_cursor c on c.source_id = s.source_id and c.tab = 'Records'
     where not bnx.actor_limited(a))                                                                    -- 9110
    , '[]'),
    'mail_sources', coalesce((select jsonb_agg(jsonb_build_object('source_ref', m.source_ref, 'provider', m.provider, 'credential_state', m.credential_state)
                               || case when role = 'owner' then jsonb_build_object('address', m.address) else '{}' end order by m.source_ref)
      from bnx_intake.mail_source m where not bnx.actor_limited(a)), '[]'),
    'open_exceptions', (select count(*) from bnx_intake.intake_exception e where e.state in ('OPEN','ASSIGNED') and not bnx.actor_limited(a)),
    'stale_items', (select count(*) from bnx_intake.intake_item i where i.terminal_at is null and i.created_at < now() - interval '14 days' and not bnx.actor_limited(a)),
    'note', 'no indexed record is not proof that no e-mail exists; an index Summary is never evidence');
end $$;

create or replace function bnx.q_intake_exceptions(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text;
begin
  role := bnx.require(a, 0);
  return jsonb_build_object('exceptions', coalesce((select jsonb_agg(jsonb_build_object('exception_id', e.id, 'item_id', e.item_id, 'class', e.class,
           'state', e.state, 'detail', e.detail, 'created_at', e.created_at) order by e.created_at, e.id)
      from bnx_intake.intake_exception e where e.state in ('OPEN','ASSIGNED') and not bnx.actor_limited(a)), '[]'));
end $$;

create or replace function bnx.q_notifications(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text;
begin
  role := bnx.require(a, 0);
  return jsonb_build_object('notifications', coalesce((select jsonb_agg(jsonb_build_object('notification_id', n.id, 'kind', n.kind,
           'metadata', n.minimal_metadata, 'created_at', n.created_at, 'read', n.read_at is not null) order by n.created_at desc, n.id)
      from bnx_intake.notification n where (n.owner_only and role = 'owner') or n.member_id = a.member_id
                                          or (not n.owner_only and n.member_id is null and not bnx.actor_limited(a)))  -- 9110
     , '[]'));
end $$;

create or replace function bnx.cmd_notification_read(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text;
begin
  role := bnx.require(a, 0);
  update bnx_intake.notification n set read_at = coalesce(read_at, now())
   where n.id = (cmd->>'notification_id')::uuid and ((n.owner_only and role = 'owner') or n.member_id = a.member_id or (not n.owner_only and n.member_id is null and not bnx.actor_limited(a)));  -- 9110
  if not found then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  return jsonb_build_object('status', 'read');
end $$;

create or replace function bnx.cmd_create_category(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; la uuid := gen_random_uuid(); v bigint;
begin
  if bnx.require(a, 2) not in ('owner','admin') then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;     -- 9110: shared by the household
  rc := bnx.idem_begin(a, 'create_category', cmd); if rc is not null then return rc; end if;
  if cmd->>'kind' not in ('income','expense') or not exists (select 1 from bnx.currency where code = cmd->>'currency')
     or coalesce(cmd->>'name_en','') = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'category'); end if;
  v := bnx.next_version();
  insert into bnx.ledger_account values (la, cmd->>'kind', cmd->>'currency', cmd->>'name_en');
  insert into bnx.category_version values (la, v, null, cmd->>'name_en', coalesce(cmd->>'name_zh', cmd->>'name_en'), 'active');
  perform bnx.audit(a, 'create_category', jsonb_build_object('ledger_account_id', la), cmd, v);
  return bnx.idem_end(a, 'create_category', cmd, jsonb_build_object('ledger_account_id', la, 'ledger_version', v));
end $$;

create or replace function bnx.cmd_set_category_tax_tag(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; cat uuid; tag text := nullif(cmd->>'tax_tag', ''); was text; v bigint;
begin
  if bnx.require(a, 2) not in ('owner','admin') then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;     -- 9110: shared by the household
  perform bnx.cra_require('tax_package');
  rc := bnx.idem_begin(a, 'set_category_tax_tag', cmd); if rc is not null then return rc; end if;
  begin cat := (cmd->>'category_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'category_id'); end;
  -- one change of a category at a time, so "unchanged" is decided on the current tag
  perform 1 from bnx.ledger_account l where l.id = cat and l.kind = 'expense'
      and exists (select 1 from bnx.category_version c where c.category_id = l.id) for update;
  if not found then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'category_id'); end if;
  if not cmd ? 'tax_tag' or (tag is not null and not exists (select 1 from bnx.tax_tag t where t.code = tag)) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'tax_tag'); end if;
  was := bnx.category_tax_tag_at(cat, 9223372036854775807);
  if was is not distinct from tag then
    return bnx.idem_end(a, 'set_category_tax_tag', cmd, jsonb_build_object('category_id', cat, 'tax_tag', tag, 'changed', false)); end if;
  v := bnx.next_version();
  insert into bnx.category_tax_tag_event(category_id, recorded_version, tag_code, recorded_by) values (cat, v, tag, a.member_id);
  perform bnx.audit(a, 'set_category_tax_tag', jsonb_build_object('category_id', cat, 'from', was, 'to', tag), cmd, v);
  return bnx.idem_end(a, 'set_category_tax_tag', cmd, jsonb_build_object('category_id', cat, 'tax_tag', tag, 'changed', true, 'ledger_version', v));
end $$;

create or replace function bnx.cmd_record_fx_quote(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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
  if bnx.actor_limited(a) and (qu <> 'EVIDENCED_SETTLEMENT' or j is null) then                                           -- 9110
    perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'a member records the settlement rate of an own entry only'); end if;     -- 9110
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

create or replace function bnx.cmd_post_transaction(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; j uuid;
        cv text;                                                                                                         -- 9050
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'post_transaction', cmd); if rc is not null then return rc; end if;
  if coalesce(cmd->>'economic_type','') in ('opening_balance','correction_reversal','correction_replacement','') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'economic_type'); end if;
  if coalesce(btrim(cmd->>'description'), '') = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'description'); end if;   -- 9040
  -- ISS-018: a direct posting may not fall inside the period of a live statement of an account it touches         -- 9050
  select string_agg(distinct bnx.statement_covering(x.id, (cmd->>'transaction_date')::date), '; ') into cv          -- 9050
    from jsonb_array_elements(case when jsonb_typeof(cmd->'lines') = 'array' then cmd->'lines' else '[]' end) l       -- 9050
    join bnx.account_currency x on x.ledger_account_id = (l->>'ledger_account_id')::uuid                                -- 9050
   where bnx.actor_can_post(a, x.id) and bnx.statement_covering(x.id, (cmd->>'transaction_date')::date) is not null;     -- 9110
                                                                                                                                                            -- 9050
  if cv is not null then perform bnx.fail('COVERED_BY_STATEMENT', 'P0409', cv); end if;                                -- 9050
  v := bnx.next_version();
  j := bnx.insert_journal(a, v, null, cmd->>'economic_type', (cmd->>'transaction_date')::date, (cmd->>'posting_date')::date,
         cmd->>'description', cmd->'lines', case when cmd ? 'original_amount' then bnx.dec(cmd, 'original_amount') end,
         cmd->>'original_currency', case when cmd ? 'settled_rate' then (cmd->>'settled_rate')::numeric end, null);
  perform bnx.audit(a, 'post_transaction', jsonb_build_object('journal_id', j), cmd, v);
  insert into bnx.outbox(topic, payload, created_version) values ('journal.posted', jsonb_build_object('journal_id', j), v);
  return bnx.idem_end(a, 'post_transaction', cmd, jsonb_build_object('journal_id', j, 'ledger_version', v, 'status', 'committed'));
end $$;

create or replace function bnx.cmd_onboarding_add_file(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; job bnx.onboarding_job; eo uuid; v bigint; st text;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'onboarding_add_file', cmd); if rc is not null then return rc; end if;
  begin select * into job from bnx.onboarding_job where id = (cmd->>'job_id')::uuid; eo := (cmd->>'evidence_object_id')::uuid;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'job_id or evidence_object_id'); end;
  if job.id is null or job.created_by <> a.member_id and not bnx.onboarding_admin(a) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if not exists (select 1 from bnx.evidence_object where id = eo)
     or (bnx.actor_limited(a) and not exists (select 1 from bnx.evidence_file ef where ef.evidence_object_id = eo                -- 9110
                                                and bnx.can_read_evidence(a.member_id, ef.id) <> 'denied')) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if exists (select 1 from bnx.onboarding_job_event e where e.job_id = job.id and e.event in ('collection_closed','cancelled')) then
    perform bnx.fail('COLLECTION_CLOSED', 'P0409'); end if;
  if exists (select 1 from bnx.source_file_state x where x.job_id = job.id and x.evidence_object_id = eo) then perform bnx.fail('ALREADY_ADDED', 'P0409'); end if;
  v := bnx.next_version();
  insert into bnx.source_file_state(job_id, evidence_object_id, seq, state, actor, recorded_version) values (job.id, eo, 1, 'SF-QUEUED', a.member_id, v);
  st := bnx.onboarding_state_at(job.id, v);
  perform bnx.audit(a, 'onboarding_add_file', jsonb_build_object('job_id', job.id, 'evidence_object_id', eo), cmd, v);
  return bnx.idem_end(a, 'onboarding_add_file', cmd, jsonb_build_object('job_state', st, 'ledger_version', v));
end $$;

create or replace function bnx.plan_approve(a bnx.actor, p_plan uuid, p_plan_hash text, p_scope_digest text, p_single boolean) returns void language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare pl record; s int; pend int; v jsonb; l jsonb; acid uuid;
begin
  select * into pl from bnx.posting_plan where id = p_plan for update;
  if not found or pl.state <> 'frozen' or not ((pl.scope->>'account_currency_id')::uuid in (select bnx.actor_visible_acs(a))) then perform                          -- 9110: not seen = unknown
     bnx.fail('PLAN_NOT_APPROVABLE', 'P0409'); end if;
  if not bnx.actor_can_post(a, (pl.scope->>'account_currency_id')::uuid) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
  -- is distinct from: an approval without the digests is a mismatch (R1 compared with <>, so missing keys passed as NULL)
  if encode(pl.plan_hash,'hex') is distinct from p_plan_hash or encode(pl.scope_digest,'hex') is distinct from p_scope_digest then
    perform bnx.fail('PLAN_DIGEST_MISMATCH', 'P0409'); end if;
  if bnx.scope_delta_exists(pl.id, pl.last_validated_version) then perform bnx.fail('PLAN_REQUIRES_REVALIDATION', 'P0409'); end if;
  if coalesce((select (value)::text::boolean from bnx.household_setting where key = 'require_dual_copy_before_approval'), false) then
    pend := bnx.plan_evidence_pending(pl.id);
    if pend > 0 then
      perform bnx.fail('PLAN_WAITING_DUAL_COPY', 'P0409', pend || ' evidence object(s) not dual_verified');
    end if;
  end if;
  -- S4B-F21: validation must have run at the frozen version and left no hold
  if pl.validated_at_version is distinct from pl.last_validated_version then perform bnx.fail('PLAN_HELD', 'P0409', 'NOT_VALIDATED'); end if;
  if cardinality(pl.hold_reasons) > 0 then perform bnx.fail('PLAN_HELD', 'P0409', array_to_string(pl.hold_reasons, ',')); end if;
  -- V-01 and V-10 again at approval (eligibility and module flags may have changed since freeze)
  -- (the whole set is re-run so a hold that appeared after freeze is reported too; the failure rolls the refresh back)
  v := bnx.intake_validate(pl.id);
  if jsonb_array_length(v->'hold_reasons') > 0 then
    perform bnx.fail('PLAN_HELD', 'P0409', (select string_agg(x, ',') from jsonb_array_elements_text(v->'hold_reasons') x)); end if;
  -- typed items: the approver must be able to post on every household account line they touch
  for l in select x from bnx.posting_plan_item i cross join lateral jsonb_array_elements(bnx.plan_item_lines(pl.id, i.payload)) x where i.plan_id = pl.id loop
    select ac.id into acid from bnx.account_currency ac where ac.ledger_account_id = (l->>'ledger_account_id')::uuid;
    if acid is not null and not bnx.actor_can_post(a, acid) then perform bnx.fail('NOT_POSTABLE', 'P0403', 'line account'); end if;
  end loop;
  update bnx.posting_plan set state = 'approved', approved_by = a.member_id, approved_at = now(), approval_tier = 'T2' where id = pl.id;
  select coalesce(max(seq),0)+1 into s from bnx.plan_event where plan_id = pl.id;
  insert into bnx.plan_event values (pl.id, s, 'approved', null, null, null, null, a.member_id, now());
  perform bnx.enqueue('plan.execute', jsonb_build_object('plan_id', pl.id));
  if p_single then
    perform bnx.audit(a, 'approve_plan', jsonb_build_object('plan_id', pl.id, 'plan_hash', p_plan_hash),
                      jsonb_build_object('plan_id', pl.id, 'plan_hash', p_plan_hash, 'scope_digest', p_scope_digest), null);
  end if;
end $$;

create or replace function bnx.cmd_approve_plan(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'approve_plan', cmd); if rc is not null then return rc; end if;
  if not exists (select 1 from bnx.posting_plan pl where pl.id = (cmd->>'plan_id')::uuid                                 -- 9110
                    and (pl.scope->>'account_currency_id')::uuid in (select bnx.actor_visible_acs(a))) then perform bnx.fail('PLAN_NOT_APPROVABLE', 'P0409'); end if;  -- 9110
  if bnx.plan_live_set((cmd->>'plan_id')::uuid) is not null then perform bnx.fail('PLAN_NOT_APPROVABLE', 'P0409', 'in an approval set'); end if; -- 9066
  if exists (select 1 from bnx.intake_transfer_pair tp where tp.out_plan = (cmd->>'plan_id')::uuid or tp.in_plan = (cmd->>'plan_id')::uuid) then  -- 9068
    perform bnx.fail('PAIR_NEEDS_SET', 'P0409'); end if;                                                               -- 9068
  perform bnx.plan_approve(a, (cmd->>'plan_id')::uuid, cmd->>'plan_hash', cmd->>'scope_digest', true);                -- 9066
  return bnx.idem_end(a, 'approve_plan', cmd, jsonb_build_object('status', 'approved_pending_activation',
         'queue_generation', (select generation from bnx.queue_state)));
end $$;

create or replace function bnx.cmd_approve_plan_set(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; ids uuid[]; p record; sid uuid := gen_random_uuid(); vnow bigint;
        h text; s int; n_re int := 0;
begin
  perform bnx.require(a, 2);
  if a.channel = 'mcp' then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403'); end if;
  rc := bnx.idem_begin(a, 'approve_plan_set', cmd); if rc is not null then return rc; end if;
  if jsonb_typeof(cmd->'plan_ids') is distinct from 'array' or jsonb_array_length(cmd->'plan_ids') not between 1 and 500 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'plan_ids: 1 to 500'); end if;
  begin
    select array_agg(distinct x::uuid order by x::uuid) into ids from jsonb_array_elements_text(cmd->'plan_ids') x;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'plan_ids');
  end;
  if cardinality(ids) <> jsonb_array_length(cmd->'plan_ids') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'plan_ids: duplicates'); end if;
  -- lock every draft in id order, then bind: the set_hash is computed for this approver and these exact versions
  perform 1 from bnx.posting_plan where id = any(ids) order by id for update;
  if (select count(*) from bnx.posting_plan pl where pl.id = any(ids) and (pl.scope->>'account_currency_id')::uuid in (select bnx.actor_visible_acs(a))) <> cardinality(ids) then   -- 9110
     perform bnx.fail('PLAN_NOT_APPROVABLE', 'P0409', 'unknown draft'); end if;
  if bnx.intake_set_problem(ids) is not null then perform bnx.fail(bnx.intake_set_problem(ids), 'P0409'); end if;     -- 9068
  h := bnx.plan_set_hash(a.member_id, ids);
  if h is distinct from cmd->>'set_hash' then perform bnx.fail('PLAN_DIGEST_MISMATCH', 'P0409', 'set_hash'); end if;
  select version into vnow from bnx.ledger_state;
  for p in select * from bnx.posting_plan where id = any(ids) order by id loop
    if bnx.plan_live_set(p.id) is not null then perform bnx.fail('PLAN_NOT_APPROVABLE', 'P0409', 'in an approval set'); end if;
    if p.state = 'frozen' then
      perform bnx.plan_approve(a, p.id, encode(p.plan_hash, 'hex'), encode(p.scope_digest, 'hex'), false);
    elsif p.state = 'sealed' and exists (select 1 from bnx.approval_set_item i where i.plan_id = p.id) then
      -- approved again after its set was invalidated: the same checks of authority and scope as a first approval
      if not bnx.actor_can_post(a, (p.scope->>'account_currency_id')::uuid) then perform bnx.fail('NOT_POSTABLE', 'P0403'); end if;
      if bnx.draft_scope_delta(p.id, (select max(s2.approved_version) from bnx.approval_set s2 join bnx.approval_set_item i2
                                         on i2.set_id = s2.id where i2.plan_id = p.id)) then
        perform bnx.fail('PLAN_REQUIRES_REVALIDATION', 'P0409'); end if;
      update bnx.posting_plan set approved_by = a.member_id, approved_at = now(), approval_tier = 'T2' where id = p.id;
      select coalesce(max(seq),0)+1 into s from bnx.plan_event where plan_id = p.id;
      insert into bnx.plan_event values (p.id, s, 'approved', null, null, null, jsonb_build_object('approval_set', sid), a.member_id, now());
      perform bnx.enqueue('plan.execute', jsonb_build_object('plan_id', p.id));
      n_re := n_re + 1;
    else
      perform bnx.fail('PLAN_NOT_APPROVABLE', 'P0409', p.id || ' ' || p.state);
    end if;
  end loop;
  insert into bnx.approval_set(id, approved_by, set_hash, approved_version, state) values (sid, a.member_id, h, vnow, 'approved');
  insert into bnx.approval_set_item(set_id, plan_id, plan_hash, scope_digest)
  select sid, p2.id, p2.plan_hash, p2.scope_digest from bnx.posting_plan p2 where p2.id = any(ids);
  perform bnx.approval_set_log(sid, 'approved', vnow, jsonb_build_object('plans', cardinality(ids), 'reapproved', n_re), a.member_id);
  perform bnx.audit(a, 'approve_plan_set', jsonb_build_object('set_id', sid, 'plans', cardinality(ids), 'set_hash', h), cmd - 'plan_ids', null);
  return bnx.idem_end(a, 'approve_plan_set', cmd, jsonb_build_object('status', 'approved_pending_activation', 'set_id', sid,
         'plans', cardinality(ids), 'reapproved', n_re, 'queue_generation', (select generation from bnx.queue_state)));
end $$;

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
-- @@CATALOG-END

reset role;
