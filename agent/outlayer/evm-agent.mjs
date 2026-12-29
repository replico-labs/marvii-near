// An agent acting on a user's smart account through its session, with the
// session key inside OutLayer's TEE (src/evm.rs). This script holds no key:
// it builds the UserOperation, asks the module to sign it (an OutLayer run,
// a NEAR transaction), checks the signature, and sends the operation through
// the relayer's ZeroDev endpoint. The session's policy (VenuePolicy) checks
// every call on-chain.
//
//   node evm-agent.mjs address
//   ACCOUNT=0x… PERMISSION=0x12345678 node evm-agent.mjs wrap <chain id> <amount in ether>
//
// The user installs the session on near.marvii.tech (Account → Smart account)
// for the address `address` prints; the page shows the session ID.
// Needs viem where it runs, like agent.mjs.
// Env: DEVTOOL (the devtool binary, which pays for runs from `tee-operator`),
// MODULE (the built module), POLICY (VenuePolicy's address), RELAYER.
import { execFileSync } from 'node:child_process';
import { concat, encodeAbiParameters, encodeFunctionData, getAddress, numberToHex, pad, parseAbi, parseEther, recoverAddress } from 'viem';
import { getUserOperationHash } from 'viem/account-abstraction';

const RELAYER = process.env.RELAYER ?? 'https://relayer.marvii.xyz';
const ENTRY_POINT = '0x0000000071727De22E5E9d8BAf0edAc6f37da032';
// Each testnet's wrapped native coin (the WRAPPER venue, contracts/src/VenueTable.sol).
const WRAPPED = {
  84532: '0x4200000000000000000000000000000000000006',
  11155111: '0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14',
  421614: '0x980B62Da83eFf3D4576C647993b0c1D7faf17c73',
  11155420: '0x4200000000000000000000000000000000000006',
  97: '0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd',
  43113: '0x1D308089a2D1Ced3f1Ce36B1FcaF815b07217be3',
  998: '0x5555555555555555555555555555555555555555',
};
const RPC = {
  84532: 'https://sepolia.base.org',
  11155111: 'https://ethereum-sepolia-rpc.publicnode.com',
  421614: 'https://sepolia-rollup.arbitrum.io/rpc',
  11155420: 'https://sepolia.optimism.io',
  97: 'https://bsc-testnet-rpc.publicnode.com',
  43113: 'https://api.avax-test.network/ext/bc/C/rpc',
  998: 'https://rpc.hyperliquid-testnet.xyz/evm',
};
if (!process.env.DEVTOOL || !process.env.MODULE) throw new Error('set DEVTOOL and MODULE');

const runModule = (input) => {
  const out = JSON.parse(execFileSync(process.env.DEVTOOL, ['outlayer-run', process.env.MODULE, JSON.stringify(input)], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] }));
  if (out.error) throw new Error(`module: ${out.error}`);
  return out;
};

async function rpc(url, method, params) {
  const r = await fetch(url, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }) }).then((r) => r.json());
  if (r.error) throw new Error(`${method}: ${r.error.message ?? JSON.stringify(r.error)}`);
  return r.result;
}
const bundler = (chain, method, params) => rpc(`${RELAYER}/evm/${chain}/rpc`, method, params);

const word = (hi, lo) => pad(numberToHex((BigInt(hi) << 128n) | BigInt(lo)), { size: 32 });
/** The packed form the module takes (EntryPoint 0.7's PackedUserOperation, no signature). */
const packed = (op) => ({
  sender: op.sender,
  nonce: pad(numberToHex(op.nonce), { size: 32 }),
  initCode: '0x',
  callData: op.callData,
  accountGasLimits: word(op.verificationGasLimit, op.callGasLimit),
  preVerificationGas: pad(numberToHex(op.preVerificationGas), { size: 32 }),
  gasFees: word(op.maxPriorityFeePerGas, op.maxFeePerGas),
  paymasterAndData: concat([op.paymaster, pad(numberToHex(op.paymasterVerificationGasLimit), { size: 16 }), pad(numberToHex(op.paymasterPostOpGasLimit), { size: 16 }), op.paymasterData]),
});
const hexify = (op) => Object.fromEntries(Object.entries(op).map(([k, v]) => [k, typeof v === 'bigint' ? numberToHex(v) : v]));

