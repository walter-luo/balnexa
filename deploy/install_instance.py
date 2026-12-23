#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Install one Balnexa instance database and render the Worker configuration (M0-A / M0-C-06; IL V1.2 §3; UA V1.2 §6.2).

Runs as the installer identity: a NON-superuser role with CREATEROLE and CREATEDB that owns the database (the Neon project
owner, or a local stand-in). Synthetic data only. Steps (each re-runnable):
  1. B001 and B002 (psql; PGOPTIONS createrole_self_grant=set,inherit so the installer may create bnx_definer objects);
  2. random passwords for the LOGIN roles the deployment uses (bnx_migrator, bnx_app, bnx_authn, bnx_worker, and bnx_backup for
     the AI-run backup of 9053, OD-BKP-B); passwords are kept across re-runs when the secrets file is present;
  3. db/tools/run_migrations.py as bnx_migrator (B003 as the installer when the runner asks for it);
  4. install_household_v2 (Owner placeholder identity until the probe, runbook step 6), install_activate_config and the
     default categories (9045, OD-CAT-1; only missing ones are added);
  5. apps/worker/wrangler.toml from the template (BNX_DATA_CLASS included, binding B9), and the runtime connection strings for
     `wrangler secret put`.
The data class (synthetic, owner_test or real) is written once, at the first install; a re-run keeps the database's class and
refuses a different --data-class (MIXED_DATA_CLASS, WP13 BR-INST-1), so a test configuration is never rendered for a real
instance or the reverse. The effective class is read from the database before anything is validated or changed (PR93-P1-02):
an installed instance is never taken as synthetic by default (INSTANCE_CLASS_UNKNOWN, INSTANCE_CLASS_UNREADABLE), and an
existing real instance needs the Owner's signed release and trust anchor whether or not --data-class is given; on a real
instance --bind-owner-sub also needs the Owner's signed BIND_OWNER_IDENTITY (--bind-authorization).
An installed instance is never migrated here (R03-01): when its schema is not exactly this release's, a re-run is refused before it
changes anything (UPGRADE_REQUIRED, SCHEMA_DIFFERS); deploy/upgrade_release.py upgrades it. On the release's own schema a
re-run renders the configuration again.
Secrets go to --secrets-dir (mode 0600, outside the repository) and are never printed.

