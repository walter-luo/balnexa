# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
"""WP8 cases: currency conversion at the settlement rate with a separate fee, and reference valuation (BR-ACC-7) through the
app commands record_fx_quote and record_fx_conversion (9064) and the reports RP-01, RP-13 and F3. Expected values come only
from tests/oracle/br_oracle.py over the committed fixture."""
from decimal import Decimal

import br_oracle
import run_br_acceptance as R
import br_cases_wp2 as W2
import run_s4_core1 as C1
import run_s4_core25 as C25


def apply(H, e):
    t = e["type"]
    if t == "reference_quote":
        assert e["quote"] == "CAD" and e["source"] == "BoC Valet", e      # CR-10 decision B: reference rates come from the Bank
        return H.bank_rate(e["base"], e["as_of"], e["rate"])
    if t == "fx_conversion":
        f, to = H.acs[e["from"]], H.acs[e["to"]]
        kw = dict(from_account_currency_id=f["account_currency_id"], to_account_currency_id=to["account_currency_id"],
                  from_amount=e["from_amount"], to_amount=e["to_amount"], settlement_rate=e["settlement_rate"],
                  transaction_date=e["date"], description="Synthetic conversion", source=e["source"],
                  evidence_ref={"doc": "synthetic-conversion-advice"})
        if e.get("fee"):
            kw.update(fee_amount=e["fee"], fee_ledger_account_id=W2.category(H, "expense", "Bank fees", to["currency"]))
        H.conv = H.cmd(H.owner, "record_fx_conversion", **kw)
        return H.conv
    return W2.apply(H, e)


