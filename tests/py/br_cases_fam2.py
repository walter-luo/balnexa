# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-FAM, second part: AT-BR-S40 [gmail] [account_type] [suspension] (BR-MEM-3). Invented people and addresses only."""
import json, uuid

import harness as h
import run_br_acceptance as R
import run_s4_core2 as C2
from br_cases_fam import Fam
from br_cases_wp12b import refused
from fixture import ISS

NEVER = "UNAUTHENTICATED"


def google(sub, email=None, **kw):
    """the claims the Gateway passes on from a verified Google ID token"""
    return {"iss": ISS, "sub": sub, "email_verified": True, "aud": "test-client", **({"email": email} if email else {}), **kw}


class Hh:
    """an active household with the Owner only"""

    def __init__(self, server):
        self.db = "bnx_br_" + uuid.uuid4().hex[:8]
        self.H = C2.active_household(server, self.db, C2.ALL_YES)
        self.server = server

    def sign(self, sub, email=None, **kw):
        """the session of this sign-in, or the error code"""
        code, msg = "ok", None
        try:
            return {"kind": "session", "secret": self.H.authn.call("authn_begin_session", google(sub, email, **kw))["session_token"]}
        except Exception as x:                                   # noqa: BLE001  (psycopg error of the refusal)
            return x.diag.message_primary.split(":")[0].split()[0]

    def define(self, name, gmail, cred=None, **kw):
        return self.H.cmd(cred or self.H.owner, "define_member", display_name=name, gmail=gmail, **{"account_type": "international", **kw})

    def member(self, mid):
        return next((m for m in self.H.q(self.H.owner, "members")["members"] if m["member_id"] == mid), None)

    def sql(self, q, *a):
        with self.H.definer() as cx:
            return cx.execute(q, a).fetchall()

    def result(self, e, a, **kw):
        R.compare(e, a, sorted(e))
        return {"expected": e, "actual": a, "negative": {}, "db": self.db, "schema_version": R.schema_version(self.server, self.db), **kw}


def word(x):
    return "signed in" if isinstance(x, dict) else x


