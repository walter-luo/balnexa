# Balnexa V1 — Amendment 03: Multi-Instance Configuration, Incremental Maintenance and Financial Mail Handoff

| Field | Value |
|---|---|
| Document ID | `BNX-V1-AMEND-03-V1.0` |
| Owner change | `BNX-V1-OWNER-DELTA-2026-11-01` (Owner-approved requirements, 2026-11-01) |
| Status | One integrated, versioned design and acceptance amendment. **Documentation only**: no code deployed, no Morning Schedule change, no mailbox connection or folder change, no message moved, no database or cloud resource, no cost, no real data, no M0. |
| Builds on | Owner Requirements Book V1.2, V1 Baseline V1.2, Technical Choices Book V1.1, Amendment 02 V1.0, AI-ENTRY schema `bnx-ai-entry/1.1` (Draft-03/04 companions). All preserved unchanged. |
| Unchanged | Architecture C / H-A; AI-first, ChatGPT-primary interaction; complete non-AI PWA menu tasks; R01–R34 mapping; F1–F7 plus standalone R28 (open-ended loans, verified terms); wallet and payment classifications; Chinese bank codes and bilingual display; deterministic double entry; Owner Gate, provenance, grants, independent backups; no new recurring paid model API; AUD-001…054 and NEW-048…052 identifiers and statuses |
| Machine artifacts | `schemas/bnx-ai-entry-2.0.schema.json`, `schemas/bnx-mail-handoff-1.0.schema.json`, `examples/` (synthetic), `amend03_check.py` → `amend03_check.log` (9/9 PASS, author run) |

**Statement classes used below.**
- **[OWNER]**: requirement text from the Owner change. Binding.
- **[PROPOSED]**: Claude design. An independent designer (S2/S4) may replace it with a written justification, as for the Technical Choices Book.
- **[FACT]**: provider documentation, linked in §16.
- **[UNVERIFIED]**: capability not yet demonstrated; §12 gives the exact test.

---

## 1. What changes

| # | Change | Effect on earlier documents |
|---|---|---|
| 1 | One maintained codebase serves many independent instances; each instance has its own Project ID, AI-ENTRY, Drive root, Neon database, Cloudflare resources, credentials, ledger, evidence, reports and backups (§4) | Elaborates OR-P-02. No change to Architecture C. |
| 2 | AI-ENTRY becomes the **Instance Configuration and AI Access Contract** (§3). Schema `bnx-ai-entry/2.0` is the successor of 1.1: same file, same verifier family, same digest rule, lossless field mapping. | 1.1 described AI-ENTRY as a backend projection with "no independent authority". In 2.0 it is authoritative for **configuration** (bindings, endpoints, intake, operating settings). It still grants **no permission**: permissions come only from the connection and the grants in Neon. TR-01…TR-14 are unchanged. |
| 3 | Explicit separation of AI-ENTRY, PWA Settings, Neon data and secret storage, with fail-closed binding checks (§5) | New |
| 4 | Release and incremental-maintenance procedure (§6) | New. Elaborates OR-S-05. |
| 5 | **Daily Morning Brief V2.3** (the "Morning Schedule", MS) is the single routine Gmail/Outlook discovery process. Balnexa runs no permanent mailbox-scanning job. (§7–§10) | **Supersedes, in Amendment 02:**<br>– §4, the Gmail/Outlook "history cursor" and "Neon budget polling" design;<br>– §5, "missed-run recovery from the stored change cursor";<br>– Technical Choices T-37.<br>**Retained from Amendment 02:**<br>– evidence registration and dedupe;<br>– sender validation;<br>– Outlook routing moves;<br>– the discovery workflow. |
| 6 | Balnexa's own mailbox credential, once authorized, is limited to:<br>– fetching the original of a handed-off message;<br>– the Amendment 02 Outlook moves;<br>– a bounded recovery fetch. | Narrows OR-I-10 |
| 7 | A scheduled AI task (the MS) takes part in intake | **Owner-selected exception to OR-P-06** ("AI use is manual and user-initiated"), limited to discovery and dispatch. The MS has no classification authority and no draft or posting capability. No new paid API (OR-P-05 holds). |

## 2. Requirement text added to the Owner Requirements Book [OWNER]

New IDs use the unused areas **N** (instance) and **H** (mail handoff). These requirements are normative from this amendment. The next consolidated Requirements Book will absorb them verbatim.

- **OR-N-01** One canonical application codebase serves multiple independent financial instances.
  - **Each instance has its own:**
    - unique, stable Project ID;
    - AI-ENTRY configuration;
    - Google Drive root folder;
    - Neon PostgreSQL environment;
    - Cloudflare resources and deployment configuration;
    - credentials and authorization policies;
    - ledger, financial evidence and reports;
    - backup and recovery configuration.
  - **All instances reuse the same:**
    - GitHub source and release artifacts;
    - migration definitions;
    - financial calculation modules;
    - PWA components;
    - REST/MCP interface specifications.
  - There is no central shared multi-household ledger.
  - A ChatGPT or Claude Project is an AI workspace, not a security boundary between instances.
- **OR-N-02** AI-ENTRY is the Balnexa Instance Configuration and AI Access Contract. It extends the existing AI-ENTRY schema and has nine sections:
  1. Project Identity;
  2. Application;
  3. Storage;
  4. Database;
  5. AI Integration;
  6. Intake;
  7. Localization;
  8. Notifications;
  9. Operations.

  Fields and metadata are in English. No password, API key, OAuth refresh token or database credential appears in AI-ENTRY or in GitHub.
- **OR-N-03** The four stores are separate:
  - **AI-ENTRY** defines instance identity, resource bindings, integration endpoints and controlled operating configuration;
  - **PWA Settings** manages authorized user preferences and supported day-to-day configuration;
  - **Neon** holds the authoritative financial and operational data;
  - **secret storage** is separate from all three.

  Existing data structures are not duplicated to mirror AI-ENTRY. Configuration versions are validated, and resource-binding checks fail closed.
- **OR-N-04** Maintenance and upgrades are incremental. They require:
  - one canonical repository;
  - versioned, immutable releases;
  - feature branches and reviewed pull requests;
  - scoped modifications;
  - automated unit, integration, regression and financial-integrity tests;
  - ordered, forward-compatible migrations;
  - per-instance migration and deployment verification;
  - independent backup, recovery and rollback.

  Routine changes never require rewriting the application: a newly discovered bank, an Outlook folder mapping, a payment provider, a localization change or a new account. New institutions normally register through the discovery workflow. Routine upgrades never reinitialize or replace an existing ledger.
- **OR-H-01** The existing Daily Morning Brief V2.3 is the single routine Gmail/Outlook financial-email discovery process. Balnexa creates no other permanent daily full-mailbox scan. The Morning Schedule never posts financial transactions.
- **OR-H-02** Responsibilities are divided as in §7.
- **OR-H-03** Every banking-related message is handed off, without requiring a recognized amount, a known template or successful extraction. This covers:
  - deposits and withdrawals;
  - account transactions;
  - card transactions;
  - statements;
  - transfers and repayments;
  - interest and loan notices;
  - annual fees and waiver conditions;
  - promotions and offers;
  - terms, service and other financial notices.

  Unknown or ambiguous messages enter an exception queue and never disappear silently. Security-sensitive content (authentication codes, recovery credentials, passwords) stays protected and is not unnecessarily exposed to AI hosts. Provenance is preserved through controlled evidence storage. Detailed classification belongs to Balnexa.
- **OR-H-04** A versioned Financial Mail Handoff contract applies (§8).
  - An AI-written summary alone is never financial evidence.
  - Transfer uses a supported bridge, an authorized reference fetch, or controlled evidence storage, always with verified receiver acknowledgement.
  - No automatic exchange between AI Projects is assumed.
- **OR-H-05** Discovery may be central, but instance data stays isolated. A bank code alone never determines the destination household. Messages with an unknown destination stay in a restricted unassigned state.
- **OR-H-06** The reliability rules of §9 apply:
  - checkpoints;
  - folder coverage;
  - at-least-once delivery with idempotent receipt;
  - duplicate and cross-source dedupe;
  - complete attachments;
  - Outlook moves and stable identifiers;
  - missed-run recovery;
  - failed-acknowledgement retry;
  - unknown bank;
  - unknown project;
  - AI-host unavailability;
  - cross-instance rejection.

  A source checkpoint never advances beyond verified coverage. A narrowly scoped recovery fetch is allowed; a second daily full-mailbox scan is not. The Morning Brief integration is pending implementation and verification, not operational.
