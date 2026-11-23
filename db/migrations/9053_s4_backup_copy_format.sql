-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9053_s4_backup_copy_format.sql -- roadmap #8, backups and restore drill by the AI (Owner 2026-11-23 17:27 "按 B 做";
-- 17:3x: database credentials kept on the Owner's computer, the AI acts as the job identity "ai-runtime";
-- docs/s4/S4_9053_Implementation_Notes.md).
--   MODIFY bnx.wrk_backup_recorded (9016, 9039, 9040): accepts the backup format copy/1 of bnx_exec.copydump, where the data of
--       every registered schema is read with COPY by bnx_backup inside the exported snapshot of the backup transaction (the
--       snapshot of the header facts) instead of pg_dump. Such a run names tools.format = 'copy/1', tools.client and
--       tools.server (no pg_dump / pg_restore); verify.copy_check_ok stands for pg_restore --list; backup_run.pg_dump_version
--       records 'copy/1 <client>', which the RESTORE_DRILL work order (9018) passes to the drill so that it loads the file
--       through the same generated preamble. Every other rule (K2 recipients, re-download, drill-identity decrypt, header facts,
--       anchor, tier, one point per local date) is unchanged.
--   Changed lines of the MODIFY are marked "-- 9053".
-- Expand-only.
set role bnx_definer;

