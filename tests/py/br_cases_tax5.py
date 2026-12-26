# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""BR-TAX-5 cases (AT-BR-S39): tax tags of categories and tagged spending per year and taxpayer in the annual tax summary
(RP-17), migration 9093. Expected values come only from tests/oracle/br_oracle.py, which replays the fixture's timeline."""
import json
import uuid
from decimal import Decimal

import psycopg

import harness as h
import run_br_acceptance as R
import br_cases_wp2 as W2
import br_cases_wp6 as W6
import br_cases_wp9 as W9
import br_cases_wp12b as W12B
import run_s4_core1 as C1
import run_s4_core2 as C2

MAX_V = 9223372036854775807


class TagWorld(W9.World19):
    """The S39 household: parties, institutions, accounts and both currencies' built-in categories; the fixture's timeline is
    applied step by step through the app's own commands (World19 gives the report, drill and grant helpers)."""

    def __init__(self, server, fx, db=None, H=None):
        self.fx, self.T = fx, fx["tax_tags"]
        db = db or (H.db if H else None) or "bnx_br_" + uuid.uuid4().hex[:8]
        H = self.H = H or C2.active_household(server, db, C2.ALL_YES)
        H.br_db, H.acs, H.cats = db, {}, {}
        for name, spec in sorted(fx["institutions"].items()):
            H.inst(name, jurisdiction=spec["jurisdiction"], kind=spec["kind"])
        for name, spec in sorted(fx["accounts"].items()):
            r = H.cmd(H.owner, "create_account", kind=spec["kind"], **H.inst(spec["institution"]), label=f"Synthetic {name}",
                      currencies=[spec["currency"]])
            H.acs[name] = dict(r["account_currencies"][0], kind=spec["kind"])
        self.names, self.items, self.party, self.versions, self.explains = {}, {}, {}, {}, {}
        self.installed = {}
        with H.definer() as cx:
            self.acc_id = {n: str(cx.execute("select account_id from bnx.account_currency where id = %s",
                                             (a["account_currency_id"],)).fetchone()[0]) for n, a in H.acs.items()}
            for cur in sorted({a["currency"] for a in fx["accounts"].values()}):
                self.installed[cur] = cx.execute("select bnx.install_default_categories(%s)", (cur,)).fetchone()[0]
            self.inst_id = {n: str(i) for n, i in cx.execute("select name_en, id from bnx.institution").fetchall()}
            cx.commit()
        self.read_categories()
        for n, p in sorted(fx["parties"].items()):
            self.party[n] = H.cmd(H.owner, "create_party", kind=p["kind"], display_name=p["display_name"])["party_id"]

    def read_categories(self):
        r = self.H.q(self.H.owner, "ledger_accounts")
        self.H.cats = {(c["kind"], c["name_en"], c["currency"]): c["ledger_account_id"] for c in r["categories"]}
        return r

    def lines(self, lines, cur):
        return [W2.line(self.H, self.H.acs[x["account"]]["ledger_account_id"] if "account" in x else self.H.cats[("expense", x["category"], cur)],
                        cur, x["amount"]) for x in lines]

    def cur_of(self, lines):
        return next(self.H.acs[x["account"]]["currency"] for x in lines if "account" in x)

    def tag(self, cat, cur, tag, cred=None):
        return self.H.cmd(cred or self.H.owner, "set_category_tax_tag", category_id=self.H.cats[("expense", cat, cur)], tax_tag=tag)

    def assign(self, journal, party, cred=None):
        return self.H.cmd(cred or self.H.owner, "set_transaction_taxpayer", journal_id=self.names[journal],
                          taxpayer_party_id=self.party[party] if party else None)

    def step(self, s):
        H, d = self.H, s["do"]
        if d == "opening":
            r = H.cmd(H.owner, "set_opening", account_currency_id=H.acs[s["account"]]["account_currency_id"], anchor_date=s["date"], amount=s["amount"])
        elif d == "post":
            r = W2.post(H, s["economic_type"], s["date"], self.lines(s["lines"], self.cur_of(s["lines"])), f"Synthetic {s['name']}")
            self.names[s["name"]] = r["journal_id"]
        elif d == "unresolved":
            r = H.cmd(H.owner, "open_unresolved", account_currency_id=H.acs[s["account"]]["account_currency_id"],
                      amount=f"{-Decimal(s['amount']):.2f}", transaction_date=s["date"], description=f"Synthetic {s['name']}")
            self.items[s["item"]] = (r["clearing_item_id"], H.acs[s["account"]]["currency"])
        elif d == "resolve":
            item, cur = self.items[s["item"]]
            r = H.cmd(H.owner, "resolve_unresolved", clearing_item_id=item, amount=s["amount"], transaction_date=s["date"],
                      description=f"Synthetic {s['name']}", ledger_account_id=H.cats[("expense", s["category"], cur)])
            self.names[s["name"]] = r["journal_id"]
            self.explains[s["name"]] = item
        elif d == "undo":
            r = H.cmd(H.owner, "reverse_unresolved_resolution", clearing_item_id=self.explains[s["journal"]],
                      journal_id=self.names[s["journal"]], reason="synthetic undo")
            self.names[s["reversal"]] = r["reversal_journal_id"]
        elif d == "correct":
            r = H.cmd(H.owner, "correct_transaction", journal_id=self.names[s["journal"]], reason="synthetic correction",
                      replacement={"transaction_date": s["date"], "description": f"Synthetic {s['replacement']}",
                                   "lines": self.lines(s["lines"], self.cur_of(s["lines"]))})
            self.names[s["reversal"]], self.names[s["replacement"]] = r["reversal_journal_id"], r["replacement_journal_id"]
        elif d == "assign":
            r = self.assign(s["journal"], s["party"])
        elif d == "tag":
            r = self.tag(s["category"], s["currency"], s["tag"])
        elif d == "ownership":
            r = H.cmd(H.owner, "record_ownership", account_id=self.acc_id[s["account"]], evidence_kind="document",
                      events=[dict({"party_id": self.party[e["party"]], "kind": e["kind"], "event": e["event"], "effective_from": e["from"]},
                                   **({"share": e["share"]} if e["event"] == "set" else {})) for e in s["events"]])
        else:
            raise R.Mismatch(f"S39 step {d} has no mapping")
        if d in ("assign", "tag") and r["changed"] is not True:
            raise R.Mismatch(f"S39 step {s} changed nothing")
        return r

    def version(self):
        with self.H.definer() as cx:
            return cx.execute("select version from bnx.ledger_state").fetchone()[0]

    def params(self, run):
        return dict(tax_year=run["year"], taxpayer_party_id=self.party[run["taxpayer"]], lang=run.get("lang", "en"),
                    **W9._flt_q(self, run.get("filters", {})))

    def project(self, r):
        """RP-17's tagged spending in the oracle's terms."""
        jn = {v: k for k, v in self.names.items()}
        en = {v: k[1] for k, v in self.H.cats.items()}
        rows = {}
        for x in r["rows"]:
            if x["row_kind"] == "tagged_spending":
                k = f"{x['tax_tag']}|{en[x['category_id']]}|{x['currency']}|{x['assignment_state']}"
                if k in rows:
                    raise R.Mismatch(f"RP-17 row twice: {k}")
                rows[k] = {"amount": x["amount"], "count": x["transaction_count"], "label": x["category"],
                           "journals": sorted(jn.get(j, j) for j in x["drill"]["journals"])}
        return {"rows": rows, "totals": [[t["tax_tag"], t["currency"], t["amount"], t["unassigned_amount"]] for t in r["totals"]["tagged_spending"]],
                "unassigned_flag": "TAG_TAXPAYER_UNASSIGNED" in r["completeness"]["flags"]}

    def persons(self, names):
        """the person and basis the database gives every journal at the head"""
        pn = {v: k for k, v in self.party.items()}
        with self.H.definer() as cx:
            out = {}
            for n in names:
                p, b = cx.execute("select party_id::text, basis from bnx.journal_taxpayer_at(%s, %s)", (self.names[n], MAX_V)).fetchone()
                out[n] = [pn.get(p), b]
        return out


