# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-FAM, fifth part (9160): what a family member records does not change anybody else's figures. AT-BR-S42 [shared_rate],
[shared_price], [shared_name] and [named_person], one for each finding F1 to F4 of the independent review of 2026-12-25; each fails on
the schema before 9160. The expected values are worked out by hand beside the steps. Invented people and amounts only."""
import uuid
from decimal import Decimal

import run_br_acceptance as R
from br_cases_fam import Fam
from br_cases_fam3 import W_result
from br_cases_fam4 import code

DAY, EARLIER = "2026-05-04", "2026-05-01"


def money(x):
    return None if x is None else f"{Decimal(x):.2f}"


def plain(x):
    return None if x is None else format(Decimal(x).normalize(), "f")


@R.case("AT-BR-S42", "shared_rate")
def s42_shared_rate(server, fx, exp):
    """F1: the rate of a day comes from the Bank or from the Owner, never from a member's own entry"""
    W = Fam(server)
    H, e, a = W.H, {}, {}
    try:
        one, own = W.cred["one"], H.owner
        W.account("owner_usd", {"owner": "100"}, cur="USD")
        W.account("one_usd", {"one": "100"}, cur="USD", cred=one)
        for n, c, amt in (("owner", own, "1000.00"), ("owner_usd", own, "1000.00"), ("one", one, "20.00"), ("one_usd", one, "10.00")):
            H.cmd(c, "set_opening", account_currency_id=W.acid(n), anchor_date="2026-01-01", amount=amt)
        H.bank_rate("USD", EARLIER, "1.30")
        H.bank_rate("USD", DAY, "1.40")

        def worth(cred=own):
            return money(H.q(cred, "report", report_code="RP-01", as_of=DAY, reporting_currency="CAD")["reporting"]["known_net"])

        def rate(day, cred=own):
            r = H.q(cred, "fx_rate", base="USD", quote="CAD", date=day)
            return [plain(r["rate"]), r["quality"]]

        def settled(day):
            r = H.q(own, "fx_contexts", base="USD", quote="CAD", date=day)["contexts"]["settlement"]
            return [plain(r["rate"]), r["quality"]]
        e["before"], a["before"] = "2434.00", worth()                                  # 1020 + 1010 x 1.40
        j = H.cmd(one, "post_transaction", economic_type="consumption_expense", transaction_date=DAY, description="Synthetic purchase",
                  lines=W.lines("one_usd", Decimal("1.00"), ("expense", "USD", "Travel")))["journal_id"]
        mine = dict(quality="EVIDENCED_SETTLEMENT", source="Synthetic shop", journal_id=j)
        H.cmd(one, "record_fx_quote", base="USD", quote="CAD", rate="99", as_of=DAY, **mine)
        e["after a member's rate"] = ["2432.60", ["1.4", "REFERENCE"], ["1.4", "REFERENCE"], [None, "MISSING"]]      # 1020 + 1009 x 1.40
        a["after a member's rate"] = [worth(), rate(DAY), rate(DAY, one), settled(DAY)]
        H.cmd(one, "record_fx_quote", base="CAD", quote="USD", rate="0.01", as_of=DAY, **mine)                       # the pair the other way round
        H.cmd(one, "record_fx_quote", base="USD", quote="CAD", rate="99", as_of=EARLIER, **mine)                     # a day in the past
        e["other pair, past day"] = ["2432.60", ["1.4", "REFERENCE"], ["1.3", "REFERENCE"], [None, "MISSING"]]
        a["other pair, past day"] = [worth(), rate(DAY), rate(EARLIER), settled(EARLIER)]
        H.cmd(one, "record_fx_conversion", from_account_currency_id=W.acid("one_usd"), to_account_currency_id=W.acid("one"), from_amount="0.01",
              to_amount="5.00", settlement_rate="500", transaction_date=DAY, description="Synthetic conversion", evidence_ref={"doc": "synthetic-advice"})
        e["after a member's conversion"] = ["2437.59", ["1.4", "REFERENCE"]]           # 1025 + 1008.99 x 1.40 = 2437.586
        a["after a member's conversion"] = [worth(), rate(DAY)]
        # the member's own record keeps its rate
        conv = H.q(one, "rp13_currency_position", as_of=DAY, reporting_currency="CAD")["conversions"]
        e["the member's record"], a["the member's record"] = [["USD", "0.01", "500"]], [[c["from_currency"], money(c["from_amount"]), plain(c["settlement_rate"])] for c in conv]
        # the Owner's settlement rate counts for everybody, and a member's later one does not replace it
        H.cmd(own, "record_fx_quote", base="USD", quote="CAD", rate="1.60", as_of=DAY, quality="EVIDENCED_SETTLEMENT", source="Synthetic advice",
              evidence_ref={"doc": "synthetic-advice"})
        want = ["2639.38", ["1.6", "EVIDENCED_SETTLEMENT"], ["1.6", "EVIDENCED_SETTLEMENT"], ["1.6", "EVIDENCED_SETTLEMENT"]]      # 1025 + 1008.99 x 1.60 = 2639.384
        e["the Owner's rate"], a["the Owner's rate"] = want, [worth(), rate(DAY), rate(DAY, one), settled(DAY)]
        H.cmd(one, "record_fx_quote", base="USD", quote="CAD", rate="77", as_of=DAY, **mine)
        e["a member again"], a["a member again"] = want, [worth(), rate(DAY), rate(DAY, one), settled(DAY)]
        return W_result(W, server, e, a, negative_cases=5)
    finally:
        W.close()


