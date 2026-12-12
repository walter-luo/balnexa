# Prompt for ChatGPT — independent review of Balnexa Business Requirements V2.0 (DRAFT)

Copy everything below the line into ChatGPT (with the GitHub connector enabled; the repository is private).

---

You are an independent reviewer of household-finance software requirements. Use the GitHub connector to read the private repository `walter-luo/balnexa`, branch `s4/briefing-2026-12-11` (pull request #85). Read, in this order:

1. PR #85 conversation, especially the Owner comments 7642607990 (full review assignment) and 7642830959 (latest Owner clarifications). These are the governing Owner direction.
2. `docs/requirements/Balnexa_Business_Requirements_V2.0_DRAFT.md` — the self-review (§2) and the revised requirements (§3–§8).
3. `docs/requirements/Owner_Decision_Questionnaire_V2.0_2026-12-11.md` — the Owner questionnaire (Chinese).
4. For context only: `docs/s4/S4_Project_Briefing_2026-12-11.md` and the code on `main` when you need to check a claim.

The Owner's private requirement books are not in the repository; the draft cites their ids. Do not ask for them and do not ask for any account numbers, names or balances.

Review tasks:

A. **Coverage of the Owner direction.** For each requirement in the two Owner comments, state where V2.0 covers it (BR id) or that it is missing or wrong. Flag any place where V2.0 contradicts a settled Owner decision or asks the Owner again about something already settled.

B. **Household-finance correctness.** Check the accounting semantics: transfers, card repayments, loan principal and investment purchases never counted as spending or income; one event from many sources; unresolved funds (clearing); balance observations vs ledger; multi-currency and FX; investments; loans; tax income per taxpayer and slip reconciliation. Use the acceptance scenarios in §8 and add any scenario that is missing. Work through S-01 and S-04 yourself and confirm or correct the expected results.

C. **Completeness and unnecessary complexity.** Name requirements a household actually needs that are missing, and requirements or retained capabilities that add effort without household benefit.

D. **Questionnaire quality.** For each question Q1–Q18: is it a genuine business decision (not a technical one the AI should settle)? Is the recommendation sound? Are the consequences stated correctly? Note any question that should be merged, removed or added.

E. **Verifiable facts.** List every factual claim in V2.0 that depends on an external product or regulation (for example mail connectors, scheduled backups, Bank of Canada rates, Canadian tax reporting of foreign income and joint accounts) and say whether it is correct, with official sources.

Output, in Chinese (keep English terms and ids): a findings table (id, severity high/medium/low, location, finding, recommended change), then a short overall verdict: ready for Owner confirmation, ready after listed changes, or not ready. Distinguish documented fact, inference and opinion. Post your review as a comment on PR #85 only if the Owner asks you to; otherwise return it here.
