<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# WP13 host, AI-ENTRY, skills, lifecycle, queue and clean start: 9086–9088

Status: built 2026-12-17 on `v2/draft05-impl` (PR #86, draft). Builder-tested: every WP13 acceptance leaf below passes on
synthetic fixtures with local doubles for Drive, Docs and the AI hosts (three-cluster regression in "Regression"). Nothing is
deployed or activated, no real Drive folder is moved, no real instance is reset, and no paid service is used. The system is
single-user (D2, D2a): no member feature is added. Plan row: "WP13 | Host, AI-ENTRY, skills, lifecycle, queue, clean start |
V4-12, HOST, LIFE, QUEUE, S13, INT-1…3, INT-7, INT-8".

| Part | Requirement | Acceptance |
|---|---|---|
| database invariants: deferred and immediate predicates, append-only history, exact retries, ownership history, external audit-chain verification | BR-INT-1, BR-INT-2, BR-INT-3, BR-INT-7, BR-INT-8 | AT-BR-INT-1 `predicates` `mutation`, INT-2 `corrections`, INT-3 `commands` `gateway`, INT-7 `history`, INT-8 `external_verifier` |
| queue backstop, scheduler outage alert and catch-up, no work from a rolled-back command | BR-BKP-2 | AT-BR-QUEUE `dispatcher` `sim` `rollback` |
| upgrade from the production release, AI-ENTRY compatibility, test/production isolation, release gates, legacy mail retired | BR-INST-1, BR-OPS-3, BR-OPS-4, BR-IN-6 | AT-BR-LIFE `upgrade` `ai_entry` `isolation` `gates` `legacy_mail` |
| one active runtime-instructions version, expiry, rollback, skill copies in step, both hosts equal, uncited tax claim refused | BR-AI-2, BR-AI-5 | AT-BR-HOST `db` `gateway` |
| AI work sessions read the month's operating log first and end with one entry; unattended jobs write one line | BR-AI-7, BR-BKP-4 | AT-BR-S33 `sessions` `job_lines` `repo_scan` |
| instance document formats and version identity | BR-GEN-8, BR-AI-2 | AT-BR-S34 `formats` `instructions` `backup_docs` |
| clean start: four separate Owner authorizations, final archive verified, trial data cleared, old derived folders archived, first real intake | BR-RST-1, BR-RST-2 | AT-BR-S13 `dry_run` |

## Part 1: integrity, queue, lifecycle (migration 9086, commit 3a1dd5d)

- **Queue watch (AT-BR-QUEUE).** `bnx.dispatcher_state` keeps the time of the last backstop tick and the last tick that read
  the database. `bnx.wrk_dispatch_watch` runs before the dispatcher claims work: a backstop tick more than 3 h 5 min after the
  previous one (the backstop period plus one tick) alerts the Owner once (`SCHEDULER_GAP`, with the gap in minutes), and
  every queued item older than that bound is reported once (`QUEUE_DELAYED`) before the tick processes it. Idle ticks stay
  KV-only (AUD-046): the watch never wakes the database on its own.
- **Field checks.** `cmd_record_ownership` and `cmd_set_account_scope` answer `VALIDATION_FAILED` naming the field instead of
  a raw CHECK or cast error (AT-BR-INT-3, INT-7).
- **AI-ENTRY compatibility (V4-12).** `bnx.ai_entry_schemas()` lists the contract versions this release understands
  (`ai-entry/2.1`, `ai-entry/2.2`); `config_create` refuses any other (`AI_ENTRY_INCOMPATIBLE`) on every path;
  `q_config_status` reports `ai_entry` and `data_class`.
- **Data class binding B9 (BR-INST-1).** The Worker's `BNX_DATA_CLASS` (synthetic when unset) must equal the database's data
  class, or the Worker fails closed (503): a test Worker never serves a real instance and a production Worker never serves a
  synthetic one. The installer writes the class once, renders `BNX_DATA_CLASS`, keeps the installed class on a re-run and
  refuses another (`MIXED_DATA_CLASS`).
- **Release gates (BR-OPS-3, BR-OPS-4).** `tools/s4/release_gate.py` refuses a release with `GATE_MISSING:<gate>` for version,
  changelog, issues, regression, manifest, migrations, rollback, tag, log, data class and authorization.
- **Legacy mail retired** (Owner decision 2026-12-17 17:06 UTC; BR-IN-6, deferred from WP5): `MAIL_EXACT_FETCH`, discovery of
  mail items and processing of mail attachments are refused (`JOB_RETIRED`); fetch results staged before 9086 are rejected
  (`MAIL_FETCH_RETIRED`); `cmd_register_mail_source` is dropped and retired from the catalog. `mail_source`, `mail_item` and
  their records stay as history.

## Part 2: runtime instructions, skills, sessions, operating log (migration 9087, commit 54abd7d)

- **Runtime instructions (BR-AI-2, BR-GEN-8, D7).** One Google Doc in the household's Drive. A version is its Drive revision
  id plus the SHA-256 of its plain-text export. `cmd_record_runtime_instructions` records a version (BASE or TEMPORARY with
  `expires_on`; ROUTINE or OWNER_APPROVAL; an AI names its issue and tests). The active version is derived from events, never
  stored, so exactly one is active once one was activated; a TEMPORARY version ends at the start of the day after
  `expires_on` in the instance time zone without any job, and the version below it applies again. An OWNER_APPROVAL change
  recorded by an AI waits for the Owner in the app (`cmd_decide_runtime_instructions`). `cmd_rollback_runtime_instructions`
  returns to a version that was active before. `q_runtime_instructions_check` answers MATCH only for the active revision and
  hash; an edited Doc is STALE until a new version is recorded and activated.
- **Skill copies (BR-AI-2).** The installer records the release's skills (`bnx.skill_release`, from `skills/INDEX.csv`). Each
  AI host reports the copies it holds (`sys.skills.report_copies`); each released skill is IN_STEP, STALE or MISSING, each
  other copy CANDIDATE, RETIRED_COPY or UNKNOWN; a mismatch notifies the Owner.
- **AI work sessions and the operating log (BR-AI-7, D6).** `sys.session.start` records the month, revision id and export hash
  of the log the host read (another month is refused) and returns earlier sessions that never ended (same connection, or
  any host after 12 hours) as UNFINISHED, so the host writes them into the log. `sys.session.end` is refused while the log
  revision is unchanged. `sys.oplog.check_entry` checks the five parts of an end-of-session entry and refuses excluded values
  (SIN, card and account-like numbers, phone numbers, postal addresses).
- **Job lines (BR-BKP-4).** Every backup and restore-drill run writes one line (local time, kind, outcome, counts, reason
  codes, `ref KIND:<id>`; no personal detail) through a database outbox; the `OPLOG_APPEND` job appends the lines to the
  month's Doc (created when missing) and markers make it idempotent. It is step 0 of every scheduled firing.
- **Evidence citations (BR-AI-7, BR-GEN-4).** `fin.evidence.check`: a figure needs a ledger version and a visible record, a tax
  claim a visible tax slip or document; the operating log and index summaries are never evidence.
- **Host equivalence (AT-BR-HOST).** The Claude and ChatGPT host profiles see the same tools and the same canonical results
  for the same grants and inputs (identity fields excepted); a mismatched instance binding is refused.
- **Document formats (BR-GEN-8).** `apps/executor/bnx_exec/docformats.py` holds the format of each instance document class
  (operating log, runtime instructions, Tax Knowledge, AI reports: Google Doc; the index: Google Sheet; the AI-ENTRY instance
  file: Markdown; originals, report archives, tax packages, backups: immutable files).
- Skill `balnexa-operating-log` 0.1.0 (candidate); AI-ENTRY template `ai-entry/2.2`; the release manifest pins both.

## Part 3: the clean start (migration 9088, commit ccab4ac)

BR-RST-1: a final encrypted archive, verified recoverable, before an authorized real reset; trial business data cleared;
originals, configuration, reference and category seed data, skills, runtime instructions, the Issue-Log and historical
backups kept; old managed derived folders archived, not destroyed. BR-RST-2: the archive move, the reset, a production
deployment and the first real-data intake are four separate Owner authorizations; approving a document, a push or a test
fixture confers none of them.

### Owner authorizations

The Owner records each authorization in the app (Settings, *Record an authorization for a clean-start step*;
`cmd_record_owner_authorization`, Owner and PWA only): the action (`ARCHIVE_MOVE`, `RESET`, `PRODUCTION_DEPLOY`,
`FIRST_REAL_INTAKE`), the day it was given (today or up to 30 days before), a reference to where it was given (up to 120
characters) and an optional note. Excluded values (SIN, card, account or phone numbers, addresses) are refused. An
authorization is valid for 30 days, at most one per action is AVAILABLE, and the step that needs it consumes it once, in its
own transaction, so a refused step consumes nothing. The Owner can withdraw an available one with a reason. The state
(AVAILABLE, USED, WITHDRAWN, EXPIRED) is derived from two append-only tables.

### Table classes

`bnx.clean_start_class` classifies all 208 tables: CLEAR 129 (122 business, 7 operational such as idempotency records, work
items, OAuth codes and outbox), PARTIAL 12, KEEP 67. A table without a class (a later migration that forgot to add one) or a
class without a table stops the archive and the reset (`CLEAN_START_UNCLASSIFIED`). The PARTIAL rules:

| Table | Kept |
|---|---|
| `bnx.institution` and its names, identifiers, relationship events, brand-issuer events, retired codes | seed and verified institutions (and any a kept mail route names); pending and rejected discoveries go |
| `bnx.ledger_account` | categories (category version); the ledger accounts of cleared accounts go |
| `bnx.ai_connection`, `bnx.ai_connection_subset` | connections and their taxpayer and document-class consent; the account-currency consent is emptied (those ids are gone) |
| `bnx_intake.external_index_source` | index sources, disabled: their index is archived; the Owner enables one again for the new index |
| `bnx_intake.staging_payload`, `bnx.exec_lease` | payloads and leases referenced by kept backup records |

Kept as a whole, among others: the audit chain (`bnx_audit.audit_event`, BR-INT-8; the reset is its own audit event), the
ledger state (the ledger version moves on), members and parties, configuration, categories, function scopes, skills and
runtime instructions, AI sessions, backup runs, keys and drills, owner authorizations and clean-start events.

### The final archive

`bnx.clean_start_final_archive` takes the newest VERIFIED backup run with a PASS restore drill and compares the business
tables of now with the backup's header facts (row count and SHA-256 per table): MISSING, UNVERIFIED (no PASS drill), STALE
(names the tables that changed after it) or VERIFIED. After a reset, that backup is pinned: latest-only retention never moves
it to the Drive trash and its keys are never pruned (9088 modifies `backup_trash_due` and `backup_key_prune_after` of 9084).

### Steps (operator tool `deploy/clean_start.py`, migrator identity only)

1. `plan`: read-only. Classification, final archive, authorizations, archive and hold state, rows to clear, and the blockers
   of the archive and of the reset.
2. `archive --root ROOT_FOLDER_ID`: consumes `ARCHIVE_MOVE` before anything moves, then moves 30-Processed, 40-Exports,
   40-Reports (and any `--item`, for example the document index spreadsheet) into one new folder "Clean-start archive
   YYYY-MM-DD" under the data root. `--mode move` uses the Drive API and needs the `drive` scope (`drive.file` cannot move
   files Balnexa did not create); `--mode verify --archive-folder-id ID` checks a move the Owner made in Drive. Every item is
   checked afterwards (in the archive folder, not trashed, same file count and bytes) before the archive is recorded. A run
   that stopped half way resumes with the same authorization. Never archived: 00-Governance, 20-Inbox (originals),
   25-Mail-Intake, 50-Skills, 60-Daily-Log, and anything that is or holds the backup vault or an instance document folder
   (by id, `PROTECTED_FOLDER`). 90-Review-exchange is not archived by default.
