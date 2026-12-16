-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9069_v2_single_approval_scope.sql -- Owner decision 2026-12-16 on finding F-INT4-1 (docs/v2/WP4_Batch_Confirmation.md):
-- a draft approved on its own gets the same in-scope check as a draft approved in a set. Statement drafts submitted by an
-- AI host hold no scope claims, so bnx.scope_delta_exists never saw an opening revision, a new visible journal or a
-- confirmed posting date in their period between validation and activation. Both worker steps now use
-- bnx.draft_scope_delta (9066), which adds those three facts read from the draft's own account-currency and period:
--   MODIFY bnx.wrk_activate_plan (9066): such a change -> 'revalidation_required' (no writes).            "-- 9069"
--   MODIFY bnx.wrk_revalidate_plan (0108): such a change -> the draft becomes stale; a new approval is needed (TR-13). "-- 9069"
-- No catalog change. Test: AT-BR-INT-4 variant `binding`, section single (tests/py/br_cases_int4.py).
set role bnx_definer;

create or replace function bnx.wrk_activate_plan(p_plan uuid) returns text
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare pl record; b uuid; v bigint; s int; ap bnx.actor; sid uuid;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.ledger'));
  -- 9066: a draft of an approval set is activated only with its set, at one version
  sid := bnx.plan_live_set(p_plan);                                                                                     -- 9066
  if sid is not null then return bnx.plan_set_activate(sid); end if;                                                    -- 9066
  select * into pl from bnx.posting_plan where id = p_plan for update;
  if not found or pl.state <> 'sealed' then return coalesce(pl.state, 'not_found'); end if;
  -- 9066: a sealed draft of a closed set waits for a new set approval; it is never activated alone
  if exists (select 1 from bnx.approval_set_item i where i.plan_id = p_plan) then return 'awaiting_approval'; end if;    -- 9066
  -- fail closed (INV-43): any unvalidated fact in scope → no writes at all
  -- 9069 (F-INT4-1): also a draft without scope claims (a statement draft): its own account-currency and period
  if bnx.draft_scope_delta(p_plan, pl.last_validated_version) then return 'revalidation_required'; end if;               -- 9069
  ap := row(pl.approved_by, null, 'pwa', null, array['post'])::bnx.actor;
  -- F-C4-21: serialise with concurrent revocations of the approver's authority
  perform 1 from bnx.member m where m.id = pl.approved_by for share;
  perform 1 from bnx.account_grant g
   where g.member_id = pl.approved_by
     and g.account_id in (select ac.account_id from bnx.account_currency ac
                           where ac.id = (pl.scope->>'account_currency_id')::uuid
                              or ac.ledger_account_id in (select (l->>'ledger_account_id')::uuid
                                                            from bnx.posting_plan_item i
                                                            cross join lateral jsonb_array_elements(case when i.payload ? 'lines'
                                                                             then i.payload->'lines' else '[]'::jsonb end) l
                                                           where i.plan_id = p_plan))
   order by g.account_id for share of g;
  if not bnx.actor_can_post(ap, (pl.scope->>'account_currency_id')::uuid) then return 'revalidation_required'; end if;
  if exists (select 1 from bnx.posting_plan_item i
               cross join lateral jsonb_array_elements(case when i.payload ? 'lines' then i.payload->'lines' else '[]'::jsonb end) l
               join bnx.account_currency x on x.ledger_account_id = (l->>'ledger_account_id')::uuid
              where i.plan_id = p_plan and not bnx.actor_can_post(ap, x.id)) then
    perform bnx.plan_terminate(p_plan, 'suspended', 'approver no longer authorized on a line account at activation');
    return 'suspended';
  end if;
  v := bnx.next_version();
  perform bnx.plan_activate_at(p_plan, v);                                                                              -- 9066
  return 'activated';
end $$;

create or replace function bnx.wrk_revalidate_plan(p_plan uuid) returns text
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare pl record; ap bnx.actor;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select * into pl from bnx.posting_plan where id = p_plan for update;
  if not found or pl.state not in ('approved','executing','sealed') then return coalesce(pl.state, 'not_found'); end if;
  ap := row(pl.approved_by, null, 'pwa', null, array['post'])::bnx.actor;
  if not bnx.actor_can_post(ap, (pl.scope->>'account_currency_id')::uuid) then
    perform bnx.plan_terminate(p_plan, 'suspended', 'approver no longer authorized'); return 'suspended';
  end if;
  if bnx.draft_scope_delta(p_plan, pl.last_validated_version) then                                                     -- 9069
    perform bnx.plan_terminate(p_plan, 'stale', 'scope changed after approval; new approval required'); return 'stale';
  end if;
  return pl.state;
end $$;

reset role;
