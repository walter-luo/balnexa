-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9084_v2_backup_latest_only.sql -- BR V2.1 WP11: backup and restore (BR-BKP-1..6, BR-INT-6, BR-INST-1; finding V4-08,
-- plan rows V4-08 and V4-13; AT-BR-S12, AT-BR-S30, AT-BR-INT-6). docs/v2/WP11_Backup_Restore.md.
-- BR V2.1 §3.11 supersedes the Q16 7/5/12/7 tier model (31 logical points, tier rotation, oldest-year restoration): one latest
-- verified backup only, daily and unattended in the Toronto early morning, written to Drive by the restricted read-only backup
-- identity, verified (integrity and access controls) before it is published as the latest reference. A failed or unverified
-- run never displaces the last good reference. Missed runs are detected by the Worker, independently of the job.
-- Owner decision 2026-12-17 (decision card): after a new backup is verified and published, the backup it supersedes is moved
-- to the Drive trash (Google purges the trash after 30 days); only the latest stays. Backups recorded before this migration
-- (tiers DAILY, WEEKLY, MONTHLY) are never trashed or deleted: "existing backups are not authorized for deletion".
--   NEW bnx.backup_regime (append-only, class E; seeded v1): LATEST_ONLY, Neon mode NATIVE_ONLY (zero application copies in
--       Neon) or MANAGED (one latest verified Neon snapshot), superseded objects TRASH, max attempts per local date, stale
--       threshold, drill interval. cmd_set_backup_regime (Owner, PWA) changes the Neon mode only.
--   NEW bnx.backup_object_event (PUBLISHED, SUPERSEDED, TRASHED, TRASH_FAILED) and bnx.backup_neon_copy (CREATED, DELETED,
--       CREATE_FAILED, DELETE_FAILED): append-only, class E. Neither holds dump bytes: no dump table exists anywhere.
--   ALTER bnx.backup_run: tier LATEST (retain_until = infinity: retention is the regime's, not the object's); new columns
--       regime_version, attempt, access (the access check of the published object), manifest (counts and key ids of the
--       encrypted manifest that travels inside the artifact), manifest_sha256, object_sha256 (the Drive-reported SHA-256 of the
--       ciphertext).
--   NEW job kind BACKUP_MAINT (exec_lease check; stage_jobs backup_recorded): trashes superseded LATEST objects and keeps the
--       Neon copies at zero (NATIVE_ONLY) or one (MANAGED); its result is promoted by wrk_backup_maint_state.
--   MODIFY bnx.backup_tier (9016): every new run is LATEST; local date in the household time zone (DST-safe: dates, not hours).
--   MODIFY bnx.backup_key_prune_after (9016): a LATEST run needs its keys until 30 days after it was superseded; the reference's
--       manifest keys (originals vault) are needed while it is the reference.
--   MODIFY bnx.wrk_backup_due (9016): one verified point per local date with catch-up until local midnight; reasons
--       DONE_FOR_LOCAL_DATE, K2_RECIPIENTS_MISSING, ATTEMPTS_EXHAUSTED, NEON_EGRESS_BUDGET; returns the regime, the reference,
--       the attempt number and the monthly drill that is due. The tier gaps of the Neon branch tiers no longer exist.
--   MODIFY bnx.wrk_backup_recorded (9053): tier LATEST; a VERIFIED run needs the access check (owner only, no link sharing),
--       the manifest and the object SHA-256; publication supersedes the previous LATEST reference; BACKUP_MAINT results are
--       dispatched to wrk_backup_maint_state.
--   MODIFY bnx.exec_work_order (9083): BACKUP_MAINT work order. MODIFY bnx.stage_jobs (9083): backup_recorded also from
--       BACKUP_MAINT.
--   NEW bnx.bkp_originals (invoker, stable; bnx_backup): the Drive originals by hash that the backup copies, encrypted, into the
--       originals vault inside the exported snapshot of the dump (BR-BKP-3 independently recoverable original bytes).
--   NEW bnx.wrk_backup_watch (Worker backstop tick): distinct Owner alerts BACKUP_MISSED (a local date ended without any attempt),
--       BACKUP_DAY_FAILED (a local date ended with failed attempts only), BACKUP_STALE (reference older than the threshold),
--       DRILL_OVERDUE (no passing drill within the drill interval). The per-attempt alert BACKUP_FAILED stays (9016).
--   MODIFY bnx.q_backup_status (9016): regime, reference and its age, last success and last failure, pending results, missed
--       and failed local dates, monthly drill records with recovery age and drill time, retained objects under the regime.
-- Changed lines of each MODIFY are marked "-- 9084". Expand-only (the backup_run tier check is widened, not narrowed).
set role bnx_definer;

-- =====================================================================================================================
-- Part 1. Regime, events, backup_run columns, job kind
-- =====================================================================================================================
create table bnx.backup_regime(version int primary key check (version > 0),
  policy text not null check (policy in ('LATEST_ONLY')),
  neon_mode text not null check (neon_mode in ('NATIVE_ONLY','MANAGED')),
  superseded text not null check (superseded in ('TRASH')),
  max_attempts int not null check (max_attempts between 1 and 12),
  stale_hours int not null check (stale_hours between 24 and 240),
  drill_days int not null check (drill_days between 7 and 92),
  trash_grace_days int not null check (trash_grace_days between 0 and 60),
  note text not null check (length(note) between 3 and 300),
  declared_by uuid references bnx.member, effective_at timestamptz not null default now());
create trigger t_append_only before update or delete on bnx.backup_regime for each row execute function bnx.trg_append_only();
insert into bnx.backup_regime(version, policy, neon_mode, superseded, max_attempts, stale_hours, drill_days, trash_grace_days, note)
values (1, 'LATEST_ONLY', 'NATIVE_ONLY', 'TRASH', 4, 48, 31, 30,
        'BR V2.1 §3.11 latest verified only; Owner 2026-12-17: superseded backup to the Drive trash; Neon native-only by default');

create table bnx.backup_object_event(id bigint generated always as identity primary key,
  run_id uuid not null references bnx.backup_run,
  event text not null check (event in ('PUBLISHED','SUPERSEDED','TRASHED','TRASH_FAILED')),
  staging_id uuid references bnx_intake.staging_payload, superseded_by uuid references bnx.backup_run,
  reason text check (reason is null or length(reason) <= 120), at timestamptz not null default now(),
  check ((event = 'SUPERSEDED') = (superseded_by is not null)));
create index backup_object_event_run on bnx.backup_object_event(run_id, event);
create trigger t_append_only before update or delete on bnx.backup_object_event for each row execute function bnx.trg_append_only();

create table bnx.backup_neon_copy(id bigint generated always as identity primary key,
  run_id uuid references bnx.backup_run, snapshot_ref text not null check (snapshot_ref ~ '^[A-Za-z0-9._-]{1,80}$'),
  event text not null check (event in ('CREATED','DELETED','CREATE_FAILED','DELETE_FAILED')),
  staging_id uuid not null references bnx_intake.staging_payload, reason text check (reason is null or length(reason) <= 120),
  at timestamptz not null default now());
