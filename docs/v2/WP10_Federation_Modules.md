# WP10 federation, AI consent subsets and the modules: 9080, 9081, 9082

Status: built 2026-12-16 on `v2/draft05-impl` (PR #86, draft). AT-BR-S15 and AT-BR-S16 pass on a fresh synthetic
database. Plan row: "WP10 | Federation, consent subsets, modules CN/HK | V4-01, S15, S16". The system is single-user
(D2, D2a): no member feature is added; the member that a household already has is used only where a test needs a
second role (a member may not switch CRA groups).

| Migration | Requirement | Acceptance |
|---|---|---|
| 9080 AI consent subsets | BR-MEM-4 | AT-BR-S15 (consent part) |
| 9081 federation between instances | BR-INST-1, BR-INST-2, finding V4-01 | AT-BR-S15 |
| 9082 CRA master switch and feature groups | BR-INST-3, BR-TAX-6 | AT-BR-S16 |

## 9080: what an AI connection may see

Since 9009 a consent recorded three subsets (account-currencies, taxpayers, tax document classes), but only the
account-currency subset was enforced. From 9080:

- The tax tools (`q_rp16_tax_income`, `q_tax_cost_pools`, `q_tax_documents`, RP-16 and RP-17 in `q_report`) need the
  scope `tax.read` for an AI connection (was `finance.read`). Their answers are narrowed to the consented taxpayers and
  labelled `CONSENT_SUBSET`; a named taxpayer outside the consent is refused `SCOPE_NOT_CONSENTED`.
- `q_tax_documents` is narrowed to the consented document classes; a class outside the consent is refused.
- A `tax.read` consent needs at least one taxpayer (`SUBSET_REQUIRED`); the consent screen offers the persons and
  document classes from `q_consent_choices`.
- The app channel is unchanged.

## 9081: federation between instances

One instance is one household database. Federation is optional, authorized on both sides and read-only.

| Part | Where |
|---|---|
| instance key | Ed25519. The Worker holds the private key (secret `BNX_FED_PRIVATE_KEY`, a JWK); the installer records the public key (`bnx.install_federation_key`). No key, no federation. |
| peers | The Owner registers each peer: instance id, project, public key, gateway origin (`cmd_fed_register_peer`); ends it with `cmd_fed_end_peer`, which also revokes its grants. |
| grants | The Owner grants a peer account-currencies (`cmd_fed_grant`). Both sides must register and grant. |
| query | The asking Worker signs the request; the answering Worker (`POST /fed/v1/query`) looks the peer up, checks the key and the signature, then calls `bnx.fed_query` as `bnx_fed_reader`; the answer is signed and checked by the asking Worker, nonce included. |
| replay | `request_log` keeps each nonce; a request older than 300 s is `FED_STALE`, a repeated nonce `FED_REPLAY`, another addressee `FED_INSTANCE_MISMATCH`. |
| view | `q_federation_view` in the app; the Worker answers it through `wrk_federation_view` with the verified peer answers. Each figure carries its instance, ledger version, dates and FX. |

A peer that did not answer, refused, has federation off, answered with a bad signature or granted nothing gives the
status `UNREACHABLE`, `REFUSED`, `DISABLED`, `BAD_SIGNATURE` or `NO_GRANT`. The view is then partial and nothing is
inferred for that peer. Without federation configured, the view shows this instance only (`NOT_FETCHED`).

Transfers between instances are legs in Unresolved Funds (either kind) on granted account-currencies. The view proposes
pairs: opposite directions, same currency and amount, dates at most 7 days apart, closest first. These are "probable".
A pair counts as internal, and leaves the external flows, only after the Owner of this instance confirms it
(`cmd_fed_confirm_pair`; Owner decision 2026-12-16). Confirming records the pair and posts nothing in either ledger.
The peer's own confirmation is shown as `peer_confirmed` only.

## 9082: CRA master switch and feature groups

Owner decision 2026-12-16: a master switch plus three feature groups per instance, all on by default. Off only hides;
it deletes nothing and changes no posted figure.

| Group | Tools |
|---|---|
| master `CRA` | the CRA module flag of the configuration version (installer activation, as before) |
| `slips` | `cmd_record_tax_slip`, `cmd_instruct_tax_slip_split` (9094), `q_rp16_tax_income`, RP-16 |
| `tax_package` | `cmd_file_tax_document`, `q_tax_documents`, `cmd_create_tax_package`, `q_tax_package`, RP-17 |
| `cost_pools` | `cmd_record_tax_regime`, `q_tax_cost_pools` |

- The Owner switches groups in the app with `cmd_set_cra_features` (stored as household settings `cra_slips`,
  `cra_tax_package`, `cra_cost_pools`; audited). `cmd_set_household_setting` does not accept these keys.
- `bnx.cra_features()` returns the flags and groups in force; `q_whoami` returns them as `features`. A group is in
  force only while `CRA` is on.
- A tool of a group not in force is refused `SCOPE_DISABLED` with the detail `CRA` or `CRA.<group>`.
- The catalog gives each such tool its `module_flags` (derived from `bnx.cra_require` in the source by
  `catalog_build.py`). The PWA menu and the MCP `tools/list` leave out a tool whose flag is false in `features`.
- While `slips` is off and `tax_package` is on, RP-17 and a new tax package list no expected slips; RP-17 notes
  `SLIPS_HIDDEN`.

## AT-BR-S16 as built

Fixture `tests/fixtures/br/S16_international.json`, oracle `br_oracle.international` (br-oracle/1.22), case
`br_cases_wp10.s16`.

- Instance A (Canada, International and CRA on):
  - a CNY account at ICBC with a mainland-format statement in simplified Chinese;
  - an HKD account at HSBC Hong Kong with a Hong Kong-format statement in traditional Chinese;
  - a CNY account at HSBC China (same brand, other jurisdiction);
  - a Canadian account with a synthetic T5 slip.
- The test reads each statement format as an AI host would and submits it whole through `draft_statement`; the Owner
  approves.
- Checked:
  - RP-01 labels in zh-Hans and en;
  - jurisdiction CN, CN, HK, CA on institution and account, and the jurisdiction filter;
  - the two HSBC institutions stay apart;
  - RP-04 keeps the statement text as written and shows the Chinese and English category names;
  - the source rows hold the text in lower case with single spaces.
- Steps: CRA off, CRA on, A slips off, B cost pools off, A slips on, Canada off, International off, all on. At each
  step, for both instances:
  - `features`;
  - the catalog tools hidden by them;
  - a probe of every CRA tool, expected `SCOPE_DISABLED:<detail>` or its normal outcome;
  - the account-currencies in view and the view's warnings;
  - RP-17 `SLIPS_HIDDEN`.
- Every step leaves posted rows and source history unchanged. Common figures (F1 balances, RP-01 in both languages,
  RP-04) are unchanged whenever both regions are on. CRA figures (RP-16, cost pools, tax documents, RP-17) come back
  identical once every group is on again. The configuration version or the audit trail records each step.

Blackbox `AT-MOD-01` covers whoami, the MCP list and refusal on REST and MCP. PWA `AT-MOD-02` covers the menu.

## Internal decisions (made in this package, listed for the Owner)

1. Tax tools for AI hosts moved from `finance.read` to `tax.read`, with taxpayer and document-class subsets.
2. Federation keys: Ed25519, private key as Worker secret `BNX_FED_PRIVATE_KEY` (JWK), public key installed by the
   installer. `DB_URL_BNX_FED_READER` is set only with EXT-FED.
3. Transfer legs are Unresolved Funds items of either kind; pairing window ±7 days, closest first.
4. Confirmation is per instance; the peer's confirmation is shown, never counted.
5. A leg without its pair makes the view partial; ending a peer revokes its grants; federation commands are
   Owner-only and app-only.
6. Request log with a 5-minute window; the own view covers every account-currency the Owner sees.
7. Gross flows exclude openings and correction pairs inside the window.
8. Pair confirmation is under the Reconciliation menu item; peers and grants under Settings.
9. CRA master switch = the existing CRA module flag (installer path); groups = an Owner app setting.
10. While slips are off, RP-17 and the tax package expect no slips (`SLIPS_HIDDEN`).
11. Worker release range `['9081', '9082']` (N-1).

## EXT-FED activation (not done; needs the installer at deploy time)

1. Generate the instance key pair; set the Worker secret `BNX_FED_PRIVATE_KEY` (JWK).
2. Run `select bnx.install_federation_key('<public key, base64url>')` as the installer.
3. Give `bnx_fed_reader` LOGIN and a password, and set the Worker secret `DB_URL_BNX_FED_READER`. AT-MIG-09 asserts
   NOLOGIN until then, so this is a deploy step and is not done by any migration.
4. The Owner registers each peer and grants account-currencies on both instances.
