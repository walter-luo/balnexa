# Changelog

Each release lists its changes with the issue numbers they fix (`#n`), the migrations it adds, and any action an operator must take. The process is described in `docs/s4/Issue_and_Release_Process.md`. Releases up to 0.9.9-p2 came before the public issue record, so they reference design items instead of issues.

The release string is `V<major>.<minor>-R<nn>` since V1.0-R02 (Owner, 2026-11-16); before that it was `0.<minor>.<patch>-p2` (S4 phase 2). A release supports the schema range in `apps/worker/src/release.js` and has the migration digests in `release/manifest.json`.

## Next release (after V2.0-R03) — in development; not reviewed, not tagged, not deployed

- **One notice for an old backup that cannot be trashed (9095; BR-BKP-4).** The notice came every day. A backup made through an AI host is now found by its name, one that is already gone is recorded as gone, and the notice is raised once per backup. `docs/v2/WP11_Backup_Drive_Account.md`.
- Backup notices have Chinese names.
- Migration 9095. Worker range core 0109, extension 9094–9095.
- **A ledger with account last fours can be restored (9100; BR-BKP-3, RESTORE-REF-01).** A restore stopped with `LOAD_FAILED` when an account had last four characters or a managed reference. Backups taken before this change restore as well. A restored database gets fresh planner statistics. `docs/v2/RESTORE_REF_01_Account_Reference.md`.
- Migration 9100. Worker range core 0109, extension 9094–9100.
- **The app answers in time on a growing ledger (9096; BR-RPT-1, BR-RPT-4).** Each balance re-read the whole ledger, and the net worth trend (RP-02) called a function for every ledger line, period and currency. Both now read only the lines they need. Every figure is the same as before. `docs/v2/Balance_Performance.md`.
- **Planner statistics (9096; BR-OPS-4).** The migration runner and `deploy/upgrade_release.py` refresh the database's statistics after the migrations; small tables are analyzed automatically from then on. A failure there is reported and never undoes an upgrade.
- Migration 9096. Worker range core 0109, extension 9094–9096.
- **Parallel calls no longer answer 503 for a minute (UPG-R03-02).** When the Worker could not get a database connection for its start check, it refused every request for 60 seconds. It now asks once more, and never keeps a lost connection as a mismatch; the log names the error code. A new instance gives `bnx_worker` 30 connections instead of 10. No migration. `docs/v2/UPG_R03_02_Worker_Connections.md`.
- **The backup workflow template can drill one named backup (BR-BKP-5, BKP-TPL-01).** A manual run takes the optional input `drill_run_id`, and the drill server lets the roles of a restore log in; before, every drill of a job copied from the template failed. The workflow of an existing ops repository does not change by itself: compare it with the template. No migration. `docs/v2/WP11_Backup_Restore.md`.

## V2.0-R03 — release candidate; not tagged, not deployed

Follows V2.0-R02 (`ad168ce`, tagged; production since 2026-12-21, installed fresh). Includes the fixes of the independent review (R03-01 to R03-11) and of its closure review (R03-N01 to R03-N04). Issues fixed: none cited; the release names its BR ids. Release note: `docs/v2/V2.0-R03_Release.md`.

