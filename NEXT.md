# Marvii on NEAR: next tasks

Planned, not started. Nothing here is built or tested yet.

## 1. Upgradable wallet code

Today every wallet points at its code by hash (`GlobalContractId::CodeHash(909f39dd…)`, `core/src/lib.rs`), and `defuse-wallet` refuses `DeployContract`, so wallet code can never change. The current testnet wallets are left as they are; new wallets start on the upgradable setup and get new addresses (the code pointer is part of the address, and so are every chain's Chain Signatures addresses).

The wallet code itself stays unmodified. Upgrades go through near/intents' own Global Deployer (`contracts/global-deployer`):

1. Build the wallet (`defuse-wallet-webauthn-p256`) and the Global Deployer from near/intents.
2. Publish the Global Deployer by code hash (immutable).
3. Create our deployer instance: a deterministic account whose state is `owner_id = <owner>`, `with_index(1)`, `pre_approve(<wallet hash>)`. Its account ID is the permanent name of "Marvii wallet code".
4. Call `gd_deploy(<wallet wasm>)` on it (permissionless; the code must match the approved hash).
5. Point new wallets at it: `GlobalContractId::AccountId(<instance>)` in `core`. The relayer (`wallet_code_hash` becomes the instance's account), the page's `core` wasm, the SDK and devtool follow. Add `devtool publish-deployer` for steps 2–4.
6. Each upgrade: the owner calls `gd_approve(<old hash>, <new hash>)`, then anyone calls `gd_deploy(<new wasm>)`. Every wallet runs the new code on its next call, with the same address, passkey key, nonces and extensions.

Rules and checks:

- A new version must read the previous version's stored state exactly. No per-wallet migration runs, so new fields go under new storage keys, created when first needed.
- Test every upgrade on testnet with a trivial version first (e.g. an added `version` view) and check an existing wallet keeps its address, key, nonce and extension.
- Unverified: that a wallet pointing at `AccountId(<instance>)` still fits the zero-balance account limit as the code-hash version does. Test this first.
- Before mainnet: the owner of the instance can push code to every wallet at once. Make it a time-lock contract (2–7 days) controlled by a multisig, so users see a pending `approved_hash` and can leave first. Build reproducibly so anyone can check the hash against the published source.
- Decide before mainnet: keep the shared upgrade (above), or fork the wallet so each user upgrades their own wallet with their passkey (no shared upgrade key, but a change to near/intents' code).

## 2. Key changes and post-quantum readiness (wallet v2)

v1 holds one P-256 key, fixed at creation. v2 (shipped as an upgrade through task 1) should be able to change keys without changing the address:

- A list of keys, each tagged with its signature scheme, instead of one fixed P-256 key. v2 keeps reading v1's key field and adds the list under a new storage key.
- `add_key` / `remove_key`, signed by a current key, with a delay the owner can cancel, so a stolen key can't silently replace the others.
- This also gives the second passkey for recovery.
- The page: add a new passkey with one tap of the old one, then remove the old key.

Other smart accounts do the same: the address comes from the initial setup and owner keys are state (Safe `swapOwner`, Coinbase Smart Wallet owner list, Kernel root validator, Swig authorities).

## 3. Post-quantum signatures

- When post-quantum passkeys ship (FIDO is working on it; none shipped as far as we know), add a verifier for the new scheme through an upgrade: a NEAR host function if NEAR adds one (cheap), or verification in the contract's wasm (works now, more gas).
- Each wallet's P-256 public key is on-chain from creation (it's in the `StateInit`). A future quantum attacker could derive the private key from it, so users must add the new key and **remove** the P-256 key before that is practical. Plan the switch early.

Order: 1, then 2 (useful at once for a second passkey), then 3 when the standards and passkeys exist.
