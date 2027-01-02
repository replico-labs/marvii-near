/** Marvii as a WalletConnect wallet for TRON and Solana sites (SunX,
 *  World and the like): the site asks, this page shows exactly what it
 *  asks for, and the passkey approves each signature on its own.
 *
 *  The methods are the ones these sites call: SunX's TRON adapter
 *  (`tron_signMessage`, `tron_signTransaction`, chain `tron:0x2b6653dc`)
 *  and Solana's WalletConnect methods (`solana_signMessage`,
 *  `solana_signTransaction`, `solana_signAndSendTransaction`). Anything
 *  else is refused. Decoding lives here; signing and the review sheet live
 *  in main.ts, which passes the handlers in. */
import type { WalletKit as WalletKitT, WalletKitTypes } from '@reown/walletkit';
import { keccak256, toBytes, toHex } from 'viem';
import { b58decode, b58encode, sha256 } from './solana';

export const WC_PROJECT_ID: string = import.meta.env.VITE_WALLETCONNECT_PROJECT_ID ?? '';

export const TRON_CHAINS: Record<string, string> = { 'tron:0x2b6653dc': 'TRON', 'tron:0xcd8690dc': 'TRON Nile testnet' };
export const SOLANA_CHAINS: Record<string, string> = {
  'solana:5eykt4UsFv8P8NJdTREpY1vzqKqZKvdp': 'Solana',
  'solana:EtWTRABZaYq6iMfeYKouRu166VU2xqa1': 'Solana devnet',
};
export const SOLANA_RPC: Record<string, string> = {
  'solana:5eykt4UsFv8P8NJdTREpY1vzqKqZKvdp': 'https://api.mainnet-beta.solana.com',
  'solana:EtWTRABZaYq6iMfeYKouRu166VU2xqa1': 'https://api.devnet.solana.com',
};
const TRON_METHODS = ['tron_signMessage', 'tron_signTransaction'];
const SOLANA_METHODS = ['solana_signMessage', 'solana_signTransaction', 'solana_signAndSendTransaction'];

export const chainName = (c: string) => TRON_CHAINS[c] ?? SOLANA_CHAINS[c] ?? c;
export const isMainnet = (c: string) => c === 'tron:0x2b6653dc' || c === 'solana:5eykt4UsFv8P8NJdTREpY1vzqKqZKvdp';

const hex = (b: Uint8Array) => Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('');
const unhex = (s: string) => {
  const h = s.replace(/^0x/, '');
  if (h.length % 2 || /[^0-9a-f]/i.test(h)) throw new Error('not hex');
  return Uint8Array.from(h.match(/../g) ?? [], (x) => parseInt(x, 16));
};
const b64decode = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
const b64encode = (b: Uint8Array) => btoa(String.fromCharCode(...b));

// ---- TRON ----

/** TronWeb's signMessageV2 digest (hashMessage in TronWeb 6.5.3), the one
 *  SunX's server checks. */
export function tronMessageHash(text: string): string {
  const m = toBytes(text);
  return keccak256(new Uint8Array([...toBytes('\x19TRON Signed Message:\n'), ...toBytes(String(m.length)), ...m])).slice(2);
}

/** A protobuf reader for the few TRON fields we show. */
function pbFields(b: Uint8Array): { field: number; wire: number; value: bigint | Uint8Array }[] {
  const out: { field: number; wire: number; value: bigint | Uint8Array }[] = [];
  let i = 0;
  const varint = () => {
    let v = 0n, shift = 0n;
    for (;;) {
      if (i >= b.length) throw new Error('truncated');
      const x = b[i++];
      v |= BigInt(x & 0x7f) << shift;
      if (!(x & 0x80)) return v;
      shift += 7n;
      if (shift > 63n) throw new Error('varint too long');
    }
  };
  while (i < b.length) {
    const key = Number(varint());
    const field = key >> 3, wire = key & 7;
    if (wire === 0) out.push({ field, wire, value: varint() });
    else if (wire === 2) {
      const n = Number(varint());
      if (i + n > b.length) throw new Error('truncated');
      out.push({ field, wire, value: b.slice(i, i + n) });
      i += n;
    } else throw new Error('unexpected field type');
  }
  return out;
}

