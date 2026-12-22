# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-S40 (BR V2.3 CR-11, Owner decision 2026-12-22): backups on two Google Drives, migration 9095, and the end of the
repeating BACKUP_TRASH_FAILED notice.

Two mock Google Drives (tests/py/mock_drive.py) with different owners play the two accounts; no real account, credential or
network. The code under test is the production code: the unattended runner tools/s4/scheduled_backup.py, the Executor handlers
and the two Drive vaults as bnx_exec.__main__.build makes them from the environment, the lease, promoter and watch functions of
the database. Simulated days as in br_cases_wp11. Restored balances come only from tests/oracle/br_oracle.py."""
import contextlib
import datetime as dt
import hashlib
import json
import os
import shutil
import tempfile
import uuid

import psycopg

import harness as h
import run_br_acceptance as R
import run_s4_core15 as C15
import br_cases_wp2 as W2
import br_cases_wp11 as B
import mock_drive
from bnx_exec import __main__ as executor_main
from bnx_exec import bkp, drive, restore, runner, store
import scheduled_backup

FIX = "S40_second_drive.json"
UPLOAD_TIME = "1798020000000000"            # the generation an AI-run backup records: an upload time, not a Drive file id (airun)


def differs(want, act):
    return sorted(k for k in set(want) | set(act) if want.get(k, "<absent>") != act.get(k, "<absent>"))


def finish(want, act, neg, db, server):
    d = differs(want, act)
    if d:
        raise R.Mismatch("; ".join(f"{k}: expected {want.get(k, '<absent>')!r} actual {act.get(k, '<absent>')!r}" for k in d))
    return {"expected": want, "actual": act, "negative": neg, "db": db, "schema_version": R.schema_version(server, db) if db else None}


def env2(m, folder):
    """the second Drive's part of the job environment; the OAuth client is the first Drive's (only the account differs)"""
    return {"BNX_DRIVE2_API": m.url, "BNX_DRIVE2_TOKEN_URL": m.url + "/token", "BNX_DRIVE2_REFRESH_TOKEN": "synthetic-refresh-two",
            "BNX_DRIVE2_VAULT_FOLDER_ID": folder}


class Duo:
    """a synthetic household with its first Drive (m1) and, when asked, a second one (m2) of another account"""
    def __init__(self, server, fx, second=False, chain=None):
        self.server, self.fx = server, fx
        self.dbdir, self.K = B.DbDir(extra=False), C15.Keys()
        self.root = tempfile.mkdtemp(prefix="bnx-s40-")
        self.clock = B.SimClock()
        self.m1, self.m2 = mock_drive.MockServer(), mock_drive.MockServer()
        self.m2.g.owner = "owner-perm-two"
        self.m1.__enter__(), self.m2.__enter__()
        if chain:                                       # a deployment whose migrations end at `chain`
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
        if second:
            self.dw2 = B.drive_world(self.m2)
            self.connect_second()
            self.second_copy("DRIVE")

    def connect_second(self):
        """the second Drive as the scheduled job gets it: BNX_DRIVE2_* in the environment, the vault made by the Executor's build"""
        self.cfg.env.update(env2(self.m2, self.dw2["vault"]))
        self.ctx.vault2 = executor_main.build(self.cfg)[0].vault2
        self.ctx.vault2.c.backoff = 0.005

    def second_copy(self, mode):
        return self.H.cmd(self.H.owner, "set_backup_regime", second_copy=mode, note="Synthetic: second Drive " + mode)

    def second_events(self, run=None):
        return [r[0] if r[1] is None else f"{r[0]}:{r[1]}" for r in B.definer_all(
            self.H, "select event, reason from bnx.backup_second_event where (%s::uuid is null or run_id = %s) order by id", (run, run))]

    def second_notices(self):
        return sorted(x for x, _ in B.alerts(self.H) if x.startswith("BACKUP_SECOND_"))

    def bytes_on(self, m, dw, prefix):
        """{name: SHA-256 of the stored bytes} of the untrashed vault objects on one Drive"""
        return {f["name"]: hashlib.sha256(f["content"]).hexdigest() for f in m.g.files.values()
                if dw["vault"] in f["parents"] and not f["trashed"] and f["name"].startswith(prefix)}

    def compare_drives(self, prefix):
        return self.bytes_on(self.m2, self.dw2, prefix) == self.bytes_on(self.m1, self.dw1, prefix) != {}

    def fire(self, day, hhmm="03:15"):
        """one firing of the schedule, the Worker's promoter tick and its watch 30 minutes later -> the runner's report"""
        at = B.clock_at(day, hhmm)
        self.clock.set(at)
        with B.sim_time(self.clock):
            rep = scheduled_backup.run(self.cfg, self.ctx, self.gw, self.gw, out=lambda s: None)
        B.promote(self.H)
        self.watch = self.H.worker.call("wrk_backup_watch", {"now": (at + dt.timedelta(minutes=30)).isoformat()})
        return rep

    def status(self):
        return self.H.app.call("q_backup_status", self.H.owner, {})

    def events(self, run=None):
        return [r[0] if r[1] is None else f"{r[0]}:{r[1]}" for r in B.definer_all(
            self.H, "select event, reason from bnx.backup_object_event where (%s::uuid is null or run_id = %s) order by id", (run, run))]

    def notices(self, kind):
        return [k for x, k in B.alerts(self.H) if x == kind]

    def verified(self):
        """the verified runs, oldest first"""
        return [r[0] for r in B.runs(self.H) if r[2] == "VERIFIED"]

    def close(self):
        for f in (self.H.close, lambda: self.m1.__exit__(), lambda: self.m2.__exit__(), self.K.close, self.dbdir.close):
            with contextlib.suppress(Exception):
                f()
        shutil.rmtree(self.root, ignore_errors=True)