@R.case("AT-BR-S42", "shared_price")
def s42_shared_price(server, fx, exp):
    """F2: a price a member records counts in the accounts they may post to; the Owner's price counts everywhere"""
    W = Fam(server)
    H, e, a = W.H, {}, {}
    try:
        one, own, X = W.cred["one"], H.owner, "00000000-0000-4000-8000-0000000000a1"
        P = {"inv_owner": (own, {"owner": "100"}, "100", "1000.00"), "inv_one": (one, {"one": "100"}, "1", "20.00"),
             "inv_joint": (own, {"one": "60", "owner": "40"}, "10", "50.00")}
        for n, (c, shares, units, cost) in P.items():
            W.account(n, shares, kind="investment", cred=c)
            H.cmd(c, "set_opening", account_currency_id=W.acid(n), anchor_date="2026-01-01", amount=cost)
            H.cmd(c, "record_investment_lot", account_currency_id=W.acid(n), instrument_id=X, units=units, cost=cost, acquired_on="2026-01-10",
                  evidence_ref={"doc": "synthetic-trade"})
        for n, p in (("inv_owner", "owner"), ("inv_one", "one")):                      # one taxable pool each
            H.cmd(W.cred[p], "record_ownership", account_id=W.acc[n], evidence_kind="document",
                  events=[{"party_id": W.party[p], "kind": "tax_allocation", "event": "set", "share": "100", "effective_from": "2026-01-01"}])
            H.cmd(W.cred[p], "record_tax_regime", account_id=W.acc[n], regime="taxable", effective_from="2026-01-01")
        H.cmd(own, "set_grant", member_id=W.member["one"], account_id=W.acc["inv_owner"], can_view=True, can_post=False)
        v0 = H.cmd(own, "record_valuation", instrument_id=X, valuation_date="2026-03-31", price="10", currency="CAD", source="Synthetic price")["ledger_version"]

        def figures(cred, day, **kw):
            r = H.q(cred, "report", report_code="RP-01", as_of=day, **kw)
            by = {x["account_currency_id"]: money(x["market_value"]) for x in r["rows"]}
            return [by[W.acid(n)] for n in P] + [money(r["totals"]["CAD"]["net_at_valuation"])]

        def pool(who):
            r = H.q(W.cred[who], "tax_cost_pools", as_of="2026-04-30", taxpayer_party_id=W.party[who])
            return [money(x["market_value"]) for x in r["pools"]]
        first = ["1000.00", "10.00", "100.00", "1110.00"]                              # units x 10; the accounts hold nothing but the security
        e["the Owner's price"], a["the Owner's price"] = [first, first], [figures(own, "2026-04-30"), figures(one, "2026-04-30")]
        H.cmd(one, "record_valuation", instrument_id=X, valuation_date="2026-04-30", price="999", currency="CAD", source="Synthetic price")
        second = ["1000.00", "999.00", "9990.00", "11989.00"]                          # own and joint account at 999, the Owner's at 10
        e["a member's price"], a["a member's price"] = [second, second], [figures(own, "2026-04-30"), figures(one, "2026-04-30")]
        e["tax pools"], a["tax pools"] = {"owner": ["1000.00"], "one": ["999.00"]}, {"owner": pool("owner"), "one": pool("one")}
        pos = H.q(own, "investment_position", account_currency_id=W.acid("inv_owner"), as_of="2026-04-30")["instruments"][0]["valuation"]
        e["price used for the Owner"], a["price used for the Owner"] = ["10", "2026-03-31"], [plain(pos["price"]), str(pos["valuation_date"])]
        e["at the earlier version"], a["at the earlier version"] = first, figures(own, "2026-04-30", ledger_version=v0)
        H.cmd(own, "record_valuation", instrument_id=X, valuation_date="2026-05-01", price="12", currency="CAD", source="Synthetic price")
        third = ["1200.00", "12.00", "120.00", "1332.00"]
        e["the Owner's later price"], a["the Owner's later price"] = [third, third], [figures(own, "2026-05-02"), figures(one, "2026-05-02")]
        # a security held only where the member may not post is answered like one that does not exist
        Y = "00000000-0000-4000-8000-0000000000a2"
        H.cmd(own, "record_investment_lot", account_currency_id=W.acid("inv_owner"), instrument_id=Y, units="1", cost="1.00", acquired_on="2026-01-10",
              evidence_ref={"doc": "synthetic-trade"})
        price = lambda i: code(W, "one", "record_valuation", instrument_id=i, valuation_date="2026-05-02", price="5", currency="CAD", source="Synthetic price")   # noqa: E731
        e["not held"], a["not held"] = ["NOT_FOUND", "NOT_FOUND"], [price(Y), price(str(uuid.uuid4()))]
        return W_result(W, server, e, a, negative_cases=2)
    finally:
        W.close()


