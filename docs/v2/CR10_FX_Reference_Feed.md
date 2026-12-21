<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# CR-10: daily Bank of Canada reference rates (9090)

BR V2.2 BR-ACC-7 (CR-10), §8 S-38, AT-BR-S38. The Owner confirmed CR-10 on 2026-12-21 at 01:07 UTC.
Status: **Implemented, Builder-tested** on branch `v2/fx-boc-daily` (draft PR #99). Not independently verified, not
deployed. The live Bank of Canada answer was not fetched from this environment (see "Not tested").

## What changes for the Owner

- The reporting (primary) currency only chooses the currency a report shows converted figures in. Every figure converts at
  the rate of its own date: a balance or valuation at the report's as-of date, a transaction at its transaction date.
- Balnexa downloads the Bank of Canada daily rates by itself, once each business day after publication, for every
  currency held and for the reporting currency, back to seven days before the currency's first movement (never before
  2017-01-03, the first date of the series). No key, no cost, no new service.
- A settlement rate from a source document still wins for its own date. Weekends and days without publication use the
  latest earlier rate, shown with its date; after 7 days it is STALE; with no rate at all it is MISSING (never guessed).
- Pairs without CAD (for example EUR to USD) are derived through CAD and labelled "cross via CAD".
- A failed or malformed download records nothing and is retried on the next run; the third failure for one day raises one
  Owner notice (`FX_FEED_FAILED:<date>`). A currency the Bank does not publish is named once (`FX_FEED_UNSUPPORTED:<code>`)
  and stays MISSING. Posting is never blocked by the feed.

## Bank of Canada facts used (checked 2026-12-21 against the official pages; BR §9.1)

- Valet API base `https://www.bankofcanada.ca/valet/`; group `FX_RATES_DAILY`; series `FX<ccy>CAD` = CAD per 1 unit of
  the foreign currency; 24 currencies (AUD BRL CNY EUR HKD INR IDR JPY MYR MXN NZD NOK PEN PLN SGD ZAR KRW SEK CHF TWD THB
  TRY GBP USD).
- "Published once each business day by 16:30 ET"; rates are indicative, not settlement rates; no key; caching advised.
- Request used: `GET https://www.bankofcanada.ca/valet/observations/FXUSDCAD,FXEURCAD/json?start_date=YYYY-MM-DD&end_date=YYYY-MM-DD`.
  Answer read: `{"observations": [{"d": "YYYY-MM-DD", "FXUSDCAD": {"v": "1.3651"}, ...}]}`; other keys ignored.

## Design

### Database (migration 9090, expand-only)

| Object | Purpose |
|---|---|
| `bnx.fx_feed_series` (class M, seeded) | The Bank's series per currency (`FX` + code + `CAD`), active flag |
| `bnx.fx_feed_run` (class F, append-only) | One row per download: window, series, outcome RECORDED / NO_NEW_DATA / FAILED, reason, counts, `covered_to` |
| `bnx.fx_feed_expected_date(now)` | Newest weekday whose rate should be out: today from 17:00 America/Toronto (16:30 plus a margin), else the weekday before |
| `bnx.fx_feed_plan(now)` | Per currency in use: series or unsupported, the date needed from, the window covered so far |
| `bnx.wrk_fx_feed_due(p)` (bnx_worker) | What to download: FORWARD (all series behind the expected date, one request, a new series from 10 days back), else BACKFILL (one series, at most 366 days), else not due with the reason |
| `bnx.wrk_record_fx_feed(p)` (bnx_worker) | Validates the request and the raw answer and records REFERENCE quotes `X -> CAD`, source `BoC Valet`, `evidence_ref {fx_feed_run, series}`, all or nothing, one ledger version |
| `bnx.fx_reference_leg`, `bnx.fx_reference_cross` | Pair through CAD: rate = (base->CAD)/(quote->CAD) at 10 decimals HALF_EVEN; rate date = the older leg; STALE after 7 days |
| `bnx.fx_rate_at` (9012), `bnx.fx_basis_at` (9067) | One added step (marked `-- 9090`): the cross rate after the direct and inverse reference, before MISSING |
| `bnx.snapshot_status_reasons` (9075) | FX_CHANGED only for a quote or override dated on or before the saved report's as-of date |
| `bnx.oplog_line` | Source kind FX_FEED: one operating-log line per download run |
| `bnx.fx_quote` | `recorded_by` may be null only for a `BoC Valet` REFERENCE quote that names its download run |

