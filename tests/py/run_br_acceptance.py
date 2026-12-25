#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""BR V2.0 acceptance runner (BR-GEN-7, Draft-05 §8.1).

Runs every registered AT-BR leaf (tests/br/registry.json). A leaf with an implemented case in tests/py/br_cases*.py runs
against a fresh synthetic database; its expected values come from the independent oracle (tests/oracle/br_oracle.py)
computed from the committed fixture alone. A leaf without an implemented case is reported NOT_TESTED with its blocker.
Status is PASS, FAIL or NOT_TESTED only. Every result is written as one evidence record.

Usage: run_br_acceptance.py --server pg16|pg17 [--evidence DIR] [--only AT-BR-S01,...] [--gate]
  --gate   product-gate mode (one verdict for the gate line, summary.json gate.verdict and the exit code, PR86-F08): any
           FAIL, a broken fixture manifest, a selection that is not every registered leaf (or names an unknown leaf),
           NOT_TESTED (other than an Owner-accepted provider blocker), or anything but exactly one result for each registered
           variant of each leaf (registry key "variants", which must equal the variants the case modules implement; PR86-C05)
           fails the run. Without it only FAIL (or a broken fixture manifest) fails the run.
           An Owner-accepted provider blocker is an entry of tests/br/not_tested_register.json for that leaf and variant,
           on a leaf whose registry entry names its provider case, with owner_acceptance set (WP14). It stays NOT_TESTED in
           every record; the summary lists it under gate.accepted_provider_blockers. A registered entry whose variant now
           passes, that has no result, or that is not a provider case, fails the gate as stale.
