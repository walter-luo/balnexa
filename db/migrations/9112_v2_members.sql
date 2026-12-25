-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9112_v2_members.sql -- CR-FAM: the Owner defines family members by name, account type and Gmail address (BR V2.4, BR-MEM-3)
-- A defined member waits 14 days for the first sign-in with the verified address; that sign-in binds Google's permanent account
-- number (sub), which alone identifies the member afterwards. The Owner renews or cancels the entry. Standard (Canada) limits what
-- a member opens or is recorded to hold; changing the type deletes nothing. The address is kept in bnx.member_invite only: no audit
-- subject, no receipt and no error text carries it.
-- NEW member.account_type, ai_host, ai_note; member_invite; gmail_key, gmail_blanked, account_type_allows, member_invite_open, member_accept;
--     cmd_define_member, cmd_change_member, cmd_member_invite, q_members
-- MODIFY (create or replace; changed lines are marked 9112)
--   authn_begin_session, cmd_set_member_state, cmd_create_account, cmd_record_ownership, cmd_propose_account_from_statement

set role bnx_definer;

-- ---------------------------------------------------------------------------------------------------- the member record
-- account_type limits which accounts a member opens or holds (Standard: Canada and CAD); it never touches what is recorded.
-- ai_host is the person's own choice of AI, ai_note their own words about the account used there (a note, never a checked value)
alter table bnx.member drop constraint member_state_check;
alter table bnx.member add constraint member_state_check check (state in ('active', 'suspended', 'removed', 'invited', 'cancelled'));
alter table bnx.member add column account_type text not null default 'international'
  constraint member_account_type_check check (account_type in ('standard', 'international'));
alter table bnx.member add column ai_host text not null default 'claude' constraint member_ai_host_check check (ai_host in ('claude', 'chatgpt'));
alter table bnx.member add column ai_note text constraint member_ai_note_check check (length(ai_note) between 1 and 120);
alter table bnx.member add constraint member_owner_international check (role <> 'owner' or account_type = 'international');

-- one row per entry of a Gmail address. An address belongs to one member: open (waiting) or used (it signed in once)
create table bnx.member_invite(
  id uuid primary key default gen_random_uuid(), member_id uuid not null references bnx.member,
  gmail text not null check (length(gmail) between 6 and 254), gmail_key text not null,
  state text not null check (state in ('open', 'used', 'cancelled', 'replaced')),
  created_by uuid not null references bnx.member, created_at timestamptz not null default now(), expires_at timestamptz not null,
  closed_at timestamptz, check ((state = 'open') = (closed_at is null)));
create unique index member_invite_address on bnx.member_invite(gmail_key) where state in ('open', 'used');
create unique index member_invite_member on bnx.member_invite(member_id) where state = 'open';
insert into bnx.table_class values ('member_invite', 'M');
insert into bnx.clean_start_class(table_name, disposition, business, reason) values
  ('bnx.member_invite', 'KEEP', false, 'the Gmail addresses the Owner entered for members are configuration');

-- the comparable form of an address: Google ignores capital letters, and in its own domain dots and everything after '+'.
-- null: not an address
create or replace function bnx.gmail_key(p text) returns text
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case when x !~ '^[a-z0-9._%+''-]{1,64}@([a-z0-9-]+\.)+[a-z]{2,24}$' then null
              when split_part(x, '@', 2) in ('gmail.com', 'googlemail.com')
                then nullif(replace(split_part(split_part(x, '@', 1), '+', 1), '.', ''), '') || '@gmail.com'
              else x end from (select lower(btrim(p)) x) t $$;

-- may a member of this type hold an account of this region and these currencies?
create or replace function bnx.account_type_allows(p_member uuid, p_region text, p_currencies text[]) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select not exists (select 1 from bnx.member m where m.id = p_member and m.account_type = 'standard')
      or (coalesce(p_region, 'UNKNOWN') in ('CA', 'NONE') and p_currencies <@ array['CAD']) $$;

-- the command as the idempotency check and its guards see it: the address stands as its digest, so it is kept nowhere but in
-- bnx.member_invite, and an address with nine digits in a row is not taken for a government number
create or replace function bnx.gmail_blanked(p_cmd jsonb) returns jsonb
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select (p_cmd - 'gmail') || case when p_cmd->>'gmail' is null then '{}'::jsonb
                                   else jsonb_build_object('gmail_sha256', encode(bnx.h(lower(btrim(p_cmd->>'gmail'))), 'hex')) end $$;

