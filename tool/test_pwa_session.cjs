// Run via the sibling backend's scripts/test_pwa_session.sh.
// Each phase starts Chrome with the same isolated profile. Only the first process has a live server.
const { chromium } = require('playwright');
const assert = require('node:assert/strict');
const { PWA_PORT: port, PWA_PROFILE: profile, PWA_MARKER: marker } = process.env;
const online = process.argv[2] === 'online';
const settings = process.argv[2] === 'settings';
const openProfile = process.argv[2] === 'profile';
const url = 'http://127.0.0.1:' + port + '/';

// Bootstrap can use HTTP or WebSocket. The first login may already have
// downloaded the account, in which case the next login reuses its revision.
function observeBootstrap(page) {
  let accountId;
  const documentAccounts = new Set();
  const sections = new Map();
  const observe = data => {
    if (process.env.PWA_TRACE_SYNC && data?.sections) {
      console.log('Sync status counts', data.sections.accounts?.count, data.sections.payment_documents?.count);
    }
    if (!Array.isArray(data?.items)) return;
    if (process.env.PWA_TRACE_SYNC && ['accounts', 'payment_documents'].includes(data.section)) {
      console.log('Bootstrap counts', data.section, data.items.length);
    }
    sections.set(data.section, (sections.get(data.section) || 0) + data.items.length);
    if (data.section === 'accounts') {
      const account = data.items.find(a => a.fio === marker && a.account_number === '009314');
      if (account) accountId = account.id;
    } else if (data.section === 'payment_documents') {
      for (const doc of data.items) documentAccounts.add(doc.account_id);
    }
  };
  page.on('response', response => {
    const path = new URL(response.url()).pathname;
    if (process.env.PWA_TRACE_SYNC && path.startsWith('/api/v1/sync/')) {
      console.log('Sync HTTP', path.split('/')[4], response.status());
    }
    if (response.ok() && ['/api/v1/sync/bootstrap', '/api/v1/sync/status'].includes(path)) {
      response.json().then(observe).catch(() => {}); // logout may cancel the response
    }
  });
  page.on('websocket', socket => socket.on('framereceived', ({ payload }) => {
    if (typeof payload !== 'string' || !payload.includes('section')) return;
    const frame = JSON.parse(payload);
    if (frame.type === 'result' && frame.status === 200 && frame.body) {
      observe(JSON.parse(frame.body));
    }
  }));
  return async () => {
    const deadline = Date.now() + 45000;
    while (!accountId || !documentAccounts.has(accountId)) {
      if (Date.now() >= deadline) {
        // Log only section counts, never resident names, account ids or documents.
        throw Error('Bootstrap did not deliver the test account and its payment document. ' +
          `Observed account=${!!accountId}, linked document=${documentAccounts.has(accountId)}, ` +
          `rows by section=${JSON.stringify(Object.fromEntries(sections))}`);
      }
      await page.waitForTimeout(100);
    }
  };
}

// The current-user request can move to the employee socket when it reconnects
// before the HTTP probe. Match the new request and its result on the same socket.
function observeProfileRefresh(page) {
  let waiting = false;
  let transport;
  const path = '/api/v1/users/me';
  const pending = new WeakSet();
  page.on('request', request => {
    if (waiting && request.method() === 'GET' && new URL(request.url()).pathname === path) {
      pending.add(request);
    }
  });
  page.on('response', response => {
    if (pending.has(response.request()) && response.ok()) transport = 'HTTP';
  });
  page.on('websocket', socket => {
    const ids = new Set();
    socket.on('framesent', ({ payload }) => {
      if (!waiting || typeof payload !== 'string' || !payload.includes(path)) return;
      const req = JSON.parse(payload);
      if (req.type === 'query' && req.path === path && req.request_id) ids.add(req.request_id);
    });
    socket.on('framereceived', ({ payload }) => {
      if (!ids.size || typeof payload !== 'string' || !payload.includes('request_id')) return;
      const reply = JSON.parse(payload);
      if (reply.type === 'result' && ids.delete(reply.request_id) && reply.status === 200) {
        transport = 'WebSocket';
      }
    });
  });
  return async () => {
    waiting = true;
    const deadline = Date.now() + 22000;
    while (!transport) {
      assert(Date.now() < deadline, 'Profile refresh missing after reconnection');
      await page.waitForTimeout(100);
    }
    waiting = false;
    console.log('Profile refresh over ' + transport);
  };
}