# ------------------------------------------------------------------------------------------------ the repeating notice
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
        g.delete_forever(f)
        act["the vault folder itself is not visible"] = _trash(v, name, UPLOAD_TIME)
        act["the vault folder itself is not visible, drive id"] = _trash(v, name, a)
    want = {"upload time, file present": ["TRASHED", True], "upload time, file trashed by hand": "ABSENT",
            "drive id, file already in the trash": "TRASHED", "drive id, file deleted for good": "ABSENT", "upload time, no file": "ABSENT",
            "drive id gone, another file under the name": ["409 GENERATION_CHANGED", False], "the trash is refused": ["403 backendError", False],
            "the file cannot be read": ["403 backendError", False], "drive id, file present": ["TRASHED", True],
            "the vault folder itself is not visible": "404 notFound", "the vault folder itself is not visible, drive id": "404 notFound"}
    return finish(want, act, {}, None, server)


@R.case("AT-BR-S40", "trash_notice", FIX)
def s40_trash_notice(server, fx, exp):
    """A superseded backup recorded with an upload time whose file the Owner removed by hand is recorded as gone at the next
    maintenance, without a notice, and is not listed again. A superseded backup that Drive refuses to trash is tried at every
    firing and raises one notice, not one per day; when Drive allows it again the file is trashed."""
    days = fx["schedule"]["days"]
    act, want = {}, {}
    D = Duo(server, fx)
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
        for day in days[2:4]:
            with_db_date(D, day, lambda: (D.m1.g.fail_next.__setitem__(("PATCH", "/drive/v3/files/"), [403]), D.fire(day, "04:15")))
            D.m1.g.fail_next.clear()
        act["refused on two days"] = [D.events(b)[2:], D.notices("BACKUP_TRASH_FAILED")]
        want["refused on two days"] = [["TRASH_FAILED:DRIVE_403_backendError"] * 2, [b]]
        D.fire(days[3], "05:15")
        act["allowed again"] = [D.events(b)[-1], len(B.untrashed(D.m1, D.dw1))]
        want["allowed again"] = ["TRASHED", 1]
        return finish(want, act, {}, D.H.db, server)
    finally:
        D.close()


def with_db_date(D, day, fn):
    """the notices of two calendar days: the dedupe key of 9084 used the database's current_date, which a simulated clock does
    not move, so a dated key written by this firing is given the simulated day"""
    fn()
    with D.H.definer() as cx:
        cx.execute("update bnx_intake.notification set dedupe_key = replace(dedupe_key, current_date::text, %s) "
                   "where dedupe_key like 'BACKUP_TRASH_FAILED:%%'", (day,))
        cx.commit()


# ------------------------------------------------------------------------------------------------ two Drives
def second_step(rep):
    """the BACKUP_COPY step of a runner report: absent, CONFIG, or the status or refusal of its one item"""
    x = rep.get("BACKUP_COPY")
    if x is None or x.get("status") == "CONFIG":
        return x
    r = x["results"][0]
    return r["status"] if r["status"] == "STAGED" else r["reason"]


@R.case("AT-BR-S40", "config", FIX)
def s40_config(server, fx, exp):
    """The second Drive is configured by its own refresh token and folder. Nothing set: the scheduled run has no such step.
    Partly set: a configuration error naming what is missing. The OAuth client defaults to the first Drive's; the token,
    folder and account are never shared."""
    act = {}
    with mock_drive.MockServer() as m1, mock_drive.MockServer() as m2:
        base = {"BNX_GATEWAY_URL": "shim", "BNX_EXEC_AUDIENCE": "shim", "BNX_AGE_DRILL_IDENTITY_FILE": "synthetic", **m1.env(vault_folder="one")}
        full = {**base, **env2(m2, "two")}
        show = lambda e: [runner.Config(e).second_configured, runner.Config(e).missing("BACKUP_COPY")]      # noqa: E731
        act["not set"] = [runner.Config(base).second_configured, executor_main.build(runner.Config(base))[0].vault2]
        act["complete"] = show(full)
        act["no folder"] = show({k: v for k, v in full.items() if k != "BNX_DRIVE2_VAULT_FOLDER_ID"})
        act["no token"] = show({k: v for k, v in full.items() if k != "BNX_DRIVE2_REFRESH_TOKEN"})
        act["empty values are not set"] = runner.Config({**base, "BNX_DRIVE2_REFRESH_TOKEN": "", "BNX_DRIVE2_VAULT_FOLDER_ID": ""}).second_configured
        ctx = executor_main.build(runner.Config(full))[0]
        act["two vaults"] = [ctx.vault.folder, ctx.vault2.folder, ctx.vault.c.api == m1.url, ctx.vault2.c.api == m2.url,
                             ctx.vault2.c._cid == ctx.vault.c._cid, ctx.vault2.c._refresh != ctx.vault.c._refresh]
        own = executor_main.build(runner.Config({**full, "BNX_DRIVE2_CLIENT_ID": "own-client", "BNX_DRIVE2_CLIENT_SECRET": "own-secret"}))[0]
        act["own client"] = [own.vault2.c._cid, own.vault.c._cid]
    want = {"not set": [False, None], "complete": [True, []], "no folder": [True, ["second_vault"]], "no token": [True, ["second_vault"]],
            "empty values are not set": False, "two vaults": ["one", "two", True, True, True, True], "own client": ["own-client", "synthetic-client"]}
    return finish(want, act, {}, None, server)