- **Daily exchange rates (9090; BR-ACC-7, CR-10).** The Bank of Canada's daily rates are downloaded each business day. A figure converts at the rate of its own date; the reporting currency only chooses the display. `docs/v2/CR10_FX_Reference_Feed.md`.
- **One language at a time (9091; BR-GEN-2, CR-03).** The app shows Chinese or English, never both, and new report snapshots follow the chosen language. `docs/v2/PWA_One_Display_Language.md`, `docs/v2/Snapshot_Language.md`.
- **Clean start cannot lose a posting (9092; BR-RST-2, GOLIVE-R02-01).** The reset locks every table it clears before it compares them with the final archive. Also: an account whose id looks like a SIN can be added to an AI connection. `docs/v2/GOLIVE_R02_01_Clean_Start_Lock.md`.
- **Tax tags (9093; BR-TAX-5).** An expense category can carry a tax tag; the annual tax summary adds up tagged spending per person. Corrects older defects in undoing and correcting Unresolved Funds and in saved reports. `docs/v2/BR_TAX_5_Tax_Tags.md`.
- **Bank slip income by name (9094; BR-TAX-2).** Income on a bank's tax slip belongs to the person named on it; a split needs the Owner's instruction. Tax reports saved in V2.0-R02 still recompute to the same bytes. Two forms of one person that may show the same income leave it open for the Owner instead of counting as a difference. An AI host consented to some of the household's persons reads nothing that depends on a slip in another name. `docs/v2/BR_TAX2_Slip_Name.md`.
- **Scheduled backup (BR-BKP-6).** The backup program sends its own User-Agent; Cloudflare refused Python's default. `docs/v2/WP11_Backup_Restore.md`.
- **Record ids are not SINs (SIN-UUID-01).** The Worker refused a reply to an AI host when a record id in it happened to hold a SIN-like run of digits, about 1 in 500 random ids. Only the declared record references of each tool are recognised; the same text in a note, a key or a list is still refused, and so is a real SIN. `docs/v2/SIN_Guard_Record_Ids.md`.
- **Upgrade tool (BR-OPS-3).** `deploy/upgrade_release.py` upgrades an instance that was installed at a V2 release. V2.0-R02's tool refused it (`FIRST_UPGRADE_UNRECORDED`), and production is such an instance. The upgrade is one transaction: it succeeds as a whole or leaves the old schema, the authorization unused. It takes the Owner's signed statement (`--authorization`) and accepts only the backup that statement names. The installer refuses to migrate an installed instance.
- Migrations 9090–9094. Release string V2.0-R03; Worker range core 0109, extension 9093–9094.
- **Operator actions** (`docs/v2/WP14_Production_Upgrade_Runbook.md` section 8; none done): sign, tag, verified and drilled backup, PRODUCTION_DEPLOY in the app before the Worker is deployed, a short 503 window, keep `EXEC_AUDIENCE` and `EXEC_JOBS`, set `BNX_FX_FEED = "on"`, move the backup repository to the release commit.

## V2.0-R02 — 2026-12-19 (release candidate; not tagged, not deployed)

Closure of ChatGPT's closure verification of PR #86 (PR86-C01…C05; `docs/v2/PR86_Closure_Verification_Fixes.md`). Follows V2.0-R01 (`d30bde2`, tagged, never deployed), which it replaces as the candidate for the first production upgrade from V1.0-R24. No migration added: 9061–9089 as in V2.0-R01. Issues fixed: none cited; the release names its BR ids (BR-OPS-2, BR-OPS-3, BR-OPS-4, BR-GEN-7).