def play(server, fx, exp, each=None, W=None):
    """The whole timeline on a fresh household: every run asked at every checkpoint, then again at the end at the checkpoint's
    ledger version. -> (world, {key: projection}, credentials)"""
    want = exp["tax_tags"]
    W = W or TagWorld(server, fx)
    H, act = W.H, {}
    W.member_sees(fx["tax_tags"]["viewers"]["member"])
    creds = {"owner": H.owner, "member": H.member}
    _, creds["ai"] = W6.tax_ai(H, [H.acs[n]["account_currency_id"] for n in fx["tax_tags"]["viewers"]["ai"]], [W.party["P1"]])
    for s in fx["tax_tags"]["timeline"]:
        W.step(s)
        cp = s.get("checkpoint")
        if cp:
            W.versions[cp] = W.version()
            for n, run in fx["tax_tags"]["runs"].items():
                act[f"{cp}.{n}"] = W.project(W.report(creds[run["viewer"]], "RP-17", **W.params(run)))
            for j, p in W.persons(want["checkpoints"][cp]["persons"]).items():
                act[f"{cp}.person.{j}"] = p
    for cp, v in W.versions.items():
        for n, run in fx["tax_tags"]["runs"].items():
            act[f"{cp}.{n}.replayed"] = W.project(W.report(creds[run["viewer"]], "RP-17", ledger_version=v, **W.params(run)))
    return W, act, creds


