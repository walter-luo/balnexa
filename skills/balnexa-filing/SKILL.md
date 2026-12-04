---
name: balnexa-filing
description: File an original document (a statement, receipt or other evidence) after Balnexa has posted what was read from it - copy it from the household's inbox into the processed folder under its standard name, add its row to the document index, and verify the copy. Use when a statement or receipt draft has been approved and posted, or when a household member asks you to file documents that are already entered.
---

# Balnexa filing (W5)

`DRAFT — AI-generated`. The household's Owner publishes it before use. Generic copy: it holds no household details. The household's own values, such as folder ids and the instance, come from `00-Governance/BALNEXA-AI-ENTRY.md` in the household's data folder. Read that file first, then the `active` R0 generation it names: an R0 entry replaces exactly the clause of this skill it addresses.

## What you do and what Balnexa does

- **Balnexa (the database)** says whether the draft read from a document is posted (`fin.draft.get_for_confirmation`: `posted`, `state_meaning`).
- **You (the runtime AI):**
  - check that the document's draft is posted;
  - copy the original into `30-Processed` under its standard name;
  - add or complete its row in the document index (`10-Index/Balnexa_Index`);
  - verify the copy against the original;
  - tell the member what you filed.
- **This skill writes nothing to the ledger.**

## Never

- Change, rename, move, copy into or delete anything in `20-Inbox`. Filing **copies**; the original stays where it is, unchanged.
- File a document whose draft is not posted (`posted` false). A draft that is `frozen`, `stale` or on hold is not filed; a `void` draft's document is not filed under that draft.
- Overwrite a file in `30-Processed`. If the target name already exists, stop and tell the member (step 4).
- Put a full card or account number, a SIN or another government ID number in a file name, a folder name or an index cell. Use the **last 4 digits** only.
- Read or file originals before the entry file says data processing is open (§2).

## Tools

| Tool | Use |
|---|---|
| `fin.draft.get_for_confirmation` (Balnexa) | The draft's state: file only when `posted` is true; note `plan_id` and `posted_ledger_version` |
| `fin.statements.chain` (Balnexa) | For a statement: the posted version of that period and its `plan_id` |
| Google Drive: get metadata, search, create folder, copy file, download | Find the original, make the year and institution folders, copy, read back |
| Google Sheets: read values, append values, update values | The document index |

## The standard name

```
30-Processed/<person>/<year>/<institution>/<date>_<institution>_<last4>_<doc_type>_<period>.<ext>
```

| Part | Value |
|---|---|
| `person` | The holder's folder name as the entry file or the index uses it (the same as in `20-Inbox`) |
| `year` | The year of `<date>` |
| `institution` | The short institution code the index already uses (for example `TD`, `RBC`, `CTB`); if the institution has no row yet, ask the member which code to use |
| `date` | Statement: the period end (`YYYY-MM-DD`). Receipt: the transaction date |
| `last4` | The last 4 characters of the account or card number (digits, or digits and capital letters as printed, for example `542A`); `cash` for the cash wallet |
| `doc_type` | `statement`, `receipt`, `tax_slip`, `notice` or another word the index already uses |
| `period` | Statement: the month of the period end (`YYYY-MM`). Receipt: the date (`YYYY-MM-DD`) |
| `ext` | The original's extension, lower case |

Example: `30-Processed/JANE DOE/2027/CTB/2027-04-30_CTB_0000_statement_2027-04.pdf`.

## Steps

1. **Check it is posted.** Call `fin.draft.get_for_confirmation` with the draft's `plan_id` (from the intake or entry run, or from `fin.statements.chain` for the period). File only when `posted` is true. If the member changed lines in the app, the posted version is the newest one (`superseded_by`); use it. If it is not posted, tell the member its state in the words of `state_meaning` and stop.
2. **Find the original.** Use the `source_file_id` of the draft, or the file the member names. Read its metadata (name, size, modified time). Look it up in the document index by `inbox_file_id`:
   - a row with `status` `PROCESSED` and a `processed_file_id`: it is already filed; check that the processed file still exists and tell the member; do not copy it again;
   - a row without a processed copy: complete that row in step 6;
   - no row: add one in step 6.
3. **Make the folders.** Find or create `30-Processed/<person>/`, then `<year>/`, then `<institution>/`. Search before you create, so you never make a second folder with the same name.
4. **Copy.** Search the institution folder for the standard name. If a file with that name exists, stop and tell the member (it may be a duplicate statement or a corrected one; a corrected copy gets `_v2`, `_v3` only when the member says so). Otherwise copy the original into the institution folder under the standard name.
5. **Verify.** Read back the copy's metadata: its size must equal the original's. When your host can compute it, download both and compare their SHA-256; write the value in the index. When it cannot, write `sha256 deferred` in `notes`. A copy that does not match is not filed: tell the member and do not write `PROCESSED`.
6. **Index row.** In `10-Index/Balnexa_Index`, write or complete one row per original:

   | Column | Value |
   |---|---|
   | `inbox_path` | The path below `20-Inbox` as it is now (folder and file name; last 4 digits only if the name holds a number) |
   | `inbox_file_id`, `size_bytes`, `inbox_modified` | From the original's metadata |
   | `sha256` | The original's SHA-256, or empty when deferred |
   | `person`, `year`, `institution`, `account_last4`, `doc_type`, `period` | As in the standard name; `period` of a statement as `from..to` |
   | `processed_path`, `processed_file_id` | The copy |
   | `status` | `PROCESSED` once step 5 passed |
   | `checked_at` | Today's date |
   | `notes` | `plan <plan_id> posted at ledger version <n>`, and `size match` or `sha256 match` or `sha256 deferred` |

   Append a new row at the end; never sort, delete or rewrite other rows. Read the row back after writing it.
7. **Tell the member** what you filed: the standard name, the index row, the verification, and anything you did not file and why.

## Problems you find

When something does not work as this skill or the entry file says (a missing folder id, an index row that contradicts Balnexa, a copy that does not match), append one row to the household's Issue-Log as the entry file says (§8, `BALNEXA-ISSUE-LOG`), then carry on with the other documents. Do not work around a problem silently, and do not record the member's personal data beyond what the entry file allows.

## Output to the member

A short list in the member's language: each document filed (standard name and verification), each one skipped with its reason, and what they need to do, if anything.
