# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-S14, AT-BR-S20, AT-BR-S35 (WP12 part 2; BR V2.1 BR-MEM-1..3, BR-PWA-3, BR-PWA-7; CR-SU, D2, D2a, D8).

AT-BR-S14 (member view grant, refusals, revocation; D2a: no member offline cache)
  grants_db  the Core alone, through the runtime roles: a viewer invited after two accounts exist sees only the account the Owner
             granted, its totals and a report labelled partial (GRANTS); a read of the other account, a post, a correction, an
             approval, a self-grant, a grant edit and an invitation are refused with the pinned code and no hint of the other
             account; the refusal audit (bnx.wrk_audit_access_refusal, 9085) is callable by bnx_worker only, validates its input,
             never records an unknown credential and keeps only tool and code; the first read after revocation is refused; the
             ledger fingerprint is unchanged and the audit chain verifies.
  gateway    the black-box case "AT-BR-S14 gateway": the same over REST, /oauth/authorize and MCP, each refusal audited once as
             access_refused with the viewer, the channel, the tool and the code.
  pwa        the headless PWA case "AT-BR-S14 PWA": a member and a viewer session leave zero ledger rows on the device (IndexedDB
             and Cache Storage), offline they see no figure, and the viewer's home says the totals are partial.
AT-BR-S20 (offline entries; Owner decision 2026-11-12: only drafts are queued offline)
  notes_db   the Core alone: one receipt per logical key (a replay returns the first receipt and creates nothing), a changed body
             under the same key is IDEMPOTENCY_CONFLICT, an Unresolved Funds note edit from an old version is NOTE_CONFLICT and
             leaves the server version unchanged; nothing is posted.
  pwa        the headless PWA cases "AT-OFF-01" and "AT-BR-S20 offline".
AT-BR-S35 (logo)
  drive      the Core and the production Executor job LOGO_ARCHIVE against a local Drive v3 mock: the three accepted images of the
             fixture are stored with the SHA-256 of their bytes, the refused ones are refused with the pinned errors, each Drive
             copy holds the same bytes and is bound only when Drive's SHA-256 equals the stored one (a failed copy and a mismatched
             SHA-256 leave the logo without a copy, and the next run copies it once); switching the logo changes no ledger row
             and no report projection.
  gateway    the black-box case "BB-LOGO-01" (GET /app/logo bytes, headers, ETag; pinned API errors; no MCP tool).
  pwa        the headless PWA case "AT-BR-S35 logo".