3. `reset --confirm DBNAME`: one transaction under an advisory lock. Refused unless every table is classified, the final
   archive is VERIFIED, the archive is done and no unattended job holds a lease (`CLEAN_START_JOB_RUNNING` names when the
   last lease ends); then consumes `RESET`. One TRUNCATE of the CLEAR tables and of the append-only PARTIAL tables (whose kept
   rows are copied and inserted again), the other PARTIAL rules, the ledger version moves on, a RESET event and an audit event
   with counts only. Identities are not restarted. Since 9092 the reset locks every table it clears before it compares them with
   the final archive (`CLEAN_START_BUSY` after 15 seconds; `GOLIVE_R02_01_Clean_Start_Lock.md`).
4. From then until the first real intake, a statement-level trigger on each intake entry table (drafts, journals, intake
   batches and items, onboarding jobs, mail reads, statements, source transactions, balance observations, documents,
   evidence, document and institution discoveries, account proposals) consumes `FIRST_REAL_INTAKE` and records FIRST_INTAKE,
   or refuses `OWNER_AUTHORIZATION_MISSING`. Creating accounts and categories is set-up and not held; an opening balance is (it
   is a journal). A restore is never held.

`sys.clean_start.status` (`q_clean_start_status`; app and AI hosts, read-only) shows the hold, the archive state, the
final-archive candidate, the authorizations and the latest events. `PRODUCTION_DEPLOY` is recorded here; its consumer is the
WP14 deployment procedure.

