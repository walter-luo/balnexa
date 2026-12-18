# Balnexa — BR V2.0 Draft-05 clause crosswalk

Final PR #85 handoff. Historical statuses remain unchanged. The following final Owner amendments override conflicting earlier text.

| Historical rule | Draft-05 disposition | Acceptance |
|---|---|---|
| R-8 and former BR-0.7 / candidate BR-IN-8 pre-import redaction | SUPERSEDED. Preserve complete Drive originals. Restrict extraction, disclosure and original access under BR-0.7 and BR-IN-8 | AT-BR-S08, S09, S14, INT-9 |
| Q16 and former RET-01 tiered database retention and oldest-year drill | SUPERSEDED. BR-BKP-1…5 retain the Drive mechanism, latest-only or native-only Neon and independent recovery. No change to separately approved evidence retention or K2 custody | AT-BR-S12, S30, INT-6, INT-9, AUD-050 |

**Sources.** Book = `sources/Balnexa_Owner_Requirements_Book_V1.2.md`; A02 = `sources/Balnexa_V1_Amendment_02_…`; A03 = `sources/Balnexa_V1_Amendment_03_…`; Delta = Owner Requirements Delta 2026-11-03 V1.0 (Design Inputs B; not in the repository). Earlier sources are preserved unchanged (Q3).

**Dispositions.** KEEP (carried unchanged in substance), CHANGE (carried with a stated change), MERGE (absorbed into another requirement), DEFER (kept for later, not in the first release), REMOVE (no longer a requirement). The reason column cites the Owner decision or the finding. A KEEP does not claim the item is implemented (§6.3 of BR V2.0 gives implementation states).

## 1. Requirements Book V1.2

