<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# Balances and the net worth trend on a growing ledger (9096)

Status: Builder-tested; see `EVIDENCE/regression/` for the full regression of the branch. Not reviewed, not merged, not deployed.

## The problem

Found in use on 2026-12-25: the app's Home screen took a very long time and the balance sheet (RP-01) ended with an error.
All numbers below come from synthetic ledgers of the same shape.

1. `bnx.balance_at` joined every visible journal to the lines of one account. The small tables (`account`, `account_currency`,
   `currency`, `opening_anchor_version`) had never been analyzed, because autovacuum waits for 50 changed rows. The planner
   expected one row and compared each journal with each line, so one balance cost the square of the ledger. Home asks for
   about a hundred balances.
2. RP-02 called `bnx.effective_posting_date` for every ledger line, period and currency. A function with `SECURITY DEFINER` and a
   fixed `search_path` is never inlined, so each call is a real one: 3.7 million calls for one year on a ledger of 10,000 journals.
3. An upgrade or a restore leaves the planner without statistics, which brings back point 1.

## What 9096 changes

| Object | Kind | Notes |
|---|---|---|
| `bnx.balance_at` (0103) | replaced, same signature | starts from the lines of the account; the rules of `bnx.visible_at` and `bnx.effective_posting_date` are inline |
| `bnx.rpt_b02` (9076) | replaced, same signature | the same two rules inline; the journals of a period are read once; a period opens with the closing of the one before it. RP-02 stays at definition version 1: its text is the same, so saved reports recompute to the same bytes |
| `bnx.refresh_statistics()` | new, internal | `ANALYZE` of every table of `bnx_definer`; `autovacuum_analyze_threshold = 5` where a table has no own setting. No role of the app may call it |
| `db/tools/run_migrations.py` | changed | calls it after the last migration, in a transaction of its own; a failure is a `WARN` line, exit code 0 |
| `deploy/upgrade_release.py` | changed | calls it after the commit and again when the release is `UP_TO_DATE`; the result has `"statistics": "REFRESHED"` or `"FAILED: ..."` |

`bnx.visible_at` and `bnx.effective_posting_date` are unchanged; other functions use them. A change of the visibility or posting
date rule must now be made in four places: these two functions, `bnx.balance_at` and `bnx.rpt_b02`. AT-BR-S41 compares them.

A journal has either its own ledger version or a batch (`journal_entry_check`), and a batch has at most one activation
(`posting_batch_event_pkey`), so the rewritten test cannot count a journal twice or differ from `visible_at`.

`ANALYZE` and the threshold take a `SHARE UPDATE EXCLUSIVE` lock: reads and writes go on. `bnx_audit.audit_event` belongs to
`balnexa_audit_owner` and is left to autovacuum.

### After a restore

The restore tool is changed with the restore fix of the same release, not here. It calls `bnx.refresh_statistics()` as
`bnx_definer` after the load. A database restored at a schema before 9096 does not have the function: run `analyze` instead.

## Measured

Database time on one development machine, PostgreSQL 17, synthetic data; the 15 s limit is that of the role `bnx_app`.

| Ledger | Reading | Before | After |
|---|---|---|---|
| 1,055 journals | the reports of Home together, small tables never analyzed | 47.7 s | 0.9 s (new `balance_at` alone) |
| 1,055 journals | RP-02, one year by month, statistics present | about 5 s | 0.3 s |
| 10,000 journals | balance list (F1), statistics present | 0.9 s | 0.2 s |
| 10,000 journals | RP-02, one year by month | over 15 s, refused | 1.5 s |
| 10,000 journals | RP-04, one year (not changed) | 2.7 to 3.7 s | 3.6 s |

RP-04 is the slowest report left. It stays far below the limit at ten times today's size, so it is not changed here.

## Tests

AT-BR-S41 (`tests/py/br_cases_balance_perf.py`, fixture `S41_balance_history.json`, oracle `br-oracle/1.35` `balance_history()`):

- `balances`: 1,512 balances (21 steps, 4 accounts, 18 dates) equal the oracle, each at the ledger version of its step, with confirmed
  posting dates, corrections, an activated, a sealed and a voided batch and a revised opening. The released functions, read from
  their migration files, give the same balances and, for 84 reports, the same RP-02 text.
- `mutation`: 18 changed rules are all noticed.
- `cost`: on 1,200 journals with small tables never analyzed, one balance reads 204 rows; the released function reads 123,725. RP-02
  calls no function per line. Rows and calls are counted, not seconds.
- `statistics`: upgrade from the released schema 9094, own thresholds kept, later tables covered, no role of the app can call it, a
  failure leaves the migrations in place.

AT-BR-LIFE checks the statistics field of the upgrade tool. Batches in the S41 fixture are seeded; the posting queue has its own cases.

NOT_TESTED: the time on the production instance after the upgrade.
