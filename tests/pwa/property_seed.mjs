// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// A made-up household for the property and loans screens (BR-AST-1..3): a home with a mortgage and a home credit line, a rented
// flat with its own mortgage, a loan whose terms are not recorded, money lent to a relative and an asset that is no property.
// Everything goes through the same commands the app uses. Used by property.test.mjs.
export async function seedProperty(S, owner) {
  const cmd = (n, b) => S.cmd(owner, n, b), q = (n, b) => S.q(owner, n, b), ids = {};
  const acc = async (key, kind, label, anchor, amount) => {
    const a = await cmd('create_account', { kind, label, currencies: ['CAD'], ...(S.info.institution_id && kind !== 'other_asset' ? { institution_id: S.info.institution_id } : {}) });
    ids[key] = a.account_currencies ? a.account_currencies[0] : a;
    if (amount) await cmd('set_opening', { account_currency_id: ids[key].account_currency_id, anchor_date: anchor, amount });
  };
  await acc('chq', 'bank_deposit', 'Joint chequing', '2026-01-01', '48000.00');
  await acc('house', 'other_asset', 'Maple house', '2026-01-01', '925800.00');
  await acc('flat', 'other_asset', 'Lakeside flat', '2026-01-01', '562600.00');
  await acc('car', 'other_asset', 'Family car', '2026-01-01', '18000.00');
  await acc('mort', 'loan_payable', 'Maple mortgage', '2026-01-02', '-488112.64');
  await acc('flatm', 'loan_payable', 'Lakeside mortgage', '2026-01-02', '-312026.98');
  await acc('heloc', 'loan_payable', 'Home credit line', '2026-01-02', '-38000.00');
  await acc('old', 'loan_payable', 'Furniture loan', '2026-01-02', '-2400.00');
  await acc('lent', 'loan_receivable', 'Lent to a relative', '2026-01-02', '30000.00');
  const cat = async (kind, name_en, name_zh) => (await cmd('create_category', { kind, currency: 'CAD', name_en, name_zh })).ledger_account_id;
  ids.interest = await cat('expense', 'Mortgage interest', '房贷利息'); ids.tax = await cat('expense', 'Property tax', '地税');
  ids.condo = await cat('expense', 'Condo fees', '物业费'); ids.rent = await cat('income', 'Rent', '租金');
  const party = async (kind, display_name) => (await cmd('create_party', { kind, display_name })).party_id;
  const lender = await party('organization', 'Synthetic Bank'), me = [...(await q('consent_choices', {})).taxpayers][0];
  ids.me = me.party_id || me.id;
  const loan = async (key, principal, start) => { ids[`${key}Loan`] = (await cmd('declare_loan', { currency: 'CAD', principal, start, lender_party_id: lender, borrower_party_id: ids.me,
    payable_account_currency_id: ids[key].account_currency_id, evidence_ref: { note: 'made-up contract' } })).loan_id; };
  await loan('mort', '512000.00', '2024-07-02'); await loan('flatm', '330000.00', '2023-04-02'); await loan('heloc', '38000.00', '2025-05-02');
  const terms = (key, t) => cmd('record_loan_contract', { loan_id: ids[`${key}Loan`], interest_category_id: ids.interest, ...t });
  await terms('mort', { effective_from: '2024-07-02', method: 'level_payment', compounding: 'half_yearly', frequency: 'monthly', principal: '512000.00', amortization_months: 240, term_end: '2027-07-02',
    rates: [{ from: '2024-07-02', annual_rate: '0.0479' }], tax_per_payment: '412.00', tax_category_id: ids.tax });
  await terms('flatm', { effective_from: '2023-04-02', method: 'level_payment', compounding: 'monthly', frequency: 'monthly', principal: '330000.00', amortization_months: 300, term_end: '2028-04-02',
    rates: [{ from: '2023-04-02', annual_rate: '0.061' }, { from: '2024-10-01', annual_rate: '0.0545' }, { from: '2025-06-01', annual_rate: '0.047' }], payment_on_rate_change: 'recalculate' });
  await terms('heloc', { effective_from: '2025-05-02', method: 'interest_only_daily', frequency: 'monthly', principal: '38000.00', rates: [{ from: '2025-05-02', annual_rate: '0.052' }] });
  const home = async (key, b) => { ids[`${key}Id`] = (await cmd('record_property', { account_currency_id: ids[key].account_currency_id, country: 'CA', ...b })).property_id; };
  await home('house', { name: 'Maple house', city: 'Hamilton', region: 'Ontario', building: 'detached', uses: [{ from: '2019-06-14', use: 'home' }], land_cost: '310000.00' });
  await home('flat', { name: 'Lakeside flat', city: 'Kingston', region: 'Ontario', building: 'condominium', uses: [{ from: '2021-03-30', use: 'home' }, { from: '2023-04-02', use: 'rental' }] });
  const value = (key, valued_on, amount, source, note) => cmd('record_property_value', { property_id: ids[`${key}Id`], valued_on, amount, source, ...(note ? { note } : {}) });
  await value('house', '2024-06-01', '1090000.00', 'municipal_assessment'); await value('house', '2025-09-30', '1142000.00', 'own_estimate'); await value('house', '2026-03-04', '1180000.00', 'appraisal', 'Made-up report');
  await value('flat', '2025-10-15', '498000.00', 'appraisal');
  const cost = (key, kind, spent_on, amount, description) => cmd('record_property_cost', { property_id: ids[`${key}Id`], kind, spent_on, amount, description });
  await cost('house', 'purchase_price', '2019-06-14', '860000.00', 'Purchase'); await cost('house', 'closing_cost', '2019-06-14', '24300.00', 'Land transfer tax and legal fees'); await cost('house', 'improvement', '2022-08-01', '41500.00', 'New kitchen');
  await cost('flat', 'purchase_price', '2021-03-30', '545000.00', 'Purchase');
  for (const [p, l] of [['house', 'mort'], ['house', 'heloc'], ['flat', 'flatm']]) await cmd('link_property_loan', { property_id: ids[`${p}Id`], loan_id: ids[`${l}Loan`] });
  const post = async (type, transaction_date, description, category, amount) => (await cmd('post_transaction', { economic_type: type, transaction_date, description,
    lines: [{ ledger_account_id: ids.chq.ledger_account_id, currency: 'CAD', amount }, { ledger_account_id: category, currency: 'CAD', amount: amount.startsWith('-') ? amount.slice(1) : `-${amount}` }] })).journal_id;
  ids.rents = [];
  for (const m of ['01', '02', '03']) {
    ids.rents.push(await post('income', `2026-${m}-03`, 'Rent Lakeside', ids.rent, '2200.00'));
    ids.rents.push(await post('consumption_expense', `2026-${m}-05`, 'Condo fees Lakeside', ids.condo, '-455.00'));
  }
  for (const j of ids.rents.slice(0, 5)) await cmd('set_transaction_property', { journal_id: j, property_id: ids.flatId });
  const pay = async (key, payment_date, amount, extra = {}) => {
    const d = await cmd('draft_loan_payment', { loan_id: ids[`${key}Loan`], cash_account_currency_id: ids.chq.account_currency_id, payment_date, amount, ...extra });
    await cmd('approve_plan', { plan_id: d.plan_id, plan_hash: d.plan_hash, scope_digest: d.scope_digest });
    return d.plan_id;
  };
  ids.next = async (key) => (await q('loans', { as_of: '2026-01-02' })).items.find((x) => x.loan_id === ids[`${key}Loan`]).loan.next_payment;
  const due = { mort: (await ids.next('mort')).total, flatm: (await ids.next('flatm')).total };
  for (const m of ['02', '03']) for (const k of ['mort', 'flatm']) { await pay(k, `2026-${m}-02`, due[k]); for (let i = 0; i < 4; i += 1) await S.tick(); }
  const statement = (key, amount) => cmd('record_observation', { account_currency_id: ids[key].account_currency_id, source: 'STATEMENT', observed_at: '2026-03-02T12:00:00-05:00', amount, evidence_ref: { doc: 'made-up statement' } });
  await statement('mort', '485352.28'); await statement('flatm', '310699.21');                 // the first agrees, the second is 3.40 higher
  return ids;
}
