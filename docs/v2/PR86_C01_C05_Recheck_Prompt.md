<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# ChatGPT re-check prompt: PR86-C01…C05 (V2.0-R02)

Paste the text below into ChatGPT. It asks for a short, focused re-check of the five findings of the closure verification,
not a new full review.

---

You are the independent reviewer of Balnexa (public repository `walter-luo/balnexa`). Your closure verification of PR #86
(2026-12-19, on `main` at `09f548c`) returned NOT CLOSED with five P1 findings, PR86-C01…C05. Claude (the builder) has
fixed them in draft PR #93 (branch `v2/r01-closure-c`, code commit `8292512`), as release candidate V2.0-R02. V2.0-R01
(`d30bde2`) stays tagged and is not deployed. Production stays on V1.0-R24.

Re-check only C01…C05 against your own acceptance criteria. Read the code, not only the notes. Builder evidence is not
independent: say what you verified yourself and what you only read.

Start here: `docs/v2/PR86_Closure_Verification_Fixes.md` (disposition table and evidence).

1. **C01, production trust anchor.** `tools/s4/release_sign.py` `release_key()`; `deploy/upgrade_release.py` `trusted_key()`,
   `owner_tag()`, `TEST_TRUST`, `check_release()`, and the argument parser (no `--public`); `tools/s4/release_gate.py`
   production branch of `check()`; `deploy/install_instance.py` `release_status()`. Is the production key now established
   independently of the caller (key committed at the Owner-created tag, tag checked in the checkout and on the Owner's
   repository), and is synthetic-key testing separate from production trust configuration? Tests: AT-BR-LIFE
   `upgrade_tool` (`_trust_anchor_checks` in `tests/py/br_cases_wp14.py`), `gates` (`authorization_key_replaced`),
   `isolation` (`installer_real_needs_tag_key`), AT-SIG-01 in `tests/py/run_s4_core19.py`.
2. **C02, one migration inventory.** `db/tools/run_migrations.py` `inventory()`, `load(expected=)`, `--manifest`; its use
   in `deploy/upgrade_release.py` (`check_release`, `first_upgrade`, `migrate`) and `tools/s4/release_manifest.py`. Are
   unlisted, malformed and duplicate entries refused before anything is applied, and is the verified set the executed set
   on both upgrade paths? Tests: `upgrade_tool` keys `migration_malformed`, `migration_duplicate`, `runner`.
3. **C03, SIN detector spec signed.** `release_sign.SOURCE`, `release/manifest.json` `source.files`. Tests: `upgrade_tool`
   keys `sin_spec_signed`, `sin_spec_edited`.
4. **C04, provenance.** Cause stated in the fixes note (untracked `node_modules` links). `tests/py/run_br_acceptance.py`
   `env_info()` (`dirty_files`), `tools/s4/record_regression.py` (tree line, commit check), `release_gate.py`
   `regression_record()` (clean records only), `.gitignore`. Records:
   `EVIDENCE/regression/2026-12-19_8292512_{pg16-c,pg17-c,pg17-icu-en-US}` (each `INDEX.md` says `Tree: clean`; BR
   summaries under `results/`). Test: `gates` key `regression_dirty`.
5. **C05, BR gate per variant.** `tests/br/registry.json` key `variants` (109); `run_br_acceptance.py`
   `result_coverage()`, `gate_check()` (entries without a result are stale), `gate_verdict()`. Test: AT-BR-LIFE `br_gate`
   (missing, duplicate and unregistered variants, missing provider result, cases that differ from the registry, a leaf
   without variants, empty register PASS).

Also known and not changed: the BR V2.1 AT-BR-LIFE text (`Balnexa_Business_Requirements_V2.0_DRAFT.md`, line 676) still says
a release cites an issue; the Business Requirements are the Owner's confirmed baseline, so this wording is left for the
Owner to confirm.

Answer with: a verdict per finding (CLOSED, PARTLY CLOSED or NOT CLOSED, with file and line for anything open), any new
defect of severity P1 or higher that the changes introduced, and one overall verdict on whether PR #93 can be merged. Keep
the production hold unless you find a reason to say more.

---

## Second re-check: the C01 correction (paste this part only)

You are the independent reviewer of Balnexa (public repository `walter-luo/balnexa`). Your re-check of PR #93 at `8292512`
found C02…C05 closed and C01 partly closed: `tools/s4/release_gate.py` (target production) and `deploy/install_instance.py`
(`--data-class real`) checked the release tag and key only in the local checkout, not on the Owner's repository. Claude has
corrected this on PR #93 (branch `v2/r01-closure-c`, code commit `5d51ced`). Re-check C01 only; C02…C05 are unchanged.

1. `tools/s4/release_sign.py`: `RELEASE_REPOSITORY`, `owner_tag()`, `owner_release_key()` (the one production check: the
   local tag key, then the Owner repository's tag must name the same commit; absent, other or unreadable fails closed).
2. Its three callers: `deploy/upgrade_release.py` `trusted_key()`; `tools/s4/release_gate.py` `check()` (production branch,
   gate `authorization`); `deploy/install_instance.py` `real_release_key()` and `release_status()`. Confirm that no
   command-line option or environment variable can change the repository or the key on any of them.
3. Tests: `tests/py/br_cases_wp14.py` `_trust_anchor_checks` (`owner_repo_*` and `installer_owner_repo_*`: tagged, untagged,
   moved, unreachable); `tests/py/br_cases_wp13.py` `life_gates` (`owner_tag_missing`, `owner_tag_moved`,
   `owner_unreachable`, `owner_test_target`); `tests/py/run_s4_core19.py` AT-SIG-01.
4. Regression records of `5d51ced`: `EVIDENCE/regression/2026-12-19_5d51ced_{pg16-c,pg17-c,pg17-icu-en-US}` (builder evidence).
5. Notes: `docs/v2/PR86_Closure_Verification_Fixes.md` section 4.

Answer with a verdict on C01 (CLOSED, PARTLY CLOSED or NOT CLOSED, with file and line for anything open), any new defect of
P1 or higher introduced by this correction, and whether PR #93 can be merged. Merging is not an authorization to deploy.
