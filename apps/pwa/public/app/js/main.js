// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Balnexa PWA (S4 CORE-9; UA V1.2 §12; Owner Requirements OR-U-01…08, OR-X-05). Plain ES modules, no build step and no
// third-party code. Every screen works with every AI host and every LLM service unreachable: the page talks only to this
// origin (and to Google Identity Services on the sign-in screen); there is no AI route anywhere in it (AT-NOAI-00).
import * as api from './api.js';
import * as queue from './queue.js';
import * as i18n from './i18n.js';
import { h, renderForm, renderTable, renderDetail, renderResult } from './render.js';

const { t } = i18n;
const TIER = { owner: 3, admin: 3, member: 2, viewer: 1 };
const TRACKER = 'https://github.com/walter-luo/balnexa';   // the public project's issue tracker
const S = { navigated: false, me: null, tier: 0, cat: new Map(), menu: null, ledger: null, rows: new Map(), cfg: null };
const main = () => document.getElementById('view');
const today = () => new Date().toLocaleDateString('en-CA');           // the viewer's calendar day, ISO

// ------------------------------------------------------------------------------------------------------------- shell
function status(msg, kind = 'info') {
  const el = document.getElementById('status');
  el.className = `status ${kind}`;
  el.textContent = msg || '';
  // R21 (ISS-20261125-032): an error is never left out of sight, e.g. under a long form or an opened <details>, and never
  // behind the fixed bottom navigation (PR #80 review): scroll to it, then lift it above the navigation if it ends there
  if (kind === 'error' && msg && typeof el.scrollIntoView === 'function') {
    el.scrollIntoView({ block: 'nearest' });
    const nav = document.getElementById('nav');
    const over = nav ? el.getBoundingClientRect().bottom - nav.getBoundingClientRect().top + 8 : 0;
    if (over > 0) window.scrollBy(0, over);
  }
}
const fail = (e) => { status(i18n.errorText(e), 'error'); if (e && e.code === 'UNAUTHENTICATED') setTimeout(() => boot(), 50); };

function screen(titleKey, ...kids) {
  const h1 = h('h1', { tabindex: '-1' }, t(titleKey));
  main().replaceChildren(h1, ...kids);
  document.title = `${t(titleKey)} · ${t('app.title')}`;
  if (S.navigated) h1.focus();          // after a navigation the new heading takes focus; the first load leaves the skip link first
  document.body.dataset.route = location.hash;
}

// tasks with a dedicated screen; every other task uses the generic renderers
const DEDICATED = { 'bnx.q_handoff_status': 'handoff', 'bnx.cmd_handoff_prepare': 'handoff/prepare', 'bnx.cmd_handoff_import': 'handoff/import',
  'bnx.q_ai_connections': 'connections', 'bnx.q_doc_redaction_queue': 'documents',
  'bnx.cmd_register_evidence': 'upload', 'bnx.q_onboarding_jobs': 'onboarding', 'bnx.q_account_drafts': 'batch' };
// a task whose module flags (CRA, CRA.<group>; whoami features, 9082) are off is hidden; the Core refuses it anyway
const moduleOn = (e) => !S.me || !S.me.features || (e.module_flags || []).every((f) => S.me.features[f] !== false);
const visible = (e) => !!e && e.channels.includes('pwa') && (e.tier === null || e.tier <= S.tier) && moduleOn(e);
const entry = (fn) => { const e = S.cat.get(fn); return visible(e) ? e : null; };

function nav() {
  const items = [['home', 'nav.home'], ['add', 'nav.add'], ['activity', 'nav.activity'], ['review', 'nav.review'], ['reports', 'nav.reports'], ['menu', 'nav.menu']];
  const cur = (location.hash.split('/')[1] || 'home').split('?')[0];
  document.getElementById('nav').replaceChildren(h('ul', {}, items.map(([r, k]) =>
    h('li', {}, h('a', { href: `#/${r}`, 'aria-current': cur === r ? 'page' : null }, t(k))))));
  const user = document.getElementById('user');
  user.replaceChildren(S.me ? h('span', {}, S.me.display_name) : '',
    h('button', { type: 'button', class: 'link', lang: i18n.other() === 'zh' ? 'zh-Hans' : 'en', onclick: async () => { await i18n.load(i18n.other()); render(); } }, t('app.lang')),
    S.me ? h('a', { href: '#/settings' }, t('nav.settings')) : '');
  document.querySelector('.skip').textContent = t('app.skip');
  document.querySelector('.offline-banner').textContent = t('app.offline');
  document.getElementById('nav').setAttribute('aria-label', t('app.title'));
}

