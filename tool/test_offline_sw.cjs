'use strict';

const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const path = require('node:path');
const {test} = require('node:test');
const vm = require('node:vm');

const source = readFileSync(path.join(__dirname, '../web/offline_sw.js'), 'utf8');
const scope = 'https://example.test/app/';
const family = 'https://fonts.gstatic.com/s/notosans/';

test('only the top-level Pulse update page can request activation', async () => {
  let onMessage;
  let requested = 0;
  const self = {
    registration: {scope},
    addEventListener(type, handler) {
      if (type === 'message') onMessage = handler;
    },
    async skipWaiting() { requested++; },
  };
  vm.runInNewContext(source, {self, URL});
  const page = {type: 'window', url: scope + 'update.html', frameType: 'top-level'};
  const apply = (source, data = 'pulse:apply-update') => {
    let task;
    onMessage({source, data, waitUntil(promise) { task = promise; }});
    return task;
  };
  for (const other of [null, {...page, type: 'worker'}, {...page, frameType: 'nested'},
    {...page, url: scope}, {...page, url: 'https://other.test/app/update.html'}]) {
    assert.equal(apply(other), undefined);
  }
  assert.equal(apply(page, 'unrelated'), undefined);
  assert.equal(requested, 0);
  await apply(page);
  assert.equal(requested, 1);
});

function dispatch(url, options, hasFont = true) {
  let onFetch;
  const self = {
    registration: {scope},
    addEventListener(type, handler) {
      if (type === 'fetch') onFetch = handler;
    },
  };
  const caches = {
    async open(name) {
      assert.ok(name.startsWith('pulse-shell:/app/:'));
      return {match: key => {
        assert.equal(key, scope + 'offline-fonts/NotoSans.woff2');
        return hasFont ? 'bundled' : undefined;
      }};
    },
  };
  vm.runInNewContext(source, {self, URL, caches, fetch: req => 'fetch ' + req.url});
  let response;
  onFetch({request: new Request(url, options), respondWith: value => { response = value; }});
  return response;
}

test('explicit web version checks bypass the installed shell', () => {
  assert.equal(dispatch(scope + 'version.json?check=1700000000000'), undefined);
});

test('offline Noto Sans survives engine revisions and cache parameters', async () => {
  for (const name of ['v37/old.woff2', 'v38/new.woff2?rev=42', 'v99/other.woff2']) {
    assert.equal(await dispatch(family + name), 'bundled');
  }
});

test('an unavailable fallback leaves the original request intact', async () => {
  const url = family + 'v39/new.woff2';
  assert.equal(await dispatch(url, {}, false), 'fetch ' + url);
});

test('only public GET requests for the exact Noto Sans family are eligible', () => {
  for (const url of [
    'https://fonts.gstatic.com/s/notosansjp/v37/a.woff2',
    'https://example.test/s/notosans/v37/a.woff2',
    'https://fonts.gstatic.com:444/s/notosans/v37/a.woff2',
    'http://fonts.gstatic.com/s/notosans/v37/a.woff2',
    family + 'v37/other.woff',
    family + 'v37/other?font=.woff2',
    scope + 'api/v1/users/me',
  ]) assert.equal(dispatch(url), undefined, url);
  for (const options of [
    {method: 'POST'},
    {headers: {Range: 'bytes=0-8'}},
    {headers: {Authorization: 'private'}},
  ]) assert.equal(dispatch(family + 'v37/a.woff2', options), undefined);
});

