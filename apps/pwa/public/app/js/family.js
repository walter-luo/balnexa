// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Family members and the AI link of each person (BR V2.3 CR-FAM: BR-0.3, BR-MEM-1, 3, 7 and 8). The Owner defines members, sees the
// family and any one person, and sets one AI for the household or one per Google account; a member has the same screens for what is in
// their own name. What a person may see is decided in the database; these screens only show what it answered. Nothing here is kept on
// the device: every reading is live.
import * as api from './api.js';
import * as i18n from './i18n.js';
import { h } from './render.js';
import { icon } from './icons.js';
import { S, t, tn, dat, today, read, again, go, goFrom, status, fail, ask, keep, AI, aiHost, mayAi, DEDICATED, taskLinks, entry, register, screen, setKeys, body } from './shell.js';
import { part, sec, table, row, facts, tag, link, empty, figCur, fig, kindName, KIND_ORDER, each, ledger } from './parts.js';

const owner = () => S.me && S.me.role === 'owner';
const hostName = (k) => (AI[k] ? AI[k][0] : t('family.ai.other'));
const field = (id, label, input, hint) => h('div', { class: 'field' }, h('label', { for: id }, t(label)), input, hint ? h('p', { class: 'hint' }, t(hint)) : '');
const pick = (id, df, name, list, now) => h('select', { id, name, 'data-field': df }, list.map(([v, text, data]) => h('option', { value: v, selected: v === now, class: data ? 'data' : null }, text)));
const TYPES = ['standard', 'international'], typeList = () => TYPES.map((x) => [x, t(`family.type.${x}`)]);
const hosts = () => Object.entries(AI).map(([k, [name]]) => [k, name]);
const button = (id, text, run, attrs = {}) => h('button', { type: 'button', id, onclick: run, ...attrs }, text);
// a command of these screens: its message, and what is drawn after it; a refusal is shown in words
async function send(cmd, args, key, done) {
  try { const r = await api.command(cmd, args, key); await done(r); } catch (e) { fail(e); }
}
// how a member stands: signed in, waiting for the first sign-in, too late for it, or suspended
const stateOf = (m) => (m.state === 'suspended' ? tag('bad', t('family.state.suspended')) : m.state !== 'invited' ? tag('ok', t('family.state.active'))
  : m.invite_state === 'open' ? tag('gold', t('family.state.waiting', { d: String(m.expires_at).slice(0, 10) })) : tag('off', t('family.state.expired')));
// totals per currency as figures: Canadian dollars first, nothing converted
const amounts = (tot) => each(Object.fromEntries(Object.entries(tot || {}).map(([c, v]) => [c, { v }])), 'v');
const RC = 'CAD';                                                              // one figure for all accounts, at the recorded rates of the day

