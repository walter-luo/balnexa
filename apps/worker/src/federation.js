// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Federation between Balnexa instances of one family (WP10; BR-INST-2; 9081). Thin transport: who may ask, what is answered
// and how the view is built are decided in PostgreSQL (bnx.fed_peer_key, bnx.fed_query, bnx.wrk_federation_view).
//
// Answering side, POST /fed/v1/query: a body of at most 16 KiB, header x-bnx-fed-key (SHA-256 hex of the asking instance's
// public key) and x-bnx-fed-signature (base64url Ed25519 signature of the raw body). The gateway looks the peer up
// (bnx.fed_peer_key, role bnx_fed_reader), verifies the signature with the key the Owner registered, calls bnx.fed_query and
// signs its answer (header x-bnx-fed-signature over the raw answer).
// Asking side, the federated view: bnx.q_fed_setup (Owner only) names the active peers and their keys; each peer is asked once
// (5 s, no redirects), its answer is verified with its registered key and must echo the request nonce; the verified answers go
// to bnx.wrk_federation_view (role bnx_worker), which validates them again and builds the view.
// Configuration: the secret BNX_FED_PRIVATE_KEY (JWK, OKP/Ed25519 with d) and DB_URL_BNX_FED_READER (the installer turns the
// role LOGIN when it enables EXT-FED). Without both, /fed/v1/query answers 404 FED_DISABLED and the view is this instance only
// (peers NOT_FETCHED, through bnx.q_federation_view).
import { json } from './http.js';

export const MAX_REQUEST = 16 * 1024;
export const MAX_ANSWER = 2 * 1024 * 1024;
export const TIMEOUT_MS = 5000;
const HEX64 = /^[0-9a-f]{64}$/;
const SIG = /^[A-Za-z0-9_-]{86}$/;
const ALG = { name: 'Ed25519' };

const b64u = (b) => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
function unb64u(s) {
  const t = atob(String(s).replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (String(s).length % 4)) % 4));
  return Uint8Array.from(t, (c) => c.charCodeAt(0));
}

const KEYS = new WeakMap();
// this instance's signing key from the secret, imported once per env (isolate); null when federation is not configured
export async function ownKey(env) {
  if (!env.BNX_FED_PRIVATE_KEY) return null;
  if (!KEYS.has(env)) {
    KEYS.set(env, (async () => {
      const jwk = typeof env.BNX_FED_PRIVATE_KEY === 'string' ? JSON.parse(env.BNX_FED_PRIVATE_KEY) : env.BNX_FED_PRIVATE_KEY;
      if (jwk.kty !== 'OKP' || jwk.crv !== 'Ed25519' || !jwk.d || !jwk.x) throw new Error('BNX_FED_PRIVATE_KEY is not an Ed25519 JWK');
      const key = await crypto.subtle.importKey('jwk', { kty: 'OKP', crv: 'Ed25519', d: jwk.d, x: jwk.x }, ALG, false, ['sign']);
      return { key, x: jwk.x };
    })());
  }
  return KEYS.get(env);
}

export const configured = (env) => !!(env.BNX_FED_PRIVATE_KEY && env.DB_URL_BNX_FED_READER);

async function sign(own, bytes) {
  return b64u(await crypto.subtle.sign(ALG, own.key, bytes));
}

async function verify(publicKey, sig, bytes) {
  try {
    if (!SIG.test(String(sig || ''))) return false;
    const k = await crypto.subtle.importKey('raw', unb64u(publicKey), ALG, false, ['verify']);
    return await crypto.subtle.verify(ALG, k, unb64u(sig), bytes);
  } catch { return false; }
}

const fail = (status, error) => json(status, { error });

// POST /fed/v1/query: answer a peer instance
export async function answer(req, env) {
  if (!configured(env)) return fail(404, 'FED_DISABLED');
  const len = Number(req.headers.get('content-length') || 0);
  if (len > MAX_REQUEST) return fail(413, 'TOO_LARGE');
  const raw = new Uint8Array(await req.arrayBuffer());
  if (raw.length > MAX_REQUEST) return fail(413, 'TOO_LARGE');
  const keyHdr = req.headers.get('x-bnx-fed-key') || '';
  const sigHdr = req.headers.get('x-bnx-fed-signature') || '';
  if (!HEX64.test(keyHdr) || !SIG.test(sigHdr)) return fail(401, 'BAD_SIGNATURE');
  let q;
  try { q = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(raw)); } catch { return fail(422, 'VALIDATION_FAILED'); }
  if (!q || typeof q !== 'object' || Array.isArray(q) || typeof q.from !== 'string') return fail(422, 'VALIDATION_FAILED');
  const pk = await env.db.one('bnx_fed_reader', 'select bnx.fed_peer_key($1) r', [q.from]);
  if (!pk) return fail(403, 'FED_PEER_UNKNOWN');
  if (pk.key_sha256 !== keyHdr) return fail(403, 'FED_KEY_MISMATCH');
  if (!(await verify(pk.public_key, sigHdr, raw))) return fail(401, 'BAD_SIGNATURE');
  const r = await env.db.one('bnx_fed_reader', 'select bnx.fed_query($1::jsonb, $2) r', [new TextDecoder().decode(raw), keyHdr]);
  const own = await ownKey(env);
  const out = new TextEncoder().encode(JSON.stringify(r));
  return new Response(out, { status: 200, headers: { 'content-type': 'application/json', 'cache-control': 'no-store',
    'x-bnx-fed-signature': await sign(own, out) } });
}

