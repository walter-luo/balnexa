# S4 9050 — covered statement periods and the R09 opening: implementation notes

`DRAFT — AI-generated` (Claude). Authoritative once the Owner confirms it.

| Field | Value |
|---|---|
| Migration | `db/migrations/9050_s4_covered_period_cashflow_opening.sql` |
| Release | V1.0-R11 (Worker range 9049–9050) |
| Authority | Owner "确认ISS-018 和 ISS-019 修复方案，确认 9050" 2026-11-22 10:04 (America/Toronto), to the plan of 09:5x (V-14 holds, direct posting refused) |
| Issues | Issue-Log ISS-20261122-018 (V-14, direct posting), ISS-20261122-019 (R09) |
| Tests | `tests/py/run_s4_core26.py` (AT-COVER-01, AT-COVER-02, AT-R09-02); AT-OUT-05 (core19) now reaches R09's unavailable branch with an account that has no opening at all, since an account opening later counts as 0 |

## What changes

1. **NEW `bnx.statement_covering(acid, date)`**: the period (`from..to`) of a live statement draft of the account-currency that contains the date, or null. Live: its plan is not `void`, `superseded`, `stale` or `suspended` (waiting for approval, approved, posting or posted). Only statement drafts count, because their lines post the journals of the period. A document statement reconciled against journals entered apart (R15 reconciliation, `bnx.statement` without a statement plan) does not cover its period: there, entering the journals of the period is the normal path (the first regression run showed it: AT-RCN-01, AT-RCN-03, AT-OUT-03).
2. **V-14 in `bnx.intake_validate`** (MODIFY 9049): for a plan without statement scope (transaction and transfer drafts, AI or member; import plans), every item whose `transaction_date` lies in a live statement of an account-currency its lines touch is held: `HOLD:COVERED (seq N date in statement from..to)`, hold reason `COVERED`. Statement drafts show `n/a` (V-05 covers them). Re-validation (for example `fin.draft.validate`, or after the statement draft is withdrawn) clears the hold.
3. **`bnx.cmd_post_transaction`** (MODIFY 9040): the same rule refuses a direct posting with `COVERED_BY_STATEMENT` (P0409); nothing is posted. The PWA shows "A statement already covers this date…".
4. **R09 `bnx.q_cashflow_statement`** (MODIFY 9013): an account whose opening is after the date counts as 0 at the opening and closing, as F1 and F5 leave it out of their totals; the warning `BALANCE_BEFORE_OPENING` names the case. Only another status (no opening at all) leaves opening, closing and `reconciles` null with `BALANCE_NOT_AVAILABLE`.

## Decisions

| Id | Decision | Reason |
|---|---|---|
| D-9050-1 `CONFIRMED` (Owner 2026-11-22 10:04) | A draft inside a covered period is held, not only flagged | B2: a wrong entry cannot get in. A missing statement line is corrected on the statement, not by a separate entry |
| D-9050-2 `CONFIRMED` (Owner 2026-11-22 10:04) | A direct posting inside a covered period is refused | The PWA "Add" path posts directly for members who may post; without this the double count stays open there |
| D-9050-3 (confirmed by the Owner 2026-11-24 07:02, G4) | Only statement drafts cover a period, while not void, superseded, stale or suspended; the date compared is the item's `transaction_date` | Their lines are the journals of the period; a document statement is reconciled against separate journals. The same date the statement lines and V-12 use; a pending statement already claims its period |
| D-9050-4 (confirmed by the Owner 2026-11-24 07:02, G4) | Import plans (`create_import_plan`) are held the same way | They are not statements; their rows would double a statement's lines |
| D-9050-5 (confirmed by the Owner 2026-11-24 07:02, G4) | The PWA message does not name the period | The Worker exposes only the error code of a database refusal, never its detail |

## Skills

`balnexa-entry` 0.1.1 (V-14 row in step 7; step 4 says Balnexa now holds or refuses such entries) and `balnexa-reports` 0.1.1 (the two balance warnings as R09 now returns them). `balnexa-statement-intake` is unchanged.
