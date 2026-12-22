# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Google Drive v3 client and the Drive vault of WP11 (BR-BKP-2, BR-BKP-3, BR-BKP-4; migration 9084).

The backup job reaches Drive with an OAuth refresh token of the Owner's Google account (no service account: a service
account has no Drive storage of its own). The access token is refreshed in memory and never logged or written.
Scopes: ``drive.file`` for the vault (files Balnexa created: upload, read back, permissions, trash) and ``drive.readonly``
to read the originals and the configured document folders (a restricted scope: see docs/v2/WP11_Backup_Restore.md for the
consent-screen settings that keep the refresh token valid).

``DriveStore`` has the interface of ``store.LocalStore`` (put_file, get_file, stat, exists) plus ``access``, ``list_names`` and
``trash``. Object names are kept as Drive file names inside one vault folder (flat; the name carries the path), so the
derived object name of 9016 (``bnx-vault-backups/<UTC yyyy/mm>/<run_id>.age``) is the file name. ``generation`` = the Drive
file id; ``sha256`` = the ``sha256Checksum`` Drive computed for the stored bytes.

Base URLs come from the configuration so that tests run against a local double (tests/py/mock_drive.py); synthetic data only.
"""
import json
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request

from .hashing import file_digests

API = "https://www.googleapis.com"
TOKEN_URL = "https://oauth2.googleapis.com/token"
FIELDS = "id,name,mimeType,size,sha256Checksum,md5Checksum,trashed,parents,headRevisionId,modifiedTime,createdTime"
GOOGLE_EXPORTS = {"application/vnd.google-apps.document": ("text/plain", ".txt"),
                  "application/vnd.google-apps.spreadsheet": ("text/csv", ".csv"),
                  "application/vnd.google-apps.presentation": ("text/plain", ".txt")}
FOLDER = "application/vnd.google-apps.folder"
UPLOAD_TIME = re.compile(r"[0-9]{10,20}")


class DriveError(Exception):
    def __init__(self, status, reason):
        super().__init__(f"{status} {reason}")
        self.status, self.reason = status, reason


class DriveClient:
    def __init__(self, client_id, client_secret, refresh_token, api=API, token_url=TOKEN_URL, opener=None, retries=4, backoff=1.0):
        self._cid, self._secret, self._refresh = client_id, client_secret, refresh_token
        self.api, self.token_url = api.rstrip("/"), token_url
        self._open = opener or urllib.request.urlopen
        self._token, self._exp = None, 0
        self.retries, self.backoff = retries, backoff
        self.calls = []                           # (method, path) of every call: tests and the job log (no ids of content)

    @classmethod
    def second_from_env(cls, env):
        """the second Drive (9095): an account of its own, so its refresh token is never the first Drive's; the OAuth client and
        the provider URLs are the first Drive's unless BNX_DRIVE2_* names others"""
        first, second = (json.load(open(f)) if f else {} for f in (env.get("BNX_DRIVE_OAUTH_FILE"), env.get("BNX_DRIVE2_OAUTH_FILE")))
        cid = second.get("client_id") or env.get("BNX_DRIVE2_CLIENT_ID") or first.get("client_id") or env.get("BNX_DRIVE_CLIENT_ID")
        sec = (second.get("client_secret") or env.get("BNX_DRIVE2_CLIENT_SECRET") or first.get("client_secret")
               or env.get("BNX_DRIVE_CLIENT_SECRET"))
        rt = second.get("refresh_token") or env.get("BNX_DRIVE2_REFRESH_TOKEN")
        if not (cid and sec and rt):
            return None
        return cls(cid, sec, rt, api=env.get("BNX_DRIVE2_API") or env.get("BNX_DRIVE_API") or API,
                   token_url=env.get("BNX_DRIVE2_TOKEN_URL") or env.get("BNX_DRIVE_TOKEN_URL") or TOKEN_URL)

    @classmethod
    def from_env(cls, env):
        f = env.get("BNX_DRIVE_OAUTH_FILE")
        cred = json.load(open(f)) if f else {}
        cid = cred.get("client_id") or env.get("BNX_DRIVE_CLIENT_ID")
        sec = cred.get("client_secret") or env.get("BNX_DRIVE_CLIENT_SECRET")
        rt = cred.get("refresh_token") or env.get("BNX_DRIVE_REFRESH_TOKEN")
        if not (cid and sec and rt):
            return None
        return cls(cid, sec, rt, api=env.get("BNX_DRIVE_API", API), token_url=env.get("BNX_DRIVE_TOKEN_URL", TOKEN_URL))

    def _access_token(self):
        if self._token and time.time() < self._exp - 60:
            return self._token
        body = urllib.parse.urlencode({"grant_type": "refresh_token", "client_id": self._cid, "client_secret": self._secret,
                                       "refresh_token": self._refresh}).encode()
        req = urllib.request.Request(self.token_url, data=body, method="POST",
                                     headers={"content-type": "application/x-www-form-urlencoded"})
        try:
            with self._open(req, timeout=60) as r:
                j = json.load(r)
        except urllib.error.HTTPError as e:
            raise DriveError(e.code, "TOKEN_REFRESH") from None    # invalid_grant: the refresh token expired or was revoked
        self._token, self._exp = j["access_token"], time.time() + int(j.get("expires_in", 3600))
        return self._token

    def _call(self, method, path, query=None, body=None, headers=None, raw=False, sink=None, url=None):
        u = url or (self.api + path + ("?" + urllib.parse.urlencode(query) if query else ""))
        self.calls.append((method, path))
        for attempt in range(self.retries + 1):
            h = {"authorization": "Bearer " + self._access_token(), **(headers or {})}
            data = body
            if isinstance(body, (dict, list)):
                data, h["content-type"] = json.dumps(body).encode(), "application/json; charset=UTF-8"
            req = urllib.request.Request(u, data=data, method=method, headers=h)
            try:
                with self._open(req, timeout=300) as r:
                    if sink is not None:
                        while True:
                            b = r.read(1 << 20)
                            if not b:
                                break
                            sink.write(b)
                        return None
                    if raw:
                        return r
                    txt = r.read()
                    return json.loads(txt) if txt else {}
            except urllib.error.HTTPError as e:
                if e.code == 401 and attempt == 0:
                    self._token = None
                    continue
                if e.code in (429, 500, 502, 503, 504) and attempt < self.retries:
                    time.sleep(self.backoff * (2 ** attempt))
                    continue
                reason = "HTTP"
                try:
                    reason = (json.load(e).get("error", {}).get("errors") or [{}])[0].get("reason") or "HTTP"
                except Exception:              # noqa: BLE001 - the body is only a hint
                    pass
                raise DriveError(e.code, reason) from None
            except urllib.error.URLError:
                if attempt < self.retries:
                    time.sleep(self.backoff * (2 ** attempt))
                    continue
                raise DriveError(0, "NETWORK") from None

    # --------------------------------------------------------------------------------------------------- files
    def get(self, file_id, fields=FIELDS):
        return self._call("GET", f"/drive/v3/files/{file_id}", {"fields": fields, "supportsAllDrives": "true"})

    def list(self, q, fields="nextPageToken,files(" + FIELDS + ")"):
        out, tok = [], None
        while True:
            qs = {"q": q, "fields": fields, "pageSize": "1000", "supportsAllDrives": "true", "includeItemsFromAllDrives": "true"}
            if tok:
                qs["pageToken"] = tok
            j = self._call("GET", "/drive/v3/files", qs)
            out += j.get("files", [])
            tok = j.get("nextPageToken")
            if not tok:
                return out

    def download(self, file_id, dst):
        with open(dst, "wb") as f:
            self._call("GET", f"/drive/v3/files/{file_id}", {"alt": "media", "supportsAllDrives": "true"}, sink=f)

    def export(self, file_id, mime, dst):
        with open(dst, "wb") as f:
            self._call("GET", f"/drive/v3/files/{file_id}/export", {"mimeType": mime}, sink=f)

    def latest_revision(self, file_id):
        j = self._call("GET", f"/drive/v3/files/{file_id}/revisions", {"fields": "revisions(id,modifiedTime)", "pageSize": "1000"})
        revs = j.get("revisions") or []
        return revs[-1]["id"] if revs else None

    def permissions(self, file_id):
        j = self._call("GET", f"/drive/v3/files/{file_id}/permissions",
                       {"fields": "permissions(id,type,role,allowFileDiscovery)", "supportsAllDrives": "true"})
        return j.get("permissions", [])

    def upload(self, name, parent, src, mime="application/octet-stream"):
        """resumable upload in one PUT (any size); returns the created file's metadata"""
        r = self._call("POST", "/upload/drive/v3/files", {"uploadType": "resumable", "fields": FIELDS, "supportsAllDrives": "true"},
                       body={"name": name, "parents": [parent], "mimeType": mime}, raw=True,
                       headers={"x-upload-content-type": mime, "x-upload-content-length": str(os.path.getsize(src))})
        loc = r.headers.get("location")
        r.read()
        if not loc:
            raise DriveError(0, "NO_UPLOAD_SESSION")
        with open(src, "rb") as f:
            data = f.read()
        return self._call("PUT", "/upload/drive/v3/files", body=data, headers={"content-type": mime}, url=loc)

    def trash(self, file_id):
        return self._call("PATCH", f"/drive/v3/files/{file_id}", {"fields": "id,trashed", "supportsAllDrives": "true"}, body={"trashed": True})

    # WP13 (9088, the clean-start archive): a folder, its children and a move. A move keeps the file id, its content and its
    # revisions; only the parent changes. Moving a file Balnexa did not create needs the ``drive`` scope (drive.file cannot).
    def create_folder(self, name, parent):
        return self._call("POST", "/drive/v3/files", {"fields": FIELDS, "supportsAllDrives": "true"},
                          body={"name": name, "parents": [parent], "mimeType": FOLDER})

    def children(self, folder_id):
        return self.list(f"{q_str(folder_id)} in parents and trashed = false")

    def move(self, file_id, add_parent, remove_parents):
        return self._call("PATCH", f"/drive/v3/files/{file_id}",
                          {"addParents": add_parent, "removeParents": ",".join(remove_parents), "fields": FIELDS,
                           "supportsAllDrives": "true"}, body={})


