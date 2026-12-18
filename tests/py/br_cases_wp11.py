# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-S12, AT-BR-S30, AT-BR-INT-6 (WP11; BR V2.1 §3.11 BR-BKP-1..5, BR-INT-6, BR-INST-1; Owner decision 2026-12-17:
the superseded backup goes to the Drive trash, only the latest verified backup stays).

Everything runs against synthetic worlds and local mocks: Google Drive v3 and the Neon snapshot API are played by
tests/py/mock_drive.py (no account, no credential, no paid service). The Executor code under test is the production code
(apps/executor/bnx_exec: jobs.backup, jobs.backup_maint, jobs.restore_drill, bkp.restore_into, drive.DriveStore/DriveSource,
neon.NeonClient) and the unattended runner tools/s4/scheduled_backup.py. The Worker's two database calls (lease, complete)
are the WorkerShim of core15; the Worker tick (wrk_promote_staged) and the missed-run watch (wrk_backup_watch) are called
after every simulated firing, as the Worker's backstop tick would.

Simulated days. The database decides what is due from wrk_backup_due(now) and the promoter takes the run's own timestamps,
so a simulated day needs only two clocks: the work order of a BACKUP lease is computed at the simulated time, and the
Executor's clock (jobs.now) returns it. The regime and the K2 keys are activated at real time when the world is built, so
simulated days are after the real clock of the run (see the S30 fixture note on the 2026 DST dates).

Expected values: balances come only from tests/oracle/br_oracle.py over the committed fixtures (checkpoints); the
behavioural outcomes (attempts, refusal codes, alert kinds, counts) are the BR literals written in each fixture's expect."""
import contextlib
import datetime as dt
import hashlib
import json
import os
import shutil
import sys
import tempfile
import uuid
from zoneinfo import ZoneInfo

import psycopg

import harness as h
import fixture as F
import run_br_acceptance as R
import run_s4_core1 as C1
import run_s4_core4 as C4
import run_s4_core15 as C15
import br_cases_wp2 as W2
import br_cases_s08 as S
import mock_drive

sys.path.insert(0, os.path.join(h.ROOT, "apps", "executor"))
sys.path.insert(0, os.path.join(h.ROOT, "tools", "s4"))
from bnx_exec import bkp, drive, gateway, jobs, neon, oplog, restore, runner, store  # noqa: E402
import scheduled_backup  # noqa: E402

UTC = dt.timezone.utc
TZ = ZoneInfo("America/Toronto")
GITHUB_JOB = {"sub": "repo:synthetic/balnexa-ops:ref:refs/heads/main", "email": "github-actions@balnexa.invalid",
              "azp": "synthetic/balnexa-ops/.github/workflows/backup.yml@refs/heads/main"}
EXTRA_SQL = """-- synthetic, test only (AT-BR-S12, AT-BR-INT-6): a later migration adds a table and a sequence the backup must carry
create sequence bnx.br_wp11_seq start {start};
create table bnx.br_wp11_extra(id bigint primary key default nextval('bnx.br_wp11_seq'), label text not null);
insert into bnx.table_class values ('br_wp11_extra', 'M');
"""


# ------------------------------------------------------------------------------------------------ worlds and plumbing
class DbDir:
    """a db/ directory for the run: bootstrap and tools of the repository, every committed migration and the synthetic
    9990 migration (symlinks; the extra file is written here). The restore and drill provisioners create their targets
    from it, as a deployment would from its own release."""
    def __init__(self, start=1000, extra=True):
        self.root = tempfile.mkdtemp(prefix="bnx-wp11-db-")
        src = os.path.join(h.ROOT, "db")
        for d in ("bootstrap", "tools"):
            os.symlink(os.path.join(src, d), os.path.join(self.root, d))
        self.mig = os.path.join(self.root, "migrations")
        os.makedirs(self.mig)
        for f in sorted(os.listdir(os.path.join(src, "migrations"))):
            os.symlink(os.path.join(src, "migrations", f), os.path.join(self.mig, f))
        if extra:
            self.write("9990_br_wp11_extra.sql", EXTRA_SQL.format(start=start))

    def write(self, name, text):
        p = os.path.join(self.mig, name)
        if os.path.lexists(p):
            os.remove(p)
        with open(p, "w") as f:
            f.write(text)
        return p

    def close(self):
        shutil.rmtree(self.root, ignore_errors=True)


def migrate_extra(server, db, dbdir):
    out = h.migrate(server, db, mdir=dbdir.mig)
    return out


def world(server, fx, dbdir, upto=None, events=True):
    """W2 world (accounts of the fixture) upgraded with the synthetic 9990 migration; events applied up to a checkpoint
    (inclusive) or all events not marked concurrent; none with events=False."""
    H = W2.world(server, fx)
    migrate_extra(server, H.db, dbdir)
    H.applied = 0
    if events:
        apply_upto(H, fx, upto)
    return H


def apply_upto(H, fx, upto=None):
    evs = fx["events"]
    while H.applied < len(evs):
        e = evs[H.applied]
        if e.get("concurrent"):
            break
        W2.apply(H, e)
        H.applied += 1
        if upto is not None and e.get("checkpoint") == upto:
            break


def definer_all(H, q, p=None):
    with H.definer() as cx:
        return cx.execute(q, p).fetchall()


def definer_exec(H, q, p=None):
    with H.definer() as cx:
        cx.execute(q, p)
        cx.commit()


def clock_at(date, hhmm):
    """the UTC instant of a local wall time in America/Toronto (a GitHub schedule with timezone fires at wall time)"""
    y, m, d = (int(x) for x in date.split("-"))
    hh, mm = (int(x) for x in hhmm.split(":"))
    return dt.datetime(y, m, d, hh, mm, tzinfo=TZ).astimezone(UTC)


class SimClock:
    """the Executor's clock during a simulated firing: starts at the firing and advances one second per reading"""
    def __init__(self):
        self.t = None

    def set(self, t):
        self.t = t

    def __call__(self):
        self.t = self.t + dt.timedelta(seconds=1)
        return self.t


class SimGateway(C15.WorkerShim):
    """the Worker's /exec/v1/lease and /exec/v1/complete for the scheduled runner's job identity; a BACKUP work order is
    computed at the simulated time (wrk_backup_due(now)), as the Worker computes it at real time"""
    def __init__(self, H, clock):
        super().__init__(H)
        self.clock = clock

    def lease(self, kind, item_id=None):
        try:
            r = self.H.worker.call("wrk_issue_exec_lease", {"job_kind": kind, "item_id": item_id, **GITHUB_JOB})
        except psycopg.Error as e:
            raise gateway.GatewayError(409, (e.diag.message_primary or "").split(":")[0]) from None
        inp = r.get("input")
        if kind == "BACKUP" and self.clock.t is not None:
            inp = {"kind": "BACKUP", **self.H.worker.call("wrk_backup_due", {"now": self.clock.t.isoformat()})}
        return gateway.Lease(r["lease_id"], r["nonce"], r["expires_at"], r["job_kind"], item_id, inp)


@contextlib.contextmanager
def sim_time(clock):
    old = jobs.now
    jobs.now = clock
    try:
        yield
    finally:
        jobs.now = old