@R.case("AT-BR-S42", "shared_name")
def s42_shared_name(server, fx, exp):
    """F3: a document is filed by a printed name only through the names the Owner recorded"""
    W = Fam(server)
    H, e, a = W.H, {}, {}
    try:
        one, own, P = W.cred["one"], H.owner, W.party
        robert = H.cmd(own, "create_party", kind="person", display_name="Robert Sample")["party_id"]

        def t5(*names):
            r = H.cmd(own, "file_tax_document", doc_class="T5", printed_names=list(names), tax_year=2025, amount="5000.00", currency="CAD",
                      issuer_name="Synthetic Bank", evidence_ref={"doc": "synthetic-t5"})
            return [r["state"], r.get("hold_reason"), sorted(str(f["taxpayer_party_id"]) for f in r["filings"] if f.get("taxpayer_party_id"))]
        held, seen = ["HELD_FOR_REVIEW", "TAXPAYER_UNKNOWN", []], lambda: len(H.q(one, "tax_documents")["documents"])
        alias = lambda who, p, **kw: code(W, who, "record_party_alias", party_id=p, alias="R. Sample", **kw)   # noqa: E731
        bot = W.ai("one", ["one"])
        e["alias refused"] = {"own person": "FORBIDDEN_ROLE", "other person": "FORBIDDEN_ROLE", "withdrawn": "FORBIDDEN_ROLE", "by the AI": "FORBIDDEN_CHANNEL"}
        a["alias refused"] = {"own person": alias("one", P["one"]), "other person": alias("one", robert), "withdrawn": alias("one", robert, event="ended"),
                              "by the AI": alias(bot, P["one"])}
        e["unknown name"], a["unknown name"] = [held, 0], [t5("R. Sample"), seen()]
        # persons a member enters, with the printed name itself and with the name of somebody the Owner recorded
        for n in ("R. Sample", "Robert Sample"):
            H.cmd(one, "create_party", kind="person", display_name=n)
        e["a member's person"], a["a member's person"] = [held, ["FILED", None, [robert]], 0], [t5("R. Sample"), t5("Robert Sample"), seen()]

        # a name a member recorded before 9160 (written here directly) counts neither as set nor as ended
        def row(party, event):
            with H.definer() as cx:
                cx.execute("insert into bnx.party_alias(id, party_id, alias, alias_key, event, recorded_by, recorded_version) "
                           "values (gen_random_uuid(), %s, 'R. Sample', bnx.name_key('R. Sample'), %s, %s, bnx.next_version())", (party, event, W.member["one"]))
                cx.commit()
        row(P["one"], "set")
        e["a member's older name"], a["a member's older name"] = [held, 0], [t5("R. Sample"), seen()]
        H.cmd(own, "record_party_alias", party_id=robert, alias="R. Sample")
        e["the Owner's name"], a["the Owner's name"] = ["FILED", None, [robert]], t5("R. SAMPLE")
        row(robert, "ended")
        e["ended by a member"], a["ended by a member"] = ["FILED", None, [robert]], t5("R. Sample")
        # a member's own printed name still brings the document to that member, and the Owner withdraws a name
        e["a member's own name"], a["a member's own name"] = [["FILED", None, [P["one"]]], 1], [t5("Test Member One"), seen()]
        H.cmd(own, "record_party_alias", party_id=robert, alias="R. Sample", event="ended")
        e["ended by the Owner"], a["ended by the Owner"] = held, t5("R. Sample")
        return W_result(W, server, e, a, negative_cases=len(e["alias refused"]) + 4)
    finally:
        W.close()


