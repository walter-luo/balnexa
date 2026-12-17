# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP13 part 2 (migration 9087; BR V2.1 BR-AI-2, BR-AI-5, BR-AI-7, BR-BKP-4, BR-GEN-8; CR-02, CR-04, D6, D7).

AT-BR-HOST (host adapters, runtime-instruction versions)
  db          two host connections (claude_remote_mcp and chatgpt_plugin_mcp, each through its own registered OAuth client) with
              identical grants return equal canonical projections for the same queries (identity fields dropped); a credential of
              another instance is refused; an uncited tax claim and a tax slip outside the consented taxpayers are refused and a
              visible slip cites it; at every step at most one instruction version is active and its identity is the one the
              check accepts; a TEMPORARY version is active one second before its local-midnight boundary and not at it, the
              backstop tick logs EXPIRED once; rollback returns the prior revision and export hash and is logged; a stale skill
              copy is detected and the Owner is told once.
  gateway     the black-box cases "AT-BR-HOST equivalence" and "BB-B7-01" (DCR of both hosts' clients, identical consent,
              tools/list and tools/call equal; a token only on the instance and surface it was issued for).
AT-BR-S33 (operating log)
  sessions    simulated sessions of both hosts (tests/py/host_sim.py) with a mock Drive: the month Doc is read before the first
              ledger tool call; each end entry has the five parts and is appended once; Current status is replaced, not
              appended; a killed session is recorded as unfinished by the next session (same connection at once, another host's
              after 12 hours) and named in that session's entry; an entry with an excluded-field marker is refused and never
              written; an end without a write is refused; a figure cited only from the log is refused.
  job_lines   the unattended runner (tools/s4/scheduled_backup.py) at simulated firings across the turn of the year in
              America/Toronto: each backup run and the restore drill leave exactly one line in the month Doc of the instance's
              local month; the run at 23:30 local on 31 December goes to the December Doc and the first January run creates the
              one January Doc; a Doc the job may not write (drive.file scope, a Doc created outside Balnexa) leaves the line
              pending until the next run; a run whose result was lost is found by its marker (PRESENT) and never written twice;
              the job's own log lines carry no line text.
  repo_scan   the tracked files of the repository hold no operating-log content (job lines, dated five-part entries, links to a
              Google Doc or Drive folder other than synthetic ones); the scanner finds the lines of the job_lines run.
AT-BR-S34 (instance document formats)
  formats     the BR-GEN-8 format of each instance document class (apps/executor/bnx_exec/docformats.py) on a mock Drive: the
              right formats pass and a wrong one is named; skills and the AI-ENTRY template keep their byte SHA-256 (INDEX.csv);
              the runtime-instructions version table accepts Google Docs only.
  instructions the runtime-instructions check passes on the recorded revision id and export hash, fails (STALE) after an edit of
              the Doc until a new version is recorded and activated, and rollback returns the prior identity.
  backup_docs a backup with the instance's Google Docs and a restore into a new database: each Doc's export is reproduced byte for
              byte and the restored database's active instruction version names the same revision and export hash.

Whether each real host connector can read, edit or append to a Google Doc is a provider case (BR-GEN-8, §9.1), NOT_TESTED until
qualified per host. Synthetic data only; no account, credential or paid service is used."""
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

import psycopg

import harness as h
import run_br_acceptance as R
import run_s4_core2 as C2
import run_s4_core15 as C15
import br_cases_wp11 as W11
import br_cases_wp12 as W12
import host_sim
import mock_drive

sys.path.insert(0, os.path.join(h.ROOT, "apps", "executor"))
sys.path.insert(0, os.path.join(h.ROOT, "tools", "s4"))
from bnx_exec import bkp, docformats, restore, runner  # noqa: E402
import scheduled_backup  # noqa: E402

ROOT = h.ROOT
DOC = mock_drive.GOOGLE + "document"


# ------------------------------------------------------------------------------------------------------------- helpers
def refused(fn, *a, **kw):
    """(code, sqlstate) of a refused call; raises Mismatch when it succeeds"""
    try:
        fn(*a, **kw)
    except psycopg.Error as e:
        return (e.diag.message_primary or "").split(":")[0].split(" ")[0], e.sqlstate
    raise R.Mismatch(f"expected a refusal: {getattr(fn, '__name__', fn)} {a[1:2]}")


def tool_names(H):
    with H.definer() as cx:
        return {f: n for f, n in cx.execute("select function_name, note from bnx.function_scope where note is not null").fetchall()}


def definer_all(H, q, p=None):
    with H.definer() as cx:
        return cx.execute(q, p).fetchall()


def notifications(H, kind):
    return [r[0] for r in definer_all(H, "select (minimal_metadata->>'count')::int from bnx_intake.notification "
                                         "where minimal_metadata->>'kind' = %s order by created_at", (kind,))]


def household(server, prefix, opening=None):
    H = C2.active_household(server, prefix + uuid.uuid4().hex[:8])
    r = H.cmd(H.owner, "create_account", kind="bank_deposit", **H.inst("Synthetic Bank One"), label="Synthetic chequing",
              currencies=["CAD"])
    H.ac = r["account_currencies"][0]
    if opening:
        H.cmd(H.owner, "set_opening", account_currency_id=H.ac["account_currency_id"], anchor_date=opening["anchor_date"],
              amount=opening["amount"])
    return H


def mismatch(want, act):
    want, act = json.loads(json.dumps(want, default=str)), json.loads(json.dumps(act, default=str))
    if want != act:
        raise R.Mismatch(json.dumps({k: {"expected": want.get(k), "actual": act.get(k)} for k in sorted(set(want) | set(act))
                                     if want.get(k) != act.get(k)}, default=str)[:6000])
    return want, act


def canonical(v, drop):
    """a projection without the fields that name the connection that asked"""
    if isinstance(v, dict):
        return {k: canonical(x, drop) for k, x in sorted(v.items()) if k not in drop}
    if isinstance(v, list):
        return [canonical(x, drop) for x in v]
    return v


def sha(s):
    return hashlib.sha256(s.encode("utf-8")).hexdigest()


def subst(v, ph):
    """the fixture's placeholders ($AC, $P1, ...) replaced by the ids of this run"""
    if isinstance(v, dict):
        return {k: subst(x, ph) for k, x in v.items()}
    if isinstance(v, list):
        return [subst(x, ph) for x in v]
    return ph.get(v, v) if isinstance(v, str) else v


