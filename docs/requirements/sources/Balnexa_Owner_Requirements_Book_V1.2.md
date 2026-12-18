# Balnexa (账知家) — Owner Requirements Book V1.2

| Field | Value |
|---|---|
| Document ID | `BNX-OWNER-REQ-BOOK-V1.2` (V1.0/V1.1 preserved; V1.1 added C-01/C-04/C-05; V1.2 adds Owner change `BNX-V1-INSTITUTION-REGISTRY-02`: institution registry, discovery, input channels, Outlook routing, bilingual institution display, and resolves C-07) |
| Date | 2026-10-31 |
| Purpose | Single self-contained statement of the Owner's **requirements** for Balnexa V1, used as the mandatory brief for the independent design (process step S2) |
| Authority order | latest explicit Owner decision > individually approved R0 override (none active) > this book > older Owner documents. Designs by Claude or ChatGPT are **not** requirements. |
| Compiled from (Owner sources only) | `Balnexa_AI_First_V1_Acceptance_Baseline_V1.0.md` and `Owner_Response_to_Claude_O1_O8_V1.0.md` (2026-10-31); `Balnexa_Claude_Design_Handoff_V1.6.md`; `Balnexa_Mobile_Core_UI_Requirements_V1.0_R4.md`; Owner-approved scope parts of `Balnexa_Dynamic_UI_and_Balance_Recording_Spec_V1.0_R5.md` and `Balnexa_System_Architecture_and_Implementation_V1.0_R5.md` §1; `Balnexa_Report_Catalog_and_Account_Identity_V1.0_R2.md`; standing Owner decisions; Owner-adopted outcomes of the independent audit `BNX-FINAL-AUD-HANDOFF-R6.2-D04-V1.0` |
| Excluded on purpose | every technical design: Draft-01…04 architectures, the R1 code, the reconciliation package, and the engineering-proposal parts of R4/R5 |

Requirement IDs: `OR-<area>-nn`. **[C-nn]** marks an item governed by a conflict default in `BNX-V1-TRACE-BASELINE-V1.0` §4. Those defaults apply until the Owner answers; the designer must follow the default and may note the alternative's cost.

## 1. Product and fixed Owner decisions

- **OR-P-01** Open-source, bilingual (Simplified Chinese / English), AI-assisted personal and household bookkeeping; mobile usability inspired by Suishouji (workflow only, no copied UI, code or assets).
- **OR-P-02** **Architecture C:** one independent instance per household, consisting of its own cloud deployment, its own Neon PostgreSQL database and its own Google Drive root. No central multi-tenant finance service and no shared ledger. Other households reuse the same open-source code with fully separate data and credentials.
- **OR-P-03** **Hosting H-A** (Owner-selected): Cloudflare Workers Free (PWA, REST, MCP, OAuth, Cron, KV), Neon Free PostgreSQL, Cloudflare R2 for evidence, Google Cloud Run Jobs for background processing, an independent encrypted Google Cloud Storage backup vault, GitHub for code and CI. H-B (Workers Paid + Containers) only after a separate Owner decision. The platform must pass an M0 qualification before any architecture freeze; M0 itself is not authorized now.
- **OR-P-04** **Cloud-only production:** production never depends on the Owner's computer or any household device being on. Local machines are for development and testing only.
- **OR-P-05** **Cost:** objective ≈ USD 1/month for infrastructure, excluding the existing ChatGPT Plus and Claude Pro subscriptions. This is an objective, not a provider-enforced cap. No paid service, billing link, card, upgrade or cap increase without separate Owner approval. No paid LLM API, no scheduled paid AI generation, no commercial OCR/BI product, no Metabase.
- **OR-P-06** **AI use:** ChatGPT is the preferred everyday interface; Claude Pro is an additional Owner-invoked environment. AI use is manual and user-initiated. AI acts only through authenticated, least-privilege REST/MCP tools; never privileged SQL, never direct authoritative posting, never self-approval.
- **OR-P-07** **Sign-in:** Google Sign-In only, with a persistent app session. No passkeys/WebAuthn and no separate Balnexa password. Never ask for a password inside an AI conversation.
- **OR-P-08** **No bank connectivity:** no open banking, bank login, scraping, transaction sync, balance polling or payment initiation. Inputs are manual entries and user-supplied files only.
- **OR-P-09** Synthetic data only during development; no real financial data, production deployment, key custody, R0 activation or third-party contact without separate Owner approval.
- **OR-P-10** Source code, file names, schemas and technical documents in English; Owner communication in Chinese. Public repository free of secrets and real data. Licence choice is an Owner decision still open (needed before the first public push).

