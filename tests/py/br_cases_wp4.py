# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP4 cases: statement intake source-row identity (BR-IN-5, BR-ACC-5; AT-BR-S21). An AI host submits each synthetic
statement file whole through draft_statement; the Owner approves in the app; the database decides duplicates and holds.
Expected values come only from tests/oracle/br_oracle.py over the committed fixture."""
from decimal import Decimal
import datetime
import hashlib

import run_br_acceptance as R
import run_s4_core1 as C1
import run_s4_core4 as C4
import br_cases_wp2 as W2


def _lines(H, cat, rows):
    out = []
    for r in rows:
        x = {"date": r["date"], "amount": r["amount"], "description": r["description"], "counter_ledger_account_id": cat}
        if r.get("row_id"):
            x["bank_ref"] = r["row_id"]
        out.append(x)
    return out


def _counts(H, acid):
    with H.definer() as cx:
        src = cx.execute("select count(*) from bnx.source_txn where account_currency_id = %s", (acid,)).fetchone()[0]
        jn = cx.execute("select count(distinct j.id) from bnx.journal_entry j join bnx.journal_line l on l.journal_id = j.id "
                        "join bnx.account_currency ac on ac.ledger_account_id = l.ledger_account_id "
                        "where ac.id = %s and j.economic_type <> 'opening_balance'", (acid,)).fetchone()[0]
    return src, jn


@R.case("AT-BR-S21", "identity", "S21_identity.json")
def s21(server, fx, exp):
    H = W2.world(server, fx)
    try:
        a = H.acs["A"]
        acid = a["account_currency_id"]
        H.cmd(H.owner, "set_opening", account_currency_id=acid, anchor_date="2026-01-01", amount=fx["events"][0]["amount"])
        cat = W2.category(H, "expense", "Synthetic spending", a["currency"])
        B = C4.bearer(H, ["finance.read", "finance.draft"], acs=[acid])
        act, files, negative = {}, {}, {}
        for f in fx["files"]:
            src0, jn0 = _counts(H, acid)
            p = H.cmd(B, "draft_statement", account_currency_id=acid, period_from=f["period_from"], period_to=f["period_to"],
                      opening_balance=f["opening"], closing_balance=f["closing"], sign_convention="asset_positive",
                      lines=_lines(H, cat, f["rows"]))
            holds = sorted(p["hold_reasons"])
            with H.definer() as cx:
                kept = cx.execute("select count(*) from bnx.posting_plan_item where plan_id = %s", (p["plan_id"],)).fetchone()[0]
                fps = [r[0] for r in cx.execute("select payload->>'source_fingerprint' from bnx.posting_plan_item where plan_id = %s "
                                                "order by seq", (p["plan_id"],)).fetchall()]
            if not holds:
                C4.approve(H, H.owner, p)
                run = C4.run_plan(H, p["plan_id"])[-1]
                outcome = "posted" if run == "activated" else f"run {run}"
            else:
                refused = C1.expect_err(C4.approve, "PLAN_HELD", H, H.owner, p)
                negative[f"{f['name']}: Owner approval refused while held"] = refused
                outcome = "held"
            src1, jn1 = _counts(H, acid)
            with H.definer() as cx:
                state = cx.execute("select state from bnx.posting_plan where id = %s", (p["plan_id"],)).fetchone()[0]
            files[f["name"]] = {"holds": holds, "state": state, "fingerprints_distinct": len(set(fps)) == len(fps)}
            act[f"intake.files.{f['name']}.added"] = jn1 - jn0
            act[f"intake.files.{f['name']}.rows_kept"] = kept
            act[f"intake.files.{f['name']}.source_rows_added"] = src1 - src0
            act[f"intake.files.{f['name']}.outcome"] = outcome
            if outcome == "held" and exp["intake"]["files"][f["name"]]["outcome"] == "duplicate":
                H.cmd(B, "draft_withdraw", plan_id=p["plan_id"])         # a plain repeat is withdrawn by the AI host
        src, jn = _counts(H, acid)
        act["intake.movements"] = jn
        act["intake.source_rows"] = src
        obs = W2.observe(H, fx, fx["as_of"], "2026-01-01")
        act["intake.net_change.A"] = f"{Decimal(obs['balances.A']) - Decimal(fx['events'][0]['amount']):.2f}"
        e = {}
        for name, r in exp["intake"]["files"].items():
            e[f"intake.files.{name}.added"] = r["added"]
            e[f"intake.files.{name}.rows_kept"] = r["rows_kept"]
            e[f"intake.files.{name}.source_rows_added"] = r["added"]
            e[f"intake.files.{name}.outcome"] = "posted" if r["outcome"] == "posted" else "held"
        e["intake.movements"] = exp["intake"]["movements"]
        e["intake.source_rows"] = exp["intake"]["movements"]
        e["intake.net_change.A"] = exp["intake"]["net_change"]["A"]
        keys = sorted(e)
        R.compare(e, act, keys)
        # holds that say why: an identified duplicate is DUPLICATE; the ambiguous overlap is held for review and keeps its rows
        want = {"jan_again": ["COVERAGE", "DUPLICATE"], "jan_reexport": ["COVERAGE", "DUPLICATE"], "overlap": ["COVERAGE", "DUPLICATE"]}
        got = {k: files[k]["holds"] for k in want}
        R.compare(want, got, sorted(want))
        detail = {"overlap kept for review (not withdrawn, not void)": files["overlap"]["state"] not in ("void", "superseded"),
                  "distinct row ids on one day give distinct fingerprints": files["jan"]["fingerprints_distinct"]}
        if not all(detail.values()):
            raise R.Mismatch(f"{detail}")
        return {"expected": e | {"holds": want}, "actual": {k: act.get(k) for k in keys} | {"holds": got},
                "negative": negative | detail, "files": files, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S06", "receipt_and_statement", "S06_receipts.json")
def s06(server, fx, exp):
    H = W2.world(server, fx)
    try:
        acs = {n: x["account_currency_id"] for n, x in H.acs.items()}
        for e in fx["events"]:
            H.cmd(H.owner, "set_opening", account_currency_id=acs[e["account"]], anchor_date=e["date"], amount=e["amount"])
        B = C4.bearer(H, ["finance.read", "finance.draft"], acs=sorted(acs.values()))
        cats, rec, plans, negative = {}, {}, {}, {}

        def cat(name):
            return W2.category(H, "expense", name, "CAD")

        def statement_lines(st):
            out = []
            for x in st["rows"]:
                if x.get("matches"):
                    out.append({"date": x["date"], "amount": x["amount"], "description": x["description"],
                                "matches_journal_id": rec[x["matches"]]["journal_id"]})
                else:
                    out.append({"date": x["date"], "amount": x["amount"], "description": x["description"],
                                "counter_ledger_account_id": cat(x["category"])})
            return out

        def post(p):
            C4.approve(H, H.owner, p)
            run = C4.run_plan(H, p["plan_id"])[-1]
            if run != "activated":
                raise R.Mismatch(f"statement run {run}")

        for st in fx["receipt_steps"]:
            t = st["type"]
            if t == "receipt":
                r = H.cmd(H.owner, "record_receipt", account_currency_id=acs[st["account"]], purchase_date=st["date"], amount=st["amount"],
                          currency=st["currency"], ledger_account_id=cat(st["category"]), description=f"Synthetic receipt {st['name']}",
                          note=st["note"], photo_sha256=st["photo_sha256"])
                rec[st["name"]] = r
            elif t == "statement":
                closing = f"{Decimal(st['opening']) + sum(Decimal(x['amount']) for x in st['rows']):.2f}"
                p = H.cmd(B, "draft_statement", account_currency_id=acs[st["account"]], period_from=st["period_from"],
                          period_to=st["period_to"], opening_balance=st["opening"], closing_balance=closing,
                          sign_convention="asset_positive", lines=statement_lines(st))
                if p["hold_reasons"]:
                    raise R.Mismatch(f"statement {st['name']} held {p['hold_reasons']} {p['validation_result']}")
                plans[st["name"]] = p
                if st.get("post", True):
                    post(p)
            elif t == "approve":
                p = H.cmd(B, "draft_validate", plan_id=plans[st["statement"]]["plan_id"])
                post(dict(plans[st["statement"]], **{k: p[k] for k in ("plan_hash", "scope_digest") if k in p}))
            elif t == "match":
                rec[st["receipt"]] = H.cmd(H.owner, "match_receipt", receipt_id=rec[st["receipt"]]["receipt_id"])
        names = {v: k for k, v in H.cats.items()}
        got = {r["receipt_id"]: r for r in H.q(H.owner, "receipts")["receipts"]}
        act, e = {}, {}
        for n, want in exp["receipts"]["receipts"].items():
            g = got[rec[n]["receipt_id"]]
            act.update({f"receipts.{n}.state": g["state"], f"receipts.{n}.hold_reason": g["hold_reason"],
                        f"receipts.{n}.transaction_date": g["transaction_date"], f"receipts.{n}.statement_posting_date": g["statement_posting_date"],
                        f"receipts.{n}.category": names[g["ledger_account_id"]][1], f"receipts.{n}.note": g["note"],
                        f"receipts.{n}.photo_sha256": g["photo_sha256"], f"receipts.{n}.purchase_date": g["purchase_date"]})
            e.update({f"receipts.{n}.{k}": v for k, v in want.items()})
            e[f"receipts.{n}.purchase_date"] = next(s["date"] for s in fx["receipt_steps"] if s.get("name") == n)
        obs = W2.observe(H, fx, fx["as_of"], "2026-03-01")
        for a, acid in acs.items():
            act[f"movements.{a}"] = _counts(H, acid)[1]
            act[f"balances.{a}"] = obs[f"balances.{a}"]
            e[f"movements.{a}"] = exp["receipts"]["movements"].get(a, 0)
            e[f"balances.{a}"] = exp["receipts"]["balances"][a]
        keys = sorted(e)
        R.compare(e, act, keys)
        # no overwrite: a receipt joined to a posted statement row leaves that journal's category as the statement gave it
        for n in ("r2", "r3"):
            g = got[rec[n]["receipt_id"]]
            negative[f"{n}: statement journal category unchanged"] = names[g["journal_category"]][1] == "Uncategorized spending"
        negative["r3 waited for its draft statement, then joined its row"] = [x["state"] for x in got[rec["r3"]["receipt_id"]]["history"]] == ["waiting", "linked"]
        negative["AI cannot record a receipt"] = C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", B, "record_receipt", account_currency_id=acs["R1"],
                                                               purchase_date="2026-03-05", amount="1.00", ledger_account_id=cat("Dining"),
                                                               description="x")
        negative["a linked receipt cannot be matched again"] = C1.expect_err(H.cmd, "ALREADY_SETTLED", H.owner, "match_receipt",
                                                                             receipt_id=rec["r2"]["receipt_id"])
        if not all(v for v in negative.values()):
            raise R.Mismatch(f"{negative}")
        return {"expected": e, "actual": {k: act.get(k) for k in keys}, "negative": negative, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


# ---- AT-BR-S22: allocations from statement sources ----
def _s22_line(H, e):
    a = H.acs[e["account"]]
    L = lambda la, x: W2.line(H, la, a["currency"], x)                                     # noqa: E731
    cat = lambda n: W2.category(H, "expense", n, a["currency"])                            # noqa: E731
    t = e["type"]
    if t in ("split_purchase", "unverified_split"):
        tot = sum(Decimal(p["amount"]) for p in e["parts"])
        x = {"amount": f"{-tot:.2f}", "economic_type": "consumption_expense",
             "lines": [L(a["ledger_account_id"], -tot)] + [L(cat(p["category"]), p["amount"]) for p in e["parts"]]}
        if t == "unverified_split":
            x["needs_review"] = True
    elif t == "bank_refund":
        x = {"amount": e["amount"], "economic_type": "refund",
             "lines": [L(a["ledger_account_id"], e["amount"]), L(cat(e["category"]), -Decimal(e["amount"]))]}
    elif t == "mortgage_payment":
        tot = Decimal(e["principal"]) + Decimal(e["interest"]) + Decimal(e["fee"])
        x = {"amount": f"{-tot:.2f}", "economic_type": "loan_principal_repayment",
             "lines": [L(a["ledger_account_id"], -tot), L(H.acs[e["loan"]]["ledger_account_id"], e["principal"]),
                       L(cat(e["interest_category"]), e["interest"]), L(cat("Bank fees"), e["fee"])]}
    elif t == "aggregate_settlement":
        x = {"amount": f"{-Decimal(e['amount']):.2f}", "counter_ledger_account_id": cat(e["category"])}
    else:
        raise R.Mismatch(f"event {t} has no statement mapping")
    return dict(x, date=e["date"], description=e["description"])


def _s22_world(server, fx):
    """Openings by set_opening; every other event arrives as a line of the account's monthly statement, submitted by an AI
    host and approved by the Owner. Returns the household, each statement draft and the row journal of each named row."""
    H = W2.world(server, fx)
    for e in fx["events"]:
        if e["type"] == "opening":
            W2.apply(H, e)
    acs = sorted(x["account_currency_id"] for x in H.acs.values())
    B = C4.bearer(H, ["finance.read", "finance.draft"], acs=acs)
    months = {}
    for e in fx["events"]:
        if e["type"] != "opening":
            months.setdefault((e["account"], e["date"][:7]), []).append(e)
    bal = {e["account"]: Decimal(e["amount"]) for e in fx["events"] if e["type"] == "opening"}
    plans, rows = {}, {}
    for (acct, ym), evs in sorted(months.items(), key=lambda k: (k[0][1], k[0][0])):
        lines = [_s22_line(H, e) for e in evs]
        net = sum(Decimal(x["amount"]) for x in lines)
        y, m = int(ym[:4]), int(ym[5:])
        last = (datetime.date(y + m // 12, m % 12 + 1, 1) - datetime.timedelta(days=1)).isoformat()
        p = H.cmd(B, "draft_statement", account_currency_id=H.acs[acct]["account_currency_id"], period_from=f"{ym}-01", period_to=last,
                  opening_balance=f"{bal[acct]:.2f}", closing_balance=f"{bal[acct] + net:.2f}", sign_convention="asset_positive", lines=lines)
        plans[(acct, ym)] = p
        if not p["hold_reasons"]:
            C4.approve(H, H.owner, p)
            if C4.run_plan(H, p["plan_id"])[-1] != "activated":
                raise R.Mismatch(f"statement {acct} {ym} did not activate")
            bal[acct] += net
            with H.definer() as cx:
                js = [r[0] for r in cx.execute("select posted_journal_id::text from bnx.posting_plan_item where plan_id = %s order by seq",
                                                (p["plan_id"],)).fetchall()]
            for e, j in zip(evs, js):
                if e.get("row"):
                    rows[e["row"]] = j
    return H, plans, rows


def _s22_observe(H, fx, exp):
    obs = W2.observe(H, fx, fx["as_of"], "2026-03-01")
    f3 = H.q(H.owner, "f3_income_expense", date_from="2026-03-01", date_to=fx["as_of"])
    spend = {}
    for c in f3["categories"]:
        if c["kind"] == "expense" and c["category"] != "Bank fees":
            spend[f"final.spend_by_category.{c['currency']}:{c['category']}"] = f"{Decimal(c['amount']):.2f}"
    act = {f"final.{k}": v for k, v in obs.items()} | spend
    act["final.movement_count"] = W2.journals_after_openings(H)
    e = {f"final.balances.{k}": v for k, v in exp["final"]["balances"].items()}
    for cur, t in exp["final"]["by_currency"].items():
        for k in ("consumption", "fee_expense", "known_net"):
            e[f"final.by_currency.{cur}.{k}"] = t[k]
    e.update({f"final.spend_by_category.{k}": v for k, v in exp["final"]["spend_by_category"].items()})
    e["final.movement_count"] = exp["final"]["movement_count"]
    return e, act


@R.case("AT-BR-S22", "split_refund", "S22_split_refund.json")
def s22_split(server, fx, exp):
    H, plans, _ = _s22_world(server, fx)
    try:
        e, act = _s22_observe(H, fx, exp)
        keys = sorted(e)
        R.compare(e, act, keys)
        pend = plans[("A", "2026-04")]
        negative = {"unverified split held for review": pend["hold_reasons"] == ["REVIEW_QUEUE"],
                    "unverified split cannot be approved": C1.expect_err(C4.approve, "PLAN_HELD", H, H.owner, pend)}
        if not negative["unverified split held for review"]:
            raise R.Mismatch(f"april holds {pend['hold_reasons']}")
        return {"expected": e, "actual": {k: act.get(k) for k in keys}, "negative": negative, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S22", "mortgage", "S22_mortgage.json")
def s22_mortgage(server, fx, exp):
    H, _, _ = _s22_world(server, fx)
    try:
        e, act = _s22_observe(H, fx, exp)
        keys = sorted(e)
        R.compare(e, act, keys)
        with H.definer() as cx:
            legs = sorted((r[0], f"{r[1]:.2f}") for r in cx.execute(
                "select la.kind, jl.amount from bnx.journal_entry je join bnx.journal_line jl on jl.journal_id = je.id "
                "join bnx.ledger_account la on la.id = jl.ledger_account_id where je.economic_type = 'loan_principal_repayment'").fetchall())
        want = sorted([("asset", "-100.00"), ("liability", "80.00"), ("expense", "15.00"), ("expense", "5.00")])
        R.compare({"legs": want}, {"legs": legs}, ["legs"])
        return {"expected": e | {"legs": want}, "actual": {k: act.get(k) for k in keys} | {"legs": legs}, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S22", "aggregate", "S22_aggregate.json")
def s22_aggregate(server, fx, exp):
    H, _, rows = _s22_world(server, fx)
    try:
        rec = {}
        for r in fx["allocation_receipts"]:
            a = H.acs[r["account"]]
            rec[r["name"]] = H.cmd(H.owner, "record_receipt", account_currency_id=a["account_currency_id"], purchase_date=r["date"],
                                   amount=r["amount"], ledger_account_id=W2.category(H, "expense", r["category"], a["currency"]),
                                   description=f"Synthetic receipt {r['name']}",
                                   photo_sha256=hashlib.sha256(f"synthetic receipt photo {r['name']}".encode()).hexdigest())
        refused, alloc = [], {}
        for st in fx["allocation_steps"]:
            rw = st["row"]
            try:
                if st["type"] == "reserve":
                    alloc[rw] = H.cmd(H.owner, "reserve_allocation", journal_id=rows[rw],
                                      receipt_ids=[rec[n]["receipt_id"] for n in st["receipts"]])["allocation_id"]
                else:
                    H.cmd(H.owner, f"{st['type']}_allocation", allocation_id=alloc[rw])
            except Exception as x:  # noqa: BLE001 - a refusal is the observed outcome; its code says which
                msg = str(x)
                kind = "total" if "receipts total" in msg else "transition" if ("ALLOCATION_TRANSITION" in msg or "ALREADY" in msg) else msg[:80]
                refused.append(f"{rw}:{st['type']}:{kind}")
        q = H.q(H.owner, "receipts")
        name = {v: k for k, v in rows.items()}
        hist = {name[a["journal_id"]]: [x["event"] for x in a["history"]] for a in q["allocations"]}
        state = {n: next(x["state"] for x in q["receipts"] if x["receipt_id"] == rec[n]["receipt_id"]) for n in rec}
        allocated = {name[a["journal_id"]]: f"{Decimal(a['history'][-1]['amount']):.2f}" for a in q["allocations"]
                     if a["history"][-1]["event"] == "linked"}
        e, act = _s22_observe(H, fx, exp)
        x = exp["allocation"]
        e.update({"allocation.history": x["history"], "allocation.refused": x["refused"], "allocation.receipt_state": x["receipt_state"],
                  "allocation.allocated": x["allocated"]})
        act.update({"allocation.history": hist, "allocation.refused": refused, "allocation.receipt_state": state, "allocation.allocated": allocated})
        keys = sorted(e)
        R.compare(e, act, keys)
        # immutable sources: a receipt's photo hash and a statement row's fingerprint cannot be rewritten
        negative = {}
        src = ("update bnx.source_txn set source_fingerprint = sha256('x'::bytea) where id = "
               "(select source_txn_id from bnx.source_txn_current_link where journal_id = %s)", rows["row60"])
        for label, sql, arg in (("receipt photo hash", "update bnx.receipt_fact set photo_sha256 = sha256('x'::bytea) where id = %s", rec["r10"]["receipt_id"]),
                                ("receipt amount", "update bnx.receipt_fact set amount = amount + 1 where id = %s", rec["r10"]["receipt_id"]),
                                ("statement row fingerprint", src[0], src[1])):
            with H.definer() as cx:                              # each attempt in its own definer session
                try:
                    n = cx.execute(sql, (arg,)).rowcount; cx.rollback()
                    negative[label] = f"ACCEPTED ({n} rows)"
                except Exception as err:  # noqa: BLE001
                    cx.rollback(); negative[label] = str(err).split("\n")[0][:100]
        if any(v.startswith("ACCEPTED") for v in negative.values()):
            raise R.Mismatch(f"source rewrite accepted: {negative}")
        return {"expected": e, "actual": {k: act.get(k) for k in keys}, "negative": negative, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()
