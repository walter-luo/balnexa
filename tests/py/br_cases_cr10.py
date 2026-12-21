# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-10 (BR V2.2) case: the daily Bank of Canada reference rates (BR-ACC-7 as changed, §8 S-38, AT-BR-S38).

The Worker's two database calls are driven here at simulated times with a simulated Valet answer built from the committed
fixture (the Bank's site is not contacted): wrk_fx_feed_due(now) claims what to download, wrk_record_fx_feed records the
answer as the Worker passes it (HTTP status, body text unparsed, or a fetch error) against that claim. Rates are then read
through the app (fin.fx.rate, RP-13 currency position) and saved converted reports are checked. Expected values come only from
tests/oracle/br_oracle.py fx_feed() over the fixture, whose worked values the fixture states by hand ("literal"). The mutation
leaf changes one rule of the database at a time and shows the case notices it. The Worker's own tick (URL, one GET, streamed
byte limit, failure mapping, opt-in flag, an older schema) is the node case UT-FXFEED-01; live Valet data is
EVIDENCE/fx_feed_live/."""
import datetime as dt
import json
import os
import sys
import threading
import time
from decimal import Decimal

import psycopg

import harness as h
import run_br_acceptance as R
import br_cases_wp2 as W2
import br_cases_wp12 as W12

sys.path.insert(0, os.path.join(h.ROOT, "apps", "executor"))
from bnx_exec import restore as EXEC_RESTORE  # noqa: E402


def _definer_all(H, q, p=None):
    with H.definer() as cx:
        return cx.execute(q, p).fetchall()


def _definer_exec(H, q, p=None):
    with H.definer() as cx:
        cx.execute(q, p)
        cx.commit()


def _expect(detail, fn, *a, **kw):
    """True when the call is refused with this detail, else what happened"""
    m, d = _refused(fn, *a, **kw)
    return True if d == detail else f"refused: {m} {d}" if m != "ok" else "ok"


def _refused(fn, *a, **kw):
    """(primary message, detail) of a refused call; ('ok', None) when it succeeds"""
    try:
        fn(*a, **kw)
    except psycopg.Error as e:
        return e.diag.message_primary or type(e).__name__, e.diag.message_detail or None
    return "ok", None


class Valet:
    """The Bank of Canada Valet answer to one request, as the fixture's step says (synthetic; the live shape is in
    EVIDENCE/fx_feed_live/)."""
    def __init__(self, F):
        self.F = F

    def honest(self, rq, step):
        valet = {s: dict(m) for s, m in self.F["valet"].items()}
        for s, m in step.get("revise", {}).items():
            valet[s].update(m)
        d0, d1 = dt.date.fromisoformat(rq["start_date"]), dt.date.fromisoformat(rq["end_date"])
        stop = step.get("withhold_from")
        obs, d = [], d0
        while d <= d1:
            k = d.isoformat()
            o = {s: {"v": valet[s][k]} for s in rq["series"] if k in valet.get(s, {}) and (stop is None or k < stop)
                 and k not in step.get("late", {}).get(s, [])}
            if not o and stop is not None and k >= stop and d.isoweekday() <= 5 and step.get("date_only"):
                obs.append({"d": k})                      # a date listed without any rate
            if o:
                o.update({s: {"v": v} for s, v in step.get("extra_series", {}).items()})
                obs.append({"d": k, **o})
            d += dt.timedelta(days=1)
        det = {s: {"label": s[2:5] + "/CAD", "description": "synthetic", "dimension": {"key": "d", "name": "Date"},
                   "metadata": {"unit": step.get("unit", {}).get(s, "Canadian dollars per " + self.F["unit_names"][s[2:5]])}}
               for s in rq["series"] if s != step.get("drop_detail")}
        return {"terms": {"url": "https://www.bankofcanada.ca/terms/"}, "seriesDetail": det, "observations": obs,
                **step.get("add_top", {})}

    def worker_input(self, now, rq, step):
        a = step["answer"]
        p = {"now": now, "request": rq}
        if a == "valet":
            return dict(p, http_status=200, body=json.dumps(self.honest(rq, step)))
        if "error" in a:
            return dict(p, error=a["error"])
        if "pad_to" in a:
            b = json.dumps(self.honest(rq, step))
            return dict(p, http_status=a["status"], body=b + " " * (a["pad_to"] - len(b.encode())))
        if "observations" in a:
            return dict(p, http_status=a["status"], body=json.dumps(dict(self.honest(rq, {}), observations=a["observations"])))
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


def _rq(r):
    """a claimed request without its claim id (random)"""
    return None if r is None else {k: v for k, v in r.items() if k != "claim_id"}


def _run(r):
    if r["outcome"] == "FAILED":
        return {"outcome": r["outcome"], "reason": r["reason"], "alerted": r["alerted"], "failures_in_a_row": r["failures_in_a_row"]}
    return {"outcome": r["outcome"], "recorded": r["recorded"], "revised": r["revised"], "gaps": r["gaps"],
            "covered_to": r["covered_to"], "coverage": r["coverage"]}


def _state(H):
    return _definer_all(H, "select (select version from bnx.ledger_state), (select count(*) from bnx.fx_quote), "
                           "(select count(*) from bnx.fx_feed_coverage)")[0]


def _two_ticks(H, now):
    """two workers ask at once: the first holds its transaction open; the second must wait for it and then find its claim"""
    a = psycopg.connect(h.dsn(H.worker.server, "bnx_worker", H.br_db))
    res = {}
    try:
        first = a.execute("select bnx.wrk_fx_feed_due(%s::jsonb)", [json.dumps({"now": now})]).fetchone()[0]

        def second():
            with psycopg.connect(h.dsn(H.worker.server, "bnx_worker", H.br_db), autocommit=True) as b:
                res["r"] = b.execute("select bnx.wrk_fx_feed_due(%s::jsonb)", [json.dumps({"now": now})]).fetchone()[0]
        t = threading.Thread(target=second)
        t.start()
        time.sleep(1.5)
        waited = t.is_alive()
        a.commit()
        t.join(60)
    finally:
        a.close()
    return first, res.get("r"), waited


def _notices(H, kind, fmt):
    return [fmt(m) for (m,) in _definer_all(H, "select minimal_metadata from bnx_intake.notification "
                                               "where minimal_metadata->>'kind' = %s order by created_at, id", (kind,))]


def _claim(H, at, request, minutes=10):
    """a claim made by hand (as wrk_fx_feed_due would): the request's own checks are then the only ones left"""
    cid = _definer_all(H, "select gen_random_uuid()::text")[0][0]
    rq = dict(request, claim_id=cid)
    with H.definer() as cx:
        cx.execute("insert into bnx.fx_feed_claim(claim_id, at, expires_at, reason, request) values (%s, %s, %s::timestamptz + "
                   "make_interval(mins => %s), 'FORWARD', %s::jsonb)", (cid, at, at, minutes, json.dumps(rq)))
        cx.commit()
    return rq


