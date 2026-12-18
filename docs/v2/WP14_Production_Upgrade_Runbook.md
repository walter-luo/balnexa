<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# Production upgrade runbook: V1.0-R24 → V2.0-R01, clean start, first real intake (WP14)

Status: **Proposed** (2026-12-18). Nothing here has been done. Every step that touches production needs the Owner's explicit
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
| 2 | Tags `V1.0-R24` (on `a79e7a9`, the production release) and `V2.0-R01` (on the merge commit) | Claude, after the merge | covered by the merge decision, or asked separately |
| 3 | Release gate, target `production` | Claude | — (read-only) |
| 4 | Pre-upgrade backup and restore drill on production (V1 tooling) | Claude | the production deployment authorization of step 5 covers it |
| 5 | Deploy the V2.0-R01 Worker, run the upgrade, post-upgrade checks | Claude | **PRODUCTION DEPLOY**: the Owner's signed authorization file (section 1), recorded by the tool as the release-candidate authorization |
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
  <path outside the repository> --public release/release-signing.pub`; Claude commits the public key (a reviewed change).
  The private key never leaves that machine.
- The Owner signs, on that machine: the manifest (`release_sign.py sign --private <key>`, the `.sig` file is committed), and
  the PRODUCTION_DEPLOY authorization: `release_sign.py authorize --private <key> --release V2.0-R01 --commit <merge commit>
  --instance <instance uid from sys.whoami> --valid-days 14 --out <file outside the repository>`. The statement binds the
  release, the commit, the manifest's SHA-256 and the production instance, with its dates; it holds no household value.
  The Owner gives Claude the file (Drive or the thread); it is the PRODUCTION DEPLOY authorization of step 5.
- `run_br_acceptance.py --gate` on the merge commit: the provider cases in `tests/br/not_tested_register.json` must be
  accepted by the Owner (or closed) first.
- The Worker binding `BNX_DATA_CLASS=real` is prepared for the V2 deployment (WP13: without it the V2 Worker fails closed).

## 2. Pre-upgrade backup (production, schema 9060)

1. Run the V1 AI-run backup (`tools/s4/ai_backup.py`, format copy/1, encrypted to the K2 keys, Drive `40-Exports`) and its
   restore drill into an isolated database. Both must be recorded: `outcome = VERIFIED` and a restore drill `PASS` of that run.
2. Note the backup run id. No posting may happen between the backup and the upgrade (production is frozen until go-live,
   BR-RST-3; the Worker is fail-closed from step 3.1 on).
3. One VERIFIED backup is kept per local date (household time zone; a second one that day is refused,
   `DUPLICATE_LOCAL_DATE`). If a VERIFIED backup is already recorded today, it is the pre-upgrade backup when its drill
   passed and nothing was posted since (the tool checks the ledger version); otherwise upgrade on another day.

## 3. Upgrade

1. Deploy the V2.0-R01 Worker (`apps/worker`, release.js range core 0109, extension 9088–9089). From now until the
   migration ends the Gateway answers 503 `BNX_BINDING_MISMATCH` except `/api/v1/health` (fail closed; the quiet window).
2. Run, as the migrator identity:

   ```
   python3 deploy/upgrade_release.py --dsn "<migrator DSN>" --release V2.0-R01 --commit <merge commit> \
       --first-upgrade --authorization <the Owner's signed authorization file> --backup-run-id <run id of step 2>
   ```

   The tool refuses, before anything changes, a release that does not match the manifest (`RELEASE_MISMATCH`); an
   authorization that does not verify with the committed public key (`FIRST_UPGRADE_AUTHORIZATION_INVALID`) or that names
   another release, commit, manifest or instance, or is outside its dates (`FIRST_UPGRADE_AUTHORIZATION_MISMATCH`); a backup
   that is not the latest verified one, whose ledger moved on, or after which any business table changed
   (`PRE_UPGRADE_BACKUP_STALE`: every table that migration 9088 classes as business, compared with the backup's header
   facts, the rule later upgrades get from `bnx.release_upgrade_begin`); a backup without a PASS drill
   (`PRE_UPGRADE_BACKUP_UNVERIFIED`). It applies 9061…9089, then records the run (`RELEASE_CANDIDATE`) and the used `PRODUCTION_DEPLOY`
   authorization, and closes it COMPLETED only at head 9089 with the audit chain intact.
3. A run that stopped half way: run the same command again with `--from-head 9060` (the head it started from) and the same
   authorization file.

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
5. Record the failed run (`release_upgrade_complete … FAILED` is written by the tool when a migration fails) and the rollback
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
4. Dry-run checks of BR-RST-1: zero old business rows and markers, valid configuration, tools work.

## 7. First real intake and go-live

1. Owner records `FIRST_REAL_INTAKE` in the app; the hold trigger refuses real intake before it.
2. The first real batch is read by the AI host and approved by the Owner in the app.
3. Go-live is recorded in the daily log with the date (BR-RST-3).
