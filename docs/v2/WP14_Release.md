<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# WP14 release preparation: V2.0-R01 (migration 9089), matrices, rollback, residual risks, NOT_TESTED register

Status: built 2026-12-18 on `v2/draft05-impl` (PR #86, draft). Builder-tested (regression in "Regression"). **Proposed**:
nothing is merged, tagged, deployed or activated; no production database, real data or paid service was used. The system is
single-user (D2, D2a). Plan row: "WP14 | Matrices (92 BR, 14 findings, 29 dispositions, 59 audits, 18 reports, 47
registrations), release prep, rollback, residual risks, NOT_TESTED register | handoff deliverables 3–5". The counts in the
row are those of Draft-05; under V2.1 the matrices have 102 BR ids, 14 findings, 20 inventory rows (§6.3), 59 audit rows,
19 reports (RP-01…18 and RP-20) and 55 registry leaves (the generator counts them from the documents, below). "Handoff
deliverables 3–5" is not defined in any repository document; this package delivers what the row's text names.

| Part | Requirement | Acceptance |
|---|---|---|
| excluded fields stay in the originals; the SIN guard on whole commands | BR-0.7, BR-IN-8, BR-AI-6 | AT-BR-INT-9 `markers` `original_reads` `secret_scan` `artifacts` (`drive_reads`: provider case) |
| registry, aliases, languages, a new bank in a batch, wallets and payment methods | BR-IN-9, BR-ACC-1 | AT-BR-REG `a02_registry` `lang` `aliases` `new_bank_in_batch` `wallets` |
| the production upgrade record, the Owner's PRODUCTION_DEPLOY, the pre-upgrade backup, the upgrade tool | BR-OPS-2, BR-OPS-3, BR-OPS-4, BR-RST-2 | AT-BR-LIFE `upgrade_tool` |
| rollback to the production release | BR-OPS-2, BR-BKP-3 | AT-BR-LIFE `rollback` |
| matrices of every BR id, finding, inventory row, audit row, report and leaf, with evidence references checked | §8.1, §8.2, §6.3, crosswalk §8 | `tools/s4/release_matrices.py --check` (CI-free, local) |
| the NOT_TESTED register and the BR gate | §8.1 | `run_br_acceptance.py --gate` |
| release candidate V2.0-R01: CHANGELOG, manifest, policy draft, runbook | BR-OPS-1…4 | `release_manifest.py --check`, `release_gate.py` |

## Part 1: privacy and account guards (migration 9089)

The two WP13 leaves without cases, AT-BR-INT-9 and AT-BR-REG, were implemented first. They found two defects, fixed in 9089:

- **SIN on whole commands (AT-BR-INT-9).** The SIN guard ran on the audit payload only, and eight commands leave some fields
  out of it (intake extracts, registered files, document corrections, plan ids of a set approval, handoff text, evidence
  names, index locations, invitation subjects). A statement line description holding a SIN was
  stored in `bnx.intake_extract`. `bnx.idem_begin` now refuses `SIN_CANDIDATE` anywhere in a command before anything is
  stored, as it already did for card numbers (9041). Record ids are references, not values: `bnx.sin_ids_blanked` replaces
  each UUID-shaped token, whether a whole parameter (`merge_into`, `revision_of`), a key, or an id inside a text (a pasted
  handoff block), by a letter before the scan, as the audit payload already keeps such parameters under an id key (9047,
  9088 AT-SIN-03). The first full regression showed the need: without it a merge into a proposal whose UUID holds a
  Luhn-valid run of nine was refused again (AT-SIN-02).
- **Record ids in the operating-log check (AT-BR-S33).** The second full regression failed AT-BR-S33 on PG17 C, at random:
  `bnx.oplog_text_problems` (9087) read a session UUID whose last group holds a Luhn-valid run of nine as a SIN, so that
  session's end-of-session entry and every later entry naming it were refused. Its other digit checks already removed UUIDs;
  the SIN check now does too (9089). A SIN beside the id is still refused (AT-SIN-04).
- **Detector v1.1.2** (superseded by v1.1.3, see "Final review closure"). A provider's opaque id under a key whose last token is `id` or `ids` (`file_id`, `message_id`,
  `revision_ids`) is machine data, like a UUID or a hex digest (WP13 open item): 16 to 128 of `[0-9A-Za-z_-]` with a
  character outside hex (a Drive file or revision id), or 16 hex with a letter (a mail message id). Under `key`, `token`,
  `nonce`, `etag` or hash keys only a UUID or a whole hex digest is exempt, as before, so a client's idempotency key or
  token is still scanned (the first version of 9089 exempted the provider shape under all of these keys; the regression
  found it, corpus cases r31–r33 now hold it). A value of digits only is still scanned; free text has no exemption. Spec,
  generator (`tools/s4/gen_sin_detector_spec.py`), SQL (`bnx.sin_scan_json`, `bnx.sin_mask_json`, new
  `bnx.sin_key_is_id`), Worker and Executor read the same file; stored document scans become due for re-scan (DOC-SIN-14).
