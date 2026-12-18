-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9088_v2_clean_start.sql -- BR V2.1 WP13 part 3: the clean start (BR-RST-1, BR-RST-2; AT-BR-S13).
-- docs/v2/WP13_Host_Lifecycle.md.
--   Owner authorizations (BR-RST-2: the archive move, the reset, a production deployment and the first real-data intake are
--   four separate Owner authorizations; approval of a document, a push or a fixture confers none of them):
--   NEW bnx.owner_authorization (class F, append-only): action ARCHIVE_MOVE, RESET, PRODUCTION_DEPLOY or FIRST_REAL_INTAKE, the
--       day the Owner gave it (today or up to 30 days before, instance time zone), a reference to where it was given and a note
--       (no SIN, card or account number, phone number or address). At most one AVAILABLE authorization per action.
--   NEW bnx.owner_authorization_use (class F, append-only): one row per authorization, USED (by the step that consumed it) or
--       WITHDRAWN (by the Owner). The state is derived: AVAILABLE, USED, WITHDRAWN, or EXPIRED 30 days after authorized_on.
--   NEW cmd_record_owner_authorization, cmd_withdraw_owner_authorization (Owner, PWA only).
--   NEW bnx.owner_authorization_take(action, purpose, detail) (internal, no grant): consumes the oldest AVAILABLE authorization
--       of the action or refuses OWNER_AUTHORIZATION_MISSING (detail: the action). Every step that needs one calls it in its own
--       transaction, so a failed step consumes nothing.
--   The clean start (BR-RST-1: a final encrypted archive verified recoverable; trial business data cleared; configuration,
--   reference and category seed data, skills, runtime instructions, historical backups kept; old managed derived folders
--   archived, not destroyed):
--   NEW bnx.clean_start_class (seeded, registered in bnx.migration_seeded_table): every table of the registered schemas is
--       CLEAR, KEEP or PARTIAL, and business or not. A table without a class (a later migration that forgot it) or a class
--       without a table blocks the archive and the reset (CLEAN_START_UNCLASSIFIED).
--   NEW bnx.clean_start_event (class F, append-only): ARCHIVE_BEGIN, ARCHIVE, RESET, FIRST_INTAKE with the authorization, the
--       final backup and its drill.
--   NEW bnx.clean_start_final_archive(compare): the latest VERIFIED backup run, a PASS restore drill of it, and (compare) the
--       business tables of now against the backup's header facts (row count and SHA-256 per table). MISSING, UNVERIFIED,
--       STALE (names the tables) or VERIFIED.
--   NEW bnx.clean_start_plan() (migrator tool; no runtime grant): classification, final archive, authorizations, archive and
--       hold state, rows to clear, and the blockers of the archive and of the reset.
--   NEW bnx.clean_start_archive_begin(), bnx.clean_start_archive_record(seq, detail) (migrator only): the archive of the old
--       derived Drive folders. begin needs the classification and a VERIFIED final archive and consumes ARCHIVE_MOVE (or resumes
--       a begun archive); the tool (deploy/clean_start.py) then moves the folders (or verifies a move the Owner made in Drive)
--       and record stores what was moved. Folder ids stay in the event, never in the audit payload.
--   NEW bnx.clean_start_reset(confirm) (migrator only; confirm = the database name): one transaction under an advisory lock.
--       Refuses CLEAN_START_UNCLASSIFIED, CLEAN_START_UNSUPPORTED_PARTIAL, CLEAN_START_JOB_RUNNING, FINAL_ARCHIVE_MISSING,
--       FINAL_ARCHIVE_UNVERIFIED, FINAL_ARCHIVE_STALE, CLEAN_START_ARCHIVE_MISSING, then consumes RESET. One TRUNCATE (no
--       CASCADE, identities continue) of every CLEAR table and of the append-only PARTIAL tables, whose kept rows are copied
--       before and inserted again; then the partial rules of the other PARTIAL tables; the ledger version moves on; the RESET
--       event and the audit event 'clean_start_reset' (counts only). The audit chain continues.
--   NEW first real-data intake hold: after a RESET and until the first intake, an AFTER INSERT statement trigger (with the
--       inserted rows as a transition table, so an insert of no row is not an intake) on each intake entry
--       table (drafts, journals, intake batches and items, onboarding jobs, mail reads, statements, source transactions,
--       balance observations, documents, evidence, document discoveries, institution discoveries, account proposals)
--       consumes FIRST_REAL_INTAKE and records FIRST_INTAKE, or refuses OWNER_AUTHORIZATION_MISSING. Creating accounts and
--       categories (set-up) is not held; an opening balance is (it is a journal). Never in restore mode.
--   MODIFY bnx.backup_trash_due, bnx.backup_key_prune_after (9084): the backup a RESET named as its final archive is pinned:
--       never moved to the Drive trash by latest-only retention, and its keys are never pruned (BR-RST-1: kept, recoverable).
--   FIX bnx.cmd_record_ownership (9086): the event kinds are those of the table (9070 added tax_allocation); 9086 refused a
--       tax allocation as VALIDATION_FAILED kind.
--   FIX bnx.cmd_reassign_account_institution (9006): audit subject keys from_institution_id and to_institution_id, so the
--       SIN guard's UUID exemption applies (an institution UUID with a Luhn-valid 9-digit run refused the command).
--   FIX bnx.cmd_file_tax_document (9082): revision_of is audited as revision_of_id, as 9047 did for merge_into.
--   NEW q_clean_start_status (tier 0; MCP sys.clean_start.status): hold state, authorizations, events, classification counts,
--       the final-archive candidate (not compared: the comparison hashes every table and runs in the tool's plan).
-- Expand-only.
set role bnx_definer;

-- =====================================================================================================================
-- Part 1. Owner authorizations (BR-RST-2)
-- =====================================================================================================================
create table bnx.owner_authorization(
  auth_id uuid primary key,
  action text not null check (action in ('ARCHIVE_MOVE','RESET','PRODUCTION_DEPLOY','FIRST_REAL_INTAKE')),
  authorized_on date not null,
  reference text not null check (length(reference) between 1 and 200),
  note text check (note is null or length(note) <= 500),
  recorded_by uuid not null references bnx.member,
  recorded_at timestamptz not null default now());
create trigger t_append_only before update or delete on bnx.owner_authorization for each row execute function bnx.trg_append_only();

create table bnx.owner_authorization_use(
  auth_id uuid primary key references bnx.owner_authorization,
  outcome text not null check (outcome in ('USED','WITHDRAWN')),
  purpose text not null check (length(purpose) between 1 and 200),
  detail jsonb not null default '{}' check (jsonb_typeof(detail) = 'object'),
  by_member uuid references bnx.member,
  by_session text not null default session_user,
  at timestamptz not null default now(),
  check ((outcome = 'WITHDRAWN') = (by_member is not null)));
create trigger t_append_only before update or delete on bnx.owner_authorization_use for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('owner_authorization','F'),('owner_authorization_use','F');

-- AVAILABLE until used or withdrawn, and for 30 days after the day the Owner gave it (instance time zone)
create function bnx.owner_authorization_state(p bnx.owner_authorization, p_at timestamptz) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce((select u.outcome from bnx.owner_authorization_use u where u.auth_id = p.auth_id),
                  case when (p_at at time zone bnx.instance_tz())::date > p.authorized_on + 30 then 'EXPIRED' else 'AVAILABLE' end)
$$;

create function bnx.owner_authorization_json(p bnx.owner_authorization, p_at timestamptz) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('auth_id', p.auth_id, 'action', p.action, 'authorized_on', p.authorized_on, 'valid_until', p.authorized_on + 30,
    'reference', p.reference, 'note', p.note, 'recorded_at', p.recorded_at, 'state', bnx.owner_authorization_state(p, p_at),
    'used_at', u.at, 'purpose', u.purpose)
  from (select 1) one left join bnx.owner_authorization_use u on u.auth_id = p.auth_id
$$;

-- consumes the oldest AVAILABLE authorization of the action (internal: the steps that need one call it in their transaction)
create function bnx.owner_authorization_take(p_action text, p_purpose text, p_detail jsonb) returns uuid
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare r bnx.owner_authorization;
begin
  perform pg_advisory_xact_lock(hashtext('bnx.owner_authorization'));
  select o.* into r from bnx.owner_authorization o
   where o.action = p_action and bnx.owner_authorization_state(o, now()) = 'AVAILABLE'
   order by o.authorized_on, o.recorded_at limit 1;
  if r.auth_id is null then perform bnx.fail('OWNER_AUTHORIZATION_MISSING', 'P0409', p_action); end if;
  insert into bnx.owner_authorization_use(auth_id, outcome, purpose, detail) values (r.auth_id, 'USED', p_purpose, coalesce(p_detail, '{}'));
  return r.auth_id;
end $$;

create function bnx.cmd_record_owner_authorization(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; act text; dt date; today date; ref text; nt text; p text[];
        aid uuid := gen_random_uuid(); o bnx.owner_authorization;
begin
  perform bnx.ri_owner_pwa(a);
  if exists (select 1 from jsonb_object_keys(cmd) k where k not in ('action','authorized_on','reference','note','idempotency_key')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'unknown field'); end if;
  act := cmd->>'action';
  if coalesce(act, '') not in ('ARCHIVE_MOVE','RESET','PRODUCTION_DEPLOY','FIRST_REAL_INTAKE') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'action'); end if;
  begin dt := (cmd->>'authorized_on')::date; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'authorized_on'); end;
  today := (now() at time zone bnx.instance_tz())::date;
  if dt is null or dt > today or dt < today - 30 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'authorized_on: the day the Owner gave it, today or within the last 30 days'); end if;
  ref := bnx.gov_text(cmd->'reference', 'reference', 120, true);
  nt := bnx.gov_text(cmd->'note', 'note', 500, false);
  p := bnx.oplog_text_problems(ref || coalesce(E'\n' || nt, ''));
  if cardinality(p) > 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reference or note: ' || array_to_string(p, ', ')); end if;
  rc := bnx.idem_begin(a, 'record_owner_authorization', cmd); if rc is not null then return rc; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.owner_authorization'));
  if exists (select 1 from bnx.owner_authorization x where x.action = act and bnx.owner_authorization_state(x, now()) = 'AVAILABLE') then
    perform bnx.fail('AUTHORIZATION_EXISTS', 'P0409', act || ': withdraw the available one first'); end if;
  insert into bnx.owner_authorization(auth_id, action, authorized_on, reference, note, recorded_by)
  values (aid, act, dt, ref, nt, a.member_id) returning * into o;
  perform bnx.audit(a, 'record_owner_authorization', jsonb_build_object('auth_id', aid, 'action', act, 'authorized_on', dt), cmd, null);
  return bnx.idem_end(a, 'record_owner_authorization', cmd, bnx.owner_authorization_json(o, now()));
