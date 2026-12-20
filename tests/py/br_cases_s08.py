# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-S08, AT-BR-S31, AT-BR-S32 (BR-IN-2..4, BR-IN-10, BR-IN-11, BR-AI-1; CR-01): bulk intake. A simulated AI host
works through a batch of synthetic files the way the BR describes: it registers every file by the SHA-256 of its bytes and
its origin, records one outcome per file (read with the facts it extracted, or why not), and asks Balnexa to plan the
batch. Balnexa checks every statement's balances, drafts statements, pairs transfers between household accounts, and
gives the Owner one summary; the Owner confirms scanned (OCR) statements one document at a time and approves the clean
group in one decision in the app.

The host here is a test double: "reading" a file means sending the facts the fixture lists for it. Reading real formats
(PDF text layers, OCR of photos, Drive and mail access) is a provider case: S08 `drive` and S31 `host_reading` run the
same batch with the facts a real host recorded in a provider session (br_provider.py), and stay NOT_TESTED until every
host the register names has a complete recorded session.
Expected values come only from tests/oracle/br_oracle.py over the committed fixtures."""
import copy
from decimal import Decimal
import json
import os

import harness as h  # noqa: F401 - imported for the shared connection helpers used through W2/C4
import run_br_acceptance as R
import run_s4_core1 as C1
import run_s4_core4 as C4
import br_cases_wp2 as W2
import br_oracle as O
import br_provider as P

# ------------------------------------------------------------------------------------------------ the simulated host


def setup(server, fx):
    H = W2.world(server, fx)
    for e in fx["events"]:
        W2.apply(H, e)
    H.s08_acid = {n: a["account_currency_id"] for n, a in H.acs.items()}
    H.s08_name = {v: k for k, v in H.s08_acid.items()}
    H.s08_ai = C4.bearer(H, ["finance.read", "finance.draft"], acs=sorted(H.s08_acid.values()))
    return H


def counter(H, fx, acct, c):
    if c.startswith("acct:"):
        return H.acs[c[5:]]["ledger_account_id"]
    _, kind, name = c.split(":", 2)
    return W2.category(H, kind, name, fx["accounts"][acct]["currency"])


def extract(H, fx, e):
    """The facts a host sends for one statement it read: never the file's content."""
    acct = e["account"]
    x = {"account_currency_id": H.s08_acid[acct], "sign_convention": "asset_positive", "period_from": e["period_from"],
         "period_to": e["period_to"], "amount_source": e["amount_source"], "institution": fx["accounts"][acct]["institution"],
         "lines": []}
    if "opening" in e:
        x["opening_balance"] = e["opening"]
    if "closing" in e:
        x["closing_balance"] = e["closing"]
    if "part" in e:
        x["part"] = e["part"]
    for ln in e["lines"]:
        y = {"date": ln["date"], "amount": ln["amount"], "description": ln["description"],
             "counter_ledger_account_id": counter(H, fx, acct, ln["counter"])}
        if ln.get("uncertain"):
            y["uncertain"] = True
        x["lines"].append(y)
    return x


def fhash(f):
    return O.file_hash(f)


def registrations(ik, order):
    out = []
    by = {f["name"]: f for f in ik["files"]}
    for n in order:
        f = by[n]
        size = len(f["content"].encode())
        out.append({"file_hash": fhash(f), "media_type": f["media_type"], "size_bytes": size, "channel": f["channel"],
                    "origin_id": f["origin"]})
        for a in f.get("also", []):
            out.append({"file_hash": fhash(f), "media_type": f["media_type"], "size_bytes": size, "channel": a["channel"],
                        "origin_id": a["origin"]})
    return out


def read_file(H, fx, cred, batch, f, neg=None):
    """One file, one atomic outcome. A file outside the selection is first offered as read and refused (OUT_OF_SCOPE);
    a file that fails is recorded as failed, with a reason code, and read again."""
    hx = fhash(f)
    for _ in range(f.get("fail_first", 0)):
        H.cmd(cred, "intake_file_result", batch_id=batch, file_hash=hx, outcome="failed", reason="read_timeout")
    if f["outcome"] == "read":
        return H.cmd(cred, "intake_file_result", batch_id=batch, file_hash=hx, outcome="read",
                     extracts=[extract(H, fx, e) for e in f["extracts"]])
    if f["outcome"] == "out_of_scope" and f.get("extracts"):
        m = C1.expect_err(H.cmd, "OUT_OF_SCOPE", cred, "intake_file_result", batch_id=batch, file_hash=hx, outcome="read",
                          extracts=[extract(H, fx, e) for e in f["extracts"]])
        if neg is not None:
            neg.setdefault("out_of_scope_read_refused", []).append(f["name"] if "OUT_OF_SCOPE" in m else m)
    return H.cmd(cred, "intake_file_result", batch_id=batch, file_hash=hx, outcome=f["outcome"])


