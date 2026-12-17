# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""Simulated AI host sessions for AT-BR-S33 and AT-BR-HOST (WP13, migration 9087). Synthetic data only.

A ``SimHost`` is a test double of one host adapter: a Claude (``claude_remote_mcp``) or ChatGPT (``chatgpt_plugin_mcp``)
connection made through the host's registered OAuth client and the Owner's consent, calling the Core as that connection
(the Gateway's MCP path passes the same credential to the same functions; tests/blackbox covers the HTTP layer). The host's
own Drive connector is modelled by direct access to the mock Drive (tests/py/mock_drive.py): it reads the month Doc of the
operating log, replaces its Current status section and appends the end-of-session entry, each write adding a revision.
Whether a real host connector can edit a Google Doc is a provider case (BR-GEN-8, §9.1) and is not tested here.

The session follows skills/balnexa-operating-log/SKILL.md: read the current month's log first (creating the Doc with its
skeleton when the month has none), check the runtime instructions, start the session (sys.session.start), record the
sessions the Core reports unfinished, do the work, check the end entry (sys.oplog.check_entry), write it only when the check
passes, then end the session (sys.session.end) with the revision and export hash of the log after the write. ``trace`` keeps
the order of every step and tool call.
"""
import hashlib
import re
import uuid

import mock_drive
import run_s4_core3 as C3

PROFILES = {"claude_remote_mcp": "https://claude.ai/api/mcp/auth_callback",
            "chatgpt_plugin_mcp": "https://chatgpt.com/connector_platform_oauth_redirect"}
DOC = mock_drive.GOOGLE + "document"
PARTS = ("Operating events", "Current status", "Open items", "Unfinished work", "Planned items")
SKELETON = "Balnexa operating log {month}\n\nCurrent status\n(none yet)\n\nEntries"
LEDGER_PREFIXES = ("fin.", "reports.", "tax.", "reg.")


def connect(H, profile, cid, scopes, acs, **extra):
    """the host's OAuth client (its registered callback and host profile) and the Owner's consent; returns the bearer"""
    cb = PROFILES[profile]
    C3.client(H, cid=cid, cb=cb)
    with H.definer() as cx:
        cx.execute("update bnx.oauth_client set host_profile = %s where client_id = %s", (profile, cid))
        cx.commit()
    r, v = C3.consent(H, scopes, acs=acs, cid=cid, cb=cb, **extra)
    tok = C3.token(H, r, v, cid=cid, cb=cb)
    return {"kind": "bearer", "secret": tok["access_token"]}, r["connection_id"]


def export_sha(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


class SimHost:
    def __init__(self, H, g, folder, profile, cid, scopes, acs, tool_names, **extra):
        self.H, self.g, self.folder, self.profile = H, g, folder, profile
        self.cred, self.connection_id = connect(H, profile, cid, scopes, acs, **extra)
        self.tool = tool_names                         # Core function -> MCP tool name (bnx.function_scope.note)
        self.trace, self.session, self.unfinished, self.refusals = [], None, [], []

    # ------------------------------------------------------------------------------------------------ Balnexa calls
    def q(self, name, **kw):
        self.trace.append(self.tool.get("q_" + name, "q_" + name))
        return self.H.q(self.cred, name, **kw)

    def cmd(self, name, **kw):
        self.trace.append(self.tool.get("cmd_" + name, "cmd_" + name))
        return self.H.cmd(self.cred, name, **kw)

    # ------------------------------------------------------------------------------------------------ the host's Drive connector
    def doc_id(self, month):
        name = "Balnexa_Daily_Log_" + month
        found = [f for f in self.g.query(f"name = '{name}' and '{self.folder}' in parents and mimeType = '{DOC}' and trashed = false")]
        if len(found) > 1:
            raise AssertionError("two month Docs: the host stops and tells the Owner")
        if not found:
            self.trace.append("drive.create_log")
            fid = self.g.add(name, self.folder, mime=DOC, body=SKELETON.format(month=month) + "\n")
            return fid
        return found[0]["id"]

    def read_log(self, month):
        fid = self.doc_id(month)
        self.trace.append("drive.read_log")
        text = self.g.doc_text(fid)
        return fid, text, self.g.files[fid]["revisions"][-1], export_sha(text)

    def write_log(self, fid, status, entry):
        """the host's edit: Current status replaced, the entry appended at the end; one revision"""
        f = self.g.files[fid]
        body = f["body"]
        m = re.search(r"(?s)(\nCurrent status\n)(.*?)(\n\nEntries\n)", body)
        if not m:
            raise AssertionError("the month Doc has no Current status section")
        body = body[:m.start(2)] + status + body[m.end(2):]
        body = body[:-1] + "\n" + entry + "\n"
        f["body"] = body
        f["revisions"].append("r" + str(len(f["revisions"]) + 1))
        self.trace.append("drive.write_log")

    # ------------------------------------------------------------------------------------------------ the session
    def start(self, instructions=None):
        info = self.q("ai_sessions", limit=1)                  # the instance's month and time zone (a sys tool, no ledger data)
        month = info["current_month"]
        self.month = month
        self.fid, _, rev, sha = self.read_log(month)
        if instructions:
            chk = self.q("runtime_instructions_check", drive_revision_id=instructions[0], export_sha256=instructions[1])
            self.instructions = chk["status"]
        r = self.cmd("ai_session_start", log_month=month, log_revision_id=rev, log_export_sha256=sha)
        self.session, self.unfinished = r["session_id"], r["unfinished"]
        return r

    def work(self, as_of, acs):
        return self.q("balances", as_of=as_of, account_currency_ids=acs)

    def entry(self, events, status, open_items="none", planned="none", stamp=None):
        unf = "; ".join(f"session {u['session_id']} ({u['host_profile']}, started {u['started_at'][:16]}) ended without its entry"
                        for u in self.unfinished) or "none"
        body = {"Operating events": events, "Current status": status, "Open items": open_items, "Unfinished work": unf,
                "Planned items": planned}
        head = f"Session {self.session} ({self.profile})" + (f" {stamp}" if stamp else "")
        return head + "\n" + "\n".join(f"{p}\n{body[p]}" for p in PARTS)

    def end(self, events, status, **kw):
        e = self.entry(events, status, **kw)
        chk = self.q("oplog_entry_check", entry=e)
        if not chk["ok"]:
            self.refusals.append(chk["problems"])            # the skill never writes a refused entry
            return {"written": False, "problems": chk["problems"]}
        self.write_log(self.fid, status, e)
        _, _, rev, sha = self.read_log(self.month)
        r = self.cmd("ai_session_end", session_id=self.session, log_revision_id=rev, log_export_sha256=sha)
        return {"written": True, "session": r["session"]}

    def end_unchanged(self):
        """an end without a write (refused by the Core: LOG_NOT_WRITTEN)"""
        _, _, rev, sha = self.read_log(self.month)
        return self.cmd("ai_session_end", session_id=self.session, log_revision_id=rev, log_export_sha256=sha)

    def first_ledger_call_after_log_read(self):
        """every ledger tool call comes after the session's log read (BR-AI-7)"""
        seen = False
        for t in self.trace:
            if t == "drive.read_log":
                seen = True
            elif t.startswith(LEDGER_PREFIXES) and not seen:
                return False
        return True


def new_id():
    return str(uuid.uuid4())