### Defect found by the regression and fixed in 9088

The first three-cluster regression of part 3 (commit d5ceb1e) failed AT-BR-S10, S11, S16, S19, S27 and S28 on every cluster
with `VALIDATION_FAILED` `kind`. Cause: the field checks added to `cmd_record_ownership` in 9086 (part 1) accepted only
`legal_owner` and `beneficial_owner`, while the table also allows `tax_allocation` (9070, WP6), so every tax allocation was
refused. The part-1 leaves record legal and beneficial ownership only, so they did not show it. 9088 replaces the function
(forward fix; 9086 is not edited) with the table's three kinds and no other change; the six leaves are its positive cases and
the part-1 field-check cases its negative ones. The same run found that ten WP13 tools had curated input schemas without
output schemas (AT-OUT-02); 9088 now carries their output schemas.

The full regression of that fix (ab229e5) passed on PG16 C and PG17 ICU and failed one suite on PG17 C: AT-REG-18 refused an
institution reassignment with `SIN_CANDIDATE`. Cause, present since 9006: the audit subject of `cmd_reassign_account_institution`
named the two institution UUIDs `from` and `to`, keys the SIN guard does not treat as identifiers, so a UUID whose last group
holds a Luhn-valid 9-digit run (about 0.1 % of UUIDs; institution UUIDs are made at install) refused every reassignment to or
from that institution. A static sweep of all audit subjects and all command input schemas then found one more of the same class:
`cmd_file_tax_document` audits its request with the revised document's UUID under `revision_of`. 9088 renames the subject keys
(`from_institution_id`, `to_institution_id`) and audits `revision_of` as `revision_of_id` (the request and its idempotency hash
unchanged), as 9030 and 9047 did for the earlier cases. AT-REG-18 now also reassigns to an institution whose UUID holds a run
made at run time, and AT-SIN-03 (run_s4_core23.py) fails if a new command parameter carries a UUID under a key the guard does
not exempt.

