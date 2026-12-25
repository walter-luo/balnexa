# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Independent reference for AT-BR-S51 (BR-AST-1...3, 9131): properties with their value over time, linked loans, owners, rental result
and the net worth that follows. It replays the timeline in memory (a corrected transaction is gone, a withdrawn entry is gone)
and shares no code with db/migrations/9131."""
import calendar
import copy
import datetime as dt
from decimal import Decimal as D

from loan_reference import LoanBook, cents, day, m

ONE = dt.timedelta(1)


class PropertyBook(LoanBook):
    def __init__(self, L):
        super().__init__(L)
        self.props, self.values, self.costs, self.linked, self.assigned = {}, {}, {}, {}, {}
        self.n = 0

    def step(self, s):
        k, self.n = s["do"], self.n + 1
        if k == "property":
            self.props[s["name"]] = dict(self.props.get(s["name"], {}), **s)
        elif k == "value":
            self.values.setdefault(s["property"], {})[(day(s["valued_on"]), s["source"])] = (self.n, D(s["amount"]))
        elif k == "withdraw_value":
            del self.values[s["property"]][(day(s["valued_on"]), s["source"])]
        elif k == "cost":
            self.costs.setdefault(s["property"], {})[s["name"]] = (day(s["spent_on"]), s["kind"], D(s["amount"]))
        elif k == "withdraw_cost":
            del self.costs[s["property"]][s["name"]]
        elif k == "secure":
            self.linked[s["loan"]] = s["property"]
        elif k == "release":
            del self.linked[s["loan"]]
        elif k == "assign":
            self.assigned[s["journal"]] = s.get("property")
        elif k == "correct":
            keep = self.assigned.pop(s["journal"], "-")
            super().step(s)
            if "replacement" in s and keep != "-":
                self.assigned[s["replacement"]["name"]] = keep
        else:
            super().step(s)

    # ---- one property
    def sold(self, p, d):
        x = self.props[p]
        return bool(x.get("sale_date")) and day(x["sale_date"]) <= d

    def value(self, p, d):
        c = [(k[0], v[0], v[1], k[1]) for k, v in self.values.get(p, {}).items() if k[0] <= d]
        return None if self.sold(p, d) or not c else max(c)

    def journals(self, p):
        """name -> loan or None"""
        out = {n: None for n, x in self.assigned.items() if x == p and n in self.tx}
        for loan, x in self.linked.items():
            if x == p:
                for n in self.paid(loan):
                    if self.assigned.get(n, p) == p:
                        out[n] = loan
        return out

    def view(self, p, d, seen=None):
        if p in self.loans:
            return super().view(p, d)
        x, acct = self.props[p], self.props[p]["account"]
        book, v, sold = self.bal(acct, d), self.value(p, d), self.sold(p, d)
        spent = [a for (on, _, a) in self.costs.get(p, {}).values() if on <= d]
        cost = sum(spent) if spent else None
        counted = None if sold else v[2] if v else book
        owed, marks, loans = D(0), [], []
        for ln in sorted((n for n, y in self.linked.items() if y == p), key=lambda n: self.loans[n]["start"]):
            a = self.loans[ln]["account"]
            if a not in seen:
                marks.append("PARTIAL_SCOPE")
            elif day(self.loans[ln]["start"]) <= d:
                b = self.bal(a, d)
                loans.append([ln, m(-b)])
                owed += -b
        if sold and book != 0:
            marks.append("BOOK_AFTER_SALE")
        use = [u["use"] for u in x["uses"] if day(u["from"]) <= d]
        return {"name": x["label"], "city": x["city"], "building": x["building"], "use": None if sold or not use else use[-1],
                "sale": {"date": x["sale_date"], "price": x["sale_price"]} if sold else None,
                "value": {"amount": m(v[2]), "valued_on": v[0].isoformat(), "source": v[3]} if v else None,
                "counts_at": "SOLD" if sold else "VALUE" if v else "COST", "counted": m(counted), "book": m(book), "recorded_cost": m(cost),
                "cost_difference": None if sold or cost is None else m(cost - book),
                "change": m(v[2] - (book if cost is None else cost)) if v else None, "change_against": None if not v else "BOOK" if cost is None else "RECORDED_COST",
                "loans": loans, "owed": m(owed), "owned": None if counted is None else m(counted - owed),
                "owned_percent": m((counted - owed) * 100 / counted) if counted else None, "markers": sorted(set(marks))}

    def owners(self, p, w):
        sh, out, left = sorted(self.L["owners"][self.props[p]["account"]].items()), [], {k: None if w[k] is None else D(w[k]) for k in ("counted", "owed")}
        for i, (n, s) in enumerate(sh):
            r = {}
            for k in left:
                if left[k] is None:
                    r[k] = None
                elif i == len(sh) - 1:
                    r[k] = left[k]
                else:
                    r[k] = cents(D(w[k]) * D(s) / 100)
                    left[k] -= r[k]
            out.append([n, s, m(r["counted"]), m(r["owed"]), None if None in r.values() else m(r["counted"] - r["owed"])])
        return out

    def days(self, p, y, d):
        """days per use, one day at a time"""
        x, out = self.props[p], {}
        for i in range(366 if calendar.isleap(y) else 365):
            t = dt.date(y, 1, 1) + i * ONE
            if t > d or (x.get("sale_date") and t > day(x["sale_date"])):
                break
            u = [z["use"] for z in x["uses"] if day(z["from"]) <= t]
            if u:
                out[u[-1]] = out.get(u[-1], 0) + 1
        return out

    def rental(self, p, d, seen):
        js = {n: ln for n, ln in self.journals(p).items() if self.tx[n]["date"] <= d}
        shown = {n: ln for n, ln in js.items() if set(self.tx[n]["lines"]) <= seen}
        partial = len(shown) < len(js) or any(x == p and self.loans[n]["account"] not in seen for n, x in self.linked.items())
        years, rows = {self.tx[n]["date"].year for n in shown if self.tx[n]["cats"]}, []
        years |= {y for y in range(day(self.props[p]["uses"][0]["from"]).year, d.year + 1) if "rental" in self.days(p, y, d)}
        for y in sorted(years):
            t = {"income": D(0), "costs": D(0), "loan_interest": D(0)}
            for n, ln in shown.items():
                if self.tx[n]["date"].year == y:
                    ic = {c["interest_category"] for c in self.contracts.get(ln, {}).values()} if ln else set()
                    for c, a in self.tx[n]["cats"].items():
                        k = "income" if c in self.L["income_categories"] else "loan_interest" if c in ic else "costs"
                        t[k] += -a if k == "income" else a
            rows.append(dict({k: m(v) for k, v in t.items()}, year=y, result=m(t["income"] - t["costs"] - t["loan_interest"]), days=self.days(p, y, d)))
        return {"years": rows, "partial": partial}

    def transactions(self, p, d, y, seen):
        out = []
        for n, ln in self.journals(p).items():
            t = self.tx[n]
            if not t["cats"] and self.assigned.get(n) != p:                  # only the balance of the loan moves: nothing of the property's result
                continue
            if t["date"].year == y and t["date"] <= d and set(t["lines"]) <= seen:
                out.append([t["date"].isoformat(), n, "ASSIGNED" if self.assigned.get(n) == p else "LOAN", m(-sum(t["cats"].values())) if t["cats"] else None])
        return sorted(out)

    # ---- the household
    def totals(self, d, seen):
        w = [self.view(p, d, seen) for p in self.props if self.props[p]["account"] in seen]
        w = [x for x in w if x["counts_at"] != "SOLD"]
        return {"counted": m(sum(D(x["counted"]) for x in w)), "owed": m(sum(D(x["owed"]) for x in w)), "owned": m(sum(D(x["owned"]) for x in w)),
                "partial": any("PARTIAL_SCOPE" in x["markers"] for x in w)} if w else None

    def at_value(self, d, seen):
        """account -> value above book"""
        out = {}
        for p, x in self.props.items():
            v = self.value(p, d) if x["account"] in seen else None
            if v:
                out[x["account"]] = (v[2], v[2] - self.bal(x["account"], d), v[0].isoformat(), v[3])
        return out

    def rp01(self, d, seen):
        vals, rows = self.at_value(d, seen), {}
        for a in seen:
            v, b = vals.get(a), self.bal(a, d)
            rows[a] = [m(-b if self.L["accounts"][a]["kind"] == "loan_payable" else b), m(v[0]) if v else None, m(v[1]) if v else None, v[2] if v else None, v[3] if v else None]
        net, up = sum(self.bal(a, d) for a in seen), sum((v[1] for v in vals.values()), D(0))
        return {"rows": rows, "known_net": m(net), "market_adjustment": m(up), "net_at_valuation": m(net + up), "says_so": bool(vals)}

    def rp02(self, y0, d, seen):
        out = []
        for y in range(y0, d.year + 1):
            a, b = dt.date(y - 1, 12, 31), min(d, dt.date(y, 12, 31))
            n0, n1 = (sum(self.bal(x, z) for x in seen) for z in (a, b))
            u0, u1 = (sum((v[1] for v in self.at_value(z, seen).values()), D(0)) for z in (a, b))
            out.append([b.isoformat(), m(n0), m(n1), m(u0), m(u1), m(n1 + u1)])
        return out


def expected(fixture):
    L = copy.deepcopy(fixture["property"])
    b, out, pays = PropertyBook(L), {}, {}
    everything = set(L["accounts"])
    for s in L["timeline"]:
        b.step(s)
        for cp in s.get("checkpoints", []):
            d = day(cp["as_of"])
            for who, seen in (("all", everything), ("member", set(L["member_sees"]))):
                ps = [p for p in b.props if b.props[p]["account"] in seen]
                r = {"list": {p: b.view(p, d, seen) for p in ps}, "totals": b.totals(d, seen), "detail": {}, "rp01": b.rp01(d, seen)}
                for p in ps:
                    r["detail"][p] = {"owners": b.owners(p, r["list"][p]), "rental": b.rental(p, d, seen), "transactions": b.transactions(p, d, cp["year"], seen),
                                      "values": sorted(([k[0].isoformat(), k[1], m(v[1])] for k, v in b.values.get(p, {}).items() if k[0] <= d), reverse=True),
                                      "costs": sorted([x[0].isoformat(), x[1], m(x[2])] for x in b.costs.get(p, {}).values() if x[0] <= d)}
                if cp.get("trend"):
                    r["rp02"] = b.rp02(cp["trend"], d, seen)
                out[f"{cp['name']}.{who}"] = r
    return {"checkpoints": out}
