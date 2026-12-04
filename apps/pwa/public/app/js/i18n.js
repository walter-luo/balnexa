// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Bilingual catalogs (OR-U-06, OR-U-08): internal keys are English; the language changes display text only, never an
// identity, a balance or a calculation. The choice is a per-viewer convenience kept in localStorage when it is available.
const LANGS = { en: 'en', zh: 'zh-Hans' };
let lang = 'en', dict = {}, fallback = {};

function stored() {
  try { return localStorage.getItem('bnx.lang'); } catch { return null; }
}

export async function load(want) {
  const pick = want || stored() || ((navigator.language || '').toLowerCase().startsWith('zh') ? 'zh' : 'en');
  lang = LANGS[pick] ? pick : 'en';
  const get = async (l) => (await fetch(`/app/i18n/${LANGS[l]}.json`, { cache: 'no-cache' })).json();
  fallback = await get('en');
  dict = lang === 'en' ? fallback : await get(lang);
  document.documentElement.lang = LANGS[lang];
  try { localStorage.setItem('bnx.lang', lang); } catch { /* private mode: per page only */ }
}

export const current = () => lang;
export const other = () => (lang === 'en' ? 'zh' : 'en');
export function t(key, vars = {}) {
  const s = dict[key] ?? fallback[key] ?? key;
  return s.replace(/\{(\w+)\}/g, (_, k) => (vars[k] ?? `{${k}}`));
}
export const has = (key) => key in dict || key in fallback;
export function errorText(e) {
  const code = e && e.code ? e.code : 'INTERNAL';
  return has(`error.${code}`) ? t(`error.${code}`, { field: e.field || '?' }) : t('error.generic', { code });
}
// field labels: an explicit catalog key, else the English key made readable
export const label = (name) => (has(`field.${name}`) ? t(`field.${name}`) : name.replace(/_/g, ' '));
export const fmtDate = (d) => d;               // ISO dates are shown as stored: the day never shifts with the viewer's zone (C-02)
// R21 (ISS-20261125-034): a timestamp (date, time and an offset or Z) is shown in the viewer's own time zone, with the zone
// named, e.g. "2026-12-03 20:32 EST". Plain dates (YYYY-MM-DD) are never converted (C-02); anything else is returned unchanged.
const TS = /^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}(:?\d{2})?)$/;
export const isTimestamp = (v) => typeof v === 'string' && TS.test(v);
export function fmtTime(v) {
  if (!isTimestamp(v)) return v === null || v === undefined ? '' : String(v);
  const d = new Date(v.replace(' ', 'T').replace(/([+-]\d{2})$/, '$1:00'));
  if (Number.isNaN(d.getTime())) return v;
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-CA', { year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit',
    minute: '2-digit', hourCycle: 'h23', timeZoneName: 'short' }).formatToParts(d).map((x) => [x.type, x.value]));
  return `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute} ${p.timeZoneName}`;
}
