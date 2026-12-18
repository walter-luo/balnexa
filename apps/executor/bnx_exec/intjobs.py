# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Intake jobs: shared-index consumer (INT-2). Contracts: migration 9010 (wrk_consume_shared_index), 9011 (index payloads
are masked at staging) and 9026 (work orders and due lists).

INDEX_CONSUME      item = source_id. Read the upstream index (adapter and location from the work order), keep the 15-column
                   contract, mark records whose File ID is readable in the instance's Drive as FILED_VERIFIED, mask candidates
                   (the database masks again) and stage index_consumed. Records are sent in Processed Date order and cut at the
                   staging size budget; the next run continues (the promoter dedupes record versions).
The Executor never opens a mailbox (BR-IN-6; migrations 9083 and 9086): the AI host reads mail with its own connector and
records the reads through cmd_mail_read_*. The former MAIL_MOVE (9083) and MAIL_EXACT_FETCH (9086, Owner decision 2026-12-17)
jobs are retired; the database refuses their leases (JOB_RETIRED).

Nothing here logs an address, subject, body or file name (guard C3)."""
import json

from . import providers as P
from . import sin_detector as S

BUDGET = 200_000            # bytes of JSON per index_consumed payload (stage_write refuses > 256 KiB)


def _failed(code):
    from .jobs import JobFailed
    return JobFailed(code)



def _location(ref, config):
    """resolve location_secret_ref. Mock: the last path segment names the mock index. Real: Secret Manager (M0-B)."""
    if getattr(config, "mock_root", None):
        return ref.rstrip("/").split("/")[-1]
    raise P.ProviderNotConfigured("index location: Secret Manager access is authorized at M0-B")


def index_consume(ctx, lease):
    inp = lease.input or {}
    if inp.get("kind") != "INDEX_CONSUME" or inp.get("source_id") != lease.item_id:
        raise _failed("WORK_ORDER")
    try:
        data = P.index(ctx.config).read(_location(inp["location_secret_ref"], ctx.config))
    except P.ProviderError as e:
        raise _failed(str(e)) from None
    header = data["header"]
    contract = list(inp.get("columns") or P.INDEX_COLUMNS)
    after = inp.get("max_processed_date_seen") or ""
    recs = [{k: (r.get(k) or "") for k in header} for r in data["records"]]
    recs.sort(key=lambda r: (r.get("Processed Date") or "", r.get("File ID") or "", r.get("Record Path") or ""))
    # records at or after the cursor date first, earlier ones afterwards (late corrections are still read)
    recs = [r for r in recs if (r.get("Processed Date") or "") >= after] + [r for r in recs if (r.get("Processed Date") or "") < after]
    drv = P.drive(ctx.config)
    avail = {}
    for r in recs:
        fid = r.get("File ID") or ""
        if fid and P._ID.match(fid) and drv.head(fid):
            avail[fid] = "FILED_VERIFIED"
    payload = {"source_id": inp["source_id"], "header": header, "records": [], "open_items": [{"key": str(o.get("key", ""))[:120]}
               for o in data.get("open_items", [])][:200], "availability": {}, "coverage": {}, "run_log": {"rows_read": len(recs)}}
    size = len(json.dumps(payload))
    for r in recs:
        add = len(json.dumps(r)) + 2
        if size + add > BUDGET:
            break
        payload["records"].append(r)
        size += add
        if r.get("File ID") in avail:
            payload["availability"][r["File ID"]] = "FILED_VERIFIED"
    sent = payload["records"]
    payload["coverage"] = {"records_sent": len(sent), "records_total": len(recs), "complete": len(sent) == len(recs),
                           "max_processed_date": max((r.get("Processed Date") or "" for r in sent), default="") or None,
                           "contract_ok": sorted(header) == sorted(contract)}
    return "index_consumed", S.mask_json(payload)


JOBS = {"INDEX_CONSUME": index_consume}     # 9083: no MAIL_MOVE; 9086: no MAIL_EXACT_FETCH (Balnexa never opens a mailbox)
