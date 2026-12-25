// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Binding checks B1/B2/B3/B8 (Amendment 03 §5.2; AE V1.2 §6), B9 (data class, WP13 9086; BR-INST-1) and the bnx-tools/1.0
// catalog cache (CORE-7).
// Run on the first request of an isolate and again at most every 10 minutes (isolate memory, never KV). A failure answers
// every route except GET /api/v1/health with 503 (fail closed, ISO-4) and is re-checked after 60 s so a corrected deploy
// recovers quickly. A lost or refused connection is not a mismatch (UPG-R03-02): the database is asked once more, the request is
// refused if that fails too, and nothing is kept, so the next request asks again.
// B7 (audience) is enforced per call by bnx.resolve_actor (9017) with the audience the Gateway sends.
import { RELEASE } from './release.js';
import { checkSchema } from './schema.js';

const OK_TTL = 10 * 60 * 1000, FAIL_TTL = 60 * 1000, RETRY_MS = 200;
const STATE = new WeakMap();                         // env -> {at, ttl, result, catalog}

function modulesOf(env) {
  const m = env.BNX_MODULES;
  if (!m) return null;
  try { return typeof m === 'string' ? JSON.parse(m) : m; } catch { return null; }
}

function sameFlags(a, b) {
  if (!a || !b) return false;
  const ka = Object.keys(a).sort(), kb = Object.keys(b).sort();
  return ka.length === kb.length && ka.every((k, i) => k === kb[i] && String(a[k]) === String(b[k]));
}

const within = (v, [lo, hi]) => typeof v === 'string' && v >= lo && v <= hi;

// pure evaluation (exported for unit tests)
export function evaluate(env, facts, release = RELEASE) {
  const failed = [];
  const id = facts && facts.identity;
  if (!env.BNX_PROJECT_ID || !env.BNX_INSTANCE_UID || !id || id.project_id !== env.BNX_PROJECT_ID || id.instance_uid !== env.BNX_INSTANCE_UID) failed.push('B1');
  if (!env.BNX_CONFIG_DIGEST || !(facts && (facts.deployable_sha256 || []).includes(env.BNX_CONFIG_DIGEST))) failed.push('B2');
  const sh = (facts && facts.schema_head) || {};
  if (!within(sh.core, release.supports_schema.core) || !within(sh.extension, release.supports_schema.extension)) failed.push('B3');
  if (!sameFlags(modulesOf(env), facts && facts.active && facts.active.flags)) failed.push('B8');
  // B9 (9086): the data class the Worker was deployed for (BNX_DATA_CLASS; synthetic when unset) equals the database's
  // (household_setting data_class; synthetic when unset): a test Worker never serves a real instance and a production Worker
  // never serves a synthetic one. Mixed test and production resources fail closed.
  if ((env.BNX_DATA_CLASS || 'synthetic') !== ((facts && facts.data_class) || 'synthetic')) failed.push('B9');
  const error = failed.some((f) => f !== 'B8') ? 'BNX_BINDING_MISMATCH' : failed.length ? 'BNX_FLAG_BINDING_MISMATCH' : null;
  return { ok: failed.length === 0, failed, error };
}

function loadCatalog(c) {
  const byRest = new Map();
  for (const e of c.entries || []) {
    if (!/^[a-z_]+\.(cmd|q)_[a-z_0-9]+$/.test(e.core_function || '')) continue;    // never trust a malformed comment
    checkSchema(e.input_schema);
    if (e.output_schema !== undefined) checkSchema(e.output_schema);                  // 2.8 part 3: enforced on every MCP result
    byRest.set(e.rest, e);
  }
  return { sha256: c.catalog_sha256, format: c.format, entries: c.entries || [], byRest, uncatalogued: c.uncatalogued || [] };
}

// No SQLSTATE (the request never reached PostgreSQL), or class 08 (connection), 53 (no connection free, out of resources),
// 57P01..57P03 (server shutting down or starting). Any other SQLSTATE is an answer of the database.
const connectionLost = (code) => !/^[0-9A-Z]{5}$/.test(code) || /^(08|53)/.test(code) || /^57P0[123]$/.test(code);
const codeOf = (e) => String((e && e.code) || 'NO_CODE');
const pause = (ms) => new Promise((done) => { setTimeout(done, ms); });

async function bindingFacts(env, wait) {
  const ask = () => env.db.one('bnx_worker', 'select bnx.wrk_binding_facts() r', []);
  try { return await ask(); } catch (e) {
    if (!connectionLost(codeOf(e))) throw e;
    await wait(RETRY_MS);
    return ask();
  }
}

// returns {ok, failed, error, catalog}, and unreachable = the error code when the database did not answer; never throws for a
// database error (fails closed with B1)
export async function bindings(env, now = Date.now(), wait = pause) {
  const s = STATE.get(env);
  if (s && now - s.at < s.ttl) return s.result;
  let result;
  try {
    const facts = await bindingFacts(env, wait);
    result = evaluate(env, facts);
    let catalog = s && s.catalog;
    if (!catalog || catalog.sha256 !== facts.catalog_sha256) catalog = loadCatalog(await env.db.one('bnx_worker', 'select bnx.wrk_catalog() r', []));
    result.catalog = catalog;
    result.schema_head = facts.schema_head;
  } catch (e) {
    result = { ok: false, failed: ['B1'], error: 'BNX_BINDING_MISMATCH', unreachable: codeOf(e) };
    if (connectionLost(result.unreachable)) return result;          // not kept; a catalog read earlier stays with the last good state
  }
  STATE.set(env, { at: now, ttl: result.ok ? OK_TTL : FAIL_TTL, result, catalog: result.catalog });
  return result;
}

export function resetBindings(env) { STATE.delete(env); }
