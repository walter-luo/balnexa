-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9087_v2_host_instructions_oplog.sql -- BR V2.1 WP13 part 2: runtime instructions, skill copies, AI work sessions, the
-- operating log and evidence citations (BR-AI-2, BR-AI-5, BR-AI-7, BR-BKP-4, BR-GEN-8; AT-BR-HOST, AT-BR-S33, AT-BR-S34).
-- docs/v2/WP13_Host_Lifecycle.md.
--   NEW bnx.instance_tz(), bnx.instance_month(t): the household time zone of the financial policy (America/Toronto when
--       unset) and the month 'YYYY-MM' of a time in it. The operating log, its month Docs and instruction expiry use it.
--   Runtime instructions (BR-AI-2, BR-GEN-8; one Google Doc in the household's Drive, identified by its Drive revision id and
--   the SHA-256 of its plain-text export):
--   NEW bnx.runtime_instructions_version (class F, append-only): version 1, 2, ... with the Drive file id, revision id, export
--       SHA-256, format GOOGLE_DOC (export text/plain), kind BASE or TEMPORARY (with expires_on, its end condition),
--       change_class ROUTINE or OWNER_APPROVAL, reason, issue reference and tests (both required when an AI records it).
--   NEW bnx.runtime_instructions_event (class F, append-only): ACTIVATED, PENDING_OWNER, APPROVED, REJECTED, ROLLED_BACK_TO,
--       EXPIRED. The active version is derived, never stored: the newest activation (ACTIVATED, APPROVED, ROLLED_BACK_TO)
--       whose version is not an expired TEMPORARY. So exactly one version is active once one was activated, a temporary
--       version ends at the start of the day after expires_on in the instance time zone without any job, and the version
--       below it applies again. EXPIRED events are logged by housekeeping (bnx.ri_housekeep) on backstop ticks.
--   NEW cmd_record_runtime_instructions (tier 1; MCP scope finance.draft, sys.instructions.record): a ROUTINE change is
--       active at once; an OWNER_APPROVAL change recorded by an AI waits for the Owner (PENDING_OWNER, notified). An AI keeps
--       the one file: another Drive file is refused (RI_OTHER_FILE). The same revision again returns the recorded version;
--       the same revision with another export hash is refused (RI_IDENTITY_CONFLICT).
--   NEW cmd_decide_runtime_instructions (Owner, PWA): APPROVE (activates) or REJECT a pending version.
--   NEW cmd_rollback_runtime_instructions (tier 1; MCP finance.draft, sys.instructions.rollback): back to the version active
--       before the current one, or to a named version that was active before; the prior identity applies again.
--   NEW q_runtime_instructions (tier 0, sys.instructions.status), q_runtime_instructions_check (tier 0, sys.instructions.check):
--       MATCH only for the active revision id and export hash; an edited Doc is STALE (or PENDING_OWNER) until a new version
--       is recorded and activated.
--   Skill copies (BR-AI-2: "skill copies for each AI host are kept in step with the released skill version, and a mismatch
--   is reported"):
--   NEW bnx.skill_release (class F, append-only): the released skills (name, version, status, SHA-256), recorded by the
--       installer from skills/INDEX.csv on every install and upgrade (bnx.install_skill_release, migrator only).
--   NEW bnx.skill_copy_report (class F, append-only) and cmd_report_skill_copies (tier 0, MCP only, sys.skills.report_copies):
--       the host lists the skill copies it holds (name, version, SHA-256 of SKILL.md); each released skill is IN_STEP, STALE
--       or MISSING, each other copy CANDIDATE, RETIRED_COPY or UNKNOWN. A mismatch notifies the Owner (SKILL_COPY_STALE).
--       q_skill_copies (tier 0, sys.skills.copies): the release and the latest report per host.
--   AI work sessions and the operating log (BR-AI-7, D6):
--   NEW bnx.ai_session (class E): one row per AI work session of a connection; the start names the month, revision id and
--       export SHA-256 of the log the host read; the end names the revision after its entry. cmd_ai_session_start (tier 0,
--       MCP only, sys.session.start) refuses a log of another month (LOG_MONTH_MISMATCH) and records every earlier session
--       of the same connection, and every session of any host started more than 12 hours before, that never ended as
--       UNFINISHED, returning them so that the host writes them into the log. cmd_ai_session_end (tier 0, MCP only,
--       sys.session.end) refuses an unchanged log revision (LOG_NOT_WRITTEN). q_ai_sessions (tier 0, sys.session.list).
--   NEW q_oplog_entry_check (tier 0, sys.oplog.check_entry): the five parts of an end-of-session entry and the excluded
--       fields (BR-0.7: SIN, card numbers, phone numbers, postal addresses and codes, account-number-like digit runs); an
--       entry with any of them is refused before it is written.
--   NEW bnx.oplog_line (class E): one line per unattended job run (BR-BKP-4), made by triggers on bnx.backup_run and
--       bnx.restore_drill (never in restore mode): its local time, kind, outcome, counts and reason codes, and the stable
--       reference "ref KIND:<id>"; no name, path, address or number of a person or account. The month (instance time zone)
--       names the Doc Balnexa_Daily_Log_YYYY-MM. Bound once to the Doc and revision it was appended to.
--   NEW job kind OPLOG_APPEND (exec_lease check; stage_jobs backup_recorded): the pending lines, appended by the Executor to
--       their month Doc (created when missing, so crossing a month creates one new Doc) and promoted by wrk_oplog_appended.
--   MODIFY bnx.exec_work_order (9086): OPLOG_APPEND work order. MODIFY bnx.stage_jobs (9086): backup_recorded also from
--       OPLOG_APPEND. MODIFY bnx.wrk_promote_staged (9085): OPLOG_APPEND results go to wrk_oplog_appended.
--   MODIFY bnx.wrk_dispatch_watch (9086): a backstop tick also runs bnx.ri_housekeep (EXPIRED events).
--   Evidence (BR-AI-7: the log is never evidence for a figure; BR-GEN-4; AT-BR-HOST uncited tax claim):
--   NEW q_citation_check (tier 0, fin.evidence.check): the citations an AI means to give for a figure or a tax claim. A
--       figure needs a ledger version and a visible record (statement, report snapshot, tax slip, tax document); a tax claim
--       a visible tax slip or tax document. The operating log and an index summary are never accepted as evidence.
--   FIX bnx.migration_seeded_table: bnx.dispatcher_state (9086, one seeded row) is registered as seeded, so a restore
--       truncates it and loads the backed-up row instead of refusing the fresh target (RESTORE_TARGET_NOT_EMPTY).
-- Changed lines of each MODIFY are marked "-- 9087". Expand-only.
set role bnx_definer;

insert into bnx.migration_seeded_table(table_name, seeded_by, note)
values ('bnx.dispatcher_state', '9086', 'queue watch state, one row (registered by 9087)');

-- =====================================================================================================================
-- Part 1. Instance time zone
-- =====================================================================================================================
create function bnx.instance_tz() returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce((select f.household_timezone from bnx.financial_policy f order by f.version desc limit 1), 'America/Toronto')
$$;

create function bnx.instance_month(p_at timestamptz) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select to_char(p_at at time zone bnx.instance_tz(), 'YYYY-MM')
$$;

-- governance text: trimmed, at most n characters, no control characters except line breaks; NULL when absent and optional
create function bnx.gov_text(v jsonb, field text, n int, required boolean) returns text
language plpgsql immutable set search_path = pg_catalog, pg_temp as $$
declare t text;
begin
  if v is null or jsonb_typeof(v) = 'null' then
    if required then perform bnx.fail('VALIDATION_FAILED', 'P0422', field); end if;
    return null;
  end if;
  if jsonb_typeof(v) <> 'string' then perform bnx.fail('VALIDATION_FAILED', 'P0422', field); end if;
  t := btrim(v #>> '{}');
  if length(t) = 0 then
    if required then perform bnx.fail('VALIDATION_FAILED', 'P0422', field); end if;
    return null;
  end if;
  if length(t) > n or t ~ '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]' then perform bnx.fail('VALIDATION_FAILED', 'P0422', field); end if;
  return t;
end $$;

-- =====================================================================================================================
-- Part 2. Runtime instructions (BR-AI-2, BR-GEN-8)
-- =====================================================================================================================
create table bnx.runtime_instructions_version(
  version int primary key check (version >= 1),
  drive_file_id text not null check (drive_file_id ~ '^[A-Za-z0-9_-]{10,200}$'),
  drive_revision_id text not null check (drive_revision_id ~ '^[A-Za-z0-9_-]{1,200}$'),
  export_sha256 text not null check (export_sha256 ~ '^[0-9a-f]{64}$'),
  format text not null default 'GOOGLE_DOC' check (format = 'GOOGLE_DOC'),
  export_format text not null default 'text/plain' check (export_format = 'text/plain'),
  kind text not null check (kind in ('BASE','TEMPORARY')),
  expires_on date,
  change_class text not null check (change_class in ('ROUTINE','OWNER_APPROVAL')),
  reason text not null check (length(reason) between 1 and 500),
  issue_ref text check (issue_ref is null or issue_ref ~ '^(#[0-9]{1,7}|[A-Z][A-Z0-9]{1,15}-[0-9]{1,6})$'),
  tests text check (tests is null or length(tests) <= 500),
  recorded_by uuid not null references bnx.member, recorded_via text not null check (recorded_via in ('pwa','mcp')),
  connection_id uuid, recorded_at timestamptz not null default now(),
  unique (drive_file_id, drive_revision_id),
  check ((kind = 'TEMPORARY') = (expires_on is not null)),
  check (recorded_via = 'pwa' or (issue_ref is not null and tests is not null)));
create trigger t_append_only before update or delete on bnx.runtime_instructions_version for each row execute function bnx.trg_append_only();

create table bnx.runtime_instructions_event(
  seq bigint generated always as identity primary key,
  version int not null references bnx.runtime_instructions_version,
  event text not null check (event in ('ACTIVATED','PENDING_OWNER','APPROVED','REJECTED','ROLLED_BACK_TO','EXPIRED')),
  by_member uuid references bnx.member, at timestamptz not null default now(),
  note text check (note is null or length(note) <= 500));
create trigger t_append_only before update or delete on bnx.runtime_instructions_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('runtime_instructions_version','F'),('runtime_instructions_event','F');

-- a TEMPORARY version ends at the start of the day after expires_on in the instance time zone
create function bnx.ri_boundary(v bnx.runtime_instructions_version) returns timestamptz
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case when v.kind = 'TEMPORARY' then ((v.expires_on + 1)::timestamp at time zone bnx.instance_tz()) end
$$;

create function bnx.ri_expired(v bnx.runtime_instructions_version, p_at timestamptz) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select v.kind = 'TEMPORARY' and p_at >= bnx.ri_boundary(v)
$$;

-- the activation that is effective at p_at (only events before p_before when given): the newest ACTIVATED, APPROVED or
-- ROLLED_BACK_TO whose version is not an expired TEMPORARY. Exactly one version is active once any was activated.
create function bnx.ri_active_event(p_at timestamptz, p_before bigint) returns bnx.runtime_instructions_event
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select e.* from bnx.runtime_instructions_event e join bnx.runtime_instructions_version v on v.version = e.version
   where e.event in ('ACTIVATED','APPROVED','ROLLED_BACK_TO') and e.at <= p_at and (p_before is null or e.seq < p_before)
     and not bnx.ri_expired(v, p_at)
   order by e.seq desc limit 1
$$;

create function bnx.ri_identity(p_version int, p_at timestamptz) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('version', v.version, 'drive_file_id', v.drive_file_id, 'drive_revision_id', v.drive_revision_id,
           'export_sha256', v.export_sha256, 'format', v.format, 'export_format', v.export_format, 'kind', v.kind,
           'expires_on', v.expires_on, 'ends_at', bnx.ri_boundary(v), 'expired', bnx.ri_expired(v, p_at))
    from bnx.runtime_instructions_version v where v.version = p_version
$$;

-- ACTIVE, PENDING_OWNER, REJECTED, EXPIRED or INACTIVE at p_at
create function bnx.ri_state(p_version int, p_at timestamptz) returns text
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case
    when (bnx.ri_active_event(p_at, null)).version = p_version then 'ACTIVE'
    when (select e.event from bnx.runtime_instructions_event e where e.version = p_version and e.event <> 'EXPIRED' order by e.seq desc limit 1)
         in ('PENDING_OWNER','REJECTED')
      then (select e.event from bnx.runtime_instructions_event e where e.version = p_version and e.event <> 'EXPIRED' order by e.seq desc limit 1)
    when bnx.ri_expired(v, p_at) then 'EXPIRED'
    else 'INACTIVE' end
    from bnx.runtime_instructions_version v where v.version = p_version
$$;

-- EXPIRED events for activated TEMPORARY versions whose end passed (backstop ticks; also at every instruction command)
create function bnx.ri_housekeep(p_at timestamptz) returns int
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v bnx.runtime_instructions_version; n int := 0;
begin
  for v in select x.* from bnx.runtime_instructions_version x
            where x.kind = 'TEMPORARY' and bnx.ri_expired(x, p_at)
              and exists (select 1 from bnx.runtime_instructions_event e where e.version = x.version and e.event in ('ACTIVATED','APPROVED','ROLLED_BACK_TO'))
              and not exists (select 1 from bnx.runtime_instructions_event e where e.version = x.version and e.event = 'EXPIRED')
            order by x.version loop
    insert into bnx.runtime_instructions_event(version, event, note)
    values (v.version, 'EXPIRED', 'ended ' || to_char(bnx.ri_boundary(v) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI"Z"'));
    perform bnx.audit(row(null, null, 'worker', null, null)::bnx.actor, 'runtime_instructions_expired',
                      jsonb_build_object('version', v.version, 'expires_on', v.expires_on), '{}'::jsonb, null);
    n := n + 1;
  end loop;
  return n;
end $$;

create function bnx.ri_owner_pwa(a bnx.actor) returns void
language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if bnx.require(a, 3) <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
  if a.connection_id is not null then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403', 'the Owner decides in the app'); end if;
end $$;

create function bnx.cmd_record_runtime_instructions(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; via text; rc jsonb; fid text; rev text; sha text; knd text; ex_on date;
        cls text; rsn text; iss text; tst text; v int; ex bnx.runtime_instructions_version; cur bnx.runtime_instructions_event;
        curfid text; st text; res jsonb;
begin
  role := bnx.require(a, 1);
  via := case when a.connection_id is null then 'pwa' else 'mcp' end;
  if via = 'pwa' and role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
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

create function bnx.cmd_decide_runtime_instructions(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; v int; d text; nt text; rv bnx.runtime_instructions_version; last_ text;
begin
  perform bnx.ri_owner_pwa(a);
  begin v := (cmd->>'version')::int; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'version'); end;
  if v is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'version'); end if;
  d := cmd->>'decision';
  if coalesce(d, '') not in ('APPROVE','REJECT') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'decision'); end if;
  nt := bnx.gov_text(cmd->'note', 'note', 500, false);
  rc := bnx.idem_begin(a, 'decide_runtime_instructions', cmd); if rc is not null then return rc; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.runtime_instructions'));
  perform bnx.ri_housekeep(now());
  select * into rv from bnx.runtime_instructions_version where version = v;
  if not found then perform bnx.fail('NOT_FOUND', 'P0404', 'version'); end if;
  select e.event into last_ from bnx.runtime_instructions_event e where e.version = v and e.event <> 'EXPIRED' order by e.seq desc limit 1;
  if last_ is distinct from 'PENDING_OWNER' then perform bnx.fail('RI_NOT_PENDING', 'P0409', 'only a version waiting for the Owner is decided'); end if;
  if d = 'APPROVE' and bnx.ri_expired(rv, now()) then perform bnx.fail('RI_EXPIRED', 'P0409', 'the temporary version already ended'); end if;
  insert into bnx.runtime_instructions_event(version, event, by_member, note)
  values (v, case d when 'APPROVE' then 'APPROVED' else 'REJECTED' end, a.member_id, nt);
  perform bnx.audit(a, 'decide_runtime_instructions', jsonb_build_object('version', v, 'decision', d), cmd, null);
  return bnx.idem_end(a, 'decide_runtime_instructions', cmd, jsonb_build_object('version', v, 'decision', d,
    'state', bnx.ri_state(v, now()), 'active', bnx.ri_identity((bnx.ri_active_event(now(), null)).version, now())));
end $$;

create function bnx.cmd_rollback_runtime_instructions(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); role text; rc jsonb; tv int; rsn text; cur bnx.runtime_instructions_event;
        tgt bnx.runtime_instructions_version; prior bnx.runtime_instructions_event; res jsonb;
begin
  role := bnx.require(a, 1);
  if a.connection_id is null and role <> 'owner' then perform bnx.fail('FORBIDDEN_ROLE', 'P0403'); end if;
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

create function bnx.q_runtime_instructions(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  perform bnx.require(a, 0);
  return jsonb_build_object('timezone', bnx.instance_tz(), 'at', now(),
    'active', bnx.ri_identity((bnx.ri_active_event(now(), null)).version, now()),
    'versions', coalesce((select jsonb_agg(bnx.ri_identity(v.version, now()) || jsonb_build_object('state', bnx.ri_state(v.version, now()),
        'change_class', v.change_class, 'reason', v.reason, 'issue_ref', v.issue_ref, 'tests', v.tests, 'recorded_via', v.recorded_via,
        'recorded_at', v.recorded_at) order by v.version desc)
      from bnx.runtime_instructions_version v), '[]'),
    'events', coalesce((select jsonb_agg(jsonb_build_object('seq', e.seq, 'version', e.version, 'event', e.event, 'at', e.at, 'note', e.note)
        order by e.seq desc) from (select * from bnx.runtime_instructions_event order by seq desc limit 50) e), '[]'));
end $$;

-- the check a host runs before it follows the file: MATCH only for the active revision and export hash (BR-GEN-8)
create function bnx.q_runtime_instructions_check(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rev text := q->>'drive_revision_id'; sha text := q->>'export_sha256';
        cur bnx.runtime_instructions_event; act bnx.runtime_instructions_version; pv bnx.runtime_instructions_version; st text; why text;
begin
  perform bnx.require(a, 0);
  if coalesce(rev, '') !~ '^[A-Za-z0-9_-]{1,200}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'drive_revision_id'); end if;
  if coalesce(sha, '') !~ '^[0-9a-f]{64}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'export_sha256'); end if;
  cur := bnx.ri_active_event(now(), null);
  select * into act from bnx.runtime_instructions_version where version = cur.version;
  if act.version is null then
    st := 'NONE_ACTIVE'; why := 'no runtime-instructions version is active: follow the AI-ENTRY file and skills and tell the Owner';
  elsif act.drive_revision_id = rev and act.export_sha256 = sha then
    st := 'MATCH'; why := null;
  else
    select v.* into pv from bnx.runtime_instructions_version v where v.drive_revision_id = rev and v.export_sha256 = sha
       and bnx.ri_state(v.version, now()) = 'PENDING_OWNER' limit 1;
    if pv.version is not null then
      st := 'PENDING_OWNER'; why := 'this revision is recorded and waits for the Owner; the active version still applies';
    else
      st := 'STALE';
      why := case when act.drive_revision_id = rev then 'the export hash differs from the active version'
                  else 'the file changed after the active version was recorded: record and activate a new version before following it' end;
    end if;
  end if;
  return jsonb_build_object('status', st, 'note', why, 'checked', jsonb_build_object('drive_revision_id', rev, 'export_sha256', sha),
                            'active', bnx.ri_identity(act.version, now()), 'timezone', bnx.instance_tz());
end $$;

-- =====================================================================================================================
-- Part 3. Skill copies (BR-AI-2)
-- =====================================================================================================================
create table bnx.skill_release(
  seq bigint generated always as identity primary key,
  release_version text not null check (release_version ~ '^[A-Za-z0-9][A-Za-z0-9._/+-]{0,63}$'),
  name text not null check (name ~ '^[a-z][a-z0-9-]{1,63}$'),
  version text not null check (version ~ '^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}$'),
  status text not null check (status in ('active','candidate','retired')),
  sha256 text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  recorded_by text not null default session_user, recorded_at timestamptz not null default now());
create trigger t_append_only before update or delete on bnx.skill_release for each row execute function bnx.trg_append_only();

create table bnx.skill_copy_report(
  seq bigint generated always as identity primary key,
  host_profile text not null, connection_id uuid not null, member_id uuid not null references bnx.member,
  reported_at timestamptz not null default now(), copies jsonb not null check (jsonb_typeof(copies) = 'array'),
  result jsonb not null check (jsonb_typeof(result) = 'object'));
create trigger t_append_only before update or delete on bnx.skill_copy_report for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('skill_release','F'),('skill_copy_report','F');

-- the released skill set: the newest row per name, retired names left out
create function bnx.skill_release_current() returns table(name text, version text, status text, sha256 text, release_version text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r.name, r.version, r.status, r.sha256, r.release_version
    from (select distinct on (s.name) s.* from bnx.skill_release s order by s.name, s.seq desc) r
   where r.status <> 'retired' order by r.name
$$;

-- installer and upgrade (migrator): the skills of skills/INDEX.csv of the release being installed. A row is added only for a
-- skill whose version, status or SHA-256 changed; a skill no longer listed is recorded as retired.
create function bnx.install_skill_release(p_release text, p_skills jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s jsonb; added int := 0; retired int := 0; cur record;
begin
  if session_user <> 'bnx_migrator' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  if coalesce(p_release, '') !~ '^[A-Za-z0-9][A-Za-z0-9._/+-]{0,63}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'release'); end if;
  if jsonb_typeof(p_skills) is distinct from 'array' or jsonb_array_length(p_skills) > 200 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'skills'); end if;
  for s in select * from jsonb_array_elements(p_skills) loop
    if jsonb_typeof(s) <> 'object' or coalesce(s->>'name', '') !~ '^[a-z][a-z0-9-]{1,63}$'
       or coalesce(s->>'version', '') !~ '^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}$' or coalesce(s->>'status', '') not in ('active','candidate','retired')
       or coalesce(s->>'sha256', '') !~ '^[0-9a-f]{64}$' then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'skill ' || coalesce(s->>'name', '?'));
    end if;
  end loop;
  if (select count(distinct x->>'name') from jsonb_array_elements(p_skills) x) <> jsonb_array_length(p_skills) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'a skill is listed twice'); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.skill_release'));
  for s in select * from jsonb_array_elements(p_skills) loop
    select * into cur from (select distinct on (r.name) r.* from bnx.skill_release r where r.name = s->>'name' order by r.name, r.seq desc) z;
    if cur.name is null or cur.version <> s->>'version' or cur.status <> s->>'status' or cur.sha256 <> s->>'sha256' then
      insert into bnx.skill_release(release_version, name, version, status, sha256) values (p_release, s->>'name', s->>'version', s->>'status', s->>'sha256');
      added := added + 1;
    end if;
  end loop;
  for cur in select * from bnx.skill_release_current() c
              where not exists (select 1 from jsonb_array_elements(p_skills) x where x->>'name' = c.name) loop
    insert into bnx.skill_release(release_version, name, version, status, sha256) values (p_release, cur.name, cur.version, 'retired', cur.sha256);
    retired := retired + 1;
  end loop;
  return jsonb_build_object('release', p_release, 'added', added, 'retired', retired,
                            'current', (select count(*) from bnx.skill_release_current()));
end $$;

-- statuses of a host's copies against the release
create function bnx.skill_copy_status(p_copies jsonb) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  with rel as (select * from bnx.skill_release_current()),
       cp as (select x->>'name' name, x->>'version' version, x->>'sha256' sha256 from jsonb_array_elements(p_copies) x),
       rows_ as (
         select r.name, r.version released_version, c.version copy_version,
                case when c.name is null then case when r.status = 'active' then 'MISSING' else 'NOT_HELD' end
                     when c.version = r.version and c.sha256 = r.sha256 then case when r.status = 'active' then 'IN_STEP' else 'CANDIDATE' end
                     else 'STALE' end status
           from rel r left join cp c on c.name = r.name
         union all
         select c.name, null, c.version,
                case when exists (select 1 from bnx.skill_release s where s.name = c.name and s.status = 'retired'
                                    and s.seq = (select max(s2.seq) from bnx.skill_release s2 where s2.name = c.name))
                     then 'RETIRED_COPY' else 'UNKNOWN' end
           from cp c where not exists (select 1 from rel r where r.name = c.name))
  select jsonb_build_object(
    'skills', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'released_version', released_version, 'copy_version', copy_version,
                                                            'status', status) order by name) from rows_), '[]'),
    'mismatches', (select count(*) from rows_ where status in ('STALE','MISSING','RETIRED_COPY','UNKNOWN')),
    'in_step', (select count(*) from rows_ where status = 'IN_STEP'))
