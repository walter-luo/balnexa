# Balnexa — Owner Decision Response to Business Requirements V2.0

**Date:** 2026-12-11 (America/Toronto)  
**Status:** Owner-confirmed questionnaire responses, consolidated for Claude; not a confirmed final BR baseline or authorization to deploy.  
**Scope:** PR #85, Q1–Q18 and associated default settings.  
**Audience:** Claude, Balnexa implementation author.

## 1. Authority and latest corrections

The Owner accepts the independent reviewer's recommendations for Q1–Q18, subject to these explicit corrections, which take precedence over earlier recommendations:

- **Q2:** Household members must be able to sign in to the PWA and query authorized information. Do not reduce the system to a single-login product.
- **Q4:** Retain items **1, 2, 3, 4, 5 and 6**. Apply the reviewer's earlier recommendations to items **7 and 8**. Preserve already developed functionality rather than remove it merely to simplify the design.
- **Product scope:** Support an international edition, use in China, and configurable/customized CRA functionality. Retain the independent per-household instance model; these requirements do not authorize a shared multi-household ledger.

The answers below are business decisions. Claude shall determine implementation details within the approved scope, test them, and incorporate them into a single coherent revised Business Requirements document. Do not re-ask settled questions. Unspecified personal data, account scopes, tax years, retention mechanics and technical capabilities must not be invented.

## 2. Consolidated answers

### Q1 — Product scope, repository and Issue-Log

**Decision: A, subject to the retained capabilities in Q4.**

- Keep the repository private and the code generic and reusable for independently deployed household instances.
- Do not build a centrally hosted multi-household SaaS ledger. Retained cross-instance/federation and deployment-mode capabilities must not violate household isolation.
- Use private GitHub Issues as the canonical engineering Issue-Log, linked to changes, tests and releases. Keep household-private evidence in its authorized private storage; repository issues contain generic descriptions and safe references only.
- Do not maintain a redundant engineering issue tracker. Historical records remain available.

> **Amended by the Owner on 2026-12-16.** The repository is made public. "Keep the repository private" and "private" GitHub Issues above are superseded; the Issue-Log is the repository's (now public) GitHub Issues, still with generic descriptions and safe references only. See BR V2.1 §11.5.

### Q2 — Household members and PWA access

**Decision: Modified A — support household-member sign-in and read-only PWA queries.**

- The Owner remains the principal operator. Household members may sign in using supported platform authentication and query information within their authorized scope.
- Retain existing member, invitation, role and account-grant capabilities under Q4. Do not remove them or conflate membership with asset ownership, account holdership or taxpayer identity.
- Household-member query access is required. Do not infer that a member is permitted to post, approve, modify or administer financial data merely because the member can sign in. Apply explicit grants; deny unauthorized access and writes.
- Keep administration proportionate to household use; reuse existing mechanisms and platform controls rather than introduce a new standalone security product or enterprise governance system.
- Exact member identities and grants are private operational configuration, not repository requirements data.

### Q3 — Authority of the V2.0 requirements

**Decision: A, with change control.**

- Once the revised BR V2.0 is explicitly confirmed, it becomes the consolidated business requirements baseline.
- Preserve prior Requirements Books, amendments, Owner decisions and R0 history unchanged; provide an explicit KEEP/CHANGE/MERGE/DEFER/REMOVE crosswalk with reasons.
- Runtime instructions and skills may evolve within approved policy, but cannot silently alter business requirements, accounting semantics or authorization boundaries.
- Later material changes require versioned, traceable Owner decisions. This response does not itself freeze the architecture or approve implementation results.

### Q4 — Existing capabilities and simplification

**Decision: Modified A — retain items 1–6; apply the reviewer's recommendations to items 7–8.**

