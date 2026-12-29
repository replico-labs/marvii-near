// The passkey's smart account on EVM chains: a Kernel v3.3 account whose
// root (owner) validator is ZeroDev's passkey validator 0.0.3, holding this
// wallet's passkey. Agents get sessions on it: Kernel permissions whose
// policy is Marvii's VenuePolicy (contracts/), which checks every call, cap
// and recipient on-chain, and whose signer is the agent's key.
//
// Everything here is encoded as contracts/test/KernelFork.sol and
// SetupFlowFork.t.sol do against the real contracts on a Base Sepolia fork;
// scripts/smart-check.mjs runs these functions against a local fork.
//
// One passkey tap per chain: the passkey validator checks the WebAuthn
// challenge against exactly one operation's hash, which includes the chain.

import {
  type Address,
  type Hex,
  concat,
  encodeAbiParameters,
  encodeFunctionData,
  getAddress,
  isAddress,
  keccak256,
  numberToHex,
  pad,
  parseAbi,
  toHex,
  zeroAddress,
} from 'viem';
import { getUserOperationHash } from 'viem/account-abstraction';

// Vendor contracts, the same address on every chain (contracts/vendor-addresses.json,
// ZeroDev SDK constants; checked on all ten testnets by scripts/src/verify-chains.ts).
export const ENTRY_POINT: Address = '0x0000000071727De22E5E9d8BAf0edAc6f37da032';
export const KERNEL_FACTORY: Address = '0x2577507b78c2008Ff367261CB6285d44ba5eF2E9';
/** ZeroDev's staked meta factory (FactoryStaker), which bundlers accept for deployments. */
export const META_FACTORY: Address = '0xd703aaE79538628d27099B8c4f621bE4CCd142d5';
export const PASSKEY_VALIDATOR: Address = '0x7ab16Ff354AcB328452F1D445b3Ddee9a91e9e69';
export const ECDSA_SIGNER: Address = '0x6A6F069E2a08c2468e7724Ab3250CdBFBA14D4FF';
const SALT: Hex = pad('0x0', { size: 32 });
const MODE_SINGLE: Hex = pad('0x0', { size: 32 });
const MODE_BATCH: Hex = pad('0x01', { size: 32, dir: 'right' });
const P256_N = 0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551n;

const kernelAbi = parseAbi([
  'function initialize(bytes21 rootValidator, address hook, bytes validatorData, bytes hookData, bytes[] initConfig)',
  'function execute(bytes32 mode, bytes executionCalldata)',
  'function installValidations(bytes21[] vIds, (uint32 nonce, address hook)[] configs, bytes[] validationData, bytes[] hookData)',
  'function grantAccess(bytes21 vId, bytes4 selector, bool allow)',
  'function uninstallValidation(bytes21 vId, bytes deinitData, bytes hookDeinitData)',
  'function currentNonce() view returns (uint32)',
  'function validationConfig(bytes21 vId) view returns ((uint32 nonce, address hook))',
]);
const factoryAbi = parseAbi([
  'function createAccount(bytes data, bytes32 salt) returns (address)',
  'function getAddress(bytes data, bytes32 salt) view returns (address)',
]);
const metaFactoryAbi = parseAbi([
  'function deployWithFactory(address factory, bytes createData, bytes32 salt) returns (address)',
  'function approved(address factory) view returns (bool)',
]);
const entryPointAbi = parseAbi(['function getNonce(address sender, uint192 key) view returns (uint256)']);
const policyAbi = parseAbi(['function touch(bytes32 id)', 'function pauseSwitch() view returns (address)', 'function VERSION() view returns (string)']);
const pauseAbi = parseAbi(['function paused() view returns (bool)']);

/** Kernel's `execute` selector, the one function a session may call. */
export const EXECUTE_SELECTOR: Hex = '0xe9ae5c53';

export type PasskeyKey = { credentialId: string; publicKey: string };

const unb64url = (s: string) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));

/** The passkey's P-256 point, from the page's uncompressed public key (04 ‖ x ‖ y). */
export function passkeyPoint(publicKey: string): { x: bigint; y: bigint } {
  if (!/^04[0-9a-f]{128}$/i.test(publicKey)) throw new Error('not an uncompressed P-256 key');
  return { x: BigInt('0x' + publicKey.slice(2, 66)), y: BigInt('0x' + publicKey.slice(66)) };
}

