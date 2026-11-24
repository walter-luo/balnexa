# S4 9052 — reconciliation after a correction inside a statement period: implementation notes

`DRAFT — AI-generated` (Claude). D-9052-1..3 confirmed by the Owner 2026-11-23 16:34 (America/Toronto), "确认 D-9052-1 到 3".

| Field | Value |
|---|---|
| Migration | `db/migrations/9052_s4_recon_correction_pairs.sql` |
| Release | V1.0-R13 (Worker range 9051–9052) |
| Authority | Owner "9052：修 ISS-024" 2026-11-23 07:33 (America/Toronto), to the proposal of 2026-11-22 (fix the correction pair in RC-03 and RC-14, add a test, reconcile 0.1.1, record D-9051-1..4) |
| Issues | Issue-Log ISS-20261122-024 |
| Tests | `tests/py/run_s4_core28.py` (AT-RCN-CORR-01). Run without 9052 it fails: the reversal appears as RC-02 and as a match candidate, the item findings sum to 0 against a difference of 30 (C4 false) and RC-14 is raised |

## What was wrong

`bnx.journal_counts_at` leaves out a corrected journal but keeps its reversal. A correction posts a reversal and, optionally, a replacement; the corrected journal and its reversal net to zero. The reconciliation engine (9012) enumerated ledger legs with `journal_counts_at`, so after a correction inside a statement period it saw the reversal as a movement of its own:

- RC-03 (ledger leg without a statement row) was raised for the reversal and for the replacement, with effects that cancel; or, when a statement row had the reversal's amount and date, RC-02 (a second unlinked journal) named the reversal;
- the item findings therefore never closed the difference (C4 false), every finding stayed probable, and RC-14 repeated the replacement as a subset;
- `match_leg_candidates` (Match source rows) offered the reversal as a ledger leg for a statement row of the same amount.

Live case (2026-11-22, ledger version 28): chequing statement 2026-11-01..15, run 27a0c430, exceptions 05df48cf (RC-03 reversal 3c4c38c5, −193.99), af2e57e3 (RC-03 replacement a85661cb, +193.99), e814881b (RC-14), 84ee46cc (RC-11).

## What changes

1. **NEW `bnx.journal_leg_counts_at(journal, v)`**: `journal_counts_at` and not the reversal of a correction recorded at or before `v`. The corrected journal and its reversal are left out together; the replacement stays.
2. **`bnx.recon_evaluate_statement`** (MODIFY 9012): RC-07, RC-02 and RC-03 use `journal_leg_counts_at`. RC-14 builds its candidates from the RC-01/03/05 findings, so it follows.
3. **`bnx.match_leg_candidates`** (MODIFY 9012): same change for Match source rows.

Unchanged: `journal_counts_at` itself (reports and balances use it as they did), the pending-batch count and RC-06 (clearing items), `recon_evaluate_observation` (it compares balances only), and every run and exception already recorded.

## Decisions

| Id | Decision | Reason |
|---|---|---|
| D-9052-1 `DELEGATED_DECISION` | Leave the corrected journal and its reversal out together in the leg rules, through a new helper, instead of changing `journal_counts_at` | `journal_counts_at` is used by reports, matching checks and history; changing it would move figures elsewhere. The leg rules need "movements that stand", which is a narrower question |
| D-9052-2 `DELEGATED_DECISION`, beyond the confirmed plan | Apply the same helper to `match_leg_candidates` | Same defect in Match source rows: a reversal could be matched to a statement row; found while writing the test |
| D-9052-3 `DELEGATED_DECISION` | Runs and exceptions already recorded are not rewritten; the member runs reconciliation of the statement again | Runs and exceptions are an append-only record of what was evaluated at a version (§D7). The readers (`fin.reconciliation.exceptions`, R30) show the latest run of each statement only, so the new run replaces the earlier findings there |

## Skills

`balnexa-reconcile` 0.1.1: patterns for findings of an earlier run superseded by a new one, a coverage gap from an opening date earlier than the first statement, and a payment that is on one account's statement only.

## Deployment and live verification

Deployed as V1.0-R13 on 2026-11-23 (~21:40 UTC): backup branch `br-soft-cake-bd86hiwj` (`backup-pre-upgrade-9051-to-9052`), Worker version 7db34aec, installer "OK migrations=64 head=9052 privilege_violations=0", health `schema_head` 9052. The Owner ran reconciliation of the chequing statement 2026-11-01..15 again: run f577d20d at ledger version 29, difference 193.99, two findings — RC-03 on the replacement a85661cb (+193.99; C4 ok, deterministic sum 193.99) and RC-11 (no statement for 2026-10-02..10-31). The reversal is no longer named; R30 shows the latest run only. Issue-Log ISS-20261122-024 FIXED-IN-V1.0-R13.

Skills published by the Owner 2026-11-23 16:58: `balnexa-statement-intake` 0.6.0 and `balnexa-reconcile` 0.1.1 (household skill index rows 20 and 22).
