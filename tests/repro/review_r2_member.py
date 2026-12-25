# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Independent review of PR #117, round 2: the reviewer's own reproductions of findings F1 to F4, and three observations on
accounts a member may post to. Synthetic data only. Not part of the product or its test suite; not to be merged.
CHECK lines decide the exit code. SEEN lines only report what happens."""
import json, sys, uuid
sys.path.insert(0, sys.argv[0].rsplit("/", 2)[0] + "/py")
import harness as h
from fixture import Household, claims
from decimal import Decimal

SERVER = sys.argv[sys.argv.index("--server") + 1]
DAY = "2026-05-04"
BAD = []


def check(name, want, got):
    ok = want == got
    print(f"CHECK {'PASS' if ok else 'FAIL'} {name}: want {want!r} got {got!r}", flush=True)
    if not ok:
        BAD.append(name)


def seen(name, got):
    print(f"SEEN {name}: {got}", flush=True)


def attempt(f, *a, **k):
    try:
        return "OK", f(*a, **k)
    except Exception as e:
        return "ERR", str(e).splitlines()[0][:200]


def money(x):
    return None if x is None else f"{Decimal(x):.2f}"


class W:
    def __init__(self, name):
        self.H = Household(SERVER, h.fresh(SERVER, f"bnx_review_{name}"))
        self.own = self.H.owner

    def member(self):
        H = self.H
        r = H.cmd(self.own, "define_member", display_name="Mia Member", account_type="international", gmail="mia.member@gmail.com")
        c = claims("g-mia")
        c["email"] = "mia.member@gmail.com"
        cred = {"kind": "session", "secret": H.authn.call("authn_begin_session", c)["session_token"]}
        return r["member_id"], r["party_id"], cred

    def account(self, cred, label, currencies=("CAD",), kind="bank_deposit", opening=None, anchor="2026-01-01"):
        H = self.H
        inst = H.inst(label + " Bank", kind="bank")
        a = H.cmd(cred, "create_account", kind=kind, **inst, label=label, currencies=list(currencies))
        by = {x["currency"]: x for x in a["account_currencies"]}
        for c, amt in (opening or {}).items():
            H.cmd(cred, "set_opening", account_currency_id=by[c]["account_currency_id"], anchor_date=anchor, amount=amt)
        return a["account_id"], by

    def category(self, kind, name):
        return self.H.cmd(self.own, "create_category", kind=kind, currency="CAD", name_en=name, name_zh=name)["ledger_account_id"]

    def post(self, cred, et, day, lines):
        return self.H.cmd(cred, "post_transaction", economic_type=et, transaction_date=day, description="synthetic",
                          lines=[{"ledger_account_id": la, "currency": cur, "amount": amt} for la, cur, amt in lines])["journal_id"]

    def report(self, code, **p):
        return self.H.q(self.own, "report", report_code=code, **p)


def f1():
    w = W("f1")
    H, own = w.H, w.own
    w.account(own, "Owner CAD", opening={"CAD": "1000.00"})
    w.account(own, "Owner USD", ("USD",), opening={"USD": "1000.00"})
    H.bank_rate("USD", DAY, "1.40")
    worth = lambda: money(w.report("RP-01", as_of=DAY, reporting_currency="CAD")["reporting"]["known_net"])
    _, _, mc = w.member()
    _, by = w.account(mc, "Mia two", ("USD", "CAD"), opening={"USD": "10.00", "CAD": "10.00"})
    check("F1 before", "3424.00", worth())                                    # 2010 CAD (1,000 in the fixture) + 1010 USD x 1.40
    j = w.post(mc, "consumption_expense", DAY, [(by["USD"]["ledger_account_id"], "USD", "-1.00"), (H.fees_usd, "USD", "1.00")])
    seen("F1 member quote 99", attempt(H.cmd, mc, "record_fx_quote", base="USD", quote="CAD", rate="99", as_of=DAY,
                                      quality="EVIDENCED_SETTLEMENT", source="synthetic", journal_id=j)[0])
    check("F1 after member quote", "3422.60", worth())                        # 2010 + 1009 x 1.40
    seen("F1 member conversion 500", attempt(H.cmd, mc, "record_fx_conversion", from_account_currency_id=by["USD"]["account_currency_id"],
                                             to_account_currency_id=by["CAD"]["account_currency_id"], from_amount="0.01",
                                             to_amount="5.00", settlement_rate="500", transaction_date=DAY, description="synthetic",
                                             evidence_ref={"d": "synthetic"})[0])
    check("F1 after member conversion", "3427.59", worth())                   # 2015 + 1008.99 x 1.40
    for q in ("MISSING", "TAX", "REFERENCE"):
        seen(f"F1 member quality {q}", attempt(H.cmd, mc, "record_fx_quote", base="USD", quote="CAD", as_of=DAY, quality=q,
                                               source="synthetic", journal_id=j, **({} if q == "MISSING" else {"rate": "99"}))[0])
    check("F1 after other qualities", "3427.59", worth())


def f2():
    w = W("f2")
    H, own = w.H, w.own
    X = str(uuid.uuid4())
    oid, by = w.account(own, "Owner brokerage", kind="investment", opening={"CAD": "0"})
    ac = by["CAD"]["account_currency_id"]
    H.cmd(own, "record_investment_lot", account_currency_id=ac, instrument_id=X, units="100", cost="1000.00", acquired_on="2026-02-01")
    H.cmd(own, "record_valuation", instrument_id=X, valuation_date="2026-03-01", price="10.00", currency="CAD", source="statement")
    mv = lambda c=None: money(H.q(c or own, "investment_position", account_currency_id=ac, as_of=DAY)["totals"]["market_value"])
    mid, _, mc = w.member()
    H.cmd(own, "set_grant", member_id=mid, account_id=oid, can_view=True, can_post=False)
    _, mby = w.account(mc, "Mia brokerage", kind="investment")
    mac = mby["CAD"]["account_currency_id"]
    H.cmd(mc, "record_investment_lot", account_currency_id=mac, instrument_id=X, units="1", cost="1.00", acquired_on=DAY)
    H.cmd(mc, "record_valuation", instrument_id=X, valuation_date=DAY, price="999.00", currency="CAD", source="synthetic")
    check("F2 Owner account market value", "1000.00", mv())
    check("F2 same account as the viewing member reads it", "1000.00", mv(mc))
    check("F2 member's own account uses the member's price", "999.00",
          money(H.q(mc, "investment_position", account_currency_id=mac, as_of=DAY)["totals"]["market_value"]))
    r = w.report("RP-01", as_of=DAY, reporting_currency="CAD")
    seen("F2 Owner RP-01", json.dumps({k: r.get(k) for k in ("totals_by_currency", "reporting")}, default=str)[:900])


def f3():
    w = W("f3")
    H, own = w.H, w.own
    op = H.cmd(own, "create_party", kind="person", display_name="Robert Sample")["party_id"]
    _, mp, mc = w.member()
    seen("F3 member alias", attempt(H.cmd, mc, "record_party_alias", party_id=mp, alias="R. Sample")[0])
    seen("F3 member person R. Sample", attempt(H.cmd, mc, "create_party", kind="person", display_name="R. Sample")[0])
    seen("F3 member person Robert Sample", attempt(H.cmd, mc, "create_party", kind="person", display_name="Robert Sample")[0])

    def file(name, amount):
        return attempt(H.cmd, own, "file_tax_document", doc_class="T5", evidence_ref={"doc": "synthetic-" + amount},
                       printed_names=[name], tax_year=2025, issuer_name="Synthetic Bank " + amount, amount=amount, currency="CAD")
    for name, amount in (("R. Sample", "5000.00"), ("Robert Sample", "6000.00")):
        seen(f"F3 Owner files '{name}'", json.dumps(file(name, amount), default=str)[:400])
    member_view = json.dumps(attempt(H.q, mc, "tax_documents", tax_year=2025)[1], default=str)
    seen("F3 documents the member reads", member_view[:600])
    check("F3 member reads neither slip", False, "5000.0" in member_view or "6000.0" in member_view)
    docs = H.q(own, "tax_documents")["documents"]
    seen("F3 Owner index", [(d.get("amount"), d.get("state"), d.get("hold_reason"),
                             "owner" if d.get("taxpayer_party_id") == op else "member" if d.get("taxpayer_party_id") == mp else
                             d.get("taxpayer_party_id")) for d in docs])
    check("F3 'Robert Sample' is filed to the Owner's person", [op],
          [d.get("taxpayer_party_id") for d in docs if str(d.get("amount", "")).startswith("6000")])
    check("F3 'R. Sample' is filed to nobody", [None],
          [d.get("taxpayer_party_id") for d in docs if str(d.get("amount", "")).startswith("5000")])


def tax_world(name, can_post):
    w = W(name)
    H, own = w.H, w.own
    op = H.cmd(own, "create_party", kind="person", display_name="Olive Owner")["party_id"]
    oid, by = w.account(own, "Owner savings", opening={"CAD": "0"}, anchor="2025-01-01")
    H.cmd(own, "record_ownership", account_id=oid,
          events=[{"party_id": op, "kind": "legal_owner", "event": "set", "share": "100", "effective_from": "2025-01-01"}])
    mid, mp, mc = w.member()
    H.cmd(own, "set_grant", member_id=mid, account_id=oid, can_view=True, can_post=can_post)
    aid, mby = w.account(mc, "Mia savings", opening={"CAD": "0"}, anchor="2025-01-01")
    return w, op, mp, mc, oid, by["CAD"], aid, mby["CAD"]


def rows(w, code, party):
    r = w.report(code, tax_year=2025, taxpayer_party_id=party)
    return sorted((str(x.get("row_kind")), str(x.get("amount")), str(x.get("attribution_basis")), x.get("taxpayer_party_id") == party)
                  for x in r["rows"]), r.get("totals")


def f4():
    w, op, mp, mc, oid, oac, aid, mac = tax_world("f4", False)
    H, own = w.H, w.own
    inc, don = w.category("income", "Interest"), w.category("expense", "Donations")
    H.cmd(own, "set_category_tax_tag", category_id=don, tax_tag="donation")
    before16, before17 = rows(w, "RP-16", op), rows(w, "RP-17", op)
    w.post(mc, "interest_income", "2025-06-01", [(mac["ledger_account_id"], "CAD", "7000.00"), (inc, "CAD", "-7000.00")])
    H.cmd(mc, "record_tax_regime", account_id=aid, regime="taxable", effective_from="2025-01-01", evidence_kind="member_declared")
    for kind in ("tax_allocation", "beneficial_owner", "legal_owner"):
        got = attempt(H.cmd, mc, "record_ownership", account_id=aid,
                      events=[{"party_id": op, "kind": kind, "event": "set", "share": "100", "effective_from": "2025-01-01"}])
        check(f"F4 member names the Owner as {kind}", "ERR", got[0])
    j = w.post(mc, "consumption_expense", "2025-07-01", [(mac["ledger_account_id"], "CAD", "-900.00"), (don, "CAD", "900.00")])
    check("F4 member sets the Owner as taxpayer", "ERR",
          attempt(H.cmd, mc, "set_transaction_taxpayer", journal_id=j, taxpayer_party_id=op)[0])
    check("F4 Owner RP-16 unchanged", before16, rows(w, "RP-16", op))
    check("F4 Owner RP-17 unchanged", before17, rows(w, "RP-17", op))
    seen("slip on the member's own account naming Owner and member", attempt(
        H.cmd, mc, "record_tax_slip", taxpayer_party_id=op, other_named_party_id=mp, tax_year=2025, account_id=aid, currency="CAD",
        slip_type="T5", amounts={"interest": "7000.00"})[0])
    seen("  Owner RP-16 totals after it (before)", f"{before16[1]}")
    seen("  Owner RP-16 after it", f"{rows(w, 'RP-16', op)}")
    # an assignment the Owner made to themselves, on the member's payment
    H.cmd(own, "set_transaction_taxpayer", journal_id=j, taxpayer_party_id=op)
    had = rows(w, "RP-17", op)
    seen("member clears the Owner's assignment", attempt(H.cmd, mc, "set_transaction_taxpayer", journal_id=j, taxpayer_party_id="")[0])
    seen("  Owner RP-17 before and after", f"{had[1]} -> {rows(w, 'RP-17', op)[1]}")


def postable():
    for what in ("slip", "slip_two_names", "regime"):
        w, op, mp, mc, oid, oac, aid, mac = tax_world("post_" + what, True)
        H, own = w.H, w.own
        inc = w.category("income", "Interest")
        H.cmd(own, "record_tax_regime", account_id=oid, regime="taxable", effective_from="2025-01-01", evidence_kind="owner_confirmed")
        H.cmd(own, "record_ownership", account_id=oid,
              events=[{"party_id": op, "kind": "tax_allocation", "event": "set", "share": "100", "effective_from": "2025-01-01"}])
        w.post(own, "interest_income", "2025-06-01", [(oac["ledger_account_id"], "CAD", "7000.00"), (inc, "CAD", "-7000.00")])
        before = rows(w, "RP-16", op)
        seen(f"postable/{what} Owner RP-16 before", before)
        slip = dict(tax_year=2025, account_id=oid, currency="CAD", slip_type="T5", amounts={"interest": "7000.00"})
        if what == "slip":
            got = attempt(H.cmd, mc, "record_tax_slip", taxpayer_party_id=mp, **slip)
        elif what == "slip_two_names":
            got = attempt(H.cmd, mc, "record_tax_slip", taxpayer_party_id=op, other_named_party_id=mp, **slip)
        else:
            got = attempt(H.cmd, mc, "record_tax_regime", account_id=oid, regime="tfsa", effective_from="2025-01-01",
                          evidence_kind="member_declared")
        seen(f"postable/{what} member writes", got[0] if got[0] == "OK" else got[1])
        seen(f"postable/{what} Owner RP-16 after", rows(w, "RP-16", op))


for fn in (f1, f2, f3, f4, postable):
    try:
        fn()
    except Exception as e:
        print(f"CHECK FAIL {fn.__name__} stopped: {type(e).__name__}: {str(e)[:400]}", flush=True)
        BAD.append(fn.__name__)
print(f"SUMMARY failed checks: {len(BAD)} {BAD}", flush=True)
sys.exit(1 if BAD else 0)
