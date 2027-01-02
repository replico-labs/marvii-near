# Marvii's Solana rules program (design 31 December 2026; core built 1 January 2027)

The Solana version of `VenuePolicy`. Code: `near/solana-rules/`. Swig's code is read at 42f1662 (`docs/solana.md`).

## Why it's needed

Swig's built-in limits (daily SOL and token caps, recipient lists, a list of programs) are enough for payments. For venues they are not: allowing a program allows any call to it. A Jupiter swap that pays its output to someone else would pass, as long as what leaves the account stays within the day's limit. On EVM, each venue's checker reads the call itself. This program does the same on Solana.

## How it plugs into Swig

Swig has a "program authority" role (`state/src/authority/programexec/mod.rs`). Such a role may sign only when an instruction from a named program comes earlier in the same transaction and succeeded. That instruction's data must start with a stored prefix (up to 40 bytes), and its first two accounts must be the wallet's config and the wallet's address.

So an agent's transaction is:

1. **`check`** on Marvii's rules program, naming the grant
2. Swig **SignV2** for the agent's role, with the calls to make

Each agent is a program-authority role, with its prefix = `check`'s discriminator + the grant's ID. The role is then bound to one grant. Swig's own daily limits stay on the role, so spending is still capped by Swig itself, and our program adds the checks Swig can't make.

## What `check` does

`check` reads the next instruction from the instructions sysvar and refuses unless:

- it is Swig's SignV2, for this wallet, for the grant's role, and the only Swig instruction that follows
- the grant's agent key signed the transaction (a program-authority role has no key of its own, so this is what ties the role to the agent)
- every call inside it is to a venue in the program's built-in table, on a function the table allows, with that venue's checks passing. For example:
  - Jupiter: output to the wallet's own token account, slippage at most what the grant says
  - Jito: stake and unstake only, to and from the wallet
  - Kamino: deposit, withdraw and repay for the wallet; borrowing only within the grant's borrow cap
- payments go only to recipients the grant lists
- the grant hasn't expired, and hasn't been unused for longer than the grant allows
- Marvii's pause switch is off

## Grants

A grant is an account of the rules program, at an address derived from the wallet and the grant ID. It holds the agent key, the venues and limits chosen, the recipients, the expiry, and when it was last used.

- Only the wallet can create, change or close it. The passkey's SignV2 makes the wallet call the program, and the program checks that the wallet signed. One passkey tap both creates the grant and adds the role to Swig.
- Revoke removes the Swig role (as today), and closes the grant.

## Rules carried over from EVM (Section 9 of CLAUDE.md)

- **Immutable and versioned:** no upgrade authority. A new venue or rule is a new program, at a new address, and each user moves with one tap. The old one keeps working until they do.
- **Pause:** a switch whose holder is fixed when the program is built. While it is on, every `check` fails. It can only restrict, never grant, and passkey operations keep working.
- **Venues** come only from the table built into each version.
- **Never:** calls to Swig itself, to our own program, or anything else not in the table.

## Decided (owner, 1 January 2027)

1. **The relayer pays agents' fees.** It accepts a transaction with exactly two signers (the relayer, then the agent) and exactly two instructions, this program's `check` and Swig's SignV2, neither naming the relayer, and simulates it first (`near/relayer/src/solana.rs`, `MARVII_SOLANA_RULES`).
2. **Venues: all those on our Solana list** (Jupiter, Phoenix, Jito, Kamino, Tensor). Each is added with its own checks once its instruction layouts are read from its own source or IDL.
3. **The pause holder is a multisig.** Its address is fixed at build time (`MARVII_PAUSE_HOLDER`); the build fails without it. Still to choose: which multisig.
4. **Audit** before mainnet: still to arrange.

## Built (1 January 2027)

