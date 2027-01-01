// Drives the running containers in a real browser: setup, pairing, every screen, and what each one can do.
// node run.cjs  (env: ORIGIN, SETUP_CODE, BC_CA, PYTHON, SHOTS, SPKI)
const {chromium} = require('playwright'), {execFileSync, spawn} = require('child_process'), fs = require('fs'), path = require('path');
const {ORIGIN, LAN, SETUP_CODE, PYTHON, SHOTS, SPKI} = process.env;
const SCREENS = ['overview', 'live', 'findings', 'collections', 'analysis', 'history', 'traffic', 'apps', 'timeline', 'wifi', 'bluetooth', 'towers', 'satellites', 'radio', 'nfc', 'cleaning', 'devices', 'access'];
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
  const plain = `http://${LAN}`, home = `https://${LAN.split(':')[0]}:3443`, h = await make({ignoreHTTPSErrors: true});
  await h.p.goto(plain); if (!h.p.url().startsWith(home)) throw new Error(h.p.url()); await h.p.getByText('Set it up at your domain first').waitFor(); await h.p.screenshot({path: `${SHOTS}/lan-setup.png`}); ok('the address at home goes to HTTPS and says where to start', true);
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
  if (!process.env.QUICK) {
  await pass('light');
  await p.getByLabel('Light or dark').click(); await pass('dark'); await p.getByLabel('Light or dark').click();
  await p.setViewportSize({width: 390, height: 844}); await pass('phone'); await p.setViewportSize({width: 1440, height: 900}); }
  const step = async (what, f) => { try { await f(); ok(what, true); } catch (e) { ok(what, false, e.message.split('\n').slice(0, 4).join(' ')); await shot(`failed-${what.replace(/\W+/g, '-')}`); await p.keyboard.press('Escape').catch(() => {}); } };
  const open = async s => { await p.goto(`${ORIGIN}/${s}`); await settle(); }, see = (t, where = p) => where.getByText(t).first().waitFor({timeout: 12000}), btn = (n, where = p) => where.getByRole('button', {name: n, exact: true}).first().click({timeout: 12000});
  const save = async (click, name) => { const [d] = await Promise.all([p.waitForEvent('download', {timeout: 20000}), click()]); const f = `/tmp/e2e/${name}`; await d.saveAs(f); return fs.readFileSync(f); };

  await step('decrypted contents open with the passkey', async () => { await open('traffic'); await p.getByRole('button', {name: /v2\/cart/}).first().click().catch(() => p.getByText('/v2/cart').first().click()); await see('Locked'); await btn('Unlock'); await p.getByRole('dialog').getByRole('button', {name: 'Use a passkey'}).click(); await see('"currency": "EUR"'); await shot('traffic-open'); await see('Contents open'); await p.getByText('Contents open').click(); await see('Locked.'); });
  await step('live copy arrives while you watch', async () => { await open('live'); const ph = spawn(PYTHON, [path.join(__dirname, 'phone_cli.py'), 'live', '9'], {stdio: 'inherit'}); await p.locator('main tbody tr').nth(6).waitFor({timeout: 15000}); await p.waitForTimeout(2500); await shot('live-running'); await new Promise((r, j) => ph.on('exit', x => (x ? j(new Error('the phone failed')) : r()))); });
  await step('running scans show within two seconds', async () => {
    const scan = () => { const ph = spawn(PYTHON, [path.join(__dirname, 'phone_cli.py'), 'scan', '14'], {stdio: 'inherit'}); return new Promise(r => ph.on('exit', r)); };
    await open('satellites'); const done = scan(); await see(/16 heard.*live from the phone/); await p.waitForTimeout(1200); await shot('satellites-live');
    await open('wifi'); await p.getByText('Live 3').first().waitFor({timeout: 4000}); await p.waitForTimeout(1500); await shot('wifi-live'); await open('towers'); await p.getByText('Cell 999001').waitFor({timeout: 4000}); await shot('towers-live'); if (await done) throw new Error('the phone failed'); });
  await step('networks heard from one spot stand apart', async () => { await open('wifi'); await p.getByLabel('Find a network').fill('Neighbour 7'); await p.getByText('Neighbour 7').first().click(); await see(/direction not known/); await p.waitForTimeout(2500); await shot('wifi-spot'); });
  await step('a collection with an item, saved and exported', async () => { await open('collections'); await p.getByLabel('New collection name').fill('Checkout review'); await btn('Make'); await see('No question written yet.');
    await open('findings'); await btn('Add to collection'); await p.getByRole('dialog').getByText('Checkout review').click(); await p.waitForTimeout(600); await open('collections'); await p.getByPlaceholder('What you want to know').fill('Does checkout leak data?'); await p.getByPlaceholder('What you want to know').blur(); await p.waitForTimeout(500); await p.reload(); await settle(); await see('Does checkout leak data?');
    for (const [label, ext, magic] of [['Report', 'pdf', '%PDF'], ['Evidence', 'zip', 'PK'], ['Findings', 'sarif', '{']]) { await btn('Export'); const d = p.getByRole('dialog'); await d.getByText(label, {exact: true}).click(); const f = await save(() => d.getByRole('button', {name: 'Export'}).click(), `export.${ext}`); if (!f.toString('latin1').trimStart().startsWith(magic)) throw new Error(`${ext} is not a ${ext}`); await p.waitForTimeout(300); } await shot('collections-one'); });
  await step('an analysis reads the pack and its finding is kept', async () => { await open('analysis'); await p.getByRole('tab', {name: 'New'}).or(p.getByRole('button', {name: 'New', exact: true})).first().click(); await p.waitForTimeout(1200); await shot('analysis-new'); await p.getByLabel('Ollama model').selectOption('tools:8b'); await btn('Prepare the pack'); await see(/records are ready/); await shot('analysis-pack'); await btn('Start'); await key(); await see('Keep as a finding'); await see('The app contacts one tracker.'); await shot('analysis-done'); await btn('Keep as a finding'); await see('Kept as a finding'); });
  await step('a key is saved, never shown', async () => { await open('analysis'); await p.getByText('Models and keys').click(); await btn('Add a key'); await p.getByLabel('Key', {exact: true}).fill('sk-test-not-a-real-key-9999'); await btn('Save the key'); await key(); await see('9999'); await p.waitForTimeout(3500); await shot('analysis-models'); if ((await p.content()).includes('sk-test-not')) throw new Error('the key is in the page'); await btn('Remove key'); await key(); });
  await step('a recording is changed on a copy', async () => { await open('radio'); await p.getByText('Wi-Fi, channel 6').first().click(); await p.locator('#sd').getByText('Original').waitFor(); await p.getByRole('cell', {name: 'Duration'}).click(); const i = p.getByLabel('Duration'); await i.fill('300'); await btn('Save a copy'); await see('Duration: 300'); await see('was 0'); await shot('radio-edited'); await save(() => btn('CSV'), 'frames.csv'); });
  await step('a decoder is built and fits', async () => { await open('radio'); await p.getByText('Remote control').first().click(); await btn('Build a decoder'); await p.getByLabel('Name', {exact: true}).fill('House'); await btn('Add a value'); await shot('radio-build'); await p.getByLabel('Decoder name').fill('My remote'); await btn('Save decoder'); await see('0xb3'); await shot('radio-decoded'); });
  await step('a tag is made, edited and seen by the phone', async () => { await open('nfc'); await p.getByText('Make a tag').click(); await p.getByLabel('Address').fill('https://example.org/door'); await p.getByLabel('Name in the library').fill('Front door'); await shot('nfc-make'); await btn('Put in library'); await see('Front door'); await btn('Write to a tag'); await see('No reader connected'); await shot('nfc-write'); await btn('Close'); });
  await step('a retention period needs the passkey', async () => { await open('cleaning'); await p.getByText('How long').click(); await p.getByLabel('Keep Towers').selectOption('1825'); await key(); await see('Saved.'); await p.reload(); await p.getByText('How long').click(); if (await p.getByLabel('Keep Towers').inputValue() !== '1825') throw new Error('not kept'); await shot('cleaning-keep'); await btn('Clean now'); await key(); await see(/Started/); });
  await step('search finds things everywhere', async () => { await open('overview'); await p.getByPlaceholder('Search everything collected').fill('appsflyer'); await p.locator('.res .li').first().waitFor(); await shot('search'); await p.locator('.res .li').first().click(); await settle(); });
  await step('satellites: passes', async () => { await open('satellites'); await p.getByText('Passes').click(); await p.locator('tbody tr').first().waitFor(); await p.waitForTimeout(1500); await shot('satellites-passes'); });
  await step('two devices side by side', async () => { process.env.PHONE_STATE = '/tmp/e2e/phone2.json'; process.env.PHONE_NAME = 'Test phone'; await open('devices'); await btn('Pair a phone'); await key(); await p.getByLabel('Pairing code').waitFor(); await btn('Type it in instead'); const v = await p.getByRole('dialog').locator('.mono').allInnerTexts(); phone('pair', ORIGIN, v[v.length - 1], v[v.length - 2]); await btn('They match'); await see('Paired.'); phone('send'); delete process.env.PHONE_STATE; await open('devices'); await p.getByText('Compare').click(); await p.locator('tbody tr').first().waitFor(); await shot('devices-compare'); await btn('Two versions of an app'); await p.getByLabel('App', {exact: true}).selectOption('com.shop.app'); await see('Installed from'); await shot('devices-versions'); });
  await step('access log and new codes', async () => { await open('access'); await btn('Make new codes'); await key(); await see('New recovery codes'); const n = await p.locator('.sheet span').allInnerTexts(); codes.splice(0, 8, ...n); await btn('I have saved them'); await p.getByText('Log', {exact: true}).click(); await see('codes'); await shot('access-log'); });

  // Before the copy below uses the passkey: its counter would be ahead, and the server rightly refuses the one behind.
  await step('signing out', async () => { await open('overview'); await btn('Sign out'); await p.waitForURL('**/signin'); await p.goto(`${ORIGIN}/traffic`); await p.waitForURL('**/signin'); await shot('signin'); await btn('Use a passkey'); await see('Pick this number on your phone'); if (phone('approve', (await p.locator('main .mono').innerText()).trim()) !== '200') throw new Error('not approved'); await p.waitForURL('**/overview'); });
  // A second browser with the same passkey, which has to be let in on the phone
  const two = await make({}), creds = (await cdp.send('WebAuthn.getCredentials', {authenticatorId})).credentials;
  for (const credential of creds) await two.cdp.send('WebAuthn.addCredential', {authenticatorId: two.authenticatorId, credential});
  await step('a new browser waits for the phone', async () => { await two.p.goto(`${ORIGIN}/signin`); await btn('Use a passkey', two.p); await see('Pick this number on your phone', two.p); const n = (await two.p.locator('main .mono').innerText()).trim(); await two.p.screenshot({path: `${SHOTS}/signin-number.png`}); const r = phone('approve', n); if (r !== '200') throw new Error(r); await two.p.waitForURL('**/overview', {timeout: 15000}); });
  await step('the other browser can be signed out', async () => { await open('access'); await p.getByRole('button', {name: 'Sign out', exact: true}).nth(1).click(); await see('Signed out.'); await two.p.goto(`${ORIGIN}/overview`); await two.p.waitForURL('**/signin'); });
  await step('a recovery code works once', async () => { await btn('Use a recovery code', two.p); await two.p.getByLabel('Code').fill(codes[0]); await btn('Sign in', two.p); await two.p.waitForURL('**/access'); });
  await two.c.close();

  // The same server at its plain address, while the domain stays open in the first browser
  const fromPhone = async () => { await see('Pick this number on your phone', h.p); await h.p.screenshot({path: `${SHOTS}/lan-number.png`}); const r = phone('approve', (await h.p.locator('main .mono, dialog .mono, [role=dialog] .mono').last().innerText()).trim()); if (r !== '200') throw new Error(r); };
  await step('the phone signs in a browser on the LAN', async () => { await h.p.goto(`${home}/signin`); await see('Sign in on your network', h.p); await h.p.screenshot({path: `${SHOTS}/lan-signin.png`}); await btn('Ask my phone', h.p); await fromPhone(); await h.p.waitForURL('**/overview', {timeout: 15000}); });
  for (const s of SCREENS) await step(`${s} on the LAN`, async () => { await h.p.goto(`${home}/${s}`); await h.p.waitForLoadState('networkidle').catch(() => {}); await h.p.waitForTimeout(400); const t = await h.p.locator('body').innerText(); if (/went wrong|undefined|NaN|\[object/.test(t) || !h.p.url().endsWith(s)) throw new Error(t.slice(0, 200)); });
  await step('the address phones use at home', async () => { await h.p.goto(`${home}/access`); await see('On your network', h.p); if (await h.p.getByLabel('Address on your network').inputValue() !== LAN) throw new Error('not filled in'); await h.p.screenshot({path: `${SHOTS}/lan-access.png`}); });
  await step('contents and new passkeys stay at the domain', async () => { await btn('Unlock', h.p); await see('Open contents at your domain', h.p); await h.p.screenshot({path: `${SHOTS}/lan-contents.png`}); await btn('Cancel', h.p); await btn('Add one', h.p); await h.p.getByLabel('Name').fill('x'); await btn('Make the passkey', h.p); await see(/Do this at https/, h.p); });
  await step('a step that matters asks the phone again', async () => { execFileSync('docker', ['compose', 'exec', '-T', 'postgres', 'psql', '-qU', 'backchatter', '-c', "UPDATE browsers SET proved=now() - interval '1 hour' WHERE lan IS NOT NULL"]); await h.p.goto(`${home}/cleaning`); await h.p.getByText('How long').click(); await h.p.getByLabel('Keep Towers').selectOption('365'); await see('Is it you?', h.p); await btn('Ask my phone', h.p); await fromPhone(); await see('Saved.', h.p); });
  await step('the phone delivers over the LAN and through the domain', async () => { process.env.PHONE_URL = plain; phone('send'); delete process.env.PHONE_URL; await h.p.goto(`${home}/devices`); await see('Your network', h.p); phone('send'); });
  await step('both ways stay signed in', async () => { await open('overview'); await h.p.goto(`${home}/overview`); await h.p.waitForTimeout(600); if (!p.url().endsWith('/overview') || !h.p.url().endsWith('/overview')) throw new Error(`${p.url()} ${h.p.url()}`); });
  console.log(`\n${done.length} ok, ${bad.length} failed`); await b.close(); process.exit(bad.length ? 1 : 0);
})().catch(e => { console.error(e); process.exit(1); });
