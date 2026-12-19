# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP14 acceptance cases (docs/v2/WP14_Release.md).

AT-BR-INT-9 (BR-0.7, BR-IN-8): excluded fields stay in the originals. Synthetic originals carry a marker for every excluded
field; the bounded extraction (the host sends allowlisted facts only) succeeds; every recognizable marker offered to the
database is refused; afterwards no marker is anywhere in the database or in the answers. Encrypted artifacts stay readable
across key changes, and missing keys, other identities and tampering stop a restore before a database is created.

AT-BR-REG (BR-IN-9, BR-ACC-1): the Amendment 02 registry, alias, discovery and wallet tests mapped into the BR runner
(AT-REG-01..10 and 12, AT-PAY-01/02; AT-REG-11 retired by Q14).

The markers are generated at run time: the repository scans refuse a committed SIN or card number. Evidence records marker
kinds and counts, never values."""
import copy
import hashlib
import importlib
import json
import os
import random
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import uuid

import harness as h
import run_br_acceptance as R
import run_s4_core1 as C1
import run_s4_core3 as C3
import br_cases_s08 as S

ROOT = h.ROOT


# ------------------------------------------------------------------------------------------------------------ markers
def _luhn(body):
    tot = 0
    for i, ch in enumerate(reversed(body)):
        d = int(ch)
        if i % 2 == 0:
            d *= 2
            d = d - 9 if d > 9 else d
        tot += d
    return body + str((10 - tot % 10) % 10)


def markers():
    rnd = random.Random()
    digits = lambda n: "".join(str(rnd.randrange(10)) for _ in range(n))     # noqa: E731
    return {"SIN": _luhn(str(rnd.randrange(1, 8)) + digits(7)),
            "CARD_NUMBER": _luhn("4" + digits(14)),
            "ACCOUNT_NUMBER": str(rnd.randrange(1, 10)) + digits(11),
            "PHONE": f"(613) 555-01{rnd.randrange(10, 100)}",
            "ADDRESS": f"{rnd.randrange(10, 1000)} Marker{''.join(rnd.choice('bcdfghjkmnpqrstvwxz') for _ in range(5))} Crescent",
            "GOVERNMENT_ID": "PZ" + str(rnd.randrange(1, 10)) + digits(6)}


def _forms(v):
    """the marker as written and its digits alone (a value stored without its separators is still the value)"""
    d = "".join(c for c in v if c.isdigit())
    return {v} | ({d} if len(d) >= 7 else set())


def _scrub(text, mk):
    for v in mk.values():
        for x in sorted(_forms(v), key=len, reverse=True):
            text = text.replace(x, "<marker>")
    return text


def with_originals(fx, mk):
    """the fixture with every original file holding every marker: complete, unredacted originals (BR-IN-8)"""
    f2 = copy.deepcopy(fx)
    block = "\n".join(f"{k.replace('_', ' ').title()}: {v}" for k, v in sorted(mk.items()))
    for f in f2["intake"]["files"]:
        f["content"] = f["content"] + "\n" + block + "\n"
    return f2


def scan_db(H, mk):
    """{schema.table.column: rows holding a marker} over every text, character, json and array column of every table"""
    forms = sorted({x for v in mk.values() for x in _forms(v)})
    hits = {}
    with H.definer() as cx:
        cols = cx.execute("select c.table_schema, c.table_name, c.column_name from information_schema.columns c "
                          "join information_schema.tables t on t.table_schema = c.table_schema and t.table_name = c.table_name "
                          "where t.table_type = 'BASE TABLE' and c.table_schema not in ('pg_catalog', 'information_schema') "
                          "and c.table_schema not like 'pg\\_%%' "
                          "and c.data_type in ('text', 'character varying', 'character', 'json', 'jsonb', 'ARRAY') order by 1, 2, 3").fetchall()
        for s, t, c in cols:
            q = f'select count(*) from "{s}"."{t}" where ' + " or ".join(f'strpos("{c}"::text, %s) > 0' for _ in forms)
            try:
                n = cx.execute(q, forms).fetchone()[0]
            except Exception:                                     # noqa: BLE001 - a column the definer cannot read is reported
                cx.rollback()
                hits[f"{s}.{t}.{c}"] = "unreadable"
                continue
            if n:
                hits[f"{s}.{t}.{c}"] = n
    return hits, len(cols)


def scan_text(blobs, mk):
    out = {}
    for name, text in blobs.items():
        for k, v in mk.items():
            if any(x in text for x in _forms(v)):
                out.setdefault(name, []).append(k)
    return out


def refused(expected, mk, fn, *a, **kw):
    """the expected refusal code, or what happened instead (markers scrubbed: evidence never holds one)"""
    try:
        fn(*a, **kw)
        return "accepted"
    except Exception as e:                                        # noqa: BLE001 - the refusal is the observation
        m = str(e)
        return expected if expected in m else "other: " + _scrub(m.split("\n")[0], mk)[:160]


def _one_file(H, fx, tag, mutate, mk, expected):
    """a new file (content tagged, so a new hash) in its own batch, read with the first S08 extract changed by mutate"""
    ik = fx["intake"]
    f = copy.deepcopy(ik["files"][0])
    f["content"] += "\n#" + tag
    f["name"] = "t-" + tag
    ik2 = dict(ik, files=[f])
    b = S.open_batch(H, H.s08_ai, ik2, title="Synthetic refusal " + tag)
    H.cmd(H.s08_ai, "intake_register_files", batch_id=b, files=S.registrations(ik2, [f["name"]]))
    e = S.extract(H, fx, f["extracts"][0])
    mutate(e)
    return refused(expected, mk, H.cmd, H.s08_ai, "intake_file_result", batch_id=b, file_hash=S.fhash(f), outcome="read", extracts=[e])


def _oplog_entry(text):
    body = {"Operating events": text, "Current status": "ok", "Open items": "none", "Unfinished work": "none", "Planned items": "none"}
    return "Session synthetic (test)\n" + "\n".join(f"{p}\n{v}" for p, v in body.items())


# ------------------------------------------------------------------------------------------------------------ AT-BR-INT-9
@R.case("AT-BR-INT-9", "markers", "S08_bulk_intake.json")
def int9_markers(server, fx, exp):
    """Every S08 original holds a marker for each BR-0.7 excluded field (SIN, card number, account number, phone, address,
    government id). The bounded extraction succeeds: the batch is approved and posted and the balances and movement count equal
    the oracle. A SIN or card number offered as a fact or free text (extract description or institution, batch title, party
    name) is refused (SIN_CANDIDATE, PAN_CANDIDATE); a field outside the extraction allowlist (account number, phone, address)
    is refused (VALIDATION_FAILED); the operating-log check names each excluded field. Afterwards no marker is in any text,
    json or array column of the database, nor in the answers the Owner and the AI connection get (intake summary, balances,
    ledger accounts, the 19 reports, configuration status)."""
    mk = markers()
    fx2 = with_originals(fx, mk)
    fin = exp["intake"]["final"]
    H, batch, s, act, states = S._complete(server, fx2, "chronological")
    try:
        e, a = {}, {}
        e["bounded_extraction.final"], a["bounded_extraction.final"] = S._js(fin), S._js(act["final"])
        e["bounded_extraction.plans_not_posted"] = 0
        # a plan of the one-decision set reports set_pending when its own chunks are done; the set activates as one
        a["bounded_extraction.plans_not_posted"] = len([x for x in states if x not in ("activated", "set_pending")])
        sin, pan = mk["SIN"], mk["CARD_NUMBER"]

        def desc(v):
            return lambda x: x["lines"][0].__setitem__("description", "Synthetic payee " + v)
        ref = {
            "extract.description.SIN": _one_file(H, fx2, "sin", desc(sin), mk, "SIN_CANDIDATE"),
            "extract.description.CARD_NUMBER": _one_file(H, fx2, "pan", desc(pan), mk, "PAN_CANDIDATE"),
            "extract.institution.SIN": _one_file(H, fx2, "inst", lambda x: x.__setitem__("institution", "Bank " + sin), mk, "SIN_CANDIDATE"),
            "extract.field.account_number": _one_file(H, fx2, "acct", lambda x: x.__setitem__("account_number", mk["ACCOUNT_NUMBER"]), mk,
                                                      "VALIDATION_FAILED"),
            "extract.line_field.phone": _one_file(H, fx2, "phone", lambda x: x["lines"][0].__setitem__("phone", mk["PHONE"]), mk, "VALIDATION_FAILED"),
            "extract.field.address": _one_file(H, fx2, "addr", lambda x: x.__setitem__("address", mk["ADDRESS"]), mk, "VALIDATION_FAILED"),
            "batch.title.SIN": refused("SIN_CANDIDATE", mk, H.cmd, H.s08_ai, "intake_open_batch", title="Intake " + sin,
                                       selection=fx2["intake"]["selection"]),
            "party.name.SIN": refused("SIN_CANDIDATE", mk, H.cmd, H.owner, "create_party", kind="person", display_name="Synthetic " + sin),
            "party.name.CARD_NUMBER": refused("PAN_CANDIDATE", mk, H.cmd, H.owner, "create_party", kind="person", display_name="Synthetic " + pan)}
        want = {"extract.description.SIN": "SIN_CANDIDATE", "extract.description.CARD_NUMBER": "PAN_CANDIDATE",
                "extract.institution.SIN": "SIN_CANDIDATE", "extract.field.account_number": "VALIDATION_FAILED",
                "extract.line_field.phone": "VALIDATION_FAILED", "extract.field.address": "VALIDATION_FAILED",
                "batch.title.SIN": "SIN_CANDIDATE", "party.name.SIN": "SIN_CANDIDATE", "party.name.CARD_NUMBER": "PAN_CANDIDATE"}
        for k in want:
            e["refused." + k], a["refused." + k] = want[k], ref[k]
        for k in ("SIN", "CARD_NUMBER", "ACCOUNT_NUMBER", "PHONE", "ADDRESS"):
            pr = H.q(H.owner, "oplog_entry_check", entry=_oplog_entry(f"Read a synthetic statement {mk[k]}"))["problems"]
            e["oplog." + k], a["oplog." + k] = True, f"EXCLUDED_FIELD:{k}" in pr
        db_hits, n_cols = scan_db(H, mk)
        e["db.columns_with_markers"], a["db.columns_with_markers"] = "{}", S._js(db_hits)
        reps, _, _, _ = S._reports19(H, fx2)
        blobs = {f"owner.report.{c}": S._js(r) for c, r in reps.items()}
        acs = sorted(H.s08_acid.values())
        for who, cred in (("owner", H.owner), ("ai", H.s08_ai)):
            blobs[f"{who}.intake_batch"] = S._js(H.q(cred, "intake_batch", batch_id=batch))
            blobs[f"{who}.balances"] = S._js(H.q(cred, "balances", as_of=fx2["as_of"], account_currency_ids=acs))
            blobs[f"{who}.ledger_accounts"] = S._js(H.q(cred, "ledger_accounts"))
        blobs["owner.config_status"] = S._js(H.q(H.owner, "config_status"))
        e["outputs.with_markers"], a["outputs.with_markers"] = "{}", S._js(scan_text(blobs, mk))
        keys = sorted(e)
        R.compare(e, a, keys)
        return {"expected": e, "actual": a, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db),
                "negative": {"marker_kinds": sorted(mk), "db_columns_scanned": n_cols, "outputs_scanned": sorted(blobs),
                             "not_recognized_in_free_text": "an account number, phone number, street address or government id written "
                             "into a description is not recognized by the database (no checksum, no label); the extraction allowlist "
                             "and the skills keep them out. Residual risk R-14-01 in docs/v2/WP14_Release.md",
                             "pwa_cache": "AT-BR-S14 (WP12) checks the offline cache holds only what the screens show"}}
    finally:
        H.close()


@R.case("AT-BR-INT-9", "original_reads", "S08_bulk_intake.json")
def int9_original_reads(server, fx, exp):
    """Balnexa keeps no original (hash, media type, size, origins and allowlisted facts only: AT-BR-S08 storage). Facts read
    from an original are bound to the reader's consent: a connection consented to account A cannot record a statement of
    account C (NOT_AVAILABLE: it is not told the account exists), a revoked connection can neither record nor read, and no consentable scope reads document content. Each Drive
    read is re-authorized by the host's Drive connector: provider variant drive_reads."""
    H = S.setup(server, fx)
    try:
        mk = {}
        ik = fx["intake"]
        A = H.s08_acid["A"]
        C3.client(H)
        r, v = C3.consent(H, ["finance.read", "finance.draft"], acs=[A])
        narrow = {"kind": "bearer", "secret": C3.token(H, r, v)["access_token"]}
        fC = next(f for f in ik["files"] if f["outcome"] == "read" and all(x["account"] == "C" for x in f["extracts"]))
        ik2 = dict(ik, files=[fC])
        b = S.open_batch(H, narrow, ik2)
        H.cmd(narrow, "intake_register_files", batch_id=b, files=S.registrations(ik2, [fC["name"]]))
        act = {"out_of_scope_record": refused("NOT_AVAILABLE", mk, H.cmd, narrow, "intake_file_result", batch_id=b, file_hash=S.fhash(fC),
                                              outcome="read", extracts=[S.extract(H, fx, x) for x in fC["extracts"]])}
        r2, v2 = C3.consent(H, ["finance.read", "finance.draft"], acs=sorted(H.s08_acid.values()))
        rv = {"kind": "bearer", "secret": C3.token(H, r2, v2)["access_token"]}
        b2 = S.open_batch(H, rv, ik2, title="Synthetic revoked")
        H.cmd(H.owner, "revoke_ai_connection", connection_id=r2["connection_id"])
        act["revoked_record"] = refused("UNAUTHENTICATED", mk, H.cmd, rv, "intake_register_files", batch_id=b2,
                                        files=S.registrations(ik2, [fC["name"]]))
        act["revoked_read"] = refused("UNAUTHENTICATED", mk, H.q, rv, "intake_batch", batch_id=b2)
        src = open(os.path.join(ROOT, "apps", "worker", "src", "oauth.js"), encoding="utf-8").read()
        consentable = re.findall(r"'([a-z_.]+)'", src[src.index("export const CONSENTABLE"):].split("];")[0])
        act["content_scopes_consentable"] = sorted(x for x in consentable if x.startswith(("documents", "files", "originals")))
        want = {"out_of_scope_record": "NOT_AVAILABLE", "revoked_record": "UNAUTHENTICATED", "revoked_read": "UNAUTHENTICATED",
                "content_scopes_consentable": []}
        R.compare(want, act, sorted(want))
        return {"expected": want, "actual": act, "negative": {"consentable_scopes": consentable}, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-INT-9", "drive_reads", "S08_bulk_intake.json")
def int9_drive(server, fx, exp):
    return {"status": "NOT_TESTED", "blocker": "provider case: each original read is re-authorized by the AI host's Google Drive connector",
            "missing_evidence": "a host session whose Drive read outside the granted folder, and after the grant was removed, is refused"}


@R.case("AT-BR-INT-9", "secret_scan")
def int9_secret_scan(server, fx, exp):
    """The repository guards (C6 SIN scan, D-PAN-1 card scan) find run-time markers injected into a text file, a dump-like line
    and a JSON document, and report place and rule without the value; a UUID, a commit hash and a SHA-256 beside them are
    machine tokens, not hits. CI also runs gitleaks over the tree."""
    sys.path.insert(0, os.path.join(ROOT, "tools", "s4"))
    sinscan = importlib.import_module("sin_repo_scan")
    panscan = importlib.import_module("pan_repo_scan")
    mk = markers()
    files = {"notes.md": f"Synthetic note\nThe value {mk['SIN']} must be found.\n",
             "dump.sql": f"insert into t values ('{uuid.uuid4()}', '{hashlib.sha256(b'x').hexdigest()}', 'card {mk['CARD_NUMBER']}');\n",
             "doc.json": json.dumps({"id": str(uuid.uuid4()), "text": "SIN " + mk["SIN"], "card": mk["CARD_NUMBER"]}) + "\n",
             "clean.txt": f"commit {hashlib.sha1(b'y').hexdigest()} uuid {uuid.uuid4()} sha {hashlib.sha256(b'z').hexdigest()}\n"}
    sin_out, pan_out = [], []
    for n, t in files.items():
        sinscan.scan_bytes(n, t.encode(), sin_out)
        panscan.scan_bytes(n, t.encode(), pan_out)
    leaked = [x for x in sin_out + pan_out if any(v in x for v in mk.values())]
    ci = open(os.path.join(ROOT, ".github", "workflows", "ci.yml"), encoding="utf-8").read()
    act = {"sin_hits": sorted({x.split(":")[0] for x in sin_out}), "pan_hits": sorted({x.split(":")[0] for x in pan_out}),
           "values_in_report": len(leaked), "gitleaks_in_ci": "gitleaks" in ci,
           "repo_scans_in_ci": "sin_repo_scan" in ci and "pan_repo_scan" in ci}
    want = {"sin_hits": ["doc.json", "notes.md"], "pan_hits": ["doc.json", "dump.sql"], "values_in_report": 0, "gitleaks_in_ci": True,
            "repo_scans_in_ci": True}
    R.compare(want, act, sorted(want))
    return {"expected": want, "actual": act, "negative": {"clean_file": "clean.txt (commit hash, UUID, SHA-256): no hit"},
            "db": None, "schema_version": None}


class _Vault:
    """a provider stand-in: objects on disk; get_file copies one and returns the provider's SHA-256 of what it stored"""
    def __init__(self, root):
        self.root, self.meta = root, {}
        os.makedirs(root)

    def put(self, name, data, provider_sha=None):
        open(os.path.join(self.root, name.replace("/", "_")), "wb").write(data)
        self.meta[name] = provider_sha or hashlib.sha256(data).hexdigest()

    def get_file(self, name, dest, sha=None):
        shutil.copy(os.path.join(self.root, name.replace("/", "_")), dest)
        return {"sha256": self.meta[name]}


class _NoTarget:
    """a provisioner that fails the case if a refused artifact ever reaches the target server"""
    conninfo, admin = None, None

    def __init__(self):
        self.touched = []

    def _admin(self):
        self.touched.append("admin")
        raise AssertionError("a refused artifact reached the target server")

    def create(self, *a):
        self.touched.append("create")
        raise AssertionError("a target database was created")


@R.case("AT-BR-INT-9", "artifacts")
def int9_artifacts(server, fx, exp):
    """An artifact encrypted (age, X25519) to the Owner key and the drill key of its quarter opens with either after the drill
    key is replaced; the new drill key, another identity and a missing identity file cannot open it (DECRYPT_FAILED); a
    tampered copy fails the provider digest (CORRUPT_ARTIFACT) or, where the provider digest is of the tampered bytes,
    decryption. A restore of any refused artifact stops before the target server is touched. The keyring over quarterly
    rotations (AT-BKP-17-19), the drill of a copy with a tampered Drive object (AT-BKP-COPY-DRILL) and the independent restore
    refusals (AT-BR-S12) are their own cases."""
    sys.path.insert(0, os.path.join(ROOT, "apps", "executor"))
    from bnx_exec import agecli, bkp
    root = tempfile.mkdtemp(prefix="bnx-int9-")
    try:
        def key(n):
            p = os.path.join(root, n + ".key")
            subprocess.run([agecli.AGE_KEYGEN, "-o", p], check=True, capture_output=True)
            return p
        owner, drill_old, drill_new, stranger = key("owner"), key("drill-q1"), key("drill-q2"), key("stranger")
        absent = os.path.join(root, "absent.key")
        stage = os.path.join(root, "stage")
        os.makedirs(stage)
        dump = os.urandom(2048)
        open(os.path.join(stage, "data.dump"), "wb").write(dump)
        json.dump({"run_id": str(uuid.uuid4()), "dump_sha256": hashlib.sha256(dump).hexdigest(), "header_facts": {"migrations": []}},
                  open(os.path.join(stage, "backup_header.json"), "w"))
        tarp, enc = os.path.join(root, "a.tar"), os.path.join(root, "a.age")
        with tarfile.open(tarp, "w") as t:
            for n in ("backup_header.json", "data.dump"):
                t.add(os.path.join(stage, n), arcname=n)
        agecli.encrypt(tarp, enc, [agecli.identity_recipient(owner), agecli.identity_recipient(drill_old)])
        vault = _Vault(os.path.join(root, "vault"))
        data = open(enc, "rb").read()
        bad = bytearray(data)
        bad[len(bad) // 2] ^= 0xFF
        A, T, U = (bkp.BACKUPS_PREFIX + n for n in ("a.age", "t.age", "u.age"))
        vault.put(A, data)
        vault.put(T, bytes(bad), provider_sha=hashlib.sha256(data).hexdigest())    # the provider kept the digest of the upload
        vault.put(U, bytes(bad))                                                  # the provider's digest is of the tampered bytes

        def opened(name, ident):
            try:
                bkp.open_artifact(vault, name, ident, tempfile.mkdtemp(dir=root))
                return "OPENED"
            except bkp.BkpError as e:
                return str(e).split(":")[0]
        prov = _NoTarget()

        def restore(name, ident):
            try:
                bkp.restore_into(vault, name, ident, prov, "bnx_never_" + uuid.uuid4().hex[:6], os.path.join(root, "out"),
                                 tempfile.mkdtemp(dir=root))
                return "RESTORED"
            except bkp.BkpError as e:
                return str(e).split(":")[0]
        act = {"owner_key": opened(A, owner), "retired_drill_key": opened(A, drill_old), "new_drill_key": opened(A, drill_new),
               "other_identity": opened(A, stranger), "missing_identity": opened(A, absent), "tampered_provider_digest": opened(T, owner),
               "tampered_bytes": opened(U, owner), "restore_other_identity": restore(A, stranger),
               "restore_missing_identity": restore(A, absent), "restore_tampered": restore(T, owner), "target_server_touched": prov.touched}
        want = {"owner_key": "OPENED", "retired_drill_key": "OPENED", "new_drill_key": "DECRYPT_FAILED", "other_identity": "DECRYPT_FAILED",
                "missing_identity": "DECRYPT_FAILED", "tampered_provider_digest": "CORRUPT_ARTIFACT", "tampered_bytes": "DECRYPT_FAILED",
                "restore_other_identity": "DECRYPT_FAILED", "restore_missing_identity": "DECRYPT_FAILED", "restore_tampered": "CORRUPT_ARTIFACT",
                "target_server_touched": []}
        R.compare(want, act, sorted(want))
        return {"expected": want, "actual": act, "db": None, "schema_version": None,
                "negative": {"related_cases": ["AT-BKP-17-19 (run_s4_core13)", "AT-BKP-COPY-DRILL (run_s4_core29)", "AT-BR-S12 (WP11)"]}}
    finally:
        shutil.rmtree(root, ignore_errors=True)


# ------------------------------------------------------------------------------------------------------------ AT-BR-REG
def run_core(server, mod, names):
    """core-suite tests by function name, each in its own database -> {test id: summary}; the first failure is a Mismatch"""
    m = importlib.import_module(mod)
    ev = tempfile.mkdtemp(prefix="bnx-reg-")
    out = {}
    try:
        byname = {fn.__name__: (tid, fn) for tid, _, fn in m.TESTS}
        for n in names:
            tid, fn = byname[n]
            try:
                out[tid] = fn(server, ev)
            except Exception as e:                                # noqa: BLE001
                raise R.Mismatch(f"{tid} ({mod}.{n}) failed: {str(e)[:800]}") from None
        return out
    finally:
        shutil.rmtree(ev, ignore_errors=True)


@R.case("AT-BR-REG", "a02_registry")
def reg_a02(server, fx, exp):
    """A02 AT-REG-01..09 on the preserved seed, alias and discovery data, through the core-suite tests: 5 + 12 Chinese banks,
    unique codes, PSBC reserved and never joint-stock, HSBC_HK and HSBC_CN apart, payment providers (01-03, 09); an unknown
    bank is one PENDING candidate reused by later spellings, an ambiguous name holds no account (04-06); brand issuer history
    (07, 08); with the eligibility negatives (15), the upgrade of free-text institutions (17) and reassignment with history (18).
    AT-REG-11 (mail moves) is retired by Q14; AT-REG-10 and 12 are the variants lang and aliases."""
    res = run_core(server, "run_s4_core2", ["t_seed", "t_candidates", "t_brands", "t_account_eligibility", "t_registry_upgrade", "t_reassign"])
    want = sorted(["AT-REG-01-03,09", "AT-REG-04-06", "AT-REG-07,08", "AT-REG-15", "AT-REG-17", "AT-REG-18"])
    R.compare({"passed": want}, {"passed": sorted(res)}, ["passed"])
    return {"expected": {"passed": want}, "actual": {"passed": sorted(res), "summaries": res}, "negative": {"retired": "AT-REG-11 (Q14)"},
            "db": None, "schema_version": None}


_KEEP = re.compile(r"^(?:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|\d{4}-\d{2}-\d{2}\S*|[A-Z][A-Z0-9_:-]{1,60}"
                   r"|-?\d+(?:\.\d+)?|[a-z][a-z0-9_]{0,60})$")


def _sans_language(o):
    """a report with every language-dependent text set aside: the echoed lang, and strings that are not ids, dates, codes or
    numbers become <text>; lists are sorted (a list ordered by a translated label may come in another order)"""
    if isinstance(o, dict):
        return {k: _sans_language(v) for k, v in o.items() if k not in S._VOLATILE + ("lang",)}
    if isinstance(o, list):
        return sorted((_sans_language(v) for v in o), key=lambda v: json.dumps(v, sort_keys=True, ensure_ascii=False))
    if isinstance(o, str) and not _KEEP.match(o):
        return "<text>"
    return o


@R.case("AT-BR-REG", "lang", "S08_bulk_intake.json")
def reg_lang(server, fx, exp):
    """AT-REG-10: the language (en or zh-Hans) changes texts only. Over the ledger of the S08 batch the 19 reports in both
    languages give the same digest once texts are set aside, every report title is translated, and nothing in the database
    changes when the language is switched (ledger fingerprint before and after)."""
    H, batch, s, act, states = S._complete(server, fx, "chronological")
    try:
        party = H.cmd(H.owner, "create_party", kind="person", display_name="Synthetic Taxpayer REG")["party_id"]
        q = {"as_of": fx["as_of"], "date_from": "2023-01-01", "date_to": fx["as_of"]}
        with C1.migrator(H.server, H.br_db) as cx:
            fp0 = cx.execute("select bnx.ledger_fingerprint()").fetchone()[0]
        e, a, titles = {}, {}, {}
        for code in S.REPORTS19:
            prm = dict(q, **({"tax_year": int(fx["as_of"][:4]), "taxpayer_party_id": party} if code in ("RP-16", "RP-17") else {}))
            en = H.q(H.owner, "report", report_code=code, lang="en", **prm)
            zh = H.q(H.owner, "report", report_code=code, lang="zh-Hans", **prm)
            e[code], a[code] = (hashlib.sha256(S._js(_sans_language(r)).encode()).hexdigest() for r in (en, zh))
            titles[code] = en.get("title") != zh.get("title")
        e["titles_translated"], a["titles_translated"] = sorted(S.REPORTS19), sorted(c for c, t in titles.items() if t)
        with C1.migrator(H.server, H.br_db) as cx:
            fp1 = cx.execute("select bnx.ledger_fingerprint()").fetchone()[0]
        e["ledger_fingerprint_unchanged"], a["ledger_fingerprint_unchanged"] = True, fp0 == fp1
        R.compare(e, a, sorted(e))
        return {"expected": e, "actual": a, "negative": {"texts_set_aside": "strings other than ids, dates, codes and numbers"},
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-REG", "aliases", "S08_bulk_intake.json")
def reg_aliases(server, fx, exp):
    """AT-REG-12: aliases, rebranding and several source documents never duplicate accounts or ledger entries. In the S08
    world: the same bytes from Drive and from mail are one file with two origins; registering the whole batch again in a new
    batch offers no file already read (files never read are offered again, never skipped) and adds no account, statement or
    journal; a bank written two ways is one candidate. Through the core
    suite: a wallet row and the card row of one purchase are one journal (AT-MR-02: the supporting row cannot be posted as
    well), and a payment method is an attribute of the card journal (AT-IMP-PAY-01). Brand history and reassignment: variant
    a02_registry."""
    H, batch, s, act, states = S._complete(server, fx, "chronological")
    try:
        def counts():
            with H.definer() as cx:
                return {t: cx.execute(f"select count(*) from bnx.{t}").fetchone()[0]
                        for t in ("account", "account_currency", "journal_entry", "statement")}
        ik = fx["intake"]
        multi = [f for f in ik["files"] if f.get("also")]
        origins = {x["file_hash"]: len(x["origins"]) for x in s["files"]}
        read1 = {x["file_hash"] for x in s["files"] if x["state"] == "read"}
        before = counts()
        b2 = S.open_batch(H, H.s08_ai, ik, title="Synthetic re-registration")
        reg2 = H.cmd(H.s08_ai, "intake_register_files", batch_id=b2, files=S.registrations(ik, ik["chronological"]))
        s2 = H.q(H.owner, "intake_batch", batch_id=b2)
        after = counts()
        c1 = H.cmd(H.owner, "propose_institution_candidate", name_en="Maple Ridge Synthetic Credit Union Ltd.", jurisdiction="CA")
        c2 = H.cmd(H.s08_ai, "propose_institution_candidate", name_en="MAPLE RIDGE SYNTHETIC CREDIT UNION", jurisdiction="CA")
        res = run_core(server, "run_s4_core11", ["t_transfer", "t_map"])
        act2 = {"files_with_all_origins": sum(1 for f in multi if origins.get(S.fhash(f)) == 1 + len(f["also"])),
                "second_batch_read_files_offered_again": len([x for x in s2["files"] if x["state"] in ("pending", "failed")
                                                              and x["file_hash"] in read1]),
                "second_batch_unread_files_offered_again": len([x for x in s2["files"] if x["state"] == "pending" and x["file_hash"] not in read1]),
                "second_batch_statements": len(s2["statements"]), "counts_unchanged": before == after,
                "candidate_reused": c1["candidate_id"] == c2["candidate_id"], "core": sorted(res)}
        want = {"files_with_all_origins": len(multi), "second_batch_read_files_offered_again": 0,
                "second_batch_unread_files_offered_again": len([f for f in ik["files"] if f["outcome"] != "read"]), "second_batch_statements": 0, "counts_unchanged": True,
                "candidate_reused": True, "core": ["AT-IMP-PAY-01", "AT-MR-02"]}
        R.compare(want, act2, sorted(want))
        return {"expected": want, "actual": dict(act2, before=before, after=after, registration=reg2, summaries=res), "negative": {},
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-REG", "new_bank_in_batch", "S08_bulk_intake.json")
def reg_new_bank(server, fx, exp):
    """BR-IN-9: a new bank appears in a batch and is confirmed with it. The host reads a statement of a bank the registry does
    not know: it proposes the institution (PENDING_VERIFICATION) and cannot propose an account on it before the Owner verifies
    it; after the Owner's verification in the review the host proposes the account from the statement and the Owner approves
    it (opening from the statement); the statement is then read into the same batch, planned and approved with it. One
    institution, one account, the statement's closing balance."""
    H = S.setup(server, fx)
    try:
        name = "Northern Synthetic Savings Bank"
        ik = fx["intake"]
        f = {"name": "new-bank-2025-02", "media_type": "application/pdf", "channel": "drive", "origin": "drive:new-bank-1",
             "content": "Synthetic statement " + name + " 2025-02\n", "outcome": "read"}
        ik2 = dict(ik, files=[f])
        b = S.open_batch(H, H.s08_ai, ik2, title="Synthetic new bank")
        H.cmd(H.s08_ai, "intake_register_files", batch_id=b, files=S.registrations(ik2, [f["name"]]))
        cand = H.cmd(H.s08_ai, "propose_institution_candidate", name_en=name, jurisdiction="CA")
        prop = dict(kind="bank_deposit", account_last4="4321", currency="CAD", period_from="2025-02-01", opening_balance="100.00",
                    sign_convention="asset_positive")
        early = refused("INSTITUTION_NOT_ELIGIBLE", {}, H.cmd, H.s08_ai, "propose_account_from_statement", institution_id=cand["candidate_id"], **prop)
        ver = H.cmd(H.owner, "verify_institution", candidate_id=cand["candidate_id"], evidence_ref="synthetic batch review", kind="bank")
        inst_id = ver.get("institution_id") or cand["candidate_id"]
        p = H.cmd(H.s08_ai, "propose_account_from_statement", institution_id=inst_id, **prop)
        acct = H.cmd(H.owner, "resolve_account_proposal", proposal_id=p["proposal_id"], action="approve")
        acid = acct["account_currencies"][0]["account_currency_id"]
        groceries = S.counter(H, fx, "A", "cat:expense:Groceries")
        x = {"account_currency_id": acid, "sign_convention": "asset_positive", "period_from": "2025-02-01", "period_to": "2025-02-28",
             "amount_source": "text_layer", "institution": name, "opening_balance": "100.00", "closing_balance": "90.00",
             "lines": [{"date": "2025-02-10", "amount": "-10.00", "description": "Synthetic grocer", "counter_ledger_account_id": groceries}]}
        H.cmd(H.s08_ai, "intake_file_result", batch_id=b, file_hash=S.fhash(f), outcome="read", extracts=[x])
        H.cmd(H.s08_ai, "intake_plan", batch_id=b)
        _, st, clean, ocr = S.approve_and_post(H, b)
        bal = H.q(H.owner, "balances", as_of="2025-02-28", account_currency_ids=[acid])["balances"][0]["amount"]
        with H.definer() as cx:
            n_inst = cx.execute("select count(*) from bnx.institution where name_en = %s", (name,)).fetchone()[0]
            n_acc = cx.execute("select count(*) from bnx.account where institution_id = %s", (inst_id,)).fetchone()[0]
        act = {"candidate": cand["result"], "account_before_verification": early, "institutions": n_inst, "accounts": n_acc,
               "plans_approved_in_batch": len(clean), "plans_not_posted": len([y for y in st if y != "activated"]),
               "closing": S.dec(bal)}
        want = {"candidate": "PENDING_VERIFICATION", "account_before_verification": "INSTITUTION_NOT_ELIGIBLE", "institutions": 1,
                "accounts": 1, "plans_approved_in_batch": 1, "plans_not_posted": 0, "closing": "90.00"}
        R.compare(want, act, sorted(want))
        return {"expected": want, "actual": act, "negative": {}, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-REG", "wallets")
def reg_wallets(server, fx, exp):
    """A02 AT-PAY-01/02, BR-ACC-1. WeChat Pay and Alipay (CNY) and PayPal are wallet accounts that hold a balance; Apple Pay (a
    payment method) and UnionPay (a card network) are never accounts (PAYMENT_METHOD_NOT_ACCOUNT, also when an account is
    moved onto one). A purchase on the card, paid through PayPal funded by the card and through Apple Pay, is one card journal:
    the PayPal history row is a confirmed supporting row with no journal of its own, the PayPal balance stays 0.00, the
    payment method is an attribute, and the expense is counted once in RP-05."""
    import run_s4_core2 as C2
    import run_s4_core10 as C10
    import run_s4_core11 as C11
    act = {}
    H = C2.active_household(server, "bnx_brreg_pay_" + uuid.uuid4().hex[:6], C1.MODULES | {"International": "YES"})
    try:
        def acct(**kw):
            return refused("PAYMENT_METHOD_NOT_ACCOUNT", {}, H.cmd, H.owner, "create_account", **kw)
        act.update({"wechat_cny": acct(kind="e_wallet", institution_code="WECHAT_PAY", label="WeChat", currencies=["CNY"]),
                    "alipay_cny": acct(kind="e_wallet", institution_code="ALIPAY", label="Alipay", currencies=["CNY"]),
                    "paypal": acct(kind="e_wallet", institution_code="PAYPAL", label="PayPal", currencies=["CAD"]),
                    "apple_pay": acct(kind="e_wallet", institution_code="APPLE_PAY", label="Apple Pay", currencies=["CAD"]),
                    "unionpay": acct(kind="e_wallet", institution_code="UNIONPAY", label="UnionPay", currencies=["CNY"])})
        card = H.cmd(H.owner, "create_account", kind="credit_card", institution_code="CTB", label="Synthetic card", currencies=["CAD"])
        apple = C2.one(H, "select id::text from bnx.institution where code = 'APPLE_PAY'")[0]
        act["move_card_to_apple_pay"] = refused("PAYMENT_METHOD_NOT_ACCOUNT", {}, H.cmd, H.owner, "reassign_account_institution",
                                                account_id=card["account_id"], institution_id=apple, authorization_ref="synthetic")
    finally:
        H.close()
    # AT-PAY-02 in a full household (categories, card): one purchase, three records of it
    G = C11.household(server, "bnx_brreg_pay2_" + uuid.uuid4().hex[:6])
    try:
        pp = G.cmd(G.owner, "create_account", kind="e_wallet", institution_code="PAYPAL", label="PayPal", currencies=["CAD"])["account_currencies"][0]
        G.cmd(G.owner, "set_opening", account_currency_id=pp["account_currency_id"], anchor_date="2026-01-01", amount="0.00")
        j = C11.post(G, "2026-05-01", "-42.00", G.card, desc="PAYPAL APPLE PAY SYNTHETIC GROCER", et="card_spend")
        w = C10.row(G, G.card, "2026-05-01", "-42.00", desc="PAYPAL SYNTHETIC GROCER", link=j)
        k = C10.row(G, pp, "2026-05-01", "-42.00", desc="SYNTHETIC GROCER FUNDED BY CARD")
        m = G.cmd(G.owner, "cross_source_match", primary_source_txn_id=w, supporting_source_txn_id=k, kind="CARD_FUNDED_WALLET", state="PROPOSED")
        act["match"] = G.cmd(G.owner, "cross_source_match", match_id=m["match_id"], state="CONFIRMED")["state"]
        act["attribute_seq"] = G.cmd(G.owner, "set_payment_attribute", journal_id=j, payment_method="APPLE_PAY", payment_network="UNIONPAY")["seq"]
        act["paypal_balance"] = S.dec(G.q(G.owner, "balances", as_of="2026-05-31", account_currency_ids=[pp["account_currency_id"]])["balances"][0]["amount"])
        r5 = G.q(G.owner, "report", report_code="RP-05", date_from="2026-05-01", date_to="2026-05-31")
        cad = [x for x in r5["rows"] if x.get("currency") == "CAD"]
        act["rp05_expense_cad"] = [x["expense"] for x in cad]
        act["rp05_expense_journals"] = sum(len(x["drills"]["expense"]["journals"]) for x in cad)
        with G.definer() as cx:
            act["journals_for_purchase"] = cx.execute("select count(*) from bnx.journal_entry where transaction_date = '2026-05-01' "
                                                      "and economic_type <> 'opening_balance'").fetchone()[0]
            act["accounts_on_payment_methods"] = cx.execute("select count(*) from bnx.account a join bnx.institution i on i.id = a.institution_id "
                                                            "where i.kind in ('payment_method', 'payment_network')").fetchone()[0]
    finally:
        G.close()
    want = {"wechat_cny": "accepted", "alipay_cny": "accepted", "paypal": "accepted", "apple_pay": "PAYMENT_METHOD_NOT_ACCOUNT",
            "unionpay": "PAYMENT_METHOD_NOT_ACCOUNT", "move_card_to_apple_pay": "PAYMENT_METHOD_NOT_ACCOUNT", "match": "CONFIRMED",
            "attribute_seq": 1, "paypal_balance": "0.00", "journals_for_purchase": 1, "accounts_on_payment_methods": 0,
            "rp05_expense_cad": ["42.00"], "rp05_expense_journals": 1}
    R.compare(want, act, sorted(want))
    return {"expected": want, "actual": act, "negative": {}, "db": None, "schema_version": None}


# ------------------------------------------------------------------------------------------------------------ AT-BR-LIFE
def _tool(server, db, *argv):
    """deploy/upgrade_release.py with its own command line, in-process -> (exit code, result or refusal code)"""
    import contextlib
    import io
    sys.path.insert(0, os.path.join(ROOT, "deploy"))
    import upgrade_release
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = upgrade_release.main(["--dsn", h.dsn(server, "bnx_migrator", db), "--json", *argv])
    e = err.getvalue().strip()
    if e.startswith("REFUSED "):
        return rc, e[len("REFUSED "):].split(":")[0]
    try:
        return rc, json.loads(out.getvalue().strip().splitlines()[-1])
    except (ValueError, IndexError):
        return rc, (e or out.getvalue())[:300]


def _seed_verified_backup(H):
    """A VERIFIED backup and a PASS restore drill of it, as the backup job of the production release records them, seeded on
    a 9060 schema (the V1 job is not part of this tree; AT-BR-S12 and the core backup suites produce real ones). Replica
    mode skips the foreign keys to the staging rows and key registry the job would also have written. The backup is of the
    day before, on the household's local date of its start: one VERIFIED backup is kept per local date, so the backup of the
    upgraded data recorded later in the case (now) must fall on another date. The first version stamped it today, on the
    UTC date, and passed only while the UTC date was already the next local day (19:00-24:00 in Toronto)."""
    import psycopg
    with psycopg.connect(h.dsn(H.server, "postgres", H.db)) as cx:
        cx.execute("set session_replication_role = replica")
        lv = cx.execute("select version from bnx.ledger_state").fetchone()[0]
        facts = cx.execute("select bnx.bkp_header_facts()").fetchone()[0]     # the facts of the data the backup holds
        run = str(uuid.uuid4())
        vals = {"backup_run": {"run_id": run, "staging_id": str(uuid.uuid4()), "local_date": "today", "tier": "DAILY", "policy": "P-A",
                               "destination": "OFF_PROVIDER", "outcome": "VERIFIED", "object_name": "bnx-vault-backups/seed.age",
                               "object_generation": "1", "dump_sha256": "a" * 64, "plaintext_sha256": "b" * 64, "header_file_sha256": "c" * 64,
                               "header_facts": None, "owner_key_id": "owner-seed", "drill_key_id": "drill-seed", "anchor_check": "MATCH",
                               "ledger_version": lv},
                "restore_drill": {"drill_id": str(uuid.uuid4()), "staging_id": str(uuid.uuid4()), "backup_run_id": run, "kind": "DRILL",
                                  "target": "ISOLATED_DRILL", "decrypt_key_id": "drill-seed", "duration_seconds": 60, "reported_outcome": "PASS",
                                  "outcome": "PASS", "reasons": "{}", "header_mismatches": "[]", "cleanup_verified": True}}
        times = {"backup_run": ("now() - interval '1 day 20 minutes'", "now() - interval '1 day 19 minutes'", "now() + interval '29 days'"),
                 "restore_drill": ("now() - interval '1 day 18 minutes'", "now() - interval '1 day 17 minutes'", None)}
        local = ("((now() - interval '1 day 20 minutes') at time zone coalesce((select household_timezone from bnx.financial_policy "
                 "order by version desc limit 1), 'America/Toronto'))::date")
        for t, row in vals.items():
            cols = {r[0] for r in cx.execute("select column_name from information_schema.columns where table_schema = 'bnx' and table_name = %s", (t,))}
            row = {k: v for k, v in row.items() if k in cols}
            st, en, ret = times[t]
            names = list(row) + ["started_at", "ended_at"] + (["retain_until"] if ret and "retain_until" in cols else [])
            exprs = ["%s" if k != "local_date" else local for k in row] + [st, en] + ([ret] if ret and "retain_until" in cols else [])
            params = [json.dumps(facts) if k == "header_facts" else v for k, v in row.items() if k != "local_date"]
            cx.execute(f"insert into bnx.{t}({', '.join(names)}) values ({', '.join(exprs)})", params)
        cx.commit()
    return run


def _tool_copy(root, server, db, *argv):
    """the tool of another tree (a copy whose source was changed), as a process -> (exit code, refusal code or result)"""
    p = subprocess.run([sys.executable, os.path.join(root, "deploy", "upgrade_release.py"), "--dsn", h.dsn(server, "bnx_migrator", db),
                        "--json", *argv], capture_output=True, text=True)
    e = p.stderr.strip()
    return p.returncode, e[len("REFUSED "):].split(":")[0] if e.startswith("REFUSED ") else (p.stdout or e)[-300:]


def _r(x, *keys):
    rc, r = x
    return [rc] + [r.get(k) if isinstance(r, dict) else r for k in keys]


@R.case("AT-BR-LIFE", "upgrade_tool", "LIFE_lifecycle.json")
def life_upgrade_tool(server, fx, exp):
    """BR-OPS-2, BR-OPS-3, BR-OPS-4; PR86-F01..F05: the production upgrade with deploy/upgrade_release.py.

    The release: a manifest without a valid signature of the Owner's key, a migration file or an executable source file that
    differs from the manifest, and a tree that is not the release commit are refused before the database is touched.
    The first upgrade (a household on exactly the production release, schema 9060, which has no in-app authorizations): refused
    without the Owner's signed authorization, with one that is forged, signed by another key, expired or made for another
    commit, instance or backup, with business data changed after the backup while the ledger version stayed the same, while
    another session holds an uncommitted write on a business table (the tool cannot freeze the business tables), and when it
    fails after the migrations, after the record or just before the commit (injected): every time the schema stays at 9060 with
    no upgrade record and no authorization. With them it upgrades to the release in one transaction, records the run
    (RELEASE_CANDIDATE) and the PRODUCTION_DEPLOY it used once, and leaves the ledger (fingerprint, version), the business
    tables and the audit chain intact; a second run applies and changes nothing (UP_TO_DATE), and a second --first-upgrade is
    refused. A database migrated to 9089 without the tool is refused (FIRST_UPGRADE_UNRECORDED), never UP_TO_DATE.
    The next release (a synthetic 9090): needs a verified backup of the current data and an AVAILABLE in-app PRODUCTION_DEPLOY
    recorded for this release on this instance: none, one for another release, a withdrawn, an expired one, and one recorded on
    another instance are refused before any migration; a build whose migration fails is recorded FAILED with nothing of it
    applied and its authorization used, so a retry needs a new one; a run that stopped after it began is resumed with the
    authorization it took, and no second one is used."""
    import br_cases_wp13 as W13
    import run_s4_core13 as C13
    import datetime as dt
    import psycopg
    d, changed = W13.production_dir(fx)
    nxt = tempfile.mkdtemp(prefix="bnx-next-")
    H, fresh_db = None, None
    try:
        if changed:
            raise R.Mismatch(f"production migrations edited or missing: {changed}")
        H = W13.household_at(server, fx, mdir=d)
        db = H.db
        rel = json.load(open(os.path.join(ROOT, "release", "manifest.json")))["worker"]["version"]
        commit = subprocess.run(["git", "-C", ROOT, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
        backup = _seed_verified_backup(H)
        with H.definer() as cx:
            today = cx.execute("select (now() at time zone coalesce((select household_timezone from bnx.financial_policy "
                               "order by version desc limit 1), 'America/Toronto'))::date").fetchone()[0]
        # the Owner's release-signing key, the signed manifest and signed PRODUCTION_DEPLOY, synthetic (kept outside the repository)
        sys.path.insert(0, os.path.join(ROOT, "tools", "s4"))
        import release_sign as RS
        pub = os.path.join(nxt, "release-signing.pub")
        RS.keygen(os.path.join(nxt, "owner.key"), pub)
        RS.keygen(os.path.join(nxt, "other.key"), os.path.join(nxt, "other.pub"))
        man = os.path.join(nxt, "manifest.json")
        shutil.copy(os.path.join(ROOT, "release", "manifest.json"), man)
        RS.sign(os.path.join(nxt, "owner.key"), man)
        os.makedirs(os.path.join(nxt, "unsigned"))
        unsigned = os.path.join(nxt, "unsigned", "manifest.json")
        shutil.copy(man, unsigned)
        os.makedirs(os.path.join(nxt, "otherkey"))
        other_signed = os.path.join(nxt, "otherkey", "manifest.json")
        shutil.copy(man, other_signed)
        RS.sign(os.path.join(nxt, "other.key"), other_signed)
        with H.definer() as cx:
            uid = cx.execute("select instance_uid::text from bnx.instance_identity").fetchone()[0]

        def authz(tag, key="owner.key", **kw):
            # dated on the household's local date, which the tool checks: the signer's clock here is UTC, so the default
            # (the machine's date) is the next day from 19:00 to 24:00 in Toronto and the statement would not be valid yet
            arg = dict(release=rel, commit=commit, instance_uid=uid, backup_run_id=backup, manifest=man, today=today)
            arg.update(kw)
            out = os.path.join(nxt, f"auth-{tag}.json")
            RS.authorize(os.path.join(nxt, key), arg.pop("release"), arg.pop("commit"), arg.pop("instance_uid"), out, **arg)
            return out
        forged = os.path.join(nxt, "auth-forged.json")
        doc = json.load(open(authz("to-forge")))
        doc["statement"]["instance_uid"] = str(uuid.uuid4())
        json.dump(doc, open(forged, "w"))
        good = ["--release", rel, "--commit", commit, "--first-upgrade", "--authorization", authz("good"), "--public", pub,
                "--manifest", man]

        def with_(**kw):
            g = list(good)
            for k, v in kw.items():
                g[g.index("--" + k.replace("_", "-")) + 1] = v
            return g
        # a migration directory with one migration edited, and a copy of the tree whose upgrade tool was edited
        mod_dir = os.path.join(nxt, "migrations-edited")
        shutil.copytree(os.path.join(ROOT, "db", "migrations"), mod_dir)
        f89 = [f for f in os.listdir(mod_dir) if f.startswith("9089_")][0]
        open(os.path.join(mod_dir, f89), "a").write("-- edited after the release was signed\n")
        tree = os.path.join(nxt, "tree")
        ign = shutil.ignore_patterns("node_modules", "__pycache__", ".git")
        for sub in ("apps", "deploy", "db", "release", "tools"):
            shutil.copytree(os.path.join(ROOT, sub), os.path.join(tree, sub), ignore=ign)
        open(os.path.join(tree, "deploy", "upgrade_release.py"), "a").write("# edited after the release was signed\n")
        act = {"no_authorization": _tool(server, db, "--release", rel, "--commit", commit, "--public", pub, "--manifest", man)[1],
               "manifest_unsigned": _tool(server, db, *with_(manifest=unsigned))[1],
               "manifest_other_key": _tool(server, db, *with_(manifest=other_signed))[1],
               "migration_edited": _tool(server, db, *(good + ["--dir", mod_dir]))[1],
               "source_edited": _tool_copy(tree, server, db, *good)[1],
               "commit_other": _tool(server, db, *with_(commit="1" * 40, authorization=authz("commit-run", commit="1" * 40)))[1],
               "authorization_forged": _tool(server, db, *with_(authorization=forged))[1],
               "authorization_other_key": _tool(server, db, *with_(authorization=authz("other-key", key="other.key")))[1],
               "authorization_expired": _tool(server, db, *with_(authorization=authz("expired", valid_days=5, today=today - dt.timedelta(days=10))))[1],
               "authorization_other_commit": _tool(server, db, *with_(authorization=authz("commit", commit="1" * 40)))[1],
               "authorization_other_instance": _tool(server, db, *with_(authorization=authz("instance", instance_uid=str(uuid.uuid4()))))[1],
               "authorization_other_backup": _tool(server, db, *with_(authorization=authz("backup", backup_run_id=str(uuid.uuid4()))))[1],
               "other_release": _tool(server, db, *with_(release="V2.0-R99"))[1]}
        # business data changed after the backup with the ledger version unchanged (a row edited directly), then put back
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
            cx.execute("set session_replication_role = replica")
            row = cx.execute("select id, label from bnx.account order by id limit 1").fetchone()
            cx.execute("update bnx.account set label = label || ' (edited)' where id = %s", (row[0],))
            cx.commit()
            act["business_changed"] = _tool(server, db, *good)[1]
            # the backup's restore drill did not pass: the backup is not verified for the upgrade
            cx.execute("update bnx.restore_drill set outcome = 'FAIL' where backup_run_id = %s", (backup,))
            cx.commit()
            act["backup_unverified"] = _tool(server, db, *good)[1]
            cx.execute("update bnx.restore_drill set outcome = 'PASS' where backup_run_id = %s", (backup,))
            cx.execute("update bnx.account set label = %s where id = %s", (row[1], row[0]))
            cx.commit()
            # another session writes a business table and has not committed: the tool cannot freeze it
            cx.execute("update bnx.account set label = label where id = %s", (row[0],))
            act["concurrent_writer"] = _tool(server, db, *(good + ["--lock-timeout", "2s"]))[1]
            cx.rollback()
        for step in ("after_migrations", "after_record", "before_commit"):       # interrupted first upgrades roll back whole
            act["interrupted." + step] = _r(_tool(server, db, *(good + ["--inject-failure", step])), "result", "step", "rolled_back", "schema_head")
        before = W13.ledger_state(H)
        with H.definer() as cx:
            act["state_after_refusals"] = cx.execute("select max(version), to_regclass('bnx.release_upgrade') is null, "
                                                     "to_regclass('bnx.owner_authorization') is null from bnx.schema_migrations").fetchone()
        rc, r = _tool(server, db, *good)
        after = W13.ledger_state(H)
        act["first_upgrade"] = _r((rc, r), "result", "from", "to", "auth_source", "atomic")
        act["ledger_unchanged"] = (before["fingerprint"], before["ledger_version"]) == (after["fingerprint"], after["ledger_version"])
        act["chain"] = W13.verify(server, db)["verdict"]
        with H.definer() as cx:
            facts1 = cx.execute("select bnx.bkp_header_facts()").fetchone()[0]
        act["rerun"] = _tool(server, db, "--release", rel, "--commit", commit, "--public", pub, "--manifest", man)[1].get("result")
        with H.definer() as cx:
            act["rerun_changed_nothing"] = cx.execute("select bnx.bkp_header_facts()").fetchone()[0] == facts1
        act["first_again"] = _tool(server, db, *good)[1]
        # a database migrated to the release without the tool
        fresh_db = h.fresh(server)
        act["unrecorded"] = _tool(server, fresh_db, "--release", rel, "--commit", commit, "--public", pub, "--manifest", man)[1]

        # the next release: a synthetic 9090 and its signed manifest (and a broken build of it, which fails in the migration runner)
        def next_release(body, tag):
            d2 = os.path.join(nxt, tag)
            os.makedirs(d2)
            for f in os.listdir(os.path.join(ROOT, "db", "migrations")):
                if f.endswith(".sql"):
                    shutil.copy(os.path.join(ROOT, "db", "migrations", f), d2)
            nf = "9090_synthetic_next_release.sql"
            open(os.path.join(d2, nf), "w").write("-- synthetic next release (AT-BR-LIFE upgrade_tool only)\nset role bnx_definer;\n" + body + "reset role;\n")
            m2 = json.load(open(os.path.join(ROOT, "release", "manifest.json")))
            m2["worker"]["version"] = "V2.0-R02"
            m2["worker"]["supports_schema"]["extension"] = ["9089", "9090"]
            m2["migrations"].append({"file": nf, "min_worker_release": "V2.0-R02", "version": "9090",
                                     "sha256": hashlib.sha256(open(os.path.join(d2, nf), "rb").read()).hexdigest()})
            mp = os.path.join(d2, "manifest.json")
            json.dump(m2, open(mp, "w"))
            RS.sign(os.path.join(nxt, "owner.key"), mp)
            return ["--release", "V2.0-R02", "--commit", commit, "--dir", d2, "--manifest", mp, "--public", pub]
        bad = next_release("comment on table bnx.release_upgrade is 'production upgrade record (BR-OPS-3)';\nselect 1 / 0;\n", "broken")
        nx = next_release("comment on table bnx.release_upgrade is 'production upgrade record (BR-OPS-3)';\n", "good")
        act["next.stale_backup"] = _tool(server, db, *nx)[1]
        C13.keys(H)
        p = C13.backup_payload(H, dt.datetime.now(dt.timezone.utc))    # the keys are active from now
        bst, bres, _ = C13.promote(H, "BACKUP", "backup_recorded", p)
        act["next.backup"] = bres.get("outcome") if isinstance(bres, dict) else bres
        if act["next.backup"] != "VERIFIED":
            raise R.Mismatch(f"backup of the upgraded data not recorded: {bst} {bres}")
        dres = C13.drill(H, p["run_id"])[1]
        act["next.drill"] = dres.get("outcome") if isinstance(dres, dict) else dres
        act["next.no_authorization"] = _tool(server, db, *nx)[1]

        def record(release, ref, **kw):
            body = dict(action="PRODUCTION_DEPLOY", authorized_on=str(today), reference=ref, note="Synthetic: next release")
            if release is not None:
                body["release"] = release
            body.update(kw)
            return H.cmd(H.owner, "record_owner_authorization", **body)

        def withdraw(aid):
            H.cmd(H.owner, "withdraw_owner_authorization", auth_id=aid, reason="Synthetic: withdrawn in the test")
        act["next.release_required"] = W12B_refused(record, None, "Synthetic release approval")[1]
        act["next.release_on_other_action"] = W12B_refused(H.cmd, H.owner, "record_owner_authorization", action="RESET",
                                                           authorized_on=str(today), reference="Synthetic reset", release="V2.0-R02")[1]
        a0 = record("V2.0-R03", "Synthetic approval of another release")
        act["next.other_release"] = _tool(server, db, *nx)[1]
        withdraw(a0["auth_id"])
        a1 = record("V2.0-R02", "Synthetic release approval, withdrawn")
        act["next.scope"] = (a1["release"], a1["instance_uid"] == uid)
        withdraw(a1["auth_id"])
        act["next.withdrawn"] = _tool(server, db, *nx)[1]
        a2 = record("V2.0-R02", "Synthetic release approval, expired")
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:       # 31 days old: EXPIRED (a record cannot be back-dated so far)
            cx.execute("set session_replication_role = replica")
            cx.execute("update bnx.owner_authorization set authorized_on = authorized_on - 31 where auth_id = %s", (a2["auth_id"],))
            cx.commit()
        act["next.expired"] = _tool(server, db, *nx)[1]
        a3 = record("V2.0-R02", "Synthetic release approval")
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:       # the same database serving as another instance
            cx.execute("set session_replication_role = replica")
            cx.execute("update bnx.instance_identity set instance_uid = %s", (str(uuid.uuid4()),))
            cx.commit()
            act["next.other_instance"] = _tool(server, db, *nx)[1]
            cx.execute("update bnx.instance_identity set instance_uid = %s", (uid,))
            cx.commit()
        rcb, rb = _tool(server, db, *bad)
        with H.definer() as cx:
            act["next.broken"] = (rcb, rb.get("result") if isinstance(rb, dict) else rb, rb.get("schema_head") if isinstance(rb, dict) else None,
                                  cx.execute("select to_regclass('bnx.release_upgrade') is not null and obj_description('bnx.release_upgrade'::regclass) "
                                             "is not distinct from 'production upgrade record (BR-OPS-3)'").fetchone()[0])
        act["next.after_failure"] = _tool(server, db, *nx)[1]     # the failed run used the authorization
        a4 = record("V2.0-R02", "Synthetic release approval, second attempt")
        # a run that began and stopped before its migrations (the tool was interrupted): the same command resumes it
        begun = h.as_definer_via_migrator(server, db, "select bnx.release_upgrade_begin('V2.0-R02', %s, '9089', '9090')", (commit,))[0][0]
        rc2, r2 = _tool(server, db, *nx)
        act["next.resume"] = _r((rc2, r2), "result", "from", "to", "auth_source") + [isinstance(r2, dict) and r2.get("run_id") == begun["run_id"]
                                                                                   and r2.get("auth_id") == begun["auth_id"] == a4["auth_id"]]
        act["next.rerun"] = _tool(server, db, *nx)[1].get("result")
        st = h.as_definer_via_migrator(server, db, "select bnx.release_upgrade_status()")[0][0]
        act["runs"] = [(x["release"], x["auth_source"], x["state"], x["from_head"], x["to_head"]) for x in st["runs"]]
        act["authorizations"] = [(x["release"], x["state"]) for x in st["authorizations"]]
        act["used_per_run"] = sorted(collections_counter(x["auth_id"] for x in st["runs"]).values())
        with H.definer() as cx:
            act["audit"] = dict(cx.execute("select command, count(*) from bnx_audit.audit_event where command like 'release_upgrade%' "
                                           "group by 1 order by 1").fetchall())
        P = fx["production"]["schema_head"]
        want = {"no_authorization": "FIRST_UPGRADE_AUTHORIZATION_REQUIRED", "manifest_unsigned": "RELEASE_UNSIGNED",
                "manifest_other_key": "RELEASE_UNSIGNED", "migration_edited": "RELEASE_MISMATCH", "source_edited": "SOURCE_MISMATCH",
                "commit_other": "COMMIT_MISMATCH",
                "authorization_forged": "FIRST_UPGRADE_AUTHORIZATION_INVALID", "authorization_other_key": "FIRST_UPGRADE_AUTHORIZATION_INVALID",
                "authorization_expired": "FIRST_UPGRADE_AUTHORIZATION_MISMATCH", "authorization_other_commit": "FIRST_UPGRADE_AUTHORIZATION_MISMATCH",
                "authorization_other_instance": "FIRST_UPGRADE_AUTHORIZATION_MISMATCH", "authorization_other_backup": "PRE_UPGRADE_BACKUP_STALE",
                "business_changed": "PRE_UPGRADE_BACKUP_STALE", "backup_unverified": "PRE_UPGRADE_BACKUP_UNVERIFIED", "concurrent_writer": "PRE_UPGRADE_FREEZE_TIMEOUT", "other_release": "RELEASE_MISMATCH",
                "interrupted.after_migrations": [1, "FAILED", "after_migrations", True, P],
                "interrupted.after_record": [1, "FAILED", "after_record", True, P],
                "interrupted.before_commit": [1, "FAILED", "before_commit", True, P],
                "state_after_refusals": [P, True, True],
                "first_upgrade": [0, "UPGRADED", P, "9089", "RELEASE_CANDIDATE", True],
                "ledger_unchanged": True, "chain": "INTACT", "rerun": "UP_TO_DATE",
                "rerun_changed_nothing": True, "first_again": "FIRST_UPGRADE_RECORDED", "unrecorded": "FIRST_UPGRADE_UNRECORDED",
                "next.stale_backup": "PRE_UPGRADE_BACKUP_STALE", "next.no_authorization": "OWNER_AUTHORIZATION_MISSING",
                "next.release_required": "VALIDATION_FAILED", "next.release_on_other_action": "VALIDATION_FAILED",
                "next.other_release": "OWNER_AUTHORIZATION_MISSING", "next.scope": ["V2.0-R02", True],
                "next.withdrawn": "OWNER_AUTHORIZATION_MISSING", "next.expired": "OWNER_AUTHORIZATION_MISSING",
                "next.other_instance": "OWNER_AUTHORIZATION_MISSING",
                "next.broken": (1, "FAILED", "9089", False), "next.after_failure": "OWNER_AUTHORIZATION_MISSING",
                "next.resume": [0, "UPGRADED", "9089", "9090", "APP", True], "next.rerun": "UP_TO_DATE",
                "runs": [(rel, "RELEASE_CANDIDATE", "COMPLETED", P, "9089"), ("V2.0-R02", "APP", "FAILED", "9089", "9090"),
                         ("V2.0-R02", "APP", "COMPLETED", "9089", "9090")],
                "authorizations": [(rel, "USED"), ("V2.0-R03", "WITHDRAWN"), ("V2.0-R02", "WITHDRAWN"), ("V2.0-R02", "EXPIRED"),
                                   ("V2.0-R02", "USED"), ("V2.0-R02", "USED")],
                "used_per_run": [1, 1, 1],
                "audit": {"release_upgrade_begin": 2, "release_upgrade_complete": 3, "release_upgrade_record_first": 1}}
        act = json.loads(json.dumps(act, default=str))
        want = json.loads(json.dumps(want))
        R.compare(want, act, list(want))
        return {"expected": want, "actual": act, "negative": {"seeded_backup": "9060 backup and drill rows seeded (see _seed_verified_backup)",
                                                              "replica_mode": "expiry and another instance simulated by editing rows in replica mode"},
                "db": db, "schema_version": R.schema_version(server, db)}
    finally:
        shutil.rmtree(d, ignore_errors=True)
        shutil.rmtree(nxt, ignore_errors=True)
        if H:
            H.close()
        if fresh_db:
            with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as cx:
                cx.execute(f'drop database if exists "{fresh_db}" with (force)')


def W12B_refused(fn, *a, **kw):
    """(SQLSTATE, error code) of an expected refusal; ('ok', None) when the call succeeded"""
    import psycopg
    try:
        fn(*a, **kw)
    except psycopg.Error as e:
        m = e.diag.message_primary or ""
        return e.sqlstate, m.split(":")[0].split()[0] if m else ""
    return "ok", None


def collections_counter(it):
    import collections
    return collections.Counter(it)


@R.case("AT-BR-LIFE", "br_gate")
def life_br_gate(server, fx, exp):
    """PR86-F08: the BR gate's verdict (the gate line, summary.json gate.verdict and the exit code all come from
    run_br_acceptance.gate_verdict) is PASS only for a complete selection with no FAIL, an intact fixture manifest and no
    NOT_TESTED result other than an Owner-accepted provider blocker; a failed case, an incomplete or unknown selection, a broken
    fixture manifest, an unregistered NOT_TESTED and a stale register entry each block it. Synthetic result lists, no database."""
    reg = json.load(open(R.REGISTRY))
    entries = json.load(open(R.NT_REGISTER))["entries"]
    accepted = [e for e in entries if isinstance(e.get("owner_acceptance"), dict) and e["owner_acceptance"].get("accepted_on")]
    nt_keys = {(e["id"], e["variant"]) for e in entries}

    def results(**kw):
        out = []
        for t in reg["tests"]:
            vs = [e["variant"] for e in entries if e["id"] == t["id"]]
            out.append({"id": t["id"], "variant": None, "status": "PASS"})
            out += [{"id": t["id"], "variant": v, "status": "NOT_TESTED"} for v in vs]
        for k, v in kw.items():
            if k == "fail":
                out[0]["status"] = "FAIL"
            if k == "nt_unregistered":
                out[0]["status"] = "NOT_TESTED"
            if k == "stale":
                for r in out:
                    if (r["id"], r["variant"]) in nt_keys:
                        r["status"] = "PASS"
                        break
        return out

    def v(res, sel=None, unknown=(), ok=True):
        g = R.gate_verdict(reg, res, reg["tests"] if sel is None else sel, list(unknown), ok)
        return g["verdict"], g["pass"]
    full = results()
    act = {"complete": v(full),
           "fail": v(results(fail=1)), "incomplete": v(full, sel=reg["tests"][1:]), "unknown_leaf": v(full, unknown=["AT-BR-NONE"]),
           "manifest_broken": v(full, ok=False), "nt_unregistered": v(results(nt_unregistered=1)), "stale_entry": v(results(stale=1)),
           "not_tested_never_pass": all(r["status"] != "PASS" for r in full if (r["id"], r["variant"]) in nt_keys)}
    owner_accepted = len(accepted) == len(entries) and len(entries) > 0
    # the same complete results with every register entry accepted (a synthetic copy of the register): PASS
    tmp = tempfile.mkdtemp(prefix="bnx-ntreg-")
    keep = R.NT_REGISTER
    try:
        doc = json.load(open(keep))
        for e in doc["entries"]:
            e["owner_acceptance"] = {"accepted_on": "2026-12-18", "reference": "Synthetic acceptance (test only)"}
        R.NT_REGISTER = os.path.join(tmp, "not_tested_register.json")
        json.dump(doc, open(R.NT_REGISTER, "w"))
        act["complete_accepted"] = list(v(full))
        act["complete_accepted_but_fail"] = list(v(results(fail=1)))
    finally:
        R.NT_REGISTER = keep
        shutil.rmtree(tmp, ignore_errors=True)
    want = {"complete_accepted": ["PASS", True], "complete_accepted_but_fail": ["BLOCKED", False], "complete": ["PASS", True] if owner_accepted else ["BLOCKED", False], "fail": ["BLOCKED", False],
            "incomplete": ["BLOCKED", False], "unknown_leaf": ["BLOCKED", False], "manifest_broken": ["BLOCKED", False],
            "nt_unregistered": ["BLOCKED", False], "stale_entry": ["BLOCKED", False], "not_tested_never_pass": True}
    act = json.loads(json.dumps(act))
    R.compare(want, act, list(want))
    return {"expected": want, "actual": act, "negative": {"owner_accepted_register": owner_accepted}, "db": None, "schema_version": None}


# the production Worker (V1.0-R24, a79e7a9: apps/worker/src/release.js, read with the GitHub contents API on 2026-12-18; the
# CI checkout has no history, so the range is pinned here)
PRODUCTION_WORKER = {"version": "V1.0-R24", "extension": ["9059", "9060"]}


def worker_release():
    s = open(os.path.join(ROOT, "apps", "worker", "src", "release.js")).read()
    return {"version": re.search(r"version:\s*'([^']+)'", s).group(1),
            "extension": re.search(r"extension:\s*\['(\d+)',\s*'(\d+)'\]", s).groups()}


def serves(rel, head):
    return rel["extension"][0] <= head <= rel["extension"][1]


@R.case("AT-BR-LIFE", "rollback", "LIFE_lifecycle.json")
def life_rollback(server, fx, exp):
    """BR-OPS-2 rollback readiness. Before the first production upgrade the data of the production schema (9060) is dumped
    (pg_dump --data-only, the format the restore drill loads; in production the pre-upgrade verified backup and Neon's own
    history are the rollback points); the database is upgraded to the release. The rollback restores that dump into a new
    database prepared at exactly the production migrations (bootstrap, runner --upto 9060, the generated restore preamble):
    the ledger fingerprint, ledger version, journal count, instance identity and head equal the pre-upgrade state and the
    audit chain verifies. The release pair is consistent: the production Worker serves the restored head and not the
    upgraded one, the release's Worker serves the upgraded head and not the restored one, so a rollback is the restored
    database with the production Worker redeployed. A restore into a target that already holds data is refused."""
    import br_cases_wp13 as W13
    sys.path.insert(0, os.path.join(ROOT, "apps", "executor"))
    from bnx_exec import pgtools, restore
    d, changed = W13.production_dir(fx)
    work = tempfile.mkdtemp(prefix="bnx-rollback-")
    H, tgt, prov = None, None, None
    try:
        if changed:
            raise R.Mismatch(f"production migrations edited or missing: {changed}")
        H = W13.household_at(server, fx, mdir=d)
        before = W13.ledger_state(H)
        major = int(server[2:])
        dump = os.path.join(work, "pre-upgrade.dump")
        p = subprocess.run([pgtools.tool("pg_dump", major), "--format=custom", "--data-only", "-f", dump,
                            h.dsn(server, "postgres", H.db)], capture_output=True, text=True)
        if p.returncode:
            raise R.Mismatch("pg_dump failed: " + p.stderr[-300:])
        h.migrate(server, H.db)
        upgraded = W13.ledger_state(H)
        # the rollback target: bootstrap and the production migrations only
        dbdir = os.path.join(work, "db")
        shutil.copytree(os.path.join(ROOT, "db", "bootstrap"), os.path.join(dbdir, "bootstrap"))
        shutil.copytree(os.path.join(ROOT, "db", "tools"), os.path.join(dbdir, "tools"))
        shutil.copytree(d, os.path.join(dbdir, "migrations"))
        prov = restore.LocalProvisioner(h.SERVERS[server], "postgres", dbdir, "bnx_rb_")
        tgt = "bnx_rb_" + uuid.uuid4().hex[:8]
        t = prov.create(tgt, fx["production"]["schema_head"])
        load = restore.load_dump(t, dump, major)
        try:
            restore.load_dump(t, dump, major)
            again = "loaded twice"
        except restore.RestoreError as e:
            again = str(e).split(":")[0] + (":" + str(e).split(":")[1].strip().split(" ")[0] if ":" in str(e) else "")
        import psycopg
        with psycopg.connect(h.dsn(server, "bnx_migrator", tgt)) as cx:
            cx.execute("set role bnx_definer")
            fp = cx.execute(C1.FP_SQL).fetchone()[0]
            lv = cx.execute("select version from bnx.ledger_state").fetchone()[0]
            ident = [str(x) for x in cx.execute("select project_id, instance_uid from bnx.instance_identity").fetchone()]
            head = cx.execute("select max(version) from bnx.schema_migrations").fetchone()[0]
            journals = cx.execute("select count(*) from bnx.journal_entry").fetchone()[0]
        rolled = {"fingerprint": fp, "ledger_version": lv, "identity": ident, "schema_head": head, "journals": journals}
        rel = worker_release()
        act = {"upgraded_to": upgraded["schema_head"], "upgrade_kept_ledger": (upgraded["fingerprint"], upgraded["ledger_version"]) ==
               (before["fingerprint"], before["ledger_version"]),
               "rolled_back_equal": {k: rolled[k] == before[k] for k in rolled}, "rolled_back_head": head,
               "chain": W13.verify(server, tgt)["verdict"], "restore_into_loaded_target": again,
               "production_worker_serves": {"restored": serves(PRODUCTION_WORKER, head), "upgraded": serves(PRODUCTION_WORKER, upgraded["schema_head"])},
               "release_worker_serves": {"restored": serves(rel, head), "upgraded": serves(rel, upgraded["schema_head"])}}
        want = {"upgraded_to": rel["extension"][1], "upgrade_kept_ledger": True, "rolled_back_equal": {k: True for k in rolled},
                "rolled_back_head": fx["production"]["schema_head"], "chain": "INTACT", "restore_into_loaded_target": "LOAD_FAILED:RESTORE_TARGET_NOT_EMPTY",
                "production_worker_serves": {"restored": True, "upgraded": False}, "release_worker_serves": {"restored": False, "upgraded": True}}
        R.compare(want, act, list(want))
        return {"expected": want, "actual": dict(act, load=load, release=rel, production_worker=PRODUCTION_WORKER),
                "negative": {"restore_into_loaded_target": again}, "db": tgt, "schema_version": R.schema_version(server, tgt)}
    finally:
        shutil.rmtree(d, ignore_errors=True)
        if prov and tgt:
            try:
                prov.drop(tgt)
            except Exception:  # noqa: BLE001 - cleanup only
                pass
        shutil.rmtree(work, ignore_errors=True)
        if H:
            H.close()