def excluded_values():
    """synthetic excluded-field values, built at run time so that no such value is stored in the repository: a fictional
    555 phone number, the 4111 test card number and a made-up street address"""
    phone = "-".join(["416", "555", "0199"])
    card = " ".join(["4111"] + ["1111"] * 3)                 # the public Luhn-valid test number; "4111" * 4 fails Luhn
    street = " ".join(["12", "Synthetic", "Street"])
    return {"PHONE": phone, "CARD_NUMBER": card, "ADDRESS": street}


# ------------------------------------------------------------------------------------------------------------- AT-BR-HOST
@R.case("AT-BR-HOST", "db", "HOST_adapters.json")
def host_db(server, fx, exp):
    E = fx["expect"]
    H = household(server, "bnx_br_host_", fx["opening"])
    other = None
    try:
        ac = H.ac["account_currency_id"]
        party = {n: H.cmd(H.owner, "create_party", kind="person", display_name=d)["party_id"] for n, d in sorted(fx["taxpayers"].items())}
        acc_id = str(definer_all(H, "select account_id from bnx.account_currency where id = %s", (ac,))[0][0])
        slip = {}
        for s in fx["slips"]:
            H.cmd(H.owner, "record_tax_slip", taxpayer_party_id=party[s["taxpayer"]], tax_year=s["tax_year"], slip_type=s["slip_type"],
                  account_id=acc_id, currency="CAD", amounts=s["amounts"], evidence_ref={"doc": "synthetic-slip-" + s["taxpayer"]})
            slip[s["taxpayer"]] = str(definer_all(H, "select id from bnx.tax_slip where taxpayer_party_id = %s", (party[s["taxpayer"]],))[0][0])
        cats = {}
        for e in fx["entries"]:
            if e["category"] not in cats:
                cats[e["category"]] = H.cmd(H.owner, "create_category", kind="expense", currency="CAD", name_en=e["category"])["ledger_account_id"]
            H.expense(H.owner, e["amount"], date=e["date"], ac=H.ac, cat=cats[e["category"]])
        grants = fx["grants"]
        hosts = {}
        for prof, cid in sorted(fx["hosts"].items()):
            hosts[prof], _ = host_sim.connect(H, prof, cid, grants["scopes"], [ac], taxpayer_ids=[party[t] for t in grants["taxpayers"]],
                                              document_classes=grants["document_classes"])
        lv = definer_all(H, "select version from bnx.ledger_state")[0][0]
        ph = {"$AC": ac, "$P1": party["P1"], "$P2": party["P2"]}
        # 1. equal canonical projections for identical grants and inputs (both hosts' answers, field by field)
        drop = set(fx["identity_fields"]) | set(fx["call_time_fields"])     # who asked, and when the answer was made
        proj, diff = {}, {}
        for qq in fx["queries"]:
            out = {p: canonical(H.q(c, qq["q"], **subst(qq["args"], ph)), drop) for p, c in sorted(hosts.items())}
            a, b = out.values()
            proj[qq["name"]] = a
            if a != b:
                diff[qq["name"]] = sorted(k for k in set(a) | set(b) if a.get(k) != b.get(k)) if isinstance(a, dict) else "differs"
        who = {p: H.q(c, "whoami") for p, c in hosts.items()}
        who_diff = sorted(k for k in set().union(*who.values()) if len({json.dumps(w.get(k), sort_keys=True) for w in who.values()}) > 1)
        # 2. a credential of another instance is refused here, and this instance's credential there
        other = household(server, "bnx_br_host2_")
        o_cred, _ = host_sim.connect(other, "claude_remote_mcp", "host-claude", ["finance.read"], [other.ac["account_currency_id"]])
        cross = [refused(H.q, o_cred, "whoami")[0], refused(other.q, hosts["claude_remote_mcp"], "whoami")[0]]
        # 3. citations: an uncited tax claim, a slip outside the consent, a visible slip, the log and an index summary
        cl = hosts["claude_remote_mcp"]
        cit = {
            "tax_uncited": H.q(cl, "citation_check", claim_kind="tax", citations=[{"kind": "ledger_version", "id": str(lv)}]),
            "tax_other_taxpayer": H.q(cl, "citation_check", claim_kind="tax", citations=[{"kind": "tax_slip", "id": slip["P2"]}]),
            "tax_cited": H.q(cl, "citation_check", claim_kind="tax", citations=[{"kind": "tax_slip", "id": slip["P1"]}]),
            "figure_log_only": H.q(cl, "citation_check", claim_kind="figure", citations=[{"kind": "operating_log", "id": "2026-12"}]),
            "figure_index_summary": H.q(cl, "citation_check", claim_kind="figure",
                                        citations=[{"kind": "ledger_version", "id": str(lv)}, {"kind": "index_summary", "id": "row-1"}]),
        }
        cit_act = {k: [v["status"], sorted(p["code"] for p in v["problems"])] for k, v in cit.items()}
        # 4. instruction versions: one active at every step, temporary expiry at its boundary, rollback, the event log
        ins = fx["instructions"]
        fid = ins["drive_file_id"]
        today = dt.datetime.now(dt.timezone.utc).astimezone(W11.TZ).date()
        states, one_active, expiry, rb = [], [], None, None

        def observe(label):
            st = H.q(H.owner, "runtime_instructions")
            act_v = (st["active"] or {}).get("version")
            n_active = sum(1 for v in st["versions"] if v["state"] == "ACTIVE")
            one_active.append(n_active == 1 and all(v["version"] == act_v for v in st["versions"] if v["state"] == "ACTIVE"))
            states.append([label, act_v, n_active])
            return st

        def active_at(t):
            return definer_all(H, "select (bnx.ri_active_event(%s, null)).version", (t,))[0][0]
        for step in ins["steps"]:
            if step["op"] == "record":
                who_ = H.owner if step["by"] == "owner" else hosts[step["by"]]
                kw = {k: step[k] for k in ("kind", "change_class", "reason", "issue_ref", "tests") if k in step}
                if "expires_in_days" in step:
                    kw["expires_on"] = (today + dt.timedelta(days=step["expires_in_days"])).isoformat()
                H.cmd(who_, "record_runtime_instructions", drive_file_id=fid, drive_revision_id=step["rev"], export_sha256=sha(step["text"]), **kw)
            elif step["op"] == "decide":
                H.cmd(H.owner, "decide_runtime_instructions", version=step["version"], decision=step["decision"])
            elif step["op"] == "probe_expiry":
                temp = [v for v in H.q(H.owner, "runtime_instructions")["versions"] if v["kind"] == "TEMPORARY"][0]
                boundary = dt.datetime.fromisoformat(temp["ends_at"])
                expiry = {"before": active_at(boundary - dt.timedelta(seconds=1)), "at": active_at(boundary)}
            elif step["op"] == "rollback":
                r = H.cmd(hosts[step["by"]], "rollback_runtime_instructions", reason=step["reason"])
                rb = {"to_revision": r["to"]["drive_revision_id"], "to_sha256": r["to"]["export_sha256"],
                      "from_revision": r["from"]["drive_revision_id"]}
            observe(step["label"])
        # a temporary version that ends tonight: the backstop tick after its boundary logs EXPIRED once
        tmp = ins["expiring"]
        H.cmd(H.owner, "record_runtime_instructions", drive_file_id=fid, drive_revision_id=tmp["rev"], export_sha256=sha(tmp["text"]),
              kind="TEMPORARY", change_class="ROUTINE", reason=tmp["reason"], expires_on=today.isoformat())
        observe("temporary today")
        ends = dt.datetime.fromisoformat(H.q(H.owner, "runtime_instructions")["active"]["ends_at"])
        tick = lambda t: H.worker.call("wrk_dispatch_watch", {"now": t.isoformat(), "backstop": True})["instructions_expired"]   # noqa: E731
        ticks = [tick(ends - dt.timedelta(minutes=1)), tick(ends + dt.timedelta(minutes=1)), tick(ends + dt.timedelta(minutes=2))]
        events = [[e["version"], e["event"]] for e in sorted(H.q(H.owner, "runtime_instructions")["events"], key=lambda e: e["seq"])]
        # 5. skill copies: a stale and an unknown copy are mismatches; the Owner is told once for the same report
        rel = [dict(s, sha256=sha(s["name"] + "@" + s["version"])) for s in fx["skills"]]
        h.as_definer_via_migrator(server, H.db, "select bnx.install_skill_release(%s, %s::jsonb)", (fx["release"], json.dumps(rel)))
        good = [{"name": s["name"], "version": s["version"], "sha256": s["sha256"]} for s in rel if s["status"] == "active"]
        stale = [dict(c, version="0.9.0", sha256=sha("synthetic old copy")) if c["name"] == fx["stale_skill"] else c for c in good]
        stale.append(dict(fx["unknown_copy"], sha256=sha("synthetic unknown copy")))
        rep = {"in_step": H.cmd(hosts["claude_remote_mcp"], "report_skill_copies", copies=good),
               "stale": H.cmd(hosts["chatgpt_plugin_mcp"], "report_skill_copies", copies=stale),
               "stale_again": H.cmd(hosts["chatgpt_plugin_mcp"], "report_skill_copies", copies=stale)}
        sk = {k: [v["mismatches"], sorted([x["name"], x["status"]] for x in v["skills"] if x["status"] not in ("IN_STEP", "NOT_HELD"))]
              for k, v in rep.items()}
        actual = {
            "projection_differences": diff, "other_instance_refused": cross, "citations": cit_act,
            "instruction_states": states, "one_active_always": all(one_active), "temporary_expiry": expiry,
            "rollback": rb, "expiry_ticks": ticks, "events": events,
            "skill_reports": sk, "skill_notifications": notifications(H, "SKILL_COPY_STALE"),
            "owner_cannot_report_copies": refused(H.cmd, H.owner, "report_skill_copies", copies=good)[0],
            "balance": proj["balances"]["balances"][0]["amount"],
        }
        want = dict(E, rollback={"to_revision": E["rollback"]["to_revision"], "to_sha256": sha(E["rollback"]["to_text"]),
                                 "from_revision": E["rollback"]["from_revision"]})
        want, actual = mismatch(want, actual)
        return {"expected": want, "actual": actual,
                "negative": {"projection_differences": diff, "whoami_differs_in": who_diff, "queries": sorted(proj),
                             "refused": "another instance's credential; an uncited tax claim; a slip outside the consent; the log and an "
                                        "index summary as evidence; an expired temporary version; a stale and an unknown skill copy; a "
                                        "copy report by the Owner", "provider_case": "live host qualification (registry)"}}
    finally:
        H.close()
        if other:
            other.close()


