# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP3 cases: Unresolved Funds (BR-ACC-6) and transfer sides in any order (BR-ACC-5, BR-IN-4) through the app commands
open_unresolved, resolve_unresolved and reverse_unresolved_resolution (9063) and the reports RP-01 and RP-15.
Expected values come only from tests/oracle/br_oracle.py over the committed fixture; the BR worked literals are asserted by
the oracle first."""
from decimal import Decimal

import run_br_acceptance as R
import br_cases_wp2 as W2


def apply(H, e):
    t, amt, d = e["type"], e.get("amount"), e.get("date")
    if t in ("unexplained_out", "unexplained_in", "transit_out", "transit_in"):
        x = H.acs[e["account"]]
        signed = -Decimal(amt) if t.endswith("_out") else Decimal(amt)
        kw = dict(account_currency_id=x["account_currency_id"], amount=f"{signed:.2f}", transaction_date=d,
                  description=f"Synthetic {t.replace('_', ' ')}")
        if t.startswith("transit"):
            other = [n for n in H.acs if n != e["account"] and H.acs[n]["currency"] == x["currency"]
                     and H.acs[n]["kind"] != "credit_card"]
            kw.update(kind="transfer_in_transit", counterpart_account_currency_id=H.acs[sorted(other)[0]]["account_currency_id"])
        r = H.cmd(H.owner, "open_unresolved", **kw)
        H.items[e["item"]] = r["clearing_item_id"]
        if hasattr(H, "items0"):
            H.items0[e["item"]] = r["clearing_item_id"]
        return r
    if t in ("resolve_transfer", "transit_second", "resolve_consumption"):
        if t == "resolve_consumption":
            cur = H.item_cur[e["item"]] if e["item"] in H.item_cur else next(
                a["currency"] for a in H.acs.values())
            tgt = dict(ledger_account_id=W2.category(H, "expense", e["category"], cur))
        else:
            tgt = dict(account_currency_id=H.acs[e.get("to") or e["from"]]["account_currency_id"])
        r = H.cmd(H.owner, "resolve_unresolved", clearing_item_id=H.items[e["item"]], amount=f"{Decimal(amt):.2f}",
                  transaction_date=d, description=f"Synthetic {t.replace('_', ' ')}", **tgt)
        H.resolutions[e.get("resolution", e["item"] + "@" + d)] = (e["item"], r["journal_id"])
        return r
    if t == "reverse_resolution":
        item, j = H.resolutions.pop(e["resolution"])
        r = H.cmd(H.owner, "reverse_unresolved_resolution", clearing_item_id=H.items[item], journal_id=j, reason="synthetic reversal")
        H.items[item] = r["clearing_item_id"]                  # a fully resolved item continues as a new item
        return r
    return W2.apply(H, e)


def items(H, d):
    rep = H.q(H.owner, "rp15_unresolved_funds", as_of=d)
    name = {v: k for k, v in H.items.items()}
    out = {}
    for it in rep["items"]:
        out[name.get(it["clearing_item_id"], it["clearing_item_id"])] = {
            "direction": it["direction"], "open": f"{Decimal(it['open_amount']):.2f}", "age_days": it["age_days"]}
    return out, rep


def snapshot(H, fx):
    act = W2.observe(H, fx, fx.get("as_of", "2026-12-31"), "2026-01-01")
    for d in [fx.get("as_of", "2026-12-31")] + fx.get("cutoffs", []):
        its, rep = items(H, d)
        for k, v in its.items():
            for f, x in v.items():
                act[f"items.{d}.{k}.{f}"] = x
        act[f"items.{d}.count"] = len(its)
    act["movement_count"] = W2.journals_after_openings(H)
    return act


def flat(tree, prefix=""):
    out = {}
    for k, v in tree.items():
        if isinstance(v, dict):
            out.update(flat(v, f"{prefix}{k}."))
        else:
            out[f"{prefix}{k}"] = v
    return out


def run(server, fx, exp, extra_keys=(), extra_expected=None, history=None):
    H = W2.world(server, fx)
    H.items, H.resolutions, H.items0 = {}, {}, {}             # items0: the item each name first had
    H.item_cur = {}
    try:
        steps = {}
        for e in fx["events"]:
            if e["type"].startswith(("unexplained", "transit_o", "transit_i")):
                H.item_cur[e["item"]] = fx["accounts"][e["account"]]["currency"]
            apply(H, e)
            if "checkpoint" in e:
                steps[e["checkpoint"]] = snapshot(H, fx)
        final = snapshot(H, fx)
        act = {f"final.{k}": v for k, v in final.items()}
        for cp, a in steps.items():
            act.update({f"steps.{cp}.{k}": v for k, v in a.items()})
        e_flat = flat(exp)
        for cp in steps:                                         # item counts per date, from the oracle
            for d, its in exp["steps"][cp]["items"].items():
                e_flat[f"steps.{cp}.items.{d}.count"] = len(its)
        for d, its in exp["final"]["items"].items():
            e_flat[f"final.items.{d}.count"] = len(its)
        e_flat.update(extra_expected or {})
        keys = sorted(set(fx["literal"]) | {k for k in e_flat if k.endswith(".count")} | set(extra_keys))
        R.compare(e_flat, act, keys)
        neg = W2.no_income_no_adjustment(H, act)
        if history:
            neg = dict(neg, history=history(H, fx))
        return {"expected": {k: e_flat[k] for k in keys}, "actual": {k: act.get(k) for k in keys},
                "warnings": final.get("warnings"), "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S03", "b_first", "S03_b_first.json")
def s03_b(server, fx, exp):
    return run(server, fx, exp, ["final.movement_count", "final.by_currency.CAD.known_net", "steps.first_side.items.2026-12-31.T1.direction"])


@R.case("AT-BR-S03", "a_first", "S03_a_first.json")
def s03_a(server, fx, exp):
    return run(server, fx, exp, ["final.movement_count", "final.by_currency.CAD.known_net", "steps.first_side.items.2026-12-31.T1.direction"])


@R.case("AT-BR-S04", "worked", "S04_worked.json")
def s04(server, fx, exp):
    # BR §8.2: on Dec 31 a Dec 1 item is 30 calendar days old; USD income 0; never a mixed-currency sum
    return run(server, fx, exp, ["final.by_currency.CAD.consumption", "final.movement_count"])


def s23_history(H, fx):
    """The reversal keeps history: the resolution journal stays, one correction links it to its reversal, and the item shows
    opened -> partially_resolved -> resolution_reversed."""
    its = {i["clearing_item_id"]: i for i in H.q(H.owner, "rp15_unresolved_funds", as_of=fx["as_of"])["items"]}
    ev = [h["event"] for h in its[H.items["U1"]]["history"]]
    with H.definer() as cx:
        corr = cx.execute("select count(*) from bnx.journal_correction jc join bnx.journal_entry je on je.id = jc.original_journal_id "
                          "where je.economic_type = 'clearing_resolution'").fetchone()[0]
    got = {"events": ev, "corrected_resolutions": corr}
    R.compare({"events": ["opened", "partially_resolved", "resolution_reversed"], "corrected_resolutions": 1}, got,
              ["events", "corrected_resolutions"])
    return got


@R.case("AT-BR-S23", "worked", "S23_worked.json")
def s23(server, fx, exp):
    return run(server, fx, exp, ["final.movement_count", "final.balances.B", "final.balances.D"], history=s23_history)


def s23_undo_checks(H, fx):
    """After every step the Unresolved Funds account equals the open items (nothing is left there unseen). What would break
    that is refused and records nothing: correcting an explanation like a plain transaction, correcting the movement that
    opened an explained item, a correction that puts money into Unresolved Funds. A movement nothing explains can be
    corrected; its item is then closed. The spending reports and their drill-down show an undone explanation with its
    reversal, zero together."""
    import run_s4_core1 as C1x
    ver = lambda: one("select version from bnx.ledger_state")                                                    # noqa: E731

    def one(sql, *p):
        with H.definer() as cx:
            return cx.execute(sql, p).fetchone()[0]

    def balanced():
        led = one("select coalesce(sum(jl.amount), 0) from bnx.journal_line jl join bnx.ledger_account l on l.id = jl.ledger_account_id where l.kind = 'clearing'")
        its = H.q(H.owner, "rp15_unresolved_funds", as_of="2026-12-31")["items"]
        return f"{led:.2f}" == f"{sum((Decimal(i['open_amount']) * (1 if i['direction'] == 'out' else -1) for i in its), Decimal(0)):.2f}", len(its)

    ac, cat = H.acs["A"], W2.category(H, "expense", "Groceries", "CAD")
    got = {"after the fixture": balanced()}
    prm = dict(date_from="2026-01-01", date_to="2026-12-31")
    rows = {r["category"]: r for r in H.q(H.owner, "report", report_code="RP-07", **prm)["rows"] if r.get("category")}
    got["RP-07"] = {n: rows[n]["own"] for n in ("Groceries", "Pharmacy")}
    got["RP-07 journals"] = {n: len(rows[n]["drill"]["journals"]) for n in ("Groceries", "Pharmacy")}
    got["drill-down journals"] = {n: len(H.q(H.owner, "report_drill", drill=rows[n]["drill"], date_to="2026-12-31")["journals"]) for n in ("Groceries", "Pharmacy")}
    v0 = ver()
    explained = H.resolutions["R3"][1]
    opened = one("select opened_journal::text from bnx.clearing_item where id = %s", H.items0["U1"])
    fix = lambda j, **k: H.cmd(H.owner, "correct_transaction", journal_id=j, reason="synthetic", **k)            # noqa: E731
    clr = one("select id::text from bnx.ledger_account where kind = 'clearing' and currency = 'CAD'")
    got["refused"] = [bool(C1x.expect_err(fix, c, j, **k)) for c, j, k in (
        ("NOT_CORRECTABLE", explained, {}), ("NOT_CORRECTABLE", opened, {}),
        ("VALIDATION_FAILED", one("select opened_journal::text from bnx.clearing_item where id = %s", H.items0["U2"]),
         {"replacement": {"transaction_date": "2026-03-03", "description": "synthetic", "lines": [
             W2.line(H, ac["ledger_account_id"], "CAD", "31.00"), W2.line(H, clr, "CAD", "-31.00")]}}))]
    got["recorded by refusals"] = ver() - v0
    fix(one("select opened_journal::text from bnx.clearing_item where id = %s", H.items0["U2"]))
    got["after correcting the movement of the open item"] = balanced()
    e = {"after the fixture": (True, 1), "RP-07": {"Groceries": "0.00", "Pharmacy": "80.00"}, "RP-07 journals": {"Groceries": 4, "Pharmacy": 1},
         "drill-down journals": {"Groceries": 4, "Pharmacy": 1}, "refused": [True] * 3, "recorded by refusals": 0,
         "after correcting the movement of the open item": (True, 0)}
    R.compare(e, got, sorted(e))
    return got


@R.case("AT-BR-S23", "undo_category", "S23_undo_category.json")
def s23_undo(server, fx, exp):
    return run(server, fx, exp, ["final.movement_count"], history=s23_undo_checks)


# ---- AT-BR-S24: opening baseline and observations (BR-ACC-8) ----
import br_oracle                                                                             # noqa: E402
import run_s4_core1 as C1                                                                    # noqa: E402
import run_s4_core25 as C25                                                                  # noqa: E402
import run_s4_core4 as C4                                                                    # noqa: E402

TZ_INSTANT = "T23:59:59-04:00"                                                               # one instant per observation date


def journals(H):
    with H.definer() as cx:
        return cx.execute("select count(*) from bnx.journal_entry").fetchone()[0]


@R.case("AT-BR-S24", "worked", "S24_worked.json")
def s24(server, fx, exp):
    """No baseline and two conflicting observations at one cutoff: cannot reconcile (never zero), both flagged, no adjustment.
    Then the Owner explicitly approves the baseline, +10 is posted, 111 observed later: ledger 110, difference +1, no
    adjustment. Expected values come from br_oracle.reconciliation()."""
    want = br_oracle.reconciliation(fx)
    H = W2.world(server, fx)
    try:
        seq, act, neg = {}, {}, {}
        for e in fx["events"]:
            t = e["type"]
            if t == "observe":
                x = H.acs[e["account"]]
                kw = dict(account_currency_id=x["account_currency_id"], source=e["source"], observed_at=e["at"] + TZ_INSTANT,
                          amount=e["amount"])
                if e["source"] != "MEMBER":
                    kw["evidence_ref"] = {"doc": f"synthetic-{e['name'].lower()}"}
                seq[e["name"]] = H.cmd(H.owner, "record_observation", **kw)["event_seq"]
            elif t == "reconcile":
                o = next(x for x in fx["events"] if x.get("name") == e["observation"])
                j0 = journals(H)
                r = H.cmd(H.owner, "run_reconciliation", account_currency_id=H.acs[o["account"]]["account_currency_id"],
                          observation_event_seq=seq[o["name"]])
                name = {v: k for k, v in seq.items()}
                acid = H.acs[o["account"]]["account_currency_id"]
                lst = H.app.call("q_balance_observations", H.owner, {"account_currency_id": acid})
                ob = next(x for x in lst["observations"] if x["event_seq"] == seq[o["name"]])
                conf = sorted({name[s] for c in lst["conflicts"] if seq[o["name"]] in c["event_seqs"] for s in c["event_seqs"]} - {o["name"]})
                bal = {b["account_currency_id"]: b for b in H.q(H.owner, "balances", as_of=o["at"])["balances"]}[acid]
                act[e["name"]] = {"state": r["stage2_state"],
                                  "ledger": f"{Decimal(bal['amount']):.2f}" if bal["status"] == "ok" else None,
                                  "difference": None if r.get("difference") is None else f"{Decimal(r['difference']):.2f}",
                                  "observed": f"{Decimal(ob['amount']):.2f}", "conflicts": conf,
                                  "adjustments": journals(H) - j0}
            else:
                W2.apply(H, e)
        # the observation listing keeps both conflicting observations and lists the conflict
        lst = H.app.call("q_balance_observations", H.owner, {"account_currency_id": H.acs["A"]["account_currency_id"]})
        neg["conflict_listed"] = [sorted({v: k for k, v in seq.items()}[s] for s in c["event_seqs"]) for c in lst["conflicts"]]
        neg["observations_kept"] = sorted({v: k for k, v in seq.items()}[o["event_seq"]] for o in lst["observations"])
        e_flat = {f"recon.{n}.{k}": v for n, r in want.items() for k, v in r.items()}
        a_flat = {f"recon.{n}.{k}": v for n, r in act.items() for k, v in r.items()}
        keys = sorted(e_flat)
        R.compare(e_flat, a_flat, keys)
        R.compare({"conflict_listed": [["O1", "O2"]], "observations_kept": ["O1", "O2", "O3"]}, neg, ["conflict_listed", "observations_kept"])
        return {"expected": {k: e_flat[k] for k in keys}, "actual": {k: a_flat[k] for k in keys}, "negative": neg, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S24", "never_automatic", "S24_worked.json")
def s24_never_automatic(server, fx, exp):
    """The baseline is never created automatically: observations (even several, conflicting) create none, an AI host cannot set
    one (FORBIDDEN_CHANNEL) and a viewer cannot (FORBIDDEN_ROLE); the balance stays "cannot reconcile" (NO_OPENING), never 0."""
    H = W2.world(server, fx)
    try:
        ac = H.acs["A"]["account_currency_id"]
        H.cmd(H.owner, "invite_member", display_name="Viewer S24", role="viewer", google_sub="g-viewer-s24")
        viewer = H.login("g-viewer-s24")
        _, bearer = C25.ai(H, [ac])
        j0 = journals(H)
        for amt, src in (("100.00", "MEMBER"), ("105.00", "EXPORT")):
            kw = {"evidence_ref": {"doc": "synthetic-export"}} if src != "MEMBER" else {}
            H.cmd(H.owner, "record_observation", account_currency_id=ac, source=src, observed_at="2026-03-31" + TZ_INSTANT, amount=amt, **kw)
        got = {"ai": C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", bearer, "set_opening", account_currency_id=ac, anchor_date="2026-01-01",
                                   amount="100.00"),
               "viewer": C1.expect_err(H.cmd, "FORBIDDEN_ROLE", viewer, "set_opening", account_currency_id=ac, anchor_date="2026-01-01",
                                       amount="100.00")}
        bal = {b["account_currency_id"]: b for b in H.q(H.owner, "balances", as_of="2026-04-30")["balances"]}[ac]
        nw = H.q(H.owner, "rp01_net_worth", as_of="2026-04-30")
        act = {"journals_added": journals(H) - j0, "balance_status": bal["status"], "balance_amount": bal.get("amount"),
               "rp01_warning": "BALANCE_NOT_AVAILABLE" in nw["scope_warnings"], "rp01_cad_total": nw["totals_by_currency"].get("CAD")}
        want = {"journals_added": 0, "balance_status": "NO_OPENING", "balance_amount": None, "rp01_warning": True, "rp01_cad_total": None}
        R.compare(want, act, sorted(want))
        return {"expected": want, "actual": act, "negative": got, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S24", "statements", "S24_statements.json")
def s24_statements(server, fx, exp):
    """Statements against an Owner-approved baseline, each submitted whole by an AI host: an omitted month (a gap: accepted
    with a finding, reconciliation "incomplete history", the month listed as uncovered), an overlapping statement (held
    COVERAGE), a balance break (held), rows before the baseline (held BEFORE_OPENING). A held statement cannot be approved
    and posts nothing; no reconciliation ever posts an adjustment. Expected values: br_oracle.statement_recon()."""
    want = exp["statements"]
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        acs = {n: x["account_currency_id"] for n, x in H.acs.items()}
        cat = W2.category(H, "expense", "Synthetic statement rows", "CAD")
        inc = W2.category(H, "income", "Synthetic statement income", "CAD")
        B = C4.bearer(H, ["finance.read", "finance.draft"], acs=sorted(acs.values()))
        act, neg, plans = {}, {}, {}
        for st in fx["statement_steps"]:
            lines = [{"date": r["date"], "amount": r["amount"], "description": r["description"],
                      "counter_ledger_account_id": inc if Decimal(r["amount"]) > 0 else cat} for r in st["rows"]]
            j0 = journals(H)
            p = H.cmd(B, "draft_statement", account_currency_id=acs[st["account"]], period_from=st["period_from"], period_to=st["period_to"],
                      opening_balance=st["opening"], closing_balance=st["closing"], sign_convention="asset_positive", lines=lines)
            holds = sorted(p["hold_reasons"])
            r = {"accepted": not holds, "holds": holds, "adjustments": 0}
            if holds:
                neg[f"{st['name']}: approval refused"] = C1.expect_err(C4.approve, "PLAN_HELD", H, H.owner, p)
                H.cmd(B, "draft_withdraw", plan_id=p["plan_id"])
                r["movements"] = journals(H) - j0
            else:
                C4.approve(H, H.owner, p)
                if C4.run_plan(H, p["plan_id"])[-1] != "activated":
                    raise R.Mismatch(f"{st['name']} did not activate")
                r["movements"] = journals(H) - j0
                r["finding"] = "GAP" if str(p["validation_result"].get("V-11", "")).startswith("FINDING:GAP") else None
                plans[st["name"]] = p
            act[st["name"]] = r
        for name, p in plans.items():
            with H.definer() as cx:
                sid = cx.execute("select statement_id from bnx.statement_event where event = 'confirmed' and payload->>'plan_id' = %s",
                                 (p["plan_id"],)).fetchone()[0]
            j0 = journals(H)
            rr = H.cmd(H.owner, "run_reconciliation", statement_id=str(sid))
            with H.definer() as cx:
                ledger, diff = cx.execute("select ledger, difference from bnx.reconciliation_run where id = %s", (rr["run_id"],)).fetchone()
            act[name].update(state=rr["stage2_state"], ledger=None if ledger is None else f"{ledger:.2f}",
                             difference=None if diff is None else f"{diff:.2f}", adjustments=journals(H) - j0)
        gaps = {}
        for n, acid in acs.items():
            cov = H.q(H.owner, "reconciliation_coverage", account_currency_id=acid)
            gaps[n] = [f"{g['from']}..{g['to']}" for g in cov["gaps"]]
        e_flat, a_flat = {}, {}
        for n, w in want["statements"].items():
            for k, v in w.items():
                e_flat[f"statements.{n}.{k}"] = v
                a_flat[f"statements.{n}.{k}"] = act[n].get(k)
        for n, g in want["coverage_gaps"].items():
            e_flat[f"coverage_gaps.{n}"] = g
            a_flat[f"coverage_gaps.{n}"] = gaps[n]
        keys = sorted(e_flat)
        R.compare(e_flat, a_flat, keys)
        return {"expected": e_flat, "actual": a_flat, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S24", "baseline_refusals", "S24_statements.json")
def s24_baseline_refusals(server, fx, exp):
    """Approval refusal for the baseline itself: an AI host cannot set or revise it (FORBIDDEN_CHANNEL); a revision that would
    leave posted rows before the baseline is refused (ANCHOR_WOULD_EXCLUDE_POSTINGS); every refusal leaves the baseline,
    the balance and the journal count unchanged."""
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        a = H.acs["A"]
        acid = a["account_currency_id"]
        W2.post(H, "income", "2026-01-10", [W2.line(H, a["ledger_account_id"], "CAD", "10.00"),
                                             W2.line(H, W2.category(H, "income", "Synthetic interest", "CAD"), "CAD", "-10.00")], "Synthetic interest")
        _, bearer = C25.ai(H, [acid])
        j0 = journals(H)
        bal0 = {b["account_currency_id"]: b for b in H.q(H.owner, "balances", as_of="2026-04-30")["balances"]}[acid]["amount"]
        got = {"ai_revision": C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", bearer, "set_opening", account_currency_id=acid,
                                            anchor_date="2026-01-01", amount="90.00"),
               "excludes_postings": C1.expect_err(H.cmd, "ANCHOR_WOULD_EXCLUDE_POSTINGS", H.owner, "set_opening", account_currency_id=acid,
                                                  anchor_date="2026-02-01", amount="110.00")}
        bal1 = {b["account_currency_id"]: b for b in H.q(H.owner, "balances", as_of="2026-04-30")["balances"]}[acid]["amount"]
        act = {"refusals": got, "journals_added": journals(H) - j0, "balance": f"{Decimal(bal1):.2f}"}
        want = {"refusals": {"ai_revision": "FORBIDDEN_CHANNEL", "excludes_postings": "ANCHOR_WOULD_EXCLUDE_POSTINGS"},
                "journals_added": 0, "balance": f"{Decimal(bal0):.2f}"}
        R.compare(want, act, sorted(want))
        if want["balance"] != "110.00":
            raise R.Mismatch(f"baseline balance {want['balance']}")
        return {"expected": want, "actual": act, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()
