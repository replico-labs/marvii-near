// The smart-account code the page uses (src/smart.ts), run against the real
// contracts on a local fork of Base Sepolia: Kernel v3.3, the passkey
// validator, the ECDSA signer and EntryPoint 0.7 as deployed there, plus our
// VenuePolicy deployed by contracts/script/DeployVenues.s.sol.
//
// A software P-256 key signs real WebAuthn assertions (authenticator data,
// client data JSON, DER signature) as a phone does. A stand-in bundler sends
// each operation to EntryPoint.handleOps from an anvil account and sponsors
// it with contracts/test/KernelFork.sol's TestPaymaster. Nothing touches a
// live network.
//
// Run by e2e/smart.sh, which starts anvil and deploys the policy:
//   RPC=http://127.0.0.1:8645 POLICY=0x… PAYMASTER=0x… node e2e/smart.mjs
import { createHash, generateKeyPairSync, randomBytes, sign as nodeSign } from 'node:crypto';
import { concat, encodeAbiParameters, encodeFunctionData, getAddress, keccak256, numberToHex, pad, parseAbi, parseEther, toHex } from 'viem';
import { generatePrivateKey, privateKeyToAccount } from 'viem/accounts';
import * as smart from '../src/smart.ts';

const RPC = process.env.RPC ?? 'http://127.0.0.1:8645';
const POLICY = getAddress(process.env.POLICY);
const PAYMASTER = getAddress(process.env.PAYMASTER);
const CHAIN = 84532;
const WETH = '0x4200000000000000000000000000000000000006';
const rpc = smart.rpcAt(RPC);

