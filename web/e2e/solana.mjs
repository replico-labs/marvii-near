// Agents on Solana, through the real page and a real browser passkey
// (Chromium's virtual authenticator), on Solana devnet:
//   New permission → Solana → grant (one tap: the Swig wallet is created and
//   the agent added in one transaction) → the agent's card → revoke (one tap).
// The relayer pays every fee (/solana/relay), so it must be running locally
// with MARVII_SOLANA_PAYER_KEY set and devnet SOL in that account, and the
// page on http://localhost:5173 (npm run dev).
//   node e2e/solana.mjs
import { createRequire } from 'node:module';
import crypto from 'node:crypto';
const { chromium } = createRequire(import.meta.url)('playwright');

const b64u = (b) => Buffer.from(b).toString('base64url');
const B58 = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
const b58 = (buf) => {
  let n = BigInt('0x' + Buffer.from(buf).toString('hex')), o = '';
  while (n > 0n) (o = B58[Number(n % 58n)] + o), (n /= 58n);
  return o;
};

// The passkey: a fresh P-256 key in the virtual authenticator.
const { privateKey, publicKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
const jwk = publicKey.export({ format: 'jwk' });
const pub = '04' + Buffer.from(jwk.x, 'base64url').toString('hex') + Buffer.from(jwk.y, 'base64url').toString('hex');
const credentialId = crypto.randomBytes(16);
const agent = b58(crypto.generateKeyPairSync('ed25519').publicKey.export({ format: 'der', type: 'spki' }).subarray(-32));

let failures = 0;
const check = (ok, what) => (console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}`), ok || failures++);

const browser = await chromium.launch(process.env.HTTPS_PROXY ? { args: [`--proxy-server=${process.env.HTTPS_PROXY}`, '--proxy-bypass-list=localhost;127.0.0.1'] } : {});
const page = await browser.newPage();
const cdp = await page.context().newCDPSession(page);
await cdp.send('WebAuthn.enable');
const { authenticatorId } = await cdp.send('WebAuthn.addVirtualAuthenticator', {
  options: { protocol: 'ctap2', transport: 'internal', hasResidentKey: true, hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true },
});
await cdp.send('WebAuthn.addCredential', {
  authenticatorId,
  credential: { credentialId: credentialId.toString('base64'), isResidentCredential: true, rpId: 'localhost', privateKey: privateKey.export({ format: 'der', type: 'pkcs8' }).toString('base64'), userHandle: crypto.randomBytes(8).toString('base64'), signCount: 1 },
});
page.on('pageerror', (e) => console.log('page error:', e.message));
const wallet = `e2e-sol-${Date.now()}.testnet`;
await page.goto('http://localhost:5173');
await page.evaluate(([id, pk, w]) => localStorage.setItem('marvii-near:passkey', JSON.stringify({ credentialId: id, publicKey: pk, wallet: w })), [b64u(credentialId), pub, wallet]);
await page.reload();

const said = async () => (await page.$$eval('.status', (els) => els.map((x) => x.textContent.trim()).filter(Boolean)).catch(() => [])).join(' | ');
const waitDone = async (what) => {
  const ok = await page.waitForSelector('#done', { timeout: 150_000 }).then(() => true).catch(() => false);
  const text = ok ? (await page.textContent('#done')).replace(/\s+/g, ' ').trim() : await said();
  check(ok, `${what}: ${text.slice(0, 160)}`);
  if (ok) await page.evaluate(() => document.getElementById('done')?.remove());
  return ok;
};

// 1. New permission → Solana → the form.
await page.goto('http://localhost:5173/#/perm-hand');
await page.click('[data-place="solana"]');
await page.waitForSelector('#sol-grant', { timeout: 30_000 }).catch(async () => console.log('page says:', await said()));
await page.fill('#sol-grant [name="label"]', 'E2E payments');
await page.fill('#sol-grant [name="agent"]', agent);
await page.fill('#sol-grant [name="daily"]', '0.002');
await page.fill('#sol-grant [name="usdc"]', '1.5');
const friend = b58(crypto.generateKeyPairSync('ed25519').publicKey.export({ format: 'der', type: 'spki' }).subarray(-32));
await page.fill('#sol-grant [name="recipients"]', friend);
await page.click('#sol-review');
await page.waitForSelector('#yes', { timeout: 10_000 });
const sheet = (await page.textContent('#modal')).replace(/\s+/g, ' ');
check(/Paid by Marvii/.test(sheet) && /1\.5 USDC/.test(sheet) && /1 saved address/.test(sheet), 'the grant sheet shows SOL and USDC limits, one recipient and who pays the fee');
await page.click('#yes');
if (!(await waitDone('grant: wallet created and agent added with one passkey tap'))) process.exit(1);

// 2. The card on Permissions, then the agent's page.
await page.goto('http://localhost:5173/#/agents');
const card = await page.waitForSelector('[data-sol-revoke]', { timeout: 60_000 }).catch(() => null);
check(!!card, 'the agent is on Permissions, active');
const ref = await card?.getAttribute('data-sol-revoke');
await page.goto(`http://localhost:5173/#/agent?sol=${ref}`);
await page.waitForFunction(() => /Active/.test(document.getElementById('agent-detail')?.textContent ?? ''), null, { timeout: 30_000 }).catch(() => {});
const detail = (await page.textContent('#agent-detail')).replace(/\s+/g, ' ');
check(/Active/.test(detail) && /0 SOL of 0\.002 SOL/.test(detail) && /1\.5 USDC a day, only to 1 saved address/.test(detail), `agent page: ${detail.slice(0, 200)}`);
// Add SOL: the existing Solana Send form, addressed to the agents' account.
await page.click('[data-sol-fund]');
const to = await page.waitForSelector('#send [name="to"]', { timeout: 5_000 }).then((e) => e.inputValue()).catch(() => '');
check(to.length >= 32 && detail.includes(to.slice(0, 4)), `Add SOL opens Send on Solana, to ${to}`);
await page.click('#send #cancel');

// 3. Revoke with the passkey.
await page.click('#agent-detail [data-sol-revoke]');
await waitDone('revoke: Swig removed the agent');
await page.goto(`http://localhost:5173/#/agent?sol=${ref}`);
await page.waitForFunction(() => /Ended/.test(document.getElementById('agent-detail')?.textContent ?? ''), null, { timeout: 30_000 }).catch(() => {});
check(/Ended/.test(await page.textContent('#agent-detail')), 'the agent shows as ended');

await browser.close();
console.log(failures ? `${failures} failed` : 'all passed');
process.exit(failures ? 1 : 0);