/** A TRON address from an ABI word (its last 20 bytes). */
export const tronWordAddress = (word: string) => b58check(new Uint8Array([0x41, ...unhex(word.slice(-40))]));
/** A TRON address from 21 bytes (0x41 ‖ 20). */
export const tronHexAddress = (h: string) => b58check(unhex(h));

const b58check = async (payload: Uint8Array) => {
  const h = await sha256(await sha256(payload));
  return b58encode(new Uint8Array([...payload, ...h.slice(0, 4)]));
};

export type TronTxInfo = {
  txid: string;
  kind: 'transfer' | 'call';
  owner: string;
  to: string;
  /** sun: the TRX sent (transfer amount or call value). */
  sun: bigint;
  /** 0x call data (calls only). */
  data: string;
  feeLimit: bigint;
  expiration: bigint;
};

/** Reads a transaction a site asks us to sign: the ID must be the hash of
 *  the raw bytes, and we read those bytes ourselves, never the site's JSON. */
export async function tronTx(tx: any): Promise<TronTxInfo> {
  const raw = unhex(String(tx?.raw_data_hex ?? ''));
  const txid = hex(await sha256(raw));
  if (tx?.txID && String(tx.txID).toLowerCase() !== txid) throw new Error('The transaction ID does not match its bytes');
  const f = pbFields(raw);
  const contracts = f.filter((x) => x.field === 11);
  if (contracts.length !== 1) throw new Error('Only one contract per transaction');
  if (f.some((x) => x.field === 10 && (x.value as Uint8Array).length)) throw new Error('Transactions with extra data are refused');
  if (f.some((x) => x.field === 9)) throw new Error('Transactions with a permission or auth list are refused');
  const num = (n: number) => (f.find((x) => x.field === n)?.value as bigint | undefined) ?? 0n;
  const c = pbFields(contracts[0].value as Uint8Array);
  const type = Number(c.find((x) => x.field === 1)?.value ?? 0n);
  if (c.some((x) => x.field === 5)) throw new Error('Transactions using another permission are refused');
  const any = pbFields(c.find((x) => x.field === 2)?.value as Uint8Array);
  const body = pbFields(any.find((x) => x.field === 2)?.value as Uint8Array);
  const bytes = (n: number) => (body.find((x) => x.field === n)?.value as Uint8Array | undefined) ?? new Uint8Array();
  const int = (n: number) => (body.find((x) => x.field === n)?.value as bigint | undefined) ?? 0n;
  const addr = async (b: Uint8Array) => (b.length === 21 && b[0] === 0x41 ? b58check(b) : Promise.reject(new Error('bad TRON address')));
  if (type === 1) {
    return { txid, kind: 'transfer', owner: await addr(bytes(1)), to: await addr(bytes(2)), sun: int(3), data: '0x', feeLimit: num(18), expiration: num(8) };
  }
  if (type === 31) {
    if (body.some((x) => x.field === 5 || x.field === 6)) throw new Error('Calls that send TRC-10 tokens are refused');
    return { txid, kind: 'call', owner: await addr(bytes(1)), to: await addr(bytes(2)), sun: int(3), data: toHex(bytes(4)), feeLimit: num(18), expiration: num(8) };
  }
  throw new Error(`This kind of TRON transaction (${type}) is refused`);
}

/** The TRON transaction WalletConnect carries, in either of its shapes. */
export const tronTxParam = (p: any) => p?.transaction?.transaction ?? p?.transaction;

// ---- Solana ----

function shortvec(b: Uint8Array, at: number): [number, number] {
  let v = 0, i = at, shift = 0;
  for (;;) {
    if (i >= b.length) throw new Error('truncated');
    const x = b[i++];
    v |= (x & 0x7f) << shift;
    if (!(x & 0x80)) return [v, i];
    shift += 7;
    if (shift > 14) throw new Error('bad length');
  }
}