$$;

create function bnx.cmd_report_skill_copies(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); c record; x jsonb; res jsonb; rid bigint;
begin
  perform bnx.require(a, 0);
  if a.connection_id is null then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403', 'an AI host reports its own skill copies'); end if;
  select * into c from bnx.ai_connection where id = a.connection_id;
  if exists (select 1 from jsonb_object_keys(cmd) k where k not in ('copies','idempotency_key')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'unknown field'); end if;
  if jsonb_typeof(cmd->'copies') is distinct from 'array' or jsonb_array_length(cmd->'copies') > 100 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'copies'); end if;
  for x in select * from jsonb_array_elements(cmd->'copies') loop
    if jsonb_typeof(x) <> 'object' or exists (select 1 from jsonb_object_keys(x) k where k not in ('name','version','sha256'))
       or coalesce(x->>'name', '') !~ '^[a-z][a-z0-9-]{1,63}$' or coalesce(x->>'version', '') !~ '^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}$'
       or coalesce(x->>'sha256', '') !~ '^[0-9a-f]{64}$' then
      perform bnx.fail('VALIDATION_FAILED', 'P0422', 'copies: name, version and sha256 of each SKILL.md'); end if;
  end loop;
  if (select count(distinct y->>'name') from jsonb_array_elements(cmd->'copies') y) <> jsonb_array_length(cmd->'copies') then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'copies: a skill is listed twice'); end if;
  res := bnx.skill_copy_status(cmd->'copies');
  insert into bnx.skill_copy_report(host_profile, connection_id, member_id, copies, result)
  values (coalesce(c.host_profile, 'unknown'), a.connection_id, a.member_id, cmd->'copies', res) returning seq into rid;
  if (res->>'mismatches')::int > 0 then
    perform bnx.notify('EXCEPTION', 'SKILL_COPY_STALE:' || coalesce(c.host_profile, 'unknown') || ':' || encode(sha256(convert_to(res::text, 'UTF8')), 'hex'),
                       true, jsonb_build_object('kind', 'SKILL_COPY_STALE', 'record_key', coalesce(c.host_profile, 'unknown'),
                                                'count', (res->>'mismatches')::int), null);
  end if;
  perform bnx.audit(a, 'report_skill_copies', jsonb_build_object('report', rid, 'host_profile', c.host_profile,
                    'mismatches', res->'mismatches'), cmd, null);
  return res || jsonb_build_object('report', rid, 'host_profile', c.host_profile);