- **OR-T-05** Acceptance for this amendment: §11 (AT-ISO, AT-CFG, AT-REL, AT-MH, AT-COV, AT-RTE) plus the PV-MH qualification tests in §12.

**Annotations to existing requirements.**
- **OR-P-06:** the scheduled MS is the only scheduled AI participant, and only for discovery and dispatch. Balnexa's own AI interpretation stays user-initiated, see §7.3.
- **OR-I-10:** reading of §1 row 6.
- **OR-I-12:** the move is triggered per handed-off message after its evidence registration commits.
- **OR-U-02:** placement without new menu items:
  - Settings and preferences → item 1;
  - mail sources and the bank-to-folder mapping → item 2;
  - the intake exception queue and the Owner-only unassigned register → item 4;
  - coverage, handoff receipts and release/config status → item 7.

  All of these must run without AI (AT-NOAI-01…07 extended).

---

## 3. AI-ENTRY 2.0 — Instance Configuration and AI Access Contract (deliverable 1)

### 3.1 Role, location and lifecycle [PROPOSED; role OWNER]

- **Location:** unchanged, `<instance Drive root>/Settings-Resources/AI-ENTRY.md`, with YAML front matter (the configuration) and a rendered body (guidance for AI hosts). GitHub holds only the schema, the verifier and a placeholder template; no instance values.
- **Authority:**
  - The front matter is authoritative for instance identity, resource bindings, endpoints, intake and operating configuration.
  - It is never authority for permissions, members, grants or financial data. Those live in Neon. Fields of class PROJECTION are rendered from Neon.
  - Inside CONTRACT arrays, `enabled_modes`, `enabled` and `verification` are also rendered from the Neon grant and PV records.
- **Lifecycle:**
  1. The Owner edits a copy (`generated_by: owner_draft`).
  2. `verify_ai_entry` 3.0.0 runs. It must pass.
  3. The Owner accepts it with T3 `cmd_accept_instance_config(config_version, config_sha256)`. Neon records `PENDING_DEPLOY`, and only the version and digest are stored as an anchor, not a mirror.
  4. Deployment renders the non-secret values into the Worker and executor configuration. Deploying is separately authorized.
  5. The Worker reports its deployed digest, and the record becomes `ACTIVE`.
  6. The backend regenerates the file (`generated_by: backend`) with the projections.

  AI hosts compare it with the live `get_ai_entry`, as in 1.1.
- **Verifier 3.0.0:**
  - **C1:** no native YAML dates.
  - **C2:** schema validation. Accepts 1.1 and 2.0, listed in `operations.config_validation.accepted_ai_entry_schemas`.
  - **C3:** forbidden content, the 1.1 list plus:
    - database URLs with passwords;
    - Google access and refresh tokens;
    - private keys;
    - Neon and Google API keys;
    - `age` secret keys;
    - fields named like secrets.
  - **C4:** the 1.1 cross-field rules, at their new paths.
  - **C5:** the digest = SHA-256(RFC 8785 JCS(front matter − `config_sha256` − `generated_at`)), unchanged.
  - **C6:** binding rules:
    - C6.1: environment/data class versus authorization;
    - C6.2: resource names derived from the Project ID;
    - C6.3: the instance itself is never listed as a peer;
    - C6.4: an intake client is enabled only with recorded verification;
    - C6.5: handoff mode requires a dispatch client and sources;
    - C6.6: recovery fetch requires an authorized credential, and `secret_ref` must agree with the credential state;
    - C6.7: the instance's own schema version is accepted.

### 3.2 Sections and field classes

Field classes are annotated in the schema (`x-bnx-class`):
- **BINDING:** must equal the deployed resource; checked fail-closed.
- **SEED:** copied into Neon at bootstrap; Neon is authoritative afterwards.
- **DEFAULT:** initial value of a PWA preference.
- **PROJECTION:** rendered from Neon.
- **CONTRACT:** an AI access or intake rule.
- **REFERENCE:** a pointer to a secret or resource, never the secret itself.

| # | Section | Fields (2.0) | Class |
|---|---|---|---|
| 1 | `project_identity` | `project_id` (stable slug, never reused), `instance_uid` (1.1 `household_id`), `display_name`, `environment` (development/test/production), `data_class` (synthetic/real), `authorization_ref` | BINDING; display name SEED |
| 2 | `application` | `architecture` = C, `hosting_profile` (H-A/H-B), `installed_release` {version, release_manifest_sha256, schema_version} | CONTRACT / BINDING |
| 3 | `storage` | `drive` {root_folder_name, root_folder_id, marker_file `BALNEXA_INSTANCE.json`, verification}; `r2` {evidence_bucket, marker_object, activation (O-7)} | BINDING |
| 4 | `database` | provider neon, `neon_project_ref`, `database_name`, `pg_major`, `connections` {runtime/migrator/backup `*_secret_ref`} | BINDING / REFERENCE |
| 5 | `ai_integration` | `pwa_url`, `rest_endpoint`, `mcp_endpoint`, `instance_fingerprint`, `privacy_projection` (adds `secrets` to the excludes), `hosts` (1.1 `ai_hosts`), **`intake_clients`** (MS client: purpose `mail_discovery_dispatch`, scope ceiling, enabled, PV state), `member_directory` (projection), `workflows`, `ai_rules` | BINDING / CONTRACT / PROJECTION |
| 6 | `intake` | `manual_entry`, `file_imports` (formats, provider exports, `.eml` upload), **`mail`** {mode `morning_schedule_handoff`, handoff schema, `sources[]` (opaque `mbx-` reference, provider, coverage_home, baseline_start, folder scope, exclusions, overlap, alert threshold), `recovery_fetch` (requires open gap; `recurring_schedule` = false), `balnexa_mail_credential` (state, least-privilege scopes, secret_ref)}, `project_handoff` (1.1 projects/notification_targets, C-05), `onboarding` | CONTRACT |
| 7 | `localization` | `default_language`, `supported_languages` [zh-CN, en], `timezone_seed`, `display_currency` | DEFAULT / SEED |
| 8 | `notifications` | `channels` (pwa_inbox, ai_entry_projection, optional morning_schedule_summary), `annual_fee_reminders`, `reconciliation_alerts`, `coverage_alerts` (always on) | DEFAULT |
| 9 | `operations` | `backup` {vault_ref, age, key_registry_ref, job_ref, restore_drill_ref}, `config_validation` {verifier, fail_closed = true, accepted schemas}, `r0` | REFERENCE / CONTRACT / PROJECTION |

**Why 2.0 rather than 1.2.** The Owner's nine-section organization moves existing fields, for example `household.timezone` → `localization.timezone_seed`. An additive 1.2 would hold the same value in two places, which OR-N-03 forbids. 2.0 is the same standard with a mechanical, lossless mapping. The verifier accepts both during migration.

### 3.3 What never goes into AI-ENTRY

- Secrets of any kind.
- Mailbox addresses: an `mbx-` reference stands in, and the address lives in Neon `mail_source`, visible to the Owner only.
- Account numbers, suffixes, holder names and balances.
- Folder-to-bank mappings; those are Neon data.
- Routing rules that name addresses.

These follow from the 1.1 `excludes` list and verifier C3, both kept.

### 3.4 1.1 → 2.0 mapping (checked by K3)

| 1.1 path | 2.0 path |
|---|---|
| `household.household_id` / `display_name` | `project_identity.instance_uid` / `display_name` |
| `household.default_language` / `timezone` / `reporting_currency` | `localization.default_language` / `timezone_seed` / `display_currency` |
| `backend.pwa_url` / `mcp_endpoint` / `instance_fingerprint` | `ai_integration.*` (same names) |
| `privacy.*` | `ai_integration.privacy_projection.*` (excludes ⊇ 1.1 list) |
| `members` / `ai_hosts` / `workflows` / `ai_rules` | `ai_integration.member_directory` / `hosts` / `workflows` / `ai_rules` |
| `projects[relationship=self].project_id` | `project_identity.project_id` |
| other `projects`, `notification_targets` | `intake.project_handoff.known_projects`, `.peers` |
| `onboarding` / `r0` | `intake.onboarding` / `operations.r0` |
| `schema`, `config_*`, `generated_*`, `effective_from` | same keys |