end $$;

create function bnx.cmd_withdraw_owner_authorization(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; aid uuid; rsn text; p text[]; o bnx.owner_authorization; st text;
begin
  perform bnx.ri_owner_pwa(a);
  if exists (select 1 from jsonb_object_keys(cmd) k where k not in ('auth_id','reason','idempotency_key')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'unknown field'); end if;
  begin aid := (cmd->>'auth_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'auth_id'); end;
  if aid is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'auth_id'); end if;
  rsn := bnx.gov_text(cmd->'reason', 'reason', 200, true);
  p := bnx.oplog_text_problems(rsn);
  if cardinality(p) > 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reason: ' || array_to_string(p, ', ')); end if;
  rc := bnx.idem_begin(a, 'withdraw_owner_authorization', cmd); if rc is not null then return rc; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.owner_authorization'));
  select * into o from bnx.owner_authorization where auth_id = aid;
  if not found then perform bnx.fail('NOT_FOUND', 'P0404', 'auth_id'); end if;
  st := bnx.owner_authorization_state(o, now());
  if st in ('USED','WITHDRAWN') then perform bnx.fail('AUTHORIZATION_NOT_AVAILABLE', 'P0409', st); end if;
  insert into bnx.owner_authorization_use(auth_id, outcome, purpose, by_member) values (aid, 'WITHDRAWN', rsn, a.member_id);
  perform bnx.audit(a, 'withdraw_owner_authorization', jsonb_build_object('auth_id', aid, 'action', o.action), cmd, null);
  return bnx.idem_end(a, 'withdraw_owner_authorization', cmd, bnx.owner_authorization_json(o, now()));
end $$;

-- =====================================================================================================================
-- Part 2. Table classes and the clean-start record (BR-RST-1)
-- =====================================================================================================================
create table bnx.clean_start_class(
  table_name text primary key check (table_name ~ '^[a-z_]+\.[a-z0-9_]+$'),
  disposition text not null check (disposition in ('CLEAR','KEEP','PARTIAL')),
  business boolean not null,
  reason text not null check (length(reason) between 1 and 200),
  check (disposition <> 'KEEP' or not business));
insert into bnx.table_class values ('clean_start_class','M');
insert into bnx.migration_seeded_table(table_name, seeded_by, note)
values ('bnx.clean_start_class', '9088', 'the clean-start class of every table; later migrations add theirs');

insert into bnx.clean_start_class(table_name, disposition, business, reason) values
  ('bnx.account', 'CLEAR', true, 'trial business data'),
  ('bnx.account_currency', 'CLEAR', true, 'trial business data'),
  ('bnx.account_event', 'CLEAR', true, 'trial business data'),
  ('bnx.account_grant', 'CLEAR', true, 'trial business data'),
  ('bnx.account_history_state', 'CLEAR', true, 'trial business data'),
  ('bnx.account_holder_event', 'CLEAR', true, 'trial business data'),
  ('bnx.account_identity_exception', 'CLEAR', true, 'trial business data'),
  ('bnx.account_institution_event', 'CLEAR', true, 'trial business data'),
  ('bnx.account_ownership_event', 'CLEAR', true, 'trial business data'),
  ('bnx.account_reference_event', 'CLEAR', true, 'trial business data'),
  ('bnx.account_scope_event', 'CLEAR', true, 'trial business data'),
  ('bnx.account_tax_regime_event', 'CLEAR', true, 'trial business data'),
  ('bnx.admission_decision', 'KEEP', false, 'cost admission history'),
  ('bnx.ai_connection', 'PARTIAL', false, 'connections kept; their account-currency consent emptied (the ids are gone)'),
  ('bnx.ai_connection_subset', 'PARTIAL', false, 'account-currency consent removed; taxpayer and document-class consent kept'),
  ('bnx.ai_connection_token', 'KEEP', false, 'AI host tokens (the connection stays; its account consent is emptied)'),
  ('bnx.ai_session', 'KEEP', false, 'AI work sessions (operating log)'),
  ('bnx.allocation_event', 'CLEAR', true, 'trial business data'),
  ('bnx.approval_set', 'CLEAR', true, 'trial business data'),
  ('bnx.approval_set_event', 'CLEAR', true, 'trial business data'),
  ('bnx.approval_set_item', 'CLEAR', true, 'trial business data'),
  ('bnx.audit_verification', 'KEEP', false, 'historical backups'),
  ('bnx.backup_key_event', 'KEEP', false, 'historical backups'),
  ('bnx.backup_key_registry', 'KEEP', false, 'historical backups'),
  ('bnx.backup_neon_copy', 'KEEP', false, 'historical backups'),
  ('bnx.backup_object_event', 'KEEP', false, 'historical backups'),
  ('bnx.backup_regime', 'KEEP', false, 'backup regime'),
  ('bnx.backup_run', 'KEEP', false, 'historical backups'),
  ('bnx.balance_checkpoint', 'CLEAR', true, 'trial business data'),
  ('bnx.balance_observation_event', 'CLEAR', true, 'trial business data'),
  ('bnx.brand', 'KEEP', false, 'institution registry seed (card brands)'),
  ('bnx.brand_issuer_event', 'PARTIAL', true, 'rows of kept institutions kept'),
  ('bnx.bridge_acceptance', 'CLEAR', true, 'trial business data'),
  ('bnx.capacity_event', 'KEEP', false, 'capacity history'),
  ('bnx.card_fee_event', 'CLEAR', true, 'trial business data'),
  ('bnx.card_fee_policy', 'CLEAR', true, 'trial business data'),
  ('bnx.card_link_event', 'CLEAR', true, 'trial business data'),
  ('bnx.category_version', 'KEEP', false, 'categories (seed and the Owner''s)'),
  ('bnx.clean_start_class', 'KEEP', false, 'this table'),
  ('bnx.clean_start_event', 'KEEP', false, 'clean start record'),
  ('bnx.clearing_item', 'CLEAR', true, 'trial business data'),
  ('bnx.clearing_item_event', 'CLEAR', true, 'trial business data'),
  ('bnx.cloud_usage', 'KEEP', false, 'cost history (month budgets)'),
  ('bnx.config_state_event', 'KEEP', false, 'instance configuration history'),
  ('bnx.config_version_anchor', 'KEEP', false, 'instance configuration'),
  ('bnx.cost_policy', 'KEEP', false, 'cost policy'),
  ('bnx.cross_source_match', 'CLEAR', true, 'trial business data'),
  ('bnx.cross_source_match_event', 'CLEAR', true, 'trial business data'),
  ('bnx.currency', 'KEEP', false, 'reference data'),
  ('bnx.dispatcher_state', 'KEEP', false, 'queue watch state'),
  ('bnx.document', 'CLEAR', true, 'trial business data'),
  ('bnx.economic_type_rule', 'KEEP', false, 'rule seed'),
  ('bnx.evidence_access_grant', 'CLEAR', false, 'evidence access grants'),
  ('bnx.evidence_access_log', 'CLEAR', false, 'evidence access log'),
  ('bnx.evidence_archive_event', 'CLEAR', true, 'trial business data'),
  ('bnx.evidence_file', 'CLEAR', true, 'trial business data'),
  ('bnx.evidence_object', 'CLEAR', true, 'trial business data'),
  ('bnx.evidence_verification', 'CLEAR', true, 'trial business data'),
  ('bnx.exec_lease', 'PARTIAL', false, 'leases of kept payloads kept; the rest removed'),
  ('bnx.financial_policy', 'KEEP', false, 'financial policy'),
  ('bnx.flag_enforcement_point', 'KEEP', false, 'seed'),
  ('bnx.function_scope', 'KEEP', false, 'MCP tool scopes'),
  ('bnx.fx_override_event', 'CLEAR', true, 'trial business data'),
  ('bnx.fx_quote', 'CLEAR', true, 'trial business data'),
  ('bnx.fx_selection_log', 'CLEAR', true, 'trial business data'),
  ('bnx.fx_valuation_run', 'CLEAR', true, 'trial business data'),
  ('bnx.host_profile_redirect', 'KEEP', false, 'AI host profiles'),
  ('bnx.household_setting', 'KEEP', false, 'household settings'),
  ('bnx.idempotency', 'CLEAR', false, 'command receipts of trial commands'),
  ('bnx.import_mapping', 'KEEP', false, 'import column mappings (tool configuration)'),
  ('bnx.instance_identity', 'KEEP', false, 'instance identity'),
  ('bnx.instance_logo', 'KEEP', false, 'logo (configuration)'),
  ('bnx.instance_logo_choice', 'KEEP', false, 'logo choice'),
  ('bnx.instance_module_flag', 'KEEP', false, 'module flags of the configuration'),
  ('bnx.institution', 'PARTIAL', true, 'seed and verified institutions kept (and any a kept mail route names); pending and rejected discoveries removed'),
  ('bnx.institution_discovery_candidate', 'CLEAR', true, 'trial business data'),
  ('bnx.institution_identifier', 'PARTIAL', true, 'rows of kept institutions kept'),
  ('bnx.institution_name', 'PARTIAL', true, 'rows of kept institutions kept'),
  ('bnx.institution_relationship_event', 'PARTIAL', true, 'rows whose institutions are both kept kept'),
  ('bnx.intake_batch', 'CLEAR', true, 'trial business data'),
  ('bnx.intake_extract', 'CLEAR', true, 'trial business data'),
  ('bnx.intake_file', 'CLEAR', true, 'trial business data'),
  ('bnx.intake_file_event', 'CLEAR', true, 'trial business data'),
  ('bnx.intake_file_origin', 'CLEAR', true, 'trial business data'),
  ('bnx.intake_ocr_confirmation', 'CLEAR', true, 'trial business data'),
  ('bnx.intake_statement', 'CLEAR', true, 'trial business data'),
  ('bnx.intake_transfer_pair', 'CLEAR', true, 'trial business data'),
  ('bnx.investment_distribution', 'CLEAR', true, 'trial business data'),
  ('bnx.investment_lot', 'CLEAR', true, 'trial business data'),
  ('bnx.investment_lot_disposal', 'CLEAR', true, 'trial business data'),
  ('bnx.journal_correction', 'CLEAR', true, 'trial business data'),
  ('bnx.journal_entry', 'CLEAR', true, 'trial business data'),
  ('bnx.journal_line', 'CLEAR', true, 'trial business data'),
  ('bnx.journal_source', 'CLEAR', true, 'trial business data'),
  ('bnx.ledger_account', 'PARTIAL', true, 'categories kept (category_version); the ledger accounts of cleared accounts removed'),
  ('bnx.ledger_state', 'KEEP', false, 'the ledger version keeps rising (bumped by the reset)'),
  ('bnx.loan', 'CLEAR', true, 'trial business data'),
  ('bnx.loan_convention', 'KEEP', false, 'seed'),
  ('bnx.loan_payment_link', 'CLEAR', true, 'trial business data'),
  ('bnx.loan_term_event', 'CLEAR', true, 'trial business data'),
  ('bnx.mail_attachment', 'CLEAR', true, 'trial business data'),
  ('bnx.mail_clue', 'CLEAR', true, 'trial business data'),
  ('bnx.mail_knowledge', 'CLEAR', true, 'trial business data'),
  ('bnx.mail_message', 'CLEAR', true, 'trial business data'),
  ('bnx.mail_read', 'CLEAR', true, 'trial business data'),
  ('bnx.mail_read_end', 'CLEAR', true, 'trial business data'),
  ('bnx.mail_read_page', 'CLEAR', true, 'trial business data'),
  ('bnx.match_decision_current', 'CLEAR', true, 'trial business data'),
  ('bnx.match_decision_event', 'CLEAR', true, 'trial business data'),
  ('bnx.member', 'KEEP', false, 'the Owner and members, their sign-in identities and sessions are configuration'),
  ('bnx.member_identity', 'KEEP', false, 'sign-in identity'),
  ('bnx.member_session', 'KEEP', false, 'sign-in sessions'),
  ('bnx.migration_seeded_table', 'KEEP', false, 'seeded tables'),
  ('bnx.oauth_client', 'KEEP', false, 'AI host OAuth clients'),
  ('bnx.oauth_code', 'CLEAR', false, 'transient OAuth codes'),
  ('bnx.onboarding_job', 'CLEAR', true, 'trial business data'),
  ('bnx.onboarding_job_event', 'CLEAR', true, 'trial business data'),
  ('bnx.opening_anchor_version', 'CLEAR', true, 'trial business data'),
  ('bnx.oplog_line', 'KEEP', false, 'operating-log lines of unattended jobs'),
  ('bnx.outbox', 'CLEAR', false, 'dispatch events'),
  ('bnx.owner_authorization', 'KEEP', false, 'Owner authorizations (BR-RST-2)'),
  ('bnx.owner_authorization_use', 'KEEP', false, 'Owner authorizations (BR-RST-2)'),
  ('bnx.party', 'KEEP', false, 'household parties (people and organizations the Owner set up; taxpayers and holders)'),
  ('bnx.party_alias', 'CLEAR', true, 'trial business data'),
  ('bnx.payment_attribute', 'CLEAR', true, 'trial business data'),
  ('bnx.plan_event', 'CLEAR', true, 'trial business data'),
  ('bnx.plan_review', 'CLEAR', true, 'trial business data'),
  ('bnx.posting_batch', 'CLEAR', true, 'trial business data'),
  ('bnx.posting_batch_chunk', 'CLEAR', true, 'trial business data'),
  ('bnx.posting_batch_event', 'CLEAR', true, 'trial business data'),
  ('bnx.posting_date_confirmation', 'CLEAR', true, 'trial business data'),
  ('bnx.posting_plan', 'CLEAR', true, 'trial business data'),
  ('bnx.posting_plan_item', 'CLEAR', true, 'trial business data'),
  ('bnx.posting_scope_claim', 'CLEAR', true, 'trial business data'),
  ('bnx.queue_state', 'KEEP', false, 'queue counters'),
  ('bnx.receipt_allocation', 'CLEAR', true, 'trial business data'),
  ('bnx.receipt_event', 'CLEAR', true, 'trial business data'),
  ('bnx.receipt_fact', 'CLEAR', true, 'trial business data'),
  ('bnx.reconciliation_exception', 'CLEAR', true, 'trial business data'),
  ('bnx.reconciliation_exception_event', 'CLEAR', true, 'trial business data'),
  ('bnx.reconciliation_run', 'CLEAR', true, 'trial business data'),
  ('bnx.recurring_flag', 'CLEAR', true, 'trial business data'),
  ('bnx.recurring_match', 'CLEAR', true, 'trial business data'),
  ('bnx.recurring_reminder', 'CLEAR', true, 'trial business data'),
  ('bnx.recurring_series', 'CLEAR', true, 'trial business data'),
  ('bnx.recurring_series_event', 'CLEAR', true, 'trial business data'),
  ('bnx.release_install_event', 'KEEP', false, 'release history'),
  ('bnx.report_definition', 'KEEP', false, 'report definitions'),
  ('bnx.report_definition_dependency', 'KEEP', false, 'report definitions'),
  ('bnx.report_label', 'KEEP', false, 'report labels'),
  ('bnx.report_snapshot', 'CLEAR', true, 'trial business data'),
  ('bnx.report_snapshot_artifact', 'CLEAR', true, 'trial business data'),
  ('bnx.report_snapshot_result', 'CLEAR', true, 'trial business data'),
  ('bnx.restore_authorization', 'KEEP', false, 'historical backups'),
  ('bnx.restore_drill', 'KEEP', false, 'historical backups'),
  ('bnx.retired_code', 'PARTIAL', true, 'rows of kept institutions kept'),
  ('bnx.rule_activation_version', 'KEEP', false, 'rule seed'),
  ('bnx.runtime_instructions_event', 'KEEP', false, 'runtime instructions'),
  ('bnx.runtime_instructions_version', 'KEEP', false, 'runtime instructions'),
  ('bnx.schema_bootstrap', 'KEEP', false, 'bootstrap'),
  ('bnx.schema_migrations', 'KEEP', false, 'migrations'),
  ('bnx.schema_registry', 'KEEP', false, 'schemas'),
  ('bnx.skill_copy_report', 'KEEP', false, 'skill copy reports'),
  ('bnx.skill_release', 'KEEP', false, 'skills'),
  ('bnx.source_file_state', 'CLEAR', true, 'trial business data'),
  ('bnx.source_link_event', 'CLEAR', true, 'trial business data'),
  ('bnx.source_txn', 'CLEAR', true, 'trial business data'),
  ('bnx.source_txn_current_link', 'CLEAR', true, 'trial business data'),
  ('bnx.source_txn_link_event_d04_retired', 'CLEAR', true, 'trial business data'),
  ('bnx.source_txn_work', 'CLEAR', true, 'trial business data'),
  ('bnx.statement', 'CLEAR', true, 'trial business data'),
  ('bnx.statement_event', 'CLEAR', true, 'trial business data'),
  ('bnx.statement_gap_note', 'CLEAR', true, 'trial business data'),
  ('bnx.table_class', 'KEEP', false, 'table classes'),
  ('bnx.tax_document', 'CLEAR', true, 'trial business data'),
  ('bnx.tax_package', 'CLEAR', true, 'trial business data'),
  ('bnx.tax_slip', 'CLEAR', true, 'trial business data'),
  ('bnx.unresolved_note', 'CLEAR', true, 'trial business data'),
  ('bnx.valuation', 'CLEAR', true, 'trial business data'),
  ('bnx.work_item', 'CLEAR', false, 'queued work'),
  ('bnx_audit.audit_event', 'KEEP', false, 'the audit chain (BR-INT-8) continues; the clean start is its own event'),
  ('bnx_doc.document_declaration', 'CLEAR', true, 'trial business data'),
  ('bnx_doc.document_discovery', 'CLEAR', true, 'trial business data'),
  ('bnx_doc.document_evidence', 'CLEAR', true, 'trial business data'),
  ('bnx_doc.document_scan', 'CLEAR', true, 'trial business data'),
  ('bnx_doc.document_state_event', 'CLEAR', true, 'trial business data'),
  ('bnx_fed.grant_event', 'CLEAR', true, 'trial business data'),
  ('bnx_fed.instance_key_event', 'KEEP', false, 'federation key'),
  ('bnx_fed.peer', 'KEEP', false, 'federation peers'),
  ('bnx_fed.peer_event', 'KEEP', false, 'federation peers'),
  ('bnx_fed.request_log', 'KEEP', false, 'federation request log (security record)'),
  ('bnx_fed.transfer_pair', 'CLEAR', true, 'trial business data'),
  ('bnx_fed.transfer_pair_event', 'CLEAR', true, 'trial business data'),
  ('bnx_intake.account_identity_signal', 'CLEAR', true, 'trial business data'),
  ('bnx_intake.account_proposal', 'CLEAR', true, 'trial business data'),
  ('bnx_intake.external_index_record', 'CLEAR', true, 'trial business data'),
  ('bnx_intake.external_index_source', 'PARTIAL', false, 'index sources kept but disabled: their index is archived; the Owner enables one again for the new index'),
  ('bnx_intake.index_consumer_cursor', 'CLEAR', true, 'trial business data'),
  ('bnx_intake.index_record_ack', 'CLEAR', true, 'trial business data'),
  ('bnx_intake.intake_exception', 'CLEAR', true, 'trial business data'),
  ('bnx_intake.intake_item', 'CLEAR', true, 'trial business data'),
  ('bnx_intake.mail_folder_route', 'KEEP', false, 'mail configuration (retired)'),
  ('bnx_intake.mail_item', 'CLEAR', true, 'trial business data'),
  ('bnx_intake.mail_route_rule', 'KEEP', false, 'mail configuration (retired)'),
  ('bnx_intake.mail_source', 'KEEP', false, 'mail configuration (retired)'),
  ('bnx_intake.notification', 'CLEAR', false, 'notifications about trial records'),
  ('bnx_intake.project_handoff_message', 'CLEAR', true, 'trial business data'),
  ('bnx_intake.staging_payload', 'PARTIAL', false, 'payloads referenced by kept backup records kept; the rest removed');

create table bnx.clean_start_event(
  seq bigint generated always as identity primary key,
  step text not null check (step in ('ARCHIVE_BEGIN','ARCHIVE','RESET','FIRST_INTAKE')),
  auth_id uuid references bnx.owner_authorization,
  backup_run_id uuid references bnx.backup_run,
  drill_id uuid references bnx.restore_drill,
  detail jsonb not null default '{}' check (jsonb_typeof(detail) = 'object'),
  at timestamptz not null default now(),
  by_session text not null default session_user,
  check (step = 'ARCHIVE' or auth_id is not null));
create trigger t_append_only before update or delete on bnx.clean_start_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('clean_start_event','F');

-- every table of the registered schemas has a class and every class a table
create function bnx.clean_start_classification() returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with t as (select n.nspname || '.' || c.relname tn from pg_class c join pg_namespace n on n.oid = c.relnamespace
              where c.relkind in ('r','p') and not c.relispartition and n.nspname in (select nspname from bnx.schema_registry))
  select jsonb_build_object(
    'unclassified', coalesce((select jsonb_agg(tn order by tn collate "C") from t where tn not in (select table_name from bnx.clean_start_class)), '[]'),
    'stale', coalesce((select jsonb_agg(k.table_name order by k.table_name collate "C") from bnx.clean_start_class k
                        where k.table_name not in (select tn from t)), '[]'),
    'counts', coalesce((select jsonb_object_agg(x.k, x.n) from (select disposition || case when business then '_BUSINESS' else '' end k, count(*) n
                                                        from bnx.clean_start_class group by 1) x), '{}'))
$$;

-- the final archive (BR-RST-1): the latest VERIFIED backup, a PASS restore drill of it, and (compare) its business tables equal now
create function bnx.clean_start_final_archive(p_compare boolean) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare b bnx.backup_run; d bnx.restore_drill; cur jsonb; stale jsonb := '[]'; st text;
begin
  select * into b from bnx.backup_run where outcome = 'VERIFIED' order by ended_at desc nulls last, recorded_at desc limit 1;
  if b.run_id is null then return jsonb_build_object('state', 'MISSING', 'compared', false, 'stale_tables', '[]'::jsonb); end if;
  select * into d from bnx.restore_drill where backup_run_id = b.run_id and outcome = 'PASS' order by ended_at desc nulls last, recorded_at desc limit 1;
  if p_compare and d.drill_id is not null then
    cur := bnx.bkp_header_facts() -> 'tables';
    select coalesce(jsonb_agg(k.table_name order by k.table_name collate "C"), '[]') into stale
      from bnx.clean_start_class k
     where k.business and (cur -> k.table_name) is distinct from (b.header_facts -> 'tables' -> k.table_name);
  end if;
  st := case when d.drill_id is null then 'UNVERIFIED' when not p_compare then 'NOT_COMPARED'
             when jsonb_array_length(stale) > 0 then 'STALE' else 'VERIFIED' end;
  return jsonb_build_object('state', st, 'backup_run_id', b.run_id, 'local_date', b.local_date, 'ended_at', b.ended_at, 'tier', b.tier,
    'ledger_version', b.ledger_version, 'drill_id', d.drill_id, 'drill_kind', d.kind, 'drill_ended_at', d.ended_at,
    'compared', p_compare and d.drill_id is not null, 'stale_tables', stale);
end $$;

create function bnx.clean_start_fail_archive(fa jsonb) returns void
language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  case fa->>'state'
    when 'MISSING' then perform bnx.fail('FINAL_ARCHIVE_MISSING', 'P0409', 'no verified backup');
    when 'UNVERIFIED' then perform bnx.fail('FINAL_ARCHIVE_UNVERIFIED', 'P0409', 'the latest verified backup has no passed restore drill');
    when 'STALE' then perform bnx.fail('FINAL_ARCHIVE_STALE', 'P0409',
      'business data changed after the latest verified backup: ' || (select string_agg(x, ', ') from jsonb_array_elements_text(fa->'stale_tables') x));
    else null;
  end case;
end $$;

-- NONE (never reset), HOLD (reset; the first real-data intake waits for FIRST_REAL_INTAKE), OPEN (first intake done)
create function bnx.clean_start_hold() returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare r bnx.clean_start_event; f bnx.clean_start_event;
begin
  select * into r from bnx.clean_start_event where step = 'RESET' order by seq desc limit 1;
  if r.seq is null then return jsonb_build_object('state', 'NONE'); end if;
  select * into f from bnx.clean_start_event where step = 'FIRST_INTAKE' and seq > r.seq order by seq limit 1;
  return jsonb_build_object('state', case when f.seq is null then 'HOLD' else 'OPEN' end, 'reset_seq', r.seq, 'reset_at', r.at,
                            'first_intake_at', f.at, 'first_intake_table', f.detail->>'table');
end $$;

-- the archive state since the last reset: NONE, STARTED (begun, not recorded) or ARCHIVED
create function bnx.clean_start_archive_state() returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare lr bigint; b bnx.clean_start_event; r bnx.clean_start_event;
begin
  select max(seq) into lr from bnx.clean_start_event where step = 'RESET';
  select * into r from bnx.clean_start_event where step = 'ARCHIVE' and seq > coalesce(lr, 0) order by seq desc limit 1;
  if r.seq is not null then
    return jsonb_build_object('state', 'ARCHIVED', 'seq', r.seq, 'at', r.at, 'mode', r.detail->>'mode',
                              'items', jsonb_array_length(coalesce(r.detail->'items', '[]')));
  end if;
  select * into b from bnx.clean_start_event where step = 'ARCHIVE_BEGIN' and seq > coalesce(lr, 0) order by seq desc limit 1;
  if b.seq is not null then
    return jsonb_build_object('state', 'STARTED', 'seq', b.seq, 'at', b.at, 'auth_id', b.auth_id, 'backup_run_id', b.backup_run_id);
  end if;
  return jsonb_build_object('state', 'NONE');
end $$;

create function bnx.clean_start_partial_supported() returns text[]
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select array['bnx.ai_connection','bnx.ai_connection_subset','bnx.brand_issuer_event','bnx.exec_lease','bnx.institution',
               'bnx.institution_identifier','bnx.institution_name','bnx.institution_relationship_event','bnx.ledger_account',
               'bnx.retired_code','bnx_intake.external_index_source','bnx_intake.staging_payload']
$$;

create function bnx.clean_start_qname(p text) returns text
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select format('%I.%I', split_part(p, '.', 1), split_part(p, '.', 2))
$$;

-- what the tool shows before it acts (read-only; hashes every table when the final archive is compared)
create function bnx.clean_start_plan() returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare cls jsonb; fa jsonb; arc jsonb; hold jsonb; t record; n bigint; biz bigint := 0; ops bigint := 0; per jsonb := '{}';
        ab text[] := '{}'; rb text[] := '{}'; auths jsonb; avail text[];
begin
  cls := bnx.clean_start_classification();
  fa := bnx.clean_start_final_archive(true);
  arc := bnx.clean_start_archive_state();
  hold := bnx.clean_start_hold();
  for t in select table_name, business from bnx.clean_start_class k where disposition = 'CLEAR'
             and to_regclass(bnx.clean_start_qname(k.table_name)) is not null order by 1 loop
    execute 'select count(*) from ' || bnx.clean_start_qname(t.table_name) into n;
    if n > 0 then per := per || jsonb_build_object(t.table_name, n); end if;
    if t.business then biz := biz + n; else ops := ops + n; end if;
  end loop;
  select coalesce(jsonb_agg(bnx.owner_authorization_json(o, now()) order by o.recorded_at desc), '[]'),
         coalesce(array_agg(o.action) filter (where bnx.owner_authorization_state(o, now()) = 'AVAILABLE'), '{}')
    into auths, avail from bnx.owner_authorization o;
  if jsonb_array_length(cls->'unclassified') > 0 or jsonb_array_length(cls->'stale') > 0 then
    ab := ab || 'CLEAN_START_UNCLASSIFIED'::text; rb := rb || 'CLEAN_START_UNCLASSIFIED'::text; end if;
  if (select array_agg(table_name order by table_name collate "C") from bnx.clean_start_class where disposition = 'PARTIAL')
       is distinct from (select array_agg(x order by x collate "C") from unnest(bnx.clean_start_partial_supported()) x) then
    rb := rb || 'CLEAN_START_UNSUPPORTED_PARTIAL'::text; end if;
  if exists (select 1 from bnx.exec_lease where completed_at is null and expires_at > now()) then rb := rb || 'CLEAN_START_JOB_RUNNING'::text; end if;
  if fa->>'state' <> 'VERIFIED' then ab := ab || ('FINAL_ARCHIVE_' || (fa->>'state')); rb := rb || ('FINAL_ARCHIVE_' || (fa->>'state')); end if;
  if arc->>'state' = 'ARCHIVED' then ab := ab || 'CLEAN_START_ARCHIVED'::text;
  elsif arc->>'state' = 'NONE' and not ('ARCHIVE_MOVE' = any(avail)) then ab := ab || 'OWNER_AUTHORIZATION_MISSING:ARCHIVE_MOVE'::text; end if;
  if arc->>'state' <> 'ARCHIVED' then rb := rb || 'CLEAN_START_ARCHIVE_MISSING'::text; end if;
  if not ('RESET' = any(avail)) then rb := rb || 'OWNER_AUTHORIZATION_MISSING:RESET'::text; end if;
  return jsonb_build_object('database', current_database(), 'at', now(), 'classification', cls, 'final_archive', fa,
    'archive', arc, 'hold', hold, 'authorizations', auths,
    'rows_to_clear', jsonb_build_object('business', biz, 'operations', ops, 'tables', per),
    'archive_ready', arc->>'state' = 'STARTED' or cardinality(ab) = 0, 'archive_blockers', to_jsonb(ab),
    'reset_ready', cardinality(rb) = 0, 'reset_blockers', to_jsonb(rb));
end $$;

-- =====================================================================================================================
-- Part 3. Archive of the old derived folders (BR-RST-1: archived, not destroyed)
-- =====================================================================================================================
create function bnx.clean_start_archive_begin() returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare arc jsonb; cls jsonb; fa jsonb; aid uuid; s bigint;
begin
  if session_user <> 'bnx_migrator' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.clean_start'));
  arc := bnx.clean_start_archive_state();
  if arc->>'state' = 'ARCHIVED' then return arc; end if;
  if arc->>'state' = 'STARTED' then return arc || jsonb_build_object('state', 'RESUMED'); end if;
  cls := bnx.clean_start_classification();
  if jsonb_array_length(cls->'unclassified') > 0 or jsonb_array_length(cls->'stale') > 0 then
    perform bnx.fail('CLEAN_START_UNCLASSIFIED', 'P0409', left(((cls->'unclassified') || (cls->'stale'))::text, 500)); end if;
  fa := bnx.clean_start_final_archive(true);
  perform bnx.clean_start_fail_archive(fa);
  aid := bnx.owner_authorization_take('ARCHIVE_MOVE', 'archive of the old derived folders',
                                      jsonb_build_object('backup_run_id', fa->>'backup_run_id'));
  insert into bnx.clean_start_event(step, auth_id, backup_run_id, drill_id, detail)
  values ('ARCHIVE_BEGIN', aid, (fa->>'backup_run_id')::uuid, (fa->>'drill_id')::uuid, jsonb_build_object('final_archive', fa))
  returning seq into s;
  perform bnx.audit(row(null, null, 'installer', null, null)::bnx.actor, 'clean_start_archive_begin',
                    jsonb_build_object('seq', s, 'auth_id', aid, 'backup_run_id', fa->>'backup_run_id'), '{}'::jsonb, null);
  return jsonb_build_object('state', 'STARTED', 'seq', s, 'auth_id', aid, 'backup_run_id', fa->>'backup_run_id', 'drill_id', fa->>'drill_id');
end $$;

-- detail: {mode MOVE|VERIFY, archive_folder_id, archive_folder_name, items [{id, name, kind FOLDER|FILE, files, bytes}], absent [names]}
create function bnx.clean_start_archive_record(p_seq bigint, p_detail jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare arc jsonb; it jsonb; nm text; nf bigint := 0; s bigint;
begin
  if session_user <> 'bnx_migrator' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.clean_start'));
  arc := bnx.clean_start_archive_state();
  if arc->>'state' is distinct from 'STARTED' or (arc->>'seq')::bigint is distinct from p_seq then
    perform bnx.fail('CLEAN_START_ARCHIVE_NOT_STARTED', 'P0409', arc->>'state'); end if;
  if jsonb_typeof(p_detail) is distinct from 'object'
     or exists (select 1 from jsonb_object_keys(p_detail) k where k not in ('mode','archive_folder_id','archive_folder_name','items','absent'))
     or coalesce(p_detail->>'mode', '') not in ('MOVE','VERIFY')
     or coalesce(p_detail->>'archive_folder_id', '') !~ '^[A-Za-z0-9_-]{10,200}$'
     or jsonb_typeof(p_detail->'items') is distinct from 'array' or jsonb_array_length(p_detail->'items') > 50
     or (p_detail ? 'absent' and (jsonb_typeof(p_detail->'absent') <> 'array' or jsonb_array_length(p_detail->'absent') > 20)) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'archive detail'); end if;
  nm := bnx.gov_text(p_detail->'archive_folder_name', 'archive_folder_name', 200, true);
  if cardinality(bnx.oplog_text_problems(nm)) > 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'archive_folder_name'); end if;
  for it in select * from jsonb_array_elements(p_detail->'items') loop
    if jsonb_typeof(it) <> 'object' or coalesce(it->>'id', '') !~ '^[A-Za-z0-9_-]{10,200}$' or coalesce(it->>'kind', '') not in ('FOLDER','FILE')
       or coalesce(it->>'files', '') !~ '^[0-9]{1,9}$' or coalesce(it->>'bytes', '') !~ '^[0-9]{1,15}$' then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'archive item'); end if;
    nm := bnx.gov_text(it->'name', 'item name', 200, true);
    if cardinality(bnx.oplog_text_problems(nm)) > 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'item name'); end if;
    nf := nf + (it->>'files')::bigint;
  end loop;
  insert into bnx.clean_start_event(step, detail) values ('ARCHIVE', p_detail || jsonb_build_object('begin_seq', p_seq)) returning seq into s;
  perform bnx.audit(row(null, null, 'installer', null, null)::bnx.actor, 'clean_start_archive',
                    jsonb_build_object('seq', s, 'begin_seq', p_seq, 'mode', p_detail->>'mode', 'items', jsonb_array_length(p_detail->'items'),
                                       'files', nf), '{}'::jsonb, null);
  return jsonb_build_object('state', 'ARCHIVED', 'seq', s, 'begin_seq', p_seq, 'items', jsonb_array_length(p_detail->'items'), 'files', nf);
