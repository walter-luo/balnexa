<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# Production upgrade runbook: V1.0-R24 → V2.0-R02, clean start, first real intake (WP14)

Sections 0 to 5 describe the in-place upgrade from V1.0-R24. It was not used: production was installed fresh at V2.0-R02 on
2026-12-21. **For V2.0-R03 use section 8, for V2.0-R04 section 9.**

Status: **Proposed** (2026-12-18; for V2.0-R02 since 2026-12-19, PR86-C01…C05). Nothing here has been done. Every step that touches production needs the Owner's explicit
authorization first (project rule; BR-RST-2: the archive move, the reset, the production deployment and the first real-data
intake are four separate authorizations). Claude prepares, runs and verifies the steps after each authorization and gives
the Owner the screen steps when the Owner must act (BR-OPS-1).

Tools: `deploy/upgrade_release.py` (9089), `deploy/clean_start.py` (9088), `tools/s4/release_gate.py`, the V1 AI-run backup
(`tools/s4/ai_backup.py`, V1.0-R14) and the BR runner. Tests of this procedure: AT-BR-LIFE `upgrade`, `upgrade_tool`,
`rollback`, `gates`; AT-BR-S13 (clean start); AT-BR-S12 (restore).

## 0. Order and who acts

| # | Step | Who | Authorization |
|---|---|---|---|
| 1 | Review of PR #86 by ChatGPT; Owner decides the merge | Owner | merge |
| 2 | Tag `V2.0-R02` on the commit that holds the Owner's public key (`V1.0-R24` on `a79e7a9` exists since 2026-12-19) | Owner, on GitHub (Claude cannot create tags) | the Owner's own act: the tag is the production trust anchor (PR86-C01) |
| 3 | Release gate, target `production` (again with the signed authorization after step 4) | Claude | — (read-only) |
| 4 | Pre-upgrade backup and restore drill on production (V1 tooling); the Owner then signs the authorization naming that backup | Claude, then the Owner | the Owner's go-ahead for the production window, in words, before the backup |
| 5 | Deploy the V2.0-R02 Worker, run the upgrade, post-upgrade checks | Claude | **PRODUCTION DEPLOY**: the Owner's signed authorization file (section 2, step 4), recorded by the tool as the release-candidate authorization |
| 6 | Activate the scheduled backup (WP11 activation list) | Owner and Claude | separate (new OAuth client, ops repository) |
| 7 | Clean start: plan, archive, reset | Claude | **ARCHIVE_MOVE**, then **RESET**, each recorded by the Owner in the app |
| 8 | First real intake | Owner and AI host | **FIRST_REAL_INTAKE** recorded in the app |
| 9 | Go-live record (BR-RST-3) | Claude | — |

## 1. Before the window

- PR #86 merged by the Owner; CI green on the merge commit.
- `tools/s4/release_gate.py --candidate <file>` with `target: production`, `data_class: real`, the regression records of the
  merge commit (PostgreSQL 16 C, 17 C, 17 ICU), `rollback: {previous_release: V1.0-R24, procedure:
  docs/v2/WP14_Production_Upgrade_Runbook.md#5-rollback}`, the daily-log entry, and `owner_authorization: {file: <the
  signed authorization>}`. Every gate must be `ok`. The gate recounts each regression record from its raw outputs and
  requires every suite of the tree for each server.
