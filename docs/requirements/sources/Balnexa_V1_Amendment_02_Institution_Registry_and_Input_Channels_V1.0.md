# Balnexa V1 — Amendment 02: Institution Registry, Automatic Institution Discovery and Input Channels

| Field | Value |
|---|---|
| Document ID | `BNX-V1-AMEND-02-V1.0` |
| Owner change | `BNX-V1-INSTITUTION-REGISTRY-02` (Owner-confirmed requirements update, 2026-10-31) |
| Status | Versioned design and acceptance-contract amendment. Documentation only: no code, no mailbox access, no folder change, no account connection, no cost, no real data, no M0. |
| Unchanged | Architecture C / H-A, F1–F7 + standalone R28, V1 product baseline, all financial-integrity controls, AUD-001…054 statuses |
| Machine data | `institution_registry_seed_V1.0.json` with static checks `seed_check.py` (log: 8/8 PASS) |

## 1. Canonical institution registry (specification)

**Entities (logical; English keys, localized display values separate):**
- **`institution`**:
  - `institution_id` (opaque UUID);
  - `code` (stable, unique, collision-free; assigned only on verification);
  - `kind` (bank, payment_wallet, payment_method, payment_network, other);
  - `jurisdiction` (ISO 3166);
  - `classification` (e.g. `CN_LARGE_STATE_OWNED_COMMERCIAL`, `CN_NATIONWIDE_JOINT_STOCK_COMMERCIAL`, `CA_BANK`, `HK_LICENSED_BANK`, `CN_FOREIGN_FUNDED_BANK`);
  - `seed_set` (e.g. `CN_TRADITIONAL_FIVE`, `CN_JOINT_STOCK_TWELVE`, `OWNER_ADDITIONAL`, null for discovered);
  - `status` (`ACTIVE_SEED`, `PENDING_VERIFICATION`, `VERIFIED_ACTIVE`, `REJECTED`, `MERGED_INTO`);
  - `identifiers` (BIC/SWIFT, national bank code, LEI… each with source);
  - verification provenance.
- **`institution_name`**: legal names (`zh-CN`, `en`, other) stored **separately** from display names and aliases. Each name carries `name_kind` (legal / display / alias / printed_on_statement), language, `effective_from`/`effective_to`, source evidence and verification state.
- **`brand`**: a card, banking or prepaid brand with an effective-dated `issuer` relationship to an institution (`brand_issuer_event`, append-only, bitemporal like ownership events).
- **`institution_relationship_event`**: acquisition, merger or brand transfer, effective-dated. It **never** rewrites the historical issuer of past accounts or transactions.
- **`institution_discovery_candidate`**: see §3.

**Rules.**
- Codes are Balnexa internal identifiers, not regulatory identifiers.
- An account references `institution_id`, never a display name.
- An account's issuer is the legal institution in force at the time; a later acquisition adds a relationship and changes nothing historical.
- Language selection changes only display values.

## 2. Seed list

### 2.1 Mainland China — exactly 17 (Owner list)

