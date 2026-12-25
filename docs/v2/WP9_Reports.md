# WP9 reports: saved reports, stale dependencies (9075), the report catalog (9076), R34 (9077) and recurring series with RP-20 (9078, 9079)

Status: AT-BR-S28 and AT-BR-INT-5 built (2026-12-16, 9075); AT-BR-S19 report catalog RP-01…RP-18 built (2026-12-16,
9076); AT-BR-S17 handoff round trip and the optional R34 correlation view built (2026-12-16, 9077); AT-BR-S37 recurring
series, reminders, Home Upcoming and RP-20 built, and RP-20 added to the AT-BR-S19 catalog (2026-12-16, 9078; V2.1
CR-07, D5); the Owner's decisions on its defaults and on editing terms in Review applied (2026-12-16, 9079). RP-19 stays
deferred. No member feature is added
(D2, D2a): the tests use the member that the household already has, to prove that current grants are applied to every
viewing of a saved report.

## What a saved report is (BR-RPT-4)

`cmd_create_report_snapshot` with `report_code` RP-nn runs the latest definition of that report at the current ledger
version with the given parameters and keeps, in one append-only row per snapshot:

| Kept | Where |
|---|---|
| query inputs (parameters, ledger version) | `report_snapshot_result.params`, `report_snapshot.filters` |
| effective grants (the account-currencies the actor saw) | `report_snapshot.projection_account_currency_ids` |
| ledger version, report definition version | `report_snapshot.ledger_version`, `report_definition_version` |
| FX policy and price cutoff | `report_snapshot.fx_policy`, `valuation_cutoff` |
| what the definition depends on | `report_snapshot_result.depends_on` (from `report_definition_dependency`) |
| result and its SHA-256 | `report_snapshot_result.result`, `result_sha256` (= `report_snapshot.content_sha256`) |
| archive reference and hash | `report_snapshot_artifact` (unchanged, 0107) |

Ownership, tax attribution, coverage, FX and price facts are versioned by the ledger version (every fact command takes a
new version), so the ledger version pins all of them; the dependency list says which of them the report reads.

`q_replay_snapshot` shows the saved result again, unchanged, with a digest check. With `recompute: true` it runs the same
definition version at the saved ledger version under the saved scope and returns `recompute_matches`: the SHA-256 of the
recomputed result equals the saved one (BR-INT-5). The saved scope is applied by narrowing `bnx.actor_visible_acs` for that
one call (`bnx.rpt_scope_limit`, transaction-local); it can only narrow what the actor sees now, never widen it.

## Stale reasons

Each report definition version declares what it depends on (`report_definition_dependency`): `ledger`, `opening`,
`ownership`, `tax_allocation`, `coverage`, `fx`, `price`. A saved report is STALE with every reason that applies:

| Reason | Trigger (recorded after the saved ledger version) | Depends on |
|---|---|---|
| `LEDGER_CHANGED_IN_SCOPE` | a posting on an account-currency in scope, dated on or before the report date | ledger |
| `BACKDATED_CORRECTION` | a correction of such a posting | ledger |
| `OPENING_REVISED` | an opening baseline of an account-currency in scope (R-BAL keeps `ANCHOR_CHANGED`) | opening |
| `OWNERSHIP_CHANGED` | a legal or beneficial owner of an account in scope | ownership |
| `TAX_ALLOCATION_CHANGED` | who is taxed on an account in scope | tax_allocation |
| `COVERAGE_CHANGED` | a statement of a period the report covers, or a slip of a year it covers, on an account in scope | coverage |
| `FX_CHANGED` | an FX quote or override, for a report that converts (its definition depends on FX, or it was saved with a reporting currency) | fx |
| `PRICE_CHANGED` | a price of an instrument held in scope | price |
| `DEFINITION_CHANGED` | a newer version of the report's definition | always |

Over-marking is allowed by BR-RPT-4 (a quote of any pair marks a converting report stale); showing a stale report as
current is not. R-BAL/1 keeps its 9013 behaviour.

Definitions and their dependencies in 9075:

