// Pieces of the New permission screen (the PermNew board), shared by every
// kind of grant: an agent on Hyperliquid and payments, or an agent on one
// of the EVM chains. Plain strings, no dependencies, so main.ts can load it
// up front; the EVM side (smart-ui.ts, which brings viem) loads on demand.

/** The EVM chains whose venues an agent can be allowed, with their venue kinds and listed tokens. */
export type EvmToken = { address: `0x${string}`; symbol: string; decimals: number };
export type EvmChain = { id: number; name: string; rpc: string; explorer: string; kinds: number[]; tokens: EvmToken[]; native: string };

/** Venue kinds a grant can name, in VenueTable order (contracts/src/VenueTable.sol). */
export const VENUES: Record<number, { name: string; what: string }> = {
  1: { name: 'Wrap the native coin', what: 'Wrap and unwrap' },
  2: { name: 'Aave V3', what: 'Lending: supply, borrow, repay, withdraw' },
  3: { name: 'Uniswap V3', what: 'Swaps' },
  4: { name: 'Venus', what: 'Lending markets' },
  5: { name: 'Venus BNB market', what: 'Lending' },
  6: { name: 'Venus collateral', what: 'Use supplied tokens as collateral' },
  7: { name: 'GMX', what: 'Perps' },
  16: { name: 'Uniswap', what: 'Swaps (Universal Router)' },
  21: { name: 'LFJ', what: 'Swaps' },
  23: { name: 'Tempo exchange', what: 'Stablecoin swaps' },
  28: { name: 'gTrade', what: 'Perps' },
  30: { name: 'Ostium', what: 'Perps' },
  33: { name: 'Hyperliquid', what: 'Trades from HyperEVM' },
  36: { name: 'Lido', what: 'Staking' },
  45: { name: 'Zora', what: 'Mints' },
  46: { name: 'Zora coins', what: 'Swaps' },
  49: { name: 'Seaport', what: 'NFT orders' },
  58: { name: 'Tempo Earn', what: 'Vault' },
};

