// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// The property and loans screens (BR-AST-1..3; AT-BR-S50 loans, AT-BR-S51 property) in Chromium against the real Worker and a real
// PostgreSQL database, on a made-up household (property_seed.mjs). Synthetic data only. Dates that follow the clock are read from the
// same query the screen uses, never written down here.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { chromium } from 'playwright';
import { start, context, ROOT } from './harness.mjs';
import { seedProperty } from './property_seed.mjs';

let S, B, owner, viewer, I;
const contexts = [];
const page = async (cookie, opts) => {
  const ctx = await context(B, S.base, cookie, opts); contexts.push(ctx);
  const p = await ctx.newPage(); p.errors = [];
  p.on('pageerror', (e) => p.errors.push(String(e)));
  p.on('console', (m) => { if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) p.errors.push(m.text()); });
  return p;
};
const open = async (p, route) => {
  await p.goto('about:blank'); await p.goto(`${S.base}/app/#/${route}`);
  await p.waitForFunction(() => document.querySelector('main h1') && !document.querySelector('main .hint')?.textContent.includes('Loading'));
  await p.waitForLoadState('networkidle'); await old(p);
};
const lang = async (p, l) => { await p.goto(`${S.base}/app/`); await p.waitForSelector('main h1'); await p.evaluate((x) => localStorage.setItem('bnx.lang', x), l); };
const text = async (p, sel) => (await p.innerText(sel)).replace(/\s+/g, ' ').trim();
const cells = (p, sel) => p.$$eval(`${sel} tbody tr`, (l) => l.map((r) => [...r.cells].map((c) => c.innerText.replace(/\s+/g, ' ').trim())));
const group = (v) => { const [a, b] = v.replace('-', '').split('.'); return `${v.startsWith('-') ? '−' : ''}${a.replace(/\B(?=(\d{3})+$)/g, ',')}${b ? `.${b}` : ''}`; };
const status = (p, re) => p.waitForFunction((s) => new RegExp(s).test(document.querySelector('#status').textContent), re.source);
// the message comes before the screen is drawn again: wait for the new screen
const saved = async (p) => { await status(p, /Saved/); await p.waitForFunction(() => !document.querySelector('main [data-old]')); await p.waitForLoadState('networkidle'); await old(p); };
const old = (p) => p.$eval('main h1', (e) => { e.dataset.old = '1'; document.querySelector('#status').textContent = ''; });
const unfold = async (p, id) => { if (!(await p.$eval(`#${id}`, (e) => e.open))) await p.click(`#${id} > summary`); };
const loans = async (q = {}) => Object.fromEntries((await S.q(owner, 'loans', q)).items.map((x) => [x.account_label, x]));
const homes = async () => Object.fromEntries((await S.q(owner, 'properties')).items.map((x) => [x.name, x]));
const ledgerVersion = async () => (await S.q(owner, 'loans')).ledger_version;

before(async () => {
  S = await start();
  B = await chromium.launch(process.env.BNX_CHROMIUM ? { executablePath: process.env.BNX_CHROMIUM } : {});
  owner = await S.login('g-owner');
  I = await seedProperty(S, owner);
  await S.cmd(owner, 'invite_member', { display_name: 'Viewer V', role: 'viewer', google_sub: 'g-viewer-v' });
  viewer = await S.login('g-viewer-v');
});
after(async () => { for (const c of contexts) await c.close(); if (B) await B.close(); if (S) await S.stop(); });