- **Payment methods are never accounts (AT-BR-REG `wallets`, A02 AT-PAY-01).** An account on an institution of kind
  `payment_method` or `payment_network` (Apple Pay, UnionPay) is refused (`PAYMENT_METHOD_NOT_ACCOUNT`) on insert and on a
  change of institution. Wallets that hold a balance (`payment_wallet`: Alipay, WeChat Pay, PayPal) are unchanged; existing
  rows are not touched.

AT-BR-INT-9 `markers` puts a run-time marker for each excluded field (SIN, card, account number, phone, address, government
id) into every S08 original. The bounded extraction posts the oracle balances; each marker offered to the database is
refused (`SIN_CANDIDATE`, `PAN_CANDIDATE`, or `VALIDATION_FAILED` for a field outside the extraction allowlist); afterwards no
marker is in any text, json or array column of the database or in the Owner's and the AI connection's answers (intake
summary, balances, ledger accounts, the 19 reports, configuration status). Markers are generated at run time and evidence
records kinds and counts only; the repository SIN and card scans stay at 0 hits.

## Part 2: the production upgrade record and tool (migration 9089)

- `bnx.release_upgrade` and `bnx.release_upgrade_end` (append-only, KEEP class for the clean start): one row per production
  upgrade (release, commit, from and to heads, the PRODUCTION_DEPLOY authorization it consumed and where that came from, the
  pre-upgrade backup) and its end (COMPLETED with the head reached, or FAILED with a reason).
- `bnx.release_upgrade_begin` (migrator only): refuses `UPGRADE_IN_PROGRESS`, `SCHEMA_HEAD_MISMATCH`,
  `PRE_UPGRADE_BACKUP_MISSING`, `_UNVERIFIED`, `_STALE` (the latest VERIFIED backup, a PASS drill of it and every business
  table equal to its header facts), then consumes PRODUCTION_DEPLOY (`OWNER_AUTHORIZATION_MISSING`). For a run left open it
  answers RESUMED without checking again; since V2.0-R03 the tool never relies on that (see below).
- `bnx.release_upgrade_record_first`: the first upgrade to a schema with 9089 (production is at 9060, which has no in-app
  authorization). The Owner's PRODUCTION_DEPLOY is a statement the Owner signs with the release-signing key
  (`tools/s4/release_sign.py authorize`: release, commit, manifest SHA-256, instance uid, authorized on, valid until);
  the tool verifies it with the committed public key and checks that it names this release, commit, manifest and instance
  within its dates, read-only before any migration, and records it after the migrations as USED in one transaction; one
  time only. Before migrating, the tool also applies the business-table rule of later upgrades: every table 9088 classes
  as business must equal the pre-upgrade backup's header facts (review finding, 2026-12-18).
- `bnx.release_upgrade_complete`: COMPLETED needs the named head and an intact audit chain.
- Since V2.0-R03 the tool also upgrades an instance that was installed at a V2 release and so has no upgrade run
  (`V2.0-R03_Release.md`, AT-BR-LIFE `upgrade_fresh_install`).
- `deploy/upgrade_release.py`: checks the release against `release/manifest.json` (`worker.version`, every migration
  present with its SHA-256, no extra file), then runs the whole upgrade in one transaction with the business tables locked
  against writes: the checks, the authorization, the migrations (the rules of db/tools/run_migrations.py), the record and its
  completion. `status` lists runs and authorizations. Refusals exit 2 with `REFUSED CODE: detail`; a failure exits 1 and leaves
  nothing. Until V2.0-R02 only the first upgrade worked this way; a later upgrade committed the record, then each migration
  (review finding R03-02 of V2.0-R03). A run such a tool left open is closed FAILED when nothing was applied since, and
  refused (`UPGRADE_INTERRUPTED`) otherwise. A later upgrade needs the Owner's signed statement as well as the in-app
  authorization, and its backup must be the one the statement names (R03-N03).

AT-BR-LIFE `upgrade_tool`: a household at the production migrations (9060). Refused before anything changes: no
authorization; one forged after signing, signed by another key, expired, or made for another commit or another instance; a
backup that is not the latest; a business row edited after the backup with the ledger version unchanged; another release
(head stays 9060). The first upgrade 9060 → 9089 keeps the ledger fingerprint, the chain verifies, a rerun is UP_TO_DATE.
Then a next release (a synthetic 9090 in a copy of the migrations): a stale backup is refused; after a new VERIFIED backup
and PASS drill, no authorization is refused. Since V2.0-R03: a concurrent writer, a broken build, a lost connection and three
injected failures each leave the schema at the head, no run and the authorization AVAILABLE; during the upgrade other sessions see
only the old or the new head and cannot write a business table; a run left open by an older tool is closed FAILED or refused.

