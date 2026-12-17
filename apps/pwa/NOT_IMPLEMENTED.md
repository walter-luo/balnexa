# apps/pwa — status (S4 CORE-9 … AIH)

Status: **PARTIAL (built, not deployed, not claimed for G2).** CORE-10 added the handoff screens and the item-7 audit trail. AIH-1 added the AI-host consent screen (`#/consent`) and Settings → AI connections (`#/connections`). The PWA is in `public/app/` and is served by the Gateway
(`apps/worker`, `GET /app/*`). Details: `docs/s4/S4_CORE9_Implementation_Notes.md`.

What it has:
- the shell, three generic renderers and five daily screens;
- the closed menu (items 1–8 plus Settings) derived from the live catalog;
- Draft Confirm with sealed links;
- EN/中文 catalogs, accessibility, and an offline shell.

It is exercised headless by `tests/pwa/pwa.test.mjs` with every AI route and every other host blocked.

V2.1 WP12 (`docs/v2/WP12_PWA.md`) added the field rules, style B, the Owner's offline store and waiting entries, Unresolved
Funds notes, the header logo (Settings → Logo) and the member zero-storage check; built and Builder-tested, not deployed.

| Item | Owning milestone | Objective acceptance tests |
|---|---|---|
| Deployment (Workers static-assets binding, real Google client id), device check on phones | M0-A/B | G2 axis-1 rows A1-01…A1-14 on the deployed instance |
| Real-device checks of WP12: offline on a phone, logo from a phone's photo library, IndexedDB quota and eviction | provider case (registry) | AT-BR-UI provider case, AT-BR-S20 and AT-BR-S35 on a phone |
| Dedicated onboarding progress screens (Draft-04 C5) | WP-DOC | AT-NOAI-03 extended, C5 tests |
| Evidence upload widget (needs R2, O-7), IndexedDB queue / upload resume | M2 / O-7 | AT-PWA-* (Architecture), G2 |
| AT-NOAI-09 (tax screens) | WP-TAX TAX-6 (Owner gate G-CRA-1) | AT-NOAI-09, AT-CRA-10 |
| Consent subsets for `documents.read` (document classes) and `tax.*` (taxpayers) | WP-DOC / WP-TAX (G-CRA-1) | AT-AIH-10 extended |
| MCP App confirmation card | AIH-4 | AT-CONF-04, PV-UI-01…03 |
