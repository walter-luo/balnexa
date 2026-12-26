# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""BR-AST-1...3 cases (AT-BR-S51): the property record, its value over time, linked loans, owners, the rental result and net worth, migration
9131. Expected values come only from tests/oracle/property_reference.py."""
import datetime
import json
import uuid

import psycopg

import harness as h
import run_br_acceptance as R
import br_cases_wp12b as W12B
import run_s4_core1 as C1
import run_s4_core3 as C3
from br_cases_loans import LoanWorld, refused, _path, _differs, _result                                             # noqa: F401

FIELDS = ("name", "city", "building", "use", "sale", "value", "counts_at", "counted", "book", "recorded_cost", "cost_difference", "change", "change_against",
          "owed", "owned", "owned_percent")


class PropertyWorld(LoanWorld):
    def __init__(self, server, fx, H=None):
        super().__init__(server, dict(fx, loans=fx["property"]), H)
        self.props, self.costs, self.party = {}, {}, {}
        for n in sorted({n for o in fx["property"]["owners"].values() for n in o}):
            self.party[n] = self.H.cmd(self.H.owner, "create_party", kind="person", display_name=n)["party_id"]
        for a, o in sorted(fx["property"]["owners"].items()):
            self.H.cmd(self.H.owner, "record_ownership", account_id=self.acc_id[a], evidence_kind="document",
                       events=[{"party_id": self.party[n], "kind": "legal_owner", "event": "set", "share": s, "effective_from": "2015-01-01"} for n, s in o.items()])
        self.member_sees(fx["property"]["member_sees"])
        self.member = self.H.login("g-member")

    def record(self, s, cred=None, **k):
        c = {x: s[x] for x in ("city", "region", "country", "building", "uses", "land_cost", "sale_date", "sale_price") if x in s}
        c.update(name=s["label"], **({"property_id": self.props[s["name"]]} if s["name"] in self.props else {"account_currency_id": self.ac(s["account"])}))
        return self.H.cmd(cred or self.H.owner, "record_property", **{x: v for x, v in dict(c, **k).items() if v is not None})

    def step(self, s):
        H, k = self.H, s["do"]
        p = {"property_id": self.props.get(s.get("property"))}
        if k == "property":
            self.props[s["name"]] = self.record(s)["property_id"]
        elif k == "value":
            H.cmd(H.owner, "record_property_value", **p, valued_on=s["valued_on"], source=s["source"], amount=s["amount"], note="Synthetic note")
        elif k == "withdraw_value":
            H.cmd(H.owner, "record_property_value", **p, valued_on=s["valued_on"], source=s["source"], event="withdrawn")
        elif k == "cost":
            self.costs[s["name"]] = H.cmd(H.owner, "record_property_cost", **p, kind=s["kind"], spent_on=s["spent_on"], amount=s["amount"], description="Synthetic cost")["cost_id"]
        elif k == "withdraw_cost":
            H.cmd(H.owner, "record_property_cost", **p, cost_id=self.costs[s["name"]], event="withdrawn")
        elif k in ("secure", "release"):
            H.cmd(H.owner, "link_property_loan", **p, loan_id=self.loans[s["loan"]], event="linked" if k == "secure" else "unlinked")
        elif k == "assign":
            H.cmd(H.owner, "set_transaction_property", journal_id=self.names[s["journal"]], **p)
        else:
            super().step(s)

    def look(self, cred, cp, **q):
        """what this reader sees at a checkpoint, in the reference's shape"""
        H, d = self.H, cp["as_of"]
        pn, ln, jn, an = ({v: k for k, v in x.items()} for x in (self.props, self.loans, self.names, {n: self.ac(n) for n in self.acs}))
        r = H.q(cred, "properties", as_of=d, **q)
        shape = lambda i: dict({k: i[k] for k in FIELDS}, loans=[[ln[x["loan_id"]], x["balance"]] for x in i["loans"]], markers=sorted(i["markers"]))      # noqa: E731
        out = {"list": {pn[i["property_id"]]: shape(i) for i in r["items"]}, "totals": r["totals"].get("CAD"), "detail": {}}
        for i in r["items"]:
            x = H.q(cred, "property", property_id=i["property_id"], as_of=d, detail_year=cp["year"], **q)
            if shape(x["property"]) != shape(i):
                raise R.Mismatch("the list and the detail of a property differ")
            out["detail"][pn[i["property_id"]]] = {
                "owners": [[o["name"], o["share"], o["counted"], o["owed"], o["owned"]] for o in x["owners"]],
                "rental": {"partial": x["rental"]["partial"],
                           "years": [{k: y[k] for k in ("year", "income", "costs", "loan_interest", "result", "days")} for y in x["rental"]["years"]]},
                "transactions": sorted([t["date"], jn[t["journal_id"]], t["basis"], t["amounts"].get("CAD")] for t in x["transactions"]),
                "values": sorted(([v["valued_on"], v["source"], v["amount"]] for v in x["values"]), reverse=True),
                "costs": sorted([c["spent_on"], c["kind"], c["amount"]] for c in x["costs"])}
        b = H.q(cred, "report", report_code="RP-01", as_of=d, **q)
        t = b["totals"]["CAD"]
        out["rp01"] = {"rows": {an[x["account_currency_id"]]: [x["amount"], x["market_value"], x["unrealized"], x.get("valued_on"), x.get("value_source")] for x in b["rows"]},
                       "known_net": t["known_net"], "market_adjustment": t["market_adjustment"], "net_at_valuation": t["net_at_valuation"],
                       "says_so": "a property at its latest confirmed value" in b["basis"]}
        if cp.get("trend"):
            z = H.q(cred, "report", report_code="RP-02", date_from=f"{cp['trend']}-01-01", date_to=d, compare="year", **q)
            out["rp02"] = [[x["to"], x["opening_net"], x["closing_net"], x["market_adjustment_open"], x["market_adjustment_close"], x["closing_at_valuation"]] for x in z["rows"]]
        return out


