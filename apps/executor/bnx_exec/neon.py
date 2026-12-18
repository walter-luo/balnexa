# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Neon snapshot client for the MANAGED Neon mode of WP11 (BR-BKP-1: one latest verified application copy in Neon, or none).

Used only by BACKUP_MAINT and only when the regime's Neon mode is MANAGED and a Neon API key is configured. Snapshots that
Balnexa creates are named ``bnx-app-<run_id>``; maintenance keeps exactly the reference's and deletes every other snapshot with
that prefix (reconciliation against the provider: no extra Neon copies). In NATIVE_ONLY mode Balnexa holds no Neon API key and
creates no copy; if a key is configured it only deletes ``bnx-app-`` snapshots.

Endpoints (Neon API v2, docs checked 2026-12-17): POST /projects/{project}/branches/{branch}/snapshot (name, timestamp),
GET /projects/{project}/snapshots, DELETE /projects/{project}/snapshots/{id}. A snapshot can be taken of a root branch only;
Neon Free keeps one manual snapshot, so the old one is deleted before the new one is created there. The live provider case is
NOT_TESTED until the Owner authorizes a Neon API key; tests use tests/py/mock_drive.py (synthetic).
"""
import json
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://console.neon.tech/api/v2"
PREFIX = "bnx-app-"


class NeonError(Exception):
    def __init__(self, status, reason):
        super().__init__(f"{status} {reason}")
        self.status, self.reason = status, reason


class NeonClient:
    def __init__(self, api_key, project_id, branch_id, api=API, opener=None, retries=3, backoff=1.0, max_snapshots=1):
        self._key, self.project, self.branch, self.api = api_key, project_id, branch_id, api.rstrip("/")
        self._open = opener or urllib.request.urlopen
        self.retries, self.backoff, self.max_snapshots = retries, backoff, max_snapshots

    @classmethod
    def from_env(cls, env):
        k, p, b = env.get("BNX_NEON_API_KEY"), env.get("BNX_NEON_PROJECT_ID"), env.get("BNX_NEON_BRANCH_ID")
        if not (k and p and b):
            return None
        return cls(k, p, b, api=env.get("BNX_NEON_API", API), max_snapshots=int(env.get("BNX_NEON_MAX_SNAPSHOTS", "1")))

    def _call(self, method, path, query=None):
        u = self.api + path + ("?" + urllib.parse.urlencode(query) if query else "")
        for attempt in range(self.retries + 1):
            req = urllib.request.Request(u, method=method, headers={"authorization": "Bearer " + self._key, "accept": "application/json"},
                                         data=b"" if method == "POST" else None)
            try:
                with self._open(req, timeout=120) as r:
                    t = r.read()
                    return json.loads(t) if t else {}
            except urllib.error.HTTPError as e:
                if e.code in (429, 500, 502, 503, 504) and attempt < self.retries:
                    time.sleep(self.backoff * (2 ** attempt)); continue
                raise NeonError(e.code, "HTTP") from None
            except urllib.error.URLError:
                if attempt < self.retries:
                    time.sleep(self.backoff * (2 ** attempt)); continue
                raise NeonError(0, "NETWORK") from None

    def list(self, prefix=PREFIX):
        j = self._call("GET", f"/projects/{self.project}/snapshots")
        return [s for s in j.get("snapshots", []) if str(s.get("name", "")).startswith(prefix)]

    def create(self, name, timestamp=None):
        q = {"name": name}
        if timestamp:
            q["timestamp"] = timestamp
        j = self._call("POST", f"/projects/{self.project}/branches/{self.branch}/snapshot", q)
        return (j.get("snapshot") or {}).get("id")

    def delete(self, snapshot_id):
        self._call("DELETE", f"/projects/{self.project}/snapshots/{snapshot_id}")
        return True