-- opens the entry of an address: 14 days. The address itself goes into no audit subject and no error text
create or replace function bnx.member_invite_open(p_member uuid, p_gmail text, p_by uuid) returns timestamptz
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare k text := bnx.gmail_key(p_gmail); x timestamptz := now() + interval '14 days';
begin
  if k is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'gmail'); end if;
  update bnx.member_invite set state = 'replaced', closed_at = now() where member_id = p_member and state = 'open';
  begin
    insert into bnx.member_invite(member_id, gmail, gmail_key, state, created_by, expires_at) values (p_member, btrim(p_gmail), k, 'open', p_by, x);
  exception when unique_violation then perform bnx.fail('GMAIL_IN_USE', 'P0409', 'the address belongs to another member'); end;
  return x;
end $$;

-- ---------------------------------------------------------------------------------------------------- the Owner's commands
create or replace function bnx.cmd_define_member(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; m uuid := gen_random_uuid(); nm text := btrim(coalesce(cmd->>'display_name', ''));
        p record; x timestamptz; pid uuid;
begin
  if bnx.require(a, 3) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner defines family members'); end if;
  rc := bnx.idem_begin(a, 'define_member', bnx.gmail_blanked(cmd)); if rc is not null then return rc; end if;
  if length(nm) not between 1 and 120 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'display_name'); end if;
  if coalesce(cmd->>'account_type', '') not in ('standard', 'international') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_type'); end if;
  if coalesce(cmd->>'ai_host', 'claude') not in ('claude', 'chatgpt') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ai_host'); end if;
  if length(btrim(cmd->>'ai_note')) > 120 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ai_note'); end if;
  if bnx.gmail_key(cmd->>'gmail') is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'gmail'); end if;
  if nullif(cmd->>'party_id', '') is not null then
    select * into p from bnx.party where id::text = cmd->>'party_id' and kind = 'person' for update;
    if not found or p.member_id is not null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'party_id'); end if;
    pid := p.id;
  elsif coalesce(cmd->>'new_person', 'false') <> 'true' then
    -- the household may know this person already as a holder or taxpayer: a second person of the same name would see none of it
    if exists (select 1 from bnx.party q where q.kind = 'person' and q.member_id is null and q.normalized_name = lower(nm)) then
      perform bnx.fail('PERSON_EXISTS', 'P0409', 'a person with this name is recorded: choose that person, or say that this is somebody else'); end if;
  end if;
  insert into bnx.member(id, display_name, role, state, account_type, ai_host, ai_note)
  values (m, nm, 'member', 'invited', cmd->>'account_type', coalesce(cmd->>'ai_host', 'claude'), nullif(btrim(cmd->>'ai_note'), ''));
  if pid is null then
    insert into bnx.party(id, kind, display_name, normalized_name, member_id, created_by)
    values (gen_random_uuid(), 'person', nm, lower(nm), m, a.member_id) returning id into pid;
  else update bnx.party set member_id = m where id = pid; end if;
  x := bnx.member_invite_open(m, cmd->>'gmail', a.member_id);
  perform bnx.audit(a, 'define_member', jsonb_build_object('member_id', m, 'party_id', pid, 'account_type', cmd->>'account_type'), cmd - 'gmail' - 'ai_note', null);
  return bnx.idem_end(a, 'define_member', bnx.gmail_blanked(cmd), jsonb_build_object('member_id', m, 'party_id', pid, 'state', 'invited', 'expires_at', x));
end $$;

create or replace function bnx.cmd_change_member(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; m record; nm text := nullif(btrim(coalesce(cmd->>'display_name', '')), '');
begin
  if bnx.require(a, 3) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner changes family members'); end if;
  rc := bnx.idem_begin(a, 'change_member', cmd); if rc is not null then return rc; end if;
  select * into m from bnx.member where id::text = cmd->>'member_id' and state not in ('cancelled', 'removed') for update;
  if not found then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if length(nm) > 120 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'display_name'); end if;
  if coalesce(cmd->>'account_type', m.account_type) not in ('standard', 'international')
     or (m.role = 'owner' and coalesce(cmd->>'account_type', 'international') <> 'international') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_type'); end if;
  if nm is null and nullif(cmd->>'account_type', '') is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'nothing to change'); end if;
  update bnx.member set display_name = coalesce(nm, display_name), account_type = coalesce(cmd->>'account_type', account_type) where id = m.id;
  if nm is not null then
    update bnx.party set display_name = nm, normalized_name = lower(nm) where member_id = m.id and kind = 'person'; end if;
  perform bnx.audit(a, 'change_member', jsonb_build_object('member_id', m.id, 'account_type', coalesce(cmd->>'account_type', m.account_type),
                    'renamed', nm is not null), cmd, null);
  -- accounts already held outside a Standard member's limit stay as they are and are named to the Owner
  return bnx.idem_end(a, 'change_member', cmd, jsonb_build_object('member_id', m.id, 'account_type', coalesce(cmd->>'account_type', m.account_type),
    'accounts_outside', (select count(distinct acc.id) from bnx.account_grant g join bnx.account acc on acc.id = g.account_id
       where g.member_id = m.id and g.source = 'holder' and acc.state = 'active' and not bnx.account_type_allows(m.id, acc.region_scope,
             (select array_agg(ac.currency::text) from bnx.account_currency ac where ac.account_id = acc.id)))));
