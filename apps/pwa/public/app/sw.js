// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Service worker (CORE-9; WP12): caches the application shell, so the app opens offline, and the header logo. API responses,
// the catalog and the session are never cached here; the Owner's offline data is kept by the page itself (offline.js) and
// wiped at sign-out. The logo is kept under one key in its own cache 'bnx-logo', which the page deletes at sign-out; the
// previews of the logo screen (/app/logo?id=...) are never kept.
const VERSION = 'bnx-shell-V2.0-R02';
const LOGO = 'bnx-logo';
const SHELL = ['/app/', '/app/index.html', '/app/app.css', '/app/js/main.js', '/app/js/api.js', '/app/js/i18n.js', '/app/js/render.js', '/app/js/queue.js',
  '/app/js/offline.js', '/app/js/fields.js', '/app/js/field_check.js', '/app/js/field_rules.js',
  '/app/fonts/dm-serif-display-latin-400-normal.woff2', '/app/fonts/dm-serif-display-latin-ext-400-normal.woff2',
  '/app/fonts/source-sans-3-latin-400-normal.woff2', '/app/fonts/source-sans-3-latin-ext-400-normal.woff2',
  '/app/fonts/source-sans-3-latin-600-normal.woff2', '/app/fonts/source-sans-3-latin-ext-600-normal.woff2',
  '/app/i18n/en.json', '/app/i18n/zh-Hans.json', '/app/menu.json', '/app/manifest.webmanifest', '/app/manifest.zh-Hans.webmanifest', '/app/icon.svg'];

self.addEventListener('install', (e) => { e.waitUntil(caches.open(VERSION).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting())); });
self.addEventListener('activate', (e) => {
  e.waitUntil(caches.keys().then((ks) => Promise.all(ks.filter((k) => k !== VERSION && k !== LOGO).map((k) => caches.delete(k))))
    .then(() => self.clients.claim()));
});
function logo(e, u) {
  if (u.searchParams.has('id')) return;                          // a preview on the logo screen: network only
  const key = new Request('/app/logo');
  e.respondWith(fetch(e.request).then((r) => {
    if (r.ok) { const copy = r.clone(); caches.open(LOGO).then((c) => c.put(key, copy)); }
    else if (r.status === 404 || r.status === 401) caches.open(LOGO).then((c) => c.delete(key));   // none active, or signed out
    return r;
  }).catch(() => caches.open(LOGO).then((c) => c.match(key)).then((m) => m || new Response('', { status: 404 }))));
}
self.addEventListener('fetch', (e) => {
  const u = new URL(e.request.url);
  if (e.request.method !== 'GET' || u.origin !== self.location.origin || !u.pathname.startsWith('/app/') || u.pathname === '/app/config.json') return;
  if (u.pathname === '/app/logo') { logo(e, u); return; }
  // network first (a deploy shows at once); the cached shell only when the network fails
  e.respondWith(fetch(e.request).then((r) => {
    if (r.ok) { const copy = r.clone(); caches.open(VERSION).then((c) => c.put(e.request, copy)); }
    return r;
  }).catch(() => caches.match(e.request, { ignoreSearch: true }).then((m) => m || caches.match('/app/index.html'))));
});