| Id | Subject | Disposition | BR V2.0 | Reason |
|---|---|---|---|---|
| OR-P-01 | Open-source, bilingual household bookkeeping, mobile usability | KEEP | BR-0.1, BR-GEN-2, BR-PWA | — |
| OR-P-02 | Architecture C: one independent instance per household | KEEP | BR-0.4, BR-INST-1 | Q1 |
| OR-P-03 | H-A primary hosting | KEEP with explicit Drive exceptions | BR-0.9, BR-BKP-1…5 | Preserve Architecture C. Inventory GCS, R2, K2 and evidence gates before any separately approved replacement |
| OR-P-04 | Cloud-only production | KEEP | BR-0.6, BR-BKP-2 | BR-R15 |
| OR-P-05 | Cost objective about US$1/month; no paid service without approval | KEEP | BR-0.6, BR-OPS-5 | Defaults table |
| OR-P-06 | AI use manual and user-initiated; least-privilege tools; no self-approval | CHANGE | BR-AI-1, BR-IN-6, BR-BKP | Mail reading stays user-initiated (Q14); scheduled backup is not AI work |
| OR-P-07 | Google sign-in only, no Balnexa password | KEEP | BR-0.6, BR-MEM-1 | — |
| OR-P-08 | No bank connectivity or scraping | KEEP | BR-IN-1, BR-0.8 | — |
| OR-P-09 | Synthetic data only during development | CHANGE | BR-RST | Real data after go-live with separate authorizations (Q17) |
| OR-P-10 | English code and docs, Chinese Owner communication; licence | KEEP | BR-GEN-2 | Licence resolved Apache-2.0 (OR-NAM-05) |
| OR-M-01 | Several verified members per household | KEEP | BR-0.3, BR-MEM | Q2 |
| OR-M-02 | Member, holder, owner, viewer and AI connection distinct | KEEP | BR-0.3, BR-ACC-10 | Q2, Q7 |
| OR-M-03 | Account-level grants; private accounts never leak | KEEP | BR-MEM-1 | Q2, Q4 item 5 |
| OR-M-04 | Backend authorizes every read and write | KEEP | BR-MEM-2 | — |
| OR-M-05 | Revocation effective next request | KEEP | BR-MEM-3, BR-PWA-3 | Offline limit documented (BR-R12) |
| OR-A-01 | Institution → holder → account → currency hierarchy | KEEP | BR-ACC-1, §4 | — |
| OR-A-02 | Stable internal id; no automatic merge on last digits | CHANGE | BR-ACC-2 | Settled last-four rule; ambiguity is an exception |
| OR-A-03 | One account, several native currencies | KEEP | BR-ACC-1 | — |
| OR-A-04 | Account kinds; joint and organizational holding | CHANGE | BR-ACC-1, BR-INST-6 | Corporate accounts outside the household ledger (Q7) |
| OR-A-05 | Reporting currency is a setting | KEEP | BR-ACC-7 | — |
| OR-A-06 | Identity edge cases | CHANGE | BR-ACC-2, BR-ACC-3, S-07 | Last-four rule; card replacement and holder-name change kept |
| OR-A-10 | Canonical institution registry | CHANGE | BR-IN-9 | Q4 item 7: simplify workflow, keep data |
| OR-A-11 | Seed: Chinese large and joint-stock banks | KEEP | BR-IN-9, BR-0.5 | Existing seed data kept |
| OR-A-12 | Seed: Canadian and HK/CN additional institutions, brand rules | KEEP | BR-IN-9 | Existing seed data kept |
| OR-A-13 | Automatic institution discovery and verification | CHANGE | BR-IN-9 | Confirmation inside batch review (Q4 item 7) |
| OR-A-14 | Identity by full-number fingerprint | CHANGE | BR-ACC-2 | Settled last-four rule; managed reference for unnumbered accounts |
| OR-B-01 | Transaction kinds | KEEP | BR-ACC-4 | — |
| OR-B-02 | Transfers, repayments, principal never consumption or income | KEEP | BR-ACC-4 | — |
| OR-B-03 | Balance observations separate from journals | KEEP | BR-ACC-8 | BR-R02 |
| OR-B-04 | Posted entries never overwritten; Edit → Save path | KEEP | BR-INT-2, BR-PWA-4 | — |
| OR-B-05 | Exact decimal, time zone, date basis, idempotency, honest receipts | KEEP | BR-GEN-6, BR-INT-3 | — |
| OR-I-01 | Inputs: manual, CSV/XLSX/OFX/QFX, attachments, AI extraction | KEEP | BR-IN-1 | — |
| OR-I-02 | AI-first intake through validation and Owner Gate | CHANGE | BR-IN-2, BR-AI-1 | Batch confirmation (Q5) |
| OR-I-03 | AI reads masked documents only | KEEP | BR-0.7, BR-MEM-4 | — |
| OR-I-04 | No per-bank parser; no non-AI OCR promise | KEEP | BR-IN-1 | — |
| OR-I-05 | Originals unchanged, trusted hash, traceability, duplicates | KEEP | BR-IN-8, BR-IN-5, RP-18 | — |
| OR-I-06 (C-01) | Voice and image capture in AI hosts, confirmed in app | KEEP | BR-IN-1, BR-AI-1 | — |
| OR-I-10 | Gmail and Outlook as direct sources | CHANGE | BR-IN-6 | Only the two `@Banking` folders, user-initiated (Q14) |
| OR-I-11 | Wallet and payment-provider imports; no fictitious wallet balances | KEEP | BR-ACC-1, BR-IN-1 | — |
| OR-I-12 | Outlook folder routing with moves | REMOVE | BR-IN-6 | Owner 2026-12-11: never move mail |
| OR-I-13 | One evidence, draft, validation and approval path | KEEP | BR-IN-1 | — |
| OR-U-01 (O-1) | Every PWA menu task works without AI | CHANGE | BR-PWA | PWA daily tasks work without AI; intake, reconciliation and tax are AI work (SR-30) |
| OR-U-02 | Closed PWA menu items 1–8 | CHANGE | BR-PWA-4 | Screens regrouped mobile-first; items 1, 7, 8 kept as Settings, audit and handoff |
| OR-U-03 (C-02) | Transaction calendar | KEEP | BR-RPT-7 | BR-R09 |
| OR-U-04 (C-03) | Budget center deferred | DEFER | §5.2, RP-19 | Q10 |
| OR-U-05 (C-04) | Dynamic UI confirmation cards | CHANGE | BR-AI-1 | Optional where a host supports them; the app review screen is the guaranteed path |
| OR-U-06 | Mobile-first, accessible, no forced camera or microphone | KEEP | BR-PWA-1, BR-PWA-4 | — |
| OR-U-07 (C-05) | Inter-project handoff in V1 | KEEP | BR-INST-4 | Q4 item 1 |
| OR-U-08 | Bilingual institution display | KEEP | BR-GEN-2, BR-IN-9 | — |
| OR-X-01…05 | Handoff prompt: generation, JSON content, import, own-ledger posting, works without AI | KEEP | BR-INST-4 | Q4 item 1 |
| OR-R-01 (O-2) | Families F1–F7 plus R28, one generic surface | CHANGE | BR-RPT-1, §5 | 18 primary reports built on the families (Q10) |
| OR-R-02 | Deterministic versioned query layer; no silent currency sums | KEEP | BR-GEN-4, BR-ACC-6 | — |
| OR-R-03 | Family contents | MERGE | §5.1 | Mapped report by report |
| OR-R-04 | Seven P0 semantic cases (R09, R11, R13, R15, R19, R30, R31) | KEEP | §5, S-01, S-03, S-14, S-19 | Annual-fee case optional view (Q10) |
| OR-R-05 | Snapshot contents and CURRENT/STALE/ACCESS_REVOKED | KEEP | BR-RPT-4 | BR-R06 |
| OR-R-06 (O-4) | Report artifacts in Owner-private Drive, current-grant proxy | KEEP | BR-RPT-4 | Grants applied to archived results |
| OR-R-07 | Annual-fee rules | KEEP (optional) | RP-09 option | Q10 |
| OR-R-08 | Investments: realized vs unrealized vs FX; missing NAV flagged | KEEP | BR-INV-1/2 | Q12 |
| OR-R-09 | FX: settlement authoritative, reference quotes labelled, audited override | KEEP | BR-ACC-7 | — |
| OR-R-10 | R10, R26, R34 deferred | CHANGE | §5.2 | R26 now in RP-10; R34 kept as optional view (Q4 item 1); R10 deferred |
| OR-L-01…06 (O-5) | Intra-household loans R28 | KEEP | BR-INV-4, RP-12 | Q12 |
| OR-S-01 | Database-enforced journal and currency rules | KEEP | BR-INT-1 | BR-R01 |
| OR-S-02 | Atomic, idempotent command; changed payload refused | KEEP | BR-INT-3 | BR-R01 |
| OR-S-03 | Approval bound to exact version; fail closed | KEEP | BR-INT-4, BR-AI-1 | BR-R01 |
| OR-S-04 | Reproducible reports at a ledger version | KEEP | BR-INT-5 | — |
| OR-S-05 | Least privilege; restricted migrator; read-only backup role | KEEP | BR-INT-6 | BR-R01 |
| OR-S-06 | Append-only bitemporal ownership; shares ≤ 100 % | KEEP | BR-INT-7, BR-ACC-10 | — |
| OR-S-07 | Source-link history without loss | KEEP | BR-IN-5, RP-18 | — |
| OR-S-08 | Background work with devices off; bounded delay; Neon woken sparingly | KEEP | BR-BKP-2, BR-BKP-5 | — |
| OR-S-09 (O-6) | Evidence durability states; dual-verified copy | CHANGE | BR-BKP-3, §6.3 item 8 | Outcome kept (independently recoverable originals); mechanism reviewed individually |
| OR-S-10 | Tamper-evident audit trail | KEEP | BR-INT-8, BR-MEM-6 | — |
| OR-S-11 | No secrets exposed; encrypted backups with rotation | KEEP | BR-INT-9, BR-BKP-4 | — |
| OR-T-01 | AT-NOAI suite | CHANGE | BR-GEN-7, BR-PWA | Applies to PWA daily tasks |
| OR-T-02 | Golden oracles, P0 cases, privacy, revocation, BAL, backup tests | KEEP | BR-GEN-7, §8 | Existing tests reused |
| OR-T-03 | NOT_IMPLEMENTED never PASS; author tests not independent | KEEP | BR-GEN-7 | — |
| OR-T-04 | Amendment 02 tests | CHANGE | §2 of this file | Registry tests kept; mail and Outlook-move tests replaced |