| Report | Query | Depends on |
|---|---|---|
| RP-01/1 | `q_rp01_net_worth` | ledger, opening, ownership, coverage |
| RP-10/1 | `q_f4_investments` | ledger, opening, coverage, fx, price |
| RP-13/1 | `q_rp13_currency_position` | ledger, opening, coverage, fx |
| RP-15/1 | `q_rp15_unresolved_funds` | ledger, opening, coverage |
| RP-16/1 | `q_rp16_tax_income` | ledger, ownership, tax_allocation, coverage, fx |

## Revocation first

ACCESS_REVOKED (the 0107 decision: the member is no longer active, the AI connection is revoked, or an account-currency of
the saved scope is no longer visible) comes before any status and discloses nothing: the status is only
`{snapshot_id, status}`, the replay and the archived copy (the Drive proxy) are refused, the list shows only the id and the
status, and a revoked report is not listed under its report code. Current grants wider than the saved ones do not change
the saved result; narrower ones refuse it whole.

## Internal choices (applied and listed)

1. Saved RP reports reuse the 0107/9013 snapshot rows; the exact result sits beside them in `report_snapshot_result`
   (append-only, class F), so R-BAL snapshots and their tests are unchanged.
2. The dependency classes are data per definition version, not code per report, so a new report declares them with its
   definition.
3. The recompute uses a transaction-local setting that narrows the visible account-currencies; no report function needed
   a new parameter.
4. A revoked snapshot is listed with its id and status only (before 9075 the list showed its report code and dates).
5. The coverage reason looks only at statements whose period starts on or before the report date and slips of a year up to
   the report's year.
6. RP-16 gets its report definition (it had a query but no definition); RP-10 points at the F4 query until the catalog
   work of AT-BR-S19 gives it its own.

## Tests

`tests/py/br_cases_wp9.py`, fixture `tests/fixtures/br/S28_saved_reports.json`, oracle `saved_reports()` and
`historical_replay()` in `tests/oracle/br_oracle.py` (br-oracle/1.16).

- AT-BR-S28 `each_dependency_revocation_first`: nine dependencies, each on a report saved just before its change; three
  changes that must not mark it stale (a posting after the report date, an FX quote for a native report, a statement of a
  later period); revocation of the member's own saved report with an archived copy.
- AT-BR-INT-5 `historical_replay`: the member saves RP-01 over A and B, a backdated correction follows; the saved result
  and an exact recompute keep the original SHA-256; RP-01 now shows the corrected figures (A 1080.00 → 1075.00,
  CAD 1280.00 → 1275.00); with E granted later the saved result and its recompute are unchanged (RP-01 now 1325.00); with B
  withdrawn both are refused.

## The report catalog RP-01…RP-18 (9076, AT-BR-S19)

One query, `bnx.q_report` (catalog `fin.reports.catalog`), runs every report of BR §5.1 by `report_code`; a second,
`bnx.q_report_drill` (`fin.reports.drill`), opens any figure down to its journals, source rows, statements and documents
(BR-RPT-2). Each report has a definition version on `bnx.q_report` (RP-01, RP-10, RP-13, RP-15 and RP-16 get version 2;
their 9062–9075 queries stay for the callers that use them) and its en / zh-Hans title in `bnx.report_label`.

| Report | Shows | Kind |
|---|---|---|
| RP-01 Net worth / balance sheet | assets, liabilities, known net, provisional net with Unresolved Funds, book value with market value beside it (since 9131 also a property with a confirmed value, `BR_AST_Property_Loans.md`), optional reporting currency | as of |
| RP-02 Net worth trend | RP-01 endpoints per period (month by default) and the change explained by counterpart kind; closings chain to openings and the last closing equals RP-01 | period |
| RP-03 Account balances | balance or amount owed per account-currency, status, latest statement | as of |
| RP-04 Transactions | journals with amounts, categories, sources; list or calendar; `date_basis` posting or transaction; text and type filters; at most 500 rows | period |
| RP-05 Income and expense | operating income and expense by currency and category, optional comparison period | period |
| RP-06 Income by source | income by source (description) and legal holder | period |
| RP-07 Spending by category | expense by category with parent roll-up and payee (description) | period |
| RP-08 Cash flow | cash-basis flows by class with opening and closing that reconcile | period |
| RP-09 Credit cards | owed, charges, payments, refunds, fees, interest, annual fee per card; `DUE_DATE_UNKNOWN` (not modelled) | period |
| RP-10 Investment holdings | positions at book value with market value, price quality | as of |
| RP-11 Investment performance | contributions, withdrawals, income, realized (confirmed or estimated) and unrealized change, maturities | period |
| RP-12 Loans and mortgages | balance, principal repaid or collected, interest and charges, new borrowing or lending; terms flagged `TERMS_UNVERIFIED`; since 9130 the recorded contract of a loan | period |
| RP-13 Currency position | known, unresolved and provisional per currency; conversions with their legs | as of |
| RP-14 Statement coverage and reconciliation | statements, gaps, overlaps, unmatched source rows and open exceptions per account-currency | as of |
| RP-15 Unresolved Funds | open items with age, history, totals | as of |
| RP-16 Annual banking and investment income for tax | income and slips per taxpayer and year (4-decimal tax precision kept) | tax year |
| RP-17 Annual tax summary | the year's tax documents per taxpayer, jurisdiction CA by default; since 9093 (definition version 2) spending in tax-tagged categories per tag and person (`BR_TAX_5_Tax_Tags.md`) | tax year |
| RP-18 Review and evidence trace | review items, corrections and saved reports with their status | period |