test('AT-BR-S51 PWA overview: homes, loans, what comes next and the owned part show the figures of the queries', async () => {
  const p = await page(owner), H = await homes(), L = await loans(), T = (await S.q(owner, 'properties')).totals;
  await open(p, 'property');
  assert.deepEqual((await cells(p, '#home-rows')).map((r) => [r[0].split(' Hamilton')[0].split(' Kingston')[0], r[1].split(' ')[0], r[2], r[3].split(' ')[0]]),
    ['Lakeside flat', 'Maple house'].map((n) => [n, group(H[n].counted), group(H[n].owed), group(H[n].owned)]));
  assert.equal(await text(p, '#k-value'), `Property value ${group(T.CAD.counted)} CAD`);
  const rows = Object.fromEntries((await cells(p, '#loan-rows')).map((r) => [Object.keys(L).find((n) => r[0].startsWith(n)), r]));
  assert.deepEqual(Object.keys(rows).sort(), Object.keys(L).sort());
  for (const [n, x] of Object.entries(L)) {
    assert.ok(rows[n][1].startsWith(group(x.balance)), `${n}: ${rows[n][1]}`);
    if (x.loan) assert.ok(rows[n][3].startsWith(group(x.loan.next_payment.total)) && rows[n][3].endsWith(x.loan.next_payment.due_date), `${n}: ${rows[n][3]}`);
    else assert.match(rows[n][1], /Terms not recorded/i);                  // never "0 %"
  }
  assert.equal(await p.locator('#no-record a[href*="property/new"]').count(), 1);  // the car: an asset without a property record
  assert.deepEqual(p.errors, []);
});

test('AT-BR-S51 PWA property: a value, a cost, a transaction and a new property are recorded, change the figures and can be taken back; nothing is posted', async () => {
  const p = await page(owner);
  const before_ = (await homes())['Lakeside flat'];
  await open(p, `property/${I.flatId}`);
  assert.match(await text(p, '#rental h2'), /Rental result 2026/);
  // letters are refused as typed, an empty amount is not sent
  await unfold(p, 'value-new');
  await p.locator('#value-form [name=amount]').pressSequentially('5x1y2000.00');
  assert.equal(await p.inputValue('#value-form [name=amount]'), '512000.00');
  await p.selectOption('#value-form [name=source]', 'municipal_assessment');
  await p.fill('#value-form [name=note]', 'Notice 2027');
  await p.click('#value-form button[type=submit]'); await saved(p);
  let h1 = (await homes())['Lakeside flat'];
  assert.deepEqual([h1.counted, h1.value.source], ['512000.00', 'municipal_assessment']);
  assert.equal((await cells(p, '#value-rows'))[0][2], '512,000.00');
  // a street address in the note is refused by the server and nothing is saved
  await unfold(p, 'value-new');
  await p.fill('#value-form [name=amount]', '600000.00'); await p.fill('#value-form [name=note]', '12 Main Street');
  await p.click('#value-form button[type=submit]');
  await p.waitForFunction(() => document.querySelector('#status').className.includes('error') || document.querySelector('#status .error, .field-error, [aria-invalid=true]'));
  assert.equal((await homes())['Lakeside flat'].counted, '512000.00');
  // taking the value back asks first
  await open(p, `property/${I.flatId}`);
  await p.locator('#value-rows tbody tr').first().locator('button').click();
  await p.click('dialog.confirm .cf-cancel');
  assert.equal((await homes())['Lakeside flat'].counted, '512000.00');
  await p.locator('#value-rows tbody tr').first().locator('button').click();
  await p.click('dialog.confirm .cf-ok'); await saved(p);
  assert.equal((await homes())['Lakeside flat'].counted, before_.counted);
  // a cost
  await unfold(p, 'cost-new');
  await p.selectOption('#cost-form [name=kind]', 'closing_cost'); await p.fill('#cost-form [name=spent_on]', '2021-03-30'); await p.fill('#cost-form [name=amount]', '17600.00');
  await p.click('#cost-form button[type=submit]'); await saved(p);
  h1 = (await homes())['Lakeside flat'];
  assert.equal(h1.recorded_cost, '562600.00');
  // the sixth rent transaction is assigned, counts at once, and is taken away again
  const rental = async () => (await S.q(owner, 'property', { property_id: I.flatId, detail_year: 2026 })).rental.years.find((y) => y.year === 2026).result;
  const r0 = await rental();
  await open(p, `property/${I.flatId}?m=2026-03`);
  await p.click('#tx-assign > summary'); await p.waitForSelector('#assign-form select');
  await p.selectOption('#assign-form select', I.rents[5]);
  await p.click('#assign-form button[type=submit]'); await saved(p);
  const r1 = await rental();
  assert.equal((Number(r0) - Number(r1)).toFixed(2), '455.00');
  assert.ok((await text(p, '#rental-result')).startsWith(group(r1)));
  await p.locator('#home-tx-rows tr', { hasText: '2026-03-05' }).locator('button').click();
  await p.click('dialog.confirm .cf-ok'); await saved(p);
  assert.equal(await rental(), r0);
  // an asset account becomes a property
  await open(p, 'property'); await p.click('#no-record a'); await p.waitForSelector('#home-form');
  await p.fill('#home-form [name=name]', 'Cottage lot'); await p.fill('#home-form [name=city]', 'Bancroft'); await p.selectOption('#home-form [name=building]', 'land');
  await p.locator('#home-form input[type=date]').first().fill('2020-05-01');
  await p.locator('#home-form fieldset select').first().selectOption('land');
  await p.click('#home-form button[type=submit]');
  await p.waitForFunction(() => /Cottage lot/.test(document.querySelector('main h1').textContent));
  assert.equal((await homes())['Cottage lot'].counted, '18000.00', 'without a value it counts at the ledger cost');
  assert.deepEqual(p.errors, []);
});

