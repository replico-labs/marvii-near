# Solana: passkey accounts (Phase 8), first checks

29 December 2026. The first step of the roadmap item "native smart accounts on the P-256 chains" (`docs/p256-chains.md`), and of CLAUDE.md Phase 8.

## Checked on-chain (29 December 2026)

- **The P-256 precompile is live on devnet and mainnet.** `Secp256r1SigVerify1111111111111111111111111` is an executable native program (owner `NativeLoader1111…`) on both (`getAccountInfo`; devnet slot 538,536,947, mainnet slot 487,559,840).
- **Swig** (`swigypWHEksbC64pWKwah1WTeh9JXwx8H1rJHLdbQMB`) is deployed on both, upgradeable (BPF Loader Upgradeable), with the same program-data account `Bb6gN8CtkMXf7cfXKnWysmdBg5B8EZfP5kus5TsyH5Es` but different upgrade authorities:
  - devnet: `yRtJa2jbNRv5KR7qKTi4ZFQ1GGjbkyPHra5C7G4NtPb` (last deployed at slot 533,459,968)
  - mainnet: `8o2ZThbZ5Bky4RcPVBYjyWuzVtqfwfqPMbsboTkFf3aQ` (last deployed at slot 486,374,938)

  Phase 8 already decided we run our own deployment, so these matter only while we test on theirs.

## Read in Swig's source (`anagrambuild/swig-wallet` at 42f1662, 16 December 2026)

- **Owners and agents.** Authority types: Ed25519, Secp256k1 and Secp256r1 (passkeys), each with a session variant. A session authority holds a temporary session key with an on-chain expiry, capped by `max_session_length`.
- **What a passkey signature covers.** The WebAuthn challenge is keccak256 of the instruction data, every account the instruction uses (address and flags), the slot the signature was made for, and a counter. The program checks the precompile instruction in the same transaction, requires the counter to be exactly one more than the last (`signature_odometer`, so no replay), and refuses a signature more than 2,000 slots old (about 13 minutes). The cluster isn't in the hash, but devnet and mainnet slots and counters differ, so a signature can't realistically be replayed across them.
- **Limits it enforces on-chain** (actions, per authority):
  - programs: one program, all programs, a curated list of popular programs (`ProgramCurated`), or a program scope that reads a program's account data and enforces limits on it (`ProgramScope`)
  - SOL and token limits: total, recurring (reset each period), and per destination (total or recurring)
  - staking limits
  - sub-accounts, and managing other authorities (or everything but that)
- **Authorization locks** (`ManageAuthorizationLocks`): a role can reserve part of an asset account until an expiry slot, "like a card authorization hold". While a lock is active, no other role, even `All`, can spend below the reserved amount, and the role captures from it when it spends. This is the same shape as Medusa's reservation (`docs/medusa.md`, 15.1) for on-chain money.
- **Audits** in the repo: Accretion (2025, full report) and Halborn (2026, executive summary only). Still to read: their scope, and which commit each covers (the code has changed since, e.g. authorization locks and program scopes).

## What this means for Marvii

- The passkey can be the Swig owner (Secp256r1), and an agent can be an Ed25519 authority whose key is OutLayer's TEE key (ed25519, Solana's own key type), limited by the actions above. That is the same model as EVM and NEAR.
- What Swig can't express yet (to check in `ProgramScope`): our venue checks (which instruction of which program, recipients always the account). The NEAR extension already decodes Jupiter, Phoenix, Jito, Kamino and Tensor instructions; Phase 8's plan is a rules program of ours, run through Swig's program-authority role.

## Next steps

1. Read the Accretion report's scope and findings, and the commit it covers.
2. ~~A devnet spike on Swig's own deployment~~: done 30 December 2026, below. Next for it: the same from the page with a real passkey.
3. Then: v1 transactions on devnet, our own deployment (build reproducibly, a time-locked multisig as upgrade authority), and the rules program.

## Devnet spike (30 December 2026)

`scripts/src/prove-solana.ts` (`pnpm prove:solana`), on Swig's own devnet program with its SDK 3.0.0 (`@swig-wallet/kit`). The passkey is a software P-256 key that signs exactly as a WebAuthn authenticator does (authenticatorData and the hash of clientDataJSON for `near.marvii.xyz`), so the program runs its real WebAuthn path. Every step passed:

| Step | Result | Compute units | Fee (lamports) |
|---|---|---|---|
| Create the wallet, owned by the passkey | ok | 11,252 | 5,000 |
| The passkey adds an agent (Ed25519): 0.01 SOL a day, System Program only | ok | 11,494 | 10,000 |
| The agent sends 0.005 SOL | ok | 7,173 | 10,000 |
| The agent sends 0.01 SOL more, over the day's limit | refused (`InsufficientFunds`, the SOL recurring limit's error) | | |
| The passkey removes the agent | ok | 9,809 | 10,000 |
| The removed agent sends | refused | | |
| A passkey send with one byte of the signature changed | refused by the secp256r1 precompile | | |
| The passkey sends | ok | 13,220 | 10,000 |

Fees are Solana's base fee of 5,000 lamports per signature, with no priority fee: an agent send carries two (the fee payer's and the agent's), and a passkey operation is charged for two (the fee payer's and the one the secp256r1 precompile checks). The wallet account's rent, about 0.0009 SOL, is paid once at creation. Wallet `8jkUUr4TfZ8oFvaDhD3ke9f3FZot1u4PCTSxVgawzW8H` on devnet.

