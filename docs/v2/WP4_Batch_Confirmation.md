<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# WP4 batch confirmation (9066): AT-BR-INT-4

BR-AI-1 (batch confirmation, Q5), BR-INT-4 (approval binding, races, single-version activation); findings V4-06 and V4-02;
audits AUD-026, AUD-029, AUD-053. Work allowed by the HOLD note of `Draft05_Implementation_Plan.md` (Owner decision D10,
2026-12-16): INT-4 continues; S08 intake stays on hold.

## What the approver does

1. `q_approval_summary` (app only): the drafts waiting for approval, split into **clean** (validated, no hold, the approver
   can post) with totals per account-currency, and **exceptions** (each with its hold reasons). It returns the `plan_ids` of
   the clean set and its `set_hash`.
2. `cmd_approve_plan_set` (tier 2, app only; an AI host is refused with FORBIDDEN_CHANNEL): one decision approves the clean
   set. Every draft passes exactly the checks of a single approval (the body of `cmd_approve_plan` moved unchanged into
   `bnx.plan_approve`). A held draft refuses the whole set (PLAN_HELD).
3. Each exception is decided on its own: reviewed and approved with `cmd_approve_plan`, or rejected with `cmd_withdraw_plan`.

A 12-statement batch with 2 exceptions is therefore 1 + 2 = 3 decisions (BR-AI-1 acceptance).

## Binding

`set_hash = SHA-256(approver member id | sorted "plan_id:plan_hash:scope_digest")`. `plan_hash` already covers the items,
the date range and the evidence file ids, so the set is bound to the approver, the payload, the evidence and the scope. A hash
computed for another approver or for other versions is refused (PLAN_DIGEST_MISMATCH).

After approval:

| Change | Effect |
|---|---|
| The AI host tries to replace an approved statement (corrected file) | Refused, PLAN_NOT_REVISABLE; the set is unchanged |
| The AI host withdraws an approved draft, or any draft of the set is superseded, withdrawn or made stale | Trigger on `posting_plan`: the set becomes **invalidated**; nothing of it is visible; drafts that are already sealed wait (`awaiting_approval`) and are approved again in a new set together with the corrected draft |
| A direct entry inside a waiting statement's period | Refused, COVERED_BY_STATEMENT (existing rule) |
| The account's opening is revised (Owner, tier 3), before or after sealing, including while an activation waits on the ledger lock | Activation fails closed: the set is invalidated and its drafts become **stale**; nothing is visible |
| The approver loses `can_post` | The set is **suspended** and every live draft in it is suspended |

## Activation

`wrk_activate_plan` never activates a draft of a set alone. `bnx.plan_set_activate` returns `set_pending` until every draft
is sealed, re-checks the binding, the approver's authority and the scope since the approval version, and then activates all
drafts at **one** ledger version (one `next_version`). Retrying the activation or the worker item returns `activated` and
writes nothing; replaying the approval with the same idempotency key returns the same set; a second approval is refused.

`posting_batch.activated_version` is no longer unique: the batches of one set share their version. Visibility already
follows the batch event (`bnx.visible_at`).

The Worker (`apps/worker/src/dispatch.js`) treats `set_pending`, `set_invalidated` and `awaiting_approval` as finished
items; a new approval enqueues the drafts again. Release extension range 9065..9066.

## Finding F-INT4-1: closed by migration 9069 (Owner decision 2026-12-16)

Statement drafts submitted by an AI host hold **no scope claims** (`posting_scope_claim`), so `bnx.scope_delta_exists` is
always false for them. Direct entries in their period are refused by COVERED_BY_STATEMENT, but an opening revision between
approval and activation was not detected. The set path closes this with `bnx.draft_scope_delta`, which reads the draft's own
account-currency and date range and checks from the approval version. 9066 left the single-draft path (`cmd_approve_plan` +
`wrk_activate_plan`) unchanged for review.

The Owner decided on 2026-12-16 that a single approval gets the same check. Migration 9069 makes `wrk_activate_plan` and
`wrk_revalidate_plan` use `bnx.draft_scope_delta`: such a change returns `revalidation_required` with no writes, and the
Worker's revalidation then makes the draft `stale` (a new approval is needed, TR-13), so the Worker does not loop. A draft
with claims behaves as before, because `draft_scope_delta` includes `scope_delta_exists`. Test: variant `binding`, section
`single` below. Run against 9068 alone, the section fails (the draft activates and the balance moves), so it detects the gap.

## Acceptance (AT-BR-INT-4, `tests/py/br_cases_int4.py`, fixture `INT4_batch.json`, oracle `br-oracle/1.9`)

| Variant | Asserted |
|---|---|
| binding, section `single` (9069) | m05 reviewed and approved on its own, sealed; the Owner restates the opening (1003.00); activation `revalidation_required`, revalidation `stale`, retry `stale`; no movement posted |
| `counted` | 12 monthly statements; May has a line marked for review (REVIEW_QUEUE), December does not add up (BALANCE_CHAIN). Summary: 10 clean, 2 exceptions; the summary's set_hash equals the documented binding; a set that includes a held draft is refused (PLAN_HELD). One set approval; the ten drafts seal one by one with nothing visible (`set_pending`); the last seal activates all ten at one version (balance 1000.00 → 1539.00, 20 movements; the version before shows nothing). Replay returns the same set; second approval and single approval of a set draft refused; retries write nothing. May reviewed then approved, December rejected: 3 decisions, final balance 1594.00, 22 movements |
| `binding` | Actor (another member's or an AI host's use of the set_hash; AI host summary refused); plan and evidence (replacement refused, withdraw invalidates, re-approval of current versions activates at one version); scope (direct entry refused, opening revision makes all drafts stale); race (activation waits for an uncommitted opening revision, then fails closed); revocation (member approver loses can_post: set and drafts suspended). The ledger is unchanged after every mutation |

The revocation variant uses the built member grants; it exercises built server-side behaviour only and adds no member
feature (Owner decision D2, 2026-12-16).

Local PG16 16.15: AT-BR-INT-4 PASS (2 of 2 variants).

## Regression (local PG16 16.15, 2026-12-16, with 9066)

G0 40/40 PASS; all 32 S4 core suites rc=0 (core1…core31 and core_9011r); BR runner: 16 leaves PASS, 0 FAIL, 31 NOT_TESTED
(25 variants PASS); PWA headless 27/27; black-box API and unit 38/38; catalog check 145 entries; release manifest OK;
license headers OK.