@R.case("AT-BR-S42", "named_person")
def s42_named_person(server, fx, exp):
    """F4: a member names only themselves as holder, beneficial owner or taxpayer"""
    W = Fam(server)
    H, e, a = W.H, {}, {}
    try:
        one, own, P = W.cred["one"], H.owner, W.party
        H.cmd(own, "set_grant", member_id=W.member["one"], account_id=W.acc["owner"], can_view=True, can_post=False)     # so the Owner is a person they see
        friend = H.cmd(one, "create_party", kind="person", display_name="Synthetic Friend")["party_id"]
        others = {"owner": P["owner"], "two": P["two"], "friend": friend, "unknown": str(uuid.uuid4())}

        def hold(who, n, p, kind, event="set", share="40"):
            return code(W, who, "record_ownership", account_id=W.acc[n], events=[
                {"party_id": p, "kind": kind, "event": event, "effective_from": "2026-01-01", **({"share": share} if event == "set" else {})}])
        kinds = ("legal_owner", "beneficial_owner", "tax_allocation")
        e["holder refused"] = {f"{k} {n} {v}": "VALIDATION_FAILED" for k in kinds for n in others for v in ("set", "ended")}
        a["holder refused"] = {f"{k} {n} {v}": hold("one", "one", p, k, v) for k in kinds for n, p in others.items() for v in ("set", "ended")}
        e["themselves"], a["themselves"] = ["ok", "ok"], [hold("one", "one", P["one"], k, share="100") for k in kinds[1:]]
        e["the Owner names anybody"], a["the Owner names anybody"] = ["ok", "ok"], [hold("owner", "two", P["owner"], k) for k in kinds[1:]]

        # a donation from the member's own account
        H.cmd(own, "set_category_tax_tag", category_id=W.cat[("expense", "CAD", "Groceries")], tax_tag="donation")
        gift = W.spend("one", "one", Decimal("900.00"), "2026-02-03", "Synthetic donation")

        def tagged(who):
            r = H.q(own, "report", report_code="RP-17", tax_year=2026, taxpayer_party_id=P[who])
            return [money(x["amount"]) for x in r["rows"] if x["row_kind"] == "tagged_spending"]
        payer = lambda who, j, p: code(W, who, "set_transaction_taxpayer", journal_id=j, taxpayer_party_id=p)   # noqa: E731
        listed = lambda cred, j: sorted(x["party_id"] for x in H.q(cred, "transaction_taxpayer", journal_id=j)["taxpayers"])   # noqa: E731
        e["taxpayer refused"], a["taxpayer refused"] = {n: "VALIDATION_FAILED" for n in others}, {n: payer("one", gift, p) for n, p in others.items()}
        H.cmd(one, "set_transaction_taxpayer", journal_id=gift, taxpayer_party_id=P["one"])
        e["donations"], a["donations"] = {"owner": [], "one": ["900.00"]}, {"owner": tagged("owner"), "one": tagged("one")}
        e["choices"], a["choices"] = [P["one"]], listed(one, gift)

        # a joint account: a person the Owner assigned stays as they are and can be sent again; the member may take the payment over
        both = W.spend("one", "joint", Decimal("50.00"), "2026-02-04", "Synthetic joint donation")
        H.cmd(own, "set_transaction_taxpayer", journal_id=both, taxpayer_party_id=P["two"])
        q = H.q(one, "transaction_taxpayer", journal_id=both)
        e["assigned by the Owner"] = [P["two"], sorted([P["one"], P["two"]]), False]
        a["assigned by the Owner"] = [q["taxpayer_party_id"], listed(one, both),
                                      H.cmd(one, "set_transaction_taxpayer", journal_id=both, taxpayer_party_id=P["two"])["changed"]]
        H.cmd(one, "set_transaction_taxpayer", journal_id=both, taxpayer_party_id=P["one"])
        e["not given back"], a["not given back"] = ["VALIDATION_FAILED", [P["one"]]], [payer("one", both, P["two"]), listed(one, both)]
        e["the Owner assigns anybody"], a["the Owner assigns anybody"] = ["ok", "ok"], [payer("owner", both, P["two"]), payer("owner", gift, P["owner"])]
        return W_result(W, server, e, a, negative_cases=len(e["holder refused"]) + len(e["taxpayer refused"]) + 1)
    finally:
        W.close()
