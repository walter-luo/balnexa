# Balnexa quick start — synthetic evaluation

This guide targets the V1.0-R24 implementation baseline. It is an entry point for evaluation, not a production installation certificate. The deployment outline is based on the existing synthetic deployment runbook and installer interface. A fresh end-to-end installation using this guide has not yet been independently verified.

## 1. Obtain the source

Once public access has been approved, clone the repository. Until then, repository access is required.

    git clone https://github.com/walter-luo/balnexa.git
    cd balnexa

For reproducibility, select the approved release commit or tag after it is published. The original V1.0-R24 implementation commit is a79e7a9839641cdc6ead0327a61e37d0106c616f; documentation changes may be published at a later commit. Do not assume a Git tag or GitHub Release exists merely because the code contains a version string.

## 2. Run a small local check

Prerequisites: Git, Node.js (the deployment runbook uses Node 22), npm, and Python 3 for the Python tools. Use an isolated evaluation checkout. The following Gateway unit tests do not require a database:

    cd apps/worker
    npm ci
    cd ../..
    node --test tests/blackbox/unit.test.mjs

The database, API and browser regression suites have additional requirements. PostgreSQL 16/17 and a configured synthetic test harness are required for database tests. Review the test harness before running it; never point a test at production. The PWA tests use Playwright. Historical test evidence is not a substitute for your own test result.

## 3. Understand the deployment components

| Component | V1 evaluation architecture |
| --- | --- |
| PostgreSQL | A new synthetic Neon PostgreSQL instance, isolated from any real household |
| Gateway and PWA | Cloudflare Worker serving REST/MCP and static PWA assets |
| Configuration | A dedicated Worker, KV namespace and Google OAuth client |
| AI workflows | Optional authorized MCP connection and versioned generic skills |
| Documents | Household-controlled storage; use invented documents for evaluation |

Use separate resources and credentials for testing. Check provider pricing and quotas before creating anything; no free-tier availability is promised. This guide does not authorize cloud resource creation or changes.

## 4. Inspect the installer before deployment

The source installer is [deploy/install_instance.py](../deploy/install_instance.py). From the repository root, inspect its help:

    python3 deploy/install_instance.py --help

The installer accepts database connection information, runtime host, project identity, application origin, KV namespace, Google OAuth client, data class, secrets directory and a plan mode. Use synthetic data class and values belonging only to a new test instance. Keep credentials out of Git, terminal transcripts, screenshots and issue reports.

First prepare and inspect an installer plan using its documented --plan option, which is intended to validate inputs without applying changes. Do not proceed to installation if inputs, target identity, release checks or permission boundaries are uncertain. The exact provider setup, owner binding, Worker secret installation, health checks and upgrade order require a current release-specific deployment procedure.

The existing internal deployment runbook includes historical operational records. A fully sanitized, independently replayed public deployment procedure is still a public-release prerequisite. This outline does not replace that verification.

## 5. Verify a synthetic instance

Before using AI workflows, verify the instance health response, schema compatibility, sign-in, ordinary PWA entry, human approval of a synthetic draft, and the authorized MCP endpoint. Confirm the AI cannot bypass approval or post its own drafts. Check the [skill index](../skills/INDEX.csv) and [skill guide](../skills/README.md) for the versioned procedures.

If a check fails, record the actual version and a minimal synthetic reproduction. Follow [Contributing](../CONTRIBUTING.md) or the [Security policy](../SECURITY.md), as appropriate.

Do not import real financial data until the relevant installation, security, backup/restore and acceptance checks have been reviewed and approved by the instance operator.
