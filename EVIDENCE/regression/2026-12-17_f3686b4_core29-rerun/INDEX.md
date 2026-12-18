# Regression record 2026-12-17 15:40 UTC — commit `f3686b42e02739a6ec3e8822a43cbfc722f898dc`

- Branch: `v2/draft05-impl`
- Commit: `f3686b42e02739a6ec3e8822a43cbfc722f898dc`
- Finished: 2026-12-17T15:40:28.130742+00:00
- Label: `core29-rerun`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: Single-suite re-run, not a full regression: run_s4_core29 after the Drive mirror race fix (f3686b4), on PostgreSQL 16 C (bnx16), 17 C (bnx17) and 17 ICU en-CA (bnx17i). The rest of the regression is the c20f0ed records (pg16-c, pg17-c, pg17-icu-en-CA); f3686b4 changes only this test file.

**Totals:** 6 pass, 0 fail, 0 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| pg16-c.run_s4_core29 | 2 | 0 | 0 |
| pg17-c.run_s4_core29 | 2 | 0 | 0 |
| pg17-icu.run_s4_core29 | 2 | 0 | 0 |

Raw outputs are the `*.txt` files beside this index; per-suite result JSON files are under `results/`.