- The Owner's release-signing key (once): on the Owner's own machine, `python3 tools/s4/release_sign.py keygen --private
  <path outside the repository> --public release/release-signing.pub`; Claude commits the public key (a reviewed change)
  before the candidate's final regression, and the Owner creates the release tag on that commit. The private key never
  leaves that machine. The upgrade tool, the production release gate and a real install trust only this key as committed
  at the Owner's tag (`release_sign.owner_release_key`; PR86-C01): there is no option to name another key, the tag must name the
  release commit in the checkout and on the Owner's repository (`RELEASE_TAG_MISSING`, `RELEASE_TAG_MISMATCH`,
  `RELEASE_TAG_UNVERIFIED`), and the key file must be the committed one (`RELEASE_KEY_MISSING`, `RELEASE_KEY_MISMATCH`). The
  machine that runs the upgrade, the release gate or a real install needs read access to github.com for the tag check.
  That check runs git with no caller configuration (PR93-P1-01: a fixed git binary and PATH, every `GIT_*` variable
  dropped, no system, global, XDG or repository configuration for the remote read, no `url.*.insteadOf`, no replace
  objects, no TLS trust override), so it reads github.com itself or fails closed (`RELEASE_TAG_UNVERIFIED`): a machine
  whose HTTPS goes through an inspecting proxy that the system trust store does not trust cannot pass it. The installer
  decides the class from the database before anything else (an existing real instance always needs these checks, with or
  without `--data-class`; binding the Owner there needs `--bind-authorization`, see `docs/s4/M0A_Deployment_Runbook.md`
  step 6).
