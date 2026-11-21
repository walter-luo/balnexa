# Balnexa Interim Clause Amendment (R0)

| Field | Value |
|---|---|
| Resource | R0 |
| Generation | R0-G01 |
| Base release | V1.0-R09 |
| Status | `DRAFT — AI-generated`; in force once the Owner publishes this generation (OD-GOV-1) |
| Predecessor | none (first generation) |
| Owner | content of Owner-approved interim clause overrides; authority to create, change or withdraw an entry: the Owner (OD-GOV-1) |

**Purpose.** Carry an Owner-approved, exactly scoped replacement of one clause of a published Balnexa definition between releases, so that a confirmed defect is corrected forward without waiting for the next release. R0 creates no rule, authority, permission, gate, tool, table or folder.

Design and life cycle: `docs/s4/R0_and_Issue_Log_Design.md`. This file is generic (it holds no household details); the household's runtime copy on Drive is the same bytes.

## 1. Load and use

- **Runtime AI** (any host): R0 is read after the household's entry file (`00-Governance/BALNEXA-AI-ENTRY.md`) and before any skill. Use only the generation whose row in the skill index is `active`, and check its SHA-256 as for a skill.
- **Development session** (Claude Code on the repository): read this file at the start of a session, together with the open rows of the household's Issue-Log.
- An `ACTIVE` entry replaces exactly its addressed clause text for every reader; every other clause of the addressed definition stays as published.

## 2. Entry record

Each entry has:

| Field | Content |
|---|---|
| `Patch_ID` | `R0-<YYYYMMDD>-<NNN>`, NNN counting across all generations |
| `Addressed` | definition (repository path or Drive name), version, section, and the exact replaced text |
| `Issue_Ref` | the Issue-Log `Issue_ID`(s) it answers |
| `Owner_Approval_Ref` | the Owner decision (OD-…) with date and time |
| `Effective_From` | the R0 generation whose publication made it effective |
| `Override_Text` | the replacement text, complete |
| `Structural_Change` | `NO` (wording or value inside the clause) or `BOUNDED` (changes what the clause does, within its own scope) |
| `Status` | `ACTIVE` or `SUPERSEDED-BY-RELEASE` |

## 3. Limits

- R0 changes only **text that an AI follows**: a skill, the entry template or the household's entry file, the runbook, an Owner-decision or design document, a development-session rule. It never changes code, a migration, the database, a tool or a permission: those need a release.
- An entry never relaxes C-04 (the AI never approves or posts), B1–B4, the SIN rule or the card-number rule, and never widens what an AI may read or write.
- Two `ACTIVE` entries on the same clause, or an entry whose clause no longer exists, stop the reader: tell the member; neither applies until the Owner decides.
- A release that absorbs an entry marks it `SUPERSEDED-BY-RELEASE` in the next generation, which then drops it; a superseded entry is never applied.
- This file lists only the entries in force. Earlier generations stay in the repository history and in their Drive generation folders.

## 4. Current entries

None.
