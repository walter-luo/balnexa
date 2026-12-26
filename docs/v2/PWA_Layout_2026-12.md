<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# PWA layout, menu and styles of December 2026

Status: Implemented. The test results are in the pull request. A real iPhone is NOT_TESTED.

The Owner looked at the screens on 2026-12-25 and asked for a more professional and less cluttered layout, a fuller main menu with fewer
second-level menus, more account and transaction data, four styles, and an install icon with the name Balnexa. A clickable sample was
made first and approved the same day. No migration: every figure comes from queries that exist at schema 9094.

## Owner decisions

| Date | Decision |
|---|---|
| 2026-12-25 | Four styles: classical gallery (default), temple blue, engraving brown, autumn town. The plain dark green style is dropped |
| 2026-12-25 | Install icon: the scale under a roof. Name: Balnexa in both languages |
| 2026-12-25 | Layout and menu as in the sample |
| 2026-12-24 | The AI button opens a conversation on the website of the AI host; Claude is the default, ChatGPT can be chosen. No chat window in the page |
| 2026-12-24 | The year is chosen first; a reminder three days before a payment is due; colours instead of struck-through text; one file per line |

## The frame

- Wide screens: the main menu stands at the left with all 13 entries on one level; header with style, language, text size and "Work with AI".
- Phones (820 px and less): Home, Accounts, Transactions, Review and Menu at the bottom. Menu opens a sheet with every entry and what it holds.
- Every screen begins with a band: title, key figures, the picture of the style. Below it stands the year with its twelve months; each month
  has a bar for income and one for spending. One tap chooses the month, one more returns to the whole year.
- Lists are tables with thin rules instead of cards. On a phone the less important columns move under the name.
- The window never moves. Only `#page` scrolls; no element is `fixed` or `sticky`.
- All sizes are in `rem`, so the text size of 100 % to 200 % scales the whole page. From 150 % the page takes the `html.big` rules.

## Main menu

| Entry | Holds |
|---|---|
| Home | net worth, net worth at current values, assets, liabilities, income and spending; what waits; accounts; latest transactions; what is due; spending by category; credit cards; statement coverage |
| Accounts | every account by kind with holders, latest transaction, number of transactions, state of the statements and balance. One account: identity, statements with their checks, balances seen, transactions with the running balance |
| Transactions | the period by day, with filters by kind, account and words; a calendar |
| New entry, Review | as before |
| Bills | recurring and due items, what they add up to by currency, "Do not remind again" kept on the device |
| Property and loans | loans (RP-12) and other assets; the property and loan module takes this place |
| Investments | holdings (RP-10), movements of the accounts (RP-11), balances |
| Files | statements by account and month; the processed statements, one per line; receipts |
| Reports | all reports by topic |
| Tax | income, slips and documents of a person and year (RP-16 to RP-18) |
| Family and AI | persons with their number of accounts, AI connections; the family module takes this place |
| Settings | style, text size, language, AI host, and the page with every single function |

## Rules kept

- Figures are the strings of the server. Sums made on the page are exact decimals of amounts the server returned; currencies are never added together.
- An account without an opening balance has no balance: the page shows a dash, never 0.00, and the account is not in the sum of its kind.
- The transaction query returns 500 rows at most. A longer period is read by month, and a month that is still too long by halves. When one single
  day alone has 500 or more, no count, sum or running balance is shown for the list.
- A running balance is shown only when it meets the ledger's own balance before the first transaction.
- Shares of an account are shown as recorded and never assumed (BR-ACC-10).
- Account numbers show the last four characters (BR-0.7, BR-ACC-2).
- The text for the AI names the person who asks (an AI connected as somebody else stops, BR-MEM-7), the screen and the period. It holds no account, no amount and no other name, and the link carries nothing. Balnexa calls no AI (AT-NOAI-00).
- The browser tab and the history show the name of the screen, never that of an account.

## Reading data

Home is drawn part by part. A slow part says that it is loading and does not hold the others; a part that failed says so and can be read again
alone. A screen sends at most four readings at a time. An answer for a screen that was left is dropped, and readings of a screen that was left do not
hold back the screen that is open (`live` in `js/shell.js`).

## Loans and current values on Home

- `q_upcoming.loan_items` adds three kinds of line to "Coming due" on Home and a table of its own on Bills: the next payment, due dates without a recorded payment, and the end of a term. Each leads to the loan.
- The due dates of one loan without a record are one line with their number and no amount. They may be paid, so the app never calls them overdue and the reminder bar does not announce them.
- The reminder bar announces a loan payment three days before its day. "Do not remind again" works as for a bill, on this device only.
- "Recurring charges due in 30 days" on Bills adds up recurring charges only. A mortgage payment can also be a recurring charge of the paying account, and the two must not be added.
- "Net worth at current values" is `net_at_valuation` of RP-01: book value plus the difference of investments and confirmed property values. It is shown for a currency only when it differs from the book value and no value is missing.

## Code

| File | Holds |
|---|---|
| `js/shell.js` | frame, menu, period, header, sheet, styles, the hand-over to the AI, reading data |
| `js/parts.js` | tables, bars, key figures, sections that load by themselves |
| `js/screens.js` | the screens of the menu |
| `js/main.js` | entry forms, review, settings and the generic task screens |
| `js/modules.js` | the list of modules |
| `app.css` | layout, then one block of tokens for each style, then the pictures, then the rules for narrow screens |

A module is one file that calls `register({ id, routes, under, show, sub, badge })` and so takes its entry of the menu. It adds one import line to
`js/modules.js` and one line to the shell list of `sw.js`; `main.js`, `app.css` and `index.html` stay as they are.

## Tests

AT-BR-PIC, AT-BR-READ, AT-BR-HOME, AT-BR-UI, AT-UI-01, AT-UI-03, AT-A11Y and AT-NOAI-02 (tests/pwa). PWA_Pictures_and_Details.md names what the first
three check.
