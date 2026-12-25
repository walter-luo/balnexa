# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""AT-BR-S08, variant clean_group (migration 9101; BR-AI-1, BR-IN-4; docs/v2/CLEAN_GROUP_01_Unpaired_Transfer.md).

The group that the Owner approves in one decision holds only drafts that this approval accepts. Before 9101 the lists showed
the holds of each draft's last validation. A transfer line was checked when its statement was drafted; the other account's
statement, drafted later, then covered its day, and the approval of the whole group failed with PLAN_HELD.
The case reads two batches. After each one, both lists (the batch and the app's approval list) give the oracle's group and
holds; what they say agrees with a new validation of every draft; the group is approved in one decision and posts the oracle's
ledger. Negative: a held draft, or one side of a transfer, still refuses a set that names it. Synthetic data only."""
import run_br_acceptance as R
import run_s4_core1 as C1
import run_s4_core4 as C4
import br_cases_s08 as S8


def read_batch(H, fx, ik):
    batch, _ = S8.run_intake(H, fx, ik, [f["name"] for f in ik["files"]])
    s = H.q(H.owner, "intake_batch", batch_id=batch)
    names = {S8.fhash(f): f["name"] for f in ik["files"]}
    return batch, {x["plan_id"]: names[x["sources"][0]["file_hash"]] for x in s["statements"]}


def batch_view(H, batches, names):
    """the batch summaries together, in the oracle's shape"""
    out = {"clean": [], "held": {}, "ocr": []}
    for b in batches:
        s = H.q(H.owner, "intake_batch", batch_id=b)
        out["clean"] += [names[p] for p in s["clean_plan_ids"]]
        listed = {x["plan_id"] for x in s["exceptions"]}
        for x in s["statements"]:
            if x["hold_reasons"]:
                out["held"][names[x["plan_id"]]] = ",".join(x["hold_reasons"]) + ("" if x["plan_id"] in listed else " (not listed)")
            elif x["amount_source"] == "ocr":
                out["ocr"].append(names[x["plan_id"]])
        if (s["set_hash"] is None) != (not s["clean_plan_ids"]):
            raise R.Mismatch("set_hash without a group, or a group without one")
    return {"clean": sorted(out["clean"]), "held": out["held"], "ocr": sorted(out["ocr"])}


def list_view(H, names):
    """the app's approval list over all accounts, in the oracle's shape"""
    s = H.q(H.owner, "approval_summary")
    if s["clean_count"] != len(s["clean"]) or s["exception_count"] != len(s["exceptions"]) or \
            sorted(s["plan_ids"]) != sorted(x["plan_id"] for x in s["clean"]) or sum(t["drafts"] for t in s["totals"]) != len(s["clean"]):
        raise R.Mismatch("approval summary: counts, ids and totals do not describe one group")
    return s, {"clean": sorted(names[x["plan_id"]] for x in s["clean"]),
               "held": {names[x["plan_id"]]: ",".join(x["hold_reasons"]) for x in s["exceptions"] if x["reason"] == "held"},
               "ocr": sorted(names[x["plan_id"]] for x in s["exceptions"] if x["reason"] == "ocr")}


@R.case("AT-BR-S08", "clean_group", "S08_clean_group.json")
def clean_group(server, fx, exp):
    want = exp["clean_group"]
    H = S8.setup(server, fx)
    try:
        act, names, batches = {}, {}, []
        for n, ik in enumerate(fx["clean_group"]["batches"], 1):
            b, nm = read_batch(H, fx, ik)
            batches.append(b)
            names.update(nm)
            act[f"after_{n}"] = {"batch": batch_view(H, batches, names), "list": list_view(H, names)[1]}
        lists = {k: {"batch": want[k], "list": want[k]} for k in act}
        S8.full_compare(lists, act, {}, H, server)              # the lists first: an approval of a wrong group only fails
        ids = {v: k for k, v in names.items()}
        s, _ = list_view(H, names)

        def refused(code, plans):
            p = sorted(ids[x] for x in plans)
            return S8.code(C1.expect_err(H.cmd, code, H.owner, "approve_plan_set", plan_ids=p, set_hash=S8.set_hash(H, H.owner_id, p)), code)
        neg = {"held": refused("PLAN_HELD", ["c-jan", "a-jan"]), "partner": refused("PAIR_OUTSIDE_SET", ["c-jan", "d-jan"]),
               "both_sides": refused("PLAN_HELD", ["d-jan", "e-jan"]), "scanned": refused("OCR_NOT_IN_CLEAN_GROUP", ["c-jan", "a-feb"])}
        r = H.cmd(H.owner, "approve_plan_set", plan_ids=s["plan_ids"], set_hash=s["set_hash"])
        S8.post_all(H, s["plan_ids"])                         # each draft posts alone; the last one makes the group visible
        act["group_states"] = sorted({S8.plan_row(H, p)["state"] for p in s["plan_ids"]})
        C4.approve(H, H.owner, S8.plan_row(H, ids["a-feb"]))
        act["scanned_state"] = S8.post_all(H, [ids["a-feb"]])
        act["plans"] = r["plans"]
        act["final"] = {"balances": S8.balances(H, fx["as_of"]), "movement_count": len(S8.journals(H))}
        # a new validation of every draft that still waits finds the same holds; the partner rule is about the group, not the draft
        with H.definer() as cx:
            left = [str(x[0]) for x in cx.execute("select id from bnx.posting_plan where state = 'frozen'").fetchall()]
        act["validated"] = {}
        for p in left:
            v = H.cmd(H.owner, "draft_validate", plan_id=p)
            act["validated"][names[p]] = ",".join(v["hold_reasons"])
        act["after_validation"] = list_view(H, names)[1]
        last = want["after_2"]
        w = {**lists, "plans": len(last["clean"]), "group_states": ["activated"], "scanned_state": ["activated"],
             "final": want["final"], "validated": {k: "" if v == "TRANSFER_PARTNER" else v for k, v in last["held"].items()},
             "after_validation": {"clean": [], "held": last["held"], "ocr": []}, "negative": {
                 "held": "PLAN_HELD", "partner": "PAIR_OUTSIDE_SET", "both_sides": "PLAN_HELD", "scanned": "OCR_NOT_IN_CLEAN_GROUP"}}
        act["negative"] = neg
        return S8.full_compare(w, act, neg, H, server)
    finally:
        H.close()
