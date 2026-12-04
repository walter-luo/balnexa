# S4 V1.0-R21 — Owner findings of 2026-11-25 in the app: implementation notes

`DRAFT — AI-generated` (Claude). Not yet confirmed by the Owner.

| Field | Value |
|---|---|
| Release | V1.0-R21 (PWA, one Worker fix, release string; schema range unchanged, 9056–9057; no migration) |
| Issues | Issue-Log rows 58–61: ISS-20261125-032, -033, -034, -035 (found by the Owner on the production instance, 2026-11-25) |
| Authority | Owner 2026-12-03 21:52: "开始 R21"; R21 is also the pilot of the pull-request review by ChatGPT/Codex (handoff 14 §6) |
| Tests | `tests/pwa/pwa.test.mjs` AT-R21-01 (new). No other test changed |

## What changes

| Issue | Was | Now | Files |
|---|---|---|---|
| ISS-032 | A T3 command after more than 15 minutes since sign-in (for example *Propose and verify* of an institution) answered `REAUTH_REQUIRED`; the app showed only the generic text with the code, at the top of the page, often out of sight | `error.REAUTH_REQUIRED` in English and Chinese says the step was not done and how to recover (Settings → Sign out, sign in, repeat the step). *Propose and verify* has its own message `setup.verify_reauth`: the proposal is saved and waits for verification, the verification was not done; repeating the step reuses the pending candidate (candidate key). An error message is scrolled into view and lifted above the bottom navigation | `i18n/en.json`, `i18n/zh-Hans.json`, `js/main.js` (`status`) |
| ISS-033 | *Not listed?* (and every other `<summary>`) had no marker: the flex layout hides the browser's own triangle | A `<summary>` has its own ▸ marker (turned when open), the link colour and an underline | `app.css` |
| ISS-034 | Timestamps were shown as stored, in UTC, without a zone (`2026-12-04 01:32`) | A timestamp (date, time and offset) is shown in the viewer's time zone with the zone named (`2026-12-03 20:32 EST`): AI connections, the approval banner, the last backup on Home, and every table and detail view. The stored value is the cell's tooltip and stays in CSV exports. Plain dates are never converted (C-02) | `js/i18n.js` (`fmtTime`, `isTimestamp`), `js/render.js`, `js/main.js` |
| ISS-035 | The app kept the account list it had read first; after an account was created or a proposal approved, *AI connections* and the pickers of other screens did not offer the new account until the page was reloaded | *AI connections* reads the account list fresh; a command run from a menu task and the approval of an account proposal drop the kept list, so the next screen reads it again | `js/main.js` (`connections`, `task`, proposal approval) |

Release string V1.0-R21: `apps/worker/src/release.js`, the PWA shell cache name (`sw.js`) and `release/manifest.json` (rebuilt with `tools/s4/release_manifest.py --write`; no migration digest changed).

## Test AT-R21-01

1. `fmtTime` in Toronto and Shanghai: a UTC timestamp becomes local time with the zone; a plain date, `null` and other text are unchanged.
2. `renderTable` and `renderDetail` show the converted time with the stored value as the title; `csv` keeps the stored value.
3. `errorText({code: 'REAUTH_REQUIRED'})` in English and Chinese names the 15 minutes and Sign out.
4. On *Set up accounts* the `<summary>` has the ▸ marker, an underline and the pointer cursor.
5. An account created through the menu task *Create account* is offered by *Set starting balance* opened next in the same document, without a reload. This step fails on the code before R21 (checked by reverting the change in `task`).

## Deployment

PWA and Worker release string only: deploy the Worker (G3: Neon backup branch first, test instance, then production). No database step. After the deploy the service worker installs the new shell `bnx-shell-V1.0-R21`; an open app picks it up on its next load.

## Review by ChatGPT (Codex) on PR #80 — first pilot of `docs/s4/PR_Review_by_Codex.md`

Codex checked out the PR head `913d966`, ran the scans, the Worker unit tests, G0 and all 32 `run_s4_core*` suites on PostgreSQL 16, the black-box API suite, the full PWA suite (27/27 on Debian Chromium 156) and gitleaks, and posted a review (changes requested) without pushing. The pilot answers the open question of handoff 14 §6: a Codex cloud environment can run the full suite on PostgreSQL 16 (PostgreSQL 17 stays with CI). Findings and their disposition:

