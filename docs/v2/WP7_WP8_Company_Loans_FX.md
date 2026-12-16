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

## WP8 FX bases: AT-BR-S25 (9067, 2026-12-16)

BR-ACC-7; finding V4-05. `bnx.fx_rate_at` (the one rate other readers use: override, then settlement, then reference) is
unchanged.

- `fx_quote.quality` gains `TAX`, a rate on the tax basis; `cmd_record_fx_quote` accepts it (a rate is required).
- `q_fx_contexts` (finance.read): settlement (an evidenced rate of that exact date), reference (newest reference on or
  before the date, STALE after 7 days) and tax (a TAX quote of that exact date) side by side, each with rate, rate date,
  basis, quality and source, and with `amount` the amount converted on each basis (half-even to the quote currency's minor
  units). A quote recorded MISSING for that exact date (a holiday) makes every basis of that date MISSING with a null rate
  and amount; nothing is filled from another day. An owner override is not a basis and is not shown here.
- `cmd_fx_valuation_run` (app only; tier 2, tier 3 with `override_rate`, which needs a reason) and `q_fx_valuation_runs`:
  a valuation of one amount on one basis for one run. The override applies to that run only; the run keeps the original
  basis rate, quality, source and rate date, the actor and the reason (append-only `fx_valuation_run`).

AT-BR-S25 (`S25_fx_contexts.json`, oracle `br-oracle/1.10`): USD 100 on 2025-06-30 gives CAD 135.00 / 136.00 / 137.00 on
the settlement / reference / tax bases with their dates and sources; on the holiday 2025-12-25 every basis is MISSING and
null although 2025-12-24 has reference and tax quotes; an Owner run with override 1.38 returns 138.00 and keeps 1.36, the
actor and the reason; the next run returns 136.00; `fin.fx.rate` still reads the settlement rate. Refused: override from an
AI host (FORBIDDEN_CHANNEL), from a member (FORBIDDEN_ROLE), without a reason (VALIDATION_FAILED). Local PG16: PASS.

**Owner decision 2026-12-16 (holiday rule):** kept as built. A date with a quote recorded MISSING (a holiday) shows every
basis as MISSING with a null rate and amount; no rate is carried over from an earlier day. A valuation that must have a
figure on such a date uses an Owner override run with a reason (tier 3), which keeps the original MISSING basis beside it.

## WP7 remainder: AT-BR-S11 tax cost pools (9070) and AT-BR-S26 ownership view (9071), 2026-12-16

Both use the existing persons of the data model (holder, beneficial owner, taxpayer stay distinct persons, D2); neither adds
a member feature. Owner rule of 2026-12-16 12:24Z ("要我决定的按你的建议做"): the design choices below were taken as
recommended and are recorded here as Owner decisions. At 13:04Z the Owner confirmed them for this round and refined the rule
("要我决定的这次按你的建议做，以后还是要列出来。内部结构的问题按你的建议，但功能，使用的问题我要决定。"): from now on
functional and usage choices go to the Owner first; internal choices are applied and listed. None of this covers merge,
deploy, real data or paid services.

### AT-BR-S11: identical-property pools, partial sale, maturity, missing price (9070)

- `account_tax_regime_event` (append-only, flag-enforced): regime per investment account (`taxable`, `tfsa`, `rrsp`, `rrif`,
  `resp`, `fhsa`, `lira`, `other_registered`), effective-dated, with evidence; `cmd_record_tax_regime` (app only, tier 3).
  `tax_regime_at` returns null when nothing is recorded: never assumed taxable.
- `account_ownership_event.kind` gains `tax_allocation` (who reports the holding), separate from holder and beneficial owner.
- `investment_lot.cost` may be unknown (`cost_unknown`); an unknown cost stays null, never 0, and is flagged `COST_UNKNOWN`.
- `investment_lot_disposal.income_component`: the interest or income inside the proceeds, which must be evidenced by the
  journal's income lines (`INCOME_NOT_EVIDENCED` otherwise).
- `q_tax_cost_pools` (`fin.investments.tax_cost_pools`): one pool per taxpayer and instrument across that taxpayer's taxable
  accounts; holdings outside a pool are listed with their reason (`TAX_ALLOCATION_UNKNOWN`, `UNALLOCATED_SHARE`,
  `REGIME_UNKNOWN`, `NOT_TAXABLE_REGIME:<regime>`). A partial view shows a pool without figures (`PARTIAL_SCOPE`).
- `q_investment_maturities` (`fin.investments.maturities`): expected, revised and actual proceeds, the evidenced interest and
  any unexplained difference, citing the journal.
- Owner decisions (standing rule): pooling rule `AVERAGE_COST` only (others refused); a tax allocation is required, with no
  fallback to the beneficial owner; pools for the taxable regime only; capital proceeds are proceeds less the evidenced
  income component.
- Oracle `br-oracle/1.12` `tax_pools()`. Worked case: P1 pool of X 15 units, ACB 180.00, cost consumed 60.00, gain 30.00,
  market value 195.00; maturity expected 100 confirmed 102, interest 2 evidenced, `CONFIRMED_EXPLAINED`.
- Source checked 2026-12-16: CRA, "Line 12700 – Special rules and other transactions", identical properties: average cost
  is the total cost of identical properties purchased divided by the total number owned, cost including acquisition
  expenses (https://www.canada.ca/en/revenue-agency/services/tax/individuals/topics/about-your-tax-return/tax-return/completing-a-tax-return/personal-income/line-12700-capital-gains/special-rules-other-transactions.html,
  page dated 2026-02-05). The page does not address registered accounts; keeping registered holdings outside the pools is
  a design decision recorded above, to be confirmed against CRA guidance before any tax output (RP-16) is relied on.
  Fixture prices and amounts are synthetic and never establish tax treatment.
- F4 keeps `MATURITIES_NOT_MODELLED` in its own envelope until WP9 rewires the report family on these reads.

### AT-BR-S26: joint 60/40, internal and external loans (9071)

- `q_rp01_ownership` (`fin.reports.ownership`): household totals with every visible account once; per-person positions by
  recorded beneficial shares; shares not recorded stay `unallocated` (`SHARES_NOT_RECORDED`), never split.
- A household-internal loan is eliminated on consolidation only when both sides are visible and `r28_household_internal`
  holds (owners name the lender on the receivable and the borrower on the payable). Its interest is eliminated only when
  income equals expense in the loan's journals (`R28_INTEREST_NOT_PAIRED` otherwise). Per-person views keep both.
- Not eliminated, with the reason on the loan row: `OUTSIDE_PARTY`, `R28_COUNTERPART_NOT_VISIBLE`, `R28_NOT_MATCHED`.
- Income and expense of the period go to the owners of the journal's receivable (income) or payable (expense) account, else
  of its only account, else `unattributed_income`. A journal counts only when every account line is visible
  (`rpt_journal_visible`, as in every report), so a partial view never attributes through an account it cannot see.
- Oracle `br-oracle/1.13` `ownership_view()`. Worked case: household known net 1,303.00 (receivable and payable 50.00
  eliminated, paired interest 5.00 eliminated, external receivable 30.00 and its interest 3.00 kept); P1 net 668.00, P2 net
  555.00, unallocated 80.00; an unmatched loan of 20.00 stays (`R28_NOT_MATCHED`); an AI host without P2's payable sees no
  elimination and `PARTIAL_SCOPE`.
- RP-16 (annual banking and investment income for tax, WP6) reads the S11 pools; RP-01 and RP-12 (loans, intra-household
  elimination) read this view when WP9 rewires the report families.
