# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-10 live qualification (PR #99 review finding 11, re-review N4): the Worker's download path with real Bank of Canada
Valet data into a local synthetic database at schema 9090, checked against the Bank's own CSV of the intended series and
window, both stated here independently of what the database recorded.

Builds a synthetic household (test harness, no household data) holding CAD and USD with one synthetic opening journal on
2019-12-20. Intended (stated here, not read from the database): every FX_RATES_DAILY series of a currency Balnexa knows at
9090 (INTENDED, nine series, GBP included: since the re-review every Bank series is fetched, so a report in any of them
converts), from seven days before the first journal (2019-12-13) to the expected date (the newest weekday whose 17:00
Toronto has passed when the run starts). Checks: the group list against INTENDED and the seeded series; runs
tools/fx_feed_live/tick.mjs until nothing is due and requires the last answer UP_TO_DATE with no failure; fetches the
Bank's CSV of INTENDED over the intended window and compares value for value (every CSV value recorded, every recorded value
in the CSV, nothing recorded outside the window); requires each series covered from the window's start to the last
publication (the day before a recent date the series lacks); lists the weekdays without publication. Then a second phase:
a journal dated 2019-06-03 extends the history; the ticks must backfill every series to 2019-05-27, revise nothing, end
UP_TO_DATE, and the whole extended window is compared with the CSV again. Writes EVIDENCE/fx_feed_live/<date>_live_run_<label>.json.
Needs network access to www.bankofcanada.ca and the local test clusters.

    python3 tools/fx_feed_live/check.py --server pg16
    BNX_PG17="host=... port=..." python3 tools/fx_feed_live/check.py --server pg17 --label pg17icu
"""
import argparse
import csv
import datetime as dt
import hashlib
import io
import json
import os
import re
import ssl
import subprocess
import sys
import urllib.request

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "tests", "py"))
import harness as h                     # noqa: E402
import br_cases_wp2 as W2               # noqa: E402

VALET = "https://www.bankofcanada.ca/valet/"
INTENDED = ["FXAUDCAD", "FXCHFCAD", "FXCNYCAD", "FXEURCAD", "FXGBPCAD", "FXHKDCAD", "FXJPYCAD", "FXSGDCAD", "FXUSDCAD"]
FIRST_JOURNAL, EARLIER_JOURNAL = dt.date(2019, 12, 20), dt.date(2019, 6, 3)


def expected_date(now):
    """the newest weekday whose rates are due by now (17:00 America/Toronto), as BR-ACC-7 states it"""
    from zoneinfo import ZoneInfo
    loc = now.astimezone(ZoneInfo("America/Toronto"))
    d = loc.date() if loc.time() >= dt.time(17, 0) else loc.date() - dt.timedelta(days=1)
    while d.isoweekday() > 5:
        d -= dt.timedelta(days=1)
    return d


def weekdays(a, b):
    return sum(1 for i in range(1, (b - a).days + 1) if (a + dt.timedelta(days=i)).isoweekday() <= 5)


def get(url):
    ctx = ssl.create_default_context(cafile=os.environ.get("SSL_CERT_FILE") or None)
    with urllib.request.urlopen(urllib.request.Request(url, headers={"accept": "*/*", "user-agent": "balnexa-test"}),
                                timeout=60, context=ctx) as r:
        body = r.read()
        return r.status, {k.lower(): v for k, v in r.headers.items()}, body


def bank_csv(series, d0, d1):
    """{(series, date): value text} from the Bank's CSV of the same observations (an independent format and parser)"""
    st, hd, body = get(f"{VALET}observations/{','.join(series)}/csv?start_date={d0}&end_date={d1}")
    text = body.decode("utf-8-sig")
    i = text.index('"OBSERVATIONS"')
    rows = list(csv.reader(io.StringIO(text[i:].split("\n", 1)[1])))
    head, out = rows[0], {}
    for r in rows[1:]:
        if not r or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", r[0]):
            continue
        for s, v in zip(head[1:], r[1:]):
            if v.strip():
                out[(s, r[0])] = v.strip()
    return {"status": st, "bytes": len(body), "sha256": hashlib.sha256(body).hexdigest(), "content_type": hd.get("content-type")}, out


def csv_window(series, d0, d1):
    """the Bank's CSV of the series over [d0, d1], a year at a time: (meta per request, {(series, date): value})"""
    meta, bank, y = {}, {}, d0
    while y <= d1:
        e = min(dt.date(y.year, 12, 31), d1)
        m, b = bank_csv(series, y.isoformat(), e.isoformat())
        meta[f"{y}..{e}"] = m
        bank.update(b)
        y = e + dt.timedelta(days=1)
    return meta, bank


