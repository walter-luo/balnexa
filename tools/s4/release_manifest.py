#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""INS-1 release manifest (WP matrix V1.2 phase 2.6; UA V1.2 §9.1 deploy rule; IL V1.2 §4).

Builds release/manifest.json from the repository: the Worker release and its schema range (apps/worker/src/release.js),
every migration with its SHA-256 (the value the runner records in bnx.schema_migrations), the minimum Worker release for each
migration, the Executor version, the PWA shell version, the released skills (skills/INDEX.csv: name, version, status, byte
SHA-256 of SKILL.md) and the AI-ENTRY template with its configuration schema and byte SHA-256 (WP13; BR-GEN-8: Markdown files
keep their byte SHA-256), the executable source of the release with the SHA-256 of every file (tools/s4/release_sign.py
SOURCE; PR86-F05: the signature over the manifest binds the code that runs, and the upgrade tool and the release gate compare
the tree with it), and a dependency list (SBOM: npm lockfiles and the hash-pinned Python requirements). The installer
and the upgrade path read it (the skills go to bnx.install_skill_release); nothing in it is secret.

Rules checked (--check, also run in CI):
  R1 the Worker's extension range ends at the newest migration, and starts at most one migration earlier (N-1)
  R2 every migration file name is <4 digits>_<name>.sql, versions strictly increase, and none is listed twice
  R3 min_worker_release of every migration is a release that supports it (the deploy rule: the Worker that understands a
     migration is deployed before the migration runs). The value is the first manifest release that listed it; a migration
     first seen by this run gets this release
  R4 the committed manifest matches what this run builds (no drift), unless --write is given
  R5 the PWA shell cache (apps/pwa/public/app/sw.js VERSION) is bnx-shell-<release>-<first 12 hex of the SHA-256 over the
     shell files>, so any change to a shell file installs a new cache (PR #98 review P1-4); --write sets it

Usage:  release_manifest.py --write     (rebuild release/manifest.json)
        release_manifest.py --check     (exit 1 on any rule violation or drift)"""
import argparse, hashlib, json, os, re, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import release_sign  # noqa: E402
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "db", "tools"))
import run_migrations as RM  # noqa: E402

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
OUT = os.path.join(ROOT, "release", "manifest.json")
MIG = os.path.join(ROOT, "db", "migrations")


def read(p):
    with open(os.path.join(ROOT, p)) as f:
        return f.read()


def worker_release():
    s = read("apps/worker/src/release.js")
    ver = re.search(r"version:\s*'([^']+)'", s).group(1)
    core = re.search(r"core:\s*\['(\d{4})',\s*'(\d{4})'\]", s).groups()
    ext = re.search(r"extension:\s*\['(\d{4})',\s*'(\d{4})'\]", s).groups()
    kinds = re.findall(r"'([a-z]+\.[a-z_]+)'", re.search(r"work_kinds:\s*\[([^\]]*)\]", s).group(1))
    return {"version": ver, "supports_schema": {"core": list(core), "extension": list(ext)}, "work_kinds": kinds}


def migrations():
    """R2 with the runner's own inventory (PR86-C02: the listed set is the set the runner applies): any entry of db/migrations
    that is not <4 digits>_<name>.sql, or a version given twice, is an error"""
    out, errs = [], []
    try:
        files = RM.inventory(MIG)
    except RM.Stop as e:
        return [], [f"R2 {str(e)[5:]}"]
    for f in files:
        b = open(os.path.join(MIG, f), "rb").read()
        out.append({"version": f[:4], "file": f, "sha256": hashlib.sha256(b).hexdigest()})
    vs = [x["version"] for x in out]
    if vs != sorted(set(vs)):
        errs.append("R2 migration versions not strictly increasing")
    return out, errs


def sbom():
    deps = []
    for lock in ("apps/worker/package-lock.json", "deploy/package-lock.json"):
        p = os.path.join(ROOT, lock)
        if not os.path.exists(p):
            continue
        j = json.load(open(p))
        for k, v in sorted((j.get("packages") or {}).items()):
            if k.startswith("node_modules/") and not v.get("dev"):
                deps.append({"ecosystem": "npm", "name": k.split("node_modules/")[-1], "version": v.get("version"),
                             "integrity": v.get("integrity"), "source": lock})
    for req in ("apps/executor/requirements.txt",):
        for m in re.finditer(r"^([A-Za-z0-9_.-]+)==([^\s\\]+)", read(req), re.M):
            deps.append({"ecosystem": "pypi", "name": m.group(1), "version": m.group(2), "source": req})
    return deps


def executor_version():
    m = re.search(r'EXECUTOR_RELEASE\s*=\s*"([^"]+)"', read("apps/executor/bnx_exec/jobs.py"))
    return m.group(1) if m else None


SW = "apps/pwa/public/app/sw.js"


def shell_version():
    m = re.search(r"VERSION\s*=\s*'([^']+)'", read(SW))
    return m.group(1) if m else None


def shell_expected():
    """R5: the cache name the shell files call for: the release and a digest over every file of the SHELL list"""
    lst = re.search(r"const SHELL = \[(.*?)\];", read(SW), re.S).group(1)
    paths = sorted({"apps/pwa/public/app/" + ("index.html" if u in ("/app/", "/app/index.html") else u[len("/app/"):])
                    for u in re.findall(r"'(/app/[^']*)'", lst)})
    h = hashlib.sha256()
    for p in paths:
        h.update(p.encode() + b"\0" + open(os.path.join(ROOT, p), "rb").read() + b"\0")
    return f"bnx-shell-{worker_release()['version']}-{h.hexdigest()[:12]}"


def set_shell_version():
    s, want = read(SW), shell_expected()
    new = re.sub(r"(const VERSION\s*=\s*')[^']+(')", lambda m: m.group(1) + want + m.group(2), s, count=1)
    if new != s:
        open(os.path.join(ROOT, SW), "w").write(new)


def skills():
    """the skills of skills/INDEX.csv (tools/s4/skill_index.py keeps it in step with the files) and the AI-ENTRY template"""
    rows = [ln.split(",") for ln in read("skills/INDEX.csv").splitlines() if ln.strip()]
    col = {k: i for i, k in enumerate(rows[0])}
    out = [{"name": r[col["name"]], "version": r[col["version"]], "status": r[col["status"]], "sha256": r[col["sha256"]]} for r in rows[1:]]
    tp = "skills/BALNEXA-AI-ENTRY.template.md"
    raw = open(os.path.join(ROOT, tp), "rb").read()
    m = re.search(rb"ai-entry/(\d+\.\d+)", raw)
    return out, {"path": tp, "schema": "ai-entry/" + m.group(1).decode() if m else None, "sha256": hashlib.sha256(raw).hexdigest()}


def source():
    files = release_sign.source_files(ROOT)
    return {"roots": list(release_sign.SOURCE), "files": [{"path": p, "sha256": h} for p, h in files.items()],
            "sha256": release_sign.source_digest(files)}


def build(prev):
    w = worker_release()
    migs, errs = migrations()
    first = {m["version"]: m.get("min_worker_release") for m in (prev or {}).get("migrations", [])}
    for m in migs:
        m["min_worker_release"] = first.get(m["version"]) or w["version"]
    ext = [m["version"] for m in migs if m["version"] >= "9000"]
    lo, hi = w["supports_schema"]["extension"]
    if not ext or hi != ext[-1]:
        errs.append(f"R1 worker extension range ends at {hi}, newest migration is {ext[-1] if ext else None}")
    if ext and lo not in ext[-2:]:
        errs.append(f"R1 worker extension range starts at {lo}; N-1 is {ext[-2] if len(ext) > 1 else ext[-1]}")
    olds = {m["version"]: m["sha256"] for m in (prev or {}).get("migrations", [])}
    for m in migs:
        if m["version"] in olds and olds[m["version"]] != m["sha256"]:
            errs.append(f"R4 migration {m['file']} changed after it was released (migrations are immutable)")
    if shell_version() != shell_expected():
        errs.append(f"R5 {SW} VERSION is {shell_version()}, the shell files call for {shell_expected()}: run --write")
    sk, tmpl = skills()
    man = {"format": "bnx-release-manifest/1.0", "worker": w, "executor": executor_version(), "pwa_shell": shell_version(),
           "migrations": migs, "skills": sk, "ai_entry_template": tmpl, "sbom": sbom(), "source": source()}
    return man, errs


def main():
    ap = argparse.ArgumentParser()
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--write", action="store_true")
    g.add_argument("--check", action="store_true")
    a = ap.parse_args()
    prev = json.load(open(OUT)) if os.path.exists(OUT) else None
    if a.write:
        set_shell_version()                    # R5 first: sw.js is release source, so the source digest below includes it
    man, errs = build(prev)
    if a.write:
        errs = [e for e in errs if not e.startswith("R4")]
    if errs:
        print("\n".join(errs))
        return 1
    text = json.dumps(man, indent=1, sort_keys=True) + "\n"
    if a.write:
        os.makedirs(os.path.dirname(OUT), exist_ok=True)
        open(OUT, "w").write(text)
        print(f"wrote {os.path.relpath(OUT, ROOT)}: worker {man['worker']['version']}, {len(man['migrations'])} migrations, "
              f"{len(man['sbom'])} dependencies")
        return 0
    if prev is None or json.dumps(prev, indent=1, sort_keys=True) + "\n" != text:
        print("R4 release/manifest.json is out of date: run tools/s4/release_manifest.py --write and commit it")
        return 1
    print(f"release manifest OK: worker {man['worker']['version']}, {len(man['migrations'])} migrations, {len(man['sbom'])} dependencies")
    return 0


if __name__ == "__main__":
    sys.exit(main())
