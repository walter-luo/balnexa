#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP14 release matrices (plan row WP14; BR V2.1 §8.1, BR-GEN-7).

Builds docs/v2/WP14_Release_Matrices.md from the repository and from the BR acceptance summaries of one regression run:

  1. every BR id of §3 (102 in V2.1): its AT-BR leaves and their results on each server, or, for an id without a leaf, the
     curated evidence of tests/br/release_trace.json (OTHER_SUITE, PROCESS, OWNER_STEP, PROVIDER or GAP);
  2. the 14 findings V4-01…V4-14 (plan §3): leaves and results, or curated evidence;
  3. the §6.3 capability inventory (Q4 dispositions): disposition, V2 outcome, evidence; open reviews marked;
  4. AUD-001…054 and NEW-048…052 (crosswalk §8, tracker AUD001_054_Master_Tracker.csv): leaves and results, or curated;
  5. the 19 primary reports (§5.1): the leaves that check each;
  6. the 55 registered leaves with every variant's result per server;
  7. the NOT_TESTED register (tests/br/not_tested_register.json) and the gate verdict of each summary;
  8. the workflow files of the repository (BR-BKP-6 dependency review).

Every curated reference is checked: test:<id> must occur in the test sources, doc:/tool:/path: must exist, mig:<NNNN> must
be a migration. A BR id, finding or audit row that is neither covered by a leaf nor curated, a dangling reference, or a
summary whose results disagree between servers fails the run (exit 1) and is listed. The document states the commit of
the summaries; results are the builder's (AUTHOR_RUNTIME_EVIDENCE), never independent verification.

