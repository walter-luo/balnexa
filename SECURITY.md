# Security policy

Report security and privacy problems privately, never in a public issue. Use the repository Security tab and **Report a vulnerability** if GitHub private vulnerability reporting is enabled. If it is not available, do not publish the finding; contact the maintainer through an established private channel to arrange a secure report.

## What to report privately

- Unauthorized access to another household's data or actions beyond an assigned grant.
- Accounting approval or posting bypass, or an AI connection acting beyond its consent.
- A bypass of personal-identifier or payment-card protections, or sensitive data exposed in storage, logs or output.
- Credentials, real personal or financial information, or internal instance configuration exposed in the repository, its history, pull requests, issues, releases, workflow logs or artifacts.

Include the affected version, a concise description, reproduction steps using synthetic data, and the observed impact. Do not send actual financial statements, account or card numbers, government identifiers, secrets, private session links or production logs, even in a private report. Do not test against someone else's instance or real data.

Ordinary defects, ideas and synthetic false-refusal examples belong in the issue forms when available; see [CONTRIBUTING.md](CONTRIBUTING.md).

## Coordinated disclosure

Give the maintainer a reasonable opportunity to investigate and fix a verified issue before disclosing technical details publicly. The maintainer records confirmed fixes in release notes once available and may credit the reporter with their consent.

## Release and deployment boundaries

V1.0-R24 is the current merged V1 code baseline; V2 remains under development. No version is claimed to be independently security-certified. Use a synthetic evaluation instance first and check the release notes and schema compatibility before any upgrade. Keep credentials and household data outside Git and public issue tracking. Do not depend on automated redaction alone: notifications and revision histories can retain original submissions.

Public release is subject to separate maintainer approval after review of code, history, metadata, logs, artifacts, privacy and redistribution rights.
