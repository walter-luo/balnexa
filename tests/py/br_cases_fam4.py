# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-FAM, fourth part (9114): a member records what is in their own name. AT-BR-S42 [own_tax] and [own_mail], AT-BR-S43
[member_transfer]. The expected values are written down here, not taken from the program. Invented people and amounts only."""
import uuid

import run_br_acceptance as R
from br_cases_fam import Fam, digest
from br_cases_fam3 import W_result

NO = {"idempotency_key": "tst-abcdefghijkl"}


def code(W, who, fn, **body):
    return W.attempt(W.cred[who] if isinstance(who, str) else who, "cmd_" + fn, dict(body, **NO))[0]


@R.case("AT-BR-S42", "own_tax")
def s40_own_tax(server, fx, exp):
    W = Fam(server)
    H, e, a = W.H, {}, {}
    try:
        one, two, own = W.cred["one"], W.cred["two"], H.owner
        P, A = W.party, W.acc
        slip = dict(tax_year=2025, slip_type="T5", currency="CAD", amounts={"interest": "64.21"}, evidence_ref={"doc": "synthetic-slip"})
        s1 = H.cmd(one, "record_tax_slip", taxpayer_party_id=P["one"], account_id=A["one"], **slip)
        s2 = H.cmd(two, "record_tax_slip", taxpayer_party_id=P["two"], account_id=A["two"], **dict(slip, amounts={"interest": "11.17"}))
        sj = H.cmd(one, "record_tax_slip", taxpayer_party_id=P["one"], other_named_party_id=P["two"], account_id=A["joint"], **dict(slip, amounts={"interest": "30.00"}))
        e["basis"], a["basis"] = ["SLIP_NAME", "AWAITING_INSTRUCTION"], [s1["attribution_basis"], sj["attribution_basis"]]
        s1b = H.cmd(one, "record_tax_slip", taxpayer_party_id=P["one"], account_id=A["one"], supersedes_slip_id=s1["slip_id"], **dict(slip, amounts={"interest": "65.00"}))
        # the Owner sees them all; each member the slips that carry the own name
        seen = lambda c, p: sorted({s["slip_id"] for s in H.q(c, "rp16_tax_income", tax_year=2025, taxpayer_party_id=p)["slips"] if s.get("slip_id")})   # noqa: E731
        e["slips"] = {"one": sorted([s1b["slip_id"], sj["slip_id"]]), "two": sorted([s2["slip_id"], sj["slip_id"]]), "owner_one": sorted([s1b["slip_id"], sj["slip_id"]])}
        a["slips"] = {"one": seen(one, P["one"]), "two": seen(two, P["two"]), "owner_one": seen(own, P["one"])}

        H.cmd(own, "set_grant", member_id=W.member["one"], account_id=A["owner"], can_view=True, can_post=False)
        x, bot = str(uuid.uuid4()), W.ai("one", ["one", "joint"])
        rs = lambda who, p, acc, **kw: code(W, who, "record_tax_slip", taxpayer_party_id=p, account_id=acc, **dict(slip, **kw))   # noqa: E731
        e["slip_refused"] = {"other_person": "NOT_AVAILABLE", "random_person": "NOT_AVAILABLE", "other_account": "NOT_FOUND", "random_account": "NOT_FOUND",
                             "view_only": "NOT_POSTABLE", "second_name_unknown": "NOT_AVAILABLE", "replace_foreign": "NOT_FOUND", "replace_random": "NOT_FOUND",
                             "split": "FORBIDDEN_ROLE", "by_ai": "FORBIDDEN_CHANNEL"}
        a["slip_refused"] = {"other_person": rs("one", P["two"], A["joint"]), "random_person": rs("one", x, A["joint"]), "other_account": rs("one", P["one"], A["two"]),
                             "random_account": rs("one", P["one"], x), "view_only": rs("one", P["one"], A["owner"]),
                             "second_name_unknown": rs("one", P["one"], A["one"], other_named_party_id=x),
                             "replace_foreign": rs("one", P["one"], A["one"], supersedes_slip_id=s2["slip_id"]),
                             "replace_random": rs("one", P["one"], A["one"], supersedes_slip_id=x),
                             "split": code(W, "one", "instruct_tax_slip_split", slip_id=sj["slip_id"], first_party_id=P["one"], first_share="100", reason="syn"),
                             "by_ai": rs(bot, P["one"], A["one"])}

        # documents: filed in the own name; one without a tax year waits and is shown to who recorded it and to the Owner
        noa = dict(doc_class="NOA", issued_on="2026-05-01", evidence_ref={"doc": "synthetic-noa"})
        d1 = H.cmd(one, "file_tax_document", taxpayer_party_id=P["one"], tax_year=2025, **noa)
        dh = H.cmd(one, "file_tax_document", taxpayer_party_id=P["one"], **noa)
        d2 = H.cmd(two, "file_tax_document", taxpayer_party_id=P["two"], tax_year=2025, **noa)
        docs = lambda c: sorted(d["tax_document_id"] for d in H.q(c, "tax_documents")["documents"])   # noqa: E731
        i1, ih, i2 = d1["tax_document_id"], dh["tax_document_id"], d2["tax_document_id"]
        e["documents"] = {"states": ["FILED", "HELD_FOR_REVIEW"], "one": sorted([i1, ih]), "two": [i2], "owner": sorted([i1, ih, i2])}
        a["documents"] = {"states": [d1["state"], dh["state"]], "one": docs(one), "two": docs(two), "owner": docs(own)}
        fd = lambda **kw: code(W, "one", "file_tax_document", **dict(noa, tax_year=2025, **kw))   # noqa: E731
        e["file_refused"] = {"other_person": "NOT_AVAILABLE", "by_printed_name": "NOT_AVAILABLE", "other_account": "NOT_FOUND", "revise_foreign": "NOT_FOUND",
                             "revise_random": "NOT_FOUND", "foreign_file": "NOT_FOUND"}
        a["file_refused"] = {"other_person": fd(taxpayer_party_id=P["two"]), "by_printed_name": fd(printed_names=["Test Member Two"]),
                             "other_account": fd(taxpayer_party_id=P["one"], account_id=A["two"]), "revise_foreign": fd(taxpayer_party_id=P["one"], revision_of=i2),
                             "revise_random": fd(taxpayer_party_id=P["one"], revision_of=x), "foreign_file": fd(taxpayer_party_id=P["one"], discovery_id=x)}

        # the package of the own name
        k = H.cmd(one, "create_tax_package", taxpayer_party_id=P["one"], tax_year=2025)
        r = H.q(one, "tax_package", package_id=k["package_id"])
        e["package"] = {"without_original": [i1], "read_back": k["package_sha256"], "two_reads_it": "NOT_FOUND", "for_two": "NOT_AVAILABLE"}
        a["package"] = {"without_original": k["without_original"], "read_back": r["package_sha256"],
                        "two_reads_it": W.attempt(two, "q_tax_package", {"package_id": k["package_id"]})[0],
                        "for_two": code(W, "one", "create_tax_package", taxpayer_party_id=P["two"], tax_year=2025)}

        # the tax regime and the opening of the own account; another name of a person only the Owner records (9160)
        al, tr = dict(alias="T M One"), dict(regime="tfsa", effective_from="2025-01-01")
        H.cmd(one, "record_tax_regime", account_id=A["one"], **tr)
        for amt in ("100.00", "120.00"):
            H.cmd(one, "set_opening", account_currency_id=W.acid("one"), anchor_date="2026-01-01", amount=amt)
        bal = {b["account_currency_id"]: b["amount"] for b in H.q(one, "balances")["balances"]}
        e["own"] = {"alias_own": "FORBIDDEN_ROLE", "alias_other": "FORBIDDEN_ROLE", "regime_other": "NOT_FOUND", "regime_view_only": "NOT_POSTABLE", "opening_revised": 120.0, "opening_other": "NOT_POSTABLE"}
        a["own"] = {"alias_own": code(W, "one", "record_party_alias", party_id=P["one"], **al), "alias_other": code(W, "one", "record_party_alias", party_id=P["two"], **al), "regime_other": code(W, "one", "record_tax_regime", account_id=A["two"], **tr),
                    "regime_view_only": code(W, "one", "record_tax_regime", account_id=A["owner"], **tr), "opening_revised": float(bal[W.acid("one")]),
                    "opening_other": code(W, "one", "set_opening", account_currency_id=W.acid("two"), anchor_date="2026-01-01", amount="1.00")}

        # a Standard (Canada) member keeps to Canadian tax
        H.cmd(own, "change_member", member_id=W.member["one"], account_type="standard")
        e["standard"] = {"US": "ACCOUNT_TYPE_STANDARD", "CA-ON": "ok", "document_US": "ACCOUNT_TYPE_STANDARD"}
        a["standard"] = {"US": rs("one", P["one"], A["one"], jurisdiction="US"), "CA-ON": rs("one", P["one"], A["one"], jurisdiction="CA-ON"),
                         "document_US": fd(taxpayer_party_id=P["one"], jurisdiction="US")}
        return W_result(W, server, e, a)
    finally:
        W.close()


@R.case("AT-BR-S42", "own_mail")
def s40_own_mail(server, fx, exp):
    """two members read mailboxes under the same label and the same message ids: neither meets the other's messages"""
    W = Fam(server)
    H, e, a = W.H, {}, {}
    try:
        F1, F2 = "@Banking", "@Banking International"
        rid, batch = {}, {}
        for who, amt in (("one", "-5.00"), ("two", "-9.00")):
            c = W.cred[who]
            batch[who] = H.cmd(c, "intake_open_batch", title="Mail", selection={"years": [2026]})["batch_id"]
            rid[who] = H.cmd(c, "mail_read_start", batch_id=batch[who], mailbox_ref="my-gmail", provider="gmail")["read_id"]
            p = H.cmd(c, "mail_record_page", read_id=rid[who], folder=F1, page_no=1, message_refs=["m1", "m2"], is_last=True)
            m1 = H.cmd(c, "mail_record_message", read_id=rid[who], message_ref="m1", kind="transaction_notice", received_on="2026-05-02",
                       clues=[{"account_currency_id": W.acid(who), "date": "2026-05-02", "amount": amt}])
            H.cmd(c, "mail_record_message", read_id=rid[who], message_ref="m2", kind="not_financial", received_on="2026-05-02")
            H.cmd(c, "mail_record_page", read_id=rid[who], folder=F2, page_no=1, message_refs=[], is_last=True)
            end = H.cmd(c, "mail_read_end", read_id=rid[who], outcome="complete")
            e[who], a[who] = {"to_read": [0, 1], "new": True, "listed": 2, "recorded": 2}, {"to_read": p["to_read"], "new": m1["changed"], "listed": end["listed"], "recorded": end["recorded"]}
        x, d = str(uuid.uuid4()), "2026-05-02"
        page = lambda r: code(W, "one", "mail_record_page", read_id=r, folder=F1, page_no=1, message_refs=["m1"], is_last=True)   # noqa: E731
        H.cmd(W.cred["one"], "intake_open_batch", title="Second", selection={"years": [2026]})
        b3 = H.cmd(W.cred["one"], "intake_open_batch", title="Third", selection={"years": [2026]})["batch_id"]
        r3 = H.cmd(W.cred["one"], "mail_read_start", batch_id=b3, mailbox_ref="other", provider="gmail")["read_id"]
        H.cmd(W.cred["one"], "mail_record_page", read_id=r3, folder=F1, page_no=1, message_refs=["m9"], is_last=True)
        clue = lambda ac: code(W, "one", "mail_record_message", read_id=r3, message_ref="m9", kind="transaction_notice", received_on=d,   # noqa: E731
                               clues=[{"account_currency_id": ac, "date": d, "amount": "-1.00"}])
        e["refused"] = {"batch_of_two": "NOT_FOUND", "read_of_two": "NOT_FOUND", "random_read": "NOT_FOUND", "clue_on_two": "NOT_AVAILABLE", "clue_random": "NOT_AVAILABLE",
                        "end_of_two": "NOT_FOUND", "summary_of_two": "NOT_FOUND"}
        a["refused"] = {"batch_of_two": code(W, "one", "mail_read_start", batch_id=batch["two"], mailbox_ref="my-gmail", provider="gmail"), "read_of_two": page(rid["two"]),
                        "random_read": page(x), "clue_on_two": clue(W.acid("two")), "clue_random": clue(x), "end_of_two": code(W, "one", "mail_read_end", read_id=rid["two"], outcome="complete"),
                        "summary_of_two": W.attempt(W.cred["one"], "q_intake_batch", {"batch_id": batch["two"]})[0]}
        mail = lambda c, b: H.q(c, "intake_batch", batch_id=b)["mail"]   # noqa: E731
        e["summary"] = {"one": ["-5"], "owner_two": ["-9"]}
        a["summary"] = {"one": [q["amount"] for q in mail(W.cred["one"], batch["one"])["clues"]], "owner_two": [q["amount"] for q in mail(H.owner, batch["two"])["clues"]]}
        # by the member's AI as well
        bot = W.ai("one", ["one"])
        e["by_ai"], a["by_ai"] = "ok", code(W, bot, "mail_read_start", batch_id=batch["one"], mailbox_ref="second-box", provider="gmail")
        return W_result(W, server, e, a, negative_cases=len(e["refused"]))
    finally:
        W.close()