test('AT-BR-S50 PWA home: Home and Bills name the next loan payment, the due dates without a record and the end of a term, and the net worth at current values', async () => {
  // a loan whose next payment is in two days and whose term ends in sixty, whatever the day of the test is
  const day = (n) => new Date(Date.parse(H0) + n * 864e5).toISOString().slice(0, 10), H0 = (await S.q(owner, 'upcoming', { lang: 'en' })).household_today;
  const a = await S.cmd(owner, 'create_account', { kind: 'loan_payable', label: 'Van loan', currencies: ['CAD'], ...(S.info.institution_id ? { institution_id: S.info.institution_id } : {}) }), ac = a.account_currencies[0].account_currency_id;
  await S.cmd(owner, 'set_opening', { account_currency_id: ac, anchor_date: day(-12), amount: '-9000.00' });
  const lender = (await S.cmd(owner, 'create_party', { kind: 'organization', display_name: 'Synthetic Motors' })).party_id;
  const id = (await S.cmd(owner, 'declare_loan', { currency: 'CAD', principal: '9000.00', start: day(-12), lender_party_id: lender, borrower_party_id: I.me, payable_account_currency_id: ac, evidence_ref: { note: 'made-up contract' } })).loan_id;
  await S.cmd(owner, 'record_loan_contract', { loan_id: id, interest_category_id: I.interest, effective_from: day(-12), method: 'level_payment', compounding: 'monthly', frequency: 'biweekly', principal: '9000.00',
    amortization_months: 36, term_end: day(60), rates: [{ from: day(-12), annual_rate: '0.069' }] });
  const li = (await S.q(owner, 'upcoming', { lang: 'en' })).loan_items, of = (l, k) => li.filter((x) => x.loan_id === l && x.kind === k), next = of(id, 'PAYMENT_DUE')[0], miss = of(I.flatmLoan, 'PAYMENT_NOT_RECORDED');
  assert.deepEqual([next.due_date, of(id, 'TERM_END').length], [day(2), 1]); assert.ok(miss.length > 1, 'several due dates of one loan have no record');
  const p = await page(owner), at = (l, k) => `#home-upcoming li[data-loan="${l}"][data-kind="${k}"]`;
  await open(p, 'home'); await p.waitForSelector('#home-upcoming'); await p.waitForSelector('#home-valued');
  assert.match(await text(p, at(id, 'PAYMENT_DUE')), new RegExp(`^Van loan ${next.due_date} Loan payment Due in 2 day.* ${group(next.expected_amount).replace('.', '\\.')} CAD$`));
  assert.match(await text(p, at(id, 'TERM_END')), /Loan contract ends Due in 60 day/);
  // one line for all of them, without an amount: they may be paid, so nothing calls them overdue
  assert.equal(await p.locator(at(I.flatmLoan, 'PAYMENT_NOT_RECORDED')).count(), 1);
  assert.equal(await text(p, at(I.flatmLoan, 'PAYMENT_NOT_RECORDED')), `Lakeside mortgage ${miss[0].due_date} ${miss.length} payment(s) not recorded`);
  // the reminder: the payment in two days, with its loan
  assert.match(await text(p, '#note'), /Due in 2 day.*Van loan/);
  // the figures of RP-01: book value first, the current values beside it
  const T = (await S.q(owner, 'report', { report_code: 'RP-01', as_of: H0, lang: 'en' })).totals.CAD;
  assert.notEqual(T.net_at_valuation, T.known_net);
  assert.equal(await text(p, '#home-networth b'), `${group(T.known_net)} CAD`); assert.equal(await text(p, '#home-valued'), `Net worth at current values ${group(T.net_at_valuation)} CAD`);
  // Bills: the same loans in a table of their own; "do not remind again" and back; the row leads to the loan
  await open(p, 'bills'); await p.waitForSelector('#bills-loans');
  const all = new Set(li.filter((x) => x.kind === 'PAYMENT_NOT_RECORDED').map((x) => x.loan_id)).size + li.filter((x) => x.kind !== 'PAYMENT_NOT_RECORDED').length;
  assert.equal(await p.locator('#bills-loans tbody tr').count(), all);
  assert.equal(await text(p, '#bills-missing b'), String(li.filter((x) => x.kind === 'PAYMENT_NOT_RECORDED').length));
  const open_ = new Set(li.filter((x) => x.kind === 'PAYMENT_NOT_RECORDED').map((x) => x.loan_id)).size + li.filter((x) => x.kind === 'PAYMENT_DUE').length;
  assert.equal(await text(p, '#bills-count b'), String(open_)); assert.equal(await text(p, '#side a[href="#/bills"] .n'), String(open_), 'the menu shows the same number');
  const van = () => p.locator('#bills-loans tbody tr', { hasText: 'Loan payment' }).filter({ hasText: 'Van loan' });
  await van().locator('td:last-child button', { hasText: 'Do not remind again' }).click(); await p.waitForFunction(() => document.querySelector('#note').hidden);
  await van().locator('td:last-child button', { hasText: /^Remind again$/ }).click(); await p.waitForFunction(() => !document.querySelector('#note').hidden);
  await van().locator('a').click(); await p.waitForFunction((x) => location.hash === `#/loan/${x}`, id);
  await p.waitForSelector('#next-total');
  // an answer kept from an older release has no loans; a value that is missing leaves the second figure out; both are no error
  await p.route('**/queries/upcoming*', async (rt) => { const r = await rt.fetch(), b = await r.json(); delete (b.result || b).loan_items; await rt.fulfill({ response: r, json: b }); });
  await p.route('**/queries/report*', async (rt) => { const r = await rt.fetch(), b = await r.json(), c = (b.result || b).totals?.CAD; if (c && 'net_at_valuation' in c) c.net_at_valuation = c.market_adjustment = null; await rt.fulfill({ response: r, json: b }); });
  await open(p, 'home'); await p.waitForSelector('#home-networth'); await p.waitForSelector('#home-upcoming-none');
  assert.equal(await p.locator('#home-valued, #home-upcoming').count(), 0);
  assert.deepEqual(p.errors, []);
  const v = await page(viewer); await open(v, 'home');
  assert.equal(await v.locator('#home-valued, #home-upcoming').count(), 0, 'without a grant there is no loan and no figure');
  assert.deepEqual(v.errors, []);
});

