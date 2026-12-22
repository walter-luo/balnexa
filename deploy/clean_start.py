#!/usr/bin/env python3
# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""The clean start of one Balnexa instance (BR V2.1 BR-RST-1, BR-RST-2; migration 9088; docs/v2/WP13_Host_Lifecycle.md).

Runs as the migrator identity (``bnx_migrator``; the functions refuse any other session user) and never touches another
database. Each step needs its own Owner authorization, recorded by the Owner in the app beforehand (Settings, Clean start):

  plan     read-only: classification of every table, the final archive (the latest VERIFIED backup, a PASS restore drill of
           it, and its business tables equal to now), authorizations, archive and hold state, rows to clear and the blockers.
  archive  the old managed derived Drive folders go into one new folder "Clean-start archive YYYY-MM-DD" under the data root:
           archived, not destroyed. Consumes ARCHIVE_MOVE (bnx.clean_start_archive_begin) before anything moves; a run that
           stopped half way resumes with the same authorization. ``--mode move`` moves them with the Drive API (needs the
           ``drive`` scope: drive.file cannot move files Balnexa did not create); ``--mode verify`` checks a move the Owner made
           in Drive (``--archive-folder-id``). Either way every item is checked afterwards (in the archive folder, not trashed,
           the same file count and bytes) before bnx.clean_start_archive_record stores what was archived.
  reset    bnx.clean_start_reset(confirm): consumes RESET and clears the trial business data in one transaction. ``--confirm``
           must be the database name. Since 9092 it locks every table it clears before it compares them with the final archive:
           a posting committed until then makes the archive stale (FINAL_ARCHIVE_STALE), and a session that keeps a table in use
           for 15 seconds makes it refuse (CLEAN_START_BUSY; run it again). After it, the first real-data intake waits for
           FIRST_REAL_INTAKE.

Protected folders are never archived: 00-Governance, 20-Inbox (originals), 25-Mail-Intake, 50-Skills, 60-Daily-Log, and any
item that is or holds the backup vault (BNX_DRIVE_VAULT_FOLDER_ID) or an instance document folder (BNX_BACKUP_DOC_FOLDERS). Defaults archived: 30-Processed, 40-Exports, 40-Reports (by name under --root), plus any --item (for example the
document index spreadsheet in 10-Index; never the skill index).

Usage:
  clean_start.py --dsn "host=… dbname=… user=bnx_migrator …" plan [--json]
  clean_start.py --dsn … archive --root ROOT_FOLDER_ID [--name 30-Processed …] [--item FILE_ID …] [--mode move|verify]
                 [--archive-folder-id ID]
  clean_start.py --dsn … reset --confirm DBNAME