def q_str(s):
    return "'" + s.replace("\\", "\\\\").replace("'", "\\'") + "'"


class DriveStore:
    """the vault folder as an object store (flat names)"""
    def __init__(self, client, folder_id):
        self.c, self.folder = client, folder_id

    def _find(self, name):
        fs = self.c.list(f"name = {q_str(name)} and {q_str(self.folder)} in parents and trashed = false")
        if len(fs) > 1:
            raise DriveError(409, "DUPLICATE_NAME")
        return fs[0] if fs else None

    @staticmethod
    def _meta(f):
        return {"generation": f["id"], "size": int(f.get("size") or 0), "sha256": f.get("sha256Checksum"), "md5": f.get("md5Checksum"),
                "created": f.get("createdTime")}

    def put_file(self, name, src):
        cur = self._find(name)
        d = file_digests(src)
        if cur:
            if cur.get("sha256Checksum") == d["sha256"]:
                return self._meta(cur)
            from .store import ObjectExists
            raise ObjectExists(name)
        f = self.c.upload(name, self.folder, src)
        if not f.get("sha256Checksum"):
            f = self.c.get(f["id"])
        return self._meta(f)

    def stat(self, name):
        f = self._find(name)
        if not f:
            from .store import ObjectMissing
            raise ObjectMissing(name)
        return self._meta(f)

    def get_file(self, name, dst, generation=None):
        f = self.c.get(generation) if generation else self._find(name)
        if not f or f.get("trashed") or f.get("name") != name:
            from .store import ObjectMissing
            raise ObjectMissing(name)
        self.c.download(f["id"], dst)
        return self._meta(f)

    def exists(self, name):
        return self._find(name) is not None

    def list_names(self, prefix=""):
        return sorted(f["name"] for f in self.c.list(f"{q_str(self.folder)} in parents and trashed = false")
                      if f["name"].startswith(prefix) and f.get("mimeType") != FOLDER)

    def stats(self, prefix=""):
        """{name: metadata} of the untrashed objects in one listing"""
        return {f["name"]: self._meta(f) for f in self.c.list(f"{q_str(self.folder)} in parents and trashed = false")
                if f["name"].startswith(prefix) and f.get("mimeType") != FOLDER}

    def folder_owner(self):
        """the permission id of the vault folder's owner (one id per Google account), or None when anyone else can reach the folder"""
        ps = self.c.permissions(self.folder)
        only = len(ps) == 1 and ps[0].get("type") == "user" and ps[0].get("role") == "owner"
        return ps[0].get("id") if only else None

    def access(self, name):
        """owner only: exactly one permission (the owner, a user), on the file and on the vault folder; no anyone/domain link"""
        f = self._find(name)
        if not f:
            from .store import ObjectMissing
            raise ObjectMissing(name)
        perms = self.c.permissions(f["id"]) + self.c.permissions(self.folder)
        link = any(p.get("type") in ("anyone", "domain") for p in perms)
        others = [p for p in perms if not (p.get("type") == "user" and p.get("role") == "owner")]
        owners = {p.get("id") for p in perms if p.get("type") == "user" and p.get("role") == "owner"}
        ok = not link and not others and len(owners) == 1
        return {"ok": ok, "owner_only": not others and len(owners) == 1, "link_sharing": link, "permissions": len({p.get("id") for p in perms})}

    def _gone(self, name):
        """ObjectMissing only when the vault folder itself is visible: a folder this account cannot see proves nothing"""
        from .store import ObjectMissing
        if self.c.get(self.folder).get("trashed"):
            raise DriveError(404, "VAULT_FOLDER_TRASHED")
        raise ObjectMissing(name)

    def trash(self, name, generation=None):
        """the object to the Drive trash. A generation is a Drive file id, or the upload time an AI-run backup recorded
        (airun; digits only), which Drive does not know: that object is found by its name. ObjectMissing: the vault folder is
        visible and holds no such object. Everything else that prevents the move raises DriveError."""
        f, by_id = None, bool(generation) and not UPLOAD_TIME.fullmatch(str(generation))
        if by_id:
            try:
                f = self.c.get(generation)
            except DriveError as e:
                if e.status != 404:
                    raise
        if f is None:
            f = self._find(name)
            if f is None:
                self._gone(name)
            if by_id:                                       # another file under the same name is not the recorded object
                raise DriveError(409, "GENERATION_CHANGED")
        if f.get("name") != name:
            self._gone(name)
        if f.get("trashed"):
            return {"trashed": True, "generation": f["id"], "already": True}
        self.c.trash(f["id"])
        return {"trashed": True, "generation": f["id"]}


