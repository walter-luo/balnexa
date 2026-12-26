// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// The reading screens of the main menu (layout approved 2026-12-25): Home, Accounts, one account, Transactions, Bills, Property and
// loans, Investments, Files, Reports by topic, Tax and Family. Each part of a screen asks for its own data and appears when its answer
// arrives (js/parts.js part); the figures are the server's. What changes the ledger stays in main.js.
import * as i18n from './i18n.js';
import * as offline from './offline.js';
import { h, codeNode, renderTable } from './render.js';
import { icon } from './icons.js';
import { RP } from './reports.js';
import { S, t, q, read, dat, tn, lng, today, entry, taskLinks, go, fail, screen, setKeys, period, yearFlow, mainCur, monthRange, nav, reminder,
  isQuiet, setQuiet, loanDues, countDues, daysTo, errText, again } from './shell.js';
import { numbers, numberLine } from './number.js';
import { ledger, addUp, minus, kindName, movesOf, balances, totals, totalsOf, rep, fig, figCur, each, link, sec, part, empty, facts, tag, row, table, bars, line, persons, holderText,
  accountTable, txTable, covers, coverOf, coverGrid, txOf } from './parts.js';

const accs = () => ledger().catch(() => ({ accounts: [], categories: [] }));   // a viewer has no list of accounts to post to
const rp = (code, extra) => `report/${code}?${new URLSearchParams(extra)}`;
const itemTasks = (id) => { const it = S.menu.items.find((x) => x.id === id); return it ? it.tasks.filter((fn) => entry(fn)) : []; };
// a figure per currency: the first one large, the others below it, never converted
const perCur = (list) => (list.length ? [...figCur(list[0][1], list[0][0]), ...list.slice(1).map(([c, v]) => h('small', { class: 'cur2' }, `${fig(v, c)} ${c}`))] : '—');
const two = (left, right) => h('div', { class: 'two' }, h('div', { class: 'stack' }, left), h('div', { class: 'stack' }, right));
const pct = (v, all) => (all > 0 ? `${((Number(v) / all) * 100).toFixed(0)} %` : '');
// income and spending of the chosen period out of the reading of its year (RP-05 by month): the server's own figures
async function flow() {
  const r = await yearFlow(), P = period(); if (!r) return null;
  if (!P.m) return r.totals;
  const m = P.from.slice(0, 7); return Object.fromEntries(r.rows.filter((x) => x.period === m).map((x) => [x.currency, x]));
}
const spendBars = (r, n, id) => {
  const cur = mainCur(r.totals), rows = (r.rows || []).filter((x) => x.row_kind === 'category' && !x.parent_id && x.currency === cur && Number(x.total) > 0).sort((x, y) => Number(y.total) - Number(x.total));
  const all = rows.reduce((s, x) => s + Number(x.total), 0);
  return rows.length ? bars(rows.slice(0, n).map((x) => [dat(x.category), x.total, cur, n > 8 ? pct(x.total, all) : undefined]), id) : empty(t('home.nothing'));
};

const valued = (x) => x.net_at_valuation !== null && x.net_at_valuation !== undefined && Number(x.market_adjustment) !== 0;

