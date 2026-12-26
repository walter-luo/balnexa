// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Balnexa Worker (Gateway). Thin transport: every financial and authorization decision is made inside PostgreSQL by
// bnx.cmd_* / bnx.q_* / bnx.authn_* / bnx.wrk_* (SECURITY DEFINER) under the matching login role.
// Routes: POST /auth/google/callback, POST /auth/logout, POST /api/v1/commands/:name, POST /api/v1/queries/:name,
//         GET /api/v1/catalog, GET /api/v1/health, POST /api/v1/uploads, GET /api/v1/artifacts/:snapshot_id (CORE-8),
//         OAuth for AI hosts (AIH-1, oauth.js): GET /.well-known/oauth-authorization-server, GET /.well-known/oauth-protected-resource/{mcp,api},
//         POST /oauth/register, GET|POST /oauth/authorize (PWA consent), POST /oauth/token, POST /oauth/revoke,
//         POST /mcp (AIH-2, mcp.js: Streamable HTTP MCP server generated from the catalog),
//         POST /exec/v1/lease, POST /exec/v1/complete, POST /exec/v1/due (Executor lease model, S4 9010/9025; the Executor holds no DB credential),
//         POST /fed/v1/query (federation between instances, federation.js; the federated view asks the peers on
//         POST /api/v1/queries/federation_view).
// CORE-7 (UA V1.2 §8; OBJ-260, OBJ-263, OBJ-264, OBJ-269, OBJ-270, OBJ-271): binding checks B1/B2/B3/B8 gate every route except /api/v1/health
// (503, fail closed); B7 audience is passed to bnx.resolve_actor; commands and queries resolve through the bnx-tools/1.0
// catalog read from the Core (unknown -> 404; schema-qualified dispatch) and the body is validated against its
// input_schema before the database call (VALIDATION_FAILED, the database's own code).
import { verifyGoogleIdToken, verifyJobToken, verifyGithubJobToken, jwksResolver, GITHUB_JWKS_URL, AuthError } from './jwt.js';
import { dispatch, shouldReadNeon } from './dispatch.js';
import { scanResponse, scrub } from './sin_detector.js';
import { bindings } from './binding.js';
import { validate } from './schema.js';
import { checkInput } from './field_check.js';
import { presignR2Put } from './r2presign.js';
import { RELEASE } from './release.js';
import { schemaFor } from './exec_schemas.js';
import { json, body, letters, letterDigest, KEY_RE } from './http.js';
import * as oauth from './oauth.js';
import * as mcp from './mcp.js';
import * as fed from './federation.js';

// guard C3 (Addendum A1 Rev 1): every log line passes the SIN/ITN scrubber
const log = (...parts) => console.log(parts.map((x) => scrub(typeof x === 'string' ? x : JSON.stringify(x))).join(' '));

const NAME = /^[a-z][a-z_0-9]{2,40}$/;
const STATUS = { P0401: 401, P0403: 403, P0404: 404, P0409: 409, P0422: 422, '42501': 404, '42883': 404, '22P02': 422, '23503': 422, '23505': 409, '23514': 422 };

function dbError(e) {
  const code = e.code || '';
  // RV-AIH-10: a data exception (SQLSTATE class 22, e.g. a scalar where an array is expected) is the caller's input, not a fault
  if (code.startsWith('22')) return json(422, { error: 'VALIDATION_FAILED' });
  const status = STATUS[code] || (code.startsWith('P0') ? 422 : 500);
  // only the first token of our own exception messages is exposed (e.g. JOURNAL_UNBALANCED); never SQL text
  const err = status === 500 ? 'INTERNAL' : (code === '42501' || code === '42883' ? 'NOT_FOUND' : String(e.message || '').split(/[\s:]/)[0]);
  return json(status, { error: err });
}

function cookie(req, name) {
  const m = (req.headers.get('cookie') || '').match(new RegExp(`(?:^|;\\s*)${name}=([^;]+)`));
  return m ? decodeURIComponent(m[1]) : null;
}

