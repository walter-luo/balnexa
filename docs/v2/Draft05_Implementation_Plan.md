# Balnexa Draft-05 implementation plan and gap inventory

> **HOLD — Owner decision D10, 2026-12-16. Read this before continuing any work package.**
> The Owner approved change requests CR-01…CR-07 for BR V2.1 (PR #88, `docs/requirements/Balnexa_BR_V2.1_Change_Requests_Impact_DRAFT.md`, §4.3). Until BR V2.1 is confirmed:
> - **Hold** AT-BR-S08 onboarding at scale and any other intake work (file formats, unreadable-file reporting, OCR amounts, statement balance checks), because CR-01 changes it.
> - **Continue only** work the change requests do not touch: AT-BR-INT-4 and the AT-BR-S24 statement variants, and the WP7/WP8 remainders.
> - **Do not start** WP6, WP9, WP12, WP13 or any member-related work; single user applies going forward, and the built member features stay as they are (D2, D2a).
> - The AT-BR-S02 card-refund FAIL noted in `WP0_BR_Acceptance_Harness.md` and in the PR #86 description is resolved (WP7/WP8 note, CI green on `a202716`); correct those notes in the next push.

Date: 2026-12-12 · Author: Claude (implementation lead) · Status: PLAN, read-only phase complete, no code changed or pushed

## 1. Frozen input (verified)

| Item | Value | Check |
|---|---|---|
| Repository | walter-luo/balnexa (private) | attached, cloned |
| PR #85 head, branch `s4/briefing-2026-12-11` | `42fc0cb050086438caca36b056480c6befcd9723` | equals the pinned commit; PR is draft, open, base `main` |
| `main` | `a79e7a9` (V1.0-R24, schema 9060) | no newer implementation exists; nothing to integrate |
| Clause Crosswalk | `c62a03d7…c6d9` | SHA-256 MATCH |
| Finding Resolution Matrix | `d3185e28…7ebf` | SHA-256 MATCH |
| BR V2.0 Draft-05 | `e8c5ec68…c0dc` | SHA-256 MATCH |
| CI on 42fc0cb (run 48972547376) | secret-scan PASS, executor-image PASS, 3 db-test legs in progress at 12:17 UTC | to record when finished |

Unavailable private sources (Requirements Delta 2026-11-03, Decision Addendum 2026-11-05, private Issue-Log rows) are marked UNVERIFIED and are not imported.

## 2. Existing system at a79e7a9 (static inventory, author observation, not a runtime certification)

- **Database:** 74 forward migrations (0002…0109 R1 core, 9001…9060 S4), ~17.6 k lines. Command core, idempotent receipts (0106), grants (0108/9049), deferred journal completeness (0102), currency integrity (0103), bitemporal ownership (0104), source-link event history (0105), snapshot authz (0107), dual-copy gate (0109), audit chain v2 (9005), registry (9006), module flags (9007), economic type rule (9008), OAuth (9009/9021), intake drafts and leases (9010), documents (9011), observations, reconciliation, clearing, lots and loans (9012), report families F1–F7, R09, R28, R30, R31 with snapshot status (9013), backup registry (9016), gateway catalog (9017), Executor work orders (9018/9025), mail routes (9028), statement drafts and matching (9043–9052), batch approval and review (9055–9057), alphanumeric last-four (9059/9060).
- **Worker** (Cloudflare, `apps/worker/src`, ~1.8 k lines): REST, MCP (`mcp.js`), OAuth, JWT, binding, dispatch, SIN detector, R2 presign.
- **Executor** (`apps/executor/bnx_exec`, ~3.6 k lines): doc validator/OCR, providers (Drive, Gmail, Graph), copy-dump, restore, age encryption, jobs. Local only, never run on Cloud Run.
- **PWA** (`apps/pwa/public/app`): main/api/queue/render/i18n (en, zh-Hans), menu with 191 lines of items.
- **Skills:** 7 host skills + AI-ENTRY template (configuration `ai-entry/2.1`).
- **Tests:** G0 and S4 core suites 1–31 (`tests/py`), black-box API and unit (`tests/blackbox`), PWA headless (`tests/pwa`), dispatch and archive sims (`tests/sim`), R28 oracle; ~305 distinct AT ids. CI: secret scan (SIN/PAN/gitleaks/license/manifest), db-tests PG16 C, PG17 C, PG17 ICU, executor image.
- **Tracker:** `AUD001_054_Master_Tracker.csv`, 59 rows (AUD-001…054, NEW-048…052).

## 3. Gap mapping by finding (W = working with evidence, M = modification required, X = missing, B = blocked by external gate)

| Finding | State | Evidence found | Work |
|---|---|---|---|
| V4-01 federation, BR-INST-2 | X | planned 9015 never written (OBJ-029) | new read-only federation query layer, peer grants, inter-instance transfer link, no journal sync (S15) |
| V4-02 file checkpoints, atomic approval | M | onboarding job states and list (9012/9027); batch approval 9055 | per-file checkpoint table, resume of missing work only, single-version activation, re-approval on in-scope change (S08, INT-4) |
| V4-03 nonunique candidate keys | **M (conflict)** | `account_number_fingerprint_uq` UNIQUE on (institution_id, number_fingerprint) in 9006:210; discovery AMBIGUOUS state exists | forward migration drops uniqueness, candidate lookup returns all matches, same institution+currency+tail ⇒ restricted ambiguity exception; managed reference for cash; alias/replacement history (S07a–d) |
| V4-04 originals amendment | M | SIN/PAN guards reject identifiers (9041/9042/9058, sin_detector); prior redaction rule | accept unredacted originals on Drive, SHA-256 of original bytes, minimal Neon facts allowlist, per-actor/purpose original-read scope, output masking; keep detectors as **output** guards, not intake rejection (S08, S09, S14, INT-9) |
| V4-05 §4.2 leg effects, tax treatment | M | economic type rule 9008; transfer second side 9051; lots/loans 9012 | event-type effect table and query layer for all 20 §4.2 rows incl. refund-to-credit, card-funded wallet, ROC, conversion fee, reversal/replacement (S01–06, S10, S11, S18, S22–27) |
| V4-06 §8.1 completeness, INT predicates | M | many INT predicates author-tested (AUD-044/045/049/050…) | register AT-BR-INT-1…9 leaves with pinned error classes |
| V4-07 dependency replay, revocation first | M | stale reasons today: LEDGER_CHANGED_IN_SCOPE, BACKDATED_CORRECTION, OWNERSHIP_CHANGED, FX_CHANGED, ANCHOR_CHANGED, ACCESS_REVOKED | add OPENING_REVISED, TAX_ALLOCATION_CHANGED, COVERAGE_CHANGED, PRICE_CHANGED, DEFINITION_CHANGED; revocation precedence over status incl. Drive copy (S28, INT-5) |
| V4-08 backup policy | **M (conflict)** | 9016 retention tiers DAILY/WEEKLY/MONTHLY (`backup_tier`, `RETENTION_SHORT`) | forward migration to latest-only / native-only policy, no tier rotation; keep restricted backup role, drills, key custody; Drive independent restore on PG16 and PG17 (S12, S30, INT-6, INT-9, NEW-052) |
| V4-09 history, source transitions, queue | M | 0104 ownership, 0105 source links, dispatch sim | bounded queue backstop test; reserve/release/link history assertions (INT-7, S22, QUEUE) |
| V4-10 numeric projections, golden reports | M | F1–F7, R09, R28, R30, R31 only | RP-01…RP-18 query definitions on one common projection; golden fixture and oracle (S16, S19) |
| V4-11 read-only mail | **M (conflict)** | `mail_move` job (intjobs.py:123) and `move()` in Gmail/Graph providers | remove move path from runtime (retire with migration and test), exact `@Banking` / `@Banking International` label filter, pagination, dedupe with Drive, Outlook fallback (S09, S29, REG, QUEUE) |
| V4-12 AI-ENTRY and host qualification | M | config is `ai-entry/2.1`; 2.0 contract in Amendment 03 | 2.0↔2.1 compatibility test, one active instruction version, expiry and rollback, stale skill copy detection (HOST, UI, LIFE) |
| V4-13 scheduler selection | X (record) / B (live) | 9016 schedule logic, dispatch sim | selection record comparing Cloudflare Cron vs GitHub Actions with measured budgets; live unattended run NOT_TESTED until authorized |
| V4-14 R34 inventory | X | no R34 definition in 9013 | optional R34 view over authorized external references; static catalog check (S17) |

Other gaps outside the 14 findings: Tax Knowledge, slip reconciliation and attribution (BR-TAX-1…7) X; AI consent by document class and taxpayer X; investment identical-property pooling per taxpayer/regime M; FX three-basis separation and override M (fx_rate_at exists with OVERRIDE > SETTLEMENT > REFERENCE); International CN/HK jurisdiction labels M; transaction calendar and 360/390 px UI checks M; clean-start dry run (S13) X; outbox/queue W-partial.

Working components to preserve and extend (not rewrite): command core and receipts, grants, deferred integrity triggers, bitemporal ownership, source-link history, snapshot authz, audit chain, module flags, registry data, handoff C-05 screens and `handoff_status`, report families, backup registry/restore functions, Executor validator, PWA offline queue, all existing AT suites.

## 4. Work packages and order

Each package: forward migration(s) 9061+, upgrade and clean-install tests, AT-BR tests with oracle and negative cases, existing regression green on PG16 C / PG17 C / PG17 ICU, implementation note in `docs/s4/` (or `docs/v2/`).

| # | Package | Findings / tests | Size |
|---|---|---|---|
| WP0 | Harness: `tests/py/run_br_acceptance.py`, `tests/oracle/br_oracle.py`, `tests/fixtures/br/` with SHA-256 manifest, evidence package writer, registry of all 47 AT-BR leaves (start as NOT_TESTED) | V4-06, §8.1 | M |
| WP1 | Account identity and aliases | V4-03, S07a–d, REG | M |
| WP2 | §4.2 event effects and economic projection | V4-05, S01, S02, S05, S06, S18, S22 | L |
| WP3 | Unresolved Funds and in-transit | S03, S04, S23, S24 | M |
| WP4 | Intake: originals, file checkpoints, batch approval, dedupe | V4-02, V4-04, V4-09, S08, S21, INT-4, INT-9 | L |
| WP5 | Read-only mail | V4-11, S09, S29 | M |
| WP6 | Ownership, tax attribution, Tax Knowledge, slips | S10, S26, S27, BR-TAX | L |
| WP7 | Investments and loans | S11, S18, S26 | M |
| WP8 | FX bases and override | S05, S25 | S |
| WP9 | Reports RP-01…18, stale dependencies, R34 | V4-07, V4-10, V4-14, S17, S19, S28, INT-5 | L |
| WP10 | Federation, consent subsets, modules CN/HK | V4-01, S15, S16 | M |
| WP11 | Backup policy, restricted export, Drive recovery, scheduler record | V4-08, V4-13, S12, S30, INT-6, NEW-052 | L |
| WP12 | PWA: member queries, offline, calendar, accessibility | S14, S20, UI | M |
| WP13 | Host, AI-ENTRY, skills, lifecycle, queue, clean start | V4-12, HOST, LIFE, QUEUE, S13, INT-1…3, INT-7, INT-8 | M |
| WP14 | Matrices (92 BR, 14 findings, 29 dispositions, 59 audits, 18 reports, 47 registrations), release prep, rollback, residual risks, NOT_TESTED register | handoff deliverables 3–5 | M |

Order: WP0 → WP1 → WP2/WP3 → WP4 → WP8 → WP7 → WP6 → WP9 → WP10 → WP5 → WP11 → WP12 → WP13 → WP14. One draft PR per one to three packages, each CI-green before the next stacks on it.

## 5. External facts to verify when used (design phase)

CRA line 12100 joint-income attribution and foreign-income conversion, line 12700 identical-property average cost, T1135 foreign assets, withholding; Bank of Canada daily rate methodology, release times, terms; Cloudflare Cron and GitHub Actions limits and billing; Gmail/Outlook connector label filtering. Each with official URL, retrieval date, tax year and scope. Fixture rates never establish tax law.

## 6. Expected NOT_TESTED (blocked) entries

Real Gmail and personal Outlook mailboxes; live Claude and ChatGPT connector qualification; real Drive unattended schedule and archive denial; Cloud Run / Cloudflare Cron live execution; real mobile device; Neon PITR; production deployment and clean start; first real intake. Each recorded with blocker, missing evidence and required Owner authorization. Mock results are never labelled provider evidence.

## 7. Environment notes

This cloud session has PostgreSQL 16 locally; PG17 is not installed (apt.postgresql.org is outside the network allowlist), so PG17 evidence comes from CI. Node 22 and Python 3.13 available (CI uses 3.12). No provider credentials are or will be used.

## 8. Boundaries kept

No merge, deploy, production data, provider access, paid service, workflow activation, archive move or reset. Synthetic fixtures only. No household evidence in the repository. Pushes only to the branch the Owner authorizes.