Common to every report: filters `holder_party_id`, `institution_id`, `account_ids`, `currency`, `jurisdiction` at the top
level (a filter a report cannot apply is listed in `filters_not_applicable`, never silently ignored), `lang`, `ledger_version`,
and the BR-RPT-3 completeness block: statement coverage gaps, open Unresolved Funds, estimated or stale prices and rates,
accounts excluded (no opening or not opened yet) and a partial view with its reasons (`GRANTS`, `CONSENT`). Money is a
decimal string in the currency's minor units.

Saved reports: `cmd_create_report_snapshot` keeps `report_code` and `definition_version` in the saved parameters, so a
recompute uses the same definition version; the recompute keeps the partial-view labels the report was saved with
(the grants and consent of that moment are not versioned by the ledger) and recomputes every figure.

### Internal choices (9076, applied and listed)

1. One generic query and one drill query instead of eighteen queries: one envelope, one filter set, one completeness block.
2. Filters sit at the top level of the request; category filters apply to RP-04…RP-07; `compare` applies to RP-02, RP-05,
   RP-06, RP-07 and RP-08; RP-02 defaults to months; a reporting currency applies to RP-01, RP-03, RP-10, RP-11, RP-13 and
   RP-16.
3. A journal is in a report only when every account line is visible to the reader (the F3 rule); the drill shows it with
   the unseen lines masked. A resolution of Unresolved Funds that touches no account follows its item. Drill ids outside the
   scope are dropped without saying so.
4. Opening balances are not flows: they are left out of the card, investment and loan movements (RP-09, RP-11, RP-12).
5. RP-06 names an income source by its description and its holders by legal ownership; RP-07 names a payee by description.
6. RP-17 applies no tax rules; tax documents without an account are not shown in a partial view.
7. Account and institution names are shown as they are now (they are not versioned by the ledger).
8. The report labels (`bnx.report_label`) are seeded by the migration, like the definitions.

### Tests (AT-BR-S19)

`tests/py/br_cases_wp9.py`, fixture `tests/fixtures/br/S19_reports.json`, oracle `report_catalog()` in
`tests/oracle/br_oracle.py` (br-oracle/1.17, an independent double-entry model of the fixture).

- `catalog`: 134 runs (281 checks, with RP-20): each report unfiltered, with three to six filters each, as a member with grants on two accounts,
  and in zh-Hans; keys, amounts, dates, completeness flags and drill sources are compared with the oracle. RP-02 periods
  chain and its last closing equals RP-01 per currency. Drill-downs: RP-03 statements, RP-04 sources, RP-05 income to its
  journal, RP-15 item to its journal, RP-17 document; a member's drill of another account's journal returns nothing of it.
  RP-01 with a category filter lists it as not applicable; RP-19 and a lower-case currency are refused.
- `s01_literals` and `s04_literals`: the BR §8 worked values of S01 and S04 read through RP-01, RP-03, RP-04, RP-05 and
  RP-15, for S04 at the ledger version of each of its three steps.

## R34: the optional handoff correlation view (9077, AT-BR-S17)

