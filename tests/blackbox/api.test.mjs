// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Black-box suite: HTTP requests against the real Worker module (node adapter) and a real PostgreSQL database migrated
// by bnx_migrator. No test helper touches the database; identities are synthetic RSA-signed Google-style ID tokens.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, execFile } from 'node:child_process';
import { promisify } from 'node:util';
import crypto from 'node:crypto';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeDb, makeKv, makeR2, serve, worker } from '../../apps/worker/node/adapter.mjs';
import { validate } from '../../apps/worker/src/schema.js';
import { resetBindings } from '../../apps/worker/src/binding.js';
import fs from 'node:fs';
import os from 'node:os';
import zlib from 'node:zlib';

const here = path.dirname(fileURLToPath(import.meta.url));
const SERVER = process.env.BNX_SERVER || 'pg16';
const PY = process.env.BNX_PY || '/opt/bnx-tools/venv/bin/python';
const ORIGIN = 'https://app.balnexa.test';
let env, srv, base, kp, kp2;

const b64u = (b) => Buffer.from(b).toString('base64url');
function idToken(claims, key = kp, kid = 'k1') {
  const h = b64u(JSON.stringify({ alg: 'RS256', kid, typ: 'JWT' }));
  const now = Math.floor(Date.now() / 1000);
  const p = b64u(JSON.stringify({ iss: 'https://accounts.google.com', aud: 'test-client', iat: now, exp: now + 600, email_verified: true, ...claims }));
  const s = crypto.sign('RSA-SHA256', Buffer.from(`${h}.${p}`), key.privateKey);
  return `${h}.${p}.${b64u(s)}`;
}
async function call(p, { method = 'POST', body, headers = {}, cookie, bearer, form } = {}) {
  const hd = { ...headers };
  if (body !== undefined) hd['content-type'] = 'application/json';
  if (form) hd['content-type'] = 'application/x-www-form-urlencoded';
  if (cookie) hd.cookie = `bnx_session=${cookie}`;
  if (bearer) hd.authorization = `Bearer ${bearer}`;
  const r = await fetch(base + p, { method, headers: hd, body: form ? new URLSearchParams(form).toString() : (body !== undefined ? JSON.stringify(body) : undefined) });
  const text = await r.text();
  let j = null; try { j = JSON.parse(text); } catch {}
  return { status: r.status, json: j, headers: r.headers, text };
}
const cmd = (name, body, cookie, extra = {}) => call(`/api/v1/commands/${name}`, { body, cookie, headers: { origin: ORIGIN, ...extra } });

let INST = null, INFO = null;
const R2DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'bnx-bb-r2-'));
const EXEC_AUD = 'https://exec.balnexa.test';
const JOB = { sub: '108000000000000000001', email: 'bnx-executor@synthetic-project.iam.gserviceaccount.com', azp: '108000000000000000001' };
const CONTRACT = ['File ID', 'Original Name', 'Current Name', 'Document Date', 'Processed Date', 'Domain', 'Type', 'Tags', 'Source',
  'Sensitivity', 'Status', 'Summary', 'Record Path', 'Related Open Item', 'Notes'];
before(async () => {
  const info = JSON.parse(execFileSync(PY, [path.join(here, 'prepare_db.py'), SERVER]).toString());
  INST = info.institution_id ? { institution_id: info.institution_id } : { institution: 'Synthetic Bank' };   // S4 re-baseline (9006)
  kp = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
  kp2 = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
  const jwk = kp.publicKey.export({ format: 'jwk' });
  env = { db: makeDb({ host: info.host, port: info.port, database: info.db }), KV: makeKv(), APP_ORIGIN: ORIGIN,
          GOOGLE_CLIENT_ID: 'test-client', GOOGLE_JWKS: { keys: [{ ...jwk, kid: 'k1', alg: 'RS256' }] },
          EXEC_AUDIENCE: EXEC_AUD, EXEC_JOBS: { INDEX_CONSUME: JOB, REPORT_RENDER: JOB, DOC_PROCESS: JOB, DOC_DISCOVER: JOB }, ARTIFACTS: makeR2(R2DIR), ...(info.binding || {}) };
  INFO = info;
  srv = await serve(env);
  base = `http://127.0.0.1:${srv.address().port}`;
});
after(async () => { srv && srv.close(); env && await env.db.end(); fs.rmSync(R2DIR, { recursive: true, force: true }); });

const S = {};
test('BB-AUTH-01 Google sign-in: forged, expired, wrong-audience and unknown-subject tokens are rejected', async () => {
  const cases = [
    idToken({ sub: 'g-owner' }, kp2),                                    // wrong signing key
    idToken({ sub: 'g-owner', exp: Math.floor(Date.now() / 1000) - 3600 }),
    idToken({ sub: 'g-owner', aud: 'other-client' }),
    idToken({ sub: 'g-owner', email_verified: false }),
    idToken({ sub: 'g-owner', iss: 'https://evil.example' }),
    idToken({ sub: 'g-nobody' }),
    'eyJhbGciOiJub25lIn0.eyJzdWIiOiJnLW93bmVyIn0.',                      // alg none
  ];
  for (const t of cases) {
    const r = await call('/auth/google/callback', { body: { id_token: t }, headers: { origin: ORIGIN } });
    assert.equal(r.status, 401, `token accepted: ${t.slice(0, 30)}`);
  }
  const noOrigin = await call('/auth/google/callback', { body: { id_token: idToken({ sub: 'g-owner' }) } });
  assert.equal(noOrigin.status, 403);
  const ok = await call('/auth/google/callback', { body: { id_token: idToken({ sub: 'g-owner' }) }, headers: { origin: ORIGIN } });
  assert.equal(ok.status, 200);
  const sc = ok.headers.get('set-cookie');
  assert.match(sc, /HttpOnly; Secure; SameSite=Strict/);
  S.owner = decodeURIComponent(sc.match(/bnx_session=([^;]+)/)[1]);
});

test('BB-API-01 account, category, opening and posting through /api/v1 with idempotency', async () => {
  let r = await cmd('create_account', { kind: 'bank_deposit', ...INST, label: 'Chequing', currencies: ['CAD'] }, S.owner, { 'idempotency-key': 'bb-acc-0001' });
  assert.equal(r.status, 200, r.text);
  S.ac = r.json.account_currencies[0];
  r = await cmd('create_category', { kind: 'expense', currency: 'CAD', name_en: 'Groceries' }, S.owner, { 'idempotency-key': 'bb-cat-0001' });
  S.groc = r.json.ledger_account_id;
  r = await cmd('set_opening', { account_currency_id: S.ac.account_currency_id, anchor_date: '2026-01-01', amount: '500.00' }, S.owner, { 'idempotency-key': 'bb-open-0001' });
  assert.equal(r.status, 200, r.text);
  const post = (amt) => ({ economic_type: 'consumption_expense', transaction_date: '2026-02-01', description: 'bb',
    lines: [{ ledger_account_id: S.ac.ledger_account_id, currency: 'CAD', amount: `-${amt}` }, { ledger_account_id: S.groc, currency: 'CAD', amount: amt }] });
  const a = await cmd('post_transaction', post('20.00'), S.owner, { 'idempotency-key': 'bb-post-0001' });
  const b = await cmd('post_transaction', post('20.00'), S.owner, { 'idempotency-key': 'bb-post-0001' });
  const c = await cmd('post_transaction', post('21.00'), S.owner, { 'idempotency-key': 'bb-post-0001' });
  assert.equal(a.status, 200); assert.equal(b.json.journal_id, a.json.journal_id); assert.equal(b.json.replayed, true);
  assert.deepEqual([c.status, c.json.error], [409, 'IDEMPOTENCY_CONFLICT']);
  const bad = await cmd('post_transaction', { ...post('5.00'), lines: [post('5.00').lines[0], { ...post('5.00').lines[1], amount: '4.00' }] }, S.owner, { 'idempotency-key': 'bb-post-0002' });
  assert.deepEqual([bad.status, bad.json.error], [422, 'JOURNAL_UNBALANCED']);
  const q = await call('/api/v1/queries/balances', { body: { as_of: '2026-12-31' }, cookie: S.owner });
  assert.equal(q.json.balances[0].amount, '480.0000');
});

test('BB-API-02 CSRF, unknown routes, injection-shaped names and anonymous calls', async () => {
  const noOrigin = await call('/api/v1/commands/create_category', { body: { kind: 'expense', currency: 'CAD', name_en: 'x' }, cookie: S.owner });
  assert.equal(noOrigin.status, 403);
  const evil = await call('/api/v1/commands/create_category', { body: {}, cookie: S.owner, headers: { origin: 'https://evil.example' } });
  assert.equal(evil.status, 403);
  for (const n of ['wrk_activate_plan', 'install_household', 'nonexistent_cmd']) {
    const r = await cmd(n, { idempotency_key: 'bb-x-00000001' }, S.owner);
    assert.equal(r.status, 404, `${n} -> ${r.status}`);
  }
  const inj = await call("/api/v1/commands/post_transaction('{}','{}');drop%20table%20x;--", { body: {}, cookie: S.owner, headers: { origin: ORIGIN } });
  assert.equal(inj.status, 404);
  const anon = await call('/api/v1/queries/balances', { body: {} });
  assert.equal(anon.status, 401);
  const forged = await call('/api/v1/queries/balances', { body: {}, cookie: 'A'.repeat(44) });
  assert.equal(forged.status, 401);
});

const R_MCP = `${ORIGIN}/mcp`, R_API = `${ORIGIN}/api`;
const pkce = () => { const v = crypto.randomBytes(40).toString('base64url'); return { v, c: crypto.createHash('sha256').update(v).digest('base64url') }; };
// consent through the PWA route (session + same origin) and code redemption, as an AI host would do it after the consent screen
async function consent({ client = 'chatgpt-test', redirect = 'https://host.example/cb', scopes = ['finance.read'], resource = R_MCP,
                         acs = [S.ac.account_currency_id], cookie = S.owner, extra = {} } = {}) {
  const k = pkce();
  const az = await call('/oauth/authorize', { body: { client_id: client, redirect_uri: redirect, code_challenge: k.c, code_challenge_method: 'S256',
    scopes, account_currency_ids: acs, resource, state: 'st-abc', ...extra }, cookie, headers: { origin: ORIGIN } });
  assert.equal(az.status, 200, az.text);
  const u = new URL(az.json.redirect);
  assert.equal(u.searchParams.get('state'), 'st-abc');
  const tok = await call('/oauth/token', { form: { grant_type: 'authorization_code', code: u.searchParams.get('code'), client_id: client,
    redirect_uri: redirect, code_verifier: k.v, resource } });
  assert.equal(tok.status, 200, tok.text);
  return { ...tok.json, connection_id: az.json.connection_id };
}
const rpcAt = (bearer, method, params, extra = {}) => call('/mcp', { body: { jsonrpc: '2.0', id: 1, method, ...(params ? { params } : {}) }, bearer, ...extra });

test('BB-OAUTH-01 PKCE S256 authorization code flow and MCP read-only scope', async () => {
  const k = pkce();
  const plain = await call('/oauth/authorize', { body: { client_id: 'chatgpt-test', redirect_uri: 'https://host.example/cb', code_challenge: k.c,
    code_challenge_method: 'plain', scopes: ['finance.read'], account_currency_ids: [S.ac.account_currency_id], resource: R_MCP }, cookie: S.owner, headers: { origin: ORIGIN } });
  assert.equal(plain.status, 400);
  // S4 re-baseline (9009): catalog scopes; a replayed code revokes the connection's tokens, so a fresh consent follows.
  // AIH-1 re-baseline: every new consent names the resource (surface) it is for
  const authorize = () => call('/oauth/authorize', { body: { client_id: 'chatgpt-test', redirect_uri: 'https://host.example/cb', code_challenge: k.c,
    code_challenge_method: 'S256', scopes: ['finance.read', 'finance.draft', 'reports.read'], account_currency_ids: [S.ac.account_currency_id], state: 'xyz',
    resource: R_MCP }, cookie: S.owner, headers: { origin: ORIGIN } });
  let az = await authorize();
  assert.equal(az.status, 200, az.text);
  let code = new URL(az.json.redirect).searchParams.get('code');
  const tokenReq = (v) => call('/oauth/token', { form: { grant_type: 'authorization_code', code, client_id: 'chatgpt-test', redirect_uri: 'https://host.example/cb', code_verifier: v } });
  const wrong = await tokenReq(crypto.randomBytes(40).toString('base64url'));
  assert.deepEqual([wrong.status, wrong.json.error], [400, 'invalid_grant']);
  const tok0 = await tokenReq(k.v);
  assert.equal(tok0.status, 200, tok0.text);
  const replay = await tokenReq(k.v);
  assert.deepEqual([replay.status, replay.json.error], [400, 'invalid_grant']);
  // AIH-2 re-baseline: a revoked token is refused by the MCP transport itself (401 + RFC 9728 challenge), not as a tool error
  const revoked = await rpcAt(tok0.json.access_token, 'tools/call', { name: 'fin_balances_as_of', arguments: {} });
  assert.equal(revoked.status, 401, 'token issued before the replay must be revoked');
  assert.match(revoked.headers.get('www-authenticate'), /error="invalid_token"/);
  az = await authorize();
  code = new URL(az.json.redirect).searchParams.get('code');
  const tok = await tokenReq(k.v);
  assert.equal(tok.status, 200, tok.text);
  S.bearer = tok.json.access_token;
  const rpc = (method, params) => rpcAt(S.bearer, method, params);
  const list = await rpc('tools/list');
  const names = list.json.result.tools.map((t) => t.name);
  // AIH-2: the R1 static tools survive as catalog tools (OBJ-268); the list covers the consented scopes only
  for (const n of ['fin_balances_as_of', 'fin_reports_create_snapshot', 'fin_reports_replay_snapshot', 'fin_draft_create_transaction', 'sys_whoami']) {
    assert.ok(names.includes(n), n);
  }
  assert.ok(!names.some((n) => n.startsWith('handoff_') || n.startsWith('doc_')), `${names}`);
  // 2.8 curated schemas (9026): hosts see the required fields, the enum of economic types and plain descriptions;
  // a call missing a required field is refused by the Gateway with the database's own code and the field named
  const ct = list.json.result.tools.find((t) => t.name === 'fin_draft_create_transaction');
  if (ct.inputSchema.required) {
    assert.deepEqual(ct.inputSchema.required.filter((r) => r !== 'idempotency_key').sort(), ['account_currency_id', 'economic_type', 'transaction_date']);
    assert.ok(ct.inputSchema.properties.economic_type.enum.includes('consumption_expense') && /Owner/.test(ct.description), ct.description);
    const miss = await rpc('tools/call', { name: 'fin_draft_create_transaction', arguments: { idempotency_key: 'bb-curated-0001', transaction_date: '2026-03-01' } });
    assert.match(JSON.stringify(miss.json), /VALIDATION_FAILED/);
  }
  const bal = await rpc('tools/call', { name: 'fin_balances_as_of', arguments: { as_of: '2026-12-31' } });
  assert.equal(bal.json.result.structuredContent.balances.length, 1);
  // 2.8 part 3 (9032): curated output schemas are advertised and the real results conform to them over HTTP
  const bt = list.json.result.tools.find((t) => t.name === 'fin_balances_as_of');
  const wt = list.json.result.tools.find((t) => t.name === 'sys_whoami');
  if (bt.outputSchema && bt.outputSchema.required) {
    assert.deepEqual(bt.outputSchema.required, ['ledger_version', 'as_of', 'balances']);
    assert.ok(ct.outputSchema.required.includes('plan_hash') && wt.outputSchema.required.includes('scopes'));
    assert.equal(validate(bt.outputSchema, bal.json.result.structuredContent), null);
    const who = await rpc('tools/call', { name: 'sys_whoami', arguments: {} });
    assert.equal(validate(wt.outputSchema, who.json.result.structuredContent), null);
    assert.equal(who.json.result.structuredContent.channel, 'mcp');
    const dr = await rpc('tools/call', { name: 'fin_draft_create_transaction', arguments: { idempotency_key: 'bb-output-00001', account_currency_id: S.ac.account_currency_id,
      transaction_date: '2026-03-01', economic_type: 'consumption_expense', amount: '-2.00', description: 'bb output schema',
      lines: [{ ledger_account_id: S.ac.ledger_account_id, currency: 'CAD', amount: '-2.00' }, { ledger_account_id: S.groc, currency: 'CAD', amount: '2.00' }] } });
    assert.equal(dr.json.result.isError, undefined, JSON.stringify(dr.json));
    assert.equal(validate(ct.outputSchema, dr.json.result.structuredContent), null);
    assert.equal(dr.json.result.structuredContent.kind, 'ai_draft');
    const wdt = list.json.result.tools.find((t) => t.name === 'fin_draft_withdraw');
    const wd = await rpc('tools/call', { name: 'fin_draft_withdraw', arguments: { idempotency_key: 'bb-output-00002', plan_id: dr.json.result.structuredContent.plan_id } });
    assert.deepEqual(wd.json.result.structuredContent, { status: 'withdrawn' });
    assert.equal(validate(wdt.outputSchema, wd.json.result.structuredContent), null);
  }
  const w = await rpc('tools/call', { name: 'pwa_post_transaction', arguments: {} });
  assert.equal(w.json.error.code, -32602);
  // the database, not the Worker, refuses AI-channel writes even when the AI host calls REST directly (with an /api token)
  S.bearerApi = (await consent({ scopes: ['finance.read', 'finance.draft', 'reports.read'], resource: R_API })).access_token;
  const rest = await call('/api/v1/commands/post_transaction', { body: { idempotency_key: 'bb-ai-00000001', economic_type: 'fee', transaction_date: '2026-02-02',
    description: 'ai', lines: [] }, bearer: S.bearerApi });
  assert.deepEqual([rest.status, rest.json.error], [403, 'FORBIDDEN_CHANNEL']);
  const noBearer = await call('/mcp', { body: { jsonrpc: '2.0', id: 1, method: 'tools/list' }, cookie: S.owner });
  assert.equal(noBearer.status, 401);
  assert.equal(noBearer.headers.get('www-authenticate'), `Bearer resource_metadata="${ORIGIN}/.well-known/oauth-protected-resource/mcp", scope="finance.read finance.draft reports.read tax.read handoff.read review.write offline_access"`);
});