end $$;

create or replace function bnx.cmd_member_invite(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; m record; act text := cmd->>'action'; x timestamptz; g text;
begin
  if bnx.require(a, 3) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner invites family members'); end if;
  rc := bnx.idem_begin(a, 'member_invite', bnx.gmail_blanked(cmd)); if rc is not null then return rc; end if;
  if coalesce(act, '') not in ('renew', 'cancel') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'action'); end if;
  select * into m from bnx.member where id::text = cmd->>'member_id' for update;
  if not found then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if m.state <> 'invited' then perform bnx.fail('INVITE_NOT_OPEN', 'P0409', m.state); end if;
  if act = 'renew' then
    select i.gmail into g from bnx.member_invite i where i.member_id = m.id and i.state = 'open';
    x := bnx.member_invite_open(m.id, coalesce(nullif(cmd->>'gmail', ''), g), a.member_id);
  else
    -- the person stays in the ledger (holder, taxpayer) and can be chosen again; only the member ends
    update bnx.member_invite set state = 'cancelled', closed_at = now() where member_id = m.id and state = 'open';
    update bnx.member set state = 'cancelled' where id = m.id;
    update bnx.party set member_id = null where member_id = m.id;
    perform bnx.grants_sync(null, null);
  end if;
  perform bnx.audit(a, 'member_invite', jsonb_build_object('member_id', m.id, 'action', act), cmd - 'gmail', null);
  return bnx.idem_end(a, 'member_invite', bnx.gmail_blanked(cmd), jsonb_strip_nulls(jsonb_build_object('member_id', m.id,
           'state', case act when 'renew' then 'invited' else 'cancelled' end, 'expires_at', x)));
end $$;