@R.case("AT-BR-S40", "two_drives", FIX)
def s40_two_drives(server, fx, exp):
    """Off by default. Once the Owner switches it on, the firing after a backup copies it and its originals byte for byte to the
    second Drive, one untrashed backup stays on each Drive, and after the first Drive and the database are gone the second
    Drive and the Owner key alone restore the oracle's balances and the originals."""
    d1, d2 = fx["schedule"]["days"][:2]
    act, want = {}, {}
    D = Duo(server, fx)
    dropped = False
    try:
        H = D.H
        D.dw2 = B.drive_world(D.m2)
        B.register_originals(H, {"backup": {"originals": fx["originals"]}}, D.dw1)
        B.apply_upto(H, fx, "A")
        rep = D.fire(d1)
        act["no second Drive configured"] = second_step(rep)
        want["no second Drive configured"] = None
        D.connect_second()
        rep = D.fire(d1, "04:15")
        act["configured, not switched on"] = [second_step(rep), D.status()["second"]["state"], len(D.m2.g.files) - 3]
        want["configured, not switched on"] = ["NOTHING_TO_DO", "OFF", 0]
        r = D.second_copy("DRIVE")
        act["switched on"] = [r["changed"], r["second_copy"], r["neon_mode"], D.status()["second"]["state"]]
        want["switched on"] = [True, "DRIVE", "NATIVE_ONLY", "NONE"]
        rep = D.fire(d1, "05:15")
        a = D.verified()[0]
        st = D.status()["second"]
        act["first copy"] = [second_step(rep), st["state"], st["run_id"] == a, st["originals"], D.compare_drives(bkp.BACKUPS_PREFIX),
                             D.compare_drives(bkp.ORIGINALS_PREFIX)]
        want["first copy"] = ["STAGED", "CURRENT", True, {"listed": 3, "present": 0, "copied": 3, "missing": 0}, True, True]
        act["then nothing to do"] = second_step(D.fire(d1, "06:15"))
        want["then nothing to do"] = "NOTHING_TO_DO"
        B.apply_upto(H, fx, "B")
        D.fire(d2)
        act["after the next backup"] = [D.status()["second"]["state"], D.status()["second"]["run_id"] == a]
        want["after the next backup"] = ["BEHIND", True]
        D.fire(d2, "04:15")
        b = D.verified()[1]
        st = D.status()["second"]
        act["second copy"] = [st["state"], st["run_id"] == b, st["originals"], st["retained_objects"]]
        want["second copy"] = ["CURRENT", True, {"listed": 3, "present": 3, "copied": 0, "missing": 0}, 2]
        D.fire(d2, "05:15")
        act["one backup on each Drive"] = [D.compare_drives(bkp.BACKUPS_PREFIX), len(D.bytes_on(D.m2, D.dw2, bkp.BACKUPS_PREFIX)),
                                           D.status()["second"]["retained_objects"], D.second_events(a), D.second_events(b)]
        want["one backup on each Drive"] = [True, 1, 1, ["COPIED", "TRASHED"], ["COPIED"]]
        act["notices"], want["notices"] = D.second_notices(), []
        act["the second Drive's files are the Owner's alone"] = sorted({len(f["perms"]) for f in D.m2.g.files.values()})
        want["the second Drive's files are the Owner's alone"] = [1]
        uid, acs, db, ref = H.uid, H.acs, H.db, D.status()["reference"]
        # the first account and the database are lost
        D.m1.g.files.clear()
        H.close()
        dropped = B.drop_db(server, db)
        vault = drive.DriveStore(D.ctx.vault2.c, D.dw2["vault"])
        tgt = "bnx_brr_s40_" + uuid.uuid4().hex[:8]
        out = os.path.join(D.root, "restored")
        rr = bkp.restore_into(vault, bkp.latest_object(vault), D.K.owner_id, restore.LocalProvisioner(h.SERVERS[server], "postgres", D.dbdir.root, "bnx_brr_"),
                              tgt, out, tempfile.mkdtemp(dir=D.root), expect_instance=uid, expect_sha256=ref["object_sha256"])
        Rh = B.Restored(server, tgt, acs)
        try:
            bal = Rh.balances(fx["as_of"])
        finally:
            Rh.close()
        got = {o["name"]: open(os.path.join(out, "originals", hashlib.sha256(o["content"].encode()).hexdigest()), "rb").read() == o["content"].encode()
               for o in fx["originals"]}
        act["restored from the second Drive alone"] = [bal, rr["complete"], got]
        bexp = W2.flat({"final": exp["steps"]["B"]})
        want["restored from the second Drive alone"] = [{k: bexp[f"balances.{k}"] for k in fx["accounts"]}, True, {o["name"]: True for o in fx["originals"]}]
        sv = R.schema_version(server, tgt)
        B.drop_db(server, tgt)
        res = finish(want, act, {"source database dropped": dropped}, None, server)
        res.update(db=db, schema_version=sv)
        return res
    finally:
        D.close()


@R.case("AT-BR-S40", "second_fails", FIX)
def s40_second_fails(server, fx, exp):
    """The second Drive's authorization is revoked for three days: the first Drive's backup and clean-up go on as if it did not
    exist, the outage raises one failure notice and one overdue notice, the next firing after the repair catches up, and a new
    outage is a new notice."""
    days = fx["schedule"]["days"]
    act, want = {}, {}
    D = Duo(server, fx, second=True)
    try:
        B.apply_upto(D.H, fx, "A")
        D.m2.g.refresh_ok = False
        firsts = []
        for day in days[:3]:
            for hh in ("03:15", "04:15"):
                rep = D.fire(day, hh)
                firsts.append([rep["BACKUP"]["ok"], rep["BACKUP_MAINT"]["ok"], len(B.untrashed(D.m1, D.dw1))])
        st = D.status()
        act["first Drive"] = [firsts, [r[2] for r in B.runs(D.H)], st["reference"]["local_date"]]
        want["first Drive"] = [[[True, True, 1], [True, True, 1]] + [[True, True, 2], [True, True, 1]] * 2, ["VERIFIED"] * 3, days[2]]
        act["outage"] = [sorted(set(D.second_events())), st["second"]["state"], st["second"]["last_failure"]["reason"], D.second_notices(), D.watch["second_stale"]]
        want["outage"] = [["COPY_FAILED:DRIVE_400_TOKEN_REFRESH"], "NONE", "DRIVE_400_TOKEN_REFRESH", ["BACKUP_SECOND_FAILED", "BACKUP_SECOND_STALE"], True]
        D.m2.g.refresh_ok = True
        D.ctx.vault2.c._token = None
        D.m2.g.fail_next[("POST", "/upload")] = [429, 503]                                # retried inside the client
        D.fire(days[2], "05:15")
        act["repaired"] = [D.status()["second"]["state"], D.second_notices(), D.watch["second_stale"], D.compare_drives(bkp.BACKUPS_PREFIX)]
        want["repaired"] = ["CURRENT", ["BACKUP_SECOND_FAILED", "BACKUP_SECOND_STALE"], False, True]
        D.m2.g.refresh_ok, D.ctx.vault2.c._token = False, None
        D.fire(days[3]); D.fire(days[3], "04:15"); D.fire(days[3], "05:15")
        act["a new outage"] = [D.status()["second"]["state"], D.second_notices(), D.watch["second_stale"]]
        want["a new outage"] = ["BEHIND", ["BACKUP_SECOND_FAILED", "BACKUP_SECOND_FAILED", "BACKUP_SECOND_STALE"], False]
        return finish(want, act, {}, D.H.db, server)
    finally:
        D.close()


