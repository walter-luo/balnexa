# S4 9053 — AI-run backup and restore drill (copy/1 format): implementation notes

`DRAFT — AI-generated` (Claude). D-9053-1..6 confirmed by the Owner (2026-11-23); the rest is authoritative once the Owner confirms it.

| Field | Value |
|---|---|
| Migration | `db/migrations/9053_s4_backup_copy_format.sql` |
| Release | V1.0-R14 (Worker range 9052–9053) |
| Authority | Roadmap #8 (backups and restore drill before go-live). Owner 2026-11-23 17:27 (America/Toronto): "按 B 做" (backups run by the AI to Drive `40-Exports`, drill by restoring and comparing the header facts); 17:3x: the installer's secrets file is kept on the Owner's computer; the AI acts as the job identity `ai-runtime` |
| Tests | `tests/py/run_s4_core29.py` (AT-BKP-COPY-01, AT-BKP-COPY-DRILL); the pg_dump path stays covered by core13 and core15 |

## Why

9016 and the Executor (CORE-8) implement backups as a Cloud Run job writing to a GCS vault, with `pg_dump` of at least the server's major. No Google Cloud project exists (option A was not chosen), the Neon server is PostgreSQL 17, and the AI's session has `pg_dump` 16 only. Option B: the AI runs the same Executor handlers itself, reads the data with `COPY` instead of `pg_dump`, and keeps the encrypted object in the household's Drive folder `40-Exports` (entry file §3: backups and data exports).

## What changes

1. **`bnx_exec.copydump`** (new): the data of every registered schema, read by `bnx_backup` with `COPY … TO STDOUT` **inside the exported snapshot of the backup transaction** (the snapshot of the header facts), written as the text `pg_restore --data-only` produces: tables in FK order, `bnx_audit.audit_event` by `seq`, `schema_migrations`/`schema_bootstrap` never written, `setval` per restorable sequence. `check()` is the structural check that stands for `pg_restore --list`.
2. **`jobs.backup` / `jobs.restore_drill`**: with `BNX_BACKUP_FORMAT=copy` the backup writes copy/1 and reports `tools.format`, `tools.client`, `tools.server` and `verify.copy_check_ok`; a drill of a run whose `pg_dump_version` starts with `copy/1` loads it with `restore.load_copy` (same generated preamble and split as the pg_dump path). The default stays `pg_dump`.
3. **`bnx_exec.airun`** (new): `DbWorkerGateway` makes the Gateway's two database calls as `bnx_worker` (`wrk_issue_exec_lease` with job identity `ai-runtime` / `ai-runtime@balnexa.invalid` / `claude`, `wrk_stage_completion`) and promotes; `HandoffStore` is the vault: the object goes to `outbox/`, the AI uploads it to Drive and puts the re-downloaded copy with its generation in `inbox/`.
4. **`tools/s4/ai_backup.py`** (new): `backup` and `drill RUN_ID` from the AI's session; passwords from the installer's secrets file; prints the outcome as JSON, never a secret.
5. **`deploy/install_instance.py`**: `bnx_backup` gets a password too (kept across re-runs, like the other four).
6. **`bnx.wrk_backup_recorded`** (MODIFY 9040): a `copy/1` result must name the server and the client and no `pg_dump`/`pg_restore`, and pass `verify.copy_check_ok`; `backup_run.pg_dump_version` records `copy/1 <client>`. Every other rule is unchanged.

## Operating procedure (each backup)

