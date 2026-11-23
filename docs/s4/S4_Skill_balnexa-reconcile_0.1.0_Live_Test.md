# Skill balnexa-reconcile 0.1.0 — live tests on V1.0-R11 and V1.0-R12 (2026-11-22)

`DRAFT — AI-generated` (Claude). Authoritative once the Owner confirms it.

| Field | Value |
|---|---|
| Skill | `skills/balnexa-reconcile/SKILL.md` 0.1.0, 8753 bytes, SHA-256 `81a8a6cc45d01a7239375e62afe55f593d3dcbdfb9112b46ad3c6fa09137500b` (0.1.1 adds the patterns found here) |
| Instance | balnexa-test, synthetic data only; T1 on V1.0-R11 (schema head 9050, ledger version 25), T2 on V1.0-R12 (schema head 9051, ledger versions 26–28) |
| Runtime AI | Claude Code acting as the AI host through the Balnexa_Test connector (OD-LIVE-3); read-only, as the skill says |
| Authority | W3 design (S4_AI_First_Workflows_Design §W3); Owner "继续，下一步" 2026-11-22 |

## T1 — V1.0-R11, ledger version 25

| Item | What the skill read | Explanation given | Outcome |
|---|---|---|---|
| R30 `unmatched_source_row` a18150bd (card ••••7712, 2026-11-15, 193.99) | R31: linked to 8d7c0cbf, corrected at version 17 (reversal 6f5b7020, replacement f35b6171) | The correction did not carry the row's link | ISS-20261122-020 (DEFECT), fixed in 9051 |
| f35b6171 type | F2: economic type `refund`, flow `OPERATING`, moving card and chequing | A card payment typed as a refund; cash flow counts it wrongly | ISS-022 (DATA); no way to change the type until 9051 |
| Chequing balance check | `fin.balances.as_of` 2026-11-15 3197.46 against the printed closing 3391.45 of statement 2026-11-01..15; no reconciliation run, no exception | Reconciliation not run; the payment of 2026-11-15 is on the card statement but not on the chequing statement | ISS-022 data part |
| Card repayments in Dec, Jan, Feb from chequing | F2 card; chequing statements stop at 2026-11-15 | Entering the later chequing statements would post the payments a second time | ISS-021 (DEFECT), fixed in 9051 |
| Tests written for 9051 | — | A statement line could not name an entry posted through an approved plan | ISS-023 (DEFECT), fixed in 9051 |

## T2 — V1.0-R12, after the Owner's correction (ledger version 27) and reconciliation run (version 28)

| Item | What the skill read | Explanation given | Outcome |
|---|---|---|---|
| a18150bd | R31: linked to a85661cb (corrections at versions 17 and 27); R30 without `unmatched_source_row` | The link followed both corrections (back-fill, then the correction) | ISS-020 and ISS-022 fixed, verified live |
| Run 27a0c430, chequing statement 2026-11-01..15 | difference 193.99, stage 1 pass, stage 2 `incomplete_history`; RC-03 3c4c38c5 (−193.99), RC-03 a85661cb (+193.99), RC-14 [a85661cb], RC-11; C4 false (deterministic sum 0) | The reversal and the replacement cancel; the payment a85661cb is in the ledger on chequing but not on the chequing statement (probable: debited later at the bank); RC-11 from the gap 2026-10-02..10-31 between the opening date 2026-10-01 and the first statement | ISS-20261122-024 (DEFECT): reversal counted as a leg; fixed in 9052 |
| Card ••••7712 | Chain 2026-10..2027-02 continuous; ledger equals every printed closing (−193.99, −267.56, −143.68, −104.29, −119.89); coverage without gaps | Clean | — |

## Result

The skill's steps worked on both runs and found five Issue-Log entries (020–024). It wrote nothing. The patterns it lacked (a transfer on one account's statement only while the other account's statement exists, cancelling RC-03 from an older run, RC-11 from an early opening date) are added in 0.1.1.
