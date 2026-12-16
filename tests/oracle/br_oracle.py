"""Independent expected-value oracle for the AT-BR acceptance tests (BR V2.0 Draft-05 §8.1).

Pure Python, standard library only. It reads a synthetic fixture (tests/fixtures/br/*.json) and computes the expected
business projection from the accounting semantics of BR §4.2 alone. It never imports, calls or queries the code under
test. The worked values of BR §8 and §8.2 are carried in each fixture under "literal" and asserted here as well, so a
wrong oracle fails before any system result is compared.

Conventions (BR §4.2): native currencies only, exact Decimal, no tolerance; positive amounts for increases in either
assets or obligations; known net position = assets - liabilities per currency; nothing is summed across currencies.
"""
from collections import defaultdict
from decimal import Decimal
import hashlib
import json
import os

ORACLE_VERSION = "br-oracle/1.16"            # 1.1: dated item legs, transfer sides in any order, reversal of a resolution; 1.2: observations;
                                            # 1.3: currency conversion at the settlement rate, reference valuation;
                                            # 1.4: loan principal collected and repaid with an outside party;
                                            # 1.5: source-row identity of statement files (AT-BR-S21);
                                            # 1.6: receipts matched to statement rows (AT-BR-S06);
                                            # 1.7: split, refund to a split category, mortgage legs, aggregated settlement (AT-BR-S22);
                                            # 1.8: statements against an approved baseline: gap, overlap, omitted month, break,
                                            #      rows before the baseline (AT-BR-S24 statement variants);
                                            # 1.9: batch confirmation: clean set and exceptions, decisions, one version (AT-BR-INT-4);
                                            # 1.10: settlement, reference and tax FX bases, holiday, one-run override (AT-BR-S25)
                                            # 1.11: bulk intake: one outcome per file, statements put together from files,
                                            #       balance checks, OCR confirmation, transfer pairs (AT-BR-S08, S31, S32)
                                            # 1.12: identical-property average cost per taxpayer and taxable regime, maturity
                                            #       expected versus actual with evidenced interest (AT-BR-S11)
                                            # 1.13: positions per beneficial owner and the consolidated household; matched
                                            #       internal loans and paired interest eliminated on consolidation (AT-BR-S26)
                                            # 1.14: tax income of a calendar year by taxpayer, regime and character; return
                                            #       of capital reduces the pool; slips reconciled, never added (AT-BR-S27);
                                            #       allocation periods, unresolved shares, tax FX basis, duplicate slips, tax document index (AT-BR-S10)
                                            # 1.15: filing on arrival by the printed name, held when unknown or ambiguous; the
                                            #       tax package index and missing-slip list as CSV with SHA-256 (AT-BR-S36)
                                            # 1.16: saved reports: the stale reason of each dependency, revocation first, the
                                            #       saved figures before and after a backdated correction (AT-BR-S28, INT-5)
ZERO = Decimal("0")


def D(x):
    d = Decimal(str(x))
    if d != d.quantize(Decimal("0.01")) and abs(d.as_tuple().exponent) > 4:
        raise ValueError(f"amount {x} has more precision than the oracle accepts")
    return d


class Book:
    """Expected per-account native balances and economic totals for one fixture."""

    def __init__(self, fx):
        self.fx = fx
        self.kind = {k: v["kind"] for k, v in fx["accounts"].items()}
        self.cur = {k: v["currency"] for k, v in fx["accounts"].items()}
        self.bal = defaultdict(lambda: ZERO)          # asset: amount held; liability: amount owed; card credit = negative owed
        self.spend = defaultdict(lambda: ZERO)        # (currency, category) -> consumption
        self.fees = defaultdict(lambda: ZERO)         # currency -> fee expense
        self.income = defaultdict(lambda: ZERO)       # (currency, category) -> economic income
        self.movements = []                           # one entry per real economic movement
        self.unresolved_out = defaultdict(lambda: ZERO)
        self.unresolved_in = defaultdict(lambda: ZERO)
        self.open_items = {}
        self.legs = defaultdict(list)                 # item -> [(date, signed exposure delta)]: + outgoing, - incoming
        self.resolutions = {}                         # resolution id -> (item, amount, target, kind) for reversal

    def liability(self, a):
        return self.kind[a] in ("credit_card", "loan_payable")

    def _asset(self, a, delta):
        if self.liability(a):
            raise ValueError(f"{a} is not an asset account")
        self.bal[a] += delta

    def _debt(self, a, delta):
        if not self.liability(a):
            raise ValueError(f"{a} is not a liability account")
        self.bal[a] += delta

    def apply(self, e):
        t, amt = e["type"], D(e.get("amount", "0"))
        if t in ("observe", "reconcile", "refused_opening", "reference_quote", "value",   # never move the ledger (BR-ACC-7, -8)
                 "unverified_split"):                                                   # BR-IN-5: unverified stays pending
            return
        if t == "opening":
            self.bal[e["account"]] = amt                      # opening net position, never income
            return
        if t == "card_purchase":                              # + card debt, + consumption
            self._debt(e["card"], amt); self.spend[(self.cur[e["card"]], e["category"])] += amt
        elif t in ("bank_purchase", "aggregate_settlement"):  # - cash, + consumption (an aggregate is one settled movement)
            self._asset(e["account"], -amt); self.spend[(self.cur[e["account"]], e["category"])] += amt
        elif t == "split_purchase":                           # one movement; each part to its own category, nothing left over
            parts = [(p["category"], D(p["amount"])) for p in e["parts"]]
            amt = sum((x for _, x in parts), ZERO)
            if "amount" in e and D(e["amount"]) != amt:
                raise ValueError("split parts do not add up to the settled amount")
            self._asset(e["account"], -amt)
            for c, x in parts:
                self.spend[(self.cur[e["account"]], c)] += x
        elif t == "mortgage_payment":                         # principal reduces the debt; interest and fee are expenses
            pr, it_, fe = D(e["principal"]), D(e["interest"]), D(e["fee"])
            amt = pr + it_ + fe
            if "amount" in e and D(e["amount"]) != amt:
                raise ValueError("mortgage legs do not add up to the payment")
            self._asset(e["account"], -amt); self._debt(e["loan"], -pr)
            self.spend[(self.cur[e["account"]], e["interest_category"])] += it_
            self.fees[self.cur[e["account"]]] += fe
        elif t == "card_repayment":                           # - bank, - card debt; never spending
            self._asset(e["from"], -amt); self._debt(e["card"], -amt)
        elif t == "internal_transfer":                        # -/+ ; fee is a separate spending line
            self._asset(e["from"], -amt); self._asset(e["to"], amt)
            fee = D(e.get("fee", "0"))
            if fee:
                self._asset(e["from"], -fee); self.fees[self.cur[e["from"]]] += fee
        elif t == "card_refund":                              # - card debt (may become a credit), - original category
            self._debt(e["card"], -amt); self.spend[(self.cur[e["card"]], e["category"])] -= amt
        elif t == "bank_refund":                              # + cash, - original category
            self._asset(e["account"], amt); self.spend[(self.cur[e["account"]], e["category"])] -= amt
        elif t == "fx_conversion":                            # native amounts kept: - from, + settlement; the fee is spending
            x, y = D(e["from_amount"]), D(e["to_amount"])
            if (x * D(e["settlement_rate"])).quantize(Decimal("0.01")) != y:
                raise ValueError("settlement amount does not equal from_amount x settlement_rate")
            self._asset(e["from"], -x); self._asset(e["to"], y)
            fee = D(e.get("fee", "0"))
            if fee:
                self._asset(e["to"], -fee); self.fees[self.cur[e["to"]]] += fee
            amt = x
        elif t == "loan_collected":                           # + cash, - receivable; never income, never an internal transfer
            self._asset(e["account"], amt); self._asset(e["receivable"], -amt)
        elif t == "loan_repaid":                              # - cash, - amount owed; never spending
            self._asset(e["account"], -amt); self._debt(e["payable"], -amt)
        elif t == "income":                                   # + net cash, + gross income when evidenced
            self._asset(e["account"], amt); self.income[(self.cur[e["account"]], e["category"])] += amt
        elif t in ("unexplained_out", "transit_out"):          # actual asset movement; gross outflow tracked outside positions
            self._asset(e["account"], -amt); self.unresolved_out[self.cur[e["account"]]] += amt
            self.open_items[e["item"]] = {"direction": "out", "currency": self.cur[e["account"]], "open": amt, "date": e["date"]}
            self.legs[e["item"]].append((e["date"], amt))
        elif t in ("unexplained_in", "transit_in"):            # transit_*: first side of a household transfer, partner not loaded
            self._asset(e["account"], amt); self.unresolved_in[self.cur[e["account"]]] += amt
            self.open_items[e["item"]] = {"direction": "in", "currency": self.cur[e["account"]], "open": amt, "date": e["date"]}
            self.legs[e["item"]].append((e["date"], -amt))
        elif t in ("resolve_transfer", "transit_second"):      # newly recognized leg only; one economic event, no second movement
            it = self.open_items[e["item"]]; self._take(it, amt)
            acct = e["to"] if it["direction"] == "out" else e["from"]
            self._asset(acct, amt if it["direction"] == "out" else -amt)
            self._leg(e, it, amt)
            self.resolutions[e.get("resolution", e["item"] + "@" + e["date"])] = (e["item"], amt, acct, "account")
        elif t == "resolve_consumption":
            it = self.open_items[e["item"]]; self._take(it, amt)
            self.spend[(it["currency"], e["category"])] += amt
            self._leg(e, it, amt)
            self.resolutions[e.get("resolution", e["item"] + "@" + e["date"])] = (e["item"], amt, (it["currency"], e["category"]), "consumption")
        elif t == "reverse_resolution":                       # the resolution is undone; the original stays in history
            item, amt, target, k = self.resolutions.pop(e["resolution"])
            it = self.open_items[item]
            it["open"] += amt
            (self.unresolved_out if it["direction"] == "out" else self.unresolved_in)[it["currency"]] += amt
            if k == "account":
                self._asset(target, -amt if it["direction"] == "out" else amt)
            else:
                self.spend[target] -= amt
            self.legs[item].append((e["date"], amt if it["direction"] == "out" else -amt))
        else:
            raise ValueError(f"event type {t} is not modelled by {ORACLE_VERSION}")
        if e.get("movement", True):
            self.movements.append({"type": t, "date": e.get("date"), "amount": str(amt)})

    def _leg(self, e, it, amt):
        self.legs[e["item"]].append((e["date"], -amt if it["direction"] == "out" else amt))

    def items_at(self, d):
        """Open items read by date (a side dated after d does not exist yet at d): item -> direction, open amount, age."""
        out = {}
        for item, legs in sorted(self.legs.items()):
            x = sum((v for (dd, v) in legs if dd <= d), ZERO)
            if x:
                opened = min(dd for (dd, _) in legs if dd <= d)
                out[item] = {"direction": "out" if x > 0 else "in", "open": f"{abs(x):.2f}",
                             "age_days": (_date(d) - _date(opened)).days}
        return out

    def _take(self, it, amt):
        if amt > it["open"]:
            raise ValueError("resolution larger than the open amount")
        it["open"] -= amt
        (self.unresolved_out if it["direction"] == "out" else self.unresolved_in)[it["currency"]] -= amt

    # ---- projections (strings with two decimals so they compare exactly with fixture literals)
    def projection(self):
        curs = sorted(set(self.cur.values()))
        out = {"balances": {a: f"{self.bal[a]:.2f}" for a in sorted(self.kind)}, "by_currency": {}}
        for c in curs:
            assets = sum((self.bal[a] for a in self.kind if self.cur[a] == c and not self.liability(a)), ZERO)
            owed = sum((self.bal[a] for a in self.kind if self.cur[a] == c and self.liability(a)), ZERO)
            card_credit = sum((-self.bal[a] for a in self.kind if self.cur[a] == c and self.liability(a) and self.bal[a] < 0), ZERO)
            liabilities = owed + card_credit                  # a credit balance on a card is an asset, not negative debt
            assets += card_credit
            consumption = sum((v for (cc, _), v in self.spend.items() if cc == c), ZERO)
            fee = self.fees[c]
            out_ = self.unresolved_out[c]; in_ = self.unresolved_in[c]
            known = assets - liabilities
            out["by_currency"][c] = {
                "assets": f"{assets:.2f}", "liabilities": f"{liabilities:.2f}", "known_net": f"{known:.2f}",
                "consumption": f"{consumption:.2f}", "fee_expense": f"{fee:.2f}", "total_expense": f"{consumption + fee:.2f}",
                "income": f"{sum((v for (cc, _), v in self.income.items() if cc == c), ZERO):.2f}",
                "unresolved_out": f"{out_:.2f}", "unresolved_in": f"{in_:.2f}",
                "signed_clearing": f"{out_ - in_:.2f}", "provisional_net": f"{known + out_ - in_:.2f}"}
        out["spend_by_category"] = {f"{c}:{k}": f"{v:.2f}" for (c, k), v in sorted(self.spend.items())}
        out["movement_count"] = len(self.movements)
        return out


