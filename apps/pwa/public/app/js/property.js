// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Property and loans (Owner 2026-12-25, item 5; BR-AST-1..3, BR-INV-4): what the household owns and owes on it, each loan with its
// contract, its payments and the lender's statement, and a calculator. Every figure is the server's; a percent is the server's
// fraction with its decimal point moved, never a rounded number. A payment becomes a proposal that is approved on Review: nothing
// here pays or posts. Terms that are not recorded are said to be unverified, never shown as free of interest.
import * as api from './api.js';
import { h, codeNode } from './render.js';
import { S, t, q, read, dat, entry, screen, setKeys, register, period, status, fail, again, goFrom, ask, today } from './shell.js';
import { part, sec, table as plain, facts, tag, bars, line, fig, figCur, amountText, each, group, link, empty, row, ledger, catOptions, catName, persons, txOf, moves, minus } from './parts.js';

// ------------------------------------------------------------------------------------------------------------- small helpers
// moves the decimal point of an exact decimal text by n places (0.0479 -> 4.79), no floating point
export function shift(v, n) {
  let [i, f = ''] = String(v).split('.');
  if (n > 0) { f = f.padEnd(n, '0'); i += f.slice(0, n); f = f.slice(n); } else { i = i.padStart(1 - n, '0'); f = i.slice(n) + f; i = i.slice(0, n); }
  i = i.replace(/^0+(?=\d)/, ''); f = f.replace(/0+$/, '');
  return f ? `${i}.${f}` : i;
}
const pct = (v) => { if (v === null || v === undefined) return '—'; const [i, f = ''] = shift(v, 2).split('.'); return `${i}.${f.padEnd(2, '0')} %`; };
const word = (c) => t(`property.code.${c}`);
const about = (list) => list.filter(Boolean).join(' · ');
const perCur = (pairs) => pairs.map(([c, v]) => h('span', {}, figCur(v, c)));
const minusFig = (v, cur) => fig(minus(String(v)), cur);
const can = (fn) => !S.offline && !!entry(`bnx.${fn}`);
const partial = (marks) => ((marks || []).includes('PARTIAL_SCOPE') ? h('p', { class: 'note' }, t('property.partial')) : '');
const btn = (text, onclick, attrs = {}) => h('button', { type: 'button', onclick, ...attrs }, text);

// the views of the module, one level below the main menu
const tabs = (cur) => h('div', { class: 'tools' }, h('nav', { class: 'tabs', 'aria-label': t('property.title') }, [['property', 'property.tab.overview'], ['calculator', 'property.tab.calculator']]
  .map(([r, k]) => h('a', { class: 'tab', href: `#/${r}`, 'aria-current': cur === r ? 'page' : null }, t(k)))));

// ------------------------------------------------------------------------------------------------------------------- forms
let seq = 0;
const field = (label, el, hint) => h('div', { class: 'field' }, h('label', { for: el.id }, label), el, hint ? h('p', { class: 'hint', id: `${el.id}-help` }, hint) : '');
const input = (name, df, value, attrs = {}) => { const el = h('input', { id: `pl-${seq += 1}`, name, type: 'text', autocomplete: 'off', 'data-field': df, ...attrs }); el.value = value ?? ''; return el; };
const money = (name, df, value, cur, attrs = {}) => input(name, df, value, { 'data-scale': String(scale(cur)), 'data-unsigned': '1', ...attrs });
const select = (name, df, options, value, attrs = {}) => h('select', { id: `pl-${seq += 1}`, name, 'data-field': df, ...attrs },
  options.map(([v, text, own]) => h('option', { value: v, class: own ? 'data' : null, selected: String(v) === String(value ?? '') }, text)));
const scale = (cur) => { const f = fig('1', cur).split('.')[1]; return f ? f.length : 0; };
const codes = (list) => list.map((c) => [c, word(c)]);
const val = (f, name) => { const el = f.elements[name]; const v = el && !el.disabled ? el.value.trim() : ''; return v === '' ? undefined : v; };
const form = (id, kids, submit) => h('form', { class: 'task-form', id, novalidate: true }, kids, h('button', { type: 'submit', class: 'primary' }, submit));
const fold = (id, title, kids, open = false) => h('details', { id, open }, h('summary', {}, title), kids);
// a form that sends one command: the same entry sent again keeps its key, so a repeated click changes nothing twice
function sends(f, make, done) {
  let key = api.newKey(), last = null;
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const [name, body] = make(), now = JSON.stringify([name, body]), b = f.querySelector('button[type=submit]');
    if (last !== null && now !== last) key = api.newKey();
    last = now; b.disabled = true;
    try { const r = await api.command(name, body, key); key = api.newKey(); last = null; await done(r, body); } catch (e) { fail(e); } finally { b.disabled = false; }
  });
  return f;
}
const saved = (route, draw, ...args) => () => { S.keep = true; status(t('property.saved'), 'ok'); return again(route, draw, ...args); };
async function run(what, name, body, done) { if (await ask(what)) try { await api.command(name, body); await done(); } catch (e) { fail(e); } }

// a list of rows with a date and one more field: rates of a loan, uses of a property
function dated(id, title, rows, make, { first, hint } = {}) {
  const box = h('div', { class: 'stack', id: `${id}-rows` });
  const add = (r) => { const el = h('div', { class: 'tools' }, make(r)); el.append(btn('×', () => { if (box.children.length > 1) el.remove(); }, { class: 'x', 'aria-label': t('property.remove') })); box.append(el); };
  (rows && rows.length ? rows : [first || {}]).forEach(add);
  return h('fieldset', { id }, h('legend', {}, title), hint ? h('p', { class: 'hint' }, hint) : '', box, btn(t('property.add_row'), () => add({}), { id: `${id}-add` }));
}
const rowsOf = (f, id, a, b) => [...f.querySelectorAll(`#${id}-rows > div`)].map((el) => [el.querySelector(`[name=${a}]`).value, el.querySelector(`[name=${b}]`).value.trim()]);

