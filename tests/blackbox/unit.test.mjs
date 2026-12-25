// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Unit tests for the Gateway modules that need no database (CORE-7, AIH): SigV4 presigning (AWS published vector), the JSON
// Schema subset, binding evaluation B1/B2/B3/B8, JWKS rotation, the dispatcher's unknown-kind path (AT-Q-02), the MCP tool set and OAuth metadata.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { presign, presignR2Put } from '../../apps/worker/src/r2presign.js';
import { validate, checkSchema, SchemaError } from '../../apps/worker/src/schema.js';
import { bindings, evaluate } from '../../apps/worker/src/binding.js';
import { jwksResolver, verifyGoogleIdToken, verifyGithubJobToken, GITHUB_ISSUER, AuthError } from '../../apps/worker/src/jwt.js';
import { dispatch, handleItem, KINDS, DEFER, isBackstopTick, fxFeedTick, fxFeedUrl, readLimited, FX_FEED_BASE, FX_FEED_MAX_BYTES } from '../../apps/worker/src/dispatch.js';
import { RELEASE } from '../../apps/worker/src/release.js';
import * as mcp from '../../apps/worker/src/mcp.js';
import * as oauth from '../../apps/worker/src/oauth.js';
import * as card from '../../apps/worker/src/card.js';
import * as cf from '../../apps/worker/src/cloudflare.js';
import * as fed from '../../apps/worker/src/federation.js';
import { scanJson, scanResponse, keyExemption } from '../../apps/worker/src/sin_detector.js';
import { RECORD_REFS } from '../../apps/worker/src/record_refs.js';

test('UT-PRESIGN-01 SigV4 query-string presigning equals the AWS documented example', async () => {
  // AWS S3 API Reference, "Authenticating Requests: Using Query Parameters (AWS Signature Version 4)", worked example 1.
  // AWS publishes these example credentials for testing implementations; they are not secrets.
  const r = await presign({ method: 'GET', host: 'examplebucket.s3.amazonaws.com', path: '/test.txt', region: 'us-east-1',
    accessKeyId: 'AKIAIOSFODNN7EXAMPLE', secretAccessKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY', expires: 86400,
    date: new Date('2013-05-24T00:00:00Z') });
  assert.equal(r.signature, 'aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404');
  assert.equal(r.url, 'https://examplebucket.s3.amazonaws.com/test.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404');
});

test('UT-PRESIGN-02 R2 PUT: account host, bucket path, region auto, 15 minutes, key encoding', async () => {
  const env = { R2_ACCOUNT_ID: 'synthaccount', R2_BUCKET: 'bnx-evidence', R2_ACCESS_KEY_ID: 'synthetic-key-id', R2_SECRET_ACCESS_KEY: 'synthetic-secret' };
  const r = await presignR2Put(env, 'orig/00000000-0000-4000-8000-000000000001', new Date('2026-11-12T03:00:00Z'));
  const u = new URL(r.url);
  assert.equal(u.host, 'synthaccount.r2.cloudflarestorage.com');
  assert.equal(u.pathname, '/bnx-evidence/orig/00000000-0000-4000-8000-000000000001');
  assert.equal(u.searchParams.get('X-Amz-Credential'), 'synthetic-key-id/20261112/auto/s3/aws4_request');
  assert.equal(u.searchParams.get('X-Amz-Expires'), '900');
  assert.match(u.searchParams.get('X-Amz-Signature'), /^[0-9a-f]{64}$/);
  const odd = await presignR2Put(env, 'orig/a b+c', new Date('2026-11-12T03:00:00Z'));
  assert.ok(odd.url.includes('/bnx-evidence/orig/a%20b%2Bc?'), odd.url);
});

test('UT-SCHEMA-01 JSON Schema subset: types, formats, patterns, required, additionalProperties, items', () => {
  const s = { type: 'object', properties: {
    as_of: { type: 'string', format: 'date' }, at: { type: 'string', format: 'date-time' }, id: { type: 'string', format: 'uuid' },
    n: { type: ['integer', 'string'], pattern: '^-?[0-9]{1,18}$' }, amt: { type: ['number', 'string'], pattern: '^-?[0-9]{1,24}(\\.[0-9]{1,12})?$' },
    b: { type: ['boolean', 'string'], enum: [true, false, 'true', 'false'] }, xs: { type: 'array', items: { type: 'string' }, maxItems: 2 } },
    required: ['as_of'], additionalProperties: true };
  const ok = { as_of: '2026-02-28', at: '2026-03-31T23:30:00-04:00', id: '00000000-0000-4000-8000-000000000001', n: 5, amt: '-20.00', b: 'true', xs: ['a'], extra: 1 };
  assert.equal(validate(s, ok), null);
  const bad = [[{ as_of: '2026-02-30' }, '$.as_of'], [{ as_of: '2026-02-28', n: 1.5 }, '$.n'], [{ as_of: '2026-02-28', n: '1e3' }, '$.n'],
               [{ as_of: '2026-02-28', amt: '1,000' }, '$.amt'], [{ as_of: '2026-02-28', b: 'yes' }, '$.b'], [{ as_of: '2026-02-28', id: 'x' }, '$.id'],
               [{ as_of: '2026-02-28', xs: ['a', 'b', 'c'] }, '$.xs'], [{ as_of: '2026-02-28', xs: [1] }, '$.xs[0]'], [{}, '$.as_of'],
               [{ as_of: '2026-02-28', at: '31/03/2026' }, '$.at']];
  for (const [v, path] of bad) assert.equal((validate(s, v) || {}).path, path, JSON.stringify(v));
  assert.equal(validate({ ...s, additionalProperties: false }, ok).reason, 'additional property');
  assert.throws(() => checkSchema({ type: 'object', oneOf: [] }), SchemaError);
  assert.throws(() => checkSchema({ type: 'string', pattern: '(' }));
});

test('UT-BIND-01 binding evaluation: B1 identity, B2 digest, B3 schema range, B8 flags, B9 data class; codes', () => {
  // the database head this release serves and the next one, from the release's own range (not a literal per release)
  const head = RELEASE.supports_schema.extension[1], next = String(Number(head) + 1).padStart(4, '0');
  const env = { BNX_PROJECT_ID: 'p1', BNX_INSTANCE_UID: 'u1', BNX_CONFIG_DIGEST: 'd'.repeat(64), BNX_MODULES: '{"Canada":"YES","International":"NO","CRA":"YES"}' };
  const facts = { identity: { project_id: 'p1', instance_uid: 'u1' }, deployable_sha256: ['d'.repeat(64)],
                  schema_head: { core: '0109', extension: head }, active: { flags: { CRA: 'YES', Canada: 'YES', International: 'NO' } } };
  assert.deepEqual(evaluate(env, facts), { ok: true, failed: [], error: null });
  const cases = [
    [{ ...env, BNX_PROJECT_ID: 'p2' }, facts, ['B1'], 'BNX_BINDING_MISMATCH'],
    [{ ...env, BNX_INSTANCE_UID: undefined }, facts, ['B1'], 'BNX_BINDING_MISMATCH'],
    [{ ...env, BNX_CONFIG_DIGEST: 'e'.repeat(64) }, facts, ['B2'], 'BNX_BINDING_MISMATCH'],
    [env, { ...facts, schema_head: { core: '0109', extension: next } }, ['B3'], 'BNX_BINDING_MISMATCH'],         // newer database than this release
    [env, { ...facts, schema_head: { core: '0109', extension: '9016' } }, ['B3'], 'BNX_BINDING_MISMATCH'],       // older than N-1
    [{ ...env, BNX_MODULES: '{"Canada":"YES","International":"YES","CRA":"YES"}' }, facts, ['B8'], 'BNX_FLAG_BINDING_MISMATCH'],
    [{ ...env, BNX_MODULES: 'not json' }, facts, ['B8'], 'BNX_FLAG_BINDING_MISMATCH'],
    [{}, null, ['B1', 'B2', 'B3', 'B8'], 'BNX_BINDING_MISMATCH'],
    // B9 (9086, AT-BR-LIFE): mixed test and production resources fail closed; unset means synthetic on both sides
    [{ ...env, BNX_DATA_CLASS: 'real' }, facts, ['B9'], 'BNX_BINDING_MISMATCH'],
    [env, { ...facts, data_class: 'real' }, ['B9'], 'BNX_BINDING_MISMATCH'],
    [{ ...env, BNX_DATA_CLASS: 'owner_test' }, { ...facts, data_class: 'real' }, ['B9'], 'BNX_BINDING_MISMATCH'],
  ];
  assert.deepEqual(evaluate({ ...env, BNX_DATA_CLASS: 'real' }, { ...facts, data_class: 'real' }), { ok: true, failed: [], error: null });
  assert.deepEqual(evaluate({ ...env, BNX_DATA_CLASS: 'synthetic' }, facts), { ok: true, failed: [], error: null });
  for (const [e, f, failed, error] of cases) assert.deepEqual(evaluate(e, f), { ok: false, failed, error }, JSON.stringify(e));
});