Refusal reasons (a FAILED run, no quote): FETCH_FAILED, TIMEOUT, BODY_TOO_LARGE (Worker or over 2,000,000 characters),
HTTP_STATUS (anything but 200, redirects included), NOT_JSON, NO_OBSERVATIONS, DATE_INVALID, DATE_OUTSIDE_REQUEST (a
future date is always outside, because a request never ends after today in Toronto), DATE_DUPLICATE, VALUE_INVALID (not a
string of up to 8 integer and 10 decimal digits, or not above zero), VALUE_IMPLAUSIBLE (below half or above twice the
previous rate of the request or the newest recorded within 31 days). A malformed request (unknown or repeated series, more
than 30, window over 366 days, before 2017-01-03, after today, expected date not the current one) is refused with
VALIDATION_FAILED `REQUEST_INVALID` and records no run: that is a Worker defect, not the Bank's.

An unchanged rate already recorded is not recorded again (a rerun is NO_NEW_DATA); a changed one is recorded as a revision
and counted. A run that sees no rate for the expected date before 17:00 Toronto of the next day covers only the day before,
so a late publication is fetched again on a later run; a day without publication is then covered the next business day.

### Worker (`apps/worker/src/dispatch.js`)

`fxFeedTick` runs on the backstop tick (every three hours, `isBackstopTick`) and only when `BNX_FX_FEED = "on"`
(`wrangler.template.toml` sets it; test environments leave it unset). It asks `wrk_fx_feed_due`, makes at most one GET
(no redirects, 15 s timeout, 2,000,000-byte cap), and passes the HTTP status and the body text, unparsed, to
`wrk_record_fx_feed`. The database parses and validates, so the Worker spends no CPU on the answer. With the backstop every
three hours UTC, the day's rates arrive at most about three hours after 17:00 Toronto.

## Decisions made in this change (for the Owner's information)

1. The Worker backstop tick runs the download, not the Executor: production has no Executor scheduler and the Worker cron
   already exists (no new service, no cost).
2. Rates are stored once per currency against CAD; other pairs are derived when read, so nothing goes out of step.
3. A later-dated rate never marks a saved converted report stale (otherwise every saved report would go stale daily).
4. Holidays are not configured: a day without publication is detected from the answer and covered the next business day.
5. The Valet answer is parsed in the database, all or nothing; the Bank is trusted for values only within the plausibility
   band; anything else records nothing.
6. Transaction-time conversion uses the same rate reader (`fx_rate_at` at the transaction date), so the existing
   conversions that read a rate at a transaction date (tax cost pools 9070, tax income slips 9072) pick the feed up
   unchanged; no report was added.

## Tests

- AT-BR-S38 `feed` (tests/py/br_cases_cr10.py, fixture tests/fixtures/br/S38_fx_feed.json, oracle br_oracle 1.25
  `fx_feed()`): 32 simulated Worker ticks (29 download runs) over 2026-02-11..17 (forward, two backfills, nothing due, rerun, not before 17:00, 17
  failure cases one per reason, one Owner notice after the third, recovery with an unrequested series ignored, Friday,
  Saturday, a day without publication retried, an unsupported currency named once, a revision), 7 refused requests,
  9 expected-date cases (EST and EDT), 12 rate reads (settlement, weekend, holiday, inverse, cross, cross STALE, MISSING,
  unsupported), RP-13 positions in CAD and in USD, a saved RP-13 not changed by later rates and changed by a revised
  earlier rate. Negatives: the app role cannot call either worker function, unknown input keys refused, a quote without a
  recorder refused unless it is a download, runs append-only, one operating-log line per run, every quote names its run.
- AT-BR-S38 `worker`: node case UT-FXFEED-01 (tests/blackbox/unit.test.mjs).
- AT-BR-S38, S25, S05, S28: PASS on PG16 C, PG17 C and PG17 ICU (en-US), 2026-12-21.
- AT-INV-01 helper list (tests/py/run_s4_core1.py) and NULL-guard dispositions (tools/s4/null_guard_dispositions.json)
  updated for the new objects.

## Not tested

- The live Valet answer: `www.bankofcanada.ca` is not reachable from the build environment. The JSON shape above is from
  the Bank's documentation and earlier knowledge; the first live run on a non-production instance confirms it (a different
  shape records nothing and raises the Owner notice after three runs, so a mismatch cannot record wrong rates).

## Operator actions (for the deployment; none is done)

1. Keep `BNX_FX_FEED = "on"` in the rendered `wrangler.toml` of the instance (from the template).
2. Release string, signed manifest and Owner signature at release preparation (`release/manifest.json` was regenerated;
   its signature was removed because the signed sources changed).
