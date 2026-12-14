// Run with Node, Playwright, Chrome and a complete build/web release.
// The origin is isolated. No API requests are allowed to leave localhost.
const {createHash} = require('node:crypto');
const checkOfflineAssets = require('./pwa_asset_check.cjs');
const { chromium } = require('playwright');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const fs = require('node:fs/promises');
const assert = require('node:assert/strict');
const root = path.resolve(__dirname, '../build/web');
const mime = {'.wasm':'application/wasm','.js':'application/javascript','.html':'text/html',
  '.woff2':'font/woff2','.png':'image/png','.json':'application/json','.ttf':'font/ttf'};
const base = require('node:fs').readFileSync(path.join(root,'index.html'),'utf8').match(/<base href="([^"]+)"/)[1];
const otherPages = ['jkh', 'jkh/', 'jkh/meters', 'org/example', 'example-company',
  'privacy', 'support', 'terms', 'aglarov/oauth2-redirect', 'private_docs/example'];
let manifestRequests = 0;
const server = http.createServer(async (req,res) => {
  const filename = decodeURIComponent(new URL(req.url, 'http://localhost').pathname).slice(base.length);
  // A transient deployment failure must not require a manual reload.
  if (filename === 'pwa_assets.json' && ++manifestRequests === 1) {
    res.writeHead(503, {'Cache-Control': 'no-store'});
    return res.end();
  }
  if (otherPages.includes(filename)) {
    res.writeHead(200, {'Content-Type':'text/html', 'Cache-Control':'no-store'});
    res.end('<link rel="icon" href="data:,"><title>' + filename + '</title>');
    return;
  }
  const file = path.resolve(root,filename || 'index.html');
  try {
    if(!file.startsWith(root+path.sep)) throw Error('Bad path');
    const data = await fs.readFile(file);
    res.writeHead(200,{'Content-Type':mime[path.extname(file)] || 'application/octet-stream','Cache-Control':'no-store'});
    res.end(data);
  } catch {
    res.writeHead(404); res.end();
  }
});
(async () => {
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
  // PWA_PROFILE_ROOT can point to a small disposable volume. Never open
  // an existing browser profile, including for the corruption check below.
  const profileRoot = process.env.PWA_PROFILE_ROOT || os.tmpdir();
  const profile = await fs.mkdtemp(path.join(profileRoot, 'pulse-pwa-test-'));
  const launch = () => chromium.launchPersistentContext(profile,{channel:'chrome',headless:true,
    args:['--enable-unsafe-swiftshader','--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1']});
  let context;
  try {
    const errors = [];
    const openPage = async () => {
      const page = await context.newPage();
      page.setDefaultTimeout(75000);
      page.on('pageerror', err => errors.push(err.stack));
      page.on('requestfailed', req=>{
        if (/^https:\/\/fonts\.gstatic\.com\/s\/roboto\//.test(req.url())) errors.push(req.url());
        const resource = new URL(req.url());
        if (resource.hostname === '127.0.0.1' && /\.(js|wasm)$/.test(resource.pathname)) {
          console.warn('Asset request failed', resource.pathname, req.failure()?.errorText);
        }
      });
      page.on('console', msg=>{ if (msg.type()==='error') console.warn(msg.text().slice(0,200)); });
      return page;
    };
    context = await launch();
    let page = await openPage();
    const url = 'http://127.0.0.1:' + server.address().port + base;
    const frame = async () => page.waitForFunction(()=>!document.getElementById('loading-splash') && !!document.querySelector('flutter-view'));
    await page.goto(url);
    await frame();
    await page.waitForFunction(()=>navigator.serviceWorker.controller !== null);
    assert(manifestRequests >= 2, "Installer did not retry the manifest");
    const data = await fs.readFile(path.join(root, 'pwa_assets.json'));
    const manifest = JSON.parse(data);
    const version = createHash('sha256').update(data).digest('hex');
    const shell = 'pulse-shell:' + new URL(url).pathname + ':' + version;
    const entries = Object.entries(manifest);
    const count = await page.evaluate(async shell => {
      if (!await caches.has(shell)) throw Error('Wrong release cache');
      return (await (await caches.open(shell)).keys()).length;
    }, shell);
    assert.equal(count, entries.length);
    const critical = ['sqlite3.wasm', 'drift_worker.js', 'canvaskit/canvaskit.wasm', 'main.dart.js']
        .map(name => [name, manifest[name]]);
    // Check navigations after activation, when a root-scoped worker would
    // otherwise replace the resident app and public pages with its index.
    const other = await openPage();
    for (const name of otherPages) {
      const response = await other.goto(url + name + '?from=pwa');
      assert.equal(response.fromServiceWorker(), false, name);
      assert.equal(await other.title(), name);
    }
    await other.close();
    await context.setOffline(true);
    for (const route of [url, url + 'reports/turnover']) {
      const response = await page.goto(route);
      assert(response.fromServiceWorker());
      await frame();
      assert.equal(await page.evaluate(checkOfflineAssets, {shell, entries: critical}), critical.length);
    }
    assert(await page.evaluate(async () => fetch(new URL('api/v1/users/me',document.baseURI)).then(()=>false,()=>true)));
    // Shut down both processes. A reload alone could still use a live worker.
    await context.close();
    await new Promise(resolve => server.close(resolve));
    context = await launch();
    await context.setOffline(true);
    page = await openPage();
    const cold = await page.goto(url);
    assert(cold.fromServiceWorker());
    await frame();
    assert.equal(await page.evaluate(checkOfflineAssets, {shell, entries}), count);
    console.log('PASS: cold offline SHA-256 checks from CacheStorage and fetch for', count, 'assets');
    assert(await page.evaluate(async () => {
      const wasm = await fetch(new URL('sqlite3.wasm', document.baseURI));
      return wasm.ok && WebAssembly.validate(await wasm.arrayBuffer());
    }));
    // Exercise the installed worker with two engine versions after the
    // origin and Chrome have both restarted. The remote host is unreachable.
    const fonts = await page.evaluate(async () => {
      const probes = [
        'https://fonts.gstatic.com/s/notosans/v37/old.woff2',
        'https://fonts.gstatic.com/s/notosans/v99/new.woff2?rev=2',
      ];
      return Promise.all(probes.map(async address => {
        const response = await fetch(address);
        const bytes = await response.arrayBuffer();
        const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes));
        return {
          ok: response.ok,
          format: new TextDecoder().decode(bytes.slice(0, 4)),
          sha256: [...hash].map(b => b.toString(16).padStart(2, '0')).join(''),
        };
      }));
    });
    for (const font of fonts) {
      assert.equal(font.ok, true);
      assert.equal(font.format, 'wOF2');
      assert.equal(font.sha256, manifest['offline-fonts/NotoSans.woff2']);
    }
    assert.deepEqual(errors,[]);
    // Negative control in this disposable profile, after all startup checks.
    // A cached HTTP 200 containing different code must never pass verification.
    await page.evaluate(async shell => {
      const cache = await caches.open(shell);
      await cache.put(new URL('main.dart.js', document.baseURI), new Response('/* truncated */'));
    }, shell);
    await assert.rejects(
      page.evaluate(checkOfflineAssets, {shell, entries: [['main.dart.js', manifest['main.dart.js']]]}),
      /main\.dart\.js, CacheStorage, digest, HTTP 200: SHA-256 mismatch/,
    );
    console.log('PASS: rejected corrupt main.dart.js in disposable profile');
    console.log('PASS:',count,'precached files, separate resident and public pages, offline reload, deep link, Wasm, first frame, no API fallback, offline Chrome restart');
  } finally {
    if (context) await context.close();
    if (server.listening) server.close();
    await fs.rm(profile, {recursive:true,force:true,maxRetries:3});
  }
})().catch(e=>{console.error(e); process.exitCode=1;});