test('UT-BIND-02 a lost connection is not a mismatch (UPG-R03-02): asked again once, never kept, its code reported; a real mismatch and a refused statement are kept 60 s', async () => {
  const head = RELEASE.supports_schema.extension[1];
  const good = { identity: { project_id: 'p1', instance_uid: 'u1' }, deployable_sha256: ['d'.repeat(64)], catalog_sha256: 'c1',
                 schema_head: { core: '0109', extension: head }, active: { flags: { CRA: 'NO' } } };
  // answers: one entry per facts query: an SQLSTATE or '' (an error without a code) to throw, or the facts to return
  const world = (answers) => {
    const w = { facts: 0, waits: [] };
    w.wait = async (ms) => { w.waits.push(ms); };
    w.env = { BNX_PROJECT_ID: 'p1', BNX_INSTANCE_UID: 'u1', BNX_CONFIG_DIGEST: 'd'.repeat(64), BNX_MODULES: '{"CRA":"NO"}', db: { one: async (role, sql) => {
      assert.equal(role, 'bnx_worker');
      if (sql.includes('wrk_catalog')) return { format: 'bnx-tools/1.0', catalog_sha256: 'c1', entries: [] };
      const a = answers[Math.min(w.facts++, answers.length - 1)];
      if (typeof a === 'string') throw Object.assign(new Error('synthetic'), a ? { code: a } : {});
      return a;
    } } };
    w.ask = (now) => bindings(w.env, now, w.wait);
    return w;
  };
  // too many connections, once: the second question is answered, the caller never sees it
  let w = world(['53300', good]);
  assert.equal((await w.ask(1000)).ok, true);
  assert.deepEqual([w.facts, w.waits.length], [2, 1]);
  // unreachable twice: this request is refused (ISO-4), the next one asks the database again and is served
  for (const code of ['53300', '08006', '57P01', '57P03', '']) {
    w = world([code, code, good]);
    const r = await w.ask(1000);
    assert.deepEqual([r.ok, r.failed, r.error, r.unreachable], [false, ['B1'], 'BNX_BINDING_MISMATCH', code || 'NO_CODE'], code);
    assert.equal(w.facts, 2, code);
    assert.equal((await w.ask(1001)).ok, true, code);
    assert.equal(w.facts, 3, code);
  }
  // not a connection failure: no second question, kept for 60 s as before
  for (const [first, unreachable] of [[{ ...good, identity: { project_id: 'p2', instance_uid: 'u1' } }, undefined], ['42883', '42883'], ['42501', '42501']]) {
    w = world([first, good]);
    const r = await w.ask(1000);
    assert.deepEqual([r.ok, r.unreachable], [false, unreachable]);
    assert.equal((await w.ask(60_999)).ok, false);
    assert.deepEqual([w.facts, w.waits.length], [1, 0]);
    assert.equal((await w.ask(61_000)).ok, true);
  }
  // a good answer is kept for ten minutes
  w = world([good]);
  await w.ask(1000); await w.ask(600_999);
  assert.equal(w.facts, 1);
});

const b64u = (b) => Buffer.from(b).toString('base64url');
function idToken(key, kid, claims = {}) {
  const now = Math.floor(Date.now() / 1000);
  const h = b64u(JSON.stringify({ alg: 'RS256', kid, typ: 'JWT' }));
  const p = b64u(JSON.stringify({ iss: 'https://accounts.google.com', aud: 'test-client', sub: 'g-x', email_verified: true, iat: now, exp: now + 600, ...claims }));
  return `${h}.${p}.${b64u(crypto.sign('RSA-SHA256', Buffer.from(`${h}.${p}`), key.privateKey))}`;
}

test('UT-JWKS-01 kid rotation without redeploy; unknown-kid refetch at most once per 60 s; max-age cache (BB-AUTH-01 rotated kid)', async () => {
  const k1 = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 }), k2 = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
  const jwk = (k, kid) => ({ ...k.publicKey.export({ format: 'jwk' }), kid, alg: 'RS256' });
  let served = { keys: [jwk(k1, 'old')] }, fetches = 0;
  const fetchFn = async () => { fetches++; return new Response(JSON.stringify(served), { headers: { 'cache-control': 'public, max-age=3600' } }); };
  const keys = jwksResolver({ fetchFn });
  const t0 = Date.now();
  assert.equal((await verifyGoogleIdToken(idToken(k1, 'old'), { jwks: keys, audience: 'test-client', now: t0 })).sub, 'g-x');
  assert.equal(fetches, 1);
  served = { keys: [jwk(k1, 'old'), jwk(k2, 'new')] };                       // Google rotates
  assert.equal((await verifyGoogleIdToken(idToken(k2, 'new'), { jwks: keys, audience: 'test-client', now: t0 + 61_000 })).sub, 'g-x');
  assert.equal(fetches, 2, 'unknown kid triggers one refetch');
  await assert.rejects(verifyGoogleIdToken(idToken(k2, 'forged-1'), { jwks: keys, audience: 'test-client', now: t0 + 62_000 }), AuthError);
  await assert.rejects(verifyGoogleIdToken(idToken(k2, 'forged-2'), { jwks: keys, audience: 'test-client', now: t0 + 63_000 }), AuthError);
  assert.equal(fetches, 2, 'a flood of unknown kids within 60 s does not refetch');
  await verifyGoogleIdToken(idToken(k1, 'old', { exp: Math.floor(t0 / 1000) + 7200 }), { jwks: keys, audience: 'test-client', now: t0 + 3_700_000 });
  assert.equal(fetches, 3, 'max-age expiry refetches');
});

function mockDb(items) {
  const calls = [];
  let claimed = false;
  return { calls, async one(role, sql, params) {
    calls.push([role, sql.replace(/^select bnx\.([a-z_]+).*$/s, '$1'), params]);
    if (sql.includes('wrk_claim')) { const r = { items: claimed ? [] : items }; claimed = true; return r; }
    if (sql.includes('wrk_queue_status')) return { generation: 1, drained_generation: 1, queued: 0 };
    if (sql.includes('wrk_promote_staged')) return 'promoted';
    if (sql.includes('wrk_defer_item')) return { status: 'deferred' };
    return null;
  } };
}

test('UT-DISPATCH-01 unknown work-item kind is deferred, never completed; known kinds by table (UA §9.1; AT-Q-02)', async () => {
  assert.deepEqual(Object.keys(KINDS).sort(), [...RELEASE.work_kinds].sort(), 'release manifest lists exactly the dispatched kinds');
  assert.equal(await handleItem(mockDb([]), { kind: 'doc.future_kind', payload: {} }), DEFER);
  const db = mockDb([{ id: 7, kind: 'doc.future_kind', payload: {} }, { id: 8, kind: 'staging.promote', payload: { staging_id: 'x' } }]);
  const kv = new Map([['bnx:hint', '1'], ['bnx:drained', '0']]);
  const env = { db, KV: { get: async (k) => kv.get(k) ?? null, put: async (k, v) => kv.set(k, String(v)) } };
  const quiet = new Date('2026-10-30T13:20:00Z').getTime();
  assert.equal(isBackstopTick(quiet), false);
  const r = await dispatch(env, quiet);
  assert.deepEqual([r.processed, r.deferred], [1, 1]);
  const fns = db.calls.map((c) => [c[1], c[2] && c[2][0]]);
  assert.deepEqual(fns.filter(([f]) => f === 'wrk_defer_item'), [['wrk_defer_item', 7]]);
  assert.deepEqual(fns.filter(([f]) => f === 'wrk_complete'), [['wrk_complete', 8]], 'the unknown item is never completed');
});

test('UT-DISPATCH-02 the recurring tick runs on backstop ticks only, with the tick instant; a failure does not stop the dispatcher (CR-07)', async () => {
  const run = async (iso, fail) => {
    const db = mockDb([]);
    const one = db.one;
    if (fail) db.one = async (role, sql, params) => { if (sql.includes('wrk_recurring_tick')) throw new Error('boom'); return one(role, sql, params); };
    const kv = new Map([['bnx:hint', '1'], ['bnx:drained', '0']]);
    const env = { db, KV: { get: async (k) => kv.get(k) ?? null, put: async (k, v) => kv.set(k, String(v)) } };
    const r = await dispatch(env, new Date(iso).getTime());
    return { r, ticks: db.calls.filter((c) => c[1] === 'wrk_recurring_tick') };
  };
  const quiet = await run('2026-10-30T13:20:00Z');
  assert.equal(quiet.ticks.length, 0, 'a hinted tick never runs the recurring tick');
  assert.equal(quiet.r.recurring, null);
  const back = await run('2026-11-01T06:02:00Z');
  assert.equal(isBackstopTick(new Date('2026-11-01T06:02:00Z').getTime()), true);
  assert.deepEqual(back.ticks.map((c) => [c[0], JSON.parse(c[2][0])]), [['bnx_worker', { now: '2026-11-01T06:02:00.000Z' }]]);
  const failed = await run('2026-11-01T06:02:00Z', true);
  assert.equal(failed.r.neon, true);
  assert.match(failed.r.recurring.error, /boom/);
});