// ------------------------------------------------------------------------------------------------------------------- Home
export function home() {
  const P = period(), now = P.to === today();
  const todo = h('div', { id: 'home-todo' });
  // what waits, one line each, in a fixed order; a line that cannot be read says so and the others stay
  const slot = (ok, load, draw) => { const el = h('div'); todo.append(el); return ok ? load().then((v) => { const x = draw(v); if (x) { el.replaceWith(x); return 1; } el.remove(); return 0; },
    (e) => { if (e && e.code === 'UNAUTHENTICATED') fail(e); el.replaceWith(h('p', { class: 'empty failed' }, t('shell.part_failed'), ' ', errText(e))); return 1; }) : (el.remove(), 0); };
  const jobs = [
    slot(offline.active(), () => offline.unsent(), (n) => (n ? row('pending', 'pending', t('pending.home', { n }), '', '', { id: 'home-pending' }) : null)),
    slot(entry('bnx.q_review_queue'), () => q('review_queue'), (r) => { const n = r.plans.filter((p) => p.approvable_by_me).length; S.count.review = r.plans.length; nav();
      return n ? row('review', 'review', t('home.review', { n }), t('home.review.about'), String(n), { id: 'home-review' }) : null; }),
    slot(entry('bnx.q_account_proposals') && !S.offline, () => read('account_proposals', { state: 'PROPOSED' }), (r) => (r.proposals.length ? row('review', 'accounts', t('review.accounts'), '', String(r.proposals.length), { id: 'home-proposals' }) : null)),
    slot(entry('bnx.q_account_numbers') && !S.offline, () => numbers(), (l) => { const n = l.filter((x) => x.state === 'proposed').length; return n ? row('review', 'accounts', t('number.review'), '', String(n), { id: 'home-numbers' }) : null; }),
    slot(entry('bnx.q_report'), () => rep('RP-15', { as_of: today() }), (r) => { const n = (r.rows || []).length;
      return n ? row(entry('bnx.q_unresolved_notes') ? 'unresolved' : rp('RP-15', { as_of: today() }), 'unresolved', t('home.unresolved'), '', String(n), { id: 'tile-unresolved', bad: true }) : null; }),
    slot(entry('bnx.q_notifications'), () => q('notifications'), (r) => { const n = r.notifications.length; return n ? row('task/bnx.q_notifications', 'bell', t('home.notifications', { n }), '', '', { id: 'home-notes' }) : null; }),
  ];
  const partial = h('p', { class: 'hint', hidden: true });
  screen({ title: 'home.title', year: true }, partial, two([
    sec('review', t('home.todo'), todo),
    entry('bnx.q_f1_balances') ? part('accounts', t('home.balances'), () => Promise.all([balances(P.to), accs()]), ([b, L]) => (b.rows.length
      ? h('div', { id: 'home-balances' }, accountTable(b.rows, L))
      : entry('bnx.cmd_create_account') ? h('p', { class: 'empty', id: 'home-balances' }, link('setup', t('setup.start'))) : empty(t('accounts.none'))), { id: 'home-acc', more: link('accounts', t('home.all_accounts'), { id: 'home-accounts' }) }) : '',
    entry('bnx.q_f2_transactions') ? part('activity', t('home.latest'), () => Promise.all([txOf(monthOf(P)), accs()]), async ([r, L]) => {
      let rows = r.rows; if (!rows.length && !P.m) rows = (await txOf(P)).rows;                       // nothing this month: the latest of the year
      return rows.length ? txTable([...rows].reverse().slice(0, 8), L, { id: 'home-latest' }) : empty(t('activity.none'));
    }, { more: link('activity', t('home.all_activity')) }) : '',
  ], [
    entry('bnx.q_upcoming') ? part('bell', t('home.upcoming'), () => q('upcoming', { lang: lng() }), (r) => { countDues(r);
      const l = [...r.items.slice(0, 6), ...loanDues(r)].sort((x, y) => (x.due_date < y.due_date ? -1 : x.due_date > y.due_date ? 1 : 0));
      return [l.length ? h('ul', { id: 'home-upcoming' }, l.map((x) => (x.loan_id ? h('li', { 'data-loan': x.loan_id, 'data-kind': x.kind, 'data-due': x.due_date }, loanRow(x)) : h('li', { 'data-series': x.series_id, 'data-due': x.due_date }, billRow(x)))))
        : h('p', { class: 'empty', id: 'home-upcoming-none' }, t('home.upcoming.none')), h('p', { class: 'hint' }, t('home.upcoming.note'))]; }, { more: link('bills', t('shell.more')) }) : '',
    entry('bnx.q_report') ? part('expense', t('home.top_spend'), () => rep('RP-07', { date_from: P.from, date_to: P.to }), (r) => spendBars(r, 6, 'home-top'), { id: 'tile-spend', more: link(rp('RP-07', { date_from: P.from, date_to: P.to }), t('shell.more')) }) : '',
    entry('bnx.q_report') ? part('credit_card', t('home.cards'), () => rep('RP-09', { date_from: P.from, date_to: P.to, as_of: P.to }), (r) => (r.rows.length ? r.rows.map((x) => row(`account/${x.account_currency_id}`, 'credit_card', dat(x.account_label),
      x.statement && x.statement.period_end ? t('home.card.statement', { date: x.statement.period_end }) : t('acct.not_recorded'), figCur(x.owed, x.currency))) : null), { id: 'tile-cards', more: link(rp('RP-09', { as_of: P.to }), t('shell.more')) }) : '',
    entry('bnx.q_report') ? part('review', t('cover.title'), () => covers(P.to), (r) => (r.rows.length ? coverGrid(r.rows, P.y) : null), { id: 'home-cover', more: link('files', t('shell.more')) }) : '',
    entry('bnx.q_report') ? part('reports', t('home.trend'), () => rep('RP-02', { date_from: `${P.y}-01-01`, date_to: P.to, compare: 'month' }), (r) => { const c = mainCur(r.totals), l = r.rows.filter((x) => x.currency === c && x.closing_net !== null);
      return l.length > 1 ? line(l.map((x) => [x.period, x.closing_net]), c) : null; }, { id: 'home-trend', more: link(rp('RP-02', { date_from: `${P.y}-01-01`, date_to: P.to }), t('shell.more')) }) : '',
  ]), h('p', { class: 'hint first', id: 'home-hello' }, tn('home.hello', { name: dat(S.me.display_name), role: t(`role.${S.me.role}`) })), backupLine());
  Promise.all(jobs).then((n) => { if (!n.some(Boolean)) todo.append(empty(t('home.todo.none'))); });
  // the key figures: net worth on the last day of the period, income and spending in it; each currency for itself
  const got = {}, put = () => setKeys([
    got.nw && [t('home.networth', { date: P.to }), perCur(each(got.nw, 'known_net')), '', 'home-networth'],
    // investments and property at their latest confirmed value (RP-01): only where that changes the figure, never when a value is missing
    got.nw && Object.values(got.nw).some(valued) && [t('home.networth.valued'), perCur(each(got.nw, 'net_at_valuation').filter(([c]) => valued(got.nw[c]))), '', 'home-valued'],
    got.nw && [t('home.assets'), perCur(each(got.nw, 'assets'))], got.nw && [t('home.liabilities'), perCur(each(got.nw, 'liabilities')), 'neg'],
    got.fl && [t('add.income'), perCur(each(got.fl, 'income')), 'pos'], got.fl && [t('home.spending'), perCur(each(got.fl, 'expense'))]]);
  rep('RP-01', { as_of: P.to }).then((r) => {
    if (!r || !Object.keys(r.totals || {}).length) return;
    got.nw = r.totals; put();
    const say = [];
    if (Object.values(r.totals).some((x) => x.complete === false)) say.push(t('home.networth.partial'));
    // BR-MEM-1: a member sees the totals of the accounts shared with them only; the report says so and Home labels it
    if (((r.completeness && r.completeness.partial_view && r.completeness.partial_view.reasons) || []).includes('GRANTS')) { partial.id = 'home-scope'; say.push(t('home.networth.scope')); }
    partial.hidden = !say.length; partial.textContent = say.join(' ');
  }, (e) => { partial.hidden = false; partial.textContent = `${t('home.networth', { date: P.to })}: ${t('shell.part_failed')} ${errText(e)}`; });
  flow().then((x) => { if (x && Object.keys(x).length) { got.fl = x; put(); } }, () => { /* the band works without them */ });
  return now;
}
// the month a list of latest transactions starts with: the chosen month, or the last one of the period
const monthOf = (P) => (P.m ? P : { from: `${P.to.slice(0, 7)}-01`, to: P.to });
function backupLine() {
  if (!entry('bnx.q_backup_status') || S.tier < 3 || S.offline) return '';
  const el = h('p', { class: 'hint', id: 'home-backup', hidden: true });
  read('backup_status', { limit: 5 }).then((r) => { const v = (r.runs || []).find((x) => x.outcome === 'VERIFIED'); el.hidden = false;
    el.textContent = v ? t('home.backup', { when: i18n.fmtTime(v.started_at) }) : t('home.backup.none'); }, () => el.remove());
  return el;
}

