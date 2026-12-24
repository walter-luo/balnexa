// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// The three generic renderers of the PWA (CORE-9): a form from a catalog entry's input_schema, a table for any list of
// records (filter, sort, CSV export), and a detail view for any record. Every task in the closed menu that has no daily
// screen of its own is served by these three, so no menu entry is a dead end (OR-U-01, "smallest reusable UI").
import { t, label, labelKnown, fmtTime, isTimestamp, value, code, localize, current } from './i18n.js';
import { TECH } from './reports.js';

export function h(tag, attrs = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === null || v === undefined || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'text') el.textContent = v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const c of kids.flat(Infinity)) if (c !== null && c !== undefined && c !== false) el.append(c instanceof Node ? c : String(c));
  return el;
}

let seq = 0;
const uid = (p) => `${p}-${++seq}`;
const isObj = (v) => v && typeof v === 'object' && !Array.isArray(v);
const scalar = (v) => v === null || ['string', 'number', 'boolean'].includes(typeof v);

// ---------------------------------------------------------------------------------------------------------------- form
// options: { ledger } = q_ledger_accounts result, used to offer account and category pickers for the matching fields
const AC_FIELDS = /(^|_)account_currency_id$/;
const LA_FIELDS = /ledger_account_id$/;

// one language at a time (Owner 2026-12-21): a category is named in the chosen language only
const catLabel = (c) => (current() === 'zh' ? (c.name_zh || c.name_en) : (c.name_en || c.name_zh));
// a category named by the household in the other language only is the household's own text (data)
const catOwn = (c) => !(current() === 'zh' ? c.name_zh : c.name_en);

// Provenance (PR #98 review P1-2): what a value is comes from where it sits (its column, its schema), never from its content.
// A system code is shown in the chosen language; a code the catalog does not name shows the localized marker and keeps the
// raw code beside it as data. Everything else (names, notes, amounts, ids, dates) is the household's data, shown as stored
// and marked class "data" (the one-language test, AT-UI-03, reads every other text as screen text).
export const dataNode = (v, attrs = {}) => h('span', { ...attrs, class: attrs.class ? `data ${attrs.class}` : 'data' }, v);
// a field name: in the chosen language, or the localized marker with the raw name kept as data (like an unnamed code)
export function labelNode(name) {
  return labelKnown(name) ? label(name) : h('span', { class: 'unknown' }, label(name), ' ', h('code', { class: 'data' }, String(name)));
}
export function codeNode(v, opts = {}) {
  const c = code(v, opts);
  return c.known ? h('span', { class: 'code-v' }, c.text) : h('span', { class: 'code-v unknown' }, c.text, ' ', h('code', { class: 'data' }, String(v)));
}

function fieldFor(name, sch, opts) {
  const id = uid('f'), types = [].concat(sch.type || []);
  const df = `${opts.fn}.${name}`;                       // the field rule (BR-PWA-6, fields.js)
  let input;
  if (AC_FIELDS.test(name) && opts.ledger) {
    input = h('select', { id, name, 'data-field': df }, h('option', { value: '' }, '—'),
      opts.ledger.accounts.map((a) => h('option', { value: a.account_currency_id, class: 'data' }, `${a.label} · ${a.currency}`)));
  } else if (LA_FIELDS.test(name) && opts.ledger) {
    input = h('select', { id, name, 'data-field': df }, h('option', { value: '' }, '—'),
      opts.ledger.accounts.map((a) => h('option', { value: a.ledger_account_id, class: 'data' }, `${a.label} · ${a.currency}`)),
      opts.ledger.categories.map((c) => h('option', { value: c.ledger_account_id, class: catOwn(c) ? 'data' : null }, `${catLabel(c)} · ${c.currency}`)));
  } else if (Array.isArray(sch.enum) && sch.enum.every((x) => typeof x === 'boolean' || x === 'true' || x === 'false')) {
    input = h('select', { id, name, 'data-field': df }, h('option', { value: '' }, '—'), h('option', { value: 'true' }, String(value(true))), h('option', { value: 'false' }, String(value(false))));
  } else if (Array.isArray(sch.enum)) {
    // a schema enum is a system code; one the catalog does not name says so (and keeps the code), AT-UI-04 keeps it from happening
    input = h('select', { id, name, 'data-field': df }, h('option', { value: '' }, '—'), sch.enum.map((x) => {
      const c = code(x);
      return h('option', { value: String(x), class: c.known ? null : 'unknown' }, c.known ? c.text : `${c.text} (${x})`);
    }));
  } else if (types.includes('array') || types.includes('object')) {
    input = h('textarea', { id, name, rows: 3, 'data-json': '1', spellcheck: 'false', 'data-field': df });
  } else {
    const type = sch.format === 'date' ? 'date' : sch.format === 'date-time' ? 'datetime-local' : 'text';
    input = h('input', { id, name, type, autocomplete: 'off', 'data-field': df });
  }
  return h('div', { class: 'field' }, h('label', { for: id }, labelNode(name)), input);
}

