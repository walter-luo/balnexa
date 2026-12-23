#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Prove that a later commit carries the signed release of an earlier tagged commit unchanged (go-live step 1, 2026-12-20).

Evidence commits land on main after a release is tagged (regression records, provider sessions). Before go-live the Owner
needs to know that main still holds the release the Owner signed, so that the tag and its signature stay valid and no new
tag is needed. This tool compares the two commits through git objects only (no working tree, no network):

  E1  release/manifest.json, release/manifest.json.sig and release/release-signing.pub are the same git blobs at both commits
      (and at the release tag, when it is given).
  E2  every file the signed manifest covers is the same git blob at both commits and hashes to the manifest's SHA-256 at the
      later commit: each migration (db/migrations), each executable source file (manifest source.files, the roots of
      tools/s4/release_sign.py SOURCE), the AI-ENTRY template and the skill index (skills/INDEX.csv, which carries each
      released skill's SHA-256).
  E3  the later commit adds no file under a signed source root (a new file there would make the source check fail).
  E4  the list of files that differ between the commits, each classified as covered (must be empty) or not covered.

The release signature itself (release_sign.py verify), the manifest rebuild (release_manifest.py --check) and the source
check of a clean checkout (release_sign.py check-source) are run separately on a checkout of the later commit.

Usage: release_equivalence.py --released SHA --later SHA [--tag NAME] [--json OUT]
Exit 0 when every check holds, 1 otherwise."""
import argparse, hashlib, json, os, subprocess, sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import release_sign  # noqa: E402

RELEASE_FILES = ["release/manifest.json", "release/manifest.json.sig", "release/release-signing.pub"]


def git(*args, binary=False):
    r = subprocess.run(["git", "-C", ROOT, *args], capture_output=True)
    if r.returncode:
        raise SystemExit(f"git {' '.join(args)}: {r.stderr.decode(errors='replace').strip()}")
    return r.stdout if binary else r.stdout.decode()


def blob(commit, path):
    r = subprocess.run(["git", "-C", ROOT, "rev-parse", "--verify", "-q", f"{commit}:{path}"], capture_output=True, text=True)
    return r.stdout.strip() or None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--released", required=True)
    ap.add_argument("--later", required=True)
    ap.add_argument("--tag")
    ap.add_argument("--json")
    a = ap.parse_args()
    rel, lat = git("rev-parse", a.released).strip(), git("rev-parse", a.later).strip()
    out = {"released": rel, "later": lat, "tag": None, "checks": {}, "problems": []}
    bad = out["problems"]
    if a.tag:
        t = git("rev-parse", f"{a.tag}^{{commit}}").strip()
        out["tag"] = {"name": a.tag, "commit": t}
        if t != rel:
            bad.append(f"E1 tag {a.tag} names {t}, not {rel}")
    if subprocess.run(["git", "-C", ROOT, "merge-base", "--is-ancestor", rel, lat]).returncode:
        bad.append("E0 the released commit is not an ancestor of the later commit")

    e1 = {}
    for p in RELEASE_FILES:
        b = {"released": blob(rel, p), "later": blob(lat, p)}
        if a.tag:
            b["tag"] = blob(a.tag, p)
        e1[p] = b
        if None in b.values() or len(set(b.values())) != 1:
            bad.append(f"E1 {p} differs or is missing: {b}")
    out["checks"]["E1_release_files"] = e1

    man = json.loads(git("show", f"{lat}:release/manifest.json"))
    covered = {}
    for m in man["migrations"]:
        covered[f"db/migrations/{m['file']}"] = m["sha256"]
    for f in man["source"]["files"]:
        covered[f["path"]] = f["sha256"]
    covered[man["ai_entry_template"]["path"]] = man["ai_entry_template"]["sha256"]
    covered["skills/INDEX.csv"] = None   # carries each skill's SHA-256 (manifest "skills" is read from it)
    e2 = {"files": len(covered), "same_blob": 0, "sha256_equal_manifest": 0}
    for p, want in sorted(covered.items()):
        b1, b2 = blob(rel, p), blob(lat, p)
        if not b1 or b1 != b2:
            bad.append(f"E2 {p}: blob {b1} at released, {b2} at later")
            continue
        e2["same_blob"] += 1
        if want is not None:
            got = hashlib.sha256(git("cat-file", "blob", b2, binary=True)).hexdigest()
            if got != want:
                bad.append(f"E2 {p}: sha256 {got} at later, manifest says {want}")
            else:
                e2["sha256_equal_manifest"] += 1
    rows = [ln.split(",") for ln in git("show", f"{lat}:skills/INDEX.csv").splitlines() if ln.strip()]
    col = {k: i for i, k in enumerate(rows[0])}
    idx = {r[col["name"]]: r[col["sha256"]] for r in rows[1:]}
    sk_bad = [s["name"] for s in man["skills"] if idx.get(s["name"]) != s["sha256"]]
    if sk_bad:
        bad.append(f"E2 skills/INDEX.csv differs from the manifest for {sk_bad}")
    e2["skills_in_index_equal_manifest"] = len(man["skills"]) - len(sk_bad)
    out["checks"]["E2_covered_files"] = e2

    changed = [ln for ln in git("diff", "--name-status", "--no-renames", rel, lat).splitlines() if ln.strip()]
    roots = release_sign.SOURCE
    def under_root(p):
        return any(p == r or p.startswith(r.rstrip("/") + "/") for r in roots)
    rows_e4, hit = [], []
    for ln in changed:
        st, p = ln.split("\t", 1)
        c = p in covered or under_root(p) or p in RELEASE_FILES or p.startswith("db/migrations/")
        rows_e4.append({"status": st, "path": p, "covered": c})
        if c:
            hit.append(ln)
    if hit:
        bad.append(f"E3/E4 changed files under the signed release: {hit}")
    by_top = {}
    for r in rows_e4:
        top = "/".join(r["path"].split("/")[:2]) if r["path"].startswith(("EVIDENCE/", "docs/", "tests/", "tools/")) else r["path"].split("/")[0]
        by_top[top] = by_top.get(top, 0) + 1
    out["checks"]["E3_new_files_under_signed_roots"] = [r["path"] for r in rows_e4 if r["status"] == "A" and under_root(r["path"])]
    out["checks"]["E4_changed_files"] = {"count": len(rows_e4), "covered": len(hit), "by_area": dict(sorted(by_top.items())),
                                         "list": rows_e4}
    out["verdict"] = "EQUIVALENT" if not bad else "DIFFERENT"
    text = json.dumps(out, indent=1, sort_keys=True) + "\n"
    if a.json:
        open(a.json, "w").write(text)
    print(json.dumps({k: v for k, v in out.items() if k != "checks"} | {"E2": e2, "E4_count": len(rows_e4),
                      "E4_covered": len(hit), "E4_by_area": out["checks"]["E4_changed_files"]["by_area"]}, indent=1))
    return 0 if not bad else 1


if __name__ == "__main__":
    sys.exit(main())