def expected_play(exp):
    e = {}
    for cp, x in exp["tax_tags"]["checkpoints"].items():
        for n, r in x["runs"].items():
            e[f"{cp}.{n}"] = e[f"{cp}.{n}.replayed"] = r
        for j, p in x["persons"].items():
            e[f"{cp}.person.{j}"] = p
    return e


def _differs(e, a):
    return [k for k in sorted(set(e) | set(a)) if W9._js(e.get(k)) != W9._js(a.get(k))]


def _result(server, W, e, a, neg, bad):
    d = _differs(e, a)
    if d or bad:
        raise R.Mismatch("; ".join(bad + [f"{k}: expected {W9._js(e.get(k))} actual {W9._js(a.get(k))}" for k in d[:8]]) + (f" (+{len(d) - 8} more)" if len(d) > 8 else ""))
    return {"expected": {"checks": len(e)}, "actual": {"checks": len(a), "mismatches": 0}, "negative": neg, "db": W.H.br_db,
            "schema_version": R.schema_version(server, W.H.br_db)}


@R.case("AT-BR-S39", "tagged_spending", "S39_tax_tags.json")
def s39(server, fx, exp):
    """Tagged spending of RP-17 at eight checkpoints of one household (sole, joint, organization's, unowned and later-owned
    accounts, a card refund, a split purchase, two currencies, Unresolved Funds explained, persons assigned, corrected and
    withdrawn, tags changed and removed, an owner changed), for two persons, three years, filters, a member, an AI connection
    and both languages, each asked again at its ledger version; drill-down; refusals; the CRA group off; saved reports."""
    W, act, creds = play(server, fx, exp)
    H, T, neg, bad = W.H, fx["tax_tags"], {}, []
    try:
        e = expected_play(exp)
        jn = {v: k for k, v in W.names.items()}

        def same(name, got, want):
            neg[name] = got
            if got != want:
                bad.append(f"{name}: {got}, expected {want}")

        # drill-down: exactly the journals of the row, the reader's grants still bound it
        for n in ("P1_2026", "P2_2026", "P1_2025"):
            q = W.params(T["runs"][n])
            y = q.pop("tax_year")
            for x in W.report(H.owner, "RP-17", tax_year=y, **q)["rows"]:
                if x["row_kind"] == "tagged_spending":
                    k = f"drill.{n}.{x['key']}"
                    dr = W.drill(H.owner, x["drill"], date_to=f"{y}-12-31", **q)
                    act[k] = sorted(jn[j["journal_id"]] for j in dr["journals"])
                    e[k] = sorted(jn[j] for j in x["drill"]["journals"])
                    if n == "P1_2026" and x["tax_tag"] == "housing_cost":
                        bad.append("Rent still under its old tag")
        dm = W.drill(H.member, {"journals": [W.names["T01"], W.names["T02"]], "any_taxpayer": True}, date_to="2026-12-31")
        same("a member drills only into granted accounts", [jn[x["journal_id"]] for x in dm["journals"]], ["T01"])

        # what the app shows about a transaction; the persons to choose from are persons only
        q1 = H.q(H.owner, "transaction_taxpayer", journal_id=W.names["T11"])
        act["query.T11"] = [q1["taxpayer_name"], q1["assignment_basis"], q1["tax_tags"], [p["display_name"] for p in q1["taxpayers"]]]
        e["query.T11"] = ["Synthetic Holder One", "account_owner", ["medical"], ["Member B", "Owner A", "Synthetic Holder One", "Synthetic Holder Two"]]   # not the organization
        q2 = H.q(H.owner, "transaction_taxpayer", journal_id=W.names["T16"])
        act["query.T16"] = [q2["taxpayer_name"], q2["taxpayer_party_id"], q2["assignment_basis"]]
        e["query.T16"] = [None, None, "unassigned"]

        # refusals; none of them records anything
        v0 = W.version()
        cat, inc = H.cats[("expense", "Pharmacy", "CAD")], H.cats[("income", "Salary", "CAD")]
        tagc = lambda cred=None, **k: H.cmd(cred or H.owner, "set_category_tax_tag", **k)                     # noqa: E731
        who = lambda cred=None, **k: H.cmd(cred or H.owner, "set_transaction_taxpayer", **k)                 # noqa: E731
        p1 = W.party["P1"]
        refused = [
            ("unknown tag", "VALIDATION_FAILED", tagc, dict(category_id=cat, tax_tag="lottery")),
            ("tag not given", "VALIDATION_FAILED", tagc, dict(category_id=cat)),
            ("income category", "VALIDATION_FAILED", tagc, dict(category_id=inc, tax_tag="medical")),
            ("an account is no category", "VALIDATION_FAILED", tagc, dict(category_id=H.acs["A"]["ledger_account_id"], tax_tag="medical")),
            ("malformed category", "VALIDATION_FAILED", tagc, dict(category_id="x", tax_tag="medical")),
            ("AI connection tags a category", "FORBIDDEN_CHANNEL", tagc, dict(cred=creds["ai"], category_id=cat, tax_tag="medical")),
            ("organization as taxpayer", "VALIDATION_FAILED", who, dict(journal_id=W.names["T07"], taxpayer_party_id=W.party["ORG"])),
            ("unknown taxpayer", "VALIDATION_FAILED", who, dict(journal_id=W.names["T07"], taxpayer_party_id=str(uuid.uuid4()))),
            ("taxpayer not given", "VALIDATION_FAILED", who, dict(journal_id=W.names["T07"])),
            ("unknown transaction", "NOT_AVAILABLE", who, dict(journal_id=str(uuid.uuid4()), taxpayer_party_id=p1)),
            ("corrected transaction", "ALREADY_CORRECTED", who, dict(journal_id=W.names["T02"], taxpayer_party_id=p1)),
            ("reversal", "VALIDATION_FAILED", who, dict(journal_id=W.names["T02r"], taxpayer_party_id=p1)),
            ("member without the grant to post", "NOT_POSTABLE", who, dict(cred=H.member, journal_id=W.names["T01"], taxpayer_party_id=p1)),
            ("member without the grant to see", "NOT_AVAILABLE", who, dict(cred=H.member, journal_id=W.names["T02n"], taxpayer_party_id=p1)),
            ("AI connection assigns a person", "FORBIDDEN_CHANNEL", who, dict(cred=creds["ai"], journal_id=W.names["T07"], taxpayer_party_id=p1)),
        ]
        for name, code, fn, kw in refused:
            neg[name] = C1.expect_err(fn, code, **kw)
        neg["AI connection asks for whom a transaction counts"] = C1.expect_err(H.q, "FORBIDDEN_CHANNEL", creds["ai"], "transaction_taxpayer", journal_id=W.names["T01"])
        neg["member asks about a transaction outside the grants"] = C1.expect_err(H.q, "NOT_AVAILABLE", H.member, "transaction_taxpayer", journal_id=W.names["T02n"])
        neg["AI connection reads a person not consented"] = C1.expect_err(W.report, "", creds["ai"], "RP-17", tax_year=2026, taxpayer_party_id=W.party["P2"])
        same("the same tag again changes nothing", tagc(category_id=cat, tax_tag="medical")["changed"], False)
        same("the same person again changes nothing", who(journal_id=W.names["T01"], taxpayer_party_id=W.party["P2"])["changed"], False)
        same("no person where none is assigned changes nothing", who(journal_id=W.names["T11"], taxpayer_party_id=None)["changed"], False)
        same("ledger version after refusals and repeats", W.version(), v0)
        with H.definer() as cx:
            for t in ("tax_tag", "category_tax_tag_event", "journal_taxpayer_event"):
                try:
                    cx.execute(f"delete from bnx.{t}")
                    bad.append(f"{t} allows delete")
                except psycopg.Error as x:
                    neg[f"{t} is append-only"] = x.diag.message_primary
                cx.rollback()

        # the CRA group off: nothing of it shows or works; on again: the same figures
        H.cmd(H.owner, "set_cra_features", tax_package=False)
        for name, fn, kw in (("tag", tagc, dict(category_id=cat, tax_tag="other")), ("person", who, dict(journal_id=W.names["T07"], taxpayer_party_id=p1))):
            neg[f"CRA group off: {name}"] = C1.expect_err(fn, "SCOPE_DISABLED", **kw)
        neg["CRA group off: query"] = C1.expect_err(H.q, "SCOPE_DISABLED", H.owner, "transaction_taxpayer", journal_id=W.names["T07"])
        off = H.q(H.owner, "ledger_accounts")
        same("CRA group off: the category list shows no tag", ["tax_tags" in off, any("tax_tag" in c for c in off["categories"])], [False, False])
        H.cmd(H.owner, "set_cra_features", tax_package=True)
        for n in ("P1_2026", "P2_2026"):
            act[f"group_on_again.{n}"] = W.project(W.report(H.owner, "RP-17", **W.params(T["runs"][n])))
            e[f"group_on_again.{n}"] = exp["tax_tags"]["checkpoints"]["owner_changed"]["runs"][n]

        # saved reports: the reasons are exactly the oracle's, the stored result stays, and a recompute gives the same bytes
        for x in T["saved_reports"]:
            if "before" in x:
                W.step(x["before"])
            s = H.cmd(H.owner, "create_report_snapshot", report_code="RP-17", params={"tax_year": x["year"], "taxpayer_party_id": W.party[x["taxpayer"]]})
            st0 = H.q(H.owner, "snapshot_status", snapshot_id=s["snapshot_id"])
            W.step(x["change"])
            st = H.q(H.owner, "snapshot_status", snapshot_id=s["snapshot_id"])
            rp = H.q(H.owner, "replay_snapshot", snapshot_id=s["snapshot_id"], recompute=True)
            act[f"saved.{x['name']}"] = [st0["status"], st["status"], sorted(st.get("reasons") or []), rp["result"] == s["result"], rp["recompute_matches"]]
            r = exp["tax_tags"]["saved_reports"][x["name"]]
            e[f"saved.{x['name']}"] = ["CURRENT", "STALE" if r else "CURRENT", sorted(r), True, True]
        return _result(server, W, e, act, neg, bad)
    finally:
        W.close()


