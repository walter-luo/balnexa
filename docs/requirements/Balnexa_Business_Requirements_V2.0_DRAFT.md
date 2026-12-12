# Balnexa — Business Requirements V2.0 (self-review and revised baseline) — DRAFT

`DRAFT — AI-generated` (Claude), 2026-12-11 (America/Toronto). Not in force until the Owner confirms it after answering the questionnaire `docs/requirements/Owner_Decision_Questionnaire_V2.0_2026-12-11.md`.

| Field | Value |
|---|---|
| Purpose | Replace the scattered requirement record (private books, Owner-decision files, implementation notes, R0) with one versioned Business Requirements baseline, written from household use cases |
| Governing direction | Owner direction in PR #85 comments 7642607990 (full re-review assignment) and 7642830959 (latest clarifications), and the Owner's request of 2026-12-11 23:04 to self-review the requirements first. Where earlier decisions conflict, these win |
| Code basis reviewed | `main` `a79e7a9` (V1.0-R24, schema 9060) |
| Owner requirement sources reviewed | Owner Requirements Book V1.2 (`BNX-OWNER-REQ-BOOK-V1.2`), Amendment 02 V1.0, Amendment 03 V1.0, Owner Requirements Delta 2026-11-03 V1.0, Owner Decision Register Addendum 2026-11-05, the Owner-decision files in `docs/s4/`, and the private development record. These sources are Owner-private (OD-PRIV-1): this file cites their requirement ids and states dispositions, and does not reproduce them |
| Out of scope now | Architecture, data model design, functional design and code. They are revised only after this baseline is confirmed |
| Privacy | Generic. No household names, account numbers, balances or ids. Owner answers that name people or institutions stay in the private chat and the household's private records, not in this file |

**How to read.** §1 states what Balnexa is for. §2 is the self-review: what was wrong or missing in the old requirements. §3 is the revised requirement set. §4 is the conceptual data model. §5 is the report catalog proposal. §6 maps every old requirement to its new place. §7 closes the PR #85 briefing items. §8 lists the business acceptance scenarios. §9 states the sources that were missing. Items marked **[Qn]** depend on an answer in the questionnaire; the text shows the recommended answer until the Owner decides.

---

## 1. Purpose, users and boundaries

**BR-0.1 Purpose.** Balnexa keeps one household's complete, correct financial record — every account, every movement, every balance, from the earliest statement the household has — and turns it into answers the household uses: what we own and owe, where the money went, how investments did, what income must be declared for tax, and what is still unexplained.

**BR-0.2 How it runs.** AI-first. The household's AI host (Claude or ChatGPT) reads source documents and mail, proposes entries, explains results and writes reports, following written skills and a runtime-instructions file. The database holds the record and enforces accounting rules. Programs exist only for storage, deterministic calculation, validation and the posting path (unchanged principle OD-AI-1/2).

**BR-0.3 Users.** One operator: the Owner, who runs the instance, answers questions and approves. Household members are **holders** of accounts and **taxpayers**, not system users **[Q2]**. Balnexa is not a multi-tenant or multi-operator system and has no enterprise roles.

**BR-0.4 Instance.** One independent instance per household: its own database, its own Drive data folder, its own Gateway. Code stays generic so that another household could install it, but no feature is built for running several households **[Q1]**.

**BR-0.5 Technology stance (settled, Owner 2026-12-11).** Mature, supported products only (Cloudflare, Neon PostgreSQL, Google Drive/Gmail, Microsoft mail, the AI hosts' connectors, standard PWA browser features). Authentication and access control come from those platforms. Balnexa builds no security module, no authentication system and no role management. It keeps only: the instance boundary (one household's data reachable only by its operator and its authorized AI connections), accounting integrity, data validation, and the two privacy rules in BR-0.6. No new paid product without the Owner's approval.

**BR-0.6 Privacy rules kept.** (a) A SIN or other government identifier never enters Balnexa; the Owner redacts it before upload. (b) Account and card numbers are kept as institution + currency + the last four characters only (settled; see BR-ACC-2).

**BR-0.7 Non-goals.** Tax filing; payments or money movement; budgeting enforcement; bank feeds or screen scraping; multi-household hosting; a separate security product; a bespoke screen per report.

---

## 2. Self-review of the previous requirements

Sources reviewed: the repository at `a79e7a9` (Owner-decision files, implementation notes, migrations, skills, PWA menu, CHANGELOG), the private development record of 2026-11-12 … 2026-12-04 (compendium, roadmap, acceptance report, handoffs) and the two PR #85 reports. Type: **D** deficiency, **C** contradiction, **M** missing requirement, **U** unnecessary function, **W** wrong business assumption.