## 2. Amendment 02 (no OR ids of its own; it amends the Book)

| Section | Subject | Disposition | BR V2.0 | Reason |
|---|---|---|---|---|
| §1 | Registry specification | CHANGE | BR-IN-9 | Q4 item 7 |
| §2 | Seed lists (mainland China, Canada, HK, payment providers) | KEEP | BR-IN-9, BR-0.5 | Seed data kept |
| §3 | Discovery contract | CHANGE | BR-IN-9 | Confirmation in batch review |
| §4 | Input channels, direct mail connection | CHANGE | BR-IN-1, BR-IN-6 | Q14 |
| §5 | Outlook folder routing and moves | REMOVE | BR-IN-6 | No mail moves |
| §6 | Accounting rules for wallets and providers | KEEP | BR-ACC-1, BR-ACC-5 | — |
| §7 | Bilingual display | KEEP | BR-GEN-2 | — |
| §8 | AT-REG-01…10, 12 and AT-PAY-01/02 | KEEP | AT-BR-REG, S16 | Test discovery and identity within batch review |
| §8 | AT-REG-11 (mail movement) | CHANGE | AT-BR-S09, S29 | Q14 supersedes the move assertion. Prove zero moves and no broad scan |
| §8 | AT-MAIL-01…05 | CHANGE | S-09, S-29 | Replaced by user-initiated folder reading tests |

