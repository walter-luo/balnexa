#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""GOLIVE-R02-01 (ChatGPT go-live stage check, 2026-12-20): can a business write commit between the clean-start reset's
final-archive comparison and its TRUNCATE? Synthetic data only, local PostgreSQL; nothing hosted is touched.

The world is the one of AT-BR-S13 [dry_run] (trial data, two verified backups with drills, ARCHIVE_MOVE and the archive, RESET
recorded). At its final reset this script replaces the reset with one scenario and stops the case there.

Scenarios (one fresh world each):
  current     the reset as the 9088 procedure runs it (deploy/clean_start.py reset). A writer (bnx_app, the Gateway's role)
              has posted a card purchase in an open transaction before the reset starts; it commits while the reset waits at
              its TRUNCATE. Expected under the static finding: the reset succeeds and the committed posting is cleared although
              the final archive does not hold it.
  lock_wait   the mitigated procedure: as bnx_migrator, in one transaction, lock every table the reset clears or edits (CLEAR
              and PARTIAL of bnx.clean_start_class) IN ACCESS EXCLUSIVE MODE, then call bnx.clean_start_reset. The writer's open
              transaction commits while the lock waits. Expected: FINAL_ARCHIVE_STALE, nothing cleared.
  lock_first  the mitigated procedure; the lock is taken first, then a writer tries to post. Expected: the writer waits until
              the reset commits; the reset succeeds; the final archive equals the data at the reset. Before it, the same
              procedure with a writer holding its transaction past lock_timeout: refused (lock timeout), nothing cleared.

Usage: golive_reset_race.py --server pg16|pg17 --out DIR [--only current,lock_wait,lock_first]
"""
import argparse
import json
import os
import sys
import threading
import time
import traceback

import psycopg

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import harness as h  # noqa: E402
sys.path.insert(0, os.path.join(h.ROOT, "tests", "oracle"))
import br_oracle  # noqa: E402
import br_cases_wp2 as W2  # noqa: E402
import br_cases_wp13c as S13  # noqa: E402

FIXTURE = os.path.join(h.ROOT, "tests", "fixtures", "br", "S13_clean_start.json")
LATE = {"type": "card_purchase", "card": "C", "category": "Consumption", "date": "2026-06-26", "amount": "7.10"}


class Stop(Exception):
    """the scenario ran at the final reset; the rest of the S13 case is not needed"""


def q1(server, db, sql, args=()):
    with psycopg.connect(h.dsn(server, "postgres", db), autocommit=True) as cx:
        return cx.execute(sql, args).fetchone()


def journals(server, db):
    return q1(server, db, "select count(*) from bnx.journal_entry")[0]


def fa_state(server, db):
    with psycopg.connect(h.dsn(server, "bnx_migrator", db)) as cx:
        cx.execute("set role bnx_definer")                       # as deploy/clean_start.py connects
        return cx.execute("select bnx.clean_start_final_archive(true)").fetchone()[0]


def wait_lock(server, db, like, timeout=20.0):
    """until a backend whose query matches `like` waits on a heavyweight lock; returns (waiting, query, blocked_by)"""
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        r = q1(server, db, "select query, pg_blocking_pids(pid)::text from pg_stat_activity where datname = %s and "
                           "wait_event_type = 'Lock' and query ilike %s limit 1", (db, like))
        if r:
            return True, r[0][:120], r[1]
        time.sleep(0.1)
    return False, None, None


def open_writer(server, H):
    """the Gateway's role posts one card purchase in a transaction left open; returns the connection"""
    W = psycopg.connect(h.dsn(server, "bnx_app", H.db))         # autocommit off: the posting stays uncommitted
    keep = H.app.cx
    H.app.cx = W
    try:
        res = W2.apply(H, LATE)
    finally:
        H.app.cx = keep
    return W, res


def tables_to_lock(cx):
    return [r[0] for r in cx.execute(
        "select bnx.clean_start_qname(table_name) from bnx.clean_start_class where disposition in ('CLEAR','PARTIAL') "
        "and to_regclass(bnx.clean_start_qname(table_name)) is not null order by 1").fetchall()]


def locked_reset(server, db, lock_timeout, after_lock=None):
    """the mitigated operator step: one transaction, lock, then bnx.clean_start_reset; returns (outcome, detail)"""
    cx = psycopg.connect(h.dsn(server, "bnx_migrator", db))
    try:
        cx.execute("set local role bnx_definer")                 # as deploy/clean_start.py connects (session_user stays the migrator)
        cx.execute("select set_config('lock_timeout', %s, true)", (lock_timeout,))
        tl = tables_to_lock(cx)
        t0 = time.monotonic()
        cx.execute("lock table " + ", ".join(tl) + " in access exclusive mode")
        waited = round(time.monotonic() - t0, 2)
        if after_lock:
            after_lock(cx.info.backend_pid)
        r = cx.execute("select bnx.clean_start_reset(%s)", (db,)).fetchone()[0]
        cx.commit()
        return "RESET", {"locked_tables": len(tl), "lock_wait_s": waited, "cleared_rows": r["cleared_rows"],
                         "ledger_version": r["ledger_version"]}
    except psycopg.errors.LockNotAvailable as e:
        cx.rollback()
        return "LOCK_TIMEOUT", {"error": str(e).splitlines()[0]}
    except psycopg.Error as e:
        cx.rollback()
        return "REFUSED", {"sqlstate": e.sqlstate, "error": str(e).splitlines()[0][:200]}
    finally:
        cx.close()


def scenario_current(server, H, env, orig_tool):
    out = {"journals_before": journals(server, H.db), "final_archive_before": fa_state(server, H.db)["state"]}
    W, res = open_writer(server, H)
    out["writer_result_uncommitted"] = {k: res.get(k) for k in ("journal_id", "ledger_version", "status") if k in res}
    box = {}
    th = threading.Thread(target=lambda: box.update(res=orig_tool(server, H, env, "reset", "--confirm", H.db)))
    th.start()
    waiting, query, blockers = wait_lock(server, H.db, "%clean_start_reset%")
    out["reset_waits_on_lock"] = waiting
    out["reset_wait_query"] = query
    W.commit()                                                    # no error: the posting is committed
    out["writer_commit"] = "COMMITTED"
    committed_v = res.get("ledger_version")
    out["writer_committed_ledger_version"] = committed_v
    W.close()
    th.join(60)
    rc, stdout = box.get("res", (None, ""))[:2]
    out["reset_exit"] = rc
    out["reset_output"] = stdout.strip().splitlines()[-1][:200] if stdout else None
    ev = q1(server, H.db, "select backup_run_id::text from bnx.clean_start_event where step = 'RESET' order by seq desc limit 1")
    out["reset_recorded"] = ev is not None
    if ev:
        out["final_archive_ledger_version"] = q1(server, H.db, "select ledger_version from bnx.backup_run where run_id = %s", (ev[0],))[0]
    out["journals_after"] = journals(server, H.db)
    out["writer_posting_survives"] = q1(server, H.db, "select count(*) from bnx.journal_entry where transaction_date = %s", (LATE["date"],))[0] > 0 \
        if committed_v else None
    out["committed_write_lost_outside_final_archive"] = bool(
        out["reset_recorded"] and committed_v and out.get("final_archive_ledger_version") is not None
        and committed_v > out["final_archive_ledger_version"] and not out["writer_posting_survives"])
    return out


def scenario_lock_wait(server, H, env, orig_tool):
    out = {"journals_before": journals(server, H.db)}
    W, _ = open_writer(server, H)
    box = {}
    th = threading.Thread(target=lambda: box.update(res=locked_reset(server, H.db, "30s")))
    th.start()
    waiting, query, _ = wait_lock(server, H.db, "lock table%")
    out["lock_waits_for_writer"] = waiting
    W.commit()
    W.close()
    th.join(60)
    out["outcome"], out["detail"] = box["res"]
    out["journals_after"] = journals(server, H.db)
    out["reset_recorded"] = q1(server, H.db, "select count(*) from bnx.clean_start_event where step = 'RESET'")[0] > 0
    out["writer_posting_kept"] = out["journals_after"] > out["journals_before"]
    return out


def scenario_lock_first(server, H, env, orig_tool):
    out = {}
    # a writer holding its transaction past lock_timeout: refused, nothing cleared; the writer then rolls back
    W, _ = open_writer(server, H)
    t = {}
    t["outcome"], t["detail"] = locked_reset(server, H.db, "2s")
    W.rollback()
    W.close()
    t["reset_recorded"] = q1(server, H.db, "select count(*) from bnx.clean_start_event where step = 'RESET'")[0] > 0
    t["final_archive_after"] = fa_state(server, H.db)["state"]
    out["timeout"] = t
    # the lock first, then a writer: it waits for the reset's commit
    out["journals_before"] = journals(server, H.db)
    wbox = {}

    def writer():
        cx = psycopg.connect(h.dsn(server, "bnx_app", H.db))
        keep = H.app.cx
        try:
            H.app.cx = cx
            try:
                W2.apply(H, LATE)
                cx.commit()
                wbox["result"] = "COMMITTED"
            except psycopg.Error as e:
                cx.rollback()
                wbox["result"] = f"REFUSED {e.sqlstate}: {str(e).splitlines()[0][:120]}"
        finally:
            H.app.cx = keep
            cx.close()
    th = threading.Thread(target=writer)
    marks = {}

    def after_lock(reset_pid):
        # H.app is shared: the writer thread swaps its connection; the main thread makes no H.app call until it joins
        th.start()
        waiting, _, blockers = wait_lock(server, H.db, "%cmd_%")
        marks["writer_waits"] = waiting
        marks["writer_blocked_by_reset"] = waiting and str(reset_pid) in (blockers or "")
        marks["writer_done_before_reset_call"] = "result" in wbox     # must stay False: the writer cannot finish under the lock
    out["outcome"], out["detail"] = locked_reset(server, H.db, "30s", after_lock=after_lock)
    th.join(60)
    out["writer_waited_on_lock"] = marks.get("writer_waits")
    out["writer_result"] = wbox.get("result")
    out["writer_blocked_by_reset_backend"] = marks.get("writer_blocked_by_reset")
    out["writer_finished_under_lock"] = marks.get("writer_done_before_reset_call")
    ev = q1(server, H.db, "select backup_run_id::text, detail->>'ledger_version' from bnx.clean_start_event where step = 'RESET' "
                          "order by seq desc limit 1")
    out["reset_recorded"] = ev is not None
    out["journals_after_reset_and_writer"] = journals(server, H.db)
    out["hold"] = q1(server, H.db, "select bnx.clean_start_hold()->>'state'")[0] if ev else None
    return out


SCEN = {"current": scenario_current, "lock_wait": scenario_lock_wait, "lock_first": scenario_lock_first}


def run_one(server, name):
    fx, _ = br_oracle.load(FIXTURE)
    exp = br_oracle.expected(fx)
    orig_tool = S13.tool
    box = {}

    def patched(srv, H, env, *argv, **kw):
        if argv[:1] == ("reset",) and argv[-1] == H.db and S13.status(H)["archive"]["state"] == "ARCHIVED" \
                and S13.auth_state(H, "RESET")[-1:] == ["AVAILABLE"]:
            box["result"] = SCEN[name](srv, H, env, orig_tool)
            raise Stop()
        return orig_tool(srv, H, env, *argv, **kw)
    S13.tool = patched
    try:
        S13.s13_dry_run(server, fx, exp)
        return {"scenario": name, "error": "the final reset was never reached"}
    except Stop:
        return dict({"scenario": name}, **box["result"])
    except Exception as e:  # noqa: BLE001
        return {"scenario": name, "error": f"{type(e).__name__}: {e}", "trace": traceback.format_exc()[-1500:]}
    finally:
        S13.tool = orig_tool


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True, choices=["pg16", "pg17"])
    ap.add_argument("--out", required=True)
    ap.add_argument("--only", default=",".join(SCEN))
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    h.drop_all(a.server)
    res = []
    for n in a.only.split(","):
        r = run_one(a.server, n)
        r["server"] = a.server
        r["postgresql"] = q1(a.server, "postgres", "select version()")[0][:60]
        res.append(r)
        print(json.dumps(r, default=str))
    json.dump(res, open(os.path.join(a.out, f"reset_race_{a.server}.json"), "w"), indent=1, default=str)


if __name__ == "__main__":
    main()