| Severity | Finding | Disposition |
|---|---|---|
| MEDIUM | *Propose and verify* with a stale sign-in saves the proposal, then the verification fails; the message said "nothing was saved" | Own message `setup.verify_reauth` (proposal saved and waiting, verification not done, sign in again and repeat; the pending candidate is reused). The generic `REAUTH_REQUIRED` text now says the step "was not done". AT-R21-01 runs the two-request flow with a session aged to 20 minutes, then verifies after a fresh sign-in |
| MEDIUM | The error scrolled into view could sit behind the fixed bottom navigation (390 × 570) | After `scrollIntoView`, the page scrolls by the overlap with the navigation plus 8 px. AT-R21-01 asserts the message lies between the top of the viewport and the navigation at 390 × 570 |
| MEDIUM | The table filter searched the stored UTC value while the cell shows local time | The filter matches the shown and the stored text. AT-R21-01 filters by the shown time, the stored time and the local date |
| LOW | AI connections times had no stored value as a tooltip | `title` with the stored value on both cells |
| LOW | The freshness test did not prove that AI connections reads the list fresh | AT-R21-01 warms the list, creates an account outside the document, opens AI connections and asserts one fresh `ledger_accounts` request |
| INFO | Duplicate `S.ledger = null` after approving a proposal | Removed |
| INFO | Trailing spaces in a captured regression log (`git diff --check`) | Captured logs are kept verbatim; `.gitattributes` exempts `EVIDENCE/regression/**` from whitespace checks |

Each new assertion was checked to fail with its fix reverted (filter, navigation overlap, fresh read in AI connections).

### Second review (head `07f9d1c`)

Codex re-ran the full PostgreSQL 16 suite, the PWA suite (27/27) and gitleaks, confirmed the first review's findings fixed, and checked independently that the pending candidate is reused. Findings:

| Severity | Finding | Disposition |
|---|---|---|
| MEDIUM | AT-R21-01 called bare `psql`, ignoring `BNX_PSQL` used by `tests/py/harness.py` | The test uses `BNX_PSQL`, else `psql` on `PATH` |
| LOW | The test passed the session cookie as a process argument | The test passes only the SHA-256 of the cookie, on standard input |
| LOW | The test did not prove the candidate is reused | It asserts one pending candidate after the stale request, and the same candidate id VERIFIED after the fresh sign-in |
| INFO | The table above still said "nothing was saved" | Corrected |

### CI finding on `9970323` / `ee91423`: AT-BATCH-UI-01 (ISS-20261204-039, -040)

AT-BATCH-UI-01 failed twice in CI (once on PG16, once on PG17 ICU), never locally. With the diagnostic MCP helper (`5cbe6c8`) the
reply was `HTTP 422 {"error":"VALIDATION_FAILED"}` from `fin_draft_get_for_confirmation`. Root cause, two defects in series:

1. **ISS-040 (false positive, not fixed here).** The Worker's response guard scans every MCP and Business API reply to an AI host for
   SIN candidates. A statement item's `payload.source_fingerprint` is 64 hex characters, but `fingerprint` is not among the
   hex-exempt key tokens of `spec/sin-detector/sin_detector_v1.json`, so a fingerprint with a run of nine Luhn-valid decimal digits is
   a candidate: about 1.5 % of fingerprints (measured on 50,000 random values). A draft of n lines is affected with probability
   about 1 − 0.985^n (one in three for a 30-line statement). The spec is shared with the database (`bnx.sin_detector_spec()`, checked
   by AT-SIN-SPEC in CORE-5), so the fix needs a migration: planned as R22.
2. **ISS-039 (fixed here).** The refusal is audited through `bnx.wrk_audit_sin_refusal`, which accepts a tool name of `[a-z_]` only;
   the Worker passed the catalog's dotted name (`fin.draft.get_for_confirmation`), the database refused the record, and the reply
   became a bare 422 `VALIDATION_FAILED` instead of `SIN_CANDIDATE_REFUSED`. The Worker now passes the MCP name
   (`fin_draft_get_for_confirmation`). AT-SIN-C4's mock database now refuses a tool name outside `[a-z_]` as the database does, and the
   test asserts the audited name; it fails on the code before this fix.

Until R22, a read of a draft can still be refused (now correctly, as `SIN_CANDIDATE_REFUSED`) and AT-BATCH-UI-01 can still fail in
about 1.5 % of runs.
