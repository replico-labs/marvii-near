// Agents on Solana, inside the Permissions screens, as smart-ui.ts does for
// EVM: their cards in the list, the New permission form for Solana, an
// agent's page and revoke. The account is this passkey's Swig wallet
// (src/solana.ts, docs/solana.md): the passkey owns it on-chain, and each
// agent is an Ed25519 key that Swig limits on-chain. The relayer pays every
// fee (/solana/relay), so the user needs no SOL for fees.
//
// The wallet's ID comes from the passkey's key, so the page finds it again
// on any device. If someone else already took that ID, the page moves to the
// next one (up to eight).
//
// A grant: daily limits in SOL and USDC, who it may pay (Swig's destination
// limits: once listed, every payment must go to a listed address), and on
// mainnet the venues it may use (Jupiter, Jito, Kamino). Swig refuses any
// token leaving the account without a limit for it, so anything not chosen
// here stays put. The user adds SOL through the existing Solana send form.

import * as sol from './solana';
import * as P from './perm-ui';
import { SCREENS } from './screens';
import type { EvmContext } from './smart-ui';

export type SolContext = EvmContext & { fundSolana?: (to: string) => void };

const RPC = 'https://api.devnet.solana.com';
const EXPLORER = 'https://explorer.solana.com';
const CLUSTER = '?cluster=devnet';
const LAMPORTS = 1_000_000_000n;
const DAY_SLOTS = 216_000n; // about a day
const MAINNET = RPC.includes('mainnet');
/** Venues stay closed until Marvii's Solana rules program checks each call
 *  (docs/solana-policy.md): allowing a program through Swig alone allows any
 *  call to it, capped only by the daily limits. */
const VENUES_OPEN = false;
/** USDC on devnet: a 6-decimal SPL mint (checked on-chain 31 December 2026; Circle's
 *  docs, which name it, weren't reachable to confirm). Mainnet: Circle's USDC. */
const USDC = MAINNET ? 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v' : '4zMMC9srt5Ri5X14GAgXhaHii3GnPAEERYPJgZJDncDU';
const USDC_DECIMALS = 6;
/** Venues an agent may use, mainnet only (the programs the NEAR extension's Solana rules name). */
const VENUES = [
  { id: 'jupiter', name: 'Jupiter', what: 'Token swaps', programs: ['JUP6LkbZbjS1jKKwapdHNy74zcZ3tLUZoi5QNyVTaV4'] },
  { id: 'jito', name: 'Jito', what: 'Liquid staking: SOL for JitoSOL', programs: ['SPoo1Ku8WFXoNDMHPsrGSTSG1Y47rzgn41SLUNakuHy'] },
  { id: 'kamino', name: 'Kamino', what: 'Lending', programs: ['KLend2g3cP87fffoy8q1mQqGKjrxjC8boSyAYavgmjD'] },
];

type Stored = { swig: string; wallet: string; roleId: number; agent: string; label: string; daily: string; usdc?: string; recipients?: string[]; venues?: string[]; at: number };

const storeKey = (wallet: string) => `marvii.sol.agents.${wallet}`;
const loadStored = (wallet: string): Stored[] => {
  try {
    return JSON.parse(localStorage.getItem(storeKey(wallet)) ?? '[]');
  } catch {
    return [];
  }
};
const saveStored = (wallet: string, list: Stored[]) => localStorage.setItem(storeKey(wallet), JSON.stringify(list));
const owner = (ctx: SolContext) => !ctx.pk.key;
const short = (a: string) => `${a.slice(0, 4)}…${a.slice(-4)}`;
const fromHex = (h: string) => Uint8Array.from(h.match(/../g) ?? [], (x) => parseInt(x, 16));
const toHex = (b: Uint8Array) => [...b].map((x) => x.toString(16).padStart(2, '0')).join('');

async function rpc<T>(method: string, params: unknown[]): Promise<T> {
  const r = await fetch(RPC, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }) });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.result as T;
}
const slot = async () => BigInt(await rpc<number>('getSlot', [{ commitment: 'confirmed' }]));
const accountData = async (a: string) => {
  const v = (await rpc<{ value: { data: [string, string] } | null }>('getAccountInfo', [a, { encoding: 'base64', commitment: 'confirmed' }])).value;
  return v ? Uint8Array.from(atob(v.data[0]), (c) => c.charCodeAt(0)) : null;
};