-- ---------- MODIFY bnx.wrk_backup_recorded (9040) ----------
create or replace function bnx.wrk_backup_recorded(p_staging uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s record; pl jsonb; job text; t jsonb; why text; st timestamptz; en timestamptz; hf jsonb; ac text; aseq bigint; ahash text;
        live bytea; outc text; pol jsonb; ok_keys text[] := array['run_id','started_at','ended_at','local_date','tier','retain_until',
        'destination','outcome','failure_reason','object','sizes','dump_sha256','plaintext_sha256','header_sha256','tools','verify',
        'recipients','header','usage'];
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select p.*, l.job_kind into s from bnx_intake.staging_payload p join bnx.exec_lease l on l.lease_id = p.lease_id where p.id = p_staging for update of p;
  if not found or s.stg_kind <> 'backup_recorded' then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if s.state in ('PROMOTED','REJECTED') then return s.result; end if;
  if s.job_kind = 'EVIDENCE_VERIFY' then return bnx.wrk_evidence_state(p_staging); end if;
  pl := s.payload;
  if not bnx.backup_payload_ok(pl) then
    perform bnx.notify('EXCEPTION', 'BACKUP_KEY_MATERIAL:' || p_staging, true, jsonb_build_object('kind', 'BACKUP_KEY_MATERIAL_IN_PAYLOAD', 'record_key', p_staging::text));
    return bnx.doc_reject(p_staging, 'KEY_MATERIAL_REFUSED');
  end if;
  if exists (select 1 from jsonb_object_keys(pl) k where k <> all(ok_keys))
     or (pl ? 'object' and (jsonb_typeof(pl->'object') <> 'object' or exists (select 1 from jsonb_object_keys(pl->'object') k where k <> 'generation')))
     or (pl ? 'sizes' and (jsonb_typeof(pl->'sizes') <> 'object' or exists (select 1 from jsonb_object_keys(pl->'sizes') k where k not in ('compressed_kib','wire_kib')))) then
    return bnx.doc_reject(p_staging, 'UNKNOWN_FIELD'); end if;
  begin
    st := (pl->>'started_at')::timestamptz; en := (pl->>'ended_at')::timestamptz;
  exception when others then return bnx.doc_reject(p_staging, 'TIMES');
  end;
  if st is null or en is null or en < st or pl->>'run_id' !~ '^[0-9a-f-]{36}$' then return bnx.doc_reject(p_staging, 'TIMES_OR_RUN_ID'); end if;
  if exists (select 1 from bnx.backup_run where run_id = (pl->>'run_id')::uuid) then return bnx.doc_reject(p_staging, 'DUPLICATE_RUN'); end if;
  t := bnx.backup_tier(st); pol := bnx.backup_policy(); outc := pl->>'outcome';
  if outc not in ('VERIFIED','FAILED') then return bnx.doc_reject(p_staging, 'OUTCOME'); end if;
  if coalesce(pl->>'local_date', '') <> t->>'local_date' or coalesce(pl->>'tier', '') <> t->>'tier' then return bnx.doc_reject(p_staging, 'TIER_MISMATCH'); end if;
  if outc = 'VERIFIED' then
    -- retention set on the object at creation must not be shorter than the tier's (1 h clock tolerance)
    begin
      if pl->>'retain_until' is null then return bnx.doc_reject(p_staging, 'RETENTION'); end if;   -- 9040
      if (pl->>'retain_until')::timestamptz < (t->>'retain_until')::timestamptz - interval '1 hour' then return bnx.doc_reject(p_staging, 'RETENTION_SHORT'); end if;
    exception when others then return bnx.doc_reject(p_staging, 'RETENTION');
    end;
    if coalesce(pl->>'destination', '') <> 'OFF_PROVIDER' then return bnx.doc_reject(p_staging, 'DESTINATION'); end if;
    if exists (select 1 from bnx.backup_run where local_date = (t->>'local_date')::date and outcome = 'VERIFIED') then
      perform bnx.notify('EXCEPTION', 'BACKUP_DUPLICATE_DATE:' || (t->>'local_date'), true, jsonb_build_object('kind', 'BACKUP_DUPLICATE_LOCAL_DATE', 'record_key', t->>'local_date'));
      return bnx.doc_reject(p_staging, 'DUPLICATE_LOCAL_DATE');
    end if;
    if bnx.backup_hex(pl->>'dump_sha256') is null or bnx.backup_hex(pl->>'plaintext_sha256') is null or bnx.backup_hex(pl->>'header_sha256') is null then
      return bnx.doc_reject(p_staging, 'DIGESTS'); end if;
    -- UA §9.3 step 7: pg_dump major >= server major; pg_restore of the same major as pg_dump
    --   9053 (OD-BKP-B): a copy/1 backup (COPY inside the same exported snapshot, bnx_exec.copydump) names its client and the server
    if pl#>>'{tools,format}' = 'copy/1' then                                                                                       -- 9053
      if bnx.backup_major(pl#>>'{tools,server}') is null or coalesce(pl#>>'{tools,client}', '') = ''                             -- 9053
         or pl#>>'{tools,pg_dump}' is not null or pl#>>'{tools,pg_restore}' is not null then                                      -- 9053
        return bnx.doc_reject(p_staging, 'TOOL_MAJOR'); end if;                                                                  -- 9053
    elsif bnx.backup_major(pl#>>'{tools,pg_dump}') is null or bnx.backup_major(pl#>>'{tools,server}') is null                 -- 9053
       or bnx.backup_major(pl#>>'{tools,pg_dump}') < bnx.backup_major(pl#>>'{tools,server}')
       or bnx.backup_major(pl#>>'{tools,pg_restore}') is distinct from bnx.backup_major(pl#>>'{tools,pg_dump}') then
      return bnx.doc_reject(p_staging, 'TOOL_MAJOR'); end if;
    -- K2 recipients: the Owner key and the drill key that were ACTIVE at the start, fingerprints equal to the registry
    -- (an archive without a drill recipient is refused: S4B-F24)
    if pl#>>'{recipients,owner_key_id}' is distinct from bnx.backup_key_active('OWNER', st)
       or pl#>>'{recipients,drill_key_id}' is distinct from bnx.backup_key_active('DRILL', st)
       or pl#>>'{recipients,owner_fingerprint_sha256}' is distinct from (select recipient_fingerprint from bnx.backup_key_registry where key_id = pl#>>'{recipients,owner_key_id}')
       or pl#>>'{recipients,drill_fingerprint_sha256}' is distinct from (select recipient_fingerprint from bnx.backup_key_registry where key_id = pl#>>'{recipients,drill_key_id}') then
      return bnx.doc_reject(p_staging, 'RECIPIENTS'); end if;
    -- step 8: re-downloaded, decrypted with the drill identity, pg_restore --list, hash compare
    --   9053: for copy/1 the structural check of the decrypted copy stands for pg_restore --list
    if coalesce((pl#>>'{verify,redownload_sha256_equal}')::boolean, false) is not true
       or coalesce((pl #>> (case when pl#>>'{tools,format}' = 'copy/1' then '{verify,copy_check_ok}'::text[] else '{verify,pg_restore_list_ok}'::text[] end))::boolean, false) is not true   -- 9053
       or pl#>>'{verify,decrypted_with}' is distinct from pl#>>'{recipients,drill_key_id}' then
      return bnx.doc_reject(p_staging, 'NOT_VERIFIED'); end if;
    hf := pl->'header';
    if jsonb_typeof(hf) is distinct from 'object' or hf->>'format' is distinct from 'bnx-backup-header-facts/1'                -- 9039
       or jsonb_typeof(hf->'tables') is distinct from 'object' or jsonb_typeof(hf->'migrations') is distinct from 'array'          -- 9039
       or jsonb_typeof(hf->'audit_head') is distinct from 'object' then                                                          -- 9039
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
  begin
    insert into bnx.backup_run(run_id, staging_id, started_at, ended_at, local_date, tier, retain_until, policy, destination, outcome, failure_reason,
      object_name, object_generation, dump_sha256, plaintext_sha256, header_file_sha256, compressed_bytes, wire_bytes, pg_dump_version,
      pg_restore_version, server_version, owner_key_id, drill_key_id, header_facts, header_facts_sha256, migrations_sha256, ledger_version,
      anchor_seq, anchor_hash, anchor_check)
    values ((pl->>'run_id')::uuid, p_staging, st, en, (t->>'local_date')::date, t->>'tier',
      greatest((t->>'retain_until')::timestamptz, coalesce((pl->>'retain_until')::timestamptz, (t->>'retain_until')::timestamptz)),
      pol->>'policy', 'OFF_PROVIDER', outc, case when outc = 'FAILED' then left(pl->>'failure_reason', 200) end,
      case when outc = 'VERIFIED' then bnx.backup_object_name(st, (pl->>'run_id')::uuid) end, pl#>>'{object,generation}', pl->>'dump_sha256',
      pl->>'plaintext_sha256', pl->>'header_sha256',
      (pl#>>'{sizes,compressed_kib}')::bigint * 1024, (pl#>>'{sizes,wire_kib}')::bigint * 1024,
      case when pl#>>'{tools,format}' = 'copy/1' then 'copy/1 ' || left(pl#>>'{tools,client}', 60) else pl#>>'{tools,pg_dump}' end, pl#>>'{tools,pg_restore}',   -- 9053
      pl#>>'{tools,server}', pl#>>'{recipients,owner_key_id}', pl#>>'{recipients,drill_key_id}', hf, case when hf is not null then bnx.h(hf::text) end,
      case when hf is not null then bnx.h((hf->'migrations')::text) end, (hf->>'ledger_version')::bigint, aseq, ahash, ac);
  exception when check_violation or not_null_violation or foreign_key_violation or invalid_text_representation or numeric_value_out_of_range then
    return bnx.doc_reject(p_staging, 'VALIDATION_FAILED');
  end;
  if outc = 'FAILED' then
    perform bnx.notify('EXCEPTION', 'BACKUP_FAILED:' || (t->>'local_date'), true, jsonb_build_object('kind', 'BACKUP_FAILED', 'record_key', t->>'local_date'));
  end if;
  -- a policy switch is an alert (AT-BKP-13); P-D is raised to the Owner
  if outc = 'VERIFIED' and (bnx.backup_policy()->>'policy') <> (pol->>'policy') then
    perform bnx.notify('EXCEPTION', 'BACKUP_POLICY:' || (bnx.backup_policy()->>'policy') || ':' || (t->>'local_date'), true,
      jsonb_build_object('kind', 'BACKUP_POLICY_CHANGED', 'record_key', bnx.backup_policy()->>'policy'));
  end if;
  if pl ? 'usage' then perform bnx.usage_insert(pl->'usage' || jsonb_build_object('job', 'BACKUP')); end if;
  return bnx.doc_done(p_staging, jsonb_build_object('status', 'PROMOTED', 'run_id', pl->>'run_id', 'outcome', outc, 'tier', t->>'tier',
    'policy', pol->>'policy', 'anchor_check', ac));
end $$;

select bnx.apply_grants();
