-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9111_v2_holder_access.sql -- CR-FAM: holding an account gives access to it (BR V2.3, BR-MEM-2)
-- bnx.account_grant stays the only table that readers and writers ask (actor_visible_acs, actor_can_post: unchanged). What changes is
-- how its rows come about: the Owner reaches every account; a member who is a recorded legal owner today reaches it with entry and
-- posting; anybody else only by the Owner's word. A new account is no longer shown to every member: visibility 'household' says so.
-- NEW account_grant.source, grants_sync, actor_sole_holder
-- MODIFY (create or replace; changed lines are marked 9111)
--   cmd_create_account, cmd_record_ownership, cmd_set_grant, cmd_set_member_state, wrk_recurring_tick,
--   q_draft_get_for_confirmation

set role bnx_definer;

-- ---------------------------------------------------------------------------------------------------- where a grant comes from
-- owner: the Owner reaches every account. holder: the member is a recorded legal owner today, and the row goes when they are not.
-- creator: an administrator who opened the account. given: the Owner's own decision (cmd_set_grant, visibility 'household')
alter table bnx.account_grant add column source text not null default 'given';
alter table bnx.account_grant add constraint account_grant_source_check check (source in ('owner', 'holder', 'creator', 'given'));
update bnx.account_grant g set source = 'creator' from bnx.account a, bnx.member m
 where a.id = g.account_id and m.id = g.member_id and m.role <> 'owner' and a.created_by = g.member_id and g.granted_by = g.member_id;

-- the one place where access follows the recorded holders. p_account null: every account. Accounts of a region that is switched
-- off are left as they are (a grant may not be widened there) and are brought up to date by the next run after it is on again
create or replace function bnx.grants_sync(p_account uuid, p_date date) returns int
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare own uuid; k int; n int := 0; v bigint; d date := coalesce(p_date, (now() at time zone bnx.instance_tz())::date);
begin
  select id into own from bnx.member where role = 'owner' order by created_at limit 1;
  if own is null then return 0; end if;
  select version into v from bnx.ledger_state;
  insert into bnx.account_grant as g (member_id, account_id, can_view, can_post, granted_by, source)
  select m.id, acc.id, true, true, own, 'owner' from bnx.member m cross join bnx.account acc
   where m.role = 'owner' and (p_account is null or acc.id = p_account)
     and exists (select 1 from bnx.account_currency ac where ac.account_id = acc.id and ac.id in (select bnx.pol_enabled_acs()))
  on conflict (member_id, account_id) do update set can_view = true, can_post = true, granted_by = own, granted_at = now(), source = 'owner'
   where not (g.can_view and g.can_post and g.source = 'owner');
  get diagnostics k = row_count; n := n + k;
  insert into bnx.account_grant as g (member_id, account_id, can_view, can_post, granted_by, source)
  select distinct m.id, acc.id, true, true, own, 'holder'
    from bnx.account acc cross join lateral bnx.ownership_at(acc.id, d, v) o
    join bnx.party p on p.id = o.party_id join bnx.member m on m.id = p.member_id and m.role <> 'owner'
   where o.kind = 'legal_owner' and (p_account is null or acc.id = p_account)
     and exists (select 1 from bnx.account_currency ac where ac.account_id = acc.id and ac.id in (select bnx.pol_enabled_acs()))
  on conflict (member_id, account_id) do update set can_view = true, can_post = true, granted_by = own, granted_at = now(), source = 'holder'
   where g.source <> 'holder' or not (g.can_view and g.can_post);
  get diagnostics k = row_count; n := n + k;
  delete from bnx.account_grant g
   where g.source = 'holder' and (p_account is null or g.account_id = p_account)
     and not exists (select 1 from bnx.ownership_at(g.account_id, d, v) o join bnx.party p on p.id = o.party_id
                      where o.kind = 'legal_owner' and p.member_id = g.member_id);
  get diagnostics k = row_count; n := n + k;
  if n > 0 then
    perform bnx.audit(row(own, null, 'system', null, null)::bnx.actor, 'grants_sync',
                      jsonb_build_object('account_id', p_account, 'on', d, 'changed', n), '{}', null);
  end if;
  return n;
end $$;

