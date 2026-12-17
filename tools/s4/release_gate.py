#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Release gates (BR V2.1 BR-OPS-3, BR-OPS-4, BR-INST-1; AT-BR-LIFE; WP13). Checks one release candidate against the repository
and refuses it, gate by gate, when a required reference is missing. It reads files and git only: it never deploys, never
contacts a provider and never touches a database (no production action).

Candidate (JSON):
  release              "V<major>.<minor>-R<nn>"
  commit               the full commit id of the release
  target               "test" or "production"
  data_class           the data class of the target instance: synthetic or owner_test (test), real (production)
  issues               the issue numbers the release fixes; each is cited as #n in its CHANGELOG section
  regression           EVIDENCE/regression record ids of this commit; together they cover PostgreSQL 16 C, 17 C and 17 ICU
  rollback             {"previous_release": "V…", "procedure": "<repository path of the rollback procedure>"}
  log                  the daily-log entry that records the release: "Balnexa_Daily_Log_YYYY-MM YYYY-MM-DD" (never a link)
  owner_authorization  production only: {"date": "YYYY-MM-DD", "reference": "<where the Owner authorized it>"}

Gates, in order: version, changelog, issues, regression, manifest, migrations, rollback, tag, log, data_class, authorization.
A missing or failing gate is reported as GATE_MISSING:<gate> with the reason; the verdict is PASS only when no gate is missing.

Usage: release_gate.py --candidate FILE [--root DIR] [--public KEY]     exit 0 PASS, 1 refused, 2 unusable candidate"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import release_sign  # noqa: E402

GATES = ["version", "changelog", "issues", "regression", "manifest", "migrations", "rollback", "tag", "log", "data_class", "authorization"]
RELEASE_RE = re.compile(r"V[0-9]+\.[0-9]+-R[0-9]{2,}")
LOG_RE = re.compile(r"Balnexa_Daily_Log_[0-9]{4}-[0-9]{2} [0-9]{4}-[0-9]{2}-[0-9]{2}")
SERVERS = {"pg16-c": "PostgreSQL 16 C", "pg17-c": "PostgreSQL 17 C", "pg17-icu": "PostgreSQL 17 ICU"}


def git(root, *args):
    r = subprocess.run(["git", "-C", root, *args], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None


def changelog_section(root, release):
    path = os.path.join(root, "CHANGELOG.md")
    if not os.path.exists(path):
        return None
    m = re.search(rf"^## {re.escape(release)}\b.*?$(.*?)(?=^## |\Z)", open(path, encoding="utf-8").read(), re.M | re.S)
    return m.group(1).strip() if m else None


def regression_record(root, rid):
    """(commit, label, failures) of one EVIDENCE/regression record, or None when it is missing or unreadable."""
    path = os.path.join(root, "EVIDENCE", "regression", rid, "INDEX.md")
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9a-f]{7}(_[A-Za-z0-9-]+)?", rid or "") or not os.path.exists(path):
        return None
    t = open(path, encoding="utf-8").read()
    c, tot = re.search(r"^- Commit: `([0-9a-f]{40})`", t, re.M), re.search(r"\*\*Totals:\*\* ([0-9]+) pass, ([0-9]+) fail", t)
    lab = re.search(r"^- Label: `([^`]+)`", t, re.M)
    if not c or not tot:
        return None
    return c.group(1), (lab.group(1) if lab else ""), int(tot.group(2))


