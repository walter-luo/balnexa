<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# CR-10: daily Bank of Canada reference rates (9090)

BR V2.2 BR-ACC-7 (CR-10), §8 S-38, AT-BR-S38. The Owner confirmed CR-10 on 2026-12-21 at 01:07 UTC.
Status: **Implemented, Builder-tested** on branch `v2/fx-boc-daily` (draft PR #99), including a live run against the
Bank of Canada into a local synthetic database (see "Live qualification"). Not independently verified, not deployed.

Revision 2 (2026-12-21) answers the independent review of PR #99 (findings 1 to 12; see "Review findings and answers").

## What changes for the Owner

- The reporting (primary) currency only chooses the currency a report shows converted figures in. Every figure converts at
  the rate of its own date: a balance or valuation at the report's as-of date, a transaction at its transaction date.
- Balnexa downloads the Bank of Canada daily rates by itself, once each business day after publication, for every
  currency held, the household's reporting currency and the reporting currency of every saved report, back to seven days
  before the first movement in the ledger (never before 2017-01-03, the first date of the series). No key, no cost, no new
  service.
- A settlement rate from a source document still wins for its own date, and an Owner override still wins for its own
  pair and date. Weekends and days without publication use the latest earlier rate, shown with its date; after 7 days it
  is STALE; with no rate at all it is MISSING (never guessed).
- Pairs without CAD (for example EUR to USD) are derived through CAD and labelled "cross via CAD".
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
| `bnx.fx_feed_claim` (class F, append-only) | One row per request handed to the Worker: claim id, 10-minute expiry, reason, exact request |
| `bnx.fx_feed_run` (class F, append-only) | One row per download attempt: its claim (unique), outcome RECORDED / NO_NEW_DATA / FAILED, reason, counts, recorded version |
| `bnx.fx_feed_coverage` (class F, append-only) | Per successful run and series: window covered and the publication dates without a rate for that series |
| `bnx.fx_feed_expected_date(now)` | Newest weekday whose rates should be out: today from 17:00 America/Toronto, else the weekday before |
| `bnx.fx_feed_covered()` | Per series, the contiguous covered window (islands of coverage windows; a hole breaks it) |
| `bnx.fx_feed_plan(now)` | Per currency in use: series or unsupported, the date needed from, the contiguous window covered |
| `bnx.wrk_fx_feed_due(p)` (bnx_worker) | Takes a transaction advisory lock, then FORWARD (all series behind the expected date, one window, with USD) or BACKFILL (the oldest need and every series whose coverage starts on the same date, with USD, at most 366 days), records the claim; IN_PROGRESS while a claim is open, DAILY_LIMIT at 30 claims in 24 hours |
| `bnx.wrk_record_fx_feed(p)` (bnx_worker) | Accepts only the exact claimed request, once, before expiry; validates the raw answer; records REFERENCE quotes `X -> CAD` (source `BoC Valet`, `evidence_ref {fx_feed_run, series}`), all or nothing, one ledger version |
| `bnx.fx_reference_pair`, `bnx.fx_reference_cross`, `bnx.fx_reference_step` | Newest pair quote in either orientation; cross through CAD; the reference step of a read |
| `bnx.fx_rate_at` (9012), `bnx.fx_basis_at` (9067, reference basis) | The reference step (marked `-- 9090`); override, settlement, tax and MISSING handling unchanged |
| `bnx.snapshot_status_reasons` (9075) | FX_CHANGED only for a quote or override dated on or before the saved report's as-of date (its creation date, UTC, when it has none) |
| `bnx.fx_quote` | `recorded_by` null only for a download quote; trigger `FX_FEED_RUN_REFERENCE` requires a RECORDED run of the same version whose request held the series |
| `bnx.oplog_line` | Source kind FX_FEED: one operating-log line per download run |

### Rate lookup order (`fx_rate_at`, and the reference basis of `fx_basis_at`)

1. OVERRIDE: an Owner override of this pair on this date (either orientation). An override applies to its own pair only;
   a cross never reads an override.
2. EVIDENCED_SETTLEMENT: a settlement rate of this date from a source document.
3. Reference step: the newest REFERENCE quote of the pair on or before the date, in either orientation (on one date the
   later recorded wins, then the direct orientation, so both orientations read the same quote); the cross via CAD is used
   when it is newer than that quote or when the pair has none. Rate date = the quote's date or the older leg's date; STALE
   when that is more than 7 days before the date or a leg is STALE. Cross rate = (base->CAD) / (quote->CAD), 10 decimals,
   HALF_EVEN.
4. MISSING.

Settlement and tax bases of `fx_basis_at` keep their same-date rules.

### Coverage, publication calendar and outage

- Coverage is per series. A run covers each requested series to the end of its window, except that within 24 hours of the
  expected date's publication time a series without a rate for the expected date covers only to the day before (a late
  series is fetched again on a later tick).
