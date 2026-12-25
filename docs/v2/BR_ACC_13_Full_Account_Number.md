<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# BR-ACC-13: the full account number, implementation note

BR V2.5 §15. Decided by the Owner on 2026-12-23, wording confirmed on 2026-12-24. Migration 9150; no existing function is replaced.
Status: Implemented, Builder-tested. Not independently verified, not merged, not deployed. Until a release with 9150 is in production, the last four characters are the only form of an account number that may be recorded.

## What it does

1. The Owner's AI reads the number from the statement and calls `fin.account.submit_number` once, for an account or for the account proposal it has just made. It is told the last four, nothing else.
2. The number waits on **Review** (Home says so). The Owner opens it, compares it with the statement and stores or discards it. The server refuses an approval before the number was opened.
3. The account screen shows the last four and a button. The button shows the whole number for one minute. A replaced number stays in the account's history and is opened the same way.

Only the Owner sees and stores numbers, also for the accounts of family members. Kinds: `bank_deposit`, `investment`, `loan_payable`, `loan_receivable`.

## Where the number is, and how it is kept out of everything else

It is stored in `bnx.account_number_value(number_id, number)`. A submitted number waits in the same protected table, marked `proposed`, because the Owner has to see it to compare it. It becomes the account's number only by the approval; a discarded or superseded submission is deleted from the table at once. Five functions name this table; one of them, `cmd_reveal_account_number`, returns it. `bnx.account_number` holds the state, the dates and the last four, and is what lists read.

| Place | How the number is kept out | Test that fails otherwise |
|---|---|---|
| Server log of PostgreSQL | Commands arrive as parameters, which the server does not print. The table has no check constraint, because PostgreSQL prints the row of a failed check. No refusal quotes a value | S44 `nowhere_else`: message, detail, hint and context of seven refusals and of a fault while the row is written |
| Log of the Gateway | It logs codes, never a request | S44 PWA: the log of a submission during which the database is lost |
| Free text | The number has one field. Any other field in the command is refused, a number in the idempotency key too. Notes keep their own check (9089) | S44 `refused`: another field, the number as id, in the key, in the date |
| Extracted records, exports, reports, saved reports, federation | None of their functions names the table | S44 `closed` (which functions name it), `nowhere_else` (every read, as Owner and member, in the app and through an AI, and every table) |
| AI results | The tool answers `number_id`, `state`, `last4`. The answer is the same when the number is known already, so it cannot be found out by asking. Opening, deciding and listing are refused to every AI connection | S44 `refused`, `lifecycle`; S44 PWA over MCP |
| Audit trail | The record holds the command, the account and the submission. Its digest is made from the command without the number: with the last four known, a digest of so few digits gives the number away | S44 `nowhere_else`: subject, fields and digest |
| Receipts (idempotency) | The same command without the number. Repeating a key with another number is compared with the stored value and refused. Opening keeps no receipt | S44 `nowhere_else`, `refused`, `mutation` |
| Offline store and the page | Answers of commands are never kept. The page holds the number only while it is shown: until the button, one minute, another screen, or the app in the background. Without a connection there is no button | S44 PWA: IndexedDB, caches, local and session storage, address, cookies |
| Repository | Made-up numbers; a SIN and a card number are built by the test while it runs | history scan of the CI |

`mutation` changes the program so that the number reaches a receipt and the audit trail, and the same searches find it.

The encrypted backup holds the table. S44 `backup` runs the backup job, searches what lies in Drive and in the job's log, restores into a new database and opens the numbers there. A clean start empties both tables.

## Refusals

| Code | Meaning |
|---|---|
| `ACCOUNT_REFERENCE_DIFFERS` | The last four are not those the account is registered with |
| `ACCOUNT_REFERENCE_MISSING` | The account has no registered last four to compare with |
| `ACCOUNT_KIND_LAST4_ONLY` | A credit card, wallet, cash or other account |
| `SIN_CANDIDATE`, `PAN_CANDIDATE` | The number could be a SIN or a payment card number |
| `NUMBER_NOT_OPENED` | Approval before the number was opened |
| `PROPOSAL_NOT_OPEN` | The submission was decided, or a newer one took its place |

## Known limits

1. A bank account number that happens to pass the check of a SIN (nine digits) or of a card number (13 to 19 digits) is refused, and the account keeps its last four. The rule forbids both in the field and Balnexa cannot tell them apart.
2. An operator who switches on full statement logging with parameters in PostgreSQL would have the number in that log, like every other value. The release does not switch it on.
3. The number is not encrypted a second time inside the database. The database administrator can read it, as every other field.
4. The number is entered by the AI only, as decided. The app offers no field to type it.
5. After a new last four is recorded for an account, the stored number is listed among the earlier ones until the new number is approved.
6. The restore of an account created with its last four needs 9100 (PR #110). The backup test records the last four as a separate reference, because this branch does not contain 9100.

## Tests

| Leaf | Variants |
|---|---|
| AT-BR-S44 | `lifecycle` (oracle `br-oracle/1.39`, fixture `S44_account_number.json`), `refused`, `new_account`, `nowhere_else`, `closed`, `mutation`, `backup` |
| AT-BR-S44 PWA | the AI over MCP, Review, the account screen; both languages, 390 px, 200 % text, axe |
| AT-BR-S42 | the four functions are classified `owner_only` and refuse every member |

A real iPhone and a real AI host: NOT_TESTED.
