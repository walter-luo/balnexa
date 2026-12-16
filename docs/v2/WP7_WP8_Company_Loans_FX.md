<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# WP7 company movements and WP8 currency conversion (9064)

## WP8 FX: `cmd_record_fx_conversion`, RP-13 (9064)

BR-ACC-7, BR-ACC-12; AT-BR-S05.

- `cmd_record_fx_conversion` (tier 2): one `fx_conversion` journal between two household asset account-currencies at the
  source document's settlement rate: from -x, FX bridge(from) +x, FX bridge(to) -y, to +y. The bridges are the system
  `fx_trading` ledger accounts "FX conversion CUR" (`bnx.fx_bridge_account`); before 9064 no app command could name them.
  An optional fee is its own expense line in the same journal (spending, BR §4.2). `to_amount` must equal
  `from_amount x settlement_rate` to the minor unit; evidence is required; the rate is stored as an `EVIDENCED_SETTLEMENT`
  quote linked to the journal. Never income, never a valuation posting.
- RP-13/1 `q_rp13_currency_position`: per currency the RP-01 known position, unresolved amounts beside it, and the valuation in
  the reporting currency (default CAD) with rate, quality, rate date and source from `fx_rate_at`; FX_MISSING and no total when
  a rate is missing; the conversions of the period with native amounts, legs, settlement rate, source and dates.

AT-BR-S05: USD 100 at 1.35 with a CAD 2 fee gives USD -100, CAD +135 settlement, CAD -2 fee, net CAD +133; the reference
quote 1.36 values the USD 100 at CAD 136 before the conversion (REFERENCE, rate date and source shown); no other journal.
Refused: amounts that disagree with the rate, same currency, no evidence.

## WP7 company movements: AT-BR-S18

BR-INST-6. The existing economic types already classify by nature: salary is `income`, a repayment of the household's
receivable is `loan_principal_collected`, a repayment of what the household owes is `loan_principal_repayment`. S18 asserts
cash +140, receivable -40, income 100 (and the payable direction separately), with no company account or ledger account and no
internal-transfer classification. Intake must not classify such lines as internal transfers automatically; that rule is
exercised on the statement intake path in WP4.

## Evidence (local PG16 16.15)

All implemented AT-BR leaves PASS: S01, S02 x2, S03 x2, S04, S05, S07a-d, S18 x2, S23, S24 worked and never_automatic
(S24 stayed NOT_TESTED as a leaf until its statement variants ran; see `WP3_Unresolved_Funds.md`). Oracle `br-oracle/1.4`.
