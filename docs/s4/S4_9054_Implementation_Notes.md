# S4 9054 — The reviewer AI reads drafts: implementation notes

`DRAFT — AI-generated` (Claude). Authoritative once the Owner confirms it.

| Field | Value |
|---|---|
| Migration | `db/migrations/9054_s4_reviewer_reads_drafts.sql` (expand-only) |
| Release | V1.0-R16 (schema range 9053–9054) |
| Issue | ISS-20261124-026 (DOC): the entry file §6 says the reviewer AI reads drafts, but reading a draft needed `finance.draft` |
| Authority | Roadmap #7. Owner 2026-11-24 06:06: "A" (let `finance.read` read drafts) |
| Tests | `tests/py/run_s4_core30.py` AT-REVW-01 (fails without 9054, passes with it) |

## What changes

1. **`bnx.q_draft_get_for_confirmation`** (MODIFY of 9048). Two lines change:
   - The tier is 0 on every channel; it was 1 on MCP. So the catalog lists the tool as a read (`RC-READ`, `readOnlyHint` true).
   - An AI connection reads any draft of the account-currencies it was granted, whoever prepared it (another AI connection or a member in the app). Before, it read only drafts it had prepared itself. The account restriction is unchanged: `bnx.actor_visible_acs` limits an AI connection to its consented account-currencies.
   - `approvable_by_me` and `reviewable_by_me` stay false on the MCP channel. Approving stays in the app.
2. **`bnx.function_scope` row** `q_draft_get_for_confirmation`: scope `finance.read` (was `finance.draft`); legacy read true.
3. **Catalog** delta block (generated): `fin.draft.get_for_confirmation` with scopes `["finance.read"]`, tier 0, `RC-READ`. The description names the new reach.

## Decisions

| Id | Decision | Reason |
|---|---|---|
| D-9054-1 (Owner, 2026-11-24 06:06) | Reading a draft is a read: scope `finance.read` | The reviewer must see a draft before a member approves it. Afterwards, an error costs a correction |
| D-9054-2 (confirmed by the Owner 2026-11-24 07:02, G4) | An AI connection reads every draft of its consented accounts, whoever prepared it | Needed for the reviewer, which never prepares a draft. It also lets the runtime AI read a version a member made in the app, as `balnexa-statement-intake` step 8 already assumes. The data is of the same accounts the connection already reads after posting |

## Limits

| Id | Limit |
|---|---|
| L-9054-1 | A connection consented to `finance.draft` without `finance.read` can no longer read drafts (SCOPE_NOT_CONSENTED). Such a connection could not run any skill anyway (every skill reads accounts); the consent screen ticks `finance.read` by default |
| L-9054-2 | The reviewer still sees only the accounts the member granted to its connection |