end $$;

create function bnx.q_skill_copies(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred);
begin
  perform bnx.require(a, 0);
  return jsonb_build_object(
    'release', coalesce((select jsonb_agg(jsonb_build_object('name', r.name, 'version', r.version, 'status', r.status, 'sha256', r.sha256,
                                                             'release_version', r.release_version) order by r.name) from bnx.skill_release_current() r), '[]'),
    'hosts', coalesce((select jsonb_agg(jsonb_build_object('host_profile', x.host_profile, 'reported_at', x.reported_at, 'report', x.seq)
                                        || bnx.skill_copy_status(x.copies) order by x.host_profile)
                       from (select distinct on (s.host_profile) s.* from bnx.skill_copy_report s order by s.host_profile, s.seq desc) x), '[]'));
end $$;

-- =====================================================================================================================
-- Part 4. AI work sessions and the operating log (BR-AI-7, D6)
-- =====================================================================================================================
create table bnx.ai_session(
  session_id uuid primary key default gen_random_uuid(),
  connection_id uuid not null references bnx.ai_connection, host_profile text, member_id uuid not null references bnx.member,
  started_at timestamptz not null default now(),
  log_month text not null check (log_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  log_revision_id text not null check (log_revision_id ~ '^[A-Za-z0-9_-]{1,200}$'),
  log_export_sha256 text not null check (log_export_sha256 ~ '^[0-9a-f]{64}$'),
  ended_at timestamptz, end_state text check (end_state in ('ENDED','UNFINISHED')),
  end_revision_id text check (end_revision_id is null or end_revision_id ~ '^[A-Za-z0-9_-]{1,200}$'),
  end_export_sha256 text check (end_export_sha256 is null or end_export_sha256 ~ '^[0-9a-f]{64}$'),
  unfinished_seen_by uuid references bnx.ai_session,
  check ((ended_at is null) = (end_state is null)),
  check (end_state is distinct from 'ENDED' or (end_revision_id is not null and end_export_sha256 is not null)),
  check (end_state is distinct from 'UNFINISHED' or unfinished_seen_by is not null));
create index ai_session_open on bnx.ai_session(started_at) where ended_at is null;

-- the start is never changed; the end is written once (open -> ENDED or UNFINISHED)
create function bnx.trg_ai_session_write_once() returns trigger
language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if bnx.restore_mode() then return coalesce(new, old); end if;
  if tg_op = 'DELETE' then raise exception 'APPEND_ONLY: delete ai_session' using errcode = 'P0409'; end if;
  if (new.session_id, new.connection_id, new.host_profile, new.member_id, new.started_at, new.log_month, new.log_revision_id, new.log_export_sha256)
     is distinct from (old.session_id, old.connection_id, old.host_profile, old.member_id, old.started_at, old.log_month, old.log_revision_id, old.log_export_sha256)
     or old.end_state is not null then
    raise exception 'WRITE_ONCE: ai_session %', old.session_id using errcode = 'P0409';
  end if;
  return new;
end $$;
create trigger t_write_once before update or delete on bnx.ai_session for each row execute function bnx.trg_ai_session_write_once();
insert into bnx.table_class values ('ai_session','E');

create function bnx.ai_session_row(s bnx.ai_session) returns jsonb
language sql stable set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('session_id', s.session_id, 'host_profile', s.host_profile, 'started_at', s.started_at, 'log_month', s.log_month,
           'log_revision_id', s.log_revision_id, 'state', coalesce(s.end_state, 'OPEN'), 'ended_at', s.ended_at,
           'end_revision_id', s.end_revision_id, 'unfinished_seen_by', s.unfinished_seen_by)
$$;

create function bnx.ai_session_actor(a bnx.actor) returns bnx.ai_connection
language plpgsql set search_path = pg_catalog, pg_temp as $$
declare c bnx.ai_connection;
begin
  perform bnx.require(a, 0);
  if a.connection_id is null then perform bnx.fail('FORBIDDEN_CHANNEL', 'P0403', 'a work session is an AI host''s'); end if;
  select * into c from bnx.ai_connection where id = a.connection_id;
  return c;
end $$;

create function bnx.cmd_ai_session_start(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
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
  -- earlier sessions that never wrote their end: those of this connection, and any host's started more than 12 hours ago
  with u as (
    update bnx.ai_session s set ended_at = now(), end_state = 'UNFINISHED', unfinished_seen_by = sid
     where s.ended_at is null and s.session_id <> sid and (s.connection_id = a.connection_id or s.started_at < now() - interval '12 hours')
    returning s.*)
  select coalesce(jsonb_agg(jsonb_build_object('session_id', u.session_id, 'host_profile', u.host_profile, 'started_at', u.started_at,
                                               'log_month', u.log_month) order by u.started_at), '[]') into unf from u;
  perform bnx.audit(a, 'ai_session_start', jsonb_build_object('session_id', sid, 'log_month', m, 'log_revision_id', rev,
                    'unfinished', jsonb_array_length(unf)), cmd, null);
  return bnx.idem_end(a, 'ai_session_start', cmd, jsonb_build_object('session_id', sid, 'log_month', m, 'timezone', bnx.instance_tz(),
    'unfinished', unf, 'log_doc_name', 'Balnexa_Daily_Log_' || m,
    'end_entry_parts', jsonb_build_array('Operating events', 'Current status', 'Open items', 'Unfinished work', 'Planned items')));
end $$;

create function bnx.cmd_ai_session_end(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); c bnx.ai_connection; sid uuid; rev text; sha text; s bnx.ai_session;
begin
  c := bnx.ai_session_actor(a);
  if exists (select 1 from jsonb_object_keys(cmd) k where k not in ('session_id','log_revision_id','log_export_sha256','idempotency_key')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'unknown field'); end if;
  begin sid := (cmd->>'session_id')::uuid; exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'session_id'); end;
  rev := cmd->>'log_revision_id'; sha := cmd->>'log_export_sha256';
  if sid is null then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'session_id'); end if;
  if coalesce(rev, '') !~ '^[A-Za-z0-9_-]{1,200}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'log_revision_id'); end if;
  if coalesce(sha, '') !~ '^[0-9a-f]{64}$' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'log_export_sha256'); end if;
  select * into s from bnx.ai_session where session_id = sid and connection_id = a.connection_id for update;
  if not found then perform bnx.fail('NOT_FOUND', 'P0404', 'session_id'); end if;
  if s.end_state = 'ENDED' and s.end_revision_id = rev and s.end_export_sha256 = sha then
    return jsonb_build_object('session', bnx.ai_session_row(s), 'already', true);
  end if;
  if s.end_state = 'UNFINISHED' then
    perform bnx.fail('SESSION_CLOSED', 'P0409', 'a later session recorded this one as unfinished; write that in the log');
  end if;
  if s.end_state = 'ENDED' then perform bnx.fail('SESSION_CLOSED', 'P0409', 'the session already ended'); end if;
  if rev = s.log_revision_id and sha = s.log_export_sha256 then
    perform bnx.fail('LOG_NOT_WRITTEN', 'P0409', 'the log is unchanged since the session started: append the end-of-session entry first');
  end if;
  update bnx.ai_session set ended_at = now(), end_state = 'ENDED', end_revision_id = rev, end_export_sha256 = sha
   where session_id = sid returning * into s;
  perform bnx.audit(a, 'ai_session_end', jsonb_build_object('session_id', sid, 'end_revision_id', rev), cmd, null);
  return jsonb_build_object('session', bnx.ai_session_row(s), 'already', false);
