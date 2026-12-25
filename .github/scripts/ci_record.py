#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""The regression records of a release, made from a full CI run instead of a local one (Owner rule 2026-12-25: all tests run
on GitHub). It runs no test: it takes the outputs that the three db-tests jobs of one finished, successful run kept, and
writes one record per server with tools/s4/record_regression.py. tools/s4/release_gate.py then recounts them as before.

Refused: a run that is not the full suite of ci.yml, did not succeed, or tested another commit than it names. The records of
a pull request run are only a trial (TRIAL=true): such a run tests the merge with the base, not a commit that can be released.

Usage: ci_record.py --repo OWNER/NAME --run ID --from DIR     DIR: the run's artifacts, one folder per artifact"""
import argparse, datetime as dt, json, os, shutil, subprocess, sys, tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "tools", "s4"))
LABELS = {"pg16-c": "pg16", "pg17-c": "pg17", "pg17-icu-en-US": "pg17"}       # artifact evidence-<label>: server


def layout(src, server, out):
    """the folder record_regression.py reads, from one job's ci-evidence"""
    os.makedirs(os.path.join(out, "ev", server))
    for name in sorted(os.listdir(src)):
        p = os.path.join(src, name)
        if os.path.isdir(p):
            shutil.copytree(p, os.path.join(out, "ev", server, name))
        elif name.endswith(".txt"):
            stem = name[:-4]
            to = {"br": f"{server}.run_br_acceptance", "pwa": f"pwa_{server}", "blackbox": "blackbox", "sim": "sim"}.get(stem, f"{server}.{stem}")
            shutil.copyfile(p, os.path.join(out, to + ".txt"))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--repo", required=True)
    ap.add_argument("--run", required=True, type=int)
    ap.add_argument("--from", dest="src", required=True)
    a = ap.parse_args()
    run = json.loads(subprocess.check_output(["gh", "api", f"repos/{a.repo}/actions/runs/{a.run}"]))
    if run["path"].split("@")[0] != ".github/workflows/ci.yml" or run["conclusion"] != "success":
        sys.exit(f"run {a.run} is not a successful run of ci.yml ({run['path']}, {run['conclusion']})")
    missing = [x for x in LABELS if not os.path.isfile(os.path.join(a.src, "evidence-" + x, "br", "summary.json"))]
    if missing:
        sys.exit(f"run {a.run} is no full run with kept outputs: nothing from " + ", ".join(missing))
    tested = {json.load(open(os.path.join(a.src, "evidence-" + x, "br", "summary.json")))["environment"]["commit"] for x in LABELS}
    trial = run["event"] == "pull_request"
    if len(tested) != 1 or (not trial and tested != {run["head_sha"]}):
        sys.exit(f"the run names {run['head_sha']}, its suites tested {sorted(tested)}")
    sha = tested.pop()
    if subprocess.run(["git", "-C", ROOT, "cat-file", "-e", sha + "^{commit}"], stderr=subprocess.DEVNULL).returncode:
        subprocess.check_call(["git", "-C", ROOT, "fetch", "-q", "--depth=1", "origin", sha])
    end = dt.datetime.fromisoformat(run["updated_at"].replace("Z", "+00:00"))
    bad, ids = [], []
    import release_gate
    for label, server in LABELS.items():
        d = tempfile.mkdtemp(prefix="bnx_record_")
        layout(os.path.join(a.src, "evidence-" + label), server, d)
        open(os.path.join(d, "done"), "w").close()
        os.utime(os.path.join(d, "done"), (end.timestamp(), end.timestamp()))
        rc = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "s4", "record_regression.py"), "--from", d, "--sha", sha,
                             "--branch", run["head_branch"], "--label", label, "--runner", f"GitHub Actions, {run['html_url']}",
                             "--note", "the PWA cases that the BR acceptance run drives are counted there, not again in the PWA output"]).returncode
        rid = f"{end:%Y-%m-%d}_{sha[:7]}_{label}"
        rec = release_gate.regression_record(ROOT, rid)               # exactly what the release gate will ask
        if rc or rec is None or rec[0] != sha or rec[1] != label or rec[2] or rec[3]:
            bad.append(f"{rid}: exit {rc}, " + ("unreadable" if rec is None else f"{rec[2]} failures, {rec[3]}"))
        ids.append(rid)
    text = (f"## Regression records of `{sha}`\n\n" + ("**Trial only**: a pull request run tests the merge with the base, so nothing is kept.\n\n" if trial else "")
            + "\n".join(f"- `{x}`" for x in ids) + "\n" + "".join(f"\n**Not usable:** {b}\n" for b in bad))
    print(text)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(text)
    if os.environ.get("GITHUB_OUTPUT"):
        open(os.environ["GITHUB_OUTPUT"], "a").write(f"trial={'true' if trial else 'false'}\nsha={sha}\n")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