-- may this member say who holds the account? Only when it is theirs alone, today and in everything another person recorded:
-- the holder of a joint account cannot move shares, and nobody becomes a holder by their own word
create or replace function bnx.actor_sole_holder(a bnx.actor, p_account uuid) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select exists (select 1 from bnx.ownership_at(p_account, (now() at time zone bnx.instance_tz())::date, 9223372036854775807) o
                  where o.kind = 'legal_owner' and o.party_id in (select bnx.actor_own_persons(a)))
     and not exists (select 1 from bnx.ownership_at(p_account, (now() at time zone bnx.instance_tz())::date, 9223372036854775807) o
                      where o.kind = 'legal_owner' and not o.party_id in (select bnx.actor_own_persons(a)))
     and not exists (select 1 from bnx.account_ownership_event e
                      where e.account_id = p_account and e.actor <> a.member_id and not e.party_id in (select bnx.actor_own_persons(a))) $$;

create or replace function bnx.cmd_create_account(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; acc uuid := gen_random_uuid(); inst uuid; cur text; ins record;
        la uuid; acid uuid; res jsonb := '[]'; v bigint; kind text := cmd->>'kind'; lkind text; vis text := coalesce(cmd->>'visibility','private');         -- 9111: was household
        region text; tz text; role text; me uuid;                                                                          -- 9111
begin
  role := bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'create_account', cmd); if rc is not null then return rc; end if;
  if coalesce(kind, '') not in ('bank_deposit','cash','e_wallet','credit_card','investment','loan_payable','loan_receivable','other_asset')  -- 9039
     or vis not in ('household','private') or coalesce(cmd->>'label','') = ''
     or jsonb_typeof(cmd->'currencies') is distinct from 'array' or jsonb_array_length(cmd->'currencies') = 0 then           -- 9039
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account');
  end if;
  if cmd ? 'institution' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'institution_id or institution_code required (free-text institutions are not accepted)'); end if;
  if cmd ? 'institution_id' then
    inst := (cmd->>'institution_id')::uuid;
  elsif cmd ? 'institution_code' then
    select id into inst from bnx.institution where code = cmd->>'institution_code';
    if inst is null then perform bnx.fail('INSTITUTION_NOT_ELIGIBLE', 'P0422', 'unknown code'); end if;
  end if;
  if kind in ('cash','other_asset') then
    region := coalesce(cmd->>'region_scope', 'NONE');
    if inst is not null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'cash/other_asset take no institution'); end if;
  else
    if inst is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'institution required'); end if;
    select * into ins from bnx.institution where id = inst;
    if not found or ins.status not in ('ACTIVE_SEED','VERIFIED_ACTIVE') then perform bnx.fail('INSTITUTION_NOT_ELIGIBLE', 'P0422'); end if;
    region := bnx.region_of_jurisdiction(ins.jurisdiction);
    if region is null then
      -- providers without a jurisdiction (wallets, networks): the account's region is declared (F-C2-05)
      region := cmd->>'region_scope';
    end if;
  end if;
  if region is null or region = 'UNKNOWN' or region !~ '^(CA|CN|HK|NONE|OTHER:[A-Z]{2})$' then
    perform bnx.fail('JURISDICTION_REQUIRED', 'P0422'); end if;
  -- 9111: an account that is in the ledger already is not opened a second time by a member, who may not see it: its existence is
  -- all they learn (as in cmd_propose_account_from_statement)
  if role = 'member' and vis = 'household' then
    perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'only the Owner shows an account to everybody'); end if;
  if role = 'member' and inst is not null and length(bnx.reference_last4(cmd->>'masked_display', null)) = 4 and exists (
       select 1 from jsonb_array_elements_text(cmd->'currencies') c
        cross join lateral bnx.account_candidates(inst, c, bnx.reference_last4(cmd->>'masked_display', null))) then
    perform bnx.fail('ACCOUNT_EXISTS', 'P0409'); end if;
  if region = 'NONE' and kind not in ('cash','other_asset') then perform bnx.fail('JURISDICTION_REQUIRED', 'P0422', 'NONE is for cash/other assets'); end if;
  tz := coalesce((bnx.financial_policy_current()).household_timezone, 'America/Toronto');
  v := bnx.next_version();
  insert into bnx.account(id, kind, institution_id, label, reference_kind, reference_display, visibility, timezone, origin, state, created_by,
                          number_fingerprint, managed_reference, masked_display, region_scope)
  values (acc, kind, inst, cmd->>'label', case when cmd ? 'masked_display' then 'masked_number' else 'managed' end, cmd->>'masked_display',
          vis, tz, 'manual', 'active', a.member_id, decode(cmd->>'number_fingerprint', 'hex'), cmd->>'managed_reference',
          cmd->>'masked_display', region);
  if inst is not null then
    insert into bnx.account_institution_event(account_id, institution_id, reason, effective_from, recorded_version, actor_member_id)
    values (acc, inst, 'INITIAL', current_date, v, a.member_id);
  end if;
  lkind := case when kind in ('credit_card','loan_payable') then 'liability' else 'asset' end;
  for cur in select jsonb_array_elements_text(cmd->'currencies') loop
    if not exists (select 1 from bnx.currency where code = cur) then perform bnx.fail('UNKNOWN_CURRENCY', 'P0422', cur); end if;
    la := gen_random_uuid(); acid := gen_random_uuid();
    insert into bnx.ledger_account values (la, lkind, cur, (cmd->>'label') || ' ' || cur);
    insert into bnx.account_currency values (acid, acc, cur, la);
    res := res || jsonb_build_object('account_currency_id', acid, 'currency', cur, 'ledger_account_id', la);
  end loop;
  -- 9111: a member opens an account in their own name, from the start; the Owner records the holders of the others
  if role = 'member' then
    select p.id into me from bnx.party p where p.member_id = a.member_id and p.kind = 'person' order by p.id limit 1;
    if me is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'no person is recorded for this member'); end if;
    insert into bnx.account_ownership_event(id, account_id, party_id, kind, event, share, effective_from, evidence_kind, recorded_version, actor)
    values (gen_random_uuid(), acc, me, 'legal_owner', 'set', 100, date '1900-01-01', 'member_declared', v, a.member_id);
  elsif role <> 'owner' then
    insert into bnx.account_grant(member_id, account_id, can_view, can_post, granted_by, source) values (a.member_id, acc, true, true, a.member_id, 'creator');
  end if;
  perform bnx.grants_sync(acc, null);
  if vis = 'household' then                                          -- the Owner's word: everybody may look at it
    insert into bnx.account_grant(member_id, account_id, can_view, can_post, granted_by, source)
    select m.id, acc, true, false, a.member_id, 'given' from bnx.member m where m.state = 'active' on conflict do nothing;
  end if;
  insert into bnx.account_event values (acc, 1, 'created', jsonb_build_object('label', cmd->>'label', 'visibility', vis), v, a.member_id, now());
  perform bnx.audit(a, 'create_account', jsonb_build_object('account_id', acc, 'institution_id', inst, 'region_scope', region), cmd, v);
  return bnx.idem_end(a, 'create_account', cmd, jsonb_build_object('account_id', acc, 'account_currencies', res, 'ledger_version', v,
                      'region_scope', region));
