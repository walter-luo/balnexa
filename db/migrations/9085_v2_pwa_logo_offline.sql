-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9085_v2_pwa_logo_offline.sql -- BR V2.1 WP12 part 2: the logo (BR-PWA-7, CR-05, D8; AT-BR-S35) and the notes of Unresolved
-- Funds items that the Owner may edit offline (BR-PWA-3, Q15; AT-BR-S20), and the audit of refused access (BR-MEM-2;
-- AT-BR-S14). docs/v2/WP12_PWA.md.
--   NEW bnx.instance_logo (class E): the logo images the Owner uploaded. PNG, JPEG or WebP decided by the bytes (signature and
--       structure, bnx.logo_media_type), never by a file name; at most 1 MiB (1,048,576 bytes) each, at most 10 images, one row per
--       SHA-256. The bytes stay in the database so that the Gateway can serve the header image to any signed-in session; the
--       copy in the instance's Drive folder (BR-GEN-3) is written by the Executor job LOGO_ARCHIVE, which binds the Drive file
--       id and the SHA-256 Drive computed once they equal the stored SHA-256. Content, type, size and hash never change; there
--       is no delete. No file name is stored.
--   NEW bnx.instance_logo_choice (class F, append-only): the active logo is the newest choice. A choice changes no ledger row.
--   NEW cmd_logo_upload (Owner, PWA): content_base64 and optional activate. Refusals: LOGO_TOO_LARGE (over 1 MiB),
--       LOGO_TYPE_REFUSED (not a PNG, JPEG or WebP by content: SVG, text, a truncated image), LOGO_LIMIT (10 kept). The same
--       bytes again return the existing logo. The audit entry carries the SHA-256, type and size, never the bytes. The
--       idempotency request is bound to the SHA-256 of the bytes, not to the base64 text, which is not a person's text and
--       is not scanned for card numbers.
--   NEW cmd_logo_select (Owner, PWA), q_logo_list (Owner): the logos with type, size, upload time, Drive copy and active flag.
--   NEW q_logo_active (any signed-in member, tier 0): the active logo's type, SHA-256 and bytes (base64) for GET /app/logo;
--       with logo_id (Owner only) one stored logo, for the preview on the logo screen (GET /app/logo?id=...).
--   NEW job kind LOGO_ARCHIVE (exec_lease check; stage_jobs backup_recorded): one logo without a Drive copy per lease; its
--       result is promoted by wrk_logo_archived (dispatched from wrk_promote_staged).
--   MODIFY bnx.exec_work_order (9084): LOGO_ARCHIVE work order. MODIFY bnx.stage_jobs (9084): backup_recorded also from
--       LOGO_ARCHIVE. MODIFY bnx.wrk_promote_staged (9018): LOGO_ARCHIVE results go to wrk_logo_archived. MODIFY
--       bnx.wrk_exec_due (9083): LOGO_ARCHIVE lists the logos without a Drive copy.
--   NEW bnx.unresolved_note (class F, append-only): a note per Unresolved Funds item, versioned 1, 2, ...
--   NEW cmd_set_unresolved_note (tier 2): the note of a visible item with base_version = the version the edit started from (0
--       when the item had no note). Another version on the server refuses with NOTE_CONFLICT and changes nothing, so an edit
--       made offline never overwrites a newer note (conflict surfaced, never overwritten).
--   NEW q_unresolved_notes (tier 0): the items open at as_of that the member may see, with account, direction, open amount,
--       opened date and the current note and version.
--   NEW bnx.wrk_audit_access_refusal (Gateway, bnx_worker): a refusal of access (SQLSTATE P0403, or P0404 NOT_AVAILABLE) on
--       REST or MCP is recorded in the audit chain as access_refused with tool and error code only (BR-MEM-2, AT-BR-S14).
-- Changed lines of each MODIFY are marked "-- 9085". Expand-only.
set role bnx_definer;

-- =====================================================================================================================
-- Part 1. Logo
-- =====================================================================================================================
create table bnx.instance_logo(
  logo_id uuid primary key default gen_random_uuid(),
  sha256 text not null unique check (sha256 ~ '^[0-9a-f]{64}$'),
  media_type text not null check (media_type in ('image/png','image/jpeg','image/webp')),
  size_bytes int not null check (size_bytes between 1 and 1048576),
  content bytea not null,
  uploaded_by uuid not null references bnx.member, uploaded_at timestamptz not null default now(),
  drive_file_id text check (drive_file_id is null or drive_file_id ~ '^[A-Za-z0-9_-]{1,200}$'),
  drive_sha256 text check (drive_sha256 is null or drive_sha256 = sha256),
  drive_at timestamptz,
  check (length(content) = size_bytes and encode(sha256(content), 'hex') = sha256),
  check ((drive_file_id is null) = (drive_sha256 is null) and (drive_file_id is null) = (drive_at is null)));