@R.case("AT-BR-HOST", "gateway")
def host_gateway(server, fx, exp):
    r = W12.node_run(server, ROOT, ["tests/blackbox/api.test.mjs"], "^(BB-AUTH-01|BB-API-01|BB-OAUTH-01|AT-BR-HOST|BB-B7-01) ", ["apps/worker/node_modules"])
    if r.get("status") == "NOT_TESTED":
        return r
    got = sorted(n.split(" ")[0] for n in r["passed"])
    want = ["AT-BR-HOST", "BB-API-01", "BB-AUTH-01", "BB-B7-01", "BB-OAUTH-01"]
    if got != want or r.get("failed"):
        raise R.Mismatch(f"node cases: passed {r['passed']}, failed {r.get('failed')}")
    return {"expected": {"node_cases": want}, "actual": {"node_cases": got, "names": r["passed"]},
            "negative": "a token on another instance or surface is refused (BB-B7-01); tool lists and results equal for both hosts"}


# ------------------------------------------------------------------------------------------------------------- AT-BR-S33
def entry_of(text, sid):
    seg = text.split("Session " + sid, 1)
    return seg[1].split("\nSession ", 1)[0] if len(seg) == 2 else ""


@R.case("AT-BR-S33", "sessions", "S33_operating_log.json")
def s33_sessions(server, fx, exp):
    S, E = fx["sessions"], fx["expect"]["sessions"]
    H = household(server, "bnx_br_s33s_")
    try:
        ac = H.ac["account_currency_id"]
        tn = tool_names(H)
        with mock_drive.MockServer() as m:
            g = m.g
            logf = g.folder("60-Daily-Log", g.folder("Balnexa_Data"))
            mk = lambda prof, cid: host_sim.SimHost(H, g, logf, prof, cid, S["scopes"], [ac], tn)    # noqa: E731
            claude, gpt = mk("claude_remote_mcp", "host-claude"), mk("chatgpt_plugin_mcp", "host-chatgpt")
            # a host that skips the log: its trace shows a ledger call before any log read
            rogue = mk("claude_remote_mcp", "host-claude-rogue")
            rogue.work(S["as_of"], [ac])
            # session 1 (Claude): read the log (the month Doc is created with its skeleton), start, work, end
            claude.start()
            claude.work(S["as_of"], [ac])
            s1 = claude.session
            e1 = claude.end(S["events"][0], S["status"][0])
            doc = claude.fid
            # session 2 (ChatGPT): killed before its end entry
            gpt.start()
            gpt.work(S["as_of"], [ac])
            s2 = gpt.session
            # session 3 (the same ChatGPT connection): session 2 is unfinished and named in this session's entry
            gpt.start()
            s3, unf3 = gpt.session, [u["session_id"] for u in gpt.unfinished]
            gpt.work(S["as_of"], [ac])
            e3 = gpt.end(S["events"][1], S["status"][1])
            # session 6: a second Claude connection, open while the next ChatGPT session starts
            claude2 = mk("claude_remote_mcp", "host-claude-2")
            claude2.start()
            s6, unf6 = claude2.session, [u["session_id"] for u in claude2.unfinished]
            # a Claude session started 13 hours ago that never ended
            stale = str(uuid.uuid4())
            with H.definer() as cx:
                cx.execute("insert into bnx.ai_session(session_id, connection_id, host_profile, member_id, started_at, log_month, "
                           "log_revision_id, log_export_sha256) select %s, s.connection_id, s.host_profile, s.member_id, now() - interval "
                           "'13 hours', s.log_month, s.log_revision_id, s.log_export_sha256 from bnx.ai_session s where s.session_id = %s",
                           (stale, s1))
                cx.commit()
            # session 7 (ChatGPT): the 13-hour-old Claude session is unfinished; the open session 6 is not
            gpt.start()
            s7, unf7 = gpt.session, [u["session_id"] for u in gpt.unfinished]
            # session 6 first writes an entry with excluded-field markers: refused by the check, never written
            bad_vals = excluded_values()
            rev_before = g.files[doc]["revisions"][-1]
            bad = claude2.end("Synthetic call notes: " + "; ".join(bad_vals[k] for k in S["bad_kinds"]), S["status"][2])
            rev_after = g.files[doc]["revisions"][-1]
            not_written = refused(claude2.end_unchanged)[0]
            e6 = claude2.end(S["events"][2], S["status"][2])
            e7 = gpt.end(S["events"][3], S["status"][3])
            text = g.doc_text(doc)
            again = H.cmd(gpt.cred, "ai_session_end", session_id=s7, log_revision_id=g.files[doc]["revisions"][-1],
                          log_export_sha256=host_sim.export_sha(text))
            closed = refused(H.cmd, gpt.cred, "ai_session_end", session_id=s2, log_revision_id="r99", log_export_sha256=sha("x"))[0]
            wrong_month = refused(H.cmd, claude.cred, "ai_session_start", log_month=S["wrong_month"], log_revision_id="r1",
                                  log_export_sha256=sha("x"))[0]
            owner_start = refused(H.cmd, H.owner, "ai_session_start", log_month=claude.month, log_revision_id="r1",
                                  log_export_sha256=sha("x"))[0]
            top = re.search(r"(?s)\nCurrent status\n(.*?)\n\nEntries\n", text).group(1)
            entries = re.findall(r"(?m)^Session ([0-9a-f-]{36}) \((\w+)\)$", text)
            log_fig = H.q(claude.cred, "citation_check", claim_kind="figure", citations=[{"kind": "operating_log", "id": claude.month}])
            sess = {x["session_id"]: x for x in H.q(H.owner, "ai_sessions", limit=20)["sessions"]}
            name = {s1: "s1", s2: "s2", s3: "s3", stale: "stale13h", s6: "s6", s7: "s7"}
            docs_in_folder = sorted(f["name"] for f in g.files.values() if logf in f["parents"])
        actual = {
            "log_read_before_ledger": [x.first_ledger_call_after_log_read() for x in (claude, gpt, claude2)],
            "rogue_detected": rogue.first_ledger_call_after_log_read() is False,
            "docs": [len(docs_in_folder), docs_in_folder == ["Balnexa_Daily_Log_" + claude.month]],
            "written": [e1["written"], e3["written"], bad["written"], e6["written"], e7["written"]],
            "refused_entry_problems": sorted(bad.get("problems") or []),
            "refused_entry_not_written": rev_before == rev_after and not any(v in text for v in bad_vals.values()),
            "end_without_write": not_written, "end_again": again["already"], "end_unfinished": closed,
            "start_wrong_month": wrong_month, "start_by_owner": owner_start,
            "unfinished_seen": {"s3": [name.get(x, x) for x in unf3], "s6": [name.get(x, x) for x in unf6], "s7": [name.get(x, x) for x in unf7]},
            "states": {name[k]: v["state"] for k, v in sess.items() if k in name},
            "unfinished_named_in_entry": [s2 in entry_of(text, s3), stale in entry_of(text, s7)],
            "entries": [[name.get(s, s), p] for s, p in entries],
            "parts_per_entry": sorted({sum(1 for p in host_sim.PARTS if ("\n" + p + "\n") in entry_of(text, s)) for s, _ in entries}),
            "current_status_sections": text.count("\nCurrent status\n") - len(entries),
            "log_only_figure": [log_fig["status"], sorted(p["code"] for p in log_fig["problems"])],
        }
        want = dict(E)
        actual["current_status_top_is_last"] = top == S["status"][3]
        want["current_status_top_is_last"] = True
        want, actual = mismatch(want, actual)
        return {"expected": want, "actual": actual,
                "negative": {"traces": {"claude": claude.trace, "chatgpt": gpt.trace, "claude2": claude2.trace, "rogue": rogue.trace},
                             "refused": "a ledger call before the log read (seen in the trace); an entry with excluded-field markers "
                                        "(not written); an end without a write; the end of an unfinished session; a start for another "
                                        "month; a start by the Owner; a figure cited from the log"}}
    finally:
        H.close()