export type SolTxInfo = {
  /** The bytes the signature covers. */
  message: Uint8Array;
  sigCount: number;
  /** Our signature's place among the signers. */
  slot: number;
  signatures: Uint8Array[];
  programs: string[];
  feePayer: string;
  signers: string[];
  version: 'legacy' | 'v0';
  lookups: number;
};

/** Reads a serialized transaction (base64, or base58 from older sites). */
export function solTx(serialized: string, me: string): SolTxInfo {
  let b: Uint8Array;
  try {
    b = b64decode(serialized);
  } catch {
    b = b58decode(serialized);
  }
  const [n, i0] = shortvec(b, 0);
  const signatures = Array.from({ length: n }, (_, k) => b.slice(i0 + 64 * k, i0 + 64 * (k + 1)));
  const message = b.slice(i0 + 64 * n);
  let i = 0;
  let version: 'legacy' | 'v0' = 'legacy';
  if (message[0] & 0x80) {
    if ((message[0] & 0x7f) !== 0) throw new Error('Unknown Solana transaction version');
    version = 'v0';
    i = 1;
  }
  const required = message[i];
  i += 3;
  const [nk, ik] = shortvec(message, i);
  i = ik;
  const keys = Array.from({ length: nk }, (_, k) => b58encode(message.slice(i + 32 * k, i + 32 * (k + 1))));
  i += 32 * nk + 32; // keys, then the recent blockhash
  if (required !== n) throw new Error('The signatures do not match the signers');
  const [ni, ii] = shortvec(message, i);
  i = ii;
  const programs: string[] = [];
  for (let k = 0; k < ni; k++) {
    const p = message[i++];
    if (p >= keys.length) throw new Error('A program outside the transaction');
    programs.push(keys[p]);
    const [na, ia] = shortvec(message, i);
    i = ia + na;
    const [nd, id] = shortvec(message, i);
    i = id + nd;
  }
  let lookups = 0;
  if (version === 'v0') {
    const [nl, il] = shortvec(message, i);
    lookups = nl;
    i = il;
    for (let k = 0; k < nl; k++) {
      i += 32;
      const [nw, iw] = shortvec(message, i);
      i = iw + nw;
      const [nr, ir] = shortvec(message, i);
      i = ir + nr;
    }
  }
  if (i !== message.length) throw new Error('The transaction has trailing bytes');
  const signers = keys.slice(0, required);
  const slot = signers.indexOf(me);
  if (slot < 0) throw new Error('This transaction is not for your account');
  return { message, sigCount: n, slot, signatures, programs: [...new Set(programs)], feePayer: keys[0], signers, version, lookups };
}

/** The transaction with our signature in its place, base64. */
export function solSigned(t: SolTxInfo, sig: Uint8Array): string {
  const sigs = t.signatures.map((s, k) => (k === t.slot ? sig : s));
  const head = [];
  let n = t.sigCount;
  do {
    let x = n & 0x7f;
    n >>= 7;
    if (n) x |= 0x80;
    head.push(x);
  } while (n);
  return b64encode(new Uint8Array([...head, ...sigs.flatMap((s) => [...s]), ...t.message]));
}

/** A message for `solana_signMessage`: readable text only, so it can never
 *  be a transaction's bytes. */
export function solText(param: string): string {
  const b = b58decode(param);
  const text = new TextDecoder('utf-8', { fatal: true }).decode(b);
  if (/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(text)) throw new Error('This message is not readable text');
  return text;
}

export { b58encode, b64encode, hex, unhex };

// ---- The WalletConnect client ----

export type Handlers = {
  addresses: () => { tron: string; solana: string };
  onProposal: (p: WalletKitTypes.SessionProposal, approve: () => Promise<void>, reject: () => Promise<void>) => void;
  /** Resolves with the JSON-RPC result, or throws to refuse. */
  onRequest: (site: { name: string; url: string; icon?: string }, chain: string, method: string, params: any) => Promise<unknown>;
  onChange: () => void;
};