No account, credential or paid service is used: the Drive is tests/py/mock_drive.py; every value is synthetic."""
import base64
import hashlib
import json
import os
import shutil
import struct
import sys
import tempfile
import uuid
import zlib
from decimal import Decimal

import psycopg

import harness as h
import run_br_acceptance as R
import run_s4_core1 as C1
import run_s4_core2 as C2
import run_s4_core15 as C15
import br_cases_wp12 as W12
import mock_drive

sys.path.insert(0, os.path.join(h.ROOT, "apps", "executor"))
from bnx_exec import __main__ as exec_main, runner  # noqa: E402

PWA_NEED = ["apps/worker/node_modules", "tests/pwa/node_modules/playwright", "tests/pwa/node_modules/axe-core"]
BB_NEED = ["apps/worker/node_modules"]
PWA_DIR = os.path.join(h.ROOT, "tests", "pwa")


def refused(fn, *a, **kw):
    """(SQLSTATE, error code, whole message) of an expected refusal; ('ok', None, None) when the call succeeded"""
    try:
        fn(*a, **kw)
    except psycopg.Error as e:
        m = e.diag.message_primary or ""
        return e.sqlstate, m.split(":")[0].split()[0] if m else "", m + " " + (e.diag.message_detail or "")
    return "ok", None, None


def fingerprint(H):
    with H.definer() as cx:
        return cx.execute(C1.FP_SQL).fetchone()[0]


def definer_one(H, q, p=None):
    with H.definer() as cx:
        return cx.execute(q, p).fetchone()


def node_case(server, files, cwd, pattern, need, cases, negative):
    r = W12.node_run(server, cwd, files, pattern, need)
    if r.get("status") == "NOT_TESTED":
        return r
    names = r["passed"]
    got = {c: sum(1 for n in names if n.startswith(c)) for c in cases}
    want = {c: 1 for c in cases}
    if got != want:
        raise R.Mismatch(json.dumps({"expected": want, "actual": got, "names": names}))
    return {"expected": {"node_cases": want}, "actual": {"node_cases": got, "names": names}, "negative": negative}


def household(server, prefix):
    """an active synthetic household (Owner, member) with the S4 configuration, on a fresh database"""
    return C2.active_household(server, prefix + uuid.uuid4().hex[:8])


def bank(H, label, opening):
    r = H.cmd(H.owner, "create_account", kind="bank_deposit", **H.inst("Synthetic Bank"), label=label, currencies=["CAD"])
    ac = r["account_currencies"][0]
    H.cmd(H.owner, "set_opening", account_currency_id=ac["account_currency_id"], anchor_date="2026-01-01", amount=opening)
    return r["account_id"], ac


def expense_lines(ac, cat, amt):
    return [{"ledger_account_id": ac["ledger_account_id"], "currency": "CAD", "amount": f"-{amt}"},
            {"ledger_account_id": cat, "currency": "CAD", "amount": amt}]


# ------------------------------------------------------------------------------------------------------------ AT-BR-S14
@R.case("AT-BR-S14", "grants_db")
def s14_grants_db(server, fx, exp):
    H = household(server, "bnx_br_s14_")
    try:
        joint_id, joint = bank(H, "Synthetic joint chequing", "300.00")
        hidden_id, hidden = bank(H, "Synthetic private savings", "777.77")
        groc = H.cmd(H.owner, "create_category", kind="expense", currency="CAD", name_en="Groceries")["ledger_account_id"]
        H.cmd(H.owner, "post_transaction", economic_type="consumption_expense", transaction_date="2026-02-02",
              description="Synthetic groceries", lines=expense_lines(joint, groc, "20.00"))
        vid = H.cmd(H.owner, "invite_member", display_name="Viewer C", role="viewer", google_sub="g-viewer-s14")["member_id"]
        H.cmd(H.owner, "set_grant", member_id=vid, account_id=joint_id, can_view=True, can_post=False)
        V = H.login("g-viewer-s14")
        fp0 = fingerprint(H)
        draft = H.cmd(H.owner, "draft_create_transaction", account_currency_id=joint["account_currency_id"], transaction_date="2026-02-03",
                      economic_type="consumption_expense", amount="-2.00", description="Synthetic Owner draft",
                      lines=expense_lines(joint, groc, "2.00"))
        posted = H.q(H.owner, "f2_transactions", account_currency_id=joint["account_currency_id"], date_from="2026-01-01",
                     date_to="2026-12-31")
        jid = next(r["journal_id"] for r in posted["rows"] if r.get("description") == "Synthetic groceries")

        # only the granted account, its totals, a report labelled partial
        la = H.q(V, "ledger_accounts")["accounts"]
        seen = sorted({a["label"] for a in la if a.get("account_currency_id") and a.get("kind") != "category"})
        f1v = H.q(V, "f1_balances", as_of="2026-12-31")["rows"]
        f1o = H.q(H.owner, "f1_balances", as_of="2026-12-31")["rows"]
        rp_v = H.q(V, "report", report_code="RP-01", as_of="2026-12-31")
        rp_o = H.q(H.owner, "report", report_code="RP-01", as_of="2026-12-31")
        hint = lambda s: ("777.77" in s) or ("private savings" in s)          # noqa: E731

        # refusals: a read of the other account, a post, a correction, an approval, a self-grant, a grant edit, an invitation
        attempts = {
            "read_other": (H.q, V, "f2_transactions", dict(account_currency_id=hidden["account_currency_id"], date_from="2026-01-01",
                                                           date_to="2026-12-31")),
            "post": (H.cmd, V, "post_transaction", dict(economic_type="consumption_expense", transaction_date="2026-02-04",
                                                        description="Synthetic viewer post", lines=expense_lines(joint, groc, "1.00"))),
            "correct": (H.cmd, V, "correct_transaction", dict(journal_id=jid, description="Synthetic viewer correction")),
            "approve": (H.cmd, V, "approve_plan", dict(plan_id=draft["plan_id"], plan_hash=draft["plan_hash"],
                                                       scope_digest=draft["scope_digest"])),
            "self_grant": (H.cmd, V, "set_grant", dict(member_id=vid, account_id=hidden_id, can_view=True, can_post=False)),
            "grant_edit": (H.cmd, V, "set_grant", dict(member_id=vid, account_id=joint_id, can_view=True, can_post=True)),
            "invite": (H.cmd, V, "invite_member", dict(display_name="Synthetic X", role="owner", google_sub="g-s14-x")),
        }
        out = {n: refused(fn, cred, name, **body) for n, (fn, cred, name, body) in attempts.items()}
        plan_state = H.q(H.owner, "draft_get_for_confirmation", plan_id=draft["plan_id"])["state"]

        # the refusal audit of the Gateway (9085 Part 4)
        n0 = definer_one(H, "select count(*) from bnx.audit_event where command = 'access_refused'")[0]
        app_call = refused(H.app.call, "wrk_audit_access_refusal", {"cred": V, "tool": "post_transaction", "code": "FORBIDDEN_ROLE"})
        bad_tool = refused(H.worker.call, "wrk_audit_access_refusal", {"cred": V, "tool": "Post Transaction", "code": "FORBIDDEN_ROLE"})
        bad_code = refused(H.worker.call, "wrk_audit_access_refusal", {"cred": V, "tool": "post_transaction", "code": "x"})
        no_cred = refused(H.worker.call, "wrk_audit_access_refusal", {"cred": {"kind": "session", "secret": "unknown-session"},
                                                                     "tool": "post_transaction", "code": "FORBIDDEN_ROLE"})
        n1 = definer_one(H, "select count(*) from bnx.audit_event where command = 'access_refused'")[0]
        for n, (_, _, name, _) in attempts.items():
            H.worker.call("wrk_audit_access_refusal", {"cred": V, "tool": name, "code": out[n][1]})
        trail = H.q(H.owner, "audit_trail", command="access_refused", limit=50)["events"]
        mine = [e for e in trail if e.get("member_id") == vid][::-1]
        viewer_trail = H.q(V, "audit_trail", command="access_refused", limit=50)["events"]      # a member sees only their own events

        # revocation: the first read after the grant is withdrawn is refused
        H.cmd(H.owner, "set_grant", member_id=vid, account_id=joint_id, can_view=False, can_post=False)
        after = refused(H.q, V, "f2_transactions", account_currency_id=joint["account_currency_id"], date_from="2026-01-01",
                        date_to="2026-12-31")
        f1_after = H.q(V, "f1_balances", as_of="2026-12-31")["rows"]
        fp1 = fingerprint(H)
        chain = definer_one(H, "select bnx.audit_verify()")[0]

        want_codes = {"read_other": ["P0404", "NOT_AVAILABLE"], "post": ["P0403", "FORBIDDEN_ROLE"], "correct": ["P0403", "FORBIDDEN_ROLE"],
                      "approve": ["P0403", "FORBIDDEN_ROLE"], "self_grant": ["P0403", "FORBIDDEN_ROLE"],
                      "grant_edit": ["P0403", "FORBIDDEN_ROLE"], "invite": ["P0403", "FORBIDDEN_ROLE"]}
        actual = {
            "viewer_accounts": seen,
            "viewer_f1": sorted((r["account_label"], r.get("amount") or r.get("balance")) for r in f1v),
            "owner_f1_joint": sorted((r["account_label"], r.get("amount") or r.get("balance")) for r in f1o
                                     if r["account_label"] == "Synthetic joint chequing"),
            "viewer_report_partial": (rp_v.get("completeness") or {}).get("partial_view"),
            "owner_report_partial": ((rp_o.get("completeness") or {}).get("partial_view") or {}).get("value"),
            "viewer_report_has_hint": hint(json.dumps(rp_v)),
            "refusals": {n: [s, c] for n, (s, c, _) in out.items()},
            "refusal_has_hint": sorted(n for n, (_, _, m) in out.items() if m and hint(m)),
            "plan_state_after_viewer_approval": plan_state,
            "audit_fn_by_app": app_call[0],
            "audit_fn_bad_tool": bad_tool[1], "audit_fn_bad_code": bad_code[1], "audit_fn_unknown_credential": no_cred[0],
            "audit_rows_from_invalid_calls": n1 - n0,
            "audited": [[e["channel"], e["subject"].get("tool"), e["subject"].get("code"), sorted(e["subject"])] for e in mine],
            "audit_trail_for_viewer": [len(viewer_trail), sorted({e.get("member_id") for e in viewer_trail})],
            "first_read_after_revocation": after[1],
            "viewer_f1_after_revocation": len(f1_after),
            "ledger_fingerprint_unchanged": fp0 == fp1,
            "audit_verify": chain,
        }
        tools = {n: name for n, (_, _, name, _) in attempts.items()}
        want = {
            "viewer_accounts": ["Synthetic joint chequing"],
            "viewer_f1": actual["owner_f1_joint"],
            "owner_f1_joint": [("Synthetic joint chequing", "280.00")],
            "viewer_report_partial": {"value": True, "reasons": ["GRANTS"]},
            "owner_report_partial": False,
            "viewer_report_has_hint": False,
            "refusals": want_codes,
            "refusal_has_hint": [],
            "plan_state_after_viewer_approval": "frozen",
            "audit_fn_by_app": "42501",
            "audit_fn_bad_tool": "VALIDATION_FAILED", "audit_fn_bad_code": "VALIDATION_FAILED", "audit_fn_unknown_credential": "P0401",
            "audit_rows_from_invalid_calls": 0,
            "audited": [["pwa", tools[n], c, ["code", "tool"]] for n, (_, c) in want_codes.items()],
            "audit_trail_for_viewer": [len(want_codes), [vid]],
            "first_read_after_revocation": "NOT_AVAILABLE",
            "viewer_f1_after_revocation": 0,
            "ledger_fingerprint_unchanged": True,
            "audit_verify": 0,
        }
        actual = json.loads(json.dumps(actual))
        want = json.loads(json.dumps(want))
        if actual != want:
            bad = {k: {"expected": want[k], "actual": actual.get(k)} for k in want if actual.get(k) != want[k]}
            raise R.Mismatch(json.dumps(bad)[:3000])
        return {"expected": want, "actual": actual,
                "negative": "a read of the ungranted account, a post, a correction, an approval, a self-grant, a grant edit and an "
                            "invitation by the viewer are refused with no hint of the other account; the audit function refuses the "
                            "app role, a malformed tool or code and an unknown credential, recording nothing; revocation applies on "
                            "the next read"}
    finally:
        H.close()


@R.case("AT-BR-S14", "gateway")
def s14_gateway(server, fx, exp):
    return node_case(server, ["tests/blackbox/api.test.mjs"], h.ROOT, "^(BB-AUTH-01|BB-API-01|BB-OAUTH-01|AT-BR-S14 gateway) ",
                     BB_NEED, ["AT-BR-S14 gateway"],
                     "REST reads outside the grant 404 NOT_AVAILABLE, writes, approvals, grants, invitations and AI consent 403 "
                     "FORBIDDEN_ROLE, all without a hint of the other account and each audited once (tool and code only); an AI "
                     "tool outside its consent is refused and audited on the mcp channel; the first read after revocation is refused")


@R.case("AT-BR-S14", "pwa")
def s14_pwa(server, fx, exp):
    return node_case(server, ["pwa.test.mjs"], PWA_DIR, "^AT-BR-S14 PWA ", PWA_NEED, ["AT-BR-S14 PWA"],
                     "after every screen a member and a viewer leave zero rows in the app's IndexedDB stores and no /api/ response "
                     "in Cache Storage; offline they see no balance, table or last-sync figure; the viewer sees only the granted "
                     "account and the partial label")


# ------------------------------------------------------------------------------------------------------------ AT-BR-S20
@R.case("AT-BR-S20", "notes_db")
def s20_notes_db(server, fx, exp):
    H = household(server, "bnx_br_s20_")
    try:
        _, ac = bank(H, "Synthetic chequing", "500.00")
        groc = H.cmd(H.owner, "create_category", kind="expense", currency="CAD", name_en="Groceries")["ledger_account_id"]
        item = H.cmd(H.owner, "open_unresolved", account_currency_id=ac["account_currency_id"], amount="-42.00",
                     transaction_date="2026-03-14", description="Synthetic unknown debit")["clearing_item_id"]
        fp0 = fingerprint(H)
        note = lambda: next(x for x in H.q(H.owner, "unresolved_notes", as_of="2026-12-31")["items"]     # noqa: E731
                            if x["clearing_item_id"] == item)
        plans = lambda: len(H.q(H.owner, "review_queue")["plans"])                                         # noqa: E731
        p0 = plans()
        # one receipt per logical key: an offline entry sent twice (a lost reply) is one draft
        body = dict(account_currency_id=ac["account_currency_id"], transaction_date="2026-03-15", economic_type="consumption_expense",
                    amount="-12.34", description="Synthetic offline entry", lines=expense_lines(ac, groc, "12.34"))
        k1 = "s-twenty-entry-one"
        d1 = H.cmd(H.owner, "draft_create_transaction", key=k1, **body)
        d1b = H.cmd(H.owner, "draft_create_transaction", key=k1, **body)
        changed = refused(H.cmd, H.owner, "draft_create_transaction", key=k1, **dict(body, amount="-12.35",
                                                                                       lines=expense_lines(ac, groc, "12.35")))
        p1 = plans()
        # the note: version 0 -> 1; the same key again replays; the same key with another note conflicts; an edit begun at 0
        # after another device saved version 1 is NOTE_CONFLICT and leaves version 1; an edit begun at 1 makes version 2
        n0 = note()["note_version"]
        s1 = H.cmd(H.owner, "set_unresolved_note", key="s-twenty-note-one", clearing_item_id=item, note="Asked the bank", base_version=0)
        s1b = H.cmd(H.owner, "set_unresolved_note", key="s-twenty-note-one", clearing_item_id=item, note="Asked the bank", base_version=0)
        key_conflict = refused(H.cmd, H.owner, "set_unresolved_note", key="s-twenty-note-one", clearing_item_id=item,
                               note="Another text", base_version=0)
        stale = refused(H.cmd, H.owner, "set_unresolved_note", key="s-twenty-note-two", clearing_item_id=item,
                        note="Offline edit from version zero", base_version=0)
        kept = note()
        s2 = H.cmd(H.owner, "set_unresolved_note", key="s-twenty-note-three", clearing_item_id=item, note="Bank answered",
                   base_version=1)
        rows = definer_one(H, "select count(*) from bnx.unresolved_note where clearing_item_id = %s", (item,))[0]
        bad = refused(H.cmd, H.owner, "set_unresolved_note", clearing_item_id=item, note=" leading space", base_version=2)
        fp1 = fingerprint(H)
        actual = {
            "draft_replay_same_plan": d1b.get("plan_id") == d1["plan_id"], "draft_replay_flag": bool(d1b.get("replayed")),
            "draft_changed_body": changed[1], "plans_added": p1 - p0,
            "note_versions": [n0, s1["version"], s1b["version"], s2["version"]], "note_replay_flag": bool(s1b.get("replayed")),
            "note_key_conflict": key_conflict[1], "note_stale_edit": [stale[0], stale[1]],
            "note_after_stale_edit": [kept["note"], kept["note_version"]], "note_rows": rows, "note_invalid": bad[1],
            "ledger_fingerprint_unchanged": fp0 == fp1,
        }
        want = {
            "draft_replay_same_plan": True, "draft_replay_flag": True, "draft_changed_body": "IDEMPOTENCY_CONFLICT", "plans_added": 1,
            "note_versions": [0, 1, 1, 2], "note_replay_flag": True, "note_key_conflict": "IDEMPOTENCY_CONFLICT",
            "note_stale_edit": ["P0409", "NOTE_CONFLICT"], "note_after_stale_edit": ["Asked the bank", 1], "note_rows": 2,
            "note_invalid": "VALIDATION_FAILED", "ledger_fingerprint_unchanged": True,
        }
        if actual != want:
            raise R.Mismatch(json.dumps({k: {"expected": want[k], "actual": actual.get(k)} for k in want if actual.get(k) != want[k]}))
        return {"expected": want, "actual": actual,
                "negative": "a changed body under a used key is IDEMPOTENCY_CONFLICT and creates nothing; a note edit begun from an "
                            "old version is NOTE_CONFLICT and keeps the server text and version; a note with a leading space is refused"}
    finally:
        H.close()


@R.case("AT-BR-S20", "pwa")
def s20_pwa(server, fx, exp):
    return node_case(server, ["pwa.test.mjs"], PWA_DIR, "^(AT-OFF-01|AT-BR-S20) ", PWA_NEED, ["AT-OFF-01", "AT-BR-S20"],
                     "a changed body or a conflicting note edit is shown as a conflict and changes nothing on the server; a storage "
                     "failure says not saved and keeps the form; no approval, correction or current report offline; another account "
                     "and sign-out leave zero rows of the previous Owner session")


# ------------------------------------------------------------------------------------------------------------ AT-BR-S35
def png_with_chunk(png, tag, data):
    """the PNG with one more ancillary chunk after IHDR (still a valid PNG of the same picture)"""
    chunk = struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    return png[:33] + chunk + png[33:]


def logo_bytes(fx):
    out = {a["name"]: base64.b64decode(a["base64"]) for a in fx["accepted"]}
    for r in fx["refused"]:
        if r["kind"] == "oversize":
            src = out[r["from"]]
            pad = r["size_bytes"] - len(src) - 12
            out[r["name"]] = png_with_chunk(src, b"bnXp", b"\0" * pad)
        else:
            out[r["name"]] = base64.b64decode(r["base64"])
    return out


def projections(H):
    """the ledger fingerprint and the report projections a logo change must not touch (timestamps removed)"""
    strip = lambda o: {k: strip(v) for k, v in o.items() if not k.endswith("_at")} if isinstance(o, dict) else \
        [strip(x) for x in o] if isinstance(o, list) else o                                                   # noqa: E731
    return {"fingerprint": fingerprint(H),
            "f1": strip(H.q(H.owner, "f1_balances", as_of="2026-12-31")),
            "rp01": strip(H.q(H.owner, "report", report_code="RP-01", as_of="2026-12-31"))}


def promoted(H, res):
    """the promoter's state and reason of each staged result (wrk_promote_staged returns the state only)"""
    with H.definer() as cx:
        rows = cx.execute("select state, result->>'reason' from bnx_intake.staging_payload where id = any(%s::uuid[]) order by staged_at",
                          (list(res),)).fetchall()
    return [f"{st}:{why}" if why else st for st, why in rows]