class RecGateway(W11.SimGateway):
    """the Worker's lease and completion, keeping each OPLOG_APPEND result; with lose=True the result of an OPLOG_APPEND is
    lost after the job wrote the Doc (a crash between the append and the completion)"""
    def __init__(self, H, clock):
        super().__init__(H, clock)
        self.lose, self.oplog = False, []

    def complete(self, lease, stg_kind, payload):
        if lease.job_kind == "OPLOG_APPEND":
            self.oplog.append(payload)
            if self.lose:
                return {"status": "LOST_IN_TEST"}
        return super().complete(lease, stg_kind, payload)


LINE_RE = re.compile(r"^\d{4}-\d{2}-\d{2} \d{2}:\d{2} [A-Za-z_]+/[A-Za-z_]+ \| (BACKUP|RESTORE_DRILL) \| [A-Z_]+ \| [^|]* \| "
                     r"ref (BACKUP|RESTORE_DRILL):[0-9a-f-]{36}$")
S33_LAST = {}


@R.case("AT-BR-S33", "job_lines", "S33_operating_log.json")
def s33_job_lines(server, fx, exp):
    J, E = fx["job_lines"], fx["expect"]["job_lines"]
    dbdir = W11.DbDir(extra=False)
    K = C15.Keys()
    root = tempfile.mkdtemp(prefix="bnx-s33-")
    clock = W11.SimClock()
    rec = []
    try:
        with mock_drive.MockServer() as m:
            H = W11.world(server, fx, dbdir, events=False)
            try:
                g = m.g
                base = g.folder("Balnexa_Data")
                vault = g.folder("Balnexa backup vault", base)
                logf = g.folder("60-Daily-Log", base)
                om = J["owner_doc_month"]
                g.add("Balnexa_Daily_Log_" + om, logf, mime=DOC, body=J["owner_doc"].format(month=om))   # written by the Owner
                dw = {"vault": vault, "intake": None, "originals": {}, "docs": [("operating_log", logf)]}
                C15.register(H, K)
                W11.apply_upto(H, fx, "A")
                cfg, ctx = W11.exec_ctx(server, H, K, root, m, dw, dbdir, neon_on=False)
                gw = RecGateway(H, clock)
                bnd = definer_all(H, "select bnx.instance_month(%s), bnx.instance_month(%s), bnx.instance_tz()", tuple(J["boundary_instants"]))[0]
                for f in J["firings"]:
                    clock.set(W11.clock_at(f["date"], f["time"]))
                    g.docs_scope = f.get("scope", "documents")
                    gw.lose, n0 = bool(f.get("lose_result")), len(gw.oplog)
                    with W11.sim_time(clock):
                        rep = scheduled_backup.run(cfg, ctx, gw, gw, out=lambda *_: None)
                    W11.promote(H)
                    step = rep.get("OPLOG_APPEND", {})
                    res = sorted({x["result"] for p in gw.oplog[n0:] for x in p["lines"]})
                    rec.append({"at": f["date"] + " " + f["time"],
                                "steps": {k: [(r.get("status"), str(r.get("reason", ""))[:40]) for r in v.get("results", [])] for k, v in rep.items()},
                                "oplog": res or [str(r.get("reason", "")).split(":")[0] for r in step.get("results", [])] or [step.get("status")],
                                "failed": sorted({x.get("reason") for p in gw.oplog[n0:] for x in p["lines"] if x["result"] == "FAILED"}),
                                "pending_after": H.q(H.owner, "oplog_lines", limit=50)["pending"]})
                lines = definer_all(H, "select source_kind, source_id::text, log_month, line, append_result from bnx.oplog_line order by occurred_at")
                runs_ = definer_all(H, "select run_id::text, local_date::text, outcome from bnx.backup_run order by started_at")
                drills = definer_all(H, "select drill_id::text, outcome from bnx.restore_drill order by started_at")
                files = [f for f in g.files.values() if logf in f["parents"] and not f["trashed"]]
                text = {f["name"]: g.doc_text(f["id"]) for f in files}
                kinds = {("BACKUP", r[0]) for r in runs_} | {("RESTORE_DRILL", d[0]) for d in drills}
                month_of = {f"{k}:{sid}": mo for k, sid, mo, _, _ in lines}
                placed = {mk: sorted((n, t.count("ref " + mk)) for n, t in text.items() if t.count("ref " + mk)) for mk in month_of}
                ok_runs = [r for r in runs_ if r[2] == "VERIFIED"]
                leaked = [x for x in ctx.logs if re.search(r"ref (BACKUP|RESTORE_DRILL):| \| ", json.dumps(x, default=str))]
                app_bind = refused(H.app.call, "wrk_oplog_appended", str(uuid.uuid4()))[1]
                own_head = J["owner_doc"].format(month=om)
                actual = {
                    "boundary_months": [bnd[0], bnd[1]], "timezone": bnd[2],
                    "runs": [[r[1], r[2]] for r in runs_], "drills": [d[1] for d in drills],
                    "lines": len(lines), "one_line_per_run": {(k, s) for k, s, *_ in lines} == kinds and len(lines) == len(kinds),
                    "line_format": all(LINE_RE.match(ln) for _, _, _, ln, _ in lines),
                    "months": sorted({(mo, k) for k, _, mo, _, _ in lines}),
                    "first_run_month": month_of.get("BACKUP:" + ok_runs[0][0]) if ok_runs else None,
                    "each_line_once_in_its_month_doc": all(v == [("Balnexa_Daily_Log_" + month_of[mk], 1)] for mk, v in placed.items()),
                    "append_results": sorted(str(r[4]) for r in lines),
                    "docs": sorted([f["name"], bool(f.get("app_created"))] for f in files),
                    "owner_text_kept": text["Balnexa_Daily_Log_" + om].startswith("\ufeff" + own_head),
                    "pending_after_each_firing": [r["pending_after"] for r in rec],
                    "oplog_step": [r["oplog"] for r in rec],
                    "failed_reason": sorted({x for r in rec for x in r["failed"]}),
                    "pending_at_end": rec[-1]["pending_after"], "job_logs_carry_no_line_text": leaked == [],
                    "app_role_bind": app_bind,
                }
                S33_LAST.update(lines=[ln for _, _, _, ln, _ in lines], doc_text=text)
            finally:
                H.close()
        want = dict(E)
        want, actual = mismatch(want, actual)
        return {"expected": want, "actual": actual,
                "negative": {"firings": rec, "note": "a Doc the job may not write keeps the line pending (FAILED, retried at the next "
                             "firing); a lost result is found by its marker (PRESENT) and never written twice; the app role cannot "
                             "bind a result; the job's log holds no line text"}}
    finally:
        K.close()
        dbdir.close()
        shutil.rmtree(root, ignore_errors=True)


