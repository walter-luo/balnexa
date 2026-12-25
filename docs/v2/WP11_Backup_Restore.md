# WP11 backup and restore: 9084

Status: built 2026-12-17 on `v2/draft05-impl` (PR #86, draft). AT-BR-S12, AT-BR-S30 and AT-BR-INT-6 pass on synthetic
fixtures with a local Drive and Neon double. Plan rows: "WP11 | Backup and restore | V4-08, V4-13, S12, S30, INT-6". Nothing
is activated: no workflow runs, no Drive, Neon or GitHub credential exists, and no paid service is used. The system is
single-user (D2, D2a): no member feature is added.

The Google account of the vault, and the correction of the repeated `BACKUP_TRASH_FAILED` notice (9095):
`WP11_Backup_Drive_Account.md`.

| Part | Requirement | Acceptance |
|---|---|---|
| latest-only regime, Neon modes | BR-BKP-1 | AT-BR-S30 `native_only`, `managed` |
| unattended daily run, Toronto early morning, DST | BR-BKP-1, BR-BKP-2, BR-BKP-5 | AT-BR-S30 `dst`, `native_only` |
| Drive destination, independent missed-run detection | BR-BKP-2 | AT-BR-S30 |
| restricted read-only dump, encrypted artifact and manifest, originals, documents, configuration | BR-BKP-3 | AT-BR-S12 |
| verify before publish, status, retries, drills | BR-BKP-4 | AT-BR-S12, AT-BR-S30 |
| scheduler selection record | BR-BKP-5, BR-BKP-6, V4-13 | this document |
| restricted migrator and backup role | BR-INT-6 | AT-BR-INT-6 |
| refuse a restore into the wrong instance | BR-INST-1 | AT-BR-S12 |

## The rule (BR V2.1 §3.11) and what it supersedes

One latest verified application backup, written to the Owner's Google Drive by the restricted read-only backup identity,
daily and unattended in the Toronto early morning. A failed or unverified run never displaces the last good reference. In
Neon, either one application copy of the latest verified point (`MANAGED`) or none (`NATIVE_ONLY`: Neon's own history only).
No dump tables, no parallel generations, no tier rotation.

This supersedes the Q16 tier model of 9016 (7 daily, 5 weekly, 12 monthly, 7 yearly; "7/5/12/7"). Notes that still quote
7/5/12/7 are stale.

Owner decision 2026-12-17 (decision card): after a new backup is verified and published, the backup it supersedes is moved
to the Drive trash. Google purges the trash after 30 days. Only the latest stays. Backups recorded before 9084 (tiers
`DAILY`, `WEEKLY`, `MONTHLY`) are never trashed or deleted.

## 9084 in the database

| Object | Change |
|---|---|
| `backup_regime` (new, append-only, class E) | v1: `LATEST_ONLY`, Neon mode `NATIVE_ONLY`, superseded `TRASH`, 4 attempts per local date, stale after 48 h, drill every 31 days, keys kept 30 days after supersession |
| `cmd_set_backup_regime` (new, Owner, PWA only) | changes the Neon mode only (a new regime version) |
| `backup_object_event` (new) | `PUBLISHED`, `SUPERSEDED`, `TRASHED`, `TRASH_FAILED` per Drive object |
| `backup_neon_copy` (new) | `CREATED`, `DELETED`, `CREATE_FAILED`, `DELETE_FAILED` per Neon snapshot that Balnexa made |
| `backup_run` (9016) | tier `LATEST`; columns `regime_version`, `attempt`, `access`, `manifest`, `manifest_sha256`, `object_sha256` |
| `wrk_backup_due` (9016) | one verified point per local date (America/Toronto by default; dates, not hours, so DST needs nothing); retries until `max_attempts`; reasons `DONE_FOR_LOCAL_DATE`, `K2_RECIPIENTS_MISSING`, `ATTEMPTS_EXHAUSTED`, `NEON_EGRESS_BUDGET`; returns the reference and the drill that is due |
| `wrk_backup_recorded` (9053) | `VERIFIED` needs the access check (owner only, no link sharing), the manifest and the Drive SHA-256; publication supersedes the previous reference |
| job kind `BACKUP_MAINT` | trashes superseded `LATEST` objects; keeps Neon copies at 0 or 1; promoted by `wrk_backup_maint_state` |
| `bkp_originals()` (invoker, `bnx_backup`) | the Drive originals by hash, read inside the snapshot of the dump |
| `wrk_backup_watch` (Worker backstop tick) | Owner alerts `BACKUP_MISSED` (a local date ended with no attempt), `BACKUP_DAY_FAILED` (only failed attempts), `BACKUP_STALE` (reference older than 48 h), `DRILL_OVERDUE`; the per-attempt `BACKUP_FAILED` (9016) stays |
| `q_backup_status` (9016) | regime, reference with digests and age, last success, last failure, pending results, missed and failed dates, retained objects, Neon copies, drills with recovery age, keys |
| `backup_key_prune_after` (9016) | a superseded run's keys are kept until 30 days after supersession (the object is in the Drive trash until then) |

No table holds dump bytes. The Worker release range is `['9083', '9084']`.

## One run

`tools/s4/scheduled_backup.py`, one invocation per scheduler firing. Each step leases its work order through the Gateway,
runs the Executor handler and stages the result. The Worker promotes it on its next tick. The database decides what is due.

1. `BACKUP_MAINT`: superseded objects to the Drive trash; Neon copies reconciled with the provider.
2. `BACKUP` when due:
   - `bnx_backup` exports a snapshot (repeatable read, read only), reads the header facts and `bkp_originals()` in it, and
     runs `pg_dump` (custom format, data only, every registered schema) in the same snapshot. Writes committed during the
     dump are not in it (AT-BR-S12 checks this with a concurrent income).
   - Each new original is encrypted (age, to the K2 Owner and drill recipients) into the originals vault
     `bnx-vault-originals/<owner key>+<drill key>/<sha256>.age`, read back, decrypted with the drill identity and compared.
     The vault is content-addressed, so a day without new originals uploads nothing.
   - Documents of the configured Drive folders: a Google Doc or Slides file as its plain-text export and a Google Sheet as
     CSV, each with its Drive revision id and the export's SHA-256 (BR-GEN-8); other files as bytes. Unsupported types are
     counted, not dropped silently.
   - Rebuild configuration from the repository the job runs from (release manifest, skills).
   - A deterministic tar (`backup_header.json`, `data.dump`, `manifest.json`, `docs/…`, `config/…`) encrypted with age to
     the Owner and drill recipients, uploaded to the Drive vault folder, read back, checked against Drive's
     `sha256Checksum`, decrypted with the drill identity, every member checked against the manifest.
   - Access check of the published object: owner only, no link sharing. A shared object is `FAILED`
     (`ACCESS_NOT_OWNER_ONLY`) and never becomes the reference.
   - Drive refusals and throttling (`DRIVE_<status>_<reason>`) are failed attempts; the next firing retries.
3. `RESTORE_DRILL` of the reference when the work order says a drill is due and a drill server is configured.

Nothing sent to the database holds original bytes, document text or file names: the staging payload has counts, digests and
key ids; the manifest travels encrypted.

## Restore

`tools/s4/bkp_restore.py` needs only the vault (Drive folder or a local copy), an age identity the artifact was encrypted to
and a PostgreSQL server. No source database, no Neon PITR, no Worker. It checks the digest, decrypts, checks every member,
refuses a wrong instance (`WRONG_INSTANCE: artifact` with `--expect-instance`, `WRONG_INSTANCE: target` for a target of
another instance), any existing target (`TARGET_EXISTS`) and a server of an older major than the source
(`TARGET_MAJOR_OLDER`: PostgreSQL does not support loading a dump into an older major), migrates a new target to the recorded versions, loads the dump,
re-asserts the audit chain and journals, compares header facts, and writes originals, documents and configuration under
`--out` with their SHA-256 checked. A tampered copy fails (`DECRYPT_FAILED`, or `CORRUPT_ARTIFACT: digest` when the
expected SHA-256 is given) and leaves no partial database.

## Scheduler selection record (BR-BKP-5, V4-13)

Provider facts are from the documentation linked below, retrieved 2026-12-15 to 2026-12-17. They are not measured.

| Criterion | Cloudflare Cron Triggers (existing Worker) | GitHub Actions scheduled workflow (private ops repository) | Cloud Run job + Cloud Scheduler (UA V1.2 §9.2 design) | Owner device (cron) |
|---|---|---|---|---|
| Can run `pg_dump`, `age`, Drive upload | No: a Worker has no subprocess, and Free allows 10 ms CPU per invocation | Yes: Ubuntu runner, packages installed per run | Yes | Yes |
| Time zone and DST | UTC only; changes can take up to 15 min to propagate | `timezone:` with an IANA name on `schedule`; at least 5 min between runs | Cloud Scheduler has a time zone | local |
| Reliability | invocations may be missed during propagation | runs may be delayed or dropped under load; default branch only | managed | needs the device on: violates BR-BKP-2 |
| Cost | Free plan | private repository: included usage on GitHub Free is $12 a month (about 2,000 Linux minutes at $0.006); without a payment method, usage is blocked when it is used up. Public repository: standard runners are free | needs a billing account (paid-service approval) | none |
| Drive authorization | n/a | Owner OAuth refresh token as an Actions secret | same, in Secret Manager | same |
| Key isolation | n/a | drill identity and Drive token as secrets of one private repository; the Owner key is never there | Secret Manager | on the device |
| Missed-run detection | can watch independently | cannot detect its own missed run | cannot detect its own missed run | no |

Decision (technical, under BR-BKP-5): **GitHub Actions in a separate private ops repository of the Owner runs the job; the
existing Cloudflare Worker detects missed runs independently** (`wrk_backup_watch` on the backstop tick). The code repository
`walter-luo/balnexa` is public since 2026-12-16, so the workflow does not live there: in a public repository the run
history is public and a schedule is disabled after 60 days without repository activity. The ops repository holds only the
workflow and its secrets and checks out the public code at the deployed release commit. The dependency on GitHub
Actions is stated here as required by BR-BKP-6: only the backup and the drill use it; no bookkeeping, intake,
reconciliation, report, Tax Knowledge or offline operation does. If Actions is down, delayed or out of minutes, the Worker
raises `BACKUP_MISSED` or `BACKUP_DAY_FAILED` for the date and `BACKUP_STALE` after 48 h, Neon's own history still exists,
and a manual run (`workflow_dispatch`, or `scheduled_backup.py` from any machine with the same configuration) catches up.

Why not Cloud Run: it is the simplest to operate but needs a Google Cloud billing account, which is a paid-service decision
for the Owner. Why not a Cloudflare dispatch-only cron that triggers the workflow (the §9.1 preference): it would put a GitHub
token that can start workflows into the Worker. That is a key-isolation cost for a gain (punctual triggering) that four
firings plus the watch already cover. It can be added later if the watch shows GitHub dropping firings.

Firings: 03:15, 04:15, 05:15 and 06:15 America/Toronto (`deploy/backup/backup.yml`). The first firing of a date makes the
backup; later firings retry a failure or only do maintenance.

Minutes estimate (inference, not measured): about 2 minutes for a firing with nothing to back up (setup and packages) and
about 5 minutes for a backup firing, so about 11 minutes a day, about 330 a month, plus a monthly drill. That is about 17%
of the included $12 (2,000 minutes) of GitHub Free (this repository's CI runs free as a public repository). To be
measured in the provider case.

Sources:
[GitHub schedule event](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule),
[workflow syntax](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax),
[GitHub Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions),
[Cloudflare Cron Triggers](https://developers.cloudflare.com/workers/configuration/cron-triggers/),
[Workers limits](https://developers.cloudflare.com/workers/platform/limits/),
[Neon plans](https://neon.com/docs/introduction/plans),
[Neon backup and restore](https://neon.com/docs/guides/backup-restore),
[Neon snapshots API](https://neon.com/docs/reference/api/snapshots),
[Drive API scopes](https://developers.google.com/workspace/drive/api/guides/api-specific-auth),
[Drive files](https://developers.google.com/drive/api/v3/reference/files),
[Google OAuth 2.0](https://developers.google.com/identity/protocols/oauth2).

Other provider facts used: Neon Free keeps 6 hours of history and one manual snapshot, of a root branch only, with 5 GB of
egress per project per month (`wrk_backup_due` stops at the egress budget). Drive: `drive.file` is a non-sensitive scope and
`drive.readonly` a restricted one; an OAuth consent screen in "Testing" issues refresh tokens that expire after 7 days.

## Job identity

The workflow requests a GitHub OIDC token for the Gateway audience (`permissions: id-token: write`). The Worker verifies it
against GitHub's key set and pins `repository`, `workflow_ref`, `ref` and the event names per job kind (`EXEC_JOBS`
`{"issuer": "github", …}`; `verifyGithubJobToken` in `apps/worker/src/jwt.js`). A fork, another workflow or another branch
never gets a lease.

## Activation (not done; needs the Owner's explicit OK)

1. A new private GitHub repository (ops repository) holding only the workflow, copied from `deploy/backup/backup.yml` to
   `.github/workflows/backup.yml` on its default branch, with variables `BNX_CODE_REPOSITORY` and `BNX_RELEASE_REF` (the
   deployed release commit of the public code repository).
2. A Google Cloud OAuth client (no billing account needed), consent screen set to "In production" so that the refresh token
   does not expire after 7 days; scopes `drive.file` and `drive.readonly`. The Owner signs in once to obtain the refresh
   token. The vault folder is created by the app, owner only.
3. Actions secrets: `BNX_BACKUP_DSN` (Neon, role `bnx_backup`), `BNX_DRIVE_CLIENT_ID`, `BNX_DRIVE_CLIENT_SECRET`,
   `BNX_DRIVE_REFRESH_TOKEN`, `BNX_AGE_DRILL_IDENTITY`; `BNX_NEON_API_KEY` only for `MANAGED`. Variables: Gateway URL and
   audience, the two age recipients, the drill key id, the vault and document folder ids.
4. The Worker's `EXEC_JOBS` pins for `BACKUP`, `BACKUP_MAINT` and `RESTORE_DRILL` to that repository, workflow and branch.
5. A first `workflow_dispatch` run while the Owner watches `q_backup_status`, then a restore with `bkp_restore.py` and the
   Owner key on a machine of the Owner's choice.

A manual run with the input `drill_run_id` does only the restore drill of that VERIFIED backup. An upgrade needs it: the drill
must be of the pre-upgrade backup, while the scheduled run drills once a month and picks the reference itself.

Correction (BKP-TPL-01, after V2.0-R03): the template lacked this input, and its drill server asked for a password that the
roles of a restore (`bnx_migrator`, `bnx_backup`, `bnx_auth`) do not have, so every drill of a job copied from it failed at
login. The server now accepts them without one; its port is bound to the runner's loopback address and it is discarded with
the job. Both settings come from the household's working copy, where a drill passed on 2026-12-23. Test: UT-BKP-TPL-01
(`tests/blackbox/unit.test.mjs`). The template itself has not run on GitHub: NOT_TESTED there.

Correction (2026-12-22, first live activation on V2.0-R02): the Executor sent Python's default User-Agent, which Cloudflare
refuses (403, error 1010) before the Worker sees the request; the local tests use a Gateway double and could not show it. The
`GatewayClient` now sends `User-Agent: balnexa-executor` (AT-EXEC-04 checks it). A job that runs V2.0-R02 code sets the header
in its workflow instead; that wrapper is removed when `BNX_RELEASE_REF` moves to a release with this correction.

## Tests

| Test | Covers |
|---|---|
| AT-BR-S12 `drive_restore` | day 1: a throttled attempt (`DRIVE_429…`) then a verified one, with an income committed during the dump that is not in it; day 2: throttled, the reference stays; manifest counts (3 originals, 3 documents with revision ids, 1 unsupported, configuration); access owner only; the source database dropped and an intake original deleted; restore from Drive, with transient download errors, into every major at or above the source's (16 and 17 from a 16 source; a 17 source is refused on 16 with `TARGET_MAJOR_OLDER`); balances equal the oracle's checkpoint; originals, documents and configuration byte-equal; tables, indexes, sequences, functions, privileges, instance and configuration equal across majors (16 source); refusals: wrong instance, another instance's target, existing target, tampered copy with and without the expected digest; no partial database |
| AT-BR-S30 `native_only` | four firings a day: day 1 verified once; day 2 no firing → `BACKUP_MISSED`; day 3 a throttled and a shared attempt fail (`BACKUP_FAILED`, `BACKUP_ACCESS_NOT_VERIFIED`), a later firing verifies; superseded objects in the Drive trash; zero Neon copies; no Owner session added; leases by the scheduled job only; the monthly drill passes with its recovery age; the Drive reference restores to the oracle's checkpoint B |
| AT-BR-S30 `managed` | Owner switches to `MANAGED`; one Neon snapshot of the reference, the previous one deleted (`CREATED, CREATED, DELETED`) |
| AT-BR-S30 `dst` | 2027 spring-forward and fall-back days with four firings each: exactly one verified point per local date; the 2026 boundary dates mapped by `backup_tier` |
| AT-BR-INT-6 `migrator_backup_roles` | install and upgrade by `bnx_migrator` with a synthetic migration adding a table and a sequence; refused: bad order (4), changed checksum (5), injected error (6), a migration granting a write to `bnx_backup` (6, "privilege audit", rolled back), the same grant made outside the migrator (7), runtime roles as migrator (3); schema and migration record unchanged after each; role and operation matrix; `bnx_backup` reads the new table, rows and sequence in its read-only snapshot and the header facts list the table; its writes fail (25006 read-only; `nextval` 42501, privilege checked first) |
| core13 AT-BKP-12-16, AT-BKP-13, AT-BKP-PRIV; core15 AT-BAK-01-EXEC, AT-BKP-DRILL-EXEC; core29 AT-BKP-COPY-*; core1 AT-INV-01 | the 9016/9053 backup tests amended to latest-only |
| unit UT-GH-OIDC-01, UT-WP11-01 | GitHub OIDC pinning; result schemas; watch on backstop ticks only; release range |

Fixtures `S12_backup.json`, `S30_backup_schedule.json`, `INT6_roles.json`; cases `tests/py/br_cases_wp11.py`; double
`tests/py/mock_drive.py` (Drive v3 subset and Neon snapshots, synthetic data only). AT-BR-S12 needs a PostgreSQL 16 and a
17 cluster in the same run, so every CI `db-tests` job starts both (the suites themselves use only `BNX_SERVER`). AT-BR-S30 uses 2027 dates because the
K2 key activation of the test world happens at the real current time; the 2026 DST dates are checked through the date rule.

## Internal decisions (made in this package, listed for the Owner)

1. Scheduler: GitHub Actions in a separate private ops repository runs the job (the code repository is public); the
   Cloudflare Worker detects missed runs. Four firings, 03:15 to 06:15 Toronto time. No Cloudflare-to-GitHub dispatch token.
2. Drive access with the Owner's OAuth refresh token (a service account has no Drive storage of its own).
3. The Drive vault is flat: the object name `bnx-vault-backups/<UTC yyyy/mm>/<run_id>.age` is the file name in one folder.
4. Originals are copied once, encrypted and content-addressed, into an originals vault outside the artifact, so a day
   without new originals uploads nothing and recovery never depends on the intake folder.
5. A Drive refusal, throttling or a shared object is a failed attempt; the next firing retries, up to 4 per local date.
6. Superseded objects are trashed by a separate `BACKUP_MAINT` job, never by the backup job itself, so a failed backup
   cannot remove anything.
7. Neon default `NATIVE_ONLY` (Neon Free keeps one manual snapshot, root branch only); `MANAGED` is the Owner's choice in
   the PWA.
8. Keys of a superseded run are kept 30 days (the Drive trash period).
9. Drills run monthly in the job's own PostgreSQL service container, discarded with the job.

## Open items

- `deploy/install_instance.py` renders `wrangler.toml` without `EXEC_AUDIENCE` and `EXEC_JOBS`: a later render of an instance
  with an active backup job drops the job identity, and the next scheduled run gets 401. Until the installer renders them, the
  operator adds both to the rendered file before each deployment.
- Provider cases, NOT_TESTED until the Owner authorizes them: a live unattended scheduled run (AT-BR-S30 provider case),
  real Drive upload, trash, access check and Google Docs export, real Neon snapshots, measured minutes and GitHub delays.
- Operating-log line per run (BR-BKP-4, BR-AI-7): WP13 (AT-BR-S33).
- `q_backup_status` counts as exposed every run whose object was ever published, including trashed ones (over-reports).
- After a K2 key change, originals are copied again under the new key pair; the older copies stay until an Owner-approved
  cleanup.
- Restoring as a new instance (new instance identity, origin `restore_as_new`) is not offered.
- The handoff (AI-host) backup path of 9053 has neither the Drive trash step nor the originals vault.