@R.case("AT-BR-S05", "worked", "S05_worked.json")
def s05(server, fx, exp):
    H = W2.world(server, fx)
    try:
        act, vals = {}, {}
        for e in fx["events"]:
            if e["type"] == "value":
                rep = H.q(H.owner, "rp13_currency_position", as_of=e["at"], reporting_currency=e["reporting"])
                p = next(x for x in rep["positions"] if x["currency"] == e["currency"])
                vals[e["name"]] = {"known_net": f"{Decimal(p['known_net']):.2f}", "rate": p["rate"] and str(Decimal(p["rate"]).normalize()),
                                   "rate_date": p["rate_date"], "rate_quality": p["rate_quality"], "rate_source": p["rate_source"],
                                   "value": p["value"] and f"{Decimal(p['value']):.2f}"}
            else:
                apply(H, e)
        obs = W2.observe(H, fx, fx["as_of"], "2026-01-01")
        act.update({f"final.{k}": v for k, v in obs.items()})
        act.update({f"valuation.{n}.{k}": v for n, r in vals.items() for k, v in r.items()})
        e_flat = {f"final.balances.{k}": v for k, v in exp["final"]["balances"].items()}
        for cur, t in exp["final"]["by_currency"].items():
            e_flat.update({f"final.by_currency.{cur}.{k}": v for k, v in t.items()})
        e_flat.update({f"valuation.{n}.{k}": v for n, r in exp["valuation"].items() for k, v in r.items()})
        keys = sorted(set(fx["literal"]) | {"valuation.V_before.rate", "valuation.V_before.rate_source", "valuation.V_before.known_net",
                                             "valuation.V_after.known_net", "final.by_currency.CAD.known_net", "final.by_currency.USD.known_net"})
        R.compare(e_flat, act, keys)
        # currency bridges, fee, basis, source and dates of the conversion; no valuation posting and no FX income
        rep = H.q(H.owner, "rp13_currency_position", as_of=fx["as_of"], date_from="2026-03-01", reporting_currency="CAD")
        c = rep["conversions"]
        legs = sorted((g["currency"], g["kind"], f"{Decimal(g['amount']):.2f}") for g in c[0]["legs"]) if c else []
        with H.definer() as cx:
            other = cx.execute("select count(*) from bnx.journal_entry where economic_type not in ('opening_balance','fx_conversion')").fetchone()[0]
        conv = {"count": len(c), "settlement_rate": c and str(Decimal(c[0]["settlement_rate"]).normalize()), "from": c and
                (c[0]["from_currency"], f"{Decimal(c[0]['from_amount']):.2f}"), "source": c and c[0]["rate_source"],
                "date": c and str(c[0]["transaction_date"]), "legs": legs, "other_journals": other}
        want = {"count": 1, "settlement_rate": "1.35", "from": ("USD", "100.00"), "source": "Synthetic settlement", "date": "2026-03-05",
                "legs": sorted([("USD", "asset", "-100.00"), ("USD", "fx_trading", "100.00"), ("CAD", "fx_trading", "-135.00"),
                                ("CAD", "asset", "135.00"), ("CAD", "expense", "2.00"), ("CAD", "asset", "-2.00")]),
                "other_journals": 0}
        R.compare(want, conv, sorted(want))
        f, to = H.acs["D"]["account_currency_id"], H.acs["A"]["account_currency_id"]
        bad = dict(from_account_currency_id=f, to_account_currency_id=to, from_amount="1.00", to_amount="1.35", settlement_rate="1.35",
                   transaction_date="2026-03-06", description="Synthetic", evidence_ref={"doc": "x"})
        refused = {"amounts disagree with the rate": C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_fx_conversion", **dict(bad, to_amount="1.36")),
                   "same currency": C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_fx_conversion", **dict(bad, to_account_currency_id=f)),
                   "no evidence": C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "record_fx_conversion", **{k: v for k, v in bad.items() if k != "evidence_ref"})}
        return {"expected": {k: e_flat[k] for k in keys} | {"conversion": want}, "actual": {k: act.get(k) for k in keys} | {"conversion": conv},
                "negative": {"no_valuation_or_fx_income_journal": other == 0, "refused": refused}, "db": H.br_db,
                "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()


@R.case("AT-BR-S25", "contexts", "S25_fx_contexts.json")
def s25(server, fx, exp):
    """Settlement, reference and tax bases of USD/CAD side by side (135/136/137 for USD 100) with rate date, basis and
    source; a holiday recorded MISSING leaves every basis flagged and null; a valuation run with an authorized override
    returns 138 for that run only and keeps the original rate, the actor and the reason. Expected: br_oracle.fx_contexts()."""
    want = exp["fx"]
    H = W2.world(server, fx)
    try:
        for q in fx["fx"]["quotes"]:
            kw = dict(base=q["base"], quote=q["quote"], as_of=q["as_of"], quality=q["quality"], source=q["source"])
            if q["quality"] != "MISSING":
                kw["rate"] = q["rate"]
            if q["quality"] == "EVIDENCED_SETTLEMENT":
                kw["evidence_ref"] = {"doc": "synthetic-conversion-advice"}
            if q["quality"] == "REFERENCE":                                  # CR-10 decision B: reference rates come from the Bank
                assert q["quote"] == "CAD" and q["source"] == "BoC Valet", q
                H.bank_rate(q["base"], q["as_of"], q["rate"])
                continue
            H.cmd(H.owner, "record_fx_quote", **kw)
        act = {"queries": {}, "runs": {}}
        for name, qy in fx["fx"]["queries"].items():
            r = H.q(H.owner, "fx_contexts", base=qy["base"], quote=qy["quote"], date=qy["date"], amount=qy["amount"])["contexts"]
            act["queries"][name] = {k: {"rate": r[k]["rate"], "amount": r[k]["amount"], "rate_date": r[k]["rate_date"],
                                        "source": r[k]["source"] if r[k]["rate"] is not None else None, "quality": r[k]["quality"]}
                                    for k in ("settlement", "reference", "tax")}
        neg = {}
        _, bearer = C25.ai(H, [H.acs["A"]["account_currency_id"]])
        run0 = fx["fx"]["runs"][0]
        args = {k: run0[k] for k in ("base", "quote", "date", "amount", "basis")}
        neg["ai host override"] = C1.expect_err(H.cmd, "FORBIDDEN_CHANNEL", bearer, "fx_valuation_run", override_rate="1.38", reason="x", **args)
        neg["member override"] = C1.expect_err(H.cmd, "FORBIDDEN_ROLE", H.member, "fx_valuation_run", override_rate="1.38", reason="x", **args)
        neg["override without reason"] = C1.expect_err(H.cmd, "VALIDATION_FAILED", H.owner, "fx_valuation_run", override_rate="1.38", **args)
        for run in fx["fx"]["runs"]:
            kw = {k: run[k] for k in ("base", "quote", "date", "amount", "basis")}
            if run.get("override_rate"):
                kw.update(override_rate=run["override_rate"], reason=run["reason"])
            res = H.cmd(H.owner, "fx_valuation_run", **kw)
            act["runs"][run["name"]] = {"result": res["result"], "original_rate": res["original"]["rate"],
                                        "override_rate": run.get("override_rate") and res["rate"], "reason": None}
        listed = {r["run_id"]: r for r in H.q(H.owner, "fx_valuation_runs")["runs"]}
        ov = [r for r in listed.values() if r["override_rate"] is not None]
        if len(ov) != 1 or ov[0]["actor"] != H.owner_id or ov[0]["original_rate"] != want["runs"]["override"]["original_rate"]:
            raise R.Mismatch(f"override run not kept with original, actor and reason: {ov}")
        act["runs"]["override"]["reason"] = ov[0]["reason"]
        neg["fin.fx.rate unchanged by the run"] = H.q(H.owner, "fx_rate", base="USD", quote="CAD", date="2025-06-30")["quality"]
        e_flat, a_flat = {}, {}
        for sect in ("queries", "runs"):
            for n, w in want[sect].items():
                for k, v in w.items():
                    if isinstance(v, dict):
                        for k2, v2 in v.items():
                            e_flat[f"{sect}.{n}.{k}.{k2}"] = v2
                            a_flat[f"{sect}.{n}.{k}.{k2}"] = act[sect][n][k][k2]
                    else:
                        e_flat[f"{sect}.{n}.{k}"] = v
                        a_flat[f"{sect}.{n}.{k}"] = act[sect][n][k]
        keys = sorted(e_flat)
        R.compare(e_flat, a_flat, keys)
        if neg["fin.fx.rate unchanged by the run"] != "EVIDENCED_SETTLEMENT":
            raise R.Mismatch("a valuation run changed the rate other readers see")
        return {"expected": e_flat, "actual": a_flat, "negative": neg, "db": H.br_db, "schema_version": R.schema_version(server, H.br_db)}
    finally:
        H.close()