## 3. Amendment 03

| Id | Subject | Disposition | BR V2.0 | Reason |
|---|---|---|---|---|
| OR-N-01 | One codebase, many independent instances | KEEP | BR-0.4, BR-INST-1 | Q4 item 4 |
| OR-N-02 | AI-ENTRY instance configuration contract | KEEP | BR-INST-1 | Q4 item 4 |
| OR-N-03 | AI-ENTRY, PWA settings, Neon and secrets separate | KEEP | BR-INST-1, BR-INT-9 | — |
| OR-N-04 | Incremental maintenance, no ledger reinitialization | KEEP | BR-OPS-4 | — |
| OR-H-01 | Morning-schedule mail discovery | REMOVE | BR-IN-6 | User-initiated reading of two folders (Q14) |
| OR-H-02 | Responsibility matrix with the morning schedule | REMOVE | BR-IN-6 | Same |
| OR-H-03 | Every banking message handed off; exception queue | CHANGE | BR-IN-6 | Within the two folders; unsupported items are exceptions |
| OR-H-04 | Versioned handoff contract; AI summary not evidence | CHANGE | BR-IN-6, BR-IN-8 | Summary never evidence kept; contract not needed |
| OR-H-05 | Bank code never decides destination; unassigned restricted | MERGE | BR-INST-1 | One instance per household |
| OR-H-06 | Checkpoints, coverage, retries, recovery | CHANGE | BR-IN-3, BR-IN-6 | Resumable batches and deduplication |
| OR-T-05 | AT-ISO, AT-CFG, AT-REL, AT-MH, AT-COV, AT-RTE | CHANGE | AT-BR-S15, AT-BR-LIFE, S09, S29 | ISO, CFG, REL kept; MH, COV, RTE replaced |
| OR-P-06, OR-I-10, OR-I-12, OR-U-02 annotations | Readings of Book clauses | MERGE | as §1 | — |

