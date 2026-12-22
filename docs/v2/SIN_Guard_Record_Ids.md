<!-- Copyright 2026 Walter Luo -->
<!-- SPDX-License-Identifier: Apache-2.0 -->
# SIN-UUID-01: the reply guard reads record ids as references

Status: Implemented, Builder-tested. Work item for the release after V2.0-R02. No migration; the detector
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

The first version of this change (up to PR #105 head 21933e82) set a run aside inside any UUID-shaped token, wherever it stood. The
independent review of V2.0-R03 (R03-09) showed that text a person or a document wrote could then carry a UUID-shaped SIN past
the guard. The guard now goes by where a value comes from, not by what it looks like.

- `apps/worker/src/record_refs.js` lists, per catalog tool, the places of the reply where the database writes a record id from
  one of its own uuid columns under a key the detector does not know as an id key. Each place has an anchored form. Only the
  capture groups of the form hold record ids. One place, the stored snapshot's `artifact_ref`, also holds the file's SHA-256.
- `scanResponse(v, tool)` (apps/worker/src/sin_detector.js) sets a hit aside only when the value stands at a declared place of
  that tool, the whole value has the declared form, the hit lies wholly inside a captured record id, and it is not a label hit.
  `refuseSin` in apps/worker/src/index.js is its only caller and passes the tool name.
- A tool without an entry, an unknown tool and a place below a key that is not a plain name get no exemption.
- Without declared places the detector is unchanged. The parity corpus (Worker, Executor, database) and every other guard call
  it so.

Still refused:

- a UUID-shaped value in any other place: a note, a description, `state_meaning`, a key, another tool's reply;
- a declared place whose value is anything but the declared form (`see <uuid>`, `<uuid>7`, `ref<uuid>`);
- free text inside a composed value, such as the source text in an RP-06 row key: only the ids around it are set aside;
- a SIN or ITN label next to the run, and any value under a labelled key (`sin`, `social_insurance_number`).

## How the list was collected, and what a gap does

1. Static reading of the database functions reachable from the MCP tools of the catalog, for uuid columns under other keys.
2. An instrumented copy of the detector recorded, during local test runs, the path and form of every UUID that stood under a key
   the detector does not exempt: all 57 acceptance leaves, the core suites on PG17 and the blackbox suites. Every place seen in an
   MCP tool's reply is on the list, except the two below. This run and a second reading added six places the first reading had
   missed.
3. UT-SIN-RESP-02 checks the list against the catalog names and the uuid fields of the output schemas.

Left out on purpose: the RP-07 payee row key and the RP-17 missing-slip row key hold source text next to the id. `pwa.fx_valuation_runs`
is refused to AI hosts by the database.

The list can still miss a place no test reached. Such a place fails closed: about 1 in 500 random ids there is refused as
`SIN_CANDIDATE_REFUSED`, as in V2.0-R02, and nothing leaves the Worker. The remedy is one more entry.

## Tests

| Test | Where | What it shows |
|---|---|---|
| AT-SIN-RESP-01 | tests/blackbox/api.test.mjs | Real database reply with `created_by` set to the fixed id: passes on MCP and REST. Refused on both surfaces: a SIN in `state_meaning`, the id alone or `see <id>` in `state_meaning`, `SIN <id>`, `NAS: <id>`, an id glued to letters. |
| UT-SIN-RESP-01 | tests/blackbox/unit.test.mjs | The fixed id passes only at the declared places of the draft tool; the same id in a note, as a key, in another field or in another tool's reply is refused. |
| UT-SIN-RESP-02 | tests/blackbox/unit.test.mjs | Every entry names a catalog tool, every form is anchored, uuid fields of the output schemas are covered; composed row keys pass, and are refused when a SIN stands in their text part. |
| AT-SIN-C4 | tests/py/run_s4_core5.py | Unchanged: the Worker guard still refuses SIN and ITN values in a reply. |

## Open items

- The Executor and the database have no reply guard of this kind. Their detectors and the spec stay at v1.1.3.
- Independent verification by ChatGPT at the next release review.
