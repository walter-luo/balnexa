#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""The production upgrade of one Balnexa instance to a release (BR V2.1 BR-OPS-2, BR-OPS-3, BR-OPS-4; migration 9089;
docs/v2/WP14_Release.md, docs/v2/WP14_Production_Upgrade_Runbook.md; review findings PR86-F01..F05).

Runs as the migrator identity (``bnx_migrator``) and never touches another database. It checks the release before anything
changes, then upgrades:

  1. the release, before connecting: --release must be the Worker release the release manifest was built for (worker.version);
     every migration the manifest lists must be in --dir with the SHA-256 the manifest gives, and --dir must hold no other
     migration, and nothing else: one inventory (db/tools/run_migrations.py inventory: <4 digits>_<name>.sql, no version twice)
     that the runner applies again under the same check (RELEASE_MISMATCH; PR86-C02); the executable source this tool runs from (deploy/, the runner, the Worker, the Executor, the
     PWA, the bootstrap files: tools/s4/release_sign.py SOURCE) must equal the manifest's list (SOURCE_MISMATCH); the tree must
     be a git checkout of --commit (COMMIT_MISMATCH); and the manifest must carry a valid signature of the Owner's release key
     (RELEASE_UNSIGNED). The key is never named by the caller (PR86-C01): it is release/release-signing.pub as committed at the
     Owner-created tag refs/tags/<release>, which must name --commit both in the checkout and on the Owner's repository
     (RELEASE_REPOSITORY; RELEASE_TAG_MISSING, RELEASE_TAG_MISMATCH, RELEASE_TAG_UNVERIFIED, RELEASE_KEY_MISSING,
     RELEASE_KEY_MISMATCH). The target schema head is the manifest's
     newest migration. A database newer than the release is refused (SCHEMA_NEWER).
  2. the first upgrade (a schema before 9089 has no in-app authorizations): --first-upgrade with the Owner's signed
     PRODUCTION_DEPLOY statement (--authorization FILE, made with tools/s4/release_sign.py authorize on the Owner's machine; the
     status command shows the instance uid and the latest verified backup it must name). It runs as ONE transaction, so it is
     either complete or not there at all:
       a. the business tables (every table the business class of migration 9088 does not mark non-business, read from the
          verified release) are locked IN EXCLUSIVE MODE (reads go on, writes wait; --lock-timeout, then
          PRE_UPGRADE_FREEZE_TIMEOUT): from here to the commit no other session can change business data. The records of the
          backups and of their restore drills (BACKUP_RECORDS) are locked with them: a backup being recorded is waited for, and
          which backup is the latest cannot change until the commit (R03-N03);
       b. under the lock: the statement must verify with the public key and name this release, commit, manifest and instance,
          within its dates (FIRST_UPGRADE_AUTHORIZATION_*); its backup must be the latest VERIFIED backup with a PASS restore
          drill, at the current ledger version, and every business table must equal the backup's header facts
          (PRE_UPGRADE_BACKUP_*);
       c. the pending migrations (db/tools/run_migrations.py rules: applied prefix and hashes, bootstrap checks, grants and
          privilege audit after each), bnx.release_upgrade_record_first (the run, RELEASE_CANDIDATE, and the used
          PRODUCTION_DEPLOY) and bnx.release_upgrade_complete (COMPLETED at the target head with the audit chain intact);
       d. COMMIT. A refusal or failure at any point rolls everything back: the schema stays at its head, no record and no
          authorization exist, and the same command can be run again.
  3. later upgrades (the schema has the upgrade record): ONE transaction in the same way (R03-02). They need the Owner's
     signed statement too (--authorization FILE, the file the release gate checked; SIGNED_AUTHORIZATION_REQUIRED). The business
     tables and the backup records are locked first; under the locks the statement must verify and name this release, commit,
     manifest and instance, within its dates (SIGNED_AUTHORIZATION_INVALID, _MISMATCH); bnx.release_upgrade_begin consumes an AVAILABLE in-app PRODUCTION_DEPLOY recorded by the
     Owner for this release on this instance (9089: OWNER_AUTHORIZATION_MISSING otherwise) and requires the latest verified
     backup, a PASS restore drill of it and business tables equal to it (PRE_UPGRADE_BACKUP_*); that backup must be the one the
     statement names (PRE_UPGRADE_BACKUP_MISMATCH: a later backup needs a new statement); then the pending migrations,
     bnx.release_upgrade_complete and COMMIT. Until the commit every other session sees the old schema and waits to write; there
     is no state with some of the migrations. A refusal, a failure or a lost connection rolls everything back: the schema stays
     at its head, no run is recorded, the authorization stays AVAILABLE and the same command can be run again.
     A run that an older version of this tool (which committed each migration) left open is not resumed: when nothing was applied
     since it began it is closed FAILED and a new authorization is needed; when migrations were applied the tool refuses
     (UPGRADE_INTERRUPTED: restore the pre-upgrade backup).

