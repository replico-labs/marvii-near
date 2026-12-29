# Marvii on NEAR: next tasks

Task 1 is built and tested on a local sandbox (26 December 2026), not deployed. Tasks 2 and 3 are not started.

## 1. Upgradable wallet code

Today every wallet points at its code by hash (`GlobalContractId::CodeHash(909f39dd…)`, `core/src/lib.rs`), and `defuse-wallet` refuses `DeployContract`, so wallet code can never change. The current testnet wallets are left as they are; new wallets start on the upgradable setup and get new addresses (the code pointer is part of the address, and so are every chain's Chain Signatures addresses).

The wallet code itself stays unmodified. Upgrades go through near/intents' own Global Deployer (`contracts/global-deployer`):

1. Build the wallet (`defuse-wallet-webauthn-p256`) and the Global Deployer from near/intents.
2. Publish the Global Deployer by code hash (immutable).
3. Create our deployer instance: a deterministic account whose state is `owner_id = <owner>`, `with_index(1)`, `pre_approve(<wallet hash>)`. Its account ID is the permanent name of "Marvii wallet code".
4. Call `gd_deploy(<wallet wasm>)` on it (permissionless; the code must match the approved hash).
5. Point new wallets at it: `GlobalContractId::AccountId(<instance>)` in `core`. The relayer (`wallet_code_hash` becomes the instance's account), the page's `core` wasm, the SDK and devtool follow. Add `devtool publish-deployer` for steps 2–4.
6. Each upgrade: the owner calls `gd_approve(<old hash>, <new hash>)`, then anyone calls `gd_deploy(<new wasm>)`. Every wallet runs the new code on its next call, with the same address, passkey key, nonces and extensions.

**Built 26 December 2026:**

- `core`: a wallet's code is either a code hash (the wallets created so far, which stay on it) or our deployer instance's account (`code_id`). The page's `core` wasm is rebuilt.
- Relayer: `MARVII_NEAR_WALLET_CODE` (the instance, for new wallets) alongside `MARVII_NEAR_WALLET_CODE_HASH` (the first wallets). `/config` returns `wallet_code` and `wallet_codes`; it relays for wallets on either.
- Page: new wallets use `wallet_code`; recovery tries every code and extension.
- Devtool: `publish-deployer <gd.wasm> <wallet.wasm>` (steps 2–4; `MARVII_WALLET_CODE_OWNER` sets the owner, `MARVII_GD_PUBLISHED=1` skips step 2), `upgrade-wallet <wasm>` (step 6), `wallet-code` (owner, current and approved hashes) and `upgrade-e2e`.
- **Tested** with `upgrade-e2e` on a local nearcore 2.14 sandbox (protocol 88, as testnet), with the Global Deployer and wallet built by `cargo near` from near/intents `32cd1f9`, and a v2 that differs only in its metadata version. All 12 checks passed:
  - the wallet is created with no NEAR, so it fits the zero-balance account limit (the open question below);
  - code the owner hasn't approved can't be deployed;
  - after the upgrade the wallet runs v2 at once, with the same address, passkey key and extensions;
  - a request signed on v1 can't be replayed (nonces kept), and new passkey requests work.
- Builds: wallet `a02e7e0a…` (upstream's command), Global Deployer `25f60cbb…` (base58 `3ZBhAPQi…`). Neither matches a published hash: testnet's wallet is `909f39dd…`, and near/intents' Global Deployer v0.2.0 is `8JK2g3kr…`. So our wallet code can't yet be rebuilt byte for byte from source; use cargo-near's reproducible (Docker) build before mainnet.

**Upgrade safety, built 26 December 2026:**

- **Time-lock** (`near/timelock`, `marvii-near-timelock` 1.0.0): the owner of the deployer instance. The `proposer` (a multisig before mainnet) queues `gd_approve` (or `gd_transfer_ownership`, to a later time-lock version); it waits at least the delay (2 days minimum, fixed in the build), in public (`list`); the proposer or a `guardian` can cancel; once ready, anyone runs it, within 14 days. Changing the delay, the proposer or the guardians is itself queued. No upgrade method; `devtool timelock-create` puts it on an account created with no access key, so nobody can ever replace it. 8 unit tests; `devtool timelock-e2e` on the sandbox passed every check (the old owner can't approve any more; cancel works; nothing runs or deploys before the delay; after it the code deploys and the time-lock stays owner).
- Devtool: `timelock-create <wasm> <account> <proposer> <guardians> <delay_ms>`, `upgrade-queue <wasm>`, `upgrade-execute <id> <wasm>` (with `MARVII_TIMELOCK`). Handing the instance over is `gd_transfer_ownership(<time-lock>)` from the current owner.
- **Reproducible builds:** `near/scripts/repro-build.sh <crate> [commit]` exports the commit with `git archive` and runs cargo-near's own container build (the image pinned by digest in the crate's `Cargo.toml`, with the NEP-330 build info). `REPRO_VARIANT` picks a build variant, `REPRO_SETTINGS` borrows another manifest's settings, `REPRO_PROXY=1` is only for networks like ours. Checked: it reproduces near/intents' published Global Deployer v0.2.0 exactly (`8JK2g3kr…`, tag `global-deployer/v0.2.0`, commit `ff7ebd2`), and two runs of each of our crates give identical bytes.
- **Code to use:**
  - Global Deployer: near/intents' published v0.2.0, `8JK2g3kr7qCbRDBmoLx7c9Zrz9TxPdANP7ocbQGE2fqP` (sha256 `6c711149…`). Its source is checked, so we don't publish our own; `publish-deployer` with `MARVII_GD_PUBLISHED=1` uses it. Tested on the sandbox with the time-lock and wallet v2.
  - Wallet v1 (the instance's first code): near/intents' passkey wallet (`contracts/wallet/signatures/webauthn/p256`) at `32cd1f9`, the commit wallet v2 is built on: sha256 `aa7487c2d48a1dd4c044df64be3a957abe66ef473afeb021f1c63d08c25eab12` (base58 `CUPNP3cK…`). Upstream gives that crate no build settings at that commit, so it is built with its ed25519 sibling's (the same image and command): `REPRO_SETTINGS=contracts/wallet/signatures/webauthn/ed25519/Cargo.toml REPRO_REPO=https://github.com/near/intents near/scripts/repro-build.sh contracts/wallet/signatures/webauthn/p256 32cd1f9788a347908164fbcc56525dc6542f158f` in a near/intents checkout. Tested on the sandbox (`keys-e2e`, 17 checks).
  - Our crates (`near/wallet`, `near/timelock`): their hash depends on the commit they are built from (it is in their metadata), so build them from the commit in marvii-near. Build wallet v2 for testnet and mainnet **without** `MARVII_KEY_DELAY_MS`, and the time-lock without `MARVII_TIMELOCK_MIN_DELAY_MS` (both only shorten the delays for local tests, and change the hash).
- Unverified: the source of testnet's first wallet code `909f39dd…`. It matches neither near/intents' wallet v0.1.0 nor v0.2.0 (`webauthn-p256`). The wallets already on it stay on it.

**To do:** on testnet: `publish-deployer` with v0.2.0 and the `aa7487c2…` wallet, then set `MARVII_NEAR_WALLET_CODE` on the relayer; `timelock-create` and hand the instance over; then queue wallet v2. Before mainnet: a multisig as proposer, guardians chosen by the owner.

Rules and checks:

- A new version must read the previous version's stored state exactly. No per-wallet migration runs, so new fields go under new storage keys, created when first needed.
- Test every upgrade on testnet with a trivial version first (e.g. an added `version` view) and check an existing wallet keeps its address, key, nonce and extension.
- Unverified: that a wallet pointing at `AccountId(<instance>)` still fits the zero-balance account limit as the code-hash version does. Test this first.
- Before mainnet: the owner of the instance can push code to every wallet at once, so it is the time-lock above (2 days minimum), with a multisig as proposer. Users see a queued approval and can leave first; anyone can check the hash against a reproducible build.
- Decide before mainnet: keep the shared upgrade (above), or fork the wallet so each user upgrades their own wallet with their passkey (no shared upgrade key, but a change to near/intents' code).

## 2. Key changes and post-quantum readiness (wallet v2)

v1 holds one P-256 key, fixed at creation. v2 (shipped as an upgrade through task 1) should be able to change keys without changing the address:

- A list of keys, each tagged with its signature scheme, instead of one fixed P-256 key. v2 keeps reading v1's key field and adds the list under a new storage key.
- `add_key` / `remove_key`, signed by a current key, with a delay the owner can cancel, so a stolen key can't silently replace the others.
- This also gives the second passkey for recovery.
- The page: add a new passkey with one tap of the old one, then remove the old key.

Other smart accounts do the same: the address comes from the initial setup and owner keys are state (Safe `swapOwner`, Coinbase Smart Wallet owner list, Kernel root validator, Swig authorities).

**Built 26 December 2026** (`near/wallet`, Marvii wallet 2.0.0, on near/intents' `wallet!` macro at `32cd1f9`):

- v1's state is untouched; v2 adds a key list under `marvii/keys` (added keys, whether the first was removed, a key nonce, pending changes). P-256 passkeys only for now; another scheme needs another upgrade.
- A request proof may name the key that made it (`"key"`, compressed hex); a proof that names none is the first passkey's, so v1 proofs still verify.
- `m_execute_keys(msg, proof)`: a current passkey signs `{chain_id, signer_id, nonce, expires_at_ms, action}` (propose an add or a remove, or cancel a pending change); the hash is `SHA-256("MARVII_WALLET_KEYS/V1" || borsh(msg))`. A change waits `MARVII_KEY_DELAY_MS` (build-time, default 2 days); any current passkey can cancel it, and anyone can apply it after (`m_apply_key_change`). At most 8 keys; the last can't be removed. `m_keys()` lists them.
- Limit: a stolen passkey can still spend at once (the delay guards the key list only). The wallet's address stays tied to the first passkey; a backup passkey keeps the wallet's account ID in its WebAuthn user handle so it can find the wallet.
- `core`: `key_message_hash` (written separately, checked against the wallet with shared vectors), `proof_key`, `verify_hash_proof`, `first_key_hex`. Relayer: `/wallet/keys` and `/wallet/keys/apply`; `/wallet/relay` accepts proofs by added keys the wallet lists. Page: Account › Passkeys lists keys and pending changes, adds a backup passkey, removes, cancels and applies; sign-in finds a wallet through a backup passkey.
- **Tested:** 6 unit tests, and `devtool keys-e2e` on the local sandbox (v1 wallet → v2 through the deployer, a 30-second delay build), all 17 checks passed: v1 proofs work after the upgrade; an unknown passkey can't propose; the second passkey works only after the delay; it removes the first, which then stops working; the last can't be removed; the wallet still needs no NEAR.
- **Not tested yet:** the relayer's two new endpoints and the page flow against a live wallet (they need v2 deployed on testnet first).
- **To do:** build v2 reproducibly (`near/scripts/repro-build.sh near/wallet`) from its marvii-near commit, then queue it on the testnet time-lock (`upgrade-queue`, then `upgrade-execute` after the delay).

## 3. Post-quantum signatures

- When post-quantum passkeys ship (FIDO is working on it; none shipped as far as we know), add a verifier for the new scheme through an upgrade: a NEAR host function if NEAR adds one (cheap), or verification in the contract's wasm (works now, more gas).
- Each wallet's P-256 public key is on-chain from creation (it's in the `StateInit`). A future quantum attacker could derive the private key from it, so users must add the new key and **remove** the P-256 key before that is practical. Plan the switch early.

Order: 1, then 2 (useful at once for a second passkey), then 3 when the standards and passkeys exist.
