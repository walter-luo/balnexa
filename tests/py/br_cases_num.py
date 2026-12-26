# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-S44 (BR-ACC-13, BR-0.7, BR-ACC-2): the full account number, migration 9150. Invented accounts and numbers only.

  lifecycle     submit, open, approve, replace, reject: after every step the answers and what is stored equal the oracle.
  refused       who may not, through which channel, and what is not taken: a SIN, a card number, unknown fields, a second number
                under the same key, the number inside the key.
  new_account   a number submitted with an account proposal follows it: approved, made a card, rejected.
  nowhere_else  with numbers stored, waiting and closed: every column of every table, every read (app and AI, Owner and member),
                every report, the audit trail, the receipts and the text of every refusal are searched for them.
  closed        only five functions name the table, one returns the number, no role reads the table directly.
  backup        the encrypted backup holds the numbers and nothing readable outside it; a restored instance opens them again.
  mutation      the searches of nowhere_else find a number that a changed program leaves in a receipt or in the audit trail."""
import hashlib
import json
import os
import re
import shutil
import tempfile
import uuid

import psycopg

import br_oracle
import harness as h
import run_br_acceptance as R
import br_cases_fam as F
import br_cases_wp11 as W11
from br_cases_fam import Fam

TABLE = "account_number_value"
bare = lambda x: re.sub("[ -]", "", x)  # noqa: E731


def luhn(body):
    """body and its check digit (the rule of SIN and payment card numbers); built here, so that no such number is written in a file"""
    t = sum(sum(divmod(int(c) * (2 if i % 2 == 0 else 1), 10)) for i, c in enumerate(reversed(body)))
    return body + str(-t % 10)


class Num(Fam):
    """the household with the accounts of the fixture (all the Owner's) and the Owner's AI"""

    def __init__(self, server, fx, only=None):
        super().__init__(server)
        for n, x in fx["accounts"].items():
            if not only or n in only:
                self.account(n, {"owner": "100"}, kind=x["kind"], **({"masked_display": f"**** {x['last4']}"} if x["last4"] else {}))
        self.names = [n for n in fx["accounts"] if n in self.acc]
        self.bot = self.ai("owner", self.names)

    def submit(self, n, number, cred=None, date="2026-01-31", **kw):
        return self.H.cmd(cred or self.bot, "submit_account_number", account_currency_id=self.acid(n), account_number=number, statement_date=date, **kw)

    def reveal(self, **kw):
        return self.H.cmd(self.H.owner, "reveal_account_number", **kw)

    def decide(self, number_id, action):
        return self.H.cmd(self.H.owner, "decide_account_number", number_id=number_id, action=action)

    def listed(self, state=None):
        l = self.H.q(self.H.owner, "account_numbers")["numbers"]
        return [x for x in l if state in (None, x["state"])]

    def stored(self, n):
        """number and state of every submission of an account that still has its number"""
        return self.sql(f"select v.number, s.state, s.closed_at from bnx.account_number s join bnx.{TABLE} v on v.number_id = s.id where s.account_id = %s order by s.closed_at", self.acc[n])

    def trail(self):
        """the audit records about account numbers: command, subject, digest of the payload"""
        with psycopg.connect(h.dsn(self.server, "postgres", self.H.db)) as cx:
            return cx.execute("select command, subject, encode(payload_sha256, 'hex') from bnx_audit.audit_event where command like '%account_number' order by seq").fetchall()

    def store(self, n, number, date="2026-01-31"):
        i = self.submit(n, number, date=date)["number_id"]
        self.reveal(number_id=i)
        self.decide(i, "approve")
        return i


def done(W, server, e, a, **kw):
    R.compare(e, a, sorted(e))
    return dict({"expected": e, "actual": a, "negative": {}, "db": W.H.br_db, "schema_version": R.schema_version(server, W.H.br_db)}, **kw)


def code(f, *args, **kw):
    try:
        f(*args, **kw)
        return "ok"
    except psycopg.Error as x:
        return (x.diag.message_primary or x.sqlstate).split(":")[0].split()[0]


# ------------------------------------------------------------------------------------------------ lifecycle
@R.case("AT-BR-S44", "lifecycle", "S44_account_number.json")
def s44_lifecycle(server, fx, exp):
    W = Num(server, fx)
    try:
        e, a = {}, {}
        ids = {v: k for k, v in W.acc.items()}

        def step(st):
            k = st["account"]
            try:
                if st["do"] == "submit":
                    r = W.submit(k, fx["numbers"][st["number"]], date=st["date"])
                    if set(r) - {"replayed"} != {"number_id", "state", "last4"}:
                        raise R.Mismatch(f"the AI is told {sorted(r)}")
                    return f"{r['state']} {r['last4']}"
                if st["do"] == "open_account":
                    return W.reveal(account_id=W.acc[k])["account_number"]
                wait = [x["number_id"] for x in W.listed("proposed") if x["account_id"] == W.acc[k]]
                if st["do"] == "open_waiting":
                    return W.reveal(number_id=wait[0])["account_number"]
                last = wait or [x["number_id"] for x in W.listed() if x["account_id"] == W.acc[k]]
                return W.decide(last[0], st["do"])["action"]
            except psycopg.Error as x:
                return x.diag.message_primary.split(":")[0].split()[0]
        for i, (st, want) in enumerate(zip(fx["steps"], br_oracle.account_numbers(fx))):
            got = step(st)
            have = {"current": {}, "waiting": {}, "closed": {}}
            for n in W.names:
                for number, state, _ in W.stored(n):
                    if state == "closed":
                        have["closed"].setdefault(n, []).append(number)
                    else:
                        have[{"current": "current", "proposed": "waiting"}[state]][n] = number
            op = {ids[x["account_id"]]: 0 for c, x, _ in W.trail() if c == "reveal_account_number"}
            for c, x, _ in W.trail():
                if c == "reveal_account_number":
                    op[ids[x["account_id"]]] += 1
            t = f"{i + 1:02d} {st['do']} {st['account']} {st.get('number', '')}".strip()
            dump = lambda x: json.dumps(x, sort_keys=True)  # noqa: E731
            e[t], a[t] = dump(want), dump(dict(have, answer=got, opened=op))
        # the list shows the last four and the state, and which submission would replace a stored number
        e["list"], a["list"] = [("78A2", "closed"), ("78A2", "current")], sorted((x["last4"], x["state"]) for x in W.listed() if x["account_id"] == W.acc["cheque"])
        # after the account got another last four, an approval of the old number is refused; the new number replaces the stored one
        i = W.submit("cheque", fx["numbers"]["cheque_2"])["number_id"]
        W.reveal(number_id=i)
        W.H.cmd(W.H.owner, "record_account_reference", account_id=W.acc["cheque"], kind="REPLACEMENT", account_last4="78A3", reason="synthetic")
        e["old last four"], a["old last four"] = "ACCOUNT_REFERENCE_DIFFERS", code(W.decide, i, "approve")
        j = W.submit("cheque", fx["numbers"]["other_end"])["number_id"]
        W.reveal(number_id=j)
        W.decide(j, "approve")
        e["new last four"], a["new last four"] = fx["numbers"]["other_end"], W.reveal(account_id=W.acc["cheque"])["account_number"]
        return done(W, server, e, a, steps=len(fx["steps"]))
    finally:
        W.close()


# ------------------------------------------------------------------------------------------------ refused
@R.case("AT-BR-S44", "refused", "S44_account_number.json")
def s44_refused(server, fx, exp):
    W = Num(server, fx)
    H, e, a = W.H, {}, {}
    N = fx["numbers"]

    def want(name, w, f, *x, **kw):
        e[name], a[name] = w, code(f, *x, **kw)
    try:
        i = W.submit("cheque", N["cheque_1"])["number_id"]
        # who and through which channel
        one, bot1 = W.cred["one"], W.ai("one", ["one"])
        want("the app submits", "FORBIDDEN_CHANNEL", W.submit, "cheque", N["cheque_1"], cred=H.owner)
        want("a member submits", "FORBIDDEN_ROLE", W.submit, "one", N["cheque_1"], cred=one)
        want("a member's AI submits", "FORBIDDEN_ROLE", W.submit, "one", N["cheque_1"], cred=bot1)
        reader = W.ai("owner", W.names, scopes=["finance.read", "tax.read"])
        want("an AI without the right to draft", "SCOPE_NOT_CONSENTED", W.submit, "cheque", N["cheque_1"], cred=reader)
        narrow = W.ai("owner", ["broker"])
        want("an account outside the consent", "NOT_AVAILABLE", W.submit, "cheque", N["cheque_1"], cred=narrow)
        for who, c, w in (("a member", one, "FORBIDDEN_ROLE"), ("the Owner's AI", W.bot, "FORBIDDEN_CHANNEL"), ("a member's AI", bot1, "FORBIDDEN_CHANNEL")):
            want(f"{who} opens an account", w, H.cmd, c, "reveal_account_number", account_id=W.acc["cheque"])
            want(f"{who} opens a submission", w, H.cmd, c, "reveal_account_number", number_id=i)
            want(f"{who} approves", w, H.cmd, c, "decide_account_number", number_id=i, action="approve")
            want(f"{who} asks for the list", w, H.q, c, "account_numbers")
        # what is not a bank account number: a SIN and a card number, whole, with spaces and with hyphens
        for kind, make, refusal in (("SIN", lambda b: luhn("1" + b), "SIN_CANDIDATE"), ("card number", lambda b: luhn("4" + b), "PAN_CANDIDATE")):
            size = 7 if kind == "SIN" else 14
            x = make(("2468013579" * 2)[:size])
            W.account(kind, {"owner": "100"}, kind="bank_deposit", masked_display=f"**** {x[-4:]}")
            c = W.ai("owner", [kind])
            g = 3 if kind == "SIN" else 4
            for form, v in (("plain", x), ("spaced", " ".join(x[k:k + g] for k in range(0, len(x), g))), ("hyphens", "-".join(x[k:k + g] for k in range(0, len(x), g)))):
                want(f"{kind} {form}", refusal, W.submit, kind, v, cred=c)
        # the shape of the command
        body = dict(account_currency_id=W.acid("cheque"), account_number=N["cheque_2"], statement_date="2026-01-31")
        sub = lambda **kw: H.cmd(W.bot, "submit_account_number", **dict(body, **kw))  # noqa: E731
        want("another field", "VALIDATION_FAILED", sub, note="synthetic")
        want("account and proposal together", "VALIDATION_FAILED", sub, proposal_id=str(uuid.uuid4()))
        want("neither account nor proposal", "VALIDATION_FAILED", H.cmd, W.bot, "submit_account_number", account_number=N["cheque_2"], statement_date="2026-01-31")
        want("a number instead of text", "VALIDATION_FAILED", sub, account_number=1234567)
        want("no number", "VALIDATION_FAILED", sub, account_number=None)
        want("no statement date", "VALIDATION_FAILED", sub, statement_date=None)
        want("a statement of the future", "VALIDATION_FAILED", sub, statement_date="2199-01-31")
        want("the number as account", "VALIDATION_FAILED", sub, account_currency_id=N["cheque_2"])
        want("the number inside the key", "VALIDATION_FAILED", sub, key="k-" + bare(N["cheque_2"]))
        want("the number inside the key, spaced", "VALIDATION_FAILED", sub, key="k " + N["cheque_2"])
        want("no key", "IDEMPOTENCY_KEY_REQUIRED", H.app.call, "cmd_submit_account_number", W.bot, body)
        # the same key: the same answer for the same number, a conflict for another one
        r1, r2 = sub(key="synthetic-key-1"), sub(key="synthetic-key-1")
        e["the same call again"], a["the same call again"] = (r1["number_id"], True), (r2["number_id"], r2.get("replayed"))
        want("the same key, another number", "IDEMPOTENCY_CONFLICT", sub, key="synthetic-key-1", account_number=N["cheque_3"])
        # the first submission lost its place and cannot be opened or approved any more
        want("a replaced submission is opened", "NOT_AVAILABLE", W.reveal, number_id=i)
        want("a replaced submission is approved", "PROPOSAL_NOT_OPEN", W.decide, i, "approve")
        want("an unknown submission", "NOT_AVAILABLE", W.decide, str(uuid.uuid4()), "approve")
        want("an unknown account", "NOT_AVAILABLE", W.reveal, account_id=str(uuid.uuid4()))
        want("another action", "VALIDATION_FAILED", W.decide, r1["number_id"], "keep")
        want("an account without a number", "NOT_AVAILABLE", W.reveal, account_id=W.acc["broker"])
        e["stored"], a["stored"] = [(N["cheque_2"], "proposed")], [r[:2] for r in W.stored("cheque")]
        # what the AI is told does not depend on whether Balnexa holds the number already
        W.reveal(number_id=r1["number_id"])
        W.decide(r1["number_id"], "approve")
        r3, r4 = sub(), sub(account_number=N["cheque_3"])
        e["no hint to the AI"], a["no hint to the AI"] = [sorted(r3), r3["state"], r3["last4"]], [sorted(r4), r4["state"], r4["last4"]]
        return done(W, server, e, a)
    finally:
        W.close()


# ------------------------------------------------------------------------------------------------ with a new account
@R.case("AT-BR-S44", "new_account", "S44_account_number.json")
def s44_new_account(server, fx, exp):
    W = Num(server, fx, only=("cheque",))
    H, e, a, N = W.H, {}, {}, fx["numbers"]
    try:
        def propose(last4, kind="bank_deposit", cred=None):
            return H.cmd(cred or W.bot, "propose_account_from_statement", **H.inst("Synthetic Bank"), kind=kind, account_last4=last4, currency="CAD")["proposal_id"]

        def submit(p, number, cred=None):
            return H.cmd(cred or W.bot, "submit_account_number", proposal_id=p, account_number=number, statement_date="2026-01-31")

        def after(i):
            r = W.sql(f"select s.state, s.account_id, v.number from bnx.account_number s left join bnx.{TABLE} v on v.number_id = s.id where s.id = %s", i)[0]
            return [r[0], r[1] is not None, r[2]]

        def resolve(p, **kw):
            return H.cmd(H.owner, "resolve_account_proposal", proposal_id=p, **kw)
        p = propose("78A3")
        i = submit(p, N["other_end"])["number_id"]
        e["waits with the proposal"], a["waits with the proposal"] = ["proposed", False, N["other_end"]], after(i)
        e["not listed yet"], a["not listed yet"] = [], W.listed()
        e["not opened yet"], a["not opened yet"] = "NOT_AVAILABLE", code(W.reveal, number_id=i)
        e["other last four"], a["other last four"] = "ACCOUNT_REFERENCE_DIFFERS", code(submit, p, N["cheque_1"])
        stranger = W.ai("owner", ["cheque"])
        e["another connection's proposal"], a["another connection's proposal"] = "NOT_AVAILABLE", code(submit, p, N["other_end"], cred=stranger)
        r = resolve(p, action="approve", label="Synthetic new", kind="bank_deposit")
        W.acc["new"] = r["account_id"]
        e["follows to the account"], a["follows to the account"] = ["proposed", True, N["other_end"]], after(i)
        W.reveal(number_id=i)
        W.decide(i, "approve")
        e["opened on the account"], a["opened on the account"] = N["other_end"], W.reveal(account_id=r["account_id"])["account_number"]
        # the Owner makes it a card: the card keeps its last four only
        p = propose("6620")
        i = submit(p, N["card_like"])["number_id"]
        resolve(p, action="approve", label="Synthetic card", kind="credit_card")
        e["made a card"], a["made a card"] = ["withdrawn", False, None], after(i)
        # rejected: gone
        p = propose("4417", kind="investment")
        i = submit(p, N["broker_1"])["number_id"]
        resolve(p, action="reject")
        e["rejected"], a["rejected"] = ["withdrawn", False, None], after(i)
        e["proposal closed"], a["proposal closed"] = "NOT_AVAILABLE", code(submit, p, N["broker_1"])
        e["a proposed card"], a["a proposed card"] = "ACCOUNT_KIND_LAST4_ONLY", code(submit, propose("6621", kind="credit_card"), "KX 7731 6621")
        return done(W, server, e, a)
    finally:
        W.close()


# ------------------------------------------------------------------------------------------------ nowhere else
def forms(numbers):
    """what a number could look like elsewhere: as printed, without its spaces, all but the last four, and digests of it"""
    out = {}
    for n in numbers:
        b = bare(n)
        for x in {n, b}:
            out[x], out[hashlib.sha256(x.encode()).hexdigest()] = n, n
        out[b[:-4]], out[n[:-4].strip(" -")] = n, n
    return out


def everywhere(W, marks):
    """every table of the database, whole rows as text: {table: numbers found}; bytes are searched as hex"""
    pats = list(marks) + [m.encode().hex() for m in marks]
    hits = {}
    with psycopg.connect(h.dsn(W.server, "postgres", W.H.db)) as cx:
        for s, t in cx.execute("select n.nspname, c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace where c.relkind in ('r', 'm') "
                               "and n.nspname not in ('pg_catalog', 'information_schema') order by 1, 2").fetchall():
            n = cx.execute(f'select count(*) from "{s}"."{t}" x where exists (select 1 from unnest(%s::text[]) p where strpos(lower(x::text), lower(p)) > 0)', (pats,)).fetchone()[0]
            if n:
                hits[f"{s}.{t}"] = n
    return hits


def said(x, marks):
    t = (x if isinstance(x, str) else json.dumps(x, ensure_ascii=False)).lower()
    return sorted({m for m in marks if m.lower() in t})


def full_error(W, cred, fn, body):
    """everything PostgreSQL would put into its log for a refused call: message, detail, hint, context and the statement"""
    with psycopg.connect(h.dsn(W.server, "bnx_app", W.H.db)) as cx:
        try:
            cx.execute(f"select bnx.{fn}(%s::jsonb, %s::jsonb)", (json.dumps(cred), json.dumps(body)))
            return "ok", ""
        except psycopg.Error as x:
            d = x.diag
            return (d.message_primary or "").split(":")[0], " ".join(str(v) for v in (d.message_primary, d.message_detail, d.message_hint, d.context, d.internal_query) if v)
        finally:
            cx.rollback()


@R.case("AT-BR-S44", "nowhere_else", "S44_account_number.json")
def s44_nowhere_else(server, fx, exp):
    W = Num(server, fx)
    H, e, a, N = W.H, {}, {}, fx["numbers"]
    try:
        s19 = json.load(open(os.path.join(R.FIXTURES, "S19_reports.json")))
        F.shared_history(W, s19)
        ids = F.own_history(W)
        # closed, current and waiting numbers, and one that was rejected
        W.store("cheque", N["cheque_1"])
        W.store("cheque", N["cheque_2"])
        W.submit("cheque", N["cheque_3"])
        W.store("broker", N["broker_1"])
        W.submit("mortgage", N["mortgage_1"])
        p = H.cmd(W.bot, "propose_account_from_statement", **H.inst("Synthetic Bank"), kind="bank_deposit", account_last4="78A3", currency="CAD")["proposal_id"]
        i = H.cmd(W.bot, "submit_account_number", proposal_id=p, account_number=N["other_end"], statement_date="2026-01-31")["number_id"]
        used = [N[k] for k in ("cheque_1", "cheque_2", "cheque_3", "broker_1", "mortgage_1", "other_end")]
        marks = {m: n for m, n in forms(used).items() if len(m) >= 5}
        # every read: the Owner and a member, in the app and through an AI
        fns = F.reads(W, ids) + [(f, {}) for f in F.classes()["owner_only"] if f.startswith("q_")]
        fns += [("q_ledger_accounts", {}), ("q_account_proposals", {}), ("q_account_resolve", {"currency": "CAD", "institution_id": H._inst["Synthetic Bank"], "account_last4": "78A2"})]
        fns += [("q_f1_balances", {"as_of": "2026-06-30", "account_currency_id": W.acid(n)}) for n in W.names]
        told, n, answered = {}, 0, set()
        for who, c in (("owner", H.owner), ("owner's AI", W.bot), ("member", W.cred["one"]), ("member's AI", W.ai("one", ["one", "joint"]))):
            for f, b in fns:
                r = W.attempt(c, f, b)
                n += 1
                if r[0] == "ok":
                    answered.add(f)
                if said(list(r), marks):
                    told[f"{f} [{who}]"] = said(list(r), marks)
        e["told by a read"], a["told by a read"] = {}, told
        never = sorted(f for f in {x for x, _ in fns} - answered if not re.search("federation|package|loan|evidence_access|tax", f))
        e["reads without an answer to anybody"], a["reads without an answer to anybody"] = [], [f for f in never if f in ("q_account_numbers", "q_audit_trail", "q_ledger_accounts", "q_report")]
        # saved reports, for the Owner and the AI, are stored and replayed without it
        for c in (H.owner, W.bot):
            for rc in ("RP-01", "RP-15"):
                s = H.cmd(c, "create_report_snapshot", report_code=rc, params={"as_of": "2026-06-30"})["snapshot_id"]
                e[f"saved report {rc}"], a[f"saved report {rc}"] = [], said(H.q(c, "replay_snapshot", snapshot_id=s, recompute=True), marks)
        # every way to be refused: nothing PostgreSQL writes about it holds the number
        ac, k = W.acid("cheque"), {"idempotency_key": "synthetic-refusal"}
        bad = {"wrong last four": dict(k, account_currency_id=W.acid("broker"), account_number=N["cheque_1"], statement_date="2026-01-31"),
               "a card": dict(k, account_currency_id=W.acid("card"), account_number=N["cheque_1"], statement_date="2026-01-31"),
               "bad date": dict(k, account_currency_id=ac, account_number=N["cheque_1"], statement_date=N["cheque_1"]),
               "bad id": dict(k, account_currency_id=N["cheque_1"], account_number=N["cheque_1"], statement_date="2026-01-31"),
               "in the key": dict(account_currency_id=ac, account_number=N["cheque_1"], statement_date="2026-01-31", idempotency_key=bare(N["cheque_1"])),
               "unknown field": dict(k, account_currency_id=ac, account_number=N["cheque_1"], statement_date="2026-01-31", note=N["cheque_1"]),
               "lower case": dict(k, account_currency_id=ac, account_number=N["cheque_1"].lower(), statement_date="2026-01-31")}
        for name, b in bad.items():
            c, text = full_error(W, W.bot, "cmd_submit_account_number", b)
            e[f"refusal, {name}"], a[f"refusal, {name}"] = [True, []], [c != "ok", said(text, marks)]
        # an unexpected failure while the number is written (a full disk, a fault in the program) tells no number either
        with psycopg.connect(h.dsn(server, "postgres", H.db), autocommit=True) as cx:
            cx.execute(f"create function public.syn_fail() returns trigger language plpgsql as 'begin raise exception ''synthetic fault''; end'; "
                       f"create trigger syn_fail before insert on bnx.{TABLE} for each row execute function public.syn_fail()")
        c, text = full_error(W, W.bot, "cmd_submit_account_number", dict(k, account_currency_id=ac, account_number=N["cheque_1"], statement_date="2026-01-31"))
        e["a fault while writing"], a["a fault while writing"] = ["synthetic fault", []], [c, said(text, marks)]
        with psycopg.connect(h.dsn(server, "postgres", H.db), autocommit=True) as cx:
            cx.execute(f"drop trigger syn_fail on bnx.{TABLE}")
        # the whole database
        e["tables with a number"], a["tables with a number"] = [f"bnx.{TABLE}"], sorted(everywhere(W, marks))
        # what the audit trail says instead: the act, the account and the submission
        rows = W.trail()
        e["recorded"], a["recorded"] = {"decide_account_number": 3, "reveal_account_number": 3, "submit_account_number": 6}, {c: sum(1 for r in rows if r[0] == c) for c in sorted({r[0] for r in rows})}
        keys = {(c, tuple(sorted(x))) for c, x, _ in rows}
        e["recorded fields"] = sorted({("submit_account_number", ("account_id", "number_id")), ("submit_account_number", ("number_id", "proposal_id")), ("reveal_account_number", ("account_id", "number_id")),
                                       ("decide_account_number", ("account_id", "action", "number_id")), ("decide_account_number", ("account_id", "action", "closed_number_id", "number_id"))})
        a["recorded fields"] = sorted(keys)
        # the digest of the record and of the receipt is that of the command without the number: it cannot be tried out against numbers
        b = dict(account_currency_id=W.acid("cheque"), statement_date="2026-05-31", idempotency_key="synthetic-digest-1")
        H.app.call("cmd_submit_account_number", W.bot, dict(b, account_number=N["cheque_3"]))
        dig = W.sql("select encode(bnx.h((%s::jsonb)::text), 'hex')", json.dumps(b))[0][0]
        e["digest without the number"], a["digest without the number"] = dig, W.trail()[-1][2]
        e["the waiting one"], a["the waiting one"] = "proposed", W.sql("select state from bnx.account_number where id = %s", i)[0][0]
        return done(W, server, e, a, reads=n, tables_searched=True)
    finally:
        W.close()


# ------------------------------------------------------------------------------------------------ closed
@R.case("AT-BR-S44", "closed")
def s44_closed(server, fx, exp):
    W = Fam(server)
    e, a = {}, {}
    try:
        naming = [r[0] for r in W.sql("select n.nspname || '.' || p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.prosrc ~ %s order by 1", TABLE)]
        e["functions that name the table"] = ["bnx.account_number_drop", "bnx.account_number_store", "bnx.cmd_decide_account_number", "bnx.cmd_reveal_account_number", "bnx.cmd_submit_account_number"]
        a["functions that name the table"] = naming
        e["views and rules that name it"], a["views and rules that name it"] = [], [r[0] for r in W.sql("select viewname::text from pg_views where definition ~ %s", TABLE)]
        roles = [r[0] for r in W.sql("select rolname::text from pg_roles where rolname like 'bnx\\_%%' order by 1")]
        can = {r for r in roles for t in ("account_number", TABLE) for p in ("select", "insert", "update", "delete") if W.sql("select has_table_privilege(%s, %s, %s)", r, f"bnx.{t}", p)[0][0]}
        e["roles that reach the tables"], a["roles that reach the tables"] = ["bnx_backup", "bnx_definer"], sorted(can)
        e["the backup role only reads"], a["the backup role only reads"] = False, any(W.sql("select has_table_privilege('bnx_backup', %s, %s)", f"bnx.{TABLE}", p)[0][0] for p in ("insert", "update", "delete"))
        inner = ("account_number_blanked", "account_number_problem", "account_current_last4", "account_number_drop", "account_number_store", "trg_account_number_proposal")
        ex = W.sql("select p.proname::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'bnx' and p.proname = any(%s) "
                   "and (has_function_privilege('bnx_app', p.oid, 'execute') or has_function_privilege('bnx_worker', p.oid, 'execute') or has_function_privilege('public', p.oid, 'execute'))", list(inner))
        e["inner functions open to a caller"], a["inner functions open to a caller"] = [], ex
        cat = {r[0]: json.loads(r[1]) for r in W.sql("select p.proname::text, obj_description(p.oid, 'pg_proc') from pg_proc p join pg_namespace n on n.oid = p.pronamespace "
                                                    "where n.nspname = 'bnx' and p.proname ~ '^(q|cmd).*_account_numbers?$'")}
        e["channels"], a["channels"] = {"cmd_decide_account_number": ["pwa"], "cmd_reveal_account_number": ["pwa"], "cmd_submit_account_number": ["pwa", "mcp"], "q_account_numbers": ["pwa"]}, {k: cat[k]["channels"] for k in sorted(cat)}
        e["what the tool may answer"], a["what the tool may answer"] = ["last4", "number_id", "state"], sorted(cat["cmd_submit_account_number"]["output_schema"]["properties"])
        # a clean start removes both tables' rows; no index holds the number
        e["clean start"], a["clean start"] = ["CLEAR", "CLEAR"], [r[0] for r in W.sql("select disposition from bnx.clean_start_class where table_name in ('bnx.account_number', %s)", f"bnx.{TABLE}")]
        e["indexes"], a["indexes"] = [f"{TABLE}_pkey"], [r[0] for r in W.sql("select indexname::text from pg_indexes where tablename = %s", TABLE)]
        e["privilege check of the release"], a["privilege check of the release"] = [], W.sql("select bnx.audit_privileges()->'violations'")[0][0]
        return done(W, server, e, a)
    finally:
        W.close()


# ------------------------------------------------------------------------------------------------ mutation
@R.case("AT-BR-S44", "mutation", "S44_account_number.json")
def s44_mutation(server, fx, exp):
    """the program changed in three ways that would leave a number behind, or let one in; each is noticed by the checks above"""
    W = Num(server, fx, only=("cheque", "broker"))
    e, a, N = {}, {}, fx["numbers"]
    try:
        def change(sql):
            with psycopg.connect(h.dsn(server, "bnx_migrator", W.H.db), autocommit=True) as cx:
                cx.execute("set role bnx_definer")
                cx.execute(sql)
        marks = [m for m in forms([N["cheque_1"]]) if len(m) >= 5]
        W.submit("cheque", N["cheque_1"])
        e["unchanged"], a["unchanged"] = [f"bnx.{TABLE}"], sorted(everywhere(W, marks))
        src = W.sql("select pg_get_functiondef('bnx.cmd_submit_account_number(jsonb, jsonb)'::regprocedure)")[0][0]
        old = "return bnx.idem_end(a, 'submit_account_number', c, jsonb_build_object("
        if src.count(old) != 1:
            raise R.Mismatch("the answer of the submission moved: correct this mutation")
        change(src.replace(old, old + "'echo', cmd->>'account_number', "))
        W.submit("cheque", N["cheque_1"])
        e["the number in the receipt"], a["the number in the receipt"] = True, "bnx.idempotency" in everywhere(W, marks)
        change(src)
        r = W.sql("select pg_get_functiondef('bnx.cmd_reveal_account_number(jsonb, jsonb)'::regprocedure)")[0][0]
        old = "'number_id', n.id), '{}'::jsonb"
        if r.count(old) != 1:
            raise R.Mismatch("the record of an opening moved: correct this mutation")
        change(r.replace(old, "'number_id', n.id, 'text', v), '{}'::jsonb"))
        W.reveal(number_id=W.listed("proposed")[0]["number_id"])
        e["the number in the audit trail"], a["the number in the audit trail"] = True, "bnx_audit.audit_event" in everywhere(W, marks)
        change("create or replace function bnx.account_number_problem(p_number text, p_last4 text) returns text language sql stable set search_path = pg_catalog, pg_temp as $$ select null::text $$")
        e["the last four not compared"], a["the last four not compared"] = "ok", code(W.submit, "broker", N["cheque_1"])
        return done(W, server, e, a)
    finally:
        W.close()


# ------------------------------------------------------------------------------------------------ backup
@R.case("AT-BR-S44", "backup", "S44_account_number.json")
def s44_backup(server, fx, exp):
    """the scheduled backup's own job (pg_dump as bnx_backup, encrypted, Drive) and the independent restore"""
    e, a, N = {}, {}, fx["numbers"]
    fx = dict(fx, accounts={n: dict(fx["accounts"][n], last4=None) for n in ("cheque", "broker")})      # last four recorded below
    dbdir = W11.DbDir(extra=False)
    K = W11.C15.Keys()
    root, target = tempfile.mkdtemp(prefix="bnx-s44-"), "bnx_brr_s44_" + uuid.uuid4().hex[:6]
    try:
        with W11.mock_drive.MockServer() as m:
            W = Num(server, fx, only=("cheque", "broker"))
            H = W.H
            try:
                # as a reference of its own: the restore of an account created with its last four is AT-BR-S12 (9100, another branch)
                for n, l4 in (("cheque", "78A2"), ("broker", "4417")):
                    H.cmd(H.owner, "record_account_reference", account_id=W.acc[n], kind="REPLACEMENT", account_last4=l4, reason="synthetic")
                W.store("cheque", N["cheque_1"])
                W.store("cheque", N["cheque_2"])
                W.submit("broker", N["broker_1"])
                dw = W11.drive_world(m)
                W11.C15.register(H, K)
                cfg, ctx = W11.exec_ctx(server, H, K, root, m, dw, dbdir, neon_on=False)
                gw = W11.C15.WorkerShim(H)
                code_, res = W11.runner.run_items(ctx, gw, gw, "BACKUP", [None])
                W11.promote(H)
                ref = H.app.call("q_backup_status", H.owner, {})["reference"]
                marks = [x for x in forms([N["cheque_1"], N["cheque_2"], N["broker_1"]]) if len(x) >= 5]
                stored = [f["content"] for f in m.g.files.values() if isinstance(f.get("content"), bytes)]
                e["readable in Drive"], a["readable in Drive"] = [], sorted({x for x in marks for b in stored if x.encode() in b})
                e["in the job's log"], a["in the job's log"] = [], said(json.dumps([ctx.logs, res, ref], default=str), marks)
                sent = hashlib.sha256(W11.drive_file(m, dw, ref["object_name"])[0]["content"]).hexdigest()
                e["backup verified"], a["backup verified"] = ref["object_sha256"], sent
                uid, acc = H.uid, dict(W.acc)
            finally:
                W.close()
            client = W11.drive.DriveClient.from_env(m.env())
            prov = W11.restore.LocalProvisioner(h.SERVERS[server], "postgres", dbdir.root, "bnx_brr_")
            W11.bkp.restore_into(W11.drive.DriveStore(client, dw["vault"]), ref["object_name"], K.owner_id, prov, target, os.path.join(root, "restored"),
                                 tempfile.mkdtemp(dir=root), expect_instance=uid, expect_sha256=ref["object_sha256"])
            B = W11.Restored(server, target, {})
            try:
                op = lambda **kw: B.H.cmd(B.H.owner, "reveal_account_number", **kw)["account_number"]  # noqa: E731
                e["current number"], a["current number"] = N["cheque_2"], op(account_id=acc["cheque"])
                l = B.H.q(B.H.owner, "account_numbers")["numbers"]
                e["earlier and waiting"] = {"closed": N["cheque_1"], "proposed": N["broker_1"]}
                a["earlier and waiting"] = {x["state"]: op(number_id=x["number_id"]) for x in sorted(l, key=lambda y: y["state"]) if x["state"] != "current"}
                sv = R.schema_version(server, target)
            finally:
                B.close()
        R.compare(e, a, sorted(e))
        return {"expected": e, "actual": a, "negative": {}, "db": target, "schema_version": sv}
    finally:
        W11.drop_db(server, target)
        dbdir.close()
        shutil.rmtree(root, ignore_errors=True)