Every 1.1 path has exactly one 2.0 target. Mapping the Draft-03 example reproduces every value (K3 PASS). The new 2.0 fields have no 1.1 source:
- environment, data class, authorization;
- application, storage and database;
- REST endpoint and intake clients;
- intake channels;
- supported languages;
- notifications;
- backup and config validation.

---

## 4. Multi-instance resource isolation (deliverable 2) [OWNER principle; mechanisms PROPOSED]

### 4.1 Per-instance versus shared

**Per instance:**

| Resource | Naming |
|---|---|
| Project ID | `project_id` slug |
| Instance UID | ULID `hh_…` |
| AI-ENTRY | in the instance's Drive root |
| Drive root | Owner-created folder; `BALNEXA_INSTANCE.json` marker holding project_id and instance_uid |
| Neon | its own project and database, with its own runtime, migrator and backup roles and their credentials |
| Cloudflare | Worker or Worker environment, KV namespace, R2 bucket `bnx-<project_id>-evidence` with a marker object, secrets |
| Cloud Run | Jobs and executor service identity |
| GCS vault | `bnx-<project_id>-vault`; `age` keys and their registry |
| OAuth | clients and grants, audience-bound to this instance's endpoints |
| Mail | credential, if authorized |
| Data | ledger, evidence, reports and archive |
| Recovery | backup and restore drill records |

**Shared by all instances:**

| Item | Form |
|---|---|
| Source code | one GitHub repository |
| Releases | release manifests and artifacts (Worker bundle, PWA bundle, executor image digest) |
| Migration definitions | ordered and checksum-locked (shared definitions, executed per instance) |
| Seed data files | institution seed, import mappings, localization catalogs |
| Interface specifications | REST/MCP, AI-ENTRY schema, handoff schema |
| Tests and verifier | shared |

### 4.2 Isolation invariants

- **ISO-1:** No component holds credentials for two instances. The release has no multi-instance connection configuration, and no code path connects to two instance databases.
- **ISO-2:** Every token, session and intake grant is audience-bound to one instance. Another instance's token is rejected before any query.
- **ISO-3:** Each instance's Neon database holds a singleton `instance_identity` row (project_id, instance_uid, created_at), written once at bootstrap and immutable. A bootstrap that finds the row refuses to run, so no reinitialization is possible.
- **ISO-4:** The binding checks B1–B7 (§5.2) fail closed.
- **ISO-5:** A backup carries instance_uid. A restore into an environment with a different identity is refused, except through the documented restore-as-new-instance procedure, which creates a new Project ID.
- **ISO-6:** The Morning Schedule is not an instance and holds no ledger. Its routing view contains only references and metadata (§10). The coverage-home unassigned register is mailbox-owner metadata, not another instance's financial data.
- **ISO-7:** AI Projects (ChatGPT/Claude) are workspaces. An AI conversation may serve several instances only through separate, separately authorized connections. Text from one instance's conversation is untrusted input to another.

---

## 5. AI-ENTRY, PWA Settings, Neon and secret storage (deliverable 3)

### 5.1 Where each item lives (authoritative home; no mirroring)

| Item | Authoritative home | Changed by | Others hold |
|---|---|---|---|
| Project ID, instance UID, environment, data class | AI-ENTRY (BINDING) | set at creation; never changed | Neon `instance_identity` anchor; Drive/R2 markers; Worker env |
| Release version, schema version | release manifest + Neon migration ledger | upgrade procedure (§6) | AI-ENTRY reports them (BINDING check) |
| Drive root, R2 bucket, GCS vault, Neon project/database, endpoints | AI-ENTRY | Owner config change (§3.1) | deployment configuration (rendered, non-secret) |
| Connection strings, OAuth client secrets, refresh tokens, mail tokens, `age` private keys | **secret storage** (Cloudflare secrets / GCP Secret Manager / Owner offline keys) | Owner or operator, under authorization | AI-ENTRY `*_secret_ref` only; Neon key-fingerprint registry |
| AI hosts, intake clients: definitions and scope ceilings | AI-ENTRY (CONTRACT) | config change | — |
| PV results, enabled modes, AI connection grants, intake grants | Neon | Owner in PWA item 1 | AI-ENTRY projection |
| Mail sources: reference, provider, coverage home, baseline, overlap | AI-ENTRY | config change | Neon `mail_source` holds the address (Owner-only) |
| Bank → Outlook folder mapping; multi-instance routing rules | **Neon** (`mail_folder_route`, `mail_route_rule`) | Owner in PWA item 2 | — |
| Handoff items, receipts, coverage manifests, watermarks, unassigned register | Neon | system (intake commands) | MS receives receipts and watermarks |
| Institutions and names, accounts, holders, cards and fee conditions, ledger, loans and terms, members and grants, import queues, reconciliation, financial policies, audit | Neon | commands through the Owner Gate | AI-ENTRY projections where already defined (members) |
| Household time zone, reporting currency | Neon versioned financial policy | Owner T3 command | AI-ENTRY SEED (initial value only; drift shown as a warning) |
| Member language, display preferences, notification opt-ins | PWA Settings (stored in Neon `member_preference`) | the member | AI-ENTRY DEFAULT |
| Localization strings | release artifact (catalog files) | patch release | — |
| Provider import mappings | Neon data (versioned), seeded from release data files | data update | — |

**PWA Settings never writes AI-ENTRY.** A setting that lives in AI-ENTRY changes only through a new config version (§3.1). The PWA can prepare that draft for the Owner.

### 5.2 Fail-closed binding checks [PROPOSED]

| ID | Check | When | On failure |
|---|---|---|---|
| B1 | Worker `BNX_PROJECT_ID` = Neon `instance_identity.project_id` = AI-ENTRY `project_id`; `instance_uid` equal | first request per isolate; re-check at most every 10 minutes | `cmd_`/`authn_`/intake writes refused (HTTP 503 `BNX_BINDING_MISMATCH`); only `q_health` diagnostics |
| B2 | deployed config digest ∈ {ACTIVE, PENDING_DEPLOY} recorded in Neon | same | same |
| B3 | release supports the database `schema_version` (manifest range) | same; before migrations | same; upgrade procedure stops |
| B4 | Drive root marker and R2 marker contain this project_id and instance_uid | executor job start; before any Drive/R2 write | job aborts before writing |
| B5 | backup header instance_uid = target identity | restore | restore refused (ISO-5) |
| B6 | handoff `destination_project_id` = own; `source_ref` bound here; intake grant audience = this instance | every handoff call | batch `REJECTED_CROSS_INSTANCE` / `REJECTED_UNAUTHORIZED`; nothing stored except a rejection audit row (batch_id, reason) |
| B7 | token or session audience = this instance | every REST/MCP call | 401; no query executed |

---

## 6. Release and incremental-maintenance procedure (deliverable 4) [OWNER rules; procedure PROPOSED]

### 6.1 Repository and release

- **Branches and tags:** one canonical repository. `main` is protected; every change is a feature branch plus a reviewed pull request. Releases are SemVer tags `vMAJOR.MINOR.PATCH` and are immutable: a tag is never moved, and a fix is a new patch release.
- **Release manifest** (`release-manifest.json`, published with its SHA-256) contains:
  - version, commit, tag;
  - artifact digests (Worker bundle, PWA bundle, executor image digest);
  - the ordered migrations as (id, SHA-256);
  - `schema_version_after` and `supports_schema_from` (N-1 compatibility);
  - accepted AI-ENTRY schemas;
  - the handoff schema version;
  - data-file versions (institution seed, import mappings, catalogs);
  - an SBOM reference.

  Only artifacts listed in a manifest are deployable (AT-REL-01).
- **CI test layers** (PG16 and PG17):
  - unit tests;
  - integration tests (real runtime roles, T-60);
  - regression tests (Draft-04 negative controls, AT-MUT);
  - financial-integrity tests (F1–F7 and R28 golden oracles, INV-*, BAL01–12);
  - black-box API tests;
  - the AI-ENTRY verifier fixtures;
  - handoff contract fixtures.

  CI never touches an instance.

### 6.2 Migrations: ordered and forward-compatible

