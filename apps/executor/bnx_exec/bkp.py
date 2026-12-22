# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP11 backup content beyond the database dump (9084; BR V2.1 §3.11, BR-BKP-3, BR-BKP-4).

A latest-only backup artifact (``bnx-vault-backups/<UTC yyyy/mm>/<run_id>.age``, age to the K2 Owner and drill recipients) is a
deterministic tar of:

* ``backup_header.json`` and ``data.dump`` (unchanged from 9016/9053);
* ``manifest.json`` (format ``bnx-backup-manifest/1``): the database member, every original, every document and every
  configuration file with its SHA-256, and the K2 key ids that can open the artifact and the originals;
* ``docs/<kind>/<file id><ext>``: the instance documents of the configured Drive folders (runtime instructions, Tax Knowledge,
  operating log, logos, the operational index, the AI-ENTRY instance file). A Google Doc or Slides file is its plain-text export
  and a Google Sheet its CSV export, each with the Drive revision id (BR-GEN-8); other files are their bytes;
* ``config/<path>``: the rebuild configuration of the repository the job runs from (release manifest, skills).

Original bytes are not inside the artifact: each original (``bnx.bkp_originals()``, read inside the snapshot of the dump) is
copied once into the originals vault as ``bnx-vault-originals/<owner key>+<drill key>/<sha256>.age`` (age to the same K2 keys),
re-downloaded, decrypted with the drill identity and compared before it counts. It is content-addressed, so a day without new
originals uploads nothing, and it never depends on the intake folder (independently recoverable, BR-BKP-3). After a K2 key
change the originals are copied again under the new key pair; the older copies stay until an Owner-approved cleanup (WP11 open
item). The manifest of the reference names the key pairs, so those keys are never pruned while it is the reference (9084).

