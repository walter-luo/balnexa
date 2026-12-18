#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Independent restore of a Balnexa backup artifact (WP11, 9084; BR-BKP-3, BR-INST-1, AT-BR-S12).

Needs only the vault (the Drive vault folder or a local copy of it), an age identity that the artifact was encrypted to (the
Owner key, or the drill key) and a PostgreSQL server: no source database, no Neon point-in-time recovery, no Balnexa Worker.

  bkp_restore.py --vault DIR | --drive-folder FOLDER_ID   (Drive credentials from BNX_DRIVE_* as for the Executor)
                 [--object bnx-vault-backups/2026/12/<run>.age | --latest] [--expect-sha256 HEX]
                 --identity owner.key --conninfo "host=... port=..." [--admin postgres] --target NEW_DB
                 [--expect-instance INSTANCE_UID] --out DIR

Steps: download; provider digest and --expect-sha256 (from q_backup_status while the database lives) checked; decrypt; every
member checked against the encrypted manifest; refuse a wrong instance (--expect-instance, or a target database that exists
for another instance) and any existing target; create the target, bootstrap and migrate it to the recorded versions; load the
dump through the generated preamble; audit chain and every journal re-asserted; header facts equal; originals decrypted from
the originals vault and compared with their SHA-256; documents and configuration written under --out. Prints one JSON
report. Restoring as a new instance (a new instance identity) is not offered (WP11 open item).
"""
import argparse
import json
import os
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "apps", "executor"))
from bnx_exec import bkp, drive, restore, store  # noqa: E402


def main(argv=None):
    ap = argparse.ArgumentParser()
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--vault")
    g.add_argument("--drive-folder")
    o = ap.add_mutually_exclusive_group(required=True)
    o.add_argument("--object")
    o.add_argument("--latest", action="store_true")
    ap.add_argument("--expect-sha256")
    ap.add_argument("--identity", required=True)
    ap.add_argument("--conninfo", required=True)
    ap.add_argument("--admin", default="postgres")
    ap.add_argument("--target", required=True)
    ap.add_argument("--expect-instance")
    ap.add_argument("--out", required=True)
    ap.add_argument("--db-dir", default=os.path.join(ROOT, "db"))
    a = ap.parse_args(argv)
    if a.vault:
        vault = store.LocalStore(a.vault)
    else:
        client = drive.DriveClient.from_env(os.environ)
        if client is None:
            print(json.dumps({"ok": False, "error": "NO_DRIVE_CREDENTIALS"})); return 2
        vault = drive.DriveStore(client, a.drive_folder)
    prov = restore.LocalProvisioner(a.conninfo, a.admin, a.db_dir, prefix="")
    work = tempfile.mkdtemp(prefix="bnx-restore-")
    try:
        name = bkp.latest_object(vault) if a.latest else a.object
        rep = bkp.restore_into(vault, name, a.identity, prov, a.target, a.out, work, expect_instance=a.expect_instance,
                               expect_sha256=a.expect_sha256)
        print(json.dumps({"ok": rep["complete"], **rep}, default=str))
        return 0 if rep["complete"] else 3
    except (bkp.BkpError, restore.RestoreError, store.ObjectMissing) as e:
        print(json.dumps({"ok": False, "error": (str(e) if not isinstance(e, store.ObjectMissing) else "OBJECT_MISSING")[:120]}))
        return 4
    finally:
        import shutil
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
