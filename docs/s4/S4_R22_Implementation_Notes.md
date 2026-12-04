# S4 V1.0-R22 — SIN detector v1.1.1: fingerprints are hex-exempt (migration 9058)

`DRAFT — AI-generated` (Claude). Not yet confirmed by the Owner.

| Field | Value |
|---|---|
| Release | V1.0-R22; schema range 9057–9058 |
| Issue | ISS-20261204-040 (HIGH), found by the CI of PR #80 (R21); its companion ISS-20261204-039 was fixed in R21 |
| Authority | Owner 2026-12-04 00:12: "一步到底做完全部"; G1/G3 |
| Tests | corpus case r30 (Python, JavaScript and SQL parity in AT-SIN-11; expected rule in AT-SIN-12); AT-SIN-11 also checks that the database spec equals the file |

## Defect

Every reply to an AI host (MCP and the Business API with a bearer token) passes the SIN guard. A statement item in
`fin.draft.get_for_confirmation` carries `payload.source_fingerprint`, 64 hexadecimal characters. The detector exempts a whole hex
value only under a key whose last token is a hex key token (`id`, `uuid`, `hash`, `sha256`, `digest`, …); `fingerprint` was not one.
A random 64-hex value contains a nine-digit decimal run that passes Mod 10 about 1.5 % of the time (738 of 50,000 random values;
0 under `plan_hash` and `scope_digest`), so the reply to an AI host was refused for about 1 − 0.985ⁿ of the drafts with n lines.
Before R21 the refusal itself failed (ISS-039) and the host saw `422 VALIDATION_FAILED`.

## Change

| Part | Change |
|---|---|
| `spec/sin-detector/sin_detector_v1.json` | version 1.1.1; `hex_exempt.key_tokens` adds `fingerprint`, `fingerprints` |
| `tools/s4/gen_sin_detector_spec.py` | the same; `--check` is clean (the Unicode tables are not regenerated) |
| `db/migrations/9058_s4_sin_fingerprint_hex_key.sql` | `create or replace bnx.sin_detector_spec()` with the new spec (as `bnx_definer`, like 9042) |
| Worker, Executor | unchanged code: both load the spec file |
| Corpus | template `{hex64:…}`; case r30: the same Luhn-bearing 64-hex value under `source_fingerprint` and `fingerprints` is exempt, under `note` it is `R_MOD10`; corpus version 1.1.1 |
| Release | V1.0-R22, schema range 9057–9058, PWA shell cache name, `release/manifest.json` |

**D-9058-1 (delegated; confirmed by the Owner 2026-12-04 09:40).** The exemption keeps the D-9011R-1 limits: only a whole value of digest length
(32, 40, 64 or 128 hex characters, or a UUID), only under a key whose last token is the hex key token, never under a labelled key,
and never in free text. A real SIN written into a fingerprint field would have to be a whole 64-hex token to pass, which a SIN is not.

A detector version bump makes stored document scans due for re-scan (DOC-SIN-14); the production instance has no stored documents.

## Deployment (G3)

Neon backup branch → `wrangler deploy` of the R22 Worker (its range 9057–9058 serves the old head) → installer re-run (applies 9058)
→ `wrangler secret bulk` of the `runtime` object (the re-run sets new passwords). Test instance first, then production.
