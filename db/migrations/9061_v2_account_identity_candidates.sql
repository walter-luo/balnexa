-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9061_v2_account_identity_candidates.sql -- BR V2.0 Draft-05 WP1: account identity (BR-ACC-2, BR-ACC-3; finding V4-03).
--   DROP   index bnx.account_number_fingerprint_uq (9006): institution + number fingerprint was a uniqueness constraint;
--          BR-ACC-2 makes institution + currency + last four a candidate key that is never unique. The column stays
--          (no data is deleted); nothing reads it.
--   NEW    bnx.account_reference_event: append-only reference history of a logical account. kind PRIMARY (the reference
--          the account was created with), REPLACEMENT (a reissued or replaced number; successive replacements allowed),
--          SUPPLEMENTARY (a supplementary card on the same credit account), MANAGED (cash and accounts without an issued
--          number). A reference is its last four characters (bnx.valid_account_last4) or a managed reference; never more.
--          Ties on effective_from are ordered by recorded_version and event_seq (BR-INT-7 style).
--   NEW    trigger on bnx.account insert: records the PRIMARY or MANAGED reference from masked_display / managed_reference.
--   DATA   back-fill of PRIMARY / MANAGED events for existing accounts (count reported by NOTICE).
--   NEW    bnx.account_candidates(institution, currency, last4, managed): every active account-currency any of whose
--          references matches; zero, one or many rows; never assumes uniqueness.
--   NEW    bnx.account_identity_exception: one open restricted exception per ambiguous key (institution, currency,
--          reference); readers see the key, the count and the state only, never another account's id or label.
--   NEW    q_account_resolve (finance.read, tier 0): MATCHED (visible single candidate, its account_currency_id),
--          RESTRICTED (single candidate not visible to the caller: no id), NO_MATCH (propose a new account), AMBIGUOUS
--          (more than one candidate: a review exception, no ids), INVALID_REFERENCE.
--   NEW    cmd_record_account_reference (tier 3, Owner or admin in the app): adds a REPLACEMENT or SUPPLEMENTARY reference.
--   MODIFY cmd_propose_account_from_statement (9059): an existing account is found through bnx.account_candidates (so a
--          replaced or supplementary card is not proposed again); behaviour otherwise unchanged. Changed lines "-- 9061".
-- Expand-only.
set role bnx_definer;

drop index bnx.account_number_fingerprint_uq;
comment on column bnx.account.number_fingerprint is
  'Legacy (9006). Not a key since 9061 (BR-ACC-2); not read. Kept so no data is deleted.';

-- ---------- NEW bnx.account_reference_event ----------
create table bnx.account_reference_event(
  event_seq bigint generated always as identity primary key,
  account_id uuid not null references bnx.account,
  kind text not null check (kind in ('PRIMARY','REPLACEMENT','SUPPLEMENTARY','MANAGED')),
  last4 text check (last4 is null or bnx.valid_account_last4(last4)),
  managed_reference text check (managed_reference is null or (length(managed_reference) between 1 and 64 and managed_reference !~ '[0-9]{5}')),
  effective_from date not null,
  recorded_version bigint not null,
  actor_member_id uuid references bnx.member,
  reason text,
  check ((kind = 'MANAGED') = (managed_reference is not null)),
  check ((kind = 'MANAGED') = (last4 is null)));
create index account_reference_event_l4 on bnx.account_reference_event(last4) where last4 is not null;
create index account_reference_event_mr on bnx.account_reference_event(managed_reference) where managed_reference is not null;
create index account_reference_event_acc on bnx.account_reference_event(account_id, effective_from, recorded_version, event_seq);
create trigger t_append_only before update or delete on bnx.account_reference_event for each row execute function bnx.trg_append_only();

-- the last four of a stored display, digits and capital letters, when it is a valid reference
create function bnx.display_last4(p text) returns text
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case when bnx.valid_account_last4(x) then x end
    from (select right(regexp_replace(upper(coalesce(p, '')), '[^0-9A-Z]', '', 'g'), 4) x) s
$$;

create function bnx.trg_account_reference_initial() returns trigger
language plpgsql set search_path = pg_catalog, pg_temp as $$
declare l4 text := bnx.display_last4(new.masked_display); v bigint;
begin
  select version into v from bnx.ledger_state;
  if new.managed_reference is not null and btrim(new.managed_reference) <> '' then
    insert into bnx.account_reference_event(account_id, kind, managed_reference, effective_from, recorded_version, actor_member_id, reason)
    values (new.id, 'MANAGED', btrim(new.managed_reference), current_date, coalesce(v, 0), new.created_by, 'account created');
  elsif l4 is not null then
    insert into bnx.account_reference_event(account_id, kind, last4, effective_from, recorded_version, actor_member_id, reason)
    values (new.id, 'PRIMARY', l4, current_date, coalesce(v, 0), new.created_by, 'account created');
  end if;
  return null;