test('UT-DISPATCH-03 the dispatch watch runs before any claim on every tick that reads the database, with the backstop flag (9086)', async () => {
  const run = async (iso, fail) => {
    const db = mockDb([]);
    const one = db.one;
    if (fail) db.one = async (role, sql, params) => { if (sql.includes('wrk_dispatch_watch')) throw new Error('boom'); return one(role, sql, params); };
    const kv = new Map([['bnx:hint', '1'], ['bnx:drained', '0']]);
    const env = { db, KV: { get: async (k) => kv.get(k) ?? null, put: async (k, v) => kv.set(k, String(v)) } };
    const r = await dispatch(env, new Date(iso).getTime());
    return { r, names: db.calls.map((c) => c[1]), watch: db.calls.filter((c) => c[1] === 'wrk_dispatch_watch') };
  };
  const quiet = await run('2026-10-30T13:20:00Z');
  assert.ok(quiet.names.indexOf('wrk_dispatch_watch') >= 0 && quiet.names.indexOf('wrk_dispatch_watch') < quiet.names.indexOf('wrk_claim'));
  assert.deepEqual(quiet.watch.map((c) => [c[0], JSON.parse(c[2][0])]), [['bnx_worker', { now: '2026-10-30T13:20:00.000Z', backstop: false }]]);
  const back = await run('2026-11-01T06:02:00Z');
  assert.deepEqual(back.watch.map((c) => JSON.parse(c[2][0]).backstop), [true]);
  const failed = await run('2026-11-01T06:02:00Z', true);
  assert.equal(failed.r.neon, true);
  assert.match(failed.r.watch.error, /boom/);
  assert.ok(failed.names.includes('wrk_claim'), 'a failed watch never blocks the work');
});

test('UT-FXFEED-01 Bank of Canada download (CR-10): opt-in, backstop only, one request built from the claimed due answer, body passed unparsed, byte limit while streaming, failures mapped, older schema (9090)', async () => {
  const rq = { series: ['FXEURCAD', 'FXUSDCAD'], start_date: '2026-02-01', end_date: '2026-02-11', expected_date: '2026-02-11',
               claim_id: '6f1d2c3b-4a59-4e8f-9b0a-1c2d3e4f5a6b' };
  assert.equal(fxFeedUrl(rq), `${FX_FEED_BASE}FXEURCAD,FXUSDCAD/json?start_date=2026-02-01&end_date=2026-02-11`);
  assert.equal(FX_FEED_BASE, 'https://www.bankofcanada.ca/valet/observations/');
  for (const bad of [{ ...rq, series: [] }, { ...rq, series: ['FXUSDCAD/../x'] }, { ...rq, series: ['fxusdcad'] }, { ...rq, start_date: '2026-2-1' },
                     { ...rq, end_date: '2026-02-11&x=1' }, { ...rq, series: Array(31).fill('FXUSDCAD') }, null]) {
    assert.throws(() => fxFeedUrl(bad), /FX_FEED_REQUEST_INVALID/);
  }
  // a database that answers due / record and keeps what it was given
  const fakeDb = (due) => {
    const calls = [];
    return { calls, async one(role, sql, params) {
      const fn = sql.replace(/^select bnx\.([a-z_]+).*$/s, '$1');
      calls.push([role, fn, params && params[0] ? JSON.parse(params[0]) : null]);
      if (fn === 'wrk_fx_feed_due') return due;
      if (fn === 'wrk_record_fx_feed') return { outcome: 'RECORDED', recorded: 1 };
      return null;
    } };
  };
  const res = (status, text, headers = {}) => ({ status, headers: new Map(Object.entries(headers)), text: async () => text });
  const now = new Date('2026-02-12T00:00:00Z').getTime();
  const fetched = [];
  const okFetch = async (url, init) => { fetched.push([url, init.method, init.redirect, init.headers.accept, !!init.signal]); return res(200, '{"observations":[]}'); };
  // not due: no request at all
  let db = fakeDb({ due: false, reason: 'UP_TO_DATE' });
  assert.deepEqual(await fxFeedTick(db, now, okFetch), { due: false, reason: 'UP_TO_DATE' });
  assert.deepEqual([fetched.length, db.calls.map((c) => c[1])], [0, ['wrk_fx_feed_due']]);
  assert.deepEqual(db.calls[0], ['bnx_worker', 'wrk_fx_feed_due', { now: '2026-02-12T00:00:00.000Z' }]);
  // due: exactly one GET, body text handed over as it came
  db = fakeDb({ due: true, reason: 'FORWARD', request: rq });
  const out = await fxFeedTick(db, now, okFetch);
  assert.equal(out.outcome, 'RECORDED');
  assert.deepEqual(fetched, [[fxFeedUrl(rq), 'GET', 'manual', 'application/json', true]]);
  // the record carries the time of recording (the tick time plus the real time elapsed), never earlier than the claim
  const recNow = (call) => { const { now: t, ...rest } = call[2]; const ms = Date.parse(t) - now; assert.ok(ms >= 0 && ms < 5000, `record time ${t}`); return rest; };
  assert.deepEqual([db.calls[1][0], db.calls[1][1], recNow(db.calls[1])], ['bnx_worker', 'wrk_record_fx_feed', { request: rq, http_status: 200, body: '{"observations":[]}' }]);
  db = fakeDb({ due: true, reason: 'FORWARD', request: rq });
  await fxFeedTick(db, now, async (u, i) => { await new Promise((r) => setTimeout(r, 120)); return okFetch(u, i); });
  assert.ok(Date.parse(db.calls[1][2].now) - now >= 100, 'a slow answer is recorded at its own time, not the tick time');
  fetched.length = 1;
  // failures: HTTP status (no body), redirect, timeout, network error, oversize (declared and actual); never a second request
  const cases = [
    [async () => res(503, 'down'), { http_status: 503 }],
    [async () => res(301, ''), { http_status: 301 }],
    [async () => { const e = new Error('t'); e.name = 'TimeoutError'; throw e; }, { error: 'TIMEOUT' }],
    [async () => { throw new TypeError('network'); }, { error: 'FETCH_FAILED' }],
    [async () => res(200, 'x', { 'content-length': String(FX_FEED_MAX_BYTES + 1) }), { http_status: 200, error: 'BODY_TOO_LARGE' }],
    [async () => res(200, 'x'.repeat(FX_FEED_MAX_BYTES + 1)), { http_status: 200, error: 'BODY_TOO_LARGE' }],
  ];
  for (const [f, want] of cases) {
    db = fakeDb({ due: true, reason: 'FORWARD', request: rq });
    await fxFeedTick(db, now, f);
    const rec = db.calls.filter((c) => c[1] === 'wrk_record_fx_feed');
    assert.equal(rec.length, 1);
    assert.deepEqual(recNow(rec[0]), { request: rq, ...want });
  }
  // the byte limit while streaming (a chunked answer declares no length; a character can take several bytes)
  const chunked = (parts) => {
    let read = 0, cancelled = false;
    const body = { getReader: () => ({ read: async () => (read < parts.length ? { done: false, value: parts[read++] } : { done: true }),
                                         cancel: async () => { cancelled = true; } }),
                   cancel: async () => { cancelled = true; } };
    return { r: { status: 200, headers: new Map(), body, text: async () => { throw new Error('text() must not be used'); } },
             state: () => [read, cancelled] };
  };
  const enc = new TextEncoder();
  const MB = 500000;
  let c = chunked([enc.encode('a'.repeat(MB)), enc.encode('b'.repeat(MB)), enc.encode('c'.repeat(MB)), enc.encode('d'.repeat(MB)),
                   enc.encode('e'), enc.encode('f'.repeat(MB))]);
  assert.equal(await readLimited(c.r, FX_FEED_MAX_BYTES), null);
  assert.deepEqual(c.state(), [5, true], 'reading stops at the first byte over the limit and the stream is cancelled');
  c = chunked([enc.encode('é'.repeat(FX_FEED_MAX_BYTES / 2))]);
  assert.equal((await readLimited(c.r, FX_FEED_MAX_BYTES)).length, FX_FEED_MAX_BYTES / 2, 'exactly the limit in bytes passes');
  c = chunked([enc.encode('é'.repeat(FX_FEED_MAX_BYTES / 2)), enc.encode('é')]);
  assert.equal(await readLimited(c.r, FX_FEED_MAX_BYTES), null, 'one two-byte character over: refused though the text is short');
  const bytes = enc.encode('{"d":"é"}');
  c = chunked([bytes.slice(0, 7), bytes.slice(7)]);         // a character split across chunks
  assert.equal(await readLimited(c.r, FX_FEED_MAX_BYTES), '{"d":"é"}');
  assert.equal(await readLimited(res(200, 'é'.repeat(FX_FEED_MAX_BYTES / 2 + 1)), FX_FEED_MAX_BYTES), null, 'a text double counts bytes too');
  for (const parts of [[enc.encode('x'.repeat(FX_FEED_MAX_BYTES + 1))], [enc.encode('é'.repeat(FX_FEED_MAX_BYTES / 2)), enc.encode('é')]]) {
    db = fakeDb({ due: true, reason: 'FORWARD', request: rq });
    await fxFeedTick(db, now, async () => chunked(parts).r);
    assert.deepEqual(recNow(db.calls.filter((x) => x[1] === 'wrk_record_fx_feed')[0]), { request: rq, http_status: 200, error: 'BODY_TOO_LARGE' });
  }
  // a refused status: the body is cancelled, never read
  c = chunked([enc.encode('down')]);
  db = fakeDb({ due: true, reason: 'FORWARD', request: rq });
  await fxFeedTick(db, now, async () => ({ ...c.r, status: 503 }));
  assert.deepEqual(c.state(), [0, true], 'a refused status: nothing read, the body cancelled');
  // a declared length over the limit: nothing read, the body cancelled
  c = chunked([enc.encode('x')]);
  db = fakeDb({ due: true, reason: 'FORWARD', request: rq });
  await fxFeedTick(db, now, async () => ({ ...c.r, headers: new Map([['content-length', String(FX_FEED_MAX_BYTES + 1)]]) }));
  assert.deepEqual(c.state(), [0, true], 'a declared oversize body: nothing read, the body cancelled');
  assert.deepEqual(recNow(db.calls.filter((x) => x[1] === 'wrk_record_fx_feed')[0]), { request: rq, http_status: 200, error: 'BODY_TOO_LARGE' });
  // a malformed due answer never reaches the network; a database failure is reported, not thrown
  db = fakeDb({ due: true, request: { ...rq, series: ['FXUSDCAD,../'] } });
  assert.match((await fxFeedTick(db, now, okFetch)).error, /FX_FEED_REQUEST_INVALID/);
  assert.equal(fetched.length, 1);
  assert.match((await fxFeedTick({ one: async () => { throw new Error('db down'); } }, now, okFetch)).error, /db down/);
  // the dispatcher: only on backstop ticks and only when the instance set BNX_FX_FEED = "on"
  const run = async (iso, flag) => {
    const d = mockDb([]);
    const one = d.one;
    d.one = async (role, sql, params) => (sql.includes('wrk_fx_feed_due') ? (d.calls.push([role, 'wrk_fx_feed_due', params]), { due: false, reason: 'UP_TO_DATE' }) : one(role, sql, params));
    const kv = new Map([['bnx:hint', '1'], ['bnx:drained', '0']]);
    const env = { db: d, KV: { get: async (k) => kv.get(k) ?? null, put: async (k, v) => kv.set(k, String(v)) }, fxFetch: okFetch };
    if (flag) env.BNX_FX_FEED = flag;
    const r = await dispatch(env, new Date(iso).getTime());
    return [r.fx, d.calls.filter((c) => c[1] === 'wrk_fx_feed_due').length];
  };
  assert.deepEqual(await run('2026-11-01T06:02:00Z'), [null, 0], 'unset: off (test environments)');
  assert.deepEqual(await run('2026-11-01T06:02:00Z', 'off'), [null, 0]);
  assert.deepEqual(await run('2026-10-30T13:20:00Z', 'on'), [null, 0], 'a hinted tick never downloads');
  assert.deepEqual(await run('2026-11-01T06:02:00Z', 'on'), [{ due: false, reason: 'UP_TO_DATE' }, 1]);
  assert.equal(fetched.length, 1);
  // this Worker on a database without 9090 (deployed first, as the release requires): the tick reports the missing function
  // and every other job of the backstop tick has run
  const d = mockDb([{ id: 9, kind: 'staging.promote', payload: { staging_id: 'x' } }]);
  const one = d.one;
  d.one = async (role, sql, params) => {
    if (sql.includes('wrk_fx_feed_due')) throw new Error('function bnx.wrk_fx_feed_due(jsonb) does not exist');
    return one(role, sql, params);
  };
  const kv = new Map([['bnx:hint', '1'], ['bnx:drained', '0']]);
  const r = await dispatch({ db: d, KV: { get: async (k) => kv.get(k) ?? null, put: async (k, v) => kv.set(k, String(v)) }, fxFetch: okFetch,
                             BNX_FX_FEED: 'on' }, new Date('2026-11-01T06:02:00Z').getTime());
  assert.match(r.fx.error, /wrk_fx_feed_due\(jsonb\) does not exist/);
  assert.equal(r.processed, 1);
  const fns = d.calls.map((x) => x[1]);
  for (const f of ['wrk_dispatch_watch', 'wrk_complete', 'wrk_queue_status', 'wrk_recurring_tick', 'wrk_backup_watch']) assert.ok(fns.includes(f), f);
  assert.equal(fetched.length, 1, 'nothing fetched');
});