end $$;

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
       or (role <> 'owner' and not (e->>'party_id')::uuid in (select bnx.actor_persons(a))) then            -- 9111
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

create or replace function bnx.cmd_set_grant(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v boolean := coalesce((cmd->>'can_view')::boolean, false);
        p boolean := coalesce((cmd->>'can_post')::boolean, false); role text; acc record;
begin
  role := bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'set_grant', cmd); if rc is not null then return rc; end if;
  if p and not v then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'can_post requires can_view'); end if;
  select * into acc from bnx.account where id = (cmd->>'account_id')::uuid;
  -- 9111 (BR-MEM-2): the Owner decides who else sees an account; an administrator does so for the accounts they see, never for
  -- themselves. The Owner's access and a recorded holder's cannot be taken away here: the holder record decides
  if role not in ('owner','admin') then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  if acc.id is null or not exists (select 1 from bnx.member where id = (cmd->>'member_id')::uuid)
     or (role <> 'owner' and ((cmd->>'member_id')::uuid = a.member_id
          or not exists (select 1 from bnx.account_grant g where g.member_id = a.member_id and g.account_id = acc.id and g.can_view)))
     then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if not (v and p) and exists (select 1 from bnx.member m where m.id = (cmd->>'member_id')::uuid and m.role = 'owner') then
    perform bnx.fail('OWNER_ACCESS', 'P0409', 'the Owner reaches every account'); end if;
  if not (v and p) and exists (select 1 from bnx.account_grant g where g.member_id = (cmd->>'member_id')::uuid and g.account_id = acc.id
                                  and g.source = 'holder') then
    perform bnx.fail('HOLDER_ACCESS', 'P0409', 'the member is a recorded holder: change the holders instead'); end if;
  if v then
    insert into bnx.account_grant(member_id, account_id, can_view, can_post, granted_by)
    values ((cmd->>'member_id')::uuid, (cmd->>'account_id')::uuid, v, p, a.member_id)
    on conflict (member_id, account_id) do update set can_view = excluded.can_view, can_post = excluded.can_post,
       granted_by = excluded.granted_by, granted_at = now()
       where account_grant.source not in ('owner', 'holder');                                                 -- 9111
  else
    delete from bnx.account_grant where member_id = (cmd->>'member_id')::uuid and account_id = (cmd->>'account_id')::uuid;
  end if;
  perform bnx.audit(a, 'set_grant', jsonb_build_object('member_id', cmd->>'member_id', 'account_id', cmd->>'account_id',
          'can_view', v, 'can_post', p), cmd, null);
  return bnx.idem_end(a, 'set_grant', cmd, jsonb_build_object('can_view', v, 'can_post', p));
