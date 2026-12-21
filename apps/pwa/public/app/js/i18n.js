// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Bilingual catalogs (OR-U-06, OR-U-08): internal keys are English; the language changes display text only, never an
// identity, a balance or a calculation. The choice is a per-viewer convenience kept in localStorage when it is available.
// One language at a time (Owner 2026-12-21, BR-GEN-2): a screen shows the chosen language only, never both side by side.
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
  // the installable app's name follows the language too (one manifest per language)
  const man = document.querySelector('link[rel=manifest]');
  if (man) man.setAttribute('href', lang === 'en' ? '/app/manifest.webmanifest' : '/app/manifest.zh-Hans.webmanifest');
  try { localStorage.setItem('bnx.lang', lang); } catch { /* private mode: per page only */ }
}

export const current = () => lang;
export const other = () => (lang === 'en' ? 'zh' : 'en');
export function t(key, vars = {}) {
  const s = dict[key] ?? fallback[key] ?? key;
  return s.replace(/\{(\w+)\}/g, (_, k) => (vars[k] ?? `{${k}}`));
}
export const has = (key) => key in dict || key in fallback;
// a field path from the Gateway ($.a.b or a.b) is named by its last part, in the chosen language
const fieldName = (f) => label(String(f || '?').replace(/^\$\./, '').split('.').pop().replace(/\[\d+\]$/, ''));
export function errorText(e) {
  const code = e && e.code ? e.code : 'INTERNAL';
  return has(`error.${code}`) ? t(`error.${code}`, { field: fieldName(e.field) }) : t('error.generic', { code });
}
// field labels: an explicit catalog key; otherwise (a key no catalog names yet) word by word from the word list, so that a
// Chinese screen never falls back to an English key; in English the key made readable
export function label(name) {
  if (has(`field.${name}`)) return t(`field.${name}`);
  if (lang === 'en') return name.replace(/_/g, ' ');
  return name.split('_').map((w) => (has(`word.${w}`) ? t(`word.${w}`) : w)).join('');
}
// a coded value (a status, a kind, true/false) in the chosen language; anything else (an amount, a name the household
// typed, an id) is returned unchanged. words: also translate an unlisted status word by word
const CODE = /^[A-Za-z][A-Za-z0-9_]*$/;
export function value(v, { words = false } = {}) {
  if (lang === 'en') return v;
  const s = String(v);
  if (typeof v === 'boolean' || CODE.test(s)) {
    if (has(`value.${s}`)) return t(`value.${s}`);
    if (words && CODE.test(s)) return s.toLowerCase().split('_').map((w) => (has(`word.${w}`) ? t(`word.${w}`) : w)).join('');
  }
  return v;
}
// a catalog entry's description: the Chinese text of the PWA catalog; in English the Core's own description
export const taskDesc = (fn, fallback) => (lang === 'en' ? fallback : (dict[`taskdesc.${fn}`] || ''));
// a record that carries a name in both languages (name_en + name_zh, title_en + title_zh, x + x_zh) shows one of them,
// the chosen language's, under the common key; the other language's column is not shown (falls back when it is empty)
const PAIRS = [[/^(.*)_en$/, (b) => [`${b}_en`, `${b}_zh`]], [/^(.*)_zh$/, (b) => [`${b}_en`, `${b}_zh`]]];
export function localize(r) {
  if (!r || typeof r !== 'object' || Array.isArray(r)) return r;
  const out = {}, done = new Set();
  for (const k of Object.keys(r)) {
    if (done.has(k)) continue;
    let m = null, en = null, zh = null, base = null;
    for (const [re] of PAIRS) if ((m = re.exec(k))) break;
    if (m) { base = m[1]; en = `${base}_en`; zh = `${base}_zh`; if (!(en in r) && (base in r)) en = base; }
    else if (`${k}_zh` in r) { base = k; en = k; zh = `${k}_zh`; }
    if (base !== null && en in r && zh in r) {
      const a = r[en], b = r[zh];
      out[base] = lang === 'en' ? (a ?? b) : (b === null || b === undefined || b === '' ? a : b);
      done.add(en); done.add(zh);
    } else out[k] = r[k];
  }
  return out;
}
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