def play(W, fx):
    """-> {checkpoint.reader.part}: read at the head (the Owner and the AI in turn; the member) and again at its own ledger version"""
    act, asked = {}, []

    def ask(cp, sfx, i, **q):
        for who, cred in (("all", W.H.owner if i % 2 else W.ai), ("member", W.member)):
            act.update({f"{cp['name']}.{who}.{k}{sfx}": v for k, v in W.look(cred, cp, **q).items()})
    for s in fx["property"]["timeline"]:
        W.step(s)
        for cp in s.get("checkpoints", []):
            asked.append((cp, W.version()))
            ask(cp, "", len(asked))
    for i, (cp, v) in enumerate(asked):
        ask(cp, ".replayed", i, ledger_version=v)
    return act


def expected_play(exp):
    return {f"{c}.{k}{sfx}": v for c, x in exp["property"]["checkpoints"].items() for k, v in x.items() for sfx in ("", ".replayed")}


@R.case("AT-BR-S51", "timeline", "S51_property.json")
def s51_timeline(server, fx, exp):
    """Two properties of one household, one with a mortgage and then a tenant, one sold: records, costs, values from three sources (two of
    one day, one withdrawn), a second loan linked and released, joint owners, rent, a corrected repair, transactions taken away from a
    property. The list, the detail and the net worth reports equal the reference for the Owner, the AI and a member who does
    not see the loans, at ten points, and again at the ledger version of each point after everything else happened."""
    W = PropertyWorld(server, fx)
    try:
        act = play(W, fx)
        return _result(server, W, expected_play(exp), act, {}, [])
    finally:
        W.close()


