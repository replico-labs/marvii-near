# contracts

Marvii's own on-chain policies, built with Foundry:

- `src/SessionPolicyBase.sol`: the rules every session policy enforces (CLAUDE.md Section 9)
- `src/CallAllowlistPolicy.sol`: v1.0.0, a fixed list of (contract, function) pairs approved by the passkey
- `src/VenuePolicy.sol` with `src/VenueTable.sol`: v1.0.0, venues built in by chain ID (CLAUDE.md Section 2, `docs/venues-v1.md`). Not deployed yet. More below.
- next: the guardian recovery module (Phase 7)

Rules: custom errors only, checks-effects-interactions, and Foundry tests for every policy (CLAUDE.md Section 9). Status and findings: `docs/phase2.md`.

## Venue policy (v1.0.0, testnets)

`VenueTable` holds the venues and listed assets for each testnet, picked by `block.chainid`; every address was read on-chain on 22 December 2026. The passkey's grant, given at install, picks:
- which kinds of venue the session may use (wrapping, Aave V3, SwapRouter02-style routers, Venus, GMX V2)
- which tokens it may touch, each with a daily spend cap and a daily borrow cap; a token not on the list may be added, but only approved, transferred and used with listed venues, and never borrowed
- who it may `transfer` to

What it enforces, on top of `SessionPolicyBase`:
- every recipient or beneficiary argument is the account (SwapRouter02's `address(1)`, "the caller", is accepted)
- exact approvals: `approve(spender, n)` must be followed at once by a call to that spender taking exactly `n` of that token; exact-output swaps and repays must also reset the approval to 0 later in the batch
- swaps route only through granted tokens, at most 3 hops
- daily caps: every operation that spends ends with `charge(id, meters, amounts)` and then `touch(id)`. Validation checks the charge lists exactly what the batch spends and borrows per token; `charge` adds it to the UTC day's totals during execution and reverts the whole batch past a cap

- GMX V2 (Arbitrum Sepolia, Fuji): fee and collateral go to the OrderVault and the order follows in the same batch; collateral must be a stablecoin from the table, valued at face value; each increase order is within the grant's per-order size and highest leverage, opened size counts toward a daily cap, and a decrease that takes collateral out must close enough size to keep the ratio. Receivers are the account; callbacks, UI fees, swap paths, swap orders, `updateOrder` and `multicall` are refused

Not in v1.0.0 yet: GMX deposits and withdrawals (GM liquidity), the other route-decoding routers (Universal Router, Curve, Aerodrome, Euler), and the mainnet table.

Size: the policy is 22.2 KB of the 24 KB limit. The mainnet table and the remaining routers won't fit in the same contract, so the next version will need to split the decoders out.

Gas: a GMX `createOrder` operation needs more than 3M call gas (the tests give it 15M).

Known limit: the policy can't read prices, so it can't stop a swap with a poor `amountOutMinimum`. A stolen session key could lose up to the day's cap to a sandwiched swap; the signer should check the minimum against a quote.

The policy hooks it needs (`_checkValueCall`, `_afterChecks`, `Context.memo`, non-view checks) were added to `SessionPolicyBase`, which changes the bytecode of `CallAllowlistPolicy` too. The deployed v1.0.0 `CallAllowlistPolicy` matches the sources at commit 0c458ff (the last change to them before this one); redeploying them from today's source would give new addresses.

## Build and test

```
git submodule update --init contracts/lib/kernel contracts/lib/solady contracts/lib/forge-std
cd contracts
~/.foundry/bin/forge test --offline
```

- **Pinned libraries (git submodules):**
  - Kernel at tag v3.3: the account the policies plug into
  - Solady at the commit Kernel v3.3 pins: the policies decode batches exactly as Kernel does
  - forge-std v1.11.0
- **Forks:** the tests fork Base Sepolia at a pinned block. The public RPC no longer serves that block, so set `BASE_SEPOLIA_RPC_URL` to an archive RPC (ZeroDev's works). The GMX tests fork Arbitrum Sepolia: set `ARBITRUM_SEPOLIA_RPC_URL` the same way.
- **Vendor addresses** (EntryPoint, Kernel factory, passkey validator, ECDSA signer) are never typed in by hand. `pnpm vendor:addresses` writes them to `vendor-addresses.json` from the vendor packages, and the tests check code exists at each one on the fork.

## Deploy

`script/Deploy.s.sol` deploys `CallAllowlistPolicy` by CREATE2 through the standard deterministic deployer (`0x4e59…956C`, the same code on every testnet), so it has one address on every chain. The address depends on the bytecode and the salt (`marvii.policies.v1`). Without `--broadcast` it only prints the address; a re-run skips what's deployed.

Per chain, when broadcasting:
- **Monad:** add `--gas-estimate-multiplier 200`. Forge sets gas limits from its own simulation with Ethereum's gas costs, and Monad charges more for storage access. Monad also bills the full limit, failed or not.
- **HyperEVM:** add `--legacy`; Foundry's fee estimate fails against its RPC. A policy's deployment needs big blocks.

The Protean DAO contracts (`FactoryRegistry`, `FactoryRegistryPolicy`, `ProteanDaos`) and their registry scripts were removed on 27 December 2026 (the DAO integration is set aside, CLAUDE.md Section 2). Their testnet deployments stay on-chain, unused; `docs/phase2.md` keeps their history.
