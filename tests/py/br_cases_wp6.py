# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP6 cases: tax facts kept apart from the economic ledger (BR-TAX-1..4, BR-INV-2). AT-BR-S27: taxable and
registered accounts of one taxpayer, a reinvested distribution and a return of capital (q_tax_cost_pools), RP-16 tax
income of a calendar year (q_rp16_tax_income, 9072) and a slip that reconciles to ledger income and adds none.
AT-BR-S10: two taxpayers, a joint account allocated for one year and not the next, two currencies, a duplicate and a
missing slip, and an assessment with its reassessment in the tax document index (q_tax_documents, 9073); income by the name on the slip and
the Owner's split instruction (slip_name, 9094). AT-BR-S36: filing
on arrival by the printed name and the tax package of one taxpayer-year (9074). Slips by currency and jurisdiction, tax shares
that change during the year and an AI host's view of a split (slip_scope), reports saved on V2.0-R02 (replay_9089).
Expected values come only from tests/oracle/br_oracle.py."""
from datetime import date, timedelta
from decimal import Decimal

import uuid

import harness as h
import run_br_acceptance as R
import br_cases_s08 as S08
import br_cases_wp12b as W12B
import br_cases_wp2 as W2
import run_s4_core1 as C1
import run_s4_core25 as C25
import run_s4_core3 as C3
import run_s4_core5 as C5

S08_POINT = ("RP-01", "RP-03", "RP-10", "RP-13", "RP-14", "RP-15", "RP-20")            # reports at a date, the others cover a period


def _m(x):
    return None if x is None else f"{Decimal(x):.2f}"


def tax_ai(H, acs, taxpayers, classes=()):
    """An AI connection consented to finance.read, finance.draft and tax.read (9080: tax tools need tax.read and answer for the
    consented taxpayers and document classes only) and its bearer credential."""
    C3.client(H, cid="host-t")
    r, v = C3.consent(H, ["finance.read", "finance.draft", "tax.read"], acs=acs, cid="host-t", taxpayer_ids=sorted(taxpayers),
                      document_classes=sorted(set(classes)))
    return r["connection_id"], {"kind": "bearer", "secret": C3.token(H, r, v, cid="host-t")["access_token"]}


def _setup_tax_world(H, ti):
    """Parties, tax allocations and regimes of the fixture's tax_income block; returns (party, names, acc_id)."""
    party, names = {}, {}
    for n, disp in sorted(ti["parties"].items()):
        party[n] = H.cmd(H.owner, "create_party", kind="person", display_name=disp)["party_id"]
        names[party[n]] = n
    for n, i in ti["instruments"].items():
        names[i] = n
    acc_id = {}
    with H.definer() as cx:
        for n, a in H.acs.items():
            acc_id[n] = str(cx.execute("select account_id from bnx.account_currency where id = %s", (a["account_currency_id"],)).fetchone()[0])
            names[a["account_currency_id"]] = n
            names[acc_id[n]] = n
    for n, alloc in sorted(ti["allocations"].items()):
        H.cmd(H.owner, "record_ownership", account_id=acc_id[n], evidence_kind="document",
              events=[{"party_id": party[p], "kind": "tax_allocation", "event": "set", "share": sh, "effective_from": ti["effective_from"]}
                      for p, sh in sorted(alloc.items())])
    for n, reg in sorted(ti["regimes"].items()):
        H.cmd(H.owner, "record_tax_regime", account_id=acc_id[n], regime=reg, effective_from=ti["effective_from"],
              evidence_kind="document", evidence_ref={"doc": "synthetic-account-agreement"})
    return party, names, acc_id


def _rp16(H, cred, names, year, **q):
    """q_rp16_tax_income in the oracle's shape, with the fixture's names."""
    r = H.q(cred, "rp16_tax_income", tax_year=year, **q)
    out = {"taxable": {f"{names[t['taxpayer_party_id']]}|{names[t['account_currency_id']]}|{t['tax_character']}": _m(t["amount"]) for t in r["taxable"]},
           "totals": {f"{names[t['taxpayer_party_id']]}|{t['tax_character']}": _m(t["amount_reporting"]) for t in r["totals"]},
           "roc": {f"{names[t['taxpayer_party_id']]}|{names[t['account_currency_id']]}": _m(t["amount"]) for t in r["return_of_capital"]},
           "outside": {f"{names[t['account_currency_id']]}|{t['reason']}|{t['tax_character']}": _m(t["amount"]) for t in r["outside"]},
           "review": {f"{names.get(t.get('account_currency_id'), '?')}|{t['reason']}|{t['tax_character']}": _m(t["amount"]) for t in r["review"]},
           "unresolved": {f"{names[t['account_currency_id']]}|{t['reason']}|{t['tax_character']}": _m(t["amount"]) for t in r["unresolved"]},
           "slips": {}}
    for s in r["slips"]:                     # a later slip of the same taxpayer, account and type is numbered (#2, ...)
        k = "|".join([names[s["taxpayer_party_id"]], names[s["account_id"]]] + ([s["slip_type"]] if s.get("slip_type") else []))
        n, key = 1, k
        while key in out["slips"]:
            n += 1
            key = f"{k}#{n}"
        out["slips"][key] = s["status"]
    return {k: dict(sorted(x.items())) for k, x in out.items()}, r


