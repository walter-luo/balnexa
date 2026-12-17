# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Local mock of the Google Drive v3 subset and the Neon snapshot API that WP11 uses (synthetic data only; no real account).

Drive: POST /token (refresh-token grant), GET /drive/v3/files (q: ``name = '…'``, ``'…' in parents``, ``trashed = false``
joined by ``and``), GET /drive/v3/files/{id} (metadata; ``alt=media`` content), GET …/{id}/export (Google types: the stored
export text), GET …/{id}/revisions, GET …/{id}/permissions, POST /upload/drive/v3/files?uploadType=resumable + PUT to the
session URL, PATCH /drive/v3/files/{id} {"trashed": true}. Binary files get sha256Checksum and md5Checksum (Drive computes
them for stored files only, not for Google Docs). Faults: ``fail_next[(method, path_prefix)] = [status, …]`` answers the next
matching calls with those statuses (throttling 429, 5xx); ``share(file_id, type)`` adds a permission (link sharing).

Neon: GET/POST/DELETE /api/v2/projects/{p}/snapshots…, POST …/branches/{b}/snapshot?name&timestamp. ``max_snapshots``
mirrors the Free plan's one manual snapshot.
"""
import datetime as dt
import hashlib
import json
import re
import threading
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

GOOGLE = "application/vnd.google-apps."
FOLDER = GOOGLE + "folder"


def _now():
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


class MockGoogle:
    def __init__(self, owner="owner-perm"):
        self.files, self.uploads, self.lock = {}, {}, threading.Lock()
        self.owner = owner
        self.fail_next, self.calls = {}, []
        self.snapshots, self.max_snapshots, self.neon_calls = {}, 1, []
        self.token_refreshes = 0
        self.refresh_ok = True

    # ------------------------------------------------------------------ setup helpers (synthetic)
    def _id(self):
        return "f" + uuid.uuid4().hex[:20] + "_A-z"

    def folder(self, name, parent=None):
        fid = self._id()
        self.files[fid] = {"id": fid, "name": name, "mimeType": FOLDER, "parents": [parent] if parent else [], "trashed": False,
                           "createdTime": _now(), "perms": [{"id": self.owner, "type": "user", "role": "owner"}]}
        return fid

    def add(self, name, parent, content=b"", mime="application/octet-stream", export=None, revisions=("r1",)):
        fid = self._id()
        f = {"id": fid, "name": name, "mimeType": mime, "parents": [parent], "trashed": False, "createdTime": _now(),
             "modifiedTime": _now(), "revisions": list(revisions), "perms": [{"id": self.owner, "type": "user", "role": "owner"}]}
        if mime.startswith(GOOGLE):
            f["export"] = export if isinstance(export, (bytes, type(None))) else export.encode()
        else:
            f["content"] = content
        self.files[fid] = f
        return fid

    def share(self, fid, typ="anyone", role="reader"):
        self.files[fid]["perms"].append({"id": "p" + uuid.uuid4().hex[:8], "type": typ, "role": role})

    def delete_forever(self, fid):
        self.files.pop(fid, None)

    def meta(self, f):
        m = {k: f[k] for k in ("id", "name", "mimeType", "parents", "trashed", "createdTime") if k in f}
        if "content" in f:
            m.update(size=str(len(f["content"])), sha256Checksum=hashlib.sha256(f["content"]).hexdigest(),
                     md5Checksum=hashlib.md5(f["content"]).hexdigest(), headRevisionId=f["revisions"][-1])  # noqa: S324 - Drive's field
        if "modifiedTime" in f:
            m["modifiedTime"] = f["modifiedTime"]
        return m

    def by_name(self, name, parent=None, trashed=False):
        return [f for f in self.files.values() if f["name"] == name and (parent is None or parent in f["parents"]) and f["trashed"] == trashed]

    # ------------------------------------------------------------------ query
    def query(self, q):
        conds = [c.strip() for c in re.split(r"\s+and\s+", q)]
        out = []
        for f in self.files.values():
            ok = True
            for c in conds:
                m = re.fullmatch(r"name = '((?:[^'\\]|\\.)*)'", c)
                if m:
                    ok = ok and f["name"] == m.group(1).replace("\\'", "'").replace("\\\\", "\\"); continue
                m = re.fullmatch(r"'([^']+)' in parents", c)
                if m:
                    ok = ok and m.group(1) in f["parents"]; continue
                m = re.fullmatch(r"trashed = (true|false)", c)
                if m:
                    ok = ok and f["trashed"] == (m.group(1) == "true"); continue
                raise ValueError("unsupported q: " + c)
            if ok:
                out.append(f)
        return sorted(out, key=lambda f: f["id"])


def make_handler(g):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):            # noqa: D401 - quiet
            pass

        def _send(self, status, body=b"", ctype="application/json", headers=None):
            if isinstance(body, (dict, list)):
                body = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("content-type", ctype)
            self.send_header("content-length", str(len(body)))
            for k, v in (headers or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)

        def _err(self, status, reason="notFound"):
            self._send(status, {"error": {"code": status, "errors": [{"reason": reason}]}})

        def _body(self):
            n = int(self.headers.get("content-length") or 0)
            return self.rfile.read(n) if n else b""

        def _fault(self, method, path):
            for (m, pre), lst in list(g.fail_next.items()):
                if m == method and path.startswith(pre) and lst:
                    return lst.pop(0)
            return None

        def handle_one(self, method):
            u = urllib.parse.urlparse(self.path)
            path, qs = u.path, {k: v[0] for k, v in urllib.parse.parse_qs(u.query).items()}
            body = self._body() if method in ("POST", "PUT", "PATCH") else b""
            g.calls.append((method, path))
            st = self._fault(method, path)
            if st:
                return self._err(st, "rateLimitExceeded" if st == 429 else "backendError")
            if path == "/token":
                g.token_refreshes += 1
                if not g.refresh_ok:
                    return self._send(400, {"error": "invalid_grant"})
                return self._send(200, {"access_token": "mock-" + uuid.uuid4().hex[:8], "expires_in": 3600, "token_type": "Bearer"})
            if path.startswith("/api/v2/"):
                return self.neon(method, path, qs)
            if not (self.headers.get("authorization") or "").startswith("Bearer mock-"):
                return self._err(401, "authError")
            with g.lock:
                if method == "GET" and path == "/drive/v3/files":
                    return self._send(200, {"files": [g.meta(f) for f in g.query(qs.get("q", ""))]})
                m = re.fullmatch(r"/drive/v3/files/([^/]+)(/export|/revisions|/permissions)?", path)
                if m:
                    f = g.files.get(m.group(1))
                    if not f:
                        return self._err(404)
                    sub = m.group(2)
                    if method == "PATCH" and not sub:
                        j = json.loads(body or b"{}")
                        if "trashed" in j:
                            f["trashed"] = bool(j["trashed"])
                        return self._send(200, {"id": f["id"], "trashed": f["trashed"]})
                    if sub == "/export":
                        if "export" not in f:
                            return self._err(403, "fileNotExportable")
                        return self._send(200, f["export"] or b"", ctype=qs.get("mimeType", "text/plain"))
                    if sub == "/revisions":
                        return self._send(200, {"revisions": [{"id": r} for r in f.get("revisions", [])]})
                    if sub == "/permissions":
                        return self._send(200, {"permissions": f["perms"]})
                    if qs.get("alt") == "media":
                        if "content" not in f:
                            return self._err(403, "fileNotDownloadable")
                        return self._send(200, f["content"], ctype="application/octet-stream")
                    return self._send(200, g.meta(f))
                if method == "POST" and path == "/upload/drive/v3/files" and qs.get("uploadType") == "resumable":
                    sid = uuid.uuid4().hex
                    g.uploads[sid] = json.loads(body or b"{}")
                    host = self.headers.get("host")
                    return self._send(200, b"", headers={"location": f"http://{host}/upload/drive/v3/files?upload_id={sid}"})
                if method == "PUT" and path == "/upload/drive/v3/files" and qs.get("upload_id") in g.uploads:
                    md = g.uploads.pop(qs["upload_id"])
                    fid = g.add(md["name"], md["parents"][0], content=body, mime=md.get("mimeType") or "application/octet-stream")
                    return self._send(200, g.meta(g.files[fid]))
            return self._err(404)

        def neon(self, method, path, qs):
            g.neon_calls.append((method, path))
            if not (self.headers.get("authorization") or "").startswith("Bearer "):
                return self._send(401, {"message": "unauthorized"})
            m = re.fullmatch(r"/api/v2/projects/([^/]+)/snapshots(?:/([^/]+))?", path)
            if m and method == "GET" and not m.group(2):
                return self._send(200, {"snapshots": sorted(g.snapshots.values(), key=lambda s: s["id"])})
            if m and method == "DELETE" and m.group(2):
                if g.snapshots.pop(m.group(2), None) is None:
                    return self._send(404, {"message": "not found"})
                return self._send(200, {"operations": []})
            m = re.fullmatch(r"/api/v2/projects/([^/]+)/branches/([^/]+)/snapshot", path)
            if m and method == "POST":
                if len(g.snapshots) >= g.max_snapshots:
                    return self._send(422, {"message": "snapshot limit reached"})
                sid = "snap-" + uuid.uuid4().hex[:12]
                g.snapshots[sid] = {"id": sid, "name": qs.get("name"), "timestamp": qs.get("timestamp"), "source_branch_id": m.group(2)}
                return self._send(201, {"snapshot": g.snapshots[sid], "operations": []})
            return self._send(404, {"message": "not found"})

        def do_GET(self):
            self.handle_one("GET")

        def do_POST(self):
            self.handle_one("POST")

        def do_PUT(self):
            self.handle_one("PUT")

        def do_PATCH(self):
            self.handle_one("PATCH")

        def do_DELETE(self):
            self.handle_one("DELETE")
    return H


class MockServer:
    """with MockServer() as m: m.url, m.g (MockGoogle), m.env (Executor environment for the Drive and Neon clients)"""
    def __init__(self):
        self.g = MockGoogle()
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(self.g))
        self.url = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        self.t = threading.Thread(target=self.httpd.serve_forever, daemon=True)

    def __enter__(self):
        self.t.start()
        return self

    def __exit__(self, *a):
        self.httpd.shutdown()
        self.httpd.server_close()

    def env(self, vault_folder=None, docs=None, neon=False):
        e = {"BNX_DRIVE_API": self.url, "BNX_DRIVE_TOKEN_URL": self.url + "/token", "BNX_DRIVE_CLIENT_ID": "synthetic-client",
             "BNX_DRIVE_CLIENT_SECRET": "synthetic-secret", "BNX_DRIVE_REFRESH_TOKEN": "synthetic-refresh"}
        if vault_folder:
            e.update(BNX_VAULT_KIND="drive", BNX_DRIVE_VAULT_FOLDER_ID=vault_folder)
        if docs:
            e["BNX_BACKUP_DOC_FOLDERS"] = ";".join(f"{k}:{v}" for k, v in docs)
        if neon:
            e.update(BNX_NEON_API=self.url + "/api/v2", BNX_NEON_API_KEY="synthetic-neon-key", BNX_NEON_PROJECT_ID="p-synthetic",
                     BNX_NEON_BRANCH_ID="br-root")
        return e