Usage: release_matrices.py --summary pg16=DIR/summary.json [--summary pg17=…] [--summary pg17-icu=…] [--write | --check]
  --write  writes docs/v2/WP14_Release_Matrices.md; --check only validates (no summaries needed for the reference check)."""
import argparse, csv, glob, json, os, re, sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
BR_DOC = "docs/requirements/Balnexa_Business_Requirements_V2.0_DRAFT.md"
PLAN = "docs/v2/Draft05_Implementation_Plan.md"
CROSSWALK = "docs/requirements/Balnexa_BR_V2.0_Clause_Crosswalk.md"
TRACKER = "AUD001_054_Master_Tracker.csv"
REGISTRY = "tests/br/registry.json"
TRACE = "tests/br/release_trace.json"
NT_REGISTER = "tests/br/not_tested_register.json"
OUT = "docs/v2/WP14_Release_Matrices.md"


def read(p):
    return open(os.path.join(ROOT, p), encoding="utf-8").read()


def cells(line):
    return [c.strip() for c in line.strip().strip("|").split(" | ")]


def plain(t, n=110):
    t = re.sub(r"\*\*([^*]+)\*\*", r"\1", t).replace("|", "/")
    t = re.sub(r"\s+", " ", t).strip()
    return t if len(t) <= n else t[:n - 1].rstrip() + "…"


def br_rows():
    out = {}
    for m in re.finditer(r"^\| (BR-[A-Z]+-[0-9]+[a-z]?) \|(.*)$", read(BR_DOC), re.M):
        c = cells(m.group(2))
        out.setdefault(m.group(1), {"text": c[0], "acceptance": c[-1]})
    return out


def findings():
    out = {}
    for m in re.finditer(r"^\| (V4-[0-9]{2}) ([^|]*)\| ([^|]*)\|", read(PLAN), re.M):
        out.setdefault(m.group(1), {"title": m.group(2).strip(), "state_at_plan": m.group(3).strip()})
    return out


def audits():
    sec = read(CROSSWALK).split("## 8. AUD-001", 1)[1]
    out = {}
    for m in re.finditer(r"^\| ((?:AUD|NEW)-[0-9]{3}) \|(.*)$", sec, re.M):
        c = cells(m.group(2))
        out.setdefault(m.group(1), {"title": c[0], "r1": c[1] if len(c) > 1 else "", "br": c[2] if len(c) > 2 else "", "test": c[3] if len(c) > 3 else ""})
    tracker = {r["aud_id"] for r in csv.DictReader(open(os.path.join(ROOT, TRACKER), encoding="utf-8-sig"))}
    return out, tracker


def reports():
    sec = read(BR_DOC).split("### 5.1 Primary reports", 1)[1].split("### 5.2", 1)[0]
    return {m.group(1): cells(m.group(2))[0] for m in re.finditer(r"^\| (RP-[0-9]{2}) \|(.*)$", sec, re.M)}


def inventory():
    sec = read(BR_DOC).split("### 6.3", 1)[1].split("\n## 7", 1)[0]
    return [cells(l) for l in sec.splitlines() if re.match(r"^\| ([0-9]+|—) \|", l)]


_TEST_TEXT = None


def test_text():
    global _TEST_TEXT
    if _TEST_TEXT is None:
        parts = []
        for pat in ("tests/py/*.py", "tests/pwa/*.mjs", "tests/blackbox/*.mjs", "tests/sim/*.mjs", "tests/br/registry.json"):
            for p in glob.glob(os.path.join(ROOT, pat)):
                parts.append(open(p, encoding="utf-8", errors="replace").read())
        _TEST_TEXT = "\n".join(parts)
    return _TEST_TEXT


def check_ref(ref):
    kind, _, val = ref.partition(":")
    if kind == "test":
        return re.search(re.escape(val) + r"(?![0-9A-Za-z])", test_text()) is not None
    if kind in ("doc", "tool", "path"):
        return os.path.exists(os.path.join(ROOT, val))
    if kind == "mig":
        return bool(glob.glob(os.path.join(ROOT, "db", "migrations", val + "_*.sql")))
    return False


def leaf_results(summaries):
    """-> {server: {(id, variant): status}}, environment per server"""
    res, env = {}, {}
    for srv, p in summaries:
        s = json.load(open(p))
        res[srv] = {(r["id"], r.get("variant")): r["status"] for r in s["results"]}
        env[srv] = dict(s["environment"], gate=s.get("gate"), counts_by_leaf=s.get("counts_by_leaf"))
    return res, env


def leaf_verdict(leaf_id, res, nt_keys):
    """one word per leaf over all servers: PASS, PASS+P (provider variant registered NOT_TESTED), FAIL, NOT_TESTED, NOT RUN"""
    seen = set()
    for srv in res.values():
        for (i, v), st in srv.items():
            if i == leaf_id:
                seen.add(st if not (st == "NOT_TESTED" and (i, v) in nt_keys) else "PROVIDER")
    if not seen:
        return "NOT RUN"
    if "FAIL" in seen:
        return "FAIL"
    if "NOT_TESTED" in seen:
        return "NOT_TESTED"
    return "PASS+P" if "PROVIDER" in seen else "PASS"


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--summary", action="append", default=[], help="SERVER=path/to/summary.json (BR acceptance run)")
    ap.add_argument("--write", action="store_true")
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args(argv)
    reg = json.load(open(os.path.join(ROOT, REGISTRY)))
    trace = json.load(open(os.path.join(ROOT, TRACE)))
    ntr = json.load(open(os.path.join(ROOT, NT_REGISTER)))
    nt_keys = {(e["id"], e["variant"]) for e in ntr["entries"]}
    brs, fnd, (aud, tracker), rps, inv = br_rows(), findings(), audits(), reports(), inventory()
    problems = []

    # references
    def refs_ok(where, evidence):
        for r in evidence:
            if not check_ref(r):
                problems.append(f"{where}: reference not found: {r}")
    for k, v in trace["br"].items():
        if k not in brs:
            problems.append(f"release_trace br: {k} is not a BR id of §3")
        refs_ok(k, v["evidence"])
    for k, v in trace["findings"].items():
        refs_ok(k, v["evidence"])
    for d in trace["dispositions"]:
        refs_ok("6.3 " + d["capability"], d["evidence"])
    for k, v in trace["audits"].items():
        refs_ok(k, v["evidence"])
    leaves_by = {"br": {}, "findings": {}, "audits": {}}
    for t in reg["tests"]:
        for key in leaves_by:
            for x in t[key]:
                leaves_by[key].setdefault(x, []).append(t["id"])
    for b in brs:
        if b not in leaves_by["br"] and b not in trace["br"]:
            problems.append(f"{b}: no AT-BR leaf and no curated evidence")
    for f in fnd:
        if f not in leaves_by["findings"] and f not in trace["findings"]:
            problems.append(f"{f}: no AT-BR leaf and no curated evidence")
    all_aud = sorted(set(aud) | tracker)
    for x in all_aud:
        if x not in leaves_by["audits"] and x not in trace["audits"]:
            problems.append(f"{x}: no AT-BR leaf and no curated evidence")
    if len(trace["dispositions"]) != len(inv):
        problems.append(f"§6.3 has {len(inv)} rows, release_trace {len(trace['dispositions'])}")
    else:
        for row, d in zip(inv, trace["dispositions"]):
            if row[1] != d["capability"]:
                problems.append(f"§6.3 row '{row[1]}' does not match release_trace '{d['capability']}'")

    res, env = leaf_results([s.split("=", 1) for s in a.summary])
    if res:
        servers = list(res)
        keys = set().union(*[set(r) for r in res.values()])
        for k in sorted(keys, key=str):
            sts = {s: res[s].get(k, "NOT RUN") for s in servers}
            if len(set(sts.values())) > 1:
                problems.append(f"results differ between servers for {k[0]} [{k[1]}]: {sts}")
        commits = {e.get("commit") for e in env.values()}
        if len(commits) > 1:
            problems.append(f"summaries of different commits: {commits}")

    print(f"release matrices: {len(brs)} BR ids, {len(fnd)} findings, {len(inv)} dispositions, {len(all_aud)} audit rows, "
          f"{len(rps)} reports, {len(reg['tests'])} leaves, {len(ntr['entries'])} NOT_TESTED register entries; "
          f"{len(problems)} problem(s)")
    for p in problems:
        print("  PROBLEM " + p)
    if a.write:
        if not res:
            sys.exit("--write needs at least one --summary")
        write(reg, trace, ntr, nt_keys, brs, fnd, aud, all_aud, rps, inv, leaves_by, res, env, problems)
    return 1 if problems else 0


def write(reg, trace, ntr, nt_keys, brs, fnd, aud, all_aud, rps, inv, leaves_by, res, env, problems):
    servers = list(res)
    e0 = next(iter(env.values()))
    lv = {t["id"]: leaf_verdict(t["id"], res, nt_keys) for t in reg["tests"]}

    def leafs(ids):
        return ", ".join(f"{i} {lv[i]}" for i in ids)

    def ev(x):
        return "; ".join(f"`{r}`" for r in x["evidence"])
    L = ["# WP14 release matrices", "",
         "Generated by `tools/s4/release_matrices.py` from the repository and the BR acceptance summaries below. Do not edit by hand.", "",
         f"- Commit of the results: `{e0.get('commit')}`; baseline: {reg['baseline']['version']} (`{reg['baseline']['commit']}`)",
         "- Servers: " + "; ".join(f"{s}: {env[s].get('postgresql', '')[:40]}, leaves {env[s].get('counts_by_leaf')}" for s in servers),
         "- Evidence grade: builder runs (AUTHOR_RUNTIME_EVIDENCE). Nothing here is independent verification.",
         "- Leaf result words: PASS (every variant passed on every server), PASS+P (every variant passed except a provider variant that is "
         "NOT_TESTED and in the NOT_TESTED register), FAIL, NOT_TESTED.",
         "- Curated kinds (`tests/br/release_trace.json`): " + "; ".join(f"{k} = {v}" for k, v in trace["kinds"].items()), ""]
    if problems:
        L += ["**Problems found by the generator:**", ""] + [f"- {p}" for p in problems] + [""]

    # 1 BR
    counts = {}
    rows = []
    for b, r in brs.items():
        if b in leaves_by["br"]:
            ids = leaves_by["br"][b]
            words = {lv[i] for i in ids}
            st = "FAIL" if "FAIL" in words else "NOT_TESTED" if "NOT_TESTED" in words else "PASS+P" if "PASS+P" in words else "PASS"
            st = "AT-BR " + st
            evid = leafs(ids) + ((" · also " + ev(trace["br"][b])) if b in trace["br"] else "")
        else:
            t = trace["br"][b]
            st, evid = t["kind"], ev(t) + " — " + t["note"]
        counts[st] = counts.get(st, 0) + 1
        rows.append(f"| {b} | {plain(r['text'])} | {st} | {evid} |")
    L += ["## 1. Business requirements (BR V2.1 §3)", "",
          "Totals: " + ", ".join(f"{k} {v}" for k, v in sorted(counts.items())) + f" (of {len(brs)})", "",
          "| BR | Requirement (abridged) | Status | Evidence |", "|---|---|---|---|"] + rows + [""]
    # 2 findings
    L += ["## 2. Findings V4-01…V4-14 (implementation plan §3)", "", "| Finding | Title | Status | Evidence |", "|---|---|---|---|"]
    for f, r in fnd.items():
        if f in leaves_by["findings"]:
            ids = leaves_by["findings"][f]
            L.append(f"| {f} | {plain(r['title'], 70)} | AT-BR | {leafs(ids)} |")
        else:
            t = trace["findings"][f]
            L.append(f"| {f} | {plain(r['title'], 70)} | {t['kind']} | {ev(t)} — {t['note']} |")
    L.append("")
    # 3 dispositions
    L += ["## 3. Q4 capability inventory and dispositions (BR §6.3)", "",
          "No capability was retired in V2 (§6.3: a retirement needs its justification, its replacement control and a forward migration). "
          "Rows marked open are reviews still due; they are listed as residual items in `docs/v2/WP14_Release.md`.", "",
          "| Q4 item | Capability | Disposition | V2 outcome | Evidence | Open |", "|---|---|---|---|---|---|"]
    for row, d in zip(inv, trace["dispositions"]):
        bl = ", ".join(f"{b} → {leafs(leaves_by['br'][b])}" for b in d["br"] if b in leaves_by["br"])
        L.append(f"| {d['item']} | {d['capability']} | {d['disposition']} | {d['outcome']} | {ev(d)}" + (f"; {bl}" if bl else "") +
                 f" | {'open review' if d.get('open') else ''} |")
    L.append("")
    # 4 audits
    L += ["## 4. Audit rows AUD-001…054, NEW-048…052 (crosswalk §8; tracker CSV)", "",
          f"{len(all_aud)} rows (tracker {len([x for x in all_aud])}).", "",
          "| Row | Title | BR clause (crosswalk) | Status | Evidence |", "|---|---|---|---|---|"]
    for x in all_aud:
        r = aud.get(x, {"title": "", "br": ""})
        if x in leaves_by["audits"]:
            L.append(f"| {x} | {plain(r['title'], 60)} | {plain(r['br'], 50)} | AT-BR | {leafs(leaves_by['audits'][x])} |")
        else:
            t = trace["audits"][x]
            L.append(f"| {x} | {plain(r['title'], 60)} | {plain(r['br'], 50)} | {t['kind']} | {ev(t)} — {t['note']} |")
    L.append("")
    # 5 reports
    rp_leaves = [t["id"] for t in reg["tests"] if t["id"] in ("AT-BR-S19", "AT-BR-S08", "AT-BR-REG", "AT-BR-INT-9")]
    L += ["## 5. Primary reports (BR §5.1)", "",
          "Every report is one entry of the report catalog (`bnx.q_report`, 9076; RP-20 9078). Each row is checked by: AT-BR-S19 "
          "(values against the independent oracle), AT-BR-S08 `reports19` (equal after chronological and shuffled intake), AT-BR-REG "
          "`lang` (English and Chinese give the same figures, titles translated) and AT-BR-INT-9 `markers` (no excluded field in any "
          "report). " + leafs(rp_leaves) + ".", "", "| Report | Name |", "|---|---|"]
    L += [f"| {k} | {v} |" for k, v in rps.items()] + [""]
    # 6 leaves
    L += ["## 6. Registered acceptance leaves (tests/br/registry.json)", "",
          "| Leaf | Title | WP | Variants (" + " / ".join(servers) + ") | Provider case |", "|---|---|---|---|---|"]
    for t in reg["tests"]:
        vs = sorted({v for s in res.values() for (i, v) in s if i == t["id"]}, key=lambda x: x or "")
        vtxt = "; ".join(f"{v or '-'}: " + "/".join(res[s].get((t["id"], v), "NOT RUN") for s in servers) for v in vs) or "NOT RUN"
        L.append(f"| {t['id']} | {plain(t['title'], 70)} | {t['work_package']} | {vtxt} | {plain(t.get('provider_case') or '', 80)} |")
    L.append("")
    # 7 register and gate
    L += ["## 7. NOT_TESTED register and product gate (BR §8.1)", "", ntr["rule"], "",
          "| Leaf | Variant | Provider case | Missing evidence | How to close | Owner acceptance |", "|---|---|---|---|---|---|"]
    for e in ntr["entries"]:
        oa = e.get("owner_acceptance")
        L.append(f"| {e['id']} | {e['variant']} | {e['provider_case']} | {e['missing_evidence']} | {e['how_to_close']} | "
                 f"{(oa['accepted_on'] + ', ' + oa['reference']) if oa else 'not accepted'} |")
    L += [""] + [f"- Gate on {s}: " + ("PASS" if (env[s].get('gate') or {}).get('pass') else "BLOCKED") +
                 (f" — blocking: " + "; ".join(f"{b['id']} [{b['variant']}] {b['reason']}" for b in env[s]['gate']['blocking'])
                  if env[s].get('gate') and env[s]['gate']['blocking'] else "") for s in servers] + [""]
    # 8 workflows
    wf = sorted(glob.glob(os.path.join(ROOT, ".github", "workflows", "*.yml")) + glob.glob(os.path.join(ROOT, "deploy", "**", "*.yml"), recursive=True))
    L += ["## 8. Workflow files (BR-BKP-6 dependency review)", "", "| File | Purpose (its `name:`) |", "|---|---|"]
    for p in wf:
        m = re.search(r"^name:\s*(.+)$", open(p, encoding="utf-8").read(), re.M)
        L.append(f"| `{os.path.relpath(p, ROOT)}` | {m.group(1).strip() if m else ''} |")
    L += ["", "Only `deploy/backup/backup.yml` performs a household operation (the optional backup and drill schedule, run from a private "
          "operations repository, not activated); the others are CI and the issue guard.", ""]
    open(os.path.join(ROOT, OUT), "w", encoding="utf-8").write("\n".join(L))
    print(f"wrote {OUT}")


if __name__ == "__main__":
    sys.exit(main())
