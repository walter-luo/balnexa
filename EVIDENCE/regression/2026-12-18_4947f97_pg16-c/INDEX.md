# Regression record 2026-12-18 15:10 UTC — commit `4947f978ec6b574d8e1a074a345b521f4448c4cb`

- Branch: `v2/draft05-impl`
- Commit: `4947f978ec6b574d8e1a074a345b521f4448c4cb`
- Manifest: `704fda7bb45520916552ca9b819832e4e1ad1e28020273eea41885a93f1a237f`
- Finished: 2026-12-18T15:10:08.503976+00:00
- Label: `pg16-c`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: final review closure first full run at 4947f97 (cluster pair bnx16/dev17s). BR, black-box 51/51, PWA 28/28 and dispatch simulation pass; BR 52 PASS, 0 FAIL, 3 NOT_TESTED of 55 (variants 106/0/3); one core failure: AT-INV-01 (run_s4_core1), the inventory's declared helper list lacked the three 9089 objects added by the closure (owner_authorization_scope, sin_command_has, note_text_problems); test list fixed in 39a0103. Gate BLOCKED by the three provider cases.

**Totals:** 368 pass, 1 fail, 3 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| blackbox | 51 | 0 | 0 |
| pg16.run_br_acceptance | 52 | 0 | 3 |
| pg16.run_g0 | 40 | 0 | 0 |
| pg16.run_s4_core1 | 11 | 1 | 0 |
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
