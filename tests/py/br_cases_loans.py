# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""BR-INV-4 cases (AT-BR-S50): the lender's contract of a loan, its schedule, the split of payments and the calculator, migration
9130. Expected values come only from tests/oracle/loan_reference.py."""
import datetime
import json
import uuid
from decimal import Decimal

import psycopg

import harness as h
import run_br_acceptance as R
import br_cases_int4 as I4
import br_cases_wp2 as W2
import br_cases_wp9 as W9
import br_cases_wp12b as W12B
import run_s4_core1 as C1
import run_s4_core2 as C2
import run_s4_core3 as C3

EVID = {"doc": "synthetic-loan-agreement"}
VIEW = ("next_payment", "not_recorded", "annual_rate", "term_end", "days_to_term_end", "balance_at_term_end", "payoff_date", "projection", "paid_in_year")


class LoanWorld(W9.World19):
    """One household with loans; the fixture's timeline is applied through the app's own commands."""

    def __init__(self, server, fx, H=None):
        self.fx = fx
        db = "bnx_br_" + uuid.uuid4().hex[:8]
        H = self.H = H or C2.active_household(server, db, C2.ALL_YES)
        H.br_db = getattr(H, "br_db", db)
        self.acs, self.acc_id, self.names, self.loans, self.drafts, self.versions = {}, {}, {}, {}, {}, {}
        H.acs = self.acs
        for name, spec in sorted(fx["institutions"].items()):
            H.inst(name, jurisdiction=spec["jurisdiction"], kind=spec["kind"])
        for name, spec in sorted(fx["accounts"].items()):
            inst = {} if not spec.get("institution") else dict(institution_code="FAMILY", region_scope="CA") if spec["institution"] == "FAMILY" else H.inst(spec["institution"])
            r = H.cmd(H.owner, "create_account", kind=spec["kind"], **inst, label=f"Synthetic {name}", currencies=[spec["currency"]])
            self.acs[name], self.acc_id[name] = dict(r["account_currencies"][0], kind=spec["kind"]), r["account_id"]
        with H.definer() as cx:
            cx.execute("select bnx.install_default_categories('CAD')")
            cx.commit()
        self.cats = {c["name_en"]: c["ledger_account_id"] for c in H.q(H.owner, "ledger_accounts")["categories"] if c["currency"] == "CAD"}
        self.lender = H.cmd(H.owner, "create_party", kind="organization", display_name="Synthetic Lender")["party_id"]
        self.borrower = H.cmd(H.owner, "create_party", kind="person", display_name="Synthetic Borrower")["party_id"]
        self.member_sees(["A", "H"] if "H" in self.acs else ["A"])
        C3.client(H)
        self.ai = {"kind": "bearer", "secret": C3.token(H, *C3.consent(H, ["finance.read", "finance.draft"], acs=[a["account_currency_id"] for a in self.acs.values()]))["access_token"]}

    def ac(self, n):
        return self.acs[n]["account_currency_id"]

    def lines(self, s):
        return [W2.line(self.H, self.acs[a]["ledger_account_id"], "CAD", x) for a, x in s["lines"].items()] + \
            [W2.line(self.H, self.cats[c], "CAD", x) for c, x in s.get("cats", {}).items()]

    def approve(self, d, cred=None):
        self.H.cmd(cred or self.H.owner, "approve_plan", plan_id=d["plan_id"], plan_hash=d["plan_hash"], scope_digest=d["scope_digest"])
        st = I4.chunk(self.H, d["plan_id"])
        if st != "activated":
            raise R.Mismatch(f"approved proposal is {st}")
        with self.H.definer() as cx:
            return str(cx.execute("select posted_journal_id from bnx.posting_plan_item where plan_id = %s", (d["plan_id"],)).fetchone()[0])

    def contract(self, loan, terms, cred=None, **k):
        t = {("interest_category_id" if x == "interest_category" else "tax_category_id" if x == "tax_category" else x):
             (self.cats[v] if x in ("interest_category", "tax_category") else v) for x, v in terms.items()}
        return self.H.cmd(cred or self.H.owner, "record_loan_contract", loan_id=self.loans[loan], **dict(t, **k))

    def draft(self, s, cred=None):
        k = {a: b for a, b in dict(due_date=s.get("due"), interest=s.get("interest"), tax=s.get("tax"), principal_only=s.get("principal_only")).items() if b is not None}
        return self.H.cmd(cred or (self.ai if s.get("by") == "ai" else self.H.owner), "draft_loan_payment", loan_id=self.loans[s["loan"]],
                          cash_account_currency_id=self.ac(s["cash"]), payment_date=s["date"], amount=s["amount"], description=f"Synthetic {s['name']}", **k)

    def step(self, s):
        H, k = self.H, s["do"]
        if k == "opening":
            H.cmd(H.owner, "set_opening", account_currency_id=self.ac(s["account"]), anchor_date=s["date"], amount=s["amount"])
        elif k == "loan":
            self.loans[s["name"]] = H.cmd(H.owner, "declare_loan", currency="CAD", principal=s["principal"], start=s["start"], lender_party_id=self.lender,
                                          borrower_party_id=self.borrower, payable_account_currency_id=self.ac(s["account"]), evidence_ref=EVID,
                                          **({"due_date": s["due_date"]} if "due_date" in s else {}))["loan_id"]
        elif k == "r28_terms":
            H.cmd(H.owner, "declare_loan_terms", loan_id=self.loans[s["loan"]], evidence_ref=EVID, events=s["events"])
        elif k == "contract":
            self.contract(s["loan"], s["terms"])
        elif k == "withdraw":
            H.cmd(H.owner, "record_loan_contract", loan_id=self.loans[s["loan"]], effective_from=s["effective_from"], event="withdrawn")
        elif k == "pay":
            d = self.drafts[s["name"]] = self.draft(s)
            self.names[s["name"]] = self.approve(d)
        elif k == "post":
            self.names[s["name"]] = W2.post(H, s["type"], s["date"], self.lines(s), f"Synthetic {s['name']}")["journal_id"]
        elif k == "correct":
            n = s.get("replacement")
            r = H.cmd(H.owner, "correct_transaction", journal_id=self.names[s["journal"]], reason="synthetic correction",
                      **({"replacement": {"transaction_date": n["date"], "description": f"Synthetic {n['name']}", "economic_type": n["type"], "lines": self.lines(n)}} if n else {}))
            if n:
                self.names[n["name"]] = r["replacement_journal_id"]
        elif k == "observe":
            H.cmd(H.owner, "record_observation", account_currency_id=self.ac(s["account"]), source="STATEMENT", observed_at=s["date"] + "T12:00:00-04:00",
                  amount=s["owed"], evidence_ref={"doc": "synthetic-lender-statement"})
        elif k == "link":
            H.cmd(H.owner, "link_loan_payment", loan_id=self.loans[s["loan"]], journal_id=self.names[s["journal"]], cash_account_currency_id=self.ac("A"))
        else:
            raise R.Mismatch(f"step {k} has no mapping")

    def version(self):
        with self.H.definer() as cx:
            return cx.execute("select version from bnx.ledger_state").fetchone()[0]

    def listing(self, cred, **q):
        ln = {v: k for k, v in self.loans.items()}
        return {ln[i["loan_id"]]: {"status": i["status"], "balance": i["balance"], "statement": i["statement"],
                                   "loan": {k: i["loan"][k] for k in VIEW} if i["loan"] else None}
                for i in self.H.q(cred, "loans", **q)["items"] if i["loan_id"]}

    def schedule(self, cred, loan, **q):
        jn = {v: k for k, v in self.names.items()}
        r = self.H.q(cred, "loan_schedule", loan_id=self.loans[loan], **q)
        rows = [dict({k: v for k, v in x.items() if k != "journal_id"}, journal=jn.get(x["journal_id"], x["journal_id"])) for x in r["rows"]]
        return {"by_year": r["by_year"], "rows": rows}


def refused(code, field, fn, *a, **k):
    """-> 'CODE field' of a call that must be refused with this code and this field"""
    try:
        fn(*a, **k)
    except psycopg.Error as e:
        got = f"{e.diag.message_primary} {e.diag.message_detail or ''}".strip()
        if got == f"{code} {field}".strip():
            return got
        raise R.Mismatch(f"expected {code} {field}, got {got}")
    raise R.Mismatch(f"expected {code} {field}, the call succeeded")


def play(W, fx, exp):
    """-> {key: projection}: every proposal's figures, every checkpoint at the head and again at its own ledger version"""
    act, H = {}, W.H
    asked = []
    for s in fx["loans"]["timeline"]:
        W.step(s)
        if s["do"] == "pay":
            act[f"pay.{s['name']}"] = {k: W.drafts[s["name"]][k] for k in exp["loans"]["payments"][s["name"]]}
        for cp in s.get("checkpoints", []):
            v = W.version()
            asked.append((cp, v, set(W.loans)))
            _ask(W, cp, act, H.owner if len(asked) % 2 else W.ai, "", set(W.loans))
    for cp, v, known in asked:                                               # a loan declared later is no part of the earlier answer
        _ask(W, cp, act, H.owner, ".replayed", known, ledger_version=v)
    return act


