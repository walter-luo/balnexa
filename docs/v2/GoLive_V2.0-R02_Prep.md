<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# V2.0-R02 go-live preparation (step 1 of 4)

Status: **Proposed**, 2026-12-20. Builder evidence (AUTHOR_RUNTIME_EVIDENCE), not independently verified. Nothing was
deployed; production (V1.0-R24, schema 9060) was not read or changed.

## 1. The four steps (Owner said "start" 2026-12-20 21:35 UTC)

| # | Step | Who | Authorization |
|---|---|---|---|
| 1 | BR gate and full regression on main `0b46644` (PG16 C, PG17 C, PG17 ICU); proof that main carries the signed release of tag `V2.0-R02` (`ad168ce`) unchanged | Claude | none (no production, no test instance) |
| 2 | Short independent check by ChatGPT (prompt: `docs/v2/GoLive_V2.0-R02_Review_Prompt.md`) | Owner starts it | — |
| 3 | Rehearsal on the hosted test instance: V1.0-R24 → V2.0-R02 upgrade, then clean start | Claude | Owner, separately |
| 4 | Production window (section 3) | Claude and Owner | Owner, separately for each step |

## 2. Owner decisions (2026-12-20)

- 21:35 UTC: no rollback plan is needed; nothing has to be kept, because this is the real go-live.
- 21:38 UTC: the data now in production is cleared; after go-live the ledger is rebuilt from bank statements.
- 21:39 UTC: no final export of the V1 data; the Owner authorizes clearing it (it was loaded during development: seven
  accounts, one statement, two frozen drafts, per the 2026-12-04 handoff).

## 3. Route: upgrade in place, then clean start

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
4. **Run from the tag.** The upgrade tool, the production release gate and a real install refuse any checkout but the tag's
   commit (`COMMIT_MISMATCH`, `RELEASE_TAG_MISMATCH`): production runs from a checkout of `V2.0-R02` = `ad168ce` with
   `--commit ad168ce97d68b692725b7ba04c7a41c5e32cb3d0`, never from main.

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

## 6. Open items

- Step 2: ChatGPT's check (prompt ready).
- Step 3 needs the Owner's authorization; the deployment mechanics (Worker deploy, migrator connection) are confirmed in the
  rehearsal before production.
- The scheduled backup (runbook step 6) is activated before the clean start, or a manual V2 backup is run.
- The synthetic provider-session Drive folder and the five test mails stay until the Owner decides (21:33 UTC).