| Id | Type | Finding | Evidence | Change in V2.0 |
|---|---|---|---|---|
| SR-01 | D | There was no single requirement document. Requirements were spread over the Requirements Book, two amendments, the Requirements Delta, a decision addendum, ten Owner-decision files, about forty implementation notes, R0 and chat, with an authority order between them that a reader had to resolve clause by clause | `docs/s4/OWNER_DECISIONS_*`; OD-PRIV-1; §9 | This file becomes the only baseline; earlier sources become history **[Q3]** |
| SR-02 | D | Requirements were written as mechanisms (tiers T0–T3, scopes, consent subsets, gates G0–G2/M0/O-8, evidence grades) instead of household use cases with acceptance criteria. Much effort went into proving mechanisms; household outcomes (correct net worth, spending, tax income) had few end-to-end tests | `0106_command_core.sql` tier policy; `RELEASE_READINESS.md`; acceptance report 2026-11-25 | §3 states use cases and objective acceptance; §8 business scenarios |
| SR-03 | W | Assumed several system users (roles owner/admin/member/viewer, invitations, per-account grants, sessions per member). In practice one person operates Balnexa | `bnx.member.role`; `menu.json` item 1 (invite member, set grant) | One operator; holders are data, not users (BR-0.3) **[Q2]** |
| SR-04 | U | Enterprise-style controls added steps without household benefit: per-account-currency AI consent subsets, scope combinations, module flags, institution registry verification with brand/issuer events, dual-copy gate, cloud-usage meter, three implementations of the SIN detector, AI-host qualification gates | `9006`, `9007`, `9009`, `9016`, `0109`, `spec/sin-detector/` | Keep the instance boundary, integrity and BR-0.6; simplify the rest in the design phase (§6) **[Q4]** |
| SR-05 | W | "Every AI draft is approved by a member in the PWA" (C-04) was applied draft by draft. With years of history (hundreds of statements) this makes the Owner the bottleneck; batch approval was added late and only for drafts with a reviewer PASS | `OWNER_DECISIONS_2026-11-24.md` G5; handoff 2026-12-03 (3 of 10 drafts submitted, then stopped) | Batch confirmation with exception review **[Q5]** |
| SR-06 | W | A second AI reviewer was treated as a near-mandatory step (reviewer verdict needed for batch approval; separate reviewer connection, then combined) | 9055, 9057; `balnexa-review` | Review is optional and on demand **[Q6]** |
| SR-07 | C | "Complete PWA usable without AI" (README, compendium) contradicts OD-AI-4 (PWA only for queries, entry, approval, reports) | `README.md`; design §2 | PWA scope per BR-PWA |
| SR-08 | D | The PWA works for a desktop with a keyboard but not on a phone: long text, generic forms, JSON input for corrections, reconciliation and key registration | private work plan 2026-11-22 "How-to notes" (menu 3 → JSON); Owner assessment 2026-12-11 | Mobile-first redesign is a requirement (BR-PWA) |
| SR-09 | M | No real offline operation (shell only) | `apps/pwa/NOT_IMPLEMENTED.md`; CORE-9 notes | Offline entry and cached data (BR-PWA-3) **[Q15]** |
| SR-10 | D | Cross-account transfers forced statement order: the second side of a transfer could only reference a posted first side, so history had to be entered in rounds, oldest first, with the Owner approving between rounds | ISS-20261204-037; `balnexa-history` 0.5.0 "transfers in rounds" | Order-independent matching via "in transit" items (BR-ACC-5, BR-IN-4) |
| SR-11 | M | No requirement for funds whose source or destination is unknown. The ledger already has clearing items (`transfer_to_clearing`, `clearing_resolution`), but no workflow, screen or report used them; ISS-038 was solved by creating accounts or classifying | `0003_ledger.sql` `clearing_item`; ISS-038 | Unresolved-funds (clearing) account is required (BR-ACC-6); presentation **[Q9]** |
| SR-12 | D | Reports: seven families plus R09/R28/R30/R31 cover the core, but there are no trends, comparisons, income by source, tax income, unresolved funds, or useful filters by holder; only R-BAL is replayable from a stored snapshot | `9013`; `balnexa-reports` 0.1.1 | 8–20 report catalog (§5) **[Q10]**; saved results kept (BR-RPT-4) |
| SR-13 | C | The same names R01…R34 mean report codes (Draft-04 catalog, `report_definition.legacy_codes`) and release names (V1.0-R01…R24) | `9013` seed; `CHANGELOG.md` | Report ids become RP-01…; release names keep V1.0-Rnn |
| SR-14 | M | Holder and taxpayer are not used anywhere although the model has parties, legal/beneficial owners with shares and individual/joint/corporate scope. Tax income per person is impossible without them | `0002` `account_ownership_event`, `account_scope_event` | Holder per account (person or Joint) is required (BR-DATA-2) **[Q2, Q7]** |
| SR-15 | M | Annual tax knowledge and banking income for tax were not required | Owner 2026-12-11 | BR-TAX **[Q11–Q13]** |
| SR-16 | M | Mail intake was designed for an Executor that was later withdrawn (mail sources, routes); no working requirement remains | `9010`, `9025`, `9028`; OD-AI-1 | BR-IN-6 through the AI host's mail connectors **[Q14]** |
| SR-17 | D | Backups: designed and drilled, but they need an AI session plus key material staged from the Owner's PC; only manual backups ever ran; retention RET-01 not met | `S4_9053_Implementation_Notes.md`; handoffs 2026-12-03/04 | Scheduled backups that run with every device off (BR-BKP) **[Q16]** |
| SR-18 | D | Runtime instructions changed through several Owner steps (new entry-file versions confirmed by renaming, skill publication by the Owner, R0 generations). Routine fixes waited on the Owner | `R0_and_Issue_Log_Design.md`; private handoff 2026-11-20 lessons | One AI-maintained runtime-instructions file with delegation rules (BR-AI-2) **[Q8]** |
| SR-19 | C | Two issue logs (private Drive Issue-Log, public GitHub tracker) while the repository is now private | `Issue_and_Release_Process.md`; GitHub API 2026-12-11 | One Issue-Log (BR-AI-3) **[Q1]** |
| SR-20 | C | Go-live is undefined: real data opened 2026-11-24, R19 proposed as go-live, yet "declare go-live" was still open on 2026-12-04; G1/G3 depended on it | PR #85 Q-1 | Go-live = clean start after V2.0 acceptance (BR-RST, BR-OPS-2) |
| SR-21 | W | Manual entries inside a statement period were held as duplicates (V-14). Correct for double counting, but a receipt or a cash note entered before the statement arrives should be matched to the statement line and keep its detail, not be refused | 9050 `HOLD:COVERED` | Match-and-enrich rule (BR-IN-5) |
| SR-22 | M | Investment treatment was not decided: lots and dispositions exist in the schema but no workflow fills them; performance and capital-gain needs were never stated | `9012` `investment_lot`; F4 | **[Q12]** |
| SR-23 | M | Reporting currency and FX source were implicit | `fx_quote`; F1/F5 `reporting_currency` | BR-ACC-7 (default CAD, Bank of Canada daily rates for valuation) — default table in the questionnaire |
| SR-24 | U | Withdrawn or never-used scope still in code and docs: Executor Cloud Run jobs, GCS/R2 stores and presigned uploads, document renditions, onboarding jobs, handoff screens, Draft-04 34 report surfaces, notifications, old CRA/tax screens | `apps/executor/NOT_IMPLEMENTED.md`; `apps/pwa/NOT_IMPLEMENTED.md` | Retire in the design phase unless a V2.0 requirement needs them (§6.2) |
| SR-25 | D | Docs disagree with the code and with each other (README "not production-ready", stale release readiness, PWA "not deployed", skills README versions) | PR #85 I-1…I-9 | Updated together after V2.0 is confirmed (§7) |
| SR-26 | M | No defined clean start: the production database holds trial data entered under old rules | handoffs 2026-12-03/04 | BR-RST **[Q17]** |
| SR-27 | D | Too many Owner actions per change: deploy tokens, key staging, skill publication, entry-file renames, connector re-authorization, step-by-step console instructions | handoffs 2026-11-19 … 12-04 | BR-OPS-1: Owner acts only on product decisions and consequential actions |
| SR-28 | M | Categories carry no tax meaning (medical, donations, childcare, tuition, union dues, etc.), so tax knowledge cannot be derived from the ledger | `9045` categories | Categories may carry tax tags (BR-TAX-4) |

