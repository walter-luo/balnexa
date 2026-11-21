#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""S4 finding of the fourth live AI run (migration 9048; F-LIVE-10 of 2026-11-21, OD-LIVE-4): fin.draft.get_for_confirmation
states what a draft's state means (approved_at, posted, posted_ledger_version, superseded_by, awaiting_approval, state_meaning),
for the AI host and for the member alike, so that no host reads a posted draft as waiting for approval. Synthetic data only.
Usage: run_s4_core24.py --server pg16|pg17 [--only PREFIX] [--evidence DIR]"""
import argparse, json, os, sys, time, traceback
import harness as h
import run_s4_core1 as C1
import run_s4_core4 as C4
import run_s4_core20 as C20

RESULTS, TESTS = [], []
check, expect_err = C1.check, C1.expect_err
KEYS = ("state", "posted", "awaiting_approval", "approved_at", "posted_ledger_version", "posted_at", "superseded_by", "state_meaning")


def test(tid, ref):
    def deco(fn):
        TESTS.append((tid, ref, fn)); return fn
    return deco


def view(H, cred, pid):
    d = H.q(cred, "draft_get_for_confirmation", plan_id=pid)
    return {k: d.get(k) for k in KEYS}


@test("AT-STATE-01", "F-LIVE-10; 9048 (a draft's state and its meaning as the AI host and the member see it: waiting, on hold, "
                     "approved with posting pending, posted with its ledger version, superseded with its successor, withdrawn)")
def t_state(server, ev):
    H = C20.household(server, "bnx_c24st")
    cad = H.cad["account_currency_id"]
    B = C4.bearer(H, ["finance.read", "finance.draft"], acs=[cad])
    out = {}
    jan = C20.stmt(H, B, "2026-01-01", "2026-01-31", "1000.00", "960.00", [C20.ln(H, "2026-01-05", "-40.00")])
    out["waiting"] = [view(H, c, jan["plan_id"]) for c in (B, H.owner)]
    C4.approve(H, H.owner, jan)
    out["approved"] = view(H, B, jan["plan_id"])
    out["run"] = C4.run_plan(H, jan["plan_id"])
    out["posted"] = view(H, B, jan["plan_id"])
    out["ledger version"] = C4.one(H, "select activated_version from bnx.posting_batch where plan_id = %s", (jan["plan_id"],))[0]
    held = C20.stmt(H, B, "2026-02-01", "2026-02-28", "960.00", "900.00", [C20.ln(H, "2026-02-05", "-40.00")])
    out["held"] = view(H, B, held["plan_id"])
    fixed = C20.stmt(H, B, "2026-02-01", "2026-02-28", "960.00", "920.00", [C20.ln(H, "2026-02-05", "-40.00")],
                     supersedes_plan_id=held["plan_id"])
    out["superseded"] = view(H, B, held["plan_id"])
    H.cmd(B, "draft_withdraw", plan_id=fixed["plan_id"])
    out["withdrawn"] = view(H, B, fixed["plan_id"])
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-STATE-01.json"), "w"), indent=1, default=str)
    w = out["waiting"]
    check(w[0] == w[1] and w[0]["state"] == "frozen" and w[0]["awaiting_approval"] is True and w[0]["posted"] is False
          and w[0]["approved_at"] is None and w[0]["posted_ledger_version"] is None and w[0]["posted_at"] is None
          and w[0]["state_meaning"].startswith("Not posted. Waiting for a member to approve"), f"waiting {w}")
    a = out["approved"]
    check(a["state"] == "approved" and a["awaiting_approval"] is False and a["posted"] is False and a["approved_at"]
          and "Do not ask for approval again" in a["state_meaning"], f"approved {a}")
    p = out["posted"]
    check(out["run"][-1] == "activated" and p["state"] == "activated" and p["posted"] is True and p["awaiting_approval"] is False
          and p["approved_at"] and p["posted_ledger_version"] == out["ledger version"] and p["posted_ledger_version"] is not None and p["posted_at"]
          and p["state_meaning"].startswith("Approved and posted"), f"posted {p} lv {out['ledger version']}")
    check(out["held"]["awaiting_approval"] is True and out["held"]["state_meaning"].startswith("Not posted. On hold"), f"held {out['held']}")
    s = out["superseded"]
    check(s["state"] == "superseded" and s["superseded_by"] == fixed["plan_id"] and s["awaiting_approval"] is False
          and s["state_meaning"].startswith("Replaced by a newer version"), f"superseded {s}")
    check(out["withdrawn"]["state"] == "void" and out["withdrawn"]["state_meaning"].startswith("Withdrawn"), f"withdrawn {out['withdrawn']}")
    return (f"frozen waiting (AI = member view), approved (posting pending), activated at ledger version {p['posted_ledger_version']}, "
            f"held, superseded by its successor, void")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True)
    ap.add_argument("--only")
    ap.add_argument("--evidence", default=None)
    a = ap.parse_args()
    ev = a.evidence or os.path.join(h.ROOT, "EVIDENCE", "s4_core24", a.server)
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
    json.dump(summary, open(os.path.join(ev, "s4_core24_results.json"), "w"), indent=1)
    print(f"== {a.server}: {summary['pass']} PASS, {summary['fail']} FAIL, 0 SKIP in {summary['seconds']}s")
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