test('UT-EXEC-SCHEMA-01 completion schemas per (job kind, staging kind) load and reject wrong shapes (UA §9.2; CORE-8)', async () => {
  const { EXEC_SCHEMAS, schemaFor } = await import('../../apps/worker/src/exec_schemas.js');
  for (const s of Object.values(EXEC_SCHEMAS)) checkSchema(s);
  const h = 'a'.repeat(64), id = '7f0c2a52-9b1e-4c56-8a51-3b2d9c0e1f10';
  const ok = { snapshot_id: id, artifact_sha256: h, rendered_at: '2026-11-12T04:00:00+00:00', renderer_version: 'bnx-render-1.0',
               projection_sha256: h, source_revision: 25, ownership_revision: 24, size_kib: 2, coverage: { rows: 7 }, warnings: [] };
  const s = schemaFor('REPORT_RENDER', 'render_done');
  assert.equal(validate(s, ok), null);
  assert.equal(validate(s, { ...ok, artifact_ref: 'r2:x' }).path, '$.artifact_ref');
  assert.equal(validate(s, { ...ok, size_kib: '2' }).path, '$.size_kib');
  assert.equal(validate(schemaFor('EVIDENCE_VERIFY', 'backup_recorded'), { items: [] }).path, '$.items');
  assert.equal(validate(schemaFor('BACKUP', 'backup_recorded'), { run_id: id, started_at: ok.rendered_at, ended_at: ok.rendered_at, outcome: 'FAILED',
                                                                    failure_reason: 'TOOL_MAJOR' }), null);
  assert.equal(schemaFor('INDEX_CONSUME', 'index_consumed'), null);           // 9010 contract: the database validates
});

test('UT-MCP-01 MCP tool set from the catalog: mcp channel and RC-READ/RC-DRAFT only, host-valid names, consent coverage incl. legacy scopes (AIH-2)', () => {
  const e = (name, risk, scopes, legacy = { read: false, propose: false }, channels = ['pwa', 'mcp']) => ({ name, risk_class: risk, scopes, legacy, channels,
    kind: 'query', version: '1.0.0', description: name, input_schema: { type: 'object', properties: {} }, output_schema: { type: 'object' }, mcp: { readOnlyHint: risk === 'RC-READ' } });
  const cat = { entries: [e('fin.balances.as_of', 'RC-READ', ['finance.read'], { read: true, propose: false }), e('fin.draft.create_transaction', 'RC-DRAFT', ['finance.draft'], { read: false, propose: true }),
    e('pwa.post_transaction', 'RC-POST', [], undefined, ['pwa']), e('adm.leak', 'RC-ADMIN', [], undefined, ['pwa', 'mcp']), e('sys.whoami', 'RC-READ', [], { read: true, propose: true }),
    e('handoff.status', 'RC-READ', ['handoff.read'])] };
  const tools = mcp.mcpTools(cat);
  assert.deepEqual([...tools.keys()].sort(), ['fin_balances_as_of', 'fin_draft_create_transaction', 'handoff_status', 'sys_whoami']);
  const names = (scopes) => [...tools.values()].filter((x) => mcp.covered(x, scopes)).map(mcp.toolName).sort();
  assert.deepEqual(names(['finance.read']), ['fin_balances_as_of', 'sys_whoami']);
  assert.deepEqual(names(['finance.read', 'finance.draft', 'handoff.read']), ['fin_balances_as_of', 'fin_draft_create_transaction', 'handoff_status', 'sys_whoami']);
  assert.deepEqual(names(['read']), ['fin_balances_as_of', 'sys_whoami']);                  // legacy R1 read (CROSS-02)
  assert.deepEqual(names(['propose']), ['fin_draft_create_transaction', 'sys_whoami']);      // legacy R1 propose
  assert.deepEqual(names([]), ['sys_whoami']);
  // 9082: module flags off in this instance hide the tool; no features (an older Core) hides nothing
  const slip = { ...e('tax.rp16', 'RC-READ', ['tax.read']), module_flags: ['CRA', 'CRA.slips'] };
  assert.equal(mcp.moduleOn(slip, { CRA: true, 'CRA.slips': true }), true);
  assert.equal(mcp.moduleOn(slip, { CRA: true, 'CRA.slips': false }), false);
  assert.equal(mcp.moduleOn(slip, { CRA: false, 'CRA.slips': false }), false);
  assert.equal(mcp.moduleOn(slip, undefined), true);
  assert.equal(mcp.moduleOn(e('fin.balances.as_of', 'RC-READ', []), { CRA: false }), true);
  const d = mcp.describe(tools.get('fin_balances_as_of'));
  assert.deepEqual([d.title, d.annotations.destructiveHint, d.annotations.readOnlyHint, d.annotations.idempotentHint], ['fin.balances.as_of', false, true, true]);
  assert.ok(['TR-01', 'TR-02', 'TR-03', 'TR-04', 'TR-05', 'TR-06', 'TR-07', 'TR-08', 'TR-09', 'TR-10', 'TR-11', 'TR-12', 'TR-13', 'TR-14'].every((x) => mcp.INSTRUCTIONS.includes(x)));
  assert.match(mcp.INSTRUCTIONS, /call sys_whoami first\. When the request names a person and sys_whoami names somebody else, stop/);   // BR-MEM-7
});

