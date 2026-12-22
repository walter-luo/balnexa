# Regression record 2026-12-22 13:16 UTC — commit `a5a28fb17d5ad40ce52b4ffcd61478d6a1cd8dbe`

- Branch: `v2/backup-two-drives`
- Commit: `a5a28fb17d5ad40ce52b4ffcd61478d6a1cd8dbe`
- Manifest: `bb9330341c11ff2638cd9279fb189362cad4e67ca5e81663856cf6f9f18975e0`
- Finished: 2026-12-22T13:16:11.286887+00:00
- Tree: clean (`git status --porcelain` empty in the run of pg16, pg17)
- Label: `rerun-S13-pg16-pg17-c`
- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation (scratchpad `regrun.sh`)
- Note: Re-run of AT-BR-S13 only, after the fixture correction. All other suites: record of 60f3562; the two commits differ only in tests/fixtures/br/S13_clean_start.json and MANIFEST.sha256

**Totals:** 2 pass, 0 fail, 0 skip

| Suite | Pass | Fail | Skip |
|---|---|---|---|
| pg16.run_br_acceptance | 1 | 0 | 0 |
| pg17.run_br_acceptance | 1 | 0 | 0 |

BR acceptance (pg16.run_br_acceptance, pg17.run_br_acceptance) counts leaves: Skip is NOT_TESTED (provider cases and later work packages).

Raw outputs are the `*.txt` files beside this index; per-suite result JSON files are under `results/`.