AT-BR-LIFE `rollback`: the household at 9060 is dumped (pg_dump custom, data only), upgraded to head, and restored into a
new database prepared at 9060 (`restore.LocalProvisioner`, `restore.load_dump`); a second load into it is refused
(`RESTORE_TARGET_NOT_EMPTY`). Fingerprint, ledger version, identity, journals and head equal the pre-upgrade values, the
chain verifies, the production Worker range (V1.0-R24, extension 9059–9060) serves the restored head and not the upgraded
one, the release's Worker the reverse. Since V2.0-R03 the same from V2.0-R02 (9089).

## Part 3: matrices, NOT_TESTED register and BR gate

- `tests/br/release_trace.json`: evidence for what no leaf covers: the 26 BR ids without a leaf, finding V4-13, the 20
  inventory rows of §6.3 (capability names exactly as there), and the 7 audit rows without a leaf. Kinds: OTHER_SUITE,
  PROCESS, OWNER_STEP, PROVIDER, GAP. Every reference (`test:`, `doc:`, `tool:`, `mig:`, path) is checked.
- `tools/s4/release_matrices.py` parses BR §3, the plan's findings, crosswalk §8 and the AUD tracker, §5.1 and §6.3, joins
  the registry, the trace and one BR summary per server, and writes `docs/v2/WP14_Release_Matrices.md` (eight sections: BR,
  findings, dispositions, audits, reports, leaves, the register with the gate per server, workflow files). `--check` fails
  on an unknown reference, an uncovered id, a §6.3 row that does not match, results that differ between servers, or
  summaries of different commits.
- `tests/br/not_tested_register.json`: one entry per NOT_TESTED leaf variant, with the provider case, the automated cover,
  the blocker, the missing evidence, how to close it and the Owner's acceptance (empty). Entries: AT-BR-S08 `drive`, AT-BR-S31
  `host_reading`, AT-BR-INT-9 `drive_reads`. The registry names each as a provider case.
- `run_br_acceptance.py --gate` (§8.1): PASS only when every leaf ran, none failed, and every NOT_TESTED variant is in the
  register, its leaf names a provider case and the Owner accepted the blocker. Otherwise BLOCKED with one line per reason; a
  NOT_TESTED is never turned into a PASS. The summary keeps the gate result. Today the gate is **BLOCKED** on the three
  provider cases until the Owner accepts them (or a host run closes them).

## Release candidate V2.0-R01

- Release string `V2.0-R01` (`apps/worker/src/release.js`: core 0109, extension 9088–9089, so the Worker serves 9088 and
  9089 and fails closed below). `release/manifest.json` rebuilt (101 migrations; `release_manifest.py --check`). CHANGELOG
  section `## V2.0-R01` with the changes of WP1–WP14, migrations 9061–9089 and the operator actions.
- `docs/v2/WP14_Production_Release_Policy.md`: the bounded production-release policy of BR-OPS-2, **draft for the Owner's
  decision** (what may be routine, what needs separate confirmation, the preconditions the tools check, rollback, ending).
- `docs/v2/WP14_Production_Upgrade_Runbook.md`: V1.0-R24 → V2.0-R01, who acts and with which authorization, pre-upgrade
  backup, upgrade, post-upgrade checks, rollback, clean start, first real intake and go-live (BR-RST-3).
- Release gate (`tools/s4/release_gate.py`), target `test`, on this branch: see "Release gate status".

### Owner actions for this release (BR-OPS-1)

Decisions: 5 (the policy, the three provider blockers as one decision, BR-TAX-5, R-14-01, the tags; listed under "Owner
decisions"; the former issue-reference decision is resolved by PR86-F09). Consequential actions: 7 (merge; PRODUCTION_DEPLOY; the backup OAuth sign-in once;
ARCHIVE_MOVE, RESET and FIRST_REAL_INTAKE recorded in the app; approval of the first real batch in the app). Every other step
of the runbook is Claude's, with complete screen steps when the Owner acts.

## Residual risks

