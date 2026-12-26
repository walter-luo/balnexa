# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-S41 (migration 9096; docs/v2/Balance_Performance.md): balances and the net worth trend on a growing ledger.

  balances    Every balance of the timeline, by account, date and ledger version, equals the oracle: confirmed posting dates,
              corrections, an activated, a sealed and a voided batch, a revised opening. The released functions (0103 and 9076,
              read from their migration files and installed under other names) give the same balances and the same RP-02, text
              for text.
  mutation    One rule of the rewritten functions changed at a time: the comparison must notice each.
  cost        On a ledger of 1,200 journals whose small tables were never analyzed (as found in use) a balance reads only the
              lines of its account and their journals, whatever the planner knows; the released function reads at least 20 times
              as much there. RP-02 calls no function per ledger line; the released one does, for each period and currency.
              Counted in rows and calls, not in seconds, so the result does not depend on the machine.
  statistics  A household of the released schema 9094 upgraded with the runner: every table of bnx_definer is analyzed and has a
              low analyze threshold; an own threshold is kept; a table that comes later gets one; no role of the app can call
              the function; when it fails, the runner warns and the migrations stand.
Synthetic data only; local databases only."""
import json
import os
import re
import uuid
from decimal import Decimal

import psycopg

import harness as h
import run_br_acceptance as R
import br_cases_wp12b as W12B
import br_cases_wp2 as W2

FIX = "S41_balance_history.json"
MIG = os.path.join(h.ROOT, "db", "migrations")
BAL, TREND = "bnx.balance_at(uuid,date,bigint)", "bnx.rpt_b02(bnx.actor,jsonb,jsonb,uuid[],uuid[],bigint)"
SMALL = ("account_currency", "account", "currency", "opening_anchor_version")
EXPOSED = ("bnx_app", "bnx_worker", "bnx_authn", "bnx_backup", "bnx_stager", "bnx_fed_reader")


def released(file, name, alias):
    """the text of a released function, under another name"""
    src = open(os.path.join(MIG, file), encoding="utf-8").read()
    m = re.findall(rf"^create (?:or replace )?function bnx\.{name}\(.*?^end \$\$;", src, re.S | re.M)
    if len(m) != 1:
        raise R.Mismatch(f"{name} not found once in {file}")
    return re.sub(rf"^create (?:or replace )?function bnx\.{name}\(", f"create function bnx.{alias}(", m[0])


def admin(server, H):
    """the test's own superuser connection: installs the reference copies and seeds batches; the app never has these rights"""
    return psycopg.connect(h.dsn(server, "postgres", H.br_db))


def reference(cx):
    cx.execute("set role bnx_definer")
    cx.execute(released("0103_currency_integrity.sql", "balance_at", "balance_at_released"))
    cx.execute(released("9076_v2_report_catalog.sql", "rpt_b02", "rpt_b02_released"))
    cx.execute("reset role")