- `near/solana-rules/src/lib.rs` (Pinocchio, 30 KB): `create_grant`, `check`, `set_pause`, `close_grant`. What is built differs from the plan above in three ways:
  - **Grants are content-addressed:** the address comes from the hash of the terms, so anyone (the relayer) can pay to create one, and nobody can change what a role is bound to. The role's prefix is `check`'s byte plus the grant's address.
  - **The agent key lives in the grant**, and `check` requires it to sign; the Swig role itself is a program authority with no key.
  - **Payments are checked by this program:** SOL transfers and USDC `transferChecked` only to the grant's recipients (the recipient's own token account, derived on-chain), or to anyone within Swig's caps when none are listed. So recipients and venues no longer exclude each other. Creating the wallet's own token accounts is allowed. Every other call is refused until its venue is added.
  - `check` also requires that the transaction holds only compute-budget instructions besides itself and the one SignV2 after it.
- Client: `near/web/src/solana.ts` (`grantTerms`, `grantAddress`, `createGrant`, `rulesAuthority`, `ruledSign`, `closeGrant`, `pauseAddress`).
- **Tested** (`scripts/src/check-solana-rules.ts`, 23 checks, all passed) on a local validator running Agave 4.5.2 with devnet's feature set and Swig's program as deployed on devnet:
  - the passkey creates a grant and adds the bound agent in one transaction (10,123 compute units); an agent payment costs about 12,000
  - refused: paying someone not listed, over Swig's daily cap, another key signing, an extra instruction, a System call other than transfer, a call to Swig itself, SignV2 without the check, the pause on, an expired grant, one agent using another's grant, closing a grant whose role still exists, paying after revoke
  - the pause: only its holder can set it, and it stops every agent call; turning it off restores them

## Testing