- The Owner signs the manifest on that machine (`release_sign.py sign --private <key>`; the `.sig` file is committed). The
  manifest lists every migration and every executable source file of the release with its SHA-256
  (`release_manifest.py --write`; `release_sign.py check-source` compares a tree with it); the upgrade tool refuses an
  unsigned manifest (`RELEASE_UNSIGNED`), a tree whose source differs (`SOURCE_MISMATCH`; the SIN detector specification is
  part of it, PR86-C03), a migration directory that differs or holds anything but `<4 digits>_<name>.sql` files with
  distinct versions (`RELEASE_MISMATCH`; the runner applies exactly the manifest's files, PR86-C02) and a checkout of another
  commit (`COMMIT_MISMATCH`), before it connects.
- The PRODUCTION_DEPLOY authorization is signed after the pre-upgrade backup (section 2), because it names that backup.
- `run_br_acceptance.py --gate` on the merge commit: the provider cases in `tests/br/not_tested_register.json` must be
  accepted by the Owner (or closed) first.
- The Worker binding `BNX_DATA_CLASS=real` is prepared for the V2 deployment (WP13: without it the V2 Worker fails closed).

## 2. Pre-upgrade backup (production, schema 9060)

1. Run the V1 AI-run backup (`tools/s4/ai_backup.py`, format copy/1, encrypted to the K2 keys, Drive `40-Exports`) and its
   restore drill into an isolated database. Both must be recorded: `outcome = VERIFIED` and a restore drill `PASS` of that run.
2. Run `python3 deploy/upgrade_release.py --dsn "<migrator DSN>" status`: before 9089 it shows the instance uid and the
   latest verified backup (run id, ledger version, drill). No posting may happen between the backup and the upgrade
   (production is frozen until go-live, BR-RST-3; the Worker is fail-closed from step 3.1 on), and the upgrade itself locks
   the business tables against writes while it checks and migrates.
3. One VERIFIED backup is kept per local date (household time zone; a second one that day is refused,
   `DUPLICATE_LOCAL_DATE`). If a VERIFIED backup is already recorded today, it is the pre-upgrade backup when its drill
   passed and nothing was posted since (the tool checks the ledger version and every business table); otherwise upgrade on
   another day.
4. The Owner signs the PRODUCTION_DEPLOY authorization on the machine that holds the key: `release_sign.py authorize
   --private <key> --release V2.0-R02 --commit <merge commit> --instance <instance uid> --backup <backup run id>
   --valid-days 14 --out <file outside the repository>`. The statement binds the release, the commit, the manifest's
   SHA-256, the production instance and this backup, with its dates; it holds no household value. It is dated on the signing machine's date and the tool checks it against the household's local date, so sign on a machine set to the household time zone (a machine on UTC dates it a day ahead in the Toronto evening, and the tool refuses it as `FIRST_UPGRADE_AUTHORIZATION_MISMATCH` until the next local day). The Owner gives Claude the
   file (Drive or the thread); it is the PRODUCTION DEPLOY authorization of step 5 of the overview.

## 3. Upgrade

1. Deploy the V2.0-R02 Worker (`apps/worker`, release.js range core 0109, extension 9088–9089). From now until the
   migration ends the Gateway answers 503 `BNX_BINDING_MISMATCH` except `/api/v1/health` (fail closed; the quiet window).
2. Run, as the migrator identity:

   ```
   python3 deploy/upgrade_release.py --dsn "<migrator DSN>" --release V2.0-R02 --commit <merge commit> \
       --first-upgrade --authorization <the Owner's signed authorization file> [--lock-timeout 15s]
   ```

   The tool refuses, before it connects, a release whose manifest, migrations, source, commit, tag, key or signature do not
   match (`RELEASE_MISMATCH`, `SOURCE_MISMATCH`, `COMMIT_MISMATCH`, `RELEASE_TAG_*`, `RELEASE_KEY_*`, `RELEASE_UNSIGNED`). Then, in ONE transaction: it locks every
   business table (the business class of migration 9088, read from the verified release) against writes
   (`PRE_UPGRADE_FREEZE_TIMEOUT` when a writer holds it past `--lock-timeout`); under the lock it refuses an authorization
   that does not verify with the Owner's key committed at the tag (`FIRST_UPGRADE_AUTHORIZATION_INVALID`) or names another release,
   commit, manifest, instance or backup, or is outside its dates (`FIRST_UPGRADE_AUTHORIZATION_MISMATCH`); a backup that is
   not the one the authorization names and the latest verified one, whose ledger moved on, or after which any business table
   changed (`PRE_UPGRADE_BACKUP_STALE`: compared with the backup's header facts); a backup without a PASS drill
   (`PRE_UPGRADE_BACKUP_UNVERIFIED`). It applies 9061…9089, records the run (`RELEASE_CANDIDATE`) and the used
   `PRODUCTION_DEPLOY` authorization, closes it COMPLETED at head 9089 with the audit chain intact, and commits. Any refusal
   or failure rolls all of it back: the schema stays at 9060, nothing is recorded, the authorization is not used.
3. A run that failed: fix the cause and run the same command again with the same authorization file (nothing of the failed
   run remains). The tool answers `UP_TO_DATE` only when the schema is at 9089 and a COMPLETED run of V2.0-R02 exists; a
   schema at 9089 without one (`FIRST_UPGRADE_UNRECORDED`) was migrated without the tool: restore the pre-upgrade backup.
4. Later releases (V2.0-R03 on): the Owner records PRODUCTION_DEPLOY in the app for that release
   (`pwa.record_owner_authorization`, field `release`); it is valid on this instance only and is consumed by
   `bnx.release_upgrade_begin`. The later upgrade is one transaction as well (section 8): a failure leaves nothing behind and
   does not use the authorization.
5. From migration 9096 on, the result has a field `statistics`: the planner statistics are refreshed after the upgrade is
   committed. `REFRESHED` is the normal answer. `FAILED: ...` does not undo the upgrade and does not change data; run the same
   command again (it answers `UP_TO_DATE` and refreshes again). Without the refresh the app can be slow
   (`Balance_Performance.md`).

## 4. Post-upgrade checks (all must hold; any failure starts section 5)

- `upgrade_release.py status`: one run, `COMPLETED`, 9060 → 9089, authorization `USED`.
- Ledger fingerprint, ledger version, journal count and instance identity equal to the values before the upgrade (the same
  queries as AT-BR-LIFE `upgrade`); `bnx.audit_verify()` = 0; `config_status` AI-ENTRY compatible.
- `/api/v1/health` and `sys.whoami` answer with data class `real`; the 19 reports answer (`fin.reports.*`).
- No account on an institution of kind `payment_method` or `payment_network` (9089 refuses new ones and leaves existing
  rows as they are): `select count(*) from bnx.account a join bnx.institution i on i.id = a.institution_id
  where i.kind in ('payment_method', 'payment_network')` = 0; otherwise the Owner decides how to reclassify them (BR-ACC-1).
- Daily-log entry with the run id and the checks.

## 5. Rollback

When: a post-upgrade check fails, or the Owner asks for it before the clean start. Needs the Owner's authorization (it is a
restore into production).

1. The Gateway stays fail closed (the V2 Worker does not serve 9060; the V1 Worker does not serve 9089).
2. Restore the pre-upgrade backup of step 2 into a **new** database prepared at exactly the V1.0-R24 migrations (bootstrap,
   runner `--upto 9060`, the generated restore preamble; the restore refuses a target that holds data,
   `RESTORE_TARGET_NOT_EMPTY`). The alternative rollback point is Neon's own history of the production branch, within the
   restore window of the plan in use.
3. Check the restored database: ledger fingerprint, ledger version, journal count, identity and head 9060 equal to the
   pre-upgrade record; `audit_verify` = 0.
4. Point the binding to the restored database and redeploy the V1.0-R24 Worker (tag `V1.0-R24`).
5. Record the failure (the tool prints the step and the error; a failed upgrade leaves no run in the database) and the rollback
   in the daily log; open an issue with made-up values only.

Tested by AT-BR-LIFE `rollback` (a household on the production migrations is dumped, upgraded, restored into a new
database at 9060: fingerprint, version, journals, identity and head equal, chain intact; the production Worker serves the
restored head and not the upgraded one, the release's Worker the reverse).

## 6. Clean start (after the upgrade; WP13)

1. `clean_start.py plan`: every table classified, the final archive (latest VERIFIED backup with a PASS drill, business
   tables equal to now), no blocker. A V2 backup is needed here, so the WP11 scheduled backup (step 6 of the table) or a
   manual V2 backup run comes first, on a later local date than the pre-upgrade backup of section 2 (one VERIFIED backup
   per local date).
2. Owner records `ARCHIVE_MOVE` in the app; `clean_start.py archive --root <data root> --mode move|verify`.
3. Owner records `RESET`; `clean_start.py reset --confirm <database name>` (at least 20 minutes after a backup firing).
   From schema 9092 it refuses `CLEAN_START_BUSY` when another session keeps a table in use for 15 seconds (run it again) and
   `FINAL_ARCHIVE_STALE` when something was posted since the final archive (new backup and drill first). Before 9092, stop all
   writes first (GOLIVE-R02-01).
4. Dry-run checks of BR-RST-1: zero old business rows and markers, valid configuration, tools work.

## 7. First real intake and go-live

1. Owner records `FIRST_REAL_INTAKE` in the app; the hold trigger refuses real intake before it.
2. The first real batch is read by the AI host and approved by the Owner in the app.
3. Go-live is recorded in the daily log with the date (BR-RST-3).

## 8. Upgrade of an instance that runs V2.0-R02 (to V2.0-R03: 9089 → 9094)

Status: **Deployed** for the first household on 2026-12-23 (record: `V2.0-R03_Release.md`, "Production upgrade"). The Owner authorizes
each window; the reasons are in `V2.0-R03_Release.md`.

The instance was installed at V2.0-R02 (`deploy/install_instance.py`), so it has no upgrade run. The tool of V2.0-R03 accepts
that (`installed_unchanged`); the tool of V2.0-R02 refused it (`FIRST_UPGRADE_UNRECORDED`). Never re-run the installer to
apply migrations: it checks neither the backup nor the authorization, and afterwards the tool refuses the instance.

Run the tool and the release checks on Linux or WSL (native Windows has no POSIX git path: `RELEASE_TAG_MISSING`).

The upgrade is ONE transaction (R03-02): the tool locks every business table against writes, checks the backup, its drill,
the business data and both authorizations under those locks, applies the five migrations, closes the run and commits. Until the
commit every other session sees 9089; no state between 9089 and 9094 is ever visible.

| # | Step | Who |
|---|---|---|
| 1 | Independent review passed; merge; manifest signature; tag `V2.0-R03`; CI and the three regression records on the release commit | Owner; Claude checks |
| 2 | Go-ahead for the window, in words. It covers steps 3 to 10 and names the way back below | Owner |
| 3 | Stop the backup schedule. Take a VERIFIED backup and a PASS restore drill of exactly that backup (one VERIFIED backup per local date: if today's exists, drill that one). No posting, import or setting change after it. Note `status` (instance uid, backup run id), the ledger fingerprint, ledger version, journal count, identity and the running Worker's version id | Claude |
| 4 | The same authorization in two places, both after the backup. (a) On the machine with the key, for the release gate: `release_sign.py authorize --private <key> --release V2.0-R03 --commit <tag commit> --instance <instance uid> --backup <backup run id> --valid-days 14 --out <file outside the repository>`. The upgrade tool reads the same file in step 8 and accepts only the backup it names. (b) In the app, also for the upgrade tool: record PRODUCTION_DEPLOY for `V2.0-R03`. The app cannot record it while it answers 503, so this comes before step 7. The database allows one available authorization at a time | Owner |
| 5 | Release gate with `target: production`, `data_class: real` and the file of step 4 (`owner_authorization.file`): verdict PASS. Then `upgrade_release.py … status`: head 9089, no run, `pre_upgrade_backup` current and drilled with the run id of step 3, one AVAILABLE authorization. Stop here if anything differs | Claude |
| 6 | Prepare `wrangler.toml` from the running configuration, not from a fresh render: keep `EXEC_AUDIENCE` and `EXEC_JOBS` (the installer renders neither; without them every backup run gets 401), and add `BNX_FX_FEED = "on"` | Claude |
| 7 | Deploy the V2.0-R03 Worker. **The quiet window starts**: 503 `BNX_BINDING_MISMATCH` except `/api/v1/health` | Claude |
| 8 | `python3 deploy/upgrade_release.py --dsn "<migrator DSN>" --release V2.0-R03 --commit <tag commit> --authorization <file of step 4>` (no `--first-upgrade`). It waits for a backup that is being recorded and refuses when the latest verified backup is not the signed one (R03-N03). `UPGRADED`, 9089 → 9094. **The quiet window ends** | Claude |
| 9 | Checks, before anybody enters anything: `status` shows one run COMPLETED (APP) with its `installation` facts and the authorization USED; journal count and identity equal the notes of step 3; the ledger version is one higher, because 9093 sets the default tax tags in one ledger version, and the ledger fingerprint, which includes the version, equals the noted one when it is computed with the noted version; `bnx.audit_verify()` = 0; health and `sys.whoami` (data class `real`); every report of the catalog answers (one call at a time, see UPG-R03-02); the first Bank of Canada download on the next backstop tick | Claude |
| 10 | Backup repository: move `BNX_RELEASE_REF` to the release commit and remove the User-Agent wrapper; one manual run on the next local date (one VERIFIED backup per local date) with its drill; then the schedule on again | Claude |
| 11 | Daily-log entry with the run id and the checks. The window is closed; entries may start | Claude |

What the tool's acceptance of an instance without an upgrade run proves (R03-11): the instance was created by the installer, no
migration was applied after that, and every applied migration has the release's SHA-256. The run keeps these facts (origin,
instance uid, creation time, newest migration, inventory hash) as the baseline of later checks. They do not prove that no other
copy of the database exists. A copy with the same identity, backup record and authorization is the same instance to the tool, and
that is what makes a recovery from the backup or from the provider's history upgradable. Which copy serves is decided by
the Worker's binding alone: after a recovery, unbind and later delete the copy that is no longer used.

When a step fails:

| Failure | State | What to do |
|---|---|---|
| Steps 3 to 6 (backup, drill, gate, status, configuration) | Production unchanged on V2.0-R02 | Correct the cause and repeat the step. When business data changed or another backup became the latest, start again at step 3 and sign a new file: the statement names the backup. An unused app record stays valid for its 30 days; the Owner withdraws it when the window is cancelled |
| The Worker deployment (step 7) | The database is at 9089 | Put the previous Worker version back (the version id of step 3); the app serves again |
| The tool refuses (`REFUSED …`, exit 2) or fails (`FAILED`, exit 1, `rolled_back: true`), at any migration | The database is at 9089, no run is recorded, the authorization is still AVAILABLE | Put the previous Worker version back. A lock timeout or a lost connection: run step 8 again. A migration that fails needs a corrected release: a new version, signature, tag and authorization |
| The connection is lost during the commit (`rolled_back: false`, `schema_head: null`) | Either 9089 or 9094, decided by the server | `status`: a COMPLETED run means go on with step 9; none means the row above |
| A check of step 9 fails for a configuration reason (401 on `/exec`, a missing binding, the download) | The database is at 9094 and correct | Correct the configuration and deploy the same Worker again. The database is not touched |
| A check of step 9 fails on the data (fingerprint, version other than the expected one, journals, identity, audit chain, a report) | The database is at 9094; the V2.0-R02 Worker does not serve it | Nothing may be entered. Go back, with the Owner's separate authorization: restore the backup of step 3 into a new database at exactly 9089, or take the provider's own history of the minute before step 8; check it against the notes of step 3; bind it; put the V2.0-R02 Worker back |
| The backup run of step 10 fails | Production serves 9094; the newest backup is the one of step 3 | Keep the schedule off, correct the job and run it again. No first real intake before a VERIFIED backup and a PASS drill at 9094 |

**Restoring a backup at 9061 to 9094 (UPG-R03-04).** Applies to every restore in this runbook when the backup holds an account with last
four characters or a managed reference: before the load, run `alter table bnx.account disable trigger t_account_reference_initial` in the
empty target database (as its owner); after the load and before the database is bound, `alter table bnx.account enable trigger
t_account_reference_initial`. Without the first statement the load stops with `LOAD_FAILED`. The first statement is proven by the production
drill of 2026-12-24; the second is NOT_TESTED. The step is dropped when a release carries the fix.

Rehearsed on synthetic households (AT-BR-LIFE): `upgrade_fresh_install` (installed at 9089, every refusal, a failing last
migration, a copy of the same instance, 9089 → 9094, the recorded facts), `upgrade_tool` (a concurrent writer, a lost
connection, failures injected after the record, after the migrations and before the commit, what other sessions see during the
upgrade, a run left open by an older tool) and `rollback` (from V2.0-R02 at 9089: dump, upgrade, restore into a new database at
9089, both Workers' ranges). Not rehearsed: Cloudflare, Neon and the backup repository themselves.

## 9. Upgrade of an instance that runs V2.0-R03 (to V2.0-R04: 9094 → 9160)

Status: Proposed. The Owner authorizes the window. The steps, the way back and who acts are those of section 8, with V2.0-R04, 9094 and
9160 in place of V2.0-R03, 9089 and 9094. What differs:

- Step 1: the regression records belong to the tag commit of V2.0-R04.
- Step 3: the instance now has a completed upgrade run, so the tool follows the rules of a later upgrade. They still need a backup of
  today's data, VERIFIED, and a PASS drill of exactly that backup. The drill of a backup taken at 9094 needs the workaround of UPG-R03-04
  only while the backup repository runs V2.0-R03; the restore program of V2.0-R04 loads such a backup without it.
- Step 6: `BNX_FX_FEED = "on"` stays, with `EXEC_AUDIENCE` and `EXEC_JOBS`.
- Step 7: the V2.0-R04 Worker serves 9150 to 9160 only, so the quiet window runs from its deployment to the end of step 8.
- Step 8: fourteen migrations, 9095 to 9160, in one transaction.
- Step 9: no migration of this release records a ledger version (by reading), so ledger version and fingerprint equal the notes of
  step 3. Compare also net worth, ownership and the balances of every account with figures noted before the window: they must be equal.
- Going back after step 8 means the Worker of V2.0-R03 with a database at exactly 9094.
