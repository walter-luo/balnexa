# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP1 cases: account identity (BR-ACC-2, BR-ACC-3; finding V4-03; migration 9061). Expected outcomes come from
br_oracle.resolve over the committed fixture S07_identity.json; the system answers through q_account_resolve,
cmd_record_account_reference and cmd_propose_account_from_statement only."""
import json
import re
import uuid

import run_br_acceptance as R
import run_s4_core2 as C2
import run_s4_core25 as C25
import br_oracle as O

FX = "S07_identity.json"
GRANTS = "select count(*) from bnx.account_grant g join bnx.account a on a.id = g.account_id where a.label in ('Synthetic R1','Synthetic R2')"
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")


def world(server, fx):
    db = "bnx_br_" + uuid.uuid4().hex[:8]
    H = C2.active_household(server, db)
    H.br_db = db
    return populate(H, fx)


def populate(H, fx):
    """the fixture's accounts and their later references in an existing household"""
    H.names, H.acc_ids = {}, {}
    for name, a in sorted(fx["accounts"].items()):
        body = dict(kind=a["kind"], label=f"Synthetic {name}", currencies=a["currencies"])
        if a["institution"]:
            body.update(H.inst(a["institution"]))
        if a.get("masked"):
            body["masked_display"] = a["masked"]
        if a.get("managed_reference"):
            body["managed_reference"] = a["managed_reference"]
        r = H.cmd(H.owner, "create_account", **body)
        H.acc_ids[name] = r["account_id"]
        for ac in r["account_currencies"]:
            H.names[ac["account_currency_id"]] = name
    for name, a in sorted(fx["accounts"].items()):
        for ev in a.get("later", []):
            H.cmd(H.owner, "record_account_reference", account_id=H.acc_ids[name], kind=ev["kind"], account_last4=ev["last4"],
                  reason="synthetic reissue")
    return H


def ask(H, cred, fx, q):
    body = {"currency": q["currency"]}
    if q.get("institution"):
        body["institution_id"] = H.inst(q["institution"])["institution_id"]
    if "last4" in q:
        body["account_last4"] = q["last4"]
    if "managed_reference" in q:
        body["managed_reference"] = q["managed_reference"]
    r = H.q(cred, "account_resolve", **body)
    return r, (r["status"], H.names.get(r.get("account_currency_id")))


def run_queries(H, fx, prefix, cred=None):
    exp, act, raw = {}, {}, {}
    for k, q in sorted(fx["queries"].items()):
        if not k.startswith(prefix):
            continue
        r, got = ask(H, cred or H.owner, fx, q)
        exp[k], act[k], raw[k] = list(O.resolve(fx, q)), list(got), r
    return exp, act, raw


def count(H, sql, p=None):
    with H.definer() as cx:
        return cx.execute(sql, p).fetchone()[0]


def finish(H, server, exp, act, neg_exp, neg_act):
    keys = sorted(exp)
    R.compare({k: exp[k] for k in keys}, {k: act[k] for k in keys}, keys)
    R.compare(neg_exp, neg_act, sorted(neg_exp))
    return {"expected": exp, "actual": act, "negative": {"expected": neg_exp, "actual": neg_act}, "db": H.br_db,
            "schema_version": R.schema_version(server, H.br_db)}


def no_ids_leak(raw, H, names):
    """An ambiguous or restricted answer names no account: no uuid of the candidate accounts appears in it."""
    ids = {ac for ac, n in H.names.items() if n in names} | {H.acc_ids[n] for n in names}
    found = set(UUID.findall(json.dumps(raw)))
    return sorted(found & ids)


@R.case("AT-BR-S07a", "different_institutions_and_second_currency", FX)
def s07a(server, fx, _):
    H = world(server, fx)
    try:
        exp, act, _ = run_queries(H, fx, "S07a")
        # the logical account P keeps one id across its two currencies
        p_ids = {ac for ac, n in H.names.items() if n == "P"}
        acct_of = {count(H, "select account_id::text from bnx.account_currency where id = %s", (x,)) for x in p_ids}
        neg_e = {"P_currencies": 2, "P_logical_ids": 1, "accounts_created_by_queries": 0}
        before = len(fx["accounts"])
        neg_a = {"P_currencies": len(p_ids), "P_logical_ids": len(acct_of),
                 "accounts_created_by_queries": count(H, "select count(*) from bnx.account") - before}
        return finish(H, server, exp, act, neg_e, neg_a)
    finally:
        H.close()


