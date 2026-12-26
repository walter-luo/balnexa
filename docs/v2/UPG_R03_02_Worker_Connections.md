# UPG-R03-02: a lost database connection is not a binding mismatch

Status: Implemented and Builder-tested on synthetic data. Not merged, not deployed. Production runs V2.0-R03; its connection
limit was raised by hand on 2026-12-23 with the Owner's approval, and no 503 was seen in the 78 parallel calls made after that.

Requirement: ISO-4 (the Gateway serves only the database it is bound to). Test: UT-BIND-02. No migration.

## 1. Defect

After the upgrade to V2.0-R03, parallel report calls through an AI connection sometimes got HTTP 503 `BNX_BINDING_MISMATCH`.

- Each new Worker isolate first asks the database who it is, as role `bnx_worker`. That role had 10 connections (B001).
- When no connection was free, the check failed. The Worker treated this like a wrong database: it refused the request and kept
  the refusal for 60 seconds.
- The error code was not written to the log. That the 10 connections were the cause is therefore an inference, supported by the
  result of raising the limit; no production log line shows it.

No figure was wrong and nothing was written: the calls were refused before they reached the ledger.

## 2. Change

| Place | Change |
|---|---|
| `apps/worker/src/binding.js` | an error that means the database did not answer (no SQLSTATE, class 08, class 53, 57P01 to 57P03) is asked once more after 200 ms. If that fails too, this request is refused and nothing is kept, so the next request asks again |
| `apps/worker/src/index.js` | the log lines `binding_refused` (new) and `dispatch_refused` carry the error code, never a message |
| `db/bootstrap/B001_bootstrap.sql` | `bnx_worker` gets 30 connections (was 10) in a new or recovered instance |

Unchanged: the Gateway still refuses every request while it cannot confirm the database, with the same answer. A real mismatch,
or a statement the database refused, is still kept for 60 seconds. A good answer is still kept for 10 minutes.

Why the limit is in the bootstrap and not in a migration: the migrator role may not alter other roles, by design. An instance
that was installed earlier keeps 10 until its installer identity runs once `alter role bnx_worker connection limit 30`. Production
has had this since 2026-12-23. A database restored into a new server gets 30 from the bootstrap.

## 3. Tests

UT-BIND-02, with a database double: refused once and then answered (the caller sees nothing); refused twice for each of five
codes (this request is refused, the next one is served); a wrong instance, a missing function and a missing right are not asked
again and are kept for 60 seconds; a good answer is kept for ten minutes. The test failed before the change.

NOT_TESTED: the behaviour on Cloudflare and Neon under real parallel load with this code.
