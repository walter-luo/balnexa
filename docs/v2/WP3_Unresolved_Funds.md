<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# WP3 Unresolved Funds and transfer sides in any order (9063)

BR V2.0 Draft-05: BR-ACC-5, BR-ACC-6, BR-IN-4, BR-RPT-3. Acceptance: AT-BR-S03 (both orders), AT-BR-S04, AT-BR-S23.

## What changed

| Object | Change |
|---|---|
| `bnx.clearing_item_event` | New events `partially_resolved`, `resolution_reversed`; column `amount`. `resolved` still means fully resolved, as every existing reader (F7, R30, reconciliation, `cmd_match_clearing`) assumes. |
| `bnx.unresolved_ledger_account(cur)` | The household clearing ledger account "Unresolved Funds CUR". |
| `bnx.clearing_item_exposure(item, as_of, v)` | Signed clearing balance of one item from the clearing lines of its own journals dated on or before `as_of` and visible at `v`. Positive = outgoing, negative = incoming. Items are read by date, so a transfer whose sides straddle a cutoff is one in-transit item at that cutoff. |
| `cmd_open_unresolved` (tier 2) | One known-account movement against Unresolved Funds: `unclassified_movement` or `transfer_in_transit` (first side of a household transfer). Economic type `transfer_to_clearing`: never income or expense. |
| `cmd_resolve_unresolved` (tier 2) | Full or partial resolution, in the item currency, into a household account (the other transfer side) or an income or expense category. Economic type `clearing_resolution`. |
| `cmd_reverse_unresolved_resolution` (tier 2) | Reverses one resolution through `journal_correction`; the original stays. On a fully resolved item the restored amount becomes a new item (`payload.reopens`). Since 9093 this also works for a resolution into a category, and `correct_transaction` refuses a resolution (`NOT_CORRECTABLE`); see `BR_TAX_5_Tax_Tags.md`. |
| `bnx.insert_journal` | MODIFY: a `clearing_resolution` into a category may have no account line (the 9008 rule already allowed X/I reclassification). |
| `bnx.rpt_journal_visible` | MODIFY: such a journal is visible when its item's account-currency is visible. |
| RP-15/1 `q_rp15_unresolved_funds` | Open items at `as_of`: direction, gross open amount, age in calendar days, history; per currency `unresolved_out`, `unresolved_in`, `signed_clearing`. |
| RP-01/1 `q_rp01_net_worth` | MODIFY: per currency `unresolved_out`, `unresolved_in`, `signed_clearing`, `provisional_net = known_net + signed_clearing` (labelled provisional), `complete`, flag `UNRESOLVED_FUNDS_OPEN`. |

## Semantics recorded for review

- One economic event, one movement: the second side of a transfer and every resolution are `clearing_resolution` journals, so they are not new movements. The BR adapter counts movements as journals other than `opening_balance`, `clearing_resolution` and `correction_reversal`.
- Resolution across currencies is refused (`CURRENCY_MISMATCH`). Cross-currency settlement of an item belongs to WP5 (FX).
- Automatic linking of the second side when a statement arrives (BR-IN-4) is an intake concern and is wired in WP4; the commands here are the ledger effect it will use.

## Evidence (local PG16 16.15)

AT-BR S01, S02 (2), S03 (b_first, a_first), S04, S23: PASS. Oracle `br-oracle/1.1` reproduces every BR literal first (`python3 tests/oracle/br_oracle.py`). S23 also asserts history: events opened, partially_resolved, resolution_reversed and one corrected resolution journal.

## AT-BR-S24 statement variants (2026-12-16)

No schema change. The statement variants run on the built intake and reconciliation path (9043–9051): `draft_statement`,
`intake_validate` (V-04 BALANCE_CHAIN, V-05 COVERAGE, V-11 continuity, V-12 BEFORE_OPENING), `statement_record`,
`run_reconciliation` and `q_reconciliation_coverage`.

| Variant | Fixture | Asserted |
|---|---|---|
| `worked` | `S24_worked.json` | Opening baseline and observations (BR-ACC-8), from the WP3 pass |
| `never_automatic` | same | No automatic correction of a difference |
| `statements` | `S24_statements.json` | Account A baseline 100.00 on 2026-01-01: January matched; March after an omitted February is accepted with finding GAP and reconciles `incomplete_history` with no adjustment; a statement overlapping March is held (COVERAGE); an April statement whose opening breaks the chain is held (BALANCE_BREAK); account B rows dated before its baseline are held (BEFORE_OPENING). Every held plan is refused on approval (PLAN_HELD) and withdrawn. Coverage gaps A `2026-02-01..2026-02-28`, B none |
| `baseline_refusals` | same | After a posting on 2026-01-10, an AI connection cannot set an opening (FORBIDDEN_CHANNEL) and an Owner revision of the baseline to 2026-02-01 is refused (ANCHOR_WOULD_EXCLUDE_POSTINGS); journals and the balance 110.00 are unchanged |

Oracle `br-oracle/1.8` computes the statement outcomes independently (`statement_recon`): balance chain, overlap with an
accepted statement, rows on or before the baseline, break against the previous accepted closing, GAP when a period is skipped
with equal balances, and `incomplete_history` while any day from the baseline to the period end is uncovered. Coverage gaps are
reported only up to the last accepted statement, as `q_reconciliation_coverage` does. Local PG16 16.15: AT-BR-S24 PASS (4 of 4
variants).