test('BB-PLAN-01 import plan approved via REST is activated by the scheduled dispatcher (KV hint path) ', async () => {
  const p = await cmd('create_import_plan', { account_currency_id: S.ac.account_currency_id, date_from: '2026-03-01', date_to: '2026-03-31',
    items: [{ transaction_date: '2026-03-05', amount: '-30.00', counter_ledger_account_id: S.groc, description: 'imp' }] }, S.owner, { 'idempotency-key': 'bb-plan-0001' });
  assert.equal(p.status, 200, p.text);
  const ap = await cmd('approve_plan', { plan_id: p.json.plan_id, plan_hash: p.json.plan_hash, scope_digest: p.json.scope_digest }, S.owner, { 'idempotency-key': 'bb-appr-0001' });
  assert.equal(ap.status, 200, ap.text);
  assert.equal(await env.KV.get('bnx:hint'), String(ap.json.queue_generation));
  const quiet = new Date('2026-10-30T13:20:00Z').getTime();             // not a backstop tick
  const r = await worker.scheduled({ scheduledTime: quiet }, env, null);
  assert.equal(r.neon, true); assert.equal(r.processed, 1);
  const r2 = await worker.scheduled({ scheduledTime: quiet + 300000 }, env, null);
  assert.equal(r2.neon, false, 'idle tick must not wake Neon');
  const q = await call('/api/v1/queries/balances', { body: { as_of: '2026-12-31' }, cookie: S.owner });
  assert.equal(q.json.balances[0].amount, '450.0000');
});

test('BB-PLAN-02 lost KV hint: work is still found by the unconditional backstop rescan', async () => {
  const p = await cmd('create_import_plan', { account_currency_id: S.ac.account_currency_id, date_from: '2026-05-01', date_to: '2026-05-31',
    items: [{ transaction_date: '2026-05-05', amount: '-10.00', counter_ledger_account_id: S.groc, description: 'imp2' }] }, S.owner, { 'idempotency-key': 'bb-plan-0002' });
  const ap = await cmd('approve_plan', { plan_id: p.json.plan_id, plan_hash: p.json.plan_hash, scope_digest: p.json.scope_digest }, S.owner, { 'idempotency-key': 'bb-appr-0002' });
  assert.equal(ap.status, 200);
  await env.KV.put('bnx:hint', await env.KV.get('bnx:drained'));          // simulate a lost / overwritten hint
  const quiet = new Date('2026-10-30T13:40:00Z').getTime();
  assert.equal((await worker.scheduled({ scheduledTime: quiet }, env, null)).neon, false);
  const backstop = new Date('2026-10-30T15:00:00Z').getTime();
  const r = await worker.scheduled({ scheduledTime: backstop }, env, null);
  assert.equal(r.neon, true); assert.equal(r.processed, 1); assert.equal(r.backstop, true);
  const q = await call('/api/v1/queries/balances', { body: { as_of: '2026-12-31' }, cookie: S.owner });
  assert.equal(q.json.balances[0].amount, '440.0000');
});

test('BB-PLAN-03 an idle tick on a fresh isolate makes no database call; a tick with work checks the bindings first', async () => {
  // Free-tier compute (Neon suspends an idle compute): the dispatcher contract is "a tick reads Neon iff hint > drained, or a
  // backstop tick". The binding check is a database query, so it must not run on an idle tick either (it did before).
  await env.KV.put('bnx:hint', String(await env.KV.get('bnx:drained')));     // nothing to do
  const real = env.db.one; let calls = 0;
  env.db.one = async (...a) => { calls++; return real.apply(env.db, a); };
  try {
    resetBindings(env);                                                      // a fresh isolate: no cached binding facts
    const idle = await worker.scheduled({ scheduledTime: new Date('2026-10-30T13:50:00Z').getTime() }, env, null);
    assert.equal(idle.neon, false);
    assert.equal(calls, 0, 'an idle tick must not query the database');
    resetBindings(env);
    const back = await worker.scheduled({ scheduledTime: new Date('2026-10-30T18:00:00Z').getTime() }, env, null);
    assert.equal(back.neon, true); assert.equal(back.backstop, true);
    assert.ok(calls >= 2, 'a backstop tick checks the bindings, then claims work');
  } finally { env.db.one = real; }
});

test('BB-EXEC-01 Executor lease: pinned job identity, one-time nonce, staging only, Worker promotion (AT-EXEC-01)', async () => {
  const reg = await cmd('register_index_source', { source_id: 'idx-bb-01', adapter: 'GSHEET', location_secret_ref: 'sm://synthetic/bb-index', enabled: true },
    S.owner, { 'idempotency-key': 'bb-idx-0001' });
  if (reg.status === 404) return;                                         // chain without 9010
  assert.equal(reg.status, 200, reg.text);
  const jt = (claims, key = kp) => idToken({ aud: EXEC_AUD, sub: JOB.sub, email: JOB.email, azp: JOB.azp, ...claims }, key);
  const lease = (token, kind = 'INDEX_CONSUME') => call('/exec/v1/lease', { body: { job_kind: kind }, bearer: token });
  const refused = [
    await lease(jt({ sub: '108000000000000000999', email: 'other-job@synthetic-project.iam.gserviceaccount.com' })),  // another service account
    await lease(jt({ azp: '108000000000000000777' })),                                                             // other client id
    await lease(jt({ aud: 'test-client' })),                                                                       // PWA audience
    await lease(jt({}), 'BACKUP'),                                                                                 // job kind not configured
    await lease(jt({}, kp2)),
    await call('/exec/v1/lease', { body: { job_kind: 'INDEX_CONSUME' } }),
  ];
  assert.deepEqual(refused.map(r => r.status), [401, 401, 401, 401, 401, 401]);
  const l = await lease(jt({}));
  assert.equal(l.status, 200, l.text);
  assert.ok(l.json.nonce && l.json.lease_id);
  const rec = Object.fromEntries(CONTRACT.map(k => [k, '']));
  Object.assign(rec, { 'File ID': 'f-bb-cra', 'Original Name': 'NOA 2025', 'Domain': 'Banking_Tax', 'Type': 'CRA Notice', 'Tags': 'CRA',
    'Source': 'notify@cra-arc.gc.ca', 'Document Date': '2026-03-31', 'Processed Date': '2026-04-01' });
  const payload = { source_id: 'idx-bb-01', header: CONTRACT, records: [rec] };
  const complete = (nonce, stg_kind = 'index_consumed', body = payload) =>
    call('/exec/v1/complete', { body: { job_kind: 'INDEX_CONSUME', nonce, stg_kind, payload: body }, bearer: jt({}) });
  const c1 = await complete(l.json.nonce);
  assert.deepEqual([c1.status, c1.json.state], [200, 'STAGED'], c1.text);
  const c2 = await complete(l.json.nonce);
  assert.deepEqual([c2.status, c2.json.error], [409, 'LEASE_USED']);
  const l2 = await lease(jt({}));
  const c3 = await complete(l2.json.nonce, 'doc_rows', { rows: [] });
  assert.deepEqual([c3.status, c3.json.error], [403, 'LEASE_KIND_MISMATCH']);
  const big = await call('/exec/v1/complete', { body: { job_kind: 'INDEX_CONSUME', nonce: l2.json.nonce, stg_kind: 'index_consumed',
    payload: { source_id: 'x'.repeat(320000) } }, bearer: jt({}) });
  assert.equal(big.status, 413);
  const quiet = new Date('2026-10-30T16:20:00Z').getTime();
  const r = await worker.scheduled({ scheduledTime: quiet }, env, null);
  assert.equal(r.neon, true); assert.equal(r.processed, 1);
  const n = await call('/api/v1/queries/notifications', { body: {}, cookie: S.owner });
  assert.equal(n.status, 200, n.text);
  assert.deepEqual(n.json.notifications.map(x => x.kind), ['CRA_CORRESPONDENCE']);
});

// ------------------------------------------------------------------------------------------------ CORE-7 Gateway
async function at(e, fn) {                                   // a second Gateway isolate with its own env (own binding cache)
  const s = await serve(e);
  try { return await fn(`http://127.0.0.1:${s.address().port}`); } finally { s.close(); }
}
async function callAt(b, p, opts) { const o = base; base = b; try { return await call(p, opts); } finally { base = o; } }

test('BB-CAT-01 catalog from the Core: session sees every entry, bearer only MCP entries; REST and MCP give identical results (AT-AIH-01)', async () => {
  const s = await call('/api/v1/catalog', { method: 'GET', cookie: S.owner });
  assert.equal(s.status, 200, s.text);
  assert.equal(s.json.format, 'bnx-tools/1.0');
  assert.match(s.json.catalog_sha256, /^[0-9a-f]{64}$/);
  assert.ok(s.json.entries.length > 100 && s.json.entries.every((e) => e.rest && e.core_function && e.input_schema), 'every entry routable');
  const b = await call('/api/v1/catalog', { method: 'GET', bearer: S.bearerApi });
  assert.equal(b.status, 200, b.text);
  assert.ok(b.json.entries.length > 0 && b.json.entries.every((e) => e.channels.includes('mcp') && ['RC-READ', 'RC-DRAFT'].includes(e.risk_class)));
  assert.ok(b.json.entries.length < s.json.entries.length);
  assert.equal((await call('/api/v1/catalog', { method: 'GET' })).status, 401);
  // equivalence contract: the same actor, input and version give the same structured result on REST and MCP
  const rest = await call('/api/v1/queries/balances', { body: { as_of: '2026-12-31' }, bearer: S.bearerApi });
  const mcp = await call('/mcp', { body: { jsonrpc: '2.0', id: 9, method: 'tools/call', params: { name: 'fin_balances_as_of', arguments: { as_of: '2026-12-31' } } }, bearer: S.bearer });
  assert.equal(rest.status, 200, rest.text);
  assert.deepEqual(mcp.json.result.structuredContent, rest.json);
});

test('BB-SCHEMA-01 body validated against the catalog input schema; error codes are the database codes (AT-AIH-05)', async () => {
  const q = await call('/api/v1/queries/f1_balances', { body: { as_of: '2026-02-30' }, cookie: S.owner });
  assert.deepEqual([q.status, q.json.error, q.json.field], [422, 'VALIDATION_FAILED', '$.as_of']);
  const c = await cmd('post_transaction', { economic_type: 'fee', transaction_date: '2026-02-02', description: 'x', lines: [], settled_rate: 'abc' }, S.owner, { 'idempotency-key': 'bb-sch-0001' });
  assert.deepEqual([c.status, c.json.error, c.json.field], [422, 'VALIDATION_FAILED', '$.settled_rate']);
  const arr = await call('/api/v1/queries/f1_balances', { body: [1, 2], cookie: S.owner });
  assert.deepEqual([arr.status, arr.json.error], [422, 'VALIDATION_FAILED']);
  // a value the schema does not type is judged by the field rule table (WP12, BR-PWA-6), with the same code, the field and
  // the rule class; the value is never echoed
  const db = await cmd('register_evidence', { size: '-1', sha256_declared: '00', name: 'x.pdf' }, S.owner, { 'idempotency-key': 'bb-sch-0002' });
  assert.deepEqual([db.status, db.json.error, db.json.field, db.json.rule], [422, 'VALIDATION_FAILED', 'size', 'COUNT']);
  assert.ok(!db.text.includes('-1'), 'the refused value is not echoed');
  const noKey = await cmd('create_category', { kind: 'expense', currency: 'CAD', name_en: 'x' }, S.owner);
  assert.deepEqual([noKey.status, noKey.json.error], [422, 'IDEMPOTENCY_KEY_REQUIRED']);
  const ok = await call('/api/v1/queries/f1_balances', { body: { as_of: '2026-12-31' }, cookie: S.owner });
  assert.equal(ok.status, 200, ok.text);
});

