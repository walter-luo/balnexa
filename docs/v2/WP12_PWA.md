<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# WP12 PWA: field rules, style B, Owner screens, offline, logo

Status: part 1 Builder-tested 2026-12-17 (commit 4bf9b48); part 2 Builder-tested 2026-12-17 (commit c20f0ed, test fix f3686b4) on `v2/draft05-impl` (PR #86,
draft; not independently verified). Plan row: "WP12 | PWA: member queries, offline, calendar, accessibility | S14, S20, UI |
M"; BR V2.1 adds AT-BR-FIELD (BR-PWA-6) and AT-BR-S35 (logo, BR-PWA-7). Part 1 delivers AT-BR-FIELD and AT-BR-UI without a
migration. Part 2 delivers the Owner offline cache (AT-BR-S20), the member checks (AT-BR-S14, D2a) and the logo (AT-BR-S35)
with migration 9085. Single user (CR-SU, D2, D2a): no member screen is added; member screens built in V1.0 stay as built.

| Part | Requirement | Acceptance |
|---|---|---|
| one field rule table for every PWA field and every command/query parameter | BR-PWA-6 | AT-BR-FIELD `table` |
| the Gateway refuses a forbidden value on REST and MCP, whatever the client | BR-INT-3 | AT-BR-FIELD `gateway` |
| the PWA blocks a forbidden value as it is typed; inline hints; nothing refused is sent | BR-PWA-2 | AT-BR-FIELD `pwa` |
| style B tokens and self-hosted type; text size 100-200 %; 360/390 px; 44 px targets | BR-PWA-1, D8 | AT-BR-UI |
| risky actions ask first; Cancel changes nothing | BR-PWA-2 | AT-BR-UI, AT-BATCH-UI-01 |
| Home, Accounts, Activity (calendar), Review, Reports, Add, Settings; Transaction → Edit → Save | BR-PWA-4 | AT-BR-UI, AT-NOAI-01…08 |
| calendar against RP-04 across Toronto DST changes and month ends | BR-RPT-7 | AT-BR-UI |
| Owner offline: last-sync view, entries kept across restart, one receipt per key, conflicts shown, storage failure shown, no offline approval, correction or report, zero rows after sign-out or another actor | BR-PWA-3 | AT-BR-S20 |
| viewer sees only granted rows and totals (partial label); refusals audited without a hint; revocation on the next request; a member session leaves zero ledger rows on the device | BR-MEM-1..3, D2a | AT-BR-S14 |
| logo: PNG, JPEG, WebP by content, at most 1 MB, SVG refused; Drive copy with SHA-256; header only, offline too; no ledger change | BR-PWA-7, D8 | AT-BR-S35 |

## Field rule table (BR-PWA-6, BR-INT-3)

`tools/s4/field_rules.py` replaces the draft generator. It reads the catalog from the migrations, classifies every input
parameter with the rules the Owner accepted on 2026-12-16 (classes, name rules, a short list of per-function overrides) and
writes three outputs: `docs/v2/Field_Rule_Table.md` (renamed from `_DRAFT`), and the same JavaScript module twice,
`apps/worker/src/field_rules.js` for the Gateway and `apps/pwa/public/app/js/field_rules.js` for the PWA. One checker,
`field_check.js`, is also kept byte-identical in both places. `--check` fails the build when an output is stale, the two
copies differ, a class is unknown, an override names no parameter, or a field the PWA uses (`data-field="ui.x"` or
`"cmd_x.param"`) is not in the table. Today: 187 commands and queries, 664 parameters, 25 PWA-only fields, 689 rules.

Gateway: after the catalog's JSON-schema check, `checkInput` checks each parameter that has a value against its class. A
refusal is `422 VALIDATION_FAILED` with `field` and `rule` (the class); MCP returns the same as a tool error. The value is
never echoed. `VALIDATION_FAILED` is already in every catalog entry's error list, so no client contract changes.