@R.case("AT-BR-S43", "member_transfer")
def s41_member_transfer(server, fx, exp):
    """One sends 120.00 to Two. Each enters the own side; the Owner says that the two belong together. Nothing is posted twice, nothing is income"""
    W = Fam(server)
    H, e, a = W.H, {}, {}
    try:
        one, two, own = W.cred["one"], W.cred["two"], H.owner
        for n, amt in (("one", "1000.00"), ("two", "500.00")):
            H.cmd(W.cred[n], "set_opening", account_currency_id=W.acid(n), anchor_date="2026-01-01", amount=amt)
        side = lambda who, amt, day, **kw: dict(kind="transfer_in_transit", account_currency_id=W.acid(who), amount=amt, transaction_date=day,   # noqa: E731
                                                description=f"{who} family transfer", **dict({"family_transfer": True}, **kw))
        o = H.cmd(one, "open_unresolved", **side("one", "-120.00", "2026-03-02"))
        i = H.cmd(two, "open_unresolved", **side("two", "120.00", "2026-03-04"))
        n = H.cmd(two, "open_unresolved", **side("two", "75.00", "2026-03-04"))
        oi, ii, ni = o["clearing_item_id"], i["clearing_item_id"], n["clearing_item_id"]

        def state():
            items = lambda c, d: sorted([x["clearing_item_id"], x["direction"], float(x["open_amount"])] for x in H.q(c, "rp15_unresolved_funds", as_of=d)["items"])   # noqa: E731
            bal = {b["account_currency_id"]: float(b["amount"] or 0) for b in H.q(own, "balances", as_of="2026-06-30")["balances"]}
            return {"one": items(one, "2026-06-30"), "two": items(two, "2026-06-30"), "owner_0303": items(own, "2026-03-03"), "owner_0304": items(own, "2026-03-04"),
                    "balances": [bal[W.acid("one")], bal[W.acid("two")]], "journals": W.sql("select count(*) from bnx.journal_entry")[0][0]}
        jn = W.sql("select count(*) from bnx.journal_entry")[0][0]
        O_, I_, N_ = [oi, "out", 120.0], [ii, "in", 120.0], [ni, "in", 75.0]
        e["before"] = {"one": [O_], "two": sorted([I_, N_]), "owner_0303": [O_], "owner_0304": sorted([O_, I_, N_]), "balances": [880.0, 695.0], "journals": jn}
        a["before"] = state()
        pairs = lambda c: [[p["out"]["clearing_item_id"], p["in"]["clearing_item_id"], float(p["amount"])] for p in H.q(c, "transfer_sides")["pairs"]]   # noqa: E731
        e["offered"], a["offered"] = {"one": [], "two": [], "owner": [[oi, ii, 120.0]]}, {"one": pairs(one), "two": pairs(two), "owner": pairs(own)}
        m = lambda who, x, y: code(W, who, "match_transfer_sides", out_clearing_item_id=x, in_clearing_item_id=y)   # noqa: E731
        r = str(uuid.uuid4())
        e["refused"] = {"by_one": "NOT_AVAILABLE", "by_two": "NOT_AVAILABLE", "random": "NOT_AVAILABLE", "other_amount": "TRANSFER_SIDES_DIFFER", "wrong_way": "TRANSFER_SIDES_DIFFER",
                        "account_named_too": "VALIDATION_FAILED", "not_a_transfer": "VALIDATION_FAILED", "counterpart_missing": "VALIDATION_FAILED"}
        a["refused"] = {"by_one": m("one", oi, ii), "by_two": m("two", oi, ii), "random": m("one", oi, r), "other_amount": m("owner", oi, ni), "wrong_way": m("owner", ii, oi),
                        "account_named_too": code(W, "one", "open_unresolved", **side("one", "-1.00", "2026-03-05", counterpart_account_currency_id=W.acid("joint"))),
                        "not_a_transfer": code(W, "one", "open_unresolved", **dict(side("one", "-1.00", "2026-03-05"), kind="unclassified_movement")),
                        "counterpart_missing": code(W, "one", "open_unresolved", **side("one", "-1.00", "2026-03-05", family_transfer=False))}
        r = H.cmd(own, "match_transfer_sides", out_clearing_item_id=oi, in_clearing_item_id=ii)
        e["matched_on"], a["matched_on"] = "2026-03-04", r["matched_on"]
        # on 3 March the money was on its way; from 4 March it has arrived. The other item of Two stays open
        e["after"] = {"one": [], "two": [N_], "owner_0303": [O_], "owner_0304": [N_], "balances": [880.0, 695.0], "journals": jn}
        a["after"] = state()
        old = H.q(own, "rp15_unresolved_funds", as_of="2026-06-30", ledger_version=r["ledger_version"] - 1)["items"]
        e["history_kept"], a["history_kept"] = sorted([oi, ii, ni]), sorted(x["clearing_item_id"] for x in old)
        e["twice"], a["twice"] = "TRANSFER_SIDES_DIFFER", m("owner", oi, ii)
        f3 = H.q(own, "f3_income_expense", date_from="2026-01-01", date_to="2026-12-31")
        e["income_expense"], a["income_expense"] = 0, len(f3.get("rows") or f3.get("categories") or [])
        # neither side tells the other's account, item or journal
        for who, cred, far in (("one", one, [W.acid("two"), ii, i["journal_id"]]), ("two", two, [W.acid("one"), oi, o["journal_id"]])):
            text = str(H.q(cred, "f2_transactions", date_from="2026-01-01", date_to="2026-12-31")) + str(H.q(cred, "rp15_unresolved_funds", as_of="2026-03-03")) + str(H.q(cred, "review_queue"))
            e[f"{who}_told"], a[f"{who}_told"] = [], [x for x in far if x in text]
        return W_result(W, server, e, a, negative_cases=len(e["refused"]) + 1)
    finally:
        W.close()