create table bnx.instance_logo_choice(
  seq bigint generated always as identity primary key,
  logo_id uuid not null references bnx.instance_logo,
  chosen_by uuid not null references bnx.member, chosen_at timestamptz not null default now());
create trigger t_append_only before update or delete on bnx.instance_logo_choice for each row execute function bnx.trg_append_only();

-- the image never changes and is never deleted; the Drive copy is bound once (NULL -> values)
create function bnx.trg_instance_logo_write_once() returns trigger
language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if bnx.restore_mode() then return coalesce(new, old); end if;
  if tg_op = 'DELETE' then raise exception 'APPEND_ONLY: delete instance_logo' using errcode = 'P0409'; end if;
  if new.logo_id <> old.logo_id or new.sha256 <> old.sha256 or new.media_type <> old.media_type or new.size_bytes <> old.size_bytes
     or new.content <> old.content or new.uploaded_by <> old.uploaded_by or new.uploaded_at <> old.uploaded_at
     or (old.drive_file_id is not null and (new.drive_file_id is distinct from old.drive_file_id
         or new.drive_sha256 is distinct from old.drive_sha256 or new.drive_at is distinct from old.drive_at)) then
    raise exception 'WRITE_ONCE: instance_logo %', old.logo_id using errcode = 'P0409';
  end if;
  return new;
end $$;
create trigger t_write_once before update or delete on bnx.instance_logo for each row execute function bnx.trg_instance_logo_write_once();
insert into bnx.table_class values ('instance_logo','E'),('instance_logo_choice','F');

-- the media type the bytes are, or NULL: PNG (signature, IHDR first, IEND last), JPEG (SOI marker, EOI marker at the end,
-- trailing zero bytes allowed), WebP (RIFF size equal to the file, WEBP, a VP8/VP8L/VP8X chunk first). SVG, text, HTML, a
-- truncated image and anything else is NULL.
create function bnx.logo_media_type(b bytea) returns text
language plpgsql immutable set search_path = pg_catalog, pg_temp as $$
declare n int := coalesce(length(b), 0); t bytea; riff bigint;
begin
  if n < 16 or n > 1048576 then return null; end if;
  if n >= 57 and substr(b, 1, 8) = '\x89504e470d0a1a0a'::bytea and substr(b, 13, 4) = '\x49484452'::bytea
     and substr(b, n - 11, 12) = '\x0000000049454e44ae426082'::bytea then
    return 'image/png';
  end if;
  if substr(b, 1, 3) = '\xffd8ff'::bytea then
    t := rtrim(b, '\x00'::bytea);
    if length(t) >= 4 and substr(t, length(t) - 1, 2) = '\xffd9'::bytea then return 'image/jpeg'; end if;
    return null;
  end if;
  if n >= 30 and substr(b, 1, 4) = '\x52494646'::bytea and substr(b, 9, 4) = '\x57454250'::bytea
     and substr(b, 13, 4) in ('\x56503820'::bytea, '\x5650384c'::bytea, '\x56503858'::bytea) then
    riff := get_byte(b, 4)::bigint + get_byte(b, 5)::bigint * 256 + get_byte(b, 6)::bigint * 65536 + get_byte(b, 7)::bigint * 16777216;
    if riff + 8 = n or riff + 9 = n then return 'image/webp'; end if;
  end if;
  return null;
end $$;

create function bnx.logo_owner(a bnx.actor) returns void
language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if bnx.require(a, 3) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  if a.connection_id is not null then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403', 'the logo is set in the app'); end if;
end $$;

create function bnx.logo_active() returns bnx.instance_logo
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select l.* from bnx.instance_logo_choice c join bnx.instance_logo l on l.logo_id = c.logo_id order by c.seq desc limit 1
$$;