/** Kernel's initialize call for this passkey: the passkey validator as root
 *  (validator type 0x01), with ZeroDev's encoding (x, y, keccak256 of the
 *  credential ID's bytes). The account's address follows from it. */
export function initData(pk: PasskeyKey): Hex {
  const { x, y } = passkeyPoint(pk.publicKey);
  const idHash = keccak256(toHex(unb64url(pk.credentialId)));
  return encodeFunctionData({
    abi: kernelAbi,
    functionName: 'initialize',
    args: [
      concat(['0x01', PASSKEY_VALIDATOR]),
      zeroAddress,
      encodeAbiParameters([{ type: 'uint256' }, { type: 'uint256' }, { type: 'bytes32' }], [x, y, idHash]),
      '0x',
      [],
    ],
  });
}

// --- Reading chains

export type Rpc = (method: string, params: unknown[]) => Promise<any>;

export function rpcAt(url: string): Rpc {
  return async (method, params) => {
    const r = await fetch(url, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
      signal: AbortSignal.timeout(30000),
    }).then((r) => r.json());
    if (r.error) throw new Error(r.error.message ?? JSON.stringify(r.error));
    return r.result;
  };
}

const call = (rpc: Rpc, to: Address, data: Hex): Promise<Hex> => rpc('eth_call', [{ to, data }, 'latest']);

/** The account's address, as the Kernel factory itself reports it. */
export async function accountAddress(rpc: Rpc, pk: PasskeyKey): Promise<Address> {
  const out = await call(rpc, KERNEL_FACTORY, encodeFunctionData({ abi: factoryAbi, functionName: 'getAddress', args: [initData(pk), SALT] }));
  return getAddress('0x' + out.slice(26));
}

export async function isDeployed(rpc: Rpc, address: Address): Promise<boolean> {
  const code: Hex = await rpc('eth_getCode', [address, 'latest']);
  return code !== '0x' && code.length > 2;
}

/** How a first operation deploys the account: through ZeroDev's meta
 *  factory where it serves Kernel's factory (not on HyperEVM testnet), else
 *  the factory itself, as ZeroDev's SDK does. */
export async function factoryArgs(rpc: Rpc, pk: PasskeyKey): Promise<{ factory: Address; factoryData: Hex }> {
  const approved = await call(rpc, META_FACTORY, encodeFunctionData({ abi: metaFactoryAbi, functionName: 'approved', args: [KERNEL_FACTORY] })).catch(() => '0x');
  if (BigInt(approved === '0x' ? 0 : approved) === 1n) {
    return { factory: META_FACTORY, factoryData: encodeFunctionData({ abi: metaFactoryAbi, functionName: 'deployWithFactory', args: [KERNEL_FACTORY, initData(pk), SALT] }) };
  }
  return { factory: KERNEL_FACTORY, factoryData: encodeFunctionData({ abi: factoryAbi, functionName: 'createAccount', args: [initData(pk), SALT] }) };
}

// --- Sessions

/** A permission's validation ID: type 0x02, the 4-byte permission ID, zeros. */
export function permissionVId(permissionId: Hex): Hex {
  return pad(concat(['0x02', permissionId]), { size: 21, dir: 'right' });
}

/** Kernel's nonce key for a permission: mode 0x00, type 0x02, the ID, key 0. */
export function permissionNonceKey(permissionId: Hex): bigint {
  return (2n << 176n) | (BigInt(permissionId) << 144n);
}

export const newPermissionId = (): Hex => toHex(crypto.getRandomValues(new Uint8Array(4)));

/** VenuePolicy.Grant (contracts/src/VenuePolicy.sol). */
export type Grant = {
  /** Bit `1n << kind` for each venue kind the session may use. */
  venues: bigint;
  caps: { token: Address; dailySpend: bigint; dailyBorrow: bigint }[];
  recipients: Address[];
  perps: { maxOrderUsd: bigint; dailyUsd: bigint; maxLeverageBps: bigint };
};

