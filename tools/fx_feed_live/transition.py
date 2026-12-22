# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-10 deployment order on a real database (review finding 9): the Worker of this change, deployed first, on a database at
9089, then 9090 (and any later migration) applied, then the next backstop tick downloads.

A synthetic household (test harness, no household data) is built on the committed migrations up to 9089 and given one CAD
account with an opening and one expense. Then:

1. One whole Worker tick: the real `dispatch` (tools/fx_feed_live/dispatch_tick.mjs, BNX_FX_FEED = "on", a backstop tick)
   against the 9089 database. Expected: the queue scan, the watch, the recurring and the backup jobs run (no error, the
   drained generation is written to KV); the feed alone fails, because bnx.wrk_fx_feed_due does not exist; the ledger and
   reports are unchanged.
2. The migrator applies the release's chain: 9090, then the later migrations.
3. The same Worker tick again: the feed is due and the download from the live Bank of Canada Valet API is RECORDED; then
   the real fxFeedTick (tick.mjs) until nothing is due: the last tick is UP_TO_DATE and no tick failed. The ledger and
   reports are unchanged and the audit chain verifies.

Writes EVIDENCE/fx_feed_live/<date>_transition_9089_9090_<label>.json and exits non-zero unless every expectation holds.
Run: python3 tools/fx_feed_live/transition.py --server pg16 [--label pg17icu]
"""
import argparse
import datetime as dt
import json
import os
import re
import shutil
import subprocess
import sys
import uuid

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tests", "py"))
import harness as h                     # noqa: E402
import br_cases_wp12b as W12b           # noqa: E402


JOURNAL_SQL = """select encode(sha256(convert_to(concat_ws(E'\\n',
    (select string_agg(concat_ws('|', je.id, je.entry_no, je.economic_type, je.transaction_date, je.posting_date,
                                 je.description, je.original_amount, je.original_currency), E'\\n' order by je.id) from bnx.journal_entry je),
    (select string_agg(concat_ws('|', jl.id, jl.journal_id, jl.ledger_account_id, jl.currency, jl.amount), E'\\n' order by jl.id)
       from bnx.journal_line jl)), 'UTF8')), 'hex')"""


def ledger_view(H):
    """journals and the F1 and RP-01 projections without the ledger version and FX snapshot reference: a download takes a
    ledger version of its own (one per run), so those advance by design; everything else must stay the same"""
    def strip(o):
        if isinstance(o, dict):
            return {k: strip(v) for k, v in o.items() if k not in ("ledger_version", "fx_snapshot_ref") and not k.endswith("_at")}
        return [strip(x) for x in o] if isinstance(o, list) else o
    p = W12b.projections(H)
    return {"journals": W12b.definer_one(H, JOURNAL_SQL)[0], "f1": strip(p["f1"]), "rp01": strip(p["rp01"])}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server", default="pg16")
    ap.add_argument("--label")
    a = ap.parse_args()
    start = dt.datetime.now(dt.timezone.utc)
    # the latest backstop tick (every three hours UTC), one minute in
    tick_at = start.replace(hour=start.hour - start.hour % 3, minute=1, second=0, microsecond=0)
    ev = {"run_at": start.isoformat(timespec="seconds"), "server": a.label or a.server, "tick_at": tick_at.isoformat(),
          "note": "Synthetic household on a local database; public Bank of Canada Valet data; no household data."}
    host, port = re.search(r"host=(\S+)", h.SERVERS[a.server]).group(1), re.search(r"port=(\d+)", h.SERVERS[a.server]).group(1)
    env = dict(os.environ, NODE_USE_ENV_PROXY="1", NODE_EXTRA_CA_CERTS=os.environ.get("SSL_CERT_FILE", "/root/.ccr/ca-bundle.crt"))
    mdir = W12b.chain_upto("9089")
    db = "bnx_fxtrans_" + uuid.uuid4().hex[:8]
    H = None

    def node(script, *args):
        p = subprocess.run(["node", os.path.join(ROOT, "tools", "fx_feed_live", script), host, port, db, *args],
                           capture_output=True, text=True, env=env, timeout=1800)
        if p.returncode != 0:
            raise SystemExit(f"{script} failed: {p.stderr[-2000:]}")
        return [json.loads(x) for x in p.stdout.splitlines() if x.startswith("{")]

    try:
        H = W12b.household_on(a.server, db, mdir)
        ev["head_before"] = W12b.definer_one(H, "select max(version) from bnx.schema_migrations")[0]
        ev["database"] = dict(zip(("server_version", "collate", "locale_provider"), W12b.definer_one(
            H, "select current_setting('server_version'), datcollate, datlocprovider from pg_database "
               "where datname = current_database()")))
        _, ac = W12b.bank(H, "Synthetic chequing", "400.00")
        groc = H.cmd(H.owner, "create_category", kind="expense", currency="CAD", name_en="Groceries")["ledger_account_id"]
        H.cmd(H.owner, "post_transaction", economic_type="consumption_expense", transaction_date="2026-05-05",
              description="Synthetic groceries", lines=W12b.expense_lines(ac, groc, "33.00"))
        before = ledger_view(H)

        t1 = node("dispatch_tick.mjs", tick_at.isoformat())[0]
        r1 = t1["result"]
        ev["tick_on_9089"] = t1
        ev["unchanged_after_tick_on_9089"] = ledger_view(H) == before

        mig = h.migrate(a.server, db)
        ev["applied"] = sorted(set(l.split()[1] for l in mig.stdout.splitlines() if l.startswith("apply ")))
        ev["head_after"] = W12b.definer_one(H, "select max(version) from bnx.schema_migrations")[0]
        H.owner = H.login("g-owner")

        t2 = node("dispatch_tick.mjs", tick_at.isoformat())[0]
        ev["tick_on_9090"] = t2
        ev["ticks_after"] = [{"tick": t["tick"], "result": t["result"], "bank_bytes": (t.get("bank") or {}).get("bytes")}
                             for t in node("tick.mjs", "40")]
        after = ledger_view(H)
        ev["unchanged_after_download"] = after == before
        if after != before:
            ev["changed_after_download"] = {k: {"before": before[k], "after": after[k]} for k in before if before[k] != after.get(k)}
        with H.definer() as cx:
            ev["quotes"] = cx.execute("select count(*) from bnx.fx_quote where recorded_by is null").fetchone()[0]
            ev["runs"] = [list(x) for x in cx.execute("select outcome, count(*) from bnx.fx_feed_run group by 1 order by 1")]
            ev["audit_verify"] = cx.execute("select bnx.audit_verify()").fetchone()[0]
        r2 = t2["result"]
        later = W12b.committed_after("9089")
        checks = {
            "head_before is 9089": ev["head_before"] == "9089",
            "tick on 9089: Neon read, queue status written": r1.get("neon") is True and "bnx:drained" in t1["kv"]
                                                            and r1.get("status") is not None,
            "tick on 9089: watch, recurring and backup ran": all(r1.get(k) is not None and not (isinstance(r1.get(k), dict)
                                                                 and r1[k].get("error")) for k in ("watch", "recurring", "backup")),
            "tick on 9089: the feed alone fails (function missing)": "wrk_fx_feed_due" in str((r1.get("fx") or {}).get("error"))
                                                                    and "does not exist" in str(r1["fx"]["error"]),
            "tick on 9089 changes nothing": ev["unchanged_after_tick_on_9089"],
            "the migrator applies 9090 first, then the later migrations": ev["applied"] == later and later[0].split("_")[0] == "9090",
            "tick on 9090 records a download": (r2.get("fx") or {}).get("due") is True
                                               and r2["fx"].get("outcome") == "RECORDED",
            "then UP_TO_DATE, no failure": bool(ev["ticks_after"]) and ev["ticks_after"][-1]["result"].get("reason") == "UP_TO_DATE"
                                           and all(t["result"].get("outcome") != "FAILED" and not t["result"].get("error")
                                                   for t in ev["ticks_after"]),
            "journals, F1 and RP-01 unchanged by the download (versions aside)": ev["unchanged_after_download"],
            "audit chain verifies": ev["audit_verify"] == 0,
        }
        ev["checks"] = checks
        ev["verdict"] = "PASS" if all(checks.values()) else "FAIL"
    finally:
        if H:
            H.close()
        shutil.rmtree(mdir, ignore_errors=True)
    out = os.path.join(ROOT, "EVIDENCE", "fx_feed_live", f"{start.date().isoformat()}_transition_9089_9090_{ev['server']}.json")
    with open(out, "w") as f:
        json.dump(ev, f, indent=1, sort_keys=True, default=str)
        f.write("\n")
    for k, v in ev.get("checks", {}).items():
        print("PASS" if v else "FAIL", k)
    print(ev.get("verdict"), out)
    sys.exit(0 if ev.get("verdict") == "PASS" else 1)


if __name__ == "__main__":
    main()