// ---------------------------------------------------------------------------------------------------------------- overview
const placeOf = (x) => [x.city, x.region].filter(Boolean).join(', ');
const loanId = (x) => x.loan_id || x.account_currency_id;
const nextOf = (x) => (x.loan ? x.loan.next_payment : null);
function overview() {
  const P = period(), homes = q('properties', { as_of: P.to }), loans = q('loans', { as_of: P.to });
  screen({ title: 'property.title', year: true }, tabs('property'),
    h('div', { class: 'two' },
      h('div', { class: 'stack' },
        part('home', t('property.homes'), () => homes, (r) => {
          setKeys([[t('property.key.value'), perCur(each(r.totals, 'counted')), '', 'k-value'], [t('property.key.owed'), perCur(each(r.totals, 'owed'))], [t('property.key.owned'), perCur(each(r.totals, 'owned'))]].filter(([, v]) => v.length));
          return [r.items.length ? homeTable(r.items) : empty(t('property.no_home')), partial(r.items.flatMap((x) => x.markers)),
            r.accounts_without_record.length ? h('div', { id: 'no-record' }, h('p', { class: 'hint' }, t('property.without')), r.accounts_without_record.map((a) => { const may = a.can_change && can('cmd_record_property');
              return row(may ? `property/new?ac=${a.account_currency_id}` : null, 'other_asset', dat(a.account_label), a.currency, may ? h('span', { class: 'lk' }, t('property.describe')) : ''); })) : ''];
        }, { id: 'homes' }),
        part('loan', t('property.loans'), () => loans, (r) => (r.items.length ? loanTable(r.items) : empty(t('property.none'))), { id: 'loans', more: link(`report/RP-12?date_from=${P.from}&date_to=${P.to}`, t('shell.more')) })),
      h('div', { class: 'stack' },
        part('calendar', t('property.coming'), () => loans, (r) => comingUp(r.items), { id: 'coming' }),
        part('accounts', t('property.owned_share'), () => homes, (r) => { const l = r.items.filter((x) => x.owned_percent !== null && x.owned !== null);
          return l.length ? [h('ul', { class: 'bars', id: 'owned-bars' }, l.map((x) => h('li', {}, h('span', { class: 'k' }, dat(x.name)),
            h('meter', { min: 0, max: 100, value: Math.max(0, Number(x.owned_percent)), 'aria-hidden': 'true' }), h('span', { class: 'num' }, `${x.owned_percent} %`)))), h('p', { class: 'hint' }, t('property.owned_hint'))] : null; }))));
}
// with large text on a narrow screen a table of figures does not fit: every row becomes a card with the names of its columns
function table(cols, rows, o) {
  const el = plain(cols, rows, o);
  for (const tr of el.tBodies[0].rows) [...tr.cells].forEach((td, i) => { if (typeof cols[i].name === 'string') td.dataset.label = cols[i].name; });
  return h('div', { class: big() ? 'scroll' : '', 'data-cards': '' }, el);
}
const big = () => document.documentElement.classList.contains('big');
// the text size can change while the screen is shown
new MutationObserver(() => { for (const e of document.querySelectorAll('[data-cards]')) e.classList.toggle('scroll', big()); }).observe(document.documentElement, { attributeFilter: ['class'] });
const homeTable = (items) => table([
  { name: t('property.name'), cell: (x) => h('span', { class: 'nm' }, h('a', { class: 'who', href: `#/property/${x.property_id}` }, dat(x.name), h('small', {}, dat(placeOf(x)), x.use ? ` · ${word(x.use)}` : ''))) },
  { name: t('property.counted'), cls: 'num', cell: (x) => [x.sale ? tag('off', t('property.sold')) : figCur(x.counted, x.currency), h('small', {}, x.sale ? x.sale.date : countedAt(x))] },
  { name: t('property.owed'), cls: 'num o1', cell: (x) => fig(x.owed, x.currency) },
  { name: t('property.owned'), cls: 'num', cell: (x) => [fig(x.owned, x.currency), x.owned_percent === null ? '' : h('small', {}, `${x.owned_percent} %`)] },
], items, { id: 'home-rows', name: t('property.homes'), open: (x) => `property/${x.property_id}` });
const countedAt = (x) => (x.counts_at === 'VALUE' ? `${word(x.value.source)} ${x.value.valued_on}` : x.counts_at === 'COST' ? t('property.at_cost') : t('property.unknown'));
const stateTag = (x) => (x.status === 'TERMS_UNVERIFIED' ? tag('gold', t('property.unverified')) : x.loan && x.loan.projection === 'PAID_OFF' ? tag('ok', word('PAID_OFF')) : '');
const loanTable = (items) => table([
  { name: t('property.loan'), cell: (x) => h('span', { class: 'nm' }, h('a', { class: 'who', href: `#/loan/${loanId(x)}` }, dat(x.account_label), h('small', {}, x.loan ? about([word(x.loan.contract.method), word(x.loan.contract.frequency)]) : t(x.side === 'lent' ? 'property.lent' : 'property.owed_loan')))) },
  { name: t('property.balance'), cls: 'num', cell: (x) => [figCur(x.balance, x.currency), h('small', {}, stateTag(x))] },
  { name: t('property.rate'), cls: 'num o1', cell: (x) => (x.loan ? pct(x.loan.annual_rate) : '') },
  { name: t('property.next'), cls: 'num o1', cell: (x) => { const n = nextOf(x); return n ? [fig(n.total, x.currency), h('small', {}, n.due_date)] : ''; } },
  { name: t('property.of_interest'), cls: 'num o2', cell: (x) => { const n = nextOf(x); return n ? fig(n.interest, x.currency) : ''; } },
  { name: t('property.payoff'), cls: 'num o2', cell: (x) => (x.loan ? x.loan.payoff_date || '—' : '') },
], items, { id: 'loan-rows', name: t('property.loans'), open: (x) => `loan/${loanId(x)}` });
// what is due next and the end of a term within a year; a due date without a recorded payment comes first
function comingUp(items) {
  const l = [];
  for (const x of items) if (x.loan) {
    const n = x.loan.next_payment, miss = x.loan.not_recorded;
    if (miss.length) l.push([miss[0], x, t('property.missing', { n: miss.length }), null, true]);
    if (n) l.push([n.due_date, x, t('property.next'), n.total]);
    if (x.loan.term_end && x.loan.days_to_term_end >= 0 && x.loan.days_to_term_end <= 365) l.push([x.loan.term_end, x, t('property.term_ends'), x.loan.balance_at_term_end]);
  }
  l.sort((a, b) => (a[0] < b[0] ? -1 : 1));
  return l.length ? h('div', { id: 'coming-rows' }, l.map(([d, x, what, v, bad]) => row(`loan/${loanId(x)}`, bad ? 'bell' : 'calendar', dat(x.account_label), `${d} · ${what}`, v === null || v === undefined ? '' : fig(v, x.currency), { bad }))) : null;
}

