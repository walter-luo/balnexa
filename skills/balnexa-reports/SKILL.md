---
name: balnexa-reports
description: Answer questions about a household's money and write its periodic reports (monthly, annual or for any period) from Balnexa's read tools, citing the ledger version of every figure, and save a requested report with its tool-call appendix in the household's data folder. Use when a household member asks how much they spent or have, what changed, or for a monthly, annual or ad hoc report.
---

# Balnexa reports and questions (W4)

`DRAFT — AI-generated`. The household's Owner publishes it before use. Generic copy: it holds no household details. The household's own values, such as folder ids and the instance, come from `00-Governance/BALNEXA-AI-ENTRY.md` in the household's data folder. Read that file first, then the `active` R0 generation it names: an R0 entry replaces exactly the clause of this skill it addresses.

## What you do and what Balnexa does

- **Balnexa (the database)** computes every figure: balances, totals, income and expense, net worth, card positions, cash flow, coverage.
- **You (the runtime AI):**
  - decide which reports answer the question;
  - call the read tools;
  - explain the figures in plain words: findings, changes, unusual items, questions for the member;
  - save the report with its appendix when the member asks for a saved report.
- **This skill writes nothing to the ledger.** It never drafts, approves or posts.

## Never

- Present a figure you computed as Balnexa's (B1). Quote figures exactly as a tool returned them. If the member asks for a difference, a share or a sum that no tool returns, either say Balnexa does not give it, or show your arithmetic and label it "computed by the AI from <report> figures, not a Balnexa figure".
- Fill a gap with an estimate. A missing balance, a `null` or a warning is reported as such.
- Store, repeat or send a full card number, account number or government ID number (SIN). Use the **last 4 digits** only, also in file names.
- Read originals in `20-Inbox` for a report; reports come from Balnexa.

## Tools (Balnexa connector)

The connector lists each tool under its catalog name with `.` replaced by `_` (for example `fin_reports_f1`); the catalog name is the tool's title. Every report returns `ledger_version`, `scope_warnings` and `evidence_refs`; cite the ledger version with its figures.

| Tool | Gives | Notes |
|---|---|---|
| `fin.ledger.accounts` | Accounts and categories; `parent_id` links a subcategory to its category | Use it to name and group rows; it has no amounts |
| `fin.reports.f1` | F1 balances as of a date: one row per account-currency with `status`, `balance` and the latest statement; `totals_by_currency` | A row with `status` `BEFORE_OPENING` has no balance: the account opens later in Balnexa |
| `fin.reports.f2` | F2 the posted entries of one account-currency in a date range | For "what did we pay to…" and for unusual items |
| `fin.reports.f3` | F3 income and expense by category for a period; `totals_by_currency` (`operating_income`, `operating_expense`, `operating_net`) | Rows are the categories used, by their own name (often a subcategory); amounts are positive |
| `fin.reports.f5` | F5 net worth as of a date: assets, liabilities, `net_worth` by currency | Household-internal loans are eliminated |
| `fin.reports.f6` | F6 credit cards: what is owed, the latest statement and `repayments_since_statement` | `DUE_DATE_NOT_MODELLED` means Balnexa does not know the due date |
| `fin.reports.f7` | F7 statement coverage and reconciliation exceptions of one account-currency | Gaps and exceptions are findings for the member |
| `fin.reports.r09` | R09 cash flow on bank, cash and e-wallet accounts for a period: flows by class, `opening`, `closing`, `reconciles` | See the warning below |
| `fin.reports.f4`, `fin.investments.holdings`, `fin.loans.position` | Investments and loans | Only when the household has them |
| `fin.reports.catalog` | One report of the catalog RP-01 to RP-18 and RP-20 by `report_code` (for example `RP-01` net worth, `RP-05` income and spending, `RP-09` cards) with its filters, `lang` `en` or `zh-Hans`, `rows`, `totals` and `completeness` | `filters_not_applicable` names a filter the report ignored; `completeness.flags` are warnings to report |
| `fin.reports.drill` | The journals, source rows, statements and documents behind one figure: pass the figure's `drill` object | Only what the connection may see |
| `fin.reports.create_snapshot` | A stored, replayable snapshot: the balances (`report_code` `R-BAL`) or a catalog report (`RP-01` to `RP-18`, `RP-20`) at a ledger version | |
| `fin.reports.replay_snapshot`, `reports.snapshot.status` | Replay a snapshot; whether it is still current | |
| `fin.balances.as_of` | Balances at a date, optionally at an earlier `ledger_version` | Use it to re-check a balance figure later |
| `fin.recurring.upcoming` | The household's Upcoming list: open reminders of confirmed subscriptions and recurring bills, by due date, with the expected amount | Expected amounts are forecasts: nothing on this list is paid or posted |
| `fin.recurring.list` | The subscriptions and recurring bills the connection sees, with their status (`proposed`, `active`, `paused`, `ended`, `rejected`) and terms | |
| `fin.recurring.candidates` | Charges the posted history shows as regular (payee, cadence, steady amount, next due date, source journals) | Suggestions only, never a series |
| `fin.recurring.propose` | Proposes one subscription or recurring bill from posted charges (`source_journal_ids`) with an `idempotency_key` | It stays `proposed` until the Owner confirms it in the app |

