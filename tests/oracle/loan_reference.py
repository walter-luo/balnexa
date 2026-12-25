# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Independent reference for AT-BR-S50 (BR-INV-4, 9130): repayment schedules of a loan, the calculator, and a small loan ledger
with its split, matching, statement comparison and projection. It shares no code with db/migrations/9130: period rates come from
exp/ln at 80 digits, the level payment from the sum of the discount factors, interest by day from adding single days."""
import calendar
import datetime as dt
from decimal import Decimal as D, getcontext, ROUND_HALF_UP

getcontext().prec = 80
PER_YEAR = {"monthly": 12, "semimonthly": 24, "biweekly": 26, "accelerated_biweekly": 26, "weekly": 52, "accelerated_weekly": 52}
CAP = 2600


def day(s):
    return s if s is None or isinstance(s, dt.date) else dt.date.fromisoformat(s)


def cents(x, mu=2):
    return D(x).quantize(D(1).scaleb(-mu), ROUND_HALF_UP)


def m(x, mu=2):
    return None if x is None else f"{cents(x, mu):.{mu}f}"


def rate_str(r):
    s = f"{D(r):f}"
    return s.rstrip("0").rstrip(".") if "." in s else s


def add_months(d, n):
    y, mo = divmod(d.month - 1 + n, 12)
    y += d.year
    return dt.date(y, mo + 1, min(d.day, calendar.monthrange(y, mo + 1)[1]))


def due(start, freq, i):
    if freq == "monthly":
        return add_months(start, i)
    if freq == "semimonthly":
        return add_months(start, i // 2) + dt.timedelta(15 * (i % 2))
    return start + dt.timedelta((7 if "weekly" == freq or freq.endswith("_weekly") else 14) * i)


def period_rate(rate, compounding, k):
    c = {"half_yearly": 2, "monthly": 12}[compounding]
    return ((1 + D(rate) / c).ln() * c / k).exp() - 1


def level(principal, rate, compounding, freq, n, months, mu):
    acc = freq.startswith("accelerated")
    i = period_rate(rate, compounding, 12 if acc else PER_YEAR[freq])
    n = D(months) if acc else D(n)
    if i == 0:
        x = principal / n
    else:
        v = 1 / (1 + i)
        x = principal * i / (1 - (v.ln() * n).exp())
        if n == int(n):                                   # cross-check: the payments' present value is the principal
            pv, f = D(0), D(1)
            for _ in range(int(n)):
                f *= v
                pv += f
            assert abs(x * pv - principal) < D("1e-30")
    return cents(x / {"accelerated_biweekly": 2, "accelerated_weekly": 4}.get(freq, 1), mu)


def rate_at(rates, d):
    return D([r for r in rates if day(r["from"]) <= d][-1]["annual_rate"])


def day_interest(balance_on, rates, a, b):
    """balance_on: day -> balance; one day at a time"""
    x = D(0)
    while a < b:
        x += balance_on(a) * rate_at(rates, a)
        a += dt.timedelta(1)
    return x / 365


def schedule(c, mu=2, extra=None, start_n=0, until=None):
    """rows: dict(n, due, rate, interest, principal, extra, tax, balance, note)"""
    x = extra or {}
    start, f, k = day(c["effective_from"]), c["frequency"], PER_YEAR[c["frequency"]]
    bal, rates, tax = D(c["principal"]), c["rates"], D(c.get("tax_per_payment") or 0)
    own = D(c["payment"]) if c.get("payment") else None
    te, meth, months = day(c.get("term_end")), c["method"], c.get("amortization_months")
    each, yearly, lump, lump_d = (D(x.get("extra_each") or 0), D(x.get("extra_yearly") or 0), D(x.get("lump_sum") or 0), day(x.get("lump_sum_date")))
    rows, i, prev = [], start_n, due(start, f, start_n)
    if meth != "interest_only_daily":
        total = max(1, int((D(months) * k / 12).quantize(D(1), ROUND_HALF_UP)))
        left = max(1, total - start_n)
        cur = rate_at(rates, prev)
        if meth == "level_payment":
            pay = level(bal, cur, c["compounding"], f, left, D(months) * left / total, mu)
            exact = own is None or abs(own - pay) <= D(1).scaleb(-mu)
            pay = own if own is not None else pay
        else:
            pay, exact = own if own is not None else cents(bal / left, mu), own is None
    while True:
        i += 1
        d = due(start, f, i)
        if meth == "interest_only_daily":
            if (te and d > te) or (not te and not until and i > start_n + k):
                break
            it, pr = cents(day_interest(lambda _: bal, rates, prev, d), mu), D(0)
            r = rate_at(rates, prev)
        else:
            r = rate_at(rates, prev)
            if r != cur:
                cur = r
                if meth == "level_payment":
                    left = max(1, total - i + 1)
                    if c["payment_on_rate_change"] == "recalculate":
                        pay, exact = level(bal, r, c["compounding"], f, left, D(months) * left / total, mu), True
                    else:
                        exact = False
            it = cents(bal * period_rate(r, c["compounding"], k), mu)
            pr = pay - it if meth == "level_payment" else min(pay, bal)
            if pr <= 0:
                rows.append(dict(n=i, due=d, rate=r, interest=it, principal=None, extra=D(0), tax=tax, balance=bal, note="PAYMENT_TOO_LOW"))
                return rows
            if (i >= total and exact) or pr > bal:
                pr = bal
        ex = each + (yearly if i % k == 0 else 0)
        if lump and d >= lump_d:
            ex, lump = ex + lump, D(0)
        ex = min(ex, bal - pr)
        bal -= pr + ex
        note = "NOT_PAID_OFF" if i == start_n + CAP and bal > 0 and meth != "interest_only_daily" else None
        rows.append(dict(n=i, due=d, rate=r, interest=it, principal=pr, extra=ex, tax=tax, balance=bal, note=note))
        if bal <= 0 or i == start_n + CAP or (until and d >= until):
            break
        prev = d
    return rows


def summary(rows, c, mu=2):
    ok = [r for r in rows if r["note"] != "PAYMENT_TOO_LOW"]
    low, f0 = len(ok) < len(rows), rows[0]
    notes = [r["note"] for r in rows if r["note"]]
    first = None if f0["principal"] is None else f0["interest"] + f0["principal"]
    paid = [r["due"] for r in rows if r["balance"] == 0]
    return {"status": max(notes) if notes else "INTEREST_ONLY" if c["method"] == "interest_only_daily" and min(r["balance"] for r in rows) > 0 else "OK",
            "regular_payment": m(first if first is not None else D(c["payment"]), mu) if c["method"] == "level_payment" else None,
            "first_payment": m(first, mu), "payments": len(ok), "payoff_date": max(paid).isoformat() if paid else None,
            "total_interest": m(sum((r["interest"] for r in ok), D(0)), mu),
            "total_principal": m(sum((r["principal"] + r["extra"] for r in ok), D(0)), mu),
            "total_tax": m(sum((r["tax"] for r in ok), D(0)), mu)}


def by_year(rows, mu=2):
    out = []
    for y in sorted({r["due"].year for r in rows if r["note"] != "PAYMENT_TOO_LOW"}):
        z = [r for r in rows if r["due"].year == y and r["note"] != "PAYMENT_TOO_LOW"]
        out.append({"year": y, "payments": len(z), "interest": m(sum(r["interest"] for r in z), mu), "principal": m(sum(r["principal"] for r in z), mu),
                    "extra": m(sum(r["extra"] for r in z), mu), "tax": m(sum(r["tax"] for r in z), mu), "closing_balance": m(z[-1]["balance"], mu)})
    return out


def months_between(a, b):
    n = 0
    while add_months(a, n) < b:
        n += 1
    return n


def calculate(q, mu=2):
    c = {k: q.get(k) for k in ("effective_from", "method", "compounding", "frequency", "principal", "amortization_months", "term_end", "payment",
                               "tax_per_payment", "rates", "payment_on_rate_change")}
    ex = {k: q[k] for k in ("extra_each", "extra_yearly", "lump_sum", "lump_sum_date") if k in q}
    has = any(D(v) > 0 for k, v in ex.items() if k != "lump_sum_date")
    rows, base = schedule(c, mu, ex), schedule(c, mu)
    s, b, te = summary(rows, c, mu), summary(base, c, mu), day(c["term_end"])
    upto = lambda d: next((r["balance"] for r in reversed(rows) if r["due"] <= d), D(c["principal"]))           # noqa: E731
    out = {"plan": s, "without_extra": b if has else None, "by_year": by_year(rows, mu), "balance_at_term_end": m(upto(te), mu) if te else None,
           "interest_saved": m(D(b["total_interest"]) - D(s["total_interest"]), mu) if has and b["status"] == "OK" else None,
           "payments_saved": len(base) - len(rows) if has and b["status"] == "OK" else None, "renewal": None, "early_ending": None, "rows": []}
    k = PER_YEAR[c["frequency"]]
    if q.get("renewal_rate"):
        total = max(1, int((D(c["amortization_months"]) * k / 12).quantize(D(1), ROUND_HALF_UP)))
        done = sum(1 for r in rows if r["due"] <= te)
        left, bal = total - done, upto(te)
        out["renewal"] = {"annual_rate": rate_str(q["renewal_rate"]), "balance": m(bal, mu), "remaining_payments": max(left, 0),
                          "regular_payment": m(level(bal, D(q["renewal_rate"]), c["compounding"], c["frequency"], left, D(c["amortization_months"]) * left / total, mu), mu)
                          if bal > 0 and left > 0 else None}
    if q.get("ending_date"):
        ed = day(q["ending_date"])
        bal = D(q["balance"]) if q.get("balance") else upto(ed)
        r, ml = rate_at(c["rates"], ed), months_between(ed, te)
        three = cents(bal * r / 4, mu)
        diff = cents(max(r - D(q["comparison_rate"]), 0) * bal * ml / 12, mu) if q.get("comparison_rate") else None
        out["early_ending"] = {"date": ed.isoformat(), "balance": m(bal, mu), "months_left": ml, "annual_rate": rate_str(r),
                               "three_months_interest": m(three, mu), "comparison_rate": rate_str(q["comparison_rate"]) if q.get("comparison_rate") else None,
                               "rate_difference": m(diff, mu), "estimate": m(max(three, diff or 0), mu)}
    if q.get("detail_year"):
        out["rows"] = [{"n": r["n"], "due_date": r["due"].isoformat(), "annual_rate": rate_str(r["rate"]), "interest": m(r["interest"], mu),
                        "principal": m(r["principal"], mu), "extra": m(r["extra"], mu), "tax": m(r["tax"], mu),
                        "total": m(r["interest"] + r["principal"] + r["extra"] + r["tax"], mu) if r["principal"] is not None else None,
                        "balance": m(r["balance"], mu)} for r in rows if r["due"].year == q["detail_year"]]
    return out


# ---------------------------------------------------------------------------------------------------------------- the household's loans
class LoanBook:
    """Accounts with signed movements (assets positive, owed negative) and the loans' contracts, payments and statements. A corrected
    transaction is simply gone; its replacement is a transaction of its own."""

    def __init__(self, L):
        self.L, self.opening, self.tx, self.loans, self.contracts, self.obs, self.links = L, {}, {}, {}, {}, [], {}

    def bal(self, acct, d):
        if acct not in self.opening or d < self.opening[acct][0]:
            return None
        o, a = self.opening[acct]
        return a + sum((t["lines"].get(acct, D(0)) for t in self.tx.values() if o < t["date"] <= d or (t["date"] == o)), D(0))

    def in_force(self, loan, d):
        c = [x for x in self.contracts.get(loan, {}).values() if day(x["effective_from"]) <= d]
        return max(c, key=lambda x: x["effective_from"]) if c else None

    def plan(self, loan, d):
        """an interest-only contract without an end is planned one year on from D (or from its start, when that is later)"""
        cs = sorted(self.contracts.get(loan, {}).values(), key=lambda x: x["effective_from"])
        out = []
        for i, c in enumerate(cs):
            nxt = day(cs[i + 1]["effective_from"]) if i + 1 < len(cs) else None
            stop = nxt
            if not nxt and c["method"] == "interest_only_daily" and not c.get("term_end"):
                x = max(d, day(c["effective_from"]))
                stop = x.replace(year=x.year + 1, day=28 if (x.month, x.day) == (2, 29) else x.day)
            out += [dict(r, contract=c) for r in schedule(c, until=stop) if not nxt or r["due"] <= nxt]
        return out

    def step(self, s):
        k = s["do"]
        if k == "opening":
            self.opening[s["account"]] = (day(s["date"]), D(s["amount"]))
        elif k == "loan":
            self.loans[s["name"]] = s
        elif k == "contract":
            self.contracts.setdefault(s["loan"], {})[s["terms"]["effective_from"]] = s["terms"]
        elif k == "withdraw":
            del self.contracts[s["loan"]][s["effective_from"]]
        elif k == "pay":
            self.pay(s)
        elif k == "post":
            self.tx[s["name"]] = {"date": day(s["date"]), "lines": {a: D(x) for a, x in s["lines"].items()}, "cats": {a: D(x) for a, x in s.get("cats", {}).items()}}
        elif k == "correct":
            del self.tx[s["journal"]]
            if "replacement" in s:
                self.step(dict(s["replacement"], do="post"))
        elif k == "observe":
            self.obs.append((s["account"], day(s["date"]), D(s["owed"])))
        elif k == "link":
            self.links[s["journal"]] = s["loan"]
        elif k != "r28_terms":
            raise ValueError(k)

    def split(self, loan, due_, on):
        """interest, regular principal and tax of the payment due on DUE_, on the balance of the day before ON"""
        c = max((x for x in self.contracts[loan].values() if day(x["effective_from"]) < due_), key=lambda x: x["effective_from"])
        row = [r for r in schedule(c, until=due_) if r["due"] == due_][0]
        acct = self.loans[loan]["account"]
        owed, prev = -self.bal(acct, on - dt.timedelta(1)), due(day(c["effective_from"]), c["frequency"], row["n"] - 1)
        if c["method"] == "interest_only_daily":
            at = lambda d: owed if self.bal(acct, d) is None else -self.bal(acct, d)                       # noqa: E731
            it, pr = cents(day_interest(at, c["rates"], prev, due_)), D(0)
        else:
            it = cents(owed * period_rate(row["rate"], c["compounding"], PER_YEAR[c["frequency"]]))
            pr = row["interest"] + row["principal"] - it if c["method"] == "level_payment" else row["principal"]
            pr = min(max(pr, D(0)), owed)
        return {"owed": owed, "rate": row["rate"], "interest": it, "principal": pr, "tax": D(c.get("tax_per_payment") or 0), "contract": c}

    def pay(self, s):
        d, amt, loan = day(s["date"]), D(s["amount"]), s["loan"]
        owed, du = -self.bal(self.loans[loan]["account"], d - dt.timedelta(1)), None
        if s.get("principal_only"):
            it, tax, reg, c = D(0), D(0), D(0), None
        else:
            dues = [r["due"] for r in self.plan(loan, d)]
            du = day(s.get("due")) or min(dues, key=lambda x: (abs((x - d).days), x))
            z = self.split(loan, du, d)
            it, tax, reg, c = z["interest"], z["tax"], z["principal"], z["contract"]
        it, tax = D(s.get("interest", it)), D(s.get("tax", tax))
        pr = amt - it - tax
        cats = {}
        if it:
            cats[c["interest_category"]] = it
        if tax:
            cats[c["tax_category"]] = tax
        lines = {s["cash"]: -amt}
        if pr:
            lines[self.loans[loan]["account"]] = pr
        self.tx[s["name"]] = {"date": d, "lines": lines, "cats": cats, "due": du, "loan": loan}
        s["_expected"] = {"due_date": du.isoformat() if du else None, "interest": m(it), "principal": m(pr), "tax": m(tax), "amount": m(amt),
                          "extra_principal": m(max(pr - reg, D(0))), "balance_before": m(owed), "balance_after": m(owed - pr),
                          "interest_source": "NONE" if s.get("principal_only") else "LENDER" if "interest" in s else "CALCULATED"}

    def paid(self, loan):
        """name -> (date, interest, principal, tax)"""
        acct, out = self.loans[loan]["account"], {}
        cs = self.contracts.get(loan, {}).values()
        ic, tc = {c["interest_category"] for c in cs}, {c.get("tax_category") for c in cs}
        for n, t in self.tx.items():
            if acct in t["lines"] or t.get("loan") == loan or self.links.get(n) == loan:
                out[n] = (t["date"], sum((v for k, v in t["cats"].items() if k in ic), D(0)), max(t["lines"].get(acct, D(0)), D(0)),
                          sum((v for k, v in t["cats"].items() if k in tc), D(0)))
        return out

    def matched(self, loan, d_):
        """due date -> payment name (the earliest payment nearest to it, at most half a period away); a prepayment, which carries no
        interest although interest is due, is no regular payment"""
        rows, out = self.plan(loan, d_), {}
        plan, free = [r["due"] for r in rows], {r["due"] for r in rows if r["interest"] == 0}
        gap = {d: (d - plan[i - 1]).days if i else 31 for i, d in enumerate(plan)}
        for n, (d, it, pr, _) in sorted(self.paid(loan).items(), key=lambda x: x[1][0]):
            if not (it > 0 or pr > 0) or (self.tx[n].get("loan") and self.tx[n]["due"] is None):
                continue
            du = self.tx[n].get("due")
            if du is None:
                near = [x for x in plan if abs((x - d).days) * 2 <= gap[x]]
                du = min(near, key=lambda x: (abs((x - d).days), x)) if near else None
            if du and (it > 0 or du in free):
                out.setdefault(du, n)
        return out

    def projection(self, loan, d):
        c, acct = self.in_force(loan, d), self.loans[loan]["account"]
        owed = -(self.bal(acct, d) or D(0))
        if not c or owed <= 0:
            return []
        rows = schedule(c)
        done = sum(1 for r in rows if r["due"] <= d)
        if c["method"] == "interest_only_daily":
            return schedule(dict(c, principal=owed), start_n=done)
        full = [r for r in rows if r["n"] == done + 1 and (r["balance"] != 0 or done == 0)] or [r for r in rows if r["n"] == done]
        p = full[0]["principal"] + (full[0]["interest"] if c["method"] == "level_payment" else 0)
        return schedule(dict(c, principal=owed, payment=p), start_n=done)

    def view(self, loan, d):
        c = self.in_force(loan, d) or min(self.contracts.get(loan, {}).values(), key=lambda x: x["effective_from"], default=None)
        if not c:
            return None
        acct, te = self.loans[loan]["account"], day(c.get("term_end"))
        known, plan, got = self.bal(acct, d), [r["due"] for r in self.plan(loan, d)], self.matched(loan, d)
        op, owed = self.opening[acct][0], -(known or D(0))
        nx = next((x for x in plan if d < x <= d + dt.timedelta(62) and x not in got), None) if owed > 0 else None
        np = None
        if nx:
            z = self.split(loan, nx, d + dt.timedelta(1))
            np = {"due_date": nx.isoformat(), "annual_rate": rate_str(z["rate"]), "interest": m(z["interest"]), "principal": m(z["principal"]),
                  "tax": m(z["tax"]), "total": m(z["interest"] + z["principal"] + z["tax"])}
        pj, y = self.projection(loan, d), [p for p in self.paid(loan).values() if p[0].year == d.year and p[0] <= d]
        last12 = [x for x in plan if op < x <= d][-12:]
        return {"next_payment": np, "not_recorded": [x.isoformat() for x in last12 if x not in got],
                "annual_rate": rate_str(rate_at(c["rates"], max(d, day(c["effective_from"])))),
                "term_end": c.get("term_end"), "days_to_term_end": (te - d).days if te else None,
                "balance_at_term_end": m(next((r["balance"] for r in reversed(pj) if r["due"] <= te), owed)) if te and pj else None,
                "payoff_date": max(r["due"] for r in pj if r["balance"] == 0).isoformat() if any(r["balance"] == 0 for r in pj) else None,
                "projection": "PAID_OFF" if known is not None and owed <= 0 else "NOT_COMPUTED" if not pj else "INTEREST_ONLY" if c["method"] == "interest_only_daily"
                else max([r["note"] for r in pj if r["note"]], default="OK"),
                "paid_in_year": {"year": d.year, "interest": m(sum((p[1] for p in y), D(0))), "principal": m(sum((p[2] for p in y), D(0))),
                                 "tax": m(sum((p[3] for p in y), D(0)))}}

    def statement(self, acct, d):
        o = [x for x in self.obs if x[0] == acct and x[1] <= d]
        if not o:
            return None
        _, at, owed = max(o, key=lambda x: x[1])
        b = self.bal(acct, at)
        return {"date": at.isoformat(), "balance": m(owed), "ledger_balance": None if b is None else m(-b), "difference": None if b is None else m(owed + b)}

    def listing(self, d):
        out = {}
        for n, l in self.loans.items():
            b = self.bal(l["account"], d)
            v = self.view(n, d)
            out[n] = {"status": "CONTRACT" if v else "SIMPLE" if l.get("simple") else "TERMS_UNVERIFIED", "balance": None if b is None else m(-b),
                      "loan": v, "statement": self.statement(l["account"], d)}
        return out

    def detail(self, loan, d, y):
        plan, paid, got = self.plan(loan, d), self.paid(loan), self.matched(loan, d)
        op, years = self.opening[self.loans[loan]["account"]][0], []
        for z in sorted({r["due"].year for r in plan} | {p[0].year for p in paid.values() if p[0] <= d}):
            r, p = [x for x in plan if x["due"].year == z], [x for x in paid.values() if x[0].year == z and x[0] <= d]
            years.append({"year": z, "planned_payments": len(r), "planned_interest": m(sum(x["interest"] for x in r)) if r else None,
                          "planned_principal": m(sum(x["principal"] for x in r)) if r else None, "planned_tax": m(sum(x["tax"] for x in r)) if r else None,
                          "planned_balance": m(r[-1]["balance"]) if r else None,
                          "paid_interest": m(sum(x[1] for x in p)) if p else None, "paid_principal": m(sum(x[2] for x in p)) if p else None,
                          "paid_tax": m(sum(x[3] for x in p)) if p else None})
        rows = []
        for r in plan:
            if r["due"].year != y:
                continue
            n = got.get(r["due"])
            rows.append({"n": r["n"], "due_date": r["due"].isoformat(), "annual_rate": rate_str(r["rate"]), "interest": m(r["interest"]),
                         "principal": m(r["principal"]), "tax": m(r["tax"]), "total": m(r["interest"] + r["principal"] + r["tax"]), "balance": m(r["balance"]),
                         "note": r["note"], "journal": n, "paid_on": paid[n][0].isoformat() if n else None,
                         "paid_interest": m(paid[n][1]) if n else None, "paid_principal": m(paid[n][2]) if n else None,
                         "state": "RECORDED" if n else "BEFORE_OPENING" if r["due"] <= op else "NOT_RECORDED" if r["due"] <= d else "PLANNED"})
        return {"by_year": years, "rows": rows}


def expected(fixture):
    import copy
    L = copy.deepcopy(fixture["loans"])
    b, cps, pays = LoanBook(L), {}, {}
    for s in L["timeline"]:
        b.step(s)
        if s["do"] == "pay":
            pays[s["name"]] = s["_expected"]
        for cp in s.get("checkpoints", []):
            d = day(cp["as_of"])
            cps[cp["name"]] = {"list": b.listing(d), "schedules": {f"{x['loan']}.{x['year']}": b.detail(x["loan"], d, x["year"]) for x in cp.get("schedules", [])}}
    return {"calculations": {n: calculate(q) for n, q in L["calculations"].items()}, "payments": pays, "checkpoints": cps}