// ------------------------------------------------------------------------------------------------------------ one property
const BUILDINGS = ['detached', 'semi_detached', 'townhouse', 'condominium', 'multi_unit', 'land', 'other'], USES = ['home', 'rental', 'second_home', 'land'];
const SOURCES = ['appraisal', 'municipal_assessment', 'own_estimate'], COSTS = ['purchase_price', 'closing_cost', 'improvement'];
function propertyForm(x, cur, base, done) {
  const df = (k) => `cmd_record_property.${k}`, v = x || {};
  const f = form('home-form', [
    field(t('property.name'), input('name', df('name'), v.name, { required: true }), t('property.name_hint')),
    field(t('property.city'), input('city', df('city'), v.city, { required: true }), t('property.city_hint')),
    field(t('property.region'), input('region', df('region'), v.region)),
    field(t('property.country'), input('country', df('country'), v.country || 'CA', { required: true, maxlength: '2' })),
    field(t('property.building'), select('building', df('building'), codes(BUILDINGS), v.building || 'detached')),
    dated('home-uses', t('property.uses'), v.uses, (r) => [field(t('property.from'), input('use_from', 'ui.use_from', r.from, { type: 'date', required: true })),
      field(t('property.use'), select('use', 'ui.use', codes(USES), r.use || 'home'))], { hint: t('property.uses_hint') }),
    field(t('property.land_cost'), money('land_cost', df('land_cost'), v.land_cost, cur), t('property.land_hint')),
    field(t('property.sale_date'), input('sale_date', df('sale_date'), v.sale && v.sale.date, { type: 'date' })),
    field(t('property.sale_price'), money('sale_price', df('sale_price'), v.sale && v.sale.price, cur), t('property.sale_hint')),
  ], t('property.save'));
  return sends(f, () => ['record_property', { ...base, name: val(f, 'name'), city: val(f, 'city'), region: val(f, 'region'), country: val(f, 'country'), building: val(f, 'building'),
    uses: rowsOf(f, 'home-uses', 'use_from', 'use').map(([from, use]) => ({ from, use })), land_cost: val(f, 'land_cost'), sale_date: val(f, 'sale_date'), sale_price: val(f, 'sale_price') }], done);
}
async function newProperty(params) {
  const ac = params.get('ac');
  const r = await q('properties', {}), a = r.accounts_without_record.find((x) => x.account_currency_id === ac);
  if (!a) return goFrom('property', 'property');
  return screen({ title: 'property.describe' }, tabs('property'), h('p', {}, t('add.account'), ': ', dat(a.account_label), ' ', a.currency),
    propertyForm(null, a.currency, { account_currency_id: ac }, (x) => { S.flash = [t('property.saved'), 'ok']; goFrom('property', `property/${x.property_id}`); }));
}
// a record that is missing or belongs to somebody else: back to the overview, with the same words for both
const gone = (route) => { S.flash = [t('error.NOT_AVAILABLE'), 'error']; return goFrom(route, 'property'); };
async function home(id, params) {
  if (!id) return overview();
  if (id === 'new') return newProperty(params);
  const P = period();
  let r; try { r = await q('property', { property_id: id, as_of: P.to, detail_year: P.y }); } catch (e) { if (e.code === 'NOT_AVAILABLE') return gone('property'); throw e; }
  const x = r.property, cur = x.currency, edit = x.can_change, redo = saved('property', home, id, params), sold = !!x.sale;
  const change = x.change === null ? null : String(x.change).startsWith('-');
  return screen({ title: 'property.title', name: x.name, year: true, keys: [
    [t('property.counted'), sold ? t('property.sold') : figCur(x.counted, cur), '', 'k-value'], [t('property.owed'), figCur(x.owed, cur)],
    sold ? null : [t('property.owned'), [figCur(x.owned, cur), x.owned_percent === null ? '' : ` (${x.owned_percent} %)`], '', 'k-owned'],
    change === null ? null : [t(change ? 'property.below' : 'property.above'), figCur(String(x.change).replace('-', ''), cur)]] },
  h('p', {}, link('property', t('property.back'))), partial(x.markers), x.markers.filter((m) => m !== 'PARTIAL_SCOPE').map((m) => h('p', { class: 'note' }, word(m))),
  h('div', { class: 'two' },
    h('div', { class: 'stack' },
      sec('investment', t('property.values'), valuesPart(r, id, cur, edit && !sold, redo), { id: 'values' }),
      sec('income', t(rented(r) ? 'property.rental_title' : 'property.flow_title', { y: r.detail_year }), rentalPart(r, cur), { id: 'rental' }),
      sec('activity', t('property.transactions', { y: r.detail_year }), txPart(r, id, cur, edit, redo, P), { id: 'home-tx' })),
    h('div', { class: 'stack' },
      sec('home', t('property.about'), [facts([[t('property.place'), dat([placeOf(x), x.country].filter(Boolean).join(', '))], [t('property.building'), word(x.building)], [t('property.use'), x.use ? word(x.use) : '—'],
        x.sale ? [t('property.sale_date'), x.sale.date] : null, x.sale && x.sale.price ? [t('property.sale_price'), amountText(cur, x.sale.price)] : null,
        [t('add.account'), link(`account/${x.account_currency_id}`, dat(x.account_label))]]),
      edit && can('cmd_record_property') ? fold('home-edit', t('property.edit'), propertyForm(x, cur, { property_id: id }, redo)) : ''], { id: 'about' }),
      sec('loan', t('property.its_loans'), loansPart(x, id, edit, redo), { id: 'home-loans' }),
      sec('document', t('property.cost'), costPart(r, id, cur, edit, redo), { id: 'costs' }),
      r.owners.length ? sec('person', t('property.owners'), r.owners.map((o) => row(null, 'person', dat(o.name), `${o.share} %`, o.owned === null ? '' : fig(o.owned, cur))), { id: 'owners' }) : '')));
}
function valuesPart(r, id, cur, edit, redo) {
  const l = r.values, df = (k) => `cmd_record_property_value.${k}`, send = { property_id: id };
  const out = [l.length ? table([{ name: t('add.date'), cls: 'day', cell: (x) => x.valued_on }, { name: t('property.source'), cell: (x) => [word(x.source), x.note ? h('small', {}, dat(x.note)) : ''] },
    { name: t('add.amount'), cls: 'num', cell: (x) => fig(x.amount, cur) },
    ...(edit ? [{ name: h('span', { class: 'sr' }, t('property.action')), cls: 'num', cell: (x) => btn(t('property.withdraw'), () => run('property_withdraw', 'record_property_value', { ...send, valued_on: x.valued_on, source: x.source, event: 'withdrawn' }, redo), { class: 'link' }) }] : [])],
  l, { id: 'value-rows', name: t('property.values') }) : empty(t('property.no_value'))];
  const p = l.slice().sort((a, b) => (a.valued_on < b.valued_on ? -1 : 1)).map((x) => [x.valued_on, x.amount]);
  if (p.length > 1) out.unshift(line(p, cur));
  if (edit && can('cmd_record_property_value')) {
    const f = form('value-form', [field(t('property.valued_on'), input('valued_on', df('valued_on'), today(), { type: 'date', required: true, max: today() })), field(t('property.source'), select('source', df('source'), codes(SOURCES), 'own_estimate')),
      field(t('add.amount'), money('amount', df('amount'), '', cur, { required: true })), field(t('property.note'), input('note', df('note')))], t('property.save'));
    out.push(fold('value-new', t('property.add_value'), [h('p', { class: 'hint' }, t('property.value_hint')), sends(f, () => ['record_property_value', { ...send, valued_on: val(f, 'valued_on'), source: val(f, 'source'), amount: val(f, 'amount'), note: val(f, 'note') }], redo)]));
  }
  return out;
}
function costPart(r, id, cur, edit, redo) {
  const x = r.property, df = (k) => `cmd_record_property_cost.${k}`;
  const out = [r.costs.length ? table([{ name: t('property.cost_kind'), cell: (c) => [word(c.kind), h('small', {}, c.spent_on, c.description ? [' ', dat(c.description)] : '')] }, { name: t('add.amount'), cls: 'num', cell: (c) => fig(c.amount, cur) },
    ...(edit ? [{ name: h('span', { class: 'sr' }, t('property.action')), cls: 'num', cell: (c) => btn('×', () => run('property_withdraw', 'record_property_cost', { property_id: id, cost_id: c.cost_id, event: 'withdrawn' }, redo), { class: 'x', 'aria-label': t('property.withdraw') }) }] : [])],
  r.costs, { id: 'cost-rows', name: t('property.cost') }) : empty(t('property.no_cost')),
  facts([[t('property.recorded_cost'), amountText(cur, x.recorded_cost)], [t('property.book'), amountText(cur, x.book)], x.cost_difference !== null && Number(x.cost_difference) !== 0 ? [t('property.cost_difference'), amountText(cur, x.cost_difference)] : null])];
  if (edit && can('cmd_record_property_cost')) {
    const f = form('cost-form', [field(t('property.cost_kind'), select('kind', df('kind'), codes(COSTS), 'purchase_price')), field(t('property.spent_on'), input('spent_on', df('spent_on'), '', { type: 'date', required: true, max: today() })),
      field(t('add.amount'), money('amount', df('amount'), '', cur, { required: true })), field(t('property.note'), input('description', df('description')))], t('property.save'));
    out.push(fold('cost-new', t('property.add_cost'), [h('p', { class: 'hint' }, t('property.cost_hint')), sends(f, () => ['record_property_cost', { property_id: id, kind: val(f, 'kind'), spent_on: val(f, 'spent_on'), amount: val(f, 'amount'), description: val(f, 'description') }], redo)]));
  }
  return out;
}
function loansPart(x, id, edit, redo) {
  const out = [x.loans.length ? table([{ name: t('property.loan'), cell: (l) => h('a', { class: 'who', href: `#/loan/${l.loan_id}` }, dat(l.account_label)) }, { name: t('property.balance'), cls: 'num', cell: (l) => fig(l.balance, x.currency) },
    ...(edit && can('cmd_link_property_loan') ? [{ name: h('span', { class: 'sr' }, t('property.action')), cls: 'num', cell: (l) => btn('×', () => run('property_unlink', 'link_property_loan', { property_id: id, loan_id: l.loan_id, event: 'unlinked' }, redo), { class: 'x', 'aria-label': t('property.unlink') }) }] : [])],
  x.loans, { id: 'home-loan-rows', name: t('property.its_loans') }) : empty(t('property.no_loan'))];
  if (edit && can('cmd_link_property_loan')) {
    const box = h('div', {});
    out.push(h('details', { id: 'loan-link', ontoggle: async (e) => {
      if (!e.target.open || box.children.length) return;
      try {
        const r = await q('loans', {}), have = new Set(x.loans.map((l) => l.loan_id)), l = r.items.filter((y) => y.loan_id && y.side === 'owed' && y.currency === x.currency && !have.has(y.loan_id));
        if (!l.length) return box.replaceChildren(empty(t('property.no_loan_to_link')));
        const f = form('link-form', [field(t('property.loan'), select('loan_id', 'cmd_link_property_loan.loan_id', l.map((y) => [y.loan_id, y.account_label, true])))], t('property.link'));
        box.replaceChildren(sends(f, () => ['link_property_loan', { property_id: id, loan_id: val(f, 'loan_id') }], redo));
      } catch (err) { fail(err); }
      return undefined;
    } }, h('summary', {}, t('property.link_loan')), box));
  }
  return out;
}
// a property that was never rented in the year has income and costs, but no rental result
const rented = (r) => r.rental.years.some((y) => y.year === r.detail_year && y.days.rental);
function rentalPart(r, cur) {
  const l = r.rental.years.filter((y) => y.year === r.detail_year), nm = (c) => catName(c, []);
  const out = l.map((y) => [y.categories.length ? h('table', { class: 'led', id: 'rental-rows' }, h('caption', { class: 'sr' }, t(rented(r) ? 'property.rental_title' : 'property.flow_title', { y: y.year })), h('tbody', {},
    ['income', 'costs', 'loan_interest'].flatMap((p) => y.categories.filter((c) => c.part === p).map((c) => h('tr', {}, h('td', {}, dat(nm(c)), h('small', {}, word(p))), h('td', { class: 'num' }, p === 'income' ? fig(c.amount, y.currency) : minusFig(c.amount, y.currency))))),
    h('tr', { class: 'grp' }, h('td', {}, t(rented(r) ? 'property.result' : 'property.flow_total')), h('td', { class: 'num', id: 'rental-result' }, figCur(y.result, y.currency))))) : empty(t('property.no_rental')),
  Object.keys(y.days).length ? h('p', { class: 'hint' }, Object.entries(y.days).map(([u, n]) => t('property.days', { use: word(u), n })).join(' · ')) : '']);
  void cur;
  return [out.length ? out : empty(t('property.no_rental')), h('p', { class: 'hint' }, t('property.rental_basis')), r.rental.partial ? h('p', { class: 'note' }, t('property.partial')) : ''];
}
function txPart(r, id, cur, edit, redo, P) {
  const l = r.transactions, act = edit && can('cmd_set_transaction_property');
  const out = [l.length ? table([{ name: t('add.date'), cls: 'day', cell: (x) => x.date }, { name: t('activity.what'), cell: (x) => [h('a', { class: 'who', href: `#/tx/${x.journal_id}?d=${x.date}` }, dat(x.description)), h('small', {}, word(x.basis))] },
    { name: t('add.amount'), cls: 'num', cell: (x) => Object.entries(x.amounts).map(([c, v]) => figCur(v, c)) },
    ...(act ? [{ name: h('span', { class: 'sr' }, t('property.action')), cls: 'num', cell: (x) => (x.basis === 'ASSIGNED' ? btn('×', () => run('property_unassign', 'set_transaction_property', { journal_id: x.journal_id, property_id: null }, redo), { class: 'x', 'aria-label': t('property.unassign') }) : '') }] : [])],
  l, { id: 'home-tx-rows', name: t('property.transactions', { y: r.detail_year }) }) : empty(t('property.no_tx'))];
  if (act) {
    const box = h('div', {}), have = new Set(l.map((x) => x.journal_id));
    out.push(h('details', { id: 'tx-assign', ontoggle: async (e) => {
      if (!e.target.open || box.children.length) return;
      try {
        const { rows, cut } = await txOf(P), list = rows.filter((x) => !have.has(x.journal_id) && (x.lines || []).some((y) => y.ledger_account)).reverse();
        if (!list.length) return box.replaceChildren(empty(t('property.no_tx_to_assign')));
        const f = form('assign-form', [cut ? h('p', { class: 'note' }, t('property.cut')) : '', field(t('activity.what'), select('journal_id', 'cmd_set_transaction_property.journal_id',
          list.map((x) => [x.journal_id, `${x.transaction_date} · ${x.description} · ${moves(x).map((m) => amountText(m.currency, m.amount)).join(' ')}`, true])), t('property.assign_hint', { period: P.name }))], t('property.assign'));
        box.replaceChildren(sends(f, () => ['set_transaction_property', { journal_id: val(f, 'journal_id'), property_id: id }], redo));
      } catch (err) { fail(err); }
      return undefined;
    } }, h('summary', {}, t('property.assign_tx')), box));
  }
  void cur;
  return out;
}

