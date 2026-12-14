// Run with Node, Playwright, Chrome and a complete build/web release.
// The origin is isolated. No API requests are allowed to leave localhost.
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
const server = http.createServer(async (req,res) => {
  const filename = decodeURIComponent(new URL(req.url, 'http://localhost').pathname).slice(base.length);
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
  const profile = await fs.mkdtemp(path.join(os.tmpdir(), 'pulse-pwa-test-'));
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
    const count = await page.evaluate(async () => {
      const key = (await caches.keys()).find(k=>k.startsWith('pulse-shell:'));
      return (await (await caches.open(key)).keys()).length;
    });
    const manifest = JSON.parse(await fs.readFile(path.join(root,'pwa_assets.json'),'utf8'));
    assert.equal(count,Object.keys(manifest).length);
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
      const status = await page.evaluate(async () => Promise.all(
        ['sqlite3.wasm','drift_worker.js','canvaskit/canvaskit.wasm','main.dart.js'].map(async name=>{
          const response = await fetch(new URL(name,document.baseURI));
          return response.ok && (await response.blob()).size > 0;
        })));
      assert(status.every(Boolean));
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
    assert(await page.evaluate(async () => {
      const wasm = await fetch(new URL('sqlite3.wasm', document.baseURI));
      return wasm.ok && WebAssembly.validate(await wasm.arrayBuffer());
    }));
    const worker = await fs.readFile(path.join(root, 'offline_sw.js'), 'utf8');
    const fallback = worker.match(/https:\/\/fonts\.gstatic\.com\/s\/notosans\/[^']+\.woff2/);
    assert(fallback, 'Missing fallback font mapping');
    const fontSignature = await page.evaluate(async address => {
      const response = await fetch(address);
      return new TextDecoder().decode((await response.arrayBuffer()).slice(0, 4));
    }, fallback[0]);
    assert.equal(fontSignature, 'wOF2');
    assert.deepEqual(errors,[]);
    console.log('PASS:',count,'precached files, separate resident and public pages, offline reload, deep link, Wasm, first frame, no API fallback, offline Chrome restart');
  } finally {
    if (context) await context.close();
    if (server.listening) server.close();
    await fs.rm(profile, {recursive:true,force:true,maxRetries:3});
  }
})().catch(e=>{console.error(e); process.exitCode=1;});
