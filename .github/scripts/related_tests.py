#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""The quick tests of one change (Owner rule 2026-12-25): the tests related to what changed, in a few minutes, on one
database server. They never replace the full suite: the full run before a merge is the job db-tests of ci.yml.

A test is related when
  1. its own text changed (a new or edited case, or a case that uses a helper that changed in the same file), or
  2. it names something that changed: a database function or table of a changed migration, a changed program, fixture or skill.
A change of the app or of the Worker also runs a few basic app cases, and a new migration the inventory suite. The closest
tests come first (a name used by few tests counts more). What does not fit in the time budget is listed as left for the full
run; it is never reported as passed.

Usage:  related_tests.py --base REV [--head REV] --list    the selection for what changed from base to head (default: the
                                                           working tree), nothing is run
        related_tests.py --base REV --run [--budget 480]   run it; exit 1 if a test failed
        related_tests.py --tests "NAMES" --server pg16|pg17 [--list]    run the tests somebody names, without a time budget
        related_tests.py --self-test
NAMES, separated by spaces or commas:
  AT-BR-S42  AT-BR-S42:isolation     a BR acceptance leaf, or one variant of it
  AT-CAT-01  run_s4_core14  run_g0   one test of a database suite, or a whole suite
  AT-UI-04                           an app case, by the start of its title
  blackbox  sim                      the API and Worker unit tests; the dispatch simulation
  fx-live-check  fx-live-transition  fx-live-perf    the real Bank of Canada download, into a synthetic ledger
  reset-race                         concurrent writes during the clean-start reset
  tests/repro/my_case.py             a test file of the commit itself, for a reproduction of one's own: a .py file is started
                                     with --server pg16|pg17, a .mjs file with node --test; exit code 0 means passed
