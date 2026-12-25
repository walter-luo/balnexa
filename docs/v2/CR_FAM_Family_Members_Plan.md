<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# CR-FAM: family members and AI links, implementation plan

**Goal:** the Owner defines family members by name, account type, Gmail address and AI choice; each member uses the same screens for their own part only; each person links their own AI.

**Architecture:** one household ledger, rights per person decided in the database. `bnx.account_grant` stays the only source the readers use (`actor_visible_acs`, `actor_can_post`: names and signatures unchanged); what changes is how its rows come about (from the recorded holder) and that every function without an account filter gets one. The Worker only passes two more sign-in claims. The screens are one module file on top of the shell of PR #109.

**Spec:** BR V2.3 §13 (CR-FAM), BR-0.3, BR-MEM-1…8, BR-PWA-4, S-40, S-41. Confirmed by the Owner on 2026-12-25 05:20 UTC.

## Global constraints

- Migrations 9110–9119 used here, 9120–9129 spare; released migrations up to 9094 are not edited. The filters (9110) come before anything that can add a member.
- Not visible is always `NOT_AVAILABLE` (or an empty list), never a hint that something exists. A partial view shows only `PARTIAL_SCOPE`.
- Approval and posting only in the app (channel `pwa`); an AI connection never reaches tier 2.
- A Gmail address is private instance data: never in the repository, a log, an audit body or an error text.
- Synthetic people only: `Test Member One`, `Test Member Two`, addresses under `@gmail.com` that are visibly invented.
- Every migration header lists each function it replaces.

## Review focus

1. A member adding themselves as holder of an account they do not hold (self-grant).
2. A joint account whose other holder is removed, or whose holder change takes effect later.
3. The same Gmail address in another spelling (capital letters, dots, `+tag`).
4. An error text, count or warning that tells a member something exists.
5. A new function added later by another change and not classified.

## Tasks

| # | Deliverable | Files | Proved by |
|---|---|---|---|
| 1 | **Function review and filters.** `bnx.actor_limited(actor)`: everybody but the Owner (an admin keeps the tier 3 functions, not other people's data). Persons a limited actor may see: `bnx.actor_persons(actor)`. Own taxpayer: `ai_taxpayer_set`, `ai_tax_all` cover the app too. Filters or Owner-only for account proposals, AI sessions, log lines, runtime instructions, valuation runs, skill copies, clean-start status, intake coverage and exceptions, notifications, persons, tax reports, categories and tags; no answer before the right is checked | `db/migrations/9110_*`; `tests/br/member_functions.json`; `tests/py/br_cases_fam.py` | AT-BR-S40 `[classified]`, `[isolation]`, `[owner_only]` |
| 2 | **Holder gives access.** `account_grant.source` (`holder`, `owner`, `creator`, `given`); `bnx.grants_sync(account, date)`; run when ownership is recorded, an account is created, a member becomes active or signs in, and daily by the Worker tick. New account: Owner and its holders only. `cmd_set_grant`: Owner or admin only, never against the Owner or a recorded holder. A member records holders only on an account they alone hold | `9111_*` | AT-BR-S40 `[holder_access]`, `[self_grant]` |
| 3 | **Members by Gmail.** `member.account_type`, `bnx.member_invite` (14 days, cancel, renew), `cmd_define_member`, `cmd_change_member`, `cmd_member_invite`, `q_members`; `authn_begin_session` matches the verified address once and stores Google's `sub`. Standard accounts: Canadian or no institution, CAD | `9112_*`, `apps/worker/src/index.js` | AT-BR-S40 `[gmail]`, `[account_type]`, `[suspension]`; black-box sign-in |
| 4 | **AI link per person and individual view.** `cmd_set_my_ai`, `q_my_ai`, more fields in `q_whoami`; `cmd_set_ai_setup` (Owner): one AI per person or one AI for the instance, where members connect none; `q_person_view` (accounts with share and counted amount, accounts without shares apart, totals); family member's side of a transfer | `9113_*` | AT-BR-S41 against the oracle |
| 5 | **Members do their own tax, mail and transfers.** Slips, tax documents and package for the own name; mail reading for the own mailbox; the own side of a transfer entered, the other matched later | `9114_*` | AT-BR-S40 `[own_tax]`, `[own_mail]`, AT-BR-S41 `[member_transfer]` |
| 6 | **Screens.** Family members (Owner), my AI link, first sign-in notice, individual view | `apps/pwa/public/app/js/family.js`, i18n keys `family.*` | PWA cases on the shell of PR #109 |
| 7 | **AI side.** Instructions and skills check `sys_whoami` first and name the person; member folders | `skills/`, `docs/v2/CR_FAM_Family_Members.md` | skill index check |
| 8 | **Release files and regression.** Catalog, field rules, schema range, manifest; earlier tests that assumed the replaced rules changed one by one with the reason in the note | tools output | full suites on PG16 C, PG17 C, PG17 ICU |

Each task: write the case, see it fail, implement, see it pass, run the suites that touch the changed functions, commit. Merge, tag and deployment are not part of this plan.
