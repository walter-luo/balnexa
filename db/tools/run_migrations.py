#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Balnexa migration runner (R6.2-R1, AUD-049).

Connects as the restricted migrator identity (bnx_migrator: LOGIN, NOINHERIT, member of bnx_definer WITH INHERIT FALSE,
SET TRUE). Every migration runs in ONE transaction:  SET LOCAL ROLE bnx_definer -> file -> schema_migrations row ->
apply_grants() -> audit_privileges() must report zero violations -> COMMIT.  Any error rolls back the whole migration.

Fail-closed rules
  * the connected session must be bnx_migrator (unless --expect-user names another non-superuser identity);
  * the session must not be superuser and must not inherit privileges;
  * two ordered lanes (S4 V1.2 UA §6.2, S4B-F01): the core lane 0001-8999 and the conversion/extension lane 9000-9999.
    Within each lane the applied versions must equal a prefix of that lane's ordered file list and every applied SHA-256
    must match its file (a tampered or removed applied migration aborts BEFORE anything is applied). Pending core files
    are applied first, then pending lane-9 files; a lane-9 file may therefore follow any core version;
  * the conversion migration 9001 is never applied after an extension migration 9002+ (CONVERSION_AFTER_EXTENSION);
  * before the first extension migration (9002+) is applied, bootstrap B002 must be present: bnx.schema_bootstrap has
    'B002', the four S4 schemas exist owned by bnx_definer and bnx_backup holds USAGE on them (else BOOTSTRAP_MISSING);
  * before 9011 is applied, bootstrap B003 must be present: bnx.schema_bootstrap has 'B003' and bnx.audit_event is
    owned by balnexa_audit_owner (G0 finding F-01). Pending migrations before 9011 are applied first; the runner then stops
    with BOOTSTRAP_MISSING (exit 6) and names the file to run;
  * Draft-04 0001 (privileged bootstrap) and 0007 (needed RESET ROLE) are refused: they are superseded by
    db/bootstrap/B001_bootstrap.sql and 0101; the originals are kept unchanged in db/history/draft04.

  * the directory holds only migration files named <4 digits>_<lower-case name>.sql, no version twice (PR86-C02); with
    --manifest it must hold exactly the manifest's files with their SHA-256, checked on the bytes that are applied.

After the last migration (9096 or later applied) the planner statistics are refreshed in a transaction of their own; a failure
there is a WARN line and never undoes or fails the migrations.

Usage: run_migrations.py --dsn "host=... port=... user=bnx_migrator dbname=..." [--dir DIR] [--upto NNNN]
                         [--inject-failure NNNN] [--log FILE] [--manifest FILE]
