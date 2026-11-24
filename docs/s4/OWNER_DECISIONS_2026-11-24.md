# Owner decisions — 2026-11-24

`DRAFT — AI-generated` (Claude) record of the project Owner's instructions; authoritative once the Owner confirms it.

## Reviewer AI reads drafts (06:06, America/Toronto)

| ID | Decision | Effect |
|---|---|---|
| D-9054-1 | "A": reading a draft is a read (`finance.read`), so that the read-only reviewer AI reviews a draft before a member approves it | Migration 9054, V1.0-R16 (`docs/s4/S4_9054_Implementation_Notes.md`) |

## Fewer Owner steps to go-live (07:02, "同意 G1 G2 G3 G4 G5")

The Owner asked at 06:06: "我需要你设计减少我的动手操作，尽快完成一版上线" (design the work to reduce my manual steps and go live with a first version soon). Claude proposed G1–G5; the Owner agreed to all five. Each holds until the production instance is live (roadmap #10 done), unless the Owner withdraws it earlier.

| ID | Decision | Limits |
|---|---|---|
| G1 | Claude merges its own pull requests | Only when CI is green on the head, the full regression is recorded in `EVIDENCE/regression/` and the SIN, PAN, license and gitleaks scans are clean. Merge commits only; every merge can be reverted. After go-live, merges are the Owner's again |
| G2 | The Cloudflare token stays in `Documents\balnexa-deploy\cf-token.txt` until go-live | It replaces D-DEP-1's "delete after use" for this period. Claude deletes every local copy after each deploy; the Owner deletes the token and the file after go-live |
| G3 | Claude deploys to the test instance after each merge without asking first | A Neon backup branch before every deploy that changes the database. Synthetic data only |
| G4 | The open go-live decisions take the recommended values (below) | Each can be changed later |
| G5 | Batch approval in the app: "approve every approvable draft of this account" | The app first lists each statement draft (period, lines, printed opening and closing, the reviewer's verdict). Only drafts with no hold and a reviewer verdict of PASS are approved together. The member still approves in the app (C-04 unchanged). Release V1.0-R17 |

### G4 values

| ID | Value |
|---|---|
| SEC-K | K2 custody. The production instance uses the existing Owner key `owner-2026a` and drill key `drill-2026a`; no new keys |
| RET-01 | 7 daily, 4 weekly and 12 monthly backups |
| ISS-013 | The built-in two-level category list of 9045; the member may add categories |
| D-9050-3..5 | Confirmed as implemented |
| D-9054-2 | Confirmed: an AI connection reads every draft of its consented accounts, whoever prepared it |
| O-8 | Real data opens on the production instance after it is installed and its restore drill has passed |
