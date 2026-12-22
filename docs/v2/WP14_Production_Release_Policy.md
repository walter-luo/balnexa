<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# Bounded production-release policy (BR-OPS-2) — DRAFT for the Owner's decision

Status: **Proposed** (WP14, 2026-12-18). Not in force: on 2026-12-19 the Owner delegated the decision and it was decided to keep this policy out of force until V2.0-R01 has run in production; revisit at V2.0-R02 (`WP14_Release.md`, Owner decisions, 1). Until the Owner approves this policy, every production upgrade needs
its own Owner authorization (BR-OPS-2: "No blanket production, merge or deployment authority is granted now"), and the
first one is the V2.0 upgrade under the clean-start sequence (BR-RST-2, BR-RST-3).

Sources: BR V2.1 §3.12 (BR-RST-1…3), §3.13 (BR-OPS-1…5); WP11 (backups), WP13 (release gates, Owner authorizations in the
app, clean start), WP14 (migration 9089 upgrade record, `deploy/upgrade_release.py`, the rollback test).

## 1. What the policy would allow

Within the bounds of section 2, Claude may take a release from a merged commit on `main` to the production instance without
asking again for that release, provided every precondition of section 3 holds and the Owner has recorded one
`PRODUCTION_DEPLOY` authorization in the app for it (Settings, task "record Owner authorization"). The authorization is the
Owner's single action per release (BR-OPS-1): a tap in the app with the release name as its reference. Nothing else in this
policy replaces it.

The policy never covers: a merge (the Owner merges), the clean start (archive move and reset are their own authorizations,
BR-RST-2), the first real-data intake (`FIRST_REAL_INTAKE`), any restore into production, any deletion or rewriting of real
data, any new paid service or cost, or any change of who or what can read household data.

## 2. Bounds: what a release inside the policy may contain

A release is **routine** only when all of these hold; otherwise it needs the Owner's separate confirmation (BR-OPS-2):

| Bound | Routine | Needs separate Owner confirmation |
|---|---|---|
| Accounting meaning | unchanged: the AT-BR oracle values and the §4.2 effect table are the same as the previous release | any change of a posting effect, a balance rule or a report's meaning |
| Business policy | unchanged | a new rule, a changed default, a changed approval step |
| Database structure | forward migrations that add objects or replace function bodies, classified for the clean start | dropping or rewriting a table or column holding business data; a migration that changes rows of business tables |
| Real data | not read, changed or deleted by the release itself | any data migration over real rows other than adding defaults to new columns |
| Privacy and security | the excluded-field guards, consent scopes and grants are equal or stricter | a new scope, a wider grant, a new external recipient, a weaker guard |
| Cost | within free tiers and existing subscriptions | any paid item (BR-OPS-5) |
| Size | the release's CHANGELOG section lists every change with its issue or BR id | — |

Claude states in the release record which bound each change falls under. When unsure, the change is treated as needing
confirmation.

## 3. Preconditions, checked by tools before anything changes

1. **Release gate PASS** (`tools/s4/release_gate.py`, target `production`): version, CHANGELOG section with the issues it
   fixes, regression records of the release commit on PostgreSQL 16 C, 17 C and 17 ICU with no failure, release manifest
   equal to the migration files, no edited migration of the previous release (read from its tag), rollback procedure in the
   repository, the release tag on the commit, the daily-log entry, data class `real`, and the release signature.
2. **BR acceptance gate PASS** (`run_br_acceptance.py --gate`): no FAIL; a NOT_TESTED result only as a provider case the
   Owner accepted in `tests/br/not_tested_register.json`.
3. **Verified pre-upgrade backup**: the latest VERIFIED backup, a PASS restore drill of it, business tables unchanged since
   (checked again inside the database by `bnx.release_upgrade_begin`; refusals `PRE_UPGRADE_BACKUP_*`).
4. **Owner authorization** `PRODUCTION_DEPLOY` recorded in the app within 30 days and not used (consumed by the run;
   refusal `OWNER_AUTHORIZATION_MISSING`).
5. **Rollback readiness**: the previous release's Worker is still deployable (its tag exists), and the pre-upgrade backup is
   the rollback point (section 5).

## 4. The run

`deploy/upgrade_release.py --release <V…> --commit <sha> --authorization <signed statement>` as the migrator identity, after the release's Worker is deployed
(manifest rule R3: the Gateway refuses requests while the schema is outside its range, so the upgrade runs in a quiet
window). Since V2.0-R03 the whole run is one transaction: the tool checks the release against the manifest, locks the business
tables and the backup records, checks that the latest verified backup is the one the Owner's signed statement names, records the run
and consumes the in-app authorization, applies the forward migrations, and closes the run COMPLETED only at the target head
with the audit chain intact (`bnx.release_upgrade_complete`). Then the **post-upgrade accounting checks**: ledger fingerprint and
ledger version equal to the values before the upgrade, journal count unchanged, `config_status` compatible, `audit_verify`
0, and the 19 reports answer. A failed check stops the release and starts section 5.

The **release log**: the run in `bnx.release_upgrade` / `bnx.release_upgrade_end` (append-only), the daily-log entry, and the
CHANGELOG section.

## 5. Rollback

A rollback restores the pre-upgrade backup into a new database prepared at the previous release's migrations and
redeploys the previous release's Worker (procedure: `docs/v2/WP14_Production_Upgrade_Runbook.md` §5). It needs the Owner's
authorization like any restore into production. Rollback is tested on every release by AT-BR-LIFE `rollback`.

## 6. Ending or changing the policy

The Owner can withdraw this policy at any time; from then on each release needs its own authorization again. Any change of
this policy is a new version approved by the Owner.

## 7. Decision requested

Approve, change or reject this policy. Until a decision, nothing in it applies.
