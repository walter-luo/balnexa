# Regression record 2026-12-17 15:37 UTC — commit `c20f0edea368ba4b0d84183fb66e699bcb434eda`

- Branch: `v2/draft05-impl`
- Commit: `c20f0edea368ba4b0d84183fb66e699bcb434eda`
- Finished: 2026-12-17T15:37:18.300490+00:00
- Label: `pg16-c`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: WP12 part 2 (migration 9085). PostgreSQL 16, C collation, cluster bnx16. Three suites differ from a plain run. (1) run_s4_core29 AT-BKP-COPY-DRILL FAILED here (14:49 UTC): a race in the test's Drive mirror (it copied into inbox/ before the job had made that folder; TimeoutError, NO_RESTORED_HEADER), test harness only; fixed in f3686b4 and re-run there on all three servers, 2/2 PASS each (record 2026-12-17_f3686b4_core29-rerun). (2, 3) run_s4_core6 and run_s4_core7 were re-run on this same commit: at 15:00 UTC a suite started by hand on the same cluster ran harness drop_all, which dropped core6's database (AT-SIN-30 failed) and made core7's own drop_all fail on a role; the re-runs passed 8/8 and 5/5. The first outputs are kept as pg16.run_s4_core6.first_run.log and pg16.run_s4_core7.first_run.log.

**Totals:** 348 pass, 1 fail, 15 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| blackbox | 46 | 0 | 0 |
| pg16.run_br_acceptance | 40 | 0 | 15 |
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
| pg16.run_s4_core23 | 3 | 0 | 0 |
| pg16.run_s4_core24 | 1 | 0 | 0 |
| pg16.run_s4_core25 | 5 | 0 | 0 |
| pg16.run_s4_core26 | 3 | 0 | 0 |
| pg16.run_s4_core27 | 3 | 0 | 0 |
| pg16.run_s4_core28 | 1 | 0 | 0 |
| pg16.run_s4_core29 | 1 | 1 | 0 |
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
