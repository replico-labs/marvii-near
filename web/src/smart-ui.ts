// Agents on EVM chains, inside the Permissions screens: their cards in the
// list, the New permission form for an EVM chain, and an agent's page. The
// account is this passkey's Kernel account (src/smart.ts), one address on
// every chain; the user only sees "your address on <chain>".
//
// A grant's rules live on-chain in Marvii's VenuePolicy: which venues it
// may use, daily caps per token and who it may pay. The policy is the same
// bytecode at the same address on every chain, fixed at build time
// (VITE_VENUE_POLICY), so nobody can swap in another. One passkey tap per
// chain: the account is deployed with the first grant there.
//
// Loaded only when needed: it brings viem.

import { type Address, type Hex, encodeFunctionData, formatUnits, getAddress, isAddress, parseAbi, parseUnits } from 'viem';
import * as smart from './smart';
import * as P from './perm-ui';
import { SCREENS } from './screens';

/** The native coin in a grant's caps (VenuePolicy.NATIVE). */
const NATIVE: Address = '0x0000000000000000000000000000000000000000';

const policyEnv = import.meta.env.VITE_VENUE_POLICY as string | undefined;
export const VENUE_POLICY: Address | undefined = policyEnv && isAddress(policyEnv) ? getAddress(policyEnv) : undefined;
/** Marvii's own TEE agent's EVM address (the OutLayer module's `evm_address`), if built in. */
const teeEnv = import.meta.env.VITE_TEE_EVM_SIGNER as string | undefined;
const TEE_SIGNER: Address | undefined = teeEnv && isAddress(teeEnv) ? getAddress(teeEnv) : undefined;

type Cap = { token: Address; symbol: string; decimals: number; daily: string };
type Stored = { chainId: number; permissionId: Hex; label: string; signer: Address; summary: string[]; caps?: Cap[]; days?: number; at: number };

type Done = { title: string; note?: string; tx?: { chain: string; hash: string; href: string }[] };

export type EvmContext = {
  wallet: string;
  pk: smart.PasskeyKey & { key?: string };
  relayer: string;
  esc: (s: unknown) => string;
  tint: (name: string) => string;
  status: (msg: string, kind?: 'info' | 'error' | 'ok') => void;
  busy: (text: string | null) => void;
  success: (r: Done) => void;
  /** The New permission board's grant view and sheet (main.ts), shared with every other agent. */
  grantView: (v: { name: string; sub: string; linkNote: string; where: [string, string][]; refusedBy: string; limits: [string, string][] }) => string;
  confirmGrant: (inner: string, foot: string, run: (sent: () => void) => Promise<Done>) => void;
  sign: (challengeHex: string) => Promise<{ authenticatorData: string; clientDataJSON: string; signature: string }>;
};

const storeKey = (wallet: string) => `marvii.smart.sessions.${wallet}`;
const loadStored = (wallet: string): Stored[] => {
  try {
    return JSON.parse(localStorage.getItem(storeKey(wallet)) ?? '[]');
  } catch {
    return [];
  }
};
const saveStored = (wallet: string, list: Stored[]) => localStorage.setItem(storeKey(wallet), JSON.stringify(list));
const chainOf = (id: number) => P.EVM_CHAINS.find((c) => c.id === id);
const short = (a: string) => `${a.slice(0, 6)}…${a.slice(-4)}`;
const bundlerFor = (ctx: EvmContext, chain: number) => smart.rpcAt(`${ctx.relayer}/evm/${chain}/rpc`);
/** Only the wallet's first passkey owns the EVM account. */
const owner = (ctx: EvmContext) => !ctx.pk.key;
const cap1 = (s: string) => (s ? s[0].toUpperCase() + s.slice(1) : s);
/** A summary line's title and its detail ("Aave V3: Lending: supply…" → "Aave V3", "Lending: supply…"). */
const parts = (s: string): [string, string] => {
  const i = s.indexOf(': ');
  return i < 0 ? [s, ''] : [s.slice(0, i), s.slice(i + 2)];
};

export type EvmCard = Record<string, unknown> & { live: boolean; at: number };