@R.case("AT-BR-S40", "refused_places", FIX)
def s40_refused_places(server, fx, exp):
    """Nothing is written into a folder that is shared or that belongs to the first Drive's account; a stored copy that is not
    the same bytes, or that is not the Owner's alone, is not counted and is moved to the trash; a damaged first object is
    not copied; a second copy Drive refuses to trash raises one notice."""
    d1, d2, d3 = fx["schedule"]["days"][:3]
    act, want = {}, {}
    D = Duo(server, fx, second=True)
    try:
        g2, v2, folder = D.m2.g, D.ctx.vault2, D.m2.g.files[D.dw2["vault"]]
        B.apply_upto(D.H, fx, "A")
        D.fire(d1)
        owner = list(folder["perms"])
        last = lambda: [D.second_events()[-1], len(B.untrashed(D.m2, D.dw2)), len(g2.uploads) + sum(1 for c in g2.calls if c[0] == "PUT")]   # noqa: E731
        D.m2.g.share(folder["id"])
        D.fire(d1, "04:15")
        act["shared folder"], want["shared folder"] = last(), ["COPY_FAILED:SECOND_NOT_OWNER_ONLY", 0, 0]
        folder["perms"] = [{"id": D.m1.g.owner, "type": "user", "role": "owner"}]
        D.fire(d1, "04:16")
        act["the first Drive's account"], want["the first Drive's account"] = last(), ["COPY_FAILED:SECOND_SAME_ACCOUNT", 0, 0]
        folder["perms"] = owner
        f1 = B.drive_file(D.m1, D.dw1, D.status()["reference"]["object_name"])[0]
        good, f1["content"] = f1["content"], f1["content"][:-1] + bytes([f1["content"][-1] ^ 1])
        D.fire(d1, "05:15")
        act["damaged first object"], want["damaged first object"] = last(), ["COPY_FAILED:FIRST_DIGEST", 0, 0]
        f1["content"] = good
        put = v2.put_file

        def damaged(name, src):
            meta = put(name, src)
            f = g2.files[meta["generation"]]
            f["content"] = f["content"][:-1] + bytes([f["content"][-1] ^ 1])
            return meta

        def shared(name, src):
            meta = put(name, src)
            g2.share(meta["generation"])
            return meta
        v2.put_file = damaged
        D.fire(d1, "05:16")
        act["damaged on the way"], want["damaged on the way"] = last()[:2], ["COPY_FAILED:SECOND_VERIFY", 0]
        v2.put_file = shared
        D.fire(d1, "05:17")
        act["shared after the upload"], want["shared after the upload"] = last()[:2], ["COPY_FAILED:SECOND_ACCESS", 0]
        v2.put_file = put
        act["one notice"], want["one notice"] = D.second_notices(), ["BACKUP_SECOND_FAILED"]
        D.fire(d1, "06:15")
        act["then accepted"], want["then accepted"] = [last()[:2], D.status()["second"]["state"]], [["COPIED", 1], "CURRENT"]
        a = D.verified()[0]
        D.fire(d2); D.fire(d2, "04:15")
        for day, hh in ((d2, "05:15"), (d2, "06:15"), (d3, "03:15")):
            g2.fail_next[("PATCH", "/drive/v3/files/")] = [403]
            D.fire(day, hh)
            g2.fail_next.clear()
        act["old copy cannot be trashed"] = [D.second_events(a), D.second_notices()]
        want["old copy cannot be trashed"] = [["COPY_FAILED:SECOND_NOT_OWNER_ONLY", "COPY_FAILED:SECOND_SAME_ACCOUNT", "COPY_FAILED:FIRST_DIGEST",
                                               "COPY_FAILED:SECOND_VERIFY", "COPY_FAILED:SECOND_ACCESS", "COPIED"] + ["TRASH_FAILED:DRIVE_403_backendError"] * 3,
                                              ["BACKUP_SECOND_FAILED", "BACKUP_SECOND_TRASH_FAILED"]]
        D.fire(d3, "04:15")
        act["trashed later"], want["trashed later"] = D.second_events(a)[-1], "TRASHED"
        return finish(want, act, {}, D.H.db, server)
    finally:
        D.close()