**Findings from the Owner requirement books (Book V1.2, Amendments 02/03, Delta 2026-11-03).** These books were written before any code existed and before the AI-first decisions of 2026-11-16 … 11-18. Several of their premises no longer hold.

| Id | Type | Finding | Source ids | Change in V2.0 |
|---|---|---|---|---|
| SR-29 | C | Account identity by verified institution + verified holder + a protected fingerprint of the **full** account number, "never by last digits", conflicts with the Owner's settled rule of 2026-12-11 (institution + currency + last four characters). The fingerprint needs full numbers that AI may not see and that the household does not want stored | OR-A-02, OR-A-06, OR-A-14, OR-FIN-01 | Superseded by BR-ACC-2. The risk the old rule addressed (two accounts sharing a tail) is handled by institution + currency + holder + an exception, never by guessing (§8 S-07) |
| SR-30 | C | "Every PWA menu task works with all AI unavailable" and the AT-NOAI acceptance suite made the PWA a second complete product; it conflicts with AI-first (OD-AI-1/4) and produced the generic forms of SR-08 | OR-U-01, OR-U-02, OR-T-01, OR-CRA-06 last bullet, OR-EML-07 | Narrowed: the PWA's own daily tasks (view, quick entry, batch confirmation, reports on the phone) work without AI; intake, reconciliation and tax work are AI tasks (BR-PWA) |
| SR-31 | W | Several verified members with roles, per-account grants, private accounts hidden from other members, immediate revocation, taxpayer isolation even from the Owner, ten-member cap | OR-M-01…05, OR-CRA-03, OR-L-06 | One operator (BR-0.3); holders and taxpayers are data **[Q2]** |
| SR-32 | U | Inter-project handoff by generated prompt/JSON (C-05), read-only cross-instance federation, R34 cross-project correlation, deployment modes and the multi-instance AI-ENTRY 2.0 contract (nine sections, binding checks, isolation invariants) | OR-X-01…05, OR-FED-01, OR-FLG-03, OR-N-01…03, Amendment 03 §3–§5 | Removed from V2.0 **[Q4]**; one household per instance stays (BR-0.4) |
| SR-33 | U | Three module flags (`Canada`, `International`, `CRA`) that gate data by country and switch the tax module on, validated on every operation | OR-FLG-04…07 | Removed: jurisdiction is a property of the institution and account; tax features apply where tax data exists **[Q4]** |
| SR-34 | C | Mail: first direct Gmail/Outlook connection with Outlook folder moves (Amendment 02), then a scheduled morning-brief process pushing handoffs (Amendment 03), then index-first consumption of another Owner project's master index (Delta). None was built; each conflicts with the Owner's 2026-12-11 rule (only the two `@Banking` folders, no moving) | OR-I-10, OR-I-12, OR-H-01…06, OR-EML-01…07 | Superseded by BR-IN-6 **[Q14]** |
| SR-35 | C | Hosting and evidence assumed Cloudflare R2 for evidence, Cloud Run jobs for background work, an encrypted GCS backup vault and a dual-copy evidence state; the as-built system uses Drive for originals and backups and has no background executor | OR-P-03, OR-S-08, OR-S-09, OR-DOC-05 step 7 | Evidence = Drive original + recorded hash; backups per BR-BKP; scheduler per **[Q16]** |
| SR-36 | U | A canonical institution registry with a fixed seed list, legal names, identifiers, effective-dated brands and acquisitions, and a verification workflow before an institution may be used | OR-A-10…13, OR-U-08, Amendment 02 §1–§3 | Simplified: AI proposes the institution from the first statement; the Owner confirms it in the batch review; brand and issuer history kept only as aliases. Bilingual display kept (BR-GEN-2) |
| SR-37 | M | Good rules in the books that the current requirement record lost: e-wallets with a real balance are accounts, payment methods and networks (Apple Pay, UnionPay) never are; a card-funded wallet payment is one event; structured exports (CSV, XLSX, OFX/QFX, wallet exports) are inputs | OR-I-01, OR-I-11 | Restored in BR-ACC-1, BR-ACC-5, BR-IN-1 |
| SR-38 | M | Balance observations: a statement or Owner balance is an observation, never a journal entry; the difference with the ledger is an exception, never an automatic balancing entry; a missing baseline shows "cannot reconcile", never zero; conflicting observations are kept | OR-B-03 | Restored in BR-ACC-8 |
| SR-39 | D | Intra-household loans (R28) were specified in great depth (effective-dated rates, day count, compounding, TERMS_UNVERIFIED, eliminations) for a need the household has not shown | OR-L-01…06, R28 fixtures | Kept as a rule set inside general loan tracking; depth **[Q12]** |
| SR-40 | D | Annual credit-card fee eligibility and waivers (R19/R20) were a P0 semantic case | OR-R-04, OR-R-07 | Kept as an optional view of RP-09 **[Q10]** |
| SR-41 | W | The tax module was to produce filled official T1 PDF forms and schedules with a preparation state machine; the Owner's 2026-12-11 direction asks for tax knowledge, income for tax and guidance, without filing | OR-CRA-01, OR-CRA-06 | Replaced by BR-TAX; slip reconciliation (OR-CRA-05) and the tax-document history (OR-CRA-04) are kept **[Q13]** |
| SR-42 | D | Document lifecycle with an Inbox per module and period, sibling managed folders checked by folder ids, three routes (`DATABASE_FIRST`, `KNOWLEDGE_FIRST`, `BOTH`) and three separate indexes | OR-DOC-01…09 | Kept in substance (originals untouched, processed copy, one index, knowledge files for tax); the folder topology and routing are a design matter, not a requirement (BR-IN-8, BR-TAX-3) |
| SR-43 | KEEP | Rules that remain right and are carried into V2.0: no bank connectivity or scraping (OR-P-08); cloud-only production (OR-P-04); cost objective and no paid service without approval (OR-P-05); Google sign-in, no Balnexa password (OR-P-07); exact decimal money, time zone and date basis (OR-B-05); posted entries never overwritten (OR-B-04); classification rules (OR-B-02); database-enforced integrity (OR-S-01); atomic idempotent commands (OR-S-02); approval bound to the exact version (OR-S-03); reproducible reports and stale flags (OR-R-05, OR-S-04); FX: settlement rates authoritative, reference quotes labelled, Owner override audited (OR-R-09); investments: realized vs unrealized vs FX, missing prices flagged (OR-R-08); voice and image capture in the AI host ending in a draft confirmed in the app (OR-I-06) | as listed | BR-0.5, BR-0.7, BR-GEN, BR-ACC, BR-AI-1, BR-RPT |

