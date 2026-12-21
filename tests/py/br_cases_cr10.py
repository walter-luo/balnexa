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
import threading
import time
from decimal import Decimal

import psycopg

import harness as h
import run_br_acceptance as R
import br_cases_wp2 as W2
import br_cases_wp12 as W12


def _definer_all(H, q, p=None):
    with H.definer() as cx:
        return cx.execute(q, p).fetchall()


def _definer_exec(H, q, p=None):
    with H.definer() as cx:
        cx.execute(q, p)
        cx.commit()


def _expect(detail, fn, *a):
    """True when the call is refused with this detail, else what happened"""
    m, d = _refused(fn, *a)
    return True if d == detail else f"refused: {m} {d}" if m != "ok" else "ok"


def _refused(fn, *a):
    """(primary message, detail) of a refused call; ('ok', None) when it succeeds"""
    try:
        fn(*a)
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
    facts = {"failed_changed": [], "waited": None, "last_request": None}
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
        if "legacy_snapshot" in step:                     # a report saved before 9076, which stored no as-of date
            L = step["legacy_snapshot"]
            with H.definer() as cx:
                snaps[name] = cx.execute(
                    "insert into bnx.report_snapshot select (jsonb_populate_record(null::bnx.report_snapshot, to_jsonb(s) || "
                    "jsonb_build_object('id', gen_random_uuid(), 'filters', coalesce(s.filters, '{}') - 'as_of', 'created_at', %s::text, "
                    "'ledger_version', (select version from bnx.ledger_state)))).* from bnx.report_snapshot s where s.id = %s "
                    "returning id::text", (L["created_at"], snaps[L["from"]])).fetchone()[0]
                cx.commit()
            continue
        if "settlement" in step:
            s = step["settlement"]
            H.cmd(H.owner, "record_fx_quote", base=s["base"], quote=s["quote"], as_of=s["as_of"], rate=s["rate"],
                  quality="EVIDENCED_SETTLEMENT", source=s["source"], evidence_ref={"doc": "synthetic-conversion-advice"})
            continue
        if "override" in step:
            H.cmd(H.owner, "fx_override", **step["override"])
            continue
        if "reference" in step:
            for q in step["reference"]:
                H.cmd(H.owner, "record_fx_quote", base=q["base"], quote=q["quote"], as_of=q["as_of"], rate=q["rate"],
                      quality="REFERENCE", source=q["source"])
            continue
        if step.get("check") == "saved_report":
            st = H.q(H.owner, "snapshot_status", snapshot_id=snaps[step["snapshot"]])
            act["saved_report"][name] = {"status": st["status"], "reasons": sorted(st.get("reasons") or [])}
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
    """Forward window, backfill to seven days before the first journal (for a currency used only to report, too), nothing due
    before 17:00 Toronto or at a weekend, two ticks at once claim once, a rerun of known rates records nothing new, every
    malformed or failed answer records nothing with its reason, the third failure in a row raises one Owner notice, an outage
    (four weekdays without publication) is refused and the series behind are named, a day without publication is retried, a
    series gap is named and carried over, an unsupported currency is named once, a revision is recorded as one, rates are read
    override > settlement > the newest reference quote in either orientation or the cross through CAD, positions convert at the
    report date, and a saved converted report is changed only by a rate dated on or before it (or before its creation date)."""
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
    ok = {"end_date": "2026-02-25", "expected_date": "2026-02-25", "series": ["FXUSDCAD"], "start_date": "2026-02-25"}
    late = "2026-02-25T23:00:00Z"
    neg["a replayed claim"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed", dict(body, now=now, request=last))
    neg["no claim"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed", dict(body, now=late, request=ok))
    neg["an unknown request key"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed",
                                             dict(body, now=late, request=dict(_claim(H, late, ok), force=True)))
    neg["a series that is not text"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed",
                                                dict(body, now=late, request=dict(_claim(H, late, ok), series=["FXUSDCAD", 1])))
    other = _claim(H, late, ok)
    neg["a request other than its claim"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed",
                                                     dict(body, now=late, request=dict(other, series=["FXEURCAD", "FXUSDCAD"])))
    expired = _claim(H, "2026-02-25T22:45:00Z", ok)
    neg["an expired claim"] = _expect("REQUEST_INVALID", H.worker.call, "wrk_record_fx_feed", dict(body, now=late, request=expired))
    r = H.worker.call("wrk_record_fx_feed", dict(V.worker_input(late, _claim(H, late, ok), {"answer": "valet"})))
    neg["a claim within its time records"] = r["outcome"] == "NO_NEW_DATA"
    neg["a quote without a recorder must come from a download"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(
        H, "insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, recorded_version) "
           "values (gen_random_uuid(), 'USD', 'CAD', 1.3, '2026-02-18', 'Synthetic', 'REFERENCE', 1)"))
    ins = ("insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, recorded_version) values "
           "(gen_random_uuid(), %s::text, 'CAD', 1.3, '2026-02-26', 'BoC Valet', 'REFERENCE', jsonb_build_object('fx_feed_run', %s::uuid, "
           "'series', %s::text), coalesce((select r.recorded_version from bnx.fx_feed_run r where r.run_id = %s::uuid), "
           "(select version from bnx.ledger_state)))")
    runs = dict(_definer_all(H, "select outcome, (array_agg(run_id::text order by at))[1] from bnx.fx_feed_run group by outcome"))
    nil = "00000000-0000-4000-8000-000000000000"
    neg["a quote naming no run"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(H, ins, ("USD", nil, "FXUSDCAD", nil)))
    neg["a quote naming a failed run"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(H, ins, ("USD", runs["FAILED"], "FXUSDCAD", runs["FAILED"])))
    neg["a quote of a series its run did not ask for"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(
        H, ins, ("GBP", runs["RECORDED"], "FXGBPCAD", runs["RECORDED"])))
    neg["a quote named by another series"] = _expect("FX_FEED_RUN_REFERENCE", lambda: _definer_exec(H, ins, ("EUR", runs["RECORDED"], "FXUSDCAD", runs["RECORDED"])))
    ctl = _refused(lambda: _definer_exec(H, ins, ("USD", runs["RECORDED"], "FXUSDCAD", runs["RECORDED"])))
    neg["control: a quote naming its own run and series"] = ctl == ("ok", None) or f"refused: {ctl}"
    for t in ("fx_feed_series", "fx_feed_claim", "fx_feed_run", "fx_feed_coverage"):
        neg[f"{t} is append-only"] = _refused(lambda: _definer_exec(H, f"update bnx.{t} set series = series" if t != "fx_feed_claim"
                                                                  else "update bnx.fx_feed_claim set reason = reason"))[0]
    with H.definer() as cx:                     # 30 claims in the last 24 hours (expired, answered or not): no 31st
        cx.execute("insert into bnx.fx_feed_claim(claim_id, at, expires_at, reason, request) select gen_random_uuid(), "
                   "'2026-02-26T22:00:00Z'::timestamptz - make_interval(mins => 20 * g), '2026-02-26T22:00:00Z'::timestamptz - "
                   "make_interval(mins => 20 * g - 10), 'FORWARD', '{}' from generate_series(1, 30) g")
        cx.commit()
    neg["daily claim limit"] = H.worker.call("wrk_fx_feed_due", {"now": "2026-02-26T22:30:00Z"})["reason"] == "DAILY_LIMIT"
    log = _definer_all(H, "select count(*), count(*) filter (where length(line) between 10 and 500 and line like '%%| FX_FEED |%%Bank of Canada FX%%'), "
                          "(select count(*) from bnx.fx_feed_run) from bnx.oplog_line where source_kind = 'FX_FEED'")[0]
    neg["one operating-log line per run"] = log[0] == log[1] == log[2]
    neg["every downloaded quote names its recorded run"] = _definer_all(
        H, "select count(*) from bnx.fx_quote q where q.recorded_by is null and not exists (select 1 from bnx.fx_feed_run r "
           "where r.run_id = (q.evidence_ref->>'fx_feed_run')::uuid and r.outcome = 'RECORDED' "
           "and r.recorded_version = q.recorded_version and q.evidence_ref->>'series' = any(r.series))")[0][0] == 0
    return neg


# One rule of 9090 changed at a time (the text replaced must occur exactly once in the function): the feed case must then
# fail. Each line names the review finding the rule answers (PR #99 review, 2026-12-21).
MUTANTS = [
    ("direct quote first, whatever its date (finding 3)", "bnx.fx_reference_pair(character,character,date,bigint)",
     "order by q.as_of desc, q.recorded_version desc, (q.base <> p_base), q.id desc",
     "order by (q.base <> p_base), q.as_of desc, q.recorded_version desc, q.id desc"),
    ("coverage by date, not by series (finding 1)", "bnx.wrk_record_fx_feed(jsonb)",
     "if d1 = exp_ and grace and not exists (select 1 from jsonb_array_elements(rows_) e where e->>'series' = k and (e->>'d')::date = exp_) then",
     "if d1 = exp_ and grace and not (exp_ = any(pub)) then"),
    ("a date without any rate counts as published (finding 1)", "bnx.wrk_record_fx_feed(jsonb)",
     "if has_v then pub := pub || d; end if;", "pub := pub || d;"),
    ("an unrequested series in an observation is ignored (finding 4)", "bnx.wrk_record_fx_feed(jsonb)",
     "if exists (select 1 from jsonb_object_keys(o) k2 where k2 <> 'd' and not k2 = any(ser)) then reason := 'SERIES_UNEXPECTED'; exit obs; end if;",
     ""),
    ("a currency used only to report is not fetched (finding 2)", "bnx.fx_feed_plan(timestamp with time zone)",
     "union select s.fx_policy->>'reporting_currency' from bnx.report_snapshot s where s.fx_policy ? 'reporting_currency'", ""),
    ("no history before the expected date (finding 2)", "bnx.fx_feed_plan(timestamp with time zone)",
     "coalesce((select min(je.transaction_date) from bnx.journal_entry je) - 7,",
     "coalesce((select min(je.transaction_date) from bnx.journal_entry je where false) - 7,"),
    ("two ticks may both claim (finding 5)", "bnx.wrk_fx_feed_due(jsonb)", "why := 'IN_PROGRESS';", "why := null;"),
    ("no plausibility check (finding 8)", "bnx.wrk_record_fx_feed(jsonb)", "(x.r < prev / 2 or x.r > prev * 2)", "false"),
    ("any later rate changes a saved report (finding 7)", "bnx.snapshot_status_reasons(bnx.report_snapshot)",
     "and f.as_of <= coalesce(x.d, (s.created_at at time zone 'UTC')::date))", "and true)"),
    ("a report without an as-of date is never changed (finding 7)", "bnx.snapshot_status_reasons(bnx.report_snapshot)",
     "and f.as_of <= coalesce(x.d, (s.created_at at time zone 'UTC')::date))", "and f.as_of <= x.d)"),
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
