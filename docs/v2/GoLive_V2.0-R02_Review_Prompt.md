<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->

# ChatGPT stage check before the V2.0-R02 go-live (step 2)

Paste everything below the line.

---

You are the independent reviewer of Balnexa (public repository `walter-luo/balnexa`). Release V2.0-R02 is tagged by the
Owner on `ad168ce` (lightweight tag `V2.0-R02`, manifest signed with the Owner's key, key id `a89114cfe751c506`). You closed
its review earlier (PR #93). Since the tag, main moved to `0b46644` with evidence only: regression records (PR #95) and
the provider host sessions that cleared the last three NOT_TESTED BR leaves (PR #96). Claude has prepared the go-live
(branch `golive/v2.0-r02-prep`, draft PR named in the repository; notes `docs/v2/GoLive_V2.0-R02_Prep.md`). This is a short
stage check, not a full review. Production has not been touched.

Check these five points and answer each with CONFIRMED or NOT CONFIRMED, with file and line for anything open:

1. **Signed release unchanged on main.** Main `0b46644` must carry the release signed at `ad168ce` byte for byte, so the
   tag and the signature stay valid. Do not rely on Claude's new tool alone: compare `git diff --name-only ad168ce 0b46644`
   with the signed roots (`tools/s4/release_sign.py` `SOURCE`, `db/migrations`, `release/`, the AI-ENTRY template,
   `skills/INDEX.csv`), and run `python3 tools/s4/release_sign.py verify`, `check-files`, `check-source` and
   `python3 tools/s4/release_manifest.py --check` on a clean checkout of `0b46644`. Then review
   `tools/s4/release_equivalence.py` (could it report EQUIVALENT when a signed file changed?) and its output
   `EVIDENCE/golive/2026-12-20_0b46644/equivalence.json`.
2. **Provider evidence (PR #96).** `docs/v2/WP14_Provider_Host_Session.md`, `tools/s4/provider_session.py`,
   `tests/py/br_provider.py`, `EVIDENCE/provider_sessions/`. Is it sound that AT-BR-S08 `drive`, AT-BR-S31 `host_reading` and
   AT-BR-INT-9 `drive_reads` now PASS and that `tests/br/not_tested_register.json` is empty? In particular: are the ChatGPT
   rounds recorded verbatim, does `merge` leave unreported files pending (never PASS), and does the S31 empty-file outcome
   (read through Drive after the chat refused a 0-byte upload) meet the leaf's requirement?
3. **Regression and BR gate on `0b46644`.** Records `EVIDENCE/regression/2026-12-20_0b46644_{pg16-c,pg17-c,pg17-icu-en-US}`
   and the BR gate outputs under `EVIDENCE/golive/2026-12-20_0b46644/`. Recount them (`tools/s4/record_regression.py`
   `suite_counts`), check each record names `0b46644`, the manifest SHA-256 and a clean tree, and that `run_br_acceptance.py
   --gate` passes with no accepted provider blocker. Re-run any suite you need (local PostgreSQL 16 and 17 as in
   `.github/workflows/ci.yml`).
4. **Release gate.** `EVIDENCE/golive/2026-12-20_0b46644/release_gate_{test,production}.json`: candidate `ad168ce` with the
   records of `ad168ce`, run on a checkout of main. Test target PASS; production target refused only on `authorization`.
   Is it correct to run the gate on main for a candidate at the tag, given section 4.1 of the notes?
5. **Go-live route.** The Owner decided (2026-12-20) to clear the development data now in production and rebuild from bank
   statements, with no rollback plan and no export. Claude chose: upgrade in place (`deploy/upgrade_release.py`, runbook
   `docs/v2/WP14_Production_Upgrade_Runbook.md` sections 2 to 4), then clean start (`deploy/clean_start.py`, migration 9088:
   archive, reset), then `FIRST_REAL_INTAKE`. Check the notes' section 3 against the code: the pre-upgrade backup the
   upgrade tool requires, the V2 backup on a later local date the reset requires, the archive before the reset, running
   from the tag's commit, and what the reset clears and keeps. Is anything in production lost that the Owner would still
   need (instance identity, Owner binding, keys, configuration, Drive originals in 20-Inbox)? Is a fresh install really
   unavailable without a code change?

Then give: any defect of P1 or higher, and whether the go-live may proceed to step 3 (rehearsal on the hosted test
instance). Your answer is not an authorization: the rehearsal and every production step need the Owner's separate
authorization.
