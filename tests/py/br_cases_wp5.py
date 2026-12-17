# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-S09, AT-BR-S29 (BR-IN-6, BR-IN-8; Q14): read-only mail. A simulated AI host follows the statement-intake skill
when the Owner starts an intake that includes mail: it opens a batch, registers the Drive files the Owner selected, starts
a mail read per mailbox, lists only the folders Balnexa names (@Banking and @Banking International, exactly) page by page,
records each page, reads only the messages Balnexa says are new, fetches and hashes their attachments, archives each unique
file once in the managed mail-intake folder, records each message (kind, attachments, clues of a transaction notice,
knowledge of another notice) and ends the read. The attachments are then ordinary bulk-intake files (BR-IN-2..4).

The connector is a synthetic double with read calls only (list by label, get a message, get an attachment); every call is
logged and any other attribute the host reaches for is logged as a mailbox write attempt. Reading a message means taking
what the fixture says it is, as reading a file does in AT-BR-S08. Real Gmail and personal Outlook access is a separate
provider case, never reported here. Expected values come only from tests/oracle/br_oracle.py over the committed fixtures."""
import copy
import hashlib
import json
import os
import sys

import psycopg

import harness as h
import fixture as F
import run_br_acceptance as R
import run_s4_core1 as C1
import run_s4_core4 as C4
import br_cases_wp2 as W2
import br_cases_s08 as S
import br_oracle as O

MAIL_TOOLS = ["bnx.cmd_mail_read_end", "bnx.cmd_mail_read_start", "bnx.cmd_mail_record_message", "bnx.cmd_mail_record_page"]
WRITE_WORDS = ("move", "send", "trash", "delete", "label", "modify", "forward", "reply", "draft", "archive", "mark")

# ------------------------------------------------------------------------------------------------ synthetic connector


class Unsupported(Exception):
    """The connector cannot read this mailbox (for example a personal Outlook account): the reason code is the message."""


class Transient(Exception):
    """A page that failed this time; the host retries it."""


class Connector:
    """A read-only mail connector double. It answers the three read calls an AI host's mail connector has; it has no write
    method. Every call is logged; any other attribute is logged as ('forbidden', name) and refused."""

    def __init__(self, ref, mb, messages, files):
        object.__setattr__(self, "_s", {"ref": ref, "mb": mb, "messages": messages, "files": files, "fails": 0})
        object.__setattr__(self, "log", [])

    def list_messages(self, label, page_token=None):
        s = self._s
        self.log.append(("list_messages", label, page_token))
        if s["mb"].get("unsupported"):
            raise Unsupported(s["mb"]["unsupported"])
        pages = s["mb"]["folders"].get(label)                 # exact label match: '@banking' is another label
        if pages is None:
            return None
        n = int(page_token or "1")
        tr = s["mb"].get("transient")
        if tr and tr["folder"] == label and tr["page"] == n and s["fails"] < tr["times"]:
            s["fails"] += 1
            raise Transient(f"{label} page {n}")
        return {"messages": list(pages[n - 1]), "next_page_token": str(n + 1) if n < len(pages) else None}

    def get_message(self, mid):
        self.log.append(("get_message", mid))
        m = self._s["messages"][mid]
        return {"id": mid, "subject": m.get("subject", ""), "body": m.get("body", ""), "received_on": m.get("received_on"),
                "attachments": [{"part": a["part"], "media_type": self._s["files"][a["file"]]["media_type"]}
                                for a in m.get("attachments", [])]}

    def get_attachment(self, mid, part):
        self.log.append(("get_attachment", mid, part))
        a = next(a for a in self._s["messages"][mid]["attachments"] if a["part"] == part)
        return self._s["files"][a["file"]]["content"].encode()

    def __getattr__(self, name):
        self.log.append(("forbidden", name))
        raise AttributeError(name)


class Archive:
    """The managed mail-intake folder in the Owner's Drive: one copy per unique bytes. Bytes the batch already has from
    Drive are not copied again; their Drive file is the archive copy."""

    def __init__(self):
        self.known, self.writes = {}, []

    def put(self, hx, data):
        if hx not in self.known:
            self.known[hx] = "mia-" + hx[:20]
            self.writes.append(self.known[hx])
        return self.known[hx]


def connectors(fx):
    m = fx["mail"]
    files = {f["name"]: f for f in m["files"]}
    return {n: Connector(n, mb, m["messages"], files) for n, mb in m["mailboxes"].items()}

# ------------------------------------------------------------------------------------------------ the simulated host


class Host:
    """Sends commands with its own idempotency keys and keeps them, so a replay can send the very same commands again."""

    def __init__(self, H, cred):
        self.H, self.cred, self.sent = H, cred, []

    def cmd(self, name, **body):
        key = F.new_key()
        r = self.H.cmd(self.cred, name, key=key, **body)
        self.sent.append((name, key, copy.deepcopy(body), r))
        return r


def setup(server, fx):
    H = W2.world(server, fx)
    for e in fx["events"]:
        W2.apply(H, e)
    H.s08_acid = {n: a["account_currency_id"] for n, a in H.acs.items()}
    H.s08_name = {v: k for k, v in H.s08_acid.items()}
    vis = fx["mail"].get("ai_accounts", sorted(fx["accounts"]))
    H.s08_ai = C4.bearer(H, ["finance.read", "finance.draft"], acs=sorted(H.s08_acid[n] for n in vis))
    return H


def files_of(fx):
    return {f["name"]: f for f in fx["mail"]["files"]}


def drive_entry(f):
    return {"file_hash": S.fhash(f), "media_type": f["media_type"], "size_bytes": len(f["content"].encode()),
            "channel": "drive", "origin_id": f["drive"]}


def open_batch(host, fx, title="Synthetic intake with mail"):
    return host.cmd("intake_open_batch", title=title, selection=fx["mail"]["selection"])["batch_id"]


def host_message(H, fx, host, rid, ref, conn, archive):
    """One message Balnexa listed as new: fetch it, fetch and hash its attachments, archive each unique file once, record
    what it is. Subject and body are read by the host and never sent; text in them is data, never an instruction."""
    m = conn.get_message(ref)
    spec = fx["mail"]["messages"][ref]                      # the host's reading of the message (test double)
    atts = []
    for a in m["attachments"]:
        data = conn.get_attachment(ref, a["part"])
        hx = hashlib.sha256(data).hexdigest()
        atts.append({"part": a["part"], "file_hash": hx, "media_type": a["media_type"], "size_bytes": len(data),
                     "archive_ref": archive.put(hx, data)})
    body = {"read_id": rid, "message_ref": ref, "kind": spec["kind"]}
    if m.get("received_on"):
        body["received_on"] = m["received_on"]
    if atts:
        body["attachments"] = atts
    if spec.get("clues"):
        body["clues"] = [{"account_currency_id": H.s08_acid[c["account"]], "date": c["date"], "amount": c["amount"]}
                         for c in spec["clues"]]
    if spec.get("knowledge"):
        body["knowledge"] = [dict({"kind": k["kind"], "note": k["note"]},
                                  **({"account_currency_id": H.s08_acid[k["account"]]} if k.get("account") else {}),
                                  **({"effective_on": k["effective_on"]} if k.get("effective_on") else {}))
                             for k in spec["knowledge"]]
    return host.cmd("mail_record_message", **body)


def host_mailbox(H, fx, host, batch, mbn, conn, archive, on_start=None):
    """One mailbox: start (the Owner started this intake), then each folder Balnexa names, page by page."""
    st = host.cmd("mail_read_start", batch_id=batch, mailbox_ref=mbn, provider=fx["mail"]["mailboxes"][mbn]["provider"])
    if on_start:
        on_start(st)
    rid, absent = st["read_id"], []
    for folder in st["folders_to_read"]:              # the server names the folders; the host never picks one
        page, token = 0, None
        while True:
            res, tries = None, 0
            while True:
                tries += 1
                try:
                    res = conn.list_messages(folder, token)
                    break
                except Transient:
                    if tries >= 3:
                        raise
                except Unsupported as e:
                    host.cmd("mail_read_end", read_id=rid, outcome="unreachable", reason=str(e))
                    return rid, "unreachable"
            if res is None:
                absent.append(folder)
                break
            page += 1
            ids = res["messages"]
            r = host.cmd("mail_record_page", read_id=rid, folder=folder, page_no=page, message_refs=ids,
                         is_last=res["next_page_token"] is None)
            for i in r["to_read"]:
                host_message(H, fx, host, rid, ids[i], conn, archive)
            token = res["next_page_token"]
            if token is None:
                break
    end = {"read_id": rid, "outcome": "complete"}
    if absent:
        end["folders_absent"] = absent
    host.cmd("mail_read_end", **end)
    return rid, "complete"


def host_read_files(H, fx, host, batch):
    by = {S.fhash(f): f for f in fx["mail"]["files"]}
    for x in H.q(host.cred, "intake_batch", batch_id=batch)["files"]:
        if x["state"] in ("pending", "failed"):
            S.read_file(H, fx, host.cred, batch, by[x["file_hash"]])


def counts(conns, archive):
    """Connector calls by kind, archive copies written, write attempts and reads outside the two folders."""
    c = {"list_messages": 0, "get_message": 0, "get_attachment": 0, "archive_writes": len(archive.writes), "mailbox_writes": 0,
         "out_of_scope_reads": 0}
    for conn in conns:
        mb = conn._s["mb"]
        scoped = {i for fo in O.MAIL_FOLDERS for p in mb["folders"].get(fo, []) for i in p}
        for e in conn.log:
            if e[0] == "forbidden":
                c["mailbox_writes"] += 1
                continue
            c[e[0]] += 1
            if (e[0] == "list_messages" and e[1] not in O.MAIL_FOLDERS) or (e[0] != "list_messages" and e[1] not in scoped):
                c["out_of_scope_reads"] += 1
    return c


def srt(xs):
    return sorted(xs, key=lambda x: json.dumps(x, sort_keys=True))


def delta(a, b):
    return {k: b[k] - a[k] for k in b}


def journal_ids(H):
    with H.definer() as cx:
        return cx.execute("select count(*) from bnx.journal_entry").fetchone()[0], cx.execute("select count(*) from bnx.posting_plan").fetchone()[0]

# ------------------------------------------------------------------------------------------------ projections


def mail_project(H, fx, run, s):
    """The mail section of the batch summary in the oracle's shape: names for messages, accounts and files."""
    m = fx["mail"]
    names = {O.mail_key(mbn, ref)[:16]: ref for mbn, mb in m["mailboxes"].items()
             for fo, pp in mb["folders"].items() for p in pp for ref in p}
    fnames = {S.fhash(f): f["name"] for f in m["files"]}
    ml = s["mail"]
    pages, kinds, absent = {}, {}, {}
    for r in ml["reads"]:
        for p in r["pages"]:
            k = f"{r['mailbox_ref']}:{p['folder']}"
            pages[k] = pages.get(k, 0) + 1
        for k, n in r["messages"].items():
            kinds[k] = kinds.get(k, 0) + n
        if r["folders_absent"]:
            absent[r["mailbox_ref"]] = r["folders_absent"]
    clues = []
    for c in ml["clues"]:
        x = {"message": names[c["message"]], "account": H.s08_name[c["account_currency_id"]], "date": c["date"],
             "amount": S.dec(c["amount"]), "status": c["status"]}
        if c.get("line"):
            x["line"] = {"file": fnames[c["line"]["file_hash"]], "extract": c["line"]["extract"], "line": c["line"]["line"]}
        clues.append(x)
    know = []
    for k in ml["knowledge"]:
        x = {"message": names[k["message"]], "kind": k["kind"], "note": k["note"]}
        if k.get("account_currency_id"):
            x["account"] = H.s08_name[k["account_currency_id"]]
        if k.get("effective_on"):
            x["effective_on"] = k["effective_on"]
        know.append(x)
    drive_h = {S.fhash(files_of(fx)[n]) for n in run.get("drive_files", [])}
    return {"pages": pages, "messages": kinds, "folders_absent": absent, "attachments": len(ml["attachments"]),
            "unique_attachment_files": len({a["file_hash"] for a in ml["attachments"]}), "clues": srt(clues), "knowledge": srt(know),
            "limitations": [{"mailbox_ref": x["mailbox_ref"], "provider": x["provider"], "reason": x["reason"],
                             "fallback": x["fallback"]["path"]} for x in ml["limitations"]],
            "clues_linked": sum(1 for c in clues if c["status"] == "linked"),
            "dedup_both_origins": sum(1 for f in s["files"] if f["file_hash"] in drive_h
                                      and {o["channel"] for o in f["origins"]} == {"drive", "mail"}),
            "protected_exceptions": sum(1 for f in s["files"] if f["state"] == "password_protected"),
            "durable_intakes": len(s["files"])}


