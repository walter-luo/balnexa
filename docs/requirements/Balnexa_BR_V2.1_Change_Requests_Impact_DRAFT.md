# Balnexa — BR V2.0 Draft-05 — Change requests CR-01…CR-07 and single-user scope: baseline, impact and plan

`DRAFT — AI-generated` (Claude, 2026-12-16). Report and proposal. The Owner decided D1–D10 on 2026-12-16 (§4.3). This file still changes neither Draft-05, the code nor any instance; BR V2.1 is the next step. No code was written, nothing was merged, closed or deleted.

| Field | Value |
|---|---|
| Purpose | Steps 1–3 of the Owner's change-request prompt of 2026-12-15: confirm the baseline, analyse the impact of each new Owner requirement on Draft-05 and on the work already built, and propose the amendment, the revised work-package plan and the decisions the Owner needs to make |
| Requirements baseline | BR V2.0 Draft-05, `docs/requirements/Balnexa_Business_Requirements_V2.0_DRAFT.md` at `42fc0cb` (PR #85), confirmed by the Owner on 2026-12-12 |
| Implementation state | PR #86 branch `v2/draft05-impl` at `a202716` (2026-12-12T17:14Z), CI green on all five checks |
| Source of the change requests | The Owner's prompt of 2026-12-15 (items OR-01…OR-07 and a scope limit). Claude drafted that wording from the Owner's spoken and written items in the Owner's main Claude chat; it had not reached the repository or the Balnexa project before this file. The Owner confirms or corrects the wording with decision D1 |
| Ids | The prompt numbered the items OR-01…OR-07. Those ids collide in form with the Requirements Book ids (OR-P-01, OR-A-02 …), so this file uses **CR-01…CR-07** (CR-0n = prompt OR-0n) and **CR-SU** for the single-user scope limit |
| Privacy | Generic. No household names, identities, account identifiers, tax years or balances |

---

## 1. Step 1 — Baseline confirmed (report only)

### 1.1 Repository and pull requests (read on 2026-12-16 from GitHub)

| Item | State | Evidence |
|---|---|---|
| Repository | `walter-luo/balnexa`, private, the Owner's personal account | GitHub API |
| `main` | `a79e7a9`, V1.0-R24, schema 9060, merged 2026-12-04 (PR #84). Test and production instances run it. Real data was opened on production on 2026-11-24, then data entry paused; go-live was never declared (briefing Q-1, Draft-05 BR-RST-3) | `git log`, `docs/s4/S4_Project_Briefing_2026-12-11.md` |
| PR #85 | Open, draft, base `main`, head `42fc0cb`: Draft-05, clause crosswalk, finding-resolution matrix, Owner Decision Response, questionnaire, the Owner's requirement books under `docs/requirements/sources/`, briefing | PR #85; Draft-05 header |
| Owner confirmation | 2026-12-12: "Confirm BR V2.0 Draft-05 as baseline and authorize engineering on which branch?" answered "Yes, new branch off 42fc0cb" in the Balnexa Design & Development project | Decision card in that project's timeline |
| PR #86 | Open, draft, base `s4/briefing-2026-12-11` (stacked on #85), head `a202716`. Migrations 9061–9065, `docs/v2/*`, acceptance harness | PR #86; `docs/v2/Draft05_Implementation_Plan.md` |
| CI on `a202716` | PG16 C, PG17 C, PG17 ICU db-tests, secret scan and executor image: all `success` (2026-12-12T17:15–17:40Z). The db-test legs include the "BR V2.0 acceptance" step | GitHub check runs |
| PR #87 | Open, draft, base `main`, 2026-12-13: open-source readiness edits to README, ROADMAP, CONTRIBUTING, SECURITY and QUICKSTART. No requirement content | PR #87 |
| Other branches | About 90 historical `s4/*` branches plus `review/g0-*`; none carries requirement changes after `42fc0cb` | branch list |

### 1.2 Work-package plan and where the work stopped

Plan: `docs/v2/Draft05_Implementation_Plan.md` §4, WP0–WP14, order WP0 → WP1 → WP2/WP3 → WP4 → WP8 → WP7 → WP6 → WP9 → WP10 → WP5 → WP11 → WP12 → WP13 → WP14.

| WP | State at `a202716` | Leaves recorded as PASS (author-run, local PG16; CI green) |
|---|---|---|
| WP0 harness | Done: registry of 47 AT-BR leaves, independent oracle, fixtures with SHA-256 manifest, runner, CI step | — |
| WP1 account identity (9061) | Done | S07a, S07b, S07c, S07d |
| WP2 event effects | Partly done: RP-01 net-worth presentation (9062) fixed the S02 card-refund presentation at the root | S01, S02 bank refund, S02 card refund |
| WP3 Unresolved Funds (9063) | Done; S24 only for its worked and never-automatic variants | S03 (both orders), S04, S23 |
| WP4 intake | Part 1 done (9065); S08 onboarding at scale, INT-4, INT-9 and the S24 statement variants open | S06, S21, S22 |
| WP7/WP8 (9064) | Done for S18, S05 and RP-13 | S05, S18 (both directions) |
| WP5, WP6, WP9–WP14 | Not started | — |

**Where it stopped.** The implementation thread in the Balnexa Design & Development project last pushed `a202716` on 2026-12-12 and listed "WP4 remainder: S08 onboarding at scale, INT-4, INT-9, S24 statement variants" as in progress. On 2026-12-14 04:04 UTC that project posted a usage-limit notice ("resets in about 4 days", automatic continuation). The reset time in the notice is 2026-12-18 01:00 UTC (2026-12-17 20:00 Toronto). No commit has reached PR #86 since 2026-12-12.

### 1.3 Open acceptance failures

- **AT-BR-S02 card refund** was recorded as FAIL in `docs/v2/WP0_BR_Acceptance_Harness.md` and in the PR #86 description. `docs/v2/WP7_WP8_Company_Loans_FX.md` later records "All implemented AT-BR leaves PASS: S01, S02 x2 …", and CI on `a202716` is green with the acceptance step included. The failure is therefore resolved; the WP0 note and the PR #86 description are stale and should be corrected in the next push. This file did not rerun the suite.
- No other FAIL is recorded. 14 of the 47 registered leaves are recorded as PASS (S01, S02, S03, S04, S05, S06, S07a–d, S18, S21, S22, S23). The other 33, including S24 whose statement variants are still open, remain NOT_TESTED.
- Known open item from WP4 part 1: the member cannot yet accept only the new rows of an overlapping statement file (`docs/v2/WP4_Intake_Identity_Receipts.md`).

### 1.4 Paste-ready project instructions and context (for the Balnexa project, after the Owner decides the open items in §4.3)

```
Balnexa project instructions (draft 2026-12-16; replace the bracketed parts after the open decisions)

Repository: walter-luo/balnexa (private, my personal account). Never TambitionGroup.
Requirements baseline: Business Requirements V2.0 Draft-05 (PR #85, commit 42fc0cb), confirmed by me on 2026-12-12.
Pending amendment: V2.1 change requests CR-01..CR-07 and CR-SU, impact analysis in
docs/requirements/Balnexa_BR_V2.1_Change_Requests_Impact_DRAFT.md. Not binding until I approve it.
Implementation: PR #86 (branch v2/draft05-impl), WP0-WP4 part 1 done; plan in docs/v2/Draft05_Implementation_Plan.md.
Production: V1.0-R24 on main. Frozen until go-live (BR-RST-3).

Authority order: my decisions and the confirmed BR baseline > runtime instructions > skills > these project instructions.

Daily log (CR-02): at the start of every work session read the current daily log in my Google Drive
([Balnexa data folder]/00-Governance/Daily-Log/, current month's Google Doc). At the end of every session write
what happened, current status, open items, unfinished work and next planned items. The log is never stored in the repository.
Document formats (CR-04): instance documents that change in operation are Google Docs; governance files that do not
change in operation (requirements, skills, AI-ENTRY, conventions) stay Markdown in the repository.
Scope (CR-SU, decided 2026-12-16): single user going forward. Keep the member features already built as they are;
do not build or extend family member accounts, roles or permissions.
Tests: Claude implements and runs all acceptance and regression tests; ChatGPT reviews and reruns; I do no routine testing.
Boundaries: no merge, deployment, production data, paid service or deletion without my explicit approval.
Work only on branches; draft PRs for my review.
```

---

## 2. The change requests (text as drafted on 2026-12-15)

| Id | Change request |
|---|---|
| CR-01 | **Input formats.** Invoices, bank and card statements, and government documents, in PDF, JPG and other images, Excel, CSV, Word, and HTML email with attachments, including files stored in Google Drive. Accept every reasonably possible format; any file the system cannot read is reported to the Owner, never silently skipped. Image/OCR amounts require Owner confirmation before use. Every statement read must verify opening and closing balances; any mismatch is reported, never silently accepted |
| CR-02 | **Daily log / persistent memory** kept in the Owner's Google Drive, not in the repository. Automatically records daily operating events, current status, open items, unfinished work and planned items. Read at the start and written at the end of every work session |
| CR-03 | **PWA interface** suitable for users of any age, easy to operate, with a European dark-toned artistic aesthetic, requiring no extra thought from the user. Prompts sufficient and clear. Every input field validated by data type and business meaning and blocks invalid input as it is typed (a numeric field rejects letters; a field whose first digit cannot be 0 rejects a leading 0). Assistive aids (defaults, pickers, inline hints, confirmation of risky actions). A complete field rule table for Owner review. Validation enforced on both front end and back end |
| CR-04 | **Instance data documents use Google Docs**, not Markdown, because ChatGPT can read and create but not edit `.md` files. Governance files that do not change in operation stay in Markdown |
| CR-05 | **Logo.** The PWA allows uploading and selecting a logo image |
| CR-06 | **Tax-season document collection.** During the year, automatically file personal tax slips and receipts (T4, T5, RRSP, medical, donations and similar) by tax year, and export them in one step as a package for the accountant or the Owner's own filing |
| CR-07 | **Subscriptions and recurring bills.** Show every recurring charge, its amount and next date, and remind the Owner before renewals and due dates |
| CR-SU | **Scope limit.** Balnexa stays single-user. No family member accounts, roles or permissions |

---

## 3. Step 2 — Change impact analysis

Legend for "Rework of WP0–WP4": **None**; **Small** (a field, a flag or a test leaf on code already built); **Medium** (a command or migration already built changes behaviour).

### 3.1 CR-01 Input formats, unreadable files, OCR confirmation, statement balance check

**What Draft-05 already says.** BR-IN-1 lists statements and structured exports (CSV, XLSX, OFX/QFX, wallet and payment-provider exports), banking mail, photos, voice or text, and manual entry. BR-IN-6 makes unsupported or password-protected mail attachments exceptions. BR-IN-8 accepts complete unredacted documents and keeps originals in Drive. BR-ACC-8 treats statement balances as observations and never fabricates an adjustment. In code, statement drafts already check the balance chain opening + lines = closing (V-04 in 9043) and compare the opening with the previous statement's closing.

**What is new.** (a) Word (DOC/DOCX), HTML email bodies, images other than phone photos (scans in JPG, PNG, HEIC, TIFF), invoices and government documents (notices of assessment, benefit and other notices) as named inputs, and Google Drive native files (Docs, Sheets). (b) A file-level "cannot read" outcome for every input channel, not only mail. (c) Amounts read by OCR from an image or scan need the Owner's confirmation before use, which is stricter than batch confirmation in BR-AI-1. (d) The balance check becomes a stated requirement with a reported outcome for every statement, including scanned ones.

| BR sections that change | Change |
|---|---|
| BR-IN-1 | Add the formats in (a); "every reasonably possible format" means every format the AI host or a deterministic parser can read; the list is maintained in the intake skill, not frozen in the BR |
| BR-IN-2 | Inventory gives every file in scope exactly one outcome: read, duplicate, unsupported format, password-protected, corrupt or empty, out of scope. Nothing is dropped from the inventory. The Owner sees the unread files in the batch summary |
| BR-IN-5, §4.1 Source fact | Each source fact carries how its amounts were obtained: text layer, structured file, OCR from image or scan, manual entry. OCR amounts are never part of the clean group in BR-AI-1; they are confirmed per document (D4) |
| BR-ACC-8, new BR-IN-10 | For each statement: opening + lines = closing in native currency; opening = previous closing for the same account-currency; a mismatch is reported in the batch and blocks clean approval of that statement; never an adjustment entry |
| BR-AI-1 | Clean group excludes OCR-sourced amounts and statements with a balance mismatch |

| Absorbed by | New acceptance tests | Rework of WP0–WP4 |
|---|---|---|
| WP4 remainder (S08 onboarding at scale) | **AT-BR-S31** format matrix: one synthetic file per format and channel (Drive, mail, chat), including Word, HTML mail body, scanned PDF, JPG/PNG/HEIC, Google Doc/Sheet, a corrupt file, a password-protected file and an unknown type; expected outcome per file, zero silent drops. **AT-BR-S32** balance verification: chain break, opening ≠ previous closing, OCR misread of one line; each reported, never auto-adjusted, approval of that statement refused until resolved | **Small.** WP4 part 1 (S06 receipts) needs the amount-source flag on source facts and an OCR receipt variant. 9043's V-04 check already exists; S32 adds the reporting and blocking tests. Provider reading of real Word, HEIC and HTML files is a host capability and stays NOT_TESTED until qualified |

### 3.2 CR-02 Daily log in Google Drive

**Draft-05.** No daily log. Nearby: BR-AI-2 (one runtime-instructions file in Drive), BR-AI-3 (Issue-Log in private GitHub Issues), BR-BKP-4 (last backup success and age), BR-GEN-3 (household records never in the repository).

**New requirement (proposed BR-AI-7 Operating log).** A daily log in the instance's Drive folder, written by every AI work session at its end and read at its start; it records operating events, current status, open items, unfinished work and planned items. It holds no excluded fields (BR-0.7: no full account numbers, SIN or other identifiers), refers to records by stable ids, and is not evidence for any figure (figures still come from the database, BR-GEN-4). It complements, and does not replace, the Issue-Log and the audit trail.

| BR sections that change | Absorbed by | New acceptance tests | Rework of WP0–WP4 |
|---|---|---|---|
| New BR-AI-7; BR-AI-2 (authority: the log informs, never overrides instructions); BR-GEN-3 (log is instance data in Drive); §4.1 adds "Operating log entry"; BR-BKP-3 manifest includes the log | WP13 (host, AI-ENTRY, skills, lifecycle); skills `balnexa-entry` and the AI-ENTRY read order gain "read log" and "write log" steps | **AT-BR-S33**: simulated session reads the current log before any tool call and appends one entry at the end; an interrupted session leaves an "unfinished" entry on next start; an entry with an excluded-field marker is refused by the skill test; the log never appears in the repository scan. Real Drive writes by each host are a provider case, NOT_TESTED until qualified | None |

Unattended jobs (the backup run, BR-BKP-2) could also append to the log; whether they do is decision D6.

### 3.3 CR-03 PWA for any age, artistic dark European look, field validation

**Draft-05.** BR-PWA-1 already requires a phone-first, restrained European-inspired dark palette, readable amounts and touch-sized controls; BR-PWA-2 pickers, defaults and native inputs; AT-BR-UI sets 4.5:1 contrast and 44 CSS px targets. Backend validation exists per command (`VALIDATION_FAILED`). The PWA today derives only the input mode from a pattern (`render.js`); it does not block invalid characters as they are typed.

**New.** (a) Usable by any age: adjustable text size, plain wording, no hidden gestures. (b) "Artistic" European dark look, which is a matter of taste: an Owner-approved visual reference is needed before build (D8). (c) Per-field validation as typed, by data type and business meaning, with the same rule enforced by the backend. (d) A complete field rule table for Owner review. (e) Confirmation of risky actions (approve batch, delete pending entry, correction of a posted entry, restore).

| BR sections that change | Change |
|---|---|
| BR-PWA-1 | Add "suitable for all ages", text-size setting, and the Owner-approved visual reference |
| BR-PWA-2 | Add input-as-typed blocking, inline hints, defaults, and risky-action confirmation |
| New BR-PWA-6 Field rules | One field rule table: field, data type, allowed characters, length, range, first-character rules, business rule, default, hint text in both languages, error text. The PWA and the backend use the same table; a field without a rule fails the build test |
| BR-MEM-2, BR-INT-3 | Backend refuses any value the table forbids, whatever the client |

| Absorbed by | New acceptance tests | Rework of WP0–WP4 |
|---|---|---|
| WP12 (PWA). The field rule table is derived first, from the curated tool schemas (9026/9032), the command validators and `menu.json`, and goes to the Owner for review before WP12 build | **AT-BR-FIELD**: for every rule, valid input accepted, each invalid class blocked as typed in the PWA (mobile emulation) and refused by the API with the pinned error; table-coverage check. **AT-BR-UI** extended: text-size 200 % with no clipped control, risky-action confirmation present for each listed action | **Small.** Commands added in 9061–9065 get their fields into the table and any missing backend check added (for example tail, amount and date fields); the menu entries added in WP4 are redone in WP12 anyway |

### 3.4 CR-04 Instance documents as Google Docs

**Draft-05 and current conventions.** The instance data folder (`docs/s4/Data_Folder_Convention.md`) keeps `00-Governance/BALNEXA-AI-ENTRY.md`, the R0 runtime file `00-Governance/R0/<generation>/R0-BALNEXA-INTERIM-AMENDMENT.md`, skills `50-Skills/.../SKILL.md` and AI reports in `40-Reports`; the index is already a Google Sheet. The AI-ENTRY template checks the SHA-256 of the exact bytes of the R0 file and of each `SKILL.md`. BR-AI-2 requires one active runtime-instructions file with version and rollback; BR-TAX-4 requires versioned Tax Knowledge; BR-RPT-4 requires a saved report's archive reference and hash.

**Impact.** A native Google Doc has no stable byte content to hash. Version identity must move to the Drive revision id plus a hash of a defined export (for example plain-text export). This touches every check that hashes an instance document.

| Document | Changes in operation? | Proposed format |
|---|---|---|
| Daily log (CR-02) | Yes | Google Doc |
| Runtime-instructions file (BR-AI-2, today R0) | Yes | Google Doc, version = revision id + export hash (D7) |
| Tax Knowledge versions (BR-TAX-4) | Yes | Google Doc per taxpayer and year |
| AI reports for reading (`40-Reports`) | Yes | Google Doc; the saved report archive under BR-RPT-4 stays an immutable file with its hash |
| Index | Yes | Google Sheet (unchanged) |
| AI-ENTRY instance file | Only at installation or upgrade | Markdown (D7) |
| Skills, requirements, conventions, R0 master in the repository | No | Markdown (unchanged) |

| BR sections that change | Absorbed by | New acceptance tests | Rework of WP0–WP4 |
|---|---|---|---|
| New BR-GEN-8 Document formats; BR-AI-2 (version identity of a Google Doc); BR-TAX-4; BR-RPT-4 (reading copy versus archive); BR-BKP-3 (backup exports Google Docs to a stable format); `Data_Folder_Convention.md` and the AI-ENTRY template | WP13 (host and AI-ENTRY), WP6 (Tax Knowledge), WP9 (reports), WP11 (backup export) | **AT-BR-S34**: each instance document class is created in its required format; the runtime-instructions check passes on the recorded revision and fails on an edited revision; backup restores a Google Doc's exported text byte-identically to its recorded export hash. Whether ChatGPT and Claude connectors can **edit** a Google Doc is a provider fact to qualify; the Owner's statement that ChatGPT cannot edit `.md` files is recorded as the reason, not tested | None |

### 3.5 CR-05 Logo upload and selection

**Draft-05.** Nothing. The PWA ships one `icon.svg` and a static `manifest.webmanifest`.

**Proposed BR-PWA-7.** The Owner uploads one or more logo images in Settings and selects the active one. Accepted types PNG, JPEG, WebP; size limit 1 MB; SVG refused (scripts in SVG are a known risk); the image is stored in the instance's Drive folder with its hash, referenced from instance configuration, cached for offline display. Use in the app header; use as home-screen icon only if D8 says so, because a per-instance install icon needs a per-instance manifest served by the Worker.

| Absorbed by | New acceptance tests | Rework of WP0–WP4 |
|---|---|---|
| WP12 (PWA), small backend command in WP13 (instance configuration) | **AT-BR-S35**: upload valid PNG/JPEG/WebP, select, reload offline and still shown; SVG, oversize, wrong content behind a `.png` name refused front and back; switching the logo changes no ledger data | None |

### 3.6 CR-06 Tax-season document collection and one-step package

**Draft-05.** BR-TAX-3 reconciles slips with ledger income; BR-TAX-4 indexes returns, assessments, slips, receipts and evidence per taxpayer, year and jurisdiction; BR-TAX-5 adds tax tags on categories; BR-0.8 excludes filing. Document classes T4, T4A, T5, T3, T5008, RRSP and others already exist (9011). The folder convention files by tax year.

**New.** (a) Automatic filing during the year: each slip or receipt is classified to taxpayer, tax year and type as it arrives (contribution receipts for RRSP and similar, medical receipts, donation receipts). (b) A one-step export: a package per taxpayer and tax year containing an index (type, issuer, amount where extracted, original file name, hash), copies of the originals, and the list of expected but missing slips. Creating the package is not filing and not sending; the Owner shares it.

| BR sections that change | Absorbed by | New acceptance tests | Rework of WP0–WP4 |
|---|---|---|---|
| BR-TAX-4 (automatic classification on arrival); new BR-TAX-8 Tax package; BR-RPT §5.1 RP-17 gains the package index; BR-0.7 (the package holds unredacted originals and lives only in a restricted Drive folder, D9); §4.1 adds "Tax package export" | WP6 (tax) with the intake classification in WP4 remainder | **AT-BR-S36**: slips and receipts of two taxpayers over two years arrive in random order; each lands in the right taxpayer and year; the package for one taxpayer-year contains exactly its documents with matching hashes, lists one expected-but-missing slip, contains nothing of the other taxpayer; re-export is identical; a receipt with an unknown taxpayer is held for review, not guessed | None |

### 3.7 CR-07 Subscriptions, recurring bills and reminders

**Draft-05.** Nothing equivalent. RP-09 shows card due dates; a default category "Subscriptions" exists (9045); BR-IN-6 allows optional reminders but no mandatory daily AI task; notifications are a REVIEW item in §6.3; RP-19 is reserved for the deferred budget report.

**Proposed BR-RCR-1…3.**
- BR-RCR-1: AI proposes recurring series from posted history (same payee and account, regular interval, similar amount) and from invoices with a due date; the Owner confirms a series in the batch review. A series records payee, account, category, cadence, expected amount and tolerance, next date, status (active, paused, ended) and its source events.
- BR-RCR-2: an expected payment is a forecast, never a journal entry (same rule as expected investment proceeds); an actual charge is matched to its series; an amount outside tolerance or a missed charge is flagged.
- BR-RCR-3: reminders before renewals and due dates, lead time configurable per series, delivered through the channel chosen in D5.
- New report **RP-20 Recurring charges and upcoming bills** (RP-19 stays reserved for budget versus actual).

| Absorbed by | New acceptance tests | Rework of WP0–WP4 |
|---|---|---|
| New **WP15** (series, matching, RP-20), plus WP12 for the Home "Upcoming" list and, if chosen, the reminder channel | **AT-BR-S37**: twelve monthly charges and one annual renewal produce two proposed series; after confirmation the next dates are right across a month end and a Toronto DST change; a price increase beyond tolerance and a missed month are flagged; an ended series stops reminders; no expected payment creates a journal line; reminder fires once per due item on a simulated clock | None |

### 3.8 CR-SU Single user — decided 2026-12-16: keep what is built

**Owner decision (D2, 2026-12-16, given by voice and relayed through the Owner's main Claude chat).** The household member features that are already developed stay as they are: they are neither frozen nor removed. Reason given by the Owner: a full version was already developed and V2.1 is an update, so what is already built is not changed. Single user applies **going forward**: no new multi-user work is started.

**What this means for the baseline.** Q2 and Q4 item 5 are not reopened for built capabilities. Members, roles, invitations and per-account grants (0106, 0108, 9049, PWA menu item 1, in V1.0-R24) remain requirements and keep their regression tests. Holder, beneficial owner and taxpayer stay distinct persons in the data. AI connections and their consent (BR-MEM-4) and federation (BR-INST-2) are unaffected.

| BR sections | Change in V2.1 |
|---|---|
| BR-0.3 | Add: Balnexa is operated by one user, the Owner; the existing member capabilities are kept as built and are not extended |
| BR-MEM-1…6 | Unchanged for what exists. No new member features, member screens or member-specific workflows are added |
| BR-PWA-3, BR-PWA-4 | Existing member and grant screens stay. The V2.1 PWA work (CR-03, CR-05) is designed for the Owner; member-specific offline behaviour that is not yet built is not built (Claude's reading of "going forward"; D2a) |
| §8 S-14, AT-BR-S14 | Kept for the built server-side behaviour: granted read, refused other reads and writes, audit, revocation on the next request. Its member offline-cache variant waits on D2a |

| Absorbed by | Rework of WP0–WP4 |
|---|---|
| WP12 scope note; WP14 matrices record the decision | **None.** No built feature changes and no test is retired |

### 3.9 Summary of the impact on completed work

| WP | Effect |
|---|---|
| WP0 | Registry: add S31–S37 and FIELD; S14 stays. Correct the stale S02 note |
| WP1 | Field-rule alignment only |
| WP2, WP3, WP7, WP8 | None |
| WP4 part 1 | Amount-source flag on source facts; OCR receipt variant of S06 |
| Draft-05 text | About 25 requirement rows change or are added (§3.1–§3.8); §4.1 gains six entities; §5 gains RP-20; §8 gains seven scenarios and retires none |

No completed migration needs to be undone. All changes are additive or forward migrations.

---

## 4. Step 3 — Plan and decisions

### 4.1 Requirements amendment

Recommendation: issue **BR V2.1** as a revision of the single BR document, not a separate amendment and not "Draft-06". Draft-05 is the confirmed V2.0 baseline, and BR-GEN-1 says later material changes are versioned Owner decisions (V2.1, V2.2 …). One document keeps the reason SR-01 gave for V2.0: requirements in one place. V2.1 carries a change log listing CR-01…CR-07 and CR-SU with the rows changed, the clause crosswalk gains a V2.1 section, and ChatGPT reviews V2.1 independently before the Owner confirms it.

### 4.2 Revised work-package plan

| Order | Package | Change from the Draft-05 plan |
|---|---|---|
| 1 | V2.1 text, crosswalk, registry update, field rule table (draft for Owner review) | New, requirements only |
| 2 | WP4 remainder: S08 onboarding at scale with CR-01 (formats, unread files, OCR flag, S31, S32), INT-4, INT-9, S24 statement variants | CR-01 added |
| 3 | WP8 remainder, WP7 remainder | unchanged |
| 4 | WP6 tax with CR-06 (S36) and Tax Knowledge as Google Docs | CR-06, CR-04 added |
| 5 | WP9 reports RP-02…RP-18, stale reasons, R34 | report reading copies as Google Docs |
| 6 | WP15 recurring charges and RP-20 (S37) | new |
| 7 | WP10 federation, consent subsets, CN/HK modules | unchanged |
| 8 | WP5 read-only mail | unchanged |
| 9 | WP11 backup, with Google Doc export | CR-04 added |
| 10 | WP12 PWA: visual reference, field rules (FIELD), any-age text size, risky-action confirmation, logo (S35), Upcoming list; existing member screens kept, no new member work | CR-03, CR-05, CR-07 UI added |
| 11 | WP13 host, AI-ENTRY, skills, lifecycle, daily log (S33), document-format checks (S34) | CR-02, CR-04 added |
| 12 | WP14 matrices, release prep, rollback, NOT_TESTED register | V2.1 rows included |

Items 2, 3 and 7 can start before V2.1 is confirmed only where they do not depend on a CR; item 2's S08 part depends on CR-01 and should wait for V2.1 confirmation.

### 4.3 Decisions for the Owner

**Owner decisions recorded 2026-12-16** (given by voice and relayed through the Owner's main Claude chat): D2 at 04:08 UTC, keep the built member features (§3.8); all other items, D1, D2a and D3–D10, at 04:12 UTC: "都按建议吧" (all as recommended). The "Recommendation" column below is therefore the decision for each of those items. BR V2.1 is written from these decisions and goes to ChatGPT review and Owner confirmation before it replaces Draft-05 as the baseline.

| # | Decision | Recommendation |
|---|---|---|
| D1 | Confirm or correct the wording of CR-01…CR-07 and CR-SU in §2 (Claude drafted it from your items on 2026-12-15) | Confirm, with corrections if any |
| D2 | Single user versus Q2 and Q4 item 5 | **Decided 2026-12-16:** keep the built member features as they are; single user applies going forward (§3.8) |
| D2a | Draft-05 member behaviour that is not built yet (member offline cache, member query screens on the phone): build it as Draft-05 says, or drop it under single user going forward | Drop it; keep the built server-side checks and their tests |
| D3 | Amendment form: BR V2.1 revision of the one BR document, or a separate amendment file | BR V2.1 |
| D4 | OCR and image amounts: confirm per document (all amounts of one scanned statement or receipt in one step), or per amount | Per document, with uncertain readings highlighted |
| D5 | Reminder channel for CR-07: Home "Upcoming" list only; add web push notifications from the PWA; add Google Calendar events | Home list first; web push later as a separate small item if wanted |
| D6 | Daily log: one Google Doc per month with a "current status" section on top; written by AI sessions only, or also by unattended jobs (backup results) | One Doc per month; unattended jobs append one line each |
| D7 | Runtime-instructions file becomes a Google Doc checked by revision id and export hash; AI-ENTRY and skills stay Markdown | Yes |
| D8 | PWA look: approve one visual reference before WP12; logo in the app header only, or also as the home-screen icon | Approve a sample of three styles; header only |
| D9 | Tax package: unredacted originals plus index in a restricted Drive folder that you share yourself, or redacted copies | Unredacted originals (the accountant needs the slips as issued); Balnexa never sends the package |
| D10 | The Balnexa project's implementation thread is set to resume automatically around 2026-12-17 20:00 Toronto on WP4 remainder. Let it continue only with INT-4 and the S24 variants, and hold S08 until V2.1 is confirmed; or pause all implementation until V2.1 | Continue INT-4 and S24 only; hold S08 |

### 4.4 External facts to verify when used

| Fact | Why |
|---|---|
| Whether the ChatGPT and Claude Google Drive connectors can edit (append to) a Google Doc, and whether either can edit `.md` in Drive | CR-02, CR-04 depend on it; a provider qualification case |
| Which file types each AI host can read from Drive and mail attachments (Word, HEIC, HTML) | CR-01 format matrix |
| Web push support for installed PWAs on iOS and Android | D5 |
| Google Docs export formats and revision ids through the Drive API | CR-04 version identity, BR-BKP-3 |

Each is checked against the provider's current documentation and recorded with URL and date when the design uses it.
