// Drives the running containers in a real browser: setup, pairing, every screen, and what each one can do.
// node run.cjs  (env: ORIGIN, SETUP_CODE, BC_CA, PYTHON, SHOTS, SPKI)
const {chromium} = require('playwright'), {execFileSync, spawn} = require('child_process'), fs = require('fs'), path = require('path');
const {ORIGIN, SETUP_CODE, PYTHON, SHOTS, SPKI, STATE = '/tmp/e2e/browser.json', ONLY = ''} = process.env;
const SCREENS = ['overview', 'live', 'findings', 'collections', 'analysis', 'history', 'traffic', 'apps', 'timeline', 'wifi', 'towers', 'satellites', 'radio', 'nfc', 'cleaning', 'devices', 'access'];
const phone = (...a) => execFileSync(PYTHON, [path.join(__dirname, 'phone_cli.py'), ...a], {encoding: 'utf8', maxBuffer: 1e8}).trim();
const bad = [], done = [];
const ok = (what, cond, more = '') => { (cond ? done : bad).push(what); console.log(cond ? '  ok  ' : ' FAIL ', what, cond ? '' : more); };

(async () => {
  fs.mkdirSync(SHOTS, {recursive: true});
  const b = await chromium.launch({args: [`--ignore-certificate-errors-spki-list=${SPKI}`, '--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'], proxy: undefined});
  const make = async o => {
    const c = await b.newContext({viewport: {width: 1440, height: 900}, deviceScaleFactor: 2, colorScheme: 'light', acceptDownloads: true, ...o}), p = await c.newPage();
    p.on('pageerror', e => { bad.push('page error'); console.log(' FAIL  page error', p.url(), e.message.slice(0, 300)); });
    p.on('console', m => { if (m.type() === 'error' && !/status of (401|403|428|409)/.test(m.text())) { bad.push('console'); console.log(' FAIL  console', p.url(), m.text().slice(0, 300), m.location().url); } });
    const cdp = await c.newCDPSession(p);
    await cdp.send('WebAuthn.enable');
    const {authenticatorId} = await cdp.send('WebAuthn.addVirtualAuthenticator', {options: {protocol: 'ctap2', ctap2Version: 'ctap2_1', transport: 'internal', hasResidentKey: true, hasUserVerification: true, isUserVerified: true, hasPrf: true, automaticPresenceSimulation: true}});
    return {c, p, cdp, authenticatorId};
  };
  const {c, p, cdp, authenticatorId} = await make({});
  const shot = n => p.screenshot({path: `${SHOTS}/${n}.png`});
  const text = () => p.locator('body').innerText();
  const settle = async () => { await p.waitForLoadState('networkidle').catch(() => {}); await p.waitForTimeout(500); };
  const key = async () => { const d = p.getByRole('dialog').filter({hasText: 'Is it you?'}); if (await d.waitFor({timeout: 1500}).then(() => 1, () => 0)) await d.getByRole('button', {name: 'Use a passkey'}).click(); };

  // First sign-in
  await p.goto(ORIGIN); await p.getByText('Make this server yours').waitFor(); await shot('signin-setup');
  await p.getByLabel('Setup code').fill('1111-1111-1111-1111'); await p.getByRole('button', {name: 'Make the passkey'}).click();
  await p.getByRole('alert').waitFor(); ok('a wrong setup code is refused', true);
  await p.getByLabel('Setup code').fill(SETUP_CODE); await p.getByLabel('Name this passkey').fill('Test laptop'); await p.getByRole('button', {name: 'Make the passkey'}).click();
  await p.getByText('Save this sheet').waitFor(); await shot('signin-sheet');
  ok('the passkey can open contents', !(await text()).includes('can’t open decrypted contents'));
  const contentsKey = (await p.locator('.print pre').innerText()).trim(), codes = await p.locator('.sheet span').allInnerTexts();
  ok('eight recovery codes', codes.length === 8);
  await p.getByRole('checkbox').check(); await p.getByRole('button', {name: 'Open Backchatter'}).click(); await p.waitForURL('**/overview'); await settle(); await shot('overview-empty');
  for (const s of SCREENS) { await p.goto(`${ORIGIN}/${s}`); await settle(); ok(`empty ${s}`, !/went wrong|undefined|NaN/.test(await text()), (await text()).slice(-300)); }

  // Pairing
  await p.goto(`${ORIGIN}/devices`); await p.getByRole('button', {name: 'Pair a phone'}).first().click(); await key();
  await p.getByLabel('Pairing code').waitFor(); await shot('devices-pair'); await p.getByRole('button', {name: 'Type it in instead'}).click();
  const kv = await p.getByRole('dialog').locator('.mono').allInnerTexts(), [, , code, k] = kv.length > 3 ? kv : [null, ...kv];
  const digits = phone('pair', ORIGIN, k, code);
  await p.getByText('Same number on the phone?').waitFor(); await shot('devices-digits');
  ok('both sides show the same digits', (await p.getByRole('dialog').innerText()).replace(/\s/g, '').includes(digits.replace(/\s/g, '')), digits);
  await p.getByRole('button', {name: 'They match'}).click(); await p.getByText('Paired.').waitFor();
  console.log(phone('send')); ok('a week of records is accepted', true);

  // Every screen, light and dark, and on a phone
  const pass = async tag => { for (const s of SCREENS) { await p.goto(`${ORIGIN}/${s}`); await settle(); if (['towers', 'wifi', 'satellites'].includes(s)) await p.waitForTimeout(1500); const t = await text(); ok(`${s} ${tag}`, !/went wrong|undefined|NaN|\[object/.test(t), t.match(/.{40}(went wrong|undefined|NaN|\[object).{40}/s)?.[0]);
    const wide = await p.evaluate(() => document.documentElement.scrollWidth - innerWidth); ok(`${s} ${tag} fits`, wide <= 0, `${wide}px too wide`); await shot(`${s}-${tag}`); } };
  await pass('light');
  await p.getByLabel('Light or dark').click(); await pass('dark'); await p.getByLabel('Light or dark').click();
  await p.setViewportSize({width: 390, height: 844}); await pass('phone'); await p.setViewportSize({width: 1440, height: 900});
  await c.storageState({path: STATE});
  const creds = await cdp.send('WebAuthn.getCredentials', {authenticatorId});
  fs.writeFileSync('/tmp/e2e/owner.json', JSON.stringify({contentsKey, codes, creds: creds.credentials}));
  console.log(`\n${done.length} ok, ${bad.length} failed`); await b.close(); process.exit(bad.length ? 1 : 0);
})().catch(e => { console.error(e); process.exit(1); });