async function send(chain, account, permissionId, calls) {
  const policy = getAddress(process.env.POLICY ?? '');
  const touch = { target: policy, value: 0n, callData: encodeFunctionData({ abi: parseAbi(['function touch(bytes32 id)']), functionName: 'touch', args: [pad(permissionId, { size: 32, dir: 'right' })] }) };
  const executions = encodeAbiParameters([{ type: 'tuple[]', components: [{ name: 'target', type: 'address' }, { name: 'value', type: 'uint256' }, { name: 'callData', type: 'bytes' }] }], [[...calls, touch]]);
  const callData = encodeFunctionData({ abi: parseAbi(['function execute(bytes32 mode, bytes executionCalldata)']), functionName: 'execute', args: [pad('0x01', { size: 32, dir: 'right' }), executions] });
  const key = (2n << 176n) | (BigInt(permissionId) << 144n);
  const nonce = BigInt(await rpc(RPC[chain], 'eth_call', [{ to: ENTRY_POINT, data: encodeFunctionData({ abi: parseAbi(['function getNonce(address,uint192) view returns (uint256)']), functionName: 'getNonce', args: [account, key] }) }, 'latest']));
  const fees = (await bundler(chain, 'zd_getUserOperationGasPrice', [])).standard;
  let op = { sender: account, nonce, callData, callGasLimit: 0n, verificationGasLimit: 0n, preVerificationGas: 0n, maxFeePerGas: BigInt(fees.maxFeePerGas), maxPriorityFeePerGas: BigInt(fees.maxPriorityFeePerGas), signature: concat(['0xff', `0x${'11'.repeat(64)}1b`]) };
  const s = await bundler(chain, 'zd_sponsorUserOperation', [{ chainId: chain, userOp: hexify(op), entryPointAddress: ENTRY_POINT, shouldOverrideFee: false, shouldConsume: true }]);
  op = {
    ...op,
    callGasLimit: BigInt(s.callGasLimit), verificationGasLimit: BigInt(s.verificationGasLimit), preVerificationGas: BigInt(s.preVerificationGas),
    paymaster: getAddress(s.paymaster), paymasterVerificationGasLimit: BigInt(s.paymasterVerificationGasLimit), paymasterPostOpGasLimit: BigInt(s.paymasterPostOpGasLimit), paymasterData: s.paymasterData,
    ...(s.maxFeePerGas ? { maxFeePerGas: BigInt(s.maxFeePerGas), maxPriorityFeePerGas: BigInt(s.maxPriorityFeePerGas) } : {}),
  };
  const out = runModule({ operation: 'sign_user_op', chain_id: chain, user_op: packed(op) });
  // The module computed the hash itself; it must be the one EntryPoint will check.
  const hash = getUserOperationHash({ userOperation: op, entryPointAddress: ENTRY_POINT, entryPointVersion: '0.7', chainId: chain });
  if (out.user_op_hash !== hash) throw new Error('the module hashed a different operation');
  const signer = await recoverAddress({ hash, signature: `0x${out.signature.slice(4)}` });
  if (signer !== getAddress(out.address)) throw new Error('signature does not match the module key');
  op.signature = out.signature;
  const opHash = await bundler(chain, 'eth_sendUserOperation', [hexify(op), ENTRY_POINT]);
  console.log('sent', opHash);
  for (let i = 0; i < 40; i++) {
    const r = await bundler(chain, 'eth_getUserOperationReceipt', [opHash]).catch(() => null);
    if (r) return console.log(r.success ? 'done' : 'ran but failed', r.receipt?.transactionHash);
    await new Promise((res) => setTimeout(res, 3000));
  }
  console.log('no receipt yet');
}

const [cmd, ...args] = process.argv.slice(2);
if (cmd === 'address') {
  console.log(runModule({ operation: 'evm_address' }).address);
} else if (cmd === 'wrap') {
  const chain = Number(args[0]);
  if (!WRAPPED[chain]) throw new Error('chain has no wrapped native coin in the table');
  const account = getAddress(process.env.ACCOUNT ?? '');
  const permissionId = process.env.PERMISSION;
  if (!/^0x[0-9a-fA-F]{8}$/.test(permissionId ?? '')) throw new Error('set PERMISSION to the session ID the page showed');
  await send(chain, account, permissionId, [{ target: WRAPPED[chain], value: parseEther(args[1]), callData: '0xd0e30db0' }]);
} else {
  console.log('usage: evm-agent.mjs address | wrap <chain id> <amount>');
}
