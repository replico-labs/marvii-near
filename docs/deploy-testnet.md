# Testnet deployment: EVM policies and the NEAR side

Written 28 December 2026. What to run, in order, and what each step needs from the owner. Claude doesn't push to `replico-labs/marvii-near`; the owner copies this repo's work there and runs these commands from that checkout. There, `near/`'s contents sit at the root, so drop the `near/` prefix from the paths below (`near/relayer` is `relayer`); `contracts/` keeps its name.

## Decisions first

| Decision | Needed by | Notes |
|---|---|---|
| Pause holder address (a multisig) | EVM step 2 | Fixed at deployment: it is part of `MarviiPause`'s address, and so of `VenuePolicy`'s. A new holder means a new switch and a new policy version. The same holder on every chain keeps one address everywhere. |
| Venue list signed off (`docs/venues-evm.md`, `docs/venues-v1.md`) | EVM step 2 | The testnet table is fixed in the policy's bytecode; any change after is a new version. |
| Time-lock proposer and guardians, delay (at least 2 days) | NEAR step 4 | `devtool timelock-create`; a multisig as proposer before mainnet. |
| Tempo: Pimlico, or leave Tempo out | EVM step 4 | ZeroDev has no plan for chain 42431. |
| Who may get sponsored EVM operations | before announcing EVM sessions | The relayer forwards any of the allowed bundler calls for the ten testnets and caps sponsorships at `MARVII_EVM_SPONSOR_HOUR` an hour, all users together. ZeroDev's dashboard can add its own gas policies on top. |

## EVM: session policy version 1

`contracts/script/DeployVenues.s.sol` deploys the seven checker modules, the testnet venue table (`VenueTable`), the pause switch (`MarviiPause`) and `VenuePolicy`, by CREATE2 through the standard deployer `0x4e59…956C`, so each lands at the same address on every chain. Nothing has an owner or a proxy. A re-run skips what is already there, and after deploying it reads back the policy's table, switch and holder.

1. Prepare a checkout: `git submodule update --init contracts/lib/kernel contracts/lib/solady contracts/lib/forge-std`; Foundry 1.5.1 and solc 0.8.28 (CLAUDE.md, cloud notes). `forge build --offline`.
2. Dry run on one chain; it prints every address and the gas:

   ```
   cd contracts
   export MARVII_PAUSE_HOLDER=<holder address>
   forge script script/DeployVenues.s.sol --offline --rpc-url https://sepolia.base.org
   ```

   The addresses depend on the holder and on the exact build, so use the ones this prints (a placeholder holder gave the same addresses on Base Sepolia and Monad testnet). About 32 million gas in all, the largest single deployment about 7.3 million (`VenuePolicy`).
