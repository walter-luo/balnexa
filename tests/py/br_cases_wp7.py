# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP7 cases: movements between the household and a company it deals with (BR-INST-6). The company is an outside party: its
accounts are never in the household ledger and its payments are classified by nature (salary = income, repayment of a loan =
principal), never as internal transfers. AT-BR-S11 (BR-INV-1, BR-INV-2): identical property pooled at average cost per
taxpayer and taxable regime (q_tax_cost_pools, 9070), apart from the per-account economic view; maturity expected versus
actual (q_investment_maturities). AT-BR-S26 (BR-ACC-10, R28): joint 60/40 holdings with internal and outside loans in the
consolidated and per-person views (q_rp01_ownership, 9071). Expected values come only from tests/oracle/br_oracle.py."""
from decimal import Decimal

import run_br_acceptance as R
import br_cases_wp2 as W2
import run_s4_core1 as C1
import run_s4_core25 as C25
import br_cases_wp6 as W6

INTERNAL = ("internal_transfer", "interledger_transfer", "intra_household_loan", "intra_household_loan_repayment",
            "transfer_to_clearing", "clearing_resolution")


def run(server, fx, exp, keys):
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        act = W2.observe(H, fx, fx["as_of"], "2026-01-01")
        e = W2.flat(exp)
        R.compare(e, act, keys)
        with H.definer() as cx:
            n_acc = cx.execute("select count(*) from bnx.account").fetchone()[0]
            n_led = cx.execute("select count(*) from bnx.ledger_account la join bnx.account_currency ac on ac.ledger_account_id = la.id").fetchone()[0]
            internal = cx.execute("select count(*) from bnx.journal_entry where economic_type::text = any(%s)", (list(INTERNAL),)).fetchone()[0]
            types = sorted(r[0] for r in cx.execute("select distinct economic_type::text from bnx.journal_entry where economic_type <> 'opening_balance'"))
        neg = {"household_accounts": n_acc, "account_ledger_accounts": n_led, "internal_classifications": internal, "types": types}
        want = {"household_accounts": len(fx["accounts"]), "account_ledger_accounts": len(fx["accounts"]), "internal_classifications": 0}
        R.compare(want, neg, sorted(want))
        return {"expected": {k: e[k] for k in keys} | want, "actual": {k: act.get(k) for k in keys} | neg, "negative": neg,
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S18", "receivable", "S18_receivable.json")
def s18_receivable(server, fx, exp):
    return run(server, fx, exp, ["balances.A", "balances.R", "by_currency.CAD.income", "by_currency.CAD.total_expense",
                                 "by_currency.CAD.known_net", "by_currency.CAD.assets"])


@R.case("AT-BR-S18", "payable", "S18_payable.json")
def s18_payable(server, fx, exp):
    return run(server, fx, exp, ["balances.A", "balances.P", "by_currency.CAD.income", "by_currency.CAD.total_expense",
                                 "by_currency.CAD.known_net", "by_currency.CAD.liabilities"])


def _money(x):
    return None if x is None else f"{Decimal(x):.2f}"


def _pools(H, cred, names, **q):
    """The pools of q_tax_cost_pools keyed '<party>|<instrument>' with the fixture's names; outside-pool rows by account."""
    r = H.q(cred, "tax_cost_pools", as_of=H.s11_as_of, **q)
    out = {}
    for p in r["pools"]:
        k = f"{names[p['taxpayer_party_id']]}|{names[p['instrument_id']]}"
        rz = p.get("realized", {})
        out[k] = {"units_held": p.get("units_held"), "adjusted_cost_base": _money(p.get("adjusted_cost_base")),
                  "cost_consumed": _money(rz.get("cost_consumed")), "gain_confirmed": _money(rz.get("confirmed")),
                  "gain_estimated": _money(rz.get("estimated")), "income_in_proceeds": _money(rz.get("income_in_proceeds")),
                  "market_value": _money(p.get("market_value")), "unrealized": _money(p.get("unrealized")),
                  "status": p["status"], "valuation_status": p.get("valuation", {}).get("status"),
                  "accounts": sorted(names[x] for x in p["account_currency_ids"])}
    outside = {f"{names[o['account_currency_id']]}|{names[o['instrument_id']]}|{o['reason']}": o["units_held"] for o in r["outside_pools"]}
    return out, outside, r