/** The passkey's key, compressed (33 bytes), as Swig stores it; the page keeps it as 04 ‖ x ‖ y. */
function passkeyKey(ctx: SolContext): Uint8Array {
  if (!/^04[0-9a-f]{128}$/i.test(ctx.pk.publicKey)) throw new Error('not an uncompressed P-256 key');
  const xy = fromHex(ctx.pk.publicKey.slice(2));
  return Uint8Array.from([xy[63]! & 1 ? 3 : 2, ...xy.slice(0, 32)]);
}

type Found = { id: Uint8Array; swig: string; wallet: string; created: boolean; counter: number; roles: sol.Role[] };

/** This passkey's Swig wallet: the first ID that is ours or still free. */
async function findWallet(ctx: SolContext): Promise<Found> {
  const key = passkeyKey(ctx);
  const keyHex = toHex(key);
  for (let n = 0; n < 8; n++) {
    const id = await sol.sha256(new Uint8Array([...new TextEncoder().encode('marvii-swig-v1'), ...key, n]));
    const [swig] = await sol.swigAddress(id);
    const [wallet] = await sol.walletAddress(swig);
    const data = await accountData(swig);
    if (!data) return { id, swig, wallet, created: false, counter: 0, roles: [] };
    const { roles } = sol.parseWallet(data);
    if (roles[0]?.key === keyHex) return { id, swig, wallet, created: true, counter: roles[0].counter ?? 0, roles };
  }
  throw new Error('No free Solana wallet ID for this passkey.');
}

let payerCache = '';
async function payer(ctx: SolContext): Promise<string> {
  if (payerCache) return payerCache;
  const r = await fetch(`${ctx.relayer}/solana/payer`);
  const j = await r.json();
  if (!r.ok || !j.payer) throw new Error(j.error ?? 'Solana is not set up on the relayer');
  return (payerCache = j.payer);
}

/** Sends instructions through the relayer (the fee payer) and waits for them. */
async function relay(ctx: SolContext, feePayer: string, ixs: sol.Instruction[]): Promise<string> {
  const { value } = await rpc<{ value: { blockhash: string } }>('getLatestBlockhash', [{ commitment: 'confirmed' }]);
  const { message } = sol.compileMessage(feePayer, ixs, value.blockhash);
  const r = await fetch(`${ctx.relayer}/solana/relay`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ message: btoa(String.fromCharCode(...message)) }) });
  const j = await r.json();
  if (!r.ok) throw new Error(typeof j.error === 'string' ? j.error : `Solana refused it: ${JSON.stringify(j.error)}`);
  const sig = j.signature as string;
  for (let i = 0; i < 40; i++) {
    await new Promise((res) => setTimeout(res, 2000));
    const s = await rpc<{ value: ({ err: unknown; confirmationStatus: string } | null)[] }>('getSignatureStatuses', [[sig]]);
    const st = s.value[0];
    if (st?.err) throw new Error('It reached Solana but failed; nothing changed.');
    if (st && st.confirmationStatus !== 'processed') return sig;
  }
  throw new Error('Solana has not confirmed it yet; check again in a minute.');
}

/** The passkey's WebAuthn assertion over a Swig message hash. */
async function assertion(ctx: SolContext, hash: Uint8Array): Promise<sol.Assertion> {
  const a = await ctx.sign(toHex(hash));
  return { authenticatorData: fromHex(a.authenticatorData), clientDataJSON: new TextEncoder().encode(a.clientDataJSON), signature: fromHex(a.signature) };
}

const txLink = (sig: string) => [{ chain: 'Solana', hash: sig, href: `${EXPLORER}/tx/${sig}${CLUSTER}` }];

/** A decimal amount in base units, or null when empty. */
function units(text: string, decimals: number, what: string): bigint | null {
  const t = text.trim();
  if (!t) return null;
  if (!new RegExp(`^\\d+(\\.\\d{1,${decimals}})?$`).test(t) || Number(t) <= 0) throw new Error(`${what}: an amount like 0.01.`);
  const [whole, frac = ''] = t.split('.');
  return BigInt(whole) * 10n ** BigInt(decimals) + BigInt(frac.padEnd(decimals, '0'));
}
const unitsText = (n: bigint, decimals: number) => (Number(n) / 10 ** decimals).toFixed(decimals).replace(/\.?0+$/, '');

