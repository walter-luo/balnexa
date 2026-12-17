# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""The AI-run Executor path (9053, OD-BKP-B; Owner 2026-11-23).

Without Google Cloud there is no Cloud Run job and no Google-signed job identity. The runtime AI runs the same job handlers
(``jobs.backup``, ``jobs.restore_drill``) from its own session and makes the Gateway's two database calls itself, as
``bnx_worker``: ``wrk_issue_exec_lease`` with the job identity ``ai-runtime`` and ``wrk_stage_completion``. The promoters of 9016
(as amended by 9053) remain the validators of record; nothing is posted.

``HandoffStore`` is the vault for this path. The AI moves the encrypted object to and from the household's Drive folder
``40-Exports`` with its Drive tools, which a Python process cannot call. ``put_file`` therefore writes the object to
``<root>/outbox/`` and waits until the AI has uploaded it and placed the re-downloaded copy in ``<root>/inbox/`` with a
sidecar ``<name>.gen`` holding the Drive generation (the upload time in microseconds, digits only, as the Worker's result
schema requires). ``get_file`` waits for ``<root>/inbox/<name>`` the same way. Only ciphertext passes through either folder.
WP11 (9084): ``access`` waits for ``<root>/inbox/<name>.access``, the AI's owner-only check of the uploaded object. The handoff
path has no trash (BACKUP_MAINT needs a vault with ``trash``) and no originals source.
"""
import json
import os
import shutil
import time

from . import gateway
from .hashing import file_digests

JOB_IDENTITY = {"sub": "ai-runtime", "email": "ai-runtime@balnexa.invalid", "azp": "claude"}   # exec_lease needs an e-mail form (9010)


class DbWorkerGateway:
    """lease and completion as bnx_worker (the calls the Gateway makes after it has pinned the job identity)"""
    def __init__(self, worker_dsn):
        self.dsn = worker_dsn

    def _call(self, sql, *args):
        import psycopg
        with psycopg.connect(self.dsn) as cx:
            try:
                return cx.execute(sql, args).fetchone()[0]
            except psycopg.Error as e:
                raise gateway.GatewayError(409, (e.diag.message_primary or "").split(":")[0] or "REFUSED") from None

    def lease(self, kind, item_id=None):
        r = self._call("select bnx.wrk_issue_exec_lease(%s::jsonb)", json.dumps({"job_kind": kind, "item_id": item_id, **JOB_IDENTITY}))
        return gateway.Lease(r["lease_id"], r["nonce"], r["expires_at"], r["job_kind"], item_id, r.get("input"))

    def complete(self, lease, stg_kind, payload):
        gateway.check_size(payload)
        return self._call("select bnx.wrk_stage_completion(%s, %s, %s::jsonb)", lease.nonce, stg_kind, json.dumps(payload))

    def promote(self, staging_id):
        return self._call("select bnx.wrk_promote_staged(%s::uuid)", str(staging_id))


def flat(name):
    """object name -> file name in the handoff folders ('bnx-vault-backups/2026/11/<run>.age' -> '<run>.age')"""
    return name.rsplit("/", 1)[-1]


class HandoffStore:
    def __init__(self, root, timeout=1800, poll=2.0, notify=None):
        self.root, self.timeout, self.poll = os.path.abspath(root), timeout, poll
        self.notify = notify or (lambda msg: None)
        for d in ("outbox", "inbox"):
            os.makedirs(os.path.join(self.root, d), exist_ok=True)

    def _wait(self, name):
        p, g = os.path.join(self.root, "inbox", flat(name)), os.path.join(self.root, "inbox", flat(name) + ".gen")
        end = time.time() + self.timeout
        while time.time() < end:
            if os.path.exists(p) and os.path.exists(g):
                return p, open(g).read().strip()
            time.sleep(self.poll)
        raise TimeoutError("HANDOFF_TIMEOUT")

    def put_file(self, name, src):
        out = os.path.join(self.root, "outbox", flat(name))
        shutil.copyfile(src, out)
        with open(out + ".name", "w") as f:
            f.write(name)
        self.notify({"handoff": "upload", "object": name, "file": out})
        p, gen = self._wait(name)
        if not gen.isdigit():
            raise ValueError("generation")
        # the digest is the uploaded object's as stored (re-downloaded), so that the job compares the upload with its archive
        return {"generation": gen, "sha256": file_digests(p)["sha256"], "size": os.path.getsize(p)}

    def access(self, name):
        """WP11 (9084): the AI checks the uploaded object's Drive permissions with its Drive tools and writes the result as
        inbox/<name>.access ({"ok", "owner_only", "link_sharing", "permissions"}); without it the check is not verified"""
        self.notify({"handoff": "access", "object": name})
        p = os.path.join(self.root, "inbox", flat(name) + ".access")
        end = time.time() + self.timeout
        while time.time() < end:
            if os.path.exists(p):
                try:
                    a = json.load(open(p))
                except ValueError:
                    return {"ok": False, "reason": "UNREADABLE"}
                return {k: a.get(k) for k in ("ok", "owner_only", "link_sharing", "permissions")}
            time.sleep(self.poll)
        return {"ok": False, "reason": "NO_ACCESS_CHECK"}

    def get_file(self, name, dst):
        self.notify({"handoff": "download", "object": name})
        p, gen = self._wait(name)
        shutil.copyfile(p, dst)
        return {"generation": gen, "sha256": file_digests(dst)["sha256"], "size": os.path.getsize(dst)}
