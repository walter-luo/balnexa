# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-FAM, third part: AT-BR-S41 (BR-MEM-7, BR-MEM-8). The individual view against the independent oracle, the AI link per person
and the setting "one AI for the instance". Invented people and amounts only."""
import json, os

import br_oracle as O
import run_br_acceptance as R
import run_s4_core3 as C3
import run_s4_core4 as C4
from br_cases_fam import ALL_SCOPES, Fam
from br_cases_wp12b import refused

FX = os.path.join(R.FIXTURES, "S41_person_view.json")


class World41(Fam):
    """the household of the fixture: its accounts, holders, opening balances and entries"""

    def __init__(self, server, fx):
        super().__init__(server)
        H, self.fx = self.H, fx
        for n in ("one", "two", "joint", "owner"):                 # the accounts of S-40 stand at zero: left out of what is compared
            H.cmd(H.owner, "set_opening", account_currency_id=self.acid(n), anchor_date=fx["opened"], amount="0.00")
        for n, spec in fx["accounts"].items():
            self.account("s41_" + n, None, cur=spec["currency"], kind=spec["kind"])
            H.cmd(H.owner, "set_opening", account_currency_id=self.acid("s41_" + n), anchor_date=fx["opened"], amount=spec["opening"])
            for h in spec.get("holders", []):
                H.cmd(H.owner, "record_ownership", account_id=self.acc["s41_" + n], evidence_kind="document", events=[
                    {"party_id": self.party[p], "kind": h["kind"], "event": "set", "share": s, "effective_from": h["from"]} for p, s in h["shares"].items()])
        for day, rate in fx["usd_cad"].items():
            H.bank_rate("USD", day, rate)
        for t in fx["transfers"]:
            cur = fx["accounts"][t["from"]]["currency"]
            H.cmd(H.owner, "post_transaction", economic_type="internal_transfer", transaction_date=t["date"], description=t["text"], lines=[
                {"ledger_account_id": self.ac["s41_" + t["from"]]["ledger_account_id"], "currency": cur, "amount": f"-{t['amount']}"},
                {"ledger_account_id": self.ac["s41_" + t["to"]]["ledger_account_id"], "currency": cur, "amount": t["amount"]}])
        self.name = {self.acid("s41_" + n): n for n in fx["accounts"]}
        self.empty = {self.acid(n) for n in ("one", "two", "joint", "owner")}

    def view(self, who, **q):
        r = self.H.q(self.cred[who], "person_view", **q)
        acc = [x for x in r["accounts"] if x["account_currency_id"] not in self.empty]
        return {"accounts": {self.name[x["account_currency_id"]]: [x["share"], x["share_basis"], x["joint"], x["balance"], x["counted"], x.get("counted_reporting")] for x in acc},
                "apart": sorted(self.name[x["account_currency_id"]] for x in r["accounts_without_share"]),
                "totals": r["totals_by_currency"], "total": r.get("total_reporting"), "family": r.get("family")}


@R.case("AT-BR-S41", "person_view")
def s41_person_view(server, fx, exp):
    fx = json.load(open(FX))
    W = World41(server, fx)
    H = W.H
    try:
        e, a = {}, {}
        lit, one = fx["literal"]["2025-02-03 CAD one"], O.person_view(fx, "2025-02-03", "CAD")["one"]          # worked by hand
        e["literal"], a["literal"] = lit, {k: one["accounts"][k][4] if k in one["accounts"] else one["totals"][k] for k in lit}
        for day in fx["days"]:
            for cur in ("CAD", "USD"):
                o, mine = O.person_view(fx, day, cur), O.person_view(fx, day, cur, own=True)
                for who in ("one", "two", "owner"):
                    k = f"{day} {cur} {who}"
                    e[k + ": seen by the Owner"], a[k + ": seen by the Owner"] = o[who], W.view("owner", as_of=day, reporting_currency=cur, party_id=W.party[who])
                    if who != "owner":
                        e[k + ": their own"], a[k + ": their own"] = mine[who], W.view(who, as_of=day, reporting_currency=cur)
        for who, other in (("one", "two"), ("two", "one"), ("one", "owner")):
            k = f"{who} asks for {other}"
            e[k], a[k] = "NOT_AVAILABLE", refused(H.q, W.cred[who], "person_view", party_id=W.party[other])[1]
        # an account shown to member One by the Owner's word, nobody recorded as holder: apart, never counted
        H.cmd(H.owner, "set_grant", member_id=W.member["one"], account_id=W.acc["s41_nobody"], can_view=True, can_post=False)
        day, o = fx["days"][-1], O.person_view(fx, fx["days"][-1], "CAD", own=True)
        e["shown without holders"], a["shown without holders"] = dict(o["one"], apart=["nobody"]), W.view("one", as_of=day, reporting_currency="CAD")
        # what an account held by somebody else and shown to them is: not theirs
        H.cmd(H.owner, "set_grant", member_id=W.member["one"], account_id=W.acc["s41_two"], can_view=True, can_post=False)
        e["shown, held by Two"], a["shown, held by Two"] = e["shown without holders"], W.view("one", as_of=day, reporting_currency="CAD")
        e["no rate"], a["no rate"] = [None, True], (lambda r: [r.get("total_reporting"), "FX_MISSING" in r["scope_warnings"]])(H.q(W.cred["two"], "person_view", as_of="2025-01-03", reporting_currency="JPY"))
        # a share in an account somebody else holds is not shown to its owner by itself, and the view says that it is not whole
        e["not whole"], a["not whole"] = [True, False], ["PARTIAL_SCOPE" in H.q(W.cred["one"], "person_view", as_of=day)["scope_warnings"],
                                                         "PARTIAL_SCOPE" in H.q(H.owner, "person_view", as_of=day, party_id=W.party["one"])["scope_warnings"]]
        return W_result(W, server, e, a, days=len(fx["days"]))
    finally:
        W.close()


@R.case("AT-BR-S41", "transfer_sides")
def s41_transfer_sides(server, fx, exp):
    """a transfer between two members: each sees their own side; the other side says only that it is a family member's"""
    fx = json.load(open(FX))
    W = World41(server, fx)
    H = W.H
    try:
        e, a = {}, {}
        t = next(x for x in fx["transfers"] if {x["from"], x["to"]} == {"one", "two"})
        for who, sign in (("one", "-"), ("two", "")):
            rows = [r for r in H.q(W.cred[who], "f2_transactions", date_from=t["date"], date_to=t["date"])["rows"] if r["description"] == t["text"]]
            lines = sorted(rows[0]["lines"], key=lambda x: "masked" in x)
            e[who], a[who] = [1, {"account_currency_id": W.acid("s41_" + who), "ledger_kind": "asset", "currency": "CAD", "amount": f"{sign}{t['amount']}00"},
                              {"masked": True, "ledger_kind": "asset", "family_member": True}], [len(rows)] + lines
        rows = [r for r in H.q(H.owner, "f2_transactions", date_from=t["date"], date_to=t["date"])["rows"] if r["description"] == t["text"]]
        e["owner"], a["owner"] = [2, 0], [len(rows[0]["lines"]), len([x for x in rows[0]["lines"] if "masked" in x])]
        return W_result(W, server, e, a)
    finally:
        W.close()