Drive credentials: BNX_DRIVE_OAUTH_FILE or BNX_DRIVE_CLIENT_ID / _SECRET / _REFRESH_TOKEN (as the backup job). Exit 0 on
success, 2 when a step is refused (the code is printed), 1 on any other failure (a Drive error, a connection that is not the
migrator's).
"""
import argparse
import json
import os
import sys

import psycopg

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, os.path.join(ROOT, "apps", "executor"))
from bnx_exec import drive  # noqa: E402

DEFAULT_NAMES = ["30-Processed", "40-Exports", "40-Reports"]
PROTECTED = {"00-Governance", "20-Inbox", "25-Mail-Intake", "50-Skills", "60-Daily-Log"}
ARCHIVE_PREFIX = "Clean-start archive "


class Refused(Exception):
    pass


def connect(dsn):
    cx = psycopg.connect(dsn, autocommit=False)
    cx.execute("set role bnx_definer")
    return cx


def call(cx, sql, args=()):
    """one function call in its own transaction; a database refusal (bnx.fail) becomes Refused(code: detail)"""
    try:
        r = cx.execute(sql, args).fetchone()[0]
        cx.commit()
        return r
    except psycopg.Error as e:
        cx.rollback()
        d = e.diag
        msg = d.message_primary or str(e)
        raise Refused(f"{msg}: {d.message_detail}" if d.message_detail else msg) from None


# ------------------------------------------------------------------------------------------------------------- plan

def show_plan(p):
    fa, arc, hold = p["final_archive"], p["archive"], p["hold"]
    out = [f"database           {p['database']}",
           f"classification     {json.dumps(p['classification']['counts'], sort_keys=True)}"
           + ("" if not (p["classification"]["unclassified"] or p["classification"]["stale"]) else
              f"  UNCLASSIFIED {p['classification']['unclassified']} STALE {p['classification']['stale']}"),
           f"final archive      {fa['state']}" + (f"  backup {fa.get('backup_run_id')} ({fa.get('local_date')}), drill {fa.get('drill_id')}"
                                                   if fa.get("backup_run_id") else "")
           + (f"  changed since: {', '.join(fa['stale_tables'])}" if fa.get("stale_tables") else ""),
           f"archive            {arc['state']}",
           f"first-intake hold  {hold['state']}",
           f"rows to clear      business {p['rows_to_clear']['business']}, operations {p['rows_to_clear']['operations']}"]
    for a in p["authorizations"]:
        if a["state"] == "AVAILABLE":
            out.append(f"authorization      {a['action']} AVAILABLE (given {a['authorized_on']}, valid until {a['valid_until']})")
    out.append(f"archive ready      {p['archive_ready']}  {', '.join(p['archive_blockers'])}")
    out.append(f"reset ready        {p['reset_ready']}  {', '.join(p['reset_blockers'])}")
    return "\n".join(out)


# ---------------------------------------------------------------------------------------------------------- archive

def protected_ids(env):
    """the backup vault and the instance document folders the Executor is configured with: never archived, nor anything
    holding them"""
    ids = {env["BNX_DRIVE_VAULT_FOLDER_ID"]} if env.get("BNX_DRIVE_VAULT_FOLDER_ID") else set()
    for part in (env.get("BNX_BACKUP_DOC_FOLDERS") or "").replace(",", ";").split(";"):
        fid = part.partition(":")[2].strip()
        if fid:
            ids.add(fid)
    return ids


def tally(client, item, seen=None):
    """(files, bytes) under a folder, recursively; a file counts itself. Nothing trashed is counted. ``seen`` collects the
    ids walked (the item and everything under it)."""
    if seen is not None:
        seen.add(item["id"])
    if item["mimeType"] != drive.FOLDER:
        return 1, int(item.get("size") or 0)
    files = size = 0
    for c in client.children(item["id"]):
        f, b = tally(client, c, seen)
        files, size = files + f, size + b
    return files, size


def find_named(client, parent, name):
    hits = client.list(f"name = {drive.q_str(name)} and {drive.q_str(parent)} in parents and trashed = false")
    if len(hits) > 1:
        raise Refused(f"AMBIGUOUS_FOLDER: {len(hits)} items named {name}")
    return hits[0] if hits else None


def archive(cx, client, a, env):
    begun = call(cx, "select bnx.clean_start_archive_begin()")
    if begun["state"] == "ARCHIVED":
        print(f"already archived (event {begun['seq']})")
        return 0
    seq = begun["seq"]
    print(f"archive {begun['state'].lower()} (event {seq}, ARCHIVE_MOVE consumed; final backup {begun.get('backup_run_id')})")
    root = client.get(a.root)
    if root.get("mimeType") != drive.FOLDER or root.get("trashed"):
        raise Refused("ROOT_NOT_A_FOLDER")
    names = a.name or DEFAULT_NAMES
    for n in names:
        if n in PROTECTED or n.startswith(ARCHIVE_PREFIX):
            raise Refused(f"PROTECTED_FOLDER: {n}")
    local = call(cx, "select to_char((now() at time zone bnx.instance_tz())::date, 'YYYY-MM-DD')")
    if a.mode == "verify":
        if not a.archive_folder_id:
            raise Refused("ARCHIVE_FOLDER_REQUIRED: --archive-folder-id names the folder the Owner moved them into")
        arch = client.get(a.archive_folder_id)
        if arch.get("mimeType") != drive.FOLDER or arch.get("trashed"):
            raise Refused("ARCHIVE_FOLDER_INVALID")
    else:
        arch = find_named(client, a.root, ARCHIVE_PREFIX + local) or client.create_folder(ARCHIVE_PREFIX + local, a.root)
    targets, absent = [], []
    for n in names:
        here = find_named(client, a.root, n)
        there = find_named(client, arch["id"], n)
        if here and a.mode == "verify":
            raise Refused(f"NOT_MOVED: {n} is still under the root")
        if here and there:
            raise Refused(f"AMBIGUOUS_FOLDER: {n} under the root and in the archive")
        if here or there:
            targets.append(here or there)
        else:
            absent.append(n)
    for i in a.item or []:
        f = client.get(i)
        if f.get("trashed") or f.get("name") in PROTECTED or i == a.root:
            raise Refused(f"PROTECTED_FOLDER: {f.get('name')}")
        targets.append(f)
    before, guard = {}, protected_ids(env)
    for t in targets:
        if t["name"] in PROTECTED or t["id"] in (a.root, arch["id"]):
            raise Refused(f"PROTECTED_FOLDER: {t['name']}")
        seen = set()
        before[t["id"]] = tally(client, t, seen)
        if seen & guard:
            raise Refused(f"PROTECTED_FOLDER: {t['name']} is or holds the backup vault or an instance document folder")
    if a.mode == "move":
        for t in targets:
            if arch["id"] not in t.get("parents", []):
                client.move(t["id"], arch["id"], t.get("parents", []))
    items = []
    for t in targets:
        f = client.get(t["id"])
        if f.get("trashed") or f.get("parents") != [arch["id"]]:
            raise Refused(f"ARCHIVE_UNVERIFIED: {t['name']} is not (only) in the archive folder")
        after = tally(client, f)
        if after != before[t["id"]]:
            raise Refused(f"ARCHIVE_UNVERIFIED: {t['name']} changed during the move {before[t['id']]} -> {after}")
        items.append({"id": f["id"], "name": f["name"], "kind": "FOLDER" if f["mimeType"] == drive.FOLDER else "FILE",
                      "files": after[0], "bytes": after[1]})
    detail = {"mode": a.mode.upper(), "archive_folder_id": arch["id"], "archive_folder_name": arch["name"], "items": items,
              "absent": absent}
    r = call(cx, "select bnx.clean_start_archive_record(%s, %s::jsonb)", (seq, json.dumps(detail)))
    print(f"archived {len(items)} item(s), {r['files']} file(s) into {arch['name']} (event {r['seq']})"
          + (f"; not found: {', '.join(absent)}" if absent else ""))
    return 0


# ------------------------------------------------------------------------------------------------------------ main

def main(argv=None):
    ap = argparse.ArgumentParser(description="Balnexa clean start (BR-RST-1, BR-RST-2)")
    ap.add_argument("--dsn", required=True, help="libpq conninfo of the migrator identity (bnx_migrator)")
    sp = ap.add_subparsers(dest="cmd", required=True)
    p = sp.add_parser("plan")
    p.add_argument("--json", action="store_true")
    p = sp.add_parser("archive")
    p.add_argument("--root", required=True, help="Drive id of the instance data folder (Balnexa_Data)")
    p.add_argument("--name", action="append", help="folder name under the root to archive (default: " + ", ".join(DEFAULT_NAMES) + ")")
    p.add_argument("--item", action="append", help="another Drive file or folder id to archive (e.g. the document index)")
    p.add_argument("--mode", choices=["move", "verify"], default="move")
    p.add_argument("--archive-folder-id")
    p = sp.add_parser("reset")
    p.add_argument("--confirm", required=True, help="the name of the database to reset")
    a = ap.parse_args(argv)
    try:
        with connect(a.dsn) as cx:
            if a.cmd == "plan":
                pl = call(cx, "select bnx.clean_start_plan()")
                print(json.dumps(pl, indent=1, sort_keys=True, default=str) if a.json else show_plan(pl))
                return 0
            if a.cmd == "archive":
                client = drive.DriveClient.from_env(os.environ)
                if client is None:
                    raise Refused("DRIVE_NOT_CONFIGURED")
                return archive(cx, client, a, os.environ)
            r = call(cx, "select bnx.clean_start_reset(%s)", (a.confirm,))
            print(f"reset done (event {r['seq']}): {r['cleared_rows']} row(s) cleared in {r['cleared_tables']} tables; "
                  f"ledger version {r['ledger_version']}; first-intake hold {r['hold']['state']}")
            return 0
    except Refused as e:
        print(f"REFUSED {e}", file=sys.stderr)
        return 2
    except drive.DriveError as e:
        print(f"DRIVE_ERROR {e.status} {e.reason}", file=sys.stderr)
        return 1
    except psycopg.Error as e:                  # not the migrator, no such database, a lost connection
        print(f"ERROR {e.sqlstate or ''} {(e.diag.message_primary or type(e).__name__)[:200]}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
