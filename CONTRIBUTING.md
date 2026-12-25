# Contributing to Balnexa

Balnexa welcomes reproducible bug reports, documentation improvements and engineering contributions when its public contribution channels are available. The maintainer decides scope, acceptance and release timing.

## Reporting an issue

Use the repository issue forms for ordinary defects, false privacy-guard refusals, ideas and questions. Include the Balnexa release, environment, expected behavior, actual behavior, and minimal synthetic reproduction steps. Do not include actual statements, personal identifiers, financial records, credentials, instance URLs or private logs. For security or privacy issues, follow [SECURITY.md](SECURITY.md) instead.

## Proposing a change

1. Discuss the issue and proposed scope with the maintainer before significant work.
2. Work on an isolated branch against the intended baseline. Keep changes focused and avoid unrelated edits.
3. Preserve accounting invariants, permission boundaries, evidence traceability and human approval of financial drafts.
4. Never modify committed migration bytes or frozen reference oracles. Use a forward migration when required and update release metadata according to the existing release process.
5. Add synthetic regression cases that demonstrate the fix and run the relevant checks from [Quick start](docs/QUICKSTART.md).
6. Open a pull request with the issue reference, scope, changes, test commands and outcomes, known limitations and any migration or upgrade impact. Disclose tests that could not be run.
7. Address review findings and wait for maintainer approval. Do not merge or publish a release on the maintainer's behalf without authorization.

AI-assisted contributions are welcome when reviewed by a responsible contributor. Do not include confidential prompts, source materials or session links. Do not claim independently verified tests that were not run.

## License

Contributions intentionally submitted for inclusion are governed by the Apache-2.0 contribution terms unless explicitly stated otherwise. Submit only material you are authorized to contribute; preserve third-party attribution. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

## Release discipline

The maintainer controls main, release milestones, migration compatibility and publication. Release changes are recorded in [CHANGELOG.md](CHANGELOG.md). A merged PR, deployment, and a published GitHub Release are separate events.