end $$;

create function bnx.q_ai_sessions(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); lim int;
begin
  perform bnx.require(a, 0);
  begin lim := least(greatest(coalesce((q->>'limit')::int, 20), 1), 100); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'limit'); end;
  return jsonb_build_object('timezone', bnx.instance_tz(), 'current_month', bnx.instance_month(now()),
    'sessions', coalesce((select jsonb_agg(bnx.ai_session_row(s) order by s.started_at desc)
                          from (select * from bnx.ai_session order by started_at desc limit lim) s), '[]'));
end $$;

-- the excluded fields of BR-0.7 in a text meant for the operating log; codes only, never the value
create function bnx.oplog_text_problems(p text) returns text[]
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare out_ text[] := '{}'; t text;
begin
  if p is null then return out_; end if;
  if jsonb_array_length(bnx.sin_scan(p)) > 0 then out_ := array_append(out_, 'EXCLUDED_FIELD:SIN'); end if;
  if bnx.pan_has(p) then out_ := array_append(out_, 'EXCLUDED_FIELD:CARD_NUMBER'); end if;
  -- identifiers that are allowed (ids, dates, times) are removed before the digit checks
  t := regexp_replace(p, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}', ' ', 'g');
  t := regexp_replace(t, '\m[0-9]{4}-[0-9]{2}(-[0-9]{2})?([T ][0-9]{2}:[0-9]{2}(:[0-9]{2})?(\.[0-9]+)?Z?)?', ' ', 'g');
  t := regexp_replace(t, '\m[0-9]{2}:[0-9]{2}(:[0-9]{2})?\M', ' ', 'g');
  if t ~ '(\+?1[ .-]?)?\(?\m[2-9][0-9]{2}\)?[ .-][0-9]{3}[ .-][0-9]{4}\M' or t ~ '\m1?[2-9][0-9]{2}[2-9][0-9]{6}\M' then
    out_ := array_append(out_, 'EXCLUDED_FIELD:PHONE'); end if;
  if t ~* '\m[ABCEGHJ-NPRSTVXY][0-9][ABCEGHJ-NPRSTV-Z][ -]?[0-9][ABCEGHJ-NPRSTV-Z][0-9]\M'
     or t ~* '\m[0-9]{1,6}[ ]+([A-Za-z]+[ ]+){1,4}(street|st|avenue|ave|road|rd|boulevard|blvd|drive|dr|crescent|cres|court|ct|lane|ln|way|place|pl|circle|cir|trail|terrace|parkway|pkwy|highway|hwy)\M' then
    out_ := array_append(out_, 'EXCLUDED_FIELD:ADDRESS'); end if;
  if t ~ '\m[0-9]{7,}\M' or t ~ '\m[0-9]{2,6}([ -][0-9]{2,7}){2,}\M' then out_ := array_append(out_, 'EXCLUDED_FIELD:ACCOUNT_NUMBER'); end if;
  return out_;
