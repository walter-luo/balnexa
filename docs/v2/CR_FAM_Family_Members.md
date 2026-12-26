<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# CR-FAM: family members and AI links, implementation note

BR V2.4 §14 (BR-0.3, BR-MEM-1…4, 7, 8, BR-PWA-4), confirmed by the Owner on 2026-12-25. Plan: `CR_FAM_Family_Members_Plan.md`.
Status: Implemented, Builder-tested. Not independently verified, not merged, not deployed. No member may be added in production before S-42 and S-43 are accepted there.

## What it does

- **Members.** The Owner adds a person by name, account type, Gmail address and AI choice (menu: Family members). The entry waits 14 days for the first Google sign-in with that verified address. That sign-in stores Google's account number, which alone identifies the person afterwards; the address counts no more. The Owner renews, corrects, cancels, suspends and reactivates.
- **Account type.** *Standard (Canada)*: Canadian institutions, CAD, Canadian tax. *International*: also institutions outside Canada and other currencies. A change deletes nothing.
- **Own part only.** The recorded legal owner of an account sees it, enters, confirms and posts on it. The Owner reaches every account. Anybody else only by the Owner's grant. Tax slips, tax documents, mail reading, files, sessions and history are the person's own.
- **Views.** The Owner switches between the family and one person; a member has their own view. A joint account counts by its recorded share in a person's view and once in the family's. An account without a recorded holder is listed apart and not counted.
- **AI link per person.** The choice of Claude or ChatGPT belongs to the Google sign-in, so two phones under two Gmail addresses use two AI accounts. The app shows the connector address, the steps and the connections.
- **One AI or one per person.** A setting of the Owner. With one AI only the Owner's connection exists; members connect none and see no AI button.
- **Drafts of an AI.** A draft for a member's account shows with that member and with the Owner. Either one confirms or rejects it, once, and the other sees who did.

## Migrations

`create or replace` keeps every name and signature. In the replaced functions the changed lines carry the migration number.

| Migration | New | Replaced |
|---|---|---|
| 9110 | actor_limited, actor_own_persons, actor_persons, person_shown, tax_limited, tax_account_own | ai_taxpayer_set, ai_subset_values, ai_tax_all, q_rp16_tax_income, rpt_rp16_income_v2, q_tax_cost_pools, q_report, q_tax_documents, q_tax_package, q_report_drill, q_citation_check, q_consent_choices, cmd_approve_ai_connection, q_transaction_taxpayer, cmd_set_transaction_taxpayer, q_account_proposals, cmd_resolve_account_proposal, cmd_propose_account, cmd_propose_account_from_statement, q_ai_sessions, cmd_ai_session_start, q_oplog_lines, cmd_record_runtime_instructions, cmd_rollback_runtime_instructions, q_skill_copies, q_fx_valuation_runs, q_clean_start_status, q_intake_coverage, q_intake_exceptions, q_notifications, cmd_notification_read, cmd_create_category, cmd_set_category_tax_tag, cmd_record_fx_quote, cmd_post_transaction, cmd_onboarding_add_file, plan_approve, cmd_approve_plan, cmd_approve_plan_set |
| 9111 | account_grant.source, grants_sync, actor_sole_holder | cmd_create_account, cmd_record_ownership, cmd_set_grant, cmd_set_member_state, wrk_recurring_tick, q_draft_get_for_confirmation |
| 9112 | member.account_type, ai_host, ai_note; member_invite; gmail_key, gmail_blanked, account_type_allows, member_invite_open, member_accept; cmd_define_member, cmd_change_member, cmd_member_invite, q_members | authn_begin_session, cmd_set_member_state, cmd_create_account, cmd_record_ownership, cmd_propose_account_from_statement |
| 9113 | ai_setup (household setting), cmd_set_ai_setup, cmd_set_my_ai, q_my_ai, q_person_view | cmd_approve_ai_connection, q_whoami, q_f2_transactions |
| 9114 | actor_can_post_account, own_account_or_fail, own_person_or_fail, mail_box, q_transfer_sides, cmd_match_transfer_sides | cmd_record_tax_slip, cmd_file_tax_document, cmd_create_tax_package, cmd_record_party_alias, cmd_record_tax_regime, cmd_set_opening, q_tax_documents, mail_read_of, cmd_mail_read_start, cmd_mail_record_message, cmd_mail_record_page, cmd_open_unresolved, clearing_item_exposure |
| 9160 | valuation.applies_to | fx_rate_at, fx_basis_at, cmd_record_valuation, q_investment_position, tax_pool_out, tax_names_resolve, cmd_record_party_alias, cmd_record_ownership, cmd_set_transaction_taxpayer, q_transaction_taxpayer |