def drive_world(m, fx_backup=None):
    """mock Drive: the vault folder, the intake folder with the synthetic originals, the instance document folders"""
    g = m.g
    root = g.folder("Balnexa")
    vault = g.folder("Balnexa backup vault", root)
    intake = g.folder("Balnexa intake", root)
    out = {"vault": vault, "intake": intake, "originals": {}, "docs": []}
    if fx_backup:
        for o in fx_backup.get("originals", []):
            out["originals"][o["name"]] = g.add(o["name"], intake, o["content"].encode(), mime=o["media_type"])
        kinds = {}
        for d in fx_backup.get("documents", []):
            if d["kind"] not in kinds:
                kinds[d["kind"]] = g.folder("Instance " + d["kind"], root)
            if d["mime"].startswith(mock_drive.GOOGLE):
                g.add(d["name"], kinds[d["kind"]], mime=d["mime"], export=d.get("export"), revisions=tuple(d.get("revisions", ["r1"])))
            else:
                g.add(d["name"], kinds[d["kind"]], d["content"].encode(), mime=d["mime"])
        out["docs"] = sorted(kinds.items())
    return out


def exec_ctx(server, H, K, root, m, dw, dbdir, neon_on=True):
    """the Executor as deploy/backup/backup.yml configures it: Drive vault and sources, K2 recipients, drill identity, the
    drill provisioner on the run's own PostgreSQL, the rebuild configuration of the repository"""
    env = {"BNX_GATEWAY_URL": "shim", "BNX_EXEC_AUDIENCE": "shim", "BNX_TOKEN_SOURCE": "github",
           "ACTIONS_ID_TOKEN_REQUEST_URL": "https://token.actions.invalid", "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "synthetic",
           "BNX_BACKUP_DSN": h.dsn(server, "bnx_backup", H.db), "BNX_DRILL_CONNINFO": h.SERVERS[server], "BNX_DRILL_KEY_ID": "drill-k2a",
           "BNX_DB_DIR": dbdir.root, "BNX_SCRATCH": root, "BNX_BACKUP_CONFIG_BASE": h.ROOT,
           "BNX_AGE_OWNER_RECIPIENT": K.recipient(K.owner_id), "BNX_AGE_DRILL_RECIPIENT": K.recipient(K.drill_id),
           "BNX_AGE_DRILL_IDENTITY_FILE": K.drill_id}
    env |= m.env(vault_folder=dw["vault"], docs=dw["docs"], neon=neon_on)
    cfg = runner.Config(env)
    logs = []
    client = drive.DriveClient.from_env(env)
    client.backoff = 0.005                                  # the mock throttles instantly; keep the retry schedule short
    ctx = runner.Context(cfg, vault=drive.DriveStore(client, dw["vault"]),
                         provisioner=restore.LocalProvisioner(cfg.drill_conninfo, "postgres", dbdir.root, cfg.drill_prefix),
                         log=logs.append)
    ctx.originals = ctx.documents = drive.DriveSource(client)
    ctx.oplog = oplog.OplogDocs(client, cfg.oplog_folder, env.get("BNX_DOCS_API", oplog.DOCS_API)) if cfg.oplog_folder else None   # WP13
    ctx.neon = neon.NeonClient.from_env(env)
    if ctx.neon:
        ctx.neon.backoff = 0.005
    ctx.client, ctx.logs = client, logs
    return cfg, ctx


def register_originals(H, fx, dw):
    """the Owner's intake of the synthetic originals from the Drive intake folder (channel drive, origin = Drive file id)"""
    acid = sorted(a["account_currency_id"] for a in H.acs.values())
    ai = C4.bearer(H, ["finance.read", "finance.draft"], acs=acid)
    b = H.cmd(ai, "intake_open_batch", title="Synthetic WP11 intake", selection={"years": [2026]})["batch_id"]
    files = [{"file_hash": hashlib.sha256(o["content"].encode()).hexdigest(), "media_type": o["media_type"],
              "size_bytes": len(o["content"].encode()), "channel": "drive", "origin_id": dw["originals"][o["name"]]}
             for o in fx["backup"]["originals"]]
    H.cmd(ai, "intake_register_files", batch_id=b, files=files)
    return b


def promote(H):
    return C15.promote_all(H)


def runs(H):
    return definer_all(H, "select run_id::text, local_date::text, outcome, failure_reason, attempt, object_name, object_generation, "
                          "object_sha256, started_at from bnx.backup_run order by started_at")


def alerts(H):
    return definer_all(H, "select minimal_metadata->>'kind', minimal_metadata->>'record_key' from bnx_intake.notification "
                          "where kind = 'EXCEPTION' and minimal_metadata->>'kind' like any (array['BACKUP%%','DRILL%%']) order by created_at")


def vault_objects(m, dw, prefix=bkp.BACKUPS_PREFIX):
    return sorted(((f["name"], f["trashed"]) for f in m.g.files.values() if dw["vault"] in f["parents"] and f["name"].startswith(prefix)))


def untrashed(m, dw, prefix=bkp.BACKUPS_PREFIX):
    return [n for n, t in vault_objects(m, dw, prefix) if not t]


def drive_file(m, dw, name):
    return [f for f in m.g.files.values() if dw["vault"] in f["parents"] and f["name"] == name]


class Restored:
    """a restored database seen through the app (a new session of the same Owner, as after a recovery)"""
    def __init__(self, server, db, acs):
        H = object.__new__(F.Household)
        H.server, H.db = server, db
        H.app, H.authn, H.worker = h.Role(server, db, "bnx_app"), h.Role(server, db, "bnx_authn"), h.Role(server, db, "bnx_worker")
        H.owner = H.login("g-owner")
        H.acs = acs
        self.H = H

    def balances(self, as_of):
        bal = {b["account_currency_id"]: b for b in self.H.q(self.H.owner, "balances", as_of=as_of)["balances"]}
        out = {}
        for name, x in self.H.acs.items():
            v = bal[x["account_currency_id"]]
            from decimal import Decimal
            a = Decimal(v["amount"]) * (W2.SIGN_LIABILITY if x["kind"] in W2.LIABILITY_KINDS else 1)
            out[name] = f"{a + 0:.2f}"
        return out

    def close(self):
        self.H.close()


def drop_db(server, db):
    with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as cx:
        cx.execute(f'drop database if exists "{db}" with (force)')
        return cx.execute("select count(*) from pg_database where datname = %s", (db,)).fetchone()[0] == 0


