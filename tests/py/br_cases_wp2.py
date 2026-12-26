# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP2 cases: BR §4.2 event effects through the app command path (post_transaction) and the deterministic reports.
Expected values come only from tests/oracle/br_oracle.py over the committed fixture."""
import sys
import uuid
from decimal import Decimal

import run_br_acceptance as R
import run_s4_core2 as C2

LIABILITY_KINDS = ("credit_card", "loan_payable")
SIGN_LIABILITY = Decimal("-1")      # a liability ledger balance is negative in the journal; the projection reports owed positive


def world(server, fx):
    """A fresh synthetic household holding the fixture's accounts, each at its own synthetic institution."""
    db = "bnx_br_" + uuid.uuid4().hex[:8]
    H = C2.active_household(server, db)
    H.br_db = db
    return populate(H, fx)


def populate(H, fx):
    """the fixture's accounts in an existing household"""
    H.acs, H.cats = {}, {}
    for name, spec in sorted(fx["accounts"].items()):
        r = H.cmd(H.owner, "create_account", kind=spec["kind"], **H.inst(spec["institution"]), label=f"Synthetic {name}",
                  currencies=spec.get("currencies", [spec["currency"]]))
        for x in r["account_currencies"]:                 # an account in several currencies: "A" is the first, "A/USD" the others
            H.acs[name if x["currency"] == spec["currency"] else f"{name}/{x['currency']}"] = dict(x, kind=spec["kind"])
    return H


def category(H, kind, name, cur):
    k = (kind, name, cur)
    if k not in H.cats:
        H.cats[k] = H.cmd(H.owner, "create_category", kind=kind, currency=cur, name_en=name)["ledger_account_id"]
    return H.cats[k]


def line(H, la, cur, amt):
    return {"ledger_account_id": la, "currency": cur, "amount": f"{Decimal(amt):.2f}"}


def post(H, et, date, lines, desc):
    return H.cmd(H.owner, "post_transaction", economic_type=et, transaction_date=date, description=desc, lines=lines)


def apply(H, e):
    """Map one oracle event onto the system's existing commands. Fees are posted as their own expense journal in a
    'Bank fees' category, the spending line §4.2 keeps separate from consumption."""
    t, amt, d = e["type"], e.get("amount"), e.get("date")
    ac = lambda k: H.acs[e[k]]                                                     # noqa: E731
    if t == "opening":
        x = H.acs[e["account"]]
        v = Decimal(amt) * (SIGN_LIABILITY if x["kind"] in LIABILITY_KINDS else 1)
        return H.cmd(H.owner, "set_opening", account_currency_id=x["account_currency_id"], anchor_date=d, amount=f"{v:.2f}")
    if t == "card_purchase":
        c = ac("card"); cat = category(H, "expense", e["category"], c["currency"])
        return post(H, "card_spend", d, [line(H, cat, c["currency"], amt), line(H, c["ledger_account_id"], c["currency"], -Decimal(amt))], "Synthetic card purchase")
    if t == "card_repayment":
        b, c = ac("from"), ac("card")
        return post(H, "card_repayment", d, [line(H, c["ledger_account_id"], c["currency"], amt), line(H, b["ledger_account_id"], b["currency"], -Decimal(amt))], "Synthetic card repayment")
    if t == "internal_transfer":
        f, to = ac("from"), ac("to")
        r = post(H, "internal_transfer", d, [line(H, to["ledger_account_id"], to["currency"], amt), line(H, f["ledger_account_id"], f["currency"], -Decimal(amt))], "Synthetic internal transfer")
        if e.get("fee"):
            fee = category(H, "expense", "Bank fees", f["currency"])
            post(H, "consumption_expense", d, [line(H, fee, f["currency"], e["fee"]), line(H, f["ledger_account_id"], f["currency"], -Decimal(e["fee"]))], "Synthetic transfer fee")
        return r
    if t == "card_refund":
        c = ac("card"); cat = category(H, "expense", e["category"], c["currency"])
        return post(H, "refund", d, [line(H, c["ledger_account_id"], c["currency"], amt), line(H, cat, c["currency"], -Decimal(amt))], "Synthetic card refund")
    if t == "bank_refund":
        b = ac("account"); cat = category(H, "expense", e["category"], b["currency"])
        return post(H, "refund", d, [line(H, b["ledger_account_id"], b["currency"], amt), line(H, cat, b["currency"], -Decimal(amt))], "Synthetic refund")
    if t == "loan_collected":                                                       # the company repays the household's receivable
        b, r = ac("account"), ac("receivable")
        return post(H, "loan_principal_collected", d, [line(H, b["ledger_account_id"], b["currency"], amt),
                                                       line(H, r["ledger_account_id"], r["currency"], -Decimal(amt))], "Synthetic loan repayment received")
    if t == "loan_repaid":                                                          # the household repays what it owes the company
        b, p = ac("account"), ac("payable")
        return post(H, "loan_principal_repayment", d, [line(H, p["ledger_account_id"], p["currency"], amt),
                                                       line(H, b["ledger_account_id"], b["currency"], -Decimal(amt))], "Synthetic loan repayment made")
    if t == "income":
        b = ac("account"); cat = category(H, "income", e["category"], b["currency"])
        return post(H, "income", d, [line(H, b["ledger_account_id"], b["currency"], amt), line(H, cat, b["currency"], -Decimal(amt))], "Synthetic income")
    raise R.Mismatch(f"event type {t} has no mapping onto the current system")


