<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# CR-10: daily Bank of Canada reference rates (9090)

BR V2.2 BR-ACC-7 (CR-10), §8 S-38, AT-BR-S38. The Owner confirmed CR-10 on 2026-12-21 at 01:07 UTC.
Status: **Implemented, Builder-tested** on branch `v2/fx-boc-daily` (draft PR #99), including a live run against the
Bank of Canada into a local synthetic database (see "Live qualification"). Not independently verified, not deployed.

Revision 2 (2026-12-21) answers the independent review of PR #99 (findings 1 to 12; see "Review findings and answers").
Revision 3 (2026-12-21) answers the re-review at `92ac081` (N1 to N7) and implements the Owner's decision on N6
(reference rates only from the Bank of Canada, 14:03 UTC; BR §12.2).
Revision 4 (2026-12-21) answers the third review at `be76039` (N8 to N11, findings 5 and 7; see "Third review").
Revision 5 (2026-12-21) answers the fourth review at `5bc6ae9` (N12 to N15; see "Fourth review").

## What changes for the Owner

- The reporting (primary) currency only chooses the currency a report shows converted figures in. Every figure converts at
  the rate of its own date: a balance or valuation at the report's as-of date, a transaction at its transaction date.
- Balnexa downloads the Bank of Canada daily rates by itself, once each business day after publication, for every
  currency Balnexa knows that the Bank publishes (whether held, a reporting currency, or neither, so a report in any of
  them converts without being saved first), back to seven days before the first movement in the ledger (never before 2017-01-03, the first date of the series). No key, no cost, no new
  service.
- A settlement rate from a source document still wins for its own date, and an Owner override still wins for its own
  pair and date. Weekends and days without publication use the latest earlier rate, shown with its date; after 7 days it
  is STALE; with no rate at all it is MISSING (never guessed).
- Pairs without CAD (for example EUR to USD) are always derived through CAD and labelled "cross via CAD".
- Reference rates come only from the Bank of Canada download (Owner decision B, 2026-12-21). The Owner can no longer type a
  reference rate: `record_fx_quote` refuses REFERENCE and STALE with `FX_REFERENCE_BANK_ONLY`; the Owner's own rate is an
  override for its pair and date. Reference quotes typed before this release stay stored (append-only) but are never
  read. A currency the Bank does not publish stays MISSING unless overridden. Only a quote the download recorded counts
  as the Bank's: a quote typed before this release with the Bank's source name, or a restored row that breaks the
  download rule, is never read or used by the download (third review N8, N9).
- A failed or malformed download records nothing and is retried on the next run; the third failure in a row raises one
  Owner notice (`FX_FEED_FAILED`). A currency the Bank does not publish is named once (`FX_FEED_UNSUPPORTED:<code>`), and
  history the Bank cannot give is named once (`FX_FEED_HISTORY_UNAVAILABLE`). A series more than two business days behind
  raises `FX_FEED_BEHIND`; a publication date on which the Bank gave no rate for one series raises `FX_FEED_SERIES_GAP`.
  Posting is never blocked by the feed.

## Bank of Canada facts used (checked live 2026-12-21; BR §9.1)

- Valet API base `https://www.bankofcanada.ca/valet/`; group `FX_RATES_DAILY` lists 27 series `FX<ccy>CAD` = CAD per 1 unit
  of the foreign currency ("Canadian dollars per <name>" in `seriesDetail.<series>.unit`). RUB and SAR end 2026-04-30, VND
  ends 2019-12-31 (not seeded); PLN starts 2026-05-01; MYR and THB have no values 2020-01-02..2026-04-30.
- Values are strings with 4 decimals (JPY: 5 or 6); a date without publication (weekend, holiday) is absent; a series
  without a value on a published date is absent from that date. Terms: `https://www.bankofcanada.ca/terms/`.
- Request: `GET .../valet/observations/<series,...>/json?start_date=YYYY-MM-DD&end_date=YYYY-MM-DD`. The answer's top-level
  keys are exactly `terms`, `seriesDetail`, `observations`; any other key, an observation key that is not `d` or a
  requested series, or a value object with a key other than `v` refuses the whole answer.
- `fx_feed_series` is seeded only for a series whose currency Balnexa knows (`bnx.currency`). At 9090 that is nine: AUD,
  CHF, CNY, EUR, GBP, HKD, JPY, SGD, USD. A later migration that adds a currency adds its series row in the same step (the
  PLN start date and the MYR/THB gap are already in the seed rule and in the oracle for that).

## Design

### Database (migration 9090, expand-only)

| Object | Purpose |
|---|---|
| `bnx.fx_feed_series` (class M, seeded, append-only) | Series per known currency, first date the Bank publishes it, the Bank's known gap |
| `bnx.fx_feed_claim` (class F, append-only) | One row per request handed to the Worker: claim id, 10-minute expiry, the database clock at the claim (column `clock`), reason, exact request |
| `bnx.fx_feed_run` (class F, append-only) | One row per download attempt: its claim (unique), outcome RECORDED / NO_NEW_DATA / FAILED, reason, counts, recorded version |
| `bnx.fx_feed_coverage` (class F, append-only) | Per successful run and series: window covered and the publication dates without a rate for that series |
| `bnx.fx_feed_expected_date(now)` | Newest weekday whose rates should be out: today from 17:00 America/Toronto, else the weekday before |
| `bnx.fx_feed_covered()` | Per series, the contiguous covered window (islands of coverage windows; a hole breaks it) |
| `bnx.fx_feed_plan(now)` | Per active series (every known currency the Bank publishes) and per currency in use without one (unsupported): the date needed from, the contiguous window covered |
| `bnx.wrk_fx_feed_due(p)` (bnx_worker) | Takes a transaction advisory lock, then FORWARD (all series behind the expected date, one window, with USD) or BACKFILL (the oldest need and every series whose coverage starts on the same date, with USD, at most 366 days), records the claim; IN_PROGRESS while a claim is open, DAILY_LIMIT at 30 claims in 24 hours |
| `bnx.wrk_record_fx_feed(p)` (bnx_worker) | Accepts only the exact claimed request, once, strictly before expiry, within 10 minutes of the claim by the database clock, and only for the newest claim; validates the raw answer; records REFERENCE quotes `X -> CAD` (source `BoC Valet`, `evidence_ref {fx_feed_run, series}`), all or nothing, one ledger version |
| `bnx.fx_bank_quote(q)` | The one Bank-provenance rule: no recorder, source `BoC Valet`, REFERENCE, `<currency> -> CAD` under its own series, naming a RECORDED run of its own version whose request held its series and date (a run id that is not a UUID never matches). Used by the insert trigger, the provenance check, the reference reader, the publication calendar, the plausibility check, the skip-or-revision check, per-series coverage (third review N8, N9) and the reference basis's holiday marker (fourth review N14) |
| `bnx.fx_reference_pair`, `bnx.fx_reference_cross`, `bnx.fx_reference_step` | Newest Bank quote (by `fx_bank_quote`, read newest first and lazily) of a CAD pair in either orientation; cross through CAD; the reference step of a read (a pair without CAD reads only the cross) |
| `bnx.cmd_record_fx_quote` (replaced) | Refuses REFERENCE and STALE with `FX_REFERENCE_BANK_ONLY`; other qualities unchanged |
| `bnx.fx_feed_provenance_problems()` (definer, not granted to the app) | The stored quotes that break the rule (for a restore): a member quote naming a run, or a quote without a recorder that is not the Bank's by `fx_bank_quote`. The Executor's restore and restore drill run it after loading (`restore.post_checks`) and fail with `FX_PROVENANCE` on any row (third review N9) |
| `bnx.fx_rate_at` (9012), `bnx.fx_basis_at` (9067, reference basis) | The reference step (marked `-- 9090`). On the reference basis of `fx_basis_at` a holiday marker (MISSING) of a date is cancelled only by a newer Bank quote of that date (`fx_bank_quote`), never by a typed or restored one (fourth review N14); override, settlement and tax handling unchanged |
| `bnx.snapshot_status_reasons` (9075) | FX_CHANGED only for a quote or override dated on or before the saved report's own date: the as-of date of its stored result (the date the report normalised: a point report's as-of date, a period report's end, a tax report's year end), else of its saved filters (R-BAL). A report with neither (saved before 9075) is changed by any later quote or override (fourth review N13) |
| `bnx.cmd_create_report_snapshot` (9076) | The saved filters keep the report's own date as `as_of`; a raw `as_of` parameter (ignored by a period or tax report, or null) no longer replaces it. The parameters as given stay in `report_snapshot_result` (fourth review N13) |
| `bnx.fx_quote` | `recorded_by` null only for a download quote; trigger `FX_FEED_RUN_REFERENCE` requires a RECORDED run of the same version whose request held the series and whose window holds the quote's date, and refuses any member quote that names a run |
| `bnx.oplog_line` | Source kind FX_FEED: one operating-log line per download run |

