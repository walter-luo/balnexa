# apps/executor — status (S4 CORE-8)

Status: **PARTIAL (local only).** The package `bnx_exec` now has the job loop and four job kinds (CORE-8, see
`docs/s4/S4_CORE8_Implementation_Notes.md`): lease client (`gateway.py`), runner with SIGTERM handling (`runner.py`),
`REPORT_RENDER` (`render.py`), `BACKUP`, `RESTORE_DRILL` and `EVIDENCE_VERIFY` (`jobs.py`, `restore.py`), object store
(`store.py`, local directory only), `age` and PostgreSQL tool wrappers. 9011a/9011c library code (`sin_detector.py`,
`doc_validator.py`) is unchanged. Exercised by `tests/py/run_s4_core15.py` and `tests/blackbox/api.test.mjs` (BB-EXEC-02).
Run: `python -m bnx_exec run --kind KIND [--item ID ...]` with the `BNX_*` environment listed in `runner.Config`.
Nothing here was run on Cloud Run, GCS or R2. 9053 (OD-BKP-B) adds the AI-run path: `airun.py` (lease and completion as
`bnx_worker`, job identity `ai-runtime`; vault handed off to Drive by the AI) and the backup format copy/1 (`copydump.py`), run by
`tools/s4/ai_backup.py` against the Neon instance.

| Item | Owning milestone | Objective acceptance tests (must run before any claim) |
|---|---|---|
| Container image: **`apps/executor/Dockerfile` written and built in CI** (`executor-image` job: tools present, package importable, a missing configuration exits 2). Still M0-A: digest pin, registry push, Cloud Run Job definitions, job launch from the Worker tick | M0-A (cloud, after authorization) | M0-A-03/04 on Cloud Run: metadata-server ID token accepted by the Gateway; SIGTERM grace behaviour |
| GCS vault store and R2 store (replacing `LocalStore`) | M0-E / M0-B | M0-E-01…07, M0-B-01…07: real upload, generation, retention lock (O-8 only), re-download |
| Neon drill branch provisioner | M0-E | AT-BKP-12/13 on Neon; SECURITY_REVIEW of the Neon API key (D-9016-7) |
| Document handlers DOC_DISCOVER / DOC_PROCESS: **done against the mock Drive** (`docjobs.py`, `providers.py`; AT-DOC2-01). Real Drive client | M0-B (OD-50) | PV-DRV-01, M0-B-01…08 on the dedicated Drive identity |
| Import, index and T1 job handlers | INT-2 (mocks next), TAX-5 (mail: the AI host reads it; Executor mail jobs retired by 9086) | AT-DOC-*, M0-B-*, AT-CRA-* (TAX-5 is behind the Owner gate G-CRA-1) |
| Drive second copy + re-hash → `bnx.wrk_record_archive_event` | DOC-1 / M0-B-08 | AT-ARC-02 (G0, passes), M0-B-08 |
| `LOGO_ARCHIVE` (WP12, 9085): built and tested against the Drive mock (AT-BR-S35 `drive`). No scheduler launches it; the instance "logos" folder (`BNX_BACKUP_DOC_FOLDERS` entry `logos:<id>`) is not created by the installer | M0-A / M0-B | AT-BR-S35 `drive` on the deployed Executor with the real Drive identity |
