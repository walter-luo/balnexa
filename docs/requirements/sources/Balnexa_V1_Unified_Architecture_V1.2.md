# Balnexa — Family Finance Nexus (账知家) — V1 Unified Architecture V1.2 (S4 final design consolidation)

| Field | Value |
|---|---|
| Document ID | `BNX-S4-UA-V1.2` (supersedes `BNX-S4-UA-V1.0` and the V1.1 addenda; V1.0, V1.1, S4b and the S3/R1 baselines stay frozen) |
| Stage | S4 — V1.2 final design consolidation (process plan V1.4 §4.5) |
| Author role | Lead architect (Claude Fable 5.1, `claude-fable-5-1`) — the S4 owner; S4b (Claude Opus 5.5) and the ChatGPT cross-check are inputs, not co-authors |
| Date | 2026-11-05 |
| Nature | **Candidate implementation architecture.** Not an implementation authorization; no code, repository, Drive, mailbox, credential, cloud or data change; no runtime test executed; no PoC, M0 or expense. |
| Baselines | Structure/function: frozen Fable S2 V1.0 (`05c85f95…`). Engineering compatibility: Opus R1 Financial Core (git `5e39b6a2`; `frozen_sources.sha256` 57/57 per S4b). Binding inputs: S3 register/matrix/impact/report (frozen); S4 V1.0 (`2949c7a9…`); S4b Engineering Review V1.0 (`bde0bd3a…`; F01–F24); ChatGPT cross-check CROSS-01…07 and re-review RR-01/RR-02 (as recorded in the S4b re-review transcript; the V1.1 and re-review ZIPs were not available in this session — see Change Log §1). |
| Authority order | Delta 2026-11-03 + Addendum 2026-11-05 > Amendment 03 §2 > Amendment 02 + seed > Book V1.2 > Baseline V1.2. Process: V1.4. |
| Fixed | Architecture C, H-A, O-1…O-8, C-01…C-07, OWN-24…26, the V1 G2 contract, the Owner Gate and every financial-integrity, privacy and approval control. |
| Statement marking | **[OWNER_DECISION]** · **[PROPOSAL]** · **[DESIGN_CHECKED]** (static checks in this package, incl. DOC-LINT-01 actual results) · **[AUTHOR_RUNTIME_EVIDENCE]** (R1 author runs; not independent) · **[VERIFIED_INDEPENDENT]** none exists · **[NOT_IMPLEMENTED]** · **[PLATFORM]** dated first-party reads · **[OPEN]** Owner decision · scope tags V1-CORE / EXT-DOC / EXT-CRA / EXT-INSTALL / EXT-FED / AIHOST-QUAL |
| Cross-references | UA = this file; AE = AI-ENTRY contract; DL = document lifecycle; SI = shared index/e-mail; CRA; IL = installation/lifecycle; AIH = dual AI host; OBJ = `Balnexa_S4_R1_Object_Disposition_V1.2.csv`; XREF = `…_V1.1_to_V1.2_Xref.csv`; RES = `Balnexa_S4_ReReview_Findings_Resolution_V1.0.csv`; LINT = `Balnexa_S4_DOC_LINT_Results_V1.0.md` |

---

## 0. Executive summary

### 0.1 Executive Decision

**CONDITIONAL PASS at static design level — V1.2 is ready for the independent ChatGPT S5 audit.** All nine re-review findings (CROSS-01…07, RR-01, RR-02) and all 24 S4b findings (F01–F24) are closed **in design** with one authoritative text (no addenda), their dispositions and execution gates retained (RES). Nothing is closed at runtime: G0, G2, M0-A/C/E, AIHOST-QUAL, G-CRA-1, PV-DRV-01 and the Owner gates (O-7, O-8, RET-01, SEC-K, ODQ-22) remain open and are not claimed. Conditions for proceeding past S5: S5 finds no open P0 and every P1 bound to a gate and test; the Owner decisions in §14 keep their defaults or are decided.

### 0.2 What changed V1.0 → V1.2 (summary; detail in the Change Log)

| Area | V1.0 | V1.2 |
|---|---|---|
| Migrations | 0110–0121 (12), "runner unchanged" | **9002–9016 (15)** in the 9xxx lane; `run_migrations.py` **MODIFY** (two ordered lanes, B00x presence check) — S4B-F01, RR-01 |
| Object inventory | file-regex, 345 rows | effective-object inventory; 345 OBJ IDs preserved, 6 superseded definitions merged, 2 stale names fixed, 25 absent R1 objects added (OBJ-346…370), 12 new S4 objects (OBJ-371…382); XREF one-to-many — S4B-F02 |
| Append-only tables | ALTER + UPDATE on `balance_checkpoint`, `report_snapshot`, `document` | side tables `balance_observation_event`, `report_snapshot_artifact`, `bnx_doc.document_state_event`; write-once guard extended — S4B-F04, CROSS-06 |
| Roles | 8 (missing `bnx_stager`) | **9**: seven R1 roles + `bnx_fed_reader` (NOLOGIN until EXT-FED) + `bnx_stager` (LOGIN only when lease completions are enabled) — CROSS-01, S4B-F12 |
| Install/adopt | `install_household` MODIFY | R1 `install_household` **unchanged**; `install_household_v2` (fresh) and `adopt_existing_household` (upgrade) — CROSS-04, S4B-F18 |
| Config lifecycle | acceptance = activation | `NONE → PENDING_OWNER_ACCEPTANCE → PENDING_DEPLOY → ACTIVE`; installer-only `bnx.install_activate_config` (no `cmd_` prefix) — CROSS-05 |
| Plan kinds | `manual` in §12.1 | `member_draft`; `manual` rejected by API and CHECK — CROSS-03 |
| Legacy OAuth scopes | `read` → every `*.read` | fail-closed mapping; new consent for any new domain — CROSS-02, S4B-F09 |
| Institution reassignment | via `account_event` | `bnx.account_institution_event` (authoritative) + atomic projection — RR-02 |
| Handoff economic type | `UNCLASSIFIED_EXTERNAL` | `transfer_to_clearing` + `PROJECT_HANDOFF_LEG` clearing item; no enum change — CROSS-07, S4B-F15 |
| Backup | `pg_dump --snapshot` (invalid) | the executed R1 procedure made normative (§9.3) — S4B-F11 |
| Verification | none | DOC-LINT-01 written and **run**; results recorded in LINT — CROSS-06 |

### 0.3 P0 / P1 / P2

| Set | Count | Status |
|---|---|---|
| S3 P1-A…F | 6 | design closed (revised per S4b); execution NOT_EXECUTED; gates unchanged (§13) |
| S3 P2-1…8 | 8 | 7 design closed, P2-7 OWNER_DECISION (OD-02) |
| S4b F01 (P0) | 1 | design closed (§6.2 runner lanes); execution gate G0 (AT-MIG-10/11) |
| S4b F02–F24 | 23 | design closed or bound to a gate; each retains its S4b release gate (RES) |
| CROSS-01…07, RR-01/02 | 9 | design closed (RES); DOC-LINT-01 checks the text |

### 0.4 NOT_IMPLEMENTED / M0_PENDING — unchanged from V1.0 §0.4: everything in B002/9002–9016, the Business API, OAuth additions, MCP server, PWA, Executor, installer, verifier 3.1.0, report families, R28 engine, intake, renditions, Tax Core, federation is design only; platform limits are M0_PENDING; host compatibility ACCOUNT_POC_PENDING; R1 results AUTHOR_RUNTIME_EVIDENCE only; the R28 reference engine is an author-run oracle. V1.2 adds nothing executed except the static checker DOC-LINT-01.

### 0.5 Package — §0.6 of the Change Log lists the 20 files; MANIFEST.sha256 covers all.

---

## 1. Architectural stance

**[OWNER_DECISION OR-P-02/03, OR-FLG-01/02]** One release installs one independent, cloud-only, single-household instance (Architecture C, H-A). **[PROPOSAL DD-01]** One Command/Query Core, one host-neutral Business API, thin fronts. **[PROPOSAL DD-03]** The Core is the **R1 Command Core as executed** (schemas `bnx`, `auth`, `bnx_rpt`; roles `bnx_definer`, `bnx_migrator`, `bnx_app`, `bnx_worker`, `bnx_authn`, `bnx_auth`, `bnx_backup`; migrations 0002–0109 + 9001), extended by the privileged bootstrap supplement **B002** and the expand-only migrations **9002–9016**. The R1 runner is reused with one bounded change (§6.2). No R1 object is renamed (OR-NAM-02). Withdrawn Fable S2 items: seven-schema layout, two-column journal lines, universal draft-first manual entry, `bnx_runtime`/`bnx_owner`, retention 35/26/24, Secret-Manager escrow, ULID id prefixes, `UNCLASSIFIED_EXTERNAL`, `opening_baseline`. **[PROPOSAL DD-02]** The database refuses posting-class commands on an AI connection (`bnx.require()`, AT-CMD-04 **[AUTHOR_RUNTIME_EVIDENCE]**).

