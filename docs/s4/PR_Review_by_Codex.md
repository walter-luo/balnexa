# Pull-request review by ChatGPT (Codex)

`DRAFT — AI-generated` (Claude). Owner decisions of 2026-12-03 20:37 (handoff 14 §6). Pilot: V1.0-R21.

| Step | Who | What |
|---|---|---|
| 1 | Claude | Opens the pull request after the full local regression (recorded in `EVIDENCE/regression/`), the SIN/PAN scans and gitleaks. The PR body names the implementation notes and the regression record |
| 2 | Owner | Starts a Codex task on `walter-luo/balnexa` with the prompt below, naming the PR number |
| 3 | Codex | Checks out the PR branch, reviews the change and runs the tests it can run. **Pushes nothing and opens no PR**: it reports in a review or comment on the PR |
| 4 | Claude | The session that opened the PR receives the PR activity, answers each finding (fix or reasoned reply) and, when CI is green and the regression is recorded, merges under G1 and deploys under G3 |

## What Codex runs

Ordered from cheapest; report each as run, passed, failed or not runnable (with the reason, for example no PostgreSQL in the environment).

1. `python3 tools/s4/sin_repo_scan.py --all-history`, `python3 tools/s4/pan_repo_scan.py --all-history`, `python3 tools/s4/license_headers.py --check`, `python3 tools/s4/skill_index.py --check`, `python3 tools/s4/release_manifest.py --check`.
2. Worker unit tests: `cd apps/worker && npm ci && cd ../.. && node --test tests/blackbox/unit.test.mjs`.
3. Database suites (need PostgreSQL 16 or 17 with the socket and port in `tests/py/harness.py`; CI shows how to start the cluster): `python3 tests/py/run_g0.py --server pg16` and `tests/py/run_s4_core*.py`.
4. Black-box API: `BNX_PY=$(which python3) node --test tests/blackbox/api.test.mjs`.
5. PWA (Playwright and Chromium): `cd tests/pwa && npm ci && npx playwright install chromium && BNX_SERVER=pg16 BNX_PY=$(which python3) node --test --test-concurrency=1 pwa.test.mjs`.

## Prompt for the Owner to give Codex

```
Repository walter-luo/balnexa, pull request #<N>. You are the reviewer. Do not push, do not commit, do not open a PR.
1. Check out the PR branch. Read the PR body, the implementation notes it names and docs/s4/PR_Review_by_Codex.md.
2. Review the diff against main: correctness, regressions, security and privacy (no full account or card numbers, no SIN,
   no secrets), accessibility, and whether the tests prove the change. Cite file:line for every finding.
3. Run the checks in "What Codex runs", in that order, as far as this environment allows. For each: command, result
   (passed / failed / not runnable) and, if not runnable, why (missing PostgreSQL, browser, network ...).
4. Post one review on the PR: verdict (APPROVE-equivalent "no blocking findings" or "changes requested"), the findings by
   severity (HIGH / MEDIUM / LOW / INFO), and the test table. If you cannot post on GitHub, give the same text here.
```
