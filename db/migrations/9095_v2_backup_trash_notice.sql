-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9095_v2_backup_trash_notice.sql -- BR-BKP-4: one BACKUP_TRASH_FAILED notice per old backup, not one per day.
-- docs/v2/WP11_Backup_Drive_Account.md, AT-BR-S40.
--   MODIFY bnx.wrk_backup_maint_state (9084): the notice key no longer carries the date. The changed line is marked "-- 9095".
-- Expand-only: no table, signature or catalog change.
set role bnx_definer;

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

reset role;