end $$;

-- =====================================================================================================================
-- Part 4. The reset (BR-RST-1)
-- =====================================================================================================================
create function bnx.clean_start_reset(p_confirm text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare cls jsonb; fa jsonb; arc jsonb; aid uuid; t record; n bigint; counts jsonb := '{}'; total bigint := 0; ntab int := 0;
        f_partial text[] := array['bnx.ai_connection_subset','bnx.institution_identifier','bnx.institution_name',
                                  'bnx.institution_relationship_event','bnx.brand_issuer_event','bnx.retired_code'];
        keep_inst uuid[]; k_sub bnx.ai_connection_subset[]; k_iid bnx.institution_identifier[]; k_inm bnx.institution_name[];
        k_irl bnx.institution_relationship_event[]; k_bie bnx.brand_issuer_event[]; k_rc bnx.retired_code[];
        part jsonb := '{}'; v bigint; s bigint; det jsonb;
begin
  if session_user <> 'bnx_migrator' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  if p_confirm is distinct from current_database() then
    perform bnx.fail('CLEAN_START_CONFIRM', 'P0422', 'confirm with the name of the database to reset'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.clean_start'));
  cls := bnx.clean_start_classification();
  if jsonb_array_length(cls->'unclassified') > 0 or jsonb_array_length(cls->'stale') > 0 then
    perform bnx.fail('CLEAN_START_UNCLASSIFIED', 'P0409', left(((cls->'unclassified') || (cls->'stale'))::text, 500)); end if;
  if (select array_agg(table_name order by table_name collate "C") from bnx.clean_start_class where disposition = 'PARTIAL')
       is distinct from (select array_agg(x order by x collate "C") from unnest(bnx.clean_start_partial_supported()) x) then
    perform bnx.fail('CLEAN_START_UNSUPPORTED_PARTIAL', 'P0409', 'a PARTIAL table without its rule'); end if;
  if exists (select 1 from bnx.exec_lease where completed_at is null and expires_at > now()) then
    -- a lease that was not completed (a job still running, or one that found nothing to do) ends at its expiry (20 minutes)
    perform bnx.fail('CLEAN_START_JOB_RUNNING', 'P0409', 'an unattended job holds a lease until '
      || (select to_char(max(expires_at) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') from bnx.exec_lease
           where completed_at is null and expires_at > now()) || '; reset after it ends'); end if;
  fa := bnx.clean_start_final_archive(true);
  perform bnx.clean_start_fail_archive(fa);
  arc := bnx.clean_start_archive_state();
  if arc->>'state' <> 'ARCHIVED' then perform bnx.fail('CLEAN_START_ARCHIVE_MISSING', 'P0409', 'archive the old derived folders first'); end if;
  aid := bnx.owner_authorization_take('RESET', 'clean start reset', jsonb_build_object('backup_run_id', fa->>'backup_run_id'));

  -- rows kept by the rules of the append-only PARTIAL tables, copied before the truncation
  with recursive k(id) as (
    select i.id from bnx.institution i where i.status in ('ACTIVE_SEED','VERIFIED_ACTIVE')
    union select r.institution_id from bnx_intake.mail_folder_route r where r.institution_id is not null
    union select i.id from bnx.institution i join k on i.merged_into_id = k.id where i.status = 'MERGED_INTO')
  select coalesce(array_agg(id), '{}') into keep_inst from k;
  k_sub := array(select x from bnx.ai_connection_subset x where x.kind <> 'account_currency');
  k_iid := array(select x from bnx.institution_identifier x where x.institution_id = any(keep_inst));
  k_inm := array(select x from bnx.institution_name x where x.institution_id = any(keep_inst));
  k_irl := array(select x from bnx.institution_relationship_event x where x.institution_id = any(keep_inst)
                   and (x.related_institution_id is null or x.related_institution_id = any(keep_inst)));
  k_bie := array(select x from bnx.brand_issuer_event x where x.institution_id is null or x.institution_id = any(keep_inst));
  k_rc := array(select x from bnx.retired_code x where x.institution_id is null or x.institution_id = any(keep_inst));

  for t in select table_name from bnx.clean_start_class where disposition = 'CLEAR' order by 1 loop
    execute 'select count(*) from ' || bnx.clean_start_qname(t.table_name) into n;
    if n > 0 then counts := counts || jsonb_build_object(t.table_name, n); end if;
    total := total + n; ntab := ntab + 1;
  end loop;
  execute 'truncate table ' || (select string_agg(bnx.clean_start_qname(x), ', ' order by x collate "C")
                                  from (select table_name x from bnx.clean_start_class where disposition = 'CLEAR'
                                        union all select unnest(f_partial)) u);
  insert into bnx.ai_connection_subset select * from unnest(k_sub);
  insert into bnx.institution_identifier select * from unnest(k_iid);
  insert into bnx.institution_name select * from unnest(k_inm);
  insert into bnx.institution_relationship_event overriding system value select * from unnest(k_irl);
  insert into bnx.brand_issuer_event overriding system value select * from unnest(k_bie);
  insert into bnx.retired_code select * from unnest(k_rc);
  part := jsonb_build_object('bnx.ai_connection_subset', cardinality(k_sub), 'bnx.institution_identifier', cardinality(k_iid),
    'bnx.institution_name', cardinality(k_inm), 'bnx.institution_relationship_event', cardinality(k_irl),
    'bnx.brand_issuer_event', cardinality(k_bie), 'bnx.retired_code', cardinality(k_rc));

  -- the other PARTIAL tables
  delete from bnx.institution where id <> all(keep_inst);
  get diagnostics n = row_count; part := part || jsonb_build_object('bnx.institution:removed', n);
  delete from bnx.ledger_account la where not exists (select 1 from bnx.category_version c where c.category_id = la.id);
  get diagnostics n = row_count; part := part || jsonb_build_object('bnx.ledger_account:removed', n);
  delete from bnx_intake.staging_payload p
   where not exists (select 1 from bnx.backup_run b where b.staging_id = p.id)
     and not exists (select 1 from bnx.restore_drill d where d.staging_id = p.id)
     and not exists (select 1 from bnx.backup_object_event e where e.staging_id = p.id)
     and not exists (select 1 from bnx.backup_neon_copy c where c.staging_id = p.id);
  get diagnostics n = row_count; part := part || jsonb_build_object('bnx_intake.staging_payload:removed', n);
  delete from bnx.exec_lease l where not exists (select 1 from bnx_intake.staging_payload p where p.lease_id = l.lease_id);
  get diagnostics n = row_count; part := part || jsonb_build_object('bnx.exec_lease:removed', n);
  update bnx.ai_connection set account_currency_ids = '{}' where cardinality(account_currency_ids) > 0;
  get diagnostics n = row_count; part := part || jsonb_build_object('bnx.ai_connection:consent_emptied', n);
  update bnx_intake.external_index_source set enabled = false where enabled;
  get diagnostics n = row_count; part := part || jsonb_build_object('bnx_intake.external_index_source:disabled', n);

  v := bnx.next_version();
  det := jsonb_build_object('cleared_rows', total, 'cleared_tables', ntab, 'cleared', counts, 'partial', part,
                            'archive_seq', arc->'seq', 'ledger_version', v, 'database', current_database());
  insert into bnx.clean_start_event(step, auth_id, backup_run_id, drill_id, detail)
  values ('RESET', aid, (fa->>'backup_run_id')::uuid, (fa->>'drill_id')::uuid, det) returning seq into s;
  perform bnx.audit(row(null, null, 'installer', null, null)::bnx.actor, 'clean_start_reset',
                    jsonb_build_object('seq', s, 'auth_id', aid, 'backup_run_id', fa->>'backup_run_id', 'cleared_rows', total,
                                       'cleared_tables', ntab), det, v);
  return jsonb_build_object('state', 'RESET', 'seq', s, 'auth_id', aid, 'ledger_version', v, 'cleared_rows', total,
                            'cleared_tables', ntab, 'cleared', counts, 'partial', part, 'hold', bnx.clean_start_hold());
end $$;

-- ---------- MODIFY bnx.backup_trash_due (9084) ----------
-- 9088 (BR-RST-1: the final archive is kept, verified recoverable; historical backups are kept): the backup a RESET named as its
-- final archive is pinned. Latest-only retention never moves it to the Drive trash, whatever backups follow the reset.
create or replace function bnx.backup_trash_due() returns setof bnx.backup_run
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r.* from bnx.backup_run r
   where r.tier = 'LATEST' and r.outcome = 'VERIFIED' and bnx.backup_superseded_at(r.run_id) is not null
     and not exists (select 1 from bnx.backup_object_event e where e.run_id = r.run_id and e.event = 'TRASHED')
     and not exists (select 1 from bnx.clean_start_event c where c.step = 'RESET' and c.backup_run_id = r.run_id)        -- 9088
   order by r.started_at
$$;

-- ---------- MODIFY bnx.backup_key_prune_after (9084) ----------
-- 9088: the keys of a pinned final archive are needed for as long as the archive is kept (never pruned).
create or replace function bnx.backup_key_prune_after(p_key text) returns timestamptz
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case
    when exists (select 1 from bnx.backup_reference() ref where ref.run_id is not null and ref.manifest->'keys' ? p_key) then 'infinity'::timestamptz
    when exists (select 1 from bnx.clean_start_event c join bnx.backup_run r on r.run_id = c.backup_run_id                   -- 9088
                  where c.step = 'RESET' and (r.drill_key_id = p_key or r.owner_key_id = p_key or r.manifest->'keys' ? p_key))  -- 9088
      then 'infinity'::timestamptz                                                                                              -- 9088
    else (select max(case when r.tier = 'LATEST'
                          then coalesce(bnx.backup_superseded_at(r.run_id) + make_interval(days => (bnx.backup_regime_at()).trash_grace_days),
                                        'infinity'::timestamptz)
                          else r.retain_until end)
            from bnx.backup_run r where (r.drill_key_id = p_key or r.owner_key_id = p_key) and (r.tier <> 'LATEST' or r.outcome = 'VERIFIED'))
  end
$$;

-- ---------- FIX bnx.cmd_record_ownership (9086) ----------
-- 9086 checked each event's kind against legal_owner and beneficial_owner only, so the tax allocation of 9070 (kind
-- tax_allocation: who is taxed on the account, with shares) was refused VALIDATION_FAILED kind (AT-BR-S10, S11, S16, S19, S27,
-- S28). The kinds are now those of the table's CHECK (9070). Nothing else changes.
create or replace function bnx.cmd_record_ownership(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint; e jsonb; sh numeric;
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'record_ownership', cmd); if rc is not null then return rc; end if;
  if not exists (select 1 from bnx.account where id = (cmd->>'account_id')::uuid) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if jsonb_typeof(cmd->'events') is distinct from 'array' or jsonb_array_length(cmd->'events') = 0 then   -- 9040
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'events'); end if;                                     -- 9040
  for e in select * from jsonb_array_elements(cmd->'events') loop                                         -- 9086
    if jsonb_typeof(e) is distinct from 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'events'); end if;
    if coalesce(e->>'kind', '') not in ('legal_owner', 'beneficial_owner', 'tax_allocation') then                   -- 9088
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'kind'); end if;
    if coalesce(e->>'event', '') not in ('set', 'ended') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'event'); end if;
    if coalesce(e->>'party_id', '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       or not exists (select 1 from bnx.party where id = (e->>'party_id')::uuid) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'party_id'); end if;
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
              coalesce(cmd->>'evidence_kind', 'owner_confirmed'), v, a.member_id);
    exception when unique_violation then perform bnx.fail('OWNERSHIP_TIE', 'P0409');
    end;
  end loop;
  set constraints all immediate;   -- surface OWNERSHIP_OVER_100 inside the command
  perform bnx.audit(a, 'record_ownership', jsonb_build_object('account_id', cmd->>'account_id'), cmd, v);
  return bnx.idem_end(a, 'record_ownership', cmd, jsonb_build_object('ledger_version', v));
