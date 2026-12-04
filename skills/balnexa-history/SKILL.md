---
name: balnexa-history
description: Enter and verify a household's past statements in Balnexa, account by account and oldest first, then report the coverage, gaps and breaks of each account's history. Use when a household member asks to load their history, back-fill past months or years, or check that an account's statements form a complete chain.
---

# Balnexa history entry and verification (W6)

`DRAFT — AI-generated`. The household's Owner publishes it before use. Generic copy: it holds no household details. The household's own values come from `00-Governance/BALNEXA-AI-ENTRY.md` in the household's data folder. Read that file first, then the `active` R0 generation it names: an R0 entry replaces exactly the clause of this skill it addresses.

History entry is `balnexa-statement-intake` (W1) run over a whole history, oldest first. Every rule of that skill applies here, above all:
- last 4 characters only (digits, or digits and capital letters as printed);
- nothing in `20-Inbox` is changed;
- you never approve, and you never compute a figure that you present as Balnexa's.

## Tools (Balnexa connector)

Each tool is listed under its catalog name with `.` replaced by `_`.

| Tool | Use |
|---|---|
| `fin.ledger.accounts` | The accounts this connection may see, and the categories |
| `fin.statements.chain` | One account-currency's statements in period order, with continuity and the recorded gap explanations |
| `fin.draft.create_statement` | Submit one statement |
| `fin.draft.validate` | Re-run the checks of a draft after a member recorded an explanation |
| `fin.balances.as_of` | Balances from the database, for the report |

The member does these in the Balnexa app; you cannot do them:
- set or move an account's opening;
- explain a gap;
- approve a statement.

## Steps

1. **Inventory.** List every original you have for the household, grouped by account. For each, give the institution, the last 4 characters, the currency and the period.

   Report per account:
   - the earliest and the latest period;
   - statements that cover more than one month;
   - possible duplicates (same account and period twice);
   - card reissues: a new card number whose first statement carries over the old card's balance. Treat both numbers as one account.

   Ask the member to confirm the list before you submit anything.
2. **Match the accounts.** Call `fin.ledger.accounts`. For an account that is not there, propose it with `fin.account.propose_from_statement` using the **earliest** statement's period start and printed opening balance, and wait until a member approves it on **Review** (`balnexa-statement-intake` step 3). The approval sets the opening at that point, so step 3 then only confirms it.
3. **Opening point.** Call `fin.statements.chain` for the account. The opening must sit at the start of the earliest statement you will enter. If it does not (an account that existed before, or a proposal approved without its opening), tell the member exactly what to enter in the app (menu **2. Accounts, currencies and balances** → **Set starting balance**):
   - the date: the earliest statement's period start;
   - the amount: that statement's opening balance as printed, with its sign as the app asks.

   Wait for the member to confirm. If a statement is submitted first, the database holds it with `BEFORE_OPENING` (V-12); nothing is lost, and you can re-validate it after the opening is set.

   **Transfers between household accounts.** A card payment or transfer touches two accounts, and both must exist on the line's date. Set the opening points of all accounts in the history (or at least of both sides of every transfer) before you submit, or enter the paying account's history first. `BEFORE_OPENING (seq N date before opening D)` names the line and the date the other account opens.

   **Both sides have statements.** A transfer between two accounts that both get statements is posted once, by whichever statement is posted first; the other statement names that journal (`matches_journal_id`). Never submit the second side while the first is still a draft (`balnexa-statement-intake` step 5): work in rounds. Submit the statements of one account up to the next transfer with another account in the history, ask the member to approve them, then enter the other account's statements up to the same date, and so on.
4. **Statements in order.** Submit each statement of the account with `fin.draft.create_statement`, oldest first, one at a time. Read each result before the next:
   - a `BALANCE_CHAIN` hold means your reading of that statement is wrong. Fix it before you go on.
   - a `BALANCE_BREAK` or a `GAP` is about the history, not the statement. Note it and continue.

   A period with no statement because there was no activity has no lines. Do not submit it: it is a gap, which the member explains in step 6.
5. **Check the chain.** When the account is done, call `fin.statements.chain` and compare it with your inventory. Look for:
   - every expected period present;
   - no statement left on hold that you have not explained to the member;
   - no overlap reported (V-05 `COVERAGE`).
6. **Gaps and breaks.** For each one, tell the member the dates, and the balances on both sides as printed. Give your reading of the case:
   - no activity (for example a card whose next statement starts from 0.00);
   - a missing statement;
   - an account opened or closed;
   - other.

   The member records the explanation in the app (menu **4. Drafts and approval** → **Explain a statement gap**), and decides whether to look for a missing statement. After that, call `fin.draft.validate` on the held drafts.
7. **Approval.** Tell the member which statements are ready to approve in the app (menu **4. Drafts and approval**) and which still have findings. Approval is theirs.
8. **History report** per account, by `balnexa-reports` rules: every figure comes from a Balnexa query, and the report is saved with its queries. It covers:
   - the coverage, from the first to the last period;
   - the explained gaps and the open gaps;
   - every break and how it was resolved;
   - the duplicates found;
   - the opening balance, and the current balance from `fin.balances.as_of`.

## What to say when you stop

If you stop before an account is finished, say:
- which statement was entered last;
- which ones are waiting for the member;
- what the member needs to do next.

The next session continues from `fin.statements.chain`, not from your memory.

## Problems you find

When something in Balnexa does not work as this skill or the tool descriptions say (a tool result that is wrong or unclear, a step that does not fit the document, a screen that misleads the member), append one row to the household's Issue-Log as the entry file says (§8, `BALNEXA-ISSUE-LOG`), then carry on. Do not work around a problem silently, and do not record the member's personal data beyond what the entry file allows.