function readValue(el, sch) {
  const raw = el.value.trim();
  if (raw === '') return undefined;
  if (el.type === 'datetime-local') return new Date(raw).toISOString();
  if (el.dataset.json || ((raw.startsWith('[') || raw.startsWith('{')) && !sch.format)) {
    try { return JSON.parse(raw); } catch { if (el.dataset.json) return raw.split(',').map((s) => s.trim()).filter(Boolean); }
  }
  if (raw === 'true' || raw === 'false') return [].concat(sch.type || []).includes('boolean') || Array.isArray(sch.enum) ? raw === 'true' : raw;
  return raw;
}

export function renderForm(entry, opts = {}) {
  const props = (entry.input_schema && entry.input_schema.properties) || {};
  const names = Object.keys(props).sort();
  const rawId = uid('raw');
  opts = { ...opts, fn: String(entry.core_function || entry.name).replace(/^bnx\./, '') };
  const form = h('form', { class: 'task-form', novalidate: true },
    names.map((n) => fieldFor(n, props[n], opts)),
    h('details', {}, h('summary', {}, t('task.raw')),
      h('div', { class: 'field' }, h('label', { for: rawId }, t('task.raw')),
        h('textarea', { id: rawId, name: '__raw', rows: 4, spellcheck: 'false', 'aria-describedby': `${rawId}-hint`, 'data-field': 'ui.raw_json' }),
        h('p', { id: `${rawId}-hint`, class: 'hint' }, t('task.raw_hint')))),
    h('button', { type: 'submit', class: 'primary' }, opts.submitLabel || t('task.run')));
  form.values = () => {
    const raw = form.elements.__raw.value.trim();
    if (raw) return JSON.parse(raw);
    const out = {};
    for (const n of names) { const v = readValue(form.elements[n], props[n]); if (v !== undefined) out[n] = v; }
    return out;
  };
  return form;
}

// --------------------------------------------------------------------------------------------------------------- table
const show = (v) => (v === null || v === undefined ? '' : scalar(v) ? String(v)
  : Array.isArray(v) ? `[${v.length}]` : JSON.stringify(v));
const STATUS_COLS = /(^|_)(status|state)$/;
// columns whose values are codes from a closed list: shown in the chosen language when the catalog names the code
const CODE_COLS = /(^|_)(status|state|kind|type|types|role|direction|mode|verdict|outcome|phase|quality|certainty|classification|action|decision|regime|cadence|class|severity|result|channel|handling|basis|tag|visibility|scope|provider|method|purpose|policy|enabled|active|held|hold|corrected|posted|partial|explained|clean|grantable|fetched|excludes)$/;
// R21 (ISS-20261125-034): on screen a timestamp is in the viewer's time zone with the zone named; CSV keeps the stored value
const isCode = (v, c) => c && scalar(v) && v !== null && typeof v !== 'number' && !/^-?\d+(\.\d+)?$/.test(String(v)) && CODE_COLS.test(c);
const disp = (v, c) => (isTimestamp(v) ? fmtTime(v)
  : typeof v === 'boolean' ? show(value(v))
    : isCode(v, c) ? show(value(v, { words: STATUS_COLS.test(c) })) : show(v));
