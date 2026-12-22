# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP13 part 3 (migration 9088; BR V2.1 §3.12 BR-RST-1, BR-RST-2).

AT-BR-S13 (clean-start dry run on a synthetic instance)
  dry_run   One synthetic instance with a mock Google Drive data folder and the production code of the clean start: the
            migration's functions, the operator tool deploy/clean_start.py (run in-process with its own command line), the
            Executor's backup, drill and maintenance jobs through the unattended runner, the Drive client's folder move.
            - Owner authorizations: an AI connection, a viewer, a future or too old date, an unknown action, a reference with
              an excluded value and an unknown field are refused; a second available one of the same action is refused.
            - The runtime roles cannot call the clean-start functions; the tool on a runtime role's connection fails.
            - Without a backup, without a drill, after a late posting (the backup no longer equals the data) and while an
              unattended job holds a lease, the archive and the reset are refused; without ARCHIVE_MOVE nothing in Drive moves.
            - The archive moves 30-Processed, 40-Exports, 40-Reports and the document index into one dated archive folder:
              moved, not destroyed (same files and bytes, nothing trashed); a Drive token without the drive scope stops it
              (resumable with the same authorization); a protected folder or the backup vault is refused.
            - The reset needs the database name and an available RESET; afterwards every CLEAR table is empty, every KEEP
              table keeps its hash (only the audit chain, the ledger version and the clean-start records move on), each
              PARTIAL table holds exactly its kept rows; configuration, privileges, the audit chain and the tools are sound.
            - The final archive is pinned: the next backup supersedes it but maintenance never trashes it; restored from Drive
              alone into a new database it equals the oracle's last checkpoint.
            - The first real intake waits for FIRST_REAL_INTAKE (an opening balance and an AI draft are refused; creating an
              account is not); with it, the AI draft makes no journal, the Owner's approval one movement.
No production target is touched: the tool refuses any database but the one named in --confirm. Synthetic data only; no
account, credential or paid service is used."""
import contextlib
import datetime as dt
import hashlib
import io
import json
import os
import shutil
import sys
import tempfile
import uuid

import psycopg

import harness as h
import run_br_acceptance as R
import run_s4_core4 as C4
import run_s4_core15 as C15
import br_cases_wp2 as W2
import br_cases_wp6 as W6
import br_cases_wp11 as W11
import br_cases_wp13b as W13B
import mock_drive

sys.path.insert(0, os.path.join(h.ROOT, "deploy"))
from bnx_exec import bkp, jobs, restore, runner  # noqa: E402  (path set by br_cases_wp11)
import clean_start  # noqa: E402
import scheduled_backup  # noqa: E402


# ------------------------------------------------------------------------------------------------------------- helpers
def tool(server, H, env, *argv, dsn_user="bnx_migrator"):
    """deploy/clean_start.py with its own command line, in-process; the Drive environment is the mock's"""
    out, err = io.StringIO(), io.StringIO()
    saved = {k: os.environ.get(k) for k in env}
    os.environ.update(env)
    try:
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = clean_start.main(["--dsn", h.dsn(server, dsn_user, H.db), *argv])
    finally:
        for k, v in saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
    return rc, out.getvalue(), err.getvalue().strip()


def tool_code(res):
    """what the operator sees: REFUSED CODE[:ACTION], DRIVE_ERROR status, ERROR sqlstate, or the first stdout line"""
    rc, out, err = res
    if err.startswith("REFUSED "):
        msg = err[len("REFUSED "):]
        code, _, det = msg.partition(":")
        return code + (":" + det.strip() if code == "OWNER_AUTHORIZATION_MISSING" else "")
    if err.startswith("DRIVE_ERROR "):
        return " ".join(err.split()[:2])
    if err.startswith("ERROR "):
        return " ".join(err.split()[:2])
    return (out.splitlines() or [""])[0].split(" (")[0]


def refusal(fn, *a, **kw):
    """the code of a refused command (CODE:ACTION for a missing Owner authorization); raises when it succeeds"""
    try:
        fn(*a, **kw)
    except psycopg.Error as e:
        code = (e.diag.message_primary or "").split(":")[0].split(" ")[0]
        return code + (":" + (e.diag.message_detail or "") if code == "OWNER_AUTHORIZATION_MISSING" else "")
    raise R.Mismatch(f"expected a refusal: {getattr(fn, '__name__', fn)} {a[1:2]}")


def mig(server, H, sql, params=None):
    return h.as_definer_via_migrator(server, H.db, sql, params)