// B7: a bearer credential carries the audience of the surface it is presented to (AIH-1, D-AIH-3): <instance>/mcp on the
// MCP server, <instance>/api on the Business API; bnx.resolve_actor refuses a token bound to another resource (a token issued
// without a resource, before AIH-1, is accepted on both: D-CORE7-7)
function credential(req, env, surface = 'api') {
  const auth = req.headers.get('authorization') || '';
  if (auth.startsWith('Bearer ')) return { kind: 'bearer', secret: auth.slice(7), ...(oauth.instanceUrl(env) ? { audience: oauth.resources(env)[surface] } : {}) };
  const s = cookie(req, 'bnx_session');
  return s ? { kind: 'session', secret: s } : null;
}

function sameOrigin(req, env) {
  // cookie-authenticated writes require the PWA origin (CSRF); bearer requests carry no ambient credential
  if ((req.headers.get('authorization') || '').startsWith('Bearer ')) return true;
  return req.headers.get('origin') === env.APP_ORIGIN;
}

const RESOLVERS = new WeakMap();
function jwks(env) {
  if (env.GOOGLE_JWKS) return env.GOOGLE_JWKS;                     // static set (tests) or a resolver function
  if (!RESOLVERS.has(env)) RESOLVERS.set(env, jwksResolver({ fetchFn: env.JWKS_FETCH }));
  return RESOLVERS.get(env);
}
const GH_RESOLVERS = new WeakMap();
function githubJwks(env) {                                          // WP11: GitHub Actions OIDC key set
  if (env.GITHUB_JWKS) return env.GITHUB_JWKS;
  if (!GH_RESOLVERS.has(env)) GH_RESOLVERS.set(env, jwksResolver({ url: GITHUB_JWKS_URL, fetchFn: env.JWKS_FETCH }));
  return GH_RESOLVERS.get(env);
}

// PWA documents (CORE-9; UA V1.2 §12; OR-U-01/06): the page may talk only to this origin and to Google Identity Services for
// sign-in (no other host, so no hidden LLM call is possible from the shell); camera, microphone and location are never asked.
// Referrer: strict-origin-when-cross-origin, as GIS requires (M0-A live finding F-M0A-02: no-referrer left the button unrendered).
const PWA_HEADERS = {
  'content-security-policy': "default-src 'self'; script-src 'self' https://accounts.google.com/gsi/client; "
    + "style-src 'self' https://accounts.google.com/gsi/style; frame-src https://accounts.google.com/gsi/; "
    + "connect-src 'self' https://accounts.google.com/gsi/; img-src 'self' data:; font-src 'self'; manifest-src 'self'; "
    + "worker-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
  'x-content-type-options': 'nosniff', 'referrer-policy': 'strict-origin-when-cross-origin', 'x-frame-options': 'DENY',
  'permissions-policy': 'camera=(), microphone=(), geolocation=(), payment=(), usb=()',
  'cross-origin-opener-policy': 'same-origin-allow-popups',
};
// CORE-9 upload widget: when evidence uploads are configured (O-7), the browser PUTs to the presigned R2 URL, so that one
// origin (the account's R2 endpoint) joins connect-src; nothing else changes.
function pwaHeaders(env) {
  if (!uploadsConfigured(env)) return PWA_HEADERS;
  const r2 = `https://${env.R2_ACCOUNT_ID}.r2.cloudflarestorage.com`;
  return { ...PWA_HEADERS, 'content-security-policy': PWA_HEADERS['content-security-policy'].replace("connect-src 'self'", `connect-src 'self' ${r2}`) };
}
const PWA_FILE = /^\/app\/(?:[a-z0-9_-]+\/)*[A-Za-z0-9_.-]*$/;

