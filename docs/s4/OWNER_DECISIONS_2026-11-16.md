# Owner decisions — 2026-11-16

`DRAFT — AI-generated` (Claude) record of the project Owner's instructions; authoritative once the Owner confirms it.

On 2026-11-15 the Owner asked what the release number means and why it read `0.9.10-p2`: "如果是项目本身的版本号，就用 V1.0 R01" (if it is the project's own version number, use V1.0 R01). Claude explained that the release string names one published version of the software; compatibility between Worker and database is decided by migration numbers, so the string carries no ordering logic. Claude proposed a hyphen instead of the space, because git tags and the PWA cache name cannot contain spaces. Recorded from the Owner's message of 2026-11-16 05:55 (America/Toronto): "版本号用 V1.0-R02" (use V1.0-R02 as the version number).

| ID | Decision | Effect |
|---|---|---|
| OD-REL-1 | The release string is **`V<major>.<minor>-R<nn>`**; the first release under it is **V1.0-R02** (the fix for #52). R counts releases; V changes only when the Owner decides on a larger functional step | `apps/worker/src/release.js`, PWA shell `bnx-shell-V1.0-R02`, `release/manifest.json`, issue-form placeholders, `CHANGELOG.md`. The git tag is the release string itself, `V1.0-R02` (the process said `v<release>`; changed). Releases up to 0.9.9-p2 keep their names; earlier `min_worker_release` values in the manifest are unchanged |

## Direction: AI-first (later on 2026-11-16, America/Toronto)

The Owner's messages of 14:09, 14:15, 14:21, 17:15 and 22:04 set the direction. The design that follows from them is in `docs/s4/S4_AI_First_Workflows_Design_2026-11-16.md`.

| ID | Decision |
|---|---|
| OD-AI-1 | Balnexa is **AI-first**. AI reads documents, reconciles, writes reports and runs the workflows. The database and the data folder are the permanent stores, and the PWA is developed further |
| OD-AI-2 | The architecture is unchanged. Whatever an AI with a skill can do is not programmed. Programs are for the database, validation and the transaction flow. Reports are produced by AI |
| OD-AI-3 | The functions are delivered through AI skills: statement reconciliation, transactions of a period, and so on. Balnexa supports entering and verifying historical data |
| B1–B4 | B1: report figures come from database queries. B2: the database keeps its integrity rules. B3: C-04 stays (AI drafts, a member approves). B4: every AI report is saved with its queries |
| Q1 | A statement may be approved while its evidence hash is pending, for synthetic testing; this is decided again before real data |
| Q2 | Skills live in the household's data folder (loadable by AI hosts without native skills, such as ChatGPT), in the member's Claude account, and as a generic copy in this repository |

## 2026-11-17 06:51 (America/Toronto)

| ID | Decision |
|---|---|
| OD-AI-4 | Balnexa is a project that runs on an AI platform: system functions depend on the AI and AI skills, and the database work is done by code the AI calls. **Dual AI:** the household chooses the runtime AI platform; the other platform serves as **reviewer**, chosen by the Owner. The PWA (phone, offline or web) is only for data work: queries, data entry and viewing reports |
| OD-DRV-1 | Balnexa keeps its own Drive directory. Other projects' folders may serve as reference only and are never changed |
| OD-DRV-2 (06:59) | The household data folder is Balnexa's own Drive directory. The entry file, `50-Skills` and the skill index go there. Balnexa material that had been stored inside another project's folder was moved back into it on 2026-11-17 |
| OD-APR-1 (06:59) | The approval of AI drafts counts as data entry and is done in the PWA |

## 2026-11-18 23:31–23:34 (America/Toronto)

The Owner set the input and output design and confirmed the proposed details ("确认").

| ID | Decision |
|---|---|
| OD-IO-1 (input, PWA) | Phone and web enter single transactions and query transactions. They also keep the member-only steps: approving AI drafts (OD-APR-1), explaining a statement gap, and setting an account's opening |
| OD-IO-2 (output, PWA) | Phone and web show a fixed set of real-time reports straight from database queries (B1), working with no AI (O-1). Proposed first set: balances per account; this month's income and expense by category; transactions for a period; card amounts due and due dates; drafts waiting for approval and exceptions |
| OD-IO-3 (input, AI) | Every file-type input (statements, receipts, slips, history) goes through the AI, which submits drafts that a member approves in the PWA (C-04). The AI may also take a single spoken or typed transaction as a draft. Originals are read only |
| OD-IO-4 (output, AI, fixed reports) | Fixed reports (fixed period and category) are produced by the AI from database queries and stored on Drive with their queries (B4), under `Balnexa_Data/40-Reports/<year>/<month>/`. Format: Google Sheet for tables, Doc for narrative; Markdown is the generic repository format. The report list and the schedule are to be defined in the reports skill |
| OD-IO-5 (output, AI, real-time reports) | The AI generates reports on request from database queries and returns them in the conversation. They are saved, as in OD-IO-4, only when the member asks |
| Boundary | The PWA real-time reports (OD-IO-2) are the only reports defined in code; every other report is produced by the AI (OD-AI-1) |

## 2026-11-20 07:11–07:17 (America/Toronto)

Found at the first real AI connection (Claude, synthetic test instance). Owner words: 07:11 "1. category应该系统预定义，我可以加但不是都我输入；2.账户手工可以输入，但是从读banking statement自动生成"; 07:17 "默认类别清单从qicken，随手记等软件抄。账户生成采用「两步批准」".

| ID | Decision |
|---|---|
| OD-CAT-1 | Categories are predefined by the system: a built-in list, modelled on the default lists of common household finance software (Quicken, 随手记 and the like), in English and Chinese, two levels. Members may add their own; they do not have to enter the list |
| OD-ACC-1 | Accounts may be entered by hand, but mainly come from the AI reading bank statements. **Two-step approval:** the AI proposes the account read from the statement; a member approves it in the app (which also sets the opening balance from that statement); then the AI submits the statement, which the member approves as usual |

## 2026-11-20 10:17–15:53 (America/Toronto)

First end-to-end run of the two-step approval on the synthetic test instance (Claude, synthetic Canadian Tire card statement for October 2026): the account was proposed, approved in the PWA and the statement posted. The run found six issues (F-LIVE-1..6, `S4_9046_Implementation_Notes.md`). Owner word at 15:53: "确认" (to the proposed scope: hold texts, line review in the PWA, skill rules, the opening amount; the tool-list note to the runbook only).

| ID | Decision |
|---|---|
| OD-LIVE-1 | Fix F-LIVE-1..5 in one PR (9046, release V1.0-R06), including the PWA line review of statement drafts (G3); F-LIVE-6 is a runbook note |

## 2026-11-20 18:52–23:05 (America/Toronto)

Second live run (synthetic card statement, November 2026) on V1.0-R06. Claude again sent trial drafts (F-LIVE-7: skill 0.3.0 was not yet available to the conversation) and parked the card payment under "Other Expense" marked for review; the Owner ticked Reviewed and the payment posted as an expense refund (F-LIVE-8). The Owner corrected it with **Correct or reverse transaction**. Owner word at 23:05: "确认" (to: publish the skills to Drive and the Claude account; guard the line review; a skill rule for card payments of unknown source).

| ID | Decision |
|---|---|
| OD-LIVE-2 | (1) Publish the skills to Drive `50-Skills/Validation` and give the steps to add them to the Claude account; (2) the line review flags lines marked for review, shows each line's type and asks again when Reviewed is ticked without a changed category; (3) the statement-intake skill asks for the paying account before submitting a card payment or transfer |

## 2026-11-21 06:16–06:27 (America/Toronto)

Third live run (synthetic card statement, December 2026) on V1.0-R07 with the skills saved in the Claude account: posted correctly (card −143.68, chequing −267.56), but Claude still sent two one-line trial drafts and picked the paying account itself (marked for review) instead of asking (F-LIVE-9). The Owner asked whether the AI side could be tested from the development session. Owner word at 06:27: "确认" (to: a check that stores nothing for statements, the F-SIN-2 fix, and AI-side tests run from the development session with the Owner approving in the app).

| ID | Decision |
|---|---|
| OD-LIVE-3 | (1) Add `fin.draft.check_statement` (checks, stores nothing) and fix F-SIN-2 in one database PR; the skill says "check first, then submit once"; (2) functional tests: the development session acts as the AI host through its own Balnexa connection; the Owner only approves in the app. Fresh-conversation tests of skill behaviour come with a ready prompt |

## 2026-11-21 08:10–14:53 (America/Toronto)

Fourth live run on V1.0-R08 in a new conversation with the skills saved. With the December statement uploaded by mistake, Claude found it already entered and submitted nothing, but called the posted plan (state `activated`) "not yet approved" and offered the approval link again (F-LIVE-10): `fin.draft.get_for_confirmation` returned the state without its meaning, and the Worker added "Not posted. Review and approve …" to every result of that tool. The January statement then posted with one draft and no trial drafts (card −104.29, chequing 2774.22, ledger version 19). The Owner noted that after Approve the button only turns grey and asked for a clear change of state, as on GitHub after a merge. Owner word at 14:53: "确认" (to: the state meaning in the tool, no approval link for a draft that no longer waits, the approval banner in the app, skill 0.3.3).

| ID | Decision |
|---|---|
| OD-LIVE-4 | (1) `fin.draft.get_for_confirmation` states `approved_at`, `posted`, the posting's ledger version and time, `superseded_by`, `awaiting_approval` and a plain `state_meaning`; (2) an approval link (text fallback and card) only for a version that waits for approval; (3) in the app, Approve becomes a state banner that follows the plan until it is posted, and a draft that no longer waits shows that banner instead of a disabled button; (4) skill `balnexa-statement-intake` 0.3.3 reports states as the tool states them. One PR, migration 9048, release V1.0-R09 |

## 2026-11-21 16:37–16:56 (America/Toronto)

V1.0-R09 deployed (backup branch `br-snowy-poetry-bdtxmax1`). The Owner asked, with reference to the design of the z/OS Agent MPBSDP project, for a project control file R0 as an interim project patch and for an issue-log recording problems found in use (16:37). The plan (`docs/s4/R0_and_Issue_Log_Design.md`) was confirmed with "确认" at 16:56, with the three recommended choices.

| ID | Decision |
|---|---|
| OD-GOV-1 | (1) The Issue-Log is a private, append-only Google Sheet `BALNEXA-ISSUE-LOG` in the household's `00-Governance`, written by the runtime AI, the reviewer AI, the development session and members; GitHub Issues stay the public record, to which rows are promoted without household data; (2) R0 (`governance/R0-BALNEXA-INTERIM-AMENDMENT.md`, runtime copy in `00-Governance/R0/<generation>/`) carries Owner-approved interim overrides of text that an AI follows, for the runtime and the development session alike, never for code, the database or permissions; (3) append only: a status change is a new row. Past findings F-LIVE-1..10 and F-SIN-2 are back-filled; both skills 0.4.0 report problems to the Issue-Log; the entry file gets a new version for the Owner to confirm |

## 2026-11-21 17:56–20:03 (America/Toronto)

The Owner confirmed the household entry file version 3 ("确认入口", 17:56; uploaded as `00-Governance/BALNEXA-AI-ENTRY.md`), said "发布" at 18:06, and set the skill-index rows himself (20:03, "已填"): R0 generation R0-G01 and skills `balnexa-statement-intake` 0.4.0 and `balnexa-history` 0.4.0 are `active`, published by the Owner at 2026-11-21 18:06. The AI copied the same bytes to `50-Skills/Active/<skill>/0.4.0/` (readback SHA-256 verified); the Owner, not the AI, recorded the publication. Repository `skills/INDEX.csv` follows.

## 2026-11-21 21:01 (America/Toronto)

Asked to confirm the AI's delegated decisions still marked DRAFT (D-9045..D-9048 and D-GOV-1..3), the Owner answered "确认" and "继续".

| ID | Decision |
|---|---|
| OD-DEL-1 | D-9045-1..5, D-9046-1..6, D-9047-1..3, D-9048-1..3 and D-GOV-1..3 are confirmed as Owner decisions; their notes (`S4_9045`..`S4_9048_Implementation_Notes.md`, `R0_and_Issue_Log_Design.md`) are authoritative, and register rows 9046–9048 are accepted. Still open: the default category list of 9045 and the register rows 9042–9044 |

## 2026-11-21 21:40–22:27 (America/Toronto)

While preparing the skills `balnexa-entry` and `balnexa-reports` (confirmed 21:40), the AI found ISS-20261122-014 (a hand entry is counted again when the statement arrives), ISS-015 (no way to add an account to an AI connection) and ISS-016 (approved statements leave no statement records). Asked how to handle one-off entries, the Owner chose "先限范围，再补关联（推荐）"; at 22:27 he confirmed ("确认") doing one database release first.

| ID | Decision |
|---|---|
| OD-ENT-1 | `balnexa-entry` first covers money no statement will show (cash, accounts without statements); once statement lines can stand for hand entries (9049) it covers card and bank accounts too |
| OD-REL-10 | Migration 9049 / V1.0-R10 before further skills: statement records with back-fill (ISS-016), statement lines matched to hand entries (ISS-014), members add accounts to an AI connection (ISS-015); then `balnexa-entry` and `balnexa-reports` with live tests |