/** Every EVM agent this browser granted, as the Permissions board's card data. */
export async function evmCards(ctx: EvmContext): Promise<EvmCard[]> {
  if (!owner(ctx)) return [];
  const byChain = new Map<number, Stored[]>();
  for (const s of loadStored(ctx.wallet)) byChain.set(s.chainId, [...(byChain.get(s.chainId) ?? []), s]);
  const out: EvmCard[] = [];
  await Promise.all(
    [...byChain].map(async ([id, ss]) => {
      const c = chainOf(id);
      if (!c) return;
      const rpc = smart.rpcAt(c.rpc);
      const account = await smart.accountAddress(rpc, ctx.pk).catch(() => null);
      const deployed = account ? await smart.isDeployed(rpc, account).catch(() => false) : false;
      for (const s of ss) {
        const live = deployed && account ? await smart.sessionInstalled(rpc, account, s.permissionId).catch(() => false) : false;
        out.push({
          live,
          at: s.at,
          href: `#/agent?evm=${id}:${s.permissionId}`,
          revokeHref: location.hash || '#/agents',
          revokeAttrHtml: live ? `data-evm-revoke="${id}:${s.permissionId}"` : 'data-gone',
          badge: (s.label[0] ?? 'A').toUpperCase(),
          tint: ctx.tint(s.label),
          name: s.label,
          kind: `Agent on ${c.name}`,
          used: '',
          limits: [...s.summary.slice(0, 3).map((x) => parts(x)[0]), live ? 'active' : 'ended'],
        });
      }
    }),
  );
  return out.sort((a, b) => b.at - a.at);
}

/** The New permission form for an EVM chain, drawn into `box` (below the screen's title and place chips). */
export async function drawEvmNew(ctx: EvmContext, box: HTMLElement, chainId: number) {
  const c = chainOf(chainId)!;
  const { esc } = ctx;
  const closed = `Agents on ${esc(c.name)} open once Marvii's rules contract is live there.`;
  if (!owner(ctx)) {
    box.innerHTML = P.note('Agents on EVM chains belong to the passkey this wallet was created with. Sign in with that one to add them.', false);
    return;
  }
  if (!VENUE_POLICY) {
    box.innerHTML = P.note(closed, false);
    return;
  }
  box.innerHTML = P.note('Checking the chain…');
  const rpc = smart.rpcAt(c.rpc);
  let account: Address, deployed: boolean, state: { paused: boolean } | null;
  try {
    account = await smart.accountAddress(rpc, ctx.pk);
    [deployed, state] = await Promise.all([smart.isDeployed(rpc, account), smart.policyState(rpc, VENUE_POLICY).catch(() => null)]);
  } catch (e) {
    box.innerHTML = P.note(`Couldn't reach ${esc(c.name)}: ${esc((e as Error).message)}`, false);
    return;
  }
  if (!state) {
    box.innerHTML = P.note(closed, false);
    return;
  }
  if (state.paused) {
    box.innerHTML = P.note('Marvii has paused agents on EVM chains for now. Your passkey still works for everything else.', false);
    return;
  }
  box.innerHTML = `<form id="evm-grant" novalidate>
${P.label('Who')}${P.card(
    P.field('label', 'Name', { value: 'Trading agent', max: 64 }) +
      P.field('signer', TEE_SIGNER ? "Agent's key · Marvii's agent, held in a secure enclave" : "Agent's key", { value: TEE_SIGNER ?? '', placeholder: '0x…', mono: true, last: true }),
  )}
${P.label('Where it can act')}${P.card(c.kinds.map((k, i) => P.tick('kind', String(k), esc(P.VENUES[k]?.name ?? `Venue ${k}`), `${esc(P.VENUES[k]?.what ?? '')} · ${esc(c.name)}`, { last: i === c.kinds.length - 1 })).join(''))}
${P.label('Limits, checked on-chain')}${P.card(
    P.limit('cap-native', 'Spend a day', { unit: esc(c.native) }) +
      c.tokens.map((tk, i) => P.limit(`cap-${i}`, 'Spend a day', { unit: esc(tk.symbol) })).join('') +
      P.limit('days', 'Ends if unused for', { value: '30', mode: 'numeric', unit: 'days', last: true }),
    '4px 16px',
  )}
${P.note('Empty means none of that token.', false)}
${P.label('Who it may pay')}${P.card(P.field('recipients', 'Addresses, comma-separated. Leave empty for only you.', { placeholder: '0x…', mono: true, last: true }))}
${P.primary('Review', 'evm-review')}
${P.note(P.NEVER)}
</form>`;
  const form = document.getElementById('evm-grant') as HTMLFormElement;
  form.onsubmit = (e) => {
    e.preventDefault();
    try {
      const f = new FormData(form);
      const signer = smart.checkAddress(String(f.get('signer')).trim());
      if (signer === account) throw new Error("The agent's key can't be your own address.");
      const kinds = f.getAll('kind').map(Number);
      let venues = 0n;
      for (const k of kinds) venues |= 1n << BigInt(k);
      const caps: smart.Grant['caps'] = [];
      const kept: Cap[] = [];
      const add = (token: Address, symbol: string, decimals: number, v: string) => {
        if (!v) return;
        caps.push({ token, dailySpend: parseUnits(v, decimals), dailyBorrow: 0n });
        kept.push({ token, symbol, decimals, daily: v });
      };
      add(NATIVE, c.native, 18, String(f.get('cap-native') ?? '').trim());
      c.tokens.forEach((tk, i) => add(tk.address, tk.symbol, tk.decimals, String(f.get(`cap-${i}`) ?? '').trim()));
      const recipients = String(f.get('recipients') ?? '').split(',').map((s) => s.trim()).filter(Boolean).map(smart.checkAddress);
      if (!kinds.length && !recipients.length) throw new Error('Choose at least one place it can act, or someone it may pay.');
      const days = Number(f.get('days'));
      if (!Number.isInteger(days) || days < 1 || days > 365) throw new Error('Ends if unused: 1 to 365 days.');
      const grant: smart.Grant = { venues, caps, recipients, perps: { maxOrderUsd: 0n, dailyUsd: 0n, maxLeverageBps: 0n } };
      smart.policyData(days * 86400, grant);
      const name = String(f.get('label')).trim().slice(0, 64) || 'Agent';
      ctx.status('');
      offer(ctx, c, account, deployed, { grant, days, signer, name, caps: kept, summary: summaryOf(kinds, kept, recipients, days) }, false);
    } catch (err) {
      ctx.status((err as Error).message, 'error');
    }
  };
}

