-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9150_v2_full_account_number.sql -- BR-ACC-13: the full number of a bank, investment or loan account, in a place of its own
-- The Owner's AI submits the number once, from the statement; the Owner opens it in the app, compares it with the statement and
-- approves it. Everywhere else the last four characters stand for the account, as before. The number itself is in
-- bnx.account_number_value and nowhere else: five functions name that table (account_number_store, account_number_drop,
-- cmd_submit_account_number, cmd_decide_account_number, cmd_reveal_account_number), AT-BR-S44 [closed] counts them, and only the
-- last one returns it. No receipt, audit record, digest or
-- error text is made from it; a command is checked and noted with the number taken out.
-- NEW account_number, account_number_value; account_number_blanked, account_number_problem, account_current_last4,
--     account_number_store, account_number_drop, trg_account_number_proposal; cmd_submit_account_number,
--     cmd_decide_account_number, cmd_reveal_account_number, q_account_numbers
-- MODIFY no existing function

set role bnx_definer;

-- ---------------------------------------------------------------------------------------------------- the two tables
-- one row per submission: what lists and reviews show. proposed: waits for the Owner; same: equal to the stored number, nothing to
-- decide; replaced: a newer submission took its place; withdrawn: its account proposal was not approved
create table bnx.account_number(
  id uuid primary key default gen_random_uuid(),
  account_id uuid references bnx.account, account_proposal_id uuid references bnx_intake.account_proposal,
  last4 text not null, state text not null check (state in ('proposed', 'current', 'closed', 'rejected', 'replaced', 'withdrawn', 'same')),
  statement_date date not null,
  submitted_by uuid not null references bnx.member, connection_id uuid references bnx.ai_connection, submitted_at timestamptz not null default now(),
  opened_at timestamptz, decided_by uuid references bnx.member, decided_at timestamptz, closed_at timestamptz,
  check (account_id is not null or account_proposal_id is not null));
create unique index account_number_current on bnx.account_number(account_id) where state = 'current';
create unique index account_number_proposed on bnx.account_number(account_id) where state = 'proposed' and account_id is not null;
create unique index account_number_waiting on bnx.account_number(account_proposal_id) where state = 'proposed' and account_id is null;

-- the protected field. No check on the number here: PostgreSQL prints the whole row in the message of a failed check, and that
-- message goes to the server log. The value is checked before it is written (bnx.account_number_problem)
create table bnx.account_number_value(number_id uuid primary key references bnx.account_number, number text);

insert into bnx.table_class values ('account_number', 'M'), ('account_number_value', 'M');
insert into bnx.clean_start_class(table_name, disposition, business, reason) values
  ('bnx.account_number', 'CLEAR', true, 'trial business data'),
  ('bnx.account_number_value', 'CLEAR', true, 'trial business data');

-- ---------------------------------------------------------------------------------------------------- helpers
-- the command as the idempotency check, the receipt and the audit record see it. Not even a digest of the number stands in for it:
-- with the last four known, a digest of so few digits gives the number away
create function bnx.account_number_blanked(p_cmd jsonb) returns jsonb
language sql immutable set search_path = pg_catalog, pg_temp as $$ select p_cmd - 'account_number' $$;

-- null, or why the number is refused. Never says the number
create function bnx.account_number_problem(p_number text, p_last4 text) returns text
language sql stable set search_path = pg_catalog, pg_temp as $$
  select case when p_number is null or p_number !~ '^[0-9A-Z]([ -]?[0-9A-Z]){4,33}$' then 'VALIDATION_FAILED'
              when bnx.pan_has(p_number) or bnx.pan_has(k) then 'PAN_CANDIDATE'
              when bnx.sin_candidate(p_number) or bnx.sin_candidate(k) then 'SIN_CANDIDATE'
              when p_last4 is null then 'ACCOUNT_REFERENCE_MISSING'
              when right(k, 4) <> p_last4 then 'ACCOUNT_REFERENCE_DIFFERS' end
    from (select regexp_replace(p_number, '[ -]', '', 'g') k) x $$;

-- the last four an account is registered with today (its first reference or the latest replacement)
create function bnx.account_current_last4(p_account uuid) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r.last4 from bnx.account_reference_event r
   where r.account_id = p_account and r.kind in ('PRIMARY', 'REPLACEMENT') and r.effective_from <= current_date
   order by r.kind = 'REPLACEMENT' desc, r.effective_from desc, r.recorded_version desc, r.event_seq desc limit 1 $$;

-- takes the number of a submission away; the row that says it was made stays
create function bnx.account_number_drop(p_id uuid, p_state text, p_by uuid) returns void
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  delete from bnx.account_number_value where number_id = p_id;
  update bnx.account_number set state = p_state, decided_by = p_by, decided_at = now() where id = p_id;