def _ask(W, cp, act, cred, sfx, known, **q):
    for n, x in W.listing(cred, as_of=cp["as_of"], **q).items():
        if n in known or x["status"] != "TERMS_UNVERIFIED" or x["balance"] is not None:
            act[f"{cp['name']}.{n}{sfx}"] = x
    for x in cp["schedules"]:
        act[f"{cp['name']}.{x['loan']}.{x['year']}{sfx}"] = W.schedule(cred, x["loan"], as_of=cp["as_of"], detail_year=x["year"], **q)


def expected_play(exp):
    e = {f"pay.{n}": p for n, p in exp["loans"]["payments"].items()}
    for cp, x in exp["loans"]["checkpoints"].items():
        for sfx in ("", ".replayed"):
            e.update({f"{cp}.{n}{sfx}": v for n, v in x["list"].items()})
            e.update({f"{cp}.{n}{sfx}": v for n, v in x["schedules"].items()})
    return e


def _path(e, a, p=""):
    """the first place where two results differ"""
    if isinstance(e, dict) and isinstance(a, dict):
        for k in sorted(set(e) | set(a), key=str):
            if e.get(k, "absent") != a.get(k, "absent"):
                return _path(e.get(k, "absent"), a.get(k, "absent"), f"{p}.{k}")
    if isinstance(e, list) and isinstance(a, list) and len(e) == len(a):
        for i, (x, y) in enumerate(zip(e, a)):
            if x != y:
                return _path(x, y, f"{p}[{i}]")
    return f"{p}: expected {json.dumps(e)[:300]} actual {json.dumps(a)[:300]}"