/** What a grant allows, in the words its card and page show. */
function rulesOf(s: Pick<Stored, 'daily' | 'usdc' | 'recipients' | 'venues'>): { name: string; what: string }[] {
  const pay = s.recipients?.length ? `only to ${s.recipients.length} saved address${s.recipients.length === 1 ? '' : 'es'}` : 'to anyone';
  return [
    ...(s.daily ? [{ name: 'Send SOL', what: `Up to ${s.daily} SOL a day, ${pay}` }] : []),
    ...(s.usdc ? [{ name: 'Send USDC', what: `Up to ${s.usdc} USDC a day, ${pay}` }] : []),
    ...VENUES.filter((v) => s.venues?.includes(v.id)).map((v) => ({ name: v.name, what: `${v.what}, within the limits above` })),
    { name: 'Lasts', what: 'Until you revoke it' },
  ];
}

const lamportsText = (n: bigint) => {
  const s = (Number(n) / 1e9).toFixed(9).replace(/\.?0+$/, '');
  return `${s} SOL`;
};

// ---- The list --------------------------------------------------------------------------

export type SolCard = Record<string, unknown> & { live: boolean; at: number };

/** Every Solana agent this browser granted, as the Permissions board's card data. */
export async function solCards(ctx: SolContext): Promise<SolCard[]> {
  if (!owner(ctx)) return [];
  const list = loadStored(ctx.wallet);
  if (!list.length) return [];
  const live = new Map<string, sol.Role[]>();
  await Promise.all(
    [...new Set(list.map((s) => s.swig))].map(async (swig) => {
      const d = await accountData(swig).catch(() => null);
      live.set(swig, d ? sol.parseWallet(d).roles : []);
    }),
  );
  return list
    .map((s) => {
      const on = (live.get(s.swig) ?? []).some((r) => r.id === s.roleId && r.key === s.agent);
      return {
        live: on,
        at: s.at,
        href: `#/agent?sol=${s.roleId}:${s.agent}`,
        revokeHref: location.hash || '#/agents',
        revokeAttrHtml: on ? `data-sol-revoke="${s.roleId}:${s.agent}"` : 'data-gone',
        badge: (s.label[0] ?? 'A').toUpperCase(),
        tint: ctx.tint(s.label),
        name: s.label,
        kind: 'Agent on Solana',
        used: '',
        limits: [...rulesOf(s).slice(0, 2).map((r) => r.name), on ? 'active' : 'ended'],
      };
    })
    .sort((a, b) => b.at - a.at);
}

// ---- New permission ----------------------------------------------------------------------

