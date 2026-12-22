# GOLIVE-R02-01: the clean-start reset locks before it compares

Status: Implemented and Builder-tested on synthetic data. Not merged, not deployed. Production stays on V2.0-R02 (schema 9089)
until the Owner authorizes the next release.

Requirement: BR V2.1 BR-RST-1 (a final encrypted archive, verified recoverable, before the reset; nothing cleared that the
archive does not hold). Test: AT-BR-S13, new variant `reset_race`. Migration: `9092_v2_clean_start_lock.sql`.

## 1. Defect

Found by the independent review of the V2.0-R02 go-live preparation (GOLIVE-R02-01) and confirmed by the Builder.

`bnx.clean_start_reset` (9088) compared the business tables with the final archive first and locked them only at its TRUNCATE:

1. A posting is written in an open transaction (not yet visible to others).
2. The reset compares: the final archive still equals the committed tables, so it is VERIFIED.
3. The TRUNCATE waits for the posting's transaction.
4. The posting commits. The caller is told that it succeeded.
5. The TRUNCATE gets its lock and clears the table, with the posting. The final archive does not hold it.

Reproduced on 2026-12-22 at schema 9090 on PG16 C, PG17 C and PG17 ICU: the archive was at ledger version 15, the posting
committed at version 16, and the reset ended successfully with the posting in neither place.

Exposure: the reset has never run on a real instance. Production was installed fresh with V2.0-R02 and needs no clean start, so
no real data was at risk. The defect matters for any later use of the clean start.

## 2. Change (9092)

| Object | Change |
|---|---|
| `bnx.clean_start_lock()` | new, internal (no grant). ACCESS EXCLUSIVE on every CLEAR and PARTIAL table of `bnx.clean_start_class` and every business table, in one statement with NOWAIT |
| `bnx.clean_start_check_jobs()` | new, internal (no grant). The `CLEAN_START_JOB_RUNNING` check of 9088, unchanged, as a function |
| `bnx.clean_start_reset(text)` | replaced: isolation check, lease check, locks, lease check again, and only then the final-archive comparison. Everything after that is the text of 9088 |
| `bnx.cmd_grant_ai_connection_accounts(jsonb, jsonb)` | replaced: one audit subject key renamed; a separate defect, see section 6 |

No table, grant, catalog entry or stored row changes. Expand-only.

Why the comparison is now safe: in READ COMMITTED each statement of the function reads a new snapshot. The comparison starts
after the locks are held, so it sees every posting that was committed before, and no other session can write until the reset
commits. A posting that commits while the reset waits makes the archive STALE and the reset refuses.

Why NOWAIT and a retry instead of a plain LOCK: a plain LOCK of about 140 tables waits while it holds the ones it already has.
That can deadlock with a writer that takes tables in another order, and it makes every reader of the app queue behind it. Here
an attempt that finds one table in use returns all of them (subtransaction), sleeps 100 ms and tries again.

Why ACCESS EXCLUSIVE: TRUNCATE needs it anyway. A weaker lock would have to be upgraded later, which can deadlock.

### New refusals of `clean_start.py reset` (exit 2; nothing cleared, `RESET` not consumed)

| Code | Meaning | What to do |
|---|---|---|
| `CLEAN_START_BUSY` | another session kept using a table for 15 seconds | end that session's work, run the reset again |
| `CLEAN_START_ISOLATION` | the reset was called in a REPEATABLE READ or SERIALIZABLE transaction | use the tool, or a READ COMMITTED transaction |
| `FINAL_ARCHIVE_STALE` (existing) | now also when a posting was committed while the reset waited | take a new backup with its drill, then run the reset again |

The 15 seconds equal the statement limit of the app's role (`bnx_app`: `statement_timeout` 15 s,
`idle_in_transaction_session_timeout` 5 s), so an ordinary request ends or is ended by its own limits.

## 3. Tests

AT-BR-S13 `reset_race` (`tests/py/br_cases_clean_start_lock.py`; expected values in `tests/fixtures/br/S13_clean_start.json`).
The instance is the one of `dry_run` at its final reset. Every scenario runs on its own copy of that database, with real
concurrent sessions.