def plan(server, H):
    return mig(server, H, "select bnx.clean_start_plan()")[0][0]


def status(H):
    return H.q(H.owner, "clean_start_status")


def auth_state(H, action):
    return [a["state"] for a in sorted(status(H)["authorizations"], key=lambda a: a["recorded_at"]) if a["action"] == action]


def local_today(H):
    return W11.definer_all(H, "select (now() at time zone bnx.instance_tz())::date")[0][0]


def record(H, fx, action, days=0, **kw):
    a = fx["clean_start"]["authorization"]
    body = {"action": action, "authorized_on": str(local_today(H) + dt.timedelta(days=days)), "reference": a["reference"], "note": a["note"]}
    body.update(kw)
    return H.cmd(H.owner, "record_owner_authorization", **body)


def withdraw(H, action, reason="Synthetic: withdrawn for the dry run"):
    aid = next(a["auth_id"] for a in status(H)["authorizations"] if a["action"] == action and a["state"] == "AVAILABLE")
    return H.cmd(H.owner, "withdraw_owner_authorization", auth_id=aid, reason=reason)


def classes(H):
    return {d: [r[0] for r in W11.definer_all(H, "select table_name from bnx.clean_start_class where disposition = %s order by 1", (d,))]
            for d in ("CLEAR", "KEEP", "PARTIAL")}


def qn(t):
    s, n = t.split(".")
    return f'"{s}"."{n}"'


def rows_hash(cx, t, where=None):
    """an order-independent digest of a table's rows (the row text of every row), optionally filtered"""
    q = (f"select count(*), md5(coalesce(string_agg(x::text, E'\\n' order by x::text collate \"C\"), '')) from {qn(t)} x"
         + (f" where {where}" if where else ""))
    return list(cx.execute(q).fetchone())


KEPT_INST = "(select id from bnx.institution where status in ('ACTIVE_SEED','VERIFIED_ACTIVE'))"
REF_STAGING = ("(select p.id from bnx_intake.staging_payload p where exists (select 1 from bnx.backup_run b where b.staging_id = p.id) "
               "or exists (select 1 from bnx.restore_drill d where d.staging_id = p.id) "
               "or exists (select 1 from bnx.backup_object_event e where e.staging_id = p.id) "
               "or exists (select 1 from bnx.backup_neon_copy c where c.staging_id = p.id))")
# the rows each PARTIAL table keeps, written from BR-RST-1 and the design note (not from the migration's code)
PARTIAL_KEPT = {
    "bnx.institution": f"x.id in {KEPT_INST}",
    "bnx.institution_name": f"x.institution_id in {KEPT_INST}",
    "bnx.institution_identifier": f"x.institution_id in {KEPT_INST}",
    "bnx.institution_relationship_event": f"x.institution_id in {KEPT_INST} and (x.related_institution_id is null or x.related_institution_id in {KEPT_INST})",
    "bnx.brand_issuer_event": f"(x.institution_id is null or x.institution_id in {KEPT_INST})",
    "bnx.retired_code": f"(x.institution_id is null or x.institution_id in {KEPT_INST})",
    "bnx.ledger_account": "x.id in (select category_id from bnx.category_version)",
    "bnx.ai_connection_subset": "x.kind <> 'account_currency'",
    "bnx_intake.staging_payload": f"x.id in {REF_STAGING}",
    "bnx.exec_lease": f"x.lease_id in (select p.lease_id from bnx_intake.staging_payload p where p.id in {REF_STAGING})",
}


def snapshot(server, H, cls):
    with psycopg.connect(h.dsn(server, "postgres", H.db)) as cx:
        keep = {t: rows_hash(cx, t) for t in cls["KEEP"]}
        part = {t: rows_hash(cx, t, w) for t, w in PARTIAL_KEPT.items()}
        clear = {t: cx.execute(f"select count(*) from {qn(t)}").fetchone()[0] for t in cls["CLEAR"]}
        extra = {"ai_connections": cx.execute("select count(*) from bnx.ai_connection").fetchone()[0],
                 "index_sources": cx.execute("select count(*) from bnx_intake.external_index_source").fetchone()[0],
                 "seed": cx.execute("select count(*) from bnx.institution where status = 'ACTIVE_SEED'").fetchone()[0],
                 "pending": cx.execute("select count(*) from bnx.institution where status not in ('ACTIVE_SEED','VERIFIED_ACTIVE')").fetchone()[0],
                 "categories": rows_hash(cx, "bnx.category_version")}
    return keep, part, clear, extra