- **Expand/contract.** A release N migration may only add or widen schema, so that release N-1 still runs. A later contract migration may remove or narrow schema only after every instance runs a release that no longer needs it, and only after a verified backup.
- Migrations stay checksum-locked and run as the restricted migrator (T-10, AUD-049 unchanged).
- No down-migrations. Rollback is application-level (§6.4) or a restore.

### 6.3 Per-instance upgrade, one instance at a time

1. **Pre-checks:**
   - verifier PASS on the current AI-ENTRY;
   - B1–B4 green;
   - the latest backup verified (restore-tested within the policy window, DR document);
   - the release manifest supports the current schema.
2. **Rehearsal:** apply the migrations to a disposable copy restored from that backup. A Neon branch is used only where separately authorized. Run the post-deploy suite on the copy.
3. **Owner approval for production instances:** the manifest SHA-256 and the instance.
4. **Migrations:** apply as `bnx_migrator`. A tampered or out-of-order migration aborts (AT-MIG).
5. **Deploy:** the Worker and executor images by digest.
6. **Post-deploy verification:**
   - B1–B4;
   - health queries;
   - **ledger fingerprint unchanged**: `ledger_version`, journal count, per-account-currency balances and the F1–F7/R28 golden outputs at the pre-upgrade version must be byte-identical (AT-REL-02);
   - the AI-ENTRY regenerated with the new `installed_release`;
   - a `release_install_event` recorded in Neon.
7. **On failure:**
   - before step 4: abort, nothing changed;
   - after step 4: application rollback (§6.4), or restore by the DR procedure.

### 6.4 Rollback

- An application rollback to N-1 is allowed while the schema is in the expand phase (`supports_schema_from` ≤ current).
- After a contract migration, rollback is a restore from the pre-upgrade backup into the same identity (ISO-5), followed by replay of approved work under the DR procedure.
- The ledger is never reinitialized (ISO-3).

### 6.5 Changes that need no rewrite

| Change | Mechanism | Code release? |
|---|---|---|
| Newly discovered bank | Amendment 02 discovery workflow (Neon data) | no |
| Outlook folder mapping | Neon `mail_folder_route` via PWA item 2 | no |
| New or changed payment-provider export | versioned import mapping (data) + institution record | no, unless a new file-format primitive is needed (minor release) |
| Localization fix | catalog file | patch release, scoped to the catalog |
| New financial account | `cmd_` through the Owner Gate | no |
| New feature or report | feature branch → minor release (+ expand migration) | yes, scoped |

---

## 7. Morning Schedule and Balnexa responsibilities (deliverable 5)

### 7.1 Responsibility matrix [OWNER; obligations PROPOSED]

| Activity | Morning Schedule (Daily Morning Brief V2.3) | Balnexa instance | Owner |
|---|---|---|---|
| Scan authorized Gmail and Outlook sources daily, all folders except the configured exclusions, including rule-moved banking folders, Junk and Deleted Items | **Does** | no scheduled scan (recovery fetch only, §9) | authorizes sources |
| Discover and identify likely banking messages; over-inclusion is acceptable | **Does** | — | — |
| Preserve provider message references and routing metadata | **Does** (handoff fields) | stores them | — |
| Route to the destination instance | **Does**, using the routing published by instances (§10) | re-validates (B6) | defines multi-instance rules; resolves unassigned items |
| Hand off every banking message, with no amount, template or extraction required | **Does** | receives; acknowledges durably | — |
| Coverage manifest per source and run; failures and unresolved routing | **Does** | computes the verified watermark | sees alerts |
| Obtain the complete original message and attachments | REFERENCE_FETCH: no. EVIDENCE_UPLOAD: uploads the original bytes, if the host can (PV-MH-04) | **fetches or verifies**; executor SHA-256 | authorizes the mail credential |
| Evidence and provenance; sender validation from raw headers | — | **Does** (Amendment 02 §4) | — |
| Classification and AI interpretation of nonstandard correspondence | — (hints only) | **Does** (§7.3) | invokes the AI session |
| Transaction drafts, statement reconciliation tasks, annual-fee and waiver records, financial knowledge items | — | **Does**, as drafts | approves through the Owner Gate |
| Outlook folder move | — | **Does**, after evidence commit (Amendment 02 §5) | maps folders |
| Post transactions | **never** | only through the Command Core after the Owner Gate | approves |

### 7.2 Obligations the MS must meet once it is changed (implementation needs separate authorization)

Not done now: the active MS is not modified.

1. Use the intake-only connection to each bound instance: scopes `intake.mail_handoff.submit`, `intake.mail_coverage.read`, `intake.mail_routing.read`, `intake.unassigned.submit`.
2. Each run:
   1. read the routing and the verified watermarks;
   2. scan the window [min watermark − overlap, now];
   3. submit `MAIL_ITEMS` batches of ≤ 100 items;
   4. submit `UNASSIGNED_ITEMS` to the coverage home;
   5. submit one `COVERAGE_MANIFEST` per source and receiver.
3. Report a message as handed off only on a receipt. State coverage gaps exactly.
4. Never put an amount, account digits or security-code content into the Morning Brief text. Do not copy message bodies into the handoff.
5. Keep no state that Balnexa depends on: the contract is stateless on the MS side.

### 7.3 Where Balnexa's AI interpretation runs [PROPOSED within existing OR-P-05/06]

Balnexa has no model of its own and adds no paid API.

- **Deterministic steps run automatically in the executor, without AI:**
  - fetch and verification;
  - evidence registration;
  - sender validation;
  - dedupe;
  - institution matching;
  - statement and attachment detection.
- **AI interpretation runs when the Owner (or a member with the grant) opens an AI-host session and works the intake queue** through MCP tools on masked `ai_eligible` evidence (O-3):
  - `list_intake_items`;
  - `get_intake_item_masked`;
  - `propose_transaction_draft`;
  - `propose_knowledge_item`;
  - `propose_annual_fee_record`.

  Queue items wait durably until then. Outputs are drafts: confirmation goes through a Dynamic UI card or the PWA (C-01), then the Owner Gate.
- **Option, not decided, not requested now:** the Owner could later allow the same scheduled MS session to run this interpretation step after handoff. That would extend the OR-P-06 exception. Default: no.

---

## 8. Financial Mail Handoff interface contract (deliverable 6) [PROPOSED; field list OWNER]

### 8.1 Transport and authentication

- MCP tool `submit_mail_handoff(envelope)` or REST `POST /api/v1/intake/mail-handoffs` on the destination instance.
- Supporting reads:
  - `q_mail_handoff_status(batch_id | canonical_key)`;
  - `q_intake_routing`;
  - `q_mail_coverage_watermarks`;
  - `q_unassigned_assignments` (coverage home only).
- Authentication: an OAuth 2.1 intake grant (T-32) issued by **this** instance to the MS client. It is audience-bound, scope-limited and revocable on the next request (OR-M-05).
- The grant cannot call any other `cmd_`, cannot read any financial data, and cannot create drafts (AT-MH-11).
- Every call is audited with channel `ai_intake_dispatch` (OR-S-10).
- Schema: `bnx-mail-handoff/1.0` (envelope) and `bnx-mail-handoff-receipt/1.0`. Unknown major versions are rejected with the supported list.

### 8.2 Message types

- `MAIL_ITEMS`: 1–100 items for one destination.
- `COVERAGE_MANIFEST`: one source and window, carrying **only this receiver's** canonical keys plus counts.
- `UNASSIGNED_ITEMS`: coverage home only; minimized metadata.

### 8.3 Owner field list → contract field