// the node a cell or a detail value shows: a system code, a yes/no, or the household's data
function cell(v, c) {
  if (v === null || v === undefined) return '';
  if (typeof v === 'boolean') return h('span', { class: 'code-v' }, value(v));
  if (isTimestamp(v)) return dataNode(fmtTime(v), { title: v });
  if (isCode(v, c)) return codeNode(v, { words: STATUS_COLS.test(c) });
  return dataNode(show(v));
}
// a list of codes (hold reasons, kinds, scopes ...) is named by its key; any other list is data
const CODE_LISTS = /(^|_)(types|kinds|statuses|states|reasons|codes|scopes|roles|modes|actions|classes|channels|providers|methods|purposes|policies|flags|tags)$/;

export function csv(rows, cols) {
  // RFC 4180 quoting; a cell starting with = + - @ tab or CR is prefixed with ' so that a spreadsheet never runs it as a formula,
  // except plain signed numbers (amounts) which stay numeric
  const cell = (v) => {
    let s = show(v);
    if (/^[=+\-@\t\r]/.test(s) && !/^[+-]?\d+(\.\d+)?$/.test(s)) s = `'${s}`;
    return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  return [cols.join(','), ...rows.map((r) => cols.map((c) => cell(r[c])).join(','))].join('\r\n') + '\r\n';
}

// lean (reports): identifiers, hashes, nested records and empty columns are left out until "all columns" is pressed; the CSV has them always
export function renderTable(raw, { caption, name = 'export', onRow, lean = false } = {}) {
  const rows = raw.map(localize);                        // one language: a name in both languages shows the chosen one
  const back = new Map(rows.map((r, i) => [r, raw[i]]));
  const cols = [];
  for (const r of rows.slice(0, 200)) for (const [k, v] of Object.entries(r)) if (!cols.includes(k) && (scalar(v) || v === undefined)) cols.push(k);
  for (const r of rows.slice(0, 50)) for (const [k, v] of Object.entries(r)) if (!cols.includes(k) && !scalar(v)) cols.push(k);
  const every = cols, useful = lean ? cols.filter((c) => !TECH.test(c) && rows.some((r) => scalar(r[c]) && r[c] !== null && r[c] !== undefined && r[c] !== '')) : cols;
  let shown = useful.length ? useful : cols;
  let view = rows, sortCol = null, dir = 1;
  const tbody = h('tbody'), count = h('p', { class: 'hint', 'aria-live': 'polite' });
  const fid = uid('filter');
  const filter = h('input', { id: fid, type: 'search', oninput: () => draw(), 'data-field': 'ui.filter', 'aria-label': t('table.filter') });
  const heads = () => h('tr', {}, shown.map((c) => {
    const btn = h('button', { type: 'button', class: 'sort', onclick: () => { dir = sortCol === c ? -dir : 1; sortCol = c; draw(); } }, labelNode(c));
    return h('th', { scope: 'col', 'aria-sort': 'none', 'data-col': c }, btn);
  }));
  const thead = h('thead', {}, heads());
  function draw() {
    const q = filter.value.trim().toLowerCase();
    // the filter matches what the cell shows (local time) and what is stored (PR #80 review)
    view = rows.filter((r) => !q || cols.some((c) => show(r[c]).toLowerCase().includes(q) || disp(r[c], c).toLowerCase().includes(q)));
    if (sortCol) view = [...view].sort((a, b) => show(a[sortCol]).localeCompare(show(b[sortCol]), undefined, { numeric: true }) * dir);
    for (const th of thead.querySelectorAll('th')) th.setAttribute('aria-sort', th.dataset.col === sortCol ? (dir > 0 ? 'ascending' : 'descending') : 'none');
    tbody.replaceChildren(...view.map((r) => h('tr', onRow ? { tabindex: '0', class: 'clickable', onclick: () => onRow(back.get(r)), onkeydown: (e) => { if (e.key === 'Enter') onRow(back.get(r)); } } : {},
      shown.map((c) => {
        const v = r[c], s = show(v);
        const cls = (typeof v === 'number' || /^-?\d+(\.\d+)?$/.test(s)) ? 'n' : STATUS_COLS.test(c) ? `st st-${s}` : null;
        return h('td', { class: cls, 'data-label': label(c), title: isTimestamp(v) ? v : null }, cell(v, c));
      }))));
    count.textContent = t('table.rows', { n: view.length });
  }
  const exportCsv = () => {
    const blob = new Blob(['﻿', csv(view, every)], { type: 'text/csv;charset=utf-8' });
    const a = h('a', { href: URL.createObjectURL(blob), download: `${name}.csv` });
    document.body.append(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  };
  draw();
  if (!rows.length) return h('p', { class: 'empty' }, t('table.empty'));
  return h('div', { class: 'table' },
    h('div', { class: 'table-tools' }, h('label', { for: fid }, t('table.filter')), filter,
      h('button', { type: 'button', onclick: exportCsv }, t('table.csv')),
      shown.length < every.length ? h('button', { type: 'button', class: 'all-cols', onclick: (e) => { shown = every; thead.replaceChildren(heads()); draw(); e.target.remove(); } }, t('table.all_columns')) : ''),
    count,
    h('div', { class: 'scroll', tabindex: '0', role: 'region', 'aria-label': caption || label(name) },
      h('table', {}, caption ? h('caption', {}, caption) : null, thead, tbody)));
}

// -------------------------------------------------------------------------------------------------------------- detail
export function renderDetail(obj, { name = 'result', depth = 0, lean = false } = {}) {
  if (scalar(obj)) return h('p', {}, cell(obj, name));
  if (Array.isArray(obj)) {
    if (obj.length && obj.every(isObj)) return renderTable(obj, { caption: label(name), name, lean });
    if (!obj.length) return h('p', {}, t('table.empty'));
    // scalars of a code list are codes; of any other list, data (a person's text that happens to equal a code stays as typed)
    const each = obj.map((x) => (scalar(x) && x !== null && typeof x !== 'number' && CODE_LISTS.test(name) ? codeNode(x)
      : isObj(x) || Array.isArray(x) ? renderDetail(x, { name, depth: depth + 1, lean }) : cell(x, null)));
    return h('p', {}, each.flatMap((n, i) => (i ? [', ', n] : [n])));
  }
  if (depth > 20) return h('pre', { class: 'mono block data' }, JSON.stringify(obj, null, 1));   // never reached by real results
  const dl = h('dl', { class: depth ? 'detail nested' : 'detail' }), tech = {};
  for (const [k, v] of Object.entries(localize(obj))) {
    if (lean && !depth && TECH.test(k)) { tech[k] = v; continue; }
    if (typeof v === 'string' && !isCode(v, k) && (v.length > 160 || v.includes('\n'))) {   // a prompt or a document text: verbatim, copyable
      const pre = h('pre', { class: 'mono block data', tabindex: '0' }, v);
      dl.append(h('dt', {}, labelNode(k)), h('dd', {}, pre, h('button', { type: 'button', onclick: async (e) => {
        try { await navigator.clipboard.writeText(v); e.target.textContent = t('task.copied'); } catch { window.getSelection().selectAllChildren(pre); }
      } }, t('task.copy'))));
      continue;
    }
    dl.append(h('dt', {}, labelNode(k)), h('dd', {}, scalar(v) ? h('span', { class: STATUS_COLS.test(k) ? `st st-${v}` : null }, cell(v, k))
      : renderDetail(v, { name: k, depth: depth + 1, lean })));
  }
  if (Object.keys(tech).length) return h('div', {}, dl, h('details', {}, h('summary', {}, t('reports.technical')), renderDetail(tech, { name, depth: 1 })));
  return dl;
}

// a command or query result: the first list of records becomes the table, the rest stays a detail view
export function renderResult(r, name, { lean = false } = {}) {
  return renderDetail(r, { name, lean });
}