### Rate lookup order (`fx_rate_at`, and the reference basis of `fx_basis_at`)

1. OVERRIDE: an Owner override of this pair on this date (either orientation). An override applies to its own pair only;
   a cross never reads an override.
2. EVIDENCED_SETTLEMENT: a settlement rate of this date from a source document.
3. Reference step: for a pair with CAD, the newest Bank quote of the pair on or before the date, in either orientation
   (on one date the later recorded wins, then the direct orientation, so both orientations read the same quote); for a
   pair without CAD, only the cross via CAD of the two Bank quotes. A quote typed by a member is never a reference. Rate date = the quote's date or the older leg's date; STALE
   when that is more than 7 days before the date or a leg is STALE. Cross rate = (base->CAD) / (quote->CAD), 10 decimals,
   HALF_EVEN.
4. MISSING.

Settlement and tax bases of `fx_basis_at` keep their same-date rules. On every basis a holiday marker (a MISSING quote
recorded for the exact date) is never filled from another day; on the reference basis only a Bank quote of that date
recorded after the marker cancels it (fourth review N14).

### Coverage, publication calendar and outage

- Coverage is per series. A run covers each requested series to the end of its window, except that within 24 hours of the
  expected date's publication time a series without a rate for the expected date covers only to the day before (a late
  series is fetched again on a later tick).
