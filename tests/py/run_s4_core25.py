#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""S4 statement records, matched hand entries and AI connection accounts (migration 9049; Issue-Log ISS-20261122-014/015/016;
docs/s4/S4_9049_Implementation_Notes.md). Synthetic data only.
Usage: run_s4_core25.py --server pg16|pg17 [--only PREFIX] [--evidence DIR]"""
import argparse, json, os, sys, time, traceback
import psycopg
import harness as h
import run_s4_core1 as C1
import run_s4_core3 as C3
import run_s4_core4 as C4
import run_s4_core11 as C11
import run_s4_core20 as C20

RESULTS, TESTS = [], []
check, expect_err = C1.check, C1.expect_err


def test(tid, ref):
    def deco(fn):
        TESTS.append((tid, ref, fn)); return fn
    return deco


def ai(H, acs, cid="host-t"):
    """A consented AI connection (finance.read + finance.draft) and its bearer credential."""
    C3.client(H, cid=cid)
    r, v = C3.consent(H, ["finance.read", "finance.draft"], acs=acs, cid=cid)
    return r["connection_id"], {"kind": "bearer", "secret": C3.token(H, r, v, cid=cid)["access_token"]}


@test("AT-STREC-01", "ISS-016; G1; 9049 (an activated statement plan leaves its statement, a confirmed event, one source row per "
                     "line and each line's link to its journal; F6 reads the latest statement; idempotent)")
def t_records(server, ev):
    H = C20.household(server, "bnx_c25rec")
    card = H.card["account_currency_id"]
    H.cmd(H.owner, "set_opening", account_currency_id=card, anchor_date="2026-01-01", amount="-100.00")
    _, B = ai(H, [card, H.cad["account_currency_id"]])
    p = C20.stmt(H, B, "2026-01-01", "2026-01-31", "100.00", "160.00",
                 [C20.ln(H, "2026-01-05", "50.00"), C20.ln(H, "2026-01-09", "10.00", desc="Synthetic cafe")],
                 ac=H.card, sign="owed_positive", source_file_id="SyntheticDriveFile01")
    run = C20.approve_run(H, p)
    pid = p["plan_id"]
    sid = C4.one(H, "select statement_id from bnx.statement_event where event = 'confirmed' and payload->>'plan_id' = %s", (pid,))[0]
    srow = C4.one(H, "select period_start::text, period_end::text, opening_balance::text, closing_balance::text, sign_convention, "
                     "account_currency_id::text from bnx.statement where id = %s", (sid,))
    ev_ = C4.one(H, "select payload from bnx.statement_event where statement_id = %s", (sid,))[0]
    links = C4.sql(H, "select encode(s.source_fingerprint, 'hex'), s.amount::text, js.role, i.posted_journal_id = js.journal_id, "
                      "cl.journal_id = js.journal_id from bnx.posting_plan_item i "
                      "join bnx.source_txn s on encode(s.source_fingerprint, 'hex') = i.payload->>'source_fingerprint' "
                      "join bnx.journal_source js on js.source_txn_id = s.id "
                      "join bnx.source_txn_current_link cl on cl.source_txn_id = s.id where i.plan_id = %s order by i.seq", (pid,))
    again = C4.one(H, "select bnx.statement_record(%s, 1, %s)", (pid, H.owner_member_id if hasattr(H, "owner_member_id") else
                                                                  C4.one(H, "select approved_by from bnx.posting_plan where id = %s", (pid,))[0]))[0]
    f6 = H.q(H.owner, "f6_cards", as_of="2026-02-28")
    c = [x for x in f6["cards"] if x["account_currency_id"] == card][0]
    H.close()
    out = {"run": run, "statement": srow, "event": ev_, "links": links, "again": str(again), "f6": c}
    json.dump(out, open(os.path.join(ev, "AT-STREC-01.json"), "w"), indent=1, default=str)
    check(run[-1] == "activated", f"run {run}")
    check(list(srow) == ["2026-01-01", "2026-01-31", "100.0000", "160.0000", "owed_positive", card], f"statement {srow}")
    check(ev_["plan_id"] == pid and ev_["source_file_id"] == "SyntheticDriveFile01", f"event {ev_}")
    check(len(links) == 2 and all(r[2] == "origin" and r[3] and r[4] for r in links)
          and [r[1] for r in links] == ["-50.0000", "-10.0000"], f"links {links}")
    check(str(again) == str(sid), f"idempotent {again} vs {sid}")
    check(c["latest_statement"]["period_end"] == "2026-01-31" and c["latest_statement"]["closing_balance"] == "160.0000"
          and c["repayments_since_statement"] in ("0", "0.0000"), f"f6 {c}")
    return f"statement {sid} with 2 source rows linked to their journals; F6 latest statement 2026-01-31"


@test("AT-MATCH-01", "ISS-014; 9049 V-13 (a statement line names a posted hand entry: the line posts nothing, the hand entry "
                     "becomes its journal, the balance counts it once)")
def t_match(server, ev):
    H = C20.household(server, "bnx_c25m1")
    cad = H.cad["account_currency_id"]
    j = C11.post(H, "2026-03-05", "-40.00", H.cad, desc="Hand entry lunch")
    _, B = ai(H, [cad])
    p = C20.stmt(H, B, "2026-03-01", "2026-03-31", "1000.00", "950.00",
                 [{"date": "2026-03-06", "amount": "-40.00", "description": "SYNTHETIC RESTAURANT", "matches_journal_id": j},
                  C20.ln(H, "2026-03-10", "-10.00")])
    run = C20.approve_run(H, p)
    items = C4.sql(H, "select seq, posted_journal_id::text from bnx.posting_plan_item where plan_id = %s order by seq", (p["plan_id"],))
    n_j = C4.one(H, "select count(*) from bnx.journal_entry where approval_plan_id = %s", (p["plan_id"],))[0]
    bal = H.q(H.owner, "balances", account_currency_ids=[cad], as_of="2026-03-31")
    role = C4.one(H, "select js.role from bnx.journal_source js where js.journal_id = %s", (j,))[0]
    H.close()
    out = {"plan": p, "run": run, "items": items, "plan_journals": n_j, "balances": bal, "role": role}
    json.dump(out, open(os.path.join(ev, "AT-MATCH-01.json"), "w"), indent=1, default=str)
    check(p["hold_reasons"] == [] and p["validation_result"].get("V-13") == "ok", f"draft {p['validation_result']}")
    check(run[-1] == "activated" and items[0][1] == str(j) and n_j == 1, f"items {items} plan journals {n_j}")
    b = [x for x in bal["balances"] if x["account_currency_id"] == cad][0]
    check(b["amount"] in ("950.00", "950.0000"), f"balance {b}")
    check(role == "matched_confirmation", f"role {role}")
    return "matched line posted nothing; the hand entry is its journal; balance 950.00 (counted once)"


@test("AT-MATCH-02", "ISS-014; 9049 (refusals and holds: a matched line with a category, a wrong amount, a date 8 days away, "
                     "an entry already a statement line's, the same entry on two lines; worker re-check after a correction)")
def t_match_refusals(server, ev):
    H = C20.household(server, "bnx_c25m2")
    cad = H.cad["account_currency_id"]
    j = C11.post(H, "2026-03-05", "-40.00", H.cad, desc="Hand entry")
    _, B = ai(H, [cad])
    out = {}
    out["category"] = expect_err(C20.stmt, "VALIDATION_FAILED", H, B, "2026-03-01", "2026-03-31", "1000.00", "960.00",
                                 [C20.ln(H, "2026-03-05", "-40.00", matches_journal_id=j)])
    def held(lines, cl, pf="2026-03-01", pt="2026-03-31", op="1000.00"):
        p = C20.stmt(H, B, pf, pt, op, cl, lines)
        H.cmd(B, "draft_withdraw", plan_id=p["plan_id"])
        return p["validation_result"].get("V-13")
    out["amount"] = held([{"date": "2026-03-05", "amount": "-41.00", "description": "x", "matches_journal_id": j}], "959.00")
    out["date"] = held([{"date": "2026-03-13", "amount": "-40.00", "description": "x", "matches_journal_id": j}], "960.00")
    out["twice"] = held([{"date": "2026-03-05", "amount": "-40.00", "description": "x", "matches_journal_id": j},
                         {"date": "2026-03-06", "amount": "-40.00", "description": "y", "matches_journal_id": j}], "920.00")
    # the entry becomes a statement line's; a later statement may not name it again
    p = C20.stmt(H, B, "2026-03-01", "2026-03-31", "1000.00", "960.00",
                 [{"date": "2026-03-05", "amount": "-40.00", "description": "x", "matches_journal_id": j}])
    C20.approve_run(H, p)
    out["already"] = held([{"date": "2026-04-02", "amount": "-40.00", "description": "x", "matches_journal_id": j}], "920.00",
                          pf="2026-04-01", pt="2026-04-30", op="960.00")
    # an approved draft whose matched entry is corrected before posting goes stale
    j2 = C11.post(H, "2026-05-05", "-20.00", H.cad, desc="Hand entry 2")
    p2 = C20.stmt(H, B, "2026-05-01", "2026-05-31", "960.00", "960.00",
                  [{"date": "2026-05-05", "amount": "-20.00", "description": "x", "matches_journal_id": j2},
                   C20.ln(H, "2026-05-06", "20.00", desc="Refund", cat=H.groceries)])
    C4.approve(H, H.owner, p2)
    H.cmd(H.owner, "correct_transaction", journal_id=j2, reason="synthetic test")
    out["stale"] = C4.run_plan(H, p2["plan_id"])
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-MATCH-02.json"), "w"), indent=1, default=str)
    check("VALIDATION_FAILED" in out["category"], f"category {out['category']}")
    check(out["amount"].startswith("HOLD:MATCH") and "moves this account by -40" in out["amount"], f"amount {out['amount']}")
    check(out["date"].startswith("HOLD:MATCH") and "more than 7 days" in out["date"], f"date {out['date']}")
    check(out["twice"].startswith("HOLD:MATCH") and "two lines" in out["twice"], f"twice {out['twice']}")
    check(out["already"].startswith("HOLD:MATCH") and "already belongs" in out["already"], f"already {out['already']}")
    check(out["stale"][0] == "stale", f"stale {out['stale']}")
    return "category refused; amount, date, two lines, already linked held (HOLD:MATCH); corrected entry -> stale at posting"


@test("AT-GRANT-01", "ISS-015; 9049 (a member adds accounts they can see to their own AI connection; the AI then sees them; "
                     "invisible accounts, revoked connections and AI callers refused)")
def t_grant(server, ev):
    H = C20.household(server, "bnx_c25gr")
    cad = H.cad["account_currency_id"]
    r = H.cmd(H.owner, "create_account", kind="cash", label="Synthetic wallet", currencies=["CAD"])
    cash = r["account_currencies"][0]["account_currency_id"]
    cid, B = ai(H, [cad])
    before = [a["account_currency_id"] for a in H.q(B, "ledger_accounts")["accounts"]]
    g = H.cmd(H.owner, "grant_ai_connection_accounts", connection_id=cid, account_currency_ids=[cash, cad])
    after = [a["account_currency_id"] for a in H.q(B, "ledger_accounts")["accounts"]]
    listed = [c for c in H.q(H.owner, "ai_connections")["connections"] if c["connection_id"] == cid][0]
    out = {"before": before, "grant": g, "after": after, "listed": listed}
    out["invisible"] = expect_err(H.cmd, "NOT_VISIBLE", H.owner, "grant_ai_connection_accounts", connection_id=cid,
                                  account_currency_ids=["00000000-0000-4000-8000-000000000001"])
    out["ai_caller"] = expect_err(H.cmd, "FORBIDDEN", B, "grant_ai_connection_accounts", connection_id=cid, account_currency_ids=[cash])
    H.cmd(H.owner, "revoke_ai_connection", connection_id=cid)
    out["revoked"] = expect_err(H.cmd, "NOT_AVAILABLE", H.owner, "grant_ai_connection_accounts", connection_id=cid,
                                account_currency_ids=[cash])
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-GRANT-01.json"), "w"), indent=1, default=str)
    check(cash not in before and cash in after and cad in after, f"before {before} after {after}")
    check(g["added"] == [cash] and set(listed["account_currency_ids"]) == {cad, cash}, f"grant {g} listed {listed}")
    return "cash wallet added (cad already there); AI sees it; invisible, AI caller and revoked refused"


@test("AT-GRANT-02", "9092 (an account-currency whose UUID holds a Luhn-valid 9-digit run can be added to an AI connection: the "
                     "audit subject names the added accounts under an id key, where the SIN guard's UUID exemption applies)")
def t_grant_sin(server, ev):
    from run_s4_core23 import luhn_uuid
    H = C20.household(server, "bnx_c25gs")
    cad = H.cad["account_currency_id"]
    r = H.cmd(H.owner, "create_account", kind="cash", label="Synthetic wallet", currencies=["CAD"])
    cash = r["account_currencies"][0]["account_currency_id"]
    gen = luhn_uuid()                   # made at run time; the UUID is neither written to the evidence nor printed
    for _ in range(200):
        u = next(gen)
        if C4.one(H, "select bnx.sin_json_has(jsonb_build_object('added', jsonb_build_array(%s::text))), "
                     "bnx.sin_json_has(jsonb_build_object('added_account_currency_ids', jsonb_build_array(%s::text)))", (u, u)) == (True, False):
            break
    else:
        raise AssertionError("no test UUID found")
    # give the wallet that id: the row and every reference to it, in one transaction without triggers
    with psycopg.connect(h.dsn(H.server, "postgres", H.db)) as cx:
        refs = cx.execute("select c.conrelid::regclass::text, a.attname from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid "
                          "and a.attnum = c.conkey[1] where c.contype = 'f' and c.confrelid = 'bnx.account_currency'::regclass "
                          "and cardinality(c.conkey) = 1").fetchall()
        cx.execute("set local session_replication_role = replica")
        cx.execute("update bnx.account_currency set id = %s where id = %s", (u, cash))
        moved = sum(cx.execute(f"update {t} set {c} = %s where {c} = %s", (u, cash)).rowcount for t, c in refs)
        cx.commit()
    cid, B = ai(H, [cad])
    g = H.cmd(H.owner, "grant_ai_connection_accounts", connection_id=cid, account_currency_ids=[u])
    seen = u in [a["account_currency_id"] for a in H.q(B, "ledger_accounts")["accounts"]]
    keys, same = C4.one(H, "select (select array_agg(k order by k) from jsonb_object_keys(subject) k), "
                           "subject->'added_account_currency_ids' = jsonb_build_array(%s::text) from bnx_audit.audit_event "
                           "where command = 'grant_ai_connection_accounts' order by seq desc limit 1", (u,))
    guarded = expect_err(H.cmd, "SIN_CANDIDATE", H.owner, "grant_ai_connection_accounts", connection_id=cid, account_currency_ids=[u],
                         note=u.split("-")[-1][:9])
    H.close()
    out = {"added": g["added"] == [u], "seen by the AI": seen, "audit subject keys": keys, "audit names the account": same,
           "references moved": moved, "a SIN-shaped free value": guarded}
    json.dump(out, open(os.path.join(ev, "AT-GRANT-02.json"), "w"), indent=1, default=str)
    check(out["added"] and seen and same and keys == ["added_account_currency_ids", "connection_id"], f"{out}")
    return f"account added and seen by the AI; audit subject keys {keys}; a SIN-shaped free value still refused ({guarded})"


@test("AT-ACP-SIN-01", "F-SIN-3; 9049 (an account proposal whose UUID holds a Luhn-valid 9-digit run is approved: the keys of "
                       "the account and opening commands it runs carry no digits of the proposal id)")
def t_proposal_sin(server, ev):
    H = C4.household(server, "bnx_c25acp")
    i1 = H.inst("Synthetic Bank")["institution_id"]
    s1 = C4.signal(H, institution_id=i1, masked_reference="****4321", period_start="2026-01-01", period_end="2026-01-31",
                   closing_balance="500.00")
    s2 = C4.signal(H, institution_id=i1, masked_reference="****4321", period_start="2026-02-01", period_end="2026-02-28",
                   opening_balance="500.00")
    pid = H.cmd(H.member, "propose_account", signal_ids=[s1, s2])["proposals"][0]["proposal_id"]
    # a UUID whose digits the SIN guard would read as a candidate if they reached an audited free-text value
    bad = C4.one(H, "select u::text from (select gen_random_uuid() u from generate_series(1, 50000)) s "
                    "where bnx.sin_json_has(jsonb_build_object('idempotency_key', 'acct-proposal-' || u)) limit 1")[0]
    # the opening of the first statement, as fin.account.propose_from_statement records it (9045)
    C4.sql(H, "update bnx_intake.account_proposal set id = %s, opening = %s::jsonb where id = %s",
           (bad, json.dumps({"anchor_date": "2026-01-01", "amount": "400.00"}), pid))
    old_key = C4.one(H, "select bnx.sin_json_has(jsonb_build_object('idempotency_key', 'acct-proposal-' || %s::text))", (bad,))[0]
    r = H.cmd(H.owner, "resolve_account_proposal", proposal_id=bad, action="approve", kind="bank_deposit", label="Synthetic chequing")
    keys = [k for (k,) in C4.sql(H, "select idem_key from bnx.idempotency where idem_key like 'acct-proposal-%%' order by 1")]
    st = C4.one(H, "select state from bnx_intake.account_proposal where id = %s", (bad,))[0]
    H.close()
    out = {"proposal_id": bad, "old_key_is_candidate": old_key, "result": r, "keys": keys, "state": st}
    json.dump(out, open(os.path.join(ev, "AT-ACP-SIN-01.json"), "w"), indent=1, default=str)
    check(old_key is True, f"the crafted id is not a candidate under the old key: {bad}")
    check(st == "APPROVED" and r.get("account_id") and r.get("opening_set") is True, f"approval {st} {r}")
    check(len(keys) == 2 and not any(ch.isdigit() for k in keys for ch in k), f"keys {keys}")
    return f"proposal {bad} (a SIN candidate under the old key) approved with its opening; both command keys digit-free"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True)
    ap.add_argument("--only")
    ap.add_argument("--evidence", default=None)
    a = ap.parse_args()
    ev = a.evidence or os.path.join(h.ROOT, "EVIDENCE", "s4_core25", a.server)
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
    json.dump(summary, open(os.path.join(ev, "s4_core25_results.json"), "w"), indent=1)
    print(f"== {a.server}: {summary['pass']} PASS, {summary['fail']} FAIL, 0 SKIP in {summary['seconds']}s")
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