@R.case("AT-BR-S41", "ai_per_person")
def s41_ai_per_person(server, fx, exp):
    """each person's choice is their own, and each connection knows whose it is"""
    W = Fam(server)
    H = W.H
    try:
        e, a = {}, {}
        for who, host, note in (("one", "chatgpt", "own ChatGPT account"), ("two", "claude", None), ("owner", "claude", "family plan")):
            H.cmd(W.cred[who], "set_my_ai", ai_host=host, **({"ai_note": note} if note else {}))
        bots = {who: W.ai(who, [n for n in W.reach(who)]) for who in ("one", "two", "owner")}
        for who, host, note in (("one", "chatgpt", "own ChatGPT account"), ("two", "claude", None), ("owner", "claude", "family plan")):
            r = H.q(W.cred[who], "my_ai")
            e[who], a[who] = [host, note, "per_person", True, 1], [r["ai_host"], r["ai_note"], r["ai_setup"], r["may_connect"], len(r["connections"])]
            w = H.q(bots[who], "whoami")
            mid = W.member[who] if who != "owner" else H.owner_id
            e[who + "'s AI"], a[who + "'s AI"] = [mid, host, bots[who]["connection_id"], "international"], [w["member_id"], w["ai_host"], w["connection_id"], w["account_type"]]
        H.cmd(W.cred["one"], "set_my_ai", ai_host="claude")
        e["change of one"], a["change of one"] = [["claude", "own ChatGPT account"], ["claude", None], ["claude", "family plan"]], [[H.q(W.cred[w], "my_ai")[k] for k in ("ai_host", "ai_note")] for w in ("one", "two", "owner")]
        for k, c, f, b, want in (("AI changes the choice", bots["one"], "cmd_set_my_ai", {"ai_host": "claude"}, "FORBIDDEN_CHANNEL"), ("AI reads the choice", bots["one"], "q_my_ai", {}, "SCOPE_NOT_CONSENTED"),
                                 ("AI asks for the individual view", bots["one"], "q_person_view", {}, "SCOPE_NOT_CONSENTED"), ("unknown AI", W.cred["one"], "cmd_set_my_ai", {"ai_host": "other"}, "VALIDATION_FAILED"),
                                 ("note too long", W.cred["one"], "cmd_set_my_ai", {"ai_host": "claude", "ai_note": "x" * 121}, "VALIDATION_FAILED"),
                                 ("a member sets the setup", W.cred["one"], "cmd_set_ai_setup", {"ai_setup": "one_ai"}, "FORBIDDEN_ROLE"), ("unknown setup", H.owner, "cmd_set_ai_setup", {"ai_setup": "two"}, "VALIDATION_FAILED")):
            e[k], a[k] = want, W.attempt(c, f, dict(b, idempotency_key="tst-abcdefghijkl"))[0]
        return W_result(W, server, e, a)
    finally:
        W.close()


