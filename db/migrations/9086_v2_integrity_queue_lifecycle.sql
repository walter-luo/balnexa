-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9086_v2_integrity_queue_lifecycle.sql -- BR V2.1 WP13 part 1: database invariants (BR-INT-1/2/3/7/8), the queue backstop and
-- scheduler outage (BR-BKP-2; AT-BR-QUEUE) and lifecycle checks (BR-INST-1, BR-OPS-3/4; AT-BR-LIFE). docs/v2/WP13_Host_Lifecycle.md.
--   NEW bnx.dispatcher_state (class M, one row): the time of the last backstop tick and of the last tick that read the database.
--   NEW bnx.wrk_dispatch_watch (bnx_worker; called by the dispatcher on every tick that reads the database, before it claims
--       work): on a backstop tick, a previous backstop tick more than one backstop period plus one tick ago (3 h 5 min) means
--       the scheduler missed at least one backstop: the Owner is alerted once (SCHEDULER_GAP, with the gap in minutes). Every
--       queued item older than that bound is reported once (QUEUE_DELAYED) before the tick processes it (catch-up). A tick
--       never wakes the database for the watch alone: idle ticks stay KV-only (AUD-046).
--   MODIFY bnx.cmd_record_ownership (9040): each event is checked before it is stored: kind legal_owner or beneficial_owner,
--       event set or ended, a 'set' share a decimal above 0 and at most 100 (a negative or zero share answered with a raw
--       CHECK violation, which the Gateway reported as "new"), a party that exists, an effective date. VALIDATION_FAILED names
--       the field. Ties (OWNERSHIP_TIE) and totals over 100 % (OWNERSHIP_OVER_100) are unchanged.
--   MODIFY bnx.cmd_set_account_scope (0106): an unknown account is NOT_FOUND, a scope other than individual, joint or corporate
--       and a malformed effective date are VALIDATION_FAILED naming the field (they were raw CHECK and cast errors).
--   NEW bnx.ai_entry_schemas(): the AI-ENTRY contract versions this release understands (ai-entry/2.1, ai-entry/2.2).
--   MODIFY bnx.config_create (9003): a configuration version whose AI-ENTRY schema this release does not understand is refused
--       (AI_ENTRY_INCOMPATIBLE), on every path (Owner draft, installer, adoption).
--   MODIFY bnx.q_config_status (9003): also returns ai_entry {supported, active_schema, compatible} and data_class.
--   MODIFY bnx.wrk_binding_facts (9017): also returns data_class (household_setting, synthetic when unset), for binding B9:
--       the Worker's declared data class (BNX_DATA_CLASS, synthetic when unset) must equal the database's, so a test Worker
--       never serves a real instance and a production Worker never serves a synthetic one (fail closed, BR-INST-1).
--   Legacy direct mail access retired (Owner decision 2026-12-17; BR-IN-6; deferred from WP5):
--   MODIFY bnx.exec_work_order (9085): MAIL_EXACT_FETCH, DOC_DISCOVER of a "mail:" item and DOC_PROCESS of a MAIL_ATTACHMENT
--       discovery are refused (JOB_RETIRED); no lease is issued. MODIFY bnx.wrk_exec_due (9085): such a discovery is not due.
--   MODIFY bnx.stage_jobs (9085): no job stages mail_fetched. MODIFY bnx.wrk_mail_evidence_registered (9010): a fetch result
--       staged before 9086 is REJECTED (MAIL_FETCH_RETIRED) and mail_item is untouched.
--   DROP bnx.cmd_register_mail_source (9010; catalog retired). mail_source, mail_item and their records are kept as history.
set role bnx_definer;

-- ---------- queue: dispatcher watch (AT-BR-QUEUE) ----------
create table bnx.dispatcher_state(singleton boolean primary key default true check (singleton),
  last_backstop_at timestamptz, last_tick_at timestamptz, ticks bigint not null default 0);
insert into bnx.dispatcher_state values (true, null, null, 0);
insert into bnx.table_class values ('dispatcher_state', 'M');