Usage:
  install_instance.py --pg "host=127.0.0.1 port=15432 dbname=balnexa user=balnexa_owner password=… sslmode=disable"
                      --runtime-host ep-….us-east-2.aws.neon.tech --project-id synthetic-test-01 --owner-name "Owner"
                      --worker-name balnexa-test --app-origin https://balnexa-test.<sub>.workers.dev --kv-id … --google-client-id …
  install_instance.py … --bind-owner-sub SUB      (after the probe: adds the Owner's Google identity, removes the placeholder;
                                                   a real instance also needs --bind-authorization FILE, PR93-P1-02)
  install_instance.py … --plan                    (INS-2: validate every input and print the steps; touches nothing)
  install_instance.py … --require-signed          (INS-1: refuse a release without a valid Owner signature; see
                                                   tools/s4/release_sign.py. The migration files are always checked against
                                                   release/manifest.json. --data-class real always requires it, with the
                                                   Owner's key committed at the release tag only)
"""
import argparse, hashlib, json, os, re, secrets, subprocess, sys, uuid
import psycopg
from psycopg.conninfo import conninfo_to_dict, make_conninfo

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
ROLES = ["bnx_migrator", "bnx_app", "bnx_authn", "bnx_worker", "bnx_backup"]   # bnx_backup: 9053 (OD-BKP-B)
ISS = "https://accounts.google.com"
PLACEHOLDER_SUB = "pending-owner-probe"
sys.path.insert(0, os.path.join(ROOT, "tools", "s4"))
sys.path.insert(0, os.path.join(ROOT, "db", "tools"))
import release_sign  # noqa: E402
import run_migrations as RM  # noqa: E402


OWNER_REPOSITORY = release_sign.RELEASE_REPOSITORY   # the Owner's repository (in-process tests may point it at a synthetic one)


def real_release_key(root, repository=None):
    """(public key path, None) or (None, "CODE: reason") for a real instance: the release named by the checkout's manifest, its
    commit the checkout's HEAD, the key committed at the Owner's tag, which the Owner's repository must also name on that commit
    (release_sign.owner_release_key, PR86-C01); fails closed when the tag is absent, on another commit or unreadable"""
    try:
        rel = (json.load(open(os.path.join(root, "release", "manifest.json"))).get("worker") or {}).get("version")
    except (OSError, ValueError):
        rel = None
    r = release_sign.git_isolated(["rev-parse", "--verify", "HEAD"], cwd=root)
    if not isinstance(rel, str) or not rel or r.returncode:
        return None, "RELEASE_TAG_MISSING: no release version in the manifest or no commit in the checkout"
    return release_sign.owner_release_key(root, rel, r.stdout.decode().strip(), repository or OWNER_REPOSITORY)


def release_status(a):
    """INS-1: (signature verdict, migration-file problems). The files are checked against the manifest on every install. A real
    instance (--data-class real) trusts only the Owner's key committed at the release tag, with the tag confirmed on the
    Owner's repository (real_release_key, PR86-C01): --release-pub is refused for it and the signature is required."""
    if getattr(a, "data_class", None) == "real":
        if getattr(a, "release_pub", None):
            return "RELEASE_PUB_REFUSED", release_sign.check_files()
        pub, why = real_release_key(ROOT)
        if why:
            return why.split(":")[0], release_sign.check_files()
    else:
        pub = getattr(a, "release_pub", None) or release_sign.PUBLIC
    ok, why = release_sign.verify(pub)
    return why, release_sign.check_files()


def psql_file(pg, path):
    env = {**os.environ, "PGOPTIONS": "-c createrole_self_grant=set,inherit"}
    r = subprocess.run(["psql", pg, "-X", "-q", "-v", "ON_ERROR_STOP=1", "-f", path], capture_output=True, text=True, env=env)
    if r.returncode:
        sys.exit(f"{os.path.basename(path)} failed:\n{r.stderr[-2000:]}")
    print(f"ok {os.path.basename(path)}" + (f" ({r.stdout.strip()})" if r.stdout.strip() else ""))


def as_role(pg, user, password):
    d = conninfo_to_dict(pg); d.update(user=user, password=password)
    return make_conninfo(**d)


def load(path):
    return json.load(open(path)) if os.path.exists(path) else {}


def save(path, data):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, indent=1)


MODULES = {"Canada", "International", "CRA"}


class Refused(Exception):
    pass


CLASSES = ("synthetic", "owner_test", "real")


def instance_class(a, st):
    """PR93-P1-02: the effective data class, decided before anything is changed. -> (state, class, instance_uid):
    ("new", --data-class or synthetic, None) when no instance is installed in the database, ("installed", the database's
    class, uid) when one is. The database is read (never written) as the installer identity acting as bnx_definer, or else as
    bnx_migrator with the kept password. Refuses INSTANCE_UNREACHABLE (no connection), INSTANCE_CLASS_UNREADABLE (an instance
    exists but cannot be read) and INSTANCE_CLASS_UNKNOWN (an instance without a valid data class): an existing instance is
    never taken as synthetic by default."""
    try:
        with psycopg.connect(a.pg, connect_timeout=10) as cx:
            # pg_catalog is readable by every role, so an installer without rights on schema bnx still sees that an instance
            # exists (and is then refused INSTANCE_CLASS_UNREADABLE below), never that there is none
            if not cx.execute("select exists (select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n "
                              "on n.oid = c.relnamespace where n.nspname = 'bnx' and c.relname = 'instance_identity')").fetchone()[0]:
                return "new", a.data_class or "synthetic", None
    except psycopg.Error as e:
        raise Refused(f"INSTANCE_UNREACHABLE: the database cannot be read as the installer ({type(e).__name__})")
    sql_uid = "select instance_uid::text from bnx.instance_identity"
    sql_dc = "select value #>> '{}' from bnx.household_setting where key = 'data_class'"
    tries = [a.pg]
    pw = (st.get("passwords") or {}).get("bnx_migrator")
    if pw:
        tries.append(as_role(a.pg, "bnx_migrator", pw))
    for dsn in tries:
        try:
            with psycopg.connect(dsn, connect_timeout=10) as cx:
                cx.execute("set role bnx_definer")
                uid = cx.execute(sql_uid).fetchone()
                if uid is None:
                    return "new", a.data_class or "synthetic", None
                dc = cx.execute(sql_dc).fetchone()
                cx.rollback()
        except psycopg.Error:
            continue
        if dc is None or dc[0] not in CLASSES:
            raise Refused("INSTANCE_CLASS_UNKNOWN: an instance is installed in this database without a valid data class; nothing "
                          "is changed (an existing instance is never treated as synthetic by default)")
        return "installed", dc[0], uid[0]
    raise Refused("INSTANCE_CLASS_UNREADABLE: an instance is installed in this database but its data class cannot be read as the "
                  "installer or as bnx_migrator; nothing is changed")


