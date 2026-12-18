# Regression record 2026-12-18 03:22 UTC — commit `e454c21e215f5d3d6d1b4fd207418c9eb424d360`

- Branch: `v2/draft05-impl`
- Commit: `e454c21e215f5d3d6d1b4fd207418c9eb424d360`
- Finished: 2026-12-18T03:22:18.025928+00:00
- Label: `pg17-c`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: WP14 first full run at e454c21. Failures found and fixed in a3a3875: AT-SIN-02 (the new whole-command SIN guard read a merge_into UUID holding a Luhn-valid run as free text), AT-ACP-SIN-01 and AT-ID-01 (the first detector v1.1.2 exempted the provider-id shape under key/token keys too), AT-MUT-04 (two guards now), AT-BR-S13 dry_run (fixture schema head) and AT-BR-FIELD table (field rule table header range).

**Totals:** 360 pass, 6 fail, 3 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| blackbox | 51 | 0 | 0 |
| pg17.run_br_acceptance | 50 | 2 | 3 |
| pg17.run_g0 | 40 | 0 | 0 |
| pg17.run_s4_core1 | 12 | 0 | 0 |
| pg17.run_s4_core10 | 7 | 0 | 0 |
| pg17.run_s4_core11 | 5 | 0 | 0 |
| pg17.run_s4_core12 | 8 | 0 | 0 |
| pg17.run_s4_core13 | 11 | 0 | 0 |
| pg17.run_s4_core14 | 5 | 0 | 0 |
| pg17.run_s4_core15 | 7 | 0 | 0 |
| pg17.run_s4_core16 | 3 | 0 | 0 |
| pg17.run_s4_core17 | 5 | 1 | 0 |
| pg17.run_s4_core18 | 12 | 0 | 0 |
| pg17.run_s4_core19 | 7 | 0 | 0 |
| pg17.run_s4_core2 | 12 | 0 | 0 |
| pg17.run_s4_core20 | 3 | 0 | 0 |
| pg17.run_s4_core21 | 6 | 0 | 0 |
| pg17.run_s4_core22 | 4 | 0 | 0 |
| pg17.run_s4_core23 | 3 | 1 | 0 |
| pg17.run_s4_core24 | 1 | 0 | 0 |
| pg17.run_s4_core25 | 4 | 1 | 0 |
| pg17.run_s4_core26 | 3 | 0 | 0 |
| pg17.run_s4_core27 | 3 | 0 | 0 |
| pg17.run_s4_core28 | 1 | 0 | 0 |
| pg17.run_s4_core29 | 2 | 0 | 0 |
| pg17.run_s4_core3 | 9 | 0 | 0 |
| pg17.run_s4_core30 | 1 | 0 | 0 |
| pg17.run_s4_core31 | 3 | 0 | 0 |
| pg17.run_s4_core4 | 11 | 0 | 0 |
| pg17.run_s4_core5 | 7 | 1 | 0 |
| pg17.run_s4_core6 | 8 | 0 | 0 |
| pg17.run_s4_core7 | 5 | 0 | 0 |
| pg17.run_s4_core8 | 8 | 0 | 0 |
| pg17.run_s4_core9 | 4 | 0 | 0 |
| pg17.run_s4_core_9011r | 11 | 0 | 0 |
| pwa_pg17 | 28 | 0 | 0 |

BR acceptance (pg17.run_br_acceptance) counts leaves: Skip is NOT_TESTED (provider cases and later work packages).

Raw outputs are the `*.txt` files beside this index; per-suite result JSON files are under `results/`.

Note (2026-12-18): the two `run_s4_core19` files of this record were replaced by a re-run of the suite on the same commit
(PostgreSQL 17 C, 7 PASS, 0 FAIL, as the first run). The first run's AT-SIG line printed a random 16-hex signing key id
whose nine digits the repository SIN scan (guard C6) reads as a SIN; the value is a machine token, not a SIN, but the
current tree must hold no hit. The test prints the same short id in every run; it is listed as an open item in
`docs/v2/WP14_Release.md`.
