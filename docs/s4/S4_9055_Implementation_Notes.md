# S4 9055 — Reviewer verdicts and batch approval: implementation notes

`DRAFT — AI-generated` (Claude). Authoritative once the Owner confirms it.

| Field | Value |
|---|---|
| Migration | `db/migrations/9055_s4_review_verdicts_batch_approval.sql` (expand-only) |
| Release | V1.0-R17 (schema range 9054–9055) |
| Authority | G5 (Owner 2026-11-24 07:02, `docs/s4/OWNER_DECISIONS_2026-11-24.md`): batch approval of the drafts a reviewer passed; roadmap #7 |
| Tests | `tests/py/run_s4_core31.py` AT-BATCH-01; `tests/pwa/pwa.test.mjs` AT-BATCH-UI-01 |
| Skill | `balnexa-review` 0.2.0 (records the verdict) |

## What changes

1. **New scope `review.write`.** It lets a reviewer AI record its verdict on a draft.
   - It cannot be combined with `finance.draft`, so the AI that drafts never reviews.
   - It needs an account subset, like the finance scopes.
   - Changed: the `ai_connection` scope constraint, `bnx.cmd_approve_ai_connection` (lines marked `-- 9055`), the Worker's `SCOPES` and `CONSENTABLE`, the consent screen.
   - The consent screen does not tick `review.write` by default, and it refuses `review.write` together with `finance.draft`.
2. **`bnx.plan_review`** (append-only): one verdict on one version (`plan_hash`) of one draft. It records:
   - the verdict: `PASS`, `PASS_WITH_FINDINGS`, `FAIL` or `NOT_REVIEWABLE`;
   - the finding counts by severity;
   - the https link of the review note;
   - the connection and the member.
3. **`fin.review.record`** (`bnx.cmd_review_record`, MCP, `review.write`). It records a verdict only:
   - from an AI connection (refused in the app);
   - from a connection without `finance.draft`;
   - on a draft that connection did not prepare;
   - on a draft of its accounts, waiting for approval, and in its current version.

   It also refuses:
   - a `PASS` with a finding above `info`;
   - a `FAIL` without a `high` finding;
   - a link that is not https.

   It approves nothing.
4. **`fin.draft.list`** (`bnx.q_account_drafts`, `finance.read`, read-only): the drafts of one account-currency waiting for approval, oldest period first. For each draft it gives:
   - its kind, statement period, printed balances, line count, holds and `plan_hash`;
   - its latest verdict and whether that verdict is for the current version;
   - in the app only, `batch_eligible`: no hold, validated, the member can post, and a current verdict `PASS`.
5. **App: "Approve several drafts"** (menu 4 and the Review screen, route `#/batch`). The member chooses an account and sees the list. Drafts that are batch-eligible are ticked; the others cannot be ticked. One button approves the ticked drafts one by one, oldest first, through `approve_plan`, with the hash and digest the list showed. The database checks every draft as on its own screen, and each draft's result is shown on its row. C-04 is unchanged: the member approves, in the app.

## Decisions

| Id | Decision | Reason |
|---|---|---|
| D-9055-1 `DELEGATED_DECISION` | The verdict is stored in Balnexa through a new scope `review.write`, not read from the Google Doc | The app can then show it and gate the batch on it; a document's text is not evidence (B1) |
| D-9055-2 `DELEGATED_DECISION` | `review.write` excludes `finance.draft` (at consent and again at recording), and the connection that prepared a draft cannot record a verdict on it | The review stays independent of the work |
| D-9055-3 `DELEGATED_DECISION` | A verdict belongs to one `plan_hash`; a new version (for example after the member's line review) has no verdict until the reviewer records one | The verdict must be about what the member approves |
| D-9055-4 `DELEGATED_DECISION` | Batch approval is the app calling `approve_plan` once per draft, not a new database command | Every check of a single approval applies unchanged; nothing new to secure |

## Limits

| Id | Limit |
|---|---|
| L-9055-1 | `fin.review.record` appears in the app's menu, as every catalog entry must, but the database refuses it from the app (`FORBIDDEN_CHANNEL`): only a reviewer AI records a verdict |
| L-9055-2 | An existing reviewer connection gets `review.write` only by connecting again and ticking it on the consent screen |
| L-9055-4 | Fixed in V1.0-R18 (ISS-20261124-027): until then the `WWW-Authenticate` scope hint did not name `review.write`, and ChatGPT, which requests exactly the hinted scopes, could not be granted it |
| L-9055-3 | Only drafts are verdict-gated. Reports, reconciliation explanations and skills are reviewed in notes only |
