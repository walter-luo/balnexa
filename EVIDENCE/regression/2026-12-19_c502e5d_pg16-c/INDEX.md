# Regression record 2026-12-19 00:16 UTC — commit `c502e5d9d7d379aaf2a2e0eade7adf013abaa17d`

- Branch: `main`
- Commit: `c502e5d9d7d379aaf2a2e0eade7adf013abaa17d`
- Manifest: `704fda7bb45520916552ca9b819832e4e1ad1e28020273eea41885a93f1a237f`
- Finished: 2026-12-19T00:16:24.764688+00:00
- Label: `pg16-c`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: V2.0-R01 release candidate: main merge commit of PR #90 (tree identical to d5b648c); local run, three servers in parallel
- Failure: AT-BR-LIFE [upgrade_tool] only. The case dated its synthetic PRODUCTION_DEPLOY authorization on the UTC date; the upgrade tool checks the household's local date, so after 19:00 Toronto the first upgrade was refused (FIRST_UPGRADE_AUTHORIZATION_MISMATCH) and the rerun step failed. A test defect, fixed after the merge; every other suite passed.

**Totals:** 368 pass, 1 fail, 3 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| blackbox | 51 | 0 | 0 |
| pg16.run_br_acceptance | 51 | 1 | 3 |
| pg16.run_g0 | 40 | 0 | 0 |
| pg16.run_s4_core1 | 12 | 0 | 0 |
| pg16.run_s4_core10 | 7 | 0 | 0 |
| pg16.run_s4_core11 | 5 | 0 | 0 |
| pg16.run_s4_core12 | 8 | 0 | 0 |
| pg16.run_s4_core13 | 11 | 0 | 0 |
| pg16.run_s4_core14 | 5 | 0 | 0 |
| pg16.run_s4_core15 | 7 | 0 | 0 |
| pg16.run_s4_core16 | 3 | 0 | 0 |
| pg16.run_s4_core17 | 6 | 0 | 0 |
| pg16.run_s4_core18 | 12 | 0 | 0 |
| pg16.run_s4_core19 | 7 | 0 | 0 |
| pg16.run_s4_core2 | 12 | 0 | 0 |
| pg16.run_s4_core20 | 3 | 0 | 0 |
| pg16.run_s4_core21 | 6 | 0 | 0 |
| pg16.run_s4_core22 | 4 | 0 | 0 |
| pg16.run_s4_core23 | 6 | 0 | 0 |
| pg16.run_s4_core24 | 1 | 0 | 0 |
| pg16.run_s4_core25 | 5 | 0 | 0 |
| pg16.run_s4_core26 | 3 | 0 | 0 |
| pg16.run_s4_core27 | 3 | 0 | 0 |
| pg16.run_s4_core28 | 1 | 0 | 0 |
| pg16.run_s4_core29 | 2 | 0 | 0 |
| pg16.run_s4_core3 | 9 | 0 | 0 |
| pg16.run_s4_core30 | 1 | 0 | 0 |
| pg16.run_s4_core31 | 3 | 0 | 0 |
| pg16.run_s4_core4 | 11 | 0 | 0 |
| pg16.run_s4_core5 | 8 | 0 | 0 |
| pg16.run_s4_core6 | 8 | 0 | 0 |
| pg16.run_s4_core7 | 5 | 0 | 0 |
| pg16.run_s4_core8 | 8 | 0 | 0 |
| pg16.run_s4_core9 | 4 | 0 | 0 |
| pg16.run_s4_core_9011r | 11 | 0 | 0 |
| pwa_pg16 | 28 | 0 | 0 |
| sim | 1 | 0 | 0 |

BR acceptance (pg16.run_br_acceptance) counts leaves: Skip is NOT_TESTED (provider cases and later work packages).

Raw outputs are the `*.txt` files beside this index; per-suite result JSON files are under `results/`.
