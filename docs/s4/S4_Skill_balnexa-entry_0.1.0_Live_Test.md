# Skill balnexa-entry 0.1.0 — live test on V1.0-R10 (2026-11-22)

`DRAFT — AI-generated` (Claude). Authoritative once the Owner confirms it.

| Field | Value |
|---|---|
| Skill | `skills/balnexa-entry/SKILL.md` 0.1.0, 10607 bytes, SHA-256 `0fa57754b7f1e54dae8010ff3efddcbe30d40cd976976a213f0e8fc080fdfa62` |
| Instance | balnexa-test, release V1.0-R10, schema head 9049, synthetic data only |
| Runtime AI | Claude Code acting as the AI host through the Balnexa_Test connector (OD-LIVE-3); the Owner only approved in the app |
| Authority | OD-ENT-1 (W2 covers money no statement shows; after 9049 also accounts with statements, linked later by `matches_journal_id`); Owner "继续" 2026-11-22 07:51 |

## Cases

| Case | Member input | Skill path | Result |
|---|---|---|---|
| T1 | Lunch 23.40, Cafe Synthetic, on the Mastercard, 2027-03-05 | steps 2–6: card ••••7712; `BEFORE_OPENING` no; last statement ends 2027-02-28, so the date is not covered; F2 ±7 days has no same amount; `create_transaction` `consumption_expense` −23.40, Restaurants | plan f914b8d9, all checks ok; Owner approved; activated, ledger version 21 |
| T2 | Coffee 8.75, Tim Hortons, on the card, 2027-02-26 | step 4: the date lies in the Feb 2027 statement (activated); F2 shows TIM HORTONS 8.75 on 2027-02-26 | stopped; no write (correct) |
| T3 | Vegetables 15.00 at the farmers market, cash, 2027-03-06 | Cash wallet created by the Owner (opening 200.00 on 2027-03-01) and added to the connection with **Add accounts** (9049, ISS-015 verified live); no statements; `create_transaction` −15.00, Groceries | plan 1e2dc10f, all checks ok; waiting for approval |
| T4 | Card payment 23.40 from chequing, 2027-03-15 | step 3 both accounts open; chequing statement ends 2026-11-15; `create_transfer` `card_repayment` | plan 2e5b4a6a, all checks ok; Owner approved; activated, ledger version 22 |
| T5 | Taxi 12.00 cash, 2027-02-20 | step 3: `fin.balances.as_of` Cash wallet on 2027-02-20 = `BEFORE_OPENING` | stopped; no write (correct) |

## Finding

ISS-20261122-018 (OPEN): a transaction or transfer draft dated inside the period of an approved or posted statement of the same account passes every database check (V-05 is for statement drafts only) and would be counted twice once approved. Only the skill's step 4 prevents it today. Proposed fix: a database check in the next release.
