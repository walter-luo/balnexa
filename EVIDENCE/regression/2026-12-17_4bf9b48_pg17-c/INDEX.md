# Regression record 2026-12-17 08:10 UTC — commit `4bf9b48b39367f770d454c249e4fba9f98814f49`

- Branch: `v2/draft05-impl`
- Commit: `4bf9b48b39367f770d454c249e4fba9f98814f49`
- Finished: 2026-12-17T08:10:02.771876+00:00
- Label: `pg17-c`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: WP12 PWA part 1 (no migration): full local regression on PG17 C (G0, 32 S4 core suites, BR acceptance with the WP12 node cases, black-box, PWA without the two cases the BR step runs); the dispatch simulation runs on PG16 only.

**Totals:** 344 pass, 0 fail, 18 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| blackbox | 44 | 0 | 0 |
| pg17.run_br_acceptance | 37 | 0 | 18 |
| pg17.run_g0 | 40 | 0 | 0 |
| pg17.run_s4_core1 | 12 | 0 | 0 |
| pg17.run_s4_core10 | 7 | 0 | 0 |
| pg17.run_s4_core11 | 5 | 0 | 0 |
| pg17.run_s4_core12 | 8 | 0 | 0 |
| pg17.run_s4_core13 | 11 | 0 | 0 |
| pg17.run_s4_core14 | 5 | 0 | 0 |
| pg17.run_s4_core15 | 7 | 0 | 0 |
| pg17.run_s4_core16 | 3 | 0 | 0 |
| pg17.run_s4_core17 | 6 | 0 | 0 |
| pg17.run_s4_core18 | 12 | 0 | 0 |
| pg17.run_s4_core19 | 7 | 0 | 0 |
| pg17.run_s4_core2 | 12 | 0 | 0 |
| pg17.run_s4_core20 | 3 | 0 | 0 |
| pg17.run_s4_core21 | 6 | 0 | 0 |
| pg17.run_s4_core22 | 4 | 0 | 0 |
| pg17.run_s4_core23 | 3 | 0 | 0 |
| pg17.run_s4_core24 | 1 | 0 | 0 |
| pg17.run_s4_core25 | 5 | 0 | 0 |
| pg17.run_s4_core26 | 3 | 0 | 0 |
| pg17.run_s4_core27 | 3 | 0 | 0 |
| pg17.run_s4_core28 | 1 | 0 | 0 |
| pg17.run_s4_core29 | 2 | 0 | 0 |
| pg17.run_s4_core3 | 9 | 0 | 0 |
| pg17.run_s4_core30 | 1 | 0 | 0 |
| pg17.run_s4_core31 | 3 | 0 | 0 |
| pg17.run_s4_core4 | 11 | 0 | 0 |
| pg17.run_s4_core5 | 8 | 0 | 0 |
| pg17.run_s4_core6 | 8 | 0 | 0 |
| pg17.run_s4_core7 | 5 | 0 | 0 |
| pg17.run_s4_core8 | 8 | 0 | 0 |
| pg17.run_s4_core9 | 4 | 0 | 0 |
| pg17.run_s4_core_9011r | 11 | 0 | 0 |
| pwa_pg17 | 29 | 0 | 0 |

BR acceptance (pg17.run_br_acceptance) counts leaves: Skip is NOT_TESTED (provider cases and later work packages).

Raw outputs are the `*.txt` files beside this index; per-suite result JSON files are under `results/`.

Correction (2026-12-17, after the push of this record): the original `pg17.run_s4_core1` output printed a 12-hex prefix of the synthetic ledger fingerprint, which the repository SIN scan (guard C6) read as a 9-digit number. `tests/py/run_s4_core1.py` now prints the whole fingerprint, and `pg17.run_s4_core1.txt` and `results/pg17/run_s4_core1/s4_core1_results.json` were replaced by a re-run of that suite alone on PG17 C with the changed test (12 PASS, 0 FAIL, the same count as the original run). The original files stay in the Git history (commit bbc1b5c), listed in `tools/s4/sin_repo_scan_allow.txt`.