| Owner field | Contract field |
|---|---|
| Source provider and mailbox | `source.provider`, `source.source_ref` (opaque), `source.folder_ref` |
| Stable message identifier | `message_ref.internet_message_id` (RFC 5322 Message-ID) + `provider_message_id` + `provider_id_type` (`gmail_id`, `graph_immutable`, `graph_rest`) |
| Source and receipt timestamps | `timestamps.provider_received_at`, `header_date`, `discovered_at`; receipt `received_at` |
| Sender and subject | `sender.address`, `display_name`, `auth_results_as_reported` (advisory; Balnexa re-reads the raw headers); `subject` (null for security-sensitive) |
| Tentative institution code | `tentative.institution_code`, `tentative.category` (hints; never authoritative) |
| Authorized destination Project ID | `destination_project_id` (B6) |
| Complete original-content reference | `content.mode` + `message_ref` (REFERENCE_FETCH) or `evidence_objects[raw_message]` (EVIDENCE_UPLOAD) |
| Attachment references | `content.attachment_manifest[]`, `evidence_objects[attachment]` |
| Idempotency key | `batch_id` (envelope) + **receiver-derived** `canonical_key` = `mhk1|provider|source_ref|mid:<Message-ID, angle brackets removed, lower-cased>` (`pid:<provider id>` only if Message-ID is absent). Stored as its SHA-256. The MS computes no hash, because AI hosts cannot be trusted to hash. |
| Processing and delivery status | receipt `items[].status`, `processing_state`; `q_mail_handoff_status` |
| Receiver acknowledgement | receipt with `batch_status = COMMITTED`, returned only after the transaction commits |
| Error and retry state | statuses `CONFLICT`, `REJECTED_*`; dispatcher retry rules (§9); exception queue |

### 8.4 Content modes, in order of preference

1. **REFERENCE_FETCH.**
   - The Balnexa executor fetches the original:
     - Gmail: `users.messages.get` `format=RAW`;
     - Outlook: `GET /messages/{id}/$value` with `Prefer: IdType="ImmutableId"`, re-resolving by `internetMessageId` if the ID is stale [FACT].
   - Gmail RAW is unavailable under the metadata-only scope [FACT], so the scope is `gmail.readonly`.
   - Until the Balnexa mail credential is authorized, items stay `EVIDENCE_PENDING`, never evidence. The Owner can satisfy them by uploading the `.eml` in the PWA, which needs no AI.
2. **EVIDENCE_UPLOAD.**
   - The MS writes the original bytes (raw `.eml` and attachments) into the instance's controlled intake location (`Intake/Mail/` under the instance Drive root, or the upload endpoint).
   - The executor recomputes the SHA-256. It checks that the raw Message-ID, Date and From equal the handoff metadata; a mismatch becomes an EXCEPTION.
   - Feasibility is [UNVERIFIED] (PV-MH-04).
3. **METADATA_ONLY.**
   - Mandatory for `SECURITY_SENSITIVE`, which also requires a null subject and note. Used otherwise only when neither mode above is possible.
   - Never evidence and never a draft.
   - For security-sensitive items, the executor (when authorized) fetches the original into **restricted evidence**: Owner-only, `ai_eligible = false`, excluded from every AI projection and report. This preserves provenance without AI exposure.

`dispatcher_note` is untrusted AI text, shown for triage only. **No AI summary is ever evidence** (AT-MH-05).

### 8.5 Receiver semantics [PROPOSED]

**Accept:**
- One transaction inserts the `mail_handoff_item` rows, the audit and the outbox work item (AUD-006/046 path), then returns the receipt.
- The receipt is sent only after commit. A crash before commit means no receipt, and a retry later.

**Idempotency, on the stored key:**

| Case | Result |
|---|---|
| New key | `ACCEPTED` |
| Same key, same immutable fields (Message-ID, received time, sender) | `ALREADY_ACCEPTED` with the original `receipt_id`; or `LOCATION_UPDATED` when only folder or provider ID changed (an Outlook move) |
| Same key, different immutable fields | `CONFLICT`; nothing changes; exception item (OR-S-02 analogue) |

**Rejection:** `REJECTED_SOURCE_NOT_BOUND`, `REJECTED_INVALID`, batch-level `REJECTED_CROSS_INSTANCE` / `REJECTED_UNAUTHORIZED` (B6).

**Processing states:**
- `EVIDENCE_PENDING`
- → `EVIDENCE_REGISTERED` | `EVIDENCE_INCOMPLETE` | `METADATA_ONLY_RETAINED`
- → `QUEUED_FOR_INTERPRETATION`
- → `DRAFTED` | `KNOWLEDGE_RECORDED` | `NO_FINANCIAL_CONTENT` | `EXCEPTION`

**Every accepted item reaches a terminal state:** items still not terminal after 14 days are flagged in the exception queue. Nothing disappears silently.

**Downstream rules:**
- Unknown sender institution → Amendment 02 discovery (`PENDING_VERIFICATION`). Never inferred from a display name.
- Promotions and terms → `financial_knowledge_item`: institution, kind, validity dates, evidence link, DRAFT → CONFIRMED. Never a journal entry.
- Annual-fee and waiver notices → F6 card fee-condition drafts.

---

## 9. Source completeness, acknowledgement, retry and recovery (deliverable 7)

- **R-01 Coverage unit.** A coverage unit is (source mailbox, time window), where the window is on the provider receive time (Gmail `internalDate`; Graph `receivedDateTime`).
- **R-02 Folder inventory.**
  - Every run enumerates **all** folders minus the configured exclusions:
    - Outlook: all mail folders including child folders, i.e. the rule targets, Junk and Deleted Items;
    - Gmail: all mail including Spam and Trash.
  - Outlook delta tracking is per folder [FACT], so folder enumeration is explicit.
  - A folder present in the previous manifest but missing now makes the window incomplete until the Owner acknowledges the change (AT-COV-04).
- **R-03 Window status.** A window is `COMPLETE` only if the inventory is complete and every folder is `COMPLETE`.
- **R-04 Verified watermark** (receiver, per source):
  - It is the largest *t* reachable from `baseline_start` through windows that are COMPLETE and whose listed keys for this receiver are all accepted, where each window starts at or before the current watermark.
  - An incomplete or not-fully-accepted window **never extends** the watermark, and it **does not block** a later complete window that re-covers the same range.
  - This formulation is the corrected one. The first draft let an incomplete window block forever; simulation K8 found it, and the rejected rule is kept as a negative control that fails liveness in 300/300 runs.
- **R-05 Next window.**
  - The next window starts at min(verified watermark over the bound receivers) − `overlap_hours` (default 48) and ends at now.
  - The first run starts at `baseline_start`.
  - Date windows with overlap are used instead of provider cursors. Gmail history records are typically kept for at least a week, may be shorter, and expire with HTTP 404 [FACT]. A date window needs no MS-side state and recovers missed runs automatically.
- **R-06 Delivery.**
  - An item counts as delivered when its receipt status is ACCEPTED, ALREADY_ACCEPTED, LOCATION_UPDATED or RECORDED_UNASSIGNED.
  - CONFLICT and REJECTED_* keep the window open for that receiver and appear as exceptions.
- **R-07 Retry and at-least-once delivery.**
  - Within a run, up to 3 attempts with backoff.
  - A lost acknowledgement is harmless because receipt is idempotent.
  - Anything not acknowledged is re-sent by the next run through the overlap, because the watermark has not moved.
- **R-08 Duplicate email.**
  - The same message re-sent, moved or found in two folders has the same canonical key.
  - A copy in another mailbox (forwarding) has another key, but evidence dedupe on Message-ID + raw SHA-256 (Amendment 02) makes it a duplicate evidence link with no second draft (AT-COV-07).
- **R-09 Cross-source transaction dedupe.**
  - A draft from an email notice is `SUPPORTING` until matched with the statement or export line (AUD-019 matching, Amendment 02 §6).
  - There is never a second journal entry (AT-COV-06, with AT-REG-12 and AT-PAY-02).
- **R-10 Attachment completeness.**
  - The executor compares the parsed MIME parts with `attachment_manifest`.
  - A mismatch makes the item `EVIDENCE_INCOMPLETE`, followed by one refetch. If it still mismatches, it becomes an `EXCEPTION`.
- **R-11 Outlook moves.**
  - The canonical key does not depend on folder or provider ID.
  - Immutable IDs survive moves within the mailbox, but change when a message goes to an archive mailbox or through export and re-import [FACT]. Re-resolution by Message-ID covers both cases.
  - Balnexa moves only after evidence commit (Amendment 02 §5).
- **R-12 Missed runs.** Missed runs are recovered automatically by R-05. No checkpoint advances past unverified coverage (R-04).
- **R-13 AI-host unavailability.** When now − watermark > `coverage_alert_hours` (default 36):
  - a coverage alert appears in PWA item 7 and the AI-ENTRY projection (and optionally the MS summary);
  - the no-AI fallback is uploading `.eml` files and statements in the PWA;
  - a recovery fetch may follow.

  Interpretation-queue items simply wait (§7.3).
