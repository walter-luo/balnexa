# Skill balnexa-reports 0.1.0 — live test on V1.0-R10 (2026-11-22)

`DRAFT — AI-generated` (Claude). Authoritative once the Owner confirms it.

| Field | Value |
|---|---|
| Skill | `skills/balnexa-reports/SKILL.md` 0.1.0, 8812 bytes, SHA-256 `ec352f75536822dd99c313ce30686a85d8f67b41c124ad41f8a1a06e2b201af7` |
| Instance | balnexa-test, release V1.0-R10, schema head 9049, synthetic data only; ledger version 25 |
| Runtime AI | Claude Code acting as the AI host through the Balnexa_Test connector (OD-LIVE-3) |
| Authority | W4 design (S4_AI_First_Workflows_Design §W4, B1/B4, OD-IO-4/5); Owner "继续" 2026-11-22 08:18 |

## Cases

| Case | Request | Result |
|---|---|---|
| Q1 question | Groceries spending in February 2027 | F3 2027-02-01..28: Groceries 71.25 CAD, ledger version 25; answered in the conversation, not saved (OD-IO-5) |
| Q2 question | What is owed on the card at the end of March 2027 | F6 as of 2027-03-31: owed 119.89, latest statement 2027-02-28 closing 119.89, repayments_since_statement 23.40 (after the W2 test entries), DUE_DATE_NOT_MODELLED |
| R1 saved monthly report | February 2027 | F1, F3 (Feb and Jan), F5, F6, R09, F7 (card, chequing), F2, R-BAL snapshot `6061c3bb-ccea-4b24-9787-a4e1fea9f0da`; saved to `40-Reports/2027/02/`: Doc `2027-02_monthly_report`, Sheet `2027-02_monthly_report_tables` with the tool-call appendix (11 calls). Figures quoted as returned; the January comparison stated in words only (B1) |

## Findings

- ISS-20261122-019 (OPEN, LOW): R09 gives null opening, closing and reconciles for a whole currency when any account of it opens after the period start (Cash wallet, opening 2027-03-01); F1/F5 still give totals for the same date.
- Only `R-BAL` can be snapshotted (`cmd_create_report_snapshot` refuses other codes): the other reports of a saved report are reproducible only by their ledger version and arguments, recorded in the appendix.
- The chequing account's statements stop at 2026-11-15 (F7 gap 2026-10-02..10-31): reported to the member as a finding.
