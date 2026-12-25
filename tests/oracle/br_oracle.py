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

ORACLE_VERSION = "br-oracle/1.39"            # 1.1: dated item legs, transfer sides in any order, reversal of a resolution; 1.2: observations;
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
                                            # 1.17: the report catalog RP-01 ... RP-18 from a date-aware double-entry model:
                                            #       scope by filters and grants, periods, completeness flags (AT-BR-S19)
                                            # 1.18: cross-project handoff round trip, replay guards and the R34 view per
                                            #       reader (AT-BR-S17)
                                            # 1.19: recurring series on a simulated clock: candidates, proposals, matching,
                                            #       flags once, reminders once on the local date, RP-20 and Home Upcoming (AT-BR-S37);
                                            #       RP-20 in the report catalog (AT-BR-S19)
                                            # 1.20: Owner decision 2026-12-16 on the recurring defaults: annual reminder lead 30 days,
                                            #       a candidate needs three charges on its schedule for every cadence
                                            # 1.21: federated view of two instances: grants on both sides, peer figures with
                                            #       version, dates and FX, legs paired as probable and internal only once the
                                            #       Owner confirms (Owner decision 2026-12-16), partial when a peer, grant or leg
                                            #       is missing (AT-BR-S15)
                                            # 1.22: International module: CN and HK statements in their own formats, localized
                                            #       institution labels and kept text; CRA master switch and feature groups per
                                            #       instance (Owner decision 2026-12-16), independent region filters (AT-BR-S16)
                                            # 1.23: read-only mail intake: only the folders named exactly @Banking and @Banking
                                            #       International, page by page; attachments archived once per unique bytes and
                                            #       registered as bulk-intake files; notices are clues and knowledge, never
                                            #       postings; an unsupported connector is a limitation with the manual file path
                                            #       (AT-BR-S09, S29)
                                            # 1.24: correction of an earlier event by reversal and replacement: the projection is
                                            #       the history with the replacement in place of the original, which stays in history
                                            #       (AT-BR-INT-2); bitemporal ownership, holder and scope revisions: accepted or
                                            #       refused with the pinned reason, read by date and recorded revision, the unknown
                                            #       residual kept (AT-BR-INT-7)
                                            # 1.25: Bank of Canada daily reference feed: windows, answer validation, failure
                                            #       notice, revisions, rates read through CAD, saved reports changed only by a
                                            #       rate dated on or before them (AT-BR-S38, CR-10)
                                            # 1.26: the feed rewritten from the design note after review (PR #99): claims,
                                            #       per-series coverage and gaps, publication calendar and outage, history for
                                            #       reporting-only currencies, the newest reference quote in either orientation
                                            #       (same date: later recorded, then direct), positions in minor units
                                            # 1.27: re-review of PR #99: every Bank series of a known currency listed, the
                                            #       publication calendar and outage across requests, coverage only to a
                                            #       confirmed date, claims refused at expiry or after a newer claim, reference
                                            #       rates only from the Bank (Owner decision 2026-12-21; typed ones refused or
                                            #       never read, other pairs only through CAD) (AT-BR-S38)
                                            # 1.28: third review of PR #99: only a quote the download recorded is the Bank's
                                            #       (a typed quote with the Bank's source name or a restored row that breaks
                                            #       the rule is never read, counted or compared), a series owes every
                                            #       publication date of the calendar (stored or answered), a failure streak
                                            #       ends only at a run that made progress, a report without an as-of date is
                                            #       changed by any later rate (AT-BR-S38)
                                            # 1.29: fourth review of PR #99: every date with a Bank rate of any series is a
                                            #       publication date (N12); a saved report keeps its own date (a period
                                            #       report's end) and is judged by it (N13); a holiday marker on the
                                            #       reference basis yields only to a newer Bank quote of that date (N14)
                                            #       (AT-BR-S38)
                                            # 1.30: tax tags of categories and tagged spending per year and taxpayer in RP-17,
                                            #       whose completeness covers every account of its filters (AT-BR-S39, S19)
                                            # 1.31: Unresolved Funds explained into a category, or such an explanation undone,
                                            #       makes a saved report stale (AT-BR-S28, S39); an undone explanation nets to
                                            #       zero in tagged spending (AT-BR-S39)
                                            # 1.32: Owner decision 2026-12-22 on BR-TAX-2: income of an account and year with a
                                            #       slip belongs to the person the slip names; a slip in two names waits for
                                            #       the Owner's split; the recorded shares apply only without a slip (AT-BR-S10)
                                            # 1.33: review of PR #105: slips are told apart by currency and jurisdiction too; the
                                            #       catalog answers for the whole year whatever the tax share at its end; what
                                            #       an AI host sees of a slip that names somebody else (AT-BR-S10 slip_scope);
                                            #       the scope of the tax reports is the accounts they read (AT-BR-S19)
                                            # 1.34: closure review of PR #105: what an AI host reads does not depend on a slip that
                                            #       names only somebody else; several forms of a person that may overlap leave the
                                            #       income open instead of counting as a difference (AT-BR-S10 slip_scope, slip_consent)
                                            # 1.35: balances of every account by date and by step, with confirmed posting
                                            #       dates, corrections, batches and a revised opening (AT-BR-S41)
                                            # 1.36: the drafts that may be approved together: a transfer line the other account's
                                            #       statement does not show holds its statement, and a statement leaves the group
                                            #       with the other side of its transfer (AT-BR-S08 clean_group)
                                            # 1.37: the individual view: each account by the person's share on the day, accounts
                                            #       without a holder apart, the family once (AT-BR-S43); a tax document of no
                                            #       account is shown to the person it belongs to (AT-BR-S19, BR-MEM-1)
                                            # 1.38: loan contracts, repayment schedules, split of payments, statement comparison
                                            #       and calculator, in loan_reference.py (AT-BR-S50); properties in property_reference.py (AT-BR-S51)
                                            # 1.39: the full account number: what is stored, what waits and what the Owner may
                                            #       open after each step (AT-BR-S44, BR-ACC-13); 1.38 belongs to another branch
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
        self.history = []                             # 1.24: every applied event, in order (corrections replay it)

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
        if t == "correct":                                    # 1.24 (BR-INT-2): reversal and replacement of an earlier event
            hist = list(self.history)
            at = [i for i, x in enumerate(hist) if x.get("id") == e["target"]]
            if len(at) != 1:
                raise ValueError(f"correction target {e['target']} is not one earlier event")
            if hist[at[0]]["type"] in ("opening", "correct"):
                raise ValueError("an opening or a correction is not corrected by reversal and replacement")
            hist[at[0]] = e["replacement"]
            nb = Book(self.fx)
            for x in hist:
                nb.apply(x)
            self.__dict__.update(nb.__dict__)                 # the original stays in the system's history; the projection
            return                                            # is the corrected history (no new economic movement)
        self.history.append(e)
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
    projection after each named step. A report-catalog fixture (AT-BR-S19) has its own date-aware model."""
    if "s19" in fixture:
        return {"s19": report_catalog(fixture)}
    if "federation" in fixture:
        return {"federation": federation(fixture)}
    if "international" in fixture:
        return {"international": international(fixture)}
    if "tax_tags" in fixture:
        return {"tax_tags": tax_tags(fixture)}
    if "balance_history" in fixture:
        return {"balance_history": balance_history(fixture)}
    if "loans" in fixture:
        import loan_reference
        return {"loans": loan_reference.expected(fixture)}
    if "property" in fixture:
        import property_reference
        return {"property": property_reference.expected(fixture)}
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
    if "clean_group" in fixture:
        out["clean_group"] = clean_group(fixture)
    if "mail" in fixture:
        out["mail"] = mail_intake(fixture)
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
    if "slip_names" in fixture:
        out["slip_names"] = slip_names(fixture)
    if "slip_scope" in fixture:
        out["slip_scope"] = slip_scope(fixture)
    if "slip_consent" in fixture:
        out["slip_consent"] = slip_consent(fixture)
    if "tax_filing" in fixture:
        out["tax_filing"] = tax_filing(fixture)
    if "saved_reports" in fixture:
        out["saved_reports"] = saved_reports(fixture)
    if "int5" in fixture:
        out["int5"] = historical_replay(fixture)
    if "handoff" in fixture:
        out["handoff"] = handoff(fixture)
    if "recurring" in fixture:
        out["recurring"] = recurring(fixture)
    if "fx_feed" in fixture:
        out["fx_feed"] = fx_feed(fixture)
    if "ownership_history" in fixture:
        out["ownership_history"] = ownership_history(fixture)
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


# ---- BR-INT-7 bitemporal ownership, holder and scope (AT-BR-INT-7) ----
OWN_KINDS = ("legal_owner", "beneficial_owner")       # the holder of an account is its legal owner (BR-0.3)


def _own_refusal(rev, parties):
    """The refusal of one ownership revision before it is stored, in the order the command checks: each event's fields
    (VALIDATION_FAILED, naming the field), then a second event for the same party, kind and date in one revision
    (OWNERSHIP_TIE). None when the fields are valid."""
    for ev in rev["events"]:
        if ev.get("kind") not in OWN_KINDS:
            return "VALIDATION_FAILED:kind"
        if ev.get("event") not in ("set", "ended"):
            return "VALIDATION_FAILED:event"
        if ev.get("party") not in parties:
            return "VALIDATION_FAILED:party_id"
        try:
            _date(ev["effective_from"])
        except Exception:  # noqa: BLE001 - any malformed date is the same refusal
            return "VALIDATION_FAILED:effective_from"
        if ev["event"] == "set":
            x = D(ev.get("share", "0"))
            if x <= 0 or x > 100:
                return "VALIDATION_FAILED:share"
        elif ev.get("share") is not None:
            return "VALIDATION_FAILED:share"
    keys = [(ev["party"], ev["kind"], ev["effective_from"]) for ev in rev["events"]]
    if len(keys) != len(set(keys)):
        return "OWNERSHIP_TIE"
    return None


def _own_at(events, account, date, version):
    """party -> share per kind on a business date at a recorded revision: per (party, kind) the latest applicable event by
    effective date, then recorded revision, then sequence; an 'ended' event removes the party."""
    best = {}
    for x in events:
        if x["account"] == account and x["version"] <= version and x["effective_from"] <= date:
            k = (x["party"], x["kind"])
            if k not in best or (x["effective_from"], x["version"], x["seq"]) > (best[k]["effective_from"], best[k]["version"], best[k]["seq"]):
                best[k] = x
    out = {k: {} for k in OWN_KINDS}
    for (party, kind), x in sorted(best.items()):
        if x["event"] == "set":
            out[kind][party] = D(x["share"])
    return out


def ownership_history(fixture):
    """Revisions in order; each accepted revision is one recorded version. Returns the outcome of every revision and the
    answer to every query (shares per kind, the unknown residual per kind, the scope; RP-01 unallocated value)."""
    spec = fixture["ownership_history"]
    parties = set(spec["parties"])
    own, scope, outcome, version, seq, at = [], [], {}, 0, 0, {}
    for rev in spec["revisions"]:
        if rev.get("scope"):
            sc = rev["scope"]
            if sc not in ("individual", "joint", "corporate"):
                outcome[rev["step"]] = "VALIDATION_FAILED:ownership_scope"; continue
            if any(x["account"] == rev["account"] and x["effective_from"] == rev["effective_from"] and x["version"] == version + 1 for x in scope):
                outcome[rev["step"]] = "SCOPE_TIE"; continue
            version += 1; seq += 1
            scope.append({"account": rev["account"], "scope": sc, "effective_from": rev["effective_from"], "version": version, "seq": seq})
            outcome[rev["step"]] = "accepted"; at[rev["step"]] = version
            continue
        bad = _own_refusal(rev, parties)
        if bad:
            outcome[rev["step"]] = bad; continue
        trial, v = list(own), version + 1
        for ev in rev["events"]:
            seq += 1
            trial.append({"account": rev["account"], "party": ev["party"], "kind": ev["kind"], "event": ev["event"],
                          "share": ev.get("share"), "effective_from": ev["effective_from"], "version": v, "seq": seq})
        over = False
        for kind in {ev["kind"] for ev in rev["events"]}:
            for d in sorted({x["effective_from"] for x in trial if x["account"] == rev["account"] and x["kind"] == kind}):
                if sum(_own_at(trial, rev["account"], d, v)[kind].values(), ZERO) > 100:
                    over = True
        if over:
            outcome[rev["step"]] = "OWNERSHIP_OVER_100"; continue
        own, version = trial, v
        outcome[rev["step"]] = "accepted"; at[rev["step"]] = version
    answers = {}
    for qy in spec["queries"]:
        v = at[qy["after"]]
        sh = _own_at(own, qy["account"], qy["date"], v)
        cur = [s for s in scope if s["account"] == qy["account"] and s["version"] <= v and s["effective_from"] <= qy["date"]]
        sc = max(cur, key=lambda s: (s["effective_from"], s["version"], s["seq"]))["scope"] if cur else "individual"
        a = {"scope": sc}
        for kind in OWN_KINDS:
            a[kind] = {p: f"{x:.4f}" for p, x in sorted(sh[kind].items())}
            a[f"residual_{kind}"] = f"{100 - sum(sh[kind].values(), ZERO):.4f}"
        if "balance" in qy:                                   # RP-01: the beneficially unallocated part of the balance
            a["unallocated"] = f"{D(qy['balance']) * (100 - sum(sh['beneficial_owner'].values(), ZERO)) / 100:.2f}"
        answers[qy["name"]] = a
    return {"outcome": outcome, "versions": at, "answers": answers}


def oracle_sha256():
    """the oracle as a whole: this file and the loan reference it dispatches to"""
    d = hashlib.sha256()
    for p in (os.path.abspath(__file__), os.path.join(os.path.dirname(os.path.abspath(__file__)), "loan_reference.py"),
              os.path.join(os.path.dirname(os.path.abspath(__file__)), "property_reference.py")):
        with open(p, "rb") as f:
            d.update(f.read())
    return d.hexdigest()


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


def _slip_state(steps):
    """The current tax slips after a list of steps, in the order they were first recorded (BR-TAX-2, 1.30): record; amend
    (new amounts, and new names when given: the instruction stays only for the same persons); instruct (shares); withdraw."""
    cur = {}
    for st in steps:
        do = st.get("do", "record")
        if do == "record":
            cur[st["name"]] = {"account": st["account"], "slip_type": st["slip_type"], "names": sorted([st.get("taxpayer", "P1")] + st.get("others", [])),
                               "amounts": {c: D(x) for c, x in st["amounts"].items()}, "currency": st.get("currency"), "split": None}
            continue
        sl = cur[st["slip"]]
        if do == "amend":
            names = sorted([st["taxpayer"]] + st.get("others", [])) if "taxpayer" in st else sl["names"]
            sl.update(amounts={c: D(x) for c, x in st["amounts"].items()}, split=sl["split"] if names == sl["names"] else None, names=names)
        else:
            sl["split"] = {q: D(x) for q, x in st["shares"].items()} if do == "instruct" else None
    first, out = set(), []
    for n, sl in cur.items():
        key = (sl["account"], sl["slip_type"], tuple(sl["names"]))
        out.append(dict(sl, name=n, duplicate=key in first))
        first.add(key)
    return out


def _slip_owners(slips, acc, ccy, ch, ledger, hidden=False):
    """BR-TAX-2 (Owner, 2026-12-22): whose taxable income of one account, currency and character it is, from the year's slips.
    None: no slip for the account. Else (basis or reason, {person: fraction}): the slips that show the character decide
    (none does: every slip of the account); a slip's income is its instruction's, else its one named person's; two names
    without an instruction wait; separate slips of several persons give each their own amount only when these add up to
    the ledger. Two classes that show the same income count once per person; that they show separate income is not known."""
    mine = [s for s in slips if s["account"] == acc and not s["duplicate"]]
    if not mine:
        return None
    shown = [s for s in mine if ch in s["amounts"] and (s["currency"] or ccy) == ccy]
    use = shown or mine
    vec = [s["split"] or ({s["names"][0]: D(100)} if len(s["names"]) == 1 else None) for s in use]
    if None in vec:
        return "SLIP_NAMES_SEVERAL", {}
    basis = "SPLIT_INSTRUCTION" if any(s["split"] for s in use) else "SLIP_NAME"
    if all(v == vec[0] for v in vec):
        return basis, {q: x / 100 for q, x in vec[0].items()}
    if not shown:
        return "SLIP_CHARACTER_MISSING", {}
    if hidden:
        return "SLIP_PARTIAL_SCOPE", {}
    per = defaultdict(lambda: defaultdict(lambda: ZERO))
    for s, v in zip(use, vec):
        for q, x in v.items():
            per[q][s["slip_type"]] += s["amounts"][ch] * x / 100
    part = {q: max(t.values()) for q, t in per.items()}
    if sum(part.values()) != ledger or not ledger:
        return "SLIP_OVERLAP_UNKNOWN" if sum(part.values()) < ledger <= sum(sum(t.values()) for t in per.values()) else "SLIP_DIFFERENCE", {}
    return basis, {q: x / ledger for q, x in part.items() if x}


def slip_names(fixture):
    """AT-BR-S10 slip_name (BR-TAX-2, 1.30): interest and dividends of one year on accounts with recorded tax shares; the slips
    are recorded, instructed, withdrawn and amended step by step. At every checkpoint, for the full view and for one
    taxpayer: taxable income per person and account with its basis, what stays unresolved and why, and each slip's
    status against the account's income less the other persons' slips of the same class. A person sees an unresolved amount
    only when a slip of the account names them, or, without a slip, when a tax share is recorded for them or for nobody.
    "<checkpoint>_ai" is what an AI host consented to that person only reads (1.34): the person's own income without its
    basis, the slips that name the person without a comparison, and in one neutral line the rest of an account that concerns them."""
    sn = fixture["slip_names"]
    led = defaultdict(lambda: ZERO)
    for i in sn["income"]:
        led[(i["account"], i["character"])] += D(i["amount"])
    m = lambda x: f"{x.quantize(D('0.01'))}"  # noqa: E731
    out = {}
    for cp in sn["checkpoints"]:
        slips = _slip_state(sn["steps"][:cp["after"]])
        taxable, unresolved, basis, seen_by = {}, {}, {}, {}
        for (acc, ch), amt in sorted(led.items()):
            o = _slip_owners(slips, acc, "CAD", ch, amt)
            if o is None:
                sh = {q: D(x) / 100 for q, x in sn["allocations"].get(acc, {}).items()}
                if not sh:
                    unresolved[f"{acc}|TAX_ALLOCATION_UNKNOWN|{ch}"], seen_by[acc] = m(amt), None
                o = ("RECORDED_SHARE", sh)
            elif not o[1]:
                unresolved[f"{acc}|{o[0]}|{ch}"] = m(amt)
                seen_by[acc] = {q for s in slips if s["account"] == acc and not s["duplicate"] for q in s["names"]}
            for q, f in o[1].items():
                taxable[f"{q}|{acc}|{ch}"], basis[f"{q}|{acc}|{ch}"] = m(amt * f), o[0]
        status, wait = {}, {}
        for s in slips:
            k = f"{s['name']}"
            if s["duplicate"]:
                status[k] = "DUPLICATE"
                continue
            other = defaultdict(lambda: ZERO)
            for x in slips:
                if x is not s and not x["duplicate"] and (x["account"], x["slip_type"]) == (s["account"], s["slip_type"]):
                    for c, v in x["amounts"].items():
                        other[c] += v
            chars = set(s["amounts"]) | {c for a, c in led if a == s["account"]}
            status[k] = "MATCHED" if all(led.get((s["account"], c), ZERO) - other[c] == s["amounts"].get(c, ZERO) for c in chars) else "MISMATCH"
            wait[k] = "SPLIT_INSTRUCTION" if s["split"] else "SLIP_NAME" if len(s["names"]) == 1 else "AWAITING_INSTRUCTION"
        missing = sorted({"|".join(k.split("|")[:2]) for k, b in basis.items() if b == "RECORDED_SHARE"})
        full = {"taxable": taxable, "basis": basis, "unresolved": unresolved, "slips": status, "attribution": wait, "missing": missing}
        who = cp.get("taxpayer")
        if who:
            own = {k: x for k, x in taxable.items() if k.startswith(who + "|")}
            named = [s for s in slips if who in s["names"]]
            at = {s["account"] for s in named}
            rest = {(acc, ch): amt - sum((o[1].get(who, ZERO) * amt for o in [_slip_owners(slips, acc, "CAD", ch, amt) or
                                          ("", {q: D(x) / 100 for q, x in sn["allocations"].get(acc, {}).items()})]), ZERO) for (acc, ch), amt in led.items()}
            out[cp["name"] + "_ai"] = {
                "taxable": dict(sorted(own.items())), "basis": {k: None for k in sorted(own)},
                "unresolved": {f"{acc}|OUTSIDE_CONSENT|{ch}": m(x) for (acc, ch), x in sorted(rest.items())
                               if x and (f"{who}|{acc}|{ch}" in own or acc in at or who in sn["allocations"].get(acc, {who: 0}))},
                "slips": {s["name"]: "DUPLICATE" if s["duplicate"] else "PARTIAL_SCOPE" for s in sorted(named, key=lambda s: s["name"])},
                "attribution": {k: x for k, x in sorted(wait.items()) if k in {s["name"] for s in named}},
                "missing": sorted({"|".join(k.split("|")[:2]) for k in own if k.split("|")[1] not in at})}
            mine = {s["name"] for s in slips if who in s["names"] or who in (s["split"] or {})}
            full = {"taxable": {k: x for k, x in taxable.items() if k.startswith(who + "|")}, "basis": {k: x for k, x in basis.items() if k.startswith(who + "|")},
                    "unresolved": {k: x for k, x in unresolved.items() if seen_by[k.split("|")[0]] is None or who in seen_by[k.split("|")[0]]},
                    "slips": {k: x for k, x in status.items() if k in mine}, "attribution": {k: x for k, x in wait.items() if k in mine},
                    "missing": [k for k in missing if k.startswith(who + "|")]}
        out[cp["name"]] = {k: dict(sorted(v.items())) if isinstance(v, dict) else v for k, v in full.items()}
    return out


def slip_scope(fixture):
    """AT-BR-S10 slip_scope (BR-TAX-2, 1.34; review findings R03-04, R03-05, R03-07, R03-N02, R03-N04). One year of dated income on accounts whose
    recorded tax shares change during the year, one of them in two currencies, and slips told apart by the persons named,
    account, class, currency and jurisdiction. Written from the requirement on its own, without the functions above.
    Per reader (the Owner for one taxpayer, or an AI host consented to that taxpayer only): whose taxable income it is and why,
    what stays unresolved, the status of the slips shown, how much of a slip's difference is shown, the slips a tax summary
    expects and the accounts the reports cover. What the AI host reads follows from the taxpayer's own income, the recorded
    tax shares and the slips that name the taxpayer, and from nothing else: no basis, no comparison, and one neutral line
    for income that is not its taxpayer's."""
    sp = fixture["slip_scope"]
    m = lambda x: f"{x.quantize(D('0.01'))}"  # noqa: E731
    ac = lambda a, c: a if c == fixture["accounts"][a]["currency"] else f"{a}/{c}"  # noqa: E731
    slips, seen = [], set()
    for x in sp["slips"]:
        s = {"name": x["name"], "account": x["account"], "currency": x.get("currency", "CAD"), "form": (x.get("jurisdiction", "CA"), x["slip_type"]),
             "names": frozenset(x["named"]), "split": {q: D(v) for q, v in x["split"].items()} if x.get("split") else None,
             "amounts": {c: D(v) for c, v in x["amounts"].items()}, "explained": x.get("explained", {})}
        key = (s["account"], s["currency"], s["form"], s["names"])
        s["duplicate"] = key in seen
        seen.add(key)
        slips.append(s)
    first = [s for s in slips if not s["duplicate"]]

    def recorded(acc, day):
        return {p["party"]: D(p["share"]) for p in sp["tax_shares"].get(acc, []) if p["from"] <= day and day <= p.get("to", "9999")}

    ledger = defaultdict(lambda: ZERO)
    for i in sp["income"]:
        ledger[(i["account"], i["currency"], i["character"])] += D(i["amount"])

    def owners(acc, cur, ch):
        """-> None (no slip of the account), a reason, or (basis, {person: part of the ledger amount})"""
        mine = [s for s in first if s["account"] == acc]
        if not mine:
            return None
        shown = [s for s in mine if s["currency"] == cur and ch in s["amounts"]]
        by = [(s, s["split"] or ({next(iter(s["names"])): D(100)} if len(s["names"]) == 1 else None)) for s in shown or mine]
        if any(v is None for _, v in by):
            return "SLIP_NAMES_SEVERAL"
        basis = "SPLIT_INSTRUCTION" if any(s["split"] for s, _ in by) else "SLIP_NAME"
        amt = ledger[(acc, cur, ch)]
        if len({tuple(sorted(v.items())) for _, v in by}) == 1:
            return basis, {q: amt * x / 100 for q, x in by[0][1].items()}
        if not shown:
            return "SLIP_CHARACTER_MISSING"
        forms = defaultdict(lambda: defaultdict(lambda: ZERO))             # the same income on two forms counts once per person
        for s, v in by:
            for q, x in v.items():
                forms[q][s["form"]] += s["amounts"][ch] * x / 100
        # each slip is true, but two forms of a person may show the same income or separate income: the person has at least
        # the largest form and at most all forms together
        parts = {q: max(f.values()) for q, f in forms.items()}
        if sum(parts.values()) == amt:
            return basis, parts
        most = sum((x for f in forms.values() for x in f.values()), ZERO)
        return "SLIP_OVERLAP_UNKNOWN" if sum(parts.values()) < amt <= most else "SLIP_DIFFERENCE"

    def read(who, ai):
        taxable, basis, unresolved = defaultdict(lambda: ZERO), {}, defaultdict(lambda: ZERO)
        for (acc, cur, ch), amt in ledger.items():
            o = owners(acc, cur, ch)
            k = f"{ac(acc, cur)}"
            if isinstance(o, str):
                if any(who in s["names"] for s in first if s["account"] == acc):
                    unresolved[f"{k}|{o}|{ch}"] += amt
            elif o:
                if o[1].get(who):
                    taxable[f"{k}|{ch}"], basis[f"{k}|{ch}"] = o[1][who], o[0]
            else:
                for i in sp["income"]:
                    if (i["account"], i["currency"], i["character"]) != (acc, cur, ch):
                        continue
                    sh = recorded(acc, i["date"])
                    if who in sh:
                        taxable[f"{k}|{ch}"] += D(i["amount"]) * sh[who] / 100
                        basis[f"{k}|{ch}"] = "RECORDED_SHARE"
                    if not sh:
                        unresolved[f"{k}|TAX_ALLOCATION_UNKNOWN|{ch}"] += D(i["amount"])
                    elif who in sh and sum(sh.values()) < 100:
                        unresolved[f"{k}|UNALLOCATED_SHARE|{ch}"] += D(i["amount"]) * (100 - sum(sh.values())) / 100
        if ai:                                                             # nothing that depends on a slip in another name
            unresolved, basis = defaultdict(lambda: ZERO), {k: None for k in taxable}
            for (acc, cur, ch), amt in ledger.items():
                k = f"{ac(acc, cur)}|{ch}"
                days = [recorded(acc, i["date"]) for i in sp["income"] if (i["account"], i["currency"], i["character"]) == (acc, cur, ch)]
                concerned = taxable.get(k) or any(not d or d.get(who) for d in days) or any(who in s["names"] for s in first if s["account"] == acc)
                if concerned and amt > taxable.get(k, ZERO):
                    unresolved[f"{ac(acc, cur)}|OUTSIDE_CONSENT|{ch}"] = amt - taxable.get(k, ZERO)
        status, shows = {}, {}
        for s in slips:
            if who not in s["names"] and (ai or who not in (s["split"] or {})):
                continue                                                   # an AI host reads a slip only of a person named on it
            if s["duplicate"]:
                status[s["name"]] = "DUPLICATE"
                continue
            if ai:
                status[s["name"]] = "PARTIAL_SCOPE"
                continue
            peers = [x for x in first if x is not s and (x["account"], x["currency"], x["form"]) == (s["account"], s["currency"], s["form"])]
            chars = set(s["amounts"]) | {c for a, cu, c in ledger if (a, cu) == (s["account"], s["currency"])}
            diff = [c for c in chars if ledger.get((s["account"], s["currency"], c), ZERO) - sum((x["amounts"].get(c, ZERO) for x in peers), ZERO)
                    != s["amounts"].get(c, ZERO)]
            overlap = set()                                                # no form shows the whole income, together they may
            for c in diff:
                by_form = defaultdict(lambda: ZERO)
                for x in first:
                    if (x["account"], x["currency"]) == (s["account"], s["currency"]) and c in x["amounts"]:
                        by_form[x["form"]] += x["amounts"][c]
                if c in s["amounts"] and max(by_form.values()) < ledger.get((s["account"], s["currency"], c), ZERO) <= sum(by_form.values()):
                    overlap.add(c)
            left = [c for c in diff if c not in s["explained"]]
            status[s["name"]] = "MATCHED" if not diff else "EXPLAINED_DIFFERENCE" if not left else "MISMATCH" if set(left) - overlap else "OVERLAP_UNKNOWN"
            for c in diff:
                shows[f"{s['name']}|{c}"] = sorted(["tax_character", "slip", "ledger"] + (["explained"] if c in s["explained"] else [])
                                                   + (["overlap"] if c in overlap else []))
        missing = sorted({k.split("|")[0] for k, b in basis.items() if b == "RECORDED_SHARE"}) if not ai else sorted(
            {k.split("|")[0] for k, x in taxable.items() if x and not any(who in s["names"] and s["account"] == k.split("|")[0].split("/")[0] for s in first)})
        filed = {d["account"] for d in sp["documents"] if d["taxpayer"] == who}
        yr = str(sp["tax_year"])
        related = {a for a, ps in sp["tax_shares"].items() for p in ps if p["party"] == who and p["from"] <= f"{yr}-12-31" and p.get("to", "9999") >= f"{yr}-01-01"}
        related |= {s["account"] for s in slips if who in s["names"] or (who in (s["split"] or {}) and not ai)}
        currencies = {a: x.get("currencies", [x["currency"]]) for a, x in fixture["accounts"].items()}
        covers = {ac(a, c) for a in related for c in currencies[a]} | {k.split("|")[0] for k in unresolved} | {k.split("|")[0] for k in taxable}
        return {"taxable": {k: m(v) for k, v in sorted(taxable.items())}, "basis": dict(sorted(basis.items())),
                "unresolved": {k: m(v) for k, v in sorted(unresolved.items())}, "slips": dict(sorted(status.items())),
                "shows": dict(sorted(shows.items())), "missing": missing, "summary_missing": [a for a in missing if a not in filed],
                "covers": sorted(covers),
                "documents": sorted(d["name"] for d in sp["documents"] if d["taxpayer"] == who)}

    return {**{q: read(q, False) for q in sp["parties"]}, "ai": read(sp["ai_viewer"], True)}