class Play:
    """the timeline on a fresh household; self.v = the ledger version after each step"""

    def __init__(self, server, fx):
        self.fx, self.T = fx, fx["balance_history"]
        self.H = W2.world(server, fx)
        self.server, self.j, self.batch, self.v = server, {}, {}, {}
        try:
            for s in self.T["timeline"]:
                getattr(self, "do_" + s["type"])(s)
                with admin(server, self.H) as cx:
                    self.v[s["id"]] = cx.execute("select version from bnx.ledger_state").fetchone()[0]
        except BaseException:
            self.H.close()
            raise

    def lines(self, s):
        H, out = self.H, []
        for a, x in s["lines"].items():
            ac = H.acs[a]
            out.append(W2.line(H, ac["ledger_account_id"], ac["currency"], x))
        for kind in ("expense", "income"):
            if kind in s:
                (a, x), = s["lines"].items()
                cur = H.acs[a]["currency"]
                out.append(W2.line(H, W2.category(H, kind, s[kind], cur), cur, -Decimal(x)))
        return out

    def do_opening(self, s):
        self.H.cmd(self.H.owner, "set_opening", account_currency_id=self.H.acs[s["account"]]["account_currency_id"],
                   anchor_date=s["date"], amount=s["amount"], reason="synthetic opening")

    def do_post(self, s):
        et = "income" if "income" in s else "internal_transfer" if len(s["lines"]) == 2 else \
            "card_spend" if self.H.acs[next(iter(s["lines"]))]["kind"] == "credit_card" else "consumption_expense"
        self.j[s["name"]] = W2.post(self.H, et, s["date"], self.lines(s), f"Synthetic {s['name']}")["journal_id"]

    def do_confirm(self, s):
        self.H.cmd(self.H.owner, "confirm_posting_date", journal_id=self.j[s["name"]], posting_date=s["date"])

    def do_correct(self, s):
        r = self.H.cmd(self.H.owner, "correct_transaction", journal_id=self.j[s["name"]], reason="synthetic correction",
                       replacement={"transaction_date": s["date"], "description": f"Synthetic {s['replacement']}", "lines": self.lines(s)})
        self.j[s["reversal"]], self.j[s["replacement"]] = r["reversal_journal_id"], r["replacement_journal_id"]

    def _batch(self, bid, events, journals=()):
        """a posting batch as the posting queue leaves it (seeded: the queue itself is tested elsewhere)"""
        with admin(self.server, self.H) as cx:
            cx.execute("set session_replication_role = replica")
            v = cx.execute("update bnx.ledger_state set version = version + 1 returning version").fetchone()[0]
            who = cx.execute("select created_by_member from bnx.journal_entry order by entry_no limit 1").fetchone()[0]
            if journals:
                cx.execute("insert into bnx.posting_batch(id, plan_id, state) values (%s, gen_random_uuid(), 'sealed')", (bid,))
            for e in events:
                cx.execute("insert into bnx.posting_batch_event(batch_id, event, recorded_version) values (%s, %s, %s)", (bid, e, v))
            for name, date, lines in journals:
                self.j[name] = jid = str(uuid.uuid4())
                cx.execute("insert into bnx.journal_entry(id, economic_type, transaction_date, posting_date, posting_date_status, description, "
                           "posting_batch_id, origin_channel, created_by_member, confirmed_by_member) select %s, 'consumption_expense', %s, %s, "
                           "(select posting_date_status from bnx.journal_entry order by entry_no limit 1), %s, %s, 'plan', %s, %s",
                           (jid, date, date, f"Synthetic {name}", bid, who, who))
                for ln in lines:
                    cx.execute("insert into bnx.journal_line(id, journal_id, ledger_account_id, currency, amount) "
                               "values (gen_random_uuid(), %s, %s, %s, %s)", (jid, ln["ledger_account_id"], ln["currency"], ln["amount"]))

    def do_batch(self, s):
        self.batch[s["batch"]] = str(uuid.uuid4())
        self._batch(self.batch[s["batch"]], ("opened", "sealed"), [(j["name"], j["date"], self.lines(j)) for j in s["journals"]])

    def do_batch_end(self, s):
        self._batch(self.batch[s["batch"]], (s["event"],))

    # ---- readings
    def balances(self, cx, fn="balance_at"):
        """{step: {account: {date: amount or status}}}, each step at its own ledger version"""
        out = {s: {a: {} for a in self.H.acs} for s in self.v}
        name = {x["account_currency_id"]: a for a, x in self.H.acs.items()}
        for st, ac, d, status, amount in cx.execute(
                f"select s.id, a.id::text, d::text, (b).status, (b).amount from unnest(%s::text[], %s::bigint[]) s(id, v), unnest(%s::uuid[]) a(id), "
                f"unnest(%s::date[]) d, lateral (select bnx.{fn}(a.id, d, s.v) b offset 0) z",
                (list(self.v), list(self.v.values()), list(name), self.T["dates"])):
            out[st][name[ac]][d] = f"{amount:.2f}" if status == "ok" else status
        return out

    def trend(self, cx, fn="rpt_b02"):
        """RP-02's builder at the version of every step: its text for each set of parameters"""
        acs = [x["account_currency_id"] for x in self.H.acs.values()]
        out = {}
        for i, t in enumerate(self.T["trend"]):
            p = json.dumps({"d0": t["date_from"], "d1": t["date_to"], "cmp": t["compare"], "lang": "en"})
            for s, v in self.v.items():
                out[f"{i}.{s}"] = cx.execute(f"select bnx.{fn}(bnx.resolve_actor(%s::jsonb), %s::jsonb, %s::jsonb, %s::uuid[], %s::uuid[], %s)::text",
                                             (json.dumps(self.H.owner), json.dumps(self.H.owner), p, acs, acs, v)).fetchone()[0]
        return out