SCAN_RULES = [
    ("job_line", re.compile(r"\d{4}-\d{2}-\d{2} \d{2}:\d{2} [A-Za-z_]+/[A-Za-z_]+ \| (BACKUP|RESTORE_DRILL) \| [A-Z_]+ \| .* \| "
                            r"ref (BACKUP|RESTORE_DRILL):[0-9a-f]{8}-[0-9a-f]{4}-")),
    ("doc_link", re.compile(r"docs\.google\.com/document/d/(?!Synthetic|SYNTHETIC)[A-Za-z0-9_-]{20,}")),
    ("folder_link", re.compile(r"drive\.google\.com/drive/(u/\d+/)?folders/(?!Synthetic|SYNTHETIC)[A-Za-z0-9_-]{20,}")),
]
ENTRY_HEAD = re.compile(r"(?m)^Session [0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12} \([a-z_]+\)")
ENTRY_PARTS = ("Operating events", "Open items", "Unfinished work", "Planned items")


def scan_text(t):
    """the kinds of operating-log content in a text: a job line, a session entry (its heading followed by the parts), a link to
    a Google Doc or Drive folder that is not a synthetic test id"""
    hits = [name for name, rx in SCAN_RULES if rx.search(t)]
    for mo in ENTRY_HEAD.finditer(t):
        seg = t[mo.end():mo.end() + 4000]
        if all(re.search(r"(?m)^" + p + r"$", seg) for p in ENTRY_PARTS):
            hits.append("entry")
            break
    return hits


