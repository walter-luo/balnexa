// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Field rule checks (BR-PWA-6, BR-PWA-2, BR-INT-3): one implementation for the Gateway and the PWA. The Gateway refuses a
// value the table forbids before the database call, on REST and MCP alike (checkInput); the PWA blocks it as it is typed
// (prefixOk) and checks the whole value before it sends (checkValue). The table itself is generated into field_rules.js by
// tools/s4/field_rules.py. apps/pwa/public/app/js/field_check.js carries the same bytes (field_rules.py --check).
import { CLASSES, FIELDS } from './field_rules.js';

export { CLASSES, FIELDS };

const CTRL = /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/u;          // control characters (tab, LF, CR allowed in a text area)
const CTRL_LINE = /[\u0000-\u001f\u007f]/u;                                // a one-line field allows none
const DIGIT_RUN = /\p{Nd}(?:[ .\u002d\u2010-\u2015]?\p{Nd}){8}/u;          // 9+ digits: a SIN, card, account or phone number
const ID = /^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,127}$/;
const CHOICE = /^[\p{L}\p{N}][\p{L}\p{N}_./+:@ -]{0,79}$/u;

/** the rule class of an entry's parameter ('cmd_x', 'amount') or of a PWA field ('ui.filter'); null when the table has none */
export function ruleFor(entry, param) {
  const k = param === undefined ? entry : `${String(entry).replace(/^bnx\./, '')}.${param}`;
  return Object.prototype.hasOwnProperty.call(FIELDS, k) ? FIELDS[k] : null;
}

function decimalRe(c, scale, prefix, unsigned) {
  const dec = scale === undefined || scale === null ? c.dec : Math.min(c.dec, Number(scale));
  const sign = c.signed && !unsigned ? '-?' : '';
  const int = `(0|[1-9][0-9]{0,${c.int - 1}})`;
  if (prefix) return new RegExp(`^${sign}(${int}${dec > 0 ? `(\\.[0-9]{0,${dec}})?` : ''})?$`);
  return new RegExp(`^${sign}${int}${dec > 0 ? `(\\.[0-9]{1,${dec}})?` : ''}$`);
}

function realDate(y, m, d) {
  const t = new Date(Date.UTC(y, m - 1, d));
  return t.getUTCFullYear() === y && t.getUTCMonth() === m - 1 && t.getUTCDate() === d;
}

function textReason(c, v) {
  const n = Array.from(v).length;
  if (n < 1) return 'length';
  if (n > c.max) return 'length';
  if ((c.lines ? CTRL : CTRL_LINE).test(v)) return 'characters';
  if (!c.lead && /^\s/u.test(v)) return 'first';
  if (!c.digits && DIGIT_RUN.test(v)) return 'identifier';
  return null;
}

/** null when the value obeys the class, otherwise the reason: type, format, range, length, characters, first, identifier,
 *  duplicate. `opts.scale` narrows a MONEY value to a currency's decimals and `opts.unsigned` refuses its minus sign where a
 *  screen asks for a size only (PWA only; the database checks the scale and the sign rule of each command). */