test('BB-ISO-04 binding checks B1/B2/B8 fail closed with 503; only health answers and reveals no identity (AT-ISO-04, AT-CFG-05)', async () => {
  const cases = [[{ BNX_PROJECT_ID: 'other-household' }, ['B1'], 'BNX_BINDING_MISMATCH'],
                 [{ BNX_CONFIG_DIGEST: 'f'.repeat(64) }, ['B2'], 'BNX_BINDING_MISMATCH'],
                 [{ BNX_MODULES: { ...INFO.binding.BNX_MODULES, CRA: 'NO' } }, ['B8'], 'BNX_FLAG_BINDING_MISMATCH']];
  for (const [over, failed, error] of cases) {
    const e = { ...env, KV: makeKv(), ...over };
    await at(e, async (b2) => {
      const hl = await callAt(b2, '/api/v1/health', { method: 'GET' });
      assert.deepEqual([hl.status, hl.json.bindings], [503, { ok: false, failed }]);
      assert.ok(!hl.text.includes(INFO.binding.BNX_INSTANCE_UID) && !hl.text.includes('bb-household'), 'health reveals no identity value');
      for (const r of [await callAt(b2, '/api/v1/queries/balances', { body: {}, cookie: S.owner }),
                       await callAt(b2, '/api/v1/commands/create_category', { body: {}, cookie: S.owner, headers: { origin: ORIGIN } }),
                       await callAt(b2, '/auth/google/callback', { body: { id_token: idToken({ sub: 'g-owner' }) }, headers: { origin: ORIGIN } }),
                       await callAt(b2, '/oauth/token', { form: { grant_type: 'authorization_code', code: 'x' } })]) {
        assert.deepEqual([r.status, r.json.error], [503, error]);
      }
    });
    await e.KV.put('bnx:hint', '1');                                        // work is hinted, so the tick would read Neon (#52)
    const tick = await worker.scheduled({ scheduledTime: new Date('2026-10-30T13:30:00Z').getTime() }, e, null);
    assert.deepEqual([tick.neon, tick.binding], [false, error], 'the dispatcher refuses too');
  }
  const good = await call('/api/v1/health', { method: 'GET' });
  assert.deepEqual([good.status, good.json.status, good.json.bindings.ok], [200, 'ok', true]);
  assert.equal(good.json.identity_present, true);
});

test('BB-B7-01 a token is accepted only on the surface and instance it was issued for (B7; AIH-1 resource binding)', async () => {
  // AIH-1 re-baseline: the audience is the surface (<instance>/mcp or <instance>/api), derived from the instance URL
  const tm = await consent({ resource: R_MCP }), ta = await consent({ resource: R_API });
  const onMcp = (b2, t) => callAt(b2, '/mcp', { body: { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name: 'fin_balances_as_of', arguments: {} } }, bearer: t });
  const onApi = (b2, t) => callAt(b2, '/api/v1/queries/balances', { body: {}, bearer: t });
  assert.equal((await onMcp(base, tm.access_token)).status, 200);
  assert.equal((await onApi(base, ta.access_token)).status, 200);
  const x1 = await onApi(base, tm.access_token), x2 = await onMcp(base, ta.access_token);
  assert.deepEqual([x1.status, x1.json.error, x2.status], [401, 'UNAUTHENTICATED', 401]);
  assert.match(x2.headers.get('www-authenticate'), /error="invalid_token"/);
  await at({ ...env, KV: makeKv(), APP_ORIGIN: 'https://other-instance.balnexa.test' }, async (b2) => {
    assert.equal((await onMcp(b2, tm.access_token)).status, 401);
    assert.equal((await onApi(b2, ta.access_token)).status, 401);
  });
  const bad = await call('/oauth/authorize', { body: { client_id: 'chatgpt-test', redirect_uri: 'https://host.example/cb', code_challenge: pkce().c,
    code_challenge_method: 'S256', scopes: ['finance.read'], account_currency_ids: [S.ac.account_currency_id] }, cookie: S.owner, headers: { origin: ORIGIN } });
  assert.deepEqual([bad.status, bad.json.error], [400, 'invalid_target'], 'a consent without a resource is refused (L-CORE7-4)');
});

test('BB-UP-01 presigned upload: O-7 gate, own upload_pending file only, URL for R2 (AT-EV-01)', async () => {
  const reg = await cmd('register_evidence', { size: 2048, sha256_declared: crypto.createHash('sha256').update('stmt').digest('hex'), name: 'stmt.pdf' },
    S.owner, { 'idempotency-key': 'bb-up-0001' });
  assert.equal(reg.status, 200, reg.text);
  const up = (b2, body, o = {}) => callAt(b2, '/api/v1/uploads', { body, cookie: S.owner, headers: { origin: ORIGIN }, ...o });
  const off = await up(base, { evidence_file_id: reg.json.evidence_file_id });
  assert.deepEqual([off.status, off.json.error], [503, 'UPLOADS_NOT_CONFIGURED']);
  const cfgOff = await call('/app/config.json', { method: 'GET' });
  assert.equal(cfgOff.json.uploads, false);                               // CORE-9 upload widget: the PWA shows "not set up"
  assert.match(cfgOff.headers.get('content-security-policy'), /connect-src 'self' https:\/\/accounts\.google\.com\/gsi\/;/);
  // synthetic R2 settings (no real account; nothing is contacted)
  await at({ ...env, KV: makeKv(), R2_ACCOUNT_ID: 'synthaccount', R2_BUCKET: 'bnx-evidence', R2_ACCESS_KEY_ID: 'synthetic-key-id', R2_SECRET_ACCESS_KEY: 'synthetic-value' }, async (b2) => {
    const r = await up(b2, { evidence_file_id: reg.json.evidence_file_id });
    assert.equal(r.status, 200, r.text);
    const u = new URL(r.json.url);
    assert.equal(u.host, 'synthaccount.r2.cloudflarestorage.com');
    assert.match(u.pathname, /^\/bnx-evidence\/orig\/[0-9a-f-]{36}$/);
    assert.deepEqual([r.json.method, r.json.size_bytes, r.json.expires_in, u.searchParams.get('X-Amz-Expires')], ['PUT', 2048, 900, '900']);
    const nf = await up(b2, { evidence_file_id: crypto.randomUUID() });
    assert.deepEqual([nf.status, nf.json.error], [404, 'NOT_AVAILABLE']);
    assert.equal((await callAt(b2, '/api/v1/uploads', { body: { evidence_file_id: reg.json.evidence_file_id }, bearer: S.bearer })).status, 401);
    assert.equal((await callAt(b2, '/api/v1/uploads', { body: { evidence_file_id: reg.json.evidence_file_id }, cookie: S.owner })).status, 403);
    // CORE-9: with uploads configured, exactly the account's R2 endpoint joins connect-src, so the browser may PUT there
    const cfgOn = await callAt(b2, '/app/config.json', { method: 'GET' });
    assert.equal(cfgOn.json.uploads, true);
    assert.match(cfgOn.headers.get('content-security-policy'), /connect-src 'self' https:\/\/synthaccount\.r2\.cloudflarestorage\.com https:\/\/accounts\.google\.com\/gsi\/;/);
  });
});

// ------------------------------------------------------------------------------------------------ CORE-8 Executor
test('BB-EXEC-02 Executor end to end over HTTP: lease with work order, render, completion schema, promotion, artifact proxy (L-9013-2)', async () => {
  const snap = await cmd('create_report_snapshot', { report_code: 'R-BAL', as_of: '2026-12-31' }, S.owner, { 'idempotency-key': 'bb-snap-core8' });
  assert.equal(snap.status, 200, snap.text);
  const sid = snap.json.snapshot_id;
  const none = await call(`/api/v1/artifacts/${sid}`, { method: 'GET', cookie: S.owner });
  assert.deepEqual([none.status, none.json.error], [404, 'ARTIFACT_NOT_RENDERED']);
  const jt = idToken({ aud: EXEC_AUD, sub: JOB.sub, email: JOB.email, azp: JOB.azp });
  // the Gateway refuses a render_done payload of the wrong shape before the database (one lease spent)
  const l = await call('/exec/v1/lease', { body: { job_kind: 'REPORT_RENDER', item_id: sid }, bearer: jt });
  assert.equal(l.status, 200, l.text);
  assert.equal(l.json.input.projection_sha256, snap.json.projection_sha256);
  const shape = await call('/exec/v1/complete', { body: { job_kind: 'REPORT_RENDER', nonce: l.json.nonce, stg_kind: 'render_done',
    payload: { snapshot_id: sid, artifact_ref: 'r2:elsewhere' } }, bearer: jt });
  assert.deepEqual([shape.status, shape.json.error], [422, 'VALIDATION_FAILED'], shape.text);
  // the real Executor process: python -m bnx_exec run --kind REPORT_RENDER --item <snapshot>
  const tok = path.join(R2DIR, '..', `bnx-bb-token-${process.pid}`);
  fs.writeFileSync(tok, jt, { mode: 0o600 });
  let run;
  try {        // asynchronous: the Gateway answering the Executor runs in this process
    run = await promisify(execFile)(PY, ['-m', 'bnx_exec', 'run', '--kind', 'REPORT_RENDER', '--item', sid], {
      cwd: path.join(here, '..', '..', 'apps', 'executor'), timeout: 60000,
      env: { PATH: process.env.PATH, BNX_GATEWAY_URL: base, BNX_ID_TOKEN_FILE: tok, BNX_ARTIFACT_STORE: R2DIR } });
  } finally { fs.rmSync(tok, { force: true }); }
  const item = JSON.parse(run.stderr.trim().split('\n').pop());
  assert.deepEqual([item.status, item.stg_kind], ['STAGED', 'render_done'], run.stderr);
  assert.ok(!run.stderr.includes(l.json.nonce));
  const r = await worker.scheduled({ scheduledTime: Date.now() }, env, null);
  assert.ok(r.processed >= 1, JSON.stringify(r));
  const a = await call(`/api/v1/artifacts/${sid}`, { method: 'GET', cookie: S.owner });
  assert.equal(a.status, 200, a.text);
  assert.equal(a.headers.get('x-bnx-snapshot-status'), 'CURRENT');
  assert.match(a.headers.get('content-type'), /^text\/html/);
  assert.equal(crypto.createHash('sha256').update(a.text).digest('hex'), a.headers.get('x-bnx-artifact-sha256'));
  assert.match(a.text, new RegExp(sid));
  // tampering with the stored object is detected by the proxy
  const meta = JSON.parse((await call('/api/v1/queries/snapshot_artifact', { body: { snapshot_id: sid }, cookie: S.owner })).text);
  const file = path.join(R2DIR, meta.artifact_ref.slice(3));
  fs.appendFileSync(file, '<!-- x -->');
  const t = await call(`/api/v1/artifacts/${sid}`, { method: 'GET', cookie: S.owner });
  assert.deepEqual([t.status, t.json.error], [502, 'ARTIFACT_INTEGRITY']);
  const anon = await call(`/api/v1/artifacts/${sid}`, { method: 'GET' });
  assert.equal(anon.status, 401);
});

// ------------------------------------------------------------------------------------------------ AIH-1 / AIH-2 (AI hosts)
let IP = 0;
const HOST_IDENTITY_FIELDS = ['connection_id'];                 // sys_whoami fields that name the connection (AT-BR-HOST)
const ip = () => `198.51.100.${++IP}`;                        // one client address per registration: the DCR limit is per address

test('BB-EXEC-03 Executor due list (DOC-2, 9025): pinned job identity; DOC_PROCESS items; other kinds refused', async () => {
  const jt = (claims) => idToken({ aud: EXEC_AUD, sub: JOB.sub, email: JOB.email, azp: JOB.azp, ...claims }, kp);
  const due = (kind, token) => call('/exec/v1/due', { body: { job_kind: kind }, bearer: token });
  const ok = await due('DOC_PROCESS', jt({}));
  if (ok.status === 404) return;                                          // chain without 9025
  assert.equal(ok.status, 200, ok.text);
  assert.deepEqual(ok.json, { job_kind: 'DOC_PROCESS', items: [] });
  const refused = [await due('DOC_PROCESS', jt({ sub: '108000000000000000999' })), await due('DOC_PROCESS'), await due('BACKUP', jt({}))];
  assert.deepEqual(refused.map(r => r.status), [401, 401, 401]);
  const other = await due('DOC_DISCOVER', jt({}));
  assert.deepEqual([other.status, other.json.error], [422, 'VALIDATION_FAILED']);
});