test('AT-BR-S50 PWA payment: the next payment is prepared, waits for approval on the confirmation page, and is recorded only then', async () => {
  const p = await page(owner), x = (await loans())['Lakeside mortgage'], due = x.loan.not_recorded[0];
  await open(p, `loan/${I.flatmLoan}`);
  assert.ok((await text(p, '#next-total')).startsWith(group(x.loan.next_payment.total)));
  assert.match(await text(p, '#statement-result'), /3\.40/);
  await p.click('#pay-new > summary'); await p.waitForSelector('#pay-form');
  assert.equal(await p.inputValue('#pay-form [name=due_date]'), due);
  // less than the interest: refused by name, nothing prepared
  await p.fill('#pay-form [name=amount]', '100.00');
  await p.click('#pay-form button[type=submit]'); await status(p, /does not cover the interest/);
  await p.fill('#pay-form [name=amount]', '1900.00'); await p.fill('#pay-form [name=interest]', '1220.00');
  await p.click('#pay-form button[type=submit]');
  await p.waitForSelector('#cf-approve');
  assert.match(await text(p, '#status'), /interest 1,220\.00 CAD, principal 680\.00 CAD/);
  const main = await text(p, 'main');
  for (const v of ['1900.00', '1220.00', '680.00']) assert.ok(main.includes(v), `the confirmation page shows ${v}`);
  assert.equal((await loans())['Lakeside mortgage'].balance, x.balance, 'prepared is not recorded');
  await p.click('#cf-approve'); await status(p, /pproved/);
  for (let i = 0; i < 6; i += 1) await S.tick();
  const y = (await loans())['Lakeside mortgage'];
  assert.equal((Number(x.balance) - Number(y.balance)).toFixed(2), '680.00');
  assert.ok(!y.loan.not_recorded.includes(due));
  await open(p, `loan/${I.flatmLoan}?y=${due.slice(0, 4)}`);
  const row = (await cells(p, '#pay-rows')).find((r) => r[0] === due);
  assert.deepEqual([row[1], row[2]], ['1,220.00', '680.00']); assert.match(row[5], /^Recorded/);
  assert.deepEqual(p.errors, []);
});