end $$;
create trigger t_account_reference_initial after insert on bnx.account for each row execute function bnx.trg_account_reference_initial();

do $$
declare n int; v bigint;
begin
  select version into v from bnx.ledger_state;
  insert into bnx.account_reference_event(account_id, kind, last4, managed_reference, effective_from, recorded_version, reason)
  select a.id, case when nullif(btrim(a.managed_reference), '') is not null then 'MANAGED' else 'PRIMARY' end,
         case when nullif(btrim(a.managed_reference), '') is null then bnx.display_last4(coalesce(a.masked_display, a.reference_display)) end,
         nullif(btrim(a.managed_reference), ''), coalesce(a.created_at::date, current_date), coalesce(v, 0), '9061 back-fill'
    from bnx.account a
   where nullif(btrim(a.managed_reference), '') is not null or bnx.display_last4(coalesce(a.masked_display, a.reference_display)) is not null;
  get diagnostics n = row_count;
  raise notice '9061: % account reference event(s) back-filled', n;
end $$;

-- ---------- NEW bnx.account_candidates ----------
create function bnx.account_candidates(p_institution uuid, p_currency text, p_last4 text, p_managed text default null)
returns table(account_id uuid, account_currency_id uuid, reference_kind text)
language sql stable set search_path = pg_catalog, pg_temp as $$
  select distinct on (x.acid) x.aid, x.acid, x.kind
    from (select acc.id aid, ac.id acid, r.kind, r.event_seq ord
            from bnx.account_reference_event r
            join bnx.account acc on acc.id = r.account_id and acc.state = 'active'
            join bnx.account_currency ac on ac.account_id = acc.id and ac.currency = p_currency
           where ((p_managed is not null and r.managed_reference = p_managed and acc.institution_id is not distinct from p_institution)
               or (p_managed is null and r.last4 = p_last4 and acc.institution_id = p_institution))
          union all
          -- the account's current display reference, compared as before 9061 (9059 reference_last4), so a reference
          -- written to the display without an event (9060 back-fill, direct installer data) still identifies it
          select acc.id, ac.id, 'PRIMARY', 9223372036854775807
            from bnx.account acc
            join bnx.account_currency ac on ac.account_id = acc.id and ac.currency = p_currency
           where p_managed is null and acc.state = 'active' and acc.institution_id = p_institution
             and bnx.reference_last4(coalesce(acc.masked_display, acc.reference_display), p_last4) = p_last4) x
   order by x.acid, x.ord
$$;

-- ---------- NEW bnx.account_identity_exception ----------
create table bnx.account_identity_exception(
  id uuid primary key default gen_random_uuid(),
  institution_id uuid references bnx.institution,
  currency char(3) not null references bnx.currency,
  reference text not null,                        -- the last four or the managed reference as given; never more
  candidate_count int not null check (candidate_count > 1),
  state text not null default 'OPEN' check (state in ('OPEN','RESOLVED')),
  opened_version bigint not null,
  opened_by_member uuid references bnx.member,
  opened_connection uuid,
  created_at timestamptz not null default now());
create unique index account_identity_exception_open on bnx.account_identity_exception(coalesce(institution_id, '00000000-0000-0000-0000-000000000000'::uuid), currency, reference)
  where state = 'OPEN';

-- ---------- NEW q_account_resolve ----------
create function bnx.q_account_resolve(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); inst uuid; cur text := q->>'currency'; l4 text := q->>'account_last4';
        mr text := nullif(btrim(coalesce(q->>'managed_reference', '')), ''); n int; m record; vis uuid[]; v bigint; ex uuid;
