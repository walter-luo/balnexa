# S4 V1.0-R24 — account references from the label (migration 9060, PWA)

`DRAFT — AI-generated` (Claude). Not yet confirmed by the Owner.

| Field | Value |
|---|---|
| Release | V1.0-R24; schema range 9059–9060 |
| Issue | ISS-20261204-041 (LOW), found in the deploy check of R23 |
| Authority | Owner 2026-12-04 14:12 "确认 D-9059-1，skill已安装，继续完成所有工作"; G1/G3 |
| Tests | AT-R24-01 (core21), AT-SETUP-01 extended (PWA) |

## Defect

The household's brokerage account "TD Direct Investing ••••542A" was created in the app before R23. The app's account form had
no field for the masked number, so the account has no reference (`masked_display` and `reference_display` null); the last four
characters are in its label only. `fin.ledger.accounts` therefore shows `reference_display: null`, the statement-intake skill
cannot match the account's statements by reference, and `fin.account.propose_from_statement` does not report `ACCOUNT_EXISTS`
(it compares the reference), so an AI could propose the account a second time. No command changes an existing account's
reference.

## Change

| Part | Change |
|---|---|
| `bnx.label_last4(label)` | NEW: the four characters after `••••`, `****` or `...` when the label shows exactly one such reference and it passes `valid_account_last4` (9059); otherwise null |
| 9060 data | accounts with neither `masked_display` nor `reference_display` and a `label_last4` get `masked_display` = `reference_display` = `•••• XXXX` and `reference_kind` `masked_number`, the values `cmd_create_account` writes for a masked number. On production this is the 542A account only; the migration prints the count |
| PWA *Set up accounts* | optional field *Last 4 characters of the account number*: digits, or digits and letters (upper-cased), at least one digit; sent as `masked_display` `•••• XXXX` |

**D-9060-1 (delegated; confirmed by the Owner 2026-12-04 ~15:10).** The back-fill reads a reference from a label only for accounts that have
none, and only when the label shows exactly one masked reference; labels with two (for example a card with old numbers), none, or
a five-character run are left as they are. A wrong reference could only arise from a wrong label, which the member chose.

## Deployment (G3)

As R23: backup branch (Owner 2026-12-04: when the test project is full, delete its oldest backup branch without asking), Worker first (range 9059–9060), installer
re-run (applies 9060), runtime secrets. After the deploy, `fin.ledger.accounts` on production must show `•••• 542A` for the
brokerage account.
