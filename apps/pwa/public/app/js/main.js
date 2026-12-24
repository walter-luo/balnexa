// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Balnexa PWA (S4 CORE-9; UA V1.2 §12; Owner Requirements OR-U-01…08, OR-X-05). Plain ES modules, no build step and no
// third-party code. Every screen works with every AI host and every LLM service unreachable: the page talks only to this
// origin (and to Google Identity Services on the sign-in screen); there is no AI route anywhere in it (AT-NOAI-00).
import * as api from './api.js';
import * as queue from './queue.js';
import * as offline from './offline.js';
import * as i18n from './i18n.js';
import { h, renderForm, renderTable, renderDetail, renderResult, codeNode } from './render.js';
import * as fields from './fields.js';
import { icon, taskIcon, itemIcon, typeIcon } from './icons.js';
import { RP, isMoney, factKeys, groupOf, ordered, titleKey, TECH } from './reports.js';
import { errorText as ruleText } from './field_check.js';

const { t } = i18n;
// a value the household typed (a name, a note) is data, not screen text: it is shown as typed, in either language
const dat = (v) => h('span', { class: 'data' }, v ?? '');
// a catalog text whose placeholders take nodes (such as a data span) as well as strings
// a hold reason in the chosen language; one the catalog does not name says so and keeps the code (PR #98 review P1-1)
const holdStr = (c) => (i18n.has(`hold.${c}`) ? t(`hold.${c}`) : i18n.current() === 'en' ? c : `${t('app.untranslated_value')} (${c})`);
const holdText = (c) => (i18n.has(`hold.${c}`) ? t(`hold.${c}`) : codeNode(c));
const tn = (key, vars) => t(key).split(/\{(\w+)\}/).map((part, i) => (i % 2 ? (vars[part] ?? `{${part}}`) : part));
const TIER = { owner: 3, admin: 3, member: 2, viewer: 1 };
const TRACKER = 'https://github.com/walter-luo/balnexa';   // the public project's issue tracker
const S = { navigated: false, me: null, tier: 0, cat: new Map(), menu: null, ledger: null, rows: new Map(), cfg: null,
  offline: false, cachedAt: null, logoV: null };
const main = () => document.getElementById('view');
const today = () => new Date().toLocaleDateString('en-CA');           // the viewer's calendar day, ISO
// a query of the Owner's everyday screens (BR-PWA-3, offline.js): live from the server, its answer kept on this device; with no
// connection, the answer of the last sync, and the screen says when that was. Any other caller gets the server's answer only.
const offlineNow = () => S.offline || !navigator.onLine;
async function q(name, args = {}) {
  try {
    const r = await api.query(name, args);
    offline.put(name, args, r, today());
    return r;
  } catch (e) {
    if (e && e.code === 'NETWORK' && offline.active()) {
      const c = await offline.get(name, args, today());
      if (c) { if (!S.cachedAt || c.at < S.cachedAt) S.cachedAt = c.at; return c.data; }
    }
    throw e;
  }
}

// ------------------------------------------------------------------------------------------------------------- shell
function status(msg, kind = 'info') {
  const el = document.getElementById('status');
  el.className = `status ${kind}`;
  el.textContent = msg || '';
  // R21 (ISS-20261125-032): an error is never left out of sight, e.g. under a long form or an opened <details>, and never
  // behind the bottom navigation (PR #80 review): the page scrolls above the navigation, so scrolling to it is enough
  if (kind === 'error' && msg && typeof el.scrollIntoView === 'function') {
    el.scrollIntoView({ block: 'nearest' });
  }
}
// a field the Gateway refused by its rule (BR-INT-3, 422 VALIDATION_FAILED with field and rule) is named with the rule's text
const errText = (e) => (e && e.code === 'VALIDATION_FAILED' && e.rule
  ? `${t('error.VALIDATION_FAILED', { field: i18n.fieldName(e.field) })} ${ruleText(e.rule, i18n.current())}` : i18n.errorText(e));
const fail = (e) => { status(errText(e), 'error'); if (e && e.code === 'UNAUTHENTICATED') setTimeout(() => boot(), 50); };
// risky actions ask first (BR-PWA-2): approve a batch, delete a pending entry, correct a posted entry, restore
const ask = (what, vars = {}) => fields.confirmDialog({ title: t(`confirm.${what}.title`, vars), body: t(`confirm.${what}.body`, vars),
  confirm: t(`confirm.${what}.ok`, vars), cancel: t('confirm.cancel') });

// text size (BR-PWA-1, V2.1 CR-03): 100 % to 200 %, kept on this device; the whole page scales (app.css --ts)
const SIZES = [1, 1.25, 1.5, 1.75, 2];
function textSize(v) {
  if (v === undefined) { try { v = Number(localStorage.getItem('bnx.ts')) || 1; } catch { v = 1; } }
  if (!SIZES.includes(v)) v = 1;
  document.documentElement.style.setProperty('--ts', String(v));
  document.documentElement.classList.toggle('big', v >= 1.5);
  try { localStorage.setItem('bnx.ts', String(v)); } catch { /* private mode: per page only */ }
  return v;
}
let TS = textSize();

// the style of the app (Owner 2026-12-24), kept on this device: same screens and same text, only the appearance changes (app.css,
// html data-style). The choice has four places; the two without a look yet come with the next major version and cannot be chosen
const STYLES = ['classic', 'forest', null, null];
function styleOf(v) {
  if (v === undefined) { try { v = localStorage.getItem('bnx.style'); } catch { v = null; } }
  if (!v || !STYLES.includes(v)) v = STYLES[0];
  document.documentElement.dataset.style = v;
  try { localStorage.setItem('bnx.style', v); } catch { /* private mode: per page only */ }
  return v;
}
styleOf();

// each place has its own picture behind the title (app.css, body[data-place]) and its own icon
const PLACE = { home: 'home', add: 'add', activity: 'activity', tx: 'activity', review: 'review', confirm: 'review', batch: 'review', accounts: 'accounts', account: 'accounts',
  setup: 'accounts', reports: 'reports', report: 'reports', settings: 'settings', logo: 'settings', connections: 'settings', pending: 'pending', unresolved: 'unresolved', menu: 'more' };
const routeName = () => (location.hash.split('/')[1] || 'home').split('?')[0];
function screen(titleKey, ...kids) {
  const place = PLACE[routeName()] || 'more';
  document.body.dataset.place = place;
  const h1 = h('h1', { tabindex: '-1' }, icon(S.me ? place : 'person'), h('span', {}, t(titleKey)));
  // figures from the last sync are labelled with its time; they are never presented as current (BR-PWA-3)
  const banner = S.cachedAt ? h('p', { class: 'note sync', id: 'sync-banner', role: 'status' }, t('offline.cached', { when: i18n.fmtTime(S.cachedAt) })) : '';
  main().replaceChildren(h1, banner, ...kids);
  document.title = `${t(titleKey)} · ${t('app.title')}`;
  // after a navigation the new screen starts at its top and its heading takes focus; the first load leaves the skip link first
  if (S.navigated) { document.getElementById('page').scrollTop = 0; h1.focus({ preventScroll: true }); }
  document.body.dataset.route = location.hash;
}

// tasks with a dedicated screen; every other task uses the generic renderers
const DEDICATED = { 'bnx.q_handoff_status': 'handoff', 'bnx.cmd_handoff_prepare': 'handoff/prepare', 'bnx.cmd_handoff_import': 'handoff/import',
  'bnx.q_ai_connections': 'connections', 'bnx.q_doc_redaction_queue': 'documents',
  'bnx.cmd_register_evidence': 'upload', 'bnx.q_onboarding_jobs': 'onboarding', 'bnx.q_account_drafts': 'batch',
  'bnx.q_unresolved_notes': 'unresolved', 'bnx.cmd_set_unresolved_note': 'unresolved',
  'bnx.q_logo_list': 'logo', 'bnx.cmd_logo_upload': 'logo', 'bnx.cmd_logo_select': 'logo' };
// the links of a menu item: tasks that share a dedicated screen give one link, named by the first of them
function taskLinks(tasks) {
  const seen = new Set(), href = (fn) => DEDICATED[fn] || `task/${fn}`;
  return tasks.filter((fn) => !seen.has(href(fn)) && seen.add(href(fn)))
    .map((fn) => h('li', {}, h('a', { href: `#/${href(fn)}`, 'data-task': fn }, icon(taskIcon(fn)), h('span', {}, t(`task.${fn}`)))));
}
// a task whose module flags (CRA, CRA.<group>; whoami features, 9082) are off is hidden; the Core refuses it anyway
const moduleOn = (e) => !S.me || !S.me.features || (e.module_flags || []).every((f) => S.me.features[f] !== false);
const visible = (e) => !!e && e.channels.includes('pwa') && (e.tier === null || e.tier <= S.tier) && moduleOn(e);
const entry = (fn) => { const e = S.cat.get(fn); return visible(e) ? e : null; };

// five places at the bottom (Owner card 2026-12-17, recommended option): Home, Add, Activity, Review and More; More holds
// Accounts, Reports, Settings and every other task of the menu (BR-PWA-4). The header has the language and text-size buttons.
const NAV = [['home', 'nav.home', 'home'], ['add', 'nav.add', 'add'], ['activity', 'nav.activity', 'activity'], ['review', 'nav.review', 'review'], ['menu', 'nav.more', 'more']];
const UNDER_MORE = ['menu', 'accounts', 'account', 'reports', 'report', 'settings', 'task', 'setup', 'documents', 'upload', 'onboarding', 'handoff', 'connections',
  'pending', 'unresolved', 'logo'];
function nav() {
  let cur = (location.hash.split('/')[1] || 'home').split('?')[0];
  if (cur === 'tx') cur = 'activity';
  if (cur === 'confirm' || cur === 'batch') cur = 'review';
  if (UNDER_MORE.includes(cur)) cur = 'menu';
  const el = document.getElementById('nav');
  el.style.setProperty('--nav-n', String(NAV.length));
  el.replaceChildren(h('ul', {}, NAV.map(([r, k, ic]) =>
    h('li', {}, h('a', { href: `#/${r}`, 'aria-current': cur === r ? 'page' : null }, icon(ic), h('span', {}, t(k)))))));
  const pct = `${Math.round(TS * 100)} %`;
  document.getElementById('user').replaceChildren(
    h('button', { type: 'button', class: 'ctl', id: 'lang', lang: i18n.other() === 'zh' ? 'zh-Hans' : 'en', 'aria-label': `${t('app.lang.label')}: ${t('app.lang')}`,
      onclick: async () => { await i18n.load(i18n.other()); render(); } }, icon('globe'), t('app.lang')),
    h('button', { type: 'button', class: 'ctl', id: 'ts', 'aria-label': `${TS >= 2 ? 'A−' : 'A+'} · ${t('app.textsize.next', { now: pct })}`,
      onclick: () => { TS = textSize(SIZES[(SIZES.indexOf(TS) + 1) % SIZES.length]); nav(); status(t('app.textsize.now', { now: `${Math.round(TS * 100)} %` }), 'ok'); } },
      TS >= 2 ? 'A−' : 'A+'));
  document.querySelector('.skip').textContent = t('app.skip');
  document.querySelector('.offline-banner').textContent = t('app.offline');
  el.setAttribute('aria-label', t('app.title'));
  logo();
}
// the active logo (BR-PWA-7) in the header only; without one the header shows the name. The image is the Gateway's
// same-origin /app/logo for a signed-in session, kept by the service worker for offline display and removed at sign-out;
// nothing is shown when there is none (404). After a change the new version is asked for by its SHA-256.
function logo() {
  const img = document.getElementById('logo');
  const want = S.me ? `/app/logo${S.logoV ? `?v=${S.logoV}` : ''}` : '';
  if (!img || img.dataset.src === want) return;
  img.dataset.src = want;
  if (!img.dataset.src) { img.hidden = true; img.removeAttribute('src'); return; }
  img.onload = () => { img.hidden = false; };
  img.onerror = () => { img.hidden = true; };
  img.alt = t('app.logo');
  img.src = img.dataset.src;
}

async function ledger(force) {
  if (!S.ledger || force) S.ledger = await q('ledger_accounts');
  return S.ledger;
}
// categories of one kind and currency as "Parent › Child", each parent followed by its children (9045, OD-CAT-1)
function catName(c, all) {
  const nm = (x) => (i18n.current() === 'zh' ? (x.name_zh || x.name_en) : x.name_en);
  const p = c.parent_id && all.find((x) => x.ledger_account_id === c.parent_id);
  return p ? `${nm(p)} › ${nm(c)}` : nm(c);
}
function catOptions(L, kind, currency) {
  const cs = L.categories.filter((c) => c.kind === kind && c.currency === currency);
  const name = (c) => catName(c, L.categories);
  return cs.slice().sort((x, y) => name(x).localeCompare(name(y))).map((c) => ({ id: c.ledger_account_id, label: name(c) }));
}

// ------------------------------------------------------------------------------------------------------------- home
// Home (BR-PWA-4, style B of D8): net worth per currency from RP-01 (never converted here, C-02/TR-04), what waits for
// approval, balances, this month's spending (RP-07), card balances (RP-09), open Unresolved Funds (RP-15) and Upcoming.
// Each figure is the server's string as returned; a report the viewer may not read is left out, never estimated.
const money = (cur, v) => (v === null || v === undefined ? '—' : `${cur} ${v}`);
const byCur = (tot, k) => Object.entries(tot || {}).map(([c, x]) => money(c, x && x[k])).join(' · ');
async function report(code, extra = {}) {
  if (!entry('bnx.q_report')) return null;
  try { return await q('report', { report_code: code, lang: lng(), ...extra }); } catch { return null; }
}
// An account number: the last four characters, on every screen (project rule on privacy)
const last4 = (ref) => String(ref || '').replace(/[^0-9A-Za-z]/g, '').slice(-4);
const accountNumber = (a) => h('span', { class: 'acct-no data' }, `•••• ${last4(a.reference_display)}`);
const kindName = (k) => t(`kind.${k}`);
const facts = (rows) => h('dl', { class: 'facts' }, rows.filter(Boolean).map(([k, v, cls]) => h('div', { class: cls || null }, h('dt', {}, k), h('dd', {}, v))));
// the movements of one account in transactions already read, newest first: [transaction, its line on the account]
const movesOf = (rows, ac) => rows.map((r) => [r, (r.lines || []).find((l) => l.account_currency_id === ac)]).filter(([, l]) => l).reverse();
const amount2 = (v, cur) => { const sc = fields.scaleOf(cur), [i, f = ''] = String(v).split('.'); return f.slice(sc).replace(/0/g, '') ? String(v) : (sc ? `${i}.${f.slice(0, sc).padEnd(sc, '0')}` : i); };
const signed = (cur, v) => h('span', { class: `amt ${String(v).startsWith('-') ? 'out' : 'pos'}` }, `${String(v).startsWith('-') ? '' : '+'}${amount2(v, cur)} ${cur}`);
// exact decimal addition of amounts the server returned (no floating point)
const addUp = (list, cur) => { const sc = 8, n = list.reduce((x, v) => { const neg = String(v).startsWith('-'), [i, f = ''] = String(v).replace('-', '').split('.');
  const u = BigInt(i + f.slice(0, sc).padEnd(sc, '0')); return neg ? x - u : x + u; }, 0n);
  const a = String(n < 0n ? -n : n).padStart(sc + 1, '0'); return amount2(`${n < 0n ? '-' : ''}${a.slice(0, -sc)}.${a.slice(-sc)}`, cur); };
// transactions as rows: icon, what, date, type, category, the account(s), the amount on the account
const lineCat = (L, n) => { const c = ((L && L.categories) || []).find((x) => x.name_en === n); return (c && i18n.current() === 'zh' && c.name_zh) || n; };
function txRows(rows, L, { ac = null, id = null, dated = true } = {}) {
  const name = (x) => { const a = L && L.accounts.find((y) => y.account_currency_id === x); return a ? a.label : null; };
  return h('ul', { class: 'rows tx-rows', id }, rows.map((r) => {
    const mine = (r.lines || []).filter((l) => l.account_currency_id && (!ac || l.account_currency_id === ac));
    const cat = (r.lines || []).filter((l) => l.ledger_account).map((l) => lineCat(L, l.ledger_account));
    const accs = [...new Set((r.lines || []).filter((l) => l.account_currency_id).map((l) => name(l.account_currency_id)).filter(Boolean))];
    return h('li', {}, h('a', { href: `#/tx/${r.journal_id}?d=${r.posting_date || r.transaction_date}` }, h('span', { class: `chip t-${typeIcon(r.economic_type)}` }, icon(typeIcon(r.economic_type))),
      h('span', { class: 'name' }, dat(r.description), h('small', {}, dated ? `${r.transaction_date} · ` : '', codeNode(r.economic_type), cat.length ? [' · ', dat(cat.join(', '))] : ''),
        accs.length ? h('small', {}, dat(accs.join(' ⇄ '))) : ''),
      h('span', { class: 'amts' }, mine.map((l) => signed(l.currency, l.amount)))));
  }));
}
function balanceRows(rows, L) {
  const info = new Map(((L && L.accounts) || []).map((a) => [a.account_currency_id, a]));
  return h('ul', { class: 'rows', id: 'home-balances' }, rows.map((r) => {
    const a = info.get(r.account_currency_id) || {}, no = a.reference_display ? accountNumber(a) : null;
    return h('li', { 'data-ac': r.account_currency_id || null }, h('a', { href: `#/account/${r.account_currency_id}` },
      h('span', { class: `chip k-${r.account_kind}` }, icon(r.account_kind)),
      h('span', { class: 'name' }, dat(r.account_label), h('small', {}, kindName(r.account_kind), r.institution ? [' · ', dat(r.institution)] : ''), no ? h('small', {}, no) : ''),
      h('span', { class: 'amt' }, money(r.currency, r.balance))));
  }));
}
async function home() {
  const hello = h('p', { class: 'hint', id: 'home-hello' }, tn('home.hello', { name: dat(S.me.display_name), role: t(`role.${S.me.role}`) }));
  screen('home.title', h('p', { class: 'hint' }, t('app.loading')));
  const month = today().slice(0, 7), M = monthRange(month);
  const got = {};
  const want = (k, p) => p.then((v) => { got[k] = v; }, () => { got[k] = null; });
  const jobs = [];
  if (entry('bnx.q_review_queue')) jobs.push(want('review', q('review_queue')));
  if (entry('bnx.q_notifications')) jobs.push(want('notes', q('notifications')));
  if (entry('bnx.q_backup_status') && S.tier >= 3) jobs.push(want('backup', api.query('backup_status', { limit: 5 })));
  if (entry('bnx.q_f1_balances')) jobs.push(want('bal', q('f1_balances', { as_of: today() })));
  if (entry('bnx.q_upcoming')) jobs.push(want('up', q('upcoming', { lang: lng() })));
  jobs.push(want('acc', ledger()));
  if (entry('bnx.q_f2_transactions')) jobs.push(want('tx', recent()));
  jobs.push(want('unsent', offline.unsent()));
  jobs.push(want('nw', report('RP-01', { as_of: today() })), want('spend', report('RP-07', { date_from: M.from, date_to: today() })),
    want('cards', report('RP-09', { as_of: today() })), want('uf', report('RP-15', { as_of: today() })));
  await Promise.all(jobs);
  if (jobs.length && Object.entries(got).every(([k, v]) => k === 'unsent' || v === null) && !navigator.onLine) return status(t('app.offline'), 'error');
  const kids = [];
  if (got.unsent) kids.push(h('a', { class: 'cta', href: '#/pending', id: 'home-pending' }, h('span', {}, t('pending.home', { n: got.unsent })), h('span', { 'aria-hidden': 'true' }, '›')));
  const bal = got.bal ? got.bal.rows : null;
  // net worth: the largest figure is the first currency; the others follow on their own line, unconverted
  const nw = got.nw && got.nw.totals ? Object.entries(got.nw.totals) : [];
  if (nw.length) {
    const [c0, x0] = nw.find(([c]) => c === 'CAD') || nw[0];
    const partial = nw.some(([, x]) => x.complete === false);
    // BR-MEM-1: a member sees the totals of the accounts shared with them only; the report says so and the home labels it
    const scoped = ((got.nw.completeness && got.nw.completeness.partial_view && got.nw.completeness.partial_view.reasons) || []).includes('GRANTS');
    kids.push(h('section', { class: 'hero', 'aria-labelledby': 'nw-h', id: 'home-networth' },
      h('h2', { class: 'label', id: 'nw-h' }, t('home.networth', { date: today() })),
      h('p', { class: 'figure', 'data-currency': c0 }, money(c0, x0.known_net)),
      ...nw.filter(([c]) => c !== c0).map(([c, x]) => h('p', { class: 'sub', 'data-currency': c }, money(c, x.known_net))),
      h('div', { class: 'three' }, facts([[t('home.assets'), money(c0, x0.assets)], [t('home.liabilities'), money(c0, x0.liabilities)], bal ? [t('home.accounts_n'), String(bal.length)] : null])),
      partial ? h('p', { class: 'sub' }, t('home.networth.partial')) : '',
      scoped ? h('p', { class: 'sub', id: 'home-scope' }, t('home.networth.scope')) : ''));
  }
  const n = got.review ? got.review.plans.filter((p) => p.approvable_by_me).length : 0;
  if (n) kids.push(h('a', { class: 'cta', href: '#/review', id: 'home-review' }, h('span', {}, t('home.review', { n })), h('span', { 'aria-hidden': 'true' }, '›')));
  if (got.notes && got.notes.notifications.length) kids.push(h('p', {}, h('a', { href: '#/task/bnx.q_notifications' }, t('home.notifications', { n: got.notes.notifications.length }))));
  // balances as rows; the full table with filter and CSV is on Accounts
  const balList = bal && bal.length ? balanceRows(bal, got.acc) : null;
  if (bal) kids.push(h('section', { class: 'card', 'aria-labelledby': 'bal-h' }, h('h2', { id: 'bal-h' }, icon('accounts'), h('span', {}, t('home.balances'))),
    balList ? balList : (entry('bnx.cmd_create_account') ? h('p', {}, h('a', { href: '#/setup' }, t('setup.start'))) : h('p', { class: 'empty' }, t('accounts.none'))),
    h('p', {}, h('a', { href: '#/accounts', id: 'home-accounts' }, t('home.all_accounts')))));
  // this month at a glance; each tile opens its report
  const tile = (id, k, v, href) => h('a', { class: 'tile', id, href }, h('span', { class: 'k' }, icon({ 'tile-spend': 'expense', 'tile-cards': 'credit_card', 'tile-income': 'income' }[id] || 'unresolved'), t(k)), h('span', { class: 'v' }, v || '—'));
  const rp = (code, extra) => `#/report/${code}?${new URLSearchParams(extra)}`;
  const tiles = [];
  if (got.spend) tiles.push(tile('tile-spend', 'home.spend', byCur(got.spend.totals, 'expense') || t('home.nothing'), rp('RP-07', { date_from: M.from, date_to: today() })));
  if (got.cards) tiles.push(tile('tile-cards', 'home.cards', byCur(got.cards.totals, 'owed') || t('home.nothing'), rp('RP-09', { as_of: today() })));
  if (got.uf) tiles.push(tile('tile-unresolved', 'home.unresolved', String((got.uf.rows || []).length),
    entry('bnx.q_unresolved_notes') ? '#/unresolved' : rp('RP-15', { as_of: today() })));
  if (tiles.length) kids.push(h('div', { class: 'tiles', role: 'group', 'aria-label': t('home.month', { month }) }, tiles));
  // where this month's money went (RP-07, the report's own figures) and the latest transactions
  const top = got.spend ? (got.spend.rows || []).filter((x) => x.row_kind === 'category' && !x.parent_id && Number(x.total) > 0).sort((x, y) => Number(y.total) - Number(x.total)).slice(0, 5) : [];
  if (top.length) {
    const max = Number(top[0].total);
    kids.push(h('section', { class: 'card', 'aria-labelledby': 'top-h' }, h('h2', { id: 'top-h' }, icon('reports'), h('span', {}, t('home.top_spend'))),
      h('ul', { class: 'bars', id: 'home-top' }, top.map((x) => h('li', {}, h('span', {}, dat(x.category)), h('span', { class: 'amt' }, money(x.currency, x.total)),
        h('meter', { min: 0, max, value: Number(x.total), 'aria-hidden': 'true' }))))));
  }
  const latest = got.tx ? [...got.tx.rows].reverse().slice(0, 5) : [];
  for (const r of latest) S.rows.set(r.journal_id, r);
  if (latest.length) kids.push(h('section', { class: 'card', 'aria-labelledby': 'last-h' }, h('h2', { id: 'last-h' }, icon('activity'), h('span', {}, t('home.latest'))),
    txRows(latest, got.acc, { id: 'home-latest' }), h('p', {}, h('a', { href: '#/activity' }, t('home.all_activity')))));
  // Upcoming (BR-PWA-4, BR-RCR-3; V2.1 CR-07): the open reminders of active recurring series, by due date; forecasts only
  const up = got.up;
  if (up) kids.push(h('section', { class: 'card', 'aria-labelledby': 'up-h' }, h('h2', { id: 'up-h' }, icon('calendar'), h('span', {}, t('home.upcoming'))),
    up.items.length ? h('ul', { id: 'home-upcoming', class: 'rows upcoming' }, up.items.map((x) => h('li', { 'data-series': x.series_id, 'data-due': x.due_date },
      h('span', { class: 'name' }, dat(x.payee), h('small', {}, `${x.due_date} · `, dat(x.account_label), x.category ? ` · ${x.category}` : '')),
      h('span', { class: 'amt' }, `${x.currency} ${x.expected_amount}`))))
      : h('p', { class: 'empty', id: 'home-upcoming-none' }, t('home.upcoming.none')),
    h('p', { class: 'hint' }, t('home.upcoming.note'))));
  if (got.backup !== undefined && got.backup) {
    const v = (got.backup.runs || []).find((x) => x.outcome === 'VERIFIED');
    kids.push(h('p', { class: 'hint', id: 'home-backup' }, v ? t('home.backup', { when: i18n.fmtTime(v.started_at) }) : t('home.backup.none')));
  }
  screen('home.title', ...kids, hello);
}

