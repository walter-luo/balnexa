# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-FIELD and AT-BR-UI (WP12; BR V2.1 BR-PWA-1, -2, -4, -6, BR-INT-3, BR-RPT-7; CR-03; D8 style B).

AT-BR-FIELD has three variants:
  table    the field rule table covers every input parameter of the catalog the database actually installs (oracle: the
           function comments of a freshly migrated database, read with SQL, not the migration text the generator reads),
           every PWA field the screens use, and the Gateway and PWA carry the same bytes; tools/s4/field_rules.py --check
           finds no problem.
  gateway  the black-box case "AT-BR-FIELD backend": REST and MCP refuse a value the table forbids with the pinned error
           (422 VALIDATION_FAILED, field, rule), never echo the value, and create nothing.
  pwa      the headless PWA case "AT-BR-FIELD PWA": every field of every screen and catalog form has its rule; letters and a
           leading 0 are blocked as typed with the rule text in both languages; a refused value is never sent.
AT-BR-UI runs the headless PWA case "AT-BR-UI": 360 and 390 px in both languages and 200 % text at 360 px (no horizontal
overflow, no clipped control, 44 px targets, axe serious/critical none), the style B tokens and self-hosted type, the
confirmations of BR-PWA-2 with Cancel changing nothing, Transaction → Edit → Save, and the calendar against RP-04 across the
Toronto DST changes and month ends.

