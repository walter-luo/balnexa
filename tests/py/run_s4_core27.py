#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""S4 the second side of a transfer and statement links across corrections (migration 9051; Issue-Log
ISS-20261122-020/021/022; docs/s4/S4_9051_Implementation_Notes.md). Synthetic data only.
Usage: run_s4_core27.py --server pg16|pg17 [--only PREFIX] [--evidence DIR]"""
import argparse, json, os, sys, time, traceback
import harness as h
import run_s4_core1 as C1
import run_s4_core4 as C4
import run_s4_core20 as C20
import run_s4_core25 as C25

RESULTS, TESTS = [], []
check, expect_err = C1.check, C1.expect_err


def test(tid, ref):
    def deco(fn):
        TESTS.append((tid, ref, fn)); return fn
    return deco


def payment(H, d, amt="-30.00", desc="Synthetic payment"):
    """A card statement line paying the card from chequing (typed lines, ledger sign)."""
    a = amt.lstrip("-")
    return {"date": d, "amount": amt, "description": desc, "economic_type": "card_repayment",
            "lines": [{"ledger_account_id": H.card["ledger_account_id"], "currency": "CAD", "amount": a},
                      {"ledger_account_id": H.cad["ledger_account_id"], "currency": "CAD", "amount": "-" + a}]}


def bal(H, ac, d):
    r = H.q(H.owner, "balances", account_currency_ids=[ac["account_currency_id"]], as_of=d)
    return r["balances"][0]["amount"]


@test("AT-XFER-02", "ISS-021; 9051 (both accounts of a transfer get statements: the second statement's line names the transfer "
                    "journal the first statement posted; V-13 ok; the journal is counted once and both rows link to it)")
def t_second_side(server, ev):
    H = C20.household(server, "bnx_c27x2")
    card = H.card["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=card, anchor_date="2026-01-01", amount="-100.00")
    _, B = C25.ai(H, [card, H.cad["account_currency_id"]])
    c = C20.stmt(H, B, "2026-03-01", "2026-03-31", "100.00", "70.00", [payment(H, "2026-03-15")], ac=H.card, sign="owed_positive")
    C20.approve_run(H, c)
    j = C4.one(H, "select posted_journal_id from bnx.posting_plan_item where plan_id = %s", (c["plan_id"],))[0]
    q = C20.stmt(H, B, "2026-03-01", "2026-03-31", "1000.00", "970.00",
                 [{"date": "2026-03-14", "amount": "-30.00", "description": "SYNTHETIC CARD PAYMENT", "matches_journal_id": str(j)}])
    run = C20.approve_run(H, q)
    links = C4.sql(H, "select s.account_currency_id::text, js.role from bnx.journal_source js join bnx.source_txn s on s.id = js.source_txn_id "
                      "where js.journal_id = %s order by js.role", (j,))
    cur = C4.one(H, "select count(*) from bnx.source_txn_current_link where journal_id = %s", (j,))[0]
    out = {"card": c["hold_reasons"], "chequing": (q["validation_result"].get("V-13"), q["validation_result"].get("V-14"), q["hold_reasons"]),
           "run": run, "links": links, "current_links": cur,
           "balances": (bal(H, H.cad, "2026-03-31"), bal(H, H.card, "2026-03-31"))}
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-XFER-02.json"), "w"), indent=1, default=str)
    check(out["card"] == [] and out["chequing"] == ("ok", "ok", []), f"drafts {out['card']} {out['chequing']}")
    check(run[-1] == "activated" and cur == 2 and sorted(r[1] for r in links) == ["matched_confirmation", "origin"], f"links {links} {cur}")
    check(out["balances"][0] in ("970.00", "970.0000") and out["balances"][1] in ("-70.00", "-70.0000"), f"balances {out['balances']}")
    return "chequing line matched the card statement's transfer journal; both rows link it; chequing 970, card -70 (counted once)"


@test("AT-XFER-03", "ISS-021; 9051 V-14 (a statement line that would post a transfer into another account inside that account's "
                    "live statement is held HOLD:COVERED; naming the journal instead is ok; a row of the same account holding the "
                    "journal still refuses the match)")
def t_second_side_held(server, ev):
    H = C20.household(server, "bnx_c27x3")
    card = H.card["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=card, anchor_date="2026-01-01", amount="-100.00")
    _, B = C25.ai(H, [card, H.cad["account_currency_id"]])
    c = C20.stmt(H, B, "2026-03-01", "2026-03-31", "100.00", "70.00", [payment(H, "2026-03-15")], ac=H.card, sign="owed_positive")
    C20.approve_run(H, c)
    j = C4.one(H, "select posted_journal_id from bnx.posting_plan_item where plan_id = %s", (c["plan_id"],))[0]
    # the chequing statement posts the payment again as a transfer into the card: held (the card statement already has it)
    again = C20.stmt(H, B, "2026-03-01", "2026-03-31", "1000.00", "970.00", [
        {"date": "2026-03-14", "amount": "-30.00", "description": "SYNTHETIC CARD PAYMENT", "economic_type": "card_repayment",
         "lines": [{"ledger_account_id": H.cad["ledger_account_id"], "currency": "CAD", "amount": "-30.00"},
                   {"ledger_account_id": H.card["ledger_account_id"], "currency": "CAD", "amount": "30.00"}]}])
    H.cmd(B, "draft_withdraw", plan_id=again["plan_id"])
    # a later card statement may not name the journal the March card row already holds
    apr = C20.stmt(H, B, "2026-04-01", "2026-04-30", "70.00", "40.00",
                   [{"date": "2026-04-02", "amount": "-30.00", "description": "x", "matches_journal_id": str(j)}], ac=H.card, sign="owed_positive")
    H.close()
    out = {"again": (again["validation_result"].get("V-14"), again["hold_reasons"]), "same account": apr["validation_result"].get("V-13")}
    json.dump(out, open(os.path.join(ev, "AT-XFER-03.json"), "w"), indent=1, default=str)
    check(out["again"][0] == "HOLD:COVERED (seq 1 2026-03-14 in statement 2026-03-01..2026-03-31)" and "COVERED" in out["again"][1],
          f"again {out['again']}")
    check(out["same account"].startswith("HOLD:MATCH") and "already belongs" in out["same account"], f"same {out['same account']}")
    return "the second posting of the transfer held HOLD:COVERED; the card's own later statement may not take the journal again"


@test("AT-CORR-02", "ISS-020, ISS-022; 9051 (correcting a statement line's journal moves the row's link to the replacement; the "
                    "replacement may carry its own type; a forbidden type is refused; R30 shows no unmatched row)")
def t_correction_links(server, ev):
    H = C20.household(server, "bnx_c27cr")
    card = H.card["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=card, anchor_date="2026-01-01", amount="-100.00")
    _, B = C25.ai(H, [card, H.cad["account_currency_id"]])
    c = C20.stmt(H, B, "2026-03-01", "2026-03-31", "100.00", "70.00", [C20.ln(H, "2026-03-15", "-30.00", desc="Synthetic payment")],
                 ac=H.card, sign="owed_positive")
    C20.approve_run(H, c)
    j = C4.one(H, "select posted_journal_id from bnx.posting_plan_item where plan_id = %s", (c["plan_id"],))[0]
    src = C4.one(H, "select source_txn_id from bnx.source_txn_current_link where journal_id = %s", (j,))[0]
    rep = {"transaction_date": "2026-03-15", "description": "Synthetic payment",
           "lines": [{"ledger_account_id": H.card["ledger_account_id"], "currency": "CAD", "amount": "30.00"},
                     {"ledger_account_id": H.cad["ledger_account_id"], "currency": "CAD", "amount": "-30.00"}]}
    bad = expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "correct_transaction", journal_id=str(j), reason="synthetic",
                     replacement={**rep, "economic_type": "opening_balance"})
    r = H.cmd(H.owner, "correct_transaction", journal_id=str(j), reason="card payment, not a refund",
              replacement={**rep, "economic_type": "card_repayment"})
    nj = r["replacement_journal_id"]
    now = C4.one(H, "select journal_id::text from bnx.source_txn_current_link where source_txn_id = %s", (src,))[0]
    et = C4.one(H, "select bnx.effective_economic_type(%s)", (nj,))[0]
    r30 = H.q(H.owner, "r30_review_queue")
    unmatched = [i for i in r30.get("items") or [] if i["kind"] == "unmatched_source_row"]
    # a correction without a type keeps the original's type, as before
    r2 = H.cmd(H.owner, "correct_transaction", journal_id=nj, reason="synthetic second correction", replacement=rep)
    et2 = C4.one(H, "select bnx.effective_economic_type(%s)", (r2["replacement_journal_id"],))[0]
    now2 = C4.one(H, "select journal_id::text from bnx.source_txn_current_link where source_txn_id = %s", (src,))[0]
    H.close()
    out = {"bad": bad, "link": now, "replacement": nj, "type": et, "unmatched": unmatched, "type2": et2, "link2": now2,
           "replacement2": r2["replacement_journal_id"]}
    json.dump(out, open(os.path.join(ev, "AT-CORR-02.json"), "w"), indent=1, default=str)
    check("VALIDATION_FAILED" in bad, f"bad {bad}")
    check(now == str(nj) and et == "card_repayment" and unmatched == [], f"link {now} vs {nj}, type {et}, unmatched {unmatched}")
    check(now2 == str(r2["replacement_journal_id"]) and et2 == "card_repayment", f"second {now2} {et2}")
    return "row link follows each correction; replacement typed card_repayment (kept by a later correction without a type); R30 clean"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True)
    ap.add_argument("--only")
    ap.add_argument("--evidence", default=None)
    a = ap.parse_args()
    ev = a.evidence or os.path.join(h.ROOT, "EVIDENCE", "s4_core27", a.server)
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
    json.dump(summary, open(os.path.join(ev, "s4_core27_results.json"), "w"), indent=1)
    print(f"== {a.server}: {summary['pass']} PASS, {summary['fail']} FAIL, 0 SKIP in {summary['seconds']}s")
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