- USD is in every request; a date with at least one rate of any series is a publication date. A
  series owes a rate for every publication date of the run's calendar (below) in its window up to the confirmed date, from
  its first date and outside its known gap, unless the answer or the Bank's stored quotes (`fx_bank_quote`) have it (third
  review N10: a date already known from a stored Bank rate is owed even when the retry's answer is empty). An owed date that
  is not recent (below) is a gap of that series (`FX_FEED_SERIES_GAP`), and reads carry the previous rate.
- The publication calendar of a run is its own publication dates together with every date with a Bank rate of any series
  already recorded from 14 days before to 14 days after its window (review N1; fourth review N12: a day when only USD was
  late is still a publication day, so a later answer that leaves it out cannot move USD past it). Weekdays without publication are counted from the last
  publication before the window (or the window's start) to the first publication after it (or the window's end), so an
  outage seen by short daily requests is counted across them.
- A run covers to its end only when that end is a publication date, a later publication is known, or the expected date is
  still within its grace day (then the day before it); otherwise it covers only to its last publication date in the
  window, and the days after are fetched again. A series that owes a date fewer than two weekdays before the expected date
  covers only to the day before that date (a late series, fetched again); older owed dates are gaps.
- Four weekdays in a row without any rate refuse the run (`PUBLICATION_GAP`): the live data from 2019-12-13 to 2026-12-18
  never has more than two weekday closures in a row, so four means the answer is truncated, not that the Bank was closed.
- A currency used only to report (the household's reporting currency or a saved report's) gets the same history as one
  held, from seven days before the earliest journal of any currency.

### Refusals

A FAILED run records no quote and gives one reason: FETCH_FAILED, TIMEOUT, BODY_TOO_LARGE (Worker stream over 2,000,000 bytes,
or a body over 2,000,000 bytes in the database), HTTP_STATUS (anything but 200, redirects included), NOT_JSON,
NO_OBSERVATIONS, RESPONSE_UNEXPECTED (top-level or observation keys), SERIES_UNEXPECTED (seriesDetail not exactly the
requested series, or a unit not "Canadian dollars per ..."), DATE_INVALID, DATE_OUTSIDE_REQUEST, DATE_DUPLICATE,
VALUE_INVALID (not a string of up to 8 integer and 10 decimal digits above zero), VALUE_IMPLAUSIBLE (below half or above
twice the previous rate of the request or the newest Bank quote within 31 days), PUBLICATION_GAP.

The third FAILED run in a row raises `FX_FEED_FAILED` once per streak. A streak ends only at a run that made progress: one
that recorded rates, or one that brought every requested series to its expected date. An answer with nothing new that left
coverage behind (a holiday, an outage, a late series) does not end it (third review, finding 5): three transport failures
with only such answers between them still alert. A well-formed answer that makes no progress for long is caught by
PUBLICATION_GAP and FX_FEED_BEHIND instead.

A request that is not exactly the claim's, a claim used before, at or after its expiry, more than 10 minutes old by the
database clock, superseded by a newer claim, unknown input keys or a malformed request is refused with VALIDATION_FAILED
`REQUEST_INVALID` and records nothing: that is a Worker defect, not the Bank's. A new claim is handed out only after the
open one has expired (IN_PROGRESS until then).

A quote typed with quality REFERENCE or STALE is refused with `FX_REFERENCE_BANK_ONLY` (Owner decision B). A quote that
names a run without being that run's own Bank quote is refused with `FX_FEED_RUN_REFERENCE`.

An unchanged rate the Bank's stored quote already has is not recorded again (a rerun is NO_NEW_DATA); a changed one is
recorded as a revision and counted. A quote that is not the Bank's by `fx_bank_quote` (a typed quote with the Bank's source
name, a restored row without a valid run) is never compared: the Bank's rate of that date is recorded as new.

### Worker (`apps/worker/src/dispatch.js`)

`fxFeedTick` runs on the backstop tick (every three hours, `isBackstopTick`) and only when `BNX_FX_FEED = "on"`
(`wrangler.template.toml` sets it; test environments leave it unset). It asks `wrk_fx_feed_due`, makes at most one GET
(no redirects, 15 s timeout), reads the body through `readLimited` (streams and counts bytes, cancels the body at
2,000,000 bytes; a non-200 body is cancelled unread), and passes the status, the body text and the claim id, unparsed, to
`wrk_record_fx_feed`. With the backstop every three hours UTC, the day's rates arrive at most about three hours after
17:00 Toronto. On a database older than 9090 the feed call fails alone and every other Worker job of the tick still runs.

### Deployment order

