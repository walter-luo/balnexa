---
name: balnexa-statement-intake
description: Enter one bank, card or investment statement into Balnexa. Read the document, submit it whole as a statement draft, report the database checks, and file the original. Use when a household member gives you a new statement, or asks you to process the statements waiting in the data folder.
---

# Balnexa statement intake (W1)

`DRAFT — AI-generated`. The household's Owner publishes it before use. Generic copy: it holds no household details. The household's own values, such as folder ids and the instance, come from `00-Governance/BALNEXA-AI-ENTRY.md` in the household's data folder. Read that file first, then the `active` R0 generation it names: an R0 entry replaces exactly the clause of this skill it addresses.

## What you do and what Balnexa does

- **You (the runtime AI):**
  - read the statement;
  - copy the printed values;
  - propose a classification for each line;
  - submit the statement;
  - explain the result;
  - file the original.
- **Balnexa (the database):**
  - checks the statement;
  - computes fingerprints and signs;
  - keeps the draft until a member approves it in the Balnexa app.
- **You never approve, post or compute a figure.** If a check fails, the statement or your reading of it is wrong, so look again; do not adjust numbers to make a check pass.

## Never

- Store, repeat or send a full card number, account number or government ID number (SIN). Use the **last 4 characters** only: digits, or digits and capital letters as printed (for example `542A`). **One exception:** the full number of a bank, investment or loan account goes once, from the statement, into the field `account_number` of `fin.account.submit_number` (step 3), and nowhere else: not in your answer, a note, a file name or another tool.
- Change, rename, move or delete anything in `20-Inbox`.
- Compute balances or totals yourself and present them as Balnexa figures.
- Approve a draft or ask a member to approve something you have not shown them.
- Ask a member to approve a draft whose `awaiting_approval` is false: it is already approved, posted, replaced or withdrawn.

## Tools (Balnexa connector)

The connector lists each tool under its catalog name with `.` replaced by `_` (for example `fin_draft_create_statement`); the catalog name is the tool's title.

| Tool | Use |
|---|---|
| `fin.reports.f2` | The posted entries of the account in the statement period, to find entries a member already made by hand (step 5) |
| `fin.balances.as_of` | Check that another household account a line touches already exists in Balnexa on that date (status `BEFORE_OPENING` means it does not) |
| `fin.ledger.accounts` | Find the account-currency of the statement (match institution, currency and the last 4 characters in `reference_display`) and the categories for classification (`parent_id` links a subcategory to its category) |
| `fin.statements.chain` | See the statements already entered for the account, their periods, balances and continuity |
| `fin.draft.check_statement` | Check a statement with the same arguments as `fin.draft.create_statement`; stores nothing |
| `fin.draft.create_statement` | Submit the statement |
| `fin.draft.validate` | Re-run the checks of a draft (after a member explained a gap) |
| `fin.draft.withdraw` | Withdraw your own draft |
| `fin.draft.get_for_confirmation` | Show a draft as the member sees it, with its state and what the state means (`state_meaning`, `awaiting_approval`, `posted`) |
| `reg.institutions.search` | Find the institution's id for a new account |
| `fin.account.propose_from_statement` | Propose a new account read from the statement; a member approves it in the app |
| `fin.account.submit_number` | Hand the full number of a bank, investment or loan account to the Owner once, from the statement; the answer holds the last 4 only |
| `fin.account.proposals` | See your proposals and whether a member decided them |

## Steps

1. **Find the statement.** Look for originals in `20-Inbox` that have no row in the index (`10-Index`), or use the file the member gave you. Work on one account at a time, oldest period first.
2. **Read it.** Note the following, all as printed:
   - the institution, the product and the last 4 characters of the account or card number (digits, or digits and capital letters, as printed);
   - the currency and the period (from and to);
   - the opening (previous) balance and the closing (new) balance;
   - every line: posting date, amount, description and bank reference if any.

   On a multi-page statement, make sure you have every line. If the text is unclear, say so; do not guess an amount.
