# RESTORE-REF-01: a ledger whose accounts carry a last four can be restored

Status: Implemented and Builder-tested on synthetic data. Not merged, not deployed. Production runs V2.0-R03 (schema 9094).

Requirement: BR V2.1 BR-BKP-3 (the backup alone restores the ledger). Tests: AT-BR-S12, variants `account_reference_head`,
`account_reference_9094`, `account_reference_mutant`. Migration: `9100_v2_restore_account_reference.sql`. Release record:
UPG-R03-04.

## 1. Defect

Found by the production restore drill of 2026-12-24 (FAIL, `LOAD_FAILED`), the first drill of a ledger whose accounts carry a
last four. The backup itself was complete.

The trigger `t_account_reference_initial` (9061) writes the first reference row of a new account. It also ran while a backup was
loaded and wrote a row for every restored account that has a last four or a managed reference:

- format `copy/1`: the rows of the backup then met those rows, `duplicate key value violates unique constraint`;
- format `pg_dump`: the trigger's own row could be refused before that, `violates foreign key constraint`.

The load is one transaction, so a failed restore left an empty target. No ledger was changed. A search of all migrations found
no other insert trigger that writes rows without asking `bnx.restore_mode()`.

## 2. Change

| Object | Change |
|---|---|
| `bnx.trg_account_reference_initial()` (9100) | replaced: returns at once when `bnx.restore_mode()`; the rest is the text of 9061 |
| `bnx_exec.restore.hold_reference_trigger` | new: on a target whose trigger function does not ask `bnx.restore_mode()`, the trigger is disabled before the data and enabled after it, inside the load transaction; nothing on any other target |
| `bnx_exec.restore.load_rows` | new: the common end of `load_dump` and `load_copy`; after the load it runs `analyze` |

No table, grant, catalog entry or stored row changes. Expand-only.

Why both the migration and the program: a restore prepares its target at the schema of the backup. The migration repairs backups
taken from 9100 on; a backup taken before it (production's are at 9094) needs the program. The program decides from the
function it finds in the target, not from a version number.

Why `analyze`: a new database has no planner statistics, and autovacuum does not reach tables with few changed rows. Without
statistics on the small account tables a balance list took about 8 seconds in production (2026-12-25).

## 3. Tests

Accounts of `S07_identity.json`: last fours, one of them at two banks and one on two cards, replaced and supplementary cards,
managed references. The expected reference rows come from the fixture.

- head and 9094, each with both backup formats: the load succeeds, the reference rows and the header facts equal the source, the
  audit chain verifies, no trigger stays disabled, the small account tables are analyzed, and an account created after the
  restore gets exactly one reference row.
- negative: a second load is refused with `RESTORE_TARGET_NOT_EMPTY` and leaves no trigger disabled.
- mutant: with the trigger function of 9061 put back, a load without the program's handling fails; with 9100 it succeeds.

Before the change the head and 9094 variants failed in both formats with the two errors of section 1.

Not tested: a restore of the production backup with this program. The next production drill after the release shows it.

## 4. Operation

- A restore or drill that uses the program of V2.0-R03 or older on a backup from 9061 on still needs the manual step: disable the
  trigger in the empty target before the load, enable it after the load.
- The backup repository carries that step in its drill workflow since 2026-12-24. Remove it when the repository moves to the
  release that contains this change; until then it does no harm.
