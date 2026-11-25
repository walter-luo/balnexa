# S4 9057 — One AI connection for both roles: implementation notes

`DRAFT — AI-generated` (Claude). Authoritative once the Owner confirms it.

| Field | Value |
|---|---|
| Migration | `db/migrations/9057_s4_one_connection_both_roles.sql` (expand-only, no table change) |
| Release | V1.0-R20 (schema range 9056–9057) |
| Authority | Owner 2026-11-25 11:45: Claude's one Balnexa connector holds both Entry and Review; the Owner names the role per use. G1/G3 (Owner 2026-11-24 07:02) |
| Tests | `tests/py/run_s4_core31.py` AT-BATCH-01 (changed), AT-BOTH-01 (new) |
| Skill | `balnexa-review` 0.2.2 (candidate) |

## Why

ChatGPT and Claude both enter and review; the Owner names the role in each conversation (2026-11-25 10:59). claude.ai refuses a second connector on the same address, so Claude cannot hold one connector for entering and another for reviewing. 9055 refused `review.write` together with `finance.draft`, on the consent and on the verdict.

## What changes

1. `cmd_approve_ai_connection`: `review.write` may be combined with `finance.draft`. The consent screen no longer refuses the pair; both stay unticked until the member ticks them.
2. `cmd_review_record`: a connection that holds `finance.draft` may record a verdict, but still never on a draft it prepared (`FORBIDDEN`, unchanged since 9055).
3. Independence is now per connection: with **one connection per AI host**, a host never reviews its own work. A second connection on the same host would defeat this; the entry file tells the member to keep one Balnexa connector per host.
4. Skill `balnexa-review` 0.2.2: a reviewer connection may hold `finance.draft` but never uses it in a review; it never reviews work its own host entered.

## Not changed

- A host-level check (refusing a verdict when the reviewing connection and the preparing connection belong to the same AI host, `oauth_client`) was proposed on 2026-11-25 and deferred by the Owner ("先不做R20", 11:10). It stays open as a candidate.

## Limits

- **L-9057-1.** Independence relies on one connection per AI host; Balnexa does not stop a member from consenting a second connection on the same host.