| Scenario | Expected |
|---|---|
| `commit_while_waiting`: the posting commits while the reset waits | `FINAL_ARCHIVE_STALE`; the posting and all other journals kept; `RESET` not consumed |
| `writer_stays_open`: the writer never ends | `CLEAN_START_BUSY` after 15 to 30 seconds; meanwhile the app reads balances and the writer posts again; nothing changed |
| `write_during_reset`: a posting is sent after the reset's work, before its commit | it waits for the reset, then is refused `LEDGER_ACCOUNT_NOT_FOUND`; the ledger stays empty |
| `isolation`: REPEATABLE READ, SERIALIZABLE | `CLEAN_START_ISOLATION` |
| `job_running`: an open lease and a table in use | `CLEAN_START_JOB_RUNNING` at once, without waiting for the lock |
| mutant `no_lock`: the function without its lock (the order of 9088) | the posting is lost: the scenario detects the defect |
| mutant `lock_after_comparison`: the lock taken after the comparison | the posting is lost: the order is what matters |

`dry_run` passes unchanged except for the schema head. Clean install and upgrade: every suite installs the whole chain;
AT-BR-S35 and AT-BR-LIFE upgrade to the newest head. AT-INV-01 declares the two new functions.

The isolation check is a second safeguard, not the fix. With the check removed, a one-off trial on PG16 (REPEATABLE READ and
SERIALIZABLE) did not lose the posting: PostgreSQL stopped the reset with "could not serialize access due to concurrent update".
The check gives a clear refusal before any work and does not depend on which rows the writer happened to change.

Regression results: `EVIDENCE/regression/` (records named by the tested commit).

## 4. Limits

- After the locks are held the reset still takes the `RESET` authorization row, the ledger version and the audit chain's lock. A
  command that holds one of these and then wants a cleared table can form a deadlock; PostgreSQL ends one of the two and
  nothing is lost or half cleared. This was so in 9088.
- `bnx.clean_start_archive_begin` and `bnx.release_upgrade_begin` (9089) compare with the final archive without a lock. They clear
  nothing, and the reset compares again under its lock.
- The app does not answer while the reset holds its locks (a short time on a household database). The reset is an attended step.
- The manual workaround of the go-live preparation (locking the tables by hand before calling the function) is not needed from
  9092 on. It stays valid for a database at 9088 to 9091.

## 5. Release notes for the next release

- Order with the other changes: 9090 (PR #99), 9091 (report snapshot language), 9092 (this), 9093 (BR-TAX-5). The later merge
  regenerates `release/manifest.json` and sets the Worker's range and the S13 fixture's `schema_head` to the then newest
  migration.
- Worker range: the release rule R1 lets the Worker serve the newest migration and the one before it. Production is at 9089, so a
  release that carries more than one migration has a Worker that does not serve 9089: the Gateway answers 503 from the Worker's
  deployment until the migrations are applied (or the other way round, the running Worker does not serve the new schema). The
  release preparation must plan this short window or widen the range deliberately. This change does not decide it.
- CI: the `db-tests` limit is 120 minutes (75 before); one PG16 run was cancelled at 75 minutes with no test failed.

## 6. Also in 9092: an account that could not be added to an AI connection

Found while the first CI run of this change was examined (job `db-tests (16, c)` at 502086a). It has nothing to do with the clean
start and exists since 9049; it is fixed here because it can fail any CI run at random.

- Defect: `bnx.cmd_grant_ai_connection_accounts` (Menu, AI connections, add accounts) wrote the added accounts into its audit
  subject under the key `added`. The SIN guard of `bnx.audit` exempts a UUID only under an id key, so it read these UUIDs as text.
  A UUID that holds a Luhn-valid run of nine digits was refused as `SIN_CANDIDATE`, and again at every new attempt. Measured on
  20,000 random UUIDs: 37 (about 2 in 1000). No data was lost or exposed; the account could only not be added this way.
- Fix: the key is now `added_account_currency_ids`. The command's answer keeps its field `added`. Audit rows written before keep
  their old key.
- Test: AT-GRANT-02 (`tests/py/run_s4_core25.py`) adds an account with such a UUID: `SIN_CANDIDATE` before the change, added
  after it; a SIN-shaped free value in the same command is still refused.
- Other commands: the 144 calls of `bnx.audit` in the installed functions were listed with their subject keys and read by hand.
  No other key holds a UUID outside the exemption (141 subjects are literal; the other three hold id keys or booleans).
- The CI failure: AT-AIH-10 (add an account to an AI connection in the app) waited 30 seconds for the success message. This
  defect produces exactly that, and AT-GRANT-01 failed with `SIN_CANDIDATE` on 2026-12-12 in the same command. The log of the
  failed run does not keep the refusal, so the cause of that one run is likely, not proven. AT-AIH-10 now stops at the first
  answer the app shows and reports its text.