def observe(H, fx, as_of, d0):
    """Actual projection from the system's own deterministic queries (F1 balances, RP-01 net worth, F3 income and expense)."""
    bal = {b["account_currency_id"]: b for b in H.q(H.owner, "balances", as_of=as_of)["balances"]}
    act = {}
    for name, x in H.acs.items():
        b = bal[x["account_currency_id"]]
        if b["status"] != "ok":
            act[f"balances.{name}"] = f"status {b['status']}"
            continue
        v = Decimal(b["amount"]) * (SIGN_LIABILITY if x["kind"] in LIABILITY_KINDS else 1)
        act[f"balances.{name}"] = f"{v + 0:.2f}"                                  # + 0 normalizes a negated zero
    f5 = H.q(H.owner, "rp01_net_worth", as_of=as_of)                             # RP-01/1: §4.2 presentation (9062)
    f3 = H.q(H.owner, "f3_income_expense", date_from=d0, date_to=as_of)
    for cur, t in f5["totals_by_currency"].items():
        act[f"by_currency.{cur}.assets"] = f"{Decimal(t['assets']):.2f}"
        act[f"by_currency.{cur}.liabilities"] = f"{Decimal(t['liabilities']):.2f}"     # RP-01 reports amounts owed as positive
        act[f"by_currency.{cur}.known_net"] = f"{Decimal(t['known_net']):.2f}"
        for k in ("unresolved_out", "unresolved_in", "signed_clearing", "provisional_net"):                    # 9063
            if k in t:
                act[f"by_currency.{cur}.{k}"] = f"{Decimal(t[k]):.2f}"
    exp = {}
    for c in f3["categories"]:          # F3 has one row per category and flow class (a correction has its own); sum them (WP13)
        k = (c["kind"], c["category"])
        exp.setdefault(c["currency"], {})[k] = exp.get(c["currency"], {}).get(k, Decimal(0)) + Decimal(c["amount"])
    for cur in {x["currency"] for x in H.acs.values()}:
        cats = exp.get(cur, {})
        fee = sum((v for (k, n), v in cats.items() if k == "expense" and n == "Bank fees"), Decimal(0))
        cons = sum((v for (k, n), v in cats.items() if k == "expense" and n != "Bank fees"), Decimal(0))
        inc = sum((v for (k, n), v in cats.items() if k == "income"), Decimal(0))
        act[f"by_currency.{cur}.consumption"] = f"{cons:.2f}"
        act[f"by_currency.{cur}.fee_expense"] = f"{fee:.2f}"
        act[f"by_currency.{cur}.total_expense"] = f"{cons + fee:.2f}"
        act[f"by_currency.{cur}.income"] = f"{inc:.2f}"
    act["warnings"] = sorted(set(f5.get("scope_warnings", []) + f3.get("scope_warnings", [])))
    act["ledger_version"] = f5["ledger_version"]
    return act


def flat(exp):
    out = {f"balances.{k}": v for k, v in exp["final"]["balances"].items()}
    for cur, t in exp["final"]["by_currency"].items():
        out.update({f"by_currency.{cur}.{k}": v for k, v in t.items()})
    out["movement_count"] = exp["final"]["movement_count"]
    return out


def journals_after_openings(H):
    """Real movements = journals that move money. Not counted: opening baselines; resolutions of Unresolved Funds (a
    reclassification, or the second side of a transfer whose first side already counted: one event, BR-ACC-5); correction
    reversals."""
    with H.definer() as cx:
        return cx.execute("select count(*) from bnx.journal_entry where economic_type not in "
                          "('opening_balance', 'clearing_resolution', 'correction_reversal')").fetchone()[0]


def run_basic(server, fx, exp, keys, negative=None):
    H = world(server, fx)
    try:
        for e in fx["events"]:
            apply(H, e)
        act = observe(H, fx, "2026-12-31", "2026-01-01")
        act["movement_count"] = journals_after_openings(H)
        e = flat(exp)
        neg = negative(H, act) if negative else None
        R.compare(e, act, keys)
        return {"expected": {k: e[k] for k in keys}, "actual": {k: act.get(k) for k in keys + ["warnings", "ledger_version"]},
                "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


def no_income_no_adjustment(H, act):
    with H.definer() as cx:
        bad = cx.execute("select count(*) from bnx.journal_entry where economic_type in ('income','investment_income','correction_replacement')").fetchone()[0]
    R.compare({"income_journals": 0}, {"income_journals": bad}, ["income_journals"])
    return {"income_journals": bad}


@R.case("AT-BR-S01", "worked", "S01_worked.json")
def s01(server, fx, exp):
    keys = ["balances.A", "balances.B", "balances.C", "by_currency.CAD.assets", "by_currency.CAD.liabilities",
            "by_currency.CAD.known_net", "by_currency.CAD.consumption", "by_currency.CAD.income", "by_currency.CAD.total_expense",
            "movement_count"]
    return run_basic(server, fx, exp, keys, no_income_no_adjustment)


@R.case("AT-BR-S02", "card_refund", "S02_card_refund.json")
def s02_card(server, fx, exp):
    keys = ["balances.A", "balances.B", "balances.C", "by_currency.CAD.liabilities", "by_currency.CAD.known_net",
            "by_currency.CAD.consumption", "by_currency.CAD.fee_expense", "by_currency.CAD.total_expense", "by_currency.CAD.income"]
    return run_basic(server, fx, exp, keys, no_income_no_adjustment)


@R.case("AT-BR-S02", "bank_refund", "S02_bank_refund.json")
def s02_bank(server, fx, exp):
    keys = ["balances.A", "balances.C", "by_currency.CAD.assets", "by_currency.CAD.known_net", "by_currency.CAD.consumption",
            "by_currency.CAD.fee_expense", "by_currency.CAD.income"]
    return run_basic(server, fx, exp, keys, no_income_no_adjustment)