@R.case("AT-BR-S40", "originals", FIX)
def s40_originals(server, fx, exp):
    """Each original on the second Drive is proven by decryption: a good one already there is kept, a bad one is replaced, one that
    is damaged on the first Drive is reported once and never written; a run that is out of time continues at the next firing."""
    d1, d2, d3 = fx["schedule"]["days"][:3]
    act, want = {}, {}
    D = Duo(server, fx, second=True)
    budget = bkp.COPY_BUDGET_S
    try:
        g2 = D.m2.g
        B.register_originals(D.H, {"backup": {"originals": fx["originals"]}}, D.dw1)
        B.apply_upto(D.H, fx, "A")
        D.fire(d1)
        one = sorted((f for f in D.m1.g.files.values() if f["name"].startswith(bkp.ORIGINALS_PREFIX)), key=lambda f: f["name"])
        bad = D.m2.g.add(one[0]["name"], D.dw2["vault"], b"not an age file")
        bkp.COPY_BUDGET_S = 0
        D.fire(d1, "04:15")
        act["out of time"] = [D.second_events()[-1], D.status()["second"]["state"], len(D.bytes_on(D.m2, D.dw2, bkp.BACKUPS_PREFIX)), g2.files[bad]["trashed"],
                              D.second_notices()]
        want["out of time"] = ["COPY_PENDING", "NONE", 0, True, []]
        D.fire(d1, "05:15")
        bkp.COPY_BUDGET_S = budget
        # the third original is damaged on the first Drive after its own backup verified it
        good, one[2]["content"] = one[2]["content"], b"damaged"
        D.fire(d1, "06:15")
        act["continued, one damaged"] = [D.second_events(), D.status()["second"]["state"], D.status()["second"]["originals"], D.second_notices(),
                                         one[2]["name"] in D.bytes_on(D.m2, D.dw2, bkp.ORIGINALS_PREFIX)]
        want["continued, one damaged"] = [["COPY_PENDING", "COPY_PENDING", "COPIED"], "CURRENT", {"listed": 3, "present": 2, "copied": 0, "missing": 1},
                                          ["BACKUP_SECOND_ORIGINALS_INCOMPLETE"], False]
        D.fire(d2); D.fire(d2, "04:15")
        act["still damaged the next day"] = [D.status()["second"]["originals"], D.second_notices()]
        want["still damaged the next day"] = [{"listed": 3, "present": 2, "copied": 0, "missing": 1}, ["BACKUP_SECOND_ORIGINALS_INCOMPLETE"]]
        # repaired on the first Drive; the second holds another, equally good ciphertext of the first original
        one[2]["content"] = good
        plain = os.path.join(D.root, "plain"); enc = plain + ".age"
        o = next(x for x in fx["originals"] if hashlib.sha256(x["content"].encode()).hexdigest() in one[0]["name"])
        with open(plain, "wb") as f:
            f.write(o["content"].encode())
        from bnx_exec import agecli
        agecli.encrypt(plain, enc, [D.cfg.owner_recipient, D.cfg.drill_recipient])
        mine = next(f for f in g2.files.values() if f["name"] == one[0]["name"] and not f["trashed"])
        mine["content"] = open(enc, "rb").read()
        D.fire(d3); D.fire(d3, "04:15")
        act["repaired"] = [D.status()["second"]["originals"], mine["trashed"], one[2]["name"] in D.bytes_on(D.m2, D.dw2, bkp.ORIGINALS_PREFIX)]
        want["repaired"] = [{"listed": 3, "present": 2, "copied": 1, "missing": 0}, False, True]
        return finish(want, act, {}, D.H.db, server)
    finally:
        bkp.COPY_BUDGET_S = budget
        D.close()


def result(order, change):
    """the result a faithful job would stage for this work order, changed by `change(payload)`"""
    now, c = "2027-06-01T08:20:00+00:00", order["copy"] or {}
    n = (c.get("originals") or {}).get("listed", 0)
    p = {"started_at": now, "ended_at": now, "trash": [], "copy": {
        "run_id": c.get("run_id"), "result": "COPIED", "object": {"generation": "fSyntheticSecond", "remote_sha256": c.get("object_sha256")},
        "access": {"ok": True, "owner_only": True, "link_sharing": False, "permissions": 1}, "redownload_sha256_equal": True,
        "originals": {"listed": n, "present": n, "copied": 0, "missing": 0}}}
    change(p)
    return p


def stage(D, change):
    """a BACKUP_COPY result staged by hand under its own lease -> the promoter's answer"""
    L = D.gw.lease("BACKUP_COPY")
    D.gw.complete(L, "backup_recorded", result(L.input, change))
    B.promote(D.H)
    st, r = B.definer_all(D.H, "select state, result from bnx_intake.staging_payload order by staged_at desc limit 1")[0]
    return st if st == "PROMOTED" else (r or {}).get("reason", st)


def _copy(**kw):
    return lambda p: p["copy"].update(kw)


def _n(listed, present, copied, missing):
    return {"listed": listed, "present": present, "copied": copied, "missing": missing}


def _trashed(*runs):
    return lambda p: p.update(copy=None, trash=[{"run_id": r, "result": "TRASHED"} for r in runs])


# {case: (change of a good result, the refusal)}; three originals are listed
REFUSED = {
    "an unknown field": (lambda p: p.update(file="x"), "UNKNOWN_FIELD"),
    "an unknown field of the copy": (_copy(note="x"), "UNKNOWN_FIELD"),
    "a private key": (_copy(reason="age-secret-key-1synthetic"), "KEY_MATERIAL_REFUSED"),
    "an unknown run": (_copy(run_id=str(uuid.UUID(int=7))), "COPY_NOT_DUE"),
    "an unknown result": (_copy(result="DONE"), "COPY_RESULT"),
    "other bytes": (_copy(object={"generation": "f", "remote_sha256": "0" * 64}), "COPY_DIGEST"),
    "no re-download": (_copy(redownload_sha256_equal=False), "NOT_VERIFIED"),
    "access not checked": (_copy(access={"ok": False, "owner_only": True, "link_sharing": False}), "ACCESS"),
    "not owner only": (_copy(access={"ok": True, "owner_only": False, "link_sharing": False}), "ACCESS"),
    "a link": (_copy(access={"ok": True, "owner_only": True, "link_sharing": True}), "ACCESS"),
    "originals not counted": (_copy(originals=_n(3, 1, 1, 0)), "ORIGINALS"),
    "fewer originals than the manifest": (_copy(originals=_n(2, 2, 0, 0)), "ORIGINALS"),
    "no original counts": (_copy(originals={}), "ORIGINALS"),
}