An instance installed at a release that has the upgrade record (deploy/install_instance.py on an empty database, as production
was at V2.0-R02) has no run, because nothing was upgraded. Its first upgrade is a later upgrade (step 3) as long as no migration
was applied after the installation (installed_unchanged); the signed route of step 2 does not apply to it. Its run records what
the installation was (installation_facts). These facts and the migration hashes, which must equal the release's files, show that
the schema is the installed one; they do not show that no other copy of the same database exists. A copy that keeps the identity,
the backup record and the authorization is the same instance to this tool (same-instance recovery); a database restored as a new
instance is refused.

UP_TO_DATE is reported only when the schema is at the target and a COMPLETED run of this release to the target exists. A
schema whose head is not the one the newest ended run recorded (migrations applied without this tool) is refused
(FIRST_UPGRADE_UNRECORDED, UPGRADE_UNRECORDED): restore the pre-upgrade backup and upgrade with the tool. Deploy order
(manifest rule R3): the Worker of the release is deployed first; it refuses requests until the upgrade commits, because it does
not support the old schema (fail closed), so the upgrade runs in a quiet window.

After the commit, and again when the release is found UP_TO_DATE, the planner statistics are refreshed in a transaction of
their own (bnx.refresh_statistics(), 9096); "statistics" in the result says REFRESHED or FAILED: a failure never undoes the
upgrade, and running the same command again repeats the refresh.

Usage:
  upgrade_release.py --dsn "host=… dbname=… user=bnx_migrator …" --release V2.0-R01 --commit SHA40 --authorization FILE [--lock-timeout 15s]
  upgrade_release.py --dsn … --release V2.0-R01 --commit SHA40 --first-upgrade --authorization FILE [--lock-timeout 15s]
  upgrade_release.py --dsn … status