---

## 3. Revised Business Requirements V2.0

Each requirement has an id, the rule, and how acceptance is shown. "AI" means the household's AI host following a skill; "Owner" means the operator.

### 3.1 General (BR-GEN)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-GEN-1 | One baseline: this document, versioned (V2.0, V2.1 …). Owner decisions after confirmation are recorded as amendments to it, not in separate files | Every later change references a BR id and version |
| BR-GEN-2 | Bilingual interface and reports (English, 简体中文); internal names, skills and files in English | PWA and report labels exist in both languages |
| BR-GEN-3 | The household's data lives only in its database and its Drive data folder; the repository holds generic code and synthetic test data only | Repository scans find no household data |
| BR-GEN-4 | Every figure shown or reported comes from a deterministic database calculation; AI never invents or computes a reported figure (B1 kept) | Report figures match the query results exactly |
| BR-GEN-5 | Corrections never destroy history: an original source and the original entry stay traceable after any correction (append-only facts kept) | A corrected item shows original, correction and result |

### 3.2 Accounts and accounting semantics (BR-ACC)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-ACC-1 | Account kinds: bank deposit, cash, e-wallet (only where the provider holds a real balance), credit card, investment, loan payable (mortgage, line of credit, loan), loan receivable, other asset; plus the internal **unresolved funds** account (BR-ACC-6). Payment methods and networks (for example a phone wallet that only passes a card payment through, or a card network) are never accounts. One account may hold several currencies; a new currency does not create a new account | Each kind can be created and reported; a phone-wallet card payment creates no wallet balance |
| BR-ACC-2 | **Account identity (settled, Owner 2026-12-11):** an account is recognized by institution + currency + the last four characters of its reference (digits, or letters with at least one digit). Internal stable ids link everything. Ambiguous candidates are flagged as an exception, never guessed. Full numbers are never asked for or stored | Same-tail collision and not-yet-registered account scenarios (§8 S-07) |
| BR-ACC-3 | Card reissues and replaced account numbers are recorded as a new reference on the same logical account (aliases), so history stays continuous | A card with three successive numbers shows one continuous history |
| BR-ACC-4 | Double entry with typed economic events. Each movement has one economic type that decides how it counts: consumption, income (by source), interest, fees, refunds, transfers, card repayments, loan principal and interest, investment purchases, redemptions, income and results, FX conversion, opening balance, corrections. A household-internal transfer, card repayment, loan principal or investment purchase is **never** counted as consumption or income | §8 S-01 |
| BR-ACC-5 | **One economic event, many sources.** The two sides of a transfer between household accounts, a card payment seen on both the bank and card statements, a card-funded e-wallet payment, and a receipt matched to a statement line are one event. Each side may arrive in any order; until both are seen the open side sits as an "in transit" item and is matched automatically when the other side arrives | §8 S-01, S-03; no transfer counted twice |
| BR-ACC-6 | **Unresolved funds (settled requirement, Owner 2026-12-11):** an internal clearing account for money whose source or destination is not yet known, separate from cards and real accounts, per currency, both incoming and outgoing. Each item keeps its source line and evidence, an open/partly/fully resolved status and age. Resolution reclassifies it to the real account, income, expense or transfer without double counting. Reports show unresolved amounts separately and say what they limit. Label and presentation **[Q9]** | §8 S-04 |
| BR-ACC-7 | Native currency kept on every movement; unlike currencies are never summed silently; reports in a reporting currency (default CAD). Actual conversions use the rates on the source documents (authoritative); valuations use a published daily reference rate (default Bank of Canada), each figure labelled with its rate basis; the Owner may override a rate for a report with the original rate and reason kept | §8 S-05 |
| BR-ACC-8 | Opening balance per account and currency from the first statement entered; statement gaps, overlaps and continuity breaks are detected and listed, never hidden. A statement or Owner-reported balance is an **observation**, never a journal entry: a difference with the ledger is an exception, never an automatic balancing entry; a missing opening balance shows "cannot reconcile", never zero; conflicting observations are kept and flagged | Gap scenario reported with dates; difference scenario creates an exception, not an entry |
| BR-ACC-9 | Categories: a predefined two-level list for household spending and income; the Owner can add or rename; AI proposes categories; correcting a category is one action and keeps the original | Category change visible in history |

### 3.3 Data intake (BR-IN)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-IN-1 | **Sources:** statements (bank, card, investment, loan) and structured exports (CSV, XLSX, OFX/QFX, e-wallet and payment-provider exports) in the Owner's intake area on Drive; banking mail (BR-IN-6); photos, voice or text given to the AI host for single entries; manual entry on the phone. No bank connectivity, login or scraping | Each source type ends in the same draft/confirm path |
| BR-IN-2 | **One intake workflow ("Balnexa-intake")** for one statement, a folder, or a bulk history batch selected by year, institution, holder, or a combination. It inventories the files, groups them by holder → account → currency, orders them by period per account across batch boundaries, finds duplicates (same file from Drive and mail, repeated uploads), gaps and overlaps, and proposes new accounts | §8 S-08 (multi-year, two banks, two currencies) |
| BR-IN-3 | **Resumable batches:** progress is saved per file; a stopped or failed batch resumes without duplicating anything; repeating a batch changes nothing | Interrupt mid-batch and resume: final ledger equals a clean one-pass run |
| BR-IN-4 | Transfers across accounts and years are linked automatically when both sides are present; a side whose partner is outside Balnexa or not yet loaded stays as an explicit open item (in transit or unresolved funds), never as invented income or expense | §8 S-08 |
| BR-IN-5 | **Manual and statement overlap:** a manual entry (receipt, cash note, phone entry) made before a statement arrives is matched to the statement line when it arrives; the statement amount and date are authoritative, the manual detail (category, note, photo) is kept; nothing is counted twice | §8 S-06 |
| BR-IN-6 | **Banking mail:** read the Owner's Gmail and Hotmail/Outlook mail only in the folders/labels named exactly `@Banking` and `@Banking International`, through the AI host's existing mail connectors. Classify each message (statement attachment, transaction notice, other); route attachments into BR-IN-2 with their mail reference; detect duplicates across mail, Drive and repeated runs; record unsupported or password-protected attachments as exceptions. Never send, move or delete mail and never read other folders. Use of notices **[Q14]** | §8 S-09; a connector that cannot reach a mailbox is reported as a limitation, not hidden |
| BR-IN-7 | **Single entries on the phone:** expense, income, transfer and unresolved-funds entry in a few taps with pickers, recent choices and defaults; works offline (BR-PWA-3) | Task timing in BR-PWA-5 |
| BR-IN-8 | Originals are never changed. The Owner's intake area is read-only for AI; processed copies and an index (file, source, hash, account, period, status) are kept by AI | Index lists every processed original |

