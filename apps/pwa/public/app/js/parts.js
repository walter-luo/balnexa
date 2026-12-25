// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// The parts screens are made of (layout of 2026-12-25): a section that loads by itself, tables of accounts and transactions, bars, a
// line, the statement grid; and the helpers that read accounts, categories and amounts. Every figure is the server's string: it is
// grouped for reading (1,234.50) and never rounded, converted or estimated here.
import * as i18n from './i18n.js';
import { h, codeNode } from './render.js';
import * as fields from './fields.js';
import { icon, typeIcon } from './icons.js';
import { S, t, q, read, dat, lng, today, entry, errText, fail, lateNote, go, monthRange } from './shell.js';

// ----------------------------------------------------------------------------------------------- accounts and categories
export async function ledger(force) {
  if (!S.ledger || force) S.ledger = await q('ledger_accounts');
  return S.ledger;
}
// categories of one kind and currency as "Parent › Child", each parent followed by its children (9045, OD-CAT-1)
export function catName(c, all) {
  const nm = (x) => (i18n.current() === 'zh' ? (x.name_zh || x.name_en) : x.name_en);
  const p = c.parent_id && all.find((x) => x.ledger_account_id === c.parent_id);
  return p ? `${nm(p)} › ${nm(c)}` : nm(c);
}
export function catOptions(L, kind, currency) {
  const cs = L.categories.filter((c) => c.kind === kind && c.currency === currency);
  const name = (c) => catName(c, L.categories);
  return cs.slice().sort((x, y) => name(x).localeCompare(name(y))).map((c) => ({ id: c.ledger_account_id, label: name(c) }));
}

export const money = (cur, v) => (v === null || v === undefined ? '—' : `${cur} ${v}`);
export const byCur = (tot, k) => Object.entries(tot || {}).map(([c, x]) => money(c, x && x[k])).join(' · ');
// An account number: the last four characters, on every screen (project rule on privacy)
export const last4 = (ref) => String(ref || '').replace(/[^0-9A-Za-z]/g, '').slice(-4);
export const accountNumber = (a) => h('span', { class: 'acct-no data' }, `•••• ${last4(a.reference_display)}`);
export const kindName = (k) => t(`kind.${k}`);
// the balances on a day. An account without an opening balance yet has none (the server leaves the figure out): null, never zero
export const balances = async (asOf) => { const r = await q('f1_balances', { as_of: asOf }); return { ...r, rows: r.rows.map((x) => ({ ...x, balance: x.balance ?? null })) }; };
// the movements of one account in transactions already read, newest first: [transaction, its line on the account]
export const movesOf = (rows, ac) => rows.map((r) => [r, (r.lines || []).find((l) => l.account_currency_id === ac)]).filter(([, l]) => l).reverse();
export const amount2 = (v, cur) => { const sc = fields.scaleOf(cur), [i, f = ''] = String(v).split('.'); return f.slice(sc).replace(/0/g, '') ? String(v) : (sc ? `${i}.${f.slice(0, sc).padEnd(sc, '0')}` : i); };
export const signed = (cur, v) => h('span', { class: `amt ${String(v).startsWith('-') ? 'out' : 'pos'}` }, `${String(v).startsWith('-') ? '' : '+'}${amount2(v, cur)} ${cur}`);
// exact decimal addition of amounts the server returned (no floating point)
export const addUp = (list, cur) => { const sc = 8, n = list.reduce((x, v) => { const neg = String(v).startsWith('-'), [i, f = ''] = String(v).replace('-', '').split('.');
  const u = BigInt(i + f.slice(0, sc).padEnd(sc, '0')); return neg ? x - u : x + u; }, 0n);
  const a = String(n < 0n ? -n : n).padStart(sc + 1, '0'); return amount2(`${n < 0n ? '-' : ''}${a.slice(0, -sc)}.${a.slice(-sc)}`, cur); };
