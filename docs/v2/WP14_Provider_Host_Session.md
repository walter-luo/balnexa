# WP14: provider host sessions (Owner decision 2)

Status: Builder-tested. Claude and ChatGPT sessions complete; all three provider cases pass and the NOT_TESTED register is empty. Not independently verified. Nothing deployed.

WP14 Owner decision 2 keeps the three provider cases of `tests/br/not_tested_register.json` blocking until a recorded host
session on a non-production instance with synthetic data clears them. This note records the Claude and ChatGPT sessions
(2026-12-20, release V2.0-R02 code, tag on `ad168ce`) and what is still open.

## Results

| Case | Result | Evidence | Open |
|---|---|---|---|
| AT-BR-INT-9 `drive_reads` | **PASS** (builder) | `EVIDENCE/provider_sessions/2026-12-20_claude/int9.json` | none; register entry removed (a passing case's entry is stale) |
| AT-BR-S08 `drive` | **PASS** (builder) | Claude and ChatGPT: all 35 files read from the test Drive folder, facts equal the fixture, Balnexa batch run with each host's facts equals the oracle | none; register entry removed |
| AT-BR-S31 `host_reading` | **PASS** (builder) | Claude and ChatGPT: all 20 files, outcomes and facts equal the fixture, Balnexa batch run with each host's facts equals the oracle (ChatGPT read `empty-file` from Drive, see below) | none; register entry removed |

Local run on PG16 (V2.0-R02 code plus this branch), after the last ChatGPT round: AT-BR-S08 6/6, AT-BR-S31 2/2, AT-BR-INT-9
5/5 PASS. The NOT_TESTED register is now empty. `AT-BR-LIFE br_gate` first failed on the empty register (its stale-entry
check needed a register entry); it now runs those checks on a synthetic one-entry register when the real one is empty,
and passes with an empty, a one-entry and the original two-entry register.

## How the session ran

1. `tools/s4/provider_session.py render` turned every file of the S08 and S31 fixtures into the format the fixture names
   (PDF with a text layer, scanned PDF, JPEG, PNG, HEIC, TIFF, XLSX, CSV, OFX, DOCX, HTML, Google Doc and Sheet sources,
   a corrupt, an empty, a password-protected and an unknown file). Every value is synthetic; a statement shows what a
   bank statement shows and never the fixture's classification. `files.json` lists each file with its SHA-256.
2. The files were uploaded to a test folder `Balnexa_Test_Provider_Session_2026-12-20 (SYNTHETIC)` in the Owner's
   Google Drive, outside `Balnexa_Data`. The empty file could not be uploaded (Drive refuses an empty non-Google file), so
   it is read as a chat attachment. The chat files (photo-jpg, photo-heic, unknown-type, empty-file) were read by the host
   model from the local files. With the Owner's approval (2026-12-20 17:58Z) five self-addressed mails with the subject
   prefix `[SYNTHETIC BALNEXA TEST]` were sent from and to the Owner's mailbox: the S31 HTML body, three S31 attachments
   (mail-attachment-pdf, protected-pdf, pdf-text-again) and a mail copy of S08 a-2025q1.
3. Claude, as host, read every Drive file through its Google Drive connector (`transcript_s08.jsonl`,
   `transcript_s31.jsonl`: the connector's text, verbatim). Where the connector gave no text (TIFF, OFX: unsupported
   mime type; protected and corrupt PDF: empty text), the host downloaded the bytes, checked they equal the rendered file
   and read them (the TIFF and the scanned page images by vision). `host_extract.py` turns the transcripts into
   `session.json`; re-running it gives the committed file byte for byte.
   The host read the mail through its Gmail connector (body text; attachments downloaded and read). The attachment
   pdf-text-again and the mail copy of a-2025q1 have the same SHA-256 as their Drive files (downloaded again for the
   check): one document, two origins; the S08 mail copy is recorded under `extra_checks`, because every S08 fixture file
   is a Drive file.
4. `provider_session.py compare` (`compare.json`): verdict MATCH. S08 35/35 outcomes and 34/34 fact sets equal the
   fixture (the protected statement has no facts); S31 20/20 outcomes and 15/15 fact sets; every proposed classification
   equals the fixture's.
5. `AT-BR-S08 drive` and `AT-BR-S31 host_reading` (`tests/py/br_provider.py`) run the whole Balnexa intake with the host's
   facts and proposed classifications in place of the fixture's and compare the batch with the oracle, for every host
   whose session is complete. A session whose facts differ fails the case; a missing host or pending file keeps it
   NOT_TESTED and the result names what is missing.

INT-9 `drive_reads` used a second connector signed in to the Owner's second Google account as the AI host: the granted
folder was shared with it as reader; it read the file inside, Drive refused the file outside ("Item not found", for
read and download), and after the file was moved out of the granted folder (its inherited reader permission gone, as the
owner-side permission list shows) Drive refused it again. Run 2 is recorded verbatim; run 1 (same steps, 7 minutes
earlier) only as a summary.

## Findings during the session

- Drive's OCR read the scanned line "Synthetic interest 2025 Q4" as "... 2025 04"; the page image reads "Q4". The host
  recorded the image reading with a `reading_note`. This is the kind of uncertain reading CR-01 (D4) sends to the Owner.
- The Drive connector returns no text for TIFF and OFX ("unsupported mime type"); a host has to download and read the
  bytes. It returns empty text for an encrypted or corrupt PDF, so a host must check the bytes before reporting
  `password_protected` or `corrupt_or_empty`, never treat empty text as an empty statement.
- Drive refuses an expiration time on a share from a consumer account, and the connector has no unshare tool: removing
  a grant is done by moving the file out of the shared folder or by the Owner in the Drive UI.

## ChatGPT session

Attempt 1 (2026-12-20 18:01Z): discovery only. ChatGPT's Drive and Gmail connectors found the test folder, the S08 and
S31 subfolders and the five test mails, left the INT9 subfolders alone, and read no file (its own words:
`"session_status": "INCOMPLETE"`). Kept verbatim as `rounds/round-01_discovery.json`.

Rounds A to E (`docs/v2/WP14_Provider_ChatGPT_Rounds.md`; the Owner pasted all five answers at 18:31Z), kept verbatim as
`rounds/round-02_A_s31_drive.json` to `rounds/round-06_E_s08_c.json` and merged into `session.json`
(`tools/s4/provider_session.py merge`). `compare.json`:

| Batch | Reported | Outcomes equal | Facts equal | Classification differences | Pending |
|---|---|---|---|---|---|
| S08 | 35 of 35 | 35 | 34 of 34 files with statements (37 statements) | 0 | none |
| S31 | 20 of 20 | 20 | 15 of 15 | 0 | none |

- AT-BR-S08 `drive` now PASSes on PG16: both hosts' facts equal the fixture, and the Balnexa batch run with each host's
  facts equals the oracle. Its register entry is removed (a passing case's entry is stale); the BR gate case
  (`AT-BR-LIFE br_gate`) still passes.
- AT-BR-S31 `host_reading` first stayed NOT_TESTED for one file: `empty-file`. ChatGPT's chat would not take the 0-byte upload
  (the Owner saw the refusal, `owner_observations.json`), so the file never reached the host and ChatGPT left it pending
  instead of guessing. The case closes when ChatGPT itself reports the file, as the session prompt foresaw ("the empty
  file may be refused by the upload, then say so in the chat").
  Round F (19:00Z, `rounds/round-07_F_s31_empty_file.json`): told of the refusal, ChatGPT still kept `empty-file`
  pending: the file never reached it, and it would not classify a file from the Owner's report alone. So the chat channel
  cannot close this file for ChatGPT; the Owner decides how it is closed.
  The Owner chose mail (19:01Z); the Gmail connector refused to send a 0-byte attachment. With Drive's refusal of an
  empty upload, no connector channel tried carries a 0-byte file to a host; only a Drive web upload by the Owner is left.
  Round G (19:05Z, `rounds/round-08_G_s31_empty_file_drive.json`): the Owner uploaded `empty-file.pdf` into the S31
  subfolder at drive.google.com (Drive's web upload accepts a 0-byte file; Claude's own Drive search shows it as
  `application/pdf`, size 0, created 19:03:55Z). ChatGPT fetched it through its Drive connector, saw size 0 and empty
  content, and reported `corrupt_or_empty`. Its merged session is then complete: compare verdict MATCH, and
  `AT-BR-S31 host_reading` passes.
- ChatGPT, unasked, checked the duplicates the same way as Claude: `pdf-text-again` and the mail copy of `a-2025q1`
  have the same SHA-256 as the Drive files (`5463756e…`, `fc267189…`).

Findings from the ChatGPT session:

- ChatGPT's chat converts uploaded photos: photo-jpg and photo-heic reached the host as WebP. The host reads a converted
  copy, so a chat upload is never the original under BR-IN-8; the original has to come from Drive or mail.
- ChatGPT's chat refuses a 0-byte file at upload. The refusal is shown to the user in the chat, not to the host, so the
  host cannot report the file; Balnexa sees no file at all. This is not silent (the user sees it), but nothing reaches
  the batch's unread list either.
- A 0-byte file reaches no host through any connector channel tried: ChatGPT's chat, the Gmail connector (send) and the
  Drive connector (upload) all refuse it; only Drive's web upload accepts it. Once on Drive, both hosts read it and report
  `corrupt_or_empty`.
- ChatGPT's Gmail attachment fetch failed on the encrypted PDF; ChatGPT then read the message's MIME source and found
  the encryption in the PDF trailer without opening it, and reported `password_protected`.
- ChatGPT read the scanned PDF, PNG and TIFF by rendering them to images itself; the Drive connector returned no text for
  them (as it did for Claude).

## Limits

- Builder evidence: Claude rendered the files from the fixtures and then read them as host, so its session is not blind.
  The ChatGPT session, run by the Owner with `docs/v2/WP14_Provider_ChatGPT_Session_Prompt.md`, never sees the fixtures.
- The Balnexa side ran in the local harness (the release code), not on the hosted non-production instance: the hosted
  test instance still runs V1 (no V2 intake tools) and upgrading it needs the Owner's authorization.
- The chat files were read from local files by the host model, not uploaded through a host's chat.
- No account identifier is recorded: accounts appear by role, Drive ids only as a 10-character prefix.

## Clean-up (Owner, when the sessions are done)

Both sessions are done, so the test material can go: delete the Drive test folder
"Balnexa_Test_Provider_Session_2026-12-20 (SYNTHETIC)" (synthetic files only; this also ends its `INT9_granted` share
to the second account) and the five `[SYNTHETIC BALNEXA TEST]` mails. Keep them instead if a reviewer is to repeat the
sessions.
