# S4 V1.0-R23 — account references with letters, and data-entry rules (migration 9059, skills)

`DRAFT — AI-generated` (Claude). D-9059-1 confirmed by the Owner 2026-12-04 14:12; skills installed by the Owner 2026-12-04 14:12.

| Field | Value |
|---|---|
| Release | V1.0-R23; schema range 9058–9059 |
| Issues | ISS-20261204-036 (MEDIUM), ISS-20261204-037 (MEDIUM), ISS-20261204-038 (MEDIUM), ISS-20261122-013 (LOW), all found in the first real-data batch TD-B01 or earlier tests |
| Authority | Owner 2026-12-04 12:33 "按你的建议做": ISS-037 option (a), a skill rule, no database change; ISS-013 decided by Claude's recommendation (keep both categories, a rule in the skills); G1/G3 |
| Tests | AT-R23-01 (core21); the existing AT-ACC-01/02 cover the digits-only path unchanged |

## ISS-036: account references that end in letters (migration 9059)

A TD Direct Investing account number ends in `542A`. `fin.account.propose_from_statement` and `fin.draft.create_statement`
accepted only four digits, so no AI could propose the account or name it on a statement. The Owner created it in the app.

| Part | Change |
|---|---|
| `bnx.valid_account_last4(text)` | NEW: exactly four characters, digits or capital letters, at least one digit |
| `bnx.reference_last4(display, l4)` | NEW: the last four characters of a stored reference, digits only when `l4` is all digits (the comparison used before, unchanged) and digits and capital letters otherwise |
| `cmd_draft_statement` (9049) | `account_last4` checked with `valid_account_last4`; `cmd_check_statement` calls it and follows |
| `cmd_propose_account_from_statement` (9045) | the same check; existing accounts and open proposals matched with `reference_last4` |
| Catalog | pattern `^[0-9A-Z]{4}$` and descriptions of the three tools; the propose tool says that an account without statements is proposed without `period_from` and `opening_balance` |

**D-9059-1 (delegated; confirmed by the Owner 2026-12-04 14:12).** Capital letters only (as printed on Canadian statements), at least one digit
(so that a word such as `CARD` is not taken for a reference), four characters (never a full number; the SIN and PAN guards are
unchanged). A digits-only reference keeps the comparison of 9045, so no existing account or proposal is matched differently.

## ISS-037, ISS-038, ISS-013: skills

| Skill | Version | Change |
|---|---|---|
| `balnexa-statement-intake` | 0.7.0 | last 4 characters; **the other side of a transfer is still a draft**: do not submit until it is posted, then name its journal (ISS-037, option a); **a payment to an account the household does not keep in Balnexa**: ask the member to add it as an account (proposed without statements) or to name the category because the money leaves the household (ISS-038); **subscriptions**: music and video streaming → Bills & Utilities › TV & Streaming, software, apps, cloud storage, news and memberships → Entertainment › Subscriptions (ISS-013) |
| `balnexa-history` | 0.5.0 | last 4 characters; transfers between two accounts with statements are entered in rounds, one side approved before the other |
| `balnexa-entry` | 0.2.0 | last 4 characters; the subscriptions rule |
| `balnexa-review` | 0.2.3 | last 4 characters; a payment to an account outside Balnexa under a category is a MEDIUM finding for the member to confirm |
| `balnexa-filing` | 0.1.1 | `last4` in file names may hold letters (`542A`) |

All five were published by the Owner on 2026-12-04 14:12 (Drive `Balnexa_Skill_Index` rows 31–35 active; superseded versions retired).

## Deployment (G3)

Neon backup branch (the test project is at the 10-branch limit: the Owner chooses a branch to delete) → `wrangler deploy` of the
R23 Worker (range 9058–9059 serves the old head) → installer re-run (applies 9059) → `wrangler secret bulk` of the `runtime`
object. Test instance first, then production. After the release, start a new AI conversation (F-LIVE-6).

## Deployed 2026-12-04 (~18:47–19:05 UTC)

main `182f956`. Backup branches `backup-pre-r23-9059`: production `br-spring-recipe-be0m3jqs`, test `br-rough-math-bdaw7f69` (the
Owner deleted the test branch `backup-pre-upgrade-9048-to-9049` to make room). Workers: test `19dbb842`, production `76cc87f3`;
installer re-run applied 9059 on both (`privilege_violations=0`); runtime secrets re-uploaded; health V1.0-R23, schema 9059,
bindings ok. Live on test: `fin.account.propose_from_statement` with `542A` and no statement → proposal `265b09c4` PROPOSED.
Found after the deploy: ISS-20261204-041 (fixed in R24).
