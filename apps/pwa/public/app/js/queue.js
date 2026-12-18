// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Legacy offline draft queue of V1 (CORE-9 phase 2.5; IndexedDB 'bnx-queue'). From WP12 the Owner's offline entries live in
// offline.js and nothing is added here any more. A device upgraded from V1 may still hold drafts queued before the upgrade:
// they are sent once more under the signed-in session with their own idempotency key (a replay is safe), and the store is
// then removed. It is also removed at sign-out, so it never outlives a session.
const DB = 'bnx-queue', STORE = 'drafts';

function open() {
  return new Promise((resolve, reject) => {
    const r = indexedDB.open(DB, 1);
    r.onupgradeneeded = () => r.result.createObjectStore(STORE, { keyPath: 'key' });
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error);
  });
}

async function tx(mode, fn) {
  const db = await open();
  try {
    return await new Promise((resolve, reject) => {
      const t = db.transaction(STORE, mode);
      const out = fn(t.objectStore(STORE));
      t.oncomplete = () => resolve(out && 'result' in out ? out.result : undefined);
      t.onerror = () => reject(t.error);
    });
  } finally { db.close(); }
}

export async function list() {
  try { return (await tx('readonly', (s) => s.getAll())) || []; } catch { return []; }
}

export async function count() { return (await list()).length; }

// the whole store is deleted (not only emptied)
export function drop() {
  return new Promise((resolve) => {
    try {
      const r = indexedDB.deleteDatabase(DB);
      r.onsuccess = r.onerror = r.onblocked = () => resolve();
    } catch { resolve(); }
  });
}

async function remove(key) { await tx('readwrite', (s) => s.delete(key)); }

// send every queued draft once; -> { sent: [plan ids], refused: [codes], left: n }
export async function replay(command) {
  const out = { sent: [], refused: [], left: 0 };
  for (const it of await list()) {
    try {
      const r = await command(it.name, it.body, it.key);
      out.sent.push(r && r.plan_id);
      await remove(it.key);
    } catch (e) {
      if (e && e.code === 'NETWORK') { out.left += 1; continue; }     // still offline: keep it
      out.refused.push((e && e.code) || 'ERROR');
      await remove(it.key);                                           // the server decided; a retry cannot change that
    }
  }
  return out;
}
