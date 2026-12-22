-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9092_v2_clean_start_lock.sql -- GOLIVE-R02-01: the clean-start reset locks before it compares (BR-RST-1; AT-BR-S13).
-- docs/v2/GOLIVE_R02_01_Clean_Start_Lock.md.
--   Defect (9088): bnx.clean_start_reset compared the business tables with the final archive first and locked them only at its
--   TRUNCATE. A posting committed in between (for example while the TRUNCATE waited for that posting's own transaction) was
--   cleared although the final archive does not hold it.
--   NEW bnx.clean_start_lock() (internal, no grant): ACCESS EXCLUSIVE on every table the reset clears or edits (CLEAR and
--       PARTIAL of bnx.clean_start_class) and on every business table, all in one statement. It never waits while it holds
--       some of them: an attempt that finds any table in use gives all of them back and is repeated every 100 ms, so it
--       neither deadlocks with a writer nor queues the app's reads behind it. After 15 seconds it refuses CLEAN_START_BUSY.
--   NEW bnx.clean_start_check_jobs() (internal, no grant): the CLEAN_START_JOB_RUNNING check of 9088, unchanged, as a function.
--   MODIFY bnx.clean_start_reset (9088): refuses CLEAN_START_ISOLATION outside READ COMMITTED (a transaction snapshot taken
--       before the locks would hide a posting committed while they were awaited); checks the leases, takes the locks, checks
--       the leases again and only then compares the final archive. Every other check, the order of the refusals, the clearing
--       and the records are those of 9088. A refused reset still consumes nothing.
--   MODIFY bnx.cmd_grant_ai_connection_accounts (9049): its audit subject names the added accounts under
--       added_account_currency_ids. Under the former key 'added' the SIN guard read their UUIDs as text, and an account whose
--       UUID holds a Luhn-valid run of nine digits (about 2 in 1000) was refused as SIN_CANDIDATE at every attempt. The
--       command's answer keeps its field 'added'. AT-GRANT-02.
-- Expand-only.
set role bnx_definer;

create function bnx.clean_start_check_jobs() returns void
language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if exists (select 1 from bnx.exec_lease where completed_at is null and expires_at > now()) then
    -- a lease that was not completed (a job still running, or one that found nothing to do) ends at its expiry (20 minutes)
    perform bnx.fail('CLEAN_START_JOB_RUNNING', 'P0409', 'an unattended job holds a lease until '
      || (select to_char(max(expires_at) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') from bnx.exec_lease
           where completed_at is null and expires_at > now()) || '; reset after it ends'); end if;
end $$;

create function bnx.clean_start_lock() returns void
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare ts text; until_at timestamptz := clock_timestamp() + interval '15 seconds';
begin
  select string_agg(bnx.clean_start_qname(table_name), ', ' order by table_name collate "C") into ts
    from bnx.clean_start_class where disposition in ('CLEAR','PARTIAL') or business;
  loop
    begin
      execute 'lock table ' || ts || ' in access exclusive mode nowait';
      return;
    exception when lock_not_available then null;             -- the subtransaction gave back every lock it had taken
    end;
    if clock_timestamp() >= until_at then
      perform bnx.fail('CLEAN_START_BUSY', 'P0409', 'another session kept using a table to clear for 15 seconds; nothing was cleared, try again'); end if;
    perform pg_sleep(0.1);
  end loop;
end $$;

-- ---------- MODIFY bnx.clean_start_reset (9088) ----------
create or replace function bnx.clean_start_reset(p_confirm text) returns jsonb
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
  -- 9092: under REPEATABLE READ or SERIALIZABLE the comparison below would read a snapshot older than the table locks
  if current_setting('transaction_isolation') not in ('read committed', 'read uncommitted') then
    perform bnx.fail('CLEAN_START_ISOLATION', 'P0409', 'run the reset in a READ COMMITTED transaction, not '
      || current_setting('transaction_isolation')); end if;
  perform pg_advisory_xact_lock(hashtext('bnx.clean_start'));
  cls := bnx.clean_start_classification();
  if jsonb_array_length(cls->'unclassified') > 0 or jsonb_array_length(cls->'stale') > 0 then
    perform bnx.fail('CLEAN_START_UNCLASSIFIED', 'P0409', left(((cls->'unclassified') || (cls->'stale'))::text, 500)); end if;
  if (select array_agg(table_name order by table_name collate "C") from bnx.clean_start_class where disposition = 'PARTIAL')
       is distinct from (select array_agg(x order by x collate "C") from unnest(bnx.clean_start_partial_supported()) x) then
    perform bnx.fail('CLEAN_START_UNSUPPORTED_PARTIAL', 'P0409', 'a PARTIAL table without its rule'); end if;
  perform bnx.clean_start_check_jobs();                      -- before the locks: a running backup is named, not waited for
  perform bnx.clean_start_lock();                            -- 9092 (GOLIVE-R02-01): from here to the commit no other session reads or
                                                             -- writes a business table; every check below sees what the reset clears
  perform bnx.clean_start_check_jobs();                      -- again: a lease issued before the locks were held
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

-- ---------- MODIFY bnx.cmd_grant_ai_connection_accounts (9049): the audit subject uses an id key ----------
create or replace function bnx.cmd_grant_ai_connection_accounts(cred jsonb, cmd jsonb) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare a bnx.actor := bnx.resolve_actor(cred); rc jsonb; c record; acs uuid[]; added uuid[]; r jsonb;
begin
  perform bnx.require(a, 2);
  rc := bnx.idem_begin(a, 'grant_ai_connection_accounts', cmd); if rc is not null then return rc; end if;
  if jsonb_typeof(cmd->'account_currency_ids') is distinct from 'array' or jsonb_array_length(cmd->'account_currency_ids') = 0
     or jsonb_array_length(cmd->'account_currency_ids') > 200 then
    perform bnx.fail('VALIDATION_FAILED', 'P0422', 'account_currency_ids: 1 to 200'); end if;
  begin
    select array_agg(distinct x::uuid) into acs from jsonb_array_elements_text(cmd->'account_currency_ids') x;
    select * into c from bnx.ai_connection where id = (cmd->>'connection_id')::uuid for update;
  exception when invalid_text_representation then perform bnx.fail('VALIDATION_FAILED', 'P0422', 'connection_id, account_currency_ids');
  end;
  if c.id is null or c.member_id <> a.member_id or c.revoked_at is not null then perform bnx.fail('NOT_AVAILABLE', 'P0404'); end if;
  if exists (select 1 from unnest(acs) x where x not in (select bnx.actor_visible_acs(a))) then perform bnx.fail('NOT_VISIBLE', 'P0403'); end if;
  select coalesce(array_agg(x), '{}') into added from unnest(acs) x where not x = any(c.account_currency_ids);
  update bnx.ai_connection set account_currency_ids = array(select distinct y from unnest(account_currency_ids || acs) y)
   where id = c.id;
  insert into bnx.ai_connection_subset(connection_id, kind, value)
  select c.id, 'account_currency', x::text from unnest(acs) x on conflict do nothing;
  r := jsonb_build_object('connection_id', c.id, 'added', to_jsonb(added),
         'account_currency_ids', (select to_jsonb(account_currency_ids) from bnx.ai_connection where id = c.id));
  perform bnx.audit(a, 'grant_ai_connection_accounts', jsonb_build_object('connection_id', c.id,
                    'added_account_currency_ids', to_jsonb(added)), cmd, null);                                                      -- 9092
  return bnx.idem_end(a, 'grant_ai_connection_accounts', cmd, r);
end $$;

select bnx.apply_grants();

reset role;
