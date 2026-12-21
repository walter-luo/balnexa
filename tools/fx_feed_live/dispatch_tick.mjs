// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// CR-10 deployment-order check (tools/fx_feed_live/transition.py, review finding 9): one whole Worker tick, the real
// `dispatch` of apps/worker/src/dispatch.js with BNX_FX_FEED = "on", against a local synthetic database, with the real fetch
// to the Bank of Canada. KV is an in-memory map (hints only). Prints the tick's result and the KV after it as one JSON line.
// Run: node dispatch_tick.mjs '<pg host>' <port> <db> <tick time ISO, a backstop tick>
import pg from '../../apps/worker/node_modules/pg/lib/index.js';
import { dispatch } from '../../apps/worker/src/dispatch.js';

const [host, port, database, at] = process.argv.slice(2);
const client = new pg.Client({ host, port: Number(port), database, user: 'bnx_worker' });
await client.connect();
const kv = new Map();
const env = {
  BNX_FX_FEED: 'on',
  KV: { async get(k) { return kv.has(k) ? kv.get(k) : null; }, async put(k, v) { kv.set(k, v); } },
  db: { async one(role, sql, params) {
    if (role !== 'bnx_worker') throw new Error(`unexpected role ${role}`);
    const r = await client.query(sql, params);
    return r.rows[0] ? r.rows[0].r : null;
  } },
};
let out;
try { out = await dispatch(env, Date.parse(at)); } catch (e) { out = { thrown: String((e && e.message) || e).slice(0, 300) }; }
console.log(JSON.stringify({ at, result: out, kv: Object.fromEntries(kv) }));
await client.end();
