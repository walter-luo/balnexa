# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-INT-4 (BR-INT-4, BR-AI-1; V4-06, V4-02): batch confirmation. An AI host submits twelve synthetic statements;
the approver sees one summary, approves the clean set in one decision and decides each exception once. The approval is
bound to the approver and to the exact version of every draft; a change after approval invalidates it, a revoked
approver suspends it, an in-scope write fails the activation closed, and a clean set becomes visible at one ledger
version, never in part. Expected values come only from tests/oracle/br_oracle.py over the committed fixture.

The revocation variant uses the built member grants (an approver who is not the Owner loses can_post). It exercises
built server-side behaviour only; no member feature is added (Owner decision D2, 2026-12-16)."""
from decimal import Decimal
import hashlib
import json
import threading
import time

import psycopg

import harness as h
import run_br_acceptance as R
import run_s4_core1 as C1
import run_s4_core4 as C4
import br_cases_wp2 as W2


def _setup(server, fx, names=None):
    H = W2.world(server, fx)
    for e in fx["events"]:
        W2.apply(H, e)
    a = H.acs[fx["batch"]["account"]]
    H.int4_acid, H.int4_la = a["account_currency_id"], a["ledger_account_id"]
    H.int4_cat = W2.category(H, "expense", "Synthetic statement spending", "CAD")
    H.int4_inc = W2.category(H, "income", "Synthetic statement income", "CAD")
    H.int4_ai = C4.bearer(H, ["finance.read", "finance.draft"], acs=[H.int4_acid])
    H.int4_plans = {}
    for st in fx["batch"]["statements"]:
        if names is None or st["name"] in names:
            H.int4_plans[st["name"]] = submit(H, st)
    return H


def submit(H, st, source=None, supersedes=None):
    lines = []
    for r in st["rows"]:
        x = {"date": r["date"], "amount": r["amount"], "description": r["description"],
             "counter_ledger_account_id": H.int4_inc if Decimal(r["amount"]) > 0 else H.int4_cat}
        if r.get("needs_review"):
            x["needs_review"] = True
        lines.append(x)
    kw = {"supersedes_plan_id": supersedes} if supersedes else {}
    return H.cmd(H.int4_ai, "draft_statement", account_currency_id=H.int4_acid, period_from=st["period_from"],
                 period_to=st["period_to"], opening_balance=st["opening"], closing_balance=st["closing"],
                 sign_convention="asset_positive", source_file_id=source or st["source_file_id"], lines=lines, **kw)


def visible(H, v=None):
    """Balance of the account and its visible non-opening journals at ledger version v (default: now)."""
    with H.definer() as cx:
        if v is None:
            v = cx.execute("select version from bnx.ledger_state").fetchone()[0]
        n = cx.execute("select count(distinct x.journal_id) from bnx.visible_at(%s) x join bnx.journal_entry j on j.id = x.journal_id "
                       "join bnx.journal_line l on l.journal_id = j.id where l.ledger_account_id = %s "
                       "and j.economic_type <> 'opening_balance'", (v, H.int4_la)).fetchone()[0]
    b = H.q(H.owner, "balances", as_of="2025-12-31", ledger_version=v, account_currency_ids=[H.int4_acid])["balances"][0]["amount"]
    return f"{Decimal(b):.2f}", n, v


def set_hash(H, member_id, plans):
    """The binding a client computes for an explicit list of drafts (bnx.plan_set_hash, 9066)."""
    body = ",".join(f"{p['plan_id']}:{p['plan_hash']}:{p['scope_digest']}" for p in sorted(plans, key=lambda p: p["plan_id"]))
    return hashlib.sha256(f"{member_id}|{body}".encode()).hexdigest()


def account_id(H):
    with H.definer() as cx:
        return str(cx.execute("select account_id from bnx.account_currency where id = %s", (H.int4_acid,)).fetchone()[0])


def plan_state(H, pid):
    with H.definer() as cx:
        return cx.execute("select state from bnx.posting_plan where id = %s", (pid,)).fetchone()[0]


def set_state(H, sid):
    with H.definer() as cx:
        return cx.execute("select state from bnx.approval_set where id = %s", (sid,)).fetchone()[0]


def decisions(H, actor_id):
    with H.definer() as cx:
        return dict(cx.execute("select command, count(*) from bnx_audit.audit_event where member_id = %s and command in "
                               "('approve_plan_set', 'approve_plan', 'withdraw_plan') group by command", (actor_id,)).fetchall())


def chunk(H, pid):
    st = [H.worker.call("wrk_post_plan_chunk", pid)]
    while st[-1] == "executing":
        st.append(H.worker.call("wrk_post_plan_chunk", pid))
    if st[-1] == "sealed":
        st.append(H.worker.call("wrk_activate_plan", pid))
    return st[-1]


def approve_set(H, cred, summary=None, key=None):
    s = summary or H.q(cred, "approval_summary", account_currency_id=H.int4_acid)
    return H.cmd(cred, "approve_plan_set", key=key, plan_ids=s["plan_ids"], set_hash=s["set_hash"]), s


@R.case("AT-BR-INT-4", "counted", "INT4_batch.json")
def int4_counted(server, fx, exp):
    """Twelve statements, two exceptions: one summary, one approval of the clean ten, one decision per exception
    (review then approve; reject). The ten become visible together at one version; the retry adds nothing."""
    want = exp["batch"]
    H = _setup(server, fx)
    try:
        P = H.int4_plans
        s = H.q(H.owner, "approval_summary", account_currency_id=H.int4_acid)
        by_id = {p["plan_id"]: n for n, p in P.items()}
        act = {"clean": sorted(by_id[x["plan_id"]] for x in s["clean"]),
               "exceptions": {by_id[x["plan_id"]]: sorted(x["hold_reasons"]) for x in s["exceptions"]},
               "clean_count": s["clean_count"], "exception_count": s["exception_count"]}
        with_held = [p for p in P.values() if p["plan_id"] in s["plan_ids"]] + [P["m05"]]
        if set_hash(H, H.owner_id, [p for p in P.values() if p["plan_id"] in s["plan_ids"]]) != s["set_hash"]:
            raise R.Mismatch("summary set_hash is not the documented binding")
        neg = {"held draft in the set": C1.expect_err(H.cmd, "PLAN_HELD", H.owner, "approve_plan_set",
                                                      plan_ids=[p["plan_id"] for p in with_held],
                                                      set_hash=set_hash(H, H.owner_id, with_held))}
        before = visible(H)
        key = "int-four-set-approval-" + "abcdefgh"
        r, _ = approve_set(H, H.owner, s, key=key)
        replay = H.cmd(H.owner, "approve_plan_set", key=key, plan_ids=s["plan_ids"], set_hash=s["set_hash"])
        neg["replay returns the same set"] = replay["set_id"] == r["set_id"]
        neg["second approval"] = C1.expect_err(H.cmd, "PLAN_NOT_APPROVABLE", H.owner, "approve_plan_set",
                                               plan_ids=s["plan_ids"], set_hash=s["set_hash"])
        neg["single approval of a set draft"] = C1.expect_err(C4.approve, "PLAN_NOT_APPROVABLE", H, H.owner, P["m01"])
        # the worker seals the drafts one by one; nothing is visible until the last one, then everything at once
        partial = []
        clean = [n for n in sorted(P) if P[n]["plan_id"] in s["plan_ids"]]
        for n in clean[:-1]:
            partial.append(chunk(H, P[n]["plan_id"]))
            if visible(H)[:2] != before[:2]:
                raise R.Mismatch(f"partial visibility after sealing {n}")
        last = chunk(H, P[clean[-1]]["plan_id"])
        after = visible(H)
        with H.definer() as cx:
            vers = cx.execute("select count(distinct b.activated_version) from bnx.posting_batch b where b.plan_id = any(%s::uuid[])",
                              ([P[n]["plan_id"] for n in clean],)).fetchone()[0]
        act.update(set_activation_versions=vers, visible_before_set=before[0], balance_after_set=after[0],
                   movements_after_set=after[1])
        if partial != ["set_pending"] * len(partial) or last != "activated":
            raise R.Mismatch(f"activation states {partial} {last}")
        if visible(H, after[2] - 1)[:2] != before[:2]:
            raise R.Mismatch("the version before the set's version must show nothing of it")
        # retry: activation again and the worker item again post nothing
        neg["retry activation"] = H.worker.call("wrk_activate_plan", P[clean[0]]["plan_id"])
        neg["retry chunk"] = H.worker.call("wrk_post_plan_chunk", P[clean[-1]]["plan_id"])
        if visible(H)[:2] != after[:2]:
            raise R.Mismatch("retry changed the ledger")
        # exceptions, one decision each: m05 reviewed (an edit, not a decision) then approved; m12 rejected
        m5 = H.cmd(H.owner, "review_statement_items", plan_id=P["m05"]["plan_id"], plan_hash=P["m05"]["plan_hash"],
                   changes=[{"seq": 2, "reviewed": True}])
        C4.approve(H, H.owner, m5)
        if C4.run_plan(H, m5["plan_id"])[-1] != "activated":
            raise R.Mismatch("m05 did not activate")
        H.cmd(H.owner, "withdraw_plan", plan_id=P["m12"]["plan_id"])
        fin = visible(H)
        d = decisions(H, H.owner_id)
        act.update(decisions={"set_approvals": d.get("approve_plan_set", 0),
                              "exception_decisions": d.get("approve_plan", 0) + d.get("withdraw_plan", 0),
                              "total": sum(d.values())},
                   balance_final=fin[0], movements_final=fin[1])
        keys = sorted(want)
        e_flat = {k: want[k] for k in keys}
        R.compare(e_flat, act, keys)
        return {"expected": e_flat, "actual": act, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


def _bound(server, fx, approver="owner"):
    names = fx["batch"]["binding_statements"]
    H = _setup(server, fx, names)
    cred = H.owner if approver == "owner" else H.member
    r, s = approve_set(H, cred)
    return H, r, s, [H.int4_plans[n]["plan_id"] for n in names]


@R.case("AT-BR-INT-4", "binding", "INT4_batch.json")
def int4_binding(server, fx, exp):
    """Each mutation separately, on a fresh three-statement set: actor, plan and evidence, scope, a race after sealing,
    revocation; and a single exception approved on its own whose scope changes after sealing (F-INT4-1). Every one leaves
    the ledger as it was (no partial visibility); a new approval of the current versions activates them at one version."""
    act, want, neg = {}, {}, {}
    base = exp["batch"]["visible_before_set"]
    st = {x["name"]: x for x in fx["batch"]["statements"]}

    # actor: the set_hash is computed for one approver; another approver or an AI host cannot use it
    H = _setup(server, fx, fx["batch"]["binding_statements"])
    try:
        H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=account_id(H), can_view=True, can_post=True)
        s = H.q(H.owner, "approval_summary", account_currency_id=H.int4_acid)
        act["actor.other_member"] = C1.expect_err(H.cmd, "PLAN_DIGEST_MISMATCH", H.member, "approve_plan_set",
                                                  plan_ids=s["plan_ids"], set_hash=s["set_hash"])
        act["actor.ai_host"] = C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", H.int4_ai, "approve_plan_set",
                                             plan_ids=s["plan_ids"], set_hash=s["set_hash"])
        act["actor.ai_summary"] = C1.expect_err(H.q, "FORBIDDEN_CHANNEL", H.int4_ai, "approval_summary")
        act["actor.visible"] = visible(H)[0]
        want.update({"actor.other_member": "PLAN_DIGEST_MISMATCH", "actor.ai_host": "FORBIDDEN_CHANNEL",
                     "actor.ai_summary": "FORBIDDEN_CHANNEL", "actor.visible": base})
    finally:
        H.close()

    # plan and evidence: after approval the AI host cannot replace an approved statement (refused); it can withdraw it and
    # submit a corrected one (another source file), which invalidates the set
    H, r, s, ids = _bound(server, fx)
    try:
        act["plan.replace_refused"] = C1.expect_err(submit, "PLAN_NOT_REVISABLE", H, st["m02"], source="syntheticfile02corrected",
                                                    supersedes=ids[1])
        act["plan.set_after_refusal"] = set_state(H, r["set_id"])
        H.cmd(H.int4_ai, "draft_withdraw", plan_id=ids[1])
        new = submit(H, st["m02"], source="syntheticfile02corrected")
        res = [chunk(H, p) for p in (ids[0], ids[2])]
        act["plan.activation"] = res[-1]
        act["plan.set_state"] = set_state(H, r["set_id"])
        act["plan.superseded"] = plan_state(H, ids[1])
        act["plan.visible"] = visible(H)[0]
        act["plan.stale_hash"] = C1.expect_err(H.cmd, "PLAN_DIGEST_MISMATCH", H.owner, "approve_plan_set",
                                               plan_ids=sorted([ids[0], ids[2], new["plan_id"]]), set_hash=s["set_hash"])
        r2, s2 = approve_set(H, H.owner)
        act["plan.reapproval_drafts"] = sorted(s2["plan_ids"]) == sorted([ids[0], ids[2], new["plan_id"]])
        res2 = [chunk(H, p) for p in sorted(s2["plan_ids"])]
        with H.definer() as cx:
            vers = cx.execute("select count(distinct activated_version) from bnx.posting_batch where plan_id = any(%s::uuid[])",
                              (s2["plan_ids"],)).fetchone()[0]
        act["plan.reapproved"] = res2.count("activated") >= 1 and set_state(H, r2["set_id"]) == "activated"
        act["plan.versions"] = vers
        act["plan.visible_after"] = visible(H)[0]
        want.update({"plan.replace_refused": "PLAN_NOT_REVISABLE", "plan.set_after_refusal": "approved",
                     "plan.activation": "awaiting_approval", "plan.set_state": "invalidated", "plan.superseded": "void",
                     "plan.visible": base, "plan.stale_hash": "PLAN_DIGEST_MISMATCH", "plan.reapproval_drafts": True,
                     "plan.reapproved": True, "plan.versions": 1,
                     "plan.visible_after": f"{Decimal(base) + sum(Decimal(x['amount']) for n in fx['batch']['binding_statements'] for x in st[n]['rows']):.2f}"})
    finally:
        H.close()

    # scope: a direct entry inside a waiting statement's period is refused; a revision of the account's opening (the
    # Owner, tier 3) after approval and before sealing changes the scope of every draft
    H, r, s, ids = _bound(server, fx)
    try:
        act["scope.direct_write"] = C1.expect_err(W2.post, "COVERED_BY_STATEMENT", H, "consumption_expense", "2025-01-10",
                                                  [W2.line(H, H.int4_cat, "CAD", "1.00"), W2.line(H, H.int4_la, "CAD", "-1.00")],
                                                  "Synthetic direct entry")
        H.cmd(H.owner, "set_opening", account_currency_id=H.int4_acid, anchor_date="2024-12-31", amount="1001.00")
        b0 = visible(H)
        res = [chunk(H, p) for p in ids]
        b1 = visible(H)
        act["scope.states"] = res
        act["scope.set_state"] = set_state(H, r["set_id"])
        act["scope.unchanged"] = (b1[:2] == b0[:2], b1[0])
        act["scope.drafts"] = sorted({plan_state(H, p) for p in ids})
        want.update({"scope.direct_write": "COVERED_BY_STATEMENT", "scope.states": ["set_pending", "set_pending", "set_invalidated"],
                     "scope.drafts": ["stale"],
                     "scope.set_state": "invalidated", "scope.unchanged": (True, "1001.00")})
    finally:
        H.close()

    # race: every draft sealed, then an in-scope write commits while the activation waits for it
    H, r, s, ids = _bound(server, fx)
    try:
        res = [chunk(H, p) for p in ids[:-1]]
        sealed = [H.worker.call("wrk_post_plan_chunk", ids[-1])]
        while sealed[-1] == "executing":
            sealed.append(H.worker.call("wrk_post_plan_chunk", ids[-1]))
        b0 = visible(H)
        app2 = psycopg.connect(h.dsn(server, "bnx_app", H.br_db))
        app2.execute("select bnx.cmd_set_opening(%s::jsonb, %s::jsonb)", (json.dumps(H.owner), json.dumps(dict(
            account_currency_id=H.int4_acid, anchor_date="2024-12-31", amount="1002.00", idempotency_key="int-four-racing-opening"))))
        out = {}

        def activate():
            w = h.Role(server, H.br_db, "bnx_worker")
            t0 = time.time()
            out["state"] = w.call("wrk_activate_plan", ids[-1])
            out["waited"] = time.time() - t0
            w.close()
        th = threading.Thread(target=activate)
        th.start()
        time.sleep(1.0)
        waited = th.is_alive()
        app2.commit(); app2.close()
        th.join(20)
        b1 = visible(H)
        act["race.pending"] = res
        act["race.sealed"] = sealed[-1]
        act["race.waited"] = waited
        act["race.activation"] = out.get("state")
        act["race.stale"] = sorted({plan_state(H, p) for p in ids})
        act["race.set_state"] = set_state(H, r["set_id"])
        act["race.only_the_racing_change"] = (b1[1] - b0[1], f"{Decimal(b1[0]) - Decimal(b0[0]):.2f}")
        want.update({"race.pending": ["set_pending", "set_pending"], "race.sealed": "sealed", "race.waited": True,
                     "race.activation": "set_invalidated", "race.stale": ["stale"], "race.set_state": "invalidated",
                     "race.only_the_racing_change": (0, "2.00")})
    finally:
        H.close()

    # revocation: a member approver loses can_post after approving; the whole set is suspended, nothing posts
    H = _setup(server, fx, fx["batch"]["binding_statements"])
    try:
        acc = account_id(H)
        H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=acc, can_view=True, can_post=True)
        ids = [H.int4_plans[n]["plan_id"] for n in fx["batch"]["binding_statements"]]
        r, s = approve_set(H, H.member)
        first = chunk(H, ids[0])
        H.cmd(H.owner, "set_grant", member_id=H.member_id, account_id=acc, can_view=True, can_post=False)
        rest = [chunk(H, p) for p in ids[1:]]
        act["revocation.states"] = [first] + rest
        act["revocation.set_state"] = set_state(H, r["set_id"])
        act["revocation.drafts"] = sorted({plan_state(H, p) for p in ids})
        act["revocation.visible"] = visible(H)[0]
        want.update({"revocation.states": ["set_pending", "suspended", "suspended"], "revocation.set_state": "suspended",
                     "revocation.drafts": ["suspended"], "revocation.visible": base})
    finally:
        H.close()

    # single (F-INT4-1, Owner decision 2026-12-16): an exception approved on its own gets the same scope check as a set.
    # A statement draft holds no scope claims; a revision of the account's opening after approval and sealing must stop
    # its activation: nothing posts, the draft becomes stale and needs a new approval (TR-13).
    H = _setup(server, fx, ["m05"])
    try:
        p = H.int4_plans["m05"]
        m5 = H.cmd(H.owner, "review_statement_items", plan_id=p["plan_id"], plan_hash=p["plan_hash"],
                   changes=[{"seq": 2, "reviewed": True}])
        C4.approve(H, H.owner, m5)
        sealed = [H.worker.call("wrk_post_plan_chunk", m5["plan_id"])]
        while sealed[-1] == "executing":
            sealed.append(H.worker.call("wrk_post_plan_chunk", m5["plan_id"]))
        b0 = visible(H)
        H.cmd(H.owner, "set_opening", account_currency_id=H.int4_acid, anchor_date="2024-12-31", amount="1003.00")
        act["single.sealed"] = sealed[-1]
        act["single.activation"] = H.worker.call("wrk_activate_plan", m5["plan_id"])
        act["single.revalidation"] = H.worker.call("wrk_revalidate_plan", m5["plan_id"])
        act["single.draft"] = plan_state(H, m5["plan_id"])
        act["single.retry"] = H.worker.call("wrk_activate_plan", m5["plan_id"])
        b1 = visible(H)
        act["single.unchanged"] = (b1[1] == b0[1], b1[0])
        want.update({"single.sealed": "sealed", "single.activation": "revalidation_required", "single.revalidation": "stale",
                     "single.draft": "stale", "single.retry": "stale", "single.unchanged": (True, "1003.00")})
    finally:
        H.close()

    keys = sorted(want)
    R.compare(want, act, keys)
    return {"expected": want, "actual": act, "negative": neg, "db": "several", "schema_version": None}