def diff(want, got):
    return [f"{s}/{a}/{d}: {x} != {got[s][a].get(d)}" for s in want for a in want[s] for d, x in want[s][a].items() if got[s][a].get(d) != x]


@R.case("AT-BR-S41", "balances", FIX)
def s41_balances(server, fx, exp):
    want = exp["balance_history"]
    P = Play(server, fx)
    try:
        with admin(server, P.H) as cx:
            got = P.balances(cx)
            reference(cx)
            ref, new_t, ref_t = P.balances(cx, "balance_at_released"), P.trend(cx), P.trend(cx, "rpt_b02_released")
            cx.rollback()
        last = list(want)[-1]
        app = P.H.q(P.H.owner, "balances", as_of=fx["as_of"])["balances"]       # what the app shows (F1)
        name = {x["account_currency_id"]: a for a, x in P.H.acs.items()}
        rows = [json.loads(x)["rows"] for x in new_t.values()]
        act = {"oracle_differences": diff(want, got), "released_differences": diff(ref, got),
               "app": dict(sorted((name[b["account_currency_id"]], f"{Decimal(b['amount']):.2f}") for b in app)),
               "trend_differences": sorted(k for k in new_t if new_t[k] != ref_t[k]), "trend_reports": len(new_t),
               "trend_periods": [len({r["from"] for r in json.loads(new_t[f"{i}.{last}"])["rows"]}) for i in range(len(P.T["trend"]))]}
        e = {"oracle_differences": [], "released_differences": [], "app": {a: want[last][a][fx["as_of"]] for a in want[last]},
             "trend_differences": [], "trend_reports": len(P.T["trend"]) * len(want), "trend_periods": [6, 5, 2, 1]}
        R.compare(e, act, list(e))
        distinct = {k.split(".")[0]: 0 for k in new_t}
        for i in distinct:
            distinct[i] = len({v for k, v in new_t.items() if k.split(".")[0] == i})
        if min(distinct.values()) < 5 or not any(rows):       # the comparison is not of empty or constant reports
            raise R.Mismatch(f"the trend reports hardly differ between the steps: {distinct}")
        return {"expected": e, "actual": act, "negative": {"balances compared": sum(len(d) for s in want.values() for d in s.values()),
                                                           "different trend reports per parameter set": distinct},
                "db": P.H.br_db, "schema_version": R.schema_version(server, P.H.br_db)}
    finally:
        P.H.close()