end $$;

-- ---------- FIX bnx.cmd_reassign_account_institution (9006) ----------
-- The audit subject named the two institution UUIDs 'from' and 'to'. Those keys are not identifier keys for the 9011 guard C2
-- (the UUID/hex exemption needs a key ending in id, uuid, ...), so an institution whose UUID holds a Luhn-valid 9-digit run in
-- its 12-character group refused every reassignment to or from it with SIN_CANDIDATE (AT-REG-18 on PG17 C at ab229e5; about
-- 0.1 % per UUID, the class 9030 fixed for correct_transaction). The keys are now from_institution_id and to_institution_id;
-- nothing reads them. Earlier audit events keep their keys (append-only).
create or replace function bnx.cmd_reassign_account_institution(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; rc jsonb; acc record; tgt record; v bigint; prior uuid; e uuid;
        reason text := coalesce(cmd->>'reason', 'CORRECTION');
begin
  role := bnx.require(a, 3);
  if role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  perform bnx.require_t3_fresh(a);
  rc := bnx.idem_begin(a, 'reassign_account_institution', cmd); if rc is not null then return rc; end if;
  if reason not in ('CORRECTION','BRAND_MIGRATION','VERIFICATION','MERGE') or coalesce(cmd->>'authorization_ref', '') = '' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'reason/authorization_ref'); end if;
  select * into acc from bnx.account where id = (cmd->>'account_id')::uuid for update;
  if not found or acc.institution_id is null then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  select * into tgt from bnx.institution where id = (cmd->>'institution_id')::uuid;
  if not found or tgt.status not in ('ACTIVE_SEED','VERIFIED_ACTIVE') then perform bnx.fail('INSTITUTION_NOT_ELIGIBLE', 'P0422'); end if;
  if tgt.id = acc.institution_id then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'same institution'); end if;
  v := bnx.next_version();
  select id into prior from bnx.account_institution_event where account_id = acc.id order by event_seq desc limit 1;
  insert into bnx.account_institution_event(account_id, institution_id, reason, effective_from, recorded_version, actor_member_id,
                                            authorization_ref, prior_event_id)
  values (acc.id, tgt.id, reason, coalesce((cmd->>'effective_from')::date, current_date), v, a.member_id, cmd->>'authorization_ref', prior)
  returning id into e;
  perform set_config('bnx.institution_reassign', pg_current_xact_id()::text, true);
  update bnx.account set institution_id = tgt.id,
         region_scope = coalesce(bnx.region_of_jurisdiction(tgt.jurisdiction), region_scope),
         institution_grandfathered = false
   where id = acc.id;
  perform set_config('bnx.institution_reassign', '', true);
  perform bnx.audit(a, 'reassign_account_institution', jsonb_build_object('account_id', acc.id,
                    'from_institution_id', acc.institution_id, 'to_institution_id', tgt.id, 'event_id', e), cmd, v);    -- 9088
  return bnx.idem_end(a, 'reassign_account_institution', cmd, jsonb_build_object('event_id', e, 'ledger_version', v));