/** The New permission form for Solana, drawn into `box`. */
export async function drawSolNew(ctx: SolContext, box: HTMLElement) {
  if (!owner(ctx)) {
    box.innerHTML = P.note('Agents on Solana belong to the passkey this wallet was created with. Sign in with that one to add them.', false);
    return;
  }
  box.innerHTML = P.note('Checking Solana…');
  let found: Found, feePayer: string;
  try {
    [found, feePayer] = await Promise.all([findWallet(ctx), payer(ctx)]);
  } catch (e) {
    box.innerHTML = P.note(`Agents on Solana aren't available right now: ${ctx.esc((e as Error).message)}`, false);
    return;
  }
  const venues = MAINNET && VENUES_OPEN
    ? `${P.label('Where it can act')}${P.card(VENUES.map((v, i) => P.tick('venue', v.id, ctx.esc(v.name), `${ctx.esc(v.what)} · Solana`, { on: false, last: i === VENUES.length - 1 })).join(''))}`
    : P.note('Swaps, staking and lending (Jupiter, Jito, Kamino) open once Marvii\'s Solana rules check each call.', false);
  box.innerHTML = `<form id="sol-grant" novalidate>
${P.label('Who')}${P.card(
    P.field('label', 'Name', { value: 'Payments agent', max: 64 }) + P.field('agent', "Agent's key (a Solana address)", { mono: true, placeholder: 'Base58 address', last: true }),
  )}
${venues}
${P.label('Limits, checked on-chain')}${P.card(
    P.limit('daily', 'Spend a day', { value: '0.01', unit: 'SOL', mode: 'decimal' }) + P.limit('usdc', 'Spend a day', { unit: 'USDC', mode: 'decimal', last: true }),
    '4px 16px',
  )}
${P.note('Empty means none of that token. Anything else in your account stays put.', false)}
${P.label('Who it may pay')}${P.card(P.field('recipients', 'Addresses, comma-separated. Leave empty for anyone, within the limits.', { placeholder: 'Base58 address', mono: true, last: true }))}
${P.primary('Review', 'sol-review')}
${P.note(P.NEVER)}
</form>`;
  const form = document.getElementById('sol-grant') as HTMLFormElement;
  form.onsubmit = (e) => {
    e.preventDefault();
    try {
      const f = new FormData(form);
      const isAddress = (a: string) => {
        try {
          sol.pubkey(a);
          return true;
        } catch {
          return false;
        }
      };
      const agent = String(f.get('agent')).trim();
      if (!isAddress(agent)) throw new Error("The agent's key must be a Solana address.");
      const own = [found.swig, found.wallet, feePayer];
      if (own.includes(agent)) throw new Error("The agent's key can't be one of your own accounts.");
      const daily = units(String(f.get('daily') ?? ''), 9, 'SOL a day');
      const usdc = units(String(f.get('usdc') ?? ''), USDC_DECIMALS, 'USDC a day');
      if (!daily && !usdc) throw new Error('Set a daily limit in SOL or USDC.');
      const recipients = [...new Set(String(f.get('recipients') ?? '').split(',').map((x) => x.trim()).filter(Boolean))];
      for (const r of recipients) {
        if (!isAddress(r)) throw new Error(`Not a Solana address: ${r}`);
        if (own.includes(r)) throw new Error('A recipient can\'t be one of your own accounts.');
      }
      if (recipients.length > 8) throw new Error('At most 8 recipients.');
      const venues = f.getAll('venue').map(String);
      if (venues.length && recipients.length) throw new Error('With a list of who it may pay, it can only make payments: swaps and the other venues pay other accounts. Choose one or the other.');
      const name = String(f.get('label')).trim().slice(0, 64) || 'Agent';
      ctx.status('');
      offer(ctx, found, feePayer, {
        agent, name, daily, usdc, recipients, venues,
        dailyText: daily ? unitsText(daily, 9) : '',
        usdcText: usdc ? unitsText(usdc, USDC_DECIMALS) : '',
      });
    } catch (err) {
      ctx.status((err as Error).message, 'error');
    }
  };
}

type Ready = { agent: string; name: string; daily: bigint | null; usdc: bigint | null; dailyText: string; usdcText: string; recipients: string[]; venues: string[] };

/** The grant as Swig permissions. */
async function permissionsOf(g: Ready): Promise<sol.Permission[]> {
  const w = DAY_SLOTS;
  const out: sol.Permission[] = [];
  if (g.daily) {
    out.push({ kind: 'solRecurringLimit', amount: g.daily, window: w });
    for (const r of g.recipients) out.push({ kind: 'solRecurringDestinationLimit', destination: r, amount: g.daily, window: w });
    out.push({ kind: 'program', programId: sol.SYSTEM_PROGRAM });
  }
  if (g.usdc) {
    out.push({ kind: 'tokenRecurringLimit', mint: USDC, amount: g.usdc, window: w });
    for (const r of g.recipients) out.push({ kind: 'tokenRecurringDestinationLimit', mint: USDC, destination: await sol.tokenAccount(r, USDC), amount: g.usdc, window: w });
    out.push({ kind: 'program', programId: sol.TOKEN_PROGRAM });
  }
  if (g.venues.length) out.push({ kind: 'program', programId: sol.ASSOCIATED_TOKEN_PROGRAM });
  for (const v of VENUES.filter((x) => g.venues.includes(x.id))) for (const p of v.programs) out.push({ kind: 'program', programId: p });
  // Each program once.
  const seen = new Set<string>();
  return out.filter((p) => p.kind !== 'program' || (!seen.has(p.programId) && (seen.add(p.programId), true)));
}