- **R-14 Recovery fetch** (Balnexa executor). All of these must hold:
  - the credential is authorized;
  - `recovery_fetch.permitted` is set;
  - an open gap exists (R-13).

  Its scope:
  - window [watermark − overlap, now], capped at `max_window_days` (14 by default; a longer gap needs one Owner confirmation per chunk);
  - the configured folders only;
  - one run per Owner trigger.

  It writes a manifest with `run_kind` RECOVERY and the same handoff path. A recurring schedule is forbidden (schema `recurring_schedule` = false; AT-COV-05).
- **R-15 Known limit.** A message permanently deleted before any scan cannot be recovered. This is stated, not hidden.
- **R-16 Unknown bank.** A message from an unknown bank is still handed off (for a single-binding mailbox) and enters discovery.
- **R-17 Neon budget.** One run per day means a few batch calls and wake-ups per day, and no polling (consistent with AUD-046; measured at M0-F).

---

## 10. Cross-instance routing and privacy (deliverable 8)

### 10.1 Routing [PROPOSED; principles OWNER]

1. **Binding.** An instance accepts a mailbox only if the mailbox's `source_ref` is in its AI-ENTRY `intake.mail.sources`. The address is in its Neon `mail_source` and is Owner-confirmed.
2. **Routing view.** The MS reads `q_intake_routing` from every instance it is connected to. Each returns:
   - its bound sources with addresses, which go to this authenticated intake client only and never into a file;
   - `coverage_home`;
   - at the coverage home, the Owner's explicit `mail_route_rule` entries: (source, observed sender domain or verified institution, observed recipient address) → project.
3. **Decision:**
   - exactly one instance bound to the source → dispatch there;
   - several bound → an explicit rule must select exactly one, otherwise the item is `UNASSIGNED` (`MULTIPLE_BINDINGS`). The institution code alone never decides;
   - none bound → the message is not part of Balnexa intake.
4. **Unassigned register** (coverage home only, Owner-only):
   - contents: provider references, received time, sender domain, subject with all digits removed (null for security-sensitive), reason, candidate projects;
   - never in reports, AI projections or AI-ENTRY;
   - the Owner assigns with `cmd_assign_unassigned_mail`; the MS dispatches on its next run; the target re-validates (B6);
   - the record is then reduced to reference + status.
5. **Receiver re-validation (B6)** rejects a foreign destination or an unbound source. Nothing is stored except a rejection audit row.

Account-suffix routing (e.g. "card ending 1234") is **not** used in V1. It would put account hints into routing data held by an AI host. It is backlog item BL-MH-01.

### 10.2 Privacy rules

- **P-01** The handoff carries no message body. A security-sensitive item carries no subject and no note.
- **P-02** Each receiver sees only its own items and keys, plus counts in the manifest.
- **P-03** Mailbox addresses never appear in AI-ENTRY, GitHub or reports.
- **P-04** AI hosts in Balnexa read only masked, `ai_eligible` evidence (O-3). Full account numbers stay in the backend.
- **P-05** The intake grant has no read access to financial data. The optional `alerts.summary.read` scope (off by default) returns counts only.
- **P-06** Whatever the MS host retains in its own history is outside Balnexa's control. The MS obligations in §7.2 minimize it.
- **P-07** The MS host must not depend on an Owner device being on (OR-P-04, AUD-036; PV-MH-06).

---

## 11. Acceptance tests (deliverable 9)

**Status key:**
- **DESIGN_CHECKED:** decided by the author's static or simulation check K1–K9 (`amend03_check.log`). Not independent verification.
- **NOT_IMPLEMENTED:** the product test does not exist yet.

**Gates:** G0 = offline with mocks (synthetic mailboxes, two disposable PostgreSQL databases); G1 = cloud, separately authorized; G2 = product.

### 11.1 Isolation (AT-ISO)

| ID | Test (positive / negative) | Gate | Status |
|---|---|---|---|
| AT-ISO-01 | Two synthetic instances from one release: distinct Project ID, database, Drive root, R2 bucket, vault and secrets; credential inventory shows no shared secret (+) | G0 / G1 | NOT_IMPLEMENTED |
| AT-ISO-02 | Instance A token or session used on instance B REST/MCP → 401; no query executed (−) | G0 | NOT_IMPLEMENTED |
| AT-ISO-03 | Worker configured with B's database secret → B1 mismatch; all writes refused; `q_health` reports the cause (−) | G0 | NOT_IMPLEMENTED |
| AT-ISO-04 | Executor whose Drive or R2 marker names another instance → aborts before any write (−) | G0 | NOT_IMPLEMENTED |
| AT-ISO-05 | Backup of A contains no B data; restore into B refused; restore-as-new-instance creates a new Project ID (+/−) | G0 | NOT_IMPLEMENTED |
| AT-ISO-06 | Static: no code path or configuration with two instance database connections; the MS routing view holds no financial content (−) | G0 | NOT_IMPLEMENTED |

### 11.2 Configuration (AT-CFG)

| ID | Test | Gate | Status |
|---|---|---|---|
| AT-CFG-01 | AI-ENTRY 2.0 example passes C1–C6 and the digest (+) | G0 | DESIGN_CHECKED (K1) |
| AT-CFG-02 | Inline database URL, refresh token, private key, e-mail, secret-named field, mailbox address, plain value in a `*_secret_ref` → fail (−) | G0 | DESIGN_CHECKED (K2: N01–N06, N13) |
| AT-CFG-03 | Production with synthetic data, wrong R2 bucket, unverified intake client enabled, recovery without credential, recurring recovery, self as peer, missing dispatch client, coverage alerts off, digest mismatch → fail (−) | G0 | DESIGN_CHECKED (K2: N07–N12, N14–N16) |
| AT-CFG-04 | 1.1 → 2.0 lossless mapping; every property classified (+) | G0 | DESIGN_CHECKED (K3, K4) |
| AT-CFG-05 | Deployed digest ∉ {ACTIVE, PENDING_DEPLOY} → writes refused; accept → deploy → ACTIVE sequence (+/−) | G0 | NOT_IMPLEMENTED |
| AT-CFG-06 | Changing `timezone_seed` or `display_currency` after bootstrap changes no Neon policy, balance or F1–F7/R28 digest; drift warning shown (−) | G0 | NOT_IMPLEMENTED |
| AT-CFG-07 | A PWA Settings preference change never alters AI-ENTRY or financial data; an AI-ENTRY-held setting changes only through a new accepted config version (+/−) | G0 | NOT_IMPLEMENTED |
| AT-CFG-08 | The rendered AI-ENTRY contains no field excluded by `privacy_projection` (−) | G0 | NOT_IMPLEMENTED |

### 11.3 Release and maintenance (AT-REL)

| ID | Test | Gate | Status |
|---|---|---|---|
| AT-REL-01 | Deploying an artifact whose digest is not in the release manifest is refused (−) | G0 | NOT_IMPLEMENTED |
| AT-REL-02 | Upgrade N-1 → N on a populated synthetic instance: ledger fingerprint and F1–F7/R28 golden outputs byte-identical; no reinitialization (+) | G0 | NOT_IMPLEMENTED |
| AT-REL-03 | Bootstrap on an existing instance (`instance_identity` present) refused (−) | G0 | NOT_IMPLEMENTED |
| AT-REL-04 | Tampered or out-of-order migration aborts | G0 | existing AT-MIG (TESTED_R1, author) |
| AT-REL-05 | Application rollback N → N-1 during the expand phase works; after a contract migration, rollback requires a restore (+/−) | G0 | NOT_IMPLEMENTED |
| AT-REL-06 | New bank, folder mapping, provider mapping, new account: done with zero source-file changes; a localization fix touches only catalog files (+) | G0 | NOT_IMPLEMENTED |

### 11.4 Mail handoff (AT-MH)

