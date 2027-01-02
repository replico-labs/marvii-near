// The passkey's wallet on Solana: a Swig wallet (docs/solana.md) whose root
// authority is this wallet's passkey (P-256, checked by Solana's secp256r1
// precompile), with agents as Ed25519 authorities limited on-chain.
//
// Our own client, not Swig's SDK: only the four instructions we use (create,
// add an agent, remove an agent, sign), encoded from the program's source
// (anagrambuild/swig-wallet at 42f1662, the code we deploy). Their SDK
// (Apache-2.0) is kept only as a test oracle: scripts/src/check-swig-client.ts
// checks these bytes against it, and runs the whole flow on devnet.
//
// Passkey operations use the program's "raw clientDataJSON" WebAuthn form
// (R1AuthenticationKind 2): the page sends authenticatorData and the
// browser's clientDataJSON as they are, and the program checks that the
// challenge is its own message hash and that the type is webauthn.get. The
// message hash covers the instruction's data, every account it names (with
// its signer and writable flags), the slot and the passkey's counter, so the
// relayer that pays the fee can't change any of it.
//
// Pure functions only (no network): the page and the scripts both use it.

import { keccak256 } from 'viem';

// ---- Addresses ----------------------------------------------------------------

/** Swig's own deployment (devnet and mainnet). Ours replaces it once deployed. */
export const SWIG_PROGRAM = 'swigypWHEksbC64pWKwah1WTeh9JXwx8H1rJHLdbQMB';
export const SYSTEM_PROGRAM = '11111111111111111111111111111111';
export const INSTRUCTIONS_SYSVAR = 'Sysvar1nstructions1111111111111111111111111';
export const SECP256R1_PROGRAM = 'Secp256r1SigVerify1111111111111111111111111';
export const TOKEN_PROGRAM = 'TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA';
export const ASSOCIATED_TOKEN_PROGRAM = 'ATokenGPvbdGVxr1b2hvZbsiqW5xWH25efTNsLJA8knL';

// ---- Bytes ------------------------------------------------------------------------

const B58 = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';

export function b58encode(bytes: Uint8Array): string {
  let n = 0n;
  for (const b of bytes) n = (n << 8n) | BigInt(b);
  let out = '';
  while (n > 0n) {
    out = B58[Number(n % 58n)] + out;
    n /= 58n;
  }
  for (const b of bytes) {
    if (b !== 0) break;
    out = '1' + out;
  }
  return out;
}

export function b58decode(s: string): Uint8Array {
  let n = 0n;
  for (const c of s) {
    const i = B58.indexOf(c);
    if (i < 0) throw new Error(`not base58: ${s}`);
    n = n * 58n + BigInt(i);
  }
  const out: number[] = [];
  while (n > 0n) {
    out.unshift(Number(n & 0xffn));
    n >>= 8n;
  }
  for (const c of s) {
    if (c !== '1') break;
    out.unshift(0);
  }
  return Uint8Array.from(out);
}

/** A 32-byte address from base58, checked. */
export function pubkey(s: string): Uint8Array {
  const b = b58decode(s);
  if (b.length !== 32) throw new Error(`not a 32-byte address: ${s}`);
  return b;
}