| Item | Original questionnaire capability | Owner disposition | Required treatment |
|---|---|---|---|
| 1 | Cross-project handoff (prompt/JSON, C-05) and R34 cross-project correlation | **KEEP** | Retain existing capability; preserve project boundaries and authorized external-ledger references. Do not merge separate financial ownership or initiate money movement. |
| 2 | Cross-instance read-only federation and deployment-mode distinctions | **KEEP** | Preserve existing functionality and explicit instance isolation. Federation is read-only and authorized; it is not a central shared ledger. |
| 3 | Canada / International / CRA module flags | **KEEP** | Retain configurable modules. Support international deployment/use, including China, and customizable CRA functionality. Jurisdiction, native currency and tax rules remain explicit data/configuration dimensions. |
| 4 | Multi-instance AI-ENTRY 2.0 contract, instance binding and isolation invariants | **KEEP** | Preserve existing contract and capabilities, including correct instance binding. Do not remove the contract merely to reduce document or workflow complexity. |
| 5 | Member roles, invitations and per-account grants | **KEEP** | Retain existing capabilities; use them to support Q2 household-member PWA queries with authorized visibility. |
| 6 | Per-account/per-currency AI consent subsets | **KEEP** | Preserve existing consent and authorization capability; do not replace it with unrestricted AI access. Keep routine operation as simple as possible within the configured grants. |
| 7 | Institution registration and verification workflow | **SIMPLIFY** | Use stable institution identifiers, names and aliases. AI proposes institutions from source documents; confirmation may be included in batch review. Avoid unnecessary registry bureaucracy; preserve data quality and existing useful capabilities. |
| 8 | Dual-copy evidence gate, cloud usage metering, Executor/Cloud Run, GCS/R2, presigned uploads, document renditions, onboarding jobs, handoff screens, notifications, old CRA/tax screens and Draft-04 report surfaces | **REVIEW INDIVIDUALLY** | Do not delete the whole group. Preserve developed and useful capabilities; evaluate redundant or obsolete implementations against actual replacement capability. Propose retirement only where justified and traceable, with equivalent required integrity, recovery and operational controls established first. Retain CRA customization and cross-project functionality per items 1–6. |

**International and China scope:** Keep the application reusable across jurisdictions and capable of Chinese-language use, relevant currencies and institution formats. Support configuration of applicable jurisdiction-specific functionality, including CRA features for Canadian tax use. Actual availability of existing cloud platforms, AI hosts, connectors and PWA access in China must be verified for the intended environment; no claim of proven regional access or new hosting approval is made. No new paid product or alternative deployment architecture is authorized by this decision.

**Implementation boundary:** KEEP means the capability must remain in the requirements and existing implementation must be preserved where present. It does not establish that every legacy feature is implemented, operational, deployed or approved for activation. Inventory actual code, dependencies, tests and usage. Avoid a gratuitous rewrite. Never edit applied migration history; use forward migration or a versioned clean installer when appropriate. No destructive retirement or cloud change is authorized here.

### Q5 — Posting approval

**Decision: A — batch confirmation with individual exception handling.**

AI prepares batches, matches accounts and sources, detects duplicates, classifies entries, validates accounting and reconciles coverage/balances. The Owner or an explicitly authorized approver reviews a compact summary and approves clean items together. Exceptions are resolved individually. Approval binds to the exact batch version and scope; material changes invalidate it. Posting remains atomic, idempotent, deterministic and auditable. Corrections preserve history. No unrestricted AI posting.

### Q6 — Second AI reviewer

**Decision: A — optional, on demand.**

Use the primary AI for daily work. Use an independent AI reviewer when requested and for significant requirements/design reviews, complex financial cases or important releases as appropriate. A second AI verdict is not a routine posting prerequisite. Retain existing review capability where developed; automated accounting validation and regression tests remain mandatory.

### Q7 — Holders, taxpayers and corporate boundaries

**Decision: Modified A.**

- Support individual and Joint holdings. Distinguish registered account holder, actual/beneficial asset ownership and tax attribution; these need not be identical. Preserve existing relevant ownership functionality rather than discard it.
- Record known shares, effective dates where needed and supporting evidence. Unknown allocation remains unknown; never automatically assume 50/50.
- Corporate accounts remain outside the household ledger. Household-to-company movements are classified according to their actual nature (for example salary, dividends, receivable/payable or loan repayment), not automatically as internal transfers.
- Retained cross-project correlation can reference separately authorized external records without merging books.
- Do not request or commit private names, account identifiers or actual shares to the repository. Actual household member and taxpayer configuration remains private.