The Worker of V2.0-R02 accepts schema 9088 to 9089 only, so it refuses a 9090 database. The Worker of this change accepts
9089 to 9090 (`apps/worker/src/release.js`). Order: (1) deploy the new Worker on the 9089 database with `BNX_FX_FEED = "on"`
(the feed call fails alone until 9090); (2) apply 9090; (3) the next backstop tick downloads. UT-FXFEED-01 checks step (1)
against a database double; `tools/fx_feed_live/transition.py` checks the whole order on a real database (review finding 9):
a synthetic household on the committed chain up to 9089, one whole Worker tick (the real `dispatch`, `BNX_FX_FEED = "on"`,
a backstop tick) in which the queue scan, watch, recurring and backup jobs run and only the feed fails ("function
bnx.wrk_fx_feed_due(jsonb) does not exist") with nothing changed; the migrator then applies exactly 9090; the same tick
records a download from the live Bank and the feed reaches UP_TO_DATE (2 runs, 2,205 quotes); journals, F1 and RP-01 are
unchanged apart from the ledger version and the audit chain verifies. PASS on PG16 C, PG17 C and PG17 ICU, 2026-12-21
(`EVIDENCE/fx_feed_live/2026-12-21_transition_9089_9090_{pg16,pg17,pg17icu}.json`). Going back from 9090 to 9089 is not
possible (forward-only migrations; the Owner chose no rollback plan).

## Decisions made in this change (for the Owner's information)

1. The Worker backstop tick runs the download, not the Executor: production has no Executor scheduler and the Worker cron
   already exists (no new service, no cost).
2. Rates are stored once per currency against CAD; other pairs are derived when read, so nothing goes out of step.
3. A later-dated rate never marks a saved converted report stale (otherwise every saved report would go stale daily).
   A saved report is judged by its own date: the as-of date of its stored result (the date the report used: a point
   report's as-of date, a period report's end, a tax report's year end); from 9090 its filters store that date too (the
   9075/9076 save path let a raw `as_of` parameter replace it: fourth review N13). R-BAL stores its as-of date in its
   filters. A report with neither (saved before 9075) has no known valuation horizon, so any later quote or override
   marks it FX_CHANGED (BR-RPT-4 prefers over-marking; third review, finding 7).
4. Holidays are not configured: the Bank's publication dates (a date with any rate) are the calendar.
5. The Valet answer is parsed in the database, all or nothing, with strict keys; anything else records nothing.
6. Transaction-time conversion uses the same rate reader (`fx_rate_at` at the transaction date), so the existing
   conversions that read a rate at a transaction date (tax cost pools 9070, tax income slips 9072) pick the feed up
   unchanged; no report was added.
7. History is fetched from seven days before the first journal of any currency, a superset of BR-ACC-7's "the earliest
   movement in that currency", so a reporting currency converts the whole history.
8. Owner decision B (2026-12-21, review N6): reference rates only from the Bank; BR-ACC-7 and §12.2 updated.
9. Every currency Balnexa knows that the Bank publishes is downloaded, not only the currencies in use (review N5): a
   report in an unsaved reporting currency converts at once. At 9090 that is nine series, about 2,250 values a year.
10. The test seam `Household.bank_rate` (tests/py/fixture.py) records a Bank rate the way a download does (claim, RECORDED
   run, quote naming it, one version) for suites that need a reference rate but do not test the feed; it is test code
   only (used by AT-FX-01, AT-INVL-01, core12 and the BR leaves S05, S15 and S25). S05, S15 and S25
   fixtures now name the source `BoC Valet`; AT-INVL-01 now takes Bank USD->CAD rates and expects their inverses to 10
   decimals, HALF_EVEN.

## Tests

- AT-BR-S38 `feed` (tests/py/br_cases_cr10.py; fixture tests/fixtures/br/S38_fx_feed.json; oracle br_oracle 1.29
  `fx_feed()`, rewritten from this note): 77 steps over 2026-02-11..03-04 with ten currencies (the nine Bank series and an
  unsupported ISK): first run, backfill, reporting-only and saved-report currencies, every known Bank currency fetched
  without being used (N5), two concurrent ticks, a tick during an open claim, 22 failure steps one per reason and variant
  (an unrequested series is now NOK), recovery, a late series fetched again together with a revised rate on Saturday,
  a retry for the late series that gets an empty answer (it still owes Friday, known from the stored USD rate: N10),
  saved reports before and after the revision (two saved before as-of dates were stored: both changed, finding 7), an
  Owner override, the Owner's typed reference quotes refused (B), typed reference quotes stored before this release (never
  read), typed ones stored before this release under the Bank's source name (one equal to the Bank's rate, one that would
  fail the plausibility check, one that would count as a revision: N8), three rows restored without a valid download
  (a real run of other dates and version, a run id that is not a UUID, an unknown run; one on a Saturday that would
  supersede Friday's rate: N9), a day without publication, a series gap, a rolling outage seen by four daily requests
  from Wednesday to Monday with a timeout on the Friday evening and then three failing ticks, the second of which is the
  third failure in a row and alerts (N1, finding 5), and the recovery after it; a period report (RP-11, as_of before its
  date_to) saved through the snapshot command during the outage and a copy stored as the 9075/9076 path stored it, both
  STALE after the recovery (N13); holiday markers that a typed and a restored quote do not cancel and a Bank quote does
  (N14); USD late on a Friday while the other series publish, then answers that leave that Friday out: USD stays behind,
  then names it a gap (N12).
  Also 8 refused requests, 9 expected-date cases (EST and EDT), 21 rate reads, 3 reference-basis reads, RP-13 positions in CAD, USD and JPY
  (0 minor units). The fixture's `literal` block holds values worked by hand with exact fractions (for example the
  cross on 2026-02-13 with the revised USD rate: 1.4754 / 1.3683 = 1.0782723087); 57 literals; the oracle self-check
  compares itself with them.
