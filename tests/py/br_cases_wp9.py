# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP9 cases: reports. AT-BR-S28 (BR-RPT-4): a saved report keeps its exact result; every dependency recorded later marks
it STALE with its own reason; it re-displays byte for byte; revocation comes first and discloses nothing. AT-BR-INT-5
(BR-INT-5): the saved result and an exact recompute at its ledger version under its saved scope keep the original SHA-256
after a backdated correction, the report run now shows the corrected figures, and historical and current grants are
tested apart. Expected values come only from tests/oracle/br_oracle.py."""
import hashlib
import json
from decimal import Decimal

import psycopg

import run_br_acceptance as R
import br_cases_wp2 as W2
import run_s4_core1 as C1
import run_s4_core4 as C4


def _m(x):
    return None if x is None else f"{Decimal(x):.2f}"


class World:
    """A fresh synthetic household holding the fixture's accounts and events; journals named in the fixture are kept."""

    def __init__(self, server, fx):
        self.fx = fx
        self.H = W2.world(server, fx)
        self.names, self.party, self.inst = {}, {}, {}
        with self.H.definer() as cx:
            self.acc_id = {n: str(cx.execute("select account_id from bnx.account_currency where id = %s",
                                             (a["account_currency_id"],)).fetchone()[0]) for n, a in self.H.acs.items()}
        for e in fx["events"]:
            self.apply(e)
        iv = fx.get("investments")
        if iv:
            self.inst[iv["instrument"]] = "00000000-0000-4000-8000-0000000000f1"
            lot = iv["lot"]
            self.H.cmd(self.H.owner, "record_investment_lot", account_currency_id=self.H.acs[lot["account"]]["account_currency_id"],
                       instrument_id=self.inst[iv["instrument"]], units=lot["units"], cost=lot["cost"], acquired_on=lot["date"],
                       source_journal_id=self.names.get("J_BUY"), evidence_ref={"doc": "synthetic-trade-confirmation"})
            self.H.cmd(self.H.owner, "record_valuation", instrument_id=self.inst[iv["instrument"]], valuation_date=iv["price"]["date"],
                       price=iv["price"]["price"], currency="CAD", source="Synthetic price feed")

    def ac(self, n):
        return self.H.acs[n]

    def apply(self, e):
        H, t = self.H, e["type"]
        if t == "bank_purchase":
            a = self.ac(e["account"]); cat = W2.category(H, "expense", e["category"], a["currency"])
            r = W2.post(H, "consumption_expense", e["date"], [W2.line(H, a["ledger_account_id"], a["currency"], -Decimal(e["amount"])),
                                                               W2.line(H, cat, a["currency"], e["amount"])], "Synthetic purchase")
        elif t == "internal_transfer" and e.get("investment_subscription"):
            f, to = self.ac(e["from"]), self.ac(e["to"])
            r = W2.post(H, "investment_subscription", e["date"], [W2.line(H, to["ledger_account_id"], to["currency"], e["amount"]),
                                                                   W2.line(H, f["ledger_account_id"], f["currency"], -Decimal(e["amount"]))],
                        "Synthetic fund purchase")
        else:
            r = W2.apply(H, e)
        if e.get("name"):
            self.names[e["name"]] = r["journal_id"]
        return r

    def party_id(self, n):
        if n not in self.party:
            self.party[n] = self.H.cmd(self.H.owner, "create_party", kind="person", display_name=f"Synthetic {n}")["party_id"]
        return self.party[n]

    def params(self, p):
        p = dict(p)
        if "taxpayer" in p:
            p["taxpayer_party_id"] = self.party_id(p.pop("taxpayer"))
        return p

    def change(self, c):
        """Apply one dependency change through the system's own commands."""
        H, t = self.H, c["type"]
        if t == "bank_purchase":
            return self.apply(c)
        if t == "correct":
            a = self.ac("A"); j = self.names[c["target"]]
            with H.definer() as cx:
                d, desc = cx.execute("select transaction_date::text, description from bnx.journal_entry where id = %s", (j,)).fetchone()
                cat = cx.execute("select jl.ledger_account_id::text from bnx.journal_line jl where jl.journal_id = %s and jl.ledger_account_id <> %s",
                                 (j, a["ledger_account_id"])).fetchone()[0]
            r = H.cmd(H.owner, "correct_transaction", journal_id=j, reason="synthetic backdated correction",
                      replacement={"transaction_date": d, "description": desc, "lines": [
                          W2.line(H, a["ledger_account_id"], a["currency"], -Decimal(c["amount"])), W2.line(H, cat, a["currency"], c["amount"])]})
            self.names[c["target"]] = r.get("replacement_journal_id", j)
            return r
        if t == "unresolved":
            r = H.cmd(H.owner, "open_unresolved", account_currency_id=self.ac(c["account"])["account_currency_id"],
                      amount=f"{-Decimal(c['amount']):.2f}", transaction_date=c["date"], description="Synthetic unexplained payment")
            self.names[c["item"]] = r["clearing_item_id"]
            return r
        if t == "explain":
            r = H.cmd(H.owner, "resolve_unresolved", clearing_item_id=self.names[c["item"]], amount=c["amount"], transaction_date=c["date"],
                      description="Synthetic explanation", ledger_account_id=W2.category(H, "expense", c["category"], "CAD"))
            self.names[c["name"]] = r["journal_id"]
            return r
        if t == "undo":
            return H.cmd(H.owner, "reverse_unresolved_resolution", clearing_item_id=self.names[c["item"]], journal_id=self.names[c["target"]],
                         reason="synthetic undo")
        if t == "opening_revision":
            return H.cmd(H.owner, "set_opening", account_currency_id=self.ac(c["account"])["account_currency_id"], anchor_date=c["date"],
                         amount=c["amount"], reason="synthetic opening revision")
        if t == "ownership":
            return H.cmd(H.owner, "record_ownership", account_id=self.acc_id[c["account"]], evidence_kind="document",
                         events=[{"party_id": self.party_id(c["party"]), "kind": c["kind"], "event": "set", "share": c["share"],
                                  "effective_from": c["effective_from"]}])
        if t == "statement":
            a = self.ac(c["account"])
            lines = []
            for x in c["rows"]:              # a row matches a journal already posted, or one posted with it (a later period)
                j = self.apply(x["post"])["journal_id"] if "post" in x else self.names[x["matches"]]
                lines.append({"date": x["date"], "amount": x["amount"], "description": x["description"], "matches_journal_id": j})
            p = H.cmd(H.owner, "draft_statement", account_currency_id=a["account_currency_id"], period_from=c["period_from"],
                      period_to=c["period_to"], opening_balance=c["opening"], closing_balance=c["closing"], sign_convention="asset_positive",
                      lines=lines)
            if p["hold_reasons"]:
                raise R.Mismatch(f"coverage statement held: {p['hold_reasons']}")
            C4.approve(H, H.owner, p)
            st = C4.run_plan(H, p["plan_id"])
            if st[-1] != "activated":
                raise R.Mismatch(f"coverage statement plan {st}")
            return p
        if t == "fx_quote":
            assert c["quote"] == "CAD", c                                  # CR-10 decision B: reference rates come from the Bank
            return H.bank_rate(c["base"], c["as_of"], c["rate"])
        if t == "price":
            return H.cmd(H.owner, "record_valuation", instrument_id=self.inst[c["instrument"]], valuation_date=c["date"], price=c["price"],
                         currency="CAD", source="Synthetic price feed")
        if t == "definition":
            with H.definer() as cx:            # what a migration does when a report's definition changes (a new version)
                cx.execute("insert into bnx.report_definition(report_id, version, query_function, parameters_schema, crosswalk) "
                           "select report_id, version + 1, query_function, parameters_schema, crosswalk from bnx.report_definition "
                           "where report_id = %s order by version desc limit 1", (c["report"],))
                cx.execute("insert into bnx.report_definition_dependency select d.report_id, d.version + 1, d.depends_on "
                           "from bnx.report_definition_dependency d where d.report_id = %s order by d.version desc limit 1", (c["report"],))
                cx.commit()
            return None
        raise R.Mismatch(f"change {t} has no mapping")

    def member_sees(self, names):
        """The member's view grants: exactly the named accounts (every other account withdrawn)."""
        for n, acc in sorted(self.acc_id.items()):
            self.H.cmd(self.H.owner, "set_grant", member_id=self.H.member_id, account_id=acc, can_view=n in names, can_post=False)

    def save(self, cred, report, params):
        return self.H.cmd(cred, "create_report_snapshot", report_code=report, params=self.params(params))

    def status(self, cred, sid):
        return self.H.q(cred, "snapshot_status", snapshot_id=sid)

    def replay(self, cred, sid, recompute=True):
        return self.H.q(cred, "replay_snapshot", snapshot_id=sid, recompute=recompute)

    def close(self):
        self.H.close()


