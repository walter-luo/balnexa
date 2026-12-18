# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""The operating log's job lines (WP13, migration 9087; BR-BKP-4, BR-AI-7, Owner decision D6).

Each unattended backup run and restore drill leaves one line for the operating log: the database writes it when the run is
recorded (bnx.oplog_line, an outbox), and the job OPLOG_APPEND appends the pending lines to the month's Google Doc
``Balnexa_Daily_Log_YYYY-MM`` in the instance's ``operating_log`` folder (BNX_BACKUP_DOC_FOLDERS). The month is the
instance's local month (bnx.instance_month), so a run at 23:30 local on the last day of a month goes to that month's Doc.

Per line: find the month Doc by name in the folder (more than one Doc of that name is refused: the job never guesses);
create it with a short skeleton when it is missing; export it as plain text; when the line's marker ``ref KIND:<id>`` is
already in the text the result is PRESENT (a run that appended but crashed before staging), otherwise the line is appended at
the end of the body (Docs API documents.batchUpdate insertText endOfSegmentLocation) and the result is APPENDED. The result
names the Doc and the Drive revision after the write; the Core binds each line once (bnx.wrk_oplog_appended). A Drive or Docs
refusal is FAILED for that line, which stays pending for the next run.

Access: listing and export use the Drive scopes of the backup job; the append needs ``documents`` (any Doc), or ``drive.file``
when Balnexa created the month Doc itself. The line carries ids, codes and counts only; it never carries household values.
"""
import io
import json

from .docformats import GOOGLE_DOC_MIME as DOC_MIME
from .drive import FIELDS, DriveError, q_str

DOCS_API = "https://docs.googleapis.com"
SKELETON = ("Balnexa operating log {month}\n\nCurrent status\n(kept up to date by the AI host at the end of each work session)\n\n"
            "Entries")


class OplogDocs:
    """the month Docs of the operating-log folder"""
    def __init__(self, client, folder_id, docs_api=DOCS_API):
        self.c, self.folder = client, folder_id
        self.docs_api = (docs_api or DOCS_API).rstrip("/")

    def find(self, name):
        return self.c.list(f"name = {q_str(name)} and {q_str(self.folder)} in parents and mimeType = {q_str(DOC_MIME)} and trashed = false")

    def create(self, name, month):
        meta = self.c._call("POST", "/drive/v3/files", {"fields": FIELDS, "supportsAllDrives": "true"},
                            body={"name": name, "parents": [self.folder], "mimeType": DOC_MIME})
        self.insert(meta["id"], SKELETON.format(month=month))
        return meta

    def text(self, file_id):
        buf = io.BytesIO()
        self.c._call("GET", f"/drive/v3/files/{file_id}/export", {"mimeType": "text/plain"}, sink=buf)
        return buf.getvalue().decode("utf-8", "replace")

    def insert(self, file_id, text):
        """appends text at the end of the document body (an empty segment id is the body). Never retried: an append whose
        answer was lost may have been applied, so a failure is FAILED and the next run looks for the marker first."""
        keep, self.c.retries = self.c.retries, 0
        try:
            return self.c._call("POST", f"/v1/documents/{file_id}:batchUpdate",
                                body={"requests": [{"insertText": {"endOfSegmentLocation": {"segmentId": ""}, "text": text}}]},
                                url=f"{self.docs_api}/v1/documents/{file_id}:batchUpdate")
        finally:
            self.c.retries = keep

    def revision(self, file_id):
        return self.c.latest_revision(file_id)


def append_lines(docs, lines, log=lambda *a, **k: None):
    """lines from the work order: [{line_id, log_month, doc_name, line, marker}]; returns the result list of the contract"""
    out, cache = [], {}
    for ln in lines:
        name, month = ln["doc_name"], ln["log_month"]
        r = {"line_id": ln["line_id"]}
        try:
            if name not in cache:
                found = docs.find(name)
                if len(found) > 1:
                    raise DriveError(0, "DUPLICATE_DOC")
                created = False
                if not found:
                    found = [docs.create(name, month)]
                    created = True
                cache[name] = (found[0]["id"], created)
            fid, created = cache[name]
            text = docs.text(fid)
            if ln["marker"] in text:
                r["result"] = "PRESENT"
            else:
                # the body ends with its final paragraph mark and insertText at the end of the segment goes before it, so a
                # leading newline starts a new paragraph after the last one
                docs.insert(fid, ("\n" if text.strip("\ufeff \r\n\t") else "") + ln["line"])
                r["result"] = "APPENDED"
            rev = docs.revision(fid)
            if not rev:
                raise DriveError(0, "NO_REVISION")
            r.update(doc_file_id=fid, revision_id=rev, doc_created=created)
        except DriveError as e:
            cache.pop(name, None)
            r.update(result="FAILED", reason=("DOCS_" + (f"{e.status}_" if e.status else "") + str(e.reason))[:120])
        log("oplog_line", result=r["result"], month=month, created=r.get("doc_created", False))
        out.append(r)
    return out


def summary(results):
    return json.dumps({k: sum(1 for r in results if r["result"] == k) for k in ("APPENDED", "PRESENT", "FAILED")})