export function checkValue(cls, v, opts = {}) {
  const c = CLASSES[cls];
  if (!c) return 'no_rule';
  switch (c.kind) {
    case 'decimal': {
      if (typeof v === 'number') { if (!Number.isFinite(v)) return 'format'; v = String(v); }
      if (typeof v !== 'string') return 'type';
      if (!decimalRe(c, opts.scale, false, opts.unsigned).test(v)) return 'format';
      if (c.positive && !(Number(v) > 0)) return 'range';
      if (c.max !== undefined && Number(v) > c.max) return 'range';
      return null;
    }
    case 'int': {
      if (typeof v === 'number') { if (!Number.isInteger(v)) return 'format'; v = String(v); }
      if (typeof v !== 'string' || !/^(0|[1-9][0-9]{0,17})$/.test(v)) return 'format';
      const n = BigInt(v);
      return n < BigInt(c.min) || n > BigInt(c.max) ? 'range' : null;
    }
    case 'date': {
      if (typeof v !== 'string') return 'type';
      const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(v);
      if (!m || !realDate(+m[1], +m[2], +m[3])) return 'format';
      return v < c.min || v > c.max ? 'range' : null;
    }
    case 'datetime': {
      if (typeof v !== 'string') return 'type';
      if (!/^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2}(\.\d{1,9})?)?(Z|[+-]\d{2}:?\d{2})$/.test(v) || !Number.isFinite(Date.parse(v.replace(' ', 'T')))) return 'format';
      const y = +v.slice(0, 4);
      return y < 1990 || y > 2099 ? 'range' : null;
    }
    case 'month': {
      if (typeof v !== 'string' || !/^\d{4}-(0[1-9]|1[0-2])$/.test(v)) return 'format';
      const y = +v.slice(0, 4);
      return y < 1990 || y > 2099 ? 'range' : null;
    }
    case 're':
      if (typeof v !== 'string') return 'type';
      return new RegExp(c.re).test(v) ? null : 'format';
    case 'text':
      if (typeof v !== 'string') return 'type';
      return textReason(c, v);
    case 'choice': {
      const one = (x) => typeof x === 'boolean' || (typeof x === 'number' && Number.isFinite(x)) || (typeof x === 'string' && CHOICE.test(x));
      if (Array.isArray(v)) {
        if (v.length > 100) return 'length';
        if (!v.every(one)) return 'format';
        return new Set(v.map((x) => JSON.stringify(x))).size === v.length ? null : 'duplicate';
      }
      return one(v) ? null : 'format';
    }
    case 'bool':
      return v === true || v === false || v === 'true' || v === 'false' ? null : 'format';
    case 'id':
      if (typeof v === 'number') return Number.isInteger(v) && v >= 0 ? null : 'format';
      return typeof v === 'string' && ID.test(v) ? null : 'format';
    case 'list': {
      if (!Array.isArray(v)) return 'type';
      if (v.length < c.min || v.length > c.max) return 'length';
      for (const x of v) { const r = checkValue(c.of, x); if (r) return r; }
      return new Set(v.map((x) => JSON.stringify(x))).size === v.length ? null : 'duplicate';
    }
    case 'token':
      if (typeof v === 'string') return Array.from(v).length > c.max ? 'length' : (CTRL.test(v) ? 'characters' : null);
      return null;                                     // a structured token: its inner fields get rows in the next revision
    default:                                           // any, file: the input schema and the database check them
      return null;
  }
}

/** true when `text` can still become a valid value as the person goes on typing (BR-PWA-2: the PWA blocks the keystroke
 *  otherwise). Only for the classes a person types; pickers, switches and app-filled values always answer true. */
export function prefixOk(cls, text, opts = {}) {
  const c = CLASSES[cls];
  if (!c || typeof text !== 'string') return true;
  switch (c.kind) {
    case 'decimal': return decimalRe(c, opts.scale, true, opts.unsigned).test(text) && (c.max === undefined || !(Number(text) > c.max));
    // a leading 0 is refused as typed; so is a lone 0 when the smallest allowed value is 1 or more (BR-PWA-2)
    case 'int': return (c.min >= 1 ? /^([1-9][0-9]*)?$/ : /^(0|[1-9][0-9]*)?$/).test(text) && text.length <= String(c.max).length;
    case 'date': return /^\d{0,4}(-\d{0,2}(-\d{0,2})?)?$/.test(text);
    case 'month': return /^\d{0,4}(-\d{0,2})?$/.test(text);
    case 're': return new RegExp(c.pre).test(text);
    case 'text': return text === '' || textReason(c, text) === null;
    default: return true;
  }
}

/** the Gateway's check of a whole input against the table: the first parameter the table refuses, or null. A parameter the
 *  table does not name is left to the input schema and the database; an absent or null value to the schema's `required`. */
export function checkInput(entry, input) {
  if (!input || typeof input !== 'object') return null;
  const fn = String(entry).replace(/^bnx\./, '');
  for (const k of Object.keys(input)) {
    if (k === 'idempotency_key') continue;
    const cls = ruleFor(fn, k);
    const v = input[k];
    if (!cls || v === null || v === undefined) continue;
    const reason = checkValue(cls, v);
    if (reason) return { field: k, rule: cls, reason };
  }
  return null;
}

/** the hint and the error text of a class in the PWA's language ('en' or 'zh-Hans') */
export function hint(cls, lang) { const c = CLASSES[cls]; return c ? c.hint[lang === 'en' ? 'en' : 'zh'] : ''; }
export function errorText(cls, lang) { const c = CLASSES[cls]; return c ? c.err[lang === 'en' ? 'en' : 'zh'] : ''; }