def tag_list(r):
    """the category list's tags: {"name|currency": tag} of every expense category, and the closed list"""
    return ({f"{c['name_en']}|{c['currency']}": c["tax_tag"] for c in r["categories"] if c["kind"] == "expense"},
            [[t["tax_tag"], t["name_en"], t["name_zh"]] for t in r["tax_tags"]], [c["name_en"] for c in r["categories"] if c["kind"] == "income" and "tax_tag" in c])


@R.case("AT-BR-S39", "clean_install", "S39_tax_tags.json")
def s39_clean(server, fx, exp):
    """A new household: the built-in categories of each currency carry exactly the default tags, every other expense category
    none, an income category has no tag field; installing the categories again tags nothing and leaves the Owner's own choices,
    "no tag" included."""
    want = exp["tax_tags"]
    W = TagWorld(server, fx)
    H = W.H
    try:
        curs = sorted({a["currency"] for a in fx["accounts"].values()})
        got, tags, inc = tag_list(W.read_categories())
        e = {"tags": want["tags"], "income_with_tag": [], "defaults": {f"{n}|{c}": t for n, t in want["default_tags"].items() for c in curs},
             "installed": {c: len(want["default_tags"]) for c in curs}}
        act = {"tags": tags, "income_with_tag": inc, "defaults": {k: v for k, v in got.items() if v is not None},
               "installed": {c: r["tagged"] for c, r in W.installed.items()}}
        W.tag("Rent", "CAD", None)
        W.tag("Charity", "CAD", "other")
        with H.definer() as cx:
            again = [cx.execute("select bnx.install_default_categories(%s)", (c,)).fetchone()[0] for c in curs]
            cx.commit()
        got2, _, _ = tag_list(W.read_categories())
        act["again"] = [[r["added"], r["tagged"]] for r in again]
        e["again"] = [[0, 0] for _ in curs]
        act["owner_choice_kept"] = {k: v for k, v in got2.items() if v is not None}
        e["owner_choice_kept"] = {k: v for k, v in dict(e["defaults"], **{"Charity|CAD": "other"}).items() if k != "Rent|CAD"}
        return _result(server, W, e, act, {"untagged expense categories": sum(v is None for v in got.values())}, [])
    finally:
        W.close()