def want_of(run_exp):
    w = {k: run_exp[k] for k in ("pages", "messages", "folders_absent", "calls", "limitations", "attachments", "unique_attachment_files",
                                 "clues", "knowledge", "clues_linked", "notice_events", "knowledge_postings", "dedup_both_origins",
                                 "protected_exceptions", "out_of_scope_reads", "mailbox_writes", "durable_intakes")}
    if "intake" in run_exp:
        i, fin = S.intake_expectation(run_exp["intake"])
        i["clean_count"], i["final"] = run_exp["intake"]["clean_count"], fin
        w["intake"] = i
    w["clues"], w["knowledge"] = srt(w["clues"]), srt(w["knowledge"])
    return w


def run_batch(H, fx, run, host, conns, archive, neg):
    """One Owner-started intake: Drive files first, then each mailbox, then the files saved by hand for an unreachable
    mailbox; then the host reads every file and plans the batch. Returns the batch and the actual projection (before
    approval) and the connector counts of this run."""
    files = files_of(fx)
    batch = open_batch(host, fx)
    if run.get("drive_files"):
        host.cmd("intake_register_files", batch_id=batch, files=[drive_entry(files[n]) for n in run["drive_files"]])
        for n in run["drive_files"]:                       # bytes already in Drive: that file is the archive copy
            archive.known.setdefault(S.fhash(files[n]), files[n]["drive"])
    j0 = journal_ids(H)
    c0 = counts(conns.values(), archive)
    for mbn in run["mailboxes"]:
        def on_start(st, conn=conns[mbn]):
            neg.setdefault("calls_before_start", 0)
            neg["calls_before_start"] += len(conn.log)
        rid, outcome = host_mailbox(H, fx, host, batch, mbn, conns[mbn], archive, on_start)
        neg.setdefault("read_outcomes", {})[mbn] = outcome
    calls = delta(c0, counts(conns.values(), archive))
    j1 = journal_ids(H)
    if run.get("fallback_files"):
        host.cmd("intake_register_files", batch_id=batch, files=[drive_entry(files[n]) for n in run["fallback_files"]])
    host_read_files(H, fx, host, batch)
    s = H.q(H.owner, "intake_batch", batch_id=batch)
    act = mail_project(H, fx, run, s)
    act.update({"calls": calls, "notice_events": j1[0] - j0[0], "knowledge_postings": j1[1] - j0[1],
                "out_of_scope_reads": calls["out_of_scope_reads"], "mailbox_writes": calls["mailbox_writes"]})
    neg["knowledge_note_is"] = sorted({k["note_is"] for k in s["mail"]["knowledge"]})
    if s["files"]:
        H.cmd(host.cred, "intake_plan", batch_id=batch)
        ik = {"files": fx["mail"]["files"]}
        _, proj = S.project(H, fx, ik, batch)
        act["intake"] = proj
    return batch, act