CONF = "pc.recorded_version <= {v}"
MUTANTS = [      # (what is wrong, function, text, replacement); {v}: the function's version parameter
    ("a later confirmation changes an earlier version", CONF, "true"),
    ("the first confirmation decides", "order by pc.recorded_version desc, pc.seq desc", "order by pc.recorded_version, pc.seq"),
    ("confirmations are ignored", "pc.journal_id = je.id", "false"),
    ("a batch counts before its activation", "and ev.event = 'activated' and", "and"),
    ("an activation changes an earlier version", "ev.event = 'activated' and ev.recorded_version <= {v}", "ev.event = 'activated'"),
    ("a batch never counts", "ev.batch_id = je.posting_batch_id", "false"),
    ("a later posting changes an earlier version", "je.ledger_version <= {v}", "je.ledger_version is not null"),
]
OWN = [(BAL, "the day itself is left out", "je.posting_date) <= p_date", "je.posting_date) < p_date"),
       (TREND, "the opening of a period is not the closing before it", "then o := c; mo := mc;", "then mo := mc;"),
       (TREND, "the last day of a period is left out", "between per.p0 and per.p1),", "between per.p0 and per.p1 - 1),"),
       (TREND, "the journals of a movement are not listed once", "select distinct je.id journal_id", "select je.id journal_id")]


@R.case("AT-BR-S41", "mutation", FIX)
def s41_mutation(server, fx, exp):
    want, act = exp["balance_history"], {}
    P = Play(server, fx)
    try:
        with admin(server, P.H) as cx:
            reference(cx)
            ref_t = P.trend(cx, "rpt_b02_released")
            todo = [(f, n, a.format(v=v), b) for f, v in ((BAL, "p_v"), (TREND, "v")) for n, a, b in MUTANTS] + OWN
            for fn, name, old, new in todo:
                with cx.transaction(force_rollback=True):
                    src = cx.execute("select pg_get_functiondef(%s::regprocedure)", (fn,)).fetchone()[0]
                    if src.count(old) != 1:
                        raise R.Mismatch(f"mutant text not found once in {fn}: {old}")
                    cx.execute(src.replace(old, new))
                    if fn == BAL:
                        d = diff(want, P.balances(cx))
                    else:
                        t = P.trend(cx)
                        d = [k for k in t if t[k] != ref_t[k]]
                act[f"{fn.split('(')[0]}: {name}"] = f"killed: {len(d)} differences, e.g. {d[0]}" if d else "SURVIVED"
            cx.rollback()
        survived = [k for k, v in act.items() if v == "SURVIVED"]
        if survived:
            raise R.Mismatch(f"mutants survived: {survived}")
        return {"expected": {k: "killed" for k in act}, "actual": act, "negative": {}, "db": P.H.br_db,
                "schema_version": R.schema_version(server, P.H.br_db)}
    finally:
        P.H.close()


READS = ("select coalesce(sum(coalesce(seq_tup_read, 0) + coalesce(idx_tup_fetch, 0)), 0)::bigint from pg_stat_xact_user_tables "
         "where schemaname = 'bnx' and relname in ('journal_entry', 'journal_line')")
CALLS = "select coalesce(sum(calls), 0)::bigint from pg_stat_xact_user_functions where schemaname = 'bnx' and funcname = 'effective_posting_date'"


