# WP6 tax: distributions, return of capital, slips, RP-16 (9072), the tax document index (9073), filing on arrival and the tax package (9074)

Status: AT-BR-S27 and AT-BR-S10 built (2026-12-16); AT-BR-S36 (filing on arrival and the tax package) built on the two
recommended usage options while the Owner's answers are pending (see "S36 usage choices"). Tax facts stay apart from the
economic ledger: a slip is evidence reconciled to ledger income and never adds income; a tax character, regime or
allocation that is not recorded stays unknown and goes to review. No member feature is added (D2, D2a).

Superseded in part by 9094 (Owner decision 2026-12-22): the name on the slip or the Owner's split instruction decides the
taxpayer; the recorded tax allocation applies only without a slip. See `BR_TAX2_Slip_Name.md`.

## Owner decisions applied (2026-12-16 12:24Z rule, confirmed for these items at 13:04Z)

These design choices were taken as recommended and are recorded here as Owner decisions. At 13:04Z the Owner refined
the rule ("要我决定的这次按你的建议做，以后还是要列出来。内部结构的问题按你的建议，但功能，使用的问题我要决定。"): the
items below stand as recommended and were listed to the Owner; from now on functional and usage choices go to the Owner
first, and internal choices are applied and listed. None of this covers merge, deploy, real data or paid services.

1. A tax year is the calendar year (Canadian individuals). Another jurisdiction's year is not assumed.
2. An account without a recorded tax regime is listed for review (`REGIME_UNKNOWN`), never assumed taxable. A regime can
   now be recorded on deposit accounts too, since a registered plan can be a savings deposit (`cmd_record_tax_regime`).
3. Foreign amounts are converted on the `tax` FX basis of the income date (S25). A missing rate is `FX_MISSING` with no
   converted figure; another basis is never substituted.
4. No threshold for an expected slip: any taxable income on an account without a slip of the year is listed as
   `MISSING_EVIDENCE`. Filing thresholds are rules that change; none is hard-coded (BR-TAX-7).
5. A return of capital that would make the cost base negative is flagged `ACB_NEGATIVE` with the figures withheld. The
   deemed-gain treatment is not applied by the system; it is an exceptional case for review.
6. A reinvested distribution adds what was reinvested (gross less withholding) to the cost base, as a new lot.
7. A slip reconciliation on an account with a journal of the year that the actor cannot see whole is `PARTIAL_SCOPE`,
   never a `MISMATCH` built on a partial ledger.