def private_text(field, fn, *a, **k):
    """refused with VALIDATION_FAILED naming the field, by the property's own check or by the one for every note (9089)"""
    try:
        fn(*a, **k)
    except psycopg.Error as e:
        if e.diag.message_primary == "VALIDATION_FAILED" and (e.diag.message_detail or "").split(".")[-1] == field:
            return f"VALIDATION_FAILED {e.diag.message_detail}"
        raise
    raise R.Mismatch(f"a private text was accepted in {field}")


def small():
    """Two properties, a mortgage, a second mortgage on the same lender account, a loan in dollars, and an ordinary other asset."""
    cad = {"A": "bank_deposit", "H": "loan_payable", "P1": "other_asset", "P2": "other_asset", "Q": "other_asset"}
    acc = {n: {"kind": k, "currency": "CAD"} for n, k in cad.items()}
    rec = lambda n, a: {"do": "property", "name": n, "account": a, "label": f"Synthetic {n}", "city": "Toronto", "region": "Ontario", "country": "CA",      # noqa: E731
                        "building": "detached", "uses": [{"from": "2020-01-01", "use": "rental"}]}
    T = [{"do": "opening", "account": "A", "date": "2025-12-31", "amount": "9000.00"}, {"do": "opening", "account": "H", "date": "2025-12-31", "amount": "-100000.00"},
         {"do": "opening", "account": "P1", "date": "2025-12-31", "amount": "300000.00"}, {"do": "opening", "account": "P2", "date": "2025-12-31", "amount": "50000.00"},
         {"do": "loan", "name": "home", "account": "H", "principal": "100000.00", "start": "2025-12-31"},
         {"do": "loan", "name": "second", "account": "H", "principal": "5000.00", "start": "2025-12-31"},
         rec("one", "P1"), rec("two", "P2"), {"do": "secure", "loan": "home", "property": "one"},
         {"do": "value", "property": "one", "valued_on": "2026-01-10", "source": "appraisal", "amount": "350000.00"},
         {"do": "post", "name": "R", "type": "income", "date": "2026-01-15", "lines": {"A": "1000.00"}, "cats": {"Rental Income": "-1000.00"}},
         {"do": "assign", "journal": "R", "property": "one"},
         {"do": "post", "name": "M", "type": "internal_transfer", "date": "2026-01-16", "lines": {"A": "-100.00", "H": "100.00"}}]
    return {"institutions": {"Synthetic Bank One": {"jurisdiction": "CA", "kind": "bank"}},
            "accounts": dict({n: dict(a, **({} if a["kind"] == "other_asset" else {"institution": "Synthetic Bank One"})) for n, a in acc.items()},
                             U={"kind": "loan_payable", "currency": "USD", "institution": "Synthetic Bank One"}),
            "property": {"accounts": acc, "owners": {"P1": {"Synthetic Ash": "50", "Synthetic Birch": "50"}}, "income_categories": ["Rental Income"],
                         "member_sees": ["A", "P1"], "timeline": T}}