// ---------------------------------------------------------------------------------------------------------- accounts
// Accounts (BR-PWA-4): every account-currency with its balance today (F1, filter and CSV), adding an account, and the
// account tasks of the menu
const KIND_ORDER = ['bank_deposit', 'cash', 'e_wallet', 'credit_card', 'investment', 'loan_payable', 'loan_receivable', 'other_asset'];
const daysAgo = (n) => new Date(Date.now() - n * 864e5).toLocaleDateString('en-CA');
// the recent transactions, whole: the query returns the oldest rows first and at most 500, so a period with more is shortened, and
// null means that even a week has more (no count, sum or latest transaction is shown then, rather than a wrong one)
async function recent(args = {}) {
  for (const days of [90, 30, 7]) {
    const r = await q('f2_transactions', { ...args, date_from: daysAgo(days), date_to: today(), limit: 500 });
    if (r.rows.length < 500) return { rows: r.rows, days };
  }
  return null;
}
async function accounts() {
  let bal, L = null, rc = null;
  try { bal = (await q('f1_balances', { as_of: today() })).rows; } catch (e) { return fail(e); }
  try { L = await ledger(); } catch { /* without it a card shows what the balance report knows */ }
  try { rc = await recent(); } catch { /* no recent transactions shown */ }
  const info = new Map(((L && L.accounts) || []).map((a) => [a.account_currency_id, a]));
  const cols = (r) => ({ account: r.account_label, institution: r.institution, currency: r.currency, balance: r.balance, status: r.status });
  const it = S.menu.items.find((x) => x.id === 'accounts');
  const tasks = it ? it.tasks.filter((fn) => entry(fn)) : [];
  const card = (r) => {
    const a = info.get(r.account_currency_id) || {}, no = a.reference_display ? accountNumber(a) : null;
    const mv = rc ? movesOf(rc.rows, r.account_currency_id) : [], last = mv[0];
    return h('li', { class: 'card acct', 'data-ac': r.account_currency_id },
      h('a', { class: 'acct-head', href: `#/account/${r.account_currency_id}` }, h('span', { class: `chip k-${r.account_kind}` }, icon(r.account_kind)),
        h('span', { class: 'name' }, dat(r.account_label), h('small', {}, r.institution ? dat(r.institution) : kindName(r.account_kind))),
        h('span', { class: 'amt' }, money(r.currency, r.balance))),
      facts([[t('acct.number'), no || t('acct.no_number'), 'wide'],
        [t('acct.kind'), kindName(r.account_kind)], [t('add.currency'), r.currency],
        [t('acct.state'), codeNode(r.account_state || 'active', { words: true })], rc ? [t('acct.count', { n: rc.days }), String(mv.length)] : null,
        last ? [t('acct.last'), [`${last[0].transaction_date} `, dat(last[0].description), ' ', signed(r.currency, last[1].amount)], 'wide'] : null]),
      h('p', { class: 'more' }, h('a', { href: `#/account/${r.account_currency_id}` }, t('acct.open'))));
  };
  const groups = KIND_ORDER.map((k) => [k, bal.filter((r) => r.account_kind === k)]).filter(([, rs]) => rs.length);
  screen('accounts.title', ...(bal.length ? groups.map(([k, rs]) => h('section', { 'aria-labelledby': `k-${k}` },
    h('h2', { id: `k-${k}` }, icon(k), h('span', {}, `${kindName(k)} (${rs.length})`)), h('ul', { class: 'accts' }, rs.map(card)))) : [h('p', { class: 'empty' }, t('accounts.none'))]),
    bal.length ? h('details', { id: 'acc-table' }, h('summary', {}, t('acct.table')), renderTable(bal.map(cols), { caption: t('home.balances'), name: `balances-${today()}` })) : '',
    h('ul', { class: 'links' }, [
      ...(entry('bnx.cmd_create_account') ? [h('li', {}, h('a', { href: '#/setup', id: 'acc-setup' }, icon('add'), h('span', {}, t('setup.title'))))] : []),
      ...taskLinks(tasks)]));
}
// one account with everything Balnexa keeps about it: identity, balance, statements and their checks, balances seen, transactions
async function account(ac) {
  let bal, L;
  try { bal = (await q('f1_balances', { as_of: today() })).rows; } catch (e) { return fail(e); }
  try { L = await ledger(); } catch { L = { accounts: [], categories: [] }; }          // a viewer has no list of accounts to post to
  const r = bal.find((x) => x.account_currency_id === ac), a = L.accounts.find((x) => x.account_currency_id === ac) || {};
  if (!r) return go('accounts');
  const got = {}, get = async (k, name, args) => { if (entry(`bnx.q_${name}`) && !offlineNow()) try { got[k] = await api.query(name, args); } catch { /* the part is left out */ } };
  let rc = null;
  try { rc = await recent({ account_currency_id: ac }); } catch { /* no recent transactions shown */ }
  got.tx = rc ? rc.rows : [];
  await get('cov', 'reconciliation_coverage', { account_currency_id: ac });               // one after another: few connections at a time
  await get('obs', 'balance_observations', { account_currency_id: ac });
  await get('who', 'consent_choices', {});
  for (const x of got.tx) S.rows.set(x.journal_id, x);
  const people = new Map(((got.who && got.who.taxpayers) || []).map((p) => [p.party_id, p.display_name]));
  const holders = Array.isArray(r.holders) && r.holders.length ? r.holders.map((x) => `${people.get(x.party_id) || '?'}${x.share ? ` ${Number(x.share)} %` : ''}`).join(', ') : null;
  const no = a.reference_display ? accountNumber(a) : null;
  const sts = (got.cov && got.cov.statements) || [], lastSt = sts[sts.length - 1], obs = (got.obs && got.obs.observations) || [], lastOb = obs[obs.length - 1];
  const mv = movesOf(got.tx, ac), flow = mv.filter(([x]) => !/opening/.test(x.economic_type)).map(([, l]) => String(l.amount));
  screen('acct.title', h('section', { class: 'card acct' },
    h('div', { class: 'acct-head' }, h('span', { class: `chip k-${r.account_kind}` }, icon(r.account_kind)), h('span', { class: 'name' }, dat(r.account_label), h('small', {}, dat(r.institution || ''))),
      h('span', { class: 'amt' }, money(r.currency, r.balance))),
    facts([[t('acct.number'), no || t('acct.no_number'), 'wide'],
      [t('acct.kind'), kindName(r.account_kind)], [t('add.currency'), r.currency], [t('acct.state'), codeNode(r.account_state || 'active', { words: true })],
      [t('acct.holders'), holders ? dat(holders) : t('acct.not_recorded')], [t('acct.opening'), got.cov && got.cov.anchor_date ? got.cov.anchor_date : t('acct.not_recorded')],
      ...(rc ? [[t('acct.count', { n: rc.days }), String(flow.length)], [t('acct.in', { n: rc.days }), `${addUp(flow.filter((v) => !v.startsWith('-')), r.currency)} ${r.currency}`], [t('acct.out', { n: rc.days }), `${addUp(flow.filter((v) => v.startsWith('-')).map((v) => v.slice(1)), r.currency)} ${r.currency}`]] : []),
      [t('acct.last_statement'), lastSt ? `${lastSt.period_start || '?'} – ${lastSt.period_end || '?'}` : t('acct.not_recorded')], [t('acct.statements'), String(sts.length)],
      lastOb ? [t('acct.last_seen'), `${amount2(lastOb.amount, lastOb.currency)} ${lastOb.currency} (${String(lastOb.observed_at).slice(0, 10)})`, 'wide'] : null,
      got.cov && got.cov.gaps.length ? [t('acct.gaps'), got.cov.gaps.map((g) => `${g.from} – ${g.to}`).join(', '), 'wide'] : null])),
  h('section', { class: 'card', 'aria-labelledby': 'acct-tx' }, h('h2', { id: 'acct-tx' }, icon('activity'), h('span', {}, rc ? t('acct.recent', { n: rc.days }) : t('nav.activity'))),
    !rc ? h('p', {}, h('a', { href: '#/activity' }, t('home.all_activity'))) : mv.length ? txRows(mv.map(([x]) => x), L, { ac }) : h('p', { class: 'empty' }, t('activity.none'))));
}
const lng = () => (i18n.current() === 'zh' ? 'zh-Hans' : 'en');

// ------------------------------------------------------------------------------------------------------------- add
// Quick Entry (Draft-04 C1 W-M01/W-M02/W-M03; UA §12.1): a member who can post to the account posts directly
// (cmd_post_transaction); otherwise a member_draft plan is created for approval (cmd_draft_create_transaction, CROSS-03).
async function add() {
  let L;
  try { L = await ledger(true); } catch (e) { return fail(e); }
  const accs = L.accounts.filter((a) => a.state === 'active');
  if (!accs.length) return screen('add.title', h('p', {}, t('add.no_accounts')),
    entry('bnx.cmd_create_account') ? h('p', {}, h('a', { href: '#/setup' }, t('setup.title'))) : '');
  let key = api.newKey();
  const opt = (a) => h('option', { value: a.account_currency_id, class: 'data' }, `${a.label} · ${a.currency}${a.can_post ? '' : ' *'}`);
  const f = h('form', { class: 'task-form', novalidate: true },
    h('fieldset', {}, h('legend', {}, t('add.type')),
      ['expense', 'income', 'transfer'].map((k, i) => h('label', { class: 'radio' },
        h('input', { type: 'radio', name: 'type', value: k, checked: i === 0, onchange: () => sync(), 'data-field': 'ui.entry_type' }), t(`add.${k}`)))),
    h('div', { class: 'field' }, h('label', { for: 'q-acc' }, t('add.account')), h('select', { id: 'q-acc', name: 'acc', onchange: () => sync(), 'data-field': 'cmd_draft_create_transaction.account_currency_id' }, accs.map(opt))),
    h('div', { class: 'field', id: 'q-cat-f' }, h('label', { for: 'q-cat' }, t('add.category')), h('select', { id: 'q-cat', name: 'cat', 'data-field': 'cmd_draft_create_transaction.counter_ledger_account_id' })),
    h('div', { class: 'field', id: 'q-to-f', hidden: true }, h('label', { for: 'q-to' }, t('add.to')), h('select', { id: 'q-to', name: 'to', 'data-field': 'cmd_draft_create_transaction.counter_ledger_account_id' }, accs.map(opt))),
    h('div', { class: 'field' }, h('label', { for: 'q-amt' }, t('add.amount')),
      h('input', { id: 'q-amt', name: 'amount', inputmode: 'decimal', autocomplete: 'off', required: true, 'data-field': 'cmd_draft_create_transaction.amount', 'data-unsigned': '1' })),
    h('div', { class: 'field' }, h('label', { for: 'q-date' }, t('add.date')), h('input', { id: 'q-date', name: 'date', type: 'date', value: today(), required: true, 'data-field': 'cmd_draft_create_transaction.transaction_date' })),
    h('div', { class: 'field' }, h('label', { for: 'q-desc' }, t('add.description')), h('input', { id: 'q-desc', name: 'desc', autocomplete: 'off', 'data-field': 'cmd_draft_create_transaction.description' })),
    h('p', { id: 'q-note', class: 'hint', 'aria-live': 'polite' }),
    h('button', { type: 'submit', class: 'primary' }, t('add.submit')));
  const el = f.elements;
  const ac = (id) => accs.find((a) => a.account_currency_id === id);
  function sync() {
    const type = el.type.value, a = ac(el.acc.value);
    f.querySelector('#q-cat-f').hidden = type === 'transfer';
    f.querySelector('#q-to-f').hidden = type !== 'transfer';
    const kind = type === 'income' ? 'income' : 'expense';
    el.cat.replaceChildren(...catOptions(L, kind, a.currency).map((c) => h('option', { value: c.id }, c.label)));
    f.querySelector('#q-note').textContent = a.can_post ? '' : t('add.via_draft');
    el.amount.dataset.scale = String(fields.scaleOf(a.currency));        // the currency's minor units (JPY 0, CAD 2, BHD 3)
  }
  sync();
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (!f.checkValidity()) { f.reportValidity(); return; }
    const type = el.type.value, a = ac(el.acc.value), amt = el.amount.value.trim();
    const d = el.date.value, desc = el.desc.value.trim() || t(`add.${type}`);
    let counter, other = null;
    if (type === 'transfer') {
      other = ac(el.to.value);
      if (!other || other.currency !== a.currency || other.account_currency_id === a.account_currency_id) return status(t('add.currency_mismatch'), 'error');
      counter = other.ledger_account_id;
    } else {
      counter = el.cat.value;
      if (!counter) return status(t('error.VALIDATION_FAILED', { field: t('add.category') }), 'error');
    }
    const et = type === 'expense' ? 'consumption_expense' : type === 'income' ? 'income' : 'internal_transfer';
    const signed = type === 'income' ? amt : `-${amt}`;                                // movement of the selected account
    const neg = (s) => (s.startsWith('-') ? s.slice(1) : `-${s}`);
    const draft = { account_currency_id: a.account_currency_id, transaction_date: d, economic_type: et,
      amount: signed, counter_ledger_account_id: counter, description: desc };
    try {
      let r;
      if (offlineNow()) throw new api.ApiError(0, 'NETWORK');                       // known offline: no request is tried
      if (a.can_post && (!other || other.can_post)) {
        r = await api.command('post_transaction', { economic_type: et, transaction_date: d, description: desc,
          lines: [{ ledger_account_id: a.ledger_account_id, currency: a.currency, amount: signed },
                  { ledger_account_id: counter, currency: a.currency, amount: neg(signed) }] }, key);
        status(t('add.posted', { id: r.journal_id }), 'ok');
      } else {
        r = await api.command('draft_create_transaction', draft, key);
        status(t('add.drafted', { id: r.plan_id }), 'ok');
        main().append(h('p', {}, h('a', { href: `#/confirm/${r.plan_id}` }, t('add.open_draft'))));
      }
      key = api.newKey();                                                              // the next entry is a new intent
      el.amount.value = ''; el.desc.value = '';
    } catch (e) {
      if (!e || e.code !== 'NETWORK') return fail(e);
      // offline (BR-PWA-3): the Owner's entry is kept on this device as a draft, never a posting, and sent when the
      // connection returns; it is approved on Review like any draft. Nobody else's entry is kept: a member needs a connection.
      if (!offline.active()) return status(t('offline.needs_server'), 'error');
      const label = { type, account: `${a.label} · ${a.currency}`, amount: amt, currency: a.currency, date: d, description: desc };
      try { await offline.addPending('draft_create_transaction', draft, key, label); } catch {
        return status(t('offline.not_saved'), 'error');                               // storage refused: the form keeps the entry
      }
      status(t('offline.queued', { n: await offline.unsent() }), 'ok');
      key = api.newKey(); el.amount.value = ''; el.desc.value = '';
    }
  });
  screen('add.title', f);
}