## Tests

| Leaf | Fixture | What it shows |
|---|---|---|
| AT-BR-INT-1 `predicates`, `mutation` | INT1_predicates.json | each predicate: a valid control commits, a violation fails before or at commit with its pinned error class, ledger unchanged |
| AT-BR-INT-2 `corrections` | INT2_corrections.json | posted journals cannot be changed; reversal and replacement append linked events, old hash kept |
| AT-BR-INT-3 `commands`, `gateway` | INT3_commands.json | concurrent exact retries: one receipt, one effect; changed body refused; other actor refused; failure before commit leaves nothing; unknown command 404 |
| AT-BR-INT-7 `history` | INT7_ownership.json | ownership revisions with effective-date ties, as-of reads, negative and over-100 % refused |
| AT-BR-INT-8 `external_verifier` | INT8_audit_chain.json | an independent verifier accepts the intact chain against an anchor and rejects an edited or truncated one |
| AT-BR-QUEUE `dispatcher`, `sim`, `rollback` | INT3_commands.json | hint suppressed after commit, scan by the next backstop plus one tick, once; outage alert and catch-up; a rolled-back command enqueues nothing |
| AT-BR-LIFE `upgrade`, `ai_entry`, `isolation`, `gates`, `legacy_mail` | LIFE_lifecycle.json | upgrade from the production release keeps ledger hashes; AI-ENTRY versions; data-class isolation; each missing gate; legacy mail refused |
| AT-BR-HOST `db`, `gateway` | HOST_adapters.json | both host profiles equal; mismatched binding and uncited tax claim refused; one active instruction version, expiry, rollback; stale skill copy |
| AT-BR-S33 `sessions`, `job_lines`, `repo_scan` | S33_operating_log.json | log read first, one entry, Current status replaced, unfinished session recorded; one line per backup or drill; no excluded value in the repository |
| AT-BR-S34 `formats`, `instructions`, `backup_docs` | S34_document_formats.json | each document class's format; the instruction check fails after an edit until recorded; backup and restore keep each export |
| AT-BR-S13 `dry_run` | S13_clean_start.json | see below |
| AT-BR-S13 `reset_race` (9092) | S13_clean_start.json | a posting committed while the reset waits is kept and the reset refused (`GOLIVE_R02_01_Clean_Start_Lock.md`) |

