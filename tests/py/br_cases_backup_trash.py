# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-S40 (BR V2.3 CR-11, BR-BKP-4): an old backup that is already gone, or that cannot be moved to the trash. Migration 9095
and DriveStore.trash; docs/v2/WP11_Backup_Drive_Account.md.

The Google Drive is a mock (tests/py/mock_drive.py); no real account, credential or network. The code under test is the production
code: the unattended runner tools/s4/scheduled_backup.py, the Executor handlers and the database's lease, promoter and watch
functions. Simulated days as in br_cases_wp11."""
import contextlib
import datetime as dt
import os
import shutil
import tempfile
import uuid

import harness as h
import run_br_acceptance as R
import run_s4_core15 as C15
import br_cases_wp2 as W2
import br_cases_wp11 as B
import mock_drive
from bnx_exec import bkp, drive, store
import scheduled_backup

FIX = "S40_backup_trash.json"
UPLOAD_TIME = "1798020000000000"            # the generation an AI-run backup records: an upload time, not a Drive file id (airun)
MAINT, KEY = "bnx.wrk_backup_maint_state(uuid)", "'BACKUP_TRASH_FAILED:' || (x->>'run_id'), true"


def differs(want, act):
    return sorted(k for k in set(want) | set(act) if want.get(k, "<absent>") != act.get(k, "<absent>"))


def finish(want, act, neg, db, server):
    d = differs(want, act)
    if d:
        raise R.Mismatch("; ".join(f"{k}: expected {want.get(k, '<absent>')!r} actual {act.get(k, '<absent>')!r}" for k in d))
    return {"expected": want, "actual": act, "negative": neg, "db": db, "schema_version": R.schema_version(server, db) if db else None}


class Home:
    """a synthetic household with its mock Drive; `chain` makes it a deployment whose migrations end there"""
    def __init__(self, server, fx, chain=None):
        self.server, self.fx = server, fx
        self.dbdir, self.K = B.DbDir(extra=False), C15.Keys()
        self.root = tempfile.mkdtemp(prefix="bnx-s40-")
        self.clock = B.SimClock()
        self.m1 = mock_drive.MockServer()
        self.m1.__enter__()
        if chain:
            import br_cases_wp12b as W12B
            for f in W12B.committed_after(chain):
                os.remove(os.path.join(self.dbdir.mig, f))
            self.H = W2.populate(W12B.household_on(server, "bnx_br_s40up_" + uuid.uuid4().hex[:8], self.dbdir.mig), fx)
            self.H.applied = 0
        else:
            self.H = B.world(server, fx, self.dbdir, events=False)
        self.dw1 = B.drive_world(self.m1, {"originals": fx["originals"]})
        C15.register(self.H, self.K)
        self.cfg, self.ctx = B.exec_ctx(server, self.H, self.K, self.root, self.m1, self.dw1, self.dbdir, neon_on=False)
        self.gw = B.SimGateway(self.H, self.clock)

    def fire(self, day, hhmm="03:15"):
        """one firing of the schedule, the Worker's promoter tick and its watch 30 minutes later -> the runner's report"""
        at = B.clock_at(day, hhmm)
        self.clock.set(at)
        with B.sim_time(self.clock):
            rep = scheduled_backup.run(self.cfg, self.ctx, self.gw, self.gw, out=lambda s: None)
        B.promote(self.H)
        self.H.worker.call("wrk_backup_watch", {"now": (at + dt.timedelta(minutes=30)).isoformat()})
        return rep

    def events(self, run=None):
        return [r[0] if r[1] is None else f"{r[0]}:{r[1]}" for r in B.definer_all(
            self.H, "select event, reason from bnx.backup_object_event where (%s::uuid is null or run_id = %s) order by id", (run, run))]

    def notices(self, kind):
        return [k for x, k in B.alerts(self.H) if x == kind]

    def verified(self):
        """the verified runs, oldest first"""
        return [r[0] for r in B.runs(self.H) if r[2] == "VERIFIED"]

    def close(self):
        for f in (self.H.close, lambda: self.m1.__exit__(), self.K.close, self.dbdir.close):
            with contextlib.suppress(Exception):
                f()
        shutil.rmtree(self.root, ignore_errors=True)


def _vault(m, folder):
    c = drive.DriveClient.from_env(m.env())
    c.backoff = 0.001
    return drive.DriveStore(c, folder)


def _trash(v, name, gen):
    try:
        r = v.trash(name, gen)
        return "TRASHED"
    except store.ObjectMissing:
        return "ABSENT"
    except drive.DriveError as e:
        return f"{e.status} {e.reason}"


@R.case("AT-BR-S40", "trash_lookup", FIX)
def s40_trash_lookup(server, fx, exp):
    """DriveStore.trash decides from what is really in the vault folder: an object whose recorded generation is an upload time
    is found by name; an object that is gone counts as gone; an object that cannot be seen or trashed, or another file under
    the same name, stays an error."""
    act, name = {}, bkp.BACKUPS_PREFIX + "2026/12/x.age"
    with mock_drive.MockServer() as m:
        g = m.g
        f = g.folder("vault")
        v = _vault(m, f)
        a = g.add(name, f, b"one")
        act["upload time, file present"] = [_trash(v, name, UPLOAD_TIME), g.files[a]["trashed"]]
        act["upload time, file trashed by hand"] = _trash(v, name, UPLOAD_TIME)
        act["drive id, file already in the trash"] = _trash(v, name, a)
        g.delete_forever(a)
        act["drive id, file deleted for good"] = _trash(v, name, a)
        act["upload time, no file"] = _trash(v, name, UPLOAD_TIME)
        b = g.add(name, f, b"two")
        act["drive id gone, another file under the name"] = [_trash(v, name, a), g.files[b]["trashed"]]
        g.fail_next[("PATCH", "/drive/v3/files/")] = [403]
        act["the trash is refused"] = [_trash(v, name, b), g.files[b]["trashed"]]
        g.fail_next[("GET", "/drive/v3/files/" + b)] = [403]
        act["the file cannot be read"] = [_trash(v, name, b), g.files[b]["trashed"]]
        act["drive id, file present"] = [_trash(v, name, b), g.files[b]["trashed"]]
        with mock_drive.MockServer() as other:                  # the vault moved to another Google account, which cannot see the old file
            act["drive id of another account"] = _trash(_vault(other, other.g.folder("vault")), name, b)
        g.delete_forever(f)
        act["the vault folder itself is not visible"] = _trash(v, name, UPLOAD_TIME)
        act["the vault folder itself is not visible, drive id"] = _trash(v, name, a)
    want = {"upload time, file present": ["TRASHED", True], "upload time, file trashed by hand": "ABSENT",
            "drive id, file already in the trash": "TRASHED", "drive id, file deleted for good": "ABSENT", "upload time, no file": "ABSENT",
            "drive id gone, another file under the name": ["409 GENERATION_CHANGED", False], "the trash is refused": ["403 backendError", False],
            "the file cannot be read": ["403 backendError", False], "drive id, file present": ["TRASHED", True], "drive id of another account": "ABSENT",
            "the vault folder itself is not visible": "404 notFound", "the vault folder itself is not visible, drive id": "404 notFound"}
    return finish(want, act, {}, None, server)


def with_db_date(D, day, fn):
    """the notices of two calendar days: the dedupe key of 9084 used the database's current_date, which a simulated clock does
    not move, so a dated key written by this firing is given the simulated day"""
    fn()
    with D.H.definer() as cx:
        cx.execute("update bnx_intake.notification set dedupe_key = replace(dedupe_key, current_date::text, %s) "
                   "where dedupe_key like 'BACKUP_TRASH_FAILED:%%'", (day,))
        cx.commit()


def refuse(D, days, hhmm="04:15"):
    """a firing on each day while Drive refuses to move the old backup to the trash"""
    for day in days:
        D.m1.g.fail_next[("PATCH", "/drive/v3/files/")] = [403]
        with_db_date(D, day, lambda: D.fire(day, hhmm))
        D.m1.g.fail_next.clear()


@R.case("AT-BR-S40", "trash_notice", FIX)
def s40_trash_notice(server, fx, exp):
    """A superseded backup recorded with an upload time whose file the Owner removed by hand is recorded as gone at the next
    maintenance, without a notice, and is not listed again. A superseded backup that Drive refuses to trash is tried at every
    firing and raises one notice, not one per day; when Drive allows it again the file is trashed."""
    days = fx["schedule"]["days"]
    act, want = {}, {}
    D = Home(server, fx)
    try:
        B.apply_upto(D.H, fx, "A")
        put = D.ctx.vault.put_file
        D.ctx.vault.put_file = lambda name, src: {**put(name, src), "generation": UPLOAD_TIME}        # an AI-run upload
        D.fire(days[0])
        D.ctx.vault.put_file = put
        a = D.verified()[0]
        name_a = B.runs(D.H)[0][5]
        B.drive_file(D.m1, D.dw1, name_a)[0]["trashed"] = True                                       # trashed by hand
        D.fire(days[1])                                                                              # B supersedes A
        D.fire(days[1], "04:15")
        D.fire(days[2])
        act["removed by hand"] = [D.events(a), D.notices("BACKUP_TRASH_FAILED")]
        want["removed by hand"] = [["PUBLISHED", "SUPERSEDED", "TRASHED:ABSENT"], []]
        # C superseded B at days[2]; Drive refuses the trash on two days
        b = D.verified()[1]
        refuse(D, days[2:4])
        act["refused on two days"] = [D.events(b)[2:], D.notices("BACKUP_TRASH_FAILED")]
        want["refused on two days"] = [["TRASH_FAILED:DRIVE_403_backendError"] * 2, [b]]
        D.fire(days[3], "05:15")
        act["allowed again"] = [D.events(b)[-1], len(B.untrashed(D.m1, D.dw1))]
        want["allowed again"] = ["TRASHED", 1]
        return finish(want, act, {}, D.H.db, server)
    finally:
        D.close()


@R.case("AT-BR-S40", "upgrade_9094", FIX)
def s40_upgrade(server, fx, exp):
    """A 9094 deployment with a verified backup and an old one that Drive refused to trash on two days (one notice a day): only 9095
    and later are applied, the backup records and the ledger do not change, and further refusals on two days add one notice."""
    import br_cases_wp12b as W12B
    days = fx["schedule"]["days"]
    act, want = {}, {}
    D = Home(server, fx, chain="9094")
    try:
        B.apply_upto(D.H, fx, "A")
        D.fire(days[0])
        D.fire(days[1])
        a = D.verified()[0]
        refuse(D, days[1:3])
        a_only = lambda: [k for k in D.notices("BACKUP_TRASH_FAILED") if k == a]
        act["before"], want["before"] = a_only(), [a, a]
        q = ("select (select jsonb_agg(to_jsonb(r) order by run_id) from bnx.backup_run r)::text, "
             "(select jsonb_agg(to_jsonb(e) order by id) from bnx.backup_object_event e)::text, (select count(*) from bnx.journal_line)")
        before = B.definer_all(D.H, q)
        out = h.migrate(server, D.H.db)
        D.H.owner = D.H.login("g-owner")
        act["applied"] = sorted(set(x.split()[1] for x in out.stdout.splitlines() if x.startswith("apply ")))
        want["applied"] = W12B.committed_after("9094")
        act["unchanged"], want["unchanged"] = B.definer_all(D.H, q) == before, True
        refuse(D, days[3:5])
        act["after"], want["after"] = a_only(), [a, a, a]
        act["privileges, audit chain"] = [len(B.definer_all(D.H, "select bnx.audit_privileges()->'violations'")[0][0]),
                                          B.definer_all(D.H, "select bnx.audit_verify()")[0][0]]
        want["privileges, audit chain"] = [0, 0]
        return finish(want, act, {}, D.H.db, server)
    finally:
        D.close()


@R.case("AT-BR-S40", "mutation", FIX)
def s40_mutation(server, fx, exp):
    """With the dated notice key of 9084 put back, two refused days give two notices: the notice test above depends on 9095."""
    days = fx["schedule"]["days"]
    D = Home(server, fx)
    try:
        with D.H.definer() as cx:
            src = cx.execute("select pg_get_functiondef(%s::regprocedure)", (MAINT,)).fetchone()[0]
            if src.count(KEY) != 1:
                raise R.Mismatch(f"notice key not found once in {MAINT}")
            cx.execute(src.replace(KEY, "'BACKUP_TRASH_FAILED:' || (x->>'run_id') || ':' || current_date, true"))
            cx.commit()
        B.apply_upto(D.H, fx, "A")
        D.fire(days[0])
        D.fire(days[1])
        a = D.verified()[0]
        refuse(D, days[1:3])
        act = {"notices of the first backup": [k for k in D.notices("BACKUP_TRASH_FAILED") if k == a]}
        return finish({"notices of the first backup": [a, a]}, act, {}, D.H.db, server)
    finally:
        D.close()
