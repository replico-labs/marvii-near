// Demo agent on Solana (devnet). It holds only a session key: it sends the
// extension the instructions it wants, the extension checks each one and
// compiles the message itself, the wallet asks the MPC network for an
// ed25519 signature, and the agent broadcasts.
//
//   node solana.mjs address                      the account's Solana address and balance
//   node solana.mjs pay <sol> <address>          pay a listed address
//
// Venues go through the passkey's Solana account and its rules program
// (near/solana-rules), or, for Olive, World and Magic Eden, through their
// own prepared transactions (the extension's olive.rs, world.rs,
// magiceden.rs).
//
// Env as agent.mjs: MARVII_NEAR_KEYS, RELAYER, WALLET; SOL_RPC (default devnet).
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { Connection, PublicKey, SystemProgram, LAMPORTS_PER_SOL } from '@solana/web3.js';

const RELAYER = process.env.RELAYER ?? 'http://localhost:8787';
const KEYS = process.env.MARVII_NEAR_KEYS;
const WALLET = process.env.WALLET;
const KEY_ID = process.env.KEY_ID ?? 'aave-agent';
const sol = new Connection(process.env.SOL_RPC ?? 'https://api.devnet.solana.com', 'confirmed');

const keyFile = () => path.join(KEYS, 'demo-agent.json');
function agentKey() {
  const { seed_hex } = JSON.parse(fs.readFileSync(keyFile(), 'utf8'));
  return crypto.createPrivateKey({ key: Buffer.concat([Buffer.from('302e020100300506032b657004220420', 'hex'), Buffer.from(seed_hex, 'hex')]), format: 'der', type: 'pkcs8' });
}

async function relayer(p, body) {
  const r = await fetch(RELAYER + p, body ? { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) } : {});
  return r.json();
}

async function view(rpc, account_id, method_name, args) {
  const r = await fetch(rpc, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'query', params: { request_type: 'call_function', finality: 'final', account_id, method_name, args_base64: Buffer.from(JSON.stringify(args)).toString('base64') } }) }).then((r) => r.json());
  if (r.error || r.result?.error) throw new Error(JSON.stringify(r.error ?? r.result.error));
  return JSON.parse(Buffer.from(r.result.result).toString());
}

async function loadCore() {
  const core = await import('../web/src/core/core.js');
  await core.default({ module_or_path: fs.readFileSync(new URL('../web/src/core/core_bg.wasm', import.meta.url)) });
  return core;
}

async function me(cfg, core) {
  const k = await view(cfg.rpc, cfg.signer, 'derived_public_key', { path: 'solana', predecessor: WALLET, domain_id: 1 });
  return new PublicKey(core.chain_address('solana', k));
}

const wire = (ix) => ({
  program: ix.programId.toBase58(),
  accounts: ix.keys.map((k) => ({ pubkey: k.pubkey.toBase58(), signer: k.isSigner, writable: k.isWritable })),
  data: Buffer.from(ix.data).toString('hex'),
});

/** Sends the instructions through the extension; broadcasts if it agrees. */
async function run(ixs, atas, from, core) {
  const cfg = await relayer('/config');
  const { blockhash, lastValidBlockHeight } = await sol.getLatestBlockhash('finalized');
  const action = { type: 'sol_tx', recent_blockhash: blockhash, instructions: ixs.map(wire), atas: atas.map((a) => a.hint) };
  const s = await view(cfg.rpc, cfg.extension, 'get_session', { wallet: WALLET, key_id: KEY_ID });
  const msg = JSON.stringify({ domain: 'marvii-session-v1', extension: cfg.extension, wallet: WALLET, key_id: KEY_ID, nonce: s.nonce + 1, deadline_ms: Date.now() + 300_000, action });
  const out = await relayer('/agent/execute', { msg, signature: crypto.sign(null, crypto.createHash('sha256').update(msg).digest(), agentKey()).toString('hex') });
  console.log(`  NEAR tx ${out.tx_hash ?? '-'}`);
  if (!out.ok || !out.mpc_signature) {
    console.log(`  REFUSED by the extension: ${out.reason ?? out.error ?? 'no signature'}`);
    return false;
  }
  // The message the extension compiled; core checks the signature is the
  // account's over exactly these bytes before building the transaction.
  const message = await view(cfg.rpc, cfg.extension, 'sol_message', { self_address: from.toBase58(), action });
  const raw = core.solana_signed_tx(message, JSON.stringify(out.mpc_signature), from.toBase58());
  const sig = await sol.sendRawTransaction(Buffer.from(raw, 'base64'), { skipPreflight: false });
  // Polled over HTTP (no websocket needed).
  let st;
  for (let i = 0; i < 60; i++) {
    st = (await sol.getSignatureStatuses([sig], { searchTransactionHistory: true })).value[0];
    if (st?.confirmationStatus === 'confirmed' || st?.confirmationStatus === 'finalized' || st?.err) break;
    if ((await sol.getBlockHeight()) > lastValidBlockHeight) break;
    await new Promise((r) => setTimeout(r, 2000));
  }
  const ok = st && !st.err && st.confirmationStatus;
  console.log(`  Solana devnet tx ${sig}: ${ok ? 'confirmed' : 'failed ' + JSON.stringify(st?.err ?? 'not confirmed')}`);
  console.log(`  https://explorer.solana.com/tx/${sig}?cluster=devnet`);
  return !!ok;
}

const core = await loadCore();
const cfg = await relayer('/config');
const from = await me(cfg, core);
const [cmd, a1, a2] = process.argv.slice(2);
const lamports = (x) => BigInt(Math.round(Number(x) * LAMPORTS_PER_SOL));

if (cmd === 'address') {
  console.log(`${from.toBase58()}: ${(await sol.getBalance(from)) / LAMPORTS_PER_SOL} SOL (devnet)`);
} else if (cmd === 'pay') {
  console.log(`pay ${a1} SOL to ${a2}`);
  await run([SystemProgram.transfer({ fromPubkey: from, toPubkey: new PublicKey(a2), lamports: lamports(a1) })], [], from, core);
} else {
  console.log('usage: solana.mjs address | pay <sol> <address>');
}