end $$;

-- the end-of-session entry check (BR-AI-7, BR-0.7): the five parts and no excluded field. Nothing is stored.
create function bnx.q_oplog_entry_check(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); e text; pr text[] := '{}'; part text;
begin
  perform bnx.require(a, 0);
  if jsonb_typeof(q->'entry') is distinct from 'string' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'entry'); end if;
  e := q->>'entry';
  if length(e) > 20000 then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'entry: at most 20000 characters'); end if;
  foreach part in array array['Operating events','Current status','Open items','Unfinished work','Planned items'] loop
    if e !~* ('(^|\n)[ \t]*(#{1,6}[ \t]*|[-*][ \t]*)?(\*\*)?' || part || '(\*\*)?[ \t]*(:|\n|$)') then
      pr := pr || ('MISSING_PART:' || part);
    end if;
  end loop;
  pr := pr || bnx.oplog_text_problems(e);
  return jsonb_build_object('ok', cardinality(pr) = 0, 'problems', to_jsonb(pr),
    'rule', 'an entry has the parts Operating events, Current status, Open items, Unfinished work and Planned items, refers to records '
            || 'by their ids, and holds no SIN, card or account number, phone number or address (BR-AI-7, BR-0.7)');
end $$;

-- ---------- job result lines (BR-BKP-4: each unattended run appends one line) ----------
create table bnx.oplog_line(
  line_id uuid primary key default gen_random_uuid(),
  source_kind text not null check (source_kind in ('BACKUP','RESTORE_DRILL')),
  source_id uuid not null,
  occurred_at timestamptz not null,
  log_month text not null check (log_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  line text not null check (length(line) between 10 and 500 and line !~ '[\x00-\x1f\x7f]'),
  created_at timestamptz not null default now(),
  appended_at timestamptz, doc_file_id text check (doc_file_id is null or doc_file_id ~ '^[A-Za-z0-9_-]{1,200}$'),
  doc_revision_id text check (doc_revision_id is null or doc_revision_id ~ '^[A-Za-z0-9_-]{1,200}$'),
  append_result text check (append_result in ('APPENDED','PRESENT')),
  unique (source_kind, source_id),
  check ((appended_at is null) = (doc_file_id is null) and (appended_at is null) = (doc_revision_id is null)
         and (appended_at is null) = (append_result is null)));
create index oplog_line_pending on bnx.oplog_line(occurred_at) where appended_at is null;

create function bnx.trg_oplog_line_write_once() returns trigger
language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if bnx.restore_mode() then return coalesce(new, old); end if;
  if tg_op = 'DELETE' then raise exception 'APPEND_ONLY: delete oplog_line' using errcode = 'P0409'; end if;
  if (new.line_id, new.source_kind, new.source_id, new.occurred_at, new.log_month, new.line, new.created_at)
     is distinct from (old.line_id, old.source_kind, old.source_id, old.occurred_at, old.log_month, old.line, old.created_at)
     or old.appended_at is not null then
    raise exception 'WRITE_ONCE: oplog_line %', old.line_id using errcode = 'P0409';
  end if;
  return new;
end $$;
create trigger t_write_once before update or delete on bnx.oplog_line for each row execute function bnx.trg_oplog_line_write_once();
insert into bnx.table_class values ('oplog_line','E');

create function bnx.oplog_code(p text) returns text
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select left(regexp_replace(coalesce(p, ''), '[^A-Za-z0-9_.:-]+', '_', 'g'), 60)
$$;

-- one line: "<YYYY-MM-DD HH:MI> <time zone> | <KIND> | <OUTCOME> | <facts> | ref <KIND>:<id>"; a fact that would carry an
-- excluded field is dropped (never the value)
create function bnx.oplog_add(p_kind text, p_id uuid, p_at timestamptz, p_outcome text, p_facts text) returns void
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare tz text := bnx.instance_tz(); f text := coalesce(p_facts, ''); ln text;
begin
  if cardinality(bnx.oplog_text_problems(f)) > 0 then f := 'details withheld (excluded field)'; end if;
  ln := to_char(p_at at time zone tz, 'YYYY-MM-DD HH24:MI') || ' ' || tz || ' | ' || p_kind || ' | ' || p_outcome || ' | '
        || coalesce(nullif(f, ''), '-') || ' | ref ' || p_kind || ':' || p_id;
  insert into bnx.oplog_line(source_kind, source_id, occurred_at, log_month, line)
  values (p_kind, p_id, p_at, bnx.instance_month(p_at), left(ln, 500)) on conflict (source_kind, source_id) do nothing;
end $$;

create function bnx.trg_oplog_backup_run() returns trigger
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare c jsonb := coalesce(new.manifest->'counts', '{}');
begin
  if bnx.restore_mode() then return new; end if;
  perform bnx.oplog_add('BACKUP', new.run_id, new.ended_at, new.outcome,
    concat_ws('; ', 'tier ' || new.tier, case when new.attempt is not null then 'attempt ' || new.attempt end,
              case when c ? 'originals' then format('originals %s (new %s, missing %s)', (c->>'originals')::int,
                                                    coalesce((c->>'originals_new')::int, 0), coalesce((c->>'originals_missing')::int, 0)) end,
              case when c ? 'documents' then 'documents ' || (c->>'documents')::int end,
              case when new.outcome = 'FAILED' then 'reason ' || bnx.oplog_code(new.failure_reason) end));
  return new;
end $$;
create trigger t_oplog after insert on bnx.backup_run for each row execute function bnx.trg_oplog_backup_run();

create function bnx.trg_oplog_restore_drill() returns trigger
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if bnx.restore_mode() then return new; end if;
  perform bnx.oplog_add('RESTORE_DRILL', new.drill_id, coalesce(new.ended_at, new.recorded_at), new.outcome,
    concat_ws('; ', 'backup ' || new.backup_run_id, case when new.duration_seconds is not null then round(new.duration_seconds) || ' s' end,
              case when new.outcome = 'FAIL' and cardinality(new.reasons) > 0
                   then 'reasons ' || (select string_agg(bnx.oplog_code(r), ',') from unnest(new.reasons[1:5]) r) end));
  return new;
end $$;
create trigger t_oplog after insert on bnx.restore_drill for each row execute function bnx.trg_oplog_restore_drill();

-- ---------- OPLOG_APPEND: the Executor appends the pending lines to their month Docs ----------
alter table bnx.exec_lease drop constraint exec_lease_job_kind_check;
alter table bnx.exec_lease add constraint exec_lease_job_kind_check check (job_kind in ('DOC_DISCOVER','DOC_PROCESS','IMPORT_PARSE',
  'INDEX_CONSUME','MAIL_EXACT_FETCH','MAIL_MOVE','REPORT_RENDER','INDEX_RENDER','T1_RENDER','BACKUP','EVIDENCE_VERIFY','RESTORE_DRILL',
  'BACKUP_MAINT','LOGO_ARCHIVE','OPLOG_APPEND'));

-- the result: lines [{line_id, result APPENDED|PRESENT|FAILED, doc_file_id, revision_id, reason}]. APPENDED and PRESENT (the
-- line was already in the Doc) bind the line once; FAILED keeps it pending for the next run.
create function bnx.wrk_oplog_appended(p_staging uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s record; x jsonb; lid uuid; n_ok int := 0; n_fail int := 0; n_skip int := 0; res jsonb;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select p.*, l.job_kind into s from bnx_intake.staging_payload p join bnx.exec_lease l on l.lease_id = p.lease_id where p.id = p_staging for update of p;
  if not found or s.stg_kind <> 'backup_recorded' or s.job_kind <> 'OPLOG_APPEND' then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if s.state in ('PROMOTED','REJECTED') then return jsonb_build_object('status', lower(s.state)); end if;
  if jsonb_typeof(s.payload->'lines') is distinct from 'array' then
    update bnx_intake.staging_payload set state = 'REJECTED' where id = p_staging;
    return jsonb_build_object('status', 'rejected', 'reason', 'LINES');
  end if;
  for x in select * from jsonb_array_elements(s.payload->'lines') loop
    begin lid := (x->>'line_id')::uuid; exception when others then lid := null; end;
    if x->>'result' in ('APPENDED','PRESENT') and coalesce(x->>'doc_file_id', '') ~ '^[A-Za-z0-9_-]{1,200}$'
       and coalesce(x->>'revision_id', '') ~ '^[A-Za-z0-9_-]{1,200}$' then
      update bnx.oplog_line set appended_at = now(), doc_file_id = x->>'doc_file_id', doc_revision_id = x->>'revision_id', append_result = x->>'result'
       where line_id = lid and appended_at is null;
      if found then n_ok := n_ok + 1; else n_skip := n_skip + 1; end if;
    else
      n_fail := n_fail + 1;
    end if;
  end loop;
  update bnx_intake.staging_payload set state = 'PROMOTED' where id = p_staging;
  res := jsonb_build_object('status', 'promoted', 'bound', n_ok, 'failed', n_fail, 'ignored', n_skip);
  return res;
end $$;

-- the pending lines (BR-AI-7): for the Owner's backup screen and for a host that reads the log
create function bnx.q_oplog_lines(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); lim int;
begin
  perform bnx.require(a, 0);
  begin lim := least(greatest(coalesce((q->>'limit')::int, 20), 1), 100); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'limit'); end;
  return jsonb_build_object('timezone', bnx.instance_tz(),
    'pending', (select count(*) from bnx.oplog_line where appended_at is null),
    'lines', coalesce((select jsonb_agg(jsonb_build_object('line_id', l.line_id, 'source_kind', l.source_kind, 'source_id', l.source_id,
        'log_month', l.log_month, 'line', l.line, 'appended', l.appended_at is not null, 'doc_file_id', l.doc_file_id) order by l.occurred_at desc)
      from (select * from bnx.oplog_line order by occurred_at desc limit lim) l), '[]'));
end $$;

-- ---------- MODIFY bnx.stage_jobs (9086): backup_recorded also from OPLOG_APPEND ----------
create or replace function bnx.stage_jobs(p_kind text) returns text[]
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case p_kind
    when 'doc_discovered' then array['DOC_DISCOVER'] when 'doc_validated' then array['DOC_PROCESS'] when 'doc_archived' then array['DOC_PROCESS']
    when 'doc_rows' then array['DOC_PROCESS','IMPORT_PARSE'] when 'index_consumed' then array['INDEX_CONSUME']
    when 'mail_fetched' then array[]::text[]                                                                          -- 9086
    when 'render_done' then array['REPORT_RENDER','INDEX_RENDER','T1_RENDER']
    when 'backup_recorded' then array['BACKUP','EVIDENCE_VERIFY','BACKUP_MAINT','LOGO_ARCHIVE','OPLOG_APPEND']        -- 9087
    when 'restore_drill_recorded' then array['RESTORE_DRILL']
    when 'tax_artifact' then array['T1_RENDER'] end
$$;

-- ---------- MODIFY bnx.wrk_promote_staged (9085): OPLOG_APPEND results go to wrk_oplog_appended ----------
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
  elsif s.stg_kind = 'backup_recorded' and s.job_kind = 'OPLOG_APPEND' then r := bnx.wrk_oplog_appended(p_staging);  -- 9087
  elsif s.stg_kind = 'backup_recorded' then r := bnx.wrk_backup_recorded(p_staging);     -- 9016 (BACKUP, EVIDENCE_VERIFY)
  elsif s.stg_kind = 'restore_drill_recorded' then r := bnx.wrk_restore_drill_recorded(p_staging);   -- 9016
  elsif s.stg_kind = 'render_done' and s.job_kind = 'REPORT_RENDER' then r := bnx.wrk_render_done(p_staging);   -- 9018
  else
    update bnx_intake.staging_payload set state = 'AWAITING_PROMOTER' where id = p_staging;   -- 9011c / 9014 / INDEX_RENDER / T1_RENDER
    return 'awaiting_promoter';
  end if;
  return lower(coalesce(r->>'status', 'promoted'));
end $$;

-- ---------- MODIFY bnx.exec_work_order (9086): OPLOG_APPEND work order ----------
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

-- ---------- MODIFY bnx.wrk_dispatch_watch (9086): a backstop tick also logs instruction expiry ----------
create or replace function bnx.wrk_dispatch_watch(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare at_ timestamptz; back boolean; st bnx.dispatcher_state; gap numeric; alerted boolean := false;
        bound interval := interval '3 hours 5 minutes';             -- BACKSTOP_HOURS + TICK_MINUTES (apps/worker/src/dispatch.js)
        delayed jsonb := '[]'; r record; expired int := 0;                                                           -- 9087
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
    expired := bnx.ri_housekeep(at_);                                                                                -- 9087
  end if;
  update bnx.dispatcher_state set last_tick_at = greatest(coalesce(last_tick_at, at_), at_), ticks = ticks + 1;
  for r in select w.id, w.enqueued_at from bnx.work_item w
            where (w.state = 'queued' or (w.state = 'leased' and w.lease_until < now())) and w.enqueued_at < at_ - bound
            order by w.id limit 100 loop
    perform bnx.notify('EXCEPTION', 'QUEUE_DELAYED:' || r.id, true,
      jsonb_build_object('kind', 'QUEUE_DELAYED', 'record_key', r.id::text, 'count', round(extract(epoch from at_ - r.enqueued_at) / 60)));
    delayed := delayed || to_jsonb(r.id);
  end loop;
  return jsonb_build_object('backstop', back, 'gap_minutes', gap, 'gap_alerted', alerted, 'delayed_items', delayed,
                            'instructions_expired', expired);                                                        -- 9087
end $$;

-- =====================================================================================================================
-- Part 5. Evidence citations (BR-AI-7: the log is never evidence; BR-GEN-4; AT-BR-HOST: an uncited tax claim is refused)
-- =====================================================================================================================
-- claim_kind figure: a ledger_version and at least one visible record; tax: at least one visible tax slip or tax document.
-- citations [{kind, id}]: kind ledger_version (id = the version number), statement, report_snapshot, tax_slip, tax_document;
-- operating_log and index_summary are refused as evidence. A record the actor cannot see answers NOT_AVAILABLE (as unknown).
create function bnx.q_citation_check(cred jsonb, q jsonb) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); ck text := q->>'claim_kind'; x jsonb; i int := 0; k text; rid uuid; lv bigint;
        cur_v bigint; probs jsonb := '[]'; has_lv boolean := false; has_rec boolean := false; has_tax boolean := false; refused boolean := false;
        tps uuid[]; classes text[]; tax_ok boolean := true; ok_ref boolean;
begin
  perform bnx.require(a, 0);
  if coalesce(ck, '') not in ('figure','tax') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'claim_kind'); end if;
  if jsonb_typeof(q->'citations') is distinct from 'array' or jsonb_array_length(q->'citations') > 50 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'citations'); end if;
  select version into cur_v from bnx.ledger_state;
  if a.channel = 'mcp' then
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
                                                and (a.channel <> 'mcp' or t.taxpayer_party_id = any(tps)))
      when 'tax_document' then tax_ok and exists (select 1 from bnx.tax_document t where t.id = rid
                                                    and (a.channel <> 'mcp' or (t.taxpayer_party_id = any(tps) and t.doc_class = any(classes)))) end;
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

