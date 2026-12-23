# Regression record 2026-12-20 22:23 UTC — commit `0b46644b59c23eab2cee2fbc92d922ae644af2fd`

- Branch: `main`
- Commit: `0b46644b59c23eab2cee2fbc92d922ae644af2fd`
- Manifest: `fb789a97c1be46574690b5dd44e7a584e2fdccf26e86617ec37beddb560f4d52`
- Finished: 2026-12-20T22:23:40.519805+00:00
- Tree: clean (`git status --porcelain` empty in the run of pg17)
- Label: `pg17-icu-en-US`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: PG17 ICU en-US collation (PG16 peer ICU en-US). Clean detached worktree at main after PR #96 (go-live candidate; signed sources identical to tag V2.0-R02 ad168ce); synthetic data only.

**Totals:** 373 pass, 0 fail, 0 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| blackbox | 51 | 0 | 0 |
| pg17.run_br_acceptance | 55 | 0 | 0 |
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
| pg17.run_s4_core23 | 6 | 0 | 0 |
| pg17.run_s4_core24 | 1 | 0 | 0 |
| pg17.run_s4_core25 | 5 | 0 | 0 |
| pg17.run_s4_core26 | 3 | 0 | 0 |
| pg17.run_s4_core27 | 3 | 0 | 0 |
| pg17.run_s4_core28 | 1 | 0 | 0 |
| pg17.run_s4_core29 | 2 | 0 | 0 |
| pg17.run_s4_core3 | 9 | 0 | 0 |
| pg17.run_s4_core30 | 1 | 0 | 0 |
| pg17.run_s4_core31 | 3 | 0 | 0 |
| pg17.run_s4_core32 | 2 | 0 | 0 |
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