@R.case("AT-BR-S51", "rules")
def s51_rules(server, fx, exp):
    """What is refused and who may do what: a value or cost in the future, impossible records, street addresses and other private numbers in
    every text field, a second record on one account, a loan linked to two properties (also through a second loan of the same
    account), a loan in another currency, an account that is no property; every write by an AI; a member writes only with posting grants
    on every account concerned and learns nothing about hidden loans or properties; repeated commands change nothing; a corrected or purely internal transaction cannot
    be assigned; nothing refused writes anything. A net worth report saved before a new value recomputes to the same bytes and is stale."""
    fix = small()
    W = PropertyWorld(server, fix)
    H, neg, bad, act = W.H, {}, [], {}
    try:
        for s in fix["property"]["timeline"]:
            W.step(s)
        base = next(s for s in fix["property"]["timeline"] if s.get("name") == "one")
        one, two = W.props["one"], W.props["two"]
        today = datetime.date.fromisoformat(H.q(H.owner, "upcoming")["household_today"])
        later = (today + datetime.timedelta(days=1)).isoformat()
        count = lambda: W12B.definer_one(H, "select (select version from bnx.ledger_state), (select count(*) from bnx.property_event), (select count(*) from bnx.property_value_event), "       # noqa: E731
                                            "(select count(*) from bnx.property_cost_event), (select count(*) from bnx.property_loan_event), (select count(*) from bnx.journal_property_event)")
        none = count()
        # synthetic addresses and numbers only
        private = {"street": "12 Synthetic Maple Street", "postal code": "Unit at M5V 9Z9", "French street": "44, rue Synthetique", "Chinese house number": "模拟路 18号",
                   "phone": "call 416-555-0199", "long number": "file 123456789012"}
        for n, t in private.items():
            neg[f"name with {n}"] = refused("VALIDATION_FAILED", "name", W.record, base, name=t)
            neg[f"value note with {n}"] = private_text("note", H.cmd, H.owner, "record_property_value", property_id=one, valued_on="2026-01-11",
                                                  source="appraisal", amount="1.00", note=t)
            neg[f"cost text with {n}"] = private_text("description", H.cmd, H.owner, "record_property_cost", property_id=one, kind="improvement",
                                                 spent_on="2026-01-11", amount="1.00", description=t)
        for n, f, k in [("no city", "city", dict(city="")), ("a number in the city", "city", dict(city="Toronto 5")), ("country as a word", "country", dict(country="Canada")),
                        ("unknown building", "building", dict(building="castle")), ("no use", "uses", dict(uses=[])), ("unknown use", "uses", dict(uses=[{"from": "2020-01-01", "use": "party"}])),
                        ("uses out of order", "uses", dict(uses=[{"from": "2021-01-01", "use": "home"}, {"from": "2020-01-01", "use": "rental"}])),
                        ("use from the future", "uses", dict(uses=[{"from": later, "use": "home"}])), ("land with three decimals", "land_cost", dict(land_cost="1.001")),
                        ("sale without a price", "sale_price", dict(sale_date="2026-01-20")), ("price without a sale", "sale_price", dict(sale_price="5.00")),
                        ("sale in the future", "sale_date", dict(sale_date=later, sale_price="5.00")), ("sale before the first use", "sale_date", dict(sale_date="2019-12-31", sale_price="5.00")),
                        ("record moved to another account", "account_currency_id", dict(account_currency_id=W.ac("Q")))]:
            neg[f"record, {n}"] = refused("VALIDATION_FAILED", f, W.record, base, **k)
        new = lambda ac: W.record(dict(base, name="new", account=ac))                                              # noqa: E731
        neg["second record on one account"] = refused("ALREADY_RECORDED", "account_currency_id", new, "P1")
        neg["record on a bank account"] = refused("VALIDATION_FAILED", "account_currency_id", new, "A")
        val = lambda **k: dict(dict(property_id=one, valued_on="2026-01-12", source="own_estimate", amount="1000.00"), **k)                      # noqa: E731
        for n, f, k in [("in the future", "valued_on", dict(valued_on=later)), ("no day", "valued_on", dict(valued_on=None)), ("unknown source", "source", dict(source="neighbour")),
                        ("zero", "amount", dict(amount="0.00")), ("negative", "amount", dict(amount="-5.00")), ("three decimals", "amount", dict(amount="5.001"))]:
            neg[f"value, {n}"] = refused("VALIDATION_FAILED", f, H.cmd, H.owner, "record_property_value", **val(**k))
        neg["value withdrawn that was never recorded"] = refused("NOT_AVAILABLE", "", H.cmd, H.owner, "record_property_value", **val(event="withdrawn"))
        cost = lambda **k: dict(dict(property_id=one, kind="purchase_price", spent_on="2026-01-12", amount="1000.00"), **k)                      # noqa: E731
        for n, f, k in [("in the future", "spent_on", dict(spent_on=later)), ("unknown kind", "kind", dict(kind="tax")), ("zero", "amount", dict(amount="0"))]:
            neg[f"cost, {n}"] = refused("VALIDATION_FAILED", f, H.cmd, H.owner, "record_property_cost", **cost(**k))
        neg["cost withdrawn that does not exist"] = refused("NOT_AVAILABLE", "", H.cmd, H.owner, "record_property_cost", property_id=one, cost_id=str(uuid.uuid4()), event="withdrawn")
        link = lambda p, ln, cred=None, **k: H.cmd(cred or H.owner, "link_property_loan", property_id=p, loan_id=W.loans[ln], **k)                 # noqa: E731
        party = H.cmd(H.owner, "create_party", kind="organization", display_name="Synthetic Lender Two")["party_id"]
        W.loans["usd"] = H.cmd(H.owner, "declare_loan", currency="USD", principal="10.00", start="2026-01-01", lender_party_id=party, borrower_party_id=W.borrower,
                               payable_account_currency_id=W.ac("U"), evidence_ref={"doc": "synthetic"})["loan_id"]
        none = count()
        neg["loan on two properties"] = refused("ALREADY_RECORDED", "loan_id", link, two, "home")
        neg["another loan of the same account on another property"] = refused("ALREADY_RECORDED", "loan_id", link, two, "second")
        neg["loan in another currency"] = refused("VALIDATION_FAILED", "loan_id", link, one, "usd")
        neg["loan released that is not linked"] = refused("NOT_AVAILABLE", "", link, two, "home", event="unlinked")
        put = lambda j, p, cred=None: H.cmd(cred or H.owner, "set_transaction_property", journal_id=W.names[j], property_id=p)                    # noqa: E731
        neg["transaction without income or cost"] = refused("VALIDATION_FAILED", "journal_id", put, "M", one)
        neg["unknown transaction"] = refused("NOT_AVAILABLE", "", H.cmd, H.owner, "set_transaction_property", journal_id=str(uuid.uuid4()), property_id=one)
        neg["property left out"] = refused("VALIDATION_FAILED", "property_id", H.cmd, H.owner, "set_transaction_property", journal_id=W.names["R"])
        neg["unknown property"] = refused("NOT_AVAILABLE", "", H.q, H.owner, "property", property_id=str(uuid.uuid4()))
        writes = {"record": lambda c: W.record(base, c), "value": lambda c: H.cmd(c, "record_property_value", **val()), "cost": lambda c: H.cmd(c, "record_property_cost", **cost()),
                  "link": lambda c: link(one, "home", c, event="unlinked"), "assign": lambda c: put("R", None, c)}
        for n, f in writes.items():
            neg[f"{n} by the AI"] = C1.expect_err(f, "", W.ai)
            neg[f"{n} by a member who may only look"] = C1.expect_err(f, "NOT_AVAILABLE" if n == "link" else "NOT_POSTABLE", W.member)
        # repeated commands
        act["unchanged"] = [W.record(base)["changed"], H.cmd(H.owner, "record_property_value", **val(valued_on="2026-01-10", source="appraisal", amount="350000.00", note="Synthetic note"))["changed"],
                            link(one, "home")["changed"], put("R", one)["changed"]]
        if count() != none:
            bad.append(f"a refused or repeated command wrote something: {none} {count()}")
        # rights
        seen = lambda c: [[i["name"], i["owned"], i["markers"], i["can_change"]] for i in H.q(c, "properties", as_of="2026-01-31")["items"]]       # noqa: E731
        act["member without the loan"] = seen(W.member)
        d = H.q(W.member, "property", property_id=one, as_of="2026-01-31")
        if W.loans["home"] in json.dumps(d) or W.ac("H") in json.dumps(d):
            bad.append("the member learns the hidden loan's id")
        act["accounts without a record"] = [[x["account_label"] for x in H.q(c, "properties")["accounts_without_record"]] for c in (H.owner, W.member)]
        neg["hidden property"] = refused("NOT_AVAILABLE", "", H.q, W.member, "property", property_id=two)
        ai2 = {"kind": "bearer", "secret": C3.token(H, *C3.consent(H, ["finance.read"], acs=[W.ac("P1")]))["access_token"]}
        act["an AI consented to the property only"] = seen(ai2)
        for n in ("P1",):
            H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=W.acc_id[n], can_view=True, can_post=True)
        act["member with a posting grant"] = [writes["value"](W.member)["changed"], seen(W.member)[0][3]]
        neg["assign without a grant on the bank account"] = C1.expect_err(writes["assign"], "NOT_POSTABLE", W.member)
        neg["link without seeing the loan"] = C1.expect_err(writes["link"], "NOT_AVAILABLE", W.member)
        # a corrected transaction
        W.step({"do": "correct", "journal": "R", "replacement": {"name": "R2", "type": "income", "date": "2026-01-15", "lines": {"A": "1100.00"}, "cats": {"Rental Income": "-1100.00"}}})
        neg["assign the corrected transaction"] = refused("ALREADY_CORRECTED", "", put, "R", one)
        act["the correction keeps the property"] = H.q(H.owner, "property", property_id=one, as_of="2026-01-31")["rental"]["years"][-1]["income"]
        # a net worth report saved before a new value and before a sale
        act["saved"] = []
        for step in (lambda: H.cmd(H.owner, "record_property_value", **val(valued_on="2026-01-20", amount="360000.00")),
                     lambda: H.cmd(H.owner, "record_property_value", **val(valued_on="2026-02-02", amount="370000.00")),
                     lambda: W.record(base, sale_date="2026-01-30", sale_price="365000.00")):
            s = H.cmd(H.owner, "create_report_snapshot", report_code="RP-01", params={"as_of": "2026-01-31"})
            b0 = H.q(H.owner, "snapshot_status", snapshot_id=s["snapshot_id"])["status"]
            step()
            st, rp = H.q(H.owner, "snapshot_status", snapshot_id=s["snapshot_id"]), H.q(H.owner, "replay_snapshot", snapshot_id=s["snapshot_id"], recompute=True)
            act["saved"].append([b0, st["status"], st.get("reasons", []), rp["recompute_matches"], rp["result"] == s["result"]])
        neg["value on the day of the sale"] = refused("VALIDATION_FAILED", "valued_on", H.cmd, H.owner, "record_property_value", **val(valued_on="2026-01-30"))
        e = {"unchanged": [False] * 4, "member without the loan": [["Synthetic one", "350000.00", ["PARTIAL_SCOPE"], False]],
             "accounts without a record": [["Synthetic Q"], []], "an AI consented to the property only": [["Synthetic one", "350000.00", ["PARTIAL_SCOPE"], False]],
             "member with a posting grant": [True, True], "the correction keeps the property": "1100.00",
             "saved": [["CURRENT", "STALE", ["PRICE_CHANGED"], True, True], ["CURRENT", "CURRENT", [], True, True], ["CURRENT", "STALE", ["PRICE_CHANGED"], True, True]]}
        return _result(server, W, e, act, neg, bad)
    finally:
        W.close()