AT-BR-S13 runs the whole clean start on a synthetic instance with a mock Drive and the real backup and restore code. Oracle
literals: balances at the first backup A 3735.70 / C 0.00 and at the final archive A 3735.70 / C 12.75. Negative cases: five
malformed authorizations (future day, older than 30 days, unknown action, phone number in the reference, unknown field); the
runtime roles cannot call the migrator functions (42501) and the tool refuses a runtime connection; no backup (MISSING); the
archive without `ARCHIVE_MOVE` moves nothing; the reset without the archive (`CLEAN_START_ARCHIVE_MISSING`), with a job
holding a lease (`CLEAN_START_JOB_RUNNING`), after a late posting (STALE), with an undrilled backup (UNVERIFIED), with the
wrong confirmation and with a withdrawn `RESET`; a Drive 403 under `drive.file` leaves the archive STARTED and it resumes;
protected folders refused by name and by id; the first intake refused until `FIRST_REAL_INTAKE`. Positive path: 81 rows
cleared in 129 tables, every PARTIAL table keeps exactly its rule's rows, 29 seeds kept, the pending institution removed,
configuration and schema head unchanged, audit chain verifies, no privilege violation, the old AI connection answers
NOT_AVAILABLE for balances (empty consent), the next day's retention trashes the old backup but not the pinned final archive,
the final archive restores from Drive to the oracle balances, and the first intake gives a frozen draft with no journal, then
after approval one journal and one movement. The real Drive move and the real reset are Owner steps (provider case).

## Owner decisions