8. Least privilege for tax documents: a connection that does not see every account sees only filed documents tied to an
   account whose every account-currency it sees (a slip, an account's annual tax summary). Returns, assessments,
   reassessments, receipts and documents held for review are for the full view (the Owner) only.

Internal choices (applied and listed): the new tables are append-only and flag-enforced on their account; a document
filing points at its original (9011 pipeline or an evidence reference) and stores no government identifier; a
reassessment is a new revision of its assessment (`revision_of`), and a later filing of the same document replaces the
earlier one (`supersedes_id`), so nothing is overwritten.

## What 9072 adds

| Object | Kind | Notes |
|---|---|---|
| `bnx.investment_distribution` | table, append-only, class F, flag-enforced | cash, reinvested or return of capital; tax character (`interest`, `eligible_dividend`, `other_dividend`, `foreign_income`, `capital_gain_distribution`, `other_income`, `return_of_capital`, `unknown`); withholding; the journal |
| `cmd_record_distribution` | command, tier 2, app only | the journal must evidence the amount: income lines for a distribution (`INCOME_NOT_EVIDENCED`), the account's outflow for a return of capital (`MOVEMENT_NOT_EVIDENCED`); a reinvested distribution creates its lot |
| `q_tax_cost_pools` | modified (9070) | a return of capital reduces the pool; `return_of_capital` per pool; `ACB_NEGATIVE` |
| `cmd_record_tax_regime` | modified (9070) | investment and deposit accounts |
| `bnx.tax_slip` | table, append-only, class E, flag-enforced | per taxpayer, tax year, account and slip class (the 9011 document classes); amounts by character and withholding; optional explanation codes per character; amended slips supersede; the original stays in the 9011 document pipeline (`discovery_id`), nothing of a government identifier is stored |
| `cmd_record_tax_slip` | command, tier 3, app only | |
| `q_rp16_tax_income` | query, `finance.read`, `fin.reports.tax_income` | RP-16 for one calendar tax year, optionally one taxpayer |

## What 9073 adds

| Object | Kind | Notes |
|---|---|---|
| `bnx.tax_document` | table, append-only, class E, flag-enforced | one filing of one tax document: class (as in 9011), taxpayer, tax year, jurisdiction, issued on, issuer, account where the document is about one account, amount where extracted; the original by `discovery_id` or `evidence_ref`; `revision_of` (reassessment), `supersedes_id` (refiling) |
| `bnx.tax_documents_at(v)` | helper | the current filings at a ledger version |
| `bnx.tax_document_revision(id)` | helper | 1 for an original, 2 for its first reassessment, and so on |
| `cmd_file_tax_document` | command, tier 3, app only | taxpayer or tax year missing = `HELD_FOR_REVIEW`, never guessed; a revision must have the same taxpayer and year as the document it revises |
| `q_tax_documents` | query, `finance.read`, `fin.tax.documents` | current filings with state, revision and the original's SHA-256 and name from the pipeline; `HELD_FOR_REVIEW` and `PARTIAL_SCOPE` warnings; decision 8 for partial views |

## RP-16 (q_rp16_tax_income)

Items of the year come from visible journals (every account line visible, as in every report):

- a recorded distribution, with its character;
- the interest included in a disposal's proceeds (`income_component`, 9070);
- otherwise interest by economic type (`interest_income`; the interest of a loan collected or repaid, attributed to its
  receivable), and an `investment_income` journal with no distribution record as character `unknown`.

Each item is classified by the account's regime and the tax allocation on its date:

| Section | Content |
|---|---|
| `taxable` | per taxpayer, account-currency and character: native amount, withholding, amount on the tax FX basis, journals |
| `totals` | per taxpayer and character in the reporting currency (null when a rate is missing) |
| `return_of_capital` | per taxpayer and account; not income; the pools apply it |
| `outside` | registered regime (`NOT_TAXABLE_REGIME:<regime>`); the income stays in the economic view (F3) |
| `review` | `TAX_CHARACTER_UNKNOWN`, `REGIME_UNKNOWN`, `INCOME_ACCOUNT_AMBIGUOUS` |
| `unresolved` | `TAX_ALLOCATION_UNKNOWN`, `UNALLOCATED_SHARE`: never split by an assumed share |
| `slips` | per slip: `MATCHED`, `EXPLAINED_DIFFERENCE`, `MISMATCH`, `UNVERIFIED` (no evidence), `NOT_APPLICABLE` (registered), `DUPLICATE` (a second slip of the same taxpayer, account and class that does not supersede), `PARTIAL_SCOPE`; per account with taxable income and no slip: `MISSING_EVIDENCE` |

## AT-BR-S27 (fixture `tests/fixtures/br/S27_tax_income.json`, oracle `br-oracle/1.14` `tax_income()`)

Cost 100 in a taxable account, a reinvested eligible distribution of 10 and a return of capital of 4: tax cost base 106,
taxable income 10, return of capital 4 (not income). A TFSA distribution of 7 stays in F3 and adds nothing to taxable
income. A distribution of unknown character goes to review; a return of capital of 8 on a cost of 5 is `ACB_NEGATIVE`.
The T3 slip of the year is `MATCHED` and the totals are the same before and after it; before it, the income is
`MISSING_EVIDENCE`. An AI host that sees only the taxable account cannot see the purchase or the return of capital (both
touch the bank account), so the slip is `PARTIAL_SCOPE` for it. Negative cases: a distribution on a bank account, a
reinvested distribution without units, income not in the journal, a return of capital on an inflow, a character that
disagrees with the kind, a slip from an AI host, a slip with an unknown character, a tax year out of range.

## AT-BR-S10 (fixture `tests/fixtures/br/S10_tax_two_taxpayers.json`, oracle `br-oracle/1.14` `tax_income()`, `tax_documents()`)

Joint deposit J: interest of 100 in 2025 is P1 70.00 and P2 30.00 by the documented tax allocation for 2025; the
allocation ends on 2026-01-01, so the 2026 interest of 100 is `unresolved` (`TAX_ALLOCATION_UNKNOWN`), never split. USD
account G is held 50/50 beneficially but allocated 100/0 for tax by separate evidence: its foreign dividend of USD 20.00 is
P1's, CAD 27.00 on the tax basis (1.35). P2's T5 recorded twice gives exactly one `DUPLICATE`; G has no slip, exactly one
`MISSING_EVIDENCE`; taxable figures are equal before and after the slips. The assessment and the reassessment of P1 are
both kept (revisions 1 and 2), and filing documents posts no journal. An AI host that sees only G sees G's income, no slip
on J, only the document tied to G and nothing of P2. Negative cases: a reassessment of another taxpayer or year, a
document without evidence, a lower-case class, filing from an AI host, filing by a member.

## S36 usage choices (Owner decisions, 2026-12-16)

Two usage questions went to the Owner on decision cards; the Owner chose the recommended option of each on 2026-12-16
(14:23Z and 14:24Z), and 9074 implements both.

- Who a tax document belongs to: **the name printed on the document**, decided by the Owner 2026-12-16 14:24Z. A document is filed to the recorded
  person whose name, or one of whose recorded aliases, is printed on it; a slip naming two people is filed to each; a
  name that matches nobody or more than one person is held (`TAXPAYER_UNKNOWN`, `TAXPAYER_AMBIGUOUS`), never guessed.
  Alternatives offered: a Drive inbox per person; the Owner confirms each document in the app.
- Package index format: **CSV**, decided by the Owner 2026-12-16 14:23Z (RFC 4180, CRLF, UTF-8). Alternatives offered:
  CSV plus a PDF rendering; a Google Sheet.

Internal choices (applied and listed): names are compared in a fixed form (`bnx.name_key`: compatibility decomposition,
accents dropped, ASCII letters in lower case, ASCII punctuation and spaces as one space; other scripts compared as
written, the same in every database collation); aliases are append-only events (`set`, `ended`); the Executor's extraction
rides on the existing DOC_PROCESS verdict of a TAX-module document (key `tax`), so filing on arrival needs no new job or
staging kind, and a re-scan files nothing again; a document is filed whatever its SIN scan verdict, because the package
holds originals as issued (D9); the issuer is the registry institution when known, else the printed issuer name; the
package is a database record (index and missing list as CSV text with SHA-256, the files with their pipeline source
references), reused while its digest is unchanged; the package digest is SHA-256(SHA-256(index) || SHA-256(missing));
reading a package is for the app only (no AI connection can be consented to it). Follow-ups: the Executor's extraction
step that reads the printed fields and sends the `tax` key (a provider step, NOT_TESTED; the test stages synthetic
extractions), the Executor job that copies
the originals into a restricted Drive folder (a new job kind; provider step NOT_TESTED), and moving the tax document
queries to the `tax.read` consent with its taxpayer subset (9009/9055), which partial views would then use instead of
decision 8's account rule. The legacy 9011 redaction declaration still applies to archiving, not to filing.

## What 9074 adds

| Object | Kind | Notes |
|---|---|---|
| `bnx.name_key(text)` | helper | the comparison form of a printed name |
| `bnx.party_alias`, `cmd_record_party_alias` | table (append-only, class E); command, tier 3, app only, the Owner only (9160) | another name a person's documents are printed with; `ended` withdraws it; persons only. Only names the Owner recorded, members and persons the Owner entered answer a printed name (9160) |
| `bnx.tax_names_resolve(names)` | helper | every printed name must match exactly one person |
| `bnx.tax_document` | modified (9073) | `issuer_name`, `printed_names`, `hold_reason`, `recorded_via` (`app` or `executor`) |
| `bnx.tax_file(...)` | helper | validation, resolution and the filings, shared by the app and the Executor |
| `cmd_file_tax_document` | modified (9073) | `printed_names` instead of `taxpayer_party_id`; returns every filing |
| `q_tax_documents` | modified (9073) | the full view also shows `hold_reason`, `printed_names`, `issuer_name`, `recorded_via` |
| `bnx.wrk_doc_validated` | modified (9011) | an optional `tax` extraction (tax year, printed names, issuer, amount, currency, jurisdiction, issued on) on a TAX-module verdict files the document on arrival |
| `bnx.tax_slip_class`, `bnx.csv_field` | helpers | information-slip classes; one RFC 4180 field |
| `bnx.tax_package`, `bnx.tax_package_content` | table (append-only, class E); helper | index CSV (`document_type,issuer,tax_year,revision,amount,currency,original_name,sha256`), missing CSV (`basis,document_type,issuer,account,tax_year`; `PREVIOUS_YEAR_SLIP` and `LEDGER_INCOME` from RP-16 `MISSING_EVIDENCE`), files, digests |
| `cmd_create_tax_package` | command, tier 3, app only | unchanged inputs give the same package (`reused`); posts and sends nothing |
| `q_tax_package` | query, app only, full view only | one package |

## AT-BR-S36 (fixture `tests/fixtures/br/S36_tax_filing.json`, oracle `br-oracle/1.15` `tax_filing()`)

Two synthetic taxpayers (P1 has the alias "S. T. One", printed on P1's T5s), tax years 2024 and 2025: a T4, a T5, an RRSP
contribution receipt, a medical receipt and a donation receipt per taxpayer-year, plus P1's 2024 T5008, and a 2025
donation receipt printed with an unrecorded name. The 22 documents arrive in shuffled order through the document pipeline
(discovery, then the DOC_PROCESS verdict carrying the extraction). Expected: 21 filed to the fixture's taxpayer, year and
class; the unidentified receipt held (`TAXPAYER_UNKNOWN`) and filed nowhere. The package of P1 2025 equals the oracle's
index and missing list byte for byte (five originals with their SHA-256; one missing slip, the T5008 received in 2024),
with nothing of P2 or of 2024; re-creating it, also after a P2 filing and after the Owner resolves the held receipt to P2,
reuses the same package with identical hashes. Also checked: a joint slip is filed to both persons; an alias shared by two
persons holds (`TAXPAYER_AMBIGUOUS`) until one of them ends it; a document without a tax year is held
(`TAX_YEAR_UNKNOWN`); a re-scan files nothing again; zero journal entries and zero outbox messages. Negative cases: an
extraction on a FINANCE-module document or with an unknown key (verdict rejected), printed names together with a
taxpayer, an alias of an organization, a package created by an AI host (`FORBIDDEN_CHANNEL`), read by an AI host
consented to `tax.read` for that very taxpayer (`SCOPE_NOT_CONSENTED`), created by a member (`FORBIDDEN_ROLE`).

## Sources

The rules behind the fixture values are documented CRA treatments, checked 2026-12-16 for the design only; fixture
amounts are synthetic and never establish tax treatment. Before any tax output is relied on, the rule of that tax year
is verified when used (BR-TAX-7).

- CRA, "Tax treatment of mutual funds" (page dated 2026-02-05): a reinvested distribution changes the average cost per
  unit; "A return of capital will reduce the adjusted cost base (ACB)"; when the ACB of trust units becomes negative,
  "the negative amount is deemed to be a capital gain in the year" and the new ACB is deemed to be zero. Decision 5 keeps
  that case for review (`ACB_NEGATIVE`) rather than applying it silently:
  https://www.canada.ca/en/revenue-agency/services/tax/individuals/topics/about-your-tax-return/tax-return/completing-a-tax-return/personal-income/line-12700-capital-gains/completing-schedule-3/tax-treatment-mutual-funds.html
- CRA, "Line 12700 – Special rules and other transactions" (identical properties, average cost):
  https://www.canada.ca/en/revenue-agency/services/tax/individuals/topics/about-your-tax-return/tax-return/completing-a-tax-return/personal-income/line-12700-capital-gains/special-rules-other-transactions.html
- CRA, "RRSP contribution receipt" (contributions in the first 60 days of a year are reported for the previous tax year,
  both periods on line 24500): the tax year of a receipt is the year the receipt states, as extracted; the fixture's
  receipts state their year:
  https://www.canada.ca/en/revenue-agency/services/tax/individuals/topics/about-your-tax-return/tax-return/completing-a-tax-return/tax-slips/understand-your-tax-slips/rrsp-contribution-receipt-slip-information-individuals.html