let kit: InstanceType<typeof WalletKitT> | null = null;
// Loaded with the first connection, so the wallet page stays small.
let getSdkError: typeof import('@walletconnect/utils').getSdkError;
let starting: Promise<unknown> | null = null;

/** Starts the client once; later calls wait for the first. */
export function start(h: Handlers) {
  if (!WC_PROJECT_ID) return Promise.resolve(null);
  starting ??= boot(h).catch((e) => {
    starting = null;
    throw e;
  });
  return starting;
}

async function boot(h: Handlers) {
  const [{ Core }, { WalletKit }, utils] = await Promise.all([import('@walletconnect/core'), import('@reown/walletkit'), import('@walletconnect/utils')]);
  getSdkError = utils.getSdkError;
  const { buildApprovedNamespaces } = utils;
  const core = new Core({ projectId: WC_PROJECT_ID });
  kit = await WalletKit.init({
    core,
    metadata: { name: 'Marvii', description: 'Marvii wallet', url: location.origin, icons: [`${location.origin}/favicon.svg`] },
  });
  kit.on('session_proposal', (p) => {
    const { tron, solana } = h.addresses();
    let ns;
    try {
      ns = buildApprovedNamespaces({
        proposal: p.params,
        supportedNamespaces: {
          ...(tron ? { tron: { chains: Object.keys(TRON_CHAINS), methods: TRON_METHODS, events: [], accounts: Object.keys(TRON_CHAINS).map((c) => `${c}:${tron}`) } } : {}),
          ...(solana ? { solana: { chains: Object.keys(SOLANA_CHAINS), methods: SOLANA_METHODS, events: [], accounts: Object.keys(SOLANA_CHAINS).map((c) => `${c}:${solana}`) } } : {}),
        },
      });
    } catch {
      kit!.rejectSession({ id: p.id, reason: getSdkError('UNSUPPORTED_CHAINS') });
      return;
    }
    h.onProposal(
      p,
      async () => {
        await kit!.approveSession({ id: p.id, namespaces: ns });
        h.onChange();
      },
      async () => {
        await kit!.rejectSession({ id: p.id, reason: getSdkError('USER_REJECTED') });
      },
    );
  });
  kit.on('session_request', async (e) => {
    const s = kit!.getActiveSessions()[e.topic];
    const meta = s?.peer.metadata;
    const respond = (response: any) => kit!.respondSessionRequest({ topic: e.topic, response });
    const { method, params } = e.params.request;
    const allowed = [...TRON_METHODS, ...SOLANA_METHODS];
    if (!meta || !allowed.includes(method)) {
      await respond({ id: e.id, jsonrpc: '2.0', error: getSdkError('UNSUPPORTED_METHODS') });
      return;
    }
    try {
      const result = await h.onRequest({ name: meta.name, url: meta.url, icon: meta.icons?.[0] }, e.params.chainId, method, params);
      await respond({ id: e.id, jsonrpc: '2.0', result });
    } catch (err) {
      await respond({ id: e.id, jsonrpc: '2.0', error: { code: 5000, message: String((err as Error)?.message ?? err) } });
    }
  });
  kit.on('session_delete', () => h.onChange());
  h.onChange();
  return kit;
}

export async function pair(uri: string) {
  if (!kit) throw new Error("Site connections aren't set up on this page yet");
  if (!/^wc:[0-9a-f]{64}@2\?/.test(uri.trim())) throw new Error('That is not a WalletConnect link');
  await kit.pair({ uri: uri.trim() });
}

export const sessions = () => Object.values(kit?.getActiveSessions() ?? {});

export async function disconnect(topic: string) {
  if (kit) await kit.disconnectSession({ topic, reason: getSdkError('USER_DISCONNECTED') });
}