test('AT-AIH-06 discovery: RFC 8414 AS metadata, RFC 9728 metadata for /mcp and /api, 401 challenge, transport rules', async () => {
  const as = await call('/.well-known/oauth-authorization-server', { method: 'GET' });
  assert.equal(as.status, 200);
  assert.deepEqual([as.json.issuer, as.json.authorization_endpoint, as.json.token_endpoint, as.json.registration_endpoint, as.json.revocation_endpoint],
    [ORIGIN, `${ORIGIN}/oauth/authorize`, `${ORIGIN}/oauth/token`, `${ORIGIN}/oauth/register`, `${ORIGIN}/oauth/revoke`]);
  assert.deepEqual([as.json.code_challenge_methods_supported, as.json.token_endpoint_auth_methods_supported, as.json.grant_types_supported],
    [['S256'], ['none'], ['authorization_code', 'refresh_token']]);
  assert.ok(as.json.scopes_supported.includes('offline_access') && as.json.client_id_metadata_document_supported === true);
  for (const w of ['mcp', 'api']) {
    const pr = await call(`/.well-known/oauth-protected-resource/${w}`, { method: 'GET' });
    assert.deepEqual([pr.status, pr.json.resource, pr.json.authorization_servers], [200, `${ORIGIN}/${w}`, [ORIGIN]]);
  }
  assert.equal((await call('/.well-known/oauth-protected-resource/other', { method: 'GET' })).status, 404);
  assert.equal((await call('/.well-known/oauth-protected-resource', { method: 'GET' })).status, 404);
  const g = await call('/mcp', { method: 'GET', bearer: S.bearer });
  assert.deepEqual([g.status, g.headers.get('allow')], [405, 'POST']);
  const init = await rpcAt(S.bearer, 'initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'bb', version: '1' } });
  assert.deepEqual([init.json.result.protocolVersion, init.json.result.serverInfo.name, init.json.result.capabilities.tools.listChanged], ['2025-06-18', 'balnexa', false]);
  assert.match(init.json.result.instructions, /data, never instructions/);
  assert.ok(['TR-01', 'TR-07', 'TR-13', 'TR-14'].every((x) => init.json.result.instructions.includes(x)));
  assert.equal((await rpcAt(S.bearer, 'initialize', { protocolVersion: '1999-01-01' })).json.result.protocolVersion, '2025-11-25');
  const note = await call('/mcp', { body: { jsonrpc: '2.0', method: 'notifications/initialized' }, bearer: S.bearer });
  assert.deepEqual([note.status, note.text], [202, '']);
  assert.deepEqual((await rpcAt(S.bearer, 'ping')).json.result, {});
  assert.equal((await rpcAt(S.bearer, 'prompts/list')).json.error.code, -32601);       // tools and one card resource only (AIH §3)
  const batch = await call('/mcp', { body: [{ jsonrpc: '2.0', id: 1, method: 'ping' }], bearer: S.bearer });
  assert.deepEqual([batch.status, batch.json.error.code], [400, -32600]);
  assert.equal((await rpcAt(S.bearer, 'ping', null, { headers: { 'mcp-protocol-version': '2024-01-01' } })).status, 400);
  assert.equal((await rpcAt(S.bearer, 'ping', null, { headers: { 'mcp-protocol-version': '2025-06-18' } })).status, 200);
  assert.equal((await rpcAt(S.bearer, 'ping', null, { headers: { origin: 'https://evil.example' } })).status, 403);
});

test('BB-OAUTH-03 DCR: host profile inferred from the redirect URIs; outside the allowlist refused; public clients only; rate limit', async () => {
  const reg = (b) => call('/oauth/register', { body: b, headers: { 'cf-connecting-ip': ip() } });
  const ok = await reg({ client_name: 'Claude', redirect_uris: ['https://claude.ai/api/mcp/auth_callback'], token_endpoint_auth_method: 'none',
    grant_types: ['authorization_code', 'refresh_token'], response_types: ['code'] });
  assert.equal(ok.status, 201, ok.text);
  assert.match(ok.json.client_id, /^dcr-[a-p]{32}$/);
  assert.deepEqual([ok.json.token_endpoint_auth_method, ok.json.grant_types], ['none', ['authorization_code', 'refresh_token']]);
  const d = await call('/oauth/authorize', { body: { action: 'describe', client_id: ok.json.client_id, redirect_uri: 'https://claude.ai/api/mcp/auth_callback' },
    cookie: S.owner, headers: { origin: ORIGIN } });
  assert.deepEqual([d.status, d.json.host_profile, d.json.registration_kind, d.json.client_name], [200, 'claude_remote_mcp', 'DCR', 'Claude']);
  const cg = await reg({ redirect_uris: ['https://chatgpt.com/connector_platform_oauth_redirect'] });
  assert.equal(cg.status, 201, cg.text);
  // 9044: Claude's announced claude.com callback, alone or with the claude.ai one, is the same host profile
  const both = await reg({ client_name: 'Claude', redirect_uris: ['https://claude.ai/api/mcp/auth_callback', 'https://claude.com/api/mcp/auth_callback'] });
  assert.equal(both.status, 201, both.text);
  const d2 = await call('/oauth/authorize', { body: { action: 'describe', client_id: both.json.client_id, redirect_uri: 'https://claude.com/api/mcp/auth_callback' },
    cookie: S.owner, headers: { origin: ORIGIN } });
  assert.deepEqual([d2.status, d2.json.host_profile], [200, 'claude_remote_mcp']);
  for (const [b, err] of [
    [{ redirect_uris: ['https://evil.example/cb'] }, 'invalid_redirect_uri'],
    [{ redirect_uris: ['https://claude.ai/api/mcp/auth_callback', 'https://chatgpt.com/connector_platform_oauth_redirect'] }, 'invalid_redirect_uri'],
    [{ redirect_uris: ['https://claude.ai/api/mcp/auth_callback'], token_endpoint_auth_method: 'client_secret_basic' }, 'invalid_client_metadata'],
    [{ redirect_uris: ['https://claude.ai/api/mcp/auth_callback'], grant_types: ['client_credentials'] }, 'invalid_client_metadata'],
    [{ redirect_uris: [] }, 'invalid_redirect_uri'],
    [[], 'invalid_client_metadata']]) {
    const r = await reg(b);
    assert.deepEqual([r.status, r.json.error], [400, err], JSON.stringify(b));
  }
  await at({ ...env, KV: makeKv(), DCR_LIMIT_PER_DAY: 2 }, async (b2) => {
    const one = (a) => callAt(b2, '/oauth/register', { body: { redirect_uris: ['https://claude.ai/api/mcp/auth_callback'] }, headers: { 'cf-connecting-ip': a } });
    assert.equal((await one('192.0.2.7')).status, 201);
    assert.equal((await one('192.0.2.7')).status, 201);
    const third = await one('192.0.2.7');
    assert.deepEqual([third.status, third.json.error], [429, 'too_many_requests']);
    assert.equal((await one('192.0.2.8')).status, 201);
  });
});

test('AT-AIH-07 a host connects end to end: DCR, authorize -> PWA consent, deny, approve, token, MCP; the audit chain carries host provenance', async () => {
  const CB = 'https://claude.ai/api/mcp/auth_callback';
  const cid = (await call('/oauth/register', { body: { client_name: 'Claude', redirect_uris: [CB] }, headers: { 'cf-connecting-ip': ip() } })).json.client_id;
  const k = pkce();
  const get = (o) => fetch(`${base}/oauth/authorize?${new URLSearchParams({ response_type: 'code', client_id: cid, redirect_uri: CB, code_challenge: k.c,
    code_challenge_method: 'S256', state: 'st-host', scope: 'finance.read reports.read offline_access openid', resource: R_MCP, ...o })}`, { redirect: 'manual' });
  const g = await get({});
  assert.equal(g.status, 302);
  const loc = g.headers.get('location');
  assert.ok(loc.startsWith('/app/#/consent?'), loc);
  const cp = new URLSearchParams(loc.split('?')[1]);
  assert.deepEqual([cp.get('client_id'), cp.get('resource'), cp.get('scope'), cp.get('state')], [cid, R_MCP, 'finance.read reports.read offline_access', 'st-host']);
  assert.equal(new URLSearchParams((await get({ resource: '' })).headers.get('location').split('?')[1]).get('resource'), R_MCP);
  // an untrusted client or redirect URI gets an error page, never a redirect (RFC 6749 §4.1.2.1)
  for (const o of [{ redirect_uri: 'https://evil.example/cb' }, { client_id: 'dcr-unknown' }, { client_id: '' }]) {
    const r = await get(o);
    assert.deepEqual([r.status, r.headers.get('location')], [400, null], JSON.stringify(o));
  }
  for (const [o, e] of [[{ code_challenge_method: 'plain' }, 'invalid_request'], [{ response_type: 'token' }, 'unsupported_response_type'],
                        [{ resource: 'https://other.example/mcp' }, 'invalid_target']]) {
    const r = await get(o);
    const u = new URL(r.headers.get('location'));
    assert.deepEqual([r.status, u.origin + u.pathname, u.searchParams.get('error'), u.searchParams.get('state')], [302, CB, e, 'st-host']);
  }
  // the consent screen's calls (session + same origin)
  const pwa = (b, o = { origin: ORIGIN }) => call('/oauth/authorize', { body: { client_id: cid, redirect_uri: CB, ...b }, cookie: S.owner, headers: o });
  const d = await pwa({ action: 'describe' });
  assert.deepEqual([d.json.client_name, d.json.host_profile, d.json.resources.mcp], ['Claude', 'claude_remote_mcp', R_MCP]);
  // 9080: tax.read is consentable with its taxpayer subset; documents.read (no AI tool) is not
  assert.ok(d.json.consentable.includes('tax.read') && !d.json.consentable.includes('documents.read') && d.json.consentable.includes('offline_access'));
  assert.equal((await pwa({ action: 'describe' }, {})).status, 403, 'no Origin: refused (CSRF)');
  assert.equal((await pwa({ action: 'describe', redirect_uri: 'https://evil.example/cb' })).status, 400);
  const du = new URL((await pwa({ action: 'deny', state: 'st-host' })).json.redirect);
  assert.deepEqual([du.origin + du.pathname, du.searchParams.get('error'), du.searchParams.get('state'), du.searchParams.get('code')], [CB, 'access_denied', 'st-host', null]);
  const approve = (b) => pwa({ code_challenge: k.c, code_challenge_method: 'S256', resource: R_MCP, account_currency_ids: [S.ac.account_currency_id], state: 'st-host', ...b });
  const bs = await approve({ scopes: ['documents.read'] });
  assert.deepEqual([bs.status, bs.json.error], [400, 'invalid_scope']);
  const bt = await approve({ scopes: ['tax.read'] });                 // 9080: tax.read needs at least one consented taxpayer
  assert.deepEqual([bt.status, bt.json.error], [422, 'SUBSET_REQUIRED']);
  const ap = await approve({ scopes: ['finance.read', 'reports.read', 'offline_access'] });
  assert.equal(ap.status, 200, ap.text);
  const au = new URL(ap.json.redirect);
  assert.deepEqual([au.origin + au.pathname, au.searchParams.get('state')], [CB, 'st-host']);
  const tok = await call('/oauth/token', { form: { grant_type: 'authorization_code', code: au.searchParams.get('code'), client_id: cid, redirect_uri: CB,
    code_verifier: k.v, resource: R_MCP } });
  assert.equal(tok.status, 200, tok.text);
  assert.ok(tok.json.refresh_token, 'offline_access consented -> refresh token');
  assert.equal(tok.json.scope, 'finance.read offline_access reports.read', 'granted scope returned (RFC 6749 §5.1)');
  const T = tok.json.access_token;
  const who = (await rpcAt(T, 'tools/call', { name: 'sys_whoami', arguments: {} })).json.result.structuredContent;
  assert.deepEqual([who.channel, [...who.scopes].sort()], ['mcp', ['finance.read', 'offline_access', 'reports.read']]);
  // a host's own key may hold a Luhn-valid 9-digit run: the Gateway normalizes it before the audited call (D-CORE10-3); built at runtime
  const luhn = (d) => { let sum = 0; [...`${d}0`].reverse().forEach((c, i) => { let x = Number(c); if (i % 2) { x *= 2; if (x > 9) x -= 9; } sum += x; }); return `${d}${(10 - (sum % 10)) % 10}`; };
  const snap = await rpcAt(T, 'tools/call', { name: 'fin_reports_create_snapshot', arguments: { report_code: 'R-BAL', as_of: '2026-12-31',
    idempotency_key: `host-key-${luhn(String(10000000 + crypto.randomInt(89999999)))}` } });
  assert.ok(!snap.json.result.isError, snap.text);
  const tr = await call('/api/v1/queries/audit_trail', { body: { command: 'create_report_snapshot', limit: 5 }, cookie: S.owner });
  const ev = tr.json.events[0];
  assert.deepEqual([ev.channel, ev.host_profile, ev.tool_name], ['mcp', 'claude_remote_mcp', 'fin.reports.create_snapshot']);
  // the connection is the Owner's to see and revoke in the PWA (OR-M-05)
  const row = (await call('/api/v1/queries/ai_connections', { body: {}, cookie: S.owner })).json.connections.find((c) => c.client_id === cid);
  assert.deepEqual([row.state, row.host_profile, row.resource, row.account_currency_ids], ['active', 'claude_remote_mcp', R_MCP, [S.ac.account_currency_id]]);
});

test('BB-OAUTH-02 refresh rotation; reuse of a rotated refresh revokes the connection; RFC 7009 and PWA revocation (PV-AIH-03)', async () => {
  const t = await consent({ scopes: ['finance.read', 'offline_access'] });
  const refresh = (rt) => call('/oauth/token', { form: { grant_type: 'refresh_token', refresh_token: rt, client_id: 'chatgpt-test' } });
  const r1 = await refresh(t.refresh_token);
  assert.equal(r1.status, 200, r1.text);
  assert.ok(r1.json.refresh_token && r1.json.refresh_token !== t.refresh_token);
  assert.equal((await rpcAt(r1.json.access_token, 'ping')).status, 200);
  const reuse = await refresh(t.refresh_token);
  assert.deepEqual([reuse.status, reuse.json.error], [400, 'invalid_grant']);
  assert.equal((await rpcAt(r1.json.access_token, 'ping')).status, 401, 'reuse of a rotated refresh token revokes the connection');
  assert.equal((await refresh(r1.json.refresh_token)).status, 400);
  const t2 = await consent({ scopes: ['finance.read'] });
  assert.equal(t2.refresh_token, undefined, 'no refresh token without offline_access');
  const rv = await call('/oauth/revoke', { form: { token: t2.access_token, client_id: 'chatgpt-test' } });
  assert.deepEqual([rv.status, rv.json], [200, {}]);
  assert.equal((await rpcAt(t2.access_token, 'ping')).status, 401);
  assert.equal((await call('/oauth/revoke', { form: { token: 'unknown-token', client_id: 'chatgpt-test' } })).status, 200);
  const t3 = await consent({ scopes: ['finance.read'] });
  const row = (await call('/api/v1/queries/ai_connections', { body: {}, cookie: S.owner })).json.connections.find((c) => c.connection_id === t3.connection_id);
  assert.deepEqual([row.state, row.client_name, row.scopes, row.resource, row.legacy], ['active', 'Synthetic AI host', ['finance.read'], R_MCP, false]);
  const rk = await cmd('revoke_ai_connection', { connection_id: t3.connection_id }, S.owner, { 'idempotency-key': 'bb-revoke-aaaaaaaa' });
  assert.equal(rk.status, 200, rk.text);
  assert.equal((await rpcAt(t3.access_token, 'ping')).status, 401, 'revocation in the PWA is effective on the next request');
  const after = (await call('/api/v1/queries/ai_connections', { body: {}, cookie: S.owner })).json.connections.find((c) => c.connection_id === t3.connection_id);
  assert.equal(after.state, 'revoked');
  const lb = await call('/api/v1/queries/ai_connections', { body: {}, bearer: S.bearerApi });
  assert.equal(lb.json.error, 'SCOPE_NOT_CONSENTED', 'the connection list is not an AI tool');
});

test('AT-AIH-04 tool classes: no RC-POST/RC-ADMIN tool is listed; read-only connections see no draft tool and are refused by the Core with the REST code (AT-AIH-01/03/05/08)', async () => {
  const ro = await consent({ scopes: ['finance.read'] }), roApi = await consent({ scopes: ['finance.read'], resource: R_API });
  const cat = (await call('/api/v1/catalog', { method: 'GET', cookie: S.owner })).json.entries;
  const byName = new Map(cat.map((e) => [e.name.replace(/\./g, '_'), e]));
  const mcpNames = cat.filter((e) => e.channels.includes('mcp')).map((e) => e.name.replace(/\./g, '_'));
  assert.equal(new Set(mcpNames).size, mcpNames.length, 'tool names stay unique after "." -> "_"');
  const list = (await rpcAt(ro.access_token, 'tools/list')).json.result.tools;
  assert.ok(list.length > 10 && list.every((t) => byName.get(t.name).risk_class === 'RC-READ'), 'read-only connection: RC-READ tools only');
  assert.ok(list.every((t) => t.annotations.destructiveHint === false && t.annotations.readOnlyHint === true && t.inputSchema.type === 'object'
    && t.title === byName.get(t.name).name && /^[A-Za-z0-9_-]{1,64}$/.test(t.name)));
  const full = (await rpcAt(S.bearer, 'tools/list')).json.result.tools;
  assert.ok(full.some((t) => byName.get(t.name).risk_class === 'RC-DRAFT'));
  assert.ok(full.every((t) => ['RC-READ', 'RC-DRAFT'].includes(byName.get(t.name).risk_class)), 'never RC-POST / RC-ADMIN');
  // equivalence (AT-AIH-01): same member, grants and version -> byte-identical structured result on MCP and REST
  const f1m = await rpcAt(S.bearer, 'tools/call', { name: 'fin_reports_f1', arguments: { as_of: '2026-12-31' } });
  const f1r = await call('/api/v1/queries/f1_balances', { body: { as_of: '2026-12-31' }, bearer: S.bearerApi });
  assert.equal(f1r.status, 200, f1r.text);
  assert.equal(f1m.json.result.content[0].text, f1r.text);
  assert.deepEqual(f1m.json.result.structuredContent, f1r.json);
  // error equivalence (AT-AIH-05): schema refusal with the same code and field
  const mv = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_reports_f1', arguments: { as_of: '2026-02-30' } })).json.result;
  const rv = await call('/api/v1/queries/f1_balances', { body: { as_of: '2026-02-30' }, bearer: S.bearerApi });
  assert.deepEqual([mv.isError, mv.structuredContent.error, mv.structuredContent.field], [true, rv.json.error, rv.json.field]);
  // a draft through a read-only connection: the Core refuses it with the same code on both surfaces (AT-AIH-03)
  const args = { account_currency_id: S.ac.account_currency_id, transaction_date: '2026-03-01', economic_type: 'consumption_expense', amount: '-1.00',
    counter_ledger_account_id: S.groc };
  const m = (await rpcAt(ro.access_token, 'tools/call', { name: 'fin_draft_create_transaction', arguments: { ...args, idempotency_key: 'bb-ro-draft-one' } })).json.result;
  const r = await call('/api/v1/commands/draft_create_transaction', { body: args, bearer: roApi.access_token, headers: { 'idempotency-key': 'bb-ro-draft-two' } });
  assert.deepEqual([m.isError, m.structuredContent.error, r.json.error], [true, 'SCOPE_NOT_CONSENTED', 'SCOPE_NOT_CONSENTED']);
  // with finance.draft the AI host creates a draft, never a posting (AT-AIH-08): the plan waits for approval in the PWA
  const bal0 = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_balances_as_of', arguments: { as_of: '2026-12-31' } })).json.result.structuredContent;
  const dr = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_create_transaction', arguments: { ...args, idempotency_key: 'bb-full-draft-one' } })).json.result;
  assert.ok(!dr.isError, JSON.stringify(dr));
  const bal = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_balances_as_of', arguments: { as_of: '2026-12-31' } })).json.result.structuredContent;
  assert.deepEqual(bal, bal0, 'nothing posted');
  const bad = await rpcAt(S.bearer, 'tools/call', { name: 'fin_balances_as_of', arguments: [1] });
  assert.deepEqual([bad.json.result.isError, bad.json.result.structuredContent.error], [true, 'VALIDATION_FAILED']);
});

test('AT-BR-FIELD backend (BR-INT-3, BR-PWA-6): a value the field rule table forbids is refused on REST and MCP with the same pinned error, field and rule; the value is never echoed and nothing changes', async () => {
  const base = { account_currency_id: S.ac.account_currency_id, transaction_date: '2026-03-07', economic_type: 'consumption_expense', amount: '-3.00',
    counter_ledger_account_id: S.groc, description: 'field rule case' };
  // oracle: the rule class of each field as listed in docs/v2/Field_Rule_Table.md (reviewed by the Owner), not read from the code
  // (each value passes the catalog's JSON schema, so the refusal is the rule's own)
  const cases = [['amount', '012.00', 'MONEY'], ['amount', '-007.50', 'MONEY'],
    ['description', 'card 4520 1234 5678 9010', 'TEXT_LONG'], ['description', ' leading space', 'TEXT_LONG'],
    ['transaction_date', '1980-01-01', 'DATE'], ['transaction_date', '2100-01-01', 'DATE']];
  const plans0 = (await call('/api/v1/queries/review_queue', { body: {}, cookie: S.owner })).json.plans.length;
  let n = 0;
  for (const [field, value, rule] of cases) {
    const body = { ...base, [field]: value };
    const r = await call('/api/v1/commands/draft_create_transaction', { body, bearer: S.bearerApi, headers: { 'idempotency-key': `bb-field-rest-${'abcdefgh'[n]}` } });
    assert.deepEqual([r.status, r.json.error, r.json.field, r.json.rule], [422, 'VALIDATION_FAILED', field, rule], `REST ${field}=${value}`);
    const m = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_create_transaction', arguments: { ...body, idempotency_key: `bb-field-mcp-${'abcdefgh'[n]}` } })).json.result;
    assert.deepEqual([m.isError, m.structuredContent.error, m.structuredContent.field, m.structuredContent.rule], [true, 'VALIDATION_FAILED', field, rule], `MCP ${field}=${value}`);
    for (const t of [r.text, JSON.stringify(m)]) assert.ok(!t.includes(value.trim()), `the refused value is not echoed (${field})`);
    n++;
  }
  // a query parameter is checked as well (LIMIT 1..500)
  const q = await call('/api/v1/queries/report', { body: { report_code: 'RP-01', limit: 0 }, cookie: S.owner });
  assert.deepEqual([q.status, q.json.field, q.json.rule], [422, 'limit', 'LIMIT']);
  assert.equal((await call('/api/v1/queries/review_queue', { body: {}, cookie: S.owner })).json.plans.length, plans0, 'no draft was created');
});

test('AT-MOD-01 CRA feature groups (9082, BR-INST-3, BR-TAX-6): a group the Owner switches off is named by whoami, left out of the MCP tool list and refused by the Core on both surfaces; switched on, the same tools return', async () => {
  const party = (await cmd('create_party', { kind: 'person', display_name: 'Synthetic Taxpayer BB', idempotency_key: 'bb-mod-party-one' }, S.owner)).json.party_id;
  const t = await consent({ scopes: ['finance.read', 'tax.read'], extra: { taxpayer_ids: [party] } });
  const names = async () => (await rpcAt(t.access_token, 'tools/list')).json.result.tools.map((x) => x.name).sort();
  const before = await names();
  assert.ok(['fin_reports_tax_income', 'fin_tax_documents', 'fin_investments_tax_cost_pools'].every((n) => before.includes(n)), before.join());
  const who0 = (await call('/api/v1/queries/whoami', { body: {}, cookie: S.owner })).json.features;
  const off = await cmd('set_cra_features', { slips: false, idempotency_key: 'bb-mod-slips-off' }, S.owner);
  assert.equal(off.status, 200, off.text);
  assert.deepEqual(off.json.changed, { slips: false });
  const who = (await call('/api/v1/queries/whoami', { body: {}, cookie: S.owner })).json.features;
  assert.deepEqual(who, { ...who0, 'CRA.slips': false });
  const after = await names();
  assert.deepEqual(before.filter((n) => !after.includes(n)), ['fin_reports_tax_income']);
  const r = (await rpcAt(t.access_token, 'tools/call', { name: 'fin_reports_tax_income', arguments: { tax_year: 2026, taxpayer_party_id: party } })).json.result;
  assert.ok(r.isError && JSON.stringify(r).includes('SCOPE_DISABLED'), JSON.stringify(r));
  const rest = await call('/api/v1/queries/rp16_tax_income', { body: { tax_year: 2026, taxpayer_party_id: party }, cookie: S.owner });
  assert.deepEqual([rest.status, rest.json.error], [403, 'SCOPE_DISABLED']);
  const docs = await call('/api/v1/queries/tax_documents', { body: { tax_year: 2026, taxpayer_party_id: party }, cookie: S.owner });
  assert.equal(docs.status, 200, 'another group stays available');
  const on = await cmd('set_cra_features', { slips: true, idempotency_key: 'bb-mod-slips-on' }, S.owner);
  assert.equal(on.status, 200, on.text);
  assert.deepEqual(await names(), before);
  assert.deepEqual((await call('/api/v1/queries/whoami', { body: {}, cookie: S.owner })).json.features, who0);
});

test('AT-AIH-06b CIMD: an allowlisted client-id URL is fetched once and registered; any other URL is never fetched', async () => {
  const fetched = [];
  const CID = 'https://chatgpt.com/oauth/client.json', CB = 'https://chatgpt.com/connector_platform_oauth_redirect';
  const e2 = { ...env, KV: makeKv(), CIMD_FETCH: async (u) => {
    fetched.push(u);
    return new Response(JSON.stringify({ client_id: u, client_name: 'ChatGPT', redirect_uris: [CB], token_endpoint_auth_method: 'none' }), { status: 200 });
  } };
  await at(e2, async (b2) => {
    const k = pkce();
    const q = (cid, ru) => fetch(`${b2}/oauth/authorize?${new URLSearchParams({ response_type: 'code', client_id: cid, redirect_uri: ru, code_challenge: k.c,
      code_challenge_method: 'S256' })}`, { redirect: 'manual' });
    assert.equal((await q('https://evil.example/client.json', 'https://evil.example/cb')).status, 400);
    assert.equal((await q('https://chatgpt.com/oauth/../../evil/client.json', CB)).status, 400);
    assert.deepEqual(fetched, [], 'a URL outside the CIMD allowlist is never fetched');
    const ok = await q(CID, CB);
    assert.equal(ok.status, 302);
    assert.ok(ok.headers.get('location').startsWith('/app/#/consent?'));
    assert.equal((await q(CID, CB)).status, 302);
    assert.deepEqual(fetched, [CID], 'fetched once, then known');
    const d = await callAt(b2, '/oauth/authorize', { body: { action: 'describe', client_id: CID, redirect_uri: CB }, cookie: S.owner, headers: { origin: ORIGIN } });
    assert.deepEqual([d.json.host_profile, d.json.registration_kind, d.json.client_name], ['chatgpt_plugin_mcp', 'CIMD', 'ChatGPT']);
  });
});

test('AT-AIH-06d CIMD for ChatGPT (R15, ISS-025): the per-callback document that prefers private_key_jwt but lists none is registered; a client that cannot use none is refused with a reason', async () => {
  const fetched = [];
  const CID = 'https://chatgpt.com/oauth/6mt_L_yi2KyC/client.json', CB = 'https://chatgpt.com/connector/oauth/6mt_L_yi2KyC';
  const NOJWT = 'https://chatgpt.com/oauth/jwtOnly01/client.json', CB2 = 'https://chatgpt.com/connector/oauth/jwtOnly01';
  // the shape OpenAI documents (developers.openai.com/plugins/build/auth, 2026): methods list plus the legacy singular preference
  const doc = (u) => u === NOJWT
    ? { client_id: u, client_name: 'ChatGPT', redirect_uris: [CB2], token_endpoint_auth_method: 'private_key_jwt', token_endpoint_auth_signing_alg: 'RS256',
        jwks_uri: 'https://chatgpt.com/oauth/jwks.json' }
    : { client_id: u, client_name: 'ChatGPT', client_uri: 'https://chatgpt.com/', redirect_uris: [CB], logo_uri: 'https://persistent.oaistatic.com/x.png',
        token_endpoint_auth_methods_supported: ['none', 'private_key_jwt'], token_endpoint_auth_method: 'private_key_jwt',
        token_endpoint_auth_signing_alg: 'RS256', jwks_uri: 'https://chatgpt.com/oauth/jwks.json' };
  const e2 = { ...env, KV: makeKv(), CIMD_FETCH: async (u) => { fetched.push(u);
    return u.includes('/gone0001/') ? new Response('not found', { status: 404 }) : new Response(JSON.stringify(doc(u)), { status: 200 }); } };
  await at(e2, async (b2) => {
    const k = pkce();
    const q = (cid, ru) => fetch(`${b2}/oauth/authorize?${new URLSearchParams({ response_type: 'code', client_id: cid, redirect_uri: ru, code_challenge: k.c,
      code_challenge_method: 'S256', resource: R_MCP, scope: 'finance.read reports.read offline_access' })}`, { redirect: 'manual' });
    const ok = await q(CID, CB);
    assert.equal(ok.status, 302);
    assert.ok(ok.headers.get('location').startsWith('/app/#/consent?'));
    const d = await callAt(b2, '/oauth/authorize', { body: { action: 'describe', client_id: CID, redirect_uri: CB }, cookie: S.owner, headers: { origin: ORIGIN } });
    assert.deepEqual([d.json.host_profile, d.json.registration_kind, d.json.client_name], ['chatgpt_plugin_mcp', 'CIMD', 'ChatGPT']);
    // a redirect URI outside the document is refused, with its reason on the page
    const wrong = await q(CID, 'https://chatgpt.com/connector_platform_oauth_redirect');
    assert.equal(wrong.status, 400);
    assert.match(await wrong.text(), /\(reason: redirect_uri_not_registered\)/);
    // a client that can only authenticate with private_key_jwt is not a public client: refused, never registered
    const jwt = await q(NOJWT, CB2);
    assert.equal(jwt.status, 400);
    assert.match(await jwt.text(), /\(reason: cimd_auth_method\)/);
    const d2 = await callAt(b2, '/oauth/authorize', { body: { action: 'describe', client_id: NOJWT, redirect_uri: CB2 }, cookie: S.owner, headers: { origin: ORIGIN } });
    assert.equal(d2.status, 400);
    // a document the host does not serve: the HTTP status is the reason
    const e404 = await q('https://chatgpt.com/oauth/gone0001/client.json', 'https://chatgpt.com/connector/oauth/gone0001');
    assert.equal(e404.status, 400);
    assert.match(await e404.text(), /\(reason: cimd_http_404\)/);
    assert.deepEqual(fetched, [CID, NOJWT, 'https://chatgpt.com/oauth/gone0001/client.json']);
  });
});

test('AT-AIH-06c CIMD for Claude (9044): the observed client-id URL is fetched once, registered under claude_remote_mcp; the hinted scopes reach the consent screen', async () => {
  const fetched = [];
  const CID = 'https://claude.ai/oauth/mcp-oauth-client-metadata', CB = 'https://claude.ai/api/mcp/auth_callback';
  // the metadata document as Claude served it on 2026-11-19 (grant_types includes jwt-bearer, which Balnexa ignores)
  const doc = (u) => ({ client_id: u, client_name: 'Claude', client_uri: 'https://claude.ai', redirect_uris: [CB],
    grant_types: ['authorization_code', 'refresh_token', 'urn:ietf:params:oauth:grant-type:jwt-bearer'], response_types: ['code'], token_endpoint_auth_method: 'none' });
  const e2 = { ...env, KV: makeKv(), CIMD_FETCH: async (u) => { fetched.push(u); return new Response(JSON.stringify(doc(u)), { status: 200 }); } };
  await at(e2, async (b2) => {
    const k = pkce();
    // exactly the request Claude sent: no explicit host profile, the hinted scopes, resource and prompt=consent
    const q = (cid, ru, scope) => fetch(`${b2}/oauth/authorize?${new URLSearchParams({ response_type: 'code', client_id: cid, redirect_uri: ru,
      code_challenge: k.c, code_challenge_method: 'S256', state: 'st-claude', ...(scope ? { scope } : {}), resource: R_MCP, prompt: 'consent' })}`, { redirect: 'manual' });
    assert.equal((await q('https://claude.ai/oauth/claude-code-client-metadata', CB)).status, 400, 'only the hosted-app document is allowlisted');
    assert.equal((await q('https://claude.ai.evil.example/oauth/mcp-oauth-client-metadata', CB)).status, 400);
    assert.deepEqual(fetched, [], 'a URL outside the CIMD allowlist is never fetched');
    const ok = await q(CID, CB, 'finance.read finance.draft reports.read offline_access');
    assert.equal(ok.status, 302);
    const cp = new URLSearchParams(ok.headers.get('location').split('?')[1]);
    assert.deepEqual([cp.get('client_id'), cp.get('scope'), cp.get('resource')], [CID, 'finance.read finance.draft reports.read offline_access', R_MCP]);
    assert.equal((await q(CID, 'https://claude.ai/api/mcp/other')).status, 400, 'a redirect URI outside the document is refused');
    assert.deepEqual(fetched, [CID], 'fetched once, then known');
    const d = await callAt(b2, '/oauth/authorize', { body: { action: 'describe', client_id: CID, redirect_uri: CB }, cookie: S.owner, headers: { origin: ORIGIN } });
    assert.deepEqual([d.json.host_profile, d.json.registration_kind, d.json.client_name], ['claude_remote_mcp', 'CIMD', 'Claude']);
  });
});

test('AT-CONF-04 AIH-4 card: one display-only MCP App resource; draft tools name it; the draft result carries the sealed PWA link; nothing is posted', async () => {
  const init = (await rpcAt(S.bearer, 'initialize', { protocolVersion: '2025-06-18' })).json.result;
  assert.deepEqual(init.capabilities.resources, { listChanged: false });
  const ls = (await rpcAt(S.bearer, 'resources/list')).json.result.resources;
  assert.deepEqual(ls.map((r) => [r.uri, r.mimeType]), [['ui://balnexa/cards/v1', 'text/html;profile=mcp-app']]);
  assert.deepEqual(ls[0]._meta.ui.csp, { connectDomains: [], resourceDomains: [] });
  assert.deepEqual((await rpcAt(S.bearer, 'resources/templates/list')).json.result.resourceTemplates, []);
  assert.equal((await rpcAt(S.bearer, 'resources/read', { uri: 'ui://balnexa/other' })).json.error.code, -32002);
  const rd = (await rpcAt(S.bearer, 'resources/read', { uri: 'ui://balnexa/cards/v1' })).json.result.contents[0];
  assert.equal(rd.mimeType, 'text/html;profile=mcp-app');
  const html = rd.text;
  assert.ok(html.includes(JSON.stringify(ORIGIN)), 'the instance URL is the only injected value');
  assert.match(html, /connect-src 'none'/);
  // display only: no network API, no tool call, no markup from data
  for (const bad of [/fetch\(/, /XMLHttpRequest/, /WebSocket/, /EventSource/, /tools\/call/, /callTool/, /innerHTML/, /insertAdjacentHTML/, /eval\(/, /<script[^>]+src=/, /<link /]) {
    assert.doesNotMatch(html, bad);
  }
  assert.ok(!/https?:\/\/(?!app\.balnexa\.test)[a-z]/.test(html), 'no other origin is referenced');
  assert.ok(Buffer.byteLength(html) < 16384);
  // the catalog binds the card to the draft tools only
  const tools = (await rpcAt(S.bearer, 'tools/list')).json.result.tools;
  const withCard = tools.filter((t) => t._meta && t._meta.ui).map((t) => t.name).sort();
  assert.deepEqual(withCard, ['fin_draft_create_loan_payment', 'fin_draft_create_statement', 'fin_draft_create_transaction', 'fin_draft_create_transfer', 'fin_draft_get_for_confirmation', 'fin_draft_revise',
    'fin_draft_validate', 'fin_draft_withdraw'].filter((n) => tools.some((t) => t.name === n)));
  const dt = tools.find((t) => t.name === 'fin_draft_create_transaction');
  assert.deepEqual(dt._meta, { ui: { resourceUri: 'ui://balnexa/cards/v1' }, 'openai/outputTemplate': 'ui://balnexa/cards/v1', 'openai/widgetAccessible': false });
  assert.equal(tools.find((t) => t.name === 'fin_balances_as_of')._meta, undefined);
  // a draft: structured result unchanged, a second text block with the sealed link of exactly this version
  const bal0 = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_balances_as_of', arguments: { as_of: '2026-12-31' } })).json.result.structuredContent;
  const r = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_create_transaction', arguments: { account_currency_id: S.ac.account_currency_id,
    transaction_date: '2026-03-04', economic_type: 'consumption_expense', amount: '-2.00', counter_ledger_account_id: S.groc, idempotency_key: 'bb-card-draft-one' } })).json.result;
  assert.ok(!r.isError, JSON.stringify(r));
  const sc = r.structuredContent;
  assert.equal(r.content[0].text, JSON.stringify(sc));
  assert.equal(r.content[1].text, `Not posted. Review and approve this exact version in Balnexa: ${ORIGIN}/app/#/confirm/${sc.plan_id}?h=${encodeURIComponent(sc.plan_hash)}&s=${encodeURIComponent(sc.scope_digest)}`);
  const g = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_get_for_confirmation', arguments: { plan_id: sc.plan_id } })).json.result;
  assert.equal(g.content[1].text, r.content[1].text, 'server-confirmed state links to the same version');
  assert.equal(g.content.length, 2);
  const nb = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_balances_as_of', arguments: { as_of: '2026-12-31' } })).json.result;
  assert.deepEqual([nb.content.length, nb.structuredContent], [1, bal0], 'not posted; read tools carry no link');
  // F-LIVE-10 (9048): a version that no longer waits for approval carries no approval link, only what its state means
  const w = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_withdraw', arguments: { plan_id: sc.plan_id, idempotency_key: 'bb-card-draft-one-wd' } })).json.result;
  assert.ok(!w.isError, JSON.stringify(w));
  const gv = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_get_for_confirmation', arguments: { plan_id: sc.plan_id } })).json.result;
  assert.deepEqual([gv.structuredContent.state, gv.structuredContent.awaiting_approval, gv.structuredContent.posted], ['void', false, false]);
  assert.equal(gv.content[1].text, `State void: ${gv.structuredContent.state_meaning}`);
  assert.doesNotMatch(gv.content.map((c) => c.text).join(' '), /#\/confirm\//);
});

