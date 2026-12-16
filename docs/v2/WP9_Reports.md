# WP9 reports: saved reports and stale dependencies (9075)

Status: AT-BR-S28 and AT-BR-INT-5 built (2026-12-16). AT-BR-S19 (report catalog), AT-BR-S17 (handoff and R34) and
AT-BR-S37 (recurring charges and RP-20) follow in later migrations of this work package. No member feature is added
(D2, D2a): the tests use the member that the household already has, to prove that current grants are applied to every
viewing of a saved report.

## What a saved report is (BR-RPT-4)

`cmd_create_report_snapshot` with `report_code` RP-nn runs the latest definition of that report at the current ledger
version with the given parameters and keeps, in one append-only row per snapshot:

| Kept | Where |
|---|---|
| query inputs (parameters, ledger version) | `report_snapshot_result.params`, `report_snapshot.filters` |
| effective grants (the account-currencies the actor saw) | `report_snapshot.projection_account_currency_ids` |
| ledger version, report definition version | `report_snapshot.ledger_version`, `report_definition_version` |
| FX policy and price cutoff | `report_snapshot.fx_policy`, `valuation_cutoff` |
| what the definition depends on | `report_snapshot_result.depends_on` (from `report_definition_dependency`) |
| result and its SHA-256 | `report_snapshot_result.result`, `result_sha256` (= `report_snapshot.content_sha256`) |
| archive reference and hash | `report_snapshot_artifact` (unchanged, 0107) |

Ownership, tax attribution, coverage, FX and price facts are versioned by the ledger version (every fact command takes a
new version), so the ledger version pins all of them; the dependency list says which of them the report reads.

`q_replay_snapshot` shows the saved result again, unchanged, with a digest check. With `recompute: true` it runs the same
definition version at the saved ledger version under the saved scope and returns `recompute_matches`: the SHA-256 of the
recomputed result equals the saved one (BR-INT-5). The saved scope is applied by narrowing `bnx.actor_visible_acs` for that
one call (`bnx.rpt_scope_limit`, transaction-local); it can only narrow what the actor sees now, never widen it.

## Stale reasons

Each report definition version declares what it depends on (`report_definition_dependency`): `ledger`, `opening`,
`ownership`, `tax_allocation`, `coverage`, `fx`, `price`. A saved report is STALE with every reason that applies:

| Reason | Trigger (recorded after the saved ledger version) | Depends on |
|---|---|---|
| `LEDGER_CHANGED_IN_SCOPE` | a posting on an account-currency in scope, dated on or before the report date | ledger |
| `BACKDATED_CORRECTION` | a correction of such a posting | ledger |
| `OPENING_REVISED` | an opening baseline of an account-currency in scope (R-BAL keeps `ANCHOR_CHANGED`) | opening |
| `OWNERSHIP_CHANGED` | a legal or beneficial owner of an account in scope | ownership |
| `TAX_ALLOCATION_CHANGED` | who is taxed on an account in scope | tax_allocation |
| `COVERAGE_CHANGED` | a statement of a period the report covers, or a slip of a year it covers, on an account in scope | coverage |
| `FX_CHANGED` | an FX quote or override, for a report that converts (its definition depends on FX, or it was saved with a reporting currency) | fx |
| `PRICE_CHANGED` | a price of an instrument held in scope | price |
| `DEFINITION_CHANGED` | a newer version of the report's definition | always |

Over-marking is allowed by BR-RPT-4 (a quote of any pair marks a converting report stale); showing a stale report as
current is not. R-BAL/1 keeps its 9013 behaviour.

Definitions and their dependencies in 9075:

| Report | Query | Depends on |
|---|---|---|
| RP-01/1 | `q_rp01_net_worth` | ledger, opening, ownership, coverage |
| RP-10/1 | `q_f4_investments` | ledger, opening, coverage, fx, price |
| RP-13/1 | `q_rp13_currency_position` | ledger, opening, coverage, fx |
| RP-15/1 | `q_rp15_unresolved_funds` | ledger, opening, coverage |
| RP-16/1 | `q_rp16_tax_income` | ledger, ownership, tax_allocation, coverage, fx |

## Revocation first

ACCESS_REVOKED (the 0107 decision: the member is no longer active, the AI connection is revoked, or an account-currency of
the saved scope is no longer visible) comes before any status and discloses nothing: the status is only
`{snapshot_id, status}`, the replay and the archived copy (the Drive proxy) are refused, the list shows only the id and the
status, and a revoked report is not listed under its report code. Current grants wider than the saved ones do not change
the saved result; narrower ones refuse it whole.

## Internal choices (applied and listed)

1. Saved RP reports reuse the 0107/9013 snapshot rows; the exact result sits beside them in `report_snapshot_result`
   (append-only, class F), so R-BAL snapshots and their tests are unchanged.
2. The dependency classes are data per definition version, not code per report, so a new report declares them with its
   definition.
3. The recompute uses a transaction-local setting that narrows the visible account-currencies; no report function needed
   a new parameter.
4. A revoked snapshot is listed with its id and status only (before 9075 the list showed its report code and dates).
5. The coverage reason looks only at statements whose period starts on or before the report date and slips of a year up to
   the report's year.
6. RP-16 gets its report definition (it had a query but no definition); RP-10 points at the F4 query until the catalog
   work of AT-BR-S19 gives it its own.

## Tests

`tests/py/br_cases_wp9.py`, fixture `tests/fixtures/br/S28_saved_reports.json`, oracle `saved_reports()` and
`historical_replay()` in `tests/oracle/br_oracle.py` (br-oracle/1.16).

- AT-BR-S28 `each_dependency_revocation_first`: nine dependencies, each on a report saved just before its change; three
  changes that must not mark it stale (a posting after the report date, an FX quote for a native report, a statement of a
  later period); revocation of the member's own saved report with an archived copy.
- AT-BR-INT-5 `historical_replay`: the member saves RP-01 over A and B, a backdated correction follows; the saved result
  and an exact recompute keep the original SHA-256; RP-01 now shows the corrected figures (A 1080.00 → 1075.00,
  CAD 1280.00 → 1275.00); with E granted later the saved result and its recompute are unchanged (RP-01 now 1325.00); with B
  withdrawn both are refused.