### 3.4 AI operation, confirmation and maintenance (BR-AI)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-AI-1 | **Confirmation model [Q5]:** recommended — AI prepares a batch; the Owner sees one summary (counts, totals per account, opening/closing checks, exceptions) and confirms all clean items with one action; exceptions are resolved one by one. Every posting stays reversible by correction | A 12-statement batch with 2 exceptions needs 1 confirmation + 2 decisions |
| BR-AI-2 | **Runtime instructions:** one active file in the household Drive (`BALNEXA-RUNTIME-INSTRUCTIONS.md`), maintained by AI, with precedence over skills, a revision log (date, reason, issue reference) and temporary amendments with an end condition. It replaces the entry-file versions and R0 generations. What AI may change alone and what needs the Owner **[Q8]** | Update, temporary amendment, rollback and conflict tests on both AI hosts |
| BR-AI-3 | **Issue-Log:** one log of problems found in use (reproduction, impact, evidence, proposed fix, status, release and test reference). AI logs, deduplicates, triages, fixes, regression-tests and closes; the Owner is not a bookkeeper. Location **[Q1]** | Duplicate report merged; fixed issue linked to release and test |
| BR-AI-4 | **Dual AI:** Claude and ChatGPT can both operate Balnexa through one connector each; either can review the other's work. Review is optional, on request or for large batches and releases, never a precondition **[Q6]** | Review recorded when requested |
| BR-AI-5 | **AI maintains and upgrades:** AI develops, tests (full regression with synthetic data), upgrades the test instance and records evidence; the Owner is not asked to test small changes. Production upgrade authority **[Q18]** | Each release has a regression record and upgrade log |
| BR-AI-6 | AI never asks for or stores secrets, SINs or full account numbers; AI says "posted", "approved" or "reconciled" only when the system says so (TR rules kept) | Skill tests |

### 3.5 Reports (BR-RPT)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-RPT-1 | A catalog of 8–20 reports (settled range); final list chosen by the Owner from §5 **[Q10]** | Catalog implemented as queries + AI composition, not one screen per report |
| BR-RPT-2 | Common filters: as-of date or period; holder; institution; account; currency (native or reporting); category; with monthly and annual comparison where meaningful; drill-down from any total to its lines and source documents | Each report test uses at least three filters |
| BR-RPT-3 | Every report states completeness: statement coverage for the period, unresolved funds, estimated or stale values (prices, FX), excluded accounts | Partial-data scenario shows the flags |
| BR-RPT-4 | A saved report keeps its inputs, the ledger version, the result and the report version, so it can be shown again unchanged and compared with a later run; it is marked stale when a later correction changes its period | Re-display of a saved report equals the original; a backdated correction marks it stale |
| BR-RPT-5 | The phone shows a small set of live reports (net worth, balances, spending this month, cards due, unresolved funds); the full catalog is available on desktop and through the AI | PWA test |

### 3.6 Tax knowledge (BR-TAX)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-TAX-1 | **Annual banking and investment income for tax (settled):** per tax year and per taxpayer (person, or Joint split per the household rule **[Q11]**), institution, account and currency: interest, dividends, other investment income, foreign income, withholding; separated from principal, transfers, redemptions and unrelated receipts; original currency kept with the conversion basis | §8 S-10 |
| BR-TAX-2 | Reconcile the ledger figures with the tax slips issued by institutions; list gaps (slip without ledger income, income without slip) and differences | Missing-slip and duplicate-slip scenario |
| BR-TAX-3 | **Tax knowledge per year and person:** an index of tax documents (returns, assessments and reassessments, slips, receipts) linked to ledger records and originals; a versioned yearly knowledge file in Drive: facts (authoritative), missing items, estimates, superseded versions; carry-forward and contribution-room facts as stated by the tax authority's documents | Amended-return scenario keeps both versions |
| BR-TAX-4 | Categories may carry tax tags so that deductible or creditable spending can be summarized per year and person | Tagged spending appears in the yearly summary |
| BR-TAX-5 | **Guidance:** AI may suggest tax-saving or financial arrangements only with cited evidence from the household's records and the official rules of the jurisdiction and year, verified at the time of use; each suggestion is labelled as guidance, lists assumptions and uncertainties, and flags when professional review is advisable. No filing, no hard-coded tax rules. Scope (jurisdictions, years, persons) **[Q11, Q13]** | Suggestion without a citation is refused by the skill test |

### 3.7 Mobile-first PWA (BR-PWA)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-PWA-1 | Designed for the phone first, then adapted to tablet and desktop. Restrained European-inspired dark palette (navy, charcoal, forest tones; warm neutral type; few accents), readable amounts, touch-sized controls, no horizontal scrolling, controls not hidden by the keyboard | Screenshots at representative phone sizes; accessibility contrast check |
| BR-PWA-2 | Daily tasks without free text where possible: pickers, recent choices, defaults, phone date and number inputs; concise labels, details on demand; no JSON or long generic forms in daily use | Before/after step and typing counts (BR-PWA-5) |
| BR-PWA-3 | **Offline (settled requirement; scope [Q15]):** recommended — offline viewing of the last synchronized accounts, transactions and live reports with "last synced" shown; offline creation and editing of manual entries and unresolved-funds notes, stored durably, sent on reconnect with no duplicate effect, conflicts shown not overwritten; confirmations and corrections of posted items only online | Airplane-mode tests: create, close, reopen, reconnect, retry, conflict |
| BR-PWA-4 | Core screens: Home (net worth, alerts), Accounts, Activity (search, filters), Review (batch confirmation, exceptions, unresolved funds), Reports, plus quick entry; account and transaction detail concise; bilingual | Touch flows: account pick, expense/income/transfer, unresolved entry, correction, offline entry, batch review, report filter |
| BR-PWA-5 | Measured usability: each daily task has a step and typing count before and after the redesign; targets set in the design phase | Measurements recorded |

