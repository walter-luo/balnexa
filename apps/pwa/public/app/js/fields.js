// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// As-typed field rules in the PWA (BR-PWA-2, BR-PWA-6; WP12). Every input, select and text area carries data-field: a catalog
// parameter ("cmd_draft_create_transaction.amount") or a PWA field ("ui.filter"). Its rule class comes from the shared table
// (field_rules.js, the bytes the Gateway checks with). A keystroke or paste that can never become a valid value is refused at
// once and the rule's error text is shown under the field; the whole value is checked when the field is left and before the
// form is sent. The Gateway checks again whatever the client (BR-INT-3).
import { ruleFor, checkValue, prefixOk, hint, errorText, CLASSES } from './field_check.js';

const lang = () => (document.documentElement.lang === 'en' ? 'en' : 'zh');
const TYPED = new Set(['decimal', 'int', 're', 'text', 'date', 'month']);
// ISO 4217 minor units for the currencies a household is likely to hold; everything else has 2 (the database has the rule)
const SCALE = { JPY: 0, KRW: 0, VND: 0, CLP: 0, ISK: 0, UGX: 0, XAF: 0, XOF: 0, BHD: 3, KWD: 3, OMR: 3, JOD: 3, TND: 3, IQD: 3, LYD: 3 };
export const scaleOf = (currency) => (currency in SCALE ? SCALE[currency] : 2);

/** the rule class of an element, from its data-field */
export function classOf(el) {
  const f = el.dataset.field;
  return f ? (f.startsWith('ui.') ? ruleFor(f) : ruleFor(...splitField(f))) : null;
}
function splitField(f) { const i = f.indexOf('.'); return [f.slice(0, i), f.slice(i + 1)]; }

function opts(el) {
  const o = {};
  if (el.dataset.scale !== undefined && el.dataset.scale !== '') o.scale = Number(el.dataset.scale);
  if (el.dataset.unsigned) o.unsigned = true;
  return o;
}

function errBox(el) {
  let e = el.id ? document.getElementById(`${el.id}-err`) : null;
  if (!e) {
    e = document.createElement('p');
    e.className = 'f-err';
    e.setAttribute('aria-live', 'polite');
    if (el.id) e.id = `${el.id}-err`;
    (el.closest('.field') || el.parentElement || el).append(e);
    if (el.id) el.setAttribute('aria-describedby', [el.getAttribute('aria-describedby'), e.id].filter(Boolean).join(' '));
  }
  return e;
}
function show(el, cls, bad) {
  const box = errBox(el);
  box.textContent = bad ? errorText(cls, lang()) : '';
  if (bad) el.setAttribute('aria-invalid', 'true'); else el.removeAttribute('aria-invalid');
}

/** the whole value of a field: null when it is empty and not required, else checkValue's reason */
export function fieldReason(el) {
  const cls = el.dataset.rule;
  if (!cls || el.disabled || el.type === 'checkbox' || el.type === 'radio' || el.type === 'file' || el.dataset.json !== undefined) return null;
  const v = el.value;
  if (v === '') return el.required ? 'required' : null;
  const c = CLASSES[cls];
  if (!c || !TYPED.has(c.kind)) return null;
  return checkValue(cls, v, opts(el));
}

