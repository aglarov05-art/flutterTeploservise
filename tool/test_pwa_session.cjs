// Run via the sibling backend's scripts/test_pwa_session.sh.
// Each phase starts Chrome with the same isolated profile. Only the first process has a live server.
const { chromium } = require('playwright');
const assert = require('node:assert/strict');
const { PWA_PORT: port, PWA_PROFILE: profile, PWA_MARKER: marker } = process.env;
const online = process.argv[2] === 'online';
const settings = process.argv[2] === 'settings';
const url = 'http://127.0.0.1:' + port + '/';

async function main() {
  assert(profile && marker && /^\d+$/.test(port));
  const context = await chromium.launchPersistentContext(profile, {
    channel: 'chrome', headless: true, viewport: { width: 1360, height: 968 },
    args: ['--enable-unsafe-swiftshader', '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1'],
  });
  try {
    if (!online) await context.setOffline(true);
    const page = await context.newPage();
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
    if (online) {
      await click('Единый оператор');
      await click('Добавить сервер');
      await page.waitForTimeout(580);
      await fill('Название организации', 'PWA Test');
      await fill('Адрес сервера', url);
      await click('Сохранить и подключиться');
      await click('PWA Test');
      await page.waitForTimeout(580);
      await fill('Логин', process.env.PWA_LOGIN);
      await fill('Пароль', process.env.PWA_PASSWORD);
      await page.waitForTimeout(320);
      await click('ВОЙТИ');
      console.log('Login submitted to the private server');
      await page.waitForFunction(() => navigator.serviceWorker.controller !== null);
    }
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
      // Allow initial bootstrap to persist accounts before the process is stopped.
      // The accounts screen itself is only visited after a complete cold restart.
      await page.waitForTimeout(4400);
    } else {
      await page.getByRole('group', { name: /автономно|Нет интернета/ }).first().waitFor();
      assert.equal(paths.length, 0);
      assert.equal(await page.getByRole('textbox', { name: 'Логин' }).count(), 0);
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