@R.case("AT-BR-S07b", "shared_tail_and_reissues", FX)
def s07b(server, fx, _):
    H = world(server, fx)
    try:
        grants0 = count(H, GRANTS)
        exp, act, raw = run_queries(H, fx, "S07b")
        ask(H, H.owner, fx, fx["queries"]["S07b_shared"])                     # repeat: still one open exception
        inst = H.inst("Synthetic Bank Three")["institution_id"]
        props = []
        for holders in (["Synthetic Holder A"], ["Synthetic Holder B"]):       # holder is not part of the key
            try:
                H.cmd(H.owner, "propose_account_from_statement", institution_id=inst, kind="credit_card", account_last4="5678",
                      currency="CAD", holder_names=holders)
                props.append("PROPOSED")
            except Exception as e:  # noqa: BLE001 - the error code is the observation
                props.append("ACCOUNT_EXISTS" if "ACCOUNT_EXISTS" in str(e) else f"other: {e}")
        # an AI connection consented to R1 only: ambiguity is still reported, with no ids
        _, B = C25.ai(H, [ac for ac, n in H.names.items() if n == "R1"])
        r_ai, got_ai = ask(H, B, fx, fx["queries"]["S07b_shared"])
        neg_e = {"open_exceptions": 1, "proposals_for_shared_tail": ["ACCOUNT_EXISTS", "ACCOUNT_EXISTS"], "ai_status": "AMBIGUOUS",
                 "ids_disclosed": [], "grants_added": 0, "accounts": len(fx["accounts"])}
        neg_a = {"open_exceptions": count(H, "select count(*) from bnx.account_identity_exception where state = 'OPEN' and reference = '5678'"),
                 "proposals_for_shared_tail": props, "ai_status": got_ai[0],
                 "ids_disclosed": no_ids_leak([raw["S07b_shared"], r_ai], H, ["R1", "R2"]),
                 "grants_added": count(H, GRANTS) - grants0,
                 "accounts": count(H, "select count(*) from bnx.account")}
        return finish(H, server, exp, act, neg_e, neg_a)
    finally:
        H.close()


@R.case("AT-BR-S07c", "unregistered_account", FX)
def s07c(server, fx, _):
    H = world(server, fx)
    try:
        exp, act, _ = run_queries(H, fx, "S07c")
        inst = H.inst("Synthetic Bank One")["institution_id"]
        p1 = H.cmd(H.owner, "propose_account_from_statement", institution_id=inst, kind="bank_deposit", account_last4="9876", currency="CAD")
        p2 = H.cmd(H.owner, "propose_account_from_statement", institution_id=inst, kind="bank_deposit", account_last4="9876", currency="CAD")
        bad = []
        for l4 in ("ABCD", "12345", "123"):
            try:
                H.cmd(H.owner, "propose_account_from_statement", institution_id=inst, kind="bank_deposit", account_last4=l4, currency="CAD")
                bad.append(f"{l4}: accepted")
            except Exception as e:  # noqa: BLE001
                bad.append(f"{l4}: {'VALIDATION_FAILED' if 'VALIDATION_FAILED' in str(e) else e}")
        # approved institution alias in both languages: the same institution is found by its English and Chinese names
        name_en, name_zh = H.definer().execute("select name_en, name_zh from bnx.institution where status = 'ACTIVE_SEED' and name_zh is not null "
                                               "and name_zh <> name_en order by code limit 1").fetchone()
        ids = []
        for t, lang in ((name_en, "en"), (name_zh, "zh")):
            ids.append(sorted(i["institution_id"] for i in H.q(H.owner, "institutions_search", text=t, lang=lang)["institutions"]))
        neg_e = {"same_proposal_on_repeat": True, "second_is_existing": True, "accounts": len(fx["accounts"]), "journals": 0,
                 "invalid_tails": ["ABCD: VALIDATION_FAILED", "12345: VALIDATION_FAILED", "123: VALIDATION_FAILED"],
                 "bilingual_alias_same_institution": True}
        neg_a = {"same_proposal_on_repeat": p1["proposal_id"] == p2["proposal_id"], "second_is_existing": p2.get("existing"),
                 "accounts": count(H, "select count(*) from bnx.account"),
                 "journals": count(H, "select count(*) from bnx.journal_entry where economic_type <> 'opening_balance'"),
                 "invalid_tails": bad, "bilingual_alias_same_institution": bool(ids[0]) and bool(set(ids[0]) & set(ids[1]))}
        return finish(H, server, exp, act, neg_e, neg_a)
    finally:
        H.close()


@R.case("AT-BR-S07d", "cash_managed_reference", FX)
def s07d(server, fx, _):
    H = world(server, fx)
    try:
        exp, act, raw = run_queries(H, fx, "S07d")
        neg_e = {"invented_tail_events": 0, "ids_disclosed_on_collision": []}
        neg_a = {"invented_tail_events": count(H, "select count(*) from bnx.account_reference_event r join bnx.account a on a.id = r.account_id "
                                                 "where a.kind = 'cash' and r.last4 is not null"),
                 "ids_disclosed_on_collision": no_ids_leak(raw["S07d_colliding"], H, ["K1", "K2"])}
        return finish(H, server, exp, act, neg_e, neg_a)
    finally:
        H.close()
