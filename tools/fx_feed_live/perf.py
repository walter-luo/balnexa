# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-10 performance qualification (PR #99 fourth review N15): timings of the Bank-provenance rule (bnx.fx_bank_quote) where
it is evaluated per quote, on a multi-year synthetic database loaded with the real Bank of Canada Valet data.

Builds the same synthetic household as tools/fx_feed_live/check.py (CAD and USD, one synthetic opening on 2019-06-03, no
household data), runs the Worker's fxFeedTick (tools/fx_feed_live/tick.mjs) until nothing is due (about seven years of the
nine series), and records each tick's wall time. Then measures, on that database:
  - reads: 2,000 calls of bnx.fx_rate_at over pairs with CAD, inverse and cross pairs, on dates spread over the history;
  - the same reads after 500 rows restored without a valid download (restore mode, no trigger), each the newest row of its
    pair and date, so the reader must pass over them (the worst case the rule adds);
  - the rule evaluated over every stored quote once;
  - EXPLAIN (ANALYZE, BUFFERS) of the calendar query and of the reader's query for one recent date.
Writes EVIDENCE/fx_feed_live/<date>_perf_<label>.json. Needs network access to www.bankofcanada.ca and the local test clusters.

    python3 tools/fx_feed_live/perf.py --server pg16
