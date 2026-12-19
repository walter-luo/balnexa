#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""INS-1 signed releases (WP matrix V1.2 phase 2.6; IL V1.2 §4): a detached Ed25519 signature over release/manifest.json.

The manifest already pins every migration by SHA-256, the Worker release and its schema range, and the SBOM, so one signature
over the manifest bytes covers the release. The signature file is release/manifest.json.sig:

    {"format": "bnx-release-signature/1.0", "manifest_sha256": "<hex>", "key_id": "<hex, first 16 of SHA-256(raw public key)>",
     "signature": "<base64 Ed25519 signature over the manifest bytes>"}

The private key is the Owner's and never enters the repository or CI (D-SIG-1). The public key is committed as
release/release-signing.pub (32 raw bytes, base64, one line) once the Owner has generated it; until then releases are unsigned
and only a synthetic instance may install them (deploy/install_instance.py --require-signed refuses them).

Usage:
  release_sign.py keygen --private PATH --public PATH     (Owner's machine; PATH for the private key must not be in the repo)
  release_sign.py sign --private PATH [--manifest M]       (writes M.sig)
  release_sign.py verify [--public PATH] [--manifest M]    (exit 0 valid, 1 invalid or missing, 2 no public key)
  release_sign.py check-files [--manifest M]               (every migration file's SHA-256 equals the manifest's)
  release_sign.py authorize --private PATH --release R --commit SHA40 --instance UID --backup RUN_ID [--valid-days N]
                            [--manifest M] --out FILE      (Owner's machine: a signed PRODUCTION_DEPLOY authorization)
  release_sign.py authorize-bind --private PATH --release R --commit SHA40 --instance UID --owner-sub SUB [--valid-days N]
                            [--manifest M] --out FILE      (Owner's machine: a signed BIND_OWNER_IDENTITY for a real instance)
  release_sign.py check-source [--manifest M]              (every executable source file equals the manifest's)
  release_sign.py verify-authorization --file FILE [--public PATH]   (exit 0 valid, 1 invalid, 2 no public key)

A release authorization (format bnx-release-authorization/1.0) is the Owner's PRODUCTION_DEPLOY of one release candidate for one
instance, signed with the same key: {"statement": {"format", "purpose": "PRODUCTION_DEPLOY", "release", "commit",
"manifest_sha256", "instance_uid", "backup_run_id", "authorized_on", "valid_until"}, "key_id", "signature"}; the signature is
over the statement as canonical JSON (sorted keys, no spaces). The first production upgrade (deploy/upgrade_release.py) and the
production release gate (tools/s4/release_gate.py) accept only a statement that verifies with the Owner's key as committed at the
release tag (release_key(); PR86-C01: no caller-selected key in production) and names
their release, commit, manifest and (upgrade) instance and pre-upgrade backup (the latest verified backup, which the upgrade
tool's status command shows with the instance uid). The statement holds no household value: the instance uid and the backup run
id are random ids.

Executable source (PR86-F05): the manifest lists, with its SHA-256, every file of the release that runs or deploys it (SOURCE:
the Worker, the Executor, the PWA, the deploy tools, the bootstrap files and the migration runner, and this file). Because the
manifest is what the Owner signs, the signature binds the source too; check_source() compares a tree with the manifest."""
import argparse, base64, hashlib, json, os, sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
MANIFEST = os.path.join(ROOT, "release", "manifest.json")
PUBLIC = os.path.join(ROOT, "release", "release-signing.pub")
FORMAT = "bnx-release-signature/1.0"


def _crypto():
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey
    from cryptography.hazmat.primitives import serialization
    return Ed25519PrivateKey, Ed25519PublicKey, serialization


def key_id(raw_pub):
    return hashlib.sha256(raw_pub).hexdigest()[:16]


def load_public(path):
    raw = base64.b64decode(open(path).read().strip(), validate=True)
    if len(raw) != 32:
        raise ValueError("public key must be 32 raw Ed25519 bytes")
    return raw


def keygen(private, public):
    priv_cls, _, ser = _crypto()
    if os.path.abspath(private).startswith(ROOT + os.sep):
        raise SystemExit("refused: the private key must be stored outside the repository (D-SIG-1)")
    k = priv_cls.generate()
    raw = k.private_bytes(ser.Encoding.Raw, ser.PrivateFormat.Raw, ser.NoEncryption())
    fd = os.open(private, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(base64.b64encode(raw).decode() + "\n")
    pub = k.public_key().public_bytes(ser.Encoding.Raw, ser.PublicFormat.Raw)
    with open(public, "w") as f:
        f.write(base64.b64encode(pub).decode() + "\n")
    return key_id(pub)


def sign(private, manifest=MANIFEST):
    priv_cls, _, ser = _crypto()
    k = priv_cls.from_private_bytes(base64.b64decode(open(private).read().strip(), validate=True))
    body = open(manifest, "rb").read()
    pub = k.public_key().public_bytes(ser.Encoding.Raw, ser.PublicFormat.Raw)
    sig = {"format": FORMAT, "manifest_sha256": hashlib.sha256(body).hexdigest(), "key_id": key_id(pub),
           "signature": base64.b64encode(k.sign(body)).decode()}
    with open(manifest + ".sig", "w") as f:
        f.write(json.dumps(sig, indent=1, sort_keys=True) + "\n")
    return sig


def verify(public=PUBLIC, manifest=MANIFEST):
    """Returns (ok, reason). Never raises for a bad or missing signature."""
    if not os.path.exists(public):
        return None, "NO_PUBLIC_KEY"
    _, pub_cls, _ = _crypto()
    try:
        raw = load_public(public)
    except Exception:
        return False, "PUBLIC_KEY_MALFORMED"
    if not os.path.exists(manifest + ".sig"):
        return False, "UNSIGNED"
    try:
        sig = json.load(open(manifest + ".sig"))
        body = open(manifest, "rb").read()
        if sig.get("format") != FORMAT:
            return False, "SIGNATURE_FORMAT"
        if sig.get("key_id") != key_id(raw):
            return False, "KEY_MISMATCH"
        if sig.get("manifest_sha256") != hashlib.sha256(body).hexdigest():
            return False, "MANIFEST_CHANGED"
        pub_cls.from_public_bytes(raw).verify(base64.b64decode(sig["signature"], validate=True), body)
    except Exception as e:                       # InvalidSignature, bad base64, bad JSON
        return False, "SIGNATURE_INVALID" if type(e).__name__ == "InvalidSignature" else "SIGNATURE_MALFORMED"
    return True, "VALID"


KEY_PATH = "release/release-signing.pub"
# PR93-P1-01: the trust anchor's git runs with a fixed binary, a fixed PATH and no caller configuration: every GIT_* variable is
# dropped, the system, global and XDG configuration files are replaced by none (HOME is an empty directory), the working
# directory is outside any repository unless a checkout is named, replace objects are off, and TLS trust overrides
# (SSL_CERT_FILE, SSL_CERT_DIR, CURL_CA_BUNDLE) are dropped. So no environment variable, configuration file or url.*.insteadOf
# rule of the caller can substitute another repository or another object for the Owner's.
GIT_CANDIDATES = ("/usr/bin/git", "/bin/git", "/usr/local/bin/git", "/opt/homebrew/bin/git")
DROP_ENV = ("HOME", "XDG_CONFIG_HOME", "PATH", "SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE", "PREFIX")


def git_binary():
    for g in GIT_CANDIDATES:
        if os.path.isfile(g) and os.access(g, os.X_OK):
            return g
    return None


def git_isolated(args, cwd=None, timeout=60):
    """subprocess.CompletedProcess (bytes) of git run without any caller-controlled git setting (see above); returncode 127
    when no git binary is found in the fixed locations. cwd None: an empty temporary directory (no repository)."""
    import shutil
    import subprocess
    import tempfile
    g = git_binary()
    if g is None:
        return subprocess.CompletedProcess(args, 127, b"", b"no git binary")
    home = tempfile.mkdtemp(prefix="bnx-git-")
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_") and k not in DROP_ENV}
    env.update(HOME=home, XDG_CONFIG_HOME=home, PATH="/usr/bin:/bin", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
               GIT_CONFIG_SYSTEM=os.devnull, GIT_TERMINAL_PROMPT="0", GIT_NO_REPLACE_OBJECTS="1", GIT_ASKPASS="/bin/false",
               GIT_CEILING_DIRECTORIES=os.path.dirname(home), LC_ALL="C")
    try:
        return subprocess.run([g, "--no-replace-objects", *args], cwd=cwd or home, env=env, capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as e:
        return subprocess.CompletedProcess(args, 124, b"", str(e).encode())
    finally:
        shutil.rmtree(home, ignore_errors=True)


def release_key(root, release, commit):
    """(public key path, None) or (None, "CODE: reason"): the production trust anchor (PR86-C01). The Owner's release-signing
    key is the one committed at the Owner-created tag of the release, never a key the caller names: the tag refs/tags/<release>
    must name the commit, release/release-signing.pub must be in that commit's tree, and the working tree's copy must be the
    same bytes (it is the file returned). Offline (git only). Production paths use owner_release_key(), which also checks the
    tag on the Owner's repository."""
    def git(*a):
        r = git_isolated(list(a), cwd=root)
        return r.stdout if r.returncode == 0 else None
    if git("rev-parse", "--show-toplevel") is None or os.path.realpath(git("rev-parse", "--show-toplevel").decode().strip()) != os.path.realpath(root):
        return None, f"RELEASE_TAG_MISSING: {root} is not the top of a git checkout"
    tagged = git("rev-parse", "--verify", "-q", f"refs/tags/{release}^{{commit}}")
    if tagged is None:
        return None, f"RELEASE_TAG_MISSING: no tag {release} (the Owner creates it on the release commit)"
    if tagged.decode().strip() != commit:
        return None, f"RELEASE_TAG_MISMATCH: the tag {release} names {tagged.decode().strip()}, not {commit}"
    raw = git("show", f"{commit}:{KEY_PATH}")
    if raw is None:
        return None, f"RELEASE_KEY_MISSING: the release commit holds no {KEY_PATH}"
    path = os.path.join(root, KEY_PATH)
    if not os.path.isfile(path) or open(path, "rb").read() != raw:
        return None, f"RELEASE_KEY_MISMATCH: {KEY_PATH} differs from the one committed at the tag"
    try:
        load_public(path)
    except Exception:
        return None, "RELEASE_KEY_MISMATCH: the committed key is not an Ed25519 public key"
    return path, None


RELEASE_REPOSITORY = "https://github.com/walter-luo/balnexa.git"     # the Owner's repository: its tags are the Owner's releases


def owner_tag(release, repository=RELEASE_REPOSITORY):
    """-> the commit the Owner's repository tags as the release, or None when it has no such tag or cannot be read"""
    import re
    if not re.fullmatch(r"V[0-9]+\.[0-9]+-R[0-9]{2,}", release or ""):
        return None
    r = git_isolated(["ls-remote", "--tags", "--", repository, f"refs/tags/{release}", f"refs/tags/{release}^{{}}"])
    if r.returncode != 0:
        return None
    refs = {}
    for ln in r.stdout.decode("utf-8", "replace").splitlines():
        sha, _, ref = ln.partition("\t")
        if re.fullmatch(r"[0-9a-f]{40}", sha) and ref in (f"refs/tags/{release}", f"refs/tags/{release}^{{}}"):
            refs[ref] = sha
    # an annotated tag: the peeled ^{} line names the commit; a lightweight tag: the tag line itself names it
    return refs.get(f"refs/tags/{release}^{{}}") or refs.get(f"refs/tags/{release}")


def owner_release_key(root, release, commit, repository=RELEASE_REPOSITORY):
    """(public key path, None) or (None, "CODE: reason"): the production trust anchor of every production path (PR86-C01): the
    upgrade tool, the release gate (target production) and the installer (--data-class real). release_key() offline, and the
    tag read from the Owner's repository must name the same commit; a tag that is absent there, names another commit or cannot
    be read fails closed. The repository is a parameter for in-process tests only; no command-line option or environment
    variable reaches it."""
    pub, why = release_key(root, release, commit)
    if why:
        return None, why
    at = owner_tag(release, repository)
    if at is None:
        return None, f"RELEASE_TAG_UNVERIFIED: the tag {release} cannot be read from the Owner's repository {repository}"
    if at != commit:
        return None, f"RELEASE_TAG_MISMATCH: the Owner's repository tags {release} on {at}, not {commit}"
    return pub, None


AUTH_FORMAT = "bnx-release-authorization/1.0"
AUTH_KEYS = ("format", "purpose", "release", "commit", "manifest_sha256", "instance_uid", "backup_run_id", "authorized_on",
             "valid_until")
UUID_RE = r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
# the executable source of a release (paths relative to the repository root; directories are walked)
SOURCE = ("apps/executor", "apps/pwa/public", "apps/worker/src", "apps/worker/node", "apps/worker/package.json",
          "apps/worker/package-lock.json", "apps/worker/wrangler.template.toml", "deploy", "db/bootstrap", "db/tools",
          "spec/sin-detector", "tools/s4/release_sign.py")
# spec/sin-detector: the Worker and the Executor load the SIN detector specification at run time (PR86-C03)
SKIP_DIRS = {"__pycache__", "node_modules"}


def source_files(root=ROOT):
    """{relative path: sha256} of the executable source under root (no caches, no installed packages, no dot files)"""
    out = {}
    for s in SOURCE:
        p = os.path.join(root, s)
        if os.path.isfile(p):
            out[s] = hashlib.sha256(open(p, "rb").read()).hexdigest()
            continue
        for d, dirs, files in os.walk(p):
            dirs[:] = sorted(x for x in dirs if x not in SKIP_DIRS and not x.startswith("."))
            for f in sorted(files):
                if f.startswith(".") or f.endswith(".pyc"):
                    continue
                fp = os.path.join(d, f)
                out[os.path.relpath(fp, root).replace(os.sep, "/")] = hashlib.sha256(open(fp, "rb").read()).hexdigest()
    return dict(sorted(out.items()))


def source_digest(files):
    return hashlib.sha256("".join(f"{p}\0{h}\n" for p, h in sorted(files.items())).encode()).hexdigest()


def check_source(manifest=MANIFEST, root=ROOT):
    """Every executable source file under root equals the manifest's list (CHANGED, UNLISTED, MISSING), and the list's digest
    is the manifest's."""
    m = json.load(open(manifest))
    src = m.get("source") or {}
    listed = {x["path"]: x["sha256"] for x in src.get("files") or []}
    if not listed or src.get("sha256") != source_digest(listed):
        return ["NO_SOURCE_LIST"]
    have = source_files(root)
    errs = [f"CHANGED {p}" for p in have if p in listed and have[p] != listed[p]]
    errs += [f"UNLISTED {p}" for p in have if p not in listed] + [f"MISSING {p}" for p in listed if p not in have]
    return sorted(errs)


def canonical(statement):
    return json.dumps(statement, sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode()


def authorize(private, release, commit, instance_uid, out, manifest=MANIFEST, valid_days=14, today=None, backup_run_id=None):
    """The Owner's signed PRODUCTION_DEPLOY of one release candidate for one instance (written to out, never into the repo)."""
    import datetime as dt
    import re
    if not re.fullmatch(r"V[0-9]+\.[0-9]+-R[0-9]{2,}", release or ""):
        raise ValueError("release: V<major>.<minor>-R<nn>")
    if not re.fullmatch(r"[0-9a-f]{40}", commit or ""):
        raise ValueError("commit: 40 hex")
    if not re.fullmatch(UUID_RE, instance_uid or ""):
        raise ValueError("instance: the instance uid (bnx.instance_identity)")
    if not re.fullmatch(UUID_RE, backup_run_id or ""):
        raise ValueError("backup: the run id of the latest verified backup (upgrade_release.py status)")
    if not 1 <= int(valid_days) <= 30:
        raise ValueError("valid-days: 1 to 30")
    if os.path.abspath(out).startswith(ROOT + os.sep):
        raise ValueError("the authorization is kept outside the repository")
    priv_cls, _, ser = _crypto()
    k = priv_cls.from_private_bytes(base64.b64decode(open(private).read().strip(), validate=True))
    on = today or dt.date.today()
    st = {"format": AUTH_FORMAT, "purpose": "PRODUCTION_DEPLOY", "release": release, "commit": commit,
          "manifest_sha256": hashlib.sha256(open(manifest, "rb").read()).hexdigest(), "instance_uid": instance_uid,
          "backup_run_id": backup_run_id, "authorized_on": on.isoformat(), "valid_until": (on + dt.timedelta(days=int(valid_days))).isoformat()}
    pub = k.public_key().public_bytes(ser.Encoding.Raw, ser.PublicFormat.Raw)
    doc = {"statement": st, "key_id": key_id(pub), "signature": base64.b64encode(k.sign(canonical(st))).decode()}
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(json.dumps(doc, indent=1, sort_keys=True) + "\n")
    return doc


BIND_PURPOSE = "BIND_OWNER_IDENTITY"
BIND_KEYS = ("format", "purpose", "release", "commit", "manifest_sha256", "instance_uid", "owner_sub_sha256", "authorized_on",
             "valid_until")


def sub_digest(sub):
    return hashlib.sha256(f"https://accounts.google.com\n{sub}".encode()).hexdigest()


def authorize_bind(private, release, commit, instance_uid, owner_sub, out, manifest=MANIFEST, valid_days=7, today=None):
    """The Owner's signed BIND_OWNER_IDENTITY (PR93-P1-02): on a real instance the installer binds the Owner's Google subject
    only with this statement, for this release, commit, manifest, instance and subject (kept as a SHA-256), within its dates."""
    import datetime as dt
    import re
    if not re.fullmatch(r"V[0-9]+\.[0-9]+-R[0-9]{2,}", release or ""):
        raise ValueError("release: V<major>.<minor>-R<nn>")
    if not re.fullmatch(r"[0-9a-f]{40}", commit or ""):
        raise ValueError("commit: 40 hex")
    if not re.fullmatch(UUID_RE, instance_uid or ""):
        raise ValueError("instance: the instance uid (bnx.instance_identity)")
    if not re.fullmatch(r"[0-9]{6,30}", owner_sub or ""):
        raise ValueError("owner-sub: the numeric Google subject shown by the install probe")
    if not 1 <= int(valid_days) <= 30:
        raise ValueError("valid-days: 1 to 30")
    if os.path.abspath(out).startswith(ROOT + os.sep):
        raise ValueError("the authorization is kept outside the repository")
    priv_cls, _, ser = _crypto()
    k = priv_cls.from_private_bytes(base64.b64decode(open(private).read().strip(), validate=True))
    on = today or dt.date.today()
    st = {"format": AUTH_FORMAT, "purpose": BIND_PURPOSE, "release": release, "commit": commit,
          "manifest_sha256": hashlib.sha256(open(manifest, "rb").read()).hexdigest(), "instance_uid": instance_uid,
          "owner_sub_sha256": sub_digest(owner_sub), "authorized_on": on.isoformat(),
          "valid_until": (on + dt.timedelta(days=int(valid_days))).isoformat()}
    pub = k.public_key().public_bytes(ser.Encoding.Raw, ser.PublicFormat.Raw)
    doc = {"statement": st, "key_id": key_id(pub), "signature": base64.b64encode(k.sign(canonical(st))).decode()}
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(json.dumps(doc, indent=1, sort_keys=True) + "\n")
    return doc


def bind_problems(st, release, commit, manifest, today, instance_uid, owner_sub):
    """What does not match in a verified BIND_OWNER_IDENTITY statement (empty when it authorizes this binding here and now)"""
    import datetime as dt
    p = [name for name, key, want in (("release", "release", release), ("commit", "commit", commit),
                                      ("instance", "instance_uid", instance_uid)) if st.get(key) != want]
    if st.get("manifest_sha256") != hashlib.sha256(open(manifest, "rb").read()).hexdigest():
        p.append("manifest")
    if st.get("owner_sub_sha256") != sub_digest(owner_sub):
        p.append("subject")
    try:
        on, until = dt.date.fromisoformat(st["authorized_on"]), dt.date.fromisoformat(st["valid_until"])
        if not (on <= today <= until) or until > on + dt.timedelta(days=30):
            p.append("date")
    except (KeyError, TypeError, ValueError):
        p.append("date")
    return p


def verify_authorization(path, public=PUBLIC, purpose="PRODUCTION_DEPLOY"):
    """(statement or None, reason): VALID only for a well-formed statement signed by the key in public. The caller checks
    that the statement names its release, commit, manifest, instance and date."""
    if not os.path.exists(public):
        return None, "NO_PUBLIC_KEY"
    _, pub_cls, _ = _crypto()
    try:
        raw = load_public(public)
    except Exception:
        return None, "PUBLIC_KEY_MALFORMED"
    try:
        doc = json.load(open(path))
        st = doc["statement"]
        keys = BIND_KEYS if purpose == BIND_PURPOSE else AUTH_KEYS
        if not isinstance(st, dict) or set(st) != set(keys) or st["format"] != AUTH_FORMAT or st["purpose"] != purpose:
            return None, "AUTHORIZATION_FORMAT"
        if doc.get("key_id") != key_id(raw):
            return None, "KEY_MISMATCH"
        pub_cls.from_public_bytes(raw).verify(base64.b64decode(doc["signature"], validate=True), canonical(st))
    except OSError:
        return None, "AUTHORIZATION_MISSING"
    except Exception as e:                       # InvalidSignature, bad base64, bad JSON, missing keys
        return None, "SIGNATURE_INVALID" if type(e).__name__ == "InvalidSignature" else "AUTHORIZATION_MALFORMED"
    return st, "VALID"


def authorization_problems(st, release, commit, manifest, today, instance_uid=None, backup_run_id=None):
    """What does not match in a verified statement (empty when it authorizes this release here and now). The instance and the
    backup are compared when given (the upgrade tool gives both; the offline release gate cannot)."""
    import datetime as dt
    import re
    p = []
    if st.get("release") != release:
        p.append("release")
    if st.get("commit") != commit:
        p.append("commit")
    if st.get("manifest_sha256") != hashlib.sha256(open(manifest, "rb").read()).hexdigest():
        p.append("manifest")
    if instance_uid is not None and st.get("instance_uid") != instance_uid:
        p.append("instance")
    if not re.fullmatch(UUID_RE, str(st.get("backup_run_id"))) or (backup_run_id is not None and st.get("backup_run_id") != backup_run_id):
        p.append("backup")
    try:
        on, until = dt.date.fromisoformat(st["authorized_on"]), dt.date.fromisoformat(st["valid_until"])
        if not (on <= today <= until) or until > on + dt.timedelta(days=30):
            p.append("date")
    except (KeyError, TypeError, ValueError):
        p.append("date")
    return p


def check_files(manifest=MANIFEST, mig_dir=os.path.join(ROOT, "db", "migrations")):
    """Every migration listed in the manifest exists with the listed SHA-256, and no migration file is unlisted."""
    m = json.load(open(manifest))
    listed = {x["file"]: x["sha256"] for x in m["migrations"]}
    errs = []
    on_disk = sorted(f for f in os.listdir(mig_dir) if f.endswith(".sql"))
    for f in on_disk:
        if f not in listed:
            errs.append(f"UNLISTED {f}")
        elif hashlib.sha256(open(os.path.join(mig_dir, f), "rb").read()).hexdigest() != listed[f]:
            errs.append(f"CHANGED {f}")
    for f in listed:
        if f not in on_disk:
            errs.append(f"MISSING {f}")
    return errs


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    g = sub.add_parser("keygen"); g.add_argument("--private", required=True); g.add_argument("--public", default=PUBLIC)
    s = sub.add_parser("sign"); s.add_argument("--private", required=True); s.add_argument("--manifest", default=MANIFEST)
    v = sub.add_parser("verify"); v.add_argument("--public", default=PUBLIC); v.add_argument("--manifest", default=MANIFEST)
    c = sub.add_parser("check-files"); c.add_argument("--manifest", default=MANIFEST)
    z = sub.add_parser("authorize"); z.add_argument("--private", required=True); z.add_argument("--release", required=True)
    z.add_argument("--commit", required=True); z.add_argument("--instance", required=True); z.add_argument("--backup", required=True)
    z.add_argument("--valid-days", type=int, default=14)
    z.add_argument("--manifest", default=MANIFEST); z.add_argument("--out", required=True)
    y = sub.add_parser("authorize-bind"); y.add_argument("--private", required=True); y.add_argument("--release", required=True)
    y.add_argument("--commit", required=True); y.add_argument("--instance", required=True); y.add_argument("--owner-sub", required=True)
    y.add_argument("--valid-days", type=int, default=7); y.add_argument("--manifest", default=MANIFEST); y.add_argument("--out", required=True)
    w = sub.add_parser("verify-authorization"); w.add_argument("--file", required=True); w.add_argument("--public", default=PUBLIC)
    x = sub.add_parser("check-source"); x.add_argument("--manifest", default=MANIFEST)
    a = ap.parse_args()
    if a.cmd == "check-source":
        errs = check_source(a.manifest)
        print("\n".join(errs) if errs else "executable source matches the manifest")
        return 1 if errs else 0
    if a.cmd == "authorize":
        d = authorize(a.private, a.release, a.commit, a.instance, a.out, a.manifest, a.valid_days, backup_run_id=a.backup)
        print(f"authorization for {a.release} written to {a.out}, valid until {d['statement']['valid_until']}")
        return 0
    if a.cmd == "authorize-bind":
        d = authorize_bind(a.private, a.release, a.commit, a.instance, a.owner_sub, a.out, a.manifest, a.valid_days)
        print(f"binding authorization for {a.release} written to {a.out}, valid until {d['statement']['valid_until']}")
        return 0
    if a.cmd == "verify-authorization":
        st, why = verify_authorization(a.file, a.public)
        print(why if st is None else json.dumps(st, sort_keys=True))
        return 0 if st else (2 if why == "NO_PUBLIC_KEY" else 1)
    if a.cmd == "keygen":
        print(f"key {keygen(a.private, a.public)} written; keep the private key offline")
        return 0
    if a.cmd == "sign":
        print(f"signed {a.manifest} with key {sign(a.private, a.manifest)['key_id']}")
        return 0
    if a.cmd == "verify":
        ok, why = verify(a.public, a.manifest)
        print(why)
        return 0 if ok else (2 if ok is None else 1)
    errs = check_files(a.manifest)
    print("\n".join(errs) if errs else "migration files match the manifest")
    return 1 if errs else 0


if __name__ == "__main__":
    sys.exit(main())