// ---------------------------------------------------------------------------------------------------------------- the family
export function family() {
  screen('family.title',
    entry('bnx.q_members') ? membersPart() : '',
    personPart(),
    aiPart(),
    owner() ? sidesPart() : entry('bnx.cmd_open_unresolved') ? sec('transfer', t('family.sides'), h('p', {}, link('family-transfer', t('family.transfer'), { id: 'fam-transfer' }))) : '',
    entry('bnx.cmd_set_ai_setup') ? setupPart() : '',
    accessPart());
}
function membersPart() {
  return part('person', t('family.members'), () => read('members'), (r) => {
    setKeys([[t('family.members'), String(r.members.length), '', 'fam-count']]);
    return [table([
      { name: t('family.name'), cell: (m) => h('span', { class: 'nm' }, icon('person'), h('a', { href: `#/member/${m.member_id}`, class: 'who', 'data-member': m.member_id }, dat(m.display_name),
        h('small', { class: 'm1' }, t(`family.type.${m.account_type}`)), h('small', { class: 'm1' }, dat(m.gmail || '')))) },
      { name: t('family.type'), cls: 'o1', cell: (m) => t(`family.type.${m.account_type}`) },
      { name: t('family.gmail'), cls: 'o1', cell: (m) => (m.gmail ? dat(m.gmail) : h('span', { class: 'soft' }, t('family.gmail.none'))) },
      { name: t('family.ai'), cls: 'o2', cell: (m) => (m.connections ? t('family.ai.linked', { host: hostName(m.ai_host || 'claude') }) : h('span', { class: 'soft' }, t('family.ai.not_linked'))) },
      { name: t('family.accounts'), cls: 'num o2', cell: (m) => String(m.accounts_held) },
      { name: t('field.state'), cell: stateOf }], r.members, { id: 'family-rows', name: t('family.members'), open: (m) => `member/${m.member_id}` }),
    r.persons.length ? h('p', { class: 'hint' }, t('family.not_members'), ' ', r.persons.map((p, i) => [i ? ', ' : '', dat(p.display_name)])) : '',
    h('p', {}, h('a', { class: 'btn primary', id: 'fam-add', href: '#/member/new' }, icon('person'), h('span', {}, t('family.add'))))];
  });
}
// the persons with their part of the money; a member sees one line, their own
function personPart() {
  if (!entry('bnx.q_person_view')) return '';
  if (!owner()) return part('accounts', t('family.view'), () => read('person_view', { as_of: today() }), (r) => (r.person ? [row(`person/${r.person.party_id}`, 'person', dat(r.person.display_name), t('family.view.own'), amounts(r.totals_by_currency).map(([c, v]) => h('span', { class: 'sum1' }, figCur(v, c))))] : empty(t('family.view.nobody'))));
  return part('accounts', t('family.view'), () => read('members'), (r) => [h('p', { class: 'hint' }, t('family.view.about')),
    [...r.members.filter((m) => m.party_id).map((m) => [m.party_id, m.display_name]), ...r.persons.map((p) => [p.party_id, p.display_name])].map(([id, name]) => row(`person/${id}`, 'person', dat(name), t('family.view.one'), '', { data: { 'data-person': id } }))]);
}
function aiPart() {
  if (!entry('bnx.q_my_ai')) return '';
  return part('spark', t('family.ai.mine'), () => read('my_ai'), (r) => (r.may_connect
    ? [row('my-ai', 'link', hostName(r.ai_host || 'claude'), r.connections.length ? t('family.ai.count', { n: r.connections.length }) : t('family.ai.none'), '', { id: 'fam-my-ai' })]
    : empty(t(S.me.role === 'viewer' ? 'family.ai.viewer' : 'family.ai.one_member'))));
}
// money that went from one member to another and stands on both sides as unresolved: one tap joins the two sides
function sidesPart() {
  return part('transfer', t('family.sides'), async () => { const r = await read('transfer_sides'); return r.pairs.length ? r : null; }, (r) => [h('p', { class: 'hint' }, t('family.sides.about', { n: r.days })),
    r.pairs.map((p) => h('div', { class: 'r', 'data-pair': p.out.clearing_item_id }, icon('transfer'), h('span', { class: 'name' }, h('b', {}, `${p.out.date} `, dat(p.out.description || '')), h('small', {}, `${p.in.date} `, dat(p.in.description || ''))),
      h('span', { class: 'num' }, figCur(p.amount, p.currency)),
      button(null, t('family.sides.match'), () => send('match_transfer_sides', { out_clearing_item_id: p.out.clearing_item_id, in_clearing_item_id: p.in.clearing_item_id }, undefined,
        () => { status(t('family.sides.done'), 'ok'); again('family', family); }))))]);
}
// a member's own side of a transfer with a family member: whose account the other side is on is not asked and not told (BR-MEM-1); it
// waits as unresolved until the other side is there and the Owner has matched the two
export function transfer() {
  let key = api.newKey();
  screen('family.transfer', part('transfer', t('family.transfer'), () => ledger(true), (L) => {
    const accs = L.accounts.filter((a) => a.can_post); if (!accs.length) return empty(t('family.view.none'));
    const f = h('form', { class: 'task-form', id: 't-form', novalidate: true }, h('p', { class: 'hint' }, t('family.transfer.about')),
      h('fieldset', {}, h('legend', {}, t('family.transfer.way')), ['out', 'in'].map((v, i) => h('label', { class: 'radio' }, h('input', { type: 'radio', name: 'way', value: v, checked: i === 0, 'data-field': 'ui.entry_type' }), t(`family.transfer.${v}`)))),
      field('t-acc', 'add.account', pick('t-acc', 'cmd_open_unresolved.account_currency_id', 'acc', accs.map((a) => [a.account_currency_id, `${a.label} · ${a.currency}`, true]))),
      field('t-amt', 'add.amount', h('input', { id: 't-amt', name: 'amount', inputmode: 'decimal', autocomplete: 'off', required: true, 'data-field': 'cmd_open_unresolved.amount', 'data-unsigned': '1' })),
      field('t-date', 'add.date', h('input', { id: 't-date', name: 'date', type: 'date', required: true, value: today(), 'data-field': 'cmd_open_unresolved.transaction_date' })),
      field('t-desc', 'add.description', h('input', { id: 't-desc', name: 'desc', required: true, autocomplete: 'off', 'data-field': 'cmd_open_unresolved.description' })), h('button', { type: 'submit', class: 'primary' }, t('family.save')));
    f.addEventListener('input', () => { key = api.newKey(); });
    f.addEventListener('submit', (ev) => {
      ev.preventDefault();
      if (!f.checkValidity()) { f.reportValidity(); return; }
      const el = f.elements, amt = el.amount.value.trim(), args = { kind: 'transfer_in_transit', family_transfer: true, account_currency_id: el.acc.value, amount: el.way.value === 'out' ? `-${amt}` : amt, transaction_date: el.date.value, description: el.desc.value.trim() };
      send('open_unresolved', args, key, () => { S.flash = [t('family.transfer.done'), 'ok']; goFrom('family-transfer', 'family'); });
    });
    return f;
  }));
}
// one AI per Google account, or one AI for the household (Owner 2026-12-25)
function setupPart() {
  return part('link', t('family.setup'), () => read('my_ai'), (r) => {
    const change = async (v) => {
      if (v === 'one_ai' && !(await ask('one_ai'))) return again('family', family);
      return send('set_ai_setup', { ai_setup: v }, undefined, (x) => { S.me.ai_setup = v; status(x.connections_ended ? t('family.setup.ended', { n: x.connections_ended }) : t('family.setup.saved'), 'ok'); again('family', family); });
    };
    return h('fieldset', { id: 'fam-setup' }, h('legend', { class: 'sr' }, t('family.setup')), ['per_person', 'one_ai'].map((v) => h('div', {}, h('label', { class: 'radio' },
      h('input', { type: 'radio', name: 'setup', value: v, checked: v === r.ai_setup, 'data-field': 'cmd_set_ai_setup.ai_setup', onchange: () => change(v) }), h('span', {}, t(`family.setup.${v}`))), h('p', { class: 'hint' }, t(`family.setup.${v}.about`)))));
  });
}
function accessPart() {
  const own = [...(entry('bnx.q_ai_connections') && mayAi() ? ['bnx.q_ai_connections'] : []), ...[...(owner() ? ['bnx.cmd_set_grant'] : []), 'bnx.q_notifications', 'bnx.cmd_revoke_session'].filter((f) => entry(f))];
  return own.length ? sec('shield', t('family.access'), h('ul', { class: 'links' }, taskLinks(own))) : '';
}