def check(root, cand, public=None):
    gates, rel, commit = {}, cand.get("release"), cand.get("commit")
    target = cand.get("target")

    def ok(name, cond, why):
        gates[name] = "ok" if cond else why

    ok("version", isinstance(rel, str) and RELEASE_RE.fullmatch(rel) is not None, "the release string is not V<major>.<minor>-R<nn>")
    sec = changelog_section(root, rel) if isinstance(rel, str) else None
    ok("changelog", bool(sec), f"CHANGELOG.md has no non-empty section '## {rel}'")
    iss = cand.get("issues")
    cited = isinstance(iss, list) and iss and all(isinstance(n, int) and n > 0 for n in iss) and sec is not None \
        and all(re.search(rf"#{n}\b", sec) for n in iss)
    ok("issues", cited, "no issue numbers, or an issue is not cited as #n in the CHANGELOG section")
    recs = [regression_record(root, r) for r in (cand.get("regression") or [])]
    labels = {lab: f for (c, lab, f) in (x for x in recs if x) if c == commit}
    covered = all(any(lab.startswith(k) and labels[lab] == 0 for lab in labels) for k in SERVERS)
    ok("regression", bool(recs) and all(recs) and covered,
       "regression records of this commit with no failure are needed for " + ", ".join(SERVERS.values()))
    man = os.path.join(root, "release", "manifest.json")
    files = release_sign.check_files(man, os.path.join(root, "db", "migrations")) if os.path.exists(man) else ["NO_MANIFEST"]
    ok("manifest", not files, "release/manifest.json does not match the migration files: " + ", ".join(files[:5]))
    rb = cand.get("rollback") or {}
    prev = rb.get("previous_release")
    prev_man = git(root, "show", f"{prev}:release/manifest.json") if isinstance(prev, str) and RELEASE_RE.fullmatch(prev) else None
    changed = []
    if prev_man:
        for x in json.loads(prev_man)["migrations"]:
            p = os.path.join(root, "db", "migrations", x["file"])
            if not os.path.exists(p) or hashlib.sha256(open(p, "rb").read()).hexdigest() != x["sha256"]:
                changed.append(x["file"])
    ok("migrations", prev_man is not None and not changed,
       "a migration of the previous release was edited or removed: " + ", ".join(changed[:5]) if prev_man else
       "the previous release's manifest cannot be read from its tag")
    proc = rb.get("procedure")
    ok("rollback", prev_man is not None and isinstance(proc, str) and not proc.startswith(("/", "..")) and os.path.exists(os.path.join(root, proc.split("#")[0])),
       "the rollback reference needs the previous release (tagged) and a procedure file in the repository")
    tag = git(root, "rev-list", "-n", "1", f"refs/tags/{rel}") if isinstance(rel, str) and RELEASE_RE.fullmatch(rel) else None
    ok("tag", tag is not None and tag == commit, f"no tag {rel} on commit {commit}")
    log = cand.get("log")
    # The full match admits only the document name and an entry date, so a link or a document id cannot pass.
    ok("log", isinstance(log, str) and LOG_RE.fullmatch(log) is not None,
       "a daily-log entry reference 'Balnexa_Daily_Log_YYYY-MM YYYY-MM-DD' is needed (never a link or a document id)")
    dc = cand.get("data_class")
    ok("data_class", (target == "production" and dc == "real") or (target == "test" and dc in ("synthetic", "owner_test")),
       "a production release is for a real instance, a test release for a synthetic or owner_test one (no mixed resources)")
    if target == "production":
        auth = cand.get("owner_authorization") or {}
        signed = release_sign.verify(public or os.path.join(root, "release", "release-signing.pub"), man)[1] if os.path.exists(man) else "NO_MANIFEST"
        ok("authorization", bool(re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", str(auth.get("date", "")))) and bool(auth.get("reference"))
           and signed == "VALID", f"production needs the Owner's authorization (date and reference) and a valid release signature ({signed})")
    elif target == "test":
        gates["authorization"] = "ok"
    else:
        gates["authorization"] = "the target is neither test nor production"
    refusals = [f"GATE_MISSING:{g}" for g in GATES if gates.get(g) != "ok"]
    return {"release": rel, "commit": commit, "target": target, "verdict": "PASS" if not refusals else "REFUSED",
            "refusals": refusals, "gates": {g: gates[g] for g in GATES}}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--candidate", required=True)
    ap.add_argument("--root", default=os.path.abspath(os.path.join(HERE, "..", "..")))
    ap.add_argument("--public", default=None, help="Ed25519 public key (default <root>/release/release-signing.pub)")
    a = ap.parse_args()
    try:
        cand = json.load(open(a.candidate))
        if not isinstance(cand, dict):
            raise ValueError("not an object")
    except (OSError, ValueError) as e:
        print(json.dumps({"verdict": "UNUSABLE", "error": str(e)[:200]}))
        return 2
    r = check(a.root, cand, a.public)
    print(json.dumps(r, indent=1))
    return 0 if r["verdict"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
