# Test records policy (Owner instruction 2026-11-12 16:08)

> "自我测试不要减少，测试记录要保留，保留在GitHub？以便上线后不再做重复测试。"
>
> ("Do not reduce self-testing; keep the test records, in GitHub, so that the tests are not repeated after go-live.")

**Changed by the Owner on 2026-12-25:** all tests run on GitHub, and the full suite runs once before a merge, not for every push. When which tests run is in `Issue_and_Release_Process.md` section 5.

| Rule | How |
|---|---|
| Every PR to `main` gets the full suite before it is merged | The CI run on PG16 C, PG17 C and PG17 ICU: R1 G0 and every `run_s4_core*`, the BR acceptance suite, the black-box and unit suites, the Playwright PWA suite, and the dispatcher simulation |
| The run of a release commit is kept in the repository | Actions → ci → Run workflow → `regression record` takes the outputs of a green full run and writes, with `tools/s4/record_regression.py`, one `EVIDENCE/regression/<date>_<sha7>_<server>/` per server: raw outputs, result JSON files, `INDEX.md`, and a row in `EVIDENCE/regression/README.md` |
| Records pass guard C6 | The repository SIN scan and gitleaks run on the records before they are committed |
| Independent review | The reviewer starts chosen tests on GitHub with `reviewer` ticked; the run and its evidence are marked `reviewer-run` |
| Grade | The records are `AUTHOR_RUNTIME_EVIDENCE`. Acceptance after go-live can cite a record for the exact commit that is deployed. Phase 1 still requires an independent G0 runner |

## Coverage on 2026-11-12

- PRs #22–#27 had targeted runs plus CI.
- The full record of `9b959c7` (stack head #28) covers their code.
