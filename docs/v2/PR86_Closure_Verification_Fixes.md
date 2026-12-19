<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# PR #86 closure verification: findings C01…C05 (V2.0-R02)

ChatGPT's closure verification of PR86-F01…F09 (2026-12-19, on `main` at `09f548c`) returned **NOT CLOSED**: F01, F05 and
F08 partly closed, and five new P1 findings (PR86-C01…C05). All five were checked against the code and accepted. This note
gives the disposition of each. The fixed candidate is a new release, **V2.0-R02**: V2.0-R01 (`d30bde2`) stays tagged and
not deployed, and no published tag is moved. Production stays on V1.0-R24 and is frozen; the Owner's decisions of
2026-12-19 (`WP14_Release.md`, "Owner decisions") are unchanged, except that BR-TAX-5 moves to the release after V2.0-R02.

Status words as in the project rules. Everything here is **Builder-tested** by Claude (AUTHOR_RUNTIME_EVIDENCE); nothing is
independently verified until ChatGPT re-checks it.

## 1. Disposition by finding

| Finding | Disposition | What changed | Tests (acceptance criteria) |
|---|---|---|---|
| PR86-C01 production signing key selectable by the caller | Accepted; Implemented; Builder-tested | `deploy/upgrade_release.py` and `tools/s4/release_gate.py` have no `--public` option any more. The production trust anchor is `release_sign.release_key()`: the Owner's key is `release/release-signing.pub` as committed at the Owner-created tag `refs/tags/<release>`, which must name the release commit; the working-tree copy must be the same bytes. Every production path also reads the tag from the Owner's repository (`release_sign.owner_release_key`: `owner_tag`, `git ls-remote` of `RELEASE_REPOSITORY`), so a tag made only in the local checkout is not enough; after the re-check (section 4) this covers the upgrade tool, the release gate (target production) and the installer (`--data-class real`), and fails closed when the tag is absent there, on another commit or unreadable (`RELEASE_TAG_MISSING`, `RELEASE_TAG_MISMATCH`, `RELEASE_TAG_UNVERIFIED`, `RELEASE_KEY_MISSING`, `RELEASE_KEY_MISMATCH`). The installer does the same for `--data-class real`: `--release-pub` is refused and the signature is required. Synthetic-key testing stays separate: an in-process hook (`upgrade_release.TEST_TRUST`) that no command-line option or environment variable reaches | AT-BR-LIFE `upgrade_tool` (`trust`): `--public` is an unknown option (exit 2); this checkout is refused without the Owner's tag; on a synthetic repository: no tag, a tag on another commit, no committed key, a replaced working-tree key each refused, the tagged key accepted; the remote tag read from a synthetic "Owner repository", missing and unreachable → none; `owner_release_key` and the installer's `real_release_key` with an Owner repository that has the tag (VALID), lacks it (`RELEASE_TAG_UNVERIFIED`), has it on another commit (`RELEASE_TAG_MISMATCH`) or cannot be reached (`RELEASE_TAG_UNVERIFIED`). AT-BR-LIFE `gates`: `authorization_key_replaced` refused; the production candidate passes with the key committed at its tag and the tag on a synthetic Owner repository, and is refused when that repository lacks the tag, has it on another commit or cannot be reached (`owner_tag_missing`, `owner_tag_moved`, `owner_unreachable`); a test candidate needs no remote tag. AT-SIG-01 (core19): a real install refuses `--release-pub` and needs the tag key. AT-BR-LIFE `isolation`: `--data-class real` refused before the database is touched |
| PR86-C02 checked and executed migration sets differ | Accepted; Implemented; Builder-tested | One inventory, `db/tools/run_migrations.py inventory()`: every entry of the directory must be a file named `<4 digits>_<lower-case name>.sql`, and no version may appear twice; anything else stops the run before any migration is applied. `load(expected=)` checks the manifest's `{file: SHA-256}` on the very bytes it then applies (`--manifest` on the command line). The upgrade tool, the release manifest builder and the runner use this one inventory; the first upgrade loads with `expected` (the verified set is the applied set) and later upgrades call the runner with `--manifest` | AT-BR-LIFE `upgrade_tool`: a directory with a non-migration file and one with a second file of version 9089 are refused (`RELEASE_MISMATCH`); `runner`: the runner itself refuses a malformed name, a duplicate version, an unlisted file and a changed file, and accepts exactly the manifest's set. G0 and core1 (runner suites) unchanged and green |
| PR86-C03 SIN detector spec not in the signed source | Accepted; Implemented; Builder-tested | `spec/sin-detector` is in `release_sign.SOURCE`; the manifest lists `spec/sin-detector/sin_detector_v1.json` with its SHA-256, so the signature binds it and `check_source` rejects any difference | AT-BR-LIFE `upgrade_tool`: `sin_spec_signed` (the spec is listed), `sin_spec_edited` (a tree whose spec was edited after signing is refused, `SOURCE_MISMATCH`) |
| PR86-C04 regression provenance (dirty tree) | Accepted; Implemented; Builder-tested; clean-tree regression done (section 2) | The cause of `"dirty": true` in the `d30bde2` records: the two untracked `node_modules` symbolic links the test runs need in the worktree (`apps/worker/node_modules`, `tests/pwa/node_modules`); `.gitignore` had `node_modules/`, which does not match a link. No tracked file differed. Now: `.gitignore` has `node_modules`; every BR summary records `dirty_files` (the `git status --porcelain` lines); `record_regression.py` refuses a run of another commit, copies each server's BR summary and writes `- Tree: clean` or `- Tree: DIRTY (…)` in the record; the release gate's `regression` gate accepts only records stated clean | AT-BR-LIFE `gates`: `regression_dirty` refused. The V2.0-R02 regression records state `Tree: clean` on all three servers |
| PR86-C05 BR gate by leaf only | Accepted; Implemented; Builder-tested | `tests/br/registry.json` names the required `variants` of every leaf (109 in all; they must equal the variants the case modules implement). `gate_verdict` requires exactly one result per (leaf, variant): a missing, duplicated or unregistered variant, case modules that differ from the registry and a leaf without registered variants block. A register entry with no NOT_TESTED result (not run, no result, or no longer registered) is stale and blocks. The test defect (an empty register expected BLOCKED) is corrected: an empty register with every variant passed is PASS | AT-BR-LIFE `br_gate`: `variant_missing`, `variant_duplicate`, `variant_extra`, `cases_differ`, `registry_without_variants`, `accepted_provider_result_missing`, `accepted_duplicate_variant` BLOCKED; `empty_register_all_pass` PASS; `registry_equals_cases` true; the earlier F08 cases unchanged |