- Negatives in `feed` (43, each must give its stated refusal; they run after the scenario's last step, a week later than in
  revision 4, with the same dates relative to it): replay of a used claim, no claim, unknown key, a non-text
  series, a request other than the claim's, an expired claim, a record at the exact expiry, a claim more than 10 minutes
  old by the database clock, a claim superseded by a newer one, with a control at expiry minus one second (N2); IN_PROGRESS
  up to the expiry and FORWARD at it; a control claim that records NO_NEW_DATA; quote inserts refused by
  `FX_FEED_RUN_REFERENCE` (no run, a failed run, a series not asked, another series, a date before and after the run's
  window, another version, an Owner settlement naming the run) with an in-window control (N3); the provenance check
  naming exactly the three rows the scenario restored, the Executor's `restore.post_checks` counting them and failing the
  restore with `FX_PROVENANCE` (with a control that passes when none is left: N9), then naming a member quote and a run
  quote out of its window after a further restore-mode insert, rates unchanged, and not granted to the app role (N3);
  append-only on the four feed tables; DAILY_LIMIT; one operating-log line per run; every quote a download recorded is
  the Bank's by the rule; nothing recorded and no ledger version used by a failure.
- AT-BR-S38 `mutation`: 24 single-rule mutants of the 9090 functions (pg_get_functiondef text changes), each in a fresh
  world; all 24 are killed (the leaf reports how many oracle leaves differ for each): a typed reference quote read, a
  restored quote without a valid download read (N9), a typed quote with the Bank's source name taken as already recorded
  and used for plausibility (N8), a restored quote counted in the publication calendar (N9), a series owing only the
  answer's dates and a stored Bank rate not counting for its series (N10), an answer with nothing new ending a failure
  streak (finding 5), a typed reference accepted (B); a recent missing date a gap at once, a date without any rate published (finding 1); days after
  the last publication covered, the expected date published within its grace day not covered (N1); an unrequested
  series ignored (finding 4); only the currencies in use fetched (N5); no history before the expected date (finding 2);
  two ticks may both claim (finding 5); no plausibility check (finding 8); any later rate changes a saved report and a
  report without an as-of date cut at its creation date (finding 7); a calendar of the Bank's USD dates only (N12); a
  saved report judged by its filters' as-of date, and a raw `as_of` parameter replacing the report's own date on save
  (N13); any newer reference quote cancelling a holiday marker (N14). N2 and N3 are refusals, asserted directly by the negatives
  above. The count from the last publication before the window (prevpub) has no mutant of its own: since coverage now
  stops at the last publication, counting from the window's start gives the same result.
- AT-BR-S38 `worker`: node case UT-FXFEED-01 (tests/blackbox/unit.test.mjs): claim id passed through, streamed byte limit
  (chunked over-limit stops and cancels, exactly 2,000,000 bytes passes, multibyte over the limit, a character split
  across chunks), a 503 body never read, and a database double without the feed functions (as on 9089) where the feed
  fails alone and the other jobs run.
- Regression: full runs at `a30842e` on PG16 C, PG17 C and PG17 ICU (EVIDENCE/regression/2026-12-21_a30842e_*):
  695 and 373 pass; 2 tests failed on every server, both stale test lists (AT-INV-01 helper list, AT-BR-LIFE
  br_gate registry without the S38 mutation variant). Fixed in the next commit; AT-INV-01, AT-BR-LIFE and AT-BR-S38
  rerun on all three servers: PASS.
- Combined regression after PR #98 was merged into main (`f48bd2d`, EVIDENCE/regression/2026-12-21_f48bd2d_*):
  PG16 C + PG17 C 709 pass, 0 fail; PG17 ICU en-US 380 pass, 0 fail; BR acceptance 56/56 leaves on each server.
- Revision 3 (`b5eb079`, EVIDENCE/regression/2026-12-21_b5eb079_*): PG16 C + PG17 C 709 pass, 0 fail; PG17 ICU en-US
  380 pass, 0 fail; BR acceptance 56/56 leaves (112 variants) on each server; blackbox 52/0, PWA 33/0, dispatch
  simulation PASS. CI on `63bd31d` had found AT-INVL-01 still typing a reference rate; `b5eb079` fixed it and its CI
  (db-tests on PG16 C, PG17 C, PG17 ICU en-US, executor image, secret scan) is green.
- Revision 4 (`17d9862`, EVIDENCE/regression/2026-12-21_17d9862_*): PG16 C + PG17 C 709 pass, 0 fail; PG17 ICU en-US
  380 pass, 0 fail; BR acceptance 56/56 leaves on each server; blackbox 52/0, PWA 33/0, dispatch simulation PASS.
  CI on `17d9862` (db-tests on PG16 C, PG17 C, PG17 ICU en-US, executor image, secret scan) is green.