Nothing here sends original bytes, document text or file names to the database: the staging payload carries counts and key ids;
the manifest travels encrypted. ``restore_artifact`` is the independent restore (no source database, no PITR).
"""
import json
import os
import shutil
import tarfile
import time

from . import agecli
from .drive import DriveError
from .hashing import file_digests, sha256_file

MANIFEST_FORMAT = "bnx-backup-manifest/1"
BACKUPS_PREFIX = "bnx-vault-backups/"
ORIGINALS_PREFIX = "bnx-vault-originals/"
DOC_KINDS = ("instance", "runtime_instructions", "tax_knowledge", "operating_log", "logos", "index", "reports", "other")


class BkpError(Exception):
    pass


def originals_name(keys, sha):
    return f"{ORIGINALS_PREFIX}{keys[0]}+{keys[1]}/{sha}.age"


def _has(store, method):
    return callable(getattr(store, method, None))


def parse_folders(spec):
    """'kind:folderId;kind:folderId' -> [(kind, folder id)]; unknown kinds are refused (configuration error)"""
    out = []
    for part in (spec or "").replace(",", ";").split(";"):
        part = part.strip()
        if not part:
            continue
        kind, _, fid = part.partition(":")
        if kind not in DOC_KINDS or not fid:
            raise BkpError("DOC_FOLDER_CONFIG")
        out.append((kind, fid))
    return out


# ---------------------------------------------------------------------------------------------------------------------
# originals vault
# ---------------------------------------------------------------------------------------------------------------------
def copy_originals(ctx, items, keys, recipients, workdir):
    """-> (manifest entries, counts). An original that cannot be copied is listed as missing with a reason code; the run still
    publishes (the database and the other originals are recoverable) and the promoter raises BACKUP_ORIGINALS_INCOMPLETE."""
    out, counts = [], {"originals": len(items), "originals_new": 0, "originals_missing": 0}
    vault, src = ctx.vault, getattr(ctx, "originals", None)
    for it in items:
        ctx.check_stop()
        sha, name = it["file_sha256"], originals_name(keys, it["file_sha256"])
        e = {"sha256": sha, "size_bytes": it.get("size_bytes"), "media_type": it.get("media_type"), "object": name, "keys": list(keys)}
        tmp = [os.path.join(workdir, "orig." + x) for x in ("bin", "age", "back", "dec")]
        try:
            if _has(vault, "exists") and vault.exists(name):
                meta = vault.stat(name)
                e.update(state="present", object_sha256=meta.get("sha256"), generation=str(meta.get("generation")))
            else:
                if src is None:
                    raise BkpError("NO_ORIGINALS_SOURCE")
                src.fetch_original(it["drive_file_id"], tmp[0])
                if sha256_file(tmp[0]) != sha:
                    raise BkpError("ORIGINAL_CHANGED")
                agecli.encrypt(tmp[0], tmp[1], recipients)
                enc_sha = sha256_file(tmp[1])
                meta = vault.put_file(name, tmp[1])
                vault.get_file(name, tmp[2])
                agecli.decrypt(tmp[2], tmp[3], ctx.config.drill_identity)
                if sha256_file(tmp[2]) != enc_sha or sha256_file(tmp[3]) != sha or (meta.get("sha256") or enc_sha) != enc_sha:
                    raise BkpError("ORIGINAL_VERIFY")
                e.update(state="new", object_sha256=enc_sha, generation=str(meta.get("generation")))
                counts["originals_new"] += 1
        except BkpError as x:
            e.update(state="missing", reason=str(x)); counts["originals_missing"] += 1
        except Exception as x:                  # noqa: BLE001 - provider or I/O failure: the type only
            e.update(state="missing", reason=type(x).__name__[:40]); counts["originals_missing"] += 1
        finally:
            for p in tmp:
                if os.path.exists(p):
                    os.remove(p)
        out.append(e)
    return out, counts


# ---------------------------------------------------------------------------------------------------------------------
# documents and configuration
# ---------------------------------------------------------------------------------------------------------------------
def collect_documents(ctx, folders, root):
    """-> (entries, unsupported); files land under root/docs/<kind>/"""
    entries, unsupported, src = [], [], getattr(ctx, "documents", None)
    if folders and src is None:
        raise BkpError("NO_DOCUMENT_SOURCE")
    for kind, folder in folders:
        for f in src.documents(folder):
            ctx.check_stop()
            tmp = os.path.join(root, ".doc.tmp")
            r = src.fetch_document(f, tmp)
            if r is None:
                unsupported.append({"kind": kind, "file_id": f["id"], "mime": f.get("mimeType")})
                continue
            export, rev, ext = r
            member = f"docs/{kind}/{f['id']}{ext}"
            dst = os.path.join(root, member)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            os.replace(tmp, dst)
            d = file_digests(dst)
            entries.append({"kind": kind, "file_id": f["id"], "name": f.get("name"), "mime": f.get("mimeType"),
                            "export": export or None, "revision_id": rev, "member": member, "sha256": d["sha256"], "size": d["size"]})
    return entries, unsupported


def collect_config(paths, base, root):
    """files of the rebuild configuration (relative to base) -> entries; files land under root/config/"""
    entries, missing = [], []
    for rel in paths:
        src = os.path.normpath(os.path.join(base, rel))
        if not src.startswith(os.path.abspath(base)) or not os.path.exists(src):
            missing.append(rel); continue
        files = [src] if os.path.isfile(src) else sorted(
            os.path.join(d, f) for d, ds, fs in os.walk(src) for f in fs if not f.startswith(".") and "/." not in d[len(src):])
        for p in files:
            r = os.path.relpath(p, base).replace(os.sep, "/")
            member = "config/" + r
            dst = os.path.join(root, member)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copyfile(p, dst)
            d = file_digests(dst)
            entries.append({"member": member, "sha256": d["sha256"], "size": d["size"]})
    return entries, missing


def manifest(run_id, started_at, header, dump_sha, header_sha, db_format, originals, documents, unsupported, config, config_missing, keys):
    return {"format": MANIFEST_FORMAT, "run_id": run_id, "started_at": started_at, "instance": header.get("instance"),
            "database": {"member": "data.dump", "sha256": dump_sha, "format": db_format},
            "header": {"member": "backup_header.json", "sha256": header_sha},
            "originals": originals, "documents": documents, "documents_unsupported": unsupported,
            "config": config, "config_missing": config_missing, "keys": list(keys)}


def summary(m):
    """the part of the manifest the database keeps (counts and key ids; no names, no hashes of content)"""
    o = m["originals"]
    return {"format": m["format"],
            "counts": {"originals": len(o), "originals_new": sum(1 for x in o if x.get("state") == "new"),
                       "originals_missing": sum(1 for x in o if x.get("state") == "missing"),
                       "documents": len(m["documents"]), "documents_unsupported": len(m["documents_unsupported"]),
                       "config": len(m["config"]), "config_missing": len(m["config_missing"])},
            "keys": sorted({k for x in o for k in x.get("keys", [])} | set(m["keys"]))}


# ---------------------------------------------------------------------------------------------------------------------
# archive members
# ---------------------------------------------------------------------------------------------------------------------
def member_ok(n):
    if not n or n.startswith("/") or "\\" in n or ".." in n.split("/"):
        return False
    return n in ("backup_header.json", "data.dump", "manifest.json") or n.startswith(("docs/", "config/"))


def untar(src, dst_dir, required, extra=False):
    """members must include every required name; any other member must be manifest.json, docs/* or config/* (regular files);
    required members are extracted, the others only with extra=True. Returns the sorted member names."""
    with tarfile.open(src) as t:
        ms = t.getmembers()
        names = sorted(m.name for m in ms)
        if not set(required) <= set(names) or len(names) != len(set(names)) or any(not m.isfile() or not member_ok(m.name) for m in ms):
            raise BkpError("ARCHIVE_MEMBERS")
        for m in ms:
            if m.name in required or extra:
                dst = os.path.join(dst_dir, m.name)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                with t.extractfile(m) as fi, open(dst, "wb") as fo:
                    shutil.copyfileobj(fi, fo, 1 << 20)
    return names


# ---------------------------------------------------------------------------------------------------------------------
# BACKUP_MAINT (9084): superseded objects to the trash (Owner 2026-12-17); Neon copies at 0 (NATIVE_ONLY) or 1 (MANAGED)
# ---------------------------------------------------------------------------------------------------------------------
def why(e):
    """a reason code of a failure: our own code, Drive's status and reason, or the type (never a message, a name or a path)"""
    if isinstance(e, BkpError):
        return str(e)[:60]
    if isinstance(e, DriveError):
        return f"DRIVE_{e.status}_{e.reason}"[:60]
    return type(e).__name__[:60]


def trash_objects(ctx, vault, due):
    from .store import ObjectMissing
    out = []
    for t in due or []:
        ctx.check_stop()
        try:
            vault.trash(t["object_name"], t.get("object_generation"))
            out.append({"run_id": t["run_id"], "result": "TRASHED"})
        except ObjectMissing:
            out.append({"run_id": t["run_id"], "result": "TRASHED", "reason": "ABSENT"})       # already gone from the vault
        except Exception as e:                  # noqa: BLE001 - reported per object
            out.append({"run_id": t["run_id"], "result": "TRASH_FAILED", "reason": why(e)})
    return out


def maint(ctx, order):
    trash, neon = trash_objects(ctx, ctx.vault, order.get("trash")), []
    nn, client = order.get("neon") or {}, getattr(ctx, "neon", None)
    ref, keep = nn.get("reference") or {}, nn.get("keep")
    if client is None:
        if nn.get("create"):
            neon.append({"op": "CREATE_FAILED", "snapshot_ref": "none", "run_id": ref.get("run_id"), "reason": "NO_NEON_API_KEY"})
        for sid in nn.get("delete") or []:
            neon.append({"op": "DELETE_FAILED", "snapshot_ref": sid, "reason": "NO_NEON_API_KEY"})
        return trash, neon
    try:
        live = [s["id"] for s in client.list(nn.get("name_prefix") or "bnx-app-")]
    except Exception as e:                      # noqa: BLE001
        live = []
        neon.append({"op": "DELETE_FAILED", "snapshot_ref": "list", "reason": "LIST_" + type(e).__name__[:50]})
    doomed = sorted((set(nn.get("delete") or []) | set(live)) - ({keep} if keep else set()))
    for sid in doomed:                          # delete first: Neon Free keeps one manual snapshot
        try:
            client.delete(sid); neon.append({"op": "DELETED", "snapshot_ref": sid})
        except Exception as e:                  # noqa: BLE001
            neon.append({"op": "DELETE_FAILED", "snapshot_ref": sid, "reason": type(e).__name__[:60]})
    if nn.get("create") and ref.get("run_id"):
        try:
            sid = client.create("bnx-app-" + ref["run_id"], ref.get("started_at"))
            if not sid:
                raise BkpError("NO_SNAPSHOT_ID")
            neon.append({"op": "CREATED", "snapshot_ref": sid, "run_id": ref["run_id"]})
        except Exception as e:                  # noqa: BLE001
            neon.append({"op": "CREATE_FAILED", "snapshot_ref": "none", "run_id": ref["run_id"], "reason": type(e).__name__[:60]})
    return trash, neon


# ---------------------------------------------------------------------------------------------------------------------
# BACKUP_COPY (9095): the second Drive. The first Drive's backup never waits for it and never fails because of it.
# ---------------------------------------------------------------------------------------------------------------------
COPY_BUDGET_S = 600                             # after this the remaining originals wait for the next firing (the lease lasts 20 min)


def second(ctx, order):
    """-> (trash results, copy result or None). Nothing is written before the second vault folder is known to be reachable by its
    owner only and to belong to another account than the first Drive's."""
    c = order.get("copy")
    try:
        owner = ctx.vault2.folder_owner()
        if owner is None:
            raise BkpError("SECOND_NOT_OWNER_ONLY")
        if _has(ctx.vault, "folder_owner") and ctx.vault.folder_owner() == owner:
            raise BkpError("SECOND_SAME_ACCOUNT")
    except Exception as e:                      # noqa: BLE001 - the result of the job, not a crash
        return ([{"run_id": t["run_id"], "result": "TRASH_FAILED", "reason": why(e)} for t in order.get("trash") or []],
                c and {"run_id": c["run_id"], "result": "COPY_FAILED", "reason": why(e)})
    trash = trash_objects(ctx, ctx.vault2, order.get("trash"))
    if not c:
        return trash, None
    try:
        return trash, {"run_id": c["run_id"], **_copy(ctx, c)}
    except Exception as e:                      # noqa: BLE001
        ctx.check_stop()                        # a terminated job reports nothing: its lease expires and the next firing repeats it
        return trash, {"run_id": c["run_id"], "result": "COPY_FAILED", "reason": why(e)}


def _copy(ctx, c):
    v2, w, name, t0 = ctx.vault2, ctx.workdir, c["object_name"], time.monotonic()
    try:
        _, m, _, _ = open_artifact(ctx.vault, name, ctx.config.drill_identity, w, c["object_sha256"])
    except BkpError as e:                       # CORRUPT_ARTIFACT: digest -> FIRST_DIGEST
        raise BkpError("FIRST_" + str(e).split(": ")[-1].upper().replace(" ", "_")) from None
    if m is None or m["run_id"] != c["run_id"]:
        raise BkpError("FIRST_MANIFEST")
    listed = [e for e in m["originals"] if e.get("state") != "missing"]
    n, have = {"listed": len(listed), "present": 0, "copied": 0, "missing": 0}, v2.stats(ORIGINALS_PREFIX)
    for e in listed:
        ctx.check_stop()
        if n["copied"] and time.monotonic() - t0 >= COPY_BUDGET_S:
            return {"result": "COPY_PENDING"}   # what is already there counts as present at the next firing
        n[_mirror_original(ctx, e, have.get(e["object"]), w)] += 1
    ctx.check_stop()
    meta = _put_verified(v2, name, os.path.join(w, "artifact.age"), w)
    acc = v2.access(name)
    if not acc["ok"]:
        _discard(v2, name, meta["generation"])
        raise BkpError("SECOND_ACCESS")
    return {"result": "COPIED", "object": {"generation": str(meta["generation"]), "remote_sha256": c["object_sha256"]}, "access": acc,
            "redownload_sha256_equal": True, "originals": n}


def _mirror_original(ctx, e, cur, workdir):
    """one encrypted original of the manifest on the second Drive -> present, copied or missing. The proof is the decryption to the
    original's own SHA-256, so a good copy under the same key is kept even when the first Drive holds other ciphertext, and a
    damaged original is never written. A provider failure raises: the next firing continues."""
    from .store import ObjectMissing
    enc, plain = os.path.join(workdir, "second.age"), os.path.join(workdir, "second.dec")

    def opens(vault):
        try:
            vault.get_file(e["object"], enc)
            agecli.decrypt(enc, plain, ctx.config.drill_identity)
            return sha256_file(plain) == e["sha256"]
        except (ObjectMissing, agecli.AgeError):
            return False
        finally:
            if os.path.exists(plain):
                os.remove(plain)
    if cur and ((cur["sha256"] and cur["sha256"] == e.get("object_sha256")) or opens(ctx.vault2)):
        return "present"
    if not opens(ctx.vault):
        return "missing"
    _put_verified(ctx.vault2, e["object"], enc, workdir)
    return "copied"


def _put_verified(vault, name, src, workdir):
    """upload, download again and compare; another object under the name is not ours to keep and goes to the trash first"""
    from .store import ObjectExists
    try:
        meta = vault.put_file(name, src)
    except ObjectExists:
        vault.trash(name, vault.stat(name)["generation"])
        meta = vault.put_file(name, src)
    back = os.path.join(workdir, "second.back")
    vault.get_file(name, back, meta["generation"])
    if sha256_file(back) != sha256_file(src):
        _discard(vault, name, meta["generation"])
        raise BkpError("SECOND_VERIFY")
    os.remove(back)
    return meta


def _discard(vault, name, generation):
    try:
        vault.trash(name, generation)
    except Exception:                           # noqa: BLE001 - best effort; the same name is replaced by the next attempt
        pass


# ---------------------------------------------------------------------------------------------------------------------
# independent restore (BR-BKP-3, AT-BR-S12; BR-INST-1)
# ---------------------------------------------------------------------------------------------------------------------
def latest_object(vault):
    """the newest backup object in the vault (latest-only: normally the only one besides objects of the earlier tiers)"""
    names = [n for n in vault.list_names(BACKUPS_PREFIX) if n.endswith(".age")]
    if not names:
        raise BkpError("NO_BACKUP_OBJECT")
    return max(names, key=lambda n: (str(vault.stat(n).get("created") or ""), n))


def open_artifact(vault, name, identity, workdir, expect_sha256=None):
    """download, check the provider digest and an expected digest, decrypt, untar everything, check the manifest -> (dir, manifest, header)"""
    arch, plain, xdir = (os.path.join(workdir, n) for n in ("artifact.age", "artifact.tar", "artifact"))
    meta = vault.get_file(name, arch)
    got = sha256_file(arch)
    if (meta.get("sha256") and meta["sha256"] != got) or (expect_sha256 and expect_sha256 != got):
        raise BkpError("CORRUPT_ARTIFACT: digest")
    try:
        agecli.decrypt(arch, plain, identity)
    except agecli.AgeError:
        raise BkpError("DECRYPT_FAILED") from None          # a wrong key and a tampered file look the same here
    os.makedirs(xdir, exist_ok=True)
    try:
        names = untar(plain, xdir, ["backup_header.json", "data.dump"], extra=True)
    except (tarfile.TarError, BkpError):
        raise BkpError("CORRUPT_ARTIFACT: members") from None
    header = json.load(open(os.path.join(xdir, "backup_header.json")))
    if header.get("dump_sha256") != sha256_file(os.path.join(xdir, "data.dump")):
        raise BkpError("CORRUPT_ARTIFACT: dump digest")
    m = None
    if "manifest.json" in names:
        m = json.load(open(os.path.join(xdir, "manifest.json")))
        if m.get("format") != MANIFEST_FORMAT or m.get("run_id") != header.get("run_id") \
           or m["database"]["sha256"] != header.get("dump_sha256") \
           or m["header"]["sha256"] != sha256_file(os.path.join(xdir, "backup_header.json")):
            raise BkpError("CORRUPT_ARTIFACT: manifest")
        listed = {e["member"]: e["sha256"] for e in m.get("documents", []) + m.get("config", [])}
        extra = {n for n in names if n.startswith(("docs/", "config/"))}
        if set(listed) != extra or any(sha256_file(os.path.join(xdir, k)) != v for k, v in listed.items()):
            raise BkpError("CORRUPT_ARTIFACT: manifest members")
    return xdir, m, header, {"object": name, "generation": meta.get("generation"), "object_sha256": got, "members": len(names)}


def restore_originals(vault, m, identity, out_dir, workdir):
    """every original of the manifest from the originals vault, decrypted and compared with its SHA-256"""
    os.makedirs(out_dir, exist_ok=True)
    res = {"restored": 0, "listed_missing": 0, "failed": []}
    for e in (m or {}).get("originals", []):
        if e.get("state") == "missing":
            res["listed_missing"] += 1; continue
        enc, dst = os.path.join(workdir, "o.age"), os.path.join(out_dir, e["sha256"])
        try:
            vault.get_file(e["object"], enc)
            agecli.decrypt(enc, dst, identity)
            if sha256_file(dst) != e["sha256"]:
                raise BkpError("ORIGINAL_DIGEST")
            res["restored"] += 1
        except Exception as x:                  # noqa: BLE001
            res["failed"].append({"sha256": e["sha256"], "reason": (str(x) if isinstance(x, BkpError) else type(x).__name__)[:60]})
            if os.path.exists(dst):
                os.remove(dst)
        finally:
            if os.path.exists(enc):
                os.remove(enc)
    return res


def restore_into(vault, name, identity, provisioner, target_name, out_dir, workdir, expect_instance=None, expect_sha256=None, log=None):
    """Independent restore of one artifact into a NEW database (BR-BKP-3; BR-INST-1): no source database, no PITR.
    Refused: a corrupt or undecryptable artifact, an instance other than the expected one, a target database that exists
    (WRONG_INSTANCE when it belongs to another instance, TARGET_EXISTS otherwise), a target server of an older major than the
    source server (TARGET_MAJOR_OLDER: PostgreSQL does not support loading a dump into an older major; a 17 dump sets
    transaction_timeout, unknown to 16). Restoring as a new instance (a new instance identity) is not offered (WP11 open item).
    Returns a report; raises BkpError with the refusal code."""
    import psycopg
    from . import copydump, pgtools, restore
    log = log or (lambda **kw: None)
    xdir, m, header, art = open_artifact(vault, name, identity, workdir, expect_sha256)
    inst = header.get("instance") or {}
    if expect_instance and expect_instance not in (inst.get("instance_uid"), inst.get("project_id")):
        raise BkpError("WRONG_INSTANCE: artifact")
    with provisioner._admin() as cx:
        exists = cx.execute("select count(*) from pg_database where datname = %s", (target_name,)).fetchone()[0] > 0
        target_major = int(cx.execute("show server_version_num").fetchone()[0]) // 10000
    if exists:
        try:
            with psycopg.connect(restore.Target(provisioner.conninfo, target_name).dsn(provisioner.admin)) as cx:
                cur = cx.execute("select jsonb_build_object('project_id', project_id, 'instance_uid', instance_uid, 'origin', origin) "
                                 "from bnx.instance_identity").fetchone()
        except psycopg.Error:
            cur = None
        if cur and cur[0] and cur[0].get("instance_uid") != inst.get("instance_uid"):
            raise BkpError("WRONG_INSTANCE: target")
        raise BkpError("TARGET_EXISTS")
    source_major = pgtools.major_of((header.get("tools") or {}).get("server"))
    if source_major and target_major < source_major:
        raise BkpError(f"TARGET_MAJOR_OLDER: {target_major} < {source_major}")
    facts = header["header_facts"]
    upto = max(x["version"] for x in facts["migrations"])
    is_copy = (header.get("tools") or {}).get("format") == copydump.FORMAT
    created, ok = False, False
    try:
        tgt = provisioner.create(target_name, upto)
        created = True
        before = restore.header_facts(tgt.dsn("bnx_backup"))
        if before["migrations"] != facts["migrations"]:
            raise BkpError("MIGRATIONS_MISMATCH")
        if is_copy:
            r = restore.load_copy(tgt, os.path.join(xdir, "data.dump"))
        else:
            mj = pgtools.select_restore(pgtools.major_of((header.get("tools") or {}).get("pg_dump")) or 99)
            if mj is None:
                raise BkpError("TOOL_MAJOR")
            r = restore.load_dump(tgt, os.path.join(xdir, "data.dump"), mj)
        pc = restore.post_checks(tgt)
        got = restore.header_facts(tgt.dsn("bnx_backup"))
        mism = restore.header_compare(tgt.dsn("bnx_backup"), facts, got)
        bad = restore.post_check_failure(pc)
        if bad or mism:
            raise BkpError("POST_CHECK: " + ({"AUDIT_VERIFY": "audit", "FX_PROVENANCE": "fx_provenance"}[bad] if bad
                                             else ",".join(mism[:5])))
        orig = restore_originals(vault, m, identity, os.path.join(out_dir, "originals"), workdir)
        for sub in ("docs", "config"):
            if os.path.isdir(os.path.join(xdir, sub)):
                shutil.copytree(os.path.join(xdir, sub), os.path.join(out_dir, sub), dirs_exist_ok=True)
        if m:
            with open(os.path.join(out_dir, "manifest.json"), "w") as f:
                json.dump(m, f, indent=1, sort_keys=True)
        ok = not orig["failed"]
        rep = {"artifact": art, "target": target_name, "instance": inst, "migrations_upto": upto, "load": r, "post_checks": pc,
               "header_equal": True, "ledger_version": got.get("ledger_version"), "originals": orig,
               "documents": len((m or {}).get("documents", [])), "config": len((m or {}).get("config", [])),
               "complete": ok}
        log(event="restored", target=target_name, originals=orig["restored"])
        return rep
    except BaseException:
        if created:
            try:
                provisioner.drop(target_name)
            except Exception:                   # noqa: BLE001
                pass
        raise
