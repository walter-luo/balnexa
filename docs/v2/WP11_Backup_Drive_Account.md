# The backup on the Owner's other Google Drive (CR-11), and one notice for an old backup: 9095

Status: **Implemented, Builder-tested** on `v2/backup-two-drives` (the notice fix), for the release after V2.0-R03. Not reviewed,
not merged, not deployed. BR V2.3 §13; BR-BKP-2, BR-BKP-4; AT-BR-S40.

## Owner decision (2026-12-22, 13:49 UTC)

The project's Drive holds no backup. The backup goes to the Drive of another Google account of the Owner. One backup is kept; the
one it replaces goes to the trash there. This replaces the earlier wish of the same day for a copy on each of two Drives. The
account's address is instance configuration and is not in this repository.

## Change of account: configuration only

The backup job uses one Google account for the vault folder, the originals and the operating log. Another account is a matter of
its refresh token and its vault folder. No program, database or Worker change is needed, and the release in production can do it.
Each step below is a change of the live configuration and needs the Owner's authorization.

1. The Owner signs in once with the other account to the OAuth client of the backup (scopes `drive.file` and `drive.readonly`; the
   consent screen is in production, because a token of a consent screen in testing expires after 7 days).
2. With the new token the job's account creates its own vault folder: `drive.file` cannot write into a folder made elsewhere. The
   folder has one permission, its owner; the job refuses to publish otherwise.
3. The Owner's project account shares only the operating-log folder and the folders of originals with the other account, read
   only. Do not share a parent folder: the old vault folder would inherit the reader and fail the owner-only check.
4. In the private ops repository: secret `BNX_DRIVE_REFRESH_TOKEN` and variable `BNX_DRIVE_VAULT_FOLDER_ID`.
5. The next backup is verified and one restore drill of it passes. Only then the Owner moves the old backup on the project's Drive
   to the trash by hand: the new account cannot see it.

Until step 5 the earlier token and folder id, put back, restore the previous state.

A release without the fix below reports `TRASH_FAILED` for the old backup once it is superseded, with one notice a day.

## The repeated notice for an old backup (deferred from V2.0-R03)

| Cause | Correction |
|---|---|
| A backup made through an AI host records an upload time as its generation, not a Drive file id. The job asked Drive for a file with that id and got 404 | `DriveStore.trash` finds such a backup by its name |
| Every 404 was a failure | A 404 counts as "already gone" (`TRASHED`, reason `ABSENT`) only when the vault folder itself is visible to the account, is not in the trash, and holds no file of that name. Otherwise it stays `TRASH_FAILED` |
| The notice key carried the date | `wrk_backup_maint_state` raises `BACKUP_TRASH_FAILED` once per backup (9095) |

The reason of a failure is now Drive's status and reason (`DRIVE_403_...`), not only the exception type. The app names the backup
notices in Chinese; before, they showed as codes. The Worker release range is `['9094', '9095']`; the release string stays
V2.0-R03 on this branch and is set by the release preparation.

After a change of account, a backup of the earlier account is not in the new vault folder and is recorded as gone (`ABSENT`). The
file itself stays on the earlier Drive until the Owner removes it (step 5).

## Tests

AT-BR-S40 (`tests/py/br_cases_backup_trash.py`, fixture `S40_backup_trash.json`):

| Variant | Covers |
|---|---|
| `trash_lookup` | twelve situations of the vault folder: found by id or name, already in the trash, deleted for good, another account's file, another file under the name, refused, unreadable, folder not visible |
| `trash_notice` | an old backup removed by hand is recorded as gone without a notice; one refused on two days gives one notice, and is trashed when Drive allows it again |
| `upgrade_9094` | a 9094 deployment with two dated notices: backup records and ledger unchanged, one further notice for two more refused days |
| `mutation` | with the dated key put back, two refused days give two notices |

Also AT-UI-04 (Chinese names of all backup notices).

## Limits

- All tests use a local Drive double. The change of account itself is NOT_TESTED until the Owner authorizes it.
- A drill of the earlier backup fails after the change of account; the first backup in the new folder becomes the reference.