// ------------------------------------------------------------------------------------------------------- account setup
// Draft-04 C1 W-M01 (open an account) as one screen instead of three generic forms with copied ids: find the institution in
// the registry (or propose it; the Owner verifies it here with an evidence reference), create the account with its
// currencies, declare the opening balances, and add categories for Quick Entry. Every step is the same catalog command the
// generic forms use; nothing is decided here that the database does not check again.
const KINDS = ['bank_deposit', 'cash', 'e_wallet', 'credit_card', 'investment', 'loan_payable', 'loan_receivable', 'other_asset'];
const CURRENCIES = ['CAD', 'USD', 'CNY', 'HKD', 'JPY', 'EUR', 'GBP'];
async function setup() {
  let L;
  try { L = await ledger(true); } catch (e) { screen('setup.title'); return fail(e); }
  const owner = S.tier >= 3;
  let inst = null;                                                      // the chosen institution id
  const found = h('div', { id: 'su-found', role: 'radiogroup', 'aria-label': t('setup.institution') });
  const pick = (list) => {
    found.replaceChildren(...(list.length ? list.map((i, n) => h('label', { class: 'radio' },
      h('input', { type: 'radio', name: 'su-inst', value: i.institution_id, checked: n === 0 ? true : null, onchange: () => { inst = i.institution_id; }, 'data-field': 'cmd_create_account.institution_id' }),
      `${i.display}${i.code ? ` · ${i.code}` : ''} · ${i.jurisdiction || ''}`)) : [h('p', { class: 'empty' }, t('setup.no_match'))]));
    inst = list.length ? list[0].institution_id : null;
  };
  const search = h('form', { class: 'task-form', id: 'su-search', novalidate: true },
    h('div', { class: 'field' }, h('label', { for: 'su-text' }, t('setup.search')), h('input', { id: 'su-text', name: 'text', autocomplete: 'off', required: true, 'data-field': 'q_institutions_search.text' })),
    h('button', { type: 'submit' }, t('setup.find')), found);
  search.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (!search.checkValidity()) { search.reportValidity(); return; }
    try { pick((await api.query('institutions_search', { text: search.elements.text.value.trim(), lang: i18n.current() === 'zh' ? 'zh-CN' : 'en' })).institutions); }
    catch (e) { fail(e); }
  });
  // not in the registry: propose it; the Owner verifies with an evidence reference (Amendment 02 §3 steps 4 and 6)
  const prop = h('form', { class: 'task-form', id: 'su-propose', novalidate: true },
    h('div', { class: 'field' }, h('label', { for: 'su-name' }, t('setup.inst_name')), h('input', { id: 'su-name', name: 'name', required: true, maxlength: 120, 'data-field': 'cmd_propose_institution_candidate.name_en' })),
    h('div', { class: 'field' }, h('label', { for: 'su-jur' }, t('setup.jurisdiction')),
      h('input', { id: 'su-jur', name: 'jur', required: true, value: 'CA', maxlength: 2, autocapitalize: 'characters', 'data-field': 'ui.jurisdiction' })),
    owner ? h('div', { class: 'field' }, h('label', { for: 'su-ev' }, t('setup.evidence_ref')),
      h('input', { id: 'su-ev', name: 'ev', required: true, maxlength: 200, 'data-field': 'cmd_verify_institution.evidence_ref' }), h('p', { class: 'hint' }, t('setup.evidence_hint'))) : '',
    h('button', { type: 'submit' }, t(owner ? 'setup.propose_verify' : 'setup.propose')));
  prop.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (!prop.checkValidity()) { prop.reportValidity(); return; }
    const el = prop.elements, jur = el.jur.value.trim().toUpperCase();
    try {
      const c = await api.command('propose_institution_candidate', { name_en: el.name.value.trim(), jurisdiction: jur, evidence: [{ kind: 'member_declaration' }] });
      let id = c.institution_id || null;
      if (!id && owner) {
        try { id = (await api.command('verify_institution', { candidate_id: c.candidate_id, evidence_ref: el.ev.value.trim(), jurisdiction: jur })).institution_id; }
        catch (e) {
          // R21 (PR #80 review): the proposal is saved; only the verification needs a fresh sign-in. Proposing again reuses the
          // pending candidate (same name and jurisdiction), so the member repeats the same step after signing in
          if (e && e.code === 'REAUTH_REQUIRED') return status(t('setup.verify_reauth'), 'error');
          throw e;
        }
      }
      if (id) { pick([{ institution_id: id, display: el.name.value.trim(), jurisdiction: jur }]); status(t('setup.inst_ready'), 'ok'); }
      else status(t('setup.inst_pending'), 'ok');
    } catch (e) { fail(e); }
  });
  const cur = h('fieldset', { id: 'su-cur' }, h('legend', {}, t('field.currencies')),
    CURRENCIES.map((c, i) => h('label', { class: 'radio' }, h('input', { type: 'checkbox', name: 'cur', value: c, checked: i === 0 ? true : null, 'data-field': 'cmd_create_account.currencies' }), c)),
    h('div', { class: 'field' }, h('label', { for: 'su-cur-other' }, t('setup.other_currency')),
      h('input', { id: 'su-cur-other', name: 'other', maxlength: 3, autocapitalize: 'characters', autocomplete: 'off', 'data-field': 'ui.currency_other' })));
  const acct = h('form', { class: 'task-form', id: 'su-account', novalidate: true },
    h('div', { class: 'field' }, h('label', { for: 'su-kind' }, t('setup.kind')),
      h('select', { id: 'su-kind', name: 'kind', 'data-field': 'cmd_create_account.kind' }, KINDS.map((k) => h('option', { value: k }, t(`kind.${k}`)))),
      h('p', { class: 'hint' }, t('setup.kind_hint'))),
    h('div', { class: 'field' }, h('label', { for: 'su-label' }, t('setup.label')), h('input', { id: 'su-label', name: 'label', required: true, maxlength: 80, 'data-field': 'cmd_create_account.label' })),
    h('div', { class: 'field' }, h('label', { for: 'su-last4' }, t('setup.last4')),
      h('input', { id: 'su-last4', name: 'last4', maxlength: 4, autocapitalize: 'characters', autocomplete: 'off', 'data-field': 'ui.last4' }),
      h('p', { class: 'hint' }, t('setup.last4_hint'))),
    cur,
    h('div', { class: 'field' }, h('label', { for: 'su-open-date' }, t('setup.opening_date')), h('input', { id: 'su-open-date', name: 'odate', type: 'date', value: today(), 'data-field': 'cmd_set_opening.anchor_date' })),
    h('div', { class: 'field' }, h('label', { for: 'su-open-amt' }, t('setup.opening_amount')),
      h('input', { id: 'su-open-amt', name: 'oamt', inputmode: 'decimal', autocomplete: 'off', 'data-field': 'cmd_set_opening.amount' }),
      h('p', { class: 'hint' }, t('setup.opening_hint'))),
    h('button', { type: 'submit', class: 'primary', disabled: entry('bnx.cmd_create_account') ? null : true }, t('setup.create')));
  let akey = api.newKey();
  acct.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (!acct.checkValidity()) { acct.reportValidity(); return; }
    const el = acct.elements;
    const noInst = ['cash', 'other_asset'].includes(el.kind.value);          // the database refuses an institution for these
    if (!inst && !noInst) return status(t('setup.need_institution'), 'error');
    const curs = [...acct.querySelectorAll('input[name=cur]:checked')].map((x) => x.value);
    const other = el.other.value.trim().toUpperCase();
    if (other && !curs.includes(other)) curs.push(other);
    if (!curs.length) return status(t('error.VALIDATION_FAILED', { field: t('field.currencies') }), 'error');
    // the last 4 characters of the account number as printed (digits, or digits and letters such as 542A; ISS-20261204-041)
    const l4 = el.last4.value.trim().toUpperCase();
    if (l4 && !/^[0-9A-Z]{4}$/.test(l4) || l4 && !/[0-9]/.test(l4)) return status(t('error.VALIDATION_FAILED', { field: t('setup.last4') }), 'error');
    try {
      const r = await api.command('create_account', { kind: el.kind.value, label: el.label.value.trim(), ...(noInst ? {} : { institution_id: inst }),
        ...(l4 ? { masked_display: `•••• ${l4}` } : {}), currencies: curs }, akey);
      akey = api.newKey();
      const amt = el.oamt.value.trim();
      if (amt && entry('bnx.cmd_set_opening')) {
        for (const ac of r.account_currencies) {
          await api.command('set_opening', { account_currency_id: ac.account_currency_id, anchor_date: el.odate.value, amount: amt });
        }
      }
      status(t('setup.created', { label: el.label.value.trim() }), 'ok');
      el.label.value = ''; el.oamt.value = ''; el.last4.value = '';
      setup();
    } catch (e) { fail(e); }
  });
  // categories for Quick Entry
  const catf = h('form', { class: 'task-form', id: 'su-cat', novalidate: true },
    h('div', { class: 'field' }, h('label', { for: 'su-ck' }, t('setup.cat_kind')),
      h('select', { id: 'su-ck', name: 'kind', 'data-field': 'cmd_create_category.kind' }, ['expense', 'income'].map((k) => h('option', { value: k }, t(`add.${k}`))))),
    h('div', { class: 'field' }, h('label', { for: 'su-cc' }, t('field.currency')),
      h('select', { id: 'su-cc', name: 'currency', 'data-field': 'cmd_create_category.currency' }, [...new Set([...L.accounts.map((a) => a.currency), 'CAD'])].map((c) => h('option', { value: c }, c)))),
    h('div', { class: 'field' }, h('label', { for: 'su-cen' }, t('setup.cat_name_en')), h('input', { id: 'su-cen', name: 'en', required: true, maxlength: 60, 'data-field': 'cmd_create_category.name_en' })),
    h('div', { class: 'field' }, h('label', { for: 'su-czh' }, t('setup.cat_name_zh')), h('input', { id: 'su-czh', name: 'zh', maxlength: 60, 'data-field': 'cmd_create_category.name_zh' })),
    h('button', { type: 'submit', disabled: entry('bnx.cmd_create_category') ? null : true }, t('setup.add_category')));
  catf.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (!catf.checkValidity()) { catf.reportValidity(); return; }
    const el = catf.elements;
    try {
      await api.command('create_category', { kind: el.kind.value, currency: el.currency.value, name_en: el.en.value.trim(),
        ...(el.zh.value.trim() ? { name_zh: el.zh.value.trim() } : {}) });
      status(t('setup.cat_created'), 'ok');
      setup();
    } catch (e) { fail(e); }
  });
  const accRows = L.accounts.map((a) => ({ account: a.label, currency: a.currency, state: a.state }));
  const catRows = L.categories.map((c) => ({ kind: c.kind, currency: c.currency, name: catName(c, L.categories), ...(L.tax_tags ? { tax_tag_name: c.tax_tag ? tagName(L, c.tax_tag) : null } : {}) }))
    .sort((x, y) => x.kind.localeCompare(y.kind) || x.currency.localeCompare(y.currency) || x.name.localeCompare(y.name));
  screen('setup.title', h('p', { class: 'hint' }, t('setup.explain')),
    h('h2', {}, t('setup.accounts')), accRows.length ? renderTable(accRows, { name: 'accounts' }) : h('p', { class: 'empty' }, t('add.no_accounts')),
    h('h2', {}, t('setup.step_institution')), search, h('details', {}, h('summary', {}, t('setup.not_listed')), prop),
    h('h2', {}, t('setup.step_account')), acct,
    h('h2', {}, t('setup.categories')), catRows.length ? renderTable(catRows, { name: 'categories' }) : h('p', { class: 'empty' }, t('setup.no_categories')), catf,
    taxTagForm(L));
}
// the tax tag of an expense category (BR-TAX-5): its spending shows under the tag in the annual tax summary (RP-17). The
// list of tags comes from the server only while the tax package is on; without it there is no section.
const tagName = (L, code) => { const g = (L.tax_tags || []).find((x) => x.tax_tag === code); return g ? (i18n.current() === 'zh' ? g.name_zh : g.name_en) : code; };
function taxTagForm(L) {
  const cats = L.categories.filter((c) => c.kind === 'expense');
  if (!L.tax_tags || !entry('bnx.cmd_set_category_tax_tag') || !cats.length) return '';
  const multi = new Set(cats.map((c) => c.currency)).size > 1;
  const opts = [...new Set(cats.map((c) => c.currency))].sort().flatMap((cur) => catOptions(L, 'expense', cur).map((o) => ({ ...o, label: multi ? `${o.label} · ${cur}` : o.label })));
  const f = h('form', { class: 'task-form', id: 'su-tag', novalidate: true },
    h('p', { class: 'hint' }, t('setup.tax_tags_hint')),
    h('div', { class: 'field' }, h('label', { for: 'su-tag-cat' }, t('setup.tax_tag_category')),
      h('select', { id: 'su-tag-cat', name: 'cat', required: true, 'data-field': 'cmd_set_category_tax_tag.category_id' },
        h('option', { value: '' }, t('activity.choose_category')), opts.map((o) => h('option', { value: o.id }, o.label)))),
    h('div', { class: 'field' }, h('label', { for: 'su-tag-tag' }, t('setup.tax_tag')),
      h('select', { id: 'su-tag-tag', name: 'tag', 'data-field': 'cmd_set_category_tax_tag.tax_tag' },
        h('option', { value: '' }, t('setup.tax_tag_none')), L.tax_tags.map((g) => h('option', { value: g.tax_tag }, tagName(L, g.tax_tag))))),
    h('button', { type: 'submit' }, t('setup.tax_tag_save')));
  const el = f.elements;
  el.cat.addEventListener('change', () => { const c = cats.find((x) => x.ledger_account_id === el.cat.value); el.tag.value = (c && c.tax_tag) || ''; });
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (!f.checkValidity()) { f.reportValidity(); return; }
    try {
      await api.command('set_category_tax_tag', { category_id: el.cat.value, tax_tag: el.tag.value || null });
      S.ledger = null;
      status(t('setup.tax_tag_saved'), 'ok');
      setup();
    } catch (e) { fail(e); }
  });
  return h('section', { 'aria-labelledby': 'su-tag-h' }, h('h2', { id: 'su-tag-h' }, t('setup.tax_tags')), f);
}

// --------------------------------------------------------------------------------------------------------- activity
// List and calendar of one month (OR-U-03 / C-02): daily counts and per-currency totals of account movements; the day is the
// stored transaction date, so it never shifts with the viewer's time zone; a day drills down to its transactions.
function monthRange(m) {
  const [y, mo] = m.split('-').map(Number);
  const last = new Date(Date.UTC(y, mo, 0)).getUTCDate();
  return { from: `${m}-01`, to: `${m}-${String(last).padStart(2, '0')}`, y, mo, last };
}
const moves = (r) => r.lines.filter((l) => l.account_currency_id);
// what the days and the rows of a list add up to, per currency: money that only went from one of the accounts to another is shown as
// moved ("⇄ CAD 600.00"), never as 0.00; what came in or went out (a fee on a transfer included) is the net. Exact decimals.
const minus = (v) => (String(v).startsWith('-') ? String(v).slice(1) : `-${v}`);
function totals(rows) {
  const net = new Map(), moved = new Map(), put = (m, c, v) => m.set(c, addUp([m.get(c) || '0', v], c));
  for (const r of rows) for (const c of new Set(moves(r).map((l) => l.currency))) {
    const vs = moves(r).filter((l) => l.currency === c).map((l) => String(l.amount));
    const inn = addUp(vs.filter((v) => !v.startsWith('-')), c), out = addUp(vs.filter((v) => v.startsWith('-')).map(minus), c), sum = addUp(vs, c);
    const both = Number(inn) > 0 && Number(out) > 0;
    if (both) put(moved, c, sum.startsWith('-') ? inn : out);
    if (!both || Number(sum) !== 0) put(net, c, sum);
  }
  return [...[...net].map(([c, v]) => `${c} ${v}`), ...[...moved].map(([c, v]) => `⇄ ${c} ${v}`)].join(' · ');
}

async function activity(params) {
  const m = params.get('m') || today().slice(0, 7), mode = params.get('mode') || 'list', day = params.get('day');
  const R = monthRange(m);
  let rows;
  try { rows = (await q('f2_transactions', { date_from: R.from, date_to: R.to, limit: 500 })).rows; } catch (e) { return fail(e); }
  for (const r of rows) S.rows.set(r.journal_id, r);
  const mid = 'act-month';
  const picker = h('div', { class: 'toolbar' }, h('label', { for: mid }, t('activity.month')),
    h('input', { id: mid, type: 'month', value: m, 'data-field': 'ui.month', onchange: (e) => go(`activity?m=${e.target.value}&mode=${mode}`) }),
    h('div', { role: 'group', 'aria-label': t('activity.title') },
      ['list', 'calendar'].map((k) => h('a', { class: 'tab', href: `#/activity?m=${m}&mode=${k}`, 'aria-current': mode === k ? 'page' : null }, t(`activity.${k}`)))));
  let L = null;
  try { L = await ledger(); } catch { /* rows without account names */ }
  const days = (rs) => [...new Set(rs.map((r) => r.transaction_date))].sort().reverse().map((d) => h('section', { class: 'card', 'aria-label': d }, h('h2', { class: 'day' }, icon('calendar'), h('span', {}, d)),
    txRows(rs.filter((r) => r.transaction_date === d), L, { dated: false })));
  const list = (rs) => (rs.length ? h('div', {}, mode === 'calendar' ? h('div', { class: 'card' }, txRows(rs, L, { dated: false })) : days(rs), h('details', {}, h('summary', {}, t('acct.table')), table(rs))) : h('p', { class: 'empty' }, t('activity.none')));
  const table = (rs) => (rs.length ? renderTable(rs.map((r) => ({ date: r.transaction_date, description: r.description, type: r.economic_type,
    amount: totals([r]), corrected: r.corrected, journal_id: r.journal_id })), { caption: t('activity.title'), name: `activity-${m}`, onRow: (r) => go(`tx/${r.journal_id}?d=${(S.rows.get(r.journal_id) || {}).posting_date || r.date}`) })
    : h('p', { class: 'empty' }, t('activity.none')));
  if (mode !== 'calendar') return screen('activity.title', picker, list(rows));
  const byDay = new Map();
  for (const r of rows) { const k = r.transaction_date; byDay.set(k, [...(byDay.get(k) || []), r]); }
  const first = new Date(Date.UTC(R.y, R.mo - 1, 1)).getUTCDay();                       // 0 = Sunday
  const cells = [];
  for (let i = 0; i < first; i++) cells.push(h('li', { class: 'pad', 'aria-hidden': 'true' }));
  for (let dd = 1; dd <= R.last; dd++) {
    const date = `${m}-${String(dd).padStart(2, '0')}`, rs = byDay.get(date) || [];
    cells.push(h('li', { class: rs.length ? 'has' : null, 'data-date': date },
      rs.length ? h('a', { href: `#/activity?m=${m}&mode=calendar&day=${date}`, 'aria-label': t('activity.day', { date, n: rs.length }) },
        h('span', { class: 'd' }, dd), h('span', { class: 'c' }, `${rs.length}×`), h('span', { class: 'tt' }, totals(rs)))
        : h('span', { class: 'd' }, dd)));
  }
  const wd = new Intl.DateTimeFormat(i18n.current() === 'zh' ? 'zh-Hans' : 'en', { weekday: 'short', timeZone: 'UTC' });
  const head = h('div', { class: 'calendar weekdays', 'aria-hidden': 'true' },
    [0, 1, 2, 3, 4, 5, 6].map((i) => h('span', {}, wd.format(new Date(Date.UTC(2023, 0, 1 + i))))));   // 2023-01-01 was a Sunday
  screen('activity.title', picker, head, h('ol', { class: 'calendar', 'aria-label': m }, cells),
    day ? h('section', { 'aria-labelledby': 'dayh' }, h('h2', { id: 'dayh' }, t('activity.day', { date: day, n: (byDay.get(day) || []).length })), list(byDay.get(day) || [])) : '');
}