---

## 2. Component map

```
            Owner / members ──── PWA (C1) ──┐            AI hosts (C6 adapters) ──┐
                                 session cookie            OAuth 2.1 bearer
            ┌────────────────────────────────▼────────────────────────────────────▼───┐
            │ C2 GATEWAY — Cloudflare Worker: R1 index.js/jwt.js/dispatch.js (MODIFY);│
            │ REST Business API, catalog, Streamable HTTP MCP, OAuth AS+RS, archive  │
            │ proxy, presigned uploads, binding checks B1–B9, Cron+KV dispatcher,    │
            │ Executor lease API (/exec/v1), federation relay                        │
            └───┬────────────────────────┬──────────────────────────┬───────────────┘
                │ Neon HTTP driver       │ Cloud Run Jobs API       │ Drive (proxy reads)
     ┌──────────▼───────────┐  ┌─────────▼──────────────┐  ┌───────▼───────────────────┐
     │ C3 CORE (Neon)       │  │ C4 EXECUTOR (Cloud Run │  │ C5 STORES: Drive root,    │
     │ R1 kernel bnx/auth/  │◄─┤ Jobs): lease client;   ├─►│ R2 (after O-7), GCS vault,│
     │ bnx_rpt + bnx_doc,   │  │ bnx_stager for staging │  │ secret stores             │
     │ bnx_intake, bnx_tax, │  │ completions; bnx_backup│  └───────────────────────────┘
     │ bnx_fed              │  │ for backup jobs only   │
     └──────────────────────┘  └────────────────────────┘        C7 Master Index (read-only)
```

| Component | Credential and "must never" (authoritative; §7.5, §9.2) |
|---|---|
| C2 Gateway | holds `bnx_app`, `bnx_authn`, **`bnx_worker`** (the only holder); runs the dispatcher tick; never computes accounting |
| C3 Core | all rules; tier policy T0–T3 ↔ RC-READ/DRAFT/POST/DECLARE+ADMIN |
| C4 Executor | **never holds `bnx_worker` or any posting-capable credential**; document/intake/parsing jobs authenticate to the lease API with a pinned Google ID token and submit staging payloads that the Gateway validates and writes as `bnx_worker` into **staging-only** functions, or the job writes staging rows directly as **`bnx_stager`** (EXECUTE on `stg_` functions only); backup/restore jobs hold `bnx_backup` or the disposable restore identity |
| C5 Stores | Drive via the dedicated instance Google identity (OD-50 A); custodian `drive.file` withdrawn |
| C6 Adapters | A2 removed from the default set |

---

## 3. Platform, hosting, contingencies — V1.0 §3 unchanged (H-A services; limits M0_PENDING; H-B only after Owner decision; FT-1 contingency; Python 3.12 Executor pending OD-02; no OCR). One correction: `pg_dump` 16/17 **and** `pg_restore` of the same major ship in the Executor image (§9.3 step 7).

---

## 4. One codebase, modes, instance identity, flags

### 4.1 Deployment modes **[OWNER_DECISION OR-FLG-03]** — V1.0 §4.1 unchanged.

### 4.2 Isolation invariants ISO-1…9 and binding checks B1–B9 — BNX-S2-01 §4 unchanged, with: ISO-3 `instance_identity` written by `install_household_v2` (fresh install) or `adopt_existing_household` (upgrade of an installed R1 household); the R1 `install_household` is **unchanged** (REUSE) and used only by the G0 phase-1 fixture (CROSS-04, S4B-F18).

### 4.3 Instance identity, configuration anchor and lifecycle (migration 9003) **[PROPOSAL]**

| Table | Columns / rules |
|---|---|
| `bnx.instance_identity` | `singleton = true` unique, `project_id`, `instance_uid`, `product_id = 'balnexa'`, `created_at`, `origin ∈ {install_v2, adopt, restore_as_new}`; `CHECK (project_id <> product_id)`; append-only (`trg_append_only`; registered in `table_class`); restore-as-new writes a new row only through the restore procedure (§9.3 step 9) |
| `bnx.config_version_anchor` | `config_version`, `config_sha256`, `schema`, `state`, `accepted_by`, `accepted_at`, `activated_at`, `deployed_digest`, `migration_notes`; one row with `state = ACTIVE` (partial unique index); state changes are inserts into `bnx.config_state_event` (append-only) with the anchor's `state` as a projection updated only by the two functions below |
| `bnx.instance_module_flag` | `config_version`, `flag_key ∈ {Canada, International, CRA}`, `value ∈ {YES, NO}`; exactly three rows per config version (deferred SECURITY DEFINER constraint trigger, restore-aware) |
| `bnx.release_install_event` | `release_version`, `manifest_sha256`, `kind ∈ {INSTALL, ADOPT, UPGRADE, RESTORE}`, `pre_fingerprint`, `post_fingerprint` |

**Configuration lifecycle (one definition; AE §5 and IL §2 reference this) — CROSS-05:**

```
NONE ──(Owner: cmd_accept_instance_config, RC-ADMIN, PWA session, T3 freshness)──► PENDING_OWNER_ACCEPTANCE*
PENDING_OWNER_ACCEPTANCE ──(same command completes digest check + flag rows)──► PENDING_DEPLOY
PENDING_DEPLOY ──(installer: bnx.install_activate_config(config_version, deployed_digest); session_user = bnx_migrator; no cmd_ prefix; not granted to bnx_app)──► ACTIVE
ACTIVE ──(a later version reaches ACTIVE)──► SUPERSEDED        any state ──(Owner)──► REJECTED
```
\* `PENDING_OWNER_ACCEPTANCE` is the state of a draft whose digest was registered (`cmd_prepare_config_draft`) but not yet accepted; acceptance and the PENDING_DEPLOY transition happen in one Owner command. Activation requires B1/B2/B8 to pass against the deployed Worker env; `install_activate_config` is executed by the installer with `SET ROLE bnx_definer` under `bnx_migrator`, exactly like a migration step, and is therefore outside `apply_grants()`.

**Functions:** `install_household_v2(p_owner_name, p_iss, p_sub, p_project_id, p_instance_uid, p_modules jsonb, p_policy jsonb)` (fresh install; refuses if a household or identity exists); `adopt_existing_household(p_project_id, p_instance_uid, p_modules, p_policy)` (installer-only; requires exactly one household, no identity row; writes identity, the first config version in `PENDING_DEPLOY`, three flag rows, a `financial_policy` row with `declared_by = installer` to be confirmed by the Owner, and `release_install_event(kind = ADOPT)`); `cmd_accept_instance_config`, `cmd_prepare_config_draft`, `q_config_status`, `q_health`, `q_whoami`. Both install functions run as the installer (no runtime EXECUTE).

### 4.4 Module flags **[OWNER_DECISION OR-FLG-04…07]** — enforcement (migration 9007) **[PROPOSAL; S4B-F06]**

- Representation as V1.0. Scope attribute `account.region_scope` (from `institution.jurisdiction`, 9006) with `NONE` for cash/other-asset accounts (never gated); documents carry `country_code`; tax rows are `CRA`.
- **Enforcement matrix (generated; `Balnexa_S4_Flag_Enforcement_Matrix` is §4.4.1 below and must equal the generated artifact at CI — AT-FLG-11):**

#### 4.4.1 Flag enforcement matrix

| Operation | Region source | Mechanism |
|---|---|---|
| INSERT `account`, `account_currency`, `journal_line`, `posting_date_confirmation`, `account_ownership_event`, `account_scope_event`, `account_grant`, `evidence_file` (assignment), `statement`, `source_txn`, `clearing_item`, `posting_scope_claim`, `balance_observation_event`, `loan`, `card_fee_event` | account → `region_scope` | BEFORE INSERT trigger `t_scope_flag_<table>` → `pol_require_module()`; **restore-aware** (returns NEW under `bnx.restore_mode()`); created in 9007 (after 9006 columns exist) |
| `cmd_post_transaction`, `cmd_correct_transaction`, `cmd_confirm_posting_date`, `cmd_record_ownership`, `cmd_set_account_scope`, `cmd_set_grant`, `cmd_assign_evidence`, `cmd_create_import_plan`, `cmd_approve_plan`, `cmd_record_observation`, `cmd_declare_loan_terms` | command subject | prologue `perform bnx.pol_require_module_for_ac(acid)` before any write (MODIFY rows in OBJ) |
| `cmd_approve_ai_connection` | each consented `account_currency_id` | prologue; disabled-region ids refused (`SCOPE_DISABLED`) |
| `q_balances`, `q_f1…q_f7`, `q_cashflow_statement`, `q_r28_loan_position`, `q_accounts_list`, `q_review_queue`, `q_intake_*` | actor | `pol_scope_filter(actor)` intersection + `scope_warnings[]`; **`balance_rows` unchanged** (S4B-F07) |
| `q_evidence_access`, `can_read_evidence`, `q_doc_item_get_masked` | evidence → account/document scope | MODIFY: disabled scope → uniform `NOT_AVAILABLE` |
| `cmd_create_report_snapshot`, `q_replay_snapshot` | requested account-currencies | creation filters by `pol_scope_filter`; replay of a snapshot whose scope is now disabled → `ACCESS_REVOKED` (digest untouched) |
| Tax (`bnx_tax.*`) | `CRA` flag | `pol_require_module('CRA')` in every function prologue |
| Document jobs, index consumption | document `country_code` | Executor gate before archive; `SKIPPED_SCOPE` |

