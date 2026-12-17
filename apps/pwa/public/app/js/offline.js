// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Owner offline store (BR-PWA-3, AT-BR-S20; WP12). One IndexedDB database on this device, for the Owner only:
//   meta     the actor it belongs to (project_id + member_id), the cached whoami and catalog, the last sync time
//   snap     the latest answer of each allowlisted query ("cached"), keyed by the query name and its arguments
//   pending  entries made while offline, sent later with their own idempotency key: pending, failed, conflict, synced
// Nothing else is stored. Postings, approvals, corrections and reports are never made offline: an entry becomes a draft or a
// note version that the server checks when it arrives (Owner decision 2026-11-12: only drafts are queued offline). The store
// is wiped at sign-out, when another actor signs in on this device, and for any session that is not the Owner's, so a member
// session leaves no ledger row on the device (AT-BR-S14).
const DB = 'bnx-offline', VERSION = 1, STORES = ['meta', 'snap', 'pending'];
const MAX_SNAPS = 60;                                       // the latest answer per key; the oldest keys go first
// queries whose latest answer is kept for the offline view (the screens Home, Accounts, Quick Entry, Activity, Review and
// Unresolved Funds read them); every other query needs the server
export const CACHED = new Set(['ledger_accounts', 'f1_balances', 'f2_transactions', 'report', 'upcoming', 'unresolved_notes',
  'review_queue', 'notifications', 'account_proposals']);
// commands an offline entry may become: a draft (never a posting) and an Unresolved Funds note version
export const QUEUEABLE = new Set(['draft_create_transaction', 'set_unresolved_note']);

let actor = null;                                           // 'project_id/member_id' of the Owner this store serves, or null

function open() {
  return new Promise((resolve, reject) => {
    let r;
    try { r = indexedDB.open(DB, VERSION); } catch (e) { reject(e); return; }
    r.onupgradeneeded = () => {
      const db = r.result;
      if (!db.objectStoreNames.contains('meta')) db.createObjectStore('meta', { keyPath: 'k' });
      if (!db.objectStoreNames.contains('snap')) db.createObjectStore('snap', { keyPath: 'k' });
      if (!db.objectStoreNames.contains('pending')) db.createObjectStore('pending', { keyPath: 'key' });
    };
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error);
    r.onblocked = () => reject(new Error('blocked'));
  });
}

async function tx(store, mode, fn) {
  const db = await open();
  try {
    return await new Promise((resolve, reject) => {
      const t = db.transaction(store, mode);
      let out;
      try { out = fn(t.objectStore(store)); } catch (e) { reject(e); return; }
      t.oncomplete = () => resolve(out && 'result' in out ? out.result : undefined);
      t.onerror = () => reject(t.error);
      t.onabort = () => reject(t.error || new Error('aborted'));
    });
  } finally { db.close(); }
}
const getMeta = async (k) => { try { const r = await tx('meta', 'readonly', (s) => s.get(k)); return r ? r.v : null; } catch { return null; } };
const setMeta = (k, v) => tx('meta', 'readwrite', (s) => s.put({ k, v }));

// ------------------------------------------------------------------------------------------------------------- actor
export const actorOf = (me) => (me && me.member_id ? `${me.project_id || '-'}/${me.member_id}` : null);
export const isOwner = (me) => !!(me && me.role === 'owner' && !me.connection_id);
export const active = () => actor !== null;

// called after every online whoami: the Owner's own store is kept; any other actor, or a session that is not the Owner's,
// wipes the device first (actor switch and member sessions expose zero rows)
export async function bind(me, catalog) {
  const want = isOwner(me) ? actorOf(me) : null;
  const had = await getMeta('actor');
  if (had !== want) await wipe();
  actor = want;
  if (!want) return;
  try {
    await setMeta('actor', want);
    await setMeta('me', me);
    if (catalog) await setMeta('catalog', catalog);
  } catch { /* storage unavailable: the app works online only */ }
}

// offline start: the cached Owner's whoami and catalog, or null (then the sign-in screen shows, saying it is offline)
export async function restore() {
  const a = await getMeta('actor'), me = await getMeta('me'), catalog = await getMeta('catalog');
  if (!a || !isOwner(me) || actorOf(me) !== a || !catalog) return null;
  actor = a;
  return { me, catalog };
}

export async function wipe() {
  actor = null;
  for (const s of STORES) { try { await tx(s, 'readwrite', (st) => st.clear()); } catch { /* storage may be unavailable */ } }
}

