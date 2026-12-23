<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# V2.0-R02 go-live: record and preparation

Status on 2026-12-23: **closed**. V2.0-R02 was **Deployed** on 2026-12-21 by a fresh install and replaced in production by
V2.0-R03 on 2026-12-23. It was never **Accepted**: real use had not started. Scheduled backup since 2026-12-22. Everything here is builder evidence (AUTHOR_RUNTIME_EVIDENCE); ChatGPT's stage check (section 6) covers steps
1 and 2 only, not the deployment or the backup.

Section 0 is the record of what was done. Sections 1 to 7 are the preparation of 2026-12-20, kept as written except for the
notes that say what was superseded.

## 0. Go-live record (2026-12-21 to 2026-12-23; times in UTC unless a time zone is given)

### 0.1 Route: fresh install instead of the in-place upgrade

On 2026-12-21 the Owner authorized the production deployment, stated that no Owner data existed and that this was a first
installation without backup or rollback plan (14:56), chose a fresh install on a new empty database (15:00), and chose to go
straight to production without the rehearsal on the test instance (15:33).

| Planned (sections 1, 3, 6.2) | Outcome |
|---|---|
| Step 3, rehearsal on the hosted test instance | **NOT_EXECUTED** (Owner, 15:33) |
| In-place upgrade V1.0-R24 → V2.0-R02, pre-upgrade backup, PRODUCTION_DEPLOY | **NOT_EXECUTED**; not needed for a new database |
| Clean start (ARCHIVE_MOVE, RESET) and its locked procedure for GOLIVE-R02-01 | **NOT_EXECUTED**; the new ledger started empty, so the defect could not occur in this go-live |
| FIRST_REAL_INTAKE | **Open**: the Owner starts with bank statements after the next release is deployed |

Section 3 had rejected a fresh install because of the pre-upgrade backup that the production release gate asks for. That gate
belongs to the upgrade tool. The installer has its own checks for a real instance: the checkout is the Owner's tag, the manifest
is signed by the key at that tag, and the Owner identity is bound only with an Owner-signed BIND_OWNER_IDENTITY statement. So no
code change and no new release were needed.

### 0.2 Deployment (2026-12-21)