## 4. Requirements Delta 2026-11-03 (not in the repository)

| Id | Subject | Disposition | BR V2.0 | Reason |
|---|---|---|---|---|
| OR-NAM-01…05 | Product name, filenames preserved, codebase id, related project name, licence | KEEP | — | — |
| OR-FLG-01 | One release installs as one single-household instance | KEEP | BR-0.4 | — |
| OR-FLG-02 | Any number of independent instances | KEEP | BR-INST-1 | — |
| OR-FLG-03 | Deployment modes | KEEP | BR-0.4 | Q4 item 2 |
| OR-FLG-04…07 | Module flags `Canada`, `International`, `CRA`; semantics; migration; AI-ENTRY binding | KEEP | BR-INST-3 | Q4 item 3 |
| OR-DOC-01…03 | Inbox stewardship, sibling topology, Inbox read-only | KEEP | BR-IN-8 | — |
| OR-DOC-04 | Illustrative taxonomy | MERGE | BR-IN-8 | Design matter |
| OR-DOC-05 | Generic pipeline | CHANGE | BR-IN-2, BR-IN-8, BR-BKP-3 | Verify independent recovery and preserve applicable evidence controls |
| OR-DOC-06 | Database-first, knowledge-first, both routes | KEEP | BR-IN-8, BR-TAX-4 | — |
| OR-DOC-07 | Three indexes | CHANGE | BR-IN-8 | One operational index; external master index not used (Q14) |
| OR-DOC-08 | Search | KEEP | BR-RPT-2, RP-04 | — |
| OR-DOC-09 | Retention meaning | KEEP | BR-BKP | — |
| OR-EML-01…05 | Index-first consumption of another project's master index | REMOVE | BR-IN-6 | Q14 |
| OR-EML-06 | CRA correspondence notifications | CHANGE | BR-IN-6, BR-TAX-4 | Notices kept as knowledge; no push channel |
| OR-EML-07 | Public installation independent of the Owner's other projects | KEEP | BR-IN-1 | — |
| OR-FIN-01 | Amendment 02 rules stand; identity clause | CHANGE | BR-ACC-2, BR-IN-9 | Last-four rule |
| OR-FIN-02 | Personal, joint, corporate distinct | KEEP | BR-INST-6 | Q7 |
| OR-CRA-01 | Tax Preparation Core producing official T1 PDFs | CHANGE | BR-TAX-6/7 | No new form-filling requirement; configurable CRA kept (Q13) |
| OR-CRA-02 | Non-goals: no filing | KEEP | BR-0.8 | — |
| OR-CRA-03 | Taxpayer isolation | KEEP | BR-MEM, BR-TAX-2 | Grants per taxpayer |
| OR-CRA-04 | Historical tax intake and versioned facts | KEEP | BR-TAX-4 | — |
| OR-CRA-05 | Slip-to-evidence reconciliation | KEEP | BR-TAX-3 | — |
| OR-CRA-06 | Preparation state machine | CHANGE | BR-TAX-4 | Tax Knowledge versions instead |
| OR-INS-01 | Installer journey | KEEP | BR-OPS-4, BR-RST-1 | Proportionate |
| OR-FED-01 | Read-only federation | KEEP | BR-INST-2 | Q4 item 2 |
| OR-AIH-01…07 | One business API, two adapters, catalog, equivalence, security, no shared chat memory, fallbacks | KEEP | BR-AI-5, BR-MEM-4 | Host qualification on demand |

## 5. Earlier Owner decisions referenced by the Book

