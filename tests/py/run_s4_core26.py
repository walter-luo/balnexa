#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""S4 covered statement periods and the R09 opening (migration 9050; Issue-Log ISS-20261122-018/019;
docs/s4/S4_9050_Implementation_Notes.md). Synthetic data only.
Usage: run_s4_core26.py --server pg16|pg17 [--only PREFIX] [--evidence DIR]"""
import argparse, json, os, sys, time, traceback
import harness as h
import run_s4_core1 as C1
import run_s4_core4 as C4
import run_s4_core11 as C11
import run_s4_core20 as C20
import run_s4_core25 as C25

RESULTS, TESTS = [], []
check, expect_err = C1.check, C1.expect_err


def test(tid, ref):
    def deco(fn):
        TESTS.append((tid, ref, fn)); return fn
    return deco


def txn(H, B, d, amt="-12.00", ac=None):
    return H.cmd(B, "draft_create_transaction", account_currency_id=(ac or H.cad)["account_currency_id"], transaction_date=d,
                 economic_type="consumption_expense", amount=amt, counter_ledger_account_id=H.groceries, description="Synthetic lunch")


@test("AT-COVER-01", "ISS-018; 9050 V-14 (a transaction or transfer draft inside the period of a live statement of an account it "
                     "touches is held HOLD:COVERED; outside the period, or once the statement draft is withdrawn, V-14 is ok; "
                     "statement drafts keep V-05 and show V-14 ok when no line moves another account (9051))")
def t_cover_drafts(server, ev):
    H = C20.household(server, "bnx_c26cov")
    cad, card = H.cad["account_currency_id"], H.card["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=card, anchor_date="2026-01-01", amount="0.00")
    _, B = C25.ai(H, [cad, card])
    out = {}
    mar = C20.stmt(H, B, "2026-03-01", "2026-03-31", "1000.00", "960.00", [C20.ln(H, "2026-03-05", "-40.00")])
    out["statement V-14"] = mar["validation_result"].get("V-14")
    C20.approve_run(H, mar)
    inside = txn(H, B, "2026-03-10")
    out["inside"] = (inside["validation_result"].get("V-14"), inside["hold_reasons"])
    after = txn(H, B, "2026-04-02")
    out["after"] = (after["validation_result"].get("V-14"), after["hold_reasons"])
    tr = H.cmd(B, "draft_create_transfer", from_account_currency_id=card, to_account_currency_id=cad, amount="25.00",
               transaction_date="2026-03-20", economic_type="internal_transfer", description="Synthetic transfer")
    out["transfer"] = (tr["validation_result"].get("V-14"), tr["hold_reasons"])
    # a statement draft still waiting for approval covers its period too; withdrawing it releases the period
    apr = C20.stmt(H, B, "2026-04-01", "2026-04-30", "960.00", "950.00", [C20.ln(H, "2026-04-20", "-10.00")])
    held = txn(H, B, "2026-04-05")
    out["pending statement"] = held["validation_result"].get("V-14")
    H.cmd(B, "draft_withdraw", plan_id=apr["plan_id"])
    again = H.cmd(B, "draft_validate", plan_id=held["plan_id"])
    out["after withdraw"] = (again["validation_result"].get("V-14"), again["hold_reasons"])
    appr = expect_err(C4.approve, "PLAN_HELD", H, H.owner, inside)
    H.close()
    out["approve inside"] = appr
    json.dump(out, open(os.path.join(ev, "AT-COVER-01.json"), "w"), indent=1, default=str)
    check(out["statement V-14"] == "ok", f"statement {out['statement V-14']}")
    check(out["inside"][0] == "HOLD:COVERED (seq 1 2026-03-10 in statement 2026-03-01..2026-03-31)" and out["inside"][1] == ["COVERED"],
          f"inside {out['inside']}")
    check(out["after"] == ("ok", []), f"after {out['after']}")
    check(out["transfer"][0].startswith("HOLD:COVERED") and out["transfer"][1] == ["COVERED"], f"transfer {out['transfer']}")
    check(out["pending statement"] == "HOLD:COVERED (seq 1 2026-04-05 in statement 2026-04-01..2026-04-30)",
          f"pending {out['pending statement']}")
    check(out["after withdraw"] == ("ok", []), f"after withdraw {out['after withdraw']}")
    check("PLAN_HELD" in appr, f"approve {appr}")
    return "inside the March statement held (also a transfer touching it, and a pending April statement); after it ok; approval refused"


@test("AT-COVER-02", "ISS-018; 9050 (a direct posting inside the period of a live statement of an account it touches is refused "
                     "COVERED_BY_STATEMENT and nothing is posted; outside the period it posts)")
def t_cover_post(server, ev):
    H = C20.household(server, "bnx_c26pst")
    cad = H.cad["account_currency_id"]
    _, B = C25.ai(H, [cad])
    C20.approve_run(H, C20.stmt(H, B, "2026-03-01", "2026-03-31", "1000.00", "960.00", [C20.ln(H, "2026-03-05", "-40.00")]))
    v0 = C4.one(H, "select version from bnx.ledger_state")[0]
    refused = expect_err(C11.post, "COVERED_BY_STATEMENT", H, "2026-03-10", "-12.00", H.cad)
    v1 = C4.one(H, "select version from bnx.ledger_state")[0]
    ok = C11.post(H, "2026-04-10", "-12.00", H.cad)
    H.close()
    out = {"refused": refused, "versions": [v0, v1], "posted": str(ok)}
    json.dump(out, open(os.path.join(ev, "AT-COVER-02.json"), "w"), indent=1, default=str)
    check("COVERED_BY_STATEMENT" in refused, f"refused {refused}")
    check(v0 == v1, f"ledger moved {v0} -> {v1}")
    check(ok is not None, "posting after the period")
    return "direct posting on 2026-03-10 refused (statement 2026-03-01..2026-03-31), ledger unchanged; 2026-04-10 posted"


@test("AT-R09-02", "ISS-019; 9050 (R09: an account that opens inside the period counts as 0 at the opening; opening, closing and "
                   "reconciles are given, with the warning BALANCE_BEFORE_OPENING)")
def t_r09_opening(server, ev):
    H = C4.v2_full(server, "bnx_c26r09")
    r = H.cmd(H.owner, "create_account", kind="cash", label="Synthetic wallet", currencies=["CAD"])
    cash = r["account_currencies"][0]["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=cash, anchor_date="2026-03-15", amount="100.00")
    C11.post(H, "2026-03-10", "-30.00", H.cad)
    before = H.q(H.owner, "cashflow_statement", date_from="2026-02-01", date_to="2026-02-28")
    mar = H.q(H.owner, "cashflow_statement", date_from="2026-03-01", date_to="2026-03-31")
    H.close()
    out = {"feb": before, "mar": mar}
    json.dump(out, open(os.path.join(ev, "AT-R09-02.json"), "w"), indent=1, default=str)
    f, m = before["by_currency"]["CAD"], mar["by_currency"]["CAD"]
    check(f["opening"] in ("1000.0000", "1000.00") and f["closing"] in ("1000.0000", "1000.00") and f["reconciles"] is True
          and before["scope_warnings"] == ["BALANCE_BEFORE_OPENING"], f"feb {f} {before['scope_warnings']}")
    check(m["opening"] in ("1000.0000", "1000.00") and m["closing"] in ("1070.0000", "1070.00") and m["reconciles"] is True
          and mar["scope_warnings"] == ["BALANCE_BEFORE_OPENING"], f"mar {m} {mar['scope_warnings']}")
    return "Feb: 1000 -> 1000 with the wallet before opening; Mar: 1000 -> 1070 (wallet opens with 100), reconciles; warning given"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True)
    ap.add_argument("--only")
    ap.add_argument("--evidence", default=None)
    a = ap.parse_args()
    ev = a.evidence or os.path.join(h.ROOT, "EVIDENCE", "s4_core26", a.server)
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
    json.dump(summary, open(os.path.join(ev, "s4_core26_results.json"), "w"), indent=1)
    print(f"== {a.server}: {summary['pass']} PASS, {summary['fail']} FAIL, 0 SKIP in {summary['seconds']}s")
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
