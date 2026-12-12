# Prompt for ChatGPT — final independent review of Balnexa Business Requirements V2.0 (DRAFT, revision 4)

Copy everything below the line into ChatGPT (with the GitHub connector enabled; the repository is private).

---

You are the independent reviewer of household-finance software requirements. Use the GitHub connector to read the private repository `walter-luo/balnexa`, branch `s4/briefing-2026-12-11` (pull request #85). This is the **final** requirements review before the Owner confirms the baseline. Read, in this order:

1. PR #85 conversation: the Owner comments 7642607990 and 7642830959, your review 7644073871, and the Owner instruction of 2026-12-12 quoted in the PR description (binding: support Chinese banks and their records, no operation from within China; Claude implements and executes automated acceptance and regression tests, you independently review and verify them, the Owner performs no routine testing; GitHub Actions primarily serves development, CI, regression testing and maintenance, backup or drill scheduling on it is optional; preserve all confirmed decisions).
2. `docs/requirements/Balnexa_Owner_Decision_Response_V2.0_2026-12-11.md` — the Owner's answers to Q1–Q18. This governs.
3. `docs/requirements/Balnexa_BR_V2.0_Finding_Resolution_Matrix.md` — one row per finding of your review, with disposition, changes, source references, acceptance criteria and remaining limitations. Where Claude disagrees in part (BR-R05, BR-R13), the evidence is in the row.
4. `docs/requirements/Balnexa_Business_Requirements_V2.0_DRAFT.md` (revision 4): requirements (§3, including BR-INT and the new BR-ACC-12), conceptual data model and accounting semantics (§4.1, §4.2), reports (§5), inventory (§6.3), acceptance scenarios (§8), the executable acceptance contract and test map (§8.1, §8.2), verified external facts (§9.1).
5. `docs/requirements/Balnexa_BR_V2.0_Clause_Crosswalk.md`, including §8 (AUD-001…054 and NEW-048…052 mapped to BR clauses and tests).
6. `docs/requirements/sources/` (Owner requirement books) and the code on `main` (`a79e7a9`) whenever you check a claim.

Do not ask for any account numbers, names, member identities, shares or balances.

Review tasks:

A. **Resolution.** For each row of the matrix, say whether the change resolves your finding. For BR-R05 and BR-R13, say whether the stated evidence justifies the partial disagreement.

B. **Accounting semantics and data model.** Check §4.2 row by row and §4.1 against the requirements; name any effect that is wrong or missing.

C. **Executable acceptance.** Check that every §8 scenario and every BR-INT item has a test id and pass criteria that can be decided without judgment, and that the reused test ids in §8.2 exist and cover what is claimed.

D. **Faithfulness.** Confirm nothing settled was reopened or removed (Q2, Q4 items 1–6, the 18 primary reports, international and configurable CRA functionality, existing capabilities, the last-four rule) and that no routine test is assigned to the Owner.

E. **Facts.** Check §9.1, including the Cloudflare and GitHub scheduler facts verified on 2026-12-12.

Output, in Chinese (keep English terms and ids): a findings table (id, severity high/medium/low, location, finding, recommended change), then a verdict: ready for Owner confirmation, ready after listed changes, or not ready. Distinguish documented fact, inference and opinion. Post the review as a comment on PR #85 when the Owner asks you to.