const grantType = {
  type: 'tuple',
  components: [
    { name: 'venues', type: 'uint256' },
    { name: 'caps', type: 'tuple[]', components: [{ name: 'token', type: 'address' }, { name: 'dailySpend', type: 'uint128' }, { name: 'dailyBorrow', type: 'uint128' }] },
    { name: 'recipients', type: 'address[]' },
    { name: 'perps', type: 'tuple', components: [{ name: 'maxOrderUsd', type: 'uint256' }, { name: 'dailyUsd', type: 'uint256' }, { name: 'maxLeverageBps', type: 'uint256' }] },
  ],
} as const;

/** The policy's install data: the inactivity window (uint32 seconds, 1 to 365
 *  days), then abi.encode(Grant). */
export function policyData(windowSeconds: number, g: Grant): Hex {
  if (!Number.isInteger(windowSeconds) || windowSeconds < 86400 || windowSeconds > 365 * 86400) throw new Error('the window is 1 to 365 days');
  return concat([numberToHex(windowSeconds, { size: 4 }), encodeAbiParameters([grantType], [g])]);
}

/** The nonce Kernel requires to install `permissionId` now: the account's
 *  current nonce, plus one if this ID was last installed at it. A
 *  counterfactual account starts at 1. */
export async function validationNonce(rpc: Rpc, account: Address, deployed: boolean, permissionId: Hex): Promise<number> {
  if (!deployed) return 1;
  const current = Number(BigInt(await call(rpc, account, encodeFunctionData({ abi: kernelAbi, functionName: 'currentNonce' }))));
  const cfg = await call(rpc, account, encodeFunctionData({ abi: kernelAbi, functionName: 'validationConfig', args: [permissionVId(permissionId)] }));
  return Number(BigInt(cfg.slice(0, 66))) === current ? current + 1 : current;
}

/** The account call that installs a session: Kernel's installValidations
 *  (VenuePolicy, then the ECDSA signer holding the agent's address), then
 *  grantAccess to `execute`. */
export function installCall(account: Address, permissionId: Hex, policy: Address, data: Hex, signer: Address, nonce: number): Hex {
  const parts = [concat(['0x0000', policy, data]), concat(['0x0000', ECDSA_SIGNER, signer])];
  const vId = permissionVId(permissionId);
  const calls = [
    { target: account, value: 0n, callData: encodeFunctionData({ abi: kernelAbi, functionName: 'installValidations', args: [[vId], [{ nonce, hook: zeroAddress }], [encodeAbiParameters([{ type: 'bytes[]' }], [parts])], ['0x']] }) },
    { target: account, value: 0n, callData: encodeFunctionData({ abi: kernelAbi, functionName: 'grantAccess', args: [vId, EXECUTE_SELECTOR, true] }) },
  ];
  return encodeFunctionData({
    abi: kernelAbi,
    functionName: 'execute',
    args: [MODE_BATCH, encodeAbiParameters([{ type: 'tuple[]', components: [{ name: 'target', type: 'address' }, { name: 'value', type: 'uint256' }, { name: 'callData', type: 'bytes' }] }], [calls])],
  });
}

/** The account call that ends a session at once: Kernel's
 *  uninstallValidation, one empty deinit entry for the policy and one for
 *  the signer. */
export function revokeCall(account: Address, permissionId: Hex): Hex {
  const data = encodeFunctionData({ abi: kernelAbi, functionName: 'uninstallValidation', args: [permissionVId(permissionId), encodeAbiParameters([{ type: 'bytes[]' }], [['0x', '0x']]), '0x'] });
  return encodeFunctionData({ abi: kernelAbi, functionName: 'execute', args: [MODE_SINGLE, concat([account, pad('0x0', { size: 32 }), data])] });
}

/** Whether a session is installed now. Kernel's validation config holds a
 *  hook: address(1) for "installed, no hook", zero once uninstalled
 *  (ValidationManager). The nonce stays after a revoke. */
export async function sessionInstalled(rpc: Rpc, account: Address, permissionId: Hex): Promise<boolean> {
  const cfg = await call(rpc, account, encodeFunctionData({ abi: kernelAbi, functionName: 'validationConfig', args: [permissionVId(permissionId)] })).catch(() => '0x');
  return cfg.length >= 130 && BigInt('0x' + cfg.slice(66, 130)) !== 0n;
}

