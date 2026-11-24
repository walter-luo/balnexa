# S4 V1.0-R15 — ChatGPT client registration (CIMD): implementation notes

`DRAFT — AI-generated` (Claude). D-R15-1 and D-R15-2 confirmed by the Owner (2026-11-23 22:49). Deployed 2026-11-24 03:36 UTC; ChatGPT registered by CIMD at 03:43 UTC (ISS-20261123-025 fixed).

| Field | Value |
|---|---|
| Release | V1.0-R15 (Worker only; schema range unchanged, 9052–9053; no migration) |
| Issue | ISS-20261123-025 (DEFECT): ChatGPT could not connect; the authorization page said "Unknown client or unregistered redirect URI" |
| Authority | Roadmap #7 (reviewer AI). Owner 2026-11-23 21:20: "#7 接入审核 AI" |
| Tests | `tests/blackbox/api.test.mjs` AT-AIH-06d (new); AT-AIH-06b and AT-AIH-06c unchanged |

## What happened

On 2026-11-23 at about 21:40 the Owner added `https://balnexa-test.walter-luo.workers.dev/mcp` to ChatGPT as a custom MCP server with OAuth. The authorization page of the instance answered 400 "Unknown client or unregistered redirect URI". `bnx.oauth_client` held no ChatGPT client afterwards, so the client was refused before registration.

The instance advertises `client_id_metadata_document_supported: true`. ChatGPT prefers CIMD in that case and sends the URL of its client metadata document as `client_id`. OpenAI documents the document's contents (developers.openai.com/plugins/build/auth, consulted 2026-11-23):

- `token_endpoint_auth_methods_supported` lists the methods ChatGPT can use, for example `["none", "private_key_jwt"]`;
- the legacy singular `token_endpoint_auth_method` is kept as its preference, for example `private_key_jwt`;
- ChatGPT picks a method from the intersection of that list and the server's `token_endpoint_auth_methods_supported`.

`fetchCimd` (9021) refused every document whose singular `token_endpoint_auth_method` was not `none`. The client was therefore never registered. The cause is inferred from the code, the empty client table and OpenAI's documentation. The request ChatGPT sent was not logged, so the exact client id and document have not been seen.

## What changes

1. **`fetchCimd`** (`apps/worker/src/oauth.js`): a document is accepted when `none` is among the methods the client can use. The list `token_endpoint_auth_methods_supported` decides when present. Otherwise the singular value decides, and a document with neither counts as `none`. Balnexa still offers only `none` (public client with PKCE), so the intersection is `none` and ChatGPT uses it. A client that can only use `private_key_jwt` is still refused.
2. **Reason code on the refusal page.** The 400 page ends with `(reason: <code>)`, so a refused host can be diagnosed from what the member sees. The code is fixed text and never taken from the request or the response. Codes:
   - `cimd_http_<status>`
   - `cimd_too_large`
   - `cimd_not_json`
   - `cimd_client_id_mismatch`
   - `cimd_redirect_uris`
   - `cimd_auth_method`
   - `cimd_fetch_failed`
   - `cimd_registration_refused`
   - `client_unknown`
   - `client_not_registered`
   - `redirect_uri_not_registered`
3. Release string V1.0-R15; PWA shell cache `bnx-shell-V1.0-R15`.

Unchanged:
- the CIMD allowlist (`bnx.host_profile_redirect`, profile `chatgpt_plugin_mcp`: client ids `https://chatgpt.com/oauth/client.json` and `https://chatgpt.com/oauth/<id>/client.json`; redirect URIs `https://chatgpt.com/connector/oauth/<id>` and `https://chatgpt.com/connector_platform_oauth_redirect`);
- the rule that the redirect URI must be in the fetched document;
- the consent screen and its scopes.

## Decisions

| Id | Decision | Reason |
|---|---|---|
| D-R15-1 (confirmed by the Owner 2026-11-23 22:49) | Accept a CIMD document when `none` is among its methods, whatever its preferred method | OpenAI's rule: the method comes from the intersection; Balnexa stays a public-client server (RFC 7591 §2, token_endpoint_auth_method `none`) |
| D-R15-2 (confirmed by the Owner 2026-11-23 22:49) | Show a fixed reason code on the refusal page | The Worker keeps no request log; without the code the next refusal cannot be diagnosed. The code says only which check failed |

## Limits

| Id | Limit | Follow-up |
|---|---|---|
| L-R15-1 | The diagnosis is inferred; if ChatGPT is refused again, the reason code names the check | Read the code with the Owner and fix in R16 |
| L-R15-2 | A community report (OpenAI forum, 2026) says ChatGPT once sent the stable redirect URI while its document listed the per-callback one. Balnexa refuses that (`redirect_uri_not_registered`), as CIMD requires | If seen, report to OpenAI; do not widen the check |
| L-R15-3 | RFC 9207 issuer identification (`iss` in the authorization response) is not advertised, so ChatGPT uses its per-callback client id and redirect URI | Optional; not needed for #7 |