def expected(fixture):
    """Run every event of the fixture; return the final projection and, when the fixture names checkpoints, the
    projection after each named step."""
    b = Book(fixture)
    steps = {}
    cut = fixture.get("cutoffs", [])
    for e in fixture["events"]:
        b.apply(e)
        if "checkpoint" in e:
            steps[e["checkpoint"]] = b.projection()
            steps[e["checkpoint"]]["items"] = {d: b.items_at(d) for d in [fixture.get("as_of", "9999-12-31")] + cut}
    fin = b.projection()
    fin["items"] = {d: b.items_at(d) for d in [fixture.get("as_of", "9999-12-31")] + cut}
    out = {"final": fin, "steps": steps}
    if any(e["type"] == "reconcile" for e in fixture["events"]):
        out["recon"] = reconciliation(fixture)
    if any(e["type"] == "value" for e in fixture["events"]):
        out["valuation"] = valuations(fixture)
    if "files" in fixture:
        out["intake"] = intake(fixture)
    if "receipt_steps" in fixture:
        out["receipts"] = receipts(fixture)
    if "allocation_steps" in fixture:
        out["allocation"] = allocations(fixture)
    if "statement_steps" in fixture:
        out["statements"] = statement_recon(fixture)
    if "batch" in fixture:
        out["batch"] = batch_confirmation(fixture)
    if "fx" in fixture:
        out["fx"] = fx_contexts(fixture)
    if "intake" in fixture:
        out["intake"] = bulk_intake(fixture, fixture["intake"])
    if "tax_pool" in fixture:
        out["tax_pool"] = tax_pools(fixture)
    if "tax_income" in fixture:
        out["tax_income"] = tax_income(fixture)
        if fixture["tax_income"].get("ai_view"):
            out["tax_income_ai"] = tax_income(fixture, fixture["tax_income"]["ai_view"])
        for yy in fixture["tax_income"].get("other_years", []):
            out[f"tax_income_{yy}"] = tax_income(fixture, year=yy)
        if fixture["tax_income"].get("documents"):
            out["tax_documents"] = tax_documents(fixture)
            if fixture["tax_income"].get("ai_view"):
                out["tax_documents_ai"] = tax_documents(fixture, fixture["tax_income"]["ai_view"])
    if "tax_filing" in fixture:
        out["tax_filing"] = tax_filing(fixture)
    if "saved_reports" in fixture:
        out["saved_reports"] = saved_reports(fixture)
    if "int5" in fixture:
        out["int5"] = historical_replay(fixture)
    if "ownership_view" in fixture:
        out["ownership"] = ownership_view(fixture)
        out["ownership_ai"] = ownership_view(fixture, fixture["ownership_view"]["ai_view"])
    if "variants" in fixture:
        out["s32"] = {}
        for vn, vx in sorted(fixture["variants"].items()):
            out["s32"][vn] = bulk_intake(fixture, vx["intake"], confirm=False)
            if vx["intake"].get("ocr_confirm"):
                out["s32"][vn + "_confirmed"] = bulk_intake(fixture, vx["intake"], confirm=True)
    return out


def _get(tree, path):
    for p in path.split("."):
        tree = tree[p]
    return tree


def check_literals(fixture, exp):
    """Assert the BR worked values the fixture carries under "literal": {"<path>": "<value>"}. Returns the list of
    failures (empty when the oracle reproduces the requirement text)."""
    bad = []
    for path, want in sorted(fixture.get("literal", {}).items()):
        got = _get(exp, path)
        if str(got) != str(want):
            bad.append(f"{path}: oracle {got} != literal {want}")
    return bad


def load(path):
    with open(path, "rb") as f:
        raw = f.read()
    return json.loads(raw), hashlib.sha256(raw).hexdigest()


def _date(x):
    from datetime import date
    return date.fromisoformat(x)


# ---- BR-ACC-8 opening baseline and observations (AT-BR-S24) ----
LEDGER_EVENTS = ("opening", "income", "bank_purchase", "internal_transfer", "card_purchase", "card_repayment", "fx_conversion")


def reconciliation(fixture):
    """Expected result of every "reconcile" event: an observation is compared with the ledger at the same cutoff and in the
    same native currency. No approved baseline -> no_opening ("cannot reconcile", never zero); equal -> matched; otherwise
    difference_open with difference = observed - ledger. Every other observation of the same account and instant with a
    different amount is a conflict, and both are kept. Nothing here ever creates an adjustment."""
    out, seen, obs = {}, [], {}
    for e in fixture["events"]:
        t = e["type"]
        if t in LEDGER_EVENTS:
            seen.append(e)
        elif t == "observe":
            obs[e["name"]] = e
        elif t == "reconcile":
            o = obs[e["observation"]]
            b = Book(fixture)
            for x in seen:
                if x["date"] <= o["at"]:
                    b.apply(x)
            opened = any(x["type"] == "opening" and x["account"] == o["account"] and x["date"] <= o["at"] for x in seen)
            others = sorted(n for n, x in obs.items() if n != o["name"] and x["account"] == o["account"] and x["at"] == o["at"]
                            and D(x["amount"]) != D(o["amount"]))
            if not opened:
                r = {"state": "no_opening", "ledger": None, "difference": None}
            else:
                led = b.bal[o["account"]]
                diff = D(o["amount"]) - led
                r = {"state": "matched" if diff == 0 else "difference_open", "ledger": f"{led:.2f}",
                     "difference": None if diff == 0 else f"{diff:.2f}"}
            out[e["name"]] = dict(r, observed=f"{D(o['amount']):.2f}", conflicts=others, adjustments=0)
    return out