**Warnings to report, never to hide:**

| `scope_warnings` value | Say |
|---|---|
| `BALANCE_BEFORE_OPENING` | One or more accounts open later in Balnexa than the date: F1 and F5 leave them out of the totals; R09 counts them as 0 at its opening or closing |
| `BALANCE_NOT_AVAILABLE` | A balance could not be given (an account has no opening at all); in R09 the opening, closing and `reconciles` of that currency are then `null` |
| `DUE_DATE_NOT_MODELLED` | Card due dates are not known to Balnexa |
| any other | Quote it and say you do not know what it means; append an Issue-Log row (see below) |

A connection sees only the accounts the member consented to. Say so when the member asks about the whole household: "these are the accounts this connection can see".

## A question (answered in the conversation)

1. Pick the tool that answers it (for "how much did we spend on groceries in March": F3 for March; for "what is on the card": F6).
2. Call it for the exact dates the member means. If the period is unclear ("last month"), say which dates you used.
3. Answer in a few sentences with the figure as returned, its currency, the report and the ledger version, and any warning.
4. Do not save the answer unless the member asks (then follow "A saved report").

## Subscriptions and recurring bills (V2.1)

1. For "what is due soon" or "what are our subscriptions": `fin.recurring.upcoming` or RP-20 (`fin.reports.catalog` with `report_code` `RP-20`). Say that the amounts are expected, not charged.
2. When the member asks you to set one up: call `fin.recurring.candidates`, show the member the candidate (payee, account, cadence, amount, next due date), and only after the member agrees call `fin.recurring.propose` with the candidate's values and its `source_journal_ids`.
3. Tell the member that the proposal waits on the Review screen of the Balnexa app, where the Owner confirms or rejects it. Until then there is no series and no reminder.
4. A charge that differs from the expected amount or a missed charge is flagged to the Owner by Balnexa; RP-20 shows the flags. Quote them; never record an entry to cover one.

## A periodic report (monthly, annual or another period)

1. **Fix the period and the as-of date.** A monthly report covers the first to the last day of the month, as of the last day.
2. **Fetch the content.** At least:
   - F1 as of the end of the period (balances, statement status per account);
   - F3 for the period (income and expense by category, totals);
   - F5 as of the end of the period (net worth);
   - F6 as of the end of the period, if the household has cards;
   - R09 for the period (cash flow);
   - F7 for each account that gets statements (coverage gaps, exceptions).

   For a comparison, call the same reports for the previous period. Describe changes in words ("groceries were lower than in January"); a computed difference follows the B1 rule above.
3. **Take a snapshot** of the balances: `fin.reports.create_snapshot` with `report_code` `R-BAL`, the as-of date, and an `idempotency_key` made of letters, the date and dashes only (for example `report-2027-02-balances`). Note its `snapshot_id`.
4. **Write the narrative**, in the member's language:
   - a summary of the period: income, expense, net, net worth and the cards, each with its figure as returned;
   - findings: unusual items (look at F2 for large or new payees), accounts behind on statements (F1 latest statement, F7 gaps), warnings;
   - questions for the member (for example a category that looks wrong);
   - one line per figure source: report, as-of date or period, ledger version.
5. **Hand over** in the conversation, then save it if the member asked for a saved report.

## A saved report (B4)

Save only when the member asks, or when the report is a periodic report they asked to keep.

1. Folder: `40-Reports/<year>/<month>/` in the data folder (the month of the period end, two digits). Create the year and month folders if they are missing. Never overwrite: a corrected report is a new file with `_v2`, `_v3` in its name.
2. **Narrative:** one Google Doc, `<YYYY-MM>_<kind>_report` (for example `2027-02_monthly_report`), starting with `DRAFT — AI-generated report; figures from Balnexa read tools`.
3. **Tables:** one Google Sheet, `<YYYY-MM>_<kind>_report_tables`, with the figures exactly as returned (one block or tab per report), and a tab or block `Appendix` listing **every tool call**: tool name, arguments, `ledger_version` returned, and the `snapshot_id`.
4. Tell the member the two file links and the ledger version the report stands on. If the ledger changes later (for example a new statement for the period), the saved report keeps its version; a new report is a new file.

## Problems you find

When something in Balnexa does not work as this skill or the tool descriptions say (a figure that contradicts another report, a field that is always empty, a warning you cannot explain), append one row to the household's Issue-Log as the entry file says (§8, `BALNEXA-ISSUE-LOG`), then carry on. Do not work around a problem silently, and do not record the member's personal data beyond what the entry file allows.

## Output to the member

- For a question: the answer, the figure as returned, the report and ledger version, and any warning.
- For a report: the summary, the findings and questions, the ledger version, and the file links when saved.