def _differs(e, a):
    return [k for k in sorted(set(e) | set(a)) if e.get(k) != a.get(k)]


def _result(server, W, e, a, neg, bad):
    d = _differs(e, a)
    if d or bad:
        raise R.Mismatch("; ".join(bad + [k + _path(e.get(k), a.get(k)) for k in d[:8]]) + (f" (+{len(d) - 8} more)" if len(d) > 8 else ""))
    return {"expected": {"checks": len(e)}, "actual": {"checks": len(a), "mismatches": 0}, "negative": neg, "db": W.H.br_db,
            "schema_version": R.schema_version(server, W.H.br_db)}


@R.case("AT-BR-S50", "calculator", "S50_loans.json")
def s50_calculator(server, fx, exp):
    """The calculator against the reference: six payment frequencies, both compounding rules, a zero rate, equal principal,
    interest only by day, a new rate with the same and with a new payment, a payment that no longer covers the interest, the
    lender's own payment with property tax, extra payments, a renewal and three estimates for ending early; every field refused
    when it is missing or impossible; nothing is written."""
    W, L = LoanWorld(server, dict(fx, accounts={"A": fx["accounts"]["A"]})), fx["loans"]
    H = W.H
    try:
        act, neg, bad = {}, {}, []
        with H.definer() as cx:
            before = cx.execute("select (select version from bnx.ledger_state), (select count(*) from bnx_audit.audit_event)").fetchone()
        for i, (n, q) in enumerate(sorted(L["calculations"].items())):
            r = H.q(H.owner if i % 2 else W.ai, "loan_calculate", **q)
            if r["early_ending"]:
                r["early_ending"].pop("rule")
            act[n] = {k: r[k] for k in exp["loans"]["calculations"][n]}
        for f, q in L["refused_calculations"]:
            neg[f"{len(neg)}.{f}"] = refused("VALIDATION_FAILED", f, H.q, H.owner, "loan_calculate", **q)
        with H.definer() as cx:
            if cx.execute("select (select version from bnx.ledger_state), (select count(*) from bnx_audit.audit_event)").fetchone() != before:
                bad.append("the calculator wrote something")
        return _result(server, W, exp["loans"]["calculations"], act, neg, bad)
    finally:
        W.close()