- Revision 5 (`d9cd736`, EVIDENCE/regression/2026-12-21_d9cd736_*): PG16 C + PG17 C 709 pass, 0 fail; PG17 ICU en-US
  380 pass, 0 fail; BR acceptance 56/56 leaves (112 variants) on each server; blackbox 52/0, PWA 33/0, dispatch
  simulation PASS. CI on `d9cd736` (db-tests on PG16 C, PG17 C, PG17 ICU en-US, executor image, secret scan) is green.

## Live qualification (review finding 11, re-review N4)

`tools/fx_feed_live/check.py` builds a synthetic household (test harness, no household data) holding CAD and USD with one
synthetic opening on 2019-12-20, and runs the real `fxFeedTick` (through `tools/fx_feed_live/tick.mjs`) against the live
Valet API until nothing is due. The tool states its own expectations, independent of the database: the nine intended
series (every known currency the Bank publishes, GBP included), the expected date (computed from America/Toronto), the
window from seven days before the opening, and the weekdays in it. It then fetches the Bank's CSV of the same series and
window (an independent format and parser) and compares value for value: every CSV value recorded and equal, nothing
recorded outside the window, and each series' coverage exactly from the window's start to the last publication. The
last tick must be UP_TO_DATE with no failure. Phase 2 moves the opening to 2019-06-03; the backfill must reach 2019-05-27,
revise nothing, leave every known value unchanged, and the whole window is compared again. Evidence:
`EVIDENCE/fx_feed_live/2026-12-21_live_run_{pg16,pg17,pg17icu}.json`.

Result 2026-12-21 14:27 UTC, rerun with the same figures on the revision 5 migration at 21:57 UTC (PASS on PG16 C, PG17 C,
PG17 ICU, schema 9090, expected date 2026-12-18; the transition check of "Deployment order" was rerun too and PASSES):

- The group list matches the intended and seeded series: none missing, none extra; 18 listed series have a currency
  Balnexa does not know.
- 8 download runs, then UP_TO_DATE: 15,732 quotes (1,748 dates x 9 series, 2019-12-13..2026-12-18). The CSV has 15,732
  values in the same window: 0 differ, 0 missing, 0 outside the window, coverage as expected for all nine series. No
  gap, no notice. 83 weekdays without publication (holidays), never more than two in a row.
- Phase 2: one more run records 1,251 quotes (139 dates x 9, 2019-05-27..2019-12-12), then UP_TO_DATE. 16,983 quotes
  equal the CSV, 0 revised, every earlier value unchanged.
- The Bank served the JSON compressed (`content-length` is the compressed size); the Worker's limit counts the decoded
  bytes.

## Performance (fourth review N15, non-blocking)

`tools/fx_feed_live/perf.py` builds the same synthetic household as the live check (CAD and USD, opening 2019-06-03),
runs the real `fxFeedTick` against the live Valet API until UP_TO_DATE, then times the reads. Builder measurement, one
run on PG16 C in the cloud container (2026-12-21 21:41 UTC, schema 9090 revision 5), not a benchmark. Evidence:
`EVIDENCE/fx_feed_live/2026-12-21_perf_pg16.json`.

- Backfill: 9 download runs, 16,983 Bank quotes (2019-05-27..2026-12-18). Each run took 0.8 to 2.0 s (the first, 6.3 s,
  includes the first connection to the Bank); the largest answer was about 178 KB.
- Reads: 2,000 `fx_rate_at` calls over 7 pairs (direct, inverse and crosses) on random dates of the history: 0.96 ms
  per read. Then 500 invalid REFERENCE rows were restored (restore mode, no valid run, rate x 1.01), each the newest row
  of its pair and date on the most recent dates, so a reader there must pass over them: random dates 0.93 ms, dates in
  the last 60 days 1.75 ms per read. Every read returned a rate; that the invalid rows are never used is asserted by
  AT-BR-S38 (review N9 mutant), not by this timing run.
- The provenance rule `fx_bank_quote` over all 16,983 quotes: 0.19 s.
- EXPLAIN (ANALYZE, BUFFERS), calendar query of one run (31-day window): index scan on `fx_quote_pair`, 345 rows read,
  138 removed by the rule, 23 dates, 4.5 ms, 938 shared buffers hit.
- EXPLAIN (ANALYZE, BUFFERS), reference reader for USD/CAD on 2026-12-18: bitmap scans of both orientations on
  `fx_quote_pair`, 1,970 rows, top-N sort, first 20 rows, 1.0 ms, 439 shared buffers hit.

Observation, no change made: the reader sorts the pair's whole history up to the date (1,970 rows after seven years),
so its cost grows by about 260 rows a year. At this size it stays near 1 ms. If it ever matters, an index on
(base, quote, as_of desc, recorded_version desc) would let it stop after the first rows.

## Not tested

- The real Cloudflare runtime and scheduler (cron) and the hosted test instance (the Worker code runs under Node here): the go-live rehearsal runs there in another thread;
  this change does not touch it.