| Id | Risk | Kind | Mitigation now | Proposed handling |
|---|---|---|---|---|
| R-14-01 (revised, PR86-F07) | Personal identifiers other than SIN and card numbers can still be stored in statement-derived text (description, payee, memo), and in other free text when written in a form the patterns do not recognize | privacy (BR-0.7) | extraction allowlist; the field-aware note guard (`bnx.note_text_problems`: phone, street address, postal code, account-number-shaped runs in notes, reasons, comments, remarks, summaries); field rules; skills and AI-ENTRY rules; operating-log check; originals complete in Drive | Accepted 2026-12-19 (Owner-delegated decision 4; limits and false-positive trade-offs in `PR86_Final_Review_Closure.md` section 4) |
| R-14-02 | BR-TAX-5 tax tags on categories and the yearly tagged-spending summary are not implemented | requirement gap | RP-17 summarizes evidence-supported deductions and credits from filed tax documents | Deferred (Owner-delegated decision 3, 2026-12-19); since the closure verification, to the release after V2.0-R02. Implemented for that release by 9093 (`BR_TAX_5_Tax_Tags.md`, AT-BR-S39); builder-tested, not deployed |
| R-14-03 | BR-PWA-5 step and typing budgets (and BR-IN-7 timing, which depends on them) are not pinned or measured | requirement gap | quick entry, offline and the field rules are tested (AT-NOAI-03, AT-BR-S20, S35) | pin budgets per daily task and add a measured test in V2.0-R02 |
| R-14-04 | AUD-034: no measured activation benchmark with versioned volume and latency limits | performance | bulk intake is tested for correctness (AT-BR-S08), not volume | measure on the test instance after deployment |
| R-14-05 | NEW-051: a compromised authentication-service credential can mint sessions | security | platform security only (BR-0.6); no new security module | kept as accepted open risk |
| R-14-06 | Provider cases not run: real Drive and mail access by a host (S08 `drive`, INT-9 `drive_reads`), live host reading (S31 `host_reading`) | verification | automated cover listed per entry in the register | a recorded host session on a non-production instance with synthetic files, or the Owner's acceptance |
| R-14-07 | §6.3 rows still under review: dual-copy evidence gate, cloud-usage meter and capacity signals, GCS/R2 stores and presigned uploads, document renditions, onboarding jobs | scope | kept unchanged and tested as built | decide each in V2.0-R02 |
| R-14-08 | V1.0-R04…R24 have no tags and no CHANGELOG sections of their own (only V1.0-R02, R03 are tagged); the release gate's migrations and rollback gates need the previous release tag | release record (BR-OPS-3) | the production commit `a79e7a9` is known and its manifest readable | tag `V1.0-R24` on `a79e7a9` (Owner OK) |
| R-14-09 | The first production upgrade cannot read an in-app authorization (9060 has none) | process | the Owner's statement signed with the release-signing key, bound to release, commit, manifest, instance and dates, verified before migrating, recorded after; one time only. The public key is the one committed at the Owner-created release tag, never a key the caller names (PR86-C01); the migrator identity (which can run any SQL) is trusted | none after the first upgrade |
| R-14-10 | Rollback after the clean start or after real intake loses the work done since the pre-upgrade backup | operations | the runbook freezes production until go-live; rollback is offered before the clean start | rollback after go-live is a restore of the newest V2 backup instead |
| R-14-11 | The Gateway is fail closed (503) between the V2 Worker deployment and the end of the migrations | availability | quiet window; production frozen before go-live | none |

The open items of WP1–WP13 notes that remain are listed in those notes; none of them blocks the release candidate.

## Owner decisions

On 2026-12-19 at 03:54 UTC the Owner delegated decisions 1 to 4 to Claude ("I cannot judge these; you decide"), with
safety before speed. Claude took the more cautious option of each. These are Owner-delegated decisions, recorded here; they
authorize no deployment. Any production upgrade still needs the Owner's separate authorization and signed PRODUCTION_DEPLOY.

1. **Release policy (BR-OPS-2): not put in force.** The bounded policy stays a DRAFT. Every production upgrade remains a
   separate Owner authorization, V2.0-R01 included. Reason: V2.0-R01 is the first upgrade with the new tool and has never
   run in production; routine releases without the Owner's confirmation are considered only after it has run in
   production and a later release has gone through the full procedure. Revisit at V2.0-R02.
2. **Provider blockers: not accepted.** The three NOT_TESTED cases (AT-BR-S08 [drive], AT-BR-INT-9 [drive_reads],
   AT-BR-S31 [host_reading]) stay blocking, and the BR gate stays BLOCKED. They are cleared by a recorded host session on a
   non-production instance with synthetic data before the production go-live, not by acceptance. Reason: these cases cover
   real Drive reads and the AI host's reading, which no local test exercises; a NOT_TESTED is never counted as a PASS.
   Progress (2026-12-20): all three provider cases pass with recorded Claude and ChatGPT sessions (builder evidence) and
   the NOT_TESTED register is empty: `docs/v2/WP14_Provider_Host_Session.md`.
3. **BR-TAX-5: deferred** (R-14-02; first to V2.0-R02, then, after the closure verification made V2.0-R02 the fix release,
   to the release after it). Reason: adding a feature now would change the tested and tagged release;
   RP-17 already covers the evidence-supported deductions and credits from filed tax documents.
   Update 2026-12-22: implemented for the release after V2.0-R02 (9093, `BR_TAX_5_Tax_Tags.md`).
