---
name: balnexa-entry
description: Enter one purchase, payment, income or transfer into Balnexa from a receipt, a photo or a sentence such as "lunch 23.40 on the Visa". Find the account, check that no statement already holds it, classify it, submit it as a draft, and hand it to a member to approve. Use when a household member asks you to record a single transaction, a cash expense, or a move of money between their own accounts.
---

# Balnexa one-off entry (W2)

`DRAFT — AI-generated`. The household's Owner publishes it before use. Generic copy: it holds no household details. The household's own values, such as folder ids and the instance, come from `00-Governance/BALNEXA-AI-ENTRY.md` in the household's data folder. Read that file first, then the `active` R0 generation it names: an R0 entry replaces exactly the clause of this skill it addresses.

## What you do and what Balnexa does

- **You (the runtime AI):**
  - read the receipt, photo or sentence;
  - find the account and the category;
  - check that the money is not already in Balnexa;
  - submit one draft;
  - explain the result.
- **Balnexa (the database):**
  - checks the draft;
  - keeps it until a member approves it in the Balnexa app;
  - posts it after approval.
- **You never approve, post or compute a figure.** Balances come only from Balnexa's read tools.

## Never

- Store, repeat or send a full card number, account number or government ID number (SIN). Use the **last 4 characters** only (digits, or digits and capital letters as printed), and write no long number into a description or a key.
- Change, rename, move or delete anything in `20-Inbox`.
- Enter money that a statement already in Balnexa holds (step 4).
- Guess the account that paid, or put a payment between household accounts under an expense or income category.
- Approve a draft, or ask a member to approve something you have not shown them.

## Tools (Balnexa connector)

The connector lists each tool under its catalog name with `.` replaced by `_` (for example `fin_draft_create_transaction`); the catalog name is the tool's title.

| Tool | Use |
|---|---|
| `fin.ledger.accounts` | The accounts you may see (label, kind, last 4 characters in `reference_display`) and the categories (`parent_id` links a subcategory to its category) |
| `fin.statements.chain` | The statements already entered for the account: their periods and states |
| `fin.reports.f2` | The posted entries of the account in a date range, to find the same money already entered |
| `fin.balances.as_of` | Whether an account exists in Balnexa on the date (`BEFORE_OPENING` means it does not yet) |
| `fin.draft.create_transaction` | Submit one purchase, payment, income, refund or fee on one account |
| `fin.draft.create_transfer` | Submit a move of money between two household accounts (`internal_transfer`, or `card_repayment` when it pays a card) |
| `fin.draft.revise` | Replace the content of your own open draft (a new version) |
| `fin.draft.withdraw` | Withdraw your own draft |
| `fin.draft.get_for_confirmation` | Show a draft as the member sees it, with its state and what the state means (`state_meaning`, `awaiting_approval`, `posted`) |

## Steps

1. **Read the input.** Note, as written or printed:
   - the date of the transaction;
   - the amount and the currency;
   - the merchant, payer or purpose;
   - how it was paid: cash, a named card or account, or a move between accounts.

   If the date or the amount is unclear, ask. Do not guess an amount. A receipt total includes tax and tip as paid.
2. **Find the account.** Call `fin.ledger.accounts`. Match what the member said ("the Visa", "cash", "chequing") to one account by kind, label and last 4 characters.
   - More than one account fits, or none: ask the member which one. Never pick the likely one.
   - The account is not listed: the household may have it but this connection cannot see it. Ask the member to add it in the Balnexa app (Settings → **AI connections** → **Add accounts**). Cash needs its own account (kind cash); if the household has none, the member creates one (menu **2. Accounts, currencies and balances** → **Set up accounts**), then adds it the same way.
3. **Check the date against the account's opening.** Call `fin.balances.as_of` for the account on the transaction date. `BEFORE_OPENING` means the account starts later in Balnexa: tell the member, and do not submit. For a transfer, check both accounts.
4. **Check that the money is not already in Balnexa.**
   - Call `fin.statements.chain` for the account. If the date falls inside the period of a statement that is entered, pending or posted, **do not submit** (Balnexa would hold the draft with V-14, and refuses such a direct posting): that statement holds every transaction of its period. Call `fin.reports.f2` for a few days around the date, show the member the entry that is there, and stop. If it is missing from a posted statement, the statement or its entry is wrong, which is a question for the member, not a new entry.
   - Otherwise call `fin.reports.f2` for the account from 7 days before to 7 days after the date. An entry with the same amount and direction may be the same money already entered by hand or by a draft. Ask the member before you submit another one.
   - An account that gets statements (a bank account or a card) may take an entry dated after its last statement. When that statement comes, `balnexa-statement-intake` links its line to your entry (`matches_journal_id`) instead of posting it again. Tell the member so.