### 3.8 Backups (BR-BKP)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-BKP-1 | Encrypted, restorable backups to the household's Google Drive on daily, weekly, monthly and yearly schedules, in the household's time zone, with retention counts **[Q16]** | Schedule runs observed over consecutive days |
| BR-BKP-2 | Backups run with every Owner device and AI conversation closed, by a mature scheduler using platform facilities **[Q16]** | A run while no session is open |
| BR-BKP-3 | Content: the database, configuration needed to rebuild the instance, the runtime instructions, skills, the document index and the tax knowledge files. Originals stay in Drive; the index records their hashes so their presence can be checked **[Q16]** | Restore drill rebuilds a working instance and reconciles balances |
| BR-BKP-4 | Status visible to the Owner (last good backup per schedule, missed or failed runs); a failed run is retried and reported; the last good points are never deleted by rotation | Simulated failure is reported |
| BR-BKP-5 | A restore drill runs regularly and proves restore plus reconciliation, not just upload | Drill record per month |

### 3.9 Clean start and go-live (BR-RST)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-RST-1 | Before go-live, production starts from a clean business-data state; the Owner then places the source files again and runs the new intake from the beginning. Scope of clearing and archiving **[Q17]** | Dry run on the test instance: zero old business rows and import markers; reference data and tools work |
| BR-RST-2 | The old production data is archived (one final encrypted backup) before the reset; source originals, code, migrations, seed data, approved requirements and skills are kept | Archive listed in the runbook record |
| BR-RST-3 | The real reset, any deletion, a production deployment of V2.0 and the start of real-data intake are separate Owner-authorized actions | Owner confirmation recorded for each |

### 3.10 Operations and releases (BR-OPS)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-OPS-1 | The Owner acts only on product decisions, consequential actions (deletion, reset, production changes, cost) and supplying source files. Everything else is AI work. When the Owner must act, AI gives complete step-by-step instructions checked against the current product screens | Count of Owner actions per release |
| BR-OPS-2 | Go-live is defined as: V2.0 accepted on synthetic data, clean start done, first real intake confirmed. Until then the current production instance stays frozen (no new data) | Recorded go-live date |
| BR-OPS-3 | Releases named `V<major>.<minor>-R<nn>`; every release has a CHANGELOG entry, a tag, a regression record and an upgrade log | Tags exist for every deployed release |
| BR-OPS-4 | Upgrades never edit applied migration history; a clean installer exists for new instances and for the clean start | Fresh install test |
| BR-OPS-5 | Costs stay within free tiers and existing subscriptions unless the Owner approves a specific paid item | No new paid service without approval |

---

## 4. Conceptual data model and relationships (business level)

Logical design follows after confirmation; this section fixes the relationships the business needs.

```
Household 1──* Person ──* Holding *── 1 Account 1──* Account-currency 1──* Balance (as of)
   │                (person or Joint, share)        │                         │
   │                                                │1                        │1
   │                                         Institution                      *
   │                                                                Statement 1──* Statement line
   │                                                                                 │ *
   │                                                                                 ▼ 1
   │                                        Economic event 1──* Journal lines (double entry)
   │                                              │  type, category, holder, tax tag
   │                                              ├──* Source links (statement line, mail, receipt, manual entry)
   │                                              └──0..1 In-transit / unresolved-funds item
   ├──* Investment position (account, security, lots optional) ──* Valuation (date, price source)
   ├──* Loan (terms) ──* Payment split (principal, interest)
   ├──* Tax year ──* Taxpayer (person) ──* Tax document (return, assessment, slip, receipt) ──* links to events and originals
   ├──* Document (original in Drive: hash, source, mail reference) ──* Source links
   └──* Report run (report id, version, inputs, ledger version, result)
```

| Relationship | Cardinality | Authoritative source | Inferred (by AI, correctable) | Effect of a correction |
|---|---|---|---|---|
| Person ↔ Account (holding) | many-to-many with share | Owner statement or statement header | proposed from statement name | Tax income per person recomputed for affected years |
| Account ↔ Institution | many-to-one | statement | proposed | none on balances |
| Account ↔ reference (last 4) | one-to-many over time (reissues) | statement | — | history stays continuous |
| Statement line ↔ Economic event | many-to-one (both sides of a transfer, card payment seen twice) | statement amounts and dates | the match | rematch: no amount changes, no double counting |
| Manual entry ↔ Statement line | zero/one-to-one | statement amount/date | the match | manual detail kept |
| Event ↔ Category / tax tag | many-to-one | Owner when set | AI proposal | reports recomputed from the ledger version |
| Event ↔ Unresolved-funds item | zero/one-to-one | source line | — | resolution creates a reclassification, original kept |
| Tax document ↔ Taxpayer, year | many-to-one | the document | — | yearly knowledge new version |
| Report run ↔ ledger version | many-to-one | stored result | — | a later run is a new run; old one stays |

---

## 5. Report catalog proposal (for the Owner's selection, [Q10])

Mapping basis: `bnx.report_definition` (migration 9013) for the current families and the Requirements Book V1.2 §7.1 for the 34 legacy codes. "Rec." = recommended in the first catalog. Legacy codes not carried as reports: R10 budget (→ RP-19, optional), R26 investment allocation and concentration (→ a view of RP-10), R29 member activity and R32 journal changes and approvals (→ the correction history of RP-04 and RP-18; there is one operator), R34 cross-project correlation (removed with SR-32).