end $$;

create or replace function bnx.cmd_set_member_state(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb;
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'set_member_state', cmd); if rc is not null then return rc; end if;
  if cmd->>'state' not in ('active','suspended') or (cmd->>'member_id')::uuid = a.member_id then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'state'); end if;
  update bnx.member set state = cmd->>'state' where id = (cmd->>'member_id')::uuid and role <> 'owner';
  if not found then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if cmd->>'state' = 'suspended' then
    update bnx.member_session set revoked_at = now() where member_id = (cmd->>'member_id')::uuid and revoked_at is null;
    update bnx.ai_connection set revoked_at = now() where member_id = (cmd->>'member_id')::uuid and revoked_at is null;
  else perform bnx.grants_sync(null, null);                                                                -- 9111
  end if;
  perform bnx.audit(a, 'set_member_state', jsonb_build_object('member_id', cmd->>'member_id', 'state', cmd->>'state'), cmd, null);
  return bnx.idem_end(a, 'set_member_state', cmd, jsonb_build_object('status', cmd->>'state'));
end $$;

create or replace function bnx.wrk_recurring_tick(p jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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
  perform bnx.grants_sync(null, ld);                                  -- 9111: a holder change with a later date takes effect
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

create or replace function bnx.q_draft_get_for_confirmation(cred jsonb, q jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); pl record;
        acc record;                                                                                                        -- 9045
        posted_v bigint; posted_t timestamptz; sup uuid;                                                                                         -- 9048
begin
  perform bnx.require(a, 0);                                                                                             -- 9054
  select * into pl from bnx.posting_plan where id = (q->>'plan_id')::uuid;
  -- 9054: any draft of an account the caller may see, whoever prepared it (an AI connection sees only its consented accounts)
  if not found or not ((pl.scope->>'account_currency_id')::uuid in (select bnx.actor_visible_acs(a))) then              -- 9054
    perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  -- 9048 (F-LIVE-10): what the state means, with the evidence, so that no host reads a posted draft as pending           -- 9048
  select b.activated_version, b.activated_at into posted_v, posted_t from bnx.posting_batch b                            -- 9048
   where b.plan_id = pl.id and b.activated_version is not null order by b.activated_at desc limit 1;                       -- 9048
  select s.id into sup from bnx.posting_plan s where s.supersedes_plan_id = pl.id order by s.created_at desc limit 1;      -- 9048
  select ac.id, ac.currency, x.label, x.masked_display into acc from bnx.account_currency ac                                -- 9045
    join bnx.account x on x.id = ac.account_id where ac.id = (pl.scope->>'account_currency_id')::uuid;                     -- 9045
  return jsonb_build_object('plan_id', pl.id, 'kind', pl.kind, 'state', pl.state, 'plan_hash', encode(pl.plan_hash, 'hex'),
    'scope_digest', encode(pl.scope_digest, 'hex'), 'validation_result', pl.validation_result, 'hold_reasons', to_jsonb(pl.hold_reasons),
    'created_by', pl.created_by, 'origin_channel', pl.origin_channel,
    'approved_at', pl.approved_at, 'posted', pl.state = 'activated', 'posted_ledger_version', posted_v,                    -- 9048
    -- 9111 (Owner, 2026-12-25 05:47 UTC): the holder and the Owner both have the draft; who confirmed or rejected it is shown to the other
    'decided_by', (select m.display_name from bnx.member m where m.id = coalesce(pl.approved_by,                            -- 9111
       case when pl.state = 'void' then (select e.actor from bnx.plan_event e where e.plan_id = pl.id and e.event = 'voided' order by e.seq desc limit 1) end)),  -- 9111
    'posted_at', posted_t,                                                                                                 -- 9048
    'superseded_by', sup,                                                                                                  -- 9048
    'awaiting_approval', pl.state = 'frozen',                                                                              -- 9048
    'state_meaning', case pl.state                                                                                         -- 9048
      when 'frozen' then case when cardinality(pl.hold_reasons) = 0 then 'Not posted. Waiting for a member to approve it in the Balnexa app.'  -- 9048
                              else 'Not posted. On hold: it cannot be approved until the holds are resolved.' end          -- 9048
      when 'approved' then 'Approved in the Balnexa app; posting is pending and it is not visible in balances yet. Do not ask for approval again.'  -- 9048
      when 'executing' then 'Approved in the Balnexa app; posting is in progress and it is not visible in balances yet. Do not ask for approval again.'  -- 9048
      when 'sealed' then 'Approved in the Balnexa app; posting is in progress and it is not visible in balances yet. Do not ask for approval again.'  -- 9048
      when 'activated' then 'Approved and posted: it is in the ledger and visible in balances. Nothing is left to approve.'  -- 9048
      when 'superseded' then 'Replaced by a newer version (superseded_by); this version will never be posted.'          -- 9048
      when 'stale' then 'Not posted: the ledger changed after approval, so it will not be posted as approved. A member must approve the current version again in the app.'  -- 9048
      when 'suspended' then 'Not posted: suspended. Only a member can resume or withdraw it in the app.'                  -- 9048
      when 'void' then 'Withdrawn or void; it will never be posted.'                                                       -- 9048
      else 'Not posted.' end,                                                                                              -- 9048
    'account_currency_id', acc.id, 'account_label', acc.label, 'account_currency', acc.currency,                         -- 9045
    'account_reference_display', acc.masked_display, 'statement', pl.scope->'statement',                                -- 9045
    'items', (select jsonb_agg(jsonb_build_object('seq', i.seq, 'payload', i.payload, 'economic_type', bnx.plan_item_economic_type(i.payload),
                                                  'lines', (select jsonb_agg(l || jsonb_build_object(                     -- 9045
                                                     'ledger_account_name', bnx.ledger_account_display(l->>'ledger_account_id', 'en'),  -- 9045
                                                     'ledger_account_name_zh', bnx.ledger_account_display(l->>'ledger_account_id', 'zh')) -- 9045
                                                     order by n)                                                          -- 9045
                                                     from jsonb_array_elements(bnx.plan_item_lines(pl.id, i.payload)) with ordinality e(l, n))) -- 9045
                                  order by i.seq)
                from bnx.posting_plan_item i where i.plan_id = pl.id),
    'approvable_by_me', a.channel = 'pwa' and bnx.actor_can_post(a, (pl.scope->>'account_currency_id')::uuid)
                        and pl.state = 'frozen' and cardinality(pl.hold_reasons) = 0,
    -- 9046: a member who could approve the account may review a statement draft line by line (category, reviewed)
    'reviewable_by_me', a.channel = 'pwa' and pl.scope ? 'statement' and pl.state = 'frozen'                              -- 9046
                        and bnx.actor_can_post(a, (pl.scope->>'account_currency_id')::uuid));                              -- 9046
end $$;

-- the Owner reaches every account from now on
select bnx.grants_sync(null, null);

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_record_ownership(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_ownership","description":"command record_ownership","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"events":{"type":"array"},"evidence_kind":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_ownership","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_ownership","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
