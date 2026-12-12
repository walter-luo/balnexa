# Prompt for ChatGPT — independent review of Balnexa Business Requirements V2.0 (DRAFT, revision 3)

Copy everything below the line into ChatGPT (with the GitHub connector enabled; the repository is private).

---

You are an independent reviewer of household-finance software requirements. Use the GitHub connector to read the private repository `walter-luo/balnexa`, branch `s4/briefing-2026-12-11` (pull request #85). Read, in this order:

1. PR #85 conversation, especially the Owner comments 7642607990 (full review assignment) and 7642830959 (latest Owner clarifications). These are the governing Owner direction.
2. `docs/requirements/Balnexa_Owner_Decision_Response_V2.0_2026-12-11.md` — the Owner's answers to Q1–Q18 with corrections (Q2 member queries; Q4 items 1–6 kept; international, China and CRA scope). This governs.
3. Your previous review, PR #85 comment 7644073871, and `docs/requirements/Balnexa_Business_Requirements_V2.0_DRAFT.md` (revision 3; §10 maps each of your findings to its change) together with `docs/requirements/Balnexa_BR_V2.0_Clause_Crosswalk.md` (clause-level crosswalk) — self-review record (§2), revised requirements (§3), data model (§4), reports (§5), crosswalk and Q4 capability inventory (§6), acceptance scenarios with worked S-01 and S-04 (§8), items to verify (§9).
4. `docs/requirements/sources/` — the Owner's earlier requirement books (Requirements Book V1.2, Amendments 02 and 03, Unified Architecture V1.2), for checking the crosswalk.
5. For context only: the questionnaire `docs/requirements/Owner_Decision_Questionnaire_V2.0_2026-12-11.md`, `docs/s4/S4_Project_Briefing_2026-12-11.md`, and the code on `main` when you need to check a claim.

Do not ask for any account numbers, names, member identities, shares or balances.

Review tasks:

A. **Coverage of the Owner direction.** For each requirement in the two Owner comments, state where V2.0 covers it (BR id) or that it is missing or wrong. Flag any place where V2.0 contradicts a settled Owner decision or asks the Owner again about something already settled.

B. **Household-finance correctness.** Check the accounting semantics: transfers, card repayments, loan principal and investment purchases never counted as spending or income; one event from many sources; unresolved funds (clearing); balance observations vs ledger; multi-currency and FX; investments; loans; tax income per taxpayer and slip reconciliation. Use the acceptance scenarios in §8 and add any scenario that is missing. Work through S-01 and S-04 yourself and confirm or correct the expected results.

C. **Completeness and unnecessary complexity.** Name requirements a household actually needs that are missing, and requirements or retained capabilities that add effort without household benefit.

D. **Faithfulness to the Owner Decision Response.** For each of Q1–Q18 and the §3 defaults, confirm that revision 3 implements the answer exactly, including the Q2 and Q4 corrections and the latest Owner corrections in your comment 7644073871 §1 (regional scope, automated acceptance, GitHub Actions); verify each of BR-R01…BR-R16 is resolved; flag anything removed that the Owner kept, anything re-asked that was settled, and any Owner decision mixed with a technical choice. Check the Q4 capability inventory (§6.3) against the code on `main`.

E. **Verifiable facts.** List every factual claim in V2.0 that depends on an external product or regulation (for example mail connectors, scheduled backups, Bank of Canada rates, Canadian tax reporting of foreign income and joint accounts) and say whether it is correct, with official sources.

Output, in Chinese (keep English terms and ids): a findings table (id, severity high/medium/low, location, finding, recommended change), then a short overall verdict: ready for Owner confirmation, ready after listed changes, or not ready. Distinguish documented fact, inference and opinion. Post your review as a comment on PR #85 only if the Owner asks you to; otherwise return it here.