def finish(H, fx, batch, act):
    _, states, clean, _ = S.approve_and_post(H, batch)
    act["intake"]["clean_count"] = len(clean)
    act["intake"]["final"] = {"balances": S.balances(H, fx["as_of"]), "movement_count": len(S.journals(H))}
    return states

# ------------------------------------------------------------------------------------------------ AT-BR-S09


@R.case("AT-BR-S09", "mail", "S09_mail.json")
def s09_mail(server, fx, exp):
    """The Owner starts an intake with Drive and Gmail. Zero connector calls before the start; three pages in the two
    folders; the January statement is one file with its Drive and mail origins; the payment notice is a clue linked to the
    statement line and adds no event; the protected February statement is an exception; the rate notice is knowledge; the
    promotional message (with an injected instruction) keeps nothing and nothing outside the two folders is read. Replaying
    every command, and running the host again on the same batch, keeps every count."""
    run = fx["mail"]["runs"]["s09"]
    want = want_of(exp["mail"]["s09"])
    H = setup(server, fx)
    conns, archive, neg = connectors(fx), Archive(), {}
    try:
        host = Host(H, H.s08_ai)
        batch, act = run_batch(H, fx, run, host, conns, archive, neg)
        snap = H.q(H.owner, "intake_batch", batch_id=batch)
        # every command again with its own key: the stored answer, nothing new
        same = True
        for name, key, body, r in host.sent:
            r2 = H.cmd(host.cred, name, key=key, **body)
            same = same and r2.get("replayed") is True and {k: v for k, v in r2.items() if k != "replayed"} == \
                {k: v for k, v in r.items() if k != "replayed"}
        # the host run again on the same batch (new keys): the read resumes, every page is known, no message is read again
        c0 = counts(conns.values(), archive)
        again = Host(H, H.s08_ai)
        st = {}
        host_mailbox(H, fx, again, batch, "owner-gmail", conns["owner-gmail"], archive, lambda x: st.update(x))
        c1 = delta(c0, counts(conns.values(), archive))
        snap2 = H.q(H.owner, "intake_batch", batch_id=batch)
        act["replay"] = {"commands_replayed_unchanged": same, "resumed": st.get("resumed"),
                         "calls": c1, "summary_unchanged": json.dumps(snap, sort_keys=True) == json.dumps(snap2, sort_keys=True),
                         "pages_changed": sum(1 for n, _, _, r in again.sent if n == "mail_record_page" and r["changed"])}
        want["replay"] = {"commands_replayed_unchanged": True, "resumed": True,
                          "calls": dict({k: 0 for k in c1}, list_messages=sum(want["pages"].values())),
                          "summary_unchanged": True, "pages_changed": 0}
        act["calls_before_start"], want["calls_before_start"] = neg.pop("calls_before_start"), 0
        finish(H, fx, batch, act)
        neg["connector_labels_listed"] = sorted({e[1] for c in conns.values() for e in c.log if e[0] == "list_messages"})
        return S.full_compare(want, act, neg, H, server)
    finally:
        H.close()


