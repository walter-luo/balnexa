// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// How the report catalog RP-01 to RP-20 (BR §5.1) is read on a small screen: which figure of a row is the main one, which others
// stand below it, and which columns are only for machines. Nothing is calculated here: every figure is the server's string.
// named: the main figure carries its name, because the title of the row does not say what it is
// kind: point = a date, period = from and to, tax = a year and a person (the same rule as bnx.q_report)
export const RP = {
  'RP-01': { icon: 'accounts', kind: 'point', main: 'amount', top: 'known_net', facts: ['market_value', 'unrealized'] },
  'RP-02': { icon: 'reports', kind: 'period', named: true, main: 'closing_net', top: 'closing_net', facts: ['opening_net', 'change', 'components', 'market'] },
  'RP-03': { icon: 'accounts', kind: 'point', main: 'balance', top: 'balance', facts: ['owed', 'statement'] },
  'RP-04': { icon: 'activity', kind: 'period', top: 'net', journals: true },
  'RP-05': { icon: 'income', kind: 'period', named: true, main: 'net', top: 'net', facts: ['income', 'expense'] },
  'RP-06': { icon: 'income', kind: 'period', main: 'amount', top: 'income', facts: [], share: true },
  'RP-07': { icon: 'expense', kind: 'period', main: 'total', top: 'expense', facts: ['own'], share: true },
  'RP-08': { icon: 'transfer', kind: 'period', named: true, main: 'net', top: 'closing', facts: ['opening', 'closing', 'operating_net', 'inflow', 'outflow'] },
  'RP-09': { icon: 'credit_card', kind: 'period', main: 'owed', top: 'owed', facts: ['charges', 'payments', 'refunds', 'interest', 'fees', 'other', 'statement', 'due_date'] },
  'RP-10': { icon: 'investment', kind: 'point', main: 'market_value', top: 'market_value', facts: ['units', 'price', 'valuation_date', 'cost', 'unrealized', 'allocation_pct'] },
  'RP-11': { icon: 'investment', kind: 'period', named: true, main: 'unrealized_end', facts: ['contributions', 'withdrawals', 'income', 'realized_confirmed', 'realized_estimated', 'unrealized_start', 'unrealized_change'] },
  'RP-12': { icon: 'loan_payable', kind: 'period', main: 'balance', facts: ['principal_repaid', 'borrowed', 'principal_collected', 'lent', 'interest_and_charges', 'terms_status'] },
  'RP-13': { icon: 'exchange', kind: 'point', main: 'known_net', facts: ['value', 'rate', 'rate_date', 'rate_quality', 'unresolved_in', 'unresolved_out'] },
  'RP-14': { icon: 'review', kind: 'point', facts: ['opening_date', 'statements', 'gaps', 'source_rows', 'unmatched_source_rows', 'open_exceptions'] },
  'RP-15': { icon: 'unresolved', kind: 'point', main: 'open_amount', facts: ['direction', 'opened'], rest: true },
  'RP-16': { icon: 'tag', kind: 'tax', main: 'amount', facts: [], rest: true, flag: 'CRA.slips' },
  'RP-17': { icon: 'tag', kind: 'tax', main: 'amount', facts: [], rest: true, flag: 'CRA.tax_package' },
  'RP-18': { icon: 'shield', kind: 'period', facts: ['journals', 'with_source', 'without_source'], rest: true },
  'RP-20': { icon: 'calendar', kind: 'point', main: 'expected_amount', facts: ['cadence', 'next_date', 'due_date', 'last_charge'] },
};
// identifiers, hashes and the like: kept in the CSV and behind one more step, never in the readable part
export const TECH = /(^|_)(ids?|key|hash|sha256|digest|version|drills?|refs?)$/;
const DECIMAL = /^-?\d+(\.\d+)?$/;
const PLAIN = new Set(['units', 'price', 'rate', 'allocation_pct', 'interval_days', 'anchor_day', 'tolerance_pct', 'lead_days', 'grace_days']);
// a decimal string is money of the row's currency, except the fields that are a count of units, a rate or a percentage
export const isMoney = (k, v) => typeof v === 'string' && DECIMAL.test(v) && !PLAIN.has(k) && !TECH.test(k);
const TITLE = ['account_label', 'account', 'payee', 'category', 'description', 'issuer_name', 'issuer', 'source', 'period'];
const HEAD = new Set([...TITLE, 'row_kind', 'class', 'currency', 'from', 'to', 'jurisdiction', 'holders', 'institution', 'account_kind', 'status', 'complete', 'reconciles', 'parent_id']);
export const titleKey = (r) => TITLE.find((k) => typeof r[k] === 'string' && r[k] !== '');
// the other figures of a row: the listed ones, then (rest) every plain value that is no identifier and not in the heading already
export function factKeys(rp, r) {
  const ks = (rp.facts || []).filter((k) => k !== rp.main);
  if (rp.rest) for (const [k, v] of Object.entries(r)) if (!ks.includes(k) && k !== rp.main && !HEAD.has(k) && !TECH.test(k) && (v === null || typeof v !== 'object')) ks.push(k);
  return ks.filter((k) => r[k] !== null && r[k] !== undefined && r[k] !== '');
}
export const groupOf = (r) => r.row_kind || r.class || '';
// spending by category: the largest first, each subcategory right below its parent; any other report keeps the server's order
export function ordered(code, rows) {
  if (code !== 'RP-07' && code !== 'RP-06') return rows.map((r) => [r, 0]);
  const val = (r) => Number(r[RP[code].main]), by = (a, b) => String(a.currency).localeCompare(String(b.currency)) || String(b.period || '').localeCompare(String(a.period || '')) || val(b) - val(a);
  const at = (r) => `${r.period || ''}|${r.currency}|`, own = new Set(rows.filter((r) => r.category_id && r.row_kind === 'category').map((r) => at(r) + r.category_id)), out = [];
  const put = (list, depth) => { for (const r of [...list].sort(by)) { out.push([r, depth]); if (r.row_kind === 'category') put(rows.filter((x) => x.parent_id && x.parent_id === r.category_id && at(x) === at(r)), depth + 1); } };
  put(rows.filter((r) => !(r.parent_id && own.has(at(r) + r.parent_id))), 0);
  return out;
}
