-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9100_v2_restore_account_reference.sql -- RESTORE-REF-01 (UPG-R03-04; BR V2.1 BR-BKP-3): a ledger whose accounts carry a last
-- four or a managed reference can be restored. docs/v2/RESTORE_REF_01_Account_Reference.md.
--   MODIFY bnx.trg_account_reference_initial() (9061): during a restore (bnx.restore_mode()) it writes nothing. The backup holds
--          the reference rows; the rows the trigger wrote for the restored accounts collided with them and the load failed.
--          Changed line "-- 9100"; the rest is the text of 9061.
-- Expand-only: no table, grant, catalog entry or stored row changes. bnx_exec.restore does the same for a target below 9100.
set role bnx_definer;

create or replace function bnx.trg_account_reference_initial() returns trigger
language plpgsql set search_path = pg_catalog, pg_temp as $$
declare l4 text := bnx.display_last4(new.masked_display); v bigint;
begin
  if bnx.restore_mode() then return null; end if;                                                                       -- 9100
  select version into v from bnx.ledger_state;
  if new.managed_reference is not null and btrim(new.managed_reference) <> '' then
    insert into bnx.account_reference_event(account_id, kind, managed_reference, effective_from, recorded_version, actor_member_id, reason)
    values (new.id, 'MANAGED', btrim(new.managed_reference), current_date, coalesce(v, 0), new.created_by, 'account created');
  elsif l4 is not null then
    insert into bnx.account_reference_event(account_id, kind, last4, effective_from, recorded_version, actor_member_id, reason)
    values (new.id, 'PRIMARY', l4, current_date, coalesce(v, 0), new.created_by, 'account created');
  end if;
  return null;
end $$;

reset role;
