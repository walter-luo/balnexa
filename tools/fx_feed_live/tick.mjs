// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// CR-10 live qualification (tools/fx_feed_live/check.py): the Worker's own fxFeedTick (apps/worker/src/dispatch.js), with
// the real fetch to the Bank of Canada Valet API, against a local synthetic database at schema 9090. Ticks until nothing is
// due and prints one JSON line per tick: the tick's result and what the Bank answered (status, headers, byte count and
// SHA-256 of the body, top-level keys, seriesDetail units). Run: node tick.mjs '<pg host>' <port> <db> [max ticks]
import { createHash } from 'node:crypto';
import pg from '../../apps/worker/node_modules/pg/lib/index.js';
import { fxFeedTick } from '../../apps/worker/src/dispatch.js';

const [host, port, database, maxTicks = '40'] = process.argv.slice(2);
const client = new pg.Client({ host, port: Number(port), database, user: 'bnx_worker' });
await client.connect();
const db = { async one(role, sql, params) {
  if (role !== 'bnx_worker') throw new Error(`unexpected role ${role}`);
  const r = await client.query(sql, params);
  return r.rows[0] ? r.rows[0].r : null;
} };
let seen = null;
const observedFetch = async (url, init) => {
  const res = await fetch(url, init);
  const buf = new Uint8Array(await res.clone().arrayBuffer());
  let keys = null, units = null, observations = null;
  try {
    const j = JSON.parse(new TextDecoder().decode(buf));
    keys = Object.keys(j).sort();
    units = Object.fromEntries(Object.entries(j.seriesDetail || {}).map(([k, v]) => [k, v && v.metadata && v.metadata.unit]));
    observations = Array.isArray(j.observations) ? j.observations.length : null;
  } catch { /* the database judges it */ }
  seen = { url, status: res.status, headers: Object.fromEntries([...res.headers].filter(([k]) =>
             ['content-type', 'content-length', 'transfer-encoding', 'cache-control', 'date', 'last-modified'].includes(k))),
           bytes: buf.byteLength, sha256: createHash('sha256').update(buf).digest('hex'), keys, units, observations };
  return res;
};
for (let i = 0; i < Number(maxTicks); i++) {
  seen = null;
  const out = await fxFeedTick(db, Date.now(), observedFetch);
  console.log(JSON.stringify({ tick: i + 1, at: new Date().toISOString(), result: out, bank: seen }));
  if (!out || out.due !== true) break;
}
await client.end();