@R.case("AT-BR-S51", "upgrade_9094")
def s51_upgrade(server, fx, exp):
    """A household on the released chain (9094) with a house kept as an ordinary other asset and a saved net worth report, upgraded to the
    head: balances, the ledger version, the report and the saved copy are unchanged, no property exists; after a record and a value the
    report names the value, its date and source, and the copy saved before is stale but recomputes to the same bytes."""
    import br_cases_tax5 as T5
    db = "bnx_br_s51up_" + uuid.uuid4().hex[:8]
    H = W12B.household_on(server, db, W12B.chain_upto("9094"))
    try:
        H.br_db = db
        W12B.bank(H, "Synthetic chequing", "9000.00")
        r = H.cmd(H.owner, "create_account", kind="other_asset", label="Synthetic house", currencies=["CAD"])["account_currencies"][0]
        H.cmd(H.owner, "set_opening", account_currency_id=r["account_currency_id"], anchor_date="2026-01-01", amount="300000.00")
        prm = {"as_of": "2026-03-31"}
        rep = lambda: {k: v for k, v in H.q(H.owner, "report", report_code="RP-01", **prm).items() if k not in ("ledger_version", "generated_at")}        # noqa: E731
        rep0 = rep()
        s = H.cmd(H.owner, "create_report_snapshot", report_code="RP-01", params=prm)
        before, v0 = T5.books(H)
        out = h.migrate(server, db)
        H.owner = H.login("g-owner")
        after, v1 = T5.books(H)
        status = lambda: H.q(H.owner, "snapshot_status", snapshot_id=s["snapshot_id"])["status"]                              # noqa: E731
        act = {"applied": sorted(set(x.split()[1] for x in out.stdout.splitlines() if x.startswith("apply "))), "books unchanged": [before == after, v1 - v0],
               "report unchanged": rep0 == rep(), "saved report": status(),
               "properties": [len(H.q(H.owner, "properties")["items"]), len(H.q(H.owner, "properties")["accounts_without_record"])]}
        p = H.cmd(H.owner, "record_property", account_currency_id=r["account_currency_id"], name="Synthetic house", city="Toronto", country="CA", building="detached",
                  uses=[{"from": "2020-01-01", "use": "home"}])["property_id"]
        act["report with a record but no value"] = rep0 == rep()
        H.cmd(H.owner, "record_property_value", property_id=p, valued_on="2026-02-01", source="appraisal", amount="320000.50")
        row = next(x for x in rep()["rows"] if x["account_currency_id"] == r["account_currency_id"])
        rp = H.q(H.owner, "replay_snapshot", snapshot_id=s["snapshot_id"], recompute=True)
        act.update({"report with a value": [row[k] for k in ("amount", "market_value", "unrealized", "valued_on", "value_source")],
                    "saved report after the value": [status(), rp["recompute_matches"], rp["result"] == s["result"]], "audit_chain": W12B.definer_one(H, "select bnx.audit_verify()")[0]})
        e = {"applied": W12B.committed_after("9094"), "books unchanged": [True, 0], "report unchanged": True, "saved report": "CURRENT", "properties": [0, 1],
             "report with a record but no value": True, "report with a value": ["300000.00", "320000.50", "20000.50", "2026-02-01", "appraisal"],
             "saved report after the value": ["STALE", True, True], "audit_chain": 0}
        d = _differs(e, act)
        if d:
            raise R.Mismatch("; ".join(f"{k}: expected {e[k]} actual {act[k]}" for k in d))
        return {"expected": e, "actual": act, "negative": {}, "db": db, "schema_version": R.schema_version(server, db)}
    finally:
        H.close()