PWA: every `input`, `select` and `textarea` carries `data-field`. `fields.js` wires each screen as it is drawn (a mutation
observer on `main`): it sets the input mode, upper-casing and length, adds the rule's hint, and on each keystroke or paste
keeps the last value that can still become valid (`prefixOk`); the refused input shows the rule's error under the field
(`aria-invalid`, `aria-live`). On Send a capture-phase handler checks every field in full and stops the form before the
screen's own handler, so a refused value is never sent. The generic catalog forms get the same rules from the parameter
names.

## Style B and the screens (BR-PWA-1, BR-PWA-4, D8)

Tokens of `docs/v2/PWA_Style_D8.md` in `app.css`; dark only. DM Serif Display 400 and Source Sans 3 400/600 are
self-hosted (`fonts/`, OFL-1.1 texts beside them, from @fontsource 5.3.x; latin and latin-ext subsets only). Chinese uses
the system's CJK fonts. Everything is sized in rem; the text size (`--ts`, 100, 125, 150, 175, 200 %) scales the root font,
kept per device in `localStorage bnx.ts`; at 150 % and more `html.big` simplifies dense parts (calendar day totals).

- Header: the active logo (part 2) and the name, the language button and the text-size button (A+).
- Bottom navigation: five places, Home, Add, Activity, Review, More (the Owner chose this option on the decision card of
  2026-12-17 11:36 UTC). More lists Accounts, Reports and Settings first, then every menu item and task.
- Home: net worth per currency from RP-01 (never converted; the first figure is CAD when held), what waits for approval as
  one accent button, balances as rows, this month's spending (RP-07), owed on cards (RP-09), open Unresolved Funds (RP-15),
  Upcoming, last verified backup. A report the person may not read is left out, never estimated.
- Accounts: the F1 table (filter, CSV), add an account, the account tasks.
- Transaction → Edit → Save: a two-line entry (an account and a category, or two accounts of one currency) can be edited
  (amount, date, category, description, reason). Save asks first, then sends `correct_transaction` with the replacement; the
  database writes the reversal and the replacement (9051). Any other entry can be reversed (also asks first).
- Settings: text size and language, then the existing settings.
- Confirmations (BR-PWA-2): approve a batch, confirm or reject recurring series, withdraw a draft, save a correction, reverse
  an entry, and the generic forms of `authorize_restore`, `correct_transaction`, `draft_withdraw` and `approve_plan`. The
  dialog's focus starts on Cancel; Escape cancels.

## Part 2: Owner offline, member checks, logo (migration 9085)

### Database (9085_v2_pwa_logo_offline.sql)