Found on the way:
- **The SDK gives an agent every program unless you name one.** `getAddAuthorityInstructions` runs `ensureProgramAction`, which adds `programAll` to any non-root role with no program action. Our grants must always name their programs (the spike names the System Program).
- **SDK bug: removing an authority with a WebAuthn passkey fails** (error 3026, invalid message hash). For `RemoveAuthorityV1` the SDK signs a message whose `authority_payload_len` is 17 (a raw P-256 signature), but a WebAuthn payload is 17 plus the WebAuthn prefix, and the program hashes the real instruction. Create, add and sign are unaffected. The script builds the remove with the real length (`passkeyRemove`); worth reporting to Swig. Their tests sign with raw P-256 keys, where the two lengths agree.
- The passkey's counter (Swig's odometer) must be read from the wallet as it is now: a stale copy gives "signature reused" (3019).
- Devnet's own faucet is closed to scripts (HTTP 410); fund the fee payer at faucet.solana.com. Its public RPC rate-limits (429); the script retries.

## Our own client (30 December 2026)

`near/web/src/solana.ts` is our own Swig client: only the four instructions we use (create, add an agent, remove an agent, sign), encoded from the program's source at 42f1662, with no Solana libraries (viem's keccak only). Swig's SDK stays as a test oracle. `scripts/src/check-swig-client.ts` (`NODE_USE_ENV_PROXY=1 node src/check-swig-client.ts`, from `scripts/`) checks it against the SDK offline, then runs the spike's whole flow on devnet with our client and plain JSON-RPC. All passed on 30 December 2026:

| Step | Result | Compute units | Fee (lamports) |
|---|---|---|---|
| create | ok | 9,752 | 5,000 |
| passkey adds agent | ok | 6,584 | 10,000 |
| agent sends 0.005 SOL | ok | 7,173 | 10,000 |
| agent over the limit | refused (InsufficientFunds) | | |
| passkey removes agent | ok, our encoding | 4,899 | 10,000 |
| agent after removal | refused (Custom 12) | | |
| tampered passkey | refused (Custom 2) | | |
| passkey sends | ok | 8,213 | 10,000 |

- Same bytes as the SDK: the config and wallet addresses, CreateV1 data and accounts, the agent's permissions, and the passkey's message hash.
- The passkey uses the program's raw-clientDataJSON form (kind 2): the page sends authenticatorData and the browser's clientDataJSON as they are, instead of the SDK's Huffman-coded origin (kind 1). The program checks the challenge and `webauthn.get`. It costs about 5,000 fewer compute units per passkey operation.
- The program hashes each account's flags as the transaction has them. When an instruction names the fee payer as an ordinary account (a send back to it), the client hashes it as a writable signer.
- Remove signs its own payload length, so the page computes it before signing (`passkeyPayloadLength`). The SDK's bug isn't in our client.
- The relayer pays every fee (`near/relayer/src/solana.rs`, `/solana/payer` and `/solana/relay`). It signs only legacy messages that call Swig (create, add, remove, SignV2) and the secp256r1 precompile, with itself only as the payer account of create, add and remove and never in a SignV2, since a signer's signature carries into the calls the wallet makes. It simulates before sending.
- The Permissions screens on the NEAR wallet pages show Solana agents (`near/web/src/solana-ui.ts`, as `smart-ui.ts` does for EVM): Solana under New permission, the agents' cards, an agent's page and revoke. The first grant creates the wallet and adds the agent in one transaction, with one passkey tap. The wallet ID comes from the passkey's key, so the page finds the wallet again on any device. First version: SOL payments up to a daily limit only.
- `near/web/e2e/solana.mjs` runs that flow in Chromium with a WebAuthn passkey (its virtual authenticator), the local page and a local relayer, on devnet: grant, the card, the agent's page, revoke, the agent ended. All passed on 31 December 2026.
- Remove signs the assertion's length, which differs between browsers, so the page guesses it, learns the real one, and asks for a second tap if the first guess was wrong.
- **Token limits, recipients, venues and funding (31 December 2026).** A grant now sets daily limits in SOL and USDC (Swig's `TokenRecurringLimit`), who the agent may pay (`SolRecurringDestinationLimit` and `TokenRecurringDestinationLimit`, the latter naming the recipient's USDC token account), and on mainnet the venues it may use: Jupiter, Jito and Kamino, as named programs. On devnet the form says these open on mainnet. The agent's page has "Add SOL to this account", which opens the existing Solana Send form addressed to the agents' account.
  - Swig refuses any token leaving the account without a limit for that token, so whatever the grant doesn't name stays put.
  - Once a recipient is listed, every payment of that asset must go to a listed address. Swaps and the other venues pay other accounts, so a grant has either a recipient list or venues, not both.
  - Checked on devnet with our client (`check-swig-client.ts --limits`, with its own test token): SOL and tokens to the listed address go through; to another address refused (3006); over the day's token limit refused (3032); the amounts left on-chain match. The browser test now grants SOL and USDC limits with one recipient, checks the agent's page and Add SOL, then revokes. All passed.
  - The devnet USDC mint (`4zMMC9srt5Ri5X14GAgXhaHii3GnPAEERYPJgZJDncDU`) is a 6-decimal SPL mint on-chain; that it is Circle's is from their docs, which this environment can't reach, so the owner should confirm it.
  - Not tested: the venues, which exist only on mainnet.