// ------------------------------------------------------------------------------------------------------------- Accounts
export async function accounts() {
  const P = period();
  screen({ title: 'accounts.title', year: true }, h('p', { class: 'hint wait' }, t('app.loading')));
  let bal, L;
  try { [bal, L] = await Promise.all([balances(P.to).then((r) => r.rows), accs()]); } catch (e) { return fail(e); }
  const sum = (kinds) => { const m = {}; for (const r of bal) if (kinds.includes(r.account_kind) && r.balance !== null) (m[r.currency] = m[r.currency] || []).push(r.balance);
    return each(Object.fromEntries(Object.entries(m).map(([c, v]) => [c, { v: addUp(v, c) }])), 'v'); };
  const key = (k, kinds, cls) => { const l = sum(kinds); return l.length ? [t(k), perCur(l), cls] : null; };
  const box = h('div', { id: 'acc-list' }, bal.length ? accountTable(bal, L, { full: true, id: 'acc-rows' }) : empty(t('accounts.none')));
  const tasks = itemTasks('accounts');
  screen({ title: 'accounts.title', year: true, keys: [key('accounts.key.cash', ['bank_deposit', 'cash', 'e_wallet']), key('accounts.key.cards', ['credit_card']), key('accounts.key.invest', ['investment']),
    key('accounts.key.loans', ['loan_payable']), key('accounts.key.other', ['loan_receivable', 'other_asset'])] },
  h('div', { class: 'tools' }, entry('bnx.cmd_create_account') ? h('a', { class: 'btn primary', href: '#/setup', id: 'acc-setup' }, icon('add'), h('span', {}, t('setup.title'))) : '',
    entry('bnx.q_unresolved_notes') ? h('a', { class: 'btn', href: '#/unresolved' }, icon('unresolved'), h('span', {}, t('home.unresolved'))) : ''),
  box,
  bal.length ? h('details', { id: 'acc-table' }, h('summary', {}, t('acct.table')), renderTable(bal.map((r) => ({ account: r.account_label, institution: r.institution, currency: r.currency, balance: r.balance, status: r.status })),
    { caption: t('home.balances'), name: `balances-${P.to}` })) : '',
  tasks.length ? h('details', { id: 'acc-tasks' }, h('summary', {}, t('accounts.tasks')), h('ul', { class: 'links' }, taskLinks(tasks))) : '');
  if (!bal.length) return undefined;
  // holders, last transaction, number of transactions and the state of the statements come after the balances
  const [map, tx, cov] = await Promise.all([persons(), entry('bnx.q_f2_transactions') ? txOf(P).catch(() => null) : null, covers(P.to).catch(() => null)]);
  const last = tx && !tx.cut && new Map(bal.map((r) => { const all = movesOf(tx.rows, r.account_currency_id), m = all.filter(([y]) => !/opening/.test(y.economic_type)), x = m[0] || all[0];   // the opening balance is no transaction
    return [r.account_currency_id, x ? [x[0], x[1], m.length] : null]; }));
  const cover = cov && new Map(cov.rows.map((r) => { const c = coverOf(r, P.y), n = c.filter((x) => x === 'gone' || x === 'part').length;
    return [r.account_currency_id, n ? tag('bad', t('cover.missing', { n })) : c.includes('got') ? tag('ok', t('cover.complete')) : tag('off', t('cover.none'))]; }));
  if (box.isConnected) box.replaceChildren(accountTable(bal, L, { full: true, id: 'acc-rows', map, last, cover }));
  return undefined;
}