// ------------------------------------------------------------------------------------------------------------- cache
// a key per query and arguments; a date equal to today is stored as @today, so "today" offline finds the last sync's today
export function keyOf(name, args, today) {
  const norm = {};
  for (const k of Object.keys(args || {}).sort()) norm[k] = args[k] === today ? '@today' : args[k];
  return `${name}?${JSON.stringify(norm)}`;
}

export async function put(name, args, data, today) {
  if (!actor || !CACHED.has(name)) return;
  const at = new Date().toISOString();
  try {
    await tx('snap', 'readwrite', (s) => s.put({ k: keyOf(name, args, today), name, at, data }));
    await setMeta('synced_at', at);
    const all = (await tx('snap', 'readonly', (s) => s.getAll())) || [];
    if (all.length > MAX_SNAPS) {
      const old = all.sort((x, y) => x.at.localeCompare(y.at)).slice(0, all.length - MAX_SNAPS).map((x) => x.k);
      await tx('snap', 'readwrite', (s) => { for (const k of old) s.delete(k); });
    }
  } catch { /* a full or unavailable store only means less is shown offline */ }
}

export async function get(name, args, today) {
  if (!actor || !CACHED.has(name)) return null;
  try { return (await tx('snap', 'readonly', (s) => s.get(keyOf(name, args, today)))) || null; } catch { return null; }
}

export const syncedAt = () => (actor ? getMeta('synced_at') : Promise.resolve(null));
export async function snapCount() { try { return ((await tx('snap', 'readonly', (s) => s.getAll())) || []).length; } catch { return 0; } }

// ----------------------------------------------------------------------------------------------------------- pending
// an entry: { key, name, body, label, state, created_at, updated_at, attempts, error, result }. The idempotency key stays the
// same for the life of the entry, also after an edit: if an earlier attempt reached the server, the changed body is refused
// (IDEMPOTENCY_CONFLICT) and the entry becomes a conflict; the server version is never overwritten.
export async function addPending(name, body, key, label) {
  if (!actor || !QUEUEABLE.has(name)) throw new Error('NOT_QUEUEABLE');
  const now = new Date().toISOString();
  await tx('pending', 'readwrite', (s) => s.put({ key, name, body, label, state: 'pending', created_at: now, updated_at: now, attempts: 0, error: null, result: null }));
}

export async function listPending() {
  if (!actor) return [];
  try { return ((await tx('pending', 'readonly', (s) => s.getAll())) || []).sort((x, y) => x.created_at.localeCompare(y.created_at)); } catch { return []; }
}
export async function unsent() { return (await listPending()).filter((x) => x.state !== 'synced').length; }

export async function updatePending(key, patch) {
  const cur = await tx('pending', 'readonly', (s) => s.get(key));
  if (!cur) return null;
  const next = { ...cur, ...patch, updated_at: new Date().toISOString() };
  await tx('pending', 'readwrite', (s) => s.put(next));
  return next;
}
export const removePending = (key) => tx('pending', 'readwrite', (s) => s.delete(key));

// send every pending or failed entry once, in the order made; -> { synced, failed, conflict, left }
const CONFLICTS = new Set(['IDEMPOTENCY_CONFLICT', 'NOTE_CONFLICT']);
export async function replay(command, { only } = {}) {
  const out = { synced: 0, failed: 0, conflict: 0, left: 0 };
  for (const it of await listPending()) {
    if (only && it.key !== only) continue;
    if (it.state === 'synced' || it.state === 'conflict') continue;
    try {
      const r = await command(it.name, it.body, it.key);
      await updatePending(it.key, { state: 'synced', attempts: it.attempts + 1, error: null,
        result: { plan_id: (r && r.plan_id) || null, version: (r && r.version) || null } });
      out.synced += 1;
    } catch (e) {
      const code = (e && e.code) || 'ERROR';
      if (code === 'NETWORK') { out.left += 1; await updatePending(it.key, { attempts: it.attempts + 1 }); continue; }   // still offline
      if (code === 'UNAUTHENTICATED') { out.left += 1; break; }                                  // signed out: kept for the next sign-in
      const state = CONFLICTS.has(code) ? 'conflict' : 'failed';
      await updatePending(it.key, { state, attempts: it.attempts + 1, error: code });
      out[state] += 1;
    }
  }
  // a synced entry is kept one day so the Owner can open its draft, then removed
  const day = Date.now() - 24 * 3600 * 1000;
  for (const it of await listPending()) if (it.state === 'synced' && Date.parse(it.updated_at) < day) await removePending(it.key);
  return out;
}
