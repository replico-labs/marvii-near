import './browser';
import qrcode from 'qrcode-generator';
import { ICONS } from './icons';
import '@fontsource-variable/geist';
import '@fontsource-variable/geist-mono';
import './style.css';
import init, * as core from './core/core.js';
import { createPasskey, discoverPasskey, onPasskeyDomain, RP_ID, signChallenge, type Passkey } from './passkey';
import { recoverKeys } from './recover';
import { RELAYER, account, formatNear, relayer, setRpc, view, type Config } from './near';
import { hasHistory, history, type HistoryItem } from './history';
import { DEMO, SCREENS, VIEWS } from './screens';
import * as PU from './perm-ui';
import * as WC from './wc';
import { recoverAddress } from 'viem';

// EVM test chains shown on the dashboard. One address on all of them: the
// MPC signer's derived_public_key for the wallet and path `evm`.
// Testnets of the EVM chains Marvii supports. IDs, RPCs
// and explorers from viem 2.57.8's chain definitions.
const EVM_CHAINS = [
  { id: 84532, name: 'Base', sym: 'ETH', rpc: 'https://sepolia.base.org', explorer: 'https://sepolia.basescan.org/address/' },
  { id: 11155111, name: 'Ethereum', sym: 'ETH', rpc: 'https://11155111.rpc.thirdweb.com', explorer: 'https://sepolia.etherscan.io/address/' },
  { id: 421614, name: 'Arbitrum', sym: 'ETH', rpc: 'https://sepolia-rollup.arbitrum.io/rpc', explorer: 'https://sepolia.arbiscan.io/address/' },
  { id: 11155420, name: 'Optimism', sym: 'ETH', rpc: 'https://sepolia.optimism.io', explorer: 'https://optimism-sepolia.blockscout.com/address/' },
  { id: 97, name: 'BNB Chain', sym: 'BNB', rpc: 'https://data-seed-prebsc-1-s1.bnbchain.org:8545', explorer: 'https://testnet.bscscan.com/address/' },
  { id: 80002, name: 'Polygon', sym: 'POL', rpc: 'https://polygon-amoy.drpc.org', explorer: 'https://amoy.polygonscan.com/address/' },
  { id: 43113, name: 'Avalanche', sym: 'AVAX', rpc: 'https://api.avax-test.network/ext/bc/C/rpc', explorer: 'https://testnet.snowtrace.io/address/' },
  { id: 10143, name: 'Monad', sym: 'MON', rpc: 'https://testnet-rpc.monad.xyz', explorer: 'https://testnet.monadexplorer.com/address/' },
  { id: 998, name: 'HyperEVM', sym: 'HYPE', rpc: 'https://rpc.hyperliquid-testnet.xyz/evm', explorer: '' },
];
// Token balances shown under their chain. Aave V3 Base Sepolia, from
// bgd-labs/aave-address-book (AaveV3BaseSepolia.sol), checked on-chain.
// Other chains, each with its own address from the account's key for that
// chain. Balance sources were checked against live testnet data; chains
// without a working public source show the address only.
type OtherChain = { id: string; name: string; sym: string; decimals: number; explorer?: string; balance?: (addr: string) => Promise<bigint> };
const post = (url: string, body: unknown) =>
  fetch(url, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body), signal: AbortSignal.timeout(8000) }).then((r) => r.json());
const get = (url: string) => fetch(url, { signal: AbortSignal.timeout(8000) }).then((r) => r.json());
/** Bitcoin and Litecoin explorers (mempool.space's API). Calls go through
 *  the relayer first, because some browsers can't reach the explorers
 *  directly (blockers, rate limits); then directly as a fallback. */
const UTXO_DIRECT: Record<string, string> = { bitcoin: 'https://mempool.space/testnet4/api', litecoin: 'https://litecoinspace.org/testnet/api' };
async function utxoGet(chain: string, path: string) {
  try {
    return await relayer<any>(`/utxo/${chain}${path}`);
  } catch {
    return get(UTXO_DIRECT[chain] + (path === '/fees' ? '/v1/fees/recommended' : path));
  }
}
async function utxoBroadcast(chain: string, raw: string): Promise<string> {
  let r: Response;
  try {
    r = await fetch(`${RELAYER}/utxo/${chain}/tx`, { method: 'POST', body: raw, signal: AbortSignal.timeout(20000) });
  } catch {
    // The relayer is unreachable: broadcast directly.
    const d = await fetch(`${UTXO_DIRECT[chain]}/tx`, { method: 'POST', body: raw });
    const t = (await d.text()).trim();
    if (!d.ok) throw new Error(t);
    return t;
  }
  const j = await r.json();
  if (!r.ok) throw new Error(j.error ?? 'broadcast refused');
  return j.txid;
}
const utxoBalance = async (chain: string, a: string) => {
  const j = await utxoGet(chain, `/address/${a}`);
  const c = j.chain_stats, m = j.mempool_stats;
  return BigInt(c.funded_txo_sum - c.spent_txo_sum + m.funded_txo_sum - m.spent_txo_sum);
};
// Stellar's public testnet Horizon (CORS open).
const HORIZON = 'https://horizon-testnet.stellar.org';
// TON Center's public testnet API (CORS open; about one request a second without a key).
const TONCENTER = 'https://testnet.toncenter.com/api/v2';
const relayerBalance = async (chain: string, a: string) => BigInt((await get(`${RELAYER}/chain/${chain}/balance/${encodeURIComponent(a)}`)).balance);
const OTHER_CHAINS: OtherChain[] = [
  { id: 'bitcoin', name: 'Bitcoin', sym: 'BTC', decimals: 8, explorer: 'https://mempool.space/testnet4/address/', balance: (a) => utxoBalance('bitcoin', a) },
  { id: 'solana', name: 'Solana', sym: 'SOL', decimals: 9, explorer: 'https://explorer.solana.com/address/{}?cluster=devnet',
    balance: async (a) => BigInt((await post('https://api.devnet.solana.com', { jsonrpc: '2.0', id: 1, method: 'getBalance', params: [a] })).result.value) },
  { id: 'tron', name: 'TRON', sym: 'TRX', decimals: 6, explorer: 'https://nile.tronscan.org/#/address/',
    balance: async (a) => BigInt((await post('https://nile.trongrid.io/wallet/getaccount', { address: a, visible: true })).balance ?? 0) },
  { id: 'xrp', name: 'XRP', sym: 'XRP', decimals: 6, explorer: 'https://testnet.xrpl.org/accounts/',
    balance: async (a) => {
      const r = (await post(XRPL, { method: 'account_info', params: [{ account: a, ledger_index: 'validated' }] })).result;
      if (r.error === 'actNotFound') return 0n;
      return BigInt(r.account_data.Balance);
    } },
  { id: 'stellar', name: 'Stellar', sym: 'XLM', decimals: 7, explorer: 'https://stellar.expert/explorer/testnet/account/',
    balance: async (a) => {
      const r = await fetch(`${HORIZON}/accounts/${a}`, { signal: AbortSignal.timeout(8000) });
      if (r.status === 404) return 0n; // not created yet: it needs 1 XLM sent to it
      const native = (await r.json()).balances.find((b: any) => b.asset_type === 'native');
      return BigInt(Math.round(Number(native?.balance ?? 0) * 1e7));
    } },
  { id: 'ton', name: 'TON', sym: 'GRAM', decimals: 9, explorer: 'https://testnet.tonviewer.com/',
    balance: async (a) => BigInt((await get(`${TONCENTER}/getAddressBalance?address=${encodeURIComponent(a)}`)).result) },
  { id: 'cardano', name: 'Cardano', sym: 'ADA', decimals: 6, explorer: 'https://preprod.cardanoscan.io/address/',
    // Through the relayer: Koios's POST responses carry no CORS header.
    balance: (a) => relayerBalance('cardano', a) },
  { id: 'litecoin', name: 'Litecoin', sym: 'LTC', decimals: 8, explorer: 'https://litecoinspace.org/testnet/address/', balance: (a) => utxoBalance('litecoin', a) },
  // Through the relayer: Electrum (Bitcoin Cash) and gRPC (Zcash) aren't
  // reachable from a page, and Dogecoin's explorer is relayed the same way.
  { id: 'dogecoin', name: 'Dogecoin', sym: 'DOGE', decimals: 8, explorer: 'https://doge-testnet-explorer.qed.me/address/', balance: (a) => relayerBalance('dogecoin', a) },
  { id: 'bitcoin-cash', name: 'Bitcoin Cash', sym: 'BCH', decimals: 8, explorer: 'https://explorer.selene.cash/address/{}?network=chipnet', balance: (a) => relayerBalance('bitcoin-cash', a) },
  { id: 'zcash', name: 'Zcash', sym: 'ZEC', decimals: 8, explorer: 'https://testnet.zcashexplorer.app/address/', balance: (a) => relayerBalance('zcash', a) },
];

const TOKEN_BALANCES = [
  { chain: 84532, token: '0xba50cd2a20f6da35d788639e581bca8d0b5d4d5f', symbol: 'USDC', decimals: 6 },
  { chain: 84532, token: '0x10f1a9d11cdf50041f3f8cb7191cbe2f31750acc', symbol: 'aUSDC', decimals: 6 },
  // Wrapped ETH: what Uniswap pays out when an agent buys ETH.
  { chain: 84532, token: '0x4200000000000000000000000000000000000006', symbol: 'WETH', decimals: 18 },
];


// Tokens the page can name. Anything else is shown by address and raw units.
// Aave's test USDC on Base Sepolia (bgd-labs/aave-address-book, checked on-chain).
const TOKENS: Record<string, { symbol: string; decimals: number }> = {
  '84532:0xba50cd2a20f6da35d788639e581bca8d0b5d4d5f': { symbol: 'USDC', decimals: 6 },
  '84532:0x4200000000000000000000000000000000000006': { symbol: 'WETH', decimals: 18 },
  '560048:0x3508a952176b3c15387c97be809eaffb1982176a': { symbol: 'stETH', decimals: 18 },
  // Polygon's USDC.e (Polymarket's collateral) and Base's USDC (top-ups).
  '137:0x2791bca1f2de4661ed88a30c99a7a9449aa84174': { symbol: 'USDC.e', decimals: 6 },
  '8453:0x833589fcd6edb6e08f4c7c32d4f71b54bda02913': { symbol: 'USDC', decimals: 6 },
};
/** Tokens checked by hand, by `<chain>:<id>` (EVM chains by chain ID,
 *  others by name). They show with a bundled logo and this symbol, whatever
 *  the token calls itself. Every other token a chain reports is shown as it
 *  names itself and marked Unverified: anyone can send any token. */
const VERIFIED: Record<string, { symbol: string; icon: string }> = {
  '84532:0xba50cd2a20f6da35d788639e581bca8d0b5d4d5f': { symbol: 'USDC', icon: 'USDC' },
  '84532:0x10f1a9d11cdf50041f3f8cb7191cbe2f31750acc': { symbol: 'aUSDC', icon: 'USDC' },
  '84532:0x4200000000000000000000000000000000000006': { symbol: 'WETH', icon: 'ETH' },
  'near:wrap.testnet': { symbol: 'wNEAR', icon: 'chain-near' },
  // Tronscan lists it as Tether's official USDT on Nile.
  'tron:TXYZopYRdj2D9XRtbG411XZZ3kM5VkAeBf': { symbol: 'USDT', icon: 'USDT' },
};
/** A token as the relayer's `/tokens/{chain}/{address}` lists it. */
type ListedToken = { id: string; symbol: string; name: string; decimals: number | null; raw: string | null; amount: string | null; logo: string | null; spam: boolean };
/** Chains (besides EVM and NEAR) whose tokens the relayer lists. */
const TOKEN_CHAINS = ['solana', 'tron', 'ton', 'stellar', 'xrp', 'cardano'];
/** A token amount without trailing zeros, at most 6 decimals. */
function tokenAmount(t: ListedToken): string {
  if (t.raw == null) return (t.amount ?? '').replace(/(\.\d*?)0+$/, '$1').replace(/\.$/, '');
  const d = t.decimals ?? 0;
  const n = BigInt(t.raw);
  const unit = 10n ** BigInt(d);
  const frac = (n % unit).toString().padStart(d, '0').slice(0, 6).replace(/0+$/, '');
  if (n / unit === 0n && !frac && n > 0n) return '<0.000001';
  return `${n / unit}${frac ? '.' + frac : ''}`;
}
/** A coloured letter for tokens without a logo (the hue from the token's id). */
function letterBadge(letter: string, seed: string): string {
  let h = 0;
  for (const ch of seed) h = (h * 31 + ch.charCodeAt(0)) % 360;
  return `<span class="coin small token-letter" style="--h:${h}" aria-hidden="true">${esc(letter.slice(0, 1).toUpperCase() || '?')}</span>`;
}
/** A token's logo: the bundled one for verified tokens; otherwise the one
 *  the token publishes, through the relayer (or as an image data URI from
 *  its on-chain metadata), never for tokens that look like spam. */
function tokenIcon(t: ListedToken, label: string, v?: { icon: string }): string {
  if (v && ICONS[v.icon]) return `<span class="coin small" aria-hidden="true">${ICONS[v.icon]}</span>`;
  const src = t.spam || !t.logo ? '' : t.logo.startsWith('/logo/') ? RELAYER + t.logo : t.logo.startsWith('data:image/') ? t.logo : '';
  const letter = v ? label : t.symbol || '?';
  if (!src) return letterBadge(letter, t.id);
  return `<img class="coin small token-logo" alt="" loading="lazy" referrerpolicy="no-referrer" src="${esc(src)}" data-letter="${esc(letter.slice(0, 1))}" data-seed="${esc(t.id)}">`;
}
/** The label a token gets: the verified symbol, its own, or its id. */
const tokenLabel = (key: string, t: ListedToken) => VERIFIED[`${key}:${t.id}`]?.symbol ?? (t.symbol || short(t.id));
function tokenRow(key: string, t: ListedToken): string {
  const v = VERIFIED[`${key}:${t.id}`];
  const label = tokenLabel(key, t);
  const tag = v ? '' : ' <span class="tag" title="Anyone can send any token. Check what it is before you trust it.">Unverified</span>';
  const title = t.name && t.name !== label ? ` title="${esc(t.name)}"` : '';
  return `<div class="row between asset"><span class="chain-name"${title}>${tokenIcon(t, label, v)}${esc(label)}${tag}</span><span>${esc(tokenAmount(t))}</span></div>`;
}
/** Verified tokens first; tokens that look like spam folded away. */
function tokenRows(key: string, list: ListedToken[]): string {
  const ok = list.filter((t) => !t.spam).sort((a, b) => Number(!VERIFIED[`${key}:${a.id}`]) - Number(!VERIFIED[`${key}:${b.id}`]));
  const spam = list.filter((t) => t.spam);
  const hidden = spam.length
    ? `<details class="small spam-tokens"><summary class="muted">${spam.length} hidden: ${spam.length === 1 ? 'looks' : 'look'} like spam</summary>${spam.map((t) => tokenRow(key, t)).join('')}</details>`
    : '';
  return ok.map((t) => tokenRow(key, t)).join('') + hidden;
}
async function listTokens(key: string, address: string): Promise<ListedToken[] | null> {
  try {
    const r = await relayer<{ indexed: boolean; tokens: ListedToken[] }>(`/tokens/${encodeURIComponent(key)}/${encodeURIComponent(address)}`);
    return r.indexed ? r.tokens : null;
  } catch {
    return null;
  }
}
/** Bundled logos by coin symbol (icons.ts holds chain logos and a few coins). */
const COIN_ICON: Record<string, string> = {
  NEAR: 'chain-near', WNEAR: 'chain-near', ETH: 'ETH', WETH: 'ETH', USDC: 'USDC', 'USDC.E': 'USDC', AUSDC: 'USDC', USDT: 'USDT',
  BTC: 'chain-bitcoin', WBTC: 'chain-bitcoin', SOL: 'chain-solana', TRX: 'chain-tron', XRP: 'chain-xrp', TON: 'chain-ton', GRAM: 'chain-ton',
  XLM: 'chain-stellar', ADA: 'chain-cardano', LTC: 'chain-litecoin', DOGE: 'chain-dogecoin', BCH: 'chain-bitcoin-cash', ZEC: 'chain-zcash',
  BNB: 'chain-97', POL: 'chain-80002', AVAX: 'chain-43113', MON: 'chain-10143', HYPE: 'chain-998',
};
/** Bundled logos by chain, under the names and codes the app uses for them. */
const CHAIN_ICON: Record<string, string> = {
  near: 'chain-near', base: 'chain-84532', eth: 'chain-11155111', ethereum: 'chain-11155111', arb: 'chain-421614', arbitrum: 'chain-421614',
  op: 'chain-11155420', optimism: 'chain-11155420', bsc: 'chain-97', bnb: 'chain-97', 'bnb chain': 'chain-97', pol: 'chain-80002', polygon: 'chain-80002',
  avax: 'chain-43113', avalanche: 'chain-43113', monad: 'chain-10143', hyperevm: 'chain-998', hyperliquid: 'chain-998',
  btc: 'chain-bitcoin', bitcoin: 'chain-bitcoin', sol: 'chain-solana', solana: 'chain-solana', tron: 'chain-tron', xrp: 'chain-xrp',
  ton: 'chain-ton', stellar: 'chain-stellar', cardano: 'chain-cardano', ltc: 'chain-litecoin', litecoin: 'chain-litecoin',
  doge: 'chain-dogecoin', dogecoin: 'chain-dogecoin', bch: 'chain-bitcoin-cash', 'bitcoin cash': 'chain-bitcoin-cash', zec: 'chain-zcash', zcash: 'chain-zcash',
};
/** A coin's logo, with its chain's logo in the corner when the coin lives on
 *  a chain that isn't its own (USDC on Base). A coloured letter if we have none. */
/** Coins whose own chain's logo differs from the coin's (no corner badge there). */
const COIN_HOME: Record<string, string> = { ETH: 'chain-11155111', WETH: 'chain-11155111' };
let svgCopies = 0;
/** A bundled SVG with its gradient ids made unique, so a copy inside a hidden
 *  view can't break the ones that are shown. */
function svgCopy(svg: string): string {
  const n = ++svgCopies;
  return svg.replace(/id="([^"]+)"/g, `id="$1-${n}"`).replace(/url\(#([^)]+)\)/g, `url(#$1-${n})`).replace(/href="#([^"]+)"/g, `href="#$1-${n}"`);
}
function coinLogo(sym: string, chain = '', size = 32): string {
  const key = COIN_ICON[sym.toUpperCase()];
  const ck = CHAIN_ICON[chain.toLowerCase()];
  const face = key && ICONS[key]
    ? svgCopy(ICONS[key])
    : `<span class="coin-letter" style="background: ${coinTint(sym.toUpperCase())}">${esc((sym || '?')[0].toUpperCase())}</span>`;
  const home = COIN_HOME[sym.toUpperCase()] ?? key;
  const corner = ck && ck !== home && ICONS[ck] ? `<span class="coin-chain">${svgCopy(ICONS[ck])}</span>` : '';
  return `<span class="coin-logo" style="--s: ${size}px" aria-hidden="true">${face}${corner}</span>`;
}
/** What a picker option shows: symbol and chain from `data-sym`/`data-chain`,
 *  else from text like "USDC · Base" or "USDC (12.5)". */
function optionInfo(o: HTMLOptionElement) {
  const text = (o.textContent ?? '').trim();
  const [head, chainPart] = text.split(' · ');
  const bal = head.match(/\(([^)]*)\)\s*$/)?.[1] ?? '';
  const sym = o.dataset.sym ?? head.replace(/\s*\([^)]*\)\s*$/, '').replace(/\s+perps$/, '');
  return { sym, chain: o.dataset.chain ?? chainPart ?? '', name: head.replace(/\s*\([^)]*\)\s*$/, ''), sub: o.dataset.sub ?? (chainPart ? `on ${chainPart}` : bal ? `${bal} available` : '') };
}
/** Swaps a select's plain system list for a sheet with coin logos. The
 *  select keeps its value and its change handler; only the opening changes.
 *  `badge` (optional) is the pill's coin badge, which gets the logo too. */
function logoPicker(sel: HTMLSelectElement, title: string, badge?: HTMLElement | null, chainOf?: (o: HTMLOptionElement) => string) {
  const info = (o: HTMLOptionElement) => {
    const i = optionInfo(o);
    return chainOf ? { ...i, chain: chainOf(o) } : i;
  };
  if (badge && sel.selectedOptions[0]) {
    const i = info(sel.selectedOptions[0]);
    badge.outerHTML = coinLogo(i.sym, i.chain, badge.offsetWidth || 32);
  }
  if (sel.dataset.picker) return;
  sel.dataset.picker = '1';
  sel.tabIndex = -1;
  sel.style.pointerEvents = 'none';
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'pick-btn';
  btn.setAttribute('aria-label', `${sel.getAttribute('aria-label') ?? title}: ${sel.selectedOptions[0]?.textContent ?? ''}`);
  btn.setAttribute('aria-haspopup', 'dialog');
  sel.after(btn);
  btn.onclick = (e) => {
    e.preventDefault();
    e.stopPropagation();
    openPicker(sel, title, info);
  };
}
function openPicker(sel: HTMLSelectElement, title: string, info: (o: HTMLOptionElement) => ReturnType<typeof optionInfo>) {
  const opts = Array.from(sel.options).filter((o) => !o.disabled);
  const wrap = document.createElement('div');
  wrap.className = 'picker-backdrop';
  const items = opts.map((o) => {
    const i = info(o);
    const on = o.value === sel.value;
    return `<li><button type="button" data-v="${esc(o.value)}" data-find="${esc(`${i.name} ${i.chain}`.toLowerCase())}"${on ? ' aria-current="true"' : ''}>${coinLogo(i.sym, i.chain, 40)}<span class="pick-text"><b>${esc(i.name || 'None')}</b>${i.sub ? `<span>${esc(i.sub)}</span>` : ''}</span>${on ? '<span class="pick-on" aria-hidden="true">✓</span>' : ''}</button></li>`;
  }).join('');
  wrap.innerHTML = `<div class="picker" role="dialog" aria-modal="true" aria-label="${esc(title)}">
    <div class="picker-head"><h2>${esc(title)}</h2><button type="button" class="picker-close" aria-label="Close">✕</button></div>
    ${opts.length > 7 ? '<input type="search" class="picker-find" placeholder="Search" aria-label="Search">' : ''}
    <ul>${items}</ul></div>`;
  const close = () => {
    wrap.remove();
    document.removeEventListener('keydown', onKey);
    (sel.nextElementSibling as HTMLElement | null)?.focus?.();
  };
  const onKey = (e: KeyboardEvent) => e.key === 'Escape' && close();
  document.addEventListener('keydown', onKey);
  wrap.onclick = (e) => {
    const t = e.target as HTMLElement;
    if (t === wrap || t.closest('.picker-close')) return close();
    const b = t.closest<HTMLButtonElement>('button[data-v]');
    if (!b) return;
    close();
    if (sel.value !== b.dataset.v) {
      sel.value = b.dataset.v!;
      sel.dispatchEvent(new Event('change', { bubbles: true }));
    }
  };
  const find = wrap.querySelector<HTMLInputElement>('.picker-find');
  if (find) find.oninput = () => {
    const q = find.value.trim().toLowerCase();
    wrap.querySelectorAll<HTMLElement>('button[data-v]').forEach((b) => (b.parentElement!.hidden = !!q && !b.dataset.find!.includes(q)));
  };
  document.body.append(wrap);
  (wrap.querySelector<HTMLElement>('[aria-current]') ?? wrap.querySelector<HTMLElement>('button[data-v]'))?.focus();
}

// The Assets headline's "Show mainnet prices" / "Hide" button (testnet).
document.addEventListener('click', (e) => {
  const b = (e.target as HTMLElement).closest?.<HTMLElement>('.price-toggle');
  if (b) setTestPrices(b.dataset.prices === '1');
});
// A logo that fails to load becomes its letter.
document.addEventListener('error', (e) => {
  const img = e.target;
  if (img instanceof HTMLImageElement && img.classList.contains('token-logo')) {
    img.insertAdjacentHTML('afterend', letterBadge(img.dataset.letter ?? '?', img.dataset.seed ?? ''));
    img.remove();
  }
}, true);

/** Hyperliquid testnet perps by asset index (`meta` universe, checked
 *  9 November 2026). */
const HL_MARKETS: Record<number, string> = { 0: 'SOL', 3: 'BTC', 4: 'ETH', 54: 'NEAR' };
const hlName = (a: number) => (HL_MARKETS[a] ? `${HL_MARKETS[a]} perps` : `market #${a}`);
/** Cap amounts in plain words where the page knows the asset. */
/** The payment-only chains agents may pay on (Dogecoin's signatures don't
 *  commit to amounts, so its fees can't be capped: not offered). */
const PAY_CHAINS: Record<string, string> = { bitcoin: 'BTC', litecoin: 'LTC', 'bitcoin-cash': 'BCH', zcash: 'ZEC', dogecoin: 'DOGE', cardano: 'ADA' };
const PAY_NAMES: Record<string, string> = { bitcoin: 'Bitcoin', litecoin: 'Litecoin', 'bitcoin-cash': 'Bitcoin Cash', zcash: 'Zcash', dogecoin: 'Dogecoin', cardano: 'Cardano' };
/** Decimals of each payment chain's coin (ADA has 6, the rest 8). */
const payDecimals = (chain: string) => (chain === 'cardano' ? 6 : 8);
function capWords(asset: string, daily: string): string {
  if (asset === 'hyperliquid:usd') return `$${esc(fmtUnits(BigInt(daily), 6, 2))} of Hyperliquid orders`;
  if (asset.startsWith('utxo:') && PAY_CHAINS[asset.slice(5)]) return `${esc(fmtUnits(BigInt(daily), payDecimals(asset.slice(5)), 8))} ${PAY_CHAINS[asset.slice(5)]} (fees included)`;
  const coins: Record<string, [number, string]> = { near: [24, 'NEAR'], sol: [9, 'SOL'], ton: [9, 'GRAM'], xlm: [7, 'XLM'], xrp: [6, 'XRP'], trx: [6, 'TRX'], 'nep141:wrap.testnet': [24, 'wNEAR'], 'nep141:wrap.near': [24, 'wNEAR'] };
  if (coins[asset]) return `${esc(fmtUnits(BigInt(daily), coins[asset][0]))} ${coins[asset][1]}`;
  const evmCoin = asset.match(/^evm:(\d+)$/);
  if (evmCoin) return `${esc(fmtUnits(BigInt(daily), 18))} ${esc(EVM_CHAINS.find((c) => c.id === Number(evmCoin[1]))?.sym ?? 'ETH')} on ${esc(chainName(Number(evmCoin[1])))}`;
  if (asset === 'synthetix:usd') return `$${esc(fmtUnits(BigInt(daily), 6, 2))} of Synthetix orders`;
  if (asset === 'aster:usd') return `$${esc(fmtUnits(BigInt(daily), 6, 2))} of Aster orders`;
  if (asset === 'opinion:sell') return `sell up to ${esc(fmtUnits(BigInt(daily), 18, 2))} Opinion shares, at any price`;
  if (asset === 'polymarket:sell') return `sell up to ${esc(fmtUnits(BigInt(daily), 6, 2))} Polymarket shares, at any price`;
  if (asset === 'nft:ton') return `${esc(daily)} NFT transfer${daily === '1' ? '' : 's'} on TON`;
  if (asset.startsWith('nft:')) return `${esc(daily)} NFT listing${daily === '1' ? '' : 's'} on ${esc(asset.slice(4).replace(/^evm:/, 'chain ').replace('solana', 'Solana'))}`;
  const be = asset.match(/^borrow:evm:(\d+):(0x[0-9a-fA-F]{40})$/);
  if (be) return `borrowing ${amount(Number(be[1]), be[2].toLowerCase(), daily).replace(/<\/?b>/g, '')} on ${esc(chainName(Number(be[1])))}`;
  if (asset.startsWith('borrow:')) return `borrowing ${esc(daily)} units of ${esc(asset.split(':').slice(2).join(':'))} (${esc(asset.split(':')[1])})`;
  const known = KNOWN_TOKENS[asset];
  if (known) return `${esc(fmtUnits(BigInt(daily), known[0]))} ${known[1]}`;
  return `${esc(daily)} of ${esc(asset)}`;
}
/** Tokens on non-EVM chains with a known name and decimals (each checked at its mint or master). */
const KNOWN_TOKENS: Record<string, [number, string]> = {
  'spl:EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v': [6, 'USDC on Solana'],
  'jetton:kQAiQ2XK7BXePLwemeo-u4wNyjg-wxGeySmaFGEP7R2Mhf4m': [9, 'tsTON'],
};
/** Names for EVM contracts the page shows. The extension lists no EVM
 *  venues any more (every EVM venue is the account's own rules, checked
 *  on-chain); Opinion's contracts appear in its orders and Safe transactions. */
const POOLS: Record<string, string> = {
  // Opinion's exchange on BNB Chain (getCollateral() is USDT).
  '56:0x5f45344126d6488025b0b84a3a8189f2487a7246': 'Opinion (orders)',
  // Opinion's conditional tokens (the exchange's getCtf()).
  '56:0xad1a38cec043e70e83a3ec30443db285ed10d774': 'Opinion shares',
};
/** BNB Chain mainnet (Opinion's chain), BNB Chain's own public endpoint. */
const BNB_RPC = 'https://bsc-dataseed.bnbchain.org';
/** Reads an Opinion Safe (Safe 1.3.0) and says whether `owner` alone
 *  controls it: the only owner, threshold 1, no modules. Selectors from
 *  `cast sig`: getOwners() 0xa0e67e2b, getThreshold() 0xe75235b8,
 *  getModulesPaginated(address,uint256) 0xcc2f8452. */
async function opinionSafeOk(safe: string, owner: string): Promise<string | null> {
  const call = async (data: string) => {
    const r = await fetch(BNB_RPC, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_call', params: [{ to: safe, data }, 'latest'] }),
      signal: AbortSignal.timeout(10000),
    }).then((r) => r.json());
    if (r.error || typeof r.result !== 'string' || r.result.length < 2 + 64) throw new Error('rpc');
    return r.result.slice(2) as string;
  };
  const word = (h: string, i: number) => BigInt(`0x${h.slice(i * 64, i * 64 + 64) || '0'}`);
  const addrAt = (h: string, i: number) => `0x${h.slice(i * 64 + 24, i * 64 + 64)}`.toLowerCase();
  try {
    const owners = await call('0xa0e67e2b');
    const n = Number(word(owners, 1));
    if (word(owners, 0) !== 32n || n !== 1 || addrAt(owners, 2) !== owner.toLowerCase()) return 'its owner is not your EVM address alone';
    if (word(await call('0xe75235b8'), 0) !== 1n) return 'it needs more than one signature';
    const mods = await call(`0xcc2f8452${'1'.padStart(64, '0')}${'a'.padStart(64, '0')}`);
    if (word(mods, 0) !== 64n || word(mods, 2) !== 0n) return 'it has modules that could move its funds';
    return null;
  } catch {
    return "it couldn't be read on BNB Chain (not a Safe, or the network didn't answer)";
  }
}
/** USDT on BNB Chain: Opinion's collateral (opinion::USDT). */
const OPINION_USDT_CAP = 'evm:56:0x55d398326f99059ff775485246999027b3197955';
/** Venue functions by selector (keccak256 of the signature). The extension
 *  checks where each one's result goes (v5). */
const FN_NAMES: Record<string, string> = {
  '0x617ba037': 'supply', '0x69328dec': 'withdraw', '0x573ade81': 'repay', '0xa415bcad': 'borrow', '0x04e45aaf': 'swap',
  '0xa1903eab': 'stake', '0xea598cb0': 'wrap', '0xde0e9a3e': 'unwrap', '0xd6681042': 'request withdrawal', '0x19aa6257': 'request withdrawal (wstETH)', '0xf8444436': 'claim withdrawal',
  '0xfb0f3ee1': 'buy', '0x00000000': 'sign orders and approve USDT for', '0xfd9f1e10': 'cancel listings', '0xa22cb465': 'approve all tokens for',
  '0xa6dfcf86': 'cancel orders, and sign orders', '0xd0e30db0': 'deposit', '0x2e1a7d4d': 'withdraw', '0x0ba7d4a7': 'withdraw exact', '0x4e71d92d': 'claim', '0xd1058e59': 'claim all',
  '0x1249c58b': 'supply', '0xdb006a75': 'redeem', '0x852a12e3': 'redeem', '0xc5ebeaec': 'borrow', '0x0e752702': 'repay', '0xc2998238': 'use as collateral', '0x7ff36ab5': 'swap',
};
/** TRON contracts by name (Nile): JustLend's from its contracts.json, SunSwap's from docs.sun.io. */
const TRON_NAMES: Record<string, string> = {
  TZ8du1HkatTWDbS6FLZei4dQfjfpSm9mxp: 'sTRX (JustLend staked TRX)', TKM7w4qFmkXQLEF2MgrQroBYpd5TY7i1pq: 'JustLend jTRX', TJUCStq3WqfKqZLuZje5v7z6Ua6iBry1P6: 'JustLend', TYMjxCXfqLpMWW1QToP6hbcjpion7EE25p: 'SunSwap V2',
};
const fnName = (sel: string) => FN_NAMES[sel.toLowerCase()] ?? `function ${sel}`;
const chainName = (id: number) => EVM_CHAINS.find((c) => c.id === id)?.name ?? ({ 560048: 'Hoodi' } as Record<number, string>)[id] ?? `chain ${id}`;
function amount(chain: number, token: string, raw: string) {
  const t = TOKENS[`${chain}:${token}`];
  if (!t) return `${esc(raw)} units of token ${esc(token)}`;
  const n = BigInt(raw);
  const d = 10n ** BigInt(t.decimals);
  const frac = (n % d).toString().padStart(t.decimals, '0').replace(/0+$/, '');
  return `<b>${n / d}${frac ? '.' + frac : ''} ${esc(t.symbol)}</b>`;
}
/** Addresses as 0x1234…abcd (brand guide); the full one is copied on tap. */
const short = (a: string) => (a.length > 14 ? `${a.slice(0, 6)}…${a.slice(-4)}` : a);
const copyable = (a: string) => `<button class="addr mono" data-copy="${esc(a)}" title="Copy">${esc(short(a))}</button>`;
/** A name in full (not shortened), copyable. */
const copyableName = (a: string) => `<button class="addr mono" data-copy="${esc(a)}" title="Copy">${esc(a)}</button>`;

// ---- Names: alice.marvii.testnet, a deposit address that forwards here ----

const RESERVED_NAMES = ['marvii', 'admin', 'support', 'help', 'official', 'team', 'wallet', 'near', 'security', 'relayer'];
/** The registry's rules, checked here first so a bad name never costs a tap. */
function nameProblem(n: string): string | null {
  if (!/^[a-z0-9]+([-_][a-z0-9]+)*$/.test(n) || n.length < 2 || n.length > 32) return 'Use 2–32 lowercase letters and digits, with single - or _ between them.';
  if (RESERVED_NAMES.includes(n) || n.startsWith('0x') || n.startsWith('0s')) return 'That name is reserved.';
  return null;
}
async function nameAvailable(n: string): Promise<boolean> {
  return (await view<string | null>(cfg.names!, 'wallet_of', { name: n })) === null;
}
const registerMessage = (n: string) => core.call_message(cfg.chain_id, wallet, nonce(), createdAt(), cfg.names!, 'register', JSON.stringify({ name: n }), '0', BigInt(60));

/** Live feedback on a name field: format, then availability. */
function watchName(input: HTMLInputElement, out: HTMLElement) {
  let t: ReturnType<typeof setTimeout> | undefined;
  input.oninput = () => {
    const n = input.value.trim();
    clearTimeout(t);
    if (!n) return void (out.textContent = '');
    const p = nameProblem(n);
    if (p) return void (out.textContent = p);
    out.textContent = 'Checking…';
    t = setTimeout(() => nameAvailable(n).then((ok) => (out.textContent = ok ? `${n}.${cfg.names} is available` : 'That name is taken')).catch(() => (out.textContent = '')), 300);
  };
}

/** For an account without a name: choose one, approved with the passkey. */
function nameForm() {
  const m = document.getElementById('modal')!;
  m.innerHTML = `
    <div class="backdrop"><form class="card sheet" id="send">
      <h2>Choose a name</h2>
      <p class="small muted">Anyone can send NEAR and tokens to your name, from any wallet or exchange. It forwards everything to this account. A name can't be changed later.</p>
      <label>Name <span class="row"><input name="name" required class="mono" autocomplete="off" autocapitalize="none" spellcheck="false" placeholder="alice"><span class="muted mono">.${esc(cfg.names)}</span></span></label>
      <p class="small muted" id="name-note"></p>
      <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
      <div id="status" class="status"></div>
    </form></div>`;
  const input = m.querySelector<HTMLInputElement>('input[name=name]')!;
  watchName(input, document.getElementById('name-note')!);
  document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
  (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    try {
      const n = input.value.trim();
      const p = nameProblem(n);
      if (p) throw new Error(p);
      if (!(await nameAvailable(n))) throw new Error('That name is taken');
      confirm(registerMessage(n), { after: async () => ({ title: 'Name saved', note: `Your name is ${copyableName(`${n}.${cfg.names}`)}` }) });
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
    }
  };
}

let nearBalance = '0';
/** Sends NEAR to any account or name; the passkey approves the exact transfer. */
function nearSendForm() {
  const m = document.getElementById('modal')!;
  m.innerHTML = `
    <div class="backdrop"><form class="card sheet" id="send">
      <h2>Send on NEAR</h2>
      <p class="small muted">Balance ${esc(formatNear(nearBalance))} NEAR. Keep a little for your account's storage.</p>
      <label>To <input name="to" required class="mono" autocomplete="off" autocapitalize="none" spellcheck="false" placeholder="alice.testnet"></label>
      <label>Amount (NEAR) <input name="amount" required inputmode="decimal" placeholder="0.0"></label>
      <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
      <div id="status" class="status"></div>
    </form></div>`;
  document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
  (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    try {
      const f = new FormData(ev.target as HTMLFormElement);
      const to = String(f.get('to')).trim().toLowerCase();
      const yocto = toUnits(String(f.get('amount')), 24);
      if (BigInt(yocto) > BigInt(nearBalance)) throw new Error('More than your balance');
      if (!(await account(to))) throw new Error('No NEAR account by that name');
      const msg = core.transfer_message(cfg.chain_id, wallet, nonce(), createdAt(), to, yocto);
      confirm(msg, { after: async () => ({ title: 'Sent' }) });
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
    }
  };
}

/** The NEAR row: the name as the address people send to, and the account. */
async function fillNear() {
  const [a, name] = await Promise.all([
    account(wallet),
    cfg.names ? view<string | null>(cfg.names, 'name_of', { wallet }).catch(() => null) : Promise.resolve(null),
  ]);
  const bal = `${a ? formatNear(a.amount) : '0.0000'} NEAR`;
  const d = document.getElementById('chain-near');
  if (!d) return;
  const rows = name
    ? `<div class="row between small"><span class="muted">Your NEAR address</span><span>${copyableName(name)}</span></div>
       <div class="row between small"><span class="muted">Account</span><span>${copyable(wallet)}</span></div>`
    : `<div class="row between small"><span class="muted">Address</span><span>${copyable(wallet)}</span></div>`;
  const choose = !name && cfg.names ? `<div class="row end"><button class="secondary small-btn" data-name="1">Choose a name</button></div>` : '';
  deposits['chain-near'] = { address: wallet, name: name ?? undefined, explorer: `https://testnet.nearblocks.io/address/${wallet}` };
  if (receiveId === 'chain-near') drawReceive();
  noteHolding('chain-near', bal);
  const tb = document.querySelector('#tile-chain-near .bal');
  if (tb) tb.textContent = bal;
  nearBalance = a ? a.amount : '0';
  setActions('chain-near', 'near');
  const icon = `<span class="coin small" aria-hidden="true">${ICONS['chain-near'] ?? ''}</span>`;
  d.querySelector('.assets')!.innerHTML = `<div class="row between asset"><span class="chain-name">${icon}NEAR</span><span>${esc(bal.split(' ')[0])}</span></div>` + rows + choose;
  tokenSources['chain-near'] = { key: 'near', address: wallet };
  showTokens('chain-near').catch(() => {});
  if (name) {
    // Deposits sent to the name wait there until forwarded; ask now rather
    // than wait for the relayer's next round.
    relayer<{ forwarded: boolean }>('/names/forward', { name })
      .then((r) => (r.forwarded ? fillNear() : undefined))
      .catch(() => {});
  }
}

const named = (chain: number, addr: string) => (POOLS[`${chain}:${addr}`] ? `${esc(POOLS[`${chain}:${addr}`])} ` : '') + copyable(addr);

const app = document.getElementById('app')!;
let cfg: Config;
let pk: Passkey | null = null;
let wallet = '';

const esc = (s: unknown) =>
  String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);

const store = {
  get passkey(): Passkey | null {
    try {
      return JSON.parse(localStorage.getItem('marvii-near:passkey') ?? 'null');
    } catch {
      return null;
    }
  },
  set passkey(v: Passkey | null) {
    try {
      localStorage.setItem('marvii-near:passkey', JSON.stringify(v));
    } catch {}
  },
};

function render(html: string) {
  app.innerHTML = html;
}

function status(msg: string, kind: 'info' | 'error' | 'ok' = 'info') {
  // An open sheet's own status line first, so messages show where you are.
  const el = document.querySelector<HTMLElement>('.sheet .status') ?? document.querySelector<HTMLElement>('.view.on .page-status') ?? document.getElementById('status');
  if (el) {
    el.className = `status ${kind}`;
    el.textContent = msg;
  }
}

// ---- The loader: an animated Marvii mark over the page while we wait ----

const MARK = `<svg class="mark" viewBox="0 0 64 64" aria-hidden="true"><path d="M11 52V30a10.5 10.5 0 0 1 21 0v22M32 52V30a10.5 10.5 0 0 1 21 0v22" pathLength="100" fill="none" stroke="currentColor" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
/** Shows the loader with `text`, or hides it with null. */
function busy(text: string | null) {
  let el = document.getElementById('busy');
  if (text === null) return void el?.remove();
  if (!el) {
    el = document.createElement('div');
    el.id = 'busy';
    el.className = 'busy';
    el.setAttribute('role', 'status');
    el.setAttribute('aria-live', 'polite');
    el.innerHTML = `<div class="busy-card">${MARK}<p></p></div>`;
    document.body.appendChild(el);
  }
  el.querySelector('p')!.textContent = text;
}
/** Rejects after `ms`, so nothing waits forever. */
function within<T>(p: Promise<T>, ms: number): Promise<T> {
  return Promise.race([p, new Promise<T>((_, no) => setTimeout(() => no(new Error('timeout')), ms))]);
}
/** Calls `check` every 2 s until it returns something, for up to `ms`. */
async function until<T>(check: () => Promise<T | null | undefined>, ms: number): Promise<T | null> {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    const v = await check().catch(() => null);
    if (v) return v;
    await new Promise((r) => setTimeout(r, 2000));
  }
  return null;
}
/** Back to the wallet after an action; if that fails, reload the page. */
/** Shows the wallet. dashboard() draws the page at once, then fills in
 *  balances and the agent lists as they arrive: if those are slow (a rate-
 *  limited RPC), stop waiting and let them land. Reloading here would start
 *  over and could loop for as long as the RPC stays slow. */
async function backToWallet() {
  await within(dashboard(), 30000).catch(() => {});
}

/** Screens whose features aren't live yet (Protean, swap settings, a new
 *  permission…) show the mockup's own data until each is built. Screens
 *  with live data, and ones where mockup data could mislead (an address,
 *  a send), are drawn from the wallet instead. */
// Screens never shown with mockup data in real mode: they hold real addresses or sign.
/** Protean's own pages (chat, models, files, playbooks): not live yet, so
 *  outside ?demo they all show the Protean page instead of mockup data. */
const COMING = /^(protean-|pb-|playbook-on$)/;
const LIVE_ONLY = ['send', 'receive', 'scan', 'connect-site', 'send-done', 'setup-1', 'setup-2', 'setup-3', 'passkey'];
function mockupScreens() {
  const have = new Set(Array.from(document.querySelectorAll<HTMLElement>('.view')).map((v) => v.dataset.view));
  const html = Object.entries(VIEWS)
    .filter(([, v]) => !have.has(v) && !LIVE_ONLY.includes(v) && !COMING.test(v))
    .map(([b, v]) => `<section class="view screen" data-view="${v}">${SCREENS[b](DEMO[b]())}</section>`)
    .join('');
  document.getElementById('modal')!.insertAdjacentHTML('beforebegin', html);
}

/** ?demo: every screen with the mockup's own data, nothing live. */
const DEMO_MODE = new URLSearchParams(location.search).has('demo');

/** The views that sit under the bottom bar. */
const TAB_VIEWS = ['home', 'swap', 'agents', 'protean', 'search'];
function markView(v: string) {
  document.body.dataset.view = v;
  document.body.classList.toggle('no-tabs', !TAB_VIEWS.includes(v));
}

function demoApp() {
  document.body.classList.add('demo');
  render(Object.entries(VIEWS).map(([b, v]) => `<section class="view screen" data-view="${v}">${SCREENS[b](DEMO[b]())}</section>`).join('') + '<div id="modal"></div>' + tabBar());
  route();
}

async function main() {
  if (DEMO_MODE) return demoApp();
  await init();
  cfg = await relayer<Config>('/config');
  setRpc(cfg.rpc);
  // Read-only view of any wallet: ?wallet=0s… (no passkey, no buttons).
  let viewOnly = new URLSearchParams(location.search).get('wallet');
  // A name works too: ?wallet=alice.marvii.testnet
  if (viewOnly && cfg.names && viewOnly.endsWith(`.${cfg.names}`)) {
    viewOnly = await view<string | null>(cfg.names, 'wallet_of', { name: viewOnly }).catch(() => null);
  }
  if (viewOnly && /^0s[0-9a-f]{40}$/.test(viewOnly)) {
    wallet = viewOnly;
    document.body.classList.add('readonly');
    await dashboard();
    return;
  }
  pk = store.passkey;
  if (pk) {
    // The address comes from the extension the wallet was created with; it
    // keeps that address when the passkey moves it to a newer extension.
    // Passkeys saved without their wallet predate the upgradable code, so
    // they are on the fixed code hash.
    wallet = (pk as Passkey & { wallet?: string }).wallet ?? core.wallet_account_id(cfg.wallet_code_hash, pk.publicKey, cfg.extension);
    if (Date.now() - lastActive() > LOCK_MS) lock();
    busy('Opening your wallet…');
    await backToWallet();
    busy(null);
    watchIdle();
  } else {
    start();
  }
}

// ---- Locking after a while away ----
// A screen lock, not a key: what's on screen stays hidden until the
// passkey answers. Money never depended on it: every send and approval asks
// the passkey anyway, and balances are public on-chain.

const LOCK_MS = 15 * 60 * 1000;
const ACTIVE_KEY = 'marvii-near:active';
function lastActive(): number {
  try {
    return Number(localStorage.getItem(ACTIVE_KEY) ?? Date.now());
  } catch {
    return Date.now();
  }
}
function touch() {
  try {
    localStorage.setItem(ACTIVE_KEY, String(Date.now()));
  } catch {}
}
/** Locks after LOCK_MS without a tap, key or scroll, here or in another tab. */
function watchIdle() {
  touch();
  let last = 0;
  const seen = () => {
    if (document.getElementById('lock') || Date.now() - last < 5000) return;
    last = Date.now();
    touch();
  };
  for (const ev of ['pointerdown', 'keydown', 'scroll', 'wheel', 'touchstart']) addEventListener(ev, seen, { passive: true, capture: true });
  const check = () => {
    // Never mid-action: a passkey sheet or a send may be open.
    if (document.getElementById('busy') || document.getElementById('lock')) return;
    if (Date.now() - lastActive() > LOCK_MS) lock();
  };
  setInterval(check, 30000);
  document.addEventListener('visibilitychange', () => document.visibilityState === 'visible' && check());
}
function lock() {
  if (document.getElementById('lock') || !pk) return;
  app.inert = true;
  document.getElementById('done')?.remove();
  const el = document.createElement('div');
  el.id = 'lock';
  el.className = 'lock';
  el.innerHTML = `<div class="lock-card" role="dialog" aria-modal="true" aria-labelledby="lock-h">
    <div class="lock-ic">${MARK}</div>
    <h2 id="lock-h">Wallet locked</h2>
    <p class="small muted">You were away for a while. Unlock with your passkey to continue.</p>
    <button class="primary big" type="button">Unlock with passkey</button>
    <div class="status"></div>
  </div>`;
  document.body.appendChild(el);
  const btn = el.querySelector('button')!;
  const st = el.querySelector<HTMLElement>('.status')!;
  btn.onclick = async () => {
    btn.disabled = true;
    st.textContent = '';
    try {
      const challenge = Array.from(crypto.getRandomValues(new Uint8Array(32)), (b) => b.toString(16).padStart(2, '0')).join('');
      await signChallenge(pk!, challenge);
      el.remove();
      app.inert = false;
      touch();
    } catch (e) {
      st.className = 'status error';
      st.textContent = /cancel|not allowed|abort/i.test(String((e as Error).message ?? e)) ? 'Not unlocked. Try again.' : String((e as Error).message ?? e);
    } finally {
      btn.disabled = false;
    }
  };
  btn.focus();
}


/** First time here: welcome, then create the passkey (and a name), then ready. */
function start() {
  const onDomain = onPasskeyDomain();
  const amber = (title: string, body: string, link = '') => `<section style="margin-top: 26px; padding: 14px 16px; border-radius: 20px; background: rgba(240,190,85,0.10); border: 1px solid rgba(240,190,85,0.45)"><div style="font-size: 15px; font-weight: 600; color: var(--mv-brass)">${title}</div><div style="font-size: 13px; margin-top: 4px">${body}</div>${link}</section>`;
  render(`<section class="screen on" id="setup-1">${SCREENS.Setup1({
    noticeHtml: onDomain ? '' : `<p style="margin: 0 0 12px; text-align: center; font-size: 14px; color: var(--mv-ink2)">Marvii passkeys belong to <a href="https://${esc(RP_ID)}">${esc(RP_ID)}</a>. Create and use your wallet there.</p>`,
    createAttrHtml: onDomain ? '' : ' data-off aria-disabled="true"',
  })}</section>
    <section class="screen on" id="setup-2" hidden>${SCREENS.Setup2({
    ...DEMO.Setup2(),
    nameHtml: cfg.names ? `<label style="display: block; margin-top: 14px; background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 12px 16px">
<span style="font-size: 13px; color: var(--mv-ink2)">Wallet name · optional</span>
<div style="display: flex; align-items: baseline; margin-top: 4px"><input id="name" autocomplete="off" autocapitalize="none" spellcheck="false" placeholder="alice" style="width: 52px; background: none; border: 0; color: var(--mv-ink); font: 600 18px 'Geist Variable', sans-serif; outline: none; padding: 0"><span style="font-size: 18px; color: var(--mv-ink2)">.${esc(cfg.names)}</span><span id="name-note" style="margin-left: auto; font-size: 13px; color: var(--mv-ink2)"></span></div>
</label>` : '',
  })}</section>
    <section class="screen on" id="sign-in" hidden>${SCREENS.SignIn({})}</section>`);
  const show = (n: number) => {
    document.getElementById('setup-1')!.hidden = n !== 1;
    document.getElementById('setup-2')!.hidden = n !== 2;
    document.getElementById('sign-in')!.hidden = n !== 0;
  };
  signInPage(() => show(1));
  const tap = (id: string, fn: () => void) => {
    document.getElementById(id)!.onclick = (e) => {
      e.preventDefault();
      fn();
    };
  };
  tap('to-create', () => show(2));
  tap('setup-back', () => show(1));
  tap('have-one', () => (onDomain ? show(0) : void (document.getElementById('have-one')!.textContent = `Open https://${RP_ID} to sign in`)));
  const nameInput = document.getElementById('name') as HTMLInputElement | null;
  const note = document.getElementById('name-note');
  if (nameInput && note) {
    watchName(nameInput, note);
    const ctx2d = document.createElement('canvas').getContext('2d');
    const fit = () => {
      if (!ctx2d) return;
      ctx2d.font = getComputedStyle(nameInput).font;
      nameInput.style.width = `${Math.ceil(ctx2d.measureText(nameInput.value || nameInput.placeholder).width) + 3}px`;
    };
    nameInput.addEventListener('input', fit);
    fit();
    // "is available" reads as one green word next to the name.
    new MutationObserver(() => {
      const t = note.textContent ?? '';
      note.style.color = / is available$/.test(t) ? 'var(--mv-success)' : 'var(--mv-ink2)';
      if (/ is available$/.test(t)) note.textContent = 'Available';
    }).observe(note, { childList: true, characterData: true, subtree: true });
  }
  document.getElementById('create')!.onclick = async (e) => {
    e.preventDefault();
    try {
      const chosen = nameInput?.value.trim() ?? '';
      if (chosen) {
        const p = nameProblem(chosen);
        if (p) throw new Error(p);
        if (!(await nameAvailable(chosen))) throw new Error('That name is taken. Try another.');
      }
      busy('Creating your passkey…');
      const p = await createPasskey(`Marvii ${new Date().toISOString().slice(0, 10)}`);
      pk = p;
      // New wallets use the upgradable code (our Global Deployer instance).
      wallet = core.wallet_account_id(cfg.wallet_code ?? cfg.wallet_code_hash, p.publicKey, cfg.extension);
      store.passkey = { ...p, wallet } as Passkey;
      busy('Activating your wallet: approve with your passkey once more…');
      // With a name, the same tap that activates the wallet registers it.
      const msg = chosen ? registerMessage(chosen) : core.empty_message(cfg.chain_id, wallet, nonce(), createdAt());
      // Phones can drop the connection while the passkey sheet is open, so
      // whatever the relay call says, wait for the account itself.
      await within(signAndRelay(msg), 90000).catch(() => null);
      busy('Setting up your wallet…');
      const created = await until(() => account(wallet), 60000);
      if (!created) throw new Error('Activation did not go through. Please try again.');
      // The relayer's gift towards grant deposits; it can say no (daily
      // limits). The wallet works without it, but granting needs some NEAR.
      const fundError = await within(relayer('/wallet/fund', { public_key: p.publicKey, wallet }), 30000).then(() => null, (e) => String((e as Error).message ?? e));
      const named = chosen && cfg.names ? await view<string | null>(cfg.names, 'name_of', { wallet }).catch(() => null) : null;
      busy(null);
      const warn = fundError && fundError !== 'already funded'
        ? `The free testnet NEAR wasn't sent (${esc(fundError)}). To give apps and agents permission, deposit about 0.1 NEAR first.`
        : chosen && !named ? `The name ${esc(chosen)} couldn't be registered. You can choose one from your NEAR page.` : '';
      render(`<section class="screen on" id="setup-3">${SCREENS.Setup3({
        name: named ?? 'Your wallet',
        lead: 'Your passkey owns it, and your address on every chain is ready when you need it. No seed phrase to keep.',
        cardHtml: (warn ? amber('One thing', warn) : '') + amber('Add a second passkey', 'If you lose this phone, a second passkey on another device gets you back in.', '<a href="#" data-off aria-disabled="true" style="display: inline-block; margin-top: 10px; font-size: 14px; font-weight: 600">Add one now ›</a>'),
      })}</section>`);
      document.getElementById('open-wallet')!.onclick = async (e) => {
        e.preventDefault();
        busy('Opening your wallet…');
        await backToWallet();
        busy(null);
        watchIdle();
      };
    } catch (e) {
      busy(null);
      status(String((e as Error).message ?? e), 'error');
    }
  };
}

/** Sign in with a passkey made on another device (synced by iCloud Keychain,
 *  Google Password Manager or a password manager): the passkey signs, the
 *  page recovers its public key and finds the wallet it owns on-chain. */
function signInPage(back: () => void) {
  const box = document.getElementById('sign-in')!;
  const backLink = box.querySelector<HTMLAnchorElement>('a[aria-label="Back"]')!;
  backLink.onclick = (e) => {
    e.preventDefault();
    e.stopPropagation();
    back();
  };
  const go = Array.from(box.querySelectorAll<HTMLAnchorElement>('a')).find((a) => a.textContent === 'Use my passkey')!;
  go.insertAdjacentHTML('beforebegin', '<div class="status page-status" style="text-align: center; margin: 0 0 10px"></div>');
  const st = box.querySelector<HTMLElement>('.page-status')!;
  go.onclick = async (e) => {
    e.preventDefault();
    st.className = 'status page-status';
    st.textContent = '';
    try {
      const a = await discoverPasskey();
      busy('Finding your wallet…');
      const keys = await recoverKeys(a.authenticatorData, a.clientDataJSON, a.signature);
      const exts = [cfg.extension, ...(cfg.known_extensions ?? []).filter((x) => x !== cfg.extension)];
      let found: { publicKey: string; wallet: string } | null = null;
      const codes = cfg.wallet_codes ?? [cfg.wallet_code_hash];
      search: for (const publicKey of keys) {
        for (const code of codes) {
          for (const ext of exts) {
            const id = core.wallet_account_id(code, publicKey, ext);
            if (await account(id)) {
              found = { publicKey, wallet: id };
              break search;
            }
          }
        }
        if (found) break;
      }
      // A backup passkey (wallet v2): its key doesn't give the wallet's
      // address, so it names the wallet in its user handle. Trust that only
      // if the wallet lists this key.
      let key: string | undefined;
      if (!found && a.walletHint) {
        const v = await view<KeysView>(a.walletHint, 'm_keys', {}).catch(() => null);
        const mine = keys.map((k) => core.compress_public_key(k)).find((k) => v?.keys.includes(k));
        if (mine) {
          const first = core.first_key_hex(await view<string>(a.walletHint, 'w_public_key', {}));
          found = { publicKey: first, wallet: a.walletHint };
          if (mine !== first) key = mine;
        }
      }
      if (!found) throw new Error('No Marvii wallet belongs to this passkey here. Check you picked the right one, or create a wallet.');
      pk = { credentialId: a.credentialId, publicKey: found.publicKey, ...(key ? { key } : {}) };
      wallet = found.wallet;
      store.passkey = { ...pk, wallet } as Passkey;
      touch();
      busy('Opening your wallet…');
      await backToWallet();
      busy(null);
      watchIdle();
    } catch (err) {
      busy(null);
      const m = String((err as Error).message ?? err);
      st.className = 'status page-status error';
      st.textContent = /cancel|not allowed|abort/i.test(m) ? 'No passkey was chosen. Try again.' : m;
    }
  };
}

const nonce32 = () => crypto.getRandomValues(new Uint32Array(1))[0];
const nonce = () => crypto.getRandomValues(new Uint32Array(1))[0];
// A minute early: the wallet refuses messages dated after the block time.
const createdAt = () => BigInt(Math.floor(Date.now() / 1000) - 60);

type Outcome = { tx_hash: string; ok: boolean; failures: unknown[]; logs: string[] };

/** A proof made by a passkey the wallet added names that key (wallet v2);
 *  the first passkey's proofs stay as they are. */
const namedProof = (proof: string) => (pk?.key ? JSON.stringify({ ...JSON.parse(proof), key: pk.key }) : proof);

type KeysView = { keys: string[]; first_removed: boolean; nonce: number; pending: { id: number; change: { type: 'add' | 'remove'; key: string }; ready_at_ms: number }[]; delay_ms: number };

/** The wallet's passkeys, or null while it still runs v1 code (one passkey). */
async function walletKeys(): Promise<KeysView | null> {
  return view<KeysView>(wallet, 'm_keys', {}).catch(() => null);
}

/** Has the passkey sign a key change (wallet v2) and sends it through the relayer. */
async function signKeyChange(action: unknown): Promise<Outcome> {
  const v = await walletKeys();
  if (!v) throw new Error('This wallet needs the wallet update first');
  const msg = { chain_id: cfg.chain_id, signer_id: wallet, nonce: v.nonce, expires_at_ms: Date.now() + 10 * 60_000, action };
  const a = await signChallenge(pk!, core.key_message_hash(JSON.stringify(msg)));
  const proof = namedProof(core.make_proof(a.authenticatorData, a.clientDataJSON, a.signature));
  return relayer<Outcome>('/wallet/keys', { public_key: pk!.publicKey, msg, proof });
}

/** This passkey's own key, compressed. */
const myKey = () => pk?.key ?? core.compress_public_key(pk!.publicKey);

/** Has the passkey sign this exact message and sends it through the relayer. */
async function signAndRelay(msgJson: string, pendingId?: number): Promise<Outcome> {
  const msg = core.normalize_request(msgJson);
  const challenge = core.request_hash(msg);
  const a = await signChallenge(pk!, challenge);
  const proof = namedProof(core.make_proof(a.authenticatorData, a.clientDataJSON, a.signature));
  if (!core.verify_proof(pk!.publicKey, msg, proof)) throw new Error('The passkey signature does not verify');
  // The same signed message can be sent again without another tap: if an
  // earlier attempt did land, the wallet refuses the repeat (same nonce).
  // Errors that can never succeed aren't retried.
  const permanent = /does not verify|not a Marvii wallet|wrong chain_id|nonce already used|expired/i;
  for (let attempt = 1; ; attempt++) {
    try {
      return await relayer<Outcome>('/wallet/relay', { public_key: pk!.publicKey, msg: JSON.parse(msg), proof, pending_id: pendingId });
    } catch (e) {
      if (attempt >= 3 || permanent.test(String((e as Error).message))) throw e;
      await new Promise((r) => setTimeout(r, 3000 * attempt));
    }
  }
}

async function evmAddress(): Promise<string> {
  const k = await view<string>(cfg.signer, 'derived_public_key', { path: 'evm', predecessor: wallet, domain_id: 0 });
  return core.evm_address(k);
}

async function evmRpc(rpcUrl: string, method: string, params: unknown[]) {
  const r = await fetch(rpcUrl, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
    // A chain whose RPC hangs shows "–" rather than loading forever.
    signal: AbortSignal.timeout(8000),
  }).then((r) => r.json());
  if (r.error || typeof r.result !== 'string') throw new Error('rpc');
  return BigInt(r.result);
}

const fmtUnits = (n: bigint, decimals: number, shown = 4): string => {
  const d = 10n ** BigInt(decimals);
  return `${n / d}.${((n % d) * 10n ** BigInt(shown) / d).toString().padStart(shown, '0')}`;
};

async function evmBalance(rpcUrl: string, addr: string, sym: string): Promise<string> {
  return `${fmtUnits(await evmRpc(rpcUrl, 'eth_getBalance', [addr, 'latest']), 18)} ${sym}`;
}

async function tokenBalance(rpcUrl: string, token: string, addr: string, decimals: number): Promise<string> {
  // balanceOf(address) = 0x70a08231 (cast sig)
  const data = '0x70a08231' + addr.slice(2).toLowerCase().padStart(64, '0');
  return fmtUnits(await evmRpc(rpcUrl, 'eth_call', [{ to: token, data }, 'latest']), decimals, 2);
}

type Session = {
  grant: { label: string; public_key: string; expires_at_ms: number; inactivity_ms: number; caps: { asset: string; daily: string }[]; evm_venues: { chain_id: number; to: string; selector: string }[]; near_venues: { receiver_id: string; method: string }[]; hl_markets?: { asset: number; max_leverage: number }[] };
  nonce: number;
  last_used_ms: number;
  revoked: boolean;
};

/** What the Deposit sheet shows for each row. */
const deposits: Record<string, { address: string; name?: string; explorer?: string }> = {};
/** Send and Receive, at the top of a chain's page. */
function setActions(id: string, sendChain?: number | string) {
  sendKeys[id] = sendChain;
  drawChain(id);
}

/** Deposit: the address to send to, as text and a QR code. */
/** Which chain Receive shows. */
let receiveId = 'chain-near';
function depositSheet(id: string) {
  receiveId = id;
  if (location.hash.startsWith('#/receive')) drawReceive();
  else location.hash = '#/receive';
}

/** Receive (the Receive board): one chip per address, its QR code and the address. */
function drawReceive() {
  const box = document.getElementById('receive-screen');
  if (!box) return;
  const id = receiveId;
  const d = deposits[id];
  const evm = EVM_CHAINS.some((c) => `chain-${c.id}` === id);
  const chain = chainList.find(([x]) => x === id)?.[1] ?? '';
  const firstEvm = chainList.find(([x]) => EVM_CHAINS.some((c) => `chain-${c.id}` === x))?.[0];
  const chips = chainList
    .filter(([x]) => !EVM_CHAINS.some((c) => `chain-${c.id}` === x) || x === firstEvm)
    .map(([x, n]) => ({ label: x === firstEvm ? 'EVM' : n, attrHtml: deposits[x]?.address ? `role="button" tabindex="0" data-deposit="${x}"` : 'data-off', ...chipStyle(x === id || (evm && x === firstEvm)) }));
  const shown = d?.name ?? d?.address ?? '';
  let qrBox = '0 0 29 29';
  let qrPath = '';
  if (shown) {
    const qr = qrcode(0, 'M');
    qr.addData(shown);
    qr.make();
    const n = qr.getModuleCount();
    qrBox = `0 0 ${n} ${n}`;
    for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) if (qr.isDark(r, c)) qrPath += `M${c},${r}h1v1h-1z`;
  }
  const where = evm ? 'EVM' : chain;
  const grouped = /^0x[0-9a-f]{40}$/i.test(shown) ? shown.replace(/(.{4})/g, '$1 ').trim().replace(/^((?:\S+ ){4}\S+) /, '$1<br>') : esc(shown);
  const test = cfg.chain_id === 'mainnet' ? '' : ' test network';
  box.innerHTML = SCREENS.Receive({
    chains: chips, qrBox, qr: qrPath, label: shown ? `Your ${where} ${d?.name ? 'name' : 'address'}` : 'Loading your address…',
    addrHtml: grouped + (d?.name ? `<div style="font-size: 12px; color: var(--mv-ink2); margin-top: 6px">Account ${esc(d.address)}</div>` : ''),
    copy: shown, shareAttrHtml: 'share' in navigator ? '' : 'hidden',
    note: id === 'chain-near'
      ? d?.name ? 'Send NEAR or tokens to this name from any wallet or exchange. It forwards everything to your account.' : "Some NEAR wallets don't accept this address yet. Choose a name for one that works everywhere."
      : evm ? `The same address works on every EVM chain Marvii supports. Only send EVM tokens here${test ? ', on test networks' : ''}.` : `Send only ${chain}${test} coins to this address.`,
  });
  // Each chain chip gets its logo.
  box.querySelectorAll<HTMLElement>('[data-deposit], [data-off]').forEach((c) => {
    const x = c.dataset.deposit ?? chainList.find(([, n]) => n === c.textContent?.trim())?.[0] ?? '';
    const icon = ICONS[c.textContent?.trim() === 'EVM' ? 'ETH' : x];
    if (icon) {
      c.insertAdjacentHTML('afterbegin', `<span class="chip-logo" aria-hidden="true">${svgCopy(icon)}</span>`);
      c.style.paddingLeft = '6px';
    }
  });
  // One EVM address works on every EVM network: name them all.
  if (evm) {
    const nets = [...EVM_CHAINS.map((c) => ({ icon: `chain-${c.id}`, name: c.name })), { icon: 'chain-998', name: 'Hyperliquid' }];
    box.insertAdjacentHTML('beforeend', `<div class="recv-nets-title">You can receive on all ${nets.length} of these${test ? ' test networks' : ''}</div>
      <ul class="recv-nets">${nets.map((n) => `<li>${n.name === 'Hyperliquid' ? '<a href="#/hyperliquid">' : ''}<span class="recv-net-logo" aria-hidden="true">${ICONS[n.icon] ? svgCopy(ICONS[n.icon]) : ''}</span>${esc(n.name)}${n.name === 'Hyperliquid' ? ' ›</a>' : ''}</li>`).join('')}</ul>
      <p class="recv-nets-note">Hyperliquid: funds sent to this address there land in your spot balance. <a href="#/hyperliquid">Open Hyperliquid</a></p>`);
  }
  const sh = document.getElementById('share');
  if (sh) sh.onclick = (e) => {
    e.preventDefault();
    navigator.share({ text: shown }).catch(() => {});
  };
}

/** A card of [title, subtitle] lines, each with a mark or a number. */
function lines(items: { t: string; s?: string; mark?: string; href?: string }[]) {
  return `<section style="background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 2px 16px">${items
    .map((x, i) => {
      const st = `display: flex; align-items: center; gap: 12px; padding: 12px 0; color: var(--mv-ink); border-bottom: ${i < items.length - 1 ? '1px solid var(--mv-line)' : '0'}`;
      const mark = `<span style="width: 28px; height: 28px; border-radius: 9px; background: rgba(149,142,255,0.16); color: var(--mv-iris); font-size: 14px; font-weight: 700; display: flex; align-items: center; justify-content: center; flex: none">${x.mark ?? '✓'}</span>`;
      const body = `${mark}<span style="flex: 1; min-width: 0"><span style="display: block; font-size: 15px; font-weight: 600">${x.t}</span>${x.s ? `<span style="display: block; font-size: 13px; color: var(--mv-ink2); line-height: 1.4">${x.s}</span>` : ''}</span>${x.href ? '<span style="color: var(--mv-ink2)">›</span>' : ''}`;
      return x.href ? `<a href="${x.href}" style="${st}">${body}</a>` : `<div style="${st}">${body}</div>`;
    })
    .join('')}</section>`;
}

/** The pages that aren't live yet, said plainly: New permission (permissions
 *  start in the app), Protean (Marvii's own agent) and Buy with card. */
function drawSoon() {
  const testnet = cfg.chain_id !== 'mainnet';
  const pn = document.getElementById('perm-new-screen');
  if (pn) {
    pn.innerHTML = `${UI.head('New permission', '#/agents')}
<p style="margin: 14px 0 0; font-size: 15px; color: var(--mv-ink2); line-height: 1.45">An app or agent asks for what it needs; you check it here and grant it with your passkey. Your wallet never hands over its keys.</p>
${UI.label('How it works')}
${lines([
  { mark: '1', t: 'Start in the app', s: 'Choose "Connect Marvii" in the app or agent you want to use.' },
  { mark: '2', t: 'It sends you a permission link', s: 'The link opens here and shows where it can act and its daily limits.' },
  { mark: '3', t: 'Grant with your passkey', s: 'Limits are checked on-chain. Revoke it any time from Permissions.' },
])}
${UI.label('Have a permission link?')}
<form id="pn-form" style="display: flex; gap: 8px; align-items: center; background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 999px; padding: 6px 6px 6px 16px">
<label style="flex: 1; min-width: 0"><span style="position: absolute; left: -9999px">Permission link</span><input id="pn-link" placeholder="Paste the link" autocomplete="off" style="width: 100%; background: none; border: 0; color: var(--mv-ink); font: 15px 'Geist Variable', sans-serif; outline: none"></label>
<button class="board-btn" style="width: auto; height: 40px; padding: 0 18px; font-size: 15px">Open</button></form>
<div class="page-status status"></div>
${UI.label('Ready to connect')}
${lines([{ mark: 'P', t: 'Protean', s: "Marvii's own agent. Coming soon.", href: '#/protean' }])}
<div style="margin: 22px 0 28px; text-align: center"><button type="button" class="link-btn" id="pn-hand" style="font-size: 14px; color: var(--mv-ink2)">Building an agent? Add a key by hand</button></div>`;
    (document.getElementById('pn-form') as HTMLFormElement).onsubmit = (e) => {
      e.preventDefault();
      const v = (document.getElementById('pn-link') as HTMLInputElement).value.trim();
      const link = v.match(/#\/connect\?r=[A-Za-z0-9_-]+$/);
      if (!link) {
        status("That isn't a Marvii permission link. It ends in #/connect?r=…", 'error');
        return;
      }
      location.hash = link[0];
      connectFromLink().catch((err) => status(`That permission link can't be used: ${(err as Error).message ?? err}`, 'error'));
    };
    document.getElementById('pn-hand')!.onclick = () => (location.hash = '#/perm-hand');
  }
  const pr = document.getElementById('protean-screen');
  if (pr) {
    pr.innerHTML = `<header style="display: flex; align-items: center; gap: 12px">
<span style="width: 48px; height: 48px; border-radius: 16px; background: var(--mv-iris); color: var(--mv-paper); display: flex; align-items: center; justify-content: center; flex: none"><svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linejoin="round" aria-hidden="true"><path d="M12 3l1.8 4.7L18.5 9.5l-4.7 1.8L12 16l-1.8-4.7L5.5 9.5l4.7-1.8z"/><path d="M18 15l.8 2.2L21 18l-2.2.8L18 21l-.8-2.2L15 18l2.2-.8z"/></svg></span>
<div style="flex: 1"><h1 style="margin: 0; font-size: 22px; font-weight: 700">Protean</h1><div style="font-size: 13px; color: var(--mv-ink2)">Your agent · coming soon</div></div></header>
${UI.notice("Protean isn't connected yet", "Protean is Marvii's own agent: you ask in plain words, and it acts only within the permissions you grant. It isn't live in this wallet yet.", 'iris')}
${UI.label('What it will do')}
${lines([
  { t: 'Tasks in plain words', s: '"Every Monday, put half my idle USDC into the best rate."' },
  { t: 'Playbooks', s: 'Save a task once and turn it on; it runs on schedule.' },
  { t: 'Stay inside your limits', s: 'Venues and daily limits are checked on-chain, not just promised.' },
  { t: 'Ask before anything else', s: 'Anything outside its permission needs your passkey.' },
])}
${UI.label('You can already')}
${lines([
  { mark: '+', t: 'Connect another agent', s: 'Grant an app limited access with a permission link.', href: '#/perm-new' },
  { mark: '◎', t: 'See your permissions', s: 'What each agent may do, and revoke it.', href: '#/agents' },
])}
<div style="height: 12px"></div>`;
  }
  const buy = document.getElementById('buy-screen');
  if (buy) {
    buy.innerHTML = `${UI.head('Buy with card', '#/add')}
${UI.notice("Card purchases aren't available yet", testnet ? "This wallet is on testnet, where coins can't be bought: get test coins from a faucet, or receive them from another testnet wallet." : 'Buying crypto with a card is coming. Until then, use one of the ways below.')}
${UI.label('Other ways to add funds')}
${lines([
  { mark: '⇣', t: 'From an exchange', s: 'Withdraw to your own Marvii address.', href: '#/from-exchange' },
  { mark: '⌗', t: 'Receive', s: 'Show your address or QR code.', href: '#/receive' },
  { mark: '⇄', t: 'Top up from another chain', s: 'Move coins you already hold.', href: '#/topup' },
])}`;
  }
}

/** From an exchange (the FromExchange board): pick what you're sending, get
 *  your own address for its network, and what to choose on the exchange. */
let exPick = 0;
function drawFromExchange() {
  const box = document.getElementById('exchange-screen');
  if (!box) return;
  const evmId = (n: number) => `chain-${n}`;
  const opts: { sym: string; net: string; id: string }[] = [
    { sym: 'NEAR', net: 'NEAR', id: 'chain-near' },
    { sym: 'USDC', net: 'Base', id: evmId(84532) },
    { sym: 'ETH', net: 'Base', id: evmId(84532) },
    { sym: 'USDC', net: 'Arbitrum', id: evmId(421614) },
    { sym: 'ETH', net: 'Ethereum', id: evmId(11155111) },
    { sym: 'USDC', net: 'Solana', id: 'chain-solana' },
    { sym: 'SOL', net: 'Solana', id: 'chain-solana' },
    { sym: 'BTC', net: 'Bitcoin', id: 'chain-bitcoin' },
    ...chainList
      .filter(([id]) => !['chain-near', 'chain-solana', 'chain-bitcoin'].includes(id) && !EVM_CHAINS.some((c) => evmId(c.id) === id))
      .map(([id, name]) => ({ sym: natives[id]?.sym.toUpperCase() || name, net: name, id })),
  ].filter((o) => chainList.some(([id]) => id === o.id));
  if (exPick >= opts.length) exPick = 0;
  const o = opts[exPick];
  const d = o ? deposits[o.id] : undefined;
  const addr = o?.id === 'chain-near' ? d?.name ?? d?.address ?? '' : d?.address ?? '';
  const testnet = cfg.chain_id !== 'mainnet';
  const step = (t: string) => `<div style="margin: 20px 0 8px; font-size: 13px; font-weight: 600; color: var(--mv-ink2)">${t}</div>`;
  box.innerHTML = `${UI.head('From an exchange', '#/add')}
<p style="margin: 12px 4px 0; font-size: 15px; color: var(--mv-ink2)">Withdraw from your exchange to your own Marvii address.</p>
${testnet ? UI.notice('This wallet is on testnet', 'Exchanges send real coins. Don’t withdraw from an exchange to a testnet wallet: use a faucet or another testnet wallet instead. This page shows how it will work on mainnet.') : ''}
${step('1 · What you’re sending')}
<div class="ex-opts">${opts.map((x, i) => `<button type="button" class="ex-opt" data-ex="${i}" aria-pressed="${i === exPick}">${coinLogo(x.sym, x.net, 22)}${esc(x.sym)} · ${esc(x.net)}</button>`).join('')}</div>
${step('2 · Paste this address on the exchange')}
<section style="background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 16px">
<div style="font-size: 13px; color: var(--mv-ink2)">Your ${esc(o?.net ?? '')} ${o?.id === 'chain-near' && d?.name ? 'name' : 'address'}</div>
<div style="margin-top: 6px; font-family: 'Geist Mono Variable', monospace; font-size: 15px; line-height: 1.5; overflow-wrap: anywhere">${addr ? esc(addr) : 'Loading your address…'}</div>
${addr ? `<div style="display: flex; gap: 8px; margin-top: 12px"><a href="#" data-copy="${esc(addr)}" class="ex-act">Copy</a><a href="#/receive" data-deposit="${esc(o!.id)}" class="ex-act">Show QR</a></div>` : ''}
</section>
${step('3 · On the exchange, choose')}
${UI.card(UI.row('Network', esc(o?.net ?? '')) + UI.row('Memo or tag', 'Not needed', { last: true }))}
${UI.notice(`Pick ${esc(o?.net ?? '')} on the exchange`, `Sending ${esc(o?.sym ?? '')} on a different network to this address can lose it.`, 'iris')}
<div style="margin: 20px 0 28px"><a href="#/" class="board-link" style="margin: 0; background: var(--mv-iris); color: var(--mv-paper)">Done, I’ve sent it</a><p style="margin: 10px 0 0; text-align: center; font-size: 13px; color: var(--mv-ink2)">It shows on Assets when it lands, usually within minutes.</p></div>`;
  box.querySelectorAll<HTMLElement>('[data-ex]').forEach((b) => (b.onclick = () => {
    exPick = Number(b.dataset.ex);
    drawFromExchange();
  }));
}

/** Add funds (the AddFunds board): the ways in, with the ones not built yet greyed. */
function drawAddFunds() {
  const box = document.getElementById('add-screen');
  if (!box) return;
  const off = 'data-off title="Not available yet"';
  const ways = DEMO.AddFunds().ways.map((w: any, i: number) => ({ ...w, href: ['#/buy', '#/from-exchange', '#/receive', '#/topup', '#/add'][i], attrHtml: i === 4 ? off : '' }));
  box.innerHTML = SCREENS.AddFunds({ ways });
}

// ---- Assets home: the account, a headline, quick actions, and every chain as a row ----

let chainList: [string, string][] = [];
/** What each chain's row shows: the native amount and symbol, once loaded. */
const natives: Record<string, { amount: number; sym: string; text: string }> = {};
/** How Send starts on each chain (undefined: Send isn't built there yet). */
const sendKeys: Record<string, number | string | undefined> = {};
/** Mainnet USD prices by symbol, from NEAR Intents' token list. On testnet
 *  only when the viewer turns on "mainnet prices" (test coins have no value). */
const prices: Record<string, number> = {};
const TEST_PRICES_KEY = 'marvii-near:mainnet-prices';
let testPrices = (() => {
  try {
    return localStorage.getItem(TEST_PRICES_KEY) === '1';
  } catch {
    return false;
  }
})();
/** Whether amounts show in dollars: always on mainnet, by choice on testnet. */
const showPrices = () => cfg.chain_id === 'mainnet' || testPrices;
/** True when testnet balances are priced at mainnet prices (and must say so). */
const borrowedPrices = () => cfg.chain_id !== 'mainnet' && testPrices;

function loadPrices() {
  if (!showPrices()) return;
  get(`${RELAYER}/intents/tokens`)
    .then((t: IntentsToken[]) => {
      if (!showPrices()) return;
      for (const x of t) if (x.price && !(x.symbol.toUpperCase() in prices)) prices[x.symbol.toUpperCase()] = x.price;
      if (prices.WNEAR && !prices.NEAR) prices.NEAR = prices.WNEAR;
      pricesChanged();
    })
    .catch(() => {});
}

// ---- Price charts: market history from Hyperliquid's public data ----
// Hyperliquid's mainnet info API (no key) serves candles for every perp it
// lists. Its coin list is read at runtime, so a coin it doesn't list simply
// gets no chart. These are mainnet market prices, also shown on testnet.
const HL_MARKET = 'https://api.hyperliquid.xyz/info';
const CHART_RANGES = [
  { label: '1D', ms: 86_400_000, iv: '15m', words: 'past day' },
  { label: '1W', ms: 7 * 86_400_000, iv: '1h', words: 'past week' },
  { label: '1M', ms: 30 * 86_400_000, iv: '4h', words: 'past month' },
  { label: '1Y', ms: 365 * 86_400_000, iv: '1d', words: 'past year' },
];
let chartRange = 0;
/** Wrapped coins track the coin they wrap. */
const MARKET_ALIAS: Record<string, string> = { WNEAR: 'NEAR', WETH: 'ETH', WBTC: 'BTC', GRAM: 'TON' };
const STABLES = new Set(['USDC', 'USDT', 'USDC.E', 'AUSDC']);
let marketCoins: Set<string> | null = null;
let marketCoinsAsked = false;
/** [time ms, close] by `coin:range`; null when there's no history. */
const series: Record<string, [number, number][] | null> = {};
const seriesAsked = new Set<string>();
const marketCoin = (sym: string) => {
  const c = MARKET_ALIAS[sym.toUpperCase()] ?? sym.toUpperCase();
  return marketCoins?.has(c) ? c : null;
};
/** Asks for what a chart needs (the coin list, then the candles) and calls
 *  `done` once something new arrives. Returns the series if it's here. */
function needSeries(sym: string, range: number, done: () => void): [number, number][] | null | undefined {
  if (!marketCoins) {
    if (!marketCoinsAsked) {
      marketCoinsAsked = true;
      post(HL_MARKET, { type: 'meta' })
        .then((m: any) => {
          marketCoins = new Set((m.universe ?? []).filter((u: any) => !u.isDelisted).map((u: any) => String(u.name)));
          chartsChanged();
        })
        .catch(() => {
          marketCoins = new Set();
          chartsChanged();
        });
    }
    return undefined;
  }
  const coin = marketCoin(sym);
  if (!coin) return null;
  const key = `${coin}:${range}`;
  if (key in series) return series[key];
  if (!seriesAsked.has(key)) {
    seriesAsked.add(key);
    const r = CHART_RANGES[range];
    const end = Date.now();
    post(HL_MARKET, { type: 'candleSnapshot', req: { coin, interval: r.iv, startTime: end - r.ms, endTime: end } })
      .then((c: any[]) => {
        const pts = (Array.isArray(c) ? c : []).map((x) => [Number(x.t), Number(x.c)] as [number, number]).filter(([t, v]) => Number.isFinite(t) && v > 0);
        series[key] = pts.length > 1 ? pts : null;
        done();
      })
      .catch(() => {
        series[key] = null;
        done();
      });
  }
  return undefined;
}
function chartsChanged() {
  renderAssets();
  const v = document.querySelector('.view.on')?.getAttribute('data-view') ?? '';
  if (v.startsWith('chain-')) drawChain(v);
}
/** SVG paths for a line and the area under it, `w`×`h`. */
function chartPaths(pts: [number, number][], w: number, h: number) {
  const t0 = pts[0][0];
  const t1 = pts[pts.length - 1][0];
  const vs = pts.map((p) => p[1]);
  const lo = Math.min(...vs);
  const hi = Math.max(...vs);
  const x = (t: number) => ((t - t0) / (t1 - t0 || 1)) * w;
  const y = (v: number) => 6 + (1 - (v - lo) / (hi - lo || 1)) * (h - 12);
  const line = pts.map(([t, v], i) => `${i ? 'L' : 'M'}${x(t).toFixed(1)},${y(v).toFixed(1)}`).join('');
  return { line, area: `${line}L${w},${h}L0,${h}Z` };
}
const fmtPrice = (v: number) => `$${v.toLocaleString('en-US', { minimumFractionDigits: v < 1 ? 4 : 2, maximumFractionDigits: v < 1 ? 4 : 2 })}`;
function moveHtml(from: number, to: number, money: (n: number) => string, words = '') {
  const d = to - from;
  const pct = from ? (d / from) * 100 : 0;
  const c = d > 0 ? 'var(--mv-success)' : d < 0 ? 'var(--mv-warning)' : 'var(--mv-ink2)';
  const sign = d > 0 ? '+' : d < 0 ? '−' : '';
  return `<span style="color: ${c}; font-size: 17px; font-weight: 500">${sign}${money(Math.abs(d))}</span><span style="background: color-mix(in srgb, ${c} 16%, transparent); color: ${c}; border-radius: 8px; padding: 2px 8px; font-size: 15px; font-weight: 600">${sign}${Math.abs(pct).toFixed(2)}%</span>${words ? `<span style="color: var(--mv-ink2); font-size: 13px">${words}</span>` : ''}`;
}
/** The range chips under a chart: real buttons. */
const rangeButtons = () =>
  `<div class="range-row" role="group" aria-label="Chart range">${CHART_RANGES.map((r, i) => `<button type="button" class="range-btn" data-range="${i}" aria-pressed="${i === chartRange}">${r.label}</button>`).join('')}</div>`;
document.addEventListener('click', (e) => {
  const b = (e.target as HTMLElement).closest?.<HTMLElement>('.range-btn');
  if (!b) return;
  chartRange = Number(b.dataset.range);
  chartsChanged();
});

/** What the coins held now were worth over the range (balances held
 *  constant: the app has no record of past balances). */
function portfolioSeries(): [number, number][] | null | undefined {
  const held = chainList.filter(([id]) => natives[id]?.amount > 0);
  const lines: { amt: number; pts: [number, number][] | null; flat: number }[] = [];
  let waiting = false;
  for (const [id] of held) {
    const h = natives[id];
    const sym = h.sym.toUpperCase();
    if (STABLES.has(sym)) {
      lines.push({ amt: h.amount, pts: null, flat: h.amount });
      continue;
    }
    const pts = needSeries(sym, chartRange, chartsChanged);
    if (pts === undefined) waiting = true;
    lines.push({ amt: h.amount, pts: pts ?? null, flat: pts ? 0 : usdOf(id) ?? 0 });
  }
  if (waiting) return undefined;
  const base = lines.filter((l) => l.pts).sort((a, b) => b.pts!.length - a.pts!.length)[0]?.pts;
  if (!base) return null;
  return base.map(([t]) => [
    t,
    lines.reduce((sum, l) => {
      if (!l.pts) return sum + l.flat;
      let v = l.pts[0][1];
      for (const [pt, pv] of l.pts) {
        if (pt > t) break;
        v = pv;
      }
      return sum + l.amt * v;
    }, 0),
  ]);
}

/** Turns mainnet prices on testnet on or off, and redraws what shows dollars. */
function setTestPrices(on: boolean) {
  testPrices = on;
  try {
    localStorage.setItem(TEST_PRICES_KEY, on ? '1' : '0');
  } catch {
    /* the choice lasts until the page closes */
  }
  if (on) loadPrices();
  else {
    for (const k of Object.keys(prices)) delete prices[k];
    pricesChanged();
  }
}
function pricesChanged() {
  renderAssets();
  if (document.querySelector('.view.on')?.getAttribute('data-view') === 'bychain') drawByChain();
  drawPriceSetting();
}
/** The "Prices" row on the Account screen (testnet only). */
function drawPriceSetting() {
  const view = document.querySelector('[data-view="settings"]');
  if (!view || cfg.chain_id === 'mainnet') return;
  let row = view.querySelector<HTMLButtonElement>('#price-setting');
  if (!row) {
    const network = Array.from(view.querySelectorAll('section > div')).find((d) => d.firstElementChild?.textContent === 'Network');
    if (!network) return;
    network.insertAdjacentHTML('afterend', '<button type="button" id="price-setting" class="setting-row"></button>');
    row = view.querySelector<HTMLButtonElement>('#price-setting')!;
    row.onclick = () => setTestPrices(!testPrices);
    // The page is now taller than the phone: sign-out follows the list instead of sitting on it.
    const foot = view.querySelector<HTMLElement>(':scope > div[style*="position: absolute"]');
    if (foot) foot.style.cssText = 'margin: 24px 0 28px; text-align: center';
  }
  row.setAttribute('role', 'switch');
  row.setAttribute('aria-checked', String(testPrices));
  row.innerHTML = `<span><span class="setting-name">Show mainnet prices</span><span class="setting-note">Test coins have no value. This shows what the same amounts would be worth on mainnet.</span></span><span class="switch" aria-hidden="true"></span>`;
}

function noteHolding(id: string, native: string) {
  const [amt, ...sym] = native.trim().split(' ');
  natives[id] = { amount: Number(amt), sym: sym.join(' '), text: native };
  renderAssets();
  drawAddFunds();
  drawPerms();
  renderProtocols([]);
  drawChain(id);
  if (document.querySelector('.view.on')?.getAttribute('data-view') === 'bychain') drawByChain();
}

const usdOf = (id: string) => {
  const h = natives[id];
  const p = h ? prices[h.sym.toUpperCase()] : undefined;
  return h && p && Number.isFinite(h.amount) ? h.amount * p : undefined;
};
const fmtUsd = (v: number) => `$${v.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

/** Coin names by symbol, for the asset list ("Ether", "0.12 ETH · Base"). */
const COIN_NAMES: Record<string, string> = {
  NEAR: 'NEAR', ETH: 'Ether', BTC: 'Bitcoin', SOL: 'Solana', TRX: 'TRON', XLM: 'Stellar Lumens', TON: 'Toncoin', XRP: 'XRP', ADA: 'Cardano',
  LTC: 'Litecoin', DOGE: 'Dogecoin', BCH: 'Bitcoin Cash', ZEC: 'Zcash', POL: 'POL', AVAX: 'Avalanche', BNB: 'BNB', MON: 'Monad', HYPE: 'HYPE',
};
/** A coin's badge on the Assets list: its first letter on its colour. */
const COIN_TINTS: Record<string, string> = { NEAR: 'var(--mv-ink)', ETH: 'var(--mv-iris)', USDC: 'var(--mv-sky)', BTC: 'var(--mv-brass)', SOL: 'var(--mv-success)' };
const TINT_CYCLE = ['var(--mv-sky)', 'var(--mv-success)', 'var(--mv-brass)', 'var(--mv-iris)', 'var(--mv-coral)', 'var(--mv-ink)'];
function coinTint(sym: string) {
  return COIN_TINTS[sym] ?? TINT_CYCLE[[...sym].reduce((n, c) => n + c.charCodeAt(0), 0) % TINT_CYCLE.length];
}

// ---- Account pages: Settings, Passkeys, Recovery, Update (real data) ----

/** Old extensions the wallet can move from, once moveCard has looked. */
let updateFrom: string[] = [];
/** Pieces in the boards' own style, for pages drawn from live data. */
const UI = {
  head: (title: string, back: string) => `<header style="display: flex; align-items: center; gap: 12px; height: 48px">
<a href="${back}" aria-label="Back" style="width: 44px; height: 44px; border-radius: 50%; background: var(--mv-surface); border: 1px solid var(--mv-line); color: var(--mv-ink); display: flex; align-items: center; justify-content: center; flex: none"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M15 5l-7 7 7 7"/></svg></a>
<h1 style="margin: 0; flex: 1; font-size: 20px; font-weight: 600">${esc(title)}</h1></header>`,
  label: (t: string) => `<div style="margin: 22px 0 8px; font-size: 13px; font-weight: 600; color: var(--mv-ink2); text-transform: uppercase; letter-spacing: 0.06em">${esc(t)}</div>`,
  card: (inner: string) => `<section style="background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 4px 16px">${inner}</section>`,
  /** A row: label and value; a link when `href` is given. */
  row: (k: string, v: string, o: { href?: string; color?: string; last?: boolean; mono?: boolean } = {}) => {
    const st = `display: flex; justify-content: space-between; align-items: center; gap: 12px; padding: 12px 0; font-size: 14px; border-bottom: ${o.last ? '0' : '1px solid var(--mv-line)'}; color: var(--mv-ink)`;
    const val = `<span style="font-weight: 600; text-align: right; color: ${o.color ?? 'var(--mv-ink)'}${o.mono ? "; font-family: 'Geist Mono Variable', monospace; font-size: 13px" : ''}">${v}${o.href ? ' <span style="color: var(--mv-ink2); font-weight: 400">›</span>' : ''}</span>`;
    return o.href ? `<a href="${o.href}" style="${st}"><span style="color: var(--mv-ink2)">${esc(k)}</span>${val}</a>` : `<div style="${st}"><span style="color: var(--mv-ink2)">${esc(k)}</span>${val}</div>`;
  },
  notice: (title: string, body: string, tone: 'brass' | 'iris' = 'brass') => {
    const rgb = tone === 'brass' ? '240,190,85' : '149,142,255';
    return `<section style="margin-top: 14px; padding: 14px 16px; border-radius: 20px; background: rgba(${rgb},0.10); border: 1px solid rgba(${rgb},0.45)"><div style="font-size: 15px; font-weight: 600; color: var(--mv-${tone})">${title}</div><div style="font-size: 13px; margin-top: 4px; line-height: 1.45">${body}</div></section>`;
  },
  button: (label: string, id: string, off = false) =>
    `<button type="button" id="${id}" ${off ? 'disabled' : ''} class="board-btn">${esc(label)}</button>`,
};

function drawAccount() {
  const readonly = document.body.classList.contains('readonly');
  const net = cfg.chain_id === 'mainnet' ? 'mainnet' : 'testnet';
  const name = deposits['chain-near']?.name ?? short(wallet);
  const set = document.getElementById('settings-screen');
  if (set) {
    set.innerHTML = `${UI.head('Account', '#/')}
<section style="margin-top: 16px; display: flex; align-items: center; gap: 14px; background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 16px">
<div style="width: 52px; height: 52px; border-radius: 50%; background: var(--mv-iris); color: var(--mv-paper); display: flex; align-items: center; justify-content: center; font-weight: 700; flex: none; font-size: 22px">${esc(name[0].toLowerCase())}</div>
<div style="flex: 1; min-width: 0"><div style="font-size: 18px; font-weight: 700; overflow-wrap: anywhere">${esc(name)}</div><div style="font-size: 13px; color: var(--mv-ink2); margin-top: 2px">${readonly ? 'Viewing only' : 'Owned by your passkey'} · NEAR ${net}</div></div>
</section>
${UI.label('Security')}${UI.card(
  UI.row('Passkeys', readonly ? '—' : 'Manage', { href: '#/passkeys' }) +
  UI.row('Recovery', 'Backup passkey', { href: '#/recovery', color: 'var(--mv-brass)' }) +
  UI.row('Lock after', `${LOCK_MS / 60000} minutes away`, { last: true }))}
${UI.label('Wallet')}${UI.card(
  UI.row('Your addresses', `${chainList.length} chains`, { href: '#/bychain' }) +
  UI.row('Connected sites', 'TRON, Solana', { href: '#/connect-site' }) +
  UI.row('Marvii version', updateFrom.length ? 'Update ready' : 'Up to date', { href: '#/update', color: updateFrom.length ? 'var(--mv-iris)' : undefined }) +
  UI.row('Network', cfg.chain_id === 'mainnet' ? 'Mainnet' : 'Testnet') +
  UI.row('Currency', 'USD', { last: true }))}
${UI.label('About this wallet')}${UI.card(
  UI.row('Account', esc(short(wallet)), { mono: true }) +
  UI.row('Extension', esc(short(cfg.extension)), { mono: true, last: true }))}
${readonly ? '' : `<div style="margin: 24px 0 28px; text-align: center"><button type="button" id="sign-out" class="link-btn" style="color: var(--mv-warning)">Sign out of this browser</button><p style="margin: 8px 0 0; font-size: 13px; color: var(--mv-ink2)">Your wallet stays on-chain. Sign back in with your passkey.</p></div>`}`;
    drawPriceSetting();
    const out = document.getElementById('sign-out');
    if (out) out.onclick = () => {
      if (!window.confirm('Sign out of this browser? You can sign back in with your passkey.')) return;
      store.passkey = null;
      location.hash = '#/';
      location.reload();
    };
  }
  const keys = document.getElementById('passkeys-screen');
  if (keys) {
    keys.innerHTML = `${UI.head('Passkeys', '#/settings')}
${UI.label('On your wallet now')}
<section style="background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 14px 16px; display: flex; align-items: center; gap: 12px">
<div style="width: 40px; height: 40px; flex: none; border-radius: 12px; background: var(--mv-line); display: flex; align-items: center; justify-content: center; color: var(--mv-iris)"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="8" cy="8" r="4"/><path d="M11 11l9 9M16 16l2-2M19 19l2-2"/></svg></div>
<div style="flex: 1; min-width: 0"><div style="font-size: 16px; font-weight: 600">Your passkey</div><div style="font-size: 13px; color: var(--mv-ink2); overflow-wrap: anywhere">${readonly ? 'Not shown in a read-only view' : `Saved for ${esc(RP_ID)} · ID …${esc((pk?.credentialId ?? '').slice(-6))}`}</div></div>
${readonly ? '' : '<span style="font-size: 12px; padding: 4px 10px; border-radius: 999px; background: rgba(60,201,138,0.16); color: var(--mv-success); font-weight: 600">In use</span>'}
</section>
<div id="keys-v2">${skeleton()}</div>`;
    if (!readonly) drawKeys();
  }
  const rec = document.getElementById('recovery-screen');
  if (rec) {
    rec.innerHTML = `${UI.head('Recovery', '#/settings')}
<p style="margin: 16px 0 0; font-size: 15px; color: var(--mv-ink2); line-height: 1.45">If you lose every passkey, people you trust will be able to let you in again, after a waiting period you can cancel.</p>
${UI.notice('A backup passkey first', `Add a second passkey on another device or a security key (Account › Passkeys). If you lose this one, the backup can sign in and remove it. Guardian recovery comes later. Your passkey also syncs through iCloud Keychain, Google Password Manager or 1Password.`)}`;
  }
  const up = document.getElementById('update-screen');
  if (up) {
    const ready = updateFrom.length > 0;
    up.innerHTML = `${UI.head('Update Marvii', '#/settings')}
<div style="width: 76px; height: 76px; margin: 36px auto 0; border-radius: 50%; background: ${ready ? 'rgba(149,142,255,0.16)' : 'rgba(60,201,138,0.16)'}; color: ${ready ? 'var(--mv-iris)' : 'var(--mv-success)'}; font-size: 36px; font-weight: 700; display: flex; align-items: center; justify-content: center">${ready ? '↑' : '✓'}</div>
<h2 style="margin: 18px 0 0; text-align: center; font-size: 24px; font-weight: 700">${ready ? 'A new version is ready' : 'You’re up to date'}</h2>
<p style="margin: 6px 20px 0; text-align: center; font-size: 15px; color: var(--mv-ink2)">${ready ? 'It gives agents more venues (Hyperliquid, Solana, TON and others) within limits you set. Your address and funds stay exactly the same.' : 'This page tells you when a new version is ready.'}</p>
${UI.label(ready ? 'What changes' : 'Your version')}${UI.card(
  (ready ? UI.row('Now', esc(updateFrom.join(', ')), { mono: true }) + UI.row('After', esc(cfg.extension), { mono: true }) + UI.row('Your agents', 'Add them again after', { last: true })
         : UI.row('Extension', esc(short(cfg.extension)), { mono: true, last: true })))}
${ready && !readonly ? `<div style="margin-top: 20px">${UI.button('Update with passkey', 'update-go')}</div>` : ''}`;
    const go = document.getElementById('update-go');
    if (go) go.onclick = () => document.getElementById('move')?.click();
  }
}

/** The Passkeys page's live part: the wallet's keys and pending changes. */
async function drawKeys() {
  const el = document.getElementById('keys-v2');
  if (!el) return;
  const v = await walletKeys();
  if (!v) {
    el.innerHTML = UI.notice('One passkey on this wallet', `A second passkey needs the wallet update, which your wallet gets automatically when it ships. Your passkey already syncs: in iCloud Keychain, Google Password Manager or 1Password it’s on your other devices too. To use it there, open ${esc(RP_ID)} and choose “I already have one”.`);
    return;
  }
  const mine = myKey();
  const first = v.first_removed ? null : v.keys[0];
  const days = (ms: number) => (ms >= 86_400_000 ? `${Math.round(ms / 86_400_000)} days` : `${Math.round(ms / 60_000)} minutes`);
  const keyRow = (k: string, last: boolean) => `<div style="display: flex; align-items: center; gap: 10px; padding: 12px 0; border-bottom: ${last ? '0' : '1px solid var(--mv-line)'}">
<div style="flex: 1; min-width: 0"><div style="font-size: 15px; font-weight: 600">${k === first ? 'First passkey' : 'Added passkey'}${k === mine ? ' · this one' : ''}</div><div class="mono small" style="color: var(--mv-ink2)">${esc(short(k))}</div></div>
${v.keys.length > 1 ? `<button type="button" class="secondary small-btn" data-remove-key="${esc(k)}">Remove</button>` : ''}</div>`;
  const pend = v.pending.map((p) => {
    const ready = Date.now() >= p.ready_at_ms;
    return `<div style="display: flex; align-items: center; gap: 10px; padding: 12px 0; border-bottom: 1px solid var(--mv-line)">
<div style="flex: 1; min-width: 0"><div style="font-size: 15px; font-weight: 600">${p.change.type === 'add' ? 'Add' : 'Remove'} ${esc(short(p.change.key))}</div><div class="small" style="color: var(--mv-ink2)">${ready ? 'Ready' : `Ready ${esc(new Date(p.ready_at_ms).toLocaleString())}`}</div></div>
${ready ? `<button type="button" class="secondary small-btn" data-apply-key="${p.id}">Apply</button>` : ''}<button type="button" class="secondary small-btn" data-cancel-key="${p.id}">Cancel</button></div>`;
  }).join('');
  el.innerHTML = `${UI.label('Passkeys')}${UI.card(v.keys.map((k, i) => keyRow(k, i === v.keys.length - 1)).join(''))}
${v.pending.length ? `${UI.label('Waiting')}${UI.card(pend)}${UI.notice('Didn’t start this?', 'Cancel it. A change waits so that you can: nobody can add or remove a passkey without you having time to see it.')}` : ''}
<div style="margin-top: 20px">${UI.button('Add a backup passkey', 'add-key')}</div>
<p class="small" style="color: var(--mv-ink2); margin: 10px 4px 0">Each change waits ${esc(days(v.delay_ms))}; any of your passkeys can cancel it until then. A backup passkey can sign in on its own and remove a lost one.</p>
<div class="status" id="keys-status"></div>`;
  const status = (t: string) => ((document.getElementById('keys-status') as HTMLElement).textContent = t);
  const run = async (what: string, f: () => Promise<Outcome>) => {
    try {
      status(what);
      const out = await f();
      status(out.ok ? 'Done.' : `Refused: ${JSON.stringify(out.failures)}`);
    } catch (e) {
      status(String((e as Error).message ?? e));
    }
    drawKeys();
  };
  (document.getElementById('add-key') as HTMLButtonElement).onclick = () =>
    run('Create the backup passkey, then approve with this one…', async () => {
      const p = await createPasskey(`Marvii backup ${new Date().toISOString().slice(0, 10)}`, new TextEncoder().encode(wallet));
      return signKeyChange({ type: 'propose', change: { type: 'add', key: core.compress_public_key(p.publicKey) } });
    });
  el.querySelectorAll<HTMLButtonElement>('[data-remove-key]').forEach((b) => (b.onclick = () => {
    if (!window.confirm('Remove this passkey? After the wait it can no longer sign for this wallet.')) return;
    run('Approve with your passkey…', () => signKeyChange({ type: 'propose', change: { type: 'remove', key: b.dataset.removeKey } }));
  }));
  el.querySelectorAll<HTMLButtonElement>('[data-cancel-key]').forEach((b) => (b.onclick = () =>
    run('Approve with your passkey…', () => signKeyChange({ type: 'cancel', id: Number(b.dataset.cancelKey) }))));
  el.querySelectorAll<HTMLButtonElement>('[data-apply-key]').forEach((b) => (b.onclick = () =>
    run('Applying…', () => relayer<Outcome>('/wallet/keys/apply', { wallet, id: Number(b.dataset.applyKey) }))));
}

/** A piece of a board, drawn with the board's own markup: the last element
 *  matching `sel` whose text includes `text` (or the last match). */
function boardPart(board: string, sel: string, text = ''): string {
  const t = document.createElement('div');
  t.innerHTML = SCREENS[board](DEMO[board]());
  const all = Array.from(t.querySelectorAll<HTMLElement>(sel)).filter((e) => !text || e.textContent?.includes(text));
  return all[all.length - 1]?.outerHTML ?? '';
}
/** The board's skeleton rows, while a list loads. */
const skeleton = () => `<div class="skel">${boardPart('Loading', 'section')}</div>`;

/** "Can't reach the network" (the ErrOffline board), shown while offline. */
function offlineBanner(): string {
  if (navigator.onLine) return '';
  const t = document.createElement('div');
  t.innerHTML = boardPart('ErrOffline', 'section', 'reach the network');
  const sec = t.firstElementChild as HTMLElement | null;
  if (!sec) return '';
  sec.id = 'offline-banner';
  const body = sec.children[1];
  if (body) body.textContent = 'Showing what was last loaded. Sending and swapping wait until it’s back.';
  sec.querySelector('a')?.setAttribute('id', 'offline-retry');
  return sec.outerHTML;
}
addEventListener('offline', () => renderAssets());
addEventListener('online', () => {
  document.getElementById('offline-banner')?.remove();
  if (wallet) backToWallet().catch(() => {});
});
document.addEventListener('click', (e) => {
  if (!(e.target as HTMLElement).closest?.('#offline-retry')) return;
  e.preventDefault();
  if (navigator.onLine) {
    document.getElementById('offline-banner')?.remove();
    backToWallet().catch(() => {});
  }
});

/** The Assets screen (the Main board), drawn again whenever a balance arrives. */
function renderAssets() {
  const box = document.getElementById('home-screen');
  if (!box || !chainList.length) return;
  const mainnet = cfg.chain_id === 'mainnet';
  const held = chainList.filter(([id]) => !!natives[id] && natives[id].amount > 0);
  held.sort((a, b) => (usdOf(b[0]) ?? 0) - (usdOf(a[0]) ?? 0));
  const loading = chainList.filter(([id]) => !natives[id]).length;
  const rows = held.map(([id, chain]) => {
    const h = natives[id];
    const sym = h.sym.toUpperCase();
    const usd = usdOf(id);
    return {
      href: `#/${id}`, sym, badge: (COIN_NAMES[sym] ?? sym)[0], tint: coinTint(sym), name: COIN_NAMES[sym] ?? h.sym, amount: h.text, chain,
      usd: usd !== undefined ? fmtUsd(usd) : showPrices() ? 'No price' : 'Test coin', move: '', moveColor: 'var(--mv-ink2)',
    };
  });
  // Hyperliquid isn't a chain row: its spot and perps balances get their own.
  const hlUsd = hl ? hl.spot + Number(hl.perps.marginSummary?.accountValue ?? 0) : 0;
  if (hl && (hlUsd > 0 || hl.coreHype > 0)) {
    rows.push({
      href: '#/hyperliquid', sym: 'HYPE', badge: 'H', tint: 'var(--mv-success)', name: 'Hyperliquid',
      amount: `${hlUsd.toFixed(2)} USDC${hl.coreHype > 0 ? ` + ${Number(hl.coreHype.toFixed(4))} HYPE` : ''}`, chain: 'spot and perps',
      usd: showPrices() ? fmtUsd(hlUsd + hl.coreHype * (prices.HYPE ?? 0)) : 'Test coin', move: '', moveColor: 'var(--mv-ink2)',
    });
  }
  if (!rows.length) rows.push({ href: '#/', sym: '', badge: '·', tint: 'var(--mv-line)', name: loading ? 'Loading balances…' : 'Nothing here yet', amount: loading ? `${loading} chains to go` : 'Add funds to get started', chain: 'Marvii', usd: '', move: '', moveColor: '' });
  const vals = chainList.map(([id]) => usdOf(id)).filter((v): v is number => v !== undefined);
  if (hl && showPrices()) vals.push(hlUsd + hl.coreHype * (prices.HYPE ?? 0));
  const name = deposits['chain-near']?.name ?? short(wallet);
  const parts = document.getElementById('home-parts')!;
  // Keep the cards that other code fills (waiting requests, the update offer).
  for (const id of ['pending-alert', 'move-card']) {
    const el = document.getElementById(id);
    if (el) parts.append(el);
  }
  box.innerHTML = SCREENS.Main({
    initial: name[0].toLowerCase(), name, network: `All chains · ${mainnet ? 'mainnet' : 'testnet'}`,
    total: showPrices() ? fmtUsd(vals.reduce((a, b) => a + b, 0)) : `${chainList.length} chains`,
    changeHtml: mainnet
      ? ''
      : testPrices
        ? '<span class="price-note">At mainnet prices</span> <button type="button" class="price-toggle" data-prices="0">Hide</button>'
        : '<span class="price-note">Test coins have no value</span> <button type="button" class="price-toggle" data-prices="1">Show mainnet prices</button>',
    assets: rows.map((r, i) => ({ ...r, rule: i < rows.length - 1 ? '1px solid var(--mv-line)' : '0' })),
  });
  // Nothing held: the EmptyAssets board's card; still loading: skeleton rows.
  if (rows.length === 1 && rows[0].href === '#/') {
    const list = Array.from(box.querySelectorAll('section')).find((x) => x.textContent?.includes(rows[0].name));
    if (list) list.outerHTML = loading ? skeleton() : boardPart('EmptyAssets', 'section', 'wallet is ready');
  }
  box.firstElementChild?.insertAdjacentHTML('afterend', offlineBanner());
  // The portfolio chart under the headline, once prices show.
  if (showPrices() && held.length) {
    const pts = portfolioSeries();
    const head = Array.from(box.querySelectorAll('section')).find((x) => x.textContent?.includes(name) === false && /\$|chains/.test(x.textContent ?? ''));
    const r = CHART_RANGES[chartRange];
    const chart = pts
      ? (() => {
          const { line, area } = chartPaths(pts, 358, 90);
          return `<div class="move-line">${moveHtml(pts[0][1], pts[pts.length - 1][1], fmtUsd, r.words)}</div>
<svg class="spark" viewBox="0 0 358 90" preserveAspectRatio="none" role="img" aria-label="What your coins were worth over the ${r.words}"><defs><linearGradient id="pf-g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#958EFF" stop-opacity="0.35"/><stop offset="1" stop-color="#958EFF" stop-opacity="0"/></linearGradient></defs><path d="${area}" fill="url(#pf-g)"/><path d="${line}" fill="none" stroke="#958EFF" stroke-width="2" stroke-linejoin="round" vector-effect="non-scaling-stroke"/></svg>`;
        })()
      : `<div class="spark-empty">${pts === null ? 'No price history for these coins' : 'Loading chart…'}</div>`;
    head?.insertAdjacentHTML('beforeend', `<div class="pf-chart">${chart}${rangeButtons()}<div class="spark-note">Your coins today, at past prices</div></div>`);
  }
  // Coin logos in place of the board's letter badges.
  for (const r of rows as { href: string; sym?: string; chain: string }[]) {
    const b = r.sym ? box.querySelector<HTMLElement>(`a[href="${r.href}"] > div`) : null;
    if (b) b.outerHTML = coinLogo(r.sym!, r.chain, 42);
  }
  const cards = document.getElementById('home-cards')!;
  cards.append(document.getElementById('pending-alert')!, document.getElementById('move-card')!);
  document.getElementById('scan-btn')!.onclick = (e) => {
    e.preventDefault();
    scanSheet();
  };
  document.getElementById('acct-copy')!.onclick = (ev) => {
    const b = ev.currentTarget as HTMLElement;
    navigator.clipboard?.writeText(deposits['chain-near']?.name ?? wallet).catch(() => {});
    b.classList.add('copied');
    setTimeout(() => b.classList.remove('copied'), 1200);
  };
  for (const [id] of chainList) {
    const u = usdOf(id);
    const el = document.querySelector(`#${id} [data-usd]`);
    if (el) el.textContent = u !== undefined ? fmtUsd(u) : '';
    const p = natives[id] && prices[natives[id].sym.toUpperCase()];
    const pl = document.querySelector<HTMLElement>(`#${id} [data-price]`);
    if (pl && p) {
      pl.hidden = false;
      pl.innerHTML = `<span class="small muted">Price</span><b>${fmtUsd(p)}</b>`;
    }
  }
}

/** Add funds, Receive and Send start by asking how, or on which chain. */
function pickSheet(kind: 'add' | 'receive' | 'send') {
  const modal = document.getElementById('modal')!;
  const close = '<div class="row end"><button class="secondary" id="cancel">Close</button></div>';
  if (kind === 'receive') return depositSheet('chain-near');
  if (kind === 'add') {
    location.hash = '#/add';
    return;
  }
  const which = kind as string;
  {
    const rows = chainList.map(([id, n]) => {
      const h = natives[id];
      const can = which === 'receive' ? !!deposits[id]?.address : sendKeys[id] !== undefined;
      const attr = which === 'receive' ? `data-deposit="${id}"` : `data-send="${esc(String(sendKeys[id]))}"`;
      const icon = ICONS[id] ? `<span class="coin small" aria-hidden="true">${ICONS[id]}</span>` : '';
      const note = can ? esc(h?.text ?? '') : which === 'send' && h ? 'Not yet' : 'Loading…';
      return `<button type="button" class="pick-chain" ${can ? attr : 'disabled'}>${icon}<span class="grow">${esc(n)}</span><span class="small muted">${note}</span></button>`;
    });
    modal.innerHTML = `<div class="backdrop"><div class="card sheet pick-sheet">
      <h2>${which === 'receive' ? 'Receive on which chain?' : 'Send from which chain?'}</h2>
      <div class="pick-list">${rows.join('')}</div>
      ${close}</div></div>`;
  }
  document.getElementById('cancel')!.onclick = () => (modal.innerHTML = '');
  modal.querySelectorAll('a.pick-row, a.way').forEach((a) => a.addEventListener('click', () => (modal.innerHTML = '')));
}

const CHEV_LEFT = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M15 5l-7 7 7 7"/></svg>';
/** A page's header: a round back button, the title, and a note on the right. */
function navHead(href: string, title: string, right = ''): string {
  return `<div class="nav-head"><a class="icon-btn" href="${href}" aria-label="Back">${CHEV_LEFT}</a><h1>${title}</h1>${right ? `<span class="nav-right small muted">${right}</span>` : ''}</div>`;
}
/** "2 min ago", "3 h ago", "5 days ago" */
function ago(ms: number): string {
  const m = Math.max(0, Math.round((Date.now() - ms) / 60000));
  if (m < 1) return 'just now';
  if (m < 60) return `${m} min ago`;
  if (m < 48 * 60) return `${Math.round(m / 60)} h ago`;
  return `${Math.round(m / 1440)} days ago`;
}

// ---- Activity: recent transactions from every chain that has a history source ----

let activityAt = 0;
let activityChain = 'All';
/** Contract method names as words ("ExactInputSingle" → "Swap"). */
function humanLabel(l: string): string {
  if (/^(exact(input|output)(single)?|multicall|swap.*)$/i.test(l)) return 'Swap';
  if (/^approve$/i.test(l)) return 'Allowed a token';
  if (/^[a-z]+[A-Z]/.test(l) || /^[A-Z][a-z]+[A-Z]/.test(l)) return l.replace(/([a-z])([A-Z])/g, '$1 $2').replace(/^./, (c) => c.toUpperCase());
  return l;
}
/** "Today, 09:12", "Yesterday, 18:40", "26 Nov, 01:46" */
function whenText(t: number): string {
  const d = new Date(t);
  const hm = d.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });
  if (d.toDateString() === new Date().toDateString()) return `Today, ${hm}`;
  if (d.toDateString() === new Date(Date.now() - 86_400_000).toDateString()) return `Yesterday, ${hm}`;
  return `${d.toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}, ${hm}`;
}
const ACT_KINDS = ['All', 'Sent', 'Received', 'Swaps', 'Agents'];
const actKind = (l: string) => (/^sent/i.test(l) ? 'Sent' : /^received/i.test(l) ? 'Received' : humanLabel(l) === 'Swap' || /swap/i.test(l) ? 'Swaps' : 'Other');
let activityItems: (HistoryItem & { chain: string })[] = [];
/** The transaction the Transaction page shows (the TxDetail board). */
let shownTx: (HistoryItem & { chain?: string }) | null = null;
// Tapping a transaction in Activity or on a chain's page opens its page here;
// the explorer is one tap further.
document.addEventListener('click', (e) => {
  const a = (e.target as HTMLElement).closest?.<HTMLAnchorElement>('#activity-screen a[target="_blank"], .chain-top a[target="_blank"]');
  if (!a || e.metaKey || e.ctrlKey) return;
  const href = a.getAttribute('href');
  const fromChain = a.closest('.view')?.getAttribute('data-view') ?? '';
  const t = activityItems.find((x) => x.link === href)
    ?? (() => {
      const h = chainHist[fromChain];
      const x = Array.isArray(h) ? h.find((y) => y.link === href) : undefined;
      return x ? { ...x, chain: chainList.find(([id]) => id === fromChain)?.[1] ?? '' } : undefined;
    })();
  if (!t) return;
  e.preventDefault();
  shownTx = t;
  location.hash = '#/tx';
});
function drawTx() {
  const box = document.getElementById('tx-screen');
  if (!box) return;
  const t = shownTx;
  if (!t) {
    box.innerHTML = `${UI.head('Transaction', '#/activity')}<p style="margin: 24px 4px; color: var(--mv-ink2)">Open a transaction from Activity to see it here.</p>`;
    return;
  }
  const bad = t.ok === false;
  box.innerHTML = `${UI.head('Transaction', '#/activity')}
<section style="text-align: center; padding-top: 28px">
<div style="width: 64px; height: 64px; margin: 0 auto; border-radius: 50%; background: ${bad ? 'rgba(255,107,94,0.16)' : 'rgba(60,201,138,0.16)'}; color: ${bad ? 'var(--mv-warning)' : 'var(--mv-success)'}; font-size: 28px; font-weight: 700; display: flex; align-items: center; justify-content: center">${bad ? '✕' : '✓'}</div>
<div style="margin-top: 14px; font-size: 22px; font-weight: 700; padding: 0 12px">${esc(humanLabel(t.label))}</div>
<div style="margin-top: 4px; font-size: 14px; color: ${bad ? 'var(--mv-warning)' : 'var(--mv-ink2)'}">${bad ? 'Failed' : 'Done'}${t.chain ? ` · ${esc(t.chain)}` : ''}</div>
</section>
${UI.label('Details')}${UI.card(
  UI.row('When', t.time ? esc(new Date(t.time).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })) : '—') +
  UI.row('Network', esc(t.chain || '—')) +
  UI.row('Status', bad ? 'Failed' : 'Confirmed', { color: bad ? 'var(--mv-warning)' : 'var(--mv-success)' }) +
  UI.row('Transaction', esc(t.hash.length > 16 ? short(t.hash) : t.hash), { mono: true, last: true }))}
${t.link ? `<a href="${esc(t.link)}" target="_blank" rel="noopener" class="board-link">View on explorer ↗</a>` : ''}`;
}
let activityLoading = false;
async function loadActivity() {
  if (Date.now() - activityAt < 60000 && activityItems.length) return drawActivity();
  activityAt = Date.now();
  activityLoading = true;
  drawActivity();
  const chains = chainList.filter(([id]) => hasHistory(id.replace(/^chain-/, '')));
  const got = await Promise.all(chains.map(async ([id, name]) => {
    const chain = id.replace(/^chain-/, '');
    const addr = chain === 'near' ? wallet : await until(async () => deposits[id]?.address, 20000);
    if (!addr) return [];
    return (await history(chain, addr, wallet).catch(() => [] as HistoryItem[])).map((t) => ({ ...t, chain: name }));
  }));
  activityItems = got.flat().sort((a, b) => (b.time ?? 0) - (a.time ?? 0));
  activityLoading = false;
  drawActivity();
}
/** Activity (the History board): every chain's recent transactions, by day. */
function drawActivity() {
  const box = document.getElementById('activity-screen');
  if (!box) return;
  const shown = activityItems.filter((t) => activityChain === 'All' || actKind(t.label) === activityChain);
  const day = (t?: number) => {
    if (!t) return 'Earlier';
    const d = new Date(t).toDateString();
    return d === new Date().toDateString() ? 'Today' : d === new Date(Date.now() - 86_400_000).toDateString() ? 'Yesterday' : new Date(t).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
  };
  const groups = new Map<string, typeof shown>();
  for (const t of shown) groups.set(day(t.time), [...(groups.get(day(t.time)) ?? []), t]);
  const plain = { tint: 'var(--mv-line)', ink: 'var(--mv-ink)' };
  const icon: Record<string, string> = { Received: '↓', Sent: '↑', Swaps: '⇄', Other: '✓' };
  box.innerHTML = SCREENS.History({
    filters: ACT_KINDS.map((label) => ({ label, ...chipStyle(label === activityChain) })),
    emptyHtml: shown.length ? '' : activityLoading ? skeleton() : activityItems.length ? `<p style="margin: 18px 4px; color: var(--mv-ink2); font-size: 14px">Nothing of this kind yet.</p>` : boardPart('EmptyActivity', 'section', 'No activity yet'),
    days: [...groups].map(([d, items]) => ({
      day: d,
      items: items.map((t, i) => {
        const k = actKind(t.label);
        const bad = t.ok === false;
        return {
          ...(bad ? { tint: 'rgba(255,107,94,0.16)', ink: 'var(--mv-warning)' } : k === 'Other' ? { tint: 'rgba(240,190,85,0.18)', ink: 'var(--mv-brass)' } : plain),
          icon: bad ? '!' : icon[k], what: humanLabel(t.label), by: `${t.time ? new Date(t.time).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' }) : ''}${bad ? ' · failed' : ''}`,
          amount: '', color: 'var(--mv-ink)', chain: t.chain, link: t.link, rule: i < items.length - 1 ? '1px solid var(--mv-line)' : '0',
        };
      }),
    })),
  });
}

// ---- Sites: Marvii as a WalletConnect wallet (TRON and Solana) ----

/** What a site asked this passkey to sign, decoded here: the Confirm sheet
 *  shows `html` only if the hash or bytes requested are exactly `expect`. */
type SiteSign = { name: string; url: string; chain: string; path: 'tron' | 'solana'; expect: string; html: string; warn?: string };

const SITE_NAMES: Record<string, string> = {
  TEubMt2TNag5NN1JXVaeysUk8GNTTYmtVX: 'the SunX vault',
  TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t: 'USDT',
};
const MAX_U256 = 2n ** 256n - 1n;

/** Plain words for a TRON transaction a site sent, from its own bytes. */
async function siteTronHtml(t: WC.TronTxInfo, mainnet: boolean): Promise<{ html: string; warn?: string }> {
  const trx = (sun: bigint) => `${esc(fmtUnits(sun, 6))} TRX`;
  const name = (a: string) => (SITE_NAMES[a] ? `<b>${esc(SITE_NAMES[a])}</b> ${copyable(a)}` : TRON_NAMES[a] ? `<b>${esc(TRON_NAMES[a])}</b>` : copyable(a));
  const fee = `<div class="small muted">Fee limit ${trx(t.feeLimit)} · expires ${esc(new Date(Number(t.expiration)).toLocaleTimeString())}${mainnet ? ' · <b>TRON mainnet: real funds</b>' : ''}</div>`;
  if (t.kind === 'transfer') return { html: `<b>Approve:</b> Send <b>${trx(t.sun)}</b> to ${name(t.to)} on TRON${fee}` };
  const sel = t.data.slice(0, 10).toLowerCase();
  const word = (k: number) => t.data.slice(10 + 64 * k, 74 + 64 * k);
  const num = (k: number) => BigInt('0x' + (word(k) || '0'));
  const value = t.sun ? ` and send ${trx(t.sun)} with it` : '';
  if (sel === '0x095ea7b3' && t.data.length === 138) {
    const spender = await WC.tronWordAddress(word(0));
    const amt = num(1);
    const token = SITE_NAMES[t.to] ?? TRON_NAMES[t.to] ?? 'this token';
    const unlimited = amt >= MAX_U256 / 2n;
    return {
      html: `<b>Approve:</b> Let ${name(spender)} take ${unlimited ? '<b class="error">any amount</b>' : `<b>${esc(fmtUnits(amt, 6))}</b>`} of ${esc(token)} ${copyable(t.to)}${value}${fee}`,
      warn: unlimited ? 'This lets the contract take all of this token, now and later.' : undefined,
    };
  }
  if (sel === '0x0efe6a8b' && t.to === 'TEubMt2TNag5NN1JXVaeysUk8GNTTYmtVX' && t.data.length === 202) {
    const cur = await WC.tronWordAddress(word(0));
    const sym = SITE_NAMES[cur] ?? TRON_NAMES[cur] ?? short(cur);
    return { html: `<b>Approve:</b> Deposit <b>${esc(fmtUnits(num(1), 6))} ${esc(sym)}</b> into ${name(t.to)}${value}<div class="small muted">SunX credits it to this account's SunX balance.</div>${fee}` };
  }
  return {
    html: `<b>Approve:</b> Call ${esc(fnName(sel))} on ${name(t.to)}${value}${fee}<details class="more"><summary>Call data</summary><pre class="mono small">${esc(t.data)}</pre></details>`,
    warn: "This page can't explain this call. Approve only if you know what it does.",
  };
}

/** A TRON message a site sent: SunX's sign-in and withdrawal texts get plain words. */
function siteTronMessageHtml(text: string): string {
  const w = text.match(/^address:(T[1-9A-HJ-NP-Za-km-z]{33}),currency:usdt,chain:trc20usdt,amount:([0-9.]+),fee:([0-9.]+),nonce:[A-Za-z0-9]+$/);
  if (w) {
    if (w[1] !== tron.address) throw new Error('This withdrawal pays another address, not yours');
    return `<b>Approve:</b> Withdraw <b>${esc(w[2])} USDT</b> from SunX to your own TRON address ${copyable(w[1])}<div class="small muted">SunX's fee ${esc(w[3])} USDT</div>`;
  }
  const login = /^[A-Za-z0-9]{8,64}$/.test(text);
  return `<b>Approve:</b> Sign ${login ? 'in with this code' : 'this message'}<pre class="mono small" style="white-space: pre-wrap">${esc(text)}</pre><div class="small muted">A message moves no funds by itself.</div>`;
}

/** Plain words for a Solana transaction a site sent: which programs it runs. */
function siteSolHtml(t: WC.SolTxInfo, mainnet: boolean): { html: string; warn: string } {
  const progs = t.programs.map((p) => (SOL_PROGRAMS[p] ? `<b>${esc(SOL_PROGRAMS[p])}</b>` : copyable(p))).join(', ');
  const payer = t.feePayer === solana.address ? 'you' : copyable(t.feePayer);
  return {
    html: `<b>Approve:</b> A Solana transaction using ${progs}<div class="small muted">Fee paid by ${payer} · ${t.signers.length} signer${t.signers.length === 1 ? '' : 's'}${t.lookups ? ` · ${t.lookups} address table${t.lookups === 1 ? '' : 's'}` : ''}${mainnet ? ' · <b>Solana mainnet: real funds</b>' : ''}</div>`,
    warn: "This page can't show the amounts in this transaction. Approve only if you started it on this site just now.",
  };
}

/** TRON's r ‖ s ‖ v from the MPC signature, low-s, checked to be this account's. */
async function tronSig(out: { mpc_signature?: unknown }, hash: string): Promise<string> {
  const sig = out.mpc_signature as any;
  if (!sig?.big_r) throw new Error('No signature came back');
  const N = 0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141n;
  let s = BigInt('0x' + sig.s.scalar);
  let v = Number(sig.recovery_id);
  if (s > N / 2n) {
    s = N - s;
    v ^= 1;
  }
  const hex65 = `0x${sig.big_r.affine_point.slice(2)}${s.toString(16).padStart(64, '0')}${(27 + v).toString(16)}` as `0x${string}`;
  const evm = await recoverAddress({ hash: `0x${hash}`, signature: hex65 });
  if ((await WC.tronHexAddress('41' + evm.slice(2))) !== tron.address) throw new Error('The signature is not from this account');
  return hex65;
}

/** Shows a site's request on the Confirm sheet; resolves with what goes back to the site. */
function siteConfirm(site: SiteSign, msg: string, reply: (out: { mpc_signature?: unknown }) => Promise<unknown>): Promise<unknown> {
  return new Promise((resolve, reject) => {
    confirm(msg, {
      site,
      onCancel: () => reject(new Error('Rejected by the user')),
      after: async (out) => {
        try {
          resolve(await reply(out));
        } catch (e) {
          reject(e);
          throw e;
        }
        return { title: 'Signed', note: `Sent back to ${esc(site.name)}.` };
      },
    });
  });
}

const siteHost = (url: string) => {
  try {
    return new URL(url).host;
  } catch {
    return url;
  }
};

async function siteRequest(peer: { name: string; url: string }, chain: string, method: string, p: any): Promise<unknown> {
  const mainnet = WC.isMainnet(chain);
  const base = { name: peer.name || siteHost(peer.url), url: siteHost(peer.url), chain: WC.chainName(chain) };
  if (method === 'tron_signMessage') {
    if (p?.address && p.address !== tron.address) throw new Error('Not this account');
    const text = String(p?.message ?? '');
    if (!text || text.length > 2000) throw new Error('Empty or too long');
    const hash = WC.tronMessageHash(text);
    const msg = core.owner_ecdsa_multi_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, 'tron', JSON.stringify([hash]));
    return siteConfirm({ ...base, path: 'tron', expect: hash, html: siteTronMessageHtml(text) }, msg, async (out) => ({ signature: await tronSig(out, hash) }));
  }
  if (method === 'tron_signTransaction') {
    const tx = WC.tronTxParam(p);
    const t = await WC.tronTx(tx);
    if (t.owner !== tron.address) throw new Error('This transaction is not from your account');
    const d = await siteTronHtml(t, mainnet);
    const msg = core.owner_ecdsa_multi_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, 'tron', JSON.stringify([t.txid]));
    return siteConfirm({ ...base, path: 'tron', expect: t.txid, ...d }, msg, async (out) => {
      const sig = await tronSig(out, t.txid);
      return { ...tx, txID: t.txid, signature: [sig.slice(2)] };
    });
  }
  if (method === 'solana_signMessage') {
    if (p?.pubkey && p.pubkey !== solana.address) throw new Error('Not this account');
    const text = WC.solText(String(p?.message ?? ''));
    const bytes = new TextEncoder().encode(text);
    if (!bytes.length || bytes.length > 1232) throw new Error('Empty or too long');
    const h = WC.hex(bytes);
    const msg = core.owner_eddsa_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, 'solana', h);
    return siteConfirm(
      { ...base, path: 'solana', expect: h, html: `<b>Approve:</b> Sign this message<pre class="mono small" style="white-space: pre-wrap">${esc(text)}</pre><div class="small muted">A message moves no funds by itself.</div>` },
      msg,
      async (out) => ({ signature: WC.b58encode(solSig(out, h)) }),
    );
  }
  if (method === 'solana_signTransaction' || method === 'solana_signAndSendTransaction') {
    const ser = String(p?.transaction ?? '');
    const t = WC.solTx(ser, solana.address);
    const h = WC.hex(t.message);
    const d = siteSolHtml(t, mainnet);
    const msg = core.owner_eddsa_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, 'solana', h);
    return siteConfirm({ ...base, path: 'solana', expect: h, ...d }, msg, async (out) => {
      const sig = solSig(out, h);
      const signed = WC.solSigned(t, sig);
      const signature = WC.b58encode(sig);
      if (method === 'solana_signTransaction') return { signature, transaction: signed };
      const rpc = WC.SOLANA_RPC[chain];
      if (!rpc) throw new Error('Unknown Solana network');
      const r = await post(rpc, { jsonrpc: '2.0', id: 1, method: 'sendTransaction', params: [signed, { encoding: 'base64' }] });
      if (r.error) throw new Error(r.error.message);
      return { signature };
    });
  }
  throw new Error('Unsupported request');
}

/** The ed25519 signature from the MPC result, checked against this account
 *  over exactly these bytes (core checks it while building a transfer). */
function solSig(out: { mpc_signature?: unknown }, messageHex: string): Uint8Array {
  if (!out.mpc_signature) throw new Error('No signature came back');
  core.solana_signed_tx(messageHex, JSON.stringify(out.mpc_signature), solana.address);
  return Uint8Array.from((out.mpc_signature as any).signature as number[]);
}

/** The Connect sheet for a site's proposal, as the base-screens design draws it. */
function siteProposal(p: any, approve: () => Promise<void>, reject: () => Promise<void>) {
  const m = document.getElementById('modal')!;
  const meta = p.params.proposer.metadata;
  const host = siteHost(meta.url);
  const v = p.verifyContext?.verified;
  const scam = !!v?.isScam;
  const check = scam || v?.validation === 'INVALID'
    ? `<div style="font-size: 13px; color: var(--mv-coral)">${scam ? 'Known scam site' : "Doesn't match the site it claims"}</div>`
    : v?.validation === 'VALID'
      ? `<div style="font-size: 13px; color: var(--mv-success)">Verified site</div>`
      : `<div style="font-size: 13px; color: var(--mv-brass)">Not verified: check the address</div>`;
  const asked = [...Object.values(p.params.requiredNamespaces ?? {}), ...Object.values(p.params.optionalNamespaces ?? {})].flatMap((n: any) => n.chains ?? []);
  const chains = [...new Set(asked.filter((c: string) => c in WC.TRON_CHAINS || c in WC.SOLANA_CHAINS).map((c: string) => WC.chainName(c)))];
  const rows = [
    ['Account', esc(document.getElementById('acct-name')?.textContent?.trim() || short(wallet))],
    ['Chains', esc(chains.join(', ') || '—')],
    ['It can see', 'Your addresses on those chains'],
    ['Each request', "Opens Marvii's review and your passkey"],
  ];
  const icon = (meta.icons ?? []).find((u: string) => /^https:/.test(u));
  m.innerHTML = `<div class="backdrop" style="background: rgba(0,0,0,0.45)"><section role="dialog" aria-label="Connect request" style="position: fixed; left: 0; right: 0; bottom: 0; max-width: 480px; margin: 0 auto; background: var(--mv-surface); border-top: 1px solid var(--mv-line); border-radius: 28px 28px 0 0; padding: 12px 20px 28px">
<div style="width: 40px; height: 5px; border-radius: 9px; background: var(--mv-line); margin: 0 auto 16px"></div>
<div style="display: flex; align-items: center; gap: 12px">${icon ? `<img src="${esc(icon)}" alt="" referrerpolicy="no-referrer" style="width: 44px; height: 44px; border-radius: 14px; flex: none">` : `<div style="width: 44px; height: 44px; border-radius: 14px; background: var(--mv-sky); color: var(--mv-paper); font-weight: 700; display: flex; align-items: center; justify-content: center; flex: none">${esc(host.slice(0, 1).toUpperCase())}</div>`}
<div style="min-width: 0"><div style="font-size: 18px; font-weight: 700; overflow-wrap: anywhere">${esc(host)} wants to connect</div>${check}</div></div>
<section style="margin-top: 14px; background: var(--mv-paper); border-radius: 16px; padding: 4px 14px">${rows.map(([k, val], i) => `<div style="display: flex; justify-content: space-between; gap: 12px; padding: 10px 0; font-size: 14px; border-bottom: ${i === rows.length - 1 ? '0' : '1px solid var(--mv-line)'}"><span style="color: var(--mv-ink2)">${esc(k)}</span><span style="font-weight: 600; text-align: right">${val}</span></div>`).join('')}</section>
<p style="margin: 12px 0 0; font-size: 13px; color: var(--mv-ink2)">Connecting doesn't move funds. Every transaction it asks for opens Marvii's review and your passkey.</p>
<div style="display: flex; gap: 10px; margin-top: 16px"><button type="button" id="wc-no" style="flex: 1; height: 52px; border-radius: 999px; background: var(--mv-line); color: var(--mv-ink); font-size: 16px; font-weight: 600; border: 0">Cancel</button><button type="button" id="wc-yes" ${scam ? 'disabled' : ''} style="flex: 1; height: 52px; border-radius: 999px; background: var(--mv-ink); color: var(--mv-paper); font-size: 16px; font-weight: 700; border: 0">Connect</button></div>
<div id="wc-status" class="status"></div></section></div>`;
  document.getElementById('wc-no')!.onclick = () => {
    m.innerHTML = '';
    reject().catch(() => {});
  };
  document.getElementById('wc-yes')!.onclick = async () => {
    try {
      await approve();
      m.innerHTML = '';
      localStorage.setItem('marvii.sites', '1');
      status(`Connected to ${host}.`, 'ok');
    } catch (e) {
      document.getElementById('wc-status')!.innerHTML = `<span class="error">${esc((e as Error).message ?? e)}</span>`;
    }
  };
}

function siteBoot() {
  return WC.start({
    addresses: () => ({ tron: tron.address, solana: solana.address }),
    onProposal: siteProposal,
    onRequest: siteRequest,
    onChange: drawSites,
  });
}

async function siteConnect(uri: string) {
  if (!tron.address && !solana.address) throw new Error('Your addresses are still loading. Try again in a moment.');
  await siteBoot();
  await WC.pair(uri);
  status('Waiting for the site…', 'info');
}

/** Sites: paste a WalletConnect link; the sites connected, each with Disconnect. */
function drawSites() {
  const box = document.getElementById('connect-screen');
  if (!box) return;
  const list = WC.sessions();
  const on = !!WC.WC_PROJECT_ID;
  box.innerHTML = `${UI.head('Connected sites', '#/settings')}
<p style="margin: 8px 0 0; font-size: 15px; color: var(--mv-ink2)">Use Marvii on a site's own page through WalletConnect, on TRON and Solana. Each request it sends opens Marvii's review and your passkey.</p>
${on ? '' : UI.notice('Not set up yet', "Site connections need a WalletConnect project for this page. They'll appear here once it's set.")}
<form id="wc-form" style="display: flex; gap: 8px; margin-top: 16px"><input name="uri" placeholder="Paste the site's wc: link" autocomplete="off" autocapitalize="none" spellcheck="false" required style="flex: 1; min-width: 0" ${on ? '' : 'disabled'}><button class="primary" ${on ? '' : 'disabled'}>Connect</button></form>
<p class="small muted" style="margin: 8px 4px 0">On the site, choose WalletConnect, then copy its link, or scan its QR code with Scan.</p>
${UI.label('Connected')}${list.length
  ? UI.card(list.map((s, i) => `<div style="display: flex; align-items: center; gap: 12px; padding: 12px 0; border-bottom: ${i === list.length - 1 ? '0' : '1px solid var(--mv-line)'}"><div style="flex: 1; min-width: 0"><div style="font-weight: 600">${esc(siteHost(s.peer.metadata.url))}</div><div class="small muted">${esc([...new Set(Object.values(s.namespaces).flatMap((n: any) => n.chains ?? []).map((c: string) => WC.chainName(c)))].join(', '))}</div></div><button type="button" class="secondary" data-wc-off="${esc(s.topic)}">Disconnect</button></div>`).join(''))
  : '<p class="small muted" style="margin: 0 4px">No sites connected.</p>'}`;
  (document.getElementById('wc-form') as HTMLFormElement).onsubmit = (ev) => {
    ev.preventDefault();
    const uri = String(new FormData(ev.target as HTMLFormElement).get('uri') ?? '');
    siteConnect(uri).catch((e) => status(String((e as Error).message ?? e), 'error'));
  };
  box.querySelectorAll<HTMLElement>('[data-wc-off]').forEach((b) => (b.onclick = () => WC.disconnect(b.dataset.wcOff!).then(drawSites).catch((e) => status(String(e?.message ?? e), 'error'))));
}

// ---- Scan: a QR code with an address or a Marvii permission link ----

/** An address the next Send form starts with (from Scan). */
let sendTo = '';
function scanSheet() {
  const modal = document.getElementById('modal')!;
  const Detector = (window as any).BarcodeDetector;
  const btn = 'height: 48px; border-radius: 999px; font-size: 16px; font-weight: 600; display: flex; align-items: center; justify-content: center; cursor: pointer';
  modal.innerHTML = `<div class="backdrop full"><div class="screen">${SCREENS.Scan({
    boxDisplay: 'block',
    videoHtml: '<video playsinline muted style="position: absolute; inset: 10px; width: 240px; height: 240px; object-fit: cover; border-radius: 12px"></video>',
    outHtml: `<form id="scan-paste" hidden style="display: flex; gap: 8px"><input name="v" placeholder="Paste the address or link" autocomplete="off" autocapitalize="none" spellcheck="false" required style="flex: 1; min-width: 0; height: 46px; padding: 0 14px; border-radius: 999px; background: var(--mv-surface); border: 1px solid var(--mv-line); color: var(--mv-ink); font: 15px 'Geist Variable', sans-serif; outline: none"><button style="all: unset; ${btn}; padding: 0 18px; background: var(--mv-line); color: var(--mv-ink)">Go</button></form><div id="scan-res"></div>`,
    photosAttrHtml: Detector ? '' : ' data-off aria-disabled="true"',
  })}</div></div>`;
  let stream: MediaStream | null = null;
  let timer = 0;
  const stop = () => {
    clearInterval(timer);
    stream?.getTracks().forEach((t) => t.stop());
  };
  const close = () => {
    stop();
    modal.innerHTML = '';
  };
  document.getElementById('cancel')!.onclick = (e) => {
    e.preventDefault();
    close();
  };
  const box = document.getElementById('scan-box')!;
  const note = document.getElementById('scan-note')!;
  const pasteForm = document.getElementById('scan-paste') as HTMLFormElement;
  const found = (raw: string) => {
    const v = raw.trim();
    if (/^wc:/.test(v)) {
      close();
      location.hash = '#/connect-site';
      siteConnect(v).catch((e) => status(String((e as Error).message ?? e), 'error'));
      return;
    }
    const link = v.match(/#\/connect\?r=[A-Za-z0-9_-]+$/);
    if (link) {
      close();
      location.hash = link[0];
      connectFromLink().catch((e) => status(`That permission link can't be used: ${(e as Error).message ?? e}`, 'error'));
      return;
    }
    stop();
    box.style.display = 'none';
    const addr = /^https?:/i.test(v) ? v : v.replace(/^[a-z]+:/i, '').split(/[?@]/)[0];
    pasteForm.hidden = true;
    document.getElementById('scan-res')!.innerHTML = `<section style="background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 12px 16px"><div style="font-size: 13px; color: var(--mv-ink2)">Scanned</div><div style="font: 600 15px 'Geist Mono Variable', monospace; margin-top: 4px; word-break: break-all">${esc(addr)}</div></section>
      <div style="display: grid; grid-template-columns: 1fr 1fr; gap: 10px; margin-top: 12px"><a href="#" id="scan-send" style="${btn}; background: var(--mv-iris); color: var(--mv-paper)">Send to it</a><a href="#" data-copy="${esc(addr)}" style="${btn}; background: var(--mv-line); color: var(--mv-ink)">Copy</a></div>`;
    document.getElementById('scan-send')!.onclick = (e) => {
      e.preventDefault();
      sendTo = addr;
      pickSheet('send');
    };
  };
  pasteForm.onsubmit = (ev) => {
    ev.preventDefault();
    found(String(new FormData(pasteForm).get('v') ?? ''));
  };
  document.getElementById('scan-clip')!.onclick = async (e) => {
    e.preventDefault();
    const t = await navigator.clipboard?.readText?.().catch(() => '');
    if (t?.trim()) return found(t);
    pasteForm.hidden = false;
    pasteForm.querySelector('input')!.focus();
  };
  const file = document.getElementById('scan-file') as HTMLInputElement | null;
  if (file) file.onchange = async () => {
    const img = file.files?.[0];
    if (!img) return;
    const r = await new Detector({ formats: ['qr_code'] }).detect(await createImageBitmap(img)).catch(() => []);
    if (r[0]?.rawValue) found(r[0].rawValue);
    else note.textContent = 'No QR code found in that photo.';
  };
  if (!Detector || !navigator.mediaDevices?.getUserMedia) {
    box.classList.add('off');
    note.textContent = "This browser can't scan codes. Use Paste instead.";
    return;
  }
  const video = box.querySelector('video')!;
  const det = new Detector({ formats: ['qr_code'] });
  navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment' } }).then((s) => {
    stream = s;
    if (!document.getElementById('scan-box')) return stop();
    video.srcObject = s;
    video.play().catch(() => {});
    timer = window.setInterval(async () => {
      const r = await det.detect(video).catch(() => []);
      if (r[0]?.rawValue) found(r[0].rawValue);
    }, 300);
  }).catch(() => {
    box.classList.add('off');
    note.textContent = 'No camera access. Use Paste, or allow the camera and try again.';
  });
}

/** Every chain with something in it: its address, and what it holds there. */
function drawByChain() {
  const box = document.getElementById('bychain-screen');
  if (!box) return;
  const mainnet = cfg.chain_id === 'mainnet';
  const held = chainList.filter(([id]) => natives[id]?.amount > 0);
  held.sort((a, b) => (usdOf(b[0]) ?? 0) - (usdOf(a[0]) ?? 0));
  const money = (id: string) => (usdOf(id) !== undefined ? fmtUsd(usdOf(id)!) : showPrices() ? '' : 'Test coin');
  box.innerHTML = SCREENS.ByChain({
    total: showPrices() ? fmtUsd(chainList.map(([id]) => usdOf(id) ?? 0).reduce((x, y) => x + y, 0)) : `${held.length} with funds`,
    chains: held.map(([id, name]) => {
      const addr = deposits[id]?.name ?? deposits[id]?.address ?? '';
      const tokens = (chainTokens[id] ?? []).map((t) => ({ n: t.n, v: t.verified ? (mainnet ? '' : 'Test coin') : 'Unverified' }));
      return { href: `#/${id}`, badge: name[0], tint: coinTint(natives[id].sym.toUpperCase()), name, addr: addr.length > 20 ? short(addr) : addr, total: money(id), tokens: [{ n: natives[id].text, v: money(id) }, ...tokens] };
    }),
  });
}

/** Board styles for the Send page's fields. */
const FIELD_INPUT = 'display: block; width: 100%; background: none; border: 0; color: var(--mv-ink); font: 600 18px \'Geist Variable\', sans-serif; outline: none; padding: 4px 0 0';
const FIELD_CARD = 'display: block; margin-top: 10px; background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 12px 16px';
/** Who this browser sent to recently on each chain (kept on this device only). */
const recentTo = {
  get(id: string): string[] {
    try {
      return JSON.parse(localStorage.getItem(`marvii-near:recent:${id}`) ?? '[]');
    } catch {
      return [];
    }
  },
  add(id: string, to: string) {
    try {
      localStorage.setItem(`marvii-near:recent:${id}`, JSON.stringify([to, ...recentTo.get(id).filter((x) => x !== to)].slice(0, 3)));
    } catch {}
  },
};
const shortTo = (a: string) => (a.length > 16 ? short(a) : a);

/** Turns the open Send form into the Send board. The form element, its
 *  fields and the chain's own submit logic stay; only the layout changes. */
function sendPage(id: string) {
  const f = document.getElementById('send') as HTMLFormElement | null;
  if (!f) return;
  const name = chainList.find(([x]) => x === id)?.[1] ?? '';
  const mainnet = cfg.chain_id === 'mainnet';
  const to = f.querySelector<HTMLInputElement>('[name="to"]')!;
  const amt = f.querySelector<HTMLInputElement>('input[name="amount"]')!;
  const sel = f.querySelector<HTMLSelectElement>('select[name="asset"]');
  const balP = Array.from(f.querySelectorAll<HTMLElement>(':scope > p')).find((p) => /balance/i.test(p.textContent ?? ''));
  const amtLabel = amt.closest('label')?.textContent ?? '';
  const extras = Array.from(f.querySelectorAll('label')).filter((l) => !l.contains(to) && !l.contains(amt) && !(sel && l.contains(sel)));
  const extraHtml = extras.map((l, i) => `<label style="${FIELD_CARD}"><span style="font-size: 13px; color: var(--mv-ink2)">${esc((l.firstChild?.textContent ?? '').trim())}</span><span data-slot="x${i}"></span></label>`).join('');
  const extraInputs = extras.map((l) => l.querySelector('input, select') as HTMLElement);
  const nativeSym = natives[id]?.sym.toUpperCase() ?? amtLabel.match(/\(([^)]+)\)/)?.[1] ?? '';
  const symNow = () => (sel ? (sel.selectedOptions[0]?.textContent ?? '').replace(/\s*\(.*$/, '') : nativeSym);
  const balNow = () => (sel ? sel.selectedOptions[0]?.textContent?.match(/\(([\d.,]+)\)/)?.[1] ?? '' : balP ? balP.textContent!.replace(/^Balance\s*/i, '').split(/\s/)[0] : natives[id] ? String(natives[id].amount) : '');
  const unitUsd = () => {
    const p = prices[symNow().toUpperCase()];
    return p && Number.isFinite(p) ? p : undefined;
  };
  const recent = recentTo.get(id);
  f.className = 'screen send-screen';
  f.closest('.backdrop')?.classList.add('full');
  f.innerHTML = SCREENS.Send({
    toHtml: '<span data-slot="to"></span><span id="to-hint" style="font-size: 13px; color: var(--mv-ink2)"></span>',
    extraHtml,
    recent: recent.map(shortTo),
    tint: coinTint(symNow().toUpperCase()), badge: (symNow() || name || '?')[0], asset: symNow(), avail: '', caretDisplay: sel ? 'inline' : 'none',
    assetHtml: '<span data-slot="asset"></span>',
    amountHtml: `<span data-slot="amount"></span><span id="amt-sym" style="color: var(--mv-ink2)"> ${esc(symNow())}</span>`,
    usd: '\u00a0',
    quick: ['25%', '50%', sel ? 'Max' : '75%'],
    facts: [
      { k: 'Network', v: `${name}${mainnet ? '' : ' testnet'}`, rule: '1px solid var(--mv-line)' },
      { k: 'You approve with', v: 'Your passkey', rule: '0' },
    ],
    note: 'You confirm with your passkey. Nothing leaves your account before that.',
  });
  // The chips hold the full address; they show it shortened.
  f.querySelectorAll<HTMLElement>('[data-to]').forEach((c, i) => (c.dataset.to = recent[i]));
  const slot = (k: string, el: HTMLElement) => f.querySelector(`[data-slot="${k}"]`)!.replaceWith(el);
  to.removeAttribute('class');
  to.style.cssText = FIELD_INPUT;
  slot('to', to);
  extraInputs.forEach((el, i) => {
    el.removeAttribute('class');
    el.style.cssText = FIELD_INPUT;
    slot(`x${i}`, el);
  });
  amt.removeAttribute('class');
  amt.placeholder = '0';
  amt.style.cssText = 'font: inherit; letter-spacing: inherit; color: var(--mv-ink); background: none; border: 0; outline: none; padding: 0; margin: 0; text-align: right; width: 1ch';
  slot('amount', amt);
  if (sel) {
    sel.setAttribute('style', SEL.slice(7, -1));
    slot('asset', sel);
    logoPicker(sel, `Send on ${name}`, null, () => name);
  } else f.querySelector('[data-slot="asset"]')?.remove();
  const tokenCard = f.querySelectorAll('section')[0] as HTMLElement;
  const hint = document.getElementById('to-hint')!;
  const usdEl = f.querySelectorAll('section')[1]?.children[1] as HTMLElement | undefined;
  const ctx2d = document.createElement('canvas').getContext('2d');
  let over = false;
  const paint = () => {
    const sym = symNow();
    const [badge, info] = [tokenCard.children[0] as HTMLElement, tokenCard.children[1] as HTMLElement];
    badge.innerHTML = coinLogo(sym || name, name, badge.offsetWidth || 42);
    badge.style.background = 'none';
    info.children[0].textContent = sym;
    info.children[1].textContent = balNow() ? `${balNow()} available` : '';
    document.getElementById('amt-sym')!.textContent = ` ${sym}`;
    if (ctx2d) {
      // Long amounts shrink so the number and symbol stay on one line.
      const line = amt.parentElement!;
      line.style.fontSize = '56px';
      ctx2d.font = getComputedStyle(amt).font;
      const w = ctx2d.measureText(amt.value || '0').width;
      const total = w + ctx2d.measureText(` ${sym}`).width;
      const room = line.clientWidth - 8;
      const k = total > room ? room / total : 1;
      line.style.fontSize = `${Math.floor(56 * k)}px`;
      amt.style.width = `${Math.ceil(w * k) + 2}px`;
    }
    const n = Number(amt.value);
    const u = unitUsd();
    if (usdEl) usdEl.textContent = u !== undefined && n > 0 ? `≈ ${fmtUsd(n * u)}${borrowedPrices() ? ' at mainnet prices' : ''}` : !showPrices() && n > 0 ? 'Test coin, no value' : '\u00a0';
    // More than the balance (the ErrFunds board): say by how much, hold Review.
    const have = Number(balNow().replace(/,/g, ''));
    over = Number.isFinite(have) && balNow() !== '' && n > have;
    amt.parentElement!.style.color = over ? 'var(--mv-warning)' : '';
    amt.style.color = over ? 'var(--mv-warning)' : 'var(--mv-ink)';
    if (usdEl) {
      usdEl.style.color = over ? 'var(--mv-warning)' : '';
      usdEl.style.fontWeight = over ? '600' : '';
      if (over) usdEl.textContent = `${Number((n - have).toPrecision(8))} ${sym} more than you have`;
    }
    f.querySelectorAll<HTMLElement>('[data-submit]').forEach((b) => (b.style.opacity = over ? '0.45' : ''));
    const known = recent.includes(to.value.trim());
    hint.textContent = known ? 'Sent before from this device' : `An address on ${name}`;
    hint.style.color = known ? 'var(--mv-success)' : 'var(--mv-ink2)';
  };
  amt.addEventListener('input', paint);
  to.addEventListener('input', paint);
  sel?.addEventListener('change', paint);
  requestAnimationFrame(paint);
  paint();
  const close = () => (document.getElementById('modal')!.innerHTML = '');
  f.onclick = (e) => {
    const t = e.target as HTMLElement;
    if (t.closest('#send-back')) {
      e.preventDefault();
      close();
    }
    if (t.closest('[data-submit]')) {
      e.preventDefault();
      f.requestSubmit();
    }
    const chip = t.closest<HTMLElement>('[data-to]');
    if (chip) {
      to.value = chip.dataset.to!;
      paint();
    }
    const b = t.closest<HTMLElement>('[data-frac]');
    if (b) {
      const raw = balNow().replace(/,/g, '');
      const bal = Number(raw);
      if (!Number.isFinite(bal) || bal <= 0) return;
      amt.value = b.dataset.frac === 'Max' ? raw : String(Math.floor(bal * (parseInt(b.dataset.frac!) / 100) * 1e6) / 1e6);
      paint();
    }
  };
  f.addEventListener('submit', (e) => {
    if (over) {
      e.preventDefault();
      e.stopImmediatePropagation();
      amt.focus();
      return;
    }
    lastSend = { amount: amt.value.trim(), sym: symNow(), to: to.value.trim(), chain: name, id };
  }, true);
}


/** A chain's own page: the Token board on top (drawn by drawChain), then
 *  what else the chain holds and its address. */
function chainView(id: string, _name: string) {
  return `<section class="view screen" data-view="${id}" id="${id}"><div class="chain-top"></div>
    <div class="chain-extras grid-gap">
      ${id === 'chain-998' ? `<a class="card hl-link" href="#/hyperliquid"><span><b>Hyperliquid</b><span class="muted small">Spot, perps and HYPE, on the same address</span></span><span aria-hidden="true">›</span></a>${HL_CARD}` : ''}
      <div class="sec-label">On this chain</div>
      <div class="card"><div class="assets"><p class="muted small">Loading…</p></div></div>
    </div>
  </section>`;
}

/** Each chain's recent transactions, or why there are none. */
const chainHist: Record<string, HistoryItem[] | string> = {};
function drawChain(id: string) {
  const el = document.querySelector(`#${id} .chain-top`);
  if (!el) return;
  const mainnet = cfg.chain_id === 'mainnet';
  const name = chainList.find(([x]) => x === id)?.[1] ?? '';
  const h = natives[id];
  const sym = h?.sym.toUpperCase() ?? '';
  const usd = usdOf(id);
  const sk = sendKeys[id];
  const hist = chainHist[id];
  const items = Array.isArray(hist) ? hist.slice(0, 5) : [];
  const title = COIN_NAMES[sym] ?? name;
  const pts = sym ? (STABLES.has(sym) ? null : needSeries(sym, chartRange, chartsChanged)) : null;
  const paths = pts ? chartPaths(pts, 358, 150) : { line: '', area: '' };
  el.innerHTML = SCREENS.Token({
    title, sub: `on ${name}${mainnet ? '' : ' testnet'}`, priceDisplay: pts ? 'block' : 'none',
    price: pts ? fmtPrice(pts[pts.length - 1][1]) : '', priceMoveHtml: pts ? moveHtml(pts[0][1], pts[pts.length - 1][1], fmtPrice) : '',
    ranges: [], line: paths.line, area: paths.area,
    tint: coinTint(sym), badge: title[0], balance: h?.text ?? '…', usd: usd !== undefined ? fmtUsd(usd) : h ? (showPrices() ? 'No price' : 'Test coin') : '',
    usdMove: '', usdMoveColor: 'var(--mv-ink2)',
    acts: [
      { label: 'Receive', href: '#/', attrHtml: `data-deposit="${id}"` },
      { label: 'Send', href: '#/', attrHtml: sk !== undefined ? `data-send="${sk}"` : 'data-off aria-disabled="true" title="Not yet on this chain"' },
      { label: 'Swap', href: '#/swap', attrHtml: '' },
    ],
    emptyHtml: items.length ? '' : `<p style="margin: 12px 0; color: var(--mv-ink2); font-size: 14px">${typeof hist === 'string' ? hist : 'Open to load.'}</p>`,
    activity: items.map((t, i) => ({
      link: t.link, what: humanLabel(t.label), when: t.time ? whenText(t.time) : '', amount: t.ok === false ? 'Failed' : '',
      color: t.ok === false ? 'var(--mv-warning)' : 'var(--mv-ink)', rule: i < items.length - 1 ? '1px solid var(--mv-line)' : '0',
    })),
  });  if (pts) {
    // Real range buttons, a unique gradient id, and "mainnet price" on testnet.
    const svg = el.querySelector('svg[viewBox="0 0 358 150"]');
    svg?.querySelector('linearGradient')?.setAttribute('id', `g-${id}`);
    svg?.querySelector('path')?.setAttribute('fill', `url(#g-${id})`);
    svg?.setAttribute('aria-label', `${title} price over the ${CHART_RANGES[chartRange].words}`);
    svg?.setAttribute('preserveAspectRatio', 'none');
    svg?.classList.add('token-chart');
    svg?.nextElementSibling?.replaceWith(Object.assign(document.createElement('div'), { innerHTML: rangeButtons() }).firstElementChild!);
    const lab = Array.from(el.querySelectorAll('div')).find((d) => d.textContent === 'Price');
    if (lab) lab.textContent = `${mainnet ? 'Price' : 'Mainnet price'} · ${CHART_RANGES[chartRange].words}`;
  }
  // The coin's logo in place of the board's letter badge.
  const badge = Array.from(el.querySelectorAll<HTMLElement>('div')).find((d) => d.style.width === '44px' && d.style.borderRadius === '50%');
  if (badge && sym) badge.outerHTML = coinLogo(sym, name, 44);
}

/** Fills a chain row: the native balance on the row, and in its dropdown the
 *  address and every asset held there. */
function fillChain(id: string, address: string, native: string, assets: string[], explorer?: string, sendChain?: number | string) {
  const d = document.getElementById(id);
  if (!d) return;
  noteHolding(id, native);
  const tile = document.querySelector(`#tile-${id} .bal`);
  if (tile) tile.textContent = native;
  const link = explorer ? ` <a class="small" target="_blank" rel="noopener" href="${esc(explorer)}">Explorer</a>` : '';
  deposits[id] = { address, explorer };
  setActions(id, sendChain);
  if (id === receiveId) drawReceive();
  const sym = native.split(' ').pop()!;
  const icon = ICONS[id] ? `<span class="coin small" aria-hidden="true">${ICONS[id]}</span>` : '';
  d.querySelector('.assets')!.innerHTML =
    [`<div class="row between asset"><span class="chain-name">${icon}${esc(sym)}</span><span>${esc(native.split(' ')[0])}</span></div>`, ...assets].join('') +
    `<div class="row between small addr-row"><span class="muted">Address</span><span>${copyable(address)}${link}</span></div>`;
}

/** Where each chain page's tokens come from: the relayer's key for the
 *  chain, the address, and (EVM) the native coin for the Send list. */
const tokenSources: Record<string, { key: string; address: string; native?: Held }> = {};
/** The tokens each chain holds besides its coin, for By chain. */
const chainTokens: Record<string, { n: string; verified: boolean }[]> = {};

/** Lists every token the address holds on the chain, under the native
 *  coin, as soon as the chain's indexer reports it. Called when balances
 *  load, again when the chain's page opens, and every 30 seconds while it's
 *  open. On EVM chains it also refreshes what Send offers. */
async function showTokens(id: string) {
  const s = tokenSources[id];
  if (!s) return;
  const evmId = /^\d+$/.test(s.key) ? Number(s.key) : null;
  const list = await listTokens(s.key, s.address);
  const held: Held[] = s.native ? [s.native] : [];
  let html = '';
  if (list) {
    html = tokenRows(s.key, list);
    for (const t of list) {
      if (t.spam || t.raw == null || t.decimals == null) continue;
      const v = VERIFIED[`${s.key}:${t.id}`];
      held.push({ symbol: v ? v.symbol : `${tokenLabel(s.key, t)} (unverified)`, token: t.id, decimals: t.decimals, balance: tokenAmount(t) });
    }
  } else if (evmId != null) {
    // No token source for this chain: the tokens the page knows, read directly.
    html = (await knownEvmTokens(evmId, s.address, held)).join('');
  }
  if (evmId != null) holdings[evmId] = held;
  chainTokens[id] = list
    ? list.filter((t) => !t.spam && t.raw != null && t.decimals != null).map((t) => ({ n: `${tokenAmount(t)} ${tokenLabel(s.key, t)}`, verified: !!VERIFIED[`${s.key}:${t.id}`] }))
    : held.filter((h) => h.token).map((h) => ({ n: `${h.balance} ${h.symbol}`, verified: true }));
  const box = document.querySelector(`#${id} .assets`);
  if (!box) return;
  let el = box.querySelector('.tok-rows');
  if (!el) {
    el = document.createElement('div');
    el.className = 'tok-rows';
    const first = box.querySelector('.asset');
    if (first) first.after(el);
    else box.prepend(el);
  }
  el.innerHTML = html;
}
setInterval(() => {
  const v = document.querySelector<HTMLElement>('.view.on')?.dataset.view;
  if (document.visibilityState === 'visible' && v && tokenSources[v]) showTokens(v).catch(() => {});
}, 30000);

/** Balances of the tokens the page knows on one EVM chain (TOKEN_BALANCES). */
async function knownEvmTokens(chainId: number, addr: string, held: Held[]): Promise<string[]> {
  const c = EVM_CHAINS.find((x) => x.id === chainId);
  if (!c) return [];
  const rows = await Promise.all(
    TOKEN_BALANCES.filter((t) => t.chain === chainId).map(async (t) => {
      const b = await tokenBalance(c.rpc, t.token, addr, t.decimals).catch(() => null);
      if (!b || Number(b) <= 0) return '';
      held.push({ symbol: t.symbol, token: t.token, decimals: t.decimals, balance: b });
      const icon = t.symbol.endsWith('USDC') ? `<span class="coin small" aria-hidden="true">${ICONS.USDC}</span>` : '';
      return `<div class="row between"><span class="chain-name">${icon}${esc(t.symbol)}</span><span>${esc(b)}</span></div>`;
    }),
  );
  return rows.filter(Boolean);
}

// ---- Views: Assets (home, a page per chain), Swap, Permissions, Protean, Search ----

const VIEW_TITLES: Record<string, string> = { home: 'Assets', swap: 'Swap', topup: 'Top up', agents: 'Permissions', agent: 'Agent', protean: 'Protean', 'protean-models': 'Models', 'protean-files': 'Playbooks', 'protean-file': 'Playbook', search: 'Search', activity: 'Activity', bychain: 'By chain', 'perm-hand': 'New permission' };
/** Old and alternative routes that land on a view under another name. */
const VIEW_ALIASES: Record<string, string> = { assets: 'home', permissions: 'agents' };

/** Shows the view the URL's hash names (#/assets, #/chain-84532, …). */
function route() {
  const asked = location.hash.replace(/^#\/?/, '').replace(/\?.*$/, '') || 'home';
  const want = !DEMO_MODE && COMING.test(asked) ? 'protean' : VIEW_ALIASES[asked] ?? asked;
  const views = Array.from(document.querySelectorAll<HTMLElement>('.view'));
  const v = views.find((x) => x.dataset.view === want) ?? views.find((x) => x.dataset.view === 'home');
  views.forEach((x) => x.classList.toggle('on', x === v));
  const proto = PROTOCOLS.find((p) => `p-${p.id}` === v?.dataset.view);
  document.title = proto ? `${proto.name} · Marvii` : VIEW_TITLES[v?.dataset.view ?? ''] ? `${VIEW_TITLES[v!.dataset.view!]} · Marvii` : 'Marvii';
  if (v?.classList.contains('screen') && DEMO_MODE) {
    // Mockup data only: nothing to load.
  } else if (v?.dataset.view?.startsWith('chain-')) {
    loadHistory(v.dataset.view).catch(() => {});
    showTokens(v.dataset.view).catch(() => {});
  }
  if (!DEMO_MODE) {
    if (v?.dataset.view === 'agent') renderAgent();
    if (v?.dataset.view === 'activity') loadActivity().catch(() => {});
    if (v?.dataset.view === 'bychain') drawByChain();
    if (v?.dataset.view === 'receive') drawReceive();
    if (v?.dataset.view === 'hyperliquid') drawHl();
    if (v?.dataset.view === 'perm-hand') drawHand();
    if (v?.dataset.view === 'agents') refreshEvmCards();
    if (['settings', 'passkeys', 'recovery', 'update'].includes(v?.dataset.view ?? '')) drawAccount();
    if (v?.dataset.view === 'requests') drawInbox();
    if (v?.dataset.view === 'connect-site') {
      drawSites();
      if (localStorage.getItem('marvii.sites')) siteBoot().catch(() => {});
    }
    if (v?.dataset.view === 'perm-review') drawReview();
    if (v?.dataset.view === 'tx') drawTx();
    if (v?.dataset.view === 'from-exchange') drawFromExchange();
    if (v?.dataset.view === 'swap-review') drawSwapReview();
    if (['perm-new', 'protean', 'buy'].includes(v?.dataset.view ?? '')) drawSoon();
  }
  markTab(v?.dataset.view ?? 'home');
  markView(v?.dataset.view ?? 'home');
  window.scrollTo(0, 0);
}
window.addEventListener('hashchange', route);
/** The pages visited in this tab, so Back returns to the page you came
 *  from (Swap → Top up → Back lands on Swap), not the one the design links. */
const visited: string[] = [location.hash || '#/'];
window.addEventListener('hashchange', () => {
  const h = location.hash || '#/';
  if (visited.length > 1 && visited[visited.length - 2] === h) visited.pop();
  else if (visited[visited.length - 1] !== h) visited.push(h);
});
document.addEventListener('click', (e) => {
  const a = (e.target as HTMLElement).closest?.<HTMLAnchorElement>('a[aria-label^="Back"]');
  if (!a || visited.length < 2 || e.metaKey || e.ctrlKey) return;
  e.preventDefault();
  window.history.back();
});

/** A chain's recent transactions, loaded when its page opens. */
async function loadHistory(id: string) {
  if (Array.isArray(chainHist[id])) return;
  const chain = id.replace(/^chain-/, '');
  const set = (v: HistoryItem[] | string) => {
    chainHist[id] = v;
    drawChain(id);
  };
  const exp = () => deposits[id]?.explorer;
  const more = () => (exp() ? ` <a target="_blank" rel="noopener" href="${esc(exp())}">Open the explorer ›</a>` : '');
  if (!deposits[id]?.address && chain !== 'near') {
    set('Loading…');
    await until(async () => deposits[id]?.address, 20000);
  }
  if (!hasHistory(chain)) return set(exp() ? `This chain's history is on its explorer.${more()}` : 'No history source for this chain yet.');
  set('Loading…');
  try {
    const items = await history(chain, deposits[id]?.address ?? wallet, wallet);
    set(items.length ? items : `Nothing yet.${more()}`);
  } catch {
    set(`History is unavailable right now.${more()}`);
  }
}


const HL_CARD = `<section class="card" id="hl-card" hidden>
      <div class="row between"><h2>Hyperliquid</h2><span class="pill">testnet</span></div>
      <div class="row between"><span>Spot USDC</span><b id="hl-spot">–</b></div>
      <div class="row between"><span>Perps (margin for agents)</span><b id="hl-perps">–</b></div>
      <div class="row end"><button class="secondary small-btn" id="hl-to-spot">Move to spot</button><button class="secondary small-btn" id="hl-move">Move to perps</button></div>
      <hr>
      <div class="row between"><span>HYPE on Hyperliquid</span><b id="hl-hype-core">–</b></div>
      <div class="row between"><span>HYPE on HyperEVM</span><b id="hl-hype-evm">–</b></div>
      <div class="row end"><button class="secondary small-btn" id="hl-hype-down">To HyperEVM</button><button class="secondary small-btn" id="hl-hype-up">To Hyperliquid</button></div>
      <p class="small muted">HyperEVM and Hyperliquid share this address. Only HYPE moves between them here for now.</p>
    </section>`;

/** HYPE's system address on HyperEVM (Hyperliquid's docs, "HyperCore <> HyperEVM transfers"). */
const HYPE_SYSTEM = '0x2222222222222222222222222222222222222222';

/** What each EVM chain holds, for the Send form. */
type Held = { symbol: string; token: string; decimals: number; balance: string };
const holdings: Record<number, Held[]> = {};
let evmAddr = '';

const toUnits = (amount: string, decimals: number) => {
  const [w, f = ''] = amount.trim().split('.');
  if (!/^\d+$/.test(w || '0') || !/^\d*$/.test(f) || f.length > decimals) throw new Error('Enter an amount like 1.5');
  return (BigInt(w || '0') * 10n ** BigInt(decimals) + BigInt((f + '0'.repeat(decimals)).slice(0, decimals) || '0')).toString();
};

let solana = { address: '', balance: '0' };
let tron = { address: '', balance: '0' };
const TRON_API = 'https://nile.trongrid.io';
let xrp = { address: '', balance: '0', key: '' };
// XRPL Labs' public testnet node: HTTPS on 443, with CORS.
const XRPL = 'https://testnet.xrpl-labs.com';

/** Sends XRP. The Payment is built on this page; the node only supplies the
 *  account's sequence, the current ledger and the fee (capped in core). */
function xrpSendForm() {
  const m = document.getElementById('modal')!;
  m.innerHTML = `
    <div class="backdrop"><form class="card sheet" id="send">
      <h2>Send on XRP</h2>
      <p class="small muted">Balance ${esc(xrp.balance)} XRP</p>
      <label>To <input name="to" required class="mono" placeholder="r…"></label>
      <label>Amount (XRP) <input name="amount" required inputmode="decimal" placeholder="0.0"></label>
      <label>Destination tag (optional) <input name="tag" inputmode="numeric" placeholder="Exchanges often need one"></label>
      <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
      <div id="status" class="status"></div>
    </form></div>`;
  document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
  (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    try {
      const f = new FormData(ev.target as HTMLFormElement);
      const to = String(f.get('to')).trim();
      const drops = toUnits(String(f.get('amount')), 6);
      const tagText = String(f.get('tag') ?? '').trim();
      if (tagText && !/^\d+$/.test(tagText)) throw new Error('The destination tag is a whole number');
      status('Preparing…');
      const [info, fee] = await Promise.all([
        post(XRPL, { method: 'account_info', params: [{ account: xrp.address, ledger_index: 'current' }] }),
        post(XRPL, { method: 'fee', params: [{}] }),
      ]);
      const a = info.result;
      if (a.error) throw new Error(a.error_message ?? a.error);
      const drop = BigInt(fee.result.drops.open_ledger_fee ?? '12');
      // About five minutes to approve and submit, then the payment expires.
      const last = Number(fee.result.ledger_current_index) + 75;
      const p = JSON.parse(core.xrp_payment(xrp.address, xrp.key, to, drops, String(drop < 12n ? 12n : drop), a.account_data.Sequence, last, tagText ? Number(tagText) : -1));
      const msg = core.owner_ecdsa_multi_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, 'xrp', JSON.stringify([p.signing_hash]));
      confirm(msg, {
        xrpTx: p.tx_hex,
        after: async (out) => {
          if (!out.mpc_signature) throw new Error('No signature came back');
          const signed = JSON.parse(core.xrp_signed_tx(p.tx_hex, JSON.stringify(out.mpc_signature), xrp.address));
          const r = (await post(XRPL, { method: 'submit', params: [{ tx_blob: signed.tx_blob }] })).result;
          if (!['tesSUCCESS', 'terQUEUED'].includes(r.engine_result)) throw new Error(r.engine_result_message ?? r.error_message ?? r.engine_result ?? 'XRP refused the transaction');
          return sent('XRP Ledger', signed.hash, `https://testnet.xrpl.org/transactions/${signed.hash}`);
        },
      });
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
    }
  };
}

let ton = { address: '', balance: '0', key: '' };
let stellar = { address: '', balance: '0', key: '' };

/** Sends XLM. The transaction is built on this page (core); Horizon only
 *  supplies the sequence number, whether the recipient exists (if not, the
 *  send creates it) and the base fee (capped in core). */
function stellarSendForm() {
  const m = document.getElementById('modal')!;
  m.innerHTML = `
    <div class="backdrop"><form class="card sheet" id="send">
      <h2>Send on Stellar</h2>
      <p class="small muted">Balance ${esc(stellar.balance)} XLM</p>
      <label>To <input name="to" required class="mono" placeholder="G…"></label>
      <label>Amount (XLM) <input name="amount" required inputmode="decimal" placeholder="0.0"></label>
      <label>Memo (optional) <input name="memo" maxlength="28" placeholder="Exchanges often need one"></label>
      <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
      <div id="status" class="status"></div>
    </form></div>`;
  document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
  (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    try {
      const f = new FormData(ev.target as HTMLFormElement);
      const to = String(f.get('to')).trim();
      const stroops = toUnits(String(f.get('amount')), 7);
      const memo = String(f.get('memo') ?? '').trim();
      status('Preparing…');
      const [me, dest, fees] = await Promise.all([
        fetch(`${HORIZON}/accounts/${stellar.address}`).then((r) => (r.ok ? r.json() : null)),
        fetch(`${HORIZON}/accounts/${encodeURIComponent(to)}`).then((r) => r.status),
        get(`${HORIZON}/fee_stats`),
      ]);
      if (!me) throw new Error('This Stellar account has no XLM yet');
      const fee = Math.max(100, Number(fees.last_ledger_base_fee ?? 100));
      // Ten minutes to approve and submit, then it expires.
      const p = JSON.parse(core.stellar_payment(stellar.key, to, stroops, dest === 404, fee, (BigInt(me.sequence) + 1n).toString(), Math.floor(Date.now() / 1000) + 600, memo));
      const msg = core.owner_eddsa_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, 'stellar', p.hash);
      confirm(msg, {
        stellarTx: p.tx_xdr,
        after: async (out) => {
          if (!out.mpc_signature) throw new Error('No signature came back');
          const env = core.stellar_signed_tx(p.tx_xdr, JSON.stringify(out.mpc_signature), stellar.key);
          const r = await fetch(`${HORIZON}/transactions`, { method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: `tx=${encodeURIComponent(env)}` });
          const j = await r.json();
          if (!r.ok) throw new Error(j.extras?.result_codes ? JSON.stringify(j.extras.result_codes) : (j.title ?? 'Stellar refused the transaction'));
          return sent('Stellar', j.hash, `https://stellar.expert/explorer/testnet/tx/${j.hash}`);
        },
      });
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
    }
  };
}

/** Sends GRAM (TON's coin, Toncoin until June 2026). The wallet message is built on this page (core); the node only
 *  supplies the wallet's seqno and whether it is deployed yet. The first
 *  send deploys the wallet (the address is its code and key's hash). */
function tonSendForm() {
  const m = document.getElementById('modal')!;
  m.innerHTML = `
    <div class="backdrop"><form class="card sheet" id="send">
      <h2>Send on TON</h2>
      <p class="small muted">Balance ${esc(ton.balance)} GRAM</p>
      <label>To <input name="to" required class="mono" placeholder="UQ… or EQ…"></label>
      <label>Amount (GRAM) <input name="amount" required inputmode="decimal" placeholder="0.0"></label>
      <label>Comment (optional) <input name="comment" maxlength="120" placeholder="Exchanges often need one"></label>
      <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
      <div id="status" class="status"></div>
    </form></div>`;
  document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
  (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    try {
      const f = new FormData(ev.target as HTMLFormElement);
      const to = String(f.get('to')).trim();
      const nano = toUnits(String(f.get('amount')), 9);
      const note = String(f.get('comment') ?? '').trim();
      status('Preparing…');
      const info = (await get(`${TONCENTER}/getWalletInformation?address=${encodeURIComponent(ton.address)}`)).result;
      const deployed = info.account_state === 'active';
      const seqno = deployed ? Number(info.seqno ?? 0) : 0;
      // Ten minutes to approve and send, then the message expires.
      const p = JSON.parse(core.ton_transfer(ton.key, to, nano, seqno, Math.floor(Date.now() / 1000) + 600, note));
      const msg = core.owner_eddsa_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, 'ton', p.signing_hash);
      confirm(msg, {
        tonBoc: p.signing_boc,
        after: async (out) => {
          if (!out.mpc_signature) throw new Error('No signature came back');
          const boc = core.ton_signed_tx(p.signing_boc, JSON.stringify(out.mpc_signature), ton.key, !deployed);
          const r = await post(`${TONCENTER}/sendBoc`, { boc });
          if (!r.ok) throw new Error(r.error ?? 'TON refused the message');
          return { title: 'Sent', note: 'It shows on the explorer in a few seconds.', tx: [{ chain: 'TON account', hash: ton.address, href: `https://testnet.tonviewer.com/${ton.address}` }] };
        },
      });
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
    }
  };
}

/** Sends TRX. The transaction is built on this page from the latest block's
 *  reference, never by a node, so the passkey approves bytes the page made. */
function tronSendForm() {
  const m = document.getElementById('modal')!;
  m.innerHTML = `
    <div class="backdrop"><form class="card sheet" id="send">
      <h2>Send on TRON</h2>
      <p class="small muted">Balance ${esc(tron.balance)} TRX</p>
      <label>To <input name="to" required class="mono" placeholder="T…"></label>
      <label>Amount (TRX) <input name="amount" required inputmode="decimal" placeholder="0.0"></label>
      <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
      <div id="status" class="status"></div>
    </form></div>`;
  document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
  (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    try {
      const f = new FormData(ev.target as HTMLFormElement);
      const to = String(f.get('to')).trim();
      const sun = toUnits(String(f.get('amount')), 6);
      status('Preparing…');
      const b = await post(`${TRON_API}/wallet/getnowblock`, {});
      const h = b.block_header.raw_data;
      const refBytes = (BigInt(h.number) & 0xffffn).toString(16).padStart(4, '0');
      const refHash = b.blockID.slice(16, 32);
      // Ten minutes to approve and broadcast.
      const r = JSON.parse(core.tron_transfer_raw(tron.address, to, sun, refBytes, refHash, BigInt(h.timestamp + 600_000), BigInt(Date.now())));
      const msg = core.owner_ecdsa_multi_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, 'tron', JSON.stringify([r.txid]));
      confirm(msg, {
        tronRaw: r.raw_hex,
        after: async (out) => {
          if (!out.mpc_signature) throw new Error('No signature came back');
          const signed = JSON.parse(core.tron_signed_tx(r.raw_hex, JSON.stringify(out.mpc_signature), tron.address));
          const res = await post(`${TRON_API}/wallet/broadcasthex`, { transaction: signed.tx_hex });
          if (!res.result) throw new Error(res.message ?? res.code ?? 'TRON refused the transaction');
          return sent('TRON', signed.txid, `https://nile.tronscan.org/#/transaction/${signed.txid}`);
        },
      });
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
    }
  };
}
const MEMPOOL = 'https://mempool.space/testnet4/api';

/** The Bitcoin-style chains with SegWit sends: the same plan and
 *  transaction format, each with its own explorer API (mempool.space's). */
const UTXO_SEND: Record<string, { name: string; sym: string; api: string; tx: string; placeholder: string }> = {
  bitcoin: { name: 'Bitcoin', sym: 'BTC', api: MEMPOOL, tx: 'https://mempool.space/testnet4/tx/', placeholder: 'tb1…' },
  litecoin: { name: 'Litecoin', sym: 'LTC', api: 'https://litecoinspace.org/testnet/api', tx: 'https://litecoinspace.org/testnet/tx/', placeholder: 'tltc1…' },
};
const utxoAccounts: Record<string, { address: string; balance: string }> = {};

/** Sends BTC or LTC: the page picks coins and builds the transaction, the
 *  passkey approves one signature per input, the page broadcasts once every
 *  signature checks out. */
function btcSendForm(chain = 'bitcoin') {
  const c = UTXO_SEND[chain];
  const acct = utxoAccounts[chain];
  const m = document.getElementById('modal')!;
  m.innerHTML = `
    <div class="backdrop"><form class="card sheet" id="send">
      <h2>Send on ${esc(c.name)}</h2>
      <p class="small muted">Balance ${esc(acct.balance)} ${c.sym}</p>
      <label>To <input name="to" required class="mono" placeholder="${c.placeholder}"></label>
      <label>Amount (${c.sym}) <input name="amount" required inputmode="decimal" placeholder="0.0"></label>
      <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
      <div id="status" class="status"></div>
    </form></div>`;
  document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
  (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    try {
      const f = new FormData(ev.target as HTMLFormElement);
      const to = String(f.get('to')).trim();
      const sat = toUnits(String(f.get('amount')), 8);
      status('Preparing…');
      const [utxos, fees] = await Promise.all([utxoGet(chain, `/address/${acct.address}/utxo`), utxoGet(chain, '/fees')]);
      const btcPlan = core.bitcoin_plan(acct.address, to, sat, JSON.stringify(utxos.map((u: any) => ({ txid: u.txid, vout: u.vout, value: u.value }))), Math.max(1, fees.halfHourFee));
      const msg = core.owner_ecdsa_multi_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, chain, JSON.stringify(JSON.parse(btcPlan).sighashes));
      confirm(msg, {
        btcPlan,
        after: async (out) => {
          const sigs = (out as any).mpc_signatures ?? [];
          const signed = JSON.parse(core.bitcoin_signed_tx(btcPlan, JSON.stringify(sigs)));
          const txid = await utxoBroadcast(chain, signed.raw);
          return sent(c.name, txid, `${c.tx}${txid}`);
        },
      });
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
    }
  };
}
/** Dogecoin, Bitcoin Cash and Zcash (transparent): P2PKH sends, read and
 *  broadcast through the relayer. `rate` is the fee per byte (Zcash's fee
 *  is ZIP-317's, set in core). */
const LEGACY_SEND: Record<string, { name: string; sym: string; tx: string; placeholder: string; rate: number }> = {
  dogecoin: { name: 'Dogecoin', sym: 'DOGE', tx: 'https://doge-testnet-explorer.qed.me/tx/{}', placeholder: 'n…', rate: 1000 },
  'bitcoin-cash': { name: 'Bitcoin Cash', sym: 'BCH', tx: 'https://explorer.selene.cash/tx/{}?network=chipnet', placeholder: 'bchtest:q…', rate: 2 },
  zcash: { name: 'Zcash', sym: 'ZEC', tx: 'https://testnet.zcashexplorer.app/transactions/{}', placeholder: 'tm…', rate: 1 },
};
const legacyAccounts: Record<string, { address: string; balance: string }> = {};
let ada = { address: '', balance: '0', key: '' };

async function relayerBroadcast(chain: string, raw: string): Promise<string> {
  const r = await fetch(`${RELAYER}/chain/${chain}/tx`, { method: 'POST', body: raw, signal: AbortSignal.timeout(30000) });
  const j = await r.json();
  if (!r.ok) throw new Error(j.error ?? 'broadcast refused');
  return j.txid;
}

/** A send sheet: To and Amount, then `review` builds what Confirm shows. */
function simpleSendForm(title: string, balance: string, sym: string, placeholder: string, review: (to: string, amount: string) => Promise<void>) {
  const m = document.getElementById('modal')!;
  m.innerHTML = `
    <div class="backdrop"><form class="card sheet" id="send">
      <h2>Send on ${esc(title)}</h2>
      <p class="small muted">Balance ${esc(balance)} ${esc(sym)}</p>
      <label>To <input name="to" required class="mono" placeholder="${esc(placeholder)}"></label>
      <label>Amount (${esc(sym)}) <input name="amount" required inputmode="decimal" placeholder="0.0"></label>
      <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
      <div id="status" class="status"></div>
    </form></div>`;
  document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
  (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    try {
      const f = new FormData(ev.target as HTMLFormElement);
      status('Preparing…');
      await review(String(f.get('to')).trim(), String(f.get('amount')));
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
    }
  };
}

function legacySendForm(chain: string) {
  const c = LEGACY_SEND[chain];
  const acct = legacyAccounts[chain];
  simpleSendForm(c.name, acct.balance, c.sym, c.placeholder, async (to, amount) => {
    const sat = toUnits(amount, 8);
    const enc = encodeURIComponent(acct.address);
    const [utxos, info] = await Promise.all([get(`${RELAYER}/chain/${chain}/utxos/${enc}`), chain === 'zcash' ? get(`${RELAYER}/chain/zcash/info`) : null]);
    if (!Array.isArray(utxos)) throw new Error(utxos?.error ?? `Couldn't read your ${c.sym} coins`);
    // Zcash: the signatures commit to the current branch and expire 40
    // blocks (about 50 minutes) from now.
    const legacyPlan = core.legacy_plan(chain, acct.address, to, sat, JSON.stringify(utxos), c.rate, info?.branch_id ?? 0, info ? info.height + 40 : 0);
    const msg = core.owner_ecdsa_multi_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, chain, JSON.stringify(JSON.parse(legacyPlan).sighashes));
    confirm(msg, {
      legacyPlan,
      after: async (out) => {
        const signed = JSON.parse(core.legacy_signed_tx(legacyPlan, JSON.stringify((out as any).mpc_signatures ?? [])));
        await relayerBroadcast(chain, signed.raw);
        return sent(c.name, signed.txid, c.tx.replace('{}', signed.txid));
      },
    });
  });
}

/** Sends ADA: the page builds the transaction body, the passkey approves a
 *  signature over its hash, the page submits once the signature verifies. */
function adaSendForm() {
  simpleSendForm('Cardano', ada.balance, 'ADA', 'addr_test1…', async (to, amount) => {
    const lovelace = toUnits(amount, 6);
    const enc = encodeURIComponent(ada.address);
    const [utxos, tip] = await Promise.all([get(`${RELAYER}/chain/cardano/utxos/${enc}`), get(`${RELAYER}/chain/cardano/info`)]);
    if (!Array.isArray(utxos)) throw new Error(utxos?.error ?? "Couldn't read your ADA");
    // Valid for two hours of slots (one a second).
    const adaPlan = core.cardano_plan(ada.address, to, lovelace, JSON.stringify(utxos), BigInt(tip.slot + 7200));
    const msg = core.owner_eddsa_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, 'cardano', JSON.parse(adaPlan).hash);
    confirm(msg, {
      adaPlan,
      after: async (out) => {
        if (!out.mpc_signature) throw new Error('No signature came back');
        const signed = JSON.parse(core.cardano_signed_tx(adaPlan, JSON.stringify(out.mpc_signature), ada.key));
        await relayerBroadcast('cardano', signed.cbor);
        return sent('Cardano', signed.txid, `https://preprod.cardanoscan.io/transaction/${signed.txid}`);
      },
    });
  });
}
const SOLANA_RPC = 'https://api.devnet.solana.com';

/** Sends SOL: the passkey approves the exact message, the account's ed25519
 *  key signs it, and the page broadcasts it once the signature verifies. */
function solSendForm(to = '') {
  const m = document.getElementById('modal')!;
  m.innerHTML = `
    <div class="backdrop"><form class="card sheet" id="send">
      <h2>Send on Solana</h2>
      <p class="small muted">Balance ${esc(solana.balance)} SOL</p>
      <label>To <input name="to" required class="mono" placeholder="Solana address" value="${esc(to)}"></label>
      <label>Amount (SOL) <input name="amount" required inputmode="decimal" placeholder="0.0"></label>
      <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
      <div id="status" class="status"></div>
    </form></div>`;
  document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
  (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    try {
      const f = new FormData(ev.target as HTMLFormElement);
      const to = String(f.get('to')).trim();
      const lamports = toUnits(String(f.get('amount')), 9);
      status('Preparing…');
      const bh = (await post(SOLANA_RPC, { jsonrpc: '2.0', id: 1, method: 'getLatestBlockhash', params: [{ commitment: 'finalized' }] })).result.value.blockhash;
      const solMessage = core.solana_transfer_message(solana.address, to, lamports, bh);
      const msg = core.owner_eddsa_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, 'solana', solMessage);
      confirm(msg, {
        solMessage,
        after: async (out) => {
          if (!out.mpc_signature) throw new Error('No signature came back');
          const signed = core.solana_signed_tx(solMessage, JSON.stringify(out.mpc_signature), solana.address);
          const r = await post(SOLANA_RPC, { jsonrpc: '2.0', id: 1, method: 'sendTransaction', params: [signed, { encoding: 'base64' }] });
          if (r.error) throw new Error(r.error.message);
          return sent('Solana', r.result, `https://explorer.solana.com/tx/${r.result}?cluster=devnet`);
        },
      });
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
    }
  };
}

/** Sends from the account's EVM address on one chain: the passkey approves
 *  the exact transaction, then the page broadcasts it. */
function sendForm(chainId: number) {
  const c = EVM_CHAINS.find((x) => x.id === chainId)!;
  const assets = holdings[chainId] ?? [];
  const m = document.getElementById('modal')!;
  if (!assets.length) {
    m.innerHTML = `
      <div class="backdrop"><div class="card sheet">
        <h2>Send on ${esc(c.name)}</h2>
        <p class="muted">Nothing to send on ${esc(c.name)} yet. Use Deposit to add funds first.</p>
        <div class="row end"><button class="secondary" id="cancel">Close</button></div>
      </div></div>`;
    document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
    return;
  }
  m.innerHTML = `
    <div class="backdrop"><form class="card sheet" id="send">
      <h2>Send on ${esc(c.name)}</h2>
      <label>Asset <select name="asset">${assets.map((a, i) => `<option value="${i}">${esc(a.symbol)} (${esc(a.balance)})</option>`).join('')}</select></label>
      <label>To <input name="to" required pattern="0x[0-9a-fA-F]{40}" class="mono" placeholder="0x…"></label>
      <label>Amount <input name="amount" required inputmode="decimal" placeholder="0.0"></label>
      <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
      <div id="status" class="status"></div>
    </form></div>`;
  document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
  (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    try {
      const f = new FormData(ev.target as HTMLFormElement);
      const a = assets[Number(f.get('asset'))];
      const to = String(f.get('to')).trim();
      const amount = toUnits(String(f.get('amount')), a.decimals);
      status('Preparing…');
      const native = !a.token;
      const data = native ? '0x' : '0xa9059cbb' + to.slice(2).toLowerCase().padStart(64, '0') + BigInt(amount).toString(16).padStart(64, '0');
      const [nonce, block, prio, gas] = await Promise.all([
        evmRpc(c.rpc, 'eth_getTransactionCount', [evmAddr, 'pending']),
        fetch(c.rpc, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_getBlockByNumber', params: ['latest', false] }) }).then((r) => r.json()),
        evmRpc(c.rpc, 'eth_maxPriorityFeePerGas', []).catch(() => 1_000_000n),
        evmRpc(c.rpc, 'eth_estimateGas', [{ from: evmAddr, to: native ? to : a.token, value: native ? '0x' + BigInt(amount).toString(16) : '0x0', data }]),
      ]);
      const maxFee = BigInt(block.result.baseFeePerGas) * 2n + prio;
      const tx = core.evm_send_tx(BigInt(chainId), nonce, prio.toString(), maxFee.toString(), (gas * 12n) / 10n, a.token, to, amount);
      const msg = core.owner_evm_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, tx);
      confirm(msg, {
        tx,
        after: async (out) => {
          if (!out.mpc_signature) throw new Error('No signature came back');
          const signed = JSON.parse(core.evm_signed_tx(tx, JSON.stringify(out.mpc_signature)));
          // Broadcast only what this account signed.
          if (signed.from.toLowerCase() !== evmAddr.toLowerCase()) throw new Error('The signature is not from this account');
          const r = await fetch(c.rpc, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_sendRawTransaction', params: [signed.raw] }) }).then((r) => r.json());
          if (r.error) throw new Error(r.error.message);
          return sent(c.name, r.result, c.explorer ? c.explorer.replace('/address/', '/tx/') + r.result : '');
        },
      });
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
    }
  };
}

/** Offers to move a wallet still on an older Marvii extension to the
 *  current one (adds it, removes the old: one passkey tap). */
async function moveCard() {
  const have = await view<string[]>(wallet, 'w_extensions', {});
  if (have.includes(cfg.extension)) return;
  const old = have.filter((e) => (cfg.known_extensions ?? []).includes(e));
  if (!old.length) return;
  updateFrom = old;
  drawAccount();
  document.getElementById('move-card')!.hidden = false;
  document.getElementById('move')!.onclick = () => confirm(core.extension_move_message(cfg.chain_id, wallet, nonce(), createdAt(), cfg.extension, JSON.stringify(old)));
}

const HL_API = 'https://api.hyperliquid-testnet.xyz';
const hlInfo = (type: string, user: string) => post(`${HL_API}/info`, { type, user });

/** The account's Hyperliquid balances (same address as on every EVM
 *  chain), and moving USDC between spot and perps, where agents' orders
 *  draw margin. Money sent to the account on Hyperliquid lands in spot.
 *  An app can link here to ask for a move: #/chain-998?hl=perps&amount=40
 *  (or hl=spot, or hl=hype-core / hl=hype-evm for HYPE to Hyperliquid or
 *  to HyperEVM); the owner still reviews it and taps the passkey. */
async function hlCard() {
  const addr = await evmAddress();
  const hyperEvm = EVM_CHAINS.find((x) => x.id === 998)!;
  const [spot, perps, evmHype] = await Promise.all([
    hlInfo('spotClearinghouseState', addr),
    hlInfo('clearinghouseState', addr),
    evmRpc(hyperEvm.rpc, 'eth_getBalance', [addr, 'latest']).catch(() => 0n),
  ]);
  const usdc = spot.balances?.find((b: any) => b.coin === 'USDC');
  const hype = spot.balances?.find((b: any) => b.coin === 'HYPE');
  const coreHype = hype ? Number(hype.total) - Number(hype.hold) : 0;
  const spotTotal = usdc ? Number(usdc.total) - Number(usdc.hold) : 0;
  const perpsFree = Number(perps.withdrawable ?? 0);
  hl = {
    spot: spotTotal, perps, perpsFree, coreHype, evmHype: Number(fmtUnits(BigInt(evmHype), 18)),
    move: (toPerp, amount) => runMove(toPerp, amount),
    hype: (toCore, preset) => hypeForm(toCore, toCore ? Number(fmtUnits(BigInt(evmHype), 18)) : coreHype, preset),
  };
  drawHl();
  renderAssets();
  const card = document.getElementById('hl-card');
  if (!card) return;
  if (!usdc && !hype && evmHype === 0n && Number(perps.marginSummary?.accountValue ?? 0) === 0) return; // nothing on Hyperliquid
  card.hidden = false;
  document.getElementById('hl-spot')!.textContent = `${spotTotal.toFixed(2)} USDC`;
  document.getElementById('hl-perps')!.textContent = `${Number(perps.marginSummary?.accountValue ?? 0).toFixed(2)} USDC`;
  const readonly = document.body.classList.contains('readonly');
  const btn = document.getElementById('hl-move') as HTMLButtonElement;
  const back = document.getElementById('hl-to-spot') as HTMLButtonElement;
  btn.disabled = spotTotal <= 0 || readonly;
  back.disabled = perpsFree <= 0 || readonly;
  btn.onclick = () => openMove(true);
  back.onclick = () => openMove(false);
  document.getElementById('hl-hype-core')!.textContent = `${coreHype.toFixed(4)} HYPE`;
  document.getElementById('hl-hype-evm')!.textContent = `${fmtUnits(BigInt(evmHype), 18)} HYPE`;
  const down = document.getElementById('hl-hype-down') as HTMLButtonElement;
  const up = document.getElementById('hl-hype-up') as HTMLButtonElement;
  down.disabled = coreHype <= 0 || readonly;
  up.disabled = BigInt(evmHype) === 0n || readonly;
  down.onclick = () => hypeForm(false, coreHype);
  up.onclick = () => hypeForm(true, Number(fmtUnits(BigInt(evmHype), 18)));
  const ask = location.hash.match(/^#\/chain-998\?hl=(perps|spot|hype-core|hype-evm)(?:&amount=(\d+(?:\.\d+)?))?$/);
  if (ask && !readonly) {
    window.history.replaceState(null, '', '#/chain-998');
    if (ask[1] === 'hype-core') hypeForm(true, Number(fmtUnits(BigInt(evmHype), 18)), ask[2]);
    else if (ask[1] === 'hype-evm') hypeForm(false, coreHype, ask[2]);
    else openMove(ask[1] === 'perps', ask[2]);
  }
  /** HYPE between HyperEVM and Hyperliquid (HyperCore). */
  function hypeForm(toCore: boolean, have: number, preset?: string) {
    const m = document.getElementById('modal')!;
    m.innerHTML = `
      <div class="backdrop"><form class="card sheet" id="send">
        <h2>HYPE to ${toCore ? 'Hyperliquid' : 'HyperEVM'}</h2>
        <p class="small muted">${toCore ? `On HyperEVM: ${esc(String(have))} HYPE. Keep a little for gas. It lands in your Hyperliquid spot balance.` : `On Hyperliquid: ${esc(have.toFixed(8).replace(/\.?0+$/, ''))} HYPE. It arrives as HyperEVM's native HYPE at this same address; Hyperliquid charges a small gas fee.`}</p>
        <label>Amount (HYPE) <input name="amount" required inputmode="decimal" placeholder="0.0" value="${esc(preset ?? '')}"></label>
        <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
        <div id="status" class="status"></div>
      </form></div>`;
    document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
    (document.getElementById('send') as HTMLFormElement).onsubmit = async (ev) => {
      ev.preventDefault();
      try {
        // HyperCore holds HYPE to 8 decimals; anything finer would be burned on the way.
        const raw = String(new FormData(ev.target as HTMLFormElement).get('amount')).trim();
        if (!/^\d+(\.\d{1,8})?$/.test(raw) || Number(raw) <= 0) throw new Error('Enter an amount with at most 8 decimals');
        const amount = raw.includes('.') ? raw.replace(/0+$/, '').replace(/\.$/, '').replace(/^0+(?=\d)/, '') : raw.replace(/^0+(?=\d)/, '');
        if (toCore) {
          status('Preparing…');
          const wei = toUnits(amount, 18);
          const [nonce, block, prio, gas] = await Promise.all([
            evmRpc(hyperEvm.rpc, 'eth_getTransactionCount', [evmAddr, 'pending']),
            fetch(hyperEvm.rpc, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_getBlockByNumber', params: ['latest', false] }) }).then((r) => r.json()),
            evmRpc(hyperEvm.rpc, 'eth_maxPriorityFeePerGas', []).catch(() => 1_000_000n),
            evmRpc(hyperEvm.rpc, 'eth_estimateGas', [{ from: evmAddr, to: HYPE_SYSTEM, value: '0x' + BigInt(wei).toString(16), data: '0x' }]),
          ]);
          const maxFee = BigInt(block.result.baseFeePerGas) * 2n + prio;
          const tx = core.evm_send_tx(998n, nonce, prio.toString(), maxFee.toString(), (gas * 12n) / 10n, '', HYPE_SYSTEM, wei);
          const msg = core.owner_evm_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, tx);
          confirm(msg, {
            tx,
            after: async (out) => {
              if (!out.mpc_signature) throw new Error('No signature came back');
              const signed = JSON.parse(core.evm_signed_tx(tx, JSON.stringify(out.mpc_signature)));
              if (signed.from.toLowerCase() !== evmAddr.toLowerCase()) throw new Error('The signature is not from this account');
              const r = await fetch(hyperEvm.rpc, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_sendRawTransaction', params: [signed.raw] }) }).then((r) => r.json());
              if (r.error) throw new Error(r.error.message);
              return { title: 'Moved', note: `${esc(amount)} HYPE to Hyperliquid. It shows in spot within a few seconds.` };
            },
          });
        } else {
          const time = Date.now();
          const msg = core.owner_hl_hype_to_evm_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, amount, BigInt(time));
          confirm(msg, {
            hlHypeToEvm: { amount, time },
            after: async (out) => {
              if (!out.mpc_signature) throw new Error('No signature came back');
              const sig = out.mpc_signature as any;
              const N = 0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141n;
              let sv = BigInt('0x' + sig.s.scalar);
              let v = sig.recovery_id;
              if (sv > N / 2n) { sv = N - sv; v ^= 1; }
              const signature = { r: '0x' + sig.big_r.affine_point.slice(2), s: '0x' + sv.toString(16).padStart(64, '0'), v: 27 + v };
              const action = JSON.parse(core.hl_hype_to_evm_action(amount, BigInt(time)));
              const r = await post(`${HL_API}/exchange`, { action, nonce: time, signature });
              if (r.status !== 'ok') throw new Error(`Hyperliquid: ${typeof r.response === 'string' ? r.response : JSON.stringify(r)}`);
              return { title: 'Moved', note: `${esc(amount)} HYPE to HyperEVM. It arrives within a few seconds.` };
            },
          });
        }
      } catch (e) {
        status(String((e as Error).message ?? e), 'error');
      }
    };
  }

  function openMove(toPerp: boolean, preset?: string) {
    const free = toPerp ? spotTotal : perpsFree;
    const m = document.getElementById('modal')!;
    m.innerHTML = `
      <div class="backdrop"><form class="card sheet" id="send">
        <h2>Move to ${toPerp ? 'perps' : 'spot'}</h2>
        <p class="small muted">${toPerp ? `Spot ${esc(spotTotal.toFixed(2))} USDC. Agents trade perps with this as margin, within the limits you gave them.` : `Perps ${esc(perpsFree.toFixed(2))} USDC free (not held as margin by open positions).`}</p>
        <label>Amount (USDC) <input name="amount" required inputmode="decimal" value="${esc(preset ?? String(Math.floor(free)))}"></label>
        <div class="row end"><button type="button" class="secondary" id="cancel">Cancel</button><button class="primary">Review</button></div>
        <div id="status" class="status"></div>
      </form></div>`;
    document.getElementById('cancel')!.onclick = () => (m.innerHTML = '');
    (document.getElementById('send') as HTMLFormElement).onsubmit = (ev) => {
      ev.preventDefault();
      runMove(toPerp, String(new FormData(ev.target as HTMLFormElement).get('amount')));
    };
  }

  /** USDC between spot and perps: the passkey signs Hyperliquid's usdClassTransfer. */
  function runMove(toPerp: boolean, typed: string) {
      try {
        // Hyperliquid's amount string: plain digits, no trailing zeros.
        const n = Number(typed.trim());
        if (!Number.isFinite(n) || n <= 0) throw new Error('Enter an amount above 0');
        const amount = String(n);
        const nonce = Date.now();
        const msg = core.owner_hl_transfer_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, amount, toPerp, BigInt(nonce));
        confirm(msg, {
          hlTransfer: { amount, to_perp: toPerp, nonce },
          after: async (out) => {
            if (!out.mpc_signature) throw new Error('No signature came back');
            const sig = out.mpc_signature as any;
            const N = 0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141n;
            let sv = BigInt('0x' + sig.s.scalar);
            let v = sig.recovery_id;
            if (sv > N / 2n) { sv = N - sv; v ^= 1; }
            const signature = { r: '0x' + sig.big_r.affine_point.slice(2), s: '0x' + sv.toString(16).padStart(64, '0'), v: 27 + v };
            const action = JSON.parse(core.hl_transfer_action(amount, toPerp, BigInt(nonce)));
            const r = await post(`${HL_API}/exchange`, { action, nonce, signature });
            if (r.status !== 'ok') throw new Error(`Hyperliquid: ${typeof r.response === 'string' ? r.response : JSON.stringify(r)}`);
            return { title: 'Moved', note: `${esc(amount)} USDC to ${toPerp ? 'perps' : 'spot'} on Hyperliquid testnet.` };
          },
        });
      } catch (e) {
        status(String((e as Error).message ?? e), 'error');
      }
  }
}

/** What hlCard last read from Hyperliquid, and its two passkey flows. */
let hl: {
  spot: number; perps: any; perpsFree: number; coreHype: number; evmHype: number;
  move: (toPerp: boolean, amount: string) => void; hype: (toCore: boolean, preset?: string) => void;
} | null = null;
let hlToPerp = true;
const HL_FAIL = { msg: '' };

/** The Hyperliquid page (the HlMove board): spot and perps balances, open
 *  positions, moving USDC between them, and HYPE to and from HyperEVM. */
function drawHl() {
  const box = document.getElementById('hl-screen');
  if (!box) return;
  const card = 'background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px';
  const label = (t: string) => `<div style="margin: 22px 0 8px; font-size: 13px; font-weight: 600; color: var(--mv-ink2); text-transform: uppercase; letter-spacing: 0.06em">${t}</div>`;
  const head = `<header style="display: flex; align-items: center; gap: 12px; height: 48px">
<a href="#/chain-998" aria-label="Back" class="hl-back" style="width: 44px; height: 44px; border-radius: 50%; ${card}; color: var(--mv-ink); display: flex; align-items: center; justify-content: center; flex: none"><svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M15 5l-7 7 7 7"/></svg></a>
<h1 style="margin: 0; flex: 1; font-size: 20px; font-weight: 600">Hyperliquid</h1><span class="pill">${cfg.chain_id === 'mainnet' ? 'mainnet' : 'testnet'}</span></header>`;
  if (!hl) {
    box.innerHTML = `${head}<p style="margin: 24px 4px; color: var(--mv-ink2)">${esc(HL_FAIL.msg || 'Loading your Hyperliquid balances…')}</p>`;
    return;
  }
  const h = hl;
  const ms = h.perps.marginSummary ?? {};
  const positions: any[] = (h.perps.assetPositions ?? []).map((a: any) => a.position).filter((p: any) => p && Number(p.szi) !== 0);
  const pnl = positions.reduce((n, p) => n + Number(p.unrealizedPnl ?? 0), 0);
  const money = (v: number) => v.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const free = hlToPerp ? h.spot : h.perpsFree;
  const readonly = document.body.classList.contains('readonly');
  const side = (on: boolean, t: string) => `<span style="flex: 1; height: 44px; border-radius: 999px; background: ${on ? 'var(--mv-paper)' : 'transparent'}; border: 1px solid var(--mv-line); display: flex; align-items: center; justify-content: center; font-weight: 600">${t}</span>`;
  const row = (k: string, v: string, attr: string, last = false) =>
    `<a href="#" ${attr} style="display: flex; justify-content: space-between; align-items: center; gap: 12px; padding: 12px 0; font-size: 14px; border-bottom: ${last ? '0' : '1px solid var(--mv-line)'}; color: var(--mv-ink)"><span style="color: var(--mv-ink2)">${k}</span><span style="font-weight: 600">${v} <span style="color: var(--mv-ink2); font-weight: 400">›</span></span></a>`;
  box.innerHTML = `${head}
<section style="margin-top: 16px; display: grid; grid-template-columns: 1fr 1fr; gap: 10px">
<div style="${card}; padding: 14px 16px"><div style="font-size: 13px; color: var(--mv-ink2)">Spot</div><div style="font-size: 22px; font-weight: 700; margin-top: 4px">${money(h.spot)} USDC</div><div style="font-size: 13px; color: var(--mv-ink2)">${esc(String(Number(h.coreHype.toFixed(4))))} HYPE</div></div>
<div style="${card}; padding: 14px 16px"><div style="font-size: 13px; color: var(--mv-ink2)">Perps margin</div><div style="font-size: 22px; font-weight: 700; margin-top: 4px">${money(Number(ms.accountValue ?? 0))} USDC</div><div style="font-size: 13px; color: ${pnl > 0 ? 'var(--mv-success)' : pnl < 0 ? 'var(--mv-warning)' : 'var(--mv-ink2)'}">${positions.length ? `${pnl >= 0 ? '+' : ''}${money(pnl)} open profit` : 'No open positions'}</div></div>
</section>
${positions.length ? `${label('Open positions')}<section style="${card}; padding: 4px 16px">${positions.map((p, i) => `<div style="display: flex; justify-content: space-between; padding: 12px 0; font-size: 14px; border-bottom: ${i < positions.length - 1 ? '1px solid var(--mv-line)' : '0'}"><span><b>${esc(p.coin)}</b> <span style="color: var(--mv-ink2)">${Number(p.szi) > 0 ? 'Long' : 'Short'} ${esc(String(Math.abs(Number(p.szi))))}${p.leverage?.value ? ` · ${esc(String(p.leverage.value))}x` : ''}</span></span><span style="font-weight: 600; color: ${Number(p.unrealizedPnl) >= 0 ? 'var(--mv-success)' : 'var(--mv-warning)'}">${Number(p.unrealizedPnl) >= 0 ? '+' : ''}${money(Number(p.unrealizedPnl))}</span></div>`).join('')}</section>` : ''}
${label('Move USDC')}
<form id="hl-move-form" style="${card}; padding: 16px">
<div style="display: flex; align-items: center; gap: 10px">${side(true, hlToPerp ? 'Spot' : 'Perps')}<button type="button" id="hl-flip" aria-label="Switch direction" style="all: unset; cursor: pointer; width: 36px; height: 36px; border-radius: 50%; background: var(--mv-line); display: flex; align-items: center; justify-content: center"><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6"/></svg></button>${side(false, hlToPerp ? 'Perps' : 'Spot')}</div>
<label style="all: unset; display: flex; align-items: baseline; justify-content: center; gap: 6px; margin-top: 18px; font-size: 44px; font-weight: 700"><span style="position: absolute; left: -9999px">Amount in USDC</span><input name="amount" inputmode="decimal" placeholder="0" autocomplete="off" style="all: unset; width: 4.5ch; text-align: right; font: inherit; color: var(--mv-ink)"><span style="color: var(--mv-ink2)">USDC</span></label>
<div style="text-align: center; font-size: 13px; color: var(--mv-ink2); margin-top: 2px">${money(free)} USDC ${hlToPerp ? 'in spot' : 'free in perps'} · <button type="button" id="hl-max" style="all: unset; cursor: pointer; color: var(--mv-iris); font-weight: 600">Max</button></div>
<button class="hl-go" ${readonly || free <= 0 ? 'disabled' : ''} style="all: unset; box-sizing: border-box; cursor: pointer; margin-top: 16px; width: 100%; height: 56px; border-radius: 999px; background: var(--mv-iris); color: var(--mv-paper); font-size: 17px; font-weight: 600; display: flex; align-items: center; justify-content: center${readonly || free <= 0 ? '; opacity: 0.45; cursor: default' : ''}">Move with passkey</button>
<div class="status page-status" style="text-align: center; margin-top: 10px"></div><p style="all: unset; display: block; margin-top: 10px; text-align: center; font-size: 13px; color: var(--mv-ink2)">${readonly ? 'Read-only view: sign in with your passkey to move funds.' : 'Agents trade perps with this as margin, within the limits you gave them.'}</p>
</form>
${label('HYPE')}
<section style="${card}; padding: 4px 16px">
${row('On Hyperliquid', `${esc(String(Number(h.coreHype.toFixed(4))))} HYPE`, readonly || h.coreHype <= 0 ? 'data-off' : 'data-hl-hype="evm"')}
${row('On HyperEVM', `${esc(String(Number(h.evmHype.toFixed(4))))} HYPE`, readonly || h.evmHype <= 0 ? 'data-off' : 'data-hl-hype="core"', true)}
</section>
<p style="margin: 10px 8px 28px; font-size: 12px; color: var(--mv-ink2); text-align: center">Tap a row to move HYPE to the other side. HyperEVM and Hyperliquid share your EVM address.</p>`;
  const f = document.getElementById('hl-move-form') as HTMLFormElement;
  const amt = f.elements.namedItem('amount') as HTMLInputElement;
  document.getElementById('hl-flip')!.onclick = () => {
    hlToPerp = !hlToPerp;
    drawHl();
  };
  document.getElementById('hl-max')!.onclick = () => (amt.value = String(Math.floor(free * 100) / 100));
  f.onsubmit = (e) => {
    e.preventDefault();
    if (Number(amt.value) > free) return void status(`Only ${money(free)} USDC to move`, 'error');
    h.move(hlToPerp, amt.value);
  };
  box.querySelectorAll<HTMLElement>('[data-hl-hype]').forEach((a) => (a.onclick = (e) => {
    e.preventDefault();
    h.hype(a.dataset.hlHype === 'core');
  }));
}

type IntentsToken = { asset: string; symbol: string; chain: string; decimals: number; price: number };

/** The last quote Swap got, for the review page. */
let lastQuote: { a: IntentsToken; b: IntentsToken; amountIn: string; out: string; rows: [string, string][]; at: number } | null = null;
const QUOTE_TTL = 60_000;
/** Swap review (the SwapReview board; the SwapExpired board once it's old). */
function drawSwapReview() {
  const box = document.getElementById('swap-review-screen');
  if (!box) return;
  const q = lastQuote;
  if (!q) {
    box.innerHTML = `${UI.head('Review swap', '#/swap')}<p style="margin: 24px 4px; color: var(--mv-ink2)">Get a quote on Swap first.</p>`;
    return;
  }
  const old = Date.now() - q.at > QUOTE_TTL;
  const side = (label: string, t: IntentsToken, amount: string) => `<div style="display: flex; align-items: center; gap: 12px; padding: 14px 0">${coinLogo(t.symbol, intentsChain(t.chain), 40)}<div style="flex: 1"><div style="font-size: 13px; color: var(--mv-ink2)">${label} · on ${esc(intentsChain(t.chain))}</div><div style="font-size: 22px; font-weight: 700">${esc(amount)} ${esc(t.symbol)}</div></div></div>`;
  box.innerHTML = `${UI.head('Review swap', '#/swap')}
<section style="margin-top: 14px; background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 2px 16px">
${side('You pay', q.a, q.amountIn)}<div style="border-top: 1px solid var(--mv-line)"></div>${side('You receive', q.b, q.out)}
</section>
<div style="margin-top: 10px"></div>${UI.card(q.rows.map(([k, v], i) => UI.row(k, v, { last: i === q.rows.length - 1 })).join(''))}
${old
  ? UI.notice('This quote expired', 'Prices move. Get a new quote before you swap.')
  : UI.notice('Swaps aren’t live yet', 'Running a swap needs your funds in NEAR Intents first, which this wallet doesn’t do yet. This is the real price a solver offered just now.', 'iris')}
<div style="margin: 20px 0 28px">${old ? '<a href="#/swap" class="board-link" style="margin: 0; background: var(--mv-iris); color: var(--mv-paper)">Get a new quote</a>' : UI.button('Swap with passkey', 'swap-go', true)}
<p style="margin: 10px 0 0; text-align: center; font-size: 13px; color: var(--mv-ink2)">Quoted ${Math.round((Date.now() - q.at) / 1000)} s ago by NEAR Intents.</p></div>`;
}

const SEL = 'style="position: absolute; inset: 0; width: 100%; height: 100%; opacity: 0; cursor: pointer; font-size: 16px"';
const INTENTS_CHAINS: Record<string, string> = { near: 'NEAR', eth: 'Ethereum', base: 'Base', arb: 'Arbitrum', btc: 'Bitcoin', sol: 'Solana', zec: 'Zcash', doge: 'Dogecoin', xrp: 'XRP', tron: 'TRON', cardano: 'Cardano', ltc: 'Litecoin', bch: 'Bitcoin Cash' };
const intentsChain = (c: string) => INTENTS_CHAINS[c] ?? c.charAt(0).toUpperCase() + c.slice(1);
const quoteRows = (rows: [string, string][]) => rows.map(([k, v], i) => `<div style="display: flex; justify-content: space-between; padding: 8px 0;${i < rows.length - 1 ? ' border-bottom: 1px solid var(--mv-line);' : ''}"><dt style="color: var(--mv-ink2)">${esc(k)}</dt><dd style="margin: 0">${v}</dd></div>`).join('');

/** Swap (the Swap board): a dry NEAR Intents quote (1Click, through the
 *  relayer, which always asks with `dry: true`). Nothing is deposited or signed. */
function swapCard() {
  const box = document.getElementById('swap-screen');
  if (!box) return;
  let tokens: IntentsToken[] = [];
  let from = 0;
  let to = 1;
  let quote: [string, string][] = [['Rate', '—'], ['Route', '—'], ['Minimum received', '—']];
  let recv = '0';
  const draw = () => {
    const amount = (document.querySelector('#swap [name="amount"]') as HTMLInputElement | null)?.value ?? '';
    const a = tokens[from];
    const b = tokens[to];
    const opts = (sel: number) => tokens.map((x, i) => `<option value="${i}"${i === sel ? ' selected' : ''}>${esc(x.symbol)} · ${esc(intentsChain(x.chain))}</option>`).join('');
    const usd = a?.price && Number(amount) ? fmtUsd(a.price * Number(amount)) : '';
    box.innerHTML = SCREENS.Swap({
      payLabel: a ? `You pay · on ${intentsChain(a.chain)}` : 'You pay', payBal: 'From NEAR Intents', amount,
      payTint: coinTint(a?.symbol.toUpperCase() ?? ''), payBadge: a?.symbol[0] ?? '·', paySym: a?.symbol ?? (tokens.length ? '' : 'Loading…'),
      paySelectHtml: `<select name="from" aria-label="You pay" ${SEL}>${opts(from)}</select>`, payUsd: usd,
      recvLabel: b ? `You receive · on ${intentsChain(b.chain)}` : 'You receive', recvBal: '', recvAmount: recv,
      recvTint: coinTint(b?.symbol.toUpperCase() ?? ''), recvBadge: b?.symbol[0] ?? '·', recvSym: b?.symbol ?? '',
      recvSelectHtml: `<select name="to" aria-label="You receive" ${SEL}>${opts(to)}</select>`, recvNote: 'Into your NEAR Intents balance',
      quoteHtml: quoteRows(quote), submitLabel: 'Get quote',
      note: 'Quote only for now: swaps run on balances this account holds in NEAR Intents. To move funds between chains, use Top up a chain.',
    });
    const f = document.getElementById('swap') as HTMLFormElement;
    for (const [n, t] of [['from', 'You pay with'], ['to', 'You receive']]) {
      const s = f.elements.namedItem(n) as HTMLSelectElement;
      logoPicker(s, t, s.closest('label')?.querySelector<HTMLElement>(':scope > span'));
    }
    (f.elements.namedItem('from') as HTMLSelectElement).onchange = (e) => {
      from = Number((e.target as HTMLSelectElement).value);
      recv = '0';
      draw();
    };
    (f.elements.namedItem('to') as HTMLSelectElement).onchange = (e) => {
      to = Number((e.target as HTMLSelectElement).value);
      recv = '0';
      draw();
    };
    const amt = f.elements.namedItem('amount') as HTMLInputElement;
    amt.oninput = () => {
      const t = tokens[from];
      document.getElementById('swap-usd')!.textContent = t?.price && Number(amt.value) ? fmtUsd(t.price * Number(amt.value)) : '';
    };
    f.querySelector<HTMLElement>('[data-flip]')!.onclick = (e) => {
      e.stopPropagation();
      [from, to] = [to, from];
      recv = '0';
      draw();
    };
    // Balances held in NEAR Intents aren't read yet, so Half and Max wait.
    f.querySelectorAll<HTMLElement>('[data-frac]').forEach((b) => b.setAttribute('data-off', ''));
    f.onsubmit = async (ev) => {
      ev.preventDefault();
      const a = tokens[from];
      const b = tokens[to];
      if (!a || !b) return;
      const show = (rows: [string, string][]) => {
        quote = rows;
        document.getElementById('swap-out')!.innerHTML = quoteRows(rows);
      };
      try {
        if (a.asset === b.asset) throw new Error('Pick two different assets');
        show([['Quote', 'Asking NEAR Intents…']]);
        const r = await fetch(`${RELAYER}/intents/quote`, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ from: a.asset, to: b.asset, amount: toUnits(amt.value, a.decimals), account: wallet }),
          signal: AbortSignal.timeout(25000),
        });
        const j = await r.json();
        if (!r.ok) throw new Error(/liquidity/i.test(j.error ?? '') ? 'No solver is quoting this pair right now. Try another.' : j.error ?? 'No quote');
        const q = j.quote;
        recv = q.amountOutFormatted;
        document.getElementById('swap-recv')!.textContent = recv;
        const rate = Number(q.amountOutFormatted) / Number(q.amountInFormatted);
        show([
          ['Rate', Number.isFinite(rate) ? `1 ${esc(a.symbol)} = ${esc(rate.toPrecision(4))} ${esc(b.symbol)}` : '—'],
          ['Route', `${esc(intentsChain(a.chain))} → ${esc(intentsChain(b.chain))}, about ${esc(q.timeEstimate)} s`],
          ['Minimum received', `${esc(fmtUnits(BigInt(q.minAmountOut), b.decimals, Math.min(8, b.decimals)))} ${esc(b.symbol)}`],
        ]);
        lastQuote = { a, b, amountIn: amt.value, out: recv, rows: quote, at: Date.now() };
        document.getElementById('swap-review-link')?.remove();
        document.getElementById('swap-out')!.insertAdjacentHTML('afterend', '<a href="#/swap-review" id="swap-review-link" class="board-link" style="margin: 12px 0 0">Review swap</a>');
      } catch (e) {
        show([['Quote', `<span style="color: var(--mv-warning)">${esc((e as Error).message ?? e)}</span>`]]);
      }
    };
  };
  draw();
  get(`${RELAYER}/intents/tokens`)
    .then((t: IntentsToken[]) => {
      tokens = t;
      to = Math.min(1, t.length - 1);
      draw();
    })
    .catch(() => {
      quote = [['Quote', 'Quotes are unavailable right now.']];
      draw();
    });
}

const TOPUP: { key: string; id: string; label: string; decimals: number; family: 'evm' | 'sol' | 'near'; chain?: number; token?: string; rpc?: string; explorer?: string }[] = [
  { key: 'base-usdc', id: 'nep141:base-0x833589fcd6edb6e08f4c7c32d4f71b54bda02913.omft.near', label: 'USDC · Base', decimals: 6, family: 'evm', chain: 8453, token: '0x833589fcd6edb6e08f4c7c32d4f71b54bda02913', rpc: 'https://mainnet.base.org', explorer: 'https://basescan.org/tx/' },
  { key: 'base-eth', id: 'nep141:base.omft.near', label: 'ETH · Base', decimals: 18, family: 'evm', chain: 8453, rpc: 'https://mainnet.base.org', explorer: 'https://basescan.org/tx/' },
  { key: 'arb-usdc', id: 'nep141:arb-0xaf88d065e77c8cc2239327c5edb3a432268e5831.omft.near', label: 'USDC · Arbitrum', decimals: 6, family: 'evm', chain: 42161, token: '0xaf88d065e77c8cc2239327c5edb3a432268e5831', rpc: 'https://arb1.arbitrum.io/rpc', explorer: 'https://arbiscan.io/tx/' },
  { key: 'arb-eth', id: 'nep141:arb.omft.near', label: 'ETH · Arbitrum', decimals: 18, family: 'evm', chain: 42161, rpc: 'https://arb1.arbitrum.io/rpc', explorer: 'https://arbiscan.io/tx/' },
  { key: 'eth', id: 'nep141:eth.omft.near', label: 'ETH · Ethereum', decimals: 18, family: 'evm', chain: 1, rpc: 'https://ethereum-rpc.publicnode.com', explorer: 'https://etherscan.io/tx/' },
  { key: 'sol', id: 'nep141:sol.omft.near', label: 'SOL · Solana', decimals: 9, family: 'sol' },
  { key: 'sol-usdc', id: 'nep141:sol-5ce3bf3a31af18be40ba30f721101b4341690186.omft.near', label: 'USDC · Solana', decimals: 6, family: 'sol' },
  { key: 'near-usdc', id: 'nep141:17208628f84f5d6ad33f0da3bbbeb27ffcb398eac501a31bd6ad2011e36133a1', label: 'USDC · NEAR', decimals: 6, family: 'near' },
  { key: 'wnear', id: 'nep141:wrap.near', label: 'wNEAR · NEAR', decimals: 24, family: 'near' },
];

/** Top up (the TopUp board): your own funds to your own address on another chain. */
function topupCard() {
  const box = document.getElementById('topup-screen');
  if (!box) return;
  // A testnet account has no NEAR account on mainnet to be paid.
  const froms = TOPUP.filter((a) => a.rpc);
  const dests = TOPUP.filter((a) => a.family !== 'near' || cfg.chain_id === 'mainnet');
  const own = (a: (typeof TOPUP)[number]) => (a.family === 'evm' ? evmAddr : a.family === 'sol' ? solana.address : wallet);
  const GAS: Record<string, string> = { Solana: 'sol', Base: 'base-eth', Arbitrum: 'arb-eth', Ethereum: 'eth', NEAR: 'wnear' };
  let fromKey = 'base-usdc';
  let toKey = 'sol';
  let facts: [string, string][] = [];
  let toAmount = '0';
  let quoted: { deposit_address: string; amount_in: string } | null = null;
  const draw = () => {
    const amount = (document.querySelector('#topup [name="amount"]') as HTMLInputElement | null)?.value ?? '';
    const a = TOPUP.find((x) => x.key === fromKey)!;
    const b = TOPUP.find((x) => x.key === toKey)!;
    const [aSym, aChain] = a.label.split(' · ');
    const [bSym, bChain] = b.label.split(' · ');
    const opts = (list: typeof TOPUP, sel: string) => list.map((x) => `<option value="${x.key}"${x.key === sel ? ' selected' : ''}>${esc(x.label)}</option>`).join('');
    const to = own(b);
    const rows: [string, string][] = facts.length ? facts : [['Paid to', to ? `${short(to)} (you)` : '…'], ["If it can't happen", `Refunded to you on ${aChain}`], ['Time', 'About 30 s, via NEAR Intents']];
    box.innerHTML = SCREENS.TopUp({
      gas: Object.keys(GAS).filter((g) => dests.some((d) => d.key === GAS[g])).map((label) => ({ label, ...chipStyle(GAS[label] === toKey) })),
      fromLabel: `From · your ${aChain} address`, fromBal: '', amount, fromTint: coinTint(aSym), fromBadge: aSym[0], fromSym: a.label,
      fromSelectHtml: `<select name="from" aria-label="From your address on" ${SEL}>${opts(froms, fromKey)}</select>`,
      toLabel: `To · your ${bChain} address${to ? ` ${short(to)}` : ''}`, toBal: '', toAmount, toTint: coinTint(bSym), toBadge: bSym[0], toSym: b.label,
      toSelectHtml: `<select name="to" aria-label="To your address on" ${SEL}>${opts(dests, toKey)}</select>`,
      facts: rows.map(([k, v], i) => ({ k, v, rule: i < rows.length - 1 ? '1px solid var(--mv-line)' : '0' })),
      submitLabel: quoted ? 'Deposit with passkey' : 'Get quote',
      noteHtml: `Your passkey approves the exact transfer. These are real mainnet funds.<span id="topup-status" style="display: block"></span>`,
    });
    const f = document.getElementById('topup') as HTMLFormElement;
    for (const [n, t] of [['from', 'Top up from'], ['to', 'Top up to']]) {
      const s = f.elements.namedItem(n) as HTMLSelectElement;
      logoPicker(s, t, s.closest('label')?.querySelector<HTMLElement>(':scope > span'));
    }
    const reset = () => {
      quoted = null;
      facts = [];
      toAmount = '0';
      draw();
    };
    (f.elements.namedItem('from') as HTMLSelectElement).onchange = (e) => {
      fromKey = (e.target as HTMLSelectElement).value;
      reset();
    };
    (f.elements.namedItem('to') as HTMLSelectElement).onchange = (e) => {
      toKey = (e.target as HTMLSelectElement).value;
      reset();
    };
    (f.elements.namedItem('amount') as HTMLInputElement).oninput = () => {
      if (quoted) {
        quoted = null;
        facts = [];
        f.querySelector('button[type="submit"]')!.textContent = 'Get quote';
      }
    };
    box.querySelectorAll<HTMLElement>('[data-gas]').forEach((c) => (c.onclick = () => {
      toKey = GAS[c.dataset.gas!];
      reset();
    }));
    const st = () => document.getElementById('topup-status')!;
    f.onsubmit = async (ev) => {
      ev.preventDefault();
      const a = TOPUP.find((x) => x.key === fromKey)!;
      const b = TOPUP.find((x) => x.key === toKey)!;
      try {
        if (quoted) return await topupDeposit(a, quoted);
        if (a.id === b.id) throw new Error('Pick two different assets');
        if (!own(a) || !own(b)) throw new Error('Your addresses are still loading. Try again in a moment.');
        st().textContent = 'Asking NEAR Intents…';
        const r = await fetch(`${RELAYER}/intents/deposit-quote`, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ from: a.id, to: b.id, amount: toUnits(String(new FormData(f).get('amount')), a.decimals), refund_to: own(a), recipient: own(b) }),
          signal: AbortSignal.timeout(30000),
        });
        const q = await r.json();
        if (!r.ok) throw new Error(/liquidity/i.test(q.error ?? '') ? 'No solver is quoting this pair right now. Try another.' : q.error ?? 'No quote');
        const usd = (v: string) => (v ? ` ($${Number(v).toFixed(2)})` : '');
        quoted = q;
        toAmount = q.amount_out;
        facts = [
          ['For', `${fmtUnits(BigInt(q.amount_in), a.decimals, Math.min(8, a.decimals))} ${a.label}${usd(q.amount_in_usd)}`],
          ['Paid to', `${short(own(b))} (you)`],
          ["If it can't happen", `Refunded to you on ${a.label.split(' · ')[1]}`],
          ['Time', `About ${q.time_estimate_s} s, via NEAR Intents`],
        ];
        draw();
      } catch (e) {
        st().innerHTML = `<span style="color: var(--mv-warning)">${esc((e as Error).message ?? e)}</span>`;
      }
    };
  };
  draw();
}
async function topupDeposit(from: (typeof TOPUP)[number], q: { deposit_address: string; amount_in: string }) {
  const st = document.getElementById('topup-status')!;
  const rpc = from.rpc!;
  const amount = q.amount_in;
  const native = !from.token;
  const data = native ? '0x' : '0xa9059cbb' + q.deposit_address.slice(2).toLowerCase().padStart(64, '0') + BigInt(amount).toString(16).padStart(64, '0');
  st.innerHTML = '<span class="muted">Preparing…</span>';
  const [nonce, block, prio, gas] = await Promise.all([
    evmRpc(rpc, 'eth_getTransactionCount', [evmAddr, 'pending']),
    fetch(rpc, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_getBlockByNumber', params: ['latest', false] }) }).then((r) => r.json()),
    evmRpc(rpc, 'eth_maxPriorityFeePerGas', []).catch(() => 1_000_000n),
    evmRpc(rpc, 'eth_estimateGas', [{ from: evmAddr, to: native ? q.deposit_address : from.token, value: native ? '0x' + BigInt(amount).toString(16) : '0x0', data }]),
  ]);
  const maxFee = BigInt(block.result.baseFeePerGas) * 2n + prio;
  const tx = core.evm_send_tx(BigInt(from.chain!), nonce, prio.toString(), maxFee.toString(), (gas * 12n) / 10n, from.token ?? "", q.deposit_address, amount);
  const msg = core.owner_evm_sign_message(cfg.chain_id, wallet, nonce32(), createdAt(), cfg.signer, tx);
  st.innerHTML = '';
  confirm(msg, {
    tx,
    after: async (out) => {
      if (!out.mpc_signature) throw new Error('No signature came back');
      const signed = JSON.parse(core.evm_signed_tx(tx, JSON.stringify(out.mpc_signature)));
      if (signed.from.toLowerCase() !== evmAddr.toLowerCase()) throw new Error('The signature is not from this account');
      const r = await fetch(rpc, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_sendRawTransaction', params: [signed.raw] }) }).then((r) => r.json());
      if (r.error) throw new Error(r.error.message);
      await post(`${RELAYER}/intents/submit`, { tx_hash: r.result, deposit_address: q.deposit_address }).catch(() => {});
      followTopup(q.deposit_address);
      return { ...sent(from.label.split(' · ')[1] ?? 'Deposit', r.result, from.explorer + r.result), title: 'Deposited', note: 'NEAR Intents is swapping it; progress shows under the quote.' };
    },
  });
}

async function followTopup(depositAddress: string) {
  const st = document.getElementById('topup-status');
  for (let i = 0; i < 60 && st; i++) {
    await new Promise((r) => setTimeout(r, 10_000));
    const s = await get(`${RELAYER}/intents/status?deposit_address=${encodeURIComponent(depositAddress)}`).catch(() => null);
    if (!s) continue;
    const words: Record<string, string> = { PENDING_DEPOSIT: 'Waiting for the deposit', KNOWN_DEPOSIT_TX: 'Deposit seen', PROCESSING: 'Swapping', SUCCESS: 'Done', REFUNDED: 'Refunded to you', FAILED: 'Failed', INCOMPLETE_DEPOSIT: 'Deposit incomplete' };
    st.innerHTML = `<span class="${s.status === 'FAILED' ? 'error' : 'muted'}">${esc(words[s.status] ?? s.status)}${s.amount_out ? ` · ${esc(s.amount_out)}` : ''}</span>`;
    if (['SUCCESS', 'REFUNDED', 'FAILED'].includes(s.status)) break;
  }
}

async function dashboard() {
  const all: [string, string][] = [['chain-near', 'NEAR'], ...EVM_CHAINS.map((c) => [`chain-${c.id}`, c.name] as [string, string]), ...OTHER_CHAINS.map((c) => [`chain-${c.id}`, c.name] as [string, string])];
  chainList = all;
  loadPrices();
  render(`
    <div id="status" class="status notice"></div>
    <section class="view screen" data-view="home" id="home-screen"></section>
    <div hidden id="home-parts">
      <a class="card alert" id="pending-alert" href="#/requests" hidden><b>Waiting for you</b><span class="small" id="pending-alert-text"></span></a>
      <section class="card" id="move-card" hidden>
        <h2>Update available</h2>
        <p class="small">A newer Marvii extension gives agents more venues (Hyperliquid, Solana, TON and others) within limits you set. One tap moves your account to it; the address and funds stay the same. Agents added before need adding again.</p>
        <div class="row end"><button class="primary" id="move">Update with passkey</button></div>
      </section>
    </div>
    <section class="view screen" data-view="bychain" id="bychain-screen"></section>
    <section class="view screen" data-view="connect-site" id="connect-screen"></section>
    <section class="view screen" data-view="receive" id="receive-screen"></section>
    <section class="view screen" data-view="hyperliquid" id="hl-screen"></section>
    <section class="view screen" data-view="settings" id="settings-screen"></section>
    <section class="view screen" data-view="perm-hand" id="perm-hand-screen"></section>
    <section class="view screen" data-view="passkeys" id="passkeys-screen"></section>
    <section class="view screen" data-view="recovery" id="recovery-screen"></section>
    <section class="view screen" data-view="update" id="update-screen"></section>
    <section class="view screen" data-view="requests" id="requests-screen"></section>
    <section class="view screen" data-view="perm-review" id="review-screen"></section>
    <section class="view screen" data-view="tx" id="tx-screen"></section>
    <section class="view screen" data-view="from-exchange" id="exchange-screen"></section>
    <section class="view screen" data-view="swap-review" id="swap-review-screen"></section>
    <section class="view screen" data-view="perm-new" id="perm-new-screen"></section>
    <section class="view screen" data-view="protean" id="protean-screen"></section>
    <section class="view screen" data-view="buy" id="buy-screen"></section>
    <section class="view screen" data-view="add" id="add-screen"></section>
    <section class="view screen" data-view="activity" id="activity-screen"></section>
    ${all.map(([id, n]) => chainView(id, n)).join('')}
    <section class="view screen" data-view="swap" id="swap-screen"></section>
    <section class="view screen" data-view="topup" id="topup-screen"></section>
    <section class="view screen" data-view="agents"><div id="perm-screen"></div>
      <div class="perm-extras">
        <section class="card" id="queued-card" hidden>
          <h2>Queued</h2>
          <p class="muted small">New recipients or contracts an agent asked for. Each runs only after its wait, unless you cancel it.</p>
          <ul id="queued" class="list"></ul>
        </section>
      </div>
    </section>
    <section class="view screen" data-view="agent" id="agent-detail"></section>
    <section class="view screen" data-view="search"><div id="search-screen"></div>
      <details class="small dev-note"><summary>Building an agent?</summary>
        <p>Use <span class="mono">@replico-labs/marvii-sdk</span> (in <span class="mono">near/sdk</span>): make a session key inside Marvii's OutLayer module (TEE), send the owner a permission link, wait for their approval, then act. Every action is checked by Marvii's extension on NEAR before Chain Signatures sign it. This page approves only keys made inside that module; it checks the run on NEAR. Paste a permission link into the search box to open it.</p>
        <p>Testing without the SDK? <button type="button" class="secondary small-btn" id="add">Add a key by hand</button></p>
      </details>
    </section>
    ${protocolViews()}
    <div id="modal"></div>
    ${tabBar()}`);
  route();
  searchInit();
  mockupScreens();
  drawAccount();
  drawSoon();
  renderAssets();
  drawPerms();
  renderProtocols([]);
  document.getElementById('add')!.onclick = () => (location.hash = '#/perm-hand');
  connectFromLink().catch((e) => status(`That permission link can't be used: ${(e as Error).message ?? e}`, 'error'));
  swapCard();
  topupCard();
  hlCard().catch((e) => {
    HL_FAIL.msg = `Couldn't reach Hyperliquid: ${(e as Error).message ?? e}`;
    drawHl();
  });
  if (!document.body.classList.contains('readonly')) moveCard().catch(() => {});
  app.onclick = (e) => {
    const b = (e.target as HTMLElement).closest<HTMLElement>('[data-copy]');
    if (b) {
      navigator.clipboard?.writeText(b.dataset.copy!).catch(() => {});
      b.classList.add('copied');
      setTimeout(() => b.classList.remove('copied'), 1200);
    }
    if ((e.target as HTMLElement).closest('[data-name]')) nameForm();
    const flip = (e.target as HTMLElement).closest<HTMLElement>('[data-flip]');
    if (flip) {
      const f = document.getElementById(flip.dataset.flip!) as HTMLFormElement;
      const a = f.elements.namedItem('from') as HTMLSelectElement;
      const b = f.elements.namedItem('to') as HTMLSelectElement;
      const [x, y] = [a.value, b.value];
      if (Array.from(a.options).some((o) => o.value === y) && Array.from(b.options).some((o) => o.value === x)) {
        a.value = y;
        b.value = x;
      }
    }
    const ac = (e.target as HTMLElement).closest<HTMLElement>('[data-act-chain]');
    if (ac) {
      activityChain = ac.dataset.actChain!;
      drawActivity();
    }
    if ((e.target as HTMLElement).closest('a[data-deposit], a[data-send], a[data-off], a[href="#"]')) e.preventDefault();
    const pick = (e.target as HTMLElement).closest<HTMLElement>('[data-pick]');
    if (pick) e.preventDefault();
    if (pick) pickSheet(pick.dataset.pick as 'add' | 'receive' | 'send');
    const dep = (e.target as HTMLElement).closest<HTMLElement>('[data-deposit]');
    if (dep) depositSheet(dep.dataset.deposit!);
    const sb = (e.target as HTMLElement).closest<HTMLElement>('[data-send]');
    if (sb) {
      const k = sb.dataset.send!;
      k === 'near' ? nearSendForm() : k === 'solana' ? solSendForm() : k === 'bitcoin' || k === 'litecoin' ? btcSendForm(k) : k === 'tron' ? tronSendForm() : k === 'xrp' ? xrpSendForm() : k === 'ton' ? tonSendForm() : k === 'stellar' ? stellarSendForm() : k === 'cardano' ? adaSendForm() : k in LEGACY_SEND ? legacySendForm(k) : sendForm(Number(k));
      const id = Object.keys(sendKeys).find((x) => String(sendKeys[x]) === k) ?? '';
      sendPage(id);
      const to = document.querySelector<HTMLInputElement>('#send [name="to"]');
      if (to && sendTo) to.value = sendTo;
      sendTo = '';
    }
  };

  fillNear().catch(() => fillChain('chain-near', wallet, '– NEAR', []));
  for (const c of OTHER_CHAINS) {
    const { path, domain_id } = JSON.parse(core.chain_path(c.id));
    view<string>(cfg.signer, 'derived_public_key', { path, predecessor: wallet, domain_id })
      .then(async (k) => {
        const addr = core.chain_address(c.id, k);
        const bal = c.balance ? await c.balance(addr).then((b) => fmtUnits(b, c.decimals)).catch(() => '–') : '–';
        const explorer = c.explorer ? (c.explorer.includes('{}') ? c.explorer.replace('{}', addr) : c.explorer + addr) : undefined;
        if (c.id === 'solana') solana = { address: addr, balance: bal };
        if (c.id in UTXO_SEND) utxoAccounts[c.id] = { address: addr, balance: bal };
        if (c.id === 'tron') tron = { address: addr, balance: bal };
        // Sites connected earlier can send requests again once the addresses are in.
        if ((c.id === 'tron' || c.id === 'solana') && localStorage.getItem('marvii.sites')) siteBoot().catch(() => {});
        if (c.id === 'xrp') xrp = { address: addr, balance: bal, key: k };
        if (c.id === 'ton') ton = { address: addr, balance: bal, key: k };
        if (c.id === 'stellar') stellar = { address: addr, balance: bal, key: k };
        if (c.id in LEGACY_SEND) legacyAccounts[c.id] = { address: addr, balance: bal };
        if (c.id === 'cardano') ada = { address: addr, balance: bal, key: k };
        const canSend = ['solana', 'bitcoin', 'litecoin', 'tron', 'xrp', 'ton', 'stellar', 'cardano', ...Object.keys(LEGACY_SEND)].includes(c.id);
        fillChain(`chain-${c.id}`, addr, `${bal} ${c.sym}`, [], explorer, canSend ? c.id : undefined);
        if (TOKEN_CHAINS.includes(c.id)) {
          tokenSources[`chain-${c.id}`] = { key: c.id, address: addr };
          showTokens(`chain-${c.id}`).catch(() => {});
        }
      })
      .catch(() => fillChain(`chain-${c.id}`, '', `– ${c.sym}`, []));
  }
  evmAddress()
    .then((addr) => {
      evmAddr = addr;
      for (const c of EVM_CHAINS) {
        evmBalance(c.rpc, addr, c.sym)
          .catch(() => `– ${c.sym}`)
          .then((native) => {
            // Only assets actually held show up in the dropdown.
            const coin: Held | undefined = native.startsWith('–') ? undefined : { symbol: c.sym, token: '', decimals: 18, balance: native.split(' ')[0] };
            holdings[c.id] = coin ? [coin] : [];
            fillChain(`chain-${c.id}`, addr, native, [], c.explorer ? c.explorer + addr : undefined, c.id);
            tokenSources[`chain-${c.id}`] = { key: String(c.id), address: addr, native: coin };
            showTokens(`chain-${c.id}`).catch(() => {});
          });
      }
    })
    .catch(() => {});
  await Promise.all([
    loadSessions().catch((e) => {
      const ul = document.getElementById('sessions');
      if (ul) ul.innerHTML = `<li class="error small">Couldn't show your agents: ${esc(String((e as Error)?.message ?? e))}</li>`;
    }),
    loadPending(),
    loadQueued(),
  ]);
}

type QueuedItem = { wallet: string; key_id: string; action: string; created_ms: number; ready_at_ms: number };

/** Plain words for a queued action, decoded on this page. */
function explainAction(json: string): string {
  const a = JSON.parse(json);
  if (a.type === 'evm_tx') return explainEvm(JSON.parse(core.describe_evm_tx(JSON.stringify(a.tx))));
  if (a.type === 'near_call') return `Call ${esc(a.method)} on ${esc(a.receiver_id)} with ${formatNear(a.deposit)} NEAR`;
  if (a.type === 'utxo_pay' && PAY_CHAINS[a.chain]) {
    const pays = a.outputs.map((o: any) => `${esc(fmtUnits(BigInt(o.value), payDecimals(a.chain), 8))} ${PAY_CHAINS[a.chain]} to ${copyable(utxoAddr(a.chain, o.script))}`).join(', ');
    return `Pay on ${esc(PAY_NAMES[a.chain])}: ${pays} (outputs include any change back to you)`;
  }
  return `<span class="error">Unrecognised action</span>`;
}

async function loadQueued() {
  const items = await view<[number, QueuedItem][]>(cfg.extension, 'list_queued', { wallet }).catch(() => [] as [number, QueuedItem][]);
  document.getElementById('queued-card')!.hidden = !items.length;
  const ul = document.getElementById('queued')!;
  const now = Date.now();
  ul.innerHTML = items
    .map(([id, q]) => {
      let words: string;
      try {
        words = explainAction(q.action);
      } catch (e) {
        words = `<span class="error">Can't decode: ${esc((e as Error).message ?? e)}</span>`;
      }
      const mins = Math.max(0, Math.ceil((q.ready_at_ms - now) / 60_000));
      const when = q.ready_at_ms > now ? `can run in ${mins} min (${esc(new Date(q.ready_at_ms).toLocaleTimeString())})` : 'ready: anyone can run it now';
      return `<li><div>${words}</div><div class="small muted">#${id} · agent ${esc(q.key_id)} · ${when}</div>
        <button class="danger small-btn" data-cancel="${id}">Cancel</button></li>`;
    })
    .join('');
  ul.querySelectorAll<HTMLButtonElement>('[data-cancel]').forEach((b) => {
    b.onclick = () => {
      const msg = core.call_message(cfg.chain_id, wallet, nonce(), createdAt(), cfg.extension, 'cancel_queued', JSON.stringify({ id: Number(b.dataset.cancel) }), '0', 20n);
      confirm(msg);
    };
  });
}

type Pending = { id: number; key_id: string; tx: Record<string, unknown>; reason: string; status: string };
type EvmDescribed = { chain_id: number; to: string; value: string; call: any; hash: string };

/** Plain words for an EVM transaction, decoded on this page. */
function explainEvm(d: EvmDescribed): string {
  const c = d.call;
  const on = `on ${esc(chainName(d.chain_id))}`;
  switch (c.kind) {
    case 'erc20_approve': return `Allow ${named(d.chain_id, c.spender)} to take up to ${amount(d.chain_id, c.token, c.amount)} ${on}`;
    case 'erc20_transfer': return `Send ${amount(d.chain_id, c.token, c.amount)} to <span class="mono">${esc(c.recipient)}</span> ${on}`;
    case 'aave_supply': return `Supply ${amount(d.chain_id, c.asset, c.amount)} to ${named(d.chain_id, c.pool)} for <span class="mono">${esc(c.on_behalf_of)}</span> ${on}`;
    case 'aave_withdraw': return `Withdraw ${amount(d.chain_id, c.asset, c.amount)} from ${named(d.chain_id, c.pool)} to <span class="mono">${esc(c.to)}</span> ${on}`;
    case 'aave_repay': return `Repay ${amount(d.chain_id, c.asset, c.amount)} to ${named(d.chain_id, c.pool)} for <span class="mono">${esc(c.on_behalf_of)}</span> ${on}`;
    case 'uniswap_swap': return `Swap ${amount(d.chain_id, c.token_in, c.amount_in)} for at least ${amount(d.chain_id, c.token_out, c.min_out)} on ${named(d.chain_id, c.router)}, to <span class="mono">${esc(c.recipient)}</span> ${on}`;
    case 'native_transfer':
      // HYPE's system address: Hyperliquid credits the sender's own Hyperliquid spot balance.
      if (d.chain_id === 998 && d.to.toLowerCase() === HYPE_SYSTEM) return `Move <b>${esc(fmtUnits(BigInt(d.value), 18))} HYPE</b> from HyperEVM to Hyperliquid (your own spot balance there)`;
      return `Send ${esc(d.value)} wei to <span class="mono">${esc(d.to)}</span> ${on}`;
    default: return `<span class="error">Unrecognised call ${esc(c.selector)} to ${esc(c.contract)} ${on}</span>`;
  }
}

/** Requests outside an agent's limits, waiting for the owner. */
let pendingItems: Pending[] = [];
async function loadPending() {
  pendingItems = (await relayer<Pending[]>(`/pending?wallet=${encodeURIComponent(wallet)}`).catch(() => [] as Pending[])).filter((p) => p.status === 'pending');
  const items = pendingItems;
  const alert = document.getElementById('pending-alert');
  if (alert) {
    alert.hidden = !items.length;
    document.getElementById('pending-alert-text')!.textContent = `${items.length} request${items.length === 1 ? '' : 's'} from your agents need${items.length === 1 ? 's' : ''} your approval.`;
  }
  drawPerms();
  drawInbox();
  drawReview();
  renderProtocols([]);
}

/** What a waiting request does, decoded on this page from the transaction. */
function pendingWords(p: Pending): { html: string; d: EvmDescribed | null } {
  try {
    const d: EvmDescribed = JSON.parse(core.describe_evm_tx(JSON.stringify(p.tx)));
    return { html: explainEvm(d), d };
  } catch (e) {
    return { html: `<span class="error">Can't decode: ${esc((e as Error).message ?? e)}</span>`, d: null };
  }
}
function approvePending(p: Pending) {
  const tx = JSON.stringify(p.tx);
  confirm(core.owner_evm_sign_message(cfg.chain_id, wallet, nonce(), createdAt(), cfg.signer, tx), { pendingId: p.id, tx });
}
async function rejectPending(id: number) {
  await relayer(`/pending/${id}/reject`, {});
  await loadPending();
}

/** Requests (the Inbox board): what agents asked for that needs the passkey. */
function drawInbox() {
  const box = document.getElementById('requests-screen');
  if (!box) return;
  const items = pendingItems.map((p, i) => `<a href="#/perm-review?id=${p.id}" style="display: flex; gap: 12px; padding: 14px 0; border-bottom: ${i < pendingItems.length - 1 ? '1px solid var(--mv-line)' : '0'}; color: var(--mv-ink)">
<div style="width: 36px; height: 36px; border-radius: 11px; background: var(--mv-iris); color: var(--mv-paper); display: flex; align-items: center; justify-content: center; font-weight: 700; flex: none">${esc((p.key_id || 'A')[0].toUpperCase())}</div>
<div style="flex: 1; min-width: 0"><div style="font-size: 13px; color: var(--mv-ink2)">Agent ${esc(p.key_id)} · #${p.id}</div><div style="font-size: 15px; font-weight: 600; margin-top: 2px; overflow-wrap: anywhere">${pendingWords(p).html}</div><div style="font-size: 13px; color: var(--mv-brass); margin-top: 2px">${esc(p.reason)}</div></div>
<span style="color: var(--mv-ink2); align-self: center">›</span></a>`).join('');
  box.innerHTML = `${UI.head('Requests', '#/agents')}
<p style="margin: 12px 0 0; font-size: 15px; color: var(--mv-ink2)">Things agents asked for that need your passkey.</p>
${UI.label(`Waiting · ${pendingItems.length}`)}
${pendingItems.length ? `<section style="background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 0 16px">${items}</section>`
  : `<section style="background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 28px 16px; text-align: center"><div style="font-size: 17px; font-weight: 600">Nothing waiting</div><div style="font-size: 14px; color: var(--mv-ink2); margin-top: 6px">When an agent asks for something outside its limits, it shows up here.</div></section>`}`;
}

/** One waiting request (the PermReview board), read from the transaction itself. */
function drawReview() {
  const box = document.getElementById('review-screen');
  if (!box) return;
  const id = Number(new URLSearchParams(location.hash.split('?')[1] ?? '').get('id'));
  const p = pendingItems.find((x) => x.id === id);
  if (!p) {
    box.innerHTML = `${UI.head('Review request', '#/requests')}<p style="margin: 24px 4px; color: var(--mv-ink2)">This request isn't waiting any more: it was approved, rejected or expired.</p>`;
    return;
  }
  const { html, d } = pendingWords(p);
  const readonly = document.body.classList.contains('readonly');
  const facts: [string, string][] = [['Agent', p.key_id], ['Network', d ? chainName(d.chain_id) : '—'], ['Contract', d ? short(d.to) : '—'], ['Request', `#${p.id}`]];
  box.innerHTML = `${UI.head('Review request', '#/requests')}
<section style="margin-top: 14px; display: flex; align-items: center; gap: 12px">
<div style="width: 44px; height: 44px; border-radius: 14px; background: var(--mv-iris); color: var(--mv-paper); display: flex; align-items: center; justify-content: center; font-weight: 700; flex: none">${esc((p.key_id || 'A')[0].toUpperCase())}</div>
<div><div style="font-size: 16px; font-weight: 600">Agent ${esc(p.key_id)} asks you to approve</div><div style="font-size: 13px; color: var(--mv-brass)">Waiting for your passkey</div></div>
</section>
<section style="margin-top: 14px; background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 16px">
<div style="font-size: 13px; color: var(--mv-ink2)">What it will do</div>
<div style="font-size: 19px; font-weight: 700; margin-top: 4px; line-height: 1.35; overflow-wrap: anywhere">${html}</div>
</section>
<section style="margin-top: 10px; padding: 12px 14px; border-radius: 18px; background: rgba(255,107,94,0.10); border: 1px solid rgba(255,107,94,0.4)">
<div style="font-size: 14px; font-weight: 600; color: var(--mv-warning)">Why it needs you</div>
<div style="margin-top: 6px; font-size: 13px; line-height: 1.55">${esc(p.reason)}</div>
</section>
${'<div style="margin-top: 10px"></div>' + UI.card(facts.map(([k, v], i) => UI.row(k, esc(v), { last: i === facts.length - 1, mono: k === 'Contract' })).join(''))}
<div style="margin: 20px 0 28px">
${readonly ? '' : `<div style="display: flex; gap: 10px"><button type="button" class="board-btn board-btn-2" id="rev-reject" style="flex: 1; color: var(--mv-warning)">Reject</button><button type="button" class="board-btn" id="rev-approve" style="flex: 1.4">Approve with passkey</button></div>`}
<p style="margin: 10px 0 0; text-align: center; font-size: 13px; color: var(--mv-ink2)">Marvii read these details from the transaction itself, not from the agent's message.</p></div>`;
  const ok = document.getElementById('rev-approve');
  if (ok) ok.onclick = () => approvePending(p);
  const no = document.getElementById('rev-reject');
  if (no) no.onclick = async () => {
    await rejectPending(p.id).catch(() => {});
    location.hash = '#/requests';
  };
}

/** A cap without "a day", for lists already headed "Daily limits" ("50 USDC on Base"). */
function capShort(c: { asset: string; daily: string }): string {
  const [kind, chain, token] = c.asset.split(':');
  if (kind === 'evm' && token) return `${amount(Number(chain), token, c.daily)} on ${esc(chainName(Number(chain)))}`;
  return capWords(c.asset, c.daily);
}

/** The sessions, as the extension's index has them: kept for the agent page. */
let sessionRows: [string, Session][] = [];
const isLive = (s: Session, now = Date.now()) => !s.revoked && now < s.grant.expires_at_ms && now < s.last_used_ms + s.grant.inactivity_ms;
function revokeButtons(root: ParentNode) {
  root.querySelectorAll<HTMLButtonElement>('[data-revoke]').forEach((b) => {
    b.onclick = () => confirm(core.call_message(cfg.chain_id, wallet, nonce(), createdAt(), cfg.extension, 'revoke_session', JSON.stringify({ key_id: b.dataset.revoke! }), '0', 20n));
  });
}

async function loadSessions() {
  // Read from the extension's index: what the chain says, not this browser.
  sessionRows = await view<[string, Session][]>(cfg.extension, 'list_sessions', { wallet }).catch(() => [] as [string, Session][]);
  sessionsLoaded = true;
  renderProtocols(sessionRows);
  drawPerms();
  renderProtocols([]);
  if (document.querySelector('.view.on')?.getAttribute('data-view') === 'agent') renderAgent();
}
let sessionsLoaded = false;

const TILE_TINTS = ['var(--mv-iris)', 'var(--mv-sky)', 'var(--mv-success)', 'var(--mv-brass)', 'var(--mv-coral)', 'var(--mv-ink)'];
const nameTint = (n: string) => TILE_TINTS[[...n].reduce((x, c) => x + c.charCodeAt(0), 0) % TILE_TINTS.length];
const plain = (html: string) => html.replace(/<[^>]+>/g, '');
/** One agent as the Permissions board's card data. */
function grantCard([k, s]: [string, Session], only?: string, caps?: string[]) {
  const now = Date.now();
  const live = isLive(s, now);
  const days = Math.max(1, Math.ceil((s.grant.expires_at_ms - now) / 86_400_000));
  const rules = grantRules(s.grant, only);
  const cs = caps ?? s.grant.caps.map((c) => plain(capShort(c)));
  const label = s.grant.label || 'Agent';
  return {
    href: `#/agent?k=${encodeURIComponent(k)}`, revokeHref: location.hash || '#/agents', revokeAttrHtml: live ? `data-revoke="${esc(k)}"` : 'data-gone',
    badge: label[0].toUpperCase(), tint: nameTint(label), name: label, kind: 'Agent', used: s.nonce ? ago(s.last_used_ms) : 'not yet',
    limits: [...rules.slice(0, 2).map(([what]) => what), ...cs.slice(0, 1).map((c) => plain(limitText(c))), s.revoked ? 'revoked' : !live ? 'expired' : `ends in ${days} day${days === 1 ? '' : 's'}`],
  };
}

/** Agents on EVM chains (smart-ui.ts), as Permissions cards; filled in after the chains answer. */
let evmCardList: (Record<string, unknown> & { live: boolean })[] = [];
let evmCardsSeen = '';
function refreshEvmCards() {
  const ctx = evmCtx();
  // Only load the EVM or Solana side when this browser granted an agent there.
  const has = (k: string) => (localStorage.getItem(`${k}.${wallet}`) ?? '[]') !== '[]';
  if (!ctx || (!has('marvii.smart.sessions') && !has('marvii.sol.agents'))) return;
  Promise.all([
    has('marvii.smart.sessions') ? import('./smart-ui').then((m) => m.evmCards(ctx)).catch(() => []) : [],
    has('marvii.sol.agents') ? import('./solana-ui').then((m) => m.solCards(ctx)).catch(() => []) : [],
  ])
    .then(([evm, sol]) => {
      const cards = [...evm, ...sol].sort((a, b) => b.at - a.at);
      const seen = JSON.stringify(cards);
      if (seen === evmCardsSeen) return;
      evmCardsSeen = seen;
      evmCardList = cards;
      drawPerms();
    })
    .catch(() => {});
}
function evmRevokeButtons(root: ParentNode) {
  const ctx = evmCtx();
  root.querySelectorAll<HTMLElement>('[data-evm-revoke]').forEach((b) => {
    b.onclick = (e) => {
      e.preventDefault();
      if (ctx) import('./smart-ui').then((m) => m.revokeEvm(ctx, b.dataset.evmRevoke!)).then(refreshEvmCards).catch(() => {});
    };
  });
  root.querySelectorAll<HTMLElement>('[data-sol-revoke]').forEach((b) => {
    b.onclick = (e) => {
      e.preventDefault();
      if (ctx) import('./solana-ui').then((m) => m.revokeSol(ctx, b.dataset.solRevoke!)).then(refreshEvmCards).catch(() => {});
    };
  });
}

/** Permissions (the Permissions board): requests waiting, then each agent. */
function drawPerms() {
  const box = document.getElementById('perm-screen');
  if (!box) return;
  const now = Date.now();
  const live = sessionRows.filter(([, s]) => isLive(s, now));
  const old = sessionRows.filter(([, s]) => !isLive(s, now));
  const evmLive = evmCardList.filter((c) => c.live);
  const evmOld = evmCardList.filter((c) => !c.live);
  const waits = pendingItems.map((p) => {
    let words: string;
    try {
      words = explainEvm(JSON.parse(core.describe_evm_tx(JSON.stringify(p.tx))));
    } catch (e) {
      words = `Can't decode: ${esc((e as Error).message ?? e)}`;
    }
    return { titleHtml: words, note: `Agent ${p.key_id} · ${p.reason}`, href: `#/perm-review?id=${p.id}`, reviewAttrHtml: `data-approve="${p.id}"`, id: p.id };
  });
  const empty = (t: string) => `<p style="margin: 0 4px; color: var(--mv-ink2); font-size: 14px">${t}</p>`;
  box.innerHTML = SCREENS.Permissions({
    newHref: '#/perm-new', waits, grants: [...live.map((r) => grantCard(r)), ...evmLive],
    emptyHtml: live.length || evmLive.length ? '' : !sessionsLoaded ? skeleton() : sessionRows.length ? empty('No active agents.') : boardPart('EmptyAgents', 'section', 'No agents yet') + boardPart('EmptyAgents', 'section', 'Connect an app'),
  });
  if (old.length || evmOld.length) {
    const t = document.createElement('div');
    t.innerHTML = SCREENS.Permissions({ newHref: '', waits: [], grants: [...old.map((r) => grantCard(r)), ...evmOld], emptyHtml: '' });
    const label = t.querySelector('#grants-label')!;
    label.textContent = 'Ended';
    label.removeAttribute('id');
    const list = t.querySelector('#grant-list')!;
    list.removeAttribute('id');
    box.append(label, list);
  }
  revokeButtons(box);
  evmRevokeButtons(box);
  box.querySelectorAll<HTMLElement>('[data-approve]').forEach((b) => {
    b.onclick = (e) => {
      e.preventDefault();
      approvePending(pendingItems.find((i) => i.id === Number(b.dataset.approve))!);
    };
  });
  box.querySelectorAll<HTMLElement>('[data-reject]').forEach((b) => {
    b.onclick = async () => {
      await relayer(`/pending/${b.dataset.reject}/reject`, {});
      await loadPending();
    };
  });
}

/** One agent's page (the PermDetail board): what it may do without asking, what it must ask, what it never can. */
function renderAgent() {
  const el = document.getElementById('agent-detail');
  if (!el) return;
  const q = new URLSearchParams(location.hash.split('?')[1] ?? '');
  const solRef = q.get('sol');
  if (solRef) {
    const ctx = evmCtx();
    if (ctx) import('./solana-ui').then((m) => m.drawSolAgent(ctx, el, solRef)).catch(() => {});
    else el.innerHTML = `${navHead('#/agents', 'Agent')}<p class="muted">Sign in with your passkey to see this agent.</p>`;
    return;
  }
  const evm = q.get('evm');
  if (evm) {
    const ctx = evmCtx();
    if (ctx) import('./smart-ui').then((m) => m.drawEvmAgent(ctx, el, evm)).catch(() => {});
    else el.innerHTML = `${navHead('#/agents', 'Agent')}<p class="muted">Sign in with your passkey to see this agent.</p>`;
    return;
  }
  const k = q.get('k') ?? '';
  const row = sessionRows.find(([x]) => x === k);
  if (!row) {
    el.innerHTML = `${navHead('#/agents', 'Agent')}<p class="muted">${sessionsLoaded ? 'No agent with that key.' : 'Loading…'}</p>`;
    return;
  }
  const s = row[1];
  const g = s.grant;
  const live = isLive(s);
  const rules = grantRules(g);
  const caps = g.caps.map((c) => plain(capShort(c)));
  const can = [...rules.map(([name, what]) => ({ name, what })), ...caps.map((c) => ({ name: plain(limitText(c)), what: 'Daily limit, reset at midnight UTC' }))];
  if (!can.length) can.push({ name: 'Nothing', what: '' });
  el.innerHTML = SCREENS.PermDetail({
    name: g.label || 'Agent',
    stateHtml: s.revoked ? '<span style="font-size: 13px; color: var(--mv-warning)">● Revoked</span>' : live ? '<span style="font-size: 13px; color: var(--mv-success)">● Active</span>' : '<span style="font-size: 13px; color: var(--mv-warning)">● Expired</span>',
    spent: caps.length ? '…' : 'No spending allowed', barDisplay: caps.length ? 'block' : 'none', spentPct: '0%',
    spentNote: `Resets at midnight UTC · ends ${dayText(g.expires_at_ms)} · ${s.nonce ? `used ${ago(s.last_used_ms)}` : 'not used yet'}`,
    can: can.map((c, i) => ({ ...c, rule: i < can.length - 1 ? '1px solid var(--mv-line)' : '0' })),
    pauseHref: location.hash, pauseAttrHtml: 'data-off title="Not available yet"', editHref: location.hash, editAttrHtml: 'data-off title="Not available yet"',
    revokeHref: location.hash, revokeAttrHtml: live ? `data-revoke="${esc(k)}"` : 'data-gone',
  });
  revokeButtons(el);
  if (!caps.length) return;
  Promise.all(g.caps.map((c) => view<string>(cfg.extension, 'spent_today', { wallet, key_id: k, asset: c.asset }).then((u) => [c, u] as const)))
    .then((used) => {
      const [c, u] = used.find(([, u]) => u !== '0') ?? used[0];
      const n = document.getElementById('spent-num');
      const words = (raw: string) => {
        const [kind, chain, token] = c.asset.split(':');
        return kind === 'evm' && token ? amount(Number(chain), token, raw) : capWords(c.asset, raw);
      };
      if (n) n.innerHTML = `${words(u)} of ${words(c.daily)}`;
      const bar = document.getElementById('spent-bar');
      const d = BigInt(c.daily);
      if (bar && d > 0n) bar.style.width = `${Math.min(100, Number((BigInt(u) * 100n) / d))}%`;
    })
    .catch(() => {});
}

/** Where the agent being added by hand acts: Hyperliquid and payments (the
 *  extension's grant), or one EVM chain (the account's on-chain rules). */
let handPlace: 'near' | 'solana' | number = 'near';

/** The page's helpers the EVM side needs, or null when no passkey is signed in. */
function evmCtx() {
  if (!pk) return null;
  return {
    wallet, pk, relayer: RELAYER, esc, tint: nameTint, status, busy, success, grantView, confirmGrant,
    sign: (c: string) => signChallenge(pk!, c),
    /** Opens the Solana Send form, addressed to `to` (agents' Solana account). */
    fundSolana: (to: string) => solSendForm(to),
  };
}

/** New permission, added by hand (the PermNew board): for agents built with the SDK, or tests. */
function drawHand() {
  const box = document.getElementById('perm-hand-screen');
  if (!box) return;
  const places = [
    { label: 'Hyperliquid and payments', on: handPlace === 'near', attr: 'data-place="near"' },
    { label: 'Solana', on: handPlace === 'solana', attr: 'data-place="solana"' },
    ...PU.EVM_CHAINS.map((c) => ({ label: esc(c.name), on: handPlace === c.id, attr: `data-place="${c.id}"` })),
  ];
  box.innerHTML = `${UI.head('New permission', '#/perm-new')}
${PU.lead('Give an agent limited access by its key. Every rule here is checked on-chain, and you can revoke it any time.')}
${PU.chips(places)}
<div id="hand-body"></div>
<div class="status page-status" style="text-align: center; margin: 10px 0 28px"></div>`;
  box.querySelectorAll<HTMLElement>('[data-place]').forEach((b) => {
    b.onclick = () => {
      const p = b.dataset.place;
      handPlace = p === 'near' || p === 'solana' ? p : Number(p);
      drawHand();
    };
  });
  const body = document.getElementById('hand-body')!;
  if (handPlace === 'solana') {
    const ctx = evmCtx();
    if (!ctx) {
      body.innerHTML = PU.note('Sign in with your passkey to add an agent.', false);
      return;
    }
    import('./solana-ui').then((m) => m.drawSolNew(ctx, body)).catch((e) => status(String(e?.message ?? e), 'error'));
    return;
  }
  if (handPlace !== 'near') {
    const ctx = evmCtx();
    if (!ctx) {
      body.innerHTML = PU.note('Sign in with your passkey to add an agent.', false);
      return;
    }
    const place = handPlace;
    import('./smart-ui').then((m) => m.drawEvmNew(ctx, body, place)).catch((e) => status(String(e?.message ?? e), 'error'));
    return;
  }
  const more = (id: string, inner: string) => `<div class="mv-more" data-more="${id}" hidden style="padding: 0 0 6px 34px">${inner}</div>`;
  body.innerHTML = `<form id="grant">
${PU.label('Who')}${PU.card(
    PU.field('label', 'Name', { value: 'Trading agent', required: true, max: 64 }) +
      PU.field('key_id', 'Key ID', { value: 'agent-1', required: true, max: 64, pattern: '[A-Za-z0-9_.\\-]+' }) +
      PU.field('public_key', "Agent's key (ed25519, 64 hex characters)", { required: true, mono: true, pattern: '[0-9a-fA-F]{64}', last: true }),
  )}
${PU.label('Proof the key is in Marvii’s enclave')}${PU.card(
    PU.field('proof_tx', 'The OutLayer run that made it (NEAR transaction)', { required: true, mono: true, pattern: '[1-9A-HJ-NP-Za-km-z]{43,44}' }) +
      PU.field('proof_sender', 'Run by (NEAR account)', { required: true, mono: true, last: true }),
  )}
${PU.note('<span class="mono">signer.keyProof</span> in the SDK. This page checks the run on NEAR before you grant.', false)}
${PU.label('Where it can act')}${PU.card(
    PU.tick('hl', 'on', 'Hyperliquid', 'Perps, signed by your account') +
      more('hl', PU.limit('', 'Market', { select: PU.pillSelect('hl_asset', Object.entries(HL_MARKETS).map(([a, n]) => [a, `${n} perps`]), Object.entries(HL_MARKETS).find(([, n]) => n === 'ETH')?.[0]) }) + PU.limit('hl_lev', 'Leverage up to', { value: '5', mode: 'numeric', unit: 'x' }) + PU.limit('hl_daily', 'Orders a day', { value: '100', unit: 'USD', last: true })) +
      PU.tick('evm', 'on', 'Payments on an EVM chain', 'Only to the addresses you list') +
      more('evm', PU.limit('', 'Chain', { select: PU.pillSelect('chain_id', PU.EVM_CHAINS.map((c) => [String(c.id), c.name]), '84532') }) + PU.field('evm_to', 'Who it may pay (comma-separated)', { mono: true, placeholder: '0x…' }) + PU.field('token', 'Token contract (empty for the native coin)', { mono: true, placeholder: '0x…', pattern: '0x[0-9a-fA-F]{40}' }) + PU.limit('daily', 'A day, in the smallest unit', { value: '50000000', mode: 'numeric', pattern: '[0-9]+', last: true })) +
      PU.tick('pay', 'on', 'Payments on Bitcoin-style chains', 'Change always comes back to you', { last: true }) +
      more('pay', PU.limit('', 'Chain', { select: PU.pillSelect('pay_chain', Object.entries(PAY_NAMES)) }) + PU.limit('pay_daily', 'A day, fees included', { placeholder: '0.001' }) + PU.field('pay_to', 'Who it may pay (comma-separated)', { mono: true, placeholder: 'tb1q…', last: true })),
  )}
${PU.label('Limits, checked on-chain')}${PU.card(
    PU.limit('days', 'Ends after', { value: '7', mode: 'numeric', unit: 'days' }) +
      PU.limit('idle', 'Ends if unused for', { value: '3', mode: 'numeric', unit: 'days' }) +
      PU.tick('queue', 'on', 'New recipients wait', '<span id="delay">After a delay</span>, and you can cancel them', { last: true }),
    '4px 16px',
  )}
${PU.note('Anything else is refused: other contracts, other recipients, or more than a limit.', false)}
${PU.primary('Review', 'hand-review')}
${PU.note(PU.NEVER)}
</form>`;
  body.querySelectorAll<HTMLInputElement>('input[name=hl], input[name=evm], input[name=pay]').forEach((t) => {
    t.onchange = () => {
      const m = body.querySelector<HTMLElement>(`[data-more="${t.name}"]`)!;
      m.hidden = !t.checked;
      m.querySelectorAll<HTMLInputElement>('input[pattern], input[name=daily]').forEach((i) => (i.disabled = !t.checked));
    };
    t.dispatchEvent(new Event('change'));
  });
  view<number>(cfg.extension, 'queue_delay_ms', {})
    .then((ms) => (document.getElementById('delay')!.textContent = `They wait ${ms >= 3_600_000 ? `${ms / 3_600_000} hours` : `${ms / 60_000} minutes`}`))
    .catch(() => {});
  (document.getElementById('grant') as HTMLFormElement).onsubmit = async (ev) => {
    ev.preventDefault();
    const f = new FormData(ev.target as HTMLFormElement);
    const g = (k: string) => String(f.get(k) ?? '').trim();
    try {
      status('Checking where the agent key lives…');
      await checkTeeKey(g('public_key').toLowerCase(), { tx_hash: g('proof_tx'), sender: g('proof_sender') });
      status('');
    } catch (e) {
      status(String((e as Error).message ?? e), 'error');
      return;
    }
    const chain = Number(g('chain_id'));
    const now = Date.now();
    const grant = {
      public_key: g('public_key').toLowerCase(),
      label: g('label'),
      expires_at_ms: now + Number(g('days')) * 86_400_000,
      inactivity_ms: Number(g('idle')) * 86_400_000,
      near_venues: [],
      evm_venues: [],
      near_recipients: [],
      evm_recipients: [] as string[],
      caps: [] as { asset: string; daily: string }[],
      queue_new_targets: f.get('queue') === 'on',
      hl_markets: [] as { asset: number; max_leverage: number }[],
      // The account's own EVM address (the owner of its Opinion Safe).
      evm_self: evmAddr ? evmAddr.toLowerCase() : undefined,
    };
    if (f.get('evm') === 'on') {
      grant.evm_recipients = g('evm_to').split(',').map((x) => x.trim().toLowerCase()).filter(Boolean).map((a) => `${chain}:${a}`);
      grant.caps.push({ asset: g('token') ? `evm:${chain}:${g('token').toLowerCase()}` : `evm:${chain}`, daily: g('daily') || '0' });
    }
    const payChain = f.get('pay') === 'on' ? g('pay_chain') : '';
    if (payChain) {
      const own = utxoAccounts[payChain]?.address ?? legacyAccounts[payChain]?.address;
      if (!own) {
        status('Your address on that chain is still loading. Try again in a moment.', 'error');
        return;
      }
      const recipients = g('pay_to').split(',').map((x) => x.trim()).filter(Boolean).map((a) => core.utxo_script(payChain, a));
      (grant as any).utxo = [{ chain: payChain, self_script: core.utxo_script(payChain, own), recipients }];
      grant.caps.push({ asset: `utxo:${payChain}`, daily: toUnits(g('pay_daily') || '0', 8) });
    }
    if (f.get('hl') === 'on') {
      grant.hl_markets.push({ asset: Number(g('hl_asset')), max_leverage: Number(g('hl_lev')) });
      grant.caps.push({ asset: 'hyperliquid:usd', daily: toUnits(g('hl_daily'), 6) });
    }
    const key_id = g('key_id');
    // 0.01 NEAR: the extension's storage deposit for a session.
    const msg = core.call_message(cfg.chain_id, wallet, nonce(), createdAt(), cfg.extension, 'grant_session', JSON.stringify({ key_id, grant }), '10000000000000000000000', 20n);
    confirm(msg);
  };
}

/** An output script as its address, or the script itself where this page
 *  can't encode the chain's addresses (Dogecoin, which the grant form
 *  doesn't offer). */
/** Bech32 (BIP-173) of raw bytes, for Cardano's addr_test… addresses. */
function bech32(hrp: string, data: Uint8Array): string {
  const CH = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
  const words: number[] = [];
  let acc = 0, bits = 0;
  for (const b of data) {
    acc = (acc << 8) | b;
    bits += 8;
    while (bits >= 5) words.push((acc >> (bits -= 5)) & 31);
  }
  if (bits) words.push((acc << (5 - bits)) & 31);
  const polymod = (v: number[]) => {
    const G = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
    let chk = 1;
    for (const x of v) {
      const top = chk >> 25;
      chk = ((chk & 0x1ffffff) << 5) ^ x;
      for (let i = 0; i < 5; i++) if ((top >> i) & 1) chk ^= G[i];
    }
    return chk;
  };
  const hv = [...hrp].map((c) => c.charCodeAt(0) >> 5).concat([0], [...hrp].map((c) => c.charCodeAt(0) & 31));
  const pm = polymod([...hv, ...words, 0, 0, 0, 0, 0, 0]) ^ 1;
  const cs = [0, 1, 2, 3, 4, 5].map((i) => (pm >> (5 * (5 - i))) & 31);
  return `${hrp}1${[...words, ...cs].map((w) => CH[w]).join('')}`;
}

function utxoAddr(chain: string, script: string): string {
  if (chain === 'cardano' && /^[0-9a-f]+$/i.test(script)) return bech32('addr_test', Uint8Array.from(script.match(/../g)!.map((h) => parseInt(h, 16))));
  try {
    return core.utxo_address(chain, script);
  } catch {
    return `script ${script}`;
  }
}

/** The non-EVM parts of a grant, briefly, for the agents list. */
// ---- Permissions by protocol: each protocol's page lists the agents that
// can use it and what they may do there. Access comes from permission links;
// these pages are for seeing and revoking. ----

type Protocol = { id: string; name: string; chain: string; about: string; access: (g: any) => string[]; caps?: (asset: string, g: any) => boolean };
const capsByPrefix = (...prefixes: string[]) => (a: string) => prefixes.some((p) => (p.endsWith(':') ? a.startsWith(p) : a === p));
const solAt = (g: any, ...programs: string[]) =>
  (g.sol?.venues ?? []).filter((v: any) => programs.includes(v.program)).map((v: any) => `${esc(SOL_PROGRAMS[v.program] ?? short(v.program))}${v.scope === v.program ? '' : ` (${esc(short(v.scope))})`}`);
const nearAt = (g: any, test: (v: any) => boolean) => (g.near_venues ?? []).filter(test).map((v: any) => `${esc(v.method)} on ${esc(v.receiver_id)}`);
const tronAt = (g: any, prefix: string) =>
  (g.tron?.venues ?? []).filter((v: any) => (TRON_NAMES[v.contract] ?? '').startsWith(prefix)).map((v: any) => `${esc(fnName(v.selector))} on ${esc(TRON_NAMES[v.contract])}`);
const PROTOCOLS: Protocol[] = [
  { id: 'opinion', name: 'Opinion', chain: 'EVM', about: 'Prediction-market orders on BNB Chain from your Opinion trading wallet (a Safe your EVM address owns): buys paid in USDT, sells within a daily limit, and money out only to addresses you list.', access: (g) => (g.opinion ? [`trade from your Opinion Safe ${copyable(g.opinion.safe)}, BNB Chain`] : []), caps: (a, g) => a === 'opinion:sell' || (!!g.opinion && a === OPINION_USDT_CAP) },
  { id: 'hyperliquid', name: 'Hyperliquid', chain: 'Hyperliquid', about: 'Perps orders, cancels and leverage, on the markets and up to the leverage you allow.', access: (g) => (g.hl_markets ?? []).map((m: any) => `${esc(hlName(m.asset))} up to ${esc(m.max_leverage)}x`), caps: capsByPrefix('hyperliquid:') },
  { id: 'ref', name: 'Ref Finance', chain: 'NEAR', about: 'Token swaps on NEAR, only through the pools you allow.', access: (g) => nearAt(g, (v) => /ref-finance/.test(v.receiver_id) || String(v.method).startsWith('pool:')), caps: capsByPrefix('near', 'nep141:') },
  { id: 'rhea', name: 'Rhea Lending', chain: 'NEAR', about: 'Lending on NEAR (formerly Burrow). Borrowing counts against its own limit.', access: (g) => nearAt(g, (v) => /burrow/.test(v.receiver_id)), caps: capsByPrefix('near', 'nep141:', 'borrow:near:') },
  { id: 'nearx', name: 'Stader NearX', chain: 'NEAR', about: 'Liquid staking: stake NEAR for NearX, unstake and withdraw.', access: (g) => nearAt(g, (v) => /nearx/.test(v.receiver_id)), caps: capsByPrefix('near', 'nep141:') },
  { id: 'olive', name: 'Olive', chain: 'Solana', about: 'Buys options and sells them back, paid from and to your own USDC, never with collateral. The agent may sign in to Olive as your account.', access: (g) => solAt(g, 'xHLiWZQ6dPaw64JtygL1HkqPCRNBWKmmWwLUFv5PyKR', 'DmG4uXAhnyoZ2ufV29v4NEhWrAMzjL4AoKJbUZpWFjJq'), caps: capsByPrefix('sol', 'spl:') },
  { id: 'magiceden', name: 'Magic Eden', chain: 'Solana', about: 'NFT listings, never below the price floor you set, and buys paid in SOL, with the NFT coming to your own account.', access: (g) => [...solAt(g, 'M2mx93ekt1fmXSVkTrUL9xVFHkmME8HTUi5Cyc5aF7K'), ...(g.sol?.nft_floor && g.sol.nft_floor !== '0' ? [`listings from ${esc(fmtUnits(BigInt(g.sol.nft_floor), 9))} SOL`] : [])], caps: capsByPrefix('sol', 'nft:solana') },
  { id: 'world', name: 'World', chain: 'Solana', about: 'Prediction-market trades paid in CASH, with the outcome tokens and every winning payout kept in your own account; no extra app fee.', access: (g) => solAt(g, 'prediCtPZCttYMvm2W3PtxmMxLmT1dtN7riU6Cxh6tM'), caps: capsByPrefix('sol', 'spl:') },
  { id: 'justlend', name: 'JustLend', chain: 'TRON', about: 'Lending on TRON, and liquid staking for sTRX.', access: (g) => [...tronAt(g, 'JustLend'), ...tronAt(g, 'sTRX')], caps: capsByPrefix('trx', 'trc20:', 'borrow:tron:') },
  { id: 'sunswap', name: 'SunSwap', chain: 'TRON', about: 'Token swaps on TRON; output to your account.', access: (g) => tronAt(g, 'SunSwap'), caps: capsByPrefix('trx', 'trc20:') },
  { id: 'tonstakers', name: 'Tonstakers', chain: 'TON', about: 'Liquid staking: TON for tsTON, and unstaking back to your account.', access: (g) => (g.ton?.lst ?? []).map((l: any) => `pool ${esc(short(l.pool))}`), caps: capsByPrefix('ton', 'jetton:') },
  { id: 'evaa', name: 'EVAA', chain: 'TON', about: 'Lending on TON. Every withdrawal counts against the borrowing limit.', access: (g) => (g.ton?.evaa ?? []).map((m: string) => `master ${esc(short(m))}`), caps: capsByPrefix('ton', 'jetton:', 'borrow:ton:') },
  { id: 'xrpl-dex', name: 'XRP Ledger DEX and AMM', chain: 'XRP Ledger', about: "The ledger's own order book and AMM pools.", access: (g) => [g.xrpl?.dex && 'order book offers', g.xrpl?.amm && 'AMM deposits and withdrawals'].filter(Boolean) as string[], caps: capsByPrefix('xrp', 'xrpl:') },
  { id: 'stellar-dex', name: 'Stellar DEX and AMM', chain: 'Stellar', about: "Stellar's own order book, path payments and liquidity pools.", access: (g) => [g.stellar?.dex && 'order book offers and path payments', g.stellar?.amm && 'liquidity pools'].filter(Boolean) as string[], caps: capsByPrefix('xlm', 'stellar:') },
  { id: 'blend', name: 'Blend', chain: 'Stellar', about: 'Lending on Stellar.', access: (g) => (g.stellar?.blend ?? []).map((p: string) => `pool ${esc(short(p))}`), caps: capsByPrefix('xlm', 'stellar:', 'soroban:', 'borrow:stellar:') },
  { id: 'nfts', name: 'NFT transfers', chain: 'Other chains', about: 'Sending your NFTs to addresses you list (TON, TRON, XRP Ledger).', access: (g) => [g.ton?.nft && 'TON NFTs', g.tron?.nfts?.length && `TRON NFTs (${g.tron.nfts.length} collections)`, g.xrpl?.nft && 'XRP Ledger NFTs'].filter(Boolean) as string[], caps: capsByPrefix('nft:') },
  { id: 'payments', name: 'Payments', chain: 'Other chains', about: 'Paying the recipients you list, on Bitcoin, Litecoin, Dogecoin, Bitcoin Cash, Zcash and Cardano. Change always comes back to you.', access: (g) => (g.utxo ?? []).map((u: any) => `${esc(PAY_NAMES[u.chain] ?? u.chain)} to ${u.recipients.map((r: string) => esc(short(utxoAddr(u.chain, r)))).join(', ') || 'no one'}`), caps: capsByPrefix('utxo:') },
];

/** Everyone a grant lets the agent pay directly, on any chain. */
function payees(g: any): string[] {
  return [
    ...(g.evm_recipients ?? []), ...(g.near_recipients ?? []), ...(g.sol?.recipients ?? []), ...(g.ton?.recipients ?? []),
    ...(g.tron?.recipients ?? []), ...(g.xrpl?.recipients ?? []), ...(g.stellar?.recipients ?? []),
    ...(g.utxo ?? []).flatMap((u: any) => u.recipients.map((r: string) => utxoAddr(u.chain, r))),
  ].map(String);
}
/** "20 Nov 2026" */
const dayText = (ms: number) => new Date(ms).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
/** What each protocol lets an agent do, as a short phrase for the request card. */
const PROTOCOL_VERBS: Record<string, string> = {
  opinion: 'Trade on Opinion',
  ref: 'Swap on Ref', rhea: 'Lend and borrow on Rhea', nearx: 'Stake NEAR with NearX',
  magiceden: 'Trade NFTs on Magic Eden', world: 'Trade prediction markets on World', olive: 'Trade options on Olive', justlend: 'Lend and stake on JustLend',
  sunswap: 'Swap on SunSwap', tonstakers: 'Stake TON with Tonstakers', evaa: 'Lend on EVAA', 'xrpl-dex': 'Trade on the XRP Ledger', 'stellar-dex': 'Trade on Stellar',
  blend: 'Lend and borrow on Blend', nfts: 'Send NFTs to saved addresses',
};
/** The rows of a grant's request card: [what, where]; `only` limits them to one protocol. */
function grantRules(g: any, only?: string): [string, string][] {
  const rows: [string, string][] = [];
  for (const p of PROTOCOLS) {
    if (only && p.id !== only) continue;
    if (p.id === 'payments' && only) {
      for (const u of g.utxo ?? []) rows.push([`Pay ${u.recipients.length} saved address${u.recipients.length === 1 ? '' : 'es'}`, PAY_NAMES[u.chain] ?? u.chain]);
      continue;
    }
    if (p.id === 'payments' || !p.access(g).length) continue;
    if (p.id === 'hyperliquid') {
      for (const m of g.hl_markets ?? []) rows.push([`Trade ${hlName(m.asset)} on Hyperliquid`, `≤ ${m.max_leverage}x`]);
      continue;
    }
    rows.push([PROTOCOL_VERBS[p.id] ?? p.name, p.chain === 'Other chains' ? '' : p.chain]);
  }
  const otherEvm = (g.evm_venues ?? []).filter((v: any) => !POOLS[`${v.chain_id}:${String(v.to).toLowerCase()}`]).length;
  const otherNear = (g.near_venues ?? []).filter((v: any) => !/ref-finance|burrow|nearx/.test(v.receiver_id) && !String(v.method).startsWith('pool:')).length;
  const otherTron = (g.tron?.venues ?? []).filter((v: any) => !TRON_NAMES[v.contract]).length;
  if (only) return rows;
  if (otherEvm + otherNear + otherTron) rows.push([`Call ${otherEvm + otherNear + otherTron} other contract function${otherEvm + otherNear + otherTron === 1 ? '' : 's'}`, 'see details']);
  const pay = payees(g).length;
  if (pay) rows.push([`Pay ${pay} saved address${pay === 1 ? '' : 'es'}`, '']);
  return rows;
}
/** A daily limit as a pill's words: "Up to 50 USDC on Base a day", "Borrow up to 2 USDC on Base a day". */
const limitText = (c: string) => (c.startsWith('borrowing ') ? `Borrow up to ${c.slice(10)} a day` : `Up to ${c} a day`);
const AGENT_ICON = `<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="4" y="8" width="16" height="12" rx="3.5"/><path d="M12 4v4"/><circle cx="12" cy="3.5" r="1"/><path d="M9 13v1.5M15 13v1.5M9.5 17.5h5"/></svg>`;
/** A grant as the New permission board: who asks, where it can act, its
 *  limits. Read-only here: the app chose these; the passkey approves them. */
function grantRequest(g: any, name: string, fromLink: boolean): string {
  const rows = grantRules(g);
  const caps = (g.caps ?? []).map((c: any) => capShort(c).replace(/<\/?b>/g, ''));
  const acct = document.getElementById('acct-name')?.textContent?.trim() || short(wallet);
  const days = Math.max(1, Math.round((g.expires_at_ms - Date.now()) / 86_400_000));
  const idle = Math.max(1, Math.round((g.inactivity_ms ?? 0) / 86_400_000));
  const pay = payees(g).length;
  return grantView({
    name,
    sub: `wants a session key for ${acct}`,
    linkNote: fromLink ? "✓ Its key was made inside Marvii's TEE, checked on NEAR." : '',
    where: rows,
    refusedBy: 'The extension refuses it',
    limits: [
      ...caps.map((c: string) => ['Daily limit', esc(limitText(c).replace(/^Up to /, '').replace(/ a day$/, ''))] as [string, string]),
      ['Send funds to', pay ? `${pay} saved address${pay === 1 ? '' : 'es'}` : 'Only you'],
      ['Ends', `in ${days} day${days === 1 ? '' : 's'}`],
      ['Stops if unused for', `${idle} day${idle === 1 ? '' : 's'}`],
    ],
    queued: !!g.queue_new_targets,
  });
}

/** A grant as the New permission board shows it: who, where it can act, its limits. Shared by every kind of agent. */
function grantView(v: { name: string; sub: string; linkNote: string; where: [string, string][]; refusedBy: string; limits: [string, string][]; queued?: boolean }): string {
  const { name } = v;
  const tick = '<span style="width: 22px; height: 22px; border-radius: 7px; background: var(--mv-iris); color: var(--mv-paper); font-size: 14px; font-weight: 700; display: flex; align-items: center; justify-content: center; flex: none">✓</span>';
  const cross = '<span style="width: 22px; height: 22px; border-radius: 7px; border: 2px solid var(--mv-line); box-sizing: border-box; color: var(--mv-ink2); font-size: 12px; font-weight: 700; display: flex; align-items: center; justify-content: center; flex: none">✕</span>';
  const line = (mark: string, what: string, where: string, last: boolean) =>
    `<div style="display: flex; align-items: center; gap: 12px; padding: 10px 0; border-bottom: ${last ? '0' : '1px solid var(--mv-line)'}">${mark}<div style="flex: 1; min-width: 0"><div style="font-size: 15px; font-weight: 600">${esc(what)}</div>${where ? `<div style="font-size: 12px; color: var(--mv-ink2)">${esc(where)}</div>` : ''}</div></div>`;
  const where = [...v.where.map(([w, at]) => line(tick, w, at, false)), line(cross, "Send your money anywhere you didn't list", v.refusedBy, true)];
  const limits = v.limits.map(([k, val], i) => UI.row(k, val, { last: i === v.limits.length - 1 }));
  return `<div class="grant-req">
<section style="margin-top: 14px; background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 12px 16px">
<span style="font-size: 13px; color: var(--mv-ink2)">Who</span>
<div style="display: flex; align-items: center; gap: 10px; margin-top: 6px"><span style="width: 32px; height: 32px; border-radius: 10px; background: ${nameTint(name)}; color: var(--mv-paper); display: flex; align-items: center; justify-content: center; font-weight: 700; flex: none">${esc((name[0] ?? 'A').toUpperCase())}</span><span style="flex: 1; min-width: 0"><b style="font-size: 16px">${esc(name)}</b><span style="display: block; font-size: 12px; color: var(--mv-ink2)">${esc(v.sub)}</span></span></div>
${v.linkNote ? `<div style="margin-top: 10px; font-size: 12px; color: var(--mv-ink2); line-height: 1.45">"${esc(name)}" is the app's own name for itself: approve only if you started this.<span style="display: block; margin-top: 4px; color: var(--mv-success)">${esc(v.linkNote)}</span></div>` : ''}
</section>
${UI.label('Where it can act')}
<section style="background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: 2px 16px">${where.join('')}</section>
${UI.label('Limits, checked on-chain')}
${UI.card(limits.join(''))}
${v.queued ? UI.notice('It may propose new places to send', 'New recipients and contracts it asks for wait the delay first, and you can cancel each one.') : ''}
</div>`;
}
// ---- Bottom tabs: Assets, Swap, Permissions, Protean, and the round Search ----

const TAB_ICONS: Record<string, string> = {
  home: '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3" y="6" width="18" height="14" rx="3"/><path d="M16 13h2M3 10h18"/></svg>',
  swap: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 8h14l-4-4M20 16H6l4 4"/></svg>',
  agents: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3l8 3v6c0 4.5-3.4 8-8 9-4.6-1-8-4.5-8-9V6z"/><path d="M9 12l2 2 4-4"/></svg>',
  protean: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3l1.8 4.7L18.5 9.5l-4.7 1.8L12 16l-1.8-4.7L5.5 9.5l4.7-1.8z"/><path d="M18 15l.8 2.2L21 18l-2.2.8L18 21l-.8-2.2L15 18l2.2-.8z"/></svg>',
  search: '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="11" cy="11" r="7"/><path d="M20 20l-4-4"/></svg>',
};

function tabBar(): string {
  const tab = (id: string, href: string, label: string) => `<a class="tab" data-tab="${id}" href="${href}">${TAB_ICONS[id]}<span>${label}</span></a>`;
  return `<nav class="tabbar" aria-label="Wallet">
    <div class="tabs">${tab('home', '#/', 'Assets')}${tab('swap', '#/swap', 'Swap')}${tab('agents', '#/agents', 'Permissions')}${tab('protean', '#/protean', 'Protean')}</div>
    <a class="tab-search" data-tab="search" href="#/search" aria-label="Search protocols">${TAB_ICONS.search}<span>Search</span></a>
  </nav>`;
}

/** Which tab a view belongs to. */
function markTab(view: string) {
  const tab = view === 'topup' ? 'swap' : view.startsWith('chain-') || view === 'activity' || view === 'bychain' ? 'home' : view.startsWith('p-') ? 'search' : view === 'agent' ? 'agents' : view.startsWith('protean') ? 'protean' : view;
  document.querySelectorAll<HTMLElement>('[data-tab]').forEach((a) => {
    if (a.dataset.tab === tab) a.setAttribute('aria-current', 'page');
    else a.removeAttribute('aria-current');
  });
}

// ---- Search: find a protocol, see who can use it, or connect with a link ----

const PROTOCOL_KIND: Record<string, string> = {
  opinion: 'Prediction', hyperliquid: 'Perps',
  ref: 'Swaps', rhea: 'Lending', nearx: 'Staking',
  magiceden: 'NFTs', world: 'Prediction', olive: 'Options', justlend: 'Lending', sunswap: 'Swaps', tonstakers: 'Staking',
  evaa: 'Lending', 'xrpl-dex': 'Swaps', 'stellar-dex': 'Swaps', blend: 'Lending', nfts: 'NFTs', payments: 'Payments',
};
const KINDS = ['All', 'Lending', 'Swaps', 'Perps', 'Staking', 'NFTs', 'Prediction', 'Payments'];

const KIND_TINTS = ['var(--mv-sky)', 'var(--mv-success)', 'var(--mv-brass)', 'var(--mv-iris)', 'var(--mv-ink)', 'var(--mv-coral)'];
const chipStyle = (on: boolean) => (on ? { bg: 'var(--mv-ink)', color: 'var(--mv-paper)', border: 'var(--mv-ink)' } : { bg: 'transparent', color: 'var(--mv-ink)', border: 'var(--mv-line)' });

/** Search (the Search board): protocols by kind, or a pasted permission link. */
function searchInit() {
  const box = document.getElementById('search-screen');
  if (!box) return;
  let kind = 'All';
  let words = '';
  const data = () => {
    const rows = PROTOCOLS.filter((p) => (kind === 'All' || PROTOCOL_KIND[p.id] === kind) && (!words || `${p.name} ${p.chain} ${PROTOCOL_KIND[p.id]}`.toLowerCase().includes(words)));
    return {
      label: words || kind !== 'All' ? `${rows.length} found` : 'Popular',
      emptyHtml: rows.length ? '' : '<p style="margin: 14px 0; color: var(--mv-ink2); font-size: 14px">No protocol matches.</p>',
      filters: KINDS.map((label) => ({ label, ...chipStyle(label === kind) })),
      protocols: rows.map((p, i) => ({
        badge: p.name[0], tint: KIND_TINTS[KINDS.indexOf(PROTOCOL_KIND[p.id] ?? 'All') % KIND_TINTS.length], name: p.name, what: PROTOCOL_KIND[p.id] ?? '', chain: p.chain,
        href: `#/p-${p.id}`, rule: i < rows.length - 1 ? '1px solid var(--mv-line)' : '0',
      })),
    };
  };
  box.innerHTML = SCREENS.Search(data());
  const draw = () => {
    const t = document.createElement('div');
    t.innerHTML = SCREENS.Search(data());
    for (const id of ['proto-kinds', 'proto-label', 'proto-list']) document.getElementById(id)!.innerHTML = t.querySelector(`#${id}`)!.innerHTML;
  };
  const q = document.getElementById('proto-q') as HTMLInputElement;
  q.oninput = () => {
    const link = q.value.trim().match(/#\/connect\?r=[A-Za-z0-9_-]+$/);
    if (link) {
      q.value = '';
      location.hash = link[0];
      connectFromLink().catch((e) => status(`That permission link can't be used: ${(e as Error).message ?? e}`, 'error'));
      return;
    }
    words = q.value.trim().toLowerCase();
    draw();
  };
  document.getElementById('proto-kinds')!.onclick = (e) => {
    const b = (e.target as HTMLElement).closest<HTMLElement>('[data-kind]');
    if (!b) return;
    kind = b.dataset.kind!;
    draw();
  };
}

/** A page per protocol (the Protocol board), drawn by renderProtocols. */
function protocolViews(): string {
  return PROTOCOLS.map((p) => `<section class="view screen" data-view="p-${p.id}" id="p-${p.id}"></section>`).join('');
}

/** Draws each protocol's page, with the agents that can use it. */
function renderProtocols(rows: [string, Session][]) {
  const now = Date.now();
  const live = rows.filter(([, s]) => isLive(s, now));
  for (const p of PROTOCOLS) {
    const el = document.getElementById(`p-${p.id}`);
    if (!el) continue;
    const us = live.filter(([, s]) => p.access(s.grant).length);
    const kind = PROTOCOL_KIND[p.id] ?? '';
    let agentsHtml = '';
    if (us.length) {
      const t = document.createElement('div');
      t.innerHTML = SCREENS.Permissions({ newHref: '', waits: [], emptyHtml: '', grants: us.map((r) => grantCard(r, p.id, r[1].grant.caps.filter((c) => p.caps?.(c.asset, r[1].grant) ?? true).map((c) => plain(capShort(c))))) });
      const label = t.querySelector('#grants-label')!;
      label.textContent = 'Agents that can use it';
      label.removeAttribute('id');
      t.querySelector('#grant-list')!.removeAttribute('id');
      agentsHtml = label.outerHTML + t.querySelector('h2 + div')!.outerHTML;
    }
    el.innerHTML = SCREENS.Protocol({
      name: p.name, kind, tint: KIND_TINTS[KINDS.indexOf(kind || 'All') % KIND_TINTS.length], badge: p.name[0], about: p.about,
      site: `${p.chain} · verified by Marvii`, chains: [p.chain], ratesDisplay: 'none', rates: [], positionDisplay: 'none', position: '', positionUsd: '',
      ...(p.id === 'hyperliquid'
        ? { siteHref: '#/hyperliquid', siteAttrHtml: '', siteNote: 'Your spot and perps balances, and moving funds between them' }
        : { siteHref: location.hash, siteAttrHtml: 'data-off title="Not available yet"', siteNote: `Connect your wallet and use ${p.name} yourself` }),
      agentHref: '#/search', agentsHtml,
    });
    revokeButtons(el);
  }
}


/** Solana programs the extension knows (olive.rs, world.rs, magiceden.rs), by name. */
const SOL_PROGRAMS: Record<string, string> = {
  M2mx93ekt1fmXSVkTrUL9xVFHkmME8HTUi5Cyc5aF7K: 'Magic Eden NFT marketplace',
  xHLiWZQ6dPaw64JtygL1HkqPCRNBWKmmWwLUFv5PyKR: 'Olive options (mainnet)',
  DmG4uXAhnyoZ2ufV29v4NEhWrAMzjL4AoKJbUZpWFjJq: 'Olive options (devnet)',
  prediCtPZCttYMvm2W3PtxmMxLmT1dtN7riU6Cxh6tM: 'World prediction markets (mainnet)',
};

// ---- Permission links (near/sdk permissionLink): #/connect?r=<request> ----

function base58Bytes(s: string): Uint8Array {
  const A = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
  let n = 0n;
  for (const c of s) {
    const i = A.indexOf(c);
    if (i < 0) throw new Error('not base58');
    n = n * 58n + BigInt(i);
  }
  const hex = n.toString(16).padStart(2, '0');
  const body = (hex.length % 2 ? '0' : '') + hex;
  const lead = (s.match(/^1*/) ?? [''])[0].length;
  return Uint8Array.from(('00'.repeat(lead) + body).match(/../g)!.map((h) => parseInt(h, 16)));
}

/**
 * An app's request for a session key, from a permission link. The page
 * fills in the account's own addresses, then shows the grant on the usual
 * Confirm screen, which explains every part of it (or refuses to approve a
 * part it can't explain). The app's name is its own claim, shown as such.
 */
/** Marvii's published OutLayer modules (sha256 of the WASM build) that may
 *  hold agent keys, and OutLayer's contract, per network. */
const TEE_MODULES = ['551085926472e0a1236afa1c7461e63c87413496c63cf77645890e886433775b', '02954a8c512a5445eba70802579d7e6d09752c9d0ecc4d66b5cb237685927860', 'd6de908f4e974eaa1205a2523d05ccd31ac6a448694dac5313ebd30eab1d8543'];
const OUTLAYER: Record<string, string> = { testnet: 'outlayer.testnet' };

/**
 * Agents may hold their keys only inside Marvii's OutLayer module. The link
 * names the NEAR transaction of the OutLayer run that made the key; on NEAR
 * that run must be a call to OutLayer's contract running one of our modules
 * on `{"operation":"public_key"}`, and its result must be this key. (OutLayer
 * derives a different key per module and operator, so the run, not a list of
 * keys, is the proof.)
 */
async function checkTeeKey(publicKey: string, proof: { tx_hash?: string; sender?: string } | undefined) {
  const no = (why: string) => new Error(`this agent's key isn't held in Marvii's TEE module (${why}). Agents must keep their keys in OutLayer with OutLayerSigner`);
  const outlayer = OUTLAYER[cfg.chain_id];
  if (!outlayer) throw new Error('no TEE module is published for this network yet');
  if (!proof?.tx_hash || !proof.sender) throw no('the link has no key proof');
  if (!/^[1-9A-HJ-NP-Za-km-z]{43,44}$/.test(proof.tx_hash) || !/^[a-z0-9_.-]{2,64}$/.test(proof.sender)) throw no('bad key proof');
  const r = await fetch(cfg.rpc, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tx', params: { tx_hash: proof.tx_hash, sender_account_id: proof.sender, wait_until: 'FINAL' } }),
    signal: AbortSignal.timeout(20000),
  }).then((r) => r.json());
  const t = r.result?.transaction;
  if (!t) throw no('its OutLayer run was not found on NEAR');
  const fc = t.actions?.[0]?.FunctionCall;
  if (t.receiver_id !== outlayer || t.actions.length !== 1 || fc?.method_name !== 'request_execution') throw no('that transaction is not an OutLayer run');
  const args = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(fc.args), (c) => c.charCodeAt(0))));
  if (!TEE_MODULES.includes(args.source?.WasmUrl?.hash) || args.source?.WasmUrl?.build_target !== 'wasm32-wasip2') throw no('it ran a different module');
  if (args.input_data !== '{"operation":"public_key"}') throw no('that run did not make a key');
  const v = r.result.status?.SuccessValue;
  const out = v ? JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(v), (c) => c.charCodeAt(0)))) : null;
  if (out?.public_key !== publicKey) throw no('that run made a different key');
}

async function connectFromLink() {
  const m = location.hash.match(/^#\/connect\?r=([A-Za-z0-9_-]+)$/);
  if (!m) return;
  const b64 = m[1].replace(/-/g, '+').replace(/_/g, '/');
  const req = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(b64 + '='.repeat((4 - (b64.length % 4)) % 4)), (c) => c.charCodeAt(0))));
  window.history.replaceState(null, '', location.pathname + location.search + '#/agents');
  route();
  if (req.v !== 1) throw new Error('unknown request version');
  if (req.evm) {
    // An agent on an EVM chain: the account's own rules there (smart-ui.ts).
    const ctx = evmCtx();
    if (!ctx) throw new Error('sign in with your passkey first');
    const m = await import('./smart-ui');
    return m.evmFromLink(ctx, req);
  }
  if (!/^[0-9a-f]{64}$/.test(req.public_key ?? '')) throw new Error('bad agent key');
  if (!/^[a-z0-9_.-]{1,64}$/.test(req.key_id ?? '')) throw new Error('bad key name');
  const name = String(req.app?.name ?? '').slice(0, 64);
  if (!name) throw new Error('the app has no name');
  status('Checking where the agent key lives…');
  await checkTeeKey(req.public_key, req.key_proof);
  const days = Number(req.days ?? 7), idle = Number(req.idle_days ?? 3);
  if (!(days >= 1 && days <= 90 && idle >= 1 && idle <= 90)) throw new Error('lasting 1 to 90 days');
  if (typeof req.grant !== 'object' || req.grant === null) throw new Error('no permissions asked for');
  for (const k of ['public_key', 'label', 'expires_at_ms', 'inactivity_ms']) if (k in req.grant) throw new Error(`the link may not set ${k}`);
  let returnUrl: URL | null = null;
  if (req.return_url) {
    returnUrl = new URL(req.return_url);
    if (returnUrl.protocol !== 'https:' && returnUrl.hostname !== 'localhost') throw new Error('the return address must be https');
  }
  // The account's own addresses, as the request's placeholders name them.
  let text = JSON.stringify(req.grant);
  status('Loading your addresses…');
  const fill: Record<string, () => string> = {
    '{evm_self}': () => evmAddr.toLowerCase(),
    '{sol_self}': () => solana.address,
    '{ton_self}': () => ton.address,
    '{tron_self}': () => tron.address,
    '{stellar_self}': () => stellar.address,
    '{xrp_self}': () => xrp.address,
    '{xrp_pk}': () => {
      if (!xrp.key) return '';
      const xy = base58Bytes(xrp.key.replace(/^secp256k1:/, ''));
      return [xy[63] & 1 ? 3 : 2, ...xy.slice(0, 32)].map((b) => b.toString(16).padStart(2, '0')).join('');
    },
  };
  for (const [ph, val] of Object.entries(fill)) {
    if (!text.includes(ph)) continue;
    const v = await until(async () => val() || null, 30000);
    if (!v) throw new Error(`your ${ph.slice(1, -1).replace('_self', '').replace('_pk', '')} address didn't load; try again`);
    text = text.split(ph).join(v);
  }
  if (/\{[a-z_]+\}/.test(text)) throw new Error(`unknown placeholder ${text.match(/\{[a-z_]+\}/)![0]}`);
  const now = Date.now();
  const grant = {
    near_venues: [], evm_venues: [], near_recipients: [], evm_recipients: [], caps: [], queue_new_targets: false, hl_markets: [],
    ...JSON.parse(text),
    public_key: req.public_key, label: name, expires_at_ms: now + days * 86_400_000, inactivity_ms: idle * 86_400_000,
  };
  const args = JSON.stringify({ key_id: req.key_id, grant });
  // 0.01 NEAR up to 2 KB of grant; past that, its bytes (JSON is longer than
  // the stored form, so this covers it).
  const deposit = args.length <= 2048 ? 10n ** 22n : BigInt(args.length + 256) * 10n ** 19n;
  status('');
  const msg = core.call_message(cfg.chain_id, wallet, nonce(), createdAt(), cfg.extension, 'grant_session', args, deposit.toString(), 20n);
  confirm(msg, {
    app: { name, url: req.app?.url ? String(req.app.url) : '' },
    after: async () => {
      // Tells the relayer, which reads the session from the extension
      // before telling the app anything.
      await post(`${RELAYER}/connect`, { wallet, key_id: req.key_id }).catch(() => {});
      if (returnUrl) {
        returnUrl.searchParams.set('wallet', wallet);
        returnUrl.searchParams.set('key_id', req.key_id);
        setTimeout(() => (location.href = returnUrl!.toString()), 1500);
        return { title: 'Approved', note: `Taking you back to ${esc(returnUrl.host)}…` };
      }
      return { title: 'Approved', note: `<b>${esc(name)}</b> can now act within these limits. Revoke it any time.` };
    },
  });
}

/** A decode failure blocks approval instead of showing something partial. */
let blocked = false;
function explainSafe(receiver: string, a: Described['external'][0]['actions'][0], ctx: SignCtx = {}) {
  try {
    return explain(receiver, a, ctx);
  } catch (e) {
    blocked = true;
    return `<span class="error"><b>Don't approve:</b> ${esc((e as Error).message ?? e)}</span>`;
  }
}

type Described = {
  chain_id: string;
  signer_id: string;
  deadline: string;
  internal: { op: string; account_id?: string; enable?: boolean }[];
  external: { receiver_id: string; actions: { kind: string; method?: string; args?: any; deposit_yocto?: string; gas_tgas?: number; amount_yocto?: string }[] }[];
};

/** Plain words for a call, worked out from the decoded arguments. */
function explain(receiver: string, a: Described['external'][0]['actions'][0], ctx: SignCtx = {}): string {
  const { tx, solMessage, btcPlan, tronRaw, xrpTx, tonBoc, stellarTx, legacyPlan, adaPlan, hlTransfer, hlHypeToEvm } = ctx;
  if (a.kind === 'transfer') return `<b>Approve:</b> Send <b>${formatNear(a.amount_yocto!)} NEAR</b> to ${receiver.length > 32 ? copyable(receiver) : copyableName(receiver)} on NEAR`;
  if (a.kind !== 'function_call') return `<span class="error">Unrecognised action: ${esc(JSON.stringify(a))}</span>`;
  const ours = receiver === cfg.extension;
  if (ours && a.method === 'grant_session') {
    const g = a.args.grant;
    // Every part of a grant must be shown; a part this page can't explain
    // blocks approval (explainSafe turns the throw into a warning).
    const KNOWN = ['public_key', 'label', 'expires_at_ms', 'inactivity_ms', 'near_venues', 'evm_venues', 'near_recipients', 'evm_recipients', 'caps', 'queue_new_targets', 'hl_markets', 'evm_self', 'evm_nft_floor', 'utxo', 'sol', 'xrpl', 'stellar', 'tron', 'ton', 'aster', 'synthetix', 'opinion'];
    const unknown = Object.keys(g).filter((k) => !KNOWN.includes(k));
    if (unknown.length) throw new Error(`This grant has parts this page can't show you (${unknown.join(', ')})`);
    const list = (xs: string[], none: string) => (xs?.length ? xs.map((x) => copyable(String(x))).join(', ') : none);
    const sections: string[] = [];
    // Seaport listings moved to the smart account; the extension refuses a floor.
    if (g.evm_nft_floor && g.evm_nft_floor !== '0') throw new Error('This grant asks for Seaport listings, which the extension no longer signs');
    if (g.sol) {
      const venues = (g.sol.venues ?? []).map((v: any) => `${esc(SOL_PROGRAMS[v.program] ?? short(v.program))}${v.scope === v.program ? '' : ` (${esc(short(v.scope))})`}`);
      sections.push(`<li>On <b>Solana</b> (${copyable(g.sol.self_address)}): may use ${venues.length ? venues.join(', ') : 'no protocols'}; may pay ${list(g.sol.recipients, 'no one directly')}${g.sol.nft_floor && g.sol.nft_floor !== '0' ? `; may list NFTs on Magic Eden for no less than <b>${esc(fmtUnits(BigInt(g.sol.nft_floor), 9))} SOL</b>` : ''}. What protocols return comes back to that address.</li>`);
    }
    if (g.ton) sections.push(`<li>On <b>TON</b> (${copyable(g.ton.self_address)}): may pay ${list(g.ton.recipients, 'no one directly')}${g.ton.jettons?.length ? `; tokens ${g.ton.jettons.map((j: any) => copyable(j.master)).join(', ')}` : ''}${g.ton.evaa?.length ? `; may lend and borrow on EVAA (${g.ton.evaa.map((x: string) => copyable(x)).join(', ')})` : ''}${g.ton.nft ? '; may move your NFTs to the addresses listed' : ''}${g.ton.lst?.length ? `; may stake and unstake with Tonstakers (${g.ton.lst.map((l: any) => copyable(l.pool)).join(', ')}): tsTON and TON come back only to this address` : ''}</li>`);
    if (g.tron) sections.push(`<li>On <b>TRON</b> (${copyable(g.tron.self_address)}): may call ${(g.tron.venues ?? []).map((v: any) => `${esc(fnName(v.selector))} on ${TRON_NAMES[v.contract] ? `<b>${esc(TRON_NAMES[v.contract])}</b>` : copyable(v.contract)}`).join('; ') || 'nothing'}; may pay ${list(g.tron.recipients, 'no one directly')}${g.tron.nfts?.length ? `; may trade NFTs of ${list(g.tron.nfts, '')}` : ''}</li>`);
    if (g.xrpl) sections.push(`<li>On the <b>XRP Ledger</b> (${copyable(g.xrpl.self_address)}): ${[g.xrpl.dex && 'trade on its order book', g.xrpl.amm && 'use its AMM pools', g.xrpl.nft && 'trade NFTs'].filter(Boolean).join(', ') || 'payments only'}; assets ${list(g.xrpl.assets, 'XRP only')}; may pay ${list(g.xrpl.recipients, 'no one directly')}</li>`);
    if (g.stellar) sections.push(`<li>On <b>Stellar</b> (${copyable(g.stellar.self_address)}): ${[g.stellar.dex && 'trade on its order book', g.stellar.amm && 'use its AMM pools', g.stellar.blend?.length && `lend and borrow on Blend (${g.stellar.blend.map((x: string) => copyable(x)).join(', ')})`].filter(Boolean).join(', ') || 'payments only'}; assets ${list(g.stellar.assets, 'XLM only')}; may pay ${list(g.stellar.recipients, 'no one directly')}</li>`);
    const venues = [
      ...g.evm_venues.map((v: any) => `${esc(fnName(v.selector))} on ${POOLS[`${v.chain_id}:${String(v.to).toLowerCase()}`] ? `<b>${esc(POOLS[`${v.chain_id}:${String(v.to).toLowerCase()}`])}</b>` : esc(v.to)} (${esc(chainName(v.chain_id))})`),
      ...g.near_venues.map((v: any) => `call ${esc(v.method)} on ${esc(v.receiver_id)}`),
    ];
    const pays = [...g.evm_recipients, ...g.near_recipients].map(esc);
    return `${grantRequest(g, (ctx as any).app?.name ?? g.label, !!(ctx as any).app)}
      <details class="more"><summary>Details</summary>
      <p class="small"><b>Session key for "${esc(g.label)}"</b> (${esc(a.args.key_id)})</p>
      <ul class="small">
        <li>Agent key <span class="mono">${esc(g.public_key.slice(0, 16))}…</span></li>
        <li>May ${venues.length ? venues.join('; ') : 'call nothing'}</li>
        <li>May pay ${pays.length ? pays.join(', ') : 'no one directly'}</li>
        ${g.evm_self ? `<li>Results of those calls go only to your account ${copyable(g.evm_self)}</li>` : ''}
        ${(g.utxo ?? []).map((u: any) => `<li>May pay on <b>${esc(PAY_NAMES[u.chain] ?? u.chain)}</b>: ${u.recipients.length ? u.recipients.map((r: string) => copyable(utxoAddr(u.chain, r))).join(', ') : 'no one directly'}; change only to ${copyable(utxoAddr(u.chain, u.self_script))}</li>`).join('')}
        ${(g.hl_markets ?? []).map((m: any) => `<li>May trade <b>${esc(hlName(m.asset))}</b> on Hyperliquid testnet, at most <b>${esc(m.max_leverage)}x</b> leverage, signed by your account's EVM address</li>`).join('')}
        ${g.opinion ? `<li>May trade on <b>Opinion</b> from your Opinion Safe ${copyable(g.opinion.safe)} (BNB Chain), signed by your account's EVM address as its owner: orders, approving Opinion's exchange, redeeming resolved shares, and paying USDT out only to the addresses listed here; may also ask Opinion for an API key</li>` : ''}
        ${g.synthetix ? `<li>May trade on <b>Synthetix</b> perps (sub-account ${esc(g.synthetix.sub_account_id)} of ${copyable(g.synthetix.owner)}): ${(g.synthetix.markets ?? []).map((m: any) => `<b>${esc(m.symbol)}</b> up to <b>${esc(m.max_leverage)}x</b>`).join(', ') || 'no markets'}, orders signed by the trading key ${copyable(g.synthetix.trader)}; the manager key ${copyable(g.synthetix.manager)} may add or remove that trading key and withdraw only to ${copyable(g.synthetix.owner)}</li>` : ''}
        ${g.aster ? `<li>May trade on <b>Aster</b> perps: ${(g.aster.markets ?? []).map((m: any) => `<b>${esc(m.symbol)}</b> up to <b>${esc(m.max_leverage)}x</b>`).join(', ') || 'no markets'}, with limit orders only, signed by an agent key ${copyable(g.aster.agent)}; your account's EVM address may approve that agent for perps only, never withdrawals, for at most 90 days</li>` : ''}
        ${sections.join('')}
        <li>At most ${g.caps.length ? g.caps.map((c: any) => capWords(c.asset, c.daily)).join(', ') : 'nothing'} a day</li>
        <li>Until ${esc(new Date(g.expires_at_ms).toLocaleString())}, or after ${esc(Math.round(g.inactivity_ms / 86_400_000))} days unused</li>
        <li>${g.queue_new_targets ? '<span class="warn">May propose new recipients and contracts: each waits the delay, and you can cancel it</span>' : 'May not propose anything new'}</li>
      </ul></details>`;
  }
  if (receiver === cfg.signer && a.method === 'sign') {
    // The wallet asks the MPC network to sign for its EVM address. Show the
    // transaction, and only if the hash being signed is that transaction's.
    const req = a.args?.request;
    if (ctx.site) {
      // A site's request: shown only if the wallet asks for exactly the
      // hash or bytes this page decoded.
      const s = ctx.site;
      const want = s.path === 'tron' ? req?.domain_id === 0 && req.payload_v2?.Ecdsa === s.expect : req?.domain_id === 1 && req.payload_v2?.Eddsa === s.expect;
      if (req?.path !== s.path || !want) throw new Error('The signature request does not match what the site asked for');
      return `${s.html}${s.warn ? `<div class="warn small" style="margin-top: 6px">${esc(s.warn)}</div>` : ''}`;
    }
    if (req?.path === 'tron') {
      if (!tronRaw || req.domain_id !== 0) throw new Error('A TRON signature request with no transaction to show');
      const d = JSON.parse(core.describe_tron_raw(tronRaw));
      if (req.payload_v2?.Ecdsa !== d.txid) throw new Error('The signature request does not match the transaction shown');
      return `<b>Approve:</b> Send <b>${esc(fmtUnits(BigInt(d.sun), 6))} TRX</b> to ${copyable(d.to)} on TRON`;
    }
    if (req?.path === 'xrp') {
      if (!xrpTx || req.domain_id !== 0) throw new Error('An XRP signature request with no transaction to show');
      const d = JSON.parse(core.describe_xrp_tx(xrpTx));
      if (req.payload_v2?.Ecdsa !== d.signing_hash) throw new Error('The signature request does not match the transaction shown');
      const tag = d.destination_tag != null ? ` · destination tag ${esc(d.destination_tag)}` : '';
      return `<b>Approve:</b> Send <b>${esc(fmtUnits(BigInt(d.drops), 6))} XRP</b> to ${copyable(d.to)} on XRP<div class="small muted">Network fee ${esc(fmtUnits(BigInt(d.fee_drops), 6, 6))} XRP${tag}</div>`;
    }
    if (req?.path === 'stellar') {
      // Stellar: the key signs the transaction hash; show the transaction,
      // and only if the hash requested is its hash.
      if (!stellarTx || req.domain_id !== 1) throw new Error('A Stellar signature request with no transaction to show');
      const d = JSON.parse(core.describe_stellar(stellarTx));
      if (req.payload_v2?.Eddsa !== d.hash) throw new Error('The signature request does not match the payment shown');
      const memo = d.memo ? ` · memo "${esc(d.memo)}"` : '';
      const create = d.kind === 'stellar_create_account' ? ' (a new account: this send creates it)' : '';
      return `<b>Approve:</b> Send <b>${esc(fmtUnits(BigInt(d.stroops), 7))} XLM</b> to ${copyable(d.to)} on Stellar${create}<div class="small muted">Network fee ${esc(fmtUnits(BigInt(d.fee_stroops), 7, 7))} XLM${memo}</div>`;
    }
    if (req?.path === 'ton') {
      // TON: the key signs the wallet message's hash; show the message, and
      // only if the hash requested is its hash.
      if (!tonBoc || req.domain_id !== 1) throw new Error('A TON signature request with no message to show');
      const d = JSON.parse(core.describe_ton(tonBoc));
      if (req.payload_v2?.Eddsa !== d.signing_hash) throw new Error('The signature request does not match the payment shown');
      const note = d.comment ? ` · comment "${esc(d.comment)}"` : '';
      return `<b>Approve:</b> Send <b>${esc(fmtUnits(BigInt(d.nanotons), 9))} GRAM</b> to ${copyable(d.to)} on TON<div class="small muted">Network fee paid from the balance${note}</div>`;
    }
    if (req?.path === 'bitcoin' || req?.path === 'litecoin') {
      // Bitcoin and Litecoin: each input needs its own signature. Confirm
      // checks the set of hashes; here each must be one of the plan's, on
      // the plan's own chain.
      if (!btcPlan || req.domain_id !== 0) throw new Error('A signature request with no transaction to show');
      const d = JSON.parse(core.describe_bitcoin_plan(btcPlan));
      if (d.chain !== req.path) throw new Error('The signature request is for another chain');
      const c = UTXO_SEND[d.chain];
      const k = d.sighashes.indexOf(req.payload_v2?.Ecdsa);
      if (k < 0) throw new Error('The signature request does not match the transaction shown');
      const pays = d.pays.map((x: any) => `<b>${esc(fmtUnits(BigInt(x.sat), 8, 8))} ${c.sym}</b> to ${copyable(x.to)}`).join(', ');
      return `<b>Approve:</b> Send ${pays} on ${esc(c.name)}<div class="small muted">Network fee ${esc(fmtUnits(BigInt(d.fee_sat), 8, 8))} ${c.sym} · signature ${k + 1} of ${d.sighashes.length}</div>`;
    }
    if (req?.path in LEGACY_SEND) {
      // Dogecoin, Bitcoin Cash, Zcash: as for Bitcoin, one signature per
      // input, each one of the plan's hashes, on the plan's own chain.
      if (!legacyPlan || req.domain_id !== 0) throw new Error('A signature request with no transaction to show');
      const d = JSON.parse(core.describe_legacy_plan(legacyPlan));
      if (d.chain !== req.path) throw new Error('The signature request is for another chain');
      const c = LEGACY_SEND[d.chain];
      const k = d.sighashes.indexOf(req.payload_v2?.Ecdsa);
      if (k < 0) throw new Error('The signature request does not match the transaction shown');
      const pays = d.pays.map((x: any) => `<b>${esc(fmtUnits(BigInt(x.sat), 8, 8))} ${c.sym}</b> to ${copyable(x.to)}`).join(', ');
      return `<b>Approve:</b> Send ${pays} on ${esc(c.name)}<div class="small muted">Network fee ${esc(fmtUnits(BigInt(d.fee_sat), 8, 8))} ${c.sym} · signature ${k + 1} of ${d.sighashes.length}</div>`;
    }
    if (req?.path === 'cardano') {
      // Cardano: the key signs the body's hash; show the body, and only if
      // the hash requested is its hash.
      if (!adaPlan || req.domain_id !== 1) throw new Error('A Cardano signature request with no transaction to show');
      const d = JSON.parse(core.describe_cardano_plan(adaPlan));
      if (req.payload_v2?.Eddsa !== d.hash) throw new Error('The signature request does not match the transaction shown');
      const pays = d.pays.map((x: any) => `<b>${esc(fmtUnits(BigInt(x.lovelace), 6, 6))} ADA</b> to ${copyable(x.to)}`).join(', ');
      return `<b>Approve:</b> Send ${pays} on Cardano<div class="small muted">Network fee ${esc(fmtUnits(BigInt(d.fee_lovelace), 6, 6))} ADA</div>`;
    }
    if (req?.payload_v2?.Eddsa !== undefined) {
      // Solana: show the transfer, and only if the bytes being signed are it.
      if (!solMessage || req.path !== 'solana' || req.domain_id !== 1 || req.payload_v2.Eddsa !== solMessage) {
        throw new Error('The signature request does not match the transfer shown');
      }
      const d = JSON.parse(core.describe_solana_message(solMessage));
      return `<b>Approve:</b> Send <b>${esc(fmtUnits(BigInt(d.lamports), 9))} SOL</b> to ${copyable(d.to)} on Solana`;
    }
    if (hlTransfer) {
      // Hyperliquid spot↔perps: the digest is rebuilt here from the fields.
      const h = core.hl_transfer_hash(hlTransfer.amount, hlTransfer.to_perp, BigInt(hlTransfer.nonce));
      if (req?.path !== 'evm' || req.domain_id !== 0 || req.payload_v2?.Ecdsa !== h) throw new Error('The signature request does not match the transfer shown');
      return `<b>Approve:</b> Move <b>${esc(hlTransfer.amount)} USDC</b> from ${hlTransfer.to_perp ? 'spot to perps' : 'perps to spot'} on Hyperliquid testnet<div class="small muted">Within your own Hyperliquid account; nothing leaves it.</div>`;
    }
    if (hlHypeToEvm) {
      // HYPE from Hyperliquid to HyperEVM: a spotSend to HYPE's system address, fixed in core.
      const h = core.hl_hype_to_evm_hash(hlHypeToEvm.amount, BigInt(hlHypeToEvm.time));
      if (req?.path !== 'evm' || req.domain_id !== 0 || req.payload_v2?.Ecdsa !== h) throw new Error('The signature request does not match the transfer shown');
      return `<b>Approve:</b> Move <b>${esc(hlHypeToEvm.amount)} HYPE</b> from Hyperliquid to HyperEVM (testnet)<div class="small muted">It arrives at this account's own HyperEVM address; nothing leaves the account.</div>`;
    }
    if (!tx) return `<span class="error">A signature request with no transaction to show. Don't approve.</span>`;
    const d: EvmDescribed = JSON.parse(core.describe_evm_tx(tx));
    if (req?.path !== 'evm' || req?.payload_v2?.Ecdsa !== d.hash || req?.domain_id !== 0) {
      throw new Error('The signature request does not match the transaction shown');
    }
    return `<b>Approve:</b> ${explainEvm(d)}<div class="small muted">Gas limit ${esc(JSON.parse(tx).gas_limit)} · EVM nonce ${esc(JSON.parse(tx).nonce)}</div>`;
  }
  if (cfg.names && receiver === cfg.names && a.method === 'register' && a.deposit_yocto === '0') {
    return `<b>Take the name ${copyableName(`${a.args?.name}.${cfg.names}`)}</b> for this account. NEAR and tokens sent to it are forwarded here. It can't be changed later.`;
  }
  if (ours && a.method === 'cancel_queued') return `<b>Cancel queued request #${esc(a.args.id)}</b>. It will never run.`;
  if (ours && a.method === 'revoke_session') return `<b>Revoke the session key ${esc(a.args.key_id)}</b>. Its next request is refused.`;
  return `<span class="warn">Call ${esc(a.method)} on ${esc(receiver)}</span>${ours ? '' : ' <b class="error">(not the Marvii extension)</b>'}`;
}

/** What a Confirm sheet decodes alongside the message: the transaction each
 *  signature request must match. */
type SignCtx = { site?: SiteSign; tx?: string; solMessage?: string; btcPlan?: string; tronRaw?: string; xrpTx?: string; tonBoc?: string; stellarTx?: string; legacyPlan?: string; adaPlan?: string; hlTransfer?: { amount: string; to_perp: boolean; nonce: number }; hlHypeToEvm?: { amount: string; time: number } };

/** What a passkey action did, for the success card: a word, a line, and
 *  each transaction it made with a link to that chain's explorer. */
type Done = { title: string; note?: string; tx?: { chain: string; hash: string; href: string }[] };
/** What the last Send form asked for, for the Sent page ("25 NEAR", "to bob.near"). */
let lastSend: { amount: string; sym: string; to: string; chain: string; id: string } | null = null;
const sent = (chain: string, hash: string, href: string): Done => ({ title: 'Sent', tx: [{ chain, hash, href }] });
/** The card's word when an action has no `after`: what the message does. */
function defaultTitle(d: { internal: { op: string }[]; external: { actions: { method?: string }[] }[] }): string {
  if (d.internal.some((o) => o.op === 'add_extension')) return 'Moved';
  const m = d.external.flatMap((p) => p.actions.map((a) => a.method));
  if (m.includes('revoke_session')) return 'Revoked';
  if (m.some((x) => x === 'cancel_queued' || x === 'cancel')) return 'Cancelled';
  return 'Approved';
}
/** The success card: a green check, one word, and the transactions as
 *  explorer links. Closes on a tap outside, Done, Esc, or after 8 s. */
function success(r: Done) {
  document.getElementById('done')?.remove();
  const send = r.title === 'Sent' ? lastSend : null;
  lastSend = null;
  const el = document.createElement('div');
  el.id = 'done';
  el.className = 'backdrop full';
  if (send?.id && send.to) recentTo.add(send.id, send.to);
  const sub = 'font-size: 15px; color: var(--mv-ink2); margin-top: 4px';
  const u = send ? prices[send.sym.toUpperCase()] : undefined;
  const usd = send && u && Number(send.amount) > 0 ? ` · ≈ ${fmtUsd(Number(send.amount) * u)}` : '';
  const txs = r.tx ?? [];
  const steps = [
    { k: 'When', v: esc(whenText(Date.now())) },
    ...(send ? [{ k: 'Network', v: esc(send.chain) }] : []),
    ...txs.map((t) => ({
      k: txs.length === 1 ? 'Transaction' : `${t.chain} transaction`,
      v: t.href ? `<a target="_blank" rel="noopener" href="${esc(t.href)}">${esc(short(t.hash))} ↗</a>` : esc(short(t.hash)),
      link: !!t.href,
    })),
  ];
  el.innerHTML = `<div class="screen" role="status" aria-live="polite">${SCREENS.SendDone({
    title: r.title,
    bigHtml: (send ? `<div style="font-size: 30px; font-weight: 700; margin-top: 4px">${esc(`${send.amount} ${send.sym}`)}</div><div style="${sub}">to ${esc(shortTo(send.to))}${esc(usd)}</div>` : '') + (r.note ? `<div style="${sub}">${r.note}</div>` : ''),
    steps: steps.map((x, i) => ({ k: x.k, vHtml: x.v, color: (x as any).link ? 'var(--mv-iris)' : 'var(--mv-ink)', rule: i < steps.length - 1 ? '1px solid var(--mv-line)' : '0' })),
    secondary: 'View activity',
  })}</div>`;
  document.body.appendChild(el);
  function close() {
    el.remove();
    document.removeEventListener('keydown', key);
  }
  function key(ev: KeyboardEvent) {
    if (ev.key === 'Escape') close();
  }
  document.addEventListener('keydown', key);
  document.getElementById('done-ok')!.onclick = (e) => {
    e.preventDefault();
    close();
  };
  document.getElementById('done-activity')!.onclick = () => {
    activityAt = 0;
    close();
  };
}

/** The Passkey board's sheet alone; the page behind is the real one, dimmed. */
const passkeySheet = (d: Record<string, string>) => SCREENS.Passkey(d).replace(/^[\s\S]*?(<section role="dialog")/, '$1');

function confirm(msgJson: string, ctx: SignCtx & { onCancel?: () => void; pendingId?: number; app?: { name: string; url: string }; after?: (out: Outcome & { mpc_signature?: unknown }) => Promise<Done> } = {}) {
  const msg = core.normalize_request(msgJson);
  const d: Described = JSON.parse(core.describe_message(msg));
  blocked = false;
  if (ctx.btcPlan) {
    // Exactly one signature per input of the transaction shown, no more.
    const asked = d.external.flatMap((p) => p.actions.map((a) => a.args?.request?.payload_v2?.Ecdsa)).sort();
    const want = [...JSON.parse(core.describe_bitcoin_plan(ctx.btcPlan)).sighashes].sort();
    if (JSON.stringify(asked) !== JSON.stringify(want)) blocked = true;
  }
  if (ctx.legacyPlan) {
    const asked = d.external.flatMap((p) => p.actions.map((a) => a.args?.request?.payload_v2?.Ecdsa)).sort();
    const want = [...JSON.parse(core.describe_legacy_plan(ctx.legacyPlan)).sighashes].sort();
    if (JSON.stringify(asked) !== JSON.stringify(want)) blocked = true;
  }
  const m = document.getElementById('modal')!;
  const known = cfg.known_extensions ?? [];
  const ops = d.internal.map((o) => {
    if (o.op === 'add_extension' && o.account_id === cfg.extension) return `<li><b>Move to the current Marvii extension</b> <span class="mono small">${esc(short(o.account_id))}</span>. Your account keeps its address and funds.</li>`;
    if (o.op === 'remove_extension' && o.account_id && known.includes(o.account_id) && o.account_id !== cfg.extension) return `<li><b>Remove the older Marvii extension</b> <span class="mono small">${esc(short(o.account_id))}</span>. Agents added under it stop working; add them again.</li>`;
    return `<li class="error"><b>Changes the wallet itself:</b> ${esc(o.op)} ${esc(o.account_id ?? o.enable ?? '')}</li>`;
  });
  const calls = d.external.flatMap((p) =>
    p.actions.map(
      (a) => `<li>${explainSafe(p.receiver_id, a, ctx)}
        <details class="more"><summary>Technical details</summary>
          <div class="small muted">${a.deposit_yocto && a.deposit_yocto !== '0' ? `Attaches ${formatNear(a.deposit_yocto)} NEAR · ` : ''}${a.gas_tgas ? `${a.gas_tgas} TGas` : ''}</div>
          ${a.args === undefined ? '' : `<pre class="mono small">${esc(JSON.stringify(a.args, null, 2))}</pre>`}
        </details></li>`,
    ),
  );
  const lone = d.internal.length === 0 && d.external.length === 1 && d.external[0].actions.length === 1;
  const isRequest = lone && d.external[0].receiver_id === cfg.extension && d.external[0].actions[0].method === 'grant_session';
  // A request: one "Details" holding everything, the technical part included.
  const reqCall = () => {
    const a = d.external[0].actions[0];
    const tech = `<p class="small muted">${a.deposit_yocto && a.deposit_yocto !== '0' ? `Attaches ${formatNear(a.deposit_yocto)} NEAR · ` : ''}${a.gas_tgas ? `${a.gas_tgas} TGas` : ''}</p><pre class="mono small">${esc(JSON.stringify(a.args, null, 2))}</pre>`;
    const html = explainSafe(d.external[0].receiver_id, a, ctx);
    return html.endsWith('</ul></details>') ? html.slice(0, -'</details>'.length) + tech + '</details>' : html;
  };
  m.innerHTML = isRequest
    ? grantSheet(reqCall(), `Valid until ${esc(new Date(d.deadline).toLocaleTimeString())}. Decoded on this page from the exact message your passkey signs.`)
    : `<div class="backdrop" style="background: rgba(0,0,0,0.5)"><div class="sheet-screen">${passkeySheet({
      host: location.host,
      title: ctx.site ? `${ctx.site.url} asks you to sign` : ctx.app ? `${ctx.app.name} wants access to your account` : 'Confirm with your passkey',
      subHtml: ctx.site
        ? `On ${esc(ctx.site.chain)}, through WalletConnect. ${ctx.site.name !== ctx.site.url ? `It calls itself "${esc(ctx.site.name)}". ` : ''}Approve only if you asked for this on that site just now.`
        : ctx.app
        ? `${ctx.app.url ? `${esc(ctx.app.url)} · ` : ''}The name is the app's own claim: approve only if you started this.<div style="margin-top: 6px; color: var(--mv-success)">✓ Its key was made inside Marvii's TEE, checked on NEAR. No one, not even the app, can read it.</div>`
        : `Use your passkey for ${esc(document.getElementById('acct-name')?.textContent?.trim() || short(wallet))}`,
      signingHtml: `<ul class="signing-list">${[...ops, ...calls].join('') || '<li>Nothing</li>'}</ul>`,
      foot: `Valid until ${new Date(d.deadline).toLocaleTimeString()}. Decoded on this page from the exact message your passkey signs. Your device checks your face or fingerprint; it never leaves the device.`,
    })}</div></div>`;
  if (blocked) document.getElementById('yes')!.setAttribute('data-off', '');
  // A grant naming an Opinion Safe: approve only once that Safe is read on
  // BNB Chain and only this account's EVM address controls it.
  const og = d.external.flatMap((p) => p.actions).find((a) => a.method === 'grant_session' && a.args?.grant?.opinion)?.args.grant;
  if (og && !blocked) {
    blocked = true;
    const yes = m.querySelector<HTMLElement>('#yes')!;
    yes.setAttribute('data-off', '');
    const st = m.querySelector<HTMLElement>('#status');
    if (st) st.textContent = 'Checking your Opinion Safe on BNB Chain…';
    opinionSafeOk(String(og.opinion.safe), String(og.evm_self ?? '')).then((why) => {
      if (!document.body.contains(yes)) return;
      if (why) {
        if (st) st.innerHTML = `<span class="error">Can't approve: the Opinion Safe ${esc(short(String(og.opinion.safe)))} ${esc(why)}.</span>`;
        return;
      }
      if (st) st.textContent = '✓ Opinion Safe checked: only your EVM address controls it.';
      blocked = false;
      yes.removeAttribute('data-off');
    });
  }
  document.getElementById('no')!.onclick = (e) => {
    e.preventDefault();
    m.innerHTML = '';
    ctx.onCancel?.();
  };
  const gb = document.getElementById('grant-back');
  if (gb) gb.onclick = (e) => {
    e.preventDefault();
    m.innerHTML = '';
    ctx.onCancel?.();
  };
  document.getElementById('yes')!.onclick = async (e) => {
    e.preventDefault();
    if (blocked) return;
    let sent = false;
    try {
      busy('Waiting for your passkey…');
      const relay = signAndRelay(msg, ctx.pendingId);
      relay.then(() => busy('Confirming…')).catch(() => {});
      const out = await within(relay, 120000);
      sent = true;
      if (!out.ok) throw new Error('Refused on-chain: ' + JSON.stringify(out.failures));
      busy(ctx.after ? 'Sending…' : 'Confirming…');
      const done: Done = ctx.after ? await within(ctx.after(out), 90000) : { title: defaultTitle(d) };
      m.innerHTML = '';
      busy('Updating your wallet…');
      await backToWallet();
      busy(null);
      success({ ...done, tx: [{ chain: 'NEAR', hash: out.tx_hash, href: `https://testnet.nearblocks.io/txns/${out.tx_hash}` }, ...(done.tx ?? [])] });
    } catch (e) {
      busy(null);
      const msg = String((e as Error).message ?? e);
      if (msg === 'timeout') {
        // It may still land: go back to the wallet, where balances update.
        m.innerHTML = '';
        await backToWallet();
        status(sent ? 'Approved, still confirming. Your balances update when it lands.' : 'This is taking longer than usual. Check your balances in a minute.', 'info');
      } else if (!sent && /cancel|not ?allowed|abort|timed? ?out|operation either timed out/i.test(msg)) {
        passkeyFailed(m, () => document.getElementById('yes')?.click());
      } else {
        txFailed(m, defaultTitle(d), msg, sent);
      }
    }
  };
}

/** The New permission sheet around a grant's view. */
function grantSheet(inner: string, foot: string): string {
  return `
    <div class="backdrop full"><div class="screen tx-failed grant-sheet">
      ${UI.head('New permission', location.hash || '#/agents').replace('aria-label="Back"', 'id="grant-back" aria-label="Close"')}
      ${inner}
      <div style="margin: 24px 0 8px"><button type="button" class="board-btn" id="yes">Grant with passkey</button></div>
      <div style="text-align: center"><button type="button" class="link-btn" id="no">Not now</button></div>
      <p style="margin: 14px 0 28px; text-align: center; font-size: 12px; color: var(--mv-ink2)">${foot}</p>
      <div id="status" class="status"></div>
    </div></div>`;
}

/** A grant signed another way than a NEAR message (an EVM agent): the same
 *  sheet, passkey, waiting, success and failure screens as confirm(). `run`
 *  calls `sent()` once the passkey has signed and the operation is out. */
function confirmGrant(inner: string, foot: string, run: (sent: () => void) => Promise<Done>) {
  const m = document.getElementById('modal')!;
  m.innerHTML = grantSheet(inner, foot);
  const close = (e: Event) => (e.preventDefault(), (m.innerHTML = ''));
  document.getElementById('no')!.onclick = close;
  document.getElementById('grant-back')!.onclick = close;
  document.getElementById('yes')!.onclick = async (e) => {
    e.preventDefault();
    let out = false;
    try {
      busy('Waiting for your passkey…');
      const done = await within(run(() => ((out = true), busy('Confirming…'))), 180000);
      m.innerHTML = '';
      busy(null);
      success(done);
      drawPerms();
    } catch (err) {
      busy(null);
      const msg = String((err as Error).message ?? err);
      if (!out && /cancel|not ?allowed|abort|timed? ?out|operation either timed out/i.test(msg)) passkeyFailed(m, () => document.getElementById('yes')?.click());
      else txFailed(m, 'New permission', msg, out);
    }
  };
}

/** The passkey sheet was closed or timed out (the ErrPasskey board's dialog):
 *  nothing was signed. Try again re-opens the passkey; Cancel closes. */
function passkeyFailed(m: HTMLElement, again: () => void) {
  const sheet = m.querySelector<HTMLElement>('.sheet-screen, .sheet, .grant-sheet');
  if (!sheet) return;
  // The sheet stays underneath (its buttons keep their handlers); the
  // dialog covers it until Try again or Cancel.
  sheet.querySelector('.pk-fail')?.remove();
  sheet.classList.add('pk-failed');
  sheet.insertAdjacentHTML('beforeend', `<div class="pk-fail">${boardPart('ErrPasskey', 'section[role="dialog"]')}</div>`);
  const [retry, cancel] = Array.from(sheet.querySelectorAll<HTMLAnchorElement>('.pk-fail a'));
  retry.onclick = (e) => {
    e.preventDefault();
    sheet.querySelector('.pk-fail')?.remove();
    sheet.classList.remove('pk-failed');
    again();
  };
  cancel.onclick = (e) => {
    e.preventDefault();
    m.innerHTML = '';
  };
}

/** It didn't go through (the ErrTx board), with the reason as the chain gave it. */
function txFailed(m: HTMLElement, what: string, reason: string, sent: boolean) {
  const clean = reason.replace(/^Refused on-chain: /, 'Refused on-chain. ').slice(0, 400);
  m.innerHTML = `<div class="backdrop full"><div class="screen tx-failed">
<section style="text-align: center; padding-top: 40px">
<div style="width: 76px; height: 76px; margin: 0 auto; border-radius: 50%; background: rgba(255,107,94,0.16); color: var(--mv-warning); font-size: 34px; font-weight: 700; display: flex; align-items: center; justify-content: center">✕</div>
<div style="margin-top: 18px; font-size: 26px; font-weight: 700">Didn’t go through</div>
<div style="margin-top: 6px; font-size: 17px; color: var(--mv-ink2)">${esc(what)}</div>
</section>
${UI.notice(sent ? 'Check your balances before trying again' : 'Nothing was sent', esc(clean))}
${UI.label('Details')}${UI.card(UI.row('When', esc(new Date().toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }))) + UI.row('Network', 'NEAR') + UI.row('Signed with your passkey', sent ? 'Yes' : 'No', { last: true }))}
<div style="margin: 24px 0 28px"><button type="button" class="board-btn" id="fail-done">Done</button></div>
</div></div>`;
  document.getElementById('fail-done')!.onclick = () => (m.innerHTML = '');
}

if (import.meta.env.DEV) (window as any).__success = success;
main().catch((e) => render(`<section class="card"><h1>Marvii</h1><p class="error">${esc(e.message ?? e)}</p><p class="muted small">Is the relayer running at the configured address?</p></section>`));