Agave 4.5.2 (devnet's version; older versions can't run Swig's SBPF v3 build) from its GitHub release. Then:

```
solana program dump -u devnet swigypWHEksbC64pWKwah1WTeh9JXwx8H1rJHLdbQMB swig.so
MARVII_PAUSE_HOLDER=<test key> cargo build-sbf          # in near/solana-rules
solana-test-validator --reset --url https://api.devnet.solana.com --clone-feature-set \
  --bpf-program swigypWHEksbC64pWKwah1WTeh9JXwx8H1rJHLdbQMB swig.so \
  --bpf-program <rules id> near/solana-rules/target/deploy/marvii_rules.so
node src/check-solana-rules.ts <rules id> <holder seed hex>   # in scripts/
```

## Venues (started 1 January 2027)

The venue list is the owner's "Marvii chains and venues" doc: Jupiter, Orca, Raydium, Meteora (swaps); Phoenix spot and Phoenix perps; Kamino (lending; Save was on the list and has shut down); Jito, Marinade and Sanctum (staking); Tensor and Magic Eden (NFTs); World (prediction); Olive (options).

- **Ported from the NEAR extension** (`near/solana-rules/src/venues.rs`, from the extension's `sol.rs`, where they were removed on 2 January 2027): Jito's stake pool, Kamino, Jupiter, Phoenix spot, Tensor. On-chain, the program derives the account's own token accounts and Kamino obligation itself, and the grant lists each venue as a program and its pool or market.
- **Grant terms version 2:** recipients, venues, Kamino borrow caps per mint per day (counted in the grant account), the Tensor listing floor, the most Jupiter slippage (never above 3%).
- Any account that signs the transaction other than the wallet (the agent, the relayer) may not be handed to a venue; a compute-unit price above 1,000,000 micro-lamports is refused.
- **Added from each venue's own interface** (1 January 2027): Orca (Whirlpool `swap_v2`), Raydium (CLMM `swap_v2`, CPMM `swap_base_input` and `swap_base_output`), Meteora (DLMM `swap`, `swap2`, `swap_exact_out2`; DAMM v2 `swap`, `swap2`) and Marinade (`deposit`, `liquid_unstake`) from their Anchor IDL accounts on mainnet (Raydium's from raydium-io/raydium-idl); Sanctum's two stake pool programs (the SPL stake pool interface, as Jito). Every program ID checked executable on mainnet.
  - Pools: any pool of the program; the account signs and both sides are its own token accounts; Meteora's host fee and referral accounts must be empty. What goes in is capped by Swig's limit for that token, which also bounds a swap at a bad price: the program can't see prices.
  - Marinade: the grant names Marinade's state account (anyone can create another state with its own mint).
- **Tested against mainnet's real programs and accounts** (`scripts/src/check-solana-venues.ts <venue>`, each on a local validator with mainnet clones; all passed):
  - **Jito** (JitoSOL pool) and **Sanctum** (a multi-validator pool): staking 0.1 SOL lands the pool's token in the account's own token account; tokens or the referral fee to someone else, a grant without the venue, and over Swig's daily cap are refused.
  - **Jupiter** (a real route through Orca from Jupiter's API): 0.1 SOL swapped for 6.07 USDC into the account's own account; the output to someone else's account, a platform fee account, and slippage over the grant's limit (1%, and 0.1% on a second grant) refused.
  - **Phoenix spot** (SOL/USDC): an immediate-or-cancel sale of 0.1 SOL; USDC to someone else and another market refused.
  - **Kamino** (main market, built with Kamino's own SDK): 0.1 SOL supplied, kSOL into the account's own account; kSOL to someone else and another market refused.
  - **Orca, Raydium CLMM, Meteora DLMM, Meteora DAMM v2** (each pool's real accounts): SOL swapped for USDC into the account's own account; the output to someone else, Meteora host or referral fee accounts, and a grant that doesn't list the program refused.
  - **Marinade**: 0.1 SOL staked for mSOL, then mSOL unstaked straight away; mSOL to someone else, another Marinade state, and unstaking with the SOL sent to someone else refused.
- **Phoenix perps** (ported from the NEAR extension's `perps.rs`, removed from the extension on 2 January 2027): through Swig the agent may only wrap USDC into PhUSD with Ember and back (an approval to Ember must be used up by an unwrap in the same batch), move collateral between the account's own token and Phoenix trader accounts, open an isolated subaccount (one position), and delegate a subaccount to the trading key the grant names (a venue entry: Phoenix perps with that key) or back to itself. That trading key then sends orders to Phoenix directly; Phoenix lets it trade its subaccount and never withdraw, so losses stop at the collateral moved in. The per-market order limits the extension checked aren't enforced on-chain, and with the extension's copy removed, the trading key is whichever key the grant names (the agent's own, for example), no longer one the extension holds and checks each order for. Losses still stop at the collateral moved into the subaccount.
  - The instructions are unchanged in Phoenix's current SDK (`@ellipsis-labs/rise` 0.16.2 builds them byte for byte as 0.6.2, which the extension used).
  - Tested on a mainnet copy: the rules accept the wrap-and-deposit batch and the open-and-delegate batch, and refuse delegating to a stranger, withdrawing to a stranger's account, and a subaccount with more than one position. The accepted batches then fail inside Phoenix itself, because Phoenix now registers new traders only through its own onboarding service ("Global configuration must be active" for anyone else), so a local copy can't create an onboarded account. A live run needs an account onboarded by Phoenix.
- **Olive** runs through the account's other Solana key: the Chain Signatures address the NEAR extension checks (`near/extension/src/olive.rs`). It's a real key, so it can sign what Olive's service prepares, and every use passes the extension's rules first. The extension decodes Olive's prepared v0 message byte by byte and signs only those bytes. It allows buying an option (no collateral; premium plus Olive's highest fee counted against the USDC cap), selling it back, redeeming and closing, with money only from and to the account's own USDC account. It also signs Olive's sign-in text after checking each line. Tested with messages built by Olive's own SDK (`@olive-so/solana-sdk` 5.6.0): 5 tests, refusals included. Not yet run against Olive's live API.
- **World** (built 2 January 2027, `near/extension/src/world.rs`, action `world_tx`): prediction markets on `prediCtPZCttYMvm2W3PtxmMxLmT1dtN7riU6Cxh6tM`, settled in CASH `CASHx9KJUStyftLFWGvEVf59SGeG9sh5FfcnZMVPCASH` (Token-2022). World's `GET /order` returns a prepared transaction; the account signs first and World's Lander (`LanderCPY8SMqLtqft8QHJSWe1efUTo8BSsqyGM6jXA`) co-signs. Each trade is DFlow's `swap_with_destination` (router `DF1ow4tspfHX9JwWJsAb9epbkA8hmpSEAtxXy1V27QBH`, layout from its on-chain IDL, which decodes all 16 sampled mainnet trades exactly) routed by one `WorldPredictionMarketSwap`, plus World's `create_user_settings_idempotent` and `update_user_settings_v2` (from World's onchain reference). The extension requires: the account as trader and owner of the output, into its own token account; no platform fee; DFlow's fee and slippage capped; and the auto-redeem payout receiver cleared or set to the account. That last check matters: most sampled trades set it to another wallet, and World pays every future auto-redemption there. Buys count their CASH input, plus rent and fees in SOL. Only legacy and v0 messages decode; if World sends v1 transactions, the decoder needs v1. Tests: real mainnet route data. Live trades need a World API key.
- **Magic Eden** (built 2 January 2027, `near/extension/src/magiceden.rs`, action `magic_eden_tx`): M2 `M2mx93ekt1fmXSVkTrUL9xVFHkmME8HTUi5Cyc5aF7K`, layouts from its on-chain IDL, with the notary `NTYeYJ1wr4bpM5xo6zx5En44SvJFAd35zTxxNoERYqd` as the only other signer. Allowed: listings (`sell`, `mip1_sell`, `core_sell`) at or above the grant's NFT floor, the same floor as Tensor's, with Core listings visibly priced in SOL; cancels (`cancel_sell`, `core_cancel_sell`); buys (`deposit` into the account's own escrow, counted against `sol`; `buy_v2`; the three `execute_sale_v2` kinds with the account as buyer and the NFT into its own token account; Core sales only with a read-only payment source, so nothing but the escrow pays); and `withdraw` back to the account. Not allowed: programmable-NFT cancels, MMM pools. Not checked: which auction house a listing names. Tests: four real mainnet transactions (SPL, programmable and Core listings, and a Core buy) pass as the wallets that signed them. Live trades need a Magic Eden API key.
- **Not yet tested live:** Tensor (no listing to buy on a local copy yet), Kamino borrowing, Raydium CPMM (no direct SOL/USDC route found).
- A grant that names venues no longer fits in one transaction with the passkey's approval, so the grant is created first, in its own transaction (anyone may pay for it; its terms fix its address).
- **Olive** (docs.olive.ag, read 1 January 2027): a Solana options venue, one Anchor program (`olive_options`, V14): `xHLiWZQ6dPaw64JtygL1HkqPCRNBWKmmWwLUFv5PyKR` on mainnet (given by the owner; the same ID is pinned in Olive's SDK, `@olive-so/solana-sdk` 5.6.0, with `DmG4uXAhnyoZ2ufV29v4NEhWrAMzjL4AoKJbUZpWFjJq` on devnet; executable on mainnet, checked 1 January 2027; its IDL isn't published on-chain). Bots sign in by signing a message, and Olive builds each trade's transaction with the bot's wallet as its only signer and fee payer. A Swig wallet can do neither, so Olive runs through the Chain Signatures key (above).
- **Swig's limits per asset:** Swig refuses any token leaving the account without a limit for it, so a grant must also give Swig a limit for each token a venue takes from the account (JitoSOL to unstake, Kamino's collateral tokens when held in the account, each NFT to list on Tensor).

## Still to do

1. Venues: live tests of Tensor, of Kamino borrowing, and of Phoenix perps with an onboarded account.
2. Deploy on devnet (with a test pause holder) and move the page's Solana grants onto this program.
3. Choose the pause multisig; mainnet deploy with no upgrade authority; audit.

## Build plan once agreed

1. The program in Rust (Pinocchio, as Swig uses), with `create`, `close` and `check`, and the pause.
2. Tests on a local validator with Swig's program, and the same attacks as the EVM tests: a call to Swig itself, a venue not in the table, output to another account, a second Swig instruction, a missing agent signature, the pause on.
3. Our client: the program-authority role, the grant, `check`. The page: the venue ticks come back, with the grant on the same screens.
4. Devnet, then mainnet with the venues (they exist only there).