4. **R-14-01 (revised): residual risk accepted** with the controls listed in the risk table (extraction allowlist, the
   field-aware note guard, field rules, skills and AI-ENTRY rules, the operating-log check; originals complete in Drive).
   Reason: the final review (PR86-F07) asked for exactly these controls and ruled out an enterprise DLP subsystem; the
   remaining risk is identifiers in statement-derived text in the household's own private instance.
5. **Tags: done.** Approved by the Owner 2026-12-18 23:29 UTC and created by the Owner 2026-12-19 03:51 UTC: `V1.0-R24` on
   `a79e7a9`, `V2.0-R01` on `d30bde2`.

The former decision 6 (a public tracking issue for the `issues` gate) is resolved by PR86-F09: the gate is now
`traceability` and accepts BR identifiers defined in the Business Requirements and cited in the CHANGELOG section. No
tracking issue was created.

## Internal decisions (made in this package, listed for the Owner)

1. The SIN guard runs on the whole command in `idem_begin`, before anything is stored, not per field.
2. Provider ids are exempt only under the named Drive and mail id fields of the spec (`hex_exempt.id_keys`, v1.1.3;
   v1.1.2 exempted every key ending in `id`/`ids`), only with a character outside hex (or 16 hex with a letter), and an
   exempt value keeps its label hits; digits-only values, idempotency keys, tokens and free text are scanned. Standalone
   UUIDs are record ids: the command guard and the operating-log check blank them before the SIN scan; a UUID glued to
   other letters or digits is scanned, and a SIN label next to one still refuses. Notes, reasons, comments, remarks and
   summaries also get the phone, address, postal-code and account-number checks (`bnx.note_text_problems`).
3. Payment methods and networks are refused as accounts by a trigger; existing rows are not changed (none exist in the
   synthetic fixtures; production has to be checked by the upgrade's post-checks).
4. One upgrade record per run, append-only, ended once; a stopped run resumes with the same authorization.
5. The first upgrade takes the Owner's PRODUCTION_DEPLOY from a statement signed with the release-signing key (the INS-1
   key, D-SIG-1) and bound to release, commit, manifest, instance and dates; it is recorded after the migrations, in one
   transaction, one time only. Its reference names the key and the statement as letters (hex a-p), so the SIN guard on the
   reference never reads a digit run by chance (review finding, 2026-12-18).
6. The pre-upgrade backup is the latest VERIFIED one with a PASS drill and business tables equal now (the clean-start rule
   of 9088 reused), on the first upgrade too: before 9088 the tool reads the business class from the verified 9088 file
   and compares the backup's header facts (review finding, 2026-12-18).
7. The release string stays `V2.0-R01` (release.js since WP1).
8. Rollback is a restore of the pre-upgrade backup into a new database at 9060 and a redeploy of the V1.0-R24 Worker; Neon
   history is the alternative point.
9. NOT_TESTED variants are kept in a register file with an empty Owner-acceptance field; the gate reads it and never
   converts a NOT_TESTED into a PASS.
10. The matrices are generated from the documents and checked, not written by hand.
11. AT-BR-INT-9 and AT-BR-REG were implemented in WP14 (they were the last two leaves without cases).

## Merge after the review (Owner)

Owner rule 2026-12-18 04:59 UTC: ChatGPT reviews once per stage (more only after a serious incident); Claude says when a
review is due, gives the prompt (`docs/v2/PR86_Review_Prompt.md`) and gives an explicit merge instruction. This is that
instruction for V2.0-R01.

The chain today: `main` (`a79e7a9`, V1.0-R24) ← PR #85 (`s4/briefing-2026-12-11`: briefing and BR V2.1, documents only)
← PR #86 (`v2/draft05-impl`: WP0–WP14). PR #86's branch already holds every commit of PR #85 (merged in on 2026-12-18), so
the tree that lands on `main` is the reviewed one. PR #87 (`oss/readiness-v1`, open-source readiness documents) shares no
file with them and is not part of this release.

Merge only when ChatGPT's verdict is "ready to merge", or "ready after the listed changes" and Claude has made and checked
the changes, and the five CI jobs on PR #86 are green. Owner decisions 1–5 above govern the release and go-live, not the
merge. Then, in this order:

1. **PR #85 into `main`.** "Ready for review", then **Create a merge commit**. Do not delete its branch yet.
2. **PR #86 onto `main`.** Edit the PR (next to the title) and change the base from `s4/briefing-2026-12-11` to `main`.
   Wait until the five CI jobs are green again. "Ready for review", then **Create a merge commit**. Not "Squash and merge"
   and not "Rebase and merge": the release note, the regression records and the evidence name the branch's commits by id.