- 2026-12-17 16:27 UTC: ChatGPT reviews PR #86 once, after WP14.
- 2026-12-17 17:06 UTC (decision card): retire both legacy mail items deferred from WP5 (the `MAIL_EXACT_FETCH` job and
  `cmd_register_mail_source`); tables and records kept.

## Internal decisions (made in this package, listed for the Owner)

1. The queue bound is the backstop period plus one tick (3 h 5 min); a gap alerts once, each overdue item is reported once.
2. AI-ENTRY 2.1 and 2.2 are understood; any other version is refused on every configuration path.
3. Binding B9: the Worker's data class defaults to synthetic and must equal the database's; a mismatch fails closed.
4. The installer writes the data class once and refuses a different class on a re-run.
5. A runtime-instructions version is identified by Drive revision id plus export SHA-256; the active version is derived from
   events; a temporary version ends at the start of the day after its expiry day in the instance time zone, with no job.
6. An AI may record only the instruction file already recorded (`RI_OTHER_FILE`); an OWNER_APPROVAL change by an AI waits
   for the Owner in the app.
7. Skill copies are compared by the SHA-256 of SKILL.md; a mismatch notifies the Owner.
8. A session that never ended is reported at the next start of the same connection, or of any host after 12 hours.
9. Unattended jobs write the operating log through a database outbox and one `OPLOG_APPEND` job (idempotent markers), so a
   job never edits the Doc directly; the month's Doc is created when missing.