class TamperingCompleter(C15.WorkerShim):
    """the Worker's /exec/v1/complete, with the Drive SHA-256 of the result replaced (a copy Drive stored differently)"""
    def complete(self, lease, stg_kind, payload):
        if payload.get("drive_sha256"):
            payload = dict(payload, drive_sha256="0" * 64)
        return super().complete(lease, stg_kind, payload)


@R.case("AT-BR-S35", "drive", "S35_logos.json")
def s35_drive(server, fx, exp):
    H = household(server, "bnx_br_s35_")
    scratch = tempfile.mkdtemp(prefix="bnx-s35-")
    try:
        _, ac = bank(H, "Synthetic chequing", "250.00")
        groc = H.cmd(H.owner, "create_category", kind="expense", currency="CAD", name_en="Groceries")["ledger_account_id"]
        H.cmd(H.owner, "post_transaction", economic_type="consumption_expense", transaction_date="2026-04-04",
              description="Synthetic groceries", lines=expense_lines(ac, groc, "15.00"))
        files = logo_bytes(fx)
        before = projections(H)
        # the refused inputs: pinned errors, nothing stored
        refusals = {r["name"]: refused(H.cmd, H.owner, "logo_upload", content_base64=base64.b64encode(files[r["name"]]).decode())[1]
                    for r in fx["refused"]}
        sizes = {r["name"]: len(files[r["name"]]) for r in fx["refused"]}
        # the accepted images, each made active in turn
        up = []
        for a in fx["accepted"]:
            r = H.cmd(H.owner, "logo_upload", content_base64=base64.b64encode(files[a["name"]]).decode(), activate=True)
            act = H.q(H.owner, "logo_active")
            up.append({"name": a["name"], "sha256": r["sha256"], "media_type": r["media_type"], "size_bytes": r["size_bytes"],
                       "active": act.get("sha256"), "bytes_equal": base64.b64decode(act.get("content_base64") or "") == files[a["name"]]})
        ids = [x["logo_id"] for x in sorted(H.q(H.owner, "logo_list")["logos"], key=lambda x: x["uploaded_at"])]
        for lid in ids:                                                       # select each in turn
            H.cmd(H.owner, "logo_select", logo_id=lid)
        due0 = H.worker.call("wrk_exec_due", {"job_kind": "LOGO_ARCHIVE"})["items"]

        with mock_drive.MockServer() as m:
            root = m.g.folder("Balnexa")
            logos = m.g.folder("Instance logos", root)
            env = {"BNX_GATEWAY_URL": "shim", "BNX_EXEC_AUDIENCE": "shim", "BNX_SCRATCH": scratch}
            env |= m.env(docs=[("logos", logos)])
            cfg = runner.Config(env)
            missing = sorted(cfg.missing("LOGO_ARCHIVE"))
            ctx, _, _ = exec_main.build(cfg)                             # the production wiring; the Worker is the shim
            ctx.logos.c.backoff = 0.005
            logs = []
            ctx._log = logs.append                                       # the Executor's log lines, kept for the record
            shim = C15.WorkerShim(H)
            # 1. Drive refuses the first upload every time: COPY_FAILED, nothing bound
            m.g.fail_next[("POST", "/upload/drive/v3/files")] = [503] * (ctx.logos.c.retries + 1)
            code1, r1 = runner.run_items(ctx, shim, shim, "LOGO_ARCHIVE", [ids[0]])
            m.g.fail_next.clear()
            p1 = C15.promote_all(H)
            # 2. a result whose Drive SHA-256 differs from the stored one is not bound
            code2, r2 = runner.run_items(ctx, shim, TamperingCompleter(H), "LOGO_ARCHIVE", [ids[1]])
            p2 = C15.promote_all(H)
            due1 = H.worker.call("wrk_exec_due", {"job_kind": "LOGO_ARCHIVE"})["items"]
            # 3. the next run copies every logo still without a copy, once
            code3, r3 = runner.run_items(ctx, shim, shim, "LOGO_ARCHIVE", due1)
            p3 = C15.promote_all(H)
            due2 = H.worker.call("wrk_exec_due", {"job_kind": "LOGO_ARCHIVE"})["items"]
            in_folder = sorted((f["name"], hashlib.sha256(f["content"]).hexdigest(), f["trashed"])
                               for f in m.g.files.values() if logos in f["parents"])
            app_bind = refused(H.app.call, "wrk_logo_archived", str(uuid.uuid4()))
        db_rows = sorted(tuple(r) for r in h.as_definer_via_migrator(
            server, H.db, "select sha256, drive_sha256, drive_file_id is not null, encode(sha256(content), 'hex') from bnx.instance_logo"))
        after = projections(H)
        ext = {"image/png": ".png", "image/jpeg": ".jpg", "image/webp": ".webp"}
        want_folder = sorted((f"bnx-logo-{a['sha256']}{ext[a['media_type']]}", a["sha256"], False) for a in fx["accepted"])
        actual = {
            "refusals": refusals, "refused_sizes": sizes,
            "uploaded": [[u["name"], u["sha256"], u["media_type"], u["size_bytes"], u["active"] == u["sha256"], u["bytes_equal"]] for u in up],
            "logos_kept": len(ids), "due_before": len(due0), "config_missing": missing,
            "run_copy_failed": [code1, [x.get("status") for x in r1], promoted(H, p1)],
            "run_sha_mismatch": [code2, [x.get("status") for x in r2], promoted(H, p2)],
            "due_after_failures": sorted(due1) == sorted(ids),                    # nothing bound yet: all three still due
            "run_again": [code3, [x.get("status") for x in r3], promoted(H, p3)],
            "due_after": due2,
            "drive_folder": in_folder,
            "db_logos": db_rows,
            "bind_by_app": app_bind[0],
            "projections_unchanged": before == after,
            "executor_events": {e: sum(1 for x in logs if x["event"] == e) for e in ("logo_archive_failed", "logo_archived")},
            "executor_sha_matches": sorted({x.get("drive_sha256_matches") for x in logs if x["event"] == "logo_archived"}),
        }
        want = {
            "refusals": {r["name"]: r["error"] for r in fx["refused"]},
            "refused_sizes": {r["name"]: (r.get("size_bytes") or len(files[r["name"]])) for r in fx["refused"]},
            "uploaded": [[a["name"], a["sha256"], a["media_type"], a["size_bytes"], True, True] for a in fx["accepted"]],
            "logos_kept": len(fx["accepted"]), "due_before": len(fx["accepted"]), "config_missing": [],
            "run_copy_failed": [0, ["STAGED"], ["REJECTED:COPY_FAILED"]],
            "run_sha_mismatch": [0, ["STAGED"], ["REJECTED:DRIVE_SHA256_MISMATCH"]],
            "due_after_failures": True,
            "run_again": [0, ["STAGED"] * 3, ["PROMOTED"] * 3],
            "due_after": [],
            "drive_folder": want_folder,
            "db_logos": sorted((a["sha256"], a["sha256"], True, a["sha256"]) for a in fx["accepted"]),
            "bind_by_app": "42501",
            "projections_unchanged": True,
            "executor_events": {"logo_archive_failed": 1, "logo_archived": 4},     # the tampered result was a good copy
            "executor_sha_matches": [True],
        }
        actual = json.loads(json.dumps(actual))
        want = json.loads(json.dumps(want))
        if actual != want:
            raise R.Mismatch(json.dumps({k: {"expected": want[k], "actual": actual.get(k)} for k in want if actual.get(k) != want[k]})[:3000])
        return {"expected": want, "actual": actual,
                "negative": "SVG, 1 MiB plus one byte and text named .png refused with the pinned errors and nothing stored; a copy "
                            "Drive refused and a copy whose Drive SHA-256 differs are not bound and the next run copies each logo once; "
                            "the app role cannot bind a copy; ledger and report projections unchanged"}
    finally:
        H.close()
        shutil.rmtree(scratch, ignore_errors=True)


