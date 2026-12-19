<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# PR #93 P1-01 / P1-02 remediation: evidence package (V2.0-R02)

Status: **Implemented, Builder-tested.** Builder evidence only, not independent verification. Nothing here was deployed,
and no cloud resource, production database, real financial data, production key or deployment state was touched.

## 1. Commit set

| Commit | Content |
|---|---|
| `87cec5671f4df2bb7dbcba94ad0c9ebd81b108b1` | The remediation: code, tests, notes, runbooks, CHANGELOG, release manifest |
| the commit that adds this file (child of `87cec56`) | Evidence only: regression records, this package, release matrices, WP14 release notes |

Branch `v2/r01-closure-c`, PR #93, base `c28aa3e` (the commit ChatGPT reviewed). Changed files in `87cec56`
(`git diff --numstat c28aa3e 87cec56`, added / deleted lines):

| File | + | − | Why |
|---|---|---|---|
| `tools/s4/release_sign.py` | 119 | 11 | P1-01 `git_isolated`, `owner_tag`, `release_key`; P1-02 `authorize_bind`, `bind_problems`, `verify_authorization(purpose)`, CLI `authorize-bind` |
| `deploy/install_instance.py` | 107 | 29 | P1-02 `instance_class` before validation, `release_problems` on every real path, `bind_authorization_problems`, `--bind-authorization`; P1-01 isolated git |
| `deploy/upgrade_release.py` | 7 | 5 | P1-01 isolated git for the commit check; `trusted_key(root, repository)` for in-process tests |
| `release/manifest.json` | 4 | 4 | regenerated (signed source changed) |
| `tests/py/run_s4_core32.py` | 528 | 0 | new suite: AT-TRUST-01, AT-INST-REAL-01 |
| `tests/py/br_cases_wp13.py` | 38 | 5 | AT-BR-LIFE `gates` (rewrite attacks on the release gate), `isolation` (new real install on an empty database) |
| `docs/v2/PR86_Closure_Verification_Fixes.md` | 66 | 0 | section 5: root causes and fixes |
| `docs/v2/WP14_Production_Upgrade_Runbook.md` | 7 | 0 | isolated tag check, installer class |
| `docs/s4/M0A_Deployment_Runbook.md` | 6 | 1 | binding on a real instance needs `--bind-authorization` |
| `CHANGELOG.md` | 1 | 0 | V2.0-R02 entry |

## 2. Root causes and fixes

Source-level explanation: `docs/v2/PR86_Closure_Verification_Fixes.md` section 5. In short:

- **P1-01.** `owner_tag()` ran `git ls-remote` with the caller's environment, `PATH`, `HOME` and working directory, so
  `url.*.insteadOf` from `GIT_CONFIG_COUNT`/`GIT_CONFIG_PARAMETERS`, global, XDG, system or repository configuration (or
  a `git` earlier on `PATH`) could read another repository in place of github.com. Fix: `release_sign.git_isolated()`
  (fixed binary and `PATH`, no `GIT_*` variable, empty `HOME`, no system or global configuration, no repository for the
  remote read, no replace objects, no TLS trust override), used by `owner_tag()` and `release_key()` and so by all three
  callers.