## 2. Households, members and authorization

- **OR-M-01** Several verified members share one household's data; each has a distinct identity, role, grants and audit trail. A ten-member cap is a default, not an invariant.
- **OR-M-02** Member, account holder (named on statements), legal/beneficial owner, authorized viewer and AI connection are **distinct** concepts. Uploading or operating never implies ownership.
- **OR-M-03** Account-level grants: viewing and posting rights per account. Private accounts are not visible, not aggregated and not leaked through suggestions, calendars, totals, alerts, reports, AI cards or error messages.
- **OR-M-04** Every read and write is authorized by the trusted backend on the verified member/session, never by text an AI supplies. Read-only AI connections never get mutation tools.
- **OR-M-05** Revocation (grant removal, member suspension, AI connection revoked) takes effect on the next request, including for historical reports and archived artifacts.

## 3. Accounts, identity and currencies

- **OR-A-01** Navigation and matching hierarchy: Institution → Account Holder(s) → Account label/reference → Currency sub-balances.
- **OR-A-02** A stable opaque internal account ID is authoritative. Never merge accounts automatically on last digits, holder name or institution label; same bank and number with different holders is an identity conflict for review. **[C-07]** **[C-07 resolved by Amendment 02]** Identity is verified institution + verified holder + secure fingerprint of the full account number (see OR-A-14); accounts without an issued number use a managed reference and explicit human binding.
- **OR-A-03** One logical account may hold several native currencies (CNY, HKD, USD…). Native balances are never mixed. A new currency does not create a new account.
- **OR-A-04** Cash, savings/current/debit, credit cards (UnionPay, Visa, Mastercard, JCB; card replacement and supplementary cards linked to the underlying credit account), loans, investment and wealth-management accounts; individual, joint and organizational holding with evidence.
- **OR-A-05** Household reporting currency is a setting. Changing it never rewrites native amounts.
- **OR-A-06** The R2 identity edge cases (catalog §1.1) are mandatory behaviours: different numbers → separate accounts; same number, different holders → conflict; last four never sufficient; holder name changes keep the account ID; joint holder sets reviewed; card replacement linked; similar institution names matched by stable institution IDs; missing number or uncertain holder → `UNVERIFIED`.

## 3A. Institution registry and automatic discovery (Amendment 02)

- **OR-A-10** A canonical institution registry stores, for each institution: stable internal code; kind; jurisdiction; classification; legal names (zh-CN and en) **separately** from display names and aliases; identifiers with sources; effective-dated brands, issuer relationships and acquisitions; verification provenance. Codes are internal identifiers, not regulatory assertions.
- **OR-A-11** Seed: exactly the traditional five large banks (ICBC, ABC, BOC, CCB, BOCOM) and the twelve nationwide joint-stock banks (CNCB, CEB, CMB, SPDB, CMBC, HXB, PAB, CIB, CGB, CBHB, CZB, HFB). Postal Savings Bank of China is the sixth large state-owned bank: it is not seeded, is never classified as joint-stock, and may be discovered.
- **OR-A-12** Also seeded:
  - Canadian Tire Bank, the issuer of the Triangle credit-card brand;
  - President's Choice Bank (PC Financial credit cards and PC Money);
  - Simplii Financial, a CIBC banking brand and the 2017 successor of PC Financial everyday banking;
  - HSBC Hong Kong (The Hongkong and Shanghai Banking Corporation Limited, HK);
  - HSBC China (HSBC Bank (China) Company Limited, CN).

  These rules hold: EQB's acquisition of PC Financial (July 2026) is recorded as a relationship and never rewrites historical issuer identity; HSBC HK and HSBC China are separate legal entities; no institution is classified by the household's country.