@R.case("AT-BR-S11", "pooled", "S11_tax_pool.json")
def s11_pooled(server, fx, exp):
    """Two taxable accounts of one taxpayer buy 10 units each for CAD 100 and 140; a sale of 5 for 90 consumes 60 of the
    pooled cost, gains 30 and leaves 15 units costing 180, while the account itself shows its own lot (gain 40). Another
    taxpayer has its own pool; the TFSA holding stays outside. A maturity expected at 100 is confirmed at 102 with interest
    2 evidenced by the journal's income line. A missing price and an unknown cost stay unknown, never 0. Expected values:
    br_oracle.tax_pools()."""
    want_all = exp["tax_pool"]
    tp = fx["tax_pool"]
    H = W2.world(server, fx)
    H.s11_as_of = fx["as_of"]
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        names, party = {}, {}
        for n, disp in sorted(tp["parties"].items()):
            party[n] = H.cmd(H.owner, "create_party", kind="person", display_name=disp)["party_id"]
            names[party[n]] = n
        for n, i in tp["instruments"].items():
            names[i] = n
        acc_id = {}
        with H.definer() as cx:
            for n, a in H.acs.items():
                acc_id[n] = str(cx.execute("select account_id from bnx.account_currency where id = %s", (a["account_currency_id"],)).fetchone()[0])
                names[a["account_currency_id"]] = n
        for n, alloc in sorted(tp["allocations"].items()):
            H.cmd(H.owner, "record_ownership", account_id=acc_id[n], evidence_kind="document",
                  events=[{"party_id": party[p], "kind": "tax_allocation", "event": "set", "share": sh, "effective_from": tp["effective_from"]}
                          for p, sh in sorted(alloc.items())])
        for n, reg in sorted(tp["regimes"].items()):
            H.cmd(H.owner, "record_tax_regime", account_id=acc_id[n], regime=reg, effective_from=tp["effective_from"],
                  evidence_kind="document", evidence_ref={"doc": "synthetic-account-agreement"})
        bank = H.acs["A"]
        result = W2.category(H, "income", "Investment result", "CAD")
        interest = W2.category(H, "income", "Interest", "CAD")
        lot = {}
        for l in tp["lots"]:
            ac = H.acs[l["account"]]
            kw = dict(account_currency_id=ac["account_currency_id"], instrument_id=tp["instruments"][l["instrument"]], units=l["units"],
                      acquired_on=l["date"], evidence_ref={"doc": "synthetic-trade-confirmation"})
            if l["cost"] is None:
                kw["cost_unknown"] = True
            else:
                kw["cost"] = l["cost"]
                kw["source_journal_id"] = W2.post(H, "investment_subscription", l["date"], [
                    W2.line(H, ac["ledger_account_id"], "CAD", l["cost"]), W2.line(H, bank["ledger_account_id"], "CAD", -Decimal(l["cost"]))],
                    "Synthetic purchase")["journal_id"]
            lot[l["name"]] = H.cmd(H.owner, "record_investment_lot", **kw)["lot_id"]
        for pr in tp["prices"]:
            H.cmd(H.owner, "record_valuation", instrument_id=tp["instruments"][pr["instrument"]], valuation_date=pr["date"], price=pr["price"],
                  currency="CAD", source="Synthetic price feed")
        with H.definer() as cx:
            v_before = cx.execute("select version from bnx.ledger_state").fetchone()[0]
        lots = {l["name"]: l for l in tp["lots"]}
        disp, journals = {}, {}
        for d in tp["disposals"]:
            l = lots[d["lot"]]
            ac = H.acs[l["account"]]
            kw = dict(lot_id=lot[d["lot"]], units=d["units"], proceeds=d["proceeds"], disposed_on=d["date"], proceeds_quality=d["quality"])
            if d.get("journal"):
                j = d["journal"]
                carried = Decimal(j["cash"]) - Decimal(j["income"])
                inc_la = interest if d.get("income_component") else result
                journals[d["name"]] = W2.post(H, "investment_redemption", d["date"], [
                    W2.line(H, bank["ledger_account_id"], "CAD", j["cash"]), W2.line(H, ac["ledger_account_id"], "CAD", -carried),
                    W2.line(H, inc_la, "CAD", -Decimal(j["income"]))], "Synthetic redemption")["journal_id"]
                kw["journal_id"] = journals[d["name"]]
            if d.get("income_component"):
                kw["income_component"] = d["income_component"]
            if d.get("supersedes"):
                kw["supersedes_disposal_id"] = disp[d["supersedes"]]
            disp[d["name"]] = H.cmd(H.owner, "record_lot_disposal", **kw)["disposal_id"]

        act, want = {}, {}
        pools, outside, rep = _pools(H, H.owner, names)
        before, _, _ = _pools(H, H.owner, names, ledger_version=v_before)
        act.update({f"pools.{k}.{f}": x for k, p in pools.items() for f, x in p.items()})
        want.update({f"pools.{k}.{f}": x for k, p in want_all["pools"].items() for f, x in p.items()})
        act.update({f"before.{k}.{f}": x for k, p in before.items() for f, x in p.items()})
        want.update({f"before.{k}.{f}": x for k, p in want_all["before"].items() for f, x in p.items()})
        act["outside"] = outside
        want["outside"] = want_all["outside"]
        act["rule"] = rep["rule"]; want["rule"] = "AVERAGE_COST"
        # the economic view per account (q_investment_position) keeps each lot's own cost
        for n, x in want_all["economic_realized"].items():
            pos = H.app.call("q_investment_position", H.owner, {"account_currency_id": H.acs[n]["account_currency_id"], "as_of": fx["as_of"]})
            act[f"economic.{n}"] = pos["totals"]["realized_confirmed"]
            want[f"economic.{n}"] = x
        posk = H.app.call("q_investment_position", H.owner, {"account_currency_id": H.acs["K"]["account_currency_id"], "as_of": fx["as_of"]})
        act["economic.K.cost_remaining"] = posk["totals"]["cost_remaining"]; want["economic.K.cost_remaining"] = None
        act["economic.K.warning"] = "COST_UNKNOWN" in posk["warnings"]; want["economic.K.warning"] = True
        mat = H.q(H.owner, "investment_maturities", as_of=fx["as_of"])["maturities"]
        by_lot = {next(n for n, i in lot.items() if i == m["lot_id"]): m for m in mat}
        for n, m in want_all["maturities"].items():
            g = by_lot.get(n, {})
            act.update({f"maturity.{n}.expected": _money(g.get("expected", {}).get("proceeds")),
                        f"maturity.{n}.actual": _money(g.get("actual", {}).get("proceeds")),
                        f"maturity.{n}.difference": _money(g.get("difference")),
                        f"maturity.{n}.interest_evidenced": _money(g.get("interest_evidenced")),
                        f"maturity.{n}.unexplained_difference": _money(g.get("unexplained_difference")),
                        f"maturity.{n}.principal_returned": _money(g.get("principal_returned")),
                        f"maturity.{n}.status": g.get("status")})
            want.update({f"maturity.{n}.{f}": x for f, x in m.items()})
        act["maturity.journal_cited"] = [e.get("journal_id") for e in by_lot["LG"].get("evidence_refs", [])] == [journals["M2"]]
        want["maturity.journal_cited"] = True

        # an AI host that sees only T1 gets the P1 pool without figures (its other account is hidden) and no P2 pool
        _, bearer = W6.tax_ai(H, [H.acs["T1"]["account_currency_id"]], party.values())
        ai_pools = H.q(bearer, "tax_cost_pools", as_of=fx["as_of"])["pools"]
        act["ai.pools"] = sorted((f"{names[p['taxpayer_party_id']]}|{names[p['instrument_id']]}", p["status"], "adjusted_cost_base" in p)
                                 for p in ai_pools)
        want["ai.pools"] = [("P1|X", "PARTIAL_SCOPE", False)]
        neg = {}
        neg["rule FIFO"] = C1.expect_err(H.q, "VALIDATION_FAILED", H.owner, "tax_cost_pools", rule="FIFO")
        neg["regime from an AI host"] = C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", bearer, "record_tax_regime", account_id=acc_id["T1"],
                                                      regime="taxable", effective_from="2025-01-01")
        card = H.cmd(H.owner, "create_account", kind="credit_card", **H.inst("Synthetic Bank One"), label="Synthetic card",
                     currencies=["CAD"])["account_id"]
        neg["regime on a card account"] = C1.expect_err(H.cmd, "NOT_FOUND", H.owner, "record_tax_regime", account_id=card,
                                                        regime="taxable", effective_from="2025-01-01")
        neg["unknown regime"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_tax_regime", account_id=acc_id["T1"],
                                              regime="tax_free", effective_from="2025-01-01")
        neg["cost and cost_unknown"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_investment_lot",
                                                     account_currency_id=H.acs["K"]["account_currency_id"], instrument_id=tp["instruments"]["Z"],
                                                     units="1", cost="1.00", cost_unknown=True, acquired_on="2025-04-01")
        neg["interest not in the journal"] = C1.expect_err(H.cmd, "INCOME_NOT_EVIDENCED", H.owner, "record_lot_disposal", lot_id=lot["L1"],
                                                           units="1", proceeds="41.00", income_component="41.00", disposed_on="2025-06-02",
                                                           proceeds_quality="CONFIRMED", journal_id=journals["S1"])
        neg["income above proceeds"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_lot_disposal", lot_id=lot["L1"],
                                                     units="1", proceeds="1.00", income_component="2.00", disposed_on="2025-06-02",
                                                     proceeds_quality="ESTIMATED")
        keys = sorted(want)
        R.compare(want, act, keys)
        return {"expected": want, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


def _own(H, cred, names, acs_of_loan, fx):
    """q_rp01_ownership in the oracle's shape: keyed by currency, by '<party>|<currency>', with the fixture's names."""
    ov = fx["ownership_view"]
    r = H.q(cred, "rp01_ownership", as_of=fx["as_of"], date_from=ov["date_from"])
    io = lambda x: {"income": _money(x["income"]), "expense": _money(x["expense"])}  # noqa: E731
    act = {"household": {h["currency"]: {k: _money(h[k]) for k in ("assets", "liabilities", "eliminated_receivables",
                                                                    "eliminated_payables", "known_net")} for h in r["household"]},
           "persons": {f"{names[p['party_id']]}|{p['currency']}": {k: _money(p[k]) for k in ("assets", "liabilities", "net")} for p in r["persons"]},
           "unallocated": {u["currency"]: {k: _money(u[k]) for k in ("assets", "liabilities", "net")} for u in r["unallocated"]},
           "household_income": {c: {k: _money(x[k]) for k in ("income", "expense", "eliminated_income", "eliminated_expense")}
                                for c, x in r["household_income"].items()},
           "person_income": {f"{names[p['party_id']]}|{p['currency']}": io(p) for p in r["person_income"]},
           "unattributed_income": {u["currency"]: io(u) for u in r["unattributed_income"]},
           "eliminated_accounts": sorted(n for l in r["loans"] if l["eliminated"] for n in acs_of_loan[l["loan_id"]])}
    act = {k: (dict(sorted(x.items())) if isinstance(x, dict) else x) for k, x in act.items()}   # party ids are random
    return act, r


@R.case("AT-BR-S26", "consolidated", "S26_ownership.json")
def s26_consolidated(server, fx, exp):
    """A joint account (60/40 beneficial shares) counts once in the household and 60/40 per person; an account with only
    60 % recorded leaves 40 % unallocated, never split. P1 lends 60 to P2 (receivable and payable in the household's
    books, owners matching): the remaining 50 and the paired interest 5 stay in each person's view and are eliminated
    only on consolidation. The loan of 30 to an outside party and its interest 3 remain. A loan whose payable is not the
    named borrower's is not eliminated, and neither is a loan whose other side an AI host cannot see (partial scope).
    Expected values: br_oracle.ownership_view()."""
    ov = fx["ownership_view"]
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        party, names = {}, {}
        for n, (kind, disp) in sorted(ov["parties"].items()):
            party[n] = H.cmd(H.owner, "create_party", kind=kind, display_name=disp)["party_id"]
            names[party[n]] = n
        acc_id = {}
        with H.definer() as cx:
            for n, a in H.acs.items():
                acc_id[n] = str(cx.execute("select account_id from bnx.account_currency where id = %s", (a["account_currency_id"],)).fetchone()[0])
        for n, shares in sorted(ov["beneficial"].items()):
            H.cmd(H.owner, "record_ownership", account_id=acc_id[n], evidence_kind="document",
                  events=[{"party_id": party[p], "kind": "beneficial_owner", "event": "set", "share": s, "effective_from": ov["effective_from"]}
                          for p, s in sorted(shares.items())])
        interest_in = W2.category(H, "income", "Interest", "CAD")
        interest_out = W2.category(H, "expense", "Interest paid", "CAD")
        for j in ov["journals"]:
            lines = [W2.line(H, H.acs[a]["ledger_account_id"], "CAD", x) for a, x in sorted(j["lines"].items())]
            if j.get("income"):
                lines.append(W2.line(H, interest_in, "CAD", -Decimal(j["income"])))
            if j.get("expense"):
                lines.append(W2.line(H, interest_out, "CAD", j["expense"]))
            W2.post(H, j["type"], j["date"], lines, "Synthetic " + j["note"])
        acs_of_loan = {}
        for l in ov["loans"]:
            kw = dict(currency="CAD", principal=l["principal"], start=l["start"], lender_party_id=party[l["lender"]],
                      borrower_party_id=party[l["borrower"]], evidence_ref={"doc": "synthetic-loan-agreement"})
            for side in ("receivable", "payable"):
                if l[side]:
                    kw[f"{side}_account_currency_id"] = H.acs[l[side]]["account_currency_id"]
            lid = H.cmd(H.owner, "declare_loan", **kw)["loan_id"]
            acs_of_loan[lid] = [x for x in (l["receivable"], l["payable"]) if x]

        act, want = {}, {}
        full, r = _own(H, H.owner, names, acs_of_loan, fx)
        for view, got in (("owner", full),):
            for sect, rows in exp["ownership"].items():
                act[f"{view}.{sect}"] = got[sect]; want[f"{view}.{sect}"] = rows
        act["owner.warnings"] = sorted(r["scope_warnings"]); want["owner.warnings"] = ["R28_NOT_MATCHED", "SHARES_NOT_RECORDED"]
        reasons = {"/".join(acs_of_loan[l["loan_id"]]): l.get("reason") for l in r["loans"]}
        act["owner.loan_reasons"] = reasons
        want["owner.loan_reasons"] = {"RC/PY": None, "RC2": "OUTSIDE_PARTY", "RC4/PY2": "R28_NOT_MATCHED"}

        # an AI host that sees J, B1 and RC but not P2's payable: nothing eliminated; a journal with an unseen line is left out
        _, bearer = C25.ai(H, [H.acs[n]["account_currency_id"] for n in ov["ai_view"]])
        ai, rai = _own(H, bearer, names, acs_of_loan, fx)
        for sect, rows in exp["ownership_ai"].items():
            act[f"ai.{sect}"] = ai[sect]; want[f"ai.{sect}"] = rows
        act["ai.warnings"] = sorted(rai["scope_warnings"]); want["ai.warnings"] = ["PARTIAL_SCOPE", "R28_COUNTERPART_NOT_VISIBLE"]
        act["ai.loans"] = [(acs_of_loan[l["loan_id"]], l.get("reason")) for l in rai["loans"]]
        want["ai.loans"] = [(["RC", "PY"], "R28_COUNTERPART_NOT_VISIBLE")]
        neg = {"date_from after as_of": C1.expect_err(H.q, "VALIDATION_FAILED", H.owner, "rp01_ownership", as_of="2025-01-01",
                                                      date_from="2025-02-01")}
        keys = sorted(want)
        R.compare(want, act, keys)
        return {"expected": want, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()