`actor_visible_acs` and `actor_can_post` are unchanged: `bnx.account_grant` stays the one table they read. 9111 changes how its rows come about (`source`: owner, holder, creator, given), kept by `grants_sync` when ownership is recorded, an account is created, a member signs in or is reactivated, and daily.

**Effect of the upgrade on an instance with the Owner only:** the Owner's answers stay the same. The upgrade adds the Owner's own grant to accounts that lack it.

## Facts the household shares (9160)

The independent review of 2026-12-25 found four ways in which a member's own record changed the Owner's figures (F1 to F4). A rate, a price, a printed name and a person named in a record belong to nobody's account, so the filter by account does not cover them.

| Fact | Who records it | Where it counts |
|---|---|---|
| Rate of a day (F1) | the Bank of Canada download and the Owner | everywhere. A member's settlement rate or conversion stays the record of that entry (RP-13 shows it) and sets no rate, not in the member's own reports either |
| Price of a security (F2) | the Owner | everywhere |
| | a member | only in the accounts they could post to when they recorded it (`valuation.applies_to`), joint accounts included. In an account opened later the member records the price again |
| Printed name of a person (F3) | the Owner only | documents filed by name. Persons a member entered are no answer to a printed name |
| Holder, beneficial owner, tax allocation, taxpayer of a payment (F4) | a member names only themselves; the Owner names anybody | the account or payment. A person the Owner assigned stays readable to the holders of the account and may be sent again unchanged |

A holder of a joint account changes everything on it (BR-MEM-1), so they can also take over a payment on that account that the Owner assigned to somebody else, but cannot give it to anybody else. Prices recorded before 9160 count everywhere. A saved report may be marked stale by a price that does not count in it; its figures stay right.

## Rules for later changes

1. A function that the app or an AI can call is listed in `tests/br/member_functions.json` as `own_data`, `shared_reference` or `owner_only`. AT-BR-S42 `classified` fails on a function without a class.
2. Reading asks `actor_visible_acs(a)`, changing asks `actor_can_post(a, ac)`. What a member may not see answers `NOT_AVAILABLE`, the same as an id that does not exist.
3. Personal data that hangs on no account asks `actor_limited(a)` and `actor_own_persons(a)`.
4. A fact that hangs on no account (rate, price, name, person) counts for others only when the Owner recorded it, or carries where it counts (9160).
5. A Gmail address is kept in `bnx.member_invite` only: no log, audit subject, receipt or error text carries it.

## Screens (`apps/pwa/public/app/js/family.js`)

`family` (members, individual view, my AI link, transfers between members, one AI or one per person), `member/<id>`, `person/<party>`, `my-ai`, `family-transfer`. At the first sign-in a member reads what the Owner can see of their entries. `shell.js`: the AI button follows the person's saved choice (`whoami.ai_host`), is hidden when the person may link none, and its prepared request names the person, so the AI can check the connection.

The AI instructions (`apps/worker/src/mcp.js`, `skills/BALNEXA-AI-ENTRY.template.md`) say: call `sys_whoami` first; when the request names a person and the connection belongs to somebody else, stop.

## Answers that still depend on what others recorded (reviewed, accepted)