def books(H):
    """-> (every journal with its lines, the balances and net worth without their ledger version; the ledger version)"""
    noversion = C1.FP_SQL.replace("(select version::text from bnx.ledger_state)", "'-'")
    assert noversion != C1.FP_SQL
    strip = lambda o: {k: strip(v) for k, v in o.items() if k != "ledger_version"} if isinstance(o, dict) else \
        [strip(x) for x in o] if isinstance(o, list) else o                                                   # noqa: E731
    p = W12B.projections(H)
    return (W12B.definer_one(H, noversion)[0], strip(p["f1"]), strip(p["rp01"])), W12B.definer_one(H, "select version from bnx.ledger_state")[0]


@R.case("AT-BR-S39", "upgrade_9089", "S39_tax_tags.json")
def s39_upgrade(server, fx, exp):
    """A household populated on the chain of the released V2.0-R02 (9089), with a saved annual tax summary, upgraded to the
    head: the built-in categories get their default tags once, a member's own category none; balances and transactions are
    unchanged (the tags take one ledger version) and the audit chain verifies (0 = no broken record); the saved version-1
    report shows its stored result, recomputes to the same bytes and says that the definition changed; the spending posted
    before the upgrade is in the new summary."""
    want = exp["tax_tags"]
    db = "bnx_br_s39up_" + uuid.uuid4().hex[:8]
    H = W12B.household_on(server, db, W12B.chain_upto("9089"))
    try:
        H.br_db = db
        _, ac = W12B.bank(H, "Synthetic chequing", "400.00")
        with H.definer() as cx:
            acc = str(cx.execute("select account_id from bnx.account_currency where id = %s", (ac["account_currency_id"],)).fetchone()[0])
            cx.execute("select bnx.install_default_categories('CAD')")
            cx.commit()
        own_cat = H.cmd(H.owner, "create_category", kind="expense", currency="CAD", name_en="Synthetic clinic")["ledger_account_id"]
        cats = {c["name_en"]: c["ledger_account_id"] for c in H.q(H.owner, "ledger_accounts")["categories"] if c["kind"] == "expense"}
        p1 = H.cmd(H.owner, "create_party", kind="person", display_name="Synthetic Holder One")["party_id"]
        H.cmd(H.owner, "record_ownership", account_id=acc, evidence_kind="document",
              events=[{"party_id": p1, "kind": k, "event": "set", "share": "100", "effective_from": "2026-01-01"} for k in ("legal_owner", "tax_allocation")])
        post = lambda c, amt: H.cmd(H.owner, "post_transaction", economic_type="consumption_expense", transaction_date="2026-05-05",      # noqa: E731
                                    description="Synthetic purchase", lines=W12B.expense_lines(ac, c, amt))["journal_id"]
        j = post(cats["Pharmacy"], "31.00")
        post(own_cat, "9.00")
        prm = {"tax_year": 2026, "taxpayer_party_id": p1}
        s = H.cmd(H.owner, "create_report_snapshot", report_code="RP-17", params=prm)
        before, v0 = books(H)
        out = h.migrate(server, db)
        H.owner = H.login("g-owner")
        after, v1 = books(H)
        got, _, _ = tag_list(H.q(H.owner, "ledger_accounts"))
        rp = H.q(H.owner, "replay_snapshot", snapshot_id=s["snapshot_id"], recompute=True)
        st = H.q(H.owner, "snapshot_status", snapshot_id=s["snapshot_id"])
        rep = H.q(H.owner, "report", report_code="RP-17", **prm)
        s2 = H.cmd(H.owner, "create_report_snapshot", report_code="RP-17", params=prm)
        applied = sorted(set(x.split()[1] for x in out.stdout.splitlines() if x.startswith("apply ")))
        chain = W12B.definer_one(H, "select bnx.audit_verify()")[0]
        act = {"applied": applied, "defaults": {k: v for k, v in got.items() if v is not None},
               "ledger_unchanged": before == after, "versions_used_by_the_default_tags": v1 - v0, "saved_result": [rp["result"] == s["result"], rp["recompute_matches"]],
               "saved_v1_has_tagged_rows": "tagged_spending" in json.dumps(rp["result"]),
               "definition_changed": "DEFINITION_CHANGED" in (st.get("reasons") or []),
               "rows": [[x["tax_tag"], x["category"], x["assignment_state"], x["amount"], x["drill"]["journals"]] for x in rep["rows"] if x["row_kind"] == "tagged_spending"],
               "new_saved_report": H.q(H.owner, "snapshot_status", snapshot_id=s2["snapshot_id"])["status"],
               "audit_chain": chain}
        e = {"applied": W12B.committed_after("9089"), "defaults": {f"{n}|CAD": t for n, t in want["default_tags"].items()},
             "ledger_unchanged": True, "versions_used_by_the_default_tags": 1, "saved_result": [True, True], "saved_v1_has_tagged_rows": False, "definition_changed": True,
             "rows": [["medical", "Pharmacy", "taxpayer", "31.00", [j]]], "new_saved_report": "CURRENT", "audit_chain": 0}
        d = _differs(e, act)
        if d:
            raise R.Mismatch("; ".join(f"{k}: expected {e[k]} actual {act[k]}" for k in d))
        return {"expected": e, "actual": act, "negative": {"a member's own category is not tagged": got["Synthetic clinic|CAD"], "saved v1 report's reasons": st.get("reasons")},
                "db": db, "schema_version": R.schema_version(server, db)}
    finally:
        H.close()