10. The instance time zone is the financial policy's, America/Toronto when unset.
11. The audit chain is kept across the reset; the reset is its own audit event (counts only).
12. Seed and verified institutions are kept; pending and rejected discoveries are cleared.
13. Parties are kept (they include the Owner's household); their aliases learned from trial data are cleared.
14. Identity sequences are not restarted (numbers continue; nothing reads meaning into them).
15. AI connections are kept and their account-currency consent emptied rather than revoked: their tools answer NOT_AVAILABLE
    until the Owner adds the new accounts, and no host has to reconnect.
16. Index sources are kept but disabled; the Owner enables one for the new index.
17. Authorizations are valid 30 days, at most one AVAILABLE per action, consumed once by their step.
18. The first-real-intake hold applies only after a reset; setting up accounts and categories is not held, an opening balance
    is.
19. The archive comes before the reset; the reset needs a VERIFIED final archive (PASS drill, business tables equal now).
20. The final archive is pinned: never trashed by retention, its keys never pruned.
21. 90-Review-exchange is not archived (review notes are governance history, not business data).
22. The reset is confirmed by typing the database name, so a command meant for the test instance cannot reset another.
23. The archive has a move mode (Drive API, needs the `drive` scope) and a verify mode (the Owner moves in Drive), because
    Balnexa's `drive.file` scope cannot move folders it did not create.
24. The backup vault and instance document folders are protected by id, not only by name.
25. The intake hold is an AFTER statement trigger with a transition table, so an insert of no row is not an intake and a
    multi-row insert consumes one authorization.
26. Originals stay in Drive (20-Inbox and 25-Mail-Intake are never archived); their trial records in the database are
    cleared, so the first real intake registers them again.
27. The reset waits for running unattended jobs rather than cancelling their leases (conservative; see open items).
28. The CHANGELOG entry for V2 is written with the release in WP14, as for WP1–WP12.
29. The ten WP13 tools with curated output schemas (sessions, runtime instructions, skill copies, citation and log-entry checks,
    Owner authorizations) are called by AT-BR-HOST, S33, S34 and S13, where the harness output contract (AT-OUT-02) validates
    every call; AT-OUT-01 compares only their catalog entries with the overrides, as for the 9035 and 9043 tools.
30. AT-BR-S35 `upgrade_9084` expects every committed migration after 9084 and the newest head (head-relative), so a later
    work package's migration does not break it.

## Operator actions (for the deployment; none is done)

- Set `BNX_DATA_CLASS=real` on the production Worker with the deployment that carries 9086, or it fails closed (503).
- `OPLOG_APPEND`: add the `operating_log` folder to the variable `BNX_BACKUP_DOC_FOLDERS` of the backup workflow
  (`deploy/backup/backup.yml`), add `OPLOG_APPEND` to the Worker's `EXEC_JOBS` pin, and give the backup job's Google OAuth
  client the `documents` scope (or `drive.file` only, if Balnexa creates each month's Doc itself).
- Clean start of the real instance, each step only after the Owner's authorization is recorded in the app: `clean_start.py
  plan`, then `archive`, then `reset --confirm <database name>`. Run the reset at least 20 minutes after a scheduled backup
  firing, so no job lease is open.

## Open items

- The Gateway does not refuse a ledger tool call before `sys.session.start`; "read the log first" is enforced by the skill and
  AI-ENTRY and recorded by the session, not blocked.
- Real Drive and Docs behaviour of each host connector and of the backup OAuth client is a provider case (AT-BR-S33, S34,
  HOST); live Claude and ChatGPT qualification is separate.
- `docformats.check` is used by the tests; the backup job does not yet refuse a document of the wrong format.
- The AI-ENTRY instance file's SHA-256 is not recorded in the database.
- A host that rewrites a skill into its own native format reports a different SHA-256, so the copy shows STALE.
- The audit SIN guard exempts only uuid and hex values under id keys. A Drive file or revision id that happens to contain a
  9-digit Luhn-valid run would be refused as `SIN_CANDIDATE`; mock ids are digit-free. Proposed for WP14: exempt Drive-id
  values under id keys.
- AT-SIN-03 sees only the UUID parameters that input schemas declare; the inner fields of structured parameters are not
  declared yet, so a UUID inside one under a non-id key would not be found by it.
- `PRODUCTION_DEPLOY` is recorded but consumed only by the WP14 deployment procedure.
- Moving the real folders needs the `drive` scope; verify mode is the alternative.
- Derived objects in object storage that belonged to cleared records stay (unreferenced) until a cleanup job exists.
- A job that finds nothing to do leaves its lease until it expires (20 minutes), so the reset can be refused for up to 20
  minutes after a firing (`CLEAN_START_JOB_RUNNING` names the time).

## Regression

Local, on PostgreSQL 16 C (bnx16), 17 C (bnx17) and 17 ICU en-CA (bnx17i); records in `EVIDENCE/regression/` (index in its
README):

- d5ceb1e (not recorded; superseded): found the ownership-kind defect (AT-BR-S10, S11, S16, S19, S27, S28) and the missing
  output schemas (AT-OUT-02) on all three clusters, fixed in ab229e5.
- ab229e5, full regression (`2026-12-17_ab229e5_pg16-c`, `_pg17-c`, `_pg17-icu-en-CA`): BR acceptance 51 PASS, 0 FAIL,
  4 NOT_TESTED of 55 leaves on each cluster; black-box 51/51; PWA 34/34; every core suite passes on PG16 C and PG17 ICU, and on
  PG17 C all but AT-REG-18 (the `SIN_CANDIDATE` defect above); dispatcher simulation PASS.
- 39ee921, targeted re-run of the suites the fix touches (`2026-12-17_39ee921_rerun`): G0 40/40, run_s4_core1 12/12,
  run_s4_core2 12/12 (AT-REG-18 included), run_s4_core23 4/4 (AT-SIN-03 included), BR 51 PASS, 0 FAIL, 4 NOT_TESTED, PWA 34/34,
  on all three clusters.

The four NOT_TESTED leaves are outside WP13: AT-BR-INT-9 and AT-BR-REG (cases not yet implemented), AT-BR-S08 (provider case:
real Drive and mail access by an AI host) and AT-BR-S31 `host_reading` (live host). Builder-tested only; not independently
verified.
