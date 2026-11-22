# S4 9048 — draft state meaning and approval banner: implementation notes

`AI-generated` (Claude). Confirmed by the Owner 2026-11-21 21:01 (America/Toronto), OD-DEL-1: its (D-9048-1..3) `DELEGATED_DECISION` rows are Owner decisions.

| Field | Value |
|---|---|
| Migration | `db/migrations/9048_s4_draft_state_meaning.sql` |
| Authority | OD-LIVE-4 (`OWNER_DECISIONS_2026-11-16.md`, 2026-11-21 14:53); AI-host rules TR-01, TR-11, TR-13 |
| Release | V1.0-R09 (Worker range 9047–9048) |
| Tests | `tests/py/run_s4_core24.py` (AT-STATE-01); blackbox AT-CONF-04 (withdrawn draft: no link); PWA AT-NOAI-04 (AT-APPROVE-UI-01 banner) |

## Finding

| ID | Finding | Fix |
|---|---|---|
| F-LIVE-10 | Fourth live run: a fresh Claude conversation read the December plan `e3239518` (state `activated`, posted at ledger version 18) as "not yet approved" and offered the approval link again. The tool returned `state` alone, and the Worker appended "Not posted. Review and approve this exact version …" to every `draft_confirm` result, including posted ones; the card showed "Draft — not posted" for every state | The database states what the state means; the Worker and the card offer the link only while the version waits for approval |

## What changes

1. **`fin.draft.get_for_confirmation`** (MODIFY `q_draft_get_for_confirmation`, body of 9046): adds `approved_at`, `posted` (state `activated`), `posted_ledger_version` and `posted_at` (from the plan's posting batch), `superseded_by` (the newest version that names this one in `supersedes_plan_id`), `awaiting_approval` (state `frozen`) and `state_meaning` (one English sentence per state). The curated output schema lists them; `posted`, `awaiting_approval` and `state_meaning` are required.
2. **MCP text fallback** (`apps/worker/src/mcp.js`): the sealed approval link only for `frozen` (or a result without a state, such as a new draft); otherwise `State <state>: <state_meaning>`.
3. **Card** (`apps/worker/src/card.js`): the heading follows the state (Draft — not posted / Approved — posting pending / Posted / Not posted — no approval needed); Confirm only while waiting; the Open link stays.
4. **PWA draft screen**: Approve becomes a banner (`#cf-banner`): "Approved … UTC — posting…", then, polled every 2 s for up to a minute, "Approved and posted (ledger version N)". A draft that no longer waits shows its banner instead of the Approve button; the seal notices are shown only while waiting; Withdraw only in `frozen`, `stale`, `suspended`. The status line "Approved. It will be posted shortly." stays.
5. **Skill** `balnexa-statement-intake` 0.3.3: a state table, "never ask to approve a draft whose `awaiting_approval` is false", and "a period already entered: report its state, do not submit".

## Decisions taken here

| ID | Decision | Reason |
|---|---|---|
| D-9048-1 `DELEGATED_DECISION` | `state_meaning` is English, like other tool texts; the host translates | One wording in the database; the PWA has its own Chinese strings |
| D-9048-2 `DELEGATED_DECISION` | The posting's ledger version comes from `posting_batch.activated_version` | Plan postings carry no ledger version per journal entry until activation |
| D-9048-3 `DELEGATED_DECISION` | The PWA follows the plan by polling (2 s, at most 30 times) and stops when the member leaves the screen | No push channel exists; the dispatcher posts within seconds |

## Live result of the fourth run (for the record)

January 2027 synthetic card statement: one draft (`24a570c2`, all checks ok), payment −143.68 posted as `card_repayment` from Test chequing, approved 19:48:42 UTC, activated 19:48:53 UTC at ledger version 19; card −104.29 and Test chequing 2774.22 at 2027-01-31. Whether the conversation called `fin.draft.check_statement` is not recorded in the database (the check stores nothing).