// The testnet table's venues and listed tokens, per chain. Symbols and
// decimals read on-chain (symbol(), decimals()) on 28 December 2026.
const t = (address: `0x${string}`, symbol: string, decimals: number): EvmToken => ({ address, symbol, decimals });
export const EVM_CHAINS: EvmChain[] = [
  {
    id: 84532, name: 'Base Sepolia', rpc: 'https://sepolia.base.org', explorer: 'https://sepolia.basescan.org/address/', native: 'ETH',
    kinds: [1, 2, 3, 16, 45, 46, 49],
    tokens: [t('0x4200000000000000000000000000000000000006', 'WETH', 18), t('0xba50Cd2A20f6DA35D788639E581bca8d0B5d4D5f', 'USDC', 6), t('0x0a215D8ba66387DCA84B284D18c3B4ec3de6E54a', 'USDT', 6), t('0x54114591963CF60EF3aA63bEfD6eC263D98145a4', 'WBTC', 8), t('0xD171b9694f7A2597Ed006D41f7509aaD4B485c4B', 'cbETH', 18), t('0x810D46F9a9027E28F9B01F75E2bdde839dA61115', 'LINK', 18)],
  },
  {
    id: 11155111, name: 'Ethereum Sepolia', rpc: 'https://ethereum-sepolia-rpc.publicnode.com', explorer: 'https://sepolia.etherscan.io/address/', native: 'ETH',
    kinds: [1, 2, 3, 16, 36, 45, 46, 49],
    tokens: [t('0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14', 'WETH', 18), t('0x94a9D9AC8a22534E3FaCa9F4e7F2E2cf85d5E4C8', 'USDC (Aave)', 6), t('0xaA8E23Fb1079EA71e0a56F48a2aA51851D8433D0', 'USDT (Aave)', 6), t('0xFF34B3d4Aee8ddCd6F9AFFFB6Fe49bD371b8a357', 'DAI (Aave)', 18), t('0x29f2D40B0605204364af54EC677bD022dA425d03', 'WBTC (Aave)', 8), t('0xC558DBdd856501FCd9aaF1E62eae57A9F0629a3c', 'WETH (Aave)', 18), t('0xf8Fb3713D459D7C1018BD0A49D19b4C44290EBE5', 'LINK (Aave)', 18), t('0x88541670E55cC00bEEFD87eB59EDd1b7C511AC9a', 'AAVE', 18), t('0x6d906e526a4e2Ca02097BA9d0caA3c382F52278E', 'EURS (Aave)', 2), t('0xc4bF5CbDaBE595361438F8c6a187bDc330539c60', 'GHO', 18)],
  },
  {
    id: 421614, name: 'Arbitrum Sepolia', rpc: 'https://sepolia-rollup.arbitrum.io/rpc', explorer: 'https://sepolia.arbiscan.io/address/', native: 'ETH',
    kinds: [1, 2, 3, 7, 28, 30],
    tokens: [t('0x980B62Da83eFf3D4576C647993b0c1D7faf17c73', 'WETH', 18), t('0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d', 'USDC', 6), t('0x1dF462e2712496373A347f8ad10802a5E95f053D', 'WETH (Aave)', 18), t('0x3253a335E7bFfB4790Aa4C25C4250d206E9b9773', 'USDC.SG (GMX)', 6)],
  },
  {
    id: 11155420, name: 'OP Sepolia', rpc: 'https://sepolia.optimism.io', explorer: 'https://optimism-sepolia.blockscout.com/address/', native: 'ETH',
    kinds: [1, 2, 3],
    tokens: [t('0x4200000000000000000000000000000000000006', 'WETH', 18), t('0x5fd84259d66Cd46123540766Be93DFE6D43130D7', 'USDC', 6)],
  },
  {
    id: 97, name: 'BNB testnet', rpc: 'https://bsc-testnet-rpc.publicnode.com', explorer: 'https://testnet.bscscan.com/address/', native: 'BNB',
    kinds: [1, 3, 4, 5, 6],
    tokens: [t('0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd', 'WBNB', 18), t('0x16227D60f7a0e586C66B005219dfc887D13C9531', 'USDC (Venus)', 6), t('0xA11c8D9DC9b66E209Ef60F0C8D969D3CD988782c', 'USDT (Venus)', 6), t('0x98f7A83361F7Ac8765CcEBAB1425da6b341958a7', 'ETH (Venus)', 18), t('0xA808e341e8e723DC6BA0Bb5204Bafc2330d7B8e4', 'BTCB (Venus)', 18)],
  },
  {
    id: 43113, name: 'Avalanche Fuji', rpc: 'https://api.avax-test.network/ext/bc/C/rpc', explorer: 'https://testnet.snowtrace.io/address/', native: 'AVAX',
    kinds: [1, 2, 7, 21],
    tokens: [t('0x1D308089a2D1Ced3f1Ce36B1FcaF815b07217be3', 'WAVAX', 18), t('0x5425890298aed601595a70AB815c96711a31Bc65', 'USDC', 6), t('0x5E44db7996c682E92a960b65AC713a54AD815c6B', 'EURC', 6), t('0xd00ae08403B9bbb9124bB305C09058E32C39A48c', 'WAVAX (Aave)', 18), t('0x22913D4E21D44EF7662B118A6540450e25fE09a9', 'USDX', 18), t('0x3eBDeaA0DB3FfDe96E7a0DBBAFEC961FC50F725F', 'USDC (GMX)', 6)],
  },
  {
    id: 998, name: 'HyperEVM testnet', rpc: 'https://rpc.hyperliquid-testnet.xyz/evm', explorer: '', native: 'HYPE',
    kinds: [1, 33],
    tokens: [t('0x5555555555555555555555555555555555555555', 'WHYPE', 18)],
  },
];

const RULE = '1px solid var(--mv-line)';
const FONT = "'Geist Variable', sans-serif";
const MONO = "'Geist Mono Variable', monospace";

/** A section heading, as on the boards. */
export const label = (t: string) =>
  `<h2 style="margin: 18px 0 8px; font-size: 13px; color: var(--mv-ink2); font-weight: 600; text-transform: uppercase; letter-spacing: 0.04em">${t}</h2>`;
export const card = (inner: string, pad = '2px 16px') =>
  `<section style="background: var(--mv-surface); border: 1px solid var(--mv-line); border-radius: 22px; padding: ${pad}">${inner}</section>`;
export const lead = (t: string) => `<p style="margin: 8px 0 0; font-size: 14px; line-height: 1.5; color: var(--mv-ink2)">${t}</p>`;
export const note = (t: string, center = true) =>
  `<p style="margin: 10px 4px 0; font-size: 13px; line-height: 1.45; color: var(--mv-ink2); text-align: ${center ? 'center' : 'left'}">${t}</p>`;