| ID | Test | Gate | Status |
|---|---|---|---|
| AT-MH-01 | Valid batch → ACCEPTED receipts after commit; crash injected before commit → no receipt; retry accepted once (+) | G0 | NOT_IMPLEMENTED; schema DESIGN_CHECKED (K5) |
| AT-MH-02 | Same key and immutable fields re-sent → ALREADY_ACCEPTED with the same receipt_id; no second evidence or draft (+) | G0 | DESIGN_CHECKED (K8 I3); product NOT_IMPLEMENTED |
| AT-MH-03 | Outlook move: new provider ID, same Message-ID → same key → LOCATION_UPDATED (+) | G0 | DESIGN_CHECKED (K7, K8 I4) |
| AT-MH-04 | Same key with a different sender or received time → CONFLICT; nothing changed (−) | G0 | NOT_IMPLEMENTED |
| AT-MH-05 | Body text or an "AI summary" mode in the handoff → schema reject; METADATA_ONLY never becomes evidence or a draft (−) | G0 | DESIGN_CHECKED (K6) for the schema; pipeline NOT_IMPLEMENTED |
| AT-MH-06 | Fixtures for all nine §2 OR-H-03 categories, unknown template, no amount → each accepted and reaches a terminal state; none dropped (+) | G0 | NOT_IMPLEMENTED |
| AT-MH-07 | Unknown bank sender → handed off → one PENDING_VERIFICATION candidate (with AT-REG-04/05) (+) | G0 | NOT_IMPLEMENTED |
| AT-MH-08 | OTP / password-reset message → METADATA_ONLY, null subject; restricted evidence; absent from AI projections, MCP reads and reports (−) | G0 | DESIGN_CHECKED (K6) for the schema; pipeline NOT_IMPLEMENTED |
| AT-MH-09 | Statement e-mail with a PDF: all MIME parts registered with executor SHA-256; a missing part → EVIDENCE_INCOMPLETE → refetch → EXCEPTION; a statement creates a reconciliation task (+/−) | G0 | NOT_IMPLEMENTED |
| AT-MH-10 | Prompt-injection text in subject, note or body has no effect (extends AT-MAIL-03) (−) | G0 | NOT_IMPLEMENTED |
| AT-MH-11 | The intake grant calling any posting, draft or read-financial tool → refused at the database (AT-CMD-04 pattern) (−) | G0 | NOT_IMPLEMENTED |
| AT-MH-12 | An MS output claiming "handed off" without a receipt never advances the watermark (−) | G0 | DESIGN_CHECKED (K8 I2) |

### 11.5 Coverage and recovery (AT-COV)

| ID | Test | Gate | Status |
|---|---|---|---|
| AT-COV-01 | A failed or partial folder or inventory → window not COMPLETE → watermark unchanged (−) | G0 | DESIGN_CHECKED (K8 I2) |
| AT-COV-02 | Missed runs, folder failures, lost acknowledgements, transport failures, moves: every banking message before the watermark accepted exactly once; liveness after every complete run (+) | G0 | DESIGN_CHECKED (K8 I1–I4, I6 over 300 seeded runs; negative control fails I6) |
| AT-COV-03 | Lost acknowledgement → re-sent next run → ALREADY_ACCEPTED; watermark advances only after the manifest keys reconcile (+) | G0 | DESIGN_CHECKED (K8) |
| AT-COV-04 | Inventory includes rule-moved folders, Junk and Deleted Items; a new folder is included; a vanished folder blocks until the Owner acknowledges (+/−) | G0 mock / PV-MH-01 | NOT_IMPLEMENTED |
| AT-COV-05 | AI host down for N days → alert after 36 h; `.eml` upload path works without AI; recovery fetch only on an open gap, bounded, never recurring (+/−) | G0 | DESIGN_CHECKED (K8 I5; K2 N10/N11); product NOT_IMPLEMENTED |
| AT-COV-06 | E-mail notice + statement line + wallet export → one journal entry (+) | G0 | NOT_IMPLEMENTED |
| AT-COV-07 | The same message in Gmail and Outlook (forwarded) → one evidence object + duplicate link; no second draft (+) | G0 | NOT_IMPLEMENTED |

### 11.6 Routing (AT-RTE)

| ID | Test | Gate | Status |
|---|---|---|---|
| AT-RTE-01 | Single-binding mailbox → every banking message to that instance (+) | G0 | DESIGN_CHECKED (K9) |
| AT-RTE-02 | Same institution, mailbox bound to two instances, no unique rule → UNASSIGNED; Owner assignment → delivered exactly once (+/−) | G0 | DESIGN_CHECKED (K9) for the decision; product NOT_IMPLEMENTED |
| AT-RTE-03 | Destination B submitted to A → REJECTED_CROSS_INSTANCE; only a rejection audit row (−) | G0 | DESIGN_CHECKED (K9) |
| AT-RTE-04 | Unbound `source_ref` → REJECTED_SOURCE_NOT_BOUND (−) | G0 | DESIGN_CHECKED (K9) |
| AT-RTE-05 | Unassigned register: Owner-only; digits removed from subjects; reduced after dispatch; absent from reports and AI projections (−) | G0 | schema DESIGN_CHECKED (K6); product NOT_IMPLEMENTED |

### 11.7 Amendment 02 tests restated (IDs kept)

- **AT-MAIL-01** (Message-ID dedupe): realized by AT-MH-02/03 and AT-COV-07.
- **AT-MAIL-05:** **restated** as "missed-run recovery from the receiver watermark plus the overlap window; no Balnexa scanning job". Realized by AT-COV-02/05.
- **AT-REG-11:** unchanged, but the move is triggered per handed-off item after evidence commit.
- **AT-NOAI-01…07:** extended to:
  - PWA Settings;
  - folder mapping and routing rules (item 2);
  - the exception queue and unassigned register (item 4);
  - coverage, receipt and config status (item 7);
  - `.eml` upload.

---

## 12. Capabilities not yet verified, and the exact test for each

These are qualification tests for a future authorized phase (PV, G1 or M0 class). They are **not** architecture defects and get no AUD numbers.

| ID | Capability | Exact test |
|---|---|---|
| PV-MH-01 | The MS host enumerates every Outlook folder, including child folders that are rule targets, Junk and Deleted Items, and Gmail all-mail including Spam | Synthetic test mailbox with 30 messages over 6 folders, one of them filled by a rule. The manifest must list all folders and all 30 messages; repeat after adding a folder. |
| PV-MH-02 | The MS host returns the Internet Message-ID and a stable provider ID per message | Same mailbox. Message-ID present for 100 % of messages that have one; move 5 messages between runs; the keys are unchanged. |
| PV-MH-03 | Unattended scheduled calls to an instance MCP/REST tool with an OAuth intake grant, including token renewal (T-32 has no refresh token yet) | 7 consecutive scheduled runs with no human sign-in, every receipt COMMITTED; then revoke the grant → the next run is refused (OR-M-05). |
| PV-MH-04 | The MS host can deliver original bytes for EVIDENCE_UPLOAD | Upload 10 synthetic `.eml` files. The executor SHA-256 must equal the SHA-256 of the provider RAW for each. Otherwise the mode is disabled and REFERENCE_FETCH is used. |
| PV-MH-05 | The MS host keeps security-code content and amounts out of handoffs and the brief | 5 synthetic OTP/reset messages and 5 transaction notices. Handoffs show METADATA_ONLY with a null subject; the brief contains no digits from those messages. |
| PV-MH-06 | The MS runs with every Owner device off (OR-P-04) | 3 runs with every Owner device off; receipts COMMITTED. |
| COV-BASE-01 | Baseline of the current V2.3 coverage (the Owner reports partial coverage) | Run the unchanged V2.3 against the PV-MH-01 synthetic mailbox and record per-folder coverage. **Needs authorization; V2.3 is not modified.** |
| MAIL-CRED-01 | Balnexa reference fetch and Outlook move under least-privilege scopes (`gmail.readonly`; `Mail.Read`, or `Mail.ReadWrite` only if routing is enabled) | After security review and authorization: fetch RAW / `$value` for 10 messages; SHA-256 stable across two fetches; one move keeps the immutable ID. |
| M0-MH-01 | Executor MIME parsing and attachment hashing time and memory on Cloud Run | 50 synthetic messages up to 20 MB each (M0-B class). |
| M0-MH-02 | Neon compute-hours with a daily handoff | 30-day measurement (M0-F class, with AUD-046). |
| M0-ISO-01 | Free-tier limits for several instances under one Owner's accounts (Neon projects, Workers, R2 buckets) | Read the current provider limits at M0-A and provision two synthetic instances. Not assumed here. |

---

## 13. Traceability (deliverable 10)

### 13.1 Requirements

