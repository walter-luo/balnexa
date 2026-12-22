# Backups on two Google Drives (CR-11), and one notice for an old backup that cannot be trashed: 9095

Status: **Implemented, Builder-tested** on `v2/backup-two-drives`, for the release after V2.0-R03. Not reviewed, not merged,
not deployed. BR V2.3 §13; BR-BKP-1 to BR-BKP-4; AT-BR-S40. Nothing is activated: no second Google account was contacted, no
secret or variable was created, and the live backup workflow is unchanged. All tests use a local Drive double.

## Owner decision (2026-12-22)

The Owner wants the automatic backup written to two Google Drives (00:37 UTC, "option C") and started the development at 11:43
UTC. The second copy goes to **another Google account of the Owner** (decision card, 11:54 UTC, option A), so the loss of one
account does not lose the backup. The account's address is instance configuration and is not in this repository.

## What it does

| Question | Answer |
|---|---|
| What is copied | The latest verified backup (the encrypted artifact, byte for byte) and the encrypted originals its manifest lists |
| When | At the firing after the backup. The backup result is first promoted by the Worker, then the copy is due |
| How many stay | One on each Drive. A replaced copy goes to the trash of the second Drive, where Google purges it after 30 days |
| What if the second Drive fails | The backup, its verification, the first Drive and the drill are not affected. The Owner gets one notice for the outage; every later firing tries again |
| How it is switched on | `set_backup_regime` with `second_copy = DRIVE` (Owner, PWA only). The default is `NONE`: an upgrade changes nothing |
| How it is switched off | `second_copy = NONE`. No further copies; the copy that is there stays, and so do its keys |

The copy has its own job kind (`BACKUP_COPY`), lease and result. It is a step of `tools/s4/scheduled_backup.py` between
`BACKUP_MAINT` and `BACKUP`, and only when a second Drive is configured.

## The copy

1. The second vault folder must be reachable by its owner alone (`SECOND_NOT_OWNER_ONLY`) and must belong to another account
   than the first Drive's (`SECOND_SAME_ACCOUNT`, by Drive's permission id). Otherwise nothing is written.
2. The artifact is read from the first Drive, checked against the recorded SHA-256 and opened with the drill identity to read its
   manifest.
3. Each original of the manifest is looked for on the second Drive. A file whose SHA-256 is the recorded one is `present`. Another
   file under that name counts only when it decrypts to the original's own SHA-256. Otherwise the original is read from the first
   Drive, proven by decryption, uploaded and read back (`copied`). One that the first Drive cannot supply is `missing`.
4. The artifact is uploaded last, read back and compared, and its access is checked (owner only, no link).
5. After 600 seconds of copying originals the job stops with `COPY_PENDING`; at least one original is copied per firing, and the
   next firing continues. This matters for the first copy only.

The database accepts `COPIED` only when the SHA-256 is the reference's, the re-download was equal, the access is the owner's alone
and `listed = present + copied + missing` with `listed` from the reference's own manifest (`backup_second_refusal`).

## 9095 in the database

| Object | Change |
|---|---|
| `backup_regime.second_copy` | `NONE` (default) or `DRIVE` |
| `backup_second_event` (new, append-only, class E, kept by a clean start) | `COPIED`, `COPY_PENDING`, `COPY_FAILED`, `TRASHED`, `TRASH_FAILED` per backup |
| `backup_second_state` | state `OFF`, `NONE`, `CURRENT` or `BEHIND`; the copy's date; `stale`; the last failure |
| `backup_second_order`, `backup_second_refusal`, `wrk_backup_copy_state` | the work order, the reasons a result is refused, its promotion |
| `cmd_set_backup_regime` | takes `second_copy` and `neon_mode`, each optional, at least one. The app offers both as lists |
| `q_backup_status` | `regime.second_copy` and `second` |
| `backup_key_prune_after` | the keys of a copy are kept while it is on the second Drive and for the trash period after that |
| `wrk_backup_watch` | `BACKUP_SECOND_STALE` when the reference is not on the second Drive and the newest copy is older than 48 hours |
| `wrk_backup_maint_state` | the notice fix below |

Owner notices: `BACKUP_SECOND_FAILED` (one per outage), `BACKUP_SECOND_STALE`, `BACKUP_SECOND_TRASH_FAILED` (one per backup) and
`BACKUP_SECOND_ORIGINALS_INCOMPLETE` (when more originals are missing than in the copy before). The app now names every backup
notice in Chinese; before, those kinds showed as untranslated.