@R.case("AT-BR-S50", "household", "S50_loans.json")
def s50_household(server, fx, exp):
    """One household with a mortgage, a credit line, a car loan, a loan inside the family and one without terms: openings, contracts,
    payments with and without the lender's own interest figure, extra payments, a correction, a renewal, a withdrawn contract
    and the lender's statement. Every proposal, list and schedule equals the reference, now and again at its own ledger version."""
    W = LoanWorld(server, fx)
    try:
        act = play(W, fx, exp)
        return _result(server, W, expected_play(exp), act, {}, [])
    finally:
        W.close()


def small(day0, pays=(), term_end=None, accounts=None):
    """A made-up mortgage that starts on `day0`, for the cases about rules rather than figures."""
    terms = {"effective_from": day0, "method": "level_payment", "compounding": "half_yearly", "frequency": "monthly", "principal": "100000.00",
             "amortization_months": 300, "rates": [{"from": day0, "annual_rate": "0.05"}], "interest_category": "Mortgage Interest",
             "tax_category": "Property Tax", "tax_per_payment": "100.00", "term_end": term_end}
    acc = {"A": "bank_deposit", "H": "loan_payable", "S": "loan_payable"}
    return {"institutions": {"Synthetic Bank One": {"jurisdiction": "CA", "kind": "bank"}},
            "accounts": {n: {"kind": k, "currency": "CAD", "institution": "Synthetic Bank One"} for n, k in acc.items()},
            "loans": {"calculations": {}, "accounts": {n: {"kind": k, "currency": "CAD"} for n, k in acc.items()}, "timeline": [
                {"do": "opening", "account": "A", "date": day0, "amount": "20000.00"},
                {"do": "opening", "account": "H", "date": day0, "amount": "-100000.00"},
                {"do": "opening", "account": "S", "date": day0, "amount": "-900.00"},
                {"do": "loan", "name": "home", "account": "H", "principal": "100000.00", "start": day0},
                {"do": "loan", "name": "other", "account": "S", "principal": "900.00", "start": day0},
                {"do": "contract", "loan": "home", "terms": terms}, *pays]}}, terms