Also noted by the verification: BR V2.1 AT-BR-LIFE text (`Balnexa_Business_Requirements_V2.0_DRAFT.md`, line 676) still
says a release cites an issue, while the gate accepts BR identifiers (PR86-F09). The Business Requirements are the Owner's
confirmed baseline, so the wording is not changed here; it is listed for the Owner as a text correction to confirm.

## 2. Verification (builder evidence)

Release candidate V2.0-R02, code commit `8292512`, tested on a clean worktree of that commit with three server pairs
(PostgreSQL 16 C, 17 C, 17 ICU en-US), each the steps of the CI `db-tests` job, 2026-12-19 04:42 to 05:31 UTC.

| Record | Result |
|---|---|
| `EVIDENCE/regression/2026-12-19_8292512_{pg16-c,pg17-c,pg17-icu-en-US}` | green: 369 / 368 / 368 pass, 0 fail, 3 skip (the BR NOT_TESTED); `Tree: clean` on all three (BR summaries: commit `8292512…`, `dirty: false`, `dirty_files: []`); BR 52 PASS, 0 FAIL, 3 NOT_TESTED of 55 leaves, variants 106 / 0 / 3 = the 109 registered variants, one result each; black-box and PWA 0 fail; dispatch simulation PASS |

The BR gate is BLOCKED on every server by the three unaccepted provider cases only (no missing, duplicate or stale
variant). The release gate on the candidate (target `test`, these records, BR-OPS-2/3/4 and BR-GEN-7) has every gate ok
except `tag`, because `V2.0-R02` is not tagged yet; the release matrices were regenerated from these summaries (`--check`
0 problems). Builder evidence only.

## 3. What stays open

