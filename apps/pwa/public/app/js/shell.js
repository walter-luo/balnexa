// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// The frame of the app (Owner 2026-12-25, layout approved from the sample): the main menu in one level, the title band with the key
// figures of a screen, the year band, the reminder row, the hand-over to the AI host, and what every screen needs to read data and
// to draw itself. A module (js/property.js, js/family.js) imports from this file and from parts.js only, and calls register().
import * as api from './api.js';
import * as offline from './offline.js';
import * as i18n from './i18n.js';
import { h, codeNode } from './render.js';
import * as fields from './fields.js';
import { icon, taskIcon } from './icons.js';
import { errorText as ruleText } from './field_check.js';
export const { t } = i18n;

// a value the household typed (a name, a note) is data, not screen text: it is shown as typed, in either language
export const dat = (v) => h('span', { class: 'data' }, v ?? '');
// a hold reason in the chosen language; one the catalog does not name says so and keeps the code (PR #98 review P1-1)
export const holdStr = (c) => (i18n.has(`hold.${c}`) ? t(`hold.${c}`) : i18n.current() === 'en' ? c : `${t('app.untranslated_value')} (${c})`);
export const holdText = (c) => (i18n.has(`hold.${c}`) ? t(`hold.${c}`) : codeNode(c));
// a catalog text whose placeholders take nodes (such as a data span) as well as strings
export const tn = (key, vars) => t(key).split(/\{(\w+)\}/).map((part, i) => (i % 2 ? (vars[part] ?? `{${part}}`) : part));
export const lng = () => (i18n.current() === 'zh' ? 'zh-Hans' : 'en');
export const today = () => new Date().toLocaleDateString('en-CA');           // the viewer's calendar day, ISO

// the state of the page. turn = which screen is being drawn (see live); year and mon = the chosen period (mon 0 = the whole year)
export const S = { navigated: false, me: null, tier: 0, cat: new Map(), menu: null, ledger: null, rows: new Map(), cfg: null, flash: null,
  offline: false, cachedAt: null, logoV: null, turn: 0, year: Number(today().slice(0, 4)), mon: 0, count: {}, up: null, flow: new Map(),
  boot: () => {}, render: () => {} };                                        // main.js fills in the last two
export const main = () => document.getElementById('view');
export const body = () => main().querySelector('.view') || main();           // where a screen puts what comes later