@R.case("AT-BR-S41", "cost", FIX)
def s41_cost(server, fx, exp):
    n, k = fx["balance_history"]["bulk"]["journals"], fx["balance_history"]["bulk"]["accounts"]
    big = dict(fx, accounts={f"X{i:02}": {"kind": "bank_deposit", "currency": "CAD", "institution": "Synthetic Bank One"} for i in range(k)})
    H = W2.world(server, big)
    try:
        for x in H.acs.values():
            H.cmd(H.owner, "set_opening", account_currency_id=x["account_currency_id"], anchor_date="2025-12-31", amount="10.00")
        cat = W2.category(H, "expense", "Groceries", "CAD")
        las = [H.acs[a]["ledger_account_id"] for a in sorted(H.acs)]
        with admin(server, H) as cx:
            for t in (*SMALL, "journal_entry", "journal_line"):
                cx.execute(f"alter table bnx.{t} set (autovacuum_enabled = false)")         # nothing is analyzed while the case runs
            cx.execute("set session_replication_role = replica")
            cx.execute("create temp table seed as select i, gen_random_uuid() id, date '2026-01-01' + (i %% 180) d, (%s::uuid[])[1 + i %% %s] la, "
                       "(1 + i %% 97)::numeric(20,4) x from generate_series(1, %s) i", (las, k, n))
            cx.execute("insert into bnx.journal_entry(id, economic_type, transaction_date, posting_date, posting_date_status, description, "
                       "ledger_version, origin_channel, created_by_member, confirmed_by_member) select s.id, 'consumption_expense', s.d, s.d, "
                       "o.posting_date_status, 'Synthetic ' || s.i, o.ledger_version, 'pwa', o.created_by_member, o.confirmed_by_member "
                       "from seed s, (select * from bnx.journal_entry order by entry_no limit 1) o")
            cx.execute("insert into bnx.journal_line(id, journal_id, ledger_account_id, currency, amount) select gen_random_uuid(), id, la, 'CAD', -x "
                       "from seed union all select gen_random_uuid(), id, %s, 'CAD', x from seed", (cat,))
            cx.commit()
            cx.execute("set session_replication_role = origin")
            cx.execute("analyze bnx.journal_entry")
            cx.execute("analyze bnx.journal_line")
            # the small tables as found in use: never analyzed
            cx.execute("update pg_class set reltuples = -1, relpages = 0 where oid = any(%s::text[]::regclass[])", ([f"bnx.{t}" for t in SMALL],))
            cx.execute("delete from pg_statistic where starelid = any(%s::text[]::regclass[])", ([f"bnx.{t}" for t in SMALL],))
            cx.commit()
        ac = H.acs[sorted(H.acs)[0]]["account_currency_id"]
        acs = [x["account_currency_id"] for x in H.acs.values()]
        m = {}
        with admin(server, H) as cx:
            cx.execute("set track_functions = 'all'")
            reference(cx)
            cx.commit()
            v = cx.execute("select version from bnx.ledger_state").fetchone()[0]
            of_account = cx.execute("select count(*) from bnx.journal_line jl join bnx.account_currency a on a.ledger_account_id = jl.ledger_account_id "
                                    "where a.id = %s", (ac,)).fetchone()[0]
            cx.commit()
            for tag, fn in (("new", "balance_at"), ("released", "balance_at_released")):
                b = cx.execute(READS).fetchone()[0]
                m[f"amount_{tag}"] = str(cx.execute(f"select (bnx.{fn}(%s, '2026-12-31', %s)).amount", (ac, v)).fetchone()[0])
                m[f"reads_{tag}"] = cx.execute(READS).fetchone()[0] - b
                cx.commit()
            p = json.dumps({"d0": "2026-01-01", "d1": "2026-03-31", "cmp": "month", "lang": "en"})
            for tag, fn in (("new", "rpt_b02"), ("released", "rpt_b02_released")):
                b = cx.execute(CALLS).fetchone()[0]
                m[f"trend_{tag}"] = cx.execute(f"select md5(bnx.{fn}(bnx.resolve_actor(%s::jsonb), %s::jsonb, %s::jsonb, %s::uuid[], %s::uuid[], %s)::text)",
                                               (json.dumps(H.owner), json.dumps(H.owner), p, acs, acs, v)).fetchone()[0]
                m[f"calls_{tag}"] = cx.execute(CALLS).fetchone()[0] - b
                cx.commit()
        act = {"same_amount": m["amount_new"] == m["amount_released"] != "10.0000", "same_trend": m["trend_new"] == m["trend_released"],
               "balance_reads_its_account_only": m["reads_new"] <= 3 * of_account + 20,
               "released_balance_read_20_times_as_much": m["reads_released"] >= 20 * m["reads_new"],
               "trend_calls_per_line": m["calls_new"], "released_trend_called_per_line": m["calls_released"] >= n}
        e = {"same_amount": True, "same_trend": True, "balance_reads_its_account_only": True,
             "released_balance_read_20_times_as_much": True, "trend_calls_per_line": 0, "released_trend_called_per_line": True}
        try:
            R.compare(e, act, list(e))
        except R.Mismatch as x:
            raise R.Mismatch(f"{x}; measured {m}, lines of the account {of_account}") from None
        return {"expected": e, "actual": act, "negative": {"measured": {**m, "journals": n, "lines_of_the_account": of_account}},
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


TABLES = ("select count(*), count(*) filter (where c.reltuples >= 0), count(*) filter (where c.reloptions::text like '%%autovacuum_analyze_threshold=5%%') "
          "from pg_class c join pg_namespace n on n.oid = c.relnamespace where c.relkind = 'r' and n.nspname ~ '^bnx(_|$)' "
          "and c.relowner = 'bnx_definer'::regrole")


@R.case("AT-BR-S41", "statistics", FIX)
def s41_statistics(server, fx, exp):
    db = "bnx_br_s41st_" + uuid.uuid4().hex[:8]
    H = W12B.household_on(server, db, W12B.chain_upto("9094"))
    try:
        W12B.bank(H, "Synthetic chequing", "400.00")
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
            n0, _, low0 = cx.execute(TABLES).fetchone()
            never0 = cx.execute("select reltuples from pg_class where oid = 'bnx.account_currency'::regclass").fetchone()[0] < 0
            cx.execute("alter table bnx.document set (autovacuum_analyze_threshold = 77)")            # the operator's own setting
        books = W12B.projections(H)
        out = h.migrate(server, db).stdout.splitlines()
        H.owner = H.login("g-owner")
        act = {"before": [low0, never0], "runner": [x for x in out if "statistics" in x],
               "books_unchanged": W12B.projections(H) == books}
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
            n1, analyzed, low = cx.execute(TABLES).fetchone()
            act["tables"] = [n1 >= n0, n1 - analyzed, n1 - low]
            own = lambda t: cx.execute("select reloptions::text from pg_class where oid = %s::regclass", (t,)).fetchone()[0]      # noqa: E731
            act["own_setting"] = own("bnx.document")
            cx.execute("set role bnx_definer")
            cx.execute("create table bnx.synthetic_later_table(id int)")
            r = cx.execute("select bnx.refresh_statistics()").fetchone()[0]
            act["later_table"] = [own("bnx.synthetic_later_table"), r["thresholds_set"], r["analyzed"] == n1 + 1]
            cx.rollback()
        act["roles"] = {}
        for role in EXPOSED:
            with psycopg.connect(h.dsn(server, "postgres", db), autocommit=True) as cx:
                cx.execute(f"set role {role}")
                try:
                    cx.execute("select bnx.refresh_statistics()")
                    act["roles"][role] = "ALLOWED"
                except psycopg.errors.InsufficientPrivilege:
                    act["roles"][role] = "refused"
        head = R.schema_version(server, db)
        with psycopg.connect(h.dsn(server, "postgres", db)) as cx:
            cx.execute("create or replace function bnx.refresh_statistics() returns jsonb language plpgsql security definer "
                       "set search_path = pg_catalog, pg_temp as $$ begin raise exception 'synthetic failure'; end $$")
        r = h.migrate(server, db, check=False)
        act["failure"] = [r.returncode, [x for x in r.stdout.splitlines() if "statistics" in x], R.schema_version(server, db) == head]
        e = {"before": [0, True], "runner": ["statistics REFRESHED"], "books_unchanged": True, "tables": [True, 0, 1],
             "own_setting": "{autovacuum_analyze_threshold=77}", "later_table": ["{autovacuum_analyze_threshold=5}", 1, True],
             "roles": {x: "refused" for x in EXPOSED},
             "failure": [0, ["WARN statistics FAILED: RaiseException: synthetic failure"], True]}
        R.compare(e, act, list(e))
        return {"expected": e, "actual": act, "negative": {"tables": n1}, "db": db, "schema_version": head}
    finally:
        H.close()