let failures = 0;
const check = (ok, what) => {
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}`);
  if (!ok) failures++;
};

// --- The passkey: P-256, as the page stores it
const { publicKey, privateKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
const jwk = publicKey.export({ format: 'jwk' });
const b = (s) => Buffer.from(s, 'base64url').toString('hex');
const pk = { credentialId: randomBytes(16).toString('base64url'), publicKey: '04' + b(jwk.x) + b(jwk.y) };
const sha = (x) => createHash('sha256').update(x).digest();
const passkeySign = async (challengeHex) => {
  const authenticatorData = Buffer.concat([sha('near.marvii.tech'), Buffer.from([0x05]), Buffer.alloc(4)]);
  const clientDataJSON = JSON.stringify({ type: 'webauthn.get', challenge: Buffer.from(challengeHex, 'hex').toString('base64url'), origin: 'https://near.marvii.tech', crossOrigin: false });
  const signature = nodeSign('sha256', Buffer.concat([authenticatorData, sha(clientDataJSON)]), privateKey);
  return { authenticatorData: authenticatorData.toString('hex'), clientDataJSON, signature: signature.toString('hex') };
};

// --- A stand-in bundler: sponsors with the test paymaster, sends to handleOps
const epAbi = parseAbi([
  'struct PackedUserOperation { address sender; uint256 nonce; bytes initCode; bytes callData; bytes32 accountGasLimits; uint256 preVerificationGas; bytes32 gasFees; bytes paymasterAndData; bytes signature; }',
  'function handleOps(PackedUserOperation[] ops, address beneficiary)',
  'event UserOperationEvent(bytes32 indexed userOpHash, address indexed sender, address indexed paymaster, uint256 nonce, bool success, uint256 actualGasCost, uint256 actualGasUsed)',
]);
const u128 = (hi, lo) => pad(numberToHex((BigInt(hi) << 128n) | BigInt(lo)), { size: 32 });
function pack(op) {
  return {
    sender: op.sender,
    nonce: BigInt(op.nonce),
    initCode: op.factory ? concat([op.factory, op.factoryData]) : '0x',
    callData: op.callData,
    accountGasLimits: u128(op.verificationGasLimit, op.callGasLimit),
    preVerificationGas: BigInt(op.preVerificationGas),
    gasFees: u128(op.maxPriorityFeePerGas, op.maxFeePerGas),
    paymasterAndData: op.paymaster ? concat([op.paymaster, pad(numberToHex(BigInt(op.paymasterVerificationGasLimit)), { size: 16 }), pad(numberToHex(BigInt(op.paymasterPostOpGasLimit)), { size: 16 }), op.paymasterData ?? '0x']) : '0x',
    signature: op.signature,
  };
}
const [bundlerEoa] = await rpc('eth_accounts', []);
// A fresh address for the refund: on a Base Sepolia fork, anvil's default
// accounts have code (EIP-7702 delegations someone set) and refuse ETH.
const BENEFICIARY = privateKeyToAccount(generatePrivateKey()).address;
const receipts = new Map();
const USER_OP_EVENT = keccak256(toHex('UserOperationEvent(bytes32,address,address,uint256,bool,uint256,uint256)'));
async function handleOps(packed) {
  const data = encodeFunctionData({ abi: epAbi, functionName: 'handleOps', args: [[packed], BENEFICIARY] });
  // Simulate first, so a refusal shows its reason (FailedOp, FailedOpWithRevert).
  const sim = await fetch(RPC, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_call', params: [{ from: bundlerEoa, to: smart.ENTRY_POINT, data, gas: numberToHex(10_000_000) }, 'latest'] }) }).then((x) => x.json());
  if (sim.error) {
    const err = new Error(`handleOps refused: ${sim.error.data ?? sim.error.message}`);
    err.revertData = sim.error.data;
    throw err;
  }
  const tx = await rpc('eth_sendTransaction', [{ from: bundlerEoa, to: smart.ENTRY_POINT, data, gas: numberToHex(10_000_000) }]);
  for (let i = 0; i < 50; i++) {
    const r = await rpc('eth_getTransactionReceipt', [tx]);
    if (r) return r;
    await new Promise((res) => setTimeout(res, 200));
  }
  throw new Error('no receipt');
}
const bundler = async (method, params) => {
  if (method === 'zd_getUserOperationGasPrice') return { standard: { maxFeePerGas: '0x0', maxPriorityFeePerGas: '0x0' } };
  if (method === 'zd_sponsorUserOperation') {
    return { callGasLimit: '0x2dc6c0', verificationGasLimit: '0x2dc6c0', preVerificationGas: '0x186a0', paymaster: PAYMASTER, paymasterVerificationGasLimit: '0x186a0', paymasterPostOpGasLimit: '0x0', paymasterData: '0x' };
  }
  if (method === 'eth_sendUserOperation') {
    const r = await handleOps(pack(params[0]));
    if (r.status !== '0x1') throw new Error('handleOps reverted');
    const ev = r.logs.find((l) => l.topics[0] === USER_OP_EVENT);
    const hash = ev.topics[1];
    receipts.set(hash, { success: BigInt('0x' + ev.data.slice(2 + 64, 2 + 128)) === 1n, receipt: { transactionHash: r.transactionHash } });
    return hash;
  }
  if (method === 'eth_getUserOperationReceipt') return receipts.get(params[0]) ?? null;
  throw new Error(`stand-in bundler: ${method}`);
};

// --- 1. The address, before deployment
const account = await smart.accountAddress(rpc, pk);
check(!(await smart.isDeployed(rpc, account)), `counterfactual account ${account}`);
const { factory } = await smart.factoryArgs(rpc, pk);
check(factory === smart.META_FACTORY, 'deployment through ZeroDev\'s meta factory');
const state = await smart.policyState(rpc, POLICY);
check(state.version.length > 0 && !state.paused, `policy ${state.version}, not paused`);

// --- 2. One passkey tap: deploy the account and install the session
const sessionKey = privateKeyToAccount(generatePrivateKey());
const friend = privateKeyToAccount(generatePrivateKey()).address;
const permissionId = smart.newPermissionId();
const grant = {
  venues: 1n << 1n, // VenueKind.WRAPPER
  caps: [{ token: WETH, dailySpend: parseEther('0.5'), dailyBorrow: 0n }],
  recipients: [friend],
  perps: { maxOrderUsd: 0n, dailyUsd: 0n, maxLeverageBps: 0n },
};
const install = smart.installCall(account, permissionId, POLICY, smart.policyData(30 * 86400, grant), sessionKey.address, await smart.validationNonce(rpc, account, false, permissionId));
let h = await smart.sendAsPasskey({ chainId: CHAIN, rpc, bundler, pk, callData: install, sign: passkeySign });
let r = await smart.waitForOp(bundler, h);
check(r.success, 'deploy + install in one passkey operation');
check(await smart.isDeployed(rpc, account), 'account deployed');
check(await smart.sessionInstalled(rpc, account, permissionId), 'session installed');

// --- 3. The session key: wrap 0.1 ETH
await rpc('anvil_setBalance', [account, numberToHex(parseEther('1'))]);
const erc20 = parseAbi(['function balanceOf(address) view returns (uint256)', 'function deposit() payable']);
const kernelExec = parseAbi(['function execute(bytes32 mode, bytes executionCalldata)']);
const executions = (calls) =>
  encodeAbiParameters([{ type: 'tuple[]', components: [{ name: 'target', type: 'address' }, { name: 'value', type: 'uint256' }, { name: 'callData', type: 'bytes' }] }], [calls]);
const batchOf = (calls) => encodeFunctionData({ abi: kernelExec, functionName: 'execute', args: [pad('0x01', { size: 32, dir: 'right' }), executions(calls)] });
async function sessionOp(calls, { sponsored = true, fee = 0n } = {}) {
  const nonce = BigInt(await rpc('eth_call', [{ to: smart.ENTRY_POINT, data: encodeFunctionData({ abi: parseAbi(['function getNonce(address,uint192) view returns (uint256)']), functionName: 'getNonce', args: [account, smart.permissionNonceKey(permissionId)] }) }, 'latest']));
  const op = {
    sender: account, nonce, callData: batchOf(calls),
    callGasLimit: 1_000_000n, verificationGasLimit: 1_000_000n, preVerificationGas: 100_000n,
    maxFeePerGas: fee, maxPriorityFeePerGas: fee,
    ...(sponsored ? { paymaster: PAYMASTER, paymasterVerificationGasLimit: 100_000n, paymasterPostOpGasLimit: 0n, paymasterData: '0x' } : {}),
    signature: '0x',
  };
  const sig = await sessionKey.sign({ hash: smart.userOpHash(op, CHAIN) });
  op.signature = concat(['0xff', sig]);
  return op;
}
const touch = smart.touchCall(POLICY, permissionId);
const wethBal = async (a) => BigInt(await rpc('eth_call', [{ to: WETH, data: encodeFunctionData({ abi: erc20, functionName: 'balanceOf', args: [a] }) }, 'latest']));
r = await handleOps(pack(await sessionOp([{ target: WETH, value: parseEther('0.1'), callData: encodeFunctionData({ abi: erc20, functionName: 'deposit' }) }, touch])));
check(r.status === '0x1' && (await wethBal(account)) === parseEther('0.1'), 'session key wraps 0.1 ETH');
// The policy refuses a session operation that would pay its own gas.
r = await handleOps(pack(await sessionOp([touch], { sponsored: false, fee: 1_000_000_000n }))).catch(() => ({ status: '0x0' }));
check(r.status !== '0x1', 'self-paid session operation refused');

// --- 4. The passkey revokes it; the key stops working at once
h = await smart.sendAsPasskey({ chainId: CHAIN, rpc, bundler, pk, callData: smart.revokeCall(account, permissionId), sign: passkeySign });
r = await smart.waitForOp(bundler, h);
check(r.success && !(await smart.sessionInstalled(rpc, account, permissionId)), 'passkey revokes the session');
r = await handleOps(pack(await sessionOp([{ target: WETH, value: parseEther('0.1'), callData: encodeFunctionData({ abi: erc20, functionName: 'deposit' }) }, touch]))).catch(() => ({ status: '0x0' }));
check(r.status !== '0x1' && (await wethBal(account)) === parseEther('0.1'), 'revoked session key refused');

// --- 5. A second install with a fresh ID works after the revoke
const second = smart.newPermissionId();
h = await smart.sendAsPasskey({ chainId: CHAIN, rpc, bundler, pk, callData: smart.installCall(account, second, POLICY, smart.policyData(30 * 86400, grant), sessionKey.address, await smart.validationNonce(rpc, account, true, second)), sign: passkeySign });
r = await smart.waitForOp(bundler, h);
check(r.success && (await smart.sessionInstalled(rpc, account, second)), 'a new session installs on the deployed account');

console.log(failures ? `${failures} failed` : 'all passed');
process.exit(failures ? 1 : 0);