The tests run on the checked-out tree (or on BNX_TREE). Servers as in tests/py/harness.py: for --run, database suites on pg17,
app and API cases on pg16 (--db-server, --app-server), side by side."""
import argparse, ast, glob, importlib, json, os, re, signal, subprocess, sys, tempfile, threading, time

ROOT = os.path.abspath(os.environ.get("BNX_TREE") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
PY = os.path.join(ROOT, "tests", "py")
CASE_LIMIT = 180                       # seconds for one unit; longer ones belong to the full run
SLOW = {("br", "AT-BR-S38", "mutation"), ("br", "AT-BR-S39", "mutation"), ("br", "AT-BR-FIELD", "pwa"), ("br", "AT-BR-UI", "pwa_paths"),
        ("app", "AT-UI-03"), ("app", "AT-BR-FIELD"), ("app", "AT-BR-UI")}       # 3 to 11 minutes each: only in the full run
EXTRA = {"blackbox": ["node", "--test", "tests/blackbox/api.test.mjs", "tests/blackbox/unit.test.mjs"],
         "sim": ["node", "tests/sim/dispatch_sim.mjs"],
         "fx-live-check": ["{py}", "tools/fx_feed_live/check.py", "--server", "{server}"],
         "fx-live-transition": ["{py}", "tools/fx_feed_live/transition.py", "--server", "{server}"],
         "fx-live-perf": ["{py}", "tools/fx_feed_live/perf.py", "--server", "{server}"],
         "reset-race": ["{py}", "tests/py/golive_reset_race.py", "--server", "{server}", "--out", "{ev}"]}      # only by name
RACE_LOST = r'"committed_write_lost_outside_final_archive": true|"error":'       # that script reports, it does not judge
BASIC_APP = ("AT-UI-00", "AT-NOAI-03", "AT-MENU-01/02", "AT-UI-03b", "AT-UI-04", "AT-UI-06")
IGNORED = ("docs/", "EVIDENCE/", "governance/", "out/", "release/", ".github/ISSUE_TEMPLATE/", "tests/br/", "tests/sql/")
COMMON = {"index", "main", "app", "package", "package-lock", "requirements", "Dockerfile", "README", "SKILL", "MANIFEST", "__init__",
          "harness", "fixture", "run_br_acceptance"}


def git(*a, check=True):
    r = subprocess.run(["git", "-C", ROOT, *a], capture_output=True, encoding="utf-8", errors="replace")
    if check and r.returncode:
        raise SystemExit(f"git {' '.join(a)}: {r.stderr.strip()}")
    return r.stdout if r.returncode == 0 else None


def before(base, path):
    return git("show", f"{base}:{path}", check=False) or ""


def now(path):
    p = os.path.join(ROOT, path)
    return open(p, encoding="utf-8", errors="replace").read() if os.path.isfile(p) else ""


# ---- the units: {key: text}; key = ("suite", file) | ("br", leaf, variant) | ("app", file, title)

def br_cases(src):
    """({(leaf, variant): text}, {helper name: text}) of one br_cases module"""
    cases, helpers = {}, {}
    if not src:
        return cases, helpers
    for node in ast.parse(src).body:
        text = ast.get_source_segment(src, node) or ""
        keys = []
        for d in getattr(node, "decorator_list", []):
            text = (ast.get_source_segment(src, d) or "") + "\n" + text
            if isinstance(d, ast.Call) and getattr(d.func, "attr", getattr(d.func, "id", "")) == "case":
                v = [a.value for a in d.args[:2] if isinstance(a, ast.Constant)]
                if len(v) == 2:
                    keys.append(tuple(v))
        for k in keys:
            cases[k] = text
        if not keys:
            names = [node.name] if hasattr(node, "name") else [t.id for t in getattr(node, "targets", []) if isinstance(t, ast.Name)]
            for n in names:
                helpers[n] = text
    return cases, helpers


def app_cases(src):
    """{title: text} of one node test file"""
    out = {}
    for part in re.split(r"(?m)^(?=test\()", src)[1:]:
        m = re.match(r"test\((['\"`])((?:\\.|(?!\1).)*)\1", part)
        if m:
            out[re.sub(r"\\(.)", r"\1", m.group(2))] = part
    return out


def units():
    out = {}
    for p in sorted(glob.glob(os.path.join(PY, "run_g0.py")) + glob.glob(os.path.join(PY, "run_s4_core*.py"))):
        out[("suite", os.path.relpath(p, ROOT))] = open(p, encoding="utf-8").read()
    for p in sorted(glob.glob(os.path.join(PY, "br_cases*.py"))):
        for (leaf, variant), text in br_cases(open(p, encoding="utf-8").read())[0].items():
            out[("br", leaf, variant)] = text
    for p in sorted(glob.glob(os.path.join(ROOT, "tests", "pwa", "*.test.mjs"))):
        for title, text in app_cases(open(p, encoding="utf-8").read()).items():
            out[("app", os.path.basename(p), title)] = text
    return out


def changed_cases(path, old, new):
    """the units of a test file whose own text changed"""
    name = os.path.basename(path)
    if path.startswith("tests/py/run_"):
        return {("suite", path)} if new else set()
    if name.startswith("br_cases"):
        (c0, h0), (c1, h1) = br_cases(old), br_cases(new)
        edited = {n for n, t in h1.items() if h0.get(n) != t}
        return {("br", *k) for k, t in c1.items() if c0.get(k) != t or any(re.search(rf"\b{re.escape(n)}\b", t) for n in edited)}
    if name.endswith(".test.mjs") and path.startswith("tests/pwa/"):
        c0 = app_cases(old)
        return {("app", name, k) for k, t in app_cases(new).items() if c0.get(k) != t}
    return set()


def names_of(path, new):
    """what a test calls the thing that changed in this file"""
    if path.startswith("db/") and path.endswith(".sql"):
        found = set(re.findall(r"(?i)\bcreate\s+(?:or\s+replace\s+)?function\s+bnx\.(\w+)", new))
        found |= set(re.findall(r"(?i)\b(?:create|alter)\s+table\s+(?:if\s+(?:not\s+)?exists\s+)?bnx\.(\w+)", new))
        return found | {re.sub(r"^(cmd|q)_", "", n) for n in found if re.match(r"(cmd|q)_\w+_\w+", n)}
    if path.startswith("skills/"):
        return {path.split("/")[1]} if path.count("/") > 1 else {os.path.splitext(os.path.basename(path))[0]}
    stem = os.path.basename(path).split(".")[0]
    return set() if stem in COMMON or len(stem) < 4 or path.startswith("apps/pwa/") else {stem}


def related(files, base_text, all_units):
    """[(score, key)] in the order to run them. files: changed paths; base_text(path): the text before the change"""
    score, names, words, app = {}, set(), set(), False
    for f in files:
        if f.startswith(IGNORED):
            continue
        new = now(f)
        for k in changed_cases(f, base_text(f), new):
            if k in all_units:
                score[k] = score.get(k, 0) + 100
        if f.startswith("tests/") and not f.startswith("tests/fixtures/"):
            continue
        (names if f.endswith(".sql") else words).update(names_of(f, new))
        app = app or f.startswith(("apps/pwa/", "apps/worker/"))
        if f.startswith("db/migrations/"):
            score[("suite", "tests/py/run_s4_core1.py")] = 50
    for n in names | words:
        rx = re.compile(rf"(?<![\w-]){re.escape(n)}(?![\w-])")
        hits = [k for k, t in all_units.items() if rx.search(t)]
        if n not in names and len(hits) > 20:       # a file name that is an everyday word (release, text) says nothing
            continue
        for k in hits:
            score[k] = score.get(k, 0) + 1 / len(hits)
    if app:
        for k in all_units:
            if k[0] == "app" and k[2].startswith(tuple(b + " " for b in BASIC_APP)):
                score[k] = score.get(k, 0) + 50
    return sorted(((s, k) for k, s in score.items() if k in all_units), key=lambda x: (slow(x[1]), -x[0], x[1]))


def slow(k):
    return k in SLOW or (k[0] == "app" and ("app", k[2].split(" ")[0]) in SLOW)


def label(k):
    return os.path.basename(k[1]) if k[0] == "suite" else f"{k[1]} [{k[2]}]" if k[0] == "br" else k[2].split(":")[0][:90]


# ---- running

def run(cmd, env, limit, cwd=ROOT):
    """(status, output): PASS, FAIL, or TIME when it did not finish (then without a failure in what it printed)"""
    with tempfile.TemporaryFile("w+", errors="replace") as out:
        p = subprocess.Popen(cmd, cwd=cwd, env={**os.environ, "PYTHONUNBUFFERED": "1", **env}, stdout=out, stderr=subprocess.STDOUT,
                             start_new_session=True)
        try:
            rc = p.wait(limit)
        except subprocess.TimeoutExpired:
            os.killpg(p.pid, signal.SIGKILL)
            p.wait()
            rc = None
        out.seek(0)
        text = out.read()
    if rc is None:
        return ("FAIL" if re.search(r"(?m)^\s*(FAIL|not ok)\b", text) else "TIME"), text
    return ("PASS" if rc == 0 else "FAIL"), text


def run_br(server, wanted, evidence=None):
    """one BR leaf variant through the real runner (tests/py/run_br_acceptance.py), its other variants left out"""
    sys.path.insert(0, PY)
    R = importlib.import_module("run_br_acceptance")
    for m in R.CASE_MODULES:
        importlib.import_module(m)
    leaf, variant = wanted
    R.CASES[leaf] = [c for c in R.CASES.get(leaf, []) if c[0] == variant]
    if not R.CASES[leaf]:
        raise SystemExit(f"{leaf} [{variant}] is in no module of CASE_MODULES")
    sys.argv = ["run_br_acceptance.py", "--server", server, "--only", leaf,
                "--evidence", evidence or tempfile.mkdtemp(prefix="bnx_quick_")]
    R.main()


def run_all(order, a):
    t0, lock = time.monotonic(), threading.Lock()
    results = {label(k): ("LEFT", 0) for _, k in order if slow(k)}
    order = [x for x in order if not slow(x[1])]
    left = lambda: a.budget - (time.monotonic() - t0)      # noqa: E731

    def one(name, cmd, env, cwd=ROOT, limit=CASE_LIMIT):
        if left() < 15:
            results[name] = ("LEFT", 0)
            return
        t = time.monotonic()
        st, text = run(cmd, env, max(15, min(limit, left() + 60)), cwd)
        with lock:
            results[name] = (st, time.monotonic() - t)
            print(f"::group::{st} {name} ({time.monotonic() - t:.0f} s)\n{text[-20000:]}\n::endgroup::", flush=True)

    def db_lane():
        for _, k in order:
            if k[0] == "suite":
                one(label(k), [sys.executable, k[1], "--server", a.db_server, "--evidence", tempfile.mkdtemp(prefix="bnx_quick_")], {})
            elif k[0] == "br":
                one(label(k), [sys.executable, os.path.abspath(__file__), "--br", *k[1:], "--db-server", a.db_server], {})

    def app_lane():
        env = {"BNX_PY": sys.executable, "BNX_SERVER": a.app_server}
        one("black-box API and Worker units", ["node", "--test", "tests/blackbox/api.test.mjs", "tests/blackbox/unit.test.mjs"], env)
        for f in sorted({k[1] for _, k in order if k[0] == "app"}):
            titles = [k[2] for _, k in order if k[0] == "app" and k[1] == f]
            pattern = "^(" + "|".join(re.escape(t).replace("/", r"\/") for t in titles) + ")$"
            one(f"{f}: " + "; ".join(t.split(" (")[0].split(":")[0][:40] for t in titles),
                ["node", "--test", "--test-concurrency=1", "--test-name-pattern", pattern, f], env, os.path.join(ROOT, "tests", "pwa"), a.budget)

    lanes = [threading.Thread(target=x) for x in (db_lane, app_lane)]
    [x.start() for x in lanes]
    [x.join() for x in lanes]
    words = {"PASS": "passed", "FAIL": "**FAILED**", "TIME": "stopped, too slow for the quick run", "LEFT": "left for the full run"}
    lines = ["## Quick tests: only what is related to this change", "",
             "This is **not** the full test run. The full suite runs once the pull request is ready for review.", "",
             "| Test | Result | Seconds |", "|---|---|---|"]
    lines += [f"| {n.replace('|', '/')} | {words[s]} | {t:.0f} |" for n, (s, t) in results.items()]
    count = {s: sum(1 for x, _ in results.values() if x == s) for s in words}
    lines += ["", f"Passed {count['PASS']}, failed {count['FAIL']}, left for the full run {count['TIME'] + count['LEFT']}."]
    print("\n".join(lines))
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        open(os.environ["GITHUB_STEP_SUMMARY"], "a").write("\n".join(lines) + "\n")
    return 1 if count["FAIL"] or len(results) == 0 else 0


def named(text, all_units):
    """([(label, command kind, detail)], [names nobody knows]) for the tests somebody names"""
    found, unknown = [], []
    for name in dict.fromkeys(re.split(r"[\s,]+", text.strip())):
        leaf, _, variant = name.partition(":")
        br = [k for k in all_units if k[0] == "br" and k[1] == leaf and variant in ("", k[2])]
        app = [k for k in all_units if k[0] == "app" and re.match(re.escape(name) + r"(?![\w-])", k[2])]
        suite = f"tests/py/{name}.py"
        inside = [k for k in all_units if k[0] == "suite" and re.search(rf"@test\(\s*[\"']{re.escape(name)}[\"']", all_units[k])]
        path = os.path.normpath(name)
        if name in EXTRA:
            new = [(name, "extra", EXTRA[name])]
        elif ("suite", suite) in all_units:
            new = [(name, "suite", (suite, None))]
        elif br:
            new = [(label(k), "br", k[1:]) for k in br]
        elif inside:
            new = [(f"{name} ({os.path.basename(k[1])})", "suite", (k[1], name)) for k in inside]
        elif app:
            new = [(label(k), "app", k[1:]) for k in app]
        elif path.startswith(("tests/", "tools/")) and path.endswith((".py", ".mjs")) and os.path.isfile(os.path.join(ROOT, path)):
            new = [(path, "file", path)]
        else:
            new = []
            unknown.append(name)
        found += [x for x in new if x not in found]
    return found, unknown


def run_named(found, server):
    """the named tests one after the other on one server (they share its clusters); outputs under ci-evidence/"""
    top, rows = os.path.join(ROOT, "ci-evidence"), []
    print(f"commit {git('rev-parse', 'HEAD').strip()}, tree " + (git("status", "--porcelain").strip() or "clean"))
    for i, (name, kind, x) in enumerate(found):
        ev = os.path.join(top, f"{i + 1:02d}_" + re.sub(r"[^A-Za-z0-9]+", "_", name)[:60])
        os.makedirs(ev)
        env, cwd = {"BNX_PY": sys.executable, "BNX_SERVER": server}, ROOT
        if kind == "extra":
            cmd = [c.format(py=sys.executable, server=server, ev=ev) for c in x]
        elif kind == "suite":
            cmd = [sys.executable, x[0], "--server", server, "--evidence", ev] + (["--only", x[1]] if x[1] else [])
        elif kind == "br":
            cmd = [sys.executable, os.path.abspath(__file__), "--br", *x, "--db-server", server, "--evidence", ev]
        elif kind == "app":
            cwd = os.path.join(ROOT, "tests", "pwa")
            cmd = ["node", "--test", "--test-name-pattern", "^" + re.escape(x[1]).replace("/", r"\/") + "$", x[0]]
        else:
            cmd = [sys.executable, x, "--server", server] if x.endswith(".py") else ["node", "--test", os.path.basename(x)]
            cwd = ROOT if x.endswith(".py") else os.path.dirname(os.path.join(ROOT, x))
        t = time.monotonic()
        st, text = run(cmd, env, 3000, cwd)
        ran = re.search(r"(?m)^# pass (\d+)$", text)
        if st == "PASS" and ((ran and ran.group(1) == "0") or re.search(r"(?m)^== pg1[67]: 0 PASS", text)):
            st, text = "FAIL", text + "\nno test ran\n"
        if name == "reset-race" and re.search(RACE_LOST, text):
            st = "FAIL"
        open(os.path.join(ev, "output.txt"), "w").write(text)
        rows.append((name, st, time.monotonic() - t))
        print(f"::group::{st} {name} ({rows[-1][2]:.0f} s)\n{text[-60000:]}\n::endgroup::", flush=True)
    for f in git("ls-files", "--others", "--exclude-standard", "--", "EVIDENCE").split("\n")[:-1]:      # what a live check wrote
        subprocess.run(["cp", os.path.join(ROOT, f), top], check=True)
    words = {"PASS": "passed", "FAIL": "**FAILED**", "TIME": "**stopped after 50 minutes**"}
    lines = [f"## Chosen tests on {server}, commit `{git('rev-parse', 'HEAD').strip()}`", "",
             "Only the tests named by hand. This is **not** the full test run and does not open a merge.", "",
             "| Test | Result | Seconds |", "|---|---|---|"] + [f"| {n.replace('|', '/')} | {words[s]} | {t:.0f} |" for n, s, t in rows]
    print("\n".join(lines))
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        open(os.environ["GITHUB_STEP_SUMMARY"], "a").write("\n".join(lines) + "\n")
    return 0 if rows and all(s == "PASS" for _, s, _ in rows) else 1


def self_test():
    """the rules above on made-up changes, with the real test files"""
    u = units()
    top = lambda files, old=lambda p: now(p): [k for _, k in related(files, old, u)]       # noqa: E731
    kinds = {k[0] for k in u}
    assert kinds == {"suite", "br", "app"}, kinds
    missing = {s for s in SLOW if not any(slow(k) and (k == s or k[2].split(" ")[0] == s[1]) for k in u if k[0] == s[0])}
    assert not missing, f"SLOW names unknown cases: {missing}"
    reg = json.load(open(os.path.join(ROOT, "tests", "br", "registry.json")))
    lost = {("br", t["id"], v) for t in reg["tests"] for v in t.get("variants") or []} - set(u)
    assert not lost, f"registered cases this script does not see: {sorted(lost)}"
    assert top(["docs/v2/WP9_Reports.md", "release/manifest.json", "EVIDENCE/environment.txt"]) == [], "documents need no test"
    got = top(["db/migrations/9094_v2_tax_slip_name.sql"])
    assert ("suite", "tests/py/run_s4_core1.py") in got and any(k[0] == "br" for k in got), got[:5]
    got = top(["apps/pwa/public/app/js/main.js"])
    assert got and {k[0] for k in got} == {"app"} and len(got) == len(BASIC_APP), got
    f = "tests/py/br_cases_tax5.py"
    case = sorted(br_cases(now(f))[0])[0]
    fn = re.search(r"\ndef (\w+)", br_cases(now(f))[0][case]).group(1)
    got = top([f], lambda p: now(p).replace(f"def {fn}(", f"def {fn}_before("))
    assert ("br", *case) in got and len(got) < len(br_cases(now(f))[0]), got
    assert set(top([f], lambda p: "")) == {("br", *k) for k in br_cases(now(f))[0]}, "a new module runs all its cases"
    got, unknown = named(f"{case[0]}:{case[1]}, AT-CAT-01 run_g0 AT-UI-04 reset-race tests/py/golive_reset_race.py AT-NONE-99 ../x.py", u)
    assert [k for _, k, _ in got] == ["br", "suite", "suite", "app", "extra", "file"] and unknown == ["AT-NONE-99", "../x.py"], (got, unknown)
    assert len(named(case[0], u)[0]) == sum(1 for k in u if k[:2] == ("br", case[0])), "a leaf means all its variants"
    st, _ = run([sys.executable, "-c", "print('PASS a'); print('FAIL b', flush=True); import time; time.sleep(60)"], {}, 2)
    assert st == "FAIL", "a failure printed before the time limit stays a failure"
    st, _ = run([sys.executable, "-c", "import time; time.sleep(60)"], {}, 1)
    assert st == "TIME", st
    print(f"self-test ok: {len(u)} units")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base", default="origin/main")
    ap.add_argument("--head")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--run", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--br", nargs=2, metavar=("LEAF", "VARIANT"))
    ap.add_argument("--tests")
    ap.add_argument("--server", default="pg17", choices=["pg16", "pg17"])
    ap.add_argument("--evidence")
    ap.add_argument("--budget", type=int, default=480)
    ap.add_argument("--db-server", default="pg17")
    ap.add_argument("--app-server", default="pg16")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    if a.br:
        return run_br(a.db_server, a.br, a.evidence)
    if a.tests is not None:
        found, unknown = named(a.tests, units())
        print("\n".join(f"  {kind:6} {name}" for name, kind, _ in found))
        if unknown or not found:
            raise SystemExit("no such test: " + (", ".join(unknown) or "(none named)"))
        return 0 if a.list else run_named(found, a.server)
    base = git("rev-parse", "--verify", a.base + "^{commit}").strip()
    files = git("diff", "--name-only", "--no-renames", base, *([a.head] if a.head else [])).split("\n")[:-1]
    tested = [f for f in files if not f.startswith(IGNORED) and not (f.endswith(".md") and not f.startswith("skills/"))]
    order = related(tested, lambda p: before(base, p), units())
    print(f"compared with {base}: {len(files)} files changed, {len(tested)} of them can change a test result, {len(order)} related tests")
    for s, k in order:
        print(f"  {s:7.2f}  {k[0]:5}  {label(k)}")
    if a.list:
        if os.environ.get("GITHUB_OUTPUT"):
            open(os.environ["GITHUB_OUTPUT"], "a").write(f"tests={'true' if tested else 'false'}\n")
        return 0
    return run_all(order, a) if a.run else 0


if __name__ == "__main__":
    sys.exit(main())