# One rule of 9131 changed at a time (the text replaced occurs exactly once in the function): the timeline must then differ.
VALUE, VALUES, JOURNALS = "bnx.property_value_at(uuid,date,bigint)", "bnx.property_values_at(uuid,date,bigint)", "bnx.property_journals(uuid,bigint)"
ASSIGNED, RENTAL, VIEW = "bnx.property_assigned(bigint)", "bnx.property_rental(uuid,uuid[],date,bigint)", "bnx.property_view(uuid,uuid[],date,bigint)"
MUTANTS = [
    ("the last recorded value counts, not the latest day", VALUE, "order by v.valued_on desc, v.seq desc", "order by v.seq desc"),
    ("of two values of one day the first counts", VALUE, "v.seq desc", "v.seq"),
    ("a payment of principal alone listed without an amount", "bnx.q_property(jsonb,jsonb)", "(l.amts <> '{}' or x.basis = 'ASSIGNED')", "true"),
    ("a sold property keeps its value on the day of the sale", VALUE, "e.sale_date > p_d", "e.sale_date >= p_d"),
    ("a value from after the date of the question", VALUES, "e.valued_on <= p_d", "true"),
    ("a value recorded later changes an earlier version", VALUES, "e.recorded_version <= p_v", "true"),
    ("a withdrawn cost stays", "bnx.property_costs_at(uuid,date,bigint)", "e.recorded_version <= p_v order by e.cost_id, e.seq desc", "e.recorded_version <= p_v and e.event = 'recorded' order by e.cost_id, e.seq desc"),
    ("a released loan stays", "bnx.property_loans_at(bigint)", "where x.event = 'linked'", "where true"),
    ("a correction loses the property", ASSIGNED, "where c.replacement_journal_id is not null", "where false"),
    ("the reversal of a corrected transaction is missing", ASSIGNED, "select c.reversal_journal_id, d.p", "select c.reversal_journal_id, null::uuid"),
    ("a loan payment assigned to none still counts", JOURNALS, "not exists (select 1 from a where a.journal_id = k.journal_id)", "true"),
    ("payments of the loan do not count", JOURNALS, "where k.property_id = p_property and not exists", "where false and not exists"),
    ("another charge inside a payment counts as interest", RENTAL, "or exists (select 1 from bnx.loan_contracts_at(j.loan_id, p_v) c where c.interest_category_id = la.id)", "or true"),
    ("a hidden transaction is counted", RENTAL, "where j.seen and", "where"),
    ("nothing says that something is hidden", VIEW, "part := true; continue;", "continue;"),
    ("a day too few per use", "bnx.property_uses(bnx.property_event,date,date)", "greatest(a, x.f) + 1", "greatest(a, x.f)"),
    ("the rounded shares do not add up", "bnx.property_owners(uuid,jsonb,date,bigint)", "i = n and tot = 100", "false"),
    ("net worth adds the whole value to the cost", "bnx.rpt_mkt(jsonb,uuid[],date,bigint)", "(h.amount - h.book)::text", "h.amount::text"),
]