`bnx.q_r34_correlation` (MCP tool `handoff.correlation`, scope `handoff.read`, tier 0) lists, for a date window and
optionally one peer project, each handoff transfer that the reader is allowed to see: one row per peer and transfer id
and direction, with the date, amount and currency, the message state, and what the transfer is locally (the outbound
journal, or the inbound draft plan and the journal it was posted as, or nothing). It is a report definition `R34/1`
beside the catalog, reached by its own function rather than by `bnx.q_report`, which refuses R34. It reads only; it never
writes, pays or merges ownership.

Who sees a row:

- outbound: the reader must see the journal the message was prepared from, by the same F3 rule as the reports (every
  account line visible);
- inbound with a draft: the draft's account-currency must be in the reader's scope;
- inbound with no local draft (an exception or a payload that could not be used): only the owner using the app, because
  nothing ties such a message to an account. A member or a connection does not see it.

The messages listed under a row follow the same rule. The envelope carries the ledger version, the parameters and the
partial-view labels like every report.

### Internal choices (9077, applied and listed)

1. R34 is its own query, not a member of `q_report`, because its rows are handoff messages rather than ledger figures; it
   keeps the report envelope.
2. An inbound message without a local draft is shown to the owner in the app only.
3. A row's status is the state of the lead message of the transfer (outbound proposal; inbound proposal or reversal).

### Tests (AT-BR-S17)

Fixture `tests/fixtures/br/S17_handoff.json`, oracle `handoff()` (br-oracle/1.18), case `round_trip_replay_r34`: one
versioned JSON import yields one local draft; the replay returns the same id; a changed payload for the same sender and
message id is a REPLAY_MISMATCH exception and an unsupported schema version is refused, both making nothing; a payload
that carries extra instructions (approved, post now, merge ownership) becomes an ordinary draft with those keys ignored,
so it cannot post; the second account's import is a draft that the member cannot see. Approving the first draft posts one journal; no ownership event is
added and no remote write happens. R34 is compared with the oracle for the owner, the member (grants on one account), a
connection with consent on that account, another peer project (empty) and a one-week window.

## Subscriptions, recurring bills and RP-20 (9078, V2.1 CR-07, AT-BR-S37)

A recurring series (BR-RCR-1..3) is a payee on one account-currency with a cadence (weekly, monthly, quarterly, annual or
every N days), an anchor day, an expected amount and three terms: the amount tolerance, the grace days and the reminder
lead days. Its life:

1. **Candidates.** `bnx.q_recurring_candidates` (MCP `fin.recurring.candidates`, tier 0) reads the posted payments of an
   account-currency in a window, groups them by payee key and returns the regular ones with their cadence, a steady amount,
   the next due date and the source journals. It never creates anything.
2. **Proposal.** `bnx.cmd_propose_recurring_series` (`fin.recurring.propose`, tier 1, AI connection or app) records a
   series as `proposed` from posted charges or filed bills that the proposer sees. A duplicate (same account-currency,
   payee key and cadence, still proposed, active or paused) returns the existing series.
3. **Confirmation.** `bnx.cmd_review_recurring_series` (Owner, app only) confirms or rejects a batch, all or nothing, with
   optional term changes per series. Nothing is a series, and no reminder exists, before this step. The PWA shows the
   proposed series on Review as a ticked list with Confirm selected and Reject selected; each row has inputs for the
   expected amount, the tolerance, the grace days and the reminder lead days, and only the changed values are sent.
4. **Run.** `bnx.wrk_recurring_tick` (worker, also on a simulated clock) runs on the dispatcher's three-hourly backstop
   tick. On the household's Toronto calendar day it opens a reminder once per occurrence when the due date is within the
   lead days, matches posted charges to occurrences, flags a charge outside the tolerance (`AMOUNT_DIFFERS`) and an
   occurrence with no charge after the grace days (`MISSED`), each once, as Owner notifications, and closes a reminder when
   its charge is matched.
5. **Status.** `bnx.cmd_set_recurring_series_status` (Owner) pauses, resumes or ends a series; `ended` and `rejected` are
   final.