@R.case("AT-BR-S50", "rules")
def s50_rules(server, fx, exp):
    """What is refused and who may do what: impossible payments and contracts by code and field; a due date is paid once, also while its
    proposal waits; the member sees only loans whose account is granted, proposes, and approves only with a posting grant; a withdrawn proposal frees its due date; the AI cannot record
    a contract, and an AI consented to other accounts sees no loan; an unchanged contract is not recorded twice; nothing refused
    leaves a proposal behind."""
    fix, terms = small("2026-01-31")
    W = LoanWorld(server, fix)
    H, neg, bad = W.H, {}, []
    try:
        for s in fix["loans"]["timeline"]:
            W.step(s)
        home, other = W.loans["home"], W.loans["other"]
        pay = lambda **k: dict(dict(loan_id=home, cash_account_currency_id=W.ac("A"), payment_date="2026-02-28", amount="681.60"), **k)      # noqa: E731
        plans = lambda: W12B.definer_one(H, "select (select count(*) from bnx.posting_plan), (select count(*) from bnx.loan_payment_plan)")          # noqa: E731
        none = plans()
        for name, code, field, k in [
            ("less than the interest and tax", "PAYMENT_TOO_LOW", "amount", dict(amount="500.00")),
            ("more than is owed", "LOAN_BALANCE_EXCEEDED", "amount", dict(amount="100000.01", principal_only=True)),
            ("no terms", "TERMS_UNVERIFIED", "loan_id", dict(loan_id=other)),
            ("not a due date", "VALIDATION_FAILED", "due_date", dict(due_date="2026-02-27")),
            ("before the opening", "VALIDATION_FAILED", "payment_date", dict(payment_date="2026-01-31")),
            ("before the loan", "VALIDATION_FAILED", "payment_date", dict(payment_date="2026-01-01")),
            ("far in the future", "VALIDATION_FAILED", "payment_date", dict(payment_date="2099-01-01")),
            ("zero", "VALIDATION_FAILED", "amount", dict(amount="0")), ("three decimals", "VALIDATION_FAILED", "amount", dict(amount="681.601")),
            ("negative interest", "VALIDATION_FAILED", "interest", dict(interest="-1.00")), ("tax is no number", "VALIDATION_FAILED", "tax", dict(tax="x")),
            ("a prepayment has no interest", "VALIDATION_FAILED", "principal_only", dict(principal_only=True, interest="1.00")),
            ("paid from the loan itself", "VALIDATION_FAILED", "cash_account_currency_id", dict(cash_account_currency_id=W.ac("S"))),
            ("unknown account", "NOT_AVAILABLE", "", dict(cash_account_currency_id=str(uuid.uuid4()))),
            ("unknown loan", "NOT_AVAILABLE", "", dict(loan_id=str(uuid.uuid4())))]:
            neg[f"payment, {name}"] = refused(code, field, H.cmd, H.owner, "draft_loan_payment", **pay(**k))
        if plans() != none:
            bad.append("a refused payment left a proposal")
        for name, code, field, k in [
            ("payment below the interest", "PAYMENT_TOO_LOW", "payment", dict(payment="300.00")),
            ("no interest category", "VALIDATION_FAILED", "interest_category_id", dict(interest_category=None)),
            ("tax without a category", "VALIDATION_FAILED", "tax_category_id", dict(tax_category=None)),
            ("unknown method", "VALIDATION_FAILED", "method", dict(method="balloon"))]:
            t = {x: y for x, y in dict(terms, **k).items() if y is not None}
            neg[f"contract, {name}"] = refused(code, field, W.contract, "home", t)
        neg["contract by the AI"] = C1.expect_err(W.contract, "", "home", terms, W.ai)
        if W.contract("home", {k: v for k, v in terms.items() if v is not None}).get("changed") is not False:
            bad.append("the same contract was recorded twice")
        d = H.cmd(W.ai, "draft_loan_payment", **pay())
        neg["paid twice, proposal waiting"] = refused("ALREADY_RECORDED", "due_date", H.cmd, H.owner, "draft_loan_payment", **pay())
        W.approve(d)
        neg["paid twice, posted"] = refused("ALREADY_RECORDED", "due_date", H.cmd, H.owner, "draft_loan_payment", **pay(due_date="2026-02-28"))
        # rights
        member = H.login("g-member")
        sees = lambda cred: sorted(W.listing(cred, as_of="2026-03-01"))                                      # noqa: E731
        W.member_sees(["A"])
        act = {"member without the loan account": sees(member)}
        neg["schedule of a hidden loan"] = refused("NOT_AVAILABLE", "", H.q, member, "loan_schedule", loan_id=home)
        neg["payment of a hidden loan"] = refused("NOT_AVAILABLE", "", H.cmd, member, "draft_loan_payment", **pay(payment_date="2026-03-31"))
        W.member_sees(["H"])
        act["member with the loan account"] = sees(member)
        x = H.q(member, "loans", as_of="2026-03-01")["items"][0]["loan"]
        act["a payment from an account the member does not see"] = [x["paid_in_year"]["interest"], x["markers"]]
        W.member_sees(["A", "H"])
        d = H.cmd(member, "draft_loan_payment", **pay(payment_date="2026-03-31"))               # a proposal, as for every other transaction (9010)
        neg["approval without a posting grant"] = C1.expect_err(W.approve, "", d, member)
        H.cmd(member, "draft_withdraw", plan_id=d["plan_id"])
        for n in ("A", "H"):
            H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=W.acc_id[n], can_view=True, can_post=True)
        d = H.cmd(member, "draft_loan_payment", **pay(payment_date="2026-03-31"))
        W.approve(d, member)
        act["member with a posting grant"] = [r["paid_on"] for r in H.q(member, "loan_schedule", loan_id=home, as_of="2026-04-01")["rows"] if r["paid_on"]]
        ai2 = {"kind": "bearer", "secret": C3.token(H, *C3.consent(H, ["finance.read"], acs=[W.ac("A")]))["access_token"]}
        act["an AI consented to the bank account only"] = sees(ai2)
        neg["proposal by an AI that may only read"] = C1.expect_err(H.cmd, "", ai2, "draft_loan_payment", **pay(payment_date="2026-03-31"))
        e = {"member without the loan account": [], "member with the loan account": ["home"],
             "a payment from an account the member does not see": ["0.00", ["PARTIAL_SCOPE"]], "member with a posting grant": ["2026-02-28", "2026-03-31"],
             "an AI consented to the bank account only": []}
        return _result(server, W, e, act, neg, bad)
    finally:
        W.close()