"""
import argparse, hashlib, json, os, re, sys

EXT_FROM = "9000"          # first version of the conversion/extension lane
S4_FROM = "9002"           # first S4 extension migration (needs bootstrap B002)
S4_SCHEMAS = ("bnx_doc", "bnx_intake", "bnx_tax", "bnx_fed")
B003_FROM = "9011"         # first migration that needs bootstrap B003 (audit table owned by balnexa_audit_owner)
REFUSED = {"0001": "superseded by db/bootstrap/B001_bootstrap.sql", "0007": "superseded by 0101_grants_r1.sql"}


class Stop(Exception):
    """a refusal of the runner: rc is its exit code, the message its FAIL line"""
    def __init__(self, rc, msg):
        super().__init__(msg)
        self.rc = rc


def log(fh, msg):
    print(msg)
    if fh:
        fh.write(msg + "\n"); fh.flush()


FILE_RE = re.compile(r"^(\d{4})_[a-z0-9_]+\.sql$")


def inventory(mdir):
    """-> the migration file names of mdir, sorted; the one inventory that both the release checks
    (deploy/upgrade_release.py, tools/s4/release_manifest.py) and this runner use (PR86-C02). Anything in the directory that
    is not exactly <4 digits>_<lower-case name>.sql, a sub-directory, or a version listed twice stops the run before
    anything is applied."""
    bad, files, seen = [], [], {}
    for f in sorted(os.listdir(mdir)):
        if not os.path.isfile(os.path.join(mdir, f)) or not FILE_RE.match(f):
            bad.append(f)
            continue
        seen.setdefault(f[:4], []).append(f)
        files.append(f)
    if bad:
        raise Stop(2, "FAIL malformed migration directory: not a migration file name " + ", ".join(bad[:5]))
    dup = sorted(v for v, fs in seen.items() if len(fs) > 1)
    if dup:
        raise Stop(2, "FAIL duplicate migration version " + ", ".join(f"{v} ({' '.join(seen[v])})" for v in dup[:5]))
    for f in files:
        if f[:4] in REFUSED:
            raise Stop(2, f"FAIL refused migration {f}: {REFUSED[f[:4]]}")
    return files


def load(mdir, upto=None, expected=None):
    """-> (bodies, hashes, names) of the migration files in mdir, keyed by version. With expected ({file name: sha256}, the
    signed release manifest's list), the directory must hold exactly those files with those hashes, checked on the bytes that
    are then applied (PR86-C02: the checked set is the executed set)."""
    files = inventory(mdir)
    raw = {f: open(os.path.join(mdir, f), "rb").read() for f in files}
    if expected is not None:
        extra = sorted(set(files) - set(expected))
        missing = sorted(set(expected) - set(files))
        changed = sorted(f for f in files if f in expected and hashlib.sha256(raw[f]).hexdigest() != expected[f])
        if extra or missing or changed:
            raise Stop(2, "FAIL migrations differ from the release manifest: " + "; ".join(
                f"{k} {', '.join(v[:3])}" for k, v in (("not listed", extra), ("missing", missing), ("changed", changed)) if v))
    if upto:
        files = [f for f in files if f[:4] <= upto]
    bodies = {f[:4]: raw[f] for f in files}
    return bodies, {v: hashlib.sha256(b).hexdigest() for v, b in bodies.items()}, {f[:4]: f for f in files}


def manifest_list(path):
    """{file name: sha256} of the migrations a release manifest lists"""
    return {x["file"]: x["sha256"] for x in json.load(open(path, encoding="utf-8"))["migrations"]}


def plan(cur, bodies, hashes, names, emit):
    """Read only, with the role bnx_definer in effect: the applied versions of each lane must be a prefix of its files with
    the files' SHA-256, and before an extension migration (9002+) bootstrap B002 must be present -> the pending versions,
    core lane first. emit receives the skip lines."""
    cur.execute("select version, sha256 from bnx.schema_migrations order by version")
    have = dict(cur.fetchall())
    core_files = sorted(v for v in bodies if v < EXT_FROM)
    ext_files = sorted(v for v in bodies if v >= EXT_FROM)
    core_applied = sorted(v for v in have if v < EXT_FROM)
    ext_applied = sorted(v for v in have if v >= EXT_FROM)
    for lane, files_, applied_ in (("core", core_files, core_applied), ("extension", ext_files, ext_applied)):
        if applied_ != files_[:len(applied_)]:
            extra = [v for v in applied_ if v not in bodies]
            code = "CONVERSION_AFTER_EXTENSION " if lane == "extension" and "9001" in files_ and "9001" not in applied_ else ""
            raise Stop(4, f"FAIL {code}{lane} lane: applied versions {applied_} are not a prefix of files {files_} "
                          f"(missing files: {extra})")
    for v in core_applied + ext_applied:
        if have[v] != hashes[v]:
            raise Stop(5, f"FAIL {names[v]}: applied sha256 {have[v][:16]} != file {hashes[v][:16]} (migrations are immutable)")
        emit(f"skip  {names[v]} sha256={hashes[v][:16]} (applied, verified)")
    pending = core_files[len(core_applied):] + ext_files[len(ext_applied):]
    if any(v >= S4_FROM for v in pending):
        cur.execute("select exists (select 1 from bnx.schema_bootstrap where version = 'B002')")
        b002 = cur.fetchone()[0]
        cur.execute("select count(*) from pg_namespace where nspname = any(%s) and pg_get_userbyid(nspowner) = 'bnx_definer' "
                    "and has_schema_privilege('bnx_backup', oid, 'USAGE')", (list(S4_SCHEMAS),))
        nsch = cur.fetchone()[0]
        if not b002 or nsch != len(S4_SCHEMAS):
            raise Stop(6, f"FAIL BOOTSTRAP_MISSING: B002 row={b002}, S4 schemas owned by bnx_definer with backup USAGE={nsch}/"
                          f"{len(S4_SCHEMAS)}; run db/bootstrap/B002_bootstrap_s4.sql as the installer first")
    return pending


def check_b003(cur, v):
    """before 9011: bootstrap B003 (role bnx_definer in effect)"""
    cur.execute("select exists (select 1 from bnx.schema_bootstrap where version = 'B003'), "
                "coalesce((select pg_get_userbyid(relowner) from pg_class where oid = to_regclass('bnx_audit.audit_event')), '')")
    b003, aowner = cur.fetchone()
    if not b003 or aowner != "balnexa_audit_owner":
        raise Stop(6, f"FAIL BOOTSTRAP_MISSING: B003 row={b003}, bnx_audit.audit_event owner={aowner or 'none'} (expected balnexa_audit_owner); "
                      f"migrations before {v} are applied; run db/bootstrap/B003_audit_owner.sql as the installer, then run "
                      f"this runner again")


def apply_one(cur, v, body, sha, inject=None):
    """One migration inside the caller's transaction (no commit): role bnx_definer -> file -> schema_migrations row ->
    apply_grants() -> audit_privileges() with zero violations. -> (session_user, current_user)"""
    cur.execute("select pg_advisory_xact_lock(hashtext('bnx.migrations'))")
    cur.execute("set local role bnx_definer")
    cur.execute("select count(*) from bnx.schema_migrations where version = %s", (v,))
    if cur.fetchone()[0]:
        raise RuntimeError(f"{v} applied concurrently")
    cur.execute(body.decode("utf-8"))
    cur.execute("set local role bnx_definer")   # a file may not leave the session in another role
    cur.execute("insert into bnx.schema_migrations(version, sha256) values (%s, %s)", (v, sha))
    if inject == v:
        cur.execute("select 1/0  -- injected failure")
    cur.execute("select to_regprocedure('bnx.apply_grants()') is not null")
    if cur.fetchone()[0]:
        cur.execute("select bnx.apply_grants()")
        cur.execute("select bnx.audit_privileges()")
        audit = cur.fetchone()[0]
        if audit["violations"]:
            raise RuntimeError("privilege audit: " + json.dumps(audit["violations"])[:2000])
    cur.execute("select session_user, current_user")
    return cur.fetchone()


def refresh_statistics(cx):
    """Planner statistics after the migrations are committed (bnx.refresh_statistics(), 9096), in a transaction of its own.
    -> 'REFRESHED', 'NOT_AVAILABLE' (a schema before 9096) or 'FAILED: ...'. Statistics decide how fast a report is, never what
    it says, so a failure is returned for the operator and raises nothing."""
    import psycopg
    try:
        with cx.transaction():
            cx.execute("set local role bnx_definer")
            cx.execute("set local lock_timeout = '15s'")
            if not cx.execute("select to_regprocedure('bnx.refresh_statistics()') is not null").fetchone()[0]:
                return "NOT_AVAILABLE"
            cx.execute("select bnx.refresh_statistics()")
        return "REFRESHED"
    except psycopg.Error as e:
        return f"FAILED: {type(e).__name__}: {str(e).strip().splitlines()[0][:200]}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dsn", required=True)
    ap.add_argument("--dir", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "migrations"))
    ap.add_argument("--upto")
    ap.add_argument("--inject-failure", help="raise after applying this version's body (atomicity test)")
    ap.add_argument("--expect-user", default="bnx_migrator")
    ap.add_argument("--log")
    ap.add_argument("--manifest", help="a release manifest: the directory must hold exactly its migrations with their hashes")
    a = ap.parse_args()
    fh = open(a.log, "a", encoding="utf-8") if a.log else None
    try:
        run(a, fh)
    except Stop as e:
        log(fh, str(e))
        sys.exit(e.rc)


def run(a, fh):
    bodies, hashes, names = load(a.dir, a.upto, manifest_list(a.manifest) if a.manifest else None)
    import psycopg      # here, so the release tools can use the inventory without a database driver
    with psycopg.connect(a.dsn, autocommit=False) as cx:
        cur = cx.cursor()
        cur.execute("select session_user, current_user, r.rolsuper, r.rolinherit, version() from pg_roles r "
                    "where r.rolname = session_user")
        su, cu, sup, inh, ver = cur.fetchone()
        log(fh, f"session_user={su} current_user={cu} rolsuper={sup} rolinherit={inh}")
        log(fh, f"server={ver}")
        if su != a.expect_user or sup or inh:
            raise Stop(3, f"FAIL identity: expected non-superuser NOINHERIT {a.expect_user}")
        cur.execute("set local role bnx_definer")
        try:
            pending = plan(cur, bodies, hashes, names, lambda m: log(fh, m))
        finally:
            cx.rollback()
        b003_checked = False
        for v in pending:
            if v >= B003_FROM and not b003_checked:
                cur.execute("set local role bnx_definer")
                try:
                    check_b003(cur, v)
                finally:
                    cx.rollback()
                b003_checked = True
            try:
                s2, c2 = apply_one(cur, v, bodies[v], hashes[v], a.inject_failure)
                cx.commit()
                log(fh, f"apply {names[v]} sha256={hashes[v][:16]} session_user={s2} current_user={c2}")
            except Exception as e:  # noqa: BLE001 - every failure is fatal and rolled back
                cx.rollback()
                raise Stop(6, f"FAIL {names[v]}: {type(e).__name__}: {str(e).strip().splitlines()[0][:400]} (rolled back)") from None
        cur.execute("set local role bnx_definer")
        cur.execute("select count(*), max(version) from bnx.schema_migrations")
        n, mx = cur.fetchone()
        audit = None
        cur.execute("select to_regprocedure('bnx.audit_privileges()') is not null")
        if cur.fetchone()[0]:
            cur.execute("select bnx.audit_privileges()")
            audit = cur.fetchone()[0]
        cx.rollback()
        if audit and audit["violations"]:
            raise Stop(7, "FAIL privilege audit: " + json.dumps(audit["violations"])[:2000])
        st = refresh_statistics(cx)
        if st != "NOT_AVAILABLE":
            log(fh, f"statistics {st}" if st == "REFRESHED" else f"WARN statistics {st}")
        log(fh, f"OK migrations={n} head={mx} privilege_violations={len(audit['violations']) if audit else 'n/a'}")


if __name__ == "__main__":
    main()
