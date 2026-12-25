// Copyright 2026 Walter Luo
// SPDX-License-Identifier: Apache-2.0
// Service worker (CORE-9; WP12): caches the application shell, so the app opens offline, and the header logo. API responses,
// the catalog and the session are never cached here; the Owner's offline data is kept by the page itself (offline.js) and
// wiped at sign-out. The logo is kept under one key in its own cache 'bnx-logo', which the page deletes at sign-out; the
// previews of the logo screen (/app/logo?id=...) are never kept.
// One cache per shell (PR #98 review P1-4): VERSION is the release and a digest of the shell files (release_manifest.py R5
// sets it), so a changed file always installs into a new, complete cache; old and new files never share one. An install that
// fails part way deletes its cache and leaves the old worker and its cache in place. The fetch handler never writes the shell
// cache: offline, every file comes from the one complete cache of the worker that serves it.
const VERSION = 'bnx-shell-V2.0-R03-0f21665e755f';
const LOGO = 'bnx-logo';
const SHELL = ['/app/', '/app/index.html', '/app/app.css', '/app/js/main.js', '/app/js/shell.js', '/app/js/parts.js', '/app/js/screens.js', '/app/js/modules.js', '/app/js/family.js', '/app/js/number.js', '/app/js/api.js', '/app/js/i18n.js', '/app/js/render.js', '/app/js/queue.js',
  '/app/js/offline.js', '/app/js/fields.js', '/app/js/icons.js', '/app/js/reports.js', '/app/js/property.js', '/app/js/field_check.js', '/app/js/field_rules.js',
  '/app/fonts/dm-serif-display-latin-400-normal.woff2', '/app/fonts/dm-serif-display-latin-ext-400-normal.woff2',
  '/app/fonts/source-sans-3-latin-400-normal.woff2', '/app/fonts/source-sans-3-latin-ext-400-normal.woff2',
  '/app/fonts/source-sans-3-latin-600-normal.woff2', '/app/fonts/source-sans-3-latin-ext-600-normal.woff2',
  '/app/i18n/en.json', '/app/i18n/zh-Hans.json', '/app/menu.json', '/app/manifest.webmanifest', '/app/manifest.zh-Hans.webmanifest', '/app/icon.svg',
  '/app/img/home.webp', '/app/img/accounts.webp', '/app/img/add.webp', '/app/img/activity.webp', '/app/img/review.webp',
  '/app/img/reports.webp', '/app/img/menu.webp', '/app/img/settings.webp',
  '/app/img/t-temple.webp', '/app/img/t-tabernacle.webp', '/app/img/t-wagons.webp', '/app/img/t-sermon.webp', '/app/img/engraving.svg',
  '/app/img/w-town.webp', '/app/img/w-harvest.webp', '/app/img/w-lake.webp', '/app/img/icon-192.png'];

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(VERSION)
    .then((c) => c.addAll(SHELL.map((u) => new Request(u, { cache: 'reload' }))))       // from the network, never the HTTP cache
    .catch(async (err) => { await caches.delete(VERSION); throw err; })                 // interrupted: no half cache is left
    .then(() => self.skipWaiting()));
});
// the new worker takes over open pages at once; a page that was running the old shell is told, and asks its user to reload
// (main.js: a notice in the chosen language), so old and new files are never combined in one page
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
  // network first; the shell of this worker's own cache only when the network fails
  // (caches.match with cacheName never creates a cache, so a removed old cache is never brought back empty)
  e.respondWith(fetch(e.request).catch(() => caches.match(e.request, { cacheName: VERSION, ignoreSearch: true })
    .then((m) => m || caches.match('/app/index.html', { cacheName: VERSION }))
    .then((m) => m || Response.error())));
});