type Ready = { grant: smart.Grant; days: number; signer: Address; name: string; caps: Cap[]; summary: string[] };

/** The grant on the New permission sheet, as every agent's is; the passkey installs it. */
function offer(ctx: EvmContext, c: P.EvmChain, account: Address, deployed: boolean, g: Ready, fromLink: boolean) {
  const kinds = g.summary.filter((s) => s.includes(': ') && !s.startsWith('Pay '));
  const where = kinds.map((s) => {
    const [name, what] = parts(s);
    return [name, `${cap1(what)} · ${c.name}`] as [string, string];
  });
  const pay = g.grant.recipients.length;
  const inner = ctx.grantView({
    name: g.name,
    sub: `wants to act for your address on ${c.name}`,
    linkNote: fromLink ? (g.signer === TEE_SIGNER ? "✓ Its key is Marvii's agent key, held in a secure enclave." : "Its key isn't Marvii's enclave key: only the limits below protect you.") : '',
    where,
    refusedBy: "Marvii's rules contract refuses it",
    limits: [
      ...g.caps.map((k) => ['Daily limit', ctx.esc(`${k.daily} ${k.symbol}`)] as [string, string]),
      ['Send funds to', pay ? `${pay} saved address${pay === 1 ? '' : 'es'}` : 'Only you'],
      ['Stops if unused for', `${g.days} day${g.days === 1 ? '' : 's'}`],
      ['Uses funds at', `<span class="mono">${ctx.esc(short(account))}</span>`],
      ['Network fee', 'Paid by Marvii'],
    ],
  });
  const foot = `${deployed ? '' : `Your address on ${ctx.esc(c.name)} is set up with this grant. `}Built on this page from your choices; your passkey signs exactly this.`;
  ctx.confirmGrant(inner, foot, async (sent) => {
    const rpc = smart.rpcAt(c.rpc);
    const permissionId = smart.newPermissionId();
    const nonce = await smart.validationNonce(rpc, account, deployed, permissionId);
    const callData = smart.installCall(account, permissionId, VENUE_POLICY!, smart.policyData(g.days * 86400, g.grant), g.signer, nonce);
    const bundler = bundlerFor(ctx, c.id);
    const hash = await smart.sendAsPasskey({ chainId: c.id, rpc, bundler, pk: ctx.pk, callData, sign: ctx.sign });
    sent();
    const r = await smart.waitForOp(bundler, hash);
    if (!r.success) throw new Error('It reached the chain but failed; nothing was granted.');
    saveStored(ctx.wallet, [...loadStored(ctx.wallet), { chainId: c.id, permissionId, label: g.name, signer: g.signer, summary: g.summary, caps: g.caps, days: g.days, at: Date.now() }]);
    return {
      title: 'Approved',
      note: `<b>${ctx.esc(g.name)}</b> can now act on ${ctx.esc(c.name)} within these limits. Its permission ID: <span class="mono">${permissionId}</span>`,
      tx: c.explorer ? [{ chain: c.name, hash: r.txHash, href: c.explorer.replace('/address/', '/tx/') + r.txHash }] : [],
    };
  });
}

