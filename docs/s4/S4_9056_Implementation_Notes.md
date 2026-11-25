# S4 9056 — Findings of the live reviewer test: implementation notes

`DRAFT — AI-generated` (Claude). Authoritative once the Owner confirms it.

| Field | Value |
|---|---|
| Migration | `db/migrations/9056_s4_review_findings.sql` (expand-only) |
| Release | V1.0-R19 (schema range 9055–9056) |
| Authority | Compressed test plan (Owner 2026-11-24 "继续把测试做完，但要压缩和合并测试"); G1/G3 (Owner 2026-11-24 07:02) |
| Source | Live review by ChatGPT on the test instance, 2026-11-24 20:28 (review note "2026-11-24 审核记录 卡7712" in `90-Review-exchange`; reviews `cb14b812`, `c0e97257`, `869f3e1d`) |
| Tests | `tests/py/run_s4_core31.py` AT-REVF-01 |
| Skills | `balnexa-review` 0.2.1, `balnexa-statement-intake` 0.6.1, new `balnexa-filing` 0.1.0 (all candidates) |

## What changes

1. **`sys.whoami` names the instance** (ISS-20261124-028). It also returns `project_id` (from `bnx.instance_identity`) and `data_class` (`synthetic`, `owner_test` or `real`). The reviewer could not tell from Balnexa itself which instance it was connected to; it relied on the entry file.
2. **`fin.draft.list` orders transactions by date** (ISS-20261124-029). A transaction draft sorts by its earliest `transaction_date`, not by the day it was created, so "oldest period first" holds when statements and single transactions wait together.
3. **`reviewable_by_me` is described** (ISS-20261124-030, catalog only). It is the member's line review in the app and is always false for an AI connection; the reviewer AI read it as its own right. The tool description and the field description now say so. The field itself is unchanged.
4. **Skill `balnexa-review` 0.2.1** (ISS-20261124-031):
   - a wrong amount or classification in a draft waiting for approval is `HIGH` (approving would post it); 0.2.0 said "posted or reported", so the deliberate error in the April test statement was graded `MEDIUM`;
   - a missing original (synthetic data, no `source_file_id`, or not readable under the entry file) is one `INFO` finding, never `MEDIUM`; with 0.2.0 no synthetic draft could reach `PASS`;
   - `reviewable_by_me` and `approvable_by_me` do not limit the reviewer;
   - step 2 compares `project_id` and `data_class` from `sys_whoami` with the entry file.
5. **Skill `balnexa-statement-intake` 0.6.1** (document review DOC-02, DOC-04, DOC-05 by ChatGPT): ask when more than one account matches; a gap with equal balances does not prove there was no activity; a draft on hold is never called ready to approve.
6. **New skill `balnexa-filing` 0.1.0 (W5).** Copies a posted document's original into `30-Processed` under the standard name, writes the document index row, and verifies the copy; never touches `20-Inbox`.

## Not changed (reviewed and rejected)

- DOC-01 (check data processing is open before reading the inbox): the entry file §2 governs, and every skill reads the entry file first.
- DOC-03 (show a new account proposal in full): the member approves the proposal in the app, which shows it in full.
- DOC-06: the reviewer's own wording problem (a two-verdict prompt), not a skill defect; the skill already has four verdicts.

## Limits

- **L-9056-1.** `balnexa-filing` 0.1.0 is not live-tested: the test instance has no originals in the household's folders. It is tested on the first real statement filed in production, with the Owner watching.
- **L-9056-2.** The batch-approval path with a reviewer `PASS` is covered by AT-BATCH-01 and AT-BATCH-UI-01 but not yet live: in the live test every verdict was `PASS_WITH_FINDINGS`, as the 0.2.0 rules forced. The batch screen correctly offered none of them.
