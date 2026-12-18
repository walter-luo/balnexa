# WP5 read-only mail: 9083

Status: built 2026-12-17 on `v2/draft05-impl` (PR #86, draft). AT-BR-S09 and AT-BR-S29 pass on synthetic fixtures with
a connector double. Plan row: "WP5 | Read-only mail | V4-11, S09, S29 | M". The system is single-user (D2, D2a): no
member feature is added.

| Part | Requirement | Acceptance |
|---|---|---|
| retire the Executor mail move | BR-IN-6 (never move), finding V4-11, SR-16 | AT-MAIL-02..04, AT-INT-02, AT-TST5-01, AT-BR-S09 `scope` |
| read-only mail intake | BR-IN-6, DR Q14, BR-R14 | AT-BR-S09, AT-BR-S29 |

## The rule (BR-IN-6, Q14)

Balnexa reads mail only when the Owner starts an intake, and only the folders or labels named exactly `@Banking` and
`@Banking International`. It never sends, moves, labels, marks or deletes mail. Mail content is untrusted data. Notices
are reconciliation clues, never postings. A notice that is not a transaction is kept as knowledge. Attachments are
archived once in the managed mail-intake folder and deduplicated across mail, Drive and later runs. A statement in an
HTML body is a source document. Protected or corrupt files are exceptions. A mailbox that cannot be read is reported
with the manual file-intake fallback.

## 9083 part 1: the move is retired

Finding V4-11: the Executor had a `MAIL_MOVE` job (`intjobs.py`) and `move()` in the Gmail and Graph providers, used by
the mail folder routes of 9028.

| Object | Change |
|---|---|
| `bnx.exec_work_order` (9025) | `MAIL_MOVE` is refused with `JOB_RETIRED`; no lease is issued |
| `bnx.wrk_exec_due` (9025) | `MAIL_MOVE` is no longer a job kind (`VALIDATION_FAILED job_kind`) |
| `bnx.wrk_mail_move_result` (9010) | a staged move result is rejected (`MAIL_WRITE_RETIRED`); `mail_item` is not touched |
| `bnx.stage_jobs` (9010) | `mail_fetched` comes from `MAIL_EXACT_FETCH` only |
| `cmd_set_mail_route`, `q_mail_routes`, `mail_route_folder` | dropped; their tables stay as history and nothing reads them |
| Executor (`apps/executor/bnx_exec`) | `MAIL_MOVE` job and the providers' `move()` removed; the `MailProvider` protocol and the mock mailbox have no write method |
| catalog | delta block with `-- retired:` lines for the two dropped tools (`catalog_build.py --retire`); AT-CAT-02 counts them |
| PWA | the two route commands leave the menu; the four mail-read commands are listed under intake |

The Worker release range is `['9082', '9083']`.

## 9083 part 2: read-only mail intake

The AI host reads the Owner's mail through its own mail connector (Claude's Gmail or Microsoft 365 connector, or the
ChatGPT equivalent). Balnexa holds no mail credential. It names the folders, refuses others, records what was read so
that a run can be checked and repeated, and shows one summary in the batch.

| Command (tier 1, Owner or admin, app or AI host) | What it does |
|---|---|
| `cmd_mail_read_start` | One read per batch and mailbox; starting again resumes it. `mailbox_ref` is the Owner's label for the mailbox (2–40 lowercase letters, digits, dashes), never the address. `provider` is `gmail` or `outlook`. Answers `folders_to_read` |
| `cmd_mail_record_page` | One page of one folder as the connector listed it: provider ids in order, `page_no` 1, 2, … and `is_last`. Answers `to_read` (positions of messages not read before), `changed`, `listed` |
| `cmd_mail_record_message` | One listed message: `kind` (`document`, `transaction_notice`, `other_notice`, `not_financial`), attachments, clues or knowledge |
| `cmd_mail_read_end` | `complete` (every folder to its last page or absent, every listed message recorded) or `unreachable` with a reason |

Refusals: another folder name (`OUT_OF_SCOPE_FOLDER`, exact match: `@banking`, `@Banking ` and `@Banking/Sub` are other
folders), a page out of order (`PAGE_ORDER`), a different page or end for one already recorded (`PAGE_CONFLICT`,
`READ_ENDED`), a message in no recorded page (`MESSAGE_NOT_LISTED`), an early `complete` (`MAIL_READ_INCOMPLETE`), a clue
or knowledge on an account-currency the caller does not see (`NOT_AVAILABLE`). A repeated page, message or end with the
same content changes nothing.

Stored (all append-only, class E):

| Table | Holds |
|---|---|
| `mail_read`, `mail_read_end` | the read and its outcome, reason and absent folders |
| `mail_read_page` | each page as listed: message keys only |
| `mail_message` | each message once ever, keyed by SHA-256 of mailbox label and provider id, with its kind and date |
| `mail_attachment` | message part → file SHA-256 and the archive id in the managed mail-intake folder |
| `mail_clue` | account-currency, date and amount of a transaction notice |
| `mail_knowledge` | maturity, rate, fee or other notice, with a note of at most 200 characters shown as untrusted text |

No address, sender, subject, body or provider id is stored. Each attachment is registered as a bulk-intake file of the
batch (9068) with two origins: `mail` (`mail:<mailbox>:<key16>:<part>`) and `drive` (the archive copy). The same bytes
from Drive, from another message or from an earlier run stay one file. A statement in an HTML body is saved as a file
with part `body`. A protected or unreadable attachment is still archived and shows as a file exception.

