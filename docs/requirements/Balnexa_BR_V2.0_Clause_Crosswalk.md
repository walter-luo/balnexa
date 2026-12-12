# Balnexa — BR V2.0 clause-level crosswalk of earlier Owner requirements — DRAFT

`DRAFT — AI-generated` (Claude), with BR V2.0 revision 3. Answers review finding BR-R13 (PR #85 comment 7644073871). Not in force until the Owner confirms BR V2.0.

**Sources.** Book = `sources/Balnexa_Owner_Requirements_Book_V1.2.md`; A02 = `sources/Balnexa_V1_Amendment_02_…`; A03 = `sources/Balnexa_V1_Amendment_03_…`; Delta = Owner Requirements Delta 2026-11-03 V1.0 (Design Inputs B; not in the repository). Earlier sources are preserved unchanged (Q3).

**Dispositions.** KEEP (carried unchanged in substance), CHANGE (carried with a stated change), MERGE (absorbed into another requirement), DEFER (kept for later, not in the first release), REMOVE (no longer a requirement). The reason column cites the Owner decision or the finding. A KEEP does not claim the item is implemented (§6.3 of BR V2.0 gives implementation states).

## 1. Requirements Book V1.2

| Id | Subject | Disposition | BR V2.0 | Reason |
|---|---|---|---|---|
| OR-P-01 | Open-source, bilingual household bookkeeping, mobile usability | KEEP | BR-0.1, BR-GEN-2, BR-PWA | — |
| OR-P-02 | Architecture C: one independent instance per household | KEEP | BR-0.4, BR-INST-1 | Q1 |
| OR-P-03 | Hosting H-A (Workers, Neon, R2, Cloud Run, GCS vault) | CHANGE | BR-0.9, BR-BKP-5 | As built uses Workers, Neon, Drive; H-A is historical design (BR-R15) |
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
| OR-T-04 | Amendment 02 tests | CHANGE | §3 of this file | Registry tests kept; mail and Outlook-move tests replaced |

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
| §8 | AT-REG-01…12, AT-PAY-01/02 | KEEP | §8, S-16 | — |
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
| OR-T-05 | AT-ISO, AT-CFG, AT-REL, AT-MH, AT-COV, AT-RTE | CHANGE | §8 S-15 | ISO, CFG, REL kept; MH, COV, RTE replaced |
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
| OR-DOC-05 | Generic pipeline | CHANGE | BR-IN-2, BR-IN-8, BR-BKP-3 | Second copy via backups, not R2/GCS |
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

- Issue outcomes before 2026-12-12 (private Drive Issue-Log rows and AUD-001…054 statuses) are not re-dispositioned here; they are mapped to tests in the design phase without creating duplicates.
- The Delta is cited from the Owner's private package; it is not in the repository.