- An answer from the Bank that is wrong in a way the live data did not show: covered only by the fixture's synthetic
  failures and the mutation leaf.

## Review findings and answers (PR #99, 2026-12-21)

| # | Finding | Answer |
|---|---|---|
| 1 | Coverage by date, not per series; date-only success | Per-series coverage table and contiguous windows; gaps per series; mutants "coverage by date", "a date without any rate counts as published" killed |
| 2 | Reporting-only currencies get no history | Plan includes household and saved-report reporting currencies, history from the earliest journal |
| 3 | Newest reference across orientations | `fx_reference_pair`, tie-break later recorded then direct; mutant killed |
| 4 | Append-only series, run reference, nested keys, unknown series | Series table append-only; `FX_FEED_RUN_REFERENCE` trigger; strict keys; SERIES_UNEXPECTED |
| 5 | Concurrency, holidays, outage | Advisory lock and claims; USD calendar; PUBLICATION_GAP |
| 6 | Streaming byte limit | `readLimited` in the Worker |
| 7 | FX_CHANGED with null as-of | Revision 4: any later rate marks a report without an as-of date (see the third review below) |
| 8 | Golden values, adversarial fixtures, mutation tests | Hand-worked literals, 22 failure steps, mutation leaf |
| 9 | Deployment order | New Worker first (accepts 9089 to 9090), feed fails alone until 9090 |
| 10 | CI failure on 7c2a8dd (AT-BR-LIFE `upgrade_tool`) | Not reproduced locally or in CI on 79f1233 (green); the test now names a refused rerun by its code, so a recurrence shows its cause. Root cause unknown |
| 11 | Live qualification | Done in this environment, see above |
| 12 | Manifest unsigned, release string | `release/manifest.json` regenerated, unsigned; the release string changes at release preparation together with PR #98 (see "Operator actions"), then the Owner signs |

### Re-review at `92ac081` (2026-12-21) and answers (revision 3)

| # | Finding | Answer |
|---|---|---|
| N1 | Outage across short consecutive requests advances silently | Publication calendar of a run includes the recorded Bank USD dates 14 days around its window; weekdays without publication counted from the last publication before the window; coverage stops at the last publication unless a later one is known; S38 steps Wednesday..Monday "nothing published" then three failing ticks with the alert; mutants "days after the last publication covered" and "expected date within grace not covered" killed |
| N2 | Claim clock, boundary and stale claims | Claim stores the database clock; a record at or after expiry, more than 10 minutes after the claim by the database clock, or for a superseded claim is refused; a new claim only after expiry; negatives at expiry, expiry minus 1 s (control), 11 minutes, superseded, IN_PROGRESS up to the expiry |
| N3 | A quote's date must lie in its run's window; restored rows | Trigger checks the date in the run's window and refuses a member quote naming a run; `fx_feed_provenance_problems()` re-checks stored rows after a restore; negatives for every refusal, an in-window control and a restore-mode insert |
| N4 | Live check: independent series and window, GBP values, terminal state | `check.py` states series, expected date and window itself; compares all nine series value for value with the CSV, checks coverage per series, requires UP_TO_DATE; phase 2 backfill compared in full; PASS on three servers |
| N5 | An unsaved ad hoc report currency is not in the plan | Every known Bank currency is fetched (nine series); mutant "only the currencies in use" killed |
| N6 | Source policy | Owner decision B: Bank-only reference rates; typed REFERENCE/STALE refused (`FX_REFERENCE_BANK_ONLY`); the cross only for pairs without CAD; BR §12.2 |
| N7 | Cancellation tests | UT-FXFEED-01 asserts the body is cancelled for a declared oversize body and for every non-200 answer, and the record time is the time of recording |

Original findings still partial after the first answer:

| # | Now |
|---|---|
| 1 | N1 above |
| 2 | N5 above (history from seven days before the first journal for every series) |
| 4 | N3 above (date, member and restore checks) |
| 5 | N1 and N2 above; the Worker records with the time of recording |
| 7 | Cutoff is the saved report's as-of date, else its creation date (UTC); S38 adds a report saved before a revised rate (CURRENT) and one as of the revised date (STALE). Limitation kept: for a saved report without an as-of date the creation date is a fallback, not proof of its valuation horizon |
| 8 | 13 mutants including N1, N5 and B; the oracle (1.27) counts the outage across requests as the SQL does, and the N1 steps use daily requests, not one wide window |
| 9 | Real 9089 to 9090 transition with the real Worker tick, see "Deployment order" |
| 10 | Unchanged: root cause of the 7c2a8dd CI failure unknown; HEAD CI of this revision is the evidence |
| 11 | N4 above |
| 12 | Unchanged: release identity and signature at release preparation |

### Third review at `be76039` (2026-12-21) and answers (revision 4)