@R.case("AT-BR-S50", "upcoming")
def s50_upcoming(server, fx, exp):
    """Home Upcoming on today's date: payments without a record, the next payment once it is at most seven days away, and a term that
    ends within 120 days, each once; nothing after the loan is paid off."""
    import loan_reference as LR
    today = datetime.date.today()
    act, e = {}, {}
    for name, back, end in (("due soon", 86, 100), ("not yet", 77, 300)):
        d0 = (today - datetime.timedelta(days=back)).isoformat()
        fix, terms = small(d0, term_end=(today + datetime.timedelta(days=end)).isoformat())
        W = LoanWorld(server, fix)
        H, ref = W.H, LR.LoanBook(json.loads(json.dumps(fix["loans"])))
        try:
            for s in fix["loans"]["timeline"]:
                W.step(s)
                ref.step(s)
            now = datetime.date.fromisoformat(H.q(H.owner, "upcoming")["household_today"])

            def want():
                v, out = ref.view("home", now), []
                for x in v["not_recorded"]:
                    dd = datetime.date.fromisoformat(x)
                    sp = ref.split("home", dd, dd)
                    out.append(["PAYMENT_NOT_RECORDED", x, LR.m(sp["interest"] + sp["principal"] + sp["tax"])])
                n = v["next_payment"]
                if n and (datetime.date.fromisoformat(n["due_date"]) - now).days <= 7:
                    out.append(["PAYMENT_DUE", n["due_date"], n["total"]])
                if v["days_to_term_end"] <= 120 and v["projection"] != "PAID_OFF":
                    out.append(["TERM_END", v["term_end"], None])
                return sorted(out, key=lambda z: (z[1], z[0]))
            got = lambda: [[x["kind"], x["due_date"], x["expected_amount"]] for x in H.q(H.owner, "upcoming")["loan_items"]]      # noqa: E731
            e[name], act[name] = want(), sorted(got(), key=lambda z: (z[1], z[0]))
            s = {"do": "pay", "name": "P", "loan": "home", "cash": "A", "date": e[name][0][1], "amount": "681.60"}
            for z in (W, ref):
                z.step(dict(s))
            e[name + ", one recorded"], act[name + ", one recorded"] = want(), sorted(got(), key=lambda z: (z[1], z[0]))
        finally:
            W.close()
    kinds = {k: sorted({x[0] for x in v}) for k, v in e.items()}
    if kinds["due soon"] != ["PAYMENT_DUE", "PAYMENT_NOT_RECORDED", "TERM_END"] or kinds["not yet"] != ["PAYMENT_NOT_RECORDED"]:
        raise R.Mismatch(f"the case does not cover what it says: {kinds}")
    return _result(server, W, e, act, {}, [])


SIMPLE = [{"term_kind": "RATE", "value": {"annual_rate": "0.03"}, "effective_from": "2026-01-01"}, {"term_kind": "DAY_COUNT", "value": {"code": "ACT/365F"}},
          {"term_kind": "PERIOD_RULE", "value": {"code": "start_inclusive_end_exclusive"}}, {"term_kind": "INTEREST_MODEL", "value": {"code": "simple"}},
          {"term_kind": "WATERFALL", "value": {"code": "interest_then_principal"}}, {"term_kind": "ROUNDING", "value": {"event": "payment_and_as_of", "mode": "HALF_UP"}}]
FIG = ("principal_outstanding", "interest_outstanding", "outstanding_total", "interest_paid", "principal_paid")