// ------------------------------------------------------------------------------------------------------------- one member
export function member(id) {
  if (!entry('bnx.q_members')) { screen('family.title', empty(t('error.FORBIDDEN_ROLE'))); return; }
  if (id === 'new') { screen('family.add', part('person', t('family.add'), () => read('members'), addForm)); return; }
  screen('family.member', part('person', t('family.member'), () => read('members'), (r) => {
    const m = r.members.find((x) => x.member_id === id);
    return m ? memberCard(m) : empty(t('error.NOT_AVAILABLE'));
  }));
}
// name, account type, Gmail address, AI: the four things a member is defined by (BR-MEM-3). A person who already holds accounts is
// chosen from the list, so that no second person of the same name is made
function addForm(r) {
  let key = api.newKey();
  const who = pick('m-who', 'cmd_define_member.party_id', 'who', [['', t('family.person.new')], ...r.persons.map((p) => [p.party_id, p.display_name, true])], '');
  const nameBox = field('m-name', 'family.name', h('input', { id: 'm-name', name: 'name', required: true, maxlength: 80, autocomplete: 'off', 'data-field': 'cmd_define_member.display_name' }));
  const f = h('form', { class: 'task-form', id: 'm-form', novalidate: true },
    r.persons.length ? field('m-who', 'family.person', who, 'family.person.hint') : '', nameBox,
    field('m-type', 'family.type', pick('m-type', 'cmd_define_member.account_type', 'type', typeList(), 'standard'), 'family.type.hint'),
    field('m-gmail', 'family.gmail', h('input', { id: 'm-gmail', name: 'gmail', type: 'email', required: true, autocomplete: 'off', inputmode: 'email', 'data-field': 'cmd_define_member.gmail' }), 'family.gmail.hint'),
    S.me.ai_setup === 'one_ai' ? h('p', { class: 'hint' }, t('family.ai.one_new')) : [field('m-ai', 'family.ai', pick('m-ai', 'cmd_define_member.ai_host', 'ai', hosts(), 'claude')),
      field('m-note', 'family.ai.note', h('input', { id: 'm-note', name: 'note', maxlength: 120, autocomplete: 'off', 'data-field': 'cmd_define_member.ai_note' }), 'family.ai.note.hint')],
    h('p', { class: 'hint' }, t('family.add.after')), h('button', { type: 'submit', class: 'primary' }, t('family.add')));
  const el = f.elements;
  who.addEventListener('change', () => { const p = r.persons.find((x) => x.party_id === who.value); el.name.value = p ? p.display_name : ''; nameBox.hidden = !!p; });
  f.addEventListener('input', () => { key = api.newKey(); });
  f.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (!f.checkValidity()) { f.reportValidity(); return; }
    const args = { display_name: el.name.value.trim(), account_type: el.type.value, gmail: el.gmail.value.trim().toLowerCase(), ai_host: el.ai ? el.ai.value : 'claude' };
    if (el.note && el.note.value.trim()) args.ai_note = el.note.value.trim();
    if (who.value) args.party_id = who.value;
    const done = (x) => { S.flash = [t('family.added', { d: String(x.expires_at).slice(0, 10) }), 'ok']; goFrom('member', `member/${x.member_id}`); };
    try { done(await api.command('define_member', args, key)); } catch (e) {
      if (!e || e.code !== 'PERSON_EXISTS' || !(await ask('same_name'))) return fail(e);
      await send('define_member', { ...args, new_person: true }, api.newKey(), done);
    }
    return undefined;
  });
  return f;
}
function memberCard(m) {
  const redo = () => again('member', member, m.member_id), self = m.role === 'owner';
  setKeys([[t('family.accounts'), String(m.accounts_held), '', 'm-held']]);
  const f = h('form', { class: 'task-form', id: 'm-edit', novalidate: true },
    field('e-name', 'family.name', h('input', { id: 'e-name', name: 'name', required: true, maxlength: 80, value: m.display_name, autocomplete: 'off', 'data-field': 'cmd_change_member.display_name' })),
    field('e-type', 'family.type', pick('e-type', 'cmd_change_member.account_type', 'type', typeList(), m.account_type), 'family.type.hint'),
    h('button', { type: 'submit' }, t('family.save')));
  f.addEventListener('submit', (ev) => {
    ev.preventDefault();
    if (!f.checkValidity()) { f.reportValidity(); return; }
    const el = f.elements, args = { member_id: m.member_id };
    if (el.name.value.trim() !== m.display_name) args.display_name = el.name.value.trim();
    if (el.type.value !== m.account_type) args.account_type = el.type.value;
    if (Object.keys(args).length === 1) { status(t('family.nothing'), 'ok'); return; }
    send('change_member', args, undefined, (r) => { status(r.accounts_outside ? t('family.saved_outside', { n: r.accounts_outside }) : t('family.saved'), 'ok'); redo(); });
  });
  const waiting = m.state === 'invited';
  // a wrong address is put right here; a cancelled entry ends, and the person can be added again from the list of persons
  const again14 = h('form', { class: 'task-form', id: 'm-invite', novalidate: true }, field('i-gmail', 'family.gmail', h('input', { id: 'i-gmail', name: 'gmail', type: 'email', inputmode: 'email', required: true, autocomplete: 'off', value: m.gmail || '', 'data-field': 'cmd_member_invite.gmail' })),
    h('div', { class: 'row' }, h('button', { type: 'submit', id: 'm-renew' }, t('family.renew')), button('m-cancel', t('family.cancel'), () => send('member_invite', { member_id: m.member_id, action: 'cancel' }, undefined, () => { S.flash = [t('family.cancelled'), 'ok']; goFrom('member', 'family'); }))));
  again14.addEventListener('submit', (ev) => {
    ev.preventDefault();
    if (!again14.checkValidity()) { again14.reportValidity(); return; }
    const g = again14.elements.gmail.value.trim().toLowerCase();
    send('member_invite', { member_id: m.member_id, action: 'renew', ...(g !== m.gmail ? { gmail: g } : {}) }, undefined, (r) => { status(t('family.renewed', { d: String(r.expires_at).slice(0, 10) }), 'ok'); redo(); });
  });
  const state = async (to) => { if (to === 'suspended' && !(await ask('suspend'))) return; await send('set_member_state', { member_id: m.member_id, state: to }, undefined, () => { status(t(`family.now.${to}`), 'ok'); redo(); }); };
  return [facts([[t('field.state'), stateOf(m)], [t('family.gmail'), m.gmail ? dat(m.gmail) : t('family.gmail.none')], [t('family.ai'), m.connections ? t('family.ai.linked', { host: hostName(m.ai_host || 'claude') }) : t('family.ai.not_linked')],
    m.ai_note ? [t('family.ai.note'), dat(m.ai_note)] : null, [t('family.last'), m.last_sign_in ? i18n.fmtTime(m.last_sign_in) : t('family.never')]]),
  m.party_id ? h('p', {}, link(`person/${m.party_id}`, t('family.view.open'))) : '', f,
  self ? '' : waiting ? again14 : h('div', { class: 'row', id: 'm-acts' }, m.state === 'suspended' ? button('m-back', t('family.reactivate'), () => state('active')) : button('m-stop', t('family.suspend'), () => state('suspended')))];
}