3. Delete the branches `s4/briefing-2026-12-11` and `v2/draft05-impl` if you wish (GitHub keeps the PR history).
4. PR #87 stays a draft under its own review gate.

A merge deploys nothing. If `main` has moved before step 1, Claude merges it into the branch and runs the checks again
first. After step 2, tell Claude "merged": Claude runs the regression again on the merge commit (the release gate needs
records of the tagged commit), and with your OK on decision 5 tags `V1.0-R24` on `a79e7a9` and `V2.0-R01` on the merge
commit, then runs the release gate. The production upgrade follows the runbook and needs its own PRODUCTION_DEPLOY
authorization.

## Open items

- `run_br_acceptance.py --gate` is not in CI (CI runs the BR suite without the gate); the release gate and the runbook call it.
- `release_matrices.py --check` runs locally with the three BR summaries of a regression; it is not a CI step.
- Production rows with an account on a payment-method institution would block nothing but stay as they are; the upgrade's
  post-checks list them (none expected).
- AT-SIG-01 (`run_s4_core19`) printed a random 16-hex signing key id; by chance its digits could read as a SIN to the
  repository scan (guard C6), as in the PG17 C record of e454c21 (its two files were replaced by a re-run, noted in that
  record). Fixed with the review changes: it prints the key id as letters a-p.

## Review changes (ChatGPT interim review, 2026-12-18)

ChatGPT's interim review of PR #86 (verdict so far: not ready) raised three findings; all three are accepted and changed:

| Finding | Severity | Change | Test |
|---|---|---|---|
| The first upgrade checked only the backup's ledger version, later upgrades every business table | HIGH | `deploy/upgrade_release.py` compares every business table (class of 9088, read from the verified release; a table 9088 does not class is compared too) with the backup's header facts before migrating; on a schema with 9088 it uses `bnx.clean_start_final_archive(true)` | AT-BR-LIFE `upgrade_tool`: `business_changed` |
| The first upgrade's authorization was a date and a free-text reference the tool could not verify | HIGH | the Owner signs a PRODUCTION_DEPLOY statement with the release-signing key (`release_sign.py authorize`), bound to release, commit, manifest SHA-256, instance uid and dates; the tool verifies it with the committed public key and records it | `upgrade_tool`: forged, other key, expired, other commit, other instance |
| Some release gates check only a reference or a file | MEDIUM | `regression` recounts each record from its raw outputs (`record_regression.suite_counts`) and requires every suite of the tree per server; production `authorization` needs the signed statement for this release, commit and manifest (and the signed manifest, as before); the docstring states what a PASS proves and that `issues` and `log` stay reference checks (the gate is offline) | AT-BR-LIFE `gates`: `regression_recount`, `regression_incomplete`, `authorization_reference_only`, `_forged`, `_other_commit`, `_expired`, `_other_key` |

## Final review closure (ChatGPT final review, PR86-F01…F09, 2026-12-18)

ChatGPT's final review (verdict "READY AFTER THE LISTED CHANGES") raised nine findings, all accepted. The disposition of
each, the tracker reconciliation, the disclosed gaps, the derived-data privacy limits (R-14-01 revised), the provider-case
execution plan and the open Owner decisions are in `docs/v2/PR86_Final_Review_Closure.md`. In short: the first upgrade's
signed statement also names the pre-upgrade backup and the whole first upgrade is one transaction (F01, F02, F03);
later PRODUCTION_DEPLOY authorizations are scoped to a release and this instance (F04); the manifest lists the executable
source, which the upgrade tool and the release gate check (F05); detector v1.1.3 narrows the provider-id exemption (F06);
notes get a field-aware privacy guard (F07); the BR gate has one verdict (F08); the `issues` gate became `traceability`
(F09).

## Closure verification (ChatGPT, PR86-C01…C05, 2026-12-19)

ChatGPT's verification of the F01…F09 closure returned NOT CLOSED with five new P1 findings, all accepted and fixed in
release candidate **V2.0-R02** (`docs/v2/PR86_Closure_Verification_Fixes.md`): the production key comes only from the
Owner-created tag (C01); the runner, the upgrade tool and the manifest share one migration inventory and the runner applies
exactly the manifest's files (C02); the SIN detector specification is signed source (C03); regression records state that the
tested tree was clean and the gate accepts only such records (C04); the BR gate requires exactly one result per leaf and
variant (C05). V2.0-R01 stays tagged on `d30bde2` and is not deployed; its tag is not moved. The gate status below is
V2.0-R01's; V2.0-R02 is gated after its tag.

