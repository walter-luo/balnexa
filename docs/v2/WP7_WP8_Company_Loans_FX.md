<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# WP7 company movements and WP8 currency conversion (9064)

## WP8 FX: `cmd_record_fx_conversion`, RP-13 (9064)

BR-ACC-7, BR-ACC-12; AT-BR-S05.

- `cmd_record_fx_conversion` (tier 2): one `fx_conversion` journal between two household asset account-currencies at the
  source document's settlement rate: from -x, FX bridge(from) +x, FX bridge(to) -y, to +y. The bridges are the system
  `fx_trading` ledger accounts "FX conversion CUR" (`bnx.fx_bridge_account`); before 9064 no app command could name them.
  An optional fee is its own expense line in the same journal (spending, BR §4.2). `to_amount` must equal
  `from_amount x settlement_rate` to the minor unit; evidence is required; the rate is stored as an `EVIDENCED_SETTLEMENT`
  quote linked to the journal. Never income, never a valuation posting.
- RP-13/1 `q_rp13_currency_position`: per currency the RP-01 known position, unresolved amounts beside it, and the valuation in
  the reporting currency (default CAD) with rate, quality, rate date and source from `fx_rate_at`; FX_MISSING and no total when
  a rate is missing; the conversions of the period with native amounts, legs, settlement rate, source and dates.

AT-BR-S05: USD 100 at 1.35 with a CAD 2 fee gives USD -100, CAD +135 settlement, CAD -2 fee, net CAD +133; the reference
quote 1.36 values the USD 100 at CAD 136 before the conversion (REFERENCE, rate date and source shown); no other journal.
Refused: amounts that disagree with the rate, same currency, no evidence.

## WP7 company movements: AT-BR-S18

BR-INST-6. The existing economic types already classify by nature: salary is `income`, a repayment of the household's
receivable is `loan_principal_collected`, a repayment of what the household owes is `loan_principal_repayment`. S18 asserts
cash +140, receivable -40, income 100 (and the payable direction separately), with no company account or ledger account and no
internal-transfer classification. Intake must not classify such lines as internal transfers automatically; that rule is
exercised on the statement intake path in WP4.

## Evidence (local PG16 16.15)

All implemented AT-BR leaves PASS: S01, S02 x2, S03 x2, S04, S05, S07a-d, S18 x2, S23, S24 worked and never_automatic
(S24 stayed NOT_TESTED as a leaf until its statement variants ran; see `WP3_Unresolved_Funds.md`). Oracle `br-oracle/1.4`.

## WP8 FX bases: AT-BR-S25 (9067, 2026-12-16)

BR-ACC-7; finding V4-05. `bnx.fx_rate_at` (the one rate other readers use: override, then settlement, then reference) is
unchanged.

- `fx_quote.quality` gains `TAX`, a rate on the tax basis; `cmd_record_fx_quote` accepts it (a rate is required).
- `q_fx_contexts` (finance.read): settlement (an evidenced rate of that exact date), reference (newest reference on or
  before the date, STALE after 7 days) and tax (a TAX quote of that exact date) side by side, each with rate, rate date,
  basis, quality and source, and with `amount` the amount converted on each basis (half-even to the quote currency's minor
  units). A quote recorded MISSING for that exact date (a holiday) makes every basis of that date MISSING with a null rate
  and amount; nothing is filled from another day. An owner override is not a basis and is not shown here.
- `cmd_fx_valuation_run` (app only; tier 2, tier 3 with `override_rate`, which needs a reason) and `q_fx_valuation_runs`:
  a valuation of one amount on one basis for one run. The override applies to that run only; the run keeps the original
  basis rate, quality, source and rate date, the actor and the reason (append-only `fx_valuation_run`).

AT-BR-S25 (`S25_fx_contexts.json`, oracle `br-oracle/1.10`): USD 100 on 2025-06-30 gives CAD 135.00 / 136.00 / 137.00 on
the settlement / reference / tax bases with their dates and sources; on the holiday 2025-12-25 every basis is MISSING and
null although 2025-12-24 has reference and tax quotes; an Owner run with override 1.38 returns 138.00 and keeps 1.36, the
actor and the reason; the next run returns 136.00; `fin.fx.rate` still reads the settlement rate. Refused: override from an
AI host (FORBIDDEN_CHANNEL), from a member (FORBIDDEN_ROLE), without a reason (VALIDATION_FAILED). Local PG16: PASS.

**Owner decision 2026-12-16 (holiday rule):** kept as built. A date with a quote recorded MISSING (a holiday) shows every
basis as MISSING with a null rate and amount; no rate is carried over from an earlier day. A valuation that must have a
figure on such a date uses an Owner override run with a reason (tier 3), which keeps the original MISSING basis beside it.

## WP7 remainder: what S11 and S26 need (not started)

| Leaf | Built today | Gap |
|---|---|---|
| AT-BR-S11 identical-property pooling, partial sale, maturity, missing price | Lots, disposals, valuations per account (9012, AT-INVL-01); realized and unrealized split; missing NAV flagged | No pooled adjusted cost per taxpayer and property across accounts; no exclusion by taxpayer and registration regime; maturity expected versus actual with evidenced interest is not one view. Needs a pool table or query keyed by taxpayer, instrument and regime, and RP-10/RP-11 reads |
| AT-BR-S26 joint 60/40, internal and external loans | Ownership facts with shares (`record_ownership`, `ownership_at`, AT-OWN-05); intra-household loans and R28 consolidation (AT-R28-CONS) | No per-person position that splits a joint balance by beneficial share and keeps unallocated shares unknown; consolidation must eliminate only matched, accessible internal legs (loan 50, interest 5) and keep the external receivable 30 and its income; partial scope shown. Belongs with RP-01 ownership and RP-12 |

Both use the existing persons of the data model (holder, beneficial owner, taxpayer stay distinct persons, D2); neither adds
a member feature.