### Q8 — Runtime instructions and skills

**Decision: A.**

AI may maintain routine workflow instructions, skills, format/institution support, issue records and defect fixes within established business policy. Record version, rationale, issue reference, tests and temporary-instruction expiry or termination conditions. Preserve rollback/history and precedence. Changes to business requirements, financial semantics, privacy policy, tax interpretation policy, destructive operations, costs or production authority require Owner approval under the applicable gates. Publishing or deploying to external/production systems is governed by Q18 and existing authorization boundaries.

### Q9 — Unresolved funds (clearing/suspense)

**Decision: Modified A — separate provisional accounting balances from confirmed financial positions.**

Use **Unresolved Funds** (Chinese UI label: 待明确资金) as the business name and **Clearing Account** as the internal type. Support incoming and outgoing items, currency-safe sub-balances, provenance, age, partial/full resolution, matching, reversals and corrections.

Do not recognize an unexplained outgoing movement as a confirmed asset, or an unexplained incoming movement as a confirmed liability, merely because its balancing entry is in clearing. Show:

1. Confirmed assets, liabilities and net position based on available evidence;
2. Outstanding unresolved inflows and outflows, separately by currency;
3. A clearly labeled provisional accounting net amount including clearing, where useful;
4. The completeness/uncertainty impact on net worth, income, expenses and reconciliation.

Example: CAD 1,000 cash less CAD 200 unresolved outgoing movement leaves CAD 800 known bank cash. The CAD 200 clearing debit is not proof of another asset. If later confirmed as consumption, net worth is CAD 800; if confirmed as a transfer to another household-owned account, the consolidated net worth may remain CAD 1,000. Do not double count on resolution or misstate provisional results as final.

### Q10 — Report catalog

**Decision: A — 18 primary business reports, with the enhancements below.**

| ID | Report | Required scope |
|---|---|---|
| RP-01 | Net worth / balance sheet | Assets, liabilities, ownership, as-of valuation, separately disclosed unresolved funds |
| RP-02 | Net worth trend | Monthly/annual trends and explainable changes |
| RP-03 | Account balances | Institution, holder, account and currency; ledger versus source observations |
| RP-04 | Transactions | Search, filters, economic event types, sources and corrections |
| RP-05 | Income and expense | Period totals and monthly/annual comparisons |
| RP-06 | Income by source | Income types, source, holder and comparisons |
| RP-07 | Spending by category | Category hierarchy, payees and comparisons |
| RP-08 | Cash flow | Operating, investing and financing flows; internal transfer treatment |
| RP-09 | Credit cards | Balances, payments, interest, fees, due dates; optional annual-fee qualification, charges and waivers |
| RP-10 | Investment holdings | Units, cost, market value, allocation and valuation quality |
| RP-11 | Investment performance | Contributions/withdrawals, income, realized/unrealized returns, FX, maturity dates and expected/actual redemption proceeds |
| RP-12 | Loans and mortgages | Principal, interest, balances, maturity and intra-household elimination |
| RP-13 | Currency position | Native and reporting currencies, rates and FX effects |
| RP-14 | Statement coverage and reconciliation | Coverage, missing/overlapping statements, matching and exceptions |
| RP-15 | Unresolved funds | Open items, age, resolution and impact on reports |
| RP-16 | Annual banking and investment income for tax | Taxpayer, institution, account, currency, jurisdiction, income, withholding and slip reconciliation |
| RP-17 | Annual tax summary | Taxpayer/year summaries, evidence-supported deductions, credits and carry-forwards |
| RP-18 | Review and evidence trace | Review queue, source lineage, corrections and reproducible report results |

**RP-19 Budget vs actual:** Defer new development. Preserve existing developed capabilities under Q4 rather than require their deletion.

The 18 reports are business query/calculation definitions, not 18 mandatory bespoke PWA screens. Reuse deterministic Query Core, generic components and AI report composition. Preserve retained R34 cross-project correlation as an identifiable authorized view or existing optional capability, and explicitly map all legacy R01–R34 requirements to their dispositions. It must not be silently removed from the baseline because it is not a separate primary RP report. Maintain useful controls, saved report inputs/results/versions, current access checks and stale/partial/estimated flags.