The Worker release range is `['9094', '9095']`. The release string stays V2.0-R03 on this branch; the release preparation sets it.

## The repeated notice for an old backup (deferred from V2.0-R03)

Two causes, both corrected:

- **The program looked for the wrong thing.** A backup made through an AI host records an upload time as its generation, not a
  Drive file id. The job asked Drive for a file with that id and got 404. `DriveStore.trash` now finds such a backup by its name.
  A 404 counts as "already gone" only when the vault folder itself is visible to the account and holds no such object; a folder
  the account cannot see proves nothing and stays `TRASH_FAILED`.
- **The notice carried the date.** `BACKUP_TRASH_FAILED` was raised again every day. It is now raised once per backup.

An instance that has the repeated notice today: the next maintenance run finds the file by name and trashes it, or finds it gone,
and records `TRASHED`. If that fails, there is one more notice and no other.

## Tests

AT-BR-S40 (`tests/py/br_cases_second_drive.py`, fixture `S40_second_drive.json`):

| Variant | Covers |
|---|---|
| `two_drives` | off by default; after the switch each Drive holds one untrashed backup; the first Drive and the database gone, the second Drive and the Owner key alone restore the oracle's balances and the originals |
| `second_fails` | the second account's authorization revoked for three days: the first Drive goes on as before, one failure notice and one overdue notice, the copy catches up, a new outage is a new notice |
| `originals` | a good original is kept, a bad one replaced, one damaged on the first Drive reported once and never written; the time budget and its continuation |
| `refused_places` | a shared folder or one of the first account: nothing is written; a stored copy with other bytes or another reader goes to the trash; a damaged first object is not copied |
| `refusals` | results the database refuses; the switch: validation, Owner only, closed to AI connections, off keeps the copy and its keys |
| `config` | which variables make the step run; the credentials of the two accounts are never mixed |
| `trash_lookup`, `trash_notice` | the two corrections above |
| `upgrade_9094` | upgrade from 9094 with a verified backup and an untrashable old one; nothing changes until the Owner switches it on |
| `mutation` | 25 changes of the database rules, each of which must fail the test |

Also UT-WP11-01 (result schema, release range), AT-UI-04 (Chinese names, lists instead of typed codes), AT-OUT-01 (the regime
command returns what its schema says), AT-INV-01.

Full regression (builder evidence): commit 60f3562 on PG16 C, PG17 C and PG17 ICU, every suite green except AT-BR-S13 `dry_run`,
whose fixture still expected schema head 9094. The fixture was corrected in a5a28fb and AT-BR-S13 passed there on the three
servers (`EVIDENCE/regression/2026-12-22_60f3562_*` and `2026-12-22_a5a28fb_rerun-S13-*`). A full run on one commit is due after
the realignment with V2.0-R03.

## Activation (not done; needs a separate Owner authorization)

After the release that contains 9095 is deployed:

1. The Owner signs in once with the second Google account to the OAuth client of the backup (scope `drive.file`), which gives a
   refresh token of that account. The vault folder is created by the app in that account, owner only.
2. In the private ops repository: variable `BNX_DRIVE2_VAULT_FOLDER_ID`, secret `BNX_DRIVE2_REFRESH_TOKEN`; the two `env` lines of
   `deploy/backup/backup.yml`. `BNX_DRIVE2_CLIENT_ID` and `BNX_DRIVE2_CLIENT_SECRET` only when another OAuth client is used.
3. The Worker's `EXEC_JOBS` pin for `BACKUP_COPY`, equal to the pin of `BACKUP`. Without it the step gets 401 and the others run.
4. The Owner sets `second_copy = DRIVE` in the app.
5. A manual run, then `q_backup_status`: `second.state` is `CURRENT`. Then one restore from the second Drive with
   `tools/s4/bkp_restore.py --drive-folder` and the second account's credentials.

## Limits

- The copy is one firing behind the backup. If GitHub starts only one firing a day, the second Drive holds the backup of the day
  before.
- The monthly drill restores from the first Drive. The copy is proven by its SHA-256 and the re-download, not by its own monthly
  restore.
- The operating log gets no line of its own for the second copy; the status is in the app.
- If the drill key is replaced before the reference is copied, that copy fails and the next backup is copied instead.
- A job killed between an upload and its report leaves a file that the next attempt finds by name and replaces.
- Not tested against Google: the live behaviour of a second account (AT-BR-S40 has no provider case; NOT_TESTED until activation).
