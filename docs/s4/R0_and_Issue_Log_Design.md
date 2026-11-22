# R0 interim amendment and Issue-Log: design

`AI-generated` (Claude). Confirmed by the Owner 2026-11-21 21:01 (America/Toronto), OD-DEL-1: its (D-GOV-1..3) `DELEGATED_DECISION` rows are Owner decisions. Owner request 2026-11-21 16:37 (America/Toronto): "项目参考 'z/OS Agent MPBSDP' 的设计，增加项目控制文件 R0 作为临时项目补丁，设计 issue-log，用于使用过程中发现项目的问题"; plan confirmed 16:56 ("确认", OD-GOV-1).

Reference: the R0 file and the Issue-Log of the Owner's z/OS Agent MPBSDP project (V7.0, R0 generation V70-R10; `MPBSDP-ISSUE-LOG-V7.0`), read only. Balnexa takes over the idea (an exactly scoped clause override between releases; one append-only log for every problem any AI finds) and simplifies it to Balnexa's size: no lock protocol, no writer contract, no payload hash per row.

## 1. Why

Live use of the test instance (2026-11-20/21) found ten problems in two days (F-LIVE-1..10, F-SIN-2). Each was recorded only in implementation notes and handoffs, and each fix waited for a release. Two needs follow:

1. **One place** where every problem found in use is written down the moment it is found, by whichever AI or person finds it, and where its outcome is visible.
2. **A fast, controlled way** to correct a rule an AI follows (a skill sentence, an entry-file rule) before the next release, without editing a published file in place.

## 2. Issue-Log

### 2.1 Where

| Record | Where | Holds |
|---|---|---|
| **Issue-Log** (primary) | Google Sheet `BALNEXA-ISSUE-LOG` in the household's `00-Governance` folder | every problem found in use, with household evidence (plan ids, dates, last 4 digits) |
| Public record | GitHub Issues (`docs/s4/Issue_and_Release_Process.md`) | problems that concern the generic project, rewritten without household data |

The Issue-Log is private like the rest of the data folder. A row that matters to other users is promoted to a GitHub issue by the development session (or the Owner), rewritten without household data; the GitHub number goes into the row's `Disposition_Ref`.

### 2.2 Who writes

| Writer | May |
|---|---|
| Runtime AI (Claude) | append rows |
| Reviewer AI (ChatGPT) | append rows (its only write outside `90-Review-exchange`) |
| Development session (Claude Code) | append rows, including status rows |
| Owner / members | append rows, or ask an AI to |

**Append only.** No row is edited or deleted. A change of status is a new row with the same `Issue_ID` and the next `Row_ID`. The current state of an issue is its row with the highest `Row_ID`. A host that cannot write the Sheet gives the member the row's values to paste.

### 2.3 Columns

| Column | Content |
|---|---|
| `Row_ID` | `<Issue_ID>.<n>`: `.1` opens the issue, `.2`, `.3` … are later rows |
| `Issue_ID` | `ISS-<YYYYMMDD>-<NNN>`, NNN counting across the whole log (read the log for the next number) |
| `Date_UTC` | `YYYY-MM-DD` |
| `Reporter` | who found it (Claude runtime, ChatGPT reviewer, Claude Code, Owner, member) |
| `Release` | release in use, e.g. `V1.0-R09` |
| `Context` | workflow, skill, screen or step (e.g. `W1 statement intake, Jan 2027 card`) |
| `Component_or_Clause` | tool, screen, migration, or the exact clause (`skill balnexa-statement-intake 0.3.3 step 4`) |
| `Symptom` | what happened, in one or two sentences |
| `Evidence` | plan ids, ledger version, tool result text, screenshot file name. Last 4 digits only; never a SIN or other government id |
| `Severity` | `HIGH` (wrong posting, data at risk, blocked), `MEDIUM` (wrong result or advice, workaround exists), `LOW` (cosmetic, wording) |
| `Proposed_Fix` | optional |
| `Class` | `DEFECT` (code or database), `SKILL`, `UX`, `DATA`, `DOC`, `PROCESS`, `QUESTION` |
| `Status` | `OPEN`, `TRIAGED`, `R0-PATCHED`, `FIXED-IN-<release>`, `WONTFIX`, `DUPLICATE` |
| `Disposition` | the decision, one sentence |
| `Disposition_Ref` | R0 `Patch_ID`, PR number, release, Owner decision, GitHub issue |
| `Notes` | optional (for example "back-filled") |