/** The policy at `policy` is a VenuePolicy (its VERSION), and whether its
 *  pause switch is on. */
export async function policyState(rpc: Rpc, policy: Address): Promise<{ version: string; paused: boolean }> {
  const v = await call(rpc, policy, encodeFunctionData({ abi: policyAbi, functionName: 'VERSION' }));
  const version = new TextDecoder().decode(Uint8Array.from((v.slice(130).match(/../g) ?? []).map((h) => parseInt(h, 16)))).replace(/\0+$/, '');
  const sw = getAddress('0x' + (await call(rpc, policy, encodeFunctionData({ abi: policyAbi, functionName: 'pauseSwitch' }))).slice(26));
  const p = await call(rpc, sw, encodeFunctionData({ abi: pauseAbi, functionName: 'paused' }));
  return { version, paused: BigInt(p) === 1n };
}

// --- Passkey-signed operations

/** A v0.7 UserOperation in the bundler's JSON shape. */
export type UserOp = {
  sender: Address;
  nonce: bigint;
  factory?: Address;
  factoryData?: Hex;
  callData: Hex;
  callGasLimit: bigint;
  verificationGasLimit: bigint;
  preVerificationGas: bigint;
  maxFeePerGas: bigint;
  maxPriorityFeePerGas: bigint;
  paymaster?: Address;
  paymasterVerificationGasLimit?: bigint;
  paymasterPostOpGasLimit?: bigint;
  paymasterData?: Hex;
  signature: Hex;
};

const hexify = (op: UserOp) =>
  Object.fromEntries(Object.entries(op).filter(([, v]) => v !== undefined).map(([k, v]) => [k, typeof v === 'bigint' ? numberToHex(v) : v]));

export const userOpHash = (op: UserOp, chainId: number): Hex =>
  getUserOperationHash({ userOperation: op, entryPointAddress: ENTRY_POINT, entryPointVersion: '0.7', chainId });

/** The passkey validator's signature: abi.encode(authenticatorData,
 *  clientDataJSON, index of `"type":"webauthn.get"`, r, s with s in the low
 *  half, usePrecompiled = false). The precompile is skipped because it
 *  fails on HyperEVM; elsewhere it would only save gas, which is sponsored. */
export function passkeySignature(authenticatorData: Hex, clientDataJSON: string, derSignature: Hex): Hex {
  const { r, s } = parseDer(derSignature);
  const typeAt = clientDataJSON.indexOf('"type":"webauthn.get"');
  if (typeAt < 0) throw new Error('not a WebAuthn assertion');
  return encodeAbiParameters(
    [{ type: 'bytes' }, { type: 'string' }, { type: 'uint256' }, { type: 'uint256' }, { type: 'uint256' }, { type: 'bool' }],
    [authenticatorData, clientDataJSON, BigInt(typeAt), r, s > P256_N / 2n ? P256_N - s : s, false],
  );
}

/** Splits a DER ECDSA signature into r and s. */
export function parseDer(der: Hex): { r: bigint; s: bigint } {
  const b = Uint8Array.from((der.slice(2).match(/../g) ?? []).map((h) => parseInt(h, 16)));
  if (b[0] !== 0x30 || b[2] !== 0x02) throw new Error('bad DER signature');
  const rLen = b[3];
  const r = b.slice(4, 4 + rLen);
  if (b[4 + rLen] !== 0x02) throw new Error('bad DER signature');
  const s = b.slice(6 + rLen, 6 + rLen + b[5 + rLen]);
  const big = (x: Uint8Array) => BigInt('0x' + ([...x].map((v) => v.toString(16).padStart(2, '0')).join('') || '0'));
  return { r: big(r), s: big(s) };
}

/** A signature of the right shape and length for gas estimation (it fails
 *  verification, which estimation allows). */