// one account with everything Balnexa keeps about it: identity, balance, statements and their checks, balances seen, transactions
export async function account(ac) {
  const P = period();
  let bal, L;
  try { [bal, L] = await Promise.all([balances(P.to).then((r) => r.rows), accs()]); } catch (e) { return fail(e); }
  const r = bal.find((x) => x.account_currency_id === ac), a = L.accounts.find((x) => x.account_currency_id === ac) || {};
  if (!r) return go('accounts');
  const cur = r.currency, on = entry('bnx.q_f2_transactions');
  const cov = entry('bnx.q_reconciliation_coverage') && !S.offline ? read('reconciliation_coverage', { account_currency_id: ac }).catch(() => null) : Promise.resolve(null);
  const obs = entry('bnx.q_balance_observations') && !S.offline ? read('balance_observations', { account_currency_id: ac }).catch(() => null) : Promise.resolve(null);
  const list = on ? txOf(P, { account_currency_id: ac }) : Promise.resolve(null);
  const before = new Date(Date.parse(P.from) - 864e5).toISOString().slice(0, 10);
  const start = on ? balances(before).then((x) => { const y = x.rows.find((z) => z.account_currency_id === ac); return y ? y.balance : null; }).catch(() => null) : Promise.resolve(null);
  let shown = 60;
  // the balance after each transaction is worked out from the last balance backwards and is shown only when it meets the ledger's own
  // balance before the first transaction: what does not add up is left out, not estimated
  const runs = (rows, first) => { const mv = movesOf(rows, ac); return r.balance !== null && first !== null && Number(addUp([r.balance, ...mv.map(([, l]) => minus(l.amount))], cur)) === Number(first) ? r.balance : null; };
  const big = (v) => [t('acct.balance_on', { date: P.to }), figCur(v, cur), String(v).startsWith('-') ? 'neg' : ''];
  screen({ title: 'acct.title', name: r.account_label, year: true, keys: [big(r.balance)] }, two([
    !on ? '' : part('activity', t('nav.activity'), () => Promise.all([list, start]), ([x, first]) => {
      const mv = movesOf(x.rows, ac), rows = mv.map(([y]) => y), vs = mv.filter(([y]) => !/opening/.test(y.economic_type)).map(([, l]) => String(l.amount));
      setKeys(x.cut ? [big(r.balance)] : [big(r.balance), [t('acct.in'), figCur(addUp(vs.filter((v) => !v.startsWith('-')), cur), cur), 'pos', 'acct-in'], [t('acct.out'), figCur(addUp(vs.filter((v) => v.startsWith('-')).map((v) => v.slice(1)), cur), cur), '', 'acct-out'], [t('acct.items'), String(vs.length), '', 'acct-n']]);
      if (!rows.length) return empty(t('activity.none'));
      const end = x.cut ? null : runs(x.rows, first), box = h('div'), draw = () => box.replaceChildren(txTable(rows.slice(0, shown), L, { ac, end, id: 'acct-rows' }),
        rows.length > shown ? h('button', { type: 'button', class: 'btn', onclick: () => { shown += 100; draw(); } }, t('activity.more', { n: rows.length - shown })) : '');
      draw(); return [x.cut ? h('p', { class: 'note' }, t('activity.cut')) : '', box];
    }, { id: 'acct-tx', more: link(`activity?ac=${ac}`, t('activity.find')) }),
  ], [
    part(r.account_kind, t('acct.about'), () => Promise.all([persons(), cov, obs, numbers()]), ([map, c, o, nos]) => {
      const sts = (c && c.statements) || [], st = sts[sts.length - 1], ob = ((o && o.observations) || []).slice(-1)[0], who = holderText(r, map);
      return facts([[t('acct.number'), numberLine(a, nos), 'no-line'], [t('acct.kind'), kindName(r.account_kind)], r.institution ? [t('acct.institution'), dat(r.institution)] : null,
        [t('add.currency'), cur], [t('acct.state'), codeNode(r.account_state || 'active', { words: true })], [t('acct.holders'), who ? dat(who) : t('acct.not_recorded')],
        [t('acct.opening'), c && c.anchor_date ? c.anchor_date : t('acct.not_recorded')], [t('acct.last_statement'), st ? `${st.period_start || '?'} – ${st.period_end || '?'}` : t('acct.not_recorded')], [t('acct.statements'), String(sts.length)],
        ob ? [t('acct.last_seen'), `${fig(ob.amount, ob.currency)} ${ob.currency} (${String(ob.observed_at).slice(0, 10)})`] : null,
        c && c.gaps.length ? [t('acct.gaps'), c.gaps.map((g) => `${g.from} – ${g.to}`).join(', '), 'wide'] : null]);
    }, { id: 'acct-facts' }),
    !on ? '' : part('reports', t('acct.trend'), () => Promise.all([list, start]), ([x, first]) => {
      if (x.cut || runs(x.rows, first) === null) return null;
      // the balance at the end of each month of the period, from the same transactions
      const by = new Map(); let v = first;
      for (const y of x.rows) { const l = (y.lines || []).filter((z) => z.account_currency_id === ac); if (!l.length) continue; v = addUp([v, ...l.map((z) => z.amount)], cur); by.set(P.m ? y.posting_date : y.posting_date.slice(0, 7), v); }
      const pts = [...by]; return pts.length > 1 ? line(pts, cur) : null;
    }, { id: 'acct-trend' }),
    entry('bnx.q_report') ? part('document', t('acct.statements'), () => covers(P.to), (x) => { const y = x.rows.filter((z) => z.account_currency_id === ac); return y.length ? coverGrid(y, P.y) : null; }, { id: 'acct-cover' }) : '',
  ]));
  return undefined;
}