def slip_consent(fixture):
    """AT-BR-S10 slip_consent (BR-MEM-4, 1.34; review findings R03-N01, R03-N02). Slips in another person's name are recorded or
    amended one after the other; none changes the income of the taxpayer an AI host is consented to. Per step, that AI host's
    view after it (slip_scope above); "same" says that the step leaves the view as it was. "compared": the taxpayer's slips after the
    last step as the Owner, or an AI host consented to every person, reads them."""
    sc = fixture["slip_consent"]
    cur, out, last = list(sc["slips"]), {}, None
    for st in [{"name": "start", "slip": None}] + sc["steps"]:
        if st["slip"]:
            cur = [x for x in cur if x["name"] != st["slip"].get("amends")] + [st["slip"]]
        view = slip_scope({**fixture, "slip_scope": {**sc, "slips": cur}})["ai"]
        out[st["name"]] = {"view": view, "same": last is None or last == view}
        last = view
    out["compared"] = slip_scope({**fixture, "slip_scope": {**sc, "slips": cur}})[sc["ai_viewer"]]["slips"]
    return out


def tax_income(fixture, visible=None, year=None):
    """BR-TAX-1, BR-TAX-2, BR-TAX-3, BR-INV-2 (AT-BR-S27, AT-BR-S10). Income items of a calendar tax year (recorded
    distributions; interest journals): a return of capital is not income and reduces the taxpayer's average-cost pool
    (a pool turning negative is flagged ACB_NEGATIVE, not reset); an unknown character goes to review; a registered regime
    keeps the income outside taxable income (it stays in the economic view); taxable income of an account and year with a slip
    is attributed by the slip (_slip_owners, 1.30), otherwise, like a return of capital always, by the tax allocation
    recorded for the item's date only: none is unresolved, a part not allocated stays unresolved, never split.
    Foreign amounts are converted on the tax basis of the item's date, per taxpayer share, half-even to the cent. A slip
    is compared with the account's income by character less the slips of the same class in other names, and never adds
    income; a second slip of the same persons, account and class that does not supersede is DUPLICATE; taxable income on an account with no slip is MISSING_EVIDENCE. As in every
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
    recorded = [x for x in ti.get("slips", []) if str(x.get("tax_year", ti["tax_year"])) == y and x["account"] in vis]
    hidden = {x["account"] for x in ti.get("lots", []) + items if x["date"][:4] == y and not lines(x) <= vis}
    state = _slip_state([dict(x, name=str(n)) for n, x in enumerate(recorded)])
    led_all = defaultdict(lambda: ZERO)
    for d in in_year:
        if regime.get(d["account"]) == "taxable" and d["character"] != "unknown":
            led_all[(d["account"], d["character"])] += D(d["amount"])
    taxable, roc, outside, review, unresolved, economic, totals = (defaultdict(lambda: ZERO) for _ in range(7))
    fx_missing, no_slip = set(), defaultdict(lambda: ZERO)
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
            if ch != "return_of_capital":
                for p, sh in sh_.items():
                    no_slip[(p, acc)] += amt * D(sh) / 100
                own = _slip_owners(state, acc, cur_of[acc], ch, led_all[(acc, ch)], acc in hidden)
                if own and not own[1]:
                    unresolved[f"{acc}|{own[0]}|{ch}"] += amt
                    continue
                if own:
                    sh_ = {p: f * 100 for p, f in own[1].items()}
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

    def slips(state):
        out = {}
        for sl in state:
            key = base = f"{sl['names'][0]}|{sl['account']}|{sl['slip_type']}"
            n = 1
            while key in out:                   # a second slip of the same persons, account and class
                n += 1
                key = f"{base}#{n}"
            if sl["duplicate"]:
                out[key] = "DUPLICATE"
                continue
            if sl["account"] in hidden:        # a journal of the year on this account is out of view: no comparison
                out[key] = "PARTIAL_SCOPE"
                continue
            other = defaultdict(lambda: ZERO)
            for x in state:
                if x is not sl and not x["duplicate"] and (x["account"], x["slip_type"]) == (sl["account"], sl["slip_type"]):
                    for c, v in x["amounts"].items():
                        other[c] += v
            chars = set(sl["amounts"]) | {c for a, c in led_all if a == sl["account"]}
            ok = all(led_all.get((sl["account"], c), ZERO) - other[c] == sl["amounts"].get(c, ZERO) for c in chars)
            out[key] = "MATCHED" if ok else "MISMATCH"
        for (p, acc), x in sorted(no_slip.items()):
            if x and acc not in {sl["account"] for sl in state}:
                out[f"{p}|{acc}"] = "MISSING_EVIDENCE"
        return dict(sorted(out.items()))

    return {"pools": pools_out, "taxable": {k: m(x) for k, x in sorted(taxable.items())},
            "totals": {k: (None if k in fx_missing else m(x)) for k, x in sorted(totals.items())},
            "roc": {k: m(x) for k, x in sorted(roc.items())},
            "outside": {k: m(x) for k, x in sorted(outside.items())}, "review": {k: m(x) for k, x in sorted(review.items())},
            "unresolved": {k: m(x) for k, x in sorted(unresolved.items())},
            "economic": {k: m(x) for k, x in sorted(economic.items())},
            "slips_before": slips([]), "slips_after": slips(state)}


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


def clean_group(fixture):
    """BR-AI-1, BR-IN-4 (AT-BR-S08 clean_group). Batches of whole statements, read one after another; nothing is approved until
    all are read. After each batch, over every statement read so far:
    - a transfer line and the line of the other account's statement in the same batch (opposite amount, at most 7 days apart)
      are one transfer;
    - a transfer line without such a partner, on a day that a statement of the other account covers, is held (COVERED): that
      statement holds every movement of its period and does not show this one;
    - a scanned statement is approved on its own, never in the group (OCR);
    - a statement whose transfer partner is not in the group is not in it either (TRANSFER_PARTNER).
    The rest is the group. At the end the group and each scanned statement without a hold are posted."""
    stm, partner, res = {}, {}, {}
    for n, b in enumerate(fixture["clean_group"]["batches"], 1):
        new = {f["name"]: f["extracts"][0] for f in b["files"]}
        stm.update(new)
        free = {(s, i) for s, e in new.items() if e["amount_source"] != "ocr" for i, x in enumerate(e["lines"])
                if x["counter"].startswith("acct:")}
        for s, i in sorted(free, key=lambda k: (new[k[0]]["lines"][k[1]]["date"], k)):
            x = new[s]["lines"][i]
            if D(x["amount"]) >= 0 or (s, i) in partner:
                continue
            fits = [(abs((_date(y["date"]) - _date(x["date"])).days), t, j) for t, j in free if (t, j) not in partner
                    for y in [new[t]["lines"][j]]
                    if x["counter"] == "acct:" + new[t]["account"] and y["counter"] == "acct:" + new[s]["account"]
                    and D(y["amount"]) == -D(x["amount"]) and abs((_date(y["date"]) - _date(x["date"])).days) <= 7]
            if fits:
                _, t, j = min(fits)
                partner[(s, i)], partner[(t, j)] = (t, j), (s, i)
        held = {}
        for s, e in stm.items():
            for i, x in enumerate(e["lines"]):
                if x["counter"].startswith("acct:") and (s, i) not in partner and any(
                        o["account"] == x["counter"][5:] and o["period_from"] <= x["date"] <= o["period_to"] for o in stm.values()):
                    held[s] = "COVERED"
        ocr = sorted(s for s, e in stm.items() if e["amount_source"] == "ocr" and s not in held)
        group = {s for s in stm if s not in held and s not in ocr}
        while True:
            alone = {s for s in group for (a, _), (t, _) in partner.items() if a == s and t not in group}
            if not alone:
                break
            group -= alone
            held.update({s: "TRANSFER_PARTNER" for s in alone})
        res[f"after_{n}"] = {"clean": sorted(group), "held": dict(sorted(held.items())), "ocr": ocr}
    bal = {a: D(b["amount"]) for a, b in fixture["baselines"].items()}
    moves, posted = 0, group | set(ocr)
    for s in sorted(posted):
        for i, x in enumerate(stm[s]["lines"]):
            bal[stm[s]["account"]] += D(x["amount"])
            if x["counter"].startswith("acct:") and (s, i) not in partner:
                bal[x["counter"][5:]] -= D(x["amount"])            # the only record of this transfer moves both accounts
            if (s, i) not in partner or (s, i) < partner[(s, i)]:
                moves += 1                                         # a transfer shown by both statements is one movement
    res["final"] = {"balances": {a: f"{v:.2f}" for a, v in sorted(bal.items())}, "movement_count": moves}
    return res


# ---- BR-RPT-4, BR-INT-5: saved reports (AT-BR-S28, AT-BR-INT-5) ----
# BR-RPT-4 names what a saved report depends on; each dependency gives its own reason (§4.1 Report run <-> Dependency)
STALE_REASON = {"ledger": "LEDGER_CHANGED_IN_SCOPE", "correction": "BACKDATED_CORRECTION", "opening": "OPENING_REVISED",
                "ownership": "OWNERSHIP_CHANGED", "tax_allocation": "TAX_ALLOCATION_CHANGED", "coverage": "COVERAGE_CHANGED",
                "fx": "FX_CHANGED", "price": "PRICE_CHANGED", "definition": "DEFINITION_CHANGED",
                "unresolved_explained": "LEDGER_CHANGED_IN_SCOPE", "unresolved_undone": "BACKDATED_CORRECTION"}


def saved_reports(fixture):
    """Each step: a report saved just before the change is CURRENT, then STALE with the dependency's reason; the saved
    result re-displays unchanged and recomputes to the same SHA-256. A change outside what the report depends on leaves it
    CURRENT. Revocation comes first: a member whose grant is withdrawn gets ACCESS_REVOKED for the status, the result and
    the archived copy, and the list shows only the id and that status (no metadata)."""
    sr = fixture["saved_reports"]
    steps = {s.get("id", s["dependency"]): {"before": "CURRENT", "after": "STALE", "reason": STALE_REASON[s["dependency"]],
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


# ------------------------------------------------------------------------------------------------ report catalog (1.17)
# The flow class of each economic type (BR §4.2 and the cash-flow rule of RP-08); the account kinds that hold cash.
FLOW_CLASS = {"opening_balance": "TRANSFER", "income": "OPERATING", "interest_income": "OPERATING", "card_spend": "OPERATING",
              "refund": "OPERATING", "consumption_expense": "OPERATING", "card_repayment": "CARD_REPAYMENT",
              "internal_transfer": "TRANSFER", "investment_subscription": "INVESTING", "loan_principal_repayment": "LOAN_PRINCIPAL",
              "transfer_to_clearing": "TRANSFER", "fx_conversion": "TRANSFER"}
LIQUID = ("bank_deposit", "cash", "e_wallet")
OWED = ("credit_card", "loan_payable")
CENT = Decimal("0.01")


def _m(x):
    return f"{Decimal(x).quantize(CENT):.2f}"


def _days(d, n):
    from datetime import timedelta
    return (_date(d) + timedelta(days=n)).isoformat()


class Legs:
    """A date-aware double-entry model of a report fixture. Each event is one journal of signed lines in the ledger sign:
    an asset line is positive when the asset grows, an account owed negative when the amount owed grows, income lines
    negative and expense lines positive; every journal balances per currency. A line's target is ("acct", name),
    ("cat", kind, name, currency), ("clear", item), ("fx",) or ("equity",). An opening of zero sets the opening date
    without a journal."""

    def __init__(self, fx):
        self.fx = fx
        self.cur = {k: v["currency"] for k, v in fx["accounts"].items()}
        self.kind = {k: v["kind"] for k, v in fx["accounts"].items()}
        self.parent = fx["s19"]["category_parents"]
        self.anchor, self.items, self.journals = {}, {}, []
        for i, e in enumerate(fx["events"]):
            self._event(i, e)

    def _j(self, i, e, et, lines, desc=None):
        tot = defaultdict(lambda: ZERO)
        for _, c, x in lines:
            tot[c] += x
        if any(tot.values()):
            raise ValueError(f"journal {e.get('name')} does not balance")
        self.journals.append({"name": e.get("name") or f"open:{e['account']}", "seq": i, "date": e["date"], "et": et,
                              "desc": desc or e.get("description", "Synthetic"), "lines": lines})

    def _event(self, i, e):
        t, d = e["type"], e["date"]
        A = lambda n: ("acct", n)                                                  # noqa: E731
        C = lambda k, n, c: ("cat", k, n, c)                                       # noqa: E731
        amt = D(e.get("amount", "0"))
        if t == "opening":
            a = e["account"]; c = self.cur[a]; self.anchor[a] = d
            if amt:
                s = -1 if self.kind[a] in OWED else 1
                self._j(i, e, "opening_balance", [(A(a), c, s * amt), (("equity",), c, -s * amt)], "Opening")
        elif t in ("income", "interest_income"):
            c = self.cur[e["account"]]
            self._j(i, e, t, [(A(e["account"]), c, amt), (C("income", e["category"], c), c, -amt)])
        elif t == "card_purchase":
            c = self.cur[e["card"]]
            self._j(i, e, "card_spend", [(C("expense", e["category"], c), c, amt), (A(e["card"]), c, -amt)])
        elif t == "card_refund":
            c = self.cur[e["card"]]
            self._j(i, e, "refund", [(A(e["card"]), c, amt), (C("expense", e["category"], c), c, -amt)])
        elif t == "bank_purchase":
            c = self.cur[e["account"]]
            self._j(i, e, "consumption_expense", [(A(e["account"]), c, -amt), (C("expense", e["category"], c), c, amt)])
        elif t == "card_repayment":
            c = self.cur[e["card"]]
            self._j(i, e, "card_repayment", [(A(e["card"]), c, amt), (A(e["from"]), c, -amt)])
        elif t in ("internal_transfer", "investment_subscription"):
            c = self.cur[e["from"]]
            self._j(i, e, t, [(A(e["to"]), c, amt), (A(e["from"]), c, -amt)])
        elif t == "mortgage_payment":
            c = self.cur[e["account"]]; pr, it_ = D(e["principal"]), D(e["interest"])
            self._j(i, e, "loan_principal_repayment", [(A(e["account"]), c, -(pr + it_)), (A(e["loan"]), c, pr),
                                                       (C("expense", e["category"], c), c, it_)])
        elif t == "unexplained_out":
            c = self.cur[e["account"]]
            self.items[e["item"]] = {"account": e["account"], "currency": c, "opened": d, "amount": amt, "direction": "out"}
            self._j(i, e, "transfer_to_clearing", [(A(e["account"]), c, -amt), (("clear", e["item"]), c, amt)])
        elif t == "fx_conversion":
            x, y = D(e["from_amount"]), D(e["to_amount"]); cf, ct = self.cur[e["from"]], self.cur[e["to"]]
            self._j(i, e, "fx_conversion", [(A(e["from"]), cf, -x), (("fx",), cf, x), (A(e["to"]), ct, y), (("fx",), ct, -y)])
        else:
            raise ValueError(f"event type {t} is not modelled by the report catalog of {ORACLE_VERSION}")

    # ---- primitives
    def accts(self, j):
        return {t[1] for t, _, _ in j["lines"] if t[0] == "acct"}

    def bal(self, a, d):
        """(status, ledger balance) at the end of day d."""
        if a not in self.anchor or d < self.anchor[a]:
            return "BEFORE_OPENING", None
        return "ok", sum((x for j in self.journals if j["date"] <= d for t, _, x in j["lines"] if t == ("acct", a)), ZERO)

    def presented(self, a, d):
        st, b = self.bal(a, d)
        if st != "ok":
            return st, None, None
        if self.kind[a] in OWED:
            return st, ("liability" if -b >= 0 else "asset"), abs(b)
        return st, "asset", b

    def visible(self, j, vis):
        return self.accts(j) <= set(vis)

    def in_scope(self, j, vis, sc):
        acc = self.accts(j)
        if not acc:
            return any(t[0] == "clear" and self.items[t[1]]["account"] in sc for t, _, _ in j["lines"])
        return acc <= set(vis) and bool(acc & set(sc))

    def subtree(self, name, cur):
        names, grew = {name}, True
        while grew:
            more = {k for k, p in self.parent.items() if p in names} - names
            grew = bool(more); names |= more
        return {(k, n, cur) for k in ("income", "expense") for n in names}

    def path(self, name):
        out = [name]
        while out[-1] in self.parent:
            out.append(self.parent[out[-1]])
        return out

    def owners(self, a, kind="owners"):
        return {p for p, s in self.fx["accounts"][a].get(kind, {}).items() if D(s) > 0}

    def items_open(self, sc, d):
        return {k: it for k, it in sorted(self.items.items()) if it["account"] in sc and it["opened"] <= d}

    def market(self, a, d):
        """(units, cost, market value) of an investment account at d; a lot counts from its date, at the latest price."""
        iv = self.fx.get("investments", {})
        lot = iv.get("lot")
        if not lot or lot["account"] != a or lot["date"] > d:
            return ZERO, ZERO, ZERO
        px = [p for p in iv["prices"] if p["date"] <= d]
        if not px:
            return D(lot["units"]), D(lot["cost"]), None
        return D(lot["units"]), D(lot["cost"]), D(lot["units"]) * D(max(px, key=lambda p: p["date"])["price"])

    def rate(self, c, rc, d):
        """(rate, quality) of c in rc at d: the latest reference quote on or before d, stale after 7 days."""
        if c == rc:
            return Decimal("1"), "IDENTITY"
        qs = [q for q in self.fx.get("fx_quotes", []) if q["base"] == c and q["quote"] == rc and q["as_of"] <= d]
        if not qs:
            return None, "MISSING"
        q = max(qs, key=lambda q: q["as_of"])
        return D(q["rate"]), ("STALE" if (_date(d) - _date(q["as_of"])).days > 7 else "REFERENCE")


def _periods(d0, d1, cmp):
    if cmp is None:
        return [("all", d0, d1)]
    out, y, m = [], int(d0[:4]), int(d0[5:7])
    while True:
        if cmp == "month":
            p0 = f"{y:04d}-{m:02d}-01"; n = (y + (m == 12), 1 if m == 12 else m + 1)
            p1 = _days(f"{n[0]:04d}-{n[1]:02d}-01", -1); key = f"{y:04d}-{m:02d}"
        else:
            p0, p1, key = f"{y:04d}-01-01", f"{y:04d}-12-31", f"{y:04d}"
        if p0 > d1:
            return out
        out.append((key, max(p0, d0), min(p1, d1)))
        y, m = (n if cmp == "month" else (y + 1, 1))


def report_catalog(fixture):
    """AT-BR-S19: the expected projection of every run of fixture["s19"]: per report the owner without a filter, with each
    of its filters, the restricted member (fixture["member_accounts"]) and the owner in zh-Hans. Run key:
    "<code>|<owner|member>|<en|zh-Hans>|<filter or ->"."""
    L = Legs(fixture)
    spec = fixture["s19"]
    allv = sorted(fixture["accounts"])
    zh = fixture["labels"]["categories"]
    runs = {}
    for code, r in sorted(spec["reports"].items()):
        variants = [("owner", "en", None)] + [("owner", "en", f) for f in r["filters"]] \
            + [("member", "en", None), ("owner", "zh-Hans", None)]
        for actor, lang, fn in variants:
            vis = allv if actor == "owner" else sorted(fixture["member_accounts"])
            flt = dict(spec["filters"][fn]) if fn else {}
            key = f"{code}|{actor}|{lang}|{fn or '-'}"
            runs[key] = _run(L, code, dict(r["params"]), flt, vis, actor, lang, (lambda n: zh.get(n, n)) if lang == "zh-Hans" else (lambda n: n))
    return {"runs": runs, "titles": fixture["labels"]["titles"]}


def _scope(L, vis, f, d):
    out = []
    for a in vis:
        spec = L.fx["accounts"][a]; inst = L.fx["institutions"][spec["institution"]]
        if f.get("currency") and spec["currency"] != f["currency"]: continue
        if f.get("institution_id") and spec["institution"] != f["institution_id"]: continue
        if f.get("jurisdiction") and inst["jurisdiction"] != f["jurisdiction"]: continue
        if f.get("account_ids") and a not in f["account_ids"]: continue
        if d >= L.fx["ownership_from"]:
            if f.get("holder_party_id") and f["holder_party_id"] not in L.owners(a): continue
            if f.get("taxpayer_party_id") and f["taxpayer_party_id"] not in L.owners(a, "tax_allocation"): continue
        elif f.get("holder_party_id") or f.get("taxpayer_party_id"):
            continue
        out.append(a)
    return out


def _run(L, code, prm, flt, vis, actor, lang, lab):
    point = code in ("RP-01", "RP-03", "RP-10", "RP-13", "RP-14", "RP-15", "RP-20")
    tax = code in ("RP-16", "RP-17")
    if tax:
        flt.setdefault("taxpayer_party_id", prm["taxpayer_party_id"])
        d0, d1 = f"{prm['tax_year']}-01-01", f"{prm['tax_year']}-12-31"
    elif point:
        d1 = prm["as_of"]; d0 = prm.get("date_from") if code == "RP-13" else None
    else:
        d1 = prm["date_to"]; d0 = prm.get("date_from", d1[:4] + "-01-01")
    cmp = prm.get("compare", "month" if code == "RP-02" else None)
    cat = L.subtree(*flt["category"]) if "category" in flt else None
    sc = _scope(L, vis, flt, d1)
    prm["partial_view"] = actor != "owner"
    b = globals()["_rp" + code[3:]](L, prm, flt, sc, vis, d0, d1, cmp, cat, lab)
    acs = b.pop("acs", sc)
    # completeness (BR-RPT-3): days no final statement covers, open Unresolved Funds, accounts not open, partial view
    flags = set(b.pop("flags", []))
    if any(_gaps(L, a, None if point else d0, d1) for a in acs):
        flags.add("COVERAGE_GAP")
    if L.items_open(acs, d1):
        flags.add("UNRESOLVED_FUNDS_OPEN")
    if any(L.bal(a, d1)[0] != "ok" for a in acs):
        flags.add("ACCOUNTS_EXCLUDED")
    if actor == "member":
        flags.add("PARTIAL_VIEW")
    out = {"scope": sorted(b.pop("scope", sc)), "flags": sorted(flags)}
    out.update(b)
    return out


def _gaps(L, a, d0, d1):
    if a not in L.anchor:
        return []
    f = max(_days(L.anchor[a], 1), d0 or "0000-01-01")
    if f > d1:
        return []
    cover = sorted((s["period_from"], s["period_to"]) for s in L.fx.get("statements", []) if s["account"] == a)
    out, cur = [], f
    for s0, s1 in cover:
        if s1 < cur:
            continue
        if s0 > cur:
            out.append([cur, min(_days(s0, -1), d1)])
        cur = max(cur, _days(s1, 1))
        if cur > d1:
            break
    if cur <= d1:
        out.append([cur, d1])
    return out


def _nw(L, sc, d):
    """RP-01 totals per currency at d over the account-currencies of the scope that are open."""
    tot = {}
    for a in sc:
        st, cl, x = L.presented(a, d)
        c = L.cur[a]
        t = tot.setdefault(c, {"assets": ZERO, "liabilities": ZERO, "out": ZERO, "in": ZERO, "madj": ZERO})
        if st != "ok":
            continue
        t["assets" if cl == "asset" else "liabilities"] += x
        if L.kind[a] == "investment":
            u, cost, mv = L.market(a, d)
            t["madj"] += (mv - cost) if mv is not None else ZERO
    for it in L.items_open(sc, d).values():
        tot[it["currency"]]["out" if it["direction"] == "out" else "in"] += it["amount"]
    for t in tot.values():
        t["known"] = t["assets"] - t["liabilities"]
    return tot


def _rp01(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    rows = {}
    for a in sc:
        st, cl, x = L.presented(a, d1)
        mv = L.market(a, d1)[2] if L.kind[a] == "investment" else None
        rows[a] = {"class": cl, "amount": _m(x), "market_value": None if mv is None else _m(mv)}
    tot = _nw(L, sc, d1)
    totals = {c: {"assets": _m(t["assets"]), "liabilities": _m(t["liabilities"]), "known_net": _m(t["known"]),
                  "unresolved_out": _m(t["out"]), "unresolved_in": _m(t["in"]), "provisional_net": _m(t["known"] + t["out"] - t["in"]),
                  "market_adjustment": _m(t["madj"]), "net_at_valuation": _m(t["known"] + t["madj"])} for c, t in sorted(tot.items())}
    out = {"rows": rows, "totals": totals}
    rc = prm.get("reporting_currency")
    if rc:
        rates = {c: L.rate(c, rc, d1) for c in tot}
        out["reporting_known_net"] = None if any(r is None for r, _ in rates.values()) else \
            _m(sum((t["known"] * rates[c][0] for c, t in tot.items()), ZERO))
    return out


def _rp02(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    rows = {}
    for key, p0, p1 in _periods(d0, d1, cmp):
        o, c = _nw(L, sc, _days(p0, -1)), _nw(L, sc, p1)
        eff = [a for a in sc if L.bal(a, p1)[0] == "ok"]
        for cur in sorted(set(o) | set(c)):
            parts = defaultdict(lambda: ZERO)
            for j in L.journals:
                if not (p0 <= j["date"] <= p1) or not any(t[0] == "acct" and t[1] in eff and cc == cur for t, cc, _ in j["lines"]):
                    continue
                for t, cc, x in j["lines"]:
                    if cc != cur:
                        continue
                    part = ("net" if t[0] == "acct" and t[1] in eff else "income" if t[0] == "cat" and t[1] == "income"
                            else "spending" if t[0] == "cat" else "unresolved" if t[0] == "clear" else "fx_conversion" if t[0] == "fx"
                            else "opening" if t[0] == "equity" else "transfers")
                    parts[part] += x
            ok = o.get(cur, {}).get("known", ZERO); ck = c.get(cur, {}).get("known", ZERO)
            if ok + parts["net"] != ck:
                raise ValueError("oracle RP-02 does not reconcile")
            m0 = o.get(cur, {}).get("madj", ZERO); m1 = c.get(cur, {}).get("madj", ZERO)
            rows[f"{key}|{cur}"] = {"opening_net": _m(ok), "closing_net": _m(ck), "change": _m(ck - ok), "market": _m(m1 - m0),
                                    **{k: _m(-parts[k]) for k in ("income", "spending", "unresolved", "fx_conversion", "opening", "transfers")}}
    return {"rows": rows}


def _rp03(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    rows = {}
    for a in sc:
        st, b = L.bal(a, d1)
        stm = [s for s in L.fx.get("statements", []) if s["account"] == a and s["period_to"] <= d1]
        s = max(stm, key=lambda s: s["period_to"]) if stm else None
        rows[a] = {"balance": None if b is None else _m(b), "owed": _m(-b) if L.kind[a] in OWED and b is not None else None,
                   "statement": None if s is None else {"closing_balance": _m(D(s["closing"])), "ledger_at_period_end": _m(L.bal(a, s["period_to"])[1]),
                                                        "difference": _m(D(s["closing"]) - L.bal(a, s["period_to"])[1])}}
    return {"rows": rows}


def _jsel(L, vis, sc, d0, d1, flt=None, cat=None):
    flt = flt or {}
    out = []
    for j in sorted(L.journals, key=lambda j: (j["date"], j["seq"])):
        if not ((d0 or "0000") <= j["date"] <= d1) or not L.in_scope(j, vis, sc):
            continue
        if flt.get("text") and flt["text"].lower() not in j["desc"].lower():
            continue
        if flt.get("economic_types") and j["et"] not in flt["economic_types"]:
            continue
        if cat is not None and not any(t[0] == "cat" and t[1:] in cat for t, _, _ in j["lines"]):
            continue
        out.append(j)
    return out


def _rp04(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    js = _jsel(L, vis, sc, d0, d1, flt, cat)
    tot = {}
    for j in js:
        for t, c, x in j["lines"]:
            if t[0] == "acct" and t[1] in sc:
                z = tot.setdefault(c, {"journals": set(), "in": ZERO, "out": ZERO})
                z["journals"].add(j["name"]); z["in" if x > 0 else "out"] += abs(x)
    return {"journals": [j["name"] for j in js],
            "totals": {c: {"count": len(z["journals"]), "inflow": _m(z["in"]), "outflow": _m(z["out"]), "net": _m(z["in"] - z["out"])}
                       for c, z in sorted(tot.items())}}


def _catlines(L, vis, sc, d0, d1, cat, kinds=("income", "expense")):
    for j in _jsel(L, vis, sc, d0, d1):
        for t, c, x in j["lines"]:
            if t[0] == "cat" and t[1] in kinds and (cat is None or t[1:] in cat):
                yield j, t[1], t[2], c, (-x if t[1] == "income" else x)


def _rp05(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    lines = list(_catlines(L, vis, sc, d0, d1, cat))
    rows = {}
    for cur in sorted({c for _, _, _, c, _ in lines}):
        for key, p0, p1 in _periods(d0, d1, cmp):
            inc = sum((x for j, k, _, c, x in lines if c == cur and k == "income" and p0 <= j["date"] <= p1), ZERO)
            exp = sum((x for j, k, _, c, x in lines if c == cur and k == "expense" and p0 <= j["date"] <= p1), ZERO)
            rows[f"{key}|{cur}"] = {"income": _m(inc), "expense": _m(exp)}
    return {"rows": rows}


def _rp06(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    rows = defaultdict(lambda: ZERO)
    for key, p0, p1 in _periods(d0, d1, cmp):
        for j, k, n, c, x in _catlines(L, vis, sc, p0, p1, cat, ("income",)):
            holders = sorted(set().union(*[L.owners(a) for a in L.accts(j) if a in sc]))
            rows[f"{key}|{c}|{lab(n)}|{j['desc']}|{','.join(holders)}"] += x
    return {"rows": {k: _m(v) for k, v in sorted(rows.items())}}


def _rp07(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    cats, pay = {}, defaultdict(lambda: ZERO)
    for key, p0, p1 in _periods(d0, d1, cmp):
        for j, k, n, c, x in _catlines(L, vis, sc, p0, p1, cat, ("expense",)):
            for anc in L.path(n):
                z = cats.setdefault(f"{key}|{c}|{lab(anc)}", {"own": ZERO, "total": ZERO})
                z["total"] += x
                if anc == n:
                    z["own"] += x
            pay[f"{key}|{c}|{j['desc']}"] += x
    return {"categories": {k: {"own": _m(v["own"]), "total": _m(v["total"])} for k, v in sorted(cats.items())},
            "payees": {k: _m(v) for k, v in sorted(pay.items())}}


def _rp08(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    liq = [a for a in sc if L.kind[a] in LIQUID]
    rows, flags = {}, []
    for key, p0, p1 in _periods(d0, d1, cmp):
        before = False
        for cur in sorted({L.cur[a] for a in liq}):
            acc = [a for a in liq if L.cur[a] == cur]
            op = sum((L.bal(a, _days(p0, -1))[1] or ZERO for a in acc), ZERO)
            cl = sum((L.bal(a, p1)[1] or ZERO for a in acc), ZERO)
            before |= any(L.bal(a, _days(p0, -1))[0] != "ok" or L.bal(a, p1)[0] != "ok" for a in acc)
            fl = {}
            for j in L.journals:
                if p0 <= j["date"] <= p1:
                    for t, c, x in j["lines"]:
                        if t[0] == "acct" and t[1] in acc:
                            z = fl.setdefault(FLOW_CLASS[j["et"]], {"in": ZERO, "out": ZERO})
                            z["in" if x > 0 else "out"] += abs(x)
            if op + sum((z["in"] - z["out"] for z in fl.values()), ZERO) != cl:
                raise ValueError("oracle RP-08 does not reconcile")
            rows[f"{key}|{cur}"] = {"opening": _m(op), "closing": _m(cl),
                                    "operating_net": _m(fl["OPERATING"]["in"] - fl["OPERATING"]["out"]) if "OPERATING" in fl else "0.00",
                                    "flows": {k: {"inflow": _m(z["in"]), "outflow": _m(z["out"]), "net": _m(z["in"] - z["out"])}
                                              for k, z in sorted(fl.items())}}
        flags = ["BALANCE_BEFORE_OPENING"] if before else []      # the warning of the last period
    return {"rows": rows, "acs": liq, "flags": flags}


def _acclines(L, vis, accts, d0, d1):
    for j in _jsel(L, vis, accts, d0, d1):
        if j["et"] == "opening_balance":
            continue
        for t, c, x in j["lines"]:
            if t[0] == "acct" and t[1] in accts:
                yield j, t[1], x


def _rp09(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    cards = [a for a in sc if L.kind[a] == "credit_card"]
    rows = {}
    for a in cards:
        g = defaultdict(lambda: ZERO)
        for j, _, x in _acclines(L, vis, [a], d0, d1):
            k = {"card_spend": "charges", "consumption_expense": "charges", "card_repayment": "payments", "refund": "refunds"}.get(j["et"], "other")
            g[k] += -x if k == "charges" else x
        rows[a] = {"owed": _m(-L.bal(a, d1)[1]), **{k: _m(g[k]) for k in ("charges", "payments", "refunds", "other")}}
    return {"rows": rows, "acs": cards, "flags": ["DUE_DATE_UNKNOWN"] if cards else []}


def _rp10(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    inv = [a for a in sc if L.kind[a] == "investment" and L.bal(a, d1)[0] == "ok"]
    rows = {}
    for a in inv:
        u, cost, mv = L.market(a, d1)
        if u:
            rows[a] = {"units": f"{u.normalize():f}", "cost": _m(cost), "market_value": _m(mv), "unrealized": _m(mv - cost)}
    return {"rows": rows, "acs": inv}


def _rp11(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    inv = [a for a in sc if L.kind[a] == "investment" and L.bal(a, d1)[0] == "ok"]
    rows = {}
    for a in inv:
        mv = defaultdict(lambda: ZERO)
        for j, _, x in _acclines(L, vis, [a], d0, d1):
            mv[j["name"]] += x
        u0, c0, m0 = L.market(a, _days(d0, -1)); u1, c1, m1 = L.market(a, d1)
        rows[a] = {"contributions": _m(sum((x for x in mv.values() if x > 0), ZERO)),
                   "withdrawals": _m(-sum((x for x in mv.values() if x < 0), ZERO)),
                   "unrealized_change": _m((m1 - c1) - (m0 - c0))}
    return {"rows": rows, "acs": inv}


def _rp12(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    loans = [a for a in sc if L.kind[a] in ("loan_payable", "loan_receivable")]
    rows = {}
    for a in loans:
        up = dn = ZERO; js = set()
        for j, _, x in _acclines(L, vis, [a], d0, d1):
            js.add(j["name"])
            if x > 0: up += x
            else: dn -= x
        intr = defaultdict(lambda: ZERO)
        for j in L.journals:
            if j["name"] in js:
                for t, c, x in j["lines"]:
                    if t[0] == "cat" and t[1] == "expense" and c == L.cur[a]:
                        intr[lab(t[2])] += x
        rows[a] = {"balance": _m(-L.bal(a, d1)[1]), "principal_repaid": _m(up), "borrowed": _m(dn),
                   "interest_and_charges": {k: _m(v) for k, v in sorted(intr.items())}, "terms_status": "TERMS_UNVERIFIED"}
    return {"rows": rows, "acs": loans, "flags": ["TERMS_UNVERIFIED"] if loans else []}


def _rp13(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    rc = prm.get("reporting_currency", "CAD")
    tot = _nw(L, sc, d1)
    pos = {}
    for c, t in sorted(tot.items()):
        r, q = L.rate(c, rc, d1)
        pos[c] = {"known_net": _m(t["known"]), "unresolved_out": _m(t["out"]), "unresolved_in": _m(t["in"]),
                  "rate_quality": q, "value": None if r is None else _m(t["known"] * r)}
    conv = [j["name"] for j in sorted(L.journals, key=lambda j: (j["date"], j["seq"]))
            if j["et"] == "fx_conversion" and (d0 or "0000") <= j["date"] <= d1 and L.accts(j) <= set(sc)]
    return {"positions": pos, "conversions": conv}


def _rp14(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    rows = {}
    for a in sc:
        st = [s for s in L.fx.get("statements", []) if s["account"] == a and s["period_from"] <= d1]
        n = sum(len(s["rows"]) for s in st)
        rows[a] = {"gaps": _gaps(L, a, None, d1), "statements": len(st), "source_rows": n, "unmatched_source_rows": 0}
    return {"rows": rows}


def _rp15(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    return {"rows": {k: {"account": it["account"], "direction": it["direction"], "open_amount": _m(it["amount"]),
                         "age_days": (_date(d1) - _date(it["opened"])).days} for k, it in L.items_open(sc, d1).items()}}


def _rp16(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    tp = prm["taxpayer_party_id"]
    rows, slips = {}, {}
    for a in sc:
        share = D(L.fx["accounts"][a].get("tax_allocation", {}).get(tp, "0"))
        amt = sum((-x for j in L.journals if d0 <= j["date"] <= d1 and j["et"] == "interest_income" and a in L.accts(j)
                   for t, _, x in j["lines"] if t[0] == "cat"), ZERO)
        if share and amt:
            rows[f"{a}|interest"] = f"{(amt * share / 100):.4f}"
            slips[a] = "MISSING_EVIDENCE"
    return {"rows": rows, "slips": slips, "flags": ["SLIP_RECONCILIATION_OPEN"] if slips else []}


def _rp17(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    tp = prm["taxpayer_party_id"]
    juris = flt.get("jurisdiction", "CA")
    # a document of no account belongs to the taxpayer: the Owner sees it, and so does the taxpayer. A member asks for their own
    # person only (V2.4, BR-MEM-1), so every reader of this report is one of the two
    docs = [f"{d['doc_class']}|{d['issuer_name']}|{_m(D(d['amount']))}" for d in L.fx.get("tax_documents", [])
            if d["taxpayer"] == tp and d["tax_year"] == int(d1[:4]) and d.get("jurisdiction", "CA") == juris
            and (d.get("account") in sc if d.get("account") else True)]
    missing = sorted(f"LEDGER_INCOME|{L.fx['accounts'][a]['institution']}|Synthetic {a}"
                     for a in _rp16(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab)["slips"]) if juris == "CA" else []
    # BR-TAX-5 (1.30): tagged spending reads every account of the filters, whatever its tax allocation, so the completeness
    # flags cover them too. No category this household spends in carries a default tag (AT-BR-S39 has the tagged spending).
    acs = sorted(set(sc) | set(_scope(L, vis, {k: v for k, v in flt.items() if k != "taxpayer_party_id"}, d1)))
    return {"documents": sorted(docs), "expected_missing": missing, "flags": ["EXPECTED_EVIDENCE_MISSING"] if missing else [],
            "tagged_rows": 0, "tagged_totals": [], "acs": acs, "scope": acs}


def _rp18(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    review = sorted(f"open_clearing_item|{k}" for k in L.items_open(sc, "9999-12-31"))
    src = {s["account"]: {r["matches"] for r in s["rows"]} for s in L.fx.get("statements", [])}
    lin = {}
    for a in sc:
        js = {j["name"] for j, _, _ in _acclines(L, vis, [a], d0, d1)}
        if js:
            ws = len(js & src.get(a, set()))
            lin[a] = {"journals": len(js), "with_source": ws, "without_source": len(js) - ws}
    return {"review": review, "lineage": lin}



# ------------------------------------------------------------------------------------------------ handoff and R34 (1.18)
def handoff(fixture):
    """AT-BR-S17 (BR-INST-4, BR-INST-5). Rules: only the one fenced JSON block of a paste is data, whatever else the text
    says; schema major version 1 only; a (sender, message id) is imported once: the same payload again returns the first
    result and makes nothing new, another payload under that id is a REPLAY_MISMATCH exception and makes nothing; a
    proposal becomes one local draft on the named account and moves no money until a member approves it; an
    acknowledgment whose amount and currency equal the prepared leg matches it; a peer EXCEPTION is kept as an exception
    with no draft. Nothing is written to the peer, paid, or merged. R34 has one row per transfer and side, shown when
    the reader sees the local account (outbound: the journal's account; inbound: the draft's account); a row with no
    local side is shown to the Owner in the app only."""
    hx = fixture["handoff"]
    jr = {e["name"]: e for e in fixture["events"] if e.get("name")}
    cur = {n: a["currency"] for n, a in fixture["accounts"].items()}
    steps = {s["name"]: s for s in hx["steps"] if "name" in s}
    imports, seen, rows = {}, {}, {}
    drafts = approved = 0
    for s in hx["steps"]:
        d = s["do"]
        if d == "prepare":
            e = jr[s["journal"]]
            rows[s["name"]] = {"direction": "outbound", "account": e["account"], "amount": _m(D(e["amount"])),
                               "currency": cur[e["account"]], "occurred": e["date"], "status": "PREPARED", "local": "POSTED",
                               "messages": [["outbound", "PROPOSAL"]]}
            imports[s["name"]] = {"source_amount": _m(D(e["amount"])), "blocks": 1}
        elif d == "mark_sent":
            if rows[s["of"]]["status"] == "PREPARED":
                rows[s["of"]]["status"] = "SENT_MANUALLY"
        elif d == "peer_ack":
            r = rows[s["of"]]
            ok = _m(D(s["amount"])) == r["amount"]
            r["messages"].append(["inbound", "ACKNOWLEDGMENT"])
            if ok:
                r["status"] = "MATCHED"
            imports[s["name"]] = {"status": "IMPORTED" if ok else "EXCEPTION", "matched": ok}
        elif d == "import":
            b = dict(steps[s["same_as"]], **{k: v for k, v in s.items() if k not in ("name", "same_as", "do")}) if "same_as" in s else s
            if (b.get("schema") or "bnx-project-handoff/1.0").split("/")[1].split(".")[0] != "1":
                imports[s["name"]] = {"error": "UNSUPPORTED_VERSION", "new_draft": False}
                continue
            sig = json.dumps({k: b.get(k) for k in ("transfer_id", "amount", "date", "message_type", "extra_keys", "currency")},
                             sort_keys=True)
            key = (hx["peer"]["system_code"], b["message_id"])
            if key in seen:
                first, fsig = seen[key]
                imports[s["name"]] = ({"status": imports[first]["status"], "duplicate": True, "same_draft_as": first, "new_draft": False}
                                      if sig == fsig else {"status": "EXCEPTION", "reason": "REPLAY_MISMATCH", "new_draft": False})
                continue
            seen[key] = (s["name"], sig)
            if b.get("message_type", "PROPOSAL") == "PROPOSAL":
                drafts += 1
                imports[s["name"]] = {"status": "IMPORTED", "new_draft": True}
                rows[s["name"]] = {"direction": "inbound", "account": b["account"], "amount": _m(D(b["amount"])),
                                   "currency": cur[b["account"]], "occurred": b["date"], "status": "IMPORTED", "local": "DRAFT",
                                   "messages": [["inbound", "PROPOSAL"]]}
            else:
                imports[s["name"]] = {"status": "EXCEPTION", "reason": "PEER_EXCEPTION", "new_draft": False}
                rows[s["name"]] = {"direction": "inbound", "account": None, "amount": _m(D(b["amount"])), "currency": b["currency"],
                                   "occurred": b["date"], "status": "EXCEPTION", "local": "NONE", "messages": [["inbound", b["message_type"]]]}
        elif d == "approve":
            rows[s["of"]]["local"] = "POSTED"
            approved += 1
    sees = {"owner": None, "member": set(hx["member_accounts"]), "connection": set(hx["connection_accounts"])}
    views = {}
    for vn, v in sorted(hx["views"].items()):
        acc = sees[v["actor"]]
        out = {}
        for n, r in rows.items():
            shown = (r["account"] is None and v["actor"] == "owner") or (r["account"] is not None and (acc is None or r["account"] in acc))
            shown = shown and (v.get("peer_project") in (None, hx["peer"]["system_code"]))
            shown = shown and (v.get("date_from") is None or r["occurred"] >= v["date_from"]) and (v.get("date_to") is None or r["occurred"] <= v["date_to"])
            if shown:
                out[n] = {k: r[k] for k in ("direction", "account", "amount", "currency", "occurred", "status", "local", "messages")}
        views[vn] = out
    return {"imports": imports, "views": views, "drafts_created": drafts, "journals_from_imports": 0, "journals_after_approval": approved,
            "outbound_messages": sum(1 for s in hx["steps"] if s["do"] == "prepare"), "ownership_events_added": 0}


# ------------------------------------------------------------------------------------------------ federation (AT-BR-S15)
def federation(fixture):
    """AT-BR-S15 (BR-INST-2, BR-MEM-4). Rules: an instance's own view holds all its accounts; a peer appears only when both
    sides registered each other, it answered and it granted account-currencies (otherwise its status is UNREACHABLE or
    NO_GRANT and it adds nothing: no figure is inferred). Opening = balance on the day before date_from, closing = balance on
    as_of; FX to the reporting currency on as_of (identity, or the fixture's reference quote). Gross external flows per
    currency: every movement in [date_from, as_of] on the accounts in view except openings. A leg is a transfer to or from
    another instance in Unresolved Funds; legs of this instance and of a peer pair when their directions are opposite, the
    currency and amount equal and the dates at most 7 days apart (closest first): "probable"; a pair the Owner of this
    instance confirmed is "confirmed" while both legs are in view, and only then its amount moves from the external flows
    to the internal transfers. The view is partial when a peer is not ok, a confirmed pair misses a leg, or a leg is
    unmatched."""
    fed = fixture["federation"]
    d0, d1, rc = _date(fixture["date_from"]), _date(fixture["as_of"]), fixture["reporting_currency"]
    from datetime import timedelta
    inst = fed["instances"]
    cur = {(i, a): x["currency"] for i in inst for a, x in inst[i]["accounts"].items()}
    rate = {(q["at"], q["base"]): D(q["rate"]) for q in fed.get("fx_quotes", []) if q["quote"] == rc and q["as_of"] == fixture["as_of"]}
    mv = {i: [] for i in inst}                                     # (account, date, amount, type, name)
    reg = {i: set() for i in inst}
    grant = {}
    conf = {i: [] for i in inst}
    views = {}

    def bal(i, a, d):
        rows = [m for m in mv[i] if m[0] == a]
        op = [m for m in rows if m[3] == "opening"]
        if not op or op[0][1] > d:
            return None
        return sum((m[2] for m in rows if m[1] <= d), ZERO)

    def figures(i, accts):
        out, flows, legs = {}, {}, []
        for a in sorted(accts):
            o, c = bal(i, a, d0 - timedelta(days=1)), bal(i, a, d1)
            r = D("1") if cur[(i, a)] == rc else rate.get((i, cur[(i, a)]))
            out[a] = {"opening": None if o is None else _m(o), "closing": None if c is None else _m(c),
                      "opening_rc": None if o is None or r is None else _m(o * r), "closing_rc": None if c is None or r is None else _m(c * r),
                      "fx": "1|IDENTITY|" + fixture["as_of"] if cur[(i, a)] == rc else (f"{r.normalize()}|REFERENCE|{fixture['as_of']}" if r else "None|MISSING|None")}
        for a, d, amt, t, n in mv[i]:
            if a in accts and t != "opening" and d0 <= d <= d1:
                f = flows.setdefault(cur[(i, a)], [ZERO, ZERO])
                f[0 if amt > 0 else 1] += abs(amt)
                if t in ("leg_out", "leg_in"):
                    legs.append({"name": n, "inst": i, "currency": cur[(i, a)], "amount": abs(amt), "direction": "out" if amt < 0 else "in", "date": d})
        return out, flows, legs

    def view(at, unreachable):
        st, warn = {}, set()
        acc = {at: set(inst[at]["accounts"])}
        for p in sorted(reg[at]):
            if p in unreachable:
                st[p] = "UNREACHABLE"
            elif at not in reg[p]:
                st[p] = "REFUSED"
            elif not grant.get((p, at)):
                st[p] = "NO_GRANT"
            else:
                st[p] = "ok"; acc[p] = set(grant[(p, at)])
        fig = {i: figures(i, a) for i, a in acc.items()}
        for p, s in st.items():
            if s != "ok":
                warn.add("PEER_" + s)
        own_legs = {l["name"]: l for l in fig[at][2]}
        peer_legs = {l["name"]: l for i in acc if i != at for l in fig[i][2]}
        used, pairs, internal = set(), [], {}
        for lo, lp, p in conf[at]:
            a, b = own_legs.get(lo), peer_legs.get(lp)
            if a is None and b is None:
                continue
            if st.get(p) != "ok":
                s = "PEER_NOT_AVAILABLE"
            elif a is None:
                s = "LOCAL_LEG_MISSING"
            elif b is None:
                s = "PEER_LEG_MISSING"
            elif a["direction"] == b["direction"] or a["currency"] != b["currency"] or a["amount"] != b["amount"]:
                s = "PEER_LEG_MISMATCH"
            else:
                s = "confirmed"
                internal[a["currency"]] = internal.get(a["currency"], ZERO) + a["amount"]
            if s != "confirmed":
                warn.add("PAIR_" + s)
            used |= {x for x in (lo if a else None, lp if b else None) if x}
            pairs.append(f"{s}:{lo}:{lp}")
        cand = sorted((abs((b["date"] - a["date"]).days), a["date"], a["name"], b["name"]) for a in own_legs.values() for b in peer_legs.values()
                      if a["name"] not in used and b["name"] not in used and a["direction"] != b["direction"]
                      and a["currency"] == b["currency"] and a["amount"] == b["amount"] and abs((b["date"] - a["date"]).days) <= 7)
        for _, _, lo, lp in cand:
            if lo in used or lp in used:
                continue
            used |= {lo, lp}
            pairs.append(f"probable:{lo}:{lp}")
        unmatched = sorted(n for n in list(own_legs) + list(peer_legs) if n not in used)
        if unmatched:
            warn.add("UNMATCHED_LEGS")
        tot = {}
        for i, (out, flows, _) in fig.items():
            for a, x in out.items():
                t = tot.setdefault(cur[(i, a)], {"opening": ZERO, "closing": ZERO, "in": ZERO, "out": ZERO})
                t["opening"] += D(x["opening"] or 0); t["closing"] += D(x["closing"] or 0)
            for c, (fi, fo) in flows.items():
                t = tot.setdefault(c, {"opening": ZERO, "closing": ZERO, "in": ZERO, "out": ZERO})
                t["in"] += fi; t["out"] += fo
        totals = {c: {"opening": _m(t["opening"]), "closing": _m(t["closing"]), "external_inflow": _m(t["in"] - internal.get(c, ZERO)),
                      "external_outflow": _m(t["out"] - internal.get(c, ZERO)), "internal_transfers": _m(internal.get(c, ZERO))}
                  for c, t in sorted(tot.items())}
        rows = [x for out, _, _ in fig.values() for x in out.values()]
        complete = all(x["closing_rc"] is not None and x["opening_rc"] is not None for x in rows)
        if not complete:
            warn.add("FX_OR_BALANCE_INCOMPLETE")
        rep = {"opening": _m(sum((D(x["opening_rc"]) for x in rows if x["opening_rc"] is not None), ZERO)),
               "closing": _m(sum((D(x["closing_rc"]) for x in rows if x["closing_rc"] is not None), ZERO)), "complete": complete}
        return {"status": st, "partial": bool(warn - set()), "warnings": sorted(warn),
                "balances": {i: {a: {"opening": x["opening"], "closing": x["closing"]} for a, x in out.items()} for i, (out, _, _) in fig.items()},
                "fx": {i: {a: x["fx"] for a, x in out.items()} for i, (out, _, _) in fig.items() if i != at},
                "totals": totals, "reporting": rep, "pairs": sorted(pairs), "unmatched": unmatched}

    for s in fed["steps"]:
        do = s["do"]
        if do == "event":
            amt = D(s["amount"]) * (-1 if s["type"] == "leg_out" else 1)
            mv[s["at"]].append((s["account"], _date(s["date"]), amt, s["type"], s.get("name")))
        elif do == "register":
            reg[s["at"]].add(s["peer"])
        elif do == "grant":
            grant[(s["at"], s["peer"])] = set(s["accounts"])
        elif do == "confirm":
            conf[s["at"]].append((s["local"], s["peer_leg"], s["peer"]))
        elif do == "view":
            views[s["name"]] = view(s["at"], set(s.get("unreachable", [])))
    c = fed["consent"]
    return {"views": views,
            "consent": {"visible_balances": {f"{c['account']}.{c['consented_currency']}": _m(D(c["openings"][c["consented_currency"]]))},
                        "denied": {"taxpayer": "SCOPE_NOT_CONSENTED", "document_class": "SCOPE_NOT_CONSENTED"},
                        "foreign_token": "UNAUTHENTICATED", "instance_binding": "BNX_BINDING_MISMATCH"}}


# ------------------------------------------------------------------------------------------------ recurring (AT-BR-S37, RP-20)
RCR_ECONOMIC_TYPE = {"card_purchase": "card_spend", "bank_purchase": "consumption_expense", "mortgage_payment": "loan_principal_repayment"}


def _rcr_key(payee):
    import re
    return re.sub(r"[\d\W_]+", " ", payee.lower()).strip()


def _rcr_mlen(y, m):
    import calendar
    return calendar.monthrange(y, m)[1]


def _rcr_occ(cad, anchor, first, lo, hi):
    """Occurrences of a schedule from its first due date, inside [lo, hi]. Month steps fall on the anchor day, or on the
    month's last day when the month is shorter."""
    from datetime import date, timedelta
    out = []
    if cad == "weekly":
        d = first
        while d <= hi:
            if d >= lo:
                out.append(d)
            d += timedelta(days=7)
        return out
    step = {"monthly": 1, "quarterly": 3, "annual": 12}[cad]
    y, m = first.year, first.month
    while True:
        d = date(y, m, min(anchor, _rcr_mlen(y, m)))
        if d > hi:
            return out
        if d >= first and d >= lo:
            out.append(d)
        m += step
        while m > 12:
            m -= 12
            y += 1


def _rcr_cadence(ds):
    """The schedule a list of charge dates follows, or None: weekly (gaps of 7 days, three or more), or monthly, quarterly
    or annual on one day of the month (31 when every date is a month end); three dates or more for every cadence (Owner
    decision 2026-12-16: a candidate needs three regular charges)."""
    n = len(ds)
    if n < 3:
        return None
    if all((b - a).days == 7 for a, b in zip(ds, ds[1:])):
        return ("weekly", None)
    anc = 31 if all(d.day == _rcr_mlen(d.year, d.month) for d in ds) else max(d.day for d in ds)
    for step, cad in ((1, "monthly"), (3, "quarterly"), (12, "annual")):
        if all(d.day == min(anc, _rcr_mlen(d.year, d.month)) for d in ds) and \
           all((b.year - a.year) * 12 + b.month - a.month == step for a, b in zip(ds, ds[1:])):
            return (cad, anc)
    return None


class _Rcr:
    """Recurring series on a simulated clock (BR-RCR-1..3): candidates from the posted history; proposals that stay
    inactive until the Owner confirms (optionally with changed terms); per worker tick on the household's local date, each
    charge matched once to the nearest open occurrence within the grace days, a charge beyond the tolerance and an
    occurrence with no charge by the end of its grace days flagged once each, one reminder per open occurrence from lead
    days before it, closed when matched, missed or the series ends; a paused series is not ticked. A charge is what left
    the account-currency in a journal that spends. Expected occurrences never make a journal."""

    def __init__(self, fixture, rc):
        from zoneinfo import ZoneInfo
        self.rc, self.tz, self.dflt = rc, ZoneInfo(rc["timezone"]), rc["defaults"]
        self.cur_of = {n: a["currency"] for n, a in fixture["accounts"].items()}
        self.charges = [self.charge(e) for e in fixture["events"] if e["type"] in RCR_ECONOMIC_TYPE]
        self.by_name = {c["name"]: c for c in self.charges}
        self.series, self.order = {}, []
        self.matches, self.flags, self.reminders = {}, {}, {}     # (series, due) -> ...; (series, due, kind) -> ...
        self.notes = defaultdict(int)
        self.cands = {}

    @staticmethod
    def charge(e):
        from datetime import date
        acc = e["card"] if e["type"] == "card_purchase" else e["account"]
        amt = D(e["principal"]) + D(e["interest"]) if e["type"] == "mortgage_payment" else D(e["amount"])
        legs = {acc} | ({e["loan"]} if e["type"] == "mortgage_payment" else set())
        return {"name": e["name"], "account": acc, "date": date.fromisoformat(e["date"]), "amount": amt, "key": _rcr_key(e["description"]),
                "category": e["category"], "type": e["type"], "legs": legs}

    def post(self, e):
        c = self.charge(e)
        self.charges.append(c)
        self.by_name[c["name"]] = c

    def local_date(self, at):
        from datetime import datetime
        return datetime.fromisoformat(at.replace("Z", "+00:00")).astimezone(self.tz).date()

    def candidates(self, w0, w1):
        from datetime import date, timedelta
        from statistics import median
        w0, w1 = date.fromisoformat(w0), date.fromisoformat(w1)
        groups = defaultdict(list)
        for c in self.charges:
            if w0 <= c["date"] <= w1:
                groups[(c["account"], c["key"])].append(c)
        out = {}
        for (acc, key), cs in sorted(groups.items()):
            cs = sorted(cs, key=lambda c: (c["date"], c["name"]))
            cd = _rcr_cadence([c["date"] for c in cs])
            if cd is None:
                continue
            med = median([c["amount"] for c in cs])
            if any(abs(c["amount"] - med) > med * Decimal("0.10") for c in cs):
                continue
            last = cs[-1]["date"]
            nd = _rcr_occ(cd[0], cd[1], cs[0]["date"], last + timedelta(days=1), last + timedelta(days=400))[0]
            out[key] = {"account": acc, "payee_key": key, "cadence": cd[0], "anchor_day": cd[1], "charges": len(cs),
                        "first_charge": cs[0]["date"].isoformat(), "last_charge": last.isoformat(), "next_due": nd.isoformat(),
                        "expected_amount": f"{cs[-1]['amount']:.2f}", "sources": [c["name"] for c in cs]}
        self.cands = out
        return sorted(out.values(), key=lambda c: (c["account"], c["payee_key"]))

    def propose(self, name, from_candidate=None):
        from datetime import date
        if from_candidate:
            c = self.cands[_rcr_key(from_candidate)]
            terms = {"account": c["account"], "payee": from_candidate, "cadence": c["cadence"], "anchor": c["anchor_day"],
                     "first_due": date.fromisoformat(c["next_due"]), "expected": D(c["expected_amount"]), "sources": c["sources"]}
        else:
            sp = self.rc["series"][name]
            fd = date.fromisoformat(sp["first_due"])
            terms = {"account": sp["account"], "payee": sp["payee"], "cadence": sp["cadence"], "anchor": sp.get("anchor_day", fd.day),
                     "first_due": fd, "expected": D(sp["expected_amount"]), "sources": sp["sources"]}
        key = _rcr_key(terms["payee"])
        for n in self.order:
            x = self.series[n]
            if x["account"] == terms["account"] and x["key"] == key and x["cadence"] == terms["cadence"] and x["status"] in ("PROPOSED", "ACTIVE", "PAUSED"):
                return {"status": x["status"].lower(), "duplicate": True, "same_series_as": n}
        cats = {self.by_name[j]["category"] for j in terms["sources"]}
        self.series[name] = dict(terms, key=key, status="PROPOSED", start_due=terms["first_due"], tol=D(self.dflt["tolerance_pct"]),
                                 grace=int(self.dflt["grace_days"]),
                                 lead=int(self.dflt["lead_days_annual" if terms["cadence"] == "annual" else "lead_days"]), category=cats.pop() if len(cats) == 1 else None)
        self.order.append(name)
        return {"status": "proposed", "duplicate": False}

    def confirm(self, names, terms=None):
        for n in names:
            s = self.series[n]
            t = (terms or {}).get(n, {})
            if "expected_amount" in t:
                s["expected"] = D(t["expected_amount"])
            if "tolerance_pct" in t:
                s["tol"] = D(t["tolerance_pct"])
            for k in ("grace", "lead"):
                if k + "_days" in t:
                    s[k] = int(t[k + "_days"])
            s["status"] = "ACTIVE"

    def set_status(self, name, status):
        if status == "active":
            raise ValueError(f"resume is not modelled by {ORACLE_VERSION}")
        self.series[name]["status"] = status.upper()

    def tick(self, ld):
        from datetime import timedelta
        n_m = n_f = n_o = n_c = 0
        for n in self.order:
            s = self.series[n]
            if s["status"] == "ENDED":
                for k, r in sorted(self.reminders.items()):
                    if k[0] == n and r["closed_on"] is None:
                        r.update(closed_on=ld, reason="ENDED"); n_c += 1
                continue
            if s["status"] != "ACTIVE":
                continue
            g, tol = timedelta(days=s["grace"]), (s["expected"] * s["tol"] / 100).quantize(Decimal("0.0001"))
            taken = {m["charge"] for m in self.matches.values()}
            missed = lambda o: (n, o, "MISSED") in self.flags                                            # noqa: E731
            for c in sorted((c for c in self.charges if c["account"] == s["account"] and c["key"] == s["key"] and c["date"] <= ld
                             and c["date"] >= s["start_due"] - g and c["name"] not in taken), key=lambda c: (c["date"], c["name"])):
                occ = [o for o in _rcr_occ(s["cadence"], s["anchor"], s["first_due"], max(s["start_due"], c["date"] - g), c["date"] + g)
                       if (n, o) not in self.matches and not missed(o)]
                if not occ:
                    continue
                o = min(occ, key=lambda o: (abs((o - c["date"]).days), o))
                within = abs(c["amount"] - s["expected"]) <= tol
                self.matches[(n, o)] = {"charge": c["name"], "date": c["date"], "amount": c["amount"], "within": within, "matched_on": ld}
                n_m += 1
                if not within and (n, o, "OUT_OF_TOLERANCE") not in self.flags:
                    self.flags[(n, o, "OUT_OF_TOLERANCE")] = {"amount": c["amount"], "charge": c["name"], "raised_on": ld}
                    self.notes["RECURRING_OUT_OF_TOLERANCE"] += 1; n_f += 1
            for o in _rcr_occ(s["cadence"], s["anchor"], s["first_due"], s["start_due"], ld - g - timedelta(days=1)):
                if (n, o) not in self.matches and not missed(o):
                    self.flags[(n, o, "MISSED")] = {"amount": None, "charge": None, "raised_on": ld}
                    self.notes["RECURRING_MISSED"] += 1; n_f += 1
            for k, r in sorted(self.reminders.items()):
                if k[0] == n and r["closed_on"] is None and (k[1] < s["start_due"] or k in self.matches or missed(k[1])):
                    r.update(closed_on=ld, reason="MATCHED" if k in self.matches else "MISSED" if missed(k[1]) else "PAUSED"); n_c += 1
            for o in _rcr_occ(s["cadence"], s["anchor"], s["first_due"], max(s["start_due"], ld - g), ld + timedelta(days=s["lead"])):
                if (n, o) not in self.matches and not missed(o) and (n, o) not in self.reminders:
                    self.reminders[(n, o)] = {"opened_on": ld, "closed_on": None, "reason": None}; n_o += 1
        return {"local_date": ld.isoformat(), "matched": n_m, "flagged": n_f, "reminders_opened": n_o, "reminders_closed": n_c, "journals_added": 0}

    def run(self, timeline, on_check=None):
        """Play a timeline; returns (proposals, ticks, checks) and keeps the clock's local date in self.now."""
        proposals, ticks, checks = {}, [], {}
        self.now = None
        for st in timeline:
            if st.get("at"):
                self.now = self.local_date(st["at"])
            d = st["do"]
            if d == "candidates":
                pass
            elif d == "propose":
                proposals[st["series"] + ("#" + st["expect"] if st.get("expect") else "")] = self.propose(st["series"], st.get("from_candidate"))
            elif d == "confirm":
                self.confirm(st["series"], st.get("terms"))
            elif d == "end":
                self.set_status(st["series"], "ended")
            elif d == "pause":
                self.set_status(st["series"], "paused")
            elif d == "post":
                self.post(st["event"])
            elif d == "tick":
                ticks.append(self.tick(self.now))
            elif d == "check":
                checks[st["name"]] = on_check(self) if on_check else None
            else:
                raise ValueError(f"recurring step {d} is not modelled by {ORACLE_VERSION}")
        return proposals, ticks, checks

    def rp20(self, accs, d, status=None, cats=None, lab=lambda n: n, vis=None):
        """RP-20 as of local date d over the account names accs: confirmed series (active, paused, ended) with their status
        now; next date, last matched charge, flags and open reminders as of d; totals per native currency. A charge whose
        journal has a leg outside vis (what the reader sees) stays out of the last charge, the drill and the flag amount."""
        seen = lambda c: vis is None or self.by_name[c]["legs"] <= set(vis)                              # noqa: E731
        from datetime import timedelta
        rows, up, tot = {}, {}, {}
        for n in self.order:
            s = self.series[n]
            cur = self.cur_of[s["account"]]
            if s["status"] not in ("ACTIVE", "PAUSED", "ENDED") or s["account"] not in accs or (status and s["status"].lower() != status):
                continue
            if cats is not None and ("expense", s["category"], cur) not in cats:
                continue
            ma = {k[1]: m for k, m in self.matches.items() if k[0] == n and m["matched_on"] <= d}
            mt = {o: m for o, m in ma.items() if seen(m["charge"])}
            fl = {(k[1], k[2]): f for k, f in self.flags.items() if k[0] == n and f["raised_on"] <= d}
            nd = None
            if s["status"] != "ENDED":
                nd = next(o for o in _rcr_occ(s["cadence"], s["anchor"], s["first_due"], s["start_due"], s["start_due"] + timedelta(days=3700))
                          if o not in ma and (o, "MISSED") not in fl).isoformat()
            lc = max(mt.items(), key=lambda kv: (kv[1]["date"], kv[0]), default=None)
            rows[n] = {"status": s["status"].lower(), "payee": s["payee"], "account": s["account"], "currency": cur,
                       "category": None if s["category"] is None else lab(s["category"]),
                       "cadence": s["cadence"], "anchor_day": s["anchor"], "expected_amount": f"{s['expected']:.2f}",
                       "tolerance_pct": format(s["tol"].normalize(), "f"), "grace_days": s["grace"], "lead_days": s["lead"], "next_date": nd,
                       "last_charge": None if lc is None else {"charge": lc[1]["charge"], "date": lc[1]["date"].isoformat(),
                                                               "amount": f"{lc[1]['amount']:.2f}", "due_date": lc[0].isoformat(),
                                                               "within_tolerance": lc[1]["within"]},
                       "flags": [[k[1], k[0].isoformat(), f"{f['amount']:.2f}" if f["charge"] and seen(f["charge"]) else None,
                                  f["charge"] if f["charge"] and seen(f["charge"]) else None, f["raised_on"].isoformat()]
                                 for k, f in sorted(fl.items(), key=lambda kv: (kv[0][0], kv[0][1]))],
                       "drill": [m["charge"] for _, m in sorted(mt.items(), key=lambda kv: kv[1]["date"])]}
            t = tot.setdefault(cur, {"series_active": 0, "series_paused": 0, "series_ended": 0, "upcoming_count": 0, "upcoming_expected": ZERO,
                                     "flags_out_of_tolerance": 0, "flags_missed": 0})
            t["series_" + s["status"].lower()] += 1
            t["flags_out_of_tolerance"] += sum(1 for k in fl if k[1] == "OUT_OF_TOLERANCE")
            t["flags_missed"] += sum(1 for k in fl if k[1] == "MISSED")
            if s["status"] == "ACTIVE":
                for (sn, o), r in sorted(self.reminders.items()):
                    if sn == n and o >= s["start_due"] and r["opened_on"] <= d and (r["closed_on"] is None or r["closed_on"] > d):
                        up[f"{n}|{o.isoformat()}"] = {"category": rows[n]["category"], "currency": cur, "expected_amount": f"{s['expected']:.2f}",
                                                      "reminded_on": r["opened_on"].isoformat()}
                        t["upcoming_count"] += 1; t["upcoming_expected"] += s["expected"]
        for t in tot.values():
            t["upcoming_expected"] = f"{t['upcoming_expected']:.2f}"
        return {"as_of": d.isoformat(), "rows": rows, "upcoming": up, "totals": tot}

    def home(self, accs):
        """Home Upcoming: the open reminders of active series, whatever the date."""
        items, tot = {}, {}
        for (n, o), r in sorted(self.reminders.items()):
            s = self.series[n]
            if r["closed_on"] is None and s["status"] == "ACTIVE" and o >= s["start_due"] and s["account"] in accs:
                cur = self.cur_of[s["account"]]
                items[f"{n}|{o.isoformat()}"] = {"category": s["category"], "currency": cur, "expected_amount": f"{s['expected']:.2f}",
                                                 "reminded_on": r["opened_on"].isoformat()}
                h = tot.setdefault(cur, {"count": 0, "expected": ZERO})
                h["count"] += 1; h["expected"] += s["expected"]
        for h in tot.values():
            h["expected"] = f"{h['expected']:.2f}"
        return {"items": items, "totals": tot}


def recurring(fixture):
    """AT-BR-S37: the S37 timeline played on the simulated clock; at each check the series statuses, RP-20 as of the
    clock's local date and Home Upcoming for the Owner and for the member (fixture member_accounts), and the Owner
    notifications by kind."""
    rc = fixture["recurring"]
    E = _Rcr(fixture, rc)
    cands = E.candidates(rc["candidate_window"]["date_from"], rc["candidate_window"]["date_to"])
    owner, member = set(fixture["accounts"]), set(rc["member_accounts"])
    proposals, ticks, checks = E.run(rc["timeline"], lambda e: {
        "series": {n: e.series[n]["status"].lower() for n in e.order},
        "owner": {"rp20": e.rp20(owner, e.now, vis=owner), "home": e.home(owner)},
        "member": {"rp20": e.rp20(member, e.now, vis=member), "home": e.home(member)},
        "notifications": dict(sorted(e.notes.items()))})
    postings = {}
    for st in rc["timeline"]:
        if st["do"] == "post":
            ev = st["event"]
            hit = [[k[0], k[1].isoformat()] for k, m in E.matches.items() if m["charge"] == ev["name"]]
            postings[ev["name"]] = {"economic_type": RCR_ECONOMIC_TYPE[ev["type"]], "journals": 1, "matched": hit}
    return {"candidates": cands, "proposals": proposals, "ticks": ticks, "checks": checks, "postings": postings,
            "journals_from_expected_occurrences": 0}


def _rcr_s19(L):
    """The RP-20 state of the S19 household: its recurring timeline played once."""
    if getattr(L, "_rcr", None) is None:
        E = _Rcr(L.fx, L.fx["s19"]["recurring"])
        E.run(L.fx["s19"]["recurring"]["timeline"])
        L._rcr = E
    return L._rcr


def _rp20(L, prm, flt, sc, vis, d0, d1, cmp, cat, lab):
    from datetime import date
    r = _rcr_s19(L).rp20(set(sc), date.fromisoformat(d1), flt.get("status"), cat, lab, vis=vis)
    return {"series": r["rows"], "upcoming": {k: {"expected_amount": v["expected_amount"], "reminded_on": v["reminded_on"]}
                                              for k, v in r["upcoming"].items()}, "totals": r["totals"]}


# ---- AT-BR-S16: International module, CN and HK kept apart, CRA switched off and on, CRA groups per instance ----
def _intl_amount(x):
    return D(x.replace(",", "")) if x not in (None, "") else ZERO


def _intl_rows(st):
    """One statement in its own format as (date, signed amount, text as written, category). Mainland format: 交易日期
    YYYY年MM月DD日, 支出 out and 收入 in, 余额 the running balance; Hong Kong format: 日期 DD/MM/YYYY, 提款 out and 存款 in,
    結餘 the running balance; Canadian rows are already signed. The running balance must follow from the opening."""
    import re
    fmt, hd, out = st["format"], st["header"], []
    if fmt == "cn_mainland":
        bal, close = _intl_amount(hd["期初余额"]), _intl_amount(hd["期末余额"])
        for r in st["rows"]:
            y, m, d = re.fullmatch(r"(\d{4})年(\d{2})月(\d{2})日", r["交易日期"]).groups()
            amt = _intl_amount(r["收入"]) - _intl_amount(r["支出"])
            bal += amt
            if bal != _intl_amount(r["余额"]):
                raise ValueError(f"running balance of {st['account']} on {r['交易日期']}")
            out.append((f"{y}-{m}-{d}", amt, r["摘要"], r["category"]))
    elif fmt == "hk":
        bal, close = _intl_amount(hd["承上結餘"]), _intl_amount(hd["結餘"])
        for r in st["rows"]:
            d, m, y = re.fullmatch(r"(\d{2})/(\d{2})/(\d{4})", r["日期"]).groups()
            amt = _intl_amount(r["存款"]) - _intl_amount(r["提款"])
            bal += amt
            if bal != _intl_amount(r["結餘"]):
                raise ValueError(f"running balance of {st['account']} on {r['日期']}")
            out.append((f"{y}-{m}-{d}", amt, r["交易詳情"], r["category"]))
    elif fmt == "ca":
        bal, close = D(hd["opening"]), D(hd["closing"])
        for r in st["rows"]:
            bal += D(r["amount"])
            out.append((r["date"], D(r["amount"]), r["description"], r["category"]))
    else:
        raise ValueError(f"statement format {fmt} is not modelled by {ORACLE_VERSION}")
    if bal != close:
        raise ValueError(f"closing balance of {st['account']}")
    return out


def international(fixture):
    """AT-BR-S16 (BR-INST-3, BR-TAX-6). Rules: an account's jurisdiction is its institution's (CN and HK never merged; HSBC
    China and HSBC Hong Kong are two institutions); the label is the Chinese name for zh-Hans (the English one when there is
    none) and the English name for en; statement text is kept as written (the source row holds it in lower case with runs
    of white space made one space). A balance is the opening plus the statement rows. Module flags: an account is in view
    only while its region's flag (CA: Canada; CN, HK: International) is on; the view names each region flag that is off
    and excludes accounts. CRA groups (slips, tax_package, cost_pools) are on by default and in force only while the CRA
    flag is on; a tool of a group not in force is hidden (catalog module flags) and refused SCOPE_DISABLED with the detail
    CRA (flag off) or CRA.<group> (group off). RP-17 notes SLIPS_HIDDEN while slips are off and the tax package on.
    Switching flags or groups changes the configuration and the audit trail only: posted rows, source rows and every
    common figure stay; CRA figures come back identical. Each instance keeps its own groups."""
    it = fixture["international"]
    reg = it["registry"]
    inst_a = it["instances"]["A"]
    out = {"labels": {}, "jurisdiction": {}, "balances": {}, "descriptions": {}, "normalized": {}, "categories": {}, "states": {}}
    for n, a in sorted(inst_a["accounts"].items()):
        r = reg[a["institution"]]
        out["labels"][n] = {"zh-Hans": r["name_zh"] or r["name_en"], "en": r["name_en"] or r["name_zh"]}
        out["jurisdiction"][n] = r["jurisdiction"]
        out["balances"][n] = D(a["opening"])
    for st in it["statements"]:
        rows = _intl_rows(st)
        n = st["account"]
        for _, amt, _, _ in rows:
            out["balances"][n] += amt
        out["descriptions"][n] = [t for _, _, t, _ in rows]
        out["normalized"][n] = [" ".join(t.strip().split()).lower() for _, _, t, _ in rows]
        out["categories"][n] = {lang: [it["categories"][c]["name_zh" if lang == "zh-Hans" else "name_en"] or it["categories"][c]["name_en"]
                                       for _, _, _, c in rows] for lang in ("zh-Hans", "en")}
    out["balances"] = {k: f"{v:.2f}" for k, v in out["balances"].items()}
    region_flag = {"CA": "Canada", "CN": "International", "HK": "International"}
    groups = ("slips", "tax_package", "cost_pools")
    mods = {k: dict(v["modules"]) for k, v in it["instances"].items()}
    grp = {k: {g: True for g in groups} for k in it["instances"]}
    for step in it["steps"]:
        if "modules" in step:
            mods[step["instance"]] = dict(step["modules"])
        for g, on in step.get("groups", {}).items():
            grp[step["instance"]][g] = on
        snap = {}
        for k in sorted(it["instances"]):
            cra = mods[k]["CRA"] == "YES"
            feat = {"Canada": mods[k]["Canada"] == "YES", "International": mods[k]["International"] == "YES", "CRA": cra}
            feat.update({f"CRA.{g}": cra and grp[k][g] for g in groups})
            hidden = sorted(fn for g in groups if not feat[f"CRA.{g}"] for fn in it["cra_groups"][g])
            accts = it["instances"][k]["accounts"]
            visible = sorted(n for n, a in accts.items() if feat[region_flag[reg[a["institution"]]["jurisdiction"]]])
            regions = {region_flag[reg[a["institution"]]["jurisdiction"]] for a in accts.values()}
            warnings = sorted(f"EXCLUDED_SCOPE:{f}" for f in regions if not feat[f])
            probes = {}
            for p in it["probes"]:                   # a tax package needs the full view (9074): partial while a region is off
                probes[p["name"]] = ("SCOPE_DISABLED:CRA" if not cra else
                                     f"SCOPE_DISABLED:CRA.{p['group']}" if not grp[k][p["group"]] else
                                     p["partial_view"] if warnings and "partial_view" in p else p["on"])
            snap[k] = {"features": feat, "probes": probes, "hidden": hidden, "visible": visible, "warnings": warnings,
                       "rp17_slips_hidden": feat["CRA.tax_package"] and not feat["CRA.slips"]}
        out["states"][step["name"]] = snap
    return out



# ------------------------------------------------------------------------------------------------ read-only mail (AT-BR-S09, S29)
MAIL_FOLDERS = ("@Banking", "@Banking International")       # BR-IN-6 (Q14): these names exactly, in this order, nothing else


def mail_key(mailbox, ref):
    """A message is known by the SHA-256 of its mailbox label and provider id (no address, subject or body is kept)."""
    return hashlib.sha256(f"{mailbox}\n{ref}".encode()).hexdigest()


def mail_intake(fixture):
    """BR-IN-6 (AT-BR-S09, S29). Each run is one Owner-started intake (a batch): the Drive files the Owner selected, then each
    mailbox read page by page in the two folders only, then the files the Owner saves by hand for a mailbox the connector
    cannot read. A message is read once ever (a later run lists it again and skips it). Every attachment is fetched and
    hashed; its bytes are archived once (none when the same bytes are already in Drive) and registered as a file of the
    batch with its mail origin and its archive origin. A transaction notice gives clues: each is linked one to one to a
    read statement line of the same account with the same amount dated within 3 days, nearest first; a clue never posts.
    Another notice gives knowledge; a message that is not financial gives nothing."""
    m = fixture["mail"]
    files = {f["name"]: f for f in m["files"]}
    state = {"recorded": {}, "archived": {}, "transient": {}}
    out = {}
    for name, run in sorted(m["runs"].items(), key=lambda x: x[1].get("order", 0)):
        out[name] = _mail_run(fixture, m, files, run, state)
    return out


def _mail_pass(m, files, mailboxes, state, drive):
    calls = {"list_messages": 0, "get_message": 0, "get_attachment": 0, "archive_writes": 0, "mailbox_writes": 0,
             "out_of_scope_reads": 0}
    pages, absent, limitations, read, atts, entries = {}, {}, [], [], [], []
    for mbn in mailboxes:
        mb = m["mailboxes"][mbn]
        if mb.get("unsupported"):
            calls["list_messages"] += 1                          # the one attempt that tells the host the connector cannot
            limitations.append({"mailbox_ref": mbn, "provider": mb["provider"], "reason": mb["unsupported"],
                                "fallback": "manual_file_intake"})
            continue
        for fo in MAIL_FOLDERS:
            pp = mb["folders"].get(fo)
            calls["list_messages"] += 1 if pp is None else len(pp)
            if pp is None:
                absent.setdefault(mbn, []).append(fo)
                continue
            tr = mb.get("transient")
            if tr and tr["folder"] == fo and not state["transient"].get(mbn):
                calls["list_messages"] += tr["times"]
                state["transient"][mbn] = True
            pages[f"{mbn}:{fo}"] = len(pp)
            for ids in pp:
                for ref in ids:
                    if ref in state["recorded"]:
                        continue
                    msg = m["messages"][ref]
                    calls["get_message"] += 1
                    state["recorded"][ref] = msg["kind"]
                    read.append((mbn, ref))
                    for a in msg.get("attachments", []):
                        f = files[a["file"]]
                        h = file_hash(f)
                        calls["get_attachment"] += 1
                        if h in drive:
                            ref_ = drive[h]
                        elif h in state["archived"]:
                            ref_ = state["archived"][h]
                        else:
                            ref_ = state["archived"][h] = "mia-" + h[:20]
                            calls["archive_writes"] += 1
                        atts.append((mbn, ref, a["part"], h))
                        entries.append(dict(f, channel="mail", origin=f"mail:{mbn}:{mail_key(mbn, ref)[:16]}:{a['part']}"))
                        entries.append(dict(f, channel="drive", origin=ref_))
    return calls, pages, absent, limitations, read, atts, entries


def _mail_run(fixture, m, files, run, state):
    ik = {"selection": m["selection"], "files": []}
    drive = {}
    for n in run.get("drive_files", []):
        f = files[n]
        drive.setdefault(file_hash(f), f["drive"])
        ik["files"].append(dict(f, channel="drive", origin=f["drive"]))
    calls, pages, absent, limitations, read, atts, entries = _mail_pass(m, files, run["mailboxes"], state, drive)
    for f in run.get("fallback_files", []):
        ik["files"].append(dict(files[f], channel="drive", origin=files[f]["drive"]))
    seen = {(f["channel"], f["origin"]) for f in ik["files"]}
    for e in entries:                                          # an origin already on record is not added again
        if (e["channel"], e["origin"]) not in seen:
            seen.add((e["channel"], e["origin"]))
            ik["files"].append(e)
    kinds = {}
    for _, ref in read:
        k = m["messages"][ref]["kind"]
        kinds[k] = kinds.get(k, 0) + 1
    res = {"pages": pages, "folders_absent": absent, "messages": kinds, "calls": calls, "limitations": limitations,
           "attachments": len(atts), "unique_attachment_files": len({a[3] for a in atts})}
    if ik["files"]:
        bi = bulk_intake(fixture, ik)
        res["intake"] = bi
    # clues: linked one to one to read statement lines of this run (same account and amount, within 3 days, nearest first)
    lines = []
    for f in [files[n] for n in sorted({x["name"] for x in ik["files"]})]:
        if f["outcome"] != "read":
            continue
        for i, e in enumerate(f["extracts"], 1):
            for j, ln in enumerate(e["lines"], 1):
                lines.append((e["account"], ln["date"], D(ln["amount"]), f["name"], i, j))
    clues, used = [], set()
    for mbn, ref in sorted(read, key=lambda r: [c["date"] for c in m["messages"][r[1]].get("clues", [])] + [r[1]]):
        for c in m["messages"][ref].get("clues", []):
            cand = sorted((abs((_date(d) - _date(c["date"])).days), d, fn, i, j) for a, d, amt, fn, i, j in lines
                          if a == c["account"] and amt == D(c["amount"]) and abs((_date(d) - _date(c["date"])).days) <= 3
                          and (fn, i, j) not in used)
            x = {"message": ref, "account": c["account"], "date": c["date"], "amount": f"{D(c['amount']):.2f}", "status": "unlinked"}
            if cand:
                used.add(cand[0][2:])
                x.update(status="linked", line={"file": cand[0][2], "extract": cand[0][3], "line": cand[0][4]})
            clues.append(x)
    res["clues"] = clues
    res["knowledge"] = [dict(k, message=ref) for _, ref in read for k in m["messages"][ref].get("knowledge", [])]
    origins = {}
    for f in ik["files"]:
        origins.setdefault(f["name"], set()).add(f["channel"])
    res.update({"clues_linked": sum(1 for c in clues if c["status"] == "linked"), "notice_events": 0, "knowledge_postings": 0,
                "dedup_both_origins": sum(1 for n in run.get("drive_files", []) if origins.get(n) == {"drive", "mail"}),
                "protected_exceptions": sum(1 for n in {f["name"] for f in ik["files"]} if files[n]["outcome"] == "password_protected"),
                "out_of_scope_reads": calls["out_of_scope_reads"], "mailbox_writes": calls["mailbox_writes"],
                "durable_intakes": len({file_hash(files[n]) for n in {f["name"] for f in ik["files"]}})})
    if run.get("repeat"):
        c2, p2, a2, l2, r2, t2, e2 = _mail_pass(m, files, run["mailboxes"], state, {})
        res["repeat"] = {"pages": p2, "calls": c2, "messages_read": len(r2), "attachments": len(t2),
                         "already_read": sum(len(ids) for mbn in run["mailboxes"] if not m["mailboxes"][mbn].get("unsupported")
                                             for fo in MAIL_FOLDERS for ids in m["mailboxes"][mbn]["folders"].get(fo, []))}
    return res

# ------------------------------------------------------------------------------------------------ BoC reference feed (AT-BR-S38)
BOC_SERIES = ("AUD", "BRL", "CNY", "EUR", "HKD", "INR", "IDR", "JPY", "MYR", "MXN", "NZD", "NOK", "PEN", "PLN", "SGD", "ZAR", "KRW",
              "SEK", "CHF", "TWD", "THB", "TRY", "GBP", "USD")   # FX_RATES_DAILY, Bank of Canada (BR §9.1, checked 2026-12-21)
FEED_REASONS_FETCH = ("FETCH_FAILED", "TIMEOUT", "BODY_TOO_LARGE")
POINT_REPORTS = ("RP-01", "RP-03", "RP-10", "RP-13", "RP-14", "RP-15", "RP-20")      # BR §7 catalog: the rest are period
TAX_REPORTS = ("RP-16", "RP-17")                                                     # reports, except the tax-year ones


def fx_feed(fixture):
    """BR-ACC-7 as changed by CR-10 (AT-BR-S38), written from docs/v2/CR10_FX_Reference_Feed.md (not from the SQL).

    Listed: every Bank series of a currency Balnexa knows (so a report in any of them converts, saved or not: review N5) and
    every other currency in use (account currencies, the household's reporting currency, the reporting currency of every
    saved report; the Bank does not publish these: unsupported), without CAD; USD is always fetched as the calendar of
    publication days. History is needed from seven days before the
    earliest journal of any currency (a reporting currency converts the whole history), never before the series' first date.
    A tick claims one request (forward first: every series in use not covered to the expected date, one window from the oldest
    next date, a new series from ten days back; then backward: the series with the oldest uncovered need and every series whose
    coverage starts on the same date, at most 366 days back), not while an unexpired claim is unanswered and not after 30
    claims in 24 hours. A download records only for its own unused, unexpired claim. Anything wrong in the Bank's answer
    records nothing (reason named). A claim records only before its expiry (exclusive) and while no newer claim exists.
    Only a quote the download recorded is the Bank's: a quote an earlier release let the Owner type, whatever its source
    name, and a restored row that breaks the download rule are never read, counted in the calendar, compared for
    plausibility or taken as already recorded, and the provenance check names every such restored row.
    The publication calendar is the answer's publication dates (a date with any rate) and every date with a Bank rate of
    any series already recorded within 14 days of the window. Four weekdays in a row without a publication is an outage (PUBLICATION_GAP),
    counted from the last publication before the window to the end of the window (the expected date is not counted within
    24 hours of its publication time), so it spans consecutive requests. Coverage advances only to a confirmed date: the
    window's end when it is published, the last counted date when a publication on or after it is known, otherwise only the
    last publication in the window (later days are unresolved and requested again). Per series: every publication date of
    the calendar in the window up to the confirmed date is owed unless the answer or the Bank's stored quotes have the
    series' rate on it; an owed date of the last two weekdays stops its coverage the day before (requested again); an
    older one is a gap. The third failure in a row since the last success (a run that recorded rates, or brought every
    series to its expected date) raises one Owner notice per streak. Reading (Owner decision
    2026-12-21, reference rates only from the Bank): override (that date) > settlement (that date) > for a pair with CAD the
    newest downloaded quote in either orientation, for any other pair the cross through CAD of the newest downloaded quote of
    each leg (STALE after 7 days) > MISSING; a typed reference quote (refused now, or stored before this release) is never
    read. A saved converted report is FX_CHANGED only by a rate (or a holiday marker) dated on or before its own date: the
    date the report itself uses (a point report's as-of date, a period report's end date), whatever raw "as_of" its
    parameters held; a report saved before as-of dates were stored (none) is FX_CHANGED by any later rate (its valuation
    horizon is unknown). On the reference basis a holiday marker (MISSING) of a pair and date stands unless a newer Bank
    quote of that pair and date was recorded after it; a typed or restored quote never cancels it."""
    import datetime as dt
    import re
    from decimal import ROUND_HALF_EVEN
    from zoneinfo import ZoneInfo
    F = fixture["fx_feed"]
    TZ = ZoneInfo("America/Toronto")
    FIRST = dt.date.fromisoformat(F["first_date"])
    PUB = dt.time.fromisoformat(F["publication_et"])
    LIMIT, CLAIM = F["daily_claim_limit"], dt.timedelta(minutes=F["claim_minutes"])
    SRC = F["source"]
    day = dt.timedelta(days=1)
    ts = lambda s: dt.datetime.fromisoformat(s.replace("Z", "+00:00"))                       # noqa: E731
    D = dt.date.fromisoformat                                                                  # noqa: E731
    iso = lambda d: d and d.isoformat()                                                        # noqa: E731
    r10 = lambda x: x.quantize(Decimal("1e-10"), ROUND_HALF_EVEN)                             # noqa: E731
    txt = lambda x: format(x.normalize(), "f") if x is not None else None                     # noqa: E731
    weekday = lambda d: d.isoweekday() <= 5                                                    # noqa: E731
    available = {c: (D("2026-05-01") if c == "PLN" else FIRST) for c in BOC_SERIES}
    bank = {c for c in BOC_SERIES if c in F.get("currencies", BOC_SERIES)}        # series rows exist only for known currencies
    owner_reference = {}
    known_gap = {c: (D("2020-01-02"), D("2026-04-30")) for c in ("MYR", "THB")}

    def expected_date(now):
        loc = now.astimezone(TZ)
        d = loc.date() if loc.time() >= PUB else loc.date() - day
        while not weekday(d):
            d -= day
        return d

    def grace(now, exp):
        return now < dt.datetime.combine(exp + day, PUB, TZ)

    def weekdays(a, b):
        """weekdays in (a, b]"""
        return sum(1 for i in range(1, (b - a).days + 1) if weekday(a + i * day))

    cur_of = {k: v["currency"] for k, v in fixture["accounts"].items()}
    journal_dates = [e["date"] for e in fixture["events"] if e["type"] in LEDGER_EVENTS]
    held = set(cur_of.values())
    report_currencies = set()
    claims, runs, coverage, quotes, settlements, overrides, notices = [], [], [], [], [], [], []
    provenance, markers = [], []
    snaps, seq = {}, [0]

    def nextv():
        seq[0] += 1
        return seq[0]

    def notify(kind, key, **meta):
        if (kind, key) in [(n[0], n[1]) for n in notices]:
            return False
        notices.append((kind, key, meta))
        return True

    def covered(series):
        """the contiguous run of covered windows that reaches furthest forward: (from, to) or (None, None)"""
        iv = sorted((c["start"], c["to"]) for c in coverage if c["series"] == series and c["to"] >= c["start"])
        isl = []
        for s, e in iv:
            if isl and s <= isl[-1][1] + day:
                isl[-1][1] = max(isl[-1][1], e)
            else:
                isl.append([s, e])
        return tuple(max(isl, key=lambda x: x[1])) if isl else (None, None)

    def plan(now):
        exp = expected_date(now)
        used = (held | {F["reporting_currency"]} | report_currencies) - {"CAD"}
        wanted = D(min(journal_dates)) - 7 * day if journal_dates else exp - 10 * day
        rows = []
        for c in sorted(used | bank | {"USD"}):
            s = "FX" + c + "CAD" if c in bank else None
            cf, ct = covered(s) if s else (None, None)
            rows.append({"c": c, "in_use": True, "s": s, "need": max(available[c], wanted) if s else None, "wanted": wanted,
                         "cf": cf, "ct": ct})
        return exp, rows

    def due(now):
        exp, p = plan(now)
        use = [r for r in p if r["in_use"]]
        unsup = [r["c"] for r in use if r["s"] is None]
        for r in use:
            if r["s"] is None:
                notify("FX_FEED_UNSUPPORTED", r["c"])
            elif r["wanted"] < r["need"]:
                notify("FX_FEED_HISTORY_UNAVAILABLE", f"{r['c']}:{iso(r['need'])}")
            if r["s"] and r["ct"] is not None:
                lag = sum(1 for i in range(1, (exp - r["ct"]).days + 1) if weekday(r["ct"] + i * day))
                if lag > 2:
                    notify("FX_FEED_BEHIND", iso(exp), count=lag)
        res = {"unsupported": unsup, "expected_date": iso(exp)}
        if not use:
            return dict(res, due=False, reason="NO_FOREIGN_CURRENCY", request=None)
        if not any(r["s"] for r in use):
            return dict(res, due=False, reason="NO_SUPPORTED_CURRENCY", request=None)
        why = None
        if any(k["at"] <= now < k["at"] + CLAIM and not k["used"] for k in claims):
            why = "IN_PROGRESS"
        elif sum(1 for k in claims if now - dt.timedelta(hours=24) < k["at"] <= now) >= LIMIT:
            why = "DAILY_LIMIT"
        fwd = [r for r in use if r["s"] and (r["ct"] is None or r["ct"] < exp)]
        if fwd:
            kind = "FORWARD"
            d0 = min(max(r["need"], exp - 10 * day) if r["ct"] is None else r["ct"] + day for r in fwd)
            d0 = min(max(d0, FIRST), exp)
            rq = {"series": sorted({r["s"] for r in fwd} | {"FXUSDCAD"}), "start_date": iso(d0),
                  "end_date": iso(min(exp, d0 + 366 * day)), "expected_date": iso(exp)}
        else:
            back = sorted((r["need"], r["s"], r["cf"]) for r in use if r["s"] and r["cf"] is not None and r["cf"] > r["need"])
            if not back:
                return dict(res, due=False, reason="UP_TO_DATE", request=None)
            kind = "BACKFILL"
            n, s, cf = back[0]
            grp = {r["s"] for r in use if r["s"] and r["cf"] == cf and r["cf"] > r["need"]}
            rq = {"series": sorted(grp | {"FXUSDCAD"}), "start_date": iso(max(n, cf - 367 * day)), "end_date": iso(cf - day),
                  "expected_date": iso(exp)}
        if why:
            return dict(res, due=False, reason=why, request=None)
        claims.append({"at": now, "request": rq, "used": False})
        return dict(res, due=True, reason=kind, request=rq, claim=claims[-1])

    def request_ok(now, rq, claim=True):
        """a request the database records against (claim=False: only the structural checks of a claimed request)"""
        try:
            ser = rq["series"]
            d0, d1, exp = (D(rq[k]) for k in ("start_date", "end_date", "expected_date"))
        except (KeyError, ValueError, TypeError):
            return False
        if claim and not any(k["request"] == rq and not k["used"] and k["at"] <= now < k["at"] + CLAIM
                             and not any(k2["at"] > k["at"] for k2 in claims) for k in claims):
            return False
        return (0 < len(ser) <= 30 and len(set(ser)) == len(ser) and "FXUSDCAD" in ser
                and all(re.fullmatch(r"FX[A-Z]{3}CAD", s) and s[2:5] in BOC_SERIES for s in ser)
                and d0 <= d1 and (d1 - d0).days <= 366 and d0 >= FIRST and d1 <= now.astimezone(TZ).date() and d1 <= exp
                and exp == expected_date(now))

    def boc(c, d):
        """the newest downloaded rate of c on date d, or None"""
        xs = [q for q in quotes if q["feed"] and q["b"] == c and q["d"] == d]
        return max(xs, key=lambda q: q["v"])["r"] if xs else None

    def boc_before(c, d):
        xs = [q for q in quotes if q["feed"] and q["b"] == c and d - 31 * day <= q["d"] < d]
        return max(xs, key=lambda q: (q["d"], q["v"]))["r"] if xs else None

    def honest(rq, step):
        valet = {s: dict(m) for s, m in F["valet"].items()}
        for s, m in step.get("revise", {}).items():
            valet[s].update(m)
        d0, d1 = D(rq["start_date"]), D(rq["end_date"])
        stop = D(step["withhold_from"]) if "withhold_from" in step else None
        obs, d = [], d0
        while d <= d1:
            o = {s: {"v": valet[s][iso(d)]} for s in rq["series"] if iso(d) in valet.get(s, {}) and (stop is None or d < stop)
                 and iso(d) not in step.get("late", {}).get(s, [])}
            if not o and stop is not None and d >= stop and weekday(d) and step.get("date_only"):
                obs.append({"d": iso(d)})                 # a date listed without any rate
            if o:
                o.update({s: {"v": v} for s, v in step.get("extra_series", {}).items()})
                obs.append(dict(o, d=iso(d)))
            d += day
        det = {s: {"label": s[2:5] + "/CAD", "description": "synthetic", "dimension": {"key": "d", "name": "Date"},
                   "metadata": {"unit": step.get("unit", {}).get(s, "Canadian dollars per " + F["unit_names"][s[2:5]])}}
               for s in rq["series"] if s != step.get("drop_detail")}
        return dict({"terms": {"url": "https://www.bankofcanada.ca/terms/"}, "seriesDetail": det, "observations": obs},
                    **step.get("add_top", {}))

    def answer(rq, step):
        """(status, body text, error) as the Worker passes them"""
        a = step["answer"]
        if a == "valet":
            return 200, json.dumps(honest(rq, step)), None
        if "error" in a:
            return None, None, a["error"]
        if "pad_to" in a:
            b = json.dumps(honest(rq, step))
            return a["status"], b + " " * (a["pad_to"] - len(b.encode())), None
        if "observations" in a:
            return a["status"], json.dumps(dict(honest(rq, {}), observations=a["observations"])), None
        return a["status"], a["raw"] if "raw" in a else json.dumps(a["json"]), None

    def validate(now, rq, status, body, error):
        """-> (reason, None) or (None, (rows, publication dates))"""
        if error is not None:
            return (error if error in FEED_REASONS_FETCH else "FETCH_FAILED"), None
        if status != 200:
            return "HTTP_STATUS", None
        if len(body.encode()) > 2000000:
            return "BODY_TOO_LARGE", None
        try:
            j = json.loads(body)
        except ValueError:
            return "NOT_JSON", None
        if not isinstance(j, dict) or not isinstance(j.get("observations"), list):
            return "NO_OBSERVATIONS", None
        if set(j) - {"observations", "seriesDetail", "terms", "groupDetail"}:
            return "RESPONSE_UNEXPECTED", None
        ser = sorted(rq["series"])
        det = j.get("seriesDetail")
        if (not isinstance(det, dict) or sorted(det) != ser or
                any(not str(((det[s] or {}).get("metadata") or {}).get("unit", "")).startswith("Canadian dollars per ") for s in ser)):
            return "SERIES_UNEXPECTED", None
        d0, d1 = D(rq["start_date"]), D(rq["end_date"])
        rows, seen, pub = [], set(), set()
        for o in j["observations"]:
            if not isinstance(o, dict) or not isinstance(o.get("d"), str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", o["d"]):
                return "DATE_INVALID", None
            try:
                d = D(o["d"])
            except ValueError:
                return "DATE_INVALID", None
            if not d0 <= d <= d1:
                return "DATE_OUTSIDE_REQUEST", None
            if d in seen:
                return "DATE_DUPLICATE", None
            seen.add(d)
            if set(o) - {"d"} - set(ser):
                return "SERIES_UNEXPECTED", None
            for s in ser:
                if s not in o or o[s] == {}:
                    continue
                x = o[s]
                if (not isinstance(x, dict) or set(x) != {"v"} or not isinstance(x["v"], str)
                        or not re.fullmatch(r"[0-9]{1,8}(\.[0-9]{1,10})?", x["v"]) or Decimal(x["v"]) <= 0):
                    return "VALUE_INVALID", None
                rows.append((s, s[2:5], d, Decimal(x["v"])))
                pub.add(d)
        exp = D(rq["expected_date"])
        last = d1 - day if d1 == exp and grace(now, exp) else d1
        cal = pub | {q["d"] for q in quotes if q["feed"] and d0 - 14 * day <= q["d"] <= d1 + 14 * day}
        prevpub = max((x for x in cal if x < d0), default=None)
        nextpub = min((x for x in cal if x > last), default=None)
        n, d = 0, (prevpub + day if prevpub else d0)
        while d <= (nextpub - day if nextpub else last):
            if weekday(d):
                n = 0 if d in cal else n + 1
                if n >= 4:
                    return "PUBLICATION_GAP", None
            d += day
        if d1 in cal:
            conf = d1
        elif nextpub is not None or last in cal:
            conf = last
        else:
            conf = max((x for x in cal if d0 <= x <= last), default=d0 - day)
        for c in sorted({r[1] for r in rows}):
            prev = None
            for _, _, d, r in sorted(x for x in rows if x[1] == c):
                p = prev if prev is not None else boc_before(c, d)
                if p is not None and (r < p / 2 or r > p * 2):
                    return "VALUE_IMPLAUSIBLE", None
                prev = r
        return None, (rows, cal, conf)

    def record(now, k, step):
        rq = k["request"]
        k["used"] = True
        status, body, error = answer(rq, step)
        exp, d0, d1 = D(rq["expected_date"]), D(rq["start_date"]), D(rq["end_date"])
        reason, ok = validate(now, rq, status, body, error)
        if reason:
            runs.append({"at": now, "outcome": "FAILED", "ok": False})
            last_ok = max((r["at"] for r in runs if r["ok"]), default=None)
            streak = [r for r in runs if r["outcome"] == "FAILED" and (last_ok is None or r["at"] > last_ok)]
            alerted = len(streak) >= 3 and notify("FX_FEED_FAILED", id(streak[0]), count=len(streak))
            return {"outcome": "FAILED", "reason": reason, "alerted": alerted, "failures_in_a_row": len(streak)}
        rows, cal, conf = ok
        new = [(s, c, d, r) for s, c, d, r in rows if boc(c, d) != r]
        revised = sum(1 for s, c, d, r in new if boc(c, d) is not None)
        v = nextv() if new else None
        cov, gaps = {}, {}
        for s in sorted(rq["series"]):
            c = s[2:5]
            g = known_gap.get(c)
            owed = sorted(d for d in cal if d0 <= d <= conf and d >= available[c] and not (g and g[0] <= d <= g[1])
                          and not any(x == s and y == d for x, _, y, _ in rows) and boc(c, d) is None)
            to = conf
            recent = [d for d in owed if weekdays(d, exp) < 2]                          # not yet a gap: requested again
            if recent:
                to = min(recent) - day
            gaps[s] = [d for d in owed if d <= to]
            cov[s] = to
            coverage.append({"series": s, "start": d0, "to": to})
        for s, c, d, r in sorted(new, key=lambda x: (x[2], x[1])):
            quotes.append({"b": c, "q": "CAD", "d": d, "r": r, "v": v, "src": SRC, "feed": True})
        for s in sorted(gaps):
            if gaps[s]:
                notify("FX_FEED_SERIES_GAP", f"{s}:{iso(gaps[s][0])}", currency=s[2:5], count=len(gaps[s]))
        runs.append({"at": now, "outcome": "RECORDED" if new else "NO_NEW_DATA", "ok": bool(new) or min(cov.values()) >= exp})
        return {"outcome": "RECORDED" if new else "NO_NEW_DATA", "recorded": len(new), "revised": revised,
                "gaps": sum(len(x) for x in gaps.values()), "covered_to": iso(min(cov.values())),
                "coverage": {s: iso(x) for s, x in cov.items()}}

    # ---- rates as every report reads them (fx_rate_at)
    def pair(b, c, d):
        xs = [q for q in quotes if q["feed"] and {q["b"], q["q"]} == {b, c} and q["d"] <= d]
        if not xs:
            return None
        q = max(xs, key=lambda q: (q["d"], q["v"], q["b"] == b))
        return {"rate": q["r"] if q["b"] == b else r10(1 / q["r"]), "d": q["d"], "src": q["src"]}

    def reference(b, c, d):
        if "CAD" not in (b, c):                               # only through CAD, never a direct quote of the pair
            l1, l2 = pair(b, "CAD", d), pair(c, "CAD", d)
            if not (l1 and l2):
                return None
            dm = min(l1["d"], l2["d"])
            return {"rate": txt(r10(l1["rate"] / l2["rate"])), "quality": "STALE" if (d - dm).days > 7 else "REFERENCE",
                    "rate_date": iso(dm), "source": f"cross via CAD: {l1['src']} / {l2['src']}"[:120]}
        o = pair(b, c, d)
        if o is None:
            return None
        return {"rate": txt(o["rate"]), "quality": "STALE" if (d - o["d"]).days > 7 else "REFERENCE", "rate_date": iso(o["d"]),
                "source": o["src"]}

    def rate(b, c, d):
        if b == c:
            return {"rate": "1", "quality": "IDENTITY", "rate_date": None, "source": None}
        for x, y, inv in ((b, c, False), (c, b, True)):
            s = [o for o in overrides if o["base"] == x and o["quote"] == y and o["rate_date"] == iso(d)]
            if s:
                r = Decimal(s[-1]["rate"])
                return {"rate": txt(r10(1 / r) if inv else r), "quality": "OVERRIDE", "rate_date": iso(d), "source": None}
        for x, y, inv in ((b, c, False), (c, b, True)):
            s = [o for o in settlements if o["base"] == x and o["quote"] == y and o["as_of"] == iso(d)]
            if s:
                r = Decimal(s[-1]["rate"])
                return {"rate": txt(r10(1 / r) if inv else r), "quality": "EVIDENCED_SETTLEMENT", "rate_date": iso(d), "source": s[-1]["source"]}
        return reference(b, c, d) or {"rate": None, "quality": "MISSING", "rate_date": None, "source": None}

    def snapshot_status(sn):
        cut = sn["horizon"] or dt.date.max                # no date at all: the valuation horizon is unknown
        later = [q for q in quotes + markers if q["v"] > sn["v"] and q["d"] <= cut] + \
                [o for o in settlements + overrides if o["v"] > sn["v"] and D(o.get("as_of") or o.get("rate_date")) <= cut]
        return {"status": "STALE" if later else "CURRENT", "reasons": ["FX_CHANGED"] if later else [],
                "as_of": iso(sn["as_of"])}

    def own_date(code, prm):
        """the date a catalog report uses: a point report's as_of, a tax report's year end, a period report's end (date_to,
        else as_of)"""
        if code in POINT_REPORTS:
            return D(prm["as_of"])
        if code in TAX_REPORTS:
            return dt.date(int(prm["tax_year"]), 12, 31)
        return D(prm.get("date_to") or prm["as_of"])

    def basis(b, c, d):
        """the reference basis of a pair on a date (fx_basis_at): a holiday marker of the pair and date stands unless the
        Bank recorded a quote of that pair and date after it"""
        ms = [m for m in markers if {m["b"], m["q"]} == {b, c} and m["d"] == d]
        if ms:
            m = max(ms, key=lambda m: m["v"])
            if not any(q["feed"] and q["b"] == m["b"] and q["q"] == m["q"] and q["d"] == d and q["v"] > m["v"] for q in quotes):
                return {"rate": None, "quality": "MISSING", "rate_date": None}
        x = reference(b, c, d)
        return {k: x[k] for k in ("rate", "quality", "rate_date")} if x else {"rate": None, "quality": "MISSING", "rate_date": None}

    out_steps, out_checks = {}, {}
    for step in F["steps"]:
        now = ts(step["now"])
        if "unsupported_account" in step:
            held.add(step["unsupported_account"]["currency"])
        if "save_report" in step:
            prm = step["save_report"]["params"]
            report_currencies.add(prm["reporting_currency"])
            d = own_date(step["save_report"]["report_code"], prm)
            snaps[step["name"]] = {"as_of": d, "horizon": d, "v": seq[0]}
            continue
        if "legacy_snapshot" in step:
            L = step["legacy_snapshot"]
            if L.get("with_result"):                  # saved by the 9075/9076 path: a raw as_of in the filters, the result's own date
                snaps[step["name"]] = {"as_of": D(L["as_of"]), "horizon": snaps[L["from"]]["horizon"], "v": seq[0]}
            else:                                     # saved before 9075: no date stored, no result kept
                snaps[step["name"]] = {"as_of": None, "horizon": None, "v": seq[0]}
            continue
        if "missing_marker" in step:                  # a holiday marker the Owner records (quality MISSING)
            for m in step["missing_marker"]:
                markers.append({"b": m["base"], "q": m["quote"], "d": D(m["as_of"]), "v": nextv()})
            continue
        if "settlement" in step:
            settlements.append(dict(step["settlement"], v=nextv()))
            continue
        if "override" in step:
            overrides.append(dict(step["override"], v=nextv()))
            continue
        if "reference" in step:                       # typed by the Owner: refused, nothing stored
            for q in step["reference"]:
                owner_reference[f"{q['base']}->{q['quote']} {q['as_of']}"] = "FX_REFERENCE_BANK_ONLY"
            continue
        if "typed_reference" in step:                 # stored by an earlier release's command: kept, never the Bank's
            for q in step["typed_reference"]:
                quotes.append({"b": q["base"], "q": q["quote"], "d": D(q["as_of"]), "r": Decimal(q["rate"]), "v": nextv(),
                               "src": q["source"], "feed": False})
            continue
        if "restored_quote" in step:                  # loaded by a restore without a valid download: never the Bank's
            for q in step["restored_quote"]:
                quotes.append({"b": q["base"], "q": "CAD", "d": D(q["as_of"]), "r": Decimal(q["rate"]), "v": nextv(),
                               "src": SRC, "feed": False})
                provenance.append(f"{q['base']} {q['as_of']} RUN_REFERENCE_INVALID")
            continue
        if step.get("check") == "saved_report":
            out_checks[step["name"]] = snapshot_status(snaps[step["snapshot"]])
            continue
        if step.get("concurrent"):
            first, second = due(now), due(now)            # the second waits for the first's claim and finds it open
            out_steps[step["name"]] = {"first": {"due": first["due"], "reason": first["reason"], "request": first["request"]},
                                       "second": {"due": second["due"], "reason": second["reason"], "request": second["request"]}}
            continue
        dd = due(now)
        out_steps[step["name"]] = {"due": dd["due"], "reason": dd["reason"], "request": dd["request"], "unsupported": dd["unsupported"],
                                   "run": record(now, dd["claim"], step) if dd["due"] else None}
    rates = {n: rate(q["base"], q["quote"], D(q["date"])) for n, q in F["rates"].items()}
    bases = {n: basis(q["base"], q["quote"], D(q["date"])) for n, q in F.get("reference_basis", {}).items()}
    positions = {}
    for p in F["positions"]:
        b = Book(fixture)
        for e in fixture["events"]:
            if e["date"] <= p["as_of"]:
                b.apply(e)
        known = defaultdict(lambda: ZERO)
        for a in b.kind:
            known[b.cur[a]] += -b.bal[a] if b.liability(a) else b.bal[a]
        rc = p["reporting_currency"]
        for c in sorted(known):
            r = rate(c, rc, D(p["as_of"]))
            unit = Decimal(1).scaleb(-F["minor_units"].get(rc, 2))      # the reporting currency's minor unit (JPY: none)
            positions[f"{p['as_of']} {rc} {c}"] = dict(r, known_net=f"{known[c]:.2f}", value=None if r["rate"] is None else
                                                      f"{(known[c] * Decimal(r['rate'])).quantize(unit, ROUND_HALF_EVEN)}")
    refused = {}
    for x in F["refused_requests"]:                               # claimed by hand: only the request's own checks refuse them
        refused[x["name"]] = "accepted" if request_ok(ts(x["now"]), x["request"], claim=False) else "REQUEST_INVALID"
    cov = {}
    for s in sorted({c["series"] for c in coverage}):
        f_, t_ = covered(s)
        cov[s] = {"covered_from": iso(f_), "covered_to": iso(t_)}
    return {"steps": out_steps, "saved_report": out_checks, "refused": refused, "rates": rates, "reference_basis": bases,
            "positions": positions,
            "owner_reference": owner_reference,
            "expected_dates": {s: iso(expected_date(ts(s))) for s in F["expected_dates"]},
            "quotes": sorted(f"{q['b']} {iso(q['d'])} {txt(q['r'])}" for q in quotes if q["feed"]),
            "coverage": cov,
            "notices": {"FX_FEED_FAILED": [n[2]["count"] for n in notices if n[0] == "FX_FEED_FAILED"],
                        "FX_FEED_UNSUPPORTED": [n[1] for n in notices if n[0] == "FX_FEED_UNSUPPORTED"],
                        "FX_FEED_HISTORY_UNAVAILABLE": [n[1] for n in notices if n[0] == "FX_FEED_HISTORY_UNAVAILABLE"],
                        "FX_FEED_BEHIND": [f"{n[1]} {n[2]['count']}" for n in notices if n[0] == "FX_FEED_BEHIND"],
                        "FX_FEED_SERIES_GAP": [f"{n[2]['currency']} {n[1].split(':')[1]} {n[2]['count']}" for n in notices
                                               if n[0] == "FX_FEED_SERIES_GAP"]},
            "runs": {"total": len(runs), "failed": sum(1 for r in runs if r["outcome"] == "FAILED")},
            "provenance": sorted(provenance),
            "claims": len(claims)}


# ------------------------------------------------------------------------------------------------ tax tags (AT-BR-S39)
class TagBook:
    """BR-TAX-5 with the Owner's decision A of 2026-12-22, replayed step by step. A category carries at most one tag, read as
    of a step for every year; a subcategory has its own tag only. A transaction counts whole for one person: the person
    assigned to it (a correction keeps the person of the original; the reversal always goes with its original), else the one
    person who is the only legal owner, at 100 percent on the transaction date, of every account it moves (the account of the
    item when it explains Unresolved Funds), else nobody."""

    def __init__(self, fx):
        self.fx, self.T = fx, fx["tax_tags"]
        self.tag, self.journals, self.assigned, self.own, self.items = {}, {}, {}, [], {}
        self.reverses, self.replaces, self.corrected = {}, {}, set()

    def cur(self, a):
        return self.fx["accounts"][a]["currency"]

    def add(self, name, date, lines, item=None):
        accts = [l["account"] for l in lines if "account" in l]
        cur = self.cur(accts[0] if accts else item)
        self.journals[name] = {"date": date, "item": item, "accts": sorted(set(accts)),
                               "cats": [(l["category"], cur, D(l["amount"])) for l in lines if "category" in l]}

    def step(self, s):
        d = s["do"]
        if d == "opening":
            pass                                                       # an opening is no spending
        elif d == "post":
            self.add(s["name"], s["date"], s["lines"])
        elif d == "unresolved":
            self.items[s["item"]] = s["account"]                       # not yet spending of any category
        elif d == "resolve":
            self.add(s["name"], s["date"], [{"category": s["category"], "amount": s["amount"]}], self.items[s["item"]])
        elif d == "correct":
            o = self.journals[s["journal"]]
            self.journals[s["reversal"]] = dict(o, cats=[(c, k, -x) for c, k, x in o["cats"]])
            self.reverses[s["reversal"]] = s["journal"]
            self.add(s["replacement"], s["date"], s["lines"])
            self.replaces[s["replacement"]] = s["journal"]
            self.corrected.add(s["journal"])
        elif d == "undo":                                              # the explanation counts no more; the item is open again
            o = self.journals[s["journal"]]
            self.journals[s["reversal"]] = dict(o, cats=[(c, k, -x) for c, k, x in o["cats"]])
            self.reverses[s["reversal"]] = s["journal"]
            self.corrected.add(s["journal"])
        elif d == "assign":
            self.assigned[s["journal"]] = s["party"]
        elif d == "tag":
            self.tag[(s["category"], s["currency"])] = s["tag"]
        elif d == "ownership":
            self.own += [dict(e, account=s["account"]) for e in s["events"]]
        else:
            raise ValueError(f"tax tag step {d}")

    def tag_of(self, cat, cur):
        return self.tag[(cat, cur)] if (cat, cur) in self.tag else self.T["default_tags"].get(cat)

    def holders(self, a, date, kinds):
        """the shares of an account on a date: per party and kind the latest event in effect"""
        last = {}
        for e in self.own:                                             # in the order recorded: a later one of a date wins
            k = (e["party"], e["kind"])
            if e["account"] == a and e["kind"] in kinds and e["from"] <= date and (k not in last or e["from"] >= last[k]["from"]):
                last[k] = e
        return {p: D(e["share"]) for (p, _), e in last.items() if e["event"] == "set"}

    def person(self, j):
        """(party or None, basis)"""
        root = self.reverses.get(j, j)
        k = root
        while k is not None:
            if k in self.assigned:
                if self.assigned[k] is not None:
                    return self.assigned[k], "assigned"
                break
            k = self.replaces.get(k)
        jr = self.journals[root]
        found = set()
        for a in jr["accts"] or [jr["item"]]:
            h = self.holders(a, jr["date"], ("legal_owner",))
            one = next(iter(h)) if len(h) == 1 else None
            found.add(one if one and h[one] == 100 and self.fx["parties"][one]["kind"] == "person" else None)
        return (next(iter(found)), "account_owner") if len(found) == 1 and None not in found else (None, "unassigned")

    def report(self, run):
        T, y = self.T, str(run["year"])
        vis, f = T["viewers"][run["viewer"]], run.get("filters", {})
        inst = lambda a: self.fx["accounts"][a]["institution"]         # noqa: E731
        sc = {a for a in vis if f.get("currency", self.cur(a)) == self.cur(a) and f.get("institution_id", inst(a)) == inst(a)
              and f.get("jurisdiction", self.fx["institutions"][inst(a)]["jurisdiction"]) == self.fx["institutions"][inst(a)]["jurisdiction"]
              and a in f.get("account_ids", [a])
              and ("holder_party_id" not in f or f["holder_party_id"] in self.holders(a, y + "-12-31", ("legal_owner", "beneficial_owner")))}
        g = {}
        for name, j in self.journals.items():
            at = set(j["accts"]) or {j["item"]}
            if j["date"][:4] != y or not at <= set(vis) or not at & sc:
                continue
            who, _ = self.person(name)
            if who not in (None, run["taxpayer"]):
                continue                                               # another person's: not in this summary
            for c, cur, x in j["cats"]:
                t = self.tag_of(c, cur)
                if t:
                    r = g.setdefault((t, c, cur, "taxpayer" if who else "unassigned"), {"amount": ZERO, "live": set(), "journals": set()})
                    r["amount"] += x
                    r["journals"].add(name)
                    if name not in self.reverses and name not in self.corrected:
                        r["live"].add(name)
        order = [t[0] for t in T["tags"]]
        zh = run.get("lang") == "zh-Hans"
        rows, tot = {}, {}
        for (t, c, cur, who), r in g.items():
            if not r["live"] and not r["amount"]:
                continue
            rows[f"{t}|{c}|{cur}|{who}"] = {"amount": _m(r["amount"]), "count": len(r["live"]), "journals": sorted(r["journals"]),
                                            "label": T["category_zh"][c] if zh else c}
            z = tot.setdefault((order.index(t), cur, t), {"taxpayer": ZERO, "unassigned": ZERO})
            z[who] += r["amount"]
        return {"rows": rows, "totals": [[t, cur, _m(z["taxpayer"]), _m(z["unassigned"])] for (_, cur, t), z in sorted(tot.items())],
                "unassigned_flag": any(k.endswith("|unassigned") for k in rows)}


def tax_tags(fixture):
    T = fixture["tax_tags"]
    b, cps = TagBook(fixture), {}
    for s in T["timeline"]:
        b.step(s)
        if s.get("checkpoint"):
            cps[s["checkpoint"]] = {"runs": {n: b.report(r) for n, r in T["runs"].items()},
                                    "persons": {j: list(b.person(j)) for j in sorted(b.journals)}}
    saved = {x["name"]: x["reasons"] for x in T["saved_reports"]}
    return {"checkpoints": cps, "saved_reports": saved, "default_tags": T["default_tags"], "tags": T["tags"]}


# ------------------------------------------------------------------------------------------ balances by date and version (AT-BR-S41)
def balance_history(fixture):
    """{step: {account: {date: amount or status}}}: the balance of every account at every date as it was known after each step.
    An entry counts from the step that made it visible (a batch: its activation; a voided batch never), on the posting date
    known at that step: the newest confirmation, else the date it was posted with. A correction adds a reversal on the date the
    original had then, and the replacement on its own date. A revised opening replaces the one before it. Ledger sign: an amount
    owed on a card is negative."""
    T = fixture["balance_history"]
    entry, seen, dates, anchors, pending = {}, set(), {}, {}, {}
    out = {}

    def add(name, date, lines):
        entry[name] = {a: Decimal(x) for a, x in lines.items()}
        dates[name] = date
    for s in T["timeline"]:
        t = s["type"]
        if t == "opening":
            anchors[s["account"]] = (s["date"], Decimal(s["amount"]))
        elif t == "post":
            add(s["name"], s["date"], s["lines"])
            seen.add(s["name"])
        elif t == "confirm":
            dates[s["name"]] = s["date"]
        elif t == "correct":
            add(s["reversal"], dates[s["name"]], {a: -x for a, x in entry[s["name"]].items()})
            add(s["replacement"], s["date"], s["lines"])
            seen |= {s["reversal"], s["replacement"]}
        elif t == "batch":
            pending[s["batch"]] = [j["name"] for j in s["journals"]]
            for j in s["journals"]:
                add(j["name"], j["date"], j["lines"])
        elif t == "batch_end":
            if s["event"] == "activated":
                seen |= set(pending[s["batch"]])
        else:
            raise ValueError(t)
        view = {}
        for a in fixture["accounts"]:
            if a not in anchors:
                view[a] = {d: "NO_OPENING" for d in T["dates"]}
                continue
            d0, x0 = anchors[a]
            view[a] = {d: "BEFORE_OPENING" if d < d0 else
                       _m(x0 + sum((entry[n].get(a, ZERO) for n in seen if dates[n] <= d), ZERO)) for d in T["dates"]}
        out[s["id"]] = view
    return out


# ---- BR-MEM-8 the individual view (AT-BR-S43) ----
def person_view(fixture, day, reporting, own=False):
    """What each person's own view shows on `day`: an account counts by the person's recorded share (the beneficial share where
    one is recorded, else the legal one), an account with no holder on record stands apart and is not counted, and the family
    counts every account once. own: as that person sees it, only accounts they are the recorded (legal) holder of, and nothing
    about the family. Rounding (half even) happens on what is shown, never before adding up."""
    from decimal import ROUND_HALF_EVEN
    m = lambda x: f"{x.quantize(D('0.01'), ROUND_HALF_EVEN)}"  # noqa: E731
    usd_cad = D(fixture["usd_cad"][day])
    rate = {(c, c): D(1) for c in ("CAD", "USD")}
    rate["USD", "CAD"], rate["CAD", "USD"] = usd_cad, (D(1) / usd_cad).quantize(Decimal(1).scaleb(-10), ROUND_HALF_EVEN)
    bal = {n: D(x["opening"]) for n, x in fixture["accounts"].items()}
    for t in fixture["transfers"]:
        if t["date"] <= day:
            bal[t["from"]] -= D(t["amount"])
            bal[t["to"]] += D(t["amount"])

    def shares(x):
        last = {}
        for h in x.get("holders", []):                         # a later record replaces the shares of the same kind
            if h["from"] <= day:
                last[h["kind"]] = h["shares"]
        kind = "beneficial_owner" if "beneficial_owner" in last else "legal_owner"
        return kind, {p: D(s) for p, s in last.get(kind, {}).items()}

    fam, fam_rc, out = {}, ZERO, {}
    for n, x in fixture["accounts"].items():
        fam[x["currency"]] = fam.get(x["currency"], ZERO) + bal[n]
        fam_rc += bal[n] * rate[x["currency"], reporting]
    apart = sorted(n for n, x in fixture["accounts"].items() if not shares(x)[1])
    for who in ("one", "two", "owner"):
        acc, tot, tot_rc = {}, {}, ZERO
        for n, x in fixture["accounts"].items():
            kind, sh = shares(x)
            if who not in sh or own and not any(who in h["shares"] for h in x["holders"] if h["kind"] == "legal_owner"):
                continue
            part = bal[n] * sh[who] / 100
            conv = part * rate[x["currency"], reporting]
            tot[x["currency"]] = tot.get(x["currency"], ZERO) + part
            tot_rc += conv
            acc[n] = [format(sh[who].normalize(), "f"), kind, len(sh) > 1, m(bal[n]), m(part), m(conv)]
        out[who] = {"accounts": acc, "apart": [] if own else apart, "totals": {c: m(v) for c, v in tot.items()}, "total": m(tot_rc),
                    "family": None if own else {"totals_by_currency": {c: m(v) for c, v in fam.items()}, "total_reporting": m(fam_rc)}}
    return out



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


# ---- BR-ACC-13 the full account number (AT-BR-S44) ----
def account_numbers(fixture):
    """After each step: the answer, and per account the number the Owner can open, the submission that waits and the closed
    numbers in the order they were closed. One current number per account; a new submission takes the place of the one that
    waits; a number equal to the stored one (spaces and hyphens apart) is received and leaves nothing to decide; approval needs
    the number to have been opened; a rejected number is gone. opened counts the recorded openings of each account."""
    import re
    bare = lambda x: re.sub("[ -]", "", x)  # noqa: E731
    now, waits, closed, opened, out = {}, {}, {}, {}, []
    for st in fixture["steps"]:
        k, x, do = st["account"], fixture["accounts"][st["account"]], st["do"]
        if do == "submit":
            n = fixture["numbers"][st["number"]]
            if x["kind"] not in ("bank_deposit", "investment", "loan_payable", "loan_receivable"):
                r = "ACCOUNT_KIND_LAST4_ONLY"
            elif len(bare(n)) < 5 or not re.fullmatch("[0-9A-Z]+([ -][0-9A-Z]+)*", n):
                r = "VALIDATION_FAILED"
            elif x["last4"] is None:
                r = "ACCOUNT_REFERENCE_MISSING"
            elif bare(n)[-4:] != x["last4"]:
                r = "ACCOUNT_REFERENCE_DIFFERS"
            else:
                r = f"RECEIVED {x['last4']}"
                waits.pop(k, None)
                if bare(now.get(k, "")) != bare(n):
                    waits[k] = {"number": n, "seen": False}
        elif do in ("open_account", "open_waiting"):
            r = now.get(k) if do == "open_account" else waits.get(k, {}).get("number")
            if r is None:
                r = "NOT_AVAILABLE"
            else:
                opened[k] = opened.get(k, 0) + 1
                if do == "open_waiting":
                    waits[k]["seen"] = True
        elif k not in waits:
            r = "PROPOSAL_NOT_OPEN"
        elif do == "approve":
            r = "approve" if waits[k]["seen"] else "NUMBER_NOT_OPENED"
            if waits[k]["seen"]:
                if k in now:
                    closed.setdefault(k, []).append(now[k])
                now[k] = waits.pop(k)["number"]
        else:
            r = "reject"
            waits.pop(k)
        out.append({"answer": r, "current": dict(now), "waiting": {a: w["number"] for a, w in waits.items()}, "closed": {a: list(c) for a, c in closed.items()},
                    "opened": dict(opened)})
    return out
