# Balnexa — consolidated project briefing (requirements, architecture, status, open questions) — 2026-12-11

`DRAFT — AI-generated` (Claude). It becomes authoritative only once the Owner confirms it. Nothing in this file is evidence by itself: every statement names the source it was taken from, so that a reader can check it.

| Field | Value |
|---|---|
| Purpose | One entry point for a reviewer (another AI or a person) who must understand Balnexa today without reading the whole history |
| Code basis | `main` = `a79e7a9` (PR #84, V1.0-R24, merged 2026-12-04); CI green on that commit (db-tests PG16/PG17/ICU, secret-scan, executor-image) |
| Release in the code | `V1.0-R24`, schema extension range `9059`–`9060` (`apps/worker/src/release.js`) |
| Sources used | This repository (paths cited inline) and the Owner's private handoff records of 2026-11-12 … 2026-12-04 (not in this repository; cited as *private handoff* with their date) |
| Privacy | Generic: no instance URL, no account or card numbers, no folder or database ids, no balances. The household's own instance details stay private (Owner, 2026-11-13) |

**Evidence grades used here** (from the project's own convention): `OWNER_DECISION` (the Owner decided, with date), `IN_REPO` (the repository shows it), `AUTHOR_RUNTIME_EVIDENCE` (the author ran it; recorded in `EVIDENCE/`), `PRIVATE_RECORD` (stated in a private handoff, not checkable from this repository), `INFERENCE` (the author's reading; may be wrong).

---

## 1. What Balnexa is (one paragraph)

Balnexa (账知家, "Family Finance Nexus") is an open-source (Apache-2.0), bilingual (EN/中文) household finance system. Each household runs its own instance: a Cloudflare Worker (the Gateway, which also serves the PWA), a PostgreSQL database (Neon), and a Google Drive data folder. Since 2026-11-16 it is **AI-first**: the household's AI host (Claude or ChatGPT) does the work — reading statements, reconciling, reporting, filing — by following written **skills** and calling Balnexa tools over MCP; the database enforces every accounting and privacy rule; a person approves every AI draft in the PWA. Sources: `docs/s4/S4_AI_First_Workflows_Design_2026-11-16.md` §1–§2; `skills/README.md`; `README.md`.

---

## 2. Requirements — the latest state

### 2.1 Authority order

1. The Owner's decisions, newest first (`docs/s4/OWNER_DECISIONS_*.md`, and the decision rows `D-<stage>-n` in each `docs/s4/S4_*_Implementation_Notes.md`).
2. The Owner-private requirement set: Owner Requirements Book V1.2, Amendments 02 and 03, the Requirements Delta and Decision Addendum, and the S4 Unified Architecture V1.2. **These are not in the repository** (OD-PRIV-1 in `docs/s4/OWNER_DECISIONS_2026-11-14.md`; OD-REQ-1 in `docs/s4/OWNER_DECISIONS_2026-11-13.md` removes the Hostinger items from them); implementation notes cite them by section (e.g. `docs/s4/S4_CORE10_Implementation_Notes.md`).
3. AI-written design documents, which stay `DRAFT` until the Owner confirms them.

Consequence for a reviewer: the repository can be checked against the Owner decisions it records, but **not** against the private requirement books.

### 2.2 Requirements in force (as recorded)

| # | Requirement | Source | Grade |
|---|---|---|---|
| R-1 | **AI-first.** AI reads documents, reconciles, writes reports and runs workflows. Whatever an AI with a skill can do is not programmed; programs exist only for the database, validation and the transaction flow (draft → approval → posting). Reports are produced by AI. Withdrawn: statement parser, Executor document/import handlers, new fixed report families | `S4_AI_First_Workflows_Design_2026-11-16.md` §1 (OD-AI-1, OD-AI-2) | OWNER_DECISION 2026-11-16 |
| R-2 | **Functions are delivered as skills** ("skill替代主要代码开发"); history entry and verification are supported (W6) | same, §1, §4a (OD-AI-3) | OWNER_DECISION 2026-11-16 |
| R-3 | **B1** every figure in an AI report comes from a read tool; **B2** the database keeps its integrity rules; **B3/C-04** the AI drafts, a member approves in the PWA, the AI never posts or approves; **B4** every saved AI report carries the queries/snapshots it used | same, §1 | OWNER_DECISION 2026-11-16 |
| R-4 | **Runs on an AI platform; dual AI.** The household picks the runtime AI; the other platform reviews. Later refined: Claude and ChatGPT have the same functions, one Balnexa connector per host holding both entry and review scopes, the Owner names the role per conversation; the connection that prepared a draft never records its verdict | same, §2 (OD-AI-4); `CHANGELOG.md` V1.0-R20 (migration 9057) | OWNER_DECISION 2026-11-17, 2026-11-25 |
| R-5 | **PWA scope:** phone (offline) and web are only for queries, single-transaction entry, approving AI drafts, and viewing reports. File-based input goes through the AI | same, §2; private handoff 2026-11-18 (input/output design) | OWNER_DECISION 2026-11-17/18 |
| R-6 | **Data folder on Drive** (`Data_Folder_Convention.md`): originals in `20-Inbox` (read-only for AI), `30-Processed`, `10-Index`, `40-Reports`/`40-Exports`, `50-Skills`, `90-Review-exchange`. Balnexa has its own folder, separate from any other project | `docs/s4/Data_Folder_Convention.md`; design §2 | OWNER_DECISION 2026-11-13, 2026-11-17 |
| R-7 | **Skills in three copies** (generic in repo, household copy on Drive with SHA-256 check, native copy in the AI account), so hosts without native skills (ChatGPT) load them from Drive | `skills/README.md` | OWNER_DECISION 2026-11-16 (Q2) |
| R-8 | **SIN never enters Balnexa**; **card numbers: last 4 only**, no hard-coded debit prefixes; account references may be 4 characters with letters (≥ 1 digit) | `spec/sin-detector/`; `docs/s4/S4_PAN_Guard_2026-11-14.md`; `docs/s4/S4_R23_Implementation_Notes.md` | OWNER_DECISION 2026-11-07, 2026-11-15, 2026-12-04 |
| R-9 | **No double counting:** a statement covers its period; entries inside a covered period are held; a transfer between two statement accounts is posted once | `CHANGELOG.md` R11 (9050), R12 (9051) | IN_REPO |
| R-10 | **History entry:** years of past statements per account, oldest first, with chain checks (continuity, gaps, overlaps, duplicates) and a per-account verification report | design §3 W6; `skills/balnexa-history/SKILL.md` | OWNER_DECISION 2026-11-16 |
| R-11 | **Categories** predefined by the system (two-level list), member may add; accounts mainly generated from statements, manual creation possible | `CHANGELOG.md`; `OWNER_DECISIONS_2026-11-24.md` G4 (ISS-013) | OWNER_DECISION 2026-11-20, 2026-11-24 |
| R-12 | **Backups:** run by the AI, encrypted (`age`, K2 keys), kept in Drive `40-Exports`, with restore drills; retention RET-01 = 7 daily / 4 weekly / 12 monthly | `docs/s4/S4_9053_Implementation_Notes.md`; `OWNER_DECISIONS_2026-11-24.md` G4 | OWNER_DECISION 2026-11-23/24 |
| R-13 | **Public project, central releases:** problems go to the public issue tracker (made-up values only) and the household's private Issue-Log; the Owner alone decides release content and timing; release names `V1.0-Rnn` | `docs/s4/Issue_and_Release_Process.md`; `CHANGELOG.md` header | OWNER_DECISION 2026-11-15/16 |
| R-14 | **R0 interim amendment**: Owner-approved clause overrides between releases, text-only, never relaxing C-04/B1–B4/SIN/card rules | `governance/R0-BALNEXA-INTERIM-AMENDMENT.md`; `docs/s4/R0_and_Issue_Log_Design.md` | OWNER_DECISION 2026-11-21 |
| R-15 | **Development workflow:** Claude develops and opens the PR after full regression and scans; ChatGPT (Codex) reviews/tests the PR without pushing; Claude answers and merges under G1, deploys under G3 | `docs/s4/PR_Review_by_Codex.md`; `OWNER_DECISIONS_2026-11-24.md` (G1–G5) | OWNER_DECISION 2026-11-24, 2026-12-03 |
| R-16 | **Copyright and licence:** Apache-2.0, inbound = outbound, no CLA, licence headers in source files | `docs/s4/Copyright_and_Contributions.md` | OWNER_DECISION 2026-11-14 |
| R-17 | **Data entry paused:** no further bank-statement data is brought in until the project is complete; development first | private handoff 2026-12-03 21:52 | OWNER_DECISION (PRIVATE_RECORD) |

### 2.3 Earlier requirements that the AI-first direction changed

| Earlier text | Where it still appears | Current position |
|---|---|---|
| "A complete PWA usable without AI" | `README.md` Project Goals; private compendium 2026-11-12 §1 | Superseded by R-5 (PWA is for queries, entry, approval and reports only) |
| 34 fixed report surfaces (Draft-04 contract, gate G2) | `RELEASE_READINESS.md` §1 | Superseded by R-1 (reports by AI from read tools F1–F7, R09, R30, R31 and snapshots) |
| Executor document/import handlers, statement parser, Cloud Run jobs | `apps/executor/NOT_IMPLEMENTED.md` | Withdrawn by OD-AI-1; Executor code kept for backups/drills run by the AI |
| Codex does not take part (2026-11-10) | private memory only | Replaced by R-15 (2026-12-03) |

---

## 3. Architecture and functional design

### 3.1 Components

| Component | Code | Role |
|---|---|---|
| Gateway | `apps/worker/src/` (Cloudflare Worker): `index.js`, `oauth.js`, `mcp.js`, `card.js`, `binding.js`, `schema.js`, `dispatch.js`, `jwt.js`, `sin_detector.js`, `release.js` | REST `/api/v1`, OAuth 2.1 authorization + resource server (DCR, CIMD for Claude/ChatGPT), MCP server (tools = catalog entries covered by consent), binding checks that fail closed (`503 BNX_BINDING_MISMATCH` outside `supports_schema`), SIN guard, serves the PWA |
| Finance Core | `db/bootstrap/`, `db/migrations/` (core lane `0002–0109`, frozen R1; extension lane `9001–9060`, S4), `db/tools/run_migrations.py`, `db/catalog/` | Double-entry ledger, accounts, plans/approvals/posting, statements and drafts, reconciliation, reports and snapshots, OAuth connections and consent subsets, append-only hash-chained audit, SIN/PAN guards. All rules enforced in PostgreSQL `SECURITY DEFINER` functions; one role per caller class |
| PWA | `apps/pwa/public/app/` | Hash-routed ES modules; EN/中文; closed menu; Draft Confirm, batch approval, account setup, AI consent and connections screens; offline shell |
| Executor | `apps/executor/bnx_exec/` | Python job code; in practice used for the AI-run backup (`copydump.py`, `airun.py`) and restore drill via `tools/s4/ai_backup.py` |
| Skills | `skills/*/SKILL.md`, `skills/INDEX.csv`, `skills/BALNEXA-AI-ENTRY.template.md` | The workflows (§3.3). Generic copies; the household copy on Drive must be byte-identical |
| Installer / deploy | `deploy/install_instance.py`, `deploy/owner_deploy.mjs` | Installs/upgrades an instance (`--data-class synthetic|real`) |
| CI and tools | `.github/workflows/ci.yml`; `tools/s4/` | PG16/PG17/ICU suites, black-box API, PWA (Playwright + axe), simulator, SIN/PAN repo scans, gitleaks, licence headers, skill index, release manifest |

### 3.2 Trust boundaries (the invariants a reviewer should test)

- **C-04:** the AI channel can read (`RC-READ`) and draft (`RC-DRAFT`) only; approval and posting happen only through a member session in the PWA. A reviewer connection may record a verdict (`review.write`), never on a draft its own connection prepared (9055, 9057).
- **Consent:** each AI connection holds scopes and an account-currency subset; the database enforces the subset on every call.
- **Privacy guards:** SIN/ITN detector (spec v1.1.1, same spec in Worker, Executor and SQL; 9058 exempts 64-hex fingerprints under a `fingerprint` key); card numbers masked to the last 4 (9041/9042).
- **Integrity:** statement checks on submission and before approval (balance, continuity/gap, duplicate, fingerprint, currency); coverage holds (`HOLD:COVERED`, `COVERED_BY_STATEMENT`); transfers counted once (9051).
- **Audit:** append-only, hash-linked (`tools/s4/audit_chain_verify.py`).

### 3.3 Functional design — workflows and skills

| Workflow | Skill (version in `skills/INDEX.csv`) | What the AI does / what the database does |
|---|---|---|
| W1 statement intake | `balnexa-statement-intake` 0.7.0 | AI reads a statement, matches or proposes the account (`fin.account.propose[_from_statement]`), submits a statement draft with every printed line; DB checks balance/continuity/duplicates/guards; member approves in the PWA |
| W2 single entry | `balnexa-entry` 0.2.0 | Transaction or transfer drafts; held if inside a statement-covered period |
| W3 reconciliation | `balnexa-reconcile` 0.1.1 | AI explains exceptions from coverage/exception/matching reads; member decides |
| W4 reports | `balnexa-reports` 0.1.1 | AI writes reports from F1–F7, R09, R30, R31 and snapshots (B1); saves with an appendix of tool calls (B4) |
| W5 filing | `balnexa-filing` 0.1.1 | Copies to `30-Processed`, index rows |
| W6 history | `balnexa-history` 0.5.0 | Inventory, openings, statements oldest first, transfers in rounds, chain checks, per-account report |
| Review | `balnexa-review` 0.2.3 | Second AI reviews drafts/reports/skills; records verdicts; batch approval offers only drafts with a current PASS and no hold (G5, R17) |

Source: `docs/s4/S4_AI_First_Workflows_Design_2026-11-16.md` §3; `skills/README.md`; `CHANGELOG.md`.

---

## 4. Current status (as of the sources above)

| Area | State | Source | Grade |
|---|---|---|---|
| Code | `main` `a79e7a9`, V1.0-R24, schema 9060; no open PRs or issues on GitHub at the time of writing | git; GitHub API | IN_REPO |
| Tests | Full regression on R24: 300 pass / 0 fail / 0 skip (local PG16, black-box, PWA, simulator); CI green on `main` | `EVIDENCE/regression/2026-12-04_d9447ea_pg16-only/INDEX.md`; CI | AUTHOR_RUNTIME_EVIDENCE + CI |
| Deployment | Test instance (synthetic data) and production instance (real data) both run V1.0-R24 since 2026-12-04 | private handoff 2026-12-04 §1 | PRIVATE_RECORD |
| Go-live | Real data opened on production 2026-11-24 (O-8); V1.0-R19 proposed as the go-live release on 2026-11-25. The 2026-12-04 handoff still lists "Owner: declare go-live and resume data entry" as open | private acceptance report 2026-11-25; private handoff 2026-12-04 §3 | PRIVATE_RECORD — see Q-1 |
| Acceptance | W1, W2, W3, W4, W6, reviewer verdicts, production install/backup/drill: PASS on V1.0-R19. W5 filing (L-9056-1) and batch approval with a reviewer PASS (L-9056-2) not live-tested | private acceptance report 2026-11-25 | AUTHOR_RUNTIME_EVIDENCE |
| Production data | A small set of accounts created; first statement posted; two further drafts waiting; data entry then paused (R-17) | private handoffs 2026-12-03/04 | PRIVATE_RECORD |
| Skills | All seven skills `active`; household copies published by the Owner 2026-12-04 | `skills/INDEX.csv`; private handoff 2026-12-04 | IN_REPO + PRIVATE_RECORD |
| PR review by Codex | Piloted on PR #80 (R21): two Codex reviews, changes requested, findings fixed; Codex ran the full PG16 suite and PWA suite. PRs #81, #83, #84 (R22–R24) show no review | `docs/s4/S4_R21_Implementation_Notes.md` "Review by ChatGPT (Codex)"; GitHub PR reviews | IN_REPO — see Q-6 |
| Backups | Mechanism built and drilled (9053). Only manual production backups have run; no unattended daily schedule; RET-01 not met | private handoffs 2026-12-03 §1, §4 and doc 15 §3 | PRIVATE_RECORD — see Q-4 |
| Issues | All issues logged up to 2026-12-04 are fixed in R21–R24 (ISS-032..041, ISS-013) | `CHANGELOG.md` Unreleased; private Issue-Log | IN_REPO + PRIVATE_RECORD |
| Releases on GitHub | Only `V1.0-R02` and `V1.0-R03` are tagged/published; R04–R24 are listed under "Unreleased" in `CHANGELOG.md` | GitHub releases API; `CHANGELOG.md` | IN_REPO — see Q-8 |

---

## 5. Inconsistencies found in the repository

Each is an observation with its location. Fixing them is a separate change.

| Id | Observation | Location | Suggested resolution |
|---|---|---|---|
| I-1 | README says "Early development — not production-ready" and lists "a complete PWA usable without AI" as a goal | `README.md` | Update status (instances deployed, AI-first) and goals to R-1/R-5 |
| I-2 | Release readiness file is from R6.2-R1 (before S4): G2 BLOCK on 34 reports and a no-AI PWA, production BLOCK | `RELEASE_READINESS.md` | Mark as historical, or replace with a current readiness page |
| I-3 | PWA status says "built, not deployed, not claimed for G2" | `apps/pwa/NOT_IMPLEMENTED.md` | Update: deployed on both instances; G2 superseded |
| I-4 | Executor status lists Cloud Run, GCS/R2 stores and document/import handlers as owed; several are withdrawn by OD-AI-1 | `apps/executor/NOT_IMPLEMENTED.md` | Mark withdrawn items; keep backup/drill scope |
| I-5 | Skills README table shows old versions and "planned" skills (e.g. statement-intake 0.3.2 candidate, reports/entry/reconcile/filing planned) while `INDEX.csv` has all seven `active` at newer versions | `skills/README.md` vs `skills/INDEX.csv` | Generate the table from `INDEX.csv` or drop the version column |
| I-6 | Handoff README says "Development was paused by the Owner on 2026-11-12" | `docs/s4/handoff/README.md` | Mark the 2026-11-12 set as historical |
| I-7 | `CHANGELOG.md` keeps R04…R24 under "Unreleased" with "proposed", although they are deployed; GitHub has releases only for R02/R03 | `CHANGELOG.md`; GitHub releases | Cut dated sections per deployed release; publish tags |
| I-9 | The GitHub repository is **private** (checked 2026-12-11 via the GitHub API), while `README.md` points users to a public issue tracker and the Owner decided Balnexa is a public, general-purpose project (2026-11-12, 2026-11-15) | `README.md`; `docs/s4/Issue_and_Release_Process.md`; GitHub repository settings | Owner confirms whether private is intended; if so, update README and the issue process |
| I-8 | The data-entry pause (R-17) and the "declare go-live" step are recorded only in private handoffs | — | Record the decision (without instance details) in an `OWNER_DECISIONS_2026-12-03.md` |

---

## 6. Open questions that need verification

| Id | Question | Why it matters | How to verify |
|---|---|---|---|
| Q-1 | **Is the project "live"?** Real data opened 2026-11-24 and R19 was proposed as the go-live release, yet the 2026-12-04 handoff asks the Owner to declare go-live | G1 (Claude merges its own PRs), G2 (deploy token kept) and G3 hold only "until the production instance is live"; R22–R24 were merged and deployed under G1/G3 | Owner states the go-live date; record it; decide whether G1/G3 continue |
| Q-2 | **What does "project complete" mean** for resuming data entry (R-17)? | Without exit criteria, data entry and the remaining live tests (L-9056-1/2) wait indefinitely | Owner defines the criteria (e.g. a list of releases/tests); record it |
| Q-3 | Are L-9056-1 (filing) and L-9056-2 (batch approval with PASS) still to be first exercised on real data? | Two workflows have never run end to end live | Run both on the test instance with synthetic originals, or on the first real batch, and record |
| Q-4 | **How do backups run unattended?** The secrets file and drill key live on the Owner's PC; only manual backups have run; RET-01 is not met | Real data without a retention-compliant backup | Decide a scheduler and key custody (e.g. a scheduled AI task with a staged key, or a cloud job); then check `bnx.backup_run` for daily rows |
| Q-5 | Is the production instance still on V1.0-R24 / schema 9060 with bindings ok? | Status in §4 is from 2026-12-04 | `GET /api/v1/health` on both instances; `sys.whoami` (`project_id`, `data_class`) |
| Q-6 | Must every PR get a Codex review before merge, or was R21 a one-off pilot? | R22–R24 merged without one; R-15 reads as a standing workflow | Owner confirms; if standing, request Codex reviews of #81/#83/#84 after the fact |
| Q-7 | Which private requirement items (Requirements Book V1.2, Amendments 02/03, UA V1.2) are still binding after OD-AI-1…4? | A reviewer cannot see them; superseded items (G2 report surfaces, no-AI PWA) may be counted as gaps | Owner (or an AI with access) produces a short public traceability list: requirement id → kept / superseded / changed, without private text |
| Q-8 | Which release names correspond to which deployed commits? | Only R02/R03 are tagged; rollback and audit need tags | Create tags R04…R24 on the merge commits listed in `CHANGELOG.md` and the PR history |
| Q-9 | Are the design documents marked `DRAFT — AI-generated` (e.g. the AI-first design, this briefing, implementation notes) confirmed by the Owner? | Authority order puts unconfirmed AI drafts last | Owner confirms or lists exceptions |
| Q-10 | Do the household copies of skills on Drive still match `skills/INDEX.csv` (SHA-256)? | A mismatch makes an AI host refuse or run an unverified skill | Compare the Drive skill index with `skills/INDEX.csv` |
| Q-11 | Does each AI host still connect and see the intended accounts after R23/R24 (tool changes require a new conversation)? | Connector tool lists change with releases | `sys_whoami` and `fin.ledger.accounts` from each host |
| Q-12 | Neon free-tier limits (compute hours, branch count) under backup branches per deploy | Deploys create a backup branch each time; the test project already hit its branch limit | Neon console: branch count and CU-hours this month |

---

## 7. How to read the repository (shortest path)

1. This file.
2. `docs/s4/S4_AI_First_Workflows_Design_2026-11-16.md` (direction, roles, workflows).
3. `docs/s4/OWNER_DECISIONS_2026-11-13.md` … `2026-11-24.md`, then `docs/s4/PR_Review_by_Codex.md`.
4. `CHANGELOG.md` "Unreleased" (R04 → R24), then the newest implementation notes `docs/s4/S4_R21…R24_Implementation_Notes.md`.
5. `skills/README.md` and one skill, e.g. `skills/balnexa-statement-intake/SKILL.md`.
6. Code: `apps/worker/src/release.js`, `apps/worker/src/mcp.js`, `db/migrations/9043_s4_statement_drafts.sql` onwards.
