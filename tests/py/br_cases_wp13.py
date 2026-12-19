# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP13 part 1 (BR V2.1 §3.1A, §8.2): database invariants AT-BR-INT-1, -2, -3, -7, -8.

Identities. The runtime path is a command or query run as bnx_app with a real session (the Gateway's identity). The runtime
roles hold no table privilege, so a direct write by them is refused with 42501; that refusal is asserted. The "definer probe"
path (bnx_migrator -> SET ROLE bnx_definer, the owner of the tables) models a defective future SECURITY DEFINER function that
writes tables directly: it is the identity the database constraints must stop. postgres (superuser) is used only to create
test databases, for fault injection (pg_terminate_backend) and for the audit-chain tamper of AT-BR-INT-8 (a superuser is
the attacker the external verifier exists for).

Expected values. Balances and totals come only from tests/oracle/br_oracle.py over the committed fixtures (1.24 adds
corrections and the ownership history); the pinned error classes, timings and outcomes are the BR literals in each
fixture's expect block. Synthetic data only."""
import concurrent.futures as cf
import hashlib
import json
import os
import re
import subprocess
import sys
import threading
import uuid
from decimal import Decimal

import psycopg

import harness as h
import fixture as F
import run_br_acceptance as R
import br_cases_wp2 as W2
import br_cases_wp12 as W12

TS = h.ROOT
ROOT = h.ROOT


# ------------------------------------------------------------------------------------------------------------- helpers
def err(fn, code, *a, **kw):
    """The call must fail with a message containing code; returns the first token of the message."""
    try:
        fn(*a, **kw)
    except psycopg.Error as e:
        m = e.diag.message_primary or str(e)
        if code not in m:
            raise R.Mismatch(f"expected {code}, got {e.sqlstate} {m[:120]}")
        return m.split(":")[0][:60]
    raise R.Mismatch(f"expected {code}, the call succeeded")


def probe(H, stmts):
    """Runs the statements in one transaction as a definer function would and reports where it stopped: the offending
    statement (an immediate check), COMMIT (a deferred check), or nowhere (committed)."""
    cx = H.definer()
    try:
        for i, (s, p) in enumerate(stmts):
            try:
                cx.execute(s, p)
            except psycopg.Error as e:
                return {"timing": "statement", "at": i, "sqlstate": e.sqlstate, "message": (e.diag.message_primary or "")[:120]}
        try:
            cx.commit()
        except psycopg.Error as e:
            return {"timing": "commit", "sqlstate": e.sqlstate, "message": (e.diag.message_primary or "")[:120]}
        return {"timing": "committed"}
    finally:
        cx.close()


def je_sql():
    return ("insert into bnx.journal_entry(id, economic_type, transaction_date, posting_date, posting_date_status, description, "
            "ledger_version, origin_channel, created_by_member, confirmed_by_member) values (%s, 'consumption_expense', %s, %s, "
            "'estimated', 'Synthetic probe', bnx.next_version(), 'pwa', %s, %s)")


JL_SQL = "insert into bnx.journal_line(id, journal_id, ledger_account_id, currency, amount) values (gen_random_uuid(), %s, %s, %s, %s)"


def journal(H, lines, date="2026-02-01", jid=None):
    j = jid or str(uuid.uuid4())
    return j, [(je_sql(), (j, date, date, H.owner_id, H.owner_id))] + [(JL_SQL, (j, la, c, a)) for la, c, a in lines]


def counts(H):
    """Ledger version and the rows every command writes (journals, lines, audit, idempotency, outbox, statements)."""
    with H.definer() as cx:
        return list(cx.execute(
            "select (select version from bnx.ledger_state), (select count(*) from bnx.journal_entry), (select count(*) from bnx.journal_line), "
            "(select count(*) from bnx_audit.audit_event), (select count(*) from bnx.idempotency), (select count(*) from bnx.outbox), "
            "(select count(*) from bnx.statement), (select count(*) from bnx.source_txn), (select count(*) from bnx.clearing_item)").fetchone())


def ledger_keys(exp, accounts, curs, extra=("assets", "liabilities", "known_net", "consumption", "income")):
    e = W2.flat(exp)
    keys = [f"balances.{a}" for a in accounts] + [f"by_currency.{c}.{k}" for c in curs for k in extra]
    return {k: e[k] for k in keys}


def runtime_denied(H, stmts):
    """Direct writes by the Gateway's runtime role: each must be refused for lack of privilege (42501)."""
    out = {}
    for name, (s, p) in stmts.items():
        with psycopg.connect(h.dsn(H.server, "bnx_app", H.db), autocommit=True) as cx:
            try:
                cx.execute(s, p)
                out[name] = "accepted"
            except psycopg.Error as e:
                out[name] = e.sqlstate
    return out


def apply_events(H, fx, skip=lambda e: False):
    ids = {}
    for e in fx["events"]:
        if skip(e):
            continue
        r = W2.apply(H, e)
        if e.get("id"):
            ids[e["id"]] = r["journal_id"]
    return ids


# --------------------------------------------------------------------------------------------------------- AT-BR-INT-1
def int1_world(server, fx):
    H = W2.world(server, fx)
    H.int1 = {"cat": W2.category(H, "expense", "Groceries", "CAD"), "fee_usd": W2.category(H, "expense", "Bank fees", "USD")}
    for e in fx["events"]:
        if e["type"] == "opening":
            W2.apply(H, e)
    with H.definer() as cx:                                        # a document the statement probes can point at
        ev_ = cx.execute("insert into bnx.evidence_object(id, r2_key, size_bytes, integrity_state) values (gen_random_uuid(), "
                         "'orig/' || gen_random_uuid(), 10, 'unverified') returning id").fetchone()[0]
        H.int1["doc"] = cx.execute("insert into bnx.document(id, evidence_object_id, seq, doc_type) values (gen_random_uuid(), %s, 1, "
                                   "'bank_statement') returning id", (ev_,)).fetchone()[0]
        H.int1["account"] = cx.execute("select account_id from bnx.account_currency where id = %s",
                                       (H.acs["A"]["account_currency_id"],)).fetchone()[0]
        cx.commit()
    return H


def int1_probes(H, posted):
    """Each BR-INT-1 violation as the statements a defective definer function would run."""
    A, U, cat, fee = H.acs["A"], H.acs["U"], H.int1["cat"], H.int1["fee_usd"]
    la, acid = A["ledger_account_id"], A["account_currency_id"]
    st = lambda cur, closing="1.00": [("insert into bnx.statement(id, document_id, account_currency_id, currency, closing_balance, "  # noqa: E731
                                       "sign_convention) values (gen_random_uuid(), %s, %s, %s, %s, 'asset_positive')",
                                       (H.int1["doc"], acid, cur, closing))]
    return {
        "header_only": journal(H, [])[1],
        "one_line": journal(H, [(la, "CAD", "-5.00")])[1],
        "same_sign": journal(H, [(la, "CAD", "-5.00"), (cat, "CAD", "-5.00")])[1],
        "unbalanced": journal(H, [(la, "CAD", "-5.00"), (cat, "CAD", "4.99")])[1],
        "cross_currency_zero_sum": journal(H, [(la, "CAD", "-5.00"), (U["ledger_account_id"], "USD", "5.00")])[1],
        "wrong_currency_line": journal(H, [(la, "USD", "-5.00"), (fee, "USD", "5.00")])[1],
        "over_scale_line": journal(H, [(la, "CAD", "-5.001"), (cat, "CAD", "5.001")])[1],
        "over_scale_statement": st("CAD", "1.001"),
        "late_line": [(JL_SQL, (posted, la, "CAD", "-1.00")), (JL_SQL, (posted, cat, "CAD", "1.00"))],
        "statement_currency": st("USD"),
        "source_txn_currency": [("insert into bnx.source_txn(id, account_currency_id, posting_date, amount, currency, canonical_occurrence, "
                                 "source_fingerprint) values (gen_random_uuid(), %s, '2026-02-01', 1, 'USD', 1, '\\x01')", (acid,))],
        "clearing_item_currency": [("insert into bnx.clearing_item(id, account_currency_id, currency, kind, amount, opened_journal) values "
                                    "(gen_random_uuid(), %s, 'USD', 'unclassified_movement', 1, gen_random_uuid())", (acid,))],
        "account_currency_ledger": [("with la as (insert into bnx.ledger_account values (gen_random_uuid(), 'asset', 'USD', 'Synthetic probe') "
                                     "returning id) insert into bnx.account_currency select gen_random_uuid(), %s, 'EUR', id from la",
                                     (H.int1["account"],))]}


def int1_command_lines(H):
    A, U, cat, fee = H.acs["A"], H.acs["U"], H.int1["cat"], H.int1["fee_usd"]
    la = A["ledger_account_id"]
    L = lambda a, c, x: {"ledger_account_id": a, "currency": c, "amount": x}       # noqa: E731
    return {"one_line": [L(la, "CAD", "-5.00")],
            "same_sign": [L(la, "CAD", "-5.00"), L(cat, "CAD", "-5.00")],
            "unbalanced": [L(la, "CAD", "-5.00"), L(cat, "CAD", "4.99")],
            "cross_currency_zero_sum": [L(la, "CAD", "-5.00"), L(U["ledger_account_id"], "USD", "5.00")],
            "wrong_currency_line": [L(la, "USD", "-5.00"), L(fee, "USD", "5.00")],
            "over_scale_line": [L(la, "CAD", "-5.001"), L(cat, "CAD", "5.001")]}


def outcome(p, pin):
    """The observed outcome of a probe in the fixture's terms: timing plus the pinned error when the message carries it."""
    if p["timing"] == "committed":
        return {"timing": "committed"}
    e = pin["error"] if pin and pin["error"] in p["message"] else p["message"].split(":")[0][:60]
    return {"timing": p["timing"], "error": e, "sqlstate": p["sqlstate"]}


@R.case("AT-BR-INT-1", "predicates", "INT1_predicates.json")
def int1_predicates(server, fx, exp):
    """Per predicate: a valid control commits under the runtime identity (commands as bnx_app) and as a definer write; each
    violation is refused with its pinned error class, before commit when the check is immediate and at commit when it is
    deferred; the refused work leaves the ledger and every counter unchanged; the runtime role writes no table directly."""
    pins = fx["expect"]
    H = int1_world(server, fx)
    try:
        # valid controls: the runtime path (commands) and the definer path (one complete journal; matching statement and row)
        for e in fx["events"]:
            if e.get("via") == "command":
                W2.apply(H, e)
        ctl = [e for e in fx["events"] if e.get("via") == "definer_control"][0]
        A, cat = H.acs["A"], H.int1["cat"]
        posted, stmts = journal(H, [(A["ledger_account_id"], "CAD", f"-{ctl['amount']}"), (cat, "CAD", ctl["amount"])], date=ctl["date"])
        controls = {"P1-P5 complete journal": probe(H, stmts)["timing"]}
        controls["P6 statement and source row in the account-currency's currency"] = probe(H, [
            ("insert into bnx.statement(id, document_id, account_currency_id, currency, closing_balance, sign_convention) values "
             "(gen_random_uuid(), %s, %s, 'CAD', 1.00, 'asset_positive')", (H.int1["doc"], A["account_currency_id"])),
            ("insert into bnx.source_txn(id, account_currency_id, posting_date, amount, currency, canonical_occurrence, source_fingerprint) "
             "values (gen_random_uuid(), %s, '2026-02-01', 1, 'CAD', 1, '\\x02')", (A["account_currency_id"],))])["timing"]
        act_controls = {p: (controls["P6 statement and source row in the account-currency's currency"] if p == "P6"
                            else controls["P1-P5 complete journal"]) for p in pins["controls"]}
        c0 = counts(H)
        # violations: definer probes with their timing, then the same violations through the command path
        probes = int1_probes(H, posted)
        act_probes = {n: outcome(probe(H, s), pins["probes"].get(n)) for n, s in probes.items()}
        cmd_lines = int1_command_lines(H)
        act_cmds = {}
        for n, pin in pins["commands"].items():
            try:
                W2.post(H, "consumption_expense", "2026-02-11", cmd_lines[n], "Synthetic refused command")
                act_cmds[n] = "committed"
            except psycopg.Error as e:
                m = e.diag.message_primary or ""
                act_cmds[n] = pin["error"] if pin["error"] in m else m.split(":")[0][:60]
        c1 = counts(H)
        direct = runtime_denied(H, {
            "journal_entry": (je_sql(), (str(uuid.uuid4()), "2026-02-01", "2026-02-01", H.owner_id, H.owner_id)),
            "journal_line": (JL_SQL, (posted, A["ledger_account_id"], "CAD", "-1.00")),
            "statement": ("insert into bnx.statement(id, document_id, account_currency_id, currency, sign_convention) values "
                          "(gen_random_uuid(), %s, %s, 'CAD', 'asset_positive')", (H.int1["doc"], A["account_currency_id"])),
            "source_txn": ("insert into bnx.source_txn(id, account_currency_id, posting_date, amount, currency, canonical_occurrence, "
                           "source_fingerprint) values (gen_random_uuid(), %s, '2026-02-01', 1, 'CAD', 1, '\\x03')", (A["account_currency_id"],)),
            "clearing_item": ("insert into bnx.clearing_item(id, account_currency_id, currency, kind, amount, opened_journal) values "
                              "(gen_random_uuid(), %s, 'CAD', 'unclassified_movement', 1, gen_random_uuid())", (A["account_currency_id"],))})
        with H.definer() as cx:
            priv = cx.execute("select bool_or(has_table_privilege('bnx_app', c.oid, 'INSERT, UPDATE, DELETE')) from pg_class c "
                              "join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'bnx' and c.relname in "
                              "('journal_entry', 'journal_line', 'statement', 'source_txn', 'clearing_item', 'account_currency')").fetchone()[0]
        act = W2.observe(H, fx, "2026-12-31", "2026-01-01")
        want = ledger_keys(exp, ["A", "C", "U"], ["CAD"]) | {"by_currency.USD.assets": W2.flat(exp)["by_currency.USD.assets"]}
        actual = {k: act.get(k) for k in want}
        want_pins = {"controls": pins["controls"], "probes": {n: {k: v for k, v in p.items() if k != "predicate"} for n, p in pins["probes"].items()},
                     "commands": {n: p["error"] for n, p in pins["commands"].items()}, "unchanged_counters": True,
                     "runtime_direct_write": {k: pins["runtime_direct_write"] for k in direct}, "runtime_table_privilege": False}
        got_pins = {"controls": act_controls, "probes": act_probes, "commands": act_cmds, "unchanged_counters": c0 == c1,
                    "runtime_direct_write": direct, "runtime_table_privilege": bool(priv)}
        R.compare(want, actual, list(want))
        if got_pins != want_pins:
            raise R.Mismatch(f"pinned outcomes differ: expected {json.dumps(want_pins)[:1500]} actual {json.dumps(got_pins)[:1500]}")
        return {"expected": {"ledger": want, **want_pins}, "actual": {"ledger": actual, **got_pins, "counters": [c0, c1]},
                "negative": {"probes": len(act_probes), "commands": len(act_cmds), "direct writes": len(direct)},
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-INT-1", "mutation", "INT1_predicates.json")
def int1_mutation(server, fx, exp):
    """The probes discriminate: with each guard removed in turn (a fresh database), the probe that pins it no longer gives
    the pinned outcome. Without this, a probe that never reached its constraint would pass silently."""
    pins = fx["expect"]
    H = int1_world(server, fx)
    try:
        A, cat = H.acs["A"], H.int1["cat"]
        posted, stmts = journal(H, [(A["ledger_account_id"], "CAD", "-1.00"), (cat, "CAD", "1.00")])
        if probe(H, stmts)["timing"] != "committed":
            raise R.Mismatch("control journal refused")
        ddl = {"drop t_journal_complete_header": "drop trigger t_journal_complete_header on bnx.journal_entry",
               "drop journal_line_ledger_currency_fk": "alter table bnx.journal_line drop constraint journal_line_ledger_currency_fk",
               "drop t_journal_complete_line": "drop trigger t_journal_complete_line on bnx.journal_line",
               "drop t_line_same_txn": "drop trigger t_line_same_txn on bnx.journal_line",
               "drop statement_account_currency_fk": "alter table bnx.statement drop constraint statement_account_currency_fk"}
        act, want = {}, {}
        for name, m in pins["mutants"].items():
            with H.definer() as cx:
                cx.execute(ddl[name]); cx.commit()
            p = probe(H, int1_probes(H, posted)[m["probe"]])
            act[name] = "committed" if p["timing"] == "committed" else f"{p['timing']}:{p['message'].split(':')[0]}"
            want[name] = m["outcome"]
            unmutated = pins["probes"][m["probe"]]
            if act[name] == f"{unmutated['timing']}:{unmutated['error']}":
                raise R.Mismatch(f"{name}: the probe {m['probe']} did not notice the mutant")
        R.compare(want, act, list(want))
        return {"expected": want, "actual": act, "negative": {"mutants": len(act)}, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


# --------------------------------------------------------------------------------------------------------- AT-BR-INT-2
def journal_hash(H, jid):
    """SHA-256 of the journal's stored rows (header and lines, canonical JSON): the content a correction must not touch."""
    with H.definer() as cx:
        e = cx.execute("select to_jsonb(j) from bnx.journal_entry j where id = %s", (jid,)).fetchone()[0]
        ls = [r[0] for r in cx.execute("select to_jsonb(l) from bnx.journal_line l where journal_id = %s order by id", (jid,))]
    return hashlib.sha256(json.dumps([e, ls], sort_keys=True, default=str).encode()).hexdigest()


def audit_row(H, version):
    with H.definer() as cx:
        r = cx.execute("select seq, encode(hash, 'hex') from bnx_audit.audit_event where ledger_version = %s and command = 'post_transaction'",
                       (version,)).fetchone()
    return list(r) if r else None


@R.case("AT-BR-INT-2", "corrections", "INT2_corrections.json")
def int2_corrections(server, fx, exp):
    """A posted journal accepts no further line, update or delete (also from a definer write); the runtime role writes no
    table. An authorized correction appends a reversal and a replacement linked to the original; the original journal's
    rows and its audit entry keep their hash; only the expected economic projection changes (oracle, before and after)."""
    pins = fx["expect"]
    H = W2.world(server, fx)
    try:
        corr = [e for e in fx["events"] if e["type"] == "correct"][0]
        ids = apply_events(H, fx, skip=lambda e: e["type"] == "correct")
        j = ids[corr["target"]]
        before = W2.observe(H, fx, "2026-12-31", "2026-01-01")
        with H.definer() as cx:
            jver = cx.execute("select ledger_version from bnx.journal_entry where id = %s", (j,)).fetchone()[0]
        h0, a0 = journal_hash(H, j), audit_row(H, jver)
        la = H.acs[corr["replacement"]["card"]]["ledger_account_id"]
        cat = W2.category(H, "expense", corr["replacement"]["category"], "CAD")
        c0 = counts(H)
        direct = {}
        for name, stmts in {"insert line into posted journal": [(JL_SQL, (j, la, "CAD", "-1.00")), (JL_SQL, (j, cat, "CAD", "1.00"))],
                            "update journal_line": [("update bnx.journal_line set amount = -amount where journal_id = %s", (j,))],
                            "delete journal_line": [("delete from bnx.journal_line where journal_id = %s", (j,))],
                            "update journal_entry": [("update bnx.journal_entry set description = 'Synthetic rewrite' where id = %s", (j,))],
                            "delete journal_entry": [("delete from bnx.journal_entry where id = %s", (j,))]}.items():
            p = probe(H, stmts)
            direct[name] = "committed" if p["timing"] == "committed" else p["message"].split(":")[0]
        rt = runtime_denied(H, {"runtime role insert": (JL_SQL, (j, la, "CAD", "-1.00")),
                                "runtime role update": ("update bnx.journal_line set amount = 0 where journal_id = %s", (j,)),
                                "runtime role delete": ("delete from bnx.journal_line where journal_id = %s", (j,))})
        if counts(H) != c0 or journal_hash(H, j) != h0:
            raise R.Mismatch("a refused write changed the ledger")
        rep = corr["replacement"]
        r = H.cmd(H.owner, "correct_transaction", journal_id=j, reason=corr["reason"],
                  replacement={"transaction_date": rep["date"], "description": "Synthetic corrected purchase",
                               "lines": [W2.line(H, cat, "CAD", rep["amount"]), W2.line(H, la, "CAD", -Decimal(rep["amount"]))]})
        with H.definer() as cx:
            link = cx.execute("select reversal_journal_id, replacement_journal_id, reason from bnx.journal_correction where original_journal_id = %s",
                              (j,)).fetchone()
            types = dict(cx.execute("select id, economic_type::text from bnx.journal_entry where id in (%s, %s)", (link[0], link[1])).fetchall())
            lines_of = lambda jid, sign: sorted((str(a), str(sign * x)) for a, x in cx.execute(  # noqa: E731
                "select ledger_account_id, amount from bnx.journal_line where journal_id = %s", (jid,)).fetchall())
            mirror = lines_of(j, 1) == lines_of(link[0], -1)
            chain = cx.execute("select bnx.audit_verify()").fetchone()[0]
        for name, stmts in {"update journal_correction": [("update bnx.journal_correction set reason = 'x' where original_journal_id = %s", (j,))],
                            "delete journal_correction": [("delete from bnx.journal_correction where original_journal_id = %s", (j,))]}.items():
            p = probe(H, stmts)
            direct[name] = "committed" if p["timing"] == "committed" else p["message"].split(":")[0]
        again = err(H.cmd, "ALREADY_CORRECTED", H.owner, "correct_transaction", journal_id=j, reason="Synthetic second correction",
                    replacement={"transaction_date": rep["date"], "description": "x",
                                 "lines": [W2.line(H, cat, "CAD", "1.00"), W2.line(H, la, "CAD", "-1.00")]})
        after = W2.observe(H, fx, "2026-12-31", "2026-01-01")
        # oracle: projection before (checkpoint) and after the correction; the changed keys must be the same set
        e_before = {f"balances.{k}": v for k, v in exp["steps"]["before"]["balances"].items()}
        for cur, t in exp["steps"]["before"]["by_currency"].items():
            e_before.update({f"by_currency.{cur}.{k}": v for k, v in t.items()})
        want = ledger_keys(exp, ["A", "C", "U"], ["CAD"])
        keys = list(want)
        changed_exp = sorted(k for k in keys if e_before[k] != want[k])
        changed_act = sorted(k for k in keys if str(before.get(k)) != str(after.get(k)))
        actual = {k: after.get(k) for k in keys}
        R.compare(want, actual, keys)
        got = {"direct": direct | rt, "original_hash_kept": journal_hash(H, j) == h0, "original_audit_kept": audit_row(H, jver) == a0,
               "linked": bool(link and link[0] and str(link[1]) == str(r["replacement_journal_id"])), "reversal_mirrors_original": mirror,
               "types": {"reversal_type": types.get(link[0]), "replacement_type": types.get(link[1])}, "audit_chain_breaks": chain,
               "second correction of the same journal": again, "changed_keys": changed_act}
        want_b = {"direct": pins["direct"], "original_hash_kept": True, "original_audit_kept": True, "linked": True,
                  "reversal_mirrors_original": True, "types": {k: v for k, v in pins["correction"].items() if k.endswith("_type")},
                  "audit_chain_breaks": 0, "second correction of the same journal": pins["correction"]["second correction of the same journal"],
                  "changed_keys": changed_exp}
        if got != want_b:
            raise R.Mismatch(f"expected {json.dumps(want_b)} actual {json.dumps(got, default=str)}")
        return {"expected": {"ledger": want, **want_b}, "actual": {"ledger": actual, **got, "original_sha256": h0},
                "negative": {"refused writes": len(direct) + len(rt)}, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


# --------------------------------------------------------------------------------------------------------- AT-BR-INT-3
def purchase_body(H, e, key):
    c = H.acs[e["card"]]
    cat = W2.category(H, "expense", e["category"], c["currency"])
    return {"economic_type": "card_spend", "transaction_date": e["date"], "description": "Synthetic card purchase", "idempotency_key": key,
            "lines": [W2.line(H, cat, c["currency"], e["amount"]), W2.line(H, c["ledger_account_id"], c["currency"], -Decimal(e["amount"]))]}


@R.case("AT-BR-INT-3", "commands", "INT3_commands.json")
def int3_commands(server, fx, exp):
    """Two concurrent exact retries by one actor: one effect and one receipt. A changed body under the key is refused with
    no effect. Another actor using the same key and body never receives the first actor's receipt (it gets its own effect,
    and none without a posting grant). A failure injected before COMMIT leaves zero effects and no receipt; the retry then
    executes once."""
    pins = fx["expect"]
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            if e["type"] == "opening":
                W2.apply(H, e)
        ev = {e["via"]: e for e in fx["events"] if e.get("via")}
        act = {}
        # 1. concurrent exact retries (separate connections released together)
        e = ev["concurrent retries"]
        body, gate = purchase_body(H, e, F.new_key()), threading.Barrier(e["retries"])
        roles = [h.Role(server, H.db, "bnx_app") for _ in range(e["retries"])]

        def go(role):
            gate.wait()
            return role.call("cmd_post_transaction", H.owner, body)
        with cf.ThreadPoolExecutor(e["retries"]) as ex:
            rs = list(ex.map(go, roles))
        for x in roles:
            x.close()
        with H.definer() as cx:
            nj = cx.execute("select count(*) from bnx.journal_entry where transaction_date = %s", (e["date"],)).fetchone()[0]
        act["concurrent"] = {"journals": nj, "receipts": len({r["journal_id"] for r in rs}),
                             "first_executions": sum(1 for r in rs if r["replayed"] is False)}
        # 2. changed body under the same key
        c0 = counts(H)
        act["changed_body"] = err(H.app.call, "IDEMPOTENCY_CONFLICT", "cmd_post_transaction", H.owner,
                                  dict(body, lines=[dict(body["lines"][0], amount="15.01"), dict(body["lines"][1], amount="-15.01")]))
        act["changed_body_effects"] = counts(H) != c0
        # 3. another actor, same key and body: without a grant refused with no effect; with a grant its own effect only
        e, e2 = ev["owner, key K"], ev["other actor, same key K and body"]
        key = F.new_key()
        own = H.app.call("cmd_post_transaction", H.owner, purchase_body(H, e, key))
        c1 = counts(H)
        no_grant = err(H.app.call, pins["other_actor_without_grant"], "cmd_post_transaction", H.member, purchase_body(H, e2, key))
        no_grant_effects = counts(H) != c1
        with H.definer() as cx:
            acc = cx.execute("select account_id from bnx.account_currency where id = %s", (H.acs[e["card"]]["account_currency_id"],)).fetchone()[0]
        H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=str(acc), can_view=True, can_post=True)
        other = H.app.call("cmd_post_transaction", H.member, purchase_body(H, e2, key))
        act["other_actor"] = {"without grant": no_grant, "without grant effects": no_grant_effects,
                              "receipt": "own receipt" if other["journal_id"] != own["journal_id"] and other["replayed"] is False else "owner's receipt"}
        # 4. failure before commit: the backend is terminated after the command ran, before COMMIT
        e = ev["retry after a failure before commit"]
        key = F.new_key()
        c2 = counts(H)
        cx = psycopg.connect(h.dsn(server, "bnx_app", H.db))
        res = cx.execute("select bnx.cmd_post_transaction(%s::jsonb, %s::jsonb)", (json.dumps(H.owner), json.dumps(purchase_body(H, e, key)))).fetchone()[0]
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:       # fault injection only
            su.execute("select pg_terminate_backend(%s)", (cx.info.backend_pid,))
        try:
            cx.commit()
            raise R.Mismatch("COMMIT after the injected failure succeeded")
        except psycopg.OperationalError:
            pass
        finally:
            cx.close()
        lost = counts(H)
        with H.definer() as d:
            ghost = d.execute("select count(*) from bnx.journal_entry where id = %s", (res["journal_id"],)).fetchone()[0]
        retry = H.app.call("cmd_post_transaction", H.owner, purchase_body(H, e, key))
        act["failure_before_commit"] = {"effects": sum(1 for a, b in zip(c2, lost) if a != b) + ghost, "retry_replayed": retry["replayed"]}
        # 5. a client rollback after the command ran (the Gateway never commits on error): same outcome
        key = F.new_key()
        c3 = counts(H)
        with psycopg.connect(h.dsn(server, "bnx_app", H.db)) as cx:
            cx.execute("select bnx.cmd_post_transaction(%s::jsonb, %s::jsonb)", (json.dumps(H.owner), json.dumps(purchase_body(H, dict(e, amount="1.00"), key))))
            cx.rollback()
        act["rollback_effects"] = counts(H) != c3
        # 6. the ledger: only the effects the oracle counts
        obs = W2.observe(H, fx, "2026-12-31", "2026-01-01")
        want = ledger_keys(exp, ["A", "C"], ["CAD"])
        actual = {k: obs.get(k) for k in want}
        R.compare(want, actual, list(want))
        want_b = {"concurrent": pins["concurrent"], "changed_body": pins["changed_body"], "changed_body_effects": False,
                  "other_actor": {"without grant": pins["other_actor_without_grant"], "without grant effects": False, "receipt": pins["other_actor"]},
                  "failure_before_commit": pins["failure_before_commit"], "rollback_effects": False}
        if act != want_b:
            raise R.Mismatch(f"expected {json.dumps(want_b)} actual {json.dumps(act, default=str)}")
        return {"expected": {"ledger": want, **want_b}, "actual": {"ledger": actual, **act},
                "negative": {"changed body": act["changed_body"], "without grant": no_grant}, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


# --------------------------------------------------------------------------------------------------------- AT-BR-INT-7
@R.case("AT-BR-INT-7", "history", "INT7_ownership.json")
def int7_history(server, fx, exp):
    """Ownership (holder = legal owner, beneficial owner) and scope revisions through the commands, in fixture order: each
    accepted or refused exactly as the oracle says (fields, ties within a revision, totals over 100 %); a revision for the
    same party, kind and effective date recorded later wins; reads by date and recorded version match the oracle and repeat
    identically; the unknown residual stays unallocated (RP-01); rows are append-only and the runtime role writes none."""
    spec, want = fx["ownership_history"], exp["ownership_history"]
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        with H.definer() as cx:
            acc = {n: str(cx.execute("select account_id from bnx.account_currency where id = %s", (x["account_currency_id"],)).fetchone()[0])
                   for n, x in H.acs.items()}
        party = {p: H.cmd(H.owner, "create_party", kind="person", display_name=f"Synthetic person {p}")["party_id"] for p in spec["parties"]}
        party_of = {v: k for k, v in party.items()}
        unknown = str(uuid.uuid4())
        outcome, version = {}, {}
        for rev in spec["revisions"]:
            c0 = counts(H)
            try:
                if rev.get("scope"):
                    r = H.cmd(H.owner, "set_account_scope", account_id=acc[rev["account"]], ownership_scope=rev["scope"],
                              effective_from=rev["effective_from"])
                else:
                    evs = [{k: v for k, v in dict(x, party_id=party.get(x["party"], unknown)).items() if k != "party"} for x in rev["events"]]
                    r = H.cmd(H.owner, "record_ownership", account_id=acc[rev["account"]], events=evs)
                outcome[rev["step"]], version[rev["step"]] = "accepted", r["ledger_version"]
            except psycopg.Error as e:
                m = e.diag.message_primary or ""
                code = m.split(":")[0]
                outcome[rev["step"]] = f"{code}:{e.diag.message_detail or ''}".rstrip(":") if code == "VALIDATION_FAILED" else code
                if counts(H) != c0:
                    raise R.Mismatch(f"{rev['step']}: a refused revision changed the ledger")
        answers = {}
        with H.definer() as cx:
            def read(q):
                v = version[q["after"]]
                rows = cx.execute("select party_id::text, kind, share from bnx.ownership_at(%s, %s, %s) order by 1, 2",
                                  (acc[q["account"]], q["date"], v)).fetchall()
                a = {"scope": cx.execute("select bnx.account_scope_at(%s, %s, %s)", (acc[q["account"]], q["date"], v)).fetchone()[0]}
                for kind in ("legal_owner", "beneficial_owner"):
                    sh = {party_of[p]: Decimal(s) for p, k, s in rows if k == kind}
                    a[kind] = {p: f"{x:.4f}" for p, x in sorted(sh.items())}
                    a[f"residual_{kind}"] = f"{100 - sum(sh.values(), Decimal(0)):.4f}"
                return a
            for q in spec["queries"]:
                answers[q["name"]] = read(q)
            repeats = len({json.dumps([read(q) for q in spec["queries"]], sort_keys=True) for _ in range(5)})
            seq_ok = cx.execute("select count(*) = count(distinct event_seq) and bool_and(event_seq is not null) from bnx.account_ownership_event").fetchone()[0]
        for q in spec["queries"]:
            if "balance" in q:
                rp = H.q(H.owner, "rp01_ownership", as_of=q["date"], ledger_version=version[q["after"]])
                un = [x for x in rp["unallocated"] if x["currency"] == H.acs[q["account"]]["currency"]]
                answers[q["name"]]["unallocated"] = f"{Decimal(un[0]['assets']):.2f}" if un else "0.00"
                answers[q["name"]]["warnings"] = sorted(rp.get("scope_warnings") or rp.get("warnings") or [])
        # append-only (definer) and no runtime privilege
        with H.definer() as cx:                       # no command writes the holder structure (9006); one row to probe it
            cx.execute("insert into bnx.account_holder_event(account_id, party_id, role, effective_from, recorded_version, actor_member_id) "
                       "values (%s, %s, 'primary', '2026-01-01', (select version from bnx.ledger_state), %s)", (acc["A"], party["P1"], H.owner_id))
            cx.commit()
        direct = {}
        for t in pins_tables(fx):
            p = probe(H, [(f"update bnx.{t} set recorded_version = recorded_version where true", None)]) if t != "account_holder_event" else \
                probe(H, [("update bnx.account_holder_event set id = id where true", None)])
            d = probe(H, [(f"delete from bnx.{t} where true", None)])
            direct[t] = sorted({x["message"].split(":")[0] if x["timing"] != "committed" else "committed" for x in (p, d)})
        rt = runtime_denied(H, {"ownership insert": ("insert into bnx.account_ownership_event(id, account_id, party_id, kind, event, share, "
                                                     "effective_from, evidence_kind, recorded_version, actor) values (gen_random_uuid(), %s, %s, "
                                                     "'legal_owner', 'set', 10, '2026-05-01', 'owner_confirmed', 1, %s)",
                                                     (acc["A"], party["P1"], H.owner_id)),
                                "scope delete": ("delete from bnx.account_scope_event", None)})
        got = {"outcome": outcome, "answers": answers, "repeat_reads": repeats, "event_seq_unique": seq_ok,
               "append_only": direct, "runtime_direct_write": rt}
        exp_ans = {n: {k: v for k, v in a.items()} for n, a in want["answers"].items()}
        for q in spec["queries"]:
            if "balance" in q:
                exp_ans[q["name"]]["warnings"] = answers[q["name"]].get("warnings", [])
        want_b = {"outcome": want["outcome"], "answers": exp_ans, "repeat_reads": fx["expect"]["repeat_reads"], "event_seq_unique": True,
                  "append_only": {t: [c] for t, c in fx["expect"]["append_only"].items()},
                  "runtime_direct_write": {k: fx["expect"]["runtime_direct_write"] for k in rt}}
        if got != want_b:
            raise R.Mismatch(f"expected {json.dumps(want_b)[:2500]} actual {json.dumps(got, default=str)[:2500]}")
        q6 = [q for q in spec["queries"] if "balance" in q][0]["name"]
        if "SHARES_NOT_RECORDED" not in answers[q6]["warnings"]:
            raise R.Mismatch(f"RP-01 does not flag the unknown residual: {answers[q6]['warnings']}")
        return {"expected": want_b, "actual": got, "negative": {k: v for k, v in outcome.items() if v != "accepted"},
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


def pins_tables(fx):
    return list(fx["expect"]["append_only"])


# --------------------------------------------------------------------------------------------------------- AT-BR-INT-8
def verify(server, db, anchors=()):
    args = [sys.executable, os.path.join(TS, "tools/s4/audit_chain_verify.py"), "--dsn", h.dsn(server, "bnx_backup", db)]
    for a in anchors:
        args += ["--anchor", a]
    p = subprocess.run(args, capture_output=True, text=True, timeout=300)
    out = json.loads(p.stdout)
    problems = (out.get("chain") or []) + (out.get("anchors") or []) + (out.get("catalog") or [])
    return {"verdict": out.get("verdict"), "exit": p.returncode, "problem": problems[0].split(":")[0] if problems else None,
            "head": out.get("head")}


def superuser(server, db, stmts):
    """The attacker of BR-INT-8: a superuser who bypasses the append-only triggers (session_replication_role = replica)."""
    with psycopg.connect(h.dsn(server, "postgres", db), autocommit=True) as su:
        su.execute("set session_replication_role = replica")
        for s, p in stmts:
            su.execute(s, p)


@R.case("AT-BR-INT-8", "external_verifier", "INT8_audit_chain.json")
def int8_external(server, fx, exp):
    """The independent verifier (tools/s4/audit_chain_verify.py, read-only as bnx_backup, no bnx function) accepts the
    intact chain against an anchor recorded outside the database, and rejects a changed historical entry, a truncated
    anchored prefix, a deleted prefix and a wrong anchor; each tamper is undone and the chain verifies again. Browsing the
    audit trail (q_audit_trail) shows the changed entry without any verdict, so it cannot satisfy the check."""
    pins = fx["expect"]
    H = W2.world(server, fx)
    try:
        anchor = None
        for e in fx["events"]:
            W2.apply(H, e)
            if e.get("checkpoint") == "anchored":
                hd = verify(server, H.db)["head"]
                anchor = f"{hd['seq']}:{hd['hash']}"                     # recorded outside the database (the backup header)
        aseq = int(anchor.split(":")[0])
        act = {"intact": verify(server, H.db, [anchor])}
        with H.definer() as cx:
            cols = [r[0] for r in cx.execute("select column_name from information_schema.columns where table_schema = 'bnx_audit' "
                                             "and table_name = 'audit_event' order by ordinal_position")]
            saved = cx.execute("select * from bnx_audit.audit_event order by seq").fetchall()
        target = aseq - 1
        ins = f"insert into bnx_audit.audit_event({', '.join(cols)}) values ({', '.join(['%s'] * len(cols))})"
        restore = lambda rows: [(ins, tuple(json.dumps(v) if isinstance(v, (dict, list)) else v for v in r)) for r in rows]  # noqa: E731
        # a changed historical entry
        superuser(server, H.db, [("update bnx_audit.audit_event set command = command || '_x' where seq = %s", (target,))])
        browse = H.q(H.owner, "audit_trail", limit=200)
        rows_ = browse.get("events") or []
        act["browsing only"] = {"lists_changed_row": any(str(x.get("command", "")).endswith("_x") for x in rows_),
                                "has_verdict": any(k in browse for k in ("verdict", "intact", "chain_ok"))}
        act["changed historical entry"] = verify(server, H.db, [anchor])
        superuser(server, H.db, [("delete from bnx_audit.audit_event where seq = %s", (target,))] + restore([r for r in saved if r[0] == target]))
        act["restored after change"] = verify(server, H.db, [anchor])["verdict"]
        # a truncated anchored prefix: the rows from the anchor on are gone
        superuser(server, H.db, [("delete from bnx_audit.audit_event where seq >= %s", (aseq,))])
        act["truncated anchored prefix"] = verify(server, H.db, [anchor])
        act["truncated, without anchor"] = verify(server, H.db)["verdict"]
        superuser(server, H.db, restore([r for r in saved if r[0] >= aseq]))
        # a deleted prefix
        superuser(server, H.db, [("delete from bnx_audit.audit_event where seq <= 2", None)])
        act["deleted prefix"] = verify(server, H.db, [anchor])
        superuser(server, H.db, restore([r for r in saved if r[0] <= 2]))
        act["wrong anchor"] = verify(server, H.db, [f"{aseq}:{'0' * 64}"])
        act["final"] = verify(server, H.db, [anchor])["verdict"]
        obs = W2.observe(H, fx, "2026-12-31", "2026-01-01")
        want = ledger_keys(exp, ["A", "C"], ["CAD"])
        actual = {k: obs.get(k) for k in want}
        R.compare(want, actual, list(want))
        got = {k: ({kk: v[kk] for kk in ("verdict", "exit", "problem")} if isinstance(v, dict) and "verdict" in v else v) for k, v in act.items()}
        got["intact"].pop("problem")
        want_b = {"intact": pins["intact"], "browsing only": {"lists_changed_row": True, "has_verdict": False},
                  "changed historical entry": pins["changed historical entry"], "restored after change": "INTACT",
                  "truncated anchored prefix": pins["truncated anchored prefix"], "truncated, without anchor": "INTACT",
                  "deleted prefix": pins["deleted prefix"], "wrong anchor": pins["wrong anchor"], "final": "INTACT"}
        if got != want_b:
            raise R.Mismatch(f"expected {json.dumps(want_b)} actual {json.dumps(got)}")
        return {"expected": {"ledger": want, **want_b}, "actual": {"ledger": actual, **got, "anchor_seq": aseq},
                "negative": {k: v for k, v in got.items() if isinstance(v, dict) and v.get("verdict") == "FAILED"},
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


# --------------------------------------------------------------------------------------------------- AT-BR-INT-3 gateway
@R.case("AT-BR-INT-3", "gateway")
def int3_gateway(server, fx, exp):
    """Through the Gateway (node, real Worker module): unknown command, query and MCP tool refused; malformed bodies refused
    with a pinned 4xx and no effect, never 500; three concurrent exact retries post once with one receipt; a changed body
    under the key is IDEMPOTENCY_CONFLICT. The setup cases that sign the Owner in and create the account run first."""
    r = W12.node_run(server, ROOT, ["tests/blackbox/api.test.mjs"], "^(BB-AUTH-01|BB-API-01|BB-OAUTH-01|AT-BR-INT-3 gateway) ",
                     ["apps/worker/node_modules"])
    if r.get("status") == "NOT_TESTED":
        return r
    case = [n for n in r["passed"] if n.startswith("AT-BR-INT-3 gateway")]
    return {"expected": {"gateway_cases": 1, "setup_cases": 3},
            "actual": {"gateway_cases": len(case), "setup_cases": len(r["passed"]) - len(case), "names": r["passed"]},
            "negative": "no_such_command and no_such_query 404, unknown tool -32602, seven malformed bodies 422 VALIDATION_FAILED, "
                        "truncated MCP body -32700, changed body 409 IDEMPOTENCY_CONFLICT; the balance moves by one posting only"}


# --------------------------------------------------------------------------------------------------------- AT-BR-QUEUE
@R.case("AT-BR-QUEUE", "dispatcher")
def queue_dispatcher(server, fx, exp):
    """Through the scheduled dispatcher (node, real Worker module, simulated tick times): a lost hint is caught by the next
    backstop scan within one backstop period plus one tick and processed once, quiet ticks make no database call; after a
    scheduler outage of two backstop periods the Owner is alerted once (SCHEDULER_GAP), each overdue item once (QUEUE_DELAYED),
    and the work is processed once on catch-up; a repeated tick alerts and processes nothing again."""
    r = W12.node_run(server, ROOT, ["tests/blackbox/api.test.mjs"], "^(BB-AUTH-01|BB-API-01|BB-OAUTH-01|AT-BR-QUEUE) ",
                     ["apps/worker/node_modules"])
    if r.get("status") == "NOT_TESTED":
        return r
    case = sorted(n.split(" (")[0] for n in r["passed"] if n.startswith("AT-BR-QUEUE"))
    return {"expected": {"queue_cases": ["AT-BR-QUEUE lost hint", "AT-BR-QUEUE scheduler outage"], "setup_cases": 3},
            "actual": {"queue_cases": case, "setup_cases": len(r["passed"]) - len(case), "names": r["passed"]},
            "negative": "35 quiet ticks after the loss: no database call, balance unchanged until the backstop; duplicate tick and "
                        "on-time backstop: no second SCHEDULER_GAP, no second QUEUE_DELAYED per item, balance moved once"}


@R.case("AT-BR-QUEUE", "sim")
def queue_sim(server, fx, exp):
    """The deterministic adversarial simulation of the wake-up protocol (tests/sim/dispatch_sim.mjs: stale and lost KV hints,
    dispatcher crashes, a scheduler outage) with the production decision functions: no item lost, no bound violation, the worst
    delay without crashes within one backstop period plus one tick; the Draft-04 flag protocol (negative control) loses items."""
    import shutil
    if not shutil.which("node"):
        return {"status": "NOT_TESTED", "blocker": "node not installed", "missing_evidence": "the simulation run"}
    p = subprocess.run(["node", "tests/sim/dispatch_sim.mjs"], cwd=ROOT, capture_output=True, text=True, timeout=600)
    if p.returncode != 0:
        raise R.Mismatch(f"simulation failed: {p.stderr[-800:]}")
    d = json.loads(p.stdout)
    adv, rb = d["adversarial"], d["unknown_kind_rollback"]
    bound = d["model"]["BACKSTOP_HOURS"] * 60 + d["model"]["TICK_MINUTES"]
    actual = {"result": d["result"], "lost": adv["r1_lost_items"], "bound_violations": adv["r1_bound_violations"],
              "worst_no_crash_within_bound": adv["r1_worst_delay_min_no_crash"] <= bound,
              "rollback_lost": rb["core7"]["lost"], "rollback_open": rb["core7"]["open"]}
    want = {"result": "PASS", "lost": 0, "bound_violations": 0, "worst_no_crash_within_bound": True, "rollback_lost": 0, "rollback_open": 0}
    R.compare(want, actual, list(want))
    if not adv["draft04_lost_items"] > 0:
        raise R.Mismatch("negative control: the Draft-04 flag protocol lost no item, so the adversary is too weak")
    return {"expected": want, "actual": dict(actual, worst_no_crash_min=adv["r1_worst_delay_min_no_crash"], bound_min=bound,
                                               runs=adv["runs"], items=adv["items"]),
            "negative": {"draft04_lost_items": adv["draft04_lost_items"], "r1_rollback_lost": rb["r1"]["lost"]}}


def queue_counters(H):
    with H.definer() as cx:
        return cx.execute("select generation, drained_generation, (select count(*) from bnx.work_item), "
                          "(select count(*) from bnx.work_item where state = 'queued') from bnx.queue_state").fetchone()


@R.case("AT-BR-QUEUE", "rollback", "INT3_commands.json")
def queue_rollback(server, fx, exp):
    """A command that enqueues work and does not commit (a client rollback, or the backend lost before COMMIT) leaves the queue
    as it was: no work item, the generation unchanged, so a hint the Gateway would write only after COMMIT has nothing to
    point at. A refused approval enqueues nothing. The committed approval then enqueues exactly one item (positive control).
    The dispatch watch is the dispatcher's alone."""
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            if e["type"] == "opening":
                W2.apply(H, e)
        a = H.acs["A"]
        cat = W2.category(H, "expense", "Groceries", a["currency"])
        p = H.cmd(H.owner, "create_import_plan", account_currency_id=a["account_currency_id"], date_from="2026-06-01", date_to="2026-06-30",
                  items=[{"transaction_date": "2026-06-03", "amount": "-12.00", "counter_ledger_account_id": cat, "description": "Synthetic import"}])
        body = {"plan_id": p["plan_id"], "plan_hash": p["plan_hash"], "scope_digest": p["scope_digest"]}
        q0 = queue_counters(H)
        act = {}
        # 1. client rollback after the command ran: the command saw its own enqueue, nothing survives
        with psycopg.connect(h.dsn(server, "bnx_app", H.db)) as cx:
            inside = cx.execute("select bnx.cmd_approve_plan(%s::jsonb, %s::jsonb)", (json.dumps(H.owner), json.dumps(dict(body, idempotency_key=F.new_key())))).fetchone()[0]
            cx.rollback()
        act["rollback"] = {"generation_inside": inside["queue_generation"] - q0[0], "after": [x - y for x, y in zip(queue_counters(H), q0)]}
        # 2. the backend is lost after the command ran, before COMMIT
        cx = psycopg.connect(h.dsn(server, "bnx_app", H.db))
        cx.execute("select bnx.cmd_approve_plan(%s::jsonb, %s::jsonb)", (json.dumps(H.owner), json.dumps(dict(body, idempotency_key=F.new_key()))))
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:       # fault injection only
            su.execute("select pg_terminate_backend(%s)", (cx.info.backend_pid,))
        try:
            cx.commit()
            raise R.Mismatch("COMMIT after the injected failure succeeded")
        except psycopg.OperationalError:
            pass
        finally:
            cx.close()
        act["lost_before_commit"] = [x - y for x, y in zip(queue_counters(H), q0)]
        # 3. a refused approval (the plan digest does not match) enqueues nothing
        act["refused"] = err(H.app.call, "PLAN_DIGEST_MISMATCH", "cmd_approve_plan", H.owner, dict(body, plan_hash="0" * 64, idempotency_key=F.new_key()))
        act["refused_after"] = [x - y for x, y in zip(queue_counters(H), q0)]
        # 4. positive control: the committed approval enqueues one item and moves the generation by one
        ok = H.app.call("cmd_approve_plan", H.owner, dict(body, idempotency_key=F.new_key()))
        act["committed"] = {"status": ok["status"], "after": [x - y for x, y in zip(queue_counters(H), q0)]}
        # 5. the watch belongs to the dispatcher: refused to the runtime role, malformed input refused to the dispatcher
        try:
            H.app.cx.execute("select bnx.wrk_dispatch_watch('{}'::jsonb)")
            raise R.Mismatch("bnx_app ran the dispatch watch")
        except psycopg.Error as e:
            H.app.cx.rollback()
            act["watch_runtime"] = e.sqlstate
        with psycopg.connect(h.dsn(server, "bnx_worker", H.db)) as w:
            try:
                w.execute("select bnx.wrk_dispatch_watch(%s::jsonb)", (json.dumps({"now": "2026-06-03T00:00:00Z", "extra": 1}),))
                raise R.Mismatch("the watch accepted an unknown key")
            except psycopg.Error as e:
                act["watch_unknown_key"] = (e.diag.message_primary or "").split(":")[0]
        want = {"rollback": {"generation_inside": 1, "after": [0, 0, 0, 0]}, "lost_before_commit": [0, 0, 0, 0],
                "refused": "PLAN_DIGEST_MISMATCH", "refused_after": [0, 0, 0, 0],
                "committed": {"status": "approved_pending_activation", "after": [1, 0, 1, 1]},
                "watch_runtime": "42501", "watch_unknown_key": "VALIDATION_FAILED"}
        if act != want:
            raise R.Mismatch(f"expected {json.dumps(want)} actual {json.dumps(act, default=str)}")
        return {"expected": want, "actual": act, "negative": {"rollback": act["rollback"], "refused": act["refused"]},
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


# ---------------------------------------------------------------------------------------------------------- AT-BR-LIFE
import shutil      # noqa: E402
import tempfile    # noqa: E402
import run_s4_core1 as C1   # noqa: E402

sys.path.insert(0, os.path.join(ROOT, "tools", "s4"))
import release_gate as RG   # noqa: E402
import release_sign as RSG  # noqa: E402


def production_dir(fx):
    """A migration directory holding exactly the files of the production release, each checked against its released SHA-256."""
    d = tempfile.mkdtemp(prefix="bnx-life-")
    changed = []
    for f, sha in sorted(fx["production"]["migrations"].items()):
        src = os.path.join(ROOT, "db", "migrations", f)
        if not os.path.exists(src) or hashlib.sha256(open(src, "rb").read()).hexdigest() != sha:
            changed.append(f)
            continue
        shutil.copy(src, os.path.join(d, f))
    return d, changed


def household_at(server, fx, mdir=None):
    """A synthetic household installed and activated on the schema the migration directory gives (default: head), holding the
    fixture's accounts; the Owner only (single user, CR-SU)."""
    db = "bnx_br_" + uuid.uuid4().hex[:8]
    h.bootstrap(server, db)
    h.migrate(server, db, mdir=mdir)
    uid, project = str(uuid.uuid4()), "synthetic-family-01"
    C1.installer_sql(server, db, "select bnx.install_household_v2('Owner A', %s, 'g-owner', %s, %s, %s::jsonb, %s::jsonb)",
                     (F.ISS, project, uid, json.dumps(C1.MODULES), json.dumps(C1.POLICY)))
    H = object.__new__(F.Household)
    H.server, H.db, H.br_db = server, db, db
    H.app, H.authn, H.worker = h.Role(server, db, "bnx_app"), h.Role(server, db, "bnx_authn"), h.Role(server, db, "bnx_worker")
    H.owner = H.login("g-owner")
    H.owner_id = str(C1.installer_sql(server, db, "select id from bnx.member where role = 'owner'")[0][0])
    H.project, H.uid = project, uid
    C1.installer_sql(server, db, "select bnx.install_activate_config(1, %s, %s::jsonb)", (C1.DIGEST, C1.env(H, C1.MODULES)))
    H.s4_config, H.s4_registry, H._inst = True, True, {}
    H.acs, H.cats = {}, {}
    for name, spec in sorted(fx["accounts"].items()):
        r = H.cmd(H.owner, "create_account", kind=spec["kind"], **H.inst(spec["institution"]), label=f"Synthetic {name}",
                  currencies=[spec["currency"]])
        H.acs[name] = dict(r["account_currencies"][0], kind=spec["kind"])
    for e in fx["events"]:
        W2.apply(H, e)
    return H


def ledger_state(H):
    with H.definer() as cx:
        return {"fingerprint": cx.execute(C1.FP_SQL).fetchone()[0], "ledger_version": cx.execute("select version from bnx.ledger_state").fetchone()[0],
                "identity": [str(x) for x in cx.execute("select project_id, instance_uid from bnx.instance_identity").fetchone()],
                "schema_head": cx.execute("select max(version) from bnx.schema_migrations").fetchone()[0],
                "journals": cx.execute("select count(*) from bnx.journal_entry").fetchone()[0]}


def projection(H, fx, exp):
    obs = W2.observe(H, fx, "2026-12-31", "2026-01-01")
    want = ledger_keys(exp, sorted(fx["accounts"]), sorted({a["currency"] for a in fx["accounts"].values()}))
    return want, {k: obs.get(k) for k in want}


@R.case("AT-BR-LIFE", "upgrade", "LIFE_lifecycle.json")
def life_upgrade(server, fx, exp):
    """BR-OPS-4. A household built on exactly the production release's migrations (V1.0-R24, schema 9060; every file checked
    against its released SHA-256) is upgraded to head by forward migrations: the ledger fingerprint, ledger version, journal
    count and instance identity are unchanged, a re-run applies nothing, a second install is refused, the active AI-ENTRY
    configuration is compatible, the audit chain verifies, and the balances equal the oracle before and after a posting made on
    the upgraded schema. A clean install at head with the same events gives the same projection."""
    import br_oracle as O
    pins = fx["expect"]["upgrade"]
    d, changed = production_dir(fx)
    H = C = None
    try:
        if changed:
            raise R.Mismatch(f"production migrations edited or missing: {changed}")
        H = household_at(server, fx, mdir=d)
        before = ledger_state(H)
        if before["schema_head"] != fx["production"]["schema_head"]:
            raise R.Mismatch(f"built on {before['schema_head']}, not the production head")
        up = h.migrate(server, H.db)
        after = ledger_state(H)
        rerun = h.migrate(server, H.db)
        try:
            C1.installer_sql(server, H.db, "select bnx.install_household_v2('Owner B', %s, 'g-other', 'synthetic-family-02', %s, %s::jsonb, %s::jsonb)",
                             (F.ISS, str(uuid.uuid4()), json.dumps(C1.MODULES), json.dumps(C1.POLICY)))
            reinstall = "installed again"
        except psycopg.Error as e:
            reinstall = (e.diag.message_primary or "").split(":")[0]
        st = H.q(H.owner, "config_status")
        chain = verify(server, H.db)
        want, upgraded = projection(H, fx, exp)
        R.compare(want, upgraded, list(want))
        # a posting on the upgraded schema, against the oracle over the fixture plus that event
        W2.apply(H, fx["after_upgrade"])
        exp2 = O.expected(dict(fx, events=fx["events"] + [fx["after_upgrade"]]))
        want2, upgraded2 = projection(H, fx, exp2)
        R.compare(want2, upgraded2, list(want2))
        # clean install at head, same events
        C = household_at(server, fx)
        _, clean = projection(C, fx, exp)
        act = {"fingerprint_equal": before["fingerprint"] == after["fingerprint"], "ledger_version_equal": before["ledger_version"] == after["ledger_version"],
               "identity_equal": before["identity"] == after["identity"], "rerun_applies": rerun.stdout.count("apply "),
               "reinstall": reinstall, "config_compatible": st["ai_entry"]["compatible"]}
        if act != pins or chain["verdict"] != "INTACT" or clean != upgraded or before["journals"] != after["journals"]:
            raise R.Mismatch(f"expected {pins}, chain INTACT, clean == upgraded; actual {act} chain {chain} clean {clean} upgraded {upgraded}")
        return {"expected": {**pins, "chain": "INTACT", "ledger": want, "after_posting": want2},
                "actual": {**act, "chain": chain["verdict"], "ledger": upgraded, "after_posting": upgraded2, "clean_install": clean,
                           "from": before["schema_head"], "to": after["schema_head"], "applied": up.stdout.count("apply "),
                           "fingerprint": before["fingerprint"], "journals": after["journals"]},
                "negative": {"reinstall": reinstall, "rerun_applies": act["rerun_applies"]}, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        shutil.rmtree(d, ignore_errors=True)
        for x in (H, C):
            if x:
                x.close()


@R.case("AT-BR-LIFE", "ai_entry", "LIFE_lifecycle.json")
def life_ai_entry(server, fx, exp):
    """AI-ENTRY compatibility: the release names the contract versions it understands; a configuration declaring any other
    version is refused on the Owner path and on any definer path (AI_ENTRY_INCOMPATIBLE), so no instance runs a configuration
    its release cannot read. The installed configuration is reported compatible."""
    pins = fx["ai_entry"]
    H = household_at(server, dict(fx, events=[]))
    try:
        st = H.q(H.owner, "config_status")["ai_entry"]
        refused = {}
        for s in pins["refused"]:
            refused[s] = err(H.cmd, pins["code"], H.owner, "prepare_config_draft", config_sha256="b" * 64, schema=s, modules=C1.MODULES)
        accepted = {s: H.cmd(H.owner, "prepare_config_draft", config_sha256="c" * 64, schema=s, modules=C1.MODULES)["state"] for s in pins["supported"]}
        with H.definer() as cx:
            try:
                cx.execute("select bnx.config_create('install_v2', null, 'ai-entry/3.0', null, %s::jsonb, null, null, 'probe')", (json.dumps(C1.MODULES),))
                definer_path = "created"
            except psycopg.Error as e:
                definer_path = (e.diag.message_primary or "").split(":")[0]
                cx.rollback()
        act = {"supported": st["supported"], "active_schema": st["active_schema"], "compatible": st["compatible"],
               "refused": sorted(set(refused.values())), "accepted": sorted(set(accepted.values())), "definer_path": definer_path}
        want = {"supported": pins["supported"], "active_schema": pins["active_after_install"], "compatible": True, "refused": [pins["code"]],
                "accepted": ["PENDING_OWNER_ACCEPTANCE"], "definer_path": pins["code"]}
        if act != want:
            raise R.Mismatch(f"expected {want} actual {act}")
        return {"expected": want, "actual": act, "negative": refused, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


def run_installer(server, db, secrets_dir, out, *extra):
    pg = h.dsn(server, "postgres", db)
    args = [sys.executable, os.path.join(ROOT, "deploy", "install_instance.py"), "--pg", pg, "--runtime-host", "ep-synthetic.c-8.us-east-2.aws.neon.tech",
            "--project-id", "synthetic-life-01", "--app-origin", "https://balnexa-life.synthetic.workers.dev", "--kv-id", "0" * 32,
            "--google-client-id", "1000000000001-abcdefghijklmnop.apps.googleusercontent.com", "--secrets-dir", secrets_dir, "--wrangler-out", out, *extra]
    return subprocess.run(args, capture_output=True, text=True, timeout=900)


@R.case("AT-BR-LIFE", "isolation", "LIFE_lifecycle.json")
def life_isolation(server, fx, exp):
    """BR-INST-1 and deployment-mode isolation. The instance identity is written once (append-only); the installer functions are
    refused to every runtime role; the installer writes the data class once, renders it into the Worker configuration
    (BNX_DATA_CLASS, binding B9) and refuses a re-run that names another class (MIXED_DATA_CLASS) before touching anything; the
    Worker's binding check refuses a database of another data class (UT-BIND-01, node). Synthetic instance only."""
    pins = fx["expect"]["isolation"]
    H = household_at(server, dict(fx, events=[]))
    tmp = tempfile.mkdtemp(prefix="bnx-life-inst-")
    idb = "bnx_br_inst_" + uuid.uuid4().hex[:6]
    act = {}
    try:
        p_upd = probe(H, [("update bnx.instance_identity set project_id = 'synthetic-other'", None)])
        p_del = probe(H, [("delete from bnx.instance_identity", None)])
        act["identity_update"] = p_upd.get("message", p_upd["timing"]).split(":")[0]
        act["identity_delete"] = p_del.get("message", p_del["timing"]).split(":")[0]
        codes = set()
        for role in ("bnx_app", "bnx_authn", "bnx_worker"):
            with psycopg.connect(h.dsn(server, role, H.db)) as cx:
                for fn in ("select bnx.install_household_v2('x', 'x', 'x', 'x', gen_random_uuid(), '{}'::jsonb, '{}'::jsonb)",
                           "select bnx.install_activate_config(1, 'x', '{}'::jsonb)",
                           "select bnx.adopt_existing_household('x', gen_random_uuid(), '{}'::jsonb, '{}'::jsonb)"):
                    try:
                        cx.execute(fn)
                        codes.add(f"{role} ran {fn[11:40]}")
                    except psycopg.Error as e:
                        codes.add(e.sqlstate)
                    cx.rollback()
        act["installer_functions_runtime"] = ",".join(sorted(codes))
        # the installer end to end on a fresh synthetic database, then a re-run naming another class
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:
            su.execute(f"create database {idb}")
        out = os.path.join(tmp, "wrangler.toml")
        first = run_installer(server, idb, tmp, out)
        if first.returncode:
            raise R.Mismatch(f"installer failed: {first.stdout[-800:]} {first.stderr[-800:]}")
        rendered = re.search(r'^BNX_DATA_CLASS = "([a-z_]+)"$', open(out).read(), re.M)
        os.remove(out)
        mixed = run_installer(server, idb, tmp, out, "--data-class", "owner_test")
        # PR86-C01: a new real instance needs the release signed by the key committed at the release tag (refused before the
        # database is touched: this tree's release is not tagged with a committed key). The installed synthetic instance above
        # keeps its class (MIXED_DATA_CLASS); an installed real instance is AT-INST-REAL-01 (run_s4_core32.py, PR93-P1-02).
        rdb = idb + "_real"
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:
            su.execute(f"create database {rdb}")
        try:
            real = run_installer(server, rdb, tmp, out, "--data-class", "real")
            with psycopg.connect(h.dsn(server, "postgres", rdb)) as cx:
                untouched = cx.execute("select count(*) from pg_namespace where nspname = 'bnx'").fetchone()[0] == 0
        finally:
            with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:
                su.execute(f"drop database if exists {rdb} with (force)")
        act["installer_real_needs_tag_key"] = (bool(real.returncode) and untouched and not os.path.exists(out)
                                               and "--require-signed: the release signature is" in (real.stdout + real.stderr))
        act["installer_rerun_other_class"] = "MIXED_DATA_CLASS" if mixed.returncode and "MIXED_DATA_CLASS" in (mixed.stdout + mixed.stderr) else f"exit {mixed.returncode}"
        act["rerun_touched_nothing"] = not os.path.exists(out) and "skip B001" not in mixed.stdout and "ok passwords" not in mixed.stdout
        same = run_installer(server, idb, tmp, out)
        again = re.search(r'^BNX_DATA_CLASS = "([a-z_]+)"$', open(out).read(), re.M) if same.returncode == 0 else None
        act["rendered_data_class"] = rendered.group(1) if rendered and again and again.group(1) == rendered.group(1) else "not rendered"
        with psycopg.connect(h.dsn(server, "bnx_migrator", idb)) as cx:
            cx.execute("set role bnx_definer")
            act["installed_class"] = cx.execute("select value #>> '{}' from bnx.household_setting where key = 'data_class'").fetchone()[0]
            # 9087 (BR-AI-2): the installer records the skills of the release manifest; a re-run records nothing new
            cur = cx.execute("select coalesce(jsonb_agg(jsonb_build_object('name', name, 'version', version, 'status', status, 'sha256', sha256) "
                             "order by name collate \"C\"), '[]') from bnx.skill_release_current()").fetchone()[0]
        man = json.load(open(os.path.join(ROOT, "release", "manifest.json")))
        act["skills_recorded"] = cur == sorted(man["skills"], key=lambda s: s["name"])
        m_add = re.search(r"ok skills of release \S+: (\d+) recorded", same.stdout)
        act["skills_rerun_recorded"] = int(m_add.group(1)) if m_add else "not run"
        # the Worker side of B9 (node unit case; no database)
        r = W12.node_run(server, ROOT, ["tests/blackbox/unit.test.mjs"], "^UT-BIND-01 ", ["apps/worker/node_modules"])
        act["worker_b9"] = "NOT_TESTED" if r.get("status") == "NOT_TESTED" else ",".join(n.split(" ")[0] for n in r["passed"])
        want = {"identity_update": pins["identity_update"], "identity_delete": pins["identity_delete"],
                "installer_functions_runtime": pins["installer_functions_runtime"], "installer_rerun_other_class": pins["installer_rerun_other_class"],
                "installer_real_needs_tag_key": True,
                "rerun_touched_nothing": True, "rendered_data_class": pins["rendered_data_class"], "installed_class": pins["rendered_data_class"],
                "worker_b9": pins["worker_b9"], "skills_recorded": True, "skills_rerun_recorded": 0}
        if act != want:
            raise R.Mismatch(f"expected {want} actual {act}")
        return {"expected": want, "actual": act, "negative": {"identity": [p_upd, p_del], "mixed": (mixed.stdout + mixed.stderr)[-300:]},
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()
        shutil.rmtree(tmp, ignore_errors=True)
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:
            su.execute(f"drop database if exists {idb} with (force)")


def gate_root(base, keys=None):
    """A synthetic repository: release V9.0-R01 (all migrations up to the one before head) tagged, then V9.0-R02 adding the
    last migration (and, with keys, the Owner's synthetic release-signing public key, private key kept in keys: the production
    trust anchor is the key committed at the tag, PR86-C01), with its CHANGELOG section (citing an issue and a BR identifier), a Business Requirements file defining
    that identifier, executable source files listed in the manifest, rollback procedure, tag and regression records naming the
    commit and its manifest. Synthetic values only."""
    def run(*a):
        subprocess.run(["git", "-C", base, *a], check=True, capture_output=True, text=True)
    mig = sorted(f for f in os.listdir(os.path.join(ROOT, "db", "migrations")) if f.endswith(".sql"))
    for d in ("db/migrations", "release", "docs/requirements", "deploy", "db/tools", "tools/s4"):
        os.makedirs(os.path.join(base, d))
    for f in ("deploy/upgrade_release.py", "db/tools/run_migrations.py", "tools/s4/release_sign.py"):
        shutil.copy(os.path.join(ROOT, f), os.path.join(base, f))
    open(os.path.join(base, "docs", "requirements", "Balnexa_Business_Requirements_V2.0_DRAFT.md"), "w").write(
        "# Synthetic requirements\n\n| ID | Requirement |\n|---|---|\n| BR-OPS-2 | Synthetic production upgrades. |\n"
        "| BR-OPS-3 | Synthetic release record. |\n")

    def manifest(files):
        ms = [{"file": f, "version": f[:4], "sha256": hashlib.sha256(open(os.path.join(base, "db", "migrations", f), "rb").read()).hexdigest()} for f in files]
        src = RSG.source_files(base)
        json.dump({"format": "bnx-release-manifest/1.0", "migrations": ms,
                   "source": {"files": [{"path": p, "sha256": x} for p, x in src.items()], "sha256": RSG.source_digest(src)}},
                  open(os.path.join(base, "release", "manifest.json"), "w"), indent=1)
    for f in mig[:-1]:
        shutil.copy(os.path.join(ROOT, "db", "migrations", f), os.path.join(base, "db", "migrations", f))
    manifest(mig[:-1])
    open(os.path.join(base, "CHANGELOG.md"), "w").write("# Changelog\n\n## V9.0-R01 — 2026-12-01\n\n- Synthetic first release (#100).\n")
    run("init", "-q"); run("config", "user.email", "synthetic@example.invalid"); run("config", "user.name", "Synthetic")
    run("add", "-A"); run("commit", "-q", "-m", "V9.0-R01"); run("tag", "V9.0-R01")
    shutil.copy(os.path.join(ROOT, "db", "migrations", mig[-1]), os.path.join(base, "db", "migrations", mig[-1]))
    manifest(mig)
    open(os.path.join(base, "CHANGELOG.md"), "w").write("# Changelog\n\n## V9.0-R02 — 2026-12-20\n\n- Synthetic change (#101, BR-OPS-2), migration "
                                                         f"{mig[-1][:4]}. Operator action: none.\n\n## V9.0-R01 — 2026-12-01\n\n- Synthetic first release (#100).\n")
    open(os.path.join(base, "docs", "Rollback.md"), "w").write("# Rollback\n\nRestore the last verified backup; redeploy the previous Worker.\n")
    if keys:
        RSG.keygen(os.path.join(keys, "release.key"), os.path.join(base, "release", "release-signing.pub"))
    run("add", "-A"); run("commit", "-q", "-m", "V9.0-R02"); run("tag", "V9.0-R02")
    sha = subprocess.run(["git", "-C", base, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    msha = hashlib.sha256(open(os.path.join(base, "release", "manifest.json"), "rb").read()).hexdigest()
    for lab in ("pg16-c", "pg17-c", "pg17-icu-en-CA"):
        d = os.path.join(base, "EVIDENCE", "regression", f"2026-12-20_{sha[:7]}_{lab}")
        os.makedirs(d)
        pg = lab[:4]
        # the raw outputs the gate recounts (the synthetic tree has no core suites): 40 + 52 (3 not tested) + 5 + 3 = 100
        outs = {f"{pg}.run_g0": f"== {pg}: 40 PASS, 0 FAIL, 0 SKIP\n", f"{pg}.run_br_acceptance": f"== {pg}: leaves PASS 52, FAIL 0, NOT_TESTED 3 of 55\n",
                "blackbox": "# pass 5\n# fail 0\n", f"pwa_{pg}": "# pass 3\n# fail 0\n"}
        for n, t in outs.items():
            open(os.path.join(d, n + ".txt"), "w").write(t)
        open(os.path.join(d, "INDEX.md"), "w").write(f"# Regression record\n\n- Commit: `{sha}`\n- Manifest: `{msha}`\n- Tree: clean\n- Label: `{lab}`\n\n"
                                                     "**Totals:** 100 pass, 0 fail, 3 skip\n")
    return sha, mig


@R.case("AT-BR-LIFE", "gates", "LIFE_lifecycle.json")
def life_gates(server, fx, exp):
    """BR-OPS-3 and BR-OPS-4 (tools/s4/release_gate.py) on a synthetic repository: a complete test candidate and a complete,
    signed and Owner-authorized production candidate pass, and so does a requirements-driven candidate that cites BR identifiers
    instead of issues (PR86-F09); each missing or failing reference is refused as GATE_MISSING:<gate>, including an undefined or
    uncited BR identifier, an executable source file or a manifest that is not the candidate commit's (PR86-F05), a regression
    record of another manifest, one whose tested tree is not stated clean (PR86-C04), one whose raw outputs do not recount to its INDEX totals or that lacks a suite, and a production
    authorization that is only a date and a reference, forged after signing, signed by another key, expired or made for another
    commit, checked against a key that is not the one committed at the release tag, or whose tag the Owner's repository lacks,
    names on another commit or cannot be read (PR86-C01), also when caller-controlled git settings (environment or global
    url.insteadOf) would redirect a plain git read to a tagged copy (PR93-P1-01); the gate tool reads files and git only (its one remote read is the
    Owner's tag; no database: no production action)."""
    import ast
    base = tempfile.mkdtemp(prefix="bnx-life-gates-")
    keys = tempfile.mkdtemp(prefix="bnx-life-keys-")
    try:
        sha, mig = gate_root(base, keys)
        # the Owner's repository (PR86-C01): a synthetic bare clone holding the tags; production needs the tag there too
        owner = os.path.join(keys, "owner.git")
        subprocess.run(["git", "clone", "-q", "--bare", base, owner], check=True, capture_output=True)
        chk = lambda c, repository=owner: RG.check(base, c, repository=repository)     # noqa: E731
        rid = lambda lab: f"2026-12-20_{sha[:7]}_{lab}"                                        # noqa: E731
        good = {"release": "V9.0-R02", "commit": sha, "target": "test", "data_class": "synthetic", "issues": [101],
                "regression": [rid("pg16-c"), rid("pg17-c"), rid("pg17-icu-en-CA")],
                "rollback": {"previous_release": "V9.0-R01", "procedure": "docs/Rollback.md"}, "log": "Balnexa_Daily_Log_2026-12 2026-12-20"}
        man = os.path.join(base, "release", "manifest.json")

        def authz(tag, **kw):            # the Owner's signed PRODUCTION_DEPLOY (synthetic key and instance uid)
            arg = dict(release="V9.0-R02", commit=sha, instance_uid=str(uuid.uuid4()), out=os.path.join(keys, tag + ".json"), manifest=man,
                       backup_run_id=str(uuid.uuid4()))
            arg.update(kw)
            RSG.authorize(os.path.join(keys, "release.key"), arg.pop("release"), arg.pop("commit"), arg.pop("instance_uid"), arg.pop("out"), **arg)
            return {"file": os.path.join(keys, tag + ".json")}
        auth = authz("good")
        unsigned = chk(dict(good, target="production", data_class="real", owner_authorization=auth))
        RSG.sign(os.path.join(keys, "release.key"), man)
        prod = dict(good, target="production", data_class="real", owner_authorization=auth)
        act = {"test": chk(good)["refusals"], "production": chk(prod)["refusals"],
               "production_unsigned": unsigned["refusals"],
               "requirements_only": chk(dict(good, issues=[], requirements=["BR-OPS-2"]))["refusals"],
               "evidence_classes": chk(good)["evidence"]}
        # a statement edited after signing, one for another commit, one that has expired, one signed by another key
        forged = os.path.join(keys, "forged.json")
        doc = json.load(open(auth["file"])); doc["statement"]["release"] = "V9.0-R03"; json.dump(doc, open(forged, "w"))
        RSG.keygen(os.path.join(keys, "other.key"), os.path.join(keys, "other.pub"))
        other = {"file": os.path.join(keys, "other.json")}
        RSG.authorize(os.path.join(keys, "other.key"), "V9.0-R02", sha, str(uuid.uuid4()), other["file"], manifest=man,
                      backup_run_id=str(uuid.uuid4()))
        old_day = __import__("datetime").date.today() - __import__("datetime").timedelta(days=20)

        def edit(path, mutate):
            p = os.path.join(base, path); old = open(p, "rb").read()
            if mutate is None:               # the file is taken away
                os.remove(p)
            else:
                open(p, "wb").write(mutate(old))
            return lambda: open(p, "wb").write(old)
        cases = {
            "version": (dict(good, release="V9.0-R2"), None),
            "changelog": (good, ("CHANGELOG.md", lambda b: b.replace(b"## V9.0-R02", b"## Draft of V9.0-R02"))),
            "issues": (dict(good, issues=[102]), None),
            "issues_empty": (dict(good, issues=[]), None),
            "requirement_undefined": (dict(good, requirements=["BR-OPS-99"]), None),
            "requirement_uncited": (dict(good, issues=[], requirements=["BR-OPS-3"]), None),
            "source": (good, ("deploy/upgrade_release.py", lambda b: b + b"\n# edited after the commit\n")),
            "regression_other_manifest": (good, (f"EVIDENCE/regression/{rid('pg16-c')}/INDEX.md",
                                                 lambda b: re.sub(rb"Manifest: `[0-9a-f]{64}`", b"Manifest: `" + b"a" * 64 + b"`", b))),
            "regression": (dict(good, regression=[rid("pg16-c"), rid("pg17-c")]), None),
            "regression_dirty": (good, (f"EVIDENCE/regression/{rid('pg16-c')}/INDEX.md", lambda b: b.replace(b"- Tree: clean", b"- Tree: DIRTY (pg16: ?? x)"))),
            "regression_failed": (good, (f"EVIDENCE/regression/{rid('pg17-c')}/INDEX.md", lambda b: b.replace(b"0 fail", b"2 fail"))),
            "manifest": (good, (f"db/migrations/{mig[-1]}", lambda b: b + b"\n-- edited\n")),
            "migrations": (good, None),
            "rollback": (dict(good, rollback={"previous_release": "V9.0-R01", "procedure": "docs/Missing.md"}), None),
            "tag": (dict(good, commit="0" * 40), None),
            "log": (dict(good, log="https://docs.google.com/document/d/SYNTHETICSYNTHETICSYNTHETIC/edit"), None),
            "log_missing": ({k: v for k, v in good.items() if k != "log"}, None),
            "data_class": (dict(good, data_class="real"), None),
            "authorization": (dict(prod, owner_authorization={}), None),
            "authorization_reference_only": (dict(prod, owner_authorization={"date": "2026-12-20", "reference": "synthetic"}), None),
            "authorization_forged": (dict(prod, owner_authorization={"file": forged}), None),
            "authorization_other_commit": (dict(prod, owner_authorization=authz("commit", commit="1" * 40)), None),
            "authorization_expired": (dict(prod, owner_authorization=authz("expired", valid_days=5, today=old_day)), None),
            "authorization_other_key": (dict(prod, owner_authorization=other), None),
            # PR86-C01: a key put in the working tree after the tag (signature and authorization made with it) is not trusted
            "authorization_key_replaced": (dict(prod, owner_authorization=other), ("release/release-signing.pub",
                                                                                  lambda b: open(os.path.join(keys, "other.pub"), "rb").read())),
            "regression_recount": (good, (f"EVIDENCE/regression/{rid('pg16-c')}/pwa_pg16.txt", lambda b: b.replace(b"# fail 0", b"# fail 1"))),
            "regression_incomplete": (good, (f"EVIDENCE/regression/{rid('pg17-c')}/blackbox.txt", None)),
        }
        refused = {}
        for name, (cand, mut) in cases.items():
            undo = None
            if name == "migrations":                 # an applied migration edited, and the manifest re-made so it matches
                p = os.path.join(base, "db", "migrations", mig[0]); old_m = open(p, "rb").read()
                man = os.path.join(base, "release", "manifest.json"); old_man = open(man, "rb").read()
                open(p, "ab").write(b"\n-- edited after release\n")
                m = json.load(open(man))
                for x in m["migrations"]:
                    if x["file"] == mig[0]:
                        x["sha256"] = hashlib.sha256(open(p, "rb").read()).hexdigest()
                json.dump(m, open(man, "w"), indent=1)
                undo = lambda p=p, old_m=old_m, man=man, old_man=old_man: (open(p, "wb").write(old_m), open(man, "wb").write(old_man))   # noqa: E731
            elif mut:
                undo = edit(*mut)
            try:
                refused[name] = chk(cand)["refusals"]
            finally:
                if undo:
                    undo()
        # the Owner's repository without the tag, with it on another commit, or unreachable: production fails closed
        untagged = os.path.join(keys, "owner-untagged.git")
        subprocess.run(["git", "clone", "-q", "--bare", base, untagged], check=True, capture_output=True)
        subprocess.run(["git", "-C", untagged, "tag", "-d", "V9.0-R02"], check=True, capture_output=True)
        moved = os.path.join(keys, "owner-moved.git")
        subprocess.run(["git", "clone", "-q", "--bare", base, moved], check=True, capture_output=True)
        subprocess.run(["git", "-C", moved, "tag", "-f", "V9.0-R02", "V9.0-R01^{commit}"], check=True, capture_output=True)
        for name, repo in (("owner_tag_missing", untagged), ("owner_tag_moved", moved), ("owner_unreachable", os.path.join(keys, "none.git"))):
            refused[name] = chk(prod, repository=repo)["refusals"]
        refused["owner_test_target"] = chk(good, repository=os.path.join(keys, "none.git"))["refusals"]   # a test release needs no remote tag
        # PR93-P1-01: caller-controlled git settings that make a plain git read the tagged copy in place of the untagged Owner
        # repository (environment url.insteadOf, a global config under HOME) do not redirect the gate's Owner tag check
        home = os.path.join(keys, "attack-home")
        os.makedirs(home)
        with open(os.path.join(home, ".gitconfig"), "w") as f:
            f.write(f'[url "{owner}"]\n\tinsteadOf = {untagged}\n')
        for name, env in (("owner_rewrite_env", {"GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": f"url.{owner}.insteadOf",
                                                 "GIT_CONFIG_VALUE_0": untagged}),
                          ("owner_rewrite_global", {"HOME": home})):
            saved = {k: os.environ.get(k) for k in env}
            os.environ.update(env)
            try:
                plain = subprocess.run(["git", "ls-remote", "--tags", untagged, "refs/tags/V9.0-R02"], capture_output=True, text=True).stdout
                if not plain.strip():
                    raise R.Mismatch(f"{name}: the attack did not redirect a plain git read (test would prove nothing)")
                refused[name] = chk(prod, repository=untagged)["refusals"]
            finally:
                for k, v in saved.items():
                    os.environ.pop(k, None) if v is None else os.environ.__setitem__(k, v)
        after = chk(good)["refusals"]
        want_refused = {"version": ["GATE_MISSING:version", "GATE_MISSING:changelog", "GATE_MISSING:traceability", "GATE_MISSING:tag"],
                        "changelog": ["GATE_MISSING:changelog", "GATE_MISSING:traceability"], "issues": ["GATE_MISSING:traceability"],
                        "issues_empty": ["GATE_MISSING:traceability"], "requirement_undefined": ["GATE_MISSING:traceability"],
                        "requirement_uncited": ["GATE_MISSING:traceability"], "source": ["GATE_MISSING:source"],
                        "regression_other_manifest": ["GATE_MISSING:regression"], "regression": ["GATE_MISSING:regression"],
                        "regression_failed": ["GATE_MISSING:regression"], "regression_dirty": ["GATE_MISSING:regression"], "manifest": ["GATE_MISSING:manifest"],
                        "migrations": ["GATE_MISSING:source", "GATE_MISSING:migrations"], "rollback": ["GATE_MISSING:rollback"],
                        "tag": ["GATE_MISSING:regression", "GATE_MISSING:source", "GATE_MISSING:tag"],
                        "log": ["GATE_MISSING:log"], "log_missing": ["GATE_MISSING:log"], "data_class": ["GATE_MISSING:data_class"],
                        "authorization": ["GATE_MISSING:authorization"], "authorization_reference_only": ["GATE_MISSING:authorization"],
                        "authorization_forged": ["GATE_MISSING:authorization"], "authorization_other_commit": ["GATE_MISSING:authorization"],
                        "authorization_expired": ["GATE_MISSING:authorization"], "authorization_other_key": ["GATE_MISSING:authorization"],
                        "authorization_key_replaced": ["GATE_MISSING:authorization"],
                        "owner_tag_missing": ["GATE_MISSING:authorization"], "owner_tag_moved": ["GATE_MISSING:authorization"],
                        "owner_unreachable": ["GATE_MISSING:authorization"], "owner_test_target": [],
                        "owner_rewrite_env": ["GATE_MISSING:authorization"],
                        "owner_rewrite_global": ["GATE_MISSING:authorization"],
                        "regression_recount": ["GATE_MISSING:regression"], "regression_incomplete": ["GATE_MISSING:regression"]}
        # no production action: the gate tool and the signature module import no network or database client
        mods = set()
        for f in ("release_gate.py", "release_sign.py"):
            for node in ast.walk(ast.parse(open(os.path.join(ROOT, "tools", "s4", f)).read())):
                if isinstance(node, ast.Import):
                    mods |= {a.name.split(".")[0] for a in node.names}
                elif isinstance(node, ast.ImportFrom) and node.module:
                    mods.add(node.module.split(".")[0])
        act.update(refused=refused, after_restore=after,
                   network_or_db_imports=sorted(mods & {"socket", "urllib", "http", "requests", "psycopg", "psycopg2", "ssl", "smtplib", "ftplib"}))
        want = {"test": [], "production": [], "production_unsigned": ["GATE_MISSING:authorization"], "requirements_only": [],
                "evidence_classes": RG.EVIDENCE, "refused": want_refused,
                "after_restore": [], "network_or_db_imports": []}
        covered = {g.split(":")[1] for v in want_refused.values() for g in v}
        if act != want or covered != set(fx["expect"]["gates"]):
            raise R.Mismatch(f"expected {json.dumps(want)} actual {json.dumps(act)} covered {sorted(covered)}")
        return {"expected": want, "actual": act, "negative": refused}
    finally:
        shutil.rmtree(base, ignore_errors=True)
        shutil.rmtree(keys, ignore_errors=True)


def migrations_before(version):
    """A migration directory holding every migration older than ``version`` (the schema a release before it ran)."""
    d = tempfile.mkdtemp(prefix="bnx-life-")
    for f in sorted(os.listdir(os.path.join(ROOT, "db", "migrations"))):
        if f.endswith(".sql") and f[:4] < version:
            shutil.copy(os.path.join(ROOT, "db", "migrations", f), os.path.join(d, f))
    return d


EXEC_ID = {"sub": "1000000000001", "email": "bnx-executor@synthetic-project.iam.gserviceaccount.com", "azp": "1000000000001"}


def exec_lease(H, kind, item):
    return H.worker.call("wrk_issue_exec_lease", {"job_kind": kind, "item_id": item, **EXEC_ID})


def lease_or_code(H, kind, item):
    try:
        exec_lease(H, kind, item)
        return "LEASED"
    except psycopg.Error as e:
        return (e.diag.message_primary or "").split(":")[0]


@R.case("AT-BR-LIFE", "legacy_mail", "LIFE_lifecycle.json")
def life_legacy_mail(server, fx, exp):
    """BR-IN-6, Owner decision 2026-12-17 (deferred from WP5): Balnexa never opens a mailbox. A household that used the legacy
    Executor mail path on the release before 9086 (a registered mailbox, a fetched message, a discovered attachment, a fetch
    result staged but not yet promoted and a fetch lease still open) is upgraded: the mailbox registry command is dropped and
    leaves the catalog, the fetch, mail-discovery and mail-attachment processing leases are refused (JOB_RETIRED) and leave no
    lease row, the attachment is no longer due, the result staged before the upgrade is rejected without touching mail_item, the
    open lease stages nothing, and the Executor has no mail job and no mailbox provider. Tables and records stay as history.
    Negative control: the same leases were issued before the upgrade."""
    sys.path.insert(0, os.path.join(ROOT, "apps", "executor"))
    from bnx_exec import doc_validator as V, docjobs as DJ, intjobs as IJ, jobs as EJ, providers as P   # noqa: E402
    pins = fx["expect"]["legacy_mail"]
    d = migrations_before("9086")
    H = None
    k = lambda s: hashlib.sha256(s.encode()).hexdigest()   # noqa: E731
    m1, m2 = "<m1@synthbank.example>", "<m2@synthbank.example>"
    fetched = lambda mid, key: {"op": "fetch", "source_ref": "mbx-owner-gmail", "canonical_key_sha256": k(key), "message_id": mid,   # noqa: E731
                                "provider_message_id": "msgSynthetic" + key, "folder_ref": "INBOX", "received_at": "2026-03-02T10:00:00Z",
                                "sender_domain": "synthbank.example", "content_class": "attachment_bearing", "attachments_expected": 1,
                                "attachments_fetched": 1, "evidence_sha256": k("eml-" + key)}
    try:
        H = household_at(server, dict(fx, events=[]), mdir=d)
        H.cmd(H.owner, "register_mail_source", source_ref="mbx-owner-gmail", provider="gmail", address="owner@example.test")
        H.cmd(H.owner, "register_mail_source", source_ref="mbx-owner-gmail", provider="gmail", address="owner@example.test",
              credential_state="authorized")
        before = {"register_callable": True}
        L1 = exec_lease(H, "MAIL_EXACT_FETCH", "mbx-owner-gmail|" + m1)
        s1 = H.worker.call("wrk_stage_completion", L1["nonce"], "mail_fetched", fetched(m1, "m1"))
        H.worker.call("wrk_promote_staged", s1["staging_id"])
        before["fetch_lease"] = "LEASED"
        L2 = exec_lease(H, "DOC_DISCOVER", "mail:mbx-owner-gmail|" + m1 + "|1")
        s2 = H.worker.call("wrk_stage_completion", L2["nonce"], "doc_discovered",
                           V.discovered_payload({"source_kind": "MAIL_ATTACHMENT", "mail_message_id": m1, "mime_part": "1", "size_bytes": 2048},
                                                "statement.pdf", "FINANCE"))
        H.worker.call("wrk_promote_staged", s2["staging_id"])
        before["mail_discover_lease"] = "LEASED"
        with H.definer() as cx:
            disc = str(cx.execute("select id from bnx_doc.document_discovery where source_kind = 'MAIL_ATTACHMENT'").fetchone()[0])
        before["mail_attachment_due"] = disc in H.worker.call("wrk_exec_due", {"job_kind": "DOC_PROCESS"})["items"]
        # in flight at the upgrade: a fetch result staged and not promoted, and a fetch lease not yet used
        L3 = exec_lease(H, "MAIL_EXACT_FETCH", "mbx-owner-gmail|" + m2)
        s3 = H.worker.call("wrk_stage_completion", L3["nonce"], "mail_fetched", fetched(m2, "m2"))
        L4 = exec_lease(H, "MAIL_EXACT_FETCH", "mbx-owner-gmail|" + m2)

        def records():
            with H.definer() as cx:
                return {"mail_source": cx.execute("select count(*) from bnx_intake.mail_source").fetchone()[0],
                        "mail_item": cx.execute("select count(*) from bnx_intake.mail_item").fetchone()[0],
                        "mail_attachment_discovery": cx.execute("select count(*) from bnx_doc.document_discovery where source_kind = 'MAIL_ATTACHMENT'").fetchone()[0],
                        "items": [list(map(str, r)) for r in cx.execute("select encode(canonical_key_sha256, 'hex'), state, fetch_attempts, recorded_at "
                                                                         "from bnx_intake.mail_item order by 1")],
                        "leases": cx.execute("select count(*) from bnx.exec_lease").fetchone()[0]}
        rec0 = records()
        h.migrate(server, H.db)
        after = {}
        with H.definer() as cx:
            gone = cx.execute("select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'bnx' "
                              "and p.proname = 'cmd_register_mail_source'").fetchone()[0]
            after["mail_source_catalog"] = [r[0] for r in cx.execute("select core_function from bnx.catalog_entries() "
                                                                     "where core_function like '%%mail_source%%' order by 1")]
        after["register_mail_source"] = "DROPPED" if gone == 0 else "PRESENT"
        after["fetch_lease"] = lease_or_code(H, "MAIL_EXACT_FETCH", "mbx-owner-gmail|" + m1)
        after["mail_discover_lease"] = lease_or_code(H, "DOC_DISCOVER", "mail:mbx-owner-gmail|" + m1 + "|1")
        after["mail_attachment_process_lease"] = lease_or_code(H, "DOC_PROCESS", disc)
        after["mail_attachment_due"] = disc in H.worker.call("wrk_exec_due", {"job_kind": "DOC_PROCESS"})["items"]
        after["staged_before_upgrade"] = H.worker.call("wrk_promote_staged", s3["staging_id"])
        if not isinstance(after["staged_before_upgrade"], dict):
            with H.definer() as cx:
                after["staged_before_upgrade"] = cx.execute("select result from bnx_intake.staging_payload where id = %s", (s3["staging_id"],)).fetchone()[0]
        after["lease_from_before_upgrade"] = err(H.worker.call, "LEASE_KIND_MISMATCH", "wrk_stage_completion", L4["nonce"], "mail_fetched", fetched(m2, "m2"))
        rec1 = records()
        after["refused_leases_left_rows"] = rec1["leases"] - rec0["leases"]
        after["records_kept"] = {x: rec1[x] for x in ("mail_source", "mail_item", "mail_attachment_discovery")}
        after["mail_item_unchanged"] = rec0["items"] == rec1["items"]
        # the Executor: no mail job, a "mail:" discovery item is not an item it knows, and no mailbox provider
        after["executor_mail_jobs"] = sorted(j for j in {**EJ.JOBS, **IJ.JOBS, **DJ.JOBS} if j.startswith("MAIL"))
        try:
            DJ.doc_discover(None, type("Lease", (), {"item_id": "mail:mbx-owner-gmail|" + m1 + "|1", "input": {}})())
            after["executor_mail_item"] = "DISCOVERED"
        except Exception as e:    # noqa: BLE001 - the job failure code is the result
            after["executor_mail_item"] = getattr(e, "code", None) or str(e)
        after["executor_mailbox_provider"] = any(hasattr(P, n) for n in ("mailbox", "MailProvider", "MockMailbox", "GmailMailbox", "GraphMailbox"))
        act = {"before_upgrade": before, "after_upgrade": after}
        want = {"before_upgrade": pins["before_upgrade"], "after_upgrade": pins["after_upgrade"]}
        bad = [f"{p}.{x}: expected {want[p][x]!r} actual {act[p].get(x)!r}" for p in want for x in want[p] if act[p].get(x) != want[p][x]]
        if bad or set(act["after_upgrade"]) != set(want["after_upgrade"]):
            raise R.Mismatch("; ".join(bad) or f"keys differ: {sorted(set(act['after_upgrade']) ^ set(want['after_upgrade']))}")
        return {"expected": want, "actual": act, "negative": {"before_upgrade": before, "records_before": rec0["leases"]},
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        shutil.rmtree(d, ignore_errors=True)
        if H:
            H.close()