# ---- BR-ACC-7 valuation (AT-BR-S05) ----
def valuations(fixture):
    """Expected result of every "value" event: the known native position of one currency at a date, valued at the latest
    reference quote on or before that date (a settlement rate is never a valuation of another day's position). The value is
    the native amount x rate, rounded half-even to the cent; it is a report figure and never a journal."""
    out, seen, quotes = {}, [], []
    for e in fixture["events"]:
        t = e["type"]
        if t in LEDGER_EVENTS:
            seen.append(e)
        elif t == "reference_quote":
            quotes.append(e)
        elif t == "value":
            b = Book(fixture)
            for x in seen:
                if x["date"] <= e["at"]:
                    b.apply(x)
            known = sum((b.bal[a] for a in b.kind if b.cur[a] == e["currency"] and not b.liability(a)), ZERO) - \
                sum((b.bal[a] for a in b.kind if b.cur[a] == e["currency"] and b.liability(a)), ZERO)
            q = max((x for x in quotes if x["base"] == e["currency"] and x["quote"] == e["reporting"] and x["as_of"] <= e["at"]),
                    key=lambda x: x["as_of"], default=None)
            from decimal import ROUND_HALF_EVEN
            out[e["name"]] = {"known_net": f"{known:.2f}", "rate": q and q["rate"], "rate_date": q and q["as_of"],
                              "rate_quality": "REFERENCE" if q else "MISSING", "rate_source": q and q["source"],
                              "value": f"{(known * D(q['rate'])).quantize(Decimal('0.01'), rounding=ROUND_HALF_EVEN):.2f}" if q else None}
    return out