def upgrade_refusal(a, st):
    """R03-01 (BR-OPS-2, BR-OPS-4): this installer installs; it never migrates an installed instance, whatever its data class. ->
    None when the instance's schema is exactly this release's (a re-run then only renders the configuration), else the refusal:
    UPGRADE_REQUIRED (migrations pending) or SCHEMA_DIFFERS (newer than this release, or an applied migration is not the
    release's file). Read only. The signed release is no authorization to upgrade: the backup, its restore drill and the
    Owner's PRODUCTION_DEPLOY are checked by deploy/upgrade_release.py alone."""
    bodies, hashes, names = RM.load(os.path.join(ROOT, "db", "migrations"))
    pw = (st.get("passwords") or {}).get("bnx_migrator")
    for dsn in [a.pg] + ([as_role(a.pg, "bnx_migrator", pw)] if pw else []):
        try:
            with psycopg.connect(dsn, connect_timeout=10) as cx:
                cx.execute("set role bnx_definer")
                pending = RM.plan(cx.cursor(), bodies, hashes, names, lambda m: None)
                cx.rollback()
        except psycopg.Error:
            continue
        except RM.Stop as e:
            return f"SCHEMA_DIFFERS: {str(e)[5:]}; nothing is changed"
        return None if not pending else (
            f"UPGRADE_REQUIRED: an instance is installed in this database and {len(pending)} migration(s) of this release are not applied "
            f"({', '.join(names[v] for v in pending[:3])}{', ...' if len(pending) > 3 else ''}); the installer never migrates an installed "
            "instance and nothing is changed. A real instance is upgraded with deploy/upgrade_release.py (verified backup, restore drill, "
            "the Owner's PRODUCTION_DEPLOY; docs/v2/WP14_Production_Upgrade_Runbook.md section 8); a synthetic or owner_test one "
            "with it or with db/tools/run_migrations.py")
    return "SCHEMA_UNREADABLE: the schema version of the installed instance cannot be read; nothing is changed"


def bind_authorization_problems(a, uid):
    """PR93-P1-02: on a real instance the Owner's subject is bound only with the Owner's signed BIND_OWNER_IDENTITY for this
    release, commit, manifest, instance and subject, verified with the key committed at the Owner's tag"""
    import datetime as dt
    f = getattr(a, "bind_authorization", None)
    if not f:
        return ["--bind-owner-sub on a real instance needs --bind-authorization (release_sign.py authorize-bind on the Owner's machine)"]
    pub, why = real_release_key(ROOT)
    if why:
        return [f"--bind-authorization: the release trust anchor is {why.split(':')[0]}"]
    st, why = release_sign.verify_authorization(f, pub, purpose=release_sign.BIND_PURPOSE)
    if st is None:
        return [f"--bind-authorization: {why}"]
    rel = (json.load(open(release_sign.MANIFEST)).get("worker") or {}).get("version")
    head = release_sign.git_isolated(["rev-parse", "--verify", "HEAD"], cwd=ROOT).stdout.decode().strip()
    bad = release_sign.bind_problems(st, rel, head, release_sign.MANIFEST, dt.date.today(), uid, a.bind_owner_sub)
    return [f"--bind-authorization names another {', '.join(bad)}"] if bad else []