3. **Find the account.** Call `fin.ledger.accounts`. Match on the institution, the currency and the last 4 characters (`reference_display`). If more than one account matches, ask the member which one; do not pick. A card may be reissued with a new number on the same account: a carried-over balance shows it; ask the member before treating it as a new account.

   **No match: propose the account (step one of two).**
   - Find the institution with `reg.institutions.search`. If it is not in the registry, tell the member; only a member can add an institution.
   - Call `fin.account.propose_from_statement` with the institution id, the account type (`bank_deposit`, `credit_card`, `investment`, `loan_payable`, …), the last 4 characters (capital letters as printed, for example `542A`), the currency, the holder names as printed, and, from the **earliest** statement you will enter for this account, `period_from`, `opening_balance` as printed and `sign_convention`.
   - `ACCOUNT_EXISTS` means the household already has this account but this connection may not see it: ask the member to add it to this connection in the Balnexa app (Settings → AI connections → **Add accounts**), do not propose it again.
   - Tell the member to approve the new account on **Review** in the Balnexa app. Approving creates the account, sets its opening balance from the statement, and lets you see it. Stop here until `fin.account.proposals` shows the proposal `APPROVED` and `fin.ledger.accounts` lists the account; then continue with step 4 (step two: the statement).

   **Full account number (bank, investment and loan accounts only).** If the statement prints the whole number and you have not submitted it for this account before, call `fin.account.submit_number` once with the `account_currency_id` (or, for an account you have just proposed, its `proposal_id`), the number as printed and the closing date of the statement.
   - Never for a credit card, and never a number the statement does not print in full. Do not ask the member to type it.
   - The answer holds the last 4 only, and no tool returns the number. Tell the member that a number waits on **Review** in the app, where the Owner opens it, compares it with the statement and stores it. Name it by its last 4.
   - `ACCOUNT_REFERENCE_DIFFERS`: the number does not end with the last 4 the account is registered with. Read the statement again; if it is right, the statement may belong to another account. `SIN_CANDIDATE` or `PAN_CANDIDATE`: Balnexa cannot tell the number from a SIN or a card number and does not store it; the account keeps its last 4. Do not try another spelling.
   - `FORBIDDEN_ROLE`: only the Owner's AI connection submits numbers. Go on with the statement; the number is not needed for it.