| # | Finding | Answer |
|---|---|---|
| N8 | Typed quotes with the Bank's source name reach the download's plausibility and skip-or-revision checks | One rule, `bnx.fx_bank_quote(q)`, for the trigger, the provenance check, the reader, the calendar, plausibility, skip-or-revision and coverage. S38 stores three typed quotes named `BoC Valet` (equal to the Bank's, one that would fail plausibility, one that would count as a revision): the download after the outage records all 53 Bank rates with no revision. Two mutants killed |
| N9 | A restored row without a valid run can become the reference rate; no restore gate | The reader and the download use only `fx_bank_quote` quotes; the Executor's restore (`bkp.restore_into`, `POST_CHECK: fx_provenance`) and restore drill (`FX_PROVENANCE`) fail when `fx_feed_provenance_problems()` names any row (`restore.post_checks`, `restore.post_check_failure`; a schema before 9090 has nothing to count). S38 restores three invalid rows, one on a Saturday that would supersede Friday's USD rate: the read stays 1.3710 of Friday, the check names the three rows, the post-check fails the restore. Two mutants killed |
| N10 | A series missing on a publication date already known from a stored USD rate is covered silently when the retry's answer is empty | A series owes every publication date of the run's calendar (answer and stored Bank USD dates) in its window up to the confirmed date, unless the answer or a stored Bank quote has its rate; the recent-date and gap rules apply to the owed dates. S38 "retry friday": empty answer, JPY stays at 2026-02-12, USD at 2026-02-13 (literals). Two mutants killed |
| N11 | Worked example used the unrevised rates | Corrected: 1.4754 / 1.3683 = 1.0782723087 |
| 5 | A NO_NEW_DATA answer ends a failure streak | A streak now ends only at a run that recorded rates or brought every series to its expected date. S38 adds a timeout on the Friday evening of the outage: the empty answers between do not end the streak, and the second PUBLICATION_GAP failure is the third in a row and alerts (literals). Mutant killed |
| 7 | Creation-date fallback is not proof of the valuation horizon | Conservative: a report without an as-of date is changed by any later quote or override. Every report saved since 9075/9076 stores its as-of date (decision 3), so only reports saved before then are affected. Both such reports in S38 are STALE after the revision (literals); mutant "cut at the creation date" killed |
| 8 | Oracle and literals did not detect N8 to N10 | Oracle 1.28 models the provenance rule, the owed dates and the streak; 10 new hand-worked literals and 2 changed; 7 new mutants |
| 12 | Release identity and signature | Unchanged: at release preparation (see "Operator actions") |

### Fourth review at `5bc6ae9` (2026-12-21) and answers (revision 5)

| # | Finding | Answer |
|---|---|---|
| N12 | The calendar loses a day when USD was the late series | The calendar of a run holds every date with a Bank rate of any series (stored within 14 days of the window), not only USD's. S38: Friday 2026-02-27 has every rate but USD (USD covered to Thursday); Monday's and Tuesday's answers leave Friday out: USD stays at 2026-02-26 on Monday, then Friday is a gap and USD is covered to 2026-03-03 with one `FX_FEED_SERIES_GAP` notice (literals). Mutant "the calendar holds only the Bank's USD dates" killed |
| N13 | A raw `as_of` parameter replaces a saved report's own date and hides a stale report | Status reads the report's own date from its stored result (the date the report used), else its filters; from 9090 the save path keeps that date in the filters. S38 saves an RP-11 report (as_of 2026-02-12, date_to 2026-02-25) through the snapshot command during the outage: it stores 2026-02-25 and is STALE after the recovery; the same report stored as the earlier path stored it (2026-02-12 in its filters) is STALE too (literals). Mutants "judged by its filters' as-of date" and "a raw as_of replaces the report's own date" killed. The other date-bounded reasons (ledger, coverage) read the same date |
| N14 | A typed or restored REFERENCE quote cancels a holiday marker | On the reference basis only a newer Bank quote (`fx_bank_quote`) of that date cancels a marker; settlement and tax unchanged. S38 records markers for EUR 2026-02-17, USD 2026-02-21 and USD 2026-02-24: the first two stay MISSING under the typed and restored quotes recorded after them, the third yields to the Bank's rate recorded after the outage, 1.3712 (literals). Mutant killed |
| N15 | Performance not qualified | Non-blocking. Measured on 16,983 live Bank quotes in a synthetic database: about 1 ms a read, 4.5 ms for a run's calendar; plans and timings under "Performance" |

## Operator actions (for the deployment; none is done)

1. Deploy the new Worker before applying 9090 (see "Deployment order"); keep `BNX_FX_FEED = "on"` in the rendered
   `wrangler.toml` of the instance (from the template).
2. Release string, signed manifest and Owner signature at release preparation (`release/manifest.json` is regenerated and
   unsigned because the signed sources changed). The release string is still `V2.0-R02` in `apps/worker/src/release.js`, the
   PWA shell and the field rules, so the manifest names V2.0-R02 as 9090's minimum Worker release; the tagged V2.0-R02
   Worker in fact refuses a 9090 database (503 `BNX_BINDING_MISMATCH`, no data change). The release step sets the new
   release string (with PR #98, which changes the PWA shell) before the manifest is regenerated and signed. With PR #98 in the same release: merge #98 first, then rebase this
   branch, regenerate the manifest and the field rules, and run the combined regression.