end $$;

-- ---------- FIX bnx.cmd_file_tax_document (9082) ----------
-- The revised document is a UUID under the key revision_of, which has no id token, so the SIN guard of bnx.audit read it as
-- free text and refused, about 0.1 % of the time and then for good, a revision of a document whose UUID holds a Luhn-valid
-- 9-digit run (the class 9047 fixed for merge_into). It is audited as revision_of_id; the request and its idempotency hash
-- are unchanged. Found by a static sweep after AT-REG-18 failed on PG17 C: these two were the last UUID values under keys
-- without an id token, in audit subjects and in command input schemas.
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
                                                               'state', r->>'state'),
                    case when cmd ? 'revision_of' then (cmd - 'revision_of') || jsonb_build_object('revision_of_id', cmd->'revision_of')  -- 9088
                         else cmd end, (r->>'ledger_version')::bigint);
  return bnx.idem_end(a, 'file_tax_document', cmd, r || jsonb_build_object('tax_document_id', r->'filings'->0->'tax_document_id'));
end $function$;

-- =====================================================================================================================
-- Part 5. The first real-data intake hold (BR-RST-2)
-- =====================================================================================================================
create function bnx.trg_first_real_intake() returns trigger
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare r bigint; aid uuid; tn text := tg_table_schema || '.' || tg_table_name;
begin
  if bnx.restore_mode() or not exists (select 1 from ins) then return null; end if;     -- an insert of no row is no intake
  select max(seq) into r from bnx.clean_start_event where step = 'RESET';
  if r is null or exists (select 1 from bnx.clean_start_event where step = 'FIRST_INTAKE' and seq > r) then return null; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.clean_start'));
  if exists (select 1 from bnx.clean_start_event where step = 'FIRST_INTAKE' and seq > r) then return null; end if;
  aid := bnx.owner_authorization_take('FIRST_REAL_INTAKE', 'first real-data intake after the clean start', jsonb_build_object('table', tn));
  insert into bnx.clean_start_event(step, auth_id, detail) values ('FIRST_INTAKE', aid, jsonb_build_object('table', tn, 'reset_seq', r));
  perform bnx.audit(row(null, null, 'system', null, null)::bnx.actor, 'clean_start_first_intake',
                    jsonb_build_object('auth_id', aid, 'table', tn), '{}'::jsonb, null);
  return null;
