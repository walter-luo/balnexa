#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Keep the record of one full regression run in the repository (Owner instruction 2026-11-12 16:08: "自我测试不要减少，
测试记录要保留，保留在GitHub" — do not reduce self-testing; keep the test records, in GitHub, so that tests are not repeated
after go-live).

Since 2026-12-25 the run is a full CI run, and .github/scripts/ci_record.py calls this tool (Owner rule: all tests run on GitHub).

Input: the output directory of one regression run (<suite>.txt per server and suite, blackbox.txt,
pwa_<server>.txt, sim.txt, ev/<server>/<suite>/*_results.json). Output: EVIDENCE/regression/<date>_<short sha>/ with the raw
outputs, the per-suite result JSON files and INDEX.md (commit, the SHA-256 of the release manifest at that commit, branch,
time, whether the tested tree was clean (from each server's BR run: commit and git status; PR86-C04), per-suite
pass/fail/skip, totals). The BR summaries are kept under results/<server>/br/.

Only text outputs and result JSON are kept (database dumps and other large artefacts are not); files over 2 MiB are skipped
and listed. The repository SIN scan (guard C6) must stay clean before the record is committed.

Usage: record_regression.py --from DIR --sha FULLSHA --branch NAME [--label TEXT] [--runner TEXT] [--note TEXT]"""
import argparse, datetime as dt, glob, hashlib, json, os, re, shutil, subprocess, sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
MAX = 2 * 1024 * 1024


def suite_counts(t):
    """(pass, fail, skip, is_br) of one raw suite output; an output the counter cannot read counts as one failure
    (tools/s4/release_gate.py recounts a record's outputs with this function)"""
    m = re.search(r"== (pg1[67]): (\d+) PASS, (\d+) FAIL, (\d+) SKIP", t)
    mb = re.search(r"== (pg1[67]): leaves PASS (\d+), FAIL (\d+), NOT_TESTED (\d+) of \d+", t)   # BR acceptance runner
    if m:
        return int(m.group(2)), int(m.group(3)), int(m.group(4)), False
    if mb:
        return int(mb.group(2)), int(mb.group(3)), int(mb.group(4)), True
    mp, mf = re.findall(r"^# pass (\d+)$", t, re.M), re.findall(r"^# fail (\d+)$", t, re.M)
    if mp:
        return int(mp[-1]), int(mf[-1]) if mf else 0, 0, False
    if '"result": "PASS"' in t:
        return 1, 0, 0, False
    return 0, 1, 0, False


def manifest_sha(sha):
    """SHA-256 of release/manifest.json at the tested commit: the release gate requires it to be the candidate's (PR86-F05)"""
    r = subprocess.run(["git", "-C", ROOT, "show", f"{sha}:release/manifest.json"], capture_output=True)
    if r.returncode:
        sys.exit(f"cannot read release/manifest.json at {sha}")
    return hashlib.sha256(r.stdout).hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--from", dest="src", required=True)
    ap.add_argument("--sha", required=True)
    ap.add_argument("--branch", required=True)
    ap.add_argument("--note", default="")
    ap.add_argument("--label", default="", help="optional suffix for a second record of the same commit, e.g. icu-en-US")
    ap.add_argument("--runner", default="local PostgreSQL 16 and 17, Node black-box and Playwright PWA suites, dispatcher simulation "
                    "(scratchpad `regrun.sh`)", help="where the run took place")
    a = ap.parse_args()
    if not re.fullmatch(r"[0-9a-f]{40}", a.sha):
        sys.exit("--sha must be a full commit id")
    if not os.path.exists(os.path.join(a.src, "done")):
        sys.exit("the run is not complete (no 'done' marker)")
    when = dt.datetime.fromtimestamp(os.path.getmtime(os.path.join(a.src, "done")), dt.timezone.utc)
    if a.label and not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]{0,30}", a.label):
        sys.exit("--label must be letters, digits and hyphens")
    out = os.path.join(ROOT, "EVIDENCE", "regression", f"{when:%Y-%m-%d}_{a.sha[:7]}" + (f"_{a.label}" if a.label else ""))
    os.makedirs(out, exist_ok=True)
    rows, skipped, tot, br_rows = [], [], {"pass": 0, "fail": 0, "skip": 0}, []
    for p in sorted(glob.glob(os.path.join(a.src, "*.txt"))):
        name = os.path.basename(p)
        if os.path.getsize(p) > MAX:
            skipped.append(name); continue
        shutil.copyfile(p, os.path.join(out, name))
        t = open(p, errors="replace").read()
        pa, fa, sk, br = suite_counts(t)
        if br:
            br_rows.append(name[:-4])
        for k, v in (("pass", pa), ("fail", fa), ("skip", sk)):
            tot[k] += v
        rows.append((name[:-4], pa, fa, sk))
    # PR86-C04: the tested inputs. Each server's BR run states the commit and the git status of the tree it ran in; a record
    # is made only of a run of --sha, and says whether the tree was clean (the release gate accepts clean records only)
    trees = []
    for p in sorted(glob.glob(os.path.join(a.src, "ev", "*", "br", "summary.json"))):
        env = json.load(open(p)).get("environment") or {}
        srv = os.path.basename(os.path.dirname(os.path.dirname(p)))
        if env.get("commit") != a.sha:
            sys.exit(f"{os.path.relpath(p, a.src)}: the run tested commit {env.get('commit')}, not {a.sha}")
        trees.append((srv, env.get("dirty"), env.get("dirty_files") or []))
        os.makedirs(os.path.join(out, "results", srv, "br"), exist_ok=True)
        shutil.copyfile(p, os.path.join(out, "results", srv, "br", "summary.json"))
    if not trees:
        sys.exit("no BR summary (ev/<server>/br/summary.json): the tested commit and tree cannot be stated")
    if all(d is False for _, d, _ in trees):
        tree = "- Tree: clean (`git status --porcelain` empty in the run of " + ", ".join(s for s, _, _ in trees) + ")"
    else:
        tree = "- Tree: DIRTY (" + "; ".join(f"{s}: " + (", ".join(f[:3]) or str(d)) for s, d, f in trees if d is not False) + ")"
    for p in sorted(glob.glob(os.path.join(a.src, "ev", "*", "*", "*results*.json"))):
        if os.path.getsize(p) > MAX:
            skipped.append(os.path.relpath(p, a.src)); continue
        rel = os.path.relpath(p, os.path.join(a.src, "ev"))
        os.makedirs(os.path.join(out, "results", os.path.dirname(rel)), exist_ok=True)
        shutil.copyfile(p, os.path.join(out, "results", rel))
    lines = [f"# Regression record {when:%Y-%m-%d %H:%M} UTC — commit `{a.sha}`", "",
             f"- Branch: `{a.branch}`", f"- Commit: `{a.sha}`", f"- Manifest: `{manifest_sha(a.sha)}`", f"- Finished: {when.isoformat()}", tree, f"- Label: `{a.label}`" if a.label else "",
             f"- Runner: author (`AUTHOR_RUNTIME_EVIDENCE`); {a.runner}", f"- Note: {a.note}" if a.note else "", "",
             f"**Totals:** {tot['pass']} pass, {tot['fail']} fail, {tot['skip']} skip", "",
             "| Suite | Pass | Fail | Skip |", "|---|---|---|---|"]
    lines += [f"| {n} | {p} | {f} | {s} |" for n, p, f, s in rows]
    if br_rows:
        lines += ["", "BR acceptance (" + ", ".join(br_rows) + ") counts leaves: Skip is NOT_TESTED (provider cases and later work packages)."]
    if skipped:
        lines += ["", "Not kept (over 2 MiB): " + ", ".join(skipped)]
    lines += ["", "Raw outputs are the `*.txt` files beside this index; per-suite result JSON files are under `results/`."]
    open(os.path.join(out, "INDEX.md"), "w").write("\n".join(x for x in lines if x is not None) + "\n")
    idx = os.path.join(ROOT, "EVIDENCE", "regression", "README.md")
    entry = f"| {when:%Y-%m-%d %H:%M} | `{a.sha[:7]}` | `{a.branch}`" + (f" ({a.label})" if a.label else "") + " |" + f" {tot['pass']} | {tot['fail']} | {tot['skip']} | [{os.path.basename(out)}]({os.path.basename(out)}/INDEX.md) |"
    head = ["# Regression records", "", "One row per full regression run kept in the repository (Owner instruction 2026-11-12).", "",
            "| Finished (UTC) | Commit | Branch | Pass | Fail | Skip | Record |", "|---|---|---|---|---|---|---|"]
    body = [l for l in (open(idx).read().splitlines()[len(head):] if os.path.exists(idx) else []) if l.strip() and f"[{os.path.basename(out)}]" not in l]   # one row per record folder
    open(idx, "w").write("\n".join(head + sorted(body + [entry])) + "\n")
    print(f"recorded {os.path.relpath(out, ROOT)}: {tot['pass']} pass, {tot['fail']} fail, {tot['skip']} skip")
    return 1 if tot["fail"] else 0


if __name__ == "__main__":
    sys.exit(main())
