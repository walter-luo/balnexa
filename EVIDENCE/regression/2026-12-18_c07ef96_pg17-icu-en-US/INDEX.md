# Regression record 2026-12-18 06:45 UTC — commit `c07ef96e7e87fdd244744e77068d25892061f936`

- Branch: `v2/draft05-impl`
- Commit: `c07ef96e7e87fdd244744e77068d25892061f936`
- Finished: 2026-12-18T06:45:23.234652+00:00
- Label: `pg17-icu-en-US`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: WP14 final full run at c07ef96 (the three servers in parallel, disjoint cluster pairs). All core suites and G0 40/40 pass; BR 52 PASS, 0 FAIL, 3 NOT_TESTED of 55 (the three provider cases of tests/br/not_tested_register.json); BR gate BLOCKED until the Owner accepts them; black-box 51/51; PWA 28/28. Database locale provider ICU, en-US.

**Totals:** 367 pass, 0 fail, 3 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| blackbox | 51 | 0 | 0 |
| pg17.run_br_acceptance | 52 | 0 | 3 |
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
| pg17.run_s4_core23 | 5 | 0 | 0 |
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
| pwa_pg17 | 28 | 0 | 0 |

BR acceptance (pg17.run_br_acceptance) counts leaves: Skip is NOT_TESTED (provider cases and later work packages).

Raw outputs are the `*.txt` files beside this index; per-suite result JSON files are under `results/`.
