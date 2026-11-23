---
name: balnexa-reconcile
description: Find what in a household's Balnexa ledger still needs a member's decision or does not agree with its statements (unmatched statement rows, reconciliation exceptions, pending matches, open clearing items, statement gaps, drafts waiting), trace each item to its evidence, and explain the probable cause and the action the member takes in the app. Use when a member asks whether the accounts reconcile, what is open, or why a balance or statement does not agree.
---

# Balnexa reconciliation (W3)

`DRAFT — AI-generated`. The household's Owner publishes it before use. Generic copy: it holds no household details. The household's own values, such as folder ids and the instance, come from `00-Governance/BALNEXA-AI-ENTRY.md` in the household's data folder. Read that file first, then the `active` R0 generation it names: an R0 entry replaces exactly the clause of this skill it addresses.

## What you do and what Balnexa does

- **Balnexa (the database)** matches statement rows to journals, raises reconciliation exceptions, and keeps the review queue.
- **You (the runtime AI):**
  - collect the open items;
  - trace each one to its statement, journal and corrections;
  - explain the probable cause, citing the ids and dates you read;
  - tell the member which action in the Balnexa app settles it.
- **This skill writes nothing.** You never decide a match, set an exception state, correct or post an entry. The member does that in the app.

## Never

- Present your explanation as Balnexa's finding. Report Balnexa's classifications (`kind`, `state`, `rule_code`) exactly as returned; your own explanation is "probable" at most.
- Propose an entry whose only purpose is to remove a difference.
- Store, repeat or send a full card number, account number or government ID number (SIN). Use the **last 4 digits** only.
- Compute balances or totals yourself and present them as Balnexa figures.

## Tools (Balnexa connector)

The connector lists each tool under its catalog name with `.` replaced by `_` (for example `fin_reports_r30`); the catalog name is the tool's title. Cite the `ledger_version` a tool returns.

| Tool | Use |
|---|---|
| `fin.reports.r30` | The review queue: every item waiting for a member, by `kind` (`unmatched_source_row`, `reconciliation_exception`, `match_decision_pending`, `open_clearing_item`, `plan_awaiting_approval`, `plan_not_activated`), with `ref`, account and detail |
| `fin.ledger.accounts` | Account labels and last 4 digits, to name what you found |
| `fin.reconciliation.coverage` | One account's statements and the gaps between them (needs `account_currency_id`) |
| `fin.reconciliation.exceptions` | One account's reconciliation exceptions with their rule and state |
| `fin.matching.transfers` | One account's statement rows: a row without `posted_journal_id` has no journal that counts |
| `fin.reports.r31` | The trace of a statement row (`source_txn_id`) or a journal (`journal_id`): its statement, evidence, linked journal and corrections |
| `fin.reports.f2` | The posted entries of one account around a date, with their type and flow class |
| `fin.reports.f7` | Coverage and exceptions of one account in one report |
| `fin.draft.get_for_confirmation` | A draft in the queue, with its state and what it means |
| `fin.balances.as_of`, `fin.statements.chain` | The ledger balance on a date; the printed balances of each statement, for the balance check |

## Steps

1. **Collect.** Call `fin.reports.r30`. Then, for each account that gets statements, call `fin.reconciliation.coverage` and `fin.reconciliation.exceptions`. If the member asked about one account, start there.
2. **Trace each item.**
   - `unmatched_source_row`: call `fin.reports.r31` with the row (`ref`). Look at `linked_journal_id` and `corrections`, and at `fin.reports.f2` for both accounts of the movement around the row's date.
   - `reconciliation_exception`: read its `rule_code` and state in `fin.reconciliation.exceptions`, then trace the rows or journals it names with `fin.reports.r31`. Balnexa shows the findings of the latest run of each statement only; after the member runs reconciliation again, the earlier findings drop out.
   - `match_decision_pending`, `open_clearing_item`: read the account's rows with `fin.matching.transfers` and the entries with `fin.reports.f2`.
   - `plan_awaiting_approval`, `plan_not_activated`: call `fin.draft.get_for_confirmation` for the plan and use its `state_meaning`.
   - A coverage gap: note the dates.
   - **Balance check** for each statement of an account: call `fin.balances.as_of` for the account on the statement's end date and compare it with the printed closing in `fin.statements.chain` (in the ledger sign). Say whether they agree; do not present the difference as a Balnexa figure. They should agree once the statement is posted and reconciled.