// ------------------------------------------------------------------------------------------------------- reading data
// One screen at a time (Issue-Log 055): every reading belongs to the screen that asked. When another screen was opened meanwhile, the
// answer is not delivered, so a late screen stops at its await and never draws over the one that is open. A reading that has not left
// yet is not sent at all. At most four readings of a screen run at the same time, in the order they were asked; those of a screen that
// was left do not hold back the screen that is open.
const LIMIT = 4, waiting = [];
let busy = 0, of = 0;
function pump() {
  if (of !== S.turn) { of = S.turn; busy = 0; }
  while (busy < LIMIT && waiting.length) {
    const w = waiting.shift();
    if (w.turn !== S.turn) continue;
    busy += 1;
    w.job().then((v) => { if (w.turn === S.turn) w.ok(v); }, (e) => { if (w.turn === S.turn) w.no(e); }).finally(() => { if (w.turn === of) busy -= 1; pump(); });
  }
}
export const live = (job) => new Promise((ok, no) => { waiting.push({ turn: S.turn, job, ok, no }); pump(); });
// a query of the Owner's everyday screens (BR-PWA-3, offline.js): live from the server, its answer kept on this device; with no
// connection, the answer of the last sync, and the screen says when that was. Any other caller gets the server's answer only.
export const offlineNow = () => S.offline || !navigator.onLine;
async function kept(name, args) {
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
export const q = (name, args = {}) => live(() => kept(name, args));
export const read = (name, args = {}) => live(() => api.query(name, args));   // never kept on the device
// a screen that draws itself again after a command, only while it is still the open one
export function again(route, fn, ...args) { if (routeName() === route) { S.turn += 1; return fn(...args); } return undefined; }
export function go(path) { location.hash = `#/${path}`; }
export function goFrom(route, path) { if (routeName() === route) go(path); }    // after a command: only from the screen that sent it

// ------------------------------------------------------------------------------------------------------------ messages
export function status(msg, kind = 'info') {
  const el = document.getElementById('status');
  el.className = `status ${kind}`;
  el.textContent = msg || '';
  // R21 (ISS-20261125-032): an error is never left out of sight, e.g. under a long form or an opened <details>, and never
  // behind the bottom navigation (PR #80 review): the page scrolls above the navigation, so scrolling to it is enough
  if (kind === 'error' && msg && typeof el.scrollIntoView === 'function') el.scrollIntoView({ block: 'nearest' });
}
// a field the Gateway refused by its rule (BR-INT-3, 422 VALIDATION_FAILED with field and rule) is named with the rule's text
export const errText = (e) => (e && e.code === 'VALIDATION_FAILED' && e.rule
  ? `${t('error.VALIDATION_FAILED', { field: i18n.fieldName(e.field) })} ${ruleText(e.rule, i18n.current())}` : i18n.errorText(e));
export const fail = (e) => { status(errText(e), 'error'); if (e && e.code === 'UNAUTHENTICATED') setTimeout(() => S.boot(), 50); };
// risky actions ask first (BR-PWA-2): approve a batch, delete a pending entry, correct a posted entry, restore
export const ask = (what, vars = {}) => fields.confirmDialog({ title: t(`confirm.${what}.title`, vars), body: t(`confirm.${what}.body`, vars),
  confirm: t(`confirm.${what}.ok`, vars), cancel: t('confirm.cancel') });

// ------------------------------------------------------------------------------------------- choices kept on this device
export function keep(name, v) {
  try {
    if (v === undefined) return localStorage.getItem(`bnx.${name}`);
    localStorage.setItem(`bnx.${name}`, String(v));
  } catch { /* private mode: per page only */ }
  return v ?? null;
}
// text size (BR-PWA-1, V2.1 CR-03): 100 % to 200 %; the whole page scales (app.css --ts)
export const SIZES = [1, 1.25, 1.5, 1.75, 2];
export let TS = 1;
export function textSize(v = Number(keep('ts')) || 1) {
  TS = SIZES.includes(v) ? v : 1;
  document.documentElement.style.setProperty('--ts', String(TS));
  document.documentElement.classList.toggle('big', TS >= 1.5);
  keep('ts', TS);
  return TS;
}
// the style of the app (Owner 2026-12-25): four looks, same screens and same text (app.css, html data-style). A name of an older
// release (classic, forest) opens in the first one
export const STYLES = ['gallery', 'temple', 'print', 'town'];
export function styleOf(v = keep('style')) {
  const s = STYLES.includes(v) ? v : STYLES[0];
  document.documentElement.dataset.style = s;
  keep('style', s);
  return s;
}
// the AI host of the hand-over button: Claude unless ChatGPT was chosen (Owner 2026-12-24)
export const AI = { claude: ['Claude', 'https://claude.ai/new'], chatgpt: ['ChatGPT', 'https://chatgpt.com/'] };
// the choice belongs to the sign-in (BR-MEM-7): the server's answer counts, this device's own choice only where there is none yet
export const aiHost = (v) => {
  if (v !== undefined) {
    keep('ai', v);
    if (S.me) { S.me.ai_host = v; if (entry('bnx.cmd_set_my_ai')) api.command('set_my_ai', { ai_host: v }).catch(fail); }
  }
  const x = (S.me && S.me.ai_host) || keep('ai');
  return Object.hasOwn(AI, x || '') ? x : 'claude';
};
// with one AI for the household the Owner alone uses it, and a viewer has none: no AI button and no AI choice
export const mayAi = () => !!S.me && S.me.role !== 'viewer' && (S.me.role === 'owner' || S.me.ai_setup !== 'one_ai');
textSize(); styleOf();

// ------------------------------------------------------------------------------------------------------------- the catalog
// tasks with a dedicated screen; every other task uses the generic renderers
export const DEDICATED = { 'bnx.q_handoff_status': 'handoff', 'bnx.cmd_handoff_prepare': 'handoff/prepare', 'bnx.cmd_handoff_import': 'handoff/import',
  'bnx.q_ai_connections': 'connections', 'bnx.q_doc_redaction_queue': 'documents',
  'bnx.cmd_register_evidence': 'upload', 'bnx.q_onboarding_jobs': 'onboarding', 'bnx.q_account_drafts': 'batch',
  'bnx.q_unresolved_notes': 'unresolved', 'bnx.cmd_set_unresolved_note': 'unresolved',
  'bnx.q_logo_list': 'logo', 'bnx.cmd_logo_upload': 'logo', 'bnx.cmd_logo_select': 'logo' };
// the links of a menu item: tasks that share a dedicated screen give one link, named by the first of them
export function taskLinks(tasks) {
  const seen = new Set(), href = (fn) => DEDICATED[fn] || `task/${fn}`;
  return tasks.filter((fn) => !seen.has(href(fn)) && seen.add(href(fn)))
    .map((fn) => h('li', {}, h('a', { href: `#/${href(fn)}`, 'data-task': fn }, icon(taskIcon(fn)), h('span', {}, t(`task.${fn}`)))));
}
// a task whose module flags (CRA, CRA.<group>; whoami features, 9082) are off is hidden; the Core refuses it anyway
export const moduleOn = (e) => !S.me || !S.me.features || (e.module_flags || []).every((f) => S.me.features[f] !== false);
export const visible = (e) => !!e && e.channels.includes('pwa') && (e.tier === null || e.tier <= S.tier) && moduleOn(e);
export const entry = (fn) => { const e = S.cat.get(fn); return visible(e) ? e : null; };

// ----------------------------------------------------------------------------------------------------------- the main menu
// one level (Owner 2026-12-25, item 6): [id, route, icon, a right it needs]. The text is menu.main.<id> and menu.main.<id>.sub
const MENU = [
  ['home', 'home', 'home'], ['accounts', 'accounts', 'accounts', 'bnx.q_f1_balances'], ['activity', 'activity', 'activity', 'bnx.q_f2_transactions'],
  ['add', 'add', 'add'], ['review', 'review', 'review', 'bnx.q_review_queue'], ['bills', 'bills', 'bell', 'bnx.q_upcoming'],
  ['property', 'property', 'loan', 'bnx.q_report'], ['invest', 'invest', 'investment', 'bnx.q_report'], ['files', 'files', 'document', 'bnx.q_report'],
  ['reports', 'reports', 'reports', 'bnx.q_report'], ['tax', 'tax', 'tag', 'bnx.q_report'], ['family', 'family', 'person'], ['settings', 'settings', 'settings'],
].map(([id, route, ic, right]) => ({ id, route, icon: ic, show: () => !right || !!entry(right) }));
export const ROUTES = new Map();                                              // route -> (argument, parameters) => draws the screen
// which menu entry a route belongs to; a route not named here belongs to Settings
const UNDER = { tx: 'activity', account: 'accounts', setup: 'accounts', confirm: 'review', batch: 'review', unresolved: 'review', pending: 'review', report: 'reports',
  documents: 'files', upload: 'files', onboarding: 'files', connections: 'family' };
// a module takes its entry of the menu: { id, routes: { route: draw }, under: [routes], show: () => bool, sub: () => text, badge: () => number,
// notice: () => a node shown at the top of every screen, or '' }
export function register({ id, routes = {}, under = [], ...own }) {
  const m = MENU.find((x) => x.id === id);
  if (m) Object.assign(m, own);
  for (const [r, draw] of Object.entries(routes)) { ROUTES.set(r, draw); if (id && r !== id) UNDER[r] = id; }
  for (const r of under) UNDER[r] = id;
}
export const routeName = () => (location.hash.split('/')[1] || 'home').split('?')[0];
export const placeOf = (r = routeName()) => (MENU.some((m) => m.route === r) ? r : UNDER[r] || 'settings');
const PHONE = ['home', 'accounts', 'activity', 'review'];                      // the bottom bar of a phone, and the menu after them
const badge = (m) => { const n = m.badge ? m.badge() : S.count[m.id]; return n ? h('span', { class: 'n', 'aria-label': t('shell.waiting', { n }) }, String(n)) : ''; };
const subText = (m) => { const v = m.sub ? m.sub() : S.count[m.id] ? t('shell.waiting', { n: S.count[m.id] }) : null; return v || t(`menu.main.${m.id}.sub`); };

export function nav() {
  const cur = placeOf(), items = S.me ? MENU.filter((m) => m.show()) : [];
  const link = (m, kids, attrs = {}) => h('a', { href: `#/${m.route}`, 'aria-current': cur === m.id ? 'page' : null, ...attrs }, icon(m.icon), kids, badge(m));
  document.getElementById('side').replaceChildren(h('ul', {}, items.map((m) => h('li', {}, link(m, h('span', {}, t(`menu.main.${m.id}`)))))));
  const tabs = PHONE.map((id) => MENU.find((m) => m.id === id));
  const el = document.getElementById('nav');
  el.replaceChildren(h('ul', {}, tabs.map((m) => h('li', {}, link(m, h('span', {}, t(`menu.main.${m.id}`))))),
    h('li', {}, h('a', { href: '#/menu', id: 'nav-menu', role: 'button', 'aria-haspopup': 'dialog', 'aria-current': PHONE.includes(cur) ? null : 'page',
      onclick: (e) => { e.preventDefault(); if (S.me) menuSheet(items, cur); } }, icon('more'), h('span', {}, t('nav.menu'))))));
  document.getElementById('side').setAttribute('aria-label', t('nav.main'));
  el.setAttribute('aria-label', t('nav.main'));
  header();
  document.querySelector('.skip').textContent = t('app.skip');
  document.querySelector('.offline-banner').textContent = t('app.offline');
  logo();
  reminder();
}
// the whole menu on a phone: every entry with what it holds; "All functions" is the page with every single task
function menuSheet(items, cur) {
  const d = sheet('menu-sheet', t('nav.menu'), h('ul', { class: 'g' }, items.map((m) => h('li', {}, h('a', { href: `#/${m.route}`, 'aria-current': cur === m.id ? 'page' : null, onclick: () => d.close() },
    icon(m.icon), h('span', {}, h('b', {}, t(`menu.main.${m.id}`)), h('small', {}, subText(m))))))),
    h('p', {}, h('a', { href: '#/menu', class: 'lk', onclick: () => d.close() }, t('menu.title'))));
}
// a dialog of the frame: a sheet from below on a phone, a panel elsewhere (app.css); it is removed when it closes
export function sheet(id, title, ...kids) {
  document.getElementById(id)?.remove();
  const d = h('dialog', { id, class: 'sheet', 'aria-labelledby': `${id}-h` }, h('header', {}, h('h2', { id: `${id}-h` }, title),
    h('button', { type: 'button', class: 'x', 'aria-label': t('shell.close'), onclick: () => d.close() }, '×')), ...kids);
  d.addEventListener('close', () => d.remove());
  d.addEventListener('click', (e) => { if (e.target === d) d.close(); });
  document.body.append(d);
  d.showModal();
  return d;
}

// the header: style (wide screens; Settings has it for every screen), language, text size, the hand-over to the AI
function header() {
  const pct = (v) => `${Math.round(v * 100)} %`;
  document.getElementById('user').replaceChildren(
    ...(S.me ? [h('label', { class: 'sel', id: 'top-style' }, icon('picture'), h('select', { 'aria-label': t('settings.style'), 'data-field': 'ui.style',
      onchange: (e) => { styleOf(e.target.value); if (routeName() === 'settings') S.render(); } },
      STYLES.map((v) => h('option', { value: v, selected: v === document.documentElement.dataset.style }, t(`settings.style.${v}`)))))] : []),
    h('button', { type: 'button', class: 'ctl', id: 'lang', lang: i18n.other() === 'zh' ? 'zh-Hans' : 'en', 'aria-label': `${t('app.lang.label')}: ${t('app.lang')}`,
      onclick: async () => { await i18n.load(i18n.other()); S.render(); } }, icon('globe'), h('span', {}, t('app.lang'))),
    h('button', { type: 'button', class: 'ctl', id: 'ts', 'aria-label': `${TS >= 2 ? 'A−' : 'A+'} · ${t('app.textsize.next', { now: pct(TS) })}`,
      onclick: () => { textSize(SIZES[(SIZES.indexOf(TS) + 1) % SIZES.length]); nav(); document.getElementById('ts').focus(); status(t('app.textsize.now', { now: pct(TS) }), 'ok'); } },
      TS >= 2 ? 'A−' : 'A+'),
    ...(mayAi() ? [h('button', { type: 'button', class: 'ctl primary', id: 'to-ai', 'aria-label': t('ai.button'), onclick: aiSheet }, icon('spark'), h('span', {}, t('ai.button')))] : []));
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

// ------------------------------------------------------------------------------------------------- the hand-over to the AI
// Balnexa never calls an AI. The button prepares a request in words, the person copies it and opens the AI host's own website; the AI
// reads the ledger through its own connection, and what it proposes comes back to Review. The text names the person, the screen
// and the period only (the person, so that an AI connected as somebody else stops, BR-MEM-7); the page sends nothing, and the link
// carries nothing (Owner 2026-12-24; AT-NOAI-00)
function aiSheet() {
  const host = aiHost(), [name, url] = AI[host];
  const at = S.title || t('app.title');
  const text = h('textarea', { id: 'ai-text', rows: 6, 'data-field': 'ui.ai_text' });
  text.value = `${t('ai.identity', { name: S.me.display_name })}\n${t('ai.request', { screen: at, period: period().name })}`;
  sheet('ai-sheet', t('ai.title'), h('p', {}, t('ai.how', { host: name })), h('div', { class: 'field' }, h('label', { for: 'ai-text' }, t('ai.text')), text),
    h('div', { class: 'row' }, h('button', { type: 'button', id: 'ai-copy', onclick: async (e) => {
      try { await navigator.clipboard.writeText(text.value); } catch { text.select(); document.execCommand('copy'); }
      e.target.closest('button').querySelector('span').textContent = t('ai.copied');
    } }, icon('document'), h('span', {}, t('ai.copy'))),
    h('a', { class: 'btn primary', id: 'ai-open', href: url, target: '_blank', rel: 'noopener noreferrer' }, icon('link'), h('span', {}, t('ai.open', { host: name })))),
    h('p', { class: 'hint' }, t('ai.choice')));
}

// ---------------------------------------------------------------------------------------------------------- the reminder
// a recurring payment that is due within three days, as a row of the page above the bottom bar (nothing lies over the text). "Do not
// remind again" is kept on this device; it changes nothing in the ledger and does not say that something was paid
const quiet = () => { try { return JSON.parse(keep('quiet') || '[]'); } catch { return []; } };
export const billKey = (x) => `${x.series_id || x.loan_id}|${x.due_date}`;
export const isQuiet = (x) => quiet().includes(billKey(x));
export function setQuiet(x, on) { keep('quiet', JSON.stringify([...quiet().filter((k) => k !== billKey(x)), ...(on ? [billKey(x)] : [])].slice(-200))); reminder(); }
// what the loans add to the list (q_upcoming.loan_items; an answer kept from an older release has none): the next payment, the end of a
// term, and one line for each loan with due dates that have no recorded payment, however many there are
export function loanDues(r) {
  const l = (r && r.loan_items) || [], open = {};
  for (const x of l) if (x.kind === 'PAYMENT_NOT_RECORDED') (open[x.loan_id] = open[x.loan_id] || []).push(x);
  return [...Object.values(open).map((o) => ({ ...o[0], n: o.length, expected_amount: o.length === 1 ? o[0].expected_amount : null })), ...l.filter((x) => x.kind !== 'PAYMENT_NOT_RECORDED')];
}
// the number at "Bills": what asks for something; the end of a term is information
export const countDues = (r) => { S.up = r; S.count.bills = [...r.items, ...loanDues(r).filter((x) => x.kind !== 'TERM_END')].filter((x) => !isQuiet(x)).length; nav(); };
export const daysTo = (d) => Math.round((Date.parse(d) - Date.parse(today())) / 864e5);
export function reminder() {
  // a loan payment is announced before its day; a past one without a record may well be paid, so it waits on Home and Bills instead
  const all = S.me && S.up ? [...S.up.items, ...loanDues(S.up).filter((y) => y.kind === 'PAYMENT_DUE')].sort((a, b) => (a.due_date < b.due_date ? -1 : a.due_date > b.due_date ? 1 : 0)) : [];
  const el = document.getElementById('note'), x = all.find((y) => daysTo(y.due_date) <= 3 && !isQuiet(y) && !(S.later || []).includes(billKey(y)));
  el.hidden = !x;
  if (!x) return el.replaceChildren();
  const n = daysTo(x.due_date);
  return el.replaceChildren(icon('bell'), h('span', {}, h('b', {}, t(n < 0 ? 'bills.overdue' : n === 0 ? 'bills.today' : 'bills.in_days', { n: Math.abs(n) })),
    h('small', {}, dat(x.payee || x.account_label), ` ${x.due_date} `, `${x.expected_amount} ${x.currency}`)),
    h('button', { type: 'button', id: 'note-quiet', onclick: () => { setQuiet(x, true); if (routeName() === 'bills') S.render(); } }, t('bills.quiet')),
    h('button', { type: 'button', class: 'x', 'aria-label': t('bills.later'), onclick: () => { S.later = [...(S.later || []), billKey(x)]; reminder(); } }, '×'));
}

// ------------------------------------------------------------------------------------------------------------ the period
const pad = (n) => String(n).padStart(2, '0');
export const monthName = (m, short = false) => new Intl.DateTimeFormat(i18n.current() === 'zh' ? 'zh-Hans' : 'en', { month: short ? 'short' : 'long', timeZone: 'UTC' }).format(new Date(Date.UTC(2024, m - 1, 1)));
export function monthRange(m) {
  const [y, mo] = m.split('-').map(Number);
  const last = new Date(Date.UTC(y, mo, 0)).getUTCDate();
  return { from: `${m}-01`, to: `${m}-${String(last).padStart(2, '0')}`, y, mo, last };
}
// the chosen year, or one month of it. to = its last day, today at the latest; a report "as of" uses that day
export function period(y = S.year, m = S.mon) {
  const now = today(), from = `${y}-${pad(m || 1)}-01`, end = m ? monthRange(`${y}-${pad(m)}`).to : `${y}-12-31`;
  return { y, m, from, to: end > now && from <= now ? now : end, name: m ? t('period.month', { y, m: monthName(m) }) : t('period.year', { y }) };
}
export function setPeriod(y, m, focus) { S.year = y; S.mon = m; S.focus = focus || null; S.keep = true; S.render(); }
// income and spending of the twelve months of a year, one reading a year (RP-05 by month); each currency for itself, never converted
export async function yearFlow(y = S.year) {
  const now = today();
  if (!entry('bnx.q_report') || `${y}-01-01` > now) return null;
  const k = `${y}|${lng()}|${S.me && S.me.member_id}`, c = S.flow.get(k);
  if (c && c.n === api.sent.commands && Date.now() - c.at < 60000) return c.r;
  const r = await q('report', { report_code: 'RP-05', lang: lng(), date_from: `${y}-01-01`, date_to: period(y, 0).to, compare: 'month' });
  S.flow.set(k, { at: Date.now(), n: api.sent.commands, r });
  return r;
}
// the currency of the bars: Canadian dollars when the year has any, else the first one of the report
export const mainCur = (tot) => { const c = Object.keys(tot || {}); return c.includes('CAD') ? 'CAD' : c[0] || null; };
function yearBand() {
  const now = today(), y = S.year, cy = Number(now.slice(0, 4));
  const step = (d) => h('button', { type: 'button', id: d < 0 ? 'yr-prev' : 'yr-next', disabled: d > 0 && y >= cy, 'aria-label': t(d < 0 ? 'period.prev' : 'period.next'),
    onclick: () => setPeriod(y + d, 0, d < 0 ? 'yr-prev' : 'yr-next') }, h('span', { 'aria-hidden': 'true' }, d < 0 ? '‹' : '›'));
  const future = (m) => `${y}-${pad(m)}` > now.slice(0, 7), months = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
  const btn = (m) => h('button', { type: 'button', id: `mon-${m}`, 'data-month': `${y}-${pad(m)}`, 'aria-pressed': S.mon === m ? 'true' : 'false', disabled: future(m),
    'aria-label': monthName(m), onclick: () => setPeriod(y, S.mon === m ? 0 : m, `mon-${m}`) }, h('i', { 'aria-hidden': 'true' }), h('span', { 'aria-hidden': 'true', class: 'l' }, monthName(m, true)), h('span', { 'aria-hidden': 'true', class: 's' }, String(m)));
  const el = h('div', { id: 'year', role: 'group', 'aria-label': t('period.title') }, h('div', { class: 'yr' }, step(-1), h('b', { id: 'yr-now' }, String(y)), step(1),
    h('label', { class: 'sel mm' }, icon('calendar'), h('select', { id: 'yr-mon', 'aria-label': t('activity.month'), 'data-field': 'ui.period_month', onchange: (e) => setPeriod(y, Number(e.target.value), 'yr-mon') },
      h('option', { value: '0', selected: !S.mon }, t('period.whole')), months.filter((m) => !future(m)).map((m) => h('option', { value: String(m), selected: S.mon === m }, monthName(m)))))),
    h('div', { class: 'mon' }, months.map(btn)));
  yearFlow().then((r) => {
    const cur = r && mainCur(r.totals); if (!cur) return;
    const rows = r.rows.filter((x) => x.currency === cur && x.period), max = Math.max(1, ...rows.flatMap((x) => [Number(x.income), Number(x.expense)]));
    for (const x of rows) {
      const b = el.querySelector(`[data-month="${x.period}"]`); if (!b) continue;
      b.style.setProperty('--a', String(Math.max(0, Number(x.income) / max))); b.style.setProperty('--b', String(Math.max(0, Number(x.expense) / max)));
      b.setAttribute('aria-label', t('period.flow', { month: monthName(Number(x.period.slice(5))), income: `${x.income} ${cur}`, expense: `${x.expense} ${cur}` }));
      b.title = b.getAttribute('aria-label');
    }
  }, () => { /* the band works without its bars */ });
  return el;
}

// ------------------------------------------------------------------------------------------------------------ the screen
// key figures of a screen: [[name, figure, class, id], …], the first one large
export const keys = (list) => { const l = list.filter(Boolean); return l.length ? h('div', { class: 'key' }, l.map(([k, v, cls, id], i) => h('div', { class: i ? null : 'w', id: id || null }, h('span', {}, k), h('b', { class: `${i ? '' : 'big '}${cls || ''}`.trim() || null }, v)))) : ''; };
export function setKeys(list) { const b = document.getElementById('band'); b.querySelector('.key')?.remove(); const k = keys(list); if (k) b.append(k); }
// head = the catalog key of the title, or { title, name (a title that is data), keys, year: true for the year band }
export function screen(head, ...kids) {
  const o = typeof head === 'string' ? { title: head } : head, place = S.me ? placeOf() : 'settings';
  document.body.dataset.place = place;
  const own = MENU.find((m) => m.id === place);
  const h1 = h('h1', { tabindex: '-1' }, icon(S.me && own ? own.icon : 'person'), h('span', {}, o.name ? dat(o.name) : t(o.title)));
  // figures from the last sync are labelled with its time; they are never presented as current (BR-PWA-3)
  main().replaceChildren(h('div', { id: 'band' }, h1, keys(o.keys || [])), o.year ? yearBand() : '', h('div', { class: 'view' }, syncNote(), S.me ? MENU.map((m) => (m.notice ? m.notice() : '')) : '', kids));
  S.title = t(o.title);                                                  // the name of the screen without any household text (aiSheet)
  document.title = `${S.title} · ${t('app.title')}`;                     // never a name of the household: a tab and the history show it
  // after a navigation the new screen starts at its top and its heading takes focus; the first load leaves the skip link first. After a
  // change of the period the page stays where it is and the button that was pressed keeps the focus
  if (S.keep) { if (S.focus) document.getElementById(S.focus)?.focus({ preventScroll: true }); } else if (S.navigated) { document.getElementById('page').scrollTop = 0; h1.focus({ preventScroll: true }); }
  S.keep = false;
  document.body.dataset.route = location.hash;
}
// a part of the screen that came from the device after the screen was drawn: the note is added then
export function lateNote() { if (S.cachedAt && !document.getElementById('sync-banner')) body().prepend(syncNote()); }
export const syncNote = () => (S.cachedAt ? h('p', { class: 'note sync', id: 'sync-banner', role: 'status' }, t('offline.cached', { when: i18n.fmtTime(S.cachedAt) })) : '');
