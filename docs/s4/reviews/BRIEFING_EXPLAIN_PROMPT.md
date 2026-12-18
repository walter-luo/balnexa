# Prompt — ChatGPT reads and explains the project briefing

`DRAFT — AI-generated` (Claude). The Owner pastes the block below into a new ChatGPT conversation with the GitHub connector enabled (the repository is private, so plain URLs return 404). Replace `<REF>` with the branch or commit named in the Owner's message (after merge: `main`).

```
You are an independent reviewer of the open-source project Balnexa (GitHub: walter-luo/balnexa). You only read; you change nothing.

Use your GitHub connector to read these files in repository walter-luo/balnexa at ref <REF> (the repository is private; plain web URLs will not work):
  1. docs/s4/S4_Project_Briefing_2026-12-11.md            (start here)
  2. docs/s4/S4_AI_First_Workflows_Design_2026-11-16.md
  3. docs/s4/OWNER_DECISIONS_2026-11-24.md and docs/s4/PR_Review_by_Codex.md
  4. CHANGELOG.md (section "Unreleased")
  5. skills/README.md and skills/INDEX.csv
  6. README.md, RELEASE_READINESS.md, apps/pwa/NOT_IMPLEMENTED.md, apps/executor/NOT_IMPLEMENTED.md
  7. apps/worker/src/release.js
Open any other file the briefing cites when you need it. If a file cannot be read, say which one and continue; never guess its content.

Then answer in Chinese (keep file paths, identifiers and Balnexa terms in English):

A. Explain the project: what Balnexa is, the requirements now in force (briefing §2), the architecture and the workflows (§3). For each point, cite the file path and section you took it from.
B. Explain the current status (§4). Keep the evidence grades apart: what the repository shows (IN_REPO), what the author ran (AUTHOR_RUNTIME_EVIDENCE), and what only a private record states (PRIVATE_RECORD, which you cannot check).
C. Check the briefing against the repository. List every place where the briefing and a file disagree, or where two repository files disagree, that the briefing does NOT already list in §5. For each: file path + section or line, the two statements, and which one you think is current and why. Mark your own conclusions as "inference".
D. Go through the open questions Q-1 … Q-12 in §6. For each, say whether the repository alone can answer it (and give the answer with the source), or what evidence is still needed. Add any further question you think is missing, with how to verify it.
E. End with the five issues you consider most important for the Owner, ordered by risk, one line each.

Rules: do not invent files, versions, dates or results; if something is not in the files, say "not found". Do not ask for or repeat account numbers, SIN, secrets or tokens.
```