create function bnx.logo_row(l bnx.instance_logo, act uuid) returns jsonb
language sql stable set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('logo_id', l.logo_id, 'sha256', l.sha256, 'media_type', l.media_type, 'size_bytes', l.size_bytes,
    'uploaded_at', l.uploaded_at, 'active', l.logo_id = act,
    'drive', case when l.drive_file_id is null then jsonb_build_object('copied', false)
                  else jsonb_build_object('copied', true, 'file_id', l.drive_file_id, 'sha256', l.drive_sha256, 'at', l.drive_at) end)
$$;

create function bnx.cmd_logo_upload(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; b bytea; mt text; sha text; lg bnx.instance_logo; n int; act boolean;
        already boolean := false; chosen boolean := false; cur bnx.instance_logo; ik jsonb;
begin
  perform bnx.logo_owner(a);
  if exists (select 1 from jsonb_object_keys(cmd) k where k not in ('content_base64','activate','idempotency_key')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'only content_base64 and activate'); end if;
  if jsonb_typeof(cmd->'content_base64') is distinct from 'string' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'content_base64'); end if;
  if cmd ? 'activate' and jsonb_typeof(cmd->'activate') is distinct from 'boolean' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'activate'); end if;
  act := coalesce((cmd->>'activate')::boolean, false);
  -- 1 MiB is 1,398,104 base64 characters; anything longer is too large before it is decoded
  if length(cmd->>'content_base64') > 1398104 then perform bnx.fail('LOGO_TOO_LARGE', 'P0422', 'at most 1048576 bytes'); end if;
  begin b := decode(cmd->>'content_base64', 'base64');
  exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'content_base64'); end;
  if length(b) = 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'content_base64'); end if;
  if length(b) > 1048576 then perform bnx.fail('LOGO_TOO_LARGE', 'P0422', 'at most 1048576 bytes'); end if;
  mt := bnx.logo_media_type(b);
  if mt is null then perform bnx.fail('LOGO_TYPE_REFUSED', 'P0422', 'PNG, JPEG or WebP, checked by content'); end if;
  -- the request is bound to the bytes by their SHA-256: the base64 text is not a person's text, so it is not scanned for card
  -- numbers (a scan of 1 MiB of base64 costs about 3 s and finds nothing meaningful); a key reused with other bytes conflicts
  sha := encode(sha256(b), 'hex');
  ik := (cmd - 'content_base64') || jsonb_build_object('content_sha256', sha);
  rc := bnx.idem_begin(a, 'logo_upload', ik); if rc is not null then return rc; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.instance_logo'));
  select * into lg from bnx.instance_logo where sha256 = sha;
  if found then
    already := true;
  else
    select count(*) into n from bnx.instance_logo;
    if n >= 10 then perform bnx.fail('LOGO_LIMIT', 'P0409', 'at most 10 logos'); end if;
    insert into bnx.instance_logo(sha256, media_type, size_bytes, content, uploaded_by)
    values (sha, mt, length(b), b, a.member_id) returning * into lg;
  end if;
  cur := bnx.logo_active();
  if act and cur.logo_id is distinct from lg.logo_id then
    insert into bnx.instance_logo_choice(logo_id, chosen_by) values (lg.logo_id, a.member_id);
    chosen := true;
  end if;
  -- the audit entry binds the bytes by their SHA-256; the bytes themselves are neither audited nor scanned as text
  perform bnx.audit(a, 'logo_upload', jsonb_build_object('logo_id', lg.logo_id, 'sha256', sha, 'media_type', mt, 'size_bytes', length(b),
                    'already', already, 'activated', chosen), (cmd - 'content_base64') || jsonb_build_object('sha256', sha), null);
  return bnx.idem_end(a, 'logo_upload', ik, jsonb_build_object('logo_id', lg.logo_id, 'sha256', sha, 'media_type', mt,
    'size_bytes', length(b), 'already', already, 'active', act or cur.logo_id is not distinct from lg.logo_id));
end $$;

