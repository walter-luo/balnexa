# WP1 · Account identity (BR-ACC-2, BR-ACC-3; finding V4-03)

Migration `9061_v2_account_identity_candidates.sql` (expand-only).

| Change | Before (a79e7a9) | After |
|---|---|---|
| Uniqueness | `account_number_fingerprint_uq` UNIQUE (institution_id, number_fingerprint) | dropped; institution + currency + last four is a candidate key, never unique. Column kept, not read |
| Reference history | none: one `masked_display` per account | `bnx.account_reference_event`, append-only: PRIMARY, REPLACEMENT (successive), SUPPLEMENTARY, MANAGED. Initial event written by an insert trigger; existing accounts back-filled |
| Resolution | none in the database; the AI chose the account-currency | `bnx.account_candidates()` (all matches, events plus the current display as compared since 9059) and `q_account_resolve` (`fin.account.resolve`): MATCHED, RESTRICTED, NO_MATCH, AMBIGUOUS, INVALID_REFERENCE |
| Ambiguity | not detected | `bnx.account_identity_exception`: one open restricted exception per key; answers carry no account id or label |
| Reissue | not representable | `cmd_record_account_reference` (Owner or admin in the app, tier 3) |
| Proposal | `ACCOUNT_EXISTS` from `masked_display` only | `ACCOUNT_EXISTS` from every reference of the account, so a reissued or supplementary card is not proposed again |

Retained: `valid_account_last4`, `reference_last4`, the 9060 back-fill semantics, proposal flow, ACCOUNT_EXISTS disclosure (existence only).

Release: Worker `RELEASE.version` = `V2.0-R01` (development, unreleased), extension schema range `9060…9061`; `release/manifest.json` rebuilt.

## Evidence (author-run, PG16.15 local)

| Leaf | Result | Asserted |
|---|---|---|
| AT-BR-S07a | PASS | same tail at two institutions → two fixture accounts; one logical account keeps one id across CAD and USD; queries create nothing |
| AT-BR-S07b | PASS | shared institution + currency + tail → AMBIGUOUS, one open exception after repeats, no ids disclosed to the app or to an AI connection consented to one of the two, no grants added, proposals refused with ACCOUNT_EXISTS for two different holders; two successive replacements and a supplementary card resolve to the original account |
| AT-BR-S07c | PASS | unknown tail → NO_MATCH; repeated proposal returns the same id (`existing`); no account or journal; tails `ABCD`, `12345`, `123` refused; a seeded institution found by English and Chinese names |
| AT-BR-S07d | PASS | cash by managed reference → MATCHED; missing → NO_MATCH; colliding → AMBIGUOUS without ids; no last-four event invented for cash |

Regression: AT-R24-01 (core21) failed with the first version of 9061 because the 9060 back-fill writes only the display; `account_candidates` now also compares the current display. core21 6/6 PASS after the fix.

Open within WP1 scope, moved to WP4: `cmd_draft_statement` does not yet consult the resolver (a statement drafted against an ambiguous key is not held), and `cmd_create_account` still accepts the legacy `number_fingerprint` input. AT-BR-REG remains NOT_TESTED until the A02 registry suites are mapped into the BR runner.