function offer(ctx: SolContext, found: Found, feePayer: string, g: Ready) {
  const pay = g.recipients.length;
  const inner = ctx.grantView({
    name: g.name,
    sub: 'wants to act for you on Solana',
    linkNote: '',
    where: [
      ...(g.daily || g.usdc ? [['Payments', `Send ${[g.daily && 'SOL', g.usdc && 'USDC'].filter(Boolean).join(' and ')} · Solana`] as [string, string]] : []),
      ...VENUES.filter((v) => g.venues.includes(v.id)).map((v) => [v.name, `${v.what} · Solana`] as [string, string]),
    ],
    refusedBy: 'Your Solana account refuses it',
    limits: [
      ...(g.daily ? [['Daily limit', ctx.esc(`${g.dailyText} SOL`)] as [string, string]] : []),
      ...(g.usdc ? [['Daily limit', ctx.esc(`${g.usdcText} USDC`)] as [string, string]] : []),
      ['Send funds to', pay ? `${pay} saved address${pay === 1 ? '' : 'es'}` : 'Anyone, within the limits'],
      ['Lasts', 'Until you revoke it'],
      ['Uses funds at', `<span class="mono">${ctx.esc(short(found.wallet))}</span>`],
      ['Network fee', 'Paid by Marvii'],
    ],
  });
  const foot = `${found.created ? '' : 'Your Solana agent account is set up with this grant. '}Built on this page from your choices; your passkey signs exactly this.`;
  ctx.confirmGrant(inner, foot, async (sent) => {
    const key = passkeyKey(ctx);
    const ixs: sol.Instruction[] = [];
    if (!found.created) ixs.push((await sol.createWallet({ id: found.id, payer: feePayer, passkey: key })).ix);
    const op = sol.addAgent({ swig: found.swig, payer: feePayer, agent: g.agent, permissions: await permissionsOf(g), actingRole: 0, slot: await slot(), counter: found.counter + 1, passkey: key });
    ixs.push(...(await op.finish(await assertion(ctx, op.hash))));
    sent();
    const sig = await relay(ctx, feePayer, ixs);
    const roles = sol.parseWallet((await accountData(found.swig))!).roles;
    const role = roles.filter((r) => r.key === g.agent).pop();
    if (!role) throw new Error('Solana confirmed it, but the agent is not on the account.');
    saveStored(ctx.wallet, [
      ...loadStored(ctx.wallet),
      { swig: found.swig, wallet: found.wallet, roleId: role.id, agent: g.agent, label: g.name, daily: g.dailyText, usdc: g.usdcText || undefined, recipients: g.recipients, venues: g.venues, at: Date.now() },
    ]);
    return {
      title: 'Approved',
      note: `<b>${ctx.esc(g.name)}</b> can now act on Solana within these limits, from <span class="mono">${ctx.esc(found.wallet)}</span>. Add funds to that address from the agent's page.`,
      tx: txLink(sig),
    };
  });
}

// ---- An agent's page and revoke ------------------------------------------------------------

/** A Solana agent's page (the PermDetail board). `ref` is "<role id>:<agent key>". */
export async function drawSolAgent(ctx: SolContext, el: HTMLElement, ref: string) {
  const [id, agent] = ref.split(':');
  const s = loadStored(ctx.wallet).find((x) => x.roleId === Number(id) && x.agent === agent);
  const off = { pauseHref: location.hash, pauseAttrHtml: 'data-off title="Not available yet"', editHref: location.hash, editAttrHtml: 'data-off title="Not available yet"' };
  if (!s || !owner(ctx)) {
    el.innerHTML = SCREENS.PermDetail({ name: 'Agent', stateHtml: '', spent: '', barDisplay: 'none', spentPct: '0%', spentNote: 'This browser has no agent with that ID.', can: [], ...off, revokeHref: location.hash, revokeAttrHtml: 'data-gone' });
    return;
  }
  const can = rulesOf(s);
  const draw = (live: boolean | null, spent: string, pct: number, balance = '') => {
    el.innerHTML = SCREENS.PermDetail({
      name: s.label,
      stateHtml: live === null ? '' : live ? '<span style="font-size: 13px; color: var(--mv-success)">● Active</span>' : '<span style="font-size: 13px; color: var(--mv-warning)">● Ended</span>',
      spent,
      barDisplay: 'block',
      spentPct: `${pct}%`,
      spentNote: `Resets about a day after it starts · Solana · uses funds at ${short(s.wallet)}${balance ? ` · holds ${balance}` : ''}`,
      can: can.map((x, i, a) => ({ ...x, rule: i < a.length - 1 ? '1px solid var(--mv-line)' : '0' })),
      ...off,
      revokeHref: location.hash,
      revokeAttrHtml: live ? `data-sol-revoke="${s.roleId}:${s.agent}"` : 'data-gone',
    });
    el.querySelectorAll<HTMLElement>('[data-sol-revoke]').forEach((b) => (b.onclick = (e) => (e.preventDefault(), revokeSol(ctx, b.dataset.solRevoke!))));
    if (live && ctx.fundSolana) {
      // Add SOL from the wallet's own Solana address, through its Send form.
      const add = document.createElement('p');
      add.style.cssText = 'text-align: center; margin: 12px 0 0';
      add.innerHTML = `<a href="${location.hash}" data-sol-fund class="link-btn">Add SOL to this account</a><br><span class="small muted mono">${ctx.esc(s.wallet)}</span>`;
      el.append(add);
      (el.querySelector('[data-sol-fund]') as HTMLElement).onclick = (e) => (e.preventDefault(), ctx.fundSolana!(s.wallet));
    }
  };
  draw(null, '…', 0);
  const [d, bal] = await Promise.all([accountData(s.swig).catch(() => null), rpc<{ value: number }>('getBalance', [s.wallet, { commitment: 'confirmed' }]).catch(() => null)]);
  const balance = bal ? lamportsText(BigInt(bal.value)) : '';
  const role = d ? sol.parseWallet(d).roles.find((r) => r.id === s.roleId && r.key === s.agent) : undefined;
  if (!role) return draw(false, s.daily ? `0 of ${s.daily} SOL` : `0 of ${s.usdc} USDC`, 0, balance);
  const perms = sol.readPermissions(role.permissions);
  const meter = (k: 'sol' | 'usdc') => {
    const p = perms.find((x) => (k === 'sol' ? x.kind === 'solRecurringLimit' : x.kind === 'tokenRecurringLimit' && x.mint === USDC)) as { amount: bigint } | undefined;
    const left = perms.left.get(k === 'sol' ? 'sol' : USDC);
    return p && left !== undefined ? { cap: p.amount, used: p.amount - left, decimals: k === 'sol' ? 9 : USDC_DECIMALS, sym: k === 'sol' ? 'SOL' : 'USDC' } : null;
  };
  const ms = [meter('sol'), meter('usdc')].filter((x): x is NonNullable<typeof x> => !!x);
  const m = ms.find((x) => x.used > 0n) ?? ms[0];
  if (!m) return draw(true, 'No spending allowed', 0, balance);
  draw(true, `${unitsText(m.used, m.decimals) || '0'} ${m.sym} of ${unitsText(m.cap, m.decimals)} ${m.sym}`, m.cap ? Math.min(100, Number((m.used * 100n) / m.cap)) : 0, balance);
}