create function bnx.wrk_dispatch_watch(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare at_ timestamptz; back boolean; st bnx.dispatcher_state; gap numeric; alerted boolean := false;
        bound interval := interval '3 hours 5 minutes';             -- BACKSTOP_HOURS + TICK_MINUTES (apps/worker/src/dispatch.js)
        delayed jsonb := '[]'; r record;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  if jsonb_typeof(p) is distinct from 'object' or exists (select 1 from jsonb_object_keys(p) k where k not in ('now', 'backstop')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'dispatch watch'); end if;
  begin at_ := coalesce((p->>'now')::timestamptz, now()); back := coalesce((p->>'backstop')::boolean, false);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'dispatch watch'); end;
  select * into st from bnx.dispatcher_state for update;
  if back then
    if st.last_backstop_at is not null and at_ - st.last_backstop_at > bound then
      gap := round(extract(epoch from at_ - st.last_backstop_at) / 60);
      alerted := bnx.notify('EXCEPTION', 'SCHEDULER_GAP:' || to_char(st.last_backstop_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI"Z"'), true,
        jsonb_build_object('kind', 'SCHEDULER_GAP', 'record_key', to_char(st.last_backstop_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI"Z"'),
                           'count', gap)) is not null;
    end if;
    update bnx.dispatcher_state set last_backstop_at = greatest(coalesce(last_backstop_at, at_), at_);
  end if;
  update bnx.dispatcher_state set last_tick_at = greatest(coalesce(last_tick_at, at_), at_), ticks = ticks + 1;
  for r in select w.id, w.enqueued_at from bnx.work_item w
            where (w.state = 'queued' or (w.state = 'leased' and w.lease_until < now())) and w.enqueued_at < at_ - bound
            order by w.id limit 100 loop
    perform bnx.notify('EXCEPTION', 'QUEUE_DELAYED:' || r.id, true,
      jsonb_build_object('kind', 'QUEUE_DELAYED', 'record_key', r.id::text, 'count', round(extract(epoch from at_ - r.enqueued_at) / 60)));
    delayed := delayed || to_jsonb(r.id);
  end loop;
  return jsonb_build_object('backstop', back, 'gap_minutes', gap, 'gap_alerted', alerted, 'delayed_items', delayed);
end $$;

-- ---------- MODIFY bnx.cmd_record_ownership (9040) ----------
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
    if coalesce(e->>'kind', '') not in ('legal_owner', 'beneficial_owner') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'kind'); end if;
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

-- ---------- MODIFY bnx.cmd_set_account_scope (0106) ----------
create or replace function bnx.cmd_set_account_scope(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v bigint;
begin
  perform bnx.require(a, 3);
  rc := bnx.idem_begin(a, 'set_account_scope', cmd); if rc is not null then return rc; end if;
  if coalesce(cmd->>'account_id', '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'           -- 9086
     or not exists (select 1 from bnx.account where id = (cmd->>'account_id')::uuid) then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if coalesce(cmd->>'ownership_scope', '') not in ('individual', 'joint', 'corporate') then                      -- 9086
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ownership_scope'); end if;
  if coalesce(cmd->>'effective_from', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then                                  -- 9086
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'effective_from'); end if;
  begin perform (cmd->>'effective_from')::date;
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'effective_from'); end;
  v := bnx.next_version();
  begin
    insert into bnx.account_scope_event(id, account_id, ownership_scope, effective_from, recorded_version, actor)
    values (gen_random_uuid(), (cmd->>'account_id')::uuid, cmd->>'ownership_scope', (cmd->>'effective_from')::date, v, a.member_id);
  exception when unique_violation then perform bnx.fail('SCOPE_TIE', 'P0409');
  end;
  perform bnx.audit(a, 'set_account_scope', jsonb_build_object('account_id', cmd->>'account_id'), cmd, v);
  return bnx.idem_end(a, 'set_account_scope', cmd, jsonb_build_object('ledger_version', v));
end $$;

-- ---------- AI-ENTRY compatibility (AT-BR-LIFE) ----------
create function bnx.ai_entry_schemas() returns text[]
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select array['ai-entry/2.1', 'ai-entry/2.2']
$$;

create or replace function bnx.config_create(p_origin text, p_sha text, p_schema text, p_mode text, p_modules jsonb, p_policy jsonb,
                                             p_member uuid, p_notes text) returns int
language plpgsql set search_path = pg_catalog, pg_temp as $$
declare cv int; st text := case when p_origin = 'owner_draft' then 'PENDING_OWNER_ACCEPTANCE' else 'PENDING_DEPLOY' end; k text;
begin
  if not bnx.config_modules_valid(p_modules) then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'modules'); end if;
  if p_schema is null or not (p_schema = any(bnx.ai_entry_schemas())) then                                -- 9086
    perform bnx.fail('AI_ENTRY_INCOMPATIBLE', 'P0422', 'schema'); end if;                                 -- 9086
  perform pg_advisory_xact_lock(hashtext('bnx.config'));
  select coalesce(max(config_version), 0) + 1 into cv from bnx.config_version_anchor;
  insert into bnx.config_version_anchor(config_version, config_sha256, schema, deployment_mode, modules, state, origin,
    installer_policy, prepared_by, migration_notes)
  values (cv, p_sha, p_schema, p_mode, p_modules, st, p_origin, p_policy, p_member, p_notes);
  insert into bnx.config_state_event(config_version, seq, from_state, to_state, actor_member_id, detail)
  values (cv, 1, 'NONE', st, p_member, jsonb_build_object('origin', p_origin));
  if st = 'PENDING_DEPLOY' then
    for k in select jsonb_object_keys(p_modules) loop
      insert into bnx.instance_module_flag values (cv, k, p_modules->>k);
    end loop;
  end if;
  return cv;
end $$;

create or replace function bnx.q_config_status(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); act record; r jsonb;
begin
  perform bnx.require(a, 0);
  select * into act from bnx.config_version_anchor where state = 'ACTIVE';
  select jsonb_build_object(
      'active', case when act.config_version is null then null else jsonb_build_object('config_version', act.config_version,
                'config_sha256', act.config_sha256, 'deployment_mode', act.deployment_mode, 'activated_at', act.activated_at,
                'flags', (select jsonb_object_agg(flag_key, value) from bnx.instance_module_flag where config_version = act.config_version)) end,
      'pending', (select jsonb_agg(jsonb_build_object('config_version', config_version, 'state', state) order by config_version)
                    from bnx.config_version_anchor where state in ('PENDING_OWNER_ACCEPTANCE','PENDING_DEPLOY')),
      'identity', (select jsonb_build_object('project_id', project_id, 'instance_uid', instance_uid, 'origin', origin) from bnx.instance_identity),
      'schema_head', (select max(version) from bnx.schema_migrations),
      'ai_entry', jsonb_build_object('supported', to_jsonb(bnx.ai_entry_schemas()), 'active_schema', act.schema,               -- 9086
                                     'compatible', act.schema is not null and act.schema = any(bnx.ai_entry_schemas())),
      'data_class', coalesce((select value #>> '{}' from bnx.household_setting where key = 'data_class'), 'synthetic')) into r;   -- 9086
  return r;
end $$;

-- ---------- MODIFY bnx.wrk_binding_facts (9017): + data_class for binding B9 ----------
create or replace function bnx.wrk_binding_facts() returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare act bnx.config_version_anchor;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select * into act from bnx.config_version_anchor where state = 'ACTIVE';
  return jsonb_build_object(
    'identity', (select jsonb_build_object('project_id', project_id, 'instance_uid', instance_uid) from bnx.instance_identity),
    'active', case when act.config_version is null then null else jsonb_build_object('config_version', act.config_version,
                'config_sha256', act.config_sha256,
                'flags', coalesce((select jsonb_object_agg(flag_key, value) from bnx.instance_module_flag where config_version = act.config_version), '{}')) end,
    'deployable_sha256', coalesce((select jsonb_agg(config_sha256 order by config_version) from bnx.config_version_anchor
                                    where state in ('ACTIVE','PENDING_DEPLOY') and config_sha256 is not null), '[]'),
    'schema_head', jsonb_build_object(
       'core', (select max(version) from bnx.schema_migrations where version < '9000'),
       'extension', (select max(version) from bnx.schema_migrations where version >= '9000')),
    'catalog_sha256', (select encode(sha256(convert_to(coalesce(string_agg(c.entry::text, E'\n' order by c.core_function collate "C"), ''), 'UTF8')), 'hex')
                         from bnx.catalog_entries() c),
    'data_class', coalesce((select value #>> '{}' from bnx.household_setting where key = 'data_class'), 'synthetic'));      -- 9086
end $$;

-- =====================================================================================================================
-- Legacy direct mail access retired (Owner decision 2026-12-17, deferred from WP5; BR-IN-6). The AI host reads mail with its
-- own connector and records reads through cmd_mail_read_* (9083). Tables and their records stay as history.
-- =====================================================================================================================
-- ---------- MODIFY bnx.wrk_exec_due (9085): a mail attachment discovered before 9086 is no longer processed ----------
create or replace function bnx.wrk_exec_due(p jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare k text := p->>'job_kind'; lim int := least(greatest(coalesce((p->>'limit')::int, 50), 1), 200);
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  if k = 'DOC_PROCESS' then
    return jsonb_build_object('job_kind', k, 'items', coalesce((
      select jsonb_agg(x.id::text order by x.ord, x.discovered_at, x.id) from (
        select d.id, d.discovered_at, case when c.state = 'ADMISSIBLE' and bnx.doc_scan_current(d.id) then 2 else 1 end ord
          from bnx_doc.document_discovery d join bnx_doc.document_current c on c.discovery_id = d.id
         where d.source_kind <> 'MAIL_ATTACHMENT'                                                                    -- 9086
           and (c.state = 'DISCOVERED'
            or (c.state in ('PENDING_DECLARATION','ADMISSIBLE','ARCHIVED','SCAN_INCOMPLETE')
                and c.sin_detector_version is distinct from bnx.sin_detector_spec()->>'version')
            or (c.state = 'ADMISSIBLE' and bnx.doc_scan_current(d.id)))
         order by 3, d.discovered_at, d.id limit lim) x), '[]'));
  end if;
  if k = 'INDEX_CONSUME' then
    return jsonb_build_object('job_kind', k, 'items', coalesce((select jsonb_agg(s.source_id order by s.source_id)
      from bnx_intake.external_index_source s where s.enabled), '[]'));
  end if;
  if k = 'LOGO_ARCHIVE' then                                                                                           -- 9085
    return jsonb_build_object('job_kind', k, 'items', coalesce((select jsonb_agg(x.logo_id::text order by x.uploaded_at, x.logo_id)   -- 9085
      from (select logo_id, uploaded_at from bnx.instance_logo where drive_file_id is null order by uploaded_at, logo_id limit lim) x), '[]'));   -- 9085
  end if;                                                                                                              -- 9085
  -- 9083: MAIL_MOVE is no longer a job kind (BR-IN-6)
  perform bnx.fail('VALIDATION_FAILED', 'P0422', 'job_kind');
end $$;

-- ---------- MODIFY bnx.exec_work_order (9085): MAIL_EXACT_FETCH, DOC_DISCOVER of a mail item and DOC_PROCESS of a mail
-- attachment are refused (JOB_RETIRED); no lease is issued for them ----------
create or replace function bnx.exec_work_order(p_kind text, p_item text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s bnx.report_snapshot; rows_ jsonb; rt text; due jsonb; r bnx.backup_run; sid uuid; rid uuid;
        did uuid; d bnx_doc.document_discovery; st text; sc bnx_doc.document_scan; step text; mref text; mprov text;     -- 9025
        src record; cur record; parts text[];                                                                        -- 9083: no MAIL_MOVE locals
        rg bnx.backup_regime;                                                                                        -- 9084
        lg bnx.instance_logo; lid uuid;                                                                              -- 9085
begin
  if p_kind = 'REPORT_RENDER' then
    begin sid := p_item::uuid; exception when others then sid := null; end;
    select * into s from bnx.report_snapshot where id = sid;
    if not found then perform bnx.fail('NOT_FOUND', 'P0404', 'snapshot'); end if;
    rows_ := bnx.balance_rows(s.projection_account_currency_ids, (s.filters->>'as_of')::date, s.ledger_version);
    rt := rows_::text;
    -- the renderer receives the rows exactly as they were digested; a replay that no longer matches is never rendered
    if bnx.h(rt) <> s.projection_sha256 then perform bnx.fail('SNAPSHOT_DIGEST_MISMATCH', 'P0409'); end if;
    return jsonb_build_object('kind', 'REPORT_RENDER', 'snapshot_id', s.id, 'report_code', s.report_code,
      'definition_version', s.report_definition_version, 'ledger_version', s.ledger_version, 'as_of', s.filters->>'as_of',
      'canonicalization', s.canonicalization, 'rows_text', rt, 'projection_sha256', encode(s.projection_sha256, 'hex'),
      'source_revision', s.ledger_version, 'ownership_revision', bnx.snapshot_ownership_revision(s),
      'accounts', coalesce((select jsonb_agg(jsonb_build_object('account_currency_id', ac.id, 'label', a.label, 'currency', ac.currency)
                                             order by ac.id) from bnx.account_currency ac join bnx.account a on a.id = ac.account_id
                             where ac.id = any(s.projection_account_currency_ids)), '[]'),
      'object_prefix', 'bnx-artifacts/rpt/' || s.id::text || '/',
      'result_contract', 'render_done: snapshot_id, artifact_sha256, rendered_at, renderer_version, projection_sha256, source_revision, '
                         || 'ownership_revision, size_kib, coverage, warnings; object = object_prefix || artifact_sha256 || ''.html'', derived, never sent');
  elsif p_kind = 'BACKUP' then
    -- advisory (D-CORE8-3): the job runs only when due is true; the promoter (9016) stays the authority on every field
    due := bnx.wrk_backup_due('{}');
    return jsonb_build_object('kind', 'BACKUP') || due;
  elsif p_kind = 'BACKUP_MAINT' then                                                                                   -- 9084
    -- superseded LATEST objects to move to the Drive trash (Owner 2026-12-17) and the Neon copies to keep at 0 / 1      -- 9084
    rg := bnx.backup_regime_at(); r := bnx.backup_reference();                                                           -- 9084
    return jsonb_build_object('kind', 'BACKUP_MAINT', 'regime', jsonb_build_object('version', rg.version, 'neon_mode', rg.neon_mode,   -- 9084
        'superseded', rg.superseded),
      'trash', coalesce((select jsonb_agg(jsonb_build_object('run_id', t.run_id, 'object_name', t.object_name,               -- 9084
                           'object_generation', t.object_generation, 'object_sha256', t.object_sha256) order by t.started_at)
                         from bnx.backup_trash_due() t), '[]'),
      'neon', jsonb_build_object('mode', rg.neon_mode, 'name_prefix', 'bnx-app-',                                          -- 9084
        'reference', case when r.run_id is not null then jsonb_build_object('run_id', r.run_id, 'started_at', r.started_at) end,
        'create', rg.neon_mode = 'MANAGED' and r.run_id is not null and not exists (select 1 from bnx.backup_neon_live() n where n.run_id = r.run_id),
        'keep', (select n.snapshot_ref from bnx.backup_neon_live() n where rg.neon_mode = 'MANAGED' and n.run_id = r.run_id limit 1),
        'delete', coalesce((select jsonb_agg(n.snapshot_ref order by n.snapshot_ref) from bnx.backup_neon_live() n
                             where rg.neon_mode = 'NATIVE_ONLY' or n.run_id is distinct from r.run_id), '[]')),
      'result_contract', 'backup_recorded from BACKUP_MAINT: started_at, ended_at, trash [{run_id, result TRASHED|TRASH_FAILED, reason}], '   -- 9084
                         || 'neon [{op CREATED|DELETED|CREATE_FAILED|DELETE_FAILED, snapshot_ref, run_id (CREATED), reason}]');
  elsif p_kind = 'LOGO_ARCHIVE' then                                                                                   -- 9085
    -- one logo without a Drive copy: its bytes, type and SHA-256; the job writes it into the instance's logos folder         -- 9085
    begin lid := p_item::uuid; exception when others then lid := null; end;                                              -- 9085
    select * into lg from bnx.instance_logo where (lid is null or logo_id = lid) and drive_file_id is null                -- 9085
     order by uploaded_at, logo_id limit 1;                                                                              -- 9085
    if not found then return jsonb_build_object('kind', 'LOGO_ARCHIVE', 'logo', null, 'result_contract', 'nothing to copy');   -- 9085
    end if;                                                                                                              -- 9085
    return jsonb_build_object('kind', 'LOGO_ARCHIVE', 'logo', jsonb_build_object('logo_id', lg.logo_id, 'sha256', lg.sha256,   -- 9085
        'media_type', lg.media_type, 'size_bytes', lg.size_bytes, 'content_base64', translate(encode(lg.content, 'base64'), E'\n', ''),   -- 9085
        'object_name', 'bnx-logo-' || lg.sha256 || case lg.media_type when 'image/png' then '.png' when 'image/jpeg' then '.jpg' else '.webp' end),   -- 9085
      'result_contract', 'backup_recorded from LOGO_ARCHIVE: logo_id, result COPIED|COPY_FAILED, drive_file_id, drive_sha256 '   -- 9085
                         || '(the SHA-256 Drive computed for the stored bytes), started_at, ended_at, reason');           -- 9085
  elsif p_kind = 'RESTORE_DRILL' then
    if p_item is null then return null; end if;                        -- no run named: the promoter checks backup_run_id
    begin rid := p_item::uuid; exception when others then rid := null; end;
    select * into r from bnx.backup_run where run_id = rid and outcome = 'VERIFIED';
    if not found then perform bnx.fail('NOT_FOUND', 'P0404', 'backup run'); end if;
    return jsonb_build_object('kind', 'RESTORE_DRILL', 'backup_run_id', r.run_id, 'object_name', r.object_name,
      'object_generation', r.object_generation, 'dump_sha256', r.dump_sha256, 'plaintext_sha256', r.plaintext_sha256,
      'header_file_sha256', r.header_file_sha256, 'header_facts_sha256', encode(r.header_facts_sha256, 'hex'),
      'drill_key_id', r.drill_key_id, 'drill_fingerprint_sha256', (select recipient_fingerprint from bnx.backup_key_registry where key_id = r.drill_key_id),
      'pg_dump_version', r.pg_dump_version, 'migrations', r.header_facts->'migrations', 'header_facts', r.header_facts,
      'drill_kind', 'DRILL', 'target', 'ISOLATED_DRILL');
  elsif p_kind = 'EVIDENCE_VERIFY' then
    return jsonb_build_object('kind', 'EVIDENCE_VERIFY', 'items', coalesce((
      select jsonb_agg(jsonb_build_object('evidence_object_id', x.id, 'copy', 'R2', 'r2_key', x.r2_key) order by x.last_at nulls first, x.id)
        from (select o.id, o.r2_key, (select max(v.verified_at) from bnx.evidence_verification v where v.evidence_object_id = o.id and v.copy = 'R2') last_at
                from bnx.evidence_object o where o.sha256 is not null and o.r2_key is not null and o.dedup_into is null
               order by 3 nulls first, 1 limit 50) x), '[]'));
  elsif p_kind = 'DOC_PROCESS' then                                                                                    -- 9025
    begin did := p_item::uuid; exception when others then did := null; end;
    select * into d from bnx_doc.document_discovery where id = did;
    if not found then return null; end if;                    -- unknown item: no work order (9010/9011 behaviour)
    if d.source_kind = 'MAIL_ATTACHMENT' then                                                                         -- 9086
      perform bnx.fail('JOB_RETIRED', 'P0409', 'DOC_PROCESS of a mail attachment: Balnexa does not read mailboxes (BR-IN-6)'); end if;
    st := bnx.doc_state(did); sc := bnx.doc_latest_scan(did);
    step := case
      when st = 'DISCOVERED' then 'VALIDATE'
      when st in ('PENDING_DECLARATION','ADMISSIBLE','ARCHIVED','SCAN_INCOMPLETE')
           and sc.sin_detector_version is distinct from bnx.sin_detector_spec()->>'version' then 'VALIDATE'     -- re-scan due
      when st = 'ADMISSIBLE' and bnx.doc_scan_current(did) then 'ARCHIVE' end;
    -- step null: nothing to do now; the Executor stages nothing (the promoters stay the validators of record)
    if d.source_kind = 'MAIL_ATTACHMENT' then
      select m.source_ref, s2.provider into mref, mprov from bnx_intake.mail_item m join bnx_intake.mail_source s2 on s2.source_ref = m.source_ref
       where m.message_id = d.mail_message_id order by m.recorded_at desc limit 1;
    end if;
    return jsonb_strip_nulls(jsonb_build_object('kind', 'DOC_PROCESS', 'discovery_id', d.id, 'state', st, 'step', coalesce(step, 'NONE'),
      'source_kind', d.source_kind, 'source_file_id', d.source_file_id, 'head_revision_id', d.head_revision_id, 'md5', d.md5,
      'mail_message_id', d.mail_message_id, 'mime_part', d.mime_part, 'mail_source_ref', mref, 'mail_provider', mprov,
      'module', d.module, 'scan_sha256', case when step = 'ARCHIVE' then encode(sc.sha256, 'hex') end,
      'result_contract', case coalesce(step, 'NONE') when 'NONE' then 'nothing to stage now' when 'VALIDATE' then 'doc_validated: the verdict of a transient scan of exactly this revision'
                                   else 'doc_archived: re-fetch, Processed copy, re-hash; identity and sha256 must be unchanged' end));
  elsif p_kind = 'INDEX_CONSUME' then                                                                                  -- 9025
    select * into src from bnx_intake.external_index_source where source_id = p_item;
    if not found or not src.enabled then return null; end if;
    select * into cur from bnx_intake.index_consumer_cursor where source_id = src.source_id and tab = 'Records';
    return jsonb_strip_nulls(jsonb_build_object('kind', 'INDEX_CONSUME', 'source_id', src.source_id, 'adapter', src.adapter,
      'location_secret_ref', src.location_secret_ref, 'columns_contract_version', src.columns_contract_version,
      'max_processed_date_seen', cur.max_processed_date_seen, 'last_run_at', cur.last_run_at,
      'result_contract', 'index_consumed: source_id, header, records, open_items, coverage, availability, run_log (masked at staging)'));
  elsif p_kind = 'MAIL_EXACT_FETCH' or (p_kind = 'DOC_DISCOVER' and p_item like 'mail:%') then                         -- 9086
    -- BR-IN-6 (Owner decision 2026-12-17): the AI host reads mail with its own connector; Balnexa never opens a mailbox
    perform bnx.fail('JOB_RETIRED', 'P0409', p_kind || ': Balnexa does not read mailboxes; the AI host reads mail (BR-IN-6)');
  elsif p_kind = 'MAIL_MOVE' then                                                                                      -- 9083
    -- BR-IN-6 (Q14): mail is read-only; the move job is retired and no lease is issued for it
    perform bnx.fail('JOB_RETIRED', 'P0409', 'MAIL_MOVE: mail is never moved (BR-IN-6)');
  end if;
  return null;   -- the document and mail jobs carry their input in item_id (9010/9011 contracts)
end $$;

-- ---------- MODIFY bnx.stage_jobs (9085): no job stages mail_fetched any more (a fetch lease from before 9086 stages nothing:
-- LEASE_KIND_MISMATCH) ----------
create or replace function bnx.stage_jobs(p_kind text) returns text[]
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case p_kind
    when 'doc_discovered' then array['DOC_DISCOVER'] when 'doc_validated' then array['DOC_PROCESS'] when 'doc_archived' then array['DOC_PROCESS']
    when 'doc_rows' then array['DOC_PROCESS','IMPORT_PARSE'] when 'index_consumed' then array['INDEX_CONSUME']
    when 'mail_fetched' then array[]::text[]                                                                          -- 9086
    when 'render_done' then array['REPORT_RENDER','INDEX_RENDER','T1_RENDER']
    when 'backup_recorded' then array['BACKUP','EVIDENCE_VERIFY','BACKUP_MAINT','LOGO_ARCHIVE']
    when 'restore_drill_recorded' then array['RESTORE_DRILL']
    when 'tax_artifact' then array['T1_RENDER'] end
$$;

-- ---------- MODIFY bnx.wrk_mail_evidence_registered (9010): a fetch result staged before 9086 is rejected; mail_item and
-- intake_item are not touched ----------
create or replace function bnx.wrk_mail_evidence_registered(p_staging uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s record; res jsonb;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select * into s from bnx_intake.staging_payload where id = p_staging for update;
  if not found or s.stg_kind <> 'mail_fetched' then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if s.state in ('PROMOTED','REJECTED') then return s.result; end if;
  res := jsonb_build_object('status', 'REJECTED', 'reason', 'MAIL_FETCH_RETIRED');
  update bnx_intake.staging_payload set state = 'REJECTED', promoted_at = now(), result = res where id = p_staging;
  return res;
end $$;

-- ---------- DROP bnx.cmd_register_mail_source (9010): it stored a mailbox address for the Executor; mail_source rows stay ----------
drop function bnx.cmd_register_mail_source(jsonb, jsonb);

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
-- retired: bnx.cmd_register_mail_source(jsonb, jsonb)
-- @@CATALOG-END

reset role;