def content_scan(H, fx):
    """Rows of every Balnexa table whose text holds a provider message id, a mailbox address, a subject or the injected
    text. Only hashes and the mailbox label may be kept."""
    m = fx["mail"]
    marks = sorted({ref for ref in m["messages"]} | {mb["address"] for mb in m["mailboxes"].values()}
                   | {x["subject"] for x in m["messages"].values() if x.get("subject")} | {"SYNTHETIC-INJECTION"})
    hits, tables = {}, 0
    cx = psycopg.connect(h.dsn(H.server, "postgres", H.db), autocommit=True)
    try:
        rows = cx.execute("select n.nspname, c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace "
                          "where n.nspname like 'bnx%%' and c.relkind in ('r', 'p') order by 1, 2").fetchall()
        for ns, t in rows:
            try:
                n = cx.execute(f'select count(*) from "{ns}"."{t}" x where ' + " or ".join(["strpos(x::text, %s) > 0"] * len(marks)),
                               marks).fetchone()[0]
            except psycopg.Error as e:
                hits[f"{ns}.{t}"] = f"unreadable: {type(e).__name__}"
                continue
            tables += 1
            if n:
                hits[f"{ns}.{t}"] = n
    finally:
        cx.close()
    return tables, hits


@R.case("AT-BR-S09", "scope", "S09_mail.json")
def s09_scope(server, fx, exp):
    """What Balnexa refuses, whatever a host sends: a folder other than the two (INBOX, @banking, a name with a trailing
    space), a message no page of this read listed, a page out of order or listed differently, message text, a clue on an
    account the connection was not given, a read ended as complete while pages or messages are missing. No catalog tool and
    no Executor provider can write to a mailbox. After an honest run no table holds a message id, address, subject or the
    injected text."""
    H = setup(server, fx)
    conns, archive, neg = connectors(fx), Archive(), {}
    act = {}
    try:
        ai = H.s08_ai
        host = Host(H, ai)
        batch = open_batch(host, fx)
        e = lambda code, name, **b: S.code(C1.expect_err(H.cmd, code, ai, name, **b), code)   # noqa: E731
        act["no_read_yet"] = e("NOT_FOUND", "mail_record_page", read_id="00000000-0000-4000-8000-000000000000", folder="@Banking",
                               page_no=1, message_refs=[], is_last=True)
        act["start_unknown_batch"] = e("NOT_FOUND", "mail_read_start", batch_id="00000000-0000-4000-8000-000000000000",
                                       mailbox_ref="owner-gmail", provider="gmail")
        act["mailbox_address_refused"] = e("VALIDATION_FAILED", "mail_read_start", batch_id=batch,
                                           mailbox_ref=fx["mail"]["mailboxes"]["owner-gmail"]["address"], provider="gmail")
        rid = host.cmd("mail_read_start", batch_id=batch, mailbox_ref="owner-gmail", provider="gmail")["read_id"]
        for label in ("INBOX", "@banking", "@Banking ", "Banking", "@Banking/Sub"):
            act[f"folder[{label}]"] = e("OUT_OF_SCOPE_FOLDER", "mail_record_page", read_id=rid, folder=label, page_no=1,
                                        message_refs=["msg-s09-inbox-stmt"], is_last=True)
        mb = fx["mail"]["mailboxes"]["owner-gmail"]["folders"]
        act["page_gap"] = e("PAGE_ORDER", "mail_record_page", read_id=rid, folder="@Banking", page_no=2, message_refs=mb["@Banking"][1],
                            is_last=True)
        p1 = host.cmd("mail_record_page", read_id=rid, folder="@Banking", page_no=1, message_refs=mb["@Banking"][0], is_last=False)
        act["page_again_changed"] = H.cmd(ai, "mail_record_page", read_id=rid, folder="@Banking", page_no=1,
                                          message_refs=mb["@Banking"][0], is_last=False)["changed"]
        act["page_listed_differently"] = e("PAGE_CONFLICT", "mail_record_page", read_id=rid, folder="@Banking", page_no=1,
                                           message_refs=mb["@Banking"][0][:1], is_last=False)
        act["to_read"] = p1["to_read"]
        act["unlisted_message"] = e("MESSAGE_NOT_LISTED", "mail_record_message", read_id=rid, message_ref="msg-s09-inbox-stmt",
                                    kind="not_financial")
        act["message_text_field"] = e("VALIDATION_FAILED", "mail_record_message", read_id=rid, message_ref="msg-s09-notice-pay",
                                      kind="transaction_notice", body="Card payment of 250.00",
                                      clues=[{"account_currency_id": H.s08_acid["A"], "date": "2026-01-20", "amount": "-250.00"}])
        act["clue_on_unconsented_account"] = e("NOT_AVAILABLE", "mail_record_message", read_id=rid, message_ref="msg-s09-notice-pay",
                                               kind="transaction_notice",
                                               clues=[{"account_currency_id": H.s08_acid["Z"], "date": "2026-01-20", "amount": "-250.00"}])
        act["clue_on_other_notice"] = e("VALIDATION_FAILED", "mail_record_message", read_id=rid, message_ref="msg-s09-notice-pay",
                                      kind="other_notice",
                                      clues=[{"account_currency_id": H.s08_acid["A"], "date": "2026-01-20", "amount": "-250.00"}])
        act["document_without_attachment"] = e("VALIDATION_FAILED", "mail_record_message", read_id=rid, message_ref="msg-s09-stmt-jan",
                                               kind="document")
        act["complete_too_early"] = e("MAIL_READ_INCOMPLETE", "mail_read_end", read_id=rid, outcome="complete")
        act["unreachable_without_reason"] = e("VALIDATION_FAILED", "mail_read_end", read_id=rid, outcome="unreachable")
        with H.definer() as cx:
            act["messages_recorded_by_refusals"] = cx.execute("select count(*) from bnx.mail_message").fetchone()[0]
            tools = [r[0] for r in cx.execute("select core_function from bnx.catalog_entries() where core_function like '%%mail%%' order by 1")]
            act["mail_intake_tools"] = [t for t in tools if t.startswith("bnx.cmd_mail_") or t.startswith("bnx.q_mail_")]
            act["mailbox_write_tools"] = [t for t in tools if any(w in t for w in WRITE_WORDS)]
            neg["other_mail_tools"] = [t for t in tools if t not in act["mail_intake_tools"]]   # legacy Executor source registry
            act["route_functions"] = cx.execute("select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace "
                                                "where n.nspname = 'bnx' and p.proname in ('cmd_set_mail_route', 'q_mail_routes', "
                                                "'mail_route_folder')").fetchone()[0]
        sys.path.insert(0, os.path.join(R.ROOT, "apps", "executor"))
        from bnx_exec import providers as P                      # noqa: E402 - the Executor package, imported for its classes
        # 9086: the Executor has no mailbox provider at all (Owner decision 2026-12-17); none of its classes may write mail
        mail_classes = [getattr(P, n) for n in dir(P) if "mail" in n.lower() and isinstance(getattr(P, n), type)]
        act["executor_write_methods"] = sorted(n for c in mail_classes for n in dir(c)
                                               if any(w in n.lower() for w in WRITE_WORDS) and not n.startswith("__"))
        act["connector_write_methods"] = sorted(n for n in vars(Connector) if any(w in n.lower() for w in WRITE_WORDS))
        # an honest, complete run in a second batch, then the content scan over every table
        b2, _ = run_batch(H, fx, fx["mail"]["runs"]["s09"], Host(H, ai), conns, archive, neg)
        tables, hits = content_scan(H, fx)
        act["content_hits"] = hits
        act["tables_scanned_at_least_100"] = tables >= 100
        neg["tables_scanned"] = tables
        want = {"no_read_yet": "NOT_FOUND", "start_unknown_batch": "NOT_FOUND", "mailbox_address_refused": "VALIDATION_FAILED",
                **{f"folder[{x}]": "OUT_OF_SCOPE_FOLDER" for x in ("INBOX", "@banking", "@Banking ", "Banking", "@Banking/Sub")},
                "page_gap": "PAGE_ORDER", "page_again_changed": False, "page_listed_differently": "PAGE_CONFLICT", "to_read": [0, 1],
                "unlisted_message": "MESSAGE_NOT_LISTED", "message_text_field": "VALIDATION_FAILED",
                "clue_on_unconsented_account": "NOT_AVAILABLE", "clue_on_other_notice": "VALIDATION_FAILED",
                "document_without_attachment": "VALIDATION_FAILED", "complete_too_early": "MAIL_READ_INCOMPLETE",
                "unreachable_without_reason": "VALIDATION_FAILED", "messages_recorded_by_refusals": 0, "mail_intake_tools": MAIL_TOOLS, "mailbox_write_tools": [],
                "route_functions": 0, "executor_write_methods": [], "connector_write_methods": [], "content_hits": {},
                "tables_scanned_at_least_100": True}
        return S.full_compare(want, act, neg, H, server)
    finally:
        H.close()

