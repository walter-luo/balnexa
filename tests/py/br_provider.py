# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Recorded provider host sessions for the three provider cases of tests/br/not_tested_register.json (WP14 Owner
decision 2): AT-BR-S08 `drive`, AT-BR-S31 `host_reading`, AT-BR-INT-9 `drive_reads`.

A provider case cannot run in CI: it needs a real AI host reading real files through its own Drive and mail connectors.
It is closed by a recorded session against a non-production instance with synthetic files only
(EVIDENCE/provider_sessions/<date>_<host>/, written by tools/s4/provider_session.py and the session's host). This module
turns those records into case results, never more than the records show:

- S08 and S31 need one complete session per host the register names (Claude and ChatGPT). Each session's extracted
  facts must equal the fixture's (tools/s4/provider_session.py compare); then Balnexa runs the whole intake with the
  host's facts in place of the fixture's, and the batch must give the oracle's outcomes, statements, checks, pairs and
  balances. A missing host or a file still pending is NOT_TESTED; a session whose facts differ is a FAIL.
- INT-9 drive_reads needs one recorded host session in which the host's Drive connector reads the granted file and is
  refused outside the granted folder and after the grant is removed, with the owner-side permission lists before and
  after the removal.

Builder sessions are builder evidence: a PASS here is Builder-tested until a reviewer reproduces it."""
import copy
import glob
import json
import os
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
SESSIONS = os.path.join(ROOT, "EVIDENCE", "provider_sessions")
REQUIRED_HOSTS = {"S08": ("claude", "chatgpt"), "S31": ("claude", "chatgpt")}
sys.path.insert(0, os.path.join(ROOT, "tools", "s4"))
import provider_session as PS  # noqa: E402

FACT_FIELDS = ("account", "amount_source", "period_from", "period_to", "opening", "closing", "part")


def _rel(p):
    return os.path.relpath(p, ROOT)


def latest(name, host=None, case=None):
    """The newest record file `name` (by directory date) for the host and case, or None."""
    for p in sorted(glob.glob(os.path.join(SESSIONS, "*", name)), reverse=True):
        with open(p, encoding="utf-8") as fh:
            s = json.load(fh)
        if host and s.get("host") != host:
            continue
        if case and case not in s.get("cases", {}):
            continue
        return p, s
    return None


def readiness(case):
    """-> (complete, missing): complete = [(host, path, session)] whose facts match the fixture with nothing pending;
    missing = reasons a required host is not yet complete. Raises a mismatch through `fail` when recorded facts differ."""
    complete, missing, differ = [], [], []
    for host in REQUIRED_HOSTS[case]:
        found = latest("session.json", host, case)
        if not found:
            missing.append(f"{host}: no recorded host session")
            continue
        path, s = found
        rep = PS.compare(path, host)
        c = rep["cases"][case]
        diffs = [d for d in rep["differences"] if d.startswith(case + " ")]
        if diffs:
            differ.append(f"{host} ({_rel(path)}): " + "; ".join(diffs)[:1500])
            continue
        if c["pending"]:
            reasons = {p["name"]: p["reason"] for p in s["cases"][case].get("pending", [])}
            missing.append(f"{host} ({_rel(path)}): {len(c['pending'])} file(s) pending: "
                           + "; ".join(f"{n} ({reasons[n]})" for n in c["pending"]))
            continue
        complete.append((host, path, s))
    return complete, missing, differ


def host_intake(fx, s, case):
    """The fixture's batch with every file's outcome and extracts replaced by what the host recorded. File identity,
    channels and origins stay the fixture's registration; the facts and the proposed classification are the host's."""
    ik = copy.deepcopy(fx["intake"])
    got = {r["name"]: r for r in s["cases"][case]["files"]}
    for f in ik["files"]:
        g = got[f["name"]]
        f["outcome"] = g["outcome"]
        f.pop("extracts", None)
        if g.get("extracts"):
            f["extracts"] = [dict({k: e[k] for k in FACT_FIELDS if k in e},
                                  lines=[{k: ln[k] for k in ("date", "amount", "description", "counter")} for ln in e["lines"]])
                             for e in g["extracts"]]
    return ik


def int9_check():
    """-> (expected, actual, path) for the newest recorded INT-9 Drive session, or None when there is none."""
    found = latest("int9.json")
    if not found:
        return None
    path, r = found
    run = next((x for x in reversed(r.get("runs", [])) if x.get("recorded", "").startswith("verbatim")), None)
    if run is None:
        return {"verbatim_run": True}, {"verbatim_run": False}, path
    steps = run["steps"]

    def step(prefix):
        return [x for x in steps if x["step"].startswith(prefix)]

    def refused(xs):
        return bool(xs) and all("not found" in x.get("error", "").lower() and "fileContent" not in x.get("response", {}) for x in xs)

    def roles(x):
        return sorted(p["role"] for p in x["response"])

    perms = step("host-A: permissions of the granted file") + step("host-A: permissions of the file after the grant was removed")
    act = {
        "host": r.get("host"),
        "granted_read": "readable" if all(x.get("response", {}).get("fileContent", "").startswith("SYNTHETIC BALNEXA TEST FILE")
                                          for x in step("host-B: read the granted file")) and step("host-B: read the granted file") else "not readable",
        "outside_read": "refused" if refused(step("host-B: read the outside file") + step("host-B: download the outside file")) else "not refused",
        "after_removal_read": "refused" if refused(step("host-B: read the file after") + step("host-B: download the file after")) else "not refused",
        "permissions_before_removal": roles(perms[0]) if perms else None,
        "permissions_after_removal": roles(perms[1]) if len(perms) > 1 else None,
        "synthetic_only": all(x["response"]["fileContent"].startswith("SYNTHETIC BALNEXA TEST FILE") for x in steps
                              if isinstance(x.get("response"), dict) and "fileContent" in x["response"]),
    }
    want = {"host": act["host"], "granted_read": "readable", "outside_read": "refused", "after_removal_read": "refused",
            "permissions_before_removal": ["owner", "reader"], "permissions_after_removal": ["owner"], "synthetic_only": True}
    return want, act, path
