#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""PR #93 re-review findings P1-01 and P1-02 (PR86-C01): the production trust anchor and the real-instance installer.

AT-TRUST-01 (P1-01): the Owner repository's release tag is read by release_sign.owner_tag through release_sign.git_isolated,
with no caller-controlled git setting. On synthetic repositories (local bare repositories reached by file:// URLs) the real
production functions are called: release_sign.owner_tag and owner_release_key, deploy/upgrade_release.py trusted_key and
deploy/install_instance.py real_release_key (the release gate's production path is AT-BR-LIFE gates, the same function).
Each is checked on a lightweight and an annotated tag, a missing, a moved and an unreachable tag, and under every way a
caller can rewrite or substitute the repository or the git binary: GIT_CONFIG_COUNT/KEY/VALUE, GIT_CONFIG_PARAMETERS,
global (HOME and GIT_CONFIG_GLOBAL), XDG, system (GIT_CONFIG_SYSTEM) and the checkout's local configuration
(url.<attacker>.insteadOf), GIT_DIR, and a fake git first on PATH. Each attack is first shown to work on a plain git call.

AT-INST-REAL-01 (P1-02): deploy/install_instance.py against a synthetic database installed by the installer and then marked
real (the fixture of "an existing real instance"). The command line of this checkout (untrusted release) and of a synthetic
clone whose release is tagged with a committed synthetic key, signed, and tagged on a synthetic Owner repository (driven by
a test-only script that points install_instance.OWNER_REPOSITORY at that repository in its own process). Every refusal is
checked to change nothing (role passwords, identity, settings, configuration, skills, migrations, secrets file, rendered
configuration). Synthetic data only.

Usage: run_s4_core32.py --server pg16|pg17 [--only PREFIX] [--evidence DIR]"""
import argparse
import contextlib
import hashlib
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import traceback
import types
import uuid

import psycopg

import harness as h
import run_s4_core1 as C1

sys.path.insert(0, os.path.join(h.ROOT, "tools", "s4"))
sys.path.insert(0, os.path.join(h.ROOT, "deploy"))
import release_sign as RS     # noqa: E402

RESULTS, TESTS = [], []
check = C1.check
ROOT = h.ROOT
CASES = {}         # machine-readable evidence: case -> {command, exit_code, expected, observed, ...}


def test(tid, ref):
    def deco(fn):
        TESTS.append((tid, ref, fn)); return fn
    return deco


def module(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def git(*a, cwd=None):
    """the test's own git (plain, with an isolated configuration so the fixture is reproducible)"""
    env = {**os.environ, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_AUTHOR_NAME": "Synthetic",
           "GIT_AUTHOR_EMAIL": "synthetic@example.invalid", "GIT_COMMITTER_NAME": "Synthetic",
           "GIT_COMMITTER_EMAIL": "synthetic@example.invalid"}
    for k in [k for k in env if k.startswith("GIT_CONFIG_") and k not in ("GIT_CONFIG_NOSYSTEM", "GIT_CONFIG_GLOBAL")] + ["GIT_DIR"]:
        env.pop(k, None)
    return subprocess.run(["/usr/bin/git" if os.path.exists("/usr/bin/git") else "git", *a], cwd=cwd, env=env, check=True,
                          capture_output=True, text=True).stdout.strip()


def plain_ls_remote(url, release, cwd=None):
    """what an unprotected `git ls-remote` (the caller's PATH, environment and configuration) answers: shows each attack works"""
    r = subprocess.run(["git", "ls-remote", url, f"refs/tags/{release}", f"refs/tags/{release}^{{}}"], cwd=cwd,
                       capture_output=True, text=True, timeout=60)
    refs = {ln.split("\t")[1]: ln.split("\t")[0] for ln in r.stdout.splitlines() if "\t" in ln}
    return refs.get(f"refs/tags/{release}^{{}}") or refs.get(f"refs/tags/{release}")


def trust_fixture(base):
    """A synthetic release checkout: c0 without a key, c1 with release/release-signing.pub; V9.0-R02 a lightweight and V9.0-R03 an
    annotated tag on c1. Owner repositories (bare): tagged, untagged (no V9.0-R02/R03), moved (both tags on c0)."""
    repo = os.path.join(base, "checkout")
    os.makedirs(os.path.join(repo, "release"))
    git("init", "-q", repo)
    open(os.path.join(repo, "README"), "w").write("synthetic\n")
    git("add", "-A", cwd=repo); git("commit", "-q", "-m", "c0", cwd=repo)
    c0 = git("rev-parse", "HEAD", cwd=repo)
    RS.keygen(os.path.join(base, "owner.key"), os.path.join(repo, "release", "release-signing.pub"))
    git("add", "-A", cwd=repo); git("commit", "-q", "-m", "c1: the Owner's key", cwd=repo)
    c1 = git("rev-parse", "HEAD", cwd=repo)
    git("tag", "V9.0-R02", c1, cwd=repo)
    git("tag", "-a", "-m", "annotated", "V9.0-R03", c1, cwd=repo)
    json.dump({"worker": {"version": "V9.0-R02"}}, open(os.path.join(repo, "release", "manifest.json"), "w"))
    owners = {}
    for name in ("tagged", "untagged", "moved"):
        b = os.path.join(base, f"owner-{name}.git")
        git("clone", "-q", "--bare", repo, b)
        if name == "untagged":
            git("tag", "-d", "V9.0-R02", cwd=b); git("tag", "-d", "V9.0-R03", cwd=b)
        if name == "moved":
            git("tag", "-f", "V9.0-R02", c0, cwd=b); git("tag", "-f", "-a", "-m", "moved", "V9.0-R03", c0, cwd=b)
        owners[name] = "file://" + b
    owners["unreachable"] = "file://" + os.path.join(base, "no-such-repository.git")
    # another checkout (GIT_DIR attack): the same release tag on a commit holding another key
    other = os.path.join(base, "other")
    os.makedirs(os.path.join(other, "release"))
    git("init", "-q", other)
    RS.keygen(os.path.join(base, "other.key"), os.path.join(other, "release", "release-signing.pub"))
    git("add", "-A", cwd=other); git("commit", "-q", "-m", "other key", cwd=other); git("tag", "V9.0-R02", cwd=other)
    return repo, c0, c1, owners, other


@contextlib.contextmanager
def attack(kind, base, victim, attacker, checkout, other):
    """Rewrites the Owner repository URL `victim` to `attacker` (or substitutes git / the repository) the way a caller can;
    yields the cwd a plain git call should use to see the attack"""
    saved_env, saved_cwd = dict(os.environ), os.getcwd()
    d = tempfile.mkdtemp(prefix=f"bnx-atk-{kind}-", dir=base)
    rule = f'[url "{attacker}"]\n\tinsteadOf = {victim}\n'
    cfg = os.path.join(d, "gitconfig")
    open(cfg, "w").write(rule)
    local_cfg = os.path.join(checkout, ".git", "config")
    local_saved = open(local_cfg).read()
    cwd = None
    try:
        if kind == "env_count":
            os.environ.update(GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0=f"url.{attacker}.insteadOf", GIT_CONFIG_VALUE_0=victim)
        elif kind == "env_parameters":
            os.environ["GIT_CONFIG_PARAMETERS"] = f"'url.{attacker}.insteadof'='{victim}'"
        elif kind == "global_home":
            shutil.copy(cfg, os.path.join(d, ".gitconfig")); os.environ["HOME"] = d
            os.environ.pop("GIT_CONFIG_GLOBAL", None)
        elif kind == "global_file":
            os.environ["GIT_CONFIG_GLOBAL"] = cfg
        elif kind == "xdg":
            os.makedirs(os.path.join(d, "git")); shutil.copy(cfg, os.path.join(d, "git", "config"))
            os.environ["XDG_CONFIG_HOME"] = d; os.environ["HOME"] = os.path.join(d, "nohome")
            os.environ.pop("GIT_CONFIG_GLOBAL", None)
        elif kind == "system":
            os.environ["GIT_CONFIG_SYSTEM"] = cfg; os.environ.pop("GIT_CONFIG_NOSYSTEM", None)
        elif kind == "local":
            open(local_cfg, "a").write(rule); os.chdir(checkout); cwd = checkout
        elif kind == "git_dir":
            os.environ["GIT_DIR"] = os.path.join(other, ".git")
        elif kind == "fake_git":
            b = os.path.join(d, "bin"); os.makedirs(b)
            fake = os.path.join(b, "git")
            out = subprocess.run(["git", "ls-remote", attacker], capture_output=True, text=True).stdout
            open(fake, "w").write("#!/bin/sh\ncat <<'EOF'\n" + out + "EOF\n")
            os.chmod(fake, 0o755)
            os.environ["PATH"] = b + os.pathsep + os.environ["PATH"]
        yield cwd
    finally:
        os.environ.clear(); os.environ.update(saved_env); os.chdir(saved_cwd)
        open(local_cfg, "w").write(local_saved)
        shutil.rmtree(d, ignore_errors=True)


ATTACKS = ["env_count", "env_parameters", "global_home", "global_file", "xdg", "system", "local", "git_dir", "fake_git"]


@test("AT-TRUST-01", "PR93-P1-01 (PR86-C01): the Owner repository's tag cannot be redirected by any caller-controlled git setting; "
                     "lightweight and annotated tags; missing, moved, unreachable fail closed; the same behaviour in every caller")
def t_trust(server, ev):    # noqa: ARG001 - no database needed
    UR = module(os.path.join(ROOT, "deploy", "upgrade_release.py"), "bnx_upgrade_release_c32")
    I = module(os.path.join(ROOT, "deploy", "install_instance.py"), "bnx_install_instance_c32")
    base = tempfile.mkdtemp(prefix="bnx-c32-trust-")
    try:
        repo, c0, c1, own, other = trust_fixture(base)
        code = lambda r: (r[1] or "VALID").split(":")[0]       # noqa: E731

        def upgrade(release, repository):
            try:
                UR.trusted_key(types.SimpleNamespace(release=release, commit=c1), root=repo, repository=repository)
                return "VALID"
            except UR.Refused as e:
                return str(e).split(":")[0]

        def callers(release, repository):
            return {"owner_release_key": code(RS.owner_release_key(repo, release, c1, repository)),
                    "upgrade_trusted_key": upgrade(release, repository),
                    "installer_real_release_key": code(I.real_release_key(repo, repository)) if release == "V9.0-R02" else "n/a"}
        act, want = {}, {}
        # tag resolution, no attack
        act["tag_lightweight"] = RS.owner_tag("V9.0-R02", own["tagged"]) == c1
        act["tag_annotated"] = RS.owner_tag("V9.0-R03", own["tagged"]) == c1
        act["tag_missing"] = RS.owner_tag("V9.0-R02", own["untagged"])
        act["tag_moved"] = RS.owner_tag("V9.0-R02", own["moved"]) == c0
        act["tag_unreachable"] = RS.owner_tag("V9.0-R02", own["unreachable"])
        act["tag_bad_release_name"] = RS.owner_tag("V9.0-R02 refs/heads/main", own["tagged"])
        want.update(tag_lightweight=True, tag_annotated=True, tag_missing=None, tag_moved=True, tag_unreachable=None,
                    tag_bad_release_name=None)
        for rel in ("V9.0-R02", "V9.0-R03"):
            for name, w in (("tagged", "VALID"), ("untagged", "RELEASE_TAG_UNVERIFIED"), ("moved", "RELEASE_TAG_MISMATCH"),
                            ("unreachable", "RELEASE_TAG_UNVERIFIED")):
                act[f"{rel}.{name}"] = callers(rel, own[name])
                want[f"{rel}.{name}"] = {"owner_release_key": w, "upgrade_trusted_key": w,
                                         "installer_real_release_key": w if rel == "V9.0-R02" else "n/a"}
        # attacks: the legitimate Owner repository has no tag (untagged); the caller redirects it to one that has (tagged).
        # A plain git call follows the redirect; every production caller must still refuse (RELEASE_TAG_UNVERIFIED).
        for kind in ATTACKS:
            if kind == "git_dir":      # GIT_DIR names another checkout whose tag holds another key: release_key must ignore it
                with attack(kind, base, own["untagged"], own["tagged"], repo, other):
                    plain = subprocess.run(["git", "-C", repo, "rev-parse", "V9.0-R02^{commit}"], capture_output=True, text=True).stdout.strip()
                    act[f"attack.{kind}"] = {"plain_git_substituted": plain != c1, **callers("V9.0-R02", own["tagged"])}
                want[f"attack.{kind}"] = {"plain_git_substituted": True, "owner_release_key": "VALID", "upgrade_trusted_key": "VALID",
                                          "installer_real_release_key": "VALID"}
                continue
            with attack(kind, base, own["untagged"], own["tagged"], repo, other) as cwd:
                plain = plain_ls_remote(own["untagged"], "V9.0-R02", cwd=cwd)
                act[f"attack.{kind}"] = {"plain_git_substituted": plain == c1, "owner_tag": RS.owner_tag("V9.0-R02", own["untagged"]),
                                         **callers("V9.0-R02", own["untagged"])}
            want[f"attack.{kind}"] = {"plain_git_substituted": True, "owner_tag": None, "owner_release_key": "RELEASE_TAG_UNVERIFIED",
                                      "upgrade_trusted_key": "RELEASE_TAG_UNVERIFIED", "installer_real_release_key": "RELEASE_TAG_UNVERIFIED"}
            # and the reverse: a tagged Owner repository redirected to a moved one still resolves to the Owner's commit
            with attack(kind, base, own["tagged"], own["moved"], repo, other):
                act[f"attack.{kind}.reverse"] = callers("V9.0-R02", own["tagged"])
            want[f"attack.{kind}.reverse"] = {"owner_release_key": "VALID", "upgrade_trusted_key": "VALID",
                                              "installer_real_release_key": "VALID"}
        # the production defaults: one repository constant for all three callers, no option or variable reaches it
        act["default_repository"] = RS.RELEASE_REPOSITORY == UR.RELEASE_REPOSITORY == I.OWNER_REPOSITORY == "https://github.com/walter-luo/balnexa.git"
        src = {f: open(os.path.join(ROOT, f)).read() for f in ("deploy/upgrade_release.py", "deploy/install_instance.py",
                                                                "tools/s4/release_gate.py", "tools/s4/release_sign.py")}
        act["no_repository_option"] = not [ln for t in src.values() for ln in t.splitlines()
                                           if "add_argument(" in ln and ("repositor" in ln or "trust" in ln)
                                           or ("os.environ" in ln and "REPOSITOR" in ln.upper())]
        act["git_binary"] = RS.git_binary() in RS.GIT_CANDIDATES
        want.update(default_repository=True, no_repository_option=True, git_binary=True)
        CASES["AT-TRUST-01"] = {"expected": want, "observed": act, "git_version": subprocess.run([RS.git_binary(), "--version"],
                                                                                                    capture_output=True, text=True).stdout.strip()}
        bad = {k: (want[k], act.get(k)) for k in want if act.get(k) != want[k]}
        check(not bad, f"mismatch {bad}")
    finally:
        shutil.rmtree(base, ignore_errors=True)
    return (f"{len(want)} checks: lightweight and annotated Owner tags resolve; missing/unreachable -> RELEASE_TAG_UNVERIFIED, moved -> "
            f"RELEASE_TAG_MISMATCH in owner_release_key, upgrade trusted_key and installer real_release_key alike; {len(ATTACKS)} "
            "attacks (GIT_CONFIG_COUNT, GIT_CONFIG_PARAMETERS, HOME and GIT_CONFIG_GLOBAL, XDG, GIT_CONFIG_SYSTEM, local "
            "insteadOf, GIT_DIR, fake git on PATH) each redirect a plain git call and none redirects a production caller")


# ---------------------------------------------------------------------------------------------- P1-02 the real-instance installer
PROJECT = "synthetic-core32-01"


def installer_args(server, db, secrets_dir, out, *extra, pg=None):
    return ["--pg", pg or h.dsn(server, "postgres", db), "--runtime-host", "ep-synthetic.c-8.us-east-2.aws.neon.tech",
            "--project-id", PROJECT, "--app-origin", "https://balnexa-c32.synthetic.workers.dev", "--kv-id", "0" * 32,
            "--google-client-id", "1000000000001-abcdefghijklmnop.apps.googleusercontent.com", "--secrets-dir", secrets_dir,
            "--wrangler-out", out, *extra]


def fingerprint(server, db, secrets_dir, out):
    """everything an installer run could change, as one digest per part"""
    with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
        q = lambda sql: hashlib.sha256(repr(cx.execute(sql).fetchall()).encode()).hexdigest()[:16]    # noqa: E731
        fp = {"role_passwords": q("select rolname, rolpassword from pg_authid where rolname like 'bnx\\_%' order by 1"),
              "member_identity": q("select iss, sub, member_id from bnx.member_identity order by 1, 2"),
              "household_setting": q("select key, value from bnx.household_setting order by 1"),
              "instance_identity": q("select * from bnx.instance_identity"),
              "config_anchor": q("select config_version, state from bnx.config_version_anchor order by 1"),
              "schema_migrations": q("select version from bnx.schema_migrations order by 1"),
              "skill_release": q("select count(*) from bnx.skill_release_current()")}
    sp = os.path.join(secrets_dir, f"{PROJECT}.secrets.json")
    fp["secrets_file"] = hashlib.sha256(open(sp, "rb").read()).hexdigest()[:16] if os.path.exists(sp) else None
    fp["rendered_config"] = os.path.exists(out)
    return fp


def db_class(server, db):
    with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
        r = cx.execute("select value #>> '{}' from bnx.household_setting where key = 'data_class'").fetchone()
    return r[0] if r else None


def set_class(server, db, dc):
    """fixture: mark the synthetic instance as another class (a superuser change, not an installer action)"""
    with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
        cx.execute("set session_replication_role = replica")
        if dc is None:
            cx.execute("delete from bnx.household_setting where key = 'data_class'")
        else:
            cx.execute("update bnx.household_setting set value = to_jsonb(%s::text) where key = 'data_class'", (dc,))
        cx.commit()


def trusted_clone(base):
    """A synthetic clone of this checkout's HEAD whose release is the Owner's in every respect: a committed synthetic key, an
    annotated tag of the manifest's release on that commit, a signed manifest, and Owner repositories (tagged, moved,
    untagged). The private key stays in base, outside the clone."""
    clone = os.path.join(base, "clone")
    git("clone", "-q", "--no-hardlinks", ROOT, clone)
    key = os.path.join(base, "owner.key")
    RS.keygen(key, os.path.join(clone, "release", "release-signing.pub"))
    git("add", "release/release-signing.pub", cwd=clone)
    git("commit", "-q", "-m", "synthetic Owner key", cwd=clone)
    head = git("rev-parse", "HEAD", cwd=clone)
    rel = json.load(open(os.path.join(clone, "release", "manifest.json")))["worker"]["version"]
    git("tag", "-f", "-a", "-m", "synthetic Owner release", rel, head, cwd=clone)
    RS.sign(key, os.path.join(clone, "release", "manifest.json"))
    owners = {}
    for name in ("tagged", "moved", "untagged"):
        b = os.path.join(base, f"owner-{name}.git")
        git("clone", "-q", "--bare", clone, b)
        if name == "moved":
            git("tag", "-f", "-a", "-m", "moved", rel, f"{head}~1", cwd=b)
        if name == "untagged":
            git("tag", "-d", rel, cwd=b)
        owners[name] = "file://" + b
    owners["unreachable"] = "file://" + os.path.join(base, "none.git")
    drive = os.path.join(base, "drive.py")       # test-only: the Owner repository of a run is set in that run's process only
    open(drive, "w").write(
        "import importlib.util, os, sys\n"
        "root, repo = sys.argv[1], sys.argv[2]\n"
        "spec = importlib.util.spec_from_file_location('install_instance', os.path.join(root, 'deploy', 'install_instance.py'))\n"
        "I = importlib.util.module_from_spec(spec); spec.loader.exec_module(I)\n"
        "I.OWNER_REPOSITORY = repo\n"
        "I.main(sys.argv[3:])\n")
    return clone, key, rel, head, owners, drive


@test("AT-INST-REAL-01", "PR93-P1-02 (PR86-C01): an existing real instance needs the Owner's trust anchor whatever the arguments; "
                         "--bind-owner-sub needs the Owner's signed BIND_OWNER_IDENTITY there; unknown or unreadable classes refused; "
                         "every refusal changes nothing; synthetic instances unchanged")
def t_installer_real(server, ev):
    base = tempfile.mkdtemp(prefix="bnx-c32-inst-")
    db = "bnx_c32_" + uuid.uuid4().hex[:6]
    sec = os.path.join(base, "secrets")
    out = os.path.join(base, "wrangler.toml")
    act, want, runs = {}, {}, {}

    def run(name, *extra, via=None, owner=None, pg=None, secrets=None):
        if via is None:
            cmd = [sys.executable, os.path.join(ROOT, "deploy", "install_instance.py")]
        else:
            cmd = [sys.executable, via[1], via[0], owner]
        cmd += installer_args(server, db, secrets or sec, out, *extra, pg=pg)
        before = fingerprint(server, db, secrets or sec, out) if name != "first_install" else None
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=900)
        after = fingerprint(server, db, secrets or sec, out) if name != "first_install" else None
        text = r.stdout + r.stderr
        shown = [("<test>" if x == via[1] else x) if via else x for x in cmd] if via else cmd
        runs[name] = {"command": " ".join(shown).replace(h.SERVERS[server], "<server>"), "exit_code": r.returncode,
                      "output_tail": text[-600:], "changed": sorted(k for k in (before or {}) if before[k] != after[k])}
        return r.returncode, text, runs[name]["changed"]
    def rm(last):
        check(os.path.exists(out), f"{last}: no rendered config: {runs.get(last, {}).get('output_tail')}")
        os.remove(out)
    try:
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:
            su.execute(f"create database {db}")
        rc, text, _ = run("first_install")
        check(rc == 0, f"first install failed: {text[-800:]}")
        rm("first_install")
        # synthetic instance: a re-run without --data-class keeps synthetic and needs no signature (unchanged behaviour)
        rc, text, ch = run("synthetic_rerun_omitted")
        act["synthetic_rerun_omitted"] = (rc, db_class(server, db), "BNX_DATA_CLASS = \"synthetic\"" in open(out).read() if rc == 0 and os.path.exists(out) else text[-600:])
        want["synthetic_rerun_omitted"] = (0, "synthetic", True)
        rm("synthetic_rerun_omitted")
        # the fixture: an existing real instance
        set_class(server, db, "real")
        # this checkout's command line: its release is not the Owner's (no tag, no committed key): refused, nothing changed
        for name, extra in (("real_explicit", ("--data-class", "real")), ("real_omitted", ()), ("real_plan_omitted", ("--plan",)),
                            ("real_release_pub", ("--release-pub", os.path.join(ROOT, "release", "manifest.json"))),
                            ("real_release_pub_explicit", ("--data-class", "real", "--release-pub", os.path.join(ROOT, "release", "manifest.json"))),
                            ("real_require_signed", ("--require-signed",)),
                            ("real_bind_omitted", ("--bind-owner-sub", "100000000000000000001")),
                            ("real_bind_explicit", ("--data-class", "real", "--bind-owner-sub", "100000000000000000001")),
                            ("real_other_class", ("--data-class", "synthetic"))):
            rc, text, ch = run(name, *extra)
            tag = ("MIXED_DATA_CLASS" if "MIXED_DATA_CLASS" in text else "RELEASE_PUB_REFUSED" if "RELEASE_PUB_REFUSED" in text
                   else "SIGNATURE_REQUIRED" if "--require-signed: the release signature is" in text else "other")
            act[name] = (rc != 0, tag, "data class real" in text or tag == "MIXED_DATA_CLASS", ch)
            want[name] = (True, "MIXED_DATA_CLASS" if name == "real_other_class" else "RELEASE_PUB_REFUSED" if "release_pub" in name
                          else "SIGNATURE_REQUIRED", True, [])
        # unknown class (an installed instance without one) and an unreadable instance: refused, nothing changed
        set_class(server, db, None)
        rc, text, ch = run("unknown_class_omitted")
        act["unknown_class_omitted"] = (rc != 0, "INSTANCE_CLASS_UNKNOWN" in text, ch)
        rc, text, ch = run("unknown_class_synthetic", "--data-class", "synthetic")
        act["unknown_class_synthetic"] = (rc != 0, "INSTANCE_CLASS_UNKNOWN" in text, ch)
        want.update(unknown_class_omitted=(True, True, []), unknown_class_synthetic=(True, True, []))
        set_class(server, db, None)
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:       # restore the class row of the fixture
            cx.execute("set session_replication_role = replica")
            cx.execute("insert into bnx.household_setting(key, value, set_by) select 'data_class', '\"real\"'::jsonb, member_id "
                       "from bnx.member_identity limit 1")
            cx.commit()
        role = "bnx_c32_noread_" + uuid.uuid4().hex[:4]
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:
            su.execute(f"create role {role} login")
        empty = os.path.join(base, "empty-secrets")
        os.makedirs(empty)
        rc, text, ch = run("unreadable_class", pg=h.dsn(server, role, db), secrets=empty)
        act["unreadable_class"] = (rc != 0, "INSTANCE_CLASS_UNREADABLE" in text, ch)
        want["unreadable_class"] = (True, True, [])
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:   # not part of the instance
            su.execute(f"drop role {role}")
        role = None
        # a release that is the Owner's: a synthetic clone, tagged and signed with a committed synthetic key
        clone, key, rel, head, own, drive = trusted_clone(base)
        via = (clone, drive)
        rc, text, ch = run("trusted_real_omitted", via=via, owner=own["tagged"])
        act["trusted_real_omitted"] = (rc, db_class(server, db), "BNX_DATA_CLASS = \"real\"" in open(out).read() if rc == 0 and os.path.exists(out) else text[-600:])
        want["trusted_real_omitted"] = (0, "real", True)
        rm("trusted_real_omitted")
        rc, text, ch = run("trusted_real_explicit", "--data-class", "real", via=via, owner=own["tagged"])
        act["trusted_real_explicit"] = (rc, db_class(server, db))
        want["trusted_real_explicit"] = (0, "real")
        rm("trusted_real_explicit")
        for name, owner, code in (("owner_tag_moved", own["moved"], "RELEASE_TAG_MISMATCH"), ("owner_tag_missing", own["untagged"], "RELEASE_TAG_UNVERIFIED"),
                                  ("owner_unreachable", own["unreachable"], "RELEASE_TAG_UNVERIFIED")):
            rc, text, ch = run(name, via=via, owner=owner)
            act[name] = (rc != 0, f"signature is {code}" in text, ch)
            want[name] = (True, True, [])
        sig = os.path.join(clone, "release", "manifest.json.sig")
        good_sig = open(sig).read()
        os.remove(sig)
        rc, text, ch = run("unsigned", via=via, owner=own["tagged"])
        act["unsigned"] = (rc != 0, "signature is UNSIGNED" in text, ch)
        doc = json.loads(good_sig)
        doc["signature"] = doc["signature"][:-8] + ("A" * 7 + "=" if not doc["signature"].endswith("A" * 7 + "=") else "B" * 7 + "=")
        open(sig, "w").write(json.dumps(doc))
        rc, text, ch = run("signature_invalid", via=via, owner=own["tagged"])
        act["signature_invalid"] = (rc != 0, "signature is SIGNATURE" in text, ch)
        open(sig, "w").write(good_sig)
        rc, text, ch = run("trusted_release_pub", "--release-pub", os.path.join(clone, "release", "release-signing.pub"), via=via, owner=own["tagged"])
        act["trusted_release_pub"] = (rc != 0, "RELEASE_PUB_REFUSED" in text, ch)
        want.update(unsigned=(True, True, []), signature_invalid=(True, True, []), trusted_release_pub=(True, True, []))
        # binding the Owner's subject on the real instance
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
            uid = cx.execute("select instance_uid::text from bnx.instance_identity").fetchone()[0]
        sub = "100000000000000000001"
        auth = lambda name, k=key, s=sub, u=uid, **kw: RS.authorize_bind(k, rel, head, u, s, os.path.join(base, name + ".json"),   # noqa: E731
                                                                          manifest=os.path.join(clone, "release", "manifest.json"), **kw)["statement"]
        rc, text, ch = run("bind_no_authorization", "--bind-owner-sub", sub, via=via, owner=own["tagged"])
        act["bind_no_authorization"] = (rc != 0, "needs --bind-authorization" in text, ch)
        auth("bind_other_sub", s="100000000000000000002")
        rc, text, ch = run("bind_other_subject", "--bind-owner-sub", sub, "--bind-authorization", os.path.join(base, "bind_other_sub.json"), via=via, owner=own["tagged"])
        act["bind_other_subject"] = (rc != 0, "names another subject" in text, ch)
        auth("bind_other_instance", u=str(uuid.uuid4()))
        rc, text, ch = run("bind_other_instance", "--bind-owner-sub", sub, "--bind-authorization", os.path.join(base, "bind_other_instance.json"), via=via, owner=own["tagged"])
        act["bind_other_instance"] = (rc != 0, "names another instance" in text, ch)
        RS.keygen(os.path.join(base, "other.key"), os.path.join(base, "other.pub"))
        auth("bind_other_key", k=os.path.join(base, "other.key"))
        rc, text, ch = run("bind_other_key", "--bind-owner-sub", sub, "--bind-authorization", os.path.join(base, "bind_other_key.json"), via=via, owner=own["tagged"])
        act["bind_other_key"] = (rc != 0, "KEY_MISMATCH" in text, ch)
        auth("bind_deploy_purpose_check", s=sub)
        dep = json.load(open(os.path.join(base, "bind_deploy_purpose_check.json")))
        dep["statement"]["purpose"] = "PRODUCTION_DEPLOY"
        json.dump(dep, open(os.path.join(base, "bind_wrong_purpose.json"), "w"))
        rc, text, ch = run("bind_wrong_purpose", "--bind-owner-sub", sub, "--bind-authorization", os.path.join(base, "bind_wrong_purpose.json"), via=via, owner=own["tagged"])
        act["bind_wrong_purpose"] = (rc != 0, "AUTHORIZATION_FORMAT" in text, ch)
        rc, text, ch = run("bind_moved_tag", "--bind-owner-sub", sub, "--bind-authorization", os.path.join(base, "bind_deploy_purpose_check.json"), via=via, owner=own["moved"])
        act["bind_moved_tag"] = (rc != 0, "RELEASE_TAG_MISMATCH" in text, ch)
        want.update({k: (True, True, []) for k in ("bind_no_authorization", "bind_other_subject", "bind_other_instance", "bind_other_key",
                                                   "bind_wrong_purpose", "bind_moved_tag")})
        rc, text, ch = run("bind_authorized", "--bind-owner-sub", sub, "--bind-authorization", os.path.join(base, "bind_deploy_purpose_check.json"), via=via, owner=own["tagged"])
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
            subs = sorted(r[0] for r in cx.execute("select sub from bnx.member_identity"))
        act["bind_authorized"] = (rc, sub in subs, "pending-owner-probe" in subs, db_class(server, db), ch)
        want["bind_authorized"] = (0, True, False, "real", ["member_identity"])
        # the synthetic instance again (fixture: class back to synthetic and a new placeholder): binding needs no authorization
        set_class(server, db, "synthetic")
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
            cx.execute("set session_replication_role = replica")
            cx.execute("update bnx.member_identity set sub = 'pending-owner-probe' where sub = %s", (sub,))
            cx.commit()
        rc, text, ch = run("synthetic_bind_omitted", "--bind-owner-sub", sub)
        act["synthetic_bind_omitted"] = (rc, db_class(server, db), ch)
        want["synthetic_bind_omitted"] = (0, "synthetic", ["member_identity"])
        CASES["AT-INST-REAL-01"] = {"expected": want, "observed": act, "runs": runs,
                                    "fixture": "a database installed by deploy/install_instance.py (synthetic), then marked real by a superuser "
                                               "update of household_setting.data_class; a synthetic clone of HEAD with a committed synthetic "
                                               "Ed25519 key, an annotated tag of its release, a signed manifest and local bare Owner "
                                               "repositories (tagged, moved, untagged, absent)"}
        bad = {k: (want[k], act.get(k)) for k in want if act.get(k) != want[k]}
        check(not bad, f"mismatch {json.dumps(bad, default=str)[:3000]}")
    finally:
        shutil.rmtree(base, ignore_errors=True)
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:
            su.execute(f"drop database if exists {db} with (force)")
            for (r,) in su.execute("select rolname from pg_roles where rolname like 'bnx\\_c32\\_noread\\_%'").fetchall():
                su.execute(f'drop role "{r}"')
    return (f"{len(want)} checks over {len(runs)} installer runs: on an existing real instance an untrusted release is refused with "
            "or without --data-class, with --plan, --require-signed or --bind-owner-sub, and --release-pub is refused; another class "
            "-> MIXED_DATA_CLASS; no class -> INSTANCE_CLASS_UNKNOWN; unreadable -> INSTANCE_CLASS_UNREADABLE; with the Owner's "
            "release (tagged, signed, Owner tag) a re-run passes and keeps real; moved, missing or unreachable Owner tag, unsigned "
            "or invalid signature refused; binding needs the Owner's BIND_OWNER_IDENTITY (none, other subject, other instance, "
            "other key, wrong purpose, moved tag refused); every refusal changed nothing; synthetic re-run and binding unchanged")


def previous_release_tree(base):
    """A copy of this checkout without its newest migration: the release an existing instance was installed with. Unsigned, so it
    installs a synthetic instance only."""
    tree = os.path.join(base, "previous")
    ign = shutil.ignore_patterns("node_modules", "__pycache__", ".git", "wrangler.toml")
    for sub in ("apps", "deploy", "db", "release", "tools", "spec", "skills"):
        shutil.copytree(os.path.join(ROOT, sub), os.path.join(tree, sub), ignore=ign)
    mp = os.path.join(tree, "release", "manifest.json")
    m = json.load(open(mp))
    last, prev, before = (m["migrations"][-k] for k in (1, 2, 3))
    os.remove(os.path.join(tree, "db", "migrations", last["file"]))
    m["migrations"].pop()
    json.dump(m, open(mp, "w"))
    rp = os.path.join(tree, "apps", "worker", "src", "release.js")
    src = open(rp).read()
    open(rp, "w").write(re.sub(r"extension:\s*\['\d{4}',\s*'\d{4}'\]", f"extension: ['{before['version']}', '{prev['version']}']", src))
    return tree, prev["version"], last["version"]


@test("AT-INST-UPG-01", "R03-01 (BR-OPS-2, BR-OPS-4): the installer never migrates an installed instance: with migrations pending, or a "
                        "schema that is not this release's, it refuses before it changes anything, on a real instance also with the Owner's "
                        "release; on this release's schema a re-run still renders the configuration")
def t_installer_never_upgrades(server, ev):
    base = tempfile.mkdtemp(prefix="bnx-c32-upg-")
    db = "bnx_c32_" + uuid.uuid4().hex[:6]
    sec, out = os.path.join(base, "secrets"), os.path.join(base, "wrangler.toml")
    act, want, runs = {}, {}, {}

    def run(name, cmd, *extra):
        before = fingerprint(server, db, sec, out) if name != "install" else None
        r = subprocess.run(cmd + installer_args(server, db, sec, out, *extra), capture_output=True, text=True, timeout=900)
        text = r.stdout + r.stderr
        after = fingerprint(server, db, sec, out)
        ch = sorted(k for k in (before or {}) if before[k] != after[k])
        runs[name] = {"exit_code": r.returncode, "output_tail": text[-600:], "changed": ch}
        return r.returncode, text, ch

    def heads():
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
            return cx.execute("select max(version) from bnx.schema_migrations").fetchone()[0]
    try:
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:
            su.execute(f"create database {db}")
        tree, prev, last = previous_release_tree(base)
        rc, text, _ = run("install", [sys.executable, os.path.join(tree, "deploy", "install_instance.py")])
        check(rc == 0, f"install at the previous release failed: {text[-800:]}")
        os.remove(out)
        here = [sys.executable, os.path.join(ROOT, "deploy", "install_instance.py")]
        clone, key, rel, head, own, drive = trusted_clone(base)
        trusted = [sys.executable, drive, clone, own["tagged"]]
        for name, cmd, extra in (("synthetic", here, ()), ("synthetic_plan", here, ("--plan",))):
            rc, text, ch = run(name, cmd, *extra)
            act[name] = (rc != 0, "UPGRADE_REQUIRED" in text, last in text, ch, heads())
        set_class(server, db, "real")
        for name, extra in (("real", ()), ("real_explicit", ("--data-class", "real")), ("real_plan", ("--plan",))):
            rc, text, ch = run(name, trusted, *extra)
            act[name] = (rc != 0, "UPGRADE_REQUIRED" in text, last in text, ch, heads())
        want.update({k: (True, True, True, [], prev) for k in ("synthetic", "synthetic_plan", "real", "real_explicit", "real_plan")})
        # the pending migration applied (the upgrade is not this test's subject): the same command only renders the configuration
        h.migrate(server, db)
        rc, text, ch = run("real_same_schema", trusted)
        act["real_same_schema"] = (rc, os.path.exists(out) and 'BNX_DATA_CLASS = "real"' in open(out).read(), "schema_migrations" in ch, heads())
        want["real_same_schema"] = (0, True, False, last)
        # a schema newer than the release, and an applied migration whose file differs: refused as well
        os.remove(out) if os.path.exists(out) else None
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
            cx.execute("insert into bnx.schema_migrations(version, sha256) values ('9998', repeat('0', 64))")
            cx.commit()
            rc, text, ch = run("schema_newer", trusted)
            act["schema_newer"] = (rc != 0, "SCHEMA_DIFFERS" in text, ch)
            cx.execute("set session_replication_role = replica")
            cx.execute("delete from bnx.schema_migrations where version = '9998'")
            cx.execute("update bnx.schema_migrations set sha256 = repeat('0', 64) where version = %s", (last,))
            cx.commit()
            rc, text, ch = run("migration_edited", trusted)
            act["migration_edited"] = (rc != 0, "SCHEMA_DIFFERS" in text, ch)
        want.update(schema_newer=(True, True, []), migration_edited=(True, True, []))
        CASES["AT-INST-UPG-01"] = {"expected": want, "observed": act, "runs": runs,
                                   "fixture": "an instance installed by the installer of this tree without its newest migration, then marked real; the "
                                              "Owner's release is the synthetic tagged and signed clone of AT-INST-REAL-01"}
        bad = {k: (want[k], act.get(k)) for k in want if act.get(k) != want[k]}
        check(not bad, f"mismatch {json.dumps(bad, default=str)[:3000]}")
    finally:
        shutil.rmtree(base, ignore_errors=True)
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as su:
            su.execute(f"drop database if exists {db} with (force)")
    return (f"{len(want)} checks: an installed instance with pending migrations is refused UPGRADE_REQUIRED for synthetic and for real with the "
            "Owner's release, with and without --plan, and nothing changed; a newer or edited schema is SCHEMA_DIFFERS; on the "
            "release's own schema the re-run renders the configuration and applies no migration")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True)
    ap.add_argument("--only")
    ap.add_argument("--evidence", default=None)
    a = ap.parse_args()
    ev = a.evidence or os.path.join(tempfile.gettempdir(), "bnx-s4_core32", a.server)
    os.makedirs(ev, exist_ok=True)
    h.drop_all(a.server)
    t0 = time.time()
    for tid, ref, fn in TESTS:
        if a.only and not tid.startswith(a.only):
            continue
        s = time.time()
        try:
            msg = fn(a.server, ev); status = "PASS"
        except Exception as e:  # noqa: BLE001
            status, msg = "FAIL", f"{type(e).__name__}: {e}"
            traceback.print_exc()
        RESULTS.append({"id": tid, "ref": ref, "status": status, "detail": msg, "seconds": round(time.time() - s, 2)})
        print(f"{status} {tid} [{ref}] ({time.time() - s:.1f}s): {msg}", flush=True)
    summary = {"server": a.server, "seconds": round(time.time() - t0, 1), "pass": sum(r["status"] == "PASS" for r in RESULTS),
               "fail": sum(r["status"] == "FAIL" for r in RESULTS), "skip": 0, "results": RESULTS}
    json.dump(summary, open(os.path.join(ev, "s4_core32_results.json"), "w"), indent=1)
    json.dump(CASES, open(os.path.join(ev, "s4_core32_cases.json"), "w"), indent=1, default=str)
    print(f"== {a.server}: {summary['pass']} PASS, {summary['fail']} FAIL, 0 SKIP in {summary['seconds']}s")
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