-- the members with everything the Owner manages, and the recorded persons who are not members yet
create or replace function bnx.q_members(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  if bnx.require(a, 3) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner manages family members'); end if;
  return jsonb_build_object(
    'members', (select coalesce(jsonb_agg(jsonb_build_object('member_id', m.id, 'display_name', m.display_name, 'role', m.role, 'state', m.state,
        'account_type', m.account_type, 'ai_host', m.ai_host, 'ai_note', m.ai_note,
        'party_id', (select p.id from bnx.party p where p.member_id = m.id and p.kind = 'person' order by p.id limit 1),
        'gmail', i.gmail, 'invite_state', case when i.state = 'open' and i.expires_at <= now() then 'expired' else i.state end,
        'expires_at', case when i.state = 'open' then i.expires_at end,
        'last_sign_in', (select max(s.created_at) from bnx.member_session s where s.member_id = m.id),
        'connections', (select count(*) from bnx.ai_connection c where c.member_id = m.id and c.revoked_at is null),
        'accounts_held', (select count(*) from bnx.account_grant g where g.member_id = m.id and g.source = 'holder'))
        order by m.role <> 'owner', m.created_at, m.id), '[]')
      from bnx.member m
      left join lateral (select v.* from bnx.member_invite v where v.member_id = m.id and v.state in ('open', 'used') order by v.created_at desc limit 1) i on true
     where m.state not in ('cancelled', 'removed')),
    'persons', (select coalesce(jsonb_agg(jsonb_build_object('party_id', p.id, 'display_name', p.display_name) order by p.normalized_name, p.id), '[]')
      from bnx.party p where p.kind = 'person' and p.member_id is null));
end $$;

insert into bnx.function_scope(function_name, scope, legacy_read, legacy_propose, needs_ac_subset, note) values
  ('cmd_define_member', null, false, false, false, 'app only (Owner)'),
  ('cmd_change_member', null, false, false, false, 'app only (Owner)'),
  ('cmd_member_invite', null, false, false, false, 'app only (Owner)'),
  ('q_members', null, false, false, false, 'app only (Owner)');

-- ---------------------------------------------------------------------------------------------------- the first sign-in
-- The claims are those of a Google ID token the Gateway has verified. The address counts once, and only when Google answers for
-- it: an address of Google's own domain, or of the Workspace domain named in hd. From then on sub identifies the person
create or replace function bnx.member_accept(claims jsonb) returns uuid
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare k text := bnx.gmail_key(claims->>'email'); i record;
begin
  if k is null or coalesce((claims->>'email_verified')::boolean, false) is not true
     or not (split_part(k, '@', 2) = 'gmail.com' or split_part(k, '@', 2) = lower(coalesce(claims->>'hd', '')))
     or exists (select 1 from bnx.member_identity x where x.sub = claims->>'sub') then return null; end if;
  select v.* into i from bnx.member_invite v join bnx.member m on m.id = v.member_id
   where v.gmail_key = k and v.state = 'open' and v.expires_at > now() and m.state = 'invited' for update of v, m;
  if not found then return null; end if;
  update bnx.member_invite set state = 'used', closed_at = now() where id = i.id;
  update bnx.member set state = 'active' where id = i.member_id;
  insert into bnx.member_identity values ('https://accounts.google.com', claims->>'sub', i.member_id);
  perform bnx.grants_sync(null, null);
  perform bnx.audit(row(i.member_id, null, 'auth', null, null)::bnx.actor, 'member_accept', jsonb_build_object('member_id', i.member_id, 'invite_id', i.id), '{}', null);
  return i.member_id;
end $$;

create or replace function bnx.authn_begin_session(claims jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare m uuid; tok text := bnx.new_secret(); sid uuid := gen_random_uuid();
begin
  if claims->>'iss' not in ('https://accounts.google.com', 'accounts.google.com')
     or coalesce((claims->>'email_verified')::boolean, false) is not true or coalesce(claims->>'sub','') = '' then
    perform bnx.fail('UNAUTHENTICATED', 'P0401');
  end if;
  select i.member_id into m from bnx.member_identity i join bnx.member mm on mm.id = i.member_id and mm.state = 'active'
   where i.iss = 'https://accounts.google.com' and i.sub = claims->>'sub';
  if m is null then m := bnx.member_accept(claims); end if;                                                 -- 9112: the first sign-in of an invited member
  if m is null then perform bnx.fail('UNAUTHENTICATED', 'P0401'); end if;
  insert into bnx.member_session(id, member_id, token_sha256, absolute_expires_at) values (sid, m, bnx.h(tok), now() + interval '90 days');
  perform bnx.audit(row(m, null, 'auth', sid, null)::bnx.actor, 'authn_begin_session', jsonb_build_object('session_id', sid), '{}', null);
  return jsonb_build_object('session_token', tok, 'member_id', m, 'session_id', sid);
end $$;

create or replace function bnx.cmd_set_member_state(cred jsonb, cmd jsonb) returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb;
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'set_member_state', cmd); if rc is not null then return rc; end if;
  if cmd->>'state' not in ('active','suspended') or (cmd->>'member_id')::uuid = a.member_id then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'state'); end if;
  update bnx.member set state = cmd->>'state' where id = (cmd->>'member_id')::uuid and role <> 'owner'
     and state in ('active', 'suspended');                                                                  -- 9112: an invited member starts with their own sign-in
  if not found then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if cmd->>'state' = 'suspended' then
    update bnx.member_session set revoked_at = now() where member_id = (cmd->>'member_id')::uuid and revoked_at is null;
    update bnx.ai_connection set revoked_at = now() where member_id = (cmd->>'member_id')::uuid and revoked_at is null;
  else perform bnx.grants_sync(null, null);                                                                -- 9111
  end if;
  perform bnx.audit(a, 'set_member_state', jsonb_build_object('member_id', cmd->>'member_id', 'state', cmd->>'state'), cmd, null);
  return bnx.idem_end(a, 'set_member_state', cmd, jsonb_build_object('status', cmd->>'state'));
end $$;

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
  -- 9112 (BR-MEM-3): a Standard member keeps to Canada and CAD
  if role = 'member' and not bnx.account_type_allows(a.member_id, region, array(select jsonb_array_elements_text(cmd->'currencies'))) then
    perform bnx.fail('ACCOUNT_TYPE_STANDARD', 'P0422', 'Standard (Canada): Canadian institutions and CAD only; the Owner can change the account type'); end if;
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
  if not bnx.account_type_allows(a.member_id, coalesce(bnx.region_of_jurisdiction(ins.jurisdiction), 'CA'), array[cur]) then  -- 9112
    perform bnx.fail('ACCOUNT_TYPE_STANDARD', 'P0422', 'Standard (Canada): Canadian institutions and CAD only; the Owner can change the account type'); end if;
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

select bnx.apply_grants();

reset role;