end $$;

do $$
declare t text;
begin
  foreach t in array array['bnx.posting_plan','bnx.journal_entry','bnx.intake_batch','bnx.intake_file','bnx.onboarding_job','bnx.mail_read',
                           'bnx.statement','bnx.source_txn','bnx.balance_observation_event','bnx.document','bnx.evidence_object',
                           'bnx.institution_discovery_candidate','bnx_doc.document_discovery','bnx_intake.intake_item',
                           'bnx_intake.mail_item','bnx_intake.account_proposal'] loop
    execute format('create trigger t_first_real_intake after insert on %s referencing new table as ins for each statement '
                   'execute function bnx.trg_first_real_intake()', bnx.clean_start_qname(t));
  end loop;
end $$;

-- =====================================================================================================================
-- Part 6. Status (PWA and AI hosts)
-- =====================================================================================================================
create function bnx.q_clean_start_status(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); cls jsonb;
begin
  perform bnx.require(a, 0);
  cls := bnx.clean_start_classification();
  return jsonb_build_object('at', now(), 'timezone', bnx.instance_tz(), 'hold', bnx.clean_start_hold(),
    'archive', bnx.clean_start_archive_state(), 'final_archive', bnx.clean_start_final_archive(false),
    'classification', jsonb_build_object('counts', cls->'counts', 'complete',
                        jsonb_array_length(cls->'unclassified') = 0 and jsonb_array_length(cls->'stale') = 0),
    'authorizations', coalesce((select jsonb_agg(bnx.owner_authorization_json(o, now()) order by o.recorded_at desc)
                                  from (select * from bnx.owner_authorization order by recorded_at desc limit 50) o), '[]'),
    'events', coalesce((select jsonb_agg(jsonb_build_object('seq', e.seq, 'step', e.step, 'at', e.at, 'auth_id', e.auth_id,
                                                            'backup_run_id', e.backup_run_id, 'drill_id', e.drill_id) order by e.seq desc)
                          from (select * from bnx.clean_start_event order by seq desc limit 50) e), '[]'));
