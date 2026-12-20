<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# ChatGPT closure verification prompt: PR #93 P1-01 / P1-02 (V2.0-R02)

Paste everything below the line.

---

You are the independent reviewer of Balnexa (public repository `walter-luo/balnexa`). Your re-review of PR #93 at
`c28aa3e` ("C01 Re-Review Remediation Assignment", verdict REVISE, merge blocked) found two P1 defects:

- **P1-01**: the Owner repository's tag check could be redirected by caller-controlled git settings (`GIT_CONFIG_*`,
  global, local or system configuration, `url.*.insteadOf`).
- **P1-02**: the real-instance installer decided signature and trust-anchor enforcement from `--data-class` before
  reading the database, so an omitted class on a real instance skipped release verification, and `--bind-owner-sub`
  returned before release verification.

Claude has delivered one correction package on PR #93 (branch `v2/r01-closure-c`): the remediation commit `87cec56`
(`87cec5671f4df2bb7dbcba94ad0c9ebd81b108b1`) and an evidence-only child commit (named in the PR description). Verify
closure of P1-01 and P1-02 independently, against the acceptance tests and evidence requirements of your assignment.

1. Evidence package: `docs/v2/PR93_P1_Remediation_Evidence.md` and `EVIDENCE/pr93_p1/`. It holds the commit set and
   changed-file inventory, test commands with exit codes, environment, fixtures, `acceptance.json` (criterion to test to
   observed result), `core32_cases_<label>.json` (per-case command, exit code, output tail, changed parts), the CI record
   and `SHA256SUMS`.
2. Root causes and fixes: `docs/v2/PR86_Closure_Verification_Fixes.md` section 5.
3. P1-01 code: `tools/s4/release_sign.py` `git_isolated`, `owner_tag`, `release_key`, `owner_release_key`. Its callers:
   `deploy/upgrade_release.py` `trusted_key` and `check_release`; `tools/s4/release_gate.py` `check` (target production);
   `deploy/install_instance.py` `real_release_key`. Check that no command-line option, environment variable, git
   configuration file or `insteadOf` rule can change the repository, the tag or the key. Check also that annotated and
   lightweight tags both resolve, and that missing, moved and unreachable tags fail closed.
4. P1-02 code: `deploy/install_instance.py` `instance_class`, `main`, `validate`, `release_problems`,
   `bind_authorization_problems`, and the step-4 class check. Also `tools/s4/release_sign.py` `authorize_bind`,
   `bind_problems` and `verify_authorization(purpose)`. Check that the effective class is decided before any mutation,
   that an existing real instance always needs the trust anchor, that an unknown or unreadable class is never treated as
   synthetic, and that binding on a real instance has an explicit Owner-signed authorization boundary. The synthetic
   workflow must be unchanged.
5. Tests (real production code paths): `tests/py/run_s4_core32.py` (AT-TRUST-01, AT-INST-REAL-01); `tests/py/br_cases_wp13.py`
   `life_gates` (`owner_rewrite_env`, `owner_rewrite_global`) and `life_isolation` (`installer_real_needs_tag_key`).
6. Regression records of `87cec56` on a clean worktree: `EVIDENCE/regression/2026-12-19_87cec56_{pg16-c,pg17-c,pg17-icu-en-US}`.
   These are builder evidence; re-run any suite you need (`python3 tests/py/run_s4_core32.py --server pg16 --evidence <dir>`
   needs a local PostgreSQL 16 or 17 as in `.github/workflows/ci.yml`). GitHub CI results are on the PR.

Answer with a verdict per defect (CLOSED, PARTLY CLOSED or NOT CLOSED, with file and line for anything open), any new
defect of P1 or higher introduced by this correction, and whether PR #93 can be merged. Merging is not an authorization
to deploy, and passing tests do not authorize production deployment.
