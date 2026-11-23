# S4 9051 — the second side of a transfer and statement links across corrections: implementation notes

`DRAFT — AI-generated` (Claude). Authoritative once the Owner confirms it.

| Field | Value |
|---|---|
| Migration | `db/migrations/9051_s4_transfer_second_side_correction_links.sql` |
| Release | V1.0-R12 (Worker range 9050–9051) |
| Authority | Owner "确认 9051" 2026-11-22 12:13 (America/Toronto), to the plan of 12:0x (A: the other side of a transfer, B: links follow corrections, C: tests and release, D: data model check first) |
| Issues | Issue-Log ISS-20261122-020, -021, -022, -023 |
| Tests | `tests/py/run_s4_core27.py` (AT-XFER-02, AT-XFER-03, AT-CORR-02); AT-COVER-01 (core26) now expects V-14 `ok` on a statement draft without transfer lines; AT-STM-01 (core20) moves its card statement to the skipped April of the chequing account, since its payment on 2026-02-01 contradicted the entered February chequing statement and is now held (V-14) |

## Data model check (plan item D)

`bnx.journal_source` is keyed by (journal, source row) with roles `origin`, `counterpart`, `matched_confirmation`; `bnx.source_txn_current_link` holds one journal per source row, not one row per journal. One transfer journal can therefore be held by a row of each account. No table change is needed.

## What changes

1. **`bnx.statement_match_problem`** (MODIFY 9049):
   - ISS-021: "already belongs to a statement line" now means a row of the **same** account-currency holds the journal. The other side of a transfer names the transfer journal the first statement posted.
   - ISS-023 (found while testing): an entry posted through an approved plan (a W2 draft, another statement) has its version on its posting batch's activation, not on `journal_entry.ledger_version`; it now counts as posted. Before, only direct postings could be matched.
2. **V-14 in `bnx.intake_validate`** (MODIFY 9050): a statement draft's line that moves another household account (a transfer, typed `lines`) and is dated inside a live statement draft of that account is held `HOLD:COVERED`. A line with `matches_journal_id` posts nothing and is skipped. A statement draft without such lines shows V-14 `ok` (was `n/a`).
3. **NEW `bnx.relink_corrected_source_rows`** and **`bnx.cmd_correct_transaction`** (MODIFY 9030):
   - ISS-020: a correction moves the current link of each statement row of the corrected journal to the replacement when the replacement moves that row's account by the same amount (`released` on the original, `linked` on the replacement, the row's `journal_source` role carried over).
   - ISS-022: `replacement.economic_type` is optional; the replacement then carries that type (its effective type), otherwise the original's type is kept as before. `opening_balance`, `correction_reversal`, `interledger_transfer`, `clearing_resolution` and unknown values are refused (`VALIDATION_FAILED`).
4. **Back-fill**: rows still linked to a corrected journal are moved to its replacement on the same terms, at one new ledger version (none on a database without such rows).

## Decisions

| Id | Decision | Reason |
|---|---|---|
| D-9051-1 `DELEGATED_DECISION` | The second side links with role `matched_confirmation`; the first side keeps `origin` | Same role as a matched hand entry; reports read the link, not the role |
| D-9051-2 `DELEGATED_DECISION` | A link follows a correction only when the replacement moves the row's account by the same amount | Otherwise the row no longer describes the replacement; the member decides with Match source rows |
| D-9051-3 `DELEGATED_DECISION`, beyond the confirmed plan | `replacement.economic_type` on Correct or reverse transaction | Without it a wrong type (ISS-022) cannot be fixed at all: a replacement always inherited the original's type |
| D-9051-4 `DELEGATED_DECISION` | ISS-023 fixed here | Found by AT-XFER-02; matching a transfer journal or a W2 entry is the purpose of this release |

D-9051-1..4 confirmed by the Owner 2026-11-22 13:50 (America/Toronto), "确认 D-9051-1 到 4". Deployed as V1.0-R12 on 2026-11-22 (backup branch `br-red-fog-bd5vjzz8`); verified live: the card row a18150bd followed both corrections (to f35b6171 by the back-fill, to a85661cb by the Owner's correction at ledger version 27), typed `card_repayment` (ISS-020, ISS-022 fixed).

## Skills

`balnexa-statement-intake` 0.6.0 (step 5: entries already in Balnexa include the other side of a transfer; transfer lines checked against the other account's statements; V-14 row) and `balnexa-reconcile` 0.1.0 (new, W3; live-tested on V1.0-R11 data before this release).