function wireOne(el) {
  if (el.dataset.wired) return;
  const cls = classOf(el);
  if (!cls) return;
  el.dataset.wired = '1';
  el.dataset.rule = cls;
  const c = CLASSES[cls];
  if (!c) return;
  if (c.kind === 'decimal' && !el.getAttribute('inputmode')) el.setAttribute('inputmode', 'decimal');
  if (c.kind === 'int' && !el.getAttribute('inputmode')) el.setAttribute('inputmode', 'numeric');
  if (c.upper) el.setAttribute('autocapitalize', 'characters');
  if (c.kind === 'text' && el.tagName !== 'SELECT' && !el.getAttribute('maxlength')) el.setAttribute('maxlength', String(c.max));
  if (el.tagName === 'SELECT' || el.type === 'checkbox' || el.type === 'radio' || el.type === 'file' || el.type === 'date' ||
      el.type === 'month' || el.type === 'hidden' || !TYPED.has(c.kind)) return;
  el.removeAttribute('pattern');              // the rule replaces the browser's pattern check, with bilingual text
  // the hint of the rule, once, unless the screen gives its own
  const fieldBox = el.closest('.field');
  if (fieldBox && !fieldBox.querySelector('.f-hint, .hint') && hint(cls, lang())) {
    const p = document.createElement('p');
    p.className = 'f-hint';
    p.textContent = hint(cls, lang());
    if (el.id) { p.id = `${el.id}-hint`; el.setAttribute('aria-describedby', [el.getAttribute('aria-describedby'), p.id].filter(Boolean).join(' ')); }
    el.insertAdjacentElement('afterend', p);
  }
  let good = el.value && prefixOk(cls, el.value, opts(el)) ? el.value : '';
  el.addEventListener('input', () => {
    let v = el.value;
    if (c.upper && v !== v.toUpperCase()) { const at = el.selectionStart; v = v.toUpperCase(); el.value = v; try { el.setSelectionRange(at, at); } catch { /* not a text input */ } }
    if (prefixOk(cls, v, opts(el))) { good = v; show(el, cls, false); return; }
    const at = Math.max(0, (el.selectionStart || v.length) - (v.length - good.length));
    el.value = good;                          // refused as typed: the last valid text stays (BR-PWA-2)
    try { el.setSelectionRange(at, at); } catch { /* not a text input */ }
    show(el, cls, true);
  });
  el.addEventListener('change', () => { show(el, cls, !!fieldReason(el) && el.value !== ''); });
}

/** wire every field under root; returns the elements that have no rule (the build test fails on any) */
export function wire(root) {
  const missing = [];
  for (const el of root.querySelectorAll('input, select, textarea')) {
    if (el.type === 'hidden') continue;
    if (!el.dataset.field) { missing.push(el); continue; }
    wireOne(el);
  }
  for (const f of root.querySelectorAll('form')) {
    if (f.dataset.wired) continue;
    f.dataset.wired = '1';
    // capture on the form runs before the screen's own submit handler: a value the rules refuse is never sent
    f.addEventListener('submit', (ev) => {
      let first = null;
      for (const el of f.querySelectorAll('[data-rule]')) {
        const r = fieldReason(el);
        if (r) { show(el, el.dataset.rule, true); first = first || el; }
      }
      if (first) { ev.preventDefault(); ev.stopImmediatePropagation(); first.focus(); }
    }, true);
  }
  return missing;
}

/** wire each screen as it is drawn */
export function observe(root) {
  wire(root);
  new MutationObserver(() => wire(root)).observe(root, { childList: true, subtree: true });
}

/** a confirmation for a risky action (BR-PWA-2); resolves true only on the confirm button */
export function confirmDialog({ title, body, confirm, cancel }) {
  return new Promise((resolve) => {
    const d = document.createElement('dialog');
    d.className = 'confirm';
    d.setAttribute('aria-labelledby', 'cf-title');
    const h = document.createElement('h2'); h.id = 'cf-title'; h.textContent = title;
    const p = document.createElement('p'); p.textContent = body;
    const no = document.createElement('button'); no.type = 'button'; no.textContent = cancel; no.className = 'cf-cancel';
    const yes = document.createElement('button'); yes.type = 'button'; yes.textContent = confirm; yes.className = 'primary cf-ok';
    const row = document.createElement('div'); row.className = 'actions'; row.append(no, yes);
    d.append(h, p, row);
    const done = (v) => { d.close(); d.remove(); resolve(v); };
    no.addEventListener('click', () => done(false));
    yes.addEventListener('click', () => done(true));
    d.addEventListener('cancel', (e) => { e.preventDefault(); done(false); });
    document.body.append(d);
    d.showModal();
    no.focus();                                 // the safe choice has the focus
  });
}