test('UT-OAUTH-01 metadata documents derive every URL from the instance URL (RFC 8414, RFC 9728; AIH-1)', () => {
  const env = { APP_ORIGIN: 'https://h.example/' };
  assert.equal(oauth.instanceUrl(env), 'https://h.example');
  assert.equal(oauth.instanceUrl({ ...env, BNX_PUBLIC_URL: 'https://pub.example' }), 'https://pub.example');
  const as = oauth.asMetadata(env);
  assert.deepEqual([as.issuer, as.registration_endpoint, as.code_challenge_methods_supported, as.token_endpoint_auth_methods_supported],
    ['https://h.example', 'https://h.example/oauth/register', ['S256'], ['none']]);
  assert.deepEqual(oauth.prMetadata(env, 'api'), { resource: 'https://h.example/api', authorization_servers: ['https://h.example'], scopes_supported: oauth.SCOPES,
    bearer_methods_supported: ['header'], resource_name: 'Balnexa Business API' });
  // 9080: tax.read is consentable (the screen offers its taxpayer subset); tax.propose and documents.* are not
  assert.ok(oauth.CONSENTABLE.every((s) => oauth.SCOPES.includes(s)) && oauth.CONSENTABLE.includes('tax.read')
            && !oauth.CONSENTABLE.some((s) => s === 'tax.propose' || s.startsWith('documents.')));
  assert.equal(oauth.challenge(env, true), 'Bearer resource_metadata="https://h.example/.well-known/oauth-protected-resource/mcp", scope="finance.read finance.draft reports.read tax.read handoff.read review.write offline_access", error="invalid_token"');
});

test('UT-CARD-01 confirmation card (AIH-4): the instance URL cannot break out of its JSON element; the card has no network or tool API; sealed link format', () => {
  const html = card.cardHtml('https://x.example/</script><script>alert(1)</script>');
  assert.equal((html.match(/<\/script>/g) || []).length, 2, 'only the two closing tags of the card itself');
  assert.ok(html.includes('\\u003c/script>'));
  for (const bad of [/fetch\(/, /XMLHttpRequest/, /WebSocket/, /tools\/call/, /innerHTML/, /eval\(/]) assert.doesNotMatch(html, bad);
  assert.deepEqual(card.CARD_META.ui.csp, { connectDomains: [], resourceDomains: [] });
  assert.equal(mcp.sealedLink({ APP_ORIGIN: 'https://h.example' }, { plan_id: 'p-1', plan_hash: 'a+b/c=', scope_digest: 's d' }),
    'https://h.example/app/#/confirm/p-1?h=a%2Bb%2Fc%3D&s=s%20d');
  const d = mcp.describe({ name: 'fin.draft.revise', risk_class: 'RC-DRAFT', version: '1.0.0', description: 'x', kind: 'command', input_schema: { type: 'object' },
    output_schema: { type: 'object' }, mcp: { readOnlyHint: false, ui_resource: card.CARD_URI } });
  assert.deepEqual(d._meta.ui, { resourceUri: 'ui://balnexa/cards/v1' });
});

test('UT-CF-01 production entry (M0-A): one Neon client per held role from its secret; other roles refused; env wrapped once per isolate', async () => {
  const seen = [];
  const connect = (url) => ({ query: async (sql, params) => { seen.push([url, sql, params]); return [{ r: { ok: url } }]; } });
  const env = { DB_URL_BNX_APP: 'u-app', DB_URL_BNX_AUTHN: 'u-authn', DB_URL_BNX_WORKER: 'u-worker' };
  const db = cf.makeNeonDb(env, connect);
  assert.deepEqual(await db.one('bnx_app', 'select 1 r', [1]), { ok: 'u-app' });
  assert.deepEqual(await db.one('bnx_worker', 'select 2 r'), { ok: 'u-worker' });
  await assert.rejects(db.one('bnx_migrator', 'select 3 r'), /ROLE_NOT_HELD/);
  await assert.rejects(cf.makeNeonDb({}, connect).one('bnx_app', 'select 4 r'), /DB_URL_MISSING/);
  await assert.rejects(db.one('bnx_fed_reader', 'select 5 r'), /DB_URL_MISSING/);   // only where the installer enabled EXT-FED
  assert.deepEqual(seen.map((s) => s[0]), ['u-app', 'u-worker']);
  assert.equal(cf.platformEnv(env, connect), cf.platformEnv(env, connect), 'same wrapped env for the same binding object');
});

test('UT-MCP-OUT-01 output schemas (2.8 part 3): advertised in tools/list; a conforming result is returned; a result that does not conform is refused as OUTPUT_SCHEMA_MISMATCH, path only', async () => {
  const out = { type: 'object', required: ['plan_id', 'plan_hash'], properties: { plan_id: { type: 'string', format: 'uuid' }, plan_hash: { type: 'string', pattern: '^[0-9a-f]{64}$' } }, additionalProperties: true };
  const entry = { name: 'fin.draft.create_transaction', risk_class: 'RC-DRAFT', scopes: ['finance.draft'], legacy: { read: false, propose: true }, channels: ['pwa', 'mcp'],
    kind: 'query', version: '1.0.0', description: 'x', core_function: 'bnx.q_x', input_schema: { type: 'object', properties: {} }, output_schema: out, mcp: { readOnlyHint: false } };
  checkSchema(out);
  let result;
  const logs = [];
  const env = { APP_ORIGIN: 'https://bnx.example', db: { one: async (_role, sql) => (sql.includes('q_whoami') ? { scopes: ['finance.draft'] } : result) } };
  const ctx = { cred: { kind: 'bearer', secret: 's' }, catalog: { entries: [entry] }, release: 't', gatewayKey: async (k) => k, newTrace: () => 'trace', refuseSin: async () => false };
  const call = async (method, params) => {
    const req = new Request('https://bnx.example/mcp', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }) });
    return (await (await mcp.handle(req, env, ctx)).json()).result;
  };
  const list = await call('tools/list', {});
  assert.deepEqual(list.tools[0].outputSchema, out);
  const good = { plan_id: '00000000-0000-4000-8000-000000000000', plan_hash: 'a'.repeat(64), extra: 1 };
  result = good;
  const ok = await call('tools/call', { name: 'fin_draft_create_transaction', arguments: {} });
  assert.equal(ok.isError, undefined);
  assert.deepEqual(ok.structuredContent, good);
  const orig = console.error;
  console.error = (s) => logs.push(s);
  try {
    result = { plan_id: '00000000-0000-4000-8000-000000000000', plan_hash: 'not-a-hash-value-zzz' };
    const bad = await call('tools/call', { name: 'fin_draft_create_transaction', arguments: {} });
    assert.equal(bad.isError, true);
    assert.deepEqual(bad.structuredContent, { error: 'OUTPUT_SCHEMA_MISMATCH', path: '$.plan_hash' });
    assert.ok(!JSON.stringify(bad).includes('not-a-hash'), 'the value is never returned');
    result = { plan_id: '00000000-0000-4000-8000-000000000000' };
    const miss = await call('tools/call', { name: 'fin_draft_create_transaction', arguments: {} });
    assert.deepEqual(miss.structuredContent, { error: 'OUTPUT_SCHEMA_MISMATCH', path: '$.plan_hash' });
  } finally { console.error = orig; }
  assert.equal(logs.length, 2);
  assert.ok(logs.every((l) => !l.includes('not-a-hash') && JSON.parse(l).event === 'OUTPUT_SCHEMA_MISMATCH'));
  // the generic {type: object} schema of a derived entry accepts every object result, and an array result is wrapped
  entry.output_schema = { type: 'object' };
  result = [1, 2];
  assert.deepEqual((await call('tools/call', { name: 'fin_draft_create_transaction', arguments: {} })).structuredContent, { result: [1, 2] });
});