| Id | Subject | Disposition | BR V2.0 |
|---|---|---|---|
| O-1 | PWA without AI | CHANGE | BR-PWA (daily tasks) |
| O-2 | Report families | CHANGE | §5 |
| O-3 | AI sees masked documents only | KEEP | BR-0.7 |
| O-4 | Report artifacts private, proxied | KEEP | BR-RPT-4 |
| O-5 | R28 standalone | MERGE | RP-12 |
| O-6 | Single-copy onboarding window accepted for evaluation | CHANGE | BR-BKP-3 |
| O-7 | Evidence upload through R2 | DEFER | §6.3 item 8 review |
| O-8 | Locked retention not activated without approval | KEEP | BR-BKP |
| C-01…C-07 | See OR-I-06, OR-U-03/04/05/07, OR-R-06 (C-06 CSV export kept, PWA-native PDF/XLSX deferred), OR-A-02 (C-07) | as listed | — |

## 6. Legacy report codes R01…R34

All 34 are mapped in BR V2.0 §5.1 and §5.2. None is dropped silently: R10 is deferred; R34 is an optional view.

## 7. Gaps stated

- Private Drive Issue-Log rows (OD-GOV-1) were not readable in this review and are not re-dispositioned; the engineering Issue-Log is now private GitHub Issues (BR-AI-3).
- AUD and NEW statuses are verification history. The targets below are proposed checks, design evidence or supersession records. They do not imply coverage, passing tests or closure.
- The Delta is cited from the Owner's private package; it is not in the repository.

## 8. AUD-001…054 and NEW-048…052 to BR V2.0

Source: `AUD001_054_Master_Tracker.csv` at `a79e7a9` (59 rows). Status is copied from the tracker column `r1_status`, unchanged. "Superseded" means a later Owner decision replaced the audit's premise; the finding's protective intent is still carried where the BR column says so.