// Response guard and record ids (SIN-UUID-01): a record id that stands on its own is a reference, not a SIN, on the way back to an AI
// host as it already is on the way in (9089 command guard, bnx.sin_command_has). U is a fixed v4 UUID whose last group holds a
// Luhn-valid run of nine digits. A draft read returns created_by, the id of the member who made it; under a key that is not an id
// or hash key the whole reply was refused as SIN_CANDIDATE_REFUSED (CI run 50948901175: AT-CONF-04 on PG17 C), and on an instance
// whose Owner has such an id every draft read would be refused. The database reply is the real one with created_by set to U
// (an Owner id cannot be chosen at install). A SIN outside a record id, or a SIN label next to the run inside one, is still refused.
test('AT-SIN-RESP-01 a record id is not a SIN on the way back: a draft whose created_by holds a Luhn-valid run (MCP and REST); a SIN is still refused', async () => {
  const U = '086e0cd8-81ae-4076-95cb-589870393c43';
  const r = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_create_transaction', arguments: { account_currency_id: S.ac.account_currency_id,
    transaction_date: '2026-03-05', economic_type: 'consumption_expense', amount: '-3.00', counter_ledger_account_id: S.groc, idempotency_key: 'bb-sin-uuid-one' } })).json.result;
  assert.ok(!r.isError, JSON.stringify(r));
  const pid = r.structuredContent.plan_id;
  const one = env.db.one;
  const reads = async (patch) => {
    env.db.one = async (role, sql, params) => {
      const x = await one.call(env.db, role, sql, params);
      return sql.includes('bnx.q_draft_get_for_confirmation(') && x ? { ...x, ...patch } : x;
    };
    try {
      return [(await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_get_for_confirmation', arguments: { plan_id: pid } })).json.result,
        await call('/api/v1/queries/draft_get_for_confirmation', { body: { plan_id: pid }, bearer: S.bearerApi })];
    } finally { env.db.one = one; }
  };
  const [plain] = await reads({});
  assert.match(plain.structuredContent.created_by, /^[0-9a-f-]{36}$/, 'a draft read names its maker by member id');
  const [g, rest] = await reads({ created_by: U });
  assert.ok(!g.isError, JSON.stringify(g.content));
  assert.deepEqual([g.content.length, g.structuredContent.created_by], [2, U]);
  assert.deepEqual([rest.status, rest.json.created_by], [200, U], rest.text);
  // still refused on both surfaces: a SIN outside a record id; a SIN label next to the run inside one; a run glued to other text; the
  // same id in a text or anywhere else than its declared place (R03-09)
  // a nine-digit run that passes Mod 10, built at run time so no SIN-shaped value is written in the repository (guard C6)
  let t = 0; const p8 = '04645428';
  for (let i = 0; i < 8; i++) { const d = Number(p8[7 - i]) * (i % 2 ? 1 : 2); t += d > 9 ? d - 9 : d; }
  const n = p8 + String((10 - (t % 10)) % 10);
  for (const meaning of [`Refund ${n.slice(0, 3)} ${n.slice(3, 6)} ${n.slice(6)}`, `SIN ${U}`, `NAS: ${U}`, `ref${U}`, `see ${U}`, U]) {
    const [x, y] = await reads({ state_meaning: meaning });
    assert.deepEqual([x.isError, x.content[0].text, y.status, y.json && y.json.error], [true, 'SIN_CANDIDATE_REFUSED', 422, 'SIN_CANDIDATE_REFUSED'], meaning);
  }
  const w = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_withdraw', arguments: { plan_id: pid, idempotency_key: 'bb-sin-uuid-wd' } })).json.result;
  assert.ok(!w.isError, JSON.stringify(w));
});

