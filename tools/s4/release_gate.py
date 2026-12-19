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
  requirements         the BR identifiers the release implements (e.g. "BR-OPS-2"); each is defined in the Business
                       Requirements (a row "| BR-… |") and cited in the CHANGELOG section. A requirements-driven release cites
                       requirements instead of issues (PR86-F09); at least one of the two lists is given
  regression           EVIDENCE/regression record ids of this commit; together they cover PostgreSQL 16 C, 17 C and 17 ICU
  rollback             {"previous_release": "V…", "procedure": "<repository path of the rollback procedure>"}
  log                  the daily-log entry that records the release: "Balnexa_Daily_Log_YYYY-MM YYYY-MM-DD" (never a link)
  owner_authorization  production only: {"file": "<path of the Owner's signed PRODUCTION_DEPLOY authorization>"} (made with
                       tools/s4/release_sign.py authorize; kept outside the repository)

Gates, in order: version, changelog, traceability, regression, manifest, source, migrations, rollback, tag, log, data_class,
authorization. A missing or failing gate is reported as GATE_MISSING:<gate> with the reason; the verdict is PASS only when no
gate is missing. Each gate also states the class of its evidence (VERIFIED: checked cryptographically or byte by byte;
RECOUNTED: the builder's runtime evidence, recounted from its raw outputs; REFERENCE: documentary, a reference the gate can
only check for form and citation).

What a PASS proves, and what it does not. The gate checks the repository at the release tag, offline except one read: for a
production candidate it reads the release tag from the Owner's repository (git ls-remote, release_sign.owner_release_key):
  - cryptographically: the migration files and the executable source (tools/s4/release_sign.py SOURCE) equal the manifest,
    and the manifest is the one committed at the candidate commit (PR86-F05: the tree checked is the release); the migrations
    of the previous release (read from its tag) are unchanged; the tag names the commit; production: the manifest is signed
    and the Owner's authorization verifies with the Owner's public key as committed at the release tag, a tag the Owner's repository must
    name on the same commit (release_sign.owner_release_key; PR86-C01: no command-line key) and names this release, commit and manifest, within
    its dates (the upgrade tool also checks the instance and the pre-upgrade backup);
  - by recount: each regression record is recounted from its raw suite outputs (the INDEX totals must equal the recount, with
    no failure), each record holds every suite of the tagged tree for its server (G0, BR acceptance, every core suite,
    black-box, PWA), each names the candidate commit and the SHA-256 of the candidate's manifest, and each states that
    the tested tree was clean (PR86-C04);
  - as references only: the issue numbers and BR identifiers are cited in the CHANGELOG section (a BR identifier must be
    defined in the Business Requirements) and the daily-log entry is named; the gate contacts no tracker and no Drive, so it
    cannot prove that the issue or the entry exist.
The regression records are the builder's runtime evidence (AUTHOR_RUNTIME_EVIDENCE); a PASS does not make them independent.
Independent verification is the reviewer's re-run, recorded separately.

