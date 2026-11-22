# S4 9049 — statement records, matched hand entries, AI connection accounts: implementation notes

`CONFIRMED` — Owner 2026-11-22 07:45 (America/Toronto) "确认 D-9049". AI-generated (Claude).

| Field | Value |
|---|---|
| Migration | `db/migrations/9049_s4_statement_records_matching_grants.sql` |
| Authority | Owner "确认" 2026-11-21 22:27 (America/Toronto) to the 9049 plan; Owner choice 2026-11-21 21:4x "先限范围，再补关联" for one-off entries (OD-ENT-1) |
| Issues | Issue-Log ISS-20261122-014, -015, -016, -017 (F-SIN-3) |
| Release | V1.0-R10 (Worker range 9048–9049) |
| Tests | `tests/py/run_s4_core25.py` (AT-STREC-01, AT-MATCH-01, AT-MATCH-02, AT-GRANT-01, AT-ACP-SIN-01); PWA AT-AIH-10 (AT-GRANT-UI-01) |

## Findings

| Issue | Finding |
|---|---|
| ISS-016 (HIGH) | Approving a statement plan wrote only its journals. `statement`, `statement_event`, `source_txn` and `journal_source` stayed empty after six posted statements, so F6 showed no latest statement and summed every repayment ever made (765.53), and F7, R31 and the line duplicate check against imported rows had nothing to read. The AI-first design (G1) required these rows; 9043 did not write them |
| ISS-014 | A purchase entered by hand and later read from the statement was posted twice: no statement line could stand for an existing entry |
| ISS-015 | A member could not add an account to an existing AI connection; the statement-intake skill sent members to a screen action that did not exist |
| ISS-017 (F-SIN-3) | CI of this PR (AT-ACP-01-08 on PostgreSQL 17): approving an account proposal runs the account and opening commands with idempotency keys `acct-proposal-<uuid>` and `acct-proposal-opening-<uuid>`. The key is not an identifier key for the SIN guard, so a Luhn-valid 9-digit run in the UUID refused the approval with `SIN_CANDIDATE`: 35 in 20,000 UUIDs per key (`bnx.sin_json_has`), about 0.2% of approvals. The key is fixed per proposal, so that proposal could never be approved. Present since 9010; not caused by 9049. Fixed in 9049 (MODIFY `cmd_resolve_account_proposal`, 9047 body): the keys keep their prefixes and are derived from the proposal id as letters only (the `digitless_id` mapping of 9024) |

## What changes

1. **`bnx.statement_record`** (NEW), called by MODIFY `wrk_activate_plan` (9010) when the plan has a statement scope. Once per plan it writes:
   - an evidence object with `storage_kind = 'pending'`, no R2 key, size 0 (unknown) and `unverified`: Balnexa does not hold the original yet (G2);
   - its document (`card_statement`, `investment_statement` or `bank_statement` by account kind; issue date = period end);
   - the statement with the printed opening and closing balances and the sign convention;
   - a `confirmed` statement event at the activation version, with the plan id, Drive file id, institution and last 4 digits;
   - per line a `source_txn` (ledger-sign amount, the line's date, the plan's fingerprint), its `journal_source` (`origin`, or `matched_confirmation` for a matched line) and a `linked` source-link event (which keeps `source_txn_current_link`).
   The migration back-fills every activated statement plan at the version of its activation.
2. **Matched hand entries.** A statement line may carry `matches_journal_id` (MODIFY `cmd_draft_statement` 9043 and `plan_create` 9040; no category, no lines). NEW `statement_match_problem` says why a match does not hold: entry not posted, corrected or a reversal, already a statement line's, named by two lines or by another live draft, a different movement on this account, more than 7 days apart. V-13 in MODIFY `intake_validate` (9046) holds such a draft (`HOLD:MATCH (seq … why)`); V-07 and V-09 skip matched lines. MODIFY `wrk_post_plan_chunk` (9008) checks again and sets the item's journal to the hand entry without posting; if the match no longer holds, the plan goes `stale`.
3. **`cmd_grant_ai_connection_accounts`** (NEW, tier 2, PWA): the member adds accounts they can see to one of their own, unrevoked AI connections (`ai_connection.account_currency_ids` and an `ai_connection_subset` row). AI callers, invisible accounts and revoked connections are refused.
4. **PWA.** Settings → AI connections: **Add accounts** (tick accounts not yet shared). Draft screen and line review: a matched line reads "matches an entry already posted (counted once)" and offers no category.
5. **Skill `balnexa-statement-intake` 0.5.0:** look for hand entries with `fin.reports.f2` and match them; V-13 in the checks table; the ACCOUNT_EXISTS sentence points to **Add accounts**.

## Decisions taken here

| ID | Decision | Reason |
|---|---|---|
| D-9049-1 `CONFIRMED` (Owner 2026-11-22 07:45 "确认 D-9049") | The statement's evidence is a `pending` evidence object of size 0 until G2 registers the Drive file | `statement.document_id` and `document.evidence_object_id` are NOT NULL; `pending` exists since 9004 for originals not yet stored |
| D-9049-2 `CONFIRMED` (Owner 2026-11-22 07:45 "确认 D-9049") | A match must be on the same account, the same movement and within 7 days | Card postings lag purchases by a few days; a wider window invites wrong matches |
| D-9049-3 `CONFIRMED` (Owner 2026-11-22 07:45 "确认 D-9049") | AI connection accounts can only be added; removal stays "revoke and connect again" | The consent subset table is append-only (9009); removal would need a new event model |
| D-9049-4 `CONFIRMED` (Owner 2026-11-22 07:45 "确认 D-9049") | `statement_record` runs inside activation and fails it closed on error | A statement without its records would repeat ISS-016 |
| D-9049-5 `CONFIRMED` (Owner 2026-11-22 07:45 "确认 D-9049") | F-SIN-3 is fixed in 9049 (Owner choice 2026-11-21 23:5x "在 9049 里一起修"), in the one command, by digit-free keys; the detector is unchanged | Same narrow approach as F-SIN-2 (D-9047-3); a proposal hit by the defect must be approvable in R10 |

## Limits

- G2 (Drive file identity and hash) is still deferred: the evidence object says only that an original exists somewhere.
- A member's R1 statement import (`create_import_plan` with a statement scope) carries no printed values: its statement keeps the ledger-sign opening and closing, the plan's date range and `asset_positive` (found by AT-PLAN-05).
- `source_txn.bank_ref` stays empty for AI statements (the plan item does not keep it); the fingerprint does include it.
