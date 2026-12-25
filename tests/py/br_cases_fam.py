# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""CR-FAM cases (AT-BR-S42, AT-BR-S43; BR V2.4 BR-MEM-1...8): family members who see and change their own part only.

The household: the Owner, two members, and four kinds of account defined by their recorded holders (one of each member's own,
one joint, one of the Owner). Every person, address and figure is invented.

  classified     every function the app or an AI may call is on tests/br/member_functions.json, and nothing else is.
  isolation      member One's answer to every read, in the app and through an AI, is the same before and after member Two and the
                 Owner have used the household for everything they can; and every one of those calls repeated by member One is
                 refused, or answers without a single id, text or figure that was not member One's before.
  owner_only     every Owner function refuses a member before it says anything else.
  holder_access  access follows the recorded holder. self_grant: nobody gives it to themselves."""
import json
import os
import re
import uuid

import psycopg

import harness as h
import run_br_acceptance as R
import br_cases_wp9 as W9
import run_s4_core2 as C2
import run_s4_core3 as C3
import run_s4_core4 as C4
from br_cases_wp12b import refused
from fixture import new_key

FUNCS = os.path.join(h.ROOT, "tests", "br", "member_functions.json")
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
ALL_SCOPES = ["finance.read", "finance.draft", "documents.read", "documents.propose", "tax.read", "tax.propose", "reports.read",
              "handoff.read", "handoff.prepare", "alerts.summary.read"]
YEAR = 2026


def classes():
    d = json.load(open(FUNCS))
    return {k: d[k] for k in ("own_data", "shared_reference", "owner_only")}


def digest(tag):
    import hashlib
    return hashlib.sha256(f"synthetic {tag}".encode()).hexdigest()


class Fam:
    """The household of S-42. acc: one | two | joint | owner -> account id; ac: the same -> account-currency (CAD)."""

    def __init__(self, server, db=None):
        db = db or "bnx_br_" + uuid.uuid4().hex[:8]
        H = self.H = C2.active_household(server, db, C2.ALL_YES)
        H.br_db, H.acs, H.cats = db, {}, {}
        self.server, self.log = server, []
        self.member, self.cred, self.party = {}, {}, {}
        for n, sub in (("one", "g-fam-one"), ("two", "g-fam-two")):
            self.member[n] = H.cmd(H.owner, "invite_member", display_name=f"Test Member {n.capitalize()}", role="member", google_sub=sub)["member_id"]
            self.cred[n] = H.login(sub)
        self.cred["owner"] = H.owner
        for n, m in list(self.member.items()) + [("owner", H.owner_id)]:
            self.party[n] = str(self.sql("select id from bnx.party where member_id = %s and kind = 'person'", m)[0][0])
        self.cat = {k: H.cmd(H.owner, "create_category", kind=k[0], currency=k[1], name_en=k[2])["ledger_account_id"]
                    for k in (("expense", "CAD", "Groceries"), ("income", "CAD", "Salary"), ("expense", "USD", "Travel"))}
        self.acc, self.ac = {}, {}
        for n, shares in (("one", {"one": "100"}), ("two", {"two": "100"}), ("joint", {"one": "60", "two": "40"}), ("owner", {"owner": "100"})):
            self.account(n, shares)

    def account(self, n, shares=None, cur="CAD", kind="bank_deposit", since="2025-01-01", cred=None, **kw):
        r = self.H.cmd(cred or self.H.owner, "create_account", kind=kind, **({} if kind == "other_asset" else self.H.inst("Synthetic Bank")), label=f"Fam {n}", currencies=[cur], **kw)
        self.acc[n], self.ac[n] = r["account_id"], r["account_currencies"][0]
        if shares:
            self.holders(n, shares, since)
        return r

    def holders(self, n, shares, since="2025-01-01", ended=(), cred=None):
        return self.H.cmd(cred or self.H.owner, "record_ownership", account_id=self.acc[n], evidence_kind="document",
                          events=[{"party_id": self.party[p], "kind": "legal_owner", "event": "ended", "effective_from": since} for p in ended]
                          + [{"party_id": self.party[p], "kind": "legal_owner", "event": "set", "share": s, "effective_from": since}
                             for p, s in shares.items()])

    def sql(self, q, *a):
        with self.H.definer() as cx:
            return cx.execute(q, a).fetchall()

    def acid(self, n):
        return self.ac[n]["account_currency_id"]

    def lines(self, n, amount, cat=("expense", "CAD", "Groceries")):
        cur = self.ac[n]["currency"]
        return [{"ledger_account_id": self.ac[n]["ledger_account_id"], "currency": cur, "amount": f"{-amount:.2f}"},
                {"ledger_account_id": self.cat[cat], "currency": cur, "amount": f"{amount:.2f}"}]

    def spend(self, who, n, amount, date, desc):
        return self.H.cmd(self.cred[who], "post_transaction", economic_type="consumption_expense", transaction_date=date, description=desc,
                          lines=self.lines(n, amount))["journal_id"]

    def ai(self, who, accounts, taxpayers=None, scopes=None):
        """an AI connection of this person, with everything they can consent to"""
        H = self.H
        C3.client(H)
        v, ch = C3.pkce()
        r = H.cmd(self.cred[who], "approve_ai_connection", client_id="host-t", redirect_uri="https://t.example/cb", code_challenge=ch,
                  scopes=scopes or ALL_SCOPES, account_currency_ids=[self.acid(a) for a in accounts],
                  taxpayer_ids=[self.party[p] for p in (taxpayers or [who])], document_classes=["bank_statement", "tax_slip", "NOA"])
        return {"kind": "bearer", "secret": C3.token(H, r, v)["access_token"], "connection_id": r["connection_id"]}

    def reach(self, who):
        """the accounts this person reaches: name -> may post"""
        r = {x["account_currency_id"]: x["can_post"] for x in self.H.q(self.cred[who], "ledger_accounts")["accounts"]}
        return {n: r[self.acid(n)] for n in sorted(self.ac) if self.acid(n) in r}

    def record(self):
        """from here on every call by a signed-in person is noted (function, body, answer)"""
        orig = self.H.app.call

        def call(fn, *a, **kw):
            r = orig(fn, *a, **kw)
            if len(a) == 2 and isinstance(a[0], dict):
                self.log.append((fn, a[1], r))
            return r
        self.H.app.call = call
        return orig

    def attempt(self, cred, fn, body):
        """the call as this person, rolled back: ('ok', answer) or (error code, whole message)"""
        with psycopg.connect(h.dsn(self.server, "bnx_app", self.H.db)) as cx:
            try:
                r = cx.execute(f"select bnx.{fn}(%s::jsonb, %s::jsonb)", (json.dumps(cred), json.dumps(body))).fetchone()[0]
                return "ok", r
            except psycopg.Error as e:
                m = e.diag.message_primary or ""
                return m.split(":")[0].split()[0] if m else e.sqlstate, f"{m} {e.diag.message_detail or ''}".strip()
            finally:
                cx.rollback()

    def close(self):
        self.H.close()


def shared_history(W, s19):
    """what the household shares and everybody may read: reference rates and the runtime instructions (the Owner's)"""
    for q in s19["fx_quotes"]:
        W.H.bank_rate(q["base"], q["as_of"], q["rate"])
    W.H.cmd(W.H.owner, "record_runtime_instructions", drive_file_id="SyntheticInstrDoc0001", drive_revision_id="r1", export_sha256=digest("instr"),
            kind="BASE", change_class="ROUTINE", reason="Initial runtime instructions")


def own_history(W):
    """member One's own part, in the app: the ids the reads below ask for"""
    H, me, ids = W.H, W.cred["one"], {}
    for n in ("one", "joint"):
        H.cmd(me, "set_opening", account_currency_id=W.acid(n), anchor_date="2026-01-01", amount="1000.00")
    ids["journal"] = W.spend("one", "one", 21.10, "2026-02-03", "One buys tea")
    W.spend("one", "joint", 33.30, "2026-02-04", "One pays the joint bill")
    p = H.cmd(me, "draft_statement", account_currency_id=W.acid("one"), period_from="2026-02-01", period_to="2026-02-28", opening_balance="1000.00",
              closing_balance="978.90", sign_convention="asset_positive",
              lines=[{"date": "2026-02-03", "amount": "-21.10", "description": "TEA", "matches_journal_id": ids["journal"]}])
    C4.approve(H, me, p)
    if C4.run_plan(H, p["plan_id"])[-1] != "activated":
        raise R.Mismatch("member One's statement was not posted")
    ids["draft"] = H.cmd(me, "draft_create_transaction", account_currency_id=W.acid("one"), transaction_date="2026-03-02", description="One plans",
                         economic_type="consumption_expense", amount="-3.00", counter_ledger_account_id=W.cat[("expense", "CAD", "Groceries")])["plan_id"]
    ids["snapshot"] = H.cmd(me, "create_report_snapshot", report_code="RP-01", params={"as_of": "2026-06-30"})["snapshot_id"]
    ids["job"] = H.cmd(me, "onboarding_create_job", title="One history", scope={"start_policy": "earliest_evidence"})["job_id"]
    ids["batch"] = H.cmd(me, "intake_open_batch", title="One intake", selection={"years": [YEAR]})["batch_id"]
    ids["receipt"] = H.cmd(me, "record_receipt", account_currency_id=W.acid("one"), purchase_date="2026-02-05", amount="7.70",
                           ledger_account_id=W.cat[("expense", "CAD", "Groceries")], description="One receipt", photo_sha256=digest("one receipt"))["receipt_id"]
    return ids


def reads(W, ids):
    """every read a member can make, with member One's own ids: (function, body)"""
    ac, d = W.acid("one"), {"date_from": "2025-01-01", "date_to": "2026-12-31"}
    both = [{"account_currency_id": W.acid(n)} for n in ("one", "joint")]
    q = {
        "q_account_drafts": both, "q_account_proposals": [{}], "q_account_resolve": [{"currency": "CAD", "institution_id": W.H._inst["Synthetic Bank"], "account_last4": "1234"}],
        "q_approval_summary": both, "q_audit_trail": [{}, {"limit": 200}], "q_balance_observations": both, "q_balances": [{}, {"as_of": "2026-06-30"}],
        "q_card_fee_progress": [{"card_account_id": W.acc["one"], "as_of": "2026-06-30"}], "q_cashflow_statement": [d],
        "q_citation_check": [{"claim_kind": "figure", "citations": [{"kind": "journal", "id": ids["journal"]}]}],
        "q_draft_get_for_confirmation": [{"plan_id": ids["draft"]}], "q_evidence_access": [{"evidence_file_id": str(uuid.UUID(int=7)), "purpose": "contract test"}],
        "q_evidence_trace": [{"journal_id": ids["journal"]}], "q_evidence_upload_target": [{}],
        "q_f1_balances": [{"as_of": "2026-06-30"}, {"as_of": "2026-06-30", "reporting_currency": "USD"}],
        "q_f2_transactions": [dict(d, **b) for b in both] + [d], "q_f3_income_expense": [d], "q_f4_investments": [{"as_of": "2026-06-30", "date_from": "2025-01-01"}],
        "q_f5_networth": [{"as_of": "2026-06-30"}], "q_f6_cards": [{"as_of": "2026-06-30"}], "q_f7_reconciliation": both,
        "q_fx_contexts": [{"base": "USD", "quote": "CAD", "date": "2024-06-30", "amount": "100.00"}], "q_fx_rate": [{"base": "USD", "quote": "CAD", "date": "2024-06-30"}],
        "q_institutions_search": [{"text": "Royal Bank", "lang": "en"}], "q_intake_batch": [{"batch_id": ids["batch"]}],
        "q_investment_maturities": [{"as_of": "2026-06-30"}], "q_investment_position": [{"account_currency_id": ac, "as_of": "2026-06-30"}],
        "q_my_ai": [{}], "q_person_view": [{"as_of": "2026-06-30"}, {"as_of": "2026-06-30", "reporting_currency": "USD"}, {"as_of": "2026-06-30", "party_id": W.party["one"]}],
        "q_onboarding_job": [{"job_id": ids["job"]}], "q_oplog_entry_check": [{"entry": "Session synthetic (test)\nOperating events\nnone"}],
        "q_r28_loan_position": [{"loan_id": str(uuid.UUID(int=8)), "as_of": "2026-06-30"}], "q_reconciliation_coverage": both, "q_reconciliation_exceptions": both,
        "q_recurring_candidates": [d], "q_replay_snapshot": [{"snapshot_id": ids["snapshot"], "recompute": True}],
        "q_report": [dict({"report_code": f"RP-{i:02d}", "as_of": "2026-06-30", "tax_year": y, "taxpayer_party_id": W.party["one"]}, **d)
                     for i in range(1, 23) for y in (2025, 2026)],
        "q_report_drill": [{"drill": {"journals": [ids["journal"]]}, "as_of": "2026-06-30"}], "q_rp01_net_worth": [{"as_of": "2026-06-30"}],
        "q_rp01_ownership": [{"as_of": "2026-06-30", "date_from": "2025-01-01"}], "q_rp13_currency_position": [{"as_of": "2026-06-30", "reporting_currency": "CAD"}],
        "q_rp15_unresolved_funds": [{"as_of": "2026-06-30"}], "q_rp16_tax_income": [{"tax_year": y, "taxpayer_party_id": W.party["one"]} for y in (2025, 2026)],
        "q_runtime_instructions_check": [{"drive_revision_id": "r1", "export_sha256": digest("none")}],
        "q_snapshot_artifact": [{"snapshot_id": ids["snapshot"]}], "q_snapshot_status": [{"snapshot_id": ids["snapshot"]}], "q_statement_chain": both,
        "q_tax_cost_pools": [{"as_of": "2025-12-31"}], "q_tax_documents": [{}, {"taxpayer_party_id": W.party["one"]}], "q_tax_package": [{"package_id": str(uuid.UUID(int=9))}],
        "q_transaction_taxpayer": [{"journal_id": ids["journal"]}], "q_transfer_matching": both, "q_transfer_sides": [{}], "q_upcoming": [{"lang": "en"}],
    }
    cl = classes()
    fns = sorted(f for f in cl["own_data"] + cl["shared_reference"] if f.startswith("q_"))
    unknown = sorted(set(q) - set(fns))
    if unknown:
        raise R.Mismatch(f"reads of functions that are not classified: {unknown}")
    return [(f, b) for f in fns for b in q.get(f, [{}])]


# not personal data: the household's version counters and the shared list of categories
SHARED_KEYS = {"ledger_version", "as_of_ledger_version", "head_version", "current_ledger_version", "fx_snapshot_ref", "categories"}
# six commands answer a foreign record's id with their refusal of rights instead of "unknown"; an id is random (122 bits) and no
# answer shows a foreign one, so nothing can be learned with it. Any other function in this list is a failure
TOLD_APART = {"cmd_set_opening", "cmd_post_transaction", "cmd_record_investment_lot", "cmd_correct_transaction", "cmd_record_observation",
              "cmd_declare_loan"}


def calm(x, top=True):
    if isinstance(x, dict):
        return {k: calm(v, False) for k, v in x.items() if k not in SHARED_KEYS and not (top and k == "at")}
    return [calm(v, False) for v in x] if isinstance(x, list) else x


def leaves(x):
    if isinstance(x, dict):
        for v in x.values():
            yield from leaves(v)
    elif isinstance(x, list):
        for v in x:
            yield from leaves(v)
    elif x is not None and not isinstance(x, bool):
        yield str(x)


# member functions that only make a record of the caller's own from what the caller sends (nothing of anybody else is named or answered)
MAKES_OWN = {"cmd_register_evidence", "cmd_handoff_import", "cmd_report_skill_copies", "cmd_propose_account", "cmd_record_fx_quote", "cmd_revoke_session"}


def rest(F, G):
    """the member functions nobody called in the history: each with member Two's records. F: ids of member Two, G: a category"""
    d, x, doc = "2026-05-02", str(uuid.uuid4()), {"doc": "synthetic"}
    item = {"transaction_date": d, "amount": "-4.00", "counter_ledger_account_id": G, "description": "syn", "economic_type": "consumption_expense"}
    line = {"date": d, "amount": "-12.00", "description": "syn", "counter_ledger_account_id": G}
    stmt = dict(period_from="2026-05-01", period_to="2026-05-31", opening_balance="100.00", closing_balance="88.00", sign_convention="asset_positive", lines=[line])
    ac, pl, ph = {"account_currency_id": F["ac"]}, {"plan_id": F["plan"]}, "ab" * 32
    return {
        "cmd_ai_session_end": dict(session_id=F["session"], log_revision_id="r2", log_export_sha256=ph), "cmd_approve_plan_set": dict(plan_ids=[F["plan"]], set_hash=ph),
        "cmd_assign_evidence": dict(evidence_object_id=x, evidence_file_id=x, account_id=F["account"], account_ids=[F["account"]]), "cmd_check_statement": dict(ac, **stmt),
        "cmd_confirm_posting_date": dict(journal_id=F["journal"], posting_date=d), "cmd_create_import_plan": dict(ac, date_from="2026-05-01", date_to="2026-05-31", items=[item]),
        "cmd_cross_source_match": dict(match_id=x, state="REJECTED"), "cmd_decide_match": dict(kind="ledger", source_txn_id=x, decision="rejected"),
        "cmd_declare_loan": dict(currency="CAD", principal="30.00", start="2025-03-01", lender_party_id=F["party"], borrower_party_id=F["own_party"], evidence_ref=doc,
                                 receivable_account_currency_id=F["lent"]),
        "cmd_declare_loan_terms": dict(loan_id=x, evidence_ref=doc, events=[{"term_kind": "RATE", "value": {"annual_rate": "0.06"}, "effective_from": "2026-03-01"}]),
        "cmd_draft_create_transfer": dict(from_account_currency_id=F["ac"], to_account_currency_id=F["own_ac"], amount="5.00", transaction_date=d),
        "cmd_draft_revise": dict(pl, item=item), "cmd_draft_validate": pl, "cmd_draft_withdraw": pl, "cmd_withdraw_plan": pl, "cmd_validate_plan": pl,
        "cmd_explain_statement_gap": dict(ac, gap_from="2026-02-28", gap_to="2026-03-01", reason="other", note="synthetic"),
        "cmd_grant_ai_connection_accounts": dict(connection_id=F["connection"], account_currency_ids=[F["ac"]]), "cmd_revoke_ai_connection": dict(connection_id=F["connection"]),
        "cmd_handoff_mark_sent": dict(message_id=F["message"]), "cmd_intake_confirm_document": dict(batch_id=F["batch"], file_hash=F["file"], corrections=[]),
        "cmd_intake_file_result": dict(batch_id=F["batch"], file_hash=F["file"], outcome="out_of_scope"), "cmd_intake_plan": dict(batch_id=F["batch"]),
        "cmd_link_allocation": dict(allocation_id=x), "cmd_release_allocation": dict(allocation_id=x), "cmd_reserve_allocation": dict(journal_id=F["journal"], receipt_ids=[F["receipt"]]),
        "cmd_link_loan_payment": dict(loan_id=x, journal_id=F["journal"], cash_account_currency_id=F["ac"], event="linked"),
        "cmd_mail_read_start": dict(batch_id=F["batch"], mailbox_ref="m-gmail", provider="gmail"), "cmd_mail_read_end": dict(read_id=x, outcome="complete"),
        "cmd_mail_record_message": dict(read_id=x, message_ref="m1", kind="not_financial", received_on=d),
        "cmd_mail_record_page": dict(read_id=x, folder="Bank", page_no=1, message_refs=["m1"], is_last=True),
        "cmd_match_transfer_sides": dict(out_clearing_item_id=x, in_clearing_item_id=F["item"]), "cmd_record_party_alias": dict(party_id=F["party"], alias="Syn Alias"),
        "cmd_create_tax_package": dict(taxpayer_party_id=F["party"], tax_year=2025), "cmd_record_tax_regime": dict(account_id=F["account"], regime="tfsa", effective_from="2025-01-01"),
        "cmd_match_clearing": dict(source_txn_id=x, clearing_item_id=F["item"]), "cmd_match_receipt": dict(receipt_id=F["receipt"]),
        "cmd_match_source_rows": dict(ac, date_from="2026-01-01", date_to="2026-12-31"), "cmd_notification_read": dict(notification_id=F["notice"]),
        "cmd_onboarding_add_file": dict(job_id=F["job"], evidence_object_id=x), "cmd_onboarding_history": dict(ac, job_id=F["job"], state="AH-PROPOSED"),
        "cmd_onboarding_job_event": dict(job_id=F["job"], event="paused"), "cmd_resolve_account_proposal": dict(proposal_id=F["proposal"], action="reject"),
        "cmd_record_card_fee_event": dict(card_account_id=F["card"], kind="annual_fee", event="charged", amount="1.00", on=d),
        "cmd_set_card_fee_policy": dict(card_account_id=F["card"], effective_from="2026-01-01", annual_fee="120.00", currency="CAD", period_rule="CALENDAR_YEAR",
                                        criteria={"qualifying_spend": "1000.00"}, issuer_confirmed=False, evidence_ref=doc),
        "cmd_record_distribution": dict(ac, instrument_id=x, kind="cash", tax_character="foreign_income", paid_on=d, amount="20.00", journal_id=F["journal"], evidence_ref=doc),
        "cmd_record_lot_disposal": dict(lot_id=x, units="1", proceeds="100.00", disposed_on=d, proceeds_quality="ESTIMATED"),
        "cmd_resolve_unresolved": dict(clearing_item_id=F["item"], amount="8.00", transaction_date=d, description="syn", ledger_account_id=G),
        "cmd_reverse_unresolved_resolution": dict(clearing_item_id=F["item"], journal_id=F["journal"], reason="synthetic"),
        "cmd_review_record": dict(pl, plan_hash=ph, verdict="PASS", findings={"info": 1}, note_ref="https://docs.google.com/document/d/SyntheticReviewNote31/edit"),
        "cmd_review_statement_items": dict(pl, plan_hash=ph, changes=[{"seq": 1, "reviewed": True}]),
        "cmd_run_reconciliation": dict(statement_id=x), "cmd_set_payment_attribute": dict(journal_id=F["journal"], payment_method="APPLE_PAY", payment_network="UNIONPAY"),
        "cmd_set_reconciliation_exception_state": dict(exception_id=x, phase="open"),
        "cmd_set_transaction_taxpayer": dict(journal_id=F["journal"], taxpayer_party_id=F["party"]),
    }


# the words of a refusal that comes from the rights or from "there is no such record for you"; a complaint about the request itself
# (VALIDATION_FAILED, a digest) would mean that the check of rights was not reached
REFUSED = {"NOT_AVAILABLE", "NOT_FOUND", "NOT_POSTABLE", "FORBIDDEN_ROLE", "FORBIDDEN_CHANNEL", "SCOPE_NOT_CONSENTED", "PLAN_NOT_APPROVABLE", "OUTSIDE_CONSENT"}


def house(W, who, cash, mark, category):
    """this person's own property and mortgage (9130, 9131): every loan and property function is used once"""
    H, c = W.H, W.cred[who]
    home, debt = f"home_{who}", f"debt_{who}"
    W.account(home, {who: "100"}, kind="other_asset")
    W.account(debt, {who: "100"}, kind="loan_payable")
    H.cmd(c, "set_opening", account_currency_id=W.acid(home), anchor_date="2026-01-01", amount="423456.78")
    H.cmd(c, "set_opening", account_currency_id=W.acid(debt), anchor_date="2026-01-01", amount="-234567.89")
    lender = H.cmd(H.owner, "create_party", kind="organization", display_name=f"{mark} lender")["party_id"]
    loan = H.cmd(c, "declare_loan", currency="CAD", principal="234567.89", start="2026-01-01", lender_party_id=lender, borrower_party_id=W.party[who],
                 payable_account_currency_id=W.acid(debt), evidence_ref={"doc": f"synthetic-mortgage-{who}"})["loan_id"]
    H.cmd(c, "record_loan_contract", loan_id=loan, effective_from="2026-01-01", method="level_payment", compounding="half_yearly", frequency="monthly",
          principal="234567.89", amortization_months=300, term_end="2031-01-01", payment="1364.27", rates=[{"from": "2026-01-01", "annual_rate": "0.05"}],
          interest_category_id=category)
    prop = H.cmd(c, "record_property", account_currency_id=W.acid(home), name=mark, city="Sampleton", region="ON", country="CA", building="detached",
                 uses=[{"from": "2026-01-01", "use": "home"}])["property_id"]
    H.cmd(c, "record_property_value", property_id=prop, valued_on="2026-03-01", source="own_estimate", amount="456789.12", note=f"{mark} value")
    H.cmd(c, "record_property_cost", property_id=prop, kind="improvement", spent_on="2026-02-01", amount="3456.78", description=f"{mark} cost")
    H.cmd(c, "link_property_loan", property_id=prop, loan_id=loan, event="linked")
    H.cmd(c, "set_transaction_property", property_id=prop, journal_id=W.spend(who, who, 61.13, "2026-02-09", f"{mark} repair"))
    H.cmd(c, "draft_loan_payment", loan_id=loan, cash_account_currency_id=cash, payment_date="2026-02-01", due_date="2026-02-01", amount="1364.27",
          description=f"{mark} payment")
    H.q(c, "loans", as_of="2026-06-30")
    H.q(c, "loan_schedule", loan_id=loan, as_of="2026-06-30")
    H.q(c, "properties", as_of="2026-06-30")
    H.q(c, "property", property_id=prop, as_of="2026-06-30")


def others(W, server, s19):
    """member Two and the Owner use the household: the S-19 household (accounts of every kind, owners, tax allocation, recurring
    series, statements, investments, prices, tax documents) and whatever it leaves out"""
    H, two, own = W.H, W.cred["two"], W.H.owner
    W19 = W9.World19(server, s19, H=H)
    for n in ("two", "owner"):
        H.cmd(W.cred[n], "set_opening", account_currency_id=W.acid(n), anchor_date="2026-01-01", amount="7311.17")
    g = W.cat[("expense", "CAD", "Groceries")]
    W.account("lent", {"two": "100"}, kind="loan_receivable")
    F = W.ids_two = {"lent": W.acid("lent"), "party": W.party["two"], "own_party": W.party["one"], "card": next(W19.acc_id[k] for k, x in sorted(H.acs.items()) if x["kind"] == "credit_card"),
                      "account": W.acc["two"], "ac": W.acid("two"), "own_ac": W.acid("one")}
    for who, n in (("two", "two"), ("owner", "owner")):
        c, a, mark = W.cred[who], W.acid(n), f"Secret{who.capitalize()}"
        j = W.spend(who, n, 71.93, "2026-02-03", f"{mark} purchase")
        W.spend(who, n, 71.93, "2026-03-03", f"{mark} purchase")
        H.cmd(c, "correct_transaction", journal_id=j, reason=f"{mark} reason", replacement={"transaction_date": "2026-02-03", "description": f"{mark} again",
                                                                                          "lines": W.lines(n, 72.94)})
        u = H.cmd(c, "open_unresolved", account_currency_id=a, amount="-83.05", transaction_date="2026-04-02", description=f"{mark} unexplained")
        H.cmd(c, "set_unresolved_note", clearing_item_id=u["clearing_item_id"], note=f"{mark} note", base_version=0)
        rc = H.cmd(c, "record_receipt", account_currency_id=a, purchase_date="2026-02-05", amount="19.37", ledger_account_id=g, description=f"{mark} receipt",
                   photo_sha256=digest(mark))
        d = H.cmd(c, "draft_create_transaction", account_currency_id=a, transaction_date="2026-05-02", description=f"{mark} draft",
                  economic_type="consumption_expense", amount="-41.41", counter_ledger_account_id=g)
        H.q(c, "draft_get_for_confirmation", plan_id=d["plan_id"])
        p = H.cmd(c, "draft_statement", account_currency_id=a, period_from="2026-06-01", period_to="2026-06-30", opening_balance="6000.00",
                  closing_balance="5911.11", sign_convention="asset_positive",
                  lines=[{"date": "2026-06-05", "amount": "-88.89", "description": f"{mark} statement line", "counter_ledger_account_id": g}])
        H.q(c, "draft_get_for_confirmation", plan_id=p["plan_id"])
        pr = H.cmd(c, "propose_account_from_statement", **H.inst("Synthetic Bank"), kind="bank_deposit", account_last4="7391" if who == "two" else "7392", currency="CAD")
        H.cmd(c, "record_observation", account_currency_id=a, source="MEMBER", observed_at="2026-03-31T23:59:59-04:00", amount="6543.21")
        jb = H.cmd(c, "onboarding_create_job", title=f"{mark} history", scope={"start_policy": "earliest_evidence"})
        H.q(c, "onboarding_job", job_id=jb["job_id"])
        b = H.cmd(c, "intake_open_batch", title=f"{mark} intake", selection={"years": [YEAR]})
        H.cmd(c, "intake_register_files", batch_id=b["batch_id"], files=[{"file_hash": digest(mark + "file"), "media_type": "application/pdf", "size_bytes": 60,
                                                                         "channel": "drive", "origin_id": f"drive:{mark}"}])
        H.q(c, "intake_batch", batch_id=b["batch_id"])
        s = H.cmd(c, "create_report_snapshot", report_code="RP-01", params={"as_of": "2026-06-30"})
        H.q(c, "snapshot_status", snapshot_id=s["snapshot_id"])
        H.q(c, "replay_snapshot", snapshot_id=s["snapshot_id"], recompute=True)
        bot = W.ai(who, [n])
        ss = H.cmd(bot, "ai_session_start", log_month="2026-12", log_revision_id="r1", log_export_sha256=digest("log" + mark))
        H.cmd(c, "fx_valuation_run", base="USD", quote="CAD", date="2026-01-30", amount="617.13", basis="reference")
        H.cmd(c, "create_party", kind="person", display_name=f"{mark} friend")
        H.cmd(c, "set_my_ai", ai_host="chatgpt", ai_note=f"{mark} assistant")
        H.q(c, "f2_transactions", account_currency_id=a, date_from="2026-01-01", date_to="2026-12-31")
        H.q(c, "evidence_trace", journal_id=j)
        H.q(c, "transaction_taxpayer", journal_id=j)
        house(W, who, a, f"{mark} house", g)
        ho = H.cmd(c, "handoff_prepare", journal_id=j, recipient={"label": f"{mark} recipient", "system_code": "TCFO"})
        H.q(c, "audit_trail", limit=50)
        H.q(c, "review_queue")
        H.q(c, "notifications")
        if who == "two":
            F.update(journal=j, plan=p["plan_id"], item=u["clearing_item_id"], receipt=rc["receipt_id"], proposal=pr["proposal_id"], job=jb["job_id"],
                     batch=b["batch_id"], file=digest(mark + "file"), session=ss["session_id"], connection=bot["connection_id"], message=ho["message_id"])
    for who, n in (("two", "two"), ("owner", "owner")):
        H.cmd(own, "record_tax_slip", taxpayer_party_id=W.party[who], tax_year=2025, slip_type="T5", account_id=W.acc[n], currency="CAD",
              amounts={"interest": "64.21"}, evidence_ref={"doc": f"synthetic-slip-{who}"})
        H.cmd(own, "file_tax_document", doc_class="NOA", taxpayer_party_id=W.party[who], tax_year=2025, issued_on="2026-05-01", evidence_ref={"doc": f"synthetic-noa-{who}"})
        H.q(own, "tax_documents", taxpayer_party_id=W.party[who])
        H.q(own, "rp16_tax_income", tax_year=2025, taxpayer_party_id=W.party[who])
    H.cmd(own, "record_owner_authorization", action="RESET", authorized_on="2026-12-25", reference="Synthetic Owner instruction", note="Synthetic, test only")
    H.worker.call("wrk_recurring_tick", {"now": "2026-03-19T09:00:00Z"})
    F["notice"] = H.q(own, "notifications")["notifications"][0]["notification_id"]
    return W19


@R.case("AT-BR-S42", "classified")
def s40_classified(server, fx, exp):
    W = Fam(server)
    try:
        have = {r[0] for r in W.sql("select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'bnx' "
                                    "and p.proname ~ '^(q|cmd)_' and has_function_privilege('bnx_app', p.oid, 'execute')")}
        cl = classes()
        listed = [f for v in cl.values() for f in v]
        e = {"not_classified": [], "classified_but_gone": [], "listed_twice": []}
        a = {"not_classified": sorted(have - set(listed)), "classified_but_gone": sorted(set(listed) - have),
             "listed_twice": sorted({f for f in listed if listed.count(f) > 1})}
        R.compare(e, a, sorted(e))
        return {"expected": e, "actual": a, "negative": {}, "functions": len(have), "db": W.H.br_db, "schema_version": R.schema_version(server, W.H.br_db)}
    finally:
        W.close()


@R.case("AT-BR-S42", "owner_only")
def s40_owner_only(server, fx, exp):
    """an Owner function refuses a member with FORBIDDEN_ROLE whatever the body holds, and an AI of the member with a refusal too"""
    W = Fam(server)
    try:
        bot = W.ai("one", ["one", "joint"])
        bodies = [{"idempotency_key": "tst-abcdefghijkl"}, {"idempotency_key": "tst-abcdefghijkl", "account_id": W.acc["two"], "member_id": W.member["two"], "taxpayer_party_id": W.party["two"]}]
        e, a = {}, {}
        for f in classes()["owner_only"]:
            for i, b in enumerate(bodies):
                e[f"{f}.{i}"], a[f"{f}.{i}"] = "FORBIDDEN_ROLE", W.attempt(W.cred["one"], f, b)[0]
                c = W.attempt(bot, f, b)[0]
                e[f"{f}.{i}.ai"], a[f"{f}.{i}.ai"] = "refused", "refused" if c in ("FORBIDDEN_ROLE", "FORBIDDEN_CHANNEL", "SCOPE_NOT_CONSENTED") else c
        R.compare(e, a, sorted(e))
        return {"expected": e, "actual": a, "negative": {}, "db": W.H.br_db, "schema_version": R.schema_version(server, W.H.br_db)}
    finally:
        W.close()


@R.case("AT-BR-S42", "isolation")
def s40_isolation(server, fx, exp):
    W = Fam(server)
    try:
        s19 = json.load(open(os.path.join(R.FIXTURES, "S19_reports.json")))
        shared_history(W, s19)
        ids = own_history(W)
        me = {"app": W.cred["one"], "ai": W.ai("one", ["one", "joint"])}
        W.H.cmd(me["ai"], "ai_session_start", log_month="2026-12", log_revision_id="r1", log_export_sha256=digest("log"))
        rd = reads(W, ids)

        def answers():
            return {(ch, f, i): W.attempt(c, f, b) for ch, c in me.items() for i, (f, b) in enumerate(rd)}
        before = answers()
        known = {v for c, r in before.values() for v in leaves(r)}
        known |= {v for f, b in rd for v in leaves(b)}
        orig = W.record()
        others(W, server, s19)
        W.H.app.call = orig
        after = answers()
        moved = {}
        for k in before:
            x, y = [(c, calm(r)) for c, r in (before[k], after[k])]
            if x != y:
                moved[f"{k[1]} {json.dumps(rd[k[2]][1])[:80]} [{k[0]}]"] = [x, y]
        # every call of the others, by member One: refused, or without anything that was not known to member One
        shared = {str(r[0]) for r in W.sql("select id from bnx.institution union all select id from bnx.ledger_account where kind in ('income', 'expense') "
                                           "union all select id from bnx.institution_discovery_candidate")} | {W.H._inst[k] for k in W.H._inst}
        foreign = {u for f, b, r in W.log for u in UUID.findall(json.dumps([b, r]))} - {u for v in known for u in UUID.findall(v)} - shared
        # what the others wrote (names, descriptions, last four, amounts) and every figure they were answered; code words are not data
        texts = ({v for f, b, r in W.log for v in leaves(b) if (len(v) >= 5 or re.fullmatch(r"\d{4}", v)) and not re.fullmatch(r"[A-Z_]+", v)}
                 | {v for f, b, r in W.log for v in leaves(r) if re.fullmatch(r"-?\d+\.\d+", v) or "Secret" in v}) - known
        texts = {v for v in texts if not UUID.fullmatch(v) and not v.startswith("tst-")}

        def tells(ans, asked):
            got = json.dumps(ans) if not isinstance(ans, str) else ans
            return sorted(v for v in texts | foreign if v not in asked and re.search(r"(?<![\w.])" + re.escape(v) + r"(?![\w.]*\w)", got))
        leak, oracle, done, n = {}, {}, {}, 0
        cl = classes()
        open_to = set(cl["own_data"] + cl["shared_reference"])
        for f, b, r in W.log:
            shape = (f, json.dumps(sorted(b)))
            done[shape] = done.get(shape, 0) + 1
            if done[shape] > 4 or f not in open_to:
                continue
            asked = set(leaves(b))
            hidden = [u for u in UUID.findall(json.dumps(b)) if u in foreign]
            rnd = json.dumps(b)
            for u in set(hidden):
                rnd = rnd.replace(u, str(uuid.uuid4()))
            for ch, c in me.items():
                n += 1
                b2 = dict(b, idempotency_key="tst-" + "abcdefghijkl") if "idempotency_key" in b else b
                code, ans = W.attempt(c, f, b2)
                told = tells(ans, asked)
                if told:
                    leak[f"{f} [{ch}] {code}"] = {"body": b, "told": told[:12]}
                if hidden and code == "ok" and f.startswith("cmd_"):
                    leak[f"{f} [{ch}] accepted"] = {"body": b, "answer": json.dumps(ans)[:400]}
                if hidden:
                    code2, ans2 = W.attempt(c, f, json.loads(rnd) | ({"idempotency_key": "tst-abcdefghijkl"} if "idempotency_key" in b else {}))
                    if (code, ans if code != "ok" else "") != (code2, ans2 if code2 != "ok" else ""):
                        oracle[f] = [ch, code, str(ans)[:200], code2, str(ans2)[:200], json.dumps(b)[:200]]
        # the member functions the history does not use, with member Two's records
        more, called = rest(W.ids_two, W.cat[("expense", "CAD", "Groceries")]), {f for f, b, r in W.log} | {f for f, b in rd}
        gap = sorted(set(cl["own_data"]) - called - set(more) - MAKES_OWN)
        passed = {}
        for f, b in more.items():
            for ch, c in me.items():
                n += 1
                code, ans = W.attempt(c, f, dict(b, idempotency_key="tst-abcdefghijkl"))
                if code not in REFUSED:
                    passed[f"{f} [{ch}]"] = [code, str(ans)[:200]]
                elif tells(ans, set(leaves(b))):
                    leak[f"{f} [{ch}] {code}"] = {"body": b, "told": tells(ans, set(leaves(b)))}
        e = {"answers_changed_by_others": [], "not_refused": [], "function_never_tried": [], "told_to_member_one": [], "existence_told": []}
        a = {"answers_changed_by_others": sorted(moved), "not_refused": sorted(f"{k}: {v}" for k, v in passed.items()), "function_never_tried": gap, "told_to_member_one": sorted(leak), "existence_told": sorted(set(oracle) - TOLD_APART)}
        res = {"expected": e, "actual": a, "negative": {}, "reads": len(before), "calls_repeated": n, "functions_repeated": len({f for f, _, _ in W.log if f in open_to}),
               "db": W.H.br_db, "schema_version": R.schema_version(server, W.H.br_db)}
        if os.environ.get("BNX_FAM_DEBUG"):
            json.dump({"not_called": sorted(set(cl["own_data"]) - {f for f, b in rd} - {f for f, b, r in W.log}), "not_in_burst": sorted(set(cl["own_data"]) - {f for f, b, r in W.log}), "moved": moved, "leak": leak, "oracle": oracle, "ok_reads": sorted({k[1] + " " + v[0] for k, v in before.items() if v[0] != "ok"})},
                      open(os.environ["BNX_FAM_DEBUG"], "w"), indent=1, default=str)
        R.compare(e, a, sorted(e))
        return res
    finally:
        W.close()


@R.case("AT-BR-S42", "holder_access")
def s40_holder_access(server, fx, exp):
    """BR-MEM-2: view, entry and posting follow the recorded holder at the next request; the Owner reaches every account"""
    W = Fam(server)
    H, neg = W.H, {}
    e, a = {}, {}

    def see(step, **want):
        for who in ("owner", "one", "two"):
            e[f"{step}.{who}"], a[f"{step}.{who}"] = json.dumps(want[who], sort_keys=True), json.dumps(W.reach(who), sort_keys=True)
    try:
        every = {n: True for n in ("joint", "one", "owner", "two")}
        see("start", owner=every, one={"joint": True, "one": True}, two={"joint": True, "two": True})
        # a new account of the Owner is nobody else's; 'household' shows it to everybody, to look at
        W.account("plain"); W.account("shown", visibility="household")
        every.update(plain=True, shown=True)
        see("new", owner=every, one={"joint": True, "one": True, "shown": False}, two={"joint": True, "two": True, "shown": False})
        # a member opens an account: their own from the start, and the Owner's to see
        W.account("mine", cred=W.cred["one"])
        every["mine"] = True
        see("member_opens", owner=every, one={"joint": True, "mine": True, "one": True, "shown": False}, two={"joint": True, "two": True, "shown": False})
        own = H.q(W.cred["one"], "rp01_ownership", as_of="2026-06-30", date_from="2025-01-01")
        neg["a member's new account: holder recorded"] = [str(x) for x in W.sql("select kind, share, evidence_kind from bnx.account_ownership_event where account_id = %s", W.acc["mine"])]
        # the holder changes: Two leaves the joint account
        W.holders("joint", {"one": "100"}, since="2026-01-01", ended=["two"])
        see("holder_leaves", owner=every, one={"joint": True, "mine": True, "one": True, "shown": False}, two={"shown": False, "two": True})
        neg["posting after leaving"] = refused(W.spend, "two", "joint", 5, "2026-02-02", "x")
        # a change with a later date takes effect on that day
        W.holders("owner", {"two": "50", "owner": "50"}, since="2027-03-01")
        see("later_date_before", owner=every, one={"joint": True, "mine": True, "one": True, "shown": False}, two={"shown": False, "two": True})
        H.worker.call("wrk_recurring_tick", {"now": "2027-03-01T12:00:00Z"})
        see("later_date_after", owner=every, one={"joint": True, "mine": True, "one": True, "shown": False}, two={"owner": True, "shown": False, "two": True})
        # what the Owner gave stays when a holder record comes and goes
        H.cmd(H.owner, "set_grant", member_id=W.member["two"], account_id=W.acc["plain"], can_view=True, can_post=False)
        see("given", owner=every, one={"joint": True, "mine": True, "one": True, "shown": False}, two={"owner": True, "plain": False, "shown": False, "two": True})
        for who, n, code in ((W.member["one"], "one", "HOLDER_ACCESS"), (H.owner_id, "two", "OWNER_ACCESS")):
            r = refused(H.cmd, H.owner, "set_grant", member_id=who, account_id=W.acc[n], can_view=True, can_post=False)
            e[f"reduce.{code}"], a[f"reduce.{code}"] = code, r[1]
        # an account that is in the ledger already is not opened again by somebody who does not see it
        W.account("lastfour", masked_display="****4242")
        r = refused(W.account, "again", cred=W.cred["one"], masked_display="****4242")
        e["open_twice"], a["open_twice"] = "ACCOUNT_EXISTS", r[1]
        neg["open twice: what is told"] = r
        r = refused(W.account, "again", cred=W.cred["one"], visibility="household")
        e["member_shows_all"], a["member_shows_all"] = "FORBIDDEN_ROLE", r[1]
        # suspension ends the access; coming back brings the holder's access as of that day
        H.cmd(H.owner, "set_member_state", member_id=W.member["one"], state="suspended")
        e["suspended"], a["suspended"] = "UNAUTHENTICATED", refused(H.q, W.cred["one"], "whoami")[1]
        R.compare(e, a, sorted(e))
        return {"expected": e, "actual": a, "negative": neg, "ownership_view": len(own["rows"]) if "rows" in own else None, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        W.close()


@R.case("AT-BR-S42", "self_grant")
def s40_self_grant(server, fx, exp):
    """nobody but the Owner widens access: not by a grant, not by naming themselves a holder, not on a joint account"""
    W = Fam(server)
    H = W.H
    try:
        me, e, a = W.cred["one"], {}, {}
        bot = W.ai("one", ["one", "joint"])
        grants0 = W.sql("select member_id::text, account_id::text, can_view, can_post, source from bnx.account_grant order by 1, 2")
        own0 = W.sql("select count(*) from bnx.account_ownership_event")

        def hold(n, *ev, cred=me):
            return refused(H.cmd, cred, "record_ownership", account_id=W.acc[n], events=[
                {"party_id": W.party[p], "kind": "legal_owner", "event": k, "effective_from": "2026-01-01", **({"share": s} if k == "set" else {})} for p, k, s in ev])[1]
        tries = {
            "grant self": (refused(H.cmd, me, "set_grant", member_id=W.member["one"], account_id=W.acc["two"], can_view=True, can_post=True)[1], "FORBIDDEN_ROLE"),
            "grant self (AI)": (refused(H.cmd, bot, "set_grant", member_id=W.member["one"], account_id=W.acc["two"], can_view=True, can_post=True)[1], "FORBIDDEN_CHANNEL"),
            "holder of Two's account": (hold("two", ("one", "set", "100")), "NOT_FOUND"),
            "holder of the Owner's account": (hold("owner", ("one", "set", "50")), "NOT_FOUND"),
            "holder through the AI": (hold("one", ("one", "set", "100"), cred=bot), "FORBIDDEN_CHANNEL"),
            "whole joint account": (hold("joint", ("two", "ended", None), ("one", "set", "100")), "FORBIDDEN_ROLE"),
            "own account to a person not seen": (refused(H.cmd, me, "record_ownership", account_id=W.acc["one"], events=[
                {"party_id": str(uuid.uuid4()), "kind": "legal_owner", "event": "set", "share": "10", "effective_from": "2026-01-01"}])[1], "VALIDATION_FAILED"),
            "suspend another": (refused(H.cmd, me, "set_member_state", member_id=W.member["two"], state="suspended")[1], "FORBIDDEN_ROLE"),
            "invite": (refused(H.cmd, me, "invite_member", display_name="Test Member Three", role="admin", google_sub="g-three")[1], "FORBIDDEN_ROLE"),
        }
        for k, (got, want) in tries.items():
            e[k], a[k] = want, got
        e["grants unchanged"], a["grants unchanged"] = True, W.sql("select member_id::text, account_id::text, can_view, can_post, source from bnx.account_grant order by 1, 2") == grants0
        e["holders unchanged"], a["holders unchanged"] = True, W.sql("select count(*) from bnx.account_ownership_event") == own0
        # their own account they describe themselves (its holder record stays theirs, from an earlier day)
        r = H.cmd(me, "record_ownership", account_id=W.acc["one"], events=[{"party_id": W.party["one"], "kind": "beneficial_owner", "event": "set", "share": "100",
                                                                            "effective_from": "2025-01-01"}])
        e["own account"], a["own account"] = True, bool(r)
        # an administrator reaches what they were given, and gives nothing to themselves
        adm = H.cmd(H.owner, "invite_member", display_name="Test Admin", role="admin", google_sub="g-admin")["member_id"]
        A = H.login("g-admin")
        for k, who, n, want in (("admin: account not seen", W.member["two"], "one", "NOT_AVAILABLE"), ("admin: self", adm, "two", "NOT_AVAILABLE")):
            e[k], a[k] = want, refused(H.cmd, A, "set_grant", member_id=who, account_id=W.acc[n], can_view=True, can_post=True)[1]
        e["admin sees nothing"], a["admin sees nothing"] = [], H.q(A, "ledger_accounts")["accounts"]
        R.compare(e, a, sorted(e))
        return {"expected": e, "actual": a, "negative": {}, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        W.close()


@R.case("AT-BR-S42", "draft_both")
def s40_draft_both(server, fx, exp):
    """Owner, 2026-12-25 05:47 UTC: a draft the AI prepared for a member's account is with the member and with the Owner; either of
    them confirms or rejects it, once. Nobody else has it, and no second confirmation posts it again."""
    W = Fam(server)
    H, e, a = W.H, {}, {}
    try:
        g = W.cat[("expense", "CAD", "Groceries")]
        bots = {"owner": W.ai("owner", ["one", "two", "joint", "owner"]), "one": W.ai("one", ["one", "joint"])}
        first = {"owner": "one", "one": "owner"}

        def draft(by, n, amount):
            return H.cmd(bots[by], "draft_create_transaction", account_currency_id=W.acid(n), transaction_date="2026-05-02", description="Prepared by the AI",
                         economic_type="consumption_expense", amount=f"{-amount:.2f}", counter_ledger_account_id=g)

        def queue(who, p):
            return [x["approvable_by_me"] for x in H.q(W.cred[who], "review_queue")["plans"] if x["plan_id"] == p["plan_id"]]

        def approve(who, p):
            return refused(C4.approve, H, W.cred[who], p)[1]

        def posted(p):
            return W.sql("select count(*) from bnx.posting_plan_item i join bnx.journal_entry j on j.id = i.posted_journal_id where i.plan_id = %s", p["plan_id"])[0][0]
        amount = 10
        for by in ("owner", "one"):                      # whose AI prepared it
            for who in ("one", "owner"):                 # who confirms first
                k, amount = f"{by}'s AI, {who} confirms", amount + 1
                p = draft(by, "one", amount)
                e[k + ": in the review of"], a[k + ": in the review of"] = {"one": [True], "owner": [True], "two": []}, {x: queue(x, p) for x in ("one", "owner", "two")}
                C4.approve(H, W.cred[who], p)
                other = first[who]
                e[k + ": the other before posting"], a[k + ": the other before posting"] = "PLAN_NOT_APPROVABLE", approve(other, p)
                e[k + ": posted"], a[k + ": posted"] = "activated", C4.run_plan(H, p["plan_id"])[-1]
                e[k + ": the other after posting"], a[k + ": the other after posting"] = "PLAN_NOT_APPROVABLE", approve(other, p)
                e[k + ": rejected after posting"], a[k + ": rejected after posting"] = "PLAN_NOT_REVISABLE", refused(H.cmd, W.cred[other], "withdraw_plan", plan_id=p["plan_id"])[1]
                e[k + ": journals"], a[k + ": journals"] = 1, posted(p)
                d = H.q(W.cred[other], "draft_get_for_confirmation", plan_id=p["plan_id"])
                e[k + ": shown to the other"], a[k + ": shown to the other"] = [False, True, W.sql("select display_name from bnx.member where id = %s", W.member[who] if who == "one" else H.owner_id)[0][0]], \
                    [d["approvable_by_me"], d["posted"], d["decided_by"]]
        for who in ("one", "owner"):                     # rejected by one of them: the other cannot post it
            p, other = draft("owner", "one", 20), first[who]
            H.cmd(W.cred[who], "withdraw_plan", plan_id=p["plan_id"])
            e[f"{who} rejects"], a[f"{who} rejects"] = ["PLAN_NOT_APPROVABLE", 0, []], [approve(other, p), posted(p), queue(other, p)]
        # nobody else
        p = draft("owner", "one", 30)
        e["member Two confirms"], a["member Two confirms"] = "PLAN_NOT_APPROVABLE", approve("two", p)
        e["member Two rejects"], a["member Two rejects"] = "NOT_AVAILABLE", refused(H.cmd, W.cred["two"], "withdraw_plan", plan_id=p["plan_id"])[1]
        # a joint account: both holders and the Owner
        p = draft("owner", "joint", 31)
        e["joint"], a["joint"] = [[True]] * 3, [queue(x, p) for x in ("one", "two", "owner")]
        # both at the same moment: exactly one of them
        import threading
        won = []
        for i in range(5):
            p, res = draft("owner", "one", 40 + i), {}
            gate = threading.Barrier(2)

            def go(who):
                with psycopg.connect(h.dsn(server, "bnx_app", H.br_db), autocommit=True) as cx:
                    gate.wait()
                    try:
                        cx.execute("select bnx.cmd_approve_plan(%s::jsonb, %s::jsonb)", (json.dumps(W.cred[who]), json.dumps(
                            {"idempotency_key": new_key(), "plan_id": p["plan_id"], "plan_hash": p["plan_hash"], "scope_digest": p["scope_digest"]})))
                        res[who] = "ok"
                    except psycopg.Error as x:
                        res[who] = x.diag.message_primary
            ts = [threading.Thread(target=go, args=(w,)) for w in ("one", "owner")]
            [t.start() for t in ts]; [t.join() for t in ts]
            C4.run_plan(H, p["plan_id"])
            won.append([sorted(res.values()), posted(p)])
        e["at the same moment"], a["at the same moment"] = [[["PLAN_NOT_APPROVABLE", "ok"], 1]] * 5, won
        R.compare(e, a, sorted(e))
        return {"expected": e, "actual": a, "negative": {}, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        W.close()