@R.case("AT-BR-S40", "gmail")
def s40_gmail(server, fx, exp):
    W = Hh(server)
    H = W.H
    try:
        e, a = {}, {}

        def t(k, want, got):
            e[k], a[k] = want, got
        one = W.define("Test Member One", "Test.Member.One@gmail.com", account_type="standard", ai_host="chatgpt", ai_note="own ChatGPT account")
        m = W.member(one["member_id"])
        t("waiting", ["invited", "open", "standard", "chatgpt", "own ChatGPT account", "Test.Member.One@gmail.com", None, 0],
          [m[k] for k in ("state", "invite_state", "account_type", "ai_host", "ai_note", "gmail", "last_sign_in", "accounts_held")])
        t("14 days", 14, W.sql("select extract(day from expires_at - created_at)::int from bnx.member_invite where member_id = %s", one["member_id"])[0][0])
        # who does not get in
        t("not on the list", NEVER, word(W.sign("g-stranger", "test.member.nine@gmail.com")))
        t("no address", NEVER, word(W.sign("g-stranger")))
        t("not verified", NEVER, word(W.sign("g-one", "test.member.one@gmail.com", email_verified=False)))
        t("another issuer", NEVER, word(W.sign("g-one", "test.member.one@gmail.com", iss="https://accounts.example")))
        t("not Google's domain", ["invited", NEVER, NEVER], [
            W.define("Test Member Four", "four@family.example")["state"], word(W.sign("g-four", "four@family.example")),
            word(W.sign("g-four", "four@family.example", hd="other.example"))])
        t("Workspace domain", "signed in", word(W.sign("g-four", "four@family.example", hd="family.example")))
        # another spelling of the same address
        s1 = W.sign("g-one", "testmember.one+balnexa@GoogleMail.com")
        t("same address in another spelling", "signed in", word(s1))
        t("who am I", [one["member_id"], "member"], [H.q(s1, "whoami")[k] for k in ("member_id", "role")])
        m = W.member(one["member_id"])
        t("after the first sign-in", ["active", "used", True], [m["state"], m["invite_state"], m["last_sign_in"] is not None])
        # from here on the account number counts, not the address
        t("same account, other address", "signed in", word(W.sign("g-one", "renamed@gmail.com")))
        t("other account, same address", NEVER, word(W.sign("g-thief", "test.member.one@gmail.com")))
        t("address twice", "GMAIL_IN_USE", refused(W.define, "Test Member Two", "testmemberone@gmail.com")[1])
        # an account that is a member already does not take a second entry
        # nine digits that pass the check digit of a SIN: it is an address, so it is accepted, and it is stored in the entry only
        W.define("Test Member Two", "two" + "0464" + "54286" + "@gmail.com")
        two = [m for m in H.q(H.owner, "members")["members"] if m["display_name"] == "Test Member Two"][0]
        H.cmd(H.owner, "member_invite", member_id=two["member_id"], action="renew", gmail="two.test@gmail.com")
        t("a member's account and another entry", [one["member_id"], "invited"], [
            H.q(W.sign("g-one", "two.test@gmail.com"), "whoami")["member_id"],
            next(x["state"] for x in H.q(H.owner, "members")["members"] if x["display_name"] == "Test Member Two")])
        # expired, renewed, address corrected, cancelled
        three = W.define("Test Member Three", "three.test@gmail.com")
        W.sql("update bnx.member_invite set expires_at = now() - interval '1 second' where member_id = %s returning 1", three["member_id"])
        t("expired", [NEVER, "expired", "invited"], [word(W.sign("g-three", "three.test@gmail.com")), W.member(three["member_id"])["invite_state"], W.member(three["member_id"])["state"]])
        H.cmd(H.owner, "member_invite", member_id=three["member_id"], action="renew", gmail="three.new@gmail.com")
        t("address corrected", [NEVER, "open"], [word(W.sign("g-three", "three.test@gmail.com")), W.member(three["member_id"])["invite_state"]])
        H.cmd(H.owner, "member_invite", member_id=three["member_id"], action="renew")
        t("renewed keeps the address", "three.new@gmail.com", W.member(three["member_id"])["gmail"])
        H.cmd(H.owner, "member_invite", member_id=three["member_id"], action="cancel")
        t("cancelled", [NEVER, None, "INVITE_NOT_OPEN"], [word(W.sign("g-three", "three.new@gmail.com")), W.member(three["member_id"]),
                                                            refused(H.cmd, H.owner, "member_invite", member_id=three["member_id"], action="renew")[1]])
        t("active members are not invited again", "INVITE_NOT_OPEN", refused(H.cmd, H.owner, "member_invite", member_id=one["member_id"], action="cancel")[1])
        t("a waiting member is not switched on by hand", "NOT_FOUND", refused(H.cmd, H.owner, "set_member_state", member_id=three["member_id"], state="active")[1])
        # the same person again: the ledger knows the name, so the Owner chooses that person; the address is free again
        t("known person", "PERSON_EXISTS", refused(W.define, "Test Member Three", "three.new@gmail.com")[1])
        again = W.define("Test Member Three", "three.new@gmail.com", party_id=three["party_id"])
        t("known person chosen", [three["party_id"], "signed in"], [again["party_id"], word(W.sign("g-three", "three.new@gmail.com"))])
        t("a person of another member", "VALIDATION_FAILED", refused(W.define, "Test Member Five", "five@gmail.com", party_id=one["party_id"])[1])
        # who may do it, and what is refused
        for k, kw in (("no name", dict(name=" ", gmail="x1@gmail.com")), ("no address", dict(name="X", gmail="")), ("not an address", dict(name="X", gmail="x1 at gmail.com")),
                      ("unknown type", dict(name="X", gmail="x1@gmail.com", account_type="gold")), ("unknown AI", dict(name="X", gmail="x1@gmail.com", ai_host="other"))):
            t(f"refused: {k}", "VALIDATION_FAILED", refused(W.define, **kw)[1])
        adm = H.cmd(H.owner, "invite_member", display_name="Test Admin", role="admin", google_sub="g-admin")["member_id"]
        for who, cred in (("member", s1), ("admin", H.login("g-admin"))):
            for f, b in (("define_member", dict(display_name="X", gmail="x2@gmail.com", account_type="standard")), ("change_member", dict(member_id=one["member_id"], account_type="international")),
                         ("member_invite", dict(member_id=adm, action="cancel"))):
                t(f"{who}: {f}", "FORBIDDEN_ROLE", refused(H.cmd, cred, f, **b)[1])
            t(f"{who}: members", "FORBIDDEN_ROLE", refused(H.q, cred, "members")[1])
        # the address stands in the invite table and in the Owner's list, nowhere else
        tabs = [r[0] for r in W.sql("select format('%%I.%%I', n.nspname, c.relname) from pg_class c join pg_namespace n on n.oid = c.relnamespace "
                                    "where n.nspname in ('bnx', 'bnx_intake', 'bnx_ops') and c.relkind = 'r' and has_table_privilege(c.oid, 'select')")]
        found = []
        with H.definer() as cx:
            for tb in tabs:
                if cx.execute(f"select exists (select 1 from {tb} x where to_jsonb(x)::text ~* '(member.?one|three.new|two.test|family.example)[^ ]*@|@family.example')").fetchone()[0]:
                    found.append(tb)
        t("the address is kept in", ["bnx.member_invite"], found)
        e["tables looked at"], a["tables looked at"] = True, len(tabs) > 150
        return W.result(e, a, tables=len(tabs))
    finally:
        H.close()


