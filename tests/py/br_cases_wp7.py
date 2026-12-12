# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP7 cases: movements between the household and a company it deals with (BR-INST-6). The company is an outside party: its
accounts are never in the household ledger and its payments are classified by nature (salary = income, repayment of a loan =
principal), never as internal transfers. Expected values come only from tests/oracle/br_oracle.py."""
import run_br_acceptance as R
import br_cases_wp2 as W2

INTERNAL = ("internal_transfer", "interledger_transfer", "intra_household_loan", "intra_household_loan_repayment",
            "transfer_to_clearing", "clearing_resolution")


def run(server, fx, exp, keys):
    H = W2.world(server, fx)
    try:
        for e in fx["events"]:
            W2.apply(H, e)
        act = W2.observe(H, fx, fx["as_of"], "2026-01-01")
        e = W2.flat(exp)
        R.compare(e, act, keys)
        with H.definer() as cx:
            n_acc = cx.execute("select count(*) from bnx.account").fetchone()[0]
            n_led = cx.execute("select count(*) from bnx.ledger_account la join bnx.account_currency ac on ac.ledger_account_id = la.id").fetchone()[0]
            internal = cx.execute("select count(*) from bnx.journal_entry where economic_type::text = any(%s)", (list(INTERNAL),)).fetchone()[0]
            types = sorted(r[0] for r in cx.execute("select distinct economic_type::text from bnx.journal_entry where economic_type <> 'opening_balance'"))
        neg = {"household_accounts": n_acc, "account_ledger_accounts": n_led, "internal_classifications": internal, "types": types}
        want = {"household_accounts": len(fx["accounts"]), "account_ledger_accounts": len(fx["accounts"]), "internal_classifications": 0}
        R.compare(want, neg, sorted(want))
        return {"expected": {k: e[k] for k in keys} | want, "actual": {k: act.get(k) for k in keys} | neg, "negative": neg,
                "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S18", "receivable", "S18_receivable.json")
def s18_receivable(server, fx, exp):
    return run(server, fx, exp, ["balances.A", "balances.R", "by_currency.CAD.income", "by_currency.CAD.total_expense",
                                 "by_currency.CAD.known_net", "by_currency.CAD.assets"])


@R.case("AT-BR-S18", "payable", "S18_payable.json")
def s18_payable(server, fx, exp):
    return run(server, fx, exp, ["balances.A", "balances.P", "by_currency.CAD.income", "by_currency.CAD.total_expense",
                                 "by_currency.CAD.known_net", "by_currency.CAD.liabilities"])