// -------------------------------------------------------------------------------------------------------- the individual view
// One person's accounts and the part of each balance that is theirs (BR-MEM-8). A joint account counts by its recorded share; one
// without a recorded share stands apart and is not counted. The Owner switches between the family and the persons.
export async function person(id) {
  if (!entry('bnx.q_person_view')) { screen('family.title', empty(t('error.NOT_AVAILABLE'))); return; }
  const box = part('accounts', t('family.view.accounts'), () => read('person_view', { ...(id ? { party_id: id } : {}), as_of: today(), reporting_currency: RC }), (r) => personCard(r));
  screen('family.view', owner() ? h('div', { id: 'who-bar' }) : '', box);
  if (!owner()) return;
  let r; try { r = await read('members'); } catch { return; }
  const all = [...r.members.filter((m) => m.party_id).map((m) => [m.party_id, m.display_name, true]), ...r.persons.map((p) => [p.party_id, p.display_name, true])];
  const s = pick('who', 'q_person_view.party_id', 'who', [['', t('family.view.family')], ...all], id || all[0]?.[0]);
  s.addEventListener('change', () => go(s.value ? `person/${s.value}` : 'accounts'));
  document.getElementById('who-bar')?.replaceChildren(field('who', 'family.view.who', s));
}
function personCard(r) {
  if (!r.person) return empty(t('family.view.nobody'));
  const tot = amounts(r.totals_by_currency), rows = [];
  setKeys([...(r.total_reporting ? [[t('family.view.total', { c: RC }), figCur(r.total_reporting, RC), '', 'pv-total']] : tot.slice(0, 1).map(([c, v]) => [t('family.view.part', { c }), figCur(v, c), '', 'pv-total'])),
    ...(r.family && r.family.total_reporting ? [[t('family.view.family_total'), figCur(r.family.total_reporting, RC), '', 'pv-family']] : [])]);
  for (const k of KIND_ORDER) { const l = r.accounts.filter((a) => a.account_kind === k); if (l.length) rows.push({ group: `${kindName(k)} (${l.length})` }, ...l); }
  const name = (a) => h('span', { class: 'nm' }, icon(a.account_kind), h('a', { href: `#/account/${a.account_currency_id}`, class: 'who', 'data-ac': a.account_currency_id }, dat(a.account_label), h('small', {}, a.institution ? dat(a.institution) : kindName(a.account_kind)),
    a.joint ? h('small', { class: 'm1' }, t('family.view.joint', { p: Number(a.share) })) : ''));
  return [h('p', {}, dat(r.person.display_name)),
    rows.length ? table([{ name: t('add.account'), cell: name }, { name: t('acct.balance'), cls: 'num o1', cell: (a) => figCur(a.balance, a.currency) },
      { name: t('family.view.share'), cls: 'num o1', cell: (a) => `${Number(a.share)} %` }, { name: t('family.view.counted'), cls: 'num', cell: (a) => h('b', {}, figCur(a.counted, a.currency)) }], rows,
    { id: 'pv-rows', name: t('family.view.accounts'), open: (a) => `account/${a.account_currency_id}` }) : empty(t('family.view.none')),
    tot.length ? facts(tot.map(([c, v]) => [t('family.view.part', { c }), figCur(v, c)])) : '',
    r.accounts_without_share.length ? [h('h3', {}, t('family.view.apart')), h('p', { class: 'hint' }, t('family.view.apart.about')), h('div', { id: 'pv-apart' }, r.accounts_without_share.map((a) => row(`account/${a.account_currency_id}`, a.account_kind, dat(a.account_label), a.institution ? dat(a.institution) : '', figCur(a.balance, a.currency))))] : '',
    (r.warnings || []).some((w) => /^FX_/.test(w)) ? h('p', { class: 'note' }, t('family.view.no_rate', { c: RC })) : '', (r.warnings || []).includes('PARTIAL_SCOPE') ? h('p', { class: 'note' }, t('family.view.partial')) : '',
    r.family ? [h('h3', {}, t('family.view.family')), facts(amounts(r.family.totals_by_currency).map(([c, v]) => [c, fig(v, c)]))] : ''];
}