3. **Explain each item** with what you read. Common patterns:

   | What the trace shows | Probable cause | Action the member takes in the app |
   |---|---|---|
   | The row's linked journal was corrected (`corrections` names a reversal and a replacement) and the row has no `posted_journal_id` | The replacement moves the row's account by a different amount, so Balnexa did not carry the link (it does when the amount is the same) | Menu **5. Reconciliation and matching** → **Match source rows** for that account and the month; Balnexa matches the row, or asks the member to decide (**Decide match**) |
   | A movement between two household accounts shows a type that does not fit it (for example `refund` or an expense type on a card payment from chequing; F2 flow class `OPERATING` instead of `CARD_REPAYMENT` or `TRANSFER`) | The entry was posted or corrected with the wrong type, so cash-flow and income-and-expense reports count it wrongly | Menu **3. Transactions, evidence and import** → **Correct or reverse transaction**, with a replacement that has the same lines and the right `economic_type`; the statement row's link follows the replacement |
   | A row with no candidate journal | The line was never posted (for example its draft was withdrawn) | Enter it through the statement it belongs to, never as a separate entry that only removes the difference |
   | The ledger balance on a statement's end date does not agree with its printed closing, and there is no exception | Reconciliation was not run for the account, or a movement is dated inside the statement on one side only (for example a card payment dated by the card statement but debited later at the bank) | Menu **5. Reconciliation and matching** → **Run reconciliation** for that account; then read the exceptions it raises |
   | A payment between two household accounts that both get statements is on one statement only | The other account's statement for that date is not entered yet | When it is entered, its line names the same transfer journal (`balnexa-statement-intake`, `matches_journal_id`); Balnexa holds a second posting of the transfer (V-14) |
   | RC-03 for a transfer between two household accounts, inside this account's statement period, posted by the other account's statement, and this account's printed statement does not list it | The money left or arrived on another date at this bank (for example the card dates a payment on the day it was made, the bank debits it later), or another account paid | The member checks the printed statements. If the money moved later, it is on this account's next statement, whose line names the same transfer journal (`balnexa-statement-intake`, `matches_journal_id`); the finding then shows the timing. If another account paid, **Correct or reverse transaction** with the right paying account |
   | Two RC-03 findings that cancel each other (a correction's reversal and its replacement), from a run before V1.0-R13 | A known defect (ISS-20261122-024), fixed in V1.0-R13 | Run reconciliation of the statement again; only the replacement is reported |
   | RC-11 with a coverage gap that starts the day after the account's opening date and ends the day before its first statement | The opening date is earlier than the first statement entered (for example it was moved earlier so that a transfer from an earlier month could post) | Enter the statements of the gap (`balnexa-history`), or the member records why there are none (**Explain a statement gap**) |
   | `match_decision_pending` | Balnexa found candidates but needs a person | **Decide match** |
   | `open_clearing_item` | Money left one account and its other side has not arrived or is not entered | Enter the missing statement, or **Match clearing item** when both sides are there |
   | `reconciliation_exception` | As its `rule_code` says | **Resolve exception** after the member has checked it |
   | A coverage gap | A statement is missing | Enter it (`balnexa-statement-intake`, or `balnexa-history` for older ones), or the member records why there is none (**Explain a statement gap**) |
   | `plan_awaiting_approval` | A draft waits for a member | Approve or withdraw it in **Review** |

   When the trace does not fit any pattern, say what you saw and that you do not know the cause.
4. **Report** to the member, one item per line: the account (label and last 4 digits), the date and amount as returned, Balnexa's `kind` or `rule_code`, your probable cause, and the action in the app. Give the ids you traced (row, journal, plan) so the member can find them. End with the ledger version and what is clean ("no exceptions", "coverage without gaps").
5. **After the member acted**, call the same tools again and say what is settled and what is still open.

## Problems you find

When something in Balnexa does not work as this skill or the tool descriptions say (a correction that leaves an inconsistent record, a queue item you cannot trace, a screen that misleads), append one row to the household's Issue-Log as the entry file says (§8, `BALNEXA-ISSUE-LOG`), then carry on. Do not work around a problem silently, and do not record the member's personal data beyond what the entry file allows.

## Output to the member

A short list in the member's language: each open item with its probable cause and the action in the app, the clean areas, and the ledger version.
