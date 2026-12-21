# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-10 (BR V2.2) case: the daily Bank of Canada reference rates (BR-ACC-7 as changed, §8 S-38, AT-BR-S38).

The Worker's two database calls are driven here at simulated times with a simulated Valet answer built from the committed
fixture (the Bank's site is not contacted): wrk_fx_feed_due(now) says what to download, wrk_record_fx_feed records the
answer as the Worker passes it (HTTP status, body text unparsed, or a fetch error). Rates are then read through the app
(fin.fx.rate, RP-13 currency position) and a saved converted report is checked. Expected values come only from
tests/oracle/br_oracle.py fx_feed() over the fixture. The Worker's own tick (URL, one GET, failure mapping, opt-in flag) is
the node case UT-FXFEED-01."""
import datetime as dt
import json
from decimal import Decimal

import psycopg

import run_br_acceptance as R
import br_cases_wp2 as W2
import br_cases_wp12 as W12


def _definer_all(H, q, p=None):
    with H.definer() as cx:
        return cx.execute(q, p).fetchall()


def _refused(fn, *a):
    """(primary message, detail) of a refused call; ('ok', None) when it succeeds"""
    try:
        fn(*a)
    except psycopg.Error as e:
        return e.diag.message_primary or type(e).__name__, e.diag.message_detail or None
    return "ok", None


class Valet:
    """The Bank of Canada Valet answer to one request, as the fixture's step says (synthetic)."""
    def __init__(self, F):
        self.F = F

    def honest(self, rq, step):
        valet = {s: dict(m) for s, m in self.F["valet"].items()}
        for s, m in step.get("revise", {}).items():
            valet[s].update(m)
        d0, d1 = dt.date.fromisoformat(rq["start_date"]), dt.date.fromisoformat(rq["end_date"])
        obs, d = [], d0
        while d <= d1:
            k = d.isoformat()
            o = {s: {"v": valet[s][k]} for s in rq["series"] if k in valet.get(s, {})}
            if o:
                o.update({s: {"v": v} for s, v in step.get("extra_series", {}).items()})
                obs.append({"d": k, **o})
            d += dt.timedelta(days=1)
        return {"terms": {"url": "https://www.bankofcanada.ca/terms/"},
                "seriesDetail": {s: {"label": s[2:5] + "/CAD", "description": "synthetic"} for s in rq["series"]}, "observations": obs}

    def worker_input(self, now, rq, step):
        a = step["answer"]
        p = {"now": now, "request": rq}
        if a == "valet":
            return dict(p, http_status=200, body=json.dumps(self.honest(rq, step)))
        if "error" in a:
            return dict(p, error=a["error"])
        if "pad_to" in a:
            b = json.dumps(self.honest(rq, step))
            return dict(p, http_status=a["status"], body=b + " " * (a["pad_to"] - len(b)))
        return dict(p, http_status=a["status"], body=a["raw"] if "raw" in a else json.dumps(a["json"]))


def _flat(x, pre=""):
    """leaf path -> canonical JSON text, so key order never matters and a mismatch names its leaf"""
    if isinstance(x, dict) and x:
        out = {}
        for k, v in x.items():
            out.update(_flat(v, f"{pre}.{k}" if pre else str(k)))
        return out
    return {pre: json.dumps(x, sort_keys=True)}


def _rate(r):
    return {"rate": r["rate"], "quality": r["quality"], "rate_date": r.get("rate_date"), "source": r.get("source")}


@R.case("AT-BR-S38", "feed", "S38_fx_feed.json")
def s38_feed(server, fx, exp):
    """Forward window, backfill to seven days before the first movement, nothing due before 17:00 Toronto or at a weekend,
    a rerun records nothing new, every malformed or failed answer records nothing with its reason, the third failure for a
    date raises one Owner notice, a day without publication is retried, an unsupported currency is named once, a revision
    is recorded as one, rates are read settlement > reference (carried over weekends and holidays) > through CAD, positions
    convert at the report date, and a saved converted report is changed only by a rate dated on or before it."""
    want = exp["fx_feed"]
    F = fx["fx_feed"]
    V = Valet(F)
    H = W2.world(server, fx)
    act = {"steps": {}, "saved_report": {}}
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        snap = None
        for step in F["steps"]:
            now = step["now"]
            if "unsupported_account" in step:
                u = step["unsupported_account"]          # a currency Balnexa knows and the Bank does not publish (synthetic setup)
                with H.definer() as cx:
                    cx.execute("insert into bnx.currency values (%s, %s) on conflict do nothing", (u["currency"], u["minor_units"]))
                    cx.commit()
                H.cmd(H.owner, "create_account", kind="bank_deposit", **H.inst("Synthetic Bank Four"), label="Synthetic unsupported",
                      currencies=[u["currency"]])
            if "save_report" in step:
                snap = H.cmd(H.owner, "create_report_snapshot", **step["save_report"])["snapshot_id"]
                continue
            if "settlement" in step:
                s = step["settlement"]
                H.cmd(H.owner, "record_fx_quote", base=s["base"], quote=s["quote"], as_of=s["as_of"], rate=s["rate"],
                      quality="EVIDENCED_SETTLEMENT", source=s["source"], evidence_ref={"doc": "synthetic-conversion-advice"})
                continue
            if step.get("check") == "saved_report":
                st = H.q(H.owner, "snapshot_status", snapshot_id=snap)
                act["saved_report"][step["name"]] = {"status": st["status"], "reasons": sorted(st.get("reasons") or [])}
                continue
            if step.get("check") == "rates":
                continue
            due = H.worker.call("wrk_fx_feed_due", {"now": now})
            rq = due.get("request")
            if "request" in step:
                rq = dict(step["request"], expected_date=(due.get("request") or due)["expected_date"])
            run = None
            if rq is not None:
                r = H.worker.call("wrk_record_fx_feed", V.worker_input(now, rq, step))
                run = ({"outcome": r["outcome"], "reason": r["reason"], "alerted": r["alerted"]} if r["outcome"] == "FAILED" else
                       {"outcome": r["outcome"], "recorded": r["recorded"], "revised": r["revised"], "covered_to": r["covered_to"]})
            act["steps"][step["name"]] = {"due": due["due"], "reason": due["reason"], "request": due.get("request"),
                                          "unsupported": due["unsupported"], "run": run}
        n_runs = _definer_all(H, "select count(*), count(*) filter (where outcome = 'FAILED') from bnx.fx_feed_run")[0]
        act["refused"] = {}
        for x in F["refused_requests"]:
            m, d = _refused(H.worker.call, "wrk_record_fx_feed", {"now": x["now"], "request": x["request"], "http_status": 200,
                                                                  "body": json.dumps({"observations": []})})
            act["refused"][x["name"]] = d if m == "VALIDATION_FAILED" else f"{m} {d}"
        act["rates"] = {n: _rate(H.q(H.owner, "fx_rate", **q)) for n, q in F["rates"].items()}
        act["positions"] = {}
        for p in F["positions"]:
            rep = H.q(H.owner, "rp13_currency_position", as_of=p["as_of"], reporting_currency=p["reporting_currency"])
            for x in rep["positions"]:
                if x["currency"] in {a["currency"] for a in fx["accounts"].values()}:
                    act["positions"][f"{p['as_of']} {p['reporting_currency']} {x['currency']}"] = {
                        "known_net": f"{Decimal(x['known_net']):.2f}", "rate": x["rate"], "quality": x["rate_quality"],
                        "rate_date": x["rate_date"], "source": x["rate_source"], "value": x["value"]}
        act["expected_dates"] = {s: str(_definer_all(H, "select bnx.fx_feed_expected_date(%s::timestamptz)", (s,))[0][0])
                                 for s in F["expected_dates"]}
        act["quotes"] = sorted(f"{b} {d} {r}" for b, d, r in _definer_all(
            H, "select base, as_of::text, trim_scale(rate)::text from bnx.fx_quote where source = 'BoC Valet' and quality = 'REFERENCE'"
               " and quote = 'CAD' and recorded_by is null and evidence_ref ? 'fx_feed_run'"))
        act["notices"] = {"FX_FEED_FAILED": [r[0] for r in _definer_all(
                              H, "select (minimal_metadata->>'count')::int from bnx_intake.notification "
                                 "where minimal_metadata->>'kind' = 'FX_FEED_FAILED' order by created_at")],
                          "FX_FEED_UNSUPPORTED": [r[0] for r in _definer_all(
                              H, "select minimal_metadata->>'record_key' from bnx_intake.notification "
                                 "where minimal_metadata->>'kind' = 'FX_FEED_UNSUPPORTED' order by created_at")]}
        act["runs"] = {"total": n_runs[0], "failed": n_runs[1]}
        e_flat, a_flat = _flat(want), _flat({k: act.get(k) for k in want})
        keys = sorted(set(e_flat) | set(a_flat))
        R.compare({k: e_flat.get(k) for k in keys}, a_flat, keys)
        # negative and structural checks beyond the oracle
        neg = {}
        neg["app role cannot ask what is due"] = _refused(H.app.call, "wrk_fx_feed_due", {"now": F["steps"][0]["now"]})[0]
        neg["app role cannot record a download"] = _refused(H.app.call, "wrk_record_fx_feed", {"now": F["steps"][0]["now"]})[0]
        neg["unknown input key"] = _refused(H.worker.call, "wrk_fx_feed_due", {"now": F["steps"][0]["now"], "force": True})[0]
        neg["a quote without a recorder must come from a download"] = _refused(lambda: _definer_all(
            H, "insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, recorded_version) "
               "values (gen_random_uuid(), 'USD', 'CAD', 1.3, '2026-02-18', 'Synthetic', 'REFERENCE', 1)"))[0]
        neg["download runs are append-only"] = _refused(lambda: _definer_all(H, "update bnx.fx_feed_run set reason = 'X'"))[0]
        log = _definer_all(H, "select count(*), count(*) filter (where length(line) between 10 and 500 and line like '%%| FX_FEED |%%Bank of Canada FX%%') from bnx.oplog_line "
                              "where source_kind = 'FX_FEED'")[0]
        neg["one operating-log line per run"] = [log[0], log[1]] == [n_runs[0], n_runs[0]]
        quoted_ids = _definer_all(H, "select count(*) from bnx.fx_quote q where q.source = 'BoC Valet' and not exists "
                                     "(select 1 from bnx.fx_feed_run r where r.run_id = (q.evidence_ref->>'fx_feed_run')::uuid "
                                     "and r.outcome = 'RECORDED')")[0][0]
        neg["every quote names its recorded run"] = quoted_ids == 0
        bad = [k for k, v in neg.items() if v in ("ok", False)]
        if bad:
            raise R.Mismatch(f"negative checks failed: {bad}: {neg}")
        return {"expected": e_flat, "actual": a_flat, "negative": neg, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S38", "worker")
def s38_worker(server, fx, exp):
    """The Worker's tick: the Valet URL from a request (and refusal of a malformed one), nothing fetched when nothing is due,
    one GET when due with the body passed unparsed, every fetch failure mapped to its reason, a malformed due answer never
    fetched, a database failure reported, and the tick off unless BNX_FX_FEED = "on" and only on the backstop tick."""
    r = W12.node_run(server, W12.ROOT, ["tests/blackbox/unit.test.mjs"], "^UT-FXFEED-01 ", ["apps/worker/node_modules"])
    if r.get("status") == "NOT_TESTED":
        return r
    if len(r["passed"]) != 1:
        raise R.Mismatch(f"expected one node case, got {r['passed']}")
    return {"expected": {"node_cases": ["UT-FXFEED-01"]}, "actual": {"node_cases": [n.split(" ")[0] for n in r["passed"]]},
            "negative": {}}
