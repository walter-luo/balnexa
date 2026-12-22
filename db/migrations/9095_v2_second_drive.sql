-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9095_v2_second_drive.sql -- BR V2.3 CR-11 (Owner decision 2026-12-22): backups are written to two Google Drives of two
-- different accounts; and the end of the daily repeated BACKUP_TRASH_FAILED notice. docs/v2/WP11_Second_Drive.md, AT-BR-S40.
-- The first Drive keeps the published reference exactly as before (9084). The second Drive is a copy of it: the firing after a
-- backup copies the verified object and the encrypted originals its manifest names, byte for byte, and reads them back. The
-- copy has its own job, lease and result, so an unavailable second Drive never delays, fails or displaces a backup.
--   ALTER bnx.backup_regime: second_copy NONE (default: nothing changes at the upgrade) or DRIVE (the Owner's switch).
--   NEW bnx.backup_second_event (append-only, class E): COPIED, COPY_PENDING, COPY_FAILED, TRASHED, TRASH_FAILED per run.
--   NEW job kind BACKUP_COPY (exec_lease check, stage_jobs, exec_work_order, wrk_promote_staged): backup_second_order names what
--       is due; wrk_backup_copy_state records a result that backup_second_refusal does not refuse.
--   MODIFY bnx.cmd_set_backup_regime (9084): neon_mode and second_copy, each optional, at least one.
--   MODIFY bnx.backup_key_prune_after (9088): the keys of a copy on the second Drive are kept while it is there, and for the trash
--       grace after it was moved to the trash.
--   MODIFY bnx.wrk_backup_watch (9084): BACKUP_SECOND_STALE. MODIFY bnx.q_backup_status (9084): the second Drive's state.
--   MODIFY bnx.wrk_backup_maint_state (9084): BACKUP_TRASH_FAILED once per backup, not once per day.
-- Every notice of the second Drive is raised once per outage or per backup, never once per day. Changed lines of each MODIFY are
-- marked "-- 9095". Expand-only.
set role bnx_definer;

-- =====================================================================================================================
-- Part 1. Regime switch, events, job kind
-- =====================================================================================================================
alter table bnx.backup_regime add column second_copy text not null default 'NONE' check (second_copy in ('NONE','DRIVE'));

-- staging_id has no foreign key: a clean start clears the staging payloads and keeps the backup history
create table bnx.backup_second_event(id bigint generated always as identity primary key,
  run_id uuid not null references bnx.backup_run,
  event text not null check (event in ('COPIED','COPY_PENDING','COPY_FAILED','TRASHED','TRASH_FAILED')),
  generation text check (generation is null or generation ~ '^[A-Za-z0-9_-]{1,200}$'),
  object_sha256 text check (object_sha256 is null or object_sha256 ~ '^[0-9a-f]{64}$'),
  access jsonb, originals jsonb, staging_id uuid not null,
  reason text check (reason is null or length(reason) <= 120), at timestamptz not null default now(),
  check (event <> 'COPIED' or (generation is not null and object_sha256 is not null and access is not null and originals is not null)));
create unique index backup_second_event_once on bnx.backup_second_event(run_id, event) where event in ('COPIED','TRASHED');
create trigger t_append_only before update or delete on bnx.backup_second_event for each row execute function bnx.trg_append_only();
insert into bnx.table_class values ('backup_second_event','E');
insert into bnx.clean_start_class(table_name, disposition, business, reason) values ('bnx.backup_second_event', 'KEEP', false, 'historical backups');

alter table bnx.exec_lease drop constraint exec_lease_job_kind_check;
alter table bnx.exec_lease add constraint exec_lease_job_kind_check check (job_kind in ('DOC_DISCOVER','DOC_PROCESS','IMPORT_PARSE',
  'INDEX_CONSUME','MAIL_EXACT_FETCH','MAIL_MOVE','REPORT_RENDER','INDEX_RENDER','T1_RENDER','BACKUP','EVIDENCE_VERIFY','RESTORE_DRILL',
  'BACKUP_MAINT','LOGO_ARCHIVE','OPLOG_APPEND','BACKUP_COPY'));

-- =====================================================================================================================
-- Part 2. Derived state
-- =====================================================================================================================
-- the backups that are on the second Drive
create function bnx.backup_second_live() returns setof bnx.backup_run
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r.* from bnx.backup_run r join bnx.backup_second_event c on c.run_id = r.run_id and c.event = 'COPIED'
   where not exists (select 1 from bnx.backup_second_event t where t.run_id = r.run_id and t.event = 'TRASHED')
$$;

-- the copies to move to the second Drive's trash: a newer copy is there. The final archive of a clean start is kept (9088).
create function bnx.backup_second_trash_due() returns setof bnx.backup_run
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r.* from bnx.backup_second_live() r
   where exists (select 1 from bnx.backup_second_live() n where n.started_at > r.started_at)
     and not exists (select 1 from bnx.clean_start_event c where c.step = 'RESET' and c.backup_run_id = r.run_id)
$$;

-- the reference when it is still to be copied (a run of the earlier tiers has no manifest and is not copied)
create function bnx.backup_second_copy_due() returns setof bnx.backup_run
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select r.* from bnx.backup_reference() r
   where r.tier = 'LATEST' and (bnx.backup_regime_at()).second_copy = 'DRIVE'
     and not exists (select 1 from bnx.backup_second_event c where c.run_id = r.run_id and c.event = 'COPIED')
$$;

-- state: OFF (not switched on), NONE (no copy yet), CURRENT (the reference is there), BEHIND (an older backup is there).
-- stale: the reference is not there, and the newest copy is older than stale_hours; without a copy, the time counts from the
-- first backup. It never counts from before the Owner switched the second Drive on.
create function bnx.backup_second_state(p_at timestamptz default now()) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare rg bnx.backup_regime := bnx.backup_regime_at(p_at); ref bnx.backup_run := bnx.backup_reference(); last bnx.backup_run;
        ev bnx.backup_second_event; fl bnx.backup_second_event; since timestamptz; st text;
begin
  select * into last from bnx.backup_second_live() order by started_at desc limit 1;
  select * into ev from bnx.backup_second_event where run_id = last.run_id and event = 'COPIED';
  select * into fl from bnx.backup_second_event where event = 'COPY_FAILED' order by id desc limit 1;
  st := case when rg.second_copy = 'NONE' then 'OFF' when last.run_id is null then 'NONE' when last.run_id = ref.run_id then 'CURRENT' else 'BEHIND' end;
  select min(r.effective_at) into since from bnx.backup_regime r
   where r.version > (select coalesce(max(n.version), 0) from bnx.backup_regime n where n.second_copy = 'NONE' and n.version <= rg.version);
  since := greatest(since, coalesce(last.started_at, (select min(r.started_at) from bnx.backup_run r where r.outcome = 'VERIFIED' and r.tier = 'LATEST')));
  return jsonb_build_object('mode', rg.second_copy, 'state', st, 'run_id', last.run_id, 'local_date', last.local_date, 'copied_at', ev.at,
    'originals', ev.originals, 'retained_objects', (select count(*) from bnx.backup_second_live()),
    'stale', st in ('NONE','BEHIND') and ref.run_id is not null and p_at - since > make_interval(hours => rg.stale_hours),
    'last_failure', case when fl.id is not null then jsonb_build_object('run_id', fl.run_id, 'at', fl.at, 'reason', fl.reason) end);
end $$;

-- ---------- MODIFY bnx.backup_key_prune_after (9088) ----------
create or replace function bnx.backup_key_prune_after(p_key text) returns timestamptz
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select case
    when exists (select 1 from bnx.backup_reference() ref where ref.run_id is not null and ref.manifest->'keys' ? p_key) then 'infinity'::timestamptz
    when exists (select 1 from bnx.clean_start_event c join bnx.backup_run r on r.run_id = c.backup_run_id                   -- 9088
                  where c.step = 'RESET' and (r.drill_key_id = p_key or r.owner_key_id = p_key or r.manifest->'keys' ? p_key))  -- 9088
      then 'infinity'::timestamptz                                                                                              -- 9088
    when exists (select 1 from bnx.backup_second_live() s                                                                     -- 9095
                  where s.drill_key_id = p_key or s.owner_key_id = p_key or s.manifest->'keys' ? p_key) then 'infinity'::timestamptz   -- 9095
    else greatest((select max(e.at) + make_interval(days => (bnx.backup_regime_at()).trash_grace_days)                          -- 9095
                     from bnx.backup_second_event e join bnx.backup_run r on r.run_id = e.run_id                              -- 9095
                    where e.event = 'TRASHED' and (r.drill_key_id = p_key or r.owner_key_id = p_key or r.manifest->'keys' ? p_key)),   -- 9095
         (select max(case when r.tier = 'LATEST'
                          then coalesce(bnx.backup_superseded_at(r.run_id) + make_interval(days => (bnx.backup_regime_at()).trash_grace_days),
                                        'infinity'::timestamptz)
                          else r.retain_until end)
            from bnx.backup_run r where (r.drill_key_id = p_key or r.owner_key_id = p_key) and (r.tier <> 'LATEST' or r.outcome = 'VERIFIED')))   -- 9095
  end
$$;

-- =====================================================================================================================
-- Part 3. The job: work order, result, watch (bnx_worker)
-- =====================================================================================================================
-- the originals a backup can be restored with: those its manifest lists and the first Drive holds
create function bnx.backup_originals_listed(p_manifest jsonb) returns int
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select coalesce((p_manifest#>>'{counts,originals}')::int, 0) - coalesce((p_manifest#>>'{counts,originals_missing}')::int, 0)
$$;

create function bnx.backup_second_order() returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('kind', 'BACKUP_COPY',
    'trash', coalesce((select jsonb_agg(jsonb_build_object('run_id', t.run_id, 'object_name', t.object_name, 'object_generation', e.generation)
                                        order by t.started_at)
                         from bnx.backup_second_trash_due() t join bnx.backup_second_event e on e.run_id = t.run_id and e.event = 'COPIED'), '[]'),
    'copy', (select jsonb_build_object('run_id', c.run_id, 'object_name', c.object_name, 'object_sha256', c.object_sha256,
               'originals', jsonb_build_object('listed', bnx.backup_originals_listed(c.manifest))) from bnx.backup_second_copy_due() c),
    'result_contract', 'backup_recorded from BACKUP_COPY: started_at, ended_at, trash [{run_id, result TRASHED|TRASH_FAILED, reason}], '
                       || 'copy {run_id, result COPIED|COPY_PENDING|COPY_FAILED, reason, object {generation, remote_sha256}, access, '
                       || 'redownload_sha256_equal, originals {listed, present, copied, missing}}')
$$;

-- why a BACKUP_COPY result is refused, or null. A copy counts only when the bytes are the reference's (Drive's SHA-256 and the
-- re-download), the object is the owner's alone, and every original is accounted for. A result is accepted although the Owner
-- switched the second Drive off or a newer backup was published meanwhile: the object exists and has to be known.
create function bnx.backup_second_refusal(pl jsonb) returns text
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare x jsonb; c jsonb := nullif(pl->'copy', 'null'); o jsonb; r bnx.backup_run;
begin
  if jsonb_typeof(pl) is distinct from 'object' or jsonb_typeof(pl->'trash') is distinct from 'array' or jsonb_typeof(coalesce(c, '{}')) <> 'object'
     or exists (select 1 from jsonb_object_keys(pl) k where k not in ('started_at','ended_at','trash','copy'))
     or exists (select 1 from jsonb_object_keys(coalesce(c, '{}')) k where k not in ('run_id','result','reason','object','access','redownload_sha256_equal','originals')) then
    return 'UNKNOWN_FIELD'; end if;
  if not bnx.backup_payload_ok(pl) then return 'KEY_MATERIAL_REFUSED'; end if;
  for x in select * from jsonb_array_elements(pl->'trash') loop
    if coalesce(x->>'result', '') not in ('TRASHED','TRASH_FAILED')
       or not exists (select 1 from bnx.backup_second_trash_due() d where d.run_id::text = x->>'run_id')
       or (select count(*) from jsonb_array_elements(pl->'trash') y where y->>'run_id' = x->>'run_id') > 1 then return 'TRASH_NOT_DUE'; end if;
  end loop;
  if c is null then return null; end if;
  select * into r from bnx.backup_run b where b.run_id::text = c->>'run_id' and b.outcome = 'VERIFIED' and b.tier = 'LATEST'
     and not exists (select 1 from bnx.backup_second_event e where e.run_id = b.run_id and e.event = 'COPIED');
  if not found then return 'COPY_NOT_DUE'; end if;
  if c->>'result' in ('COPY_PENDING','COPY_FAILED') then return null; end if;
  if c->>'result' is distinct from 'COPIED' then return 'COPY_RESULT'; end if;
  if c#>>'{object,remote_sha256}' is distinct from r.object_sha256 or coalesce(c#>>'{object,generation}', '') !~ '^[A-Za-z0-9_-]{1,200}$' then return 'COPY_DIGEST'; end if;
  if c->'redownload_sha256_equal' is distinct from 'true'::jsonb then return 'NOT_VERIFIED'; end if;
  if c#>'{access,ok}' is distinct from 'true'::jsonb or c#>'{access,owner_only}' is distinct from 'true'::jsonb
     or c#>'{access,link_sharing}' is distinct from 'false'::jsonb then return 'ACCESS'; end if;
  o := c->'originals';
  if exists (select 1 from unnest(array['listed','present','copied','missing']) k where coalesce(o->>k, '') !~ '^[0-9]{1,7}$')
     or (o->>'listed')::int <> bnx.backup_originals_listed(r.manifest)
     or (o->>'listed')::int <> (o->>'present')::int + (o->>'copied')::int + (o->>'missing')::int then return 'ORIGINALS'; end if;
  return null;
end $$;

create function bnx.wrk_backup_copy_state(p_staging uuid) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare s record; pl jsonb; c jsonb; x jsonb; bad text; prev bnx.backup_second_event; ok boolean; day text;
begin
  if session_user <> 'bnx_worker' then perform bnx.fail('FORBIDDEN', 'P0403'); end if;
  select p.*, l.job_kind into s from bnx_intake.staging_payload p join bnx.exec_lease l on l.lease_id = p.lease_id where p.id = p_staging for update of p;
  if not found or s.stg_kind <> 'backup_recorded' or s.job_kind <> 'BACKUP_COPY' then perform bnx.fail('NOT_FOUND', 'P0404'); end if;
  if s.state in ('PROMOTED','REJECTED') then return s.result; end if;
  perform pg_advisory_xact_lock(hashtext('bnx.backup_second'));
  pl := s.payload; c := nullif(pl->'copy', 'null'); bad := bnx.backup_second_refusal(pl);
  select * into prev from bnx.backup_second_event where event = 'COPIED' order by id desc limit 1;      -- before this result
  if bad is null then
    for x in select * from jsonb_array_elements(pl->'trash') loop
      insert into bnx.backup_second_event(run_id, event, staging_id, reason) values ((x->>'run_id')::uuid, x->>'result', p_staging, left(x->>'reason', 120));
      if x->>'result' = 'TRASH_FAILED' then
        perform bnx.notify('EXCEPTION', 'BACKUP_SECOND_TRASH_FAILED:' || (x->>'run_id'), true,
          jsonb_build_object('kind', 'BACKUP_SECOND_TRASH_FAILED', 'record_key', x->>'run_id'));
      end if;
    end loop;
    ok := c->>'result' = 'COPIED';
    if c is not null then
      insert into bnx.backup_second_event(run_id, event, generation, object_sha256, access, originals, staging_id, reason)
      values ((c->>'run_id')::uuid, c->>'result', case when ok then c#>>'{object,generation}' end, case when ok then c#>>'{object,remote_sha256}' end,
              case when ok then c->'access' end, case when ok then c->'originals' end, p_staging, left(c->>'reason', 120));
    end if;
  end if;
  select r.local_date::text into day from bnx.backup_run r where r.run_id::text = c->>'run_id';
  -- one notice per outage: the key is the last good copy, so the next outage after a good copy is a new notice
  if bad is not null or c->>'result' = 'COPY_FAILED' then
    perform bnx.notify('EXCEPTION', 'BACKUP_SECOND_FAILED:' || coalesce(prev.run_id::text, 'none:' || (bnx.backup_regime_at()).version), true,
      jsonb_build_object('kind', 'BACKUP_SECOND_FAILED', 'record_key', coalesce(day, 'none')));
  end if;
  if ok and bad is null and (c#>>'{originals,missing}')::int > coalesce((prev.originals->>'missing')::int, 0) then
    perform bnx.notify('EXCEPTION', 'BACKUP_SECOND_ORIGINALS:' || (c->>'run_id'), true,
      jsonb_build_object('kind', 'BACKUP_SECOND_ORIGINALS_INCOMPLETE', 'record_key', day));
  end if;
  if bad is not null then return bnx.doc_reject(p_staging, bad); end if;
  return bnx.doc_done(p_staging, jsonb_build_object('status', 'PROMOTED', 'copy', c->>'result', 'on_second_drive', (select count(*) from bnx.backup_second_live())));
end $$;

-- ---------- MODIFY bnx.wrk_backup_watch (9084) ----------
create or replace function bnx.wrk_backup_watch(p jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare at_ timestamptz; tz text := bnx.backup_local_tz(); today date; d date; rg bnx.backup_regime; ref bnx.backup_run; first_ date;
        missed date[] := '{}'; failed date[] := '{}'; stale boolean := false; overdue boolean := false; age numeric;
        sec jsonb;                                                                                                            -- 9095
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
  sec := bnx.backup_second_state(at_);                                                                                        -- 9095
  if (sec->>'stale')::boolean then                                                                                            -- 9095
    perform bnx.notify('EXCEPTION', 'BACKUP_SECOND_STALE:' || coalesce(sec->>'run_id', 'none:' || rg.version), true,          -- 9095
      jsonb_build_object('kind', 'BACKUP_SECOND_STALE', 'record_key', coalesce(sec->>'local_date', 'none')));                 -- 9095
  end if;                                                                                                                     -- 9095
  return jsonb_build_object('local_date', today, 'checked_from', first_, 'missed', to_jsonb(missed), 'day_failed', to_jsonb(failed),
    'stale', stale, 'reference_age_hours', age, 'drill_overdue', overdue,
    'second_stale', (sec->>'stale')::boolean);                                                                                  -- 9095
end $$;

-- ---------- MODIFY bnx.wrk_backup_maint_state (9084) ----------
-- 9095: one notice per backup that cannot be moved to the trash; 9084 repeated it every day until the move succeeded.
create or replace function bnx.wrk_backup_maint_state(p_staging uuid) returns jsonb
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
      perform bnx.notify('EXCEPTION', 'BACKUP_TRASH_FAILED:' || (x->>'run_id'), true,                          -- 9095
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

-- ---------- MODIFY bnx.stage_jobs (9087) ----------
create or replace function bnx.stage_jobs(p_kind text) returns text[]
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case p_kind
    when 'doc_discovered' then array['DOC_DISCOVER'] when 'doc_validated' then array['DOC_PROCESS'] when 'doc_archived' then array['DOC_PROCESS']
    when 'doc_rows' then array['DOC_PROCESS','IMPORT_PARSE'] when 'index_consumed' then array['INDEX_CONSUME']
    when 'mail_fetched' then array[]::text[]                                                                          -- 9086
    when 'render_done' then array['REPORT_RENDER','INDEX_RENDER','T1_RENDER']
    when 'backup_recorded' then array['BACKUP','EVIDENCE_VERIFY','BACKUP_MAINT','LOGO_ARCHIVE','OPLOG_APPEND','BACKUP_COPY']   -- 9095
    when 'restore_drill_recorded' then array['RESTORE_DRILL']
    when 'tax_artifact' then array['T1_RENDER'] end
$$;

-- ---------- MODIFY bnx.wrk_promote_staged (9087) ----------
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
  elsif s.stg_kind = 'backup_recorded' and s.job_kind = 'BACKUP_COPY' then r := bnx.wrk_backup_copy_state(p_staging);   -- 9095
  elsif s.stg_kind = 'backup_recorded' then r := bnx.wrk_backup_recorded(p_staging);     -- 9016 (BACKUP, EVIDENCE_VERIFY)
  elsif s.stg_kind = 'restore_drill_recorded' then r := bnx.wrk_restore_drill_recorded(p_staging);   -- 9016
  elsif s.stg_kind = 'render_done' and s.job_kind = 'REPORT_RENDER' then r := bnx.wrk_render_done(p_staging);   -- 9018
  else
    update bnx_intake.staging_payload set state = 'AWAITING_PROMOTER' where id = p_staging;   -- 9011c / 9014 / INDEX_RENDER / T1_RENDER
    return 'awaiting_promoter';
  end if;
  return lower(coalesce(r->>'status', 'promoted'));
end $$;

-- ---------- MODIFY bnx.exec_work_order (9091) ----------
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
  elsif p_kind = 'BACKUP_COPY' then return bnx.backup_second_order();                                                  -- 9095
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

-- =====================================================================================================================
-- Part 4. Owner command and status
-- =====================================================================================================================
-- ---------- MODIFY bnx.cmd_set_backup_regime (9084) ----------
-- 9095: the Owner also switches the second Drive on or off. A choice that is not given keeps its value; one is needed.
create or replace function bnx.cmd_set_backup_regime(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); cur bnx.backup_regime; v int; nm text; sc text;                              -- 9095
begin
  perform bnx.backup_owner(a);
  perform pg_advisory_xact_lock(hashtext('bnx.backup_regime'));
  if exists (select 1 from jsonb_object_keys(cmd) k where k not in ('neon_mode','second_copy','note','idempotency_key')) then   -- 9095
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'only the Neon mode, the second Drive and a note may change'); end if;     -- 9095
  if (cmd ? 'neon_mode' or not cmd ? 'second_copy') and coalesce(cmd->>'neon_mode', '') not in ('NATIVE_ONLY','MANAGED') then   -- 9095
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'neon_mode'); end if;
  if cmd ? 'second_copy' and coalesce(cmd->>'second_copy', '') not in ('NONE','DRIVE') then                                   -- 9095
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'second_copy'); end if;                                                    -- 9095
  if coalesce(cmd->>'note', '') = '' then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'note'); end if;
  select * into cur from bnx.backup_regime order by version desc limit 1;
  nm := coalesce(cmd->>'neon_mode', cur.neon_mode); sc := coalesce(cmd->>'second_copy', cur.second_copy);                     -- 9095
  if (cur.neon_mode, cur.second_copy) = (nm, sc) then                                                                         -- 9095
    return jsonb_build_object('version', cur.version, 'neon_mode', nm, 'second_copy', sc, 'changed', false); end if;          -- 9095
  begin
    insert into bnx.backup_regime(version, policy, neon_mode, second_copy, superseded, max_attempts, stale_hours, drill_days, trash_grace_days, note, declared_by)
    values (cur.version + 1, cur.policy, nm, sc, cur.superseded, cur.max_attempts, cur.stale_hours, cur.drill_days, cur.trash_grace_days,   -- 9095
            cmd->>'note', a.member_id) returning version into v;
  exception when check_violation or not_null_violation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'regime');
  end;
  perform bnx.audit(a, 'set_backup_regime', jsonb_build_object('version', v, 'neon_mode', nm, 'second_copy', sc), cmd, null);   -- 9095
  return jsonb_build_object('version', v, 'neon_mode', nm, 'second_copy', sc, 'changed', true);                               -- 9095