create function bnx.cmd_logo_select(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; lid uuid; lg bnx.instance_logo; cur bnx.instance_logo;
begin
  perform bnx.logo_owner(a);
  begin lid := (cmd->>'logo_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'logo_id'); end;
  if lid is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'logo_id'); end if;
  rc := bnx.idem_begin(a, 'logo_select', cmd); if rc is not null then return rc; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.instance_logo'));
  select * into lg from bnx.instance_logo where logo_id = lid;
  if not found then perform bnx.fail('NOT_FOUND', 'P0404', 'logo'); end if;
  cur := bnx.logo_active();
  if cur.logo_id is distinct from lid then
    insert into bnx.instance_logo_choice(logo_id, chosen_by) values (lid, a.member_id);
  end if;
  perform bnx.audit(a, 'logo_select', jsonb_build_object('logo_id', lid, 'sha256', lg.sha256, 'changed', cur.logo_id is distinct from lid), cmd, null);
  return bnx.idem_end(a, 'logo_select', cmd, jsonb_build_object('logo_id', lid, 'sha256', lg.sha256, 'media_type', lg.media_type,
    'changed', cur.logo_id is distinct from lid));
end $$;

create function bnx.q_logo_list(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); act bnx.instance_logo;
begin
  perform bnx.logo_owner(a);
  act := bnx.logo_active();
  return jsonb_build_object('active_logo_id', act.logo_id, 'limit', 10, 'max_bytes', 1048576,
    'accepted', jsonb_build_array('image/png', 'image/jpeg', 'image/webp'),
    'logos', coalesce((select jsonb_agg(bnx.logo_row(l, act.logo_id) order by l.uploaded_at, l.logo_id) from bnx.instance_logo l), '[]'));
end $$;

-- the header image (GET /app/logo): any signed-in member sees the household's logo; no ledger data
create function bnx.q_logo_active(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); act bnx.instance_logo; one bnx.instance_logo;
begin
  perform bnx.require(a, 0);
  act := bnx.logo_active();
  if q ? 'logo_id' then                              -- one stored logo by id: the Owner's preview on the logo screen
    perform bnx.logo_owner(a);
    if coalesce(q->>'logo_id', '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'logo_id');
    end if;
    select * into one from bnx.instance_logo where logo_id = (q->>'logo_id')::uuid;
    if one.logo_id is null then perform bnx.fail('NOT_FOUND', 'P0404', 'logo_id'); end if;
    return jsonb_build_object('active', one.logo_id = act.logo_id, 'logo_id', one.logo_id, 'sha256', one.sha256,
      'media_type', one.media_type, 'size_bytes', one.size_bytes, 'content_base64', translate(encode(one.content, 'base64'), E'\n', ''));
  end if;
  if act.logo_id is null then return jsonb_build_object('active', false); end if;
  return jsonb_build_object('active', true, 'logo_id', act.logo_id, 'sha256', act.sha256, 'media_type', act.media_type,
    'size_bytes', act.size_bytes, 'content_base64', translate(encode(act.content, 'base64'), E'\n', ''));
end $$;

-- =====================================================================================================================
-- Part 2. LOGO_ARCHIVE: the Drive copy of each logo
-- =====================================================================================================================
alter table bnx.exec_lease drop constraint exec_lease_job_kind_check;
alter table bnx.exec_lease add constraint exec_lease_job_kind_check check (job_kind in ('DOC_DISCOVER','DOC_PROCESS','IMPORT_PARSE',
  'INDEX_CONSUME','MAIL_EXACT_FETCH','MAIL_MOVE','REPORT_RENDER','INDEX_RENDER','T1_RENDER','BACKUP','EVIDENCE_VERIFY','RESTORE_DRILL',
  'BACKUP_MAINT','LOGO_ARCHIVE'));

-- LOGO_ARCHIVE result: the Drive file id and the SHA-256 Drive computed for the stored bytes. Bound only when that SHA-256 equals
-- the logo's own; otherwise the logo stays without a Drive copy and the next run tries again (no partial state).
create function bnx.wrk_logo_archived(p_staging uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s record; pl jsonb; lg bnx.instance_logo; lid uuid; res jsonb;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select p.*, l.job_kind into s from bnx_intake.staging_payload p join bnx.exec_lease l on l.lease_id = p.lease_id where p.id = p_staging for update of p;
  if not found or s.stg_kind <> 'backup_recorded' or s.job_kind <> 'LOGO_ARCHIVE' then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  pl := s.payload;
  begin lid := (pl->>'logo_id')::uuid; exception when others then lid := null; end;
  select * into lg from bnx.instance_logo where logo_id = lid for update;
  if not found then
    res := jsonb_build_object('status', 'REJECTED', 'reason', 'UNKNOWN_LOGO');
  elsif coalesce(pl->>'result', '') <> 'COPIED' then
    res := jsonb_build_object('status', 'REJECTED', 'reason', 'COPY_FAILED', 'logo_id', lid);
  elsif lg.drive_file_id is not null then
    res := jsonb_build_object('status', case when lg.drive_file_id = pl->>'drive_file_id' and lg.drive_sha256 = pl->>'drive_sha256'
                                              then 'PROMOTED' else 'REJECTED' end, 'reason', 'ALREADY_COPIED', 'logo_id', lid);
  elsif pl->>'drive_sha256' is distinct from lg.sha256 then
    res := jsonb_build_object('status', 'REJECTED', 'reason', 'DRIVE_SHA256_MISMATCH', 'logo_id', lid);
  else
    begin
      update bnx.instance_logo set drive_file_id = pl->>'drive_file_id', drive_sha256 = pl->>'drive_sha256', drive_at = now() where logo_id = lid;
      res := jsonb_build_object('status', 'PROMOTED', 'logo_id', lid, 'drive_file_id', pl->>'drive_file_id');
    exception when check_violation then
      res := jsonb_build_object('status', 'REJECTED', 'reason', 'DRIVE_FILE_ID', 'logo_id', lid);
    end;
  end if;
  update bnx_intake.staging_payload set state = res->>'status', promoted_at = now(), result = res where id = p_staging;
  return res;
end $$;

-- ---------- MODIFY bnx.stage_jobs (9084) ----------
create or replace function bnx.stage_jobs(p_kind text) returns text[]
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case p_kind
    when 'doc_discovered' then array['DOC_DISCOVER'] when 'doc_validated' then array['DOC_PROCESS'] when 'doc_archived' then array['DOC_PROCESS']
    when 'doc_rows' then array['DOC_PROCESS','IMPORT_PARSE'] when 'index_consumed' then array['INDEX_CONSUME']
    when 'mail_fetched' then array['MAIL_EXACT_FETCH'] when 'render_done' then array['REPORT_RENDER','INDEX_RENDER','T1_RENDER']
    when 'backup_recorded' then array['BACKUP','EVIDENCE_VERIFY','BACKUP_MAINT','LOGO_ARCHIVE']   -- 9085
    when 'restore_drill_recorded' then array['RESTORE_DRILL']
    when 'tax_artifact' then array['T1_RENDER'] end
$$;

-- ---------- MODIFY bnx.wrk_promote_staged (9018) ----------
create or replace function bnx.wrk_promote_staged(p_staging uuid) returns text
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s record; r jsonb;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select p.*, l.job_kind into s from bnx_intake.staging_payload p join bnx.exec_lease l on l.lease_id = p.lease_id   -- 9018: job kind
   where p.id = p_staging;
  if not found then return 'not_found'; end if;
  if s.state in ('PROMOTED','REJECTED') then return lower(s.state); end if;
  if s.stg_kind = 'index_consumed' then r := bnx.wrk_consume_shared_index(p_staging);
  elsif s.stg_kind = 'mail_fetched' and s.payload->>'op' = 'move' then r := bnx.wrk_mail_move_result(p_staging);
  elsif s.stg_kind = 'mail_fetched' then r := bnx.wrk_mail_evidence_registered(p_staging);
  elsif s.stg_kind = 'doc_discovered' then r := bnx.wrk_doc_discovered(p_staging);       -- 9011b
  elsif s.stg_kind = 'doc_validated' then r := bnx.wrk_doc_validated(p_staging);         -- 9011b
  elsif s.stg_kind = 'doc_archived' then r := bnx.wrk_doc_archived(p_staging);           -- 9011b (admission gate)
  elsif s.stg_kind = 'backup_recorded' and s.job_kind = 'LOGO_ARCHIVE' then r := bnx.wrk_logo_archived(p_staging);   -- 9085
  elsif s.stg_kind = 'backup_recorded' then r := bnx.wrk_backup_recorded(p_staging);     -- 9016 (BACKUP, EVIDENCE_VERIFY)
  elsif s.stg_kind = 'restore_drill_recorded' then r := bnx.wrk_restore_drill_recorded(p_staging);   -- 9016
  elsif s.stg_kind = 'render_done' and s.job_kind = 'REPORT_RENDER' then r := bnx.wrk_render_done(p_staging);   -- 9018
  else
    update bnx_intake.staging_payload set state = 'AWAITING_PROMOTER' where id = p_staging;   -- 9011c / 9014 / INDEX_RENDER / T1_RENDER
    return 'awaiting_promoter';
  end if;
  return lower(coalesce(r->>'status', 'promoted'));
end $$;

-- ---------- MODIFY bnx.wrk_exec_due (9083) ----------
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
         where c.state = 'DISCOVERED'
            or (c.state in ('PENDING_DECLARATION','ADMISSIBLE','ARCHIVED','SCAN_INCOMPLETE')
                and c.sin_detector_version is distinct from bnx.sin_detector_spec()->>'version')
            or (c.state = 'ADMISSIBLE' and bnx.doc_scan_current(d.id))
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

-- ---------- MODIFY bnx.exec_work_order (9084) ----------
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
  elsif p_kind = 'MAIL_EXACT_FETCH' or (p_kind = 'DOC_DISCOVER' and p_item like 'mail:%') then                         -- 9025
    parts := string_to_array(case when p_kind = 'DOC_DISCOVER' then substr(p_item, 6) else p_item end, '|');
    select * into src from bnx_intake.mail_source where source_ref = parts[1];
    if not found then return null; end if;
    if coalesce(parts[2], '') !~ '^<?[^<>@\s]+@[^<>@\s]+>?$' then return null; end if;
    return jsonb_build_object('kind', p_kind, 'source_ref', src.source_ref, 'provider', src.provider, 'message_id', parts[2],
                              'credential_state', src.credential_state, 'module', 'FINANCE');
  elsif p_kind = 'MAIL_MOVE' then                                                                                      -- 9083
    -- BR-IN-6 (Q14): mail is read-only; the move job is retired and no lease is issued for it
    perform bnx.fail('JOB_RETIRED', 'P0409', 'MAIL_MOVE: mail is never moved (BR-IN-6)');
  end if;
  return null;   -- the document and mail jobs carry their input in item_id (9010/9011 contracts)
end $$;

-- =====================================================================================================================
-- Part 3. Notes of Unresolved Funds items (BR-PWA-3: the Owner may edit them offline; a conflict is refused, never overwritten)
-- =====================================================================================================================
create table bnx.unresolved_note(
  clearing_item_id uuid not null references bnx.clearing_item,
  version int not null check (version >= 1),
  note text not null check (length(note) <= 500),
  set_by uuid not null references bnx.member, set_at timestamptz not null default now(),
  primary key (clearing_item_id, version));
create trigger t_append_only before update or delete on bnx.unresolved_note for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('unresolved_note','F');

create function bnx.unresolved_note_current(p_item uuid) returns bnx.unresolved_note
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select * from bnx.unresolved_note where clearing_item_id = p_item order by version desc limit 1
$$;

-- base_version is the version the edit started from (0: the item had no note). The note is replaced only when that is still
-- the current version; otherwise NOTE_CONFLICT and nothing changes. An empty note clears the text as a new version.
create function bnx.cmd_set_unresolved_note(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; iid uuid; bv int; txt text; cur bnx.unresolved_note; v bigint;
begin
  perform bnx.require(a, 2);
  begin iid := (cmd->>'clearing_item_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'clearing_item_id'); end;
  begin bv := (cmd->>'base_version')::int; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'base_version'); end;
  if iid is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'clearing_item_id'); end if;
  if bv is null or bv < 0 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'base_version'); end if;
  if jsonb_typeof(cmd->'note') is distinct from 'string' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'note'); end if;
  txt := cmd->>'note';
  if length(txt) > 500 or txt <> btrim(txt) or txt ~ '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'note'); end if;
  rc := bnx.idem_begin(a, 'set_unresolved_note', cmd); if rc is not null then return rc; end if;
  select version into v from bnx.ledger_state;
  if not exists (select 1 from bnx.visible_clearing_items(a, v) c where c.id = iid) then perform bnx.fail('NOT_FOUND', 'P0404', 'item'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.unresolved_note:' || iid::text));
  cur := bnx.unresolved_note_current(iid);
  if coalesce(cur.version, 0) <> bv then
    perform bnx.fail('NOTE_CONFLICT', 'P0409', 'the note changed since this edit began');
  end if;
  insert into bnx.unresolved_note(clearing_item_id, version, note, set_by) values (iid, bv + 1, txt, a.member_id);
  perform bnx.audit(a, 'set_unresolved_note', jsonb_build_object('clearing_item_id', iid, 'version', bv + 1), cmd, null);
  return bnx.idem_end(a, 'set_unresolved_note', cmd, jsonb_build_object('clearing_item_id', iid, 'version', bv + 1));
end $$;

create function bnx.q_unresolved_notes(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); v bigint; d date; items jsonb;
begin
  perform bnx.require(a, 0);
  v := bnx.rpt_version(q);
  begin d := coalesce((q->>'as_of')::date, current_date); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'as_of'); end;
  select coalesce(jsonb_agg(jsonb_build_object('clearing_item_id', p.item_id, 'account_currency_id', p.account_currency_id,
           'account_label', ac_.label, 'currency', p.currency, 'kind', p.kind,
           'direction', case when p.exposure > 0 then 'out' else 'in' end, 'open_amount', abs(p.exposure)::text, 'opened', p.opened,
           'note', n.note, 'note_version', coalesce(n.version, 0), 'note_set_at', n.set_at)
           order by p.currency, p.opened, p.item_id), '[]')
    into items
    from bnx.unresolved_position(a, d, v) p
    join bnx.account_currency acc on acc.id = p.account_currency_id join bnx.account ac_ on ac_.id = acc.account_id
    left join lateral (select * from bnx.unresolved_note_current(p.item_id)) n on true
   where p.exposure <> 0;
  return jsonb_build_object('as_of', d, 'ledger_version', v, 'items', items);
end $$;

-- =====================================================================================================================
-- Part 4. Refused access is audited (BR-MEM-2, S-14, AT-BR-S14: "unauthorized write attempts from PWA and AI are refused and
-- audited"). The refused command rolls back with everything it did, so the Gateway records the refusal afterwards, as it does
-- for SIN refusals (wrk_audit_sin_refusal, 9011): the member, connection and channel of the credential, the tool and the error
-- code. Never the request body, an account or any value, so the entry holds no private hint.
-- =====================================================================================================================
create function bnx.wrk_audit_access_refusal(p jsonb) returns bigint
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  if coalesce(p->>'tool', '') !~ '^[a-z][a-z0-9_]{0,63}$' or coalesce(p->>'code', '') !~ '^[A-Z][A-Z_]{2,39}$' or jsonb_typeof(p->'cred') is distinct from 'object' then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'refusal record'); end if;
  a := bnx.resolve_actor(p->'cred');                    -- a credential that does not resolve is a 401, never recorded here
  return bnx.audit(a, 'access_refused', jsonb_build_object('tool', p->>'tool', 'code', p->>'code'), '{}'::jsonb, null);
end $$;

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_logo_select(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_logo_select","description":"The Owner makes one uploaded logo the active header logo (BR-PWA-7); changes no ledger data (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"logo_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.logo_select","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/logo_select","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_logo_upload(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_logo_upload","description":"The Owner uploads a logo image for the app header (BR-PWA-7): content_base64 of a PNG, JPEG or WebP, checked by content, at most 1 MiB (1,048,576 bytes); activate true makes it the active logo. Refused: LOGO_TOO_LARGE, LOGO_TYPE_REFUSED (SVG or any other content), LOGO_LIMIT (10 kept). The same bytes again return the existing logo. Changes no ledger data (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"activate":{"enum":[true,false,"true","false"],"type":["boolean","string"]},"content_base64":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.logo_upload","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/logo_upload","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_set_unresolved_note(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_unresolved_note","description":"Set the note of an Unresolved Funds item the member may see (BR-PWA-3): note (at most 500 characters) and base_version, the version the edit started from (0 when there was no note). Another version on the server refuses with NOTE_CONFLICT and changes nothing","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"base_version":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]},"clearing_item_id":{"format":"uuid","type":"string"},"note":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_unresolved_note","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_unresolved_note","risk_class":"RC-POST","scopes":[],"tier":2,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_logo_active(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_logo_active","description":"The active header logo: type, SHA-256 and bytes (base64), or active false; served to the app as GET /app/logo","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"logo_id":{"format":"uuid","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.logo_active","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/logo_active","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_logo_list(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_logo_list","description":"The uploaded logos with type, size, SHA-256, upload time, Drive copy and which one is active (Owner, PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.logo_list","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/logo_list","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_unresolved_notes(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_unresolved_notes","description":"The Unresolved Funds items open at as_of that the member may see, with account, direction, open amount, opened date and the current note and its version","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"as_of":{"format":"date","type":"string"}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"pwa.unresolved_notes","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/unresolved_notes","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