| Item | Result |
|---|---|
| Source | tag `V2.0-R02` = `ad168ce97d68b692725b7ba04c7a41c5e32cb3d0`, signed manifest required |
| Database | new and separate PostgreSQL project; schema 9089, 101 migrations, 0 privilege violations; data class `real` |
| Worker | deployed, health OK; the install probe was switched off after the binding |
| Owner identity | bound with a signed statement after the Owner's written approval (18:53) |
| Owner login | confirmed by the Owner (18:59) |
| AI connections | Claude: checked with `sys_whoami`. ChatGPT: connected according to the Owner; its `sys_whoami` check is **NOT_TESTED** |
| Backup keys | owner key and drill key registered by the Owner in the app |
| First backup | VERIFIED, restore drill PASS (run by hand on the Owner's computer) |
| Previous V1 database | not connected to, read or changed by this installation |

### 0.3 Scheduled backup (authorized 2026-12-21 22:40, active since 2026-12-22 05:15)

- Runs in GitHub Actions of a private operations repository at 03:15, 04:15, 05:15 and 06:15 America/Toronto, from a checkout of
  the release commit. The first firing of the day makes the backup; the later ones only retry or do maintenance.
- The Worker accepts the job by its GitHub identity token (`EXEC_AUDIENCE`, `EXEC_JOBS`); storing the job's secrets and
  redeploying the Worker were approved by the Owner on 2026-12-22 at 00:38. The Owner's backup key is not in GitHub.
- One verified copy is kept (Owner, 2026-12-21 23:08). It was first written to the project's Drive. On 2026-12-22 at 13:49 the
  Owner decided that backups go only to a second Drive account; the job was switched by settings, without a code change. This
  replaces the plan of copies on two Drives.

| Run | Result |
|---|---|
| 2026-12-22 00:43, by hand | **FAILED**: every call refused with HTTP 403 (GOLIVE-R02-02 below) |
| 2026-12-22 00:47, by hand | connection OK; backup not due, because the one of 2026-12-21 (Toronto date) existed |
| 2026-12-22 05:10, by hand | first automatic backup **VERIFIED**; one file in the Drive folder, readable by the Owner only |
| 2026-12-22 05:13 and 12:02, by hand | backup not due (`DONE_FOR_LOCAL_DATE`), maintenance ran, as designed |
| 2026-12-22 15:54, 16:49, 17:31 and 17:58, **by the schedule** | all four succeeded; backup not due. GitHub started them 6.7 to 7.7 hours after the planned times (GOLIVE-R02-08) |
| 2026-12-23 05:10, by hand | backup **VERIFIED**, the first one on the second Drive |
| 2026-12-23 05:12, by hand | restore drill of that backup **FAILED** in the drill server, before any restore (GOLIVE-R02-09) |
| 2026-12-23 12:05, by hand | restore drill of the same backup **PASS** after the fix of the drill server |

So the schedule starts the job, but a backup made by a scheduled run itself is **NOT_TESTED**. The workflow was switched off by
hand before the upgrade to V2.0-R03; switching it on again belongs to that upgrade.

### 0.4 Findings during go-live

| Id | Finding | Handling |
|---|---|---|
| GOLIVE-R02-02 | Cloudflare refuses the backup program's default `Python-urllib` User-Agent (403, error 1010) before the Worker sees the call | Workaround in the private workflow, release code unchanged; code fix in V2.0-R03 (PR #100, merged with PR #105) |
| GOLIVE-R02-03 | The installer does not render `EXEC_AUDIENCE` and `EXEC_JOBS`; a newly rendered Worker configuration would lose them and the job would get 401 | Keep both at every deployment; open item in `WP11_Backup_Restore.md` (PR #100) |
| GOLIVE-R02-04 | A superseded backup that was uploaded through the AI host carries no Drive file id, so maintenance cannot remove it and reports it again each day (cause read from the code, not seen in a log) | File moved to the Drive trash by hand; code fix planned for the release after V2.0-R03 |
| GOLIVE-R02-05 | The job has no permission to write the daily log made by the AI host; its lines stay pending | The host copies the lines from `sys_oplog_lines`. With the first Drive account the job then marked them present; the second account can only read the log, and the lines are expected to stay pending. Fix planned for a later version |
| GOLIVE-R02-06 | A real install cannot run on native Windows (`release_sign.py` looks for git only at POSIX paths: `RELEASE_TAG_MISSING`) | Installed from WSL; issue candidate |
| GOLIVE-R02-07 | The `verify-authorization` command rejects a BIND statement (`AUTHORIZATION_FORMAT`) | The installer's own check is not affected; issue candidate |
| GOLIVE-R02-08 | GitHub started the scheduled runs of 2026-12-22 about 7 hours late. GitHub documents that such runs can be delayed or dropped | No change for now: a late run on the same Toronto date still makes that day's backup. To be watched |
| GOLIVE-R02-09 | The workflow's drill database asks for a password, but the drill's roles have none, so a drill in the workflow always fails at login. The backup had already been fetched, decrypted and checked | Fixed in the private workflow with the Owner's approval; the drill of the same backup then passed. The public template needs the same fix |

### 0.5 End of V2.0-R02 in production (2026-12-23)

V2.0-R03 replaced V2.0-R02 on 2026-12-23: Worker deployed at 13:05:49, database upgraded from schema 9089 to 9094 at 13:05:57. The
pre-upgrade backup is the one of 2026-12-23 with its PASS drill (section 0.3). The upgrade has its own record with V2.0-R03; it
was not checked again for this document.

Open points that go on with V2.0-R03:

- First backup made by a scheduled run itself.
- ChatGPT `sys_whoami` check by the Owner.
- FIRST_REAL_INTAKE.
- Derived Drive folders from the development period: not archived, because no clean start was run; the Owner decides.
- For the backup job: `EXEC_AUDIENCE` and `EXEC_JOBS` kept in the Worker configuration, the job moved to the new release commit,
  the User-Agent workaround removed, and the schedule switched on again. Not checked for this document.

## 1. The four steps (Owner said "start" 2026-12-20 21:35 UTC)

| # | Step | Who | Authorization |
|---|---|---|---|
| 1 | BR gate and full regression on main `0b46644` (PG16 C, PG17 C, PG17 ICU); proof that main carries the signed release of tag `V2.0-R02` (`ad168ce`) unchanged | Claude | none (no production, no test instance) |
| 2 | Short independent check by ChatGPT (prompt: `docs/v2/GoLive_V2.0-R02_Review_Prompt.md`) | Owner starts it | — |
| 3 | Rehearsal on the hosted test instance: V1.0-R24 → V2.0-R02 upgrade, then clean start | Claude | Owner, separately |
| 4 | Production window (section 3) | Claude and Owner | Owner, separately for each step |

Steps 1 and 2 were done. Step 3 was not executed, and step 4 was done by another route (section 0.1).

## 2. Owner decisions (2026-12-20)

- 21:35 UTC: no rollback plan is needed; nothing has to be kept, because this is the real go-live.
- 21:38 UTC: the data now in production is cleared; after go-live the ledger is rebuilt from bank statements.
- 21:39 UTC: no final export of the V1 data; the Owner authorizes clearing it (it was loaded during development: seven
  accounts, one statement, two frozen drafts, per the 2026-12-04 handoff).

## 3. Route: upgrade in place, then clean start (superseded 2026-12-21 by section 0.1)

The Owner's goal (empty ledger, rebuilt from statements) is what the clean start of migration 9088 is for, after the
upgrade of the runbook (`docs/v2/WP14_Production_Upgrade_Runbook.md`). This is the tested route: AT-BR-LIFE `upgrade`,
`upgrade_tool`, `gates`; AT-BR-S13 (clean start).

A fresh install on a new database was considered and not chosen: the production release gate and `release_sign.py
authorize` need the run id of a verified pre-upgrade backup, so a fresh-install route needs a code change, which means a new
release (V2.0-R03), a new regression, a new review and a new tag.

Consequences of the route, all enforced by code, none of them a decision:

1. **Pre-upgrade backup.** `upgrade_release.py --first-upgrade` refuses without a VERIFIED V1 backup with a PASS restore
   drill (`PRE_UPGRADE_BACKUP_UNVERIFIED`, `_STALE`), and the Owner's signed PRODUCTION_DEPLOY names that backup. It is a
   precondition, not a rollback commitment: no rollback rehearsal is planned (Owner, 21:35 UTC). The rollback procedure stays
   in the runbook only as the reference the release gate requires.
2. **Second backup before the reset.** `bnx.clean_start_reset` refuses without a final archive (`FINAL_ARCHIVE_MISSING`,
   `_UNVERIFIED`, `_STALE`): a V2 backup with a PASS drill whose business tables equal the database. One VERIFIED backup is
   kept per household-local date (`DUPLICATE_LOCAL_DATE`), so the production window spans **at least two local dates**.
   The reset pins that backup (never trashed by latest-only retention, its keys never pruned; BR-RST-1), so the cleared
   development data stays recoverable even though the Owner needs no export of it.
3. **Archive before the reset.** `CLEAN_START_ARCHIVE_MISSING`: the old derived Drive folders (30-Processed, 40-Exports,
   40-Reports) are moved into one new folder "Clean-start archive YYYY-MM-DD" under the data root. They are archived, not
   deleted. 00-Governance, 20-Inbox, 25-Mail-Intake, 50-Skills, 60-Daily-Log and the backup vault are never touched.
4. **Run from the tag.** The production upgrade tool (`deploy/upgrade_release.py`, `COMMIT_MISMATCH`) and a real-instance
   install (`deploy/install_instance.py`) refuse any checkout but the tag's commit: they run from a checkout of `V2.0-R02` =
   `ad168ce` with `--commit ad168ce97d68b692725b7ba04c7a41c5e32cb3d0`, never from main. The offline release gate
   (`tools/s4/release_gate.py`) does not need that checkout: it checks the candidate's manifest, regression records,
   executable-source equivalence, tag and authorization, so it may run on main for the candidate `ad168ce` (section 4.2).
   (Corrected 2026-12-20 after ChatGPT's stage check, finding P2.)

### What the Owner records or signs (step 4)

| When | What | Where |
|---|---|---|
| Before the window | Go-ahead for the production window, in words | thread |
| After the pre-upgrade backup | Signed **PRODUCTION_DEPLOY**: `release_sign.py authorize --private <key> --release V2.0-R02 --commit ad168ce97d68b692725b7ba04c7a41c5e32cb3d0 --instance <uid> --backup <run id> --valid-days 14 --out <file>`, on the machine that holds the key, set to the household time zone | Owner's PC; file to Claude |
| After the upgrade and the V2 backup (a later local date) | **ARCHIVE_MOVE**, then **RESET** | app: Settings, Clean start |
| Before the first statement | **FIRST_REAL_INTAKE** | app: Settings, Clean start |

## 4. Step 1 results

### 4.1 Signed release unchanged on main

`tools/s4/release_equivalence.py --released ad168ce --later 0b46644 --tag V2.0-R02`: **EQUIVALENT**
(`EVIDENCE/golive/2026-12-20_0b46644/equivalence.json`).

- E1: `release/manifest.json`, `manifest.json.sig` and `release-signing.pub` are the same git blobs at `ad168ce`, the tag and
  `0b46644`.
- E2: all 191 files the manifest covers (101 migrations, the executable source, the AI-ENTRY template, the skill index) are
  the same blobs at both commits; 190 hash to the manifest's SHA-256 and the skill index carries the 9 skills' manifest values.
- E3/E4: 250 files differ between the commits, none under a signed root: EVIDENCE/regression 221, EVIDENCE/provider_sessions
  18, docs/v2 5, tests/py 3, tests/br 1, tools/s4 1 (`provider_session.py`), CHANGELOG.md 1.
- Negative check: the same tool against `970fb8e` (before the Owner's key) reports DIFFERENT (exit 1).

On a clean checkout of `0b46644` (`EVIDENCE/golive/2026-12-20_0b46644/signature_checks.txt`): `release_sign.py verify`
VALID; `check-files` and `check-source` match; `release_manifest.py --check` OK; `owner_release_key` reads tag `V2.0-R02` on
the Owner's repository at `ad168ce` and returns the committed key.

The tag and the Owner's signature therefore stay valid; no new tag is needed.

### 4.2 Release gate (candidate `ad168ce`, records of `ad168ce`, run on main `0b46644`)

- Target `test`: **PASS**, every gate ok.
- Target `production`, data class `real`: **REFUSED only on `authorization`** (no signed PRODUCTION_DEPLOY yet); the
  release signature of the Owner's key at the tag is VALID.

Outputs: `EVIDENCE/golive/2026-12-20_0b46644/release_gate_{test,production}.json`.

### 4.3 Regression and BR gate on `0b46644`

Green on all three servers; details in section 5.

### 4.4 GitHub CI on `0b46644`

All five jobs green (secret-scan, executor-image, db-tests 16 C, 17 C, 17 ICU), 2026-12-20 20:31 to 21:28 UTC.

## 5. Regression and BR gate results

Local runs by the author (builder evidence, not independent) from clean detached worktrees at `0b46644`, synthetic data
only, 2026-12-20 21:38 to 22:46 UTC.

| Server | Regression record | Totals | BR leaves | BR gate |
|---|---|---|---|---|
| PG16 C | `EVIDENCE/regression/2026-12-20_0b46644_pg16-c` | 374 pass, 0 fail, 0 skip | 55 of 55 PASS (109 variants) | PASS |
| PG17 C | `EVIDENCE/regression/2026-12-20_0b46644_pg17-c` | 373 pass, 0 fail, 0 skip | 55 of 55 PASS (109 variants) | PASS |
| PG17 ICU en-US | `EVIDENCE/regression/2026-12-20_0b46644_pg17-icu-en-US` | 373 pass, 0 fail, 0 skip | 55 of 55 PASS (109 variants) | PASS |

- Each record covers the G0 and S4 core suites, the BR acceptance runner, the Node black-box suite (51 pass) and the
  Playwright PWA suite; the PG16 record also carries the dispatcher simulation. Trees stayed clean in every run.
- BR gate (`tests/py/run_br_acceptance.py --gate`, a separate run after each regression): verdict PASS on each server;
  accepted provider blockers 0, blocking NOT_TESTED 0, stale register entries 0 (register empty since PR #96). Outputs and
  `summary.json` per server: `EVIDENCE/golive/2026-12-20_0b46644/br_gate/<label>/`.
- Compared with the `ad168ce` records (371 pass, 3 skip on PG16), the 3 skipped provider leaves now run and pass.

Step 1 is complete: the go-live candidate is the signed tag `V2.0-R02` (`ad168ce`), and main `0b46644` adds only evidence,
tests and documentation outside the signed roots.

## 6. Step 2: ChatGPT stage check (2026-12-20 23:08 UTC, relayed by the Owner)

Verdict: **CONDITIONAL PASS**, proceed to step 3 after the Owner's authorization. Points 1 to 4 CONFIRMED (ChatGPT verified
the Ed25519 signature and the manifest SHA-256 itself, recounted all 112 suite outputs and the BR gate, and reconstructed the
provider sessions); point 5 NOT CONFIRMED pending one condition. No P0; no new release or tag needed.

| Finding | Claude's handling |
|---|---|
| P2: section 3 item 4 said the release gate needs the tag's checkout | Corrected (section 3 item 4). Verified in code: only `deploy/upgrade_release.py` (`COMMIT_MISMATCH`) and `deploy/install_instance.py` check `HEAD`. |
| P1 GOLIVE-R02-01: `bnx.clean_start_reset` compares the business tables with the final archive before it locks them (9088 lines 612 and 637); a write committed in between is truncated without being in the final archive | **Confirmed as a real defect** and a mitigation proven locally; see 6.1. |

### 6.1 GOLIVE-R02-01: reproduction and mitigation (builder evidence)

`tests/py/golive_reset_race.py` builds the AT-BR-S13 world (trial data, two verified backups with drills, ARCHIVE_MOVE and
the archive, RESET recorded) and replaces its final reset by one scenario; a writer posts a card purchase as `bnx_app` (the
Gateway's role). Results on PG16 C, PG17 C and PG17 ICU en-US are identical
(`EVIDENCE/golive/2026-12-20_0b46644/reset_race/<label>/`):

| Scenario | What happens | Result on all three servers |
|---|---|---|
| `current`: the 9088 procedure (`clean_start.py reset`); the writer's transaction is open when the reset starts and commits while the reset waits at its TRUNCATE | the reset passes its checks, waits, then succeeds | **Defect reproduced.** The posting committed at ledger version 16, the final archive is version 15, the reset cleared it, and the reset's own row count (81) does not include it. |
| `lock_wait`: mitigated procedure, the writer's transaction is open | the lock waits for the writer; the writer commits; the reset then compares | Refused `FINAL_ARCHIVE_STALE`; nothing cleared; the posting kept. |
| `lock_first` (timeout): mitigated, the writer holds its transaction past `lock_timeout` 2 s | the lock gives up | Refused (lock timeout); nothing cleared; final archive still VERIFIED. |
| `lock_first`: mitigated, the lock is taken first, then the writer posts | the writer waits, blocked by the reset's backend, and never finishes under the lock | Reset succeeds; the writer then fails `LEDGER_ACCOUNT_NOT_FOUND` against the cleared ledger; nothing written outside the final archive. |

The mitigated procedure (no code change; the same function, the same Owner RESET authorization) is one transaction as the
migrator identity, connected as `deploy/clean_start.py` connects:

```sql
begin;
set local role bnx_definer;
select set_config('lock_timeout', '15s', true);
-- every table the reset clears or edits (141 in V2.0-R02), in one statement
lock table <the CLEAR and PARTIAL tables of bnx.clean_start_class> in access exclusive mode;
select bnx.clean_start_reset('<database name>');
commit;
```

ACCESS EXCLUSIVE (not EXCLUSIVE) is required: with EXCLUSIVE a writer may keep a read lock on a table the TRUNCATE must
then take over, and PostgreSQL resolves the deadlock by cancelling one side (seen once in the first local run; the writer
was the victim, nothing was lost, but the outcome is not under our control). Reads by the PWA wait for the few seconds of
the transaction.

Recommendation: use the mitigated procedure for this go-live (the reset is otherwise the signed V2.0-R02 code), and fix the
function itself in the next release (a forward migration that takes these locks inside `bnx.clean_start_reset`, with this
script as its acceptance test). Shipping the fix first would mean V2.0-R03: regression, review, the Owner's signature and a
new tag before the rehearsal.

### 6.2 Step 3 acceptance for GOLIVE-R02-01 (hosted test instance; NOT_EXECUTED, section 0.1)

1. Before the clean start: `clean_start.py plan` lists the CLEAR and PARTIAL tables; the lock list is generated from
   `bnx.clean_start_class` in the same transaction, and its count is recorded.
2. Concurrent write in the lock window: the reset transaction takes the lock and holds it for 30 s before calling the
   reset; during that time a synthetic posting is sent through the hosted Gateway (API as the Owner session). Expected: the
   request waits (or times out at the Gateway) and never commits before the reset; after the commit it is refused against
   the cleared ledger. Recorded: request start, end and response; `pg_stat_activity` showing the Gateway backend blocked by
   the reset backend.
3. Writer before the lock: a posting is committed just before the reset transaction; expected `FINAL_ARCHIVE_STALE` and
   nothing cleared; then a new V2 backup and drill (the next local date) before the reset is repeated.
4. After the reset: the final archive's business tables equal the last state before the reset (the reset's own comparison
   under the lock), the hold is HOLD, and `clean_start.py plan` shows zero business rows.
5. Step 4 (production) uses the same procedure only if 1 to 4 pass; otherwise the fix release comes first.

## 7. Open items

The open items of 2026-12-20 are closed or replaced by section 0.5. Two remain as they were:

- GOLIVE-R02-01: the code fix (locks inside `bnx.clean_start_reset`) is migration 9092 in V2.0-R03 (PR #101, merged with PR #105).
- The synthetic provider-session Drive folder and the five test mails stay until the Owner decides (2026-12-20 21:33).