### 2.4 Flow

1. **Found** → one row, `OPEN`, at once (in the conversation where it happened).
2. **Triage** (development session start, or the Owner) → a `TRIAGED` row with the plan: release fix, R0 entry, data correction, or no change.
3. **Fix** → release (PR) → `FIXED-IN-<release>`; or R0 entry approved by the Owner → `R0-PATCHED` with the `Patch_ID`.
4. **Absorb** → the next release takes over each R0 entry; the issue gets `FIXED-IN-<release>` and the entry leaves R0.

## 3. R0 interim amendment

### 3.1 What it is

`governance/R0-BALNEXA-INTERIM-AMENDMENT.md`: a list of Owner-approved entries, each replacing exactly one clause of a published definition until a release absorbs it. Entry record and limits: in the file (§2, §3).

**Scope (OD-GOV-1 point 2):** runtime and development. R0 may address a skill, the entry template or the household's entry file, the runbook, an Owner-decision or design document, or a development-session rule (handoff §6). It never addresses code, migrations, the database, tools or permissions; those change only by release.

### 3.2 Copies and versions

| Copy | Where | Used by |
|---|---|---|
| Master | repository `governance/R0-BALNEXA-INTERIM-AMENDMENT.md` | development session; source of every generation |
| Runtime | Drive `00-Governance/R0/<generation>/R0-BALNEXA-INTERIM-AMENDMENT.md` | runtime and reviewer AI |

- A **generation** (`R0-G01`, `R0-G02`, …) is one state of the file. A new entry, a withdrawn entry or an entry absorbed by a release makes a new generation: a new PR, then a new Drive folder (Drive files are never overwritten).
- The household's **skill index** carries one row per R0 generation (`name` = `balnexa-r0`, `version` = generation) with size and SHA-256, and the same `active` / `candidate` / `retired` life cycle as a skill. Only the `active` generation applies; the Owner publishes it.
- The runtime copy is byte-identical to the master at the generation's commit.

### 3.3 Approval

An entry needs an Owner decision naming it (OD-…). The AI drafts the entry, the Owner approves it, the AI publishes the generation as a candidate, the Owner sets it active. The R0 generation never applies before that.

## 4. Changes made with this design (OD-GOV-1)

| Where | Change |
|---|---|
| Repository | `governance/R0-BALNEXA-INTERIM-AMENDMENT.md` R0-G01 (no entries); this document; entry template §1 (read order Entry → R0 → skills) and new §8 (Issue-Log); both skills 0.4.0 (report problems to the Issue-Log); OD-GOV-1 |
| Household data folder | Sheet `00-Governance/BALNEXA-ISSUE-LOG`, back-filled with F-LIVE-1..10 and F-SIN-2; R0-G01 runtime copy; skill-index row for R0-G01 (candidate); a new version of the entry file for the Owner to confirm |

## 5. Decisions taken here

| ID | Decision | Reason |
|---|---|---|
| D-GOV-1 `DELEGATED_DECISION` | Issue_ID numbering and `Row_ID` suffix instead of MPBSDP's `Op_ID` UUID and `Supersedes` | Readable, and the current state is the highest suffix; Balnexa has few writers |
| D-GOV-2 `DELEGATED_DECISION` | No payload hash per row and no lock | Append-only rows from a handful of writers; the Sheet's own revision history covers tampering at this scale |
| D-GOV-3 `DELEGATED_DECISION` | R0 generations are indexed in the existing skill index | One index and one life cycle for every text an AI loads |
