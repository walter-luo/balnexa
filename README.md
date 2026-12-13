# Balnexa

**AI-first, independently deployable household finance management**

Balnexa (Family Finance Nexus) is a bilingual (English and Simplified Chinese) household finance application designed around deterministic accounting, evidence traceability, household-controlled storage and human approval of AI-generated financial drafts.

## Why Balnexa?

Balnexa separates AI-assisted financial workflows from the accounting controls that must remain deterministic. A household can use an authorized AI host to prepare drafts, reconcile statements and explain reports, while database constraints and explicit user approval control accounting effects. The browser-based PWA supports direct interaction without requiring an AI for every action.

## Current implementation

The V1 implementation baseline is **V1.0-R24**, merged into main on 2026-12-04. This is the version recorded in the Worker release definition; it does not by itself establish the current deployed version of any instance or an independently verified public release.

The V1 codebase includes:

- PostgreSQL double-entry ledger, currency and integrity checks, audit history and evidence references.
- Household-specific deployment, permission controls, draft review and member approval.
- Cloudflare Worker with REST and MCP interfaces, and an English/Chinese PWA.
- AI workflow skills for statement intake, historical entry, reconciliation, reporting, review and filing.
- Automated database, API and browser test suites, with migration digests and release compatibility checks.

The R24 pull request records 300 passing regression checks, zero failures and zero skips in the author's PostgreSQL 16 run. These are historical author-reported results, not a new independent certification.

**V2.0 is under active development.** Its requirements and implementation work are tracked separately from V1. The initial V2 acceptance harness contains 47 test leaves; acceptance remains incomplete. See [Roadmap](ROADMAP.md).

## Architecture and safety model

Each household operates its own instance. The architecture separates the Gateway and PWA, PostgreSQL accounting store, household-controlled document storage, and optional authorized AI workflows. The AI prepares drafts; a member approves through the application, and the controlled transaction path performs posting. AI must not approve or post its own drafts. Reports are intended to be traceable to their underlying queries or snapshots.

The project is not a certification of financial accuracy, security or regulatory compliance. Evaluate the software with synthetic data before considering real use.

## Getting started

- [Quick start](docs/QUICKSTART.md): inspect the code, run a database-independent test, and prepare a synthetic evaluation instance.
- [AI workflow skills](skills/README.md) and [versioned skill index](skills/INDEX.csv).
- [Changelog](CHANGELOG.md): version changes and issue references.
- [Contributing](CONTRIBUTING.md): reproducible issues, tests and pull requests.
- [Security policy](SECURITY.md): private reporting and data handling.

## Maintenance

The maintainer uses issue triage, versioned migrations, pull requests, regression evidence and release manifests to maintain the project. Codex participated in the V1.0-R21 pull-request review pilot. The intent is to continue using independent code review, security checks and regression testing as V2 evolves.

This documentation describes the repository's engineering state; external adoption and usage metrics have not been established. Public release requires separate privacy, security and licensing clearance.

## License and maintainer

Copyright 2026 Walter Luo.

Apache License, Version 2.0: see [LICENSE](LICENSE) and [NOTICE](NOTICE). Third-party components retain their applicable licenses; material not cleared for redistribution is excluded from any approved public release.

Maintainer: [walter-luo](https://github.com/walter-luo).