def catalog_state(server, db):
    """structure and grants of a database, comparable across PostgreSQL majors: tables with columns, indexes, sequences
    with values, functions, table privileges of the Balnexa roles, the instance and the active configuration"""
    with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
        sch = [r[0] for r in cx.execute("select nspname from bnx.schema_registry order by 1")]
        cols = cx.execute("select table_schema || '.' || table_name, string_agg(column_name || ':' || data_type, ',' order by ordinal_position) "
                          "from information_schema.columns where table_schema = any(%s) group by 1 order by 1", (sch,)).fetchall()
        idx = cx.execute("select schemaname || '.' || indexname, regexp_replace(indexdef, '\\s+', ' ', 'g') from pg_indexes "
                         "where schemaname = any(%s) order by 1", (sch,)).fetchall()
        seqs = {}
        for s, n in cx.execute("select schemaname, sequencename from pg_sequences where schemaname = any(%s) order by 1, 2", (sch,)).fetchall():
            seqs[f"{s}.{n}"] = cx.execute(f'select last_value, is_called from "{s}"."{n}"').fetchone()
        fns = cx.execute("select n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', "
                         "md5(p.prosrc) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = any(%s) order by 1",
                         (sch,)).fetchall()
        privs = cx.execute("select table_schema || '.' || table_name, grantee, string_agg(privilege_type, ',' order by privilege_type) "
                           "from information_schema.role_table_grants where table_schema = any(%s) and grantee like 'bnx%%' "
                           "group by 1, 2 order by 1, 2", (sch,)).fetchall()
        inst = cx.execute("select project_id, instance_uid::text, origin from bnx.instance_identity").fetchall()
        cfg = cx.execute("select config_version, config_sha256, state from bnx.config_version_anchor order by 1").fetchall()
        audit = cx.execute("select bnx.audit_privileges()->'violations'").fetchone()[0]
    dig = lambda x: hashlib.sha256(json.dumps(x, default=str, sort_keys=True).encode()).hexdigest()   # noqa: E731
    return {"tables": dig(cols), "table_count": len(cols), "indexes": dig(idx), "index_count": len(idx), "sequences": dig(seqs),
            "sequence_values": {k: v[0] for k, v in seqs.items() if k.startswith("bnx.br_wp11")}, "functions": dig(fns),
            "privileges": dig(privs), "instance": inst, "config": cfg, "privilege_violations": len(audit)}


def expect_code(fn, *a, **kw):
    try:
        fn(*a, **kw)
    except bkp.BkpError as e:
        return str(e)
    return "accepted"