def scenario(server, fx, H):
    """run the fixture's steps; -> (actual tree, facts the negative checks need)"""
    F = fx["fx_feed"]
    V = Valet(F)
    act = {"steps": {}, "saved_report": {}}
    facts = {"failed_changed": [], "waited": None, "last_request": None, "restored": set()}
    for e in fx["events"]:
        W2.apply(H, e)
    snaps = {}
    for step in F["steps"]:
        now, name = step["now"], step["name"]
        if "unsupported_account" in step:
            u = step["unsupported_account"]              # a currency Balnexa knows and the Bank does not publish (synthetic setup)
            with H.definer() as cx:
                cx.execute("insert into bnx.currency values (%s, %s) on conflict do nothing", (u["currency"], u["minor_units"]))
                cx.commit()
            H.cmd(H.owner, "create_account", kind="bank_deposit", **H.inst("Synthetic Bank Four"), label="Synthetic unsupported",
                  currencies=[u["currency"]])
        if "save_report" in step:
            snaps[name] = H.cmd(H.owner, "create_report_snapshot", **step["save_report"])["snapshot_id"]
            continue
        if "legacy_snapshot" in step:
            # with_result: as the 9075/9076 save path stored it (the raw as_of parameter in the filters, the result and its
            # params kept: fourth review N13); otherwise a report saved before 9075 (no as-of date, no result)
            L = step["legacy_snapshot"]
            filt, arg = (("jsonb_set(coalesce(s.filters, '{}'), '{as_of}', to_jsonb(%s::text))", (L["as_of"],))
                         if L.get("with_result") else ("coalesce(s.filters, '{}') - 'as_of'", ()))
            with H.definer() as cx:
                snaps[name] = cx.execute(
                    "insert into bnx.report_snapshot select (jsonb_populate_record(null::bnx.report_snapshot, to_jsonb(s) || "
                    f"jsonb_build_object('id', gen_random_uuid(), 'filters', {filt}, 'created_at', %s::text, "
                    "'ledger_version', (select version from bnx.ledger_state)))).* from bnx.report_snapshot s where s.id = %s "
                    "returning id::text", arg + (L["created_at"], snaps[L["from"]])).fetchone()[0]
                if L.get("with_result"):
                    cx.execute("insert into bnx.report_snapshot_result select %s::uuid, r.params, r.result, r.result_sha256, "
                               "r.depends_on, r.recorded_version from bnx.report_snapshot_result r where r.snapshot_id = %s",
                               (snaps[name], snaps[L["from"]]))
                cx.commit()
            continue
        if "missing_marker" in step:                     # a holiday marker the Owner records (quality MISSING, no rate)
            for m in step["missing_marker"]:
                H.cmd(H.owner, "record_fx_quote", base=m["base"], quote=m["quote"], as_of=m["as_of"], quality="MISSING",
                      source=m["source"])
            continue
        if "settlement" in step:
            s = step["settlement"]
            H.cmd(H.owner, "record_fx_quote", base=s["base"], quote=s["quote"], as_of=s["as_of"], rate=s["rate"],
                  quality="EVIDENCED_SETTLEMENT", source=s["source"], evidence_ref={"doc": "synthetic-conversion-advice"})
            continue
        if "override" in step:
            H.cmd(H.owner, "fx_override", **step["override"])
            continue
        if "reference" in step:                          # typed by the Owner: refused (Owner decision 2026-12-21)
            for q in step["reference"]:
                m, d = _refused(H.cmd, H.owner, "record_fx_quote", None, base=q["base"], quote=q["quote"], as_of=q["as_of"],
                                rate=q["rate"], quality="REFERENCE", source=q["source"])
                act.setdefault("owner_reference", {})[f"{q['base']}->{q['quote']} {q['as_of']}"] = d if m == "VALIDATION_FAILED" else f"{m} {d}"
            continue
        if "typed_reference" in step:                    # stored by the command of an earlier release (before 9090), as it stored them
            for q in step["typed_reference"]:
                _definer_exec(H, "insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, journal_id, "
                                 "recorded_by, recorded_version) values (gen_random_uuid(), %s, %s, %s, %s, %s, 'REFERENCE', null, null, "
                                 "(select m.id from bnx.member m where m.role = 'owner'), bnx.next_version())",
                              (q["base"], q["quote"], q["rate"], q["as_of"], q["source"]))
            continue
        if "restored_quote" in step:                     # loaded by a restore (no trigger) naming no valid download (review N9)
            first = _definer_all(H, "select run_id::text from bnx.fx_feed_run where outcome = 'RECORDED' order by at limit 1")[0][0]
            with H.definer() as cx:
                cx.execute("set bnx.restore_mode = 'on'")
                for q in step["restored_quote"]:
                    run = first if q["run"] == "the first recorded run" else q["run"]
                    facts["restored"].add(cx.execute(
                        "insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, recorded_version) "
                        "values (gen_random_uuid(), %s, 'CAD', %s, %s, 'BoC Valet', 'REFERENCE', jsonb_build_object('fx_feed_run', "
                        "%s::text, 'series', 'FX' || %s || 'CAD'), bnx.next_version()) returning id::text",
                        (q["base"], q["rate"], q["as_of"], run, q["base"])).fetchone()[0])
                cx.commit()
            continue
        if step.get("check") == "saved_report":
            st = H.q(H.owner, "snapshot_status", snapshot_id=snaps[step["snapshot"]])
            act["saved_report"][name] = {"status": st["status"], "reasons": sorted(st.get("reasons") or []),
                                         "as_of": _definer_all(H, "select filters->>'as_of' from bnx.report_snapshot where id = %s",
                                                               (snaps[step["snapshot"]],))[0][0]}
            continue
        if step.get("concurrent"):
            first, second, facts["waited"] = _two_ticks(H, now)
            act["steps"][name] = {k: {"due": r["due"], "reason": r["reason"], "request": _rq(r.get("request"))}
                                  for k, r in (("first", first), ("second", second))}
            continue
        due = H.worker.call("wrk_fx_feed_due", {"now": now})
        run = None
        if due["due"]:
            before = _state(H)
            r = H.worker.call("wrk_record_fx_feed", V.worker_input(now, due["request"], step))
            if r["outcome"] == "FAILED" and _state(H) != before:
                facts["failed_changed"].append(name)
            run = _run(r)
            facts["last_request"] = (now, due["request"])
        act["steps"][name] = {"due": due["due"], "reason": due["reason"], "request": _rq(due.get("request")),
                              "unsupported": due["unsupported"], "run": run}
    act["rates"] = {n: _rate(H.q(H.owner, "fx_rate", **q)) for n, q in F["rates"].items()}
    act["reference_basis"] = {n: {k: b.get(k) for k in ("rate", "quality", "rate_date")} for n, b in (
        (n, _definer_all(H, "select bnx.fx_basis_at(%s, %s, %s::date, (select version from bnx.ledger_state), 'reference')",
                         (q["base"], q["quote"], q["date"]))[0][0]) for n, q in F.get("reference_basis", {}).items())}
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
    act["quotes"] = sorted(f"{b} {d} {r}" for b, d, r in _definer_all(           # the Bank's quotes, by the one rule (review N8)
        H, "select q.base, q.as_of::text, trim_scale(q.rate)::text from bnx.fx_quote q where bnx.fx_bank_quote(q)"))
    act["provenance"] = sorted(f"{b} {d} {p}" for b, d, p in _definer_all(
        H, "select q.base, q.as_of::text, x.problem from bnx.fx_feed_provenance_problems() x join bnx.fx_quote q on q.id = x.quote_id"))
    act["coverage"] = {s: {"covered_from": str(f), "covered_to": str(t)} for s, f, t in _definer_all(
        H, "select series, covered_from, covered_to from bnx.fx_feed_covered() order by series")}
    act["notices"] = {
        "FX_FEED_FAILED": _notices(H, "FX_FEED_FAILED", lambda m: int(m["count"])),
        "FX_FEED_UNSUPPORTED": _notices(H, "FX_FEED_UNSUPPORTED", lambda m: m["record_key"]),
        "FX_FEED_HISTORY_UNAVAILABLE": _notices(H, "FX_FEED_HISTORY_UNAVAILABLE", lambda m: f"{m['record_key']}:{m['document_date']}"),
        "FX_FEED_BEHIND": _notices(H, "FX_FEED_BEHIND", lambda m: f"{m['record_key']} {m['count']}"),
        "FX_FEED_SERIES_GAP": _notices(H, "FX_FEED_SERIES_GAP", lambda m: f"{m['record_key']} {m['document_date']} {m['count']}")}
    n = _definer_all(H, "select count(*), count(*) filter (where outcome = 'FAILED'), (select count(*) from bnx.fx_feed_claim) "
                        "from bnx.fx_feed_run")[0]
    act["runs"], act["claims"] = {"total": n[0], "failed": n[1]}, n[2]
    act["refused"] = {}
    for x in F["refused_requests"]:
        rq = _claim(H, x["now"], x["request"])
        m, d = _refused(H.worker.call, "wrk_record_fx_feed", {"now": x["now"], "request": rq, "http_status": 200,
                                                              "body": json.dumps({"observations": []})})
        act["refused"][x["name"]] = "accepted" if m == "ok" else d if m == "VALIDATION_FAILED" else f"{m} {d}"
    return act, facts