create trigger t_append_only before update or delete on bnx.backup_neon_copy for each row execute function bnx.trg_append_only();

insert into bnx.table_class values ('backup_regime','E'),('backup_object_event','E'),('backup_neon_copy','E');
insert into bnx.migration_seeded_table(table_name, seeded_by, note) values ('bnx.backup_regime', '9084', 'backup regime v1 (latest only, native-only)');

alter table bnx.backup_run drop constraint backup_run_tier_check;
alter table bnx.backup_run add constraint backup_run_tier_check check (tier in ('DAILY','WEEKLY','MONTHLY','LATEST'));
alter table bnx.backup_run add column regime_version int references bnx.backup_regime,
  add column attempt int check (attempt is null or attempt between 1 and 100),
  add column access jsonb, add column manifest jsonb,
  add column manifest_sha256 text check (manifest_sha256 is null or manifest_sha256 ~ '^[0-9a-f]{64}$'),
  add column object_sha256 text check (object_sha256 is null or object_sha256 ~ '^[0-9a-f]{64}$'),
  add constraint backup_run_latest_check check (tier <> 'LATEST' or (regime_version is not null and retain_until = 'infinity'
    and (outcome = 'FAILED' or (access is not null and manifest is not null and manifest_sha256 is not null and object_sha256 is not null))));

alter table bnx.exec_lease drop constraint exec_lease_job_kind_check;
alter table bnx.exec_lease add constraint exec_lease_job_kind_check check (job_kind in ('DOC_DISCOVER','DOC_PROCESS','IMPORT_PARSE',
  'INDEX_CONSUME','MAIL_EXACT_FETCH','MAIL_MOVE','REPORT_RENDER','INDEX_RENDER','T1_RENDER','BACKUP','EVIDENCE_VERIFY','RESTORE_DRILL',
  'BACKUP_MAINT'));

-- =====================================================================================================================
-- Part 2. Derived state
-- =====================================================================================================================
-- the regime in force at a time (the earliest version when none was in force yet)
create function bnx.backup_regime_at(p_at timestamptz default now()) returns bnx.backup_regime
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r from bnx.backup_regime r
   order by (r.effective_at <= p_at) desc, case when r.effective_at <= p_at then r.version else -r.version end desc limit 1
$$;

-- the published reference: the latest verified run (a FAILED run, a rejected result or a pending one never displaces it)
create function bnx.backup_reference() returns bnx.backup_run
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r from bnx.backup_run r where r.outcome = 'VERIFIED' order by r.started_at desc, r.recorded_at desc limit 1
$$;

-- when a verified run stopped being the reference (null while it is the reference)
create function bnx.backup_superseded_at(p_run uuid) returns timestamptz
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select min(n.started_at) from bnx.backup_run r join bnx.backup_run n on n.outcome = 'VERIFIED' and n.started_at > r.started_at
   where r.run_id = p_run and r.outcome = 'VERIFIED'
$$;

-- the LATEST runs whose object is still to be moved to the Drive trash (Owner 2026-12-17); runs of the earlier tiers never
create function bnx.backup_trash_due() returns setof bnx.backup_run
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r.* from bnx.backup_run r
   where r.tier = 'LATEST' and r.outcome = 'VERIFIED' and bnx.backup_superseded_at(r.run_id) is not null
     and not exists (select 1 from bnx.backup_object_event e where e.run_id = r.run_id and e.event = 'TRASHED')
   order by r.started_at
$$;

-- Neon snapshots Balnexa created and has not deleted (MANAGED mode keeps exactly the reference's)
create function bnx.backup_neon_live() returns table(run_id uuid, snapshot_ref text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select c.run_id, c.snapshot_ref from bnx.backup_neon_copy c
   where c.event = 'CREATED' and not exists (select 1 from bnx.backup_neon_copy d where d.snapshot_ref = c.snapshot_ref and d.event = 'DELETED')
$$;

-- BR-BKP-3 (9084): the Drive originals the backup copies, encrypted, into the originals vault. Read by bnx_backup inside the
-- exported snapshot of the dump (invoker rights, like bkp_header_facts). One entry per file hash; the Drive file id is the lowest
-- Drive origin of that hash (a mail attachment is archived to Drive and has a Drive origin too, 9083).
create function bnx.bkp_originals() returns jsonb
language sql stable set search_path = pg_catalog, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('file_sha256', encode(x.sha, 'hex'), 'size_bytes', x.size_bytes, 'media_type', x.media_type,
                                               'drive_file_id', x.ref) order by x.sha), '[]')
    from (select f.file_sha256 sha, max(f.size_bytes) size_bytes, min(f.media_type) media_type, min(o.origin_ref collate "C") ref
            from bnx.intake_file f join bnx.intake_file_origin o on o.batch_id = f.batch_id and o.file_sha256 = f.file_sha256
           where o.channel = 'drive' group by f.file_sha256) x
$$;

-- ---------- MODIFY bnx.backup_tier (9016) ----------
-- 9084: BR V2.1 §3.11 -- every new run is LATEST (one latest verified point; no tier rotation). The local date is the household
-- time zone's (DST-safe: a date, never an hour). Runs recorded before 9084 keep their tier and retain_until as history.
create or replace function bnx.backup_tier(p_at timestamptz) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('local_date', (p_at at time zone bnx.backup_local_tz())::date, 'tier', 'LATEST', 'retain_until', 'infinity')   -- 9084
$$;

-- ---------- MODIFY bnx.backup_key_prune_after (9016) ----------
-- 9084: a LATEST run needs its keys while it is the reference and for the trash grace after it was superseded; the manifest of
-- the reference names the keys of the originals vault, which stay needed while it is the reference. Earlier tiers: unchanged.
create or replace function bnx.backup_key_prune_after(p_key text) returns timestamptz
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case
    when exists (select 1 from bnx.backup_reference() ref where ref.run_id is not null and ref.manifest->'keys' ? p_key) then 'infinity'::timestamptz   -- 9084
    else (select max(case when r.tier = 'LATEST'                                                                                          -- 9084
                          then coalesce(bnx.backup_superseded_at(r.run_id) + make_interval(days => (bnx.backup_regime_at()).trash_grace_days),
                                        'infinity'::timestamptz)
                          else r.retain_until end)
            from bnx.backup_run r where (r.drill_key_id = p_key or r.owner_key_id = p_key) and (r.tier <> 'LATEST' or r.outcome = 'VERIFIED'))
  end
$$;