/** A permission link for an EVM chain: `evm` names the chain, the agent's
 *  key, venue kinds from that chain's table, daily caps of listed tokens
 *  (decimal amounts; the zero address is the native coin), recipients and
 *  the days unused after which it stops. Checked here, then shown on the
 *  same sheet as any grant. */
export async function evmFromLink(ctx: EvmContext, req: any) {
  const e = req.evm;
  const name = String(req.app?.name ?? '').slice(0, 64);
  if (!name) throw new Error('the app has no name');
  const c = chainOf(Number(e.chain_id));
  if (!c) throw new Error('a chain Marvii has no rules for');
  if (!owner(ctx)) throw new Error("agents on EVM chains belong to this wallet's first passkey");
  if (!VENUE_POLICY) throw new Error(`Marvii's rules contract isn't live on ${c.name} yet`);
  const signer = smart.checkAddress(String(e.signer ?? ''));
  const kinds: number[] = (e.venues ?? []).map(Number);
  for (const k of kinds) if (!c.kinds.includes(k)) throw new Error(`venue ${k} isn't in ${c.name}'s table`);
  const days = Number(e.idle_days ?? 30);
  if (!Number.isInteger(days) || days < 1 || days > 365) throw new Error('stops if unused: 1 to 365 days');
  const caps: smart.Grant['caps'] = [];
  const kept: Cap[] = [];
  for (const x of e.caps ?? []) {
    const token = getAddress(String(x.token));
    const tk = token === NATIVE ? { address: NATIVE, symbol: c.native, decimals: 18 } : c.tokens.find((k) => k.address === token);
    if (!tk) throw new Error(`token ${token} isn't on Marvii's list for ${c.name}`);
    const daily = String(x.daily);
    caps.push({ token, dailySpend: parseUnits(daily, tk.decimals), dailyBorrow: 0n });
    kept.push({ token, symbol: tk.symbol, decimals: tk.decimals, daily });
  }
  const recipients = (e.recipients ?? []).map((r: string) => smart.checkAddress(String(r)));
  let venues = 0n;
  for (const k of kinds) venues |= 1n << BigInt(k);
  const grant: smart.Grant = { venues, caps, recipients, perps: { maxOrderUsd: 0n, dailyUsd: 0n, maxLeverageBps: 0n } };
  smart.policyData(days * 86400, grant);
  ctx.status('Checking the chain…');
  const rpc = smart.rpcAt(c.rpc);
  const account = await smart.accountAddress(rpc, ctx.pk);
  const [deployed, state] = await Promise.all([smart.isDeployed(rpc, account), smart.policyState(rpc, VENUE_POLICY)]);
  if (state.paused) throw new Error('Marvii has paused agents on EVM chains for now');
  if (signer === account) throw new Error("the agent's key can't be your own address");
  ctx.status('');
  offer(ctx, c, account, deployed, { grant, days, signer, name, caps: kept, summary: summaryOf(kinds, kept, recipients, days) }, true);
}

const summaryOf = (kinds: number[], caps: Cap[], recipients: Address[], days: number) => [
  ...kinds.map((k) => `${P.VENUES[k]?.name ?? `Venue ${k}`}: ${P.VENUES[k]?.what ?? ''}`),
  ...(caps.length ? caps.map((k) => `Spend up to ${k.daily} ${k.symbol} a day`) : ['No spending: it may not use your tokens']),
  ...recipients.map((r) => `Pay ${short(r)}: within the limits above`),
  `Ends after ${days} days unused`,
];

const policyReads = parseAbi(['function meterOf(uint8 kind, address token) pure returns (bytes32)', 'function usedToday(bytes32 id, address account, bytes32 meter) view returns (uint256)']);
const ethCall = (rpc: smart.Rpc, to: Address, data: Hex): Promise<Hex> => rpc('eth_call', [{ to, data }, 'latest']);