// Transaction → Edit → Save (BR-PWA-4): a simple two-line entry (one account and one category, or two accounts of one
// currency) can be edited in place; Save asks first (BR-PWA-2) and sends correct_transaction with the replacement, so the
// database writes the correction chain (reversal + replacement, 9051). Any other entry can be reversed.
function editable(r, L) {
  const ls = r.lines || [];
  if (ls.length !== 2 || ls.some((l) => l.masked) || ls[0].currency !== ls[1].currency || Number(ls[0].amount) !== -Number(ls[1].amount)) return null;
  const acOf = (l) => (l.account_currency_id ? L.accounts.find((a) => a.account_currency_id === l.account_currency_id) : null);
  const a0 = acOf(ls[0]), a1 = acOf(ls[1]);
  if (!a0 && !a1) return null;
  const [own, ownLine, other] = a0 ? [a0, ls[0], ls[1]] : [a1, ls[1], ls[0]];
  const otherAcc = a0 && a1 ? a1 : null;
  if (!otherAcc && !['expense', 'income'].includes(other.ledger_kind)) return null;
  return { own, ownLine, other, otherAcc };
}
function editForm(r, ed, L) {
  const cur = ed.own.currency, kind = ed.other.ledger_kind;
  const abs = (v) => String(v).replace(/^-/, '');
  // the stored amount (4 decimals) shown with the currency's minor units when the dropped digits are zeros
  const shown = (v, sc) => { const [i, f = ''] = abs(v).split('.'), k = f.replace(/0+$/, ''); return k.length > sc ? abs(v) : (sc ? `${i}.${k.padEnd(sc, '0')}` : i); };
  const cats = ed.otherAcc ? [] : catOptions(L, kind, cur);
  const pre = ed.otherAcc ? null : (L.categories.find((c) => c.kind === kind && c.currency === cur &&
    (c.name_en === ed.other.ledger_account || c.name_zh === ed.other.ledger_account)) || {}).ledger_account_id;
  const f = h('form', { class: 'task-form card-form', id: 'tx-edit', novalidate: true },
    h('h2', {}, t('activity.edit')),
    h('div', { class: 'field' }, h('label', { for: 'ed-amt' }, t('add.amount')),
      h('input', { id: 'ed-amt', name: 'amount', inputmode: 'decimal', autocomplete: 'off', required: true, value: shown(ed.ownLine.amount, fields.scaleOf(cur)),
        'data-field': 'ui.edit_amount', 'data-unsigned': '1', 'data-scale': String(fields.scaleOf(cur)) })),
    h('div', { class: 'field' }, h('label', { for: 'ed-date' }, t('add.date')),
      h('input', { id: 'ed-date', name: 'date', type: 'date', required: true, value: r.transaction_date, 'data-field': 'cmd_post_transaction.transaction_date' })),
    ed.otherAcc ? h('p', {}, `${t('add.to')}: `, dat(`${ed.otherAcc.label} · ${cur}`))
      : h('div', { class: 'field' }, h('label', { for: 'ed-cat' }, t('add.category')),
        h('select', { id: 'ed-cat', name: 'cat', required: true, 'data-field': 'cmd_draft_create_transaction.counter_ledger_account_id' },
          h('option', { value: '' }, t('activity.choose_category')), cats.map((c) => h('option', { value: c.id, selected: c.id === pre }, c.label)))),
    h('div', { class: 'field' }, h('label', { for: 'ed-desc' }, t('add.description')),
      h('input', { id: 'ed-desc', name: 'desc', required: true, autocomplete: 'off', value: r.description || '', 'data-field': 'ui.edit_description' })),
    h('div', { class: 'field' }, h('label', { for: 'ed-reason' }, t('activity.reason')),
      h('input', { id: 'ed-reason', name: 'reason', required: true, autocomplete: 'off', 'data-field': 'cmd_correct_transaction.reason' })),
    h('p', { class: 'hint' }, t('activity.edit_note')),
    h('button', { type: 'submit', class: 'primary', id: 'ed-save' }, t('activity.save')));
  let key = api.newKey();
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const el = f.elements;
    if (!f.checkValidity()) { f.reportValidity(); return; }
    const amt = el.amount.value.trim(), neg = ed.ownLine.amount.startsWith('-');
    const own = neg ? `-${amt}` : amt, other = neg ? amt : `-${amt}`;
    const counter = ed.otherAcc ? ed.otherAcc.ledger_account_id : el.cat.value;
    const body = { journal_id: r.journal_id, reason: el.reason.value.trim(), replacement: { economic_type: r.economic_type,
      transaction_date: el.date.value, description: el.desc.value.trim(),
      lines: [{ ledger_account_id: ed.own.ledger_account_id, currency: cur, amount: own }, { ledger_account_id: counter, currency: cur, amount: other }] } };
    if (!(await ask('correct', { what: r.description || r.journal_id }))) return status(t('confirm.cancelled'), 'info');
    try {
      const x = await api.command('correct_transaction', body, key);
      key = api.newKey(); S.ledger = null;
      S.flash = [t('activity.edited', { id: x.replacement_journal_id }), 'ok'];
      go(`activity?m=${el.date.value.slice(0, 7)}`);
    } catch (e) { fail(e); }
  });
  return f;
}
async function tx(id, params) {
  // opened from a report, a bookmark or after a reload: the transactions of its day are read first
  const d = params && params.get('d');
  if (!S.rows.has(id) && /^\d{4}-\d\d-\d\d$/.test(d || '')) {
    try { for (const x of (await q('f2_transactions', { date_from: d, date_to: d, limit: 500 })).rows) S.rows.set(x.journal_id, x); } catch (e) { return fail(e); }
  }
  const r = S.rows.get(id);
  if (!r) return go('activity');
  const kids = [renderDetail(r, { name: 'transaction' })];
  if (offlineNow()) kids.push(h('p', { class: 'note', id: 'tx-offline' }, t('offline.no_correction')));   // never corrected offline
  else if (entry('bnx.cmd_correct_transaction') && !r.corrected && !['opening_balance', 'correction_reversal'].includes(r.economic_type)) {
    let L = null;
    try { L = await ledger(); } catch { /* without the account list only a reversal is offered */ }
    const ed = L && editable(r, L);
    if (ed) kids.push(editForm(r, ed, L));
    let key = api.newKey();
    const f = h('form', { class: 'task-form', id: 'tx-reverse' }, h('h2', {}, t('activity.reverse_h')), h('div', { class: 'field' }, h('label', { for: 'rv-reason' }, t('activity.reason')),
      h('input', { id: 'rv-reason', name: 'reason', required: true, 'data-field': 'cmd_correct_transaction.reason' })), h('button', { type: 'submit' }, t('activity.reverse')));
    f.addEventListener('submit', async (ev) => {
      ev.preventDefault();
      if (!(await ask('reverse', { what: r.description || r.journal_id }))) return status(t('confirm.cancelled'), 'info');
      try {
        const x = await api.command('correct_transaction', { journal_id: id, reason: f.elements.reason.value || t('activity.reverse') }, key);
        key = api.newKey(); S.ledger = null;
        status(t('activity.reversed', { id: x.reversal_journal_id }), 'ok');
      } catch (e) { fail(e); }
    });
    kids.push(f);
  }
  if (!offlineNow() && entry('bnx.q_transaction_taxpayer') && r.economic_type !== 'correction_reversal') {
    const box = h('div', { id: 'tx-tax' });
    await txTaxpayer(id, box, r);
    kids.push(box);
  }
  if (entry('bnx.cmd_handoff_prepare') && !offlineNow()) kids.push(h('p', {}, h('a', { href: `#/handoff/prepare?journal_id=${id}` }, t('activity.handoff'))));
  screen('activity.detail', ...kids);
}
// for whom tagged spending counts in the annual tax summary (BR-TAX-5, Owner decision 2026-12-22): the person chosen here,
// else the only owner of the account, else nobody yet. Shown only for a transaction whose category carries a tax tag.
async function txTaxpayer(id, box, r) {
  let x, L;
  try { x = await api.query('transaction_taxpayer', { journal_id: id }); L = await ledger(); } catch { return; }   // no section without the answer
  if (!x.tax_tags.length) return;
  const f = h('form', { class: 'task-form', id: 'tx-taxpayer', novalidate: true }, h('h2', {}, t('activity.tax_h')),
    h('p', {}, `${t('activity.tax_tags')}: ${x.tax_tags.map((g) => tagName(L, g)).join(', ')}`),
    h('p', { id: 'tx-tax-now' }, x.taxpayer_party_id ? tn(`activity.tax_${x.assignment_basis}`, { name: dat(x.taxpayer_name) }) : t('activity.tax_unassigned')),
    r.corrected || !entry('bnx.cmd_set_transaction_taxpayer') ? '' : [
      h('div', { class: 'field' }, h('label', { for: 'tx-tax-who' }, t('activity.tax_person')),
        h('select', { id: 'tx-tax-who', name: 'who', 'data-field': 'cmd_set_transaction_taxpayer.taxpayer_party_id' },
          h('option', { value: '' }, t('activity.tax_by_owner')),
          x.taxpayers.map((p) => h('option', { value: p.party_id, class: 'data', selected: x.assignment_basis === 'assigned' && p.party_id === x.taxpayer_party_id }, p.display_name)))),
      h('p', { class: 'hint' }, t('activity.tax_hint')),
      h('button', { type: 'submit' }, t('activity.tax_save'))]);
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    try {
      await api.command('set_transaction_taxpayer', { journal_id: id, taxpayer_party_id: f.elements.who.value || null });
      status(t('activity.tax_saved'), 'ok');
      await txTaxpayer(id, box, r);
    } catch (e) { fail(e); }
  });
  box.replaceChildren(f);
}

// ------------------------------------------------------------------------------------------------------------ review
async function review() {
  let r, props = [];
  try { r = await q('review_queue'); } catch (e) { return fail(e); }
  // offline: what waits is listed from the last sync; approving needs the server (no offline approval, BR-PWA-3)
  if (offlineNow()) {
    return screen('review.title', h('p', { class: 'note', id: 'review-offline' }, t('offline.no_approval')),
      r.plans.length ? renderTable(r.plans.map((p) => ({ kind: p.kind, items: p.item_count, origin: p.origin_channel, hold_reasons: (p.hold_reasons || []).map(holdStr).join(', ') })),
        { caption: t('review.title'), name: 'review' }) : h('p', { class: 'empty' }, t('review.none')));
  }
  if (entry('bnx.q_account_proposals') && entry('bnx.cmd_resolve_account_proposal')) {
    try { props = (await q('account_proposals', { state: 'PROPOSED' })).proposals; } catch (e) { fail(e); }
  }
  const plans = r.plans.map((p) => ({ kind: p.kind, items: p.item_count, origin: p.origin_channel, approvable_by_me: p.approvable_by_me,
    hold_reasons: (p.hold_reasons || []).map(holdStr).join(', '), plan_id: p.plan_id }));
  const rec = await recurringReview();
  screen('review.title', ...(props.length ? [h('h2', {}, t('review.accounts')), ...props.map(proposalCard)] : []), ...rec,
    plans.length ? renderTable(plans, { caption: t('review.title'), name: 'review', onRow: (p) => go(`confirm/${p.plan_id}`) })
    : (props.length || rec.length ? '' : h('p', { class: 'empty' }, t('review.none'))),
    entry('bnx.q_r30_review_queue') ? h('ul', { class: 'links' }, taskLinks(['bnx.q_r30_review_queue'])) : '',
    entry('bnx.q_account_drafts') && entry('bnx.cmd_approve_plan') ? h('ul', { class: 'links' }, h('li', {}, h('a', { href: '#/batch', id: 'rv-batch' }, icon('review'), h('span', {}, t('batch.title'))))) : '');
}

// G5 (9055): batch approval of one account's drafts. The list shows each draft waiting for approval with its statement period,
// printed balances, holds and the reviewer AI's verdict on its current version. Ticked by default and approvable together are
// only drafts the database marks batch_eligible (no hold, validated, the member can post, a current reviewer verdict PASS).
// Approving calls approve_plan once per draft, oldest period first, with the plan hash and scope digest the list showed: the
// database checks every draft exactly as on the single Confirm screen (C-04: the member approves, in the app).
async function batch(params) {
  if (offlineNow()) return screen('batch.title', h('p', { class: 'note' }, t('offline.no_approval')));
  let L;
  try { L = await ledger(); } catch (e) { return fail(e); }
  const accs = L.accounts.filter((a) => a.state === 'active');
  const acid = params.get('ac') || '';
  const pick = h('select', { id: 'bt-account', onchange: (e) => go(`batch?ac=${e.target.value}`), 'data-field': 'ui.account' },
    h('option', { value: '' }, t('batch.choose')),
    accs.map((a) => h('option', { value: a.account_currency_id, class: 'data', selected: a.account_currency_id === acid }, `${a.label} · ${a.currency}`)));
  const head = [h('p', { class: 'hint' }, t('batch.explain')), h('div', { class: 'field' }, h('label', { for: 'bt-account' }, t('batch.account')), pick)];
  if (!acid) return screen('batch.title', ...head);
  let r;
  try { r = await api.query('account_drafts', { account_currency_id: acid }); } catch (e) { return fail(e); }
  if (!r.drafts.length) return screen('batch.title', ...head, h('p', { class: 'empty' }, t('batch.none')));
  const verdict = (d) => !d.review ? t('batch.not_reviewed') : `${i18n.value(d.review.verdict)}${d.review.current ? '' : ` (${t('batch.old_version')})`}`;
  const rows = r.drafts.map((d) => {
    const cb = h('input', { type: 'checkbox', name: 'plan', value: d.plan_id, checked: d.batch_eligible, disabled: !d.batch_eligible, 'data-field': 'ui.select',
      'aria-label': d.statement ? `${d.statement.period_from}..${d.statement.period_to}` : d.plan_id });
    const res = h('span', { class: 'bt-result', 'data-plan': d.plan_id });
    return { d, cb, res, tr: h('tr', {},
      h('td', {}, cb),
      h('td', { 'data-label': t('batch.period') }, d.statement ? `${d.statement.period_from} .. ${d.statement.period_to}` : codeNode(d.kind)),
      h('td', { 'data-label': t('batch.lines') }, String(d.line_count)),
      h('td', { 'data-label': t('batch.balances') }, d.statement ? `${d.statement.printed_opening} → ${d.statement.printed_closing}` : ''),
      h('td', { 'data-label': t('batch.holds') }, (d.hold_reasons || []).map(holdStr).join(', ') || (d.validated ? '' : t('batch.not_validated'))),
      h('td', { 'data-label': t('batch.review') }, d.review && d.review.note_ref
        ? h('a', { href: d.review.note_ref, target: '_blank', rel: 'noopener noreferrer' }, verdict(d)) : verdict(d)),
      h('td', { 'data-label': t('batch.open') }, h('a', { href: `#/confirm/${d.plan_id}` }, t('batch.open')), ' ', res)) };
  });
  const count = () => rows.filter((x) => x.cb.checked).length;
  const btn = h('button', { type: 'button', id: 'bt-approve', class: 'primary' }, t('batch.approve', { n: count() }));
  rows.forEach((x) => x.cb.addEventListener('change', () => { btn.textContent = t('batch.approve', { n: count() }); btn.disabled = !count(); }));
  btn.disabled = !count();
  btn.addEventListener('click', async () => {
    if (!(await ask('batch', { n: count() }))) return status(t('confirm.cancelled'), 'info');
    btn.disabled = true;
    let ok = 0, bad = 0;
    for (const x of rows.filter((y) => y.cb.checked)) {                  // oldest period first, as listed
      try {
        await api.command('approve_plan', { plan_id: x.d.plan_id, plan_hash: x.d.plan_hash, scope_digest: x.d.scope_digest }, api.newKey());
        x.res.textContent = t('batch.done'); x.res.className = 'bt-result st st-approved'; x.cb.checked = false; x.cb.disabled = true; ok++;
      } catch (e) {
        x.res.textContent = errText(e); x.res.className = 'bt-result st st-void'; bad++;
      }
    }
    status(t('batch.result', { ok, bad }), bad ? 'error' : 'ok');
  });
  screen('batch.title', ...head,
    h('p', {}, `${r.account_label || ''}${r.account_reference_display ? ` · ${r.account_reference_display}` : ''} · ${r.account_currency || ''}`),
    h('div', { class: 'table' }, h('div', { class: 'scroll', tabindex: '0', role: 'region', 'aria-label': t('batch.title') },
      h('table', { class: 'cards', id: 'bt-table' }, h('caption', {}, t('batch.title')), h('thead', {}, h('tr', {},
        ['batch.pick', 'batch.period', 'batch.lines', 'batch.balances', 'batch.holds', 'batch.review', 'batch.open'].map((k) => h('th', { scope: 'col' }, t(k))))),
        h('tbody', {}, rows.map((x) => x.tr))))),
    h('p', { class: 'hint' }, t('batch.only_pass')), h('p', { class: 'toolbar' }, btn));
}

// Recurring charges to confirm (V2.1 CR-07, BR-RCR-1): series an AI connection or the app proposed from posted charges or bills.
// The Owner confirms or rejects the ticked ones in one batch (all or nothing in the database); nothing is a series, and no
// reminder appears, until confirmed here. The expected amount and the terms (tolerance, grace days, reminder lead days) can be
// changed per series before confirming (Owner decision 2026-12-16); only the changed ones are sent with the confirmation.
async function recurringReview() {
  if (!(entry('bnx.q_recurring_series') && entry('bnx.cmd_review_recurring_series') && S.me.role === 'owner')) return [];
  let r;
  try { r = await api.query('recurring_series', { status: 'proposed', lang: lng() }); } catch (e) { fail(e); return []; }
  if (!r.series.length) return [];
  const rows = r.series.map((x) => {
    const cb = h('input', { type: 'checkbox', name: 'series', value: x.series_id, checked: true, 'aria-label': x.payee, 'data-field': 'ui.select' });
    // one input per editable term, keyed by the command's field name, with the proposed value
    const term = (key, label, value, attrs) => h('input', { class: 'rc-term', 'data-term': key, value: String(value), size: 6,
      'aria-label': `${t(label)}: ${x.payee}`, ...attrs });
    const ed = {
      expected_amount: term('expected_amount', 'recurring.expected', x.expected_amount, { inputmode: 'decimal', 'data-field': 'ui.term' }),
      tolerance_pct: term('tolerance_pct', 'recurring.tolerance', x.tolerance_pct, { inputmode: 'decimal', 'data-field': 'ui.term_pct' }),
      grace_days: term('grace_days', 'recurring.grace', x.grace_days, { inputmode: 'numeric', 'data-field': 'ui.term_days' }),
      lead_days: term('lead_days', 'recurring.lead', x.lead_days, { inputmode: 'numeric', 'data-field': 'ui.term_days' }),
    };
    const orig = { expected_amount: x.expected_amount, tolerance_pct: x.tolerance_pct, grace_days: x.grace_days, lead_days: x.lead_days };
    const changed = () => Object.fromEntries(Object.entries(ed).map(([k, el]) => [k, el.value.trim()]).filter(([k, v]) => v !== String(orig[k])));
    const lab = (k, el) => h('label', { class: 'term' }, h('span', {}, t(k)), ' ', el);
    return { x, cb, changed, tr: h('tr', { 'data-series': x.series_id },
      h('td', {}, cb),
      h('td', { 'data-label': t('recurring.payee') }, x.payee),
      h('td', { 'data-label': t('recurring.account') }, `${x.account_label} · ${x.currency}`),
      h('td', { 'data-label': t('recurring.cadence') }, t(`cadence.${x.cadence}`, { n: x.interval_days })),
      h('td', { 'data-label': t('recurring.first_due') }, x.first_due),
      h('td', { 'data-label': t('recurring.expected'), class: 'n' }, ed.expected_amount, x.category ? ` · ${x.category}` : ''),
      h('td', { 'data-label': t('recurring.terms') }, lab('recurring.tolerance', ed.tolerance_pct), lab('recurring.grace', ed.grace_days),
        lab('recurring.lead', ed.lead_days)),
      h('td', { 'data-label': t('recurring.evidence') }, t('recurring.evidence_value', { n: x.source_journal_ids.length, d: x.source_document_count })),
      h('td', { 'data-label': t('recurring.by') }, t(`recurring.by.${x.proposed_by}`))) };
  });
  const picked = () => rows.filter((y) => y.cb.checked);
  const ok = h('button', { type: 'button', id: 'rc-confirm', class: 'primary' }, t('recurring.confirm', { n: rows.length }));
  const no = h('button', { type: 'button', id: 'rc-reject' }, t('recurring.reject', { n: rows.length }));
  const relabel = () => { const n = picked().length; ok.textContent = t('recurring.confirm', { n }); no.textContent = t('recurring.reject', { n }); ok.disabled = no.disabled = !n; };
  rows.forEach((y) => y.cb.addEventListener('change', relabel));
  const decide = async (decision) => {
    const sel = picked();
    if (!sel.length) return;
    if (!(await ask(`recurring_${decision}`, { n: sel.length }))) return status(t('confirm.cancelled'), 'info');
    ok.disabled = no.disabled = true;
    try {
      const res = await api.command('review_recurring_series', { decisions: sel.map((y) => ({ ...(decision === 'confirm' ? y.changed() : {}),
        series_id: y.x.series_id, decision })) }, api.newKey());
      const n = res.results.filter((z) => z.status === 'active').length;
      status(t('recurring.done', { n, r: res.results.length - n }), 'ok');
      review();
    } catch (e) { relabel(); fail(e); }
  };
  ok.addEventListener('click', () => decide('confirm'));
  no.addEventListener('click', () => decide('reject'));
  return [h('h2', {}, t('recurring.title')), h('p', { class: 'hint' }, t('recurring.explain')), h('p', { class: 'hint' }, t('recurring.edit')),
    h('div', { class: 'table' }, h('div', { class: 'scroll', tabindex: '0', role: 'region', 'aria-label': t('recurring.title') },
      h('table', { class: 'cards', id: 'rc-table' }, h('caption', {}, t('recurring.title')), h('thead', {}, h('tr', {},
        ['recurring.pick', 'recurring.payee', 'recurring.account', 'recurring.cadence', 'recurring.first_due', 'recurring.expected', 'recurring.terms',
          'recurring.evidence', 'recurring.by'].map((k) => h('th', { scope: 'col' }, t(k))))),
        h('tbody', {}, rows.map((y) => y.tr))))),
    h('p', { class: 'toolbar' }, ok, no)];
}

// An account the AI read from a statement (OD-ACC-1, two-step approval): approving creates the account, sets the opening balance
// printed on that statement and lets the proposing AI connection see the account, so it can submit the statement next.
function proposalCard(p) {
  const id = `ap-${p.proposal_id.slice(0, 8)}`;
  const f = h('form', { class: 'task-form proposal', id, 'data-proposal': p.proposal_id, novalidate: true },
    h('p', {}, h('strong', {}, `${p.institution || p.institution_code || '?'} · ${t(`kind.${p.suggested_kind || 'bank_deposit'}`)} · ${p.reference_display || ''} · ${(p.currencies || []).join(', ')}`)),
    (p.holder_names || []).length ? h('p', { class: 'hint' }, t('proposal.holders', { names: p.holder_names.join('; ') })) : '',
    p.origin_client ? h('p', { class: 'hint' }, t('proposal.from', { client: p.origin_client })) : '',
    h('div', { class: 'field' }, h('label', { for: `${id}-label` }, t('proposal.label')),
      h('input', { id: `${id}-label`, name: 'label', value: p.suggested_label || '', required: true, maxlength: 80, 'data-field': 'cmd_resolve_account_proposal.label' })),
    p.opening ? h('p', {}, h('label', { class: 'check' }, h('input', { type: 'checkbox', name: 'opening', checked: true, 'data-field': 'cmd_resolve_account_proposal.set_opening' }),
      h('span', {}, t('proposal.set_opening', { amount: p.opening.amount, date: p.opening.anchor_date })))) : '',
    p.origin_client ? h('p', {}, h('label', { class: 'check' }, h('input', { type: 'checkbox', name: 'grant', checked: true, 'data-field': 'cmd_resolve_account_proposal.grant_connection' }),
      h('span', {}, t('proposal.grant', { client: p.origin_client })))) : '',
    h('p', { class: 'toolbar' }, h('button', { type: 'submit', class: 'primary' }, t('proposal.approve')),
      h('button', { type: 'button', onclick: async () => {
        try { await api.command('resolve_account_proposal', { proposal_id: p.proposal_id, action: 'reject' }); status(t('proposal.rejected'), 'ok'); review(); }
        catch (e) { fail(e); }
      } }, t('proposal.reject'))));
  let key = api.newKey();
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (!f.checkValidity()) { f.reportValidity(); return; }
    const el = f.elements;
    try {
      await api.command('resolve_account_proposal', { proposal_id: p.proposal_id, action: 'approve', label: el.label.value.trim(),
        ...(el.opening ? { set_opening: el.opening.checked ? 'true' : 'false' } : {}),
        ...(el.grant ? { grant_connection: el.grant.checked ? 'true' : 'false' } : {}) }, key);
      key = api.newKey(); S.ledger = null;
      status(t('proposal.approved', { label: el.label.value.trim() }), 'ok'); review();
    } catch (e) { fail(e); }
  });
  return f;
}