- **P1-02.** `install_instance.py` chose enforcement from `--data-class` before reading the database (omitted meant
  synthetic), and `--bind-owner-sub` returned before the release checks. Fix: `instance_class()` reads the effective class
  first (installed instance: the database's class; unknown or unreadable refused); every real path runs the release checks;
  binding on a real instance also needs the Owner's signed `BIND_OWNER_IDENTITY`.

## 3. Tests executed

All runs on a clean detached worktree of `87cec56` (`git status --porcelain` empty), 2026-12-19 16:33 to 17:31 UTC, one
run per server pair, each the steps of `.github/workflows/ci.yml` `db-tests`:

```
python3 tests/py/run_g0.py --server <srv> --evidence <dir>
for f in tests/py/run_s4_core*.py; do python3 "$f" --server <srv> --evidence <dir>; done     # includes run_s4_core32.py
python3 tests/oracle/br_oracle.py
python3 tests/py/run_br_acceptance.py --server <srv> --gate --evidence <dir>
node --test tests/blackbox/api.test.mjs tests/blackbox/unit.test.mjs
(cd tests/pwa && node --test --test-concurrency=1 --test-skip-pattern "<the CI skip list>" pwa.test.mjs)
node tests/sim/dispatch_sim.mjs                                                            # pg16 run only
```

Exit codes, per command and server: `EVIDENCE/pr93_p1/exit_codes_{pg16-c,pg17-c,pg17-icu-en-US}.log`. Every suite exits 0
except `run_br_acceptance.py --gate` (exit 1 on every server). That is the expected BR gate verdict BLOCKED: 3
NOT_TESTED provider leaves (AT-BR-S08 drive, INT-9 drive_reads, S31 host_reading), unchanged since V2.0-R01. 0 fail.

| Server pair (label) | Totals | core32 | BR leaves / variants | AT-BR-LIFE |
|---|---|---|---|---|
| PG16 C (`pg16-c`) | 371 pass, 0 fail, 3 skip | 2 / 0 | 52 / 0 / 3, 106 / 0 / 3 | 8 / 8 |
| PG17 C (`pg17-c`) | 370 pass, 0 fail, 3 skip | 2 / 0 | 52 / 0 / 3, 106 / 0 / 3 | 8 / 8 |
| PG17 ICU en-US (`pg17-icu-en-US`) | 370 pass, 0 fail, 3 skip | 2 / 0 | 52 / 0 / 3, 106 / 0 / 3 | 8 / 8 |

Positive tests (legitimate operations): lightweight and annotated Owner tags resolve; a tagged, signed Owner release
re-runs a real instance with and without `--data-class real` and keeps it real; an authorized binding succeeds and
changes only `bnx.member_identity`; a synthetic re-run and a synthetic binding are unchanged. Negative tests: every
case in section 6. For every refused installer run, AT-INST-REAL-01 compares a fingerprint taken before and after the run
(role password digests, `member_identity`, `household_setting`, `instance_identity`, configuration anchor,
`schema_migrations`, skill releases, the secrets file and the rendered configuration). The `changed` list is empty for
each refused run (`core32_cases_*.json`, `runs.<case>.changed`).

Release gate on the candidate (`release_gate_candidate.json`, target `test`, these records): REFUSED only on `tag` (no
tag `V2.0-R02` yet; the Owner creates it). Output `release_gate_87cec56.json`.

## 4. Environment and fixtures

`EVIDENCE/pr93_p1/environment.txt`: Ubuntu 24.04.5, Python 3.13.18, psycopg 3.2.3, cryptography 50.0.1, git 2.43.0
(`/usr/bin/git`), Node 22.23.5; PostgreSQL 16.15 (C) and 17.12 (C and ICU en-US), local clusters.

Fixtures (all synthetic, created and removed by the tests):
- **AT-TRUST-01** (no database). A temporary checkout with a committed synthetic release key; lightweight tag `V9.0-R02`
  and annotated tag `V9.0-R03`. Local bare "Owner" repositories reached by `file://`: tagged, untagged, moved (the tag on
  another commit), and an absent path (unreachable); an "other" repository for the `GIT_DIR` attack. Each of 9 attacks
  (`GIT_CONFIG_COUNT`, `GIT_CONFIG_PARAMETERS`, `HOME/.gitconfig`, `GIT_CONFIG_GLOBAL`, XDG, `GIT_CONFIG_SYSTEM`,
  repository `insteadOf`, `GIT_DIR`, a fake `git` first on `PATH`) is first shown to redirect a plain `git ls-remote`
  (positive control). It is then run against the three production callers (`release_sign.owner_release_key`,
  `upgrade_release.trusted_key`, `install_instance.real_release_key`), which must still refuse the untagged Owner
  repository. A reverse run checks that the attack cannot hide a moved tag either.
- **AT-INST-REAL-01** (database). A fresh database installed by `deploy/install_instance.py` (synthetic), then made real by
  a superuser update of `household_setting.data_class`. The installer is run by its command line from this checkout
  (untrusted: no tag, no committed key). It is also run from a synthetic clone of the commit with a committed synthetic
  Ed25519 key, an annotated release tag, a signed manifest and local bare Owner repositories (tagged, moved, untagged,
  absent); a small driver sets `install_instance.OWNER_REPOSITORY` and calls `main(argv)`. Unknown class: the class row
  is deleted. Unreadable: a login role without rights and no kept password. The binding statements are signed by
  `release_sign.authorize_bind` with the synthetic key; the subject is the synthetic `100000000000000000001`.
- **AT-BR-LIFE `gates`**: the existing synthetic gate repository and Owner bare clones, plus an environment
  `insteadOf` rewrite and a global one (`HOME`), each with the same positive control.

## 5. Raw logs, machine-readable results, checksums

- Raw outputs and parsed results of every suite: `EVIDENCE/regression/2026-12-19_87cec56_{pg16-c,pg17-c,pg17-icu-en-US}/`
  (`<srv>.run_s4_core32.txt`, `results/<srv>/run_s4_core32/s4_core32_results.json`, `<srv>.run_br_acceptance.txt`,
  `results/<srv>/br/summary.json`, `INDEX.md`).
- Per-case commands, exit codes, output tails and changed parts: `EVIDENCE/pr93_p1/core32_cases_<label>.json`.
- Criterion map, machine-readable: `EVIDENCE/pr93_p1/acceptance.json`.
- SHA-256 of all of these: `EVIDENCE/pr93_p1/SHA256SUMS` (check with `sha256sum -c EVIDENCE/pr93_p1/SHA256SUMS` from the
  repository root).

## 6. Acceptance criteria to tests and observed results

Each row passes only if the case's status is PASS and every named check's observed value equals its expected value in
`core32_cases_<label>.json` (or the AT-BR-LIFE variant's status in `summary.json`). AT-TRUST-01 runs every P1-01 case
through all three callers. AT-BR-LIFE `gates` covers the release gate (third caller) under the same attacks.

| Criterion | Requirement | Test (case: checks) | pg16-c | pg17-c | pg17-icu-en-US |
|---|---|---|---|---|---|
| P1-01.1 | A legitimate Owner tag resolves (lightweight and annotated) | `run_s4_core32.py` AT-TRUST-01: `tag_lightweight`, `tag_annotated`, `V9.0-R02.tagged`, `V9.0-R03.tagged` | PASS | PASS | PASS |
| P1-01.2 | Missing, moved and unreachable Owner tags are refused | `run_s4_core32.py` AT-TRUST-01: `tag_missing`, `tag_moved`, `tag_unreachable`, `V9.0-R02.untagged`, `V9.0-R02.moved`, `V9.0-R02.unreachable`, `V9.0-R03.untagged`, `V9.0-R03.moved`, `V9.0-R03.unreachable` | PASS | PASS | PASS |
| P1-01.3 | Environment rewriting cannot substitute a repository | `run_s4_core32.py` AT-TRUST-01: `attack.env_count`, `attack.env_count.reverse`, `attack.env_parameters`, `attack.env_parameters.reverse` | PASS | PASS | PASS |
| P1-01.4 | Global and local configuration rewriting cannot substitute a repository | `run_s4_core32.py` AT-TRUST-01: `attack.global_home`, `attack.global_home.reverse`, `attack.global_file`, `attack.global_file.reverse`, `attack.xdg`, `attack.xdg.reverse`, `attack.system`, `attack.system.reverse`, `attack.local`, `attack.local.reverse`, `attack.git_dir`, `attack.fake_git`, `attack.fake_git.reverse` | PASS | PASS | PASS |
| P1-01.5 | The trust anchor is not configurable from the command line or the environment | `run_s4_core32.py` AT-TRUST-01: `default_repository`, `no_repository_option`, `git_binary`, `tag_bad_release_name` | PASS | PASS | PASS |
| P1-01.6 | The release gate (third caller) refuses a rewritten, missing, moved or unreachable Owner tag | `run_br_acceptance.py` AT-BR-LIFE [gates] | PASS | PASS | PASS |
| P1-01.7 | Upgrade tool trust anchor (tagged, untagged, moved, unreachable) unchanged | `run_br_acceptance.py` AT-BR-LIFE [upgrade_tool] | PASS | PASS | PASS |
| P1-02.1 | Explicit --data-class real on an existing real instance needs the trust anchor | `run_s4_core32.py` AT-INST-REAL-01: `real_explicit`, `real_release_pub_explicit`, `real_bind_explicit` | PASS | PASS | PASS |
| P1-02.2 | Omitted --data-class is detected from the database | `run_s4_core32.py` AT-INST-REAL-01: `real_omitted`, `real_plan_omitted`, `real_require_signed` | PASS | PASS | PASS |
| P1-02.3 | --release-pub is refused on every real path | `run_s4_core32.py` AT-INST-REAL-01: `real_release_pub`, `real_release_pub_explicit`, `trusted_release_pub` | PASS | PASS | PASS |
| P1-02.4 | Missing or invalid signature refused before mutation | `run_s4_core32.py` AT-INST-REAL-01: `unsigned`, `signature_invalid` | PASS | PASS | PASS |
| P1-02.5 | Missing or mismatched Owner tag refused before mutation | `run_s4_core32.py` AT-INST-REAL-01: `owner_tag_missing`, `owner_tag_moved`, `owner_unreachable` | PASS | PASS | PASS |
| P1-02.6 | Identity binding cannot bypass release verification and needs the Owner's signed authorization | `run_s4_core32.py` AT-INST-REAL-01: `real_bind_omitted`, `real_bind_explicit`, `bind_no_authorization`, `bind_other_subject`, `bind_other_instance`, `bind_other_key`, `bind_wrong_purpose`, `bind_moved_tag`, `bind_authorized` | PASS | PASS | PASS |
| P1-02.7 | Unknown or unreadable class is never treated as synthetic | `run_s4_core32.py` AT-INST-REAL-01: `unknown_class_omitted`, `unknown_class_synthetic`, `unreadable_class`, `real_other_class` | PASS | PASS | PASS |
| P1-02.8 | Synthetic instances unchanged | `run_s4_core32.py` AT-INST-REAL-01: `synthetic_rerun_omitted`, `synthetic_bind_omitted` | PASS | PASS | PASS |
| P1-02.9 | A re-run does not change the class; legitimate real operations pass | `run_s4_core32.py` AT-INST-REAL-01: `synthetic_rerun_omitted`, `trusted_real_omitted`, `trusted_real_explicit` | PASS | PASS | PASS |
| P1-02.10 | A new real install needs the trust anchor; an installed instance keeps its class | `run_br_acceptance.py` AT-BR-LIFE [isolation] | PASS | PASS | PASS |

## 7. GitHub CI

`87cec56`, workflow `ci.yml` (`ci_87cec56.json`): executor-image, secret-scan, db-tests (16, c), db-tests (17, c),
db-tests (17, icu-en-US): **5 / 5 success**. CI of the evidence commit: in the PR #93 description.

## 8. Limits and residual risk

- The tests stand in local `file://` bare repositories for github.com. The production URL itself is not fetched by any
  test, since the test machines may not reach it. The parsing and isolation are the same code.
- `git_isolated` keeps the proxy variables, so a network that intercepts HTTPS without a certificate the system trust
  store accepts makes the check fail closed (`RELEASE_TAG_UNVERIFIED`); it cannot pass.
- Out of scope: a caller who can replace `/usr/bin/git`, preload libraries into the process or rewrite the checkout's
  `.git` can run anything as that user. The local reads (`release_key`) still use the checkout's own repository
  (necessarily), and their result is cross-checked against the Owner's remote tag.
- `--plan` reports an unreadable or unknown class as a note and changes nothing.
- No production action is authorized by these results.
