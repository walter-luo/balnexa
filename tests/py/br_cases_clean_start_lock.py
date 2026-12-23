# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""GOLIVE-R02-01 (migration 9092; BR V2.1 §3.12 BR-RST-1; docs/v2/GOLIVE_R02_01_Clean_Start_Lock.md).

AT-BR-S13 (clean-start dry run on a synthetic instance)
  reset_race  No committed business write may be cleared that the final archive does not hold. The instance is the one of
              [dry_run] at its final reset (two verified backups with drills, the archive done, RESET recorded); every scenario
              runs on its own copy of that database, with real concurrent sessions: the writer is bnx_app (the Gateway's role),
              the reset is deploy/clean_start.py or the function on the migrator's connection.
              - commit_while_waiting: a card purchase is posted in an open transaction before the reset starts and commits
                while the reset waits for it: refused FINAL_ARCHIVE_STALE, the posting kept, RESET not consumed.
              - writer_stays_open: the writer never ends: refused CLEAN_START_BUSY after its limit, nothing cleared; meanwhile
                the app still reads, and the writer can go on posting (it is neither blocked nor cancelled).
              - write_during_reset: a posting sent between the reset's work and its commit waits for the reset, then finds no
                account: the reset succeeds, the ledger stays empty.
              - isolation: a REPEATABLE READ or SERIALIZABLE transaction is refused CLEAN_START_ISOLATION.
              - job_running: a lease that is still open is named at once (CLEAN_START_JOB_RUNNING), without waiting for a lock.
              - mutants: with the lock removed (the function of 9088) or taken after the comparison, commit_while_waiting loses the
                posting. This shows that the scenario detects the defect; a mutant that loses nothing fails the case.
Synthetic data only; local databases only."""
import copy
import threading
import time
import uuid

import psycopg

import harness as h
import run_br_acceptance as R
import br_cases_cr10 as CR10
import br_cases_wp2 as W2
import br_cases_wp13b as W13B
import br_cases_wp13c as S13

RESET_FN = "bnx.clean_start_reset(text)"
LOCK = "perform bnx.clean_start_lock();"
COMPARED = "perform bnx.clean_start_fail_archive(fa);"
MUTANTS = {"no_lock": [(LOCK, "")],
           "lock_after_comparison": [(LOCK, ""), (COMPARED, COMPARED + " " + LOCK)]}


def one(server, db, sql, args=()):
    with psycopg.connect(h.dsn(server, "postgres", db), autocommit=True) as cx:
        return cx.execute(sql, args or None).fetchone()


def clone(server, H):
    """a copy of the prepared instance, with its own bnx_app connection"""
    db = "bnx_race_" + uuid.uuid4().hex[:8]
    with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as cx:
        cx.execute("select pg_terminate_backend(pid) from pg_stat_activity where datname = %s", (H.db,))
        for _ in range(100):
            if cx.execute("select count(*) from pg_stat_activity where datname = %s", (H.db,)).fetchone()[0] == 0:
                break
            time.sleep(0.05)
        cx.execute(f'create database "{db}" template "{H.db}"')
    C = copy.copy(H)
    C.db, C.app = db, h.Role(server, db, "bnx_app")
    return C


def on(H, cx):
    """the household with its commands on the connection cx (another session of the same role)"""
    C = copy.copy(H)
    C.app = copy.copy(H.app)
    C.app.cx = cx
    return C


def state(server, H):
    """what the instance holds after a scenario"""
    ev, use = one(server, H.db, "select (select count(*) from bnx.clean_start_event where step = 'RESET'), "
                                "(select count(*) from bnx.owner_authorization a join bnx.owner_authorization_use u on u.auth_id = a.auth_id "
                                "  where a.action = 'RESET' and u.outcome = 'USED')")
    with psycopg.connect(h.dsn(server, "bnx_migrator", H.db)) as cx:
        cx.execute("set role bnx_definer")
        fa = cx.execute("select bnx.clean_start_final_archive(true)->>'state'").fetchone()[0]
    return {"reset_recorded": ev > 0, "reset_authorization_used": use > 0, "final_archive": fa}


def journals(server, H):
    return one(server, H.db, "select count(*) from bnx.journal_entry")[0]


def wait_for(server, H, cond, timeout=20.0):
    """until a session of this database matches cond; -> its pid or None"""
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        r = one(server, H.db, f"select pid from pg_stat_activity where datname = current_database() and ({cond}) limit 1")
        if r:
            return r[0]
        time.sleep(0.02)
    return None


# the reset polls for its locks (9092) or, in a mutant, waits at its TRUNCATE
RESET_WAITS = "usename = 'bnx_migrator' and query ilike '%clean_start_reset%' and (wait_event = 'PgSleep' or wait_event_type = 'Lock')"


def open_writer(server, H, late):
    W = psycopg.connect(h.dsn(server, "bnx_app", H.db))              # autocommit off: the posting stays uncommitted
    # bnx_app's own idle limit would end this session before the reset gives up; the scenario needs a writer that stays
    W.execute("set idle_in_transaction_session_timeout = 0")
    return W, W2.apply(on(H, W), late)


def start_reset(server, H):
    box = {}
    th = threading.Thread(target=lambda: box.update(res=S13.tool(server, H, {}, "reset", "--confirm", H.db)))
    th.start()
    return th, box


def direct(server, H, isolation=None):
    """the function on the migrator's own connection; -> its refusal code or 'RESET'"""
    with psycopg.connect(h.dsn(server, "bnx_migrator", H.db)) as cx:
        if isolation:
            cx.isolation_level = isolation
        cx.execute("set role bnx_definer")
        try:
            cx.execute("select bnx.clean_start_reset(%s)", (H.db,))
        except psycopg.Error as e:
            cx.rollback()
            return e.diag.message_primary
        cx.commit()
        return "RESET"


# ----------------------------------------------------------------------------------------------------------- scenarios
def commit_while_waiting(server, H, late):
    n0 = journals(server, H)
    W, res = open_writer(server, H, late)
    th, box = start_reset(server, H)
    waited = wait_for(server, H, RESET_WAITS) is not None
    W.commit()
    W.close()
    th.join(60)
    kept = one(server, H.db, "select count(*) from bnx.journal_entry where id = %s", (res["journal_id"],))[0] == 1
    return dict({"reset_waited": waited, "reset": "RESET" if box["res"][0] == 0 else S13.tool_code(box["res"]), "posting_kept": kept,
                 "other_journals_kept": journals(server, H) - kept == n0}, **state(server, H))


def writer_stays_open(server, H, late):
    n0 = journals(server, H)
    W, _ = open_writer(server, H, late)
    t0 = time.monotonic()
    th, box = start_reset(server, H)
    waited = wait_for(server, H, RESET_WAITS) is not None
    reader = psycopg.connect(h.dsn(server, "bnx_app", H.db), autocommit=True)
    reader.execute("set statement_timeout = '5s'")
    reads = len(on(H, reader).q(H.owner, "balances", as_of=late["date"])["balances"]) > 0
    reader.close()
    W.execute("set local statement_timeout = '5s'")
    second = W2.apply(on(H, W), late).get("journal_id") is not None
    under_way = th.is_alive()
    th.join(60)
    seconds = time.monotonic() - t0
    code = S13.tool_code(box["res"])
    W.rollback()
    W.close()
    return dict({"reset_waited": waited, "app_reads_meanwhile": reads, "writer_posts_meanwhile": second, "reset_still_waiting_then": under_way,
                 "reset": code, "refused_after_15_to_30_s": 15 <= seconds < 30, "journals_unchanged": journals(server, H) == n0},
                **state(server, H))


def write_during_reset(server, H, late):
    cx = psycopg.connect(h.dsn(server, "bnx_migrator", H.db))
    cx.execute("set role bnx_definer")
    done = cx.execute("select bnx.clean_start_reset(%s)", (H.db,)).fetchone()[0]["state"]      # the work is done, not yet committed
    box = {}

    def write():
        with psycopg.connect(h.dsn(server, "bnx_app", H.db)) as W:
            try:
                W2.apply(on(H, W), late)
                W.commit()
                box["r"] = "COMMITTED"
            except psycopg.Error as e:
                W.rollback()
                box["r"] = e.diag.message_primary
    th = threading.Thread(target=write)
    th.start()
    waits = wait_for(server, H, f"usename = 'bnx_app' and wait_event_type = 'Lock' and {cx.info.backend_pid} = any(pg_blocking_pids(pid))") is not None
    cx.commit()
    cx.close()
    th.join(60)
    st = state(server, H)
    return {"reset": done, "writer_waits_for_the_reset": waits, "writer": box.get("r"), "journals_after": journals(server, H),
            "reset_recorded": st["reset_recorded"], "reset_authorization_used": st["reset_authorization_used"]}


def isolation(server, H, late):
    L = psycopg.IsolationLevel
    return dict({"repeatable_read": direct(server, H, L.REPEATABLE_READ), "serializable": direct(server, H, L.SERIALIZABLE)}, **state(server, H))


def job_running(server, H, late):
    with psycopg.connect(h.dsn(server, "postgres", H.db)) as cx:                               # the newest lease is open again
        cx.execute("update bnx.exec_lease set completed_at = null, completion_sha256 = null, expires_at = issued_at + interval '20 minutes' "
                   "where lease_id = (select lease_id from bnx.exec_lease order by issued_at desc limit 1)")
        cx.commit()
    W, _ = open_writer(server, H, late)                                                        # a table is in use as well
    t0 = time.monotonic()
    code = direct(server, H)
    quick = time.monotonic() - t0 < 5
    W.rollback()
    W.close()
    return dict({"reset": code, "at_once": quick}, **state(server, H))


SCENARIOS = {f.__name__: f for f in (commit_while_waiting, writer_stays_open, write_during_reset, isolation, job_running)}


@R.case("AT-BR-S13", "reset_race", "S13_clean_start.json")
def s13_reset_race(server, fx, exp):
    late, want = fx["reset_race"]["late"], fx["reset_race"]["expect"]
    act, neg, info = {}, {"mutants": {}}, {}

    def scenarios(server, H):
        info["db"], info["head"] = H.db, R.schema_version(server, H.db)
        for name, fn in SCENARIOS.items():
            C = clone(server, H)
            try:
                act[name] = fn(server, C, late)
            finally:
                C.app.close()
        act["mutants_lose_the_posting"] = {}
        for name, edits in MUTANTS.items():
            C = clone(server, H)
            try:
                for old, new in edits:
                    CR10._mutate(C, RESET_FN, old, new)
                r = commit_while_waiting(server, C, late)
            finally:
                C.app.close()
            neg["mutants"][name] = r
            act["mutants_lose_the_posting"][name] = r["reset_waited"] and r["reset"] == "RESET" and not r["posting_kept"]
    S13.s13_dry_run(server, fx, exp, at_reset=scenarios)
    want, actual = W13B.mismatch(want, act)
    return {"expected": want, "actual": actual, "negative": neg, "db": info["db"], "schema_version": info["head"]}