# One rule of 9093 changed at a time (the text replaced occurs exactly once in the function): the timeline must then differ.
PERSON, SPEND, TAG = "bnx.journal_taxpayer_at(uuid,bigint)", "bnx.rpt_tagged_spending(uuid[],uuid[],jsonb,integer,uuid,text,bigint)", "bnx.category_tax_tag_at(uuid,bigint)"
MUTANTS = [
    ("a joint account counts for one of its owners", PERSON, "count(*) = 1 and min(w.share) = 100 and", ""),
    ("an organization may be the person", PERSON, "and bool_and(p.kind = 'person')", ""),
    ("the owner of today, not of the transaction date", PERSON, "bnx.ownership_at(x.acc, td, p_v)", "bnx.ownership_at(x.acc, 'infinity'::date, p_v)"),
    ("one owned account is enough", PERSON, "count(*) = cardinality(accs) and", ""),
    ("two owners of two accounts", PERSON, "count(distinct o.p) = 1 and bool_and(o.sole)", "bool_and(coalesce(o.sole, true))"),
    ("a reversal does not follow its original", PERSON, "if j is not null then base := j; end if;", ""),
    ("a replacement does not inherit the person", PERSON, "where c.replacement_journal_id = j and c.recorded_version <= p_v", "where false"),
    ("a withdrawn person of a replacement falls back to the original's", PERSON, "exit;", "null;"),
    ("explained Unresolved Funds have no account", PERSON, "where ce.resolved_by_journal = base", "where false"),
    ("the reversal of an undone explanation is not shown", "bnx.journal_unresolved_acs(uuid)", "where x.reversal_journal_id = p_j", "where false"),
    ("a later assignment changes an earlier version", PERSON, "t.recorded_version <= p_v order by", "true order by"),
    ("a later tag changes an earlier version", TAG, "e.recorded_version <= p_v", "true"),
    ("another person's spending is shown", SPEND, "where w.party_id is null or w.party_id = p_tp", "where true"),
    ("only accounts with a tax allocation of the person", SPEND, "sc := bnx.rpt_scope(p_vis, p_f, d1, p_v);", "sc := p_sc;"),
    ("a corrected transaction is still counted", SPEND, "where jc.original_journal_id = l.journal_id", "where false"),
    ("a transaction corrected away leaves a row", SPEND, "where g.n > 0 or g.s <> 0", "where true"),
]