- **Production trust anchor (PR86-C01; BR-OPS-2, BR-OPS-3).** The upgrade tool and the production release gate take no key from the caller: the Owner's release-signing key is the one committed at the Owner-created release tag, which must name the release commit in the checkout and on the Owner's repository (one check, `release_sign.owner_release_key`, for the upgrade tool, the production release gate and a real install; an absent, other or unreadable remote tag fails closed). A real install (`install_instance.py --data-class real`) refuses `--release-pub` and requires the signature.
- **Trust anchor not redirectable; real installs decided by the database (PR93-P1-01, PR93-P1-02; BR-OPS-2, BR-OPS-3).** The Owner-tag check and every git read of the trust anchor run git with no caller-controlled setting (`release_sign.git_isolated`: fixed binary and PATH, no `GIT_*` variable, no system, global, XDG or repository configuration for the remote read, no `url.*.insteadOf`, no replace objects); annotated and lightweight tags both resolve. The installer reads the instance's data class from the database before validating or changing anything: an existing real instance needs the Owner's signed release and trust anchor with or without `--data-class`, an installed instance without a readable valid class is refused (`INSTANCE_CLASS_UNKNOWN`, `INSTANCE_CLASS_UNREADABLE`), and `--bind-owner-sub` on a real instance also needs the release checks and the Owner's signed `BIND_OWNER_IDENTITY` (`release_sign.py authorize-bind`, `--bind-authorization`). New suite `tests/py/run_s4_core32.py`.
- **One migration inventory (PR86-C02; BR-OPS-4).** The runner, the upgrade tool and the release manifest use the same inventory (only `<4 digits>_<name>.sql`, no version twice); the runner checks the manifest's hashes on the bytes it applies (`--manifest`).
- **SIN detector specification signed (PR86-C03).** `spec/sin-detector` is part of the executable source listed in the manifest.
- **Regression provenance (PR86-C04; BR-OPS-3).** Records state whether the tested tree was clean (from each server's BR run: commit and `git status`); the release gate accepts clean records only; `.gitignore` covers the `node_modules` links of the test runs.
- **BR gate per variant (PR86-C05; BR-GEN-7).** The registry names each leaf's required variants; the gate requires exactly one result per leaf and variant, treats a register entry without a result as stale, and passes an empty register when every variant passes.
- Release string V2.0-R02; Worker range unchanged (core 0109, extension 9088–9089).
- **Operator actions:** as for V2.0-R01 (`docs/v2/WP14_Production_Upgrade_Runbook.md`), plus: the Owner generates the release-signing key and its public key is committed before the candidate's final regression; the Owner creates the tag `V2.0-R02` on that commit. Key generated by the Owner on their own machine on 2026-12-19 and its public key committed (`release/release-signing.pub`, key id `a89114cfe751c506`) and the manifest signed by the Owner (`release/manifest.json.sig`); final clean-worktree regression on the tag target `ad168ce` (main after PR #94) green on PG16 C, PG17 C and PG17 ICU (records `EVIDENCE/regression/2026-12-20_ad168ce_*`); tag and deployment not done; production stays on V1.0-R24.

## V2.0-R01 — 2026-12-19 (tag on `d30bde2`; not deployed)

Business Requirements V2.1 (confirmed by the Owner 2026-12-16), work packages WP1–WP14 of `docs/v2/Draft05_Implementation_Plan.md` on PR #86. Follows V1.0-R24 (production, `a79e7a9`, schema 9060); the *Unreleased* list below holds V1.0-R04 to R24. Each change names its requirement; the implementation notes are in `docs/v2/`. Issues fixed: none cited; the release names its BR ids instead (release gate `traceability`, PR86-F09).

- **Account identity (WP1, 9061; BR-ACC-2, BR-ACC-3).** Institution, currency and last four are a candidate key, never unique; account references keep their history (replacement, supplementary); resolution answers MATCHED, NO_MATCH or AMBIGUOUS without disclosing account ids.
- **Net worth and Unresolved Funds (WP2, WP3; 9062, 9063).** RP-01 with the §4.2 presentation; transfer sides in any order: a movement not yet classified, or the first side of a transfer, is held in Unresolved Funds (never income or expense) until resolved, fully or in part; RP-15, provisional net worth.
- **Intake (WP4; 9065, 9066, 9068, 9069).** Source-row identity and receipts (BR-IN-5), batch confirmation with approval binding (BR-AI-1, BR-INT-4), bulk intake of many statements in one batch (CR-01: opening and closing balances checked per statement, unreadable files reported), one approval scope per set (Owner decision 2026-12-16).
- **Read-only mail (WP5, 9083; BR-IN-6).** Mail intake records and the skill `balnexa-mail-intake`; Balnexa never moves or sends mail. Legacy mail fetch retired in 9086.
- **Tax (WP6; 9072–9074).** Distributions, return of capital and income slips, RP-16, the tax document index, filing on arrival and the tax package (CR-06, D9), RP-17.
- **Company movements, loans and currency (WP7, WP8; 9064, 9067, 9070, 9071).** Currency conversion and position, FX contexts, tax cost pools, ownership view.
- **Reports (WP9; 9075–9079).** The RP-01…RP-18 catalog through one surface, saved reports with stale dependencies, R34 as an optional view, recurring charges and RP-20 (CR-07, D5).
- **Federation and consent (WP10; 9080–9082).** AI consent subsets by document class and taxpayer, optional read-only federation, configurable CRA feature groups.
- **Backup and restore (WP11, 9084; BR-BKP-1…6).** Latest-only retention, encrypted backups in Drive, restore drills; the scheduled workflow is not activated.
- **PWA (WP12, 9085; CR-03, CR-05, D8).** Field rules checked while typing and on the server, style B screens, offline quick entry, the logo.
- **Host and lifecycle (WP13; 9086–9088).** Database invariants, queue watch, AI-ENTRY compatibility, data-class binding, release gates, runtime instructions as a Google Doc, skill copies, AI work sessions and the operating log, the clean start with four separate Owner authorizations.
- **Release (WP14, 9089; BR-OPS-2, BR-OPS-3, BR-OPS-4, BR-RST-2).** The SIN guard on whole commands (a SIN in an extract description was stored before), SIN detector v1.1.3 (provider ids exempt only under the named Drive and mail id fields, and an exempt value still refused when a SIN label stands next to a nine-digit run; standalone UUID record ids are not read as SINs, in commands or operating-log entries), a field-aware note guard (a note, reason, comment, remark or summary holding a phone number, street address, postal code or account-number-shaped run is refused), payment methods and networks refused as accounts (BR-ACC-1), the production upgrade record and `deploy/upgrade_release.py` (the first upgrade is one transaction under a write freeze of the business tables, with the Owner's PRODUCTION_DEPLOY as a statement signed with the release-signing key and bound to release, commit, manifest, instance and the pre-upgrade backup; later upgrades take an in-app PRODUCTION_DEPLOY for that release and instance), a release manifest that lists the executable source, release gates that bind commit, source, manifest, signature and regression records and accept BR identifiers as traceability, the NOT_TESTED register and the BR gate (verdict, summary and exit code agree), the release matrices, the bounded production-release policy (draft) and the upgrade runbook. Final review closure: `docs/v2/PR86_Final_Review_Closure.md` (PR86-F01…F09).
- **Test fix after the merge (main `c502e5d`).** AT-BR-LIFE [upgrade_tool] dates its synthetic PRODUCTION_DEPLOY authorization on the household's local date, which the upgrade tool checks; on a UTC machine it failed from 19:00 to 24:00 Toronto. No product change.
- Migrations: 9061–9089 (forward only; no migration of V1.0-R24 edited). Release string V2.0-R01; Worker range core 0109, extension 9088–9089.
- **Operator actions** (`docs/v2/WP14_Production_Upgrade_Runbook.md`; none done): deploy the V2.0-R01 Worker with `BNX_DATA_CLASS=real`, then run `deploy/upgrade_release.py --first-upgrade` after a verified V1 pre-upgrade backup; activate the scheduled backup (`docs/v2/WP11_Backup_Restore.md`, Activation) and add `OPLOG_APPEND` to its pins; the clean start (`deploy/clean_start.py`) and the first real intake, each after the Owner's authorization in the app.

## Unreleased

- **Account references from the label; last 4 characters in the account form (V1.0-R24 proposed, migration 9060).** An account created in the app without its masked number gets it from its label when the label shows one (for example `••••542A`), so an AI matches its statements to it and does not propose it again (ISS-20261204-041); the app's account form has an optional *Last 4 characters* field. D-9059-1 confirmed; skills of R23 published. `docs/s4/S4_R24_Implementation_Notes.md`.
- **Account references with letters; data-entry rules (V1.0-R23 proposed, migration 9059).** An AI can propose an account whose number ends in letters, such as a brokerage account ending 542A, with or without statements, and name it on a statement (ISS-20261204-036): `account_last4` is four characters, digits or capital letters with at least one digit; a digits-only reference is matched as before. Skills `balnexa-statement-intake` 0.7.0 (the second side of a transfer waits until the first statement is posted, ISS-037; a payment to an account the household does not keep in Balnexa is added as an account or classified as the member says, ISS-038; streaming vs subscriptions, ISS-013), `balnexa-history` 0.5.0 (transfers in rounds), `balnexa-entry` 0.2.0, `balnexa-review` 0.2.3, `balnexa-filing` 0.1.1 (last 4 characters). `docs/s4/S4_R23_Implementation_Notes.md`.
- **SIN detector v1.1.1 (V1.0-R22 proposed, migration 9058).** A statement item's 64-hex `source_fingerprint` is exempt from the SIN guard under a `fingerprint` key, as digests under `hash`/`sha256` keys already were; before, about 1.5 % of fingerprints refused an AI host's read of a draft (ISS-20261204-040). Spec, generator, migration and corpus case r30; Worker, Executor and database read the same spec. `docs/s4/S4_R22_Implementation_Notes.md`.
- **Owner findings in the app (V1.0-R21 proposed, PWA and Worker, no migration).** A T3 step after more than 15 minutes since sign-in says how to recover (ISS-20261125-032); *Not listed?* and every other expandable section look clickable (ISS-033); timestamps are shown in the viewer's time zone with the zone named, CSV keeps the stored value (ISS-034); *AI connections* and the other screens offer an account right after it is created or approved, without a reload (ISS-035). A refused AI reply is reported as `SIN_CANDIDATE_REFUSED` instead of a bare `VALIDATION_FAILED` (ISS-20261204-039, Worker). First pull request reviewed by ChatGPT (Codex): `docs/s4/PR_Review_by_Codex.md`. `docs/s4/S4_R21_Implementation_Notes.md`.
- **One AI connection for both roles (V1.0-R20 proposed, migration 9057).** A connection may hold `finance.draft` and `review.write` together, so one Balnexa connector per AI host serves entering and reviewing (claude.ai allows one connector per address); the connection that prepared a draft still never records its verdict. Skill `balnexa-review` 0.2.2. `docs/s4/S4_9057_Implementation_Notes.md`.
- **Findings of the live reviewer test (V1.0-R19 proposed, migration 9056).** `sys.whoami` also returns `project_id` and `data_class`, so an AI host can tell the test instance from the household's (ISS-20261124-028); `fin.draft.list` orders a transaction draft by its date (ISS-20261124-029); `reviewable_by_me` is described as the member's line review in the app (ISS-20261124-030). Skills `balnexa-review` 0.2.1 (a wrong classification in a draft waiting for approval is HIGH; a missing original is INFO; ISS-20261124-031), `balnexa-statement-intake` 0.6.1, and new `balnexa-filing` 0.1.0 (W5). `docs/s4/S4_9056_Implementation_Notes.md`.
- **Installer `--data-class real` (roadmap #10, O-8).** `deploy/install_instance.py` writes the data class it is given (`synthetic` by default, `real` for the household's production instance) instead of always `synthetic`.
- **The scope hint names `handoff.read` and `review.write` (V1.0-R18 proposed, Worker only).** ChatGPT requests exactly the scopes in the `WWW-Authenticate` hint, so its consent screen did not offer `review.write` and the reviewer could not record verdicts (ISS-20261124-027). The consent screen still starts `review.write` unticked and refuses it with `finance.draft`.
- **Reviewer verdicts and batch approval (V1.0-R17 proposed, migration 9055; G5).** A reviewer AI with the new scope `review.write` (never with `finance.draft`) records its verdict on the current version of a draft (`fin.review.record`); `fin.draft.list` lists an account's drafts with the verdict. The app's new screen "Approve several drafts" approves, one by one through `approve_plan`, the drafts with no hold and a current reviewer PASS. Skill `balnexa-review` 0.2.0 records the verdict. `docs/s4/S4_9055_Implementation_Notes.md`.
- **The reviewer AI reads drafts (V1.0-R16 proposed, migration 9054).** `fin.draft.get_for_confirmation` becomes a read (`finance.read`, `RC-READ`): a read-only reviewer connection reads a draft before a member approves it, and an AI connection reads every draft of its consented accounts, whoever prepared it (ISS-20261124-026; Owner "A" 2026-11-24). `docs/s4/S4_9054_Implementation_Notes.md`.
- **Skill `balnexa-review` 0.1.0 (candidate).** Read-only review by a second AI (ChatGPT): statements, saved reports, reconciliation explanations and skills; findings by severity, a verdict, review notes as Google Docs in `90-Review-exchange`, problems to the Issue-Log.
- **D-R15-1, D-R15-2 confirmed** (2026-11-23 22:49); R15 live, ChatGPT connected read-only.
- **ChatGPT can register as a client (V1.0-R15 proposed, Worker only).** A client metadata document (CIMD) is accepted when `none` is among the token-endpoint methods it lists, as ChatGPT's document does (it prefers `private_key_jwt`); before, ChatGPT was refused with "Unknown client or unregistered redirect URI" (ISS-20261123-025). The refusal page now names the failed check (`reason: …`). `docs/s4/S4_R15_Implementation_Notes.md`.
- **Records for V1.0-R14.** Owner confirmed D-9053-4..6 and entry file v7; R14 deployed, first AI-run backup VERIFIED and drill PASS (PostgreSQL 17 → 16), recorded in `docs/s4/S4_9053_Implementation_Notes.md`.
- **AI-run backup and restore drill (9053, V1.0-R14 proposed).** Backups in the format copy/1 (COPY inside the backup snapshot), encrypted to the K2 keys and kept in Drive `40-Exports`; lease and completion as `bnx_worker` (job identity `ai-runtime`); drills restore into an isolated database and compare the header facts. `tools/s4/ai_backup.py`; the installer gives `bnx_backup` a password (roadmap #8, OD-BKP-B).
- **Records for V1.0-R13.** Owner confirmed D-9052-1..3; R13 deployed and verified (ISS-20261122-024 fixed); skills `balnexa-statement-intake` 0.6.0 and `balnexa-reconcile` 0.1.1 published.
- **Reconciliation after a correction inside a statement period (9052, V1.0-R13 proposed).** A corrected entry and its reversal are left out together when reconciliation lists ledger movements, so only the replacement is reported and the findings close the difference; Match source rows no longer offers a reversal (ISS-20261122-024). Skill `balnexa-reconcile` 0.1.1. Owner confirmed D-9051-1..4.
- **Transfers between two accounts that both get statements are counted once (9051, V1.0-R12 proposed).** The second statement's line names the transfer journal the first statement posted; posting it again is held (V-14). Entries posted through an approved draft can now be matched (ISS-20261122-023). A correction carries a statement row's link to its replacement, and the replacement may carry its own type (ISS-020, -022). Skills `balnexa-statement-intake` 0.6.0 and new `balnexa-reconcile` 0.1.0 (W3).
- **No double counting inside a statement's period (9050, V1.0-R11 proposed).** A transaction or transfer draft dated inside the period of a statement draft of an account it touches (waiting, approved or posted) is held (V-14 `HOLD:COVERED`), and a direct posting there is refused (`COVERED_BY_STATEMENT`); the statement already holds every transaction of its period (ISS-20261122-018). R09 counts an account that opens later as 0 at its opening and closing, with the warning `BALANCE_BEFORE_OPENING`, instead of leaving the whole currency unavailable (ISS-20261122-019). Skills `balnexa-entry` and `balnexa-reports` 0.1.1.
- **Skills balnexa-entry 0.1.0 (W2) and balnexa-reports 0.1.0 (W4).** One-off entries (cash, card and bank, transfers) with a statement-coverage check before submitting; questions and periodic reports from the read tools, saved with a tool-call appendix in `40-Reports`. Live-tested on V1.0-R10 (`docs/s4/S4_Skill_balnexa-entry_0.1.0_Live_Test.md`, `docs/s4/S4_Skill_balnexa-reports_0.1.0_Live_Test.md`). Owner confirmed D-9049-1..5; statement-intake 0.5.0 and entry 0.1.0 published.
- **Statement records, matched hand entries, AI connection accounts (9049, V1.0-R10 proposed).** Approving a statement now keeps the statement, one source row per line and each line's link to its journal (back-filled for statements already approved), so F6, F7 and R31 see statements (ISS-20261122-016). A statement line can stand for an entry already made by hand (`matches_journal_id`, check V-13), so the purchase is counted once (ISS-014). Members add accounts to an AI connection in Settings → AI connections (ISS-015). Skill `balnexa-statement-intake` 0.5.0.
- **Approval of account proposals no longer refused at random (9049, F-SIN-3).** The commands an approval runs use idempotency keys without the digits of the proposal id, so the SIN guard does not read the UUID as free text; about 0.2% of proposals could never be approved before.
- **R0 interim amendment and Issue-Log (OD-GOV-1).** `governance/R0-BALNEXA-INTERIM-AMENDMENT.md` (generation R0-G01, no entries) carries Owner-approved overrides of one clause of a skill, the entry file, the runbook or a design document between releases. Problems found in use go to the household's private, append-only Issue-Log (`BALNEXA-ISSUE-LOG`); GitHub Issues stay the public record. Design: `docs/s4/R0_and_Issue_Log_Design.md`. Entry template: read order Entry → R0 → skills, new §8. Skills `balnexa-statement-intake` and `balnexa-history` 0.4.0: report problems to the Issue-Log. No code or database change.
- **Draft state says what it means (9048, F-LIVE-10).** `fin.draft.get_for_confirmation` returns `approved_at`, `posted`, `posted_ledger_version`, `posted_at`, `superseded_by`, `awaiting_approval` and `state_meaning`. The MCP text fallback and the card offer the approval link only for a version that waits for approval; otherwise they state its meaning (for example "Approved and posted"). Skill `balnexa-statement-intake` 0.3.3: report states as the tool states them; a period already entered is not submitted again.
- **Approval banner (OD-LIVE-4).** After Approve, the button becomes a banner ("Approved … — posting…") that follows the plan until it reads "Approved and posted (ledger version N)"; a draft that no longer waits for approval shows its banner instead of a disabled button, and Withdraw is offered only while the draft can still be withdrawn. Release string V1.0-R09 (proposed).
- **Statement check that stores nothing (9047, F-LIVE-9).** New MCP tool `fin.draft.check_statement`: the checks of `fin.draft.create_statement` with the same arguments, without a draft, audit entry or idempotency record. Skill `balnexa-statement-intake` 0.3.2: check first, then submit once; ask which account paid instead of picking one.
- **Merge of account proposals no longer refused at random (9047, F-SIN-2).** The merge target is audited as `merge_into_id`, so the SIN guard does not read its UUID as free text.
- Release string V1.0-R08 (proposed).
- **Line review guard (F-LIVE-8).** Lines the AI marked for review are highlighted with a note, every line shows its type, and ticking Reviewed without changing the category asks for a second Save with a warning (a card payment needs the paying account, not an expense). Release string V1.0-R07 (PWA only; no migration).
- Skill `balnexa-statement-intake` 0.3.1: ask for the paying account before submitting a card payment or transfer; never park it under a category.
- **Holds say where (9046, F-LIVE-1).** `validation_result` texts name the figures (V-04, ledger sign), the line numbers (V-09) and the line, date and opening date (V-12); hold codes unchanged. The draft screen lists each hold as a sentence.
- **Line review of statement drafts (9046, F-LIVE-2, G3).** On the draft screen of a statement, a member who may post to the account picks a category or the other account (card payment, transfer) per line and ticks Reviewed; saving makes a new version for approval (`cmd_review_statement_items`, PWA only). Dates, amounts and descriptions stay the statement's.
- **Starting balance amount (F-LIVE-5).** The catalog generator reads `bnx.dec` keys, so **Set starting balance** has its amount field, also for existing accounts.
- Skills `balnexa-statement-intake` and `balnexa-history` 0.3.0: card sign example, submit once, check the other account of a transfer, transfer openings in history.
- Runbook: release order for one migration; open AI conversations keep their old tool list (F-LIVE-6).
- **Default categories (9045, OD-CAT-1).** 89 built-in categories in two levels, English and Chinese, modelled on common household finance software; added on upgrade and by the installer, never duplicating a member's own category. Quick Entry and Set up accounts show "Parent › Child".
- **Accounts from statements (9045, OD-ACC-1, two-step approval).** New MCP tool `fin.account.propose_from_statement`: the AI proposes an account read from a statement; the member approves it on Review, which also sets the opening balance from that statement and lets the AI connection see the account; the AI then submits the statement. An AI connection sees only its own proposals; an existing account is refused without naming it.
- **Draft screen.** Account, statement header and the name of every line's account or category (also in the MCP result).
- Cash and other-asset accounts are created without an institution (was refused as "Please check the field: ?").
- Skills `balnexa-statement-intake` and `balnexa-history` 0.2.0.
- **Claude can connect (9044).** Claude's custom connector identifies itself with a Client ID Metadata Document, `https://claude.ai/oauth/mcp-oauth-client-metadata`, which was not allowlisted, so the first real connection stopped at "Unknown client or unregistered redirect URI". 9044 allowlists it and adds Claude's announced `claude.com` callback. The 401 scope hint now names `finance.draft`, because Claude requests exactly the hinted scopes; the consent screen still starts with drafting unticked. Tests AT-AIH-06c, BB-OAUTH-03 (claude.com), UT-BIND-01.
- **Skills: index, entry template and life cycle** (AI-first design §5). `skills/README.md` describes the three copies of a skill (this repository, the household's data folder, the member's AI account) and the life cycle candidate → active → retired. `skills/INDEX.csv` records version, status, size and SHA-256 per skill; `tools/s4/skill_index.py --check` (in CI) refuses a stale row, a malformed skill or an instance detail in a generic skill. `skills/BALNEXA-AI-ENTRY.template.md` is the template of the entry file an AI reads first in the data folder. Skills `balnexa-statement-intake` and `balnexa-history` 0.1.0 (candidates).
- Data folder convention: `40-Reports/<year>/<month>/` for AI reports (OD-IO-4), `50-Skills` and the entry file (§7). Input and output design OD-IO-1..5 recorded in `docs/s4/OWNER_DECISIONS_2026-11-16.md`.
- Runbook: the installer's secrets file nests the Worker connection strings under `runtime`; extract that object before `wrangler secret bulk`.
- Migrations: 9044–9049. Release string V1.0-R10 (proposed; the Owner decides). V1.0-R04 to R09 are deployed on the test instance but not published.
- **Operator action:** deploy the Worker first, then migrate (one migration per step, no gap).

## V1.0-R03 — 2026-11-17

- **AI-first statement intake, database part (9043).** The AI submits a statement as printed, with its period, opening and closing balances and every line (`fin.draft.create_statement`). The database checks it: opening + lines = closing, duplicates, coverage, continuity with the previous statement (V-11), and the opening anchor (V-12). A member approves it in the PWA. New read tools for the AI: `fin.statements.chain` and `fin.ledger.accounts`. A member can explain a gap or a balance break (PWA). Design: `docs/s4/S4_AI_First_Workflows_Design_2026-11-16.md`.
- V-12 holds a plan with an item before the opening anchor, before approval. Before this change, the posting worker refused it after approval.
- Migrations: 9043.
- **Operator action:** deploy the Worker first, then migrate to 9043.

## V1.0-R02 — 2026-11-16

First release under the release naming of 2026-11-16: `V<major>.<minor>-R<nn>`. R counts releases, and V changes only when the Owner decides on a larger functional step. Releases up to 0.9.9-p2 keep their old names.

- **Idle cron ticks no longer touch the database** (#52). The cron handler decides from KV first and runs the binding check only on a tick that will read the database (work hinted, or a backstop tick every 3 hours). Before, the binding check queried the database on nearly every one-minute tick, so a Neon compute never suspended: about 6 CU-hours a day at 0.25 CU, which uses up the Free plan's 100 CU-hours per project in about 16 days. New test BB-PLAN-03.
- Migrations: none. Schema range unchanged.
- **Operator action:** deploy the Worker.

## 0.9.9-p2 — public issue record

- **Public issue record.** The GitHub issue forms are: problem report, wrongly refused (SIN or card-number guard), idea, question. Blank issues are off.
- **Private reports.** Security reports go through private vulnerability reporting (`SECURITY.md`).
- **Labels.** The label scheme is in `.github/labels.json`, applied with `tools/s4/sync_labels.py`. Each release has one milestone.
- **Privacy guard for issues.** `issue-guard` redacts a SIN-like or full card number from new and edited issues and comments, and labels the issue `privacy:redacted`.
- **PWA.** Settings shows the version and links to the problem form, with the release prefilled.
- Migrations: none. Schema range: 9041–9042, unchanged.
- **Operator action:** deploy the Worker. The PWA shell cache name changes, so browsers load the new Settings screen.

## 0.9.8-p2 — card-number detector v1.1.0 (OD-PAN-1)

- Any 16–19 digit number that passes the Luhn check counts as a card number, whatever its prefix. Debit prefixes differ by bank.
- Storage object generations (`generation`, `object_generation`) are exempt by key.
- Migration 9042.

## 0.9.7-p2 — card-number guard (D-PAN-1)

- A full card number is never stored. Commands, audit entries and staged results that hold one are refused with `PAN_CANDIDATE`, and index records keep the last 4 digits.
- The repository is scanned in CI.
- Migration 9041.

## 0.9.6-p2 — NULL-guard sweep (L-R2-1)

- Fixes 15 places where a missing, null or empty field was accepted. Examples: import plans without dates, members with an empty name, backups without retention.
- The sweep tool and its dispositions are kept.
- Migration 9040.

## Earlier releases

| Release | Migration | Change |
|---|---|---|
| 0.9.5-p2 | 9039 | G0 remediation R2: NULL-safe guards |
| 0.9.4-p2 | 9038 | G0 remediation: collation independence |
| 0.9.3-p2 | 9037 | Output schemas, part 8 |
| 0.9.2-p2 | 9036 | Output schemas, part 7 |
| 0.9.1-p2 | 9035 | Output schemas, part 6 |
| 0.9.0-p2 | 9034 | Output schemas, part 5 |
| 0.8.9-p2 | 9033 | Output schemas, part 4 |
| 0.8.8-p2 | — | PWA account setup screen |
| 0.8.7-p2 | 9032 | Curated MCP output schemas and signed releases |
| 0.8.6-p2 | 9031 | MCP tool descriptions |
| 0.8.5-p2 | 9030 | Audit subject keys of corrections |

For releases before 0.8.5-p2, see `git log` and `docs/s4/S4_Migration_Register_Addendum_9017_9032.md`.
