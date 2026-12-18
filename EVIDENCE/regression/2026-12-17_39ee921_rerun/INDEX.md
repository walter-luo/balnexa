# Regression record 2026-12-17 22:20 UTC — commit `39ee9219180d72cd3f07c186d097b2361a0b7953`

- Branch: `v2/draft05-impl`
- Commit: `39ee9219180d72cd3f07c186d097b2361a0b7953`
- Finished: 2026-12-17T22:20:53.643890+00:00
- Label: `rerun`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: Targeted re-run after the audit-key fix (39ee921 changes 9088 functions cmd_reassign_account_institution and cmd_file_tax_document, and tests run_s4_core2 and run_s4_core23): G0, run_s4_core1, run_s4_core2, run_s4_core23, the whole BR acceptance and the PWA suite on PostgreSQL 16 C (bnx16), 17 C (bnx17) and 17 ICU en-CA (bnx17i). The other suites are the ab229e5 records (pg16-c, pg17-c, pg17-icu-en-CA); the changed functions are called only by these suites.

**Totals:** 459 pass, 0 fail, 12 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| pg16-c.pwa | 34 | 0 | 0 |
| pg16-c.run_br_acceptance | 51 | 0 | 4 |
| pg16-c.run_g0 | 40 | 0 | 0 |
| pg16-c.run_s4_core1 | 12 | 0 | 0 |
| pg16-c.run_s4_core2 | 12 | 0 | 0 |
| pg16-c.run_s4_core23 | 4 | 0 | 0 |
| pg17-c.pwa | 34 | 0 | 0 |
| pg17-c.run_br_acceptance | 51 | 0 | 4 |
| pg17-c.run_g0 | 40 | 0 | 0 |
| pg17-c.run_s4_core1 | 12 | 0 | 0 |
| pg17-c.run_s4_core2 | 12 | 0 | 0 |
| pg17-c.run_s4_core23 | 4 | 0 | 0 |
| pg17-icu.pwa | 34 | 0 | 0 |
| pg17-icu.run_br_acceptance | 51 | 0 | 4 |
| pg17-icu.run_g0 | 40 | 0 | 0 |
| pg17-icu.run_s4_core1 | 12 | 0 | 0 |
| pg17-icu.run_s4_core2 | 12 | 0 | 0 |
| pg17-icu.run_s4_core23 | 4 | 0 | 0 |

BR acceptance (pg16-c.run_br_acceptance, pg17-c.run_br_acceptance, pg17-icu.run_br_acceptance) counts leaves: Skip is NOT_TESTED (provider cases and later work packages).

Raw outputs are the `*.txt` files beside this index; per-suite result JSON files are under `results/`.
