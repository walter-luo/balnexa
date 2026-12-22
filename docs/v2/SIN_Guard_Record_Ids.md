<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# SIN-UUID-01: the reply guard reads record ids as references

Status: Implemented, Builder-tested (PG16 C locally). Work item for the release after V2.0-R02. No migration; the detector
specification (spec/sin-detector/sin_detector_v1.json, v1.1.3) is unchanged.

## Defect

The Worker refuses a reply to an AI host (MCP, and the Business API for AI bearers) when the reply holds a SIN or ITN
candidate (guard C4, Addendum A1 Rev 1; `refuseSin` in apps/worker/src/index.js). The detector exempts a UUID only under a
key whose last token is an id or hash token (`id`, `ids`, `uuid`, `hash`, ...). A record id under any other key is scanned
like text, and a UUID whose last group holds a run of nine decimal digits that passes Mod 10 is read as a SIN.

- About 0.19 % of random v4 UUIDs do so (measured over 200,000: 0.0019 under `created_by`, 0.0016 under `superseded_by`).
- `fin.draft.get_for_confirmation` returns `created_by`, the member id of whoever made the draft. When that id is one of
  them, every draft read through the AI host is refused as `SIN_CANDIDATE_REFUSED`.
- In tests the ids are random, so the failure is rare: CI run 50948901175, AT-CONF-04 on PG17 C (PR #104, which does not
  touch the guard).
- In production the Owner's member id is fixed at install. On an unlucky instance the refusal would be permanent.

Proof with a fixed id: `086e0cd8-81ae-4076-95cb-589870393c43` (v4; its last group holds the run). AT-SIN-RESP-01 sets
`created_by` of a real database reply to this id. Before the change the Worker answered `SIN_CANDIDATE_REFUSED`; after it,
the reply passes with its sealed link (MCP) and 200 (REST).

## Change

The command guard already treats record ids as references (9089, PR86-F06: `bnx.sin_ids_blanked`,
`bnx.sin_command_has`). The reply guard now follows the same rule, more narrowly.

- `scanJson` (apps/worker/src/sin_detector.js) takes an optional sixth argument `ids`. With it, a hit is set aside only when
  it lies wholly inside a UUID-shaped token that stands on its own (no letter or digit glued to it), in a value or a key, and
  it is not a label hit.
- `scanResponse(v)` is `scanJson` with `ids`; `refuseSin` uses it. It is the only caller.
- Without `ids` the detector is unchanged. The parity corpus (Worker, Executor, database) and every other guard call it so.

Still refused:

- a SIN or ITN label next to the run inside an id (`SIN <uuid>`, `NAS: <uuid>`), and any id under a labelled key (`sin`,
  `social_insurance_number`);
- an id glued to other letters or digits (`ref<uuid>`, `<uuid>7`);
- a run that reaches outside the id (two digits, a space, then an id that starts with seven digits);
- a SIN next to an id in the same text (only the run inside the id is set aside);
- a hex string that is not UUID-shaped (32 hex without dashes, a damaged group), digits only, any other text.

This is narrower than the command guard: that one blanks the whole id before the scan, so a run that reaches outside an id is
accepted there and refused here.

## Tests

| Test | Where | What it shows |
|---|---|---|
| AT-SIN-RESP-01 | tests/blackbox/api.test.mjs | Real database reply with `created_by` set to the fixed id: refused before, passes after, on MCP and REST. Still refused on both surfaces: a SIN in `state_meaning`, `SIN <id>`, `NAS: <id>`, an id glued to letters. |
| UT-SIN-RESP-01 | tests/blackbox/unit.test.mjs | The detector reads the fixed id as a SIN under `created_by`, `superseded_by`, in a note, as a key and in an array; the reply guard sets those aside. Twelve cases are still refused, eleven exactly as the detector refuses them. 2,000 deterministic v4 ids: none refused under `created_by` or `superseded_by`. |
| AT-SIN-C4 | tests/py/run_s4_core5.py | Unchanged: the Worker guard still refuses SIN and ITN values in a reply. |

## Open items

- The Executor and the database have no reply guard of this kind. Their detectors and the spec stay at v1.1.3.
- Independent verification by ChatGPT at the next release review.
