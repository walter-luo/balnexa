#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""S4 findings of the second and third live AI runs (migration 9047; F-LIVE-9, F-SIN-2 of 2026-11-21): fin.draft.check_statement
runs the statement checks and stores nothing (no draft, audit entry or idempotency record; a superseded draft stays as it was;
the same refusals as fin.draft.create_statement), and a merge of account proposals is no longer refused at random when the
target's UUID holds a Luhn-valid 9-digit run; 9089: nor a command text or an operating-log entry naming such a UUID (AT-SIN-04).
Synthetic data only; the test digits are made at run time, never written here.
Usage: run_s4_core23.py --server pg16|pg17 [--only PREFIX] [--evidence DIR]"""
import argparse, json, os, sys, time, traceback
import harness as h
import run_s4_core1 as C1
import run_s4_core4 as C4
import run_s4_core20 as C20

RESULTS, TESTS = [], []
check, expect_err = C1.check, C1.expect_err


def test(tid, ref):
    def deco(fn):
        TESTS.append((tid, ref, fn)); return fn
    return deco


def counts(H):
    return C4.one(H, "select (select count(*) from bnx.posting_plan), (select count(*) from bnx_audit.audit_event), "
                     "(select count(*) from bnx.idempotency)")


@test("AT-CHK-01", "F-LIVE-9; 9047 (fin.draft.check_statement answers what fin.draft.create_statement would, holds and texts "
                   "included, and stores nothing: no draft, no audit entry, no idempotency record; with supersedes_plan_id the "
                   "open draft stays frozen; the AI then submits once)")
def t_check(server, ev):
    H = C20.household(server, "bnx_c23chk")
    B = C4.bearer(H, ["finance.read", "finance.draft"], acs=[H.cad["account_currency_id"]])
    out = {}
    args = dict(account_currency_id=H.cad["account_currency_id"], period_from="2026-01-01", period_to="2026-01-31",
                opening_balance="1000.00", closing_balance="950.00", sign_convention="asset_positive")
    bad = [C20.ln(H, "2026-01-05", "-40.00")]                                   # misread: closing says -50
    good = [C20.ln(H, "2026-01-05", "-40.00"), C20.ln(H, "2026-01-20", "-10.00", needs_review=True)]
    c0 = counts(H)
    out["bad"] = H.cmd(B, "check_statement", lines=bad, **args)
    out["good"] = H.cmd(B, "check_statement", lines=good, **args)
    out["after checks"] = counts(H) == c0
    p = H.cmd(B, "draft_statement", lines=good, **args)
    out["same as draft"] = (p["hold_reasons"], p["validation_result"]) == (out["good"]["hold_reasons"], out["good"]["validation_result"])
    c1 = counts(H)
    sup = H.cmd(B, "check_statement", lines=good[:1] + [C20.ln(H, "2026-01-20", "-10.00")], supersedes_plan_id=p["plan_id"], **args)
    out["superseding check"] = (sup["hold_reasons"], C4.one(H, "select state from bnx.posting_plan where id = %s", (p["plan_id"],))[0],
                                counts(H) == c1)
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-CHK-01.json"), "w"), indent=1, default=str)
    check(out["bad"]["stored"] is False and out["bad"]["hold_reasons"] == ["BALANCE_CHAIN"]
          and out["bad"]["validation_result"]["V-04"] == "HOLD:BALANCE_CHAIN (ledger sign: opening 1000 + lines -40 = 960, closing 950)"
          and "plan_id" not in out["bad"], f"bad {out['bad']}")
    check(out["good"]["hold_reasons"] == ["REVIEW_QUEUE"] and out["good"]["continuity"]["status"] == "first" and out["after checks"],
          f"good {out['good']} stored nothing {out['after checks']}")
    check(out["same as draft"] and out["superseding check"] == ([], "frozen", True), f"same {out['same as draft']} sup {out['superseding check']}")
    return "misread -> BALANCE_CHAIN with figures, nothing stored; good reading -> REVIEW_QUEUE as the draft then got; a superseding check leaves the draft frozen"


@test("AT-CHK-02", "F-LIVE-9; 9047 (the check refuses what the draft refuses: an account the connection may not see, a connection "
                   "without finance.draft, a missing field; nothing is stored)")
def t_check_refusals(server, ev):
    H = C20.household(server, "bnx_c23ref")
    B = C4.bearer(H, ["finance.read", "finance.draft"], acs=[H.cad["account_currency_id"]])
    R = C4.bearer(H, ["finance.read"], acs=[H.cad["account_currency_id"]])
    args = dict(period_from="2026-01-01", period_to="2026-01-31", opening_balance="1000.00", closing_balance="960.00",
                sign_convention="asset_positive", lines=[C20.ln(H, "2026-01-05", "-40.00")])
    c0 = counts(H)
    out = {"refusals": [
        expect_err(H.cmd, "NOT_AVAILABLE", B, "check_statement", account_currency_id=H.card["account_currency_id"], **args),
        expect_err(H.cmd, "SCOPE_NOT_CONSENTED", R, "check_statement", account_currency_id=H.cad["account_currency_id"], **args),
        expect_err(H.cmd, "VALIDATION_FAILED", B, "check_statement", account_currency_id=H.cad["account_currency_id"],
                   **{k: v for k, v in args.items() if k != "closing_balance"})]}
    out["unchanged"] = counts(H) == c0
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-CHK-02.json"), "w"), indent=1, default=str)
    check(len(out["refusals"]) == 3 and out["unchanged"], f"{out}")
    return "NOT_AVAILABLE, SCOPE_NOT_CONSENTED, VALIDATION_FAILED; nothing stored"


def luhn_uuid():
    """A UUID whose last group starts with a Luhn-valid 9-digit run the SIN detector reports (made at run time)."""
    import random
    rnd = random.Random(9047)
    while True:
        body = [rnd.randint(1, 7)] + [rnd.randint(0, 9) for _ in range(7)]
        s = sum(d if i % 2 == 0 else (d * 2 - 9 if d * 2 > 9 else d * 2) for i, d in enumerate(body))
        digits = "".join(map(str, body)) + str((10 - s % 10) % 10)
        yield f"abcdefab-cdef-4abc-8def-{digits}abc"


@test("AT-SIN-02", "F-SIN-2; 9047 (a merge whose target UUID holds a Luhn-valid 9-digit run is no longer refused as SIN_CANDIDATE; "
                   "the guard still refuses a SIN in a free-text field)")
def t_merge_uuid(server, ev):
    H = C4.household(server, "bnx_c23sin")
    out = {}
    gen = luhn_uuid()
    for _ in range(200):
        u = next(gen)
        if C4.one(H, "select bnx.sin_json_has(jsonb_build_object('merge_into', %s::text)), "
                     "bnx.sin_json_has(jsonb_build_object('merge_into_id', %s::text))", (u, u)) == (True, False):
            break
    else:
        raise AssertionError("no test UUID found")
    a = C4.signal(H, period_start="2026-01-01")
    b = C4.signal(H, period_start="2026-02-01", holder_names=["BO SAMPLE"])
    ps = H.cmd(H.member, "propose_account", signal_ids=[a])["proposals"] + H.cmd(H.member, "propose_account", signal_ids=[b])["proposals"]
    C4.sql(H, "update bnx_intake.account_proposal set id = %s where id = %s", (u, ps[1]["proposal_id"]))
    r = H.cmd(H.owner, "resolve_account_proposal", proposal_id=ps[0]["proposal_id"], action="merge", merge_into=u)
    out["merged"] = C4.one(H, "select state, merged_into::text = %s from bnx_intake.account_proposal where id = %s", (u, ps[0]["proposal_id"]))
    out["result keys"] = sorted(r)        # the values are not kept: the run-time digits stay out of the evidence (SIN scan)
    out["still guarded"] = expect_err(H.cmd, "SIN_CANDIDATE", H.owner, "resolve_account_proposal", proposal_id=u,
                                      action="reject", label=u.split("-")[-1][:9])
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-SIN-02.json"), "w"), indent=1, default=str)
    check(out["merged"] == ("MERGED", True), f"merged {out['merged']} {r}")
    return f"merge into a UUID with a Luhn-valid run accepted ({out['merged'][0]}); a SIN-shaped label still refused ({out['still guarded']})"



# the UUID parameters audited under another key (9047 merge_into, 9088 revision_of); any other command parameter that carries a
# UUID must have a key the SIN guard's UUID exemption covers (last token id, ids, uuid, ...), or a random UUID can refuse it
RENAMED_UUID_PARAMS = {"cmd_resolve_account_proposal.merge_into": "merge_into_id", "cmd_file_tax_document.revision_of": "revision_of_id"}


@test("AT-SIN-03", "9088 (static: every UUID parameter of a command's input schema sits under a key the SIN guard exempts, or is "
                   "audited under one; the reassignment's audit subject uses id keys; AT-REG-18 runs a Luhn-run institution UUID)")
def t_uuid_keys(server, ev):
    import re
    H = C4.household(server, "bnx_c23uuid")
    with C1.migrator(H.server, H.db) as cx:
        toks = set(cx.execute("select jsonb_array_elements_text(bnx.sin_detector_spec()->'hex_exempt'->'key_tokens')").fetchall())
        toks = {t[0] for t in toks}
        rows = cx.execute("select p.proname, obj_description(p.oid, 'pg_proc'), p.prosrc from pg_proc p join pg_namespace n on n.oid = p.pronamespace "
                          "where n.nspname = 'bnx' and p.proname like 'cmd\\_%%'").fetchall()
    H.close()
    found, srcs = [], {}

    def last(k):
        t = [x for x in re.split(r"[_\W]+", k.lower()) if x]
        return t[-1] if t else ""

    def walk(fn, sc, key):
        if not isinstance(sc, dict):
            return
        items = sc.get("items") if isinstance(sc.get("items"), dict) else {}
        if (sc.get("format") == "uuid" or items.get("format") == "uuid") and key is not None and last(key) not in toks:
            found.append(f"{fn}.{key}")
        for k, v in (sc.get("properties") or {}).items():
            walk(fn, v, k)
        if items.get("properties"):
            walk(fn, items, key)

    for fn, c, src in rows:
        srcs[fn] = src
        try:
            d = json.loads(c or "")
        except ValueError:
            continue
        if d.get("kind") == "command":
            walk(fn, d.get("input_schema") or {}, None)
    renamed = {k: (f"'{v}'" in srcs[k.split(".")[0]]) for k, v in RENAMED_UUID_PARAMS.items()}
    subject = re.search(r"bnx\.audit\(a, 'reassign_account_institution', jsonb_build_object\(([^;]*)\), cmd", srcs["cmd_reassign_account_institution"])
    subject_keys = sorted(re.findall(r"'([a-z_]+)',", subject.group(1))) if subject else None
    out = {"uuid params under other keys": sorted(found), "renamed in the audit payload": renamed, "reassign subject keys": subject_keys}
    json.dump(out, open(os.path.join(ev, "AT-SIN-03.json"), "w"), indent=1)
    check(sorted(found) == sorted(RENAMED_UUID_PARAMS) and all(renamed.values())
          and subject_keys == ["account_id", "event_id", "from_institution_id", "to_institution_id"], f"{out}")
    return (f"{len(rows)} commands: UUID parameters outside the exempt keys are only {sorted(found)}, each audited under an id key; the "
            f"reassignment's subject keys are {subject_keys}")


def _oplog_entry(text):
    body = {"Operating events": text, "Current status": "ok", "Open items": "none", "Unfinished work": "none", "Planned items": "none"}
    return "Session synthetic (test)\n" + "\n".join(f"{p}\n{v}" for p, v in body.items())


@test("AT-SIN-04", "9089 (record ids are references: a UUID whose last group holds a Luhn-valid run of nine is not read as a SIN "
                   "inside a command text, as a key or in an array (bnx.sin_ids_blanked, the command guard of bnx.idem_begin), nor in "
                   "an operating-log entry (sys.oplog.check_entry; AT-BR-S33 failed at random on it); a SIN beside it is still found; "
                   "PR86-F06: only a UUID that stands on its own is set aside, and a SIN label next to its run still refuses)")
def t_uuid_in_text(server, ev):
    H = C4.household(server, "bnx_c23txt")
    gen = luhn_uuid()
    for _ in range(200):
        u = next(gen)
        if C4.one(H, "select bnx.sin_json_has(jsonb_build_object('note', 'see record ' || %s::text))", (u,))[0]:
            break
    else:
        raise AssertionError("no test UUID found")
    run = u.split("-")[-1][:9]          # the Luhn-valid run, made at run time; neither it nor u is written to the evidence

    def has(doc):
        return C4.one(H, "select bnx.sin_json_has(bnx.sin_ids_blanked(%s::jsonb))", (json.dumps(doc),))[0]

    def guard(doc):                     # the command guard of bnx.idem_begin
        return C4.one(H, "select bnx.sin_command_has(%s::jsonb)", (json.dumps(doc),))[0]
    out = {"the raw text is read as a SIN": True,
           "text naming the id": has({"note": f"see record {u}"}),
           "guard: text naming the id": guard({"note": f"see record {u}", "merge_into": u}),
           "id as a key": has({u: "kept"}),
           "array of texts": has({"lines": [f"merged {u}", "ok"]}),
           "SIN beside the id": has({"note": f"see record {u}, label {run}"}),
           "SIN under an id key": has({u: f"label {run}"}),
           "SIN label next to the id": guard({"note": f"SIN on file: {u}"}),
           "id glued to other letters": guard({"note": f"ref{u}"}),
           "provider field elsewhere": guard({"taxpayer_ids": [f"T-{run}-abcdefgh"]}),
           "keys kept apart": C4.one(H, "select (select count(*) from jsonb_object_keys(bnx.sin_ids_blanked(%s::jsonb)))",
                                     (json.dumps({u: 1, "x": 2}),))[0]}
    ok = H.q(H.owner, "oplog_entry_check", entry=_oplog_entry(f"Session {u} ended; its handoff was read"))
    lab = H.q(H.owner, "oplog_entry_check", entry=_oplog_entry(f"Session ended; SIN record {u}"))
    out["oplog entry with a SIN label next to the id"] = "EXCLUDED_FIELD:SIN" in lab["problems"]
    bad = H.q(H.owner, "oplog_entry_check", entry=_oplog_entry(f"Session {u} ended; label {run}"))
    out["oplog entry naming the id"] = [ok["ok"], ok["problems"]]
    out["oplog entry with a SIN beside it"] = "EXCLUDED_FIELD:SIN" in bad["problems"]
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-SIN-04.json"), "w"), indent=1)
    check(not out["text naming the id"] and not out["guard: text naming the id"] and not out["id as a key"] and not out["array of texts"] and out["keys kept apart"] == 2, f"{out}")
    check(out["SIN beside the id"] and out["SIN under an id key"], f"{out}")
    check(out["oplog entry naming the id"] == [True, []] and out["oplog entry with a SIN beside it"], f"{out}")
    check(out["SIN label next to the id"] and out["id glued to other letters"] and out["provider field elsewhere"]
          and out["oplog entry with a SIN label next to the id"], f"{out}")
    return ("a Luhn-run UUID in a text, a key or an array is blanked before the scan, keys kept apart; a SIN beside it or under it is "
            "still found; the operating-log check accepts an entry naming the id and refuses one with a SIN beside it; a SIN label "
            "next to the id, an id glued to other letters and a provider-shaped value under taxpayer_ids are refused (PR86-F06)")


@test("AT-PRIV-01", "9089, PR86-F07 (field-aware free-text guard: a note, reason, comment, remark or summary holding a phone number, "
                    "street address, postal code or an account-number-shaped run is refused before anything is stored; statement "
                    "text under description keeps its reference numbers; values are made at run time and never written)")
def t_note_privacy(server, ev):
    import random
    rnd = random.Random()
    acct = "".join(rnd.choice("0123456789") for _ in range(12))
    phone = f"{rnd.randint(200, 999)} 555 {rnd.randint(1000, 9999)}"
    H = C4.household(server, "bnx_c23priv")

    def probs(doc):
        return C4.one(H, "select bnx.note_text_problems(%s::jsonb)", (json.dumps(doc),))[0]
    out = {
        "note: account number": probs({"note": f"transfer to acct {acct}"}),
        "nested reason: phone": probs({"items": [{"reason": f"call {phone}"}]}),
        "summary list: address": probs({"summary": ["ok", f"{rnd.randint(10, 999)} Synthetic Street"]}),
        "comment: postal code": probs({"comment": "mail to M5V 2T6"}),
        "note: clean": probs({"note": "rent for March, paid 2026-03-01 at 09:30, record 3f2a1b4c-0000-4000-8000-000000000001"}),
        "description: reference kept": probs({"lines": [{"description": f"E-TRANSFER REF {acct}", "note": "ok"}]}),
    }
    j = H.expense(H.owner, "25.00", date="2026-03-01")["journal_id"]
    try:
        H.cmd(H.owner, "handoff_prepare", journal_id=j, recipient={"label": "Synthetic peer", "system_code": "TCFO"}, note=f"call {phone}")
        out["handoff note with a phone"] = "accepted"
    except Exception as e:  # noqa: BLE001
        msg = str(e)
        out["handoff note with a phone"] = ("VALIDATION_FAILED" in msg and "EXCLUDED_FIELD:PHONE in $.note" in msg and phone not in msg)
    ok = H.cmd(H.owner, "handoff_prepare", journal_id=j, recipient={"label": "Synthetic peer", "system_code": "TCFO"}, note="to corporate")
    out["handoff note clean"] = bool(ok.get("message_id"))
    H.close()
    json.dump(out, open(os.path.join(ev, "AT-PRIV-01.json"), "w"), indent=1)
    check(out["note: account number"] == ["EXCLUDED_FIELD:ACCOUNT_NUMBER in $.note"]
          and "EXCLUDED_FIELD:PHONE in $.items[0].reason" in out["nested reason: phone"]
          and out["summary list: address"] == ["EXCLUDED_FIELD:ADDRESS in $.summary"]
          and out["comment: postal code"] == ["EXCLUDED_FIELD:ADDRESS in $.comment"]
          and out["note: clean"] == [] and out["description: reference kept"] == []
          and out["handoff note with a phone"] is True and out["handoff note clean"], f"{out}")
    return ("notes, reasons, comments and summaries (at any depth, strings or lists) holding an account-number run, a phone number, a "
            "street address or a postal code are named by kind and path, never by value; dates, times and record ids pass; a "
            "statement description keeps its reference number; handoff_prepare with a phone in its note is refused "
            "(VALIDATION_FAILED, kind and path only) and a clean note is accepted")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True)
    ap.add_argument("--only")
    ap.add_argument("--evidence", default=None)
    a = ap.parse_args()
    ev = a.evidence or os.path.join(h.ROOT, "EVIDENCE", "s4_core23", a.server)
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
    json.dump(summary, open(os.path.join(ev, "s4_core23_results.json"), "w"), indent=1)
    print(f"== {a.server}: {summary['pass']} PASS, {summary['fail']} FAIL, 0 SKIP in {summary['seconds']}s")
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