function stubSignature(): Hex {
  const auth = concat([pad('0x49', { size: 32 }), '0x05', '0x00000000']);
  const json = '{"type":"webauthn.get","challenge":"' + 'A'.repeat(43) + '","origin":"https://near.marvii.tech","crossOrigin":false}';
  return encodeAbiParameters(
    [{ type: 'bytes' }, { type: 'string' }, { type: 'uint256' }, { type: 'uint256' }, { type: 'uint256' }, { type: 'bool' }],
    [auth, json, 1n, P256_N / 3n, P256_N / 5n, false],
  );
}

/** Builds, sponsors, signs (one passkey tap) and sends an operation from the
 *  account's root validator, deploying the account first if it isn't yet.
 *  `bundler` is the relayer's /evm/{chain}/rpc. Returns the UserOperation hash. */
export async function sendAsPasskey(args: {
  chainId: number;
  rpc: Rpc;
  bundler: Rpc;
  pk: PasskeyKey;
  callData: Hex;
  sign: (challengeHex: string) => Promise<{ authenticatorData: string; clientDataJSON: string; signature: string }>;
}): Promise<Hex> {
  const { chainId, rpc, bundler, pk, callData } = args;
  const sender = await accountAddress(rpc, pk);
  const deployed = await isDeployed(rpc, sender);
  const nonce = deployed
    ? BigInt(await call(rpc, ENTRY_POINT, encodeFunctionData({ abi: entryPointAbi, functionName: 'getNonce', args: [sender, 0n] })))
    : 0n;
  const fees = (await bundler('zd_getUserOperationGasPrice', [])).standard;
  let op: UserOp = {
    sender,
    nonce,
    ...(deployed ? {} : await factoryArgs(rpc, pk)),
    callData,
    callGasLimit: 0n,
    verificationGasLimit: 0n,
    preVerificationGas: 0n,
    maxFeePerGas: BigInt(fees.maxFeePerGas),
    maxPriorityFeePerGas: BigInt(fees.maxPriorityFeePerGas),
    signature: stubSignature(),
  };
  const s = await bundler('zd_sponsorUserOperation', [
    { chainId, userOp: hexify(op), entryPointAddress: ENTRY_POINT, shouldOverrideFee: false, shouldConsume: true },
  ]);
  op = {
    ...op,
    callGasLimit: BigInt(s.callGasLimit),
    verificationGasLimit: BigInt(s.verificationGasLimit),
    preVerificationGas: BigInt(s.preVerificationGas),
    paymaster: getAddress(s.paymaster),
    paymasterVerificationGasLimit: BigInt(s.paymasterVerificationGasLimit),
    paymasterPostOpGasLimit: BigInt(s.paymasterPostOpGasLimit),
    paymasterData: s.paymasterData,
    ...(s.maxFeePerGas ? { maxFeePerGas: BigInt(s.maxFeePerGas), maxPriorityFeePerGas: BigInt(s.maxPriorityFeePerGas) } : {}),
  };
  const a = await args.sign(userOpHash(op, chainId).slice(2));
  op.signature = passkeySignature(`0x${a.authenticatorData}`, a.clientDataJSON, `0x${a.signature}`);
  return bundler('eth_sendUserOperation', [hexify(op), ENTRY_POINT]);
}

/** Waits for the operation's receipt; returns whether its calls succeeded. */
export async function waitForOp(bundler: Rpc, hash: Hex, timeoutMs = 120000): Promise<{ success: boolean; txHash: Hex }> {
  const until = Date.now() + timeoutMs;
  while (Date.now() < until) {
    const r = await bundler('eth_getUserOperationReceipt', [hash]).catch(() => null);
    if (r) return { success: r.success === true || r.success === '0x1', txHash: r.receipt?.transactionHash };
    await new Promise((res) => setTimeout(res, 3000));
  }
  throw new Error('the operation is taking long; check the explorer later');
}

/** The touch every session operation must end with (VenuePolicy, for the
 *  agent's side). */
export const touchCall = (policy: Address, permissionId: Hex) => ({
  target: policy,
  value: 0n,
  callData: encodeFunctionData({ abi: policyAbi, functionName: 'touch', args: [pad(permissionId, { size: 32, dir: 'right' })] }),
});

export const checkAddress = (a: string): Address => {
  if (!isAddress(a)) throw new Error(`not an address: ${a}`);
  return getAddress(a);
};
