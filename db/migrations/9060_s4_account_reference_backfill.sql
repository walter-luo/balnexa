-- Copyright 2026 Walter Luo
-- SPDX-License-Identifier: Apache-2.0
-- 9060_s4_account_reference_backfill.sql -- R24: an account created in the app without its masked number has no
-- reference, so an AI cannot match its statements to it and may propose it again (ISS-20261204-041; the household's
-- brokerage account ending 542A was created before R23 with the last four characters in its label only).
--   NEW    bnx.label_last4(text): the last four characters that a label shows after a mask (••••, **** or ...), as
--          valid_account_last4 accepts them (9059); null when the label shows none or more than one.
--   DATA   every account with neither masked_display nor reference_display, whose label shows exactly one masked
--          reference, gets masked_display and reference_display '•••• XXXX' and reference_kind masked_number, the
--          values cmd_create_account writes when a masked number is given. Nothing else changes; the count is
--          reported by the migration (NOTICE).
--   The app's account form gains an optional "Last 4 characters" field (PWA, same release), so new accounts carry it.
-- Expand-only (one data back-fill of a display cache).
set role bnx_definer;

-- ---------- NEW bnx.label_last4 ----------
create function bnx.label_last4(p_label text) returns text
language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case when count(*) = 1 and bnx.valid_account_last4(min(m[1])) then min(m[1]) end
    from regexp_matches(coalesce(p_label, ''), '(?:••••|\*\*\*\*|\.\.\.) ?([0-9A-Z]{4})(?![0-9A-Za-z])', 'g') m
$$;

-- ---------- DATA: back-fill the reference of accounts that have none ----------
do $$
declare n int;
begin
  update bnx.account a
     set masked_display = '•••• ' || bnx.label_last4(a.label),
         reference_display = '•••• ' || bnx.label_last4(a.label),
         reference_kind = 'masked_number'
   where a.masked_display is null and a.reference_display is null and bnx.label_last4(a.label) is not null;
  get diagnostics n = row_count;
  raise notice '9060: % account reference(s) filled from the label', n;
end $$;