// ----------------------------------------------------------------------------------------------------------- Transactions
// a day of the calendar: what its transactions come to, and with ⇄ what was only moved; the currency is written unless it is CAD
function dayFigures(rows) {
  const { net, moved } = totalsOf(rows), one = (c, v, move) => h('span', { 'data-currency': c }, `${move ? '⇄ ' : ''}${fig(v, c)}${c === 'CAD' ? '' : ` ${c}`}`);
  return [...net.map(([c, v]) => one(c, v)), ...moved.map(([c, v]) => one(c, v, true))];
}
// the list and the calendar of the chosen period (OR-U-03 / C-02): the day is the stored date, so it never shifts with the viewer's
// time zone; a day of the calendar leads to its transactions
const has = (r, k) => (r.lines || []).some((l) => l.ledger_kind === k);
const KIND = { all: () => true, expense: (r) => has(r, 'expense'), income: (r) => has(r, 'income'), transfer: (r) => /transfer|card_repay|conversion|clearing/.test(r.economic_type), loan: (r) => /loan/.test(r.economic_type) };
export async function activity(params) {
  const m = params.get('m');
  if (/^\d{4}-(0[1-9]|1[0-2])$/.test(m || '')) { S.year = Number(m.slice(0, 4)); S.mon = Number(m.slice(5)); }
  const mode = params.get('mode') === 'calendar' ? 'calendar' : 'list', day = params.get('day'), P = period();
  if (mode === 'calendar' && !P.m) { S.mon = Number(P.to.slice(5, 7)); return activity(params); }
  let rows, cut, L;
  try { [{ rows, cut }, L] = await Promise.all([txOf(P), accs()]); } catch (e) { screen({ title: 'activity.title', year: true }); return fail(e); }
  const all = [...rows].reverse(), F = { kind: params.get('kind') in KIND ? params.get('kind') : 'all', ac: params.get('ac') || '', text: '', n: 40 };
  const box = h('div', { id: 'act-list', 'aria-live': 'polite' }), tabs = h('div', { class: 'tabs', role: 'group', 'aria-label': t('add.type') });
  const text = (r) => [r.description, ...(r.lines || []).map((l) => l.ledger_account || (L.accounts.find((a) => a.account_currency_id === l.account_currency_id) || {}).label), ...(r.lines || []).map((l) => l.amount)].join(' ').toLowerCase();
  const hit = () => all.filter((r) => KIND[F.kind](r) && (!F.ac || (r.lines || []).some((l) => l.account_currency_id === F.ac)) && (!F.text || text(r).includes(F.text)));
  const draw = () => {
    const l = hit();
    tabs.replaceChildren(...Object.keys(KIND).map((k) => h('button', { type: 'button', 'data-kind': k, 'aria-pressed': F.kind === k ? 'true' : 'false', onclick: () => { F.kind = k; F.n = 40; draw(); tabs.querySelector(`[data-kind=${k}]`).focus(); } }, t(`activity.kind.${k}`))));
    box.replaceChildren(l.length ? txTable(l.slice(0, F.n), L, { id: 'act-rows', full: true }) : empty(t('activity.none')),
      l.length > F.n ? h('button', { type: 'button', class: 'btn', id: 'act-more', onclick: () => { F.n += 200; draw(); } }, t('activity.more', { n: l.length - F.n })) : '',
      l.length ? h('p', { class: 'hint', id: 'act-count' }, t('activity.count', { n: l.length })) : '');
  };
  const views = h('div', { class: 'tabs view-tabs', role: 'group', 'aria-label': t('activity.view') }, ['list', 'calendar'].map((k) => h('a', { class: 'tab', href: `#/activity?${new URLSearchParams({ ...(P.m || k === 'calendar' ? { m: `${P.y}-${String(P.m || Number(P.to.slice(5, 7))).padStart(2, '0')}` } : {}), mode: k })}`, 'aria-current': mode === k ? 'page' : null }, t(`activity.${k}`))));
  const keyList = (rs) => (cut ? [] : [[t('activity.items'), String(rs.length), '', 'act-n']]);
  const plain = (rs) => (rs.length ? h('details', { class: 'plain' }, h('summary', {}, t('acct.table')), renderTable(rs.map((r) => ({ date: r.transaction_date, description: r.description, type: r.economic_type,
    amount: totals([r]), corrected: r.corrected, journal_id: r.journal_id })), { caption: t('activity.title'), name: `activity-${P.from}-${P.to}`, onRow: (r) => go(`tx/${r.journal_id}?d=${(S.rows.get(r.journal_id) || {}).posting_date || r.date}`) })) : '');
  const head = { title: 'activity.title', year: true, keys: keyList(all) };
  const withFlow = () => flow().then((x) => { if (x && Object.keys(x).length) setKeys([[t('home.spending'), perCur(each(x, 'expense'))], [t('add.income'), perCur(each(x, 'income')), 'pos'], ...keyList(all)]); }, () => {});
  const note = cut ? h('p', { class: 'note' }, t('activity.cut')) : '';
  if (mode === 'list') {
    draw();
    screen(head, note, h('div', { class: 'tools' }, tabs, h('label', { class: 'sel' }, icon('accounts'), h('select', { id: 'act-account', 'aria-label': t('add.account'), 'data-field': 'ui.account', onchange: (e) => { F.ac = e.target.value; F.n = 40; draw(); } },
      h('option', { value: '' }, t('activity.all_accounts')), L.accounts.map((a) => h('option', { value: a.account_currency_id, class: 'data', selected: F.ac === a.account_currency_id }, `${a.label} ${a.currency}`)))),
    h('label', { class: 'find' }, icon('search'), h('input', { id: 'act-find', type: 'search', 'aria-label': t('activity.find'), placeholder: t('activity.find'), 'data-field': 'ui.filter', oninput: (e) => { F.text = e.target.value.trim().toLowerCase(); F.n = 40; draw(); } })), views), box, plain(all));
    return withFlow();
  }
  const R = monthRange(`${P.y}-${String(P.m).padStart(2, '0')}`), mm = R.from.slice(0, 7), byDay = new Map();
  for (const r of rows) { const k = r.transaction_date; byDay.set(k, [...(byDay.get(k) || []), r]); }
  const cells = Array.from({ length: new Date(Date.UTC(R.y, R.mo - 1, 1)).getUTCDay() }, () => h('li', { class: 'pad', 'aria-hidden': 'true' }));        // 0 = Sunday
  for (let dd = 1; dd <= R.last; dd++) {
    const date = `${mm}-${String(dd).padStart(2, '0')}`, rs = byDay.get(date) || [];
    cells.push(h('li', { class: rs.length ? 'has' : null, 'data-date': date }, rs.length ? h('a', { href: `#/activity?m=${mm}&mode=calendar&day=${date}`, 'aria-current': day === date ? 'date' : null, 'aria-label': t('activity.day', { date, n: rs.length }) },
      h('span', { class: 'd' }, dd), h('span', { class: 'c' }, `${rs.length}×${rs.length >= 500 ? '+' : ''}`), h('span', { class: 'tt' }, rs.length >= 500 ? '' : dayFigures(rs))) : h('span', { class: 'd' }, dd)));
  }
  const wd = new Intl.DateTimeFormat(i18n.current() === 'zh' ? 'zh-Hans' : 'en', { weekday: 'short', timeZone: 'UTC' });
  const dayRows = byDay.get(day) || [];
  screen(head, note, h('div', { class: 'tools' }, views), h('div', { class: 'calendar weekdays', 'aria-hidden': 'true' }, [0, 1, 2, 3, 4, 5, 6].map((i) => h('span', {}, wd.format(new Date(Date.UTC(2023, 0, 1 + i)))))),   // 2023-01-01 was a Sunday
    h('ol', { class: 'calendar', 'aria-label': mm }, cells), h('p', { class: 'hint' }, t('activity.calendar_currency')),
    day ? h('section', { 'aria-labelledby': 'dayh' }, h('h2', { id: 'dayh' }, t('activity.day', { date: day, n: dayRows.length })), dayRows.length ? [txTable(dayRows, L, { id: 'day-rows' }), plain(dayRows)] : empty(t('activity.none'))) : '');
  return withFlow();
}

