// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// The app's own icons (drawn for Balnexa, no third-party set): 24 x 24 line drawings with a soft fill. An icon is decoration
// beside a written label, never the only name of a control, so it is hidden from assistive technology.
const NS = 'http://www.w3.org/2000/svg';
// each icon: [soft filled shapes, lines]
const P = {
  home: ['M5 11v9h14v-9l-7-6z', 'M3 12l9-8 9 8M5 10.5V20h14v-9.5M10 20v-6h4v6'],
  add: ['M5 19l1-4L16 5l3 3L9 18z', 'M5 19l1-4L16 5l3 3L9 18zM14 7l3 3M4 22h10M20 17v5M17.5 19.5h5'],
  activity: ['M4 4h16v5H4z', 'M4 4h16v16H4zM4 9h16M8 13h8M8 16.5h5'],
  review: ['M6 5h12v16H6z', 'M9 5H6v16h12V5h-3M9 3h6v4H9zM9 14l2.2 2.2L15.5 12'],
  more: ['M4 4h6.5v6.5H4zM13.5 13.5H20V20h-6.5z', 'M4 4h6.5v6.5H4zM13.5 4H20v6.5h-6.5zM4 13.5h6.5V20H4zM13.5 13.5H20V20h-6.5z'],
  accounts: ['M3 8h18v11H3z', 'M3 8h18v11H3zM3 8l13-4v4M15 12h6v4h-6a2 2 0 010-4z'],
  reports: ['M5 12h3v8H5zM10.5 7h3v13h-3zM16 10h3v10h-3z', 'M5 12h3v8H5zM10.5 7h3v13h-3zM16 10h3v10h-3zM3 20h18M4 7l5-3 4 1 6-2'],
  settings: ['M9 6a2 2 0 104 0 2 2 0 10-4 0M13 12a2 2 0 104 0 2 2 0 10-4 0M6 18a2 2 0 104 0 2 2 0 10-4 0', 'M4 6h5M13 6h7M4 12h9M17 12h3M4 18h2M10 18h10M9 6a2 2 0 104 0 2 2 0 10-4 0M13 12a2 2 0 104 0 2 2 0 10-4 0M6 18a2 2 0 104 0 2 2 0 10-4 0'],
  pending: ['M7 17a4 4 0 01.5-8 5 5 0 019.5 1 3.5 3.5 0 010 7z', 'M8 17H7a4 4 0 01.5-8 5 5 0 019.5 1 3.5 3.5 0 010 7h-1M12 21v-8M9 15.5l3-3 3 3'],
  bank_deposit: ['M3 9l9-5 9 5z', 'M3 9l9-5 9 5zM5.5 9v8M10 9v8M14 9v8M18.5 9v8M3.5 17h17M2.5 20h19'],
  loan: ['M4 20V9l8-5 8 5v11z', 'M4 20V9l8-5 8 5v11zM9 17l6-6M9.5 11.5h.01M14.5 16.5h.01'],
  cash: ['M2 7h20v11H2z', 'M2 7h20v11H2zM9 12.5a3 3 0 106 0 3 3 0 10-6 0M5 10v5M19 10v5'],
  e_wallet: ['M7 2h10v20H7z', 'M7 2h10v20H7zM10.5 19h3M10 8h4M10 11h4'],
  credit_card: ['M2 5h20v5H2z', 'M2 5h20v14H2zM2 10h20M5.5 15h4M15 15h3.5'],
  investment: ['M12 13c-5 0-7-3-7-7 5 0 7 3 7 7zM12 10c0-4 2.5-6.5 7-6.5 0 4.5-2.5 6.5-7 6.5z', 'M12 13c-5 0-7-3-7-7 5 0 7 3 7 7zM12 10c0-4 2.5-6.5 7-6.5 0 4.5-2.5 6.5-7 6.5zM12 9v9M6 21c0-2 3-3 6-3s6 1 6 3z'],
  loan_payable: ['M6 3h9l4 4v14H6z', 'M6 3h9l4 4v14H6zM15 3v4h4M12.5 18v-7M9.5 14l3-3 3 3'],
  loan_receivable: ['M6 3h9l4 4v14H6z', 'M6 3h9l4 4v14H6zM15 3v4h4M12.5 11v7M9.5 15l3 3 3-3'],
  other_asset: ['M4 8l8-4 8 4-8 4z', 'M4 8l8-4 8 4v8l-8 4-8-4zM4 8l8 4 8-4M12 12v8'],
  unresolved: ['M3 12a9 9 0 1018 0 9 9 0 10-18 0', 'M3 12a9 9 0 1018 0 9 9 0 10-18 0M9.5 9.5a2.5 2.5 0 115 0c0 1.8-2.5 2-2.5 4M12 16.8v.2'],
  income: ['M4 14h5l1 2h4l1-2h5v6H4z', 'M12 3v9M8.5 8.5L12 12l3.5-3.5M4 14h5l1 2h4l1-2h5v6H4z'],
  expense: ['M5 8h14l1 13H4z', 'M5 8h14l1 13H4zM8.5 11V7a3.5 3.5 0 017 0v4'],
  transfer: ['', 'M4 8h15M15 4l4 4-4 4M20 16H5M9 12l-4 4 4 4'],
  eye: ['M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z', 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM9 12a3 3 0 106 0 3 3 0 10-6 0'],
  eye_off: ['', 'M4 4l16 16M9.5 6a9 9 0 012.5-.5c6 0 9.5 6.5 9.5 6.5a16 16 0 01-3 3.7M6 7.7A16 16 0 002.5 12S6 18.5 12 18.5c1.6 0 3-.4 4.2-1M10 10a3 3 0 004 4'],
  calendar: ['M3 5h18v5H3z', 'M3 5h18v16H3zM3 10h18M8 3v4M16 3v4M8 14h2M14 14h2M8 17.5h2'],
  shield: ['M12 3l8 3v6c0 5-3.5 8-8 9.5C7.5 20 4 17 4 12V6z', 'M12 3l8 3v6c0 5-3.5 8-8 9.5C7.5 20 4 17 4 12V6zM8.5 12l2.5 2.5 4.5-4.5'],
  globe: ['M3 12a9 9 0 1018 0 9 9 0 10-18 0', 'M3 12a9 9 0 1018 0 9 9 0 10-18 0M3 12h18M12 3c-5 5-5 13 0 18M12 3c5 5 5 13 0 18'],
  person: ['M8 8a4 4 0 108 0 4 4 0 10-8 0', 'M8 8a4 4 0 108 0 4 4 0 10-8 0M4 21c0-5 3.5-7 8-7s8 2 8 7'],
  document: ['M6 3h9l4 4v14H6z', 'M6 3h9l4 4v14H6zM15 3v4h4M9 11h7M9 14.5h7M9 18h4'],
  link: ['', 'M10 14a4 4 0 006 0l3-3a4 4 0 00-6-6l-1 1M14 10a4 4 0 00-6 0l-3 3a4 4 0 006 6l1-1'],
  bell: ['M6 17V11a6 6 0 0112 0v6z', 'M6 17V11a6 6 0 0112 0v6l2 1H4zM10 20.5h4M12 3v2'],
  tag: ['M3 12V4h8l10 10-8 8z', 'M3 12V4h8l10 10-8 8zM7 8v.1'],
  exchange: ['M3 9a5.5 5.5 0 1011 0 5.5 5.5 0 10-11 0', 'M3 9a5.5 5.5 0 1011 0 5.5 5.5 0 10-11 0M16.5 9.6a5.5 5.5 0 11-6 7.4M8.5 6.5v5'],
  spark: ['M12 3l2 7 7 2-7 2-2 7-2-7-7-2 7-2z', 'M12 3l2 7 7 2-7 2-2 7-2-7-7-2 7-2z'],
  picture: ['M4 18l5-6 4 4 3-3 4 5z', 'M3 4h18v16H3zM3 17l6-6 5 5 3-3 4 4M15 8.5a1.5 1.5 0 103 0 1.5 1.5 0 10-3 0'],
  search: ['M4 10.5a6.5 6.5 0 1013 0 6.5 6.5 0 10-13 0', 'M4 10.5a6.5 6.5 0 1013 0 6.5 6.5 0 10-13 0M15.5 15.5L21 21'],
  download: ['M4 15h16v5H4z', 'M12 3v11M8 10.5l4 4 4-4M4 16v4h16v-4'],
  signout: ['M4 3h9v18H4z', 'M13 7V3H4v18h9v-4M9 12h12M17.5 8.5L21 12l-3.5 3.5'],
  handoff: ['M3 6h18v12H3z', 'M3 6h18v12H3zM3 7l9 7 9-7'],
};
export const names = Object.keys(P);
export function icon(name, cls = '') {
  const [soft, lines] = P[name] || P.document;
  const s = document.createElementNS(NS, 'svg');
  for (const [k, v] of [['viewBox', '0 0 24 24'], ['class', `ico ${cls}`.trim()], ['aria-hidden', 'true'], ['focusable', 'false'], ['data-icon', name]]) s.setAttribute(k, v);
  for (const [d, c] of [[soft, 'soft'], [lines, 'line']]) {
    if (!d) continue;
    const p = document.createElementNS(NS, 'path');
    p.setAttribute('d', d); p.setAttribute('class', c); s.append(p);
  }
  return s;
}
// the icon of a task (a catalog function): by what it is about, else the icon of its menu item
const TASK = [[/unresolved/, 'unresolved'], [/notification/, 'bell'], [/receipt|evidence|document|_doc_|statement|citation/, 'document'], [/tax|cra_/, 'tag'],
  [/fx_|currency_position/, 'exchange'], [/upcoming|recurring|maturit|posting_date/, 'calendar'], [/logo/, 'picture'], [/loan|r28/, 'loan_payable'], [/invest|lot|distribution|valuation|f4_/, 'investment'],
  [/card/, 'credit_card'], [/backup|restore|config|audit|authoriz|clean_start/, 'shield'], [/member|party|whoami|grant|ownership|taxpayer/, 'person'], [/session/, 'signout'],
  [/ai_|skill|instruction|intake|mail/, 'spark'], [/institution/, 'bank_deposit'], [/search|trace|drill|resolve/, 'search'], [/categor/, 'tag'], [/match|transfer|pair|fed|correlation/, 'link'],
  [/handoff/, 'handoff'], [/account|balance|opening/, 'accounts'], [/approv|draft|plan|review|reconcil/, 'review'], [/transaction/, 'activity'], [/report|snapshot|income|networth|net_worth|cashflow|cost/, 'reports']];
const ITEM = { identity: 'person', accounts: 'accounts', transactions: 'activity', review: 'review', reconciliation: 'link', reports: 'reports', audit: 'shield', handoff: 'handoff', settings: 'settings' };
export const taskIcon = (fn) => (TASK.find(([re]) => re.test(fn)) || [0, 'document'])[1];
export const itemIcon = (id) => ITEM[id] || 'document';
// what a transaction is about, by its economic type
export const typeIcon = (et) => (/transfer|clearing|conversion/.test(et) ? 'transfer' : /card_repay/.test(et) ? 'credit_card' : /loan/.test(et) ? 'loan_payable'
  : /invest|dividend|gain|lot/.test(et) ? 'investment' : /income|refund|interest/.test(et) ? 'income' : /opening/.test(et) ? 'accounts' : /correction|reversal/.test(et) ? 'activity' : 'expense');