// Draft Confirm (C-01/C-04; UA §12.3 Mode H): the PWA review screen is the guaranteed confirmation path. A sealed link from an
// AI host carries the plan hash and scope digest it was made for (h, s); approval always sends the version the screen shows,
// and a link whose seal no longer matches cannot approve until the member has reviewed the current version.
async function confirm(planId, params) {
  if (offlineNow()) return screen('confirm.title', h('p', { class: 'note', id: 'confirm-offline' }, t('offline.no_approval')));
  let d;
  try { d = await api.query('draft_get_for_confirmation', { plan_id: planId }); } catch (e) { return fail(e); }
  const sealH = params.get('h'), sealS = params.get('s');
  const sealed = sealH || sealS ? sealH === d.plan_hash && sealS === d.scope_digest : null;
  const zh = i18n.current() === 'zh';
  const lname = (l) => (zh ? l.ledger_account_name_zh : l.ledger_account_name) || l.ledger_account_name || '';
  // 9049 (ISS-014): a line standing for a posted hand entry says so; it posts nothing itself
  const items = d.items.map((it) => ({ seq: it.seq, date: it.payload.transaction_date, type: it.economic_type,
    description: it.payload.matches_journal_id ? `${it.payload.description} — ${t('confirm.matched')}` : it.payload.description,
    lines: it.lines.map((l) => `${lname(l)} ${l.amount} ${l.currency}`.trim()).join(' / ') }));
  const st = d.statement;
  const kids = [h('dl', { class: 'detail' },
    h('dt', {}, t('confirm.account')), h('dd', { id: 'cf-account' }, `${d.account_label || '?'}${d.account_reference_display ? ` · ${d.account_reference_display}` : ''} · ${d.account_currency || ''}`),
    ...(st ? [h('dt', {}, t('confirm.statement')), h('dd', { id: 'cf-statement' }, t('confirm.statement_line', { from: st.period_from, to: st.period_to,
      opening: st.printed_opening, closing: st.printed_closing, lines: st.line_count }))] : []),
    h('dt', {}, i18n.label('kind')), h('dd', {}, codeNode(d.kind)),
    h('dt', {}, i18n.label('state')), h('dd', {}, h('span', { id: 'cf-state', class: `st st-${d.state}` }, codeNode(d.state, { words: true }))),
    h('dt', {}, i18n.label('plan_hash')), h('dd', { class: 'mono' }, dat(d.plan_hash))),
  h('h2', {}, t('confirm.items')), renderTable(items, { caption: t('confirm.items'), name: `draft-${planId}` })];
  if ((d.hold_reasons || []).length) {
    kids.push(h('p', { class: 'status error' }, tn('confirm.held', { reasons: d.hold_reasons.flatMap((c, i) => [i ? ', ' : '', holdText(c)]) })));
    // 9046 (F-LIVE-1): each hold as a sentence, with where the database found it (the text in brackets of its check)
    const vr = d.validation_result || {};
    const where = (code) => {
      const v = Object.values(vr).find((x) => typeof x === 'string' && (x === `HOLD:${code}` || x.startsWith(`HOLD:${code} `)));
      const m = v && v.match(/\((.*)\)$/);
      return m ? m[1] : '';
    };
    kids.push(h('ul', { id: 'cf-holds', class: 'holds' }, d.hold_reasons.map((c) => h('li', {},
      holdText(c), where(c) ? h('span', { class: 'mono data' }, ` (${where(c)})`) : ''))));
  }
  if (d.reviewable_by_me && st && entry('bnx.cmd_review_statement_items')) kids.push(await reviewLines(d));
  const waiting = d.state === 'frozen';                                  // 9048: only this version may still be approved
  if (sealed === true && waiting) kids.push(h('p', { class: 'status ok' }, t('confirm.sealed_ok')));
  let ack = sealed !== false;
  if (sealed === false && waiting) {
    const cb = h('input', { type: 'checkbox', id: 'ack', 'data-field': 'ui.ack', onchange: (e) => { ack = e.target.checked; btn.disabled = !ack || !d.approvable_by_me; } });
    kids.push(h('p', { class: 'status error', role: 'alert' }, t('confirm.sealed_changed')), h('p', {}, cb, ' ', h('label', { for: 'ack' }, t('confirm.review_current'))));
  }
  // 9048 (OD-LIVE-4): a version that no longer waits for approval shows its state as a banner, never a dead button;
  // after Approve the button becomes the banner (approved, posting) and the screen follows the plan until it is posted
  const banner = h('p', { id: 'cf-banner', class: 'state-banner', role: 'status', 'aria-live': 'polite', hidden: true });
  const showState = (x) => {
    const posting = ['approved', 'executing', 'sealed'].includes(x.state);
    const k = x.posted ? 'posted' : posting ? 'posting' : ['superseded', 'stale', 'suspended', 'void'].includes(x.state) ? x.state : null;
    banner.className = `state-banner sb-${x.posted ? 'posted' : posting ? 'posting' : 'closed'}`;
    banner.textContent = k ? t(`confirm.state.${k}`, { at: i18n.fmtTime(x.approved_at),
      v: x.posted_ledger_version ?? '' }) : (i18n.current() === 'en' ? (x.state_meaning || x.state) : i18n.value(x.state, { words: true }));
    banner.hidden = false;
    const sp = document.getElementById('cf-state');
    if (sp) { sp.className = `st st-${x.state}`; sp.replaceChildren(codeNode(x.state, { words: true })); }
  };
  const follow = async (tries) => {
    for (let i = 0; i < tries; i++) {
      await new Promise((r) => setTimeout(r, 2000));
      if (!banner.isConnected) return;                                   // the member left the screen
      let x; try { x = await api.query('draft_get_for_confirmation', { plan_id: planId }); } catch { continue; }
      showState(x);
      if (!['approved', 'executing', 'sealed'].includes(x.state)) return;
    }
  };
  kids.push(banner);
  let key = api.newKey();
  let wd = null;
  const btn = h('button', { type: 'button', id: 'cf-approve', class: 'primary', disabled: !d.approvable_by_me || !ack, onclick: async () => {
    btn.disabled = true;
    try {
      await api.command('approve_plan', { plan_id: d.plan_id, plan_hash: d.plan_hash, scope_digest: d.scope_digest }, key);
      key = api.newKey();
      btn.remove(); if (wd) wd.remove();
      status(t('confirm.approved'), 'ok');
      showState({ ...d, state: 'approved', posted: false, approved_at: new Date().toISOString() });
      follow(30);
    } catch (e) { btn.disabled = !d.approvable_by_me || !ack; fail(e); }
  } }, t('confirm.approve'));
  if (waiting) {
    if (entry('bnx.cmd_approve_plan')) kids.push(btn);
    if (!d.approvable_by_me) kids.push(h('p', { class: 'hint' }, t('confirm.not_yours')));
  } else {
    showState(d);
    if (['approved', 'executing', 'sealed'].includes(d.state)) follow(30);
  }
  if (entry('bnx.cmd_draft_withdraw') && d.created_by === S.me.member_id && ['frozen', 'stale', 'suspended'].includes(d.state)) {
    wd = h('button', { type: 'button', onclick: async () => {
      if (!(await ask('withdraw'))) return status(t('confirm.cancelled'), 'info');
      try { await api.command('draft_withdraw', { plan_id: d.plan_id }); status(t('task.done'), 'ok'); } catch (e) { fail(e); }
    } }, t('confirm.withdraw'));
    kids.push(wd);
  }
  screen('confirm.title', ...kids);
}

// G3 (9046, F-LIVE-2): line review of a statement draft. Per line the member picks a category or the other household
// account (transfer, card payment) and ticks "reviewed" where the AI was unsure; the database makes a new version, which
// this screen then shows for approval. Dates, amounts and descriptions are the statement's and cannot change here.
async function reviewLines(d) {
  let L;
  try { L = await ledger(); } catch { return h('p', { class: 'hint' }, t('review_lines.unavailable')); }
  const cur = d.account_currency;
  const own = (L.accounts.find((a) => a.account_currency_id === d.account_currency_id) || {}).ledger_account_id;
  const choices = [
    ...catOptions(L, 'expense', cur).map((o) => ({ id: o.id, label: `${t('review_lines.expense')}: ${o.label}` })),
    ...catOptions(L, 'income', cur).map((o) => ({ id: o.id, label: `${t('review_lines.income')}: ${o.label}` })),
    ...L.accounts.filter((a) => a.currency === cur && a.ledger_account_id !== own)
      .map((a) => ({ id: a.ledger_account_id, label: `${t('review_lines.account')}: ${a.label}` }))];
  const rows = d.items.map((it) => {
    const p = it.payload || {};
    const orig = p.counter_ledger_account_id || ((it.lines || []).find((l) => l.ledger_account_id !== own) || {}).ledger_account_id || '';
    const sel = p.matches_journal_id ? h('span', { class: 'hint', 'data-seq': it.seq, 'data-orig': '' }, t('confirm.matched')) : h('select', { 'data-seq': it.seq, 'data-orig': orig, 'data-field': 'ui.account', 'aria-label': t('review_lines.choice_for', { seq: it.seq }) },
      h('option', { value: '' }, '—'), choices.map((c) => h('option', { value: c.id, selected: c.id === orig }, c.label)));
    const cb = p.needs_review ? h('input', { type: 'checkbox', 'data-seq': it.seq, 'aria-label': t('review_lines.reviewed_for', { seq: it.seq }), 'data-field': 'ui.select' }) : null;
    // F-LIVE-8: a line the AI marked stands out, and its type shows (a card payment posted as an expense "refund" is visible)
    return { sel, cb, tr: h('tr', { class: p.needs_review ? 'flagged' : null, 'data-seq': it.seq }, h('td', {}, String(it.seq)),
      h('td', {}, p.transaction_date || ''),
      h('td', {}, p.description || '', p.needs_review ? h('div', { class: 'flag' }, t('review_lines.flagged')) : ''),
      h('td', { class: 'num' }, p.amount || ''), h('td', { class: 'mono' }, it.economic_type || ''), h('td', {}, sel),
      h('td', {}, cb ? h('label', {}, cb, ' ', t('review_lines.reviewed')) : '')) };
  });
  let key = api.newKey();
  let armed = '';   // F-LIVE-8: lines ticked Reviewed but left as the AI proposed need a second click
  const save = h('button', { type: 'button', class: 'primary', onclick: async () => {
    const kept = rows.filter((r) => r.cb && r.cb.checked && r.sel.value === r.sel.dataset.orig).map((r) => r.sel.dataset.seq).join(', ');
    if (kept && kept !== armed) {
      armed = kept;
      return status(t('review_lines.confirm_keep', { seqs: kept }), 'error');
    }
    const changes = [];
    for (const r of rows) {
      const c = { seq: Number(r.sel.dataset.seq) };
      if (r.sel.value && r.sel.value !== r.sel.dataset.orig) c.counter_ledger_account_id = r.sel.value;
      if (r.cb && r.cb.checked) c.reviewed = true;
      if (Object.keys(c).length > 1) changes.push(c);
    }
    if (!changes.length) return status(t('review_lines.nothing'), 'info');
    try {
      save.disabled = true;
      const res = await api.command('review_statement_items', { plan_id: d.plan_id, plan_hash: d.plan_hash, changes }, key);
      key = api.newKey();
      status(t('review_lines.saved'), 'ok');
      location.hash = `#/confirm/${encodeURIComponent(res.plan_id)}`;
    } catch (e) { save.disabled = false; fail(e); }
  } }, t('review_lines.save'));
  return h('section', { id: 'cf-review', 'aria-labelledby': 'cf-review-h' }, h('h2', { id: 'cf-review-h' }, t('review_lines.title')),
    h('p', { class: 'hint' }, t('review_lines.hint')),
    h('table', {}, h('caption', {}, t('review_lines.title')),
      h('thead', {}, h('tr', {}, ['#', t('review_lines.date'), t('review_lines.description'), t('review_lines.amount'), t('review_lines.type'),
        t('review_lines.choice'), t('review_lines.reviewed')].map((x) => h('th', { scope: 'col' }, x)))),
      h('tbody', {}, rows.map((r) => r.tr))), save);
}

// ----------------------------------------------------------------------------------------------------------- reports
async function reports() {
  if (offlineNow()) return screen('reports.title', h('p', { class: 'note', id: 'reports-offline' }, t('offline.no_reports')));
  const kids = [];
  const old = h('ul', { class: 'links' });
  if (entry('bnx.q_report')) kids.push(h('ul', { class: 'links', id: 'report-list' }, Object.keys(RP).filter(reportOn).map((c) =>
    h('li', {}, h('a', { href: `#/report/${c}`, 'data-report': c }, icon(RP[c].icon), h('span', {}, t(`report.${c}`)))))));
  const fam = ['q_f1_balances', 'q_f2_transactions', 'q_f3_income_expense', 'q_f4_investments', 'q_f5_networth', 'q_f6_cards', 'q_f7_reconciliation',
    'q_cashflow_statement', 'q_r28_loan_position', 'q_evidence_trace'].map((n) => `bnx.${n}`).filter((n) => entry(n));
  old.append(...fam.map((n) => h('li', {}, h('a', { href: `#/task/${n}` }, icon(taskIcon(n)), h('span', {}, t(`task.${n}`))))));
  if (fam.length) kids.push(kids.length ? h('details', { id: 'reports-old' }, h('summary', {}, t('reports.more')), old) : old);
  if (entry('bnx.cmd_create_report_snapshot')) {
    let key = api.newKey();
    const f = h('form', { class: 'task-form inline' }, h('div', { class: 'field' }, h('label', { for: 'snap-asof' }, t('reports.as_of')),
      h('input', { id: 'snap-asof', name: 'as_of', type: 'date', value: today(), required: true, 'data-field': 'q_report.as_of' })), h('button', { type: 'submit' }, t('reports.create')));
    f.addEventListener('submit', async (ev) => {
      ev.preventDefault();
      try {
        // 9091: a new snapshot's document is rendered in the language chosen here (archived snapshots keep theirs)
        const r = await api.command('create_report_snapshot', { report_code: 'R-BAL', as_of: f.elements.as_of.value, language: i18n.current() }, key);
        key = api.newKey(); status(t('reports.created', { id: r.snapshot_id }), 'ok'); reports();
      } catch (e) { fail(e); }
    });
    kids.push(h('h2', {}, t('reports.snapshot')), f);
  }
  if (entry('bnx.q_snapshot_list')) {
    try {
      const r = await api.query('snapshot_list', {});
      const list = (r.snapshots || r.rows || []).map((s) => ({ report: s.report_code, as_of: s.as_of || (s.filters && s.filters.as_of), status: s.status,
        ledger_version: s.ledger_version, snapshot_id: s.snapshot_id || s.id }));
      kids.push(h('h2', {}, t('reports.snapshots')), renderTable(list, { caption: t('reports.snapshots'), name: 'snapshots',
        onRow: (s) => window.open(`/api/v1/artifacts/${s.snapshot_id}`, '_blank', 'noopener') }));
    } catch (e) { fail(e); }
  }
  screen('reports.title', ...kids);
}

