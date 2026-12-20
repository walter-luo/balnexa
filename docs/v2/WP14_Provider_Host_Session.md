# WP14: provider host sessions (Owner decision 2)

Status: Builder-tested (Claude session); ChatGPT session not yet recorded. Not independently verified. Nothing deployed.

WP14 Owner decision 2 keeps the three provider cases of `tests/br/not_tested_register.json` blocking until a recorded host
session on a non-production instance with synthetic data clears them. This note records the first session (Claude,
2026-12-20, release V2.0-R02 code, tag on `ad168ce`) and what is still open.

## Results

| Case | Result | Evidence | Open |
|---|---|---|---|
| AT-BR-INT-9 `drive_reads` | **PASS** (builder) | `EVIDENCE/provider_sessions/2026-12-20_claude/int9.json` | none; register entry removed (a passing case's entry is stale) |
| AT-BR-S08 `drive` | NOT_TESTED | Claude: all 35 files read from the test Drive folder, facts equal the fixture, Balnexa batch run with them equals the oracle | ChatGPT session |
| AT-BR-S31 `host_reading` | NOT_TESTED | Claude: 16 of 20 files (Drive and chat), outcomes and facts equal the fixture | the 4 mail files (waiting for the Owner's decision on self-addressed test mail); ChatGPT session |

Local run on PG16 (V2.0-R02 code plus this branch): AT-BR-S08, AT-BR-S31 and AT-BR-INT-9 give 11 PASS, 0 FAIL, 2
NOT_TESTED variants; the two NOT_TESTED results name exactly the open items above.

## How the session ran

1. `tools/s4/provider_session.py render` turned every file of the S08 and S31 fixtures into the format the fixture names
   (PDF with a text layer, scanned PDF, JPEG, PNG, HEIC, TIFF, XLSX, CSV, OFX, DOCX, HTML, Google Doc and Sheet sources,
   a corrupt, an empty, a password-protected and an unknown file). Every value is synthetic; a statement shows what a
   bank statement shows and never the fixture's classification. `files.json` lists each file with its SHA-256.
2. The files were uploaded to a test folder `Balnexa_Test_Provider_Session_2026-12-20 (SYNTHETIC)` in the Owner's
   Google Drive, outside `Balnexa_Data`. The empty file could not be uploaded (Drive refuses an empty non-Google file), so
   it is read as a chat attachment. The chat files (photo-jpg, photo-heic, unknown-type, empty-file) were read by the host
   model from the local files.
3. Claude, as host, read every Drive file through its Google Drive connector (`transcript_s08.jsonl`,
   `transcript_s31.jsonl`: the connector's text, verbatim). Where the connector gave no text (TIFF, OFX: unsupported
   mime type; protected and corrupt PDF: empty text), the host downloaded the bytes, checked they equal the rendered file
   and read them (the TIFF and the scanned page images by vision). `host_extract.py` turns the transcripts into
   `session.json`; re-running it gives the committed file byte for byte.
4. `provider_session.py compare` (`compare.json`): S08 35/35 outcomes and 34/34 fact sets equal the fixture (the
   protected statement has no facts); S31 16/16 outcomes and 13/13 fact sets; every proposed classification equals the
   fixture's; verdict INCOMPLETE only because of the 4 pending mail files.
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

## Limits

- Builder evidence: Claude rendered the files from the fixtures and then read them as host, so its session is not blind.
  The ChatGPT session, run by the Owner with `docs/v2/WP14_Provider_ChatGPT_Session_Prompt.md`, never sees the fixtures.
- The Balnexa side ran in the local harness (the release code), not on the hosted non-production instance: the hosted
  test instance still runs V1 (no V2 intake tools) and upgrading it needs the Owner's authorization.
- The chat files were read from local files by the host model, not uploaded through a host's chat.
- No account identifier is recorded: accounts appear by role, Drive ids only as a 10-character prefix.

## Clean-up (Owner, when the sessions are done)

Delete the Drive test folder (synthetic files only), or at least remove its `INT9_granted` share to the second account,
and delete the `[SYNTHETIC BALNEXA TEST]` mails if they were sent.
