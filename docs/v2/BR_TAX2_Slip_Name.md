# BR-TAX-2: income by the name on the slip (9094)

Status: Builder-tested; see `EVIDENCE/regression/` for the full regression of the branch. Not reviewed, not merged, not deployed. Builds on 9090
(PR #99) and is planned for the release after V2.0-R02.

## Owner decision

2026-12-22 01:14 UTC: "银行税务凭银行发的T5，是谁的名字就是谁的，联名账务无关". 01:16 UTC: "按T5姓名，需要拆分等指令".
In English: the income on a bank's T5 belongs to the person named on it, joint account or not; a split waits for the Owner's
instruction. Recorded in BR §12.3.

## The rule, per account, tax year, currency and tax character

| Slips of the account and year | Whose income | `attribution_basis` or reason |
|---|---|---|
| one name | that person, all of the ledger income | `SLIP_NAME` |
| two names, no instruction | unresolved | `SLIP_NAMES_SEVERAL` (the slip: `AWAITING_INSTRUCTION`) |
| any slip with the Owner's instruction | the instructed person or shares | `SPLIT_INSTRUCTION` |
| separate slips of several persons that add up to the ledger | each person's own slip amount | `SLIP_NAME` |
| separate slips that do not add up | unresolved | `SLIP_DIFFERENCE` |
| slips of several persons, none shows this character | unresolved | `SLIP_CHARACTER_MISSING` |
| no slip | the recorded tax allocation, as before | `RECORDED_SHARE` |
| no slip and no allocation | unresolved | `TAX_ALLOCATION_UNKNOWN` |

- The amount always comes from the ledger. A slip that differs is a `MISMATCH`; it never adds or removes income.
- Two slip classes that show the same income (T5 and RL3) count once per person.
- A slip is compared with the account's income of its currency less the other persons' slips of the same class. Until 9094
  it was compared with the taxpayer's recorded share.
- Returns of capital, cost pools and ownership views still use the recorded tax allocation and ownership.
- A reader who does not see every journal of an account gets `SLIP_PARTIAL_SCOPE` where slip amounts would decide.

## What 9094 changes

| Object | Kind | Notes |
|---|---|---|
| `bnx.tax_slip` | modified (9072) | `other_named_party_id`, `split` (one or two persons, shares total 100), `split_reason` |
| `bnx.tax_slips_at`, `bnx.tax_slip_owners` | new helpers | current slips with names, owners and duplicate numbering; whose income, or why it is not known |
| `cmd_record_tax_slip` | modified (9082) | the second name; `SLIP_NAMES_DIFFER` when the names are not the persons the slip's document was filed to; an amended slip keeps the second name and, for the same persons, the instruction; a slip is superseded once; an amended slip may change the person |
| `cmd_instruct_tax_slip_split` | new, tier 3, app only, CRA group `slips` | the instruction with its reason, or `withdraw`. Each is a new row that supersedes the slip with the same amounts, so earlier answers replay |
| `q_rp16_tax_income` | modified (9082) | the rule above; `attribution_basis`, `named_party_ids`, `split`; an AI connection reads only the persons it was consented to |
| `bnx.rpt_scope` | modified (9076) | the taxpayer filter of the report catalog also takes an account whose slip (that year or earlier) names the person |
| `bnx.rpt_b16` | modified (9076) | `extras.unattributed`: income of visible accounts with neither a slip nor a recorded share, which was missing from every person's RP-16; listed whatever the account filters |
| report definition RP-16 | version 3 | saved RP-16 reports show `DEFINITION_CHANGED`; a slip or instruction recorded later shows `COVERAGE_CHANGED` |

App: task "Split the income of a tax slip" (拆分税单收入), one language at a time.

## Tests

AT-BR-S10 `slip_name` (fixture `tests/fixtures/br/S10_slip_name.json`, oracle `br-oracle/1.30` `slip_names()`): nine accounts, twenty steps,
read at eight checkpoints for the household and per person, at an earlier ledger version, through the report catalog and by an
AI host consented to one of the two persons; 24 refusals. AT-BR-S10 `two_taxpayers` and AT-BR-S27 give the same figures as before.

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