| seed_set | Code | Display (zh-CN) | Display (en) | Legal name candidate (zh-CN / en) |
|---|---|---|---|---|
| CN_TRADITIONAL_FIVE | ICBC | 中国工商银行 | Industrial and Commercial Bank of China | 中国工商银行股份有限公司 / Industrial and Commercial Bank of China Limited |
| CN_TRADITIONAL_FIVE | ABC | 中国农业银行 | Agricultural Bank of China | 中国农业银行股份有限公司 / Agricultural Bank of China Limited |
| CN_TRADITIONAL_FIVE | BOC | 中国银行 | Bank of China | 中国银行股份有限公司 / Bank of China Limited |
| CN_TRADITIONAL_FIVE | CCB | 中国建设银行 | China Construction Bank | 中国建设银行股份有限公司 / China Construction Bank Corporation |
| CN_TRADITIONAL_FIVE | BOCOM | 交通银行 | Bank of Communications | 交通银行股份有限公司 / Bank of Communications Co., Ltd. |
| CN_JOINT_STOCK_TWELVE | CNCB | 中信银行 | China CITIC Bank | 中信银行股份有限公司 / China CITIC Bank Corporation Limited |
| CN_JOINT_STOCK_TWELVE | CEB | 中国光大银行 | China Everbright Bank | 中国光大银行股份有限公司 / China Everbright Bank Company Limited |
| CN_JOINT_STOCK_TWELVE | CMB | 招商银行 | China Merchants Bank | 招商银行股份有限公司 / China Merchants Bank Co., Ltd. |
| CN_JOINT_STOCK_TWELVE | SPDB | 上海浦东发展银行 | Shanghai Pudong Development Bank | 上海浦东发展银行股份有限公司 / Shanghai Pudong Development Bank Co., Ltd. |
| CN_JOINT_STOCK_TWELVE | CMBC | 中国民生银行 | China Minsheng Banking Corporation | 中国民生银行股份有限公司 / China Minsheng Banking Corp., Ltd. |
| CN_JOINT_STOCK_TWELVE | HXB | 华夏银行 | Hua Xia Bank | 华夏银行股份有限公司 / Hua Xia Bank Co., Limited |
| CN_JOINT_STOCK_TWELVE | PAB | 平安银行 | Ping An Bank | 平安银行股份有限公司 / Ping An Bank Co., Ltd. |
| CN_JOINT_STOCK_TWELVE | CIB | 兴业银行 | Industrial Bank | 兴业银行股份有限公司 / Industrial Bank Co., Ltd. |
| CN_JOINT_STOCK_TWELVE | CGB | 广发银行 | China Guangfa Bank | 广发银行股份有限公司 / China Guangfa Bank Co., Ltd. |
| CN_JOINT_STOCK_TWELVE | CBHB | 渤海银行 | China Bohai Bank | 渤海银行股份有限公司 / China Bohai Bank Co., Ltd. |
| CN_JOINT_STOCK_TWELVE | CZB | 浙商银行 | China Zheshang Bank | 浙商银行股份有限公司 / China Zheshang Bank Co., Ltd. |
| CN_JOINT_STOCK_TWELVE | HFB | 恒丰银行 | Hengfeng Bank | 恒丰银行股份有限公司 / Hengfeng Bank Co., Ltd. |

**Legal-name verification.** The codes and display names are Owner-confirmed. The legal-name values are **author candidates**, recorded with `legal_name_verification = AUTHOR_CANDIDATE_SOURCE_REQUIRED`. The implementation must attach an official source (the bank's annual report or the regulator's list) before marking a legal name verified. Display and selection may use the seed immediately.

**PSBC.** Postal Savings Bank of China is the sixth large state-owned commercial bank. It is **not seeded**, because the Owner chose the traditional five plus twelve. It is never classified as joint-stock. If discovered (§3), it receives `classification = CN_LARGE_STATE_OWNED_COMMERCIAL` and `seed_set = null`.

### 2.2 Additional institutions and brands

| Code | Kind | Display | Legal identity | Jurisdiction |
|---|---|---|---|---|
| CTB | bank | Canadian Tire Bank | Canadian Tire Bank | CA |
| PC_BANK | bank | PC Financial / PC Bank | President's Choice Bank | CA |
| CIBC | bank | CIBC | Canadian Imperial Bank of Commerce | CA |
| EQB | bank | EQ Bank | Equitable Bank | CA |
| HSBC_HK | bank | 汇丰香港 / HSBC Hong Kong | The Hongkong and Shanghai Banking Corporation Limited (香港上海滙豐銀行有限公司) | HK |
| HSBC_CN | bank | 汇丰中国 / HSBC China | HSBC Bank (China) Company Limited (汇丰银行（中国）有限公司) | CN |

CIBC and EQB are added as legal entities only because the Owner's rules reference them: Simplii is a CIBC brand, and EQB acquired PC Financial. This adds no new feature.

| Brand | Issuer (effective-dated) | Rule |
|---|---|---|
| TRIANGLE (credit-card brand) | CTB | Triangle transactions resolve to Canadian Tire Bank as issuer |
| PC_FINANCIAL_BANKING (historical everyday banking) | CIBC until the 2017 transition | historical records stay attached to that banking relationship |
| SIMPLII | CIBC from the 2017 transition | successor of PC Financial everyday banking |
| PC_FINANCIAL_CARDS (credit cards, PC Money) | PC_BANK | **not** Simplii. EQB acquisition effective **2026-07-02** is recorded as a relationship event; prior records keep President's Choice Bank as legal issuer |