end $$;

-- a new submission: replaces the one that waits; one that equals the stored number is noted without keeping it a second time
create function bnx.account_number_store(p_account uuid, p_proposal uuid, p_number text, p_last4 text, p_date date, a bnx.actor) returns uuid
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare o record; nid uuid; same boolean;
begin
  perform pg_advisory_xact_lock(hashtext('account_number:' || coalesce(p_account, p_proposal)));
  for o in select n.id from bnx.account_number n where n.state = 'proposed'
              and (n.account_id = p_account or (p_account is null and n.account_proposal_id = p_proposal)) loop
    perform bnx.account_number_drop(o.id, 'replaced', null);
  end loop;
  same := exists (select 1 from bnx.account_number n join bnx.account_number_value v on v.number_id = n.id
                   where n.account_id = p_account and n.state = 'current' and regexp_replace(v.number, '[ -]', '', 'g') = regexp_replace(p_number, '[ -]', '', 'g'));
  insert into bnx.account_number(account_id, account_proposal_id, last4, state, statement_date, submitted_by, connection_id)
  values (p_account, p_proposal, p_last4, case when same then 'same' else 'proposed' end, p_date, a.member_id, a.connection_id) returning id into nid;
  if not same then insert into bnx.account_number_value(number_id, number) values (nid, p_number); end if;
  return nid;
end $$;

-- a number submitted together with a new account follows that proposal: to the account when it is approved (and only when the Owner
-- did not make it a card, wallet or cash account), away when it is not
create function bnx.trg_account_number_proposal() returns trigger
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare n record; k text;
begin
  for n in select id from bnx.account_number where account_proposal_id = new.id and account_id is null and state = 'proposed' loop
    select kind into k from bnx.account where id = new.account_id;
    if new.state = 'APPROVED' and k in ('bank_deposit', 'investment', 'loan_payable', 'loan_receivable') then
      update bnx.account_number set account_id = new.account_id where id = n.id;
    else
      perform bnx.account_number_drop(n.id, 'withdrawn', new.decided_by);
    end if;
  end loop;
  return null;
end $$;
create trigger t_account_number after update of state on bnx_intake.account_proposal for each row
  when (old.state = 'PROPOSED' and new.state <> 'PROPOSED') execute function bnx.trg_account_number_proposal();

-- ---------------------------------------------------------------------------------------------------- the AI submits
create function bnx.cmd_submit_account_number(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); c jsonb := bnx.account_number_blanked(cmd); rc jsonb; acc uuid; pid uuid; k text; l4 text;
        d date; nid uuid; bad text; old_ text;
begin
  if bnx.require(a, 1) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner''s AI connection submits account numbers'); end if;
  if a.channel <> 'mcp' then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403', 'an AI connection submits the number, the app approves it'); end if;
  if exists (select 1 from jsonb_object_keys(cmd) x where x not in ('account_currency_id', 'proposal_id', 'account_number', 'statement_date', 'idempotency_key'))
     or (cmd ? 'account_currency_id') = (cmd ? 'proposal_id') or jsonb_typeof(cmd->'account_number') is distinct from 'string' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id or proposal_id, account_number, statement_date'); end if;
  -- the key is kept in the receipt: it must not be made from the number
  if position(regexp_replace(cmd->>'account_number', '[ -]', '', 'g') in regexp_replace(coalesce(cmd->>'idempotency_key', ''), '[ -]', '', 'g')) > 0 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'idempotency_key'); end if;
  rc := bnx.idem_begin(a, 'submit_account_number', c);
  if rc is not null then
    -- the same key with another number is another intent; the check needs the number, so it is made here and not in the digest
    select v.number into old_ from bnx.account_number_value v where v.number_id = (rc->>'number_id')::uuid;
    if old_ is distinct from null and old_ <> cmd->>'account_number' then perform bnx.fail('IDEMPOTENCY_CONFLICT', 'P0409'); end if;
    return rc;
  end if;
  begin
    d := (cmd->>'statement_date')::date;
    if cmd ? 'account_currency_id' then
      select ac.account_id, x.kind into acc, k from bnx.account_currency ac join bnx.account x on x.id = ac.account_id
       where ac.id = (cmd->>'account_currency_id')::uuid and ac.id in (select bnx.actor_visible_acs(a));
      l4 := bnx.account_current_last4(acc);
    else
      select p.id, p.suggested_kind, right(p.reference_display, 4) into pid, k, l4 from bnx_intake.account_proposal p
       where p.id = (cmd->>'proposal_id')::uuid and p.state = 'PROPOSED' and p.origin_connection_id = a.connection_id;
    end if;
  exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_id, proposal_id, statement_date'); end;
  if acc is null and pid is null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if d is null or d > current_date + 1 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'statement_date'); end if;
  if coalesce(k, '') not in ('bank_deposit', 'investment', 'loan_payable', 'loan_receivable') then
    perform bnx.fail('ACCOUNT_KIND_LAST4_ONLY', 'P0422', 'only bank, investment and loan accounts have a full number'); end if;
  bad := bnx.account_number_problem(cmd->>'account_number', l4);
  if bad is not null then perform bnx.fail(bad, 'P0422', 'account_number'); end if;
  nid := bnx.account_number_store(acc, pid, cmd->>'account_number', l4, d, a);
  perform bnx.audit(a, 'submit_account_number', jsonb_build_object('number_id', nid) || case when acc is null then jsonb_build_object('proposal_id', pid)
                    else jsonb_build_object('account_id', acc) end, c, null);
  -- the same answer whether or not the number was known already: a connection cannot find a stored number out by asking
  return bnx.idem_end(a, 'submit_account_number', c, jsonb_build_object('number_id', nid, 'state', 'RECEIVED', 'last4', l4));
