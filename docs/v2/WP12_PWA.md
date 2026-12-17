<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# WP12 PWA, part 1: field rules, style B, Owner screens

Status: Builder-tested 2026-12-17 on `v2/draft05-impl` (PR #86, draft; commit 4bf9b48; not independently verified). Plan row: "WP12 | PWA: member queries, offline, calendar,
accessibility | S14, S20, UI | M"; BR V2.1 adds AT-BR-FIELD (BR-PWA-6) and AT-BR-S35 (logo, BR-PWA-7). Part 1 delivers
AT-BR-FIELD and AT-BR-UI. Part 2 (open, below) is the Owner offline cache (AT-BR-S20), the member zero-cache check
(AT-BR-S14, D2a) and the logo upload (AT-BR-S35). No migration in part 1: the database is unchanged; the Gateway and the PWA
change. Single user (CR-SU, D2, D2a): no member screen is added; member screens built in V1.0 stay as built.

| Part | Requirement | Acceptance |
|---|---|---|
| one field rule table for every PWA field and every command/query parameter | BR-PWA-6 | AT-BR-FIELD `table` |
| the Gateway refuses a forbidden value on REST and MCP, whatever the client | BR-INT-3 | AT-BR-FIELD `gateway` |
| the PWA blocks a forbidden value as it is typed; inline hints; nothing refused is sent | BR-PWA-2 | AT-BR-FIELD `pwa` |
| style B tokens and self-hosted type; text size 100-200 %; 360/390 px; 44 px targets | BR-PWA-1, D8 | AT-BR-UI |
| risky actions ask first; Cancel changes nothing | BR-PWA-2 | AT-BR-UI, AT-BATCH-UI-01 |
| Home, Accounts, Activity (calendar), Review, Reports, Add, Settings; Transaction → Edit → Save | BR-PWA-4 | AT-BR-UI, AT-NOAI-01…08 |
| calendar against RP-04 across Toronto DST changes and month ends | BR-RPT-7 | AT-BR-UI |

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

- Header: name (and the active logo when one is set, part 2), the language button and the text-size button (A+).
- Bottom navigation: five places, Home, Add, Activity, Review, More (decision card of 2026-12-17, recommended option; the
  card is open). More lists Accounts, Reports and Settings first, then every menu item and task.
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

## Tests

| Case | Where | What |
|---|---|---|
| AT-BR-FIELD `table` | `tests/py/br_cases_wp12.py` | oracle: the catalog of a freshly migrated database (SQL on the function comments); every parameter has a rule, every class has en/zh hint and error, both copies equal, `--check` clean |
| AT-BR-FIELD `gateway` | black-box "AT-BR-FIELD backend" (after the sign-in, account and token cases it needs) | REST and MCP refuse 012.00, -007.50, a card number, a leading space, 1980-01-01, 2100-01-01 with field and class; LIMIT 0 on a query; value not echoed; no draft created |
| AT-BR-FIELD `pwa` | PWA "AT-BR-FIELD PWA" | every field of 13 screens and of every catalog task form (more than 40) has a rule; 12a → 12, 12.345 → 12.34 (CAD), 012 → 0, card number refused, a value set around typing stopped at Send with nothing sent, LIMIT 05 → 5, Chinese texts |
| AT-BR-UI | PWA "AT-BR-UI" | 360/390 px × en/zh and 200 % at 360 px on ten screens: no overflow, no clipped button, 44 px targets, axe clean; tokens and fonts; A+ and Settings text size; Edit → Save and Reverse with Cancel; restore asks; calendar = RP-04 on 2026-03 (DST), 2026-10/11 (DST, month end) |

The BR runner runs the node cases itself (`node --test --test-name-pattern …`) and reports NOT_TESTED, never PASS, when node
or the packages are missing. CI installs the PWA packages before the BR step and skips those two cases in the PWA step so
they run once.

Regression at 4bf9b48 (records `EVIDENCE/regression/2026-12-17_4bf9b48_pg16-c`, `_pg17-c`, `_pg17-icu-en-CA`): G0 and all 32 S4
core suites pass on PG16 C, PG17 C and PG17 ICU; BR acceptance 37 leaves PASS, 0 FAIL, 18 NOT_TESTED of 55 on each; black-box
44/44; PWA 29/29 plus the two cases in the BR step; dispatch simulation OK. GitHub CI at 4bf9b48: all five jobs green.

Changed existing tests (intended): the balances table is on Accounts (AT-NOAI-02, AT-UI-01), the menu heading is "More"
(AT-A11Y-01/02), the reversal and the batch/recurring approvals click the confirmation (AT-NOAI-03, AT-BATCH-UI-01 now also
cancels first, AT-RCR-UI-01), the handoff note with an account number is refused as typed and by the Gateway (AT-HX-06), and
BB-SCHEMA-01 expects the rule refusal for `size: "-1"`.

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

## Open items

- **Part 2 (next):** AT-BR-S20 Owner offline cache (last-sync view, pending entries surviving restart, retries, conflicts,
  storage failure, logout and actor switch; queued items stay drafts, Owner decision 2026-11-12), AT-BR-S14 member session
  stores no ledger data on the device, AT-BR-S35 logo upload (PNG/JPEG/WebP by content, at most 1 MB, SVG refused, Drive with
  SHA-256, header only, offline). The header already shows a logo when the configuration names one.
- The bottom-navigation card (five places) is open; the build follows the recommended option.
- Inner fields of structured parameters (statement lines, plan items) and per-field MONEY sign rules: next table revision.
- Step and typing budgets per daily task (BR-PWA-5) are not pinned yet.
- Real-device checks are a separate provider case (registry).