/** An EVM agent's page (the PermDetail board). `ref` is "<chain id>:<permission ID>". */
export async function drawEvmAgent(ctx: EvmContext, el: HTMLElement, ref: string) {
  const [id, pid] = ref.split(':');
  const s = loadStored(ctx.wallet).find((x) => x.chainId === Number(id) && x.permissionId === pid);
  const c = chainOf(Number(id));
  const off = { pauseHref: location.hash, pauseAttrHtml: 'data-off title="Not available yet"', editHref: location.hash, editAttrHtml: 'data-off title="Not available yet"' };
  if (!s || !c || !owner(ctx)) {
    el.innerHTML = SCREENS.PermDetail({ name: 'Agent', stateHtml: '', spent: '', barDisplay: 'none', spentPct: '0%', spentNote: 'This browser has no agent with that ID.', can: [], ...off, revokeHref: location.hash, revokeAttrHtml: 'data-gone' });
    return;
  }
  const rpc = smart.rpcAt(c.rpc);
  const caps = s.caps ?? [];
  const can = s.summary.map((t) => {
    const [name, what] = parts(t);
    return { name, what: cap1(what) };
  });
  const draw = (live: boolean | null, account: Address | null, spent: string, pct: number) => {
    el.innerHTML = SCREENS.PermDetail({
      name: s.label,
      stateHtml: live === null ? '' : live ? '<span style="font-size: 13px; color: var(--mv-success)">● Active</span>' : '<span style="font-size: 13px; color: var(--mv-warning)">● Ended</span>',
      spent: caps.length ? spent : 'No spending allowed', barDisplay: caps.length ? 'block' : 'none', spentPct: `${pct}%`,
      spentNote: `Resets at midnight UTC · ${c.name}${account ? ` · uses funds at ${short(account)}` : ''}`,
      can: can.map((x, i, a) => ({ ...x, rule: i < a.length - 1 ? '1px solid var(--mv-line)' : '0' })),
      ...off,
      revokeHref: location.hash, revokeAttrHtml: live ? `data-evm-revoke="${c.id}:${s.permissionId}"` : 'data-gone',
    });
    el.querySelectorAll<HTMLElement>('[data-evm-revoke]').forEach((b) => (b.onclick = (e) => (e.preventDefault(), revokeEvm(ctx, b.dataset.evmRevoke!))));
  };
  draw(null, null, '…', 0);
  const account = await smart.accountAddress(rpc, ctx.pk);
  const live = (await smart.isDeployed(rpc, account).catch(() => false)) && (await smart.sessionInstalled(rpc, account, s.permissionId).catch(() => false));
  draw(live, account, '…', 0);
  if (!caps.length || !VENUE_POLICY) return;
  try {
    const used = await Promise.all(
      caps.map(async (k) => {
        const meter = await ethCall(rpc, VENUE_POLICY!, encodeFunctionData({ abi: policyReads, functionName: 'meterOf', args: [1, k.token] }));
        const u = await ethCall(rpc, VENUE_POLICY!, encodeFunctionData({ abi: policyReads, functionName: 'usedToday', args: [`${s.permissionId}${'0'.repeat(56)}` as Hex, account, meter] }));
        return { k, u: BigInt(u) };
      }),
    );
    const { k, u } = used.find((x) => x.u > 0n) ?? used[0];
    const capUnits = parseUnits(k.daily, k.decimals);
    draw(live, account, `${formatUnits(u, k.decimals)} of ${k.daily} ${k.symbol}`, capUnits ? Math.min(100, Number((u * 100n) / capUnits)) : 0);
  } catch {
    /* the page stays as drawn */
  }
}

/** Revoke with the passkey: the account removes the agent's key at once. */
export async function revokeEvm(ctx: EvmContext, ref: string) {
  const [id, pid] = ref.split(':');
  const c = chainOf(Number(id));
  const s = loadStored(ctx.wallet).find((x) => x.chainId === Number(id) && x.permissionId === pid);
  if (!c || !s) return;
  try {
    ctx.busy('Waiting for your passkey…');
    const rpc = smart.rpcAt(c.rpc);
    const account = await smart.accountAddress(rpc, ctx.pk);
    const bundler = bundlerFor(ctx, c.id);
    const hash = await smart.sendAsPasskey({ chainId: c.id, rpc, bundler, pk: ctx.pk, callData: smart.revokeCall(account, s.permissionId), sign: ctx.sign });
    ctx.busy('Confirming…');
    const r = await smart.waitForOp(bundler, hash);
    if (!r.success) throw new Error('The revoke reached the chain but failed.');
    ctx.busy(null);
    location.hash = '#/agents';
    ctx.success({ title: 'Revoked', note: `<b>${ctx.esc(s.label)}</b> can no longer act on ${ctx.esc(c.name)}.`, tx: c.explorer ? [{ chain: c.name, hash: r.txHash, href: c.explorer.replace('/address/', '/tx/') + r.txHash }] : [] });
  } catch (e) {
    ctx.busy(null);
    ctx.status((e as Error).message, 'error');
  }
}