// ------------------------------------------------------------------------------------------------------ Bills and due dates
const dueText = (x) => { const n = daysTo(x.due_date); return tag(n < 0 ? 'bad' : n <= 3 ? 'gold' : 'off', t(n < 0 ? 'bills.overdue' : n === 0 ? 'bills.today' : 'bills.in_days', { n: Math.abs(n) })); };
const billRow = (x) => row('bills', 'calendar', dat(x.payee), [`${x.due_date} `, dat(x.account_label), ' ', dueText(x)], figCur(x.expected_amount, x.currency));
// a loan in the list: what is due, the due dates nobody recorded (they may be paid, so never "overdue"), or the end of its term
const loanWhat = (x) => (x.kind === 'PAYMENT_NOT_RECORDED' ? tag('bad', t('property.missing', { n: x.n })) : x.kind === 'TERM_END' ? [t('home.loan.term_end'), ' ', dueText(x)] : [t('home.loan.payment'), ' ', dueText(x)]);
const loanHref = (x) => (entry('bnx.q_loans') ? `loan/${x.loan_id}` : null);
const loanSum = (x) => (x.expected_amount === null ? '' : figCur(x.expected_amount, x.currency));
const loanRow = (x) => row(loanHref(x), 'loan', dat(x.account_label), [`${x.due_date} `, loanWhat(x)], loanSum(x));
export async function bills(params) {
  let r;
  try { r = await q('upcoming', { lang: lng() }); } catch (e) { screen('bills.title'); return fail(e); }
  countDues(r);
  const tab = params.get('show') === 'quiet' ? 'quiet' : 'open', L = r.items.filter((x) => isQuiet(x) === (tab === 'quiet'));
  const loans = loanDues(r), miss = loans.filter((x) => x.kind === 'PAYMENT_NOT_RECORDED').reduce((s, x) => s + x.n, 0);
  const soon = r.items.filter((x) => daysTo(x.due_date) >= 0 && daysTo(x.due_date) <= 30), late = r.items.filter((x) => daysTo(x.due_date) < 0);
  const sums = [...new Set(soon.map((x) => x.currency))].map((c) => [c, addUp(soon.filter((x) => x.currency === c).map((x) => x.expected_amount), c)]);
  const quiet = (x) => { const on = !isQuiet(x); return h('button', { type: 'button', class: 'btn', onclick: () => { setQuiet(x, on); again('bills', bills, params); } }, t(on ? 'bills.quiet' : 'bills.again')); };
  screen({ title: 'bills.title', keys: [[t('bills.key.open'), String(r.items.length + loans.filter((x) => x.kind !== 'TERM_END').length), '', 'bills-count'], late.length ? [t('bills.key.late'), String(late.length), 'neg'] : null, miss ? [t('bills.key.missing'), String(miss), 'neg', 'bills-missing'] : null, sums.length ? [t('bills.key.sum'), perCur(sums)] : null] },
    h('p', { class: 'hint' }, t('home.upcoming.note')),
    h('div', { class: 'tools' }, h('div', { class: 'tabs', role: 'group', 'aria-label': t('bills.title') }, ['open', 'quiet'].map((k) => h('a', { class: 'tab', href: `#/bills?show=${k}`, 'aria-current': tab === k ? 'page' : null }, t(`bills.tab.${k}`))))),
    L.length ? table([
      { name: t('bills.due'), cls: 'day', cell: (x) => [h('b', {}, x.due_date), h('small', {}, dueText(x))] },
      { name: t('bills.payee'), cell: (x) => [dat(x.payee), h('small', { class: 'm1' }, dat(x.account_label)), h('span', { class: 'm1' }, quiet(x))] },
      { name: t('add.category'), cls: 'o2', cell: (x) => (x.category ? dat(x.category) : '') }, { name: t('add.account'), cls: 'o1', cell: (x) => dat(x.account_label) },
      { name: t('bills.amount'), cls: 'num', cell: (x) => figCur(x.expected_amount, x.currency) },
      { name: t('bills.reminder'), cls: 'num o1', cell: quiet },
    ], L, { id: 'bills-open', name: t('bills.title') }) : empty(t(tab === 'open' ? 'bills.none' : 'bills.quiet.none')),
    loans.length ? sec('loan', t('bills.loans'), [table([
      { name: t('bills.due'), cls: 'day', cell: (x) => h('b', {}, x.due_date) },
      { name: t('bills.loan'), cell: (x) => [loanHref(x) ? link(loanHref(x), dat(x.account_label)) : dat(x.account_label), h('small', {}, loanWhat(x)), x.kind === 'PAYMENT_DUE' ? h('span', { class: 'm1' }, quiet(x)) : ''] },
      { name: t('bills.amount'), cls: 'num', cell: loanSum }, { name: t('bills.reminder'), cls: 'num o1', cell: (x) => (x.kind === 'PAYMENT_DUE' ? quiet(x) : '') },
    ], loans, { id: 'bills-loans', name: t('bills.loans') }), h('p', { class: 'hint' }, t('bills.loans.about'))]) : '',
    h('p', { class: 'hint' }, t('bills.quiet.about')),
    entry('bnx.q_recurring_series') && !S.offline ? part('calendar', t('bills.series'), () => read('recurring_series', { status: 'active', lang: lng() }), (x) => (x.series.length ? table([
      { name: t('bills.payee'), cell: (y) => [dat(y.payee), h('small', { class: 'm1' }, dat(y.account_label))] }, { name: t('add.account'), cls: 'o1', cell: (y) => dat(y.account_label) },
      { name: t('add.category'), cls: 'o2', cell: (y) => (y.category ? dat(y.category) : '') }, { name: t('recurring.cadence'), cell: (y) => codeNode(y.cadence, { words: true }) },
      { name: t('bills.amount'), cls: 'num', cell: (y) => figCur(y.expected_amount, y.currency) }], x.series, { id: 'bills-series', name: t('bills.series') }) : empty(t('bills.series.none'))),
    { more: entry('bnx.cmd_set_recurring_series_status') ? link('task/bnx.cmd_set_recurring_series_status', t('bills.change')) : '' }) : '');
  return reminder();
}

