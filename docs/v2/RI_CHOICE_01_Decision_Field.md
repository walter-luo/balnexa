# RI-CHOICE-01: the decision on runtime instructions is a choice

Status: Implemented and Builder-tested on synthetic data. Not merged, not deployed. Production runs V2.0-R03 (schema 9094).

Requirement: BR V2.1 BR-AI-2 (the Owner approves a change of the runtime instructions), BR-PWA-6 (every input is checked by its
business meaning). Test: AT-RI-UI-01 (`tests/pwa/pwa.test.mjs`). Migration: `9102_v2_decide_instructions_choice.sql`.

## 1. Defect

The form "decide runtime instructions" showed the decision as a free text field, so the Owner had to know and type the word
APPROVE. The catalog entry of `bnx.cmd_decide_runtime_instructions` (9087) named no values for the field, and the app draws a
choice only from the values in the catalog.

## 2. Change

| Object | Change |
|---|---|
| Catalog entry of `cmd_decide_runtime_instructions` | the input schema lists `APPROVE` and `REJECT` and requires `version` and `decision` |
| App texts | Chinese names of the two values (批准, 驳回); English shows the codes, as it does for every code |

The function is untouched; it already refused any other value. No table, grant or stored row changes. Expand-only. The command
stays in the app only; an AI host cannot decide.

## 3. Test

An AI connection records a version that needs the Owner. In each language the form offers exactly the two choices as that
language shows them; REJECT ends the first version and APPROVE activates the second. The Gateway answers 422 for a lower-case word,
another word and a missing decision. On the code of V2.0-R03 the case fails because the field is not a choice.