def refusal_world(server, fx):
    D = Duo(server, fx, second=True)
    B.register_originals(D.H, {"backup": {"originals": fx["originals"]}}, D.dw1)
    B.apply_upto(D.H, fx, "A")
    D.ctx.vault2 = None                                         # only the first Drive takes part; results are staged by hand
    for k in [k for k in D.cfg.env if k.startswith("BNX_DRIVE2_")]:
        del D.cfg.env[k]
    for day in fx["schedule"]["days"][:2]:
        D.fire(day)
    return D


@R.case("AT-BR-S40", "refusals", FIX)
def s40_refusals(server, fx, exp):
    """The promoter counts a second copy only with every proof; the Owner's switch is validated, keeps the Neon choice, is closed to
    AI connections, and switched off it stops new copies and keeps the one that exists with its keys."""
    act, want = {}, {}
    D = refusal_world(server, fx)
    try:
        H = D.H
        a, b = D.verified()
        for name, (change, reason) in {**REFUSED, "trash of the current reference": (_trashed(b), "TRASH_NOT_DUE"),
                                       "trash of a backup never copied": (_trashed(a), "TRASH_NOT_DUE")}.items():
            act[name], want[name] = stage(D, change), reason
        act["nothing recorded, one notice"] = [D.second_events(), D.second_notices()]
        want["nothing recorded, one notice"] = [[], ["BACKUP_SECOND_FAILED"]]
        act["accepted"], want["accepted"] = stage(D, lambda p: None), "PROMOTED"
        act["the same copy twice"], want["the same copy twice"] = stage(D, _copy(run_id=b)), "COPY_NOT_DUE"
        act["events"], want["events"] = D.second_events(), ["COPIED"]

        def cmd(cred=None, **kw):
            try:
                r = H.cmd(cred or H.owner, "set_backup_regime", **kw)
                return [r["changed"], r["neon_mode"], r["second_copy"]]
            except psycopg.Error as e:
                return (e.diag.message_primary or "").split(":")[0]
        note = {"note": "Synthetic change"}
        act["switch: bad value"] = cmd(second_copy="S3", **note)
        act["switch: no choice"] = cmd(**note)
        act["switch: no note"] = cmd(second_copy="NONE")
        act["switch: unknown key"] = cmd(second_copy="NONE", account="x", **note)
        act["switch: unchanged"] = cmd(second_copy="DRIVE", **note)
        act["switch: Neon alone"] = cmd(neon_mode="MANAGED", **note)
        act["switch: off"] = cmd(second_copy="NONE", **note)
        act["switch: both"] = cmd(second_copy="DRIVE", neon_mode="NATIVE_ONLY", **note)
        from run_s4_core4 import bearer
        ai = bearer(H, ["finance.read"], acs=[x["account_currency_id"] for x in H.acs.values()])
        act["switch: an AI connection"] = cmd(ai, second_copy="NONE", **note)
        want.update({"switch: bad value": "VALIDATION_FAILED", "switch: no choice": "VALIDATION_FAILED", "switch: no note": "VALIDATION_FAILED",
                     "switch: unknown key": "VALIDATION_FAILED", "switch: unchanged": [False, "NATIVE_ONLY", "DRIVE"],
                     "switch: Neon alone": [True, "MANAGED", "DRIVE"], "switch: off": [True, "MANAGED", "NONE"],
                     "switch: both": [True, "NATIVE_ONLY", "DRIVE"], "switch: an AI connection": "FORBIDDEN_CHANNEL"})
        cmd(second_copy="NONE", **note)
        K2 = C15.Keys()                                         # both backup keys are replaced; the next backup uses the new ones
        try:
            C15.register(H, K2, "owner-k2b", "drill-k2b")
            D.cfg.owner_recipient, D.cfg.drill_recipient, D.cfg.drill_identity = K2.recipient(K2.owner_id), K2.recipient(K2.drill_id), K2.drill_id
            D.fire(fx["schedule"]["days"][2])
        finally:
            K2.close()
        st = D.status()["second"]
        act["off: no work"] = [B.definer_all(H, "select bnx.exec_work_order('BACKUP_COPY', null)->'copy'")[0][0], st["state"], st["retained_objects"],
                               D.watch["second_stale"]]
        want["off: no work"] = [None, "OFF", 1, False]
        # the old keys still open the copy on the second Drive, so they are kept for as long as it is there
        act["keys of the kept copy"] = {k["key_id"]: k["prune_after"] for k in D.status()["keys"]}
        want["keys of the kept copy"] = {k: "infinity" for k in ("owner-k2a", "owner-k2b", "drill-k2a", "drill-k2b")}
        return finish(want, act, {}, H.db, server)
    finally:
        D.close()