- Logo: `bnx.instance_logo` (the bytes, type, size and SHA-256; at most 10; one row per SHA-256; no file name; never changed
  or deleted) and `bnx.instance_logo_choice` (append-only; the newest choice is active). `cmd_logo_upload` decides the type
  from the bytes (PNG, JPEG or WebP signature and structure), refuses `LOGO_TOO_LARGE` (over 1,048,576 bytes),
  `LOGO_TYPE_REFUSED` (SVG, text, truncated image) and `LOGO_LIMIT`; the same bytes return the stored logo. Its idempotency
  request is bound to the SHA-256 of the bytes, not to the base64 text. `cmd_logo_select`, `q_logo_list` (Owner, PWA only),
  `q_logo_active` (any signed-in member; with `logo_id` the Owner's preview). No logo function is on MCP.
- Drive copy: the Executor job `LOGO_ARCHIVE` writes one logo without a Drive copy per lease into the instance "logos"
  folder (`BNX_BACKUP_DOC_FOLDERS` entry `logos:<folder id>`). `wrk_logo_archived` binds the Drive file id and Drive's
  SHA-256 only when it equals the stored SHA-256; a failed copy (`COPY_FAILED`) or a different SHA-256
  (`DRIVE_SHA256_MISMATCH`) binds nothing and the logo stays due (`wrk_exec_due`). No scheduler launches the job yet (open).
- Unresolved Funds notes: `bnx.unresolved_note` (append-only, version 1, 2, ...), `cmd_set_unresolved_note` with
  `base_version` (another version on the server: `NOTE_CONFLICT`, nothing changes), `q_unresolved_notes` (open items the
  member may see with the current note and version). A note never changes an amount.
- Refusal audit: `wrk_audit_access_refusal` (bnx_worker only) records a refused access as `access_refused` with the member,
  connection and channel of the credential and only the tool and the error code; an unknown credential is a 401 and is
  never recorded.

### Gateway

- `GET /app/logo`: the active logo for any signed-in session (no ledger data), with the type the database decided,
  `nosniff`, `content-security-policy: default-src 'none'`, `cache-control: private, no-cache` and an ETag (304); the bytes
  are re-hashed and a mismatch answers `502 LOGO_INTEGRITY`. `?id=<logo id>` is the Owner's preview (a member gets 403).
  No session 401; no logo 404 `NO_LOGO`.
- A refusal (SQLSTATE P0403, or P0404 `NOT_AVAILABLE`) on REST, `/oauth/authorize` and MCP is audited through
  `wrk_audit_access_refusal`, best effort: a failed audit is logged and never changes the response.

### PWA

- `offline.js`: one IndexedDB store for the Owner only: `meta` (actor, whoami, catalog, last sync), `snap` (the latest answer
  of nine allowlisted queries), `pending` (entries made offline). It is wiped at sign-out, when another actor signs in, and
  for any session that is not the Owner's, so a member session keeps no ledger row on the device.
- Offline, the screens show the last synced figures under a banner with the last-sync time. Quick Entry and an Unresolved
  Funds note are kept on the device and later sent with their own idempotency key: an entry becomes a draft for Review, a note
  a new version. Approvals, corrections and reports say they need a connection. A storage failure says "Not saved on this
  device" and keeps the form.
- "Waiting to be sent" lists each entry as Waiting, Refused, Conflict or Sent, with Send now, Send all now, Edit, Discard and
  Send as a new draft. A changed body under a used key and a note edited elsewhere are shown as conflicts; the server keeps
  its version. Sign-out asks first when entries are unsent.
- The V1 queue (`bnx-queue`) is sent once more under the signed-in session and then removed.
- Service worker shell `bnx-shell-V2.0-R02`; the logo in its own cache `bnx-logo` (network first, one key), removed at
  sign-out; `?id=` previews are never cached. The CSP is unchanged (`img-src 'self' data:`): the upload preview is a data URL.
- Settings → Logo: choose an image (type and size checked from the bytes before sending; a refused file is never sent),
  preview, Upload and use, the stored logos with Use and In use.
- Home: when RP-01 says the view is partial because of grants, the totals carry "You see only the accounts shared with you,
  so these totals are partial."

## Tests

| Case | Where | What |
|---|---|---|
| AT-BR-FIELD `table` | `tests/py/br_cases_wp12.py` | oracle: the catalog of a freshly migrated database (SQL on the function comments); every parameter has a rule, every class has en/zh hint and error, both copies equal, `--check` clean |
| AT-BR-FIELD `gateway` | black-box "AT-BR-FIELD backend" (after the sign-in, account and token cases it needs) | REST and MCP refuse 012.00, -007.50, a card number, a leading space, 1980-01-01, 2100-01-01 with field and class; LIMIT 0 on a query; value not echoed; no draft created |
| AT-BR-FIELD `pwa` | PWA "AT-BR-FIELD PWA" | every field of 13 screens and of every catalog task form (more than 40) has a rule; 12a → 12, 12.345 → 12.34 (CAD), 012 → 0, card number refused, a value set around typing stopped at Send with nothing sent, LIMIT 05 → 5, Chinese texts |
| AT-BR-UI | PWA "AT-BR-UI" | 360/390 px × en/zh and 200 % at 360 px on ten screens: no overflow, no clipped button, 44 px targets, axe clean; tokens and fonts; A+ and Settings text size; Edit → Save and Reverse with Cancel; restore asks; calendar = RP-04 on 2026-03 (DST), 2026-10/11 (DST, month end) |
| AT-BR-S14 `grants_db` | `tests/py/br_cases_wp12b.py` | a viewer invited after two accounts sees only the granted one (F1 280.00 = the Owner's row), RP-01 `partial_view` {true, [GRANTS]} without the other account's amount or label; read of the other account 404 NOT_AVAILABLE; post, correction, approval (the plan stays frozen), self-grant, grant edit, invitation 403 FORBIDDEN_ROLE, no hint; the audit function refuses the app role (42501), a malformed tool or code and an unknown credential (P0401) and records nothing for them; seven entries with tool and code only; the viewer's audit trail holds only their own; first read after revocation NOT_AVAILABLE; ledger fingerprint unchanged; `audit_verify() = 0` |
| AT-BR-S14 `gateway` | black-box "AT-BR-S14 gateway" | the same on REST; AI consent by the viewer 403; each refusal audited once on channel pwa (the consent as `oauth_authorize`); an AI tool outside its consent refused and audited on channel mcp |
| AT-BR-S14 `pwa` | PWA "AT-BR-S14 PWA" | a member and a viewer visit nine screens: zero rows in the app's IndexedDB stores, no `/api/` response in Cache Storage, offline no figure; the viewer sees only the granted account and the partial label |
| AT-BR-S20 `notes_db` | `tests/py/br_cases_wp12b.py` | a draft sent twice under one key: one plan, `replayed`; a changed body: IDEMPOTENCY_CONFLICT; note versions 0 → 1 (replay keeps 1) → 2; the same key with another note IDEMPOTENCY_CONFLICT; an edit begun at 0 after version 1: P0409 NOTE_CONFLICT, server text and version kept; ledger fingerprint unchanged |
| AT-BR-S20 `pwa` | PWA "AT-OFF-01", "AT-BR-S20 offline" | restart offline shows the last synced view and time; two entries and a note kept across restart; reconnect and a lost reply give one receipt per key; changed body and conflicting edit shown as conflicts; storage failure shown; no approval, correction or report offline; another account and sign-out leave zero rows |
| AT-BR-S35 `drive` | `tests/py/br_cases_wp12b.py` with the Drive v3 mock | the fixture's PNG, JPEG and WebP stored with their SHA-256 and made active in turn; SVG, 1 MB + 1 byte, text named .png refused with the pinned errors; the production job through `bnx_exec.__main__.build`: a copy Drive refused and a copy with another SHA-256 bind nothing, the next run copies each logo once (three files, same bytes); the app role cannot bind; ledger, F1 and RP-01 unchanged |
| AT-BR-S35 `upgrade_9084` | `tests/py/br_cases_wp12b.py` | a household populated on the 9084 chain (postings, an open Unresolved Funds item, a draft) upgraded: only 9085 applied; ledger, F1, RP-01 and the review queue unchanged; no logo, note version 0, nothing due; a logo and a note then work; audit chain intact |
| AT-BR-S35 `gateway` | black-box "BB-LOGO-01" | 401, 404 NO_LOGO, pinned 422 errors with no echo, replay and 409 on other bytes under one key, bytes and headers, ETag 304, `?id=` 422/200/404, LOGO_LIMIT, no MCP tool |
| AT-BR-S35 `pwa` | PWA "AT-BR-S35 logo" | refused files show the reason and are never sent; each upload shows in the header (`/app/logo?v=<sha>`, decoded); selected in turn; a member sees the logo but not a preview; offline reload shows it; manifest icon, ledger and report projections unchanged |

The BR runner runs the node cases itself (`node --test --test-name-pattern …`) and reports NOT_TESTED, never PASS, when node
or the packages are missing. CI installs the PWA packages before the BR step and skips the PWA cases the BR step runs
(AT-BR-FIELD PWA, AT-BR-UI, AT-BR-S14 PWA, AT-BR-S20, AT-BR-S35, AT-OFF-01) in the PWA step so they run once.

Regression at 4bf9b48 (records `EVIDENCE/regression/2026-12-17_4bf9b48_pg16-c`, `_pg17-c`, `_pg17-icu-en-CA`): G0 and all 32 S4
core suites pass on PG16 C, PG17 C and PG17 ICU; BR acceptance 37 leaves PASS, 0 FAIL, 18 NOT_TESTED of 55 on each; black-box
44/44; PWA 29/29 plus the two cases in the BR step; dispatch simulation OK. GitHub CI at 4bf9b48: all five jobs green.

Regression at c20f0ed, part 2 (records `EVIDENCE/regression/2026-12-17_c20f0ed_pg16-c`, `_pg17-c`, `_pg17-icu-en-CA`): G0 and
all 32 S4 core suites pass on PG17 C and PG17 ICU, 348 pass, 0 fail, 15 skip each (skip = BR NOT_TESTED); BR acceptance 40
leaves PASS, 0 FAIL, 15 NOT_TESTED of 55 on each server (variants 69 PASS, 0 FAIL, 16 NOT_TESTED; new PASS leaves AT-BR-S14,
AT-BR-S20, AT-BR-S35); black-box 46/46; PWA 28/28 plus the six cases in the BR step; dispatch simulation OK. On PG16 C,
`run_s4_core29` AT-BKP-COPY-DRILL (WP11) failed once: the test's Drive mirror copied into `inbox/` before the job had made that
folder, so the mirror thread died and the drill timed out. Test harness only; f3686b4 makes the folder in the mirror, and
`run_s4_core29` then passed 2/2 on all three servers (record `2026-12-17_f3686b4_core29-rerun`). Two PG16 suites
(`run_s4_core6`, `run_s4_core7`) were re-run on c20f0ed after a suite started by hand on the same cluster dropped their
databases; both passed, and the first outputs are kept in the record. GitHub CI at c20f0ed: all five jobs green.

Changed existing tests (intended): the balances table is on Accounts (AT-NOAI-02, AT-UI-01), the menu heading is "More"
(AT-A11Y-01/02), the reversal and the batch/recurring approvals click the confirmation (AT-NOAI-03, AT-BATCH-UI-01 now also
cancels first, AT-RCR-UI-01), the handoff note with an account number is refused as typed and by the Gateway (AT-HX-06), and
BB-SCHEMA-01 expects the rule refusal for `size: "-1"`.

Changed existing tests in part 2 (intended): AT-MENU-01/02 lists `q_logo_active` as reached elsewhere (`GET /app/logo`);
AT-UI-02 runs as a member, who sees no figure offline (D2a; the Owner's offline view is AT-BR-S20); AT-OFF-01 now checks that
the Owner's offline Quick Entry is kept as a draft and that a member's entry is not kept on the device (D2a); UT-WP11-01 reads
the release's migration list with 9085.

## Internal decisions (made in this package, listed for the Owner)

1. A rule refusal uses the existing `422 VALIDATION_FAILED` with `field` and `rule`; the value is never echoed. It runs after
   the schema check, on REST and MCP.
2. Text classes refuse any run of nine or more digits (with spaces, dots or dashes between): account, card and ID numbers
   stay out of free text. PASTE (handoff import) is the exception.
3. DATE accepts 1990-01-01 to 2099-12-31 (a fixed range, not "next year", so a test never depends on the clock).
4. New classes: LIMIT (1-500), PASTE, YEAR (1990-2099), PERCENT, HANDOFF_CODE, JURISDICTION, FILE. PICK_IDS may be empty.
5. Twelve parameters whose name says too little are set by hand (`OVERRIDES` in the tool): the mail read-end `reason`
   (CHOICE), the cost-status `month` (DATE), the hand-off import `text` (PASTE), two search texts (TEXT_SHORT), a household
   setting's `value` and three object parameters, onboarding `scope` and `coverage` and the financial `policy`
   (STRUCTURED), the institution `code` (CODE), an observation's `revision_of` (COUNT) and mail `coverage_home` (SWITCH).
6. An integer whose smallest value is 1 or more refuses a first 0 as typed; other numbers refuse a leading 0 before a digit.
7. Quick Entry and Edit amounts are unsigned with the currency's minor units (JPY 0, CAD 2, BHD 3); the sign comes from the
   type (expense, income, transfer).
8. Fonts: latin and latin-ext subsets only; CJK from the system (Noto Sans SC is not shipped, for size).
9. The edit form is offered only for two-line entries; the category is preselected when its name matches, otherwise the
   Owner picks it. Other entries keep Reverse.
10. The three classes the app fills in (HASH, TOKEN, STRUCTURED) got a short hint text too ("Filled in by the app"), so every
    class has a hint and an error in both languages (the case `table` checks it).
11. Service worker shell `bnx-shell-V2.0-R01` (adds the rule modules and fonts); manifest theme and background colours are
    the forest ground; the install icon is unchanged (D8).

Part 2:

12. Logo bytes are kept in the database (at most 10, each at most 1 MiB), so the Gateway can serve the header image to any
    session without a Drive call; the Drive copy is the Executor job LOGO_ARCHIVE, bound only when Drive's SHA-256 equals
    the stored one.
13. The image type is decided from the bytes; the file name is never stored. Pinned errors: LOGO_TOO_LARGE,
    LOGO_TYPE_REFUSED, LOGO_LIMIT. The same bytes again return the stored logo (no duplicate).
14. `GET /app/logo` serves any signed-in session; `?id=` (one stored logo) is the Owner's preview. The header image is not
    ledger data, so a member's device may cache it; the cache is removed at sign-out.
15. The upload is a JSON command with the bytes in base64. Its idempotency request is bound to the SHA-256 of the bytes,
    and the base64 text is not scanned for card numbers (the scan of 1.3 MB took about 3 s and the text is not a person's
    text).
16. Offline, the Owner's entries become drafts (Owner decision 2026-11-12); each keeps its idempotency key, so a lost reply
    or a retry gives one receipt.
17. The offline store holds the Owner's data only and is wiped at sign-out, when another actor signs in on the device, and
    for any other session.
18. Unresolved Funds notes are versioned; an edit carries the version it started from and a newer server version refuses it
    with NOTE_CONFLICT (never overwritten).
19. Sign-out asks first when entries made offline are unsent; signing out deletes them from the device.
20. Each waiting entry shows Waiting, Refused, Conflict or Sent, with Send now, Edit, Discard and Send as a new draft.
21. A storage failure is shown ("Not saved on this device") and the form keeps what was typed.
22. Offline there is no approval, correction or report; the cached figures carry the last-sync time.
23. The V1 draft queue on a device is sent once more and then removed; nothing new is added to it.
24. Members get no offline queue and no offline figures (D2a).
25. A refused access (P0403, or P0404 NOT_AVAILABLE) on REST, `/oauth/authorize` and MCP is audited as `access_refused`
    with the tool and the code only; best effort, the response is never changed by the audit.
26. Home labels the totals as partial when RP-01 says the view is partial because of grants.
27. The header logo is capped at a quarter of the screen width and the name wraps under it, so 200 % text at 360 px does not
    overflow.

## Open items

- LOGO_ARCHIVE is built and tested against the Drive mock only; no scheduler launches it yet and the instance "logos" folder
  is not created by the installer (with the Executor deployment, M0-A/M0-B). Live Drive: NOT_TESTED.
- Real-device checks (offline on a phone, logo upload from a phone's photo library, IndexedDB quota) are a separate provider
  case (registry).
- Inner fields of structured parameters (statement lines, plan items) and per-field MONEY sign rules: next table revision.
- Step and typing budgets per daily task (BR-PWA-5) are not pinned yet.
- BR-IN-8 is listed under AT-BR-S14 in the registry; the separate authorization of original reads is the subject of
  AT-BR-S08 and S09 (the S08 `drive` variant is still NOT_TESTED) and is not repeated in AT-BR-S14.