/** The place chips under the title: where the new agent acts. */
export const chips = (items: { label: string; on: boolean; attr: string }[]) =>
  `<div style="display: flex; gap: 8px; overflow-x: auto; margin-top: 14px; padding-bottom: 2px">${items
    .map(
      (c) =>
        `<span role="button" tabindex="0" ${c.attr} style="flex: none; cursor: pointer; height: 32px; padding: 0 12px; border-radius: 999px; border: 1px solid ${c.on ? 'var(--mv-ink)' : 'var(--mv-line)'}; background: ${c.on ? 'var(--mv-ink)' : 'transparent'}; color: ${c.on ? 'var(--mv-paper)' : 'var(--mv-ink)'}; font-size: 13px; font-weight: 600; display: inline-flex; align-items: center">${c.label}</span>`,
    )
    .join('')}</div>`;

/** A text field in a card: small grey label over the value. */
export const field = (name: string, title: string, o: { value?: string; placeholder?: string; mono?: boolean; mode?: string; pattern?: string; required?: boolean; last?: boolean; max?: number } = {}) =>
  `<label style="display: block; padding: 10px 0; border-bottom: ${o.last ? '0' : RULE}"><span style="display: block; font-size: 13px; color: var(--mv-ink2)">${title}</span><input name="${name}" value="${o.value ?? ''}" placeholder="${o.placeholder ?? ''}" ${o.mode ? `inputmode="${o.mode}"` : ''} ${o.pattern ? `pattern="${o.pattern}"` : ''} ${o.required ? 'required' : ''} ${o.max ? `maxlength="${o.max}"` : ''} autocomplete="off" spellcheck="false" style="display: block; width: 100%; box-sizing: border-box; margin: 0; padding: 4px 0 0; background: none; border: 0; outline: none; color: var(--mv-ink); font: ${o.mono ? `14px ${MONO}` : `16px ${FONT}`}"></label>`;

/** A choice in a card, as the board's venue rows: box, name, and what it covers. */
export const tick = (name: string, value: string, title: string, what: string, o: { on?: boolean; last?: boolean } = {}) =>
  `<label class="mv-tick" style="display: flex; align-items: center; gap: 12px; padding: 10px 0; cursor: pointer; border-bottom: ${o.last ? '0' : RULE}"><input type="checkbox" name="${name}" value="${value}" ${o.on ? 'checked' : ''}><span class="mv-box" aria-hidden="true"></span><span style="flex: 1; min-width: 0"><span style="display: block; font-size: 15px; font-weight: 600; color: var(--mv-ink)">${title}</span>${what ? `<span style="display: block; font-size: 12px; color: var(--mv-ink2)">${what}</span>` : ''}</span></label>`;

/** A limit row, as on the board: what on the left, the amount on the right. */
export const limit = (name: string, title: string, o: { value?: string; placeholder?: string; unit?: string; mode?: string; pattern?: string; required?: boolean; last?: boolean; select?: string } = {}) =>
  `<label style="display: flex; align-items: center; justify-content: space-between; gap: 12px; padding: 10px 0; font-size: 14px; border-bottom: ${o.last ? '0' : RULE}"><span style="color: var(--mv-ink2)">${title}</span><span style="display: flex; align-items: center; gap: 6px">${
    o.select ??
    `<input name="${name}" value="${o.value ?? ''}" placeholder="${o.placeholder ?? '0'}" inputmode="${o.mode ?? 'decimal'}" ${o.pattern ? `pattern="${o.pattern}"` : ''} ${o.required ? 'required' : ''} autocomplete="off" style="width: 96px; box-sizing: border-box; margin: 0; padding: 6px 10px; border-radius: 999px; border: 0; background: var(--mv-line); outline: none; color: var(--mv-ink); text-align: right; font: 600 14px ${FONT}">`
  }${o.unit ? `<b style="font-size: 14px; color: var(--mv-ink); min-width: 0">${o.unit}</b>` : ''}</span></label>`;

/** A select styled as a limit's pill. */
export const pillSelect = (name: string, options: [string, string][], on?: string) =>
  `<select name="${name}" style="margin: 0; padding: 6px 12px; border-radius: 999px; border: 0; background: var(--mv-line); color: var(--mv-ink); font: 600 14px ${FONT}; outline: none">${options.map(([v, l]) => `<option value="${v}"${v === on ? ' selected' : ''}>${l}</option>`).join('')}</select>`;

/** The screen's buttons: the main one (iris) and a second one. */
export const primary = (title: string, id: string) => `<button type="submit" id="${id}" class="board-btn" style="margin-top: 18px">${title}</button>`;
export const secondary = (title: string, id: string) => `<button type="button" id="${id}" class="board-btn board-btn-2" style="margin-top: 10px">${title}</button>`;
export const NEVER = 'Changing your passkey, recovery or wallet always needs you.';