export const lineCat = (L, n) => { const c = ((L && L.categories) || []).find((x) => x.name_en === n); return (c && i18n.current() === 'zh' && c.name_zh) || n; };
export const KIND_ORDER = ['bank_deposit', 'cash', 'e_wallet', 'credit_card', 'investment', 'loan_payable', 'loan_receivable', 'other_asset'];
export const daysAgo = (n) => new Date(Date.now() - n * 864e5).toLocaleDateString('en-CA');
// the recent transactions, whole: the query returns the oldest rows first and at most 500, so a period with more is shortened, and
// null means that even a week has more (no count, sum or latest transaction is shown then, rather than a wrong one)
export async function recent(args = {}) {
  for (const days of [90, 30, 7]) {
    const r = await q('f2_transactions', { ...args, date_from: daysAgo(days), date_to: today(), limit: 500 });
    if (r.rows.length < 500) return { rows: r.rows, days };
  }
  return null;
}
export const moves = (r) => r.lines.filter((l) => l.account_currency_id);
// what the days and the rows of a list add up to, per currency: money that only went from one of the accounts to another is shown as
// moved ("⇄ CAD 600.00"), never as 0.00; what came in or went out (a fee on a transfer included) is the net. Exact decimals.
export const minus = (v) => (String(v).startsWith('-') ? String(v).slice(1) : `-${v}`);
export function totalsOf(rows) {
  const net = new Map(), moved = new Map(), put = (m, c, v) => m.set(c, addUp([m.get(c) || '0', v], c));
  for (const r of rows) for (const c of new Set(moves(r).map((l) => l.currency))) {
    const vs = moves(r).filter((l) => l.currency === c).map((l) => String(l.amount));
    const inn = addUp(vs.filter((v) => !v.startsWith('-')), c), out = addUp(vs.filter((v) => v.startsWith('-')).map(minus), c), sum = addUp(vs, c);
    const both = Number(inn) > 0 && Number(out) > 0;
    if (both) put(moved, c, sum.startsWith('-') ? inn : out);
    if (!both || Number(sum) !== 0) put(net, c, sum);
  }
  return { net: [...net], moved: [...moved] };
}
export function totals(rows) {
  const { net, moved } = totalsOf(rows);
  return [...net.map(([c, v]) => `${c} ${v}`), ...moved.map(([c, v]) => `⇄ ${c} ${v}`)].join(' · ');
}

// ---------------------------------------------------------------------------------------------------------- report readings
// a report of the catalog as it is: an error is an error (a part shows it), and null means the viewer may not read reports
export const rep = (code, extra = {}) => (entry('bnx.q_report') ? q('report', { report_code: code, lang: lng(), ...extra }) : Promise.resolve(null));
// the statements of every account that has them (RP-14); cash has none, so it is never shown as missing
export const covers = (d) => rep('RP-14', { as_of: d }).then((r) => r && { ...r, rows: r.rows.filter((x) => x.account_kind !== 'cash') });
// a figure for reading: the digits of the server, grouped by thousands
export const group = (v) => String(v).replace(/^(-?)(\d+)/, (x, s, d) => (s ? '\u2212' : '') + d.replace(/\B(?=(\d{3})+$)/g, ','));
export const fig = (v, cur) => (v === null || v === undefined || v === '' ? '—' : group(amount2(v, cur)));
export const amountText = (cur, v) => (v === null || v === undefined || v === '' ? '—' : `${fig(v, cur)} ${cur}`);
export const figCur = (v, cur) => [fig(v, cur), ' ', h('small', { class: 'cur' }, cur || '')];
// totals of a report as key figures: the main currency first, every other currency beside it, never converted
export const each = (tot, k) => { const c = Object.keys(tot || {}); return (c.includes('CAD') ? ['CAD', ...c.filter((x) => x !== 'CAD')] : c).map((cur) => [cur, tot[cur][k]]); };
export const signedFig = (v, cur, plus = true) => h('b', { class: `amt ${String(v).startsWith('-') ? 'out' : 'pos'}` }, String(v).startsWith('-') || !plus ? '' : '+', fig(v, cur));