- USD is in every request and is the calendar of publication: a date with at least one rate is a publication date. A
  publication date on which a series has no rate (outside its known gap and before its first date) is a gap of that series
  (`FX_FEED_SERIES_GAP`), and reads carry the previous rate.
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
twice the previous rate of the request or the newest recorded within 31 days), PUBLICATION_GAP.

A request that is not exactly the claim's, a claim used before or expired, unknown input keys or a malformed request is
refused with VALIDATION_FAILED `REQUEST_INVALID` and records nothing: that is a Worker defect, not the Bank's.

An unchanged rate already recorded is not recorded again (a rerun is NO_NEW_DATA); a changed one is recorded as a revision
and counted.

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
(the feed call fails alone until 9090; UT-FXFEED-01 checks this against a database double without the feed functions,
not a real 9089 database); (2) apply 9090; (3) the next backstop tick downloads.

## Decisions made in this change (for the Owner's information)

1. The Worker backstop tick runs the download, not the Executor: production has no Executor scheduler and the Worker cron
   already exists (no new service, no cost).
2. Rates are stored once per currency against CAD; other pairs are derived when read, so nothing goes out of step.
3. A later-dated rate never marks a saved converted report stale (otherwise every saved report would go stale daily).
4. Holidays are not configured: USD's publication dates are the calendar.
5. The Valet answer is parsed in the database, all or nothing, with strict keys; anything else records nothing.
6. Transaction-time conversion uses the same rate reader (`fx_rate_at` at the transaction date), so the existing
   conversions that read a rate at a transaction date (tax cost pools 9070, tax income slips 9072) pick the feed up
   unchanged; no report was added.
7. History is fetched from seven days before the first journal of any currency, a superset of BR-ACC-7's "the earliest
   movement in that currency", so a reporting currency converts the whole history. No BR change is needed.

## Tests

- AT-BR-S38 `feed` (tests/py/br_cases_cr10.py; fixture tests/fixtures/br/S38_fx_feed.json; oracle br_oracle 1.26
  `fx_feed()`, rewritten from this note): 55 steps over 2026-02-11..25 with USD, EUR, JPY and GBP and an unsupported ISK
  (first run, backfill, reporting-only currencies and saved-report currencies, two concurrent ticks, a tick during an open
  claim, 22 failure steps one per reason and variant, recovery, a late series fetched again, an Owner override and Owner
  reference quotes in both orientations, a day without publication, a revision, a four-day outage refused and the recovery
  after it), 8 refused requests, 9 expected-date cases (EST and EDT), 20 rate reads, RP-13 positions in CAD, USD and JPY
  (0 minor units), saved reports old and new. The fixture's `literal` block holds about 31 values worked by hand with
  exact fractions (for example the cross 1.4754 / 1.3678 = 1.0786664717); the oracle self-check compares itself with them.
