# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP10 cases: federation and AI consent subsets. AT-BR-S15 (BR-INST-1, BR-INST-2, BR-MEM-4, finding V4-01): two synthetic
instances register each other, grant account-currencies and answer signed queries; the federated view shows each instance
with its own ledger version, dates and FX, pairs the transfer legs as probable and counts them as internal only after the
Owner confirms; a missing grant, a missing leg and an unreachable peer give a partial view with nothing inferred; no query
changes either ledger. Then an AI connection consented to one currency of a two-currency account, one taxpayer and one
document class; a token issued by the other instance and a configuration bound to the other instance are refused.
Expected values come only from tests/oracle/br_oracle.py.

The Worker's gateway (apps/worker/src/federation.js) is modelled here in Python with the same steps: the requester signs
the request body with its Ed25519 key; the answering gateway looks the peer up (bnx.fed_peer_key, as bnx_fed_reader),
verifies the signature, calls bnx.fed_query and signs the answer; the requester verifies the answer and its nonce and hands
the verified answers to bnx.wrk_federation_view (as bnx_worker)."""
import base64
import datetime
import hashlib
import json
import os
import uuid
from decimal import Decimal

import psycopg
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

import harness as h
import run_br_acceptance as R
import br_cases_wp2 as W2
import br_cases_wp6 as W6
import run_s4_core1 as C1
import run_s4_core3 as C3


def b64u(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def unb64u(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def code_of(fn, *a, **kw):
    """The Balnexa error code a call raises (the exception's primary message), or 'ok'."""
    try:
        fn(*a, **kw)
    except psycopg.Error as e:
        return (e.diag.message_primary or str(e)).split()[0]
    return "ok"


def privilege_refused(fn, *a):
    try:
        fn(*a)
    except psycopg.errors.InsufficientPrivilege:
        return True
    return False


class Instance:
    """One synthetic Balnexa instance with its accounts, its federation key (installer step) and its gateway."""

    def __init__(self, server, name, spec):
        self.name, self.server = name, server
        self.db = "bnx_br_" + uuid.uuid4().hex[:8]
        H = C1.v2_household(server, self.db, spec["project"])
        C1.installer_sql(server, self.db, "select bnx.install_activate_config(1, %s, %s::jsonb)", (C1.DIGEST, C1.env(H, C1.MODULES)))
        H.s4_config, H.s4_registry, H._inst, H.br_db, H.acs, H.cats = True, True, {}, self.db, {}, {}
        self.H = H
        for n, a in sorted(spec["accounts"].items()):
            r = H.cmd(H.owner, "create_account", kind=a["kind"], **H.inst(a["institution"]), label=f"Synthetic {n}", currencies=[a["currency"]])
            H.acs[n] = dict(r["account_currencies"][0], kind=a["kind"])
        self.key = Ed25519PrivateKey.generate()
        raw = self.key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        self.public_key, self.key_sha256 = b64u(raw), hashlib.sha256(raw).hexdigest()
        C1.installer_sql(server, self.db, "select bnx.install_federation_key(%s)", (self.public_key,))
        self.uid, self.project, self.origin = H.uid, spec["project"], f"https://{name.lower()}.synthetic.example"
        self.fed = psycopg.connect(h.dsn(server, "postgres", self.db), autocommit=True)
        self.fed.execute("set role bnx_fed_reader")         # NOLOGIN until EXT-FED: the gateway's database role
        self.peer_ids = {}

    def close(self):
        self.fed.close()
        self.H.close()

    def ledger(self):
        with psycopg.connect(h.dsn(self.server, "postgres", self.db), autocommit=True) as cx:
            return cx.execute("select bnx.ledger_fingerprint(), (select version from bnx.ledger_state)").fetchone()

    # ---------------------------------------------------------------- answering side (POST /fed/v1/query)
    def serve(self, body, key_hdr, sig_hdr):
        """(http status, answer bytes, answer signature) the gateway returns for one signed request."""
        try:
            req = json.loads(body)
        except ValueError:
            return 400, b'{"error":"VALIDATION_FAILED"}', None
        pk = self.fed.execute("select bnx.fed_peer_key(%s)", (str(req.get("from")),)).fetchone()[0]
        if pk is None:
            return 403, b'{"error":"FED_PEER_UNKNOWN"}', None
        if pk["key_sha256"] != key_hdr:
            return 403, b'{"error":"FED_KEY_MISMATCH"}', None
        try:
            Ed25519PublicKey.from_public_bytes(unb64u(pk["public_key"])).verify(unb64u(sig_hdr), body)
        except (InvalidSignature, ValueError):
            return 401, b'{"error":"BAD_SIGNATURE"}', None
        try:
            r = self.fed.execute("select bnx.fed_query(%s::jsonb, %s)", (body.decode(), key_hdr)).fetchone()[0]
        except psycopg.Error as e:
            return 403, json.dumps({"error": (e.diag.message_primary or "").split()[0]}).encode(), None
        out = json.dumps(r, separators=(",", ":"), sort_keys=True).encode()
        return 200, out, b64u(self.key.sign(out))

    # ---------------------------------------------------------------- asking side (the Worker's view path)
    def request(self, peer_uid, q, nonce=None, ts=None):
        req = {"v": 1, "from": self.uid, "to": peer_uid, "nonce": nonce or b64u(os.urandom(16)),
               "ts": ts or datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"), **q}
        body = json.dumps(req, separators=(",", ":")).encode()
        return req, body, b64u(self.key.sign(body))

    def fetch(self, peer, q, net, unreachable=(), tamper=None):
        uid = peer["instance_uid"]
        if uid in unreachable or uid not in net:
            return {"instance_uid": uid, "status": "UNREACHABLE"}
        req, body, sig = self.request(uid, q)
        status, ans, asig = net[uid].serve(body, self.key_sha256, sig)
        if status != 200:
            err = json.loads(ans).get("error")
            return {"instance_uid": uid, "status": "DISABLED" if err == "FED_DISABLED" else
                    ("BAD_SIGNATURE" if err == "BAD_SIGNATURE" else "REFUSED"), "error": err}
        if tamper == "bytes":                                  # altered on the way: the signature no longer holds
            ans = ans.replace(b'"closing":"', b'"closing":"1', 1)
        elif tamper == "resign":                               # a peer that signs an answer for another period
            ans = json.dumps(dict(json.loads(ans), as_of="2026-02-28"), separators=(",", ":"), sort_keys=True).encode()
            asig = b64u(net[uid].key.sign(ans))
        try:
            Ed25519PublicKey.from_public_bytes(unb64u(peer["public_key"])).verify(unb64u(asig), ans)
        except (InvalidSignature, ValueError):
            return {"instance_uid": uid, "status": "BAD_SIGNATURE", "error": "BAD_SIGNATURE"}
        r = json.loads(ans)
        if r.get("request_nonce") != req["nonce"]:
            return {"instance_uid": uid, "status": "BAD_SIGNATURE", "error": "NONCE_MISMATCH"}
        return {"instance_uid": uid, "status": "ok", "response": r}

    def view(self, q, net, unreachable=(), tamper=None):
        setup = self.H.q(self.H.owner, "fed_setup")
        peers = [self.fetch(p, q, net, unreachable, tamper) for p in setup["peers"] if p["state"] == "active"]
        return self.H.worker.call("wrk_federation_view", self.H.owner, q, peers)


def _rate(x):
    return None if x is None else f"{Decimal(x).normalize():f}"


def project(v, at, names):
    """The oracle's projection of one federated view (names: instance uid, account-currency id and leg item id -> name)."""
    out = {"status": {}, "partial": v["partial"], "warnings": sorted(v["warnings"]), "balances": {}, "fx": {}}
    for i in v["instances"]:
        n = names[i["instance_uid"]]
        if i["role"] == "peer":
            out["status"][n] = i["status"]
        if i["status"] != "ok":
            continue
        out["balances"][n] = {names[a["account_currency_id"]]: {"opening": a["opening"], "closing": a["closing"]} for a in i["accounts"]}
        if n != at:
            out["fx"][n] = {names[a["account_currency_id"]]: f"{_rate(a['fx']['rate'])}|{a['fx']['quality']}|{a['fx']['rate_date']}"
                            for a in i["accounts"]}
    out["totals"] = {t["currency"]: {k: t[k] for k in ("opening", "closing", "external_inflow", "external_outflow", "internal_transfers")}
                     for t in v["totals"]["by_currency"]}
    rp = v["totals"]["reporting"]
    out["reporting"] = {"opening": rp["opening"], "closing": rp["closing"], "complete": rp["complete"]}
    out["pairs"] = sorted(f"{p['state']}:{names[p['local_item_id']]}:{names[p['peer_item_id']]}" for p in v["pairs"])
    out["unmatched"] = sorted(names[u["item_id"]] for u in v["unmatched_legs"])
    return out


def flat(d, prefix=""):
    out = {}
    for k, v in d.items():
        if isinstance(v, dict) and v:
            out.update(flat(v, f"{prefix}{k}."))
        else:
            out[f"{prefix}{k}"] = json.dumps(v, sort_keys=True) if isinstance(v, (dict, list)) else str(v)
    return out


@R.case("AT-BR-S15", "federation_consent", "S15_federation.json")
def s15(server, fx, exp):
    fed = fx["federation"]
    q = {"as_of": fx["as_of"], "date_from": fx["date_from"], "reporting_currency": fx["reporting_currency"]}
    inst = {}
    try:
        for n, spec in sorted(fed["instances"].items()):
            inst[n] = Instance(server, n, spec)
        net = {i.uid: i for i in inst.values()}
        names = {i.uid: n for n, i in inst.items()}
        for n, i in inst.items():
            names.update({a["account_currency_id"]: an for an, a in i.H.acs.items()})
        for x in fed.get("fx_quotes", []):
            H = inst[x["at"]].H
            H.cmd(H.owner, "record_fx_quote", base=x["base"], quote=x["quote"], as_of=x["as_of"], rate=x["rate"], quality="REFERENCE",
                  source=x["source"])
        legs, views, fp_checks, neg = {}, {}, [], {}
        for s in fed["steps"]:
            me = inst[s["at"]]; H = me.H
            if s["do"] == "event" and s["type"] == "opening":
                W2.apply(H, s)
            elif s["do"] == "event":                           # a transfer leg to or from another instance: Unresolved Funds
                a = H.acs[s["account"]]
                amt = -Decimal(s["amount"]) if s["type"] == "leg_out" else Decimal(s["amount"])
                r = H.cmd(H.owner, "open_unresolved", account_currency_id=a["account_currency_id"], amount=f"{amt:.2f}",
                          transaction_date=s["date"], description="Synthetic transfer between instances")
                legs[s["name"]] = r["clearing_item_id"]; names[r["clearing_item_id"]] = s["name"]
            elif s["do"] == "register":
                p = inst[s["peer"]]
                r = H.cmd(H.owner, "fed_register_peer", instance_uid=p.uid, public_key=p.public_key, gateway_origin=p.origin,
                          project_id=p.project, label=f"Synthetic instance {p.name}")
                me.peer_ids[s["peer"]] = r["peer_id"]
            elif s["do"] == "grant":
                H.cmd(H.owner, "fed_grant", peer_id=me.peer_ids[s["peer"]],
                      account_currency_ids=[H.acs[a]["account_currency_id"] for a in s["accounts"]])
            elif s["do"] == "confirm":                         # the Owner confirms the probable pair the view proposed
                pr = next(p for p in views["V3_probable"]["pairs"] if p["state"] == "probable" and p["local_item_id"] == legs[s["local"]])
                body = dict(peer_id=pr["peer_id"], local_item_id=pr["local_item_id"], peer_item_id=pr["peer_item_id"],
                            peer_date=pr["peer_date"], currency=pr["currency"], amount=pr["amount"])
                neg["confirm: amount differs from the leg"] = code_of(H.cmd, H.owner, "fed_confirm_pair", **dict(body, amount="199.00"))
                neg["confirm: member, not Owner"] = code_of(H.cmd, H.member, "fed_confirm_pair", **body)
                H.cmd(H.owner, "fed_confirm_pair", **body)
                neg["confirm: same pair again"] = code_of(H.cmd, H.owner, "fed_confirm_pair", **body)
            elif s["do"] == "view":
                before = {n: i.ledger() for n, i in inst.items()}
                views[s["name"]] = me.view(q, net, unreachable={inst[u].uid for u in s.get("unreachable", [])})
                after = {n: i.ledger() for n, i in inst.items()}
                fp_checks.append((s["name"], before == after))
        act = {k: project(v, next(s["at"] for s in fed["steps"] if s.get("name") == k), names) for k, v in views.items()}

        # peer versions, dates and FX as the peer stated them (V4 at A: B answered at its own current ledger version)
        v4b = next(i for i in views["V4_confirmed"]["instances"] if i["instance_uid"] == inst["B"].uid)
        peer_meta = {"ledger_version": v4b["ledger_version"] == inst["B"].ledger()[1], "as_of": v4b["as_of"] == fx["as_of"],
                     "date_from": v4b["date_from"] == fx["date_from"], "generated_at": bool(v4b.get("generated_at")),
                     "own_version": views["V4_confirmed"]["ledger_version"] == inst["A"].ledger()[1]}
        if not all(peer_meta.values()):
            raise R.Mismatch(f"peer version, dates or own version not as stated: {peer_meta}")
        if not all(ok for _, ok in fp_checks):
            raise R.Mismatch(f"a federated view changed a ledger: {fp_checks}")

        # refusals at the answering side (database and gateway) and access to the view
        A, B = inst["A"], inst["B"]
        def fq(body, key):                                     # noqa: E306
            return B.fed.execute("select bnx.fed_query(%s::jsonb, %s)", (json.dumps(body), key)).fetchone()[0]
        req, _, _ = A.request(B.uid, q)
        fq(req, A.key_sha256)
        neg["fed_query: same nonce again"] = code_of(fq, req, A.key_sha256)
        neg["fed_query: stale timestamp"] = code_of(fq, A.request(B.uid, q, ts=(datetime.datetime.now(datetime.timezone.utc)
                                                                                - datetime.timedelta(minutes=10)).isoformat())[0], A.key_sha256)
        neg["fed_query: addressed to another instance"] = code_of(fq, A.request(str(uuid.uuid4()), q)[0], A.key_sha256)
        neg["fed_query: unknown instance"] = code_of(fq, dict(A.request(B.uid, q)[0], **{"from": str(uuid.uuid4())}), A.key_sha256)
        neg["fed_query: key not the registered one"] = code_of(fq, A.request(B.uid, q)[0], "0" * 64)
        _, body, _ = A.request(B.uid, q)
        neg["gateway: signature by another key"] = B.serve(body, A.key_sha256, b64u(Ed25519PrivateKey.generate().sign(body)))[0]
        neg["bnx_app may not run fed_query"] = privilege_refused(A.H.app.call, "fed_query", req, A.key_sha256)
        neg["bnx_fed_reader may not run q_balances"] = privilege_refused(
            lambda: B.fed.execute("select bnx.q_balances(%s::jsonb, '{}'::jsonb)", (json.dumps(B.H.owner),)))
        tb = A.view(q, net, tamper="bytes")
        neg["answer altered after signing"] = (next(i["status"] for i in tb["instances"] if i["instance_uid"] == B.uid), tb["partial"])
        tr = A.view(q, net, tamper="resign")
        neg["signed answer for another period"] = (next(i["status"] for i in tr["instances"] if i["instance_uid"] == B.uid), tr["partial"])
        app = A.H.q(A.H.owner, "federation_view", **q)
        neg["app query without the Worker"] = (next(i["status"] for i in app["instances"] if i["instance_uid"] == B.uid), app["partial"])
        neg["member asks for the federated view"] = code_of(A.H.q, A.H.member, "federation_view", **q)
        want_neg = {"confirm: amount differs from the leg": "VALIDATION_FAILED", "confirm: member, not Owner": "FORBIDDEN_ROLE",
                    "confirm: same pair again": "PAIR_EXISTS", "fed_query: same nonce again": "FED_REPLAY",
                    "fed_query: stale timestamp": "FED_STALE", "fed_query: addressed to another instance": "FED_INSTANCE_MISMATCH",
                    "fed_query: unknown instance": "FED_PEER_UNKNOWN", "fed_query: key not the registered one": "FED_KEY_MISMATCH",
                    "gateway: signature by another key": 401, "bnx_app may not run fed_query": True,
                    "bnx_fed_reader may not run q_balances": True, "answer altered after signing": ("BAD_SIGNATURE", True),
                    "signed answer for another period": ("MISMATCH", True), "app query without the Worker": ("NOT_FETCHED", True),
                    "member asks for the federated view": "FORBIDDEN_ROLE"}

        # AI consent subset at A: one currency of a two-currency account, one taxpayer, one document class
        c = fed["consent"]; H = A.H
        r = H.cmd(H.owner, "create_account", kind="bank_deposit", **H.inst(c["institution"]), label=f"Synthetic {c['account']}",
                  currencies=c["currencies"])
        acs2 = {x["currency"]: x for x in r["account_currencies"]}
        for cur, amt in sorted(c["openings"].items()):
            H.cmd(H.owner, "set_opening", account_currency_id=acs2[cur]["account_currency_id"], anchor_date=c["opening_date"], amount=amt)
        party = {p: H.cmd(H.owner, "create_party", kind="person", display_name=p)["party_id"] for p in c["taxpayers"]}
        names.update({x["account_currency_id"]: f"{c['account']}.{cur}" for cur, x in acs2.items()})
        _, ai = W6.tax_ai(H, [acs2[c["consented_currency"]]["account_currency_id"]], [party[p] for p in c["consented_taxpayers"]],
                          c["consented_classes"])
        bal = H.q(ai, "balances", as_of=fx["as_of"], account_currency_ids=[x["account_currency_id"] for x in acs2.values()])["balances"]
        bal_all = H.q(ai, "balances", as_of=fx["as_of"])["balances"]
        denied_tp = next(p for p in c["taxpayers"] if p not in c["consented_taxpayers"])
        consent = {"visible_balances": {names[b["account_currency_id"]]: f"{Decimal(b['amount']):.2f}" for b in bal},
                   "denied": {"taxpayer": code_of(H.q, ai, "tax_documents", taxpayer_party_id=party[denied_tp]),
                              "document_class": code_of(H.q, ai, "tax_documents", doc_class=c["denied_class"])}}
        neg["AI: every visible balance is the consented one"] = sorted(names[b["account_currency_id"]] for b in bal_all)
        neg["AI: consented taxpayer and class answer"] = code_of(H.q, ai, "tax_documents", taxpayer_party_id=party[c["consented_taxpayers"][0]],
                                                                 doc_class=c["consented_classes"][0])
        neg["AI asks for the federated view"] = code_of(H.q, ai, "federation_view", **q)
        want_neg.update({"AI: every visible balance is the consented one": [f"{c['account']}.{c['consented_currency']}"],
                         "AI: consented taxpayer and class answer": "ok", "AI asks for the federated view": "FORBIDDEN_CHANNEL"})
        # a token B issued, presented at A; a configuration bound to B's instance, activated at A
        C3.client(B.H, cid="host-t")
        rb, vb = C3.consent(B.H, ["finance.read"], acs=[B.H.acs["B1"]["account_currency_id"]], cid="host-t")
        tok_b = {"kind": "bearer", "secret": C3.token(B.H, rb, vb, cid="host-t")["access_token"]}
        consent["foreign_token"] = code_of(H.q, tok_b, "balances", as_of=fx["as_of"])
        neg["B's token at B"] = len(B.H.q(tok_b, "balances", as_of=fx["as_of"])["balances"])
        digest = "8" * 64
        cv = H.cmd(H.owner, "prepare_config_draft", config_sha256=digest, schema="ai-entry/2.1", modules=C1.MODULES)["config_version"]
        H.cmd(H.owner, "accept_instance_config", config_version=cv, config_sha256=digest, modules=C1.MODULES)
        consent["instance_binding"] = code_of(C1.installer_sql, server, A.db, "select bnx.install_activate_config(%s, %s, %s::jsonb)",
                                              (cv, digest, json.dumps({"project_id": A.project, "instance_uid": B.uid, "modules": C1.MODULES})))
        neg["configuration bound to B's project and instance"] = code_of(
            C1.installer_sql, server, A.db, "select bnx.install_activate_config(%s, %s, %s::jsonb)",
            (cv, digest, json.dumps({"project_id": B.project, "instance_uid": B.uid, "modules": C1.MODULES})))
        want_neg.update({"B's token at B": 1, "configuration bound to B's project and instance": "BNX_BINDING_MISMATCH"})

        # Owner ends the peer: B's next request is refused and A's grants to B are revoked
        H.cmd(H.owner, "fed_end_peer", peer_id=A.peer_ids["B"])
        _, body, sig = B.request(A.uid, q)
        neg["after the Owner ended the peer"] = A.serve(body, B.key_sha256, sig)[0]
        neg["grants after the peer ended"] = next(p["granted"] for p in H.q(H.owner, "fed_setup")["peers"] if p["peer_id"] == A.peer_ids["B"])
        want_neg.update({"after the Owner ended the peer": 403, "grants after the peer ended": []})

        bad = [f"{k}: expected {w!r} actual {neg.get(k)!r}" for k, w in want_neg.items()
               if (list(neg.get(k)) if isinstance(neg.get(k), tuple) else neg.get(k)) != (list(w) if isinstance(w, tuple) else w)]
        if bad:
            raise R.Mismatch("negative assertions: " + "; ".join(bad))
        e = flat({"views": exp["federation"]["views"], "consent": exp["federation"]["consent"]})
        a = flat({"views": act, "consent": consent})
        keys = sorted(e)
        diffs = [k for k in keys if e[k] != a.get(k)]
        extra = sorted(k for k in a if k not in e)
        if diffs or extra:
            raise R.Mismatch("; ".join([f"{k}: expected {e[k]} actual {a.get(k)}" for k in diffs[:12]] +
                                       [f"unexpected {k} = {a[k]}" for k in extra[:6]]))
        return {"expected": e, "actual": {k: a[k] for k in keys}, "negative": {k: str(v) for k, v in neg.items()},
                "db": [i.db for i in inst.values()], "schema_version": R.schema_version(server, A.db)}
    finally:
        for i in inst.values():
            i.close()