@R.case("AT-BR-S40", "account_type")
def s40_account_type(server, fx, exp):
    """Standard: Canada and CAD, for what a member opens, proposes or is recorded to hold; a change deletes nothing"""
    W = Hh(server)
    H = W.H
    try:
        e, a = {}, {}
        std, intl = W.define("Test Member One", "one.test@gmail.com", account_type="standard"), W.define("Test Member Two", "two.test@gmail.com")
        cred = {"standard": W.sign("g-1", "one.test@gmail.com"), "international": W.sign("g-2", "two.test@gmail.com")}
        ca, us, cn = H.inst("Synthetic Bank"), H.inst("Synthetic US Bank", "US"), H.inst("Synthetic CN Bank", "CN")
        kinds = {"CA CAD": (ca, "CAD"), "CA USD": (ca, "USD"), "US CAD": (us, "CAD"), "US USD": (us, "USD"), "CN CNY": (cn, "CNY")}
        ok_std = {"CA CAD"}
        for typ, c in cred.items():
            for k, (inst, cur) in kinds.items():
                want = "ok" if typ == "international" or k in ok_std else "ACCOUNT_TYPE_STANDARD"
                e[f"{typ} opens {k}"], a[f"{typ} opens {k}"] = want, refused(H.cmd, c, "create_account", kind="bank_deposit", **inst, label=f"{typ} {k}", currencies=[cur])[1] or "ok"
                e[f"{typ} proposes {k}"], a[f"{typ} proposes {k}"] = want, refused(H.cmd, c, "propose_account_from_statement", kind="bank_deposit", **inst, currency=cur, account_last4="7001" if typ == "standard" else "7002")[1] or "ok"
        for cur, want in (("CAD", "ok"), ("USD", "ACCOUNT_TYPE_STANDARD")):
            e[f"standard, cash {cur}"], a[f"standard, cash {cur}"] = want, refused(H.cmd, cred["standard"], "create_account", kind="cash", label=f"Cash {cur}", currencies=[cur])[1] or "ok"

        def hold(acc, party, **kw):
            return refused(H.cmd, H.owner, "record_ownership", account_id=acc, evidence_kind="document", events=[
                {"party_id": party, "kind": "legal_owner", "event": "set", "share": "100", "effective_from": "2025-01-01"}])[1] or "ok"
        usd = H.cmd(H.owner, "create_account", kind="bank_deposit", **us, label="Outside", currencies=["USD"])["account_id"]
        e["Standard member as holder"], a["Standard member as holder"] = "ACCOUNT_TYPE_STANDARD", hold(usd, std["party_id"])
        r = H.cmd(H.owner, "change_member", member_id=std["member_id"], account_type="international", display_name="Test Member Uno")
        e["changed"], a["changed"] = ["international", 0], [r["account_type"], r["accounts_outside"]]
        e["then as holder"], a["then as holder"] = "ok", hold(usd, std["party_id"])
        labels = lambda: sorted(x["label"] for x in H.q(cred["standard"], "ledger_accounts")["accounts"])   # noqa: E731
        before = labels()
        r = H.cmd(H.owner, "change_member", member_id=std["member_id"], account_type="standard")
        e["back to Standard names the account outside"], a["back to Standard names the account outside"] = 1, r["accounts_outside"]
        e["nothing is deleted"], a["nothing is deleted"] = [before, True], [labels(), "Outside" in before]
        cat = H.cmd(H.owner, "create_category", kind="expense", currency="USD", name_en="Travel")["ledger_account_id"]
        la = W.sql("select ledger_account_id::text from bnx.account_currency where account_id = %s", usd)[0][0]
        e["and it can still be used"], a["and it can still be used"] = "ok", refused(H.cmd, cred["standard"], "post_transaction", economic_type="consumption_expense",
            transaction_date="2026-02-01", description="Synthetic", lines=[{"ledger_account_id": la, "currency": "USD", "amount": "-5.00"}, {"ledger_account_id": cat, "currency": "USD", "amount": "5.00"}])[1] or "ok"
        m = W.member(std["member_id"])
        e["renamed"], a["renamed"] = ["Test Member Uno"] * 2, [m["display_name"], W.sql("select display_name from bnx.party where id = %s", std["party_id"])[0][0]]
        e["the Owner stays International"], a["the Owner stays International"] = "VALIDATION_FAILED", refused(H.cmd, H.owner, "change_member", member_id=H.owner_id, account_type="standard")[1]
        e["nothing to change"], a["nothing to change"] = "VALIDATION_FAILED", refused(H.cmd, H.owner, "change_member", member_id=std["member_id"])[1]
        return W.result(e, a)
    finally:
        H.close()