end $$;

-- ---------------------------------------------------------------------------------------------------- the Owner opens and decides
-- not an ordinary command: no receipt is kept, because a receipt would hold the number. Every call is one opening and one record
create function bnx.cmd_reveal_account_number(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); n record; v text;
begin
  if bnx.require(a, 3) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner opens account numbers'); end if;
  begin
    if cmd ? 'number_id' then select * into n from bnx.account_number where id = (cmd->>'number_id')::uuid;
    else select * into n from bnx.account_number where account_id = (cmd->>'account_id')::uuid and state = 'current'; end if;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_id, number_id'); end;
  select x.number into v from bnx.account_number_value x where x.number_id = n.id;
  if v is null or n.account_id is null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if n.opened_at is null then update bnx.account_number set opened_at = now() where id = n.id; end if;
  perform bnx.audit(a, 'reveal_account_number', jsonb_build_object('account_id', n.account_id, 'number_id', n.id), '{}'::jsonb, null);
  return jsonb_build_object('number_id', n.id, 'account_id', n.account_id, 'state', n.state, 'last4', n.last4, 'account_number', v);
end $$;

create function bnx.cmd_decide_account_number(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; n record; act text := cmd->>'action'; bad text; closed uuid;
begin
  if bnx.require(a, 3) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner approves account numbers'); end if;
  rc := bnx.idem_begin(a, 'decide_account_number', cmd); if rc is not null then return rc; end if;
  if coalesce(act, '') not in ('approve', 'reject') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'action'); end if;
  begin
    select x.* into n from bnx.account_number x where x.id = (cmd->>'number_id')::uuid;
    perform pg_advisory_xact_lock(hashtext('account_number:' || n.account_id));
    select x.*, t.kind into n from bnx.account_number x left join bnx.account t on t.id = x.account_id where x.id = n.id for update of x;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'number_id'); end;
  if n.id is null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if n.state <> 'proposed' or n.account_id is null then perform bnx.fail('PROPOSAL_NOT_OPEN', 'P0409', n.state); end if;
  if act = 'approve' then
    if n.opened_at is null then perform bnx.fail('NUMBER_NOT_OPENED', 'P0409', 'open the number and compare it with the statement first'); end if;
    -- the account may have got another reference or kind since the submission
    select bnx.account_number_problem(v.number, bnx.account_current_last4(n.account_id)) into bad from bnx.account_number_value v where v.number_id = n.id;
    if bad is not null then perform bnx.fail(bad, 'P0422', 'account_number'); end if;
    update bnx.account_number set state = 'closed', closed_at = now() where account_id = n.account_id and state = 'current' returning id into closed;
    update bnx.account_number set state = 'current', decided_by = a.member_id, decided_at = now() where id = n.id;
  else
    perform bnx.account_number_drop(n.id, 'rejected', a.member_id);
  end if;
  perform bnx.audit(a, 'decide_account_number', jsonb_strip_nulls(jsonb_build_object('account_id', n.account_id, 'number_id', n.id, 'action', act,
                    'closed_number_id', closed)), cmd, null);
  return bnx.idem_end(a, 'decide_account_number', cmd, jsonb_build_object('number_id', n.id, 'account_id', n.account_id, 'action', act,
           'last4', n.last4, 'replaced', closed is not null));
end $$;

