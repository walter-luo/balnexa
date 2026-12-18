<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# WP4 (part 1): source-row identity and receipts (BR-IN-5, BR-ACC-5)

Branch `v2/draft05-impl`, requirements commit `42fc0cb` (BR V2.0 Draft-05). Synthetic data only.

## AT-BR-S21 source-row identity (no migration)

Existing behaviour already meets the leaf. The test proves it.

- A statement row is identified by `bnx.statement_fingerprint` (9043). With a supported row id (`bank_ref`), the identity is the account, date, amount and row id. Without one, it is the account, date, amount, normalized description and the occurrence among identical rows of the same file.
- If the same file is sent again, or the same identified rows are re-exported with reformatted descriptions, the draft is held as `DUPLICATE` and `COVERAGE` (V-03, V-05). The Owner's approval is refused with `PLAN_HELD`, and no movement is added.
- Two distinct row ids on one day for the same amount give two fingerprints, and both rows post.
- An overlapping file without row ids that repeats a recorded row is ambiguous, so it is held for review. All of its rows stay in the draft, and nothing is posted automatically.
- Oracle: `br_oracle.intake` (1.5). Fixture: `S21_identity.json`.

**Open item, for review:** the member cannot yet accept only the new rows of an overlapping file. The G3 line review (9046) keeps every row of the statement. Partial acceptance of an overlapping or re-cut file belongs with S08 (statement boundaries, gaps and overlaps), so it is left there.

## AT-BR-S06 receipts and statement rows (migration 9065)

New: `bnx.receipt_fact` and its append-only history `bnx.receipt_event`, `cmd_record_receipt` and `cmd_match_receipt` (tier 2, app only), and `q_receipts` (finance.read, consent subset).

A receipt is an original source fact: its purchase date, amount and currency as printed, the member's category, a note and the SHA-256 of the photo (only the hash, never the photo). It never changes a statement row. The rules are applied in this order:

| Situation | Result |
|---|---|
| Receipt currency differs from the account currency | held `CURRENCY` |
| Exactly one posted statement row of the account with the same amount, posted 0 to 7 days after the purchase, with no receipt yet | `linked` to that row's journal; no second debit, and the journal's category is unchanged |
| Two or more such rows | held `AMBIGUOUS` |
| A row inside the window with another amount (41 against 40) | held `AMOUNT` |
| A row with the same amount after the window | held `DATE_WINDOW` |
| A live statement draft covers the day but is not posted yet | `waiting`; `match_receipt` joins the row once the statement is posted |
| A posted statement covers the day and has no such row | held `NOT_ON_STATEMENT` |
| Otherwise | `posted` as a hand entry dated on the purchase; the statement line later names it (`matches_journal_id`, 9049), which adds the bank posting date |

Both dates are kept. A receipt posted first keeps the purchase date as its transaction date, and the statement row adds the posting date (`statement_posting_date` in `q_receipts`). A receipt joined to a posted row keeps its own purchase date on the receipt fact, and the journal keeps the statement's date.

The 7-day window is the one 9049 uses for matched hand entries. BR calls it "configured"; it is a constant until the design adds a household setting.

The test covers the receipt-first, statement-first (posted) and draft-pending orders, plus the three holds. Each account counts one movement per purchase, and balances come from F1/RP-01. Oracle: `br_oracle.receipts` (1.6). Fixture: `S06_receipts.json`.

## AT-BR-S22 allocations (9065, continued)

The leaf uses three separate fixtures. Every movement arrives as a statement line, submitted by an AI host and approved by the Owner.

- **Split and refund** (`S22_split_refund.json`): a 100 purchase is split 60 Groceries and 40 Household on one journal (typed lines). A refund of 10 is booked against Groceries, which leaves 50 and 40 (F3). A split marked `needs_review` holds its statement in `REVIEW_QUEUE`, and approval is refused, so an unverified split stays pending.
- **Mortgage** (`S22_mortgage.json`): a 100 payment is one `loan_principal_repayment` journal. It records principal 80 against the loan, interest 15 as an expense, a fee of 5 (Bank fees), and the bank side of -100. The loan goes from 10000 owed to 9920.
- **Aggregated settlement** (`S22_aggregate.json`): receipts of 10, 20 and 30 against one settled statement row of 60. `reserve_allocation` requires two or more open receipts whose total equals the row exactly, so a settled leg can have no residual. `link_allocation` and `release_allocation` decide a reservation. `bnx.allocation_event` keeps the ordered history per row and refuses any other transition. The fixture runs: a refused reservation (10 + 20 is not 60), then reserve, release, reserve, link, and finally a refused second link.
- **Source facts are immutable:** receipt facts are write-once (trigger `WRITE_ONCE`), and statement rows are append-only (`APPEND_ONLY`). Both are proven by refused updates.
- Oracle: `br_oracle` 1.7 (`split_purchase`, `mortgage_payment`, `aggregate_settlement`, `allocations`).

**Limit:** a statement line that pays several hand entries that were already posted is not covered. `matches_journal_id` remains one to one, and the aggregate path works from receipts.

## PWA

The new app commands and reports are in the closed menu, with `en` and `zh-Hans` labels: items 2, 3 and 6. AT-MENU-01/02 requires every PWA catalog entry to be in the menu.

## Not in this part

S08 onboarding at scale and INT-9 are still open (the S24 statement variants ran on 2026-12-16, see `WP3_Unresolved_Funds.md`; INT-4 batch confirmation is in `WP4_Batch_Confirmation.md`, 9066). S08 is held until BR V2.1 is approved (Owner decision D10). The Drive and provider parts of S08 and INT-9 will be recorded as NOT_TESTED provider gates.