| Id | Report | Purpose (household decision) | Data and calculation | Main filters | Covers (current / legacy) | Rec. |
|---|---|---|---|---|---|---|
| RP-01 | Net worth / balance sheet | What we own and owe now | assets − liabilities per account-currency, converted; unresolved funds shown apart | as-of, holder, currency | F5, F1 / R01, R03, R04, R16, R27, R33 | yes |
| RP-02 | Net worth trend | Are we getting richer? | RP-01 at month ends; change by cause (income, spending, market, FX) | period, holder | — / R02 | yes |
| RP-03 | Account balances | Where is the money | ledger vs latest statement balance per account | as-of, institution, holder, currency | F1 / R03, R11 | yes |
| RP-04 | Transactions | Find and check movements | ledger lines with source links | period, account, category, amount, text | F2 / R12, R18 | yes |
| RP-05 | Income and expense | Did we live within our means | income and spending by month with month/year comparison | period, holder, category | F3 / R05, R06, R07 | yes |
| RP-06 | Income by source | Where income comes from | income by type (salary, interest, dividends, pension, rental, other) | period, holder | F3 / R08 | yes |
| RP-07 | Spending by category | Where the money goes | two-level categories, top payees, trend | period, holder, category | F3 / R05–R07 | yes |
| RP-08 | Cash flow | Operating vs investing vs financing | cash basis movements on liquid accounts | period, currency | R09 / R09 | yes |
| RP-09 | Credit cards | Balances, payments, interest and fees, due dates; optional annual-fee condition tracking | statement balances, minimum and due dates when on statements; fee conditions only where the issuer's terms are recorded | as-of, card | F6 / R17, R19, R20, R21 | yes (fee tracking [Q10]) |
| RP-10 | Investment holdings | What we hold | positions and market values from statements; book value; allocation by account, currency and product type | as-of, account, holder, currency | F4 / R22, R23, R26 | yes |
| RP-11 | Investment performance | How investments did | contributions, withdrawals, income, realized and unrealized result, simple return per period (method [Q12]) | period, account, holder | F4 / R24, R25 | yes |
| RP-12 | Loans and mortgages | What we owe or are owed, and what interest costs | balance, principal vs interest paid; loans between household members shown per person and eliminated in household totals; unknown terms shown as unverified, never as zero interest | as-of, loan, holder | R28 / R28 | if loans exist [Q12] |
| RP-13 | Currency position | Exposure to each currency, FX effects | balances by native currency, converted value, FX gains/losses | as-of | F1, F5 / R33 | yes |
| RP-14 | Statement coverage and reconciliation | Is the record complete and correct | coverage per account, gaps, overlaps, ledger vs statement differences, open exceptions | period, account | F7 / R13, R14, R15 | yes |
| RP-15 | Unresolved funds | What money is not yet explained | open items, age, partial resolution, effect on reports | as-of, currency | new | yes (settled) |
| RP-16 | Annual banking and investment income for tax | What to declare | BR-TAX-1/2 per taxpayer and year, with slip reconciliation | tax year, taxpayer, institution | new | yes (settled) |
| RP-17 | Annual tax summary | One page per person and year | income by type, tagged deductions/credits, carry-forwards from tax documents | tax year, taxpayer | new | yes |
| RP-18 | Review and evidence trace | What needs attention and where a figure came from | review queue, evidence chain from document to report | — | R30, R31 / R30, R31 | yes |
| RP-19 | Budget vs actual | Optional planning | category budgets per month | period | — (budget effects exist in the type rules) | no [Q10] |

Comparison (month over month, year over year) is a view of RP-02, RP-05, RP-06, RP-07 and RP-11, not a separate report.

---

## 6. Crosswalk of previous requirements

### 6.1 Briefing R-1 … R-17 (`docs/s4/S4_Project_Briefing_2026-12-11.md` §2.2)

| Old | Disposition | New place / reason |
|---|---|---|
| R-1 AI-first | KEEP | BR-0.2 |
| R-2 functions as skills | KEEP | BR-0.2, BR-AI |
| R-3 B1–B4, C-04 | CHANGE | B1 → BR-GEN-4; B2 → BR-ACC/BR-GEN-5; B3/C-04 → BR-AI-1 batch confirmation [Q5]; B4 → BR-RPT-4 |
| R-4 dual AI, one connector per host | CHANGE | BR-AI-4: review optional [Q6] |
| R-5 PWA scope | CHANGE | BR-PWA: mobile-first, offline, batch review |
| R-6 Drive data folder | KEEP, extend | BR-IN-8; mail attachments area [Q14] |
| R-7 skills in three copies | CHANGE | AI publishes after tests under BR-AI-2 delegation [Q8]; copies kept only where a host needs them |
| R-8 SIN, last-4 | KEEP | BR-0.6, BR-ACC-2 |
| R-9 no double counting | KEEP, extend | BR-ACC-5, BR-IN-5 |
| R-10 history entry | CHANGE | BR-IN-2/3/4: bulk, resumable, order-independent |
| R-11 categories | KEEP, extend | BR-ACC-9, BR-TAX-4 |
| R-12 backups by AI | CHANGE | BR-BKP: scheduled without sessions [Q16] |
| R-13 public issues, central releases | CHANGE | BR-AI-3, BR-OPS-3 [Q1] |
| R-14 R0 | MERGE | into BR-AI-2 runtime instructions |
| R-15 PR review by Codex | CHANGE | BR-AI-4/5: review on request and for releases [Q6] |
| R-16 Apache-2.0 | KEEP | unchanged (not a business requirement) |
| R-17 data entry paused | KEEP until go-live | BR-OPS-2, BR-RST |

### 6.1A Owner requirement books, by area

| Area (ids) | Disposition | New place / reason |
|---|---|---|
| Product and fixed decisions OR-P-01…10 | KEEP except OR-P-03 hosting (CHANGE: as built, SR-35), OR-P-06 "AI manual only" (CHANGE: scheduled backups and optional scheduled mail reading [Q14, Q16]), OR-P-09 (CHANGE: real data after go-live, BR-OPS-2) | BR-0 |
| Members and authorization OR-M-01…05 | REMOVE (one operator) | BR-0.3 [Q2] |
| Accounts and identity OR-A-01…06, OR-A-14 | KEEP hierarchy, multi-currency, card replacement, joint holding; CHANGE identity rule to last four (settled) | BR-ACC-1…3, SR-29 |
| Institution registry OR-A-10…13, OR-U-08 | SIMPLIFY | SR-36 |
| Bookkeeping OR-B-01…05 | KEEP | BR-ACC-4, BR-ACC-8, BR-GEN-5 |
| Inputs OR-I-01…06, OR-I-11, OR-I-13 | KEEP (one intake path; wallets; structured exports; voice/image via AI host) | BR-IN-1…8 |
| Mail OR-I-10, OR-I-12, OR-H-01…06, OR-EML-01…07 | REPLACE | BR-IN-6 [Q14] |
| Interfaces OR-U-01…07 | CHANGE: mobile-first PWA for daily tasks; Dynamic UI cards optional where a host supports them; calendar view kept; budget optional | BR-PWA, RP-19 |
| Inter-project handoff OR-X-01…05 (C-05), federation OR-FED-01 | REMOVE | SR-32 [Q4] |
| Reports OR-R-01…10 | KEEP principles (deterministic figures, no silent currency sums, snapshots, investment and FX rules); CHANGE catalog | BR-RPT, §5 [Q10] |
| Intra-household loans OR-L-01…06 | KEEP rules, depth to decide | RP-12 [Q12] |
| Integrity OR-S-01…07, OR-S-10, OR-S-11 | KEEP as outcomes (technical design follows) | BR-GEN-4/5, BR-AI-1 |
| Background work and evidence copies OR-S-08, OR-S-09 | CHANGE | BR-BKP [Q16], SR-35 |
| Acceptance OR-T-01…05 | REPLACE with V2.0 scenarios | §8 |
| Instance and maintenance OR-N-01…04 | KEEP one codebase, incremental upgrades, no ledger reinitialization on upgrade; REMOVE the multi-instance configuration contract | BR-0.4, BR-OPS-4, SR-32 |
| Naming, licence OR-NAM-01…05 | KEEP | unchanged |
| Module flags OR-FLG-01…07 | REMOVE | SR-33 [Q4] |
| Document lifecycle OR-DOC-01…09 | SIMPLIFY | SR-42 |
| Tax module OR-CRA-01…06 | CHANGE: keep tax-document history and slip reconciliation; drop filled official forms and the preparation state machine | BR-TAX, SR-41 [Q13] |
| Installer OR-INS-01 | SIMPLIFY: a documented installer for a new household instance and for the clean start | BR-OPS-4 |
| Dual AI host OR-AIH-01…07 | KEEP equivalence of results across hosts; host qualification gates removed | BR-AI-4 |