-- which accounts have a full number, and which submissions wait. The last four only
create function bnx.q_account_numbers(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  if bnx.require(a, 3) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403', 'the Owner sees which account numbers are stored'); end if;
  return jsonb_build_object('numbers', (select coalesce(jsonb_agg(jsonb_build_object('number_id', n.id, 'account_id', n.account_id, 'label', t.label,
           'kind', t.kind, 'institution', i.name_en, 'institution_code', i.code, 'last4', n.last4, 'state', n.state, 'statement_date', n.statement_date,
           'submitted_at', n.submitted_at, 'origin_client', o.display_name, 'opened', n.opened_at is not null, 'decided_at', n.decided_at,
           'closed_at', n.closed_at,
           'replaces', n.state = 'proposed' and exists (select 1 from bnx.account_number c where c.account_id = n.account_id and c.state = 'current'))
           order by n.state <> 'proposed', t.label, n.account_id, n.state <> 'current', n.closed_at desc, n.id), '[]')
      from bnx.account_number n join bnx.account t on t.id = n.account_id
      left join bnx.institution i on i.id = t.institution_id
      left join bnx.ai_connection c on c.id = n.connection_id left join bnx.oauth_client o on o.client_id = c.client_id
     where n.state in ('proposed', 'current', 'closed')));
end $$;

insert into bnx.function_scope(function_name, scope, legacy_read, legacy_propose, needs_ac_subset, note) values
  ('cmd_submit_account_number', 'finance.draft', false, false, false, 'fin.account.submit_number'),
  ('cmd_decide_account_number', null, false, false, false, 'app only (Owner)'),
  ('cmd_reveal_account_number', null, false, false, false, 'app only (Owner)'),
  ('q_account_numbers', null, false, false, false, 'app only (Owner)');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_decide_account_number(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_decide_account_number","description":"The Owner approves or rejects a submitted full account number after opening it and comparing it with the statement (BR-ACC-13); approval closes the previous number of the account, rejection erases the submitted one (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"action":{"description":"approve needs the number to have been opened","enum":["approve","reject"]},"number_id":{"description":"The submission","format":"uuid","type":"string"}},"required":["number_id","action"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.decide_account_number","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"action":{"enum":["approve","reject"]},"last4":{"type":"string"},"number_id":{"format":"uuid","type":"string"},"replaced":{"description":"true when the approval closed an earlier number of the account","type":"boolean"}},"required":["number_id","account_id","action","last4","replaced"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/decide_account_number","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_reveal_account_number(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_reveal_account_number","description":"The Owner opens one full account number in the app (BR-ACC-13): of an account (its current number) or of one submission. Every call is recorded with the account and the time, never with the number (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_id":{"description":"The account whose current number is opened","format":"uuid","type":"string"},"number_id":{"description":"Instead: one submission, waiting, current or closed","format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.reveal_account_number","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"account_number":{"description":"The whole number, for the Owner's screen only","type":"string"},"last4":{"type":"string"},"number_id":{"format":"uuid","type":"string"},"state":{"enum":["proposed","current","closed"]}},"required":["number_id","account_id","state","last4","account_number"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/reveal_account_number","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_submit_account_number(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_submit_account_number","description":"Submit the full number of a bank, investment or loan account once, as printed on its statement (BR-ACC-13). This is the only tool that takes a full account number, and account_number the only field for it. The number goes to the Owner, who compares it with the statement in the Balnexa app and approves or rejects it there; no tool ever returns it. Never for a credit card, wallet or cash account (last 4 only), never a SIN or a payment card number. Do not repeat the number in your answer, a note or a file.","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_currency_id":{"description":"The account, when it exists in Balnexa (from fin.ledger.accounts or fin.account.resolve)","format":"uuid","type":"string"},"account_number":{"description":"The whole number as printed: digits and capital letters, single spaces or hyphens between them. Its last 4 must be those the account is registered with","pattern":"^[0-9A-Z]([ -]?[0-9A-Z]){4,33}$","type":"string"},"proposal_id":{"description":"Instead of account_currency_id: the open account proposal this connection made from the same statement","format":"uuid","type":"string"},"statement_date":{"description":"Closing date of the statement the number was read from, so that the Owner finds it","format":"date","type":"string"}},"required":["account_number","statement_date","idempotency_key"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"fin.account.submit_number","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"last4":{"description":"The last 4 characters, for your answer","type":"string"},"number_id":{"format":"uuid","type":"string"},"state":{"description":"RECEIVED: nothing is stored as the account's number until the Owner approves it in the app. The answer is the same when Balnexa holds the number already","type":"string"}},"required":["number_id","state","last4"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/submit_account_number","risk_class":"RC-DRAFT","scopes":["finance.draft"],"tier":1,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_account_numbers(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_account_numbers","description":"Which accounts have a full number and which submissions wait for the Owner: last 4, dates and state, never the number (BR-ACC-13; PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.account_numbers","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/account_numbers","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
