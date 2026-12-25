// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// The full account number (BR-ACC-13). Every screen shows the last four characters. One more step, by the Owner only and with a
// connection only, asks the server for the whole number of one account; the server records the opening. The number is in the text of
// one element and nowhere else in the page: it is covered again after a minute, by the button, when the screen changes and when the
// app goes to the background, and only one is open at a time. It is never kept on the device (api.command keeps no answer).
import * as api from './api.js';
import { h } from './render.js';
import { icon } from './icons.js';
import { S, t, dat, read, status, fail, entry, offlineNow, DEDICATED } from './shell.js';
import { last4, kindName } from './parts.js';

export const FULL_FOR = 60000;
const mayOpen = () => !!(S.me && S.me.role === 'owner' && entry('bnx.cmd_reveal_account_number') && !offlineNow());
let cover = null;                                                             // covers the number that is open, if there is one
export const coverNumber = () => { if (cover) cover(); };
for (const [on, ev] of [[window, 'hashchange'], [window, 'pagehide']]) on.addEventListener(ev, coverNumber);
document.addEventListener('visibilitychange', () => { if (document.hidden) coverNumber(); });

// the last four with the button that opens the whole number; opened() is called once the number stood on the screen
function covered(four, ask, name, opened = () => {}) {
  const masked = `•••• ${four}`, no = h('span', { class: 'acct-no data', role: 'status' }, masked);
  const b = h('button', { type: 'button', class: 'reveal', 'aria-pressed': 'false' });
  const label = (on) => { b.replaceChildren(icon(on ? 'eye_off' : 'eye'), h('span', {}, t(on ? 'number.hide' : 'number.show')), h('span', { class: 'sr' }, ' ', dat(name))); b.setAttribute('aria-pressed', on ? 'true' : 'false'); };
  let timer = null;
  const close = () => { clearTimeout(timer); timer = null; no.textContent = masked; label(false); if (cover === close) cover = null; };
  b.addEventListener('click', async () => {
    if (timer) return close();
    const turn = S.turn; b.disabled = true;
    try {
      const r = await api.command('reveal_account_number', ask);
      if (turn !== S.turn || !no.isConnected || document.hidden) return undefined;       // the screen was left meanwhile: never shown
      coverNumber(); cover = close; no.textContent = r.account_number; label(true); timer = setTimeout(close, FULL_FOR); opened();
    } catch (e) { fail(e); } finally { b.disabled = false; }
    return undefined;
  });
  label(false);
  return h('span', { class: 'no' }, no, b);
}

// the numbers of the Owner's accounts (last four and state only), or none for anybody else and without a connection
export const numbers = () => (mayOpen() && entry('bnx.q_account_numbers') ? read('account_numbers').then((r) => r.numbers, () => []) : Promise.resolve([]));

// the number line of the account screen, with the earlier numbers of the account below it
export function numberLine(a, list) {
  if (!a.reference_display) return t('acct.no_number');
  const mine = list.filter((n) => n.account_id === a.account_id), four = last4(a.reference_display);
  // after a new last four was recorded for the account, the stored number is an earlier one until the new number is approved
  const now = mine.find((n) => n.state === 'current' && n.last4 === four), old = mine.filter((n) => n !== now && n.state !== 'proposed');
  return [now ? covered(four, { account_id: a.account_id }, a.label) : h('span', { class: 'data' }, `•••• ${four}`),
    mine.some((n) => n.state === 'proposed') ? h('a', { class: 'lk', href: '#/review', id: 'acct-number-waits' }, t('number.waits')) : '',
    old.length ? h('details', { class: 'plain', id: 'acct-number-old' }, h('summary', {}, t('number.earlier', { n: old.length })),
      old.map((n) => h('p', {}, covered(n.last4, { number_id: n.number_id }, a.label), n.closed_at ? h('small', { class: 'soft' }, t('number.until', { date: String(n.closed_at).slice(0, 10) })) : ''))) : ''];
}

// Review: a number the AI read from a statement. The Owner opens it, compares it with the statement and approves or rejects it; the
// server refuses an approval before the number was opened, and the button says so by staying off
export function numberCard(n, redraw) {
  const id = `an-${n.number_id.slice(0, 8)}`, key = api.newKey();
  const send = async (action) => {
    try { await api.command('decide_account_number', { number_id: n.number_id, action }, action === 'approve' ? key : undefined); status(t(action === 'approve' ? 'number.approved' : 'number.rejected'), 'ok'); redraw(); } catch (e) { fail(e); }
  };
  const ok = h('button', { type: 'button', class: 'primary', disabled: !n.opened, 'aria-describedby': `${id}-how`, onclick: () => send('approve') }, t('number.approve'));
  return h('div', { class: 'task-form proposal', id, 'data-number': n.number_id },
    h('p', {}, h('strong', {}, n.institution ? [dat(n.institution), ', '] : '', dat(n.label), ' ', h('small', {}, kindName(n.kind)))),
    h('p', { class: 'number' }, covered(n.last4, { number_id: n.number_id }, n.label, () => { ok.disabled = false; })),
    h('p', { class: 'hint', id: `${id}-how` }, t('number.compare', { date: n.statement_date }), n.replaces ? ` ${t('number.replaces')}` : ''),
    h('p', { class: 'toolbar' }, ok, h('button', { type: 'button', onclick: () => send('reject') }, t('number.reject'))));
}
export async function numberReview(redraw) {
  const l = (await numbers()).filter((n) => n.state === 'proposed');
  return l.length ? [h('h2', {}, t('number.review')), ...l.map((n) => numberCard(n, redraw))] : [];
}

Object.assign(DEDICATED, { 'bnx.q_account_numbers': 'accounts', 'bnx.cmd_reveal_account_number': 'accounts', 'bnx.cmd_decide_account_number': 'review', 'bnx.cmd_submit_account_number': 'review' });