- **OR-A-13** Other banks are discovered automatically from statements:
  - extract name, jurisdiction, identifiers and evidence;
  - match against verified legal names, effective-dated aliases and identifiers, without duplicates;
  - when nothing matches reliably, create one provisional record `PENDING_VERIFICATION`;
  - verify legal identity against trusted evidence before activation, then assign a stable collision-free code;
  - preserve source and verification provenance;
  - send ambiguous or unverifiable identities to Owner review.

  Unverified institutions may appear in drafts but never become posting destinations and never authorize account creation. Ordinary discovery needs no code or manual registry maintenance.
- **OR-A-14** Account identity is verified institution + verified holder + secure fingerprint of the full account number. For wallets, the provider account identifier plays that role. Cash and other accounts without an issued number use a managed reference. No suffix or name matching.

## 4. Two foundational bookkeeping functions

- **OR-B-01 Transactions.** Income, expense, refund, transfer, card spending and repayment, cash movements, deposits, fees, interest, investment subscription/redemption/income, loans (external and intra-household) and corrections.
- **OR-B-02** Classification rules that must hold: internal transfers, credit-card repayments, investment principal and loan principal are **not** consumption expense or income. A card purchase is classified once; the repayment reduces the liability.
- **OR-B-03 Balance observations.** A member or a user-supplied statement may record an account-currency balance as of a date and time, with its source, actor, evidence and revision. Observations are never journal entries. The ledger balance is computed separately from an approved opening baseline and posted entries up to the same cut-off. The difference (observed − ledger, same native currency) is an exception, never an automatic balancing entry. A missing baseline or history is shown as "cannot reconcile", never as zero. Conflicting observations are kept and flagged.
- **OR-B-04** Posted entries are never overwritten. Corrections and reversals are linked and auditable. Drafts may be edited with revision history. The everyday path stays `Transaction Detail → Edit → Save`, while the backend applies the correct correction chain and approvals.
- **OR-B-05** Exact decimal money, currency minor units, explicit time zone and date basis (transaction vs posting date), idempotent submissions, and receipts that state the real backend state (draft saved ≠ posted).

## 5. Inputs and evidence

- **OR-I-01** Inputs: manual PWA entry; generic structured import of CSV/XLSX (data-driven column mapping, which also covers Suishouji and prior-system exports), OFX/QFX; file/evidence attachment; AI-host extraction (optional).
- **OR-I-02** **AI-first intake (preferred, optional).** Owner-selected, privacy-eligible Drive documents → manually invoked ChatGPT/Claude extraction → structured, provenance-linked draft → deterministic identity, currency, balance, duplicate and coverage validation → review/edit → exact-version Owner Gate → authoritative ledger. An AI proposal has no posting authority. A failed validation holds or rejects the draft.
- **OR-I-03** **Privacy (O-3).** By default only documents with masked account numbers are read by AI hosts. Full numbers are never exposed to AI hosts, prompts, exports, logs or file names without separate explicit Owner authorization. Full-number matching stays inside the protected backend.
- **OR-I-04** No per-bank parser development for V1. No promise of automatic non-AI OCR unless that concrete menu operation is built and tested without AI. Scanned PDFs may always be attached and transcribed manually.
- **OR-I-05** Original evidence is preserved unchanged, with a SHA-256 computed by a trusted executor (not an AI). Links run evidence → file/row → journal/correction → report version. Duplicate imports are detected; legitimate repeated transactions are kept. Uploaded or extracted text is untrusted data, never instructions.
- **OR-I-06** **[C-01 — Owner decision]** Voice and image bookkeeping are captured in the AI hosts (ChatGPT/Claude voice and image input) and become reviewable drafts. **Every such draft must be shown for confirmation in a Dynamic UI card (on hosts that support it) or in the PWA review screen**; confirmation by chat text alone is not allowed. Voice/image recognition is not a PWA menu task; the PWA keeps manual entry, file attachment and the review/confirm screen.