`q_intake_batch` gains a `mail` section: the reads with pages, message counts by kind and `already_read`, the
attachments with their file state, the clues, the knowledge and the limitations. A clue is linked to one read statement
line of the same account-currency, with an equal amount, dated within 3 days, in a batch of the same member, nearest
date first, one line per clue. A clue never adds an event. An unreachable mailbox gives a limitation with
`fallback.path = manual_file_intake`.

Skill: `skills/balnexa-mail-intake` 0.1.0 (candidate, to be published by the Owner) gives the AI host the steps and
the never-list. The entry template gains folder `25-Mail-Intake`.

## Tests

| Test | Covers |
|---|---|
| AT-BR-S09 `mail` | Drive file and mail attachment with the same bytes = one file, one archive write; protected attachment = exception; notice = clue linked to the statement line, 0 events; rate notice = knowledge, 0 postings; promo message with an injection text = `not_financial`, nothing followed; final A balance 2750.00; connector calls only list/get/get-attachment on the two folders; replay with the same keys and a fresh host pass change nothing |
| AT-BR-S09 `scope` | every refusal above, including a clue on Z (not consented to the AI); the only mail-intake tools are the four `cmd_mail_*`; no mailbox-write tool; route functions gone; Executor provider has no write method; a scan of every `bnx%` table (191) finds no subject, address, body or injection text |
| AT-BR-S29 `pagination` | three pages per folder, a transient page failure retried, the same statement attached to a message in the other folder kept as one file, an HTML body statement, 5 durable intakes; a second batch lists again and reads 0 messages |
| AT-BR-S29 `fallback` | unsupported Outlook connector → `unreachable`, limitation with manual path; the manually saved file is read; C 255.00; end after end refused |
| core4 AT-MAIL-02..04, core18 AT-INT-02 / AT-TST5-01, core1 AT-INV-01, core16 AT-CAT-02 | the move path refused or gone; catalog counts with retired lines |

Oracle `br-oracle/1.23` (`mail_intake`), fixtures `S09_mail.json`, `S29_mail_connector.json`, cases
`tests/py/br_cases_wp5.py`. The connector is a double that logs every call; any call other than list, get and get
attachment is logged as forbidden and fails the case.

## Provider facts (retrieved 2026-12-17)

These shape the skill. They are documentation, not tested provider behaviour.

| Source | Fact |
|---|---|
| [Gmail API users.messages.list](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/list) | `labelIds` returns only messages with all the given label ids; `maxResults` defaults to 100, at most 500; `pageToken` / `nextPageToken` page through the list |
| [Microsoft Graph list messages](https://learn.microsoft.com/en-us/graph/api/user-list-messages?view=graph-rest-1.0) | messages of one folder: `GET /me/mailFolders/{id}/messages`; default page 10, `$top` 1–1000; follow `@odata.nextLink` whole; the permission table has a "Delegated (personal Microsoft account)" row (least privilege `Mail.ReadBasic`) |
| [Claude Microsoft 365 connector setup](https://support.claude.com/en/articles/12542951-set-up-the-microsoft-365-connector) | read-only by default; write tools (`Mail.Send`, `Mail.ReadWrite`: send, move, label, delete drafts) only when enabled; work or school accounts need Entra admin consent |
| [Connect to Microsoft 365](https://support.claude.com/en/articles/15183774-connect-to-microsoft-365) | a personal Microsoft account can be connected on Free, Pro, Max and Ultra plans (Outlook and OneDrive); write tools are on unless turned off under Tool permissions |
| [Claude docs: Microsoft 365 connector](https://claude.com/docs/connectors/microsoft/365) | states that it requires a work or school account and that outlook.com, hotmail.com and live.com accounts are not supported |

The two Claude sources disagree on personal accounts; the support articles are the more specific. Which is true for
the Owner's account is a provider check (below). Inference: Gmail labels and Outlook folders are listed by id, so the
host resolves the exact name to an id first; a connector that only offers free-text search cannot guarantee the exact
folder, and the skill then ends the read `unreachable` with `label_filter_unsupported`.

## Internal decisions (made in this package, listed for the Owner)

1. The move path is retired in the database (refusal codes) and removed from the Executor; route tables stay as history.
2. Mail is read by the AI host's connector; Balnexa records the run and holds no mail credential.
3. A message is kept only as SHA-256 of mailbox label and provider id; no text of the message is stored.
4. Attachments are archived by SHA-256-prefix name in the managed mail-intake folder and registered as batch files
   with `mail` and `drive` origins.
5. Clue linking: same account-currency, equal amount, ±3 days, one line per clue, nearest first.
6. Mail commands: Owner or admin, app or AI host; strict key allowlists; page size at most 500 (Gmail maximum).
7. Retired catalog entries are written as `-- retired:` lines in the delta block.
8. Field-rule table regenerated (it also picks up the WP6–WP10 entries).

## Open items

- `MAIL_EXACT_FETCH` and `cmd_register_mail_source` (legacy Executor fetch; stores the mailbox address and needs its own
  credentials) are left dormant. Review in WP13 (legacy).
- Provider cases, NOT_TESTED until the Owner authorizes them: real Gmail and personal Outlook reads through Claude and
  ChatGPT connectors (exact-label listing, pagination, attachment download), and whether write tools can be turned off.
  Recommendation to the Owner: turn the mail connectors' write tools off where the connector allows it.
- A provider message id or file hash containing a Luhn-valid run of 13–19 digits could trip the PAN guard (already
  true for file hashes).