def validate(a):
    """INS-2 validator: every input is checked before anything is touched (IL V1.2 §3). Returns a list of problems."""
    p = []
    try:
        d = conninfo_to_dict(a.pg)
        if not d.get("dbname") or not d.get("user"):
            p.append("--pg needs dbname and user")
        elif d["user"].startswith("bnx_"):
            p.append("--pg user must not be a bnx_* role: the privilege audit treats those as system roles (runbook note)")
    except Exception:  # noqa: BLE001
        p.append("--pg is not a libpq conninfo")
    if a.bind_owner_sub is not None:                     # binding touches only the identity table: the other inputs are unused
        if not re.fullmatch(r"[0-9]{6,30}", a.bind_owner_sub):
            p.append("--bind-owner-sub must be the numeric Google subject shown by the install probe")
        return p + release_problems(a)                  # PR93-P1-02: the release is verified for a binding too
    if not re.fullmatch(r"[a-z0-9][a-z0-9.-]{3,253}", a.runtime_host or ""):
        p.append("--runtime-host must be a host name")
    if not re.fullmatch(r"[a-z][a-z0-9-]{2,40}", a.project_id or ""):
        p.append("--project-id: lower-case letters, digits and '-', 3-41 characters")
    try:
        mods = json.loads(a.modules)
        if set(mods) != MODULES or any(v not in ("YES", "NO") for v in mods.values()):
            p.append("--modules must set exactly Canada, International and CRA to YES or NO")
        elif mods.get("CRA") == "YES":
            p.append("--modules CRA=YES needs the Owner gate G-CRA-1 (closed)")
    except ValueError:
        p.append("--modules is not JSON")
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,62}", a.worker_name or ""):
        p.append("--worker-name: a Cloudflare Worker name")
    if not re.fullmatch(r"https://[a-z0-9.-]+(:[0-9]{2,5})?", (a.app_origin or "").rstrip("/")):
        p.append("--app-origin must be an https origin without a path")
    if not re.fullmatch(r"[0-9a-f]{32}", a.kv_id or ""):
        p.append("--kv-id must be a 32-hex Cloudflare KV namespace id")
    if not re.fullmatch(r"[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com", a.google_client_id or ""):
        p.append("--google-client-id must be a Google OAuth web client id")
    return p + release_problems(a)


def release_problems(a):
    why, files = release_status(a)
    p = []
    if files:
        p.append("release: the migration files differ from release/manifest.json (" + ", ".join(files[:5]) + ")")
    if (getattr(a, "require_signed", False) or getattr(a, "data_class", None) == "real") and why != "VALID":
        p.append(f"--require-signed: the release signature is {why}")
    return p