// one peer, asked and verified; the status words are the ones bnx.federation_view accepts
async function askPeer(peer, setup, own, q, fetchImpl) {
  const nonce = b64u(crypto.getRandomValues(new Uint8Array(16)));
  const req = { v: 1, from: setup.instance_uid, to: peer.instance_uid, nonce, ts: new Date().toISOString(), ...q };
  const body = new TextEncoder().encode(JSON.stringify(req));
  const ac = new AbortController();
  const timer = setTimeout(() => ac.abort(), TIMEOUT_MS);
  let res, raw;
  try {
    res = await fetchImpl(`${peer.gateway_origin}/fed/v1/query`, { method: 'POST', body, redirect: 'error', signal: ac.signal,
      headers: { 'content-type': 'application/json', 'x-bnx-fed-key': setup.key_sha256, 'x-bnx-fed-signature': await sign(own, body) } });
    raw = new Uint8Array(await res.arrayBuffer());
  } catch {
    return { instance_uid: peer.instance_uid, status: 'UNREACHABLE' };
  } finally { clearTimeout(timer); }
  if (res.status !== 200) {
    let err = null;
    try { err = JSON.parse(new TextDecoder().decode(raw.slice(0, 512))).error; } catch { /* not ours */ }
    const e = typeof err === 'string' && /^[A-Z][A-Z_]{1,40}$/.test(err) ? err : null;
    if (res.status >= 500 || !e) return { instance_uid: peer.instance_uid, status: 'UNREACHABLE' };
    return { instance_uid: peer.instance_uid, status: e === 'FED_DISABLED' ? 'DISABLED' : e === 'BAD_SIGNATURE' ? 'BAD_SIGNATURE' : 'REFUSED', error: e };
  }
  if (raw.length > MAX_ANSWER || !(await verify(peer.public_key, res.headers.get('x-bnx-fed-signature'), raw))) {
    return { instance_uid: peer.instance_uid, status: 'BAD_SIGNATURE', error: 'BAD_SIGNATURE' };
  }
  let r;
  try { r = JSON.parse(new TextDecoder().decode(raw)); } catch { return { instance_uid: peer.instance_uid, status: 'BAD_SIGNATURE', error: 'BAD_SIGNATURE' }; }
  if (!r || r.request_nonce !== nonce) return { instance_uid: peer.instance_uid, status: 'BAD_SIGNATURE', error: 'NONCE_MISMATCH' };
  return { instance_uid: peer.instance_uid, status: 'ok', response: r };
}

// the federated view for the PWA (POST /api/v1/queries/federation_view); cred and bd as the generic route validated them
export async function view(env, cred, bd, fetchImpl = globalThis.fetch) {
  const setup = await env.db.one('bnx_app', 'select bnx.q_fed_setup($1::jsonb, $2::jsonb) r', [JSON.stringify(cred), '{}']);
  const own = configured(env) ? await ownKey(env) : null;
  if (!own || !setup.enabled || own.x !== setup.public_key) {
    if (own && setup.enabled) console.log('fed_key_mismatch');      // the secret and the installed public key differ: peers not asked
    return env.db.one('bnx_app', 'select bnx.q_federation_view($1::jsonb, $2::jsonb) r', [JSON.stringify(cred), JSON.stringify(bd)]);
  }
  const asOf = bd.as_of ?? setup.today;
  const q = { as_of: asOf, date_from: bd.date_from ?? `${String(asOf).slice(0, 4)}-01-01`,
              reporting_currency: bd.reporting_currency ?? setup.reporting_currency };
  const active = (setup.peers || []).filter((p) => p.state === 'active');
  const peers = await Promise.all(active.map((p) => askPeer(p, setup, own, q, fetchImpl)));
  const vq = { ...q, ...(bd.ledger_version !== undefined ? { ledger_version: bd.ledger_version } : {}) };
  return env.db.one('bnx_worker', 'select bnx.wrk_federation_view($1::jsonb, $2::jsonb, $3::jsonb) r',
    [JSON.stringify(cred), JSON.stringify(vq), JSON.stringify(peers)]);
}