// ------------------------------------------------------------------------------------- Property and loans, Investments, Files
// interest and charges of a loan come as a list by category
const charges = (x) => (Array.isArray(x.interest_and_charges) ? (x.interest_and_charges.length ? addUp(x.interest_and_charges.map((c) => c.amount), x.currency) : null) : x.interest_and_charges);
const kv = (r, ks) => facts(ks.filter((k) => r[k] !== null && r[k] !== undefined && r[k] !== '').map((k) => [t(`field.${k}`), /_status$/.test(k) ? codeNode(r[k], { words: true }) : /^\d/.test(String(r[k])) || /^-\d/.test(String(r[k])) ? fig(r[k], r.currency) : dat(String(r[k]))]));
const sumOf = (rows, k) => { const m = {}, val = typeof k === 'function' ? k : (r) => r[k]; for (const r of rows) { const v = val(r); if (v !== null && v !== undefined) (m[r.currency] = m[r.currency] || []).push(String(v)); } return each(Object.fromEntries(Object.entries(m).map(([c, v]) => [c, { v: addUp(v, c) }])), 'v'); };
const byKind = async (P, kinds) => { const [b, L] = await Promise.all([balances(P.to), accs()]); return [b.rows.filter((r) => kinds.includes(r.account_kind)), L]; };
export function property() {
  const P = period();
  screen({ title: 'property.title', year: true },
    part('loan_payable', t('property.loans'), () => rep('RP-12', { date_from: P.from, date_to: P.to }), (r) => {
      const s = sumOf(r.rows, 'balance'); if (s.length) setKeys([[t('property.key.loans'), perCur(s)], [t('property.key.repaid'), perCur(sumOf(r.rows, 'principal_repaid'))], [t('property.key.interest'), perCur(sumOf(r.rows, charges))]]);
      return r.rows.length ? table([{ name: t('add.account'), cell: (x) => h('a', { href: `#/account/${x.account_currency_id}`, class: 'who' }, dat(x.account_label), x.institution ? h('small', {}, dat(x.institution)) : '') },
        { name: t('property.repaid'), cls: 'num o1', cell: (x) => fig(x.principal_repaid, x.currency) }, { name: t('property.interest'), cls: 'num o1', cell: (x) => fig(charges(x), x.currency) },
        { name: t('property.terms'), cls: 'o2', cell: (x) => (x.terms_status ? codeNode(x.terms_status, { words: true }) : '') }, { name: t('acct.balance'), cls: 'num', cell: (x) => figCur(x.balance, x.currency) }], r.rows, { id: 'loan-rows', name: t('property.loans'), open: (x) => `account/${x.account_currency_id}` }) : empty(t('property.none'));
    }, { more: link(rp('RP-12', { date_from: P.from, date_to: P.to }), t('shell.more')) }),
    part('other_asset', t('property.assets'), () => byKind(P, ['other_asset', 'loan_receivable']), ([rows, L]) => (rows.length ? accountTable(rows, L) : null)));
}
export function invest() {
  const P = period();
  screen({ title: 'invest.title', year: true },
    part('investment', t('invest.holdings'), () => rep('RP-10', { as_of: P.to }), (r) => {
      const s = sumOf(r.rows, 'market_value'); if (s.length) setKeys([[t('invest.key.value', { date: P.to }), perCur(s)], [t('invest.key.cost'), perCur(sumOf(r.rows, 'cost'))], [t('invest.key.unrealized'), perCur(sumOf(r.rows, 'unrealized'))]]);
      return r.rows.length ? table([{ name: t('invest.security'), cell: (x) => h('span', { class: 'who' }, dat(x.account_label), h('small', {}, x.valuation_date ? t('invest.valued', { date: x.valuation_date }) : codeNode(x.valuation_status || '', { words: true }))) },
        { name: t('field.units'), cls: 'num o1', cell: (x) => dat(x.units ?? '') }, { name: t('field.price'), cls: 'num o2', cell: (x) => dat(x.price ?? '') }, { name: t('field.cost'), cls: 'num o1', cell: (x) => fig(x.cost, x.currency) },
        { name: t('field.unrealized'), cls: 'num o2', cell: (x) => fig(x.unrealized, x.currency) }, { name: t('field.market_value'), cls: 'num', cell: (x) => figCur(x.market_value, x.currency) }], r.rows, { id: 'hold-rows', name: t('invest.holdings') }) : empty(t('invest.none'));
    }, { more: link(rp('RP-10', { as_of: P.to }), t('shell.more')) }),
    part('accounts', t('invest.accounts'), () => rep('RP-11', { date_from: P.from, date_to: P.to }), (r) => (r.rows.length ? r.rows.map((x) => h('div', { class: 'sub' }, h('h3', {}, h('a', { href: `#/account/${x.account_currency_id}` }, dat(x.account_label))),
      kv(x, ['contributions', 'withdrawals', 'income', 'realized_confirmed', 'realized_estimated', 'unrealized_start', 'unrealized_end']),
      (x.maturities || []).length ? h('p', { class: 'hint' }, t('invest.maturity', { list: x.maturities.map((y) => y.maturity_date || y.date).filter(Boolean).join(', ') })) : '')) : null), { more: link(rp('RP-11', { date_from: P.from, date_to: P.to }), t('shell.more')) }),
    part('bank_deposit', t('home.balances'), () => byKind(P, ['investment']), ([rows, L]) => (rows.length ? accountTable(rows, L) : null)));
}
export function files() {
  const P = period(), off = S.offline;
  screen({ title: 'files.title', year: true },
    h('div', { class: 'tools' }, entry('bnx.cmd_register_evidence') ? h('a', { class: 'btn primary', href: '#/upload' }, icon('document'), h('span', {}, t('task.bnx.cmd_register_evidence'))) : '',
      entry('bnx.q_onboarding_jobs') ? h('a', { class: 'btn', href: '#/onboarding' }, icon('spark'), h('span', {}, t('onboarding.title'))) : '', entry('bnx.q_doc_redaction_queue') ? h('a', { class: 'btn', href: '#/documents' }, icon('shield'), h('span', {}, t('documents.title'))) : ''),
    part('document', t('files.statements', { y: P.y }), () => covers(P.to), (r) => {
      if (!r.rows.length) return empty(t('accounts.none'));
      const n = (c) => r.rows.reduce((s, x) => s + coverOf(x, P.y).filter((y) => c.includes(y)).length, 0), got = n(['got', 'part']), gone = n(['gone']);
      setKeys([[t('files.key.got'), String(got)], [t('files.key.gone'), String(gone), gone ? 'neg' : ''], [t('files.key.open'), String((r.totals || {}).open_exceptions ?? '—')]]);
      return coverGrid(r.rows, P.y, { big: true, id: 'files-cover' });
    }, { more: link(rp('RP-14', { as_of: P.to }), t('shell.more')) }),
    // one line for each statement the ledger holds, newest first: that is what is processed
    part('review', t('files.done'), () => covers(P.to), (r) => {
      const l = r.rows.flatMap((x) => (x.statements || []).filter((s) => (s.period_end || '').startsWith(String(P.y))).map((s) => [x, s])).sort((x, y) => y[1].period_end.localeCompare(x[1].period_end));
      return l.length ? table([{ name: t('files.period'), cls: 'day', cell: ([, s]) => `${s.period_start || '?'} – ${s.period_end}` }, { name: t('add.account'), cell: ([x]) => [dat(x.account_label), h('small', {}, x.institution ? dat(x.institution) : '')] },
        { name: t('files.state'), cls: 'o1', cell: ([x]) => (x.open_exceptions ? tag('gold', t('files.open', { n: x.open_exceptions })) : tag('ok', t('files.ok'))) }], l, { id: 'files-done', name: t('files.done'), open: ([x]) => `account/${x.account_currency_id}` }) : empty(t('files.none'));
    }),
    entry('bnx.q_receipts') && !off ? part('tag', t('task.bnx.q_receipts'), () => read('receipts', {}), (r) => { const l = (r.receipts || r.rows || []).slice(0, 50); return l.length ? renderTable(l, { caption: t('task.bnx.q_receipts'), name: 'receipts', lean: true }) : null; }) : '');
}

