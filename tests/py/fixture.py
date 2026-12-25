# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Synthetic household fixture built ONLY through production entry points:
installer step (migrator) -> authn_begin_session (bnx_authn) -> cmd_* (bnx_app). No t.* helpers, no superuser.
One documented test seam: Household.bank_rate stores a Bank of Canada reference rate (CR-10 decision B)."""
import json, secrets, uuid
import psycopg
import harness as h

# Idempotency keys carry no digit, as the Gateway sends them (9020 key normalization; PWA api.js newKey). The key is part of the
# audited payload and the 9011 guard refuses any payload with a Luhn-valid 9-digit run, so a uuid4 key failed about 1 command in
# 1,000 (F-M0A-01: AT-HX-01-08 on PR #17). 24 letters from a 32-letter alphabet = 120 random bits.
_KEY_ALPHABET = "abcdefghijklmnopqrstuvwxyzABCDEF"
def new_key():
    return "tst-" + "".join(_KEY_ALPHABET[b & 31] for b in secrets.token_bytes(24))

ISS = "https://accounts.google.com"


def claims(sub):
    return {"iss": ISS, "sub": sub, "email_verified": True, "aud": "test-client"}


class Household:
    def __init__(self, server, db=None):
        self.server = server
        self.db = db or h.fresh(server)
        self.app = h.Role(server, self.db, "bnx_app")
        self.authn = h.Role(server, self.db, "bnx_authn")
        self.worker = h.Role(server, self.db, "bnx_worker")
        self.owner_id = str(h.as_definer_via_migrator(server, self.db, "select bnx.install_household('Owner A', %s, 'g-owner')", (ISS,))[0][0])
        # S4 phase-2 fixture (UA §4.3, §5.4.4): adopt + activate (all modules YES) once the chain has 9003/9007, and use
        # verified registry institutions once it has 9006. At R1 head (phase 1) the R1 path is used unchanged.
        caps = h.as_definer_via_migrator(server, self.db,
            "select to_regprocedure('bnx.adopt_existing_household(text,uuid,jsonb,jsonb)') is not null, "
            "exists (select 1 from information_schema.columns where table_schema = 'bnx' and table_name = 'institution' and column_name = 'status')")[0]
        self.s4_config, self.s4_registry = caps
        if self.s4_config:
            uid = str(uuid.uuid4())
            mods = {"Canada": "YES", "International": "YES", "CRA": "YES"}
            cv = h.as_definer_via_migrator(server, self.db, "select bnx.adopt_existing_household('fixture-household', %s, %s::jsonb, %s::jsonb)",
                                           (uid, json.dumps(mods), json.dumps({"reporting_currency": "CAD", "household_timezone": "America/Toronto"})))[0][0]
            h.as_definer_via_migrator(server, self.db, "select bnx.install_activate_config(%s, %s, %s::jsonb)",
                                      (cv, "f" * 64, json.dumps({"project_id": "fixture-household", "instance_uid": uid, "modules": mods})))
        self._inst = {}
        self.owner = self.login("g-owner")
        self.member_id = self.cmd(self.owner, "invite_member", display_name="Member B", role="member", google_sub="g-member")["member_id"]
        self.viewer_id = self.cmd(self.owner, "invite_member", display_name="Viewer C", role="viewer", google_sub="g-viewer")["member_id"]
        self.member = self.login("g-member")
        self.viewer = self.login("g-viewer")
        r = self.cmd(self.owner, "create_account", kind="bank_deposit", **self.inst("Synthetic Bank"), label="Joint chequing",
                     currencies=["CAD", "USD"], visibility="household")     # 9111: without it a new account is the Owner's and its holders' only
        self.acc = r["account_id"]
        self.cad = next(x for x in r["account_currencies"] if x["currency"] == "CAD")
        self.usd = next(x for x in r["account_currencies"] if x["currency"] == "USD")
        self.groceries = self.cmd(self.owner, "create_category", kind="expense", currency="CAD", name_en="Groceries", name_zh="食品")["ledger_account_id"]
        self.salary = self.cmd(self.owner, "create_category", kind="income", currency="CAD", name_en="Salary", name_zh="工资")["ledger_account_id"]
        self.fees_usd = self.cmd(self.owner, "create_category", kind="expense", currency="USD", name_en="Fees", name_zh="手续费")["ledger_account_id"]
        self.cmd(self.owner, "set_opening", account_currency_id=self.cad["account_currency_id"], anchor_date="2026-01-01", amount="1000.00")
        self.cmd(self.owner, "set_opening", account_currency_id=self.usd["account_currency_id"], anchor_date="2026-01-01", amount="0")
        # member gets posting rights on the household account
        self.cmd(self.owner, "set_grant", member_id=self.member_id, account_id=self.acc, can_view=True, can_post=True)

    def inst(self, name, jurisdiction="CA", kind="bank"):
        """Institution argument for cmd_create_account: R1 free text at R1 head; from 9006 a registry institution proposed
        and verified by the Owner (Amendment 02 §3 steps 4 and 6)."""
        if not self.s4_registry:
            return {"institution": name}
        if name not in self._inst:
            c = self.cmd(self.owner, "propose_institution_candidate", name_en=name, jurisdiction=jurisdiction,
                         evidence=[{"kind": "synthetic_fixture"}])
            iid = c.get("institution_id") or self.cmd(self.owner, "verify_institution", candidate_id=c["candidate_id"],
                                                     evidence_ref="synthetic-fixture", kind=kind)["institution_id"]
            self._inst[name] = iid
        return {"institution_id": self._inst[name]}

    def login(self, sub):
        return {"kind": "session", "secret": self.authn.call("authn_begin_session", claims(sub))["session_token"]}

    def cmd(self, cred, _cmd, key=None, **body):
        body["idempotency_key"] = key or new_key()
        return self.app.call("cmd_" + _cmd, cred, body)

    def q(self, cred, _q, **body):
        return self.app.call("q_" + _q, cred, body)

    def expense(self, cred, amount, date="2026-02-10", key=None, ac=None, cat=None, desc="Synthetic grocery"):
        ac = ac or self.cad
        return self.cmd(cred, "post_transaction", key=key, economic_type="consumption_expense", transaction_date=date,
                        description=desc, lines=[
                            {"ledger_account_id": ac["ledger_account_id"], "currency": ac["currency"], "amount": f"-{amount}"},
                            {"ledger_account_id": cat or self.groceries, "currency": ac["currency"], "amount": f"{amount}"}])

    def balance(self, cred, ac=None, **kw):
        ac = ac or self.cad
        r = self.q(cred, "balances", account_currency_ids=[ac["account_currency_id"]], **kw)
        return r["balances"][0]["amount"] if r["balances"] else None

    def definer(self):
        cx = psycopg.connect(h.dsn(self.server, "bnx_migrator", self.db))
        cx.execute("set role bnx_definer")
        return cx

    def share_household(self, *but):
        """The Owner lets the member see every account (view only) but those named by id. Until 9111 creating an account did this by itself;
        since CR-FAM (BR-MEM-1) a member sees an account they do not hold only when the Owner allows it."""
        with self.definer() as cx:
            ids = [str(r[0]) for r in cx.execute("select id from bnx.account order by created_at, id") if str(r[0]) not in map(str, but)]
        for i in ids:
            self.cmd(self.owner, "set_grant", member_id=self.member_id, account_id=i, can_view=True, can_post=False)

    def bank_rate(self, base, as_of, rate):
        """TEST SEAM, not a production entry point. Since CR-10 decision B (Owner, 2026-12-21) a reference rate comes only from
        the Bank of Canada download (bnx.wrk_record_fx_feed); cmd_record_fx_quote refuses REFERENCE and STALE. Tests that need a
        reference rate on a fixed date store it here the way wrk_record_fx_feed stores it: one claim, one RECORDED run whose
        request covers the date, and one quote base -> CAD with no recorder, source 'BoC Valet', naming the run and its series.
        The run-reference trigger (9090) checks the rows as it does for the Worker. AT-BR-S38 tests the download path itself."""
        claim, run, series = str(uuid.uuid4()), str(uuid.uuid4()), "FX" + base + "CAD"
        with self.definer() as cx:
            at = cx.execute("select (%s::date + time '21:30') at time zone 'UTC'", (as_of,)).fetchone()[0]
            cx.execute("insert into bnx.fx_feed_claim(claim_id, at, expires_at, reason, request) values "
                       "(%s, %s, %s + interval '10 minutes', 'BACKFILL', jsonb_build_object('series', jsonb_build_array(%s::text), "
                       "'start_date', %s::text, 'end_date', %s::text))", (claim, at, at, series, as_of, as_of))
            v = cx.execute("select bnx.next_version()").fetchone()[0]
            cx.execute("insert into bnx.fx_feed_run(run_id, claim_id, at, expected_date, series, start_date, end_date, outcome, "
                       "observations, recorded, latest_date, covered_to, recorded_version) values "
                       "(%s, %s, %s, %s, array[%s], %s, %s, 'RECORDED', 1, 1, %s, %s, %s)",
                       (run, claim, at, as_of, series, as_of, as_of, as_of, as_of, v))
            cx.execute("insert into bnx.fx_quote(id, base, quote, rate, as_of, source, quality, evidence_ref, journal_id, recorded_by, "
                       "recorded_version) values (gen_random_uuid(), %s, 'CAD', %s, %s, 'BoC Valet', 'REFERENCE', "
                       "jsonb_build_object('fx_feed_run', %s::uuid, 'series', %s::text), null, null, %s)",
                       (base, rate, as_of, run, series, v))
            cx.commit()
        return {"run_id": run, "ledger_version": v}

    def close(self):
        for r in (self.app, self.authn, self.worker):
            r.close()