// ----------------------------------------------------------------------------------------------------------- terms of a loan
const METHODS = ['level_payment', 'equal_principal', 'interest_only_daily'], FREQ = ['monthly', 'semimonthly', 'biweekly', 'weekly', 'accelerated_biweekly', 'accelerated_weekly'];
// the fields of a contract, the same for a recorded loan and for the calculator; fn = the function whose field rules apply
function termFields(fn, c, cur, { start, id }) {
  const df = (k) => `${fn}.${k}`, v = c || {};
  const m = select('method', df('method'), codes(METHODS), v.method || 'level_payment'), comp = select('compounding', df('compounding'), codes(['half_yearly', 'monthly']), v.compounding || 'half_yearly');
  const freq = select('frequency', df('frequency'), codes(FREQ), v.frequency || 'monthly'), months = input('amortization_months', df('amortization_months'), v.amortization_months ?? '300');
  const pay = money('payment', df('payment'), v.payment, cur), onc = select('payment_on_rate_change', df('payment_on_rate_change'), codes(['keep', 'recalculate']), v.payment_on_rate_change || 'keep');
  // what does not belong to the chosen kind of repayment is hidden and not sent
  const sync = () => { const daily = m.value === 'interest_only_daily', level = m.value === 'level_payment'; 
    for (const [el, off] of [[comp, daily], [months, daily], [pay, !level], [onc, !level]]) { el.disabled = off; el.closest('.field').hidden = off; }
    for (const o of freq.options) o.disabled = !level && o.value.startsWith('accelerated'); if (freq.selectedOptions[0]?.disabled) freq.value = 'monthly'; };
  const out = [field(t('property.effective_from'), input('effective_from', df('effective_from'), v.effective_from || start, { type: 'date', required: true }), t('property.effective_hint')),
    field(t('property.principal'), money('principal', df('principal'), v.principal, cur, { required: true }), t('property.principal_hint')),
    field(t('property.method'), m, t('property.method_hint')), field(t('property.compounding'), comp, t('property.compounding_hint')), field(t('property.frequency'), freq),
    field(t('property.months'), months, t('property.months_hint')), field(t('property.term_end'), input('term_end', df('term_end'), v.term_end, { type: 'date' }), t('property.term_hint')),
    dated(`${id}-rates`, t('property.rates'), v.rates, (r) => [field(t('property.from'), input('rate_from', 'ui.rate_from', r.from, { type: 'date' })),
      field(t('property.rate_pct'), input('annual_rate', 'ui.annual_rate', r.annual_rate === undefined ? '' : shift(r.annual_rate, 2), { required: true }))], { hint: t('property.rates_hint') }),
    field(t('property.on_change'), onc), field(t('property.payment'), pay, t('property.payment_hint')), field(t('property.tax'), money('tax_per_payment', df('tax_per_payment'), v.tax_per_payment, cur), t('property.tax_hint'))];
  m.addEventListener('change', sync); sync();
  return out;
}
const terms = (f, id) => { const from = val(f, 'effective_from'), o = { effective_from: from, rates: rowsOf(f, `${id}-rates`, 'rate_from', 'annual_rate').map(([d, r], i) => ({ from: d || (i ? '' : from), annual_rate: shift(r, -2) })) };
  for (const k of ['method', 'compounding', 'frequency', 'principal', 'amortization_months', 'term_end', 'payment', 'payment_on_rate_change', 'tax_per_payment']) o[k] = val(f, k); return o; };