async function ledger(force) {
  if (!S.ledger || force) S.ledger = await api.query('ledger_accounts');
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
async function home() {
  screen('home.title', h('p', {}, t('home.hello', { name: S.me.display_name, role: t(`role.${S.me.role}`) })), h('p', { class: 'hint' }, t('app.loading')));
  const parts = [h('p', {}, t('home.hello', { name: S.me.display_name, role: t(`role.${S.me.role}`) }))];
  const tasks = [];
  if (entry('bnx.q_review_queue')) tasks.push(api.query('review_queue').then((r) => {
    const n = r.plans.filter((p) => p.approvable_by_me).length;
    if (n) parts.push(h('p', {}, h('a', { href: '#/review' }, t('home.review', { n }))));
  }));
  if (entry('bnx.q_notifications')) tasks.push(api.query('notifications').then((r) => {
    if (r.notifications.length) parts.push(h('p', {}, h('a', { href: '#/task/bnx.q_notifications' }, t('home.notifications', { n: r.notifications.length }))));
  }));
  if (entry('bnx.q_backup_status') && S.tier >= 3) tasks.push(api.query('backup_status', { limit: 5 }).then((r) => {
    const v = (r.runs || []).find((x) => x.outcome === 'VERIFIED');
    parts.push(h('p', {}, v ? t('home.backup', { when: i18n.fmtTime(v.started_at) }) : t('home.backup.none')));
  }));
  let bal = null, up = null;
  if (entry('bnx.q_f1_balances')) tasks.push(api.query('f1_balances', { as_of: today() }).then((r) => { bal = r.rows; }));
  if (entry('bnx.q_upcoming')) tasks.push(api.query('upcoming', { lang: lng() }).then((r) => { up = r; }));
  try { await Promise.all(tasks); } catch (e) { fail(e); }
  const cols = (r) => ({ account: r.account_label, institution: r.institution, currency: r.currency, balance: r.balance, status: r.status });
  const none = bal && !bal.length && entry('bnx.cmd_create_account') ? h('p', {}, h('a', { href: '#/setup' }, t('setup.start'))) : '';
  // Upcoming (BR-PWA-4, BR-RCR-3; V2.1 CR-07): the open reminders of active recurring series, by due date; forecasts only
  const upcoming = up ? [h('h2', {}, t('home.upcoming')),
    up.items.length ? h('ul', { id: 'home-upcoming', class: 'upcoming' }, up.items.map((x) => h('li', { 'data-series': x.series_id, 'data-due': x.due_date },
      h('strong', {}, x.due_date), ` · ${x.payee} · ${x.account_label} · ${x.currency} ${x.expected_amount}${x.category ? ` · ${x.category}` : ''}`)))
      : h('p', { class: 'empty', id: 'home-upcoming-none' }, t('home.upcoming.none')),
    h('p', { class: 'hint' }, t('home.upcoming.note'))] : [];
  screen('home.title', ...parts, ...upcoming, h('h2', {}, t('home.balances')),
    bal && bal.length ? renderTable(bal.map(cols), { name: `balances-${today()}` }) : none);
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
  const opt = (a) => h('option', { value: a.account_currency_id }, `${a.label} · ${a.currency}${a.can_post ? '' : ' *'}`);
  const f = h('form', { class: 'task-form', novalidate: true },
    h('fieldset', {}, h('legend', {}, t('add.type')),
      ['expense', 'income', 'transfer'].map((k, i) => h('label', { class: 'radio' },
        h('input', { type: 'radio', name: 'type', value: k, checked: i === 0, onchange: () => sync() }), t(`add.${k}`)))),
    h('div', { class: 'field' }, h('label', { for: 'q-acc' }, t('add.account')), h('select', { id: 'q-acc', name: 'acc', onchange: () => sync() }, accs.map(opt))),
    h('div', { class: 'field', id: 'q-cat-f' }, h('label', { for: 'q-cat' }, t('add.category')), h('select', { id: 'q-cat', name: 'cat' })),
    h('div', { class: 'field', id: 'q-to-f', hidden: true }, h('label', { for: 'q-to' }, t('add.to')), h('select', { id: 'q-to', name: 'to' }, accs.map(opt))),
    h('div', { class: 'field' }, h('label', { for: 'q-amt' }, t('add.amount')),
      h('input', { id: 'q-amt', name: 'amount', inputmode: 'decimal', autocomplete: 'off', required: true, pattern: '^[0-9]+(\\.[0-9]{1,4})?$' })),
    h('div', { class: 'field' }, h('label', { for: 'q-date' }, t('add.date')), h('input', { id: 'q-date', name: 'date', type: 'date', value: today(), required: true })),
    h('div', { class: 'field' }, h('label', { for: 'q-desc' }, t('add.description')), h('input', { id: 'q-desc', name: 'desc', autocomplete: 'off' })),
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
    try {
      let r;
      if (a.can_post && (!other || other.can_post)) {
        r = await api.command('post_transaction', { economic_type: et, transaction_date: d, description: desc,
          lines: [{ ledger_account_id: a.ledger_account_id, currency: a.currency, amount: signed },
                  { ledger_account_id: counter, currency: a.currency, amount: neg(signed) }] }, key);
        status(t('add.posted', { id: r.journal_id }), 'ok');
      } else {
        const body = { account_currency_id: a.account_currency_id, transaction_date: d, economic_type: et,
          amount: signed, counter_ledger_account_id: counter, description: desc };
        try { r = await api.command('draft_create_transaction', body, key); } catch (e) {
          if (e.code !== 'NETWORK') throw e;
          // offline: drafts only are kept on this device and sent when the connection returns (queue.js)
          await queue.enqueue('draft_create_transaction', body, key);
          status(t('queue.queued', { n: await queue.count() }), 'ok');
          key = api.newKey(); el.amount.value = ''; el.desc.value = '';
          return;
        }
        status(t('add.drafted', { id: r.plan_id }), 'ok');
        main().append(h('p', {}, h('a', { href: `#/confirm/${r.plan_id}` }, t('add.open_draft'))));
      }
      key = api.newKey();                                                              // the next entry is a new intent
      el.amount.value = ''; el.desc.value = '';
    } catch (e) { fail(e); }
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
      h('input', { type: 'radio', name: 'su-inst', value: i.institution_id, checked: n === 0 ? true : null, onchange: () => { inst = i.institution_id; } }),
      `${i.display}${i.code ? ` · ${i.code}` : ''} · ${i.jurisdiction || ''}`)) : [h('p', { class: 'empty' }, t('setup.no_match'))]));
    inst = list.length ? list[0].institution_id : null;
  };
  const search = h('form', { class: 'task-form', id: 'su-search', novalidate: true },
    h('div', { class: 'field' }, h('label', { for: 'su-text' }, t('setup.search')), h('input', { id: 'su-text', name: 'text', autocomplete: 'off', required: true })),
    h('button', { type: 'submit' }, t('setup.find')), found);
  search.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (!search.checkValidity()) { search.reportValidity(); return; }
    try { pick((await api.query('institutions_search', { text: search.elements.text.value.trim(), lang: i18n.current() === 'zh' ? 'zh-CN' : 'en' })).institutions); }
    catch (e) { fail(e); }
  });
  // not in the registry: propose it; the Owner verifies with an evidence reference (Amendment 02 §3 steps 4 and 6)
  const prop = h('form', { class: 'task-form', id: 'su-propose', novalidate: true },
    h('div', { class: 'field' }, h('label', { for: 'su-name' }, t('setup.inst_name')), h('input', { id: 'su-name', name: 'name', required: true, maxlength: 120 })),
    h('div', { class: 'field' }, h('label', { for: 'su-jur' }, t('setup.jurisdiction')),
      h('input', { id: 'su-jur', name: 'jur', required: true, value: 'CA', maxlength: 2, pattern: '[A-Za-z]{2}', autocapitalize: 'characters' })),
    owner ? h('div', { class: 'field' }, h('label', { for: 'su-ev' }, t('setup.evidence_ref')),
      h('input', { id: 'su-ev', name: 'ev', required: true, maxlength: 200 }), h('p', { class: 'hint' }, t('setup.evidence_hint'))) : '',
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
    CURRENCIES.map((c, i) => h('label', { class: 'radio' }, h('input', { type: 'checkbox', name: 'cur', value: c, checked: i === 0 ? true : null }), c)),
    h('div', { class: 'field' }, h('label', { for: 'su-cur-other' }, t('setup.other_currency')),
      h('input', { id: 'su-cur-other', name: 'other', maxlength: 3, pattern: '[A-Za-z]{3}', autocapitalize: 'characters', autocomplete: 'off' })));
  const acct = h('form', { class: 'task-form', id: 'su-account', novalidate: true },
    h('div', { class: 'field' }, h('label', { for: 'su-kind' }, t('setup.kind')),
      h('select', { id: 'su-kind', name: 'kind' }, KINDS.map((k) => h('option', { value: k }, t(`kind.${k}`)))),
      h('p', { class: 'hint' }, t('setup.kind_hint'))),
    h('div', { class: 'field' }, h('label', { for: 'su-label' }, t('setup.label')), h('input', { id: 'su-label', name: 'label', required: true, maxlength: 80 })),
    h('div', { class: 'field' }, h('label', { for: 'su-last4' }, t('setup.last4')),
      h('input', { id: 'su-last4', name: 'last4', maxlength: 4, pattern: '[0-9A-Za-z]{4}', autocapitalize: 'characters', autocomplete: 'off' }),
      h('p', { class: 'hint' }, t('setup.last4_hint'))),
    cur,
    h('div', { class: 'field' }, h('label', { for: 'su-open-date' }, t('setup.opening_date')), h('input', { id: 'su-open-date', name: 'odate', type: 'date', value: today() })),
    h('div', { class: 'field' }, h('label', { for: 'su-open-amt' }, t('setup.opening_amount')),
      h('input', { id: 'su-open-amt', name: 'oamt', inputmode: 'decimal', autocomplete: 'off', pattern: '^-?[0-9]+(\\.[0-9]{1,4})?$' }),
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
      h('select', { id: 'su-ck', name: 'kind' }, ['expense', 'income'].map((k) => h('option', { value: k }, t(`add.${k}`))))),
    h('div', { class: 'field' }, h('label', { for: 'su-cc' }, t('field.currency')),
      h('select', { id: 'su-cc', name: 'currency' }, [...new Set([...L.accounts.map((a) => a.currency), 'CAD'])].map((c) => h('option', { value: c }, c)))),
    h('div', { class: 'field' }, h('label', { for: 'su-cen' }, t('setup.cat_name_en')), h('input', { id: 'su-cen', name: 'en', required: true, maxlength: 60 })),
    h('div', { class: 'field' }, h('label', { for: 'su-czh' }, t('setup.cat_name_zh')), h('input', { id: 'su-czh', name: 'zh', maxlength: 60 })),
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
  const catRows = L.categories.map((c) => ({ kind: t(`add.${c.kind}`), currency: c.currency, name: catName(c, L.categories) }))
    .sort((x, y) => x.kind.localeCompare(y.kind) || x.currency.localeCompare(y.currency) || x.name.localeCompare(y.name));
  screen('setup.title', h('p', { class: 'hint' }, t('setup.explain')),
    h('h2', {}, t('setup.accounts')), accRows.length ? renderTable(accRows, { name: 'accounts' }) : h('p', { class: 'empty' }, t('add.no_accounts')),
    h('h2', {}, t('setup.step_institution')), search, h('details', {}, h('summary', {}, t('setup.not_listed')), prop),
    h('h2', {}, t('setup.step_account')), acct,
    h('h2', {}, t('setup.categories')), catRows.length ? renderTable(catRows, { name: 'categories' }) : h('p', { class: 'empty' }, t('setup.no_categories')), catf);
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
function totals(rows) {
  const out = {};
  for (const r of rows) for (const l of moves(r)) out[l.currency] = (out[l.currency] || 0) + Number(l.amount);
  return Object.entries(out).map(([c, v]) => `${c} ${v.toFixed(2)}`).join(' · ');
}

async function activity(params) {
  const m = params.get('m') || today().slice(0, 7), mode = params.get('mode') || 'list', day = params.get('day');
  const R = monthRange(m);
  let rows;
  try { rows = (await api.query('f2_transactions', { date_from: R.from, date_to: R.to, limit: 500 })).rows; } catch (e) { return fail(e); }
  for (const r of rows) S.rows.set(r.journal_id, r);
  const mid = 'act-month';
  const picker = h('div', { class: 'toolbar' }, h('label', { for: mid }, t('activity.month')),
    h('input', { id: mid, type: 'month', value: m, onchange: (e) => go(`activity?m=${e.target.value}&mode=${mode}`) }),
    h('div', { role: 'group', 'aria-label': t('activity.title') },
      ['list', 'calendar'].map((k) => h('a', { class: 'tab', href: `#/activity?m=${m}&mode=${k}`, 'aria-current': mode === k ? 'page' : null }, t(`activity.${k}`)))));
  const list = (rs) => (rs.length ? renderTable(rs.map((r) => ({ date: r.transaction_date, description: r.description, type: r.economic_type,
    amount: totals([r]), corrected: r.corrected, journal_id: r.journal_id })), { caption: t('activity.title'), name: `activity-${m}`, onRow: (r) => go(`tx/${r.journal_id}`) })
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

async function tx(id) {
  const r = S.rows.get(id);
  if (!r) return go('activity');
  const kids = [renderDetail(r, { name: 'transaction' })];
  if (entry('bnx.cmd_correct_transaction') && !r.corrected && r.economic_type !== 'opening_balance') {
    let key = api.newKey();
    const f = h('form', { class: 'task-form' }, h('div', { class: 'field' }, h('label', { for: 'rv-reason' }, t('activity.reason')),
      h('input', { id: 'rv-reason', name: 'reason', required: true })), h('button', { type: 'submit' }, t('activity.reverse')));
    f.addEventListener('submit', async (ev) => {
      ev.preventDefault();
      try {
        const x = await api.command('correct_transaction', { journal_id: id, reason: f.elements.reason.value || t('activity.reverse') }, key);
        key = api.newKey();
        status(t('activity.reversed', { id: x.reversal_journal_id }), 'ok');
      } catch (e) { fail(e); }
    });
    kids.push(f);
  }
  if (entry('bnx.cmd_handoff_prepare')) kids.push(h('p', {}, h('a', { href: `#/handoff/prepare?journal_id=${id}` }, t('activity.handoff'))));
  screen('activity.detail', ...kids);
}

// ------------------------------------------------------------------------------------------------------------ review
async function review() {
  let r, props = [];
  try { r = await api.query('review_queue'); } catch (e) { return fail(e); }
  if (entry('bnx.q_account_proposals') && entry('bnx.cmd_resolve_account_proposal')) {
    try { props = (await api.query('account_proposals', { state: 'PROPOSED' })).proposals; } catch (e) { fail(e); }
  }
  const plans = r.plans.map((p) => ({ kind: p.kind, items: p.item_count, origin: p.origin_channel, approvable_by_me: p.approvable_by_me,
    held: (p.hold_reasons || []).join(' '), plan_id: p.plan_id }));
  const rec = await recurringReview();
  screen('review.title', ...(props.length ? [h('h2', {}, t('review.accounts')), ...props.map(proposalCard)] : []), ...rec,
    plans.length ? renderTable(plans, { caption: t('review.title'), name: 'review', onRow: (p) => go(`confirm/${p.plan_id}`) })
    : (props.length || rec.length ? '' : h('p', { class: 'empty' }, t('review.none'))),
    entry('bnx.q_r30_review_queue') ? h('p', {}, h('a', { href: '#/task/bnx.q_r30_review_queue' }, t('task.bnx.q_r30_review_queue'))) : '',
    entry('bnx.q_account_drafts') && entry('bnx.cmd_approve_plan') ? h('p', {}, h('a', { href: '#/batch', id: 'rv-batch' }, t('batch.title'))) : '');
}

// G5 (9055): batch approval of one account's drafts. The list shows each draft waiting for approval with its statement period,
// printed balances, holds and the reviewer AI's verdict on its current version. Ticked by default and approvable together are
// only drafts the database marks batch_eligible (no hold, validated, the member can post, a current reviewer verdict PASS).
// Approving calls approve_plan once per draft, oldest period first, with the plan hash and scope digest the list showed: the
// database checks every draft exactly as on the single Confirm screen (C-04: the member approves, in the app).
async function batch(params) {
  let L;
  try { L = await ledger(); } catch (e) { return fail(e); }
  const accs = L.accounts.filter((a) => a.state === 'active');
  const acid = params.get('ac') || '';
  const pick = h('select', { id: 'bt-account', onchange: (e) => go(`batch?ac=${e.target.value}`) },
    h('option', { value: '' }, t('batch.choose')),
    accs.map((a) => h('option', { value: a.account_currency_id, selected: a.account_currency_id === acid }, `${a.label} · ${a.currency}`)));
  const head = [h('p', { class: 'hint' }, t('batch.explain')), h('div', { class: 'field' }, h('label', { for: 'bt-account' }, t('batch.account')), pick)];
  if (!acid) return screen('batch.title', ...head);
  let r;
  try { r = await api.query('account_drafts', { account_currency_id: acid }); } catch (e) { return fail(e); }
  if (!r.drafts.length) return screen('batch.title', ...head, h('p', { class: 'empty' }, t('batch.none')));
  const verdict = (d) => !d.review ? t('batch.not_reviewed') : `${d.review.verdict}${d.review.current ? '' : ` (${t('batch.old_version')})`}`;
  const rows = r.drafts.map((d) => {
    const cb = h('input', { type: 'checkbox', name: 'plan', value: d.plan_id, checked: d.batch_eligible, disabled: !d.batch_eligible,
      'aria-label': d.statement ? `${d.statement.period_from}..${d.statement.period_to}` : d.plan_id });
    const res = h('span', { class: 'bt-result', 'data-plan': d.plan_id });
    return { d, cb, res, tr: h('tr', {},
      h('td', {}, cb),
      h('td', { 'data-label': t('batch.period') }, d.statement ? `${d.statement.period_from} .. ${d.statement.period_to}` : d.kind),
      h('td', { 'data-label': t('batch.lines') }, String(d.line_count)),
      h('td', { 'data-label': t('batch.balances') }, d.statement ? `${d.statement.printed_opening} → ${d.statement.printed_closing}` : ''),
      h('td', { 'data-label': t('batch.holds') }, (d.hold_reasons || []).join(', ') || (d.validated ? '' : t('batch.not_validated'))),
      h('td', { 'data-label': t('batch.review') }, d.review && d.review.note_ref
        ? h('a', { href: d.review.note_ref, target: '_blank', rel: 'noopener noreferrer' }, verdict(d)) : verdict(d)),
      h('td', { 'data-label': t('batch.open') }, h('a', { href: `#/confirm/${d.plan_id}` }, t('batch.open')), ' ', res)) };
  });
  const count = () => rows.filter((x) => x.cb.checked).length;
  const btn = h('button', { type: 'button', id: 'bt-approve', class: 'primary' }, t('batch.approve', { n: count() }));
  rows.forEach((x) => x.cb.addEventListener('change', () => { btn.textContent = t('batch.approve', { n: count() }); btn.disabled = !count(); }));
  btn.disabled = !count();
  btn.addEventListener('click', async () => {
    btn.disabled = true;
    let ok = 0, bad = 0;
    for (const x of rows.filter((y) => y.cb.checked)) {                  // oldest period first, as listed
      try {
        await api.command('approve_plan', { plan_id: x.d.plan_id, plan_hash: x.d.plan_hash, scope_digest: x.d.scope_digest }, api.newKey());
        x.res.textContent = t('batch.done'); x.res.className = 'bt-result st st-approved'; x.cb.checked = false; x.cb.disabled = true; ok++;
      } catch (e) {
        x.res.textContent = e.code || String(e.message || e); x.res.className = 'bt-result st st-void'; bad++;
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
    const cb = h('input', { type: 'checkbox', name: 'series', value: x.series_id, checked: true, 'aria-label': x.payee });
    // one input per editable term, keyed by the command's field name, with the proposed value
    const term = (key, label, value, attrs) => h('input', { class: 'rc-term', 'data-term': key, value: String(value), size: 6,
      'aria-label': `${t(label)}: ${x.payee}`, ...attrs });
    const ed = {
      expected_amount: term('expected_amount', 'recurring.expected', x.expected_amount, { inputmode: 'decimal' }),
      tolerance_pct: term('tolerance_pct', 'recurring.tolerance', x.tolerance_pct, { inputmode: 'decimal' }),
      grace_days: term('grace_days', 'recurring.grace', x.grace_days, { type: 'number', min: 0, max: 60, step: 1 }),
      lead_days: term('lead_days', 'recurring.lead', x.lead_days, { type: 'number', min: 0, max: 60, step: 1 }),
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
      h('input', { id: `${id}-label`, name: 'label', value: p.suggested_label || '', required: true, maxlength: 80 })),
    p.opening ? h('p', {}, h('label', { class: 'check' }, h('input', { type: 'checkbox', name: 'opening', checked: true }),
      h('span', {}, t('proposal.set_opening', { amount: p.opening.amount, date: p.opening.anchor_date })))) : '',
    p.origin_client ? h('p', {}, h('label', { class: 'check' }, h('input', { type: 'checkbox', name: 'grant', checked: true }),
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
    h('dt', {}, 'kind'), h('dd', {}, d.kind), h('dt', {}, 'state'), h('dd', {}, h('span', { id: 'cf-state', class: `st st-${d.state}` }, d.state)),
    h('dt', {}, 'plan_hash'), h('dd', { class: 'mono' }, d.plan_hash)),
  h('h2', {}, t('confirm.items')), renderTable(items, { caption: t('confirm.items'), name: `draft-${planId}` })];
  if ((d.hold_reasons || []).length) {
    kids.push(h('p', { class: 'status error' }, t('confirm.held', { reasons: d.hold_reasons.join(', ') })));
    // 9046 (F-LIVE-1): each hold as a sentence, with where the database found it (the text in brackets of its check)
    const vr = d.validation_result || {};
    const where = (code) => {
      const v = Object.values(vr).find((x) => typeof x === 'string' && (x === `HOLD:${code}` || x.startsWith(`HOLD:${code} `)));
      const m = v && v.match(/\((.*)\)$/);
      return m ? m[1] : '';
    };
    kids.push(h('ul', { id: 'cf-holds', class: 'holds' }, d.hold_reasons.map((c) => h('li', {},
      i18n.has(`hold.${c}`) ? t(`hold.${c}`) : c, where(c) ? h('span', { class: 'mono' }, ` (${where(c)})`) : ''))));
  }
  if (d.reviewable_by_me && st && entry('bnx.cmd_review_statement_items')) kids.push(await reviewLines(d));
  const waiting = d.state === 'frozen';                                  // 9048: only this version may still be approved
  if (sealed === true && waiting) kids.push(h('p', { class: 'status ok' }, t('confirm.sealed_ok')));
  let ack = sealed !== false;
  if (sealed === false && waiting) {
    const cb = h('input', { type: 'checkbox', id: 'ack', onchange: (e) => { ack = e.target.checked; btn.disabled = !ack || !d.approvable_by_me; } });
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
      v: x.posted_ledger_version ?? '' }) : (x.state_meaning || x.state);
    banner.hidden = false;
    const sp = document.getElementById('cf-state');
    if (sp) { sp.className = `st st-${x.state}`; sp.textContent = x.state; }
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
    const sel = p.matches_journal_id ? h('span', { class: 'hint', 'data-seq': it.seq, 'data-orig': '' }, t('confirm.matched')) : h('select', { 'data-seq': it.seq, 'data-orig': orig, 'aria-label': t('review_lines.choice_for', { seq: it.seq }) },
      h('option', { value: '' }, '—'), choices.map((c) => h('option', { value: c.id, selected: c.id === orig }, c.label)));
    const cb = p.needs_review ? h('input', { type: 'checkbox', 'data-seq': it.seq, 'aria-label': t('review_lines.reviewed_for', { seq: it.seq }) }) : null;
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
  const kids = [];
  const fam = ['q_f1_balances', 'q_f2_transactions', 'q_f3_income_expense', 'q_f4_investments', 'q_f5_networth', 'q_f6_cards', 'q_f7_reconciliation',
    'q_cashflow_statement', 'q_r28_loan_position', 'q_evidence_trace'].map((n) => `bnx.${n}`).filter((n) => entry(n));
  kids.push(h('ul', { class: 'links' }, fam.map((n) => h('li', {}, h('a', { href: `#/task/${n}` }, t(`task.${n}`))))));
  if (entry('bnx.cmd_create_report_snapshot')) {
    let key = api.newKey();
    const f = h('form', { class: 'task-form inline' }, h('div', { class: 'field' }, h('label', { for: 'snap-asof' }, t('reports.as_of')),
      h('input', { id: 'snap-asof', name: 'as_of', type: 'date', value: today(), required: true })), h('button', { type: 'submit' }, t('reports.create')));
    f.addEventListener('submit', async (ev) => {
      ev.preventDefault();
      try {
        const r = await api.command('create_report_snapshot', { report_code: 'R-BAL', as_of: f.elements.as_of.value }, key);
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

// --------------------------------------------------------------------------------------------------------- menu / task
function menu() {
  const kids = S.menu.items.map((it) => {
    const tasks = it.tasks.filter((fn) => entry(fn));
    if (!tasks.length) return null;                                 // an item with nothing the caller may do is not shown
    return h('section', { 'aria-labelledby': `m-${it.id}`, 'data-item': it.id }, h('h2', { id: `m-${it.id}` }, t(`menu.${it.id}`)),
      h('ul', { class: 'links' }, [
        ...(it.id === 'accounts' && entry('bnx.cmd_create_account') ? [h('li', {}, h('a', { href: '#/setup', 'data-route': 'setup' }, t('setup.title')))] : []),
        ...tasks.map((fn) => h('li', {}, h('a', { href: `#/${DEDICATED[fn] || `task/${fn}`}`, 'data-task': fn }, t(`task.${fn}`))))]));
  });
  screen('menu.title', ...kids);
}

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
    try {
      const r = await api.call(e, body, key);
      if (e.kind === 'command') { key = api.newKey(); S.ledger = null; }   // R21 (ISS-035): a command may change the accounts
      status(t('task.done'), 'ok');
      out.replaceChildren(h('h2', { id: 'res-h' }, t('task.result')), renderResult(r, api.restName(e)));
    } catch (err) { fail(err); }
  });
  screen(`task.${fn}`, h('p', { class: 'hint' }, e.description), f, out);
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
    h('div', { class: 'field' }, h('label', { for: 'hp-j' }, t('field.journal_id')), h('input', { id: 'hp-j', name: 'journal_id', value: jid, required: true, autocomplete: 'off' })),
    tx0 ? h('p', { class: 'hint' }, `${tx0.transaction_date} · ${tx0.description} · ${totals([tx0])}`) : '',
    h('div', { class: 'field' }, h('label', { for: 'hp-l' }, t('handoff.recipient')), h('input', { id: 'hp-l', name: 'label', required: true, autocomplete: 'off' })),
    h('div', { class: 'field' }, h('label', { for: 'hp-c' }, t('handoff.code')),
      h('input', { id: 'hp-c', name: 'code', required: true, pattern: '^[A-Z0-9]{2,10}$', autocomplete: 'off', 'aria-describedby': 'hp-c-h' }),
      h('p', { id: 'hp-c-h', class: 'hint' }, t('handoff.code_hint'))),
    h('div', { class: 'field' }, h('label', { for: 'hp-n' }, t('field.note')), h('input', { id: 'hp-n', name: 'note', autocomplete: 'off', 'aria-describedby': 'hp-n-h' }),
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
      h('textarea', { id: 'hi-t', name: 'text', rows: 10, required: true, spellcheck: 'false', 'aria-describedby': 'hi-h' })),
    h('div', { class: 'field' }, h('label', { for: 'hi-a' }, t('handoff.account')),
      h('select', { id: 'hi-a', name: 'acc', 'aria-describedby': 'hi-a-h' }, h('option', { value: '' }, '—'),
        L.accounts.filter((a) => a.state === 'active').map((a) => h('option', { value: a.account_currency_id }, `${a.label} · ${a.currency}`))),
      h('p', { id: 'hi-a-h', class: 'hint' }, t('handoff.account_hint'))),
    h('fieldset', {}, h('legend', {}, t('handoff.direction')),
      ['incoming', 'outgoing'].map((k, i) => h('label', { class: 'radio' }, h('input', { type: 'radio', name: 'dir', value: k, checked: i === 0 }), t(`handoff.${k}`)))),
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
  const kids = [h('button', { type: 'button', onclick: async () => {
    try { await api.signOut(); } catch { /* the cookie may already be gone */ }
    await queue.clear();                                           // queued drafts never outlive the session
    S.me = null; status(t('settings.signed_out'), 'ok'); boot();
  } }, t('settings.signout'))];
  if (entry('bnx.q_config_status')) {
    try { kids.push(h('h2', {}, t('settings.config')), renderDetail(await api.query('config_status'), { name: 'config' })); } catch (e) { fail(e); }
  }
  const it = S.menu.items.find((x) => x.id === 'settings');
  const tasks = it.tasks.filter((fn) => entry(fn) && fn !== 'bnx.q_config_status');
  if (tasks.length) kids.push(h('ul', { class: 'links' }, tasks.map((fn) => h('li', {}, h('a', { href: `#/${DEDICATED[fn] || `task/${fn}`}` }, t(`task.${fn}`))))));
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
  const pick = (name, items, val, label) => items.map((x) => h('label', { class: 'check' }, h('input', { type: 'checkbox', name, value: val(x) }), h('span', {}, label(x))));
  const taxFs = grantable.includes('tax.read') ? [
    h('fieldset', { id: 'cs-taxpayers' }, h('legend', {}, t('consent.taxpayers')), h('p', { class: 'hint' }, t('consent.taxpayers_hint')),
      C.taxpayers.length ? pick('tp', C.taxpayers, (x) => x.party_id, (x) => x.display_name) : h('p', { class: 'hint' }, t('consent.no_taxpayers'))),
    h('fieldset', { id: 'cs-classes' }, h('legend', {}, t('consent.doc_classes')), h('p', { class: 'hint' }, t('consent.doc_classes_hint')),
      pick('dc', C.document_classes, (x) => x, (x) => x))] : [];
  const absent = requested.filter((x) => !d.consentable.includes(x));
  const surface = p.resource === d.resources.api ? 'api' : 'mcp';
  const f = h('form', { class: 'task-form', novalidate: true },
    h('p', { id: 'cs-who' }, t('consent.who', { client: d.client_name, host: t(`host.${d.host_profile || 'unknown'}`) })),
    h('p', { class: 'hint' }, t(`consent.surface_${surface}`)),
    h('fieldset', {}, h('legend', {}, t('consent.scopes')),
      grantable.map((x) => h('label', { class: 'check' }, h('input', { type: 'checkbox', name: 'scope', value: x, checked: READ_SCOPES.includes(x) }),
        h('span', {}, t(`scope.${x}`)))),
      absent.length ? h('p', { class: 'hint', id: 'cs-absent' }, t('consent.not_offered', { list: absent.map((x) => t(`scope.${x}`)).join('; ') })) : ''),
    h('fieldset', {}, h('legend', {}, t('consent.accounts')), h('p', { class: 'hint' }, t('consent.accounts_hint')),
      L.accounts.filter((a) => a.state === 'active').map((a) => h('label', { class: 'check' },
        h('input', { type: 'checkbox', name: 'ac', value: a.account_currency_id }), h('span', {}, `${a.label} · ${a.currency}`)))),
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
      h('select', { id: 'onb-kind', name: 'kind' }, ['history_onboarding', 'periodic_import'].map((k) => h('option', { value: k }, t(`onboarding.${k}`))))),
    h('div', { class: 'field' }, h('label', { for: 'onb-title' }, t('onboarding.job_title')),
      h('input', { id: 'onb-title', name: 'title', required: true, maxlength: 80 })),
    h('div', { class: 'field' }, h('label', { for: 'onb-start' }, t('onboarding.start_policy')),
      h('select', { id: 'onb-start', name: 'start' }, ['earliest_evidence', 'manual'].map((k) => h('option', { value: k }, t(`onboarding.${k}`))))),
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
    h('td', { 'data-label': t('onboarding.job_title') }, h('a', { href: `#/onboarding?job=${j.job_id}` }, j.title)),
    h('td', { 'data-label': t('onboarding.kind') }, t(`onboarding.${j.kind}`)),
    h('td', { 'data-label': t('field.state') }, h('span', { class: `st st-${j.state}` }, j.state)),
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
  const input = h('input', { type: 'file', id: 'upload-file', accept: '.pdf,.png,.jpg,.jpeg,.csv,.txt,.md,.eml,.ofx,.qfx,.xlsx' });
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
  const boxes = missing.map((a) => h('label', { class: 'check' }, h('input', { type: 'checkbox', value: a.account_currency_id }),
    ` ${a.label} · ${a.currency}`));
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
    h('td', { 'data-label': t('field.client') }, c.client_name, h('br'), h('span', { class: 'hint' }, t(`host.${c.host_profile || 'unknown'}`))),
    h('td', { 'data-label': t('field.scopes') }, c.scopes.join(', ')),
    h('td', { 'data-label': t('consent.accounts') }, c.account_currency_ids.map((x) => names.get(x) || t('connections.hidden_account')).join('; ')),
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
  nav();
  status('');
  if (!S.me) return login();
  const [path, qs] = (location.hash.slice(2) || 'home').split('?');
  const params = new URLSearchParams(qs || '');
  const [r, arg] = path.split('/');
  try {
    if (r === 'add') return await add();
    if (r === 'activity') return await activity(params);
    if (r === 'tx') return await tx(arg);
    if (r === 'review') return await review();
    if (r === 'confirm') return await confirm(arg, params);
    if (r === 'reports') return await reports();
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
    return await home();
  } catch (e) { fail(e); }
}

async function boot() {
  S.me = null; S.ledger = null;
  try { S.cfg = await api.config(); } catch { S.cfg = null; }
  try {
    S.me = await api.query('whoami');
    S.tier = TIER[S.me.role] || 0;
    const c = await api.catalog();
    S.cat = new Map(c.entries.map((e) => [e.core_function, e]));
    S.menu = S.menu || await (await fetch('/app/menu.json', { cache: 'no-cache' })).json();
    flushQueue();
  } catch (e) {
    S.me = null;
    if (e.code !== 'UNAUTHENTICATED') status(e.code === 'NETWORK' ? t('app.offline') : i18n.errorText(e), 'error');
  }
  render();
}

// offline drafts (queue.js): sent again whenever the browser is back online and someone is signed in
async function flushQueue() {
  if (!S.me || !(await queue.count())) return;
  const r = await queue.replay((name, body, key) => api.command(name, body, key));
  if (r.sent.length || r.refused.length) status(t('queue.sent', { n: r.sent.length, refused: r.refused.length }), r.refused.length ? 'error' : 'ok');
  else if (r.left) status(t('queue.queued', { n: r.left }), 'ok');
}
window.addEventListener('online', () => { flushQueue(); });
window.addEventListener('hashchange', () => { S.navigated = true; render(); });
// the skip link moves focus to the content without touching the hash (the hash is the router)
document.querySelector('.skip').addEventListener('click', (e) => { e.preventDefault(); main().focus(); });
window.addEventListener('online', () => document.body.classList.remove('offline'));
window.addEventListener('offline', () => document.body.classList.add('offline'));
await i18n.load();
if (!navigator.onLine) document.body.classList.add('offline');
if ('serviceWorker' in navigator) navigator.serviceWorker.register('/app/sw.js', { scope: '/app/' }).catch(() => {});
boot();
