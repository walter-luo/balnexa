#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""S4 tests: 9054, the reviewer AI reads drafts (roadmap #7, ISS-20261124-026). A read-only connection (finance.read) reads a
draft another AI connection prepared, for its consented accounts only; approving stays in the app. Synthetic data only.
Usage: run_s4_core30.py --server pg16|pg17 [--only PREFIX] [--evidence DIR]"""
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


def entry(H):
    with C1.migrator(H.server, H.db) as cx:
        e = json.loads(cx.execute("select obj_description('bnx.q_draft_get_for_confirmation(jsonb, jsonb)'::regprocedure, 'pg_proc')")
                       .fetchone()[0])
    return e["scopes"], e["mcp"]["readOnlyHint"], e["risk_class"], e["tier"]


@test("AT-REVW-01", "roadmap #7; ISS-20261124-026; 9054 (a reviewer connection with finance.read only reads a statement draft another "
                    "AI connection prepared, before and after approval, never as approvable; a connection without the account gets "
                    "NOT_AVAILABLE; a connection without finance.read gets SCOPE_NOT_CONSENTED; the reviewer cannot draft; the catalog "
                    "lists the tool as a read)")
def t_reviewer_reads(server, ev):
    H = C20.household(server, "bnx_c30rev")
    card, cad = H.card["account_currency_id"], H.cad["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=card, anchor_date="2026-01-01", amount="-100.00")
    _, B = C25.ai(H, [card, cad])                                             # the runtime AI (finance.read + finance.draft)
    p = C20.stmt(H, B, "2026-01-01", "2026-01-31", "100.00", "160.00",
                 [C20.ln(H, "2026-01-05", "50.00"), C20.ln(H, "2026-01-09", "10.00", desc="Synthetic cafe")],
                 ac=H.card, sign="owed_positive", source_file_id="SyntheticDriveFile30")
    R = conn(H, ["finance.read", "reports.read"], [card, cad], "host-review")   # the reviewer AI
    O = conn(H, ["finance.read"], [cad], "host-other")                          # read-only, without the card
    out = {}
    mine = H.q(B, "draft_get_for_confirmation", plan_id=p["plan_id"])
    rv = H.q(R, "draft_get_for_confirmation", plan_id=p["plan_id"])
    out["reviewer"] = (rv["state"], rv["awaiting_approval"], rv["approvable_by_me"], rv.get("reviewable_by_me"), len(rv["items"]),
                       rv["plan_hash"] == mine["plan_hash"], rv["account_reference_display"] == mine["account_reference_display"])
    out["other account"] = expect_err(H.q, "NOT_AVAILABLE", O, "draft_get_for_confirmation", plan_id=p["plan_id"])
    try:
        D = conn(H, ["finance.draft"], [card], "host-draftonly")
        out["draft only"] = expect_err(H.q, "SCOPE_NOT_CONSENTED", D, "draft_get_for_confirmation", plan_id=p["plan_id"])
    except C1.Fail:
        raise
    except Exception as e:  # noqa: BLE001 (consent may refuse finance.draft alone; then there is nothing to read with)
        out["draft only"] = f"consent refused: {type(e).__name__}"
    out["reviewer drafts"] = expect_err(C20.stmt, "SCOPE_NOT_CONSENTED", H, R, "2026-02-01", "2026-02-28", "160.00", "160.00",
                                        [C20.ln(H, "2026-02-03", "0.00")], ac=H.card, sign="owed_positive")
    run = C20.approve_run(H, p)
    after = H.q(R, "draft_get_for_confirmation", plan_id=p["plan_id"])
    out["after"] = (after["state"], after["posted"], after["awaiting_approval"], after["posted_ledger_version"] is not None, run[-1])
    out["catalog"] = entry(H)
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-REVW-01.json"), "w"), indent=1, default=str)
    check(out["reviewer"] == ("frozen", True, False, False, 2, True, True), f"reviewer {out['reviewer']}")
    check(out["after"][:4] == ("activated", True, False, True), f"after {out['after']}")
    check(out["catalog"] == (["finance.read"], True, "RC-READ", 0), f"catalog {out['catalog']}")
    return "reviewer reads the draft (frozen, not approvable) and the posted version; NOT_AVAILABLE without the account; " \
           "SCOPE_NOT_CONSENTED without finance.read and for drafting; catalog RC-READ finance.read tier 0"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True)
    ap.add_argument("--only")
    ap.add_argument("--evidence", default=None)
    a = ap.parse_args()
    ev = a.evidence or os.path.join(h.ROOT, "EVIDENCE", "s4_core30", a.server)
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
    json.dump(summary, open(os.path.join(ev, "s4_core30_results.json"), "w"), indent=1)
    print(f"== {a.server}: {summary['pass']} PASS, {summary['fail']} FAIL, 0 SKIP in {summary['seconds']}s")
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
