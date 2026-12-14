'use strict';

// The release script embeds the manifest hash so browsers also detect updates
// when only main.dart.js changed. Never activate an incomplete shell.
const version = '__PULSE_VERSION__';
const scope = self.registration.scope;
const prefix = 'pulse-shell:' + new URL(scope).pathname + ':';
const shell = prefix + version;
const url = path => new URL(path, scope).href;
async function sha256(response) {
  const hash = await crypto.subtle.digest('SHA-256', await response.arrayBuffer());
  return Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, '0')).join('');
}

self.addEventListener('install', event => event.waitUntil((async () => {
  const manifest = await fetch(url('pwa_assets.json'), {cache:'no-store'});
  if (!manifest.ok || await sha256(manifest.clone()) !== version) throw Error('PWA manifest mismatch');
  const files = Object.entries(await manifest.json());
  const cache = await caches.open(shell);
  async function load() {
    while (files.length) {
      const [name, hash] = files.pop();
      const key = url(name);
      if (!key.startsWith(scope)) throw Error('Invalid shell path');
      const response = await fetch(key, {cache:'reload'});
      if (!response.ok || response.redirected || await sha256(response.clone()) !== hash) {
        throw Error('Incomplete release: ' + name);
      }
      await cache.put(key, response);
    }
  }
  await Promise.all(Array.from({length: 4}, load));
  // Let open tabs finish using their existing build before activating updates.
})()));

self.addEventListener('activate', event => event.waitUntil((async () => {
  const names = await caches.keys();
  await Promise.all(names.filter(n => n.startsWith(prefix) && n !== shell).map(n => caches.delete(n)));
  await self.clients.claim();
})()));

self.addEventListener('fetch', event => {
  const req = event.request;
  if (req.method !== 'GET' || req.headers.has('range') || req.headers.has('authorization')) return;
  // CanvasKit requests this specific fallback for Cyrillic and symbols.
  // Serve the original font from this release, including on a subpath.
  if (req.url === 'https://fonts.gstatic.com/s/notosans/v37/o-0mIpQlx3QUlC5A4PNB6Ryti20_6n1iPHjcz6L1SoM-jCpoiyD9A99Y41P6zHtY.woff2') {
    event.respondWith((async () => {
      const asset = await (await caches.open(shell)).match(url('offline-fonts/NotoSans.woff2'));
      return asset || fetch(req);
    })());
    return;
  }
  if (!req.url.startsWith(scope)) return;
  const path = req.url.slice(scope.length).split('?')[0];
  // Other applications, public pages and private responses share the host.
  // Their navigations must never resolve to the management app's cached HTML.
  if (/^(api|uploads|tiles|ws|health|download|private_docs|ollama|aglarov|org|_public_org|jkh|privacy|support|terms)(\/|$)/.test(path)) return;
  // Nginx resolves /{slug} to an organisation page or the SPA. Let the
  // server choose. The shell still handles /, /index.html and deep links.
  if (req.mode === 'navigate' && /^[^/]+\/?$/.test(path) && path !== 'index.html') return;
  event.respondWith((async () => {
    const cache = await caches.open(shell);
    const asset = await cache.match(req, {ignoreSearch: true});
    if (asset) return asset;
    if (req.mode === 'navigate' && (!path || !path.split('/').pop().includes('.'))) {
      const index = await cache.match(url('index.html'));
      if (index) return index;
    }
    return fetch(req);
  })());
});