def scan_files(root, files):
    found = {}
    for f in files:
        p = os.path.join(root, f)
        if not f or not os.path.isfile(p) or os.path.islink(p) or os.path.getsize(p) > 5_000_000:
            continue
        try:
            t = open(p, encoding="utf-8").read()
        except (UnicodeDecodeError, OSError):
            continue
        hits = scan_text(t)
        if hits:
            found[f] = hits
    return found


@R.case("AT-BR-S33", "repo_scan", "S33_operating_log.json")
def s33_repo_scan(server, fx, exp):
    files = [f for f in subprocess.run(["git", "ls-files", "-z"], cwd=ROOT, capture_output=True, check=True).stdout.decode().split("\0") if f]
    found = scan_files(ROOT, files)
    # negative control: the scanner finds the content of a simulated log (job lines and a session entry), written to a
    # temporary file outside the repository and removed afterwards; and it ignores a synthetic test link
    sid = str(uuid.uuid4())
    entry = f"Session {sid} (claude_remote_mcp)\n" + "\n".join(f"{p}\nsynthetic" for p in host_sim.PARTS)
    lines = S33_LAST.get("lines") or [f"2027-12-31 23:00 America/Toronto | BACKUP | VERIFIED | tier LATEST | ref BACKUP:{uuid.uuid4()}"]
    tmp = tempfile.mkdtemp(prefix="bnx-s33scan-")
    try:
        samples = {"exported_log.txt": "\n".join(lines), "entry.md": entry,
                   "doc_link.md": "see https://docs.google.com/document/d/" + "1" + "aB3" * 10 + "/edit",
                   "synthetic_link.md": "see https://docs.google.com/document/d/SyntheticReviewNote31/edit"}
        for n, t in samples.items():
            with open(os.path.join(tmp, n), "w") as fh:
                fh.write(t)
        control = scan_files(tmp, sorted(samples))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    actual = {"repository_hits": found, "files_scanned_over_500": len(files) > 500, "control": control}
    want = {"repository_hits": {}, "files_scanned_over_500": True,
            "control": {"doc_link.md": ["doc_link"], "entry.md": ["entry"], "exported_log.txt": ["job_line"]}}
    want, actual = mismatch(want, actual)
    return {"expected": want, "actual": actual, "negative": {"control_lines": len(lines), "from_job_lines_run": bool(S33_LAST.get("lines")),
            "note": "the job lines of the job_lines run, a five-part session entry and a Doc link are found; a synthetic link is not"}}