test('installation retries only failed assets and never accepts an invalid digest', async () => {
  const {createHash, webcrypto} = require('node:crypto');
  const digest = text => createHash('sha256').update(text).digest('hex');
  const manifest = JSON.stringify({'index.html': digest('shell'), 'main.dart.js': digest('code')});
  for (const permanent of [false, true]) {
    const attempts = new Map();
    const stored = new Set();
    let install;
    const self = {registration: {scope}, addEventListener(name, fn) {
      if (name === 'install') install = fn;
    }};
    const caches = {open: async () => ({put: async (url, response) => {
      assert.equal(response.headers.has('content-encoding'), false);
      assert.equal(response.headers.has('content-length'), false);
      if (url.endsWith('.js')) {
        assert.equal(response.headers.get('content-type'), 'text/javascript');
        assert.equal(await response.text(), 'code');
      } else {
        assert.equal(await response.text(), 'shell');
      }
      stored.add(url);
    }})};
    async function fetch(url) {
      const path = url.slice(scope.length);
      const n = (attempts.get(path) ?? 0) + 1;
      attempts.set(path, n);
      if (path === 'pwa_assets.json') return new Response(manifest);
      if (path === 'index.html') return new Response('shell');
      assert.equal(path, 'main.dart.js');
      const response = new Response(permanent || n === 1 ? 'incomplete' : 'code', {
        headers: {'content-encoding': 'gzip', 'content-length': '128', 'content-type': 'text/javascript'},
      });
      response.clone = () => { throw Error('Do not duplicate the response stream'); };
      return response;
    }
    vm.runInNewContext(source.replace('__PULSE_VERSION__', digest(manifest)), {
      self, caches, fetch, URL, TextDecoder, Headers, Response, crypto: webcrypto, setTimeout: fn => fn(),
    });
    let ready;
    install({waitUntil: promise => { ready = promise; }});
    if (permanent) await assert.rejects(ready, /Incomplete release/);
    else await ready;
    assert.equal(attempts.get('pwa_assets.json'), 1);
    assert.equal(attempts.get('index.html'), 1);
    assert.equal(attempts.get('main.dart.js'), permanent ? 3 : 2);
    assert.equal(stored.has(scope + 'main.dart.js'), !permanent);
  }
});

const checkOfflineAssets = require('./pwa_asset_check.cjs');

// Exercise exactly the function passed to page.evaluate, with no disk-backed
// Blob support. Keep CacheStorage and the service worker response independent.
async function probe({cached = 'bundle', served = 'bundle', brokenBody = false} = {}) {
  const {createHash, webcrypto} = require('node:crypto');
  const calls = [];
  const hash = createHash('sha256').update('bundle').digest('hex');
  function response(value, source) {
    if (value === null) return undefined;
    return {
      status: 200, ok: true,
      blob() { throw new TypeError('Failed to fetch'); },
      async arrayBuffer() {
        calls.push(source);
        if (source === 'fetch' && brokenBody) throw new TypeError('Failed to fetch');
        return new TextEncoder().encode(value).buffer;
      },
    };
  }
  const check = vm.runInNewContext('(' + checkOfflineAssets.toString() + ')', {
    document: {baseURI: scope},
    location: {pathname: '/app/reports/turnover'},
    navigator: {serviceWorker: {controller: {}}},
    URL, crypto: webcrypto,
    caches: {
      has: async key => key === 'release-1',
      open: async key => {
        assert.equal(key, 'release-1');
        return {match: async url => {
          assert.equal(url, scope + 'main.dart.js');
          return response(cached, 'cache');
        }};
      },
    },
    fetch: async url => {
      assert.equal(url, scope + 'main.dart.js');
      return response(served, 'fetch');
    },
  });
  assert.equal(await check({shell: 'release-1', entries: [['main.dart.js', hash]]}), 1);
  return calls;
}

test('verified offline code needs no Blob or retry, including on a deep link', async () => {
  assert.deepEqual(await probe(), ['cache', 'fetch']);
});

test('an absent or corrupt entry cannot pass via a good network response', async () => {
  await assert.rejects(probe({cached: null}), /CacheStorage, response, HTTP -: Missing entry/);
  await assert.rejects(probe({cached: 'wrong'}), /CacheStorage, digest, HTTP 200: SHA-256 mismatch/);
});

test('cached content never hides an unreadable, empty or wrong worker response', async () => {
  await assert.rejects(probe({brokenBody: true}), /fetch, body, HTTP 200: Failed to fetch/);
  await assert.rejects(probe({served: ''}), /fetch, body, HTTP 200: Empty response/);
  await assert.rejects(probe({served: '<html>'}), /fetch, digest, HTTP 200: SHA-256 mismatch/);
});