1. The AI stages the secrets file (and, for a drill, the drill key) from the Owner's computer, opens the database bridge, and runs `ai_backup.py backup`.
2. When the object appears in `outbox/`, the AI uploads it byte-exact to `40-Exports/bnx-vault-backups/<yyyy>/<mm>/<run_id>.age`, downloads it again, and puts the copy and its generation (Drive upload time in µs) in `inbox/`. The job compares the copy with its archive, decrypts it with the drill key, checks it, stages and promotes the result (VERIFIED or FAILED).
3. Drill: `ai_backup.py drill <run_id>` against a new local database in the AI's session; the AI downloads the object from Drive into `inbox/`. PASS needs equal header facts.
4. The AI deletes every local copy of the secrets file, the drill key and the objects, and reports the run, the drill and `q_backup_status` (the PWA's Home shows the last verified backup).

When to run: before every deployment, after each approval session that posts statements, and at least monthly. One VERIFIED point per local date (9016).

## Decisions

| Id | Decision | Reason |
|---|---|---|
| D-9053-1 (Owner, 17:27) | Option B: AI-run backups to Drive `40-Exports`; option A (Google Cloud) is deferred | No cloud account and cost; proves backup and restore now |
| D-9053-2 (Owner, 17:3x) | The installer's secrets file is kept by the Owner (`Documents\balnexa-deploy\`), staged by the AI only for a backup or a deployment, local copies deleted after use; `bnx_backup` gets a password | Backups without a Cloudflare token; deployments no longer change the database passwords |
| D-9053-3 (Owner, 17:3x) | The AI makes the Gateway's lease and completion calls as `bnx_worker`, recorded as job identity `ai-runtime`; the promoters stay the validators | No Google-signed job identity without Google Cloud |
| D-9053-4 (confirmed by the Owner 2026-11-23 21:20) | Data read with `COPY` in the backup snapshot (format `copy/1`) instead of `pg_dump`; opt-in (`BNX_BACKUP_FORMAT=copy`) | `pg_dump` 16 cannot dump the PostgreSQL 17 server; the COPY path of AT-BAK-04 (D-9016-14) already proves the same snapshot and preamble |
| D-9053-5 (confirmed by the Owner 2026-11-23 21:20) | The drill target is a new database on the AI session's PostgreSQL (16), bootstrapped and migrated to the recorded versions, then dropped | The header facts exclude server version and settings; a restore onto another major is a stronger test. A Neon drill branch needs the API key review of D-9016-7 |
| D-9053-6 (confirmed by the Owner 2026-11-23 21:20) | Drive object name = the 9016 object name (`bnx-vault-backups/<UTC yyyy/mm>/<run_id>.age`) under `40-Exports`; generation = Drive upload time in microseconds | The name is derived by the database; the Worker's result schema needs a digit generation |

## Live run on V1.0-R14 (2026-11-23)

| Step | Result |
|---|---|
| Deployment | R14 deployed to `synthetic-test-01` (schema 9053); health ok |
| Backup `c9719502` | VERIFIED; ledger version 29, 1587 rows, anchor MATCH; object in Drive `40-Exports/bnx-vault-backups/2026/11` (file id `1DXgUufOnHmUJX1JwEBGTQ_o_0Gb0Bekl`) |
| Drill `21044aab` | PASS; restored from the PostgreSQL 17 backup into a new PostgreSQL 16 database, header facts equal (D-9053-5) |
| Drill report | Google Doc `1pJijNzGDhI7QdzPhzrB22HmOlMtbsJwLamTnQvEgGK4` in `40-Reports/2026/11` |
| Keys | Owner key `owner-2026a` and drill key `drill-2026a` registered by the Owner in the PWA (audit seq 95, 96) |
| Entry file | v7 (`BALNEXA-AI-ENTRY`, §2 "V1.0-R14, schema 9053"), confirmed by the Owner 2026-11-23 21:20 |

## Limits

| Id | Limit | Follow-up |
|---|---|---|
| L-9053-1 | Not scheduled: a backup needs an AI session and the Owner's secrets file | Option A or a scheduled task, at #9 |
| L-9053-2 | Sequences owned by another role than `bnx_definer` (outside `auth`) are not restored; tables and header facts are complete | Same as the COPY path of AT-BAK-04 |
| L-9053-3 | The drill identity is a file on the Owner's computer, staged for each drill like the deploy token | SEC-K review before real data |
| L-9053-4 | `copydump` reads each table into the file in one pass; fine for Neon Free sizes (database 26 MB on 2026-11-23) | Streaming per table already; revisit above 1 GB |