# ------------------------------------------------------------------------------------------------------------- AT-BR-S34
@R.case("AT-BR-S34", "formats", "S34_document_formats.json")
def s34_formats(server, fx, exp):
    E = fx["expect"]["formats"]
    with mock_drive.MockServer() as m:
        g = m.g
        root = g.folder("Balnexa_Data")
        verdicts, imm = {}, []
        for d in fx["documents"]:
            fol = g.folder("Instance " + d["class"], root)
            if d["mime"] == DOC:
                fid = g.add(d["name"], fol, mime=DOC, body=d["text"] + "\n")
            elif d["mime"].startswith(mock_drive.GOOGLE):
                fid = g.add(d["name"], fol, mime=d["mime"], export=d["text"])
            else:
                fid = g.add(d["name"], fol, d["text"].encode(), mime=d["mime"])
            meta = g.meta(g.files[fid])
            verdicts[f"{d['class']}:{d['name']}"] = docformats.check(d["class"], meta)
            if docformats.FORMATS[d["class"]] == "IMMUTABLE" and docformats.format_of(meta) == "IMMUTABLE":
                imm.append(meta.get("sha256Checksum") == hashlib.sha256(d["text"].encode()).hexdigest())
    # repository Markdown: skills and the AI-ENTRY template keep their byte SHA-256 (skills/INDEX.csv)
    rows = [ln.split(",") for ln in open(os.path.join(ROOT, "skills", "INDEX.csv"), encoding="utf-8").read().splitlines() if ln.strip()]
    col = {k: i for i, k in enumerate(rows[0])}
    sk = [r[col["path"]].endswith(".md") and hashlib.sha256(open(os.path.join(ROOT, r[col["path"]]), "rb").read()).hexdigest() == r[col["sha256"]]
          for r in rows[1:]]
    tmpl = os.path.join(ROOT, "skills", "BALNEXA-AI-ENTRY.template.md")
    # the committed release manifest pins the same skills and the template's byte SHA-256 and configuration schema; a changed
    # template byte would no longer match the pin
    man = json.load(open(os.path.join(ROOT, "release", "manifest.json"), encoding="utf-8"))
    idx = [{"name": r[col["name"]], "version": r[col["version"]], "status": r[col["status"]], "sha256": r[col["sha256"]]} for r in rows[1:]]
    raw = open(tmpl, "rb").read()
    pin = man.get("ai_entry_template") or {}
    pinned = man.get("skills") == idx and pin.get("sha256") == hashlib.sha256(raw).hexdigest()
    one_byte_changed_matches = pin.get("sha256") == hashlib.sha256(raw + b" ").hexdigest()
    # the runtime-instructions version table accepts Google Docs only
    H = household(server, "bnx_br_s34f_")
    try:
        md = refused(h.as_definer_via_migrator, server, H.db,
                     "insert into bnx.runtime_instructions_version(version, drive_file_id, drive_revision_id, export_sha256, format, kind, "
                     "change_class, reason, recorded_by, recorded_via) values (1, 'SyntheticInstrDoc0001', 'r1', %s, 'MARKDOWN', 'BASE', "
                     "'ROUTINE', 'synthetic', %s, 'pwa')", (sha("x"), str(uuid.uuid4())))[1]
    finally:
        H.close()
    actual = {"verdicts": verdicts, "immutable_have_sha256": bool(imm) and all(imm), "skills_byte_sha256": bool(sk) and all(sk),
              "ai_entry_template_markdown": tmpl.endswith(".md") and os.path.exists(tmpl),
              "release_manifest_pins_skills_and_template": pinned, "ai_entry_template_schema": pin.get("schema"),
              "changed_template_matches_pin": one_byte_changed_matches,
              "classes": sorted(docformats.FORMATS), "version_table_refuses_markdown": md}
    want = dict(E)
    want, actual = mismatch(want, actual)
    return {"expected": want, "actual": actual, "negative": {"skills_checked": len(sk), "manifest_skills": len(man.get("skills") or []),
            "note": "a runtime-instructions file kept as Markdown on Drive, an operating log kept as a Sheet, an index kept as a Doc "
                    "and a tax package kept as a Doc are named with their wrong format; the version table refuses a non-Doc format"}}


@R.case("AT-BR-S34", "instructions", "S34_document_formats.json")
def s34_instructions(server, fx, exp):
    I, E = fx["instructions"], fx["expect"]["instructions"]
    H = household(server, "bnx_br_s34i_")
    try:
        tn = tool_names(H)
        with mock_drive.MockServer() as m:
            g = m.g
            fol = g.folder("Instance runtime_instructions", g.folder("Balnexa_Data"))
            fid = g.add(I["name"], fol, mime=DOC, body=I["v1"] + "\n")
            hosts = {p: host_sim.SimHost(H, g, fol, p, "host-" + p.split("_")[0], ["finance.read", "finance.draft"], [H.ac["account_currency_id"]], tn)
                     for p in sorted(host_sim.PROFILES)}
            cl, gp = hosts["claude_remote_mcp"], hosts["chatgpt_plugin_mcp"]

            def ident():
                return g.files[fid]["revisions"][-1], host_sim.export_sha(g.doc_text(fid))

            def check(host):
                r, s = ident()
                return H.q(host.cred, "runtime_instructions_check", drive_revision_id=r, export_sha256=s)["status"]
            seq = [["none", check(cl)]]
            r1, s1 = ident()
            H.cmd(H.owner, "record_runtime_instructions", drive_file_id=fid, drive_revision_id=r1, export_sha256=s1, kind="BASE",
                  change_class="ROUTINE", reason="Initial runtime instructions")
            seq.append(["recorded", check(cl), check(gp)])
            # an edit of the Doc (a new Drive revision and export): both hosts see STALE until a version is recorded and active
            f = g.files[fid]
            f["body"] = f["body"][:-1] + "\n" + I["edit"] + "\n"
            f["revisions"].append("r" + str(len(f["revisions"]) + 1))
            seq.append(["edited", check(cl), check(gp)])
            r2, s2 = ident()
            v2 = H.cmd(cl.cred, "record_runtime_instructions", drive_file_id=fid, drive_revision_id=r2, export_sha256=s2, kind="BASE",
                       change_class="OWNER_APPROVAL", reason="Clarify the statement step", issue_ref=I["issue_ref"], tests=I["tests"])["version"]
            seq.append(["recorded_pending", check(cl)])
            ai_decide = refused(H.cmd, cl.cred, "decide_runtime_instructions", version=v2, decision="APPROVE")[0]
            H.cmd(H.owner, "decide_runtime_instructions", version=v2, decision="APPROVE")
            seq.append(["approved", check(cl), check(gp)])
            # rollback: the prior identity applies again; the Doc as edited is no longer what the hosts may follow
            rb = H.cmd(cl.cred, "rollback_runtime_instructions", reason="Back to the first text")
            seq.append(["rolled_back_old_identity", H.q(cl.cred, "runtime_instructions_check", drive_revision_id=r1, export_sha256=s1)["status"]])
            seq.append(["rolled_back_current_doc", check(cl)])
            conflict = refused(H.cmd, H.owner, "record_runtime_instructions", drive_file_id=fid, drive_revision_id=r1, export_sha256=sha("other"),
                               kind="BASE", change_class="ROUTINE", reason="synthetic")[0]
            again = H.cmd(H.owner, "record_runtime_instructions", drive_file_id=fid, drive_revision_id=r1, export_sha256=s1, kind="BASE",
                          change_class="ROUTINE", reason="Initial runtime instructions")
            not_pending = refused(H.cmd, H.owner, "decide_runtime_instructions", version=v2, decision="REJECT")[0]
        actual = {"sequence": seq, "rollback_identity": [rb["to"]["drive_revision_id"] == r1, rb["to"]["export_sha256"] == s1],
                  "identity_conflict": conflict, "same_identity_again": again.get("already"), "decide_not_pending": not_pending,
                  "decide_by_ai": ai_decide}
        want = dict(E)
        want, actual = mismatch(want, actual)
        return {"expected": want, "actual": actual, "negative": "an edited Doc is STALE on both hosts; a pending version is not active; "
                                                                 "another hash for a recorded revision, a decision on a decided version and "
                                                                 "a decision by an AI host are refused"}
    finally:
        H.close()