end $$;

-- =====================================================================================================================
-- Function scopes (MCP tool names) and grants
-- =====================================================================================================================
insert into bnx.function_scope(function_name, scope, legacy_read, legacy_propose, needs_ac_subset, note) values
  ('q_clean_start_status', null, false, false, false, 'sys.clean_start.status');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_ai_session_end(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_ai_session_end","description":"End an AI work session after appending its end-of-session entry to the log: session_id, log_revision_id and log_export_sha256 of the log after your entry. An unchanged log is refused (LOG_NOT_WRITTEN). Changes no ledger data","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"log_export_sha256":{"description":"SHA-256 of the Doc's plain-text export after your entry","pattern":"^[0-9a-f]{64}$","type":"string"},"log_revision_id":{"description":"Drive revision id of the log Doc after your end-of-session entry","pattern":"^[A-Za-z0-9_-]{1,200}$","type":"string"},"session_id":{"description":"From sys.session.start","format":"uuid","type":"string"}},"required":["session_id","log_revision_id","log_export_sha256"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.session.end","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"already":{"description":"true when the session had already ended (a retry)","type":"boolean"},"session":{"additionalProperties":true,"properties":{"end_revision_id":{"type":["string","null"]},"ended_at":{"type":["string","null"]},"host_profile":{"type":["string","null"]},"log_month":{"type":"string"},"log_revision_id":{"type":["string","null"]},"session_id":{"format":"uuid","type":"string"},"started_at":{"type":"string"},"state":{"description":"OPEN, ENDED or UNFINISHED","type":"string"},"unfinished_seen_by":{"type":["string","null"]}},"required":["session_id","log_month","started_at","state"],"type":"object"}},"required":["session","already"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/ai_session_end","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_ai_session_start(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_ai_session_start","description":"Start an AI work session after reading the current month's operating log (BR-AI-7): log_month (YYYY-MM in the instance time zone), log_revision_id and log_export_sha256 of the Doc you read. Returns the session id and the earlier sessions that never ended, which you record in the log as unfinished. Changes no ledger data","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"log_export_sha256":{"description":"SHA-256 of the Doc's plain-text export you read","pattern":"^[0-9a-f]{64}$","type":"string"},"log_month":{"description":"Month of the log Doc you read (Balnexa_Daily_Log_YYYY-MM), in the instance time zone","pattern":"^[0-9]{4}-(0[1-9]|1[0-2])$","type":"string"},"log_revision_id":{"description":"Drive revision id of the log Doc you read","pattern":"^[A-Za-z0-9_-]{1,200}$","type":"string"}},"required":["log_month","log_revision_id","log_export_sha256"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.session.start","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"end_entry_parts":{"items":{"type":"string"},"type":"array"},"log_doc_name":{"type":"string"},"log_month":{"description":"YYYY-MM in the instance time zone","type":"string"},"session_id":{"format":"uuid","type":"string"},"timezone":{"type":"string"},"unfinished":{"description":"Earlier sessions that never wrote their end entry, now recorded as unfinished: write them into the log","items":{"additionalProperties":true,"properties":{"host_profile":{"type":["string","null"]},"log_month":{"type":"string"},"session_id":{"format":"uuid","type":"string"},"started_at":{"type":"string"}},"required":["session_id","started_at","log_month"],"type":"object"},"type":"array"}},"required":["session_id","log_month","timezone","unfinished","log_doc_name","end_entry_parts"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/ai_session_start","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_owner_authorization(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_record_owner_authorization","description":"Owner, in the app only: record one authorization of a clean-start step: action (ARCHIVE_MOVE, RESET, PRODUCTION_DEPLOY or FIRST_REAL_INTAKE), authorized_on (the day given, within the last 30 days), reference (where it was given) and an optional note. Valid 30 days; consumed once by its step","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"action":{"description":"The clean-start step the Owner authorized","enum":["ARCHIVE_MOVE","RESET","PRODUCTION_DEPLOY","FIRST_REAL_INTAKE"],"type":"string"},"authorized_on":{"description":"The day the Owner gave it: today or within the last 30 days","format":"date","type":"string"},"note":{"maxLength":500,"minLength":1,"type":"string"},"reference":{"description":"Where it was given, e.g. the message or minute that records it","maxLength":120,"minLength":1,"type":"string"}},"required":["action","authorized_on","reference"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.record_owner_authorization","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"action":{"enum":["ARCHIVE_MOVE","RESET","PRODUCTION_DEPLOY","FIRST_REAL_INTAKE"],"type":"string"},"auth_id":{"format":"uuid","type":"string"},"authorized_on":{"format":"date","type":"string"},"note":{"type":["string","null"]},"purpose":{"type":["string","null"]},"recorded_at":{"type":"string"},"reference":{"type":"string"},"state":{"enum":["AVAILABLE","USED","WITHDRAWN","EXPIRED"],"type":"string"},"used_at":{"type":["string","null"]},"valid_until":{"format":"date","type":"string"}},"required":["auth_id","action","authorized_on","valid_until","reference","recorded_at","state"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/record_owner_authorization","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_runtime_instructions(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_record_runtime_instructions","description":"Record a new version of the household's runtime-instructions Google Doc (BR-AI-2, BR-GEN-8): drive_file_id, drive_revision_id, export_sha256 (SHA-256 of the plain-text export), kind BASE or TEMPORARY (with expires_on, the date it ends), change_class ROUTINE or OWNER_APPROVAL, reason, issue_ref and tests (both required from an AI host). A ROUTINE version is active at once; an OWNER_APPROVAL version waits for the Owner in the app. Changes no ledger data","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"change_class":{"description":"Default ROUTINE; OWNER_APPROVAL waits for the Owner in the app","enum":["ROUTINE","OWNER_APPROVAL"],"type":"string"},"drive_file_id":{"description":"Drive file id of the runtime-instructions Doc","pattern":"^[A-Za-z0-9_-]{10,200}$","type":"string"},"drive_revision_id":{"description":"Drive revision id of the new version","pattern":"^[A-Za-z0-9_-]{1,200}$","type":"string"},"expires_on":{"description":"TEMPORARY only: the last day it applies (today to one year ahead)","format":"date","type":"string"},"export_sha256":{"description":"SHA-256 of its plain-text export","pattern":"^[0-9a-f]{64}$","type":"string"},"issue_ref":{"description":"The issue the change answers, e.g. #12; required from an AI host","pattern":"^(#[0-9]{1,7}|[A-Z][A-Z0-9]{1,15}-[0-9]{1,6})$","type":"string"},"kind":{"description":"Default BASE; a TEMPORARY version needs expires_on","enum":["BASE","TEMPORARY"],"type":"string"},"reason":{"maxLength":500,"minLength":1,"type":"string"},"tests":{"description":"The tests that cover the change; required from an AI host","maxLength":500,"minLength":1,"type":"string"}},"required":["drive_file_id","drive_revision_id","export_sha256","reason"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"sys.instructions.record","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"active":{"additionalProperties":true,"description":"A runtime-instructions version: version, drive_file_id, drive_revision_id, export_sha256, format, export_format, kind, expires_on, ends_at, expired; null when none","properties":{"drive_file_id":{"type":"string"},"drive_revision_id":{"type":"string"},"ends_at":{"type":["string","null"]},"expired":{"type":"boolean"},"expires_on":{"type":["string","null"]},"export_format":{"type":"string"},"export_sha256":{"type":"string"},"format":{"type":"string"},"kind":{"type":"string"},"version":{"type":"integer"}},"type":["object","null"]},"already":{"description":"true when this revision was recorded before","type":"boolean"},"state":{"description":"ACTIVE, or PENDING_OWNER when the Owner must approve it in the app","type":"string"},"version":{"type":"integer"}},"required":["version","state","already"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/record_runtime_instructions","risk_class":"RC-DRAFT","scopes":["finance.draft"],"tier":1,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_report_skill_copies(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_report_skill_copies","description":"Report the Balnexa skill copies this AI host holds: copies [{name, version, sha256 of SKILL.md}]. An active released skill is IN_STEP, STALE or MISSING; a candidate release CANDIDATE, STALE or NOT_HELD; a copy of a skill not in the release RETIRED_COPY or UNKNOWN. A mismatch is reported to the Owner. Changes no ledger data","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"copies":{"description":"Every Balnexa skill copy this host holds","items":{"properties":{"name":{"pattern":"^[a-z][a-z0-9-]{1,63}$","type":"string"},"sha256":{"description":"SHA-256 of the exact bytes of the copy's SKILL.md","pattern":"^[0-9a-f]{64}$","type":"string"},"version":{"pattern":"^[0-9]{1,4}\\.[0-9]{1,4}\\.[0-9]{1,4}$","type":"string"}},"required":["name","version","sha256"],"type":"object"},"maxItems":100,"type":"array"}},"required":["copies"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.skills.report_copies","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"host_profile":{"type":["string","null"]},"in_step":{"type":"integer"},"mismatches":{"type":"integer"},"report":{"type":"integer"},"skills":{"items":{"additionalProperties":true,"properties":{"copy_version":{"type":["string","null"]},"name":{"type":"string"},"released_version":{"type":["string","null"]},"status":{"enum":["IN_STEP","STALE","MISSING","NOT_HELD","CANDIDATE","RETIRED_COPY","UNKNOWN"],"type":"string"}},"required":["name","status"],"type":"object"},"type":"array"}},"required":["skills","mismatches","in_step","report"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/report_skill_copies","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_rollback_runtime_instructions(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_rollback_runtime_instructions","description":"Return the runtime instructions to the version active before the current one, or to to_version (a version that was active before); reason is required. The prior revision id and export hash apply again. Changes no ledger data","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"reason":{"maxLength":500,"minLength":1,"type":"string"},"to_version":{"description":"A version that was active before; default: the one active before the current one","pattern":"^[0-9]{1,9}$","type":["integer","string"]}},"required":["reason"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"sys.instructions.rollback","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"active":{"additionalProperties":true,"description":"A runtime-instructions version: version, drive_file_id, drive_revision_id, export_sha256, format, export_format, kind, expires_on, ends_at, expired; null when none","properties":{"drive_file_id":{"type":"string"},"drive_revision_id":{"type":"string"},"ends_at":{"type":["string","null"]},"expired":{"type":"boolean"},"expires_on":{"type":["string","null"]},"export_format":{"type":"string"},"export_sha256":{"type":"string"},"format":{"type":"string"},"kind":{"type":"string"},"version":{"type":"integer"}},"type":["object","null"]},"from":{"additionalProperties":true,"description":"A runtime-instructions version: version, drive_file_id, drive_revision_id, export_sha256, format, export_format, kind, expires_on, ends_at, expired; null when none","properties":{"drive_file_id":{"type":"string"},"drive_revision_id":{"type":"string"},"ends_at":{"type":["string","null"]},"expired":{"type":"boolean"},"expires_on":{"type":["string","null"]},"export_format":{"type":"string"},"export_sha256":{"type":"string"},"format":{"type":"string"},"kind":{"type":"string"},"version":{"type":"integer"}},"type":["object","null"]},"to":{"additionalProperties":true,"description":"A runtime-instructions version: version, drive_file_id, drive_revision_id, export_sha256, format, export_format, kind, expires_on, ends_at, expired; null when none","properties":{"drive_file_id":{"type":"string"},"drive_revision_id":{"type":"string"},"ends_at":{"type":["string","null"]},"expired":{"type":"boolean"},"expires_on":{"type":["string","null"]},"export_format":{"type":"string"},"export_sha256":{"type":"string"},"format":{"type":"string"},"kind":{"type":"string"},"version":{"type":"integer"}},"type":["object","null"]}},"required":["from","to"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/rollback_runtime_instructions","risk_class":"RC-DRAFT","scopes":["finance.draft"],"tier":1,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_withdraw_owner_authorization(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_withdraw_owner_authorization","description":"Owner, in the app only: withdraw an available authorization (auth_id) with a reason","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"auth_id":{"description":"An AVAILABLE authorization from the clean-start status","format":"uuid","type":"string"},"reason":{"maxLength":200,"minLength":1,"type":"string"}},"required":["auth_id","reason"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.withdraw_owner_authorization","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"action":{"enum":["ARCHIVE_MOVE","RESET","PRODUCTION_DEPLOY","FIRST_REAL_INTAKE"],"type":"string"},"auth_id":{"format":"uuid","type":"string"},"authorized_on":{"format":"date","type":"string"},"note":{"type":["string","null"]},"purpose":{"type":["string","null"]},"recorded_at":{"type":"string"},"reference":{"type":"string"},"state":{"enum":["AVAILABLE","USED","WITHDRAWN","EXPIRED"],"type":"string"},"used_at":{"type":["string","null"]},"valid_until":{"format":"date","type":"string"}},"required":["auth_id","action","authorized_on","valid_until","reference","recorded_at","state"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/withdraw_owner_authorization","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_citation_check(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_citation_check","description":"Check the citations you mean to give before you state a figure (claim_kind figure: a ledger_version and a Balnexa record) or a tax claim (claim_kind tax: a tax slip or tax document). citations [{kind, id}] with kind ledger_version, statement, report_snapshot, tax_slip or tax_document. The operating log and an index summary are never evidence (REFUSED)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"citations":{"items":{"properties":{"id":{"description":"The ledger version number or the record id","maxLength":200,"type":"string"},"kind":{"description":"ledger_version, statement, report_snapshot, tax_slip or tax_document (operating_log and index_summary are refused as evidence)","type":"string"}},"required":["kind","id"],"type":"object"},"maxItems":50,"type":"array"},"claim_kind":{"enum":["figure","tax"],"type":"string"}},"required":["claim_kind","citations"],"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.evidence.check","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"claim_kind":{"enum":["figure","tax"],"type":"string"},"ledger_version":{"type":["integer","null"]},"problems":{"items":{"additionalProperties":true,"properties":{"code":{"type":"string"},"index":{"type":"integer"},"kind":{"type":["string","null"]}},"required":["code"],"type":"object"},"type":"array"},"rule":{"type":"string"},"status":{"enum":["CITED","UNCITED","REFUSED"],"type":"string"}},"required":["claim_kind","status","problems","rule"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/citation_check","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_clean_start_status(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_clean_start_status","description":"The clean-start state of this instance: the first-real-intake hold (NONE, HOLD or OPEN), the archive of the old derived folders (NONE, STARTED or ARCHIVED), the final-archive candidate, the Owner's authorizations (ARCHIVE_MOVE, RESET, PRODUCTION_DEPLOY, FIRST_REAL_INTAKE) with their state, and the latest clean-start events. Changes nothing","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.clean_start.status","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/clean_start_status","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_oplog_entry_check(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_oplog_entry_check","description":"Check an end-of-session entry before you write it to the operating log: entry (text). It must have the parts Operating events, Current status, Open items, Unfinished work and Planned items, and hold no SIN, card or account number, phone number or address. Nothing is stored","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"entry":{"description":"The whole end-of-session entry you mean to append","maxLength":20000,"minLength":1,"type":"string"}},"required":["entry"],"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.oplog.check_entry","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"ok":{"type":"boolean"},"problems":{"items":{"type":"string"},"type":"array"},"rule":{"type":"string"}},"required":["ok","problems","rule"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/oplog_entry_check","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_runtime_instructions_check(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_runtime_instructions_check","description":"Check the runtime-instructions Doc you read before following it: drive_revision_id and export_sha256 of its plain-text export. MATCH only for the active version; STALE means the Doc changed after the active version was recorded (record a new version first); PENDING_OWNER means the Owner has not approved it; NONE_ACTIVE means no version is active","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"drive_revision_id":{"description":"Drive revision id of the runtime-instructions Doc you read","pattern":"^[A-Za-z0-9_-]{1,200}$","type":"string"},"export_sha256":{"description":"SHA-256 of its plain-text export","pattern":"^[0-9a-f]{64}$","type":"string"}},"required":["drive_revision_id","export_sha256"],"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.instructions.check","needs_ac_subset":false,"output_schema":{"additionalProperties":true,"properties":{"active":{"additionalProperties":true,"description":"A runtime-instructions version: version, drive_file_id, drive_revision_id, export_sha256, format, export_format, kind, expires_on, ends_at, expired; null when none","properties":{"drive_file_id":{"type":"string"},"drive_revision_id":{"type":"string"},"ends_at":{"type":["string","null"]},"expired":{"type":"boolean"},"expires_on":{"type":["string","null"]},"export_format":{"type":"string"},"export_sha256":{"type":"string"},"format":{"type":"string"},"kind":{"type":"string"},"version":{"type":"integer"}},"type":["object","null"]},"checked":{"additionalProperties":true,"properties":{"drive_revision_id":{"type":"string"},"export_sha256":{"type":"string"}},"required":["drive_revision_id","export_sha256"],"type":"object"},"note":{"type":["string","null"]},"status":{"enum":["NONE_ACTIVE","MATCH","PENDING_OWNER","STALE"],"type":"string"},"timezone":{"type":"string"}},"required":["status","checked","timezone"],"type":"object"},"provenance":"curated","rest":"/api/v1/queries/runtime_instructions_check","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
