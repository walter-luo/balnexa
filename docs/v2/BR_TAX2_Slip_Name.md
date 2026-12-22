# BR-TAX-2: income by the name on the slip (9094)

Status: Builder-tested; see `EVIDENCE/regression/` for the full regression of the branch. Part of V2.0-R03 (PR #105). The first
independent review asked for changes (R03-04 to R03-08), its closure review for more (R03-07, R03-N01, R03-N02, R03-N04); they
are in this version and wait for the re-review. Not merged, not
deployed.

## Owner decision

2026-12-22 01:14 UTC: "银行税务凭银行发的T5，是谁的名字就是谁的，联名账务无关". 01:16 UTC: "按T5姓名，需要拆分等指令".
In English: the income on a bank's T5 belongs to the person named on it, joint account or not; a split waits for the Owner's
instruction. Recorded in BR §12.4.

## The rule, per account, tax year, currency and tax character

| Slips of the account and year | Whose income | `attribution_basis` or reason |
|---|---|---|
| one name | that person, all of the ledger income | `SLIP_NAME` |
| two names, no instruction | unresolved | `SLIP_NAMES_SEVERAL` (the slip: `AWAITING_INSTRUCTION`) |
| any slip with the Owner's instruction | the instructed person or shares | `SPLIT_INSTRUCTION` |
| separate slips of several persons that add up to the ledger | each person's own slip amount | `SLIP_NAME` |
| the same, but only if several forms of one person show separate income | unresolved | `SLIP_OVERLAP_UNKNOWN` |
| separate slips that do not add up in either reading | unresolved | `SLIP_DIFFERENCE` |
| slips of several persons, none shows this character | unresolved | `SLIP_CHARACTER_MISSING` |
| no slip | the recorded tax allocation, as before | `RECORDED_SHARE` |
| no slip and no allocation | unresolved | `TAX_ALLOCATION_UNKNOWN` |

- The amount always comes from the ledger. A slip that differs is a `MISMATCH`; it never adds or removes income.
- Two forms of one person (T5 and RL3, a federal and a provincial slip) may show the same income or separate income. No slip
  says which, so a person has at least the largest form and at most all forms together. When the largest forms of all persons add
  up to the ledger, these are the amounts. When the ledger lies above that and within the sum of all forms, the
  income waits (`SLIP_OVERLAP_UNKNOWN`). The Owner decides it with the split instruction: the same shares on every slip.
- Slips are told apart by the persons named, the account, the slip class, the jurisdiction and the currency. A second slip
  equal in all five is a `DUPLICATE`: it stays listed and counts once. When a bank really issues two slips of that kind, the
  amounts are summed in one slip that supersedes the first.
- A slip is compared with the account's income of its currency less the other persons' slips of the same class. Until 9094
  it was compared with the taxpayer's recorded share.
- When no form shows the account's whole income and all forms together may, the slip is `OVERLAP_UNKNOWN`, not a `MISMATCH`; the
  difference carries `"overlap": "UNKNOWN"`. It keeps the reconciliation open until the Owner explains the difference.
- Returns of capital, cost pools and ownership views still use the recorded tax allocation and ownership.
- A reader who does not see every journal of an account gets `SLIP_PARTIAL_SCOPE` where slip amounts would decide.

## What 9094 changes

| Object | Kind | Notes |
|---|---|---|
| `bnx.tax_slip` | modified (9072) | `other_named_party_id`, `split` (one or two persons, shares total 100), `split_reason` |
| `bnx.tax_slips_at`, `bnx.tax_slip_owners` | new helpers | current slips with names, owners and duplicate numbering; whose income, or why it is not known |
| `cmd_record_tax_slip` | modified (9082) | the second name; the persons must be persons, not organizations; `SLIP_NAMES_DIFFER` when the names are not exactly the persons the slip's document is filed to, and also while the document is unfiled or its filing is held; an amended slip keeps the second name and, for the same persons, the instruction; a slip is superseded once; an amended slip may change the person |
| `cmd_instruct_tax_slip_split` | new, tier 3, app only, CRA group `slips` | the instruction with its reason, or `withdraw`. Each is a new row that supersedes the slip with the same amounts, so earlier answers replay |
| `q_rp16_tax_income` | modified (9082) | the rule above; `attribution_basis`, `named_party_ids`, `split`; what an AI connection reads is below |
| `bnx.rpt_b16` | modified (9076) | gives the figures of `q_rp16_tax_income` for the accounts of the report's filters. The person is not an account filter: an account whose slip names the person is covered even if nothing records a share for them, and income nobody is recorded for is listed under `unresolved` |
| `bnx.rpt_tax_scope` | new helper | the accounts whose documents the person's report expects: a tax allocation in the year, or a slip naming the person |
| `bnx.ai_tax_all` | new helper | the reader is the app, or the AI connection is consented to every person of the household |
| `bnx.snapshot_decision` (9009), `q_snapshot_status` (9013), `q_snapshot_list` (9075), `bnx.snapshot_reasons_for` | modified, new helper | what an AI connection reads of saved reports, see below |
| `bnx.q_report` (9093) | modified | an older definition version answers only the replay of a saved report |
| `bnx.rpt_rp16_income_v2` (9093), `bnx.rpt_b16_v2` | new, frozen | the income rule and report body released in V2.0-R02. Saved RP-16/2 and RP-17/1 reports use them, so a saved report recomputes to its own bytes after the upgrade |
| report definition RP-16 | version 3; it states the accounts it covers (`scope_account_currency_ids`) | saved RP-16 reports show `DEFINITION_CHANGED`; a slip or instruction recorded later shows `COVERAGE_CHANGED` |

### What an AI connection reads

The rule (BR-MEM-4): what a connection reads must not change when a slip that names only somebody else is recorded, amended,
split or withdrawn, unless a consented person's own income changes with it. Two things are outside this rule: the household's
ledger version, which moves with every record and which the report and status replies state, and the following exception.

**Exception accepted by the Owner (2026-12-22 15:57 UTC, review finding R03-N05).** For a connection consented to some persons, a tax
report it saved (RP-16, RP-17) is marked `STALE` with `COVERAGE_CHANGED` after any later record of the household, a slip or not. The
mark therefore depends on the ledger version alone. It does not say that a slip was recorded, whose it is or its amount, and an ordinary
record at the same ledger version gives the same replies. BR-RPT-4 allows over-marking and forbids showing a stale report as current.
A precise mark, from what the connection may see, is a candidate for the next release.

| | Consented to every person (`bnx.ai_tax_all`) | Consented to some persons |
|---|---|---|
| Own taxable income | as in the app | as in the app; no `attribution_basis`, and the journals of the account's character, not of the person |
| Income of the account that is not theirs | as in the app | one neutral line `OUTSIDE_CONSENT` per account, currency and character, with the flag `INCOME_OUTSIDE_CONSENT`. It covers income of somebody else and income nobody was given yet, and does not say which. Shown only when the account concerns the person: own income, a recorded tax share of theirs or of nobody, or a slip that names them |
| Slips | as in the app | those that name a consented person, without the other name. Not compared with the ledger (`PARTIAL_SCOPE`, no differences), because the comparison would show the other slips |
| `MISSING_EVIDENCE` | no slip of the account | no slip of the account that names them |
| Accounts the report covers | tax share, slip or split | tax share or slip; not a split on somebody else's slip |
| Saved RP-16, RP-17, RP-18 | those this connection saved | the same; RP-16 and RP-17 only of the current rules (RP-16 version 3, RP-17 version 2) |
| Status of saved reports | as in the app | `COVERAGE_CHANGED` of a tax report after any later record, of another report only for a statement |

A tax report the app saved belongs to the household's view and is `NOT_AVAILABLE` to every AI connection. An older definition
version (RP-16/2, RP-17/1) followed other rules of consent: a live request for one is refused for everybody.
"Every person" counts all persons of the household, the Owner included. A person added later takes a connection back to the
second column until the Owner approves a new consent. With the taxpayer named, a connection reads that taxpayer only.

### Saved RP-16 reports of V2.0-R02

V2.0-R02 saves RP-16 as version 2 and RP-17 as version 1. Both recompute byte for byte after the upgrade, under their own
version, and show `DEFINITION_CHANGED`. An AI connection consented to every person replays its own; one consented to some persons gets
`NOT_AVAILABLE`. Version 1 of RP-16 was never the current version of a released database, so no
installed instance holds such a snapshot.

App: task "Split the income of a tax slip" (拆分税单收入), one language at a time.

## Tests

AT-BR-S10 `slip_name` (fixture `tests/fixtures/br/S10_slip_name.json`, oracle `br-oracle/1.32` `slip_names()`): nine accounts, twenty steps,
read at eight checkpoints for the household and per person, at an earlier ledger version, through the report catalog and by an
AI host consented to one of the two persons; 24 refusals. AT-BR-S10 `two_taxpayers` and AT-BR-S27 give the same figures as before.

AT-BR-S10 `slip_scope` (fixture `S10_slip_scope.json`, oracle `br-oracle/1.34` `slip_scope()`, written apart from
`slip_names()`, with hand-worked literals): one account with CAD and USD slips of two persons, federal and Quebec slips, an
account whose slip names a person without a recorded share, income nobody is recorded for, and slips that name a person the AI
host is not consented to; read by both persons and by the AI host, directly and through the report catalog, with the
completeness lists, and two forms of one person that are separate income, may overlap, or differ in either reading.
AT-BR-S10 `slip_consent` (fixture `S10_slip_consent.json`, oracle `slip_consent()`): slips in the other person's name are recorded
and amended one by one; after each, every reply the AI host can read is the same as before. From a report saved a moment ago, a
hidden slip (new, amended, or with its split) and ordinary records at the same number of ledger versions leave the same replies. AT-BR-S10 `replay_9089`: reports saved on a V2.0-R02 database (RP-01 to RP-18, both persons), the upgrade,
new slips, then every saved report is replayed; RP-16 and RP-17 recompute to the saved digest.

## CRA rules, read 2026-12-22

- [Completing the T5 slip](https://www.canada.ca/en/revenue-agency/services/tax/businesses/topics/completing-slips-summaries/financial-slips-summaries/return-investment-income-t5/t5-slip/completing-t5-slip.html): "If there are two recipients, enter both names." One T5 is enough for a joint account.
  So a joint account's T5 can carry two names, and that slip needs the Owner's instruction each year.
- [T4015](https://www.canada.ca/en/revenue-agency/services/forms-publications/publications/t4015/t5-guide-return-investment-income.html): no T5 is needed when a recipient's total is less than $50.
- [Line 12100](https://www.canada.ca/en/revenue-agency/services/tax/individuals/topics/about-your-tax-return/tax-return/completing-a-tax-return/personal-income/line-12100-interest-other-investment-income.html):
  for a joint account each holder reports a share "based on how much you contributed to the account", and interest is reportable
  without a slip. The Owner's rule follows the slip name. Where contributions differ from the name, the split instruction
  records the other shares; the system does not decide it.

## Limits

1. A slip carries at most two names and an instruction at most two persons.
2. An amended slip keeps the second name when none is given. To give the whole income to one person, instruct 100 for them.
3. An instruction belongs to one slip. Next year's slip starts without one.
4. `q_citation_check` knows a two-name slip by its first person only (unchanged).
5. The shares of a household whose slips may overlap are not proposed; the Owner instructs them.