5. **Classify.**
   - **Spending** (a purchase, a bill): `fin.draft.create_transaction` with `economic_type` `consumption_expense`, a negative `amount` (money out of the account), and `counter_ledger_account_id` the category. The sign is the same for a card: a purchase is money out of the card account.
   - **Income** (salary, a gift received): `economic_type` `income`, positive `amount`, an income category. **Interest received**: `interest_income`.
   - **A refund from a merchant**: `refund`, positive `amount`, the category of the original purchase.
   - **A bank or card fee**: `fee`, negative `amount`, the fees category. **Interest charged**: `interest_expense`.
   - **A move between two household accounts** (an ATM withdrawal into the cash wallet, a transfer to savings, a card payment from chequing): `fin.draft.create_transfer` with `from_account_currency_id`, `to_account_currency_id` and the **positive** amount moved. Use `economic_type` `card_repayment` when the money pays a card, otherwise `internal_transfer`. Both accounts must be visible to you and in the same currency.
   - **Subscriptions.** Music and video streaming (for example Netflix, Spotify, Disney+, YouTube Premium) → **Bills & Utilities › TV & Streaming**. Software, apps, cloud storage, news and memberships → **Entertainment › Subscriptions**. An R0 entry of the household may replace this rule.
   - Pick the most specific category that fits (a subcategory before its parent). If two fit equally, or none does, ask the member. Use "Other Expense" or "Other Income" only when the member agrees.
6. **Submit once.**
   - `transaction_date` as on the receipt; `description`: the merchant or purpose as written, short, with no account or card numbers.
   - `idempotency_key`: your own key for this one entry, 8 to 80 characters, made of letters, the date and dashes only, for example `entry-2027-03-05-lunch-cafe`. Reuse the same key if you retry the same entry; a new key makes a new draft. Put no other numbers in it.
   - Read the answer: `plan_id`, `validation_result` and `hold_reasons`. An empty `hold_reasons` means the draft is ready for approval.
7. **Report the checks** in plain words:

   | Check | Meaning | What you do |
   |---|---|---|
   | V-01 `HOLD:IDENTITY` | The account is not active, or its institution is not eligible | Tell the member; do not resubmit |
   | V-02 `HOLD:CURRENCY` | The category or the other account is in another currency | Choose a category or account in the account's currency, then `fin.draft.revise` |
   | V-07 `HOLD:ECONOMIC_TYPE (…)` | The type does not fit the accounts (for example spending booked against an income category) | Check step 5, then `fin.draft.revise` |
   | V-08 `HOLD:TRANSFER_PAIR` | A transfer lacks one of its two sides | Use `fin.draft.create_transfer` with both accounts |
   | V-14 `HOLD:COVERED (seq N date in statement from..to)` | The date lies inside a statement already in Balnexa (entered, pending or posted) for an account the entry touches; that statement holds the transaction | Withdraw the draft (`fin.draft.withdraw`) and show the member the statement's entry (step 4) |
   | V-12 `HOLD:BEFORE_OPENING (…)` | The date is before an account's opening in Balnexa | Tell the member (step 3); withdraw the draft unless they move the opening date earlier in the app (menu **2. Accounts, currencies and balances** → **Set starting balance**) |

   If a call is refused (for example `NOT_AVAILABLE` or `VALIDATION_FAILED`), say so in the member's words and do not try other accounts or types to get it through.
8. **Hand over.** Tell the member the draft is ready to approve in the Balnexa app (**Review**), with the date, the account (label and last 4 characters), the amount as entered, the category or the other account, and any finding. Use `fin.draft.get_for_confirmation` if they want the exact content.

   **States.** Report a draft's state only as `fin.draft.get_for_confirmation` returns it, using `state_meaning`:

   | `state` | Meaning |
   |---|---|
   | `frozen` | Not posted; waiting for a member's approval in the app (or on hold: see `hold_reasons`) |
   | `approved`, `executing`, `sealed` | Approved; posting pending, not yet in balances. Do not ask for approval again |
   | `activated` | Approved and posted (`posted` true, `posted_ledger_version`); nothing left to approve |
   | `superseded` | Replaced by a newer version (`superseded_by`); read that one |
   | `stale` | Not posted: the ledger changed after approval; a member must approve the current version again |
   | `void` | Withdrawn; never posted |

   To correct your own draft before approval, use `fin.draft.revise` (same `plan_id`, the whole corrected transaction); to drop it, `fin.draft.withdraw`. Never correct a posted entry with a new one: a posted entry is corrected by a member in the app.
9. **Keep the receipt.** A receipt or photo the member gave you stays where they put it. Filing it in `30-Processed` and the index is `balnexa-filing` (W5); until that skill exists, tell the member where the original is and the draft it belongs to.

## Problems you find

When something in Balnexa does not work as this skill or the tool descriptions say (a tool result that is wrong or unclear, a step that does not fit the input, a screen that misleads the member), append one row to the household's Issue-Log as the entry file says (§8, `BALNEXA-ISSUE-LOG`), then carry on. Do not work around a problem silently, and do not record the member's personal data beyond what the entry file allows.

## Output to the member

A short summary in the member's language:
- what you entered: date, account (label and last 4 characters), amount, category or other account;
- the check results;
- what they need to do (approve in the app, or answer your question).
