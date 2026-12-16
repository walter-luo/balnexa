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
            return H.cmd(H.owner, "record_fx_quote", base=c["base"], quote=c["quote"], as_of=c["as_of"], rate=c["rate"], quality="REFERENCE",
                         source="Synthetic reference rate")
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
            dep = st["dependency"]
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
            bal = {nm[x["account_currency_id"]]: _m(x["presented_amount"]) for x in r["lines"] if x.get("status") == "ok"}
            return {"balances": dict(sorted(bal.items())), "known_net": {c: _m(t["known_net"]) for c, t in sorted(r["totals_by_currency"].items())}}

        s = W.save(H.member, ix["report"], ix["params"])
        act["before"] = figures(s["result"])
        W.change({"type": "correct", "target": ix["correction"]["target"], "amount": ix["correction"]["amount"]})
        st = W.status(H.member, s["snapshot_id"])
        rp = W.replay(H.member, s["snapshot_id"])
        act["replay_unchanged"] = rp["result"] == s["result"] and rp["result_sha256"] == s["result_sha256"] and rp["projection_digest_verified"] is True
        act["recompute_matches"] = rp["recompute_matches"]
        act["after"] = figures(H.q(H.member, "rp01_net_worth", **ix["params"]))
        neg["status after the correction"] = st
        # current grants wider than the saved scope: still the saved scope, exactly
        H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=W.acc_id[ix["widen"]], can_view=True, can_post=False)
        rp2 = W.replay(H.member, s["snapshot_id"])
        act["after_widened"] = figures(H.q(H.member, "rp01_net_worth", **ix["params"]))
        neg["wider grants: saved result unchanged and recompute matches"] = rp2["result"] == s["result"] and rp2["recompute_matches"] is True
        if not neg["wider grants: saved result unchanged and recompute matches"]:
            raise R.Mismatch(f"replay under wider current grants differs: {rp2.get('recomputed_sha256')} vs {s['result_sha256']}")
        # the saved version stays reproducible from the ledger itself (no stored figure involved)
        hist = H.q(H.member, "rp01_net_worth", ledger_version=s["ledger_version"], **ix["params"])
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