- A new account with the institution and account digits of one that exists is refused (`ACCOUNT_EXISTS`), and the account search answers `RESTRICTED` or `AMBIGUOUS` instead of a wrong match. The holder is not named. The alternative is one real account recorded twice.
- A file read before in another person's batch is reported as a duplicate, with that batch's number only.
- Ledger version numbers grow with everybody's postings.
- A transfer to another member shows its other side as "family member", without name, account or bank.

## Known limits

1. A member files tax documents under their own name only; a document with two names is recorded by the Owner.
2. Matching the two sides of a transfer between members cannot be undone in the app, and an older saved report is not marked stale by it.
3. The Gmail address of an active member cannot be changed: suspend and define the person again.
4. The language of a statement is not checked; Standard (Canada) is enforced through institution and currency.
5. The first sign-in notice is remembered per device.
6. Members have no offline copy of the ledger (as before, D2a).
7. `cmd_invite_member` (invitation by Google account number) stays for administrators as built.
8. Found by the same review and left for the next version: a card number with a letter directly before it is not recognised (F5); whoever may post on an account also revises its opening balance (F6); a member's slip may name the Owner first (F7); an access given by hand is shown as the holder's after the person becomes a holder (F8); six commands answer a foreign id with a refusal of rights (F9); limit 2 above (F10).
9. Found in round 2 of the review and left for the next version: a member who holds an account or may post to it also records its tax slips
   and tax regime, so income of the Owner's account can leave the Owner's RP-16 (F11, the Owner decides whether posting should include
   this; until then give viewing access only); a member can clear a taxpayer the Owner assigned on the member's own payment (F12); a
   spelling the Owner records for a person a member entered does not count (F13).

## Tests

| Leaf | Variants |
|---|---|
| AT-BR-S42 | `classified`, `owner_only`, `isolation` (every function as each of two members, answers searched for the other's markers, repeated after the other's data changed), `holder_access`, `self_grant`, `draft_both`, `gmail`, `account_type`, `suspension`, `own_tax`, `own_mail`, `shared_rate`, `shared_price`, `shared_name`, `named_person` (9160: one for each finding F1 to F4, with figures worked out by hand); black-box sign-in through the Gateway |
| AT-BR-S43 | `person_view` (oracle `br-oracle/1.37`, fixture `S43_person_view.json`), `transfer_sides`, `member_transfer`, `ai_per_person`, `one_ai` |
| AT-BR-FAM PWA | the screens as Owner and as member, 390 px and desktop, both languages, axe, no overflow |

The NULL sweep (`BNX_NULL_SWEEP`) over the new commands accepts only fields that are optional: the AI note and choice, the name and type in a change (unchanged when absent), the address in a renewal (the same address again).

### Earlier tests changed, and why

| Test | Before | Now |
|---|---|---|
| `run_g0` private accounts | hidden from the Owner, shared by the creator | seen by holder and Owner; only the Owner gives access (BR-MEM-2) |
| `run_g0` opening, snapshots | a member may not set an opening; the Owner is refused a report on a member's account | the refused person is now the viewer, or an outsider; the Owner may |
| `run_g0`, `run_s4_core1` | a synthetic later migration numbered 9101 | 9999, since 9101 is a real number of this release |
| `run_s4_core1` AT-INV-01 | list of functions | the new functions added |
| `run_s4_core2` | the Owner's own grant reduced | a member's grant reduced; the Owner's cannot be (`OWNER_ACCESS`) |
| `run_s4_core4`, `core23`, `core25` | a member proposes accounts from the household's signals and sees its mailboxes without address | the Owner does; a member is refused other people's signals and sees no other mailbox |
| `run_s4_core12`, `core19` | a new household account is shown to every member | the fixture gives the member the grant first |
| AT-BR-S10 `two_taxpayers`, S36 | a member files a tax document or saves a package for another person: `FORBIDDEN_ROLE` | `NOT_AVAILABLE`; members do so for their own name |
| AT-BR-S42 `own_tax`, `isolation` | a member records another name of the own person | only the Owner does (9160) |
| AT-BR-S19 | a member reads any person's tax report | the report test signs the member in as the person asked for; the refusal for others is in S42 |