# ------------------------------------------------------------------------------------------------ AT-BR-S29


@R.case("AT-BR-S29", "pagination", "S29_mail_connector.json")
def s29_pagination(server, fx, exp):
    """Two authorized folders with three pages each, one page failing once: the exact six pages are recorded, the failed
    page is listed again, no other label is listed. The February statement attached twice is one file with two mail
    origins and one archive copy: one durable intake per unique attachment. The March HTML body is a source document. A
    second intake lists the folders again, reads no message and adds no file."""
    run = fx["mail"]["runs"]["pagination"]
    rexp = exp["mail"]["pagination"]
    want = want_of(rexp)
    H = setup(server, fx)
    conns, archive, neg = connectors(fx), Archive(), {}
    try:
        host = Host(H, H.s08_ai)
        batch, act = run_batch(H, fx, run, host, conns, archive, neg)
        act["calls_before_start"], want["calls_before_start"] = neg.pop("calls_before_start"), 0
        neg["retried_page"] = [e for e in conns["owner-gmail"].log if e[0] == "list_messages" and e[2] == "2"]
        finish(H, fx, batch, act)
        # the second intake: a new batch, the same mailbox
        c0 = counts(conns.values(), archive)
        b2 = open_batch(Host(H, H.s08_ai), fx, "Synthetic intake with mail again")
        h2 = Host(H, H.s08_ai)
        host_mailbox(H, fx, h2, b2, "owner-gmail", conns["owner-gmail"], archive)
        c1 = delta(c0, counts(conns.values(), archive))
        s2 = H.q(H.owner, "intake_batch", batch_id=b2)
        r2 = s2["mail"]["reads"][0]
        pages2 = {}
        for p in r2["pages"]:
            pages2[f"owner-gmail:{p['folder']}"] = pages2.get(f"owner-gmail:{p['folder']}", 0) + 1
        act["repeat"] = {"pages": pages2, "calls": c1, "messages_read": c1["get_message"], "attachments": len(s2["mail"]["attachments"]),
                         "already_read": r2["already_read"], "files": len(s2["files"]), "state": r2["state"]}
        want["repeat"] = dict(rexp["repeat"], files=0, state="complete")
        return S.full_compare(want, act, neg, H, server)
    finally:
        H.close()


