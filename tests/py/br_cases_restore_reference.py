# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""RESTORE-REF-01 (UPG-R03-04; migration 9100 and bnx_exec.restore; BR-BKP-3; docs/v2/RESTORE_REF_01_Account_Reference.md).

AT-BR-S12, further variants: a ledger whose accounts carry a last four or a managed reference is restored. The insert trigger
of 9061 wrote a reference row for each restored account, and the restored rows then met those rows: LOAD_FAILED.
  account_reference_head    a household on the head schema, dumped by pg_dump and as copy/1, each loaded into a new database
  account_reference_9094    the same on the schema of V2.0-R03 (9094), whose trigger does not know a restore: the backups that
                            production holds before the upgrade
  account_reference_mutant  the head schema with the trigger function of 9061 put back: a plain load of the generated preamble
                            fails, and it succeeds with the function of 9100

The accounts and their references are those of S07_identity.json; the expected rows are read from that fixture, not from the
source database. Synthetic data only; local databases only."""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

import psycopg

import fixture as F
import harness as h
import run_br_acceptance as R
import br_cases_wp1 as W1
import br_cases_wp12b as W12B

sys.path.insert(0, os.path.join(h.ROOT, "apps", "executor"))
from bnx_exec import copydump, pgtools, restore  # noqa: E402

FX = "S07_identity.json"
TRIGGER = "t_account_reference_initial"


def definer(server, db, sql, args=None):
    with psycopg.connect(h.dsn(server, "bnx_migrator", db)) as cx:
        cx.execute("set role bnx_definer")
        return cx.execute(sql, args).fetchall()


def references(server, db):
    """the stored reference rows by account label"""
    return sorted([label, kind, ref] for label, kind, ref in definer(
        server, db, "select a.label, r.kind, coalesce(r.last4, r.managed_reference) from bnx.account_reference_event r "
                    "join bnx.account a on a.id = r.account_id"))


def expected_references(fx):
    out = []
    for name, a in fx["accounts"].items():
        first = ["MANAGED", a["managed_reference"]] if a.get("managed_reference") else ["PRIMARY", a["references"][0]]
        out += [[f"Synthetic {name}"] + first] + [[f"Synthetic {name}", e["kind"], e["last4"]] for e in a.get("later", [])]
    return sorted(out)


def trigger_state(server, db):
    """'O': the trigger fires as created; 'D': disabled"""
    return [r[0] for r in definer(server, db, "select tgenabled::text from pg_trigger where tgname = %s and tgrelid = 'bnx.account'::regclass", (TRIGGER,))]


def disabled_triggers(server, db):
    return [r[0] for r in definer(server, db, "select c.relname || '.' || t.tgname from pg_trigger t join pg_class c on c.oid = t.tgrelid "
                                              "where not t.tgisinternal and t.tgenabled <> 'O' order by 1")]


def dumps(server, db, work):
    """{format: loader(target)}: the two backup formats of the same source"""
    major = int(server[2:])
    custom, copy1 = os.path.join(work, "data.custom"), os.path.join(work, "data.copy")
    p = subprocess.run([pgtools.tool("pg_dump", major), "--format=custom", "--data-only", "-f", custom, h.dsn(server, "postgres", db)],
                       capture_output=True, text=True)
    if p.returncode:
        raise R.Mismatch("pg_dump failed: " + p.stderr[-300:])
    with psycopg.connect(h.dsn(server, "bnx_backup", db)) as cx:
        cx.execute("begin isolation level repeatable read read only")
        copydump.dump(cx, copy1)
        cx.rollback()
    return {"pg_dump": lambda t: restore.load_dump(t, custom, major), "copy/1": lambda t: restore.load_copy(t, copy1)}


def attempt(fn, *a):
    try:
        fn(*a)
        return "LOADED"
    except restore.RestoreError as e:
        m = re.match(r"LOAD_FAILED: ([A-Z_]{6,})", str(e))
        return "LOAD_FAILED:" + m.group(1) if m else re.sub(r'\s+', ' ', str(e))[:90]


def new_account(server, db):
    """the restored ledger in use: the reference rows of an account the Owner creates after the restore"""
    H = object.__new__(F.Household)
    H.server, H.db = server, db
    H.app, H.authn, H.worker = h.Role(server, db, "bnx_app"), h.Role(server, db, "bnx_authn"), h.Role(server, db, "bnx_worker")
    H.owner = H.login("g-owner")
    H.s4_config, H.s4_registry, H._inst = True, True, {}
    try:
        H.cmd(H.owner, "create_account", kind="bank_deposit", label="Synthetic after restore", currencies=["CAD"],
              masked_display="•••• 7788", **H.inst("Synthetic Bank One"))
    finally:
        H.close()
    return [r[1:] for r in references(server, db) if r[0] == "Synthetic after restore"]


def provisioner(server, mdir, work):
    dbdir = os.path.join(work, "db")
    os.makedirs(dbdir)
    for d in ("bootstrap", "tools"):
        os.symlink(os.path.join(h.ROOT, "db", d), os.path.join(dbdir, d))
    os.symlink(mdir, os.path.join(dbdir, "migrations"))
    return restore.LocalProvisioner(h.SERVERS[server], "postgres", dbdir, "bnx_rr_")


def round_trip(server, fx, base):
    """source at base -> both formats -> a new database at base each; what the restored database holds and does"""
    mdir = W12B.chain_upto(base)
    work = tempfile.mkdtemp(prefix="bnx-restore-ref-")
    prov, made, H = provisioner(server, mdir, work), [], None
    refs = expected_references(fx)
    act, want = {}, {}
    try:
        H = W1.populate(W12B.household_on(server, "bnx_br_rr_" + uuid.uuid4().hex[:8], mdir), fx)
        act["source"], want["source"] = references(server, H.db), refs
        facts = restore.header_facts(h.dsn(server, "bnx_backup", H.db))
        for fmt, load in dumps(server, H.db, work).items():
            name = "bnx_rr_" + uuid.uuid4().hex[:8]
            t = prov.create(name, base)
            made.append(name)
            first = attempt(load, t)
            a = act[fmt] = {"load": first}
            want[fmt] = {"load": "LOADED", "references": refs, "header_differences": [], "audit_verify": 0, "disabled_triggers": [],
                         "trigger": ["O"], "never_analyzed": [], "loaded_twice": "LOAD_FAILED:RESTORE_TARGET_NOT_EMPTY",
                         "disabled_after_refusal": [], "new_account": [["PRIMARY", "7788"]]}
            if first != "LOADED":
                want[fmt] = {"load": "LOADED"}
                continue
            a["references"] = references(server, name)
            a["header_differences"] = restore.header_compare(t.dsn("bnx_backup"), facts, restore.header_facts(t.dsn("bnx_backup")))
            a["audit_verify"] = restore.post_checks(t)["audit_verify"]
            a["disabled_triggers"], a["trigger"] = disabled_triggers(server, name), trigger_state(server, name)
            # planner statistics: the small tables autovacuum would not reach on its own (slow page, 2026-12-25)
            a["never_analyzed"] = [r[0] for r in definer(server, name, "select relname::text from pg_class where relnamespace = 'bnx'::regnamespace "
                                                                      "and relname in ('account', 'account_currency', 'currency') and reltuples <= 0 order by 1")]
            a["loaded_twice"] = attempt(load, t)
            a["disabled_after_refusal"] = disabled_triggers(server, name)
            a["new_account"] = new_account(server, name)
        diff = [f"{k}.{x}: expected {want[k][x]!r} actual {act[k].get(x, '<absent>')!r}" for k in want if isinstance(want[k], dict)
                for x in want[k] if want[k][x] != act[k].get(x, "<absent>")] + (["source: " + repr(act["source"])] if act["source"] != refs else [])
        if diff:
            raise R.Mismatch("; ".join(diff))
        return {"expected": want, "actual": act, "negative": {"loaded_twice": act["pg_dump"]["loaded_twice"]}, "db": H.db,
                "schema_version": R.schema_version(server, H.db)}
    finally:
        if H:
            H.close()
        for n in made:
            prov.drop(n)
        shutil.rmtree(work, ignore_errors=True)
        shutil.rmtree(mdir, ignore_errors=True)


def head():
    return max(f.split("_")[0] for f in os.listdir(os.path.join(h.ROOT, "db", "migrations")) if f.endswith(".sql"))


@R.case("AT-BR-S12", "account_reference_head", FX)
def s12_account_reference_head(server, fx, exp):
    """both backup formats of a ledger with last fours, replaced and supplementary cards and managed references load on the
    head schema: the same rows, the same header facts, no trigger left disabled, planner statistics present, and an account
    created afterwards gets exactly one reference row. A loaded target is refused as before."""
    return round_trip(server, fx, head())


@R.case("AT-BR-S12", "account_reference_9094", FX)
def s12_account_reference_9094(server, fx, exp):
    """the same for a backup of schema 9094, which must stay restorable after the release: its trigger is held only while
    the data is loaded"""
    return round_trip(server, fx, "9094")


@R.case("AT-BR-S12", "account_reference_mutant", FX)
def s12_account_reference_mutant(server, fx, exp):
    """migration 9100 by itself: the generated preamble and the data, loaded by psql without bnx_exec.restore's own handling,
    load on the head schema and fail when the trigger function of 9061 is put back"""
    work = tempfile.mkdtemp(prefix="bnx-restore-ref-")
    mdir = W12B.chain_upto(head())
    prov, made, H = provisioner(server, mdir, work), [], None
    old = re.search(r"create function (bnx\.trg_account_reference_initial\(\).*?end \$\$;)",
                    open(os.path.join(h.ROOT, "db", "migrations", "9061_v2_account_identity_candidates.sql"), encoding="utf-8").read(), re.S)
    act, want = {}, {"9100": "LOADED", "9061": "LOAD_FAILED"}
    try:
        H = W1.populate(W12B.household_on(server, "bnx_br_rr_" + uuid.uuid4().hex[:8], mdir), fx)
        dumps(server, H.db, work)
        text = open(os.path.join(work, "data.copy"), encoding="utf-8").read()
        for variant in ("9100", "9061"):
            name = "bnx_rr_" + uuid.uuid4().hex[:8]
            t = prov.create(name, head())
            made.append(name)
            if variant == "9061":
                with psycopg.connect(t.dsn("bnx_migrator")) as cx:
                    cx.execute("set role bnx_definer")
                    cx.execute("create or replace function " + old.group(1))
            pre = restore.preamble(t)
            main, _ = restore.split_sql(text, pre)
            try:
                restore._psql(t.dsn("bnx_migrator"), "begin;\n" + pre["sql"] + "\n".join(main) + "\ncommit;\n")
                act[variant] = "LOADED"
            except restore.RestoreError as e:
                act[variant] = str(e).split(":")[0]
        R.compare(want, act, list(want))
        return {"expected": want, "actual": act, "negative": {"trigger of 9061": act["9061"]}, "db": H.db,
                "schema_version": R.schema_version(server, H.db)}
    finally:
        if H:
            H.close()
        for n in made:
            prov.drop(n)
        shutil.rmtree(work, ignore_errors=True)
        shutil.rmtree(mdir, ignore_errors=True)