// One report of the catalog, written to be read on a phone (Owner 2026-12-24): the totals per currency, one entry per row with its main
// figure and the others below it by name, what is missing in words, the transactions behind a figure on request, and the complete table
// with CSV last. The figures are the server's (js/reports.js says which is which); identifiers stay in the table's second step.
const reportOn = (c) => Object.hasOwn(RP, c) && (!RP[c].flag || !S.me.features || (S.me.features.CRA !== false && S.me.features[RP[c].flag] !== false));
const isoDay = (v, or) => (/^\d{4}-\d\d-\d\d$/.test(v || '') ? v : or);
const named = (prefix, code) => (i18n.has(`${prefix}.${code}`) ? t(`${prefix}.${code}`) : codeNode(code, { words: true }));
async function reportScreen(code, params) {
  if (!entry('bnx.q_report') || !reportOn(code)) return screen('task.not_found');
  if (offlineNow()) return screen('reports.title', h('p', { class: 'note', id: 'reports-offline' }, t('offline.no_reports')));
  const rp = RP[code], kind = rp.kind, now = today(), y = Number(now.slice(0, 4));
  const back = h('p', {}, h('a', { href: '#/reports' }, t('reports.all')));
  let people = [];
  if (kind === 'tax' && entry('bnx.q_consent_choices')) try { people = (await api.query('consent_choices')).taxpayers; } catch { /* no person to choose */ }
  const v = kind === 'point' ? { as_of: isoDay(params.get('as_of'), now) }
    : kind === 'period' ? { date_from: isoDay(params.get('date_from'), `${now.slice(0, 7)}-01`), date_to: isoDay(params.get('date_to'), now) }
      : { tax_year: /^\d{4}$/.test(params.get('tax_year') || '') ? params.get('tax_year') : String(y - 1), taxpayer_party_id: params.get('taxpayer_party_id') || (people[0] || {}).party_id || '' };
  const to = (x) => `#/report/${code}?${new URLSearchParams(x)}`;
  // the period: usual ones by one tap, any other by its dates
  const pm = new Date(Date.UTC(y, Number(now.slice(5, 7)) - 2, 1)).toISOString().slice(0, 7), P = monthRange(pm);
  const quick = kind === 'period' ? [['month', { date_from: `${now.slice(0, 7)}-01`, date_to: now }], ['last_month', { date_from: P.from, date_to: P.to }],
    ['year', { date_from: `${y}-01-01`, date_to: now }], ['last_year', { date_from: `${y - 1}-01-01`, date_to: `${y - 1}-12-31` }]]
    : kind === 'point' ? [['today', { as_of: now }], ['month_end', { as_of: P.to }], ['year_end', { as_of: `${y - 1}-12-31` }]] : [];
  const field = (id, lab, el) => h('div', { class: 'field' }, h('label', { for: id }, t(lab)), el);
  const f = h('form', { class: 'task-form inline', id: 'rp-when', novalidate: true },
    kind === 'point' ? field('rp-d', 'reports.as_of', h('input', { id: 'rp-d', name: 'as_of', type: 'date', required: true, value: v.as_of, 'data-field': 'q_report.as_of' })) : '',
    kind === 'period' ? [field('rp-0', 'reports.from', h('input', { id: 'rp-0', name: 'date_from', type: 'date', required: true, value: v.date_from, 'data-field': 'q_report.date_from' })),
      field('rp-1', 'reports.to', h('input', { id: 'rp-1', name: 'date_to', type: 'date', required: true, value: v.date_to, 'data-field': 'q_report.date_to' }))] : '',
    kind === 'tax' ? [field('rp-y', 'reports.tax_year', h('input', { id: 'rp-y', name: 'tax_year', inputmode: 'numeric', required: true, value: v.tax_year, 'data-field': 'q_report.tax_year' })),
      field('rp-p', 'reports.person', h('select', { id: 'rp-p', name: 'taxpayer_party_id', required: true, 'data-field': 'q_report.taxpayer_party_id' },
        people.map((p) => h('option', { value: p.party_id, class: 'data', selected: p.party_id === v.taxpayer_party_id }, p.display_name))))] : '',
    h('button', { type: 'submit' }, t('reports.show')));
  f.addEventListener('submit', (ev) => {
    ev.preventDefault();
    if (!f.checkValidity()) { f.reportValidity(); return; }
    const x = Object.fromEntries(Object.keys(v).map((k) => [k, f.elements[k].value]));
    if (x.date_from && x.date_from > x.date_to) return status(t('reports.range'), 'error');
    if (to(x) === location.hash) render(); else location.hash = to(x);
  });
  const same = (x) => Object.entries(x).every(([k, w]) => v[k] === w);
  const top = [back, quick.length ? h('div', { class: 'toolbar periods', role: 'group', 'aria-label': t('reports.period') }, quick.map(([k, x]) => h('a', { class: 'tab', href: to(x), 'aria-current': same(x) ? 'page' : null }, t(`reports.q_${k}`)))) : '', f];
  if (kind === 'tax' && !v.taxpayer_party_id) return screen(`report.${code}`, ...top, h('p', { class: 'empty', id: 'rp-none' }, t('reports.no_person')));
  screen(`report.${code}`, ...top, h('p', { class: 'hint' }, t('app.loading')));
  const here = location.hash, left = () => location.hash !== here;   // a slow answer never replaces the period chosen after it
  let r, L = null;
  try { r = await api.query('report', { report_code: code, lang: lng(), ...v }); } catch (e) { if (left()) return; screen(`report.${code}`, ...top); return fail(e); }
  try { L = await ledger(); } catch { /* accounts are then not named in the notes */ }
  if (left()) return;
  const accName = (ac) => { const a = L && L.accounts.find((x) => x.account_currency_id === ac), b = (r.rows || []).find((x) => x.account_currency_id === ac); return a ? `${a.label} · ${a.currency}` : b ? `${b.account_label} · ${b.currency}` : null; };
  const val = (k, x, cur) => (x === null || x === undefined ? null
    : k === 'gaps' ? (x.length ? x.map((g) => `${g.from} – ${g.to}`).join(', ') : t('reports.nothing_missing'))
      : k === 'interest_and_charges' ? (x.length ? x.flatMap((c, i) => [i ? ', ' : '', dat(c.category), ` ${money(cur, c.amount)}`]) : null)
        : Array.isArray(x) ? String(x.length)
          : k === 'statement' ? `${money(cur, x.closing_balance)} (${x.period_end})`
            : k === 'last_charge' ? `${money(cur, x.amount)} (${x.date})`
              : typeof x === 'object' ? null
                : typeof x === 'boolean' || /_(status|state|quality|kind|type|class|tag)$|^(direction|kind|cadence|basis|reason_code)$/.test(k) ? (k === 'cadence' && i18n.has(`cadence.${x}`) ? t(`cadence.${x}`) : codeNode(x, { words: true }))
                  : k === 'allocation_pct' ? `${x} %` : isMoney(k, x) ? money(cur, x) : typeof x === 'number' || /^[\d.:+ -]+$/.test(x) ? String(x) : dat(x));
  const list = (r0, ks) => facts(ks.flatMap((k) => (k === 'components' ? Object.entries(r0[k] || {}).filter(([, x]) => Number(x) !== 0) : [[k, r0[k]]])
    .map(([n, x]) => [n, val(n, x, r0.currency)]).filter(([, n]) => n !== null).map(([n, node]) => [i18n.label(n), node, n === 'gaps' || n === 'interest_and_charges' ? 'wide' : null])));
  // totals per currency; some reports count things instead
  const tot = Object.entries(r.totals || {}), perCur = tot.filter(([k, x]) => /^[A-Z]{3}$/.test(k) && x && typeof x === 'object');
  const plainKeys = (x) => Object.keys(x).filter((k) => k !== rp.top && !TECH.test(k) && !['complete', 'reconciles'].includes(k) && x[k] !== null && typeof x[k] !== 'object' && !(['eliminated_r28', 'market_adjustment', 'unresolved_in', 'unresolved_out'].includes(k) && Number(x[k]) === 0));
  const counts = tot.filter(([, x]) => typeof x === 'number');
  const sums = perCur.map(([c, x]) => h('section', { class: 'card rp-total', 'data-currency': c, 'aria-label': c },
    rp.top && x[rp.top] !== undefined ? [h('p', { class: 'label' }, i18n.label(rp.top)), h('p', { class: 'figure' }, money(c, x[rp.top]))] : h('h2', {}, c),
    plainKeys(x).length ? list({ ...x, currency: c }, plainKeys(x)) : '',
    x.complete === false ? h('p', { class: 'hint' }, t('home.networth.partial')) : ''));
  if (counts.length) sums.push(h('section', { class: 'card rp-total', 'aria-label': t('reports.totals') }, facts(counts.map(([k, x]) => [i18n.label(k), String(x)]))));
  // what is missing, in words
  const c = r.completeness || {}, gaps = (c.statement_coverage && c.statement_coverage.gaps) || [];
  const flags = (c.flags || []).filter((x) => x !== 'COVERAGE_GAP');
  const notes = gaps.length || flags.length ? h('section', { class: 'card', id: 'rp-notes', 'aria-labelledby': 'rp-notes-h' }, h('h2', { id: 'rp-notes-h' }, icon('bell'), h('span', {}, t('reports.notes'))),
    h('ul', { class: 'plain' }, flags.map((x) => h('li', {}, named('rflag', x))), gaps.length ? h('li', {}, t('reports.gaps', { n: new Set(gaps.map((g) => g.account_currency_id)).size })) : ''),
    gaps.length ? h('details', {}, h('summary', {}, t('reports.gaps_list')), h('ul', { class: 'plain' }, gaps.map((g) => h('li', {}, dat(accName(g.account_currency_id) || '?'), ` ${g.from} – ${g.to}`)))) : '') : h('p', { class: 'hint', id: 'rp-complete' }, t('reports.complete'));
  // the transactions behind a figure, read when they are asked for
  const asTx = (j) => ({ ...j, lines: (j.lines || []).map((l) => (l.label ? { ...l, ledger_account: l.label } : l)) });
  const drill = (x) => {
    const d = x.drill || {};
    if (!entry('bnx.q_report_drill') || !['journals', 'acs', 'items'].some((k) => (d[k] || []).length)) return '';
    const box = h('div', { 'aria-live': 'polite' }), el = h('details', { class: 'drill' }, h('summary', {}, t('reports.drill')), box);
    let asked = false;
    el.addEventListener('toggle', async () => {
      if (!el.open || asked) return;
      asked = true; box.replaceChildren(h('p', { class: 'hint' }, t('app.loading')));
      try {
        const a = await api.query('report_drill', { drill: d, lang: lng(), ledger_version: r.ledger_version, ...(v.as_of ? { as_of: v.as_of } : v.date_to ? { date_to: v.date_to } : {}) });
        const js = (a.journals || []).map(asTx).reverse();
        box.replaceChildren(js.length ? txRows(js, L) : h('p', { class: 'empty' }, t('reports.drill_none')), a.journal_count > js.length ? h('p', { class: 'hint' }, t('reports.drill_limit', { n: a.journal_count, shown: js.length })) : '');
      } catch (e) { asked = false; el.open = false; fail(e); }
    });
    return el;
  };
  const span = (x) => (x.from && x.to ? `${x.from} – ${x.to}` : null);
  const rowTitle = (x) => { const k = titleKey(x); return k ? (k === 'period' ? x.period : dat(x[k])) : x.flow_class ? named('flow', x.flow_class) : x.kind ? codeNode(x.kind, { words: true }) : x.slip_type ? x.slip_type : x.doc_class ? codeNode(x.doc_class, { words: true }) : span(x) || x.currency || named('rgroup', groupOf(x)); };
  const entryOf = (x, depth, max) => {
    const k = titleKey(x), main = rp.main && x[rp.main] !== undefined && x[rp.main] !== null ? x[rp.main] : null;
    const keys = factKeys(rp, x).filter((n) => !(n === 'own' && x.own === x.total) && !(n === 'closing' && main === null));
    const lead = main !== null ? main : x.closing !== undefined ? x.closing : null;
    const sub = [x.institution ? dat(x.institution) : null, x.account_kind ? kindName(x.account_kind) : null, x.period && k !== 'period' ? x.period : null, k !== 'category' && x.category && x.category !== x[k] ? dat(x.category) : null].filter(Boolean);
    const head = [x.account_kind ? h('span', { class: `chip k-${x.account_kind}` }, icon(x.account_kind)) : '',
      h('span', { class: 'name' }, h('span', {}, rowTitle(x)), sub.length ? h('small', {}, sub.flatMap((n, i) => (i ? [' · ', n] : [n]))) : ''),
      code === 'RP-14' ? h('span', { class: `amt st ${x.complete ? 'st-ok' : 'st-held'}` }, t(x.complete ? 'reports.full' : 'reports.incomplete')) : lead !== null ? h('span', { class: 'amt' }, h('span', {}, isMoney(rp.main, lead) ? money(x.currency, lead) : String(lead)), rp.named ? h('small', {}, i18n.label(main !== null ? rp.main : 'closing')) : '') : x[rp.main] === null ? h('span', { class: 'amt' }, h('small', {}, t('reports.unknown'))) : ''];
    return h('li', { class: depth ? 'sub-row' : null, 'data-key': x.key || null }, x.account_currency_id && x.account_label ? h('a', { class: 'rp-head', href: `#/account/${x.account_currency_id}` }, head) : h('div', { class: 'rp-head' }, head),
      max > 0 && Number(main) > 0 ? h('meter', { min: 0, max, value: Number(main), 'aria-hidden': 'true' }) : '',
      keys.length ? list(x, keys) : '', drill(x));
  };
  let body;
  if (!(r.rows || []).length) body = [h('p', { class: 'empty', id: 'rp-none' }, t('reports.empty'))];
  else if (rp.journals) body = [h('section', { class: 'card', 'aria-label': t('nav.activity') }, txRows([...r.rows].reverse().map((x) => ({ ...x, journal_id: x.key,
    lines: [...(x.amounts || []), ...(x.categories || []).map((y) => ({ ledger_account: y.category, currency: y.currency, amount: y.amount }))] })), L, { id: 'rp-rows' }))];
  else {
    const kinds = [...new Set(r.rows.map(groupOf))];
    body = kinds.map((g) => { const rows = ordered(code, r.rows.filter((x) => groupOf(x) === g));
      const max = rp.share ? Math.max(0, ...rows.map(([x]) => Number(x[rp.main]) || 0)) : 0;
      return h('section', { class: 'card rp-group', 'data-group': g || null, 'aria-label': g ? null : t(`report.${code}`) }, g ? h('h2', {}, h('span', {}, named('rgroup', g))) : '', h('ul', { class: 'rows rp-rows' }, rows.map(([x, d]) => entryOf(x, d, max)))); });
  }
  // everything the report holds, for a spreadsheet or a closer look: built when it is opened
  const all = h('details', { id: 'rp-all' }, h('summary', {}, t('acct.table'))), rest = Object.fromEntries(Object.entries(r).filter(([k]) => k !== 'rows'));
  all.addEventListener('toggle', () => { if (all.open && all.children.length === 1) all.append(renderTable(r.rows || [], { caption: t(`report.${code}`), name: `${code}-${v.as_of || v.date_to || v.tax_year}`, lean: true }),
    h('details', {}, h('summary', {}, t('reports.technical')), renderDetail(rest, { name: 'report' }))); }, true);
  screen(`report.${code}`, ...top, ...sums, notes, ...body, all, h('p', { class: 'hint' }, t('reports.version', { v: r.ledger_version })));
}

// --------------------------------------------------------------------------------------------------------- menu / task
function menu() {
  const top = h('ul', { class: 'links', id: 'more-top' }, [['accounts', 'nav.accounts'], ['reports', 'nav.reports'], ['settings', 'nav.settings'],
    ...(offline.active() ? [['pending', 'pending.title']] : [])]
    .map(([r, k]) => h('li', {}, h('a', { href: `#/${r}`, 'data-route': r }, icon(r), h('span', {}, t(k))))));
  const kids = S.menu.items.map((it) => {
    const tasks = it.tasks.filter((fn) => entry(fn));
    if (!tasks.length) return null;                                 // an item with nothing the caller may do is not shown
    return h('section', { 'aria-labelledby': `m-${it.id}`, 'data-item': it.id }, h('h2', { id: `m-${it.id}` }, icon(itemIcon(it.id)), h('span', {}, t(`menu.${it.id}`))),
      h('ul', { class: 'links' }, [
        ...(it.id === 'accounts' && entry('bnx.cmd_create_account') ? [h('li', {}, h('a', { href: '#/setup', 'data-route': 'setup' }, icon('add'), h('span', {}, t('setup.title'))))] : []),
        ...taskLinks(tasks)]));
  });
  screen('menu.title', top, ...kids);
}

// generic forms of risky commands ask first as well (BR-PWA-2)
const RISKY = { 'bnx.cmd_authorize_restore': 'restore', 'bnx.cmd_correct_transaction': 'correct', 'bnx.cmd_draft_withdraw': 'withdraw',
  'bnx.cmd_approve_plan': 'approve' };
// the answers of report functions keep identifiers and hashes behind one more step (render.js lean)
const REPORT_FN = /^bnx\.q_(report$|f[1-7]_|rp\d|r28_|cashflow_)/;
async function task(fn, params) {
  const e = entry(fn);
  if (!e) return screen('task.not_found');
  let L = null;
  try { L = await ledger(); } catch { /* the pickers fall back to text fields */ }
  const f = renderForm(e, { ledger: L });
  for (const [k, v] of params) if (f.elements[k]) f.elements[k].value = v;
  const out = h('section', { 'aria-live': 'polite', 'aria-labelledby': 'res-h' });
  let key = api.newKey();
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    let body;
    try { body = f.values(); } catch { return status(t('error.VALIDATION_FAILED', { field: '__raw' }), 'error'); }
    if (RISKY[fn] && !(await ask(RISKY[fn], { what: t(`task.${fn}`) }))) return status(t('confirm.cancelled'), 'info');
    try {
      const r = await api.call(e, body, key);
      if (e.kind === 'command') { key = api.newKey(); S.ledger = null; }   // R21 (ISS-035): a command may change the accounts
      status(t('task.done'), 'ok');
      out.replaceChildren(h('h2', { id: 'res-h' }, t('task.result')), renderResult(r, api.restName(e), { lean: REPORT_FN.test(fn) }));
    } catch (err) { fail(err); }
  });
  const desc = i18n.taskDesc(fn, e.description);
  screen(`task.${fn}`, desc ? h('p', { class: 'hint' }, desc) : '', f, out);
  if (e.kind === 'query' && !Object.keys((e.input_schema || {}).properties || {}).length) f.requestSubmit();
}

// ------------------------------------------------------------------------------------------------------------- handoff
// Inter-project handoff by generated prompt (CORE-10; OR-X-01…05, C-05; UA §12.2). Deterministic on both sides: the prompt is
// generated by the database and the import reads only the one fenced JSON block - every other line of the pasted text is
// ignored, so instructions inside a received prompt can never act. An import creates at most a draft for the normal review.
async function handoff() {
  let r;
  try { r = await api.query('handoff_status'); } catch (e) { return fail(e); }
  const rows = r.messages.map((m) => ({ created_at: m.created_at, direction: m.direction, message_type: m.message_type, state: m.state,
    sender_project: m.sender_project, message_id: m.message_id, transfer_id: m.transfer_id, plan_id: m.plan_id }));
  const acts = h('p', { class: 'toolbar' },
    entry('bnx.cmd_handoff_import') ? h('a', { class: 'tab', href: '#/handoff/import' }, t('handoff.import')) : '',
    entry('bnx.cmd_handoff_prepare') ? h('a', { class: 'tab', href: `#/activity?m=${today().slice(0, 7)}` }, t('handoff.prepare_from')) : '');
  screen('handoff.title', h('p', { class: 'hint' }, t('handoff.explain')), acts,
    rows.length ? renderTable(rows, { caption: t('handoff.title'), name: 'handoff', onRow: (m) => (m.plan_id ? go(`confirm/${m.plan_id}`) : null) })
      : h('p', { class: 'empty' }, t('handoff.none')));
}

async function handoffPrepare(params) {
  const jid = params.get('journal_id') || '';
  const tx0 = S.rows.get(jid);
  let key = api.newKey();
  const f = h('form', { class: 'task-form', novalidate: true },
    h('div', { class: 'field' }, h('label', { for: 'hp-j' }, t('field.journal_id')), h('input', { id: 'hp-j', name: 'journal_id', value: jid, required: true, autocomplete: 'off', 'data-field': 'cmd_handoff_prepare.journal_id' })),
    tx0 ? h('p', { class: 'hint' }, `${tx0.transaction_date} · ${tx0.description} · ${totals([tx0])}`) : '',
    h('div', { class: 'field' }, h('label', { for: 'hp-l' }, t('handoff.recipient')), h('input', { id: 'hp-l', name: 'label', required: true, autocomplete: 'off', 'data-field': 'ui.handoff_recipient' })),
    h('div', { class: 'field' }, h('label', { for: 'hp-c' }, t('handoff.code')),
      h('input', { id: 'hp-c', name: 'code', required: true, autocomplete: 'off', 'aria-describedby': 'hp-c-h', 'data-field': 'ui.handoff_code' }),
      h('p', { id: 'hp-c-h', class: 'hint' }, t('handoff.code_hint'))),
    h('div', { class: 'field' }, h('label', { for: 'hp-n' }, t('field.note')), h('input', { id: 'hp-n', name: 'note', autocomplete: 'off', 'aria-describedby': 'hp-n-h', 'data-field': 'cmd_handoff_prepare.note' }),
      h('p', { id: 'hp-n-h', class: 'hint' }, t('handoff.note_hint'))),
    h('button', { type: 'submit', class: 'primary' }, t('handoff.generate')));
  const out = h('section', { 'aria-live': 'polite' });
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const el = f.elements;
    el.code.value = el.code.value.trim().toUpperCase();
    if (!f.checkValidity()) { f.reportValidity(); return; }
    try {
      const r = await api.command('handoff_prepare', { journal_id: el.journal_id.value.trim(), note: el.note.value.trim() || undefined,
        recipient: { label: el.label.value.trim(), system_code: el.code.value } }, key);
      key = api.newKey();
      status(t('handoff.prepared', { id: r.message_id }), 'ok');
      const pre = h('pre', { class: 'mono block', tabindex: '0', id: 'handoff-text' }, r.text);
      let sentKey = api.newKey();
      out.replaceChildren(h('h2', {}, t('handoff.prompt')), h('p', { class: 'hint' }, t('handoff.prompt_hint')), pre,
        h('p', { class: 'toolbar' },
          h('button', { type: 'button', onclick: async (e) => {
            try { await navigator.clipboard.writeText(r.text); e.target.textContent = t('task.copied'); } catch { window.getSelection().selectAllChildren(pre); }
          } }, t('task.copy')),
          entry('bnx.cmd_handoff_mark_sent') ? h('button', { type: 'button', id: 'mark-sent', onclick: async (e) => {
            try { await api.command('handoff_mark_sent', { message_id: r.message_id }, sentKey); sentKey = api.newKey(); e.target.disabled = true; status(t('handoff.sent'), 'ok'); }
            catch (err) { fail(err); }
          } }, t('handoff.mark_sent')) : ''));
    } catch (e) { fail(e); }
  });
  screen('handoff.prepare', f, out);
}

async function handoffImport() {
  let L;
  try { L = await ledger(true); } catch (e) { return fail(e); }
  let key = api.newKey();
  const f = h('form', { class: 'task-form', novalidate: true },
    h('p', { class: 'hint', id: 'hi-h' }, t('handoff.import_hint')),
    h('div', { class: 'field' }, h('label', { for: 'hi-t' }, t('handoff.paste')),
      h('textarea', { id: 'hi-t', name: 'text', rows: 10, required: true, spellcheck: 'false', 'aria-describedby': 'hi-h', 'data-field': 'cmd_handoff_import.text' })),
    h('div', { class: 'field' }, h('label', { for: 'hi-a' }, t('handoff.account')),
      h('select', { id: 'hi-a', name: 'acc', 'aria-describedby': 'hi-a-h', 'data-field': 'cmd_handoff_import.account_currency_id' }, h('option', { value: '' }, '—'),
        L.accounts.filter((a) => a.state === 'active').map((a) => h('option', { value: a.account_currency_id, class: 'data' }, `${a.label} · ${a.currency}`))),
      h('p', { id: 'hi-a-h', class: 'hint' }, t('handoff.account_hint'))),
    h('fieldset', {}, h('legend', {}, t('handoff.direction')),
      ['incoming', 'outgoing'].map((k, i) => h('label', { class: 'radio' }, h('input', { type: 'radio', name: 'dir', value: k, checked: i === 0, 'data-field': 'cmd_handoff_import.direction' }), t(`handoff.${k}`)))),
    h('button', { type: 'submit', class: 'primary' }, t('handoff.import')));
  const out = h('section', { 'aria-live': 'polite' });
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const el = f.elements;
    if (!el.text.value.trim()) return status(t('error.VALIDATION_FAILED', { field: t('handoff.paste') }), 'error');
    try {
      const r = await api.command('handoff_import', { text: el.text.value, direction: el.dir.value,
        ...(el.acc.value ? { account_currency_id: el.acc.value } : {}) }, key);
      key = api.newKey();
      const kids = [h('dl', { class: 'detail' }, h('dt', {}, t('field.status')), h('dd', {}, h('span', { class: `st st-${r.status}` }, r.status)),
        r.message_type ? [h('dt', {}, t('field.type')), h('dd', {}, r.message_type)] : '',
        r.reason ? [h('dt', {}, t('field.reason')), h('dd', {}, t(`handoff.reason.${r.reason}`))] : '')];
      if (r.duplicate) kids.push(h('p', {}, t('handoff.duplicate')));
      if (r.plan_id) kids.push(h('p', {}, h('a', { href: `#/confirm/${r.plan_id}` }, t('handoff.review_draft'))));
      status(r.status === 'EXCEPTION' ? t('handoff.exception') : t('handoff.imported'), r.status === 'EXCEPTION' ? 'error' : 'ok');
      out.replaceChildren(h('h2', {}, t('task.result')), ...kids);
    } catch (e) { fail(e); }
  });
  screen('handoff.import', f, out);
}