@R.case("AT-BR-S34", "backup_docs", "S34_document_formats.json")
def s34_backup_docs(server, fx, exp):
    B, E = fx["backup_docs"], fx["expect"]["backup_docs"]
    dbdir = W11.DbDir(extra=False)
    K = C15.Keys()
    root = tempfile.mkdtemp(prefix="bnx-s34-")
    clock = W11.SimClock()
    tgt, act = None, {}
    world = {"accounts": {"A": {"currency": "CAD", "institution": "Synthetic Bank One", "kind": "bank_deposit"}}, "events": []}
    try:
        with mock_drive.MockServer() as m:
            H = W11.world(server, world, dbdir, events=False)
            try:
                g = m.g
                base = g.folder("Balnexa_Data")
                vault = g.folder("Balnexa backup vault", base)
                folders, recorded = {}, {}
                for d in B["documents"]:
                    fol = folders.setdefault(d["kind"], g.folder("Instance " + d["kind"], base))
                    if d["mime"] == DOC:
                        fid = g.add(d["name"], fol, mime=DOC, body=d["text"] + "\n")
                        for _ in range(d.get("edits", 0)):
                            f = g.files[fid]
                            f["body"] = f["body"][:-1] + "\nSynthetic edit\n"
                            f["revisions"].append("r" + str(len(f["revisions"]) + 1))
                        recorded[d["kind"]] = (fid, g.files[fid]["revisions"][-1], host_sim.export_sha(g.doc_text(fid)))
                    else:
                        fid = g.add(d["name"], fol, mime=d["mime"], export=d["text"])
                        recorded[d["kind"]] = (fid, g.files[fid]["revisions"][-1], sha(d["text"]))
                rid, rrev, rsha = recorded["runtime_instructions"]
                H.cmd(H.owner, "record_runtime_instructions", drive_file_id=rid, drive_revision_id=rrev, export_sha256=rsha, kind="BASE",
                      change_class="ROUTINE", reason="Synthetic instructions for the backup check")
                C15.register(H, K)
                dw = {"vault": vault, "docs": sorted(folders.items())}
                cfg, ctx = W11.exec_ctx(server, H, K, root, m, dw, dbdir, neon_on=False)
                gw = W11.SimGateway(H, clock)
                clock.set(W11.clock_at(B["date"], "03:15"))
                with W11.sim_time(clock):
                    runner.run_items(ctx, gw, gw, "BACKUP", [None])
                W11.promote(H)
                ref = H.app.call("q_backup_status", H.owner, {})["reference"]
                instance = H.uid
            finally:
                H.close()
            prov = restore.LocalProvisioner(h.SERVERS[server], "postgres", dbdir.root, "bnx_brr_")
            tgt = "bnx_brr_s34_" + uuid.uuid4().hex[:8]
            out = os.path.join(root, "restored")
            rep = bkp.restore_into(ctx.vault, ref["object_name"], K.owner_id, prov, tgt, out, tempfile.mkdtemp(dir=root),
                                   expect_instance=instance, expect_sha256=ref["object_sha256"])
        mf = json.load(open(os.path.join(out, "manifest.json")))
        docs = {d["kind"]: d for d in mf["documents"]}
        for kind, (fid, rev, sh) in sorted(recorded.items()):
            d = docs.get(kind) or {}
            body = open(os.path.join(out, d["member"]), "rb").read() if d.get("member") else b""
            act[kind] = {"export": d.get("export"), "revision_equal": d.get("revision_id") == rev,
                         "restored_export_sha256_equal": hashlib.sha256(body).hexdigest() == sh}
        with psycopg.connect(h.dsn(server, "postgres", tgt), autocommit=True) as cx:
            row = cx.execute("select drive_revision_id, export_sha256 from bnx.runtime_instructions_version order by version desc limit 1").fetchone()
        act["restored_db_identity"] = [row[0] == rrev, row[1] == rsha] if row else None
        act["backup_complete"] = rep["complete"]
    finally:
        if tgt:
            W11.drop_db(server, tgt)
        K.close()
        dbdir.close()
        shutil.rmtree(root, ignore_errors=True)
    want = dict(E)
    want, act = mismatch(want, act)
    return {"expected": want, "actual": act, "negative": "a Doc edited after creation is backed up at its latest revision; each "
                                                          "restored export equals the Drive export byte for byte"}