async function pwaAsset(req, env, p) {
  if (!env.ASSETS || !PWA_FILE.test(p) || p.includes('..')) return json(404, { error: 'NOT_FOUND' });
  const file = p.endsWith('/') ? `${p}index.html` : p;
  const r = await env.ASSETS.fetch(new Request(new URL(file, req.url), { method: req.method }));
  if (r.status !== 200) return json(404, { error: 'NOT_FOUND' });
  const h = new Headers(r.headers);
  for (const [k, v] of Object.entries(pwaHeaders(env))) h.set(k, v);
  // the shell, the service worker and the catalogs revalidate; versioned assets may be cached by the service worker
  h.set('cache-control', /\.(html|json|webmanifest)$|\/sw\.js$/.test(file) ? 'no-cache' : 'public, max-age=300');
  if (file.endsWith('/sw.js')) h.set('service-worker-allowed', '/app/');
  return new Response(req.method === 'HEAD' ? null : r.body, { status: 200, headers: h });
}

// Idempotency keys (D-CORE10-3; closes L-CORE9-9): the client's key reaches the database as a digest spelled in letters only,
// so a client whose keys contain digits (an AI host, a script) is never refused by the audit guard for a Luhn-valid 9-digit run
// (9011 guard C2), and no raw client key is stored. Deterministic: a retry with the same key replays; another body under the
// same key is still IDEMPOTENCY_KEY_REUSED. A key outside 8..80 printable characters is passed through so that the database
// reports its own error code.
async function gatewayKey(raw) {
  return `gk-${await letterDigest(raw)}`;                          // callers have checked KEY_RE (RV-AIH-05)
}

// guard C4 (Addendum A1 Rev 1, 9011b) for every AI-host result, on /mcp and on the Business API (RV-AIH-02): refused and
// audited with rule codes only, never the value. SIN-UUID-01, R03-09: a run inside a record id is not a candidate at the places
// of this tool's reply that are declared to hold one (record_refs.js); a note, a key or any other place is scanned as text
async function refuseSin(env, tool, r) {
  const hits = scanResponse(r, tool);
  if (!hits.length) return false;
  // the refusal record takes the tool as the MCP host sees it (fin_draft_get_for_confirmation): wrk_audit_sin_refusal (9011) only
  // accepts [a-z_]; with the catalog's dotted name it refused the record and the response became a bare 422 VALIDATION_FAILED
  // instead of SIN_CANDIDATE_REFUSED (CI run 47322310254, R21; ISS-20261204-039)
  await env.db.one('bnx_worker', 'select bnx.wrk_audit_sin_refusal($1::jsonb) r',
    [JSON.stringify({ tool: tool.replace(/\./g, '_'), rules: [...new Set(hits.map((x) => x.rule))].sort() })]);
  return true;
}

// BR-MEM-2 (9085): a refusal of access on REST or MCP is audited after the refused command rolled back: SQLSTATE P0403 (role,
// grant, channel, scope, consent, revoked access) and P0404 (NOT_AVAILABLE: what the caller may not see answers as what does not
// exist). The entry holds member, connection, channel, tool and error code, never the request. Best effort: a failure to record
// is logged and never changes the response the caller gets.
async function auditRefusal(env, cred, tool, e) {
  if (!e || (e.code !== 'P0403' && e.code !== 'P0404')) return;
  const code = String(e.message || '').split(/[\s:]/)[0];
  try {
    await env.db.one('bnx_worker', 'select bnx.wrk_audit_access_refusal($1::jsonb) r',
      [JSON.stringify({ cred, tool: tool.replace(/\./g, '_'), code })]);
  } catch (x) { log('refusal_audit_failed', code, String((x && x.code) || '')); }
}