def compare(rec, bank, d0, d1, cov):
    """value for value over the intended window; coverage per series from d0 to the last publication"""
    num = lambda t: re.sub(r"\.?0+$", "", t) if "." in t else t                 # noqa: E731
    differ = sorted(f"{s} {d} db {rec[(s, d)]} csv {bank[(s, d)]}" for s, d in rec if (s, d) in bank and num(rec[(s, d)]) != num(bank[(s, d)]))
    not_in_csv = sorted(f"{s} {d}" for s, d in rec if (s, d) not in bank)
    outside = sorted(f"{s} {d}" for s, d in rec if not d0.isoformat() <= d <= d1.isoformat())
    missing = sorted(f"{s} {d}" for s, d in bank if (s, d) not in rec)
    pub = sorted({d for _, d in bank})
    last = max(pub)
    want_cov = {}
    for s in INTENDED:
        to = dt.date.fromisoformat(last)
        late = [dt.date.fromisoformat(d) for d in pub if (s, d) not in bank and weekdays(dt.date.fromisoformat(d), d1) < 2]
        want_cov[s] = [d0.isoformat(), (min(late) - dt.timedelta(days=1) if late else to).isoformat()]
    cov_wrong = sorted(f"{s} db {cov.get(s)} want {w}" for s, w in want_cov.items() if cov.get(s) != w)
    hol, x = [], d0
    while x <= d1:
        if x.isoweekday() <= 5 and x.isoformat() not in pub:
            hol.append(x.isoformat())
        x += dt.timedelta(days=1)
    return {"window": [d0.isoformat(), d1.isoformat()], "recorded": len(rec), "csv_values": len(bank), "differ": differ[:50],
            "differ_count": len(differ), "recorded_not_in_csv": not_in_csv[:50], "recorded_outside_window": outside[:50],
            "csv_not_recorded": missing[:50], "csv_not_recorded_count": len(missing), "coverage_expected": want_cov,
            "coverage_wrong": cov_wrong, "weekdays_without_publication": hol,
            "per_series": {s: sum(1 for s2, _ in rec if s2 == s) for s in INTENDED},
            "csv_per_series": {s: sum(1 for s2, _ in bank if s2 == s) for s in INTENDED},
            "ok": not (differ or not_in_csv or outside or missing or cov_wrong)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", default="pg16")
    ap.add_argument("--label", help="evidence file label (default: the server; e.g. pg17icu with BNX_PG17 set)")
    a = ap.parse_args()
    start = dt.datetime.now(dt.timezone.utc)
    exp = expected_date(start)
    ev = {"run_at": start.isoformat(timespec="seconds"), "server": a.label or a.server, "intended_series": INTENDED,
          "expected_date": exp.isoformat(),
          "note": "Public Bank of Canada Valet data into a local synthetic database; no household data. Intended series and "
                  "window are stated by this tool, not read from the database."}
    fx = {"accounts": {c: {"currency": c, "institution": f"Synthetic Bank {c}", "kind": "bank_deposit"} for c in ("CAD", "USD")}}
    H = W2.world(a.server, fx)
    try:
        W2.apply(H, {"type": "opening", "account": "CAD", "amount": "100.00", "date": FIRST_JOURNAL.isoformat()})
        with H.definer() as cx:
            ev["schema_version"] = cx.execute("select max(version) from bnx.schema_migrations").fetchone()[0]
            ev["database"] = dict(zip(("server_version", "collate", "locale_provider"), cx.execute(
                "select current_setting('server_version'), datcollate, datlocprovider from pg_database "
                "where datname = current_database()").fetchone()))
        # the provider's list of the group's series
        st, hd, body = get(f"{VALET}groups/FX_RATES_DAILY/json")
        grp = json.loads(body)
        listed = sorted(grp["groupDetail"]["groupSeries"])
        with H.definer() as cx:
            seeded = [r[0] for r in cx.execute("select series from bnx.fx_feed_series where active order by series")]
            known = {r[0] for r in cx.execute("select code from bnx.currency")}
        ev["group"] = {"status": st, "content_type": hd.get("content-type"), "sha256": hashlib.sha256(body).hexdigest(),
                       "series": listed, "seeded": seeded, "known_currencies": sorted(known),
                       "intended_not_listed": sorted(set(INTENDED) - set(listed)),
                       "listed_known_not_intended": sorted(x for x in set(listed) - set(INTENDED) if x[2:5] in known),
                       "seeded_differs_from_intended": sorted(set(seeded) ^ set(INTENDED)),
                       "listed_unknown_currency": sorted(x for x in listed if x[2:5] not in known)}
        host, port = re.search(r"host=(\S+)", h.SERVERS[a.server]).group(1), re.search(r"port=(\d+)", h.SERVERS[a.server]).group(1)
        env = dict(os.environ, NODE_USE_ENV_PROXY="1", NODE_EXTRA_CA_CERTS=os.environ.get("SSL_CERT_FILE", "/root/.ccr/ca-bundle.crt"))

        def ticks(label):
            p = subprocess.run(["node", os.path.join(ROOT, "tools", "fx_feed_live", "tick.mjs"), host, port, H.br_db, "60"],
                               capture_output=True, text=True, env=env, timeout=1800)
            if p.returncode != 0:
                raise SystemExit(f"tick.mjs failed: {p.stderr[-2000:]}")
            ev[label] = [json.loads(x) for x in p.stdout.splitlines() if x.startswith("{")]
            for t in ev[label]:
                r = t["result"]
                print(label, t["tick"], r.get("reason"), r.get("outcome"), r.get("recorded"), r.get("revised"), r.get("gaps"),
                      (r.get("error") or "")[:80], (t.get("bank") or {}).get("bytes"))
            return (bool(ev[label]) and ev[label][-1]["result"].get("reason") == "UP_TO_DATE"
                    and all(t["result"].get("outcome") != "FAILED" and not t["result"].get("error") for t in ev[label]))

        def state():
            with H.definer() as cx:
                q = cx.execute("select 'FX' || base || 'CAD', as_of::text, rate::text from bnx.fx_quote "
                               "where recorded_by is null order by 1, 2").fetchall()
                cov = cx.execute("select series, covered_from::text, covered_to::text from bnx.fx_feed_covered() order by 1").fetchall()
            return {(s, d): v for s, d, v in q}, {s: [f, t] for s, f, t in cov}

        clean1 = ticks("ticks")
        d0 = FIRST_JOURNAL - dt.timedelta(days=7)
        rec, cov = state()
        meta, bank = csv_window(INTENDED, d0, exp)
        ev["compare"] = dict(compare(rec, bank, d0, exp, cov), csv=meta)
        with H.definer() as cx:
            ev["gaps"] = {s: g for s, g in cx.execute("select series, gap_dates::text[] from bnx.fx_feed_coverage "
                                                      "where cardinality(gap_dates) > 0 order by 1").fetchall()}
            ev["notices"] = [n[0] for n in cx.execute("select minimal_metadata from bnx_intake.notification "
                                                      "where minimal_metadata->>'kind' like 'FX_FEED%%' order by created_at").fetchall()]
            ev["plan"] = [list(r) for r in cx.execute("select currency, series, need_from::text, covered_from::text, covered_to::text "
                                                      "from bnx.fx_feed_plan(now()) order by 1").fetchall()]
        # phase 2: an earlier journal extends the history; every series is backfilled, nothing known is revised
        W2.apply(H, {"type": "opening", "account": "USD", "amount": "10.00", "date": EARLIER_JOURNAL.isoformat()})
        n0 = len(rec)
        clean2 = ticks("rerun_ticks")
        e0 = EARLIER_JOURNAL - dt.timedelta(days=7)
        rec2, cov2 = state()
        meta2, bank2 = csv_window(INTENDED, e0, d0 - dt.timedelta(days=1))
        bank2.update(bank)
        ev["rerun"] = dict(compare(rec2, bank2, e0, exp, cov2), csv=meta2, quotes_before=n0, quotes_after=len(rec2),
                           revised=sum((t["result"].get("revised") or 0) for t in ev["rerun_ticks"]),
                           unchanged_known=all(rec2.get(k) == v for k, v in rec.items()))
        g = ev["group"]
        ok = (not g["intended_not_listed"] and not g["listed_known_not_intended"] and not g["seeded_differs_from_intended"]
              and clean1 and clean2 and ev["compare"]["ok"] and ev["rerun"]["ok"] and ev["rerun"]["revised"] == 0
              and ev["rerun"]["unchanged_known"] and not ev["notices"])
        ev["terminal"] = {"first": ev["ticks"][-1]["result"] if ev["ticks"] else None,
                          "rerun": ev["rerun_ticks"][-1]["result"] if ev["rerun_ticks"] else None}
        ev["verdict"] = "PASS" if ok else "FAIL"
        out = os.path.join(ROOT, "EVIDENCE", "fx_feed_live", f"{ev['run_at'][:10]}_live_run_{a.label or a.server}.json")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, "w") as f:
            json.dump(ev, f, indent=1, sort_keys=True)
            f.write("\n")
        print(ev["verdict"], out, json.dumps({k: ev["compare"][k] for k in ("recorded", "csv_values", "differ_count", "csv_not_recorded_count")}),
              json.dumps({k: ev["rerun"][k] for k in ("recorded", "csv_values", "differ_count", "csv_not_recorded_count", "revised")}))
    finally:
        H.close()


if __name__ == "__main__":
    main()