def oracle_sha256():
    with open(os.path.abspath(__file__), "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


# ---- BR-ACC-2 / BR-ACC-3 account identity (AT-BR-S07a…d) ----
def valid_last4(x):
    return isinstance(x, str) and len(x) == 4 and all(c.isdigit() or ("A" <= c <= "Z") for c in x) and any(c.isdigit() for c in x)


def resolve(fixture, query):
    """Expected resolution of one source reference against the fixture's accounts: ("MATCHED", name), ("AMBIGUOUS", None),
    ("NO_MATCH", None) or ("INVALID_REFERENCE", None). Institution + currency + last four select candidates (never unique);
    replacement and supplementary references belong to the same logical account; cash resolves only by managed reference."""
    managed = query.get("managed_reference")
    if managed is None and (not query.get("institution") or not valid_last4(query.get("last4"))):
        return ("INVALID_REFERENCE", None)
    hits = []
    for name, a in sorted(fixture["accounts"].items()):
        if query["currency"] not in a["currencies"]:
            continue
        if managed is not None:
            if a.get("managed_reference") == managed and a.get("institution") == query.get("institution"):
                hits.append(name)
        elif a.get("institution") == query["institution"] and query["last4"] in a.get("references", []):
            hits.append(name)
    if not hits:
        return ("NO_MATCH", None)
    if len(hits) > 1:
        return ("AMBIGUOUS", None)
    return ("MATCHED", hits[0])


# ---- BR-IN-5 / BR-ACC-5 source-row identity of statement files (AT-BR-S21) ----
def _norm(text):
    return " ".join(text.split()).lower()


def row_identities(account, rows):
    """A supported row id identifies a row by itself (with account, date and amount). A row without one is identified
    only by its printed facts and its occurrence among identical rows of the same file."""
    seen, out = defaultdict(int), []
    for r in rows:
        if r.get("row_id"):
            out.append(("id", account, r["date"], str(D(r["amount"])), r["row_id"]))
        else:
            k = (account, r["date"], str(D(r["amount"])), _norm(r["description"]))
            seen[k] += 1
            out.append(("text",) + k + (seen[k],))
    return out


def intake(fixture):
    """Expected outcome of each statement file in order: "posted" adds one movement per row; "duplicate" (every row
    already recorded: the same file again or a re-export of identified rows) adds zero; "review" (a row whose identity
    cannot be told from a recorded one, in a file that is not a plain repeat) adds zero automatically and keeps every
    row for review. Returns per-file outcomes, the movement count and the balance after each file."""
    known, files, n, bal = set(), {}, 0, defaultdict(lambda: ZERO)
    for f in fixture["files"]:
        ids = row_identities(f["account"], f["rows"])
        hit = [i for i in ids if i in known]
        if hit and len(hit) == len(ids):
            outcome, added = "duplicate", 0
        elif hit:
            outcome, added = "review", 0
        else:
            outcome, added = "posted", len(ids)
            known.update(ids)
            bal[f["account"]] += sum((D(r["amount"]) for r in f["rows"]), ZERO)
        n += added
        files[f["name"]] = {"outcome": outcome, "added": added, "rows_kept": len(f["rows"]),
                            "closing_consistent": str(D(f["opening"]) + sum((D(r["amount"]) for r in f["rows"]), ZERO) == D(f["closing"]))}
    return {"files": files, "movements": n, "net_change": {a: f"{v:.2f}" for a, v in sorted(bal.items())}}


# ---- BR-IN-5 receipts and statement rows (AT-BR-S06) ----
RECEIPT_WINDOW_DAYS = 7                       # BR "configured window"; the statement posts 0..7 days after the purchase


def receipts(fixture):
    """One economic movement per purchase. A receipt posted before its statement becomes the journal the statement line
    names; a receipt after its statement joins the one posted row of the same amount inside the window; an unexplained
    amount difference, another currency or a date beyond the window is held, never a second debit and never an overwrite.
    A receipt while its statement is still a draft waits and joins the row once the statement is posted."""
    from datetime import timedelta
    acc = fixture["accounts"]
    rows = defaultdict(list)          # account -> posted statement rows {date, amount, receipt}
    stmts = {}                        # name -> statement step, with its state
    rec, moves = {}, defaultdict(int)
    bal = {a: D(fixture["openings"][a]) for a in acc}

    def covered(a, d, state):
        return any(s["account"] == a and s["state"] == state and s["period_from"] <= d <= s["period_to"] for s in stmts.values())

    def settle(name):
        r = rec[name]
        a, d, amt = r["account"], _date(r["date"]), D(r["amount"])
        hi = (d + timedelta(days=RECEIPT_WINDOW_DAYS)).isoformat()
        if r["currency"] != acc[a]["currency"]:
            return r.update(state="held", hold_reason="CURRENCY")
        same = [x for x in rows[a] if x["amount"] == -amt and r["date"] <= x["date"] <= hi and x["receipt"] is None]
        other = [x for x in rows[a] if x["amount"] < 0 and x["amount"] != -amt and r["date"] <= x["date"] <= hi and x["receipt"] is None]
        late = [x for x in rows[a] if x["amount"] == -amt and x["date"] > hi]
        if len(same) == 1:
            same[0]["receipt"] = name
            return r.update(state="linked", hold_reason=None, transaction_date=same[0]["date"], statement_posting_date=same[0]["date"])
        if len(same) > 1:
            return r.update(state="held", hold_reason="AMBIGUOUS")
        if other:
            return r.update(state="held", hold_reason="AMOUNT")
        if late:
            return r.update(state="held", hold_reason="DATE_WINDOW")
        if covered(a, r["date"], "posted"):
            return r.update(state="held", hold_reason="NOT_ON_STATEMENT")
        if covered(a, r["date"], "pending"):
            return r.update(state="waiting", hold_reason=None)
        moves[a] += 1
        bal[a] -= amt
        r.update(state="posted", hold_reason=None, transaction_date=r["date"], statement_posting_date=None)

    def post(sname):
        s = stmts[sname]
        s["state"] = "posted"
        for x in s["rows"]:
            row = {"date": x["date"], "amount": D(x["amount"]), "receipt": x.get("matches")}
            rows[s["account"]].append(row)
            if x.get("matches"):                               # the line names the receipt's journal: nothing new posts
                rec[x["matches"]]["statement_posting_date"] = x["date"]
            else:
                moves[s["account"]] += 1
                bal[s["account"]] += D(x["amount"])

    for st in fixture["receipt_steps"]:
        t = st["type"]
        if t == "receipt":
            rec[st["name"]] = dict(st)
            settle(st["name"])
        elif t == "statement":
            stmts[st["name"]] = dict(st, state="pending")
            if st.get("post", True):
                post(st["name"])
        elif t == "approve":
            post(st["statement"])
        elif t == "match":
            settle(st["receipt"])
        else:
            raise ValueError(f"receipt step {t} is not modelled by {ORACLE_VERSION}")
    out = {n: {"state": r["state"], "hold_reason": r.get("hold_reason"), "transaction_date": r.get("transaction_date"),
               "statement_posting_date": r.get("statement_posting_date"), "category": r["category"], "note": r.get("note"),
               "photo_sha256": r.get("photo_sha256")} for n, r in rec.items()}
    return {"receipts": out, "movements": dict(sorted(moves.items())), "balances": {a: f"{v:.2f}" for a, v in sorted(bal.items())}}


# ---- BR-IN-5 aggregated settlement (AT-BR-S22) ----
def allocations(fixture):
    """Receipts allocated to one settled statement row: a reservation needs two or more open receipts whose total is the
    row amount exactly (no residual on the settled leg); the per-row history admits only reserve, then release or link;
    a released reservation may be reserved again; a linked row is final. Returns the ordered history, the refusals in
    order, and each receipt's final state."""
    row = {r["name"]: D(r["amount"]) for r in fixture["allocation_rows"]}
    rec = {r["name"]: {"amount": D(r["amount"]), "state": "held"} for r in fixture["allocation_receipts"]}
    hist, refused, cur = defaultdict(list), [], {}
    for st in fixture["allocation_steps"]:
        t, rw = st["type"], st["row"]
        last = hist[rw][-1] if hist[rw] else None
        if t == "reserve":
            ok_state = all(rec[n]["state"] == "held" for n in st["receipts"]) and len(set(st["receipts"])) >= 2
            if last in ("reserved", "linked") or not ok_state:
                refused.append(f"{rw}:reserve:transition"); continue
            if sum((rec[n]["amount"] for n in st["receipts"]), ZERO) != row[rw]:
                refused.append(f"{rw}:reserve:total"); continue
            hist[rw].append("reserved"); cur[rw] = list(st["receipts"])
            for n in st["receipts"]:
                rec[n]["state"] = "reserved"
        elif t in ("release", "link"):
            if last != "reserved":
                refused.append(f"{rw}:{t}:transition"); continue
            hist[rw].append("released" if t == "release" else "linked")
            for n in cur[rw]:
                rec[n]["state"] = "held" if t == "release" else "linked"
        else:
            raise ValueError(f"allocation step {t} is not modelled by {ORACLE_VERSION}")
    return {"history": {k: list(v) for k, v in hist.items()}, "refused": refused,
            "receipt_state": {n: r["state"] for n, r in sorted(rec.items())},
            "allocated": {k: f"{row[k]:.2f}" for k in hist if hist[k] and hist[k][-1] == "linked"}}


# ---- BR-ACC-8 statements against an approved baseline (AT-BR-S24 statement variants) ----
def statement_recon(fixture):
    """Statements of one or more accounts, each with an Owner-approved baseline (date, amount). A statement is accepted
    only when its rows add up (opening + rows = closing), no row falls before the baseline, its period overlaps no
    accepted statement of the account and its opening equals the closing of the nearest earlier accepted statement
    (a skipped period with equal balances is accepted with a gap finding; unequal balances are a break and held).
    Reconciling an accepted statement compares the ledger (baseline + accepted rows up to the period end) with the
    printed closing: "incomplete_history" when any day after the baseline up to the period end is not covered by an
    accepted statement, else "matched" or "difference_open". Nothing ever posts an adjustment."""
    from datetime import timedelta
    base = {a: (_date(b["date"]), D(b["amount"])) for a, b in fixture["baselines"].items()}
    acc, out, rows = defaultdict(list), {}, defaultdict(list)
    for st in fixture["statement_steps"]:
        a, f, t = st["account"], _date(st["period_from"]), _date(st["period_to"])
        op, cl = D(st["opening"]), D(st["closing"])
        net = sum((D(r["amount"]) for r in st["rows"]), ZERO)
        prev = max((x for x in acc[a] if x["to"] < f), key=lambda x: x["to"], default=None)
        holds, finding = [], None
        if op + net != cl:
            holds.append("BALANCE_CHAIN")
        if any(x["from"] <= t and f <= x["to"] for x in acc[a]):
            holds.append("COVERAGE")
        if any(_date(r["date"]) <= base[a][0] for r in st["rows"]):
            holds.append("BEFORE_OPENING")
        if prev is not None and prev["closing"] != op:
            holds.append("BALANCE_BREAK")
        elif prev is not None and prev["to"] + timedelta(days=1) < f:
            finding = "GAP"
        if holds:
            out[st["name"]] = {"accepted": False, "holds": sorted(holds), "movements": 0, "adjustments": 0}
            continue
        acc[a].append({"from": f, "to": t, "closing": cl})
        rows[a] += [(_date(r["date"]), D(r["amount"])) for r in st["rows"]]
        out[st["name"]] = {"accepted": True, "holds": [], "finding": finding, "movements": len(st["rows"]), "adjustments": 0}
    for st in fixture["statement_steps"]:
        r = out[st["name"]]
        if not r["accepted"]:
            continue
        a, t = st["account"], _date(st["period_to"])
        d0, amt = base[a]
        ledger = amt + sum((x for d, x in rows[a] if d <= t), ZERO)
        day, covered = d0 + timedelta(days=1), True
        while day <= t:
            if not any(x["from"] <= day <= x["to"] for x in acc[a]):
                covered = False
                break
            day += timedelta(days=1)
        diff = D(st["closing"]) - ledger
        r.update(ledger=f"{ledger:.2f}", difference=f"{diff:.2f}",
                 state="incomplete_history" if not covered else "matched" if diff == 0 else "difference_open")
    gaps = {}                         # uncovered days after the baseline up to the last accepted statement (later days are not due)
    for a, (d0, _) in base.items():
        g, day = [], d0 + timedelta(days=1)
        end = max((x["to"] for x in acc[a]), default=d0)
        while day <= end:
            if not any(x["from"] <= day <= x["to"] for x in acc[a]):
                s0 = day
                while day <= end and not any(x["from"] <= day <= x["to"] for x in acc[a]):
                    day += timedelta(days=1)
                g.append(f"{s0.isoformat()}..{(day - timedelta(days=1)).isoformat()}")
            else:
                day += timedelta(days=1)
        gaps[a] = g
    return {"statements": out, "coverage_gaps": gaps}


def batch_confirmation(fixture):
    """BR-AI-1 / BR-INT-4 (AT-BR-INT-4). A batch of consecutive statements of one account, all submitted before any is
    approved. A statement is an exception when its rows do not add up (BALANCE_CHAIN), when a row is marked for review
    (REVIEW_QUEUE), or when its opening is not the closing of the statement before it (BALANCE_BREAK); every other
    statement is clean. The approver decides the clean set once and each exception once ("approve" after review, or
    "reject"), so the decisions are 1 + number of exceptions. The clean set becomes visible at one ledger version:
    nothing of it before, all of it after. Balances: baseline + the rows of every accepted statement."""
    bt = fixture["batch"]
    a = bt["account"]
    base = D(fixture["baselines"][a]["amount"])
    clean, exc, prev = [], {}, None
    for st in bt["statements"]:
        net = sum((D(r["amount"]) for r in st["rows"]), ZERO)
        holds = []
        if D(st["opening"]) + net != D(st["closing"]):
            holds.append("BALANCE_CHAIN")
        if any(r.get("needs_review") for r in st["rows"]):
            holds.append("REVIEW_QUEUE")
        if prev is not None and D(prev["closing"]) != D(st["opening"]):
            holds.append("BALANCE_BREAK")
        prev = st
        (exc.__setitem__(st["name"], sorted(holds)) if holds else clean.append(st["name"]))
    rows = {st["name"]: st["rows"] for st in bt["statements"]}
    after_set = base + sum((D(r["amount"]) for n in clean for r in rows[n]), ZERO)
    approved = [n for n, d in bt["exception_decisions"].items() if d == "approve"]
    final = after_set + sum((D(r["amount"]) for n in approved for r in rows[n]), ZERO)
    return {"clean": clean, "exceptions": exc, "clean_count": len(clean), "exception_count": len(exc),
            "decisions": {"set_approvals": 1, "exception_decisions": len(exc), "total": 1 + len(exc)},
            "set_activation_versions": 1, "visible_before_set": f"{base:.2f}",
            "balance_after_set": f"{after_set:.2f}", "movements_after_set": sum(len(rows[n]) for n in clean),
            "balance_final": f"{final:.2f}", "movements_final": sum(len(rows[n]) for n in clean + approved)}


def fx_contexts(fixture):
    """BR-ACC-7 (AT-BR-S25). Three bases of one pair are kept apart, never mixed: settlement (an evidenced rate of that exact
    date), reference (the newest reference quote on or before the date) and tax (a tax-basis rate of that exact date).
    Each converts the amount on its own and names its rate date, basis and source. A quote recorded MISSING for an exact
    date (a holiday) leaves every basis of that date flagged MISSING with no amount; nothing is filled from another day.
    A valuation run with an authorized override uses the override for that run only and keeps the original basis rate,
    the actor and the reason; the next run without an override is back on the basis rate."""
    from decimal import ROUND_HALF_EVEN
    fxs = fixture["fx"]
    minor = {c: D(1).scaleb(-n) for c, n in fxs["minor_units"].items()}
    quotes = fxs["quotes"]

    def basis(b, c, d, kind):
        if any(q["quality"] == "MISSING" and q["as_of"] == d and {q["base"], q["quote"]} == {b, c} for q in quotes):
            return None
        want = {"settlement": "EVIDENCED_SETTLEMENT", "tax": "TAX", "reference": "REFERENCE"}[kind]
        cand = [q for q in quotes if q["quality"] == want and q["base"] == b and q["quote"] == c
                and (q["as_of"] == d if kind != "reference" else q["as_of"] <= d)]
        return max(cand, key=lambda q: q["as_of"], default=None)

    out = {}
    for name, qy in fxs["queries"].items():
        r = {}
        for kind in ("settlement", "reference", "tax"):
            q = basis(qy["base"], qy["quote"], qy["date"], kind)
            r[kind] = {"rate": None, "amount": None, "rate_date": None, "source": None, "quality": "MISSING"} if q is None else {
                "rate": str(D(q["rate"]).normalize()), "rate_date": q["as_of"], "source": q["source"], "quality": q["quality"],
                "amount": f"{(D(qy['amount']) * D(q['rate'])).quantize(minor[qy['quote']], ROUND_HALF_EVEN)}"}
        out[name] = r
    runs = {}
    for run in fxs["runs"]:
        q = basis(run["base"], run["quote"], run["date"], run["basis"])
        rate = D(run["override_rate"]) if run.get("override_rate") else (D(q["rate"]) if q else None)
        runs[run["name"]] = ({"result": None if rate is None else f"{(D(run['amount']) * rate).quantize(minor[run['quote']], ROUND_HALF_EVEN)}",
                     "original_rate": None if q is None else str(D(q["rate"]).normalize()),
                     "override_rate": run.get("override_rate"), "reason": run.get("reason")})
    return {"queries": out, "runs": runs}


def tax_pools(fixture):
    """BR-INV-2 / BR-INV-1 (AT-BR-S11). Identical property is pooled per taxpayer (the account's tax allocation, for its
    share) and instrument, only in the taxable regime, at average cost: an acquisition adds units and cost; a disposal
    consumes cost x units / units held and gains its capital proceeds (proceeds less the interest they include) minus that
    cost. Another taxpayer has its own pool; a registered regime is outside the pools. A superseded disposal is replaced
    by the one that supersedes it. Market value = units held x the latest price on or before as_of; no price, or no cost,
    leaves the dependent figures unknown (None), never 0. Per account (economic view) a sale consumes the cost of its own
    lot pro rata. A maturity compares the first expected proceeds with the confirmed proceeds; the difference less the
    evidenced interest is unexplained."""
    from decimal import ROUND_HALF_EVEN
    tp = fixture["tax_pool"]
    cent = D("0.01")
    m = lambda x: None if x is None else f"{x.quantize(cent, ROUND_HALF_EVEN)}"  # noqa: E731
    lots = {l["name"]: l for l in tp["lots"]}
    superseded = {d["supersedes"] for d in tp["disposals"] if d.get("supersedes")}
    live = [d for d in tp["disposals"] if d["name"] not in superseded]
    cut = tp.get("replay_before")

    def pools(disposals):
        ev = []
        for l in tp["lots"]:
            ev.append((l["date"], 0, l["name"], "acq", l))
        for d in disposals:
            ev.append((d["date"], 1, d["name"], "disp", d))
        ev.sort(key=lambda e: (e[0], e[1], e[2]))
        out, outside = {}, defaultdict(lambda: ZERO)
        for date, _, _, k, e in ev:
            lot = lots[e["lot"]] if k == "disp" else e
            acct, ins = lot["account"], lot["instrument"]
            sign = 1 if k == "acq" else -1
            alloc = tp["allocations"].get(acct)
            regime = tp["regimes"].get(acct)
            if not alloc:
                outside[(acct, ins, "TAX_ALLOCATION_UNKNOWN")] += sign * D(e["units"]); continue
            if regime != "taxable":
                outside[(acct, ins, "REGIME_UNKNOWN" if regime is None else "NOT_TAXABLE_REGIME:" + regime)] += sign * D(e["units"]); continue
            for party, share in alloc.items():
                f = D(share) / 100
                p = out.setdefault(f"{party}|{ins}", {"units": ZERO, "acb": ZERO, "cost_unknown": False, "consumed": ZERO,
                                                       "gain_confirmed": ZERO, "gain_estimated": ZERO, "income": ZERO,
                                                       "accounts": set()})
                p["accounts"].add(acct)
                u = D(e["units"]) * f
                if k == "acq":
                    if e["cost"] is None:
                        p["cost_unknown"] = True
                    else:
                        p["acb"] += D(e["cost"]) * f
                    p["units"] += u
                else:
                    cap = (D(e["proceeds"]) - D(e.get("income_component") or "0")) * f
                    cons = p["acb"] * u / p["units"]
                    p["consumed"] += cons
                    p["gain_confirmed" if e["quality"] == "CONFIRMED" else "gain_estimated"] += cap - cons
                    p["income"] += D(e.get("income_component") or "0") * f
                    p["units"] -= u
                    p["acb"] -= cons
        res = {}
        for key, p in out.items():
            ins = key.split("|")[1]
            price = max((x for x in tp["prices"] if x["instrument"] == ins and x["date"] <= fixture["as_of"]),
                        key=lambda x: x["date"], default=None)
            mv = ZERO if p["units"] == 0 else (None if price is None else p["units"] * D(price["price"]))
            known = not p["cost_unknown"]
            res[key] = {"units_held": f"{p['units'].normalize():f}",
                        "adjusted_cost_base": m(p["acb"]) if known else None,
                        "cost_consumed": m(p["consumed"]) if known else None,
                        "gain_confirmed": m(p["gain_confirmed"]) if known else None,
                        "gain_estimated": m(p["gain_estimated"]) if known else None,
                        "income_in_proceeds": m(p["income"]),
                        "market_value": m(mv),
                        "unrealized": m(mv - p["acb"]) if known and mv is not None else None,
                        "status": "COST_UNKNOWN" if not known else "OK",
                        "valuation_status": "NO_UNITS_HELD" if p["units"] == 0 else ("MISSING_PRICE" if price is None else "OK"),
                        "accounts": sorted(p["accounts"])}
        return res, {f"{a}|{i}|{r}": f"{u.normalize():f}" for (a, i, r), u in sorted(outside.items())}

    res, outside = pools(live)
    before = None
    if cut:
        before, _ = pools([d for d in tp["disposals"] if d["date"] < next(x["date"] for x in tp["disposals"] if x["name"] == cut)])
    econ = defaultdict(lambda: ZERO)
    for d in live:
        lot = lots[d["lot"]]
        if lot["cost"] is not None and d["quality"] == "CONFIRMED":
            econ[lot["account"]] += D(d["proceeds"]) - D(lot["cost"]) * D(d["units"]) / D(lot["units"])
    econ = {k: m(x) for k, x in sorted(econ.items())}
    mats = {}
    for d in tp["disposals"]:
        if d["quality"] == "ESTIMATED" and not d.get("supersedes"):
            chain, cur = [d], d
            while True:
                nxt = next((x for x in tp["disposals"] if x.get("supersedes") == cur["name"]), None)
                if nxt is None:
                    break
                chain.append(nxt); cur = nxt
            conf = next((x for x in chain if x["quality"] == "CONFIRMED"), None)
            last_est = [x for x in chain if x["quality"] == "ESTIMATED"][-1]
            diff = None if conf is None else D(conf["proceeds"]) - D(last_est["proceeds"])
            intr = None if conf is None else D(conf.get("income_component") or "0")
            mats[d["lot"]] = {"expected": m(D(d["proceeds"])), "actual": None if conf is None else m(D(conf["proceeds"])),
                              "difference": m(diff), "interest_evidenced": m(intr),
                              "unexplained_difference": None if conf is None else m(diff - intr),
                              "principal_returned": None if conf is None else m(D(conf["proceeds"]) - intr),
                              "status": ("EXPECTED_OVERDUE" if d["date"] <= fixture["as_of"] else "EXPECTED") if conf is None
                              else ("CONFIRMED_EXPLAINED" if diff == intr else "CONFIRMED_UNEXPLAINED")}
    return {"pools": res, "outside": outside, "before": before, "economic_realized": econ, "maturities": mats}


def ownership_view(fixture, visible=None):
    """BR-ACC-10 / BR-INV-4 (AT-BR-S26). The household counts every visible account once. A household-internal loan is
    eliminated only when both sides are visible and the beneficial owners name the lender on the receivable and the
    borrower on the payable; its paired interest (equal income and expense in journals touching both sides) goes with
    it. Each beneficial owner gets its recorded share of every balance; a share not recorded stays unallocated, never
    split. Income is attributed to the owners of the journal's receivable account (expense: payable account) when there
    is one, else to the owners of its only account. A journal counts only when every account line of it is visible
    (as in every report), so a partial view never attributes through an account it cannot see. What no owner takes stays unattributed. Nothing is eliminated per
    person."""
    from decimal import ROUND_HALF_EVEN
    ov = fixture["ownership_view"]
    vis = set(visible or fixture["accounts"])
    m = lambda x: f"{x.quantize(D('0.01'), ROUND_HALF_EVEN)}"  # noqa: E731
    kind = {a: s["kind"] for a, s in fixture["accounts"].items()}
    liab = lambda a: kind[a] in ("credit_card", "loan_payable")  # noqa: E731
    bal = defaultdict(lambda: ZERO)                               # ledger sign: assets +, amounts owed -
    for e in fixture["events"]:
        if e["type"] == "opening":
            bal[e["account"]] = -D(e["amount"]) if liab(e["account"]) else D(e["amount"])
    for j in ov["journals"]:
        for a, x in j["lines"].items():
            bal[a] += D(x)
    owners = ov["beneficial"]
    elim, ejournals = set(), set()
    for l in ov["loans"]:
        r, p = l["receivable"], l["payable"]
        if r is None or p is None or r not in vis or p not in vis:
            continue
        if l["lender"] in owners.get(r, {}) and l["borrower"] in owners.get(p, {}):
            elim |= {r, p}
            js = [i for i, j in enumerate(ov["journals"]) if r in j["lines"] and p in j["lines"]]
            if sum(D(ov["journals"][i].get("income", "0")) for i in js) == sum(D(ov["journals"][i].get("expense", "0")) for i in js):
                ejournals |= set(js)
    hh = {"assets": ZERO, "liabilities": ZERO, "eliminated_receivables": ZERO, "eliminated_payables": ZERO}
    per = defaultdict(lambda: {"assets": ZERO, "liabilities": ZERO})
    un = {"assets": ZERO, "liabilities": ZERO}
    for a in sorted(vis):
        b = bal[a]
        side = "liabilities" if liab(a) else "assets"
        amt = -b if liab(a) else b
        if a in elim:
            hh["eliminated_payables" if liab(a) else "eliminated_receivables"] += amt
        else:
            hh[side] += amt
        shares = owners.get(a, {})
        for party, sh in shares.items():
            per[party][side] += amt * D(sh) / 100
        rest = 100 - sum(D(x) for x in shares.values())
        if rest:
            un[side] += amt * rest / 100
    inc = {"income": ZERO, "expense": ZERO, "eliminated_income": ZERO, "eliminated_expense": ZERO}
    pinc = defaultdict(lambda: {"income": ZERO, "expense": ZERO})
    uinc = {"income": ZERO, "expense": ZERO}
    for i, j in enumerate(ov["journals"]):
        if not set(j["lines"]) <= vis or not (ov["date_from"] <= j["date"] <= fixture["as_of"]):   # every account line visible
            continue
        for k in ("income", "expense"):
            x = D(j.get(k, "0"))
            if not x:
                continue
            inc[("eliminated_" if i in ejournals else "") + k] += x
            want = "loan_receivable" if k == "income" else "loan_payable"
            seen = [a for a in j["lines"] if a in vis]
            tgt = [a for a in seen if kind[a] == want] or (seen if len(seen) == 1 else [])
            if len(tgt) == 1:
                shares = owners.get(tgt[0], {})
                for party, sh in shares.items():
                    pinc[party][k] += x * D(sh) / 100
                uinc[k] += x * (100 - sum((D(s) for s in shares.values()), ZERO)) / 100
            else:
                uinc[k] += x
    return {"household": {"CAD": {k: m(x) for k, x in hh.items()} | {"known_net": m(hh["assets"] - hh["liabilities"])}},
            "persons": {f"{p}|CAD": {"assets": m(x["assets"]), "liabilities": m(x["liabilities"]), "net": m(x["assets"] - x["liabilities"])}
                        for p, x in sorted(per.items())},
            "unallocated": {"CAD": {"assets": m(un["assets"]), "liabilities": m(un["liabilities"]), "net": m(un["assets"] - un["liabilities"])}}
                           if un["assets"] or un["liabilities"] else {},
            "household_income": {"CAD": {k: m(x) for k, x in inc.items()}},
            "person_income": {f"{p}|CAD": {k: m(x) for k, x in v.items()} for p, v in sorted(pinc.items())},
            "unattributed_income": {"CAD": {k: m(x) for k, x in uinc.items()}} if any(uinc.values()) else {},
            "eliminated_accounts": sorted(elim)}


def tax_income(fixture, visible=None, year=None):
    """BR-TAX-1, BR-TAX-2, BR-TAX-3, BR-INV-2 (AT-BR-S27, AT-BR-S10). Income items of a calendar tax year (recorded
    distributions; interest journals): a return of capital is not income and reduces the taxpayer's average-cost pool
    (a pool turning negative is flagged ACB_NEGATIVE, not reset); an unknown character goes to review; a registered regime
    keeps the income outside taxable income (it stays in the economic view); taxable income is attributed by the tax
    allocation recorded for the item's date only: none is unresolved, a part not allocated stays unresolved, never split.
    Foreign amounts are converted on the tax basis of the item's date, per taxpayer share, half-even to the cent. A slip
    is compared with the ledger by character and never adds income; a second slip of the same taxpayer, account and class
    that does not supersede is DUPLICATE; taxable income on an account with no slip is MISSING_EVIDENCE. As in every
    report, a journal counts only when every account line of it is visible; a slip on an account with a journal of the
    year out of view is PARTIAL_SCOPE."""
    from decimal import ROUND_HALF_EVEN
    ti = fixture["tax_income"]
    vis = set(visible or fixture["accounts"])
    y = str(year or ti["tax_year"])
    m = lambda x: f"{x.quantize(D('0.01'))}"  # noqa: E731
    cur_of = {a: x["currency"] for a, x in fixture["accounts"].items()}
    regime = ti["regimes"]

    def shares(acc, dt):
        per = ti.get("allocation_periods", {}).get(acc)
        if per is not None:
            return next((p["shares"] for p in per if p["from"] <= dt and (p.get("to") is None or dt <= p["to"])), {})
        return ti["allocations"].get(acc, {}) if dt >= ti["effective_from"] else {}

    def rate(c, dt):
        if c == "CAD":
            return D("1")
        r = ti.get("tax_rates", {}).get(c, {}).get(dt)
        return D(r) if r is not None else None

    lines = lambda x: {x["account"]} | ({x["cash_account"]} if x.get("cash_account") else set())  # noqa: E731
    items = [dict(d) for d in ti.get("distributions", [])]
    items += [dict(i, kind="interest", character="interest") for i in ti.get("interest", [])]
    in_year = [d for d in items if d["date"][:4] == y and lines(d) <= vis]          # every account line visible
    taxable, roc, outside, review, unresolved, economic, totals = (defaultdict(lambda: ZERO) for _ in range(7))
    fx_missing = set()
    for d in in_year:
        acc, ch, amt = d["account"], d["character"], D(d["amount"])
        reg = regime.get(acc)
        if ch != "return_of_capital":
            economic[acc] += amt
        if ch == "unknown":
            review[f"{acc}|TAX_CHARACTER_UNKNOWN|{ch}"] += amt
        elif reg is None:
            review[f"{acc}|REGIME_UNKNOWN|{ch}"] += amt
        elif reg != "taxable":
            outside[f"{acc}|NOT_TAXABLE_REGIME:{reg}|{ch}"] += amt
        else:
            sh_ = shares(acc, d["date"])
            if not sh_:
                unresolved[f"{acc}|TAX_ALLOCATION_UNKNOWN|{ch}"] += amt
            rest = 100 - sum((D(x) for x in sh_.values()), ZERO)
            if sh_ and rest:
                unresolved[f"{acc}|UNALLOCATED_SHARE|{ch}"] += amt * rest / 100
            for p, sh in sh_.items():
                part = amt * D(sh) / 100
                if ch == "return_of_capital":
                    roc[f"{p}|{acc}"] += part
                else:
                    taxable[f"{p}|{acc}|{ch}"] += part
                    r = rate(cur_of[acc], d["date"])
                    if r is None:
                        fx_missing.add(f"{p}|{ch}")
                    else:
                        totals[f"{p}|{ch}"] += (part * r).quantize(D("0.01"), ROUND_HALF_EVEN)
    # pools: lots (incl. reinvested distributions) less returns of capital, taxable accounts, by taxpayer and instrument
    pools = {}
    ev = [(l["date"], 0, l["account"], l["instrument"], D(l["units"]), D(l["cost"])) for l in ti.get("lots", [])]
    ev += [(d["date"], 0, d["account"], d["instrument"], D(d["units"]), D(d["amount"])) for d in ti.get("distributions", []) if d["kind"] == "reinvested"]
    ev += [(d["date"], 1, d["account"], d["instrument"], ZERO, D(d["amount"])) for d in ti.get("distributions", []) if d["kind"] == "return_of_capital"]
    for dt, k, acc, ins, u, amt in sorted(ev):
        if regime.get(acc) != "taxable" or dt > fixture["as_of"]:
            continue
        for p, sh in shares(acc, dt).items():
            pl = pools.setdefault(f"{p}|{ins}", {"units": ZERO, "acb": ZERO, "roc": ZERO})
            f = D(sh) / 100
            if k == 0:
                pl["units"] += u * f; pl["acb"] += amt * f
            else:
                pl["roc"] += amt * f; pl["acb"] -= amt * f
    pools_out = {k: {"units_held": f"{x['units'].normalize():f}", "adjusted_cost_base": None if x["acb"] < 0 else m(x["acb"]),
                     "return_of_capital": m(x["roc"]) if x["roc"] else None, "status": "ACB_NEGATIVE" if x["acb"] < 0 else "OK"}
                 for k, x in sorted(pools.items())}

    def slips(recorded):
        out = {}
        by_acc = defaultdict(dict)
        for k, x in taxable.items():
            p, acc, ch = k.split("|")
            by_acc[(p, acc)][ch] = x
        for k, x in roc.items():
            p, acc = k.split("|")
            by_acc[(p, acc)]["return_of_capital"] = x
        seen, first = set(), set()
        hidden = {x["account"] for x in ti.get("lots", []) + items if x["date"][:4] == y and not lines(x) <= vis}
        for sl in recorded:
            p = sl.get("taxpayer", "P1")
            key = f"{p}|{sl['account']}|{sl['slip_type']}"
            seen.add((p, sl["account"]))
            if key in first:                    # a second slip of the same taxpayer, account and class
                n = 2
                while f"{key}#{n}" in out:
                    n += 1
                out[f"{key}#{n}"] = "DUPLICATE"
                continue
            first.add(key)
            if sl["account"] in hidden:        # a journal of the year on this account is out of view: no comparison
                out[key] = "PARTIAL_SCOPE"
                continue
            led = by_acc.get((p, sl["account"]), {})
            chars = set(led) | set(sl["amounts"])
            ok = all(led.get(c, ZERO) == D(sl["amounts"].get(c, "0")) for c in chars)
            out[key] = "MATCHED" if ok else "MISMATCH"
        for (p, acc), led in sorted(by_acc.items()):
            if (p, acc) not in seen and any(c != "return_of_capital" and x for c, x in led.items()):
                out[f"{p}|{acc}"] = "MISSING_EVIDENCE"
        return dict(sorted(out.items()))

    recorded = [x for x in ti.get("slips", []) if str(x.get("tax_year", ti["tax_year"])) == y and x["account"] in vis]
    return {"pools": pools_out, "taxable": {k: m(x) for k, x in sorted(taxable.items())},
            "totals": {k: (None if k in fx_missing else m(x)) for k, x in sorted(totals.items())},
            "roc": {k: m(x) for k, x in sorted(roc.items())},
            "outside": {k: m(x) for k, x in sorted(outside.items())}, "review": {k: m(x) for k, x in sorted(review.items())},
            "unresolved": {k: m(x) for k, x in sorted(unresolved.items())},
            "economic": {k: m(x) for k, x in sorted(economic.items())},
            "slips_before": slips([]), "slips_after": slips(recorded)}


def tax_documents(fixture, visible=None):
    """BR-TAX-4 index, BR-TAX-2 (AT-BR-S10). Every document filed to its taxpayer and tax year, or HELD_FOR_REVIEW when
    either is unknown; a reassessment is a further revision of its assessment and both are kept (revision 1, 2, ...).
    A view that does not see every account sees only filed documents tied to an account it sees; returns, assessments,
    receipts and held documents are for the full view only (least privilege)."""
    docs = fixture["tax_income"].get("documents", [])
    by = {d["name"]: d for d in docs}
    vis = set(visible or fixture["accounts"])
    full = vis >= set(fixture["accounts"])

    def revision(d):
        n = 1
        while d.get("revision_of"):
            d, n = by[d["revision_of"]], n + 1
        return n
    out = {}
    for d in docs:
        held = d.get("taxpayer") is None or d.get("tax_year") is None
        if not full and (held or d.get("account") not in vis):
            continue
        key = f"{d.get('taxpayer') or '-'}|{d.get('tax_year') or '-'}|{d['doc_class']}|{d['name']}"
        out[key] = {"revision": revision(d), "state": "HELD_FOR_REVIEW" if held else "FILED"}
    return dict(sorted(out.items()))


TAX_SLIP_CLASSES = {"T3", "T4", "T4A", "T4A_P", "T4A_OAS", "T4E", "T4RSP", "T4RIF", "T4FHSA", "T5", "T5007", "T5008", "T5013", "NR4", "RC62"}


def _person_key(name):
    """A printed name in comparison form (= bnx.name_key, 9074): compatibility decomposition, accents (U+0300..U+036F)
    dropped, ASCII letters in lower case, every run of ASCII punctuation or space one space; other scripts as written."""
    import unicodedata
    n = "".join(c for c in unicodedata.normalize("NFKD", name) if not "\u0300" <= c <= "\u036f")
    n = "".join(c.lower() if c < "\x80" else c for c in n)
    n = "".join(" " if c < "\x80" and not c.isalnum() else c for c in n)
    return " ".join(w for w in n.split(" ") if w)


def tax_filing(fixture):
    """BR-TAX-4 filing on arrival, BR-TAX-8 package (AT-BR-S36). A document is filed to the recorded person whose name or
    alias is printed on it, and to each person named on a joint slip; a name that matches nobody or more than one person
    holds the document for review, never guessed. The package of one taxpayer-year: an index of exactly its documents
    (document type, issuer, tax year, revision, amount, currency, original file name, SHA-256 of the original) and the
    expected but missing slips (a slip class received from an issuer in the previous year and not this year), both as
    RFC 4180 CSV with CRLF; its digest is SHA-256(SHA-256(index) || SHA-256(missing)). Unchanged inputs give the same bytes."""
    import csv
    import io
    tf = fixture["tax_filing"]
    by = {d["name"]: d for d in tf["documents"]}
    who = defaultdict(set)
    for p, x in tf["parties"].items():
        for n in [x["display_name"]] + x.get("aliases", []):
            who[_person_key(n)].add(p)
    filed, held = {}, {}
    for name in tf["arrival_order"]:
        d = by[name]
        hits = [who.get(_person_key(n), set()) for n in d["printed_names"]]
        if not hits or any(len(h) == 0 for h in hits):
            held[name] = "TAXPAYER_UNKNOWN"
        elif any(len(h) > 1 for h in hits):
            held[name] = "TAXPAYER_AMBIGUOUS"
        elif d.get("tax_year") is None:
            held[name] = "TAX_YEAR_UNKNOWN"
        else:
            for p in sorted(set().union(*hits)):
                filed[f"{name}|{p}"] = f"{p}|{d['tax_year']}|{d['doc_class']}"
    pk = tf["package"]
    p, y = pk["taxpayer"], pk["tax_year"]
    mine = lambda yy: [by[k.split("|")[0]] for k, v in filed.items() if v.startswith(f"{p}|{yy}|")]  # noqa: E731
    rows = sorted(((d["doc_class"], tf["issuers"][d["issuer"]], 1, d["file"], d["sha256"], f"{D(d['amount']):.2f}", d["currency"])
                   for d in mine(y)), key=lambda r: (r[0], r[1], r[2], r[3], r[4]))

    def csv_text(header, body):
        b = io.StringIO()
        w = csv.writer(b, lineterminator="\r\n")
        w.writerow(header)
        w.writerows(body)
        return b.getvalue()
    index = csv_text(["document_type", "issuer", "tax_year", "revision", "amount", "currency", "original_name", "sha256"],
                     [[r[0], r[1], y, r[2], r[5], r[6], r[3], r[4]] for r in rows])
    prev = {(d["doc_class"], d["issuer"]) for d in mine(y - 1) if d["doc_class"] in TAX_SLIP_CLASSES}
    cur = {(d["doc_class"], d["issuer"]) for d in mine(y)}
    miss = sorted((c, tf["issuers"][i]) for c, i in prev - cur)
    missing = csv_text(["basis", "document_type", "issuer", "account", "tax_year"], [["PREVIOUS_YEAR_SLIP", c, i, "", y] for c, i in miss])
    ih, mh = hashlib.sha256(index.encode()).digest(), hashlib.sha256(missing.encode()).digest()
    return {"filed": dict(sorted(filed.items())), "held": sorted(held), "held_reasons": dict(sorted(held.items())),
            "package": {"documents": len(rows), "missing_rows": len(miss), "index_csv": index, "missing_csv": missing,
                        "index_sha256": ih.hex(), "missing_sha256": mh.hex(), "package_sha256": hashlib.sha256(ih + mh).hexdigest(),
                        "files": sorted(r[4] for r in rows)}}


def file_hash(f):
    return hashlib.sha256(f["content"].encode()).hexdigest()


def bulk_intake(fixture, ik, confirm=True):
    """BR-IN-2, BR-IN-3, BR-IN-4, BR-IN-10, BR-IN-11, BR-AI-1 (AT-BR-S08, S31, S32). Files are identified by the SHA-256 of
    their bytes: the same bytes from two channels are one file with two origins. Every file has exactly one outcome; the
    unread files are listed. Read files give statements: a whole statement per extract, a split statement from all its
    parts. Per account, in period order: chain (opening + lines = closing, difference = printed - computed) and
    continuity (opening - previous closing; a missing period before it is a gap). A statement whose amounts were read by OCR
    waits for the member's per-document confirmation (corrections replace the reading) and is never in the clean group. A
    transfer whose two lines are both in clean statements is one movement. Balances: baseline + every line of every
    statement that has no exception (OCR ones only once confirmed)."""
    files, order = {}, []
    for f in ik["files"]:
        h = file_hash(f)
        if h in files:
            if files[h]["outcome"] != f["outcome"]:
                raise ValueError(f"file {f['name']}: same bytes, different outcome")
            files[h]["origins"].append((f["channel"], f["origin"]))
            continue
        files[h] = dict(f, origins=[(f["channel"], f["origin"])] + [(x["channel"], x["origin"]) for x in f.get("also", [])])
        order.append(h)
    outcomes = {}
    for h in order:
        outcomes[files[h]["outcome"]] = outcomes.get(files[h]["outcome"], 0) + 1
    unread = sorted(files[h]["name"] for h in order if files[h]["outcome"] != "read")
    conf = ik.get("ocr_confirm", {}) if confirm else {}
    # statements
    cands, parts = [], {}
    for h in order:
        f = files[h]
        if f["outcome"] != "read":
            continue
        for i, e in enumerate(f["extracts"], 1):
            lines = [dict(x) for x in e["lines"]]
            confirmed = e["amount_source"] != "ocr" or f["name"] in conf
            for c in conf.get(f["name"], []):
                if c["extract"] == i:
                    lines[c["line"] - 1]["amount"] = c["amount"]
            unc = [n for n, x in enumerate(e["lines"], 1) if x.get("uncertain")]
            if "part" in e:
                parts.setdefault((e["account"], e["part"]["key"]), []).append((e, lines, confirmed, f["name"]))
                continue
            cands.append({"account": e["account"], "pf": e["period_from"], "pt": e["period_to"], "opening": D(e["opening"]),
                          "closing": D(e["closing"]), "lines": lines, "ocr": e["amount_source"] == "ocr", "confirmed": confirmed,
                          "files": [f["name"]], "findings": [], "uncertain": unc})
    for (acct, key), ps in sorted(parts.items()):
        ps.sort(key=lambda x: x[0]["part"]["index"])
        cnt = ps[0][0]["part"]["count"]
        idx = sorted({p[0]["part"]["index"] for p in ps})
        if idx != list(range(1, cnt + 1)):
            cands.append({"account": acct, "pf": None, "pt": None, "key": f"{acct}:part:{key}", "exceptions": ["SPLIT_INCOMPLETE"],
                          "files": [p[3] for p in ps], "lines": [], "findings": [], "ocr": False, "confirmed": True})
            continue
        cands.append({"account": acct, "pf": min(p[0]["period_from"] for p in ps), "pt": max(p[0]["period_to"] for p in ps),
                      "opening": D(ps[0][0]["opening"]), "closing": D(ps[-1][0]["closing"]),
                      "lines": [x for p in ps for x in p[1]], "ocr": any(p[0]["amount_source"] == "ocr" for p in ps),
                      "confirmed": all(p[2] for p in ps), "files": [p[3] for p in ps], "findings": ["SPLIT_ASSEMBLED"], "uncertain": []})
    for c in cands:
        c.setdefault("key", f"{c['account']}:{c['pf']}:{c['pt']}")
        c.setdefault("exceptions", [])
    cands.sort(key=lambda c: (c["account"], c["pf"] or "", c["key"]))
    out = {}
    for c in cands:
        if c["pf"] is None:
            out[c["key"]] = c
            continue
        computed = c["opening"] + sum((D(x["amount"]) for x in c["lines"]), ZERO)
        diff = c["closing"] - computed
        c["chain"] = {"status": "ok" if diff == 0 else "mismatch", "computed_closing": f"{computed:.2f}", "difference": f"{diff:.2f}"}
        if diff != 0:
            c["exceptions"].append("CHAIN")
        prev = [p for p in cands if p["account"] == c["account"] and p["pt"] and p["pt"] < c["pf"]]
        if prev:
            p = max(prev, key=lambda p: p["pt"])
            d = c["opening"] - p["closing"]
            c["continuity"] = {"status": "ok" if d == 0 else "mismatch", "difference": f"{d:.2f}"}
            if (_date(c["pf"]) - _date(p["pt"])).days > 1:
                c["findings"].append("GAP")
            if d != 0:
                c["exceptions"].append("CONTINUITY")
        else:
            c["continuity"] = {"status": "first"}
        if c["ocr"] and not c["confirmed"]:
            c["exceptions"].append("OCR_UNCONFIRMED")
        # a statement after one of its account that is not drafted yet waits for it (continuity needs the earlier one)
        if any(p["account"] == c["account"] and (p["pf"] is None or p["pf"] < c["pf"])
               and set(p["exceptions"]) & {"OCR_UNCONFIRMED", "SPLIT_INCOMPLETE", "CONFLICT", "OVERLAP", "WAITS_FOR_EARLIER"} for p in cands if p is not c):
            c["exceptions"].append("WAITS_FOR_EARLIER")
        out[c["key"]] = c
    posted = [c for c in cands if c["pf"] and not c["exceptions"]]
    clean = [c for c in posted if not c["ocr"]]
    # transfer pairs among clean statements: an outgoing line to another account's ledger and the matching incoming line
    pairs, used = 0, set()
    outl = sorted(((x["date"], c["account"], n, c, x) for c in clean for n, x in enumerate(c["lines"])
                   if x["counter"].startswith("acct:") and D(x["amount"]) < 0), key=lambda t: t[:3])
    for d, acct, n, c, x in outl:
        other = x["counter"][5:]
        cand = sorted(((abs((_date(y["date"]) - _date(d)).days), y["date"], c2["key"], m) for c2 in clean if c2["account"] == other
                       for m, y in enumerate(c2["lines"]) if y["counter"] == "acct:" + acct and D(y["amount"]) == -D(x["amount"])
                       and abs((_date(y["date"]) - _date(d)).days) <= 7 and (c2["key"], m) not in used))
        if cand:
            used.add((cand[0][2], cand[0][3]))
            pairs += 1
    base = {a: D(fixture["baselines"][a]["amount"]) for a in fixture["accounts"]}
    for c in posted:
        base[c["account"]] += sum((D(x["amount"]) for x in c["lines"]), ZERO)
    res = {"unique_files": len(order), "outcomes": outcomes, "unread": unread, "unread_count": len(unread),
           "origins": sum(len(files[h]["origins"]) for h in order),
           "statement_count": len([c for c in cands if c["pf"]]),
           "statements": {(c["files"][0] if len(cands) < 10 else c["key"]): {
               "key": c["key"], "exceptions": sorted(c["exceptions"]), "findings": sorted(c["findings"]),
               "chain": c.get("chain"), "continuity": c.get("continuity"), "ocr": c["ocr"], "uncertain_lines": c.get("uncertain", [])}
               for c in cands},
           "exceptions": {c["key"]: sorted(c["exceptions"]) for c in cands if c["exceptions"]},
           "gaps": sorted(c["key"] for c in cands if "GAP" in c["findings"]),
           "split_assembled": sorted(c["key"] for c in cands if "SPLIT_ASSEMBLED" in c["findings"]),
           "clean": sorted(c["key"] for c in clean), "clean_count": len(clean),
           "ocr_statements": sorted(c["key"] for c in cands if c["ocr"]),
           "transfer_pairs": pairs,
           "final": {"balances": {a: f"{v:.2f}" for a, v in sorted(base.items())},
                     "movement_count": sum(len(c["lines"]) for c in posted) - pairs}}
    return res


# ---- BR-RPT-4, BR-INT-5: saved reports (AT-BR-S28, AT-BR-INT-5) ----
# BR-RPT-4 names what a saved report depends on; each dependency gives its own reason (§4.1 Report run <-> Dependency)
STALE_REASON = {"ledger": "LEDGER_CHANGED_IN_SCOPE", "correction": "BACKDATED_CORRECTION", "opening": "OPENING_REVISED",
                "ownership": "OWNERSHIP_CHANGED", "tax_allocation": "TAX_ALLOCATION_CHANGED", "coverage": "COVERAGE_CHANGED",
                "fx": "FX_CHANGED", "price": "PRICE_CHANGED", "definition": "DEFINITION_CHANGED"}


def saved_reports(fixture):
    """Each step: a report saved just before the change is CURRENT, then STALE with the dependency's reason; the saved
    result re-displays unchanged and recomputes to the same SHA-256. A change outside what the report depends on leaves it
    CURRENT. Revocation comes first: a member whose grant is withdrawn gets ACCESS_REVOKED for the status, the result and
    the archived copy, and the list shows only the id and that status (no metadata)."""
    sr = fixture["saved_reports"]
    steps = {s["dependency"]: {"before": "CURRENT", "after": "STALE", "reason": STALE_REASON[s["dependency"]],
                               "replay_unchanged": True, "recompute_matches": True} for s in sr["steps"]}
    unchanged = {u["name"]: {"before": "CURRENT", "after": "CURRENT"} for u in sr.get("unchanged", [])}
    rv = sr["revocation"]
    revocation = {"before_revocation": "STALE", "reason": STALE_REASON["ledger"], "artifact_before": rv["artifact_ref"],
                  "status_after": "ACCESS_REVOKED", "replay_after": "ACCESS_REVOKED", "artifact_after": "ACCESS_REVOKED",
                  "list_keys_after": ["snapshot_id", "status"], "status_keys_after": ["snapshot_id", "status"]}
    return {"steps": steps, "unchanged": unchanged, "revocation": revocation}


def historical_replay(fixture):
    """AT-BR-INT-5: the figures a member saw (its granted accounts) before a backdated correction, the corrected figures,
    and the figures after one more account is granted. Known position per currency over the visible accounts only."""
    ix = fixture["int5"]

    def known(events, visible):
        b = Book(fixture)
        for e in events:
            b.apply(e)
        out = {}
        for a in sorted(visible):
            c = b.cur[a]
            v = b.bal[a] * (-1 if b.liability(a) else 1)
            out.setdefault(c, ZERO)
            out[c] += v
        return {"balances": {a: f"{b.bal[a]:.2f}" for a in sorted(visible)}, "known_net": {c: f"{v:.2f}" for c, v in sorted(out.items())}}

    evs = [e for e in fixture["events"]]
    corrected = [dict(e, amount=ix["correction"]["amount"]) if e.get("name") == ix["correction"]["target"] else e for e in evs]
    vis = list(ix["member_accounts"])
    return {"before": known(evs, vis), "after": known(corrected, vis), "after_widened": known(corrected, vis + [ix["widen"]]),
            "replay_unchanged": True, "recompute_matches": True, "revoked": "ACCESS_REVOKED"}


if __name__ == "__main__":                                    # self-check: every fixture's literals hold
    import glob, sys
    root = os.path.join(os.path.dirname(__file__), "..", "fixtures", "br")
    rc = 0
    for p in sorted(glob.glob(os.path.join(root, "*.json"))):
        fx, _ = load(p)
        if "events" not in fx:
            continue
        fails = check_literals(fx, expected(fx))
        print(("FAIL " if fails else "OK   ") + os.path.basename(p), "; ".join(fails))
        rc |= bool(fails)
    sys.exit(rc)
