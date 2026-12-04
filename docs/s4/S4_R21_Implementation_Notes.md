# S4 V1.0-R21 — Owner findings of 2026-11-25 in the app: implementation notes

`DRAFT — AI-generated` (Claude). Not yet confirmed by the Owner.

| Field | Value |
|---|---|
| Release | V1.0-R21 (PWA and release string only; schema range unchanged, 9056–9057; no migration) |
| Issues | Issue-Log rows 58–61: ISS-20261125-032, -033, -034, -035 (found by the Owner on the production instance, 2026-11-25) |
| Authority | Owner 2026-12-03 21:52: "开始 R21"; R21 is also the pilot of the pull-request review by ChatGPT/Codex (handoff 14 §6) |
| Tests | `tests/pwa/pwa.test.mjs` AT-R21-01 (new). No other test changed |

## What changes

| Issue | Was | Now | Files |
|---|---|---|---|
| ISS-032 | A T3 command after more than 15 minutes since sign-in (for example *Propose and verify* of an institution) answered `REAUTH_REQUIRED`; the app showed only the generic text with the code, at the top of the page, often out of sight | `error.REAUTH_REQUIRED` in English and Chinese says nothing was saved and how to recover (Settings → Sign out, sign in, repeat the step). An error message is scrolled into view. Repeating *Propose and verify* is safe: the database reuses the open candidate (candidate key) | `i18n/en.json`, `i18n/zh-Hans.json`, `js/main.js` (`status`) |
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