### Q11 — Tax scope and attribution

**Decision: Modified A, consistent with configurable international and CRA scope.**

Support Canadian federal and Ontario personal-tax knowledge, including foreign income, foreign asset information and withholding where applicable. Allow CRA functionality to be customized for relevant instances; support international jurisdiction data without assuming every instance uses Canadian tax rules.

Distinguish legal ownership, beneficial ownership and tax allocation. For Canadian joint-account interest, use evidence of contributions and applicable attribution rules rather than an arbitrary Owner-selected split. Record allocation basis, applicable tax year, source evidence and uncertainty; require review for unresolved cases. Verify official rules for the applicable jurisdiction and year when used. Do not hard-code changing tax obligations. Actual taxpayers and starting years remain private configuration, not inferred decisions.

Reference for implementation verification: [CRA — Line 12100: Interest and other investment income](https://www.canada.ca/en/revenue-agency/services/tax/individuals/topics/about-your-tax-return/tax-return/completing-a-tax-return/personal-income/line-12100-interest-other-investment-income.html).

### Q12 — Investments and loans

**Decision: A, with supplements.**

Track holdings, units, invested/withdrawn principal, purchase/redemption, statement-supported market value, income, realized/unrealized results, FX, simple period performance with a defined method, maturity and expected/actual proceeds. Support cost basis and capital gain/loss calculations for applicable taxable holdings, including identical-property aggregation across accounts of the same taxpayer where required. Retain already-developed investment detail; no requirement to build a professional daily trading platform.

For loans and mortgages, track balances, principal, interest, maturity and confirmed terms. Unknown terms remain unverified, not zero. Show intra-household loans per person and eliminate internal balances in consolidated household totals. Use evidence-supported data and flag missing costs, terms and valuations.

### Q13 — Annual tax knowledge

**Decision: A.**

Maintain versioned annual Tax Knowledge by taxpayer, tax year and jurisdiction. Index returns, assessments/reassessments, slips, receipts and relevant ledger evidence. Reconcile tax slips and transaction-level income; summarize evidence-supported deductions, credits, contribution/room information and carry-forwards when applicable. Support annual comparisons and informational financial/tax analysis with current official rules, assumptions, uncertainty and source references. Preserve historical versions and distinguish recorded facts from projections. No automatic filing or new official-form-filling requirement. Do not delete existing CRA functionality indiscriminately; customize it under Q4.

### Q14 — Banking mail

**Decision: A + A + attachment archiving.**

- Read only the authorized Gmail and Hotmail/Outlook folders/labels `@Banking` and `@Banking International` on user-initiated intake. Optional reminders are acceptable; no mandatory daily AI task.
- Treat transaction notices as reconciliation clues, not automatic independent postings. Preserve relevant non-transaction financial notices such as maturity, interest-rate and fee changes as knowledge where useful.
- Archive relevant attachments in a designated managed mail-intake folder; retain source message/attachment references and hashes. Deduplicate across mail and Drive and repeated executions.
- Do not send, move, modify or delete mail, or scan unrelated folders. Respect original intake storage boundaries.
- Verify actual supported Gmail and personal Hotmail/Outlook connector capabilities and label/folder filtering. Report limitations honestly; do not introduce bespoke credentials or an unapproved paid service.

### Q15 — Offline PWA

**Decision: A.**

Support useful offline operation: viewing previously synchronized authorized account/transaction/report data, creating manual entries and editing pending local records and unresolved-funds notes. Persist pending records across app closure; synchronize on reconnect using idempotent commands and server validation. Distinguish cached/stale data and pending/failed/synced states; show last synchronization time. Surface conflicts rather than overwrite silently.

Batch confirmation, corrections to posted entries and generation of current authoritative reports require online server state. Household-member offline access must respect the member's authorized query scope and documented cache/revocation limitations. Use mature standard browser/PWA capabilities, mobile-first interaction, concise bilingual labels, touch controls and minimal typing. Test airplane mode, restart, retry, conflict and relevant mobile configurations. Do not claim AI-host-dependent functions work offline.

### Q16 — Scheduled backup and recovery

**Decision: Accept the retention schedule and business requirements; delegate implementation choice to Claude.**

| Frequency | Logical retention points |
|---|---:|
| Daily | 7 |
| Weekly | 5 |
| Monthly | 12 |
| Yearly | 7 |
| Total | 31 |

Use America/Toronto scheduling, with daily backup during the early morning. Logical retention points may share a valid recoverable backup artifact where safe; rotation must never remove a required last-good point.

- Google Drive is the required backup destination. Backups must run with all Owner devices and AI sessions closed.
- Include the database, reconstruction configuration, runtime instructions, skills, document index, tax knowledge and other required recovery metadata. Ensure actual recoverability of source originals, not merely existence/hash checks. A SHA-256 digest cannot recreate a lost file.
- Preserve required encryption, independent recovery capability, restore verification, status, failure reporting, safe retries and periodic automated restore drills. Retain existing relevant backup/evidence capabilities under Q4.
- The choice of Cloudflare Cron, GitHub Actions or another suitable existing supported scheduler is an engineering decision. Verify the actual export method, execution/resource limits, Drive authorization, key handling, retention, costs, failure modes and full restore before selecting it. Neon point-in-time recovery may supplement, but not replace, independent recoverability.
- No new paid service, billing change, cloud provisioning or production backup activation is authorized here.

### Q17 — Clean start before go-live

**Decision: A.**

Design and test a clean installer/reset on a synthetic instance. Before an authorized real reset, create and verify a final encrypted recoverable archive. Clear old trial business data (accounts, discovered institution records as appropriate, balances, statements, transactions, drafts, reconciliation, report snapshots, import/mail markers and derived business indices). Preserve originals, approved requirements, generic code, migrations, reference/category seed data, skills, runtime instructions, Issue-Log and historical backups. Archive old managed derived folders rather than destroy source evidence. Reinitialize from the Owner's newly supplied source files.

Demonstrate zero residual old business rows or processed markers, valid configuration, working tools and successful fresh intake. Actual archive moves, deletion/reset, production deployment and first real-data intake each require their own applicable authorization. This answer is not permission to execute them.

### Q18 — Releases and production upgrades

**Decision: Modified A — proportionate, tiered authorization.**

AI is responsible for routine maintenance, fixes, tests, documentation, release preparation and upgrade verification. Routine production upgrades may become autonomous only after an explicit bounded production-release policy is approved. Within that policy require full applicable regression tests, verified pre-upgrade backup, rollback/recovery readiness, post-upgrade accounting consistency checks and version/release logging.

Material changes to accounting/report meaning, business policy, significant database structure, real-data deletion or rewriting, privacy/security boundaries, paid services and costs require separate Owner confirmation. Test deployments remain within their actual authorization scope. The present response does not grant blanket future production access, PR merge authority or deployment approval.

## 3. Accepted default settings

| Setting | Decision |
|---|---|
| Reporting currency | CAD by default; selectable for international use |
| Time zone | America/Toronto by default; configurable for the instance |
| Valuation FX | Bank of Canada reference rates where appropriate; label missing rates or alternative sources and dates |
| Actual FX conversion | Source-supported actual settlement/conversion rate |
| Tax FX | Applicable official jurisdiction/year rules; preserve source and conversion basis |
| UI and reports | English / Simplified Chinese; internal filenames, fields and engineering artifacts in English |
| Accounting period | Calendar year by default; applicable tax-year rules configurable |
| History start | Earliest available statement per account; explicitly flag incomplete coverage |
| Dates | Preserve transaction date, bank posting date and other necessary dates; use defined date basis per report |
| Categories | Extensible two-level classification with reviewed AI suggestions |
| Money precision | Exact decimal amounts, currency-specific monetary precision |
| Investment/FX precision | Independently defined quantity/rate precision; not restricted to currency minor units |
| AI subscriptions | Existing subscriptions; no new paid service without specific approval |
| Infrastructure cost | Preserve the US$1/month recurring infrastructure objective; not a guaranteed hard cap |

## 4. Instructions to Claude for incorporating these answers

1. Revise BR V2.0 and its conceptual relationships and requirement crosswalk as a single coordinated package. Resolve conflicting draft language, especially BR-0.3, BR-0.4, BR-0.5, SR-03/04/19/31–33, Q2/Q4-dependent requirement dispositions, member/AI grants, international configuration and CRA scope. Inspect actual section references rather than rely solely on these examples.
2. Preserve Q4 items 1–6 explicitly in the requirements, architecture, code and test inventory. For item 7 simplify the workflow; for item 8 document actual existing capabilities and justified disposition individually, rather than perform blanket removal. Distinguish developed, unimplemented, retired, configured and operational states.
3. Update accounting requirements for clearing uncertainty, joint ownership/tax attribution, investment cost and maturity, 18 primary reports plus retained optional capabilities, offline household access and backup recovery. Preserve existing settled Owner account identification rule (institution + currency + last four reference characters), stable internal IDs and ambiguous-match exception handling.
4. Review the complete relevant source inventory, trace requirements to data relationships, commands, queries, skills, PWA and tests, and supply one coherent implementation/evidence package after the revised requirements are confirmed. Preserve prior source records and stable issue IDs; do not claim historical issues closed without evidence.
5. Include objective positive/negative acceptance cases for household-member read-only access and unauthorized writes, account/currency consent, instance binding and authorized federation, international/China configuration and CRA toggles/customization, source deduplication, clearing resolution, joint tax attribution, all approved reports, offline retry/conflicts, scheduled recovery and clean-start isolation. Demonstrate synthetic expected versus observed results, including S-01 and S-04. Verify external factual claims with authoritative current sources.
6. Keep Owner decisions separate from technical decisions and implementation evidence. No need to ask the Owner again to select a scheduler, framework or mature platform merely as an implementation detail. Surface concrete limitations and genuine material trade-offs only.

## 5. Remaining evidence and authorization boundaries

- The questionnaire and relevant BR draft content were read from the private repository in the preceding review. This consolidated response records the Owner's answers; it does not assert complete independent requirements traceability, code inventory, runtime tests, S-01/S-04 execution, provider qualification or production readiness.
- Actual household member identities/grants, taxpayer identities, tax years and ownership/tax allocation values are not specified here. Configure them privately when needed; do not invent them.
- Confirm the actual state of retained legacy features, supported China access, connector limits, backup/recovery feasibility, official tax rules, regional deployment constraints and costs through appropriate evidence. Any conflict requiring a genuine new business decision must be clearly identified; do not reopen settled choices by default.
- Prior audit findings and applicable M0/production gates remain subject to their evidence and authorization requirements; this questionnaire response is not a waiver or architecture freeze.
- No PR comment, repository edit, cloud resource change, paid activation, production deployment, data deletion, real-data import or financial transaction is authorized by this consolidated file alone.

## 6. Source references

- [PR #85 — Original Owner assignment, comment 7642607990](https://github.com/walter-luo/balnexa/pull/85#issuecomment-7642607990)
- [PR #85 — Latest Owner clarification, comment 7642830959](https://github.com/walter-luo/balnexa/pull/85#issuecomment-7642830959)
- [Owner Decision Questionnaire V2.0, 2026-12-11](https://github.com/walter-luo/balnexa/blob/s4/briefing-2026-12-11/docs/requirements/Owner_Decision_Questionnaire_V2.0_2026-12-11.md) — retrieved Git blob SHA `bd7010c51238f7f0f739ee269cdb122336ac95fb`.
- [Business Requirements V2.0 DRAFT](https://github.com/walter-luo/balnexa/blob/s4/briefing-2026-12-11/docs/requirements/Balnexa_Business_Requirements_V2.0_DRAFT.md) — retrieved Git blob SHA `4eb118fd8ab63ba5c196511e5376c4e909cb5bbd`.
- Owner's subsequent explicit chat decisions: Q2 household members may sign in to PWA for queries; Q4 retain items 1–6, follow reviewer recommendations for 7–8; retain developed capabilities; support international edition, China use and CRA customization; agree with other recommendations.

**End of Owner Decision Response.**
