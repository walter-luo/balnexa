# PR #86 final review closure: PR86-F01…F09 (V2.0-R01)

Closure of ChatGPT's final independent review of PR #86 (reviewed head `d39d6b1`, tested commit `c07ef96`; verdict "READY
AFTER THE LISTED CHANGES"; Owner's closure assignment of 2026-12-18). One consolidated implementation and verification pass,
on branch `v2/draft05-impl`. BR V2.1, the confirmed Owner decisions, the architecture, the accounting semantics, the AI-first
workflow, single-user scope and the latest-only backup policy are unchanged. Migrations 9061–9089 are unreleased: 9089 was
edited in place; no V1.0-R24 migration (≤ 9060) changed.

Status words as in the project rules. Everything here is **Builder-tested** by Claude (AUTHOR_RUNTIME_EVIDENCE). None of it
is independently verified: ChatGPT did not run anything; its review read the code and the records.

## 1. Disposition by finding

| Finding | Severity | Disposition | What changed | Tests (acceptance criteria) |
|---|---|---|---|---|
| PR86-F01 first-upgrade authorization | P0 | Accepted; Implemented; Builder-tested | The Owner's PRODUCTION_DEPLOY statement (`tools/s4/release_sign.py authorize`, Ed25519 with the release-signing key) binds release, commit, manifest SHA-256, instance uid, the selected pre-upgrade backup (`--backup`, new) and its dates. `deploy/upgrade_release.py` verifies it with the committed public key under the write freeze, before any migration (`FIRST_UPGRADE_AUTHORIZATION_INVALID`, `_MISMATCH`, `PRE_UPGRADE_BACKUP_STALE`) | AT-BR-LIFE `upgrade_tool`: missing, forged, other key, other commit, other instance, other backup, expired, valid (a manifest of another release is refused earlier, `RELEASE_MISMATCH`, F05); schema, records and authorizations unchanged after every refusal |
| PR86-F02 interrupted first upgrade | P0 | Accepted; Implemented; Builder-tested | The first upgrade is ONE transaction: freeze, checks, migrations 9061…9089 (the runner's rules, now reusable functions in `db/tools/run_migrations.py`), `release_upgrade_record_first`, `release_upgrade_complete`, COMMIT. Any failure rolls all of it back. `UP_TO_DATE` only with a COMPLETED run of this release at the target; a schema at a head no ended run recorded is refused (`FIRST_UPGRADE_UNRECORDED`, `UPGRADE_UNRECORDED`) | `upgrade_tool`: failures injected after the migrations, after the record, before the commit: each FAILED, rolled back to 9060, no run, no USED authorization; the repeated command then succeeds with the same statement; exactly one COMPLETED run and one USED authorization; a re-run is `UP_TO_DATE` with no business change (ledger fingerprint and version equal); a 9089 schema without a run is refused |
| PR86-F03 backup freshness | P1 | Accepted; Implemented; Builder-tested | Every business table (business class of 9088, parsed from the verified release) is locked IN EXCLUSIVE MODE in the upgrade transaction (reads continue, writes wait; `--lock-timeout`, `PRE_UPGRADE_FREEZE_TIMEOUT`), then compared with the backup's header facts; the backup must be the latest VERIFIED one, the one the statement names, at the current ledger version, with a PASS drill. 9060-compatible: plain PostgreSQL locks, no new object before the migrations | `upgrade_tool`: a business table changed without a ledger-version change is refused; a backup without a passed restore drill (`PRE_UPGRADE_BACKUP_UNVERIFIED`), a stale and another backup refused; a concurrent writer holding a lock gives `PRE_UPGRADE_FREEZE_TIMEOUT` and nothing changes; an unchanged backup upgrades |
| PR86-F04 release- and instance-specific PRODUCTION_DEPLOY | P1 | Accepted; Implemented; Builder-tested | 9089: new `bnx.owner_authorization_scope` (release, instance uid; append-only, class F). `pwa.record_owner_authorization` requires `release` for PRODUCTION_DEPLOY (field rule class RELEASE) and records this instance; `bnx.release_upgrade_begin` takes only an AVAILABLE authorization for this release on this instance, marks it USED itself, and a resumed run takes none | `upgrade_tool` next-release cases: an authorization for release A refused for B, one of another instance refused, withdrawn and expired ones refused, and one consumed by a failed run is not reused (`next.after_failure`; all `OWNER_AUTHORIZATION_MISSING`); a resume consumes no second one (used per run 1, 1, 1) |
| PR86-F05 one release identity | P1 | Accepted; Implemented; Builder-tested | `release/manifest.json` now lists the executable source (`source`: roots, files with SHA-256, digest; `release_sign.SOURCE`). The upgrade tool refuses, before connecting, a manifest of another release, other migrations (`RELEASE_MISMATCH`), other source (`SOURCE_MISMATCH`), a checkout of another commit (`COMMIT_MISMATCH`) and an unsigned manifest (`RELEASE_UNSIGNED`). `tools/s4/release_gate.py`: new `source` gate (manifest bytes and source equal to the candidate commit's); a regression record must name the candidate's manifest SHA-256 (`record_regression.py` writes the line); every gate's evidence is classed VERIFIED, RECOUNTED or REFERENCE in the output. The existing Ed25519 signing is kept | AT-BR-LIFE `upgrade_tool`: wrong commit, edited source, edited migration, unsigned and wrongly signed manifest refused, valid accepted. AT-BR-LIFE `gates`: `source`, `migrations`, `tag` (other commit), `regression_other_manifest` refused; the valid test and production candidates pass |
| PR86-F06 identifier exemptions | P1 | Accepted; Implemented; Builder-tested | Detector v1.1.3 (spec, generator, SQL, Worker, Executor from one file): the provider-id exemption applies only under the named Drive and mail id fields (`hex_exempt.id_keys`: `drive_file_id`, `source_file_id`, `message_refs`, …), not under every key ending in `id`/`ids`; an exempt value keeps its R_LABEL hits. The command guard (`bnx.sin_command_has`, new) sets aside only UUIDs that stand on their own, and a SIN label next to a run inside one still refuses; the operating-log check alike | Corpus `tests/fixtures/s4/sin_corpus_v1.json` 1.1.3, new cases r34–r36 (provider shape under `taxpayer_ids`, `party_id`, a peer's `message_id` refused; provider ids under the named fields usable; a SIN or NAS label inside a provider id refused): AT-SIN-11 (Python, JS and SQL identical on all native and typed cases), AT-SIN-12; AT-SIN-04 (record ids in text, keys, arrays pass; label next to the id, glued id, provider shape under another field refused); AT-ID-01; AT-MUT-04; repository SIN and card scans 0 hits; values generated at run time only |
| PR86-F07 derived-data privacy | P1 | Accepted; Implemented (bounded); Builder-tested; residual risk for Owner acceptance | Field-aware note guard in the command guard (`bnx.note_text_problems`, new): a note, reason, comment, remark or summary, at any depth of any command, holding a phone number, street address, postal code or account-number-shaped run is refused (`VALIDATION_FAILED`, kind and path only, never the value). Statement text (description, payee, name, memo) keeps SIN and card refusal only. Originals stay complete in Drive; no manual redaction; no DLP subsystem. Section 4 states the limits | AT-PRIV-01 (notes refused by kind and path; dates, times and record ids pass; a statement description keeps its reference number; `handoff_prepare` with a phone in its note refused, a clean note accepted); AT-BR-INT-9 `markers` (unchanged: every excluded-field marker refused, none stored or answered) |
| PR86-F08 BR gate consistency | P2 | Accepted; Implemented; Builder-tested | `tests/py/run_br_acceptance.py`: one `gate_verdict` gives PASS or BLOCKED with reasons; summary `gate`, `mode`, `exit_code` and the printed line come from it. A FAIL, a broken fixture manifest, an unknown `--only` leaf, an incomplete selection, a missing result, an unaccepted NOT_TESTED or a stale register entry blocks; NOT_TESTED is never PASS | AT-BR-LIFE `br_gate`: complete run BLOCKED (register not accepted), the same with an accepted synthetic register PASS, failed, partial, broken-manifest, unknown-leaf and stale cases BLOCKED, exit code non-zero whenever BLOCKED |
| PR86-F09 requirements traceability | P2 | Accepted; Implemented; Builder-tested | The release gate's `issues` gate is now `traceability`: issue numbers and/or BR identifiers; each BR id must be defined as a row of the Business Requirements and cited in the CHANGELOG section. Issue references still work where issues exist. No tracking issue was created | AT-BR-LIFE `gates`: requirements-only candidate passes; undefined and uncited BR ids refused; issue cases unchanged |

## 2. Reconciliation with the audit tracker

The canonical tracker is `AUD001_054_Master_Tracker.csv` (AUD-001…054, NEW-048…052). PR86-F01…F09 are review-finding ids
of this review and keep that namespace: no AUD or NEW id was added, renamed or reused, so no id is duplicated. Related rows,
for the reader (their status in the tracker is not changed by this closure):

| Finding | Related tracker rows | Relation |
|---|---|---|
| F01, F02, F04 | AUD-049 (restricted migrator, ordered migrations), AUD-020 (closed trust boundary) | the upgrade runs the same runner rules as the migrator, in one transaction, and records the authorization |
| F03 | AUD-025 (consistent-snapshot backups), AUD-031 (complete backup and restore) | freshness of the pre-upgrade backup against all business tables under a write freeze |
| F05 | AUD-049, AUD-014 (milestones and tests) | one release identity: commit, source, migrations, signature, regression records |
| F06, F07 | AUD-030 (evidence deduplication and privacy) | SIN exemptions and field-aware note checks; originals unchanged (BR-IN-8) |
| F08 | AUD-014, AUD-048 (separate independent-PWA acceptance from AI-host qualification) | the BR gate and the NOT_TESTED register |
| F09 | none | release record (BR-OPS-3) |

## 3. Disclosed gaps, unchanged (assignment §4)

Not closed, not deferred: each needs the Owner's decision (WP14_Release.md "Owner decisions").

| Gap | State | Register |
|---|---|---|
| BR-TAX-5 tax tags and yearly tagged-spending summary | not implemented | R-14-02 |
| BR-PWA-5 step and typing budgets | not pinned or measured | R-14-03 |
| BR-IN-7 intake timing (depends on BR-PWA-5) | not measured | R-14-03 |
| AUD-034 capacity and activation benchmark | not measured | R-14-04 |
| NEW-051 compromised authentication credential can mint sessions | open risk | R-14-05 |

## 4. Derived-data privacy: controls, limits and residual risk (PR86-F07)

Originals (statements, tax documents, mail attachments) are kept complete in the household's Drive (BR-IN-8) and are never
redacted by hand. Balnexa's derived data is limited as follows.

| Derived data | Control | Where |
|---|---|---|
| Extracted statement facts | bounded extraction allowlist: only the fields the intake defines; any other field `VALIDATION_FAILED` | 9089 intake, AT-BR-INT-9 |
| Every command (all fields, any depth) | SIN or ITN candidate (detector v1.1.3) `SIN_CANDIDATE`; card number `PAN_CANDIDATE`; before anything is stored | `bnx.idem_begin` |
| Notes, reasons, comments, remarks, summaries | also phone, street address, postal code and account-number-shaped runs (`VALIDATION_FAILED` with kind and path) | `bnx.note_text_problems` (new) |
| Typed fields (PWA and Gateway) | field rule table: short and long texts refuse a run of 9 or more digits; last-4 fields take 4 characters | field rules (WP12) |
| Operating log, clean-start texts, archive names | SIN, card, phone, address, account number | `bnx.oplog_text_problems` |
| Answers to AI hosts, log lines | SIN refused (C4) and scrubbed (C3) | Worker |
| Indexes and audit payloads | SIN and card guards of the audit; index summaries are notes | 9011, 9041 |

Limits and false-positive trade-offs:

- Statement text (line description, payee, memo) is checked for SIN and card numbers only. Reference numbers, merchant
  phone numbers and store addresses are part of a statement line and are needed to match and reconcile it; refusing them
  would stop statement intake. A personal phone number, address or account number that a statement prints in a line
  description is therefore stored as printed.
- The note guard is a pattern check, not an understanding of the text. It refuses some harmless notes (a 7-digit
  confirmation number, three groups of digits such as "12 15 20", an amount of 7 or more digits written without separators)
  and misses others (a number spelled out in words, an account number split by letters, a foreign phone format, an address
  without a street word). Dates, times and record ids are allowed. The refusal names the kind and the path, so the AI or the
  Owner can rewrite the note ("reference ending 4567").
- Government identifiers other than SIN and ITN (passport, driver's licence, health card) have no checksum or fixed form
  that a pattern could recognize without many false positives; they are covered only by the extraction allowlist, the
  skills' rules and the note guard's digit-run check.
- Free text outside the named note keys (a category name, an account nickname) gets the SIN and card guards and, when
  typed in the PWA or through the Gateway, the field rules' digit-run check.

**Residual risk R-14-01 (revised), for the Owner's explicit acceptance:** personal identifiers other than SIN and card
numbers can still be stored in statement-derived text, and in other free text when written in a form the patterns do not
recognize. Mitigations: originals in Drive, the extraction allowlist, the note guard, the field rules, the skills' rules and
the operating-log check. Alternatives (masking statement descriptions, a learned classifier) cost reconciliation fidelity
or new services and are not proposed for V2.0-R01.

## 5. NOT_TESTED provider cases (assignment §5)

The three entries of `tests/br/not_tested_register.json` stay NOT_TESTED; the BR gate stays BLOCKED until the Owner accepts
them or a host run closes them. None is counted as PASS. Execution plan, prepared and not started:

1. Instance: the existing non-production test instance (data class synthetic), with the Owner's authorization to use it
   for the provider cases. No real data; no new paid service.
2. Data: the synthetic file set of AT-BR-S08 and the format matrix of AT-BR-S31 (generated by the fixtures), copied to a
   test Drive folder and a test mailbox; nothing from the household.
3. Hosts: one recorded session in Claude and one in ChatGPT, each with that host's Drive and mail connectors, run by Claude
   or ChatGPT; the Owner does no testing.
4. Cases: S08 `drive` (read the set from Drive and mail, intake through the commands, compare with the oracle); S31
   `host_reading` (each format's extracted facts compared with the fixture values); INT-9 `drive_reads` (a read outside the
   granted folder and a read after the grant is removed, both refused by Drive).
5. Evidence: session transcript reference, extracted facts compared field by field, the BR runner's results with the
   variant marked PASS only from that evidence; the register entry then closed with the record path. Any failure stays a
   FAIL.
6. Real-data intake stays blocked until these cases pass or the Owner records a disposition.

## 6. Owner decisions (recorded 2026-12-19)

Recorded in `WP14_Release.md`, "Owner decisions". Decisions 1 to 4 were delegated by the Owner to Claude on 2026-12-19:
the release policy is not in force (each production upgrade a separate Owner authorization); the three provider blockers
are not accepted (a recorded host session on a non-production instance clears them before go-live); BR-TAX-5 is deferred
to V2.0-R02; the R-14-01 residual risk is accepted with the controls of section 4. Decision 5 is done: `V1.0-R24` on
`a79e7a9` and `V2.0-R01` on `d30bde2`, created by the Owner. The former decision 6 is not needed (PR86-F09).

## 7. Verification (builder evidence)

Tested commit `39a0103` (code of the closure `4947f97` plus the AT-INV-01 test list). Environment: local PostgreSQL 16.15
(C) and 17.12 (C, and ICU en-US), Node black-box and Playwright PWA suites, the dispatch simulation; three runs in
parallel on disjoint cluster pairs, each the steps of the CI `db-tests` job.

| Record | Result |
|---|---|
| `EVIDENCE/regression/2026-12-18_4947f97_{pg16-c,pg17-c,pg17-icu-en-US}` | 1 failure each: AT-INV-01 (declared helper list lacked the three new 9089 objects); fixed in `39a0103` |
| `EVIDENCE/regression/2026-12-18_39a0103_{pg16-c,pg17-c,pg17-icu-en-US}` | green: 369 / 368 / 368 pass, 0 fail, 3 skip (the BR NOT_TESTED); BR 52 PASS, 0 FAIL, 3 NOT_TESTED of 55 leaves (variants 106 / 0 / 3); black-box 51/51; PWA 28/28; dispatch simulation PASS |

Each record's `INDEX.md` gives the commands, the commit, the manifest SHA-256 and the per-suite counts; `results/` holds
the raw JSON results (the BR summaries feed `docs/v2/WP14_Release_Matrices.md`, regenerated, `--check` 0 problems).
Failure injection (AT-BR-LIFE `upgrade_tool`): injected failures after the migrations, after the record and before the
commit each roll back to 9060 with no run and no used authorization, and the repeated command then succeeds. Release gate
and BR gate results: `WP14_Release.md` "Release gate status". Fixture hashes: `tests/fixtures/br/MANIFEST.sha256`
(checked by every BR run: "manifest ok"). Historical migrations ≤ 9060 unchanged (`release_manifest.py --check`, AT-BR-LIFE
`upgrade`). CI: the five jobs on the PR head. None of this is independent verification.