4. **Check the history.** Call `fin.statements.chain` for the account. If the same period is already there, the statement is already entered or pending: read that draft with `fin.draft.get_for_confirmation` and tell the member its state in the words of `state_meaning` (for example, `activated` means approved and posted, so nothing is left to do); do not submit it again. If this statement is older than the first one entered, or there is a gap before it, say so. History is handled by `balnexa-history`.
5. **Classify each line.**
   - Give every line a `counter_ledger_account_id` from the categories, or typed `lines` for a transfer between household accounts (for example a card payment from a chequing account: `economic_type` `card_repayment`, both accounts).
   - **The other account of a transfer must already exist on the line's date.** Call `fin.balances.as_of` for that account on the line's date. If its status is `BEFORE_OPENING` (or the account is not visible to you), do not guess: ask the member which account paid, and tell them it opens later in Balnexa. They can enter that account's earlier statement first, or move its opening date earlier in the app (menu **2. Accounts, currencies and balances** → **Set starting balance**).
   - **Ask, do not pick.** If the household has more than one account that could have paid, or you are not told which one, ask the member before you submit, even when one account seems likely.
   - **A card payment or transfer whose other account you do not know is not a category.** Never put it under an expense or income category (for example "Other Expense") to get the draft through: Balnexa would post it as a refund or income. Ask the member which account paid **before** you submit, then use typed `lines` with that account. Only if the member cannot say now, submit the line with `needs_review: true` and tell them plainly that, in the app, they must pick the paying account for that line (not just tick Reviewed).
   - **Entries already in Balnexa.** Call `fin.reports.f2` for the account and the statement period. A posted entry with the same amount on this account (same sign) within 7 days of a line may be the same money already entered: a purchase entered by hand, or a transfer that the **other** account's statement already posted (for example the card statement posted the payment from chequing; the chequing statement's line for it is the other side). Entries that this account's own earlier statements posted do not count; `fin.draft.check_statement` tells you through V-13. If you are sure it is the same, give that line `matches_journal_id` (the entry's journal id) and no category or `lines`: the line then posts nothing and the entry is counted once. If you are not sure, ask the member. Never match two lines to one entry.
   - **A transfer with another household account that gets statements.** Before you give a transfer line typed `lines`, call `fin.statements.chain` for the other account. If a statement of that account covers the line's date, that statement already posted the transfer: find it with `fin.reports.f2` and name it (`matches_journal_id`). Typed `lines` there would post it twice, and Balnexa holds such a draft (V-14).
   - **The other side of a transfer is still a draft.** If `fin.statements.chain` of the other account shows a statement covering the line's date that is not yet `activated` (submitted, waiting for approval or on hold), do not submit this statement yet. Typed `lines` would post the transfer a second time once the other statement is posted, and an unposted draft has no journal you could name. Tell the member that the other statement must be approved first. When `fin.draft.get_for_confirmation` shows it `activated`, find its journal with `fin.reports.f2` and name it on this line (`matches_journal_id`). When you enter several accounts, enter one side of each transfer, wait for its approval, then the other side.
   - **A payment to an account the household does not keep in Balnexa** (for example a credit card held at another bank, or someone else's card). Ask the member which of these they want, and do not choose for them:
     - **Add the account to Balnexa.** Propose it with `fin.account.propose_from_statement` (institution, type, last 4 characters, currency; no statement is needed: leave out `period_from` and `opening_balance`). After the member approves it and sets its opening on or before the payment date (menu **2. Accounts, currencies and balances** → **Set starting balance**), give the line typed `lines` (`card_repayment` for a card). Tell the member that this account's balance stays incomplete until its own statements are entered.
     - **The money leaves the household** (for example a gift paid onto someone else's card). The member names the category; use it only on their explicit answer, and say in your summary which line and why.
   - **Subscriptions.** Music and video streaming (for example Netflix, Spotify, Disney+, YouTube Premium) → **Bills & Utilities › TV & Streaming**. Software, apps, cloud storage, news and memberships → **Entertainment › Subscriptions**. An R0 entry of the household may replace this rule.
   - Mark a line `needs_review: true` when you are not sure. The member then decides, line by line, in the app; lines marked for review stand out there with their type.
6. **Submit.** Call `fin.draft.create_statement` with:
   - `account_currency_id`, `period_from`, `period_to`;
   - `opening_balance` and `closing_balance` as printed;
   - `sign_convention`: `asset_positive` for bank and investment accounts, `owed_positive` for cards and loans as printed;
   - `lines` with amounts in the same convention;
   - `institution`, `account_last4` (the last 4 characters as printed, capital letters as printed), and the Drive `source_file_id`.

   For a corrected version of your own open draft, pass `supersedes_plan_id`.

   **Signs, worked example (card, `owed_positive`).** Copy amounts exactly as printed; Balnexa turns them to the ledger sign. A card statement prints purchases positive and payments negative:

   | Printed line | `amount` you send | Classification |
   |---|---|---|
   | `LOBLAWS … 85.40` | `"85.40"` | Groceries (`card_spend`) |
   | `PAYMENT - THANK YOU -250.00` | `"-250.00"` | typed `lines`, `card_repayment`: card `+250.00`, chequing `-250.00` (typed lines are in the **ledger sign**: money into the card account reduces what is owed) |

   With `opening_balance` `250.00` (owed) and `closing_balance` as printed, V-04 checks opening + lines = closing. A bank statement (`asset_positive`) prints deposits positive and withdrawals negative; send them as printed.

   **Check first, then submit once.** Call `fin.draft.check_statement` with exactly the arguments you will submit. It runs every check and stores nothing. If V-04 or another check fails, its text says where (step 7): fix your reading and check again. When the checks show only what you expect (for example `REVIEW_QUEUE` for lines you marked), submit once with `fin.draft.create_statement`. Never send trial or one-line drafts with `fin.draft.create_statement`: each one is stored and must be withdrawn.
7. **Report the checks** from `validation_result` and `continuity`, in plain words:

   | Check | Meaning | What you do |
   |---|---|---|
   | V-04 `HOLD:BALANCE_CHAIN (ledger sign: opening … + lines … = …, closing …)` | Opening + lines ≠ closing; the figures are in the ledger sign | Re-read the statement: a missed or misread line, or a wrong sign. Correct and resubmit with `supersedes_plan_id` |
   | V-03 `HOLD:DUPLICATE`, V-05 `HOLD:COVERAGE` | The statement or some lines are already entered or pending | Tell the member; usually withdraw your draft |
   | V-11 `HOLD:BALANCE_BREAK` | The opening does not meet the previous closing | Tell the member the dates and both balances. The usual cause is a missing statement. Only a member can record an explanation, in the app (menu **4. Drafts and approval** → **Explain a statement gap**) |
   | V-11 `FINDING:GAP` | Dates missing between statements, balances match | Often no activity, but equal balances do not prove it. Tell the member the dates; a member records why there is no statement |
   | V-12 `HOLD:BEFORE_OPENING (seq N date before opening D)` | Line N is dated before the opening date D of an account it touches: this account (older statement: use `balnexa-history`) or the other account of a transfer | Tell the member which line and date. For the other account: enter its earlier statement first, or the member moves its opening date earlier in the app (menu **2. Accounts, currencies and balances** → **Set starting balance**); then resubmit |
   | V-09 `HOLD:REVIEW_QUEUE (seq …)` | Lines marked for review | List them for the member. The member reviews them in the app (**Review the lines** on the draft screen); you need not resubmit |
   | V-13 `HOLD:MATCH (seq … why)` | A line's `matches_journal_id` does not hold: different amount, more than 7 days apart, already a statement line's, named twice, or corrected | Re-check with `fin.reports.f2`; remove the match (give a category) or name the right entry, then resubmit |
   | V-14 `HOLD:COVERED (seq N date in statement from..to)` | A transfer line would post into another household account inside that account's statement, which already posted the transfer | Name the existing transfer journal on that line (`matches_journal_id`) instead of typed `lines`, then resubmit |
   | V-07 `HOLD:ECONOMIC_TYPE (seq …)` | A line's type does not fit its accounts | Check the category or the transfer lines of that line |
8. **Hand over.** If `hold_reasons` is empty, tell the member the draft is ready to approve in the Balnexa app; if it is not, say the draft is on hold, list each hold and what clears it (step 7), and do not call it ready. Give the period, the number of lines, the opening and closing balances as printed, and any finding. Use `fin.draft.get_for_confirmation` if they want the exact content.

   **States.** Report a draft's state only as `fin.draft.get_for_confirmation` returns it, using `state_meaning`:

   | `state` | Meaning |
   |---|---|
   | `frozen` | Not posted; waiting for a member's approval in the app (or on hold: see `hold_reasons`) |
   | `approved`, `executing`, `sealed` | Approved; posting pending, not yet in balances. Do not ask for approval again |
   | `activated` | Approved and posted (`posted` true, `posted_ledger_version`); nothing left to approve |
   | `superseded` | Replaced by a newer version (`superseded_by`); read that one |
   | `stale` | Not posted: the ledger changed after approval; a member must approve the current version again |
   | `void` | Withdrawn; never posted |

   In the app the member may change a line's category or mark it reviewed. That makes a new version, which supersedes yours (`fin.statements.chain` shows it); you can still read it with `fin.draft.get_for_confirmation`. Do not resubmit over a member's review unless they ask.
9. **File the original** after approval (`balnexa-filing`):
   - copy it to `30-Processed/<person>/<year>/<institution>/<date>_<institution>_<last4>_statement_<period>.<ext>`;
   - add the index row;
   - never change the original.

## Problems you find

When something in Balnexa does not work as this skill or the tool descriptions say (a tool result that is wrong or unclear, a step that does not fit the document, a screen that misleads the member), append one row to the household's Issue-Log as the entry file says (§8, `BALNEXA-ISSUE-LOG`), then carry on. Do not work around a problem silently, and do not record the member's personal data beyond what the entry file allows.

## Output to the member

A short summary in the member's language:
- the account (institution and last 4 characters) and the period;
- the line count;
- the printed balances;
- the check results;
- what they need to do.

Do not paste the whole statement back.
