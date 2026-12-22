# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Job handlers. Each takes (ctx, lease) and returns (staging kind, payload). A handler never posts: its result is a staging
payload that the Worker tick promotes through the wrk_* promoter of that kind (9016, 9018)."""
import datetime as dt
import hashlib
import json
import os
import tarfile
import uuid

import psycopg

from . import agecli, bkp, copydump, drive, oplog, pgtools, render, restore
from .hashing import file_digests, kib, sha256_file

EXECUTOR_RELEASE = "bnx-exec-0.2.0-wp11"
UTC = dt.timezone.utc


class JobFailed(Exception):
    """a failure the job reports as its result (FAILED / FAIL) instead of abandoning the lease"""


def now():
    return dt.datetime.now(UTC)


def iso(t):
    return t.astimezone(UTC).isoformat()


# ---------------------------------------------------------------------------------------------------------------------
# REPORT_RENDER (UA §5.8.2; closes the Executor part of L-9013-2)
# ---------------------------------------------------------------------------------------------------------------------
def report_render(ctx, lease):
    order = lease.input or {}
    data, facts = render.render(order)
    sha = hashlib.sha256(data).hexdigest()
    path = os.path.join(ctx.workdir, "artifact.html")
    with open(path, "wb") as f:
        f.write(data)
    ctx.check_stop()
    meta = ctx.artifacts.put_file(order["object_prefix"] + sha + ".html", path)
    if meta["sha256"] != sha:
        raise RuntimeError("artifact store digest")
    return "render_done", {"snapshot_id": order["snapshot_id"], "artifact_sha256": sha, "rendered_at": iso(now()),
                           "renderer_version": render.RENDERER_VERSION, "projection_sha256": order["projection_sha256"],
                           "source_revision": order["source_revision"], "ownership_revision": order["ownership_revision"],
                           "size_kib": kib(len(data)), "coverage": facts["coverage"], "warnings": facts["warnings"]}


# ---------------------------------------------------------------------------------------------------------------------
# BACKUP (UA §9.3 steps 1-8)
# ---------------------------------------------------------------------------------------------------------------------
def backup_object_name(started, run_id):
    """= bnx.backup_object_name (9016): derived on both sides, never sent"""
    return f"bnx-vault-backups/{started.astimezone(UTC):%Y/%m}/{run_id}.age"


def _tar(dst, members):
    """deterministic tar (fixed mtime, owner and mode) of (arcname, path) pairs"""
    with tarfile.open(dst, "w", format=tarfile.PAX_FORMAT) as t:
        for arc, p in members:
            ti = t.gettarinfo(p, arcname=arc)
            ti.mtime, ti.uid, ti.gid, ti.uname, ti.gname, ti.mode = 0, 0, 0, "", "", 0o600
            with open(p, "rb") as f:
                t.addfile(ti, f)


def _untar(src, dst_dir, names):
    """the required members are extracted; any other member must be manifest.json, docs/* or config/* (WP11, bkp.untar)"""
    try:
        return bkp.untar(src, dst_dir, names)
    except (bkp.BkpError, tarfile.TarError):
        raise JobFailed("ARCHIVE_MEMBERS") from None


def _trash_quietly(ctx, name, meta):
    """an uploaded object that failed verification is not left beside the reference (best effort; latest only)"""
    if meta and callable(getattr(ctx.vault, "trash", None)):
        try:
            ctx.vault.trash(name, meta.get("generation"))
        except Exception:                       # noqa: BLE001
            pass


def backup(ctx, lease):
    order, cfg = lease.input or {}, ctx.config
    if order.get("due") is not True:                  # the hourly C2 decision of wrk_backup_due (nothing is staged)
        raise JobFailed("NOT_DUE: " + str(order.get("reason")))
    st = now()
    run_id = str(uuid.uuid4())
    base = {"run_id": run_id, "started_at": iso(st), "local_date": order.get("local_date"), "tier": order.get("tier"),
            "destination": order.get("destination", "OFF_PROVIDER")}
    if order.get("retain_until") is not None:          # a 9016-9083 work order (tier model); 9084 orders have none
        base["retain_until"] = order["retain_until"]
    if order.get("attempt") is not None:               # 9084: attempt number of this local date
        base["attempt"] = order["attempt"]
    tools, meta, oname = {}, None, backup_object_name(st, run_id)
    try:
        rec = order.get("recipients") or {}
        # K2 recipients: the public keys of this job must be the ones the registry fingerprints (S4B-F24)
        if agecli.recipient_fingerprint(cfg.owner_recipient) != rec.get("owner_fingerprint_sha256") \
           or agecli.recipient_fingerprint(cfg.drill_recipient) != rec.get("drill_fingerprint_sha256"):
            raise JobFailed("RECIPIENT_FINGERPRINT")
        w = ctx.workdir
        dump, hdr, plain, arch = (os.path.join(w, n) for n in ("data.dump", "backup_header.json", "plain.tar", "archive.age"))
        # steps 1-3: bnx_backup on the direct endpoint; REPEATABLE READ READ ONLY; exported snapshot; header facts inside it
        with psycopg.connect(cfg.backup_dsn) as bk:
            bk.execute("begin isolation level repeatable read read only")
            snap = bk.execute("select pg_export_snapshot()").fetchone()[0]
            header = bk.execute("select bnx.bkp_header_facts()").fetchone()[0]
            originals = bk.execute("select bnx.bkp_originals()").fetchone()[0] or []          # 9084: same snapshot
            server = bk.execute("show server_version").fetchone()[0]
            tools["server"] = pgtools.version_text(server)
            if getattr(cfg, "backup_format", "pg_dump") == "copy":      # 9053 (OD-BKP-B): COPY format inside the same snapshot
                tools["format"] = copydump.FORMAT
                tools["client"] = "psycopg " + psycopg.__version__ + " libpq " + str(psycopg.pq.version())
                ctx.check_stop()
                wire = copydump.dump(bk, dump)["bytes"]
                lst, pg_restore = None, None
            else:
                mj = pgtools.select_dump(pgtools.major_of(server))
                if mj is None:
                    raise JobFailed(f"TOOL_MAJOR: no pg_dump >= {pgtools.major_of(server)}")
                pg_dump, pg_restore = pgtools.tool("pg_dump", mj), pgtools.tool("pg_restore", mj)
                tools["pg_dump"], tools["pg_restore"] = pgtools.version(pg_dump), pgtools.version(pg_restore)
                # step 4: one pg_dump in that snapshot, every registered schema, custom format, data only, single job
                ctx.run([pg_dump, "--dbname", cfg.backup_dsn, f"--snapshot={snap}", *order["pg_dump_args"], "-f", dump], "PG_DUMP")
                lst = ctx.run([pg_restore, "--list", dump], "PG_RESTORE_LIST")
                wire = ctx.run_count([pg_restore, "--data-only", "-f", "-", dump], "PG_RESTORE_SIZE")
            bk.rollback()                                   # step 6: the export transaction ends after every pg_dump exited
        dd = file_digests(dump)
        # step 7: backup_header.json
        hj = {"format": "bnx-backup-header/1", "run_id": run_id, "started_at": iso(st), "release": EXECUTOR_RELEASE,
              "instance": header.get("instance"), "config": header.get("config"), "tools": tools, "dump_sha256": dd["sha256"],
              "recipients": {k: rec.get(k) for k in ("owner_key_id", "owner_fingerprint_sha256", "drill_key_id", "drill_fingerprint_sha256")},
              "header_facts": header}
        with open(hdr, "w") as f:
            json.dump(hj, f, sort_keys=True, separators=(",", ":"))
        # 9084 (BR-BKP-3): originals vault, instance documents, rebuild configuration and the manifest of all of it
        keys = (rec.get("owner_key_id"), rec.get("drill_key_id"))
        pack = os.path.join(w, "pack")
        os.makedirs(pack, exist_ok=True)
        orig, _ = bkp.copy_originals(ctx, originals, keys, [cfg.owner_recipient, cfg.drill_recipient], w)
        docs, unsupported = bkp.collect_documents(ctx, getattr(cfg, "doc_folders", []) or [], pack)
        conf, conf_missing = bkp.collect_config(getattr(cfg, "config_paths", []) or [], getattr(cfg, "config_base", w), pack)
        mf = bkp.manifest(run_id, iso(st), header, dd["sha256"], sha256_file(hdr), tools.get("format") or "pg_dump-custom",
                          orig, docs, unsupported, conf, conf_missing, keys)
        mfp = os.path.join(w, "manifest.json")
        with open(mfp, "w") as f:
            json.dump(mf, f, sort_keys=True, separators=(",", ":"))
        extra = sorted((e["member"], os.path.join(pack, e["member"])) for e in docs + conf)
        _tar(plain, [("backup_header.json", hdr), ("data.dump", dump), ("manifest.json", mfp)] + extra)
        plain_sha = sha256_file(plain)
        # step 8: age to the K2 recipients; upload; re-download; decrypt with the drill identity; pg_restore --list; compare
        agecli.encrypt(plain, arch, [cfg.owner_recipient, cfg.drill_recipient])
        ad = file_digests(arch)
        ctx.check_stop()
        meta = ctx.vault.put_file(oname, arch)
        back, dec, vdir = os.path.join(w, "redownload.age"), os.path.join(w, "redownload.tar"), os.path.join(w, "verify")
        ctx.vault.get_file(oname, back)
        same = sha256_file(back) == ad["sha256"] and meta["sha256"] == ad["sha256"]
        agecli.decrypt(back, dec, cfg.drill_identity)
        os.makedirs(vdir, exist_ok=True)
        _untar(dec, vdir, ["backup_header.json", "data.dump", "manifest.json"])
        same = same and sha256_file(os.path.join(vdir, "manifest.json")) == sha256_file(mfp)
        list_ok = sha256_file(dec) == plain_sha and sha256_file(os.path.join(vdir, "data.dump")) == dd["sha256"]
        if tools.get("format") == copydump.FORMAT:      # 9053: the structural check of the decrypted copy stands for pg_restore --list
            try:
                list_ok = list_ok and copydump.check(os.path.join(vdir, "data.dump")) > 0
            except ValueError:
                list_ok = False
        else:
            list_ok = list_ok and ctx.run([pg_restore, "--list", os.path.join(vdir, "data.dump")], "PG_RESTORE_LIST").returncode == 0 \
                and lst.returncode == 0
        if not (same and list_ok):
            raise JobFailed("VERIFY")
        # 9084 (BR-BKP-4): access controls of the stored object are verified before it is published
        acc = ctx.vault.access(oname) if callable(getattr(ctx.vault, "access", None)) else {"ok": False, "reason": "NO_ACCESS_CHECK"}
        if not (acc.get("ok") is True and acc.get("owner_only") is True and acc.get("link_sharing") is False):
            raise JobFailed("ACCESS_NOT_OWNER_ONLY" if acc.get("reason") is None else "ACCESS_" + str(acc["reason"]))
        return "backup_recorded", {**base, "ended_at": iso(now()), "outcome": "VERIFIED",
            "object": {"generation": str(meta["generation"]), "remote_sha256": meta.get("sha256") or ad["sha256"]},
            "access": {k: acc[k] for k in ("ok", "owner_only", "link_sharing", "permissions") if k in acc},
            "manifest": bkp.summary(mf), "manifest_sha256": sha256_file(mfp),
            "sizes": {"compressed_kib": kib(ad["size"]), "wire_kib": kib(wire)},
            "dump_sha256": dd["sha256"], "plaintext_sha256": plain_sha, "header_sha256": sha256_file(hdr), "tools": tools,
            "verify": {"redownload_sha256_equal": same, ("copy_check_ok" if tools.get("format") == copydump.FORMAT else "pg_restore_list_ok"): list_ok,
                       "decrypted_with": rec.get("drill_key_id")},
            "recipients": hj["recipients"], "header": header}
    except (JobFailed, agecli.AgeError, bkp.BkpError, drive.DriveError, psycopg.Error, OSError) as e:
        if isinstance(e, drive.DriveError):     # 9084: a Drive refusal or throttling is a FAILED attempt (status and reason code)
            e = f"DRIVE_{e.status}_{e.reason}"
        elif not isinstance(e, (JobFailed, agecli.AgeError, bkp.BkpError)):
            e = type(e).__name__                # a driver or I/O error: the type only (messages can carry a DSN)
        _trash_quietly(ctx, oname, meta)        # 9084: never a second, unverified object beside the reference
        return "backup_recorded", {**base, "ended_at": iso(now()), "outcome": "FAILED", "failure_reason": str(e)[:200]}


# ---------------------------------------------------------------------------------------------------------------------
# RESTORE_DRILL (UA §9.3 step 9; Backup §7-§8). The database decides PASS; the job reports what it observed.
# ---------------------------------------------------------------------------------------------------------------------
def restore_drill(ctx, lease):
    order, cfg = lease.input or {}, ctx.config
    st = now()
    drill_id = str(uuid.uuid4())
    out = {"drill_id": drill_id, "backup_run_id": order.get("backup_run_id"), "kind": "DRILL", "target": "ISOLATED_DRILL",
           "decrypt_key_id": cfg.drill_key_id, "started_at": iso(st)}
    tools, restored, why, target_name, cleanup = {}, None, None, None, False
    try:
        if agecli.recipient_fingerprint(agecli.identity_recipient(cfg.drill_identity)) != order.get("drill_fingerprint_sha256"):
            raise JobFailed("DRILL_KEY_NOT_RECIPIENT")
        w = ctx.workdir
        arch, plain, xdir = os.path.join(w, "drill.age"), os.path.join(w, "drill.tar"), os.path.join(w, "drill")
        meta = ctx.vault.get_file(order["object_name"], arch)
        if str(meta.get("generation")) != str(order.get("object_generation")):
            raise JobFailed("OBJECT_GENERATION")
        agecli.decrypt(arch, plain, cfg.drill_identity)
        if sha256_file(plain) != order.get("plaintext_sha256"):
            raise JobFailed("PLAINTEXT_DIGEST")
        os.makedirs(xdir, exist_ok=True)
        _untar(plain, xdir, ["backup_header.json", "data.dump"])
        dump = os.path.join(xdir, "data.dump")
        if sha256_file(dump) != order.get("dump_sha256") or sha256_file(os.path.join(xdir, "backup_header.json")) != order.get("header_file_sha256"):
            raise JobFailed("FILE_DIGEST")
        is_copy = str(order.get("pg_dump_version") or "").startswith(copydump.FORMAT)     # 9053: copy/1 backups
        mj = None if is_copy else pgtools.select_restore(pgtools.major_of(order.get("pg_dump_version")) or 99)
        if mj is None and not is_copy:
            raise JobFailed("TOOL_MAJOR: no pg_restore for the dump")
        upto = max(m["version"] for m in order["migrations"])
        target_name = cfg.drill_prefix + drill_id.replace("-", "")[:16]
        ctx.check_stop()
        tgt = ctx.provisioner.create(target_name, upto)
        tools["server"] = pgtools.version_text(_server_version(tgt))
        before = restore.header_facts(tgt.dsn("bnx_backup"))
        if before["migrations"] != order["migrations"]:
            raise JobFailed("MIGRATIONS_MISMATCH")
        r = restore.load_copy(tgt, dump) if is_copy else restore.load_dump(tgt, dump, mj)
        tools["pg_restore"] = r["pg_restore"]
        pc = restore.post_checks(tgt)
        restored = restore.header_facts(tgt.dsn("bnx_backup"))
        mism = restore.header_compare(tgt.dsn("bnx_backup"), order["header_facts"], restored)
        why = restore.post_check_failure(pc)
        if why is None and mism:
            why = "HEADER_MISMATCH:" + ",".join(mism[:5])
    except (JobFailed, agecli.AgeError, restore.RestoreError) as e:
        why = str(e)[:120]
    except (psycopg.Error, OSError) as e:
        why = type(e).__name__
    finally:
        if target_name:
            try:
                cleanup = ctx.provisioner.drop(target_name)
            except Exception:                 # noqa: BLE001 - reported as cleanup_verified = false
                cleanup = False
        else:
            cleanup = True                    # no target was created: nothing to clean up
    out.update({"ended_at": iso(now()), "outcome": "FAIL" if why else "PASS", "cleanup_verified": cleanup, "tools": tools})
    if restored is not None:
        out["restored_header"] = restored
    if why:
        out["failure_reason"] = why
    return "restore_drill_recorded", out


def _server_version(tgt):
    with psycopg.connect(tgt.dsn("bnx_backup")) as cx:
        return cx.execute("show server_version").fetchone()[0]


# ---------------------------------------------------------------------------------------------------------------------
# EVIDENCE_VERIFY (Backup §9; R-09): re-hash the R2 copy of each evidence object the work order names
# ---------------------------------------------------------------------------------------------------------------------
def evidence_verify(ctx, lease):
    order = lease.input or {}
    st, items, missing = now(), [], []
    for it in order.get("items", []):
        ctx.check_stop()
        p = os.path.join(ctx.workdir, "ev.bin")
        try:
            ctx.evidence.get_file(it["r2_key"], p)
        except Exception:                     # noqa: BLE001 - a missing copy is logged; the payload has no field for it (L-CORE8-6)
            missing.append(it["evidence_object_id"]); continue
        items.append({"evidence_object_id": it["evidence_object_id"], "copy": it.get("copy", "R2"), "observed_sha256": sha256_file(p)})
        os.remove(p)
    ctx.log("evidence_verify", checked=len(items), missing=len(missing))
    if not items:
        raise JobFailed("NO_ITEMS" if not missing else "ALL_COPIES_MISSING")
    return "backup_recorded", {"items": items, "started_at": iso(st), "ended_at": iso(now())}


# ---------------------------------------------------------------------------------------------------------------------
# BACKUP_MAINT (9084): superseded backup objects to the Drive trash (Owner 2026-12-17); Neon application copies at 0 or 1
# ---------------------------------------------------------------------------------------------------------------------
def backup_maint(ctx, lease):
    order = lease.input or {}
    st = now()
    if not (order.get("trash") or (order.get("neon") or {}).get("create") or (order.get("neon") or {}).get("delete")
            or getattr(ctx, "neon", None)):
        raise JobFailed("NOTHING_TO_DO")
    trash, neon = bkp.maint(ctx, order)
    if not trash and not neon:
        raise JobFailed("NOTHING_TO_DO")
    ctx.log("backup_maint", trashed=sum(1 for t in trash if t["result"] == "TRASHED"), neon=len(neon))
    return "backup_recorded", {"started_at": iso(st), "ended_at": iso(now()), "trash": trash, "neon": neon}


# ---------------------------------------------------------------------------------------------------------------------
# BACKUP_COPY (9095): the verified reference and its originals, byte for byte, on the second Drive; older copies there to the trash
# ---------------------------------------------------------------------------------------------------------------------
def backup_copy(ctx, lease):
    order = lease.input or {}
    if not (order.get("trash") or order.get("copy")):
        raise JobFailed("NOTHING_TO_DO")
    if getattr(ctx, "vault2", None) is None:
        raise JobFailed("NO_SECOND_DRIVE")
    st = now()
    trash, copy = bkp.second(ctx, order)
    ctx.log("backup_copy", trashed=sum(1 for t in trash if t["result"] == "TRASHED"), result=(copy or {}).get("result"),
            reason=(copy or {}).get("reason"), originals=(copy or {}).get("originals"))
    return "backup_recorded", {"started_at": iso(st), "ended_at": iso(now()), "trash": trash, "copy": copy}


def logo_archive(ctx, lease):
    """WP12 (9085): copy one Owner-uploaded header logo into the instance "logos" Drive folder. The work order carries the
    image (at most 1 MiB, type decided by content in the Core); the Core binds the Drive copy only when Drive's SHA-256 equals
    the stored one (bnx.wrk_logo_archived)."""
    order = lease.input or {}
    logo = order.get("logo")
    if not logo:
        raise JobFailed("NO_ITEMS")
    st = now()
    base = {"logo_id": logo["logo_id"], "started_at": iso(st)}
    store = getattr(ctx, "logos", None)
    if store is None:
        raise JobFailed("NO_LOGO_FOLDER")
    import base64
    data = base64.b64decode(logo["content_base64"], validate=True)
    if hashlib.sha256(data).hexdigest() != logo["sha256"] or len(data) != logo["size_bytes"]:
        return "backup_recorded", {**base, "result": "COPY_FAILED", "reason": "WORK_ORDER_DIGEST", "ended_at": iso(now())}
    ctx.check_stop()
    src = os.path.join(ctx.workdir or ctx.config.scratch or "/tmp", "logo-" + logo["sha256"][:16])
    with open(src, "wb") as f:
        f.write(data)
    try:
        meta = store.put_file(logo["object_name"], src)
    except Exception as e:                      # noqa: BLE001 - a Drive refusal is the job's result, not a crash
        ctx.log("logo_archive_failed", logo_id=logo["logo_id"], error=type(e).__name__)
        return "backup_recorded", {**base, "result": "COPY_FAILED", "reason": "DRIVE_" + type(e).__name__.upper()[:40],
                                   "ended_at": iso(now())}
    finally:
        try:
            os.remove(src)
        except OSError:
            pass
    ctx.log("logo_archived", logo_id=logo["logo_id"], drive_sha256_matches=meta.get("sha256") == logo["sha256"])
    return "backup_recorded", {**base, "result": "COPIED", "drive_file_id": meta["generation"], "drive_sha256": meta.get("sha256"),
                               "ended_at": iso(now())}


def oplog_append(ctx, lease):
    """WP13 (9087; BR-BKP-4, BR-AI-7): append the pending job result lines (backup runs, restore drills) to their month Docs of
    the operating log. One result per line; the Core binds APPENDED and PRESENT lines once and keeps FAILED ones pending."""
    order = lease.input or {}
    lines = order.get("lines") or []
    if not lines:
        raise JobFailed("NOTHING_TO_DO")
    docs = getattr(ctx, "oplog", None)
    if docs is None:
        raise JobFailed("NO_OPLOG_FOLDER")
    st = now()
    res = oplog.append_lines(docs, lines, log=ctx.log)
    ctx.log("oplog_append", **{k.lower(): sum(1 for r in res if r["result"] == k) for k in ("APPENDED", "PRESENT", "FAILED")})
    return "backup_recorded", {"started_at": iso(st), "ended_at": iso(now()), "lines": res}


JOBS = {"REPORT_RENDER": report_render, "BACKUP": backup, "RESTORE_DRILL": restore_drill, "EVIDENCE_VERIFY": evidence_verify,
        "BACKUP_MAINT": backup_maint, "LOGO_ARCHIVE": logo_archive, "OPLOG_APPEND": oplog_append,
        "BACKUP_COPY": backup_copy}

from . import docjobs, intjobs  # noqa: E402  (DOC-2 document pipeline; INT-2 shared index)
JOBS.update(docjobs.JOBS)
JOBS.update(intjobs.JOBS)