@R.case("AT-BR-S50", "upgrade_9094")
def s50_upgrade(server, fx, exp):
    """A household on the released chain (9094) with a borrowed loan, its linked payment, a loan report and a saved one, upgraded to
    the head. Before: the position of the borrowed loan is refused after its first linked payment (defect of 9012). After: it equals the
    simple-interest reference; balances, transactions and the ledger version are unchanged; the saved report shows and recomputes
    the same bytes; a contract can then be recorded, and only then the report carries it."""
    import br_cases_tax5 as T5
    import r28_reference as R28
    db = "bnx_br_s50up_" + uuid.uuid4().hex[:8]
    H = W12B.household_on(server, db, W12B.chain_upto("9094"))
    try:
        H.br_db = db
        _, bank = W12B.bank(H, "Synthetic chequing", "9000.00")
        r = H.cmd(H.owner, "create_account", kind="loan_payable", **H.inst("Synthetic Bank"), label="Synthetic borrowed", currencies=["CAD"])["account_currencies"][0]
        H.cmd(H.owner, "set_opening", account_currency_id=r["account_currency_id"], anchor_date="2026-01-01", amount="-5000.00")
        with H.definer() as cx:
            cx.execute("select bnx.install_default_categories('CAD')")
            cx.commit()
        cats = {c["name_en"]: c["ledger_account_id"] for c in H.q(H.owner, "ledger_accounts")["categories"]}
        p = [H.cmd(H.owner, "create_party", kind=k, display_name=n)["party_id"] for k, n in (("organization", "Synthetic Lender"), ("person", "Synthetic Borrower"))]
        loan = H.cmd(H.owner, "declare_loan", currency="CAD", principal="5000.00", start="2026-01-01", lender_party_id=p[0], borrower_party_id=p[1],
                     payable_account_currency_id=r["account_currency_id"], evidence_ref=EVID)["loan_id"]
        H.cmd(H.owner, "declare_loan_terms", loan_id=loan, evidence_ref=EVID, events=SIMPLE)
        j = H.cmd(H.owner, "post_transaction", economic_type="loan_principal_repayment", transaction_date="2026-03-10", description="Synthetic repayment",
                  lines=[{"ledger_account_id": bank["ledger_account_id"], "currency": "CAD", "amount": "-500.00"},
                         {"ledger_account_id": r["ledger_account_id"], "currency": "CAD", "amount": "500.00"}])["journal_id"]
        H.cmd(H.owner, "link_loan_payment", loan_id=loan, journal_id=j, cash_account_currency_id=bank["account_currency_id"])
        prm = {"date_from": "2026-01-01", "date_to": "2026-03-31"}
        pos = lambda: H.q(H.owner, "r28_loan_position", loan_id=loan, as_of="2026-03-31")                                       # noqa: E731
        old, rep0 = pos(), H.q(H.owner, "report", report_code="RP-12", **prm)
        s = H.cmd(H.owner, "create_report_snapshot", report_code="RP-12", params=prm)
        before, v0 = T5.books(H)
        out = h.migrate(server, db)
        H.owner = H.login("g-owner")
        after, v1 = T5.books(H)
        new, rep1 = pos(), H.q(H.owner, "report", report_code="RP-12", **prm)
        rp = H.q(H.owner, "replay_snapshot", snapshot_id=s["snapshot_id"], recompute=True)
        listed = H.q(H.owner, "loans", as_of="2026-03-31")["items"][0]
        H.cmd(H.owner, "record_loan_contract", loan_id=loan, effective_from="2026-01-01", method="level_payment", compounding="half_yearly", frequency="monthly",
              principal="5000.00", amortization_months=60, rates=[{"from": "2026-01-01", "annual_rate": "0.05"}], interest_category_id=cats["Mortgage Interest"])
        row = H.q(H.owner, "report", report_code="RP-12", **prm)["rows"][0]
        ref = R28.run({"currency": "CAD", "principal": "5000", "start": "2026-01-01", "as_of": "2026-03-31", "day_count": "ACT/365F",
                       "period_rule": "start_inclusive_end_exclusive", "interest_model": "simple", "waterfall": "interest_then_principal",
                       "rounding": {"event": "payment_and_as_of", "mode": "HALF_UP"}, "rates": [{"from": "2026-01-01", "annual_rate": "0.03"}],
                       "payments": [{"date": "2026-03-10", "amount": "500", "currency": "CAD"}]})
        noversion = lambda o: {k: v for k, v in o.items() if k not in ("ledger_version", "generated_at")}                       # noqa: E731
        act = {"applied": sorted(set(x.split()[1] for x in out.stdout.splitlines() if x.startswith("apply "))), "position before": [old["status"], old["position"]],
               "position after": [new["status"], {k: new["position"][k] for k in FIG}], "listed": [listed["status"], listed["simple"]["outstanding_total"]],
               "books unchanged": [before == after, v1 - v0], "report unchanged": noversion(rep0) == noversion(rep1),
               "saved report": [rp["result"] == s["result"], rp["recompute_matches"], "contract" in rp["result"]["rows"][0]],
               "report with a contract": row["contract"]["method"], "audit_chain": W12B.definer_one(H, "select bnx.audit_verify()")[0]}
        e = {"applied": W12B.committed_after("9094"), "position before": ["REJECTED", None], "position after": ["OK", {k: ref[k] for k in FIG}],
             "listed": ["SIMPLE", ref["outstanding_total"]], "books unchanged": [True, 0], "report unchanged": True, "saved report": [True, True, False],
             "report with a contract": "level_payment", "audit_chain": 0}
        d = _differs(e, act)
        if d:
            raise R.Mismatch("; ".join(f"{k}: expected {e[k]} actual {act[k]}" for k in d))
        return {"expected": e, "actual": act, "negative": {"refusal before the upgrade": old["refusal"]}, "db": db, "schema_version": R.schema_version(server, db)}
    finally:
        H.close()