- **Upgrade semantics (AT-FLG-10):** after `adopt_existing_household` the config version is `PENDING_DEPLOY`; enforcement functions read flags only from the `ACTIVE` version; **no ACTIVE version ⇒ fail closed** (`SCOPE_UNCONFIGURED`, P0403) for every gated write and read until `install_activate_config` runs — the installer performs adoption and activation in the same upgrade run, so the window is the upgrade itself; there is no implicit `YES`.
- Nothing is deleted on `NO`; `NONE` region is never gated; re-enabling needs no migration. Indirect reach rules as BNX-S2-01 §5.3. Eight combinations unchanged.

---

## 5. Finance Core — data model as diffs against R1

Conventions: R1 names exact; **NEW** / **MODIFY** marked with the 9xxx migration; `uuid` ids; `numeric(20,4)`; restore-aware triggers = early return under `bnx.restore_mode()`.

### 5.1 Core metadata and settings (R1)

`bnx.table_class`, `bnx.ledger_state`, `bnx.schema_migrations`, `bnx.schema_bootstrap`, `bnx.trg_append_only` (15 dynamic + static instances, all REUSE — OBJ-346…360 added), `bnx.household_setting` — the key CHECK is **replaced** by constraint replacement (9004; S4B-F03) to admit `coverage_alert_hours`, `data_class`, `authorization_ref`, retention keys; `cmd_set_household_setting` MODIFY (9004) accepts the new keys with per-key validation. **NEW** `bnx.migration_seeded_table(table_name, migration, truncate_on_restore bool)` (9002) — the registry from which the restore preamble is generated (S4B-F10 b).

### 5.2 Members, identities, grants

R1 tables and functions REUSE, with: `bnx.require(actor, tier)` **MODIFY** (9009) — maps catalog scopes to tiers (`finance.read`/`documents.read`/… → T0; `finance.draft`/`*.propose` → T1; legacy `read`/`propose` per §7.2.3) instead of the literal `'read'`/`'propose'` test; `bnx.member` + `preference jsonb` (9003); `cmd_set_grant` prologue (9007). Taxpayer grants in `bnx_tax`.

### 5.3 Ledger, journal, dates, versions

| Object | Disposition |
|---|---|
| `ledger_account`, `account_currency`, composite FKs, `journal_entry`, `journal_line` (signed `amount`, `created_xid`), `assert_journal_complete` + deferred SECURITY DEFINER triggers, `assert_scale`/`t_scale`, `ledger_state`/`next_version`/`visible_at`, `posting_date_status`/`posting_date_confirmation`/`effective_posting_date`, `journal_correction`, `cmd_correct_transaction`, `t_append_only` on `journal_entry`/`journal_line`/`posting_date_confirmation` | REUSE **[AUTHOR_RUNTIME_EVIDENCE AT-BAL-01…05, AT-MUT-01, AT-CONC-02, AT-CMD-05]** |
| `cmd_confirm_posting_date` | MODIFY (9007 prologue only) |
| **NEW** `bnx.economic_type_rule` (9008) | §5.3.4 |

#### 5.3.4 Economic-type rules **[PROPOSAL; Draft-04 B6.1; S4B-F15]**

Table as V1.0 (seeded for all 26 R1 enum values; `flow_class`; `rule_version`). Enforcement: deferred SECURITY DEFINER constraint trigger `t_economic_type_rule` on `journal_entry`/`journal_line` that (a) returns early under `bnx.restore_mode()`, (b) applies only to journals whose `ledger_version` (or batch activation version) is **greater than `bnx.rule_activation_version('economic_type_rule')`** recorded at 9008 (historical journals are never re-judged; AT-ECON-05), (c) raises `ECONOMIC_TYPE_RULE_VIOLATION` (P0422). `wrk_post_plan_chunk` **MODIFY** (9008): posts the `economic_type` and the typed lines carried in the validated `posting_plan_item.payload` (V-07 pre-check) instead of the sign heuristic `income/consumption_expense`; `insert_journal` unchanged. No enum value is added in V1.2 (handoff uses `transfer_to_clearing`, §12.2); the policy for any future enum addition: a dedicated migration containing only `ALTER TYPE … ADD VALUE`, seeding in a later migration (PostgreSQL rule that a new enum value cannot be used in the same transaction).

### 5.4 Reference data, registry, accounts, holders, ownership

#### 5.4.1 Reference data — `bnx.currency` **MODIFY (data, 9006; S4B-F05 f)**: seed rows for every ISO 4217 code the Owner's scope needs with minor units (`HKD`, `GBP`, `AUD`, `SGD`, `CHF` added to the R1 `CAD, CNY, USD, JPY, EUR`); **NEW** `bnx.financial_policy` (9006; versioned Owner T3 declaration; the first row is written by `install_household_v2`/`adopt_existing_household` with `declared_by = installer`, `confirmed_by` NULL until `cmd_declare_financial_policy` confirms; posting is **not** blocked by an unconfirmed policy, but the PWA shows the task).

#### 5.4.2 Institution registry — migration 9006 **[OWNER_DECISION Amendment 02; PROPOSAL; S4B-F05]**

