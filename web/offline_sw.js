'use strict';

// The release script embeds the manifest hash so browsers also detect updates
// when only main.dart.js changed. Never activate an incomplete shell.
const version = '__PULSE_VERSION__';
const scope = self.registration.scope;
const prefix = 'pulse-shell:' + new URL(scope).pathname + ':';
const shell = prefix + version;
const url = path => new URL(path, scope).href;
async function sha256(bytes) {
  const hash = await crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, '0')).join('');
}

// A failed first install otherwise leaves the tab without offline support
// until the next navigation. Re-fetch only the failed resource and always
// check its hash before allowing this worker to take control.
async function installResource(load) {
  for (const delay of [350, 1200]) {
    try {
      return await load();
    } catch {
      await new Promise(resolve => setTimeout(resolve, delay));
    }
  }
  return load();
}

self.addEventListener('install', event => event.waitUntil((async () => {
  const files = await installResource(async () => {
    const manifest = await fetch(url('pwa_assets.json'), {cache:'no-store'});
    const bytes = await manifest.arrayBuffer();
    if (!manifest.ok || await sha256(bytes) !== version) throw Error('PWA manifest mismatch');
    return Object.entries(JSON.parse(new TextDecoder().decode(bytes)));
  });
  const cache = await installResource(() => caches.open(shell));
  async function load() {
    while (files.length) {
      const [name, hash] = files.pop();
      const key = url(name);
      if (!key.startsWith(scope)) throw Error('Invalid shell path');
      await installResource(async () => {
        const response = await fetch(key, {cache:'reload'});
        // Cache exactly the bytes that passed verification. Keeping the other
        // branch of a cloned network stream open fails for large JS/Wasm files
        // in Chromium under storage pressure. Fetch has already decoded gzip.
        const bytes = await response.arrayBuffer();
        if (!response.ok || response.redirected || await sha256(bytes) !== hash) {
          throw Error('Incomplete release: ' + name);
        }
        const headers = new Headers(response.headers);
        headers.delete('content-encoding');
        headers.delete('content-length');
        await cache.put(key, new Response(bytes, {headers}));
      });
    }
  }
  await Promise.all(Array.from({length: 4}, load));
  // Let open tabs finish using their existing build before activating updates.
})()));

// Only an explicit click on Pulse's update page may activate a waiting build.
// The install event must still finish verifying every asset successfully.
self.addEventListener('message', event => {
  if (event.data !== 'pulse:apply-update' || event.source?.type !== 'window' ||
      event.source.url !== url('update.html') || event.source.frameType !== 'top-level') return;
  event.waitUntil(self.skipWaiting());
});

self.addEventListener('activate', event => event.waitUntil((async () => {
  const names = await caches.keys();
  await Promise.all(names.filter(n => n.startsWith(prefix) && n !== shell).map(n => caches.delete(n)));
  await self.clients.claim();
})()));

self.addEventListener('fetch', event => {
  const req = event.request;
  if (req.method !== 'GET' || req.headers.has('range') || req.headers.has('authorization')) return;
  // Flutter changes the Noto Sans fallback URL between engine versions.
  // Match the exact origin and family, independently of version and query.
  const requestUrl = new URL(req.url);
  if (requestUrl.origin === 'https://fonts.gstatic.com' &&
      requestUrl.pathname.startsWith('/s/notosans/') &&
      requestUrl.pathname.endsWith('.woff2')) {
    event.respondWith((async () => {
      const asset = await (await caches.open(shell)).match(url('offline-fonts/NotoSans.woff2'));
      return asset || fetch(req);
    })());
    return;
  }
  if (!req.url.startsWith(scope)) return;
  const path = req.url.slice(scope.length).split('?')[0];
  // The installed shell contains its *own* version.json. Explicit update
  // checks must reach the server, including when a newer worker is waiting.
  if (path === 'version.json' && requestUrl.searchParams.has('check')) return;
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
