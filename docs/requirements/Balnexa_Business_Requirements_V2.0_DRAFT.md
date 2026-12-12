# Balnexa — Business Requirements V2.0 — Draft-05

**Final requirements handoff for PR #85, 2026-12-12.** Draft-05 incorporates the final Owner decisions on original documents and database backups. These take precedence over conflicting historical text, including Q16 retention and the earlier candidate patch. Document review ends with delivery. Implementation requires separate authorization. This document grants no production or real-data access.

| Field | Value |
|---|---|
| Purpose | One versioned Business Requirements baseline, written from household use cases, replacing the scattered requirement record |
| Governing direction, in order | Draft-05 final amendments first, then (0) the Owner instruction of 2026-12-12 (binding: support Chinese banks and their records, no operation from within China; Claude implements and executes automated acceptance and regression tests, ChatGPT independently reviews and verifies them, the Owner performs no routine technical or acceptance testing; GitHub Actions primarily serves development, CI, regression testing and software maintenance, its use for scheduled backups or restore drills is an optional technical decision, and unnecessary operational dependencies are avoided; all previously confirmed decisions preserved) and the latest Owner corrections recorded in review comment 7644073871 §1; (1) Owner Decision Response V2.0 (answers to Q1–Q18, with the Owner's corrections to Q2 and Q4 and the international and CRA scope, later narrowed by correction F02: Chinese institutions and records are supported; operating from inside China is not a requirement); (2) Owner comments on PR #85: 7642830959 (latest clarifications) and 7642607990 (full re-review assignment); (3) the settled Owner decisions those comments list. Earlier decisions that conflict are superseded |
| Code basis reviewed | `main` `a79e7a9` (V1.0-R24, schema 9060) |
| Owner requirement sources | In the repository since 2026-12-12 at the Owner's instruction: `docs/requirements/sources/` (Requirements Book V1.2, Amendment 02 V1.0, Amendment 03 V1.0, Unified Architecture V1.2, with SHA-256). Also reviewed but still outside the repository: Owner Requirements Delta 2026-11-03 V1.0 and Owner Decision Register Addendum 2026-11-05 (Design Inputs B). Plus the Owner-decision files in `docs/s4/` and the private development record |
| Next stage | Implement and verify against this reference after separate engineering authorization. Preserve existing controls and all production gates |
| Privacy | Generic. No household names, member identities, grants, account identifiers, shares, tax years or balances. Those are private instance configuration |

**How to read.** §1 states purpose, users and boundaries. §2 is the self-review record with the Owner's dispositions. §3 is the revised requirement set. §4 is the conceptual data model. §5 is the approved report catalog. §6 is the crosswalk and the Q4 capability inventory; the clause-by-clause crosswalk is in `Balnexa_BR_V2.0_Clause_Crosswalk.md`. §7 closes the PR #85 briefing items. §8 states how acceptance is proven and lists the scenarios with worked expected results. §9 lists what must be verified and what still needs a decision. §10 maps the review findings to their changes; the full per-finding resolution, with evidence, acceptance criteria and limitations, is `Balnexa_BR_V2.0_Finding_Resolution_Matrix.md`. Every Owner decision is cited as "Qn"; technical choices are marked as such and are not Owner decisions.

**Implementation states used in this document** (Decision Response §4 item 2): **OPERATIONAL** (deployed and in use), **DEVELOPED** (in code with tests, not necessarily deployed or used), **PARTIAL** (some parts in code), **SCHEMA-ONLY** (tables or functions, no workflow), **NOT IMPLEMENTED** (requirement or design only), **RETIRED** (removed by a forward migration). KEEP in this document means the capability stays a requirement; it does not claim it is implemented or operational. States in §6.3 are the author's static reading of the code, not verified runtime status.

---

## 1. Purpose, users and boundaries

**BR-0.1 Purpose.** Balnexa keeps a household's complete, correct financial record — every account, every movement, every balance, from the earliest statement the household has — and turns it into answers the household uses: what we own and owe, where the money went, how investments did, what income must be declared for tax, and what is still unexplained.

**BR-0.2 How it runs.** AI-first. The household's AI host (Claude or ChatGPT) reads source documents and mail, proposes entries, explains results and writes reports, following written skills and runtime instructions. The database holds the record and enforces accounting rules. Programs exist for storage, deterministic calculation, validation, authorization and the posting path (OD-AI-1/2 unchanged).

**BR-0.3 People and roles (Q2).** The **Owner** is the principal operator. **Household members** may sign in to the PWA with supported platform authentication and query information within their explicit grants. Signing in never implies permission to post, approve, change or administer data; those need explicit grants. Four concepts stay distinct: **member** (a person who can sign in), **holder** (named on the account), **beneficial owner** (who actually owns the asset) and **taxpayer** (to whom income is attributed). Existing member, invitation, role and account-grant capabilities are kept (Q4 item 5).

**BR-0.4 Instances (Q1, Q4 items 2 and 4).** One independent instance per household: its own database, Drive data folder, Gateway, configuration, credentials, backups and instance identity. The code is generic and reusable. There is no centrally hosted multi-household ledger. The instance configuration contract (AI-ENTRY), instance binding checks, isolation invariants and deployment modes are kept; an authorized read-only cross-instance view (federation) is kept as a requirement and never becomes a shared ledger.

**BR-0.5 International edition (Decision Response §1, Q4 item 3; latest Owner correction F02).** Balnexa supports financial institutions and records outside Canada, including Chinese (mainland) and Hong Kong institutions: Chinese-language interface, CN and HK kept distinct, CNY and other currencies, Chinese bank statement formats and jurisdiction metadata. Jurisdiction, native currency, institution formats and tax rules are explicit data and configuration. The module flags `Canada`, `International` and `CRA` are kept; CRA functionality is configurable per instance. **Operating Balnexa from inside mainland China is not a requirement**: there is no regional access qualification, China hosting, network workaround or regional deployment.

**BR-0.6 Technology and security stance (settled, Owner 2026-12-11).** Production is cloud-only: it never depends on an Owner device being on (an offline PWA cache on a phone is a client copy, not production hosting). Mature, supported products only. Authentication comes from the platforms (Google sign-in for the PWA; OAuth for AI hosts). Balnexa builds no standalone security product and no enterprise governance system; it reuses the existing member, grant, consent and instance-binding mechanisms and keeps their administration proportionate to a household. No new paid product without the Owner's approval; the infrastructure objective stays about US$1 per month (not a hard cap).

**BR-0.7 Privacy.** Preserve complete authorized originals under BR-IN-8. Limit AI processing to explicitly consented documents and purposes. Exclude full account and card numbers, residential addresses, phone numbers, SINs and other government identifiers and unnecessary sensitive fields from extracted records, free text and derived indexes. Enforce least privilege, minimization and output masking across database, API, MCP, PWA and reports. Redact external disclosures, diagnostics and restricted reports as needed. Use only synthetic material outside production. Keep household configuration private.

**BR-0.8 Non-goals.** Tax filing and new official-form filling; payments or money movement; bank feeds, bank login or scraping; a shared multi-household ledger; a standalone security product; a bespoke screen per report; a professional trading platform; a budget center (deferred, Q10).

**BR-0.9 Hosting.** Preserve Architecture C with independently deployed household instances and H-A as primary hosting architecture. The explicit Drive choices in BR-IN-8 and BR-BKP supersede conflicting destination assumptions only. Distinguish the deployed Workers, Neon and Drive paths from planned or local components in §6.3. No new service is authorized.

---

## 2. Self-review of the previous requirements

This section is the self-review record of 2026-12-11. The right-hand column now shows the disposition after the Owner Decision Response V2.0 (`Balnexa_Owner_Decision_Response_V2.0_2026-12-11.md`); where the Owner overruled a proposal, it says so. Sources reviewed: the repository at `a79e7a9` (Owner-decision files, implementation notes, migrations, skills, PWA menu, CHANGELOG), the private development record of 2026-11-12 … 2026-12-04 (compendium, roadmap, acceptance report, handoffs) and the two PR #85 reports. Type: **D** deficiency, **C** contradiction, **M** missing requirement, **U** unnecessary function, **W** wrong business assumption.

| Id | Type | Finding | Evidence | Change in V2.0 |
|---|---|---|---|---|
| SR-01 | D | There was no single requirement document. Requirements were spread over the Requirements Book, two amendments, the Requirements Delta, a decision addendum, ten Owner-decision files, about forty implementation notes, R0 and chat, with an authority order between them that a reader had to resolve clause by clause | `docs/s4/OWNER_DECISIONS_*`; OD-PRIV-1; §9 | This file becomes the only baseline; earlier sources become history (Q3 decided) |
| SR-02 | D | Requirements were written as mechanisms (tiers T0–T3, scopes, consent subsets, gates G0–G2/M0/O-8, evidence grades) instead of household use cases with acceptance criteria. Much effort went into proving mechanisms; household outcomes (correct net worth, spending, tax income) had few end-to-end tests | `0106_command_core.sql` tier policy; `RELEASE_READINESS.md`; acceptance report 2026-11-25 | §3 states use cases and objective acceptance; §8 business scenarios |
| SR-03 | W | Assumed several system users (roles owner/admin/member/viewer, invitations, per-account grants, sessions per member). In practice one person operates Balnexa | `bnx.member.role`; `menu.json` item 1 (invite member, set grant) | **Owner decision Q2 (modified):** the Owner is the principal operator; household members sign in for read-only queries within explicit grants; membership, holdership, ownership and taxpayer identity stay distinct (BR-MEM) |
| SR-04 | U | Enterprise-style controls added steps without household benefit: per-account-currency AI consent subsets, scope combinations, module flags, institution registry verification with brand/issuer events, dual-copy gate, cloud-usage meter, three implementations of the SIN detector, AI-host qualification gates | `9006`, `9007`, `9009`, `9016`, `0109`, `spec/sin-detector/` | **Owner decision Q4:** consent subsets and module flags are KEPT (items 3, 6); registry verification SIMPLIFIED (item 7); dual-copy gate and cloud-usage meter reviewed individually (item 8, §6.2). Simplification now means simpler daily operation within the kept mechanisms, not removal |
| SR-05 | W | "Every AI draft is approved by a member in the PWA" (C-04) was applied draft by draft. With years of history (hundreds of statements) this makes the Owner the bottleneck; batch approval was added late and only for drafts with a reviewer PASS | `OWNER_DECISIONS_2026-11-24.md` G5; handoff 2026-12-03 (3 of 10 drafts submitted, then stopped) | Batch confirmation with exception review (Q5 decided) |
| SR-06 | W | A second AI reviewer was treated as a near-mandatory step (reviewer verdict needed for batch approval; separate reviewer connection, then combined) | 9055, 9057; `balnexa-review` | Review is optional and on demand (Q6 decided) |
| SR-07 | C | "Complete PWA usable without AI" (README, compendium) contradicts OD-AI-4 (PWA only for queries, entry, approval, reports) | `README.md`; design §2 | PWA scope per BR-PWA |
| SR-08 | D | The PWA works for a desktop with a keyboard but not on a phone: long text, generic forms, JSON input for corrections, reconciliation and key registration | private work plan 2026-11-22 "How-to notes" (menu 3 → JSON); Owner assessment 2026-12-11 | Mobile-first redesign is a requirement (BR-PWA) |
| SR-09 | M | No real offline operation (shell only) | `apps/pwa/NOT_IMPLEMENTED.md`; CORE-9 notes | Offline entry and cached data (BR-PWA-3) (Q15 decided) |
| SR-10 | D | Cross-account transfers forced statement order: the second side of a transfer could only reference a posted first side, so history had to be entered in rounds, oldest first, with the Owner approving between rounds | ISS-20261204-037; `balnexa-history` 0.5.0 "transfers in rounds" | Order-independent matching via "in transit" items (BR-ACC-5, BR-IN-4) |
| SR-11 | M | No requirement for funds whose source or destination is unknown. The ledger already has clearing items (`transfer_to_clearing`, `clearing_resolution`), but no workflow, screen or report used them; ISS-038 was solved by creating accounts or classifying | `0003_ledger.sql` `clearing_item`; ISS-038 | Unresolved-funds (clearing) account is required (BR-ACC-6); presentation (Q9 decided) |
| SR-12 | D | Reports: seven families plus R09/R28/R30/R31 cover the core, but there are no trends, comparisons, income by source, tax income, unresolved funds, or useful filters by holder; only R-BAL is replayable from a stored snapshot | `9013`; `balnexa-reports` 0.1.1 | 8–20 report catalog (§5) (Q10 decided); saved results kept (BR-RPT-4) |
| SR-13 | C | The same names R01…R34 mean report codes (Draft-04 catalog, `report_definition.crosswalk`) and release names (V1.0-R01…R24) | `9013` seed; `CHANGELOG.md` | Report ids become RP-01…; release names keep V1.0-Rnn |
| SR-14 | M | Holder and taxpayer are not used anywhere although the model has parties, legal/beneficial owners with shares and individual/joint/corporate scope. Tax income per person is impossible without them | `0002` `account_ownership_event`, `account_scope_event` | Holder, beneficial ownership and tax allocation recorded separately, with basis and evidence (BR-ACC-10, Q7 decided) |
| SR-15 | M | Annual tax knowledge and banking income for tax were not required | Owner 2026-12-11 | BR-TAX (Q11–Q13 decided) |
| SR-16 | M | Mail intake was designed for an Executor that was later withdrawn (mail sources, routes); no working requirement remains | `9010`, `9025`, `9028`; OD-AI-1 | BR-IN-6 through the AI host's mail connectors (Q14 decided) |
| SR-17 | D | Backups: designed and drilled, but they need an AI session plus key material staged from the Owner's PC; only manual backups ever ran; historical RET-01 superseded for database retention | `S4_9053_Implementation_Notes.md`; handoffs 2026-12-03/04 | Scheduled backups that run with every device off (BR-BKP) (Q16 as amended) |
| SR-18 | D | Runtime instructions changed through several Owner steps (new entry-file versions confirmed by renaming, skill publication by the Owner, R0 generations). Routine fixes waited on the Owner | `R0_and_Issue_Log_Design.md`; private handoff 2026-11-20 lessons | One AI-maintained runtime-instructions file with delegation rules (BR-AI-2) (Q8 decided) |
| SR-19 | C | Two issue logs (private Drive Issue-Log, public GitHub tracker) while the repository is now private | `Issue_and_Release_Process.md`; GitHub API 2026-12-11 | One Issue-Log: private GitHub Issues (BR-AI-3, Q1 decided) |
| SR-20 | C | Go-live is undefined: real data opened 2026-11-24, R19 proposed as go-live, yet "declare go-live" was still open on 2026-12-04; G1/G3 depended on it | PR #85 Q-1 | Go-live = clean start after V2.0 acceptance (BR-RST, BR-OPS-2) |
| SR-21 | W | Manual entries inside a statement period were held as duplicates (V-14). Correct for double counting, but a receipt or a cash note entered before the statement arrives should be matched to the statement line and keep its detail, not be refused | 9050 `HOLD:COVERED` | Match-and-enrich rule (BR-IN-5) |
| SR-22 | M | Investment treatment was not decided: lots and dispositions exist in the schema but no workflow fills them; performance and capital-gain needs were never stated | `9012` `investment_lot`; F4 | BR-INV (Q12 decided): cost basis and capital gains for taxable holdings, maturities and proceeds |
| SR-23 | M | Reporting currency and FX source were implicit | `fx_quote`; F1/F5 `reporting_currency` | BR-ACC-7 (default CAD, Bank of Canada daily rates for valuation) — default table in the questionnaire |
| SR-24 | U | Withdrawn or never-used scope still in code and docs: Executor Cloud Run jobs, GCS/R2 stores and presigned uploads, document renditions, onboarding jobs, handoff screens, Draft-04 34 report surfaces, notifications, old CRA/tax screens | `apps/executor/NOT_IMPLEMENTED.md`; `apps/pwa/NOT_IMPLEMENTED.md` | **Owner decision Q4 item 8:** review each capability individually; retire only with a traceable justification and after an equivalent control exists (§6.2) |
| SR-25 | D | Docs disagree with the code and with each other (README "not production-ready", stale release readiness, PWA "not deployed", skills README versions) | PR #85 I-1…I-9 | Updated together after V2.0 is confirmed (§7) |
| SR-26 | M | No defined clean start: the production database holds trial data entered under old rules | handoffs 2026-12-03/04 | BR-RST (Q17 decided) |
| SR-27 | D | Too many Owner actions per change: deploy tokens, key staging, skill publication, entry-file renames, connector re-authorization, step-by-step console instructions | handoffs 2026-11-19 … 12-04 | BR-OPS-1: Owner acts only on product decisions and consequential actions |
| SR-28 | M | Categories carry no tax meaning (medical, donations, childcare, tuition, union dues, etc.), so tax knowledge cannot be derived from the ledger | `9045` categories | Categories may carry tax tags (BR-TAX-4) |

**Findings from the Owner requirement books (Book V1.2, Amendments 02/03, Delta 2026-11-03).** These books were written before any code existed and before the AI-first decisions of 2026-11-16 … 11-18. Several of their premises no longer hold.

| Id | Type | Finding | Source ids | Change in V2.0 |
|---|---|---|---|---|
| SR-29 | C | Account identity by verified institution + verified holder + a protected fingerprint of the **full** account number, "never by last digits", conflicts with the Owner's settled rule of 2026-12-11 (institution + currency + last four characters). The fingerprint needs a persistent identifier outside the approved structured record | OR-A-02, OR-A-06, OR-A-14, OR-FIN-01 | Superseded by BR-ACC-2 (settled rule, confirmed again in the Owner Decision Response §4 item 3). The matching key is institution + currency + last four characters only; holder is not part of the key. When two accounts share all three, the match is an exception for review, never a guess (§8 S-07) |
| SR-30 | C | "Every PWA menu task works with all AI unavailable" and the AT-NOAI acceptance suite made the PWA a second complete product; it conflicts with AI-first (OD-AI-1/4) and produced the generic forms of SR-08 | OR-U-01, OR-U-02, OR-T-01, OR-CRA-06 last bullet, OR-EML-07 | Narrowed: the PWA's own daily tasks (view, quick entry, batch confirmation, reports on the phone) work without AI; intake, reconciliation and tax work are AI tasks (BR-PWA) |
| SR-31 | W | Several verified members with roles, per-account grants, private accounts hidden from other members, immediate revocation, taxpayer isolation even from the Owner, ten-member cap | OR-M-01…05, OR-CRA-03, OR-L-06 | **Overruled by Owner (Q2, Q4 item 5):** member sign-in, roles, invitations and grants are kept; used for read-only household queries (BR-MEM) |
| SR-32 | U | Inter-project handoff by generated prompt/JSON (C-05), read-only cross-instance federation, R34 cross-project correlation, deployment modes and the multi-instance AI-ENTRY 2.0 contract (nine sections, binding checks, isolation invariants) | OR-X-01…05, OR-FED-01, OR-FLG-03, OR-N-01…03, Amendment 03 §3–§5 | **Overruled by Owner (Q4 items 1, 2, 4):** handoff, R34 correlation, read-only federation, deployment modes and the AI-ENTRY instance contract are KEPT (BR-INST). The finding stands only as a warning: they must not add steps to daily household work |
| SR-33 | U | Three module flags (`Canada`, `International`, `CRA`) that gate data by country and switch the tax module on, validated on every operation | OR-FLG-04…07 | **Overruled by Owner (Q4 item 3):** the three module flags are KEPT and serve the international edition, support for Chinese and other non-Canadian institutions, and configurable CRA functionality (BR-INST-3) |
| SR-34 | C | Mail: first direct Gmail/Outlook connection with Outlook folder moves (Amendment 02), then a scheduled morning-brief process pushing handoffs (Amendment 03), then index-first consumption of another Owner project's master index (Delta). None was built; each conflicts with the Owner's 2026-12-11 rule (only the two `@Banking` folders, no moving) | OR-I-10, OR-I-12, OR-H-01…06, OR-EML-01…07 | Superseded by BR-IN-6 (Q14 decided) |
| SR-35 | C | Hosting and evidence assumed Cloudflare R2 for evidence, Cloud Run jobs for background work, an encrypted GCS backup vault and a dual-copy evidence state; the as-built system uses Drive for originals and backups and has no background executor | OR-P-03, OR-S-08, OR-S-09, OR-DOC-05 step 7 | Use unchanged Drive originals and content hashes. Preserve independent recovery and existing evidence controls per BR-0.9 and BR-BKP |
| SR-36 | U | A canonical institution registry with a fixed seed list, legal names, identifiers, effective-dated brands and acquisitions, and a verification workflow before an institution may be used | OR-A-10…13, OR-U-08, Amendment 02 §1–§3 | Simplified: AI proposes the institution from the first statement; the Owner confirms it in the batch review; brand and issuer history kept only as aliases. Bilingual display kept (BR-GEN-2) |
| SR-37 | M | Good rules in the books that the current requirement record lost: e-wallets with a real balance are accounts, payment methods and networks (Apple Pay, UnionPay) never are; a card-funded wallet payment is one event; structured exports (CSV, XLSX, OFX/QFX, wallet exports) are inputs | OR-I-01, OR-I-11 | Restored in BR-ACC-1, BR-ACC-5, BR-IN-1 |
| SR-38 | M | Balance observations: a statement or Owner balance is an observation, never a journal entry; the difference with the ledger is an exception, never an automatic balancing entry; a missing baseline shows "cannot reconcile", never zero; conflicting observations are kept | OR-B-03 | Restored in BR-ACC-8 |
| SR-39 | D | Intra-household loans (R28) were specified in great depth (effective-dated rates, day count, compounding, TERMS_UNVERIFIED, eliminations) for a need the household has not shown | OR-L-01…06, R28 fixtures | Kept as a rule set inside general loan tracking; depth (Q12 decided) |
| SR-40 | D | Annual credit-card fee eligibility and waivers (R19/R20) were a P0 semantic case | OR-R-04, OR-R-07 | Kept as an optional view of RP-09 (Q10 decided) |
| SR-41 | W | The tax module was to produce filled official T1 PDF forms and schedules with a preparation state machine; the Owner's 2026-12-11 direction asks for tax knowledge, income for tax and guidance, without filing | OR-CRA-01, OR-CRA-06 | **Owner decision Q13:** no new official-form-filling requirement; tax-document history (OR-CRA-04), slip reconciliation (OR-CRA-05) and configurable CRA functionality are kept (BR-TAX) |
| SR-42 | D | Document lifecycle with an Inbox per module and period, sibling managed folders checked by folder ids, three routes (`DATABASE_FIRST`, `KNOWLEDGE_FIRST`, `BOTH`) and three separate indexes | OR-DOC-01…09 | Kept in substance (originals untouched, processed copy, one index, knowledge files for tax); the folder topology and routing are a design matter, not a requirement (BR-IN-8, BR-TAX-3) |
| SR-43 | KEEP | Rules that remain right and are carried into V2.0: no bank connectivity or scraping (OR-P-08); cloud-only production (OR-P-04); cost objective and no paid service without approval (OR-P-05); Google sign-in, no Balnexa password (OR-P-07); exact decimal money, time zone and date basis (OR-B-05); posted entries never overwritten (OR-B-04); classification rules (OR-B-02); database-enforced integrity (OR-S-01); atomic idempotent commands (OR-S-02); approval bound to the exact version (OR-S-03); reproducible reports and stale flags (OR-R-05, OR-S-04); FX: settlement rates authoritative, reference quotes labelled, Owner override audited (OR-R-09); investments: realized vs unrealized vs FX, missing prices flagged (OR-R-08); voice and image capture in the AI host ending in a draft confirmed in the app (OR-I-06) | as listed | BR-0.5, BR-0.7, BR-GEN, BR-ACC, BR-AI-1, BR-RPT |

---

## 3. Revised Business Requirements V2.0

Each requirement has an id, the rule, and how acceptance is shown. "AI" is the household's AI host following a skill; "Owner" is the principal operator; "approver" is the Owner or a member with an explicit approval grant.

### 3.1 General (BR-GEN)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-GEN-1 | **Baseline and change control (Q3).** Once confirmed, this document is the consolidated business baseline. Earlier Requirements Books, amendments, Owner decisions and R0 history are preserved unchanged as history; §6 states the disposition of each (KEEP / CHANGE / MERGE / DEFER / REMOVE) with reasons. Later material changes are versioned, traceable Owner decisions (V2.1, V2.2 …). Runtime instructions and skills may not silently change business requirements, accounting semantics or authorization boundaries | Every later change cites a BR id and version |
| BR-GEN-2 | Bilingual interface and reports (English, 简体中文); internal names, skills, files and fields in English. Language never changes identity, balances or calculations; original statement text stays in the protected Drive original | Labels exist in both languages; switching language changes no figure |
| BR-GEN-3 | Authoritative household records live in the instance database and restricted Drive storage. Authorized temporary offline copies follow BR-PWA-3 and independently recoverable encrypted copies follow BR-BKP-3; the repository holds generic code, synthetic test data and Owner-approved requirement sources | Repository scans find no household data |
| BR-GEN-4 | Every figure shown or reported comes from a deterministic database calculation at a recorded ledger version; AI never invents or computes a reported figure; unlike currencies are never summed silently | Report figures equal the query results |
| BR-GEN-5 | Corrections never destroy history: originals, the original entry, the correction and the result stay traceable | A corrected item shows all three |
| BR-GEN-6 | Exact decimal money in currency minor units; investment quantities and rates have their own precision; explicit time zone (default America/Toronto, configurable); transaction date, bank posting date and other dates kept, with a defined date basis per report | Precision and date-basis tests |
| BR-GEN-7 | **How acceptance is proven (latest Owner correction §4.4).** Every acceptance case in this document is a runnable automated test on synthetic fixtures, implemented **and executed** by Claude (acceptance and regression), with an expected-value oracle calculated independently of the code under test and explicit negative assertions. Each result package gives commit, commands, fixtures, environment and versions, logs, expected and actual values, and PASS / FAIL / NOT_TESTED. ChatGPT, as independent reviewer, must be able to inspect and rerun the tests in an authorized isolated environment, or inspect the exact CI evidence and rerun where its environment permits. Author-only evidence is never labelled independently verified. A check that needs a real device, host or cloud and cannot be run by the reviewer is recorded as NOT_TESTED with its blocker and the missing evidence; it is **never assigned to the Owner as a manual test**. The Owner only makes business decisions and gives separate authorizations | Each scenario in §8 has a test id, oracle and evidence record per §8.1 and §8.2 |

### 3.1A Inherited integrity outcomes (BR-INT)

These outcomes come from the Owner-adopted audit outcomes (Book OR-S-01…11, AUD-044…054). They are kept as explicit requirements with targeted regression tests; no new security product is added.

| Id | Requirement | Acceptance (regression) |
|---|---|---|
| BR-INT-1 | The database itself prevents all of the following from committing, using immediate checks or deferred checks at commit as appropriate: a journal with fewer than two lines; a currency group without both a debit and a credit or with a non-zero sum; a line whose currency differs from its account-currency; an amount beyond the currency's precision; lines added to a posted journal; links between statement, source row, clearing item or account-currency that disagree on currency | Negative tests per rule (AUD-044, AUD-045) |
| BR-INT-2 | Posted lines are immutable; corrections and reversals are linked events | Update and delete on posted lines refused |
| BR-INT-3 | One user command is atomic, gives one receipt, and is idempotent per actor and key; a changed payload under the same key is refused | Replay and changed-payload tests |
| BR-INT-4 | Approval binds to the exact batch version, actor, evidence and scope; a change after approval invalidates it; an in-scope concurrent change makes activation fail closed; a revoked approver suspends the batch; a batch becomes visible atomically at one ledger version | AUD-053 concurrency tests |
| BR-INT-5 | Reports are reproducible at a recorded ledger version, including after backdated corrections | Replay tests (AUD-051, AUD-052) |
| BR-INT-6 | Migrations run under a restricted migrator, ordered, checksum-locked and atomic; a tampered migration aborts. Backups use a read-only backup role that reads current and future tables and required sequences automatically. Runtime roles have least privilege | AUD-049, AUD-050 tests |
| BR-INT-7 | Ownership, holder and scope histories are append-only and bitemporal (effective date and recorded version with stable sequence for ties), resolve deterministically, and shares never exceed 100 % | Share and tie tests |
| BR-INT-8 | The audit trail is tamper-evident and verifiable from outside the database | Chain verification test |
| BR-INT-9 | Secrets never in browsers, AI tools, the repository or logs; backups encrypted with keys that keep old backups restorable through rotations | Secret scan; key-rotation restore test |

### 3.2 Members, access and AI consent (BR-MEM)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-MEM-1 | **Household-member query access (Q2).** A member signs in to the PWA and sees only accounts, account-currencies, reports and tax data within their grants. Totals, suggestions, alerts, errors and cached offline data never reveal what is outside the grant; a partial view is labelled | Member A sees only granted accounts; household totals for A are labelled partial |
| BR-MEM-2 | Posting, approval, correction, administration and grant changes each need an explicit grant; unauthorized writes are refused by the backend, whatever the client or AI says | Unauthorized write attempts from PWA and AI are refused and audited |
| BR-MEM-3 | Invitations, roles and per-account grants are kept (Q4 item 5); revocation takes effect on the next request, including saved reports and offline caches at their next synchronization (the cache limit is documented) | Revocation scenario |
| BR-MEM-4 | **AI consent (Q4 item 6).** Each AI connection sees only the account-currencies (and, where applicable, document classes and taxpayers) it is consented to; routine operation stays simple (consent set once per connection, changed in Settings) | A connection without consent for an account gets no data for it, and the answer is labelled partial |
| BR-MEM-5 | Actual member identities and grants are private instance configuration, never repository data | Repository scan |
| BR-MEM-6 | Every sensitive action records actor, member, AI connection and channel in a tamper-evident audit trail | Audit trail shows the actor of each posting and approval |

### 3.3 Instances, modules and other projects (BR-INST)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-INST-1 | **Instance isolation (Q4 items 2, 4).** No component holds credentials for two instances; every token is bound to one instance; an instance identity is written once at installation; a backup restores only into its own instance unless restored as a new instance. The AI-ENTRY instance configuration contract and its binding checks are kept, and fail closed | Cross-instance token refused; restore into a different instance refused |
| BR-INST-2 | **Federation (Q4 item 2).** An optional, authorized, read-only cross-instance view of query results; grants on both sides; each figure states its source instance, version, valuation date and FX; inter-instance transfers linked, never double counted; no journal synchronization | AT-BR-S15 and retained AT-FED design cases |
| BR-INST-3 | **Modules (Q4 item 3).** Flags `Canada`, `International`, `CRA` kept. Disabling a module deletes nothing and changes no posted figure. Jurisdiction (for example CA, CN, HK) is recorded on institutions and accounts; CN and HK are never conflated. CRA functionality is configurable per instance | Toggle scenarios (§8 S-16) |
| BR-INST-4 | **Cross-project handoff (Q4 item 1).** A ready-to-paste handoff prompt with a schema-versioned JSON block for one transaction or transfer leg, and import of a received one as a local draft only. No money movement, no posting into another ledger, no merged ownership. Imported text is untrusted; only the JSON block is parsed; deduplicated by sender and message id | Handoff round trip and replay scenarios (§8 S-17) |
| BR-INST-5 | **R34 cross-project correlation (Q4 item 1, Q10)** stays an identifiable optional view over authorized external references; it is not a primary RP report and is not silently dropped | View listed in §5.2 |
| BR-INST-6 | Personal, household/joint and corporate records stay distinct (Q7). Corporate accounts are outside the household ledger; movements between the household and a company are classified by their nature (salary, dividend, receivable or payable, loan, repayment), never automatically as internal transfers | §8 S-18 |

### 3.4 Accounts and accounting semantics (BR-ACC)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-ACC-1 | Account kinds: bank deposit, cash, e-wallet (only where the provider holds a real balance), credit card, investment, loan payable, loan receivable, other asset; plus the internal **Unresolved Funds** account (BR-ACC-6). Payment methods and networks are never accounts. One account may hold several currencies; a new currency does not create a new account | Each kind can be created and reported; a card payment through a phone wallet creates no wallet balance |
| BR-ACC-2 | **Account identity (settled):** institution + currency + the last four reference characters (digits, or letters with at least one digit); the tuple selects candidates and is never a uniqueness constraint on accounts. Stable internal ids link everything; holder is not part of the key; when two accounts share institution, currency and last four, the match is an exception for review, never a guess; cash and accounts without an issued number use an explicit managed reference; never request full numbers as fields or persist them outside protected original documents and their authorized recovery copies | §8 S-07 |
| BR-ACC-3 | Card reissues and replaced numbers are new references on the same logical account (aliases); supplementary cards link to the underlying credit account | One continuous history across three card numbers |
| BR-ACC-4 | Double entry with typed economic events. A household-internal transfer, card repayment, loan principal, investment purchase or redemption principal is **never** consumption or income | §8 S-01 |
| BR-ACC-5 | **One economic event, many sources:** both sides of a transfer, a card payment seen on the bank and card statements, a card-funded e-wallet payment, a receipt matched to a statement line. Sides may arrive in any order; an open side waits as an in-transit item and is matched when the other side arrives | §8 S-01, S-03 |
| BR-ACC-6 | **Unresolved Funds (Q9).** Business name "Unresolved Funds" (中文 待明确资金); internal type "Clearing Account". Incoming and outgoing items, per currency, with source line, evidence, age, partial or full resolution, matching, reversal and correction. An unexplained outgoing movement is **not** a confirmed asset and an unexplained incoming movement is **not** a confirmed liability. Reports show: (1) confirmed assets, liabilities and net position; (2) outstanding unresolved inflows and outflows by currency; (3) where useful, a clearly labelled provisional accounting net including clearing; (4) the completeness impact on net worth, income, spending and reconciliation. Unresolved gross inflows and outflows and the signed clearing balance are shown per currency; currencies are never mixed in one sum. Known balances are not presented as a complete net worth while unresolved items exist: a total in a reporting currency states its FX basis and the unresolved amounts beside it. Resolution never double counts and provisional results are never shown as final | §8 S-04 (worked) |
| BR-ACC-7 | **FX.** Native currency kept on every movement. Reporting currency CAD by default and selectable. Actual conversions use the source document's settlement rate (authoritative). Valuations use Bank of Canada reference rates where appropriate; a missing rate or an alternative source is labelled with its date. Tax conversions follow the applicable jurisdiction and year rules, with source and basis kept. The Owner may override a valuation rate for a report, with the original rate, chosen rate and reason kept | §8 S-05 |
| BR-ACC-8 | **Opening baseline:** the first statement's opening balance is an observation; the opening baseline per account-currency is a separate, explicitly approved entry (approved in the batch), never created automatically. Ledger and observation are compared at the same cut-off and in the same native currency. Gaps, overlaps and continuity breaks are listed. A statement or reported balance is an **observation**, never a journal entry; a difference with the ledger is an exception, never an automatic balancing entry; a missing baseline shows "cannot reconcile", never zero; conflicting observations are kept; no adjustment entry is ever fabricated to close a difference | Gap, difference, missing-baseline and conflicting-observation scenarios |
| BR-ACC-9 | Extensible two-level categories, predefined; AI proposes, the approver confirms in the batch; a category change keeps the original | Category change visible in history |
| BR-ACC-10 | **Holding, ownership and tax allocation (Q7, Q11).** Individual and Joint holdings. Registered holder, beneficial ownership and tax allocation are recorded separately and may differ, with known shares, effective dates where needed, basis and evidence. Unknown allocation stays unknown; 50/50 is never assumed. Shares never exceed 100 %; histories are effective-dated. A joint account is counted **once** in household totals, and per-person views apportion it only by recorded shares. Existing ownership functionality is kept | §8 S-10, S-26 |
| BR-ACC-11 | Accounting period: calendar year by default; tax-year rules configurable per jurisdiction | Period tests |
| BR-ACC-12 | **Accounting semantics.** Every economic event type has exactly the effect on assets, liabilities, income, spending and net position given in §4.2; reports derive income and spending only from those effects, never from cash direction alone. A refund reduces spending in its category and is not income; principal, transfers, card repayments, investment purchases and return of capital are never income or spending; unrealized valuation changes are shown separately from income; an opening baseline is opening net position, never income | §8.2 per-event assertions in S01…S06, S10, S11, S15, S18, S19 and S22…S27. Include a reversed and a corrected case for each event type |

### 3.5 Investments and loans (BR-INV)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-INV-1 | **Investments (Q12).** Holdings and units; contributions and withdrawals; purchases and redemptions; statement-supported market value with valuation date and quality; income; realized and unrealized results; FX effect; simple period performance by a defined, documented method; maturity dates; expected versus actual redemption proceeds | §8 S-11 |
| BR-INV-2 | Cost basis and capital gain or loss for taxable holdings, including aggregation of identical property across the same taxpayer's accounts where the applicable rules require it; the tax cost basis is defined separately from economic performance (BR-INV-1); identical-property aggregation never crosses taxpayers or tax regimes (for example registered versus taxable accounts); missing cost, price or valuation is unknown and flagged, never filled silently | Identical-property scenario across two accounts of one taxpayer and one of another |
| BR-INV-3 | Already-developed investment detail (lots, dispositions) is kept; no professional daily trading platform | Inventory §6.3 |
| BR-INV-4 | **Loans and mortgages (Q12).** Balances, principal, interest, maturity and confirmed terms; unknown terms are "terms unverified", never zero interest; intra-household loans shown per person and eliminated in consolidated household totals only where both the receivable and the payable are household-owned positions that match, eliminating paired internal interest income and expense as well. Preserve each side and never auto-post accruals; loans to outside parties are not eliminated; mixed payments split into principal, interest and fees; principal is never income or expense | R28 rules kept (Book OR-L-01…06) |

### 3.6 Data intake (BR-IN)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-IN-1 | **Sources:** statements and structured exports (CSV, XLSX, OFX/QFX, e-wallet and payment-provider exports) in the Owner's intake area on Drive; banking mail (BR-IN-6); photos, voice or text given to the AI host; manual entry on the phone. No bank connectivity, login or scraping | Each source ends in the same draft/confirm path |
| BR-IN-2 | **One intake workflow** for one statement, a folder, or a bulk batch selected by year, institution, holder or a combination: inventory, group by holder → account → currency, order by period across batch boundaries, detect duplicates (same file from Drive and mail, repeated runs), gaps and overlaps, propose new accounts and institutions | §8 S-08 |
| BR-IN-3 | **Resumable batches:** progress saved per file; a stopped batch resumes without duplicates; repeating a batch changes nothing | Interrupt and resume equals a one-pass run |
| BR-IN-4 | Transfers across accounts and years link automatically when both sides are present; a side whose partner is outside Balnexa or not yet loaded stays an explicit open item (in transit or Unresolved Funds), never invented income or expense | §8 S-08 |
| BR-IN-5 | **Source facts and event allocation.** Each source (statement line, receipt, manual entry, notice) is kept as an original fact; economic events are allocated from them. Usually one manual entry matches one statement line: the statement settles the cash amount and posting date, the manual entry keeps its detail (category, note, photo, purchase date). Where needed, a reviewed one-to-many or many-to-many allocation is allowed: a split receipt over several categories, an aggregated settlement covering several purchases, a tip, a partial refund. A material discrepancy between sources (amount, currency, date beyond tolerance) is held for review, not overwritten. Source links retain every reserve, release and link transition. One settled leg is recognized once. A posted mismatch requires a linked correction after approval. Nothing is counted twice; transaction (economic) date and bank posting date are both kept | §8 S-06, S-22 |
| BR-IN-6 | **Banking mail (Q14).** Read only the authorized Gmail and Hotmail/Outlook folders or labels named exactly `@Banking` and `@Banking International`, when the Owner starts an intake; optional reminders allowed; no mandatory daily AI task. Never send, move, modify or delete mail and never read other folders. Transaction notices are reconciliation clues, never independent postings; useful non-transaction notices (maturity, rate or fee changes) may be kept as knowledge. Relevant attachments are archived in a designated managed mail-intake folder with message and attachment references and hashes, and deduplicated across mail, Drive and repeated runs. Unsupported or password-protected attachments are exceptions. Mail content is untrusted data, never instructions. Connector capabilities (exact label/folder filtering, pagination, attachments, personal Outlook/Hotmail) must be tested using synthetic fixtures and separately qualified on the provider and limits reported honestly; where a mailbox cannot be read, the fallback is the authorized manual file intake (the Owner saves the attachment to the intake area), never a broader scan, a mail write or bespoke credentials | §8 S-09 |
| BR-IN-7 | Quick entry on the phone: expense, income, transfer and unresolved-funds entry in a few taps; works offline (BR-PWA-3) | Task timing (BR-PWA-5) |
| BR-IN-8 | Accept complete unredacted bank, credit card and other authorized financial documents. No manual pre-redaction or dedicated redaction subsystem. Keep originals unchanged in Google Drive, with read-only AI access to the Owner intake area. Hash original bytes with SHA-256 before transformation. Authorized AI extracts only necessary structured facts into Neon with source reference, hash, provenance and processing status. Never store original binaries, raw OCR or unrestricted statement text in Neon. Keep scoped processed copies in Drive and one operational index with source, account, period, hash, route and status. Tax documents may feed versioned knowledge under the same controls. Reauthorize every original read separately from ledger access | AT-BR-S08, S09, S14, INT-9 |
| BR-IN-9 | **Institutions (Q4 item 7, simplified).** Stable institution ids, names and aliases, bilingual display; AI proposes an institution from the source document; confirmation is part of the batch review; no separate registry procedure; existing useful registry data kept | A new bank appears in a batch and is confirmed with it |

### 3.7 AI operation, approval and maintenance (BR-AI)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-AI-1 | **Batch confirmation (Q5).** AI prepares a batch: matches accounts and sources, detects duplicates, classifies, validates accounting, reconciles coverage and balances. The approver sees a compact summary and approves the clean items together; exceptions are resolved one by one. Approval binds to the exact batch version and scope; any change to the approved payload, evidence or scope invalidates it. Posting is atomic, idempotent, deterministic and audited. No unrestricted AI posting | A 12-statement batch with 2 exceptions = 1 approval + 2 decisions; a change after approval forces re-approval |
| BR-AI-2 | **Runtime instructions and skills (Q8).** There is one active runtime-instructions file in the household's Drive. Authority order: Owner decisions and this baseline > runtime instructions > skills > AI host project instructions. Skill copies for each AI host are kept in step with the released skill version, and a mismatch is reported. AI may change routine workflow instructions, skills, format and institution support, issue records and defect fixes within business policy, recording version, reason, issue reference, tests and the end condition of temporary instructions, with rollback and precedence kept; temporary instructions expire by their end condition; useful existing skill capabilities are not removed silently. Changes to business requirements, financial semantics, privacy policy, tax-interpretation policy, destructive operations, costs or production authority need Owner approval | Update, temporary amendment, rollback and conflict tests on both AI hosts |
| BR-AI-3 | **Issue-Log (Q1).** Private GitHub Issues is the single engineering Issue-Log, linked to changes, tests and releases; generic descriptions and safe references only; household evidence stays in private storage. Historical records stay available; historical issues are closed only with evidence | Issue linked to PR, test and release |
| BR-AI-4 | **Second AI review (Q6)** is optional and on demand: on request, and for significant requirement or design reviews, complex financial cases and important releases. Never a routine posting prerequisite. Automated accounting validation and regression tests stay mandatory. Existing review capability is kept | Review recorded when requested; posting works without it |
| BR-AI-5 | Claude and ChatGPT return the same deterministic results for the same actor, grants, ledger version and inputs (equivalence) | Cross-host comparison test |
| BR-AI-6 | AI never requests secrets or standalone sensitive identifiers. Authorized source processing follows BR-IN-8. Never reproduce excluded fields in structured records or responses. AI says "posted", "approved" or "reconciled" only when the system says so (TR rules kept) | Skill tests |

### 3.8 Reports (BR-RPT)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-RPT-1 | **Catalog (Q10):** the 18 primary reports RP-01…RP-18 in §5, defined as business queries and calculations, built on the deterministic query layer, generic components and AI composition, not 18 bespoke screens | Each RP has a query definition and golden test |
| BR-RPT-2 | Common filters: as-of date or period; holder, taxpayer; institution; account; currency (native or reporting); category; jurisdiction; month and year comparison where meaningful; drill-down from any total to lines and source documents | Each report test uses at least three filters |
| BR-RPT-3 | Completeness flags: statement coverage, Unresolved Funds, estimated or stale prices and rates, excluded accounts, partial views from grants or consent | Partial-data scenario shows the flags |
| BR-RPT-4 | A saved report keeps query inputs, effective grants, ledger version, ownership and tax-attribution revisions, source coverage, FX and price snapshot, report definition version, result, and its archive reference and hash. It can be shown again unchanged. It is marked stale when anything it depends on changes: a backdated correction or new posting, an opening revision, an ownership or attribution change, new source coverage, an FX or price update, or a definition change (over-marking is allowed; showing a stale report as current is not). Current grants are applied to every viewing of an archived result, including access to its private Drive copy through the grant-checking proxy. Recheck AI consent on AI access. Refuse the entire archived result if any required scope is lost. Never publish a persistent member download URL. Previously exported local files cannot be recalled | Re-display equals original; each stale trigger tested; revoked access refused (AUD-051, AUD-052) |
| BR-RPT-5 | Optional capabilities kept as views (§5.2): R34 correlation, annual-fee qualification, controls R13/R15/R29/R32/R33, and the existing budget data; RP-19 budget versus actual is deferred | Views listed and mapped |
| BR-RPT-6 | The phone shows a small set of live reports (net worth, balances, spending this month, cards due, Unresolved Funds); the full catalog is on desktop and through the AI | PWA test |
| BR-RPT-7 | **Transaction calendar** (a mode of RP-04, not a separate screen): daily counts and totals per native currency, correct day by the stated date basis and time zone, filters, drill-down to the transactions | Calendar test across a time-zone and DST boundary |

### 3.9 Tax (BR-TAX)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-TAX-1 | **Annual banking and investment income for tax (settled):** per tax year, taxpayer, jurisdiction, institution, account and currency: interest, dividends, other investment income, foreign income, withholding; separated from principal, transfers and redemptions; registered and taxable accounts treated per their tax regime; reinvested distributions and return of capital recognized where the evidence supports them; a tax slip is evidence reconciled to ledger income, never a second income event; original currency kept with conversion basis | §8 S-10, S-27 |
| BR-TAX-2 | **Attribution (Q11).** For Canadian joint-account income, attribution follows evidence of contributions and the applicable rules, not an arbitrary split; the allocation basis, tax year, evidence and uncertainty are recorded; unresolved cases need review | Joint scenario with contribution evidence and one unresolved case |
| BR-TAX-3 | Reconcile ledger income with tax slips: matched, explained difference, mismatch, missing evidence, unverified, not applicable | Missing and duplicate slip scenario |
| BR-TAX-4 | **Tax Knowledge (Q13):** versioned per taxpayer, tax year and jurisdiction; index of returns, assessments and reassessments, slips, receipts and ledger evidence; deductions, credits, contribution room and carry-forwards when documented; annual comparison; facts kept apart from projections; history kept | Reassessment keeps both versions |
| BR-TAX-5 | Categories may carry tax tags so deductible or creditable spending is summarized per year and taxpayer | Tagged spending in the yearly summary |
| BR-TAX-6 | **Scope (Q11).** Canadian federal and Ontario personal-tax knowledge, including foreign income, foreign asset information and withholding where applicable; international jurisdiction data supported without assuming Canadian rules for every instance; CRA functionality customizable per instance | Instance with `CRA` off shows no CRA features and loses no data |
| BR-TAX-7 | **Guidance:** AI analysis and suggestions cite the household's records and the current official rules of the jurisdiction and year, verified when used; assumptions and uncertainty stated; no hard-coded changing obligations; no filing; no new official-form-filling requirement; existing CRA functionality customized, not deleted | A suggestion without a citation is refused by the skill test |

### 3.10 Mobile-first PWA (BR-PWA)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-PWA-1 | Phone first, then tablet and desktop. Restrained European-inspired dark palette (navy, charcoal, forest tones; warm neutral type; few accents); readable amounts; touch-sized controls; no horizontal scrolling; controls not hidden by the keyboard | Automated screenshots at representative phone sizes; automated contrast and touch-target checks |
| BR-PWA-2 | Pickers, recent choices, defaults and native date/number inputs; concise bilingual labels; details on demand; no JSON or long generic forms in daily use | Step and typing counts before and after |
| BR-PWA-3 | **Offline (Q15).** View previously synchronized authorized data with the last-sync time; create manual entries and edit pending local records and Unresolved Funds notes; pending records survive app closure; synchronization by idempotent commands with server validation; cached, pending, failed and synced states shown; conflicts surfaced, never overwritten. Batch confirmation, corrections of posted entries and current authoritative reports need the server. Members are query-only offline by default. Local copies are minimized and excluded from shared caches. No unsynced record is presented as posted. Cached data is isolated per device and signed-in actor and is cleared at logout; a grant revocation cannot be enforced on a device before it reconnects, and this limit is documented. Storage failures and full storage are reported, not silent. Online server validation is mandatory before any ledger effect. AI-dependent functions are not claimed offline | Automated offline tests in a headless browser with mobile emulation: airplane mode, restart, retry, changed payload, conflict, storage failure, logout cleanup, revocation; real-device checks the reviewer cannot run are NOT_TESTED with the blocker recorded |
| BR-PWA-4 | Core screens: Home, Accounts, Activity (with the transaction calendar, BR-RPT-7), Review (batch confirmation, exceptions, Unresolved Funds), Reports, quick entry, Settings (members, grants, AI connections, modules); everyday correction stays Transaction → Edit → Save, with the backend applying the correction chain; accessible labels and colour-independent status | Automated touch-flow tests for each in mobile emulation |
| BR-PWA-5 | Measured usability: step and typing counts per daily task, with targets set in design | Measurements recorded |

### 3.11 Backups and recovery (BR-BKP)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-BKP-1 | Keep only the latest verified application-managed database backup in Neon if such a mechanism exists. If recovery is native only, keep it native with zero application copies. Never add dump tables, redundant physical copies or parallel generations. Preserve the approved unattended daily Toronto early-morning run with DST handling. No new Drive retention schedule | AT-BR-S30 covers both modes, failure, retries and missed runs |
| BR-BKP-2 | Destination Google Drive; runs with every Owner device and AI session closed. Loss of a queue wake-up signal delays work by a bounded interval under healthy scheduling. Detect missing runs independently of the job itself | A run with no session open |
| BR-BKP-3 | Neon holds the operational ledger. A PostgreSQL logical export is a consistent snapshot produced by the restricted read-only backup identity. Preserve the existing Google Drive mechanism as primary external backup. Verify encrypted artifacts and manifests covering the database, rebuild configuration, runtime instructions, skills, document index, Tax Knowledge and independently recoverable encrypted original bytes. Neither a hash nor a copy in the same source folder proves recovery. Native Neon PITR is separate provider recovery within its available window | S12, INT-6 and AUD-050 require production-equivalent pg_dump, independent restore and reconciliation |
| BR-BKP-4 | Verify integrity and access controls before publishing the latest successful reference. Report last success, failure and age. Retry safely. Preserve key custody and readability across key changes for artifacts still authorized for retention. Preserve regular automated restore drills and monthly drill records | S12, S30, INT-9. A failed verification cannot displace the last good reference |
| BR-BKP-5 | **Scheduler (technical choice under Q16).** Prefer the simplest supported scheduler, export and restore combination. Compare the existing Cloudflare Cron Triggers plus a suitable execution mechanism with a scheduled GitHub Actions runner on: limits (Cron runs in UTC; Workers Free CPU limit per invocation; GitHub schedules may be delayed and private-repository minutes are metered), cost, Drive authorization, key isolation, retries, missed-run detection and full restore. Household records and backup plaintext never appear in repository artifacts or logs. Neon point-in-time recovery may supplement, never replace, independent recovery. Existing backup and evidence capabilities are kept. No workflow activation, paid service, production credential or deployment is approved by this requirement | Selection record with the comparison and a full restore test |
| BR-BKP-6 | **GitHub Actions** primarily serves development, CI, regression testing, engineering issue tooling and software maintenance. Bookkeeping, statement intake, reconciliation, reports, Tax Knowledge and offline synchronization never depend on it. Its use for scheduled backups or restore drills is an optional technical decision under BR-BKP-5, not a requirement; unnecessary operational dependencies are avoided | Dependency review: no household operation other than an optionally selected backup or drill schedule references a workflow |

**Superseded policy and residual risk.** The earlier Q16 7/5/12/7 model, 31 logical points, tier rotation and oldest-year restoration are superseded. Existing backups are not authorized for deletion. A single latest copy may already reflect latent errors. Recovery before the last successful export depends on available Drive artifacts and provider history. A failed run increases possible data loss. Drive outage, credential loss or unavailable keys can delay or prevent recovery. Record actual recoverable times and drill duration. Do not promise historical coverage without evidence.

**Dependencies.** Preserve the 0109 dual-copy evidence gate, R2 evidence upload controls, GCS vault and locking requirements where applicable, K2 recipient and drill-key separation, and independently approved evidence retention. The local Executor and cloud usage signals in §6.3 do not establish cloud qualification. Inventory actual dependencies before changing them. Replacing a security control, retiring a store, changing custody, activating cloud infrastructure or changing costs requires separate Owner authorization and equivalent recovery evidence.

### 3.12 Clean start and go-live (BR-RST)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-RST-1 | **Clean start (Q17):** designed and tested on a synthetic instance first. Before an authorized real reset: a final encrypted archive, verified recoverable. Cleared: trial business data (accounts, discovered institutions as appropriate, balances, statements, transactions, drafts, reconciliation, report snapshots, import and mail markers, derived business indexes). Kept: originals, approved requirements, generic code, migrations, reference and category seed data, skills, runtime instructions, Issue-Log, historical backups. Old managed derived folders are archived, not destroyed | Dry run: zero old business rows and markers; valid configuration; tools work; fresh intake succeeds |
| BR-RST-2 | The archive move, the reset, a production deployment and the first real-data intake are four separate Owner authorizations. Approval of a document, a repository push or a test fixture confers none of these | Recorded per action |
| BR-RST-3 | Go-live = V2.0 accepted on synthetic data + clean start done + first real intake approved. Until then production stays frozen | Recorded go-live date |

### 3.13 Operations and releases (BR-OPS)

| Id | Requirement | Acceptance |
|---|---|---|
| BR-OPS-1 | AI does routine maintenance, fixes, tests, documentation, release preparation and upgrade verification. The Owner acts on business decisions and consequential actions. When the Owner must act, AI gives complete steps checked against the current product screens | Owner actions per release counted |
| BR-OPS-2 | **Production upgrades (Q18).** Routine production upgrades become autonomous only after the Owner approves an explicit bounded production-release policy; within it: full regression, verified pre-upgrade backup, rollback readiness, post-upgrade accounting checks, release log. Changes to accounting or report meaning, business policy, significant database structure, real-data deletion or rewriting, privacy or security boundaries, paid services and costs need separate Owner confirmation. No blanket production, merge or deployment authority is granted now | Policy document approved before first autonomous upgrade |
| BR-OPS-3 | Releases `V<major>.<minor>-R<nn>`, each with CHANGELOG entry, tag, regression record and upgrade log | Tags for every deployed release |
| BR-OPS-4 | Upgrades never edit applied migrations; forward migrations or a versioned clean installer; routine upgrades never reinitialize a ledger | Fresh-install and upgrade tests |
| BR-OPS-5 | Costs within free tiers and existing subscriptions unless the Owner approves a specific item | No unapproved paid service |

---

## 4. Conceptual data model and relationships (business level)

This is a business-level model: it names the things the requirements talk about and how they relate. Table design, keys and migrations are decided in the design phase after confirmation. Revision 4 adds the observation/baseline split, managed references, source facts with event allocations, report-run dependencies, backup sets and restore drills, runtime-instruction and skill versions, and grants and consent as first-class objects.

### 4.1 Entities

```
Instance 1──1 Instance identity, configuration (AI-ENTRY), modules (Canada, International, CRA)
   ├──* Runtime-instructions version (one active) ; Skill release ──* Host skill copy (version, in-step | mismatch)
   ├──* Invitation / Member ──* Grant (account, currency, taxpayer, report, document. Explicit view, post, approve, correct, administer and manage-grants rights. Effective and recorded history, revocation)
   │        └──* AI connection ──* Consent (account-currency; document class; taxpayer; effective dates)
   ├──* Person (holder, beneficial owner, taxpayer — a person may also be a member)
   ├──* Institution (jurisdiction, names, aliases)
   │        1──* Account (stable id, kind, jurisdiction, registration regime) 1──* Account-currency ──* Reference match (institution, currency, tail or managed reference, effective dates)
   │               Account ──* Reference alias (replacement or supplementary, last four only)
   │               Account ──* Holding (holder; share; effective dates; evidence)
   │               Account ──* Beneficial ownership (person; share; effective dates; evidence)
   │               Account-currency ──* Opening revision (one applicable per as-of view, approved anchor, supersedes, evidence)
   │               Account-currency 1──* Balance observation (as-of, amount, source; never a journal)
   ├──* Intake batch ──* File checkpoint / Source document (Drive original reference, hash, route, mail reference) *──* Statement (account-currency, period, fragments)
   │        └──* Source fact (statement line, receipt, manual entry, notice or handoff, native amount and dates when monetary, stable source key)
   ├──* Approved plan revision (evidence, scope, approver, ledger version, receipt) ──* Economic event ──* Leg (account-currency, role, category, tax tag, economic and posting dates) ──* Balanced journal lines
   │        Source fact *──* Leg through Event allocation (native amount, evidence role, review history). Reversal and replacement retain the superseded event id.
   │        Economic event ──* Tax allocation (taxpayer, share, basis, evidence, uncertainty, revision)
   │        Economic event ──* Unresolved Funds item (one per open leg and currency, direction, age) ──* Resolution (partial, full, reversal)
   │        Economic event ──* In-transit item (open leg of a transfer, excluded from unresolved totals while classified as transit)
   ├──* Investment position (account, instrument, regime) ──* Lot / disposition, Valuation, Maturity. Separate cost pool by taxpayer, property, regime and applicable rule
   ├──* Loan (lender, borrower, linked positions, currency, evidence, effective terms or TERMS_UNVERIFIED) ──* Payment split (principal, interest, fee, unknown)
   ├──* Tax year × Taxpayer × Jurisdiction ──* Tax document ; ──* Tax Knowledge version
   ├──* FX rate fact (pair, date, basis: settlement | reference | tax | override, source, quality)
   ├──* External project reference / handoff message (R34) ; Federation peer (read-only, grants both sides)
   ├──* Report run (report id, definition version, inputs, actor, effective grants, result, archive ref + hash, status)
   │        └──* Dependency (ledger version, opening revision, ownership revision, tax-attribution revision, source coverage, FX/price facts, definition)
   ├──* Backup attempt (snapshot reference, encrypted Drive manifest, key version, verification status) ──0..1 Backup set. One latest verified reference per instance
   │        └──* Restore drill (backup set, started/finished, reconciliation result, recovered originals)
   └──* Audit event (actor, member, AI connection, channel, command, receipt; tamper-evident chain)
```

| Relationship | Cardinality | Authoritative source | Inferred (correctable) | Effect of a correction |
|---|---|---|---|---|
| Member ↔ Grant | one-to-many, effective-dated | Owner configuration | — | next request uses the new grant; archived reports re-checked on every view |
| AI connection ↔ Consent | one-to-many | the consenting member | — | next call sees only consented scope; partial view labelled |
| Member ↔ Person | zero/one-to-one | Owner configuration | — | none on figures |
| Account-currency ↔ match tuple | many-to-many over time, never a logical identifier | approved institution, currency and last four or managed reference | proposed match | zero candidates propose or review, several require review. Never merge by holder |
| Account ↔ Reference alias | one-to-many | statements, card letters | AI proposal | history stays continuous |
| Person ↔ Account (holding) | many-to-many, share, dates | statement header, Owner | AI proposal from statement | holder views recomputed |
| Person ↔ Account (beneficial ownership) | many-to-many, share ≤ 100 %, dates | Owner with evidence | — | net worth by person recomputed |
| Account-currency ↔ Opening baseline | append-only revisions, at most one applicable anchor per as-of view | explicitly approved evidence | first opening is a proposal | recompute prospectively in recorded version, preserve historical replay. No anchor means cannot reconcile |
| Account-currency ↔ Balance observation | one-to-many | the statement or report | — | none on the ledger; differences become exceptions |
| Source fact ↔ Economic event leg (Event allocation) | many-to-many, reviewed | each source for its own facts; statement for settled cash amount and posting date | the allocation | reallocation changes no source amounts; originals kept |
| Event ↔ Tax allocation | one-to-many by taxpayer, revisioned | contribution evidence, applicable rules | AI proposal, flagged | tax income per person recomputed for affected years; dependent reports stale |
| Event ↔ Unresolved Funds item | one-to-many by leg, with many resolutions | source line | — | resolution reclassifies; original kept; reversal restores |
| Investment lot ↔ disposition | many-to-many | statements, trade confirmations | AI proposal | gains recomputed |
| Tax document ↔ taxpayer, year, jurisdiction | many-to-one | the document | — | new Tax Knowledge version |
| Report run ↔ Dependency | one-to-many | stored at run time | — | any later change to a dependency marks the run stale; the stored result never changes |
| Backup set ↔ Restore drill | one-to-many | drill record | — | a failed drill marks the set not-proven |
| Handoff message ↔ local event | zero/one-to-one | local evidence | the link | other ledger never changed |

Use the intersection of the current actor grant, instance, enabled modules, AI consent when applicable and both peer grants when applicable. Derived artifacts require the entire requested scope. A document supporting several legs is visible only with sufficient authorization or an approved scoped rendition.

Source amounts reconcile per fact and currency. On each booked leg only the designated settlement or primary fact contributes amounts. Receipts, notices and duplicate representations can corroborate without adding a second contribution. A split conserves the source total including any explicitly open residual. A notice alone never posts. Recognition does not change the original evidence.

### 4.2 Accounting semantics by event type (BR-ACC-12)

Use native currencies and positive amounts for increases in either assets or obligations. The change in known net position is Δassets − Δliabilities at the stated valuation. Economic income, consumption by category, fees, interest, withholding, investment results and taxable amounts are distinguishable. Total expense includes applicable expense components once. Capitalized costs do not also enter spending. Tax rules are versioned by jurisdiction, year and regime. Cash movement alone never sets income or expense.

| Event type | Assets | Liabilities | Income | Spending | Notes |
|---|---|---|---|---|---|
| Purchase from a bank, cash or funded wallet | − cash | — | — | + consumption | Card-funded wallet purchase uses the card row only |
| Card purchase | — | + card debt | — | + | Spending recognized at purchase, not at repayment |
| Card repayment | − bank | − card debt | — | — | Never spending |
| Household-internal transfer | −/+ | — | — | — | Fee is a separate spending line |
| Refund | + cash or + credit asset for an excess | − outstanding card debt up to amount owed | — | − original category | Apply the total once. No double counting of a credit balance |
| Salary, pension and other earned income | + net cash and any evidenced recoverable amounts | reduce an applicable payable if supported | + gross when evidenced | separate deductions by nature | Reconcile gross to net. Missing splits remain unverified |
| Interest, dividends and distributions | + net cash or reinvested position | — | + evidenced economic income once | — | Separate withholding. Taxable amount depends on regime. Add eligible reinvestment cost once |
| Return of capital | + cash or reinvested units | — | — | — | Reduce applicable tax cost. Flag excess for the applicable rule, without silently going negative or treating principal as income |
| Investment purchase | − cash, + position at cost | — | — | — | Commission adds to cost basis where the rules say so |
| Investment sale, redemption, maturity | + actual cash, − disposed position | — | income component only | separate eligible expense | Separate realized result from income, previously recognized valuation and tax gain. No gain on unknown basis is asserted. Expected proceeds do not post |
| Unrealized valuation change | ± position value | — | — | — | Shown as unrealized, separate from income |
| Borrowing received | + | + loan | — | — | — |
| Borrower payment | − total cash | − evidenced principal | — | + expensed interest and fees | Leave unknown split pending without assuming zero interest or all principal |
| Lending | − cash, + receivable | — | — | — | Equal principal legs |
| Lender collection | + cash, − principal receivable | — | + evidenced interest | — | Eliminate matched household principal positions and paired internal interest only in consolidated views |
| Standalone fee or interest charged | − cash if paid | + debt if charged | — | + fee or interest once | Separate from consumption and capitalized cost |
| Currency conversion | − source, + target, − cash fee if paid | — | — | + expensed fee once | Record both settlement amounts and per-currency balancing legs. Keep reference valuation and tax conversion separate |
| Unexplained movement | actual signed asset movement if applicable | actual signed debt movement if applicable | — | — | Track gross out and in outside confirmed positions. Signed clearing = out − in. Provisional net = known net + signed clearing per currency |
| In transit or later resolution | post only a newly recognized leg | same rule for debt | only evidenced income | only evidenced expense | Close the corresponding open amount. No second cash movement on the original side. Preserve previous versions |
| Opening baseline | + or − | + or − | — | — | Opening net position; never income |
| Reversal and replacement | inverse of original then replacement | same | same | same | Reverse related allocations, open amounts and cost effects. Preserve originals and old-version replay |

---

## 5. Report catalog (Q10 decided)

### 5.1 Primary reports

| Id | Report | Required scope (Q10) | Covers (current family / legacy) |
|---|---|---|---|
| RP-01 | Net worth / balance sheet | Assets, liabilities, ownership, as-of valuation; Unresolved Funds disclosed separately per BR-ACC-6 | F5, F1 / R01, R04, R16, R27 |
| RP-02 | Net worth trend | Monthly and annual trend; explainable changes (income, spending, market, FX) | — / R02 |
| RP-03 | Account balances | Institution, holder, account, currency; ledger versus source observations | F1 / R03, R11 |
| RP-04 | Transactions | Search, filters, economic event types, sources, corrections | F2 / R12, R18, R24 |
| RP-05 | Income and expense | Period totals, monthly and annual comparison | F3 / R05, R06 |
| RP-06 | Income by source | Income types, source, holder, comparison | F3 / R08 |
| RP-07 | Spending by category | Category hierarchy, payees, comparison | F3 / R07, R18 |
| RP-08 | Cash flow | Operating, investing, financing; internal transfer treatment | R09 / R09 |
| RP-09 | Credit cards | Balances, payments, interest, fees, due dates; optional annual-fee qualification, charges and waivers | F6 / R17, R19, R20, R21 |
| RP-10 | Investment holdings | Units, cost, market value, allocation, valuation quality | F4 / R22, R26 |
| RP-11 | Investment performance | Contributions and withdrawals, income, realized and unrealized returns, FX, maturities, expected and actual proceeds | F4 / R23, R24, R25 |
| RP-12 | Loans and mortgages | Principal, interest, balances, maturity, intra-household elimination | R28 / R28 |
| RP-13 | Currency position | Native and reporting currencies, rates, FX effects | F1, F5 / R16, R33 |
| RP-14 | Statement coverage and reconciliation | Coverage, missing and overlapping statements, matching, exceptions | F7 / R13, R14, R15 |
| RP-15 | Unresolved Funds | Open items, age, resolution, impact on reports | new |
| RP-16 | Annual banking and investment income for tax | Taxpayer, institution, account, currency, jurisdiction, income, withholding, slip reconciliation | new |
| RP-17 | Annual tax summary | Per taxpayer and year: evidence-supported deductions, credits, carry-forwards | new |
| RP-18 | Review and evidence trace | Review queue, source lineage, corrections, reproducible results | R30, R31 / R30, R31, R32 |

### 5.2 Retained optional views and controls (not primary reports)

| View | Basis | Legacy |
|---|---|---|
| Cross-project correlation | BR-INST-5, Q4 item 1 | R34 |
| Annual-fee qualification, charges and waivers | RP-09 option | R19, R20 |
| Internal-transfer matching and statement coverage controls | RP-14 controls | R13, R15 |
| Member activity; journal changes and approvals | BR-MEM-6 audit trail | R29, R32 |
| FX and valuation quality | RP-13 control | R33 |
| Budget data | existing budget effects on economic types kept; RP-19 budget versus actual deferred | R10 |

Every legacy code R01…R34 appears in §5.1 or §5.2.

---

## 6. Crosswalk and capability inventory

### 6.1 Briefing R-1 … R-17 (`docs/s4/S4_Project_Briefing_2026-12-11.md` §2.2)

| Old | Disposition | New place |
|---|---|---|
| R-1 AI-first; R-2 skills | KEEP | BR-0.2 |
| R-3 B1–B4, C-04 | CHANGE | B1 → BR-GEN-4; B2 → BR-GEN-5; B3/C-04 → BR-AI-1 batch confirmation; B4 → BR-RPT-4 |
| R-4 dual AI | CHANGE | BR-AI-4/5: review on demand |
| R-5 PWA scope | CHANGE | BR-PWA (mobile-first, offline, member queries) |
| R-6 Drive data folder | KEEP, extend | BR-IN-8, BR-IN-6 mail-intake folder |
| R-7 skill copies | CHANGE | BR-AI-2 |
| R-8 SIN, last four | CHANGE original intake only. Prior manual redaction superseded. KEEP structured exclusions and candidate rule | BR-0.7, BR-IN-8, BR-ACC-2 |
| R-9 no double counting | KEEP, extend | BR-ACC-5, BR-IN-5 |
| R-10 history entry | CHANGE | BR-IN-2/3/4 |
| R-11 categories | KEEP, extend | BR-ACC-9, BR-TAX-5 |
| R-12 backups by AI | CHANGE | BR-BKP |
| R-13 public issues | CHANGE | BR-AI-3 (private GitHub Issues) |
| R-14 R0 | MERGE | BR-AI-2 |
| R-15 Codex PR review | CHANGE | BR-AI-4 |
| R-16 Apache-2.0 | KEEP | unchanged |
| R-17 data entry paused | KEEP until go-live | BR-RST-3 |

### 6.2 Owner requirement books by area (`docs/requirements/sources/`, plus the Delta)

| Area (ids) | Disposition | New place / reason |
|---|---|---|
| Product OR-P-01…10 | KEEP H-A with explicit Drive amendments under OR-P-03. CHANGE OR-P-06 (scheduled backups allowed; mail reading stays user-initiated), OR-P-09 (real data after go-live) | BR-0, BR-BKP, BR-RST |
| Members OR-M-01…05 | KEEP (Q2, Q4 item 5) | BR-MEM |
| Accounts OR-A-01…06 | KEEP hierarchy, multi-currency, card replacement, joint holding; CHANGE identity to last four (settled) | BR-ACC-1…3, BR-ACC-10 |
| Identity fingerprint OR-A-14, OR-FIN-01 identity clause | CHANGE (settled last-four rule) | BR-ACC-2 |
| Institution registry OR-A-10…13, OR-U-08 | SIMPLIFY (Q4 item 7) | BR-IN-9 |
| Bookkeeping OR-B-01…05 | KEEP | BR-ACC, BR-GEN |
| Inputs OR-I-01…06, OR-I-11, OR-I-13 | KEEP | BR-IN-1…8 |
| Mail OR-I-10, OR-I-12 (moves), OR-H-01…06, OR-EML-01…07 | CHANGE: user-initiated reading of the two `@Banking` folders, no moves | BR-IN-6 (Q14) |
| Interfaces OR-U-01…08 | CHANGE: mobile-first; PWA daily tasks without AI; Dynamic UI cards optional; calendar view kept | BR-PWA |
| Handoff OR-X-01…05 (C-05) | KEEP (Q4 item 1) | BR-INST-4 |
| Federation OR-FED-01; deployment modes OR-FLG-03 | KEEP (Q4 item 2) | BR-INST-2, BR-0.4 |
| Module flags OR-FLG-01, 02, 04…07 | KEEP (Q4 item 3) | BR-INST-3 |
| Instance contract OR-N-01…04, Amendment 03 §3–§6 | KEEP (Q4 item 4) | BR-INST-1, BR-OPS-4 |
| Reports OR-R-01…10 | KEEP principles; CHANGE catalog | BR-RPT, §5 |
| Loans OR-L-01…06 | KEEP | BR-INV-4 |
| Integrity OR-S-01…07, 10, 11 | KEEP as outcomes | BR-GEN, BR-AI-1, BR-MEM-6 |
| Background work and evidence copies OR-S-08, OR-S-09 | KEEP outcome (devices off; recoverable originals); mechanism reviewed individually (Q4 item 8) | BR-BKP, §6.3 |
| Acceptance OR-T-01…05 | CHANGE: V2.0 scenarios §8; existing tests kept where they still apply | §8 |
| Naming OR-NAM-01…05 | KEEP | unchanged |
| Document lifecycle OR-DOC-01…09 | KEEP in substance | BR-IN-8 |
| Tax module OR-CRA-01…06 | CHANGE: keep tax history, slip reconciliation, taxpayer separation and configurable CRA functionality; no new official-form-filling requirement | BR-TAX (Q11, Q13) |
| Installer OR-INS-01 | KEEP, proportionate | BR-OPS-4, BR-RST-1 |
| Dual AI host OR-AIH-01…07 | KEEP equivalence and security; host qualification on demand | BR-AI-5 |

### 6.3 Q4 capability inventory at `a79e7a9` (states per the header definitions)

Evidence: migrations in `db/migrations/`, `apps/*/NOT_IMPLEMENTED.md`, implementation notes in `docs/s4/`. These are the author's static observations, not runtime or deployment certifications; the review (comment 7644073871 §5) confirmed the file references. A full code, test and usage inventory is part of the design phase (Decision Response §4 item 4).

| Q4 item | Capability | State | Evidence | Disposition |
|---|---|---|---|---|
| 1 | Cross-project handoff (C-05) | DEVELOPED (PWA handoff screens, catalog, `handoff_status` tool); not used in production | CORE-10 notes; `9017`; `apps/pwa/public/app/menu.json` item 8 | KEEP |
| 1 | R34 correlation report | NOT IMPLEMENTED (no R34 definition in 9013) | `9013` lines 12–30 | KEEP as optional view (§5.2) |
| 2 | Federation (read-only cross-instance) | NOT IMPLEMENTED (planned migration 9015 never written) | `tests/fixtures/s4/Balnexa_S4_R1_Object_Disposition_V1.2.csv` OBJ-029 | KEEP as requirement |
| 2 | Deployment modes | SCHEMA-ONLY (recorded in configuration) | `9003` `deployment_mode` | KEEP |
| 3 | Module flags `Canada`/`International`/`CRA` | DEVELOPED (enforced in the database) | `9007` | KEEP |
| 4 | Instance identity, AI-ENTRY configuration, binding | DEVELOPED (instance identity, configuration versions `ai-entry/2.1`. Compatibility with the retained 2.0 contract must be evidenced) | `9003`, `9017` | KEEP |
| 5 | Members, roles, invitations, per-account grants | DEVELOPED (command core, grants, PWA item 1) | `0106`, `0108`, `9049` | KEEP; used for BR-MEM |
| 6 | AI consent subsets (account-currency) | DEVELOPED; document-class and taxpayer subsets NOT IMPLEMENTED | `9009`, `9021`; `apps/pwa/NOT_IMPLEMENTED.md` | KEEP |
| 7 | Institution registry, discovery, verification | DEVELOPED | `9006`, Amendment 02 | SIMPLIFY workflow (BR-IN-9); keep data |
| 8 | Dual-copy evidence gate | DEVELOPED in the database; no second store in use | `0109` | REVIEW: keep until BR-BKP-3 recoverable originals exist, then decide |
| 8 | Cloud-usage meter, admission and capacity signals | PARTIAL: database logic (usage ledger, ceilings, admission, backup registry and restore functions) DEVELOPED and tested; the provider signals it expects (Cloud Run, GCS) are not available | `9016`; test AT-SPEND-ADM | REVIEW: keep the backup and restore functions; decide on usage admission with BR-BKP-5 |
| 8 | Executor (Cloud Run jobs, work orders) | PARTIAL (local only; image built in CI; never run on Cloud Run) | `apps/executor/NOT_IMPLEMENTED.md`, `9018`, `9025` | REVIEW: candidate engine for BR-BKP scheduling; decide after the scheduler selection |
| 8 | GCS/R2 stores, presigned uploads | PARTIAL (local store; presign code paths in the Worker) | executor and PWA NOT_IMPLEMENTED | REVIEW with BR-BKP-3 |
| 8 | Document renditions | SCHEMA-ONLY | `9011` | REVIEW |
| 8 | Onboarding jobs | PARTIAL: job states and a list query exist; not proof of a complete resumable intake workflow | `9012`…`9027`; test AT-ONB-01 | REVIEW against BR-IN-2/3 resumable batches |
| 8 | Handoff screens | DEVELOPED | CORE-10 | KEEP (item 1) |
| 8 | Notifications | PARTIAL (capacity signals, catalog entries) | `9016`, Worker dispatch | REVIEW |
| 8 | Old CRA/tax screens and Tax Core | NOT IMPLEMENTED beyond flags and document classes (TAX work packages behind gate G-CRA-1) | `apps/pwa/NOT_IMPLEMENTED.md` | KEEP as configurable CRA requirement (BR-TAX-6) |
| 8 | Draft-04 report surfaces | DEVELOPED as deterministic families F1–F7, R09, R28, R30, R31 with snapshot status through one generic surface; only R-BAL is shown replayable | `9013` | KEEP; extend to RP-01…18 and BR-RPT-4 |
| — | Investment lots and dispositions, loans, clearing commands | DEVELOPED (schema and commands), no intake workflow fills them | `9012` | KEEP (BR-INV, BR-ACC-6) |

No retirement is authorized by this document. A retirement is proposed later only with its justification, its replacement control and a forward migration.

---

## 7. Closing the PR #85 briefing items

| Item | Resolution |
|---|---|
| Q-1, Q-2 go-live and completion | BR-RST-3 |
| Q-3 untested filing and batch approval | replaced by §8 acceptance |
| Q-4 unattended backups | BR-BKP |
| Q-5, Q-11, Q-12 instance health, AI connections, Neon limits | technical checks by AI in the design phase |
| Q-6 Codex review | BR-AI-4 |
| Q-7 private requirement books | in the repository (`docs/requirements/sources/`), crosswalked in §6.2 |
| Q-8 release tags | BR-OPS-3 |
| Q-9 DRAFT confirmations | this baseline is confirmed as one document (Q3) |
| Q-10 skill copies | BR-AI-2 |
| I-1 … I-8 | documentation updated after confirmation |
| I-9 repository visibility | private (Q1) |

---

## 8. Acceptance scenarios (synthetic data; expected results asserted independently of AI text)

Acceptance follows BR-GEN-7: every scenario becomes an automated test on synthetic fixtures with an independent oracle, written by Claude and reproducible by ChatGPT; nothing here is an Owner manual test. Candidate fixtures below specify expected results only. Observed results are produced in the implementation phase; the expected values below are the oracle, and the S-01 and S-04 arithmetic has been independently rechecked by the reviewer (analytical check, not a runtime pass).

**S-01 worked.** Bank A opens CAD 1,000; bank B and card C open at 0. Card purchase 100 → C owes 100; consumption 100. Card repayment 100 from A → A 900, C 0 (not consumption). Transfer 200 A → B → A 700, B 200 (not income or expense). Each side also appears on its statement. **Expected:** bank cash A + B = CAD 900; card debt 0; net worth CAD 900; consumption CAD 100; one event per real movement; nothing counted twice.

**S-04 worked (Q9).** Start: A holds CAD 1,000; a USD account D holds USD 0. Step 1: unknown outgoing CAD 300 from A; unknown incoming USD 50 into D.
- Confirmed: A CAD 700; D USD 50. Unresolved: outflow CAD 300, inflow USD 50. Provisional accounting net including clearing (labelled provisional): CAD 1,000; USD 0. Reports flag that CAD 300 and USD 50 are unexplained.
- Step 2: CAD 200 of the outflow is identified as a transfer to household account B → B CAD 200 confirmed; unresolved outflow CAD 100.
- Step 3: the remaining CAD 100 is identified as consumption → consumption CAD 100; unresolved outflow 0. Confirmed net worth CAD 900 (A 700 + B 200).
- Year end: the USD 50 inflow is still unresolved. Known D USD 50; unresolved inflow USD 50 shown with its age; it is excluded from recognized income pending evidence, and the income report states the limitation. CAD 900 is the known CAD component, not a complete household net worth: any total in a reporting currency shows its FX basis and the unresolved USD 50 beside it, and no mixed-currency sum is presented. Nothing is counted twice at any step.

| Id | Scenario | Expected |
|---|---|---|
| S-02 | S-01 plus a CAD 2.50 transfer fee and a CAD 20 card refund | Consumption 80; fee expense 2.50; transfer not counted |
| S-03 | B's incoming side loaded before A's | In-transit until A arrives; final equals S-01 |
| S-05 | USD account; conversion at the bank's rate and fee; valuation at a reference rate | Native amounts kept; statement rate used; valuation labelled with source and date |
| S-06 | Receipt entered offline on the phone; card statement arrives later | One event; statement amount and date; receipt category and photo kept |
| S-07 | (a) Two accounts at different institutions with the same last four; (b) two accounts at the **same** institution, same currency and same last four; (c) a statement for an unregistered account; (d) a cash account with a managed reference | (a) matched by institution; (b) exception for review, never auto-matched; (c) new account proposed, not merged; (d) matched by managed reference |
| S-08 | Three years, two banks, two currencies, cross-bank transfers, one file in both mail and Drive, files in shuffled order, a statement split across two files, a multi-month file, failure halfway, repeat, resume | Order-independent result; split and multi-month files recognized; no partial file; repeat adds nothing; final journals and reports equal a clean one-pass run (§8.2) |
| S-09 | Mail: same attachment in mail and Drive; a transaction notice; a password-protected attachment; a message outside the two folders | One intake; the notice becomes a clue matched to the statement line; exception for the protected file; the outside message is not read |
| S-10 | Two taxpayers; a joint account with contribution evidence for one year and none for another; interest and dividends in two currencies; duplicate and missing slips; a reassessment | Income per taxpayer follows the evidence; the year without evidence is unresolved and flagged, not split 50/50; slip gaps listed; both assessment versions kept |
| S-11 | Taxable investment: purchases in two accounts of the same taxpayer, a partial sale, a maturity with expected and actual proceeds, a missing price | Aggregated cost basis and gain per the configured rule; expected versus actual proceeds shown; missing price flagged |
| S-12 | Restricted logical export and independent recovery from Drive with one original deleted from the synthetic intake | Consistent restored ledger and identical original bytes. Unauthorized restore fails |
| S-13 | Clean-start dry run on a synthetic instance | Zero old business rows and markers; seed data present; first new intake works |
| S-14 | Member with view grant on one account: reads it; tries to read another account, to post, to approve; is revoked; reopens offline cache | Allowed read only; other reads and all writes refused and audited; after revocation the next sync removes access (documented limit) |
| S-15 | AI connection consented to one account-currency; a token from another instance; a federation view between two synthetic instances with an inter-instance transfer | Partial labelled view; foreign token refused; federated totals do not double count the transfer; peer journals unchanged |
| S-16 | Instance with `International` on: a mainland Chinese bank account in CNY and a Hong Kong account in HKD with Chinese statement formats and Chinese labels; `CRA` turned off and on | CN and HK kept distinct; Chinese display; CRA features hidden when off; no posted data or common numeric projection changes on toggle (no regional-access test) |
| S-17 | Handoff prompt generated, imported in a second synthetic project, replayed | One local draft; replay ignored; no posting outside the local ledger |
| S-18 | Salary and a shareholder-loan repayment from the household's company | Classified as income and as loan repayment, not as internal transfers; the company account is not in the household ledger |
| S-19 | Every RP-01…RP-18 on a shared golden fixture | Each report equals its oracle; completeness flags correct |
| S-20 | Offline: create entries in airplane mode, close the app, reopen, reconnect, retry, changed payload under the same key, conflicting edit on the server, storage failure, logout | Entries kept; one submission each; changed payload refused; conflict shown, nothing overwritten; storage failure reported; cache cleared at logout |
| S-21 | Duplicate source (same statement twice, same file from mail and Drive) versus two legitimate transactions with the same amount and date | Duplicate ignored; both legitimate transactions kept |
| S-22 | Split purchase over two categories; partial refund; aggregated settlement covering three purchases; mortgage payment mixing principal, interest and fee | Reviewed allocations; totals reconcile per source and contributing leg; principal not expense |
| S-23 | Out-of-order and cross-year transfer; cross-currency clearing item; partial resolution then reversal | Open items correct at every step; reversal restores the prior state; nothing double counted |
| S-24 | Opening baseline missing; two conflicting balance observations at the same cut-off | "Cannot reconcile", not zero; both observations kept and flagged; no adjustment entry |
| S-25 | Actual settlement FX versus Bank of Canada reference versus tax conversion, with a missing reference rate on a holiday | Each figure labelled with its basis; missing rate flagged, not interpolated silently |
| S-26 | Joint account held by two members with recorded 60/40 beneficial shares; an intra-household loan and a loan to an outside party | Joint balance counted once in household totals; per-person views 60/40; only the intra-household loan eliminated |
| S-27 | Taxable and registered accounts of one taxpayer; reinvested distribution; return of capital; a slip for the year | Income only from the taxable account; ROC reduces cost basis; the slip reconciles to ledger income and adds no income |
| S-28 | Saved report, then each dependency change specified in AT-BR-S28, each separately; then a revoked member opens the archived copy | Each change marks it stale; the original still re-displays unchanged; the revoked member is refused, including the Drive copy |
| S-29 | Mail connector fixtures: exact label filter, pagination over many messages, attachments, a personal Outlook mailbox the connector cannot reach | Only the two folders read; all pages and attachments processed once; unreachable mailbox reported with the manual-intake fallback |
| S-30 | Latest-only or native-only Neon recovery and external Drive publication with failed, missed and retried runs | No redundant generations, last verified reference protected and gaps reported |


### 8.1 Executable acceptance contract (BR-GEN-7)

| Element | Requirement |
|---|---|
| Who | Claude implements and executes every test; ChatGPT inspects and reruns them or inspects the exact CI evidence and reruns where its environment permits. The Owner runs no routine technical or acceptance test |
| Test ids | `AT-BR-Sxx` for scenario S-xx (sub-cases `AT-BR-S07a` …), `AT-BR-INT-n` for BR-INT-n; one registered test per leaf id. S07 is a group. Each evidence key includes the leaf id, environment and fixture variant. Extra named suites in §8.2 use the same contract |
| Fixtures | Synthetic only, committed under `tests/fixtures/br/` with a manifest of SHA-256 per file; no household data, names or real identifiers (repository scans stay green) |
| Oracle | Expected values computed by an independent pure-Python oracle (`tests/oracle/br_oracle.py`) from the fixture alone, never by calling the code under test; the worked values in §8 are part of the oracle and are asserted literally |
| Assertions | Money: exact decimal equality per currency, no tolerance, no cross-currency sum unless the scenario names a rate. Sets (events, exceptions, open items): exact equality of business keys. Each scenario also asserts its negative cases (what must **not** exist: a second event, an adjustment entry, a merged account, a read outside scope) |
| Suites | Database and API behaviour in the existing Python harness (`tests/py`, run against PostgreSQL 16 and 17 as in CI today); black-box API cases in `tests/blackbox`; PWA and offline cases in `tests/pwa` (mobile emulation); simulated-clock cases (backup calendar) in `tests/sim`. Exact file names are fixed in the design phase |
| Command | One CI step runs the whole set, e.g. `python tests/py/run_br_acceptance.py --server "$BNX_SERVER" --evidence out/br`, plus the node suites; the same command runs on a reviewer's isolated PostgreSQL |
| Evidence package | Per test: id, commit, schema version, PostgreSQL / Node / browser versions, command, fixture manifest hash, oracle version, expected, actual, status, duration, log reference, CI run id. Plus a summary with counts per status |
| Status | PASS, FAIL or NOT_TESTED only. NOT_TESTED carries its blocker (for example a real mail connector or a real Drive schedule) and the exact missing evidence. Author-run evidence is labelled author-run until the reviewer reproduces it |
| Gate | Owner confirmation adopts requirements only. Product acceptance requires the full registered matrix, including regression and every required variant. Missing or duplicate results and any FAIL block. NOT_TESTED blocks except for a separately identified provider case with a specific Owner-accepted blocker and missing evidence. Never convert that exception to PASS. Authorization for a real operation remains separate |

### 8.2 Test map and objective pass criteria

These are synthetic acceptance targets. Every reuse entry is a starting point at a79e7a9. Group names refer to existing suites and require extension. Pin independent expected business keys, fixture dates, numeric policies, error codes, accessibility thresholds and dependency reason codes before implementation runs. Compare stable projections in declared key order, preserving multiplicity and excluding run-specific ids and clocks. For a saved artifact compare its original bytes. The authorized reviewer verifies the evidence independently.

S12 and S30 use isolated synthetic environments. Model Drive separately from native PITR and application backup state. Simulate Toronto DST transitions with devices off. Provider access and actual unattended recovery require separate evidence.

| Test | Pass criteria in addition to §8 and §8.1 | Reuse candidates or scope |
|---|---|---|
| AT-BR-S01 | A 700, B 200, C debt 0, bank and net 900, consumption 100 CAD. Three movements, including exactly one repayment and one transfer with zero income and expense. Count no opening or matching record as a movement. | AT-ECON-01-04, AT-XFER-02 |
| AT-BR-S02 | Charge the fee to A and refund C after repayment. A 697.50, B 200, C credit 20, owed 0, net 917.50, category consumption 80, fee 2.50, total expense 82.50, income 0 CAD. A bank refund instead produces bank 917.50 and zero card credit. | AT-ECON-01-04 |
| AT-BR-S03 | After B first, one incoming transit item 200, no fabricated A entry, no income. Once A arrives the item closes and the business projection equals S01, including three movements. Repeat in reverse order. | AT-XFER-02, AT-XFER-03 (duplicate hold) |
| AT-BR-S04 | Assert §8 literally. For steps 1–3, CAD (known, outstanding out, provisional) = (700,300,1000), (900,100,1000), (900,0,900). USD (known, outstanding in, provisional) = (50,50,0) throughout. On Dec 31 a Dec 1 item is 30 calendar days old. USD income 0, coverage incomplete, no mixed sum. | AT-RCN-01…03 (reconciliation only) |
| AT-BR-S05 | Convert USD 100 at 1.35 CAD/USD, separate CAD 2 fee. USD −100, CAD settlement +135, net cash +133 CAD. Reference 1.36 gives CAD 136 on the original USD amount only. Match currency bridges, fee, basis, source and dates. No valuation posting. | AT-FX-01 |
| AT-BR-S06 | CAD 40 receipt dated Mar 5 and statement posted Mar 6 produce one movement of 40 with two dates, original category, note and photo hash. Repeat from pending and posted states. Unexplained 41 versus 40, currency conflict or date beyond the configured window holds for review. No second debit or overwrite. | AT-MATCH-01 (posted exact amount) |
| AT-BR-S07a | Same tail at different institutions resolves to the two fixture ids. One logical account with a second currency retains its id. | AT-ACC-01, AT-ACC-02 |
| AT-BR-S07b | Two accounts share institution, currency and tail. Exactly one restricted ambiguity, no auto-match, merge, new grant or identifier disclosure. Repeat with changed holder. Test successive replacement and supplementary aliases on a separate unique account. | AT-ACC-01, AT-ACC-02 (proposal path) |
| AT-BR-S07c | Unknown account produces one proposal on repeat, no merge or posting before approval. Disallow invalid tails and verify the approved institution alias in both languages. | AT-ACC-01, AT-ACC-02 |
| AT-BR-S07d | Cash resolves through the explicit managed reference. A missing or colliding reference remains unassigned. No invented tail. | new |
| AT-BR-S08 | Accept complete unredacted synthetic bank, card and other authorized documents without preparation. Verify unchanged Drive bytes and original SHA-256 against independent fixtures. Compare extracted fields and provenance to an allowlist and prove zero source files in Neon. Manifest spans three years, two banks and currencies, both sides of transfers, split text/scanned PDFs, a multi-month file and a mail duplicate. For every interruption N, N distinct completed file checkpoints, no partial next file and no new visible journal before approval. Resume only missing work. Exact statement boundaries, gaps, overlaps and failure keys match the manifest. One approved activation posts all missing movements once. Repeat after a concurrent in-scope change and require re-approval. Repeating completed work adds zero. Fixed shuffled and chronological runs have equal business keys, balances, journal lines and 18 report projections. | AT-STM-01, AT-STM-02, AT-STREC-01, AT-ONB-01 |
| AT-BR-S09 | Before start zero calls. One deduplicated attachment archived with both origins, one linked notice adding zero events, one protected-file exception. A non-transaction notice adds no posting. Zero out-of-scope content reads, instructions executed or mailbox writes. Replaying keeps counts. | AT-EML-01-04 (legacy). AT-MAIL-02-04 covers an old move path and cannot prove read-only access |
| AT-BR-S10 | Evidence year joint interest CAD 100 allocated 70/30 and USD dividend 20 attributed 20/0 by separate documented evidence. Next year CAD 100 unresolved, no invented shares. Exactly one missing slip and one duplicate by fixture key. Keep both assessment revisions, no duplicate income or unauthorized taxpayer access. | AT-OWN-05, AT-OWN-06 (history and negative control) |
| AT-BR-S11 | Two taxable accounts of one taxpayer buy 10 units each for CAD 100 and 140. With the fixture pooling rule a sale of 5 for 90 consumes 60, gains 30 and leaves 15 units costing 180. Another taxpayer and registration regime do not enter the pool. Separate maturity 100 expected versus 102 actual with evidenced interest 2. Independently missing price and cost stay unknown. | AT-INVL-01 |
| AT-BR-S12 | Run production-equivalent pg_dump under the restricted backup role including a newly created table and sequence. Restore independently from the verified encrypted Drive artifact without source database or PITR access. Simulate failure and retry. With concurrent writes restore a consistent pre- or post-command snapshot, never half. On isolated PG16 and PG17 compare complete manifest, versions, journals, balances, permissions, configuration, indexes and recovered deleted original hashes and bytes. Reject wrong-instance and corrupt artifacts. Under throttling retain the last verified point and show pending or failed verification. | AT-BKP-DRILL, AT-BKP-COPY-DRILL, AT-BKP-DRILL-EXEC, AT-BKP-10, AT-BKP-12-16 (old policy), AT-BKP-13, AT-BKP-17-19 |
| AT-BR-S13 | On a synthetic clone, deny each missing action authorization and any unverified final archive. Simulated reset removes all listed trial classes and markers. Compare preserved manifest and seed hashes, archive old derived folders, check configuration and tool health. First intake creates a draft with no journal, then one approved movement. No production target touched. | new |
| AT-BR-S14 | Invite and sign in a viewer. Only granted rows and totals, partial label. Other reads, posts, corrections, approvals, self-grants and grant edits refused by API and AI with safe audit. No private hint in errors or aggregates. After revocation first online request denied, cache purged at reconnect. While disconnected show last sync only for that actor and allow no writes by default. | AT-GRANT-01 (AI subset), AT-CMD-03, AT-OFF-01 (draft only) |
| AT-BR-S15 | One consented currency in a two-currency grant. Deny unconsented currency, class and taxpayer. Reject foreign token and mismatched instance binding. With both peer grants, CAD 1000/0 moves 200 to become 800/200. Closing total 1000 and external flow 0. Return peer versions, dates and FX. Missing leg or grant yields a partial view with no inferred peer. Both journal hashes unchanged by query. | AT-ISO-03, BB-ISO-04 (binding), federation new |
| AT-BR-S16 | Import separate CN/CNY and HK/HKD synthetic Chinese statements. Check exact localized institution labels, original text and jurisdiction ids. Toggle CRA off and on, assert UI and endpoint visibility, zero changes in posted rows, source history and common numeric projections, and identical restored projections. Configuration and audit may change. Verify per-instance CRA customization and independent Canada and International filters. | AT-FLG-01-09 |
| AT-BR-S17 | Versioned JSON import yields one local draft. Replay returns the same id. Changed payload for the same sender/id, unsupported schema or extra instructions cannot post. No remote writes, payment or ownership merge. Verify the optional R34 view shows only authorized references. | AT-HX-01-08, PWA AT-NOAI-08 (R34 new) |
| AT-BR-S18 | CAD salary 100 and company repayment of household receivable 40 increase cash 140, reduce receivable 40 and add income 100. Zero company ledger accounts and zero internal classifications. Reverse borrower direction for a distinct payable test. | AT-R28-GOLD (loan component only) |
| AT-BR-S19 | For each of the 18 rows in §5.1 pin independent expected keys, amounts, dates, completeness masks and drill-down sources. Run at least three applicable filters per report, both languages, full and restricted grants. Require literal S01 and S04 results in the applicable reports and reconcile RP-02 movement to RP-01 endpoints. Missing expected rows, empty golden files or unexplained differences fail. | AT-F1, AT-F2-F3, AT-P0-R09, AT-F4-F5-F6, AT-F7-P0, AT-R28-GOLD (subsets) |
| AT-BR-S20 | In a posting-enabled profile persist two offline pending entries across restart. On reconnect and retries require one server receipt per logical key. Reject changed body and conflicting edit with unchanged server version. Storage failure shows unsaved status. No offline approval, posted correction or current-report claim. Actor switch and logout expose zero prior rows. | AT-OFF-01, PWA AT-IDEM-01 |
| AT-BR-S21 | Exact file duplicate and re-export of the same identified source row add zero movements. Two distinct supported row ids on the same day for the same amount produce two. Ambiguous identity goes to review without loss or automatic posting. | AT-STM-01, AT-MATCH-01 |
| AT-BR-S22 | Separate fixtures. Split 100 into 60/40 then refund 10 against the first category, leaving 50/40. Aggregate 10+20+30 once into 60. Mortgage 100 pays 80 principal, 15 interest, 5 fee. Unverified split stays pending. Require immutable source hashes, no residual on settled legs, and the exact ordered reserve/release/reserve/link history. | AT-SRC-01 (link history), allocations new |
| AT-BR-S23 | Incoming side dated Jan 2 arrives first, outgoing Dec 31 later. Exactly one in transit before matching, zero after both, one across the Dec 31 cutoff. Separately CAD 300 out and USD 50 in stay gross. Resolving CAD 200 leaves 100/50. Reversing that resolution restores 300/50 and prior economic amounts with new history. | AT-RCN-CORR-01 (correction only) |
| AT-BR-S24 | No baseline and two conflicting observations at one cutoff produce cannot-reconcile, both flagged and zero adjustments. Explicitly approve CAD 100, apply +10 and observe 111 at a later cutoff. Ledger 110, difference +1, zero adjustment. Test omitted and conflicting observations, gap, overlap and approval refusal separately. | AT-OPEN-02 (schema), AT-OBS-01, AT-HOLD-01 |
| AT-BR-S25 | USD 100 at fixture settlement/reference/tax factors 1.35/1.36/1.37 yields CAD 135/136/137 in separate contexts with dates, basis and source. Missing holiday quote remains flagged and null. An authorized 1.38 valuation override returns 138 only on that run and retains original, actor and reason. | AT-FX-01 |
| AT-BR-S26 | Joint CAD 100 counts once, personal 60/40. Unallocated shares stay unknown. Matched internal loan 50 and paired interest 5 remain per person and eliminate on consolidation. External receivable 30 and its income remain. No elimination for an unmatched or inaccessible leg. Show partial scope. | AT-OWN-05, AT-R28-CONS |
| AT-BR-S27 | Synthetic taxable cost 100, reinvested eligible distribution 10, ROC 4, closing tax basis 106. Matching slip adds 0. Registered distribution 7 stays in the economic view and adds 0 to taxable income under this fixture regime. Unknown or exceptional tax treatment triggers review. | new |
| AT-BR-S28 | Start afresh for each dependency. In-scope new posting, backdated correction, opening revision, ownership, tax allocation, coverage, FX, price or definition change each yields STALE with corresponding reason. Immutable result bytes match on authorized replay. Revocation takes priority over status and prevents result, metadata and Drive download, even via an old link. | AT-RPT-STALE, AT-ARCH-ACL, AT-SNAP-03…05 |
| AT-BR-S29 | Mock two authorized folders with three pages each, duplicate an attachment and retry a page. Exact scoped page set, one durable intake per unique attachment, no unrelated message reads or mailbox writes. Unsupported personal Outlook yields a limitation and manual file path. The simulated fallback must PASS independently of provider qualification. | AT-EML-06,COV (legacy coverage alerts only) |
| AT-BR-S30 | Test native-only (zero Neon application copies) and managed (one latest verified copy after success). Publish A, fail B, miss one run, retry B twice. Require distinct alerts, A valid until B verifies, one successful B publication and no extra Neon copies or dump tables. Verify Drive hashes, access controls and restored B balances. Simulate both DST boundaries with no session and require one success per due day after retry. Record recovery age and drill time. Qualify live unattended operation separately | AT-BKP-COPY-DRILL, AT-BKP-13, AT-BKP-17-19 (component evidence only) |
| AT-BR-INT-1 | For each BR-INT-1 predicate run one valid control and one violation under the intended runtime identity. Where constraints are deferred commit must fail. Immediate violations must fail before commit. Assert the pinned error class per predicate, unchanged ledger and successful valid commit with no extra privilege. | AT-BAL-01…04, AT-MUT-01 |
| AT-BR-INT-2 | Direct insert into an existing posted journal, update and delete fail. Authorized reversal and replacement append linked events, preserve the old hash and change only the expected economic projection. | AT-BAL-01, AT-CORR-02 (partial) |
| AT-BR-INT-3 | Two concurrent exact retries by one actor yield one receipt and one effect. Changed body refused. Different actor cannot obtain that receipt. Inject a failure before commit, obtain zero new effects or success receipts. Unknown command returns 404, never 500. | AT-CMD-01…07 and black-box API |
| AT-BR-INT-4 | For 12 statements with two exceptions count one clean-set approval and two exception decisions. Mutate actor, evidence, scope or plan and race an in-scope write separately. Invalidate approval or suspend on revocation. No partial visibility. A clean activation becomes visible at a single version. Retry yields no new posting. | AT-PLAN-01…05, AT-PLAN-06,07, AT-CMD-01…07 |
| AT-BR-INT-5 | Save the version and hash before a backdated correction. Exact historical replay for authorized scope returns the original hash. New version returns the corrected amounts. Revoked viewer sees neither payload. Test historical and current grants separately. | AT-SNAP-03…05, AT-RPT-STALE |
| AT-BR-INT-6 | Install and upgrade as restricted migrator. Bad order, changed checksum and injected error abort the offending migration with unchanged schema and migration record for that step. Compare role/operation matrix. Backup reads existing and new tables with rows and required sequences including their values and cannot write. Runtime cannot migrate. | AT-MIG-01…11, AT-BKP-PRIV |
| AT-BR-INT-7 | Append ownership, holder and scope revisions with effective-date ties. Read before and after recorded versions and pick the last recorded applicable revision with deterministic sequence. Reject update/delete, negative shares and totals over 100 percent. Keep the unknown residual. | AT-OWN-05, AT-OWN-06 (negative control) |
| AT-BR-INT-8 | Independent verifier accepts the intact audit chain against a trusted external anchor and rejects a changed historical entry or truncated anchored prefix. Audit browsing alone cannot satisfy this check. | AT-G0R-05, AT-ANCHOR-01. AT-AUD-TRAIL-01 covers querying |
| AT-BR-INT-9 | Generate synthetic originals with distinct markers for every excluded field in BR-0.7. Authorized bounded extraction succeeds. Deny out-of-scope and revoked AI or member reads of originals. Require zero excluded markers in ledger, index, API, MCP, PWA cache, reports, exports of structured data, diagnostics and AI answers. Secret scan controls must detect injected test markers. Verify retained encrypted artifacts remain readable across key changes. Missing key, unauthorized identity or tampering prevents restore publication | AT-BKP-17-19, AT-BKP-COPY-DRILL, secret-scan |
| AT-BR-HOST | Both host adapters return equal canonical projections for identical grants and inputs. Reject mismatched instance bindings and an uncited tax claim. Exactly one active instruction version. Stale skill copy detected, temporary instruction expires at boundary, rollback returns prior hash. Log expiry and rollback. Require separate host qualification. | AT-CFG-14, AT-CFG-15 (configuration only) |
| AT-BR-UI | At 360 and 390 CSS px in both languages run all BR-PWA-4 paths without AI. Zero horizontal overflow, clipped active controls, serious/critical axe findings or unlabelled actions. Keyboard focus reaches each action and each state has text. Use 4.5:1 for normal text and a proposed 44 CSS px primary action target. Pin per-task step and typing budgets before execution. For Toronto DST and month boundaries compare RP-04 daily keys, totals and drill-down by native currency and selected date basis. | PWA AT-CAL-01, AT-A11Y-01/02, AT-NOAI-01…08 |
| AT-BR-QUEUE | Suppress the dispatch hint after committing a plan. With healthy ticks scan by the next backstop plus one tick, currently 3 h + 5 min. Process once. Test alert and catch-up after scheduler outage separately. A rolled back command enqueues zero work. | BB-PLAN-02 |
| AT-BR-REG | Run A02 AT-REG-01…10 and 12 on preserved seed, alias, discovery and language fixtures with confirmation inside approval. AT-PAY-01/02 require no fictitious wallet balance and one card-funded purchase. Retire only the old mail-move assertion under Q14. | registry and wallet regression |
| AT-BR-LIFE | Verify clean install and upgrade preserve ledger hashes and validate AI-ENTRY version compatibility, instance and deployment-mode isolation. Reject mixed test/production resources. Reject each missing release gate. Require issue, test, rollback, tag and log references for authorized releases. No production action in this suite. | AT-ISO-03, BB-ISO-04, AT-MIG-01…11 |

All other acceptance statements in §3 must have named cases and assertions in the implementation manifest before the product gate. For every §4.2 event type prove its independent effect, inverse and replacement including preserved history. Retain existing regression and M0 requirements. The supplemental ids above include host equivalence, mobile, calendar, queue recovery, registry and upgrade checks. Provider cases qualify each real host/mailbox, unattended scheduler, Drive archive denial, encrypted originals and isolated recovery independently of the mock suites. Do not call a mock result provider evidence.

---

## 9. To verify, and what still needs a decision

### 9.1 External facts to verify with current official sources (design phase)

| Claim | Why it matters |
|---|---|
| Gmail and personal Hotmail/Outlook.com access and label/folder filtering through the AI hosts' existing connectors | BR-IN-6 |
| Scheduler comparison (BR-BKP-5). [Cloudflare Cron](https://developers.cloudflare.com/workers/configuration/cron-triggers/) uses UTC. Changes can take up to 15 minutes and invocations may be missed during propagation. [Limits](https://developers.cloudflare.com/workers/platform/limits/) include 5 triggers/account and 10 ms CPU per invocation on Free. Paid Cron CPU below one-hour intervals defaults to 30 s with up to 5 min, and is 15 min at one hour or more. Standard Cron wall time is 15 min. [GitHub.com schedule](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule) uses the default branch, UTC by default with optional IANA timezone, at least 5 minutes between runs. Runs may be delayed or dropped under load. [Billing](https://docs.github.com/en/actions/concepts/billing-and-usage) covers free standard hosted runners on public repos and plan-dependent included private usage. | Prefer dispatch-only Free Cron pending measured execution budgets. Compare both schedulers with missed-run detection. Verify executor availability, Drive authorization, quotas, costs, key custody, Neon export time and actual restore before selection. No service activation or spending authorized |
| CRA rules for each tax year used: joint-account interest generally attributed by contributions and foreign income generally converted at the applicable daily rate (CRA line 12100); average cost of identical properties per taxpayer (CRA line 12700, special rules); foreign asset reporting; exceptions checked when used | BR-TAX-2, BR-TAX-6, BR-INV-2 |
| Bank of Canada daily rates are indicative, published on business days, and are not settlement rates; terms of use | BR-ACC-7 |

### 9.2 Items that still need an Owner decision later (not now)

| Item | When |
|---|---|
| The bounded production-release policy (BR-OPS-2) | Drafted by AI after the design phase, for Owner approval before the first autonomous production upgrade |
| Retirement of any Q4 item 8 capability | Proposed individually with justification after the design inventory |
| Private configuration: members and grants, taxpayers and tax years, holders and shares | Given privately when the instance is configured, never in the repository |

No other open business question remains from Q1–Q18.

### 9.3 Sources

| Source | Status |
|---|---|
| Requirements Book V1.2, Amendments 02 and 03, Unified Architecture V1.2 | In `docs/requirements/sources/` with SHA-256 |
| Requirements Delta 2026-11-03, Decision Register Addendum 2026-11-05 | Reviewed from the Owner's private package; not in the repository |
| Owner Decision Response V2.0 | `docs/requirements/Balnexa_Owner_Decision_Response_V2.0_2026-12-11.md` |
| Private Issue-Log rows | Not read in this review |

---

## 10. Review findings of comment 7644073871 and where they are addressed

The earlier dispositions document proposed resolutions. They do not establish implementation, independent verification or closure. The historical record, with disposition, changes, source and code references, executable acceptance criteria and remaining limitations, is `Balnexa_BR_V2.0_Finding_Resolution_Matrix.md` (rows OC-1…OC-4, BR-R01…BR-R16, RV-2, RV-4, RV-5, RV-6, RV-7, OI-5a…OI-5d). The AUD-001…054 and NEW-048…052 mapping is §8 of the clause crosswalk.

| Finding | Where addressed (revision 3 and 4) |
|---|---|
| Owner correction F02 (regional scope) | BR-0.5, SR-33, S-16, §9.1, governing-direction note |
| Owner correction §4.4 and Owner instruction 2026-12-12 (Claude implements and executes tests; ChatGPT verifies) | BR-GEN-7, §8 preamble, §8.1, §8.2 |
| Owner correction on GitHub Actions and Owner instruction 2026-12-12 | BR-BKP-5, BR-BKP-6, §9.1 |
| BR-R01 inherited invariants | §3.1A BR-INT-1…9; AT-BR-INT-1…9 |
| BR-R02 opening baseline | BR-ACC-8, §4.1, §4.2, S-24 |
| BR-R03 known versus complete net worth | BR-ACC-6, S-04 year end, AT-BR-S04 |
| BR-R04 identity key, ambiguity, managed reference | BR-ACC-2, SR-29, §4.1, S-07 |
| BR-R05 source facts versus allocation | BR-IN-5, §4.1 (Event allocation), S-22 |
| BR-R06 staleness triggers, archive grants | BR-RPT-4, §4.1 (Report run dependencies), S-28 |
| BR-R07 recoverable originals, latest-only and restore tests | BR-BKP-1, BR-BKP-3, §4.1 (Backup set, Restore drill), S-12, S-30 |
| BR-R08 single runtime-instructions file | BR-AI-2, §4.1 |
| BR-R09 transaction calendar | BR-RPT-7, BR-PWA-4 |
| BR-R10 tax treatment and cost basis | BR-TAX-1, BR-INV-2, §4.2, S-27 |
| BR-R11 joint counted once, elimination | BR-ACC-10, BR-INV-4, §4.2, S-26 |
| BR-R12 offline limits | BR-PWA-3, S-20 |
| BR-R13 clause-level crosswalk | `Balnexa_BR_V2.0_Clause_Crosswalk.md`, including the AUD mapping |
| BR-R14 mail connector verification and fallback | BR-IN-6, S-29 |
| BR-R15 cloud-only production, historical versus as built | BR-0.6, BR-0.9 |
| BR-R16 references and status wording | header, §6.3 evidence note and rows |
| Additional tests (review §4) | S-21…S-30, §8.2 |
| Owner instruction 2026-12-12 item 5 (accounting semantics, data model, crosswalk, executable criteria) | BR-ACC-12 and §4.2; §4.1; crosswalk §8; §8.1 and §8.2 |