const concat = (...parts: Uint8Array[]) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let o = 0;
  for (const p of parts) {
    out.set(p, o);
    o += p.length;
  }
  return out;
};
const u8 = (n: number) => Uint8Array.of(n);
const u16 = (n: number) => Uint8Array.of(n & 0xff, (n >> 8) & 0xff);
const u32 = (n: number) => {
  const b = new Uint8Array(4);
  new DataView(b.buffer).setUint32(0, n, true);
  return b;
};
const u64 = (n: bigint) => {
  const b = new Uint8Array(8);
  new DataView(b.buffer).setBigUint64(0, n, true);
  return b;
};
const fromHex = (h: string) => Uint8Array.from(h.replace(/^0x/, '').match(/../g) ?? [], (x) => parseInt(x, 16));
const keccak = (b: Uint8Array) => fromHex(keccak256(b));
export const sha256 = async (b: Uint8Array) => new Uint8Array(await crypto.subtle.digest('SHA-256', b as Uint8Array<ArrayBuffer>));
const b64url = (b: Uint8Array) => btoa(String.fromCharCode(...b)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

// ---- Program addresses ------------------------------------------------------------

// Ed25519 curve check: a program address must not be a valid public key.
const P = 2n ** 255n - 19n;
const D = (-121665n * modInv(121666n)) % P;
function mod(a: bigint) {
  const r = a % P;
  return r < 0n ? r + P : r;
}
function modPow(b: bigint, e: bigint) {
  let r = 1n;
  b = mod(b);
  while (e > 0n) {
    if (e & 1n) r = (r * b) % P;
    b = (b * b) % P;
    e >>= 1n;
  }
  return r;
}
function modInv(a: bigint) {
  return modPow(a, P - 2n);
}
function onCurve(key: Uint8Array): boolean {
  const b = Uint8Array.from(key);
  b[31]! &= 0x7f;
  let y = 0n;
  for (let i = 31; i >= 0; i--) y = (y << 8n) | BigInt(b[i]!);
  if (y >= P) return false;
  const y2 = mod(y * y);
  const x2 = mod((y2 - 1n) * modInv(mod(D * y2 + 1n)));
  if (x2 === 0n) return true;
  return modPow(x2, (P - 1n) / 2n) === 1n; // x² must be a square
}

/** Solana's findProgramAddress. */
export async function findProgramAddress(seeds: Uint8Array[], program: string): Promise<[string, number]> {
  const pid = pubkey(program);
  const marker = new TextEncoder().encode('ProgramDerivedAddress');
  for (let bump = 255; bump >= 0; bump--) {
    const h = await sha256(concat(...seeds, u8(bump), pid, marker));
    if (!onCurve(h)) return [b58encode(h), bump];
  }
  throw new Error('no program address');
}

const enc = (s: string) => new TextEncoder().encode(s);

/** The wallet's config account (holds its roles) for a 32-byte id. */
export const swigAddress = (id: Uint8Array, program = SWIG_PROGRAM) => findProgramAddress([enc('swig'), id], program);
/** An owner's associated token account for a mint (classic SPL Token). */
export const tokenAccount = (owner: string, mint: string) =>
  findProgramAddress([pubkey(owner), pubkey(TOKEN_PROGRAM), pubkey(mint)], ASSOCIATED_TOKEN_PROGRAM).then(([a]) => a);

/** The wallet's address (holds its SOL and tokens). */
export const walletAddress = (swig: string, program = SWIG_PROGRAM) =>
  findProgramAddress([enc('swig-wallet-address'), pubkey(swig)], program);

// ---- Instructions -----------------------------------------------------------------

export type Meta = { pubkey: string; signer: boolean; writable: boolean };
export type Instruction = { programId: string; accounts: Meta[]; data: Uint8Array };

const meta = (pubkey: string, signer: boolean, writable: boolean): Meta => ({ pubkey, signer, writable });

// Authority types and permissions (state/src/authority/mod.rs, state/src/action/mod.rs).
const ED25519 = 1;
const SECP256R1 = 5;
const PERM = { solRecurringLimit: 2, program: 3, tokenRecurringLimit: 6, all: 7, solRecurringDestinationLimit: 17, tokenRecurringDestinationLimit: 19 } as const;

/** One permission of a role. */
export type Permission =
  | { kind: 'all' }
  | { kind: 'program'; programId: string }
  | { kind: 'solRecurringLimit'; amount: bigint; window: bigint }
  /** A daily cap for one token (its mint), in base units. */
  | { kind: 'tokenRecurringLimit'; mint: string; amount: bigint; window: bigint }
  /** SOL may go to this address, up to `amount` a window. Once a role has
   *  one, every SOL payment must go to a listed address. */
  | { kind: 'solRecurringDestinationLimit'; destination: string; amount: bigint; window: bigint }
  /** The same for a token; `destination` is the recipient's token account. */
  | { kind: 'tokenRecurringDestinationLimit'; mint: string; destination: string; amount: bigint; window: bigint };

/** Permissions as the program stores them: an 8-byte header (type, length,
 *  boundary = where the next header starts) before each one's data. */
export function encodePermissions(perms: Permission[]): Uint8Array {
  const parts: Uint8Array[] = [];
  let end = 0;
  for (const p of perms) {
    // Field orders from state/src/action/*.rs; a new limit starts full (current = amount).
    const [type, data] =
      p.kind === 'all'
        ? [PERM.all, new Uint8Array(0)]
        : p.kind === 'program'
          ? [PERM.program, pubkey(p.programId)]
          : p.kind === 'solRecurringLimit'
            ? // recurring_amount, window, last_reset, current_amount
              [PERM.solRecurringLimit, concat(u64(p.amount), u64(p.window), u64(0n), u64(p.amount))]
            : p.kind === 'tokenRecurringLimit'
              ? // token_mint, window, limit, current, last_reset
                [PERM.tokenRecurringLimit, concat(pubkey(p.mint), u64(p.window), u64(p.amount), u64(p.amount), u64(0n))]
              : p.kind === 'solRecurringDestinationLimit'
                ? // destination, recurring_amount, window, last_reset, current_amount
                  [PERM.solRecurringDestinationLimit, concat(pubkey(p.destination), u64(p.amount), u64(p.window), u64(0n), u64(p.amount))]
                : // token_mint, destination, recurring_amount, window, last_reset, current_amount
                  [PERM.tokenRecurringDestinationLimit, concat(pubkey(p.mint), pubkey(p.destination), u64(p.amount), u64(p.window), u64(0n), u64(p.amount))];
    end += 8 + data.length;
    parts.push(concat(u16(type), u16(data.length), u32(end), data));
  }
  return concat(...parts);
}

/** CreateV1: a new wallet whose root (role 0) is the passkey, with every permission. */
export async function createWallet(args: { id: Uint8Array; payer: string; passkey: Uint8Array; program?: string }) {
  const program = args.program ?? SWIG_PROGRAM;
  if (args.id.length !== 32) throw new Error('id must be 32 bytes');
  if (args.passkey.length !== 33) throw new Error('passkey must be a 33-byte compressed P-256 key');
  const [swig, bump] = await swigAddress(args.id, program);
  const [wallet, walletBump] = await walletAddress(swig, program);
  const data = concat(
    u16(0), // CreateV1
    u16(SECP256R1),
    u16(args.passkey.length),
    u8(bump),
    u8(walletBump),
    args.id,
    args.passkey,
    encodePermissions([{ kind: 'all' }]),
  );
  const ix: Instruction = {
    programId: program,
    accounts: [meta(swig, false, true), meta(args.payer, true, true), meta(wallet, false, true), meta(SYSTEM_PROGRAM, false, false)],
    data,
  };
  return { ix, swig, wallet };
}

// ---- The passkey's signature (secp256r1 authority) ---------------------------------

/** What the passkey's WebAuthn assertion returns. */
export type Assertion = { authenticatorData: Uint8Array; clientDataJSON: Uint8Array; signature: Uint8Array /* DER */ };

const P256_N = 0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551n;

/** DER ECDSA signature to r ‖ s with low S, as the precompile requires. */
export function derToCompact(der: Uint8Array): Uint8Array {
  if (der[0] !== 0x30) throw new Error('not a DER signature');
  let o = 2;
  const read = () => {
    if (der[o] !== 0x02) throw new Error('bad DER');
    const len = der[o + 1]!;
    const v = der.slice(o + 2, o + 2 + len);
    o += 2 + len;
    let n = 0n;
    for (const b of v) n = (n << 8n) | BigInt(b);
    return n;
  };
  const r = read();
  let s = read();
  if (s > P256_N / 2n) s = P256_N - s;
  const out = new Uint8Array(64);
  for (let i = 0; i < 32; i++) {
    out[31 - i] = Number((r >> BigInt(8 * i)) & 0xffn);
    out[63 - i] = Number((s >> BigInt(8 * i)) & 0xffn);
  }
  return out;
}

/** The hash the passkey signs (secp256r1.rs, compute_message_hash): keccak of
 *  the instruction's data payload, each account (key, writable, signer, six
 *  zero bytes), the slot and the counter. `accounts` are the instruction's
 *  accounts with their flags in the final transaction. */
export function passkeyMessageHash(dataPayload: Uint8Array, accounts: Meta[], slot: bigint, counter: number): Uint8Array {
  const accs = accounts.map((a) => concat(pubkey(a.pubkey), u8(a.writable ? 1 : 0), u8(a.signer ? 1 : 0), new Uint8Array(6)));
  return keccak(concat(dataPayload, ...accs, u64(slot), u32(counter)));
}

/** The authority payload and the precompile instruction for a passkey
 *  assertion over `hash`. `sysvarIndex` is the instructions sysvar's index
 *  in the Swig instruction's accounts. */
export async function passkeyPayload(a: Assertion, hash: Uint8Array, slot: bigint, counter: number, sysvarIndex: number, passkey: Uint8Array) {
  // The page should never pass an assertion for another challenge; check anyway.
  const cd = JSON.parse(new TextDecoder().decode(a.clientDataJSON)) as { challenge?: string; type?: string };
  if (cd.challenge !== b64url(hash) || cd.type !== 'webauthn.get') throw new Error('assertion is not for this operation');
  const authorityPayload = concat(
    u64(slot),
    u32(counter),
    u8(sysvarIndex),
    new Uint8Array(4),
    u16(2), // WebAuthnRawClientDataJson
    u16(a.authenticatorData.length),
    a.authenticatorData,
    u16(a.clientDataJSON.length),
    a.clientDataJSON,
  );
  const message = concat(a.authenticatorData, await sha256(a.clientDataJSON));
  // Secp256r1SignatureOffsets: everything in this instruction (index 0xffff),
  // at the offsets the program insists on: key at 16, signature at 49, message at 113.
  const offsets = concat(u16(49), u16(0xffff), u16(16), u16(0xffff), u16(113), u16(message.length), u16(0xffff));
  const precompile: Instruction = {
    programId: SECP256R1_PROGRAM,
    accounts: [],
    data: concat(u8(1), u8(0), offsets, passkey, derToCompact(a.signature), message),
  };
  return { authorityPayload, precompile };
}

/** A passkey operation, in two steps: `hash` is what the passkey signs (pass
 *  it as the WebAuthn challenge), then `finish` builds the transaction's
 *  instructions from the assertion. */
export type PasskeyOp = { hash: Uint8Array; finish: (a: Assertion) => Promise<Instruction[]> };

function passkeyOp(program: string, payer: string, metas: Meta[], head: Uint8Array, dataPayload: Uint8Array, slot: bigint, counter: number, passkey: Uint8Array, payloadLenAt?: number): PasskeyOp {
  // The program hashes each account's flags as the transaction has them, and
  // the fee payer is a writable signer there even where this instruction
  // names it as an ordinary account (a send back to the payer, say).
  const accounts = metas.map((m) => (m.pubkey === payer ? { ...m, signer: true, writable: true } : m));
  const sysvarIndex = accounts.findIndex((m) => m.pubkey === INSTRUCTIONS_SYSVAR);
  const hash = passkeyMessageHash(dataPayload, accounts, slot, counter);
  return {
    hash,
    finish: async (a) => {
      const { authorityPayload, precompile } = await passkeyPayload(a, hash, slot, counter, sysvarIndex, passkey);
      if (payloadLenAt !== undefined) {
        // RemoveAuthorityV1 signs its own payload length: it must already be right.
        const signed = new DataView(head.buffer, head.byteOffset).getUint16(payloadLenAt, true);
        if (signed !== authorityPayload.length) throw new Error('payload length changed after signing');
      }
      return [precompile, { programId: program, accounts, data: concat(head, authorityPayload) }];
    },
  };
}

/** The passkey's payload length for an assertion of these sizes (the page
 *  knows them before signing: authenticatorData is 37 bytes without
 *  extensions, and clientDataJSON's length is fixed by the challenge, the
 *  origin and the browser's field order, so RemoveAuthorityV1 asks for it). */
export const passkeyPayloadLength = (authDataLen: number, clientDataLen: number) => 17 + 2 + 2 + authDataLen + 2 + clientDataLen;

/** AddAuthorityV1: the passkey (role `actingRole`) adds an Ed25519 agent. */
export function addAgent(args: {
  swig: string;
  payer: string;
  /** An Ed25519 key, or a grant of Marvii's rules program (`rulesAuthority`). */
  agent: string | { type: number; data: Uint8Array };
  permissions: Permission[];
  actingRole: number;
  slot: bigint;
  counter: number;
  passkey: Uint8Array;
  program?: string;
}): PasskeyOp {
  const program = args.program ?? SWIG_PROGRAM;
  if (!args.permissions.some((p) => p.kind === 'program')) {
    // Without one, an agent could call no program at all, so the SDK adds
    // "any program". We always name them.
    throw new Error('an agent must name the programs it may call');
  }
  const perms = encodePermissions(args.permissions);
  const auth = typeof args.agent === 'string' ? { type: ED25519, data: pubkey(args.agent) } : args.agent;
  const head = concat(u16(1), u16(auth.data.length), u16(perms.length), u16(auth.type), u8(args.permissions.length), new Uint8Array(3), u32(args.actingRole), auth.data, perms);
  const accounts = [meta(args.swig, false, true), meta(args.payer, true, true), meta(SYSTEM_PROGRAM, false, false), meta(INSTRUCTIONS_SYSVAR, false, false)];
  return passkeyOp(program, args.payer, accounts, head, head, args.slot, args.counter, args.passkey);
}

/** RemoveAuthorityV1: the passkey removes role `remove`. The signed data
 *  holds the authority payload's length, so the caller says how long the
 *  passkey's assertion will be (`passkeyPayloadLength`). */
export function removeAgent(args: {
  swig: string;
  payer: string;
  remove: number;
  actingRole: number;
  slot: bigint;
  counter: number;
  passkey: Uint8Array;
  payloadLength: number;
  program?: string;
}): PasskeyOp {
  const program = args.program ?? SWIG_PROGRAM;
  const head = concat(u16(2), u16(args.payloadLength), new Uint8Array(4), u32(args.actingRole), u32(args.remove));
  const accounts = [meta(args.swig, false, true), meta(args.payer, true, true), meta(SYSTEM_PROGRAM, false, false), meta(INSTRUCTIONS_SYSVAR, false, false)];
  return passkeyOp(program, args.payer, accounts, head, head, args.slot, args.counter, args.passkey, 2);
}

// ---- SignV2: the wallet makes calls --------------------------------------------------

/** Accounts and compact inner instructions for SignV2. Inner accounts are
 *  indexes into the Swig instruction's own accounts. */
function signV2Accounts(swig: string, wallet: string, extra: Meta[], inner: Instruction[]) {
  const accounts: Meta[] = [meta(swig, false, true), meta(wallet, false, true), meta(SYSTEM_PROGRAM, false, false), ...extra];
  const indexOf = (m: Meta) => {
    // The wallet signs inner calls by program-derived signature; it's never a signer here.
    const want = { ...m, signer: m.pubkey === wallet ? false : m.signer };
    let i = accounts.findIndex((a) => a.pubkey === want.pubkey);
    if (i < 0) {
      accounts.push(want);
      i = accounts.length - 1;
    } else {
      const a = accounts[i]!;
      accounts[i] = { pubkey: a.pubkey, signer: a.signer || want.signer, writable: a.writable || want.writable };
    }
    return i;
  };
  const compact = inner.map((ix) => {
    const p = indexOf(meta(ix.programId, false, false));
    const accs = ix.accounts.map(indexOf);
    return concat(u8(p), u8(accs.length), Uint8Array.from(accs), u16(ix.data.length), ix.data);
  });
  return { accounts, payload: concat(u8(inner.length), ...compact) };
}

/** The passkey makes calls from the wallet (SignV2). */
export function passkeySign(args: { swig: string; wallet: string; payer: string; role: number; inner: Instruction[]; slot: bigint; counter: number; passkey: Uint8Array; program?: string }): PasskeyOp {
  const program = args.program ?? SWIG_PROGRAM;
  const { accounts, payload } = signV2Accounts(args.swig, args.wallet, [meta(INSTRUCTIONS_SYSVAR, false, false)], args.inner);
  const head = concat(u16(11), u16(payload.length), u32(args.role), payload);
  return passkeyOp(program, args.payer, accounts, head, payload, args.slot, args.counter, args.passkey);
}

/** An agent makes calls from the wallet (SignV2); the agent signs the transaction. */
export function agentSign(args: { swig: string; wallet: string; role: number; agent: string; inner: Instruction[]; program?: string }): Instruction {
  const program = args.program ?? SWIG_PROGRAM;
  const { accounts, payload } = signV2Accounts(args.swig, args.wallet, [meta(args.agent, true, false)], args.inner);
  const agentIndex = accounts.findIndex((m) => m.pubkey === args.agent);
  return { programId: program, accounts, data: concat(u16(11), u16(payload.length), u32(args.role), payload, u8(agentIndex)) };
}

// ---- Marvii's rules program (near/solana-rules, docs/solana-policy.md) ----

const PROGRAM_EXEC = 7;
export type Terms = {
  swig: string;
  agent: string;
  expiresAt?: bigint;
  idleSeconds?: bigint;
  /** Who payments may go to; none: anyone, within Swig's caps. */
  recipients?: string[];
  /** Venues: a program and its pool or market (the program itself for Jupiter and Tensor). */
  venues?: { program: string; scope: string }[];
  /** Kamino borrowing per day, per mint (none: no borrowing). */
  borrows?: { mint: string; perDay: bigint }[];
  /** The lowest Tensor listing price, lamports (0: no listings). */
  nftFloor?: bigint;
  maxSlippageBps?: number;
};

/** A grant's terms, in the program's layout (version 2). Its address is derived from their hash. */
export function grantTerms(t: Terms): Uint8Array {
  const r = t.recipients ?? [], v = t.venues ?? [], b = t.borrows ?? [];
  if (r.length > 8 || v.length > 16 || b.length > 4) throw new Error('too many recipients, venues or borrow caps');
  const i64 = (n: bigint) => u64(BigInt.asUintN(64, n));
  return concat(
    u8(2), u8(r.length), u8(v.length), u8(b.length), new Uint8Array(4),
    pubkey(t.swig), pubkey(t.agent), i64(t.expiresAt ?? 0n), i64(t.idleSeconds ?? 0n),
    u64(t.nftFloor ?? 0n), u16(t.maxSlippageBps ?? 0), new Uint8Array(6),
    ...r.map(pubkey), ...v.flatMap((x) => [pubkey(x.program), pubkey(x.scope)]), ...b.flatMap((x) => [pubkey(x.mint), u64(x.perDay)]),
  );
}
export const grantAddress = async (terms: Uint8Array, rules: string) => (await findProgramAddress([enc('grant'), await sha256(terms)], rules))[0];
export const pauseAddress = async (rules: string) => (await findProgramAddress([enc('pause')], rules))[0];

/** Creates the grant account; anyone may pay, as its terms fix its address. */
export async function createGrant(payer: string, terms: Uint8Array, rules: string): Promise<Instruction> {
  return { programId: rules, accounts: [meta(payer, true, true), meta(await grantAddress(terms, rules), false, true), meta(SYSTEM_PROGRAM, false, false)], data: concat(u8(0), terms) };
}

/** Swig's program authority bound to one grant: it may sign only after the
 *  rules program's `check` of that grant. */
export function rulesAuthority(rules: string, grant: string) {
  const prefix = concat(u8(1), pubkey(grant));
  return { type: PROGRAM_EXEC, data: concat(pubkey(rules), u8(prefix.length), new Uint8Array(7), prefix, new Uint8Array(40 - prefix.length)) };
}

/** An agent's calls under a grant: the rules program's check, then SignV2. The agent signs the transaction. */
export async function ruledSign(args: { swig: string; wallet: string; role: number; agent: string; grant: string; rules: string; inner: Instruction[]; program?: string }): Promise<Instruction[]> {
  const program = args.program ?? SWIG_PROGRAM;
  const check: Instruction = {
    programId: args.rules,
    accounts: [meta(args.swig, false, false), meta(args.wallet, false, false), meta(args.grant, false, true), meta(INSTRUCTIONS_SYSVAR, false, false), meta(await pauseAddress(args.rules), false, false), meta(args.agent, true, false)],
    data: concat(u8(1), pubkey(args.grant)),
  };
  const { accounts, payload } = signV2Accounts(args.swig, args.wallet, [meta(INSTRUCTIONS_SYSVAR, false, false)], args.inner);
  return [check, { programId: program, accounts, data: concat(u16(11), u16(payload.length), u32(args.role), payload, u8(3)) }];
}

/** Closes a grant whose role is gone, returning its rent to whoever paid it. */
export const closeGrant = (grant: string, swig: string, refund: string, rules: string): Instruction => ({
  programId: rules,
  accounts: [meta(grant, false, true), meta(swig, false, false), meta(refund, false, true)],
  data: u8(3),
});

/** A System Program transfer (inner call). */
export function transfer(from: string, to: string, lamports: bigint): Instruction {
  return { programId: SYSTEM_PROGRAM, accounts: [meta(from, true, true), meta(to, false, true)], data: concat(u32(2), u64(lamports)) };
}

/** An SPL Token transferChecked (inner call): `from` and `to` are token accounts. */
export function tokenTransfer(from: string, mint: string, to: string, owner: string, amount: bigint, decimals: number): Instruction {
  return {
    programId: TOKEN_PROGRAM,
    accounts: [meta(from, false, true), meta(mint, false, false), meta(to, false, true), meta(owner, true, false)],
    data: concat(u8(12), u64(amount), u8(decimals)),
  };
}

/** Creates `owner`'s token account for `mint` if it doesn't exist (idempotent). */
export async function createTokenAccount(payer: string, owner: string, mint: string): Promise<Instruction> {
  return {
    programId: ASSOCIATED_TOKEN_PROGRAM,
    accounts: [meta(payer, true, true), meta(await tokenAccount(owner, mint), false, true), meta(owner, false, false), meta(mint, false, false), meta(SYSTEM_PROGRAM, false, false), meta(TOKEN_PROGRAM, false, false)],
    data: u8(1),
  };
}

/** A role's limits, read back from its permissions (the same layouts as above). */
export function readPermissions(perms: Uint8Array): Permission[] & { left: Map<string, bigint> } {
  const v = new DataView(perms.buffer, perms.byteOffset, perms.byteLength);
  const out = [] as unknown as Permission[] & { left: Map<string, bigint> };
  out.left = new Map();
  const key = (b: Uint8Array) => b58encode(b);
  for (let o = 0; o + 8 <= perms.length; ) {
    const type = v.getUint16(o, true);
    const d = o + 8;
    const at = (i: number) => v.getBigUint64(d + i, true);
    if (type === PERM.program) out.push({ kind: 'program', programId: key(perms.slice(d, d + 32)) });
    else if (type === PERM.all) out.push({ kind: 'all' });
    else if (type === PERM.solRecurringLimit) {
      out.push({ kind: 'solRecurringLimit', amount: at(0), window: at(8) });
      out.left.set('sol', at(24));
    } else if (type === PERM.tokenRecurringLimit) {
      const mint = key(perms.slice(d, d + 32));
      out.push({ kind: 'tokenRecurringLimit', mint, amount: v.getBigUint64(d + 40, true), window: at(32) });
      out.left.set(mint, v.getBigUint64(d + 48, true));
    } else if (type === PERM.solRecurringDestinationLimit) {
      out.push({ kind: 'solRecurringDestinationLimit', destination: key(perms.slice(d, d + 32)), amount: at(32), window: at(40) });
    } else if (type === PERM.tokenRecurringDestinationLimit) {
      out.push({ kind: 'tokenRecurringDestinationLimit', mint: key(perms.slice(d, d + 32)), destination: key(perms.slice(d + 32, d + 64)), amount: at(64), window: at(72) });
    }
    o = v.getUint32(o + 4, true);
  }
  return out;
}

// ---- Reading the wallet ---------------------------------------------------------------

export type Role = { id: number; type: number; key: string; counter?: number; rules?: string; permissions: Uint8Array };

/** The wallet's roles (state/src/swig.rs: a 48-byte header, then for each
 *  role a 16-byte position, its authority and its permissions; `boundary`
 *  is where the next role starts, counted from the end of the header). */
export function parseWallet(data: Uint8Array): { roles: Role[]; walletBump: number } {
  if (data[0] !== 1) throw new Error('not a Swig wallet');
  const v = new DataView(data.buffer, data.byteOffset, data.byteLength);
  const count = v.getUint16(34, true);
  const roles: Role[] = [];
  let cursor = 0;
  for (let i = 0; i < count; i++) {
    const at = 48 + cursor;
    const type = v.getUint16(at, true);
    const authLen = v.getUint16(at + 2, true);
    const id = v.getUint32(at + 8, true);
    const boundary = v.getUint32(at + 12, true);
    const auth = data.slice(at + 16, at + 16 + authLen);
    const role: Role = { id, type, key: '', permissions: data.slice(at + 16 + authLen, 48 + boundary) };
    if (type === SECP256R1) {
      role.key = [...auth.slice(0, 33)].map((b) => b.toString(16).padStart(2, '0')).join('');
      role.counter = new DataView(auth.buffer, auth.byteOffset).getUint32(36, true);
    } else if (type === ED25519) role.key = b58encode(auth.slice(0, 32));
    else if (type === PROGRAM_EXEC && auth[40] === 1) {
      // Bound to a grant of a rules program: key = the grant, rules = the program.
      role.key = b58encode(auth.slice(41, 73));
      role.rules = b58encode(auth.slice(0, 32));
    }
    roles.push(role);
    cursor = boundary;
  }
  return { roles, walletBump: data[40]! };
}

// ---- Transactions ---------------------------------------------------------------------

const shortvec = (n: number) => {
  const out: number[] = [];
  for (;;) {
    let b = n & 0x7f;
    n >>= 7;
    if (n) b |= 0x80;
    out.push(b);
    if (!n) return Uint8Array.from(out);
  }
};

/** A legacy transaction message: the bytes every signer signs. */
export function compileMessage(feePayer: string, instructions: Instruction[], blockhash: string): { message: Uint8Array; signers: string[] } {
  const keys = new Map<string, { signer: boolean; writable: boolean }>();
  const add = (k: string, signer: boolean, writable: boolean) => {
    const e = keys.get(k);
    keys.set(k, { signer: (e?.signer ?? false) || signer, writable: (e?.writable ?? false) || writable });
  };
  add(feePayer, true, true);
  for (const ix of instructions) {
    for (const a of ix.accounts) add(a.pubkey, a.signer, a.writable);
    add(ix.programId, false, false);
  }
  const all = [...keys.entries()];
  const rank = ([k, f]: [string, { signer: boolean; writable: boolean }]) => (k === feePayer ? 0 : f.signer ? (f.writable ? 1 : 2) : f.writable ? 3 : 4);
  all.sort((a, b) => rank(a) - rank(b));
  const order = all.map(([k]) => k);
  const signers = all.filter(([, f]) => f.signer).map(([k]) => k);
  const roSigned = all.filter(([, f]) => f.signer && !f.writable).length;
  const roUnsigned = all.filter(([, f]) => !f.signer && !f.writable).length;
  const ixs = instructions.map((ix) =>
    concat(u8(order.indexOf(ix.programId)), shortvec(ix.accounts.length), Uint8Array.from(ix.accounts.map((a) => order.indexOf(a.pubkey))), shortvec(ix.data.length), ix.data),
  );
  const message = concat(
    u8(signers.length),
    u8(roSigned),
    u8(roUnsigned),
    shortvec(order.length),
    ...order.map(pubkey),
    pubkey(blockhash),
    shortvec(instructions.length),
    ...ixs,
  );
  return { message, signers };
}

/** A signed transaction: `signatures` in the order of `signers`. */
export const serializeTransaction = (message: Uint8Array, signatures: Uint8Array[]) => concat(shortvec(signatures.length), ...signatures, message);