// -------------------------------------------------------------------------------------------------------------- Reports by topic
const TOPIC = { wealth: ['RP-01', 'RP-02', 'RP-03', 'RP-13'], flow: ['RP-04', 'RP-05', 'RP-06', 'RP-07', 'RP-08', 'RP-20'], holdings: ['RP-09', 'RP-10', 'RP-11', 'RP-12'], check: ['RP-14', 'RP-15', 'RP-16', 'RP-17', 'RP-18'] };
export function reportList(on) {
  const P = period(), range = (c) => (RP[c].kind === 'period' ? { date_from: P.from, date_to: P.to } : RP[c].kind === 'tax' ? { tax_year: P.y } : { as_of: P.to });
  return h('div', { class: 'topics', id: 'report-list' }, Object.entries(TOPIC).map(([k, l]) => { const cs = l.filter(on); return cs.length ? sec({ wealth: 'accounts', flow: 'activity', holdings: 'investment', check: 'shield' }[k], t(`reports.topic.${k}`),
    cs.map((c) => row(rp(c, range(c)), RP[c].icon, t(`report.${c}`), t(`report.${c}.about`), '', { data: { 'data-report': c } }))) : ''; }));
}

// ------------------------------------------------------------------------------------------------------------------------- Tax
export async function tax(on) {
  const P = period(), who = entry('bnx.q_consent_choices') && !S.offline ? await read('consent_choices').then((r) => r.taxpayers || [], () => []) : [];
  const sel = who.find((p) => p.party_id === S.taxWho) || who[0], arg = { tax_year: P.y, ...(sel ? { taxpayer_party_id: sel.party_id } : {}) };
  screen({ title: 'tax.title', year: true }, h('p', { class: 'hint' }, t('tax.about', { y: P.y })),
    who.length > 1 ? h('div', { class: 'tools' }, h('label', { class: 'sel' }, icon('person'), h('select', { id: 'tax-who', 'aria-label': t('tax.person'), 'data-field': 'ui.taxpayer', onchange: (e) => { S.taxWho = e.target.value; again('tax', tax, on); } },
      who.map((p) => h('option', { value: p.party_id, class: 'data', selected: p === sel }, p.display_name))))) : '',
    on('RP-16') ? part('income', t('tax.income'), () => rep('RP-16', arg), (r) => {
      const inc = r.rows.filter((x) => x.row_kind === 'income'), slips = r.rows.filter((x) => x.row_kind === 'slip'), s = sumOf(inc, 'amount');
      if (s.length) setKeys([[t('tax.key.income', { y: P.y }), perCur(s)], [t('tax.key.slips'), String(slips.length)]]);
      return [inc.length ? table([{ name: t('add.account'), cell: (x) => [dat(x.account_label || ''), h('small', {}, x.institution ? dat(x.institution) : '')] }, { name: t('field.tax_character'), cell: (x) => codeNode(x.tax_character || '', { words: true }) },
        { name: t('add.amount'), cls: 'num', cell: (x) => figCur(x.amount, x.currency) }], inc, { id: 'tax-income', name: t('tax.income') }) : empty(t('tax.income.none')),
      slips.length ? [h('h3', {}, t('tax.slips')), table([{ name: t('field.slip_type'), cell: (x) => dat(x.slip_type || '') }, { name: t('field.issuer'), cell: (x) => dat(x.issuer_name || x.issuer || x.institution || '') }, { name: t('field.status'), cell: (x) => codeNode(x.status || '', { words: true }) }], slips, { id: 'tax-slips', name: t('tax.slips') })] : ''];
    }, { more: link(rp('RP-16', arg), t('shell.more')) }) : '',
    on('RP-17') ? part('document', t('report.RP-17'), () => rep('RP-17', arg), (r) => { const miss = r.rows.filter((x) => x.row_kind === 'expected_missing'), docs = r.rows.filter((x) => x.row_kind === 'document');
      return [h('p', {}, t('tax.docs', { n: docs.length, m: miss.length })), ...miss.slice(0, 20).map((x) => row(null, 'document', dat(x.doc_class || ''), dat(x.issuer || x.account || ''), tag('bad', t('tax.missing'))))]; }, { more: link(rp('RP-17', arg), t('shell.more')) }) : '');
}

// ---------------------------------------------------------------------------------------------------------------------- Family
export function family() {
  screen('family.title', part('person', t('family.members'), () => Promise.all([persons(), balances(today())]), ([map, b]) => (map.size ? table([
    { name: t('family.name'), cell: ([, name]) => h('span', { class: 'nm' }, icon('person'), dat(name)) },
    { name: t('family.accounts'), cls: 'num', cell: ([id]) => String(b.rows.filter((r) => Array.isArray(r.holders) && r.holders.some((x) => x.party_id === id)).length) }], [...map], { id: 'family-rows', name: t('family.members') }) : empty(t('family.none')))),
  entry('bnx.q_ai_connections') || itemTasks('identity').length ? sec('link', t('family.access'), h('ul', { class: 'links' }, taskLinks([...(entry('bnx.q_ai_connections') ? ['bnx.q_ai_connections'] : []), ...itemTasks('identity')]))) : '');
}
