# Regression record 2026-12-22 16:55 UTC — commit `53ce6ec11ffb07093cd59610df201c059450168f`

- Branch: `release/next-integration`
- Commit: `53ce6ec11ffb07093cd59610df201c059450168f`
- Manifest: `1cf508cff445973b7cbbc5f93abbadff56d05d36a5b89936c265cd4cfabda859`
- Finished: 2026-12-22T16:55:53.758524+00:00
- Tree: clean (`git status --porcelain` empty in the run of pg16)
- Label: `pg16-c`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: Test of R03-N05 added; release code unchanged since 0355531 (same manifest), clean worktree

**Totals:** 390 pass, 0 fail, 0 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| blackbox | 55 | 0 | 0 |
| pg16.run_br_acceptance | 57 | 0 | 0 |
| pg16.run_g0 | 40 | 0 | 0 |
| pg16.run_s4_core1 | 12 | 0 | 0 |
| pg16.run_s4_core10 | 7 | 0 | 0 |
| pg16.run_s4_core11 | 5 | 0 | 0 |
| pg16.run_s4_core12 | 8 | 0 | 0 |
| pg16.run_s4_core13 | 11 | 0 | 0 |
| pg16.run_s4_core14 | 5 | 0 | 0 |
| pg16.run_s4_core15 | 8 | 0 | 0 |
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
| pg16.run_s4_core25 | 6 | 0 | 0 |
| pg16.run_s4_core26 | 3 | 0 | 0 |
| pg16.run_s4_core27 | 3 | 0 | 0 |
| pg16.run_s4_core28 | 1 | 0 | 0 |
| pg16.run_s4_core29 | 2 | 0 | 0 |
| pg16.run_s4_core3 | 9 | 0 | 0 |
| pg16.run_s4_core30 | 1 | 0 | 0 |
| pg16.run_s4_core31 | 3 | 0 | 0 |
| pg16.run_s4_core32 | 3 | 0 | 0 |
| pg16.run_s4_core4 | 11 | 0 | 0 |
| pg16.run_s4_core5 | 8 | 0 | 0 |
| pg16.run_s4_core6 | 8 | 0 | 0 |
| pg16.run_s4_core7 | 5 | 0 | 0 |
| pg16.run_s4_core8 | 8 | 0 | 0 |
| pg16.run_s4_core9 | 4 | 0 | 0 |
| pg16.run_s4_core_9011r | 11 | 0 | 0 |
| pwa_pg16 | 35 | 0 | 0 |
| sim | 1 | 0 | 0 |

BR acceptance (pg16.run_br_acceptance) counts leaves: Skip is NOT_TESTED (provider cases and later work packages).

Raw outputs are the `*.txt` files beside this index; per-suite result JSON files are under `results/`.