def open_batch(H, cred, ik, title="Synthetic bulk intake"):
    return H.cmd(cred, "intake_open_batch", title=title, selection=ik["selection"])["batch_id"]


def host_read(H, fx, ik, cred, batch, order, neg=None, stop_after=None):
    """Read the files of the batch in the given order, skipping files already settled (a resumed host asks the batch)."""
    by = {f["name"]: f for f in ik["files"]}
    states = {x["file_hash"]: x["state"] for x in H.q(cred, "intake_batch", batch_id=batch)["files"]}
    done = 0
    for n in order:
        f = by[n]
        if states.get(fhash(f)) not in ("pending", "failed"):
            continue
        if stop_after is not None and done >= stop_after:
            break
        read_file(H, fx, cred, batch, f, neg)
        states[fhash(f)] = f["outcome"]
        done += 1
    return done


def owner_confirm(H, ik, batch):
    by = {f["name"]: f for f in ik["files"]}
    for n, corr in sorted(ik.get("ocr_confirm", {}).items()):
        H.cmd(H.owner, "intake_confirm_document", batch_id=batch, file_hash=fhash(by[n]),
              corrections=[{"extract": c["extract"], "line": c["line"], "amount": c["amount"]} for c in corr])


def plan_row(H, pid):
    with H.definer() as cx:
        r = cx.execute("select encode(plan_hash, 'hex'), encode(scope_digest, 'hex'), state from bnx.posting_plan where id = %s",
                       (pid,)).fetchone()
    return {"plan_id": str(pid), "plan_hash": r[0], "scope_digest": r[1], "state": r[2]}


def set_hash(H, member_id, ids):
    with H.definer() as cx:
        return cx.execute("select bnx.plan_set_hash(%s::uuid, %s::uuid[])", (member_id, list(ids))).fetchone()[0]


def post_all(H, ids):
    out = []
    for pid in ids:
        st = [H.worker.call("wrk_post_plan_chunk", pid)]
        while st[-1] == "executing":
            st.append(H.worker.call("wrk_post_plan_chunk", pid))
        if st[-1] == "sealed":
            st.append(H.worker.call("wrk_activate_plan", pid))
        out.append(st[-1])
    return out


def approve_and_post(H, batch):
    """The Owner's decisions in the app: the clean group in one approval, then each confirmed OCR statement on its own."""
    s = H.q(H.owner, "intake_batch", batch_id=batch)
    clean = s["clean_plan_ids"]
    r = H.cmd(H.owner, "approve_plan_set", plan_ids=clean, set_hash=s["set_hash"]) if clean else None
    states = post_all(H, clean)
    s = H.q(H.owner, "intake_batch", batch_id=batch)
    ocr = [x["plan_id"] for x in s["statements"] if x["amount_source"] == "ocr" and x["status"] == "drafted"
           and x["plan_state"] == "frozen" and not x["hold_reasons"]]
    for pid in ocr:
        C4.approve(H, H.owner, plan_row(H, pid))
    states += post_all(H, ocr)
    return r, states, clean, ocr


def run_intake(H, fx, ik, order, confirm=True, neg=None):
    batch = open_batch(H, H.s08_ai, ik)
    reg = H.cmd(H.s08_ai, "intake_register_files", batch_id=batch, files=registrations(ik, order))
    host_read(H, fx, ik, H.s08_ai, batch, order, neg)
    H.cmd(H.s08_ai, "intake_plan", batch_id=batch)
    if confirm and ik.get("ocr_confirm"):
        owner_confirm(H, ik, batch)
        H.cmd(H.s08_ai, "intake_plan", batch_id=batch)
    return batch, reg

# ------------------------------------------------------------------------------------------------ projections


def dec(x):
    return f"{Decimal(x):.2f}"


def statements(H, s, by_file=None):
    """The batch summary in the oracle's shape: statement key with the account's fixture name, exceptions, findings, checks."""
    out = {}
    for x in s["statements"]:
        acct = H.s08_name[x["account_currency_id"]]
        key = x["statement_key"].replace(x["account_currency_id"], acct, 1)
        ch, co = x["checks"].get("chain"), x["checks"].get("continuity")
        y = {"key": key, "exceptions": sorted(x["exceptions"]), "findings": sorted(x["findings"]),
             "chain": ch and {"status": ch["status"], "computed_closing": dec(ch["computed_closing"]), "difference": dec(ch["difference"])},
             "continuity": co and ({"status": "first"} if co["status"] == "first" else {"status": co["status"], "difference": dec(co["difference"])}),
             "ocr": x["amount_source"] == "ocr", "uncertain_lines": x["checks"].get("uncertain_lines", [])}
        name = key
        if by_file is not None:
            hx = x["sources"][0]["file_hash"]
            name = by_file[hx]
        out[name] = y
    return out