@R.case("AT-BR-S39", "mutation", "S39_tax_tags.json")
def s39_mutation(server, fx, exp):
    """Each rule of the attribution and of the summary, changed alone in a fresh database, makes the timeline differ from the
    oracle, so the timeline tests each of them."""
    import br_cases_cr10 as CR10
    e, act = expected_play(exp), {}
    for name, fn, old, new in MUTANTS:
        W = TagWorld(server, fx)
        try:
            CR10._mutate(W.H, fn, old, new)
            try:
                _, got, _ = play(server, fx, exp, W=W)
                d = _differs(e, got)
                act[name] = f"killed: {len(d)} results differ, e.g. {d[0]}" if d else "SURVIVED"
            except (psycopg.Error, R.Mismatch, KeyError, TypeError) as x:
                act[name] = f"killed: {type(x).__name__}"
        finally:
            W.close()
            with psycopg.connect(h.dsn(server, "postgres", "postgres"), autocommit=True) as cx:
                cx.execute(f'drop database if exists "{W.H.br_db}" with (force)')
    survived = [k for k, v in act.items() if v == "SURVIVED"]
    if survived:
        raise R.Mismatch(f"mutants survived: {survived}")
    return {"expected": {k: "killed" for k in act}, "actual": act, "negative": {}}
