#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""S4 AI-run backup and restore drill in the copy/1 format (migration 9053, OD-BKP-B; docs/s4/S4_9053_Implementation_Notes.md).
The Executor handlers run here for real with BNX_BACKUP_FORMAT=copy, the lease and completion through bnx_exec.airun
.DbWorkerGateway (as bnx_worker, job identity ai-runtime) and the vault through airun.HandoffStore, whose Drive side is played
by a thread that copies the uploaded object back as the AI does. Synthetic data only.
Usage: run_s4_core29.py --server pg16|pg17 [--only PREFIX] [--evidence DIR]"""
import argparse, datetime as dt, json, os, shutil, sys, tempfile, threading, time, traceback
import harness as h
import run_s4_core1 as C1
import run_s4_core13 as C13
import run_s4_core15 as C15

sys.path.insert(0, os.path.join(h.ROOT, "apps", "executor"))
from bnx_exec import airun, copydump, runner  # noqa: E402

RESULTS, TESTS = [], []
check = C1.check
UTC = dt.timezone.utc


def test(tid, ref):
    def deco(fn):
        TESTS.append((tid, ref, fn)); return fn
    return deco


class DriveMirror(threading.Thread):
    """plays the AI's Drive round trip: every object in outbox/ comes back in inbox/ with a digit generation and an owner-only access check"""
    def __init__(self, root, tamper=False, gen_from=None):
        super().__init__(daemon=True)
        self.root, self.tamper, self.gen_from, self.done = root, tamper, gen_from, threading.Event()

    def run(self):
        while not self.done.is_set():
            ob = os.path.join(self.root, "outbox")
            for f in os.listdir(ob) if os.path.isdir(ob) else []:
                if f.endswith(".name"):
                    continue
                dst = os.path.join(self.root, "inbox", f)
                if not os.path.exists(dst + ".gen"):
                    # the mirror can see an object before the job's HandoffStore has made inbox/ (the tampered-copy step
                    # starts its mirror first): make it here, or the thread dies and the drill times out
                    os.makedirs(os.path.dirname(dst), exist_ok=True)
                    shutil.copyfile(os.path.join(ob, f), dst)
                    if self.tamper:
                        b = bytearray(open(dst, "rb").read()); b[-10] ^= 0xFF; open(dst, "wb").write(bytes(b))
                    g = os.path.join(self.gen_from, f + ".gen") if self.gen_from else None
                    open(dst + ".gen", "w").write(open(g).read() if g and os.path.exists(g) else str(time.time_ns() // 1000))
                    # 9084 (WP11): the AI's owner-only check of the uploaded object with its Drive tools
                    open(dst + ".access", "w").write(json.dumps({"ok": True, "owner_only": True, "link_sharing": False, "permissions": 1}))
            time.sleep(0.05)


def ctx(server, H, K, root, **over):
    c, logs = C15.ctx_for(server, H, root, K, BNX_BACKUP_FORMAT="copy", **over)
    c.vault = airun.HandoffStore(os.path.join(root, "handoff"), timeout=60, poll=0.05)
    return c, logs


@test("AT-BKP-COPY-01", "9053; UA V1.2 §9.3 steps 1-8 in the copy/1 format (COPY inside the exported snapshot; K2 age; Drive round trip; "
                        "copy check; promoter VERIFIED; lease as ai-runtime)")
def t_backup(server, ev):
    H = C13.world(server, "bnx_c29bak")
    K = C15.Keys()
    root = tempfile.mkdtemp(prefix="bnx-c29-")
    m = DriveMirror(os.path.join(root, "handoff")); m.start()
    try:
        C15.register(H, K)
        c, logs = ctx(server, H, K, root)
        gw = airun.DbWorkerGateway(h.dsn(server, "bnx_worker", H.db))
        code, res = runner.run_items(c, gw, gw, "BACKUP", [None])
        prom = gw.promote(res[0]["staging_id"]) if res and res[0].get("staging_id") else None
        run = C15.one(H, "select run_id, outcome, pg_dump_version, pg_restore_version, server_version, anchor_check, wire_bytes, "
                         "(select job_identity_sub from bnx.exec_lease order by issued_at desc limit 1) from bnx.backup_run order by recorded_at desc limit 1")
        handed = sorted(os.listdir(os.path.join(root, "handoff", "outbox")))
        leak = any(b"journal_line" in open(os.path.join(root, "handoff", "outbox", f), "rb").read() for f in handed if f.endswith(".age"))
        # the promoter: a copy/1 result whose copy check failed is never VERIFIED; a copy/1 result naming pg_dump is refused
        bad = {}
        for name, over in {"copy check false": {"tools": {"format": "copy/1", "client": "psycopg 3", "server": "17.11"},
                                                "verify": {"redownload_sha256_equal": True, "copy_check_ok": False, "decrypted_with": "drill-k2a"}},
                           "copy without client": {"tools": {"format": "copy/1", "server": "17.11"},
                                                   "verify": {"redownload_sha256_equal": True, "copy_check_ok": True, "decrypted_with": "drill-k2a"}},
                           "copy naming pg_dump": {"tools": {"format": "copy/1", "client": "psycopg 3", "server": "17.11", "pg_dump": "16.1"},
                                                   "verify": {"redownload_sha256_equal": True, "copy_check_ok": True, "decrypted_with": "drill-k2a"}}}.items():
            p = C13.backup_payload(H, dt.datetime.now(UTC) + dt.timedelta(days=3), drill="drill-k2a", owner="owner-k2a", **over)
            p["recipients"] = {"owner_key_id": "owner-k2a", "drill_key_id": "drill-k2a",
                               "owner_fingerprint_sha256": C15.agecli.recipient_fingerprint(K.recipient(K.owner_id)),
                               "drill_fingerprint_sha256": C15.agecli.recipient_fingerprint(K.recipient(K.drill_id))}
            bad[name] = C13.promote(H, "BACKUP", "backup_recorded", p)[1]
    finally:
        m.done.set(); K.close()
    H.close()
    shutil.rmtree(root, ignore_errors=True)
    json.dump({"results": res, "promoted": prom, "run": [str(x) for x in run], "handoff": handed, "refused": bad, "logs": logs},
              open(os.path.join(ev, "AT-BKP-COPY-01.json"), "w"), indent=1, default=str)
    check(code == 0 and res[0]["status"] == "STAGED" and res[0]["outcome"] == "VERIFIED" and prom == "promoted", f"{res} {prom}")
    check(run[1] == "VERIFIED" and str(run[2]).startswith("copy/1 psycopg") and run[3] is None and run[5] in ("MATCH", "EMPTY_CHAIN")
          and run[6] > 0 and run[7] == "ai-runtime", f"{run}")
    check(handed == [f"{run[0]}.age", f"{run[0]}.age.name"] and not leak, f"{handed} {leak}")
    check([v.get("reason") for v in bad.values()] == ["NOT_VERIFIED", "TOOL_MAJOR", "TOOL_MAJOR"], f"{bad}")
    return (f"copy/1 backup: COPY of every registered schema inside the snapshot of the header facts, K2 age, handed off and returned "
            f"(Drive round trip), decrypted with the drill identity and checked; lease as {run[7]}; promoter VERIFIED ({run[2]}, anchor {run[5]}); "
            f"only ciphertext handed off; refused: copy check false -> NOT_VERIFIED, no client or naming pg_dump -> TOOL_MAJOR")


@test("AT-BKP-COPY-DRILL", "9053; UA V1.2 §9.3 step 9 (drill of a copy/1 backup: isolated target, generated preamble, header facts equal; "
                           "a tampered Drive copy fails)")
def t_drill(server, ev):
    H = C13.world(server, "bnx_c29dri")
    K = C15.Keys()
    root = tempfile.mkdtemp(prefix="bnx-c29-")
    m = DriveMirror(os.path.join(root, "handoff")); m.start()
    try:
        C15.register(H, K)
        c, _ = ctx(server, H, K, root)
        gw = airun.DbWorkerGateway(h.dsn(server, "bnx_worker", H.db))
        _, res = runner.run_items(c, gw, gw, "BACKUP", [None])
        gw.promote(res[0]["staging_id"])
        run_id = str(C15.one(H, "select run_id from bnx.backup_run where outcome = 'VERIFIED'")[0])
        c2, logs = ctx(server, H, K, root)
        dcode, dres = runner.run_items(c2, gw, gw, "RESTORE_DRILL", [run_id])
        dprom = gw.promote(dres[0]["staging_id"])
        d = C15.one(H, "select outcome, reasons, pg_restore_version, cleanup_verified from bnx.restore_drill order by recorded_at desc limit 1")
        restorable = [r for r in H.app.call("q_backup_status", H.owner, {})["runs"] if r["run_id"] == run_id][0]["restorable"]
        # a tampered copy coming back from Drive: a new handoff root whose mirror flips a byte
        m.done.set()
        root2 = os.path.join(root, "t"); m2 = DriveMirror(os.path.join(root2, "handoff"), tamper=True, gen_from=os.path.join(root, "handoff", "inbox")); m2.start()
        os.makedirs(os.path.join(root2, "handoff", "outbox"), exist_ok=True)
        shutil.copyfile(os.path.join(root, "handoff", "outbox", run_id + ".age"), os.path.join(root2, "handoff", "outbox", run_id + ".age"))
        c3, _ = ctx(server, H, K, root2)
        _, tres = runner.run_items(c3, gw, gw, "RESTORE_DRILL", [run_id])
        gw.promote(tres[0]["staging_id"]); m2.done.set()
        t = C15.one(H, "select outcome, reasons from bnx.restore_drill order by recorded_at desc limit 1")
        left = C15.one(H, "select count(*) from pg_database where datname like 'bnx\\_drill\\_%%'")[0]
    finally:
        m.done.set(); K.close()
    H.close()
    shutil.rmtree(root, ignore_errors=True)
    json.dump({"drill": dres, "promoted": dprom, "row": [str(x) for x in d], "tampered": [tres, [str(x) for x in t]], "logs": logs},
              open(os.path.join(ev, "AT-BKP-COPY-DRILL.json"), "w"), indent=1, default=str)
    check(dcode == 0 and dres[0]["outcome"] == "PASS" and dprom == "promoted" and d[0] == "PASS" and d[2] == copydump.FORMAT and d[3] is True
          and restorable is True, f"{dres} {dprom} {d} {restorable}")
    check(tres[0]["outcome"] == "FAIL" and t[0] == "FAIL" and "age decrypt failed" in json.dumps(t[1]) and left == 0, f"{tres} {t} {left}")
    return (f"drill of the copy/1 backup: object from the handoff (Drive), generation and digests checked, drill-identity decrypt, isolated "
            f"target migrated to the recorded versions, loaded through the generated preamble, header facts equal; promoter PASS "
            f"({d[2]}), run restorable; a tampered Drive copy (same generation) -> FAIL ({t[1]}); no drill database left")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", required=True)
    ap.add_argument("--only")
    ap.add_argument("--evidence", default=None)
    a = ap.parse_args()
    ev = a.evidence or os.path.join(h.ROOT, "EVIDENCE", "s4_core29", a.server)
    os.makedirs(ev, exist_ok=True)
    h.drop_all(a.server)
    t0 = time.time()
    for tid, ref, fn in TESTS:
        if a.only and not tid.startswith(a.only):
            continue
        s = time.time()
        try:
            msg = fn(a.server, ev); status = "PASS"
        except Exception as e:  # noqa: BLE001
            status, msg = "FAIL", f"{type(e).__name__}: {e}"
            traceback.print_exc()
        RESULTS.append({"id": tid, "ref": ref, "status": status, "detail": msg, "seconds": round(time.time() - s, 2)})
        print(f"{status} {tid} [{ref}] ({time.time() - s:.1f}s): {msg}", flush=True)
    summary = {"server": a.server, "seconds": round(time.time() - t0, 1), "pass": sum(r["status"] == "PASS" for r in RESULTS),
               "fail": sum(r["status"] == "FAIL" for r in RESULTS), "skip": 0, "results": RESULTS}
    json.dump(summary, open(os.path.join(ev, "s4_core29_results.json"), "w"), indent=1)
    print(f"== {a.server}: {summary['pass']} PASS, {summary['fail']} FAIL, 0 SKIP in {summary['seconds']}s")
    sys.exit(1 if summary["fail"] else 0)


if __name__ == "__main__":
    main()