async function main() {
  assert(profile && marker && /^\d+$/.test(port));
  const context = await chromium.launchPersistentContext(profile, {
    channel: 'chrome', headless: true, viewport: { width: 1360, height: 968 },
    args: ['--enable-unsafe-swiftshader', '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1'],
  });
  try {
    if (!online) await context.setOffline(true);
    const page = await context.newPage();
    const waitForProfileRefresh = online ? observeProfileRefresh(page) : null;
    const waitForBootstrap = online ? observeBootstrap(page) : null;
    page.setDefaultTimeout(22000);
    const errors = [];
    const paths = [];
    page.on('console', message => {
      if (/Null check operator used|LateInitializationError|Unhandled Exception/i.test(message.text())) {
        errors.push(message.text().slice(0, 180));
      }
    });
    page.on('pageerror', error => errors.push(error.message.slice(0, 200)));
    page.on('response', response => {
      const path = new URL(response.url()).pathname;
      if (!path.startsWith('/api/')) return;
      paths.push(response.status() + ' ' + path);
    });
    const frame = await page.goto(url, { timeout: 40000 });
    if (!online) assert(frame.fromServiceWorker());
    await page.waitForFunction(() => !document.getElementById('loading-splash') && !!document.querySelector('flutter-view'));
    await page.locator('flt-semantics-placeholder').evaluate(e => e.click());
    const click = async name => page.getByRole('button', { name }).first().click();
    const fill = async (name, text) => {
      const field = page.getByRole('textbox', { name });
      await field.waitFor();
      for (let attempt = 0; attempt < 3; attempt++) {
        await field.click();
        await field.focus();
        await page.waitForTimeout(220);
        await field.fill(text);
        await field.press('End');
        await page.waitForTimeout(220);
        if (await field.inputValue() === text) return;
      }
      throw Error('Could not enter ' + name);
    };
    const tree = () => page.locator('body').ariaSnapshot();
    const login = async username => {
      await fill('Логин', username);
      await fill('Пароль', process.env.PWA_PASSWORD);
      await page.waitForTimeout(320);
      await click('ВОЙТИ');
    };
    if (online) {
      await click('Единый оператор');
      await click('Добавить сервер');
      await page.waitForTimeout(580);
      await fill('Название организации', 'PWA Test');
      await fill('Адрес сервера', url);
      await click('Сохранить и подключиться');
      // Saving selects the server. Its row is now a group with its own actions menu.
      await page.getByRole('group', { name: /^PWA Test .*Активен$/ }).waitFor();
      await click(/^Закрыть$/);
      await page.waitForTimeout(580);
      await login(process.env.PWA_LOGIN);
      console.log('Login submitted to the private server');
      await page.waitForFunction(() => navigator.serviceWorker.controller !== null);
    }
    const checkIdentity = async (screen, second = false) => {
      // The second account's login is the first followed by "b", so match a whole word.
      const first = process.env.PWA_EXPECTED_LOGIN || process.env.PWA_LOGIN;
      assert(/^pwatest[a-f0-9]{8}$/.test(first));
      const login = new RegExp('\\b' + first + (second ? 'b' : '') + '\\b');
      const otherLogin = new RegExp('\\b' + first + (second ? '' : 'b') + '\\b');
      const fullName = second ? 'Оператор Второй' : 'Оператор Тест';
      const otherName = second ? 'Оператор Тест' : 'Оператор Второй';
      const deadline = Date.now() + 15000;
      let visibleSince = null;
      for (;;) {
        const text = await tree();
        const error = text.match(/Ошибка загрузки профиля|Не удалось загрузить профиль|На устройстве нет сохранённого профиля/);
        assert(!error, screen + ': ' + error?.[0]);
        assert(!text.includes(otherName) && !otherLogin.test(text),
          screen + ': another account was shown');
        if (login.test(text) && text.includes(fullName)) {
          // The display must survive the first background refresh after rendering.
          visibleSince ??= Date.now();
          if (Date.now() - visibleSince >= 1000) break;
        } else {
          visibleSince = null;
        }
        assert(Date.now() < deadline, screen + ': missing the signed-in operator name or login');
        await page.waitForTimeout(100);
      }
    };
    const profileHeading = page.getByRole('heading', { name: 'Профиль', exact: true });
    const menuButton = page.getByRole('button', { name: /Открыть меню|Закрыть меню/ });
    if (!online) {
      for (let tries = 0; tries < 10 && !(await menuButton.isVisible()); tries++) {
        await page.waitForTimeout(500);
        const toggle = page.locator('flt-semantics-placeholder');
        if (!(await tree()).trim() && await toggle.count()) await toggle.evaluate(e => e.click());
      }
      console.log('Restored app from service worker');
    }
    await menuButton.waitFor({ timeout: 32000 });
    if (online) {
      assert(paths.includes('200 /api/v1/auth/login'));
      const other = process.env.PWA_OTHER_MARKER;
      assert(other && process.env.PWA_OTHER_LOGIN);
      const checkMap = async (label, count, excluded) => {
        await menuButton.waitFor();
        await page.getByRole('group', {
          name: new RegExp('Котельная ' + label + ' Домов: ' + count + '\\b'),
        }).first().waitFor();
        await page.getByRole('button', { name: 'Инциденты 1', exact: true }).waitFor();
        assert(!(await tree()).includes(excluded));
      };
      const switchAccount = async username => {
        await menuButton.click({ delay: 80 });
        await click(/^Настройки$/);
        // Flutter mounts the final action only after the settings list scrolls.
        // Anchor the wheel to the left pane, independent of the window position.
        const account = page.getByRole('button', { name: /Профиль, фото и безопасность/ });
        await account.hover();
        if (!(await page.getByRole('button', { name: 'Выйти из аккаунта', exact: true }).count())) {
          await page.mouse.wheel(0, page.viewportSize().height * 2);
        }
        await click(/^Выйти из аккаунта$/);
        await click(/^Выйти$/);
        await page.getByRole('textbox', { name: 'Логин' }).waitFor();
        await login(username);
      };
      await checkMap(marker, 1, other);
      // Switching users cancels the previous operator's offline download.
      // Verify A's account and document before switching to the empty B tenant.
      await waitForBootstrap();
      console.log('PASS: bootstrap delivered the test account and its payment document');
      if (process.env.PWA_TRACE_SYNC) console.log('Switch A to B');
      await switchAccount(process.env.PWA_OTHER_LOGIN);
      await checkMap(other, 2, marker);

      // Lose connectivity mid-session for B. A still opens the profile for
      // the first time only after the server and browser have both exited.
      await context.setOffline(true);
      await page.getByRole('group', { name: /автономно|Нет интернета/ }).first().waitFor();
      await menuButton.click({ delay: 80 });
      await click(/^Профиль$/);
      await profileHeading.waitFor();
      await checkIdentity('Connection lost', true);
      const refreshed = waitForProfileRefresh();
      await context.setOffline(false);
      await refreshed;
      await checkIdentity('Connection restored', true);
      await click(/^Назад$/);
      await menuButton.waitFor();
      console.log('PASS: profile available on connection loss, refreshed in place on reconnect');

      await switchAccount(process.env.PWA_LOGIN);
      await checkMap(marker, 1, other);
      assert.equal(paths.filter(p => p === '200 /api/v1/auth/login').length, 3);
      assert.deepEqual(paths.filter(p => p.startsWith('401 ')), []);
      console.log('PASS: A → B → A in one window, correct houses, boiler and incident counts');
      // Only the subsequent cold, offline start may open the accounts screen.
    } else {
      await page.getByRole('group', { name: /автономно|Нет интернета/ }).first().waitFor();
      assert.equal(paths.length, 0);
      assert.equal(await page.getByRole('textbox', { name: 'Логин' }).count(), 0);
    }
    if (openProfile) {
      // The first visit to the profile must work with only the saved login session.
      await menuButton.click({ delay: 80 });
      await click(/^Профиль$/);
      await profileHeading.waitFor();
      await checkIdentity('Cold restart');
      assert.deepEqual(paths, []);
      assert.deepEqual(errors, []);
      console.log('PASS: authenticated cold restart, first profile visit, correct operator name and login');
      return;
    }
    if (settings) {
      const afterTransition = async label => {
        await page.waitForTimeout(720);
        if (process.env.TEPLO_PWA_TRACE) {
          console.log(label, (await tree()).slice(0, 2600));
          await page.screenshot({ path: require('node:path').join(profile, label + '.png') });
        }
      };
      await afterTransition('HOME_START');
      await menuButton.click({ delay: 80 });
      await afterTransition('HOME_MENU');
      await click(/^Настройки$/);
      await afterTransition('SETTINGS');
      const card = page.getByRole('button', { name: /Профиль, фото и безопасность/ });
      await card.waitFor();
      await checkIdentity('Settings profile card');
      await card.click();
      await profileHeading.waitFor();
      await checkIdentity('Profile reopened from settings');
      await click(/^Назад$/);
      await card.waitFor();
      console.log('PASS: current operator on settings card and reopened profile');
      await click(/^Абоненты и льготы/);
      await afterTransition('ACCOUNTS_MENU');
      await click(/^Лицевые счета Просмотр, поиск, создание/);
      await afterTransition('ACCOUNTS');
      await page.getByRole('heading', { name: 'Лицевые счета' }).waitFor();
      await page.getByRole('group', { name: new RegExp(marker + ' Л/С: 009314') }).waitFor();
      assert.deepEqual(paths, []);
      assert.deepEqual(errors, []);
      console.log('PASS: authenticated cold restart, map menu, settings, subscribers and account 009314');
      return;
    }
    await click('Инциденты');
    await page.getByRole('heading', { name: 'Журнал инцидентов' }).waitFor();
    const incident = page.getByRole('group', { name: new RegExp(marker) }).first();
    await incident.waitFor();
    assert((await tree()).includes(marker));
    await incident.click();
    await page.getByRole('heading', { name: /Инцидент #/ }).waitFor();
    await page.getByText('Обычная').or(page.getByLabel('Обычная')).first().waitFor();
    if (!online) assert.deepEqual(paths, []);
    assert.deepEqual(errors, []);
    console.log('PASS:', online ? 'login' : 'authenticated cold restart', 'incident journal, record and severity');
  } finally {
    await context.close();
  }
}
main().catch(error => {
  console.error(error.message.slice(0, 300));
  process.exitCode = 1;
});