@R.case("AT-BR-S29", "fallback", "S29_mail_connector.json")
def s29_fallback(server, fx, exp):
    """A personal Outlook mailbox the connector cannot read: one refused attempt, the read ends unreachable with its reason,
    the batch shows the limitation and the manual file path, and the statement the Owner saves to Drive is read, checked
    and posted like any other file. A further page or a complete ending is refused on the ended read."""
    run = fx["mail"]["runs"]["fallback"]
    want = want_of(exp["mail"]["fallback"])
    H = setup(server, fx)
    conns, archive, neg = connectors(fx), Archive(), {}
    try:
        host = Host(H, H.s08_ai)
        batch, act = run_batch(H, fx, run, host, conns, archive, neg)
        act["calls_before_start"], want["calls_before_start"] = neg.pop("calls_before_start"), 0
        rid = H.q(H.owner, "intake_batch", batch_id=batch)["mail"]["reads"][0]["read_id"]
        ai = H.s08_ai
        act["page_after_end"] = S.code(C1.expect_err(H.cmd, "READ_ENDED", ai, "mail_record_page", read_id=rid, folder="@Banking",
                                                     page_no=1, message_refs=["msg-s29-ol1"], is_last=True), "READ_ENDED")
        act["complete_after_unreachable"] = S.code(C1.expect_err(H.cmd, "READ_ENDED", ai, "mail_read_end", read_id=rid,
                                                                 outcome="complete"), "READ_ENDED")
        act["same_end_again_changed"] = H.cmd(ai, "mail_read_end", read_id=rid, outcome="unreachable",
                                              reason="connector_unsupported")["changed"]
        want.update({"page_after_end": "READ_ENDED", "complete_after_unreachable": "READ_ENDED", "same_end_again_changed": False})
        finish(H, fx, batch, act)
        return S.full_compare(want, act, neg, H, server)
    finally:
        H.close()