// ---------------------------------------------------------------------------------------------------------------- one loan
async function loan(id, params) {
  const P = period(), r = await q('loans', { as_of: P.to }), x = r.items.find((y) => y.loan_id === id || y.account_currency_id === id);
  if (!x) return gone('loan');
  const cur = x.currency, v = x.loan, c = v && v.contract, redo = saved('loan', loan, id, params), y = Number(params.get('y')) || P.y;
  screen({ title: 'property.loan', name: x.account_label, year: true, keys: [[t(x.side === 'lent' ? 'property.owed_to_you' : 'property.balance'), figCur(x.balance, cur), '', 'k-balance'],
    v ? [t('property.rate'), pct(v.annual_rate), '', 'k-rate'] : null, v && v.balance_at_term_end !== null ? [t('property.at_term_end'), figCur(v.balance_at_term_end, cur)] : null,
    v ? [t('property.payoff'), v.payoff_date || word(v.projection), '', 'k-payoff'] : null] },
  h('p', {}, link('property', t('property.back')), ' · ', link(`account/${x.account_currency_id}`, t('property.open_account')), c ? [' · ', link(`calculator?loan=${x.loan_id}`, t('property.try'))] : ''),
  v ? partial(v.markers) : '',
  h('div', { class: 'two' },
    h('div', { class: 'stack' },
      v && v.next_payment ? sec('calendar', t('property.next_on', { d: v.next_payment.due_date }), nextPart(x, redo), { id: 'next' }) : '',
      x.status === 'TERMS_UNVERIFIED' ? sec('document', t('property.unverified'), [h('p', {}, t('property.unverified_text')), x.loan_id ? '' : declareLoan(x)], { id: 'unverified' }) : '',
      x.simple ? sec('document', t('property.simple'), facts([[t('property.principal_left'), amountText(cur, x.simple.principal_outstanding)], [t('property.interest_left'), amountText(cur, x.simple.interest_outstanding)],
        [t('property.together'), amountText(cur, x.simple.outstanding_total)], x.simple.due_date ? [t('property.due'), x.simple.due_date] : null]), { id: 'simple' }) : '',
      c ? part('activity', t('property.schedule'), () => q('loan_schedule', { loan_id: x.loan_id, as_of: P.to, detail_year: y }), (s) => schedulePart(s, x, y), { id: 'schedule' }) : ''),
    h('div', { class: 'stack' },
      x.side === 'owed' ? sec('reconcile', t('property.statement'), statementPart(x), { id: 'statement' }) : '',
      v ? sec('expense', t('property.paid_in', { y: v.paid_in_year.year }), bars([[t('property.interest_part'), v.paid_in_year.interest, cur], [t('property.principal_part'), v.paid_in_year.principal, cur], ...(Number(v.paid_in_year.tax) ? [[t('property.tax_part'), v.paid_in_year.tax, cur]] : [])], 'paid-bars'), { id: 'paid' }) : '',
      sec('document', t('property.contract'), contractPart(x, redo), { id: 'contract' }))));
  return undefined;
}
function statementPart(x) {
  const s = x.statement;
  if (!s) return empty(t('property.no_statement'));
  const same = s.difference !== null && Number(s.difference) === 0;
  return [facts([[t('property.statement_date'), s.date], [t('property.statement_balance'), amountText(x.currency, s.balance)], [t('property.ledger_balance'), amountText(x.currency, s.ledger_balance)]]),
    s.difference === null ? '' : h('p', { id: 'statement-result' }, tag(same ? 'ok' : 'bad', same ? t('property.agree') : t('property.differs', { v: amountText(x.currency, s.difference) }))), h('p', { class: 'hint' }, t('property.statement_hint'))];
}
function nextPart(x, redo) {
  const n = x.loan.next_payment, cur = x.currency, miss = x.loan.not_recorded, out = [];
  out.push(n.total === null ? empty(t('property.unknown')) : [h('p', {}, t('property.leaves'), ' ', h('b', { id: 'next-total' }, amountText(cur, n.total))),
    bars([[t('property.interest_part'), n.interest, cur], [t('property.principal_part'), n.principal, cur], ...(Number(n.tax) ? [[t('property.tax_part'), n.tax, cur]] : [])], 'next-bars')]);
  if (miss.length) out.push(h('p', { class: 'note', id: 'not-recorded' }, t('property.not_recorded', { n: miss.length }), ' ', miss.slice(0, 6).join(', '), miss.length > 6 ? ' …' : ''));
  if (can('cmd_draft_loan_payment')) {
    const box = h('div', {});
    out.push(h('details', { id: 'pay-new', ontoggle: async (e) => { if (e.target.open && !box.children.length) try { box.replaceChildren(paymentForm(x, await ledger())); } catch (err) { fail(err); } } },
      h('summary', {}, t('property.pay')), h('p', { class: 'hint' }, t('property.pay_hint')), box));
  }
  void redo;
  return out;
}
function paymentForm(x, L) {
  const cur = x.currency, n = x.loan.next_payment, df = (k) => `cmd_draft_loan_payment.${k}`, dues = [...x.loan.not_recorded, n.due_date], first = dues[0];
  const from = L.accounts.filter((a) => a.currency === cur && a.account_currency_id !== x.account_currency_id && ['bank_deposit', 'cash', 'e_wallet'].includes(a.kind));
  const only = h('input', { type: 'checkbox', id: `pl-${seq += 1}`, name: 'principal_only', 'data-field': df('principal_only') }), due = select('due_date', df('due_date'), dues.map((d) => [d, d]), first);
  const on = input('payment_date', df('payment_date'), first > today() ? today() : first, { type: 'date', required: true, max: today() });
  const interest = money('interest', df('interest'), '', cur), tax = money('tax', df('tax'), '', cur);
  only.addEventListener('change', () => { for (const el of [due, interest, tax]) el.disabled = only.checked; });
  due.addEventListener('change', () => { if (due.value <= today()) on.value = due.value; });
  const f = form('pay-form', [field(t('property.pay_from'), select('cash_account_currency_id', df('cash_account_currency_id'), from.map((a) => [a.account_currency_id, `${a.label} · ${a.currency}`, true]))),
    field(t('property.due'), due), field(t('property.paid_on'), on), field(t('property.paid_amount'), money('amount', df('amount'), n.total, cur, { required: true }), t('property.paid_hint')),
    field(t('property.interest_shown'), interest, t('property.interest_shown_hint')), field(t('property.tax_shown'), tax), h('div', { class: 'field' }, h('label', { for: only.id }, only, ' ', t('property.principal_only')))], t('property.prepare'));
  return sends(f, () => ['draft_loan_payment', { loan_id: x.loan_id, cash_account_currency_id: val(f, 'cash_account_currency_id'), payment_date: val(f, 'payment_date'), amount: val(f, 'amount'),
    ...(only.checked ? { principal_only: true } : { due_date: val(f, 'due_date'), interest: val(f, 'interest'), tax: val(f, 'tax') }) }],
  (r) => { S.flash = [t('property.prepared', { interest: amountText(cur, r.interest), principal: amountText(cur, r.principal), after: amountText(cur, r.balance_after) }), 'ok']; goFrom('loan', `confirm/${r.plan_id}`); });
}
function schedulePart(s, x, y) {
  const cur = x.currency, ys = s.by_year, here = (v) => v !== null && v !== undefined, now = Number(today().slice(0, 4)), either = (a, b) => (here(a) ? fig(a, cur) : here(b) ? h('span', { class: 'soft' }, fig(b, cur)) : '—');
  const pts = ys.filter((z) => here(z.planned_balance)).map((z) => [String(z.year), z.planned_balance]);
  return [pts.length > 1 && new Set(pts.map((z) => z[1])).size > 1 ? line(pts, cur) : '', h('p', { class: 'hint' }, t('property.schedule_hint')),
    h('details', { id: 'year-list' }, h('summary', {}, t('property.by_year')), table([{ name: t('property.year'), cls: 'day', cell: (z) => h('a', { href: `#/loan/${loanId(x)}?y=${z.year}` }, String(z.year)) },
      { name: t('property.interest_part'), cls: 'num', cell: (z) => either(z.year <= now ? z.paid_interest : null, z.planned_interest) }, { name: t('property.principal_part'), cls: 'num', cell: (z) => either(z.year <= now ? z.paid_principal : null, z.planned_principal) },
      { name: t('property.at_year_end'), cls: 'num o1', cell: (z) => fig(z.planned_balance, cur) }], ys, { id: 'year-rows', name: t('property.by_year'), open: (z) => `loan/${loanId(x)}?y=${z.year}` })),
    h('h3', {}, t('property.payments_of', { y })),
    s.rows.length ? table([{ name: t('property.due'), cls: 'day', cell: (z) => z.due_date }, { name: t('property.interest_part'), cls: 'num', cell: (z) => either(z.paid_interest, z.interest) }, { name: t('property.principal_part'), cls: 'num', cell: (z) => either(z.paid_principal, z.principal) },
      { name: t('property.tax_part'), cls: 'num o2', cell: (z) => fig(z.tax, cur) }, { name: t('property.balance'), cls: 'num o1', cell: (z) => fig(z.balance, cur) },
      { name: t('property.state'), cell: (z) => (z.journal_id ? link(`tx/${z.journal_id}?d=${z.paid_on}`, word(z.state)) : h('span', { class: z.state === 'NOT_RECORDED' ? 'warn' : 'soft' }, word(z.state))) }], s.rows, { id: 'pay-rows', name: t('property.payments_of', { y }) }) : empty(t('property.no_payments'))];
}
function contractPart(x, redo) {
  const c = x.loan && x.loan.contract, cur = x.currency, out = [], start = x.start_date || today();
  if (c) out.push(facts([[t('property.effective_from'), c.effective_from], [t('property.principal'), amountText(cur, c.principal)], [t('property.method'), word(c.method)], c.compounding ? [t('property.compounding'), word(c.compounding)] : null,
    [t('property.frequency'), word(c.frequency)], c.amortization_months ? [t('property.months'), String(c.amortization_months)] : null, [t('property.term_end'), c.term_end || '—'],
    [t('property.rates'), c.rates.map((r) => h('span', { class: 'leg' }, `${r.from}: ${pct(r.annual_rate)} `))], c.payment ? [t('property.payment'), amountText(cur, c.payment)] : null, c.tax_per_payment ? [t('property.tax'), amountText(cur, c.tax_per_payment)] : null]));
  else out.push(facts([[t('property.first_principal'), amountText(cur, x.original_principal)], [t('property.start'), x.start_date || '—']]));
  if (!x.can_record_contract || !can('cmd_record_loan_contract')) return out;
  const box = h('div', {}), df = 'cmd_record_loan_contract';
  out.push(h('details', { id: 'contract-new', open: !c, ontoggle: (e) => { if (e.target.open && !box.children.length) build(); } }, h('summary', {}, t(c ? 'property.change_contract' : 'property.record_contract')), h('p', { class: 'hint' }, t('property.contract_hint')), box));
  async function build() {
    try {
      const L = await ledger(), cats = [['', '—'], ...catOptions(L, 'expense', cur).map((o) => [o.id, o.label, true])];
      const f = form('contract-form', [termFields(df, c || { principal: x.original_principal }, cur, { start, id: 'contract' }),
        field(t('property.interest_category'), select('interest_category_id', `${df}.interest_category_id`, cats, c && c.interest_category_id, { required: true })), field(t('property.tax_category'), select('tax_category_id', `${df}.tax_category_id`, cats, c && c.tax_category_id))], t('property.save'));
      box.replaceChildren(sends(f, () => ['record_loan_contract', { loan_id: x.loan_id, ...terms(f, 'contract'), interest_category_id: val(f, 'interest_category_id'), tax_category_id: val(f, 'tax_category_id') }], redo));
      if (c) box.append(btn(t('property.withdraw_contract', { d: c.effective_from }), () => run('property_withdraw', 'record_loan_contract', { loan_id: x.loan_id, effective_from: c.effective_from, event: 'withdrawn' }, redo), { id: 'contract-withdraw', class: 'link' }));
    } catch (e) { fail(e); }
  }
  return out;
}
// a loan account without a loan record: who lends, who owes, how much and since when; the contract follows on the next screen
function declareLoan(x) {
  if (!x.can_change || !can('cmd_declare_loan') || !can('cmd_create_party') || x.side !== 'owed') return '';
  const box = h('div', {}), df = (k) => `cmd_declare_loan.${k}`;
  persons().then((map) => {
    if (!map.size) return;
    const f = form('declare-form', [field(t('property.lender'), input('lender', 'cmd_create_party.display_name', '', { required: true })), field(t('property.borrower'), select('borrower_party_id', df('borrower_party_id'), [...map].map(([k, v]) => [k, v, true]))),
      field(t('property.first_principal'), money('principal', df('principal'), '', x.currency, { required: true })), field(t('property.start'), input('start', df('start'), x.opening_date, { type: 'date', required: true }))], t('property.save'));
    let lender = null;                                                       // created once, also when the second step has to be sent again
    f.addEventListener('submit', async (ev) => {
      ev.preventDefault();
      const b = f.querySelector('button[type=submit]'), name = val(f, 'lender'); b.disabled = true;
      try {
        if (!lender || lender[0] !== name) lender = [name, (await api.command('create_party', { kind: 'organization', display_name: name })).party_id];
        await api.command('declare_loan', { currency: x.currency, principal: val(f, 'principal'), start: val(f, 'start'), lender_party_id: lender[1], borrower_party_id: val(f, 'borrower_party_id'), payable_account_currency_id: x.account_currency_id, evidence_ref: { recorded_in: 'app' } });
        saved('loan', loan, x.account_currency_id, new URLSearchParams())();
      } catch (e) { fail(e); } finally { b.disabled = false; }
    });
    box.append(f);
  });
  return box;
}

