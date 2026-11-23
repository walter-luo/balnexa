#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AI-run backup and restore drill of one Balnexa instance (roadmap #8, 9053, OD-BKP-B).

Runs the Executor's BACKUP or RESTORE_DRILL handler from the AI's session, with the format copy/1 (bnx_exec.copydump), the
lease and completion as bnx_worker (job identity ``ai-runtime``) and the vault in a handoff folder that the AI mirrors to the
household's Drive folder ``40-Exports/bnx-vault-backups/<yyyy>/<mm>/`` (see bnx_exec.airun). Then it promotes the staged result
and prints the outcome as one JSON object. Database passwords come from the installer's secrets file (kept by the Owner, staged
for the run) and are never printed.

  ai_backup.py backup --secrets S.json --db "host=127.0.0.1 port=15432 dbname=balnexa sslmode=disable" --handoff DIR
                      --owner-recipient age1… --drill-recipient age1… --drill-identity drill.key
  ai_backup.py drill RUN_ID --secrets S.json --db "…" --handoff DIR --drill-identity drill.key --drill-key-id ID
                      --drill-conninfo "host=/var/run/postgresql port=5432" [--drill-admin postgres]

The drill restores into a new, isolated database on the --drill-conninfo server (bootstrapped and migrated to the recorded
versions), compares the header facts and drops it. Synthetic data only until go-live (entry file §2).
"""
import argparse, json, os, sys, tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "apps", "executor"))
from psycopg.conninfo import conninfo_to_dict, make_conninfo  # noqa: E402
from bnx_exec import airun, restore, runner  # noqa: E402


def dsn(base, role, pw):
    d = conninfo_to_dict(base)
    d.update(user=role, password=pw)
    return make_conninfo(**d)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("action", choices=["backup", "drill"])
    ap.add_argument("run_id", nargs="?")
    ap.add_argument("--secrets", required=True)
    ap.add_argument("--db", required=True, help="libpq conninfo of the instance database without user and password")
    ap.add_argument("--handoff", required=True)
    ap.add_argument("--owner-recipient", default="")
    ap.add_argument("--drill-recipient", default="")
    ap.add_argument("--drill-identity", required=True)
    ap.add_argument("--drill-key-id")
    ap.add_argument("--drill-conninfo")
    ap.add_argument("--drill-admin", default="postgres")
    ap.add_argument("--timeout", type=int, default=1800)
    a = ap.parse_args()
    pw = json.load(open(a.secrets))["passwords"]
    for r in ("bnx_worker",) + (("bnx_backup",) if a.action == "backup" else ()):
        if not pw.get(r):
            sys.exit(f"no password for {r} in the secrets file")
    env = {"BNX_GATEWAY_URL": "ai-runtime", "BNX_EXEC_AUDIENCE": "ai-runtime", "BNX_BACKUP_FORMAT": "copy",
           "BNX_BACKUP_DSN": dsn(a.db, "bnx_backup", pw.get("bnx_backup", "")), "BNX_VAULT_STORE": a.handoff,
           "BNX_AGE_OWNER_RECIPIENT": a.owner_recipient, "BNX_AGE_DRILL_RECIPIENT": a.drill_recipient,
           "BNX_AGE_DRILL_IDENTITY_FILE": a.drill_identity, "BNX_DRILL_KEY_ID": a.drill_key_id or "",
           "BNX_DRILL_CONNINFO": a.drill_conninfo or "", "BNX_DRILL_ADMIN_USER": a.drill_admin, "BNX_DB_DIR": os.path.join(ROOT, "db"),
           "BNX_SCRATCH": tempfile.mkdtemp(prefix="bnx-airun-")}
    cfg = runner.Config(env)
    logs = []
    vault = airun.HandoffStore(a.handoff, timeout=a.timeout, notify=lambda m: print(json.dumps(m), flush=True))
    prov = restore.LocalProvisioner(cfg.drill_conninfo, cfg.drill_admin, cfg.db_dir, cfg.drill_prefix) if a.action == "drill" else None
    ctx = runner.Context(cfg, vault=vault, provisioner=prov, log=logs.append)
    gw = airun.DbWorkerGateway(dsn(a.db, "bnx_worker", pw["bnx_worker"]))
    kind, items = ("BACKUP", [None]) if a.action == "backup" else ("RESTORE_DRILL", [a.run_id])
    code, res = runner.run_items(ctx, gw, gw, kind, items)
    out = {"exit": code, "result": res, "logs": [l for l in logs if l.get("event") != "item"]}
    for r in res:
        if r.get("staging_id"):
            out["promoted"] = gw.promote(r["staging_id"])
    print(json.dumps(out, default=str))
    sys.exit(code)


if __name__ == "__main__":
    main()