/** How long this browser's assertions are, learned from the last one (RemoveAuthorityV1 signs its payload length). */
const sizesKey = 'marvii.sol.assertion';
function guessSizes(): [number, number] {
  const s = localStorage.getItem(sizesKey);
  if (s) return JSON.parse(s);
  const cd = JSON.stringify({ type: 'webauthn.get', challenge: 'x'.repeat(43), origin: location.origin, crossOrigin: false });
  return [37, cd.length];
}

/** Revoke with the passkey: Swig removes the agent's key at once. */
export async function revokeSol(ctx: SolContext, ref: string) {
  const [id, agent] = ref.split(':');
  const s = loadStored(ctx.wallet).find((x) => x.roleId === Number(id) && x.agent === agent);
  if (!s) return;
  try {
    const feePayer = await payer(ctx);
    const key = passkeyKey(ctx);
    let sizes = guessSizes();
    let ixs: sol.Instruction[] | null = null;
    // The signed data holds the assertion's length; if this browser's differs
    // from the guess, sign once more with the real length.
    for (let tries = 0; tries < 2 && !ixs; tries++) {
      ctx.busy('Waiting for your passkey…');
      const found = await findWallet(ctx);
      const op = sol.removeAgent({
        swig: s.swig,
        payer: feePayer,
        remove: s.roleId,
        actingRole: 0,
        slot: await slot(),
        counter: found.counter + 1,
        passkey: key,
        payloadLength: sol.passkeyPayloadLength(sizes[0], sizes[1]),
      });
      const a = await assertion(ctx, op.hash);
      sizes = [a.authenticatorData.length, a.clientDataJSON.length];
      localStorage.setItem(sizesKey, JSON.stringify(sizes));
      ixs = await op.finish(a).catch(() => null);
    }
    if (!ixs) throw new Error("Your passkey's answer changed size twice; try again.");
    ctx.busy('Confirming…');
    const sig = await relay(ctx, feePayer, ixs);
    ctx.busy(null);
    location.hash = '#/agents';
    ctx.success({ title: 'Revoked', note: `<b>${ctx.esc(s.label)}</b> can no longer act on Solana.`, tx: txLink(sig) });
  } catch (e) {
    ctx.busy(null);
    ctx.status((e as Error).message, 'error');
  }
}