# ------------------------------------------------------------------------------------------------ AT-BR-S12
@R.case("AT-BR-S12", "drive_restore", "S12_backup.json")
def s12_drive_restore(server, fx, exp):
    """Restricted pg_dump in one exported snapshot (a posting committed while pg_dump runs is not in the backup), the new
    table and sequence of a later migration included; a throttled first attempt FAILED and its retry VERIFIED; the next
    day's throttled attempt FAILED with the reference unchanged and the run shown pending then failed. One original is
    deleted from the intake folder and the source database is dropped; the artifact alone is restored from Drive into every
    PostgreSQL major at or above the source's (16 and 17 from a 16 source; no source database, no PITR): manifest, tool
    versions, journals, balances, privileges, configuration, indexes, sequences and the deleted original's bytes and hash
    compared. Wrong instance, an occupied target, an older major than the source and a corrupt artifact are refused."""
    bx, ex = fx["backup"], fx["backup"]["expect"]
    others = [s for s in ("pg16", "pg17")]
    for s in others:                                       # both majors are part of this leaf
        with psycopg.connect(h.dsn(s, "postgres", "postgres"), autocommit=True) as cx:
            cx.execute("select 1")
    dbdir = DbDir(start=bx["extra"]["start"])
    K = C15.Keys()
    root = tempfile.mkdtemp(prefix="bnx-s12-")
    clock = SimClock()
    act, want, neg, targets = {}, {}, {}, []
    with mock_drive.MockServer() as m:
        H = world(server, fx, dbdir)                       # every event except the concurrent one
        try:
            dw = drive_world(m, bx)
            C15.register(H, K)
            register_originals(H, fx, dw)
            for lab in bx["extra"]["rows"]:
                definer_exec(H, "insert into bnx.br_wp11_extra(label) values (%s)", (lab,))
            cfg, ctx = exec_ctx(server, H, K, root, m, dw, dbdir, neon_on=False)
            gw = SimGateway(H, clock)
            snap_exp = W2.flat({"final": exp["steps"]["snapshot"]})
            live_exp = W2.flat({"final": exp["final"]})
            day1, day2 = bx["clock"]["day1"], bx["clock"]["day2"]
            f1, f2 = bx["clock"]["firings"]

            def backup_at(t):
                clock.set(t)
                with sim_time(clock):
                    code, res = runner.run_items(ctx, gw, gw, "BACKUP", [None])
                return res

            # day 1, firing 1: Drive throttles every upload beyond the client's retries -> FAILED attempt 1
            m.g.fail_next[("POST", "/upload")] = [429] * 60
            r1 = backup_at(clock_at(day1, f1))
            m.g.fail_next.clear()
            st_pending = H.app.call("q_backup_status", H.owner, {})
            promote(H)
            # day 1, firing 2: the retry; a posting commits after the snapshot is exported, while pg_dump runs
            run0 = ctx.run
            fired = []

            def run_with_write(args, label, *a, **kw):
                if label == "PG_DUMP" and not fired:
                    fired.append(W2.apply(H, fx["events"][H.applied]))
                    H.applied += 1
                return run0(args, label, *a, **kw)
            ctx.run = run_with_write
            r2 = backup_at(clock_at(day1, f2))
            ctx.run = run0
            promote(H)
            rs = runs(H)
            a_run = [r for r in rs if r[2] == "VERIFIED"]
            st_a = H.app.call("q_backup_status", H.owner, {})
            ref = st_a["reference"]
            # day 2: throttled again -> FAILED; the reference stays A; the run is pending until the Worker tick
            m.g.fail_next[("POST", "/upload")] = [429] * 60
            r3 = backup_at(clock_at(day2, f1))
            m.g.fail_next.clear()
            st_p2 = H.app.call("q_backup_status", H.owner, {})
            promote(H)
            st_f2 = H.app.call("q_backup_status", H.owner, {})
            rs = runs(H)
            live = W2.observe(H, fx, fx["as_of"], "2026-01-01")
            act["live_after_write"] = {k: live[k] for k in ("balances.A", "balances.B", "balances.C")}
            want["live_after_write"] = {k: live_exp[k] for k in ("balances.A", "balances.B", "balances.C")}
            act["attempts"] = {"day1": [r[2] for r in rs if r[1] == day1], "day2": [r[2] for r in rs if r[1] == day2]}
            want["attempts"] = {"day1": ex["day1_attempts"], "day2": ex["day2_attempts"]}
            act["failure_reasons"] = sorted({str(r[3]).split("_")[0] + "_" + str(r[3]).split("_")[1] for r in rs if r[2] == "FAILED"})
            want["failure_reasons"] = [ex["failure_reason_prefix"]]
            act["reference_kept"] = st_f2["reference"]["run_id"] == ref["run_id"] == a_run[0][0]
            act["pending_then_failed"] = [st_pending["pending"], st_p2["pending"], st_f2["pending"],
                                          (st_f2["last_failure"] or {}).get("local_date")]
            want["reference_kept"], want["pending_then_failed"] = True, [1, 1, 0, day2]
            act["manifest_counts"] = {k: ref["manifest"]["counts"][k] for k in ex["manifest_counts"]}
            want["manifest_counts"] = ex["manifest_counts"]
            act["access"] = ref["access"]
            want["access"] = {"ok": True, "owner_only": True, "link_sharing": False, "permissions": 1}
            fa = drive_file(m, dw, ref["object_name"])
            act["drive_object"] = {"count": len(fa), "trashed": fa[0]["trashed"] if fa else None,
                                   "sha256_equal": bool(fa) and hashlib.sha256(fa[0]["content"]).hexdigest() == ref["object_sha256"]}
            want["drive_object"] = {"count": 1, "trashed": False, "sha256_equal": True}
            act["backups_in_vault"] = untrashed(m, dw)
            want["backups_in_vault"] = [ref["object_name"]]
            neg["staged"] = [r1[0].get("outcome"), r2[0].get("outcome"), r3[0].get("outcome")]
            neg["concurrent_write_committed_during_pg_dump"] = len(fired)
            instance_uid, project = H.uid, H.project
            acs = H.acs
            # the intake folder loses one original; the source database is gone
            m.g.delete_forever(dw["originals"][bx["deleted_original"]])
        finally:
            H.close()
        act["source_dropped"] = drop_db(server, H.db)
        want["source_dropped"] = True
        # ------------------------------------------------------------------ independent restore from Drive into 16 and 17
        client = drive.DriveClient.from_env(m.env())
        client.backoff = 0.005
        vault = drive.DriveStore(client, dw["vault"])
        reports, states, bal = {}, {}, {}
        m.g.fail_next[("GET", "/drive/v3/files")] = [503, 429]          # throttled while listing and downloading: retried
        src_major = int(server[2:])
        majors = [s for s in ("pg16", "pg17") if int(s[2:]) >= src_major]     # a dump loads into its own or a newer major only
        first = majors[0]
        for s in majors:
            prov = restore.LocalProvisioner(h.SERVERS[s], "postgres", dbdir.root, "bnx_brr_")
            tgt = "bnx_brr_s12_" + s + "_" + uuid.uuid4().hex[:6]
            out = os.path.join(root, "restored-" + s)
            rep = bkp.restore_into(vault, ref["object_name"], K.owner_id, prov, tgt, out, tempfile.mkdtemp(dir=root),
                                   expect_instance=instance_uid, expect_sha256=ref["object_sha256"])
            targets.append((s, tgt))
            reports[s] = rep
            states[s] = catalog_state(s, tgt)
            Rh = Restored(s, tgt, acs)
            try:
                bal[s] = Rh.balances(fx["as_of"])
                obs = W2.observe(Rh.H, fx, fx["as_of"], "2026-01-01")
            finally:
                Rh.close()
            act[f"restored_{s}"] = {"balances": bal[s], "known_net": obs["by_currency.CAD.known_net"], "complete": rep["complete"],
                                    "originals_restored": rep["originals"]["restored"], "header_equal": rep["header_equal"],
                                    "ledger_version": rep["ledger_version"], "extra_sequence": states[s]["sequence_values"].get("bnx.br_wp11_seq"),
                                    "privilege_violations": states[s]["privilege_violations"],
                                    "instance": states[s]["instance"][0][1] if states[s]["instance"] else None}
            want[f"restored_{s}"] = {"balances": {k: snap_exp[f"balances.{k}"] for k in acs}, "known_net": snap_exp["by_currency.CAD.known_net"],
                                     "complete": True, "originals_restored": ex["originals_restored"], "header_equal": True,
                                     "ledger_version": a_run and reports[first]["ledger_version"], "extra_sequence": ex["extra_sequence_last_value"],
                                     "privilege_violations": 0, "instance": instance_uid}
        # the two restores agree on everything that does not depend on the major (source 16: restored into 16 and 17)
        if len(majors) == 2:
            same = {k: states["pg16"][k] == states["pg17"][k] for k in ("tables", "indexes", "sequences", "functions", "privileges", "instance", "config")}
            act["pg16_equals_pg17"], want["pg16_equals_pg17"] = same, {k: True for k in same}
        # an older major than the source is refused before any target exists (source 17 -> 16)
        older = {}
        for s in ("pg16", "pg17"):
            if int(s[2:]) < src_major:
                provo = restore.LocalProvisioner(h.SERVERS[s], "postgres", dbdir.root, "bnx_brr_")
                older[s] = expect_code(bkp.restore_into, vault, ref["object_name"], K.owner_id, provo, "bnx_brr_s12_o" + uuid.uuid4().hex[:6],
                                       os.path.join(root, "older-" + s), tempfile.mkdtemp(dir=root), expect_instance=instance_uid,
                                       expect_sha256=ref["object_sha256"]).split(":")[0]
        act["older_major_refused"] = older
        want["older_major_refused"] = {s: "TARGET_MAJOR_OLDER" for s in ("pg16", "pg17") if int(s[2:]) < src_major}
        act["tool_versions"] = {s: {"pg_restore_major": str(reports[s]["load"].get("pg_restore", ""))[:20] != "", "server": s} for s in reports}
        want["tool_versions"] = {s: {"pg_restore_major": True, "server": s} for s in reports}
        man = {}
        for s in majors:
            mf = json.load(open(os.path.join(root, "restored-" + s, "manifest.json")))
            man[s] = hashlib.sha256(json.dumps(mf, sort_keys=True).encode()).hexdigest()
            got = {}
            for o in bx["originals"]:
                sha = hashlib.sha256(o["content"].encode()).hexdigest()
                p = os.path.join(root, "restored-" + s, "originals", sha)
                got[o["name"]] = os.path.exists(p) and open(p, "rb").read() == o["content"].encode()
            act[f"originals_bytes_{s}"] = got
            want[f"originals_bytes_{s}"] = {o["name"]: True for o in bx["originals"]}
            revs = {d["kind"]: d["revision_id"] for d in mf["documents"] if d["export"]}
            act[f"document_revisions_{s}"] = {k: revs.get(k) for k in ex["document_revisions"]}
            want[f"document_revisions_{s}"] = ex["document_revisions"]
            docs_ok = all(hashlib.sha256(open(os.path.join(root, "restored-" + s, d["member"]), "rb").read()).hexdigest() == d["sha256"]
                          for d in mf["documents"])
            act[f"documents_sha256_{s}"], want[f"documents_sha256_{s}"] = docs_ok, True
            cfg_ok = all(hashlib.sha256(open(os.path.join(root, "restored-" + s, c["member"]), "rb").read()).hexdigest() == c["sha256"]
                         for c in mf["config"]) and len(mf["config"]) > 0
            act[f"config_sha256_{s}"], want[f"config_sha256_{s}"] = cfg_ok, True
        act["manifest_equal"], want["manifest_equal"] = len(set(man.values())) == 1, True
        # ------------------------------------------------------------------ refusals (BR-INST-1, corrupt artifacts)
        prov16 = restore.LocalProvisioner(h.SERVERS[server], "postgres", dbdir.root, "bnx_brr_")     # the source major
        wk = lambda: tempfile.mkdtemp(dir=root)                                                      # noqa: E731
        ref_args = (vault, ref["object_name"], K.owner_id, prov16)
        refused = {}
        refused["wrong_instance"] = expect_code(bkp.restore_into, *ref_args, "bnx_brr_s12_x" + uuid.uuid4().hex[:6], os.path.join(root, "x1"), wk(),
                                                expect_instance=str(uuid.uuid4()), expect_sha256=ref["object_sha256"])
        other = C1.v2_household(server, "bnx_brw_" + uuid.uuid4().hex[:8], project="synthetic-other-02")
        other.close() if hasattr(other, "close") else None
        refused["other_instance_target"] = expect_code(bkp.restore_into, *ref_args, other.db, os.path.join(root, "x2"), wk(),
                                                       expect_instance=instance_uid)
        drop_db(server, other.db)
        tgt16 = [t for s, t in targets if s == server][0]
        refused["target_exists"] = expect_code(bkp.restore_into, *ref_args, tgt16, os.path.join(root, "x3"), wk(), expect_instance=instance_uid)
        fa = drive_file(m, dw, ref["object_name"])[0]
        bad = bytearray(fa["content"]); bad[len(bad) // 2] ^= 0xFF
        m.g.add("bnx-vault-backups/tampered.age", dw["vault"], bytes(bad))
        refused["tampered_no_digest"] = expect_code(bkp.restore_into, vault, "bnx-vault-backups/tampered.age", K.owner_id, prov16,
                                                    "bnx_brr_s12_t" + uuid.uuid4().hex[:6], os.path.join(root, "x4"), wk())
        refused["tampered_digest"] = expect_code(bkp.restore_into, vault, "bnx-vault-backups/tampered.age", K.owner_id, prov16,
                                                 "bnx_brr_s12_t" + uuid.uuid4().hex[:6], os.path.join(root, "x5"), wk(),
                                                 expect_sha256=ref["object_sha256"])
        act["refusals"] = {k: v.split(":")[0] + (":" + v.split(":")[1] if ":" in v else "") for k, v in refused.items()}
        act["refusals"] = {k: (v if not v.startswith("DECRYPT_FAILED") else "DECRYPT_FAILED") for k, v in act["refusals"].items()}
        want["refusals"] = ex["refusals"]
        neg["refusals_raw"] = refused
        neg["left_targets"] = [d for sv in ("pg16", "pg17") for (d,) in psycopg.connect(h.dsn(sv, "postgres", "postgres"), autocommit=True).execute(
            "select datname from pg_database where datname like 'bnx\\_brr\\_s12\\_x%%' or datname like 'bnx\\_brr\\_s12\\_t%%' "
            "or datname like 'bnx\\_brr\\_s12\\_o%%'").fetchall()]
        act["no_partial_targets"], want["no_partial_targets"] = neg["left_targets"] == [], True
    for s, t in targets:
        drop_db(s, t)
    K.close()
    dbdir.close()
    shutil.rmtree(root, ignore_errors=True)
    e, a = S.flat(want), S.flat(act)
    keys = sorted(set(e) | set(a))
    for k in keys:
        e.setdefault(k, "<absent>")
    R.compare(e, a, keys)
    return {"expected": e, "actual": a, "negative": neg, "db": None, "schema_version": "9084+9990"}


# ------------------------------------------------------------------------------------------------ AT-BR-S30
def sessions(H):
    return definer_all(H, "select count(*) from bnx.member_session")[0][0]


def table_set(H):
    return sorted(r[0] for r in definer_all(H, "select n.nspname || '.' || c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace "
                                               "where c.relkind in ('r','p','m') and n.nspname in (select nspname from bnx.schema_registry)"))


def run_schedule(server, fx, exp, variant):
    """the scheduled runner on the variant's simulated days; returns (act pieces, raw record)"""
    sched = fx["schedule"]
    v = sched["variants"][variant]
    dbdir = DbDir(extra=False)
    K = C15.Keys()
    root = tempfile.mkdtemp(prefix="bnx-s30-")
    clock = SimClock()
    rec = {"firings": [], "watch": [], "status": {}}
    with mock_drive.MockServer() as m:
        H = world(server, fx, dbdir, events=False)
        try:
            dw = drive_world(m)
            C15.register(H, K)
            if v["neon_mode"] != "NATIVE_ONLY":
                H.cmd(H.owner, "set_backup_regime", neon_mode=v["neon_mode"], note="Synthetic: keep one Neon copy of the latest verified point")
            cfg, ctx = exec_ctx(server, H, K, root, m, dw, dbdir, neon_on=True)
            gw = SimGateway(H, clock)
            s0, t0 = sessions(H), table_set(H)
            vault_put = ctx.vault.put_file
            for day in v["days"]:
                if day.get("events_upto"):
                    apply_upto(H, fx, day["events_upto"])
                for i, fault in enumerate(day["firings"]):
                    at = clock_at(day["date"], sched["firings"][i])
                    clock.set(at)
                    if fault == "throttle":
                        m.g.fail_next[("POST", "/upload")] = [429] * 60
                    if fault == "shared":
                        def put_shared(name, src):
                            meta = vault_put(name, src)
                            if name.startswith(bkp.BACKUPS_PREFIX):
                                m.g.share(drive_file(m, dw, name)[0]["id"])
                            return meta
                        ctx.vault.put_file = put_shared
                    out = []
                    with sim_time(clock):
                        rep = scheduled_backup.run(cfg, ctx, gw, gw, out=out.append)
                    ctx.vault.put_file = vault_put
                    m.g.fail_next.clear()
                    before = H.app.call("q_backup_status", H.owner, {})
                    prom = promote(H)                                                  # the Worker tick
                    w = H.worker.call("wrk_backup_watch", {"now": (at + dt.timedelta(minutes=30)).isoformat()})
                    st = H.app.call("q_backup_status", H.owner, {})
                    rec["firings"].append({"date": day["date"], "at": at.isoformat(), "fault": fault,
                                           "steps": {k: [(r.get("status"), r.get("outcome"), str(r.get("reason", ""))[:60]) for r in x.get("results", [])]
                                                     for k, x in rep.items()},
                                           "pending_before_tick": before["pending"], "promoted": list(prom.values()),
                                           "reference": (st["reference"] or {}).get("run_id"), "untrashed": untrashed(m, dw)})
                    rec["watch"].append(w)
                # the Worker's backstop tick after the local day ended
                end = clock_at(day["date"], "23:55")
                rec["watch"].append(H.worker.call("wrk_backup_watch", {"now": (end + dt.timedelta(minutes=10)).isoformat()}))
            rs = runs(H)
            st = H.app.call("q_backup_status", H.owner, {})
            rec["status"] = st
            rec["runs"] = [[str(x) for x in r] for r in rs]
            rec["alerts"] = alerts(H)
            rec["sessions_added"] = sessions(H) - s0
            rec["new_tables"] = sorted(set(table_set(H)) - set(t0))
            rec["leases"] = definer_all(H, "select distinct job_identity_sub, job_identity_email from bnx.exec_lease")
            rec["neon_events"] = [r[0] for r in definer_all(H, "select event from bnx.backup_neon_copy order by id")]
            rec["object_events"] = definer_all(H, "select run_id::text, event from bnx.backup_object_event order by id")
            rec["neon_snapshots"] = sorted(s["name"] for s in m.g.snapshots.values())
            rec["vault"] = vault_objects(m, dw)
            # restore the reference from Drive alone (the Owner key), into a new database, and read it through the app
            ref = st["reference"]
            rec["reference"] = ref
            fr = drive_file(m, dw, ref["object_name"])[0]
            rec["drive_reference"] = {"sha256_equal": hashlib.sha256(fr["content"]).hexdigest() == ref["object_sha256"],
                                      "perms": [p["type"] + ":" + p["role"] for p in fr["perms"]], "trashed": fr["trashed"]}
            prov = restore.LocalProvisioner(h.SERVERS[server], "postgres", dbdir.root, "bnx_brr_")
            tgt = "bnx_brr_s30_" + uuid.uuid4().hex[:8]
            rep = bkp.restore_into(ctx.vault, ref["object_name"], K.owner_id, prov, tgt, os.path.join(root, "restored"),
                                   tempfile.mkdtemp(dir=root), expect_instance=H.uid, expect_sha256=ref["object_sha256"])
            Rh = Restored(server, tgt, H.acs)
            try:
                rec["restored_balances"] = Rh.balances(fx["as_of"])
            finally:
                Rh.close()
            rec["restored_complete"] = rep["complete"]
            drop_db(server, tgt)
            rec["dbs"] = H.db
        finally:
            H.close()
    K.close()
    dbdir.close()
    shutil.rmtree(root, ignore_errors=True)
    return rec


def by_date(rec, ds):
    out = {}
    for r in rec["runs"]:
        if r[1] in ds:
            out.setdefault(r[1], []).append(r[2])
    return out


def s30_finish(want, act, rec, fx, server):
    e, a = S.flat(want), S.flat(act)
    keys = sorted(set(e) | set(a))
    for k in keys:
        e.setdefault(k, "<absent>")
    R.compare(e, a, keys)
    neg = {"firings": rec["firings"], "watch": rec["watch"][-3:], "alerts": rec["alerts"], "leases": rec["leases"],
           "object_events": rec["object_events"], "vault": rec["vault"]}
    return {"expected": e, "actual": a, "negative": neg, "db": rec.get("dbs"), "schema_version": R.schema_version(server, rec["dbs"])}


@R.case("AT-BR-S30", "native_only", "S30_backup_schedule.json")
def s30_native_only(server, fx, exp):
    """Publish A, miss a day, fail B (Drive throttling), fail B again (the uploaded object is not owner-only: it is moved to
    the trash), publish B on the third attempt; A stays the reference until B verifies and goes to the trash afterwards;
    exactly one B publication; distinct alerts; no Neon copy and no dump table in native-only mode; B restored from Drive
    alone equals the oracle's checkpoint B; the monthly drill of A records its time and recovery age; no session."""
    ex = fx["expect"]["native_only"]
    rec = run_schedule(server, fx, exp, "native_only")
    days = [d["date"] for d in fx["schedule"]["variants"]["native_only"]["days"]]
    runs_ = rec["runs"]
    a_id = next(r[0] for r in runs_ if r[1] == days[0] and r[2] == "VERIFIED")
    b_id = next(r[0] for r in runs_ if r[1] == days[2] and r[2] == "VERIFIED")
    lab = {a_id: "A", b_id: "B"}
    act, want = {}, {}
    act["attempts"] = by_date(rec, days)
    want["attempts"] = ex["attempts"]
    act["failure_reasons"] = sorted({r[3] for r in runs_ if r[2] == "FAILED"})
    want["failure_reasons"] = ex["failure_reasons"]
    w_missed = sorted({d for w in rec["watch"] for d in (w.get("missed") or []) if d >= days[0]})
    w_failed = sorted({d for w in rec["watch"] for d in (w.get("day_failed") or []) if d >= days[0]})
    act["missed"], act["day_failed"] = w_missed, w_failed
    want["missed"], want["day_failed"] = ex["missed"], ex["day_failed"]
    act["alert_kinds"] = sorted({k for k, key in rec["alerts"] if k in ("BACKUP_MISSED", "BACKUP_FAILED", "BACKUP_ACCESS_NOT_VERIFIED",
                                                                        "BACKUP_DAY_FAILED") and (key or "") >= days[0]})
    want["alert_kinds"] = ex["alert_kinds"]
    b_day = [f for f in rec["firings"] if f["date"] == days[2]]
    act["reference_during_b_failures"] = sorted({lab.get(f["reference"], f["reference"]) for f in b_day[:2]})
    want["reference_during_b_failures"] = [ex["reference_during_b_failures"]]
    act["reference_after"] = lab.get(rec["reference"]["run_id"])
    want["reference_after"] = ex["reference_after"]
    act["b_publications"] = sum(1 for r, ev in rec["object_events"] if r == b_id and ev == "PUBLISHED")
    want["b_publications"] = ex["b_publications"]
    act["drive_backups_untrashed_during_b_failures"] = sorted({len(f["untrashed"]) for f in b_day[:2]})
    want["drive_backups_untrashed_during_b_failures"] = [ex["drive_backups_untrashed_during_b_failures"]]
    act["drive_backups_untrashed_after"] = len([n for n, t in rec["vault"] if not t])
    want["drive_backups_untrashed_after"] = ex["drive_backups_untrashed_after"]
    act["a_trashed"] = any(r == a_id and ev == "TRASHED" for r, ev in rec["object_events"])
    want["a_trashed"] = ex["a_trashed"]
    act["neon_copies"] = len(rec["neon_snapshots"]) + rec["status"]["neon_copies"] + len(rec["neon_events"])
    want["neon_copies"] = ex["neon_copies"]
    act["new_tables"], want["new_tables"] = len(rec["new_tables"]), ex["new_tables"]
    act["sessions_added"], want["sessions_added"] = rec["sessions_added"], ex["sessions_added"]
    act["job_identity_only"] = [list(x) for x in rec["leases"]] == [[GITHUB_JOB["sub"], GITHUB_JOB["email"]]]
    want["job_identity_only"] = True
    act["drive_reference"] = rec["drive_reference"]
    want["drive_reference"] = {"sha256_equal": True, "perms": ["user:owner"], "trashed": False}
    bexp = W2.flat({"final": exp["steps"]["B"]})
    act["restored_b"] = {"balances": rec["restored_balances"], "complete": rec["restored_complete"]}
    want["restored_b"] = {"balances": {k: bexp[f"balances.{k}"] for k in fx["accounts"]}, "complete": True}
    dr = rec["status"]["drills"]
    act["drill"] = {"outcome": dr[0]["outcome"] if dr else None, "of": lab.get(dr[0]["backup_run_id"]) if dr else None,
                    "recovery_age_hours": str(dr[0]["recovery_age_hours"]) if dr else None,
                    "duration_recorded": bool(dr) and dr[0]["duration_seconds"] is not None,
                    "month_recorded": bool(rec["status"]["drill_months"])}
    want["drill"] = {"outcome": ex["drill"], "of": "A", "recovery_age_hours": ex["drill_recovery_age_hours"], "duration_recorded": True,
                     "month_recorded": True}
    return s30_finish(want, act, rec, fx, server)


@R.case("AT-BR-S30", "managed", "S30_backup_schedule.json")
def s30_managed(server, fx, exp):
    """MANAGED Neon mode (an Owner choice, cmd_set_backup_regime): after each published point the next firing's maintenance
    keeps exactly one application copy in Neon, of the reference (the old copy is deleted before the new one is created,
    within the Free plan's single manual snapshot); the superseded Drive backup goes to the trash."""
    ex = fx["expect"]["managed"]
    rec = run_schedule(server, fx, exp, "managed")
    days = [d["date"] for d in fx["schedule"]["variants"]["managed"]["days"]]
    a_id = next(r[0] for r in rec["runs"] if r[1] == days[0] and r[2] == "VERIFIED")
    b_id = next(r[0] for r in rec["runs"] if r[1] == days[1] and r[2] == "VERIFIED")
    act, want = {}, {}
    act["attempts"], want["attempts"] = by_date(rec, days), ex["attempts"]
    act["neon_snapshots"], want["neon_snapshots"] = len(rec["neon_snapshots"]), ex["neon_snapshots"]
    act["neon_copy_of"] = "B" if rec["neon_snapshots"] == ["bnx-app-" + b_id] else rec["neon_snapshots"]
    want["neon_copy_of"] = ex["neon_copy_of"]
    act["neon_events"], want["neon_events"] = sorted(rec["neon_events"]), ex["neon_events"]
    act["neon_live"], want["neon_live"] = rec["status"]["neon_copies"], 1
    act["a_trashed"] = any(r == a_id and ev == "TRASHED" for r, ev in rec["object_events"])
    want["a_trashed"] = ex["a_trashed"]
    act["sessions_added"], want["sessions_added"] = rec["sessions_added"], ex["sessions_added"]
    act["regime"] = rec["status"]["regime"]["neon_mode"]
    want["regime"] = "MANAGED"
    bexp = W2.flat({"final": exp["steps"]["B"]})
    act["restored_b"] = {"balances": rec["restored_balances"], "complete": rec["restored_complete"]}
    want["restored_b"] = {"balances": {k: bexp[f"balances.{k}"] for k in fx["accounts"]}, "complete": True}
    return s30_finish(want, act, rec, fx, server)


@R.case("AT-BR-S30", "dst", "S30_backup_schedule.json")
def s30_dst(server, fx, exp):
    """Both DST changes of a year with four firings a day at Toronto wall time: one verified point per local date, the
    later firings find the day done, no missed day, only the latest backup left in Drive; no session. The 2026 boundaries
    are checked on the database's date rule (bnx.backup_tier) with the same firing times."""
    ex = fx["expect"]["dst"]
    v = fx["schedule"]["variants"]["dst"]
    rec = run_schedule(server, fx, exp, "dst")
    days = [d["date"] for d in v["days"]]
    act, want = {}, {}
    per = by_date(rec, days)
    act["verified_per_day"] = sorted({len([x for x in per.get(d, []) if x == "VERIFIED"]) for d in days})
    want["verified_per_day"] = [ex["verified_per_day"]]
    act["failed"] = sum(1 for r in rec["runs"] if r[2] == "FAILED")
    want["failed"] = 0
    act["local_dates"] = sorted(per)
    want["local_dates"] = ex["local_dates"]
    act["not_due_later_firings"] = sorted({f["steps"]["BACKUP"][0][2].split(":")[0] + ":" + f["steps"]["BACKUP"][0][2].split(":")[1].strip()
                                           for f in rec["firings"] if f["steps"].get("BACKUP") and f["steps"]["BACKUP"][0][0] != "STAGED"})
    want["not_due_later_firings"] = ["NOT_DUE:DONE_FOR_LOCAL_DATE"]
    window = [d for d in days]
    act["missed_in_window"] = sorted({d for w in rec["watch"] for d in (w.get("missed") or []) + (w.get("day_failed") or []) if d in window})
    want["missed_in_window"] = ex["missed_in_window"]
    act["drive_backups_untrashed_after"] = len([n for n, t in rec["vault"] if not t])
    want["drive_backups_untrashed_after"] = ex["drive_backups_untrashed_after"]
    act["sessions_added"], want["sessions_added"] = rec["sessions_added"], ex["sessions_added"]
    bexp = W2.flat({"final": exp["steps"]["B"]})
    act["restored_latest"] = {"balances": rec["restored_balances"], "complete": rec["restored_complete"]}
    want["restored_latest"] = {"balances": {k: bexp[f"balances.{k}"] for k in fx["accounts"]}, "complete": True}
    # the 2026 boundaries the leaf names: every firing time of each day maps to that local date (DST-safe date rule)
    with psycopg.connect(h.dsn(server, "postgres", "postgres")) as _:
        pass
    H2 = h.Role(server, rec["dbs"], "bnx_worker")
    rule = {}
    try:
        with psycopg.connect(h.dsn(server, "bnx_migrator", rec["dbs"])) as cx:
            cx.execute("set role bnx_definer")
            for d in v["date_rule_days"]:
                ats = [clock_at(d, t) for t in fx["schedule"]["firings"]]
                got = [cx.execute("select bnx.backup_tier(%s)->>'local_date'", (a,)).fetchone()[0] for a in ats]
                rule[d] = sum(1 for g in got if g == d)
    finally:
        H2.close()
    act["date_rule_2026"] = rule
    want["date_rule_2026"] = {d: ex["date_rule_firings_per_day"] for d in v["date_rule_days"]}
    return s30_finish(want, act, rec, fx, server)


# ------------------------------------------------------------------------------------------------ AT-BR-INT-6
def migration_state(server, db):
    with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
        mig = cx.execute("select version, sha256 from bnx.schema_migrations order by version").fetchall()
        sch = [r[0] for r in cx.execute("select nspname from bnx.schema_registry order by 1")]
        cat = cx.execute("select c.relkind::text || ' ' || n.nspname || '.' || c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace "
                         "where n.nspname = any(%s) order by 1", (sch,)).fetchall()
        fns = cx.execute("select n.nspname || '.' || p.proname || ' ' || md5(p.prosrc) from pg_proc p join pg_namespace n on n.oid = p.pronamespace "
                         "where n.nspname = any(%s) order by 1", (sch,)).fetchall()
    return hashlib.sha256(json.dumps([mig, cat, fns], default=str).encode()).hexdigest(), len(mig)


def runner_exit(server, db, dbdir, user="bnx_migrator", *extra):
    import subprocess
    cmd = [sys.executable, os.path.join(h.ROOT, "db", "tools", "run_migrations.py"), "--dsn", h.dsn(server, user, db), "--dir", dbdir.mig, *extra]
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.returncode, (r.stdout.strip().splitlines() or [""])[-1][:300]


OPS = {
    "select_journal": "select count(*) from bnx.journal_line",
    "select_extra": "select count(*) from bnx.br_wp11_extra",
    "insert_extra": "insert into bnx.br_wp11_extra(label) values ('synthetic probe')",
    "read_sequence": "select last_value from bnx.br_wp11_seq",
    "nextval": "select nextval('bnx.br_wp11_seq')",
    "create_table": "create table bnx.br_wp11_probe(i int)",
    "truncate_extra": "truncate bnx.br_wp11_extra",
}


@R.case("AT-BR-INT-6", "migrator_backup_roles", "INT6_roles.json")
def int6(server, fx, exp):
    """Install (bootstrap + every migration) and upgrade (the synthetic 9990 that adds a table and a sequence) as the
    restricted migrator; a bad order, a changed checksum, an injected error and a migration that would let the backup role
    write each abort with the schema and the migration record unchanged; runtime roles cannot run the migrator; the role and
    operation matrix holds; the backup role reads the new table, its rows and the sequence value inside a read-only
    snapshot (and the header facts carry the table) and cannot write anything."""
    ex = fx["expect"]
    xm = fx["extra_migration"]
    dbdir = DbDir(start=xm["start"], extra=False)
    db = "bnx_br_int6_" + uuid.uuid4().hex[:6]
    act, want, neg = {}, {}, {}
    try:
        h.bootstrap(server, db)
        r = h.migrate(server, db, mdir=dbdir.mig, check=False)          # install as bnx_migrator (and the B003 installer step)
        act["install_exit"] = r.returncode if r.returncode else 0
        want["install_exit"] = ex["install_exit"]
        dbdir.write("9990_br_wp11_extra.sql", EXTRA_SQL.format(start=xm["start"]))
        code, last = runner_exit(server, db, dbdir)
        act["upgrade_exit"], want["upgrade_exit"] = code, ex["upgrade_exit"]
        with psycopg.connect(h.dsn(server, "bnx_migrator", db)) as cx:
            cx.execute("set role bnx_definer")
            for lab in xm["rows"]:
                cx.execute("insert into bnx.br_wp11_extra(label) values (%s)", (lab,))
            cx.commit()
            act["privilege_violations"] = len(cx.execute("select bnx.audit_privileges()->'violations'").fetchone()[0])
        want["privilege_violations"] = ex["privilege_violations"]
        base, nmig = migration_state(server, db)
        refused, unchanged = {}, {}
        # a bad order: a new file sorts before an applied one
        p = dbdir.write("9985_br_wp11_late.sql", "create table bnx.br_wp11_late(i int);\ninsert into bnx.table_class values ('br_wp11_late','M');\n")
        refused["bad_order"] = runner_exit(server, db, dbdir)
        os.remove(p)
        unchanged["bad_order"] = migration_state(server, db)[0] == base
        # a changed checksum of an applied file
        good = open(os.path.join(dbdir.mig, "9990_br_wp11_extra.sql")).read()
        dbdir.write("9990_br_wp11_extra.sql", good + "-- edited after it was applied\n")
        refused["changed_checksum"] = runner_exit(server, db, dbdir)
        dbdir.write("9990_br_wp11_extra.sql", good)
        unchanged["changed_checksum"] = migration_state(server, db)[0] == base
        # an injected error inside the next migration: rolled back as a whole
        p = dbdir.write("9991_br_wp11_next.sql", "create table bnx.br_wp11_next(i int);\ninsert into bnx.table_class values ('br_wp11_next','M');\n")
        refused["injected_error"] = runner_exit(server, db, dbdir, "bnx_migrator", "--inject-failure", "9991")
        os.remove(p)
        unchanged["injected_error"] = migration_state(server, db)[0] == base
        # a migration that would let the backup role write: the privilege audit refuses it, rolled back
        p = dbdir.write("9991_br_wp11_grant.sql", "grant insert on bnx.br_wp11_extra to bnx_backup;\n")
        refused["backup_write_grant"] = runner_exit(server, db, dbdir)
        os.remove(p)
        unchanged["backup_write_grant"] = migration_state(server, db)[0] == base
        act["grant_refusal_reason"] = "privilege audit" if "privilege audit" in refused["backup_write_grant"][1] else refused["backup_write_grant"][1]
        want["grant_refusal_reason"] = ex["grant_refusal_reason"]
        # the same grant made outside the migrator (drift): the end-of-run audit finds it with nothing pending
        with psycopg.connect(h.dsn(server, "bnx_migrator", db)) as cx:
            cx.execute("set role bnx_definer")
            cx.execute("grant insert on bnx.br_wp11_extra to bnx_backup")
            cx.commit()
        refused["backup_write_drift"] = runner_exit(server, db, dbdir)
        with psycopg.connect(h.dsn(server, "bnx_migrator", db)) as cx:
            cx.execute("set role bnx_definer")
            cx.execute("revoke insert on bnx.br_wp11_extra from bnx_backup")
            cx.commit()
        unchanged["backup_write_drift"] = migration_state(server, db)[0] == base
        # runtime roles cannot migrate (a pending file is present, so a run that could migrate would apply it)
        p = dbdir.write("9991_br_wp11_runtime.sql", "create table bnx.br_wp11_runtime(i int);\ninsert into bnx.table_class values ('br_wp11_runtime','M');\n")
        for r in ("bnx_app", "bnx_worker", "bnx_backup"):
            refused["runtime_" + r.split("_")[1]] = runner_exit(server, db, dbdir, r)
        neg["runtime_as_expect_user"] = runner_exit(server, db, dbdir, "bnx_app", "--expect-user", "bnx_app")
        os.remove(p)
        unchanged["runtime"] = migration_state(server, db)[0] == base
        act["refusals"] = {k: v[0] for k, v in refused.items()}
        want["refusals"] = ex["refusals"]
        neg["refusal_lines"] = {k: v[1] for k, v in refused.items()}
        act["unchanged_after_refusals"] = all(unchanged.values()) and neg["runtime_as_expect_user"][0] != 0
        want["unchanged_after_refusals"] = ex["unchanged_after_refusals"]
        neg["unchanged"] = unchanged
        # the role and operation matrix (each operation in its own transaction, rolled back)
        matrix = {}
        for role in ex["matrix"]:
            h.role_slot(server, role) if role == "bnx_backup" else None
            with psycopg.connect(h.dsn(server, role, db)) as cx:
                row = {}
                for op, q in OPS.items():
                    try:
                        cx.execute(q)
                        row[op] = "allowed"
                    except psycopg.Error:
                        row[op] = "denied"
                    cx.rollback()
                matrix[role] = row
        act["matrix"], want["matrix"] = matrix, ex["matrix"]
        # the backup role inside its read-only snapshot: the new table, its rows, the sequence value, the header facts
        h.role_slot(server, "bnx_backup")
        with psycopg.connect(h.dsn(server, "bnx_backup", db)) as bk:
            bk.execute("begin isolation level repeatable read read only")
            n = bk.execute("select count(*) from bnx.br_wp11_extra").fetchone()[0]
            lv = bk.execute("select last_value from bnx.br_wp11_seq").fetchone()[0]
            facts = bk.execute("select bnx.bkp_header_facts()").fetchone()[0]
            writes = {}
            for op in ("insert_extra", "nextval", "truncate_extra", "create_table"):
                bk.execute("savepoint s")
                try:
                    bk.execute(OPS[op]); writes[op] = "allowed"
                except psycopg.Error as e:
                    writes[op] = e.sqlstate
                bk.execute("rollback to savepoint s")
            bk.rollback()
        act["backup_reads"] = {"extra_rows": n, "extra_sequence_last_value": lv,
                               "header_has_extra_table": facts["tables"].get("bnx.br_wp11_extra", {}).get("rows") == n}
        want["backup_reads"] = ex["backup_reads"]
        act["backup_writes"], want["backup_writes"] = writes, ex["backup_writes"]   # 25006 read-only; nextval checks privilege first
        act["migrations_after"], want["migrations_after"] = migration_state(server, db)[1], nmig
    finally:
        drop_db(server, db)
        dbdir.close()
    e, a = S.flat(want), S.flat(act)
    keys = sorted(set(e) | set(a))
    for k in keys:
        e.setdefault(k, "<absent>")
    R.compare(e, a, keys)
    return {"expected": e, "actual": a, "negative": neg, "db": db, "schema_version": "9084+9990"}