// ------------------------------------------------------------------------------------------------------------ settings
async function settings() {
  const sizes = h('fieldset', { id: 'set-ts' }, h('legend', {}, t('settings.textsize')),
    SIZES.map((v) => h('label', { class: 'radio' }, h('input', { type: 'radio', name: 'ts', value: String(v), checked: v === TS, 'data-field': 'ui.text_size',
      onchange: () => { TS = textSize(v); nav(); } }), `${Math.round(v * 100)} %`)));
  const langs = h('fieldset', { id: 'set-lang' }, h('legend', {}, t('app.lang.label')),
    [['en', 'English'], ['zh', '中文']].map(([k, lab]) => h('label', { class: 'radio', lang: k === 'zh' ? 'zh-Hans' : 'en' },
      h('input', { type: 'radio', name: 'lang', value: k, checked: i18n.current() === k, 'data-field': 'ui.lang',
        onchange: async () => { await i18n.load(k); render(); } }), lab)));
  const styles = h('fieldset', { id: 'set-style' }, h('legend', {}, t('settings.style')), h('div', { class: 'styles' }, STYLES.map((v, i) => h('label', { class: 'style' },
    v ? h('span', { class: `pv pv-${v}`, 'aria-hidden': 'true' }, h('i'), h('i'), h('i')) : h('span', { class: 'pv pv-later', 'aria-hidden': 'true' }, icon('picture')),
    h('span', { class: 'pick' }, h('input', { type: 'radio', name: 'style', value: v || `later${i + 1}`, checked: v === document.documentElement.dataset.style, disabled: !v, 'data-field': 'ui.style',
      onchange: () => { styleOf(v); status(t('settings.style.now', { name: t(`settings.style.${v}`) }), 'ok'); } }), h('span', {}, t(v ? `settings.style.${v}` : 'settings.style.later', { n: i + 1 }))),
    h('small', {}, t(v ? `settings.style.${v}.about` : 'settings.style.later.about'))))));
  const kids = [h('h2', {}, t('settings.display')), styles, sizes, langs, h('p', { class: 'hint', id: 'set-who' }, tn('home.hello', { name: dat(S.me.display_name), role: t(`role.${S.me.role}`) })),
    h('button', { type: 'button', id: 'signout', onclick: signOut }, icon('signout'), t('settings.signout'))];
  if (entry('bnx.q_config_status')) {
    try { kids.push(h('h2', {}, t('settings.config')), renderDetail(await api.query('config_status'), { name: 'config' })); } catch (e) { fail(e); }
  }
  const it = S.menu.items.find((x) => x.id === 'settings');
  const tasks = it.tasks.filter((fn) => entry(fn) && fn !== 'bnx.q_config_status');
  if (tasks.length) kids.push(h('ul', { class: 'links' }, taskLinks(tasks)));
  // Version and the public tracker (docs/s4/Issue_and_Release_Process.md): a plain link; nothing is sent from the page
  const rel = S.cfg && S.cfg.release;
  kids.push(h('h2', {}, t('settings.about')), h('p', {}, `${t('settings.version')}: ${rel || '?'}`),
    h('p', {}, h('a', { href: `${TRACKER}/issues/new?template=1_problem.yml${rel ? `&release=${encodeURIComponent(rel)}` : ''}`,
                        target: '_blank', rel: 'noopener noreferrer', id: 'report-problem' }, t('settings.report'))),
    h('p', { class: 'note' }, t('settings.report_note')));
  screen('settings.title', ...kids);
}

// ------------------------------------------------------------------------------------------------- AI-host consent (AIH-1)
// Reached from GET /oauth/authorize after the Gateway checked the client and its redirect URI (AIH V1.2 §4.2-§4.3; OR-AIH-06;
// OR-P-07: sign-in happens here, never in an AI conversation). Nothing is pre-selected that the Owner did not choose: draft
// scopes and account-currencies start unticked (data minimization); the AI host can never post or approve (C-04).
const READ_SCOPES = ['finance.read', 'reports.read', 'handoff.read', 'offline_access'];
async function consentScreen(params) {
  const p = Object.fromEntries(params);
  const base = { client_id: p.client_id || '', redirect_uri: p.redirect_uri || '' };
  let d, L, C = { taxpayers: [], document_classes: [] };
  try { d = await api.oauth({ action: 'describe', ...base }); L = await ledger(true); } catch (e) { return fail(e); }
  const requested = (p.scope || '').split(' ').filter(Boolean);
  const grantable = requested.filter((x) => d.consentable.includes(x));
  // 9080 (BR-MEM-4): tax.read is granted for chosen taxpayers and tax document classes only; nothing is pre-selected
  if (grantable.includes('tax.read')) { try { C = await api.query('consent_choices'); } catch (e) { return fail(e); } }
  const pick = (name, items, val, label) => items.map((x) => h('label', { class: 'check' }, h('input', { type: 'checkbox', name, value: val(x),
    'data-field': name === 'tp' ? 'cmd_approve_ai_connection.taxpayer_ids' : 'cmd_approve_ai_connection.document_classes' }), h('span', {}, label(x))));
  const taxFs = grantable.includes('tax.read') ? [
    h('fieldset', { id: 'cs-taxpayers' }, h('legend', {}, t('consent.taxpayers')), h('p', { class: 'hint' }, t('consent.taxpayers_hint')),
      C.taxpayers.length ? pick('tp', C.taxpayers, (x) => x.party_id, (x) => x.display_name) : h('p', { class: 'hint' }, t('consent.no_taxpayers'))),
    h('fieldset', { id: 'cs-classes' }, h('legend', {}, t('consent.doc_classes')), h('p', { class: 'hint' }, t('consent.doc_classes_hint')),
      pick('dc', C.document_classes, (x) => x, (x) => x))] : [];
  const absent = requested.filter((x) => !d.consentable.includes(x));
  const surface = p.resource === d.resources.api ? 'api' : 'mcp';
  const f = h('form', { class: 'task-form', novalidate: true },
    h('p', { id: 'cs-who' }, tn('consent.who', { client: dat(d.client_name), host: t(`host.${d.host_profile || 'unknown'}`) })),
    h('p', { class: 'hint' }, t(`consent.surface_${surface}`)),
    h('fieldset', {}, h('legend', {}, t('consent.scopes')),
      grantable.map((x) => h('label', { class: 'check' }, h('input', { type: 'checkbox', name: 'scope', value: x, checked: READ_SCOPES.includes(x), 'data-field': 'cmd_approve_ai_connection.scopes' }),
        h('span', {}, t(`scope.${x}`)))),
      absent.length ? h('p', { class: 'hint', id: 'cs-absent' }, t('consent.not_offered', { list: absent.map((x) => t(`scope.${x}`)).join('; ') })) : ''),
    h('fieldset', {}, h('legend', {}, t('consent.accounts')), h('p', { class: 'hint' }, t('consent.accounts_hint')),
      L.accounts.filter((a) => a.state === 'active').map((a) => h('label', { class: 'check' },
        h('input', { type: 'checkbox', name: 'ac', value: a.account_currency_id, 'data-field': 'cmd_approve_ai_connection.account_currency_ids' }), dat(`${a.label} · ${a.currency}`)))),
    ...taxFs,
    h('p', { class: 'note', id: 'cs-out' }, t('consent.disclosure')),
    h('p', { class: 'note' }, t('consent.never_posts')),
    h('p', { class: 'toolbar' },
      h('button', { type: 'submit', class: 'primary', id: 'cs-allow' }, t('consent.allow')),
      h('button', { type: 'button', id: 'cs-deny', onclick: async () => {
        try { const r = await api.oauth({ action: 'deny', ...base, state: p.state }); status(t('consent.leaving'), 'ok'); location.assign(r.redirect); } catch (e) { fail(e); }
      } }, t('consent.deny'))));
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const scopes = [...f.querySelectorAll('input[name=scope]:checked')].map((x) => x.value);
    const acs = [...f.querySelectorAll('input[name=ac]:checked')].map((x) => x.value);
    if (!scopes.some((x) => x !== 'offline_access')) return status(t('consent.need_scope'), 'error');
    if (scopes.some((x) => ['finance.read', 'finance.draft', 'reports.read', 'review.write'].includes(x)) && !acs.length) return status(t('consent.need_account'), 'error');
    const tax = scopes.includes('tax.read');
    const tps = tax ? [...f.querySelectorAll('input[name=tp]:checked')].map((x) => x.value) : [];
    const dcs = tax ? [...f.querySelectorAll('input[name=dc]:checked')].map((x) => x.value) : [];
    if (tax && !tps.length) return status(t('consent.need_taxpayer'), 'error');
    try {
      const r = await api.oauth({ ...base, code_challenge: p.code_challenge, code_challenge_method: p.code_challenge_method, resource: p.resource,
        state: p.state, scopes, account_currency_ids: acs, ...(tax ? { taxpayer_ids: tps, document_classes: dcs } : {}) });
      status(t('consent.leaving'), 'ok');
      location.assign(r.redirect);
    } catch (e) { fail(e); }
  });
  screen('consent.title', f);
}

// ------------------------------------------------------------------------------------------ onboarding (CORE-9; Draft-04 C5)
// History onboarding and periodic imports: the jobs the caller may see, a form to start one, the job's lifecycle events and its
// detail (files by state, account histories, plans). Files are added to a job once their evidence is verified.
const onbEvents = (st) => (st === 'ONB-PAUSED' ? ['resumed', 'cancelled'] : /^ONB-(CANCELLED|COMPLETED)/.test(st) ? [] : ['collection_closed', 'paused', 'cancelled']);
async function onboarding(params) {
  let r;
  try { r = await api.query('onboarding_jobs'); } catch (e) { screen('onboarding.title'); return fail(e); }
  const jid = params && params.get('job');
  const f = h('form', { class: 'task-form', id: 'onb-new', novalidate: true },
    h('div', { class: 'field' }, h('label', { for: 'onb-kind' }, t('onboarding.kind')),
      h('select', { id: 'onb-kind', name: 'kind', 'data-field': 'cmd_onboarding_create_job.kind' }, ['history_onboarding', 'periodic_import'].map((k) => h('option', { value: k }, t(`onboarding.${k}`))))),
    h('div', { class: 'field' }, h('label', { for: 'onb-title' }, t('onboarding.job_title')),
      h('input', { id: 'onb-title', name: 'title', required: true, maxlength: 80, 'data-field': 'cmd_onboarding_create_job.title' })),
    h('div', { class: 'field' }, h('label', { for: 'onb-start' }, t('onboarding.start_policy')),
      h('select', { id: 'onb-start', name: 'start', 'data-field': 'ui.onb_start' }, ['earliest_evidence', 'manual'].map((k) => h('option', { value: k }, t(`onboarding.${k}`))))),
    h('button', { type: 'submit', class: 'primary', disabled: entry('bnx.cmd_onboarding_create_job') ? null : true }, t('onboarding.create')));
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (!f.checkValidity()) { f.reportValidity(); return; }
    try {
      const c = await api.command('onboarding_create_job', { kind: f.elements.kind.value, title: f.elements.title.value.trim(),
        scope: { start_policy: f.elements.start.value } });
      status(t('onboarding.created'), 'ok'); go(`onboarding?job=${c.job_id}`);
    } catch (e) { fail(e); }
  });
  const rows = r.jobs.map((j) => h('tr', {},
    h('td', { 'data-label': t('onboarding.job_title') }, h('a', { href: `#/onboarding?job=${j.job_id}` }, dat(j.title))),
    h('td', { 'data-label': t('onboarding.kind') }, t(`onboarding.${j.kind}`)),
    h('td', { 'data-label': t('field.state') }, h('span', { class: `st st-${j.state}` }, codeNode(j.state))),
    h('td', {}, onbEvents(j.state).filter(() => entry('bnx.cmd_onboarding_job_event')).map((evn) => h('button', { type: 'button', onclick: async () => {
      try { await api.command('onboarding_job_event', { job_id: j.job_id, event: evn }); status(t('onboarding.event_ok'), 'ok'); onboarding(params); }
      catch (e) { fail(e); } } }, t(`onboarding.ev_${evn}`))))));
  const kids = [h('p', { class: 'hint' }, t('onboarding.explain')),
    rows.length ? h('div', { class: 'table' }, h('div', { class: 'scroll', tabindex: '0', role: 'region', 'aria-label': t('onboarding.title') },
      h('table', { class: 'cards' }, h('caption', {}, t('onboarding.title')), h('thead', {}, h('tr', {},
        ['onboarding.job_title', 'onboarding.kind', 'field.state', 'connections.action'].map((k) => h('th', { scope: 'col' }, t(k))))), h('tbody', {}, rows))))
      : h('p', { class: 'empty' }, t('onboarding.none')),
    h('h2', {}, t('onboarding.new')), f];
  if (jid) {
    try { kids.push(h('h2', {}, t('onboarding.detail')), renderDetail(await api.query('onboarding_job', { job_id: jid }), { name: 'onboarding_job' })); }
    catch (e) { fail(e); }
  }
  screen('onboarding.title', ...kids);
}

// ---------------------------------------------------------------------------------------- evidence upload (CORE-9; UA §8.1)
// The file never passes through the Gateway: the browser hashes it, registers it (name, type, size, declared SHA-256), asks
// for a 15-minute presigned PUT and sends the bytes straight to the instance's bucket. The Executor verifies the hash later
// (EVIDENCE_VERIFY); until then the evidence is unverified. Upload needs the bucket (O-7); without it the screen says so.
const MAX_UPLOAD = 25 * 1024 * 1024;
async function sha256Hex(buf) {
  return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', buf)), (b) => b.toString(16).padStart(2, '0')).join('');
}
function upload() {
  const input = h('input', { type: 'file', id: 'upload-file', accept: '.pdf,.png,.jpg,.jpeg,.csv,.txt,.md,.eml,.ofx,.qfx,.xlsx', 'data-field': 'ui.upload_file' });
  const out = h('p', { id: 'upload-result', role: 'status' });
  const go = async () => {
    const f = input.files && input.files[0];
    if (!f) return status(t('upload.choose'), 'error');
    if (f.size < 1 || f.size > MAX_UPLOAD) return status(t('upload.too_large'), 'error');
    try {
      const buf = await f.arrayBuffer();
      const sha = await sha256Hex(buf);
      const reg = await api.command('register_evidence', { name: f.name, mime: f.type || 'application/octet-stream', size: f.size, sha256_declared: sha });
      const tgt = await api.uploadTarget(reg.evidence_file_id);
      let r;
      try { r = await fetch(tgt.url, { method: 'PUT', headers: tgt.headers, body: buf, credentials: 'omit' }); }
      catch { throw new api.ApiError(0, 'NETWORK'); }
      if (!r.ok) throw new api.ApiError(r.status, 'UPLOAD_FAILED');
      out.textContent = t('upload.done', { id: reg.evidence_file_id.slice(0, 8), sha: sha.slice(0, 12) });
      status(t('upload.ok'), 'ok');
    } catch (e) { fail(e); }
  };
  screen('upload.title', h('p', { class: 'hint' }, t('upload.explain')),
    S.cfg && S.cfg.uploads === false ? h('p', { class: 'note' }, t('upload.not_configured')) : '',
    h('label', { for: 'upload-file' }, t('upload.file')), input,
    h('button', { type: 'button', id: 'upload-go', onclick: go, disabled: S.cfg && S.cfg.uploads === false ? true : null }, t('upload.send')), out);
}

// ------------------------------------------------------------------------------------------- documents (DOC-2; A1 Rev 1 §5)
// The Owner's redaction queue: documents waiting for a declaration, quarantined, incompletely scanned or admissible. The
// declaration binds to the exact bytes (sha256) the scan saw; the screen shows a short fingerprint so the Owner can compare
// it with the file in the Inbox. No content, value or locator is ever shown (the query returns none).
async function documents() {
  let r;
  try { r = await api.query('doc_redaction_queue'); } catch (e) { screen('documents.title'); return fail(e); }   // Owner only: others see the refusal
  const act = (label, cmd, body, ok) => h('button', { type: 'button', onclick: async () => {
    try { await api.command(cmd, body); status(t(ok), 'ok'); documents(); } catch (e) { fail(e); } } }, t(label));
  const rows = r.items.map((d) => h('tr', {},
    h('td', { 'data-label': t('field.file') }, d.file || t('documents.name_withheld')),
    h('td', { 'data-label': t('field.state') }, h('span', { class: `st st-${d.state}` }, t(`documents.${d.state}`))),
    h('td', { 'data-label': t('documents.fingerprint') }, d.sha256 ? h('code', {}, d.sha256.slice(0, 12)) : ''),
    h('td', { 'data-label': t('documents.fidelity') }, d.label || ''),
    h('td', {}, d.state === 'PENDING_DECLARATION' && d.sha256 && entry('bnx.cmd_doc_declare_redacted')
      ? act('documents.declare', 'doc_declare_redacted', { discovery_id: d.discovery_id, sha256: d.sha256 }, 'documents.declared_ok')
      : d.state === 'ADMISSIBLE' && d.declaration_status !== 'DECLARED' && entry('bnx.cmd_doc_tag_sin_bearing')
        ? act('documents.tag', 'doc_tag_sin_bearing', { discovery_id: d.discovery_id }, 'documents.tagged_ok') : '')));
  screen('documents.title', h('p', { class: 'hint' }, t('documents.explain')),
    rows.length ? h('div', { class: 'table' }, h('div', { class: 'scroll', tabindex: '0', role: 'region', 'aria-label': t('documents.title') },
      h('table', { class: 'cards' }, h('caption', {}, t('documents.title')), h('thead', {}, h('tr', {},
        ['field.file', 'field.state', 'documents.fingerprint', 'documents.fidelity', 'connections.action']
          .map((k) => h('th', { scope: 'col' }, t(k))))), h('tbody', {}, rows))))
      : h('p', { class: 'empty' }, t('documents.none')));
}

// ------------------------------------------------------------------------------------------------- AI connections (OR-M-05)
// 9049 (ISS-015): a member adds accounts they can see to one of their AI connections; removal is revoke and connect again
function addAccounts(c, L) {
  const missing = L.accounts.filter((a) => !c.account_currency_ids.includes(a.account_currency_id));
  if (c.state !== 'active' || !missing.length || !entry('bnx.cmd_grant_ai_connection_accounts')) return '';
  const boxes = missing.map((a) => h('label', { class: 'check' }, h('input', { type: 'checkbox', value: a.account_currency_id, 'data-field': 'cmd_grant_ai_connection_accounts.account_currency_ids' }),
    ' ', dat(`${a.label} · ${a.currency}`)));
  const key = api.newKey();
  return h('details', { class: 'add-accounts', 'data-connection': c.connection_id }, h('summary', {}, t('connections.add_accounts')),
    h('p', { class: 'hint' }, t('connections.add_hint')), ...boxes,
    h('button', { type: 'button', class: 'primary', onclick: async (e) => {
      const ids = [...e.target.parentElement.querySelectorAll('input[type=checkbox]:checked')].map((x) => x.value);
      if (!ids.length) return status(t('connections.add_none'), 'error');
      try {
        await api.command('grant_ai_connection_accounts', { connection_id: c.connection_id, account_currency_ids: ids }, key);
        status(t('connections.added_ok', { client: c.client_name, n: ids.length }), 'ok'); connections();
      } catch (err) { fail(err); }
    } }, t('connections.add_button')));
}

async function connections() {
  let r, L;
  try { r = await api.query('ai_connections'); L = await ledger(true); } catch (e) { return fail(e); }   // R21 (ISS-035)
  const names = new Map(L.accounts.map((a) => [a.account_currency_id, `${a.label} · ${a.currency}`]));
  const rows = r.connections.map((c) => h('tr', {},
    h('td', { 'data-label': t('field.client') }, dat(c.client_name), h('br'), h('span', { class: 'hint' }, t(`host.${c.host_profile || 'unknown'}`))),
    h('td', { 'data-label': t('field.scopes') }, c.scopes.map((x, i) => [i ? ', ' : '', codeNode(x)])),
    h('td', { 'data-label': t('consent.accounts') }, c.account_currency_ids.map((x, i) => [i ? '; ' : '', names.has(x) ? dat(names.get(x)) : t('connections.hidden_account')])),
    h('td', { 'data-label': t('field.approved_at'), title: c.approved_at || null }, i18n.fmtTime(c.approved_at)),
    h('td', { 'data-label': t('field.last_token_at'), title: c.last_token_at || null }, i18n.fmtTime(c.last_token_at)),
    h('td', { 'data-label': t('field.state') }, h('span', { class: `st st-${c.state}` }, t(`connections.${c.state}`))),
    h('td', {}, c.state === 'active' && entry('bnx.cmd_revoke_ai_connection') ? h('button', { type: 'button', 'data-connection': c.connection_id, onclick: async (e) => {
      try { await api.command('revoke_ai_connection', { connection_id: c.connection_id }); status(t('connections.revoked_ok', { client: c.client_name }), 'ok'); connections(); }
      catch (err) { fail(err); }
    } }, t('connections.revoke')) : '', addAccounts(c, L))));
  screen('connections.title', h('p', { class: 'hint' }, t('connections.explain')),
    rows.length ? h('div', { class: 'table' }, h('div', { class: 'scroll', tabindex: '0', role: 'region', 'aria-label': t('connections.title') },
      h('table', { class: 'cards' }, h('caption', {}, t('connections.title')), h('thead', {}, h('tr', {},
        ['field.client', 'field.scopes', 'consent.accounts', 'field.approved_at', 'field.last_token_at', 'field.state', 'connections.action']
          .map((k) => h('th', { scope: 'col' }, t(k))))), h('tbody', {}, rows))))
      : h('p', { class: 'empty' }, t('connections.none')));
}

// ------------------------------------------------------------------------------------------------------ sign-out
// Sign-out leaves nothing of the session on this device (BR-PWA-3, AT-BR-S14): the offline store, the legacy draft queue and
// the cached header logo are removed. Entries not sent yet are named first and the Owner may keep the session instead.
async function signOut() {
  const n = await offline.unsent();
  if (n && !(await ask('signout', { n }))) return status(t('confirm.cancelled'), 'info');
  try { await api.signOut(); } catch { /* offline, or the cookie is already gone */ }
  await offline.wipe();
  await queue.drop();
  await dropLogoCache();
  S.me = null; S.offline = false; S.logoV = null; S.ledger = null; S.rows = new Map();
  status(t('settings.signed_out'), 'ok'); boot();
}
async function dropLogoCache() {
  try { if (self.caches) await caches.delete('bnx-logo'); } catch { /* no Cache Storage */ }
}

