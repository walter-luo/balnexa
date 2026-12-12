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
    H.items, H.resolutions = {}, {}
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


# ---- AT-BR-S24: opening baseline and observations (BR-ACC-8) ----
import br_oracle                                                                             # noqa: E402
import run_s4_core1 as C1                                                                    # noqa: E402
import run_s4_core25 as C25                                                                  # noqa: E402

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


@R.case("AT-BR-S24", "gap_overlap_omitted", "S24_worked.json")
def s24_statements(server, fx, exp):
    return {"status": "NOT_TESTED",
            "blocker": "statement gap, overlap, omitted observation and a baseline refused in the batch run on the statement intake "
                       "and batch approval path (WP4)",
            "missing_evidence": "fixtures with overlapping and non-contiguous synthetic statements and a refused baseline batch item"}