@R.case("AT-BR-S35", "gateway")
def s35_gateway(server, fx, exp):
    return node_case(server, ["tests/blackbox/api.test.mjs"], h.ROOT, "^(BB-AUTH-01|BB-API-01|BB-OAUTH-01|BB-LOGO-01) ", BB_NEED,
                     ["BB-LOGO-01"],
                     "no session 401; no logo 404 NO_LOGO; SVG, oversize and text 422 with the pinned error and no echo; the same "
                     "key with other bytes 409; an eleventh logo 409 LOGO_LIMIT; a malformed or unknown id 422/404; no MCP tool")


@R.case("AT-BR-S35", "pwa")
def s35_pwa(server, fx, exp):
    return node_case(server, ["pwa.test.mjs"], PWA_DIR, "^AT-BR-S35 ", PWA_NEED, ["AT-BR-S35"],
                     "a refused file shows the reason and is never sent; the header shows each selected logo, offline too; the "
                     "manifest install icon and the ledger and report projections are unchanged")


# ---------------------------------------------------------------------------------------------- 9085 upgrade (AT-BR-S35)
def chain_upto(last):
    """a migrations directory holding the committed migrations up to `last` (symlinks), as a deployment one release back"""
    d = tempfile.mkdtemp(prefix="bnx-wp12b-mig-")
    src = os.path.join(h.ROOT, "db", "migrations")
    for f in sorted(os.listdir(src)):
        if f.endswith(".sql") and f.split("_")[0] <= last:
            os.symlink(os.path.join(src, f), os.path.join(d, f))
    return d


