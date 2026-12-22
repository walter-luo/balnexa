-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9091_v2_snapshot_language.sql -- a new report snapshot is rendered in the language the Owner chose (Owner decision
-- 2026-12-21 05:01Z, PR #98 follow-up: "new report snapshots follow the selected language; archived snapshots unchanged").
-- docs/v2/Snapshot_Language.md.
--   MODIFY bnx.report_snapshot: NEW column render_language ('en' or 'zh', not null, default 'en'). Every snapshot saved before
--       this migration reads 'en', the language its artifacts were rendered in, so a re-render of an archived snapshot stays
--       English. For R-BAL the language is presentation only: it is not part of filters_digest, content_sha256 or
--       projection_sha256. A catalog report (RP) stores its result with localized texts; there the digests cover the result as
--       it is read, so the two languages have different digests and the same figures (R03-10).
--   MODIFY bnx.cmd_create_report_snapshot (9090): optional "language" ('en' or 'zh'; anything else VALIDATION_FAILED
--       'language'); absent means 'en' (the MCP tool and every caller before this release). Stored with the snapshot and
--       returned in the result. For a catalog report params.lang ('en', 'zh-Hans') names the same language: either one is
--       enough, two different ones are refused (VALIDATION_FAILED 'language'). Changed lines "-- 9091".
--   MODIFY bnx.exec_work_order (9087): the REPORT_RENDER order carries "language" (the snapshot's render_language); the
--       Executor renders the document's fixed text in that language only (apps/executor/bnx_exec/render.py, bnx-render-1.1).
--       Changed line "-- 9091".
-- Expand-only. Catalog delta: cmd_create_report_snapshot reads "language". The Worker of this release accepts 9090..9091.
set role bnx_definer;

alter table bnx.report_snapshot add column render_language text not null default 'en'
  constraint report_snapshot_render_language check (render_language in ('en', 'zh'));
comment on column bnx.report_snapshot.render_language is 'the language of the rendered document (en, zh); for R-BAL presentation only, never digested; for a catalog report also the language of the saved result (9091)';

-- ---------- MODIFY bnx.cmd_create_report_snapshot (9090) ----------
create or replace function bnx.cmd_create_report_snapshot(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); snap uuid := gen_random_uuid(); vnow bigint; v bigint; d date;
        vis uuid[]; req uuid[]; content_acs uuid[]; proj uuid[]; defv text; code text := cmd->>'report_code';
        def bnx.report_definition; deps text[]; params jsonb; res jsonb; dig bytea;
        lang text := coalesce(cmd->>'language', 'en');                                                               -- 9091
begin
  perform bnx.require(a, 0);
  if lang not in ('en', 'zh') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'language'); end if;           -- 9091
  if code is distinct from 'R-BAL' and not coalesce(code ~ '^RP-[0-9]{2}$', false) then
    perform bnx.fail('REPORT_NOT_IMPLEMENTED', 'P0422', code); end if;
  select version into vnow from bnx.ledger_state;
  begin v := coalesce((cmd->>'ledger_version')::bigint, vnow);
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ledger_version'); end;
  if v < 0 or v > vnow then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'ledger_version'); end if;
  vis := array(select bnx.actor_visible_acs(a));
  if code = 'R-BAL' then
    select 'R-BAL/' || max(version) into defv from bnx.report_definition where report_id = 'R-BAL';
    d := coalesce((cmd->>'as_of')::date, current_date);
    if cmd ? 'account_currency_ids' then
      select coalesce(array_agg(x::uuid order by x::uuid), '{}') into req from jsonb_array_elements_text(cmd->'account_currency_ids') x;
      if not (req <@ vis) then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;   -- no oracle on unseen accounts
    else
      req := array(select unnest(vis) order by 1);
    end if;
    req := array(select x from unnest(req) x where x in (select bnx.pol_scope_filter(a)) order by x);
    content_acs := array(select ac.id from bnx.account_currency ac order by ac.id);
    proj := array(select x from unnest(req) x order by x);
    insert into bnx.report_snapshot(id, report_code, filters_digest, ledger_version, report_definition_version, fx_policy,
      valuation_cutoff, content_account_currency_ids, content_sha256, projection_actor, projection_account_currency_ids,
      projection_sha256, canonicalization, projection_channel, projection_connection_id, projection_requested_acs,
      render_language, filters)                                                                                        -- 9091
    values (snap, 'R-BAL', bnx.h(jsonb_build_object('as_of', d, 'acs', req)::text), v, defv, '{"mode":"native"}', null,
      content_acs, bnx.h(bnx.balance_rows(content_acs, d, v)::text), a.member_id, proj,
      bnx.h(bnx.balance_rows(proj, d, v)::text), 'jsonb-text/rows-sorted-by-account_currency_id',
      a.channel, a.connection_id, req, lang, jsonb_build_object('as_of', d));                                         -- 9091
    perform bnx.audit(a, 'create_report_snapshot', jsonb_build_object('snapshot_id', snap), cmd, v);
    return jsonb_build_object('snapshot_id', snap, 'ledger_version', v, 'rows', bnx.balance_rows(proj, d, v), 'definition_version', defv,
                              'language', lang,                                                                    -- 9091
                              'projection_sha256', encode(bnx.h(bnx.balance_rows(proj, d, v)::text), 'hex'));
  end if;
  -- 9075: an RP report of the catalog, at the ledger version, with its own params; the scope is everything this audience
  -- sees now (the saved grants); the report's own filters stay in params
  select * into def from bnx.report_definition where report_id = code order by version desc limit 1;
  if def.report_id is null then perform bnx.fail('REPORT_NOT_IMPLEMENTED', 'P0422', code); end if;
  select dd.depends_on into deps from bnx.report_definition_dependency dd where dd.report_id = def.report_id and dd.version = def.version;
  if deps is null then perform bnx.fail('REPORT_NOT_IMPLEMENTED', 'P0422', code); end if;
  params := coalesce(cmd->'params', '{}'::jsonb);
  if jsonb_typeof(params) <> 'object' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'params'); end if;
  -- 9091 (R03-10): a catalog report's result holds localized texts, so one language governs the snapshot and the result.
  -- "language" and params.lang ('en', 'zh-Hans') may each name it, never two different ones; the saved parameters keep one form
  -- (Chinese: lang 'zh-Hans'; English: no lang), so the same report in the same language always has the same digests
  if params->>'lang' is not null then
    if params->>'lang' not in ('en', 'zh-Hans') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'lang'); end if;
    if cmd->>'language' is not null and (lang = 'zh') is distinct from (params->>'lang' = 'zh-Hans') then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'language'); end if;
    lang := case params->>'lang' when 'zh-Hans' then 'zh' else 'en' end;
  end if;
  params := (params - 'lang') || case when lang = 'zh' then '{"lang":"zh-Hans"}'::jsonb else '{}'::jsonb end;
  params := (params - 'ledger_version') || jsonb_build_object('ledger_version', v);
  if def.query_function = 'bnx.q_report' then params := (params - 'report_code') || jsonb_build_object('report_code', code, 'definition_version', def.version); end if;   -- 9076
  execute format('select %s($1, $2)', def.query_function::regproc) using cred, params into res;
  defv := def.report_id || '/' || def.version;
  begin d := coalesce((res->>'as_of')::date, (params->>'date_to')::date, (params->>'as_of')::date,
                      case when params ? 'tax_year' then make_date((params->>'tax_year')::int, 12, 31) end, current_date);
  exception when others then d := current_date; end;
  proj := array(select x from unnest(vis) x order by x);
  dig := bnx.h(res::text);
  insert into bnx.report_snapshot(id, report_code, filters_digest, ledger_version, report_definition_version, fx_policy,
    valuation_cutoff, content_account_currency_ids, content_sha256, projection_actor, projection_account_currency_ids,
    projection_sha256, canonicalization, projection_channel, projection_connection_id, projection_requested_acs,
    render_language, filters)                                                                                          -- 9091
  values (snap, code, bnx.h(params::text), v, defv,
    case when 'fx' = any(deps) or params ? 'reporting_currency' then jsonb_build_object('mode', 'converted', 'reporting_currency', coalesce(params->>'reporting_currency', res->>'reporting_currency'))
         else '{"mode":"native"}'::jsonb end,
    case when 'price' = any(deps) then d end, proj, dig, a.member_id, proj, dig, 'jsonb-text/report-result',
    a.channel, a.connection_id, proj, lang,                                                                    -- 9091
    (params - 'ledger_version') || jsonb_build_object('as_of', d));                                            -- 9090 (N13)
  insert into bnx.report_snapshot_result values (snap, params, res, dig, deps, v);
  perform bnx.audit(a, 'create_report_snapshot', jsonb_build_object('snapshot_id', snap, 'report_code', code), cmd, v);
  return jsonb_build_object('snapshot_id', snap, 'ledger_version', v, 'rows', '[]'::jsonb, 'definition_version', defv,
                            'language', lang,                                                                      -- 9091
                            'report_code', code, 'result', res, 'result_sha256', encode(dig, 'hex'), 'projection_sha256', encode(dig, 'hex'));
