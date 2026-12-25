<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# BR-AST and BR-INV-4: property and loans, repayments and interest (9130, 9131)

BR V2.2 BR-INV-4, BR-AST-1 to BR-AST-3, §8 S-50 and S-51, AT-BR-S50 and AT-BR-S51; change log §12.10.
Status: **Implemented**; see "Results" for what was tested. Not independently verified, not deployed. The branch is built on
`main` (36e87f8c) and on the branch of PR #109 (4cd24406), whose new page layout the screens use.

## What changes for the Owner

- A new page, *Property and loans*, shows every home at its latest confirmed value, what is still owed on it and the part
  that is owned, and every loan with its balance, rate, next payment and pay-off date.
- **A loan** shows how the next payment splits into interest, principal and property tax, the schedule by year and by
  payment beside what was really paid, and the ledger balance beside the lender's statement.
- **A payment can be prepared** with that split. It is a draft: it is posted only after approval in the app, and Balnexa
  moves no money.
- **A property** has its values over time, purchase and improvement costs, linked loans, owners and shares, the
  transactions that belong to it and, for a rented one, the result of the year.
- **The calculator** answers questions about any loan: extra payments, a renewal at another rate, ending early. It writes
  nothing.
- An AI host can read the same figures and prepare the same draft. It cannot record a contract, a value or a cost.

## Rules of the calculation

- **Nothing is assumed.** A loan without a recorded contract shows its ledger balance and "terms not recorded"
  (`TERMS_UNVERIFIED`), never an interest of zero. A contract with a missing term is refused.
- **Rate of a period** = (1 + rate/c)^(c/k) − 1, c = 2 (half-yearly compounding) or 12 (monthly), k = payments a year.
- **Level payment** from principal, rate and amortization, rounded half up to the minor unit; the lender's own payment, when
  recorded, wins. Accelerated payments are a half or a quarter of the monthly payment.
- **Equal principal:** principal over the number of payments, plus the interest of the period.
- **Interest only by day:** balance × rate × days / 365, per rate segment and per change of the balance.
- Interest is rounded half up at every payment; the last payment clears the rest.
- A rate counts for the payment periods that start on or after its day. A renewal is a second contract from a later day.
- A payment that does not cover its interest is refused (`PAYMENT_TOO_LOW`), a payment above the balance too
  (`LOAN_BALANCE_EXCEEDED`), and a due date that is already recorded (`ALREADY_RECORDED`).
- **The proposal uses the ledger balance of the day**, not the planned one. The lender's statement counts: a difference is
  shown and never corrected on its own.
- Extra payments, renewal and early ending are estimates. The early-ending estimate is the larger of three months' interest
  and the interest difference to a comparison rate; the lender's own formula decides.

## Rules of a property

- The value that counts at a date is the one with the latest valuation day up to that date; of two on one day the one
  recorded last. On the day of the sale the property no longer counts.
- Net worth (RP-01, RP-02) shows a property at that value beside its book cost, with date and source. Without a value it
  counts at cost. The change against cost is never posted.
- The owned part is value less the balance of the linked loans, per owner by the ownership records; rounded shares add up.
- A transaction belongs to a property when the Owner says so, or because it pays a linked loan. A correction keeps it. Loan
  principal is not a cost; depreciation is not calculated; no tax rule is applied (BR-TAX-7).
- No street address: every text is checked by the same guard as notes.

## Who sees and who can change

Reading follows the account grants, recording a contract, value, cost, link or property needs the right to post on the
account and happens only in the app (tier 2, audited, idempotent). Preparing a draft follows the released rule of drafts.
What a reader may not see answers `NOT_AVAILABLE`, the same as something that does not exist. When a linked loan, a cost or
a transaction is outside the reader's view it is left out and the figure carries only `PARTIAL_SCOPE`.

## Objects

| Object | Purpose |
|---|---|
| `bnx.loan_contract_event` (class F, append-only) | The lender's contract from a day on; the same day again replaces it, `withdrawn` takes it back |
| `bnx.loan_payment_plan` (class F, append-only) | Which draft proposes a payment of which loan and due date |
| `bnx.property`, `bnx.property_event`, `bnx.property_value_event`, `bnx.property_cost_event`, `bnx.property_loan_event`, `bnx.journal_property_event` (class F, append-only) | The property, its record, values, costs, linked loans and transactions |
| `bnx.q_loans`, `bnx.q_loan_schedule`, `bnx.q_loan_calculate`, `bnx.q_properties`, `bnx.q_property` | Queries; also `fin.loans.list`, `fin.loans.schedule`, `fin.loans.calculate`, `fin.property.list`, `fin.property.detail` |
| `bnx.cmd_draft_loan_payment` | The proposal; also `fin.draft.create_loan_payment` |
| `bnx.cmd_record_loan_contract`, `bnx.cmd_record_property`, `bnx.cmd_record_property_value`, `bnx.cmd_record_property_cost`, `bnx.cmd_link_property_loan`, `bnx.cmd_set_transaction_property` | App only |