def after_reset(server, H, cls):
    with psycopg.connect(h.dsn(server, "postgres", H.db)) as cx:
        keep = {t: rows_hash(cx, t) for t in cls["KEEP"]}
        part = {t: rows_hash(cx, t) for t in PARTIAL_KEPT}
        clear = {t: cx.execute(f"select count(*) from {qn(t)}").fetchone()[0] for t in cls["CLEAR"]}
        extra = {"ai_connections": cx.execute("select count(*) from bnx.ai_connection").fetchone()[0],
                 "consent_nonempty": cx.execute("select count(*) from bnx.ai_connection where cardinality(account_currency_ids) > 0").fetchone()[0],
                 "index_sources": cx.execute("select count(*) from bnx_intake.external_index_source").fetchone()[0],
                 "index_enabled": cx.execute("select count(*) from bnx_intake.external_index_source where enabled").fetchone()[0],
                 "seed": cx.execute("select count(*) from bnx.institution where status = 'ACTIVE_SEED'").fetchone()[0],
                 "pending": cx.execute("select count(*) from bnx.institution where status not in ('ACTIVE_SEED','VERIFIED_ACTIVE')").fetchone()[0],
                 "categories": rows_hash(cx, "bnx.category_version"),
                 "violations": len(cx.execute("select bnx.audit_privileges()").fetchone()[0]["violations"]),
                 "audit_verify": cx.execute("select bnx.audit_verify()").fetchone()[0]}
    return keep, part, clear, extra


def drive_tree(m, fid):
    """(name, kind, sha256 of content) of everything under a Drive item, by relative path; trashed items included as such"""
    g, out = m.g, {}

    def walk(i, path):
        f = g.files[i]
        out[path] = (f["mimeType"] == mock_drive.FOLDER, hashlib.sha256(f.get("content") or b"").hexdigest(), f["trashed"])
        for c in sorted((c for c in g.files.values() if i in c["parents"]), key=lambda c: c["name"]):
            walk(c["id"], path + "/" + c["name"])
    walk(fid, g.files[fid]["name"])
    return out


def children(m, fid, trashed=False):
    return sorted(f["name"] for f in m.g.files.values() if fid in f["parents"] and f["trashed"] == trashed)


def build_drive(m, spec):
    g = m.g
    root = g.folder(spec["root"])
    ids = {"root": root, "vault": g.folder(spec["vault"], root), "folders": {}, "files": {}}

    def put(items, parent):
        for it in items:
            if "folder" in it:
                put(it["files"], g.folder(it["folder"], parent))
            else:
                ids["files"][it["name"]] = g.add(it["name"], parent, it["content"].encode(),
                                                 mime="application/pdf" if it["name"].endswith(".pdf") else "text/plain")
    for name, items in spec["folders"].items():
        ids["folders"][name] = g.folder(name, root)
        put(items, ids["folders"][name])
    return ids


def lapse(H):
    """time passes: a lease a job left open (it found nothing to do, or its result was refused) ends at its expiry, 20 minutes
    after issue (9010). The test moves that expiry into the past instead of waiting; nothing else of the lease changes."""
    with psycopg.connect(h.dsn(H.server, "postgres", H.db)) as cx:
        cx.execute("update bnx.exec_lease set expires_at = issued_at + interval '1 second' where completed_at is null and expires_at > now()")
        cx.commit()


def journals(H):
    return W11.definer_all(H, "select count(*) from bnx.journal_entry")[0][0]


def audit_counts(H, names):
    rows = W11.definer_all(H, "select command, count(*) from bnx_audit.audit_event where command = any(%s) group by 1", (list(names),))
    return {k: v for k, v in sorted(rows)}


def drill_outcome(H, run_id):
    r = W11.definer_all(H, "select outcome from bnx.restore_drill where backup_run_id = %s order by recorded_at desc limit 1", (run_id,))
    return r[0][0] if r else None


def run_outcomes(H, day):
    return [r[2] for r in W11.runs(H) if r[1] == day]


LAST = {}