end $$;

-- ---------- MODIFY bnx.exec_work_order (9087) ----------
create or replace function bnx.exec_work_order(p_kind text, p_item text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s bnx.report_snapshot; rows_ jsonb; rt text; due jsonb; r bnx.backup_run; sid uuid; rid uuid;
        did uuid; d bnx_doc.document_discovery; st text; sc bnx_doc.document_scan; step text; mref text; mprov text;     -- 9025
        src record; cur record; parts text[];                                                                        -- 9083: no MAIL_MOVE locals
        rg bnx.backup_regime;                                                                                        -- 9084
        lg bnx.instance_logo; lid uuid;                                                                              -- 9085
        ln_ jsonb;                                                                                                   -- 9087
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
      'language', s.render_language,                                                                                 -- 9091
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
  elsif p_kind = 'OPLOG_APPEND' then                                                                                   -- 9087
    -- the job result lines not yet in their month Doc (BR-BKP-4, BR-AI-7), oldest first                                    -- 9087
    select coalesce(jsonb_agg(jsonb_build_object('line_id', l.line_id, 'log_month', l.log_month,                           -- 9087
             'doc_name', 'Balnexa_Daily_Log_' || l.log_month, 'line', l.line,                                              -- 9087
             'marker', 'ref ' || l.source_kind || ':' || l.source_id) order by l.occurred_at, l.line_id), '[]')             -- 9087
      into ln_ from (select * from bnx.oplog_line where appended_at is null order by occurred_at, line_id limit 50) l;      -- 9087
    return jsonb_build_object('kind', 'OPLOG_APPEND', 'lines', ln_, 'timezone', bnx.instance_tz(),                       -- 9087
      'result_contract', 'backup_recorded from OPLOG_APPEND: started_at, ended_at, lines [{line_id, result APPENDED|PRESENT|FAILED, '   -- 9087
                         || 'doc_file_id, revision_id, doc_created, reason}]');                                             -- 9087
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

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_create_report_snapshot(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_create_report_snapshot","description":"command create_report_snapshot","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"account_currency_ids":{"type":"array"},"as_of":{"format":"date","type":"string"},"language":{},"ledger_version":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"params":{},"report_code":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":true},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.reports.create_snapshot","needs_ac_subset":true,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/create_report_snapshot","risk_class":"RC-READ","scopes":["reports.read"],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