All new tables are cleared by the clean start (`bnx.clean_start_class`).

### Existing functions replaced (`create or replace`, same signature)

| Migration | Function | Released in | Change |
|---|---|---|---|
| 9130 | `bnx.r28_contract` | 9012 | Correction, see below |
| 9130 | `bnx.rpt_b12` | 9076 | RP-12 adds the contract of a loan; unchanged without one |
| 9130 | `bnx.q_upcoming` | 9078 | Adds `loan_items`: payments due within 7 days or not recorded, terms that end within 120 days |
| 9131 | `bnx.rpt_mkt` | 9076 | Adds properties with a confirmed value |
| 9131 | `bnx.rpt_b01` | 9076 | RP-01 names date and source of such a value; unchanged without one |
| 9131 | `bnx.snapshot_status_reasons` | 9093 | `PRICE_CHANGED` also after a property value or a sale |

Reports saved before the upgrade recompute to the same bytes (upgrade variants).

## Older defect found and corrected here

`q_r28_loan_position` refused every loan that the household only borrows as soon as a payment was linked
(`REJECT:INVALID_PAYMENT`): the payment was read with the sign of the cash account. No wrong figure was shown. A payment is now
positive on either side, and money that goes the other way is still refused. AT-BR-S50 `rules` and `upgrade_9094`.

## Screens

`apps/pwa/public/app/js/property.js` with texts `property.*`; it imports from the shared parts only. `main.js`, `app.css` and
`index.html` are not touched. With text of 150 % and more the tables become cards.

## Known limits

- Payments one by one are shown for a recorded loan; the calculator shows years.
- A payment of principal alone is on the loan's page, not in the list of the property's transactions.
- The totals of the loan list include only accounts with a known balance.
- A loan already linked to a property the member cannot see answers `ALREADY_RECORDED`, which tells that a link exists.
- Dates before 1990-01-01 are refused by the date rule of all fields.
- One currency per property and loan; nothing is converted on these pages.

## Tests

| Variant | What it proves |
|---|---|
| AT-BR-S50 `calculator` | Every method, compounding and frequency, rate changes, extra payments, renewal, early ending against exact decimal arithmetic; the published example of the Financial Consumer Agency of Canada (100,000 over 25 years: 581.60) |
| AT-BR-S50 `household` | A household timeline at several dates, each asked again at its ledger version |
| AT-BR-S50 `rules`, `upcoming` | Refusals record nothing; rights; approval before posting; reminders |
| AT-BR-S50 `upgrade_9094` | A household of the released schema upgraded: books and saved reports unchanged, the refused position works |
| AT-BR-S51 `timeline`, `rules`, `upgrade_9094` | Homes, values, owners, sale, corrected transactions, a reader without the loan; net worth; refusals; upgrade |
| AT-BR-S50 and S51 `mutation` | Single-rule changes, each makes the timeline differ |
| AT-BR-S50 and S51 `pwa` | The screens in Chromium against the real Worker and database: figures equal the queries, forms, approval, rights, both languages at 360, 390 and 1360 px, 200 % text, axe, no foreign or AI request |

Expected values come from `tests/oracle/loan_reference.py` and `tests/oracle/property_reference.py`, which read no product code.

## Results

Local runs on PostgreSQL 16 (C), 2026-12-25, synthetic data only:

- Foundation suites: 40 cases of R1 and all 33 S4 suites pass. Six S4 cases failed at first: AT-MIG-09, AT-MIG-11, AT-INV-01,
  AT-R28-CONS, AT-FLG-11 and AT-OUT-01. Their lists did not name the new tables, triggers or tools, or their test migration had a
  number below 9130. The lists were extended; no program file changed. The four suites passed when run again.
- BR acceptance at 16284db6: 137 of 138 variants pass, among them every variant of AT-BR-S50 and AT-BR-S51. AT-BR-S12
  `drive_restore` needs a second server with PostgreSQL 17, which the build machine does not have: NOT_TESTED here, run by CI.
- App suite 35 of 35, simulation passes. Black-box: 54 of 55 at first; AT-CONF-04 did not list the new draft tool and passed after
  the correction.
- PostgreSQL 17 (C and ICU): NOT_TESTED locally, run by CI on the pull request.