@R.case("AT-BR-S40", "suspension")
def s40_suspension(server, fx, exp):
    """suspension counts at the next request, for the app, the AI and saved reports; the entries stay; the member can come back"""
    W = Fam(server)
    H = W.H
    try:
        e, a = {}, {}
        W.spend("one", "one", 12.5, "2026-02-01", "Synthetic lunch")
        me, bot = W.cred["one"], W.ai("one", ["one"])
        snap = H.cmd(me, "create_report_snapshot", report_code="RP-01", params={"as_of": "2026-03-01"})["snapshot_id"]
        saved = H.cmd(bot, "create_report_snapshot", report_code="RP-01", params={"as_of": "2026-03-01"})["snapshot_id"]
        calls = {"accounts": ("q_ledger_accounts", {}), "whoami": ("q_whoami", {})}

        def state():
            r = {f"{ch} {k}": W.attempt(c, f, b)[0] for ch, c in (("app", me), ("ai", bot)) for k, (f, b) in calls.items()}
            return r | {f"{ch} saved report": W.attempt(c, "q_snapshot_status", {"snapshot_id": s})[0] for ch, c, s in (("app", me, snap), ("ai", bot, saved))}
        e["before"], a["before"] = {k: "ok" for k in state()}, state()
        n = W.sql("select count(*) from bnx.journal_entry")[0][0]
        H.cmd(H.owner, "set_member_state", member_id=W.member["one"], state="suspended")
        e["next request"], a["next request"] = {k: "UNAUTHENTICATED" for k in state()}, state()
        e["sign in again"], a["sign in again"] = "UNAUTHENTICATED", refused(H.login, "g-fam-one")[1]
        e["entries stay"], a["entries stay"] = n, W.sql("select count(*) from bnx.journal_entry")[0][0]
        H.cmd(H.owner, "set_member_state", member_id=W.member["one"], state="active")
        e["old session and connection stay closed"], a["old session and connection stay closed"] = {k: "UNAUTHENTICATED" for k in state()}, state()
        W.cred["one"] = H.login("g-fam-one")
        e["back with a new sign-in"], a["back with a new sign-in"] = {"joint": True, "one": True}, W.reach("one")
        R.compare(e, a, sorted(e))
        return {"expected": e, "actual": a, "negative": {}, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        W.close()