"""
import argparse
import datetime as dt
import json
import os
import random
import re
import subprocess
import sys
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "tests", "py"))
import harness as h                     # noqa: E402
import br_cases_wp2 as W2               # noqa: E402

FIRST_JOURNAL = dt.date(2019, 6, 3)
PAIRS = [("USD", "CAD"), ("CAD", "USD"), ("EUR", "CAD"), ("JPY", "CAD"), ("EUR", "USD"), ("GBP", "JPY"), ("CHF", "AUD")]


def timed_reads(cx, dates, label):
    t0 = time.perf_counter()
    n_ref = 0
    for i, d in enumerate(dates):
        b, q = PAIRS[i % len(PAIRS)]
        r = cx.execute("select bnx.fx_rate_at(%s, %s, %s::date, (select version from bnx.ledger_state))", (b, q, d)).fetchone()[0]
        n_ref += r.get("quality") in ("REFERENCE", "STALE")
    t = time.perf_counter() - t0
    return {"label": label, "reads": len(dates), "with_a_rate": n_ref, "seconds": round(t, 3),
            "ms_per_read": round(1000 * t / len(dates), 3)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", default="pg16")
    ap.add_argument("--label")
    a = ap.parse_args()
    start = dt.datetime.now(dt.timezone.utc)
    ev = {"run_at": start.isoformat(timespec="seconds"), "server": a.label or a.server,
          "note": "Public Bank of Canada Valet data into a local synthetic database; no household data. Builder measurement, "
                  "one run on the cloud container, not a benchmark."}
    fx = {"accounts": {c: {"currency": c, "institution": f"Synthetic Bank {c}", "kind": "bank_deposit"} for c in ("CAD", "USD")}}
    H = W2.world(a.server, fx)
    try:
        W2.apply(H, {"type": "opening", "account": "CAD", "amount": "100.00", "date": FIRST_JOURNAL.isoformat()})
        host = re.search(r"host=(\S+)", h.SERVERS[a.server]).group(1)
        port = re.search(r"port=(\d+)", h.SERVERS[a.server]).group(1)
        env = dict(os.environ, NODE_USE_ENV_PROXY="1", NODE_EXTRA_CA_CERTS=os.environ.get("SSL_CERT_FILE", "/root/.ccr/ca-bundle.crt"))
        p = subprocess.run(["node", os.path.join(ROOT, "tools", "fx_feed_live", "tick.mjs"), host, port, H.br_db, "60"],
                           capture_output=True, text=True, env=env, timeout=1800)
        if p.returncode != 0:
            raise SystemExit(f"tick.mjs failed: {p.stderr[-2000:]}")
        ticks = [json.loads(x) for x in p.stdout.splitlines() if x.startswith("{")]
        prev = start
        ev["ticks"] = []
        for t in ticks:
            at = dt.datetime.fromisoformat(t["at"].replace("Z", "+00:00"))
            r = t["result"]
            ev["ticks"].append({"tick": t["tick"], "reason": r.get("reason"), "outcome": r.get("outcome"), "recorded": r.get("recorded"),
                                "bytes": (t.get("bank") or {}).get("bytes"), "seconds_since_previous": round((at - prev).total_seconds(), 2)})
            prev = at
        if not ticks or ticks[-1]["result"].get("reason") != "UP_TO_DATE":
            raise SystemExit(f"not up to date: {ticks[-1:]}")
        with H.definer() as cx:
            ev["quotes"] = cx.execute("select count(*) from bnx.fx_quote where recorded_by is null").fetchone()[0]
            ev["runs"] = cx.execute("select count(*) from bnx.fx_feed_run").fetchone()[0]
            lo, hi = cx.execute("select min(as_of), max(as_of) from bnx.fx_quote where recorded_by is null").fetchone()
            rnd = random.Random(20261221)
            dates = [lo + dt.timedelta(days=rnd.randrange((hi - lo).days + 1)) for _ in range(2000)]
            ev["reads"] = [timed_reads(cx, dates, "Bank quotes only")]
            # 500 restored rows without a valid download, each the newest of its pair and date
            cx.execute("set bnx.restore_mode = 'on'")
            cx.execute("""insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, recorded_version)
                          select gen_random_uuid(), q.base, 'CAD', q.rate * 1.01, q.as_of, 'BoC Valet', 'REFERENCE',
                                 jsonb_build_object('fx_feed_run', gen_random_uuid()::text, 'series', 'FX' || q.base || 'CAD'),
                                 bnx.next_version()
                            from (select * from bnx.fx_quote where recorded_by is null and base in ('USD', 'EUR', 'JPY', 'GBP', 'CHF', 'AUD')
                                   order by as_of desc, base limit 500) q""")
            cx.execute("reset bnx.restore_mode")
            cx.commit()
            ev["invalid_rows"] = cx.execute("select count(*) from bnx.fx_feed_provenance_problems()").fetchone()[0]
            ev["reads"].append(timed_reads(cx, dates, "with 500 newer invalid rows"))
            recent = [hi - dt.timedelta(days=rnd.randrange(60)) for _ in range(2000)]
            ev["reads"].append(timed_reads(cx, recent, "recent dates (last 60 days) with 500 newer invalid rows"))
            ev["explain_calendar"] = [r[0] for r in cx.execute(
                "explain (analyze, buffers) select distinct q.as_of from bnx.fx_quote q "
                "where q.quote = 'CAD' and q.as_of between %s::date - 30 and %s::date and bnx.fx_bank_quote(q)", (hi, hi))]
            ev["explain_reader"] = [r[0] for r in cx.execute(
                "explain (analyze, buffers) select q2.* from bnx.fx_quote q2 "
                "where ((q2.base = 'USD' and q2.quote = 'CAD') or (q2.base = 'CAD' and q2.quote = 'USD')) and q2.as_of <= %s::date "
                "and q2.quality = 'REFERENCE' order by q2.as_of desc, q2.recorded_version desc, (q2.base <> 'USD'), q2.id desc limit 20",
                (hi,))]
        with H.definer() as cx:
            t0 = time.perf_counter()
            n = cx.execute("select count(*) from bnx.fx_quote q where bnx.fx_bank_quote(q)").fetchone()[0]
            ev["rule_over_all_quotes"] = {"quotes": n, "seconds": round(time.perf_counter() - t0, 3)}
        ev["result"] = "MEASURED"
    finally:
        H.close()
        import psycopg
        with psycopg.connect(h.dsn(a.server, "postgres", "postgres"), autocommit=True) as cx:
            cx.execute(f'drop database if exists "{H.br_db}" with (force)')
    out = os.path.join(ROOT, "EVIDENCE", "fx_feed_live", f"{start.date().isoformat()}_perf_{a.label or a.server}.json")
    with open(out, "w") as f:
        json.dump(ev, f, indent=1)
        f.write("\n")
    print(json.dumps({k: ev[k] for k in ("quotes", "runs", "reads", "rule_over_all_quotes", "invalid_rows")}, indent=1))
    print("tick seconds:", [t["seconds_since_previous"] for t in ev["ticks"]])
    print("\n".join(ev["explain_calendar"][:3] + ev["explain_calendar"][-2:]))
    print("\n".join(ev["explain_reader"][:4] + ev["explain_reader"][-2:]))


if __name__ == "__main__":
    main()
