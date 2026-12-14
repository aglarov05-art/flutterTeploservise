'use strict';

// Runs inside the Playwright page. Keep it independent of Node globals.
module.exports = async function checkOfflineAssets({shell, entries}) {
  if (!navigator.serviceWorker.controller) throw Error('Uncontrolled page');
  if (!await caches.has(shell)) throw Error('Missing release cache ' + shell);
  const cache = await caches.open(shell);

  async function verify(name, expected, source, load) {
    let stage = 'response';
    let status;
    try {
      const response = await load();
      if (!response) throw Error('Missing entry');
      status = response.status;
      if (!response.ok) throw Error('Invalid response');
      stage = 'body';
      // Chromium can spill a large response.blob() into a temporary file
      // and reject after HTTP 200. Hash the bytes directly, once per source.
      const bytes = await response.arrayBuffer();
      if (!bytes.byteLength) throw Error('Empty response');
      stage = 'digest';
      const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes));
      const hash = Array.from(digest, b => b.toString(16).padStart(2, '0')).join('');
      if (hash !== expected) throw Error('SHA-256 mismatch ' + hash);
    } catch (error) {
      throw Error(`Offline ${location.pathname}, ${name}, ${source}, ${stage}, HTTP ${status ?? '-'}: ${error.message}`);
    }
  }

  // Bound memory even for releases with multiple large Wasm runtimes.
  for (const [name, hash] of entries) {
    const url = new URL(name, document.baseURI).href;
    await verify(name, hash, 'CacheStorage', () => cache.match(url));
    await verify(name, hash, 'fetch', () => fetch(url));
  }
  return entries.length;
};