# One rule of 9130 changed at a time (the text replaced occurs exactly once in the function): the household timeline must then differ.
PAID, DUES, SPLIT = "bnx.loan_paid(uuid,uuid[],bigint)", "bnx.loan_dues(uuid,bnx.loan_schedule_row[],uuid[],date,date,bigint)", "bnx.loan_due_split(uuid,date,date,bigint,integer)"
RATE, DAYS = "bnx.loan_period_rate(numeric,text,integer)", "bnx.loan_day_interest(numeric,jsonb,date,date)"
MUTANTS = [
    ("half-yearly compounding taken as monthly", RATE, "when 'half_yearly' then 2::", "when 'half_yearly' then 12::"),
    ("a day of interest too many", DAYS, "greatest(a, s.f)", "greatest(a, s.f) + 1"),
    ("a credit line without an end stops after one year", "bnx.loan_schedule(jsonb,integer,date)", "te is null and p_until is null and i > n0 + k", "te is null and i > n0 + k"),
    ("interest on the balance after the payment day", SPLIT, "bb := bnx.balance_at(ac, p_on - 1, p_v);", "bb := bnx.balance_at(ac, p_on + 40, p_v);"),
    ("the first contract stays in force", SPLIT, "where c.effective_from < p_due order by c.effective_from desc limit 1", "where c.effective_from < p_due order by c.effective_from limit 1"),
    ("borrowing within the period is ignored", SPLIT, "interest := bnx.r28_round(x, p_mu, 'HALF_UP'); principal := 0;",
     "interest := bnx.r28_round(balance * annual_rate * (p_due - prev) / 365, p_mu, 'HALF_UP'); principal := 0;"),
    ("a corrected payment still counts for its due date", PAID, "m.journal_id = m.base_id and not exists", "m.journal_id = m.base_id or not exists"),
    ("a prepayment counts as the regular payment", DUES, "and lp.due_date is null))", "and false))"),
    ("a later contract changes an earlier version", "bnx.loan_contracts_at(uuid,bigint)", "e.recorded_version <= p_v", "true"),
    ("a withdrawn contract stays", "bnx.loan_contracts_at(uuid,bigint)", "where x.event = 'recorded'", "where true"),
    ("the statement compared on the day of the question", "bnx.loan_statement(uuid,date,bigint,integer)", "bnx.balance_at(p_ac, o.d, p_v)", "bnx.balance_at(p_ac, p_d, p_v)"),
    ("payments before the opening are missing", "bnx.loan_open_dues(uuid,uuid[],date,bigint,integer)", "o.op + 1", "o.op - 400"),
]


@R.case("AT-BR-S50", "mutation", "S50_loans.json")
def s50_mutation(server, fx, exp):
    """Each rule of the loans, changed alone in a fresh database, makes the household timeline differ from the reference."""
    import br_cases_cr10 as CR10
    e, act = expected_play(exp), {}
    for name, fn, old, new in MUTANTS:
        W = LoanWorld(server, fx)
        try:
            CR10._mutate(W.H, fn, old, new)
            try:
                d = _differs(e, play(W, fx, exp))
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


@R.case("AT-BR-S50", "pwa")
def loan_screens(server, fx, exp):
    """The loan screens in Chromium against the real Worker and database: the loans on Home and Bills, prepare a payment, record and
    renew a contract, the calculator."""
    names = [f"AT-BR-S50 PWA {n}" for n in ("home", "payment", "contract", "calculator")]
    return W12B.node_case(server, ["property.test.mjs"], W12B.PWA_DIR, "^AT-BR-S50 PWA ", W12B.PWA_NEED, names,
                          "a payment recorded without approval, a rate shown for a loan without terms, a field of another method that is sent, a refused "
                          "rate that leaves the old result, and a calculation that writes to the ledger all fail")