test('UT-FED-01 federation (WP10): signed peer query answered only for a registered key with a valid signature; the view asks active peers, verifies answers and nonce, maps failures', async () => {
  const pair = () => { const k = crypto.generateKeyPairSync('ed25519'); const jwk = k.privateKey.export({ format: 'jwk' });
    return { jwk, x: jwk.x, sha: crypto.createHash('sha256').update(Buffer.from(jwk.x, 'base64url')).digest('hex'), pub: k.publicKey }; };
  const A = { ...pair(), uid: '00000000-0000-4000-8000-00000000000a' }, B = { ...pair(), uid: '00000000-0000-4000-8000-00000000000b' };
  const calls = [];
  const dbB = { async one(role, sql, params) {
    calls.push([role, sql.match(/bnx\.(\w+)/)[1]]);
    if (sql.includes('fed_peer_key')) return params[0] === A.uid ? { peer_id: 'p-a', public_key: A.x, key_sha256: A.sha } : null;
    if (sql.includes('fed_query')) { const q = JSON.parse(params[0]); assert.equal(params[1], A.sha);
      return { v: 1, instance_uid: B.uid, to: q.from, request_nonce: q.nonce, as_of: q.as_of, date_from: q.date_from, accounts: [], flows: [], legs: [] }; }
    throw new Error('unexpected ' + sql); } };
  const envB = { BNX_FED_PRIVATE_KEY: JSON.stringify(B.jwk), DB_URL_BNX_FED_READER: 'u-fed', db: dbB };
  const signA = (b) => crypto.sign(null, Buffer.from(b), crypto.createPrivateKey({ key: A.jwk, format: 'jwk' })).toString('base64url');
  const ask = (bodyObj, hdr = {}) => { const b = JSON.stringify(bodyObj);
    return fed.answer(new Request('https://b.test/fed/v1/query', { method: 'POST', body: b,
      headers: { 'x-bnx-fed-key': A.sha, 'x-bnx-fed-signature': signA(b), ...hdr } }), envB); };
  const q0 = { v: 1, from: A.uid, to: B.uid, nonce: 'n'.repeat(22), ts: new Date().toISOString(), as_of: '2026-03-31', date_from: '2026-03-01', reporting_currency: 'CAD' };
  // answering side
  assert.equal((await fed.answer(new Request('https://b.test/fed/v1/query', { method: 'POST', body: '{}' }), { db: dbB })).status, 404, 'not configured');
  let r = await ask({ ...q0, pad: 'x'.repeat(fed.MAX_REQUEST) });
  assert.equal(r.status, 413);
  r = await ask({ ...q0, from: '00000000-0000-4000-8000-0000000000ff' });
  assert.deepEqual([r.status, (await r.json()).error], [403, 'FED_PEER_UNKNOWN']);
  r = await ask(q0, { 'x-bnx-fed-key': 'f'.repeat(64) });
  assert.deepEqual([r.status, (await r.json()).error], [403, 'FED_KEY_MISMATCH']);
  calls.length = 0;
  r = await ask(q0, { 'x-bnx-fed-signature': signA('{"other":1}') });
  assert.deepEqual([r.status, (await r.json()).error], [401, 'BAD_SIGNATURE']);
  assert.ok(!calls.some((c) => c[1] === 'fed_query'), 'no query before the signature holds');
  r = await ask(q0);
  assert.equal(r.status, 200);
  const raw = Buffer.from(await r.arrayBuffer());
  assert.ok(crypto.verify(null, raw, B.pub, Buffer.from(r.headers.get('x-bnx-fed-signature'), 'base64url')), 'answer signed by B');
  assert.ok(calls.every((c) => c[0] === 'bnx_fed_reader'), 'answering side uses bnx_fed_reader only');
  // asking side
  const setup = { instance_uid: A.uid, enabled: true, public_key: A.x, key_sha256: A.sha, today: '2026-03-31', reporting_currency: 'CAD',
    peers: [{ instance_uid: B.uid, state: 'active', public_key: B.x, gateway_origin: 'https://b.test' },
            { instance_uid: '00000000-0000-4000-8000-00000000000c', state: 'active', public_key: B.x, gateway_origin: 'https://c.test' },
            { instance_uid: '00000000-0000-4000-8000-00000000000d', state: 'ended', public_key: B.x, gateway_origin: 'https://d.test' }] };
  const seen = [];
  const dbA = { async one(role, sql, params) {
    if (sql.includes('q_fed_setup')) { assert.equal(role, 'bnx_app'); return setup; }
    if (sql.includes('wrk_federation_view')) { assert.equal(role, 'bnx_worker'); return { q: JSON.parse(params[1]), peers: JSON.parse(params[2]) }; }
    if (sql.includes('q_federation_view')) return { fallback: true };
    throw new Error('unexpected ' + sql); } };
  const envA = { BNX_FED_PRIVATE_KEY: JSON.stringify(A.jwk), DB_URL_BNX_FED_READER: 'u-fed', db: dbA };
  const net = (mode) => async (url, init) => {
    seen.push(url);
    if (url.startsWith('https://c.test')) throw new TypeError('fetch failed');
    if (mode === 'disabled') return new Response('{"error":"FED_DISABLED"}', { status: 404 });
    const res = await fed.answer(new Request(url, init), envB);
    if (mode !== 'tamper') return res;
    const t = Buffer.from(await res.arrayBuffer()).toString().replace('"v":1', '"v":2');
    return new Response(t, { status: 200, headers: res.headers });
  };
  const cred = { kind: 'session', secret: 's' };
  let v = await fed.view(envA, cred, {}, net('ok'));
  assert.deepEqual(v.q, { as_of: '2026-03-31', date_from: '2026-01-01', reporting_currency: 'CAD' }, 'defaults resolved before the peers are asked');
  assert.deepEqual(v.peers.map((x) => [x.instance_uid.slice(-1), x.status]), [['b', 'ok'], ['c', 'UNREACHABLE']], 'ended peer not asked');
  assert.equal(v.peers[0].response.as_of, '2026-03-31');
  assert.deepEqual(seen.sort(), ['https://b.test/fed/v1/query', 'https://c.test/fed/v1/query']);
  v = await fed.view(envA, cred, { as_of: '2026-02-28', date_from: '2026-02-01', ledger_version: 7 }, net('tamper'));
  assert.deepEqual([v.peers[0].status, v.q.ledger_version], ['BAD_SIGNATURE', 7]);
  v = await fed.view(envA, cred, {}, net('disabled'));
  assert.deepEqual(v.peers.map((x) => x.status), ['DISABLED', 'UNREACHABLE']);
  seen.length = 0;
  v = await fed.view({ ...envA, BNX_FED_PRIVATE_KEY: JSON.stringify(B.jwk) }, cred, {}, net('ok'));
  assert.deepEqual([v, seen.length], [{ fallback: true }, 0], 'a secret that is not the installed key asks no peer');
  v = await fed.view({ db: dbA }, cred, {}, net('ok'));
  assert.deepEqual([v, seen.length], [{ fallback: true }, 0], 'without federation the view is this instance only');
});

test('UT-GH-OIDC-01 WP11: a GitHub Actions OIDC token leases only for the pinned repository, workflow and ref (BR-BKP-5)', async () => {
  const k = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
  const jwk = { ...k.publicKey.export({ format: 'jwk' }), kid: 'gh1', alg: 'RS256' };
  const pin = { issuer: 'github', repository: 'owner/ops', workflow_ref: 'owner/ops/.github/workflows/backup.yml@refs/heads/main', ref: 'refs/heads/main' };
  const tok = (claims = {}, kid = 'gh1') => {
    const now = Math.floor(Date.now() / 1000);
    const h = b64u(JSON.stringify({ alg: 'RS256', kid, typ: 'JWT' }));
    const p = b64u(JSON.stringify({ iss: GITHUB_ISSUER, aud: 'exec-aud', sub: 'repo:owner/ops:ref:refs/heads/main', repository: pin.repository,
      workflow_ref: pin.workflow_ref, ref: pin.ref, event_name: 'schedule', iat: now, nbf: now - 5, exp: now + 300, ...claims }));
    return `${h}.${p}.${b64u(crypto.sign('RSA-SHA256', Buffer.from(`${h}.${p}`), k.privateKey))}`;
  };
  const opt = { jwks: { keys: [jwk] }, audience: 'exec-aud', pin };
  const c = await verifyGithubJobToken(tok(), opt);
  assert.deepEqual([c.sub, c.email, c.azp], ['repo:owner/ops:ref:refs/heads/main', 'github-actions@balnexa.invalid', pin.workflow_ref]);
  for (const bad of [{ repository: 'fork/ops' }, { workflow_ref: 'owner/ops/.github/workflows/other.yml@refs/heads/main' }, { ref: 'refs/heads/dev' },
                     { iss: 'https://accounts.google.com' }, { aud: 'other' }, { exp: Math.floor(Date.now() / 1000) - 3600 }]) {
    await assert.rejects(verifyGithubJobToken(tok(bad), opt), AuthError, JSON.stringify(bad));
  }
  await assert.rejects(verifyGithubJobToken(tok({}, 'unknown'), opt), AuthError);
  await assert.rejects(verifyGithubJobToken(tok(), { ...opt, pin: { ...pin, issuer: undefined } }), AuthError, 'a Google pin never accepts a GitHub token');
  await assert.rejects(verifyGithubJobToken(tok({ event_name: 'push' }), { ...opt, pin: { ...pin, event_names: ['schedule', 'workflow_dispatch'] } }), AuthError);
});