// -------------------------------------------------------------------------------------------------------------- calculator
async function calculator(arg, params) {
  const id = params.get('loan'), x = id ? (await q('loans', {})).items.find((y) => y.loan_id === id) : null, c = x && x.loan ? x.loan.contract : null;
  const df = (k) => `q_loan_calculate.${k}`, cur0 = x ? x.currency : 'CAD', L = await ledger(), out = h('div', { id: 'calc-out', class: 'stack', 'aria-live': 'polite' }), long = h('div', { id: 'calc-long' });
  const curs = [...new Set([cur0, 'CAD', ...L.accounts.map((a) => a.currency)])], cur = select('currency', df('currency'), curs.map((v) => [v, v]), cur0);
  const f = form('calc-form', [field(t('property.currency'), cur), termFields('q_loan_calculate', c, cur0, { start: today(), id: 'calc' }),
    fold('calc-more', t('property.extra'), [field(t('property.extra_each'), money('extra_each', df('extra_each'), '', cur0)), field(t('property.extra_yearly'), money('extra_yearly', df('extra_yearly'), '', cur0)),
      field(t('property.lump'), money('lump_sum', df('lump_sum'), '', cur0)), field(t('property.lump_date'), input('lump_sum_date', df('lump_sum_date'), '', { type: 'date' }))]),
    fold('calc-term', t('property.term_over'), [field(t('property.renewal_pct'), input('renewal', 'ui.annual_rate', ''), t('property.renewal_hint')),
      field(t('property.ending_date'), input('ending_date', df('ending_date'), '', { type: 'date' }), t('property.ending_hint')), field(t('property.comparison_pct'), input('comparison', 'ui.annual_rate', ''))])], t('property.calculate'));
  cur.addEventListener('change', () => { for (const el of f.querySelectorAll('[data-scale]')) el.dataset.scale = String(scale(cur.value)); });
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const b = f.querySelector('button[type=submit]'); b.disabled = true;
    const p = (n) => { const v = val(f, n); return v === undefined ? undefined : shift(v, -2); };
    try {
      const r = await read('loan_calculate', { currency: cur.value, ...terms(f, 'calc'), extra_each: val(f, 'extra_each'), extra_yearly: val(f, 'extra_yearly'), lump_sum: val(f, 'lump_sum'), lump_sum_date: val(f, 'lump_sum_date'),
        renewal_rate: p('renewal'), ending_date: val(f, 'ending_date'), comparison_rate: p('comparison') });
      status(''); const parts = result(r); long.replaceChildren(parts.pop()); out.replaceChildren(...parts); out.scrollIntoView({ block: 'nearest' });
    } catch (e) { out.replaceChildren(); long.replaceChildren(); fail(e); } finally { b.disabled = false; }
  });
  return screen({ title: 'property.tab.calculator' }, tabs('calculator'), h('p', { class: 'hint' }, t('property.calc_hint')), h('div', { class: 'two' }, f, out), long);
}
function result(r) {
  const cur = r.currency, p = r.plan, o = r.without_extra, m = (v) => amountText(cur, v), end = r.early_ending, n = r.renewal;
  return [sec('loan', t('property.result_title'), [
    p.status === 'PAYMENT_TOO_LOW' ? h('p', { class: 'note', id: 'calc-low' }, word('PAYMENT_TOO_LOW')) : '',
    h('p', {}, t('property.each_payment'), ' ', h('b', { id: 'calc-payment' }, m(p.regular_payment ?? p.first_payment))),
    facts([[t('property.payoff'), p.payoff_date || word(p.status)], [t('property.count'), group(p.payments)], [t('property.total_interest'), m(p.total_interest)], r.balance_at_term_end === null ? null : [t('property.at_term_end'), m(r.balance_at_term_end)]]),
    h('p', { class: 'hint' }, t('property.estimate'))], { id: 'calc-plan' }),
  o ? sec('investment', t('property.with_extra'), [h('p', {}, t('property.saves', { v: m(r.interest_saved), n: r.payments_saved })), table([{ name: t('property.plan'), cell: (z) => z[0] }, { name: t('property.payoff'), cls: 'num', cell: (z) => z[1].payoff_date || word(z[1].status) },
    { name: t('property.total_interest'), cls: 'num', cell: (z) => fig(z[1].total_interest, cur) }], [[t('property.plan_without'), o], [t('property.plan_with'), p]], { id: 'calc-compare', name: t('property.with_extra') }),
  h('p', { class: 'hint' }, t('property.extra_limit'))], { id: 'calc-extra' }) : '',
  n ? sec('exchange', t('property.renewal'), facts([[t('property.rate'), pct(n.annual_rate)], [t('property.at_term_end'), m(n.balance)], [t('property.count'), group(n.remaining_payments)], [t('property.each_payment'), m(n.regular_payment)]]), { id: 'calc-renewal' }) : '',
  end ? sec('signout', t('property.ending'), [h('p', {}, t('property.ending_cost'), ' ', h('b', { id: 'calc-ending' }, m(end.estimate))), facts([[t('property.balance'), m(end.balance)], [t('property.months_left'), String(end.months_left)], [t('property.three_months'), m(end.three_months_interest)],
    end.rate_difference === null ? null : [t('property.rate_difference'), m(end.rate_difference)]]), h('p', { class: 'hint' }, t('property.ending_rule'))], { id: 'calc-end' }) : '',
  sec('calendar', t('property.by_year'), table([{ name: t('property.year'), cls: 'day', cell: (z) => String(z.year) }, { name: t('property.interest_part'), cls: 'num', cell: (z) => fig(z.interest, cur) }, { name: t('property.principal_part'), cls: 'num', cell: (z) => fig(z.principal, cur) },
    ...(o ? [{ name: t('property.extra_part'), cls: 'num o1', cell: (z) => fig(z.extra, cur) }] : []), { name: t('property.at_year_end'), cls: 'num', cell: (z) => fig(z.closing_balance, cur) }], r.by_year, { id: 'calc-years', name: t('property.by_year') }), { id: 'calc-by-year' })].filter(Boolean);
}

register({ id: 'property', routes: { property: home, loan, calculator } });