test('AT-BR-S50 PWA contract: a loan without terms shows no rate; the loan and its contract are recorded in the app, renewed and taken back', async () => {
  const p = await page(owner), route = `loan/${I.old.account_currency_id}`;
  await open(p, route);
  assert.match(await text(p, '#unverified'), /does not mean/i);
  assert.equal(await p.locator('#k-rate').count(), 0);
  await p.waitForSelector('#declare-form');
  await p.fill('#declare-form [name=lender]', 'Synthetic Furniture Store'); await p.fill('#declare-form [name=principal]', '3000.00'); await p.fill('#declare-form [name=start]', '2025-11-02');
  await p.click('#declare-form button[type=submit]'); await saved(p); await p.waitForSelector('#contract-form');
  // interest by day has no compounding and no repayment period: the fields are away and are not sent
  await p.selectOption('#contract-form [name=method]', 'interest_only_daily');
  assert.deepEqual(await p.$$eval('#contract-form [name=compounding], #contract-form [name=amortization_months], #contract-form [name=payment]', (l) => l.map((e) => e.checkVisibility())), [false, false, false]);
  await p.selectOption('#contract-form [name=method]', 'level_payment');
  await p.selectOption('#contract-form [name=compounding]', 'monthly'); await p.fill('#contract-form [name=amortization_months]', '24');
  await p.locator('#contract-form [name=annual_rate]').pressSequentially('8.99%'); assert.equal(await p.inputValue('#contract-form [name=annual_rate]'), '8.99');
  await p.selectOption('#contract-form [name=interest_category_id]', I.interest);
  await p.click('#contract-form button[type=submit]'); await saved(p);
  let x = (await loans())['Furniture loan'];
  assert.deepEqual([x.status, x.loan.contract.rates, x.loan.contract.amortization_months, x.loan.contract.compounding, x.balance],
    ['CONTRACT', [{ from: '2025-11-02', annual_rate: '0.0899' }], 24, 'monthly', '2400.00']);
  assert.match(await text(p, '#k-rate'), /8\.99 %/);
  // another contract from a later day is a renewal; taking it back leaves the first in force
  await p.click('#contract-new > summary'); await p.waitForSelector('#contract-form');
  await p.fill('#contract-form [name=effective_from]', '2026-05-02'); await p.fill('#contract-form [name=principal]', '1900.00'); await p.fill('#contract-form [name=amortization_months]', '18');
  await p.fill('#contract-form [name=rate_from]', '2026-05-02'); await p.fill('#contract-form [name=annual_rate]', '7.5');
  await p.click('#contract-form button[type=submit]'); await saved(p);
  x = (await loans())['Furniture loan']; assert.deepEqual([x.loan.annual_rate, x.loan.contract.effective_from], ['0.075', '2026-05-02']);
  await open(p, route); await p.click('#contract-new > summary'); await p.click('#contract-withdraw'); await p.click('dialog.confirm .cf-ok'); await saved(p);
  x = (await loans())['Furniture loan']; assert.deepEqual([x.loan.annual_rate, x.loan.contract.effective_from], ['0.0899', '2025-11-02']);
  assert.deepEqual(p.errors, []);
});