// ----------------------------------------------------------------------------------------------------------------- my AI link
// The choice belongs to the sign-in, not to the device, so two phones under two Google accounts can use two AI accounts (BR-MEM-7).
export function myAi() {
  screen('family.ai.mine', part('spark', t('family.ai.mine'), () => read('my_ai'), (r) => {
    if (!r.may_connect) return empty(t(S.me.role === 'viewer' ? 'family.ai.viewer' : 'family.ai.one_member'));
    const now = r.ai_host || aiHost(), url = `${location.origin}/mcp`;
    const save = (args) => send('set_my_ai', { ai_host: now, ...args }, undefined, (x) => { S.me.ai_host = x.ai_host; keep('ai', x.ai_host); status(t('settings.ai.now', { host: hostName(x.ai_host) }), 'ok'); again('my-ai', myAi); });
    const note = h('form', { class: 'task-form', id: 'ai-note-form', novalidate: true }, field('ai-note', 'family.ai.note', h('input', { id: 'ai-note', name: 'note', maxlength: 120, autocomplete: 'off', value: r.ai_note || '', 'data-field': 'cmd_set_my_ai.ai_note' }), 'family.ai.note.hint'), h('button', { type: 'submit' }, t('family.save')));
    note.addEventListener('submit', (ev) => { ev.preventDefault(); if (note.checkValidity()) save({ ai_note: note.elements.note.value.trim() }); else note.reportValidity(); });
    return [h('p', { class: 'hint' }, tn('family.ai.about', { name: dat(r.display_name) })),
      h('fieldset', { id: 'my-host' }, h('legend', {}, t('family.ai.choose')), hosts().map(([k, name]) => h('label', { class: 'radio' }, h('input', { type: 'radio', name: 'host', value: k, checked: k === now, 'data-field': 'cmd_set_my_ai.ai_host', onchange: () => save({ ai_host: k }) }), name))), note,
      h('h3', {}, t('family.ai.connect')), h('ol', { class: 'steps' }, [1, 2, 3].map((n) => h('li', {}, t(`family.ai.step${n}`, { host: hostName(now) })))),
      h('p', {}, t('family.ai.address'), ' ', h('code', { class: 'data', id: 'mcp-url' }, url)),
      button('mcp-copy', t('family.ai.copy'), async (e) => { const b = e.currentTarget; try { await navigator.clipboard.writeText(url); b.textContent = t('ai.copied'); } catch { getSelection().selectAllChildren(document.getElementById('mcp-url')); } }),
      h('h3', {}, t('family.ai.connections')), r.connections.length ? r.connections.map((c) => h('div', { class: 'r', 'data-connection': c.connection_id }, icon('link'), h('span', { class: 'name' }, h('b', {}, dat(c.client_name)),
        h('small', {}, t('family.ai.since', { d: i18n.fmtTime(c.approved_at), n: c.accounts })), h('small', {}, c.last_used_at ? t('family.ai.used', { d: i18n.fmtTime(c.last_used_at) }) : t('family.ai.unused'))),
      h('span', { class: 'num' }, link('connections', t('family.ai.manage'))))) : empty(t('family.ai.none')),
      r.connections.some((c) => c.ai_host !== now && AI[c.ai_host]) ? h('p', { class: 'note' }, t('family.ai.differs', { host: hostName(now) })) : ''];
  }));
}

// a member reads once on each device that the Owner sees what they enter (BR-0.3)
function notice() {
  if (!S.me || owner() || S.me.role === 'viewer' || keep(`seen.${S.me.member_id}`)) return '';
  const el = h('div', { class: 'note', id: 'fam-notice', role: 'status' }, h('p', {}, t('family.notice')), button('fam-notice-ok', t('family.notice.ok'), () => { keep(`seen.${S.me.member_id}`, 1); el.remove(); }));
  return el;
}

Object.assign(DEDICATED, { 'bnx.q_members': 'family', 'bnx.cmd_change_member': 'family', 'bnx.cmd_member_invite': 'family', 'bnx.cmd_set_member_state': 'family', 'bnx.cmd_set_ai_setup': 'family', 'bnx.q_transfer_sides': 'family',
  'bnx.cmd_match_transfer_sides': 'family', 'bnx.cmd_define_member': 'member/new', 'bnx.q_person_view': 'person', 'bnx.q_my_ai': 'my-ai', 'bnx.cmd_set_my_ai': 'my-ai' });
register({ id: 'family', routes: { family, member, person, 'my-ai': myAi, 'family-transfer': transfer }, notice });
