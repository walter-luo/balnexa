# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Object stores of the Executor.

``LocalStore`` keeps objects in a directory tree (local runs and tests; the Worker's node adapter serves the same tree as its
R2 binding). Each object has a sidecar ``<name>.bnxmeta`` with its generation, size and digests. Objects are write-once:
writing an existing name with different content is refused (content-addressed artifacts are re-written idempotently).

Cloud stores (GCS vault bucket ``bnx-<project_id>-vault``, R2 artifact bucket) are not implemented here: they need cloud
identities and buckets that the M0 gates authorize (L-CORE8-2). The Drive vault of WP11 is ``bnx_exec.drive.DriveStore``.

WP11 (9084): a vault store also answers ``access(name)`` (the access check before publication: owner only, no link sharing),
``list_names(prefix)`` and ``trash(name, generation)`` (a superseded backup goes to the trash; Owner 2026-12-17). LocalStore
writes vault objects owner-only (files 0600, directories 0700) and reports any group or other permission bit as shared.
"""
import json
import os
import shutil
import time

from .hashing import file_digests


class ObjectExists(Exception):
    pass


class ObjectMissing(Exception):
    pass


def _safe(name):
    if not name or name.startswith("/") or ".." in name.split("/") or "\\" in name or name.endswith(".bnxmeta"):
        raise ValueError("object name")
    return name


class LocalStore:
    def __init__(self, root):
        self.root = os.path.abspath(root)

    def _path(self, name):
        return os.path.join(self.root, _safe(name))

    def put_file(self, name, src):
        p = self._path(name)
        d = file_digests(src)
        if os.path.exists(p):
            meta = self.stat(name)
            if meta["sha256"] == d["sha256"]:
                return meta
            raise ObjectExists(name)
        self._mkdirs(os.path.dirname(p))
        tmp = p + ".part"
        shutil.copyfile(src, tmp)
        os.chmod(tmp, 0o600)
        gen = time.time_ns() // 1000
        meta = {"generation": str(gen), "size": d["size"], "sha256": d["sha256"], "md5": d["md5"],
                "created": time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(gen / 1e6)) + ".%06dZ" % (gen % 1000000)}
        with open(p + ".bnxmeta", "w") as f:
            json.dump(meta, f)
        os.chmod(p + ".bnxmeta", 0o600)
        os.replace(tmp, p)
        return meta

    def _mkdirs(self, d):
        """directories below the root are created owner-only (0700)"""
        rel = os.path.relpath(d, self.root)
        cur = self.root
        os.makedirs(cur, exist_ok=True)
        for part in ([] if rel == "." else rel.split(os.sep)):
            cur = os.path.join(cur, part)
            if not os.path.isdir(cur):
                os.mkdir(cur, 0o700)

    def stat(self, name):
        p = self._path(name)
        if not os.path.exists(p):
            raise ObjectMissing(name)
        with open(p + ".bnxmeta") as f:
            return json.load(f)

    def get_file(self, name, dst):
        p = self._path(name)
        if not os.path.exists(p):
            raise ObjectMissing(name)
        shutil.copyfile(p, dst)
        return self.stat(name)

    def exists(self, name):
        return os.path.exists(self._path(name))

    def access(self, name):
        """owner-only check of the object and every directory below the root that holds it (WP11, BR-BKP-4)"""
        p = self._path(name)
        if not os.path.exists(p):
            raise ObjectMissing(name)
        paths, cur = [p, p + ".bnxmeta"], os.path.dirname(p)
        while os.path.abspath(cur) != self.root and cur.startswith(self.root):
            paths.append(cur)
            cur = os.path.dirname(cur)
        shared = [os.path.relpath(x, self.root) for x in paths if os.path.exists(x) and os.stat(x).st_mode & 0o077]
        return {"ok": not shared, "owner_only": not shared, "link_sharing": False, "permissions": 1 + len(shared)}

    def list_names(self, prefix=""):
        out = []
        base = os.path.join(self.root, _safe(prefix.rstrip("/"))) if prefix.strip("/") else self.root
        if not os.path.isdir(base):
            return out
        for d, _, fs in os.walk(base):
            for f in fs:
                if f.endswith((".bnxmeta", ".part")) or ".trash" in os.path.relpath(d, self.root).split(os.sep):
                    continue
                out.append(os.path.relpath(os.path.join(d, f), self.root).replace(os.sep, "/"))
        return sorted(out)

    def trash(self, name, generation=None):
        """move the object to <root>/.trash/ (the local stand-in for the Drive trash); the generation must match"""
        meta = self.stat(name)
        if generation is not None and str(meta["generation"]) != str(generation):
            raise ObjectExists("generation")
        dst = os.path.join(self.root, ".trash", _safe(name))
        self._mkdirs(os.path.dirname(dst))
        os.replace(self._path(name), dst)
        os.replace(self._path(name) + ".bnxmeta", dst + ".bnxmeta")
        return {"trashed": True, "generation": meta["generation"]}