The node cases run the real Worker and a fresh database of the same server; they need node, the Worker's npm packages and,
for the PWA, tests/pwa's packages and Chromium. When those are not installed the variant is NOT_TESTED with that blocker,
never a PASS."""
import json
import os
import re
import shutil
import subprocess
import sys

import harness as h
import run_br_acceptance as R

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "tools", "s4"))
import field_rules as FR  # noqa: E402  (the generator; its check is part of the table variant)

GATEWAY_RULES = os.path.join(ROOT, "apps", "worker", "src", "field_rules.js")
PWA_RULES = os.path.join(ROOT, "apps", "pwa", "public", "app", "js", "field_rules.js")


def js_object(path, name):
    """The JSON object literal `export const <name> = {...};` of a generated rules file."""
    src = open(path, encoding="utf-8").read()
    m = re.search(r"export const " + name + r" = (\{.*?\n\});", src, re.S)
    return json.loads(m.group(1))


def node_run(server, cwd, files, pattern, need):
    """Runs node --test for the named cases; returns (summary dict) or a NOT_TESTED result when a dependency is missing."""
    missing = [n for n in need if not os.path.exists(os.path.join(ROOT, n))]
    if not shutil.which("node") or missing:
        return {"status": "NOT_TESTED", "blocker": "node or packages not installed: " + ", ".join(missing or ["node"]),
                "missing_evidence": "the node case run in this environment"}
    env = dict(os.environ, BNX_SERVER=server, BNX_PY=sys.executable)
    p = subprocess.run(["node", "--test", "--test-concurrency=1", "--test-name-pattern", pattern, *files], cwd=cwd, env=env,
                       capture_output=True, text=True, timeout=1800)
    out = p.stdout + p.stderr
    oks = re.findall(r"^ok \d+ - (.+)$", out, re.M)
    bad = re.findall(r"^not ok \d+ - (.+)$", out, re.M)
    if p.returncode != 0 or bad or not oks:
        raise R.Mismatch(f"node cases failed: {bad or 'none ran'}; exit {p.returncode}; tail: {out[-1500:]}")
    return {"passed": oks}


# ------------------------------------------------------------------------------------------------------- AT-BR-FIELD
@R.case("AT-BR-FIELD", "table")
def field_table(server, fx, exp):
    db = "bnx_br_field"
    h.bootstrap(server, db)
    h.migrate(server, db)
    rows = h.as_definer_via_migrator(server, db,
        "select p.proname, obj_description(p.oid, 'pg_proc') from pg_proc p join pg_namespace n on n.oid = p.pronamespace "
        "where n.nspname = 'bnx' and obj_description(p.oid, 'pg_proc') like '{\"channels\"%'")
    expected = set()
    for name, comment in rows:
        entry = json.loads(comment)
        for param in ((entry.get("input_schema") or {}).get("properties") or {}):
            if param != "idempotency_key":
                expected.add(f"{entry['core_function'].removeprefix('bnx.')}.{param}")
    gw, pwa = js_object(GATEWAY_RULES, "FIELDS"), js_object(PWA_RULES, "FIELDS")
    classes = js_object(GATEWAY_RULES, "CLASSES")
    no_rule = sorted(k for k in expected if k not in gw)
    unknown_class = sorted(k for k, c in gw.items() if c not in classes)
    same = open(GATEWAY_RULES, "rb").read() == open(PWA_RULES, "rb").read()
    same_check = open(os.path.join(ROOT, "apps/worker/src/field_check.js"), "rb").read() == \
        open(os.path.join(ROOT, "apps/pwa/public/app/js/field_check.js"), "rb").read()
    cat, fields, rows_, used = FR.build()
    problems = FR.check(cat, fields, FR.js_text(fields), FR.doc_text(cat, rows_, used))
    ui = sorted(k for k in gw if k.startswith("ui."))
    # every class carries a hint and an error text in both languages (BR-PWA-6)
    texts = sorted(c for c, v in classes.items() if not all(v.get(k, {}).get(l) for k in ("hint", "err") for l in ("en", "zh")))
    actual = {"catalog_parameters": len(expected), "without_rule": no_rule, "unknown_class": unknown_class,
              "gateway_equals_pwa": same and same_check and gw == pwa, "generator_problems": problems,
              "pwa_fields": len(ui), "classes_without_texts": texts}
    want = {"catalog_parameters": len(expected), "without_rule": [], "unknown_class": [], "gateway_equals_pwa": True,
            "generator_problems": [], "pwa_fields": len(ui), "classes_without_texts": []}
    if actual != want or len(expected) < 600 or len(ui) < 20:
        raise R.Mismatch(json.dumps({"expected": want, "actual": actual})[:3000])
    return {"expected": want, "actual": actual,
            "negative": "a catalog parameter without a rule, a class without texts, or differing Gateway/PWA copies fail the case"}


@R.case("AT-BR-FIELD", "gateway")
def field_gateway(server, fx, exp):
    # the black-box cases that sign the Owner in, create the account and category and issue the REST and MCP tokens run first
    r = node_run(server, ROOT, ["tests/blackbox/api.test.mjs"], "^(BB-AUTH-01|BB-API-01|BB-OAUTH-01|AT-BR-FIELD backend) ",
                 ["apps/worker/node_modules"])
    if r.get("status") == "NOT_TESTED":
        return r
    field = [n for n in r["passed"] if n.startswith("AT-BR-FIELD backend")]
    return {"expected": {"field_cases": 1, "setup_cases": 3},
            "actual": {"field_cases": len(field), "setup_cases": len(r["passed"]) - len(field), "names": r["passed"]},
            "negative": "leading 0 amounts, card numbers and leading spaces in text, dates outside 1990-2099, LIMIT 0: refused on REST "
                        "and MCP with field and rule, value not echoed, no draft created"}


@R.case("AT-BR-FIELD", "pwa")
def field_pwa(server, fx, exp):
    r = node_run(server, os.path.join(ROOT, "tests", "pwa"), ["pwa.test.mjs"], "AT-BR-FIELD PWA",
                 ["apps/worker/node_modules", "tests/pwa/node_modules/playwright", "tests/pwa/node_modules/axe-core"])
    if r.get("status") == "NOT_TESTED":
        return r
    return {"expected": {"node_cases": 1}, "actual": {"node_cases": len(r["passed"]), "names": r["passed"]},
            "negative": "12a -> 12, 012 -> 0, a pasted card number -> empty with the rule text (en and zh); a value set around the "
                        "typing check is stopped at Send and nothing is sent"}


# ---------------------------------------------------------------------------------------------------------- AT-BR-UI
@R.case("AT-BR-UI", "pwa_paths")
def ui_paths(server, fx, exp):
    r = node_run(server, os.path.join(ROOT, "tests", "pwa"), ["pwa.test.mjs"], "^AT-BR-UI ",
                 ["apps/worker/node_modules", "tests/pwa/node_modules/playwright", "tests/pwa/node_modules/axe-core"])
    if r.get("status") == "NOT_TESTED":
        return r
    return {"expected": {"node_cases": 1}, "actual": {"node_cases": len(r["passed"]), "names": r["passed"]},
            "negative": "a cancelled confirmation (Edit → Save, Reverse, Authorize restore) changes nothing and sends nothing; any "
                        "overflow, clipped control, target under 44 px or serious axe finding fails"}


# ---------------------------------------------------------------------------------------------------------- AT-BR-PIC
@R.case("AT-BR-PIC", "pwa")
def pictures(server, fx, exp):
    r = node_run(server, os.path.join(ROOT, "tests", "pwa"), ["pwa.test.mjs"], "^AT-BR-PIC ",
                 ["apps/worker/node_modules", "tests/pwa/node_modules/playwright", "tests/pwa/node_modules/axe-core"])
    if r.get("status") == "NOT_TESTED":
        return r
    return {"expected": {"node_cases": 1}, "actual": {"node_cases": len(r["passed"]), "names": r["passed"]},
            "negative": "text under 4.5:1 (3:1 when large) on a picture of any of the four styles, a label without its icon, a figure worked "
                        "out from a list cut at 500 rows, a full number "
                        "button without the server command, and an account the reader may not see all fail"}


# ---------------------------------------------------------------------------------------------------------- AT-BR-READ
@R.case("AT-BR-READ", "pwa")
def readable_reports(server, fx, exp):
    r = node_run(server, os.path.join(ROOT, "tests", "pwa"), ["pwa.test.mjs"], "^AT-BR-READ ",
                 ["apps/worker/node_modules", "tests/pwa/node_modules/playwright", "tests/pwa/node_modules/axe-core"])
    if r.get("status") == "NOT_TESTED":
        return r
    return {"expected": {"node_cases": 1}, "actual": {"node_cases": len(r["passed"]), "names": r["passed"]},
            "negative": "a day with only a transfer that shows 0.00, an identifier or a word of the other language on a report, a figure "
                        "that differs from the server, a reversed date range that is sent, and a late answer over a newer period all fail"}


# ---------------------------------------------------------------------------------------------------------- AT-BR-HOME
@R.case("AT-BR-HOME", "pwa")
def home_by_parts(server, fx, exp):
    r = node_run(server, os.path.join(ROOT, "tests", "pwa"), ["pwa.test.mjs"], "^AT-BR-HOME ",
                 ["apps/worker/node_modules", "tests/pwa/node_modules/playwright", "tests/pwa/node_modules/axe-core"])
    if r.get("status") == "NOT_TESTED":
        return r
    return {"expected": {"node_cases": 1}, "actual": {"node_cases": len(r["passed"]), "names": r["passed"]},
            "negative": "a slow answer that holds back the other parts of Home, a failed part left out without a word, and a late answer "
                        "drawn over the screen opened after it all fail"}