## 5A. Input channels (Amendment 02)

- **OR-I-10** **Direct-connected sources: Gmail and Outlook** (the Owner's own mailboxes). Statement and notification emails and their attachments are registered as evidence, with message dedupe and missed-run recovery, and are parsed into drafts. Connecting a real mailbox needs a security review and separate authorization. A mailbox connection is not a bank connection.
- **OR-I-11** **File-import sources for V1:** WeChat Pay, Alipay, PayPal, Apple Pay and UnionPay exports, plus bank CSV/XLSX/OFX/QFX.
  - WeChat Pay and Alipay have independent **CNY wallet balance accounts**.
  - PayPal has balance accounts only where a real balance exists.
  - Apple Pay is a payment method and UnionPay a payment network: **never** fictitious wallet balances.
  - A card-funded wallet payment is one economic event, never two expenses.
- **OR-I-12** **Outlook folder routing.** Keep a mapping from each verified institution to the Owner's **existing** Outlook folder ID. Do not create or rename folders without authorization. Classify messages from validated sender information. Register evidence durably before any move. Move only when routing is unambiguous. Respect existing Outlook rules. Handle message-ID changes after moves. Make retries idempotent and recover missed runs.
- **OR-I-13** All channels use the same evidence, draft, validation, reconciliation and Owner Gate path.

## 6. Interfaces

- **OR-U-01 (O-1)** Every business task exposed in the PWA menu must work fully with ChatGPT, Claude and all LLM services unavailable. Smallest practical reusable UI. No AI-backed menu dead ends. A menu item needing AI is not shown in the PWA menu.
- **OR-U-02** The closed V1 PWA menu (V1 baseline §2.3, plus item 8 added by C-05):
  - (1) login/logout, identity, permissions, member grants;
  - (2) account identity and account-currency maintenance, holder grouping, balances, multi-currency views, balance observations;
  - (3) manual expense/income/transfer/loan movements, corrections and reversals, evidence attachment, structured import;
  - (4) draft/transaction review and edit (including drafts created from AI voice/image capture, C-01), classification and exceptions, exact-version Owner Gate, status and receipts;
  - (5) reconciliation, internal-transfer matching, coverage gaps and exceptions;
  - (6) deterministic F1–F7 and R28 queries with tables and filters, snapshot status, protected report and evidence viewing, CSV export **[C-06]**;
  - (7) activity, correction, approval and evidence audit trails; backup/restore status;
  - (8) inter-project handoff: prepare a handoff prompt, import a received one, view handoff status (C-05, §6A).
- **OR-U-03** **[C-02]** The transaction calendar (daily counts and totals, filters, drill-down, correct day across time zones, per-currency totals) is a mode of the transaction surface.
- **OR-U-04** **[C-03]** The budget center and alerts are deferred with R10.
- **OR-U-05** **[C-04 — follows C-01]** Dynamic UI confirmation cards (draft review/confirm, transaction entry) are a V1 target on hosts that support embedded UI, qualified host by host (PASS/FAIL/NOT_TESTED). The PWA review/confirm screen is the guaranteed path and always exists. A card shows only server-confirmed state; displaying a card never posts; the confirm control sends an authenticated, version-bound, idempotent request.
- **OR-U-08** **Bilingual institution display:**
  - Chinese banks display primarily by code (ICBC, BOCOM, CMB, SPDB…); details show full legal names in Chinese and English.
  - Payment labels: 支付宝 - Alipay, 微信支付 - WeChat Pay, 银联 - UnionPay.
  - Language choice never changes institution identity, account identity, balances or calculations.
  - Original statement text and descriptions are preserved as evidence.
  - Internal keys are English with localized display values.
- **OR-U-06** Mobile-first, touch-friendly, bilingual, accessible (screen reader, keyboard, colour-independent status). No forced camera or microphone permission.
- **OR-U-07** **[C-05 — Owner decision]** Inter-project bookkeeping handoff is **in V1**, by generated prompts exchanged with **any** independent project (Tambition CFO AI is the first, not the only peer); see §6A. The R34 correlation report stays deferred. Project isolation is absolute: no direct access to another project's data, no posting into another ledger, no money movement.

## 6A. Inter-project handoff by generated prompt (C-05)

- **OR-X-01** Balnexa generates, for one local transaction or transfer leg, a ready-to-paste **handoff prompt**: a short human-readable instruction for the receiving project plus one schema-versioned JSON block. The Owner copies it into any other independent project (an AI project or an application import). Free; no paid API; Owner-mediated.
- **OR-X-02** JSON content is minimal:
  - stable `transfer_id`;
  - unique `message_id`;
  - `schema_version`;
  - `message_type` (PROPOSAL, ACKNOWLEDGMENT, STATUS, EXCEPTION, REVERSAL);
  - sender and recipient project labels;
  - initiated / occurred dates;
  - source and destination amounts and currencies where evidenced;
  - fee and FX provenance;
  - status;
  - non-sensitive evidence references.

  It **never** contains passwords, tokens, raw statements, full account numbers or unnecessary holder data.
- **OR-X-03** Importing a handoff prompt from any project: the whole text is untrusted. Only the JSON block is parsed, with its schema validated; any instructions in the text are ignored. It creates at most a local draft for the normal review and approval. Deduplicate on (sender_project, message_id), with a replay/version guard. One-sided states remain `AWAITING_PEER` / `EXCEPTION`. Corrections and reversals are linked events.
- **OR-X-04** Each side posts only its own ledger through its own approvals. `MATCHED` / `RECONCILED` only when the local evidence supports it. Personal-to-corporate movements are never assumed to be internal transfers, capital or loans.
- **OR-X-05** Prepare, import and status work in the PWA without AI (deterministic generation and parsing) and also through AI hosts.

## 7. Reports (O-2)

- **OR-R-01** First release: report families **F1–F7** plus a **standalone R28**. The labels F1–F7 are new groups, not renamed R IDs. One generic report/filter/review surface is preferred; no 34 separate pages.
- **OR-R-02** Every number comes from a deterministic, versioned, audited query layer over posted data at an explicit ledger version, with explicit reporting currency and FX policy. AI only composes layout, prose and AI-produced exports. Unlike currencies are never summed silently.
- **OR-R-03** Families:
  - F1 account and asset balances;
  - F2 transactions and drill-down;
  - F3 household income/expense and flow distinctions;
  - F4 investment holdings, performance, subscriptions, maturities;
  - F5 household net worth, ownership-aware balance sheet (consumes R28 balances without double counting);
  - F6 credit-card statements, debt, payments, due dates and combined R19+R20 annual-fee management;
  - F7 reconciliation exceptions with the R13 matching and R15 coverage controls.
- **OR-R-04** The seven original-P0 semantic cases must be proven:
  - R09: operating flows vs transfer/investing/financing/debt principal/card repayment;
  - R11: identity grouping rules;
  - R13: two-sided transfer matching and in-transit/unmatched clearing;
  - R15: statement coverage, gaps and overlaps, with partial periods never final;
  - R19: effective-dated annual-fee eligibility, where refunds reduce qualification and an estimated waiver differs from an issuer-confirmed one (R20);
  - R30: review queue that cannot be bypassed;
  - R31: evidence → row → journal/correction → report version traceability.
- **OR-R-05** Report snapshots record report ID and version, filters, effective grants, actor and AI host, UTC time, as-of/period, reporting currency, ledger/source/ownership revisions, FX/NAV snapshot and policy, coverage and warnings, artifact pointer and hash. Status `CURRENT` / `STALE` / `ACCESS_REVOKED` is determined **without AI**; over-invalidation is allowed, labelling a stale snapshot `CURRENT` is not. Regeneration happens only on Owner request; old versions are kept.
- **OR-R-06 (O-4)** Report artifacts are kept in an Owner-private Drive archive and read only through an authenticated Worker proxy with a per-request current-grant check. No persistent member-shared Drive links. Drive artifacts are not ledger authority, evidence storage, the evidence second copy or a backup. Credential identity, scope and custody need security review and Owner approval before real use.
- **OR-R-07** Annual-fee rules: effective-dated issuer criteria, qualifying count or spend, exclusions, refunds can regress progress, and calculated qualification ≠ bank-confirmed waiver ≠ actual fee posting.
- **OR-R-08** Investments: realized income and gains are distinct from unrealized changes and FX; missing NAV or cost lots are flagged; estimated vs confirmed maturity proceeds are separate.
- **OR-R-09** FX: independent non-bank reference quotes are suggestions with quality labels. The Owner may override for scoped calculations with an audit trail (original quote, chosen rate, actor, reason, date). Evidenced settlement rates are authoritative for booked amounts.
- **OR-R-10** Deferred (not V1 deliverables; historical contracts kept): R10, R26, R34.

### 7.1 The 34 catalog reports and their V1 placement

| ID | 中文 | English title | Contents / calculation boundaries (R2, verbatim) | R2 priority | V1 class | V1 family | P0 semantic case |
|---|---|---|---|---|---|---|---|
| R01 | 家庭资产负债表 | Household Balance Sheet | As-of assets, liabilities and net worth; aggregate by verified ownership and currency. | P0 | CORE | F5 |  |
| R02 | 家庭净资产趋势 | Net Worth Trend | Month-end net worth with value changes and recorded FX valuation dates. | P1 | MERGE | F5 |  |
| R03 | 账户余额总览 | Account Balance Overview | Balances of all authorized active bank, cash, card and investment accounts. | P0 | CORE | F1 |  |
| R04 | 家庭资产及负债构成 | Asset and Liability Mix | Bank, cash, investment, credit card and loan proportions. | P1 | MERGE | F5 |  |
| R05 | 收支总览 | Income and Expense Summary | Household income, expense and net surplus by selected period. | P0 | CORE | F3 |  |
| R06 | 月度及年度收支趋势 | Income and Expense Trend | Monthly/annual time series and comparable periods. | P1 | MERGE | F3 |  |
| R07 | 支出分类统计 | Expense by Category | Classification, share and drill-down with category versions. | P0 | CORE | F3 |  |
| R08 | 收入来源统计 | Income by Source | Salary, interest, dividends and other verified income categories. | P1 | MERGE | F3 |  |
| R09 | 家庭现金流量表 | Household Cash Flow | Operating inflows/outflows distinct from transfers, investments and debt principal. | P0 | MERGE | F2;F3 | required |
| R10 | 预算执行报告 | Budget vs Actual | Budget, consumed amount, variance and forecast flag. | P1 | DEFER | deferred |  |
| R11 | 银行-户名-账号余额明细 | Bank–Holder–Account Balance Detail | Institution, verified holder(s), masked account number, native-currency balances. | P0 | MERGE | F1 | required |
| R12 | 账户交易流水 | Account Transaction Ledger | Transactions with exact source, posting, correction and category provenance. | P0 | CORE | F2 |  |
| R13 | 内部转账核对 | Internal Transfer Matching | Two-sided transfers; matched/unmatched and external cross-project flags. | P0 | CONTROL | control (F7 / queues / audit) | required |
| R14 | 银行对账差异 | Bank Reconciliation Exceptions | Statement closing balance vs ledger; missing/duplicate/mismatch items. | P0 | CORE | F7 |  |
| R15 | 账单期间完整性 | Statement Coverage and Gaps | Coverage by institution/holder/account and missing reporting periods. | P0 | CONTROL | control (F7 / queues / audit) | required |
| R16 | 多币种余额及汇率折算 | Currency and FX Valuation | Native balances plus reporting-currency view with rates and valuation timestamps. | P1 | MERGE | F1;F5 |  |
| R17 | 信用卡账单与还款 | Credit Card Statement and Payments | Statement balance, billing currency, minimum, due date, actual repayments. | P0 | CORE | F6 |  |
| R18 | 信用卡消费分析 | Credit Card Spending Analysis | Merchant/category/card-network breakdown without counting payments as expenses. | P1 | MERGE | F2;F3 |  |
| R19 | 信用卡年费条件及达标 | Annual Fee Eligibility | Fee policy, evaluation period, qualifying spend/count, remaining requirement. | P0 | MERGE | F6 | required |
| R20 | 信用卡年费实际收取与减免 | Annual Fee Charges and Waivers | Issuer confirmation, fee charges, credits and refunds separately. | P1 | MERGE | F6 |  |
| R21 | 信用卡债务及到期日历 | Card Debt and Due-Date Calendar | Outstanding liability, due dates and reminders. | P1 | CORE | F6 |  |
| R22 | 投资理财持仓 | Investment Holdings | Product, institution, account holder, units, cost, NAV and valuation quality. | P0 | CORE | F4 |  |
| R23 | 投资收益分析 | Investment Performance | Realized income/gains distinct from unrealized changes and FX. | P1 | CORE | F4 |  |
| R24 | 理财申购赎回明细 | Subscriptions and Redemptions | Transaction-level investment cash movements, fees and lots. | P1 | MERGE | F2;F4 |  |
| R25 | 投资到期及回款计划 | Maturities and Proceeds | Upcoming maturities, dates and estimated vs confirmed redemption proceeds. | P1 | MERGE | F4 |  |
| R26 | 投资配置与集中度 | Investment Allocation and Concentration | Distribution by issuer/product/currency; no unsupported risk scoring. | P2 | DEFER | deferred |  |
| R27 | 按户名账户与资产明细 | Holdership Account and Asset View | Account balances by verified legal holder; joint/unknown shown separately. | P1 | MERGE | F1;F5 |  |
| R28 | 家庭内部借贷 | Intra-household Loans | Documented lender, borrower, principal, interest and repayments. | P2 | STANDALONE | standalone |  |
| R29 | 成员操作记录 | Member Activity Report | Who entered/reviewed/approved; actor not implied to own the account. | P1 | CONTROL | control (F7 / queues / audit) |  |
| R30 | 未分类及待审核交易 | Uncategorized and Pending Review | Unmapped transactions, proposed classifications and posting holds. | P0 | CONTROL | control (F7 / queues / audit) | required |
| R31 | 原始文件及交易溯源 | Source Evidence and Traceability | Source index, statement/import row, journal and output report chain. | P0 | CONTROL | control (F7 / queues / audit) | required |
| R32 | 过账更正及审批审计 | Journal Changes and Approvals | Immutable correction chains and actor/AI/approval attribution. | P1 | CONTROL | control (F7 / queues / audit) |  |
| R33 | 汇率及估值数据质量 | FX and Valuation Quality | Missing/stale rate, source, stale NAV and non-comparable valuations. | P1 | CONTROL | control (F7 / queues / audit) |  |
| R34 | 跨项目转账关联 | Cross-Project Transfer Correlation | References to consented external-ledger transfers; no money movement. | P2 | DEFER | deferred |  |

Partition: CORE 10, MERGE 13, CONTROL 7, STANDALONE 1, DEFER 3 = 34 (Owner-approved).

## 8. R28 — intra-household loans (O-5)

- **OR-L-01** An independent R28 report, not only an F5 column. It covers lender, borrower, verified parties, evidence of the agreement, principal and currency, origination date, time in force, effective-dated rates and rate changes, agreed day-count and compounding terms, accrued, paid and outstanding interest, principal repaid and outstanding, partial payments, corrections and backdating, and reproducibility at historical versions.
- **OR-L-02** **Open-ended loans** (no maturity date) are supported. Open-ended implies neither zero interest nor any default policy nor an overdue status. An evidenced due date, if present, is preserved.
- **OR-L-03** No household-wide or global defaults for rate, day count, compounding, rounding, payment waterfall, start/end inclusion, maturity or overdue. Unknown or conflicting terms → `TERMS_UNVERIFIED` and **no** authoritative interest figure (null, never zero). An evidenced 0 % rate is a valid term. A scoped, authenticated Owner T3 declaration may supply terms for one loan, audited.
- **OR-L-04** Exact decimal or rational arithmetic with documented rounding events. Accrued interest is never auto-posted; interest postings go through the normal approval.
- **OR-L-05** Per-holder views show receivable/payable and interest. In the household-consolidated views (F3, F5), internal principal and the paired internal interest income/expense are eliminated, only within verified household boundaries. Individual records are never deleted. Loans to non-household parties are not eliminated. Principal is a financing flow, never income or expense.
- **OR-L-06** Visibility follows the grants of the lender's and borrower's accounts; a partial view is labelled.

## 9. Integrity, security and recoverability outcomes (Owner-adopted audit outcomes)

These are required **outcomes**; how to achieve them is the designer's choice.

- **OR-S-01** The database itself, not only the application, rejects:
  - a journal with fewer than two lines;
  - any currency group without both debit and credit, or with a non-zero sum;
  - a line whose currency differs from its account's currency;
  - amounts beyond the currency's precision;
  - lines added to a journal after the transaction that created it;
  - links between statement, source row, clearing item or account-currency that disagree on currency.
- **OR-S-02** One user command is atomic. It produces one receipt and is idempotent per member and key. A changed payload under the same key is refused.
- **OR-S-03** Approval is bound to the exact draft/batch version, actor, evidence and scope. Any change after approval invalidates it. A concurrent change in scope makes activation fail closed. A revoked approver suspends the batch. Batches become visible atomically at one ledger version.
- **OR-S-04** Reports are reproducible at a recorded ledger version, including after backdated corrections.
- **OR-S-05** Runtime identities have only the minimum privileges. Migrations run under a restricted identity, are ordered, checksum-locked and atomic, and a tampered migration aborts. Backup uses a read-only identity that can read future tables and sequences automatically. Restores are verified independently.
- **OR-S-06** Ownership, holder and scope histories are append-only and bitemporal (effective date plus recorded version), resolve deterministically at ties, and keep ownership shares ≤ 100 %.
- **OR-S-07** Source-link history records repeated reserve/release/link transitions without loss.
- **OR-S-08** Background work completes with all household devices off. A lost wake-up signal can only delay work by a stated bound, never forever. Neon is woken sparingly enough to fit the free allowance.
- **OR-S-09** Evidence durability: per-object state (single copy, pending, dual verified, failed). `dual_verified` only with a verified independent copy whose hash matches. **(O-6)** The modelled onboarding single-copy window is an accepted design trade-off for evaluation only; the ARC-ALT-1 alternative is measured in a future authorized M0.
- **OR-S-10** Audit trail of every sensitive action: actor, member, AI connection, channel; tamper-evident.
- **OR-S-11** Secrets never in browsers, AI tools, public repositories or logs. Backups encrypted, with a key arrangement that keeps old backups restorable through rotations.

## 10. Acceptance (G2 V1 contract)

- **OR-T-01** AT-NOAI-00: with both AI hosts and all LLM routes disabled, every visible PWA menu task runs end-to-end on synthetic fixtures, with no hidden LLM call, no authority bypass and no misleading availability claim. Plus AT-NOAI-01…07, one per menu capability.
- **OR-T-02** Golden-oracle tests for F1–F7 and R28 (the R28 oracle fixtures V1.1 are provided: 30 fixtures with exact expected values), the seven P0 semantic cases, privacy negative tests (O-3, O-4), revocation and zero-scope tests, balance-observation tests BAL01–BAL12, and backup/restore tests.
- **OR-T-04** Amendment 02 acceptance: AT-REG-01…12 (the Owner's twelve tests), AT-PAY-01/02, AT-MAIL-01…05 (see `BNX-V1-AMEND-02-V1.0` §8).
- **OR-T-03** Features not built are `NOT_IMPLEMENTED`, never PASS. Author tests are not independent verification. G0 (offline), G1/M0 (cloud, separately authorized) and G2 (product) are separate gates.

## 11. Out of scope for V1 / not authorized now

Budget center (C-03), PWA-native voice/OCR recognition (C-01), Dynamic UI on hosts without embedded-UI support (C-04), the R34 correlation report (the handoff itself is in V1, C-05), PWA-native PDF/XLSX (C-06), reports R10/R26/R34, any M0 execution, billing or paid service, real data, production, key custody, R0 activation.