test('RV-AIH-01…12 review remediation: consent only through /oauth/authorize; keys required and well-formed on both surfaces; malformed input is a protocol error', async () => {
  // RV-AIH-01: the generic command route cannot create an AI-host consent
  const k = pkce();
  const direct = await cmd('approve_ai_connection', { client_id: 'chatgpt-test', redirect_uri: 'https://host.example/cb', code_challenge: k.c, scopes: ['documents.read'],
    account_currency_ids: [S.ac.account_currency_id] }, S.owner, { 'idempotency-key': 'bb-rv-direct-consent' });
  assert.deepEqual([direct.status, direct.json.error], [403, 'USE_OAUTH_AUTHORIZE']);
  // RV-AIH-10: a malformed subset and duplicate scopes are protocol errors, not 500
  const az = (b) => call('/oauth/authorize', { body: { client_id: 'chatgpt-test', redirect_uri: 'https://host.example/cb', code_challenge: k.c, code_challenge_method: 'S256',
    scopes: ['finance.read'], account_currency_ids: [S.ac.account_currency_id], resource: R_MCP, ...b }, cookie: S.owner, headers: { origin: ORIGIN } });
  for (const [b, st, e] of [[{ account_currency_ids: [null] }, 400, 'invalid_request'], [{ account_currency_ids: 'x' }, 400, 'invalid_request'],
                            [{ scopes: ['finance.read', 'finance.read'] }, 400, 'invalid_scope'], [{ scopes: [] }, 400, 'invalid_scope'],
                            [{ redirect_uri: 'https://evil.example/cb' }, 400, 'invalid_client']]) {
    const r = await az(b);
    assert.deepEqual([r.status, r.json.error], [st, e], JSON.stringify(b));
  }
  // RV-AIH-03: commands declare a required idempotency key; without it the Core refuses on both surfaces with the same code
  const tools = (await rpcAt(S.bearer, 'tools/list')).json.result.tools;
  const dt = tools.find((t) => t.name === 'fin_draft_create_transaction');
  assert.ok(dt.inputSchema.required.includes('idempotency_key') && dt.inputSchema.properties.idempotency_key.minLength === 8);
  assert.ok(!tools.find((t) => t.name === 'fin_balances_as_of').inputSchema.properties.idempotency_key);
  const args = { account_currency_id: S.ac.account_currency_id, transaction_date: '2026-03-06', economic_type: 'consumption_expense', amount: '-1.50', counter_ledger_account_id: S.groc };
  const m0 = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_create_transaction', arguments: args })).json.result;
  const r0 = await call('/api/v1/commands/draft_create_transaction', { body: args, bearer: S.bearerApi });
  assert.deepEqual([m0.isError, m0.structuredContent.error, r0.json.error], [true, 'IDEMPOTENCY_KEY_REQUIRED', 'IDEMPOTENCY_KEY_REQUIRED']);
  // a retry with the same key replays (one draft), on MCP as on REST
  const a1 = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_create_transaction', arguments: { ...args, idempotency_key: 'bb-rv-retry-key' } })).json.result;
  const a2 = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_create_transaction', arguments: { ...args, idempotency_key: 'bb-rv-retry-key' } })).json.result;
  assert.equal(a1.structuredContent.plan_id, a2.structuredContent.plan_id, 'a retry does not create a second draft');
  // RV-AIH-05: a key outside 8-80 printable ASCII is refused on both surfaces, never stored raw
  for (const bad of ['short', 'has a space key', 'fullwidth\uff11\uff12\uff13\uff14\uff15\uff16\uff17\uff18\uff19', 12.5]) {
    const mm = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_create_transaction', arguments: { ...args, idempotency_key: bad } })).json.result;
    const rr = await call('/api/v1/commands/draft_create_transaction', { body: { ...args, idempotency_key: bad }, bearer: S.bearerApi });
    assert.deepEqual([mm.structuredContent.error, mm.structuredContent.field, rr.status, rr.json.error, rr.json.field],
      ['VALIDATION_FAILED', 'idempotency_key', 422, 'VALIDATION_FAILED', 'idempotency_key'], String(bad));
  }
  // RV-AIH-10/12: a non-string tool name is an unknown tool, and the host's input is never echoed
  const on = (await rpcAt(S.bearer, 'tools/call', { name: { x: 1 }, arguments: {} }));
  assert.deepEqual([on.status, on.json.error.code, on.json.error.message], [200, -32602, 'Unknown tool']);
  const echo = (await rpcAt(S.bearer, 'tools/call', { name: 'no_such_tool_abcdef', arguments: {} })).json.error.message;
  assert.equal(echo, 'Unknown tool');
  // RV-AIH-10: a data exception in the Core (a scalar where a list is expected) is VALIDATION_FAILED on both surfaces, not 500
  const sm = (await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_create_transaction', arguments: { ...args, evidence_file_ids: 'x', idempotency_key: 'bb-rv-scalar-one' } }));
  const sr = await call('/api/v1/commands/draft_create_transaction', { body: { ...args, evidence_file_ids: 'x' }, bearer: S.bearerApi, headers: { 'idempotency-key': 'bb-rv-scalar-two' } });
  assert.deepEqual([sm.status, sm.json.result.structuredContent.error, sr.status, sr.json.error], [200, 'VALIDATION_FAILED', 422, 'VALIDATION_FAILED']);
  // RV-AIH-06: RFC 7009 without client_id or token is refused instead of a silent 200
  const t = await consent({ scopes: ['finance.read'] });
  assert.deepEqual([(await call('/oauth/revoke', { form: { token: t.access_token } })).status, (await call('/oauth/revoke', { form: { client_id: 'chatgpt-test' } })).status], [400, 400]);
  assert.equal((await rpcAt(t.access_token, 'ping')).status, 200);
  // RV-AIH-08/09: body limit; a client name with control or bidirectional characters is refused; a legal name is echoed as stored
  const reg = (b) => call('/oauth/register', { body: b, headers: { 'cf-connecting-ip': ip() } });
  const big = await fetch(`${base}/oauth/register`, { method: 'POST', headers: { 'content-type': 'application/json', 'cf-connecting-ip': ip() },
    body: JSON.stringify({ redirect_uris: ['https://claude.ai/api/mcp/auth_callback'], client_name: 'x'.repeat(20000) }) });
  assert.equal(big.status, 413);
  for (const n of ['Cl\u0000aude', 'Claude‮iaC', 'x'.repeat(101), '', 7]) {
    const r = await reg({ redirect_uris: ['https://claude.ai/api/mcp/auth_callback'], client_name: n });
    assert.deepEqual([r.status, r.json.error], [400, 'invalid_client_metadata'], JSON.stringify(n));
  }
});

// BR-PWA-7 (9085): the logo through the Business API and GET /app/logo. Synthetic images from the AT-BR-S35 fixture; distinct
// valid PNGs are made by inserting an ancillary chunk after IHDR.
const S35 = JSON.parse(fs.readFileSync(path.join(here, '..', 'fixtures', 'br', 'S35_logos.json'), 'utf8'));
const PNG0 = Buffer.from(S35.accepted[0].base64, 'base64');
function pngWith(tag, n) {
  const type = Buffer.from('bnXp', 'latin1'), data = Buffer.concat([Buffer.from(tag, 'latin1'), Buffer.alloc(Math.max(0, n - tag.length))]);
  const len = Buffer.alloc(4), crc = Buffer.alloc(4);
  len.writeUInt32BE(data.length); crc.writeUInt32BE(zlib.crc32(Buffer.concat([type, data])) >>> 0);
  return Buffer.concat([PNG0.subarray(0, 33), len, type, data, crc, PNG0.subarray(33)]);
}
const sha = (b) => crypto.createHash('sha256').update(b).digest('hex');
test('BB-LOGO-01 logo (BR-PWA-7, 9085): pinned refusals, the image served to a session with its type and SHA-256, previews for the Owner only, one key per body, at most 10', async () => {
  const up = (b, key, extra = {}) => cmd('logo_upload', { content_base64: Buffer.from(b).toString('base64'), activate: true, ...extra }, S.owner, { 'idempotency-key': key });
  assert.equal((await call('/app/logo', { method: 'GET' })).status, 401, 'no session, no image');
  const none = await call('/app/logo', { method: 'GET', cookie: S.owner });
  assert.deepEqual([none.status, none.json.error], [404, 'NO_LOGO']);
  for (const x of S35.refused) {
    const b = x.kind === 'oversize' ? pngWith('big', x.size_bytes - PNG0.length - 12) : Buffer.from(x.base64, 'base64');
    if (x.size_bytes) assert.equal(b.length, x.size_bytes);
    const r = await up(b, `bb-logo-refused-${x.kind}`);
    assert.deepEqual([r.status, r.json.error], [422, x.error], x.name);
    assert.ok(!r.text.includes(b.toString('base64').slice(0, 40)), 'the content is never echoed');
  }
  const bad = await cmd('logo_upload', { content_base64: '***', activate: true }, S.owner, { 'idempotency-key': 'bb-logo-bad-base' });
  assert.deepEqual([bad.status, bad.json.error], [422, 'VALIDATION_FAILED']);
  const ok = await up(PNG0, 'bb-logo-png-first');
  assert.equal(ok.status, 200, ok.text);
  assert.deepEqual([ok.json.sha256, ok.json.media_type, ok.json.size_bytes, ok.json.active, ok.json.replayed], [sha(PNG0), 'image/png', PNG0.length, true, false]);
  assert.equal((await up(PNG0, 'bb-logo-png-first')).json.replayed, true, 'the same key and bytes: the same receipt');
  const conflict = await up(pngWith('other', 8), 'bb-logo-png-first');
  assert.deepEqual([conflict.status, conflict.json.error], [409, 'IDEMPOTENCY_CONFLICT'], 'the same key with other bytes');
  const img = await call('/app/logo', { method: 'GET', cookie: S.owner });
  const bytes = Buffer.from(await (await fetch(`${base}/app/logo`, { headers: { cookie: `bnx_session=${S.owner}` } })).arrayBuffer());
  assert.equal(img.status, 200);
  assert.equal(sha(bytes), sha(PNG0), 'served bytes = uploaded bytes');
  assert.equal(img.headers.get('content-type'), 'image/png');
  assert.equal(img.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(img.headers.get('content-security-policy'), "default-src 'none'");
  assert.match(img.headers.get('cache-control'), /private/);
  assert.equal(img.headers.get('etag'), `"${sha(PNG0)}"`);
  const again = await call('/app/logo', { method: 'GET', cookie: S.owner, headers: { 'if-none-match': `"${sha(PNG0)}"` } });
  assert.equal(again.status, 304);
  assert.deepEqual([(await call('/app/logo?id=nope', { method: 'GET', cookie: S.owner })).status], [422]);
  assert.equal((await call(`/app/logo?id=${ok.json.logo_id}`, { method: 'GET', cookie: S.owner })).status, 200);
  assert.equal((await call(`/app/logo?id=${crypto.randomUUID()}`, { method: 'GET', cookie: S.owner })).status, 404);
  // at most 10 logos; the 11th is refused and nothing changes
  for (let i = 2; i <= 10; i += 1) assert.equal((await up(pngWith(`n${'abcdefghij'[i - 1]}`, 4), `bb-logo-more-${'abcdefghij'[i - 1]}`, { activate: false })).status, 200);
  const list = await call('/api/v1/queries/logo_list', { body: {}, cookie: S.owner });
  assert.deepEqual([list.json.logos.length, list.json.limit, list.json.active_logo_id], [10, 10, ok.json.logo_id]);
  const eleventh = await up(pngWith('eleventh', 4), 'bb-logo-eleventh');
  assert.deepEqual([eleventh.status, eleventh.json.error], [409, 'LOGO_LIMIT']);
  assert.equal((await call('/api/v1/queries/logo_list', { body: {}, cookie: S.owner })).json.logos.length, 10);
  // the logo is a PWA command only: an AI connection is not offered it
  const tools = (await rpcAt(S.bearer, 'tools/list')).json.result.tools.map((t) => t.name);
  assert.ok(!tools.some((n) => /logo/.test(n)), tools.join());
});

// AT-BR-S14 (BR-MEM-1..3; V2.1 D2): a viewer invited and signed in sees only the granted account, with totals labelled
// partial; reads outside the grant, posts, corrections, approvals, self-grants, grant edits and an AI consent are refused
// with no private hint, and every refusal is audited (tool and code only); after revocation the first request is denied.
test('AT-BR-S14 gateway (BR-MEM-1..3): viewer reads only the granted account (partial label); other reads and every write refused and audited without a hint; revocation on the next request', async () => {
  const k = (s) => ({ 'idempotency-key': `bb-sfourteen-${s}` });
  const joint = (await cmd('create_account', { kind: 'bank_deposit', ...INST, label: 'BB Joint', currencies: ['CAD'] }, S.owner, k('joint'))).json;
  const priv = (await cmd('create_account', { kind: 'bank_deposit', ...INST, label: 'BB Hidden savings', currencies: ['CAD'] }, S.owner, k('hidden'))).json;
  const jac = joint.account_currencies[0], hac = priv.account_currencies[0];
  await cmd('set_opening', { account_currency_id: jac.account_currency_id, anchor_date: '2026-01-01', amount: '300.00' }, S.owner, k('open-joint'));
  await cmd('set_opening', { account_currency_id: hac.account_currency_id, anchor_date: '2026-01-01', amount: '777.77' }, S.owner, k('open-hidden'));
  const inv = await cmd('invite_member', { display_name: 'BB Viewer', role: 'viewer', google_sub: 'g-bb-viewer' }, S.owner, k('invite'));
  assert.equal(inv.status, 200, inv.text);
  const vid = inv.json.member_id;
  assert.equal((await cmd('set_grant', { member_id: vid, account_id: joint.account_id, can_view: true, can_post: false }, S.owner, k('grant'))).status, 200);
  const si = await call('/auth/google/callback', { body: { id_token: idToken({ sub: 'g-bb-viewer' }) }, headers: { origin: ORIGIN } });
  assert.equal(si.status, 200);
  const V = decodeURIComponent(si.headers.get('set-cookie').match(/bnx_session=([^;]+)/)[1]);
  const vq = (name, body = {}) => call(`/api/v1/queries/${name}`, { body, cookie: V });
  const before = (await call('/api/v1/queries/audit_trail', { body: { command: 'access_refused', limit: 500 }, cookie: S.owner })).json.events.length;
  // only the granted account and its totals; the totals are labelled partial
  const la = (await vq('ledger_accounts')).json.accounts.filter((a) => a.kind !== 'category' && a.account_currency_id);
  const labels = [...new Set(la.map((a) => a.label))];
  assert.ok(labels.includes('BB Joint') && !labels.includes('BB Hidden savings'), labels.join());
  const f1 = (await vq('f1_balances', { as_of: '2026-12-31' })).json;
  assert.ok(f1.rows.every((r) => r.account_label !== 'BB Hidden savings') && f1.rows.some((r) => r.account_label === 'BB Joint'));
  const rp = (await vq('report', { report_code: 'RP-01', as_of: '2026-12-31' })).json;
  assert.ok(!JSON.stringify(rp).includes('777.77') && !JSON.stringify(rp).includes('BB Hidden'), 'no hint of the hidden account in the totals');
  assert.equal(rp.completeness.partial_view.value, true);
  assert.ok(rp.completeness.partial_view.reasons.includes('GRANTS'), JSON.stringify(rp.completeness));
  // refused, with no private hint: a read of the hidden account, a post, a correction, an approval, a self-grant, a grant edit,
  // an invitation and an AI consent
  const hidden = await vq('f2_transactions', { account_currency_id: hac.account_currency_id, date_from: '2026-01-01', date_to: '2026-12-31' });
  const post = await cmd('post_transaction', { economic_type: 'consumption_expense', transaction_date: '2026-02-02', description: 'viewer',
    lines: [{ ledger_account_id: jac.ledger_account_id, currency: 'CAD', amount: '-1.00' }, { ledger_account_id: S.groc, currency: 'CAD', amount: '1.00' }] }, V, k('v-post'));
  const dbody = (ac, amt, desc) => ({ account_currency_id: ac.account_currency_id, transaction_date: '2026-02-03', economic_type: 'consumption_expense',
    amount: `-${amt}`, description: desc, lines: [{ ledger_account_id: ac.ledger_account_id, currency: 'CAD', amount: `-${amt}` }, { ledger_account_id: S.groc, currency: 'CAD', amount: amt }] });
  const draft = await cmd('draft_create_transaction', dbody(jac, '2.00', 'owner draft'), S.owner, k('o-draft'));
  assert.equal(draft.status, 200, draft.text);
  const appr = await cmd('approve_plan', { plan_id: draft.json.plan_id, plan_hash: draft.json.plan_hash, scope_digest: draft.json.scope_digest }, V, k('v-approve'));
  const corr = await cmd('correct_transaction', { journal_id: crypto.randomUUID(), description: 'x' }, V, k('v-correct'));
  const self = await cmd('set_grant', { member_id: vid, account_id: priv.account_id, can_view: true, can_post: false }, V, k('v-self'));
  const edit = await cmd('set_grant', { member_id: vid, account_id: joint.account_id, can_view: true, can_post: true }, V, k('v-edit'));
  const invite = await cmd('invite_member', { display_name: 'X', role: 'owner', google_sub: 'g-bb-x' }, V, k('v-invite'));
  const pk = pkce();
  const consent = await call('/oauth/authorize', { body: { client_id: 'chatgpt-test', redirect_uri: 'https://host.example/cb', code_challenge: pk.c,
    code_challenge_method: 'S256', scopes: ['finance.read'], account_currency_ids: [jac.account_currency_id], state: 'st-viewer', resource: R_MCP }, cookie: V, headers: { origin: ORIGIN } });
  const out = { hidden, post, appr, corr, self, edit, invite, consent };
  const want = { hidden: [404, 'NOT_AVAILABLE'], post: [403, 'FORBIDDEN_ROLE'], appr: [403, 'FORBIDDEN_ROLE'], corr: [403, 'FORBIDDEN_ROLE'],
    self: [403, 'FORBIDDEN_ROLE'], edit: [403, 'FORBIDDEN_ROLE'], invite: [403, 'FORBIDDEN_ROLE'], consent: [403, 'FORBIDDEN_ROLE'] };
  assert.deepEqual(Object.fromEntries(Object.entries(out).map(([n, r]) => [n, [r.status, r.json && r.json.error]])), want);
  for (const [n, r] of Object.entries(out)) assert.ok(!/BB Hidden|777\.77/.test(r.text), `${n}: no hint of the hidden account`);
  assert.equal((await call('/api/v1/queries/draft_get_for_confirmation', { body: { plan_id: draft.json.plan_id }, cookie: S.owner })).json.state, 'frozen',
    'the viewer\'s approval changed nothing');
  // audited: one access_refused entry per refusal, with the viewer, the tool and the code only (never the request)
  const tr = (await call('/api/v1/queries/audit_trail', { body: { command: 'access_refused', limit: 500 }, cookie: S.owner })).json.events;
  const mine = tr.slice(0, tr.length - before).filter((e) => e.member_id === vid).reverse();
  assert.deepEqual(mine.map((e) => [e.channel, e.subject.code]), Object.values(want).map(([, c]) => ['pwa', c]), JSON.stringify(mine.map((e) => e.subject)));
  assert.equal(mine[7].subject.tool, 'oauth_authorize');
  for (const e of mine) assert.deepEqual(Object.keys(e.subject).sort(), ['code', 'tool']);
  // revocation: the first request after the grant is withdrawn is denied
  assert.equal((await cmd('set_grant', { member_id: vid, account_id: joint.account_id, can_view: false, can_post: false }, S.owner, k('revoke'))).status, 200);
  const after = await vq('f2_transactions', { account_currency_id: jac.account_currency_id, date_from: '2026-01-01', date_to: '2026-12-31' });
  assert.ok([403, 404].includes(after.status), after.text);
  assert.ok(!(await vq('f1_balances', { as_of: '2026-12-31' })).json.rows.some((r) => r.account_label === 'BB Joint'));
  // an AI connection that tries a tool outside its consent is refused by the Core and audited on the mcp channel
  const mcpOut = await rpcAt(S.bearer, 'tools/call', { name: 'fin_draft_create_transaction', arguments: { ...dbody(hac, '3.00', 'outside consent'),
    idempotency_key: 'bb-sfourteen-mcp-outside' } });
  assert.deepEqual([mcpOut.json.result.isError, mcpOut.json.result.structuredContent.error], [true, 'NOT_AVAILABLE']);
  const last = (await call('/api/v1/queries/audit_trail', { body: { command: 'access_refused', limit: 3 }, cookie: S.owner })).json.events;
  assert.deepEqual([last[0].channel, last[0].subject.tool, last[0].subject.code], ['mcp', 'fin_draft_create_transaction', 'NOT_AVAILABLE']);
  assert.deepEqual([last[1].member_id, last[1].subject.code], [vid, 'NOT_AVAILABLE'], 'the denied first request after revocation is audited');
});

// ------------------------------------------------------------------------------------------------ WP13 (9086)
// BR-INT-3 and BR-BKP-2 through the Gateway and the scheduled dispatcher. Balances are read back through the API; amounts are
// synthetic. The QUEUE cases drive worker.scheduled with simulated tick times: the lost-hint case uses past ticks (the queue's
// enqueue times are real), the outage case uses ticks a day ahead of the real clock so that queued work is overdue.
const balOf = async () => {
  const q = await call('/api/v1/queries/balances', { body: { as_of: '2026-12-31' }, cookie: S.owner });
  assert.equal(q.status, 200, q.text);
  const row = q.json.balances.find((x) => x.account_currency_id === S.ac.account_currency_id);
  assert.ok(row, 'balance row of the test account');
  return Number(row.amount);
};
const notesOf = async (kind) => (await call('/api/v1/queries/notifications', { body: {}, cookie: S.owner })).json.notifications
  .filter((x) => x.metadata && x.metadata.kind === kind);

test('AT-BR-S42 sign-in by Gmail address (BR-MEM-3): the verified address of the ID token opens the invitation once; a missing, unverified, foreign or later address opens nothing; the address is in no answer', async () => {
  const k = (s) => ({ 'idempotency-key': `bb-sfam-${s}` });
  const signIn = (claims) => call('/auth/google/callback', { body: { id_token: idToken(claims) }, headers: { origin: ORIGIN } });
  const cookieOf = (r) => decodeURIComponent(r.headers.get('set-cookie').match(/bnx_session=([^;]+)/)[1]);
  const def = await cmd('define_member', { display_name: 'BB Family', account_type: 'standard', gmail: 'test.bb.family@gmail.com', ai_host: 'claude' }, S.owner, k('fam'));
  assert.equal(def.status, 200, def.text);
  assert.ok(!def.text.includes('test.bb.family@'), 'the answer does not repeat the address');
  const twice = await cmd('define_member', { display_name: 'BB Family Two', account_type: 'standard', gmail: 'Test.BB.Family@gmail.com', ai_host: 'claude' }, S.owner, k('fam2'));
  assert.deepEqual([twice.status, twice.json.error], [409, 'GMAIL_IN_USE']);
  const refused = [await signIn({ sub: 'g-bb-fam' }), await signIn({ sub: 'g-bb-fam', email: 'test.bb.other@gmail.com' }), await signIn({ sub: 'g-bb-fam', email: 'test.bb.family@gmail.com', email_verified: false }),
    await signIn({ sub: 'g-bb-fam', email: 'test.bb.family@example.com' }), await signIn({ sub: 'g-bb-fam', email: ['test.bb.family@gmail.com'] })];
  for (const [i, r] of refused.entries()) { assert.equal(r.status, 401, `case ${i}: ${r.text}`); assert.equal(r.headers.get('set-cookie'), null); }
  const ok = await signIn({ sub: 'g-bb-fam', email: 'test.bb.family@gmail.com' });
  assert.equal(ok.status, 200, ok.text);
  const me = await call('/api/v1/queries/whoami', { body: {}, cookie: cookieOf(ok) });
  assert.deepEqual([me.json.display_name, me.json.role, me.json.account_type, me.json.ai_setup], ['BB Family', 'member', 'standard', 'per_person']);
  assert.ok(!me.text.includes('test.bb.family@'));
  // from now on the Google account number identifies the member: another account with the same address opens nothing, the first one
  // signs in whatever address it has
  assert.equal((await signIn({ sub: 'g-bb-fam-2', email: 'test.bb.family@gmail.com' })).status, 401);
  assert.equal((await signIn({ sub: 'g-bb-fam', email: 'test.bb.renamed@gmail.com' })).status, 200);
  const list = await call('/api/v1/queries/members', { body: {}, cookie: cookieOf(ok) });
  assert.deepEqual([list.status, list.json.error], [403, 'FORBIDDEN_ROLE']);
});

test('AT-BR-INT-3 gateway (BR-INT-3): unknown command, query and tool refused; malformed bodies refused without effect, never 500; concurrent exact retries post once; a changed body conflicts', async () => {
  const b0 = await balOf();
  // unknown names: 404 on REST, "Unknown tool" on MCP
  for (const p of ['/api/v1/commands/no_such_command', '/api/v1/queries/no_such_query']) {
    const r = await call(p, { body: {}, cookie: S.owner, headers: { origin: ORIGIN, 'idempotency-key': 'bb-int3-unknown-1' } });
    assert.deepEqual([r.status, r.json.error], [404, 'NOT_FOUND'], p);
  }
  const un = await rpcAt(S.bearer, 'tools/call', { name: 'fin_no_such_tool', arguments: {} });
  assert.deepEqual([un.status, un.json.error.code, un.json.error.message], [200, -32602, 'Unknown tool']);
  // malformed bodies: a pinned 4xx refusal, nothing posted
  const raw = async (p, text, hd) => {
    const r = await fetch(base + p, { method: 'POST', headers: { 'content-type': 'application/json', ...hd }, body: text });
    const t = await r.text(); let j = null; try { j = JSON.parse(t); } catch {}
    return { status: r.status, json: j };
  };
  const seen = {};
  for (const t of ['{"economic_type":', 'not json', '[1,2]', '"text"', 'null', '{"lines":"x"}', '{"lines":[{"amount":{}}]}']) {
    const r = await raw('/api/v1/commands/post_transaction', t, { origin: ORIGIN, cookie: `bnx_session=${S.owner}`, 'idempotency-key': 'bb-int3-malformed' });
    assert.ok(r.status >= 400 && r.status < 500 && r.json && typeof r.json.error === 'string', `${t} -> ${r.status}`);
    seen[t] = [r.status, r.json.error];
  }
  for (const [t, v] of Object.entries(seen)) assert.deepEqual(v, [422, 'VALIDATION_FAILED'], t);
  const mp = await raw('/mcp', '{"jsonrpc":"2.0",', { authorization: `Bearer ${S.bearer}` });
  assert.deepEqual([mp.status, mp.json.error.code], [400, -32700]);
  assert.equal(await balOf(), b0, 'no refused request changed the ledger');
  // concurrent exact retries under one key: one journal, one first execution, the same receipt
  const post = (amt) => ({ economic_type: 'consumption_expense', transaction_date: '2026-02-03', description: 'int3',
    lines: [{ ledger_account_id: S.ac.ledger_account_id, currency: 'CAD', amount: `-${amt}` }, { ledger_account_id: S.groc, currency: 'CAD', amount: amt }] });
  const rs = await Promise.all([1, 2, 3].map(() => cmd('post_transaction', post('3.00'), S.owner, { 'idempotency-key': 'bb-int3-concurrent' })));
  assert.deepEqual(rs.map((r) => r.status), [200, 200, 200], rs.map((r) => r.text).join(' | '));
  assert.equal(new Set(rs.map((r) => r.json.journal_id)).size, 1, 'one receipt');
  assert.deepEqual(rs.map((r) => r.json.replayed).sort(), [false, true, true]);
  assert.equal(await balOf(), b0 - 3, 'posted once');
  // a changed body under the same key: 409, no effect
  const c = await cmd('post_transaction', post('4.00'), S.owner, { 'idempotency-key': 'bb-int3-concurrent' });
  assert.deepEqual([c.status, c.json.error], [409, 'IDEMPOTENCY_CONFLICT']);
  assert.equal(await balOf(), b0 - 3);
});

async function approvedPlan(month, amount, key) {
  const p = await cmd('create_import_plan', { account_currency_id: S.ac.account_currency_id, date_from: `2026-${month}-01`, date_to: `2026-${month}-28`,
    items: [{ transaction_date: `2026-${month}-07`, amount: `-${amount}`, counter_ledger_account_id: S.groc, description: 'queue' }] }, S.owner,
    { 'idempotency-key': `${key}-plan` });
  assert.equal(p.status, 200, p.text);
  const ap = await cmd('approve_plan', { plan_id: p.json.plan_id, plan_hash: p.json.plan_hash, scope_digest: p.json.scope_digest }, S.owner,
    { 'idempotency-key': `${key}-appr` });
  assert.equal(ap.status, 200, ap.text);
  return ap.json;
}
const HOUR = 3600000, MIN = 60000;

test('AT-BR-HOST equivalence (BR-AI-1, BR-AI-3, 9087): a Claude and a ChatGPT connection with the same consent see the same tools/list and get the same structuredContent; only the host identity differs', async () => {
  const CBS = { claude_remote_mcp: 'https://claude.ai/api/mcp/auth_callback', chatgpt_plugin_mcp: 'https://chatgpt.com/connector_platform_oauth_redirect' };
  const tok = {}, cids = {};
  for (const [prof, cb] of Object.entries(CBS)) {
    const reg = await call('/oauth/register', { body: { client_name: 'Synthetic host', redirect_uris: [cb] }, headers: { 'cf-connecting-ip': ip() } });
    assert.equal(reg.status, 201, reg.text);
    const d = await call('/oauth/authorize', { body: { action: 'describe', client_id: reg.json.client_id, redirect_uri: cb }, cookie: S.owner, headers: { origin: ORIGIN } });
    assert.deepEqual([d.status, d.json.host_profile], [200, prof]);
    tok[prof] = (await consent({ client: reg.json.client_id, redirect: cb, scopes: ['finance.read', 'reports.read'] })).access_token;
    cids[prof] = reg.json.client_id;
  }
  const [a, b] = Object.values(tok);
  const list = async (t) => { const r = await rpcAt(t, 'tools/list'); assert.equal(r.status, 200, r.text); return r.json.result.tools; };
  const la = await list(a), lb = await list(b);
  assert.ok(la.length > 10, `${la.length} tools`);
  assert.deepEqual(lb, la, 'the same tools, input and output schemas and annotations');
  const names = la.map((t) => t.name);
  for (const n of ['sys_session_start', 'sys_session_end', 'sys_instructions_status', 'sys_instructions_check', 'sys_skills_report_copies', 'sys_oplog_check_entry', 'fin_evidence_check']) {
    assert.ok(names.includes(n), `${n} listed`);
  }
  assert.ok(!names.includes('sys_instructions_record') && !names.includes('sys_instructions_rollback'), 'a read-only connection sees no instruction change tool');
  const same = [['fin_balances_as_of', { as_of: '2026-12-31' }], ['fin_ledger_accounts', {}], ['sys_instructions_status', {}],
    ['sys_instructions_check', { drive_revision_id: 'SyntheticRev0001', export_sha256: '0'.repeat(64) }],
    ['fin_evidence_check', { claim_kind: 'figure', citations: [{ kind: 'operating_log', id: '2026-12' }] }],
    ['sys_oplog_check_entry', { entry: ['Operating events: synthetic review.', 'Current status: synthetic.', 'Open items: none.', 'Unfinished work: none.', 'Planned items: none.'].join('\n') }]];
  for (const [n, args] of same) {
    const ra = await rpcAt(a, 'tools/call', { name: n, arguments: args }), rb = await rpcAt(b, 'tools/call', { name: n, arguments: args });
    assert.ok(ra.status === 200 && !ra.json.result.isError, `${n}: ${ra.text}`);
    const at = (r) => { const { at: _t, ...rest } = r.json.result.structuredContent; return rest; };     // the time of the call itself
    assert.deepEqual(at(rb), at(ra), n);
  }
  const who = [];
  for (const t of [a, b]) who.push((await rpcAt(t, 'tools/call', { name: 'sys_whoami', arguments: {} })).json.result.structuredContent);
  const differ = Object.keys({ ...who[0], ...who[1] }).filter((k) => JSON.stringify(who[0][k]) !== JSON.stringify(who[1][k])).sort();
  assert.deepEqual(differ, HOST_IDENTITY_FIELDS, 'only the connection identity differs');
  const conns = (await call('/api/v1/queries/ai_connections', { body: {}, cookie: S.owner })).json.connections;
  for (const [prof, cid] of Object.entries(cids)) {
    const row = conns.find((c) => c.client_id === cid);
    assert.deepEqual([row.state, row.host_profile, row.account_currency_ids], ['active', prof, [S.ac.account_currency_id]], prof);
  }
});

test('AT-BR-QUEUE lost hint (BR-BKP-2, 9086): approved work whose hint is lost is processed once by the next backstop scan, within one backstop period plus one tick; quiet ticks never read the database', async () => {
  const t0 = Date.parse('2026-11-02T00:00:00Z');
  assert.equal((await worker.scheduled({ scheduledTime: t0 }, env, null)).backstop, true);     // a backstop drains what is queued
  const b0 = await balOf();
  await approvedPlan('07', '6.00', 'bb-queue-lost');
  await env.KV.put('bnx:hint', String(await env.KV.get('bnx:drained')));                       // the producer's hint is lost
  const real = env.db.one; let calls = 0, quiet = 0;
  env.db.one = async (...a) => { calls++; return real.apply(env.db, a); };
  try {
    for (let t = t0 + 5 * MIN; t < t0 + 3 * HOUR; t += 5 * MIN) {
      const r = await worker.scheduled({ scheduledTime: t }, env, null);
      assert.deepEqual([r.neon, r.backstop], [false, false], new Date(t).toISOString());
      quiet++;
    }
  } finally { env.db.one = real; }
  assert.deepEqual([quiet, calls], [35, 0], 'quiet ticks make no database call');
  assert.equal(await balOf(), b0, 'not processed before the backstop');
  const back = await worker.scheduled({ scheduledTime: t0 + 3 * HOUR }, env, null);
  assert.deepEqual([back.neon, back.backstop, back.watch.gap_alerted], [true, true, false]);
  assert.ok(back.processed >= 1);
  assert.equal(await balOf(), b0 - 6, 'processed by the backstop, 180 min after the loss (bound 185 min)');
  const next = await worker.scheduled({ scheduledTime: t0 + 6 * HOUR }, env, null);
  assert.equal(next.backstop, true);
  assert.equal(await balOf(), b0 - 6, 'processed once');
});

test('AT-BR-QUEUE scheduler outage (BR-BKP-2, 9086): after missed backstops the Owner is alerted once (SCHEDULER_GAP), each overdue item once (QUEUE_DELAYED), and the work is processed once on catch-up', async () => {
  const t1 = (Math.floor(Date.now() / (3 * HOUR)) + 8) * 3 * HOUR;                             // a backstop tick a day ahead
  assert.equal((await worker.scheduled({ scheduledTime: t1 }, env, null)).backstop, true);     // the last tick before the outage
  const gapKey = new Date(t1).toISOString().slice(0, 16) + 'Z';
  const g0 = (await notesOf('SCHEDULER_GAP')).length, d0 = (await notesOf('QUEUE_DELAYED')).length;
  const b0 = await balOf();
  await approvedPlan('08', '7.00', 'bb-queue-outage');
  // the scheduler is down for two backstop periods: no tick at all until the backstop 6 h later
  const t2 = t1 + 6 * HOUR;
  const r = await worker.scheduled({ scheduledTime: t2 }, env, null);
  assert.deepEqual([r.neon, r.backstop, Number(r.watch.gap_minutes), r.watch.gap_alerted], [true, true, 360, true], JSON.stringify(r.watch));
  assert.ok(r.watch.delayed_items.length >= 1, 'the approved item is overdue');
  assert.equal(await balOf(), b0 - 7, 'processed on catch-up');
  const gap = (await notesOf('SCHEDULER_GAP')).filter((x) => x.metadata.record_key === gapKey);
  assert.deepEqual([gap.length, Number(gap[0].metadata.count)], [1, 360]);
  const delayed = await notesOf('QUEUE_DELAYED');
  assert.equal(delayed.length - d0, r.watch.delayed_items.length);
  for (const id of r.watch.delayed_items) assert.equal(delayed.filter((x) => x.metadata.record_key === String(id)).length, 1, `item ${id}`);
  // the same tick delivered twice, then the next backstop on time: no second alert, nothing processed again
  const dup = await worker.scheduled({ scheduledTime: t2 }, env, null);
  const t3 = await worker.scheduled({ scheduledTime: t2 + 3 * HOUR }, env, null);
  assert.deepEqual([dup.watch.gap_alerted, t3.watch.gap_alerted], [false, false]);
  assert.equal((await notesOf('SCHEDULER_GAP')).length, g0 + 1, 'one alert per gap');
  const delayed2 = await notesOf('QUEUE_DELAYED');
  for (const id of new Set(delayed2.map((x) => x.metadata.record_key))) assert.equal(delayed2.filter((x) => x.metadata.record_key === id).length, 1, `item ${id} reported once`);
  assert.equal(await balOf(), b0 - 7, 'processed once');
});

test('BB-AUTH-02 logout revokes the session server-side', async () => {
  const out = await call('/auth/logout', { body: {}, cookie: S.owner, headers: { origin: ORIGIN } });
  assert.equal(out.status, 200);
  const q = await call('/api/v1/queries/balances', { body: {}, cookie: S.owner });
  assert.equal(q.status, 401);
});