// ---------------------------------------------------------------------------------------------------------------- sections
export const link = (href, text, attrs = {}) => h('a', { class: 'lk', href: `#/${href}`, ...attrs }, text);
let secN = 0;
export function sec(ic, title, kids, { more, id, cls } = {}) {
  const hid = `sec-${secN += 1}`;
  return h('section', { 'aria-labelledby': hid, id: id || null, class: cls || null }, h('header', {}, h('h2', { id: hid }, icon(ic), h('span', {}, title)), more || ''), h('div', { class: 'in' }, kids));
}
// a section that reads its own data: it stands at its place at once, shows its content as soon as its reading ends, says so when the
// reading failed and offers it again, and is left out when the viewer has no right to it (draw gives null). A slow part never holds
// back another one (Issue-Log 055)
export function part(ic, title, load, draw, opts = {}) {
  const el = sec(ic, title, h('p', { class: 'hint wait' }, t('app.loading')), opts), box = el.querySelector('.in');
  const run = async () => {
    box.setAttribute('aria-busy', 'true');
    let kids;
    try { const v = await load(); lateNote(); kids = v === null ? null : await draw(v, el); } catch (e) {
      box.removeAttribute('aria-busy');
      if (e && e.code === 'UNAUTHENTICATED') return fail(e);
      if (e && ['NOT_AVAILABLE', 'FORBIDDEN_ROLE', 'FORBIDDEN_CHANNEL'].includes(e.code)) return el.remove();
      return box.replaceChildren(h('p', { class: 'empty failed' }, t('shell.part_failed'), ' ', errText(e), ' ', h('button', { type: 'button', class: 'link again', onclick: run }, t('shell.again'))));
    }
    box.removeAttribute('aria-busy');
    if (kids === null || kids === undefined) return el.remove();
    return box.replaceChildren(...[kids].flat(9).filter((x) => x !== '' && x !== null && x !== undefined));
  };
  run();
  return el;
}
export const empty = (text) => h('p', { class: 'empty' }, text);
export const facts = (rows) => h('dl', { class: 'facts' }, rows.filter(Boolean).map(([k, v, cls]) => h('div', { class: cls || null }, h('dt', {}, k), h('dd', {}, v))));
export const tag = (kind, text) => h('span', { class: `tag ${kind}` }, text);
// one line that leads somewhere: icon, what, more about it, a figure
export function row(href, ic, what, about, right, { id, bad, data = {} } = {}) {
  const kids = [icon(ic, bad ? 'bad' : ''), h('span', { class: 'name' }, h('b', {}, what), about ? h('small', {}, about) : ''), h('span', { class: 'num' }, right || '')];
  return href ? h('a', { class: 'r', href: `#/${href}`, id: id || null, ...data }, kids) : h('div', { class: 'r', id: id || null, ...data }, kids);
}
// a table: columns [{ name, cls, cell(row) }]; o1 and o2 columns leave a narrow screen, their content stands under the first column.
// The whole row leads to the same place as its link
export function table(cols, rows, { name, id, open, trCls } = {}) {
  return h('table', { class: 'led', id: id || null }, name ? h('caption', { class: 'sr' }, name) : '',
    h('thead', {}, h('tr', {}, cols.map((c) => h('th', { scope: 'col', class: c.cls || null }, c.name)))),
    h('tbody', {}, rows.map((r) => (r.group !== undefined
      ? h('tr', { class: 'grp' }, cols.map((c, i) => h('td', { class: c.cls || null }, i === 0 ? r.group : i === cols.length - 1 ? r.sum || '' : '')))
      : h('tr', { class: [open ? 'go' : '', trCls ? trCls(r) : ''].join(' ').trim() || null, onclick: open ? (e) => { if (!e.target.closest('a,button,input,select,summary')) go(open(r)); } : null },
        cols.map((c) => h('td', { class: c.cls || null }, c.cell(r))))))));
}
export const bars = (list, id) => { const max = Math.max(1, ...list.map((x) => Number(x[1]))); return h('ul', { class: 'bars', id: id || null }, list.map(([k, v, cur, share]) => h('li', {}, h('span', { class: 'k' }, k),
  h('meter', { min: 0, max, value: Math.max(0, Number(v)), 'aria-hidden': 'true' }), h('span', { class: 'num' }, fig(v, cur)), share === undefined ? '' : h('span', { class: 'num soft' }, share)))); };