- Negatives in `feed` (about 30, each must give its stated refusal): replay of a used claim, no claim, unknown key, a
  non-text series, a request other than the claim's, an expired claim, a control claim that records NO_NEW_DATA, five
  quote inserts refused by `FX_FEED_RUN_REFERENCE` plus a control, append-only on the four feed tables, DAILY_LIMIT, one
  operating-log line per run, every quote names its run, nothing recorded and no ledger version used by a failure.
- AT-BR-S38 `mutation`: ten single-rule mutants of the 9090 functions (pg_get_functiondef text changes), each in a fresh
  world; all ten are killed (the leaf reports how many oracle leaves differ for each).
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

## Live qualification (review finding 11)

`tools/fx_feed_live/check.py` builds a synthetic household (test harness, no household data) holding CAD and the eight
other known currencies with a Bank series, one synthetic opening on 2019-12-20, and runs the real `fxFeedTick` (through
`tools/fx_feed_live/tick.mjs`) against the live Valet API until nothing is due. It then fetches the Bank's CSV of the same
series and dates (an independent format and parser) and compares every value; adds GBP as a saved report's currency and
ticks again. Evidence: `EVIDENCE/fx_feed_live/2026-12-21_live_run_{pg16,pg17,pg17icu}.json`.

Result 2026-12-21 (PASS on PG16 C, PG17 C, PG17 ICU, schema 9090):

- The group list matches the seed: no listed series of a known currency is missing, no seeded series is unlisted; 18
  listed series have a currency Balnexa does not know.
- 8 download runs (1 forward, 7 one-year backfills, 9,307 to 159,589 bytes each), then UP_TO_DATE; 13,984 quotes
  (1,748 dates x 8 series, 2019-12-13..2026-12-18). The CSV has 13,984 values in the same range: 0 differ, 0 missing,
  0 extra. No gap, no notice. 83 weekdays without publication (holidays), never more than two in a row.
- Rerun with GBP: 8 more runs record 1,748 GBP quotes; USD, fetched again, records nothing new and revises nothing.
- The Bank served the JSON compressed (`content-length` is the compressed size); the Worker's limit counts the decoded
  bytes.

## Not tested

- The real Cloudflare scheduler (cron) and the hosted test instance: the go-live rehearsal runs there in another thread;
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
| 7 | FX_CHANGED with null as-of | Creation date (UTC) cutoff |
| 8 | Golden values, adversarial fixtures, mutation tests | Hand-worked literals, 22 failure steps, mutation leaf |
| 9 | Deployment order | New Worker first (accepts 9089 to 9090), feed fails alone until 9090 |
| 10 | CI failure on 7c2a8dd (AT-BR-LIFE `upgrade_tool`) | Not reproduced locally or in CI on 79f1233 (green); the test now names a refused rerun by its code, so a recurrence shows its cause. Root cause unknown |
| 11 | Live qualification | Done in this environment, see above |
| 12 | Manifest unsigned, release string | `release/manifest.json` regenerated, unsigned; the release string changes at release preparation together with PR #98 (see "Operator actions"), then the Owner signs |

## Operator actions (for the deployment; none is done)

1. Deploy the new Worker before applying 9090 (see "Deployment order"); keep `BNX_FX_FEED = "on"` in the rendered
   `wrangler.toml` of the instance (from the template).
2. Release string, signed manifest and Owner signature at release preparation (`release/manifest.json` is regenerated and
   unsigned because the signed sources changed). The release string is still `V2.0-R02` in `apps/worker/src/release.js`, the
   PWA shell and the field rules, so the manifest names V2.0-R02 as 9090's minimum Worker release; the tagged V2.0-R02
   Worker in fact refuses a 9090 database (503 `BNX_BINDING_MISMATCH`, no data change). The release step sets the new
   release string (with PR #98, which changes the PWA shell) before the manifest is regenerated and signed. With PR #98 in the same release: merge #98 first, then rebase this
   branch, regenerate the manifest and the field rules, and run the combined regression.