class DriveSource:
    """read side: originals by Drive file id, and the configured document folders (BR-BKP-3). Google Docs, Sheets and Slides
    are exported as plain text (Sheets as CSV) with their latest revision id; other Google types are listed as unsupported."""
    def __init__(self, client):
        self.c = client

    def fetch_original(self, file_id, dst):
        f = self.c.get(file_id)
        if f.get("trashed") or (f.get("mimeType") or "").startswith("application/vnd.google-apps."):
            raise DriveError(404, "NOT_A_STORED_FILE")
        self.c.download(file_id, dst)
        return f

    def documents(self, folder_id, depth=2):
        out, stack = [], [(folder_id, 0)]
        while stack:
            fid, lvl = stack.pop()
            for f in self.c.list(f"{q_str(fid)} in parents and trashed = false"):
                if f.get("mimeType") == FOLDER:
                    if lvl + 1 <= depth:
                        stack.append((f["id"], lvl + 1))
                    continue
                out.append(f)
        return sorted(out, key=lambda f: f["id"])

    def fetch_document(self, f, dst):
        """-> (export mime or None, revision id, ext) after writing the bytes to dst; None when the type is unsupported"""
        m = f.get("mimeType") or ""
        if m in GOOGLE_EXPORTS:
            mime, ext = GOOGLE_EXPORTS[m]
            self.c.export(f["id"], mime, dst)
            return mime, self.c.latest_revision(f["id"]), ext
        if m.startswith("application/vnd.google-apps."):
            return None
        self.c.download(f["id"], dst)
        return "", f.get("headRevisionId") or self.c.latest_revision(f["id"]), ""