Re-check (ChatGPT, 2026-12-19): C02…C05 closed; C01 partly closed (the release gate and the real-instance installer did not
check the tag on the Owner's repository). Corrected on PR #93: all three production paths use
`release_sign.owner_release_key`; details in `PR86_Closure_Verification_Fixes.md` section 4.

Second re-check (ChatGPT, 2026-12-19, REVISE): P1-01 (the Owner tag check could be redirected by caller git settings) and
P1-02 (the real-instance installer decided enforcement from `--data-class`; binding skipped release checks). Corrected at
`87cec56`: isolated git for the trust anchor; the installer's class read from the database first; binding on a real
instance needs the Owner's signed `BIND_OWNER_IDENTITY`. Details in `PR86_Closure_Verification_Fixes.md` section 5;
evidence package `PR93_P1_Remediation_Evidence.md`.

## Release gate status

`tools/s4/release_gate.py` on the release candidate (release V2.0-R01, commit `d30bde2`, the main merge commit of PR #91,
target `test`, data class synthetic, requirements BR-OPS-2, BR-OPS-3, BR-OPS-4, BR-RST-2, BR-ACC-1, the three regression
records of `d30bde2` below, rollback to V1.0-R24 by section 5 of the runbook, daily log entry 2026-12-19), run 2026-12-19
03:51 UTC after the Owner created the tags on GitHub (decision 5, approved 2026-12-18 23:29 UTC; `V1.0-R24` on `a79e7a9`,
`V2.0-R01` on `d30bde2`, both checked with `git ls-remote`): **PASS**, every gate ok. Evidence classes as the gate prints
them. A PASS for target `test` is not a production deployment: the production target needs the signed manifest and the
Owner's signed PRODUCTION_DEPLOY authorization (runbook sections 1 and 2), and the regression records are the builder's
runtime evidence, not independent verification.

| Gate | Result | Evidence |
|---|---|---|
| version, manifest, source, authorization | ok | VERIFIED |
| regression (three records of `d30bde2` recounted from their raw outputs, every suite per server) | ok | RECOUNTED |
| migrations (the V1.0-R24 manifest read from its tag; no released migration edited), tag | ok | VERIFIED |
| changelog, traceability, rollback, log, data_class | ok | REFERENCE |

The BR gate (`run_br_acceptance.py --gate`) is **BLOCKED** on every server: the three provider cases of
`tests/br/not_tested_register.json` (AT-BR-S08 `drive`, AT-BR-S31 `host_reading`, AT-BR-INT-9 `drive_reads`) have no Owner
acceptance (decision 2). No NOT_TESTED is counted as a PASS.

## Regression

Records in `EVIDENCE/regression/` (index `README.md`). Builder evidence (AUTHOR_RUNTIME_EVIDENCE), not independent.

| Commit | Servers | Result | Found and fixed |
|---|---|---|---|
| `e454c21` | PG16 C, PG17 C | 6 failures each | the command guard read a `merge_into` UUID as free text (AT-SIN-02); the first v1.1.2 exempted the provider shape under key and token keys (AT-ACP-SIN-01, AT-ID-01); AT-MUT-04 named one guard; the S13 fixture's schema head and the field rule table header were stale. Fixed in `a3a3875` |
| `a3a3875` | PG16 C, PG17 C | PG16 C green; PG17 C 1 failure | AT-BR-S33 `sessions`, at random: the operating-log check read a session UUID holding a Luhn-valid run as a SIN (since 9087). Fixed in `d58e142` (9089, AT-SIN-04) |
| `d58e142` | PG16 C, PG17 C | 1 failure each | AT-BR-LIFE `upgrade_tool`: the test's seeded pre-upgrade backup carried the UTC date, so the backup of the upgraded data was refused `DUPLICATE_LOCAL_DATE` (one VERIFIED backup per local date) except in the evening, Toronto time. Test defect; fixed in `c07ef96`, which also notes the rule in the runbook |
| `c07ef96` | PG16 C, PG17 C, PG17 ICU (en-US) | green | G0 40/40 and all 32 S4 core suites on each (368 / 367 / 367 pass, 0 fail, 3 skip = the BR NOT_TESTED); BR 52 PASS, 0 FAIL, 3 NOT_TESTED of 55 leaves, variants 105 / 0 / 3, identical on the three servers; black-box 51/51; PWA 28/28; dispatch simulation PASS |
| `4947f97` | PG16 C, PG17 C, PG17 ICU (en-US) | 1 failure each | final review closure (PR86-F01…F09): AT-INV-01, the inventory's declared helper list lacked the three new 9089 objects (`owner_authorization_scope`, `sin_command_has`, `note_text_problems`). Test list fixed in `39a0103`. Every other suite passed, BR 52/0/3 |
| **`39a0103`** | **PG16 C, PG17 C, PG17 ICU (en-US)** | **green** | G0 and all S4 core suites on each (pass counts: PG16 C 369, PG17 C 368, PG17 ICU 368; 0 fail; 3 skip, which are the BR NOT_TESTED); BR 52 PASS, 0 FAIL, 3 NOT_TESTED of 55 leaves, variants 106 / 0 / 3, identical on the three servers; black-box 51/51; PWA 28/28; dispatch simulation PASS |
| `c502e5d` (main, merge of PR #90) | PG16 C, PG17 C, PG17 ICU (en-US) | 1 failure each | the main merge commit, tree identical to `d5b648c`, run 2026-12-18 23:27 to 2026-12-19 00:16 UTC: AT-BR-LIFE [upgrade_tool], the case signed its synthetic PRODUCTION_DEPLOY authorization on the UTC date while the upgrade tool checks the household's local date, so from 19:00 to 24:00 Toronto the first upgrade was refused (`FIRST_UPGRADE_AUTHORIZATION_MISMATCH`). Earlier runs fell outside that window. Test fixed after the merge (the case dates the statement on the local date; no product change) and the runbook says to sign on a machine in the household time zone. Every other suite passed, BR 51/1/3 |
| **`d30bde2`** (main, merge of PR #91) | **PG16 C, PG17 C, PG17 ICU (en-US)** | **green** | the release candidate, run 2026-12-19 02:40 to 03:28 UTC (22:40 to 23:28 Toronto, inside the window that failed at `c502e5d`): G0 40/40 and all S4 core suites on each (pass counts: PG16 C 369, PG17 C 368, PG17 ICU 368; 0 fail; 3 skip, which are the BR NOT_TESTED); BR 52 PASS, 0 FAIL, 3 NOT_TESTED of 55 leaves, variants 106 / 0 / 3; black-box 51/51; PWA 28/28; dispatch simulation PASS |
| **`8292512`** (V2.0-R02 candidate, PR #93) | **PG16 C, PG17 C, PG17 ICU (en-US)** | **green, tree clean** | closure verification fixes PR86-C01…C05, clean worktree, 2026-12-19 04:42 to 05:31 UTC: 369 / 368 / 368 pass, 0 fail, 3 skip (the BR NOT_TESTED); BR 52 / 0 / 3 of 55 leaves, 106 / 0 / 3 of the 109 registered variants; black-box, PWA, simulation pass; every record `Tree: clean` |
| **`5d51ced`** (V2.0-R02 candidate, PR #93) | **PG16 C, PG17 C, PG17 ICU (en-US)** | **green, tree clean** | C01 correction after ChatGPT's re-check (Owner repository tag on every production path), clean worktree, 2026-12-19 14:20 to 15:11 UTC: 369 / 368 / 368 pass, 0 fail, 3 skip (the BR NOT_TESTED); BR 52 / 0 / 3 of 55 leaves, 106 / 0 / 3 of the 109 registered variants; black-box, PWA, simulation pass; every record `Tree: clean` |
| **`87cec56`** (V2.0-R02 candidate, PR #93) | **PG16 C, PG17 C, PG17 ICU (en-US)** | **green, tree clean** | P1-01/P1-02 remediation after ChatGPT's second re-check (isolated trust-anchor git, installer class from the database, signed binding), clean worktree, 2026-12-19 16:33 to 17:31 UTC: PG16 C 371 pass, PG17 C 370, PG17 ICU 370; 0 fail, 3 skip (the BR NOT_TESTED); new suite core32 2 / 2 on each; BR 52 / 0 / 3 of 55 leaves, 106 / 0 / 3 of the 109 registered variants; black-box, PWA, simulation pass; every record `Tree: clean` |
| **`ad168ce`** (V2.0-R02 tag target, main after PR #94) | **PG16 C, PG17 C, PG17 ICU (en-US)** | **green, tree clean** | merge commit of PR #94 (Owner release key `release/release-signing.pub`, key id `a89114cfe751c506`, and the Owner's manifest signature, `release_sign.py verify` VALID), clean detached worktree, 2026-12-20 03:14 to 04:15 UTC: PG16 C 371 pass, PG17 C 370, PG17 ICU 370; 0 fail, 3 skip (the BR NOT_TESTED); BR 52 / 0 / 3 of 55 leaves, 106 / 0 / 3 of the 109 registered variants; black-box, PWA, simulation pass; every record `Tree: clean`; release gate REFUSED only on `tag` (no tag yet) |

The commits after `39a0103` change only evidence, documents and the CI job timeout (45 to 75 minutes: the CI run of
`39a0103` was cancelled at the limit, its S4 suites taking 30 minutes on that runner against 19 on `d39d6b1`). Static
checks at `39a0103`: release manifest OK (101 migrations, executable source matches), field rule table 726 fields and 0
problems, SIN detector spec in step with its generator, license headers, skill index, signature file check, issue guard
self-test, SIN (detector 1.1.3) and PAN repository scans 0 hits, gitleaks 0 leaks, release matrices `--check` 0 problems
(regenerated from the `39a0103` BR summaries).