- Production stays frozen on V1.0-R24. The production upgrade needs, in order: the recorded host session that clears the
  three provider cases (decision 2), the Owner's key generated on the Owner's machine and its public key committed before
  the candidate's final regression, the tag created by the Owner on that commit, the signed manifest, a verified
  pre-upgrade backup, the Owner's signed PRODUCTION_DEPLOY and the Owner's explicit go-ahead.
- BR-TAX-5 moves to the release after V2.0-R02 (R-14-02).
- ChatGPT re-check of the C01 correction (section 4; prompt: `docs/v2/PR86_C01_C05_Recheck_Prompt.md`, second part).

## 4. Re-check (2026-12-19) and the C01 correction

ChatGPT's re-check of PR #93 at `8292512` (static, source-level; runtime results remain the builder's) found C02, C03, C04
and C05 **closed** and C01 **partly closed**: the release gate (target production) and the real-instance installer checked
the tag and the key only in the local checkout, so a locally made tag and key could satisfy them. Accepted. Correction:

- `tools/s4/release_sign.py`: `RELEASE_REPOSITORY`, `owner_tag()` (moved from the upgrade tool) and `owner_release_key()`,
  the one production check: `release_key()` offline, then the Owner repository's tag must name the same commit, and an
  absent, other or unreadable tag fails closed (`RELEASE_TAG_UNVERIFIED`, `RELEASE_TAG_MISMATCH`).
- `deploy/upgrade_release.py` (`trusted_key`), `tools/s4/release_gate.py` (`check`, target production, gate `authorization`)
  and `deploy/install_instance.py` (`real_release_key`, `--data-class real`) all use it. The repository is an in-process
  parameter for tests only; no command-line option or environment variable reaches it.
- Tests as in the C01 row above (AT-BR-LIFE `upgrade_tool` and `gates`, AT-SIG-01).

No change to C02…C05. Clean-tree regression of the corrected commit `5d51ced` (2026-12-19 14:20 to 15:11 UTC, the same
three server pairs): `EVIDENCE/regression/2026-12-19_5d51ced_{pg16-c,pg17-c,pg17-icu-en-US}`, 369 / 368 / 368 pass, 0 fail,
3 skip (the BR NOT_TESTED), `Tree: clean` on all three (BR summaries: commit `5d51ced…`, `dirty: false`, `dirty_files: []`);
BR 52 / 0 / 3 leaves, 106 / 0 / 3 variants; BR gate BLOCKED only by the three provider cases. The release gate on V2.0-R02
at `5d51ced` (target `test`, these records) refuses only `tag`. Release matrices regenerated from these summaries.
Builder evidence only.


## 5. Second re-check (2026-12-19): P1-01 and P1-02

ChatGPT's re-review of PR #93 at `c28aa3e` (verdict REVISE, merge blocked) found two P1 defects in the C01 correction.
Both accepted. Evidence package: `docs/v2/PR93_P1_Remediation_Evidence.md` (commands, exit codes, raw logs, checksums,
criterion-to-test map).

### P1-01: the Owner repository's tag could be redirected

