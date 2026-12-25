# CLEAN-GROUP-01: an unpaired transfer does not enter the clean group

Status: Implemented and Builder-tested on synthetic data. Not merged, not deployed. Production runs V2.0-R03 (schema 9094).

Requirement: BR V2.1 BR-AI-1 (one decision approves the clean group), BR-IN-4 (a transfer between two household accounts is
one movement). Test: AT-BR-S08, variant `clean_group`. Migration: `9101_v2_clean_group_unpaired_transfer.sql`.

## 1. Defect

Found while past statements were entered. The clean group of a batch contained a statement with a transfer line that the other
account's statement does not show. The approval validates every draft again, found the line inside the other statement's period
(V-14, `COVERED`) and refused the whole group with `PLAN_HELD`. Nothing wrong was posted.

Three causes, all in what the lists show; the approval was right each time:

1. The lists showed the holds of each draft's last validation. A statement drafted first was validated before the other
   account's statement existed, so its hold was missing.
2. When one side of a transfer pair is held, the other side stayed in the group. The approval refuses one side alone
   (`PAIR_OUTSIDE_SET`).
3. The app's approval list (`q_approval_summary`) offered confirmed scanned statements in the group. The approval refuses them
   there (`OCR_NOT_IN_CLEAN_GROUP`); each is approved on its own.

## 2. Change

| Object | Change |
|---|---|
| `bnx.plan_holds_now(uuid)` | new: the stored holds and, for a draft that waits for approval, `COVERED` as V-14 would find it now |
| `bnx.intake_partner_missing(uuid[])` | new: the drafts of a group whose transfer partner is not in it, repeated until the rest is closed |
| `bnx.intake_summary` (9068) | replaced: shows the holds of now; a draft without its partner leaves the group with the hold `TRANSFER_PARTNER` |
| `bnx.q_approval_summary` (9066) | replaced: the same, and scanned statements are exceptions with the reason `ocr` |
| App texts | Chinese and English text for the holds `COVERED` and `TRANSFER_PARTNER` |

No approval rule changes: `cmd_approve_plan_set` and `cmd_approve_plan` are untouched and still check everything. No table,
stored row or catalog entry changes. Expand-only.

A later migration that replaces `bnx.intake_summary` or `bnx.q_approval_summary` must keep the lines marked `-- 9101`.

## 3. Limits

- Only V-14 is computed when the list is read. A duplicate or a balance break that another batch causes after the last
  validation is still found by the approval, which then refuses the group. `fin.draft.validate` on the draft updates the list.
- A stored `COVERED` stays until the draft is validated again, also when the other statement was withdrawn.
- The batch approval screen of one account approves draft by draft and reads the stored holds. A refused draft does not stop
  the others there.

## 4. Test

Two batches of synthetic statements over five accounts. January: two accounts each hold a transfer line that the other does not
show; two others share one transfer, and one of them holds a second one that a fifth account does not show. February: a transfer
whose other account is read only in the second batch, one whose other account is never read, and one scanned statement.

- After each batch both lists give the group and holds of the oracle (`br_oracle.clean_group`).
- A set that names a held draft, one side of a transfer, both sides with one held, or a scanned statement is refused with the
  code of its rule.
- The group is approved in one decision and activates; the scanned statement follows alone; balances and movements equal the
  oracle's.
- A new validation of every draft that is left finds the same `COVERED` holds that the lists showed before it.

On the code of V2.0-R03 the case fails with both lists wrong after both batches.
