# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Document pipeline jobs (DOC-2; Addendum A1 Rev 1 §4-§5; UA V1.2 §10). Contracts: migrations 9011 (promoters
wrk_doc_discovered / wrk_doc_validated / wrk_doc_archived) and 9025 (DOC_PROCESS work order, due list).

DOC_DISCOVER  item "drive:<file_id>": stage the file's current identity (no bytes, no content). The file name is sent only
              when it holds no candidate (D-9011b-5). A repeat of a known revision is a no-op in the promoter.
DOC_PROCESS   item = discovery id; the lease input names the step:
              VALIDATE  fetch exactly the discovered revision, check its md5, scan it in the isolated validator (zone Z1),
                        stage the verdict only (sha256, rule codes, positional locators). The bytes are dropped.
              ARCHIVE   fetch the same revision again, write the Processed copy, read the copy back and re-hash it, stage
                        the hash, size and type. The database admits only if identity and hash are unchanged (DOC-SIN-12).

No document class is assigned: there is no classifier yet (L-13), so every verdict is class_uncertain and the Owner declares
(D-9011c-5). The Executor never opens a mailbox (BR-IN-6; migration 9086): a "mail:" discovery item and a MAIL_ATTACHMENT
discovery are refused by the database (JOB_RETIRED) and have no code path here. Nothing here logs a file name or content
(guard C3)."""
import hashlib

from . import doc_validator as V
from . import providers as P


class DocJobFailed(Exception):
    pass


def _failed(code):
    from .jobs import JobFailed
    return JobFailed(code)


def _fetch(ctx, inp):
    """the exact bytes of the discovered Drive revision, and the name for format detection"""
    if inp["source_kind"] == "DRIVE_INBOX":
        drv = P.drive(ctx.config)
        try:
            data = drv.fetch(inp["source_file_id"], inp["head_revision_id"])
        except P.ProviderError as e:
            raise _failed(str(e)) from None
        if hashlib.md5(data).hexdigest() != inp.get("md5"):    # noqa: S324 - comparison with the provider's checksum
            raise _failed("MD5_MISMATCH")
        head = drv.head(inp["source_file_id"]) or {}
        return data, head.get("name")
    raise _failed("SOURCE_KIND")


def doc_discover(ctx, lease):
    item = lease.item_id or ""
    if not item.startswith("drive:"):
        raise _failed("ITEM")
    drv = P.drive(ctx.config)
    ident = drv.head(item[len("drive:"):])
    if not ident:
        raise _failed("FILE_GONE")
    identity = {"source_kind": "DRIVE_INBOX", **{k: ident[k] for k in ("source_file_id", "head_revision_id", "md5", "size_bytes",
                                                                       "source_mtime")}}
    module = ident.get("module") or "FINANCE"
    return "doc_discovered", V.discovered_payload(identity, ident.get("name"), module, ident.get("period_key"))


def doc_process(ctx, lease):
    inp = lease.input or {}
    if inp.get("kind") != "DOC_PROCESS" or inp.get("discovery_id") != lease.item_id:
        raise _failed("WORK_ORDER")
    if inp.get("step") == "NONE":
        raise _failed("NOTHING_TO_DO")
    data, name = _fetch(ctx, inp)
    ctx.check_stop()
    if inp["step"] == "VALIDATE":
        return "doc_validated", V.validated_payload(inp["discovery_id"], data, name)
    if inp["step"] == "ARCHIVE":
        sha = hashlib.sha256(data).hexdigest()
        if sha != inp.get("scan_sha256"):
            # the bytes changed since the scan: stage them anyway; the gate returns the document to DISCOVERED (HASH_MISMATCH)
            ctx.log("doc_archive_hash_changed", discovery_id=inp["discovery_id"])
        identity = {k: inp.get(k) for k in ("source_file_id", "head_revision_id", "md5")}
        drv = P.drive(ctx.config)
        aid = drv.copy_to_processed(inp["source_file_id"], inp["head_revision_id"], data, name)
        back = drv.processed_bytes(aid)
        if hashlib.sha256(back).hexdigest() != sha:
            raise _failed("ARCHIVE_REHASH_MISMATCH")
        return "doc_archived", V.archived_payload(inp["discovery_id"], data, identity, aid, name)
    raise _failed("STEP")


def plan_discover(ctx):
    """items for DOC_DISCOVER: every file revision in the Inbox (the promoter ignores revisions it already knows)"""
    return ["drive:" + f["source_file_id"] for f in P.drive(ctx.config).list_inbox()]


JOBS = {"DOC_DISCOVER": doc_discover, "DOC_PROCESS": doc_process}