Exit 0 on success or when already at the release, 2 when a step is refused (REFUSED CODE: detail on stderr), 1 on any other
failure (a failed migration, a connection that is not the migrator's)."""
import argparse
import hashlib
import json
import os
import re
import sys

import psycopg

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
MIGRATIONS = os.path.join(ROOT, "db", "migrations")
MANIFEST = os.path.join(ROOT, "release", "manifest.json")
# Tests only (AT-BR-LIFE upgrade_tool): an in-process function (release, commit) -> public key path that stands in for the
# production trust anchor with a synthetic key. No command-line option and no environment variable reaches it (PR86-C01).
TEST_TRUST = None
RECORD_FROM = "9089"
CLASSES_FROM = "9088"      # the migration that classes every table as business or not (bnx.clean_start_class)
CLASS_ROW = re.compile(r"\('([a-z_]+\.[a-z0-9_]+)', '(?:CLEAR|KEEP|PARTIAL)', (true|false),")
SCHEMAS = ("bnx", "bnx_doc", "bnx_intake", "bnx_tax", "bnx_fed", "bnx_audit")
BACKUP_RECORDS = ("bnx.backup_run", "bnx.restore_drill")      # the latest verified backup and its drill are read from these
INJECT = ("after_migrations", "after_record", "before_commit")

sys.path.insert(0, os.path.join(ROOT, "tools", "s4"))
sys.path.insert(0, os.path.join(ROOT, "db", "tools"))
import release_sign  # noqa: E402
RELEASE_REPOSITORY = release_sign.RELEASE_REPOSITORY     # the Owner's repository: its tags are the Owner's releases
import run_migrations as RM  # noqa: E402


class Refused(Exception):
    pass


class Injected(Exception):
    pass


def connect(dsn):
    cx = psycopg.connect(dsn, autocommit=False)
    if cx.execute("select session_user").fetchone()[0] != "bnx_migrator":
        cx.close()
        raise Refused("FORBIDDEN: the upgrade runs as bnx_migrator")
    cx.execute("set role bnx_definer")
    cx.commit()
    return cx


def q(cx, sql, args=()):
    """one statement in the open transaction; a database refusal (bnx.fail) rolls it back and becomes Refused(code: detail)"""
    try:
        r = cx.execute(sql, args).fetchone()
        return r[0] if r else None
    except psycopg.Error as e:
        cx.rollback()
        d = e.diag
        msg = d.message_primary or str(e)
        raise Refused(f"{msg}: {d.message_detail}" if d.message_detail else msg) from None


def sha256(p):
    with open(p, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def check_release(a):
    """-> target head. Refused when the release, its manifest, the migration files, the executable source, the checkout or
    the signature disagree"""
    m = json.load(open(a.manifest, encoding="utf-8"))
    version = (m.get("worker") or {}).get("version")      # the release is the Worker release the manifest was built for
    if version != a.release:
        raise Refused(f"RELEASE_MISMATCH: the manifest is {version}, not {a.release}")
    listed = {x["file"]: x["sha256"] for x in m["migrations"]}
    try:
        files = RM.inventory(a.dir)     # the runner's own inventory: malformed names and duplicate versions are refused here
    except RM.Stop as e:
        raise Refused(f"RELEASE_MISMATCH: {str(e)[5:]}") from None
    extra = sorted(set(files) - set(listed))
    missing = sorted(set(listed) - set(files))
    changed = sorted(f for f in set(files) & set(listed) if sha256(os.path.join(a.dir, f)) != listed[f])
    if extra or missing or changed:
        raise Refused("RELEASE_MISMATCH: " + "; ".join(f"{k} {v[:3]}" for k, v in
                                                         (("not in the manifest", extra), ("missing", missing), ("changed", changed)) if v))
    src = release_sign.check_source(a.manifest, ROOT)
    if src:
        raise Refused("SOURCE_MISMATCH: the executable source differs from the manifest: " + ", ".join(src[:5]))
    r = release_sign.git_isolated(["rev-parse", "--verify", "HEAD"], cwd=ROOT)
    at = r.stdout.decode().strip() if r.returncode == 0 else None
    if at != a.commit:
        raise Refused(f"COMMIT_MISMATCH: the tool runs from {'commit ' + at if at else 'a tree that is not a git checkout'}, "
                      f"not the release commit {a.commit}")
    a.public = trusted_key(a)
    ok, why = release_sign.verify(a.public, a.manifest)
    if not ok:
        raise Refused(f"RELEASE_UNSIGNED: the manifest signature is {why} (release_sign.py sign with the Owner's key of the tag)")
    a.listed = listed
    return max(f[:4] for f in listed)


def owner_tag(release, repository=RELEASE_REPOSITORY):
    """-> the commit the Owner's repository tags as the release, or None (release_sign.owner_tag)"""
    return release_sign.owner_tag(release, repository)


def trusted_key(a, root=None, repository=None):
    """-> the Owner's release-signing public key for this release (PR86-C01): committed at the Owner-created tag, which must
    name the release commit in this checkout and on the Owner's repository (release_sign.owner_release_key, the same check as
    the release gate and the installer). root and repository are for in-process tests only (default: this checkout and
    RELEASE_REPOSITORY); no command-line option or environment variable reaches them."""
    if TEST_TRUST is not None:
        return TEST_TRUST(a.release, a.commit)
    pub, why = release_sign.owner_release_key(root or ROOT, a.release, a.commit, repository or RELEASE_REPOSITORY)
    if why:
        raise Refused(why)
    return pub


def head(cx):
    return q(cx, "select max(version) from bnx.schema_migrations where version >= '9000'")


def has_record(cx):
    return q(cx, "select to_regprocedure('bnx.release_upgrade_begin(text,text,text,text)') is not null")


def status(cx):
    if not has_record(cx):
        b = cx.execute("select run_id::text from bnx.backup_run where outcome = 'VERIFIED' "
                       "order by ended_at desc nulls last, recorded_at desc limit 1").fetchone()
        r = {"schema_head": head(cx), "runs": [], "record": f"before {RECORD_FROM}: no upgrade record",
             "instance_uid": q(cx, "select instance_uid::text from bnx.instance_identity"),
             "latest_verified_backup": b[0] if b else None}
    else:
        r = q(cx, "select bnx.release_upgrade_status()")
    cx.rollback()
    return r


def installed_unchanged(cx):
    """whether this instance was installed (deploy/install_instance.py) on the schema head it is at now. The installer applies
    the migrations and then creates the instance, and records no upgrade run: an instance created by the installer
    (origin install_v2) at or after its newest migration has never been migrated since, so its first upgrade follows the rules of the
    later upgrades. A migration applied after the installation without this tool is newer than the instance."""
    r = q(cx, "select i.origin = 'install_v2' and (select max(m.applied_at) from bnx.schema_migrations m) <= i.created_at "
              "from bnx.instance_identity i")
    cx.rollback()
    return bool(r)


def installation_facts(cx):
    """what the instance is before its first upgrade, kept in that run's completion detail (R03-11): how and when it was
    created, its newest migration, and the SHA-256 of its applied migrations (one line "<version> <sha256>" each, by version)"""
    o, uid, at = cx.execute("select origin, instance_uid::text, created_at from bnx.instance_identity").fetchone()
    rows = cx.execute("select version, sha256, applied_at from bnx.schema_migrations").fetchall()
    inv = "\n".join(f"{v} {h}" for v, h, _ in sorted(rows, key=lambda r: r[0].encode()))
    return {"origin": o, "instance_uid": uid, "created_at": at.isoformat(), "newest_migration_at": max(r[2] for r in rows).isoformat(),
            "schema_head": max(r[0] for r in rows if r[0] >= "9000"), "inventory_sha256": hashlib.sha256(inv.encode()).hexdigest()}


def letters(hexstr):
    """hex as the letters a-p: the upgrade record's reference names the key and the statement without digit runs, which the
    SIN guard on the reference would otherwise read by chance"""
    return hexstr.translate(str.maketrans("0123456789abcdef", "abcdefghijklmnop"))


def signed_authorization(cx, a, code):
    """-> (statement, reference): the Owner's signed PRODUCTION_DEPLOY of this release candidate for this instance. code: the
    refusals' prefix, FIRST_UPGRADE_AUTHORIZATION or SIGNED_AUTHORIZATION (a later upgrade)"""
    if not a.authorization:
        raise Refused(f"{code}_REQUIRED: --authorization FILE (tools/s4/release_sign.py authorize)")
    st, why = release_sign.verify_authorization(a.authorization, a.public)
    if st is None:
        raise Refused(f"{code}_INVALID: {why}")
    # bnx.instance_tz() arrives with 9087; before it, the same rule on the table it reads
    tz = q(cx, "select coalesce((select f.household_timezone from bnx.financial_policy f order by f.version desc limit 1), 'America/Toronto')")
    today = q(cx, "select (now() at time zone %s)::date", (tz,))
    uid = q(cx, "select instance_uid::text from bnx.instance_identity")
    bad = release_sign.authorization_problems(st, a.release, a.commit, a.manifest, today, uid or "")
    if bad:
        raise Refused(f"{code}_MISMATCH: the authorization does not name this " + ", ".join(bad))
    doc = json.load(open(a.authorization))
    ref = (f"Owner-signed release authorization for {st['release']}, key {letters(doc['key_id'])}, "
           f"statement {letters(hashlib.sha256(release_sign.canonical(st)).hexdigest()[:16])}")
    return st, ref


def classes(mdir):
    """{table: business} of the class migration 9088 in the verified release"""
    f88 = [f for f in os.listdir(mdir) if f.startswith(CLASSES_FROM + "_") and f.endswith(".sql")]
    if len(f88) != 1:
        raise Refused(f"RELEASE_MISMATCH: no migration {CLASSES_FROM} to class the tables")
    return {t: biz == "true" for t, biz in CLASS_ROW.findall(open(os.path.join(mdir, f88[0]), encoding="utf-8").read())}


def business_tables(cx, mdir):
    """the tables of the instance's schemas, now, that the class does not mark non-business (a table it does not class is
    business)"""
    cls = classes(mdir)
    have = [r[0] for r in cx.execute("select n.nspname || '.' || c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace "
                                     "where c.relkind in ('r', 'p') and n.nspname = any(%s) order by 1", (list(SCHEMAS),))]
    return [t for t in have if cls.get(t, True)]


def business_tables_stale(cx, b_facts, mdir):
    """the business tables (class of 9088) whose rows differ from the backup's header facts; a table 9088 does not class is
    compared too"""
    other = {t for t, biz in classes(mdir).items() if not biz}
    then = (b_facts or {}).get("tables")
    if not isinstance(then, dict) or not then:
        return ["(the backup has no table facts)"]
    now = q(cx, "select bnx.bkp_header_facts() -> 'tables'") or {}
    return sorted(t for t in set(now) | set(then) if t not in other and now.get(t) != then.get(t))


def first_upgrade_checks(cx, a):
    """in the upgrade's transaction, with the business tables locked: the signed authorization, then the backup it names"""
    st, ref = signed_authorization(cx, a, "FIRST_UPGRADE_AUTHORIZATION")
    for fn in ("bnx.sin_json_has(jsonb)", "bnx.pan_json_has(jsonb)"):
        if q(cx, f"select to_regprocedure('{fn}') is not null and {fn.split('(')[0]}(to_jsonb(%s::text))", (ref,)):
            raise Refused("VALIDATION_FAILED: reference holds an excluded field")
    b = cx.execute("select run_id::text, ledger_version, header_facts from bnx.backup_run where outcome = 'VERIFIED' "
                   "order by ended_at desc nulls last, recorded_at desc limit 1").fetchone()
    if b is None:
        raise Refused("PRE_UPGRADE_BACKUP_MISSING: no verified backup")
    if b[0] != st["backup_run_id"]:
        raise Refused("PRE_UPGRADE_BACKUP_STALE: the authorized backup is not the latest verified backup")
    if not q(cx, "select exists (select 1 from bnx.restore_drill where backup_run_id = %s and outcome = 'PASS')", (b[0],)):
        raise Refused("PRE_UPGRADE_BACKUP_UNVERIFIED: the backup has no passed restore drill")
    if b[1] != q(cx, "select version from bnx.ledger_state"):
        raise Refused("PRE_UPGRADE_BACKUP_STALE: the ledger moved on after the backup")
    stale = business_tables_stale(cx, b[2], a.dir)
    if stale:
        raise Refused("PRE_UPGRADE_BACKUP_STALE: business data changed after the backup: " + ", ".join(stale[:8]))
    return st, ref


def close_interrupted(cx, open_, now):
    """a run an older version of this tool left open: closed FAILED when nothing was applied since it began"""
    for r in open_:
        if r["from_head"] != now:
            raise Refused(f"UPGRADE_INTERRUPTED: the upgrade to {r['release']} began at {r['from_head']} and stopped at {now}; "
                          "restore the pre-upgrade backup")
        q(cx, "select bnx.release_upgrade_complete(%s::uuid, 'FAILED', %s::jsonb)",
          (r["run_id"], json.dumps({"step": "interrupted", "applied": []})))


def undo(cx):
    """roll back -> the schema head after it, or None when the connection is lost (the server rolls back on its own)"""
    try:
        cx.rollback()
        h = head(cx)
        cx.rollback()
        return h
    except (psycopg.Error, Refused):
        return None


def upgrade(cx, a, now, target, out, first, runs=()):
    """the upgrade, one transaction: freeze, checks, migrations, record, completion, commit. first: the signed route of a schema
    without the upgrade record, whose record is written after the migrations; otherwise the signed statement is checked,
    release_upgrade_begin records the run and consumes the in-app authorization before them, and its backup must be the signed one. Everything is rolled back unless the commit succeeds"""
    try:
        bodies, hashes, names = RM.load(a.dir, expected=a.listed)     # the verified set is the applied set (PR86-C02)
    except RM.Stop as e:
        raise Refused(f"RELEASE_MISMATCH: {str(e)[5:]}") from None
    applied, step, detail = [], "freeze", {"atomic": True}

    def inject(point):
        if a.inject_failure == point:
            raise Injected(point)
    cur = cx.cursor()
    try:
        cur.execute("select set_config('lock_timeout', %s, true)", (a.lock_timeout,))
        cur.execute("select pg_advisory_xact_lock(hashtext('bnx.migrations'))")
        for t in dict.fromkeys([*business_tables(cx, a.dir), *BACKUP_RECORDS]):
            schema, table = t.split(".")
            cur.execute(f'lock table "{schema}"."{table}" in exclusive mode')
        step = "checks"
        if head(cx) != now:
            raise Refused(f"SCHEMA_HEAD_MISMATCH: the schema left {now} while the upgrade waited: run it again")
        if first:
            st, ref = first_upgrade_checks(cx, a)
        else:
            if not runs:
                detail["installation"] = installation_facts(cx)
            close_interrupted(cx, [r for r in runs if r["state"] == "STARTED"], now)
            st, ref = signed_authorization(cx, a, "SIGNED_AUTHORIZATION")
            r = q(cx, "select bnx.release_upgrade_begin(%s, %s, %s, %s)", (a.release, a.commit, now, target))
            if r["backup_run_id"] != st["backup_run_id"]:                 # R03-N03: the backup relied on is the one signed for
                raise Refused("PRE_UPGRADE_BACKUP_MISMATCH: the latest verified backup is not the one the Owner signed for: "
                              "sign a new authorization for it")
            detail["signed_authorization"] = ref
            inject("after_record")
        step = "plan"
        cur.execute("set local role bnx_definer")
        pending = RM.plan(cur, bodies, hashes, names, lambda m: None)
        b003 = False
        for v in pending:
            step = f"migrate {names[v]}"
            if v >= RM.B003_FROM and not b003:
                RM.check_b003(cur, v)
                b003 = True
            RM.apply_one(cur, v, bodies[v], hashes[v])
            applied.append(names[v])
        inject("after_migrations")
        cur.execute("set local role bnx_definer")
        if first:
            step = "record"
            r = q(cx, "select bnx.release_upgrade_record_first(%s, %s, %s, %s::date, %s, %s::uuid)",
                  (a.release, a.commit, now, st["authorized_on"], ref, st["backup_run_id"]))
            inject("after_record")
        step = "complete"
        q(cx, "select bnx.release_upgrade_complete(%s::uuid, 'COMPLETED', %s::jsonb)",
          (r["run_id"], json.dumps({"applied": [x[:4] for x in applied], **detail})))
        inject("before_commit")
        step = "commit"
        cx.commit()
    except Refused:
        undo(cx)
        raise
    except RM.Stop as e:
        undo(cx)
        raise Refused(f"MIGRATION_REFUSED: {str(e)[5:]}") from None
    except (psycopg.Error, RuntimeError, Injected) as e:
        at = undo(cx)
        if isinstance(e, psycopg.errors.LockNotAvailable):
            raise Refused(f"PRE_UPGRADE_FREEZE_TIMEOUT: a table could not be locked within {a.lock_timeout} ({step}); another "
                          "session is writing: stop the Worker's writes and run again") from None
        msg = "injected failure (atomicity test)" if isinstance(e, Injected) else f"{type(e).__name__}: {str(e).strip().splitlines()[0][:300]}"
        # a connection lost during the commit leaves the outcome to the server: the status command shows it
        out({"result": "FAILED", "release": a.release, "run_id": None, "step": str(e) if isinstance(e, Injected) else step, "error": msg,
             "schema_head": at, "rolled_back": at is not None or step != "commit", "applied": []})
        return 1
    out({"result": "UPGRADED", "release": a.release, "from": now, "to": target, "run_id": r["run_id"],
         "auth_source": r["auth_source"], "auth_id": r["auth_id"], "applied": [x[:4] for x in applied], "atomic": True,
         "statistics": RM.refresh_statistics(cx)})       # after the commit: a failure is reported, the upgrade stands
    return 0


def run(a, out):
    if not re.fullmatch(r"[0-9a-f]{40}", a.commit or ""):
        raise Refused("VALIDATION_FAILED: commit (40 hex)")
    target = check_release(a)
    with connect(a.dsn) as cx:
        now = head(cx)
        cx.rollback()
        if now > target:
            raise Refused(f"SCHEMA_NEWER: the database is at {now}, the release {a.release} at {target}")
        if not has_record(cx):
            cx.rollback()
            if not (a.first_upgrade and a.authorization):
                raise Refused("FIRST_UPGRADE_AUTHORIZATION_REQUIRED: the schema has no in-app authorizations yet; give the Owner's "
                              "signed authorization of the release candidate (--first-upgrade --authorization FILE)")
            if target < RECORD_FROM:
                raise Refused(f"VALIDATION_FAILED: the release does not reach {RECORD_FROM}")
            return upgrade(cx, a, now, target, out, first=True)
        runs = status(cx)["runs"]
        if not runs and not installed_unchanged(cx):
            raise Refused(f"FIRST_UPGRADE_UNRECORDED: the schema reached {now} without the upgrade tool (no upgrade record); "
                          "restore the pre-upgrade backup and upgrade with the tool")
        if a.first_upgrade:
            raise Refused("FIRST_UPGRADE_RECORDED: later upgrades run without --first-upgrade, with the signed statement and the "
                          "authorization the Owner records in the app")
        open_ = [r for r in runs if r["state"] == "STARTED"]
        if runs and not open_:
            ended = max(runs, key=lambda r: (r["ended_at"] or "", r["started_at"]))
            if ended["schema_head"] != now:
                raise Refused(f"UPGRADE_UNRECORDED: the schema is at {now}, the newest upgrade run ended at {ended['schema_head']}; "
                              "migrations were applied without the upgrade tool: restore the pre-upgrade backup")
            if now == target and any(r["state"] == "COMPLETED" and r["release"] == a.release and r["to_head"] == target for r in runs):
                cx.rollback()
                out({"result": "UP_TO_DATE", "release": a.release, "schema_head": now, "runs": len(runs),
                     "statistics": RM.refresh_statistics(cx)})
                return 0
        if not a.authorization:
            raise Refused("SIGNED_AUTHORIZATION_REQUIRED: --authorization FILE, the Owner's signed statement the release gate checked "
                          "(tools/s4/release_sign.py authorize); the authorization recorded in the app is needed as well")
        return upgrade(cx, a, now, target, out, first=False, runs=runs)


def main(argv=None):
    ap = argparse.ArgumentParser(description="Balnexa production upgrade (BR-OPS-2, BR-OPS-3)")
    ap.add_argument("--dsn", required=True, help="libpq conninfo of the migrator identity (bnx_migrator)")
    ap.add_argument("--release", help="the release, e.g. V2.0-R01 (must equal the manifest's version)")
    ap.add_argument("--commit", help="the release candidate's commit (40 hex)")
    ap.add_argument("--dir", default=MIGRATIONS)
    ap.add_argument("--manifest", default=MANIFEST)
    ap.add_argument("--first-upgrade", action="store_true", help="the first upgrade to a schema with in-app authorizations")
    ap.add_argument("--authorization", help="the Owner's signed PRODUCTION_DEPLOY of this release for this instance and its "
                                            "latest verified backup (tools/s4/release_sign.py authorize)")
    ap.add_argument("--lock-timeout", default="15s", help="how long to wait for the business-table locks")
    ap.add_argument("--inject-failure", choices=INJECT, help="fail at this point (atomicity test; everything is rolled back)")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("cmd", nargs="?", choices=["upgrade", "status"], default="upgrade")
    a = ap.parse_args(argv)

    def out(r):
        print(json.dumps(r, sort_keys=True, default=str) if a.json else
              " ".join(f"{k}={v}" for k, v in r.items() if k not in ("runner",)) + ("\n" + "\n".join(r["runner"]) if r.get("runner") else ""))
    try:
        if a.cmd == "status":
            with connect(a.dsn) as cx:
                print(json.dumps(status(cx), indent=1, sort_keys=True, default=str))
            return 0
        if not a.release:
            raise Refused("VALIDATION_FAILED: --release")
        return run(a, out)
    except Refused as e:
        print(f"REFUSED {e}", file=sys.stderr)
        return 2
    except psycopg.Error as e:
        print(f"ERROR {e.sqlstate or ''} {(e.diag.message_primary or type(e).__name__)[:200]}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
