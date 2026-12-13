# Balnexa roadmap

This roadmap is a summary of current engineering direction, not a delivery promise or a replacement for approved requirements.

| Track | Status |
| --- | --- |
| V1.0-R24 | Implemented baseline merged to main on 2026-12-04; public release and current instance deployment are separate verification gates. |
| V2.0 | Development underway in separate requirements and implementation pull requests; not accepted or released. |
| Public release | Preparation in progress; subject to full privacy, security, license and release review. |

## V1 maintenance

Maintain the deterministic ledger and validation layer, permission boundaries, PWA, REST/MCP interfaces and existing AI workflow skills. Triage reproducible issues, preserve migration compatibility and test fixes against synthetic fixtures.

## V2 engineering direction

- Strengthen transaction and report correctness using explicit event semantics and reference-oracle tests.
- Improve intake checkpoints, duplicate resolution, provenance and approval workflows.
- Refine account history, reconciliation, multi-currency reporting and international support.
- Improve backup and restore validation, permission checks, and AI workflow qualification.
- Expand acceptance coverage while preserving existing V1 regression tests.

The initial V2 acceptance harness tracks 47 leaves. The implementation PR reports an unresolved card-refund test failure and 44 leaves not yet tested at its initial work package. These are development-stage results, not V2 acceptance. Features remain proposed or incomplete until their individual acceptance evidence is verified.

## Open-source maintenance

Prepare a safe, reproducible synthetic quick start, review redistribution rights, audit publication surfaces, and establish a verified release baseline. Invite genuine feedback through the issue tracker once public release is approved. Review contributions and security reports, and publish versioned fixes with accurate test and migration notes.

No release date or adoption figure is asserted.