-- =====================================================================================================================
-- Part 3. Schedule, results, maintenance, watch (bnx_worker)
-- =====================================================================================================================
-- ---------- MODIFY bnx.wrk_backup_due (9016) ----------
-- Is a backup due now? One verified point per local date; the scheduler fires several times in the Toronto early morning and a
-- run may catch up until local midnight. A failed attempt is retried by the next firing, up to max_attempts per local date; the
-- daily off-provider dump stops when this month's Neon egress plus W would pass the backup egress budget (AT-NEON-03).
create or replace function bnx.wrk_backup_due(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare at_ timestamptz; t jsonb; pol jsonb; dest text := 'OFF_PROVIDER'; why text; eg bigint; cp bnx.cost_policy; okey text; dkey text;
        rg bnx.backup_regime; ref bnx.backup_run; fails int; drill jsonb;                                                       -- 9084
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  begin at_ := coalesce((p->>'now')::timestamptz, now()); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'now'); end;
  t := bnx.backup_tier(at_); pol := bnx.backup_policy(); rg := bnx.backup_regime_at(at_); ref := bnx.backup_reference();   -- 9084
  select * into cp from bnx.cost_policy order by version desc limit 1;
  select egress into eg from bnx.usage_month(bnx.billing_month(at_)) where project = 'neon';
  okey := bnx.backup_key_active('OWNER', at_); dkey := bnx.backup_key_active('DRILL', at_);
  select count(*) into fails from bnx.backup_run where local_date = (t->>'local_date')::date and outcome = 'FAILED';             -- 9084
  if exists (select 1 from bnx.backup_run where local_date = (t->>'local_date')::date and outcome = 'VERIFIED') then why := 'DONE_FOR_LOCAL_DATE';
  elsif okey is null or dkey is null then why := 'K2_RECIPIENTS_MISSING';
  elsif fails >= rg.max_attempts then why := 'ATTEMPTS_EXHAUSTED';                                                             -- 9084
  elsif coalesce(eg, 0) + coalesce((pol->>'wire_bytes')::bigint, 0) > cp.neon_egress_bytes * cp.neon_backup_egress_pct then     -- 9084: every day
    why := 'NEON_EGRESS_BUDGET';
  end if;
  -- 9084: the monthly restore drill of the reference is due when no drill passed within drill_days (BR-BKP-4)
  if ref.run_id is not null and not exists (select 1 from bnx.restore_drill d where d.outcome = 'PASS'
                                              and d.started_at > at_ - make_interval(days => rg.drill_days)) then
    drill := jsonb_build_object('backup_run_id', ref.run_id, 'local_date', ref.local_date);
  end if;
  return jsonb_build_object('due', why is null, 'reason', why, 'local_date', t->>'local_date', 'tier', t->>'tier',
    'policy', pol->>'policy', 'destination', dest, 'neon_egress_bytes', coalesce(eg, 0),
    'attempt', fails + 1, 'max_attempts', rg.max_attempts,                                                                    -- 9084
    'regime', jsonb_build_object('version', rg.version, 'policy', rg.policy, 'neon_mode', rg.neon_mode, 'superseded', rg.superseded),  -- 9084
    'reference', case when ref.run_id is not null then jsonb_build_object('run_id', ref.run_id, 'local_date', ref.local_date,          -- 9084
                   'object_name', ref.object_name, 'object_generation', ref.object_generation, 'started_at', ref.started_at) end,
    'drill_due', drill,                                                                                                       -- 9084
    'recipients', jsonb_build_object('owner_key_id', okey, 'owner_fingerprint_sha256', (select recipient_fingerprint from bnx.backup_key_registry where key_id = okey),
                                     'drill_key_id', dkey, 'drill_fingerprint_sha256', (select recipient_fingerprint from bnx.backup_key_registry where key_id = dkey)),
    'pg_dump_args', bnx.restore_preamble()->'pg_dump_args',
    'result_contract', 'tier LATEST (no retain_until); sizes in KiB (compressed_kib, wire_kib); object {generation, remote_sha256}; '   -- 9084
                       || 'access {ok, owner_only, link_sharing, permissions}; manifest {format, counts, keys}; manifest_sha256; attempt; '
                       || 'object name = bnx-vault-backups/<UTC yyyy/mm>/<run_id>.age, derived, never sent');
end $$;