Exit code: 0 when the selected mode passes, 1 otherwise."""
import argparse, datetime, hashlib, importlib, json, os, platform, subprocess, sys, time, traceback

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "tests", "oracle"))
import br_oracle  # noqa: E402
import harness as h  # noqa: E402

REGISTRY = os.path.join(ROOT, "tests", "br", "registry.json")
FIXTURES = os.path.join(ROOT, "tests", "fixtures", "br")
MANIFEST = os.path.join(FIXTURES, "MANIFEST.sha256")
NT_REGISTER = os.path.join(ROOT, "tests", "br", "not_tested_register.json")
CASE_MODULES = ["br_cases_wp1", "br_cases_wp2", "br_cases_wp3", "br_cases_wp4", "br_cases_int4", "br_cases_wp7", "br_cases_wp8", "br_cases_s08", "br_cases_wp6", "br_cases_wp9", "br_cases_wp10", "br_cases_wp5", "br_cases_wp11", "br_cases_wp12", "br_cases_wp12b", "br_cases_wp13", "br_cases_wp13b", "br_cases_wp13c", "br_cases_wp14", "br_cases_cr10",
                "br_cases_clean_start_lock", "br_cases_tax5", "br_cases_backup_trash", "br_cases_restore_reference", "br_cases_balance_perf", "br_cases_clean_group", "br_cases_fam", "br_cases_fam2", "br_cases_fam3", "br_cases_fam4", "br_cases_fam5", "br_cases_loans", "br_cases_property", "br_cases_num"]

CASES = {}          # leaf id -> list of (variant, fixture file or None, fn)


def case(leaf, variant, fixture=None):
    """Register one variant of a leaf. fn(server, fixture_dict, expected) -> (actual_dict, compared_keys) and raises
    AssertionError (via check) on any mismatch; the runner records expected and actual for the evidence package."""
    def deco(fn):
        CASES.setdefault(leaf, []).append((variant, fixture, fn)); return fn
    return deco


class Mismatch(AssertionError):
    pass


def gate_check(reg, results):
    """§8.1: which NOT_TESTED results are Owner-accepted provider blockers, which block, and which register entries are stale."""
    reg_ids = {t["id"]: t for t in reg["tests"]}
    entries = json.load(open(NT_REGISTER))["entries"] if os.path.exists(NT_REGISTER) else []
    by_key = {(e["id"], e["variant"]): e for e in entries}
    status = {(r["id"], r.get("variant")): r["status"] for r in results}
    accepted, blocking = [], []
    for r in results:
        if r["status"] != "NOT_TESTED":
            continue
        e = by_key.get((r["id"], r.get("variant")))
        leaf = reg_ids.get(r["id"], {})
        if e is None:
            blocking.append({"id": r["id"], "variant": r.get("variant"), "reason": "not in the NOT_TESTED register"})
        elif not leaf.get("provider_case"):
            blocking.append({"id": r["id"], "variant": r.get("variant"), "reason": "the leaf names no provider case"})
        elif not (isinstance(e.get("owner_acceptance"), dict) and e["owner_acceptance"].get("accepted_on") and e["owner_acceptance"].get("reference")):
            blocking.append({"id": r["id"], "variant": r.get("variant"), "reason": "provider blocker not accepted by the Owner"})
        else:
            accepted.append({"id": r["id"], "variant": r.get("variant"), "owner_acceptance": e["owner_acceptance"]})
    # PR86-C05: an entry with no result (its leaf or variant not run, or no longer registered) is stale too
    required = {(t["id"], v) for t in reg["tests"] for v in (t.get("variants") or [])}
    stale = [{"id": i, "variant": v, "status": status.get((i, v), "no result")} for (i, v) in by_key
             if status.get((i, v)) != "NOT_TESTED" or (i, v) not in required]
    return {"pass": not blocking and not stale, "accepted_provider_blockers": accepted, "blocking": blocking,
            "stale_register_entries": stale, "register": os.path.relpath(NT_REGISTER, ROOT)}


def result_coverage(reg, results, selected, cases=None):
    """PR86-C05: every selected leaf names its required variants in the registry (key "variants"), and the results hold exactly
    one result per (leaf, variant): -> the problems (no variants registered, missing, duplicate, unregistered results, and with
    cases the case modules' variants that differ from the registry's)"""
    probs = []
    count = {}
    for r in results:
        count[(r["id"], r.get("variant"))] = count.get((r["id"], r.get("variant")), 0) + 1
    required = set()
    for t in selected:
        vs = t.get("variants")
        if not isinstance(vs, list) or not vs or len(set(vs)) != len(vs):
            probs.append(f"{t['id']}: the registry names no required variants (or one twice)")
            continue
        required |= {(t["id"], v) for v in vs}
        if cases is not None and sorted(v for v, *_ in cases.get(t["id"], [])) != sorted(vs):
            probs.append(f"{t['id']}: the cases implement {sorted(v for v, *_ in cases.get(t['id'], []))}, the registry requires {sorted(vs)}")
    fmt = lambda k: f"{k[0]} [{k[1]}]"      # noqa: E731
    missing = sorted(k for k in required if k not in count)
    dup = sorted(k for k, n in count.items() if n > 1)
    extra = sorted((k for k in count if k not in required), key=str)
    if missing:
        probs.append("no result for " + ", ".join(fmt(k) for k in missing[:5]))
    if dup:
        probs.append("more than one result for " + ", ".join(fmt(k) for k in dup[:5]))
    if extra:
        probs.append("results of unregistered variants " + ", ".join(fmt(k) for k in extra[:5]))
    return probs


def gate_verdict(reg, results, selected, unknown, ok_manifest, cases=None):
    """PR86-F08: one verdict for the gate line, the summary and the exit code. PASS only when every registered leaf was
    selected and run with exactly one result for each of its registered variants (PR86-C05: missing, duplicate or unregistered
    variants block), no result FAILED, the fixture manifest is intact, and every NOT_TESTED result is an Owner-accepted
    provider blocker of the register (none stale, every entry with its NOT_TESTED result). A NOT_TESTED result is never
    counted as a PASS."""
    g = gate_check(reg, results)
    reasons = []
    fails = sorted({f"{r['id']}" + (f" [{r['variant']}]" if r.get("variant") else "") for r in results if r["status"] == "FAIL"})
    if fails:
        reasons.append(f"{len(fails)} FAIL: " + ", ".join(fails[:5]))
    if not ok_manifest:
        reasons.append("the fixture manifest is broken")
    if unknown:
        reasons.append("--only names leaves that are not registered: " + ", ".join(unknown))
    if len(selected) != len(reg["tests"]):
        reasons.append(f"selection incomplete: {len(selected)} of {len(reg['tests'])} registered leaves")
    reasons += result_coverage(reg, results, selected, cases)
    if g["blocking"]:
        reasons.append(f"{len(g['blocking'])} blocking NOT_TESTED")
    if g["stale_register_entries"]:
        reasons.append(f"{len(g['stale_register_entries'])} stale register entries")
    g.update(verdict="PASS" if not reasons else "BLOCKED", reasons=reasons)
    g["pass"] = not reasons
    return g


def compare(expected, actual, keys):
    """Exact comparison of the named projection keys (strings, decimal text with two places, or integers)."""
    bad = [f"{k}: expected {expected[k]!r} actual {actual.get(k)!r}" for k in keys if str(actual.get(k)) != str(expected[k])]
    if bad:
        raise Mismatch("; ".join(bad))


def manifest_check():
    """Every fixture file is listed with its SHA-256 and nothing listed is missing. Returns (ok, manifest_sha256, problems)."""
    probs, listed = [], {}
    raw = open(MANIFEST, "rb").read() if os.path.exists(MANIFEST) else b""
    for line in raw.decode().splitlines():
        if line.strip():
            digest, name = line.split(None, 1)
            listed[name.strip()] = digest
    actual = sorted(f for f in os.listdir(FIXTURES) if f != "MANIFEST.sha256")
    for f in actual:
        d = hashlib.sha256(open(os.path.join(FIXTURES, f), "rb").read()).hexdigest()
        if listed.get(f) != d:
            probs.append(f"{f}: {'unlisted' if f not in listed else 'hash differs'}")
    probs += [f"{f}: listed but missing" for f in listed if f not in actual]
    return not probs, hashlib.sha256(raw).hexdigest(), probs


def env_info(server):
    def sh(*cmd):
        try:
            return subprocess.run(cmd, capture_output=True, text=True, cwd=ROOT, timeout=20).stdout.strip()
        except Exception as e:  # noqa: BLE001 - recorded, never fatal
            return f"unavailable: {e}"
    status = sh("git", "status", "--porcelain")
    lines = status.splitlines() if not status.startswith("unavailable") else [status]
    info = {"commit": sh("git", "rev-parse", "HEAD"), "dirty": bool(lines), "dirty_files": lines[:50],    # PR86-C04: what differed
            "python": platform.python_version(), "node": sh("node", "--version"), "platform": platform.platform(),
            "server": server, "ci_run_id": os.environ.get("GITHUB_RUN_ID"), "ci_job": os.environ.get("GITHUB_JOB")}
    try:
        import psycopg
        with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as cx:
            info["postgresql"] = cx.execute("show server_version").fetchone()[0]
            info["collation"] = cx.execute("select datlocprovider::text || ' ' || datcollate from pg_database where datname = 'template1'").fetchone()[0]
    except Exception as e:  # noqa: BLE001
        info["postgresql"] = f"unavailable: {e}"
    return info


def schema_version(server, db):
    try:
        import psycopg
        with psycopg.connect(h.dsn(server, "postgres", db), autocommit=True) as cx:
            return cx.execute("select max(version) from bnx.schema_migrations").fetchone()[0]
    except Exception:  # noqa: BLE001
        return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True, choices=sorted(h.SERVERS))
    ap.add_argument("--evidence", default=os.path.join(ROOT, "out", "br"))
    ap.add_argument("--only", default="")
    ap.add_argument("--gate", action="store_true")
    a = ap.parse_args()
    for m in CASE_MODULES:
        importlib.import_module(m)
    reg = json.load(open(REGISTRY))
    only = [x for x in a.only.split(",") if x]
    leaves = [t for t in reg["tests"] if not only or t["id"] in only]
    unknown = sorted(set(only) - {t["id"] for t in reg["tests"]})
    os.makedirs(a.evidence, exist_ok=True)
    ok_manifest, manifest_sha, probs = manifest_check()
    env = env_info(a.server)
    env.update({"oracle_version": br_oracle.ORACLE_VERSION, "oracle_sha256": br_oracle.oracle_sha256(),
                "fixture_manifest_sha256": manifest_sha, "registry_sha256": hashlib.sha256(open(REGISTRY, "rb").read()).hexdigest(),
                "command": " ".join([os.path.relpath(sys.argv[0], ROOT)] + sys.argv[1:]), "cwd": os.getcwd(),
                "started_at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
                "label": "author-run" if not os.environ.get("BNX_REVIEWER_RUN") else "reviewer-run"})
    if not ok_manifest:
        print("FIXTURE MANIFEST BROKEN: " + "; ".join(probs))
    h.drop_all(a.server)
    results = []
    for t in leaves:
        variants = CASES.get(t["id"])
        if not variants:
            results.append({"id": t["id"], "variant": None, "status": "NOT_TESTED",
                            "blocker": f"case not yet implemented ({t['work_package']})" +
                                       (f"; provider evidence separately required: {t['provider_case']}" if t.get("provider_case") else ""),
                            "missing_evidence": "registered automated case with oracle and negative assertions"})
            continue
        for variant, fx_name, fn in variants:
            rec = {"id": t["id"], "variant": variant, "fixture": fx_name}
            t0 = time.monotonic()
            try:
                fx = exp = None
                if fx_name:
                    fx, rec["fixture_sha256"] = br_oracle.load(os.path.join(FIXTURES, fx_name))
                    exp = br_oracle.expected(fx) if ("events" in fx or "federation" in fx or "international" in fx or "loans" in fx or "property" in fx) else None
                    lit = br_oracle.check_literals(fx, exp) if exp else []
                    if lit:
                        raise Mismatch("oracle does not reproduce the BR literal values: " + "; ".join(lit))
                res = fn(a.server, fx, exp)
                if res.get("status") == "NOT_TESTED":                   # a variant whose path is not built yet: never a PASS
                    rec.update({"status": "NOT_TESTED", "blocker": res["blocker"], "missing_evidence": res.get("missing_evidence")})
                    rec["duration_s"] = round(time.monotonic() - t0, 2)
                    results.append(rec)
                    continue
                rec.update({"status": "PASS", "expected": res.get("expected"), "actual": res.get("actual"),
                            "negative": res.get("negative"), "schema_version": res.get("schema_version"), "db": res.get("db")})
            except Mismatch as e:
                rec.update({"status": "FAIL", "error": str(e), "expected": getattr(e, "expected", None)})
            except Exception as e:  # noqa: BLE001 - any error fails its case; output kept for the log
                rec.update({"status": "FAIL", "error": f"{type(e).__name__}: {e}", "trace": traceback.format_exc()[-2000:]})
            rec["duration_s"] = round(time.monotonic() - t0, 2)
            results.append(rec)
    for r in results:
        line = f"{r['status']:<10} {r['id']}" + (f" [{r['variant']}]" if r.get("variant") else "")
        if r["status"] == "FAIL":
            line += f": {r.get('error')}"
        print(line)
        fn = f"{r['id']}{'__' + r['variant'] if r.get('variant') else ''}.json"
        json.dump(dict(r, environment={k: env[k] for k in ("commit", "server", "postgresql", "oracle_version", "fixture_manifest_sha256", "label")}),
                  open(os.path.join(a.evidence, fn), "w"), indent=1, default=str)
    counts = {s: sum(1 for r in results if r["status"] == s) for s in ("PASS", "FAIL", "NOT_TESTED")}
    leaf_status = {}
    for r in results:
        prev = leaf_status.get(r["id"])
        leaf_status[r["id"]] = r["status"] if prev in (None, r["status"]) else ("FAIL" if "FAIL" in (prev, r["status"]) else "NOT_TESTED")
    summary = {"environment": env, "manifest_ok": ok_manifest, "manifest_problems": probs, "counts_by_result": counts,
               "counts_by_leaf": {s: sum(1 for v in leaf_status.values() if v == s) for s in ("PASS", "FAIL", "NOT_TESTED")},
               "registered_leaves": len(reg["tests"]), "selected_leaves": len(leaves), "results": results}
    print(f"== {a.server}: leaves PASS {summary['counts_by_leaf']['PASS']}, FAIL {summary['counts_by_leaf']['FAIL']}, "
          f"NOT_TESTED {summary['counts_by_leaf']['NOT_TESTED']} of {len(leaves)}; variants {counts}; manifest {'ok' if ok_manifest else 'BROKEN'}")
    gate = gate_verdict(reg, results, leaves, unknown, ok_manifest, CASES)
    summary["gate"] = gate
    summary["mode"] = "gate" if a.gate else "run"
    failed = counts["FAIL"] > 0 or not ok_manifest or bool(unknown) or (a.gate and not gate["pass"])
    summary["exit_code"] = 1 if failed else 0
    json.dump(summary, open(os.path.join(a.evidence, "summary.json"), "w"), indent=1, default=str)
    if unknown:
        print("UNKNOWN --only leaves: " + ", ".join(unknown))
    if a.gate:
        print(f"== gate: {gate['verdict']}; accepted provider blockers {len(gate['accepted_provider_blockers'])}, blocking NOT_TESTED "
              f"{len(gate['blocking'])}, stale register entries {len(gate['stale_register_entries'])}"
              + (f"; {'; '.join(gate['reasons'])}" if gate["reasons"] else ""))
        for b in gate["blocking"]:
            print(f"   blocking: {b['id']} [{b['variant']}] {b['reason']}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    sys.modules.setdefault("run_br_acceptance", sys.modules[__name__])
    main()