Usage: release_gate.py --candidate FILE [--root DIR]     exit 0 PASS, 1 refused, 2 unusable candidate"""
import argparse
import datetime as dt
import glob
import hashlib
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import release_sign  # noqa: E402
import record_regression  # noqa: E402

GATES = ["version", "changelog", "traceability", "regression", "manifest", "source", "migrations", "rollback", "tag", "log", "data_class",
         "authorization"]
EVIDENCE = {"version": "VERIFIED", "changelog": "REFERENCE", "traceability": "REFERENCE", "regression": "RECOUNTED",
            "manifest": "VERIFIED", "source": "VERIFIED", "migrations": "VERIFIED", "rollback": "REFERENCE", "tag": "VERIFIED",
            "log": "REFERENCE", "data_class": "REFERENCE", "authorization": "VERIFIED"}
BR_DOC = os.path.join("docs", "requirements", "Balnexa_Business_Requirements_V2.0_DRAFT.md")
BR_ID = re.compile(r"BR-[A-Z]+-[0-9]+[a-z]?")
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


def required_suites(root, label):
    """the raw outputs a full record of one server holds for the tree at root"""
    pg = "pg16" if label.startswith("pg16") else "pg17" if label.startswith("pg17") else None
    if pg is None:
        return None
    cores = sorted(os.path.basename(p)[:-3] for p in glob.glob(os.path.join(root, "tests", "py", "run_s4_core*.py")))
    return {f"{pg}.run_g0", f"{pg}.run_br_acceptance", "blackbox", f"pwa_{pg}"} | {f"{pg}.{c}" for c in cores}


def regression_record(root, rid):
    """(commit, label, failures, problems, manifest sha256) of one EVIDENCE/regression record, or None when it is missing or unreadable.
    failures counts the INDEX totals and the recount of the raw outputs; problems lists a recount that differs from the
    INDEX totals, the suites the record lacks, and a record whose tested tree is not stated clean (PR86-C04)."""
    d = os.path.join(root, "EVIDENCE", "regression", rid or "")
    path = os.path.join(d, "INDEX.md")
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9a-f]{7}(_[A-Za-z0-9-]+)?", rid or "") or not os.path.exists(path):
        return None
    t = open(path, encoding="utf-8").read()
    c = re.search(r"^- Commit: `([0-9a-f]{40})`", t, re.M)
    mf = re.search(r"^- Manifest: `([0-9a-f]{64})`", t, re.M)
    tot = re.search(r"\*\*Totals:\*\* ([0-9]+) pass, ([0-9]+) fail, ([0-9]+) skip", t)
    lab = re.search(r"^- Label: `([^`]+)`", t, re.M)
    clean = re.search(r"^- Tree: clean\b", t, re.M)
    if not c or not tot:
        return None
    label = lab.group(1) if lab else ""
    counted, have = [0, 0, 0], set()
    for p in sorted(glob.glob(os.path.join(d, "*.txt"))):
        have.add(os.path.basename(p)[:-4])
        pa, fa, sk, _ = record_regression.suite_counts(open(p, errors="replace").read())
        counted = [counted[0] + pa, counted[1] + fa, counted[2] + sk]
    problems = [] if clean else [f"{rid}: the tested tree is not recorded clean (PR86-C04)"]
    index = [int(tot.group(1)), int(tot.group(2)), int(tot.group(3))]
    if counted != index:
        problems.append(f"{rid}: the raw outputs count {counted[0]} pass, {counted[1]} fail, {counted[2]} skip, the INDEX "
                        f"{index[0]}, {index[1]}, {index[2]}")
    need = required_suites(root, label)
    missing = sorted(need - have) if need is not None else ["(label names no server)"]
    if missing:
        problems.append(f"{rid}: no output of " + ", ".join(missing[:5]))
    return c.group(1), label, index[1] + counted[1], problems, mf.group(1) if mf else None


def check(root, cand, repository=release_sign.RELEASE_REPOSITORY):
    """repository: the Owner's repository whose tag a production release needs (PR86-C01); a parameter for in-process tests
    only, no command-line option reaches it"""
    gates, rel, commit = {}, cand.get("release"), cand.get("commit")
    target = cand.get("target")

    def ok(name, cond, why):
        gates[name] = "ok" if cond else why

    ok("version", isinstance(rel, str) and RELEASE_RE.fullmatch(rel) is not None, "the release string is not V<major>.<minor>-R<nn>")
    sec = changelog_section(root, rel) if isinstance(rel, str) else None
    ok("changelog", bool(sec), f"CHANGELOG.md has no non-empty section '## {rel}'")
    iss, brs = cand.get("issues") or [], cand.get("requirements") or []
    defined = set()
    if os.path.exists(os.path.join(root, BR_DOC)):
        defined = set(re.findall(r"^\| (BR-[A-Z]+-[0-9]+[a-z]?) \|", open(os.path.join(root, BR_DOC), encoding="utf-8").read(), re.M))
    good_iss = isinstance(iss, list) and all(isinstance(n, int) and not isinstance(n, bool) and n > 0 for n in iss)
    good_brs = isinstance(brs, list) and all(isinstance(b, str) and BR_ID.fullmatch(b) and b in defined for b in brs)
    cited = sec is not None and good_iss and good_brs and bool(iss or brs) \
        and all(re.search(rf"#{n}\b", sec) for n in iss) and all(re.search(rf"(?<![A-Za-z0-9-]){re.escape(b)}(?![0-9A-Za-z])", sec) for b in brs)
    ok("traceability", cited, "no issue numbers or BR identifiers, an issue not cited as #n in the CHANGELOG section, or a BR "
       "identifier that the Business Requirements do not define or the CHANGELOG section does not cite")
    man = os.path.join(root, "release", "manifest.json")
    at_commit = subprocess.run(["git", "-C", root, "show", f"{commit}:release/manifest.json"], capture_output=True) \
        if isinstance(commit, str) and re.fullmatch(r"[0-9a-f]{40}", commit) else None
    cand_man = hashlib.sha256(at_commit.stdout).hexdigest() if at_commit is not None and at_commit.returncode == 0 else None
    recs = [regression_record(root, r) for r in (cand.get("regression") or [])]
    other_man = [f"{lab}: manifest {m[:12] if m else 'not named'}" for (c, lab, f, pr, m) in (x for x in recs if x) if m != cand_man]
    labels = {lab: f for (c, lab, f, pr, m) in (x for x in recs if x) if c == commit and not pr and m == cand_man}
    covered = all(any(lab.startswith(k) and labels[lab] == 0 for lab in labels) for k in SERVERS)
    problems = [p for x in recs if x for p in x[3]] + [f"a record of another release ({x})" for x in other_man]
    ok("regression", bool(recs) and all(recs) and covered and not problems,
       "complete regression records of this commit and its manifest with no failure are needed for " + ", ".join(SERVERS.values())
       + ("; " + "; ".join(problems[:3]) if problems else ""))
    files = release_sign.check_files(man, os.path.join(root, "db", "migrations")) if os.path.exists(man) else ["NO_MANIFEST"]
    ok("manifest", not files, "release/manifest.json does not match the migration files: " + ", ".join(files[:5]))
    here = hashlib.sha256(open(man, "rb").read()).hexdigest() if os.path.exists(man) else None
    src = release_sign.check_source(man, root) if here else ["NO_MANIFEST"]
    ok("source", here is not None and here == cand_man and not src,
       "the executable source and the manifest must be the candidate commit's: "
       + ("the manifest differs from the one committed at the commit" if here != cand_man else ", ".join(src[:5])))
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
        # PR86-C01: the trust anchor is the Owner's key as committed at the release tag, which the Owner's repository must also
        # name on this commit (fails closed when absent, another commit or unreadable), never a key the caller names
        pub, key_why = release_sign.owner_release_key(root, rel, commit, repository) if isinstance(rel, str) and RELEASE_RE.fullmatch(rel) else (None, "RELEASE_TAG_MISSING")
        signed = (release_sign.verify(pub, man)[1] if os.path.exists(man) else "NO_MANIFEST") if pub else key_why.split(":")[0]
        f = auth.get("file") if isinstance(auth, dict) else None
        st, why = (release_sign.verify_authorization(f, pub) if pub else (None, key_why.split(":")[0])) if isinstance(f, str) and f else (None, "NO_AUTHORIZATION_FILE")
        bad = release_sign.authorization_problems(st, rel, commit, man, dt.date.today()) if st and os.path.exists(man) else []
        ok("authorization", signed == "VALID" and st is not None and not bad,
           f"production needs a valid release signature of the Owner's key committed at the tag, the tag also on the Owner's repository ({signed}) and the Owner's signed "
           "authorization of this release (" + (why if st is None else ("names another " + ", ".join(bad)) if bad else "VALID") + ")")
    elif target == "test":
        gates["authorization"] = "ok"
    else:
        gates["authorization"] = "the target is neither test nor production"
    refusals = [f"GATE_MISSING:{g}" for g in GATES if gates.get(g) != "ok"]
    return {"release": rel, "commit": commit, "target": target, "verdict": "PASS" if not refusals else "REFUSED",
            "refusals": refusals, "gates": {g: gates[g] for g in GATES}, "evidence": EVIDENCE,
            "note": "RECOUNTED records are the builder's runtime evidence (AUTHOR_RUNTIME_EVIDENCE), not independent verification"}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--candidate", required=True)
    ap.add_argument("--root", default=os.path.abspath(os.path.join(HERE, "..", "..")))
    a = ap.parse_args()
    try:
        cand = json.load(open(a.candidate))
        if not isinstance(cand, dict):
            raise ValueError("not an object")
    except (OSError, ValueError) as e:
        print(json.dumps({"verdict": "UNUSABLE", "error": str(e)[:200]}))
        return 2
    r = check(a.root, cand)
    print(json.dumps(r, indent=1))
    return 0 if r["verdict"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