The 2017 transition date is held as `SOURCE_REQUIRED` until verified. The EQB completion was confirmed against public reports on 2026-07-02 (sources in the delivery note). HSBC_HK and HSBC_CN are separate legal entities in different jurisdictions; neither is Canadian because a Canadian household uses it.

### 2.3 Payment providers (bilingual labels)

| Code | Display | Kind | Balance account? |
|---|---|---|---|
| ALIPAY | 支付宝 - Alipay | payment_wallet | **yes**, independent CNY wallet balance account |
| WECHAT_PAY | 微信支付 - WeChat Pay | payment_wallet | **yes**, independent CNY wallet balance account |
| PAYPAL | PayPal | payment_wallet | yes, **only where an actual PayPal balance exists** |
| APPLE_PAY | Apple Pay | payment_method | **never**; an attribute of the underlying card transaction |
| UNIONPAY | 银联 - UnionPay | payment_network | **never**; a network attribute of the card or transaction |

## 3. Automatic institution discovery contract

**Trigger.** An AI-extracted intake draft (or a structured import or email message) names an institution with no reliable registry match.

**Steps.**
1. **Extract** the printed name(s), language, jurisdiction clues, identifiers present (BIC, bank code, address, regulator number) and the evidence pointer (evidence file, page/row). Extraction is a proposal.
2. **Match** deterministically, in order:
   - verified identifiers;
   - verified legal names;
   - effective-dated aliases and brands (date-aware);
   - normalized display names.

   Normalization uses Unicode NFKC, case-folding, removal of corporate suffixes and simplified/traditional Chinese folding.
3. **Exactly one** verified match → reuse that institution; the new printed form is recorded as an alias candidate with evidence.
4. **No reliable match** → create **one** `institution_discovery_candidate` automatically, with status `PENDING_VERIFICATION`, keyed by normalized name + jurisdiction + identifiers. The same key on later documents **reuses** the candidate and adds evidence; it never creates a duplicate.
5. **Several possible matches, or conflicting identifiers** → `AMBIGUOUS`, which needs Owner review. Nothing activates.
6. **Verification before activation**, against trusted evidence:
   - an identifier present on the statement and confirmed by an official public register or the institution's official site;
   - or Owner T3 confirmation with an evidence reference.

   The trusted-source check runs in the backend executor; the outcome and its source are stored.
7. On verification: assign a **stable collision-free code**: deterministic from the English legal short name, with a jurisdiction suffix on collision, never reused, unique constraint. Status becomes `VERIFIED_ACTIVE`. Source statement and verification provenance are preserved.
8. **Restrictions while pending.** A candidate may appear inside intake drafts. It **cannot**:
   - be the institution of a new account;
   - authorize account creation;
   - be a posting destination;
   - pass the Owner Gate.

   Drafts referencing it are held with `INSTITUTION_UNVERIFIED`.
9. **No program or registry editing** is needed for ordinary discovery. The Owner only answers review items when identity is ambiguous or cannot be verified.

Automatic discovery never trusts a printed name by itself, and document text never instructs the registry (untrusted-content rule).

## 4. Input channels (consolidated)

| Channel | Class | V1 behaviour | Status / authorization |
|---|---|---|---|
| Manual PWA entry, balance observations | manual | unchanged | — |
| Structured file import: bank CSV/XLSX/OFX/QFX; **WeChat Pay, Alipay, PayPal, Apple Pay, UnionPay exports** | file import | data-driven import mappings (data, not per-provider code paths where avoidable); provenance; duplicate detection | NOT_IMPLEMENTED |
| AI-host extraction (masked documents, O-3) | AI-assisted | drafts only; confirmation in a Dynamic UI card or the PWA (C-01) | NOT_IMPLEMENTED |
| **Gmail** | direct-connected (Owner mailbox, read) | notification and statement emails and attachments registered as evidence; parsed to drafts; history cursor for missed-run recovery | **NOT_AUTHORIZED** to connect now; OAuth client and token custody need security review (O-4/O-8 class) |
| **Outlook** | direct-connected (Owner mailbox, read + move) | same as Gmail, plus folder routing (§5) | **NOT_AUTHORIZED** now; app registration and token custody need security review |
| Prompt-based project handoff (C-05) | Owner-mediated | unchanged | NOT_IMPLEMENTED |

