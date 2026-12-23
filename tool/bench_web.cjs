// node tool/bench_web.cjs <bench_web_build.py destination> staff|resident [pairs=10]
// One isolated Chrome per observation, one cold navigation and one reload.
// No production calls, signed-in profiles, modified app code or cache clearing.
// RSS on macOS/Linux sums renderers of this test browser (shared pages may
// be counted repeatedly). Browser/GPU processes are deliberately excluded.
const { chromium } = require('playwright');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');
const { setTimeout: sleep } = require('node:timers/promises');
const { createHash } = require('node:crypto');
const { gzipSync } = require('node:zlib');
const run = promisify(execFile);
const [, , directory, app, count = '10'] = process.argv;
const pairs = Number(count);
assert(directory && ['staff', 'resident'].includes(app) && Number.isInteger(pairs) && pairs > 0);
const root = path.resolve(directory, app);
const base = app === 'resident' ? '/jkh/' : '/';
const viewport = { width: 1365, height: 768 };
const mime = { '.js':'application/javascript', '.wasm':'application/wasm', '.json':'application/json',
  '.html':'text/html', '.css':'text/css', '.svg':'image/svg+xml', '.png':'image/png', '.ttf':'font/ttf',
  '.otf':'font/otf', '.woff2':'font/woff2' };

function serve(sites) {
  return http.createServer((request, response) => {
    const url = new URL(request.url, 'http://127.0.0.1');
    const site = sites[request.headers.host];
    if (!site || !url.pathname.startsWith(base)) return response.writeHead(404).end();
    const relative = decodeURIComponent(url.pathname.slice(base.length)) || 'index.html';
    const file = path.resolve(site, relative);
    if (!file.startsWith(site + path.sep)) return response.writeHead(404).end();
    fs.readFile(file, (err, body) => {
      if (err) return response.writeHead(404).end();
      response.writeHead(200, {
        'Content-Type': mime[path.extname(file)] || 'application/octet-stream',
        'Content-Length': body.length,
        'Content-Security-Policy': "connect-src 'self' blob: data:; img-src 'self' blob: data:; font-src 'self' data:; frame-src 'self'",
        'Cache-Control': relative === 'index.html' ? 'no-cache' : 'public,max-age=3600',
      }).end(body);
    });
  });
}

async function rss(cdp) {
  const { processInfo } = await cdp.send('SystemInfo.getProcessInfo');
  const ids = processInfo.filter(p => p.type === 'renderer').map(p => p.id);
  assert(ids.length, 'Chrome renderer missing');
  const { stdout } = await run('ps', ['-o', 'rss=', '-p', ids.join(',')]);
  const sizes = stdout.trim().split(/\s+/).map(Number);
  assert(sizes.length && sizes.every(x => x > 0), 'RSS unavailable');
  return { rssMiB: sizes.reduce((a,b) => a+b) / 1024,
    largestRendererMiB: Math.max(...sizes) / 1024, renderers: sizes.length };
}

async function startup(page, cdp, url, phase) {
  let peak = 0, largestPeak = 0;
  let active = true;
  const monitor = (async () => {
    while (active) {
      const mem = await rss(cdp);
      peak = Math.max(peak, mem.rssMiB);
      largestPeak = Math.max(largestPeak, mem.largestRendererMiB);
      await sleep(100);
    }
  })();
  let frame, memory;
  try {
    if (phase === 'cold') await page.goto(url, { waitUntil: 'commit' });
    else await page.reload({ waitUntil: 'commit' });
    await page.waitForFunction(() => window.__firstFlutterFrame > 0, null, {timeout: 30000});
    // Always use the same time relative to the engine event.
    await page.waitForFunction(() => performance.now() >= window.__firstFlutterFrame + 2000);
    memory = await rss(cdp);
    frame = await page.evaluate(() => ({
      frameMs: window.__firstFlutterFrame,
      heapMiB: performance.memory.usedJSHeapSize / 1048576,
      ready: !!document.querySelector('flutter-view') && !document.getElementById('loading-splash'),
      controlled: !!navigator.serviceWorker?.controller,
      parts: performance.getEntriesByType('resource').filter(r => r.name.endsWith('.part.js')).length,
    }));
    assert(frame.ready, 'No Flutter view or splash is still visible');
    if (app === 'staff') assert(frame.controlled, 'PWA did not finish installing');
  } finally {
    active = false;
    await monitor;
  }
  return {phase, ...frame, ...memory, peakMiB: Math.max(peak, memory.rssMiB),
    largestPeakMiB: Math.max(largestPeak, memory.largestRendererMiB)};
}

async function sample(url) {
  const browser = await chromium.launch({channel: 'chrome', headless: true, args: [
    '--enable-unsafe-swiftshader', '--enable-precise-memory-info', '--disable-background-networking',
    '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1',
  ]});
  try {
    const cdp = await browser.newBrowserCDPSession();
    const page = await browser.newPage({viewport, deviceScaleFactor: 1});
    const errors = [];
    page.on('pageerror', err => errors.push(err.message));
    await page.addInitScript(() => {
      window.addEventListener('flutter-first-frame', () => {
        window.__firstFlutterFrame = performance.now();
      }, {once: true});
    });
    const data = [];
    for (const phase of ['cold','reload']) data.push(await startup(page, cdp, url, phase));
    assert.deepEqual(errors, []);
    return {chrome: browser.version(), data};
  } finally {
    await browser.close();
  }
}

function bundle(variant) {
  const location = path.join(root, variant);
  const bytes = fs.readFileSync(path.join(location, 'main.dart.js'));
  const deferred = fs.readdirSync(location).filter(f => f.endsWith('.part.js'));
  return {
    sha256: createHash('sha256').update(bytes).digest('hex'),
    mainBytes: bytes.length, mainGzipBytes: gzipSync(bytes, {level: 9}).length,
    partsBytes: deferred.map(file => fs.statSync(path.join(location,file)).size),
  };
}

(async () => {
  const variants = ['before','after'];
  const results = {app, viewport, pairs, bundle: Object.fromEntries(variants.map(v => [v, bundle(v)])), runs: []};
  const servers = {};
  try {
    for (const variant of variants) {
      const sites = {};
      const server = servers[variant] = serve(sites);
      await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
      sites['127.0.0.1:' + server.address().port] = path.join(root, variant);
    }
    for (let pair = 1; pair <= pairs; ++pair) {
      for (const variant of pair % 2 ? variants : [...variants].reverse()) {
        const url = 'http://127.0.0.1:' + servers[variant].address().port + base;
        const {chrome, data} = await sample(url);
        results.chrome = chrome;
        for (const row of data) results.runs.push({pair, variant, ...row});
        fs.writeFileSync(path.join(root, 'results.json'), JSON.stringify(results, null, 2) + '\n');
        console.log(app, pair, variant, ...data.map(d => [d.phase,d.frameMs,d.rssMiB,d.peakMiB]));
      }
    }
  } finally {
    for (const server of Object.values(servers)) server.close();
  }
})().catch(err => {console.error(err); process.exitCode = 1;});
