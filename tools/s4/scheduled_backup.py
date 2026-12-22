#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Unattended daily backup run (WP11, 9084; BR-BKP-1, BR-BKP-2, BR-BKP-4, BR-BKP-5).

One invocation of the scheduled runner (deploy/backup/backup.yml, a GitHub Actions schedule in America/Toronto; see
docs/v2/WP11_Backup_Restore.md for the scheduler selection record). It needs no Owner device or AI session. Each step leases
its work order from the Gateway with the job's GitHub OIDC token (BNX_TOKEN_SOURCE=github), runs the Executor handler and
stages the result; the Worker promotes it on its next tick. The database stays the authority on what is due:

  0. OPLOG_APPEND  the operating-log lines of the runs recorded since the last firing (WP13, 9087; BR-BKP-4): one line per
                   backup run and restore drill in the month Doc of the operating log (a run's own line is appended by the
                   next firing, after the Worker promoted the run);
  1. BACKUP_MAINT  superseded backup objects to the Drive trash (Owner 2026-12-17) and the Neon copies at 0 / 1;
     BACKUP_COPY   only when a second Drive is configured (BNX_DRIVE2_*; 9095, CR-11): the verified reference and its originals
                   to the second Drive, the copy it replaces there to that Drive's trash. A backup is copied by the firing
                   after it. It has its own lease and result, so a failing second Drive never delays or fails the others;
  2. BACKUP        when wrk_backup_due says due (one verified point per Toronto local date, retries up to max_attempts);
  3. RESTORE_DRILL of the reference when the BACKUP work order says a drill is due (no passing drill within drill_days) and a
                   drill server is configured (BNX_DRILL_CONNINFO: the workflow's postgres service).

The scheduler fires several times in the early morning; a firing after the day's verified backup does nothing but
maintenance. Missed runs are detected by the Worker (wrk_backup_watch on its backstop tick), not by this script.
Prints one JSON line per step (no secrets, no row data) and exits 0 when every step staged or had nothing to do.
"""
import json
import os
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "apps", "executor"))
from bnx_exec import jobs, runner  # noqa: E402
from bnx_exec.__main__ import build  # noqa: E402

BENIGN = ("NOT_DUE", "NOTHING_TO_DO")


def step_ok(res):
    return all(r.get("status") == "STAGED" or str(r.get("reason", "")).startswith(BENIGN) for r in res)


def run(cfg, ctx, gw, completer, out=print):
    report, seen = {}, {}

    def backup_h(c, lease):
        seen["order"] = lease.input or {}
        return jobs.backup(c, lease)

    steps = [("OPLOG_APPEND", [None], None), ("BACKUP_MAINT", [None], None),
             *([("BACKUP_COPY", [None], None)] if cfg.second_configured else []), ("BACKUP", [None], {"BACKUP": backup_h})]
    for kind, items, handlers in steps:
        miss = cfg.missing(kind)
        if miss:
            report[kind] = {"status": "CONFIG", "missing": sorted(miss)}
            out(json.dumps({"step": kind, **report[kind]}))
            continue
        code, res = runner.run_items(ctx, gw, completer, kind, items, handlers=handlers)
        report[kind] = {"exit": code, "results": res, "ok": step_ok(res)}
        out(json.dumps({"step": kind, "ok": step_ok(res), "results": res}, default=str))
        if ctx.stop.is_set():
            return report
    dd = (seen.get("order") or {}).get("drill_due")
    if dd and dd.get("backup_run_id"):
        if cfg.missing("RESTORE_DRILL"):
            report["RESTORE_DRILL"] = {"status": "CONFIG", "missing": sorted(cfg.missing("RESTORE_DRILL"))}
        else:
            code, res = runner.run_items(ctx, gw, completer, "RESTORE_DRILL", [str(dd["backup_run_id"])])
            report["RESTORE_DRILL"] = {"exit": code, "results": res, "ok": step_ok(res)}
        out(json.dumps({"step": "RESTORE_DRILL", **{k: v for k, v in report["RESTORE_DRILL"].items() if k != "exit"}}, default=str))
    return report


def main():
    cfg = runner.Config()
    ctx, gw, completer = build(cfg)
    runner.install_signals(ctx)
    rep = run(cfg, ctx, gw, completer)
    if ctx.stop.is_set():
        return runner.EXIT_TERMINATED
    bad = [k for k, v in rep.items() if v.get("status") == "CONFIG" or v.get("ok") is False]
    return runner.EXIT_OK if not bad else (runner.EXIT_CONFIG if all(rep[k].get("status") == "CONFIG" for k in bad) else runner.EXIT_ITEM_FAILED)


if __name__ == "__main__":
    sys.exit(main())