test('AT-BR-S50 PWA calculator: the published example, extra payments, a renewal and ending early; nothing is written', async () => {
  const p = await page(owner), v = await ledgerVersion(), f = (n, x) => p.fill(`#calc-form [name=${n}]`, x);
  await open(p, 'calculator');
  await f('effective_from', '2024-01-31'); await f('principal', '100000.00'); await f('annual_rate', '5'); await f('amortization_months', '300'); await f('term_end', '2029-01-31');
  await p.click('#calc-form button[type=submit]'); await p.waitForSelector('#calc-payment');
  assert.equal(await text(p, '#calc-payment'), '581.60 CAD');                // FCAC example: 100,000, 25 years
  assert.equal(await p.locator('#calc-extra, #calc-renewal, #calc-end').count(), 0);
  for (const d of ['calc-more', 'calc-term']) await unfold(p, d);
  await f('extra_yearly', '2000.00'); await f('renewal', '3.89'); await f('ending_date', '2027-02-10'); await f('comparison', '2.5');
  await p.click('#calc-form button[type=submit]'); await p.waitForSelector('#calc-ending');
  const r = await S.q(owner, 'loan_calculate', { currency: 'CAD', effective_from: '2024-01-31', method: 'level_payment', compounding: 'half_yearly', frequency: 'monthly', principal: '100000.00', amortization_months: 300,
    term_end: '2029-01-31', rates: [{ from: '2024-01-31', annual_rate: '0.05' }], payment_on_rate_change: 'keep', extra_yearly: '2000.00', renewal_rate: '0.0389', ending_date: '2027-02-10', comparison_rate: '0.025' });
  assert.equal(await text(p, '#calc-ending'), `${group(r.early_ending.estimate)} CAD`);
  assert.deepEqual((await cells(p, '#calc-compare')).map((x) => x.slice(1)), [r.without_extra, r.plan].map((x) => [x.payoff_date, group(x.total_interest)]));
  assert.ok((await text(p, '#calc-renewal')).includes(group(r.renewal.regular_payment)));
  assert.equal((await cells(p, '#calc-years')).length, r.by_year.length);
  // a rate that is no rate is refused, and the old result goes away
  await f('annual_rate', '500'); await p.click('#calc-form button[type=submit]');
  await p.waitForFunction(() => !document.querySelector('#calc-payment') || document.querySelector('[aria-invalid=true]'));
  assert.equal(await ledgerVersion(), v, 'a calculation writes nothing');
  assert.deepEqual(p.errors, []);
});

test('AT-BR-S51 PWA rights: a member without a grant sees no property, no loan and no form, and a direct link says only "not available"', async () => {
  const p = await page(viewer);
  await open(p, 'property');
  assert.equal(await p.locator('#home-rows, #loan-rows, #no-record').count(), 0);
  for (const r of [`property/${I.houseId}`, `loan/${I.mortLoan}`]) {
    await p.goto('about:blank'); await p.goto(`${S.base}/app/#/${r}`); await p.waitForFunction(() => location.hash === '#/property' && document.querySelector('main h1'));
    await status(p, /Not available/); const all = await text(p, 'body');
    assert.ok(!/Maple|Lakeside|485,352|1,180,000/.test(all), r);
  }
  assert.deepEqual(p.errors, []);
});