Expected occurrences are forecasts: they never write a journal line. The actual charge posts once, by its own event type,
through the ordinary posting paths; the tick only links it to its occurrence. `bnx.q_upcoming` (`fin.recurring.upcoming`)
is the Home Upcoming list (BR-RPT-6, BR-PWA-4): the open reminders of active series the reader sees, by due date, with
totals per currency. RP-20 (`q_report` with `report_code` `RP-20`) lists each series with its status, terms, next due
date, last matched charge, open flags and drill-down to the matched journals, with the upcoming reminders and totals; its
filters are accounts, currency, category and status.

### Internal choices (9078, applied and listed)

1. The AI proposes; the deterministic candidates query gives it the evidence, so a proposal is checked against posted
   charges rather than trusted.
2. Confirmation is a batch on the Review screen for the Owner only; a member and an AI connection are refused
   (`FORBIDDEN_ROLE`, `FORBIDDEN_CHANNEL`), and a series confirmed twice is `PROPOSAL_NOT_OPEN`.
3. The worker tick runs on the existing three-hourly backstop, so a reminder appears within three hours of the start of
   its Toronto calendar day; reminders and flags are durable rows, raised once per occurrence.
4. A paused series is not ticked and is hidden from Upcoming; resuming counts from the next due date after the resume, so
   paused months are not flagged as missed.
5. A charge matches the nearest occurrence within the grace days, by transaction date; the payee key is the description
   without digits and punctuation, in upper case.
6. A charge's amount is the money that left the account: a mortgage payment counts as the whole payment (principal and
   interest), not only the expense line.
7. RP-20 shows each series' current status with matches, flags and reminders as of the report date. A charge whose
   journal the reader cannot see in full (the F3 rule) is left out of the last charge, the drill and the flag amount; the
   series facts and the next due date do not depend on it.
8. A candidate needs at least three charges on its schedule, for every cadence (9079; 9078 accepted two annual charges).
   An explicit proposal from fewer charges or from a bill is still accepted and waits for the Owner, as AT-BR-S37 does with
   one annual renewal.

### Owner decisions (2026-12-16, 18:17Z, "同意2个决定")

1. Defaults when a proposal names none: tolerance 10 %, grace 5 days, reminder 7 days before, 30 days before for an annual
   series (decision card, standard option). 9078 had 7 days for every cadence; 9079 sets 30 for annual and the three-charge
   rule of the same option.
2. The Owner can change the terms of each series on the Review screen before confirming (expected amount, tolerance,
   grace days, reminder lead days).

### Tests (AT-BR-S37, AT-BR-S19 RP-20, PWA)

- `AT-BR-S37` (`tests/fixtures/br/S37_recurring.json`, oracle `recurring()`, br-oracle/1.19, case
  `series_reminders_rp20`): twelve month-end charges of CAD 15.99 and one annual CAD 120.00 renewal give exactly two
  candidates and two proposals from an AI connection, none active before the Owner's batch confirmation. Ticks on a
  simulated clock follow month ends (Jan 31, Feb 28, Mar 31 in a non-leap year), remind an annual due date on the November
  DST change day once, on its Toronto day 30 days before (Oct 2, not at 23:59 on Oct 1; br-oracle/1.20); a CAD 17.99 charge and a missed month are flagged once each; an ended series
  raises nothing more. No journal line comes from an expected occurrence; the actual charge posts once by its own event
  type and matches its series. RP-20 and Upcoming equal the oracle for the Owner and for a member with a grant on the
  bank account only. Negatives: member and AI confirmation, a second confirmation, an ended series resumed, a proposal
  from a charge of another payee, a tick with an unknown key and a reversed candidate window.
- `AT-BR-S19`: RP-20 joins the catalog with series on four accounts (a mortgage, a utility with a 30-day lead, a
  restaurant with a changed expected amount, a paused and an ended series), unfiltered and with four filters, as the
  member and in zh-Hans.
- PWA `AT-RCR-UI-01`: an AI proposal and an app proposal on Review with the default terms shown; the Owner changes the
  expected amount and lead days of one and confirms it (only those two terms change), and rejects the other; after the
  worker tick Home lists the Upcoming charge with the new amount for the Owner, and the member (no grant on that account)
  sees none. axe-core finds no serious or critical violation on Review with the term inputs or on Home with Upcoming.
  `UT-DISPATCH-02`: the dispatcher calls the tick on backstop ticks only, and a failing tick does not stop the queue.