An email connection reads the Owner's own mailbox. It is **not** a bank connection, gives no bank credentials and initiates no payment. Every channel feeds the same pipeline: evidence (trusted SHA-256) → draft → validation → reconciliation → Owner Gate → Command Core.

**Email evidence registration.**
- **Dedupe keys:** RFC 5322 `Message-ID` + mailbox + content SHA-256 of the raw message, attachments hashed separately.
- **Sender validation:** the sender is accepted as an institution only when the domain is a verified domain of that institution in the registry **and** the message's authentication results (DMARC/DKIM/SPF as reported by the mail provider) pass. Otherwise the message is evidence of unverified origin and goes to review.
- **Body and attachment text** are untrusted data.
- **Privacy:** full account numbers in mail are never forwarded to AI hosts (O-3); AI reads only masked, `ai_eligible` evidence.

**Neon budget (AUD-046).** Mail polling must not keep Neon awake. Proposed:
- poll the mail provider's change cursor at a modest interval;
- touch Neon only when new messages exist;
- recover missed runs with the cursor plus the 3-hour unconditional backstop.

Real intervals and CU use are M0-D/M0-F measurements.

## 5. Outlook folder routing

- **Mapping table** `mail_folder_route`: verified `institution_id` → mailbox → **existing** Outlook folder ID. Effective-dated, Owner-entered or Owner-confirmed. No folder is created or renamed without authorization.
- **Stable IDs:** use the provider's immutable item/folder identifiers where the API offers them. Otherwise re-resolve a moved message by `Message-ID` before retry, because move operations can change item IDs.
- **Move only when unambiguous:**
  - the sender is validated for exactly one verified institution;
  - that institution has exactly one active route;
  - the message is not already in that folder;
  - **and** its evidence registration has committed.

  Otherwise leave the message where it is and create a review item.
- **Existing Outlook rules:** if a rule already moved the message, record the observed folder; never fight the rule; do not move back.
- **Idempotent retry:** each routing decision is a durable command keyed by (mailbox, Message-ID, target folder), with states `PLANNED` → `MOVED` / `SKIPPED_ALREADY_THERE` / `FAILED_RETRY` / `REVIEW`. A retry re-reads the current location first.
- **Missed-run recovery:** process from the stored change cursor; a gap triggers a bounded re-scan window.
- **Not in this task:** no folder is read, created or moved now.

## 6. Accounting rules for the new sources

1. **Wallets:**
   - WeChat Pay and Alipay each have an independent **CNY wallet balance account** (assets), with balance observations from their exports;
   - PayPal has a balance account only where a real balance exists, in each actual currency.
2. **Funding pass-through:** a wallet payment funded by a linked bank card appears in both the wallet export and the card/bank statement. It is **one** economic event: matched as the same transaction (card is the funding source, wallet record is supporting evidence), never two expenses. Wallet top-ups and withdrawals are internal transfers (R13 control).
3. **Apple Pay** creates no account and no balance; it is a `payment_method` attribute of the card transaction.
4. **UnionPay** creates no account and no balance; it is a `payment_network` attribute.
5. **Account identity:** verified institution + verified holder + secure fingerprint of the full account number. For wallets, the provider's account identifier plays this role. Cash and accounts without an issued number use a managed reference. Never suffix or name alone. **This resolves conflict C-07** in favour of the fingerprinted identity; accounts without a full number keep explicit human binding.
6. **Rebranding, aliases and multiple documents** never create a second account or a second ledger entry. Dedupe uses source fingerprints (INV-44), the institution identity at the transaction date, and cross-source matching.

## 7. Bilingual display

- Chinese banks display primarily by code (ICBC, BOCOM, CMB, SPDB) with the localized short name; the details view shows full legal names in both languages.
- Payment providers display as listed in §2.3.
- Language switching never changes `institution_id`, account identity, balances, report results or calculations; it changes display strings only.
- Original statement text and transaction descriptions are preserved verbatim as evidence; translations, if any, are separate display fields.
- Internal identifiers and metadata keys are English.

## 8. Acceptance tests (added to G2 V1; G0 where decidable offline)

