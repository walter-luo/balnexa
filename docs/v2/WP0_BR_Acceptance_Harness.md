# WP0 · BR V2.0 acceptance harness (Draft-05 §8.1)

Baseline: requirements commit `42fc0cb` (BR V2.0 Draft-05, SHA-256 `e8c5ec68…c0dc`), confirmed by the Owner on 2026-12-12 with engineering authorized on branch `v2/draft05-impl`.

## Parts

| Part | Path | Role |
|---|---|---|
| Registry | `tests/br/registry.json` | All 47 leaves (AT-BR-S01…S30 with S07a–d, INT-1…9, HOST, UI, QUEUE, REG, LIFE) with BR ids, findings, audit ids, work package, suite and provider-case note |
| Oracle | `tests/oracle/br_oracle.py` | Pure-Python §4.2 model; never calls the code under test; asserts the BR worked values carried in each fixture (`python tests/oracle/br_oracle.py` self-check) |
| Fixtures | `tests/fixtures/br/*.json`, `MANIFEST.sha256` | Synthetic only; manifest regenerated with `tests/br/make_manifest.py`; a run refuses a changed or unlisted fixture |
| Runner | `tests/py/run_br_acceptance.py` | Runs every leaf; PASS / FAIL / NOT_TESTED only; one evidence JSON per leaf variant plus `summary.json` with commit, versions, command, oracle and manifest hashes, expected, actual, duration |
| Cases | `tests/py/br_cases_*.py` | One module per work package; `@case(leaf, variant, fixture)` |

Command (CI step "BR V2.0 acceptance", and any isolated PostgreSQL 16 or 17):

    python tests/oracle/br_oracle.py
    python tests/py/run_br_acceptance.py --server pg16 --evidence out/br        # add --gate for the product gate

Without `--gate` the run fails on any FAIL or a broken manifest. With `--gate` it also fails on any NOT_TESTED or missing leaf (§8.1 Gate). Evidence is labelled `author-run` unless `BNX_REVIEWER_RUN` is set by the reviewer.

## First results (author-run, PG16.15 local, 2026-12-12)

| Leaf | Variant | Status | Note |
|---|---|---|---|
| AT-BR-S01 | worked | PASS | A 700, B 200, C 0, net 900, consumption 100, income 0, three movements, no income journal |
| AT-BR-S02 | bank_refund | PASS | A 717.50, net 917.50, consumption 80, fee 2.50 (fee posted as its own `Bank fees` expense journal) |
| AT-BR-S02 | card_refund | FAIL, since resolved | At WP0, F5/1 reported a card credit balance of CAD 20 as a negative liability instead of an asset with owed 0. Resolved by the RP-01 net worth query with BR §4.2 presentation (9062, commit `6933263`); the assertion was not changed. PASS locally and in CI from `6933263` on (CI green on `a202716`) |
| all others | — | NOT_TESTED | case not yet implemented, blocker names its work package |

The S02 failure was a real finding against BR §4.2 (refund row: "no double counting of a credit balance"; credit on a card is an asset). It was fixed in the code (RP-01, 9062), not by weakening the assertion. The table above is the WP0 snapshot; current results are in each work-package note.
