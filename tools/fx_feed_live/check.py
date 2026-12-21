# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-10 live qualification (PR #99 review finding 11): the Worker's download path with real Bank of Canada Valet data into a
local synthetic database at schema 9090, checked against the Bank's own CSV of the same series and dates.

Builds a synthetic household (test harness, no household data) holding CAD and every other currency Balnexa knows (nine
currencies at 9090, each with a Bank of Canada series) with one synthetic opening journal on 2019-12-20, so history
reaches back seven years; runs tools/fx_feed_live/tick.mjs until nothing is due; checks the group list of FX_RATES_DAILY
against the seeded series (every listed series whose currency Balnexa knows must be seeded, every seeded one listed); compares every recorded quote with the CSV (value for value, and no CSV
value missing); lists the weekdays without publication (holidays) and the gaps the database named; adds GBP as a saved
report's currency and ticks again (a rerun of known rates must record nothing new for them); and writes the evidence to
EVIDENCE/fx_feed_live/<date>_live_run.json. Needs network access to www.bankofcanada.ca and the local test clusters.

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
CURRENCIES = ["USD", "EUR", "JPY", "AUD", "CHF", "CNY", "HKD", "SGD"]   # GBP comes later, as a report currency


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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", default="pg16")
    ap.add_argument("--label", help="evidence file label (default: the server; e.g. pg17icu with BNX_PG17 set)")
    a = ap.parse_args()
    ev = {"run_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"), "server": a.label or a.server,
          "note": "Public Bank of Canada Valet data into a local synthetic database; no household data."}
    fx = {"accounts": {c: {"currency": c, "institution": f"Synthetic Bank {c}", "kind": "bank_deposit"} for c in ["CAD"] + CURRENCIES}}
    H = W2.world(a.server, fx)
    try:
        W2.apply(H, {"type": "opening", "account": "CAD", "amount": "100.00", "date": "2019-12-20"})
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
                       "listed_known_not_seeded": sorted(x for x in set(listed) - set(seeded) if x[2:5] in known),
                       "listed_unknown_currency": sorted(x for x in listed if x[2:5] not in known),
                       "seeded_not_listed": sorted(set(seeded) - set(listed))}
        host, port = re.search(r"host=(\S+)", h.SERVERS[a.server]).group(1), re.search(r"port=(\d+)", h.SERVERS[a.server]).group(1)
        env = dict(os.environ, NODE_USE_ENV_PROXY="1", NODE_EXTRA_CA_CERTS=os.environ.get("SSL_CERT_FILE", "/root/.ccr/ca-bundle.crt"))

        def ticks(label):
            p = subprocess.run(["node", os.path.join(ROOT, "tools", "fx_feed_live", "tick.mjs"), host, port, H.br_db, "40"],
                               capture_output=True, text=True, env=env, timeout=1800)
            if p.returncode != 0:
                raise SystemExit(f"tick.mjs failed: {p.stderr[-2000:]}")
            ev[label] = [json.loads(x) for x in p.stdout.splitlines() if x.startswith("{")]
            for t in ev[label]:
                r = t["result"]
                print(label, t["tick"], r.get("reason"), r.get("outcome"), r.get("recorded"), r.get("revised"), r.get("gaps"),
                      (r.get("error") or "")[:80], (t.get("bank") or {}).get("bytes"))
        ticks("ticks")
        with H.definer() as cx:
            q = cx.execute("select 'FX' || base || 'CAD', as_of::text, rate::text, recorded_version from bnx.fx_quote "
                           "where recorded_by is null order by 1, 2").fetchall()
            cov = cx.execute("select series, covered_from::text, covered_to::text from bnx.fx_feed_covered() order by 1").fetchall()
            gaps = cx.execute("select series, gap_dates::text[] from bnx.fx_feed_coverage where cardinality(gap_dates) > 0 order by 1").fetchall()
            notes = cx.execute("select minimal_metadata from bnx_intake.notification where minimal_metadata->>'kind' like 'FX_FEED%%' "
                               "order by created_at").fetchall()
            plan = cx.execute("select currency, series, need_from::text, covered_from::text, covered_to::text from "
                              "bnx.fx_feed_plan(now()) order by 1").fetchall()
        ev["coverage"] = {s: [f, t] for s, f, t in cov}
        ev["plan"] = [list(r) for r in plan]
        ev["gaps"] = {s: g for s, g in gaps}
        ev["notices"] = [n[0] for n in notes]
        rec = {(s, d): v for s, d, v, _ in q}
        series = sorted({s for s, _ in rec})
        d0 = min(d for _, d in rec)
        d1 = max(d for _, d in rec)
        meta, bank = {}, {}
        y = dt.date.fromisoformat(d0)
        while y <= dt.date.fromisoformat(d1):          # the CSV a year at a time
            e = min(dt.date(y.year, 12, 31), dt.date.fromisoformat(d1))
            m, b = bank_csv(series, y.isoformat(), e.isoformat())
            meta[f"{y}..{e}"] = m
            bank.update(b)
            y = e + dt.timedelta(days=1)
        num = lambda t: re.sub(r"\.?0+$", "", t) if "." in t else t                 # noqa: E731
        differ = sorted(f"{s} {d} db {rec[(s, d)]} csv {bank[(s, d)]}" for s, d in rec if (s, d) in bank and num(rec[(s, d)]) != num(bank[(s, d)]))
        not_in_csv = sorted(f"{s} {d}" for s, d in rec if (s, d) not in bank)
        cov_ = {s: (dt.date.fromisoformat(f), dt.date.fromisoformat(t)) for s, (f, t) in ev["coverage"].items()}
        missing = sorted(f"{s} {d}" for s, d in bank if s in cov_ and cov_[s][0] <= dt.date.fromisoformat(d) <= cov_[s][1] and (s, d) not in rec)
        pub = {d for _, d in bank}
        hol, x = [], dt.date.fromisoformat(d0)
        while x <= dt.date.fromisoformat(d1):
            if x.isoweekday() <= 5 and x.isoformat() not in pub:
                hol.append(x.isoformat())
            x += dt.timedelta(days=1)
        decimals = {s: sorted({len(v.split(".")[1]) if "." in v else 0 for (s2, _), v in bank.items() if s2 == s}) for s in series}
        ev["compare"] = {"csv": meta, "recorded": len(rec), "csv_values_in_range": len(bank), "differ": differ[:50], "differ_count": len(differ),
                         "recorded_not_in_csv": not_in_csv[:50], "csv_not_recorded_within_coverage": missing[:50],
                         "csv_not_recorded_count": len(missing), "weekdays_without_publication": hol, "csv_decimals": decimals,
                         "per_series": {s: sum(1 for s2, _ in rec if s2 == s) for s in series}}
        # rerun: a new reporting currency fetches USD again over the forward window; known rates are not recorded again
        H.cmd(H.owner, "create_report_snapshot", report_code="RP-13", params={"as_of": d1, "reporting_currency": "GBP"})
        n0 = len(rec)
        ticks("rerun_ticks")
        with H.definer() as cx:
            ev["rerun"] = {"quotes_before": n0, "quotes_after": cx.execute("select count(*) from bnx.fx_quote where recorded_by is null").fetchone()[0],
                           "usd_revised": sum((t["result"].get("revised") or 0) for t in ev["rerun_ticks"]),
                           "new_series": cx.execute("select count(*) from bnx.fx_quote where recorded_by is null and base = 'GBP'").fetchone()[0]}
        ok = (not ev["group"]["listed_known_not_seeded"] and not ev["group"]["seeded_not_listed"] and not differ and not not_in_csv and not missing
              and all(t["result"].get("outcome") != "FAILED" and not t["result"].get("error") for t in ev["ticks"] + ev["rerun_ticks"])
              and ev["rerun"]["usd_revised"] == 0
              and ev["rerun"]["quotes_after"] - n0 == ev["rerun"]["new_series"])
        ev["verdict"] = "PASS" if ok else "FAIL"
        out = os.path.join(ROOT, "EVIDENCE", "fx_feed_live", f"{ev['run_at'][:10]}_live_run_{a.label or a.server}.json")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, "w") as f:
            json.dump(ev, f, indent=1, sort_keys=True)
            f.write("\n")
        print(ev["verdict"], out, json.dumps({k: ev["compare"][k] for k in ("recorded", "csv_values_in_range", "differ_count", "csv_not_recorded_count")}))
    finally:
        H.close()


if __name__ == "__main__":
    main()