-- ---------- MODIFY bnx.wrk_backup_recorded (9053) ----------
create or replace function bnx.wrk_backup_recorded(p_staging uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s record; pl jsonb; job text; t jsonb; why text; st timestamptz; en timestamptz; hf jsonb; ac text; aseq bigint; ahash text;
        live bytea; outc text; pol jsonb; ok_keys text[] := array['run_id','started_at','ended_at','local_date','tier','retain_until',
        'destination','outcome','failure_reason','object','sizes','dump_sha256','plaintext_sha256','header_sha256','tools','verify',
        'recipients','header','usage','attempt','access','manifest','manifest_sha256'];                                       -- 9084
        rg bnx.backup_regime; prev bnx.backup_run; mf jsonb; acc jsonb; att int;                                                -- 9084
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select p.*, l.job_kind into s from bnx_intake.staging_payload p join bnx.exec_lease l on l.lease_id = p.lease_id where p.id = p_staging for update of p;
  if not found or s.stg_kind <> 'backup_recorded' then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if s.state in ('PROMOTED','REJECTED') then return s.result; end if;
  if s.job_kind = 'EVIDENCE_VERIFY' then return bnx.wrk_evidence_state(p_staging); end if;
  if s.job_kind = 'BACKUP_MAINT' then return bnx.wrk_backup_maint_state(p_staging); end if;                                  -- 9084
  pl := s.payload;
  if not bnx.backup_payload_ok(pl) then
    perform bnx.notify('EXCEPTION', 'BACKUP_KEY_MATERIAL:' || p_staging, true, jsonb_build_object('kind', 'BACKUP_KEY_MATERIAL_IN_PAYLOAD', 'record_key', p_staging::text));
    return bnx.doc_reject(p_staging, 'KEY_MATERIAL_REFUSED');
  end if;
  if exists (select 1 from jsonb_object_keys(pl) k where k <> all(ok_keys))
     or (pl ? 'object' and (jsonb_typeof(pl->'object') <> 'object' or exists (select 1 from jsonb_object_keys(pl->'object') k where k not in ('generation','remote_sha256'))))   -- 9084
     or (pl ? 'sizes' and (jsonb_typeof(pl->'sizes') <> 'object' or exists (select 1 from jsonb_object_keys(pl->'sizes') k where k not in ('compressed_kib','wire_kib')))) then
    return bnx.doc_reject(p_staging, 'UNKNOWN_FIELD'); end if;
  begin
    st := (pl->>'started_at')::timestamptz; en := (pl->>'ended_at')::timestamptz;
    att := coalesce((pl->>'attempt')::int, 1);                                                                                 -- 9084
  exception when others then return bnx.doc_reject(p_staging, 'TIMES');
  end;
  if st is null or en is null or en < st or pl->>'run_id' !~ '^[0-9a-f-]{36}$' then return bnx.doc_reject(p_staging, 'TIMES_OR_RUN_ID'); end if;
  if exists (select 1 from bnx.backup_run where run_id = (pl->>'run_id')::uuid) then return bnx.doc_reject(p_staging, 'DUPLICATE_RUN'); end if;
  t := bnx.backup_tier(st); pol := bnx.backup_policy(); outc := pl->>'outcome'; rg := bnx.backup_regime_at(st);              -- 9084
  if outc not in ('VERIFIED','FAILED') then return bnx.doc_reject(p_staging, 'OUTCOME'); end if;
  if coalesce(pl->>'local_date', '') <> t->>'local_date' or coalesce(pl->>'tier', '') <> t->>'tier' then return bnx.doc_reject(p_staging, 'TIER_MISMATCH'); end if;
  -- 9084: retention belongs to the regime (latest only); a retain_until sent by an older Executor is ignored
  if outc = 'VERIFIED' then
    if coalesce(pl->>'destination', '') <> 'OFF_PROVIDER' then return bnx.doc_reject(p_staging, 'DESTINATION'); end if;
    if exists (select 1 from bnx.backup_run where local_date = (t->>'local_date')::date and outcome = 'VERIFIED') then
      perform bnx.notify('EXCEPTION', 'BACKUP_DUPLICATE_DATE:' || (t->>'local_date'), true, jsonb_build_object('kind', 'BACKUP_DUPLICATE_LOCAL_DATE', 'record_key', t->>'local_date'));
      return bnx.doc_reject(p_staging, 'DUPLICATE_LOCAL_DATE');
    end if;
    if bnx.backup_hex(pl->>'dump_sha256') is null or bnx.backup_hex(pl->>'plaintext_sha256') is null or bnx.backup_hex(pl->>'header_sha256') is null
       or bnx.backup_hex(pl#>>'{object,remote_sha256}') is null then                                                          -- 9084
      return bnx.doc_reject(p_staging, 'DIGESTS'); end if;
    -- UA §9.3 step 7: pg_dump major >= server major; pg_restore of the same major as pg_dump
    --   9053 (OD-BKP-B): a copy/1 backup (COPY inside the same exported snapshot, bnx_exec.copydump) names its client and the server
    if pl#>>'{tools,format}' = 'copy/1' then
      if bnx.backup_major(pl#>>'{tools,server}') is null or coalesce(pl#>>'{tools,client}', '') = ''
         or pl#>>'{tools,pg_dump}' is not null or pl#>>'{tools,pg_restore}' is not null then
        return bnx.doc_reject(p_staging, 'TOOL_MAJOR'); end if;
    elsif bnx.backup_major(pl#>>'{tools,pg_dump}') is null or bnx.backup_major(pl#>>'{tools,server}') is null
       or bnx.backup_major(pl#>>'{tools,pg_dump}') < bnx.backup_major(pl#>>'{tools,server}')
       or bnx.backup_major(pl#>>'{tools,pg_restore}') is distinct from bnx.backup_major(pl#>>'{tools,pg_dump}') then
      return bnx.doc_reject(p_staging, 'TOOL_MAJOR'); end if;
    -- K2 recipients: the Owner key and the drill key that were ACTIVE at the start, fingerprints equal to the registry
    if pl#>>'{recipients,owner_key_id}' is distinct from bnx.backup_key_active('OWNER', st)
       or pl#>>'{recipients,drill_key_id}' is distinct from bnx.backup_key_active('DRILL', st)
       or pl#>>'{recipients,owner_fingerprint_sha256}' is distinct from (select recipient_fingerprint from bnx.backup_key_registry where key_id = pl#>>'{recipients,owner_key_id}')
       or pl#>>'{recipients,drill_fingerprint_sha256}' is distinct from (select recipient_fingerprint from bnx.backup_key_registry where key_id = pl#>>'{recipients,drill_key_id}') then
      return bnx.doc_reject(p_staging, 'RECIPIENTS'); end if;
    -- step 8: re-downloaded, decrypted with the drill identity, pg_restore --list (copy check for copy/1), hash compare
    if coalesce((pl#>>'{verify,redownload_sha256_equal}')::boolean, false) is not true
       or coalesce((pl #>> (case when pl#>>'{tools,format}' = 'copy/1' then '{verify,copy_check_ok}'::text[] else '{verify,pg_restore_list_ok}'::text[] end))::boolean, false) is not true
       or pl#>>'{verify,decrypted_with}' is distinct from pl#>>'{recipients,drill_key_id}' then
      return bnx.doc_reject(p_staging, 'NOT_VERIFIED'); end if;
    -- 9084 (BR-BKP-4): access controls verified before publication -- owner only, no link or domain sharing
    acc := pl->'access';
    if jsonb_typeof(acc) is distinct from 'object' or acc->'ok' is distinct from 'true'::jsonb or acc->'owner_only' is distinct from 'true'::jsonb
       or acc->'link_sharing' is distinct from 'false'::jsonb then
      perform bnx.notify('EXCEPTION', 'BACKUP_ACCESS:' || (t->>'local_date'), true, jsonb_build_object('kind', 'BACKUP_ACCESS_NOT_VERIFIED', 'record_key', t->>'local_date'));
      return bnx.doc_reject(p_staging, 'ACCESS'); end if;
    -- 9084 (BR-BKP-3): the manifest travels encrypted inside the artifact; the database keeps its digest, counts and key ids
    mf := pl->'manifest';
    if jsonb_typeof(mf) is distinct from 'object' or mf->>'format' is distinct from 'bnx-backup-manifest/1' or jsonb_typeof(mf->'counts') is distinct from 'object'
       or jsonb_typeof(mf->'keys') is distinct from 'array' or bnx.backup_hex(pl->>'manifest_sha256') is null
       or exists (select 1 from jsonb_object_keys(mf) k where k not in ('format','counts','keys'))
       or exists (select 1 from jsonb_each(mf->'counts') c where jsonb_typeof(c.value) <> 'number')
       or exists (select 1 from jsonb_array_elements(mf->'keys') k where jsonb_typeof(k) <> 'string' or not exists (select 1 from bnx.backup_key_registry r where r.key_id = k #>> '{}')) then
      return bnx.doc_reject(p_staging, 'MANIFEST'); end if;
    hf := pl->'header';
    if jsonb_typeof(hf) is distinct from 'object' or hf->>'format' is distinct from 'bnx-backup-header-facts/1'
       or jsonb_typeof(hf->'tables') is distinct from 'object' or jsonb_typeof(hf->'migrations') is distinct from 'array'
       or jsonb_typeof(hf->'audit_head') is distinct from 'object' then
      return bnx.doc_reject(p_staging, 'HEADER'); end if;
    -- anchor (R-11): the live chain must hold the recorded head hash at the recorded seq
    aseq := (hf#>>'{audit_head,seq}')::bigint; ahash := hf#>>'{audit_head,hash}';
    if aseq = 0 then ac := 'EMPTY_CHAIN';
    else
      select hash into live from bnx_audit.audit_event where seq = aseq;
      ac := case when live is not null and encode(live, 'hex') = ahash then 'MATCH' else 'MISMATCH' end;
    end if;
    if ac = 'MISMATCH' then
      perform bnx.notify('EXCEPTION', 'AUDIT_ANCHOR_MISMATCH:' || (pl->>'run_id'), true, jsonb_build_object('kind', 'AUDIT_ANCHOR_MISMATCH', 'record_key', pl->>'run_id'));
    end if;
  else
    if coalesce(pl->>'failure_reason', '') = '' then return bnx.doc_reject(p_staging, 'FAILURE_REASON'); end if;
  end if;
  perform pg_advisory_xact_lock(hashtext('bnx.backup_reference'));                                                            -- 9084
  prev := bnx.backup_reference();                                                                                             -- 9084
  begin
    insert into bnx.backup_run(run_id, staging_id, started_at, ended_at, local_date, tier, retain_until, policy, destination, outcome, failure_reason,
      object_name, object_generation, dump_sha256, plaintext_sha256, header_file_sha256, compressed_bytes, wire_bytes, pg_dump_version,
      pg_restore_version, server_version, owner_key_id, drill_key_id, header_facts, header_facts_sha256, migrations_sha256, ledger_version,
      anchor_seq, anchor_hash, anchor_check, regime_version, attempt, access, manifest, manifest_sha256, object_sha256)     -- 9084
    values ((pl->>'run_id')::uuid, p_staging, st, en, (t->>'local_date')::date, t->>'tier', 'infinity',                      -- 9084
      pol->>'policy', 'OFF_PROVIDER', outc, case when outc = 'FAILED' then left(pl->>'failure_reason', 200) end,
      case when outc = 'VERIFIED' then bnx.backup_object_name(st, (pl->>'run_id')::uuid) end, pl#>>'{object,generation}', pl->>'dump_sha256',
      pl->>'plaintext_sha256', pl->>'header_sha256',
      (pl#>>'{sizes,compressed_kib}')::bigint * 1024, (pl#>>'{sizes,wire_kib}')::bigint * 1024,
      case when pl#>>'{tools,format}' = 'copy/1' then 'copy/1 ' || left(pl#>>'{tools,client}', 60) else pl#>>'{tools,pg_dump}' end, pl#>>'{tools,pg_restore}',
      pl#>>'{tools,server}', pl#>>'{recipients,owner_key_id}', pl#>>'{recipients,drill_key_id}', hf, case when hf is not null then bnx.h(hf::text) end,
      case when hf is not null then bnx.h((hf->'migrations')::text) end, (hf->>'ledger_version')::bigint, aseq, ahash, ac,
      rg.version, att, case when outc = 'VERIFIED' then acc end, case when outc = 'VERIFIED' then mf end,                     -- 9084
      case when outc = 'VERIFIED' then pl->>'manifest_sha256' end, case when outc = 'VERIFIED' then pl#>>'{object,remote_sha256}' end);
  exception when check_violation or not_null_violation or foreign_key_violation or invalid_text_representation or numeric_value_out_of_range then
    return bnx.doc_reject(p_staging, 'VALIDATION_FAILED');
  end;
  if outc = 'FAILED' then
    perform bnx.notify('EXCEPTION', 'BACKUP_FAILED:' || (t->>'local_date'), true, jsonb_build_object('kind', 'BACKUP_FAILED', 'record_key', t->>'local_date'));
    if pl->>'failure_reason' like 'ACCESS%' then                                                                              -- 9084
      perform bnx.notify('EXCEPTION', 'BACKUP_ACCESS:' || (t->>'local_date'), true, jsonb_build_object('kind', 'BACKUP_ACCESS_NOT_VERIFIED', 'record_key', t->>'local_date'));
    end if;
  else                                                                                                                        -- 9084
    -- publication: the new reference; the previous LATEST reference is superseded (its object goes to the trash via BACKUP_MAINT)
    insert into bnx.backup_object_event(run_id, event, staging_id) values ((pl->>'run_id')::uuid, 'PUBLISHED', p_staging);
    if prev.run_id is not null and prev.tier = 'LATEST' and prev.started_at < st then
      insert into bnx.backup_object_event(run_id, event, staging_id, superseded_by) values (prev.run_id, 'SUPERSEDED', p_staging, (pl->>'run_id')::uuid);
    end if;
    if coalesce((mf#>>'{counts,originals_missing}')::int, 0) > 0 then
      perform bnx.notify('EXCEPTION', 'BACKUP_ORIGINALS_INCOMPLETE:' || (t->>'local_date'), true,
        jsonb_build_object('kind', 'BACKUP_ORIGINALS_INCOMPLETE', 'record_key', t->>'local_date'));
    end if;
  end if;
  -- a policy switch is an alert (AT-BKP-13); P-D is raised to the Owner
  if outc = 'VERIFIED' and (bnx.backup_policy()->>'policy') <> (pol->>'policy') then
    perform bnx.notify('EXCEPTION', 'BACKUP_POLICY:' || (bnx.backup_policy()->>'policy') || ':' || (t->>'local_date'), true,
      jsonb_build_object('kind', 'BACKUP_POLICY_CHANGED', 'record_key', bnx.backup_policy()->>'policy'));
  end if;
  if pl ? 'usage' then perform bnx.usage_insert(pl->'usage' || jsonb_build_object('job', 'BACKUP')); end if;
  return bnx.doc_done(p_staging, jsonb_build_object('status', 'PROMOTED', 'run_id', pl->>'run_id', 'outcome', outc, 'tier', t->>'tier',
    'policy', pol->>'policy', 'anchor_check', ac,
    'published', outc = 'VERIFIED', 'superseded', case when outc = 'VERIFIED' and prev.tier = 'LATEST' and prev.started_at < st then prev.run_id end));   -- 9084
end $$;

-- BACKUP_MAINT result (9084). Trash only what the work order listed: superseded LATEST objects (never a run of the earlier tiers);
-- Neon copies: CREATED only for the reference in MANAGED mode; DELETED for any snapshot Balnexa created, or for a "bnx-app-"
-- snapshot found at the provider (reconciliation: no extra Neon copies).
create function bnx.wrk_backup_maint_state(p_staging uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s record; pl jsonb; x jsonb; rid uuid; ref bnx.backup_run; rg bnx.backup_regime; n_t int := 0; n_f int := 0; n_c int := 0; n_d int := 0;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select p.*, l.job_kind into s from bnx_intake.staging_payload p join bnx.exec_lease l on l.lease_id = p.lease_id where p.id = p_staging for update of p;
  if not found or s.stg_kind <> 'backup_recorded' or s.job_kind <> 'BACKUP_MAINT' then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if s.state in ('PROMOTED','REJECTED') then return s.result; end if;
  pl := s.payload;
  if exists (select 1 from jsonb_object_keys(pl) k where k not in ('started_at','ended_at','trash','neon','usage'))
     or jsonb_typeof(coalesce(pl->'trash', '[]')) <> 'array' or jsonb_typeof(coalesce(pl->'neon', '[]')) <> 'array' then
    return bnx.doc_reject(p_staging, 'UNKNOWN_FIELD'); end if;
  ref := bnx.backup_reference(); rg := bnx.backup_regime_at();
  -- every trash result must name a superseded LATEST run that is still due (a run of the earlier tiers is never touched)
  for x in select * from jsonb_array_elements(coalesce(pl->'trash', '[]')) loop
    begin rid := (x->>'run_id')::uuid; exception when others then return bnx.doc_reject(p_staging, 'TRASH_ITEM'); end;
    if x->>'result' not in ('TRASHED','TRASH_FAILED') or not exists (select 1 from bnx.backup_trash_due() d where d.run_id = rid) then
      perform bnx.notify('EXCEPTION', 'BACKUP_TRASH_REFUSED:' || p_staging, true, jsonb_build_object('kind', 'BACKUP_TRASH_REFUSED', 'record_key', x->>'run_id'));
      return bnx.doc_reject(p_staging, 'TRASH_NOT_DUE');
    end if;
  end loop;
  for x in select * from jsonb_array_elements(coalesce(pl->'neon', '[]')) loop
    if x->>'op' not in ('CREATED','DELETED','CREATE_FAILED','DELETE_FAILED') or coalesce(x->>'snapshot_ref', '') !~ '^[A-Za-z0-9._-]{1,80}$' then
      return bnx.doc_reject(p_staging, 'NEON_ITEM'); end if;
    if x->>'op' in ('CREATED','CREATE_FAILED') and (rg.neon_mode <> 'MANAGED' or x->>'run_id' is distinct from ref.run_id::text) then
      return bnx.doc_reject(p_staging, 'NEON_NOT_MANAGED'); end if;
  end loop;
  for x in select * from jsonb_array_elements(coalesce(pl->'trash', '[]')) loop
    insert into bnx.backup_object_event(run_id, event, staging_id, reason) values ((x->>'run_id')::uuid, x->>'result', p_staging, left(x->>'reason', 120));
    if x->>'result' = 'TRASHED' then n_t := n_t + 1;
    else
      n_f := n_f + 1;
      perform bnx.notify('EXCEPTION', 'BACKUP_TRASH_FAILED:' || (x->>'run_id') || ':' || current_date, true,
        jsonb_build_object('kind', 'BACKUP_TRASH_FAILED', 'record_key', x->>'run_id'));
    end if;
  end loop;
  for x in select * from jsonb_array_elements(coalesce(pl->'neon', '[]')) loop
    insert into bnx.backup_neon_copy(run_id, snapshot_ref, event, staging_id, reason)
    values (case when x->>'op' in ('CREATED','CREATE_FAILED') then ref.run_id
                 else (select c.run_id from bnx.backup_neon_copy c where c.snapshot_ref = x->>'snapshot_ref' and c.event = 'CREATED' limit 1) end,
            x->>'snapshot_ref', x->>'op', p_staging, left(x->>'reason', 120));
    if x->>'op' = 'CREATED' then n_c := n_c + 1; elsif x->>'op' = 'DELETED' then n_d := n_d + 1;
    else
      perform bnx.notify('EXCEPTION', 'BACKUP_NEON_COPY:' || (x->>'op') || ':' || current_date, true,
        jsonb_build_object('kind', 'BACKUP_NEON_COPY_FAILED', 'record_key', x->>'op'));
    end if;
  end loop;
  if pl ? 'usage' then perform bnx.usage_insert(pl->'usage' || jsonb_build_object('job', 'BACKUP')); end if;
  return bnx.doc_done(p_staging, jsonb_build_object('status', 'PROMOTED', 'trashed', n_t, 'trash_failed', n_f, 'neon_created', n_c, 'neon_deleted', n_d,
    'neon_live', (select count(*) from bnx.backup_neon_live())));
end $$;

-- Missed-run watch (BR-BKP-2, BR-BKP-4): run by the Worker on its backstop tick, independently of the backup job and of any
-- device or session. Distinct, idempotent Owner alerts (dedupe keys): BACKUP_MISSED:<date> (a local date of the regime ended
-- without any attempt), BACKUP_DAY_FAILED:<date> (it ended with failed attempts only), BACKUP_STALE:<run> (the reference is
-- older than stale_hours, or none exists stale_hours after the regime began), DRILL_OVERDUE:<yyyy-mm> (no passing drill
-- within drill_days of a reference). Looks back at most 14 local dates.
create function bnx.wrk_backup_watch(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare at_ timestamptz; tz text := bnx.backup_local_tz(); today date; d date; rg bnx.backup_regime; ref bnx.backup_run; first_ date;
        missed date[] := '{}'; failed date[] := '{}'; stale boolean := false; overdue boolean := false; age numeric;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  begin at_ := coalesce((p->>'now')::timestamptz, now()); exception when others then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'now'); end;
  rg := bnx.backup_regime_at(at_); ref := bnx.backup_reference();
  today := (at_ at time zone tz)::date;
  first_ := greatest((rg.effective_at at time zone tz)::date, today - 14);
  if bnx.backup_key_active('OWNER', at_) is not null and bnx.backup_key_active('DRILL', at_) is not null then
    -- K2 keys are a precondition of any run (K2_RECIPIENTS_MISSING is reported by wrk_backup_due and q_backup_status)
    first_ := greatest(first_, (select (min(e.at) at time zone tz)::date from bnx.backup_key_event e where e.event = 'ACTIVATED'));
    d := first_;
    while d < today loop
      if not exists (select 1 from bnx.backup_run r where r.local_date = d and r.outcome = 'VERIFIED') then
        if exists (select 1 from bnx.backup_run r where r.local_date = d and r.outcome = 'FAILED') then
          failed := failed || d;
          perform bnx.notify('EXCEPTION', 'BACKUP_DAY_FAILED:' || d, true, jsonb_build_object('kind', 'BACKUP_DAY_FAILED', 'record_key', d::text));
        else
          missed := missed || d;
          perform bnx.notify('EXCEPTION', 'BACKUP_MISSED:' || d, true, jsonb_build_object('kind', 'BACKUP_MISSED', 'record_key', d::text));
        end if;
      end if;
      d := d + 1;
    end loop;
  end if;
  if ref.run_id is not null then
    age := round(extract(epoch from at_ - ref.started_at) / 3600, 1);
    if age > rg.stale_hours then
      stale := true;
      perform bnx.notify('EXCEPTION', 'BACKUP_STALE:' || ref.run_id, true, jsonb_build_object('kind', 'BACKUP_STALE', 'record_key', ref.local_date::text));
    end if;
    if ref.started_at < at_ - make_interval(days => rg.drill_days)
       or (select min(r.started_at) from bnx.backup_run r where r.outcome = 'VERIFIED') < at_ - make_interval(days => rg.drill_days) then
      if not exists (select 1 from bnx.restore_drill x where x.outcome = 'PASS' and x.started_at > at_ - make_interval(days => rg.drill_days)) then
        overdue := true;
        perform bnx.notify('EXCEPTION', 'DRILL_OVERDUE:' || to_char(at_ at time zone tz, 'YYYY-MM'), true,
          jsonb_build_object('kind', 'DRILL_OVERDUE', 'record_key', to_char(at_ at time zone tz, 'YYYY-MM')));
      end if;
    end if;
  elsif at_ > rg.effective_at + make_interval(hours => rg.stale_hours) then
    stale := true;
    perform bnx.notify('EXCEPTION', 'BACKUP_STALE:none:' || rg.version, true, jsonb_build_object('kind', 'BACKUP_STALE', 'record_key', 'none'));
  end if;
  return jsonb_build_object('local_date', today, 'checked_from', first_, 'missed', to_jsonb(missed), 'day_failed', to_jsonb(failed),
    'stale', stale, 'reference_age_hours', age, 'drill_overdue', overdue);
end $$;

-- ---------- MODIFY bnx.stage_jobs (9083) ----------
create or replace function bnx.stage_jobs(p_kind text) returns text[]
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case p_kind
    when 'doc_discovered' then array['DOC_DISCOVER'] when 'doc_validated' then array['DOC_PROCESS'] when 'doc_archived' then array['DOC_PROCESS']
    when 'doc_rows' then array['DOC_PROCESS','IMPORT_PARSE'] when 'index_consumed' then array['INDEX_CONSUME']
    when 'mail_fetched' then array['MAIL_EXACT_FETCH'] when 'render_done' then array['REPORT_RENDER','INDEX_RENDER','T1_RENDER']
    when 'backup_recorded' then array['BACKUP','EVIDENCE_VERIFY','BACKUP_MAINT']   -- 9084
    when 'restore_drill_recorded' then array['RESTORE_DRILL']
    when 'tax_artifact' then array['T1_RENDER'] end
$$;

-- ---------- MODIFY bnx.exec_work_order (9083) ----------
create or replace function bnx.exec_work_order(p_kind text, p_item text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s bnx.report_snapshot; rows_ jsonb; rt text; due jsonb; r bnx.backup_run; sid uuid; rid uuid;
        did uuid; d bnx_doc.document_discovery; st text; sc bnx_doc.document_scan; step text; mref text; mprov text;     -- 9025
        src record; cur record; parts text[];                                                                        -- 9083: no MAIL_MOVE locals
        rg bnx.backup_regime;                                                                                        -- 9084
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
-- Part 4. Owner command and status
-- =====================================================================================================================
-- a new regime version: the Owner chooses the Neon mode (BR-BKP-1: latest verified copy in Neon, or native-only with zero
-- application copies). Everything else of the regime is fixed by BR V2.1 §3.11 and the Owner decision of 2026-12-17.
create function bnx.cmd_set_backup_regime(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); cur bnx.backup_regime; v int;
begin
  perform bnx.backup_owner(a);
  perform pg_advisory_xact_lock(hashtext('bnx.backup_regime'));
  if exists (select 1 from jsonb_object_keys(cmd) k where k not in ('neon_mode','note','idempotency_key')) then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'only the Neon mode and a note may change'); end if;
  if coalesce(cmd->>'neon_mode', '') not in ('NATIVE_ONLY','MANAGED') then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'neon_mode'); end if;
  if coalesce(cmd->>'note', '') = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'note'); end if;
  select * into cur from bnx.backup_regime order by version desc limit 1;
  if cur.neon_mode = cmd->>'neon_mode' then return jsonb_build_object('version', cur.version, 'neon_mode', cur.neon_mode, 'changed', false); end if;
  begin
    insert into bnx.backup_regime(version, policy, neon_mode, superseded, max_attempts, stale_hours, drill_days, trash_grace_days, note, declared_by)
    values (cur.version + 1, cur.policy, cmd->>'neon_mode', cur.superseded, cur.max_attempts, cur.stale_hours, cur.drill_days, cur.trash_grace_days,
            cmd->>'note', a.member_id) returning version into v;
  exception when check_violation or not_null_violation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'regime');
  end;
  perform bnx.audit(a, 'set_backup_regime', jsonb_build_object('version', v, 'neon_mode', cmd->>'neon_mode'), cmd, null);
  return jsonb_build_object('version', v, 'neon_mode', cmd->>'neon_mode', 'changed', true);
end $$;

-- ---------- MODIFY bnx.q_backup_status (9016) ----------
create or replace function bnx.q_backup_status(cred jsonb, q jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); lim int := least(greatest(coalesce((q->>'limit')::int, 25), 1), 200); last bnx.backup_run;
        ext bnx.audit_verification; rg bnx.backup_regime; fl bnx.backup_run; tz text := bnx.backup_local_tz(); today date;     -- 9084
begin
  perform bnx.backup_reader(a);
  select * into last from bnx.backup_run where outcome = 'VERIFIED' order by started_at desc limit 1;
  select * into ext from bnx.audit_verification where source = 'EXTERNAL_VERIFIER' order by verified_at desc, id desc limit 1;
  rg := bnx.backup_regime_at(); today := (now() at time zone tz)::date;                                                       -- 9084
  select * into fl from bnx.backup_run where outcome = 'FAILED' order by started_at desc limit 1;                             -- 9084
  return jsonb_build_object(
    'policy', bnx.backup_policy(),
    'regime', jsonb_build_object('version', rg.version, 'policy', rg.policy, 'neon_mode', rg.neon_mode, 'superseded', rg.superseded,   -- 9084
                                 'max_attempts', rg.max_attempts, 'stale_hours', rg.stale_hours, 'drill_days', rg.drill_days,
                                 'effective_at', rg.effective_at),
    'reference', case when last.run_id is not null then jsonb_build_object('run_id', last.run_id, 'local_date', last.local_date,      -- 9084
                   'tier', last.tier, 'started_at', last.started_at, 'age_hours', round(extract(epoch from now() - last.started_at) / 3600, 1),
                   'stale', extract(epoch from now() - last.started_at) / 3600 > rg.stale_hours, 'object_name', last.object_name,
                   'object_sha256', last.object_sha256, 'manifest_sha256', last.manifest_sha256,
                   'access', last.access, 'manifest', last.manifest, 'restorable', bnx.backup_restorable(last.run_id)) end,
    'last_success_at', last.started_at,                                                                                       -- 9084
    'last_failure', case when fl.run_id is not null then jsonb_build_object('local_date', fl.local_date, 'at', fl.started_at, 'reason', fl.failure_reason) end,   -- 9084
    'pending', (select count(*) from bnx_intake.staging_payload p join bnx.exec_lease l on l.lease_id = p.lease_id                   -- 9084
                 where l.job_kind = 'BACKUP' and p.state in ('STAGED','AWAITING_PROMOTER')),
    'today', jsonb_build_object('local_date', today, 'verified', exists (select 1 from bnx.backup_run r where r.local_date = today and r.outcome = 'VERIFIED'),   -- 9084
                                'failed_attempts', (select count(*) from bnx.backup_run r where r.local_date = today and r.outcome = 'FAILED')),
    'missed_or_failed_dates', coalesce((select jsonb_agg(jsonb_build_object('local_date', x.ld, 'kind', x.k) order by x.ld desc)         -- 9084
        from (select (n.minimal_metadata->>'record_key') ld, n.minimal_metadata->>'kind' k from bnx_intake.notification n
               where n.kind = 'EXCEPTION' and n.minimal_metadata->>'kind' in ('BACKUP_MISSED','BACKUP_DAY_FAILED')
               order by n.created_at desc limit 31) x), '[]'),
    'retained_objects', (select count(*) from bnx.backup_run r where r.outcome = 'VERIFIED'                                          -- 9084
                           and case when r.tier = 'LATEST' then not exists (select 1 from bnx.backup_object_event e where e.run_id = r.run_id and e.event = 'TRASHED')
                                    else r.retain_until > now() end),
    'neon_copies', (select count(*) from bnx.backup_neon_live()),                                                              -- 9084
    'runs', coalesce((select jsonb_agg(x order by x->>'started_at' desc) from (
        select jsonb_build_object('run_id', r.run_id, 'local_date', r.local_date, 'tier', r.tier, 'retain_until', r.retain_until, 'policy', r.policy,
          'outcome', r.outcome, 'failure_reason', r.failure_reason, 'object_name', r.object_name, 'compressed_bytes', r.compressed_bytes,
          'wire_bytes', r.wire_bytes, 'ledger_version', r.ledger_version, 'anchor', jsonb_build_object('seq', r.anchor_seq, 'hash', r.anchor_hash, 'check', r.anchor_check),
          'owner_key_id', r.owner_key_id, 'drill_key_id', r.drill_key_id, 'pg_dump', r.pg_dump_version, 'server', r.server_version,
          'restorable', bnx.backup_restorable(r.run_id), 'started_at', r.started_at,
          'attempt', r.attempt, 'object_state', case when r.outcome <> 'VERIFIED' then null                                        -- 9084
             when exists (select 1 from bnx.backup_object_event e where e.run_id = r.run_id and e.event = 'TRASHED') then 'TRASHED'
             when bnx.backup_superseded_at(r.run_id) is not null then 'SUPERSEDED' else 'REFERENCE' end) x
          from bnx.backup_run r order by r.started_at desc limit lim) y), '[]'),
    'drills', coalesce((select jsonb_agg(jsonb_build_object('drill_id', d.drill_id, 'backup_run_id', d.backup_run_id, 'kind', d.kind, 'target', d.target,
          'outcome', d.outcome, 'reasons', to_jsonb(d.reasons), 'decrypt_key_id', d.decrypt_key_id, 'duration_seconds', d.duration_seconds,
          'recovery_age_hours', round(extract(epoch from d.started_at - b.started_at) / 3600, 1),                                 -- 9084
          'at', d.recorded_at) order by d.recorded_at desc)
          from (select * from bnx.restore_drill order by recorded_at desc limit lim) d join bnx.backup_run b on b.run_id = d.backup_run_id), '[]'),
    'drill_months', coalesce((select jsonb_agg(jsonb_build_object('month', m.mo, 'drills', m.n, 'passed', m.p, 'last_outcome', m.lo,   -- 9084
          'last_duration_seconds', m.ld, 'last_recovery_age_hours', m.lr) order by m.mo desc)
        from (select to_char(d.started_at at time zone tz, 'YYYY-MM') mo, count(*) n, count(*) filter (where d.outcome = 'PASS') p,
                     (array_agg(d.outcome order by d.started_at desc))[1] lo, (array_agg(d.duration_seconds order by d.started_at desc))[1] ld,
                     (array_agg(round(extract(epoch from d.started_at - b.started_at) / 3600, 1) order by d.started_at desc))[1] lr
                from bnx.restore_drill d join bnx.backup_run b on b.run_id = d.backup_run_id group by 1 order by 1 desc limit 24) m), '[]'),
    'keys', coalesce((select jsonb_agg(jsonb_build_object('key_id', k.key_id, 'role', k.role, 'recipient_fingerprint', k.recipient_fingerprint,
          'state', bnx.backup_key_state(k.key_id), 'prune_after', bnx.backup_key_prune_after(k.key_id),
          'retained_runs', (select count(*) from bnx.backup_run r where (r.drill_key_id = k.key_id or r.owner_key_id = k.key_id) and r.outcome = 'VERIFIED'   -- 9084
                              and case when r.tier = 'LATEST' then not exists (select 1 from bnx.backup_object_event e where e.run_id = r.run_id and e.event = 'TRASHED')
                                       else r.retain_until > now() end))
          order by k.role, k.registered_at) from bnx.backup_key_registry k), '[]'),
    'evidence_verification', jsonb_build_object('checked', (select count(*) from bnx.evidence_verification),
          'mismatches', (select count(*) from bnx.evidence_verification where result = 'MISMATCH'),
          'last_at', (select max(verified_at) from bnx.evidence_verification)),
    'audit_verification', (select jsonb_build_object('source', v.source, 'result', v.result, 'anchor_result', v.anchor_result, 'head_seq', v.head_seq,
          'at', v.verified_at) from bnx.audit_verification v order by v.verified_at desc, v.id desc limit 1),
    'real_data_anchor_precondition', jsonb_build_object(
          'met', last.run_id is not null and last.anchor_check = 'MATCH' and ext.id is not null and ext.result = 'INTACT'
                 and ext.anchor_seq = last.anchor_seq and ext.anchor_hash = last.anchor_hash,
          'anchor', case when last.run_id is not null then jsonb_build_object('run_id', last.run_id, 'seq', last.anchor_seq, 'hash', last.anchor_hash, 'check', last.anchor_check) end,
          'external_verifier', case when ext.id is not null then jsonb_build_object('result', ext.result, 'anchor_seq', ext.anchor_seq, 'at', ext.verified_at) end,
          'gate', 'O-8 is opened by the Owner; this value is one of its preconditions'));
end $$;

select bnx.apply_grants();

-- @@CATALOG-BEGIN (generated by tools/s4/catalog_build.py; do not edit)
comment on function bnx.cmd_set_backup_regime(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_backup_regime","description":"The Owner chooses the Neon mode of the backup regime: NATIVE_ONLY (zero application copies; Neon's own history only) or MANAGED (one application copy of the latest verified point); Drive keeps the latest verified backup only (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"neon_mode":{},"note":{}},"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_backup_regime","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/commands/set_backup_regime","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_backup_status(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_backup_status","description":"Backup status (BR V2.1 \u00a73.11): the regime, the latest verified reference with its digests, last success, last failure, pending and missed or failed days, retained Drive objects, Neon copies, runs, drills with recovery age, keys and the O-8 anchor precondition","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"limit":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"pwa.backup_status","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/backup_status","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END

reset role;