end $$;

-- ---------- MODIFY bnx.q_backup_status (9084) ----------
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
                                 'effective_at', rg.effective_at, 'second_copy', rg.second_copy),                               -- 9095
    'second', bnx.backup_second_state(),                                                                                      -- 9095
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
comment on function bnx.cmd_set_backup_regime(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.cmd_set_backup_regime","description":"The Owner sets the backup regime; give at least one choice, a choice not given keeps its value. second_copy: DRIVE (every verified backup is also copied to the Drive of a second Google account) or NONE (no further copies; an existing copy stays). neon_mode: NATIVE_ONLY (zero application copies; Neon's own history only) or MANAGED (one application copy of the latest verified point). Each Drive keeps the latest verified backup only (PWA only)","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"neon_mode":{"description":"NATIVE_ONLY: Neon's own history only; MANAGED: one application copy of the latest verified point","enum":["NATIVE_ONLY","MANAGED"]},"note":{"minLength":1,"type":"string"},"second_copy":{"description":"DRIVE: every verified backup is also copied to the Drive of a second Google account; NONE: no further copies","enum":["DRIVE","NONE"]}},"required":["note"],"type":"object"},"kind":"command","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":false,"ui_resource":null},"module_flags":[],"name":"pwa.set_backup_regime","needs_ac_subset":false,"output_schema":{"additionalProperties":false,"properties":{"changed":{"type":"boolean"},"neon_mode":{"enum":["NATIVE_ONLY","MANAGED"]},"second_copy":{"enum":["DRIVE","NONE"]},"version":{"type":"integer"}},"required":["version","neon_mode","second_copy","changed"],"type":"object"},"provenance":"curated","rest":"/api/v1/commands/set_backup_regime","risk_class":"RC-ADMIN","scopes":[],"tier":3,"ui_profile":null,"version":"1.0.0"}$c$;
comment on function bnx.q_backup_status(jsonb, jsonb) is $c${"channels":["pwa"],"core_function":"bnx.q_backup_status","description":"Backup status (BR V2.1 \u00a73.11): the regime, the latest verified reference with its digests, last success, last failure, pending and missed or failed days, retained Drive objects, the second Drive's state, Neon copies, runs, drills with recovery age, keys and the O-8 anchor precondition","errors":["UNAUTHENTICATED","FORBIDDEN_ROLE","FORBIDDEN_CHANNEL","FORBIDDEN_SCOPE","SCOPE_NOT_CONSENTED","NOT_AVAILABLE","VALIDATION_FAILED","SCOPE_DISABLED","BNX_BINDING_MISMATCH","BNX_FLAG_BINDING_MISMATCH"],"evidence_citation":false,"idempotency":"none","input_schema":{"additionalProperties":true,"properties":{"limit":{"pattern":"^-?[0-9]{1,18}$","type":["integer","string"]}},"type":"object"},"kind":"query","legacy":{"propose":false,"read":false},"masked_fields":[],"mcp":{"destructiveHint":false,"openWorldHint":false,"readOnlyHint":true,"ui_resource":null},"module_flags":[],"name":"pwa.backup_status","needs_ac_subset":false,"output_schema":{"type":"object"},"provenance":"derived","rest":"/api/v1/queries/backup_status","risk_class":"RC-READ","scopes":[],"tier":0,"ui_profile":null,"version":"1.0.0"}$c$;
-- @@CATALOG-END
reset role;