**Root cause.** `release_sign.owner_tag()` ran `git ls-remote --tags <RELEASE_REPOSITORY> …` through `subprocess.run` with
the caller's environment, `PATH`, `HOME` and working directory. Git applies `url.<base>.insteadOf` rules from
`GIT_CONFIG_COUNT`/`GIT_CONFIG_KEY_n`/`GIT_CONFIG_VALUE_n`, `GIT_CONFIG_PARAMETERS`, the system, global (`HOME`,
`GIT_CONFIG_GLOBAL`), XDG and repository configuration (the caller's working directory, `GIT_DIR`), and the `git` found on
`PATH` was trusted. So a caller could make the fixed github.com URL read another repository that carries a matching tag.
`release_key()` had the same exposure for its local reads. Reproduced before the fix: with a `GIT_CONFIG_COUNT` rewrite,
plain `git ls-remote` of the untagged Owner copy returned the attacker copy's tag.

**Fix** (`tools/s4/release_sign.py`):
- `git_isolated(args, cwd=None)`: git from a fixed list of absolute paths (`/usr/bin/git`, `/bin/git`, `/usr/local/bin/git`,
  `/opt/homebrew/bin/git`), never `PATH`. Environment: every `GIT_*` variable dropped, together with `HOME`,
  `XDG_CONFIG_HOME`, `PATH`, `SSL_CERT_FILE`, `SSL_CERT_DIR`, `CURL_CA_BUNDLE` and `PREFIX`. Then `HOME` and
  `XDG_CONFIG_HOME` are an empty temporary directory, `PATH=/usr/bin:/bin`, `GIT_CONFIG_NOSYSTEM=1`,
  `GIT_CONFIG_GLOBAL`/`GIT_CONFIG_SYSTEM=/dev/null`, `GIT_NO_REPLACE_OBJECTS=1` plus `--no-replace-objects`,
  `GIT_TERMINAL_PROMPT=0`, `GIT_ASKPASS=/bin/false`, `GIT_CEILING_DIRECTORIES` and `LC_ALL=C`. The working directory is that
  empty directory unless a checkout is named.
- `owner_tag()` uses it with no checkout (so no repository configuration applies) and `--` before the URL. It accepts only
  a release name `V<n>.<n>-R<nn>`, parses only 40-hex lines for the exact two ref names, and takes the peeled `^{}` line for an
  annotated tag and the tag line for a lightweight tag. Missing, unreadable, timed-out or unparsable means None, and
  `owner_release_key()` then refuses (`RELEASE_TAG_UNVERIFIED`; another commit: `RELEASE_TAG_MISMATCH`).
- `release_key()` uses it for the local checkout, after checking that the path is the top of a git checkout.
- `deploy/upgrade_release.py` (`trusted_key`, the commit check) and `deploy/install_instance.py` (`real_release_key`) go
  through the same functions. `tools/s4/release_gate.py` already called `owner_release_key()`. `RELEASE_REPOSITORY` stays
  a constant. Tests pass another repository only in-process (a function argument, or `install_instance.OWNER_REPOSITORY`
  set by a test driver); no command-line option or environment variable reaches it, and the test checks the sources for
  one.

### P1-02: the real-instance installer could skip release verification

**Root cause.** `deploy/install_instance.py` decided whether to enforce the signature and trust anchor from the command
line's `--data-class` (`validate()` ran before the database was read). The installed class was compared only when
`--data-class` was given, and an omitted class defaulted to synthetic. So a re-run on an existing real instance without
`--data-class` validated as synthetic and skipped the release checks. The `--bind-owner-sub` branch of `validate()`
returned before the release checks, so binding on a real instance needed neither the signature nor the Owner's tag.

**Fix** (`deploy/install_instance.py`):
- `instance_class()` runs first in `main()`, before validation or any change. It checks whether `bnx.instance_identity`
  exists through `pg_catalog`, which every role can read. If not, the instance is new: the class is `--data-class`, or
  synthetic. If an identity row exists, the class is read as the installer acting as `bnx_definer`, or else as `bnx_migrator`
  with the kept password, and that class is the effective class. Refusals, all before anything is changed:
  `INSTANCE_UNREACHABLE`; `INSTANCE_CLASS_UNKNOWN` (no valid class row); `INSTANCE_CLASS_UNREADABLE` (exists but cannot be
  read); `MIXED_DATA_CLASS` (`--data-class` names another class). An installed instance is never taken as synthetic by
  default. `--plan` only reports.
- `validate()` then runs with the effective class. On real, `--release-pub` is refused, and the manifest signature
  (`--require-signed`) and the key committed at the Owner's tag (`owner_release_key`) are required on every path,
  `--bind-owner-sub` included (`release_problems()`).
- Binding on a real instance also needs `--bind-authorization`: the Owner's signed `BIND_OWNER_IDENTITY` statement
  (`release_sign.py authorize-bind`). The installer verifies it with the key committed at the Owner's tag and refuses it
  unless it names this release, commit, manifest, instance uid and subject (kept as SHA-256), within its dates (at most 30
  days). Synthetic and `owner_test` instances keep their workflow unchanged.
- A re-run reads the class row again before writing (step 4) and refuses an invalid or different class; it never
  defaults.

**Tests** (real production code paths): `tests/py/run_s4_core32.py` AT-TRUST-01 (no database) and AT-INST-REAL-01 (the
installer's command line on a synthetic database turned real; a tagged, signed synthetic clone for the trusted path),
AT-BR-LIFE `gates` (environment and global rewrite attacks on the release gate) and `isolation` (a new real install needs
the anchor; an installed instance keeps its class).