@R.case("AT-BR-S38", "feed", "S38_fx_feed.json")
def s38_feed(server, fx, exp):
    """Forward window over every Bank series of a known currency (a report in any of them converts, saved or not), backfill
    to seven days before the first journal, nothing due before 17:00 Toronto or at a weekend, two ticks at once claim once, a
    rerun of known rates records nothing new, every malformed or failed answer records nothing with its reason, the third
    failure in a row raises one Owner notice, days after the last publication stay uncovered and are requested again, four
    weekdays without a publication fail the run across daily requests (PUBLICATION_GAP) and the series behind are named, a
    late series is requested again, a series gap is named and carried over, an unsupported currency is named once, a
    revision is recorded as one, the Owner cannot type a reference rate and a typed one stored before this release is never
    read (Owner decision 2026-12-21), rates are read override > settlement > the Bank's quote (other pairs only through CAD),
    positions convert at the report date, and a saved converted report is changed only by a rate dated on or before it (or
    before its creation date). Negative assertions: claim expiry, clock and newer claim (review N2), the quote's run, date
    and version (review N3), restored rows checked by bnx.fx_feed_provenance_problems and never read."""
    want = exp["fx_feed"]
    F = fx["fx_feed"]
    H = W2.world(server, fx)
    try:
        act, facts = scenario(server, fx, H)
        e_flat, a_flat = _flat(want), _flat({k: act.get(k) for k in want})
        keys = sorted(set(e_flat) | set(a_flat))
        R.compare({k: e_flat.get(k) for k in keys}, a_flat, keys)
        neg = negatives(H, F, facts)
        bad = [k for k, v in neg.items() if v in ("ok", False) or str(v).startswith("refused: ")]
        if bad:
            raise R.Mismatch(f"negative checks failed: {bad}: {neg}")
        return {"expected": e_flat, "actual": a_flat, "negative": neg, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


def negatives(H, F, facts):
    """refusals and structure beyond the oracle"""
    V = Valet(F)
    t0 = F["steps"][0]["now"]
    neg = {"a failed run records no quote, coverage or version": facts["failed_changed"] == [],
           "the second of two ticks at once waits for the first": facts["waited"] is True}
    neg["app role cannot ask what is due"] = _refused(H.app.call, "wrk_fx_feed_due", {"now": t0})[0]
    neg["app role cannot record a download"] = _refused(H.app.call, "wrk_record_fx_feed", {"now": t0})[0]
    neg["unknown input key"] = _refused(H.worker.call, "wrk_fx_feed_due", {"now": t0, "force": True})[0]
    now, last = facts["last_request"]
    body = {"http_status": 200, "body": json.dumps({"observations": []})}
    ok = {"end_date": "2026-03-04", "expected_date": "2026-03-04", "series": ["FXUSDCAD"], "start_date": "2026-03-04"}
    late = "2026-03-04T23:00:00Z"
    neg["a replayed claim"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed", dict(body, now=now, request=last))
    neg["no claim"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed", dict(body, now=late, request=ok))
    neg["an unknown request key"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed",
                                             dict(body, now=late, request=dict(_claim(H, late, ok), force=True)))
    neg["a series that is not text"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed",
                                                dict(body, now=late, request=dict(_claim(H, late, ok), series=["FXUSDCAD", 1])))
    other = _claim(H, late, ok)
    neg["a request other than its claim"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed",
                                                     dict(body, now=late, request=dict(other, series=["FXEURCAD", "FXUSDCAD"])))
    expired = _claim(H, "2026-03-04T22:45:00Z", ok)
    neg["an expired claim"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed", dict(body, now=late, request=expired))
    r = H.worker.call("wrk_record_fx_feed", dict(V.worker_input(late, _claim(H, late, ok), {"answer": "valet"})))
    neg["a claim within its time records"] = r["outcome"] == "NO_NEW_DATA"
    # review N2: the lease ends at expires_at (exclusive, as for wrk_fx_feed_due), at ten minutes of the database's own clock
    # whatever time the caller states, and when a newer claim exists
    t1, t2 = "2026-03-04T23:10:00Z", "2026-03-04T23:20:00Z"
    neg["a record at its claim's exact expiry"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed",
                                                          dict(body, now=t2, request=_claim(H, t1, ok)))
    k1 = _claim(H, "2026-03-04T23:41:00Z", ok)
    with H.definer() as cx:                     # a claim the database made eleven minutes ago (its stated time is still open)
        cid = cx.execute("select gen_random_uuid()::text").fetchone()[0]
        cx.execute("insert into bnx.fx_feed_claim(claim_id, at, expires_at, reason, request, clock) values (%s, %s, %s::timestamptz + "
                   "interval '10 minutes', 'FORWARD', %s::jsonb, clock_timestamp() - interval '11 minutes')",
                   (cid, "2026-03-04T23:42:00Z", "2026-03-04T23:42:00Z", json.dumps(dict(ok, claim_id=cid))))
        cx.commit()
    neg["a claim older than ten minutes of the database's clock"] = _expect(
        "REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed", dict(body, now="2026-03-04T23:43:00Z", request=dict(ok, claim_id=cid)))
    neg["a claim followed by a newer one"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed",
                                                     dict(body, now="2026-03-04T23:43:00Z", request=k1))
    k2 = _claim(H, "2026-03-04T23:44:00Z", ok)
    r = H.worker.call("wrk_record_fx_feed", dict(V.worker_input("2026-03-04T23:53:59Z", k2, {"answer": "valet"})))
    neg["control: the newest claim records one second before its expiry"] = r["outcome"] == "NO_NEW_DATA"
    neg["a quote without a recorder must come from a download"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(
        H, "insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, recorded_version) "
           "values (gen_random_uuid(), 'USD', 'CAD', 1.3, '2026-02-25', 'Synthetic', 'REFERENCE', 1)"))
    ins = ("insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, recorded_version) values "
           "(gen_random_uuid(), %s::text, 'CAD', 1.3, %s::date, 'BoC Valet', 'REFERENCE', jsonb_build_object('fx_feed_run', %s::uuid, "
           "'series', %s::text), coalesce((select r.recorded_version from bnx.fx_feed_run r where r.run_id = %s::uuid), "
           "(select version from bnx.ledger_state)) + %s)")
    nil = "00000000-0000-4000-8000-000000000000"
    failed = _definer_all(H, "select run_id::text from bnx.fx_feed_run where outcome = 'FAILED' order by at limit 1")[0][0]
    # a RECORDED run that did not ask for GBP: a claim made by hand, recorded with the Valet answer (USD only)
    one = {"end_date": "2026-03-04", "expected_date": "2026-03-04", "series": ["FXUSDCAD"], "start_date": "2026-02-27"}
    rq1 = _claim(H, "2026-03-04T23:55:00Z", one)
    r1 = H.worker.call("wrk_record_fx_feed", dict(V.worker_input("2026-03-04T23:55:30Z", rq1,
                                                                 {"answer": "valet", "revise": {"FXUSDCAD": {"2026-03-03": "1.3714"}}})))
    run1 = r1["run_id"]
    neg["a run of the USD series only records a revision"] = r1["outcome"] == "RECORDED" and r1["revised"] == 1
    neg["a quote naming no run"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(H, ins, ("USD", "2026-03-03", nil, "FXUSDCAD", nil, 0)))
    neg["a quote naming a failed run"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(
        H, ins, ("USD", "2026-03-03", failed, "FXUSDCAD", failed, 0)))
    neg["a quote of a series its run did not ask for"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(
        H, ins, ("GBP", "2026-03-03", run1, "FXGBPCAD", run1, 0)))
    neg["a quote named by another series"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(
        H, ins, ("EUR", "2026-03-03", run1, "FXUSDCAD", run1, 0)))
    # review N3: the quote's date lies inside its run's request, and its version is the run's
    neg["a quote dated before its run's request"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(
        H, ins, ("USD", "2026-02-26", run1, "FXUSDCAD", run1, 0)))
    neg["a quote dated after its run's request"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(
        H, ins, ("USD", "2026-03-05", run1, "FXUSDCAD", run1, 0)))
    neg["a quote of another version than its run"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(
        H, ins, ("USD", "2026-03-03", run1, "FXUSDCAD", run1, 1)))
    neg["an Owner's quote naming a run"] = _expect("FX_FEED_RUN_REFERENCE", H.cmd, H.owner, "record_fx_quote", None, base="USD",
                                                   quote="CAD", as_of="2026-03-03", rate="1.3714", quality="EVIDENCED_SETTLEMENT",
                                                   source="Synthetic statement", evidence_ref={"fx_feed_run": run1, "series": "FXUSDCAD"})
    ctl = _refused(lambda: _definer_exec(H, ins, ("USD", "2026-02-27", run1, "FXUSDCAD", run1, 0)))
    neg["control: a quote naming its own run and series, dated inside its request"] = ctl == ("ok", None) or f"refused: {ctl}"
    for t in ("fx_feed_series", "fx_feed_claim", "fx_feed_run", "fx_feed_coverage"):
        neg[f"{t} is append-only"] = _refused(lambda: _definer_exec(H, f"update bnx.{t} set series = series" if t != "fx_feed_claim"
                                                                  else "update bnx.fx_feed_claim set reason = reason"))[0]
    with H.definer() as cx:                     # 30 claims in the last 24 hours (expired, answered or not): no 31st
        cx.execute("insert into bnx.fx_feed_claim(claim_id, at, expires_at, reason, request) select gen_random_uuid(), "
                   "'2026-03-05T22:00:00Z'::timestamptz - make_interval(mins => 20 * g), '2026-03-05T22:00:00Z'::timestamptz - "
                   "make_interval(mins => 20 * g - 10), 'FORWARD', '{}' from generate_series(1, 30) g")
        cx.commit()
    neg["daily claim limit"] = H.worker.call("wrk_fx_feed_due", {"now": "2026-03-05T22:30:00Z"})["reason"] == "DAILY_LIMIT"
    # a day later, with rates due: an open claim makes a tick wait until its expiry, not at it (expiry exclusive, review N2)
    _claim(H, "2026-03-06T22:30:00Z", {"end_date": "2026-03-06", "expected_date": "2026-03-06", "series": ["FXUSDCAD"],
                                       "start_date": "2026-03-05"})
    neg["a tick one second before an open claim's expiry waits"] = H.worker.call(
        "wrk_fx_feed_due", {"now": "2026-03-06T22:39:59Z"})["reason"] == "IN_PROGRESS"
    neg["a tick at an open claim's exact expiry claims"] = H.worker.call(
        "wrk_fx_feed_due", {"now": "2026-03-06T22:40:00Z"})["reason"] == "FORWARD"
    log = _definer_all(H, "select count(*), count(*) filter (where length(line) between 10 and 500 and line like '%%| FX_FEED |%%Bank of Canada FX%%'), "
                          "(select count(*) from bnx.fx_feed_run) from bnx.oplog_line where source_kind = 'FX_FEED'")[0]
    neg["one operating-log line per run"] = log[0] == log[1] == log[2]
    neg["every quote a download recorded is the Bank's by the rule"] = _definer_all(
        H, "select count(*) from bnx.fx_quote q join bnx.fx_feed_run r on r.run_id::text = q.evidence_ref->>'fx_feed_run' "
           "and r.recorded_version = q.recorded_version where q.recorded_by is null and not bnx.fx_bank_quote(q)")[0][0] == 0
    neg["the provenance check names exactly the restored rows of the scenario"] = {p for (p,) in _definer_all(
        H, "select quote_id::text from bnx.fx_feed_provenance_problems()")} == facts["restored"] and len(facts["restored"]) == 3
    # re-review N9: the Executor's restore and restore drill run the same check after loading, and fail on any row it names
    class Target:
        def dsn(self, role):
            return h.dsn(H.server, role, H.br_db)
    pc = EXEC_RESTORE.post_checks(Target())
    neg["the restore post-check counts the restored rows and fails the restore (FX_PROVENANCE)"] = (
        pc["fx_provenance_problems"] == 3 and EXEC_RESTORE.post_check_failure(pc) == "FX_PROVENANCE")
    neg["control: the post-check passes when every stored quote keeps the rule"] = EXEC_RESTORE.post_check_failure(
        dict(pc, fx_provenance_problems=0)) is None
    # a restore loads rows without the trigger (review N3): the same rule over the stored rows names what it would refuse, and
    # neither row is ever read (Owner decision 2026-12-21): a direct non-CAD quote, and a typed reference quote naming a run
    before = {k: H.q(H.owner, "fx_rate", **q) for k, q in (("EUR->USD", dict(base="EUR", quote="USD", date="2026-03-05")),
                                                          ("USD->CAD", dict(base="USD", quote="CAD", date="2026-03-05")))}
    with H.definer() as cx:
        cx.execute("set bnx.restore_mode = 'on'")
        cx.execute("insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, recorded_version) values "
                   "(gen_random_uuid(), 'EUR', 'USD', 9.9, '2026-03-05', 'BoC Valet', 'REFERENCE', jsonb_build_object('fx_feed_run', "
                   "%s::uuid, 'series', 'FXEURCAD'), (select version from bnx.ledger_state))", (run1,))
        cx.execute("insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, recorded_by, recorded_version) "
                   "values (gen_random_uuid(), 'USD', 'CAD', 9.9, '2026-03-05', 'Synthetic bank board', 'REFERENCE', "
                   "jsonb_build_object('fx_feed_run', %s::uuid), (select m.id from bnx.member m where m.role = 'owner'), "
                   "(select version from bnx.ledger_state))", (run1,))
        cx.commit()
    neg["after a restore: the stored rows the rule refuses"] = sorted(p for (p,) in _definer_all(
        H, "select problem from bnx.fx_feed_provenance_problems()")) == ["MEMBER_QUOTE_NAMES_RUN"] + ["RUN_REFERENCE_INVALID"] * 4
    after = {k: H.q(H.owner, "fx_rate", **q) for k, q in (("EUR->USD", dict(base="EUR", quote="USD", date="2026-03-05")),
                                                         ("USD->CAD", dict(base="USD", quote="CAD", date="2026-03-05")))}
    neg["a direct non-CAD quote is never read (only the cross through CAD)"] = (
        after["EUR->USD"] == before["EUR->USD"] and str(after["EUR->USD"].get("source", "")).startswith("cross via CAD"))
    neg["a typed reference quote is never read"] = after["USD->CAD"] == before["USD->CAD"] and after["USD->CAD"]["source"] == "BoC Valet"
    def as_app():
        with psycopg.connect(h.dsn(H.server, "bnx_app", H.br_db)) as cx:
            cx.execute("select * from bnx.fx_feed_provenance_problems()").fetchall()
    neg["app role cannot run the provenance check"] = _refused(as_app)[0]
    return neg


# One rule of 9090 changed at a time (the text replaced must occur exactly once in the function): the feed case must then
# fail. Each line names the review finding the rule answers (PR #99 review, re-review, third and fourth review, 2026-12-21) or the
# Owner decision. Not here: the claim's clock and boundary (review N2) and the quote's date and version in its run (review N3)
# are refusals, checked by the feed case's negative assertions; the count from the last publication before the window (review
# N1) gives the same result as the count inside the window whenever coverage stops at the last publication, as it now does.
MUTANTS = [
    ("a typed reference quote is read (Owner decision 2026-12-21)", "bnx.fx_reference_pair(character,character,date,bigint)",
     "continue when not bnx.fx_bank_quote(q);", "continue when q.recorded_by is null and not bnx.fx_bank_quote(q);"),
    ("a restored quote without a valid download is read (review N9)", "bnx.fx_reference_pair(character,character,date,bigint)",
     "continue when not bnx.fx_bank_quote(q);", "continue when q.recorded_by is not null or q.source <> 'BoC Valet';"),
    ("a typed quote with the Bank's source name counts as recorded (review N8)", "bnx.wrk_record_fx_feed(jsonb)",
     "and q.as_of = x.d and bnx.fx_bank_quote(q)", "and q.as_of = x.d and q.quality = 'REFERENCE' and q.source = 'BoC Valet'"),
    ("plausibility against a typed quote with the Bank's source name (review N8)", "bnx.wrk_record_fx_feed(jsonb)",
     "and q.as_of >= x.d - 31 and bnx.fx_bank_quote(q)", "and q.as_of >= x.d - 31 and q.quality = 'REFERENCE' and q.source = 'BoC Valet'"),
    ("a restored quote counts in the publication calendar (review N9)", "bnx.wrk_record_fx_feed(jsonb)",
     "and q.as_of between d0 - 14 and d1 + 14 and bnx.fx_bank_quote(q)",
     "and q.as_of between d0 - 14 and d1 + 14 and q.quality = 'REFERENCE' and q.recorded_by is null"),
    ("a series owes only the answer's publication dates (review N10)", "bnx.wrk_record_fx_feed(jsonb)",
     "into owed from unnest(cal) u(pd)", "into owed from unnest(pub) u(pd)"),
    ("a stored Bank rate does not count for its series (review N10)", "bnx.wrk_record_fx_feed(jsonb)",
     "and bnx.fx_bank_quote(q));", "and false);"),
    ("the Owner may type a reference rate (Owner decision 2026-12-21)", "bnx.cmd_record_fx_quote(jsonb,jsonb)",
     "if qu in ('REFERENCE','STALE') then", "if false then"),
    ("a recent date without a series' rate is a gap at once (finding 1)", "bnx.wrk_record_fx_feed(jsonb)",
     "if ug is not null then covs := ug - 1; end if;", ""),
    ("a date without any rate counts as published (finding 1)", "bnx.wrk_record_fx_feed(jsonb)",
     "if has_v then pub := pub || d; end if;", "pub := pub || d;"),
    ("days after the last publication count as covered (review N1)", "bnx.wrk_record_fx_feed(jsonb)",
     "else coalesce((select max(u.pd) from unnest(cal) u(pd) where u.pd between d0 and dlim), d0 - 1) end;", "else dlim end;"),
    ("the expected date published within a day is not covered (review N1)", "bnx.wrk_record_fx_feed(jsonb)",
     "conf := case when d1 = any(cal) then d1", "conf := case when false then d1"),
    ("an answer with nothing new ends a failure streak (finding 5)", "bnx.wrk_record_fx_feed(jsonb)",
     "where g.outcome = 'RECORDED' or (g.outcome = 'NO_NEW_DATA' and g.covered_to >= g.expected_date)",
     "where g.outcome <> 'FAILED'"),
    ("an unrequested series in an observation is ignored (finding 4)", "bnx.wrk_record_fx_feed(jsonb)",
     "if exists (select 1 from jsonb_object_keys(o) k2 where k2 <> 'd' and not k2 = any(ser)) then reason := 'SERIES_UNEXPECTED'; exit obs; end if;",
     ""),
    ("only the currencies in use are fetched (review N5)", "bnx.fx_feed_plan(timestamp with time zone)",
     "union select s.currency::text, true from bnx.fx_feed_series s where s.active),", "),"),
    ("no history before the expected date (finding 2)", "bnx.fx_feed_plan(timestamp with time zone)",
     "coalesce((select min(je.transaction_date) from bnx.journal_entry je) - 7,",
     "coalesce((select min(je.transaction_date) from bnx.journal_entry je where false) - 7,"),
    ("two ticks may both claim (finding 5)", "bnx.wrk_fx_feed_due(jsonb)", "why := 'IN_PROGRESS';", "why := null;"),
    ("no plausibility check (finding 8)", "bnx.wrk_record_fx_feed(jsonb)", "(x.r < prev / 2 or x.r > prev * 2)", "false"),
    ("any later rate changes a saved report (finding 7)", "bnx.snapshot_status_reasons(bnx.report_snapshot)",
     "and (x.d is null or f.as_of <= x.d))", "and true)"),
    ("a report without an as-of date is cut at its creation date (finding 7)", "bnx.snapshot_status_reasons(bnx.report_snapshot)",
     "and (x.d is null or f.as_of <= x.d))", "and f.as_of <= coalesce(x.d, (s.created_at at time zone 'UTC')::date))"),
    ("the publication calendar holds only the Bank's USD dates (fourth review N12)", "bnx.wrk_record_fx_feed(jsonb)",
     "where q.quote = 'CAD' and q.as_of between d0 - 14 and d1 + 14",
     "where q.base = 'USD' and q.quote = 'CAD' and q.as_of between d0 - 14 and d1 + 14"),
    ("a saved report is judged by its filters' as-of date (fourth review N13)", "bnx.snapshot_status_reasons(bnx.report_snapshot)",
     "coalesce((select (r.result->>'as_of')::date from bnx.report_snapshot_result r where r.snapshot_id = s.id),",
     "coalesce(null::date,"),
    ("a raw as_of parameter replaces the report's own date (fourth review N13)",
     "bnx.cmd_create_report_snapshot(jsonb,jsonb)",
     "(params - 'ledger_version') || jsonb_build_object('as_of', d))",
     "jsonb_build_object('as_of', d) || (params - 'ledger_version'))"),
    ("any newer reference quote cancels a holiday marker (fourth review N14)",
     "bnx.fx_basis_at(character,character,date,bigint,text)",
     "and (p_basis in ('settlement', 'tax') or bnx.fx_bank_quote(q2)))", ")"),
]


def _mutate(H, fn, old, new):
    with H.definer() as cx:
        src = cx.execute("select pg_get_functiondef(%s::regprocedure)", (fn,)).fetchone()[0]
        if src.count(old) != 1:
            raise R.Mismatch(f"mutant text not found once in {fn}: {old[:60]}")
        cx.execute(src.replace(old, new))
        cx.commit()


@R.case("AT-BR-S38", "mutation", "S38_fx_feed.json")
def s38_mutation(server, fx, exp):
    """Each rule the review asked for, changed alone in a fresh database, makes the feed case fail (the mutant is killed),
    so the case and the oracle do not merely mirror the implementation."""
    want = _flat(exp["fx_feed"])
    act = {}
    for name, fn, old, new in MUTANTS:
        H = W2.world(server, fx)
        try:
            _mutate(H, fn, old, new)
            try:
                got, _ = scenario(server, fx, H)
                a_flat = _flat({k: got.get(k) for k in exp["fx_feed"]})
                diff = sorted(k for k in set(want) | set(a_flat) if want.get(k) != a_flat.get(k))
                eg = [k for k in diff if k not in ("claims", "runs.total", "runs.failed")] or diff
                act[name] = f"killed: {len(diff)} leaves differ, e.g. {eg[0]}" if diff else "SURVIVED"
            except (psycopg.Error, R.Mismatch, KeyError, TypeError) as e:
                act[name] = f"killed: {type(e).__name__}"
        finally:
            H.close()
            with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as cx:
                cx.execute(f'drop database if exists "{H.br_db}" with (force)')
    survived = [k for k, v in act.items() if v == "SURVIVED"]
    if survived:
        raise R.Mismatch(f"mutants survived: {survived}")
    return {"expected": {k: "killed" for k in act}, "actual": act, "negative": {}}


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