@R.case("AT-BR-S51", "mutation", "S51_property.json")
def s51_mutation(server, fx, exp):
    """Each rule of the properties, changed alone in a fresh database, makes the timeline differ from the reference."""
    import br_cases_cr10 as CR10
    e, act = expected_play(exp), {}
    for name, fn, old, new in MUTANTS:
        W = PropertyWorld(server, fx)
        try:
            CR10._mutate(W.H, fn, old, new)
            try:
                d = _differs(e, play(W, fx))
                act[name] = f"killed: {len(d)} results differ, e.g. {d[0]}" if d else "SURVIVED"
            except (psycopg.Error, R.Mismatch, KeyError, TypeError) as x:
                act[name] = f"killed: {type(x).__name__}"
        finally:
            W.close()
            with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as cx:
                cx.execute(f'drop database if exists "{W.H.br_db}" with (force)')
    survived = [k for k, v in act.items() if v == "SURVIVED"]
    if survived:
        raise R.Mismatch(f"mutants survived: {survived}; {act}")
    return {"expected": {k: "killed" for k in act}, "actual": act, "negative": act}


@R.case("AT-BR-S51", "pwa")
def property_screens(server, fx, exp):
    """The property screens in Chromium against the real Worker and database, at 360 to 1360 px, in both languages and with 200 % text."""
    names = [f"AT-BR-S51 PWA {n}" for n in ("overview", "property", "rights", "screens", "origin")]
    return W12B.node_case(server, ["property.test.mjs"], W12B.PWA_DIR, "^AT-BR-S51 PWA ", W12B.PWA_NEED, names,
                          "a figure that differs from the query, anything of a property or loan shown to a member without the right, a word of the other "
                          "language, overflow, a control under 44 px, a serious axe finding, and a request to another origin or an AI route all fail")