| Audit id | Subject | Tracker status | Carried by | Acceptance test |
|---|---|---|---|---|
| AUD-001 | Balances derived from journals | PARTIALLY_IMPLEMENTED_AUTHOR_TESTED | BR-GEN-4, BR-ACC-8 | AT-BR-S01, S24 |
| AUD-002 | Traditional bookkeeping workflows primary | UNCHANGED_IN_R1 | Superseded by BR-0.2 (AI-first, OD-AI-1…4) | Decision record BR-0.2, superseded |
| AUD-003 | Text and scanned PDF in the core pipeline | UNCHANGED_IN_R1 | BR-IN-1, BR-IN-2 (AI reads documents) | AT-BR-S08 |
| AUD-004 | ChatGPT-first interaction | UNCHANGED_IN_R1 | Superseded by BR-AI-5 (Claude and ChatGPT equivalent) | AT-BR-HOST (equivalence) |
| AUD-005 | Database integrity and role model | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-1…6 | AT-BR-INT-1…6 |
| AUD-006 | Outbox notifications | PARTIALLY_IMPLEMENTED_AUTHOR_TESTED | BR-INT-3 (atomic command, receipt) | AT-BR-INT-3, AT-BR-QUEUE (outbox commit and rollback, delivery requires separate proof) |
| AUD-007 | AI-ENTRY settings resource | UNCHANGED_IN_R1 | BR-INST-1, BR-0.4 (Q4 item 4) | AT-BR-HOST, AT-BR-LIFE |
| AUD-008 | R0 overrides | UNCHANGED_IN_R1 | BR-GEN-1 (one baseline; change control) | Decision record Q3 |
| AUD-009 | Reconciliation engine and AI investigator | UNCHANGED_IN_R1 | BR-ACC-5, BR-ACC-6, BR-AI-1 | AT-BR-S03, S04, S23 |
| AUD-010 | Evidence lifecycle | UNCHANGED_IN_R1 | BR-IN-8, BR-BKP-3 | AT-BR-S12 |
| AUD-011 | Authentication and database access | PARTIALLY_IMPLEMENTED_AUTHOR_TESTED | BR-MEM-1…3, BR-INT-6 | AT-BR-S14, INT-6 |
| AUD-012 | Hosting and backup | UNCHANGED_IN_R1 | BR-0.6, BR-BKP-1…6 | AT-BR-S12, S30 |
| AUD-013 | Report contracts R01–R34 | UNCHANGED_IN_R1 | BR-RPT-1, §5 (RP-01…18 and optional views) | AT-BR-S19, S17 and separate optional-control regressions |
| AUD-014 | Milestones and tests | UNCHANGED_IN_R1 | BR-GEN-7, §8.1 | all AT-BR |
| AUD-015 | Historical onboarding | UNCHANGED_IN_R1 | BR-IN-2, BR-IN-3 | AT-BR-S08 |
| AUD-016 | Starting date and amount per account-currency | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-ACC-8 (opening baseline) | AT-BR-S24 |
| AUD-017 | Account creation and identity | UNCHANGED_IN_R1 | BR-ACC-2, BR-ACC-3 (last-four rule, Owner-settled) | AT-BR-S07a…d, AT-BR-REG |
| AUD-018 | Durable evidence store | UNCHANGED_IN_R1 | BR-IN-8, BR-BKP-3 | AT-BR-S12 |
| AUD-019 | Safe matching and deduplication | PARTIALLY_IMPLEMENTED_AUTHOR_TESTED | BR-ACC-5, BR-IN-5 | AT-BR-S06, S21 |
| AUD-020 | Closed database trust boundary | PARTIALLY_IMPLEMENTED_AUTHOR_TESTED | BR-INT-6, BR-INT-9 | AT-BR-INT-6, INT-9 |
| AUD-021 | Valid AI-ENTRY example | UNCHANGED_IN_R1 | BR-INST-1 | AT-BR-LIFE (versioned configuration fixture) |
| AUD-022 | R0 entries for new requirements | UNCHANGED_IN_R1 | BR-GEN-1 | Decision record Q3 |
| AUD-023 | Automatic notification preferred | UNCHANGED_IN_R1 | BR-BKP-4 (failure reporting); BR-IN-6 (optional reminders) | AT-BR-S30 |
| AUD-024 | Reconciliation confirmation criteria | UNCHANGED_IN_R1 | BR-ACC-8, BR-AI-1 | AT-BR-S24 and reconciliation controls under S19 |
| AUD-025 | Consistent-snapshot backups | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-BKP-3 | AT-BR-S12 |
| AUD-026 | Processing tiers | UNCHANGED_IN_R1 | BR-AI-1 (batch confirmation) | AT-BR-INT-4 (approval and exception routing) |
| AUD-027 | Economic types and classification | UNCHANGED_IN_R1 | BR-ACC-4, BR-ACC-12, §4.2 | AT-BR-S01, S02, S22 |
| AUD-028 | Historical ledger version reproducibility | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-5, BR-RPT-4 | AT-BR-S28 |
| AUD-029 | Concurrent posting during onboarding | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-4, BR-IN-3 | AT-BR-S08, AT-BR-INT-4 (race) |
| AUD-030 | Evidence deduplication and privacy | PARTIALLY_IMPLEMENTED_AUTHOR_TESTED | BR-IN-6, BR-IN-8, BR-0.7 | AT-BR-S09, S21 |
| AUD-031 | Complete backup and restore | PARTIALLY_IMPLEMENTED_AUTHOR_TESTED | BR-BKP-3, BR-BKP-4 | AT-BR-S12, S30 |
| AUD-032 | Unattended ingestion and CLI agent specification | UNCHANGED_IN_R1 | Superseded: intake is Owner-started (BR-IN-2, BR-IN-6); only backups are unattended (BR-BKP-2) | Q14 supersession record and AT-BR-S09 |
| AUD-033 | Hosting evaluation HOST-001 | UNCHANGED_IN_R1 | BR-0.6, BR-BKP-5 (scheduler comparison) | BR-BKP-5 selection and recovery evidence |
| AUD-034 | Capacity and activation benchmark | UNCHANGED_IN_R1 | BR-IN-2 (bulk intake), BR-OPS-5 (free tiers) | Separate measured activation benchmark with versioned volume and latency limits required |
| AUD-035 | AI-ENTRY verification reproducibility | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INST-1, BR-GEN-7 | AT-BR-LIFE, AT-BR-HOST |
| AUD-036 | Cloud-only production, device independence | UNCHANGED_IN_R1 | BR-0.6, BR-BKP-2 | AT-BR-S30 plus unattended provider evidence |
| AUD-037 | Conflicting SQL declarations in normative DDL | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-OPS-4, BR-INT-6 | AT-BR-INT-6 |
| AUD-038 | Restore drills after drill-key rotation | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-9, BR-BKP-4 | AT-BR-INT-9, S30 |
| AUD-039 | Successive ownership changes | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-7, BR-ACC-10 | AT-BR-INT-7, S26 |
| AUD-040 | Snapshot hashes versus current-grant privacy | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-RPT-4 | AT-BR-S28 |
| AUD-041 | Immediate revocation of derived evidence access | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-MEM-3, BR-RPT-4 | AT-BR-S14, S28 |
| AUD-042 | Archive durability is not independent recovery | PARTIALLY_IMPLEMENTED_AUTHOR_TESTED | BR-BKP-3 | AT-BR-S12 (deleted original recovered) |
| AUD-043 | M0 and production resource isolation | UNCHANGED_IN_R1 | BR-INST-1, BR-RST-2 | AT-BR-LIFE (resource isolation) |
| AUD-044 | Deferred journal completeness | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-1 | AT-BR-INT-1 |
| AUD-045 | Currency identity and precision | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-1, BR-GEN-6 | AT-BR-INT-1 |
| AUD-046 | KV wakeup lost despite queued work | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-BKP-2, OR-S-08 (bounded background queue recovery) | AT-BR-QUEUE, BB-PLAN-02 (lost dispatch hint) |
| AUD-047 | Second copy versus archive egress throttling | PARTIALLY_IMPLEMENTED_AUTHOR_TESTED | BR-BKP-3 | AT-BR-S12 (throttled independent recovery) |
| AUD-048 | Independent PWA versus AI-host qualification | DOCUMENTED_MATRIX | BR-PWA-4, BR-AI-5, BR-GEN-7 (host checks NOT_TESTED with blocker) | AT-BR-UI, AT-BR-HOST and separate provider qualifications |
| AUD-049 | Restricted migrator | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-6 | AT-BR-INT-6 |
| AUD-050 | Backups read new tables | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-6, BR-BKP-3 | AT-BR-INT-6, S12 including sequences and restricted pg_dump |
| AUD-051 | Snapshot replay authorization | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-RPT-4 | AT-BR-S28 |
| AUD-052 | Bitemporal ownership ties | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-7 | AT-BR-INT-7, S26 |
| AUD-053 | Command Core and approval lifecycle black-box proof | PARTIALLY_IMPLEMENTED_AUTHOR_TESTED | BR-INT-3, BR-INT-4, BR-AI-1 | AT-BR-INT-3, INT-4 |
| AUD-054 | Source-link repeated transitions | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-IN-5 (Event allocation history) | AT-BR-S22 (repeated transitions), AT-SRC-01 |
| NEW-048 | Deferred triggers run as session role | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-1, BR-INT-6 | AT-BR-INT-1 |
| NEW-049 | Admin self-grant to another member's private account | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-MEM-2, BR-MEM-3 | AT-BR-S14 (self-grant denied), AT-CMD-03 |
| NEW-050 | Unknown command name mapped to HTTP 500 | AUTHOR_TESTED_AWAITING_INDEPENDENT_REPRODUCTION | BR-INT-3 | AT-BR-INT-3 and black-box HTTP 404 |
| NEW-051 | Compromised authentication credential can mint sessions | OPEN_RISK | BR-0.6, BR-INT-9 (platform security; no new security module) | design risk record |
| NEW-052 | pg_dump 17 not executed | NOT_EXECUTED | BR-BKP-3 (both supported PostgreSQL versions) | AT-BR-S12 on PostgreSQL 17 |
