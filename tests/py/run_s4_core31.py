#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""S4 tests: 9055, 9056 and 9057, reviewer verdicts and batch approval (G5, Owner 2026-11-24). A reviewer connection (review.write) records
a verdict on the current version of a draft; the app lists an account's drafts with the verdict and approves eligible ones one by
one through approve_plan. Synthetic data only.
Usage: run_s4_core31.py --server pg16|pg17 [--only PREFIX] [--evidence DIR]"""
import argparse, json, os, sys, time, traceback
import harness as h
import run_s4_core1 as C1
import run_s4_core3 as C3
import run_s4_core4 as C4
import run_s4_core20 as C20
import run_s4_core25 as C25

RESULTS, TESTS = [], []
check, expect_err = C1.check, C1.expect_err


def test(tid, ref):
    def deco(fn):
        TESTS.append((tid, ref, fn)); return fn
    return deco


def conn(H, scopes, acs, cid):
    """A consented AI connection of another host (its own client id) and its bearer credential."""
    C3.client(H, cid=cid)
    r, v = C3.consent(H, scopes, acs=acs, cid=cid)
    return {"kind": "bearer", "secret": C3.token(H, r, v, cid=cid)["access_token"]}


@test("AT-BATCH-01", "G5; 9055 (a reviewer connection with review.write records a verdict on the current version of a draft it did "
                     "not prepare; the checks on the verdict; the account's drafts oldest period first with the verdict and batch "
                     "eligibility for a member in the app only; approve_plan per draft as before; append-only; a new version has "
                     "no verdict; review.write is refused from the app; since 9057 it may be combined with finance.draft)")
def t_batch(server, ev):
    H = C20.household(server, "bnx_c31bat")
    card, cad = H.card["account_currency_id"], H.cad["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=card, anchor_date="2026-01-01", amount="-100.00")
    _, B = C25.ai(H, [card, cad])                                           # the runtime AI drafts
    p1 = C20.stmt(H, B, "2026-01-01", "2026-01-31", "100.00", "160.00",
                  [C20.ln(H, "2026-01-05", "50.00"), C20.ln(H, "2026-01-09", "10.00", desc="Synthetic cafe")],
                  ac=H.card, sign="owed_positive", source_file_id="SyntheticDriveFile31a")
    p2 = C20.stmt(H, B, "2026-02-01", "2026-02-28", "160.00", "190.00", [C20.ln(H, "2026-02-03", "30.00")],
                  ac=H.card, sign="owed_positive", source_file_id="SyntheticDriveFile31b")
    R = conn(H, ["finance.read", "review.write"], [card, cad], "host-review")  # the reviewer AI
    note = "https://docs.google.com/document/d/SyntheticReviewNote31/edit"
    out = {}

    def lst(who):
        return H.q(who, "account_drafts", account_currency_id=card)["drafts"]

    def rec(who, p, v, f=None, hsh=None, n=note):
        return H.cmd(who, "review_record", plan_id=p["plan_id"], plan_hash=hsh or p["plan_hash"], verdict=v, findings=f or {}, note_ref=n)

    out["listed"] = [(d["statement"]["period_from"], d["line_count"], d["review"], d["batch_eligible"]) for d in lst(H.owner)]
    out["p1 pass"] = rec(R, p1, "PASS", {"info": 1})["verdict"]
    out["refusals"] = [
        expect_err(rec, "VALIDATION_FAILED", R, p2, "PASS", {"low": 1}),
        expect_err(rec, "VALIDATION_FAILED", R, p2, "FAIL", {"medium": 2}),
        expect_err(rec, "VALIDATION_FAILED", R, p2, "MAYBE"),
        expect_err(rec, "VALIDATION_FAILED", R, p2, "PASS", None, None, "http://example.invalid/x"),
        expect_err(rec, "PLAN_DIGEST_MISMATCH", R, p2, "PASS", None, "0" * 64),
        expect_err(rec, "SCOPE_NOT_CONSENTED", B, p2, "PASS"),
        expect_err(rec, "FORBIDDEN_CHANNEL", H.owner, p2, "PASS")]
    out["p2 findings"] = rec(R, p2, "PASS_WITH_FINDINGS", {"low": 1, "info": 2})["verdict"]
    try:
        conn(H, ["finance.draft", "review.write"], [card], "host-both")
        out["both"] = "granted"
    except Exception as e:  # noqa: BLE001
        out["both"] = "VALIDATION_FAILED" if "VALIDATION_FAILED" in str(e) else str(e)
    d1 = lst(H.owner)
    out["after review"] = [(d["review"]["verdict"], d["review"]["current"], d["batch_eligible"]) for d in d1]
    out["mcp list"] = [d["batch_eligible"] for d in lst(R)]
    with C1.migrator(H.server, H.db) as cx:
        try:
            cx.execute("update bnx.plan_review set verdict = 'PASS'")
            out["append only"] = False
        except Exception:  # noqa: BLE001
            out["append only"] = True
    for d in d1:                                                            # the app approves each eligible draft in turn
        if d["batch_eligible"]:
            C4.approve(H, H.owner, {"plan_id": d["plan_id"], "plan_hash": d["plan_hash"], "scope_digest": d["scope_digest"]})
            out["run"] = C4.run_plan(H, d["plan_id"])[-1]
    out["left"] = [(d["statement"]["period_from"], d["review"]["verdict"]) for d in lst(H.owner)]
    rv = H.cmd(H.owner, "review_statement_items", plan_id=p2["plan_id"], plan_hash=p2["plan_hash"], changes=[{"seq": 1, "reviewed": True}])
    out["new version"] = [(d["plan_id"] == rv["plan_id"], d["review"]) for d in lst(H.owner)]
    out["audit"] = C4.one(H, "select count(*) from bnx.audit_event where command = 'review_record'")[0]
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-BATCH-01.json"), "w"), indent=1, default=str)
    check(out["listed"] == [("2026-01-01", 2, None, False), ("2026-02-01", 1, None, False)], f"listed {out['listed']}")
    check(out["p1 pass"] == "PASS" and out["p2 findings"] == "PASS_WITH_FINDINGS" and len(out["refusals"]) == 7, f"{out}")
    check(out["both"] == "granted", f"both {out['both']}")
    check(out["after review"] == [("PASS", True, True), ("PASS_WITH_FINDINGS", True, False)], f"after {out['after review']}")
    check(out["mcp list"] == [False, False] and out["append only"], f"mcp {out['mcp list']} append-only {out['append only']}")
    check(out.get("run") == "activated" and out["left"] == [("2026-02-01", "PASS_WITH_FINDINGS")], f"left {out['left']} {out.get('run')}")
    check(out["new version"] == [(True, None)] and out["audit"] == 2, f"new {out['new version']} audit {out['audit']}")
    return ("verdicts recorded and checked; only PASS on the current version is batch-eligible, in the app only; approve per draft; "
            "append-only; a new version has no verdict; review.write refused from the app, combinable with finance.draft (9057)")


@test("AT-REVF-01", "9056 (sys.whoami returns project_id and data_class for the app and for an AI connection; fin.draft.list "
                    "sorts a transaction draft by its transaction date among statement drafts, oldest first)")
def t_review_findings(server, ev):
    H = C20.household(server, "bnx_c31revf")
    card, cad = H.card["account_currency_id"], H.cad["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=card, anchor_date="2026-01-01", amount="-100.00")
    _, B = C25.ai(H, [card, cad])
    with C1.migrator(H.server, H.db) as cx:
        idt = cx.execute("select project_id from bnx.instance_identity").fetchone()
        dc = cx.execute("select value #>> '{}' from bnx.household_setting where key = 'data_class'").fetchone()
    out = {"identity": idt[0] if idt else None, "setting": dc[0] if dc else None}
    out["owner"] = {k: H.q(H.owner, "whoami").get(k, "absent") for k in ("project_id", "data_class")}
    out["ai"] = {k: H.q(B, "whoami").get(k, "absent") for k in ("project_id", "data_class")}
    C20.stmt(H, B, "2026-02-01", "2026-02-28", "100.00", "130.00", [C20.ln(H, "2026-02-03", "30.00")],
             ac=H.card, sign="owed_positive", source_file_id="SyntheticDriveFile31c")
    H.cmd(B, "draft_create_transaction", account_currency_id=card, transaction_date="2026-01-15", economic_type="card_spend",
          amount="-12.00", counter_ledger_account_id=H.groceries, description="Synthetic lunch")
    out["order"] = [(d["kind"], d["sort_key"]) for d in H.q(H.owner, "account_drafts", account_currency_id=card)["drafts"]]
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-REVF-01.json"), "w"), indent=1, default=str)
    check(out["owner"] == {"project_id": out["identity"], "data_class": out["setting"]} == out["ai"], f"whoami {out}")
    check([k for _, k in out["order"]] == ["2026-01-15", "2026-02-01"], f"order {out['order']}")
    return f"whoami project_id={out['identity']} data_class={out['setting']} (app and AI); drafts in date order {out['order']}"


@test("AT-BOTH-01", "9057 (one AI connection with finance.draft and review.write: it prepares drafts and records a verdict on a draft "
                    "another connection prepared, never on its own draft)")
def t_both_roles(server, ev):
    H = C20.household(server, "bnx_c31both")
    card = H.card["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=card, anchor_date="2026-01-01", amount="-100.00")
    _, B = C25.ai(H, [card])                                                # host 1: drafts only
    X = conn(H, ["finance.read", "finance.draft", "review.write"], [card], "host-both")   # host 2: both roles
    note = "https://docs.google.com/document/d/SyntheticReviewNote31c/edit"
    pb = C20.stmt(H, B, "2026-01-01", "2026-01-31", "100.00", "130.00", [C20.ln(H, "2026-01-05", "30.00")],
                  ac=H.card, sign="owed_positive", source_file_id="SyntheticDriveFile31d")
    px = C20.stmt(H, X, "2026-02-01", "2026-02-28", "130.00", "150.00", [C20.ln(H, "2026-02-05", "20.00")],
                  ac=H.card, sign="owed_positive", source_file_id="SyntheticDriveFile31e")
    out = {"x scopes": sorted(H.q(X, "whoami")["scopes"])}
    out["x reviews b"] = H.cmd(X, "review_record", plan_id=pb["plan_id"], plan_hash=pb["plan_hash"], verdict="PASS",
                               findings={"info": 1}, note_ref=note)["verdict"]
    out["x reviews own"] = expect_err(H.cmd, "FORBIDDEN", X, "review_record", plan_id=px["plan_id"], plan_hash=px["plan_hash"],
                                      verdict="PASS", findings={}, note_ref=note)
    out["b reviews x"] = expect_err(H.cmd, "SCOPE_NOT_CONSENTED", B, "review_record", plan_id=px["plan_id"], plan_hash=px["plan_hash"],
                                    verdict="PASS", findings={}, note_ref=note)
    out["listed"] = [(d["statement"]["period_from"], (d["review"] or {}).get("verdict"), d["batch_eligible"])
                     for d in H.q(H.owner, "account_drafts", account_currency_id=card)["drafts"]]
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-BOTH-01.json"), "w"), indent=1, default=str)
    check("finance.draft" in out["x scopes"] and "review.write" in out["x scopes"], f"scopes {out['x scopes']}")
    check(out["x reviews b"] == "PASS" and out["x reviews own"] and out["b reviews x"], f"{out}")
    check(out["listed"] == [("2026-01-01", "PASS", True), ("2026-02-01", None, False)], f"listed {out['listed']}")
    return "a connection with both scopes drafts and reviews another connection's draft, never its own; batch eligibility as before"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True)
    ap.add_argument("--only")
    ap.add_argument("--evidence", default=None)
    a = ap.parse_args()
    ev = a.evidence or os.path.join(h.ROOT, "EVIDENCE", "s4_core31", a.server)
    os.makedirs(ev, exist_ok=True)
    h.drop_all(a.server)
    t0 = time.time()
    for tid, ref, fn in TESTS:
        if a.only and not tid.startswith(a.only):
            continue
        s = time.time()
        try:
            msg = fn(a.server, ev); status = "PASS"
        except Exception as e:  # noqa: BLE001
            status, msg = "FAIL", f"{type(e).__name__}: {e}"
            traceback.print_exc()
        RESULTS.append({"id": tid, "ref": ref, "status": status, "detail": msg, "seconds": round(time.time() - s, 2)})
        print(f"{status} {tid} [{ref}] ({time.time() - s:.1f}s): {msg}", flush=True)
    summary = {"server": a.server, "seconds": round(time.time() - t0, 1), "pass": sum(r["status"] == "PASS" for r in RESULTS),
               "fail": sum(r["status"] == "FAIL" for r in RESULTS), "skip": 0, "results": RESULTS}
    json.dump(summary, open(os.path.join(ev, "s4_core31_results.json"), "w"), indent=1)
    print(f"== {a.server}: {summary['pass']} PASS, {summary['fail']} FAIL, 0 SKIP in {summary['seconds']}s")
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