-- =====================================================================================================================
-- Function scopes (MCP tool names) and grants
-- =====================================================================================================================
insert into bnx.function_scope(function_name, scope, legacy_read, legacy_propose, needs_ac_subset, note) values
  ('cmd_record_runtime_instructions', 'finance.draft', false, false, false, 'sys.instructions.record'),
  ('cmd_rollback_runtime_instructions', 'finance.draft', false, false, false, 'sys.instructions.rollback'),
  ('q_runtime_instructions', null, false, false, false, 'sys.instructions.status'),
  ('q_runtime_instructions_check', null, false, false, false, 'sys.instructions.check'),
  ('cmd_report_skill_copies', null, false, false, false, 'sys.skills.report_copies'),
  ('q_skill_copies', null, false, false, false, 'sys.skills.copies'),
  ('cmd_ai_session_start', null, false, false, false, 'sys.session.start'),
  ('cmd_ai_session_end', null, false, false, false, 'sys.session.end'),
  ('q_ai_sessions', null, false, false, false, 'sys.session.list'),
  ('q_oplog_entry_check', null, false, false, false, 'sys.oplog.check_entry'),
  ('q_oplog_lines', null, false, false, false, 'sys.oplog.lines'),
  ('q_citation_check', null, false, false, false, 'fin.evidence.check');

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_ai_session_end(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_ai_session_end","description":"End an AI work session after appending its end-of-session entry to the log: session_id, log_revision_id and log_export_sha256 of the log after your entry. An unchanged log is refused (LOG_NOT_WRITTEN). Changes no ledger data","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"log_export_sha256":{"description":"SHA-256 of the Doc's plain-text export after your entry","pattern":"^[0-9a-f]{64}$","type":"string"},"log_revision_id":{"description":"Drive revision id of the log Doc after your end-of-session entry","pattern":"^[A-Za-z0-9_-]{1,200}$","type":"string"},"session_id":{"description":"From sys.session.start","format":"uuid","type":"string"}},"required":["session_id","log_revision_id","log_export_sha256"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.session.end","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"curated","rest":"/api/v1/commands/ai_session_end","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_ai_session_start(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_ai_session_start","description":"Start an AI work session after reading the current month's operating log (BR-AI-7): log_month (YYYY-MM in the instance time zone), log_revision_id and log_export_sha256 of the Doc you read. Returns the session id and the earlier sessions that never ended, which you record in the log as unfinished. Changes no ledger data","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"log_export_sha256":{"description":"SHA-256 of the Doc's plain-text export you read","pattern":"^[0-9a-f]{64}$","type":"string"},"log_month":{"description":"Month of the log Doc you read (Balnexa_Daily_Log_YYYY-MM), in the instance time zone","pattern":"^[0-9]{4}-(0[1-9]|1[0-2])$","type":"string"},"log_revision_id":{"description":"Drive revision id of the log Doc you read","pattern":"^[A-Za-z0-9_-]{1,200}$","type":"string"}},"required":["log_month","log_revision_id","log_export_sha256"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.session.start","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"curated","rest":"/api/v1/commands/ai_session_start","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_decide_runtime_instructions(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_decide_runtime_instructions","description":"The Owner approves (activates) or rejects a runtime-instructions version waiting for approval: version, decision APPROVE or REJECT, optional note (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"decision":{},"note":{},"version":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.decide_runtime_instructions","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/decide_runtime_instructions","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_record_runtime_instructions(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_record_runtime_instructions","description":"Record a new version of the household's runtime-instructions Google Doc (BR-AI-2, BR-GEN-8): drive_file_id, drive_revision_id, export_sha256 (SHA-256 of the plain-text export), kind BASE or TEMPORARY (with expires_on, the date it ends), change_class ROUTINE or OWNER_APPROVAL, reason, issue_ref and tests (both required from an AI host). A ROUTINE version is active at once; an OWNER_APPROVAL version waits for the Owner in the app. Changes no ledger data","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"change_class":{"description":"Default ROUTINE; OWNER_APPROVAL waits for the Owner in the app","enum":["ROUTINE","OWNER_APPROVAL"],"type":"string"},"drive_file_id":{"description":"Drive file id of the runtime-instructions Doc","pattern":"^[A-Za-z0-9_-]{10,200}$","type":"string"},"drive_revision_id":{"description":"Drive revision id of the new version","pattern":"^[A-Za-z0-9_-]{1,200}$","type":"string"},"expires_on":{"description":"TEMPORARY only: the last day it applies (today to one year ahead)","format":"date","type":"string"},"export_sha256":{"description":"SHA-256 of its plain-text export","pattern":"^[0-9a-f]{64}$","type":"string"},"issue_ref":{"description":"The issue the change answers, e.g. #12; required from an AI host","pattern":"^(#[0-9]{1,7}|[A-Z][A-Z0-9]{1,15}-[0-9]{1,6})$","type":"string"},"kind":{"description":"Default BASE; a TEMPORARY version needs expires_on","enum":["BASE","TEMPORARY"],"type":"string"},"reason":{"maxLength":500,"minLength":1,"type":"string"},"tests":{"description":"The tests that cover the change; required from an AI host","maxLength":500,"minLength":1,"type":"string"}},"required":["drive_file_id","drive_revision_id","export_sha256","reason"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"sys.instructions.record","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"curated","rest":"/api/v1/commands/record_runtime_instructions","risk_class":"RC-DRAFT","scopes":["finance.draft"],"tier":1,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_report_skill_copies(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_report_skill_copies","description":"Report the Balnexa skill copies this AI host holds: copies [{name, version, sha256 of SKILL.md}]. Each released skill is IN_STEP, STALE or MISSING; other copies CANDIDATE, RETIRED_COPY or UNKNOWN. A mismatch is reported to the Owner. Changes no ledger data","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"copies":{"description":"Every Balnexa skill copy this host holds","items":{"properties":{"name":{"pattern":"^[a-z][a-z0-9-]{1,63}$","type":"string"},"sha256":{"description":"SHA-256 of the exact bytes of the copy's SKILL.md","pattern":"^[0-9a-f]{64}$","type":"string"},"version":{"pattern":"^[0-9]{1,4}\\.[0-9]{1,4}\\.[0-9]{1,4}$","type":"string"}},"required":["name","version","sha256"],"type":"object"},"maxItems":100,"type":"array"}},"required":["copies"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.skills.report_copies","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"curated","rest":"/api/v1/commands/report_skill_copies","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.cmd_rollback_runtime_instructions(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.cmd_rollback_runtime_instructions","description":"Return the runtime instructions to the version active before the current one, or to to_version (a version that was active before); reason is required. The prior revision id and export hash apply again. Changes no ledger data","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"required","input_schema":{"additionalProperties":true,"properties":{"reason":{"maxLength":500,"minLength":1,"type":"string"},"to_version":{"description":"A version that was active before; default: the one active before the current one","pattern":"^[0-9]{1,9}$","type":["integer","string"]}},"required":["reason"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"sys.instructions.rollback","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"curated","rest":"/api/v1/commands/rollback_runtime_instructions","risk_class":"RC-DRAFT","scopes":["finance.draft"],"tier":1,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_ai_sessions(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_ai_sessions","description":"The latest AI work sessions with host, start, log month and revision, and state (OPEN, ENDED, UNFINISHED)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"limit":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.session.list","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/ai_sessions","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_citation_check(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_citation_check","description":"Check the citations you mean to give before you state a figure (claim_kind figure: a ledger_version and a Balnexa record) or a tax claim (claim_kind tax: a tax slip or tax document). citations [{kind, id}] with kind ledger_version, statement, report_snapshot, tax_slip or tax_document. The operating log and an index summary are never evidence (REFUSED)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"citations":{"items":{"properties":{"id":{"description":"The ledger version number or the record id","maxLength":200,"type":"string"},"kind":{"description":"ledger_version, statement, report_snapshot, tax_slip or tax_document (operating_log and index_summary are refused as evidence)","type":"string"}},"required":["kind","id"],"type":"object"},"maxItems":50,"type":"array"},"claim_kind":{"enum":["figure","tax"],"type":"string"}},"required":["claim_kind","citations"],"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"fin.evidence.check","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"curated","rest":"/api/v1/queries/citation_check","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_oplog_entry_check(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_oplog_entry_check","description":"Check an end-of-session entry before you write it to the operating log: entry (text). It must have the parts Operating events, Current status, Open items, Unfinished work and Planned items, and hold no SIN, card or account number, phone number or address. Nothing is stored","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"entry":{"description":"The whole end-of-session entry you mean to append","maxLength":20000,"minLength":1,"type":"string"}},"required":["entry"],"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.oplog.check_entry","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"curated","rest":"/api/v1/queries/oplog_entry_check","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_oplog_lines(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_oplog_lines","description":"The result lines of unattended job runs (backup, restore drill) for the operating log, with their month and whether they are already in the month's Doc","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"limit":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.oplog.lines","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/oplog_lines","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_runtime_instructions(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_runtime_instructions","description":"The active runtime-instructions version (Drive revision id and export SHA-256), every recorded version with its state (ACTIVE, PENDING_OWNER, REJECTED, EXPIRED, INACTIVE), reason, issue and tests, and the latest events","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.instructions.status","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/runtime_instructions","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_runtime_instructions_check(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_runtime_instructions_check","description":"Check the runtime-instructions Doc you read before following it: drive_revision_id and export_sha256 of its plain-text export. MATCH only for the active version; STALE means the Doc changed after the active version was recorded (record a new version first); PENDING_OWNER means the Owner has not approved it; NONE_ACTIVE means no version is active","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"drive_revision_id":{"description":"Drive revision id of the runtime-instructions Doc you read","pattern":"^[A-Za-z0-9_-]{1,200}$","type":"string"},"export_sha256":{"description":"SHA-256 of its plain-text export","pattern":"^[0-9a-f]{64}$","type":"string"}},"required":["drive_revision_id","export_sha256"],"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.instructions.check","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"curated","rest":"/api/v1/queries/runtime_instructions_check","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_skill_copies(jsonb, jsonb) is $c${"channels":["pwa","mcp"],"core_function":"bnx.q_skill_copies","description":"The released Balnexa skills (name, version, status, SHA-256) and the latest skill-copy report of each AI host with each skill's status","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"sys.skills.copies","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/skill_copies","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
