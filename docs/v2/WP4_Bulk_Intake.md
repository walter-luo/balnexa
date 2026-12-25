<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# WP4 bulk intake (CR-01) — migration 9068

BR V2.1 (confirmed by the Owner 2026-12-16 10:05 UTC) clauses BR-IN-1..4, BR-IN-8, BR-IN-10, BR-IN-11 and BR-AI-1;
acceptance leaves AT-BR-S08, AT-BR-S31 and AT-BR-S32. Cases: `tests/py/br_cases_s08.py`. Oracle: `bulk_intake()` in
`tests/oracle/br_oracle.py` (br-oracle/1.11). Fixtures: `tests/fixtures/br/S08_bulk_intake.json`,
`S31_format_matrix.json`, `S32_balance_checks.json` (synthetic only).

## Workflow

One workflow serves one statement, a folder and a bulk batch. Nothing in it posts: statements end as drafts that a
member approves in the app.

| Step | Command (tier, channels) | What it records |
|---|---|---|
| 1 | `intake_open_batch` (1, app and AI host) | a batch and its selection: years, account-currencies, institutions |
| 2 | `intake_register_files` (1, app and AI host) | each file by the SHA-256 of its original bytes, its media type, size and origin (drive, mail or chat). The same bytes from a second channel add an origin. Bytes already read, pending or failed in another batch are a `duplicate` of that batch |
| 3 | `intake_file_result` (1, app and AI host) | one atomic outcome per file: `read` with the extracted facts, or `unsupported_format`, `password_protected`, `corrupt_or_empty`, `out_of_scope`; `failed` (with a reason code) keeps the file open for another attempt |
| 4 | `intake_plan` (1, app and AI host) | refused with `FILES_PENDING` while any file is open; otherwise the balance checks, a draft per usable statement, and transfer pairs |
| 5 | `intake_confirm_document` (2, app only) | the member's per-document confirmation of OCR amounts, with corrections kept beside the OCR reading |
| 6 | `approve_plan_set` (app only, 9066) | one approval of the clean group from `q_intake_batch` (`clean_plan_ids`, `set_hash`) |
| 7 | `approve_plan` (app only) | each exception and each confirmed OCR statement on its own |

`q_intake_batch` (tier 0) returns the files with outcomes and origins, the unread files, the statements with their
checks, exceptions and findings, gaps, the number of transfer pairs, the clean group and, in the app only, its
`set_hash`.

## Rules

- **Per-file checkpoint.** A file's facts and its `read` outcome are one command: a refused command leaves nothing of the
  file. A host that stops resumes from the batch (files still `pending` or `failed`), not from its memory.
- **Storage allowlist (BR-IN-8).** The database keeps hashes, media types, sizes, origins and the allowlisted facts
  (account-currency, period, printed balances, lines, amount source, part of a split statement, institution, last four).
  No column can hold file content or text; AT-BR-S08 `storage` checks the column list.
- **Balance checks (BR-IN-10).** Per account-currency in period order: chain (opening + lines = printed closing;
  difference = printed − computed) and continuity (opening = the previous statement's closing, from the batch or from a
  live statement outside it; difference = opening − previous closing). A missing period is a `GAP` finding. Differences
  are in the statement's own currency.
- **Statements across files.** A split statement is assembled from all its parts (`SPLIT_ASSEMBLED`); missing parts are
  `SPLIT_INCOMPLETE`. A file with several statements gives each its own. The same statement from two files with the same
  content is one statement (`DUPLICATE_SOURCE`); different content under one key is a `CONFLICT`; overlapping periods
  are `OVERLAP`. A statement after an earlier one of its account that cannot be drafted yet is `WAITS_FOR_EARLIER`.
- **Drafts.** Statements with a chain or continuity mismatch are still drafted, and the draft's own validation holds
  them (V-04, V-11); they appear as exceptions. Incomplete, conflicting, overlapping, unconfirmed or waiting statements
  are not drafted. A draft that left the approved path (stale, withdrawn, superseded) is drafted again on the next plan.
- **OCR (BR-IN-11, BR-AI-1).** An OCR-sourced statement is not drafted until the member confirms its document in the app;
  confirmed, it is drafted and approved on its own. It is never in the clean group (`OCR_NOT_IN_CLEAN_GROUP`).
- **Transfers (BR-IN-4).** A statement line whose counter is another household account is drafted as a typed
  `internal_transfer` item. When the matching line (opposite amount, same currency, within 7 days) is in another clean
  statement of the batch, the two lines are a transfer pair: approved together (`PAIR_OUTSIDE_SET`, `PAIR_NEEDS_SET`) and
  posted once, by whichever side posts first; the other side links to the same journal. An unpaired transfer line is
  held by V-14 while the other account's statement covers its date.
  Since 9101 the batch summary and the approval summary check this at the moment they are read, also for a statement
  drafted later, and a statement leaves the clean group with the other side of its transfer (`TRANSFER_PARTNER`).

## Known limitation

If one side of a transfer pair goes stale after its set was approved, the other side (sealed) cannot be approved again
alone (`PAIR_OUTSIDE_SET`). Withdraw it and plan the batch again. AT-BR-S08 `approval` uses an in-scope change on an
account without transfers.

## Acceptance status (local PG16)

| Leaf | Variant | Status |
|---|---|---|
| AT-BR-S08 | order (chronological and shuffled, same ledger), resume, approval, storage | PASS |
| AT-BR-S08 | reports19 | NOT_TESTED: the 19-report projection needs WP9 |
| AT-BR-S08 | drive | NOT_TESTED: provider case (real Drive and mail access) |
| AT-BR-S31 | matrix | PASS |
| AT-BR-S31 | host_reading | NOT_TESTED: provider case (a real host reading each format) |
| AT-BR-S32 | checks, ocr | PASS |

The host in these cases is a test double that sends the facts the fixture lists; it is not evidence that any real AI
host reads these formats correctly.