def committed_after(last):
    """the committed migration files after `last`, in order: what the migrator must apply to a deployment at `last` (the
    expectation is head-relative, so a later work package's migration does not break the case)"""
    src = os.path.join(h.ROOT, "db", "migrations")
    return sorted(f for f in os.listdir(src) if f.endswith(".sql") and f.split("_")[0] > last)


def household_on(server, db, mdir):
    """C1.v2_household on a chain that ends before 9085, then the installer's activation"""
    import fixture as F
    h.bootstrap(server, db)
    h.migrate(server, db, mdir=mdir)
    uid = str(uuid.uuid4())
    C1.installer_sql(server, db, "select bnx.install_household_v2('Owner A', %s, 'g-owner', %s, %s, %s::jsonb, %s::jsonb)",
                     (F.ISS, "synthetic-family-01", uid, json.dumps(C1.MODULES), json.dumps(C1.POLICY)))
    H = object.__new__(F.Household)
    H.server, H.db = server, db
    H.app, H.authn, H.worker = h.Role(server, db, "bnx_app"), h.Role(server, db, "bnx_authn"), h.Role(server, db, "bnx_worker")
    H.owner = H.login("g-owner")
    H.project, H.uid = "synthetic-family-01", uid
    C1.installer_sql(server, db, "select bnx.install_activate_config(1, %s, %s::jsonb)", (C1.DIGEST, C1.env(H, C1.MODULES)))
    H.s4_config, H.s4_registry, H._inst = True, True, {}
    return H