begin
  perform bnx.require(a, 0);
  begin inst := (q->>'institution_id')::uuid;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'institution_id'); end;
  if not exists (select 1 from bnx.currency where code = cur) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'currency'); end if;
  select version into v from bnx.ledger_state;
  if mr is null and (inst is null or not bnx.valid_account_last4(l4)) then
    return jsonb_build_object('status', 'INVALID_REFERENCE', 'ledger_version', v,
      'meaning', 'Give institution_id, currency and the last four characters (digits, or capital letters with at least one digit), or a managed_reference.');
  end if;
  if mr is not null and (length(mr) > 64 or mr ~ '[0-9]{5}') then
    return jsonb_build_object('status', 'INVALID_REFERENCE', 'ledger_version', v, 'meaning', 'A managed reference is at most 64 characters and holds no run of five digits.');
  end if;
  select count(*) into n from bnx.account_candidates(inst, cur, l4, mr);
  if n = 0 then
    return jsonb_build_object('status', 'NO_MATCH', 'ledger_version', v,
      'meaning', case when mr is null then 'No account matches. Propose a new account (fin.account.propose_from_statement); nothing is created until a member approves it.'
                      else 'No account carries this managed reference. The source stays unassigned until a member assigns it.' end);
  end if;
  if n > 1 then
    insert into bnx.account_identity_exception(institution_id, currency, reference, candidate_count, opened_version, opened_by_member, opened_connection)
    values (inst, cur, coalesce(mr, l4), n, v, a.member_id, a.connection_id)
    on conflict (coalesce(institution_id, '00000000-0000-0000-0000-000000000000'::uuid), currency, reference) where state = 'OPEN' do nothing
    returning id into ex;
    if ex is not null then
      perform bnx.audit(a, 'account_identity_exception', jsonb_build_object('exception_id', ex), jsonb_build_object('currency', cur), null);
    end if;
    return jsonb_build_object('status', 'AMBIGUOUS', 'ledger_version', v,
      'meaning', 'More than one account shares this institution, currency and reference. Nothing is matched automatically; a member decides in the Balnexa app.');
  end if;
  select * into m from bnx.account_candidates(inst, cur, l4, mr);
  vis := array(select bnx.actor_visible_acs(a));
  if not m.account_currency_id = any(vis) then
    return jsonb_build_object('status', 'RESTRICTED', 'ledger_version', v,
      'meaning', 'An account matches but is outside what this connection may see. Do not propose it again.');
  end if;
  return jsonb_build_object('status', 'MATCHED', 'account_currency_id', m.account_currency_id, 'reference_kind', m.reference_kind, 'ledger_version', v);
end $$;

-- ---------- NEW cmd_record_account_reference ----------
create function bnx.cmd_record_account_reference(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; acc record; k text := cmd->>'kind'; l4 text := cmd->>'account_last4';
        eff date; v bigint; seq bigint;
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'record_account_reference', cmd); if rc is not null then return rc; end if;
  if coalesce(k, '') not in ('REPLACEMENT','SUPPLEMENTARY') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'kind: REPLACEMENT or SUPPLEMENTARY'); end if;
  if not bnx.valid_account_last4(l4) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_last4'); end if;
  begin
    select * into acc from bnx.account where id = (cmd->>'account_id')::uuid and state = 'active';
    eff := coalesce((cmd->>'effective_from')::date, current_date);
  exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_id, effective_from'); end;
  if acc.id is null then perform bnx.fail('NOT_FOUND', 'P0404', 'account'); end if;
  if k = 'SUPPLEMENTARY' and acc.kind <> 'credit_card' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'a supplementary card links to a credit card account'); end if;
  if acc.kind in ('cash','other_asset') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'cash and other assets use a managed reference'); end if;
  v := bnx.next_version();
  insert into bnx.account_reference_event(account_id, kind, last4, effective_from, recorded_version, actor_member_id, reason)
  values (acc.id, k, l4, eff, v, a.member_id, left(coalesce(cmd->>'reason', ''), 200)) returning event_seq into seq;
  perform bnx.audit(a, 'record_account_reference', jsonb_build_object('account_id', acc.id, 'event_seq', seq), cmd, v);
  return bnx.idem_end(a, 'record_account_reference', cmd, jsonb_build_object('account_id', acc.id, 'event_seq', seq, 'kind', k, 'ledger_version', v));
end $$;

-- ---------- MODIFY bnx.cmd_propose_account_from_statement (9059) ----------
create or replace function bnx.cmd_propose_account_from_statement(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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

insert into bnx.function_scope values
 ('q_account_resolve', 'finance.read', false, false, false, 'fin.account.resolve'),
 ('cmd_record_account_reference', null, false, false, false, 'app only (tier 3)');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_record_account_reference(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_account_reference","description":"command record_account_reference","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"account_id":{"format":"uuid","type":"string"},"account_last4":{},"effective_from":{"format":"date","type":"string"},"kind":{},"reason":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_account_reference","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/record_account_reference","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_account_resolve(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_account_resolve","description":"query account_resolve","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_last4":{},"currency":{},"institution_id":{"format":"uuid","type":"string"},"managed_reference":{}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.account.resolve","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/account_resolve","risk_class":"RC-READ","scopes":["finance.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END
