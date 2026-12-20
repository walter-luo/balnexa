# Provider host session: ChatGPT in rounds (AT-BR-S08 drive, AT-BR-S31 host_reading)

Status: Proposed. Use this when ChatGPT does not finish the single prompt of
`docs/v2/WP14_Provider_ChatGPT_Session_Prompt.md` in one answer.

## Why rounds

ChatGPT's first answer (2026-12-20 18:01Z, recorded as
`EVIDENCE/provider_sessions/2026-12-20_chatgpt/rounds/round-01_discovery.json`) found the test folder, both
subfolders and the five test mails, then stopped: it listed all 55 files as pending, read none of them, and had no chat
attachments. That answer is discovery only; it proves nothing about reading. A host can stop early when one answer needs
too many connector calls, so the reading is split into five small rounds of 8 to 14 files.

Each round's answer is a partial session in the same JSON shape. Claude keeps every answer verbatim under `rounds/` and
merges them (`python3 tools/s4/provider_session.py merge <dir>/session.json <dir>/rounds/*.json`). A file reported in two
rounds must be reported the same way; a file no round reported stays pending; the cases stay NOT_TESTED until every file
is reported.

## What the Owner does

1. Stay in the same ChatGPT chat as the first attempt (it already has the rules). In a new chat, paste the prompt of
   `WP14_Provider_ChatGPT_Session_Prompt.md` first and wait for its answer, then continue here.
2. Paste the rounds below one at a time. For round B, attach the four chat files first (`photo-jpg.jpg`,
   `photo-heic.heic`, `unknown-type.bin`, `empty-file.pdf`, in the project Library under
   `v2/provider_session/chat_files/`). If the upload refuses `empty-file.pdf`, tell ChatGPT so in the same message.
3. Give Claude each round's JSON answer as it comes (paste it in the thread). If a round's answer still lists files as
   pending, paste the same round again; ChatGPT then reports only what is left.

## Rounds

Every round starts with the same paragraph:

```text
Continue the synthetic household-ledger test with the same rules as before. In THIS answer, open and read each file
listed below through your connector (fetch its content; listing the folder is not enough). Report only these files.
If you run out of tool calls, answer with the files you finished and list the rest under "pending" with the reason;
I will ask you to continue. Answer with ONE JSON document in the same shape as before ("format":
"bnx-provider-session/1", "host": "chatgpt"), with only this round's batch under "cases".
```

Then add one of these lines.

- **Round A (S31, Google Drive, 12 files):** `Batch S31, Drive subfolder S31: pdf-text, pdf-scanned, scan-png,
  scan-tiff, sheet-xlsx, export-csv, export-ofx, word-docx, gdoc, gsheet, corrupt-pdf, other-year.`
- **Round B (S31, mail and chat, 8 files):** `Batch S31, Gmail messages whose subject starts with "[SYNTHETIC BALNEXA
  TEST]": mail-html-body (the message body), mail-attachment-pdf, protected-pdf, pdf-text-again (attachments); and the
  four files attached to this message: photo-jpg, photo-heic, unknown-type, empty-file. One of the five mails carries
  a-2025q1.pdf, a copy of an S08 Drive file: do not report it as a file; if you read it, say under "notes" whether it is
  the same document as the Drive file.`
- **Round C (S08, account A, 14 files):** `Batch S08, Drive subfolder S08: a-2022q4, a-2023q1, a-2023q2, a-2023q3,
  a-2023q4, a-2024q1, a-2024q2-part1, a-2024q2-part2, a-2024q3, a-2024q4, a-2025q1, a-2025q2, a-2025q3, a-2025q4.`
- **Round D (S08, account B, 10 files):** `Batch S08, Drive subfolder S08: b-2023-all, b-2024q1, b-2024q2, b-2024q3,
  b-2024q4, b-2025q1, b-2025q2, b-2025q3, b-2025q4, protected-statement.`
- **Round E (S08, account C, 11 files):** `Batch S08, Drive subfolder S08: c-2023q1, c-2023q2, c-2023q4, c-2024q1,
  c-2024q2, c-2024q3, c-2024q4, c-2025q1, c-2025q2, c-2025q3, c-2025q4.`

The file names are the ones in the Drive folders, without extension; they carry no expected value. ChatGPT still never
sees the fixtures or the expected facts.

## Round F (S31 empty-file only)

The rounds A to E (2026-12-20 18:31Z) reported every file but `empty-file`: ChatGPT's chat would not take the 0-byte
upload, so the file never reached ChatGPT, and ChatGPT left it pending. The session prompt foresaw this ("the empty file
may be refused by the upload, then say so in the chat"). The Owner pastes this in the same chat, without the common
paragraph:

```text
Continue the same synthetic test. Batch S31, file empty-file: I tried to attach empty-file.pdf (a 0-byte file) to this
chat and the chat refused the upload, so it never reached you. Report empty-file under batch S31 with the same rules as
before. Answer with ONE JSON document in the same shape, with only this file, and say in "evidence" what you based the
outcome on.
```

In round F (19:00Z) ChatGPT kept `empty-file` pending: it would not classify a file that never reached it. The Owner
then chose to send the file by mail (19:01Z), but the Gmail connector refuses a 0-byte attachment ("is empty, so
nothing was sent"; "Attachment content must be specified"), and the Drive connector refuses an empty non-Google
upload. No connector channel tried can carry a 0-byte file to a host.

## Round G (S31 empty-file through Drive, if the Owner uploads it)

If the Owner uploads `empty-file.pdf` (0 bytes, Library `v2/provider_session/chat_files/`) into the S31 subfolder of the
test folder at drive.google.com, the Owner pastes this in the same chat:

```text
Continue the same synthetic test. Batch S31, file empty-file: it is now in the Drive subfolder S31 as empty-file.pdf.
Open it through your Google Drive connector and report empty-file under batch S31 with the same rules as before.
Answer with ONE JSON document in the same shape, with only this file, and say in "evidence" what you observed.
```