const SVG = 'http://www.w3.org/2000/svg';
// a line of figures from left to right; the first and the last one are written below it, the picture itself is not read out
export function line(points, cur) {
  const v = points.map((p) => Number(p[1])), lo = Math.min(...v), hi = Math.max(...v), r = hi - lo || 1;
  const at = v.map((x, i) => `${((i / Math.max(1, v.length - 1)) * 300).toFixed(1)},${(100 - ((x - lo) / r) * 90).toFixed(1)}`);
  const s = document.createElementNS(SVG, 'svg');
  for (const [k, x] of [['viewBox', '0 0 300 110'], ['preserveAspectRatio', 'none'], ['class', 'trend'], ['aria-hidden', 'true'], ['focusable', 'false']]) s.setAttribute(k, x);
  for (const [d, c] of [[`M0,110L${at.join('L')}L300,110z`, 'f'], [`M${at.join('L')}`, 'l']]) { const p = document.createElementNS(SVG, 'path'); p.setAttribute('d', d); p.setAttribute('class', c); s.append(p); }
  const [a, b] = [points[0], points[points.length - 1]];
  return [s, h('p', { class: 'ends' }, h('span', {}, `${a[0]} `, fig(a[1], cur)), h('span', {}, `${b[0]} `, fig(b[1], cur)))];
}
export const people = (r) => (Array.isArray(r.holders) ? r.holders : []);
let names = null;
// the names of the persons of the household (the server gives ids with a balance); none when the viewer may not read them
export async function persons() {
  if (names && names.me === S.me) return names.map;
  let map = new Map();
  if (entry('bnx.q_consent_choices') && !S.offline) try { map = new Map(((await read('consent_choices')).taxpayers || []).map((p) => [p.party_id, p.display_name])); } catch { /* holders stay without a name */ }
  names = { me: S.me, map };
  return map;
}
export const holderText = (r, map) => { const l = people(r); return l.length ? l.map((x) => `${(map && map.get(x.party_id)) || '?'}${x.share && l.length > 1 ? ` ${Number(x.share)} %` : ''}`).join(', ') : null; };

