// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Bilingual catalogs (OR-U-06, OR-U-08): internal keys are English; the language changes display text only, never an
// identity, a balance or a calculation. The choice is a per-viewer convenience kept in localStorage when it is available.
// One language at a time (Owner 2026-12-21, BR-GEN-2): a screen shows the chosen language only, never both side by side.
const LANGS = { en: 'en', zh: 'zh-Hans' };
let lang = 'en', dict = {};

function stored() {
  try { return localStorage.getItem('bnx.lang'); } catch { return null; }
}

export async function load(want) {
  const pick = want || stored() || ((navigator.language || '').toLowerCase().startsWith('zh') ? 'zh' : 'en');
  lang = LANGS[pick] ? pick : 'en';
  const get = async (l) => (await fetch(`/app/i18n/${LANGS[l]}.json`, { cache: 'no-cache' })).json();
  dict = await get(lang);
  document.documentElement.lang = LANGS[lang];
  // the installable app's name follows the language too (one manifest per language)
  const man = document.querySelector('link[rel=manifest]');
  if (man) man.setAttribute('href', lang === 'en' ? '/app/manifest.webmanifest' : '/app/manifest.zh-Hans.webmanifest');
  try { localStorage.setItem('bnx.lang', lang); } catch { /* private mode: per page only */ }
  // the Gateway's own pages (sign-in errors) show the same language: a cookie with the choice only, no identity
  try { document.cookie = `bnx_lang=${lang}; Path=/; Max-Age=31536000; SameSite=Lax; Secure`; } catch { /* no cookies: browser language */ }
}

export const current = () => lang;
export const other = () => (lang === 'en' ? 'zh' : 'en');
// a key the chosen catalog lacks is never shown in the other language (PR #98 review P1-1): in Chinese the localized marker
// (AT-UI-01 keeps both catalogs on one key set, so this is a defect signal, not a normal path)
export function t(key, vars = {}) {
  let s = dict[key];
  if (s === undefined) {
    if (lang === 'en') s = key;
    else { untranslated('key', key); s = dict['app.untranslated'] ?? '（未翻译）'; }
  }
  return s.replace(/\{(\w+)\}/g, (_, k) => (vars[k] ?? `{${k}}`));
}
export const has = (key) => key in dict;              // in the chosen language's catalog
// A Chinese screen never falls back to English (ChatGPT review of PR #98, P1-1): a key no catalog names is shown as the
// localized "untranslated" marker, and the original key or code is kept beside it as data (code element). The catalog
// coverage test (AT-UI-04) fails the build for any catalog field, enum value or task description without a translation.
const missing = new Set();
function untranslated(kind, raw) {
  if (!missing.has(`${kind}:${raw}`)) { missing.add(`${kind}:${raw}`); console.warn(`bnx i18n: no ${lang} text for ${kind} ${raw}`); }
}
export const untranslatedSeen = () => [...missing];
// a field path from the Gateway ($.a.b, a.b, a[0].b) is named by its last part, in the chosen language
export const fieldPath = (f) => String(f || '?').replace(/^\$\./, '').replace(/\[\d+\]/g, '').split('.').filter(Boolean).pop() || '?';
export const fieldName = (f) => label(fieldPath(f));
export function errorText(e) {
  const code = e && e.code ? e.code : 'INTERNAL';
  return has(`error.${code}`) ? t(`error.${code}`, { field: fieldName(e.field) }) : t('error.generic', { code });
}
const words = (s) => s.toLowerCase().split('_').filter(Boolean);
const wordsKnown = (s) => words(s).every((w) => has(`word.${w}`));
// field labels: an explicit catalog key; else, in Chinese, word by word when every word is in the word list, else the
// localized marker; in English the key made readable
// whether label(name) names the field in the chosen language (false: it shows the localized marker)
// A key that is itself a code (a module, a policy class, a currency code: { "CAD": ..., "KEEP": ... }) is named like the code.
const CCY = /^[A-Z]{3}$/;
export const labelKnown = (name) => lang === 'en' || has(`field.${name}`) || has(`value.${name}`) || CCY.test(String(name)) || wordsKnown(String(name));
export function label(name) {
  if (has(`field.${name}`)) return t(`field.${name}`);
  if (has(`value.${name}`) && lang !== 'en') return t(`value.${name}`);
  if (CCY.test(String(name))) return String(name);
  if (lang === 'en') return String(name).replace(/_/g, ' ');
  if (wordsKnown(String(name))) return words(String(name)).map((w) => t(`word.${w}`)).join('');
  untranslated('field', name);
  return t('app.untranslated_field');
}
// a system code (a status, a kind, true/false) in the chosen language. code(v) answers { text, known }: known is false only
// for a code the Chinese catalog does not name, and then text is the localized marker (the caller shows the raw code as data).
// words: also translate an unlisted code word by word when every word is known. Only callers that know the value is a code
// (by its column or schema, never by its content) use this; anything a person typed is shown as typed.
const CODE = /^[A-Za-z][A-Za-z0-9_]*$/;
export function code(v, { words: byWords = false } = {}) {
  const s = String(v);
  if (lang === 'en') return { text: s, known: true };
  if (has(`value.${s}`)) return { text: t(`value.${s}`), known: true };
  if (byWords && CODE.test(s) && wordsKnown(s)) return { text: words(s).map((w) => t(`word.${w}`)).join(''), known: true };
  untranslated('value', s);
  return { text: t('app.untranslated_value'), known: false };
}
export const value = (v, o) => code(v, o).text;
// a catalog entry's description: the Chinese text of the PWA catalog; in English the Core's own description; a Chinese
// description that is missing is said so in Chinese, never left out silently
// a generated placeholder ("command x", "query x") only repeats the task's own name: no description in either language
export const PLACEHOLDER_DESC = /^(command|query) [a-z0-9_]+$/;
export function taskDesc(fn, fallback) {
  if (!fallback || PLACEHOLDER_DESC.test(fallback.trim())) fallback = '';
  if (lang === 'en') return fallback;
  if (dict[`taskdesc.${fn}`]) return dict[`taskdesc.${fn}`];
  if (!fallback) return '';
  untranslated('taskdesc', fn);
  return t('app.untranslated_desc');
}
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