def plan(a):
    steps = ["1. B001/B002 as the installer (skipped when applied)", "2. passwords for bnx_migrator, bnx_app, bnx_authn, bnx_worker, bnx_backup",
             "3. migrations as bnx_migrator (B003 on request)", f"4. install_household_v2 for project {a.project_id} (data_class {a.data_class or 'synthetic'} "
             "at the first install; a re-run keeps the installed class and refuses another), "
             "install_activate_config, default categories (only missing ones)", f"5. render apps/worker/wrangler.toml for {a.worker_name} at {a.app_origin}; runtime secrets to "
             f"{a.secrets_dir} (0600)"]
    why, files = release_status(a)
    steps.insert(0, f"0. release: signature {why}; migration files {'match' if not files else 'DIFFER from'} release/manifest.json")
    if a.bind_owner_sub:
        steps = ["bind the Owner's Google subject and remove the placeholder (then set BNX_INSTALL_PROBE=0 and redeploy)"]
    return "install plan (nothing done):\n  " + "\n  ".join(steps)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--pg", required=True, help="libpq conninfo of the installer identity")
    ap.add_argument("--runtime-host", required=True, help="database host the Worker uses (Neon endpoint host)")
    ap.add_argument("--project-id", required=True)
    ap.add_argument("--owner-name", default="Owner")
    ap.add_argument("--modules", default='{"Canada":"YES","International":"YES","CRA":"NO"}')
    ap.add_argument("--worker-name", default="balnexa-test")
    ap.add_argument("--app-origin", required=True)
    ap.add_argument("--kv-id", required=True)
    ap.add_argument("--google-client-id", required=True)
    ap.add_argument("--install-probe", default="1", choices=["0", "1"])
    ap.add_argument("--data-class", default=None, choices=["synthetic", "owner_test", "real"],
                    help="data class written at the first install (O-8): synthetic (default) for a test instance, real for the household's "
                         "production instance; a re-run keeps the installed class and refuses a different one (MIXED_DATA_CLASS)")
    ap.add_argument("--wrangler-out", default=os.path.join(ROOT, "apps", "worker", "wrangler.toml"),
                    help="where the rendered Worker configuration is written (default apps/worker/wrangler.toml, not committed)")
    ap.add_argument("--secrets-dir", default=os.path.expanduser("~/.balnexa"))
    ap.add_argument("--bind-owner-sub")
    ap.add_argument("--bind-authorization", help="the Owner's signed BIND_OWNER_IDENTITY (release_sign.py authorize-bind); required "
                                                 "to bind on a real instance (PR93-P1-02)")
    ap.add_argument("--plan", action="store_true", help="validate the inputs and print the steps; touch nothing (INS-2)")
    ap.add_argument("--require-signed", action="store_true", help="refuse an unsigned or wrongly signed release (INS-1)")
    ap.add_argument("--release-pub", help="Ed25519 public key file (default release/release-signing.pub); refused for "
                                          "--data-class real, which trusts only the key committed at the release tag (PR86-C01)")
    a = ap.parse_args(argv)
    try:
        conninfo_to_dict(a.pg)["dbname"]
    except Exception:  # noqa: BLE001
        sys.exit("invalid installer input:\n  --pg is not a libpq conninfo")
    spath = os.path.join(a.secrets_dir, f"{a.project_id}.secrets.json")
    st = load(spath)
    # PR93-P1-02: the effective data class comes from the database before anything is validated or changed; --data-class only
    # names the class of a new instance, and an existing real instance needs the Owner's trust anchor whatever the arguments
    try:
        state, eff, uid0 = instance_class(a, st)
    except Refused as e:
        if not a.plan:
            sys.exit(str(e))
        state, eff, uid0 = "unchecked", a.data_class or "synthetic", None
        print(f"note: {e}; the plan assumes data class {eff}")
    if state == "installed" and a.data_class is not None and a.data_class != eff:
        sys.exit(f"MIXED_DATA_CLASS: this instance was installed as {eff}; --data-class {a.data_class} is refused "
                 "(a test configuration is never rendered for a real instance, nor the reverse)")
    a.data_class = eff
    problems = validate(a)
    if not problems and a.bind_owner_sub is not None and eff == "real":
        problems = bind_authorization_problems(a, uid0)
    if problems:
        sys.exit(f"invalid installer input (data class {eff}, {state}):\n  " + "\n  ".join(problems))
    if state == "installed" and a.bind_owner_sub is None:
        refusal = upgrade_refusal(a, st)
        if refusal:
            sys.exit(refusal)
    if a.plan:
        print(plan(a))
        return
    os.makedirs(a.secrets_dir, mode=0o700, exist_ok=True)
    dbname = conninfo_to_dict(a.pg)["dbname"]

    if a.bind_owner_sub:
        mig = as_role(a.pg, "bnx_migrator", st["passwords"]["bnx_migrator"])
        with psycopg.connect(mig) as cx:
            cx.execute("set role bnx_definer")
            owner = cx.execute("select member_id from bnx.member_identity where iss = %s and sub = %s", (ISS, PLACEHOLDER_SUB)).fetchone()
            if not owner:
                sys.exit("no placeholder identity: the Owner is already bound")
            cx.execute("insert into bnx.member_identity values (%s, %s, %s)", (ISS, a.bind_owner_sub, owner[0]))
            cx.execute("delete from bnx.member_identity where iss = %s and sub = %s", (ISS, PLACEHOLDER_SUB))
            cx.commit()
        print("ok owner identity bound; set BNX_INSTALL_PROBE=0 and redeploy (runbook step 7)")
        return

    # 1. bootstrap
    with psycopg.connect(a.pg, autocommit=True) as cx:
        su = cx.execute("select rolsuper from pg_roles where rolname = current_user").fetchone()[0]
        if su:
            print("note: installer is a superuser (local run); Neon uses a non-superuser CREATEROLE owner")
        have = cx.execute("select to_regclass('bnx.schema_bootstrap') is not null").fetchone()[0]
        done = {r[0] for r in cx.execute("select version from bnx.schema_bootstrap")} if have else set()
    for b in ("B001", "B002"):
        if b in done:
            print(f"skip {b} (applied)")
        else:
            psql_file(a.pg, os.path.join(ROOT, "db", "bootstrap", {"B001": "B001_bootstrap.sql", "B002": "B002_bootstrap_s4.sql"}[b]))

    # 2. passwords (kept across re-runs)
    pw = st.setdefault("passwords", {})
    with psycopg.connect(a.pg, autocommit=True) as cx:
        for r in ROLES:
            pw.setdefault(r, secrets.token_urlsafe(32))
            cx.execute(f'alter role "{r}" password %s'.replace("%s", "'" + pw[r].replace("'", "''") + "'"))
    save(spath, st)
    print("ok passwords for " + ", ".join(ROLES))

    # 3. migrations
    mig = as_role(a.pg, "bnx_migrator", pw["bnx_migrator"])
    if state == "installed":            # upgrade_refusal found nothing to apply; an installed instance is never migrated here
        print("skip migrations (the instance is at this release's schema)")
    else:
        cmd = [sys.executable, os.path.join(ROOT, "db", "tools", "run_migrations.py"), "--dsn", mig]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode == 6 and "BOOTSTRAP_MISSING: B003" in r.stdout:
            psql_file(a.pg, os.path.join(ROOT, "db", "bootstrap", "B003_audit_owner.sql"))
            r = subprocess.run(cmd, capture_output=True, text=True)
        print(r.stdout[-1500:])
        if r.returncode:
            sys.exit(f"migrations failed ({r.returncode}):\n{r.stderr[-2000:]}")

    # 4. install + activate
    mods = json.loads(a.modules)
    head = subprocess.run(["git", "-C", ROOT, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    digest = hashlib.sha256(f"{head}\n{a.project_id}\n{json.dumps(mods, sort_keys=True)}".encode()).hexdigest()
    with psycopg.connect(mig) as cx:
        cx.execute("set role bnx_definer")
        idt = cx.execute("select instance_uid from bnx.instance_identity").fetchone()
        if idt:
            uid = str(idt[0]); print("skip install (installed)")
            # WP13 (BR-INST-1): the data class is written once; a re-run renders the installed class and refuses another
            dc = cx.execute("select value #>> '{}' from bnx.household_setting where key = 'data_class'").fetchone()
            dc = dc[0] if dc else None
            if dc not in CLASSES or dc != a.data_class:         # decided before any change (instance_class); never defaulted
                sys.exit(f"MIXED_DATA_CLASS: this instance was installed as {dc}; --data-class {a.data_class} is refused "
                         "(a test configuration is never rendered for a real instance, nor the reverse)")
            a.data_class = dc
            # re-render: keep the digest the database activated (binding B2), not one recomputed from the current HEAD
            act = cx.execute("select coalesce(deployed_digest, config_sha256) from bnx.config_version_anchor "
                             "where state = 'ACTIVE' order by config_version desc limit 1").fetchone()
            if act and act[0]:
                digest = act[0]
        else:
            a.data_class = a.data_class or "synthetic"
            uid = str(uuid.uuid4())
            owner = cx.execute("select bnx.install_household_v2(%s, %s, %s, %s, %s, %s::jsonb, %s::jsonb)",
                               (a.owner_name, ISS, PLACEHOLDER_SUB, a.project_id, uid, json.dumps(mods),
                                json.dumps({"reporting_currency": "CAD", "declared_by": "installer"}))).fetchone()[0]
            # data class of this instance (O-8): synthetic for a test instance, real for production; written once by the installer
            cx.execute("insert into bnx.household_setting(key, value, set_by) values ('data_class', %s::jsonb, %s) "
                       "on conflict (key) do update set value = excluded.value", (json.dumps(a.data_class), owner))
            print(f"ok install_household_v2 (data_class {a.data_class})")
        pend = cx.execute("select config_version from bnx.config_version_anchor where state = 'PENDING_DEPLOY' order by config_version").fetchall()
        cx.commit()
        for (cv,) in pend:
            cx.execute("set role bnx_definer")
            rel = open(os.path.join(ROOT, "apps", "worker", "src", "release.js")).read()
            wr = list(re.search(r"extension:\s*\['(\d{4})',\s*'(\d{4})'\]", rel).groups())      # 9029 deploy rule (B3)
            cx.execute("select bnx.install_activate_config(%s, %s, %s::jsonb)",
                       (cv, digest, json.dumps({"project_id": a.project_id, "instance_uid": uid, "modules": mods,
                                                "worker_supports_extension": wr})))
            cx.commit()
            print(f"ok install_activate_config v{cv}")
        # 9045 (OD-CAT-1): the built-in categories; only the missing ones are added, so every re-run is safe
        if cx.execute("select to_regprocedure('bnx.install_default_categories(character)') is not null").fetchone()[0]:
            cx.execute("set role bnx_definer")
            r = cx.execute("select bnx.install_default_categories()").fetchone()[0]
            cx.commit()
            print(f"ok default categories ({r['currency']}): {r['added']} added, {r['kept']} already present")
        # WP13 (9087, BR-AI-2): the skills this release ships (release/manifest.json, from skills/INDEX.csv). A host's skill
        # copy report is compared with them; a changed or removed skill is recorded on every install and upgrade
        if cx.execute("select to_regprocedure('bnx.install_skill_release(text,jsonb)') is not null").fetchone()[0]:
            man = load(os.path.join(ROOT, "release", "manifest.json"))
            cx.execute("set role bnx_definer")
            r = cx.execute("select bnx.install_skill_release(%s, %s::jsonb)", (man["worker"]["version"], json.dumps(man["skills"]))).fetchone()[0]
            cx.commit()
            print(f"ok skills of release {r['release']}: {r['added']} recorded, {r['retired']} retired")

    # 5. Worker configuration and runtime secrets
    t = open(os.path.join(ROOT, "apps", "worker", "wrangler.template.toml")).read()
    for k, v in {"WORKER_NAME": a.worker_name, "KV_ID": a.kv_id, "APP_ORIGIN": a.app_origin.rstrip("/"), "GOOGLE_CLIENT_ID": a.google_client_id,
                 "PROJECT_ID": a.project_id, "INSTANCE_UID": uid, "CONFIG_DIGEST": digest, "INSTALL_PROBE": a.install_probe,
                 "DATA_CLASS": a.data_class,
                 "MOD_CANADA": mods["Canada"], "MOD_INTERNATIONAL": mods["International"], "MOD_CRA": mods["CRA"]}.items():
        t = t.replace(f"@@{k}@@", v)
    open(a.wrangler_out, "w").write(t)
    st["runtime"] = {f"DB_URL_{r.upper()}": f"postgresql://{r}:{pw[r]}@{a.runtime_host}/{dbname}?sslmode=require"
                     for r in ("bnx_app", "bnx_authn", "bnx_worker")}
    st["instance"] = {"project_id": a.project_id, "instance_uid": uid, "config_digest": digest, "modules": mods}
    save(spath, st)
    print(f"ok {os.path.relpath(a.wrangler_out, ROOT)} rendered (BNX_DATA_CLASS {a.data_class}); runtime secrets in {spath} (DB_URL_BNX_APP, DB_URL_BNX_AUTHN, DB_URL_BNX_WORKER)")


if __name__ == "__main__":
    main()