// the accounts with their balance, grouped by kind. full = every column (Accounts), else name and balance (Home)
export function accountTable(rows, L, { full = false, id, map, last, cover } = {}) {
  const info = new Map(((L && L.accounts) || []).map((a) => [a.account_currency_id, a]));
  const no = (r) => { const a = info.get(r.account_currency_id); return a && a.reference_display ? h('span', { class: 'acct-no data' }, ` •••• ${last4(a.reference_display)}`) : ''; };
  const list = [];
  for (const k of KIND_ORDER) {
    const rs = rows.filter((r) => r.account_kind === k); if (!rs.length) continue;
    const sums = [...new Set(rs.map((r) => r.currency))].map((c) => { const v = rs.filter((r) => r.currency === c && r.balance !== null).map((r) => r.balance); return [c, v.length ? addUp(v, c) : null]; });
    list.push({ group: `${kindName(k)} (${rs.length})`, sum: sums.map(([c, v]) => h('span', { class: 'sum1' }, figCur(v, c))) }, ...rs);
  }
  const lastOf = (r) => (last ? last.get(r.account_currency_id) : null);
  return table([
    { name: t('add.account'), cell: (r) => h('span', { class: 'nm' }, icon(r.account_kind), h('a', { href: `#/account/${r.account_currency_id}`, 'data-ac': r.account_currency_id, class: 'who' }, dat(r.account_label),
      h('small', {}, r.institution ? dat(r.institution) : kindName(r.account_kind), no(r)), full && holderText(r, map) ? h('small', { class: 'm1' }, dat(holderText(r, map))) : '')) },
    ...(full ? [{ name: t('acct.holders'), cls: 'o1', cell: (r) => (holderText(r, map) ? dat(holderText(r, map)) : h('span', { class: 'soft' }, t('acct.not_recorded'))) },
      { name: t('acct.last'), cls: 'o1', cell: (r) => { const x = lastOf(r); return x ? [x[0].transaction_date, h('small', {}, dat(x[0].description))] : ''; } },
      { name: t('acct.items'), cls: 'num o2', cell: (r) => { const x = lastOf(r); return x ? String(x[2]) : ''; } },
      { name: t('acct.statements'), cls: 'o2', cell: (r) => (cover && cover.get(r.account_currency_id)) || '' }] : []),
    { name: t('acct.balance'), cls: 'num', cell: (r) => [h('b', { class: String(r.balance).startsWith('-') ? 'neg' : null }, fig(r.balance, r.currency)), ' ', h('small', { class: 'cur' }, r.currency), r.status && r.status !== 'ok' ? h('small', { class: 'warn' }, codeNode(r.status, { words: true })) : ''] },
  ], list, { id, name: t('home.balances'), open: (r) => `account/${r.account_currency_id}` });
}
// transactions as a table: date, what and its category, the account(s), the amount on the account; with ac = one account and its
// running balance (from = its balance at the end of the list)
export function txTable(rows, L, { ac = null, id = null, end = null, full = false } = {}) {
  const name = (x) => { const a = L && L.accounts.find((y) => y.account_currency_id === x); return a ? a.label : null; };
  const own = (r) => (r.lines || []).filter((l) => l.account_currency_id && (!ac || l.account_currency_id === ac));
  const cat = (r) => (r.lines || []).filter((l) => l.ledger_account).map((l) => lineCat(L, l.ledger_account));
  const accs = (r) => [...new Set((r.lines || []).filter((l) => l.account_currency_id).map((l) => name(l.account_currency_id)).filter(Boolean))];
  const to = (r) => `tx/${r.journal_id}?d=${r.posting_date || r.transaction_date}`;
  let run = end; const after = new Map();
  if (ac && end !== null) for (const r of rows) for (const l of own(r).slice(0, 1)) { after.set(r.journal_id, [run, l.currency]); run = addUp([run, minus(l.amount)], l.currency); }
  return table([
    { name: t('add.date'), cls: 'o1 day', cell: (r) => r.transaction_date },
    { name: t('activity.what'), cell: (r) => h('span', { class: 'nm' }, icon(typeIcon(r.economic_type)), h('a', { href: `#/${to(r)}`, class: 'who' }, dat(r.description),
      h('small', {}, h('span', { class: 'm1' }, `${r.transaction_date} `), cat(r).length ? dat(cat(r).join(', ')) : codeNode(r.economic_type, { words: true })), !ac && accs(r).length ? h('small', { class: 'm1' }, dat(accs(r).join(' ⇄ '))) : '')) },
    ...(ac ? [] : [{ name: t('add.account'), cls: 'o1', cell: (r) => dat(accs(r).join(' ⇄ ')) }]),
    ...(full ? [{ name: t('add.type'), cls: 'o2', cell: (r) => codeNode(r.economic_type, { words: true }) }] : []),
    { name: t('add.amount'), cls: 'num', cell: (r) => own(r).map((l) => h('span', { class: 'leg' }, signedFig(l.amount, l.currency), ' ', h('small', { class: 'cur' }, l.currency))) },
    ...(ac && end !== null ? [{ name: t('acct.balance'), cls: 'num o1', cell: (r) => { const x = after.get(r.journal_id); return x ? fig(x[0], x[1]) : ''; } }] : []),
  ], rows, { id, name: t('activity.title'), open: to, trCls: () => 'tx' });
}
// the statements of a year, one row per account and one field per month (RP-14 as of the last day): a month is there when statements
// cover all of it, partly there, or missing after the opening date; a month that has not ended is not expected yet
export function coverOf(r, y) {
  const now = today(), out = [];
  for (let m = 1; m <= 12; m++) {
    const R = monthRange(`${y}-${String(m).padStart(2, '0')}`);
    const st = (r.statements || []).filter((s) => s.period_end && s.period_end >= R.from && (s.period_start || s.period_end) <= R.to);
    const gap = (r.gaps || []).some((g) => g.from <= R.to && g.to >= R.from);
    out.push(R.to >= now || !r.opening_date || r.opening_date > R.to ? (st.length ? 'got' : 'none') : st.length ? (gap ? 'part' : 'got') : 'gone');
  }
  return out;
}
export function coverGrid(rows, y, { big = false, id } = {}) {
  const word = (c) => t(`cover.${c}`), months = Array.from({ length: 12 }, (_, i) => String(i + 1));
  return [h('table', { class: `cov${big ? ' wide' : ''}`, id: id || null }, h('caption', { class: 'sr' }, t('cover.title')), h('thead', {}, h('tr', {}, h('th', { scope: 'col' }, h('span', { class: 'sr' }, t('add.account'))), months.map((m) => h('th', { scope: 'col' }, m)))),
    h('tbody', {}, rows.map((r) => h('tr', {}, h('th', { scope: 'row' }, h('a', { href: `#/account/${r.account_currency_id}` }, dat(r.account_label), r.currency !== 'CAD' ? h('small', {}, r.currency) : '')),
      coverOf(r, y).map((c, i) => h('td', {}, h('span', { class: `c ${c}`, role: 'img', 'aria-label': `${y}-${String(i + 1).padStart(2, '0')} ${word(c)}`, title: `${y}-${String(i + 1).padStart(2, '0')} ${word(c)}` }))))))),
  h('p', { class: 'lg', 'aria-hidden': 'true' }, ['got', 'part', 'gone', 'none'].map((c) => h('span', {}, h('i', { class: `c ${c}` }), word(c))))];
}
// all transactions of a period. One reading returns 500 at most: a longer period is read by month, and a month that is still too long by
// halves, so the list is whole; cut = one single day has 500 or more, and then no count, sum or balance is worked out from the list
export async function txOf({ from, to }, extra = {}) {
  const get = async (a, b) => (await q('f2_transactions', { ...extra, date_from: a, date_to: b, limit: 500 })).rows;
  const dayOf = (d, n) => new Date(Date.parse(d) + n * 864e5).toISOString().slice(0, 10);
  let cut = false;
  const whole = async (a, b) => {
    const r = await get(a, b);
    if (r.length < 500) return r;
    if (a >= b) { cut = true; return r; }
    const mid = dayOf(a, Math.floor((Date.parse(b) - Date.parse(a)) / 864e5 / 2));
    return (await Promise.all([whole(a, mid), whole(dayOf(mid, 1), b)])).flat();
  };
  let rows;
  if (from.slice(0, 7) === to.slice(0, 7)) rows = await whole(from, to);
  else {
    rows = await get(from, to);
    if (rows.length >= 500) {
      const ms = []; for (let d = from.slice(0, 7); d <= to.slice(0, 7);) { ms.push(d); const [y, m] = d.split('-').map(Number); d = m === 12 ? `${y + 1}-01` : `${y}-${String(m + 1).padStart(2, '0')}`; }
      rows = (await Promise.all(ms.map((m) => { const R = monthRange(m); return whole(R.from < from ? from : R.from, R.to > to ? to : R.to); }))).flat();
    }
  }
  for (const r of rows) S.rows.set(r.journal_id, r);
  return { rows, cut };
}