@R.case("AT-BR-S35", "upgrade_9084", "S35_logos.json")
def s35_upgrade(server, fx, exp):
    """a household populated on the 9084 chain (accounts, postings, an open Unresolved Funds item, a draft) upgraded to the head:
    the migrator applies 9085 and the later committed migrations only; ledger, reports, the review queue and the audit chain are unchanged; there is no logo, the
    item's note is at version 0, nothing is due for LOGO_ARCHIVE; then a logo and a note work on the upgraded database"""
    mdir = chain_upto("9084")
    db = "bnx_br_s35up_" + uuid.uuid4().hex[:8]
    H = None
    try:
        H = household_on(server, db, mdir)
        head0 = definer_one(H, "select max(version) from bnx.schema_migrations")[0]
        _, ac = bank(H, "Synthetic chequing", "400.00")
        groc = H.cmd(H.owner, "create_category", kind="expense", currency="CAD", name_en="Groceries")["ledger_account_id"]
        H.cmd(H.owner, "post_transaction", economic_type="consumption_expense", transaction_date="2026-05-05",
              description="Synthetic groceries", lines=expense_lines(ac, groc, "33.00"))
        item = H.cmd(H.owner, "open_unresolved", account_currency_id=ac["account_currency_id"], amount="-9.00",
                     transaction_date="2026-05-06", description="Synthetic unknown debit")["clearing_item_id"]
        H.cmd(H.owner, "draft_create_transaction", account_currency_id=ac["account_currency_id"], transaction_date="2026-05-07",
              economic_type="consumption_expense", amount="-4.00", description="Synthetic draft", lines=expense_lines(ac, groc, "4.00"))
        before = projections(H)
        queue0 = len(H.q(H.owner, "review_queue")["plans"])
        r = h.migrate(server, db)                                                         # the release's whole chain
        applied = sorted(set(l.split()[1] for l in r.stdout.splitlines() if l.startswith("apply ")))
        head1 = definer_one(H, "select max(version) from bnx.schema_migrations")[0]
        H.owner = H.login("g-owner")
        after = projections(H)
        notes = H.q(H.owner, "unresolved_notes", as_of="2026-12-31")["items"]
        logo0 = [H.q(H.owner, "logo_list")["logos"], H.q(H.owner, "logo_active").get("active")]
        due = H.worker.call("wrk_exec_due", {"job_kind": "LOGO_ARCHIVE"})["items"]
        queue1 = len(H.q(H.owner, "review_queue")["plans"])
        a = fx["accepted"][0]
        up = H.cmd(H.owner, "logo_upload", content_base64=a["base64"], activate=True)
        note = H.cmd(H.owner, "set_unresolved_note", clearing_item_id=item, note="Synthetic note after upgrade", base_version=0)
        chain = definer_one(H, "select bnx.audit_verify()")[0]
        actual = {"head_before": head0, "applied": applied, "head_after": head1, "projections_unchanged": before == after,
                  "review_queue": [queue0, queue1], "notes": [[n["clearing_item_id"] == item, n["note_version"]] for n in notes],
                  "logos_after_upgrade": logo0, "logo_archive_due": due, "upload_after_upgrade": [up["sha256"], up["media_type"]],
                  "note_after_upgrade": note["version"], "audit_verify": chain}
        later = committed_after("9084")                                                    # 9085 and every later migration
        want = {"head_before": "9084", "applied": later, "head_after": later[-1].split("_")[0], "projections_unchanged": True,
                "review_queue": [queue0, queue0], "notes": [[True, 0]], "logos_after_upgrade": [[], False], "logo_archive_due": [],
                "upload_after_upgrade": [a["sha256"], a["media_type"]], "note_after_upgrade": 1, "audit_verify": 0}
        if actual != want:
            raise R.Mismatch(json.dumps({k: {"expected": want[k], "actual": actual.get(k)} for k in want if actual.get(k) != want[k]}))
        return {"expected": want, "actual": actual,
                "negative": "any other migration applied, a changed ledger fingerprint, F1 or RP-01 projection or review queue, a "
                            "logo or a due copy appearing from the upgrade, or a broken audit chain fails the case"}
    finally:
        if H:
            H.close()
        shutil.rmtree(mdir, ignore_errors=True)