@R.case("AT-BR-S41", "one_ai")
def s41_one_ai(server, fx, exp):
    """one AI for the instance: the members' connections end, they connect none, and the holder confirms what the Owner's AI prepared"""
    W = Fam(server)
    H = W.H
    try:
        e, a = {}, {}
        bots = {who: W.ai(who, [n for n in W.reach(who)]) for who in ("one", "two", "owner")}
        works = lambda: {who: W.attempt(b, "q_ledger_accounts", {})[0] for who, b in bots.items()}   # noqa: E731
        e["one AI per person"], a["one AI per person"] = {"one": "ok", "two": "ok", "owner": "ok"}, works()
        v, ch = C3.pkce()
        pending = H.cmd(W.cred["one"], "approve_ai_connection", client_id="host-t", redirect_uri="https://t.example/cb", code_challenge=ch, scopes=ALL_SCOPES,
                        account_currency_ids=[W.acid("one")], taxpayer_ids=[W.party["one"]], document_classes=["bank_statement"])
        r = H.cmd(H.owner, "set_ai_setup", ai_setup="one_ai")
        e["ended"], a["ended"] = ["one_ai", 3], [r["ai_setup"], r["connections_ended"]]
        e["one AI"], a["one AI"] = {"one": "UNAUTHENTICATED", "two": "UNAUTHENTICATED", "owner": "ok"}, works()
        e["a consent given before the change"], a["a consent given before the change"] = "refused", "refused" if refused(C3.token, H, pending, v)[1] else "ok"
        for who in ("one", "two"):
            q = H.q(W.cred[who], "my_ai")
            e[who], a[who] = ["one_ai", False, 0, "AI_SETUP_ONE", "AI_SETUP_ONE"], [q["ai_setup"], q["may_connect"], len(q["connections"]),
                              refused(W.ai, who, [who])[1], refused(H.cmd, W.cred[who], "set_my_ai", ai_host="claude")[1]]
        q = H.q(H.owner, "my_ai")
        e["owner"], a["owner"] = [True, 1, "claude"], [q["may_connect"], len(q["connections"]), H.cmd(H.owner, "set_my_ai", ai_host="claude")["ai_host"]]
        # the Owner's AI prepares for a member's account; the member finds it in the app and confirms it
        d = H.cmd(bots["owner"], "draft_create_transaction", account_currency_id=W.acid("one"), economic_type="consumption_expense", transaction_date="2026-02-03",
                  description="Synthetic draft", amount="-21.00", counter_ledger_account_id=W.cat[("expense", "CAD", "Groceries")])
        plan = next(p for p in H.q(W.cred["one"], "review_queue")["plans"] if p["plan_id"] == d["plan_id"])
        e["the member may confirm"], a["the member may confirm"] = True, plan["approvable_by_me"]
        e["not in Two's review"], a["not in Two's review"] = [], [p for p in H.q(W.cred["two"], "review_queue")["plans"] if p["plan_id"] == d["plan_id"]]
        C4.approve(H, W.cred["one"], d)
        e["posted"], a["posted"] = "activated", C4.run_plan(H, d["plan_id"])[-1]
        # back to one AI per person: members connect again, ended connections stay ended
        H.cmd(H.owner, "set_ai_setup", ai_setup="per_person")
        e["old connections stay ended"], a["old connections stay ended"] = {"one": "UNAUTHENTICATED", "two": "UNAUTHENTICATED", "owner": "ok"}, works()
        e["a new one works"], a["a new one works"] = "ok", W.attempt(W.ai("one", ["one"]), "q_ledger_accounts", {})[0]
        return W_result(W, server, e, a)
    finally:
        W.close()


def W_result(W, server, e, a, **kw):
    s = lambda d: {k: json.dumps(v, sort_keys=True, default=str) for k, v in d.items()}   # noqa: E731
    R.compare(s(e), s(a), sorted(e))
    return {"expected": e, "actual": a, "negative": {}, "db": W.H.br_db, "schema_version": R.schema_version(server, W.H.br_db), **kw}