// ------------------------------------------------------------------------------------------------------- pending
// Entries made offline (BR-PWA-3): each with its state (pending, failed, conflict, synced), the time of the last sync, and
// what can be done with it. Edit keeps the entry's idempotency key: if an earlier attempt reached the server, the changed
// entry is refused and shown as a conflict, never applied over the server's version. Send as new gives a conflicted draft a
// new key, so it becomes a second draft that the Owner reviews like any other.
async function pending() {
  if (!offline.active()) return screen('pending.title', h('p', { class: 'empty' }, t('pending.owner_only')));
  const items = await offline.listPending(), when = await offline.syncedAt();
  const send = async (only) => {
    if (offlineNow()) return status(t('offline.needs_server'), 'error');
    const r = await offline.replay((name, body, key) => api.command(name, body, key), { only });
    status(t('pending.result', r), r.failed || r.conflict ? 'error' : 'ok');
    pending();
  };
  const what = (it) => (it.name === 'set_unresolved_note'
    ? t('pending.note', { account: it.label.account, note: it.body.note || '—' })
    : `${it.label.date} · ${it.label.account} · ${t(`add.${it.label.type}`)} ${it.label.currency} ${it.label.amount} · ${it.label.description}`);
  const card = (it) => {
    const acts = [];
    if (it.state === 'pending' || it.state === 'failed') {
      acts.push(h('button', { type: 'button', class: 'pd-send', onclick: () => send(it.key) }, t('pending.send')));
      acts.push(h('button', { type: 'button', class: 'pd-edit', onclick: () => edit(it, li) }, t('pending.edit')));
    }
    if (it.state === 'conflict' && it.name === 'draft_create_transaction') {
      acts.push(h('button', { type: 'button', class: 'pd-new', onclick: async () => {
        try { await offline.removePending(it.key); await offline.addPending(it.name, it.body, api.newKey(), it.label); } catch { return status(t('offline.not_saved'), 'error'); }
        send();
      } }, t('pending.as_new')));
    }
    if (it.state === 'synced' && it.result && it.result.plan_id) acts.push(h('a', { href: `#/confirm/${it.result.plan_id}`, class: 'pd-open' }, t('add.open_draft')));
    if (it.state !== 'synced') {
      acts.push(h('button', { type: 'button', class: 'pd-discard', onclick: async () => {
        if (!(await ask('discard', { what: what(it) }))) return status(t('confirm.cancelled'), 'info');
        await offline.removePending(it.key); status(t('pending.discarded'), 'ok'); pending();
      } }, t('pending.discard')));
    }
    const li = h('li', { class: `pending st-${it.state}`, 'data-state': it.state, 'data-key': it.key },
      h('p', { class: 'what' }, what(it)),
      h('p', { class: 'state' }, h('span', { class: `st st-${it.state}` }, t(`pending.state.${it.state}`)),
        it.error ? ` · ${i18n.errorText({ code: it.error })}` : '', it.state === 'conflict' ? ` · ${t('pending.conflict_note')}` : ''),
      h('div', { class: 'actions' }, acts));
    return li;
  };
  const edit = (it, li) => {
    const isNote = it.name === 'set_unresolved_note';
    const f = h('form', { class: 'task-form', novalidate: true },
      ...(isNote ? [h('div', { class: 'field' }, h('label', { for: 'pe-note' }, t('unresolved.note')),
        h('textarea', { id: 'pe-note', name: 'note', maxlength: '500', 'data-field': 'cmd_set_unresolved_note.note' }, it.body.note || ''))]
        : [h('div', { class: 'field' }, h('label', { for: 'pe-amt' }, t('add.amount')),
          h('input', { id: 'pe-amt', name: 'amount', inputmode: 'decimal', required: true, value: it.label.amount, 'data-field': 'cmd_draft_create_transaction.amount',
            'data-unsigned': '1', 'data-scale': String(fields.scaleOf(it.label.currency)) })),
        h('div', { class: 'field' }, h('label', { for: 'pe-date' }, t('add.date')),
          h('input', { id: 'pe-date', name: 'date', type: 'date', required: true, value: it.body.transaction_date, 'data-field': 'cmd_draft_create_transaction.transaction_date' })),
        h('div', { class: 'field' }, h('label', { for: 'pe-desc' }, t('add.description')),
          h('input', { id: 'pe-desc', name: 'desc', value: it.body.description, 'data-field': 'cmd_draft_create_transaction.description' }))]),
      h('button', { type: 'submit', class: 'primary', id: 'pe-save' }, t('activity.save')));
    f.addEventListener('submit', async (ev) => {
      ev.preventDefault();
      if (!f.checkValidity()) { f.reportValidity(); return; }
      const el = f.elements;
      let body, label;
      if (isNote) { body = { ...it.body, note: el.note.value.trim() }; label = it.label; }
      else {
        const amt = el.amount.value.trim(), out = it.body.amount.startsWith('-');
        body = { ...it.body, amount: out ? `-${amt}` : amt, transaction_date: el.date.value, description: el.desc.value.trim() || it.body.description };
        label = { ...it.label, amount: amt, date: el.date.value, description: body.description };
      }
      try { await offline.updatePending(it.key, { body, label, state: 'pending', error: null }); } catch { return status(t('offline.not_saved'), 'error'); }
      status(t('pending.saved'), 'ok'); pending();
    });
    li.append(f);
    f.querySelector('input, textarea').focus();
  };
  const open = items.filter((x) => x.state !== 'synced').length;
  screen('pending.title', h('p', { class: 'hint', id: 'pending-sync' }, when ? t('pending.synced_at', { when: i18n.fmtTime(when) }) : t('pending.never')),
    items.length ? h('ul', { class: 'rows pending-list', id: 'pending-list' }, items.map(card)) : h('p', { class: 'empty', id: 'pending-none' }, t('pending.none')),
    open ? h('button', { type: 'button', id: 'pending-send-all', onclick: () => send() }, t('pending.send_all')) : '',
    h('p', { class: 'note' }, t('pending.note_drafts')));
}

// ---------------------------------------------------------------------------------------------- Unresolved Funds notes
// The open Unresolved Funds items (RP-15) with a note each (BR-PWA-3: unresolved notes can be edited offline). A note is
// versioned: Save sends the version the edit started from; another version on the server is refused (NOTE_CONFLICT) and
// the server's note stays. Offline, the Owner's edit waits on this device and is sent the same way.
async function unresolved() {
  let r;
  try { r = await q('unresolved_notes', { as_of: today() }); } catch (e) { return fail(e); }
  const waiting = new Map((await offline.listPending()).filter((x) => x.name === 'set_unresolved_note' && x.state !== 'synced')
    .map((x) => [x.body.clearing_item_id, x]));
  const canEdit = !!entry('bnx.cmd_set_unresolved_note');
  const item = (x) => {
    const w = waiting.get(x.clearing_item_id);
    const li = h('li', { class: 'card uf', 'data-item': x.clearing_item_id, 'data-version': String(x.note_version) },
      h('p', { class: 'name' }, dat(x.account_label), ` · ${x.currency}`, h('small', {}, `${t(`unresolved.kind.${x.kind}`)} · ${t(`unresolved.dir.${x.direction}`)} · ${t('unresolved.opened', { date: x.opened })}`)),
      h('p', { class: 'amt' }, money(x.currency, x.open_amount)),
      h('p', { class: 'note-text' }, x.note ? dat(x.note) : h('span', { class: 'empty' }, t('unresolved.no_note'))),
      w ? h('p', { class: 'note waiting' }, t('unresolved.waiting', { note: w.body.note || '—', state: t(`pending.state.${w.state}`) })) : '',
      canEdit ? h('button', { type: 'button', class: 'uf-edit', onclick: () => edit(x, w, li) }, t('unresolved.edit')) : '');
    return li;
  };
  const edit = (x, w, li) => {
    let key = api.newKey();
    const f = h('form', { class: 'task-form', novalidate: true },
      h('div', { class: 'field' }, h('label', { for: `uf-n-${x.clearing_item_id}` }, t('unresolved.note')),
        h('textarea', { id: `uf-n-${x.clearing_item_id}`, name: 'note', maxlength: '500', 'data-field': 'cmd_set_unresolved_note.note' }, w ? w.body.note : (x.note || ''))),
      h('button', { type: 'submit', class: 'primary uf-save' }, t('activity.save')));
    f.addEventListener('submit', async (ev) => {
      ev.preventDefault();
      const note = f.elements.note.value.trim();
      const label = { account: `${x.account_label} · ${x.currency}` };
      if (w) {                                                       // an edit that is still waiting is changed in place
        try { await offline.updatePending(w.key, { body: { ...w.body, note }, state: 'pending', error: null }); } catch { return status(t('offline.not_saved'), 'error'); }
        status(t('pending.saved'), 'ok'); return unresolved();
      }
      const body = { clearing_item_id: x.clearing_item_id, note, base_version: x.note_version };
      try {
        if (offlineNow()) throw new api.ApiError(0, 'NETWORK');
        const res = await api.command('set_unresolved_note', body, key);
        key = api.newKey(); status(t('unresolved.saved', { v: res.version }), 'ok'); unresolved();
      } catch (e) {
        if (e && e.code === 'NOTE_CONFLICT') { status(t('unresolved.conflict'), 'error'); return unresolved(); }
        if (!e || e.code !== 'NETWORK') return fail(e);
        if (!offline.active()) return status(t('offline.needs_server'), 'error');
        try { await offline.addPending('set_unresolved_note', body, key, label); } catch { return status(t('offline.not_saved'), 'error'); }
        status(t('offline.queued_note'), 'ok'); unresolved();
      }
    });
    li.append(f);
    f.elements.note.focus();
  };
  screen('unresolved.title', h('p', { class: 'hint' }, t('unresolved.hint', { date: r.as_of })),
    r.items.length ? h('ul', { class: 'rows uf-list', id: 'uf-list' }, r.items.map(item)) : h('p', { class: 'empty', id: 'uf-none' }, t('unresolved.none')),
    entry('bnx.q_report') && !offlineNow() ? h('p', {}, h('a', { href: `#/report/RP-15?as_of=${today()}` }, t('unresolved.report'))) : '');
}

// ---------------------------------------------------------------------------------------------------------------- logo
// The header logo (BR-PWA-7, V2.1 CR-05): PNG, JPEG or WebP of at most 1 MB, chosen here by the Owner. The type is read from
// the file's first bytes (never its name) and the image must decode before it is sent; the database checks the bytes again
// and refuses SVG and anything else. The logo is kept in the database (at most 10, each kept with its SHA-256) and copied to
// the instance's Drive folder by the Executor. Changing the logo changes the header only: no ledger row, never the app icon.
const LOGO_MAX = 1048576;
function sniffImage(b) {
  const at = (i, ...xs) => xs.every((x, k) => b[i + k] === x);
  if (b.length >= 8 && at(0, 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)) return 'image/png';
  if (b.length >= 3 && at(0, 0xff, 0xd8, 0xff)) return 'image/jpeg';
  if (b.length >= 12 && at(0, 0x52, 0x49, 0x46, 0x46) && at(8, 0x57, 0x45, 0x42, 0x50)) return 'image/webp';
  return null;
}
function base64(bytes) {
  let s = '';
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s);
}
async function logoScreen() {
  if (offlineNow()) return screen('logo.title', h('p', { class: 'note' }, t('offline.needs_server')));
  let L;
  try { L = await api.query('logo_list'); } catch (e) { return fail(e); }
  let picked = null, key = api.newKey();
  const prev = h('img', { id: 'logo-preview', alt: t('logo.preview'), hidden: true });
  const go2 = h('button', { type: 'button', class: 'primary', id: 'logo-upload', disabled: true }, t('logo.upload'));
  const file = h('input', { type: 'file', id: 'logo-file', accept: 'image/png,image/jpeg,image/webp', 'data-field': 'ui.logo_file' });
  const refuse = (k) => { picked = null; go2.disabled = true; prev.hidden = true; status(t(k), 'error'); };
  file.addEventListener('change', async () => {
    const f = file.files && file.files[0];
    if (!f) return;
    if (f.size > LOGO_MAX) return refuse('error.LOGO_TOO_LARGE');
    const bytes = new Uint8Array(await f.arrayBuffer());
    const type = sniffImage(bytes);
    if (!type) return refuse('error.LOGO_TYPE_REFUSED');
    try { if (self.createImageBitmap) (await createImageBitmap(new Blob([bytes], { type }))).close(); } catch { return refuse('error.LOGO_TYPE_REFUSED'); }
    picked = bytes; go2.disabled = false;
    prev.src = `data:${type};base64,${base64(bytes)}`; prev.hidden = false;     // the CSP allows data: images, not blob:
    status(t('logo.ready', { type: type.replace('image/', '').toUpperCase(), kb: Math.ceil(bytes.length / 1024) }), 'ok');
  });
  go2.addEventListener('click', async () => {
    if (!picked) return;
    try {
      const r = await api.command('logo_upload', { content_base64: base64(picked), activate: true }, key);
      key = api.newKey(); S.logoV = r.sha256; nav();
      S.flash = [t(r.already ? 'logo.already' : 'logo.uploaded'), 'ok']; logoScreen();
    } catch (e) { fail(e); }
  });
  const row = (x) => h('li', { class: 'card logo-item', 'data-logo': x.logo_id, 'data-active': String(x.logo_id === L.active_logo_id) },
    h('img', { src: `/app/logo?id=${x.logo_id}`, alt: t('logo.preview'), class: 'thumb', loading: 'lazy' }),
    h('p', {}, `${x.media_type.replace('image/', '').toUpperCase()} · ${Math.ceil(x.size_bytes / 1024)} KB · ${i18n.fmtTime(x.uploaded_at)}`),
    x.logo_id === L.active_logo_id ? h('p', { class: 'st st-active' }, t('logo.in_use'))
      : h('button', { type: 'button', class: 'logo-use', onclick: async () => {
        try { const r = await api.command('logo_select', { logo_id: x.logo_id }); S.logoV = r.sha256; nav(); S.flash = [t('logo.selected'), 'ok']; logoScreen(); } catch (e) { fail(e); }
      } }, t('logo.use')));
  const fl = S.flash; S.flash = null;
  screen('logo.title', h('p', { class: 'hint' }, t('logo.hint', { n: L.limit })),
    h('div', { class: 'field' }, h('label', { for: 'logo-file' }, t('logo.choose')), file), prev, go2,
    h('h2', {}, t('logo.stored', { n: L.logos.length, limit: L.limit })),
    L.logos.length ? h('ul', { class: 'rows logo-list', id: 'logo-list' }, L.logos.map(row)) : h('p', { class: 'empty' }, t('logo.none')));
  if (fl) status(fl[0], fl[1]);
}

// --------------------------------------------------------------------------------------------------------------- login
// Google Identity Services is loaded only on this screen (CSP allows exactly its client script and frame)
function login() {
  const box = h('div', { id: 'gsi' });
  screen('login.title', h('p', {}, t('login.text')), box);
  if (!S.cfg || !S.cfg.google_client_id) return;
  const go2 = () => {
    window.google.accounts.id.initialize({ client_id: S.cfg.google_client_id, callback: async (r) => {
      try { await api.signIn(r.credential); boot(); } catch (e) {
        // installer probe (M0-A runbook): an unknown but verified Google account sees its own subject, to send to the installer.
        // Not through fail(): its UNAUTHENTICATED path re-boots to a fresh login screen and would remove the note (F-M0A-03).
        const sub = e.body && e.body.install_probe_subject;
        if (sub) { status(t('login.failed'), 'error'); box.after(h('p', { class: 'note', id: 'probe' }, t('login.probe', { sub }))); return; }
        status(t('login.failed'), 'error'); fail(e);
      }
    } });
    window.google.accounts.id.renderButton(box, { type: 'standard', locale: i18n.current() === 'zh' ? 'zh_CN' : 'en' });
  };
  if (window.google && window.google.accounts) return go2();
  const s = document.createElement('script');
  s.src = 'https://accounts.google.com/gsi/client'; s.async = true; s.onload = go2;
  document.head.append(s);
}

// -------------------------------------------------------------------------------------------------------------- router
function go(path) { location.hash = `#/${path}`; }

async function render() {
  S.cachedAt = null;
  nav();
  const fl = S.flash; S.flash = null;                // a result that moved to another screen is shown there (e.g. Edit → Save)
  status(fl ? fl[0] : '', fl ? fl[1] : 'info');
  if (!S.me) return login();
  const [path, qs] = (location.hash.slice(2) || 'home').split('?');
  const params = new URLSearchParams(qs || '');
  const [r, arg] = path.split('/');
  try {
    if (r === 'add') return await add();
    if (r === 'activity') return await activity(params);
    if (r === 'tx') return await tx(arg, params);
    if (r === 'review') return await review();
    if (r === 'confirm') return await confirm(arg, params);
    if (r === 'reports') return await reports();
    if (r === 'report') return await reportScreen(arg, params);
    if (r === 'task' && arg === 'bnx.q_report' && RP[params.get('report_code')]) return await reportScreen(params.get('report_code'), params);   // links of older releases
    if (r === 'accounts') return await accounts();
    if (r === 'account') return await account(arg);
    if (r === 'menu') return menu();
    if (r === 'task') return await task(decodeURIComponent(arg), params);
    if (r === 'settings') return await settings();
    if (r === 'documents') return await documents();
    if (r === 'upload') return upload();
    if (r === 'onboarding') return await onboarding(params);
    if (r === 'setup') return await setup();
    if (r === 'handoff' && arg === 'prepare') return await handoffPrepare(params);
    if (r === 'handoff' && arg === 'import') return await handoffImport();
    if (r === 'handoff') return await handoff();
    if (r === 'consent') return await consentScreen(params);
    if (r === 'connections') return await connections();
    if (r === 'batch') return await batch(params);
    if (r === 'pending') return await pending();
    if (r === 'unresolved') return await unresolved();
    if (r === 'logo') return await logoScreen();
    return await home();
  } catch (e) { fail(e); }
}

async function boot() {
  S.me = null; S.ledger = null; S.offline = false;
  try { S.cfg = await api.config(); } catch { S.cfg = null; }
  try {
    S.me = await api.query('whoami');
    S.tier = TIER[S.me.role] || 0;
    const c = await api.catalog();
    S.cat = new Map(c.entries.map((e) => [e.core_function, e]));
    S.menu = S.menu || await (await fetch('/app/menu.json', { cache: 'no-cache' })).json();
    await offline.bind(S.me, c);                 // the Owner's own store is kept; any other session wipes the device first
    legacyQueue();
    sync();
  } catch (e) {
    S.me = null;
    // offline start (BR-PWA-3): the Owner's last synced view, or the sign-in screen saying it is offline
    const off = e && e.code === 'NETWORK' ? await offline.restore() : null;
    if (off) {
      S.me = off.me; S.tier = TIER[S.me.role] || 0; S.offline = true;
      S.cat = new Map(off.catalog.entries.map((x) => [x.core_function, x]));
      try { S.menu = S.menu || await (await fetch('/app/menu.json')).json(); } catch { S.menu = { items: [] }; }
    } else if (!e || e.code !== 'UNAUTHENTICATED') status(e && e.code === 'NETWORK' ? t('app.offline') : i18n.errorText(e), 'error');
  }
  render();
}

// entries made offline (offline.js) are sent whenever the browser is back online with the Owner signed in
async function sync() {
  if (!S.me || S.offline || !offline.active()) return;
  const r = await offline.replay((name, body, key) => api.command(name, body, key));
  if (r.synced || r.failed || r.conflict) status(t('pending.result', r), r.failed || r.conflict ? 'error' : 'ok');
}
// V1 drafts queued before this release (queue.js, bnx-queue): sent once under the signed-in session, then the store is removed
async function legacyQueue() {
  try {
    if (await queue.count()) {
      const r = await queue.replay((name, body, key) => api.command(name, body, key));
      if (r.sent.length || r.refused.length) status(t('queue.sent', { n: r.sent.length, refused: r.refused.length }), r.refused.length ? 'error' : 'ok');
      if (r.left) return;                        // still offline: kept for the next start
    }
    await queue.drop();
  } catch { /* storage unavailable */ }
}
window.addEventListener('online', () => { if (S.offline) boot(); else { sync(); legacyQueue(); } });
window.addEventListener('hashchange', () => { S.navigated = true; render(); });
// the skip link moves focus to the content without touching the hash (the hash is the router)
document.querySelector('.skip').addEventListener('click', (e) => { e.preventDefault(); main().focus(); });
window.addEventListener('online', () => document.body.classList.remove('offline'));
window.addEventListener('offline', () => document.body.classList.add('offline'));
await i18n.load();
fields.observe(main());                                    // as-typed field rules on every screen (BR-PWA-2, BR-PWA-6)
if (!navigator.onLine) document.body.classList.add('offline');
// a new shell took over this page (sw.js): the page still runs the old files, so it asks to reload, in the chosen language
// (PR #98 review P1-4). The first install (no worker before) needs no reload.
function updateNotice() {
  if (document.getElementById('update-banner')) return;
  document.body.prepend(h('div', { id: 'update-banner', class: 'update-banner', role: 'status' }, t('app.update_ready'), ' ',
    h('button', { type: 'button', id: 'update-reload', onclick: () => location.reload() }, t('app.update_reload'))));
}
if ('serviceWorker' in navigator) {
  const hadWorker = !!navigator.serviceWorker.controller;
  navigator.serviceWorker.addEventListener('controllerchange', () => { if (hadWorker) updateNotice(); });
  navigator.serviceWorker.register('/app/sw.js', { scope: '/app/' }).catch(() => {});
}
boot();