### 6.2 Capabilities in the current code without a V2.0 requirement (candidates to retire or simplify in the design phase)

Multi-member roles, invitations and per-account grants; per-account-currency AI consent subsets **[Q4]**; module flags; institution registry verification workflow (brand, issuer, discovery candidates); dual-copy gate and cloud-usage meter; Executor Cloud Run jobs, GCS/R2 stores and presigned uploads; document renditions and onboarding jobs; handoff screens; notifications; the Draft-04 34 report surfaces; old CRA/tax screens; Executor-based mail sources and routes; separate reviewer connection mechanics. Retirement follows a forward migration or the clean installer; no applied migration is edited.

### 6.3 Capabilities kept and reused

Double-entry ledger with economic types and their counting rules (`9008`), statement drafts and checks (`9043`–`9052`), clearing items (`0003`), ownership events (`0002`, simplified to holders), loans and investment lots (`9012`, depth per [Q12]), FX quotes, report families F1–F7/R09/R28/R30/R31, append-only history and corrections, OAuth/MCP connection for AI hosts (platform-standard), Google sign-in for the PWA, backup format copy/1 and restore drill.

---

## 7. Closing the PR #85 briefing items

| Item | Resolution |
|---|---|
| Q-1 go-live | BR-OPS-2: no go-live until V2.0 clean start; production frozen meanwhile |
| Q-2 "project complete" | BR-OPS-2 acceptance criteria |
| Q-3 untested filing and batch approval | replaced by V2.0 acceptance (§8) |
| Q-4 unattended backups | BR-BKP [Q16] |
| Q-5 instance health | technical check by AI before the design phase |
| Q-6 Codex review policy | BR-AI-4/5 [Q6] |
| Q-7 private requirement books | Read and crosswalked (§6.1A, §9); V2.0 replaces them [Q3] |
| Q-8 release tags | BR-OPS-3; AI creates them |
| Q-9 DRAFT confirmations | this baseline is confirmed as one document; earlier drafts become history |
| Q-10 skill copies | BR-AI-2 |
| Q-11 AI connections | technical check by AI |
| Q-12 Neon limits | technical check by AI; cost rule BR-OPS-5 |
| I-1 … I-8 | documentation update after confirmation (BR-GEN-1) |
| I-9 repository visibility | [Q1] |

---

## 8. Business acceptance scenarios (synthetic data; expected results asserted independently of any AI text)

| Id | Scenario | Expected result |
|---|---|---|
| S-01 | Bank A opens at CAD 1,000; bank B and a card open at 0. Card purchase CAD 100; card repayment CAD 100 from A; transfer CAD 200 A → B. Each side also appears on its statement | Bank cash total CAD 900; card debt 0; net worth CAD 900; consumption CAD 100; one event per real movement; no duplicate transfer; report totals reconcile |
| S-02 | S-01 with a CAD 2.50 fee on the transfer and a CAD 20 refund on the card | Consumption 80 + fee 2.50 expense; transfer not counted |
| S-03 | B's statement (incoming side) is loaded before A's | In-transit item until A arrives; final result equal to S-01 |
| S-04 | Unknown outgoing CAD 300 and unknown incoming USD 50; later the 300 is found to be a transfer to a household account (partly, 200) and an expense (100); the USD item stays open at year end | Unresolved balances by currency correct at each step; no double counting; year-end report shows the open USD item and its limitation |
| S-05 | USD account; FX conversion with the bank's rate and fee; valuation at a reference rate | Native amounts kept; conversion uses the statement rate; valuation labelled with its rate source |
| S-06 | Receipt entered on the phone offline, later the card statement arrives | One event; statement amount and date; receipt category and photo kept |
| S-07 | Two accounts at different institutions with the same last four; a statement for an account not yet registered | Correct matches by institution and currency; the new account is proposed, not merged |
| S-08 | Three years, two banks, two currencies, cross-bank transfers, one duplicate file from mail and Drive, failure halfway, repeat, resume | Final journals and reports equal a clean one-pass run |
| S-09 | Mail: same attachment in Gmail and Drive; a non-statement notice; a password-protected attachment; a message outside the two folders | One intake; notice handled per [Q14]; exception for the protected file; the outside message not read |
| S-10 | Two taxpayers, a joint account, interest and dividends in two currencies, a duplicate slip, a missing slip, an amended return | Income per taxpayer and year correct; slip gaps listed; both return versions kept |
| S-11 | Backup schedule over simulated days with one failed run; restore drill | Retention counts kept; failure reported; restored instance reconciles |
| S-12 | Clean-start dry run on the test instance | Zero old business rows; reference data present; first new intake works |

---

## 9. Sources and gaps at this review

| Source | Status | Impact |
|---|---|---|
| Owner Requirements Book V1.2, Amendments 02 and 03, Requirements Delta 2026-11-03, Decision Register Addendum 2026-11-05 | Read on 2026-12-12 from the Owner's private source package (hashes checked against the recorded manifests). Not copied into the repository (OD-PRIV-1) | Crosswalked by area in §6.1A and by finding in §2 |
| S4 Unified Architecture V1.2 | Available; not reviewed clause by clause, because architecture is out of scope until this baseline is confirmed | Reviewed in the design phase |
| Private Issue-Log rows | Not read in this review (Drive sheet) | Issue themes taken from CHANGELOG and handoffs |