// The header logo (BR-PWA-7, 9085): the active logo's bytes for any signed-in session (no ledger data), with the type the
// database decided from the bytes; nosniff and an empty CSP, so the image can never run as a document. The service worker
// keeps a copy for offline display and the PWA removes it at sign-out (BR-PWA-3). 404 NO_LOGO when none is active.
const LOGO_PATH = '/app/logo';
const LOGO_TYPES = new Set(['image/png', 'image/jpeg', 'image/webp']);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
async function logoImage(req, env) {
  const cred = credential(req, env);
  if (!cred || cred.kind !== 'session') return json(401, { error: 'UNAUTHENTICATED' });
  const id = new URL(req.url).searchParams.get('id');            // ?id=<logo_id>: one stored logo, the Owner's preview
  if (id !== null && !UUID_RE.test(id)) return json(422, { error: 'VALIDATION_FAILED', field: 'logo_id', rule: 'PICK_ID' });
  const r = await env.db.one('bnx_app', 'select bnx.q_logo_active($1::jsonb, $2::jsonb) r', [JSON.stringify(cred), JSON.stringify(id ? { logo_id: id } : {})]);
  if (!r || (!id && !r.active) || !LOGO_TYPES.has(r.media_type)) return json(404, { error: 'NO_LOGO' });
  const etag = `"${r.sha256}"`;
  if (req.headers.get('if-none-match') === etag) return new Response(null, { status: 304, headers: { etag, 'cache-control': 'private, no-cache' } });
  const bin = atob(r.content_base64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  const got = [...new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))].map((x) => x.toString(16).padStart(2, '0')).join('');
  if (got !== r.sha256) { log('logo_integrity', r.logo_id); return json(502, { error: 'LOGO_INTEGRITY' }); }
  return new Response(req.method === 'HEAD' ? null : bytes, { status: 200, headers: { 'content-type': r.media_type,
    'cache-control': 'private, no-cache', etag, 'x-content-type-options': 'nosniff',
    'content-security-policy': "default-src 'none'", 'cross-origin-resource-policy': 'same-origin' } });
}

