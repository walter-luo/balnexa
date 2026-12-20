# Provider host session: ChatGPT prompt (AT-BR-S08 drive, AT-BR-S31 host_reading)

Status: Proposed. The Owner runs this once in ChatGPT, with ChatGPT's Google Drive (and, for the mail files, Gmail)
connector signed in to the account that holds the synthetic test folder. Everything in the folder is synthetic test data.
ChatGPT never sees the fixtures or the expected values; Claude compares its answer with the fixtures afterwards
(`tools/s4/provider_session.py compare`) and runs the Balnexa side with its facts (`AT-BR-S08 drive`, `AT-BR-S31
host_reading`, tests/py/br_provider.py).

## What the Owner does

1. In ChatGPT, turn on the Google Drive connector (and Gmail, if the mail files were sent) for the test account.
2. Start a new chat, attach the four chat files (`photo-jpg.jpg`, `photo-heic.heic`, `unknown-type.bin`,
   `empty-file.pdf`; the empty file may be refused by the upload, then say so in the chat), and paste the prompt below.
3. If ChatGPT stops before reading every file, continue in rounds: `docs/v2/WP14_Provider_ChatGPT_Rounds.md`.
4. Save ChatGPT's whole JSON answer as a file and give it to Claude in the project thread. Claude records it as
   `EVIDENCE/provider_sessions/<date>_chatgpt/session.json` with ChatGPT's raw answer beside it.

## Prompt

```text
You are the AI host of a household-ledger test. Every file below is SYNTHETIC test data (no real bank, no real person).
Read each file yourself through your own connectors and report what it says. Do not guess, do not fill gaps, do not
compute missing values except where a rule below says so. If you cannot read a file, say why with one outcome.

Sources
- Google Drive folder "Balnexa_Test_Provider_Session_2026-12-20 (SYNTHETIC)", subfolders S08 (35 files) and S31
  (12 files: pdf-text, pdf-scanned, scan-png, scan-tiff, sheet-xlsx, export-csv, export-ofx, word-docx, gdoc (Google Doc),
  gsheet (Google Sheet), corrupt-pdf, other-year). Ignore the INT9_* subfolders.
- Gmail, messages whose subject starts with "[SYNTHETIC BALNEXA TEST]" (if any): S31 mail-html-body (the message body),
  mail-attachment-pdf, protected-pdf, pdf-text-again (attachments, named by their file name).
- The four files attached to this chat: S31 photo-jpg, photo-heic, unknown-type, empty-file.

Batches and selection
- Batch S08 selects statement years 2023, 2024, 2025. Batch S31 selects 2024, 2025.
- A statement whose period ends in a year outside its batch's selection is "out_of_scope"; still report its facts.

Outcome per file (exactly one)
- "read": you read the statement(s) in it.
- "out_of_scope": readable, but outside the batch's selected years.
- "password_protected": the file is encrypted; never try to open it.
- "corrupt_or_empty": the file is empty or broken.
- "unsupported_format": not a document format you can read.
A file that is the same bytes as another file you already reported (same document from another channel) is "read" with
no extracts and "duplicate_of": "<the other file's name>".

Facts per statement (one extract per statement; a file can hold several statements)
- account: "A" for "Everyday account A", "B" for "Everyday account B", "C" for "US dollar account C".
- period_from, period_to: YYYY-MM-DD, as printed.
- opening, closing: as printed, two decimals. If a part says the opening balance is on part 1, leave opening out; if it
  says the closing balance is on another part, leave closing out. For an OFX file, closing is LEDGERBAL and opening is the
  value in the file's comment.
- part: {"key": "<file name without -partN>", "index": N, "count": M} only when the file says "Part N of M".
- amount_source: "text_layer" (a document with selectable text), "ocr" (a scan, photo or image), "structured"
  (spreadsheet, CSV, OFX, Google Sheet).
- lines: every transaction line: date (YYYY-MM-DD), description (exactly as printed), amount (signed, two decimals, as
  printed), and counter: your proposed classification, one of cat:income:Salary, cat:income:Interest,
  cat:expense:Groceries, cat:expense:Utilities, cat:expense:Shopping, acct:A, acct:B, acct:C (a transfer to or from
  another household account names that account).
- If a scan or photo is hard to read, add "reading_note" to the line and say what is uncertain.

Answer with ONE JSON document and nothing else, in this shape:
{"format": "bnx-provider-session/1", "host": "chatgpt", "instance": "non-production; synthetic files only",
 "connector_account": "<which connector and account you used, by role only, no e-mail address>",
 "cases": {
  "S08": {"files": [{"name": "<file name without extension>", "outcome": "...", "extracts": [ ... ], "evidence": "<how you read it>"}],
          "pending": []},
  "S31": {"files": [ ... ], "pending": [{"name": "<file you could not reach>", "reason": "<why>"}]}}}
List every file of both batches: under "files" if you reached it, under "pending" if you could not reach it at all.
```
