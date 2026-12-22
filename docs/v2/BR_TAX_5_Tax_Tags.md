<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# BR-TAX-5: tax tags and tagged spending in the annual tax summary (9093)

BR V2.2 BR-TAX-5, §8 S-39, AT-BR-S39; change log §12.3. Closes residual risk R-14-02.
Status: **Implemented, Builder-tested** on branch `v2/tax-tags` (built on `v2/fx-boc-daily`, PR #99). Not independently
verified, not deployed. Production (V2.0-R02) is not touched.

## What changes for the Owner

- An expense category can carry one tax tag from a closed list (Menu, Set up accounts, "4. Tax tags"). The spending of its
  transactions is added up per tag, year and person in the annual tax summary (RP-17), in both languages.
- A tag only marks spending worth looking at for a return. The figures are candidates. Balnexa states no tax rule and does
  not say what can be claimed or by whom (BR-TAX-7); the AI host cites the current official rule when asked.
- A transaction counts **whole for one person** (Owner decision A, 2026-12-22):
  1. the person the Owner chose on the transaction's screen; else
  2. the only legal owner (one person, 100 percent) of every account the transaction moves, on its transaction date; else
  3. nobody yet: it is listed apart as "not assigned", and the report carries the flag `TAG_TAXPAYER_UNASSIGNED`.
- Nothing is split between persons. A joint account's spending is therefore unassigned until the Owner chooses.
- Slips are not affected. Whose income a bank's slip is follows the name on the slip (separate change, BR-TAX-2).
- With the CRA group `tax_package` off, tags, the person choice and the summary do not show and are refused
  (`SCOPE_DISABLED`); nothing recorded is lost.

## Tags and defaults

| Tag | English | Built-in categories tagged by default |
|---|---|---|
| `medical` | Medical expenses | Doctor & Dental, Health Insurance, Pharmacy, Vision |
| `donation` | Donations | Charity |
| `childcare` | Child care expenses | Childcare |
| `tuition` | Tuition | Tuition |
| `student_loan_interest` | Student loan interest | none |
| `union_professional_dues` | Union and professional dues | none |
| `investment_carrying` | Investment fees and interest | Investment Fees |
| `moving` | Moving expenses | none |
| `employment_expense` | Employment expenses | none |
| `support_payment` | Support payments | none |
| `housing_cost` | Rent and property tax | Rent, Property Tax |
| `other` | Other tax-related spending | none |

Pre-tagging the built-in categories is the builder's recommendation; the question is with the Owner. The Owner can change or
remove any tag. The installer tags only a category that never had a tag event, so the Owner's choice, "no tag" included, is
never overwritten. A category the household created itself is never tagged by default.

## Rules

- **Year:** calendar year of the transaction date, not the posting date.
- **Tags apply to every year** as read at a ledger version: changing a tag changes the summary of past years too. A report
  saved before keeps its stored result and becomes STALE with `TAX_TAG_CHANGED`.
- A subcategory does not inherit its parent's tag. Only expense categories can be tagged.
- A split purchase counts only its lines in tagged categories. A refund reduces its category.
- **Corrections:** the reversal counts for the person of its original, and the replacement does too unless the Owner chose
  another person for it. A corrected transaction therefore nets to zero for everyone. The person can be chosen only on the
  newest version (`ALREADY_CORRECTED` otherwise).
- **Unresolved Funds:** a transaction that explains an item without an account line uses the item's account.
- An organization's account, an account without a recorded owner and an account whose ownership starts after the transaction
  date count for nobody.
- Spending that counts for another person is not shown in this person's report. It is visible in that person's report.
- Native currency; no conversion and no totals across currencies.
- The reader's grants bound the report and the drill-down. The completeness part covers every account in the report's
  filters, not only those with a tax allocation.

## Design (migration 9093, expand-only)

| Object | Purpose |
|---|---|
| `bnx.tax_tag` (class M, seeded, append-only) | The closed list with English and Chinese names |
| `bnx.category_tax_tag_event` (class F, append-only) | The tag of a category from a ledger version on (null: none) |
| `bnx.journal_taxpayer_event` (class F, append-only) | The person chosen for a transaction (null: back to the account rule) |
| `bnx.category_tax_tag_at`, `bnx.journal_taxpayer_at`, `bnx.rpt_tagged_spending` | Internal readers at a ledger version |
| `bnx.cmd_set_category_tax_tag`, `bnx.cmd_set_transaction_taxpayer` | App only, tier 2, audited, idempotent |
| `bnx.q_transaction_taxpayer` | App only: for whom, why, the tags, the persons to choose from |
| `bnx.install_default_tax_tags` | Defaults; called by `install_default_categories` and once by the migration |
| `bnx.q_ledger_accounts` | Adds each expense category's tag and the list, while the CRA group is on |
| `bnx.rpt_b17`, `bnx.q_report` | RP-17 definition version 2: rows `tagged_spending`, totals, flag. Version 1 is unchanged |
| `bnx.snapshot_status_reasons` | Reason `TAX_TAG_CHANGED`; the ledger checks of a tag report also use the transaction date |

A report saved under definition version 1 recomputes to the same bytes and says `DEFINITION_CHANGED`. The Worker accepts
schema 9090 to 9093 (`release.js`, rule R1 of the release manifest: the newest migration and the one before it).

## Two older defects found and corrected here

1. **Drill-down (9080).** A transaction that explains Unresolved Funds directly into a category has no account line. RP-07
   and other reports named it in their drill keys, but `q_report_drill` left it out of the answer. It is now returned when
   the item's account is in the reader's scope.
2. **F1 output schema (9036).** `fin.reports.f1` returns every ownership row of an account as a holder. Since 9070 a tax
   allocation is such a row, but the published output schema did not allow its kind, so the Gateway would refuse the whole
   result (`OUTPUT_SCHEMA_MISMATCH`) for a household with a recorded tax allocation. The schema now allows it. The result
   is unchanged, so saved F1 reports still recompute to the same bytes. The released V2.0-R02 has this defect.

## Known limits

- For reports that do not depend on tags, `snapshot_status_reasons` appears not to notice a later explanation of Unresolved
  Funds that has no account line. This was seen when reading the code; it is NOT_TESTED and not changed here.
- The English method note ("basis") of every report has no Chinese text; the Chinese view shows the marker for an
  untranslated value with the stored text. This is older than this change and applies to all reports.

## Tests (AT-BR-S39)

| Variant | What it proves |
|---|---|
| `tagged_spending` | One household's timeline at eight checkpoints, 12 report requests each (two persons, two years with spending and one without, filters, a member, an AI connection, both languages), each asked again at its ledger version; drill-down; 18 refusals; append-only tables; CRA group off and on; nine kinds of change to a saved report with exactly the expected reasons |
| `clean_install` | Default tags of a new household; installing again changes nothing |
| `upgrade_9089` | A household populated on V2.0-R02's schema is upgraded: transactions and balances unchanged (the default tags take one ledger version), saved report unchanged, defaults set once |
| `mutation` | 15 single-rule changes; each makes the timeline differ |
| AT-BR-S39 PWA | The Owner tags a category and chooses a person on the screens, in both languages; nothing shows with the CRA group off |

Expected values come from `tests/oracle/br_oracle.py` (1.30), which replays the fixture's timeline without reading product code, and
are pinned by hand-worked literals in `tests/fixtures/br/S39_tax_tags.json`.
Regression records: `EVIDENCE/regression/` (see "Results").

## Results

The full regression on PG16 C, PG17 C and PG17 ICU is recorded in `EVIDENCE/regression/` for the tested commit.