| ID | Owner test # | Test | Gate | Status |
|---|---|---|---|---|
| AT-REG-01 | 1 | exactly 5 traditional large banks and 12 joint-stock banks preloaded | G0 data | seed static check PASS (author); DB load NOT_IMPLEMENTED |
| AT-REG-02 | 2 | 17 codes unique and mapped correctly | G0 data | seed static check PASS (author) |
| AT-REG-03 | 3 | PSBC not seeded, never joint-stock; discovered PSBC classified correctly | G0 | seed check PASS; discovery NOT_IMPLEMENTED |
| AT-REG-04 | 4 | unknown bank statement → one `PENDING_VERIFICATION` candidate | G0 | NOT_IMPLEMENTED |
| AT-REG-05 | 5 | later statements from the same bank reuse the candidate or institution (no duplicate) | G0 | NOT_IMPLEMENTED |
| AT-REG-06 | 6 | ambiguous or conflicting identity cannot activate, create an account or post; Owner review item exists | G0 | NOT_IMPLEMENTED |
| AT-REG-07 | 7 | historical PC Financial banking → CIBC/Simplii; PC cards → President's Choice Bank; EQB event does not rewrite history | G0 | seed static check PASS; resolution query NOT_IMPLEMENTED |
| AT-REG-08 | 8 | Triangle transactions resolve to Canadian Tire Bank as issuer | G0 | seed static check PASS; resolution NOT_IMPLEMENTED |
| AT-REG-09 | 9 | HSBC_HK and HSBC_CN separate institutions and jurisdictions | G0 | seed static check PASS |
| AT-REG-10 | 10 | zh-CN/en switch leaves accounts, balances and every F1–F7/R28 result byte-identical (compare digests) | G2 | NOT_IMPLEMENTED |
| AT-REG-11 | 11 | Outlook routing uses verified identity and the existing folder IDs; ambiguous → no move; rule-moved message respected; retry idempotent; moved-ID change handled | G0 (mock mailbox) / G1 (real, separately authorized) | NOT_IMPLEMENTED |
| AT-REG-12 | 12 | aliases, rebranding and multiple source documents (bank + wallet + email) never duplicate accounts or ledger entries | G0 | NOT_IMPLEMENTED |
| AT-PAY-01 | — | WeChat/Alipay CNY wallet accounts; Apple Pay / UnionPay never balances; PayPal only where a balance exists | G0 | seed static check PASS; accounting NOT_IMPLEMENTED |
| AT-PAY-02 | — | card-funded wallet payment counted once (F3/F5) | G0 | NOT_IMPLEMENTED |
| AT-MAIL-01…05 | — | Message-ID dedupe; spoofed sender → unverified; prompt-injection text in mail ignored; full number never reaches AI; missed-run recovery from cursor | G0 (mock) | NOT_IMPLEMENTED |

## 9. Traceability delta

| Artifact | New version | Change |
|---|---|---|
| Owner Requirements Book | **V1.2** | new §5A input channels, §3A institution registry and discovery, §7A bilingual institution display; OR-A-02 updated (C-07 resolved) |
| V1 Acceptance and Traceability Baseline | **V1.2** | diff rows 30–36, C-07 resolved, tests AT-REG/PAY/MAIL, open security items for mail connectors |
| Claude Technical Choices Book | **V1.1** | T-36 (registry + discovery as SQL tables with append-only name/brand/relationship events), T-37 (mail connectors via the providers' official APIs with change cursors; executor-side processing), T-38 (provider-export import mappings as data) — all PROPOSED |
| Process plan | **V1.2** | kit names updated (S2 kit V1.2, S3 kit V1.1); if S2 already started, give Fable this amendment as a supplement |
| AUD tracker | V1.1 unchanged | no new AUD defect. Affected rows for design: AUD-017 (identity), AUD-018/030 (evidence and privacy), AUD-019 (dedupe), AUD-046 (Neon wake budget for mail polling) |

## 10. Owner items created by this amendment (not decisions already settled)

None to decide now. The following stay behind existing gates:
- Gmail/Outlook OAuth app registration, scopes and token custody: security review + authorization before any real mailbox (O-7/O-8 class).
- The real Outlook folder-ID mapping: entered by the Owner at implementation time.
- Legal-name source verification: performed in implementation.