| Requirement | Effect | Where |
|---|---|---|
| OR-P-02 (Architecture C) | elaborated by OR-N-01 | §4 |
| OR-P-04 (cloud-only) | MS must not need an Owner device | PV-MH-06 |
| OR-P-05 (cost, no paid API) | unchanged; MS uses the existing subscription | §7.3 |
| OR-P-06 (AI manual) | Owner-selected exception for MS discovery and dispatch only | §1 row 7, §7.3 |
| OR-P-09 / OR-P-10 | `data_class`, `authorization_ref`; English keys; no secrets in GitHub | §3 |
| OR-M-04 / OR-M-05 | intake grant least privilege, revocation next request | §8.1, PV-MH-03 |
| OR-I-03 (O-3) | P-01…P-05; security-sensitive restricted | §8.4, §10.2 |
| OR-I-05 | executor SHA-256; originals preserved; summaries not evidence | §8.4 |
| OR-I-10 | narrowed (§1 row 6) | §8.4, §9 R-14 |
| OR-I-12 | move trigger per handed-off item | §11.7 |
| OR-I-13 | same pipeline for mail | §8.5 |
| OR-A-13 | unknown bank via discovery | R-16, AT-MH-07 |
| OR-B-02 / OR-B-03 | notices never double-count; statements → reconciliation tasks | R-09, AT-COV-06, AT-MH-09 |
| OR-S-02 | idempotency semantics for handoff | §8.5 |
| OR-S-05 | release, migration and rollback | §6 |
| OR-S-08 | Neon wake budget | R-17 |
| OR-S-10 / OR-S-11 | audit channel `ai_intake_dispatch`; secrets only in secret storage | §5, §8.1 |
| OR-U-01 / OR-U-02 | menu placement, `.eml` fallback, AT-NOAI extension | §2, §11.7 |
| OR-T-04 / new OR-T-05 | AT-MAIL restated; new suites | §11 |
| OR-N-01…04, OR-H-01…06 | new | §2 |

### 13.2 Existing AUD issues

Identifiers and statuses are unchanged. No finding is reopened and no new AUD issue is created.

| AUD | Relation |
|---|---|
| AUD-007, AUD-021, AUD-035 (AI-ENTRY resource, example, verifier reproducibility) | Their evidence concerns 1.1. Schema 2.0 and verifier 3.0.0 carry only author checks K1–K4; independent reproduction is pending, like AUD-035. |
| AUD-006, AUD-046 (outbox; lost wake-ups) | The handoff accept path uses the same outbox and work-item path. |
| AUD-011, NEW-051 (authentication; `bnx_authn` risk) | The intake grant is a new OAuth client type on the existing server. No change to the session model; NEW-051 stays OPEN_RISK. |
| AUD-012, AUD-025, AUD-031, AUD-038, AUD-050 (hosting and backup) | Applied per instance; ISO-5 adds an identity check at restore. |
| AUD-018, AUD-030 (evidence store; dedupe and privacy) | Mail evidence and restricted class. |
| AUD-019 (matching and dedupe) | R-08 / R-09. |
| AUD-032 (unattended ingestion specification) | The MS is the unattended discovery; processing stays in Balnexa's cloud. |
| AUD-036 (cloud-only) | PV-MH-06. |
| AUD-043 (M0 versus production resource isolation) | Complementary: §4 specifies isolation **between production instances**. AUD-043 is not modified. |
| AUD-048 (PWA acceptance separate from AI-host qualification) | PV-MH-* belong to the AI-host qualification track; the PWA path (`.eml` upload) belongs to AT-NOAI. |
| AUD-049 (restricted migrator) | Reused by §6.2. |

### 13.3 V1 baseline diff rows (continuing Baseline V1.2 §3)

| # | Requirement | Disposition |
|---|---|---|
| 37 | One codebase, many independent instances; AI Project ≠ boundary | ADDED (OR-N-01) |
| 38 | AI-ENTRY = Instance Configuration and AI Access Contract, 9 sections, schema 2.0 | MODIFIED (from the 1.1 projection-only role; OR-N-02) |
| 39 | Separation AI-ENTRY / PWA Settings / Neon / secrets; fail-closed bindings | ADDED (OR-N-03) |
| 40 | Incremental maintenance and releases | ADDED (OR-N-04) |
| 41 | Morning Schedule as the single mail discovery; no Balnexa scanning job | ADDED (OR-H-01); **supersedes** Amendment 02 §4 cursor polling and §5 cursor recovery |
| 42 | Hand off all banking messages; exception queue; security-sensitive protection | ADDED (OR-H-03) |
| 43 | Versioned handoff contract; summaries not evidence | ADDED (OR-H-04) |
| 44 | Cross-instance routing; unassigned register | ADDED (OR-H-05) |
| 45 | Coverage, watermark, retry and recovery | ADDED (OR-H-06) |
| 46 | OR-P-06 exception for the MS | MODIFIED (Owner decision 2026-11-01) |

### 13.4 Technical Choices Book rows (continuing V1.1; all PROPOSED)

| Row | Choice |
|---|---|
| T-70 | AI-ENTRY schema 2.0 with field classes; verifier 3.0.0 accepting 1.1 and 2.0 |
| T-71 | `instance_identity` singleton plus Drive and R2 marker objects; binding checks B1–B7 |
| T-72 | Release manifest; expand/contract migrations; per-instance upgrade procedure §6.3 |
| T-73 | Handoff via an intake-only OAuth grant and MCP/REST; receiver-derived canonical key; three content modes |
| T-74 | Date-window coverage with overlap and a receiver-side watermark, instead of provider cursors. **Supersedes T-37's cursor part**; T-37's API choice stays. |
| T-75 | Coverage home with an Owner-only unassigned register; explicit routing rules; no account-suffix routing |
| T-76 | AI interpretation through Owner-invoked AI-host sessions on masked evidence |

---

## 14. Process impact

- **S2 not started.** Upload these eight files to the Fable project:
  1. the previous five;
  2. this document;
  3. `bnx-ai-entry-2.0.schema.json`;
  4. `bnx-mail-handoff-1.0.schema.json`.

  The S2 kit V1.3 has all eight. In the §5.1 prompt of process plan V1.2:
  - replace "five project files" with "eight project files";
  - add: "Amendment 03 states Owner requirements (OR-N, OR-H) and PROPOSED mechanisms; adopt, improve or replace each PROPOSED mechanism with justification, and cover AT-ISO/CFG/REL/MH/COV/RTE in the test plan."
- **S2 already started.** Paste this into the same conversation, before Fable finalizes, and attach the three files:

  ```text
  Supplement (Owner change BNX-V1-OWNER-DELTA-2026-11-01): attached Amendment 03 and two JSON schemas. Treat §2 (OR-N-01…04,
  OR-H-01…06, OR-T-05) as mandatory requirements and every [PROPOSED] item as another architect's proposal you may adopt,
  improve or replace with justification. It supersedes Amendment 02's mail-cursor polling (§4) and cursor recovery (§5).
  Update your architecture, data model, API/MCP contracts, background work, test plan and work packages accordingly, then
  list the changed files.
  ```

- **S3:** use `S3_Comparison_Kit_V1.2.zip`, which adds `requirements/amendment03/`.
- **S5 (ChatGPT review):** include this amendment among the requirement documents.

## 15. Authorization boundary (what was not done)

Not done:
- no change to the active Morning Schedule;
- no Gmail or Outlook connection, read, move or deletion;
- no database, GitHub change, cloud resource or deployment;
- no M0;
- no spending;
- no real financial record.

The artifacts are documents, schemas, synthetic examples and an author check script run on synthetic data. Each action in §12 and every implementation step needs separate Owner authorization.

## 16. Sources (provider facts marked [FACT])

- Microsoft Graph — Obtain immutable identifiers for Outlook resources: https://learn.microsoft.com/en-us/graph/outlook-immutable-id
- Microsoft Graph — Get MIME content of a message: https://learn.microsoft.com/en-us/graph/outlook-get-mime-message
- Microsoft Graph — Delta query for messages (per folder): https://learn.microsoft.com/en-us/graph/delta-query-messages
- Gmail API — Synchronizing clients with Gmail (history retention, HTTP 404): https://developers.google.com/workspace/gmail/api/guides/sync
- Gmail API — Format enum (RAW; not available with the metadata scope): https://developers.google.com/workspace/gmail/api/reference/rest/v1/Format
