#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""S4 reconciliation after a correction inside a statement period (migration 9052; Issue-Log ISS-20261122-024;
docs/s4/S4_9052_Implementation_Notes.md). Synthetic data only.
Usage: run_s4_core28.py --server pg16|pg17 [--only PREFIX] [--evidence DIR]"""
import argparse, json, os, sys, time, traceback
import harness as h
import run_s4_core1 as C1
import run_s4_core4 as C4
import run_s4_core20 as C20
import run_s4_core25 as C25
import run_s4_core27 as C27

RESULTS, TESTS = [], []
check = C1.check


def test(tid, ref):
    def deco(fn):
        TESTS.append((tid, ref, fn)); return fn
    return deco


@test("AT-RCN-CORR-01", "ISS-024; 9052 (a card payment from chequing, posted by the card statement and corrected inside the "
                        "chequing statement's period: reconciliation of chequing lists the replacement once as RC-03, not the "
                        "reversal; the item findings close the difference (C4); no RC-14; the reversal is no match candidate)")
def t_correction_pair(server, ev):
    H = C20.household(server, "bnx_c28rc")
    card, cad = H.card["account_currency_id"], H.cad["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=card, anchor_date="2026-01-01", amount="-100.00")
    _, B = C25.ai(H, [card, cad])
    # the card statement posts the payment from chequing (2026-03-15, 30.00)
    c = C20.stmt(H, B, "2026-03-01", "2026-03-31", "100.00", "70.00", [C27.payment(H, "2026-03-15")], ac=H.card, sign="owed_positive")
    C20.approve_run(H, c)
    j = C4.one(H, "select posted_journal_id from bnx.posting_plan_item where plan_id = %s", (c["plan_id"],))[0]
    # the chequing statement of March does not show the payment; it has a refund of the same amount on the same day
    q = C20.stmt(H, B, "2026-03-01", "2026-03-31", "1000.00", "1030.00", [C20.ln(H, "2026-03-15", "30.00", desc="SYNTHETIC REFUND")])
    C20.approve_run(H, q)
    refund_row = C4.one(H, "select id from bnx.source_txn where account_currency_id = %s and amount = 30.00", (cad,))[0]
    # the member corrects the payment (same lines, typed card_repayment)
    rep = {"transaction_date": "2026-03-15", "description": "Synthetic payment", "economic_type": "card_repayment",
           "lines": [{"ledger_account_id": H.card["ledger_account_id"], "currency": "CAD", "amount": "30.00"},
                     {"ledger_account_id": H.cad["ledger_account_id"], "currency": "CAD", "amount": "-30.00"}]}
    r = H.cmd(H.owner, "correct_transaction", journal_id=str(j), reason="synthetic correction inside the period", replacement=rep)
    rev, nj = r["reversal_journal_id"], r["replacement_journal_id"]
    sid = C4.one(H, "select id from bnx.statement where account_currency_id = %s", (cad,))[0]
    run = H.cmd(H.owner, "run_reconciliation", statement_id=str(sid))
    fx = C4.sql(H, "select rule_code, amount_effect::text, evidence, criteria from bnx.reconciliation_exception where run_id = %s "
                   "order by rule_code", (run["run_id"],))
    v = C4.one(H, "select version from bnx.ledger_state")[0]
    cands = C4.sql(H, "select journal_id::text from bnx.match_leg_candidates(%s, %s)", (refund_row, v))
    H.close()
    rules = [x[0] for x in fx]
    rc03 = [x for x in fx if x[0] == "RC-03"]
    out = {"run": run, "rules": rules, "rc03": [(x[1], x[2]) for x in rc03], "C4": fx[0][3].get("C4") if fx else None,
           "reversal": str(rev), "replacement": str(nj), "candidates": cands}
    json.dump(out, open(os.path.join(ev, "AT-RCN-CORR-01.json"), "w"), indent=1, default=str)
    check(run["difference"] in ("30.00", "30.0000"), f"difference {run['difference']}")
    check(len(rc03) == 1 and rc03[0][2]["items"] == [{"journal_id": str(nj)}] and rc03[0][1] in ("30.00", "30.0000"),
          f"RC-03 {out['rc03']}")
    check(str(rev) not in json.dumps([x[2] for x in fx]), f"reversal named in {out['rc03']}")
    check("RC-14" not in rules and out["C4"]["ok"] is True, f"rules {rules} C4 {out['C4']}")
    check(str(rev) not in [x[0] for x in cands], f"candidates {cands}")
    return "one RC-03 (the replacement, +30) closes the difference 30 (C4 ok); no RC-14; the reversal is not a match candidate"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True)
    ap.add_argument("--only")
    ap.add_argument("--evidence", default=None)
    a = ap.parse_args()
    ev = a.evidence or os.path.join(h.ROOT, "EVIDENCE", "s4_core28", a.server)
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
    json.dump(summary, open(os.path.join(ev, "s4_core28_results.json"), "w"), indent=1)
    print(f"== {a.server}: {summary['pass']} PASS, {summary['fail']} FAIL, 0 SKIP in {summary['seconds']}s")
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