- `bnx.institution` MODIFY: columns as V1.0 (`code`, `kind`, `jurisdiction`, `classification`, `seed_set`, `status`, `merged_into_id`, `verification_provenance`); PSBC CHECK.
- NEW tables as V1.0 (`institution_name`, `institution_identifier`, `retired_code`, `brand`, `brand_issuer_event`, `institution_relationship_event`, `institution_discovery_candidate`) + **NEW `bnx.account_institution_event`** (§5.4.5).
- **Data migration (inside 9006, one transaction):** (1) every existing `bnx.institution` row produces `institution_name` rows (`name_en`, `name_zh`; `verification = UNVERIFIED`); (2) matching against the seed uses the **Amendment 02 normalization** (NFKC, case-fold, punctuation and legal-suffix removal, simplified/traditional folding) on `display`/`legal_name`, not BIC (the seed has no identifiers); an unambiguous match links the seed entry (`status = ACTIVE_SEED`, `code` assigned); (3) free-text duplicates that normalize to the same key are collapsed: the oldest row stays, the others get `status = MERGED_INTO`, and every account of a merged row is **re-pointed through `account_institution_event`** (§5.4.5); (4) unmatched rows → `status = PENDING_VERIFICATION`; (5) **transitional rule for accounts whose institution is `PENDING_VERIFICATION`**: existing accounts keep posting (grandfathered: `account.institution_grandfathered = true`, written by the migration and listed in the Owner's verification queue), new accounts and new plan approvals on them are held `INSTITUTION_UNVERIFIED` until `cmd_verify_institution` (Owner T3) — consistent with Amendment 02 rule 8 for anything created after the upgrade; (6) `account.region_scope` backfilled from `institution.jurisdiction`, else `NONE` for cash/other-asset, else **`UNKNOWN` (gated: fail closed)** with an Owner review item per account; (7) seed load (`ACTIVE_SEED`); codes never reused.
- Commands as V1.0: `cmd_propose_institution_candidate` (RC-DRAFT), `cmd_verify_institution` (RC-DECLARE), `q_institutions_search`.

#### 5.4.3 Accounts and identity — `bnx.account` MODIFY (9006): `number_fingerprint`, `managed_reference`, `masked_display`, `region_scope ∈ {CA, CN, HK, OTHER:<cc>, NONE, UNKNOWN}`, `holder_binding_state`, `institution_grandfathered`; UNIQUE `(institution_id, number_fingerprint)`; **`institution_id` is a projection** maintained by `account_institution_event` (§5.4.5). NEW `account_holder_event`, `card_link_event`. R1 ownership/scope events REUSE.

#### 5.4.4 `cmd_create_account` MODIFY (9006; P1-B; S4B-F05, F21)

Rules as V1.0 (1)–(6) plus: (7) `region_scope = UNKNOWN` is refused for new accounts (`JURISDICTION_REQUIRED`); (8) the eligibility check is also a BEFORE INSERT trigger `t_account_institution_eligible` (restore-aware) so no other path can create an account on an ineligible institution; (9) the first `account_institution_event` row is written in the same transaction. Regression: AT-CMD-05 (fixture seeds a `VERIFIED_ACTIVE` institution — **MODIFY**), AT-REG-15 (−), AT-REG-17 (upgrade of free-text and duplicate institutions, new), AT-ID-02, AT-CUR-01/02, AT-MUT-01 (trigger removal detected); re-baselined R1 tests that create institutions by free text: AT-BAL-04, AT-CMD-03, AT-SNAP-03, BB-API-01 (phase-2 fixtures; phase 1 runs them unchanged at R1 head).

#### 5.4.5 Institution reassignment — `bnx.account_institution_event` (RR-02) **[PROPOSAL]**

| Element | Definition |
|---|---|
| Table | `bnx.account_institution_event(id uuid PK, account_id → account, institution_id → institution, reason ∈ {INITIAL, MERGE, CORRECTION, BRAND_MIGRATION, VERIFICATION}, effective_from date, recorded_at timestamptz, recorded_version bigint, actor_member_id, authorization_ref, event_seq bigint GENERATED ALWAYS AS IDENTITY, prior_event_id → self)`; append-only (`trg_append_only`, `table_class`); UNIQUE `(account_id, event_seq)`; the R1 `account_event.event` CHECK is **not** widened (it has no institution value and is left untouched) |
| Authority | the event table is the historical record; `account.institution_id` is the **current projection** |
| Atomic update | the only writer is `bnx.cmd_reassign_account_institution(cred, cmd)` (RC-DECLARE, Owner T3, `pol_require_module`), and the 9006 data migration (reason `MERGE`, actor NULL, `authorization_ref = 'migration:9006'`): inside one transaction it (a) locks the account row `FOR UPDATE`, (b) inserts the event, (c) updates `account.institution_id` and `region_scope`, (d) rejects if the target institution is not `ACTIVE_SEED`/`VERIFIED_ACTIVE` or the region is disabled, (e) writes the audit row; an AFTER trigger `t_account_institution_projection` verifies that `account.institution_id` equals the latest event's institution (raises `PROJECTION_DRIFT` otherwise) — direct UPDATE of `account.institution_id` outside this function is refused by a BEFORE UPDATE trigger unless the session GUC `bnx.institution_reassign = on` set by the function (xid-bound) |
| Historical query | `bnx.institution_at(account_id, as_of date, ledger_version)` returns the institution effective at the date/version (latest event with `effective_from ≤ as_of` and `recorded_version ≤ v`; `event_seq` tie-break — R1 0104 pattern); reports with `ledger_version` use it; AT-REG-18 (new) |
| Owner authorization | `MERGE` during migration needs no per-row approval (seed-driven, listed in the upgrade report); any later reassignment requires Owner T3 with 15-minute freshness; `authorization_ref` recorded |
| Rollback | failure at any step rolls back the whole transaction (no partial event/projection); a wrong reassignment is corrected by a new event (`CORRECTION`), never by editing |

### 5.5 Drafts, plans, approvals, direct posting, idempotency

#### 5.5.1 Two posting paths (DIF-085) — as V1.0: **direct** (`cmd_post_transaction`/`cmd_correct_transaction`, members with `can_post`, PWA only) and **draft → plan → Owner Gate**.

#### 5.5.2 Plan kinds (CROSS-03; S4B-F03) — `posting_plan.kind` CHECK **replaced** (9004) by `kind IN ('import','onboarding_scope','reclassification','account_merge_repost','ai_draft','handoff','onboarding','member_draft','migration_replay')`; **`manual` is not a kind**: the catalog schema rejects it, the API returns `VALIDATION_FAILED (kind)`, and the database CHECK refuses it (AT-PLAN-04 negative). Quick Entry by a member **without** `can_post` creates a `member_draft` plan (one item; same gates; approver = a member with `can_post`). `cmd_create_import_plan` MODIFY (9010) accepts the kinds; Fable "draft revision" = new plan version (`plan_event REVISED`, approval invalidated — AT-PLAN-02 behaviour).

#### 5.5.3 Intake validations V-01…V-10 — as V1.0 (`bnx.intake_validate(plan_id)` at freeze; results on the plan). **`cmd_approve_plan` MODIFY (9010; S4B-F21):** refuses unless `intake_validate` ran at the frozen `last_validated_version` and `hold_reasons = '{}'` (`PLAN_HELD:<reason>`, P0409), re-runs V-01 (institution eligibility) and V-10 (scope) at approval; the dual-copy gate, digest and scope-delta checks of the effective R1 body (0109) are kept verbatim. Tests: AT-PLAN-05 (each hold blocks approval; release after fix), AT-REG-15/16.

#### 5.5.4 Account proposals ID-1…ID-8 — as V1.0 (`bnx_intake`, 9010).

#### 5.5.5 `wrk_post_plan_chunk` MODIFY (9008; S4B-F12/F15): posts at most `chunk_size` items per call (`bnx.household_setting.plan_chunk_size`, default 200) in `seq` order, records `chunk_no` in `posting_batch_event`, returns `{posted, remaining}`; the dispatcher re-enqueues until `remaining = 0`, then `wrk_activate_plan` (unchanged: all-or-nothing activation at one version, AT-FAULT-01 semantics kept — items of an incomplete plan are invisible until activation). AT-PLAN-06 (plan larger than one chunk completes over several ticks).

#### 5.5.6 Idempotency — R1 REUSE (8..80-char keys).

### 5.6 Observations, anchors, reconciliation, matching, imports, onboarding

| Area | V1.2 object |
|---|---|
| Opening anchors | R1 REUSE (`opening_anchor_version`, `cmd_set_opening`, `anchor_at`, `balance_at`) |
| Balance observations | **`bnx.balance_checkpoint` stays untouched and append-only** (S4B-F04). **NEW `bnx.balance_observation_event`** (9012): `checkpoint_id → balance_checkpoint` (nullable for observations that are not member checkpoints), `source ∈ {MEMBER, STATEMENT, EXPORT, EMAIL_NOTICE}`, `actor`, `evidence_ref`, `observed_at`, `tz`, `amount`, `currency`, `revision_of → self`, `superseded_by` is **derived** (latest event per `(account_currency_id, observed_at, source)` wins by `event_seq`), append-only; `cmd_record_observation` (RC-POST) inserts an event (and a `balance_checkpoint` row when `source = MEMBER`, kind `member_spot_check`) — never updates |
| Reconciliation | NEW `bnx.reconciliation_exception` with `rule_code` RC-01…14; computed, never posted; state changes as `reconciliation_exception_event` (append-only) |
| Statement coverage | view `bnx.statement_period` |
| Clearing / R13 | R1 `clearing_item`/`clearing_item_event` REUSE; kinds incl. `PROJECT_HANDOFF_LEG` are stored in `clearing_item_event.payload` (no CHECK change); MR-01…13 |
| Source rows / links | R1 REUSE (`source_txn_link_event_d04_retired` is the retired table's name — OBJ-108/114 corrected) |
| Imports | NEW `import_mapping`, `cross_source_match`, `payment_attribute`; `evidence_file.acquired_via` CHECK replaced (9004) to add `drive_inbox`, `shared_index`, `mail_exact_fetch`, `executor_staging` |
| Historical onboarding | NEW `onboarding_job`, `source_file_state`, `account_history_state`; R1 `bridge_acceptance` REUSE; `posting_plan.job_id` FK added (9012) |

### 5.7 FX, valuation, cards, loans — as V1.0 (9012); `q_r28_loan_position` implements HALF_EVEN explicitly (PostgreSQL `round(numeric)` rounds half away from zero — S4B-F19); §10.

### 5.8 Reports, snapshots, archive (O-2, O-4)

#### 5.8.1 Families — as V1.0 (`report_definition` **versioned**: `R-BAL/1` is the R1 definition and stays replayable; `F1/1 … F7/1`, `R28/1`; a snapshot records `definition_version`).

#### 5.8.2 Snapshots and status (S4B-F04, F07) — **`bnx.report_snapshot` untouched (append-only); `bnx.balance_rows` byte-identical (REUSE)**. **NEW `bnx.report_snapshot_artifact`** (9013): `snapshot_id → report_snapshot`, `artifact_ref`, `artifact_sha256`, `rendered_at`, `renderer_version`, `source_revision`, `ownership_revision`, `fx_nav_snapshot_ref`, `coverage jsonb`, `warnings[]`, append-only; written by `wrk_snapshot_artifact` (staging completion). `cmd_create_report_snapshot` MODIFY (9013): applies `pol_scope_filter` to the requested account-currencies **before** calling `balance_rows`, records `definition_version`; digests unchanged. `snapshot_decision` MODIFY (9009): catalog-scope mapping (accepts `finance.read`, `reports.read` and legacy `read`) and `ACCESS_REVOKED` when any account-currency of the snapshot is in a disabled region (digest never recomputed). `q_replay_snapshot`, `cmd_audit_replay_snapshot` REUSE. NEW `q_snapshot_status` (CURRENT/STALE/ACCESS_REVOKED; over-invalidation allowed). Tests: AT-SNAP-03/04 re-run after toggling `International` YES→NO→YES (digests verify at every step for in-scope snapshots), AT-RPT-STALE-01…05, AT-ARCH-ACL-01…04.

#### 5.8.3 Archive and proxy (O-4) — as V1.0 (Executor render via lease; dedicated identity; `GET /api/v1/artifacts/{id}` reads `report_snapshot_artifact`).

### 5.9 Evidence, documents, renditions (O-3, O-6)

| Object | V1.2 disposition |
|---|---|
| `bnx.evidence_object` | MODIFY (9004 + 9011): `storage_kind ∈ {r2, drive_processed, gcs, pending}` NOT NULL DEFAULT `'r2'`; `r2_key` NOT NULL **relaxed** by constraint replacement (`CHECK ((storage_kind = 'r2') = (r2_key IS NOT NULL))`; the UNIQUE stays as a partial index) — S4B-F14; O-3 columns `ai_eligible` (default false), `ai_eligibility_basis`, `restricted` (default false), `masked_rendition_object_id` |
| `bnx.trg_evidence_object_write_once` | **MODIFY (9011; S4B-F04):** in addition to the R1 rules, `ai_eligible` may change only `false → true` and only when the xid-bound GUC `bnx.exposure_override = on` set by `cmd_authorize_full_exposure` (Owner, audited, time-boxed) is present; `true → false` is always allowed (detector re-run); `restricted` may never change `true → false` except through `cmd_unrestrict_evidence` (Owner T3, audited); `masked_rendition_object_id` write-once; AT-PRIV-04/06 + direct-UPDATE negatives; AT-MUT-01 extended |
| `bnx.evidence_archive_event` | MODIFY (9011): `target_kind ∈ {r2, gcs, drive_processed, drive_second_copy}` column (default `'r2'` for R1 rows) |
| `bnx.trg_archive_state_guard` | **MODIFY (9011; S4B-F14):** `dual_verified` requires a `verified` event with a matching hash from an **independent target** (`r2` or `gcs`); a `drive_processed`/`drive_second_copy` `verified` event alone can advance to `single_copy_verified` only; regression still refused |
| `bnx.wrk_record_archive_event` | MODIFY (9011): new overload with `target_kind` (5 args) granted by prefix; the 4-arg R1 signature kept as a wrapper (`target_kind = 'r2'`) |
| `bnx.evidence_file`, `cmd_register_evidence` | MODIFY (9011): upload descriptor; `upload_pending`; `wrk_evidence_uploaded` confirms size/ETag/hash; `storage_kind = pending` until confirmed |
| `bnx.document` | **untouched (append-only; `evidence_object_id NOT NULL` kept)** — S4B-F04/F14: a `bnx.document` row is created **only after** the evidence object exists (DL §4 step 2); discovery state before that lives in `bnx_doc.document_discovery` (NEW, 9011); classification, route and lifecycle state are **events** in `bnx_doc.document_state_event` (append-only) with a projection view `bnx_doc.document_current`; `document.doc_type` CHECK replaced (9004) to admit the DL classes |
| NEW `bnx_doc.*` | `document_discovery`, `document_state_event`, `document_current` (view), `evidence_rendition`, `evidence_link`, `knowledge_item`, `knowledge_version`, `index_artifact`, `retention_policy`, `managed_folder`, `drive_root_binding` (9011) |

#### 5.9.3 O-3 enforcement — as V1.0; the override path is the only way to set `ai_eligible = true` after a detector hit (guard above).

### 5.10 Audit chain v1/v2 (9005; S4B-F08) **[PROPOSAL]**

- Columns added to `bnx.audit_event`: `chain_version smallint NOT NULL DEFAULT 1`, `at_hashed timestamptz`, `host_profile`, `tool_name`, `tool_version`, `trace_id`; after the column add, `ALTER COLUMN chain_version SET DEFAULT 2`; a BEFORE INSERT trigger refuses `chain_version < (SELECT max(chain_version) FROM bnx.audit_event)` (v1 rows cannot follow v2 rows) and refuses `chain_version = 1` once any v2 row exists.
- v1 verification stays **byte-identical** (`concat_ws` encoding) for `seq < first_v2_seq`; its known limits are documented: NULL fields are skipped by `concat_ws` (boundary ambiguity between adjacent NULL/non-NULL fields), `at` is not covered.
- v2 hash = `sha256(prev_hash || canonical)` where `canonical = convert_to(jsonb_build_array(seq, member_id, connection_id, channel, command, subject, payload_sha256_hex, ledger_version, at_hashed, chain_version, host_profile, tool_name, tool_version, trace_id)::text, 'UTF8')` (explicit NULLs, fixed field order, JSON escaping → no boundary ambiguity).
- `bnx.audit()` MODIFY reads the envelope fields from xid-bound GUCs (`bnx.host_profile`, `bnx.tool_name`, `bnx.tool_version`, `bnx.trace_id`) set by `resolve_actor` (MODIFY) — `bnx.actor` composite **unchanged**; `audit_verify()` MODIFY selects the encoding by `chain_version`.
- External head anchor: `backup_header.json` and the vault manifest record `(max seq, hash)` at every backup; `wrk_audit_verified` weekly; a restore compares the head to the last anchored value (AT-CMD-06 extended: 132 v1 events verify; boundary row; forged v2 row; member/connection swap; v1-after-v2 refused; restore preserves head).

### 5.11 Intake channels (`bnx_intake`, 9010) — as V1.0, plus **NEW `bnx.exec_lease`** (`lease_id`, `job_kind`, `item_id`, `job_identity_sub`, `job_identity_email`, `nonce`, `issued_at`, `expires_at`, `completed_at`, `completion_sha256`) and the staging functions `stg_*` (§9.2).

### 5.12 Federation (`bnx_fed`, 9015) — as V1.0; `bnx_fed_reader` NOLOGIN until EXT-FED is enabled by the installer (IL §3).

### 5.13 Tax Core (`bnx_tax`, 9014) — as V1.0 / CRA.

### 5.14 Integrity rules mapped to OR-S-* — as V1.0 §5.14 with migration numbers replaced (OBJ).

---

## 6. Schemas, roles, privileges, migrations

### 6.1 Schema and role layout — **nine roles** (CROSS-01)

| Role | Attributes | Purpose | LOGIN |
|---|---|---|---|
| `bnx_definer` | R1 | owner of all objects | NOLOGIN |
| `bnx_migrator` | R1 (NOINHERIT; SET-only membership of `bnx_definer`; limit 2) | migrations, bootstrap supplements, `install_activate_config`, restore | LOGIN |
| `bnx_app` | R1 (15 s; limit 20) | EXECUTE `cmd_`/`q_` | LOGIN |
| `bnx_worker` | R1 (30 s; limit 10) | EXECUTE `wrk_`/`q_`; **held only by the Gateway** | LOGIN |
| `bnx_authn` | R1 (5 s; limit 5) | EXECUTE `authn_`; NEW-051 mitigations | LOGIN |
| `bnx_auth` | R1 | owner of schema `auth` | NOLOGIN |
| `bnx_backup` | R1 (limit 2) | SELECT incl. default privileges; USAGE on all seven schemas | LOGIN |
| `bnx_fed_reader` NEW (B002) | limit 2; EXECUTE `fed_` only | federation gateway path | **NOLOGIN** until the installer enables EXT-FED (`ALTER ROLE … LOGIN`, recorded in `release_install_event`) |
| `bnx_stager` NEW (B002) | 10 s; limit 5; EXECUTE `stg_` only; no table privileges | Executor staging completions (lease model) | **LOGIN only when lease completions by the Executor are enabled**; otherwise NOLOGIN and the Gateway writes staging on the job's behalf |

Schemas: `bnx`, `auth`, `bnx_rpt` (R1) + `bnx_doc`, `bnx_intake`, `bnx_tax`, `bnx_fed` (B002). `pol_` functions: no runtime EXECUTE. `bnx.apply_grants()` / `bnx.audit_privileges()` MODIFY (9002): schema list; prefixes `fed_`, `stg_`, `pol_`; new rules **`BACKUP_SCHEMA_USAGE`** (`has_schema_privilege('bnx_backup', s, 'USAGE')` for all seven), `RUNTIME_SCHEMA_USAGE`, `NEW_SCHEMA_UNREGISTERED`, `INSTALLER_MEMBERSHIP` (accepts only the documented installer membership on Neon — S4B-F17), `STAGER_NO_POSTING` (`bnx_stager` has no EXECUTE on `wrk_`/`cmd_`).

### 6.2 Bootstrap and runner

**B001** unchanged. **B002** (privileged, idempotent; IL §3): four schemas, `REVOKE … FROM PUBLIC`, **USAGE grants** to `bnx_backup` (all four), `bnx_app`/`bnx_worker`/`bnx_authn`/`bnx_stager`/`bnx_fed_reader` as needed, default privileges for `bnx_backup`, roles `bnx_fed_reader` (NOLOGIN) and `bnx_stager` (NOLOGIN) created in a `DO` block (idempotent), `bnx.schema_bootstrap` row `'B002'`.

**`run_migrations.py` MODIFY (S4B-F01) — two ordered lanes:**

| Rule | V1.2 |
|---|---|
| Core lane | files `0001`–`8999`: applied versions must be a prefix of the lane's sorted list (R1 rule, unchanged for this lane) |
| Conversion/extension lane | files `9000`–`9999`: each applied file is verified by checksum; **ordering is by number within the lane**; a 9xxx file may be applied after any core version (`9001` stays byte-identical; S4 migrations are `9002`–`9016`) |
| Prefix check | applies per lane; a removed applied file in either lane → exit 4; a tampered applied file → exit 5 (unchanged) |
| B00x presence | before applying the first S4 file (`9002`), the runner asserts `bnx.schema_bootstrap` has `'B002'`, the four schemas exist with owner `bnx_definer`, and USAGE grants are present → else exit 6 `BOOTSTRAP_MISSING` (AT-MIG-11) |
| Fresh-install order | B001 → 0002…0109 → 9001 (no-op, recorded) → B002 → 9002…9016. Because 9001 runs before any S4 trigger exists, no re-validation is needed; the runner refuses to apply 9001 after 9002+ (`CONVERSION_AFTER_EXTENSION`) |
| Everything else | identity check, per-migration transaction, ledger row, `apply_grants()`, `audit_privileges()` = 0 — unchanged |

Regression: AT-MIG-01/02/03/04 re-run with the modified runner; **AT-MIG-10** (database at R1 head with data → 9016; ledger fingerprint pre = post; 0 violations); **AT-MIG-11** (9002 refused without B002); fresh-install order test; tampered/removed 9xxx aborts.

### 6.3 Migration chain 9002–9016 (exactly 15) **[PROPOSAL]**

| # | Name | Content | Replaces V1.0 | Regression |
|---|---|---|---|---|
| 9002 | `s4_bootstrap_assert_and_privileges` | B002 presence assert; `apply_grants`/`audit_privileges` MODIFY; `migration_seeded_table`; `rule_activation_version` registry | 0110 (part) | AT-MIG-06/09/11 |
| 9003 | `s4_identity_config_release` | `instance_identity`, `config_version_anchor`, `config_state_event`, `instance_module_flag`, `release_install_event`; `install_household_v2`, `adopt_existing_household`, `install_activate_config`, `cmd_accept_instance_config`, `cmd_prepare_config_draft`, `q_config_status`, `q_health`, `q_whoami`; `member.preference` | 0110 (part) | AT-ISO-01…07, AT-CFG-05…08, AT-REL-02/03, AT-MIG-10 |
| 9004 | `s4_constraint_replacements` | constraint replacement (`ADD CONSTRAINT … NOT VALID` → `VALIDATE` → `DROP` old) for `posting_plan.kind`, `household_setting.key`, `balance_checkpoint.kind`, `evidence_file.acquired_via`, `document.doc_type`; `evidence_object.storage_kind` + `r2_key` NOT NULL relaxed; `cmd_set_household_setting` MODIFY | 0110/0115/0116 (parts) | AT-MIG-06 after each replacement; AT-PLAN-04; AT-EV-01 |
| 9005 | `s4_audit_chain_v2` | §5.10 | 0111 | AT-CMD-06 (extended) |
| 9006 | `s4_registry_policy_accounts` | §5.4 incl. data migration, seed, HKD etc., `financial_policy`, `account` ALTER + backfill, `account_institution_event`, holder/card events, `cmd_create_account` MODIFY, `cmd_reassign_account_institution`, registry commands | 0112 | AT-REG-01…18, AT-ID-02…07, AT-CMD-05, AT-CUR-01/02 |
| 9007 | `s4_module_flag_enforcement` | `pol_require_module`, `pol_require_module_for_ac`, `pol_scope_filter`, all `t_scope_flag_*` triggers (restore-aware), prologues (MODIFY rows), `q_balances`/`q_evidence_access`/`can_read_evidence` MODIFY, enforcement matrix artifact | 0110/0113 (parts) | AT-FLG-01…11 |
| 9008 | `s4_economic_type_rule` | §5.3.4; `wrk_post_plan_chunk` MODIFY (typed items + chunking) | 0113 (part) | AT-ECON-01…05, AT-PLAN-01…03/06, AT-FAULT-01, BB-PLAN-01/02, AT-MUT-01 |
| 9009 | `s4_oauth` | §7.2: `authn_oauth_token` MODIFY (fail-closed NULLs, single-use `RETURNING`, refresh), `authn_oauth_refresh`, `authn_oauth_revoke`, `authn_register_client`, `cmd_revoke_ai_connection` MODIFY (owner-scoped token revoke), `cmd_approve_ai_connection` MODIFY, `require` MODIFY, `snapshot_decision` MODIFY, `oauth_client`/`ai_connection`/`ai_connection_token` ALTER, `ai_connection.scopes` CHECK replacement, legacy-scope mapping table | 0114 | BB-OAUTH-01…04, AT-CMD-04 (extended), AT-AIH-03/06, AT-SNAP-04 |
| 9010 | `s4_intake_drafts_validation_lease` | `bnx_intake` tables, `intake_validate`, drafts incl. `member_draft`, `cmd_create_import_plan` MODIFY, `cmd_approve_plan` MODIFY, handoff (`transfer_to_clearing`), review queue, account proposals, index consumer, mail tables, notifications, `exec_lease`, `stg_*` functions | 0116 | AT-EML-*, AT-MAIL-02…04, AT-HX-01…08, AT-INT-01…20, AT-AI-01…03, AT-PLAN-04/05, AT-CONF-01…04, AT-EXEC-01/02 |
| 9011 | `s4_documents_evidence_renditions` | §5.9 | 0115 | AT-DOC-01…22, AT-PRIV-01…06, AT-ARC-02 (extended), AT-EV-01…04 |
| 9012 | `s4_observations_reconciliation_loans` | §5.6, §5.7, §10 | 0117 | BAL01–12, AT-R28-01…23 + 09/11, AT-P0-R13/R15/R19, AT-PAY-*, AT-IMP-*, AT-ONB-* |
| 9013 | `s4_report_families_snapshot_status` | §5.8 | 0118 | AT-F1…F7, AT-P0-*, AT-RPT-*, AT-RPT-STALE-*, AT-ARCH-ACL-*, AT-SNAP-03/04 |
| 9014 | `s4_tax_core` | §5.13 | 0119 | AT-CRA-01…14, AT-NOAI-09 |
| 9015 | `s4_federation` | §5.12 | 0120 | AT-FED-01…05 |
| 9016 | `s4_backup_registry_cloud_usage` | `backup_run`, `backup_key_registry`, `restore_drill`, `cloud_usage`, `wrk_backup_recorded`, `wrk_restore_drill_recorded`, `wrk_audit_verified`, `q_backup_status`, `q_cost_status`; restore preamble generator | 0121 | AT-BAK-01…04 (PG16+PG17), AT-BK-03…05, AT-BKP-*, AT-SPEND-*, AT-NEON-* |

**Rules (restated; S4B-F03):** no `DROP` of any R1 object; `CREATE OR REPLACE FUNCTION` only with an identical signature — a changed signature is a **new overload or new name** with grants (OBJ marks these: `wrk_record_archive_event` overload; `install_household_v2`; `adopt_existing_household`); constraint changes only by **constraint replacement** recorded as MODIFY with regression; enum additions only in a dedicated migration (none in V1.2); `NOT NULL` relaxation only with a replacing CHECK; every new trigger restore-aware; every migration leaves a consistent database if the runner stops after it (`--upto`); `supports_schema_from = N-1`; no down-migrations.

### 6.4 Release and upgrade — IL §4. ### 6.5 Definer rules D1–D10 — V1.0 unchanged.

---

## 7. Security model

### 7.1 Google Sign-In, sessions, actor resolution — R1 REUSE; `resolve_actor` MODIFY (9005: envelope GUCs; 9003: 15-minute freshness for T3 commands — NEW-051 mitigation (4)); mitigations (1)–(5) adopted; NEW-051 OPEN_RISK until ODQ-22.

### 7.2 OAuth 2.1 for AI hosts (9009; AIH §4) — R1 core with the S4b corrections

#### 7.2.1 R1 defects fixed in `authn_oauth_token` (S4B-F09): missing `client_id`/`redirect_uri` → `INVALID_GRANT` (`coalesce` / `IS DISTINCT FROM`, never a NULL comparison); code redemption `UPDATE bnx.oauth_code SET used_at = now() WHERE code_sha256 = … AND used_at IS NULL RETURNING …` — 0 rows → `INVALID_GRANT` and all tokens of the connection revoked (replay); `cmd_revoke_ai_connection`: token revoke scoped to connections owned by the caller (both UPDATEs carry `member_id = a.member_id`). Tests BB-OAUTH-01 extended, **BB-OAUTH-04** (concurrent redemption → one token), AT-CMD-04 extended (cross-member revoke refused). These are also proposed to the AUD tracker owner as AUD-055+ candidates (pre-existing R1 defects).

#### 7.2.2 Additions — refresh issuance/rotation (30-day sliding; reuse → `invalid_grant` + revoke), DCR/CIMD, PRM/AS metadata, host profiles and redirect allowlists, revocation endpoint, `resource` audience — as V1.0/AIH §4.

#### 7.2.3 Legacy scope boundary (CROSS-02; **[OWNER_DECISION preserved: OR-M-04/05, OR-AIH-06]**)

| Legacy connection state (created under R1: `scopes ⊆ {read, propose}`) | V1.2 authorization |
|---|---|
| `read` | **only** `fin.balances.as_of` (`q_f1_balances` = R1 `balance_rows` path) and `fin.reports.replay_snapshot` / `fin.reports.snapshot_status` for **R-BAL/1 and F1** snapshots, restricted to the connection's `account_currency_ids`; nothing else |
| `propose` | **only** `fin.draft.create_transaction` / `.create_transfer` / `.revise` / `.withdraw` (= the original finance draft capability) on the consented account-currencies |
| any other catalog scope (`documents.*`, `tax.*`, `handoff.*`, `reports.read` for other families, `alerts.summary.read`, `finance.read` beyond balances) | **denied** (`SCOPE_NOT_CONSENTED`, P0403) until the member creates a **new consent** (new `ai_connection` row with the catalog scopes and subsets); legacy rows are never upgraded in place |
| connection without an `account_currency_ids` subset row (or an empty subset) | **deny** (uniform `NOT_AVAILABLE` on reads; `SCOPE_NOT_CONSENTED` on drafts) |
| taxpayer/document subsets | required for `tax.read`/`documents.read` consents (`ai_connection_subset(kind ∈ {account_currency, taxpayer, document_class})`); missing ⇒ deny |
| already-issued legacy **access tokens** | remain valid until their 15-minute expiry with the legacy semantics above; no extension |
| already-issued **refresh tokens** | none exist under R1; V1.2 never issues refresh tokens to legacy connections (`refresh_eligible = false`); a legacy connection can only be re-consented |
| `bnx.require()` / `snapshot_decision()` | map `read` → T0 **with the legacy restriction flag**; `propose` → T1 with the draft-only restriction; the catalog scope check happens in the Gateway **and** in the function prologue (`bnx.require_scope(a, 'documents.read')`) |

Tests: AT-AIH-13 (legacy `read` cannot call `doc.*`/`tax.*`/`handoff.*`/`fin.transactions.search`), AT-AIH-14 (legacy `propose` cannot call `doc.item.propose_classification`), AT-AIH-15 (missing subset ⇒ deny), AT-SNAP-04 (legacy `read` replay of an F3 snapshot ⇒ NOT_AVAILABLE), BB-OAUTH-02 (no refresh for legacy).

### 7.3 Tier policy ↔ risk classes — V1.0 unchanged. ### 7.4 Manual AI use — unchanged.

### 7.5 Secrets register (authoritative; CROSS-06, S4B-F12)

| Secret | Location | Holder |
|---|---|---|
| Neon `bnx_app`, `bnx_authn`, **`bnx_worker`** URLs | Cloudflare Worker secrets | Gateway only |
| Neon **`bnx_stager`** URL (if lease completions by the Executor are enabled) | GCP Secret Manager (`bnx-exec`) | Executor document/intake jobs |
| Neon `bnx_backup` URL | Secret Manager (`bnx-exec`, separate secret and SA) | backup/verify jobs only |
| restore identity (disposable database) | created per drill | restore-drill job |
| `bnx_migrator` URL | installer-only | installer |
| session secret, `REF_HMAC_KEY`, `HANDOFF_SEAL_KEY`, Google OAuth client, Executor launch WIF, Drive instance identity refresh token (Worker + Secret Manager), federation Ed25519 key | as V1.0 | — |
| `age` recipients; Owner private key (offline ×2); drill keyring (vault) | `backup_key_registry` fingerprints only; Owner; vault | SEC-K |
| shared-index location; mail credential | Secret Manager | Executor |

No job ever holds `bnx_worker`, `bnx_app`, `bnx_authn` or `bnx_migrator`.

---

## 8. Business API, catalog, routes — V1.0 §8 with: `POST /api/v1/commands|queries/{name}` dispatches **schema-qualified from the catalog** (`bnx.`/`bnx_tax.`/… — S4B-F22; unknown names in any schema → 404, BB-API-02); every enqueuing receipt carries `queue_generation` (KV hint for every enqueue — S4B-F13/F22); `jwt.js` fetches and caches JWKS with `kid` rotation (MODIFY); `POST /exec/v1/lease` and `/exec/v1/complete` per §9.2; `MCP_TOOLS` static map dropped.

---

## 9. Background work, Executor trust, backup, DR, cost

### 9.1 Dispatcher — R1 algorithm (`shouldReadNeon`, KV hint/drained, backstop) unchanged **[AUTHOR_RUNTIME_EVIDENCE]**; `dispatch.js` **MODIFY** (S4B-F13): unknown `kind` → item left queued with exponential backoff and an alert after 3 attempts, never `done`; known kinds dispatched by a table; **deploy rule**: the Worker release that understands a kind is deployed before the migration that can enqueue it (release manifest `min_worker_release` per migration; `install_activate_config` checks it); `dispatch_sim` extended with unknown-kind and rollback cases (AT-Q-02: unknown kind not lost across a Worker rollback; 0 lost).

### 9.2 Executor placement and trust (authoritative; CROSS-06, S4B-F12)

| Job class | Runs in | Credential | How results reach Neon |
|---|---|---|---|
| plan chunks (≤ `plan_chunk_size`), revalidation, housekeeping | Worker tick | `bnx_worker` (Gateway) | `wrk_*` |
| `DOC_DISCOVER`, `DOC_PROCESS`, `IMPORT_PARSE`, `INDEX_CONSUME`, `MAIL_EXACT_FETCH`, `MAIL_MOVE`, `REPORT_RENDER`, `INDEX_RENDER`, `T1_RENDER` | Cloud Run Job `bnx-executor` | **no posting-capable credential.** Lease: `POST /exec/v1/lease` with the job's Google ID token; the Gateway verifies signature, `iss`, `aud` (= instance), `exp`/`iat`, **and pins `sub` and `email` to the configured job service account and `azp` to the job's client id** (AT-EXEC-01: another SA's token refused); issues one lease (`exec_lease` row; nonce; 20-min TTL; one-time). Completion: `POST /exec/v1/complete` with the lease nonce and a staging payload (JSON Schema per job kind; size-capped); the Gateway validates and writes through **`stg_*` functions as `bnx_worker`**, or — when `bnx_stager` LOGIN is enabled — the job writes the same `stg_*` functions directly as `bnx_stager` (EXECUTE on `stg_` only; AT-EXEC-02: `bnx_stager` cannot call `wrk_`/`cmd_`). Staging rows never post; promotion to plans/documents happens in the Worker tick through `wrk_*` |
| `BACKUP`, `EVIDENCE_VERIFY` | Cloud Run Job `bnx-backup` (own SA) | `bnx_backup` | `stg_backup_recorded` via lease |
| `RESTORE_DRILL` | Cloud Run Job (own SA) | disposable restore identity | `stg_restore_drill_recorded` via lease |
| `AUDIT_CHAIN_VERIFY` | Worker tick | `bnx_worker` | `wrk_audit_verified` |

B4 marker check before every Drive/R2 write; B9 before every document job. The sentence "the Executor writes staging rows through `wrk_` calls" from V1.0 is withdrawn everywhere (DOC-LINT-01 rule L8).

### 9.3 Backup — normative procedure (replaces V1.0 §9.3; S4B-F11; AT-BAK-01 executed form **[AUTHOR_RUNTIME_EVIDENCE PG16]**)

1. Connect as `bnx_backup` to the **direct (non-pooled)** Neon endpoint; at most 2 connections (role limit).
2. `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT pg_export_snapshot();` → `<id>`.
3. In that transaction read the header facts: `ledger_version`; audit head `(max seq, hash, chain_version)`; ACTIVE config version/digest; `schema_migrations` versions + SHA-256; per-table counts and digests (from `migration_seeded_table` and `table_class`); trial balance; `instance_identity`.
4. `pg_dump --snapshot=<id> --format=custom --data-only --schema=bnx --schema=auth --schema=bnx_rpt --schema=bnx_doc --schema=bnx_intake --schema=bnx_tax --schema=bnx_fed -f data.dump` — single job (no `-j`).
5. Optionally `pg_dump --snapshot=<id> --format=custom --schema-only …` sequentially inside the same snapshot (weekly).
6. Keep the exporting transaction open until every `pg_dump` exits; then `ROLLBACK`.
7. `pg_dump` major ≥ server major; verify with `pg_restore --list` of the same major; record both versions in `backup_header.json` (also: `project_id`, `instance_uid`, release, config version, header facts of step 3, dump SHA-256, recipient fingerprints and generation — ISO-5, S4B-F24).
8. `age`-encrypt to the K2 recipients; upload to `bnx-<project_id>-vault`; re-download; decrypt with the **drill identity**; `pg_restore --list`; hash compare; `stg_backup_recorded`.
9. Restore (same identity): B001 → B002 → the recorded migration versions (runner, both lanes) → **generated** preamble (`TRUNCATE` of every `migration_seeded_table` row with `truncate_on_restore`) → `psql` load as `bnx_migrator` with `bnx.restore_mode = on` (every S4 trigger returns early under restore mode) → post-checks equal the header facts (counts, audit head, journal re-assertion, `q_balances` equality, no session secret in the dump — AT-BAK-01) → `release_install_event(kind = RESTORE)`. Restore-as-new: new `instance_identity` row (`origin = restore_as_new`), fingerprints re-keyed only with the HMAC key, sessions/tokens invalidated.

Retention **7D + 4W + 12M** (RET-01 conditional); egress-aware policy P-A…P-D; monthly automated drill into an isolated Neon database (drill job holds the drill identity only; it cannot decrypt an Owner-only archive — AT-BKP-20); Object Retention Lock only with O-8. Tests: AT-BAK-01/02 on **PG16 and PG17 with `pg_dump` 17** (closes NEW-052), AT-BAK-03 (restore-mode negative), **AT-BAK-04** (header facts equal values recomputed from the restored database; concurrent writes during the dump do not change header/dump consistency), AT-BK-03…05, AT-BKP-12/13/17/18/20; USAGE revoked → audit violation (negative).

### 9.4 Key custody — K2; no cloud escrow of the Owner key; `backup_key_registry` fingerprints only (SEC-K pending). ### 9.5 Cost and quota governance — V1.0 unchanged (incl. §9.5.2 document-lifecycle storage model; M0_PENDING).

---

## 10. R28 — V1.0 §10 with: explicit HALF_EVEN in `q_r28_loan_position` (S4B-F19); **fixture file V1.2** (`r28_fixtures_V1.2.json`, to be issued with WP-TEST TST-2) adds AT-R28-16…23 with exact expected outputs and the refusal codes `REJECT:INVALID_PRINCIPAL`, `REJECT:INVALID_PAYMENT`, `REJECT:PAYMENT_BEFORE_START` in the catalog error vocabulary; AT-R28-09/11 specified on the plan path (after §5.5.5); the reference engine `r28_reference.py` (S2, hash in the S2 manifest) is the oracle supplied to S5. **Range everywhere: AT-R28-16…23** (S4B-F16).

---

## 11. Test plan and traceability (P1-C; S4B-F16)

- R1 test rows in OBJ carry the **executed assertion text** from `g0_results.json` and the black-box TAP (not paraphrases): e.g. AT-MIG-03 = failure injected after 0106 body + ledger row; AT-MIG-04 = Draft-04 0001 in chain refused + superuser refused; AT-MIG-07 = Draft-02 conversion via 9001; AT-MIG-08 = Draft-04 0001–0007 under `bnx_migrator` fails; AT-BAL-03 = 2/3/4-line and FX journals committed; AT-CMD-01 = Google token rejections; AT-BAK-02 = Draft-04 negative control; BB-API-01 = account/category/opening/posting through `/api/v1`; BB-API-02 = CSRF/unknown routes.
- Corrected mappings: OBJ-018 (history 0001/0007) → AT-MIG-04; OR-N-04 → AT-MIG-01/02 (ledger, immutability) + AT-REL-01…07; Fable AT-REL-04 → AT-MIG-02; AT-DB-01…06 → AT-BAL-01…05/AT-MUT-01; AT-O4-* → AT-RPT-STALE-01…05 / AT-ARCH-ACL-01…04; AT-X-* → AT-HX-01…08; AT-OG-* → AT-CONF-01…04 + AT-PLAN-02; AT-BK-01/02/06 → AT-BAK-01/02 + AT-BKP-17/18.
- Fixture-changing tests marked MODIFY in OBJ: AT-CMD-05, AT-BAL-04, AT-CMD-03, AT-SNAP-03, BB-API-01, AT-MIG-01/06, AT-CMD-06, AT-BAK-01/02, AT-ARC-02, AT-CMD-04, harness.
- G0 has two phases: **phase 1** = the frozen R1 suite unchanged at R1 head (official PostgreSQL 16 and 17 builds, SCRAM auth, non-superuser bootstrap — S4B-F17/F19); **phase 2** = B002 + 9002–9016 with the re-baselined suite and the new IDs.
- Coverage: 141/141 OR-* (`Balnexa_V1_Design_Traceability_and_Acceptance_V1.2.csv`; every test/gate field filled with an ID or a justified `NOT_APPLICABLE` — CROSS-07); 59/59 AUD rows unchanged; new IDs listed in `Balnexa_S4_Test_Register_V1.2.csv`.

---

## 12. PWA, Dynamic UI, handoff

### 12.1 Menu and screens — V1.0 with: Quick Entry → `cmd_post_transaction` for members with `can_post`; otherwise a **`member_draft`** plan (CROSS-03); account creation → Worker HMAC → `cmd_create_account`; Settings read-only configuration view + "Prepare configuration change" (AE §6); onboarding screens.

### 12.2 Handoff (§6A, C-05) — BNX-S2-07 unchanged except the economic type: a handoff import creates a plan of kind `handoff` whose single item posts **`transfer_to_clearing`** against the member's `PROJECT_HANDOFF` clearing account with a `clearing_item` (`kind = PROJECT_HANDOFF_LEG` in the event payload); classification happens later through `clearing_resolution` under the Owner Gate; **`UNCLASSIFIED_EXTERNAL` does not exist** (CROSS-07, S4B-F15). OR-X-04 and OR-FIN-02 are satisfied because an unclassified external item never leaves the clearing account without a local evidence match.

### 12.3 Dynamic UI confirmation — V1.0 unchanged (sealed Mode H link; in-card approval off). ### 12.4 / 12.5 — unchanged.

---

## 13. P1/P2 closure (design) and S4b/re-review closure — `Balnexa_S4_P1_P2_Gate_Closure_Matrix_V1.2.csv` and RES

| ID | V1.2 design resolution | Gate (unchanged) |
|---|---|---|
| P1-A | DL §10 dedicated identity; PV-DRV-01 (a)–(f); archive guard independent-target rule (F14) | M0-B + security review |
| P1-B | §5.4.2–§5.4.5 (normalization match, duplicates, grandfathering, policy seed, region backfill, HKD; `cmd_create_account`; approval holds F21) | G0 |
| P1-C | §11 executed-text rows; corrected mappings; AT-R28-16…23 | S5 exit |
| P1-D | AIH §5 (unchanged) + OAuth prerequisites F09 | AIHOST-QUAL |
| P1-E | §9.3 normative procedure; restore-aware triggers; generated preamble; USAGE; PG17 | G0 (PG17) → M0-E; SEC-K at O-8 |
| P1-F | §10 fixtures V1.2; HALF_EVEN; AT-R28-09/11 on the plan path | G2 |
| S4b F01–F24, CROSS-01…07, RR-01/02 | RES rows (design status, execution gate, tests) | per RES |

---

## 14. Owner decisions — `Balnexa_S4_Unresolved_Owner_Decision_Register_V1.2.csv` (22 rows unchanged; V1.2 adds no new Owner decision — the nine re-review findings were resolved within existing decisions).

## 15. Work packages — `Balnexa_S4_Work_Package_Dependency_and_Acceptance_Matrix_V1.2.csv` (migration references 9002–9016; new tests).

## 16. Disposition of TCB rows and Amendment 03 [PROPOSED] mechanisms — V1.0 §16 unchanged except: T-40 dispatcher = R1 algorithm unchanged, `dispatch.js` MODIFY (unknown kinds); T-43 backup = R1 executed procedure normative.

## 17. Authorization boundary — everything here is documentation; S6 authorization, provider actions, PoCs, Drive/mailbox access, R2, M0, real data and expenditure each need separate Owner authorization; no gate is claimed passed; no identifier renamed (OWN-24, OR-NAM-02).