test('AT-BR-S51 PWA screens: every property and loan screen with every form open, in both languages at 360, 390 and 1360 px and 200 % text: one language, no overflow, 44 px targets, axe clean', async () => {
  const axe = fs.readFileSync(path.join(ROOT, 'tests/pwa/node_modules/axe-core/axe.min.js'), 'utf8'), found = {};
  const routes = { home: 'home', bills: 'bills', overview: 'property', house: `property/${I.houseId}`, flat: `property/${I.flatId}`, 'new': `property/new?ac=${I.chq.account_currency_id}`, mortgage: `loan/${I.mortLoan}`, line: `loan/${I.helocLoan}`,
    old: `loan/${I.old.account_currency_id}`, lent: `loan/${I.lent.account_currency_id}`, calculator: `calculator?loan=${I.mortLoan}` };
  const check = (l) => {
    const W = document.documentElement.clientWidth, out = [], pg = document.getElementById('page'), CJK = /[\u3400-\u9fff]/;
    const sw = Math.max(document.documentElement.scrollWidth, pg.scrollWidth); if (sw > W + 1) out.push(`wide ${sw}`);
    for (const e of document.querySelectorAll('main button, main input:not([type=radio]):not([type=checkbox]), main select, main summary')) {
      if (!e.checkVisibility()) continue;
      const r = e.getBoundingClientRect(), n = `${e.tagName}#${e.id}.${e.className}:${(e.textContent || e.name).trim().slice(0, 20)}`;
      if (r.right > W + 1 || r.left < -1) out.push(`outside ${n}`);
      if (r.height < 43.5) out.push(`small ${Math.round(r.height)} ${n}`);
    }
    for (const e of document.querySelectorAll('main input, main select')) if (!e.dataset.field) out.push(`no field rule ${e.name}`);
    for (const e of document.querySelectorAll('main .unknown')) out.push(`untranslated ${e.textContent}`);
    const w = document.createTreeWalker(document.querySelector('main'), NodeFilter.SHOW_TEXT);
    for (let n = w.nextNode(); n; n = w.nextNode()) {
      const s = n.textContent.trim(), e = n.parentElement;
      if (!s || e.closest('.data, script, [hidden]') || !(e.closest('select') || e).checkVisibility()) continue;
      if (/NaN|undefined|\[object|^null$/.test(s)) out.push(`broken ${s}`);
      if (l === 'en' ? CJK.test(s) : (s.match(/[A-Za-z]{2,}/g) || []).some((x) => !['CAD', 'CA', 'AI', 'Balnexa'].includes(x) && !/^(USD|CNY|HKD|EUR|GBP|JPY)$/.test(x))) out.push(`${l} text: ${s.slice(0, 60)}`);
    }
    return [...new Set(out)];
  };
  for (const [w, l, ts] of [[360, 'en', 1], [360, 'zh', 1], [390, 'zh', 1], [1360, 'en', 1], [1360, 'zh', 1], [360, 'zh', 2], [360, 'en', 2]]) {
    const p = await page(owner, { viewport: { width: w, height: 900 }, bypassCSP: true });
    await lang(p, l); await p.evaluate((s) => localStorage.setItem('bnx.ts', String(s)), ts);
    for (const [n, r] of Object.entries(routes)) {
      await open(p, r);
      for (const d of await p.locator('main details').all()) await d.evaluate((e) => { e.open = true; });
      await p.waitForTimeout(150); await p.waitForLoadState('networkidle');
      if (n === 'calculator') { await p.fill('[name=extra_yearly]', '5000.00'); await p.fill('[name=renewal]', '4.09'); await p.fill('[name=ending_date]', '2026-11-15'); await p.fill('[name=comparison]', '3.94');
        await p.click('#calc-form button[type=submit]'); await p.waitForSelector('#calc-ending'); }
      const bad = await p.evaluate(check, l);
      await p.evaluate(axe);
      bad.push(...await p.evaluate(async () => (await window.axe.run(document, { resultTypes: ['violations'] })).violations.filter((v) => ['serious', 'critical'].includes(v.impact))
        .map((v) => `${v.id}: ${v.nodes.map((x) => x.target.join(' ')).slice(0, 3).join(', ')}`)));
      if (bad.length) found[`${w}/${l}/${ts}/${n}`] = bad.slice(0, 8);
    }
    assert.deepEqual(p.errors, []);
  }
  assert.deepEqual(found, {});
});

test('AT-BR-S51 PWA origin (AT-NOAI-00): no request of these screens left this origin or asked an AI route', () => {
  assert.deepEqual(contexts.flatMap((c) => [...c.log.external, ...c.log.ai]), []);
  assert.ok(contexts.reduce((n, c) => n + c.log.requests.length, 0) > 50);
});