@R.case("AT-BR-S40", "upgrade_9094", FIX)
def s40_upgrade(server, fx, exp):
    """A 9094 deployment with a verified backup and a superseded one that could not be trashed: only 9095 and later are applied,
    the ledger, the runs and the regime do not change, the second copy is off, and further failed attempts add one notice, not
    one per day."""
    import br_cases_wp12b as W12B
    days = fx["schedule"]["days"]
    act, want = {}, {}
    D = Duo(server, fx, chain="9094")
    try:
        B.apply_upto(D.H, fx, "A")
        D.fire(days[0]); D.fire(days[1])
        a = D.verified()[0]
        D.m1.g.fail_next[("PATCH", "/drive/v3/files/")] = [403]
        with_db_date(D, days[1], lambda: D.fire(days[1], "04:15"))
        D.m1.g.fail_next.clear()
        q = ("select (select jsonb_agg(to_jsonb(r) order by run_id) from bnx.backup_run r)::text, (select count(*) from bnx.journal_line), "
             "(select max(version) from bnx.backup_regime), (select ledger_version from bnx.backup_run order by started_at desc limit 1)")
        before, n0 = B.definer_all(D.H, q), D.notices("BACKUP_TRASH_FAILED")
        out = h.migrate(server, D.H.db)
        D.H.owner = D.H.login("g-owner")
        act["applied"] = sorted(set(x.split()[1] for x in out.stdout.splitlines() if x.startswith("apply ")))
        want["applied"] = W12B.committed_after("9094")
        act["unchanged"], want["unchanged"] = B.definer_all(D.H, q) == before, True
        s = D.status()
        act["second copy off"], want["second copy off"] = [s["regime"]["second_copy"], s["second"]["state"], s["second"]["retained_objects"]], ["NONE", "OFF", 0]
        D.m1.g.fail_next[("PATCH", "/drive/v3/files/")] = [403]
        D.fire(days[1], "05:15")
        D.m1.g.fail_next.clear()
        D.m1.g.fail_next[("PATCH", "/drive/v3/files/")] = [403]
        D.fire(days[1], "06:15")
        D.m1.g.fail_next.clear()
        act["notices"], want["notices"] = [n0, D.notices("BACKUP_TRASH_FAILED")], [[a], [a, a]]        # the last dated one, then one undated
        act["privileges, audit chain"] = [len(B.definer_all(D.H, "select bnx.audit_privileges()->'violations'")[0][0]), B.definer_all(D.H, "select bnx.audit_verify()")[0][0]]
        want["privileges, audit chain"] = [0, 0]
        return finish(want, act, {}, D.H.db, server)
    finally:
        D.close()


REFUSAL, STATE, PRUNE = "bnx.backup_second_refusal(jsonb)", "bnx.backup_second_state(timestamptz)", "bnx.backup_key_prune_after(text)"
TRASH_DUE, COPY_DUE = "bnx.backup_second_trash_due()", "bnx.backup_second_copy_due()"
# One rule of 9095 changed at a time (the text replaced occurs exactly once in the function): one probe must then differ.
MUTANTS = [
    ("an unknown field is accepted", REFUSAL, "k not in ('started_at','ended_at','trash','copy')", "false"),
    ("an unknown field of the copy is accepted", REFUSAL, "k not in ('run_id','result','reason','object','access','redownload_sha256_equal','originals')", "false"),
    ("key material is accepted", REFUSAL, "not bnx.backup_payload_ok(pl)", "false"),
    ("any run may be copied", REFUSAL, "b.run_id::text = c->>'run_id' and b.outcome", "b.outcome"),
    ("a copy counts twice", REFUSAL, "e.run_id = b.run_id and e.event = 'COPIED'", "false"),
    ("any result name", REFUSAL, "return 'COPY_RESULT'", "null"),
    ("the bytes are not compared", REFUSAL, "c#>>'{object,remote_sha256}' is distinct from r.object_sha256", "false"),
    ("the re-download is not needed", REFUSAL, "return 'NOT_VERIFIED'", "null"),
    ("the access check is not needed", REFUSAL, "c#>'{access,ok}' is distinct from 'true'::jsonb", "false"),
    ("others may have access", REFUSAL, "c#>'{access,owner_only}' is distinct from 'true'::jsonb", "false"),
    ("a link is accepted", REFUSAL, "c#>'{access,link_sharing}' is distinct from 'false'::jsonb", "false"),
    ("the manifest's count is not compared", REFUSAL, "(o->>'listed')::int <> bnx.backup_originals_listed(r.manifest)", "false"),
    ("the original counts need not add up", REFUSAL, "(o->>'listed')::int <> (o->>'present')::int + (o->>'copied')::int + (o->>'missing')::int", "false"),
    ("any copy may be trashed", REFUSAL, "not exists (select 1 from bnx.backup_second_trash_due() d where d.run_id::text = x->>'run_id')", "false"),
    ("a copy may be trashed twice in one result", REFUSAL, "y where y->>'run_id' = x->>'run_id') > 1", "y where y->>'run_id' = x->>'run_id') > 9"),
    ("the only copy is trashed", TRASH_DUE, "where n.started_at > r.started_at", "where true"),
    ("the clean-start archive is trashed", TRASH_DUE, "c.step = 'RESET' and", "false and"),
    ("the Owner's switch is ignored", COPY_DUE, "(bnx.backup_regime_at()).second_copy = 'DRIVE'", "true"),
    ("a copied backup is due again", COPY_DUE, "c.run_id = r.run_id and c.event = 'COPIED'", "false"),
    ("overdue although the reference is there", STATE, "st in ('NONE','BEHIND') and", "st <> 'OFF' and"),
    ("overdue counts from before the switch", STATE, "greatest(since, coalesce(", "greatest(null, coalesce("),
    ("overdue counts from the switch only", STATE, "since := greatest(since, ", "since := least(since, "),
    ("a trashed copy still counts", "bnx.backup_second_live()", "t.event = 'TRASHED'", "false"),
    ("the keys of a live copy are not kept", PRUNE, "from bnx.backup_second_live() s", "from (select * from bnx.backup_second_live() where false) s"),
    ("no grace for the keys of a trashed copy", PRUNE, "where e.event = 'TRASHED' and (r.drill", "where false and (r.drill"),
]