def balances(H, as_of):
    out = {}
    for n, acid in sorted(H.s08_acid.items()):
        b = H.q(H.owner, "balances", as_of=as_of, account_currency_ids=[acid])["balances"][0]["amount"]
        out[n] = dec(b)
    return out


def journals(H):
    """Every visible non-opening journal touching the fixture accounts, normalized (names, not ids)."""
    names = {a["ledger_account_id"]: n for n, a in H.acs.items()}
    with H.definer() as cx:
        v = cx.execute("select version from bnx.ledger_state").fetchone()[0]
        cats = dict(cx.execute("select id::text, coalesce(name::text, kind::text) from bnx.ledger_account").fetchall())
        rows = cx.execute(
            "select j.id, j.economic_type, j.transaction_date::text, j.description, l.ledger_account_id::text, l.amount::text "
            "from bnx.visible_at(%s) x join bnx.journal_entry j on j.id = x.journal_id join bnx.journal_line l on l.journal_id = j.id "
            "where j.economic_type <> 'opening_balance' and j.id in (select journal_id from bnx.journal_line where ledger_account_id = any(%s::uuid[]))",
            (v, list(names))).fetchall()
    js = {}
    for jid, et, d, desc, la, amt in rows:
        js.setdefault(jid, [et, d, desc, []])[3].append((names.get(la) or cats.get(la, la), dec(amt)))
    return sorted(json.dumps([et, d, desc, sorted(ls)]) for et, d, desc, ls in js.values())


def table_counts(H, batch):
    with H.definer() as cx:
        return {t: cx.execute(f"select count(*) from bnx.{t} where batch_id = %s", (batch,)).fetchone()[0]
                for t in ("intake_file", "intake_file_origin", "intake_extract", "intake_statement", "intake_transfer_pair")}


def project(H, fx, ik, batch):
    s = H.q(H.owner, "intake_batch", batch_id=batch)
    names = {fhash(f): f["name"] for f in ik["files"]}
    small = len([x for x in s["statements"]]) < 10
    return s, {
        "unique_files": len(s["files"]), "outcomes": s["outcomes"],
        "unread": sorted(names[x["file_hash"]] for x in s["unread"]), "unread_count": len(s["unread"]),
        "origins": sum(len(x["origins"]) for x in s["files"]),
        "statement_count": len([x for x in s["statements"] if x["period_from"]]),
        "statements": statements(H, s, names if small else None),
        "transfer_pairs": s["transfer_pairs"]}


def flat(d, prefix=""):
    out = {}
    for k, v in d.items():
        if isinstance(v, dict) and v:
            out.update(flat(v, f"{prefix}{k}."))
        else:
            out[f"{prefix}{k}"] = json.dumps(v, sort_keys=True) if isinstance(v, (dict, list)) else v
    return out


def code(msg, c):
    """An expected refusal: the code when the message carries it, else the whole message (a mismatch)."""
    return c if c in msg else msg


def full_compare(want, act, neg, H, server):
    e, a = flat(want), flat(act)
    keys = sorted(set(e) | set(a))
    for k in keys:
        e.setdefault(k, "<absent>")
    R.compare(e, a, keys)
    return {"expected": e, "actual": a, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}


def intake_expectation(exp):
    want = dict(exp)
    for k in ("exceptions", "gaps", "split_assembled", "ocr_statements", "clean", "clean_count"):
        want.pop(k, None)
    fin = want.pop("final")
    return want, fin

# ------------------------------------------------------------------------------------------------ AT-BR-S08


def _complete(server, fx, order, neg=None):
    H = setup(server, fx)
    ik = fx["intake"]
    batch, reg = run_intake(H, fx, ik, ik[order], neg=neg)
    s, act = project(H, fx, ik, batch)
    _, states, clean, ocr = approve_and_post(H, batch)
    act["clean_count"] = len(clean)
    act["final"] = {"balances": balances(H, fx["as_of"]), "movement_count": len(journals(H))}
    return H, batch, s, act, states


@R.case("AT-BR-S08", "order", "S08_bulk_intake.json")
def s08_order(server, fx, exp):
    """Three years, two banks, two currencies: the whole batch read in chronological order and, in another household, in
    shuffled order. Both give the oracle's outcomes, statements, checks, pairs and balances, and the same normalized ledger."""
    want = exp["intake"]
    w, fin = intake_expectation(want)
    w["clean_count"], w["final"] = want["clean_count"], fin
    neg = {}
    H1, b1, s1, a1, st1 = _complete(server, fx, "chronological", neg)
    try:
        j1 = journals(H1)
        neg["posting_states"] = sorted(set(st1))
        res = full_compare(w, a1, neg, H1, server)
    finally:
        H1.close()
    H2, b2, s2, a2, st2 = _complete(server, fx, "shuffled")
    try:
        j2 = journals(H2)
        if a2 != a1:
            raise R.Mismatch("shuffled order gives another batch projection: " + json.dumps(
                {k: (flat(a1).get(k), v) for k, v in flat(a2).items() if flat(a1).get(k) != v})[:2000])
        if j2 != j1:
            raise R.Mismatch(f"shuffled order gives another ledger: {sorted(set(j1) ^ set(j2))[:5]}")
        res["actual"]["order.shuffled_equal"] = True
        res["actual"]["order.journals"] = len(j1)
        return res
    finally:
        H2.close()


