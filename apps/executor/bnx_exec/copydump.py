# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""COPY-format data dump (backup format ``copy/1``; migration 9053, OD-BKP-B).

Used when no ``pg_dump`` of the server's major is available to the job (for example the AI-run backup, where the client tools
are older than the Neon server). The data of every registered schema is read with ``COPY … TO STDOUT`` by ``bnx_backup``
**inside the exported snapshot of the backup transaction**, the same snapshot in which the header facts are computed, and is
written as the text ``pg_restore --data-only`` would produce: one ``COPY <table> (<columns>) FROM stdin;`` block per table,
terminated by ``\\.``, then ``SELECT pg_catalog.setval(…)`` per sequence. So the restore path (``restore.split_sql`` and the
generated preamble of 9016) is the same for both formats.

Tables are written so that every foreign-key target comes before its referrers; ``bnx_audit.audit_event`` in ``seq`` order (R-10);
``bnx.schema_migrations`` and ``bnx.schema_bootstrap`` are never written (the restore target is migrated to the same versions).
"""
import hashlib

FORMAT = "copy/1"
NEVER = {("bnx", "schema_migrations"), ("bnx", "schema_bootstrap")}


def _ident(cx, name):
    return cx.execute("select quote_ident(%s)", (name,)).fetchone()[0]


def scope_tables(cx):
    return [tuple(r) for r in cx.execute(
        "select ns.nspname::text, c.relname::text from pg_class c join pg_namespace ns on ns.oid = c.relnamespace "
        "where ns.nspname in (select nspname from bnx.schema_registry) and c.relkind = 'r' and not c.relispartition "
        "order by ns.nspname::text collate \"C\", c.relname::text collate \"C\"").fetchall() if tuple(r) not in NEVER]


def fk_order(cx, tabs):
    """every FK target before its referrers (a self reference is checked per statement); ties in name order"""
    deps = {t: set() for t in tabs}
    for a, b, c, d in cx.execute("select sn.nspname::text, s.relname::text, tn.nspname::text, t.relname::text from pg_constraint k "
                                 "join pg_class s on s.oid = k.conrelid join pg_namespace sn on sn.oid = s.relnamespace "
                                 "join pg_class t on t.oid = k.confrelid join pg_namespace tn on tn.oid = t.relnamespace where k.contype = 'f'"):
        if (a, b) in deps and (c, d) in deps and (a, b) != (c, d):
            deps[(a, b)].add((c, d))
    out, done = [], set()
    while len(out) < len(tabs):
        ready = sorted(t for t in tabs if t not in done and deps[t] <= done)
        if not ready:
            raise ValueError("FK_CYCLE")
        out += ready
        done |= set(ready)
    return out


def dump(cx, path):
    """write the data of the snapshot that ``cx`` is in (an open REPEATABLE READ transaction) to ``path``;
    returns {"tables": n, "rows": n, "sequences": n, "bytes": n}"""
    tabs = fk_order(cx, scope_tables(cx))
    n_rows = n_seq = 0
    with open(path, "wb") as f:
        f.write(b"-- bnx data dump copy/1\n")
        for s, t in tabs:
            qn = _ident(cx, s) + "." + _ident(cx, t)
            cols = [r[0] for r in cx.execute("select quote_ident(attname) from pg_attribute where attrelid = %s::regclass and attnum > 0 "
                                             "and not attisdropped and attgenerated = '' order by attnum", (qn,))]
            order = " order by seq" if (s, t) == ("bnx_audit", "audit_event") else ""
            f.write(f"COPY {qn} ({', '.join(cols)}) FROM stdin;\n".encode())
            with cx.cursor().copy(f"copy (select {', '.join(cols)} from {qn}{order}) to stdout") as cp:
                for chunk in cp:
                    b = bytes(chunk)
                    n_rows += b.count(b"\n")
                    f.write(b)
            f.write(b"\\.\n\n")
        for s, q, owner in cx.execute(
                "select ns.nspname::text, c.relname::text, pg_get_userbyid(c.relowner)::text from pg_class c join pg_namespace ns on ns.oid = c.relnamespace "
                "where ns.nspname in (select nspname from bnx.schema_registry) and c.relkind = 'S' order by ns.nspname::text collate \"C\", c.relname::text collate \"C\"").fetchall():
            if s != "auth" and owner != "bnx_definer":
                continue                      # the restore loads as bnx_definer; sequences of other owners are not restorable there
            qn = _ident(cx, s) + "." + _ident(cx, q)
            last, called = cx.execute(f"select last_value, is_called from {qn}").fetchone()
            lit = cx.execute("select quote_literal(%s)", (qn,)).fetchone()[0]
            f.write(f"SELECT pg_catalog.setval({lit}, {int(last)}, {'true' if called else 'false'});\n".encode())
            n_seq += 1
    return {"tables": len(tabs), "rows": n_rows, "sequences": n_seq, "bytes": __import__("os").path.getsize(path)}


def check(path):
    """structural check of a copy/1 file (the counterpart of ``pg_restore --list``): the header line, every COPY block
    terminated, nothing but COPY blocks, comments, blank lines and setval statements; returns the number of COPY blocks or
    raises ValueError"""
    blocks, inside = 0, False
    with open(path, "rb") as f:
        first = f.readline()
        if first != b"-- bnx data dump copy/1\n":
            raise ValueError("COPY_HEADER")
        for line in f:
            if inside:
                if line == b"\\.\n":
                    inside = False
                continue
            if line.startswith(b"COPY ") and line.endswith(b" FROM stdin;\n"):
                inside, blocks = True, blocks + 1
            elif line.startswith(b"SELECT pg_catalog.setval(") or line in (b"\n",) or line.startswith(b"--"):
                continue
            else:
                raise ValueError("COPY_SYNTAX")
    if inside:
        raise ValueError("COPY_UNTERMINATED")
    return blocks


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()
