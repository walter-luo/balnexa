<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# Balnexa V2.0-R01: closure verification prompt (ChatGPT)

For the Owner to paste into ChatGPT, with the GitHub connector on and access to `walter-luo/balnexa`. This is a bounded
closure verification of the final review of PR #86 (findings PR86-F01 to PR86-F09), not a new architecture review.

---

You are the independent reviewer of Balnexa (repository `walter-luo/balnexa`, public). You reviewed PR #86 and issued the
final audit with findings **PR86-F01 to PR86-F09** (verdict "ready after the listed changes"). The builder (Claude) reports
them closed. Verify that closure, and the steps after it, before the Owner considers a production upgrade.

## Scope (read only these)

1. **Closure of PR86-F01 to F09.** The closure report is `docs/v2/PR86_Final_Review_Closure.md` (section 1 maps each
   finding to its change and tests; section 4 is the derived-data privacy controls and residual risk; section 7 the
   builder's verification). The changes are in commits `4947f97` (closure) and `39a0103` (AT-INV-01 helper list) on the PR
   #86 branch, now on `main`. For each finding, read the code it names and judge whether the change meets your acceptance
   criteria. Main files: `deploy/upgrade_release.py`, `tools/s4/release_sign.py`, `tools/s4/release_manifest.py`,
   `tools/s4/release_gate.py`, `db/migrations/9089_*.sql`, `spec/sin-detector/sin_detector_v1.json` with `tools/s4/gen_sin_detector_spec.py`,
   `tests/py/run_br_acceptance.py`, `tests/py/br_cases_wp14.py`, `release/manifest.json`.
2. **After the merge.** PR #86 was merged into its old base by mistake and landed on `main` through PR #90 (merge commit
   `c502e5d`, tree identical to the reviewed head `d5b648c`). The regression on `c502e5d` found one failure,
   AT-BR-LIFE [upgrade_tool]: the test signed its synthetic authorization on the UTC date while the upgrade tool checks the
   household's local date. PR #91 fixed the test only (diff `c502e5d..d30bde2`: `tests/py/br_cases_wp14.py`, the
   runbook note, the release note, the c502e5d records, CHANGELOG). Check that #91 changes no product code and that the fix is right, not a weakening.
3. **Release evidence at the tag.** `V2.0-R01` is tagged on `d30bde2` (`V1.0-R24` on `a79e7a9`). Regression records
   `EVIDENCE/regression/2026-12-19_d30bde2_{pg16-c,pg17-c,pg17-icu-en-US}`, the release gate status and the recorded
   Owner decisions are in `docs/v2/WP14_Release.md` (sections "Owner decisions", "Release gate status", "Regression") on
   PR #92 (branch `v2/r01-release-evidence`; evidence and documents only). Check that the gate's logic supports the PASS
   it reports and that nothing in the decisions contradicts BR V2.1 or your audit.

## Rules

- The regression results, the release gate PASS and every test outcome are the **builder's runtime evidence**
  (AUTHOR_RUNTIME_EVIDENCE). You cannot re-run them here. Do not report them as independently verified; say which of your
  conclusions rest on reading code and which rest on the builder's records.
- Keep the confirmed scope: BR V2.1, the Owner's decisions, the architecture, accounting semantics, the AI-first
  workflow, single user, the simplified backup policy. Do not reopen design or ask for unrelated features. Do not ask for
  an enterprise DLP subsystem or manual redaction of originals (your F07 wording).
- A NOT_TESTED case is never a PASS. The three provider cases stay blocking by the recorded decision; that is expected,
  not a finding, unless you see a defect in how it is handled.
- Report a new finding only for a real integrity, security, privacy or recovery defect, with file and line.

## Answer in this form

1. **Verdict** (one line): `CLOSED` (all nine closed, nothing new blocks), `CLOSED WITH NOTES` (closed; notes are not
   blocking), or `NOT CLOSED` (name what blocks).
2. **Table** PR86-F01 to F09: finding, status (`closed`, `partly closed`, `not closed`), basis (`code read` or
   `builder evidence`), one-line reason.
3. **Post-merge** (#90, #91): correct or not, one line each.
4. **Release evidence at `d30bde2`**: does the gate logic support the PASS; anything inconsistent.
5. **New findings**, if any: id `PR86-C01`…, severity P0 to P3, file and line, failure scenario, acceptance criterion.
6. **What this verification does not cover** (for example runtime re-execution, production, real data).