# ------------------------------------------------------------------------------------------------------------- AT-BR-S13
@R.case("AT-BR-S13", "dry_run", "S13_clean_start.json")
def s13_dry_run(server, fx, exp, at_reset=None):
    """at_reset(server, H): called instead of the final reset, with everything the reset needs in place; the case ends there
    (AT-BR-S13 [reset_race], br_cases_clean_start_lock.py)"""
    cs, E = fx["clean_start"], fx["expect"]
    dbdir = W11.DbDir(extra=False)
    K = C15.Keys()
    root = tempfile.mkdtemp(prefix="bnx-s13-")
    clock = W11.SimClock()
    act, neg = {}, {}
    LAST.update(act=act, neg=neg)                         # for a failed run's diagnosis (tests/py/debug_case.py style)
    with mock_drive.MockServer() as m:
        H = W11.world(server, fx, dbdir)                 # every event before the late one (checkpoint first_backup)
        try:
            ids = build_drive(m, cs["drive"])
            dw = {"vault": ids["vault"], "intake": ids["folders"]["20-Inbox"], "originals": {}, "docs": []}
            C15.register(H, K)
            cfg, ctx = W11.exec_ctx(server, H, K, root, m, dw, dbdir, neon_on=True)     # NATIVE_ONLY: no Neon copy is made
            gw = W11.SimGateway(H, clock)
            env = m.env(vault_folder=ids["vault"])
            day1, day2, day3, firing = (cs["clock"][k] for k in ("day1", "day2", "day3", "firing"))

            def fire(day, hhmm=firing):
                clock.set(W11.clock_at(day, hhmm))
                out = []
                with W11.sim_time(clock):
                    rep = scheduled_backup.run(cfg, ctx, gw, gw, out=out.append)
                W11.promote(H)
                lapse(H)
                return rep

            # ---- the trial: AI consent with subsets, intake of Drive originals, a mail read, a pending draft, a discovered
            #      institution, an index source
            tr = cs["trial"]
            acs = {n: x["account_currency_id"] for n, x in H.acs.items()}
            party = H.cmd(H.owner, "create_party", kind="person", display_name=tr["taxpayer"])["party_id"]
            _, ai = W6.tax_ai(H, sorted(acs.values()), [party], tr["document_classes"])
            batch = H.cmd(ai, "intake_open_batch", title="Synthetic S13 trial intake", selection={"years": [2026]})["batch_id"]
            originals = [it for it in cs["drive"]["folders"]["20-Inbox"] if it.get("original")]
            H.cmd(ai, "intake_register_files", batch_id=batch, files=[
                {"file_hash": hashlib.sha256(o["content"].encode()).hexdigest(), "media_type": "application/pdf",
                 "size_bytes": len(o["content"].encode()), "channel": "drive", "origin_id": ids["files"][o["name"]]} for o in originals])
            st = H.cmd(ai, "mail_read_start", batch_id=batch, **tr["mailbox"])
            H.cmd(ai, "mail_read_end", read_id=st["read_id"], outcome="complete", folders_absent=st["folders_to_read"])
            d = tr["draft"]
            ac = H.acs[d["account"]]
            groc = W2.category(H, "expense", d["category"], "CAD")
            trial_draft = H.cmd(ai, "draft_create_transaction", account_currency_id=ac["account_currency_id"], transaction_date=d["date"],
                                economic_type="consumption_expense", amount=f"-{d['amount']}", description=d["description"],
                                lines=[{"ledger_account_id": ac["ledger_account_id"], "currency": "CAD", "amount": f"-{d['amount']}"},
                                       {"ledger_account_id": groc, "currency": "CAD", "amount": d["amount"]}])
            H.cmd(H.owner, "propose_institution_candidate", name_en=tr["pending_institution"] + " candidate", jurisdiction="CA",
                  evidence=[{"kind": "synthetic_fixture"}])
            # an institution of the registry still pending verification (as an upgrade adopts a free-text institution, 9006)
            with psycopg.connect(h.dsn(server, "postgres", H.db)) as cx:
                cx.execute("with i as (insert into bnx.institution(id, name_en, country, jurisdiction, status) "
                           "values (gen_random_uuid(), %s, 'CA', 'CA', 'PENDING_VERIFICATION') returning id) "
                           "insert into bnx.institution_name(institution_id, name_kind, lang, value, normalized, verification) "
                           "select id, 'display', 'en', %s, lower(%s), 'UNVERIFIED' from i", (tr["pending_institution"],) * 3)
                cx.commit()
            H.cmd(H.owner, "register_index_source", enabled=True, **tr["index_source"])
            verified_inst = H.inst("Synthetic Bank One")["institution_id"]

            # ---- Owner authorizations: who and what is refused
            H.cmd(H.owner, "invite_member", display_name="Viewer S13", role="viewer", google_sub="g-viewer-s13")
            V = H.login("g-viewer-s13")
            ar = {"ai_connection": refusal(record, _as(H, ai), fx, "RESET"),
                  "viewer": refusal(record, _as(H, V), fx, "RESET")}
            ph = W13B.excluded_values()
            for k, v in cs["invalid_authorizations"].items():
                kw = {x: y for x, y in v.items() if x not in ("action", "days", "reference_with_excluded")}
                if "reference_with_excluded" in v:
                    kw["reference"] = f"Synthetic instruction {ph[v['reference_with_excluded']]}"
                ar[k] = refusal(record, H, fx, v["action"], v["days"], **kw)
            act["authorization_refusals"] = ar

            # ---- runtime roles never reach the clean-start functions; the tool on a runtime connection fails
            rr = {}
            for role in ("bnx_app", "bnx_worker", "bnx_backup"):
                h.role_slot(server, role)
                codes = set()
                for q in ("select bnx.clean_start_plan()", "select bnx.clean_start_archive_begin()", f"select bnx.clean_start_reset('{H.db}')"):
                    with psycopg.connect(h.dsn(server, role, H.db)) as cx:
                        try:
                            cx.execute(q)
                            codes.add("accepted")
                        except psycopg.Error as e:
                            codes.add(e.sqlstate)
                rr[role] = ",".join(sorted(codes))
            act["runtime_roles"] = rr
            act["tool_on_runtime_connection"] = tool_code(tool(server, H, env, "plan", dsn_user="bnx_app"))

            # ---- no backup yet
            p0 = plan(server, H)
            act["no_backup"] = {"final_archive": p0["final_archive"]["state"],
                                "archive": tool_code(tool(server, H, env, "archive", "--root", ids["root"])),
                                "reset": tool_code(tool(server, H, env, "reset", "--confirm", H.db))}

            # ---- day 1: the unattended runner backs up at the first firing and drills that backup at the next
            rep1 = [fire(day1), fire(day1, cs["clock"]["second_firing"])]
            r1 = [r for r in W11.runs(H) if r[1] == day1 and r[2] == "VERIFIED"]
            p1 = plan(server, H)
            act["first_backup"] = {"backup": ",".join(run_outcomes(H, day1)), "drill": drill_outcome(H, r1[0][0]) if r1 else None,
                                   "final_archive": p1["final_archive"]["state"]}
            neg["day1_steps"] = [{k: [(x.get("status"), x.get("outcome"), x.get("reason")) for x in v.get("results", [])] for k, v in r.items()}
                                 for r in rep1]

            # ---- three of the four authorizations, not ARCHIVE_MOVE: nothing moves; the reset needs the archive first
            for a in ("RESET", "PRODUCTION_DEPLOY", "FIRST_REAL_INTAKE"):     # 9089: PRODUCTION_DEPLOY names its release
                record(H, fx, a, **({"release": "V2.0-R01"} if a == "PRODUCTION_DEPLOY" else {}))
            ar["second_available"] = refusal(record, H, fx, "RESET")
            folders_before = len([f for f in m.g.files.values() if f["name"].startswith(clean_start.ARCHIVE_PREFIX)])
            wam = tool_code(tool(server, H, env, "archive", "--root", ids["root"]))
            act["without_archive_move"] = {
                "archive": wam, "drive_moves": len(m.g.moves),
                "archive_folders": len([f for f in m.g.files.values() if f["name"].startswith(clean_start.ARCHIVE_PREFIX)]) - folders_before,
                "reset": tool_code(tool(server, H, env, "reset", "--confirm", H.db)),
                "reset_still_available": auth_state(H, "RESET") == ["AVAILABLE"]}

            # ---- an unattended job holds a lease: the reset waits
            seen = {}

            def maint_with_reset(c, lease):
                seen["reset"] = tool_code(tool(server, H, env, "reset", "--confirm", H.db))
                return jobs.JOBS["BACKUP_MAINT"](c, lease)
            clock.set(W11.clock_at(day1, "05:00"))
            with W11.sim_time(clock):
                runner.run_items(ctx, gw, gw, "BACKUP_MAINT", [None], handlers={"BACKUP_MAINT": maint_with_reset})
            W11.promote(H)
            lapse(H)
            act["job_running"] = seen.get("reset")

            # ---- a late posting: the backup no longer equals the data
            W2.apply(H, fx["events"][H.applied])
            H.applied += 1
            p2 = plan(server, H)
            act["late_posting"] = {"final_archive": p2["final_archive"]["state"],
                                   "archive": tool_code(tool(server, H, env, "archive", "--root", ids["root"])),
                                   "stale_includes": [t for t in E["late_posting"]["stale_includes"] if t in (p2["final_archive"].get("stale_tables") or [])]}
            neg["stale_tables"] = p2["final_archive"].get("stale_tables")

            # ---- day 2: a new backup (no drill due yet) is not verified until a drill of it passes
            fire(day2)
            r2 = [r for r in W11.runs(H) if r[1] == day2 and r[2] == "VERIFIED"]
            p3 = plan(server, H)
            sb = {"backup": ",".join(run_outcomes(H, day2)), "final_archive": p3["final_archive"]["state"],
                  "archive": tool_code(tool(server, H, env, "archive", "--root", ids["root"]))}
            clock.set(W11.clock_at(day2, "04:30"))
            with W11.sim_time(clock):
                runner.run_items(ctx, gw, gw, "RESTORE_DRILL", [r2[0][0]])
            W11.promote(H)
            lapse(H)
            sb["drill"] = drill_outcome(H, r2[0][0])
            p4 = plan(server, H)
            sb["final_archive_after_drill"] = p4["final_archive"]["state"]
            act["second_backup"] = sb
            final_run = r2[0][0]

            # ---- the archive of the old managed derived folders
            record(H, fx, "ARCHIVE_MOVE")
            g = m.g
            targets = {n: ids["folders"][n] for n in cs["archived_folders"]}
            targets.update({n: ids["files"][n] for n in cs["archived_items"]})
            trees0 = {n: {k.split("/", 1)[-1] if "/" in k else "": v for k, v in drive_tree(m, i).items()} for n, i in targets.items()}
            orig0 = {o["name"]: (g.files[ids["files"][o["name"]]]["parents"], hashlib.sha256(g.files[ids["files"][o["name"]]]["content"]).hexdigest())
                     for o in originals}
            item_args = sum((["--item", ids["files"][n]] for n in cs["archived_items"]), [])
            g.move_scope = "drive.file"                  # a token without the drive scope cannot move files it did not create
            a1 = tool_code(tool(server, H, env, "archive", "--root", ids["root"], *item_args))
            g.move_scope = "drive"
            s1 = status(H)["archive"]["state"]
            a2 = tool_code(tool(server, H, env, "archive", "--root", ids["root"], "--name", "20-Inbox"))
            a3 = tool_code(tool(server, H, env, "archive", "--root", ids["root"], "--item", ids["vault"]))
            res4 = tool(server, H, env, "archive", "--root", ids["root"], *item_args)
            s4 = status(H)["archive"]["state"]
            arch_folder = next(f for f in g.files.values() if f["name"].startswith(clean_start.ARCHIVE_PREFIX) and not f["trashed"])
            trees1 = {n: {k.split("/", 1)[-1] if "/" in k else "": v for k, v in drive_tree(m, i).items()} for n, i in targets.items()}
            moves_done = len(g.moves)
            again = tool_code(tool(server, H, env, "archive", "--root", ids["root"], *item_args))
            arc_ev = [e for e in status(H)["events"] if e["step"] == "ARCHIVE"]
            arc_detail = mig(server, H, "select detail from bnx.clean_start_event where step = 'ARCHIVE' order by seq desc limit 1")[0][0]
            act["archive"] = {
                "drive_file_scope": a1, "state_after_drive_error": s1,
                "archive_move_after_drive_error": ",".join(auth_state(H, "ARCHIVE_MOVE")),
                "protected_name": a2, "protected_vault": a3, "resumed": "RESUMED" if "archive resumed" in res4[1] else res4[1][:80],
                "state": s4, "archived": sorted(i["name"] for i in arc_detail["items"]), "files": sum(i["files"] for i in arc_detail["items"]),
                "in_archive_folder_only": all(g.files[i]["parents"] == [arch_folder["id"]] for i in targets.values()),
                "contents_unchanged": trees0 == trees1,
                "nothing_trashed": not any(f["trashed"] for f in g.files.values()),
                "left_under_root": [n for n in children(m, ids["root"]) if n != arch_folder["name"]],
                "originals_unchanged": orig0 == {o["name"]: (g.files[ids["files"][o["name"]]]["parents"],
                                                             hashlib.sha256(g.files[ids["files"][o["name"]]]["content"]).hexdigest()) for o in originals},
                "again": again, "moves_after_again": len(g.moves)}
            neg["archive"] = {"folder_name_is_local_date": arch_folder["name"] == clean_start.ARCHIVE_PREFIX + str(local_today(H)),
                              "skill_index_left": children(m, ids["folders"]["10-Index"]), "events": len(arc_ev), "moves": moves_done,
                              "tool_stdout": res4[1].strip().splitlines()}

            # ---- the reset: confirm by name, its own authorization
            rs = {"wrong_confirm": tool_code(tool(server, H, env, "reset", "--confirm", "bnx_production"))}
            withdraw(H, "RESET")
            rs["withdrawn"] = tool_code(tool(server, H, env, "reset", "--confirm", H.db))
            act["reset_refusals"] = rs
            record(H, fx, "RESET")
            cls = classes(H)
            cfg0 = H.q(H.owner, "config_status")
            if at_reset:
                return at_reset(server, H)
            k0, p0_, c0, x0 = snapshot(server, H, cls)
            res = tool(server, H, env, "reset", "--confirm", H.db)
            k1, p1_, c1, x1 = after_reset(server, H, cls)
            hold = status(H)["hold"]["state"]
            cfg_after = H.q(H.owner, "config_status")
            old_ai_bal = refusal(H.q, ai, "balances", as_of=fx["as_of"])        # its account consent is empty: NOT_AVAILABLE
            ai_tools = {"clean_start_status": H.q(ai, "clean_start_status")["hold"]["state"]}
            act["reset"] = {
                "exit": res[0], "clear_tables_with_rows": sorted(t for t, n in c1.items() if n),
                "keep_changed": sorted(t for t in cls["KEEP"] if k0[t] != k1[t]),
                "partial": dict({t.split(".")[1]: ("KEPT_ROWS_ONLY" if p0_[t] == p1_[t] else f"before {p0_[t][0]} after {p1_[t][0]}")
                                 for t in PARTIAL_KEPT},
                                ai_connection_consent_empty=x1["consent_nonempty"] == 0 and x1["ai_connections"] == x0["ai_connections"],
                                index_sources_disabled=x1["index_enabled"] == 0 and x1["index_sources"] == x0["index_sources"] > 0),
                "seed_institutions_kept": x1["seed"], "pending_institution_removed": x0["pending"] > 0 and x1["pending"] == 0,
                "verified_institution_kept": bool(W11.definer_all(H, "select 1 from bnx.institution where id = %s and status = 'VERIFIED_ACTIVE'",
                                                                  (verified_inst,))),
                "categories_kept": x0["categories"] == x1["categories"] and x1["categories"][0] > 0,
                "hold": hold, "audit_chain_errors": x1["audit_verify"], "privilege_violations": x1["violations"],
                "config": {"schema_head": str(cfg_after["schema_head"]), "active_unchanged": cfg_after["active"] == cfg0["active"] and cfg0["active"] is not None,
                           "ai_entry_compatible": cfg_after["ai_entry"]["compatible"], "data_class": cfg_after["data_class"]},
                "old_ai_balances": old_ai_bal,
                "used_reset_withdraw": refusal(H.cmd, H.owner, "withdraw_owner_authorization",
                                               auth_id=[a for a in status(H)["authorizations"] if a["action"] == "RESET" and a["state"] == "USED"][0]["auth_id"],
                                               reason="Synthetic: too late"),
                "production_deploy": ",".join(auth_state(H, "PRODUCTION_DEPLOY"))}
            neg["reset"] = {"stdout": res[1].strip(), "stderr": res[2], "cleared_before": {t: n for t, n in c0.items() if n},
                            "keep_tables": len(cls["KEEP"]), "clear_tables": len(cls["CLEAR"]), "ai_tools_after_reset": ai_tools,
                            "trial_draft_plan": trial_draft["plan_id"]}

            # ---- day 3: the next backup; the final archive stays pinned (never trashed), the first backup goes to the trash
            fire(day3)
            vault = dict(W11.vault_objects(m, dw))
            run_obj = {r[0]: r[5] for r in W11.runs(H)}
            act["after_reset_backup"] = {
                "backup": ",".join(run_outcomes(H, day3)),
                "first_backup_trashed": vault.get(run_obj[r1[0][0]]) is True,
                "final_archive_pinned": vault.get(run_obj[final_run]) is False,
                "trash_due": W11.definer_all(H, "select count(*) from bnx.backup_trash_due()")[0][0],
                "hold_unchanged": status(H)["hold"]["state"]}

            # ---- the final archive, restored from Drive alone into a new database, equals the oracle's last checkpoint
            obj = W11.definer_all(H, "select object_name, object_sha256 from bnx.backup_run where run_id = %s", (final_run,))[0]
            prov = restore.LocalProvisioner(h.SERVERS[server], "postgres", dbdir.root, "bnx_brr_")
            tgt = "bnx_brr_s13_" + uuid.uuid4().hex[:8]
            rep = bkp.restore_into(ctx.vault, obj[0], K.owner_id, prov, tgt, os.path.join(root, "restored"), tempfile.mkdtemp(dir=root),
                                   expect_instance=H.uid, expect_sha256=obj[1])
            Rh = W11.Restored(server, tgt, H.acs)
            try:
                restored = Rh.balances(fx["as_of"])
            finally:
                Rh.close()
            W11.drop_db(server, tgt)
            fin = W2.flat({"final": exp["steps"]["final_archive"]})
            act["restored_final_archive"] = {"complete": rep["complete"], "balances": restored}

            # ---- the first real intake
            fi = cs["first_intake"]
            withdraw(H, "FIRST_REAL_INTAKE")
            acc = H.cmd(H.owner, "create_account", kind="bank_deposit", institution_id=verified_inst, label=fi["label"], currencies=["CAD"])
            nac = acc["account_currencies"][0]
            opening = refusal(H.cmd, H.owner, "set_opening", account_currency_id=nac["account_currency_id"], anchor_date=fi["date"], amount="100.00")
            _, ai2 = W6.tax_ai(H, [nac["account_currency_id"]], [party], tr["document_classes"])
            body = dict(account_currency_id=nac["account_currency_id"], transaction_date=fi["date"], economic_type="consumption_expense",
                        amount=f"-{fi['amount']}", description=fi["description"],
                        lines=[{"ledger_account_id": nac["ledger_account_id"], "currency": "CAD", "amount": f"-{fi['amount']}"},
                               {"ledger_account_id": groc, "currency": "CAD", "amount": fi["amount"]}])
            draft_refused = refusal(H.cmd, ai2, "draft_create_transaction", **body)
            record(H, fx, "FIRST_REAL_INTAKE")
            draft = H.cmd(ai2, "draft_create_transaction", **body)
            j_draft = journals(H)
            draft_state = W11.definer_all(H, "select state from bnx.posting_plan where id = %s", (draft["plan_id"],))[0][0]
            hold2 = status(H)["hold"]
            C4.approve(H, H.owner, draft)
            C4.run_plan(H, draft["plan_id"])
            rows = H.q(H.owner, "f2_transactions", account_currency_id=nac["account_currency_id"], date_from="2027-01-01", date_to="2027-12-31")["rows"]
            act["first_intake"] = {
                "account_created": bool(acc.get("account_id")), "opening_refused": opening, "ai_draft_refused": draft_refused,
                "draft_state": draft_state, "journals_after_draft": j_draft,
                "first_intake_table": hold2.get("first_intake_table"), "hold_after": hold2["state"], "journals_after_approval": journals(H),
                "movements": len(rows), "first_real_intake": ",".join(auth_state(H, "FIRST_REAL_INTAKE")).split(",")[-1]}
            neg["first_intake_rows"] = [{k: r.get(k) for k in ("amount", "description")} for r in rows]
            act["audit_commands"] = audit_counts(H, E["audit_commands"])
            act["runtime_tools_after_first_intake"] = {"balances": len(H.q(ai2, "balances", as_of=fi["date"])["balances"])}

            want = json.loads(json.dumps(E))
            want["restored_final_archive"] = dict(E["restored_final_archive"],
                                                  balances={k: fin[f"balances.{k}"] for k in fx["accounts"]})
            want["runtime_tools_after_first_intake"] = {"balances": 1}
            want, actual = W13B.mismatch(want, act)
            return {"expected": want, "actual": actual, "negative": neg, "db": H.db, "schema_version": R.schema_version(server, H.db)}
        finally:
            H.close()
            K.close()
            dbdir.close()
            shutil.rmtree(root, ignore_errors=True)


class _as:
    """the household seen with another credential as its Owner (for the refusal cases of record())"""
    def __init__(self, H, cred):
        self._H, self.owner = H, cred

    def cmd(self, cred, name, **kw):
        return self._H.cmd(cred, name, **kw)

    def __getattr__(self, k):
        return getattr(self._H, k)