test('UT-BKP-TPL-01 the backup workflow template drills one named backup on request, and its drill server lets the roles of a restore log in (BR-BKP-5, BKP-TPL-01)', () => {
  const yml = fs.readFileSync(new URL('../../deploy/backup/backup.yml', import.meta.url), 'utf8');
  assert.match(yml, /\n {2}workflow_dispatch:[^\n]*\n {4}inputs:\n {6}drill_run_id:\n/, 'a manual run takes drill_run_id');
  // the drill logs in as bnx_migrator, bnx_backup and bnx_auth, which have no password; so the port is open to the runner only
  assert.match(yml, /\n {10}POSTGRES_HOST_AUTH_METHOD: trust\b/);
  assert.match(yml, /\n {8}ports: \['127\.0\.0\.1:5432:5432'\]/);
  // the value of the input reaches the script through the environment only, never as text of the script
  const step = yml.slice(yml.indexOf('- name: Scheduled backup run'), yml.indexOf('- name: Remove the drill identity'));
  assert.match(step, /\n {10}DRILL_RUN_ID: \$\{\{ inputs\.drill_run_id \}\}/);
  const script = step.slice(step.indexOf('run: |\n') + 7).split('\n').map((l) => l.slice(10)).join('\n');
  assert.ok(!script.includes('${{'), script);
  // the step itself, with a python that only prints how it was called
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'bkp-tpl-'));
  try {
    fs.writeFileSync(path.join(dir, 'python'), '#!/bin/sh\necho "PYTHONPATH=$PYTHONPATH $*"\n', { mode: 0o755 });
    const run = (id) => spawnSync('bash', ['-e', '-c', script], { encoding: 'utf8', env: { PATH: `${dir}:${process.env.PATH}`, BNX_SCRATCH: path.join(dir, 'scratch'), DRILL_RUN_ID: id } });
    const id = '7f0c2a52-9b1e-4c56-8a51-3b2d9c0e1f10';
    const normal = run(''), drill = run(id);
    assert.deepEqual([normal.status, normal.stdout.trim()], [0, 'PYTHONPATH= tools/s4/scheduled_backup.py'], normal.stderr);
    assert.deepEqual([drill.status, drill.stdout.trim()], [0, `PYTHONPATH=apps/executor -m bnx_exec run --kind RESTORE_DRILL --item ${id}`], drill.stderr);
    for (const bad of ['latest', `${id} --kind BACKUP`, `${id}\n${id}`, id.toUpperCase(), '$(id)']) {
      const r = run(bad);
      assert.deepEqual([r.status, r.stdout.trim()], [2, 'drill_run_id is not a uuid'], bad);
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('UT-WP11-01 WP11: LATEST backup result and BACKUP_MAINT result schemas; the backup watch runs on backstop ticks only; release range', async () => {
  const { schemaFor } = await import('../../apps/worker/src/exec_schemas.js');
  const h = 'b'.repeat(64), id = '7f0c2a52-9b1e-4c56-8a51-3b2d9c0e1f10', t = '2026-12-17T08:15:00+00:00';
  const ok = { run_id: id, started_at: t, ended_at: t, local_date: '2026-12-17', tier: 'LATEST', destination: 'OFF_PROVIDER', outcome: 'VERIFIED',
    attempt: 1, object: { generation: '1AbC_def-123', remote_sha256: h }, sizes: { compressed_kib: 10, wire_kib: 40 }, dump_sha256: h,
    plaintext_sha256: h, header_sha256: h, access: { ok: true, owner_only: true, link_sharing: false, permissions: 1 },
    manifest: { format: 'bnx-backup-manifest/1', counts: { originals: 2 }, keys: ['owner-k2a', 'drill-k2a'] }, manifest_sha256: h };
  const s = schemaFor('BACKUP', 'backup_recorded');
  assert.equal(validate(s, ok), null);
  assert.equal(validate(s, { ...ok, tier: 'DAILY', retain_until: t }), null, 'the 9083 database of the release range');
  assert.equal(validate(s, { ...ok, object: { generation: '../x' } }).path, '$.object.generation');
  assert.equal(validate(s, { ...ok, access: { ok: true, owner_only: true } }).path, '$.access.link_sharing');
  assert.equal(validate(s, { ...ok, manifest: { ...ok.manifest, files: [] } }).path, '$.manifest.files');
  const m = schemaFor('BACKUP_MAINT', 'backup_recorded');
  assert.equal(validate(m, { started_at: t, ended_at: t, trash: [{ run_id: id, result: 'TRASHED' }], neon: [{ op: 'DELETED', snapshot_ref: 'br-snap-1' }] }), null);
  assert.equal(validate(m, { started_at: t, ended_at: t, trash: [{ run_id: id, result: 'DELETED' }] }).path, '$.trash[0].result');
  const watch = async (iso) => {
    const db = mockDb([]);
    const kv = new Map([['bnx:hint', '1'], ['bnx:drained', '0']]);
    const env = { db, KV: { get: async (k) => kv.get(k) ?? null, put: async (k, v) => kv.set(k, String(v)) } };
    await dispatch(env, new Date(iso).getTime());
    return db.calls.filter((c) => c[1] === 'wrk_backup_watch');
  };
  assert.equal((await watch('2026-10-30T13:20:00Z')).length, 0);
  assert.deepEqual((await watch('2026-11-01T06:02:00Z')).map((c) => JSON.parse(c[2][0])), [{ now: '2026-11-01T06:02:00.000Z' }]);
  // the range ends at the newest migration and starts one earlier (N-1); derived from db/migrations, not a literal per package
  const mig = fs.readdirSync(new URL('../../db/migrations/', import.meta.url)).filter((f) => /^9\d{3}_.*\.sql$/.test(f)).map((f) => f.slice(0, 4)).sort();
  assert.deepEqual(RELEASE.supports_schema.extension, mig.slice(-2));
});

// a nine-digit run that passes Mod 10, built at run time so no SIN-shaped value is written in the repository (guard C6)
const mod10 = (p8) => { let t = 0; for (let i = 0; i < 8; i++) { let d = Number(p8[7 - i]) * (i % 2 ? 1 : 2); t += d > 9 ? d - 9 : d; } return p8 + String((10 - (t % 10)) % 10); };
const REC = '086e0cd8-81ae-4076-95cb-589870393c43';                       // v4; its last group holds a Luhn-valid run of nine
const DRAFT = 'fin.draft.get_for_confirmation';
test('UT-SIN-RESP-01 response guard (SIN-UUID-01, R03-09): only a record reference at its declared place in a tool\'s reply is set aside; the same id in a note, a key, a list, another place or another tool is refused', () => {
  const U = REC;
  const n = mod10('04645428'), spaced = `${n.slice(0, 3)} ${n.slice(3, 6)} ${n.slice(6)}`;
  // the cause: under a key that is not an id or hash key the detector reads the run as a SIN (v1.1.3, unchanged)
  const genuine = [[DRAFT, { created_by: U }], [DRAFT, { superseded_by: U, created_by: U }], ['fin.reports.f2', { rows: [{ correction_of: null }, { correction_of: U }] }],
    ['fin.reports.f4', { accounts: [{ movements: [{ correction_of: U }] }] }], ['fin.reports.r30', { items: [{ ref: U }, { ref: U }] }]];
  for (const [tool, v] of genuine) {
    assert.ok(scanJson(v).length > 0, JSON.stringify(v));
    assert.deepEqual(scanResponse(v, tool), [], `${tool} ${JSON.stringify(v)}`);
  }
  // refused, exactly as the detector itself reads it: shape is not provenance
  const kept = {
    note: { note: `see ${U}` }, noteAlone: { note: U }, description: { items: [{ payload: { description: `Refund (${U}).` } }] }, objectKey: { [U]: 1 },
    unknownKey: { made_by: U }, list: { members: [U] }, listAtScalar: { created_by: [U] }, elsewhere: { plan: { created_by: U } }, inRow: { items: [{ created_by: U }] },
    sinLabel: { created_by: `SIN ${U}` }, nasLabel: { created_by: `NAS: ${U}` }, labelledKey: { sin: U }, labelledKey2: { social_insurance_number: U },
    textBefore: { created_by: `by ${U}` }, textAfter: { created_by: `${U} approved` }, gluedBefore: { created_by: `ref${U}` }, gluedAfter: { created_by: `${U}7` },
    twoIds: { created_by: `${U} ${U}` }, upperCase: { created_by: U.toUpperCase() }, lineBreak: { created_by: `${U}\n` }, sinBeside: { created_by: `${U} ${spaced}` },
    sinAlone: { created_by: spaced }, digitsOnly: { created_by: n }, notUuid: { created_by: U.replace(/-/g, '') }, notUuidShape: { created_by: `x${U.slice(1)}` },
  };
  for (const [k, v] of Object.entries(kept)) {
    assert.ok(scanResponse(v, DRAFT).length > 0, k);
    assert.deepEqual(scanResponse(v, DRAFT), scanJson(v), `${k}: outside a declared place the response guard is the detector itself`);
  }
  // another tool, an unknown tool and no tool at all: nothing is set aside
  for (const tool of ['fin.ledger.accounts', 'no.such.tool', '__proto__', 'constructor', undefined]) assert.deepEqual(scanResponse({ created_by: U }, tool), scanJson({ created_by: U }), String(tool));
  // a genuine reference beside a SIN: only the SIN is reported
  assert.deepEqual(scanResponse({ created_by: U, state_meaning: `Refund ${spaced}` }, DRAFT).map((h) => [h.rule, h.path]), [['R_MOD10', '$.state_meaning']]);
  // 2,000 deterministic v4 UUIDs (digits of SHA-256): every one read as a SIN under created_by by the detector is set aside there
  let hit = 0;
  for (let i = 0; i < 2000; i++) {
    const h = crypto.createHash('sha256').update(`sin-uuid-${i}`).digest('hex');
    const u = `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-8${h.slice(17, 20)}-${h.slice(20, 32)}`;
    if (scanJson({ created_by: u }).length) hit++;
    assert.deepEqual(scanResponse({ created_by: u, superseded_by: u }, DRAFT), [], u);
  }
  assert.ok(hit > 0, 'the sample holds ids the detector alone refuses');
});

test('UT-SIN-RESP-02 the declared places of record ids (R03-09): every place belongs to a tool AI hosts can call, every uuid the published output schemas name is covered, and a composed value sets aside only its id parts', () => {
  const U = REC;
  const n = mod10('04645428'), spaced = `${n.slice(0, 3)} ${n.slice(3, 6)} ${n.slice(6)}`;
  // the catalog as the migrations publish it: the last comment of each function
  const cat = new Map();
  const dir = new URL('../../db/migrations/', import.meta.url);
  for (const f of fs.readdirSync(dir).filter((x) => x.endsWith('.sql')).sort()) {
    for (const m of fs.readFileSync(new URL(f, dir), 'utf8').matchAll(/comment on function bnx\.([a-z0-9_]+)\(jsonb, jsonb\) is \$c\$(\{.*?\})\$c\$/gs)) cat.set(m[1], JSON.parse(m[2]));
  }
  const tools = new Map([...cat.values()].filter((e) => e.channels.includes('mcp')).map((e) => [e.name, e]));
  assert.ok(tools.size > 80, String(tools.size));
  assert.deepEqual(Object.keys(RECORD_REFS).filter((t) => !tools.has(t)), [], 'places of a tool AI hosts cannot call');
  const missing = [];
  const walk = (tool, sc, at, key) => {
    if (!sc || typeof sc !== 'object') return;
    if (sc.format === 'uuid' && !keyExemption(key) && !RECORD_REFS[tool]?.[at]) missing.push(`${tool} ${at}`);
    for (const [k, x] of Object.entries(sc.properties ?? {})) walk(tool, x, `${at}.${k}`, k);
    if (sc.items) walk(tool, sc.items, `${at}[]`, key);
  };
  for (const [name, e] of tools) walk(name, e.output_schema, '$', '$');
  assert.deepEqual(missing, []);
  for (const [tool, places] of Object.entries(RECORD_REFS)) {
    for (const [at, re] of Object.entries(places)) {
      assert.match(at, /^\$(?:\.[a-z][a-z0-9_]*|\[\])+$/, `${tool} ${at}`);
      assert.ok(re.source.startsWith('^(?:') && re.source.endsWith(')$'), `${tool} ${at}: anchored`);
      for (const x of [spaced, `see ${U}`, `${U} ${spaced}`, `SIN ${U}`]) assert.ok(!re.test(x), `${tool} ${at}: ${x === spaced ? 'a SIN' : 'text'} has the form`);
    }
  }
  // composed values: [tool, value at its place, accepted]
  const sha = `${'a'.repeat(30)}${n}${'b'.repeat(25)}`;   // a SHA-256 with a SIN-like run
  const row = (key, more = {}) => ({ rows: [{ key, ...more }] });
  const ok = [
    ['fin.reports.catalog', row(`income|${U}|interest`)], ['fin.reports.catalog', row(`slip|T5|${U}|MATCHED`)], ['fin.reports.catalog', row(`tagged|medical|${U}|CAD|unassigned`)],
    ['fin.reports.catalog', row(`2026-01|CAD|${U}`)], ['fin.reports.catalog', row(`all|CAD|${U}|工资 | Salary|{${U},${U}}`)], ['fin.reports.catalog', row(`${U}|${U}`)],
    ['fin.reports.catalog', row(U, { drill: { journals: [U, U], acs: [U] } })], ['fin.reports.catalog', { quality: [{ kind: 'price', ref: U }] }],
    ['fin.reports.create_snapshot', { result: row(`income|${U}|interest`) }], ['fin.reports.replay_snapshot', { result: row(`document|${U}`) }],
    ['fin.reports.drill', { drill: { journals: [U] } }], ['fin.intake.plan', { statements: [{ statement_key: `${U}:2026-01-01:2026-01-31` }] }],
    ['sys.oplog.lines', { lines: [{ line: `2026-12-31 23:30 America/Toronto | RESTORE_DRILL | PASS | backup ${U}; 1 s | ref RESTORE_DRILL:${U}` }] }],    ['fin.reports.f2', { evidence_refs: [U] }], ['fin.reports.catalog', { rows: [{ correction_of: U }] }], ['fin.receipts', { receipts: [{ journal_category: U }] }],
    ['fin.account.proposals', { proposals: [{ match_trace: { signals: [U] } }, { match_trace: { merged_by_member: U } }] }],
    ['reports.snapshot.artifact', { artifact_ref: `r2:bnx-artifacts/rpt/${U}/${'a'.repeat(64)}.html` }], ['reports.snapshot.artifact', { artifact_ref: `r2:bnx-artifacts/rpt/${U}/${sha}.html` }],
  ];
  for (const [tool, v] of ok) {
    assert.ok(scanJson(v).length > 0, `the sample is one the detector refuses: ${JSON.stringify(v)}`);
    assert.deepEqual(scanResponse(v, tool), [], `${tool} ${JSON.stringify(v)}`);
  }
  // the same ids outside their part, or text with the look of the value
  const refused = [
    ['fin.reports.catalog', row(`all|CAD|payee|${U}`)], ['fin.reports.catalog', row(`all|CAD|${U}|refund ${U}|{${U}}`)], ['fin.reports.catalog', row(`all|CAD|${U}|${spaced}|{${U}}`)],
    ['fin.reports.catalog', row(`missing|expected|T5|${U}|x`)], ['fin.reports.catalog', row(`income|${U}|SIN ${n}`)], ['fin.reports.catalog', row(`note|${U}`)],
    ['fin.reports.catalog', row('x', { source: U })], ['fin.reports.catalog', row('x', { payee: `to ${U}` })], ['fin.reports.catalog', { result: row(`income|${U}|interest`) }],
    ['fin.reports.create_snapshot', row(`income|${U}|interest`)], ['fin.reports.catalog', { 'rows[].key': `income|${U}|interest` }], ['fin.reports.catalog', { rows: { key: `income|${U}|interest` } }],
    ['fin.intake.plan', { statements: [{ statement_key: `${U}:2026-01-01:${spaced}` }] }], ['fin.intake.plan', { statements: [{ note: `${U}:2026-01-01:2026-01-31` }] }],
    ['reports.snapshot.artifact', { artifact_ref: `r2:bnx-artifacts/rpt/${U}/${n}.html` }], ['reports.snapshot.artifact', { artifact_ref: sha }], ['fin.receipts', { receipts: [{ note: U }] }],
    ['sys.oplog.lines', { lines: [{ line: `2026-12-31 23:30 America/Toronto | BACKUP | VERIFIED | see ${U} | ref BACKUP:${U}` }] }],
    ['sys.oplog.lines', { lines: [{ line: `2026-12-31 23:30 America/Toronto | BACKUP | VERIFIED | ${spaced} | ref BACKUP:${U}` }] }],
  ];
  for (const [tool, v] of refused) assert.ok(scanResponse(v, tool).length > 0, `${tool} ${JSON.stringify(v)}`);
  // positions are code points: astral characters before the holders do not shift the id parts
  assert.deepEqual(scanResponse(row(`all|CAD|${U}|\u{1F3E0}\u{1F3E0}|{${U}}`), 'fin.reports.catalog'), []);
});