@R.case("AT-BR-S27", "regimes", "S27_tax_income.json")
def s27_regimes(server, fx, exp):
    """Cost 100 in a taxable account, a reinvested eligible distribution of 10 (a new lot) and a return of capital of 4
    give a tax cost base of 106; the distribution is taxable income of 10, the return of capital is not income. A
    distribution of 7 in a TFSA stays in the economic view (F3) and adds nothing to taxable income. A distribution of
    unknown character goes to review; a return of capital above the cost base is flagged ACB_NEGATIVE, never reset. The
    year's T3 slip reconciles (MATCHED) and adds no income; before it the income is MISSING_EVIDENCE. Expected values:
    br_oracle.tax_income()."""
    ti = fx["tax_income"]
    want_all = exp["tax_income"]
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        party, names, acc_id = _setup_tax_world(H, ti)
        bank = H.acs["A"]
        for l in ti["lots"]:
            assert l["cash_account"] == "A"
            ac = H.acs[l["account"]]
            j = W2.post(H, "investment_subscription", l["date"], [
                W2.line(H, ac["ledger_account_id"], "CAD", l["cost"]), W2.line(H, bank["ledger_account_id"], "CAD", -Decimal(l["cost"]))],
                "Synthetic purchase")["journal_id"]
            H.cmd(H.owner, "record_investment_lot", account_currency_id=ac["account_currency_id"], instrument_id=ti["instruments"][l["instrument"]],
                  units=l["units"], cost=l["cost"], acquired_on=l["date"], source_journal_id=j, evidence_ref={"doc": "synthetic-trade-confirmation"})
        for pr in ti["prices"]:
            H.cmd(H.owner, "record_valuation", instrument_id=ti["instruments"][pr["instrument"]], valuation_date=pr["date"], price=pr["price"],
                  currency="CAD", source="Synthetic price feed")
        journals = {}
        for d in ti["distributions"]:
            ac = H.acs[d["account"]]
            if d["kind"] == "return_of_capital":
                assert d["cash_account"] == "A"
                journals[d["name"]] = W2.post(H, "investment_redemption", d["date"], [
                    W2.line(H, bank["ledger_account_id"], "CAD", d["amount"]), W2.line(H, ac["ledger_account_id"], "CAD", -Decimal(d["amount"]))],
                    "Synthetic return of capital")["journal_id"]
            else:
                cat = W2.category(H, "income", f"Distributions {d['account']}", "CAD")
                journals[d["name"]] = W2.post(H, "investment_income", d["date"], [
                    W2.line(H, ac["ledger_account_id"], "CAD", d["amount"]), W2.line(H, cat, "CAD", -Decimal(d["amount"]))],
                    "Synthetic distribution")["journal_id"]
            kw = dict(account_currency_id=ac["account_currency_id"], instrument_id=ti["instruments"][d["instrument"]], kind=d["kind"],
                      tax_character=d["character"], paid_on=d["date"], amount=d["amount"], journal_id=journals[d["name"]],
                      evidence_ref={"doc": "synthetic-distribution-notice"})
            if d.get("units"):
                kw["units"] = d["units"]
            H.cmd(H.owner, "record_distribution", **kw)

        act, want = {}, {}
        y = ti["tax_year"]
        before, _ = _rp16(H, H.owner, names, y, taxpayer_party_id=party["P1"])
        for s in ti["slips"]:
            H.cmd(H.owner, "record_tax_slip", taxpayer_party_id=party["P1"], tax_year=y, slip_type=s["slip_type"], account_id=acc_id[s["account"]],
                  currency="CAD", amounts=s["amounts"], evidence_ref={"doc": "synthetic-slip"})
        after, rep = _rp16(H, H.owner, names, y, taxpayer_party_id=party["P1"])
        for k in ("taxable", "totals", "roc", "outside", "review"):
            act[f"rp16.{k}"] = after[k]; want[f"rp16.{k}"] = want_all[k]
        act["rp16.slips_before"] = before["slips"]; want["rp16.slips_before"] = want_all["slips_before"]
        act["rp16.slips_after"] = after["slips"]; want["rp16.slips_after"] = want_all["slips_after"]
        act["rp16.slip_adds_no_income"] = before["totals"] == after["totals"] and before["taxable"] == after["taxable"]
        want["rp16.slip_adds_no_income"] = True
        act["rp16.warnings"] = sorted(rep["scope_warnings"]); want["rp16.warnings"] = ["REVIEW_REQUIRED"]

        pools = H.q(H.owner, "tax_cost_pools", as_of=fx["as_of"])["pools"]
        act["pools"] = {f"{names[p['taxpayer_party_id']]}|{names[p['instrument_id']]}": {
            "units_held": p.get("units_held"), "adjusted_cost_base": _m(p.get("adjusted_cost_base")),
            "return_of_capital": _m(p.get("return_of_capital")), "status": p["status"]} for p in sorted(pools, key=lambda p: names[p["instrument_id"]])}
        want["pools"] = want_all["pools"]
        # the economic view keeps every distribution, registered or not (F3, by category)
        f3 = H.q(H.owner, "f3_income_expense", date_from=f"{y}-01-01", date_to=f"{y}-12-31")["categories"]
        act["economic"] = {c["category"].split()[-1]: _m(c["amount"]) for c in f3 if c["category"].startswith("Distributions ")}
        want["economic"] = want_all["economic"]

        # an AI host that sees only T: the purchase and the return of capital also touch A, so they are out of its view;
        # the slip on T is PARTIAL_SCOPE (no comparison), never a MISMATCH built on a partial ledger
        _, bearer = tax_ai(H, [H.acs[n]["account_currency_id"] for n in ti["ai_view"]], party.values())
        ai, rai = _rp16(H, bearer, names, y)
        want_ai = exp["tax_income_ai"]
        for k in ("taxable", "totals", "roc", "outside", "review"):
            act[f"ai.{k}"] = ai[k]; want[f"ai.{k}"] = want_ai[k]
        act["ai.slips"] = ai["slips"]; want["ai.slips"] = want_ai["slips_after"]
        act["ai.partial"] = "PARTIAL_SCOPE" in rai["scope_warnings"]; want["ai.partial"] = True

        neg = {}
        T, F = H.acs["T"]["account_currency_id"], ti["instruments"]["F"]
        neg["distribution on a bank account"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_distribution",
            account_currency_id=bank["account_currency_id"], instrument_id=F, kind="cash", tax_character="interest", paid_on="2025-06-30",
            amount="1.00", journal_id=journals["D1"])
        neg["reinvested without units"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_distribution", account_currency_id=T,
            instrument_id=F, kind="reinvested", tax_character="eligible_dividend", paid_on="2025-06-30", amount="1.00", journal_id=journals["D1"])
        neg["income not in the journal"] = C1.expect_err(H.cmd, "INCOME_NOT_EVIDENCED", H.owner, "record_distribution", account_currency_id=T,
            instrument_id=F, kind="cash", tax_character="eligible_dividend", paid_on="2025-06-30", amount="11.00", journal_id=journals["D1"])
        neg["return of capital on an inflow"] = C1.expect_err(H.cmd, "MOVEMENT_NOT_EVIDENCED", H.owner, "record_distribution", account_currency_id=T,
            instrument_id=F, kind="return_of_capital", tax_character="return_of_capital", paid_on="2025-06-30", amount="1.00", journal_id=journals["D1"])
        neg["character and kind disagree"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_distribution", account_currency_id=T,
            instrument_id=F, kind="cash", tax_character="return_of_capital", paid_on="2025-09-30", amount="1.00", journal_id=journals["D2"])
        neg["slip from an AI host"] = C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", bearer, "record_tax_slip", taxpayer_party_id=party["P1"],
            tax_year=y, slip_type="T3", account_id=acc_id["T"], currency="CAD", amounts={"eligible_dividend": "10.00"})
        neg["slip with an unknown character"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_tax_slip", taxpayer_party_id=party["P1"],
            tax_year=y, slip_type="T3", account_id=acc_id["T"], currency="CAD", amounts={"dividends": "10.00"})
        neg["tax year out of range"] = C1.expect_err(H.q, "VALIDATION_FAILED", H.owner, "rp16_tax_income", tax_year=1800)
        keys = sorted(want)
        R.compare(want, act, keys)
        return {"expected": want, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S10", "two_taxpayers", "S10_tax_two_taxpayers.json")
def s10_two_taxpayers(server, fx, exp):
    """Joint deposit J: interest 100 in 2025 goes 70/30 to P1 and P2 by the documented tax allocation; the 2026 interest
    of 100 is unresolved (no allocation recorded for that year), never split. USD account G is held 50/50 beneficially
    but allocated 100/0 for tax by separate evidence: its foreign dividend of USD 20 is P1's, CAD 27.00 on the tax basis.
    One T5 of P2 recorded twice is a DUPLICATE; G has no slip (exactly one MISSING_EVIDENCE); slips add no income. The
    assessment and its reassessment are both kept (revisions 1 and 2) and filing them posts nothing. An AI host that sees
    only G sees G's income, no slip on J and only the documents tied to G. Expected: br_oracle.tax_income(),
    tax_documents()."""
    ti = fx["tax_income"]
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        party, names = {}, {}
        for n, disp in sorted(ti["parties"].items()):
            party[n] = H.cmd(H.owner, "create_party", kind="person", display_name=disp)["party_id"]
            names[party[n]] = n
        acc_id = {}
        with H.definer() as cx:
            for n, a in H.acs.items():
                acc_id[n] = str(cx.execute("select account_id from bnx.account_currency where id = %s", (a["account_currency_id"],)).fetchone()[0])
                names[a["account_currency_id"]] = n
                names[acc_id[n]] = n
        for n, periods in sorted(ti["allocation_periods"].items()):
            for per in periods:
                ev = [{"party_id": party[p], "kind": "tax_allocation", "event": "set", "share": sh, "effective_from": per["from"]}
                      for p, sh in sorted(per["shares"].items())]
                if per["to"]:
                    end = (date.fromisoformat(per["to"]) + timedelta(days=1)).isoformat()
                    ev += [{"party_id": party[p], "kind": "tax_allocation", "event": "ended", "effective_from": end} for p in sorted(per["shares"])]
                H.cmd(H.owner, "record_ownership", account_id=acc_id[n], evidence_kind="document", events=ev)
        for n, sh in sorted(ti["beneficial"].items()):
            H.cmd(H.owner, "record_ownership", account_id=acc_id[n], evidence_kind="document",
                  events=[{"party_id": party[p], "kind": "beneficial_owner", "event": "set", "share": x, "effective_from": ti["effective_from"]}
                          for p, x in sorted(sh.items())])
        for n, reg in sorted(ti["regimes"].items()):
            H.cmd(H.owner, "record_tax_regime", account_id=acc_id[n], regime=reg, effective_from=ti["effective_from"],
                  evidence_kind="document", evidence_ref={"doc": "synthetic-account-agreement"})
        for cur, rates in sorted(ti["tax_rates"].items()):
            for d, r in sorted(rates.items()):
                H.cmd(H.owner, "record_fx_quote", base=cur, quote="CAD", as_of=d, rate=r, quality="TAX", source="Synthetic tax rate table")
        for i in ti["interest"]:
            ac = H.acs[i["account"]]
            cat = W2.category(H, "income", f"Interest {i['account']}", ac["currency"])
            W2.post(H, "interest_income", i["date"], [W2.line(H, ac["ledger_account_id"], ac["currency"], i["amount"]),
                                                      W2.line(H, cat, ac["currency"], -Decimal(i["amount"]))], "Synthetic interest")
        for d in ti["distributions"]:
            ac = H.acs[d["account"]]
            cat = W2.category(H, "income", f"Distributions {d['account']}", ac["currency"])
            j = W2.post(H, "investment_income", d["date"], [W2.line(H, ac["ledger_account_id"], ac["currency"], d["amount"]),
                                                            W2.line(H, cat, ac["currency"], -Decimal(d["amount"]))], "Synthetic dividend")["journal_id"]
            H.cmd(H.owner, "record_distribution", account_currency_id=ac["account_currency_id"], instrument_id=ti["instruments"][d["instrument"]],
                  kind=d["kind"], tax_character=d["character"], paid_on=d["date"], amount=d["amount"], journal_id=j,
                  evidence_ref={"doc": "synthetic-distribution-notice"})

        act, want = {}, {}
        y = ti["tax_year"]
        w, w26 = exp["tax_income"], exp["tax_income_2026"]
        before, _ = _rp16(H, H.owner, names, y)
        for s in ti["slips"]:
            H.cmd(H.owner, "record_tax_slip", taxpayer_party_id=party[s["taxpayer"]], tax_year=s["tax_year"], slip_type=s["slip_type"],
                  account_id=acc_id[s["account"]], currency=s["currency"], amounts=s["amounts"], evidence_ref={"doc": f"synthetic-slip-{s['name']}"})
        after, rep = _rp16(H, H.owner, names, y)
        for k in ("taxable", "totals", "unresolved"):
            act[f"rp16.{k}"] = after[k]; want[f"rp16.{k}"] = w[k]
        act["rp16.slips_before"] = before["slips"]; want["rp16.slips_before"] = w["slips_before"]
        act["rp16.slips_after"] = after["slips"]; want["rp16.slips_after"] = w["slips_after"]
        act["rp16.slip_adds_no_income"] = before["totals"] == after["totals"] and before["taxable"] == after["taxable"]
        want["rp16.slip_adds_no_income"] = True
        act["rp16.counts"] = {st: sum(1 for x in after["slips"].values() if x == st) for st in ("DUPLICATE", "MISSING_EVIDENCE")}
        want["rp16.counts"] = {"DUPLICATE": 1, "MISSING_EVIDENCE": 1}
        act["rp16.warnings"] = sorted(rep["scope_warnings"]); want["rp16.warnings"] = ["SLIP_RECONCILIATION_OPEN"]
        n26, r26 = _rp16(H, H.owner, names, 2026)
        for k in ("taxable", "totals", "unresolved"):
            act[f"rp16_2026.{k}"] = n26[k]; want[f"rp16_2026.{k}"] = w26[k]
        act["rp16_2026.slips"] = n26["slips"]; want["rp16_2026.slips"] = w26["slips_after"]
        act["rp16_2026.warnings"] = sorted(r26["scope_warnings"]); want["rp16_2026.warnings"] = ["ATTRIBUTION_UNRESOLVED"]

        # the tax document index: an assessment and its reassessment both kept; filing posts nothing
        with H.definer() as cx:
            nj0 = cx.execute("select count(*) from bnx.journal_entry").fetchone()[0]
        doc_id, doc_name = {}, {}
        for d in ti["documents"]:
            kw = dict(doc_class=d["doc_class"], taxpayer_party_id=party[d["taxpayer"]], tax_year=d["tax_year"], issued_on=d["issued_on"],
                      evidence_ref={"doc": f"synthetic-{d['name'].lower()}"})
            if d.get("revision_of"):
                kw["revision_of"] = doc_id[d["revision_of"]]
            if d.get("account"):
                kw["account_id"] = acc_id[d["account"]]
            r = H.cmd(H.owner, "file_tax_document", **kw)
            doc_id[d["name"]] = r["tax_document_id"]; doc_name[r["tax_document_id"]] = d["name"]
        with H.definer() as cx:
            nj1 = cx.execute("select count(*) from bnx.journal_entry").fetchone()[0]
        act["documents.posts_nothing"] = nj1 == nj0; want["documents.posts_nothing"] = True

        def _docs(cred, **q):
            r = H.q(cred, "tax_documents", **q)
            return {f"{names[x['taxpayer_party_id']]}|{x['tax_year']}|{x['doc_class']}|{doc_name[x['tax_document_id']]}":
                    {"revision": x["revision"], "state": x["state"]} for x in sorted(r["documents"], key=lambda x: doc_name[x["tax_document_id"]])}, r
        dd, _ = _docs(H.owner)
        act["documents"] = dict(sorted(dd.items())); want["documents"] = exp["tax_documents"]

        # an AI host that sees only G
        _, bearer = tax_ai(H, [H.acs[n]["account_currency_id"] for n in ti["ai_view"]], party.values(),
                           classes=[d["doc_class"] for d in ti["documents"]])
        ai, rai = _rp16(H, bearer, names, y)
        wa = exp["tax_income_ai"]
        for k in ("taxable", "totals", "unresolved"):
            act[f"ai.{k}"] = ai[k]; want[f"ai.{k}"] = wa[k]
        act["ai.slips"] = ai["slips"]; want["ai.slips"] = wa["slips_after"]
        act["ai.partial"] = "PARTIAL_SCOPE" in rai["scope_warnings"]; want["ai.partial"] = True
        da, rda = _docs(bearer)
        act["ai.documents"] = dict(sorted(da.items())); want["ai.documents"] = exp["tax_documents_ai"]
        act["ai.documents_of_P2"] = len(H.q(bearer, "tax_documents", taxpayer_party_id=party["P2"])["documents"])
        want["ai.documents_of_P2"] = 0

        neg = {}
        neg["reassessment of another taxpayer"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "file_tax_document", doc_class="NOR",
            taxpayer_party_id=party["P2"], tax_year=y, revision_of=doc_id["NOA1"], evidence_ref={"doc": "synthetic-x"})
        neg["reassessment of another year"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "file_tax_document", doc_class="NOR",
            taxpayer_party_id=party["P1"], tax_year=2026, revision_of=doc_id["NOA1"], evidence_ref={"doc": "synthetic-x"})
        neg["document without evidence"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "file_tax_document", doc_class="NOA",
            taxpayer_party_id=party["P1"], tax_year=y)
        neg["document class in lower case"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "file_tax_document", doc_class="noa",
            taxpayer_party_id=party["P1"], tax_year=y, evidence_ref={"doc": "synthetic-x"})
        neg["filing from an AI host"] = C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", bearer, "file_tax_document", doc_class="NOA",
            taxpayer_party_id=party["P1"], tax_year=y, evidence_ref={"doc": "synthetic-x"})
        neg["filing by a member"] = C1.expect_err(H.cmd, "FORBIDDEN_ROLE", H.member, "file_tax_document", doc_class="NOA",
            taxpayer_party_id=party["P1"], tax_year=y, evidence_ref={"doc": "synthetic-x"})
        keys = sorted(want)
        R.compare(want, act, keys)
        return {"expected": want, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


def _slip_view(H, cred, names, slip_name, year, **q):
    """q_rp16_tax_income in the shape of br_oracle.slip_names(): slips by their fixture name through every revision."""
    r = H.q(cred, "rp16_tax_income", tax_year=year, **q)
    key = lambda t: f"{names[t['taxpayer_party_id']]}|{names[t['account_currency_id']]}|{t['tax_character']}"  # noqa: E731
    kept = [s for s in r["slips"] if s["status"] != "MISSING_EVIDENCE"]
    out = {"taxable": {key(t): _m(t["amount"]) for t in r["taxable"]}, "basis": {key(t): t["attribution_basis"] for t in r["taxable"]},
           "unresolved": {f"{names[t['account_currency_id']]}|{t['reason']}|{t['tax_character']}": _m(t["amount"]) for t in r["unresolved"]},
           "slips": {slip_name[s["slip_id"]]: s["status"] for s in kept},
           "attribution": {slip_name[s["slip_id"]]: s["attribution_basis"] for s in kept if s["status"] != "DUPLICATE"}}
    out = {k: dict(sorted(x.items())) for k, x in out.items()}
    out["missing"] = sorted(f"{names[s['taxpayer_party_id']]}|{names[s['account_id']]}" for s in r["slips"] if s["status"] == "MISSING_EVIDENCE")
    return out, r


def _persons(H):
    """Every person of the household, the Owner included (create_party made the taxpayers)."""
    with H.definer() as cx:
        return [str(x[0]) for x in cx.execute("select id from bnx.party where kind = 'person' order by id")]


@R.case("AT-BR-S10", "slip_name", "S10_slip_name.json")
def s10_slip_name(server, fx, exp):
    """Owner decision 2026-12-22: the bank's slip says whose income it is; joint ownership and recorded tax shares do not
    split it. J1 (recorded 70/30) with a slip in one name is all that person's; J2 in two names is unresolved until the
    Owner instructs 60/40, stays split when the slip is amended and is unresolved again when the instruction is withdrawn;
    J4 has one slip per person (and their RL3 copies: counted once); J5's two slips do not add up to the ledger until one
    is amended; J6 has no slip and keeps its recorded shares; J7 has neither; J8's slip differs from the ledger and is a
    MISMATCH, the income still its person's. The same reads for one taxpayer and for an AI host consented to P1 only, and
    the refusals. Expected: br_oracle.slip_names()."""
    sn, e = fx["slip_names"], exp["slip_names"]
    y = sn["tax_year"]
    H = W2.world(server, fx)
    try:
        party, names, acc_id = _setup_tax_world(H, sn)
        for i in sn["income"]:
            ac = H.acs[i["account"]]
            cat = W2.category(H, "income", f"Income {i['account']}", ac["currency"])
            j = W2.post(H, "interest_income" if i["character"] == "interest" else "investment_income", i["date"],
                        [W2.line(H, ac["ledger_account_id"], ac["currency"], i["amount"]), W2.line(H, cat, ac["currency"], -Decimal(i["amount"]))],
                        "Synthetic income")["journal_id"]
            if i["character"] != "interest":
                H.cmd(H.owner, "record_distribution", account_currency_id=ac["account_currency_id"], instrument_id=sn["instruments"]["S"],
                      kind="cash", tax_character=i["character"], paid_on=i["date"], amount=i["amount"], journal_id=j,
                      evidence_ref={"doc": "synthetic-distribution-notice"})
        with H.definer() as cx:
            nj0 = cx.execute("select count(*) from bnx.journal_entry").fetchone()[0]

        slip, slip_name, spec, basis = {}, {}, {}, []

        def record(st):
            if st["do"] in ("record", "amend"):
                n = st.get("name") or st["slip"]
                old = spec.get(n, {})
                sp = dict(old, **{k: v for k, v in st.items() if k in ("account", "slip_type", "taxpayer", "amounts")})
                kw = dict(taxpayer_party_id=party[sp["taxpayer"]], tax_year=y, slip_type=sp["slip_type"], account_id=acc_id[sp["account"]],
                          currency="CAD", amounts=sp["amounts"], evidence_ref={"doc": f"synthetic-slip-{n}"})
                if st.get("others"):
                    kw["other_named_party_id"] = party[st["others"][0]]
                if st["do"] == "amend":
                    kw["supersedes_slip_id"] = slip[n]
                spec[n] = sp
                r = H.cmd(H.owner, "record_tax_slip", **kw)
            elif st["do"] == "instruct":
                n, sh = st["slip"], sorted(st["shares"].items())
                kw = dict(first_party_id=party[sh[0][0]], first_share=sh[0][1], reason="Synthetic instruction of the Owner")
                if len(sh) == 2:
                    kw.update(second_party_id=party[sh[1][0]], second_share=sh[1][1])
                r = H.cmd(H.owner, "instruct_tax_slip_split", slip_id=slip[n], **kw)
            else:
                n = st["slip"]
                r = H.cmd(H.owner, "instruct_tax_slip_split", slip_id=slip[n], withdraw=True)
            old_id = slip.get(n)
            slip[n] = r["slip_id"]; slip_name[r["slip_id"]] = n
            basis.append(f"{n}:{r['attribution_basis']}")
            return old_id

        act, want, done, revised, version_at = {}, {}, 0, [], {}
        for cp in sn["checkpoints"]:
            while done < cp["after"]:
                o = record(sn["steps"][done])
                if o:
                    revised.append(o)
                done += 1
            got, rep = _slip_view(H, H.owner, names, slip_name, y, **({"taxpayer_party_id": party[cp["taxpayer"]]} if cp.get("taxpayer") else {}))
            for k in e[cp["name"]]:
                act[f"{cp['name']}.{k}"] = got[k]; want[f"{cp['name']}.{k}"] = e[cp["name"]][k]
            version_at[cp["name"]] = rep["ledger_version"]
        act["result_basis"] = basis[12:]
        want["result_basis"] = ["S2:SPLIT_INSTRUCTION", "S3:SPLIT_INSTRUCTION", "S2:SPLIT_INSTRUCTION", "S1B:SLIP_NAME", "S1:SPLIT_INSTRUCTION",
                                "S2:AWAITING_INSTRUCTION", "S3:SLIP_NAME", "S5B:SLIP_NAME"]
        # an earlier recorded revision still answers as it did (the slips as issued, before any instruction)
        old, _ = _slip_view(H, H.owner, names, slip_name, y, ledger_version=version_at["as_issued"])
        for k in e["as_issued"]:
            act[f"as_of_version.{k}"] = old[k]; want[f"as_of_version.{k}"] = e["as_issued"][k]
        with H.definer() as cx:
            act["posts_nothing"] = cx.execute("select count(*) from bnx.journal_entry").fetchone()[0] - nj0
        want["posts_nothing"] = 0

        # the report catalog answers with the new definition and the same figures
        rp = H.q(H.owner, "report", report_code="RP-16", tax_year=y, taxpayer_party_id=party["P2"])
        act["report.version"] = rp["definition_version"]; want["report.version"] = 3
        act["report.taxable"] = {f"P2|{names[t['account_currency_id']]}|{t['tax_character']}": [_m(t["amount"]), t["attribution_basis"]]
                                 for t in sorted((x for x in rp["rows"] if x["row_kind"] == "income"), key=lambda t: (names[t["account_currency_id"]], t["tax_character"]))}
        f2 = e["final_P2"]
        want["report.taxable"] = {k: [v, f2["basis"][k]] for k, v in sorted(f2["taxable"].items())}

        act["report.unresolved"] = dict(sorted((f"{names[t['account_currency_id']]}|{t['reason']}|{t['tax_character']}", _m(t["amount"]))
                                               for t in rp["extras"]["unresolved"]))
        want["report.unresolved"] = f2["unresolved"]
        act["report.flags"] = "ATTRIBUTION_UNRESOLVED" in rp["completeness"]["flags"]; want["report.flags"] = True

        # an AI host that sees every account but is consented to P1 only: P1's view, and no trace of P2 on a slip
        _, bearer = tax_ai(H, [a["account_currency_id"] for a in H.acs.values()], [party["P1"]])
        ai, rai = _slip_view(H, bearer, names, slip_name, y)
        for k in e["final_P1_ai"]:
            act[f"ai.{k}"] = ai[k]; want[f"ai.{k}"] = e["final_P1_ai"][k]
        act["ai.names_P2"] = party["P2"] in str(rai); want["ai.names_P2"] = False
        act["ai.differences"] = [s["differences"] for s in rai["slips"] if s["differences"]]; want["ai.differences"] = []

        # the names on a filed document are the names of its slip
        jd = C5.discover(H, "synthetic-joint-t5", name="T5 joint.pdf", module="TAX")
        C5.verdict(H, jd, "%064x" % 41, cls="T5", tax={"tax_year": y, "printed_names": [sn["parties"][p] for p in ("P1", "P2")],
                                                      "issuer_name": "Synthetic Bank 6", "amount": "100.00", "currency": "CAD"})
        doc = dict(tax_year=y, slip_type="T5", account_id=acc_id["J6"], currency="CAD", amounts={"interest": "100.00"}, discovery_id=jd)
        base = dict(first_party_id=party["P1"], first_share="60", second_party_id=party["P2"], second_share="40", reason="Synthetic")
        # a document that is not filed to anybody yet, or is held for review, cannot decide whose income it is (R03-08)
        ju = C5.discover(H, "synthetic-unfiled-t5", name="T5 unfiled.pdf", module="TAX")
        jh = C5.discover(H, "synthetic-held-t5", name="T5 held.pdf", module="TAX")
        C5.verdict(H, jh, "%064x" % 42, cls="T5", tax={"tax_year": y, "printed_names": [sn["parties"]["P1"], "Synthetic Unknown Person"],
                                                      "issuer_name": "Synthetic Bank 6", "amount": "100.00", "currency": "CAD"})
        neg = {}

        def refuse(label, code, cred, name, **kw):
            neg[label] = C1.expect_err(H.cmd, code, cred, name, **kw)

        INS, REC = "instruct_tax_slip_split", "record_tax_slip"
        for label, disc in (("a document not filed yet", ju), ("a document held for review", jh)):
            for lab2, kw2 in (("", {}), (", two names", {"other_named_party_id": party["P2"]})):
                refuse(label + lab2, "SLIP_NAMES_DIFFER", H.owner, REC, taxpayer_party_id=party["P1"], **dict(doc, discovery_id=disc), **kw2)
        with H.definer() as cx:
            act["refused_documents_have_no_slip"] = cx.execute("select count(*) from bnx.tax_slip where discovery_id = any(%s::uuid[])", ([ju, jh],)).fetchone()[0]
        want["refused_documents_have_no_slip"] = 0
        refuse("one name of a document filed to two", "SLIP_NAMES_DIFFER", H.owner, REC, taxpayer_party_id=party["P1"], **doc)
        j6 = H.cmd(H.owner, REC, taxpayer_party_id=party["P1"], other_named_party_id=party["P2"], **doc)
        act["document_slip"] = j6["attribution_basis"]; want["document_slip"] = "AWAITING_INSTRUCTION"
        refuse("a second slip of the same document for the other name", "SLIP_NAMES_DIFFER", H.owner, REC, taxpayer_party_id=party["P2"],
               other_named_party_id=party["P1"], **doc)
        refuse("the same person named twice", "VALIDATION_FAILED", H.owner, REC, taxpayer_party_id=party["P1"], other_named_party_id=party["P1"],
               **{k: v for k, v in doc.items() if k != "discovery_id"})
        refuse("an unknown second person", "VALIDATION_FAILED", H.owner, REC, taxpayer_party_id=party["P1"], other_named_party_id=acc_id["J1"],
               **{k: v for k, v in doc.items() if k != "discovery_id"})
        refuse("a slip superseded twice", "VALIDATION_FAILED", H.owner, REC, taxpayer_party_id=party["P1"], tax_year=y, slip_type="T5",
               account_id=acc_id["J2"], currency="CAD", amounts={"interest": "200.00"}, supersedes_slip_id=next(o for o in revised if slip_name[o] == "S2"))
        refuse("instruction from an AI host", "FORBIDDEN_CHANNEL", bearer, INS, slip_id=slip["S2"], **base)
        refuse("instruction by a member", "FORBIDDEN_ROLE", H.member, INS, slip_id=slip["S2"], **base)
        for label, ch in (("shares below 100", {"second_share": "39.99"}), ("shares above 100", {"first_share": "60.01"}),
                          ("a zero share", {"first_share": "100", "second_share": "0"}), ("a negative share", {"first_share": "140", "second_share": "-40"}),
                          ("three decimals", {"first_share": "60.001", "second_share": "39.999"}), ("no share", {"first_share": None}),
                          ("no reason", {"reason": None}), ("the same person twice", {"second_party_id": party["P1"]}),
                          ("an unknown person", {"second_party_id": acc_id["J1"]}), ("a share without its person", {"second_party_id": None}),
                          ("one person below 100", {"second_party_id": None, "second_share": None}), ("withdraw with shares", {"withdraw": True})):
            refuse(label, "VALIDATION_FAILED", H.owner, INS, slip_id=slip["S2"], **{k: v for k, v in dict(base, **ch).items() if v is not None})
        refuse("withdraw without an instruction", "VALIDATION_FAILED", H.owner, INS, slip_id=slip["S2"], withdraw=True)
        refuse("a superseded slip", "VALIDATION_FAILED", H.owner, INS, slip_id=revised[0], **base)
        refuse("a duplicate slip", "VALIDATION_FAILED", H.owner, INS, slip_id=slip["S1B"], **base)
        refuse("an unknown slip", "NOT_FOUND", H.owner, INS, slip_id=acc_id["J1"], **base)
        after, _ = _slip_view(H, H.owner, names, dict(slip_name, **{j6["slip_id"]: "S6"}), y)
        act["j6_waits"] = after["unresolved"].get("J6|SLIP_NAMES_SEVERAL|interest"); want["j6_waits"] = "100.00"
        act["refusals_change_nothing"] = after["taxable"] == {k: v for k, v in e["final"]["taxable"].items() if "|J6|" not in k}
        want["refusals_change_nothing"] = True
        H.cmd(H.owner, "set_cra_features", slips=False)
        refuse("CRA slips switched off", "SCOPE_DISABLED", H.owner, INS, slip_id=slip["S2"], **base)
        R.compare(want, act, sorted(want))
        return {"expected": want, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


def _shows(slips, slip_name):
    return {f"{slip_name[x['slip_id']]}|{d['tax_character']}": sorted(d) for x in slips if x.get("slip_id") for d in x["differences"]}


def _scope_world(H, fx, sp):
    """The household of a slip_scope block: persons, dated tax shares, regimes and income. -> (party, names, acc_id, jid)"""
    party, names, _ = _setup_tax_world(H, dict(sp, allocations={}))
    acc_id = {}
    with H.definer() as cx:
        for n in fx["accounts"]:
            acc_id[n] = str(cx.execute("select account_id from bnx.account_currency where id = %s", (H.acs[n]["account_currency_id"],)).fetchone()[0])
    for n, ps in sorted(sp["tax_shares"].items()):
        ev = []
        for x in ps:
            ev.append({"party_id": party[x["party"]], "kind": "tax_allocation", "event": "set", "share": x["share"], "effective_from": x["from"]})
            if x.get("to"):
                ev.append({"party_id": party[x["party"]], "kind": "tax_allocation", "event": "ended",
                           "effective_from": str(date.fromisoformat(x["to"]) + timedelta(days=1))})
        H.cmd(H.owner, "record_ownership", account_id=acc_id[n], evidence_kind="document", events=ev)
    jid = {}
    for i in sp["income"]:
        k = i["account"] if i["currency"] == fx["accounts"][i["account"]]["currency"] else f"{i['account']}/{i['currency']}"
        cat = W2.category(H, "income", f"Interest {k}", i["currency"])
        j = W2.post(H, "interest_income", i["date"], [W2.line(H, H.acs[k]["ledger_account_id"], i["currency"], i["amount"]),
                                                      W2.line(H, cat, i["currency"], -Decimal(i["amount"]))], "Synthetic interest")["journal_id"]
        jid.setdefault(k, {})[i["date"]] = j
    return party, names, acc_id, jid


def _scope_slip(H, sp, party, acc_id, slip_name, x):
    """Record one slip of the fixture (an amended one when it says so) and the Owner's instruction for it."""
    kw = {"other_named_party_id": party[x["named"][1]]} if len(x["named"]) == 2 else {}
    if x.get("amends"):
        kw["supersedes_slip_id"] = next(i for i, n in slip_name.items() if n == x["amends"])
    r = H.cmd(H.owner, "record_tax_slip", taxpayer_party_id=party[x["named"][0]], tax_year=sp["tax_year"], slip_type=x["slip_type"],
              account_id=acc_id[x["account"]], currency=x.get("currency", "CAD"), jurisdiction=x.get("jurisdiction", "CA"), amounts=x["amounts"],
              evidence_ref={"doc": f"synthetic-slip-{x['name']}"}, **kw, **({"explained": x["explained"]} if x.get("explained") else {}))
    if x.get("split"):
        sh = sorted(x["split"].items())
        two = {"second_party_id": party[sh[1][0]], "second_share": sh[1][1]} if len(sh) == 2 else {}
        r = H.cmd(H.owner, "instruct_tax_slip_split", slip_id=r["slip_id"], first_party_id=party[sh[0][0]], first_share=sh[0][1],
                  reason="Synthetic instruction of the Owner", **two)
    slip_name[r["slip_id"]] = x["name"]


def _scope_read(H, fx, cred, who, y, party, names, acc_id, slip_name):
    """The direct query and the catalog's RP-16 for one taxpayer in the shape of br_oracle.slip_scope(), and both raw replies."""
    q = dict(tax_year=y, taxpayer_party_id=party[who])
    mine = lambda m: {k.split("|", 1)[1]: v for k, v in m.items() if k.startswith(who + "|")}                           # noqa: E731
    d, raw = _slip_view(H, cred, names, slip_name, y, taxpayer_party_id=party[who])
    miss = {x["account_id"] for x in raw["slips"] if x["status"] == "MISSING_EVIDENCE"}
    got = {"query": {"taxable": mine(d["taxable"]), "basis": mine(d["basis"]), "unresolved": d["unresolved"], "slips": d["slips"],
                     "shows": _shows(raw["slips"], slip_name), "missing": sorted(n for n in fx["accounts"] if acc_id[n] in miss)}}
    rp = H.q(cred, "report", report_code="RP-16", **q)
    rows = [x for x in rp["rows"] if x["row_kind"] == "income"]
    srow = [x for x in rp["rows"] if x["row_kind"] == "slip"]
    got["catalog"] = {"taxable": {f"{names[x['account_currency_id']]}|{x['tax_character']}": _m(x["amount"]) for x in rows},
                      "basis": {f"{names[x['account_currency_id']]}|{x['tax_character']}": x["attribution_basis"] for x in rows},
                      "unresolved": {f"{names[x['account_currency_id']]}|{x['reason']}|{x['tax_character']}": _m(x["amount"]) for x in rp["extras"]["unresolved"]},
                      "slips": {slip_name[x["slip_id"]]: x["status"] for x in srow if x.get("slip_id")}, "shows": _shows(srow, slip_name),
                      "missing": sorted(n for n in fx["accounts"] if acc_id[n] in {x["account_id"] for x in srow if x["status"] == "MISSING_EVIDENCE"}),
                      "covers": sorted(names[x] for x in rp["scope_account_currency_ids"])}
    return {a: {k: dict(sorted(v.items())) if isinstance(v, dict) else v for k, v in b.items()} for a, b in got.items()}, raw, rp


@R.case("AT-BR-S10", "slip_scope", "S10_slip_scope.json")
def s10_slip_scope(server, fx, exp):
    """Independent reviews of PR #105 (R03-04, R03-05, R03-07, R03-N02, R03-N04). M is one account in CAD and USD: a CAD slip of
    P1 and USD slips of P1 and P2 are three slips, not duplicates; J has a federal and a provincial copy of each person's slip:
    each reconciles and the income counts once; C has a real copy. O has two forms of P1 for different amounts that may show
    separate income (25, 35 and P2's 40 are the ledger's 100): not decided and not called a mismatch, until, as on R, the
    Owner instructs the shares; X's forms do not reach the ledger whatever they show: a mismatch. T's tax share passes from P1
    to P2 in July, E's ends in June and N never had one: the report catalog gives each person the same figures as the direct
    query, what nobody is recorded for is listed for both, the completeness covers the accounts read, and every row opens its
    journal. RP-17 shows the slip document of an account without a recorded share. An AI host consented to P1 reads P1's
    income, V's half included, the slips that name P1 without a comparison, and one neutral line for the rest. Expected:
    br_oracle.slip_scope()."""
    sp, e = fx["slip_scope"], exp["slip_scope"]
    y = sp["tax_year"]
    H = W2.world(server, fx)
    try:
        party, names, acc_id, jid = _scope_world(H, fx, sp)
        slip_name = {}
        for x in sp["slips"]:
            _scope_slip(H, sp, party, acc_id, slip_name, x)
        doc = {}
        for d in sp["documents"]:
            doc[H.cmd(H.owner, "file_tax_document", doc_class=d["doc_class"], taxpayer_party_id=party[d["taxpayer"]], tax_year=y, account_id=acc_id[d["account"]],
                      evidence_ref={"doc": f"synthetic-{d['name']}"})["tax_document_id"]] = d["name"]
        _, bearer = tax_ai(H, [a["account_currency_id"] for a in H.acs.values()], [party[sp["ai_viewer"]]], classes=["T5"])

        act, want = {}, {}
        for reader in ("P1", "P2", "ai"):
            who = sp["ai_viewer"] if reader == "ai" else reader
            cred, w, q = (bearer if reader == "ai" else H.owner), e[reader], dict(tax_year=y, taxpayer_party_id=party[who])
            # the same figures from the report catalog, whatever the recorded tax shares are on 31 December
            got, raw, rp = _scope_read(H, fx, cred, who, y, party, names, acc_id, slip_name)
            for part, m in got.items():
                for k, v in m.items():
                    act[f"{reader}.{part}.{k}"], want[f"{reader}.{part}.{k}"] = v, w[k]
            rows = [x for x in rp["rows"] if x["row_kind"] == "income"]
            opened = {f"{names[x['account_currency_id']]}|{x['tax_character']}":
                      sorted(z["journal_id"] for z in H.q(cred, "report_drill", drill=x["drill"], date_to=f"{y}-12-31", taxpayer_party_id=party[who])["journals"]) for x in rows}
            # an AI host opens the account's income of the year: which journals are its taxpayer's would tell how it was attributed
            shown = {k: sorted(j for dt, j in jid[k.split("|")[0]].items() if b != "RECORDED_SHARE" or any(
                         p["party"] == who and p["from"] <= dt <= p.get("to", "9999") for p in sp["tax_shares"].get(k.split("|")[0], [])))
                     for k, b in w["basis"].items()}
            act[f"{reader}.catalog.opens"] = dict(sorted(opened.items())); want[f"{reader}.catalog.opens"] = dict(sorted(shown.items()))
            r7 = H.q(cred, "report", report_code="RP-17", **q)
            drow = [x for x in r7["rows"] if x["row_kind"] == "document"]
            act[f"{reader}.summary.documents"] = sorted(doc[x["tax_document_id"]] for x in drow); want[f"{reader}.summary.documents"] = w["documents"]
            act[f"{reader}.summary.opens"] = sorted(doc[z["tax_document_id"]] for x in drow for z in H.q(cred, "report_drill", drill=x["drill"],
                                                    date_to=f"{y}-12-31", taxpayer_party_id=party[who])["documents"]); want[f"{reader}.summary.opens"] = w["documents"]
            act[f"{reader}.summary.missing"] = sorted(x["account"].replace("Synthetic ", "") for x in r7["rows"] if x.get("basis") == "LEDGER_INCOME")
            want[f"{reader}.summary.missing"] = w["summary_missing"]
            if reader == "ai":
                other = next(p for p in party if p != who)
                act["ai.names_the_other_person"] = [party[other] in str(x) for x in (raw, rp, r7)]; want["ai.names_the_other_person"] = [False] * 3
                act["ai.slip_amounts_of_W"] = ["190." in str(x) for x in (raw["slips"], [x for x in rp["rows"] if x["row_kind"] == "slip"])]   # "190." never matches a record id
                want["ai.slip_amounts_of_W"] = [False] * 2
        neg = {"AI connection asks for the person not consented": C1.expect_err(H.q, "", bearer, "rp16_tax_income", tax_year=y, taxpayer_party_id=party["P2"])}
        R.compare(want, act, sorted(want))
        return {"expected": want, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


def _no_version(x):
    """A reply without the ledger version, which moves with every record of the household."""
    if isinstance(x, dict):
        return {k: _no_version(v) for k, v in x.items() if k not in ("ledger_version", "current_ledger_version")}
    return [_no_version(v) for v in x] if isinstance(x, list) else x


@R.case("AT-BR-S10", "slip_consent", "S10_slip_consent.json")
def s10_slip_consent(server, fx, exp):
    """Closure review of PR #105 (R03-N01, R03-N02; BR-MEM-4). An AI host is consented to P1 only. Slips that name P2 alone
    are recorded or amended one by one, none of which changes P1's income: another character or class than P1's slip,
    amounts that still do not add up, income nobody was recorded for, income of P2, a split that gives P1 what the recorded
    share gave, another currency, another jurisdiction, a slip beside one in both names, a split over other dates and a split of
    an account without income. After each, every reply the AI host can read (the tax income query with and without the taxpayer,
    RP-16, RP-17, the status and list of saved reports) is the same as before, ledger version aside, and is what the oracle derives
    from P1's own records. An older report definition is refused outside a replay, for the app too. An AI host replays a tax report
    only when its own connection saved it; a report the app saved for P2 or P1 is not there for it. A tax report it saved a moment
    ago is marked after any later record, a slip or not, in the same way (R03-N05, BR-RPT-4). With every
    person of the household consented the comparison is complete; when another person joins the household it is withheld again."""
    sc, e = fx["slip_consent"], exp["slip_consent"]
    y = sc["tax_year"]
    H = W2.world(server, fx)
    try:
        party, names, acc_id, _ = _scope_world(H, fx, sc)
        slip_name = {}
        for x in sc["slips"]:
            _scope_slip(H, sc, party, acc_id, slip_name, x)
        who, acs = sc["ai_viewer"], [a["account_currency_id"] for a in H.acs.values()]
        C3.client(H, cid="host-r")

        def host(persons):
            r, v = C3.consent(H, ["finance.read", "tax.read", "reports.read"], acs=acs, cid="host-r", taxpayer_ids=persons,
                              document_classes=["T5"])
            return {"kind": "bearer", "secret": C3.token(H, r, v, cid="host-r")["access_token"]}

        ai, every = host([party[who]]), host(_persons(H))
        prm = {"tax_year": y, "taxpayer_party_id": party[who]}
        spend = {"date_from": f"{y}-01-01", "date_to": f"{y}-12-31"}
        saved = {(o, c, p): H.cmd(cred, "create_report_snapshot", report_code=c, params=spend if p == "-" else dict(prm, taxpayer_party_id=party[p]))["snapshot_id"]
                 for o, cred in (("ai", ai), ("app", H.owner)) for c, ps in (("RP-05", "-"), ("RP-16", who), ("RP-17", who), ("RP-16", "P2"))
                 for p in [ps] if o == "app" or p != "P2"}

        def everything():
            t = {"query": H.q(ai, "rp16_tax_income", **prm), "query_all": H.q(ai, "rp16_tax_income", tax_year=y),
                 "RP-16": H.q(ai, "report", report_code="RP-16", **prm), "RP-17": H.q(ai, "report", report_code="RP-17", **prm),
                 "RP-18": H.q(ai, "report", report_code="RP-18", **spend), "list": H.q(ai, "snapshot_list")}
            t.update({f"status {o} {c}": H.q(ai, "snapshot_status", snapshot_id=i) for (o, c, _), i in saved.items() if o == "ai" or c == "RP-05"})
            return {k: _no_version(v) for k, v in t.items()}

        act, want, n = {}, {}, 0
        for st in [{"name": "start", "slip": None}] + sc["steps"]:
            n += 1                                                         # the ledger version moves before every reading
            H.cmd(H.owner, "record_party_alias", party_id=party["P2"], alias=f"Synthetic Alias {n}")
            before = everything()
            if st["slip"]:
                _scope_slip(H, sc, party, acc_id, slip_name, st["slip"])
            after = everything()
            act[f"{st['name']}.same"], want[f"{st['name']}.same"] = [k for k in before if before[k] != after[k]], [] if e[st["name"]]["same"] else ["?"]
            got, raw, rp = _scope_read(H, fx, ai, who, y, party, names, acc_id, slip_name)
            for part, m in got.items():
                for k, v in m.items():
                    act[f"{st['name']}.{part}.{k}"], want[f"{st['name']}.{part}.{k}"] = v, e[st["name"]]["view"][k]
            act[f"{st['name']}.names_the_other_person"], want[f"{st['name']}.names_the_other_person"] = party["P2"] in str(after), False

        st = lambda cred, k: H.q(cred, "snapshot_status", snapshot_id=saved[k])                                        # noqa: E731
        act["status.other_reports"] = [st(ai, ("ai", "RP-05", "-"))["reasons"], st(ai, ("app", "RP-05", "-"))["reasons"]]; want["status.other_reports"] = [[], []]
        # over-marked: any later record may be tax evidence the host may not be told about
        act["status.tax_reports"] = ["COVERAGE_CHANGED" in st(ai, ("ai", c, who))["reasons"] for c in ("RP-16", "RP-17")]; want["status.tax_reports"] = [True, True]
        act["status.owner"] = ["COVERAGE_CHANGED" in st(H.owner, ("app", "RP-16", p))["reasons"] for p in ("P1", "P2")]; want["status.owner"] = [True, True]
        rp = H.q(ai, "replay_snapshot", snapshot_id=saved[("ai", "RP-16", who)], recompute=True)
        act["replay.own"] = [rp["projection_digest_verified"], rp["recompute_matches"]]; want["replay.own"] = [True, True]
        listed = {x["snapshot_id"] for x in H.q(ai, "snapshot_list")["snapshots"]}
        act["list"] = sorted(" ".join(k) for k, i in saved.items() if i in listed); want["list"] = ["ai RP-05 -", "ai RP-16 P1", "ai RP-17 P1", "app RP-05 -"]
        full = H.q(every, "rp16_tax_income", **prm)
        act["every.compared"] = dict(sorted((slip_name[s["slip_id"]], s["status"]) for s in full["slips"] if s.get("slip_id")))
        want["every.compared"] = dict(sorted(e["compared"].items()))
        act["every.one_taxpayer"] = sorted({names[t["taxpayer_party_id"]] for t in full["taxable"]}); want["every.one_taxpayer"] = [who]
        act["every.compares"] = {"MATCHED", "MISMATCH"} <= set(act["every.compared"].values()); want["every.compares"] = True
        act["every.like_the_app"] = {(s["slip_id"], s["status"], str(s["differences"])) for s in full["slips"] if s.get("slip_id")} == {
            (s["slip_id"], s["status"], str(s["differences"])) for s in H.q(H.owner, "rp16_tax_income", **prm)["slips"] if s.get("slip_id")}
        want["every.like_the_app"] = True

        # R03-N05: from a report saved a moment ago, that is from CURRENT. A slip in P2's name on an account of P2 alone and an ordinary
        # record that is no slip, at the same number of ledger versions, leave the AI host with the same replies: its saved tax reports
        # are marked (over-marking, BR-RPT-4), its other report is not, nothing else changes, and no reply says which record it was
        z1 = next(x["slip"] for x in sc["steps"] if x["slip"]["account"] == "Z")
        other = {"slip_type": "T3", "account": "Z", "named": ["P2"]}
        advances = {"a new slip": dict(other, name="Z2", amounts={"interest": "3.00"}),
                    "an amended slip": dict(other, name="Z3", amounts={"interest": "4.00"}, amends="Z2"),
                    "a slip and its split": dict(other, name="Z4", amounts={"interest": "2.00"}, jurisdiction="CA-QC", split=z1["split"])}

        def from_current(slip, records):
            nonlocal n
            new = {c: H.cmd(ai, "create_report_snapshot", report_code=c, params=spend if c == "RP-05" else prm)["snapshot_id"] for c in ("RP-05", "RP-16", "RP-17")}

            def read():
                rp18, lst, live = H.q(ai, "report", report_code="RP-18", **spend), H.q(ai, "snapshot_list"), everything()
                pick = lambda rows: {c: _no_version(next(x for x in rows if x.get("snapshot_id") == i)) for c, i in new.items()}     # noqa: E731
                return {"status": {c: H.q(ai, "snapshot_status", snapshot_id=i) for c, i in new.items()}, "list": pick(lst["snapshots"]),
                        "RP-18": pick(rp18["rows"]), "counts": {k: rp18["totals"][k] for k in ("saved_reports_current", "saved_reports_stale")},
                        "live": {k: live[k] for k in ("query", "query_all", "RP-16", "RP-17", "status ai RP-05", "status app RP-05")}}

            before = read()
            if slip:
                _scope_slip(H, sc, party, acc_id, slip_name, slip)
            for _ in range(records):
                n += 1
                H.cmd(H.owner, "record_party_alias", party_id=party["P2"], alias=f"Synthetic Alias {n}")
            after = read()
            version = lambda t: t["status"]["RP-16"]["current_ledger_version"]                                         # noqa: E731
            show = lambda t: {"status": {c: [x["status"], x["reasons"]] for c, x in t["status"].items()},               # noqa: E731
                              "list": {c: x["status"] for c, x in t["list"].items()}, "RP-18": {c: x["status"] for c, x in t["RP-18"].items()}}
            rest = lambda t: str([{c: {k: v for k, v in x.items() if k not in ("status", "reasons")} for c, x in _no_version(t[p]).items()}   # noqa: E731
                                  for p in ("status", "list", "RP-18")])
            return version(after) - version(before), {"before": show(before), "after": show(after), "live_same": before["live"] == after["live"],
                "rest_same": rest(before) == rest(after), "counted": {k: after["counts"][k] - before["counts"][k] for k in before["counts"]}}

        kept, marked = ["CURRENT", []], ["STALE", ["COVERAGE_CHANGED"]]
        shown = lambda x: {"status": {"RP-05": kept, "RP-16": x, "RP-17": x}, **{k: {"RP-05": "CURRENT", "RP-16": x[0], "RP-17": x[0]} for k in ("list", "RP-18")}}  # noqa: E731
        for label, slip in advances.items():
            delta, act[f"from_current.{label}"] = from_current(slip, 0)
            same, act[f"from_current.{label}, an ordinary record instead"] = from_current(None, delta)
            for k in (label, f"{label}, an ordinary record instead"):
                want[f"from_current.{k}"] = {"before": shown(kept), "after": shown(marked), "live_same": True, "rest_same": True,
                                             "counted": {"saved_reports_current": -2, "saved_reports_stale": 2}}
            act[f"from_current.{label}.versions"], want[f"from_current.{label}.versions"] = [delta > 0, same], [True, delta]

        R.compare(want, act, sorted(want))

        neg = {}
        for label, cred in (("AI host", ai), ("AI host with every person", every), ("app", H.owner)):
            for c, v in (("RP-16", 2), ("RP-17", 1)):
                neg[f"{label}: {c} by definition {v}"] = C1.expect_err(H.q, "VALIDATION_FAILED", cred, "report", report_code=c, definition_version=v, **prm)
        for k in (("app", "RP-16", "P1"), ("app", "RP-16", "P2"), ("app", "RP-17", "P1")):
            for t in ("replay_snapshot", "snapshot_status", "snapshot_artifact"):
                neg[f"AI host: {t} of {' '.join(k)}"] = C1.expect_err(H.q, "NOT_AVAILABLE", ai, t, snapshot_id=saved[k])
        org = H.cmd(H.owner, "create_party", kind="organization", display_name="Synthetic Company")["party_id"]
        neg["a slip in an organization's name"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_tax_slip", taxpayer_party_id=org, tax_year=y,
                                                                slip_type="T5", account_id=acc_id["A"], currency="CAD", amounts={"interest": "1.00"})
        H.cmd(H.owner, "create_party", kind="person", display_name="Synthetic Taxpayer Three")
        act["every.after_a_new_person"] = sorted({s["status"] for s in H.q(every, "rp16_tax_income", **prm)["slips"] if s.get("slip_id")})
        want["every.after_a_new_person"] = ["PARTIAL_SCOPE"]
        R.compare(want, act, sorted(want))
        return {"expected": want, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S10", "replay_9089", "S10_slip_scope.json")
def s10_replay_9089(server, fx, exp):
    """Reports saved on the released V2.0-R02 (schema 9089) and recomputed after the upgrade (review finding R03-06). The
    household has an account recorded 70/30 whose slip names one person, and an account recorded for P1 whose slip names P2:
    the new rules give other figures, so a saved version-2 tax income report or version-1 tax summary recomputes to its own
    bytes only when the rules of its version still run. All 19 reports are saved, the tax reports for both persons; every
    one shows its stored bytes, recomputes to them and, where the definition changed, says so. RP-18 lists the saved reports
    themselves with today's status, so only its stored bytes are compared. A new report follows the slip. An AI host consented to
    P1 only does not replay the tax reports its own connection saved under the old rules (R03-N01): those rules gave more than its consent
    covers today; its other reports stay, and a host consented to every person replays all of them."""
    y, db = fx["slip_scope"]["tax_year"], "bnx_br_s10up_" + uuid.uuid4().hex[:8]
    H = W12B.household_on(server, db, W12B.chain_upto("9089"))
    try:
        H.br_db = db
        inst = H.inst("Synthetic Bank 1")
        party = {n: H.cmd(H.owner, "create_party", kind="person", display_name=d)["party_id"] for n, d in fx["slip_scope"]["parties"].items()}
        cat = H.cmd(H.owner, "create_category", kind="income", currency="CAD", name_en="Interest")["ledger_account_id"]
        for n, shares, named, amount in (("A", {"P1": "70", "P2": "30"}, "P1", "100.00"), ("B", {"P1": "100"}, "P2", "40.00"), ("C", {"P1": "100"}, None, "7.00")):
            ac = H.cmd(H.owner, "create_account", kind="bank_deposit", **inst, label=f"Synthetic {n}", currencies=["CAD"])["account_currencies"][0]
            with H.definer() as cx:
                acc = str(cx.execute("select account_id from bnx.account_currency where id = %s", (ac["account_currency_id"],)).fetchone()[0])
            H.cmd(H.owner, "set_opening", account_currency_id=ac["account_currency_id"], anchor_date=f"{y - 1}-12-31", amount="1000.00")
            H.cmd(H.owner, "record_ownership", account_id=acc, evidence_kind="document",
                  events=[{"party_id": party[p], "kind": k, "event": "set", "share": s, "effective_from": f"{y}-01-01"}
                          for p, s in shares.items() for k in ("legal_owner", "tax_allocation")])
            H.cmd(H.owner, "record_tax_regime", account_id=acc, regime="taxable", effective_from=f"{y}-01-01", evidence_kind="document",
                  evidence_ref={"doc": "synthetic-account-agreement"})
            H.cmd(H.owner, "post_transaction", economic_type="interest_income", transaction_date=f"{y}-12-31", description="Synthetic interest",
                  lines=[W2.line(H, ac["ledger_account_id"], "CAD", amount), W2.line(H, cat, "CAD", -Decimal(amount))])
            if named:
                H.cmd(H.owner, "record_tax_slip", taxpayer_party_id=party[named], tax_year=y, slip_type="T5", account_id=acc, currency="CAD",
                      amounts={"interest": amount}, evidence_ref={"doc": f"synthetic-slip-{n}"})
        C3.client(H, cid="host-r")
        with H.definer() as cx:
            acs = [str(x[0]) for x in cx.execute("select id from bnx.account_currency")]
        host = {}
        for label, persons in (("one", [party["P1"]]), ("every", _persons(H))):
            r, ver = C3.consent(H, ["finance.read", "tax.read", "reports.read"], acs=acs, cid="host-r", taxpayer_ids=persons,
                                document_classes=["T5"])
            host[label] = {"kind": "bearer", "secret": C3.token(H, r, ver, cid="host-r")["access_token"]}
        kept = {(k, c): H.cmd(cred, "create_report_snapshot", report_code=c, params={"tax_year": y, "taxpayer_party_id": party["P1"]} if c != "RP-05"
                              else {"date_from": f"{y}-01-01", "date_to": f"{y}-12-31"})["snapshot_id"] for k, cred in host.items() for c in ("RP-05", "RP-16", "RP-17")}
        saved = {}
        for code in S08.REPORTS19:
            for p in (("P1", "P2") if code in ("RP-16", "RP-17") else ("-",)):
                prm = {"tax_year": y, "taxpayer_party_id": party[p]} if p != "-" else \
                    {"date_from": f"{y}-01-01", "date_to": f"{y}-12-31"} if code not in S08_POINT else {"as_of": f"{y}-12-31"}
                saved[f"{code}|{p}"] = H.cmd(H.owner, "create_report_snapshot", report_code=code, params=prm)
        h.migrate(server, db)
        H.owner = H.login("g-owner")
        act, want = {}, {}
        for k, s in sorted(saved.items()):
            rp = H.q(H.owner, "replay_snapshot", snapshot_id=s["snapshot_id"], recompute=True)
            why = H.q(H.owner, "snapshot_status", snapshot_id=s["snapshot_id"]).get("reasons") or []
            act[k] = [rp["result"] == s["result"], rp["projection_digest_verified"], rp["recompute_matches"] or k == "RP-18|-", "DEFINITION_CHANGED" in why]
            want[k] = [True, True, True, k[:5] in ("RP-16", "RP-17")]
        inc = lambda r: dict(sorted((x["account_label"].replace("Synthetic ", ""), _m(x["amount"])) for x in r["rows"] if x["row_kind"] == "income"))  # noqa: E731
        for p, old, new in (("P1", {"A": "70.00", "B": "40.00", "C": "7.00"}, {"A": "100.00", "C": "7.00"}), ("P2", {"A": "30.00"}, {"B": "40.00"})):
            act[f"saved.{p}"], want[f"saved.{p}"] = inc(saved[f"RP-16|{p}"]["result"]), old
            act[f"now.{p}"], want[f"now.{p}"] = inc(H.q(H.owner, "report", report_code="RP-16", tax_year=y, taxpayer_party_id=party[p])), new
        neg = {}
        for (k, c), i in sorted(kept.items()):
            if k == "one" and c != "RP-05":
                neg[f"AI host of P1: {c} saved under the old rules"] = C1.expect_err(H.q, "NOT_AVAILABLE", host[k], "replay_snapshot", snapshot_id=i)
            else:
                rp = H.q(host[k], "replay_snapshot", snapshot_id=i, recompute=True)
                act[f"host.{k}.{c}"], want[f"host.{k}.{c}"] = [rp["projection_digest_verified"], rp["recompute_matches"]], [True, True]
        for p in ("P1", "P2"):
            neg[f"AI host of P1: RP-16 of {p} saved by the app"] = C1.expect_err(H.q, "NOT_AVAILABLE", host["one"], "replay_snapshot",
                                                                                snapshot_id=saved[f"RP-16|{p}"]["snapshot_id"])
        R.compare(want, act, sorted(want))
        return {"expected": want, "actual": act, "negative": neg, "db": db, "schema_version": R.schema_version(server, db)}
    finally:
        H.close()


@R.case("AT-BR-S36", "filing_and_package", "S36_tax_filing.json")
def s36_tax_filing(server, fx, exp):
    """Slips and receipts of two taxpayers over two tax years arrive in shuffled order through the document pipeline; the
    Executor's extraction (tax year, printed names, issuer, amount) rides on the DOC_PROCESS verdict and each document is
    filed on arrival to the person whose name or recorded alias is printed on it. The receipt printed with an unrecorded
    name is held for review and filed nowhere. The package of P1 2025 lists exactly its five originals with their
    SHA-256 and the one slip received in 2024 and not in 2025; re-creating it, also after a filing of the other taxpayer,
    gives the same package. Nothing is posted or sent. Expected: br_oracle.tax_filing()."""
    tf, e = fx["tax_filing"], exp["tax_filing"]
    pk = tf["package"]
    H = W2.world(server, fx)
    try:
        party, names = {}, {}
        for n, x in sorted(tf["parties"].items()):
            party[n] = H.cmd(H.owner, "create_party", kind="person", display_name=x["display_name"])["party_id"]
            names[party[n]] = n
            for al in x.get("aliases", []):
                H.cmd(H.owner, "record_party_alias", party_id=party[n], alias=al)
        with H.definer() as cx:
            nj0 = cx.execute("select count(*) from bnx.journal_entry").fetchone()[0]
            no0 = cx.execute("select count(*) from bnx.outbox").fetchone()[0]
        by = {d["name"]: d for d in tf["documents"]}

        def extraction(d):
            return {"tax_year": d["tax_year"], "printed_names": d["printed_names"], "issuer_name": tf["issuers"][d["issuer"]],
                    "amount": d["amount"], "currency": d["currency"], "jurisdiction": "CA"}

        disc, status = {}, {}
        for i, n in enumerate(tf["arrival_order"]):          # shuffled arrival (fixture order), one discovery and verdict each
            d = by[n]
            disc[n] = C5.discover(H, f"synthetic-tax-{i:02d}", name=d["file"], module="TAX")
            r = C5.verdict(H, disc[n], d["sha256"], cls=d["doc_class"], tax=extraction(d))
            status[n] = r.get("tax_filing", {}).get("state")
        dname = {v: k for k, v in disc.items()}

        def current():
            out = {}
            for x in H.q(H.owner, "tax_documents")["documents"]:
                out.setdefault(x.get("discovery_id"), []).append(x)
            return out

        docs = current()
        act, want = {}, {}
        act["filed"] = dict(sorted((f"{dname[did]}|{names[x['taxpayer_party_id']]}", f"{names[x['taxpayer_party_id']]}|{x['tax_year']}|{x['doc_class']}")
                                   for did, xs in docs.items() if did in dname for x in xs if x["state"] == "FILED"))
        act["held"] = sorted(dname[did] for did, xs in docs.items() if did in dname for x in xs if x["state"] == "HELD_FOR_REVIEW")
        act["held_reasons"] = dict(sorted((dname[did], x.get("hold_reason")) for did, xs in docs.items() if did in dname
                                          for x in xs if x["state"] == "HELD_FOR_REVIEW"))
        act["arrival_states"] = sorted(set(status.values()))
        want.update(filed=e["filed"], held=e["held"], held_reasons=e["held_reasons"], arrival_states=["FILED", "HELD_FOR_REVIEW"])
        act["held_without_taxpayer"] = [x.get("taxpayer_party_id") for n in e["held"] for x in docs[disc[n]]]
        want["held_without_taxpayer"] = [None] * len(e["held"])

        def package():
            c = H.cmd(H.owner, "create_tax_package", taxpayer_party_id=party[pk["taxpayer"]], tax_year=pk["tax_year"], jurisdiction=pk["jurisdiction"])
            return c, H.q(H.owner, "tax_package", package_id=c["package_id"])

        c1, p1 = package()
        ep = e["package"]
        for k in ("index_csv", "missing_csv", "index_sha256", "missing_sha256", "package_sha256"):
            act[f"package.{k}"] = p1[k]; want[f"package.{k}"] = ep[k]
        act["package.documents"] = c1["documents"]; want["package.documents"] = ep["documents"]
        act["package.missing_rows"] = c1["missing"]; want["package.missing_rows"] = ep["missing_rows"]
        act["package.files"] = sorted(f["sha256"] for f in p1["files"]); want["package.files"] = ep["files"]
        mine = {by[n]["sha256"] for n in by if by[n]["tax_year"] == pk["tax_year"]
                and n not in e["held"] and f"{n}|{pk['taxpayer']}" in e["filed"]}
        act["package.other_taxpayer_or_year_files"] = sum(f["sha256"] not in mine for f in p1["files"])
        want["package.other_taxpayer_or_year_files"] = 0
        act["package.files_from_pipeline"] = sorted({f["discovery_id"] for f in p1["files"]} - set(disc.values()))
        want["package.files_from_pipeline"] = []
        act["package.created_fresh"] = c1["reused"]; want["package.created_fresh"] = False

        c2, p2 = package()                                   # unchanged inputs
        act["recreate.reused"] = [c2["reused"], c2["package_id"] == c1["package_id"]]; want["recreate.reused"] = [True, True]
        act["recreate.identical"] = all(p2[k] == p1[k] for k in ("index_csv", "missing_csv", "index_sha256", "missing_sha256", "package_sha256", "files"))
        want["recreate.identical"] = True

        # a filing of the other taxpayer, and the Owner resolving the held receipt to them, leave P1's package unchanged
        other = sorted(p for p in tf["parties"] if p != pk["taxpayer"])[0]
        H.cmd(H.owner, "file_tax_document", doc_class="DONATION_RECEIPT", taxpayer_party_id=party[other], tax_year=pk["tax_year"],
              evidence_ref={"doc": "synthetic-later-receipt"}, issuer_name="Synthetic Charity, Inc.", amount="10.00", currency="CAD")
        held_doc = docs[disc[e["held"][0]]][0]
        rr = H.cmd(H.owner, "file_tax_document", discovery_id=disc[e["held"][0]], doc_class=held_doc["doc_class"],
                   taxpayer_party_id=party[other], tax_year=pk["tax_year"], supersedes_id=held_doc["tax_document_id"])
        after = current()
        act["held.resolved_by_owner"] = [rr["state"], [names[x["taxpayer_party_id"]] for x in after[disc[e["held"][0]]]]]
        want["held.resolved_by_owner"] = ["FILED", [other]]
        c3, p3 = package()
        act["recreate.after_other_taxpayer"] = [c3["reused"], p3["package_sha256"] == p1["package_sha256"]]
        want["recreate.after_other_taxpayer"] = [True, True]

        # a re-scan files nothing again (the verdict is refused or reports ALREADY_FILED)
        n0 = sum(len(v) for v in after.values())
        n_first = tf["arrival_order"][0]
        try:
            r = C5.verdict(H, disc[n_first], by[n_first]["sha256"], cls=by[n_first]["doc_class"], tax=extraction(by[n_first]))
            rescan = r.get("tax_filing", {}).get("state") or r.get("status")
        except Exception as ex:                              # noqa: BLE001 - a refused re-scan is also "nothing filed again"
            rescan = type(ex).__name__
        act["rescan.new_filings"] = sum(len(v) for v in current().values()) - n0; want["rescan.new_filings"] = 0

        # a joint slip names both taxpayers: one filing each; an alias shared by two persons holds, never guesses
        jd = C5.discover(H, "synthetic-tax-joint", name="T5 2023 joint.pdf", module="TAX")
        jr = C5.verdict(H, jd, "%064x" % 23, cls="T5", tax={"tax_year": 2023, "printed_names": [tf["parties"][p]["display_name"] for p in sorted(tf["parties"])],
                                                               "issuer_name": "Synthetic Bank One", "amount": "5.00", "currency": "CAD"})
        act["joint.filed_to"] = sorted(names[x["taxpayer_party_id"]] for x in current()[jd])
        want["joint.filed_to"] = sorted(tf["parties"])
        p3id = H.cmd(H.owner, "create_party", kind="person", display_name="Synthetic Taxpayer Three")["party_id"]
        shared = tf["parties"][pk["taxpayer"]]["aliases"][0]
        H.cmd(H.owner, "record_party_alias", party_id=p3id, alias=shared)
        ad = C5.discover(H, "synthetic-tax-ambiguous", name="T5 2023 alias.pdf", module="TAX")
        ar = C5.verdict(H, ad, "%064x" % 24, cls="T5", tax={"tax_year": 2023, "printed_names": [shared.upper()], "issuer_name": "Synthetic Bank One"})
        act["ambiguous"] = [ar["tax_filing"]["state"], ar["tax_filing"].get("hold_reason")]
        want["ambiguous"] = ["HELD_FOR_REVIEW", "TAXPAYER_AMBIGUOUS"]
        H.cmd(H.owner, "record_party_alias", party_id=p3id, alias=shared, event="ended")
        bd = C5.discover(H, "synthetic-tax-alias-ended", name="T5 2023 alias again.pdf", module="TAX")
        br_ = C5.verdict(H, bd, "%064x" % 25, cls="T5", tax={"tax_year": 2023, "printed_names": [shared], "issuer_name": "Synthetic Bank One"})
        act["alias_ended"] = [br_["tax_filing"]["state"], [names.get(x["taxpayer_party_id"]) for x in current()[bd]]]
        want["alias_ended"] = ["FILED", [pk["taxpayer"]]]
        yd = C5.discover(H, "synthetic-tax-no-year", name="Receipt without year.pdf", module="TAX")
        yr = C5.verdict(H, yd, "%064x" % 26, cls="MEDICAL_RECEIPT", tax={"printed_names": [tf["parties"][pk["taxpayer"]]["display_name"]]})
        act["no_year"] = [yr["tax_filing"]["state"], yr["tax_filing"].get("hold_reason"), [names.get(x.get("taxpayer_party_id")) for x in current()[yd]]]
        want["no_year"] = ["HELD_FOR_REVIEW", "TAX_YEAR_UNKNOWN", [pk["taxpayer"]]]

        with H.definer() as cx:
            act["journal_entries_added"] = cx.execute("select count(*) from bnx.journal_entry").fetchone()[0] - nj0
            act["outbox_messages_added"] = cx.execute("select count(*) from bnx.outbox").fetchone()[0] - no0
        want["journal_entries_added"] = 0
        want["outbox_messages_added"] = 0

        neg = {}
        fd = C5.discover(H, "synthetic-finance-doc", name="Statement.pdf", module="FINANCE")
        neg["tax extraction on a finance document"] = C5.verdict(H, fd, "%064x" % 27, cls="T5", tax={"tax_year": 2025})
        kd = C5.discover(H, "synthetic-tax-unknown-key", name="T5 unknown key.pdf", module="TAX")
        neg["unknown extraction key"] = C5.verdict(H, kd, "%064x" % 28, cls="T5", tax={"tax_year": 2025, "note": "synthetic"})
        neg["printed names with a taxpayer"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "file_tax_document", doc_class="T5",
            taxpayer_party_id=party[pk["taxpayer"]], printed_names=["Anyone"], tax_year=2025, evidence_ref={"doc": "synthetic-x"})
        neg["alias of an organization"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_party_alias",
            party_id=H.cmd(H.owner, "create_party", kind="organization", display_name="Synthetic Org")["party_id"], alias="Org")
        C3.client(H, cid="host-tax")                         # an AI host consented to tax.read for this very taxpayer
        rc_, vc_ = C3.consent(H, ["tax.read"], acs=[], cid="host-tax", taxpayer_ids=[party[pk["taxpayer"]]])
        bearer = {"kind": "bearer", "secret": C3.token(H, rc_, vc_, cid="host-tax")["access_token"]}
        neg["package from an AI host"] = C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", bearer, "create_tax_package",
            taxpayer_party_id=party[pk["taxpayer"]], tax_year=pk["tax_year"])
        neg["package read by an AI host"] = C1.expect_err(H.q, "SCOPE_NOT_CONSENTED", bearer, "tax_package", package_id=c1["package_id"])
        neg["package by a member"] = C1.expect_err(H.cmd, "FORBIDDEN_ROLE", H.member, "create_tax_package",
            taxpayer_party_id=party[pk["taxpayer"]], tax_year=pk["tax_year"])
        act["negatives.extractions_rejected"] = [neg["tax extraction on a finance document"].get("status"), neg["unknown extraction key"].get("status")]
        want["negatives.extractions_rejected"] = ["REJECTED", "REJECTED"]
        act["rescan"] = rescan is not None; want["rescan"] = True
        keys = sorted(want)
        R.compare(want, act, keys)
        return {"expected": want, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()