3. Deploy, chain by chain, with a funded deployer key (from the environment, never typed into chat):

   ```
   forge script script/DeployVenues.s.sol --offline --rpc-url <rpc> --broadcast --private-key "$MARVII_DEPLOYER_KEY"
   ```

   | Chain | ID | RPC (public) |
   |---|---|---|
   | Base Sepolia | 84532 | https://sepolia.base.org |
   | Ethereum Sepolia | 11155111 | any Sepolia RPC |
   | Arbitrum Sepolia | 421614 | https://sepolia-rollup.arbitrum.io/rpc |
   | OP Sepolia | 11155420 | https://sepolia.optimism.io |
   | BNB testnet | 97 | https://bsc-testnet-rpc.publicnode.com (BNB's own `data-seed-prebsc` nodes refused connections on 28 December 2026) |
   | Polygon Amoy | 80002 | https://polygon-amoy.drpc.org |
   | Avalanche Fuji | 43113 | https://api.avax-test.network/ext/bc/C/rpc |
   | Monad testnet | 10143 | https://testnet-rpc.monad.xyz |
   | HyperEVM testnet | 998 | https://rpc.hyperliquid-testnet.xyz/evm |

   **HyperEVM:** small blocks hold 2 million gas, and 8 of the 10 deployments need more (up to 7.3 million). Switch the deployer to big blocks first (Hyperliquid's `evmUserModify` action with `usingBigBlocks: true`), deploy, then switch back.

   **Monad** charges the full gas limit, not gas used: expect the bill to follow forge's estimates.
4. **Tempo (42431)** has no native coin, and fees are paid in a stablecoin, which `forge script` doesn't send. Leave it out of this round unless the owner picks a bundler. Deploying there needs a Tempo-aware sender, like `scripts/src/prove-tempo.ts`.
5. Record the addresses in `docs/venues-v1.md` and CLAUDE.md Section 3, and check each chain shows the same ones.

Pausing: the holder calls `MarviiPause.setPaused(true)`. Every session-key operation then reverts at its closing `touch`, and fills of orders a session registered (Seaport, Polymarket, Limitless) are refused. Passkey operations are untouched, so users can still revoke, withdraw or upgrade. `setPaused(false)` restores what each passkey had granted.

## NEAR: extension, TEE agent, wallet upgrades

The extension changed on 28 December 2026 (EVM venues moved to the smart account; Opinion trades from its Safe; the new `opinion_safe_tx` and `opinion_api_key` actions), so it is a new version on a new account.

1. **Extension.** Build (`cargo near build`, or `near/scripts/repro-build.sh near/extension` for a reproducible build), then `devtool deploy-extension <wasm>`. It goes to a new account (about 4 NEAR), so the current one keeps running: wallets move with one passkey tap, as the page already offers, and grants are made again on the new one.
2. **Relayer** (Railway): set `MARVII_NEAR_EXTENSION` to the new account, and put the old one at the front of `MARVII_NEAR_KNOWN_EXTENSIONS`. Check `https://relayer.marvii.xyz/config`.
   For EVM operations, also set `ZERODEV_PROJECT_ID` (and `ZERODEV_PROJECT_ID_<chain id>` where a chain uses its own project), and optionally `MARVII_EVM_SPONSOR_HOUR` (default 300). Without a project ID, `/evm/<chain>/rpc` answers 503. Check it: `curl -s -X POST https://relayer.marvii.xyz/evm/84532/rpc -d '{"jsonrpc":"2.0","id":1,"method":"eth_supportedEntryPoints","params":[]}'` lists EntryPoint 0.7.
3. **TEE agent** (OutLayer): a new build, so a new key for both its keys. The action list changed (`opinion_safe_tx`, `opinion_api_key`), and it now also declares a secp256k1 key (`marvii-evm`) for EVM sessions, with the `evm_address` and `sign_user_op` operations (`src/evm.rs`).
   - `cd near/agent/outlayer && cargo build --release --target wasm32-wasip2` (this checkout's build: sha256 `73fa3b20…ae2e`)
   - `devtool outlayer-upload <module.wasm>`
   - add its hash at the front of `TEE_MODULES` in `near/web/src/main.ts`
   - grant the new ed25519 key again
   - `DEVTOOL=… MODULE=… node evm-agent.mjs address` prints the EVM session key's address; set it as `VITE_TEE_EVM_SIGNER` on the page (step 5). The key belongs to this build and the operator account, so every user's EVM session shares this one signer address; each user's grant is still checked separately on-chain.
4. **Wallet upgrades** (`near/NEXT.md`, task 1):
   - `MARVII_GD_PUBLISHED=1 devtool publish-deployer <gd.wasm> <wallet.wasm>`, with near/intents' Global Deployer v0.2.0 and the `aa7487c2…` wallet;
   - set `MARVII_NEAR_WALLET_CODE` on the relayer;
   - `devtool timelock-create` with the chosen proposer, guardians and delay, and hand the instance to it;
   - queue wallet v2.
5. **Page** (Cloudflare Pages, `near/web`): it rebuilds on push. Set, at build time:
   - `VITE_VENUE_POLICY`: the `VenuePolicy` address the EVM deployment printed (the same on every chain). Without it the smart-account screen says it isn't available yet.
   - `VITE_TEE_EVM_SIGNER`: the module's EVM address from step 3, filled in as the agent's key.

   Check:
   - a grant with an Opinion Safe: the approval screen reads the Safe on BNB Chain (`bsc-dataseed.bnbchain.org`) and blocks approval unless the account's EVM address is its only owner, with threshold 1 and no modules;
   - **Permissions → New → Add a key by hand → Base Sepolia**: grant an agent (one passkey tap sets up the address there and installs the grant); it appears in Permissions and on its own page with today's spending; run `ACCOUNT=… PERMISSION=… POLICY=… node evm-agent.mjs wrap 84532 0.001`; revoke it from its page.

## EVM sessions: what is built and how it was checked

- **The page** (`near/web/src/smart.ts`, `smart-ui.ts`; decided 28 December 2026: the EVM smart account lives in the NEAR wallet, owned by its passkey). Users never see "smart account": EVM agents use the same Permissions screens as the others. New permission (added by hand) has place chips, Hyperliquid and payments or one EVM chain; for a chain it picks venues from the chain's table, daily caps per token and recipients, shows them in plain words, and one passkey tap sends the operation that deploys the account (first time) and installs the grant. The agent then shows in the Permissions list and on its own page (today's spending read from the policy's `usedToday`), with Revoke. The EVM code loads only when needed, since it brings viem. An agent can also ask by permission link, as for NEAR: `#/connect?r=` with `{ v: 1, app: { name }, evm: { chain_id, signer, venues: [kind…], caps: [{ token, daily }], recipients, idle_days } }`; the page checks every venue and token against that chain's table and shows it on the same New permission sheet. Only the wallet's first passkey owns the account; a wallet opened with an added passkey is told to use the first.
- **The signer**: the OutLayer module's secp256k1 key. OutLayer's own interface (`wit/signing-keys.wit`) declares secp256k1 keys, so the open question in CLAUDE.md Section 4 is answered on paper. No live run has been made yet: this environment has no NEAR keys. The module signs only a session UserOperation whose EntryPoint 0.7 hash it computes itself, on a Marvii testnet, with a permission nonce, no deployment, Kernel's `execute`, and a paymaster or a zero fee. Module tests: the hash matches Base Sepolia's EntryPoint `getUserOpHash`, the address matches a known key, and each refusal.
- **The sender**: the relayer's `POST /evm/<chain>/rpc` (`near/relayer/src/evm.rs`), forwarding only bundler and paymaster methods, only for EntryPoint 0.7, with the project ID on the server.
- **Self-paid gas is refused on-chain** (`SessionPolicyBase`, `SelfPaidGas`): a session operation must name a paymaster or offer no fee, so a session key can't spend the account's native coin on gas. Tempo's zero gas price passes.
- **End to end** (`near/web/e2e/smart.sh`, on a local fork of Base Sepolia, our policy deployed by the deploy script): the page's own code built and signed with real-format WebAuthn assertions from a software P-256 key. Checked: the address from Kernel's factory; one operation deploys and installs; the session key wraps ETH; a self-paid session operation is refused; the passkey revokes and the key is refused at once; a new session installs after. All 11 checks passed. The stand-in bundler calls `handleOps` directly, so ZeroDev's own simulation and sponsorship are first exercised on testnet.
- **Not checked yet:** a real phone's passkey against the validator (the fork used a software key in the same format), ZeroDev's sponsorship of these exact operations, and an OutLayer run of `sign_user_op`.
- **One passkey tap per chain.** Passkey validator 0.0.3 checks the WebAuthn challenge against exactly one operation hash, and EntryPoint 0.7's hash includes the chain ID (verified source, the same code on Base Sepolia, and the fork test). Enabling a session on several chains with one tap would need another root validator, such as a multi-chain WebAuthn validator, which is not checked or installed.