@R.case("AT-BR-S08", "resume", "S08_bulk_intake.json")
def s08_resume(server, fx, exp):
    """The host stops after every few files. Each stop leaves whole files only (a file's facts are one atomic command; a
    refused command leaves nothing), the batch shows what is still open, planning is refused while files are open, and
    nothing reaches the ledger. A resumed host continues from the batch, not from its memory. Registering the same files
    again in a new batch finds them all, drafts nothing and posts nothing."""
    ik = fx["intake"]
    want = exp["intake"]
    H = setup(server, fx)
    neg, act = {}, {}
    try:
        before = journals(H)
        batch = open_batch(H, H.s08_ai, ik)
        H.cmd(H.s08_ai, "intake_register_files", batch_id=batch, files=registrations(ik, ik["shuffled"]))
        by = {f["name"]: f for f in ik["files"]}
        # a refused command (an unknown extract field) leaves no part of the file behind
        f0 = next(f for f in ik["files"] if f["outcome"] == "read" and len(f["extracts"]) > 1)
        bad = [extract(H, fx, e) for e in f0["extracts"]]
        bad[-1]["file_text"] = "x"
        neg["unknown_field"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.s08_ai, "intake_file_result", batch_id=batch,
                                             file_hash=fhash(f0), outcome="read", extracts=bad)
        with H.definer() as cx:
            neg["partial_file_rows"] = cx.execute("select count(*) from bnx.intake_extract where batch_id = %s and file_sha256 = decode(%s, 'hex')",
                                                  (batch, fhash(f0))).fetchone()[0]
        checkpoints = []
        step = 7
        while True:
            n = host_read(H, fx, ik, H.s08_ai, batch, ik["shuffled"], stop_after=step)
            s = H.q(H.s08_ai, "intake_batch", batch_id=batch)
            if s["open_files"] == 0:
                break
            checkpoints.append((n, s["open_files"]))
            C1.expect_err(H.cmd, "FILES_PENDING", H.s08_ai, "intake_plan", batch_id=batch)
            if journals(H) != before:
                raise R.Mismatch("an interrupted batch reached the ledger")
        opens = [o for _, o in checkpoints]
        act["checkpoints_at_least_3"] = len(checkpoints) >= 3
        act["open_files_decrease"] = all(x > y for x, y in zip(opens, opens[1:]))
        act["plan_refused_while_open"] = "FILES_PENDING"
        act["ledger_untouched_while_open"] = True
        # a file that failed twice was retried and read; its attempts are on record
        fail = next(f for f in ik["files"] if f.get("fail_first"))
        s = H.q(H.s08_ai, "intake_batch", batch_id=batch)
        act["failed_then_read"] = next((x["state"], x["attempts"]) for x in s["files"] if x["file_hash"] == fhash(fail))
        # a repeated read of a settled file changes nothing
        f1 = next(f for f in ik["files"] if f["outcome"] == "read")
        r = H.cmd(H.s08_ai, "intake_file_result", batch_id=batch, file_hash=fhash(f1), outcome="read",
                  extracts=[extract(H, fx, e) for e in f1["extracts"]])
        act["repeat_read_changed"] = r["changed"]
        act["settled_rewrite"] = code(C1.expect_err(H.cmd, "INTAKE_FILE_STATE", H.s08_ai, "intake_file_result", batch_id=batch,
                                               file_hash=fhash(f1), outcome="corrupt_or_empty"), "INTAKE_FILE_STATE")
        H.cmd(H.s08_ai, "intake_plan", batch_id=batch)
        owner_confirm(H, ik, batch)
        H.cmd(H.s08_ai, "intake_plan", batch_id=batch)
        approve_and_post(H, batch)
        act["balances"] = balances(H, fx["as_of"])
        done = journals(H)
        act["movement_count"] = len(done)
        # the same files again in a new batch: every one is a duplicate, nothing is drafted or posted
        b2 = open_batch(H, H.s08_ai, ik, "Synthetic bulk intake again")
        reg = H.cmd(H.s08_ai, "intake_register_files", batch_id=b2, files=registrations(ik, ik["chronological"]))
        # the unread files of the first batch (protected, out of scope) are open again: the host records them again
        act["repeat.reopened"] = host_read(H, fx, ik, H.s08_ai, b2, ik["chronological"])
        p2 = H.cmd(H.s08_ai, "intake_plan", batch_id=b2)
        act["repeat.duplicates"] = reg["duplicates"]
        act["repeat.drafted"] = p2["drafted"]
        act["repeat.statements"] = len(p2["statements"])
        act["repeat.ledger_unchanged"] = journals(H) == done
        want_d = {"checkpoints_at_least_3": True, "open_files_decrease": True,
                  "plan_refused_while_open": "FILES_PENDING", "ledger_untouched_while_open": True,
                  "failed_then_read": ("read", fail["fail_first"]),  # attempts counts the failed reads on record "repeat_read_changed": False,
                  "settled_rewrite": "INTAKE_FILE_STATE", "repeat.reopened": want["unread_count"],
                  "balances": want["final"]["balances"], "movement_count": want["final"]["movement_count"],
                  "repeat.duplicates": want["outcomes"]["read"], "repeat.drafted": 0, "repeat.statements": 0,
                  "repeat.ledger_unchanged": True}
        neg["partial_file_rows_expected"] = 0
        if neg["partial_file_rows"] != 0:
            raise R.Mismatch("a refused file result left rows")
        keys = sorted(want_d)
        R.compare(want_d, act, keys)
        return {"expected": want_d, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S08", "approval", "S08_bulk_intake.json")
def s08_approval(server, fx, exp):
    """The approval rules of the batch: an AI host cannot approve; a scanned statement is never in the clean group; a
    transfer pair is approved with both statements or not at all; an in-scope change after approval invalidates the set,
    planning again drafts the changed statements again, and a new approval posts the oracle's ledger."""
    ik = fx["intake"]
    want = exp["intake"]
    H = setup(server, fx)
    act = {}
    try:
        batch, _ = run_intake(H, fx, ik, ik["chronological"])
        s = H.q(H.owner, "intake_batch", batch_id=batch)
        clean = s["clean_plan_ids"]
        act["ai_summary_has_no_hash"] = H.q(H.s08_ai, "intake_batch", batch_id=batch)["set_hash"] is None
        act["ai_approve"] = C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", H.s08_ai, "approve_plan_set", plan_ids=clean, set_hash=s["set_hash"])
        ocr = [x["plan_id"] for x in s["statements"] if x["amount_source"] == "ocr" and x["plan_id"]]
        ids = sorted(clean + ocr)
        act["ocr_in_set"] = C1.expect_err(H.cmd, "OCR_NOT_IN_CLEAN_GROUP", H.owner, "approve_plan_set", plan_ids=ids,
                                          set_hash=set_hash(H, H.owner_id, ids))
        with H.definer() as cx:
            pair = cx.execute("select out_plan::text, in_plan::text from bnx.intake_transfer_pair where batch_id = %s order by txn_date limit 1",
                              (batch,)).fetchone()
        part = sorted(x for x in clean if x != pair[1])
        act["pair_outside_set"] = C1.expect_err(H.cmd, "PAIR_OUTSIDE_SET", H.owner, "approve_plan_set", plan_ids=part,
                                                set_hash=set_hash(H, H.owner_id, part))
        act["pair_alone"] = C1.expect_err(C4.approve, "PAIR_NEEDS_SET", H, H.owner, plan_row(H, pair[0]))
        r = H.cmd(H.owner, "approve_plan_set", plan_ids=clean, set_hash=s["set_hash"])
        # an in-scope change on account C (no transfers) after the approval: the opening is restated with the same amount
        c = H.acs["C"]
        H.cmd(H.owner, "set_opening", account_currency_id=c["account_currency_id"], anchor_date=fx["baselines"]["C"]["date"],
              amount="200.00")
        before = journals(H)
        st = post_all(H, clean)
        with H.definer() as cx:
            act["set_state"] = cx.execute("select state from bnx.approval_set where id = %s", (r["set_id"],)).fetchone()[0]
        act["nothing_posted"] = journals(H) == before
        act["invalidated_activation"] = "set_invalidated" in st
        H.cmd(H.s08_ai, "intake_plan", batch_id=batch)
        s2 = H.q(H.owner, "intake_batch", batch_id=batch)
        act["replanned_clean_count"] = len(s2["clean_plan_ids"])
        act["stale_ids_replaced"] = not (set(s2["clean_plan_ids"]) & {x for x in clean if plan_row(H, x)["state"] == "stale"})
        approve_and_post(H, batch)
        act["balances"] = balances(H, fx["as_of"])
        act["movement_count"] = len(journals(H))
        want_d = {"ai_summary_has_no_hash": True, "ai_approve": "FORBIDDEN_CHANNEL", "ocr_in_set": "OCR_NOT_IN_CLEAN_GROUP",
                  "pair_outside_set": "PAIR_OUTSIDE_SET", "pair_alone": "PAIR_NEEDS_SET", "set_state": "invalidated",
                  "nothing_posted": True, "invalidated_activation": True, "replanned_clean_count": want["clean_count"],
                  "stale_ids_replaced": True, "balances": want["final"]["balances"], "movement_count": want["final"]["movement_count"]}
        for k in ("ai_approve", "ocr_in_set", "pair_outside_set", "pair_alone"):
            act[k] = code(act[k], want_d[k])
        keys = sorted(want_d)
        R.compare(want_d, act, keys)
        return {"expected": want_d, "actual": act, "negative": {}, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S08", "storage", "S08_bulk_intake.json")
def s08_storage(server, fx, exp):
    """What the database keeps of a file: its hash, media type, size and origins, and the facts read from it. No column
    can hold a file's content or text, and the summary returns no content."""
    with_cols = {}
    H = setup(server, fx)
    try:
        with H.definer() as cx:
            for (t, c) in cx.execute("select table_name, column_name from information_schema.columns where table_schema = 'bnx' "
                                     "and table_name like 'intake%%' order by 1, ordinal_position").fetchall():
                with_cols.setdefault(t, []).append(c)
        bad = sorted(f"{t}.{c}" for t, cs in with_cols.items() for c in cs
                     if any(w in c for w in ("content", "text", "body", "bytes", "blob", "file_name", "path")) and c not in ("content_sha256", "size_bytes"))
        act = {"tables": len(with_cols), "content_columns": bad}
        want = {"tables": 8, "content_columns": []}
        R.compare(want, act, sorted(want))
        return {"expected": want, "actual": act, "negative": {}, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


REPORTS19 = ["RP-%02d" % i for i in range(1, 19)] + ["RP-20"]
_UUID = __import__("re").compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
_VOLATILE = ("ledger_version", "grants_digest")       # a counter of commands and a digest of grant ids: differ by construction


def _labels(H):
    """Every id a report can carry, mapped to a label built from content only (names, dates, amounts), so two households that
    hold the same ledger give the same labels."""
    names = {a["ledger_account_id"]: n for n, a in H.acs.items()}
    lab = {}
    with H.definer() as cx:
        for i, n in cx.execute("select id::text, coalesce(name::text, kind::text) || ':' || coalesce(currency, '') from bnx.ledger_account").fetchall():
            lab[i] = "la:" + names.get(i, n)
        for i, acid in cx.execute("select id::text, id::text from bnx.account_currency").fetchall():
            lab[i] = "ac:" + H.s08_name.get(acid, "other")
        for i, n in cx.execute("select id::text, coalesce(label, kind::text) from bnx.account").fetchall():
            lab[i] = "acct:" + n
        for i, n in cx.execute("select id::text, coalesce(name_en, code) from bnx.institution").fetchall():
            lab[i] = "inst:" + n
        for i, n in cx.execute("select id::text, display_name from bnx.party").fetchall():
            lab[i] = "party:" + n
        for i, ac, a, b, c in cx.execute("select id::text, account_currency_id::text, period_start::text, period_end::text, closing_balance::text "
                                         "from bnx.statement").fetchall():
            lab[i] = f"st:{H.s08_name.get(ac, ac)}:{a}:{b}:{dec(c)}"
        for i, ac, a, b in cx.execute("select d.id::text, s.account_currency_id::text, s.period_start::text, s.period_end::text "
                                      "from bnx.document d join bnx.statement s on s.document_id = d.id").fetchall():
            lab[i] = f"doc:{H.s08_name.get(ac, ac)}:{a}:{b}"
        for i, ac, d, a, n, o in cx.execute("select id::text, account_currency_id::text, posting_date::text, amount::text, normalized_description, "
                                            "canonical_occurrence from bnx.source_txn").fetchall():
            lab[i] = f"src:{H.s08_name.get(ac, ac)}:{d}:{dec(a)}:{n}:{o}"
        rows = cx.execute("select j.id::text, j.economic_type, j.transaction_date::text, j.description, l.ledger_account_id::text, l.amount::text "
                          "from bnx.journal_entry j join bnx.journal_line l on l.journal_id = j.id").fetchall()
    js = {}
    for jid, et, d, desc, la, amt in rows:
        js.setdefault(jid, [et, d, desc, []])[3].append(f"{lab.get(la, la)}={dec(amt)}")
    for jid, (et, d, desc, ls) in js.items():
        lab[jid] = f"j:{et}:{d}:{desc}:{'|'.join(sorted(ls))}"
    return lab


def _norm_report(r, lab, unmapped):
    """The report with volatile fields dropped, every id replaced by its content label and every list sorted."""
    def walk(o):
        if isinstance(o, dict):
            return {k: walk(v) for k, v in o.items() if k not in _VOLATILE}
        if isinstance(o, list):
            return sorted((walk(v) for v in o), key=lambda v: json.dumps(v, sort_keys=True, ensure_ascii=False))
        if isinstance(o, str) and _UUID.search(o):
            def sub(m):
                if m.group(0) not in lab:
                    unmapped.add(m.group(0))
                return lab.get(m.group(0), "?" + m.group(0))
            return _UUID.sub(sub, o)
        return o
    return walk(r)


def _reports19(H, fx):
    party = H.cmd(H.owner, "create_party", kind="person", display_name="Synthetic Taxpayer S08")["party_id"]
    q = {"as_of": fx["as_of"], "date_from": "2023-01-01", "date_to": fx["as_of"]}
    out, raw, unmapped = {}, {}, set()
    lab = _labels(H)
    for code in REPORTS19:
        prm = dict(q, **({"tax_year": int(fx["as_of"][:4]), "taxpayer_party_id": party} if code in ("RP-16", "RP-17") else {}))
        r = H.q(H.owner, "report", report_code=code, **prm)
        raw[code] = r
        out[code] = _norm_report(r, lab, unmapped)
    ties = {"balances": {H.s08_name[x["account_currency_id"]]: dec(x["balance"]) for x in raw["RP-03"]["rows"]},
            "movements": len([x for x in raw["RP-04"]["rows"] if x["economic_type"] != "opening_balance"])}
    return out, raw, unmapped, ties


@R.case("AT-BR-S08", "reports19", "S08_bulk_intake.json")
def s08_reports(server, fx, exp):
    """The 19 reports (RP-01..RP-18, RP-20) over the ledger the batch produced, read in chronological and in shuffled order:
    every report answers, and each is the same in both households once ids are replaced by content labels and the two
    by-construction counters (ledger version, grants digest) are set aside. RP-03 balances equal the oracle's final balances
    and RP-04 lists the oracle's movement count, so the reports are tied to the oracle, not only to each other."""
    fin = exp["intake"]["final"]
    runs = {}
    for order in ("chronological", "shuffled"):
        H, batch, s, act, states = _complete(server, fx, order)
        try:
            runs[order] = _reports19(H, fx) + (H.br_db,)
        finally:
            H.close()
    (r1, raw1, un1, t1, db1), (r2, raw2, un2, t2, _) = runs["chronological"], runs["shuffled"]
    if un1 or un2:
        raise R.Mismatch(f"report ids without a content label: {sorted(un1 | un2)[:5]}")
    e, a, keys = {}, {}, []
    for code in REPORTS19:
        e[code], a[code] = _js(r1[code]), _js(r2[code])
        e[code + "|answers"], a[code + "|answers"] = True, isinstance(raw1[code].get("rows"), list) and isinstance(raw2[code].get("rows"), list)
        keys += [code, code + "|answers"]
    for order, t in (("chronological", t1), ("shuffled", t2)):
        e[f"RP-03|balances|{order}"], a[f"RP-03|balances|{order}"] = _js(fin["balances"]), _js(t["balances"])
        e[f"RP-04|movements|{order}"], a[f"RP-04|movements|{order}"] = fin["movement_count"], t["movements"]
        keys += [f"RP-03|balances|{order}", f"RP-04|movements|{order}"]
    R.compare(e, a, keys)
    return {"expected": e, "actual": a, "negative": {"volatile_fields_ignored": list(_VOLATILE)}, "db": db1,
            "schema_version": R.schema_version(server, db1)}


def _js(x):
    return json.dumps(x, sort_keys=True, ensure_ascii=False)


def _host_runs(server, fx, exp, case, blocker):
    """Provider case (WP14 Owner decision 2): every recorded host session of the case whose facts equal the fixture's is run
    through the whole Balnexa intake with the host's facts and proposed classification, and must give the oracle's batch.
    The case passes only when every host the register names has such a session (br_provider.py)."""
    complete, missing, differ = P.readiness(case)
    if differ:
        raise R.Mismatch("recorded host facts differ from the fixture: " + " | ".join(differ))
    want = exp["intake"]
    w, fin = intake_expectation(want)
    w["clean_count"], w["final"] = want["clean_count"], fin
    res, done = None, []
    for host, path, sess in complete:
        H = setup(server, fx)
        try:
            ik = P.host_intake(fx, sess, case)
            batch, _ = run_intake(H, fx, ik, ik["chronological"])
            s, act = project(H, fx, ik, batch)
            _, states, clean, ocr = approve_and_post(H, batch)
            act["clean_count"] = len(clean)
            act["final"] = {"balances": balances(H, fx["as_of"]), "movement_count": len(journals(H))}
            r = full_compare(w, act, {}, H, server)
        finally:
            H.close()
        done.append(f"{host} ({os.path.relpath(path, P.ROOT)}): facts equal the fixture and the Balnexa batch run with them equals the oracle")
        if res is None:
            res = r
        res["actual"][f"host.{host}"] = os.path.relpath(path, P.ROOT)
    if missing:
        return {"status": "NOT_TESTED", "blocker": blocker,
                "missing_evidence": "; ".join(missing) + ("; recorded so far: " + "; ".join(done) if done else "")}
    return res


@R.case("AT-BR-S08", "drive", "S08_bulk_intake.json")
def s08_drive(server, fx, exp):
    return _host_runs(server, fx, exp, "S08", "provider case: real Google Drive and mail access by an AI host")

# ------------------------------------------------------------------------------------------------ AT-BR-S31


@R.case("AT-BR-S31", "matrix", "S31_format_matrix.json")
def s31_matrix(server, fx, exp):
    """One synthetic file per format and channel, and the files a host cannot use: every file gets exactly one outcome,
    the unread ones are listed with their origins, the same bytes from mail are one file with two origins, and scanned
    formats wait for confirmation."""
    want = exp["intake"]
    w, fin = intake_expectation(want)
    w["clean_count"], w["final"] = want["clean_count"], fin
    H = setup(server, fx)
    try:
        ik = fx["intake"]
        batch, _ = run_intake(H, fx, ik, ik["chronological"])
        s, act = project(H, fx, ik, batch)
        _, states, clean, ocr = approve_and_post(H, batch)
        act["clean_count"] = len(clean)
        act["final"] = {"balances": balances(H, fx["as_of"]), "movement_count": len(journals(H))}
        return full_compare(w, act, {}, H, server)
    finally:
        H.close()


@R.case("AT-BR-S31", "host_reading", "S31_format_matrix.json")
def s31_host(server, fx, exp):
    return _host_runs(server, fx, exp, "S31", "provider case: a real AI host reading each format (text layer, OCR, spreadsheets, mail bodies)")

# ------------------------------------------------------------------------------------------------ AT-BR-S32


def _s32(server, fx, exp, variant):
    ik = copy.deepcopy(fx["variants"][variant]["intake"])
    for f in ik["files"]:                                       # test-only truth never leaves the fixture
        for e in f.get("extracts", []):
            e.pop("true_amounts", None)
    H = setup(server, fx)
    try:
        batch, _ = run_intake(H, fx, ik, [f["name"] for f in ik["files"]], confirm=False)
        s, act = project(H, fx, ik, batch)
        out = {"before": act["statements"]}
        if ik.get("ocr_confirm"):
            owner_confirm(H, ik, batch)
            H.cmd(H.s08_ai, "intake_plan", batch_id=batch)
            s, act2 = project(H, fx, ik, batch)
            out["after"] = act2["statements"]
            out["confirm_again"] = C1.expect_err(owner_confirm, "ALREADY_CONFIRMED", H, ik, batch)
            f0 = next(f for f in ik["files"] if all(e["amount_source"] != "ocr" for e in f["extracts"]))
            out["confirm_text_layer"] = C1.expect_err(H.cmd, "NOT_OCR", H.owner, "intake_confirm_document", batch_id=batch,
                                                      file_hash=fhash(f0), corrections=[])
            out["confirm_by_ai"] = C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", H.s08_ai, "intake_confirm_document", batch_id=batch,
                                                 file_hash=fhash(f0), corrections=[])
        _, states, clean, ocr = approve_and_post(H, batch)
        out["balances"] = balances(H, fx["as_of"])
        out["movement_count"] = len(journals(H))
        return H, out
    except Exception:
        H.close()
        raise


@R.case("AT-BR-S32", "checks", "S32_balance_checks.json")
def s32_checks(server, fx, exp):
    """(a) a verified statement, (b) an opening that does not continue the previous closing, (c) lines that do not add up
    to the closing: each check with its difference, and only the verified statement reaches the ledger."""
    want = exp["s32"]["checks"]
    H, out = _s32(server, fx, exp, "checks")
    try:
        act = {"statements": out["before"], "final": {"balances": out["balances"], "movement_count": out["movement_count"]}}
        w = {"statements": want["statements"], "final": want["final"]}
        return full_compare(w, act, {}, H, server)
    finally:
        H.close()


@R.case("AT-BR-S32", "ocr", "S32_balance_checks.json")
def s32_ocr(server, fx, exp):
    """(d) a scanned statement with one uncertain line read wrongly: before confirmation its chain is off and it waits;
    the Owner corrects the line on the document, the chain verifies and the statement posts after its own approval."""
    want, conf = exp["s32"]["ocr"], exp["s32"]["ocr_confirmed"]
    H, out = _s32(server, fx, exp, "ocr")
    try:
        act = {"before": out["before"], "after": out["after"],
               "final": {"balances": out["balances"], "movement_count": out["movement_count"]}}
        neg = {k: out[k] for k in ("confirm_again", "confirm_text_layer", "confirm_by_ai")}
        for k, c in (("confirm_again", "ALREADY_CONFIRMED"), ("confirm_text_layer", "NOT_OCR"), ("confirm_by_ai", "FORBIDDEN_CHANNEL")):
            act[k] = code(neg[k], c)
        w = {"before": want["statements"], "after": conf["statements"], "final": conf["final"],
             "confirm_again": "ALREADY_CONFIRMED", "confirm_text_layer": "NOT_OCR", "confirm_by_ai": "FORBIDDEN_CHANNEL"}
        return full_compare(w, act, neg, H, server)
    finally:
        H.close()