def probe(cx, a, b):
    """what 9095 decides, step by step, for a superseded backup a and the reference b; the caller rolls the transaction back"""
    one = lambda q, *p: cx.execute(q, p).fetchone()[0]                                                             # noqa: E731
    order = lambda: one("select bnx.backup_second_order()")                                                        # noqa: E731
    refusal = lambda order, change: one("select bnx.backup_second_refusal(%s::jsonb)", json.dumps(result(order, change)))   # noqa: E731
    due = lambda: ["ab"[t["run_id"] == b] for t in order()["trash"]]                                               # noqa: E731
    copied = lambda r: cx.execute("insert into bnx.backup_second_event(run_id, event, generation, object_sha256, access, originals, staging_id) "   # noqa: E731
                                  "select run_id, 'COPIED', 'f', object_sha256, access, '{}', gen_random_uuid() from bnx.backup_run where run_id = %s", (r,))
    late = lambda hours: one("select bnx.backup_second_state((select started_at from bnx.backup_run where run_id = %s) + make_interval(hours => %s))", b, hours)   # noqa: E731
    key = lambda: str(one("select case when x = 'infinity' then 'kept' else (x::date - current_date)::text end "   # noqa: E731
                          "from bnx.backup_key_prune_after('owner-k2z') x"))
    # the key of the older backup only: the reference does not need it
    cx.execute("alter table bnx.backup_run disable trigger user")
    cx.execute("alter table bnx.backup_second_event disable trigger user")
    cx.execute("insert into bnx.backup_key_registry select (jsonb_populate_record(k, jsonb_build_object('key_id', 'owner-k2z', 'recipient_fingerprint', repeat('9', 64)))).* "
               "from bnx.backup_key_registry k where k.key_id = 'owner-k2a'")
    cx.execute("update bnx.backup_run set owner_key_id = 'owner-k2z' where run_id = %s", (a,))
    out = {}
    first = order()
    out["due at first"] = ["b" if (first["copy"] or {}).get("run_id") == b else first["copy"], first["trash"]]
    for name, (change, _) in REFUSED.items():
        out[name] = refusal(first, change)
    out["a good copy"] = refusal(first, lambda p: None)
    out["overdue without a copy"] = [late(23)["stale"], late(25)["stale"]]     # a is one day older than b
    cx.execute("update bnx.backup_run set started_at = '2020-01-01' where run_id = %s", (a,))
    out["overdue counts from the switch"] = one("select bnx.backup_second_state(now() + interval '1 hour')")["stale"]
    cx.execute("update bnx.backup_run set started_at = (select started_at from bnx.backup_run where run_id = %s) - interval '1 day' where run_id = %s", (b, a))
    copied(a)
    out["one old copy"] = [due(), late(1)["state"], late(23)["stale"], late(25)["stale"], key(), refusal(first, _trashed(a))]
    copied(b)
    out["both copies"] = [due(), order()["copy"], late(1)["state"], late(999)["stale"], refusal(first, _trashed(a)), refusal(first, _trashed(a, a)),
                          refusal(first, _trashed(b)), refusal(first, lambda p: None)]
    cx.execute("savepoint archive")
    cx.execute("alter table bnx.clean_start_event drop constraint clean_start_event_auth_id_fkey")
    cx.execute("insert into bnx.clean_start_event(step, auth_id, backup_run_id) values ('RESET', gen_random_uuid(), %s)", (a,))
    out["a is the clean-start archive"] = due()
    cx.execute("rollback to savepoint archive")
    cx.execute("insert into bnx.backup_second_event(run_id, event, staging_id) values (%s, 'TRASHED', gen_random_uuid())", (a,))
    cx.execute("update bnx.backup_run set started_at = case when run_id = %s then timestamptz '2020-01-01' else '2020-02-01' end", (a,))
    out["the old copy is gone"] = [due(), late(1)["retained_objects"], key()]          # the first Drive's grace ended long ago
    cx.execute("delete from bnx.backup_second_event")
    cx.execute(
        "insert into bnx.backup_regime(version, policy, neon_mode, superseded, max_attempts, stale_hours, drill_days, trash_grace_days, note) "
        "select version + 1, policy, neon_mode, superseded, max_attempts, stale_hours, drill_days, trash_grace_days, 'Synthetic: off' "
        "from bnx.backup_regime order by version desc limit 1")
    out["switched off"] = [order()["copy"], late(999)["state"], late(999)["stale"]]
    return out


PROBE = {"due at first": ["b", []], **{k: r for k, (_, r) in REFUSED.items()}, "a good copy": None, "overdue without a copy": [False, True],
         "overdue counts from the switch": False, "one old copy": [[], "BEHIND", False, True, "kept", "TRASH_NOT_DUE"],
         "both copies": [["a"], None, "CURRENT", False, None, "TRASH_NOT_DUE", "TRASH_NOT_DUE", "COPY_NOT_DUE"], "a is the clean-start archive": [],
         "the old copy is gone": [[], 1, "30"], "switched off": [None, "OFF", False]}


@R.case("AT-BR-S40", "mutation", FIX)
def s40_mutation(server, fx, exp):
    """Each rule of the second Drive's work order, refusal, state and key retention, changed alone, changes what the probe
    observes, so the probe tests each of them. Every mutant runs in a transaction that is rolled back."""
    D = refusal_world(server, fx)
    try:
        a, b = D.verified()

        def observe(mutant=None):
            with D.H.definer() as cx:
                try:
                    if mutant:
                        fn, old, new = mutant
                        src = cx.execute("select pg_get_functiondef(%s::regprocedure)", (fn,)).fetchone()[0]
                        if src.count(old) != 1:
                            raise R.Mismatch(f"mutant text not found once in {fn}: {old[:60]}")
                        cx.execute(src.replace(old, new))
                    return probe(cx, a, b)
                finally:
                    cx.rollback()
        act = {"unchanged": observe()}
        want = {"unchanged": PROBE, **{m[0]: "killed" for m in MUTANTS}}
        neg = {}
        for name, *mutant in MUTANTS:
            try:
                d = differs(PROBE, observe(mutant))
            except psycopg.Error as e:
                d = [type(e).__name__]
            act[name], neg[name] = "killed" if d else "SURVIVED", d[:3]
        return finish(want, act, neg, D.H.db, server)
    finally:
        D.close()
