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