const uploadsConfigured = (env) => !!(env.R2_ACCOUNT_ID && env.R2_BUCKET && env.R2_ACCESS_KEY_ID && env.R2_SECRET_ACCESS_KEY);

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    const p = url.pathname;
    try {
      // CORE-9: the PWA shell is static and reveals nothing, so it is served before the binding checks (its API calls are not)
      if ((req.method === 'GET' || req.method === 'HEAD') && (p === '/' || p === '/app')) {
        return new Response(null, { status: 302, headers: { location: '/app/', ...PWA_HEADERS } });
      }
      if (req.method === 'GET' && p === '/app/config.json') {
        return json(200, { google_client_id: env.GOOGLE_CLIENT_ID || null, release: RELEASE.version, uploads: uploadsConfigured(env) },
          { ...pwaHeaders(env), 'cache-control': 'no-store' });
      }
      if ((req.method === 'GET' || req.method === 'HEAD') && p.startsWith('/app/') && p !== LOGO_PATH) return pwaAsset(req, env, p);
      // health answers even when a binding check fails; it reveals no identity value (q_health, 9003)
      if (req.method === 'GET' && p === '/api/v1/health') {
        const b = await bindings(env);
        let h = null;
        try { h = await env.db.one('bnx_app', "select bnx.q_health(null::jsonb, '{}'::jsonb) r", []); } catch { h = { status: 'unreachable' }; }
        return json(b.ok ? 200 : 503, { ...h, release: RELEASE.version, bindings: { ok: b.ok, failed: b.failed } });
      }
      const b = await bindings(env);
      if (!b.ok) { log('binding_refused', b.error, b.failed, b.unreachable || ''); return json(503, { error: b.error }); }   // ISO-4: fail closed
      let m;
      if (req.method === 'POST' && p === '/auth/google/callback') {
        if (!sameOrigin(req, env)) return json(403, { error: 'ORIGIN' });
        const bd = await body(req);
        let claims;
        try {
          claims = await verifyGoogleIdToken(bd && bd.id_token, { jwks: jwks(env), audience: env.GOOGLE_CLIENT_ID });
        } catch (e) { if (e instanceof AuthError) return json(401, { error: 'UNAUTHENTICATED' }); throw e; }
        let r;
        try {
          r = await env.db.one('bnx_authn', 'select bnx.authn_begin_session($1::jsonb) r',
            [JSON.stringify({ iss: claims.iss, sub: claims.sub, email_verified: claims.email_verified, aud: claims.aud,
              // CR-FAM (BR-MEM-3): matched once with the address the Owner entered for a member; hd says Google is authoritative for a domain
              email: typeof claims.email === 'string' ? claims.email : undefined, hd: typeof claims.hd === 'string' ? claims.hd : undefined })]);
        } catch (e) {
          // M0-A installer probe (runbook step 6): while BNX_INSTALL_PROBE is set, a verified Google identity that is not a member
          // is logged with its subject so that the installer can bind the Owner; off in every other deployment
          // (shown only to the account that just proved it holds that Google identity, and only while the installer keeps the probe on)
          if (e.code === 'P0401' && env.BNX_INSTALL_PROBE === '1' && claims.email_verified) {
            log('install_probe_unknown_identity', String(claims.sub).replace(/[0-9]/g, (d) => 'abcdefghij'[d]));   // digits as letters: the log scrubber masks digit runs
            return json(401, { error: 'UNAUTHENTICATED', install_probe_subject: String(claims.sub) });
          }
          throw e;
        }
        return json(200, { member_id: r.member_id }, {
          'set-cookie': `bnx_session=${encodeURIComponent(r.session_token)}; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=7776000` });
      }
      if (req.method === 'POST' && p === '/auth/logout') {
        const cred = credential(req, env);
        if (!cred || !sameOrigin(req, env)) return json(401, { error: 'UNAUTHENTICATED' });
        await env.db.one('bnx_app', 'select bnx.cmd_revoke_session($1::jsonb, $2::jsonb) r', [JSON.stringify(cred), '{}']);
        return json(200, { status: 'revoked' }, { 'set-cookie': 'bnx_session=; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=0' });
      }
      if ((req.method === 'GET' || req.method === 'HEAD') && p === LOGO_PATH) return await logoImage(req, env);   // BR-PWA-7 (9085)
      m = p.match(/^\/api\/v1\/(commands|queries)\/([^/]+)$/);
      if (req.method === 'POST' && m) {
        const [, kind, name] = m;
        const entry = NAME.test(name) ? b.catalog.byRest.get(`/api/v1/${kind}/${name}`) : null;
        if (!entry) return json(404, { error: 'NOT_FOUND' });         // not in the catalog read from the Core
        // RV-AIH-01: an AI-host consent is made only through POST /oauth/authorize (resource, consentable scopes, checked
        // client, redirect and subset); the generic command route would skip those rules
        if (entry.core_function === 'bnx.cmd_approve_ai_connection') return json(403, { error: 'USE_OAUTH_AUTHORIZE' });
        const cred = credential(req, env);
        if (!cred && entry.risk_class !== 'RC-PUBLIC') return json(401, { error: 'UNAUTHENTICATED' });
        if (kind === 'commands' && !sameOrigin(req, env)) return json(403, { error: 'ORIGIN' });
        const bd = (await body(req)) ?? {};                             // R1: an absent or unparsable body is {}
        if (typeof bd !== 'object' || Array.isArray(bd)) return json(422, { error: 'VALIDATION_FAILED', field: '$' });
        if (kind === 'commands' && req.headers.get('idempotency-key') !== null) bd.idempotency_key = req.headers.get('idempotency-key');
        if (kind === 'commands' && bd.idempotency_key !== undefined) {
          if (typeof bd.idempotency_key !== 'string' || !KEY_RE.test(bd.idempotency_key)) return json(422, { error: 'VALIDATION_FAILED', field: 'idempotency_key' });
          bd.idempotency_key = await gatewayKey(bd.idempotency_key);
        }
        const bad = validate(entry.input_schema, bd);
        if (bad) return json(422, { error: 'VALIDATION_FAILED', field: bad.path });
        // WP12 (BR-PWA-6, BR-INT-3): the field rule table, whatever the client; the value is never echoed
        const rule = checkInput(entry.core_function, bd);
        if (rule) return json(422, { error: 'VALIDATION_FAILED', field: rule.field, rule: rule.rule });
        // the federated view asks the peer instances first (WP10, federation.js); without federation it is this instance only
        if (entry.core_function === 'bnx.q_federation_view' && cred && cred.kind === 'session') return json(200, await fed.view(env, cred, bd));
        let r;
        try {
          r = await env.db.one('bnx_app', `select ${entry.core_function}($1::jsonb, $2::jsonb) r`, [JSON.stringify(cred), JSON.stringify(bd)]);
        } catch (e) { if (cred) await auditRefusal(env, cred, entry.name, e); throw e; }
        if (r && r.queue_generation !== undefined) await env.KV.put('bnx:hint', String(r.queue_generation));  // after COMMIT
        if (cred && cred.kind === 'bearer' && await refuseSin(env, entry.name, r)) return json(422, { error: 'SIN_CANDIDATE_REFUSED' });
        return json(200, r);
      }
      if (req.method === 'POST' && p === '/fed/v1/query') return await fed.answer(req, env);   // a peer instance asks (signed; WP10)
      if (req.method === 'GET' && p === '/api/v1/catalog') {           // sys.catalog (RC-READ)
        const cred = credential(req, env);
        if (!cred) return json(401, { error: 'UNAUTHENTICATED' });
        await env.db.one('bnx_app', "select bnx.q_whoami($1::jsonb, '{}'::jsonb) r", [JSON.stringify(cred)]);   // credential is live
        const entries = cred.kind === 'bearer' ? b.catalog.entries.filter((e) => e.channels.includes('mcp')) : b.catalog.entries;
        return json(200, { format: b.catalog.format, catalog_sha256: b.catalog.sha256, release: RELEASE.version, entries });
      }
      m = p.match(/^\/api\/v1\/artifacts\/([0-9a-fA-F-]{36})$/);
      if (req.method === 'GET' && m) {                                // artifact proxy (UA V1.2 §5.8.2; L-9013-2; CORE-8)
        const cred = credential(req, env);
        if (!cred) return json(401, { error: 'UNAUTHENTICATED' });
        let a;
        try {
          a = await env.db.one('bnx_app', 'select bnx.q_snapshot_artifact($1::jsonb, $2::jsonb) r', [JSON.stringify(cred), JSON.stringify({ snapshot_id: m[1] })]);
        } catch (e) {
          // the current grant decides; a revoked snapshot discloses nothing but its status
          if (e.code === 'P0403' && String(e.message).startsWith('ACCESS_REVOKED')) return json(403, { error: 'ACCESS_REVOKED' }, { 'x-bnx-snapshot-status': 'ACCESS_REVOKED' });
          throw e;
        }
        if (!a || !a.artifact_ref) return json(404, { error: 'NOT_AVAILABLE' });
        if (!a.artifact_ref.startsWith('r2:') || !env.ARTIFACTS) return json(503, { error: 'ARTIFACT_STORE_NOT_CONFIGURED' });
        const obj = await env.ARTIFACTS.get(a.artifact_ref.slice(3));
        if (!obj) return json(502, { error: 'ARTIFACT_MISSING' });
        const bytes = new Uint8Array(await obj.arrayBuffer());
        const got = [...new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))].map((x) => x.toString(16).padStart(2, '0')).join('');
        if (got !== a.artifact_sha256) { log('artifact_integrity', m[1]); return json(502, { error: 'ARTIFACT_INTEGRITY' }); }
        return new Response(bytes, { status: 200, headers: { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'private, no-store',
          'x-bnx-snapshot-status': a.status, 'x-bnx-artifact-sha256': a.artifact_sha256, 'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'",
          'x-content-type-options': 'nosniff' } });
      }
      if (req.method === 'POST' && p === '/api/v1/uploads') {          // presigned direct-to-R2 PUT (UA §8.1; O-7)
        const cred = credential(req, env);
        if (!cred || cred.kind !== 'session') return json(401, { error: 'UNAUTHENTICATED' });
        if (!sameOrigin(req, env)) return json(403, { error: 'ORIGIN' });
        if (!uploadsConfigured(env)) return json(503, { error: 'UPLOADS_NOT_CONFIGURED' });
        const bd = (await body(req)) || {};
        const t = await env.db.one('bnx_app', 'select bnx.q_evidence_upload_target($1::jsonb, $2::jsonb) r',
          [JSON.stringify(cred), JSON.stringify({ evidence_file_id: bd.evidence_file_id })]);
        const s = await presignR2Put(env, t.r2_key);
        return json(200, { evidence_file_id: t.evidence_file_id, method: 'PUT', url: s.url, expires_in: 900,
                           headers: { 'content-type': t.mime }, size_bytes: t.size_bytes, sha256_declared: t.sha256_declared });
      }
      // OAuth 2.1 for AI hosts (AIH-1; oauth.js). Metadata documents follow the binding checks like every other route (ISO-4)
      if (req.method === 'GET' && p === '/.well-known/oauth-authorization-server') return json(200, oauth.asMetadata(env), { 'cache-control': 'max-age=300' });
      m = p.match(/^\/\.well-known\/oauth-protected-resource\/(mcp|api)$/);
      if (req.method === 'GET' && m) return json(200, oauth.prMetadata(env, m[1]), { 'cache-control': 'max-age=300' });
      if (req.method === 'POST' && p === '/oauth/register') return await oauth.register(req, env);
      if (req.method === 'GET' && p === '/oauth/authorize') return await oauth.authorizeGet(url, env, req);
      if (req.method === 'POST' && p === '/oauth/authorize') {      // describe / approve / deny from the signed-in PWA
        const cred = credential(req, env);
        if (!cred || cred.kind !== 'session') return json(401, { error: 'UNAUTHENTICATED' });
        if (!sameOrigin(req, env)) return json(403, { error: 'ORIGIN' });
        const bd = await body(req);
        if (!bd || typeof bd !== 'object' || Array.isArray(bd) || typeof bd.client_id !== 'string' || typeof bd.redirect_uri !== 'string') {
          return json(400, { error: 'invalid_request' });
        }
        try { return await oauth.authorizePost(bd, cred, env); } catch (e) { await auditRefusal(env, cred, 'oauth_authorize', e); throw e; }
      }
      if (req.method === 'POST' && p === '/oauth/revoke') return await oauth.revoke(req, env);
      if (req.method === 'POST' && p === '/oauth/token') {
        const f = new URLSearchParams(await req.text());
        const gt = f.get('grant_type');
        if (gt !== 'authorization_code' && gt !== 'refresh_token') return json(400, { error: 'unsupported_grant_type' });
        try {
          // S4 9009: replay / refresh-reuse detection revokes tokens and is RETURNED as {error} so the revocation commits
          const r = gt === 'authorization_code'
            ? await env.db.one('bnx_authn', 'select bnx.authn_oauth_token($1::jsonb) r', [JSON.stringify({
                code: f.get('code'), client_id: f.get('client_id'), redirect_uri: f.get('redirect_uri'), code_verifier: f.get('code_verifier'),
                ...(f.get('resource') ? { resource: f.get('resource') } : {}) })])
            : await env.db.one('bnx_authn', 'select bnx.authn_oauth_refresh($1::jsonb) r', [JSON.stringify({
                refresh_token: f.get('refresh_token'), client_id: f.get('client_id') })]);
          if (r && r.error) return json(400, { error: r.error });
          // RFC 6749 §5.1: the granted scope is returned, since the Owner may have granted fewer scopes than the client asked for
          const me = await env.db.one('bnx_app', "select bnx.q_whoami($1::jsonb, '{}'::jsonb) r", [JSON.stringify({ kind: 'bearer', secret: r.access_token })]);
          return json(200, { ...r, scope: [...(me.scopes || [])].sort().join(' ') });
        } catch (e) { if (e.code === 'P0401') return json(400, { error: e.message === 'INVALID_TARGET' ? 'invalid_target' : 'invalid_grant' }); throw e; }
      }
      if (req.method === 'POST' && (p === '/exec/v1/lease' || p === '/exec/v1/complete' || p === '/exec/v1/due')) {
        const raw = await req.text();
        if (raw.length > 300000) return json(413, { error: 'PAYLOAD_TOO_LARGE' });
        let bd = null; try { bd = JSON.parse(raw); } catch { bd = null; }
        if (!bd || typeof bd.job_kind !== 'string') return json(400, { error: 'VALIDATION_FAILED' });
        const pin = (env.EXEC_JOBS || {})[bd.job_kind];                    // configured job identity per job kind
        const auth = req.headers.get('authorization') || '';
        let claims;
        try {
          const tok = auth.startsWith('Bearer ') ? auth.slice(7) : null;
          claims = pin && pin.issuer === 'github'                         // WP11: the scheduled backup workflow (GitHub OIDC)
            ? await verifyGithubJobToken(tok, { jwks: githubJwks(env), audience: env.EXEC_AUDIENCE, pin })
            : await verifyJobToken(tok, { jwks: jwks(env), audience: env.EXEC_AUDIENCE, pin });
        } catch (e) { if (e instanceof AuthError) return json(401, { error: 'UNAUTHENTICATED' }); throw e; }
        if (p === '/exec/v1/due') {                                       // DOC-2 (9025): what this job kind can lease now
          const r = await env.db.one('bnx_worker', 'select bnx.wrk_exec_due($1::jsonb) r', [JSON.stringify({
            job_kind: bd.job_kind, limit: Number.isInteger(bd.limit) ? bd.limit : 50 })]);
          return json(200, r);
        }
        if (p === '/exec/v1/lease') {
          const r = await env.db.one('bnx_worker', 'select bnx.wrk_issue_exec_lease($1::jsonb) r', [JSON.stringify({
            job_kind: bd.job_kind, item_id: bd.item_id ?? null, sub: claims.sub, email: claims.email, azp: claims.azp })]);
          return json(200, r);
        }
        // completion: the Gateway writes the staging row as bnx_worker (lease_completions = gateway); never a posting call.
        // CORE-8: the payload shape is checked against the schema of its (job kind, staging kind) first (UA §9.2)
        const sch = schemaFor(bd.job_kind, String(bd.stg_kind || ''));
        if (sch) {
          const bad = validate(sch, bd.payload);
          if (bad) return json(422, { error: 'VALIDATION_FAILED', field: bad.path });
        }
        const r = await env.db.one('bnx_worker', 'select bnx.wrk_stage_completion($1::text, $2::text, $3::jsonb) r',
          [String(bd.nonce || ''), String(bd.stg_kind || ''), JSON.stringify(bd.payload ?? null)]);
        if (r && r.queue_generation !== undefined) await env.KV.put('bnx:hint', String(r.queue_generation));
        return json(200, { staging_id: r.staging_id, state: r.state });
      }
      if (p === '/mcp') {                                              // AIH-2: catalog MCP server (mcp.js)
        return await mcp.handle(req, env, { catalog: b.catalog, cred: credential(req, env, 'mcp'), release: RELEASE.version, gatewayKey,
          newTrace: () => `tr-${letters(24)}`, refuseSin: (tool, r) => refuseSin(env, tool, r),
          auditRefusal: (tool, e, c) => auditRefusal(env, c, tool, e) });
      }
      return json(404, { error: 'NOT_FOUND' });
    } catch (e) {
      if (e && e.code) return dbError(e);
      log('worker_error', String((e && e.message) || e));
      return json(500, { error: 'INTERNAL' });
    }
  },
  async scheduled(event, env, ctx) {
    const now = event.scheduledTime || Date.now();
    // AUD-046: a tick reads Neon iff hint > drained, or on a backstop tick. The binding check is itself a database query, so
    // an idle tick decides from KV alone and never wakes the database (a Neon compute then suspends; free-tier compute).
    const decision = await shouldReadNeon(env.KV, now);
    if (!decision.run) return { ...decision, neon: false, processed: 0 };
    // ISO-4: a Worker whose bindings fail never dispatches against the database it is connected to
    const b = await bindings(env, now);
    if (!b.ok) { log('dispatch_refused', b.error, b.failed, b.unreachable || ''); return { neon: false, processed: 0, binding: b.error }; }
    const work = dispatch(env, now);
    if (ctx && ctx.waitUntil) ctx.waitUntil(work);
    return work;
  },
};