def _sha(obj_text):
    return hashlib.sha256(obj_text.encode()).hexdigest()


@R.case("AT-BR-S28", "each_dependency_revocation_first", "S28_saved_reports.json")
def s28(server, fx, exp):
    """For each dependency of BR-RPT-4 a report saved just before the change turns STALE with that dependency's reason;
    it re-displays unchanged and recomputes to the same SHA-256. A posting after the report date and an FX quote for a
    native report change nothing. A member who saved a report and then lost the grant gets ACCESS_REVOKED for its status,
    its result and its archived copy (the artifact link), and the list shows only the id and that status."""
    want = exp["saved_reports"]
    W = World(server, fx)
    H = W.H
    act, e, neg = {}, {}, {}
    try:
        sr = fx["saved_reports"]
        for st in sr["steps"]:
            dep = st.get("id", st["dependency"])
            if "before" in st:
                W.change(st["before"])
            s = W.save(H.owner, st["report"], st["params"])
            before = W.status(H.owner, s["snapshot_id"])
            W.change(st["change"])
            after = W.status(H.owner, s["snapshot_id"])
            rp = W.replay(H.owner, s["snapshot_id"])
            act[f"{dep}.before"] = before["status"]
            act[f"{dep}.after"] = after["status"]
            act[f"{dep}.reason"] = want["steps"][dep]["reason"] if want["steps"][dep]["reason"] in after.get("reasons", []) else after.get("reasons")
            act[f"{dep}.replay_unchanged"] = rp["result"] == s["result"] and rp["result_sha256"] == s["result_sha256"] and rp["projection_digest_verified"] is True
            act[f"{dep}.recompute_matches"] = rp.get("recompute_matches")
            neg[f"{dep}: all reasons"] = after.get("reasons")
            for k in ("before", "after", "reason", "replay_unchanged", "recompute_matches"):
                e[f"{dep}.{k}"] = want["steps"][dep][k]
        for u in sr.get("unchanged", []):
            if "before" in u:
                W.change(u["before"])
            s = W.save(H.owner, u["report"], u["params"])
            before = W.status(H.owner, s["snapshot_id"])
            W.change(u["change"])
            after = W.status(H.owner, s["snapshot_id"])
            act[f"unchanged.{u['name']}.before"] = before["status"]; act[f"unchanged.{u['name']}.after"] = after["status"]
            e[f"unchanged.{u['name']}.before"] = want["unchanged"][u["name"]]["before"]
            e[f"unchanged.{u['name']}.after"] = want["unchanged"][u["name"]]["after"]
        # revocation first: the member's own saved report, made stale, with an archived copy, then the grant withdrawn
        rv, wr = sr["revocation"], want["revocation"]
        acc = W.acc_id[rv["member_account"]]
        W.member_sees([rv["member_account"]])
        s = W.save(H.member, rv["report"], rv["params"])
        W.change(rv["change"])
        st0 = W.status(H.member, s["snapshot_id"])
        art = {"artifact_ref": rv["artifact_ref"], "artifact_sha256": s["result_sha256"], "renderer_version": "r1.0",
               "source_revision": s["ledger_version"], "ownership_revision": s["ledger_version"], "warnings": []}
        H.worker.call("wrk_snapshot_artifact", s["snapshot_id"], art)
        a0 = H.q(H.member, "snapshot_artifact", snapshot_id=s["snapshot_id"])
        H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=acc, can_view=False, can_post=False)
        st1 = W.status(H.member, s["snapshot_id"])
        lst = [x for x in H.q(H.member, "snapshot_list")["snapshots"] if x["snapshot_id"] == s["snapshot_id"]]
        act["revocation.before_revocation"] = st0["status"]
        act["revocation.reason"] = wr["reason"] if wr["reason"] in st0.get("reasons", []) else st0.get("reasons")
        act["revocation.artifact_before"] = a0["artifact_ref"]
        act["revocation.status_after"] = st1["status"]
        act["revocation.status_keys_after"] = sorted(st1)
        act["revocation.replay_after"] = "ACCESS_REVOKED" if "ACCESS_REVOKED" in C1.expect_err(W.replay, "ACCESS_REVOKED", H.member, s["snapshot_id"]) else "?"
        act["revocation.artifact_after"] = "ACCESS_REVOKED" if "ACCESS_REVOKED" in C1.expect_err(
            H.q, "ACCESS_REVOKED", H.member, "snapshot_artifact", snapshot_id=s["snapshot_id"]) else "?"
        act["revocation.list_keys_after"] = sorted(lst[0]) if len(lst) == 1 else lst
        for k, v in wr.items():
            e[f"revocation.{k}"] = v
        neg["revoked: listed under its report code"] = [x for x in H.q(H.member, "snapshot_list", report_code=rv["report"])["snapshots"]
                                                       if x["snapshot_id"] == s["snapshot_id"]]
        neg["owner cannot open the member's saved report"] = C1.expect_err(W.status, "NOT_AVAILABLE", H.owner, s["snapshot_id"])
        neg["unknown report code"] = C1.expect_err(W.save, "REPORT_NOT_IMPLEMENTED", H.owner, "RP-19", {})
        if neg["revoked: listed under its report code"]:
            raise R.Mismatch(f"a revoked saved report is listed under its report code: {neg['revoked: listed under its report code']}")
        keys = sorted(e)
        R.compare(e, act, keys)
        return {"expected": e, "actual": {k: act.get(k) for k in keys}, "negative": neg, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        W.close()


@R.case("AT-BR-INT-5", "historical_replay", "S28_saved_reports.json")
def int5(server, fx, exp):
    """A member granted A and B saves RP-01; a backdated correction follows. The saved result re-displays unchanged and a
    recompute at its ledger version under its saved scope gives the original SHA-256; RP-01 now shows the corrected
    figures. Current grants wider than the saved ones (E granted later) still replay the saved scope exactly; current
    grants narrower (B withdrawn) refuse both the result and the recompute."""
    want = exp["int5"]
    ix = fx["int5"]
    W = World(server, fx)
    H = W.H
    act, e, neg = {}, {}, {}
    try:
        W.member_sees(ix["member_accounts"])

        def figures(r):
            nm = {W.H.acs[n]["account_currency_id"]: n for n in W.H.acs}
            bal = {nm[x["account_currency_id"]]: _m(x["amount"]) for x in r["rows"] if x.get("status") == "ok"}
            return {"balances": dict(sorted(bal.items())), "known_net": {c: _m(t["known_net"]) for c, t in sorted(r["totals"].items())}}

        s = W.save(H.member, ix["report"], ix["params"])
        act["before"] = figures(s["result"])
        W.change({"type": "correct", "target": ix["correction"]["target"], "amount": ix["correction"]["amount"]})
        st = W.status(H.member, s["snapshot_id"])
        rp = W.replay(H.member, s["snapshot_id"])
        act["replay_unchanged"] = rp["result"] == s["result"] and rp["result_sha256"] == s["result_sha256"] and rp["projection_digest_verified"] is True
        act["recompute_matches"] = rp["recompute_matches"]
        act["after"] = figures(H.q(H.member, "report", report_code=ix["report"], **ix["params"]))
        neg["status after the correction"] = st
        # current grants wider than the saved scope: still the saved scope, exactly
        H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=W.acc_id[ix["widen"]], can_view=True, can_post=False)
        rp2 = W.replay(H.member, s["snapshot_id"])
        act["after_widened"] = figures(H.q(H.member, "report", report_code=ix["report"], **ix["params"]))
        neg["wider grants: saved result unchanged and recompute matches"] = rp2["result"] == s["result"] and rp2["recompute_matches"] is True
        if not neg["wider grants: saved result unchanged and recompute matches"]:
            raise R.Mismatch(f"replay under wider current grants differs: {rp2.get('recomputed_sha256')} vs {s['result_sha256']}")
        # the saved version stays reproducible from the ledger itself (no stored figure involved)
        hist = H.q(H.member, "report", report_code=ix["report"], ledger_version=s["ledger_version"], **ix["params"])
        neg["direct query at the saved version, current scope"] = figures(hist)
        # current grants narrower: refused, result and recompute alike
        H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=W.acc_id[ix["member_accounts"][-1]], can_view=False, can_post=False)
        msg = C1.expect_err(W.replay, "ACCESS_REVOKED", H.member, s["snapshot_id"])
        act["revoked"] = "ACCESS_REVOKED" if "ACCESS_REVOKED" in msg else msg
        neg["revoked: status discloses nothing else"] = W.status(H.member, s["snapshot_id"])
        if sorted(neg["revoked: status discloses nothing else"]) != ["snapshot_id", "status"]:
            raise R.Mismatch(f"revoked status discloses more: {neg['revoked: status discloses nothing else']}")
        if st["status"] != "STALE" or "BACKDATED_CORRECTION" not in st.get("reasons", []):
            raise R.Mismatch(f"saved report not stale after the backdated correction: {st}")
        e = {k: want[k] for k in ("before", "after", "after_widened", "replay_unchanged", "recompute_matches", "revoked")}
        keys = sorted(e)
        R.compare({k: json.dumps(v, sort_keys=True) for k, v in e.items()}, {k: json.dumps(act.get(k), sort_keys=True) for k in keys}, keys)
        return {"expected": e, "actual": {k: act.get(k) for k in keys}, "negative": neg, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        W.close()


# ================================================================================================ AT-BR-S19 report catalog
class World19:
    """The S19 household: parties, institutions with their jurisdictions, accounts with owners and tax allocation, default
    categories in both languages, the fixture's events (each journal named), an investment with two prices, a reference
    FX quote, one final statement and one filed tax document."""

    def __init__(self, server, fx, H=None):
        import run_s4_core2 as C2
        self.fx = fx
        db = H.db if H else "bnx_br_" + __import__("uuid").uuid4().hex[:8]
        H = self.H = H or C2.active_household(server, db, C2.ALL_YES)      # a US institution: the International module
        H.br_db, H.acs, H.cats, H.items, H.item_cur, H.resolutions = db, {}, {}, {}, {}, {}
        for name, spec in sorted(fx["institutions"].items()):
            H.inst(name, jurisdiction=spec["jurisdiction"], kind=spec["kind"])
        for name, spec in sorted(fx["accounts"].items()):
            r = H.cmd(H.owner, "create_account", kind=spec["kind"], **H.inst(spec["institution"]), label=f"Synthetic {name}",
                      currencies=[spec["currency"]])
            H.acs[name] = dict(r["account_currencies"][0], kind=spec["kind"])
        self.names, self.party, self.items = {}, {}, {}
        with H.definer() as cx:
            self.acc_id = {n: str(cx.execute("select account_id from bnx.account_currency where id = %s",
                                             (a["account_currency_id"],)).fetchone()[0]) for n, a in H.acs.items()}
            for cur in sorted({a["currency"] for a in fx["accounts"].values()}):
                cx.execute("select bnx.install_default_categories(%s)", (cur,))
            for kind, name, cur, la in cx.execute(
                    "select l.kind, cv.name_en, l.currency, l.id::text from bnx.ledger_account l join lateral (select * from bnx.category_version c "
                    "where c.category_id = l.id order by c.valid_from_version desc limit 1) cv on true where l.kind in ('income','expense')").fetchall():
                H.cats[(kind, name, cur)] = la
            self.inst_id = {n: str(i) for n, i in cx.execute("select name_en, id from bnx.institution").fetchall()}
            cx.commit()
        for n, disp in sorted(fx["parties"].items()):
            self.party[n] = H.cmd(H.owner, "create_party", kind="person", display_name=disp)["party_id"]
        for n, spec in sorted(fx["accounts"].items()):
            ev = [{"party_id": self.party[p], "kind": "legal_owner", "event": "set", "share": sh, "effective_from": fx["ownership_from"]}
                  for p, sh in sorted(spec["owners"].items())]
            ev += [{"party_id": self.party[p], "kind": "tax_allocation", "event": "set", "share": sh, "effective_from": fx["ownership_from"]}
                   for p, sh in sorted(spec.get("tax_allocation", {}).items())]
            H.cmd(H.owner, "record_ownership", account_id=self.acc_id[n], evidence_kind="document", events=ev)
            if spec.get("tax_regime"):
                H.cmd(H.owner, "record_tax_regime", account_id=self.acc_id[n], regime=spec["tax_regime"], effective_from=fx["ownership_from"],
                      evidence_kind="document", evidence_ref={"doc": "synthetic-account-agreement"})
        for e in fx["events"]:
            self.apply(e)
        iv = fx["investments"]
        self.instrument = "00000000-0000-4000-8000-0000000000f1"
        lot = iv["lot"]
        H.cmd(H.owner, "record_investment_lot", account_currency_id=H.acs[lot["account"]]["account_currency_id"], instrument_id=self.instrument,
              units=lot["units"], cost=lot["cost"], acquired_on=lot["date"], source_journal_id=self.names[lot["journal"]],
              evidence_ref={"doc": "synthetic-trade-confirmation"})
        for p in iv["prices"]:
            H.cmd(H.owner, "record_valuation", instrument_id=self.instrument, valuation_date=p["date"], price=p["price"], currency="CAD",
                  source="Synthetic price feed")
        for q in fx["fx_quotes"]:
            assert q["quote"] == "CAD", q                                   # CR-10 decision B: reference rates come from the Bank
            H.bank_rate(q["base"], q["as_of"], q["rate"])
        self.statements = []
        for s in fx["statements"]:
            a = H.acs[s["account"]]
            p = H.cmd(H.owner, "draft_statement", account_currency_id=a["account_currency_id"], period_from=s["period_from"],
                      period_to=s["period_to"], opening_balance=s["opening"], closing_balance=s["closing"], sign_convention="asset_positive",
                      lines=[{"date": x["date"], "amount": x["amount"], "description": x["description"],
                              "matches_journal_id": self.names[x["matches"]]} for x in s["rows"]])
            if p["hold_reasons"]:
                raise R.Mismatch(f"S19 statement held: {p['hold_reasons']}")
            C4.approve(H, H.owner, p)
            if C4.run_plan(H, p["plan_id"])[-1] != "activated":
                raise R.Mismatch("S19 statement plan not activated")
            self.statements.append(p)
        self.documents = []
        for d in fx["tax_documents"]:
            self.documents.append(H.cmd(H.owner, "file_tax_document", doc_class=d["doc_class"], taxpayer_party_id=self.party[d["taxpayer"]],
                                        tax_year=d["tax_year"], issued_on=d["issued_on"], issuer_name=d["issuer_name"], amount=d["amount"],
                                        currency=d["currency"], evidence_ref=d["evidence_ref"]))
        self.series = {}
        self.recurring(fx["s19"]["recurring"], server)

    def recurring(self, rc, server):
        """RP-20's household state: series proposed in the app and confirmed (some with changed terms), one paused, one
        ended, and the worker tick at the fixture's instants."""
        import harness as h
        H, ids = self.H, {}
        w = h.Role(server, H.br_db, "bnx_worker")
        try:
            for st in rc["timeline"]:
                d = st["do"]
                if d == "propose":
                    sp = rc["series"][st["series"]]
                    r = H.cmd(H.owner, "propose_recurring_series", account_currency_id=self.ac(sp["account"])["account_currency_id"], payee=sp["payee"],
                              cadence=sp["cadence"], anchor_day=sp.get("anchor_day"), first_due=sp["first_due"], expected_amount=sp["expected_amount"],
                              source_journal_ids=[self.names[x] for x in sp["sources"]])
                    ids[st["series"]] = r["series_id"]
                    self.series[r["series_id"]] = st["series"]
                elif d == "confirm":
                    H.cmd(H.owner, "review_recurring_series", decisions=[dict(st.get("terms", {}).get(n, {}), series_id=ids[n], decision="confirm")
                                                                          for n in st["series"]])
                elif d in ("pause", "end"):
                    H.cmd(H.owner, "set_recurring_series_status", series_id=ids[st["series"]], status="paused" if d == "pause" else "ended")
                elif d == "tick":
                    w.call("wrk_recurring_tick", {"now": st["at"]})
                else:
                    raise R.Mismatch(f"S19 recurring step {d} has no mapping")
        finally:
            w.close()

    def ac(self, n):
        return self.H.acs[n]

    def cat(self, kind, name, cur):
        return W2.category(self.H, kind, name, cur)

    def apply(self, e):
        H, t, L = self.H, e["type"], W2.line
        d, amt, desc = e.get("date"), e.get("amount"), e.get("description", "Synthetic")
        if t == "opening":
            r = W2.apply(H, e)
        elif t == "income":
            a = self.ac(e["account"])
            r = W2.post(H, "income", d, [L(H, a["ledger_account_id"], a["currency"], amt), L(H, self.cat("income", e["category"], a["currency"]), a["currency"], -Decimal(amt))], desc)
        elif t == "interest_income":
            a = self.ac(e["account"])
            r = W2.post(H, "interest_income", d, [L(H, a["ledger_account_id"], a["currency"], amt), L(H, self.cat("income", e["category"], a["currency"]), a["currency"], -Decimal(amt))], desc)
        elif t == "card_purchase":
            c = self.ac(e["card"])
            r = W2.post(H, "card_spend", d, [L(H, self.cat("expense", e["category"], c["currency"]), c["currency"], amt), L(H, c["ledger_account_id"], c["currency"], -Decimal(amt))], desc)
        elif t == "card_refund":
            c = self.ac(e["card"])
            r = W2.post(H, "refund", d, [L(H, c["ledger_account_id"], c["currency"], amt), L(H, self.cat("expense", e["category"], c["currency"]), c["currency"], -Decimal(amt))], desc)
        elif t == "bank_purchase":
            a = self.ac(e["account"])
            r = W2.post(H, "consumption_expense", d, [L(H, a["ledger_account_id"], a["currency"], -Decimal(amt)), L(H, self.cat("expense", e["category"], a["currency"]), a["currency"], amt)], desc)
        elif t == "card_repayment":
            b, c = self.ac(e["from"]), self.ac(e["card"])
            r = W2.post(H, "card_repayment", d, [L(H, c["ledger_account_id"], c["currency"], amt), L(H, b["ledger_account_id"], b["currency"], -Decimal(amt))], desc)
        elif t in ("internal_transfer", "investment_subscription"):
            f, to = self.ac(e["from"]), self.ac(e["to"])
            r = W2.post(H, t, d, [L(H, to["ledger_account_id"], to["currency"], amt), L(H, f["ledger_account_id"], f["currency"], -Decimal(amt))], desc)
        elif t == "mortgage_payment":
            a, m = self.ac(e["account"]), self.ac(e["loan"])
            tot = Decimal(e["principal"]) + Decimal(e["interest"])
            r = W2.post(H, "loan_principal_repayment", d, [L(H, a["ledger_account_id"], a["currency"], -tot), L(H, m["ledger_account_id"], m["currency"], e["principal"]),
                                                           L(H, self.cat("expense", e["category"], a["currency"]), a["currency"], e["interest"])], desc)
        elif t == "unexplained_out":
            a = self.ac(e["account"])
            r = H.cmd(H.owner, "open_unresolved", account_currency_id=a["account_currency_id"], amount=f"{-Decimal(amt):.2f}", transaction_date=d, description=desc)
            self.items[e["item"]] = r["clearing_item_id"]
        elif t == "fx_conversion":
            f, to = self.ac(e["from"]), self.ac(e["to"])
            r = H.cmd(H.owner, "record_fx_conversion", from_account_currency_id=f["account_currency_id"], to_account_currency_id=to["account_currency_id"],
                      from_amount=e["from_amount"], to_amount=e["to_amount"], settlement_rate=e["settlement_rate"], transaction_date=d,
                      description=e.get("description", "Synthetic conversion"), source=e["source"], evidence_ref={"doc": "synthetic-conversion-advice"})
        else:
            raise R.Mismatch(f"S19 event {t} has no mapping")
        if e.get("name"):
            self.names[e["name"]] = r.get("journal_id") or r.get("opened_journal_id") or r.get("journal_ids", [None])[0]
        elif t == "opening" and r.get("journal_id"):
            self.names["open:" + e["account"]] = r["journal_id"]           # an opening of zero has no journal
        return r

    def member_sees(self, names):
        """The member's view grants: exactly the named accounts (every other account withdrawn)."""
        for n, acc in sorted(self.acc_id.items()):
            self.H.cmd(self.H.owner, "set_grant", member_id=self.H.member_id, account_id=acc, can_view=n in names, can_post=False)

    def report(self, cred, code, **q):
        """BR-MEM-1 (9110): a member reads the tax reports of their own person only. The expected values of the member's runs are those of
        a person whose accounts the member sees in part, so for this one question the member is that person (test seam; the
        refusal for another person is AT-BR-S42)."""
        tp = q.get("taxpayer_party_id")
        if cred is not self.H.member or tp is None:
            return self.H.q(cred, "report", report_code=code, **q)
        with self.H.definer() as cx:
            own = cx.execute("select id from bnx.party where member_id = %s and kind = 'person'", (self.H.member_id,)).fetchone()[0]
            cx.execute("update bnx.party set member_id = null where id = %s", (own,))
            cx.execute("update bnx.party set member_id = %s where id = %s", (self.H.member_id, tp))
            cx.commit()
            try:
                return self.H.q(cred, "report", report_code=code, **q)
            finally:
                cx.execute("update bnx.party set member_id = null where id = %s", (tp,))
                cx.execute("update bnx.party set member_id = %s where id = %s", (self.H.member_id, own))
                cx.commit()

    def drill(self, cred, sel, **q):
        return self.H.q(cred, "report_drill", drill=sel, **q)

    def close(self):
        self.H.close()


def _flt_q(W, flt):
    """A fixture filter as query keys: parties, institutions, accounts and categories by their fixture names."""
    q = {}
    for k, v in flt.items():
        if k in ("holder_party_id", "taxpayer_party_id"):
            q[k] = W.party[v]
        elif k == "institution_id":
            q[k] = W.inst_id[v]
        elif k == "account_ids":
            q[k] = [W.acc_id[n] for n in v]
        elif k == "category":
            name, cur = v
            q["category_id"] = W.H.cats.get(("expense", name, cur)) or W.H.cats[("income", name, cur)]
        else:
            q[k] = v
    return q


def _proj19(W, code, r):
    """The system's report in the oracle's terms: fixture names for accounts, journals, parties and items."""
    H = W.H
    ac = {a["account_currency_id"]: n for n, a in H.acs.items()}
    acc = {v: k for k, v in W.acc_id.items()}
    jn = {v: k for k, v in W.names.items()}
    pn = {v: k for k, v in W.party.items()}
    itn = {v: k for k, v in W.items.items()}
    rows = r["rows"]
    out = {"scope": sorted(ac[x] for x in r["scope_account_currency_ids"]), "flags": r["completeness"]["flags"]}
    per = lambda x: x.get("period") or "all"                                    # noqa: E731
    if code == "RP-01":
        out["rows"] = {ac[x["account_currency_id"]]: {"class": x["class"], "amount": x["amount"], "market_value": x["market_value"]} for x in rows}
        out["totals"] = {c: {k: t[k] for k in ("assets", "liabilities", "known_net", "unresolved_out", "unresolved_in", "provisional_net",
                                                "market_adjustment", "net_at_valuation")} for c, t in r["totals"].items()}
        if r.get("reporting"):
            out["reporting_known_net"] = r["reporting"]["known_net"]
    elif code == "RP-02":
        out["rows"] = {x["key"]: dict({k: x[k] for k in ("opening_net", "closing_net", "change", "market")}, **x["components"]) for x in rows}
    elif code == "RP-03":
        out["rows"] = {ac[x["account_currency_id"]]: {"balance": x["balance"], "owed": x["owed"], "statement": None if not x["statement"] else
                       {k: x["statement"][k] for k in ("closing_balance", "ledger_at_period_end", "difference")}} for x in rows}
    elif code == "RP-04":
        out["journals"] = [jn.get(x["key"], x["key"]) for x in rows]
        out["totals"] = r["totals"]
    elif code == "RP-05":
        out["rows"] = {x["key"]: {"income": x["income"], "expense": x["expense"]} for x in rows}
    elif code == "RP-06":
        out["rows"] = {f"{per(x)}|{x['currency']}|{x['category']}|{x['source']}|{','.join(sorted(pn[h] for h in x['holder_party_ids']))}": x["amount"]
                       for x in rows}
    elif code == "RP-07":
        out["categories"] = {f"{per(x)}|{x['currency']}|{x['category']}": {"own": x["own"], "total": x["total"]} for x in rows if x["row_kind"] == "category"}
        out["payees"] = {f"{per(x)}|{x['currency']}|{x['payee']}": x["total"] for x in rows if x["row_kind"] == "payee"}
    elif code == "RP-08":
        out["rows"] = {f"{per(x)}|{x['currency']}": {"opening": x["opening"], "closing": x["closing"], "operating_net": x["operating_net"],
                       "flows": {f["flow_class"]: {k: f[k] for k in ("inflow", "outflow", "net")} for f in rows
                                 if f["row_kind"] == "flow" and per(f) == per(x) and f["currency"] == x["currency"]}}
                       for x in rows if x["row_kind"] == "balance"}
    elif code == "RP-09":
        out["rows"] = {ac[x["account_currency_id"]]: {k: x[k] for k in ("owed", "charges", "payments", "refunds", "other")} for x in rows}
    elif code == "RP-10":
        out["rows"] = {ac[x["account_currency_id"]]: {k: x[k] for k in ("units", "cost", "market_value", "unrealized")} for x in rows}
    elif code == "RP-11":
        out["rows"] = {ac[x["account_currency_id"]]: {k: x[k] for k in ("contributions", "withdrawals", "unrealized_change")} for x in rows}
    elif code == "RP-12":
        out["rows"] = {ac[x["account_currency_id"]]: {"balance": x["balance"], "principal_repaid": x["principal_repaid"], "borrowed": x["borrowed"],
                       "interest_and_charges": {i["category"]: i["amount"] for i in x["interest_and_charges"]}, "terms_status": x["terms_status"]}
                       for x in rows}
    elif code == "RP-13":
        out["positions"] = {x["currency"]: {k: x[k] for k in ("known_net", "unresolved_out", "unresolved_in", "rate_quality", "value")}
                            for x in rows if x["row_kind"] == "position"}
        out["conversions"] = [jn[x["journal_id"]] for x in rows if x["row_kind"] == "conversion"]
    elif code == "RP-14":
        out["rows"] = {ac[x["account_currency_id"]]: {"gaps": [[g["from"], g["to"]] for g in x["gaps"]], "statements": len(x["statements"]),
                       "source_rows": x["source_rows"], "unmatched_source_rows": x["unmatched_source_rows"]} for x in rows}
    elif code == "RP-15":
        out["rows"] = {itn[x["clearing_item_id"]]: {"account": ac[x["account_currency_id"]], "direction": x["direction"],
                       "open_amount": x["open_amount"], "age_days": x["age_days"]} for x in rows}
    elif code == "RP-16":
        out["rows"] = {f"{ac[x['account_currency_id']]}|{x['tax_character']}": x["amount"] for x in rows if x["row_kind"] == "income"}
        out["slips"] = {acc[x["account_id"]]: x["status"] for x in rows if x["row_kind"] == "slip"}
    elif code == "RP-17":
        out["documents"] = sorted(f"{x['doc_class']}|{x['issuer_name']}|{x['amount']}" for x in rows if x["row_kind"] == "document")
        out["expected_missing"] = sorted(f"{x['basis']}|{x['issuer']}|{x['account']}" for x in rows if x["row_kind"] == "expected_missing")
        out["tagged_rows"] = sum(x["row_kind"] == "tagged_spending" for x in rows)                       # 9093, AT-BR-S39
        out["tagged_totals"] = r["totals"]["tagged_spending"]
    elif code == "RP-18":
        out["review"] = sorted(f"{x['kind']}|{itn.get(x['ref'], x['ref'])}" for x in rows if x["row_kind"] == "review")
        out["lineage"] = {ac[x["account_currency_id"]]: {k: x[k] for k in ("journals", "with_source", "without_source")}
                          for x in rows if x["row_kind"] == "lineage"}
    elif code == "RP-20":
        sn = W.series
        out["series"] = {sn[x["series_id"]]: {
            "status": x["status"], "payee": x["payee"], "account": ac[x["account_currency_id"]], "currency": x["currency"], "category": x["category"],
            "cadence": x["cadence"], "anchor_day": x["anchor_day"], "expected_amount": x["expected_amount"], "tolerance_pct": x["tolerance_pct"],
            "grace_days": x["grace_days"], "lead_days": x["lead_days"], "next_date": x["next_date"],
            "last_charge": None if x["last_charge"] is None else dict(x["last_charge"], charge=jn[x["last_charge"]["journal_id"]], journal_id=None),
            "flags": [[f["kind"], f["due_date"], f["amount"], None if f["journal_id"] is None else jn[f["journal_id"]], f["raised_on"]] for f in x["flags"]],
            "drill": [jn[j] for j in x["drill"]["journals"]]} for x in rows if x["row_kind"] == "series"}
        for v in out["series"].values():
            if v["last_charge"]:
                v["last_charge"].pop("journal_id")
        out["upcoming"] = {f"{sn[x['series_id']]}|{x['due_date']}": {"expected_amount": x["expected_amount"], "reminded_on": x["reminded_on"]}
                           for x in rows if x["row_kind"] == "upcoming"}
        out["totals"] = r["totals"]
    return out


def _js(x):
    return json.dumps(x, sort_keys=True, ensure_ascii=False)


@R.case("AT-BR-S19", "catalog", "S19_reports.json")
def s19(server, fx, exp):
    """RP-01 ... RP-18 and RP-20 through one query on the golden household: each report without a filter, with each of at least three
    filters that apply, for the member granted only A and C, and in zh-Hans; titles and category labels in both languages;
    completeness flags; drill-down to journals, source rows, statements and documents; RP-02 movement reconciles to the RP-01
    endpoints; a parameter that does not apply is named and ignored."""
    want = exp["s19"]
    W = World19(server, fx)
    H = W.H
    act, e, neg, bad = {}, {}, {}, []
    try:
        W.member_sees(fx["member_accounts"])
        snap = H.cmd(H.owner, "create_report_snapshot", report_code="RP-01", params={"as_of": fx["as_of"], "reporting_currency": "CAD"})
        res = {}
        for key, proj in sorted(want["runs"].items()):
            code, actor, lang, fn = key.split("|")
            prm = dict(fx["s19"]["reports"][code]["params"])
            if "taxpayer_party_id" in prm:
                prm["taxpayer_party_id"] = W.party[prm["taxpayer_party_id"]]
            q = dict(prm, lang=lang, **(_flt_q(W, fx["s19"]["filters"][fn]) if fn != "-" else {}))
            r = W.report(H.owner if actor == "owner" else H.member, code, **q)
            res[key] = r
            e[key] = _js(proj)
            act[key] = _js(_proj19(W, code, r))
            if r["filters_not_applicable"]:
                bad.append(f"{key}: filters_not_applicable {r['filters_not_applicable']}")
            want_title = want["titles"][code][0 if lang == "en" else 1]
            e[key + "|title"], act[key + "|title"] = want_title, r["title"]
        # RP-02 movement reconciles to the RP-01 endpoints (same filter, same grants): closing of the last period = RP-01 at the
        # end; each period opens where the one before closed
        for key, r in sorted(res.items()):
            code, actor, lang, fn = key.split("|")
            if code != "RP-02" or lang != "en":
                continue
            r1 = res.get(f"RP-01|{actor}|en|{fn}")
            if r1 is None:
                continue
            last = {}
            for x in sorted(r["rows"], key=lambda x: x["from"]):
                if x["currency"] in last and x["opening_net"] != last[x["currency"]]:
                    bad.append(f"{key}: {x['key']} opens at {x['opening_net']}, the period before closed at {last[x['currency']]}")
                if not x["reconciles"]:
                    bad.append(f"{key}: {x['key']} does not reconcile")
                last[x["currency"]] = x["closing_net"]
            e[key + "|rp01_endpoint"] = _js({c: t["known_net"] for c, t in r1["totals"].items()})
            act[key + "|rp01_endpoint"] = _js(last)
        # drill-down: the statement under RP-03's A, the source row and statement under J01, the journals under RP-05 January
        # income, Unresolved Funds under RP-15, the document under RP-17; the member never gets a journal outside the grants
        own = res["RP-03|owner|en|-"]
        a_row = next(x for x in own["rows"] if x["account_currency_id"] == W.ac("A")["account_currency_id"])
        dr = W.drill(H.owner, a_row["drill"], as_of=fx["as_of"])
        st = W.statements[0]
        act["drill.RP-03.A.statements"] = _js([[s["statement_id"], s["document_id"], s["closing_balance"]] for s in dr["statements"]])
        e["drill.RP-03.A.statements"] = _js([[a_row["statement"]["statement_id"], a_row["statement"]["document_id"], "6850.00"]])
        j01 = next(x for x in res["RP-04|owner|en|-"]["rows"] if x["key"] == W.names["J01"])
        act["drill.RP-04.J01.sources"] = _js([[s["statement_id"], s["document_id"], s["amount"]] for s in j01["sources"]])
        e["drill.RP-04.J01.sources"] = _js([[a_row["statement"]["statement_id"], a_row["statement"]["document_id"], "4000.00"]])
        jan = next(x for x in res["RP-05|owner|en|-"]["rows"] if x["key"] == "2026-01|CAD")
        dj = W.drill(H.owner, jan["drills"]["income"], date_to="2026-03-31")
        jn = {v: k for k, v in W.names.items()}
        act["drill.RP-05.2026-01.income"] = _js({"journals": [jn[x["journal_id"]] for x in dj["journals"]], "sum": dj["sum_by_currency"]})
        e["drill.RP-05.2026-01.income"] = _js({"journals": ["J01"], "sum": {"CAD": "4000.00"}})
        u1 = res["RP-15|owner|en|-"]["rows"][0]
        du = W.drill(H.owner, u1["drill"], as_of=fx["as_of"])
        act["drill.RP-15.U1"] = _js([jn.get(x["journal_id"], "?") for x in du["journals"]])
        e["drill.RP-15.U1"] = _js(["J13"])
        doc = next(x for x in res["RP-17|owner|en|-"]["rows"] if x["row_kind"] == "document")
        dd = W.drill(H.owner, doc["drill"], date_to="2026-12-31")
        act["drill.RP-17.document"] = _js([[x["doc_class"], x["amount"], x["evidence_ref"]] for x in dd["documents"]])
        e["drill.RP-17.document"] = _js([["DONATION_RECEIPT", "250.00", {"doc": "synthetic-donation-receipt"}]])
        dm = W.drill(H.member, {"journals": [W.names["J18"], W.names["J01"]]}, date_to="2026-03-31")
        act["drill.member.outside_grants"] = _js([jn[x["journal_id"]] for x in dm["journals"]])
        e["drill.member.outside_grants"] = _js(["J01"])
        neg["member drill of B's purchase and A's salary"] = [jn[x["journal_id"]] for x in dm["journals"]]
        # RP-18 lists the saved report, current
        own18 = res["RP-18|owner|en|-"]
        act["RP-18.saved_report"] = _js([[x["snapshot_id"], x["status"]] for x in own18["rows"] if x["row_kind"] == "snapshot"])
        e["RP-18.saved_report"] = _js([[snap["snapshot_id"], "CURRENT"]])
        # a parameter the report does not use is named and ignored; a malformed one is refused
        x = W.report(H.owner, "RP-01", as_of=fx["as_of"], category_id=H.cats[("expense", "Groceries", "CAD")], compare="month")
        neg["RP-01 with category_id and compare"] = x["filters_not_applicable"]
        if x["filters_not_applicable"] != ["category_id", "compare"] or _proj19(W, "RP-01", x)["totals"] != _proj19(W, "RP-01", res["RP-01|owner|en|-"])["totals"]:
            bad.append(f"RP-01 with parameters that do not apply: {x['filters_not_applicable']}")
        neg["unknown report"] = C1.expect_err(W.report, "VALIDATION_FAILED", H.owner, "RP-19", as_of=fx["as_of"])
        neg["malformed currency filter"] = C1.expect_err(W.report, "VALIDATION_FAILED", H.owner, "RP-03", as_of=fx["as_of"], currency="usd")
        keys = sorted(e)
        diffs = [k for k in keys if e[k] != act.get(k)]
        if bad or diffs:
            raise R.Mismatch("; ".join(bad + [f"{k}: expected {e[k]} actual {act.get(k)}" for k in diffs[:12]])
                             + (f" (+{len(diffs) - 12} more)" if len(diffs) > 12 else ""))
        return {"expected": {"runs": len([k for k in keys if k.count("|") == 3]), "checks": len(keys)},
                "actual": {"runs": len(res), "checks": len(keys), "mismatches": 0}, "negative": neg, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        W.close()


def _literals_via_reports(H, fx, exp, versions):
    """Each BR worked value the fixture pins ("literal"), read back through the report catalog at the ledger version of its
    step: balances from RP-03, positions from RP-01, income and spending from RP-05, open items from RP-15, movements from
    RP-04 (every journal but openings). Expected values are the oracle's (already asserted equal to the literals)."""
    d = fx.get("as_of", "2026-12-31")
    nm = {a["account_currency_id"]: n for n, a in H.acs.items()}
    item = {v: k for k, v in H.items.items()} if getattr(H, "items", None) else {}
    rep = lambda code, v, **q: H.q(H.owner, "report", report_code=code, **(dict(q, ledger_version=v) if v else q))   # noqa: E731
    act, e, cache = {}, {}, {}
    for key in sorted(fx["literal"]):
        step, rest = (key.split(".", 2)[1], key.split(".", 2)[2]) if key.startswith("steps.") else ("final", key.split(".", 1)[1])
        v = versions[step]
        part = rest.split(".")
        if part[0] == "balances":
            r = cache.setdefault(("RP-03", step), rep("RP-03", v, as_of=d))
            x = next(x for x in r["rows"] if nm[x["account_currency_id"]] == part[1])
            got = x["owed"] if x["owed"] is not None else x["balance"]
        elif part[0] == "by_currency" and part[2] in ("consumption", "total_expense", "income"):
            r = cache.setdefault(("RP-05", step), rep("RP-05", v, date_from=d[:4] + "-01-01", date_to=d))
            got = r["totals"].get(part[1], {}).get("expense" if part[2] != "income" else "income", "0.00")
        elif part[0] == "by_currency":
            r = cache.setdefault(("RP-01", step), rep("RP-01", v, as_of=d))
            got = r["totals"][part[1]][part[2]]
        elif part[0] == "items":
            r = cache.setdefault(("RP-15", step, part[1]), rep("RP-15", v, as_of=part[1]))
            got = next((x[part[3]] for x in r["rows"] if item.get(x["clearing_item_id"]) == part[2]), None)
        elif part[0] == "movement_count":
            r = cache.setdefault(("RP-04", step), rep("RP-04", v, date_from=f"{int(d[:4]) - 9}-01-01", date_to=d))
            got = len([x for x in r["rows"] if x["economic_type"] != "opening_balance"])
        else:
            raise R.Mismatch(f"literal {key} has no report mapping")
        act[key], e[key] = str(got), str(br_oracle_get(exp, key))
    return e, act


def br_oracle_get(exp, path):
    for p in path.split("."):
        exp = exp[p]
    return exp


@R.case("AT-BR-S19", "s01_literals", "S01_worked.json")
def s19_s01(server, fx, exp):
    """BR §8 S01 worked values read through the report catalog (RP-03, RP-01, RP-05, RP-04)."""
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        e, act = _literals_via_reports(H, fx, exp, {"final": None})
        keys = sorted(e)
        R.compare(e, act, keys)
        return {"expected": e, "actual": act, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S19", "s04_literals", "S04_worked.json")
def s19_s04(server, fx, exp):
    """BR §8.2 S04 worked values read through the report catalog at the ledger version of each step (RP-01, RP-03, RP-05,
    RP-15): the reports reproduce every intermediate position, not only the last one."""
    import br_cases_wp3 as W3
    H = W2.world(server, fx)
    H.items, H.resolutions, H.item_cur = {}, {}, {}
    try:
        versions = {}
        for e in fx["events"]:
            if e["type"].startswith(("unexplained", "transit_o", "transit_i")):
                H.item_cur[e["item"]] = fx["accounts"][e["account"]]["currency"]
            W3.apply(H, e)
            if "checkpoint" in e:
                versions[e["checkpoint"]] = H.q(H.owner, "report", report_code="RP-15", as_of=fx["as_of"])["ledger_version"]
        versions["final"] = None
        e, act = _literals_via_reports(H, fx, exp, versions)
        keys = sorted(e)
        R.compare(e, act, keys)
        return {"expected": e, "actual": dict(act, versions=versions), "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


# ------------------------------------------------------------------------------------------------ AT-BR-S17 handoff and R34
_FENCE = r"```json[ \t]*\r?\n(.*?)\r?\n[ \t]*```"


def _hx_block(peer, mt, mid, tid, amount, cur, date, schema="bnx-project-handoff/1.0", extra=None):
    """A message the synthetic peer project writes in the documented handoff format."""
    b = {"schema": schema, "message_type": mt, "message_id": mid, "transfer_id": tid,
         "sender_project": dict(peer), "recipient_project": {"label": "Balnexa", "system_code": "BNX"},
         "dates": {"initiated": date, "occurred": date}, "source": {"amount": amount, "currency": cur},
         "destination": {"amount": amount, "currency": cur}, "fee": {"amount": "0.00", "currency": cur, "provenance": "EVIDENCED"},
         "fx": {"rate": None, "provenance": "NOT_APPLICABLE"}, "status": "PROPOSED", "evidence_refs": [], "note": "synthetic leg"}
    b.update(extra or {})
    return b


def _hx_paste(hx, blk, junk=False):
    """What a member pastes: free text (instructions included when junk) around the one fenced JSON block."""
    return (hx["junk"] + "\n" if junk else "") + "```json\n" + json.dumps(blk, indent=2) + "\n```\n" + (hx["junk"] if junk else "Thanks.")


@R.case("AT-BR-S17", "round_trip_replay_r34", "S17_handoff.json")
def s17(server, fx, exp):
    """A leg prepared here is read by the peer from the fenced block only and acknowledged back (MATCHED); a leg the peer
    proposes becomes one local draft, even inside text that tells the reader to approve, pay or merge; the same paste
    again returns the same draft; another payload under that message id, or schema 2.0, makes nothing; nothing posts until
    a member approves in the app. R34 shows each transfer with its local journal or draft to the Owner, to a member with a
    grant on A only, and to an AI connection consented to A only, each seeing only its authorized references."""
    import re
    want = exp["handoff"]
    hx = fx["handoff"]
    W = World(server, fx)
    H = W.H
    act, neg = {"imports": {}, "views": {}}, {}

    def one(q, *p):
        with H.definer() as cx:
            return cx.execute(q, p).fetchone()[0]

    try:
        peer = hx["peer"]
        steps = {s["name"]: s for s in hx["steps"] if "name" in s}
        out, plans, name_of = {}, {}, {}
        cnt = lambda: (one("select count(*) from bnx.journal_entry"), one("select count(*) from bnx.posting_plan where kind = 'handoff'"),   # noqa: E731
                       one("select count(*) from bnx.account_ownership_event"))
        j0, p0, o0 = cnt()
        jbefore = None
        for s in hx["steps"]:
            d = s["do"]
            if d == "prepare":
                pr = H.cmd(H.owner, "handoff_prepare", journal_id=W.names[s["journal"]], recipient=peer, note=s["note"])
                blocks = [json.loads(b) for b in re.findall(_FENCE, pr["text"], re.S)]      # the peer reads the fenced block only
                out[s["name"]] = (pr, blocks)
                name_of[("outbound", pr["transfer_id"])] = s["name"]
                act["imports"][s["name"]] = {"source_amount": blocks[0]["source"]["amount"], "blocks": len(blocks)}
            elif d == "mark_sent":
                H.cmd(H.owner, "handoff_mark_sent", message_id=out[s["of"]][0]["message_id"])
            elif d == "peer_ack":
                pb = out[s["of"]][1][0]
                r = H.cmd(H.owner, "handoff_import", text=_hx_paste(hx, _hx_block(peer, "ACKNOWLEDGMENT", s["message_id"], pb["transfer_id"],
                                                                                  s["amount"], pb["source"]["currency"], pb["dates"]["occurred"])))
                act["imports"][s["name"]] = {"status": r["status"], "matched": r.get("matched") == out[s["of"]][0]["message_id"]}
            elif d == "import":
                b = dict(steps[s["same_as"]], **{k: v for k, v in s.items() if k not in ("name", "same_as", "do")}) if "same_as" in s else s
                acc = b.get("account")
                blk = _hx_block(peer, b.get("message_type", "PROPOSAL"), b["message_id"], b["transfer_id"], b["amount"],
                                b.get("currency") or W.ac(acc)["currency"], b["date"], schema=b.get("schema", "bnx-project-handoff/1.0"),
                                extra=b.get("extra_keys"))
                kw = {"account_currency_id": W.ac(acc)["account_currency_id"]} if acc else {}
                before = cnt()[1]
                try:
                    r = H.cmd(H.owner, "handoff_import", text=_hx_paste(hx, blk, junk=b.get("junk", False)), **kw)
                except psycopg.Error as e:
                    act["imports"][s["name"]] = {"error": e.diag.message_primary or str(e), "new_draft": cnt()[1] > before}
                    continue
                rec = {"status": r["status"], "new_draft": cnt()[1] > before}
                if r.get("duplicate"):
                    first = next(n for n, x in plans.items() if x and x["plan_id"] == r.get("plan_id"))
                    rec.update(duplicate=True, same_draft_as=first)
                if r.get("reason"):
                    rec["reason"] = r["reason"]
                act["imports"][s["name"]] = rec
                if "same_as" not in s:
                    plans[s["name"]] = r if r.get("plan_id") else None
                    name_of[("inbound", b["transfer_id"])] = s["name"]
            elif d == "approve":
                jbefore = cnt()[0]
                C4.approve(H, H.owner, plans[s["of"]])
                st = C4.run_plan(H, plans[s["of"]]["plan_id"])
                neg[f"{s['of']} plan after approval"] = st
        j1, p1, o1 = cnt()
        act["drafts_created"] = p1 - p0
        act["journals_from_imports"] = (jbefore if jbefore is not None else j1) - j0
        act["journals_after_approval"] = j1 - (jbefore if jbefore is not None else j1)
        act["outbound_messages"] = one("select count(*) from bnx_intake.project_handoff_message where direction = 'outbound'")
        act["ownership_events_added"] = o1 - o0
        # the readers of R34
        W.member_sees(hx["member_accounts"])
        con = C4.bearer(H, ["handoff.read"], acs=[W.ac(n)["account_currency_id"] for n in hx["connection_accounts"]])
        who = {"owner": H.owner, "member": H.member, "connection": con}
        acname = {a["account_currency_id"]: n for n, a in H.acs.items()}
        for vn, v in sorted(hx["views"].items()):
            q = {k: v[k] for k in ("peer_project", "date_from", "date_to") if k in v}
            r = H.q(who[v["actor"]], "r34_correlation", **q)
            got = {}
            for x in r["rows"]:
                n = name_of.get((x["direction"], x["transfer_id"]), x["key"])
                got[n] = {"direction": x["direction"], "account": acname.get(x["account_currency_id"]), "amount": _m(x["amount"]),
                          "currency": x["currency"], "occurred": x["occurred"], "status": x["status"], "local": x["local"]["state"],
                          "messages": [[m["direction"], m["message_type"]] for m in x["messages"]]}
            act["views"][vn] = got
            if r.get("ledger_version") is None or r.get("report_code") != "R34":
                raise R.Mismatch(f"R34 envelope {vn}: {r.get('report_code')} {r.get('ledger_version')}")
        # the view is an identifiable catalog entry with its own definition (V4-14), not a primary RP report
        with H.definer() as cx:
            neg["R34 definition"] = cx.execute("select report_id || '/' || version || ' ' || query_function || ' ' || crosswalk::text "
                                               "from bnx.report_definition where report_id = 'R34'").fetchall()
            neg["R34 catalog name"] = cx.execute("select (obj_description('bnx.q_r34_correlation(jsonb,jsonb)'::regprocedure, 'pg_proc')::jsonb)->>'name'"
                                                 ).fetchone()[0]
        if neg["R34 definition"] != [("R34/1 bnx.q_r34_correlation {R34}",)] or neg["R34 catalog name"] != "handoff.correlation":
            raise R.Mismatch(f"R34 is not an identifiable view: {neg['R34 definition']} {neg['R34 catalog name']}")
        neg["R34 is not a primary report of the catalog"] = C1.expect_err(H.q, "VALIDATION_FAILED", H.owner, "report", report_code="R34")
        keys = sorted(want)
        R.compare({k: json.dumps(want[k], sort_keys=True) for k in keys}, {k: json.dumps(act.get(k), sort_keys=True) for k in keys}, keys)
        return {"expected": want, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        W.close()


# ------------------------------------------------------------------------------------------------ AT-BR-S37
@R.case("AT-BR-S37", "series_reminders_rp20", "S37_recurring.json")
def s37(server, fx, exp):
    """BR V2.1 CR-07 (D5): twelve month-end charges of CAD 15.99 and one annual renewal of CAD 120.00 in the posted history.
    An AI connection finds exactly one candidate and proposes two series (a third proposal returns the first); nothing is
    active before the Owner confirms both in one batch in the app. A worker tick on a simulated clock then runs on Toronto
    calendar days across both DST changes: Jan 31 -> Feb 28 -> Mar 31, reminders from seven days before each due date,
    once; a CAD 17.99 charge flagged once as beyond the tolerance and a missed month once; an ended series raises nothing
    more; an annual due date on the day of the November DST change is reminded once. Expected occurrences never make a
    journal; each actual charge posts once by its own event type and is matched to its series. RP-20 and the Home Upcoming
    list equal the oracle at every check, for the Owner and for a member granted the bank account only."""
    import harness as h
    from datetime import datetime
    from zoneinfo import ZoneInfo
    want = exp["recurring"]
    rc = fx["recurring"]
    tz = ZoneInfo(rc["timezone"])
    H = W2.world(server, fx)
    names, sname = {}, {}
    act = {"proposals": {}, "ticks": [], "checks": {}, "postings": {}}
    neg = {}
    worker = h.Role(server, H.br_db, "bnx_worker")

    def one(q, *p):
        with H.definer() as cx:
            return cx.execute(q, p).fetchone()[0]

    def apply(e):
        t, amt = e["type"], e.get("amount")
        if t == "opening":
            r = W2.apply(H, e)
        elif t in ("card_purchase", "bank_purchase"):
            a = H.acs[e["card"] if t == "card_purchase" else e["account"]]
            cat = W2.category(H, "expense", e["category"], a["currency"])
            r = W2.post(H, "card_spend" if t == "card_purchase" else "consumption_expense", e["date"],
                        [W2.line(H, cat, a["currency"], amt), W2.line(H, a["ledger_account_id"], a["currency"], -Decimal(amt))], e["description"])
        else:
            raise R.Mismatch(f"S37 event {t} has no mapping")
        if e.get("name"):
            names[e["name"]] = r["journal_id"]
        return r

    try:
        for e in fx["events"]:
            apply(e)
        acname = {a["account_currency_id"]: n for n, a in H.acs.items()}
        jname = lambda j: next((n for n, x in names.items() if x == j), j)                           # noqa: E731
        with H.definer() as cx:
            acc_id = {n: str(cx.execute("select account_id from bnx.account_currency where id = %s", (a["account_currency_id"],)).fetchone()[0])
                      for n, a in H.acs.items()}
        for n, acc in sorted(acc_id.items()):                     # the member sees the bank account only
            H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=acc, can_view=n in rc["member_accounts"], can_post=False)
        ai = C4.bearer(H, ["finance.read", "finance.draft"], acs=[a["account_currency_id"] for a in H.acs.values()])
        j0 = one("select count(*) from bnx.journal_entry")
        posts = 0
        now_ld = None
        cands = {}

        def rp20(cred, as_of):
            r = H.q(cred, "report", report_code="RP-20", as_of=as_of, lang="en")
            rows, up = {}, {}
            for x in r["rows"]:
                n = sname[x["series_id"]]
                if x["row_kind"] == "series":
                    lc = x["last_charge"]
                    rows[n] = {"status": x["status"], "payee": x["payee"], "account": acname[x["account_currency_id"]], "currency": x["currency"],
                               "category": x["category"], "cadence": x["cadence"], "anchor_day": x["anchor_day"],
                               "expected_amount": _m(x["expected_amount"]), "tolerance_pct": x["tolerance_pct"], "grace_days": x["grace_days"],
                               "lead_days": x["lead_days"], "next_date": x["next_date"],
                               "last_charge": None if lc is None else {"charge": jname(lc["journal_id"]), "date": lc["date"], "amount": _m(lc["amount"]),
                                                                       "due_date": lc["due_date"], "within_tolerance": lc["within_tolerance"]},
                               "flags": [[f["kind"], f["due_date"], _m(f["amount"]), None if f["journal_id"] is None else jname(f["journal_id"]),
                                          f["raised_on"]] for f in x["flags"]],
                               "drill": [jname(j) for j in x["drill"]["journals"]]}
                else:
                    up[f"{n}|{x['due_date']}"] = {"category": x["category"], "currency": x["currency"], "expected_amount": _m(x["expected_amount"]),
                                                  "reminded_on": x["reminded_on"]}
            tot = {c: dict(t, upcoming_expected=_m(t["upcoming_expected"])) for c, t in r["totals"].items()}
            if r["report_code"] != "RP-20" or r["params"].get("as_of") != as_of:
                raise R.Mismatch(f"RP-20 envelope {r['report_code']} {r['params']}")
            return {"as_of": as_of, "rows": rows, "upcoming": up, "totals": tot}

        def home(cred):
            r = H.q(cred, "upcoming", lang="en")
            items = {f"{sname[x['series_id']]}|{x['due_date']}": {"category": x["category"], "currency": x["currency"],
                                                                 "expected_amount": _m(x["expected_amount"]), "reminded_on": x["reminded_on"]}
                     for x in r["items"]}
            return {"items": items, "totals": {c: {"count": t["count"], "expected": _m(t["expected"])} for c, t in r["totals"].items()}}

        for st in rc["timeline"]:
            if st.get("at"):
                now_ld = datetime.fromisoformat(st["at"].replace("Z", "+00:00")).astimezone(tz).date().isoformat()
            d = st["do"]
            if d == "candidates":
                r = H.q(ai, "recurring_candidates", **rc["candidate_window"])
                act["candidates"] = [{"account": acname[c["account_currency_id"]], "payee_key": c["payee_key"], "cadence": c["cadence"],
                                      "anchor_day": c["anchor_day"], "charges": c["charges"], "first_charge": c["first_charge"],
                                      "last_charge": c["last_charge"], "next_due": c["next_due"], "expected_amount": _m(c["expected_amount"]),
                                      "sources": [jname(j) for j in c["source_journal_ids"]]} for c in r["candidates"]]
                cands = {c["payee"]: c for c in r["candidates"]}
                # a source that is not a charge to the payee is refused
                c = cands.get("Synthetic StreamCo")
                if c:
                    neg["propose with another payee's charge"] = C1.expect_err(
                        H.cmd, "VALIDATION_FAILED", ai, "propose_recurring_series", account_currency_id=c["account_currency_id"],
                        payee=c["payee"], cadence=c["cadence"], first_due=c["next_due"], expected_amount=c["expected_amount"],
                        source_journal_ids=[names["GR1"]])
            elif d == "propose":
                k = st["series"] + ("#" + st["expect"] if st.get("expect") else "")
                if st.get("from_candidate"):
                    c = cands[st["from_candidate"]]
                    r = H.cmd(ai, "propose_recurring_series", account_currency_id=c["account_currency_id"], payee=c["payee"], cadence=c["cadence"],
                              anchor_day=c["anchor_day"], first_due=c["next_due"], expected_amount=c["expected_amount"],
                              source_journal_ids=c["source_journal_ids"])
                else:
                    sp = rc["series"][st["series"]]
                    r = H.cmd(ai, "propose_recurring_series", account_currency_id=H.acs[sp["account"]]["account_currency_id"], payee=sp["payee"],
                              cadence=sp["cadence"], anchor_day=sp.get("anchor_day"), first_due=sp["first_due"], expected_amount=sp["expected_amount"],
                              source_journal_ids=[names[x] for x in sp["sources"]])
                rec = {"status": r["status"], "duplicate": r["duplicate"]}
                if r["duplicate"]:
                    rec["same_series_as"] = sname[r["series_id"]]
                else:
                    sname[r["series_id"]] = st["series"]
                act["proposals"][k] = rec
            elif d == "confirm":
                ids = {n: i for i, n in sname.items()}
                dec = [{"series_id": ids[n], "decision": "confirm"} for n in st["series"]]
                neg["member cannot confirm"] = C1.expect_err(H.cmd, "FORBIDDEN_ROLE", H.member, "review_recurring_series", decisions=dec)
                neg["AI connection cannot confirm"] = C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", ai, "review_recurring_series", decisions=dec)
                r = H.cmd(H.owner, "review_recurring_series", decisions=dec)
                neg["confirmed in one batch"] = sorted(x["status"] for x in r["results"])
                neg["confirm again"] = C1.expect_err(H.cmd, "PROPOSAL_NOT_OPEN", H.owner, "review_recurring_series", decisions=dec[:1])
            elif d == "end":
                sid = next(i for i, n in sname.items() if n == st["series"])
                H.cmd(H.owner, "set_recurring_series_status", series_id=sid, status="ended")
                neg["ended is final"] = C1.expect_err(H.cmd, "SERIES_STATE", H.owner, "set_recurring_series_status", series_id=sid, status="active")
            elif d == "post":
                apply(st["event"])
                posts += 1
            elif d == "tick":
                jb = one("select count(*) from bnx.journal_entry")
                r = worker.call("wrk_recurring_tick", {"now": st["at"]})
                act["ticks"].append({"local_date": r["local_date"], "matched": r["matched"], "flagged": r["flagged"],
                                     "reminders_opened": r["reminders_opened"], "reminders_closed": r["reminders_closed"],
                                     "journals_added": one("select count(*) from bnx.journal_entry") - jb})
            elif d == "check":
                with H.definer() as cx:
                    nts = dict(cx.execute("select minimal_metadata->>'kind', count(*)::int from bnx_intake.notification "
                                          "where minimal_metadata->>'kind' like 'RECURRING%%' group by 1 order by 1").fetchall())
                act["checks"][st["name"]] = {
                    "series": {sname[x["series_id"]]: x["status"] for x in H.q(H.owner, "recurring_series")["series"]},
                    "owner": {"rp20": rp20(H.owner, now_ld), "home": home(H.owner)},
                    "member": {"rp20": rp20(H.member, now_ld), "home": home(H.member)},
                    "notifications": nts}
            else:
                raise R.Mismatch(f"S37 step {d} has no mapping")
        act["journals_from_expected_occurrences"] = one("select count(*) from bnx.journal_entry") - j0 - posts
        for st in rc["timeline"]:
            if st["do"] == "post":
                e = st["event"]
                j = names[e["name"]]
                with H.definer() as cx:
                    et = cx.execute("select economic_type::text from bnx.journal_entry where id = %s", (j,)).fetchone()[0]
                    nj = cx.execute("select count(*)::int from bnx.journal_entry where description = %s and transaction_date = %s",
                                    (e["description"], e["date"])).fetchone()[0]
                    hit = [[sname[str(s)], str(dd)] for s, dd in cx.execute("select series_id, due_date from bnx.recurring_match "
                                                                            "where journal_id = %s order by 1, 2", (j,)).fetchall()]
                act["postings"][e["name"]] = {"economic_type": et, "journals": nj, "matched": hit}
        # the worker's clock override accepts only `now`; the app role cannot run the tick
        neg["tick refuses other keys"] = C1.expect_err(worker.call, "VALIDATION_FAILED", "wrk_recurring_tick", {"now": "2026-11-03T12:00:00Z", "x": 1})
        try:
            H.q(H.owner, "recurring_candidates", date_from="2026-01-01", date_to="2025-01-01")
            neg["reversed window"] = "accepted"
        except psycopg.Error as e:
            neg["reversed window"] = e.diag.message_primary
        keys = sorted(want)
        R.compare({k: json.dumps(want[k], sort_keys=True) for k in keys}, {k: json.dumps(act.get(k), sort_keys=True) for k in keys}, keys)
        return {"expected": want, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        worker.close()
        H.close()
