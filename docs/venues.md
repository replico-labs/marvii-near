# Marvii chains and venues

Dec 21, 2026 · @Marvin Sunday

Marvii reaches 25 networks in two ways: 15 passkey chains, where the user’s passkey owns an account on the chain itself, and 10 MCP chains, reached through the NEAR wallet’s Chain Signatures and the agent tools.

## How the two structures differ

| Structure | Chains | Who owns the account | Where session rules live |
| --- | --- | --- | --- |
| Passkey chains | 10 EVM chains (Tempo added 24 December 2026), NEAR, Solana, Sui, Stellar, TON, TRON, Canton | The passkey, verified on that chain | A policy or program on that chain |
| MCP chains | ICP, Algorand, Hedera, Cardano, XRPL, Bitcoin, Litecoin, Bitcoin Cash, Zcash, Dogecoin | The NEAR wallet (passkey) through Chain Signatures | The Marvii extension on NEAR, which decodes and checks each transaction before it is signed |

Testnet comes first everywhere, so each venue below is marked for mainnet and for the testnet Marvii uses. Marks: **on-chain** = code checked at that address by this doc; **vendor** = listed in the vendor’s own package or docs; **reported** = named by news or TVL sites only; **built** = already in Marvii’s code.

## Passkey chains: EVM

All ten EVM testnets already carry the full account stack, so every user gets one Kernel address on every chain. EntryPoint v0.7, Kernel v3.3, the passkey validator 0.0.3, the ECDSA signer and the CREATE2 deployer were found at the same addresses on all ten (on-chain: the first nine on 20 December 2026, Tempo on 24 December 2026; Tempo's differences are in `docs/tempo.md`). The P-256 precompile answers on nine; HyperEVM lacks it.

Session rules come from one policy contract with its venues built in, keyed by chain ID and address. Mainnet venues below are from vendor packages unless marked.

| Chain | P-256 at 0x100 | Venues on our testnet (on-chain) | Main venues on mainnet | Prediction markets |
| --- | --- | --- | --- | --- |
| Ethereum (Sepolia) | Yes | Aave V3, Uniswap V3 SwapRouter02, Seaport 1.6 | Aave V3, Uniswap V3/V4, Morpho, Venus; Lido, Curve, EtherFi (reported) | None found |
| Base (Base Sepolia) | Yes | Aave V3, Uniswap V3 SwapRouter02, Seaport 1.6 | Aave V3, Uniswap V3/V4, Morpho, Venus; Aerodrome, Avantis (reported) | Limitless (reported) |
| Arbitrum (Arbitrum Sepolia) | Yes | Aave V3, Uniswap V3 SwapRouter02, GMX V2, Seaport 1.6 | Aave V3, Uniswap V3/V4, Morpho, Venus, GMX V2; Ostium, Camelot (reported) | None found |
| Optimism (OP Sepolia) | Yes | Aave V3, Uniswap V3 SwapRouter02, Seaport 1.6 | Aave V3, Uniswap V3/V4, Morpho, Venus; Velodrome (reported) | None found |
| BNB Chain (BNB testnet) | Yes | Venus, PancakeSwap V3, Seaport 1.6 | Aave V3, Uniswap V3/V4, Morpho, Venus; PancakeSwap, Aster (reported) | Opinion (reported) |
| Polygon (Amoy) | Yes | Polymarket (exchange, neg-risk exchange, conditional tokens), Seaport 1.6 | Aave V3, Uniswap V3/V4, Morpho, Polymarket | Polymarket |
| Avalanche (Fuji) | Yes | Aave V3, GMX V2, Seaport 1.6 | Aave V3, Uniswap V3/V4, GMX V2; Benqi, LFJ (reported) | None found |
| Monad (Monad testnet) | Yes | Seaport 1.6 only | Uniswap V3/V4, Morpho; Aave V3, Euler, Curvance, Kuru (reported) | None found |
| HyperEVM (HyperEVM testnet) | **No** | CoreWriter (Hyperliquid orders), Seaport 1.6 | Morpho; Felix, HyperLend, HyperSwap, Kinetiq (reported) | None found |
| Tempo (Moderato) | Yes (`eth_call`) | Stablecoin DEX precompile, TIP-20 payments (`docs/tempo.md`) | Stablecoin DEX, Earn vaults (Morpho); Uniswap (partner, no address found) | None found |

This table lists the main venues only; every protocol named is in the EVM list as given, below. Derive and Aevo (options and perps) are left out of it because each runs on its own rollup, not on these nine chains. Lighter is not one of these chains either: it is its own ZK rollup with an order book. An account here could only reach it through Lighter’s bridge contract on Ethereum; its orders are API-key-signed requests that no on-chain policy can check.

## Passkey chains: non-EVM

Only NEAR has a passkey-owned account live today; the other six are reached through the NEAR wallet’s Chain Signatures until each gets its own passkey account. Sui and Solana can verify passkeys natively now; Canton shows no passkey support.

| Chain | Passkey (P-256) on the chain | Marvii today | Venues built into Marvii | Other venues (reported) |
| --- | --- | --- | --- | --- |
| NEAR | Yes: `defuse-wallet-webauthn-p256` (built, testnet) | Passkey-owned wallet plus the session extension v6 | Listed contract calls and token transfers; NEAR Intents through 1Click | Rhea (DEX and lending), Meta Pool, LiNEAR, Orderly |
| Solana | Yes: the secp256r1 precompile and the Swig program are on devnet and mainnet (on-chain) | Through Chain Signatures; own Swig deployment decided, not built | Jupiter, Kamino, Phoenix spot, Phoenix perps (mainnet only; not on devnet, on-chain), Tensor | World (prediction, launched July 2026), Orca, Raydium, Meteora, Jito, Marinade, Sanctum, Magic Eden |
| Sui | Yes: native passkey signature scheme on mainnet, SIP-9 (vendor) | Not supported | None | Suilend, NAVI, DeepBook, Aftermath, Bluefin |
| Stellar | Yes per Soroban’s secp256r1 support (not checked here) | Through Chain Signatures | Stellar DEX offers, AMM pools, Blend | Aquarius, Upshift |
| TON | P-256 opcodes exist in the TVM (vendor: TON docs); no passkey wallet found | Through Chain Signatures | Jettons, EVAA, liquid staking pools, NFTs | STON.fi, DeDust, Storm Trade, Tradoor |
| TRON | A P-256 precompile in GreatVoyage v4.8.2 (reported; activation and address not confirmed) | Through Chain Signatures | Listed contracts and functions, NFTs | JustLend, SunSwap, SunPerp |
| Canton | Not found: external parties sign with Ed25519 in Canton’s docs and examples | Not supported | None | Temple, Alpend, Cantex |

A native passkey on Sui means the passkey is the address key itself: session rules there would need a Move package that holds the funds, not just a signature scheme.

## MCP chains

Seven of the ten already work through the NEAR wallet: the extension signs payments on the five Bitcoin-family chains and Cardano, and builds XRPL transactions. ICP, Algorand and Hedera are not built yet.

| Chain | Marvii today (built) | What a session can do | Venues (reported) |
| --- | --- | --- | --- |
| XRPL | `xrpl_tx` through Chain Signatures | Payments to listed recipients, DEX offers, AMM, NFTs | The ledger’s own DEX and AMM |
| Cardano | `utxo_pay` through Chain Signatures | Payments only | Minswap, SundaeSwap, Liqwid, Strike Finance |
| Bitcoin | `utxo_pay` | Payments to listed recipients | None |
| Litecoin | `utxo_pay` | Payments to listed recipients | None |
| Bitcoin Cash | `utxo_pay` | Payments to listed recipients | None |
| Zcash | `utxo_pay` (transparent addresses) | Payments to listed recipients | None |
| Dogecoin | `utxo_pay` | Payments to listed recipients | None |
| ICP | Not built | — | WaterNeuron, Liquidium, ICPSwap |
| Algorand | Not built | — | Folks Finance, Tinyman, Pact |
| Hedera | Not built | — | SaucerSwap, Bonzo Finance, Stader |

Chain Signatures signs secp256k1 and Ed25519. Algorand accounts use Ed25519, and Hedera and ICP accept either key type, so all three should be reachable the same way; that is not checked yet.

## Cross-check

Six claims from the earlier matrices were wrong or unconfirmed, and one open item in CLAUDE.md is now settled: Solana’s secp256r1 precompile is on devnet. Addresses came from vendor packages, then code was read on-chain at each one.

| Claim | Finding | Mark |
| --- | --- | --- |
| No NFT venue on Monad or HyperEVM | Seaport 1.6 (`0x0000000000000068F116a894984e2DB1123eB395`, from `@opensea/seaport-js`) has code on all nine EVM testnets | on-chain |
| Aave V3 on BNB testnet and Amoy | Aave’s address book (`@bgd-labs/aave-address-book`) lists neither; unconfirmed | vendor |
| Uniswap V3 on Fuji and Amoy | Uniswap’s SDK (`@uniswap/sdk-core`) lists neither; unconfirmed | vendor |
| Uniswap V3 on Monad testnet | The SDK lists a SwapRouter02 at `0x4c4e…a7`, but no code is there | on-chain |
| Polymarket on Amoy | Confirmed: its exchange, neg-risk exchange and conditional tokens have code (addresses from `@polymarket/clob-client`) | on-chain |
| GMX V2 on Arbitrum Sepolia and Fuji | Confirmed: both ExchangeRouters have code (addresses from `@gmx-io/sdk`) | on-chain |
| Lido on testnet (Hoodi) | True, but Hoodi is not a Marvii chain; Lido on Sepolia is unchecked | — |
| Phoenix perps on Solana | On mainnet only; the program is missing on devnet | on-chain |
| Solana secp256r1 precompile | Present on devnet and mainnet as a native program | on-chain |
| Swig on Solana | Same program ID on devnet and mainnet, upgradeable loader | on-chain |
| Olive Exchange (Solana options) | No trace found in search; unconfirmed | — |
| World (Solana prediction) | Launched 1 July 2026 in Phantom and at world.xyz; settles in CASH, resolves with Chainlink | reported |
| Canton as a passkey chain | Canton’s docs show external parties signing with Ed25519; no P-256 or passkey support found | reported |
| TRON P-256 precompile | GreatVoyage v4.8.2 adds it; activation and address not confirmed | reported |
| Aave V3 on Monad mainnet | A TVL site lists about $224M; Aave’s address book has no Monad market | vendor |
| Venus beyond BNB Chain | Its package has deployment folders for Ethereum, Arbitrum, Base and Optimism; whether they hold lending markets is unchecked | vendor |

The TVL, stablecoin and daily-user figures from the earlier matrices are left out: DefiLlama is not reachable from this environment, and the copies found disagreed with each other.

## EVM list as given

The owner’s 10-chain matrix, unedited. Each mark reads mainnet / testnet: ✅ / ✅ = live mainnet and a maintained testnet; ✅ / ⚠️ = live mainnet and a deprecated or unseeded testnet; ✅ / ❌ = mainnet only. The Cross-check section above corrects some testnet marks.

| Chain | DEX | Lending | Staking | Perps | NFTs | Prediction / Options |
| --- | --- | --- | --- | --- | --- | --- |
| Ethereum | Uniswap V3/V4: ✅ / ✅; Curve: ✅ / ❌ | Aave V3: ✅ / ✅; Morpho: ✅ / ⚠️; Spark / Euler: ✅ / ❌ | Lido: ✅ / ✅ (Hoodi); EtherFi: ✅ / ⚠️ | Derive / Aevo: ✅ / ⚠️ | OpenSea (Seaport): ✅ / ✅; Blur: ✅ / ❌ | Derive: ✅ / ⚠️; Panoptic: ✅ / ❌ |
| Base | Uniswap V3/V4: ✅ / ✅; Aerodrome: ✅ / ❌ | Aave V3: ✅ / ✅; Morpho: ✅ / ⚠️ | cbETH / Lido: ✅ / ❌ | Veranta / SynFutures: ✅ / ❌; Avantis / gTrade: ✅ / ⚠️ | OpenSea (Seaport): ✅ / ✅; Zora / Magic Eden: ✅ / ⚠️ | Derive / Panoptic: ✅ / ❌; Limitless: ✅ / ❌ |
| Arbitrum | Uniswap V3/V4: ✅ / ✅; Camelot: ✅ / ❌ | Aave V3: ✅ / ✅; Morpho: ✅ / ❌ | wstETH / weETH: ✅ / ❌ | GMX V2: ✅ / ✅; Ostium / gTrade: ✅ / ⚠️ | OpenSea (Seaport): ✅ / ✅; Trove (Treasure): ✅ / ❌ | Derive: ✅ / ⚠️; Rysk: ✅ / ❌ |
| Optimism | Uniswap V3/V4: ✅ / ✅; Velodrome: ✅ / ❌ | Aave V3: ✅ / ✅ | wstETH / rETH: ✅ / ❌ | Synthetix / Kwenta: ✅ / ⚠️ | OpenSea (Seaport): ✅ / ✅ | — |
| BNB Chain | PancakeSwap V3: ✅ / ✅; Uniswap V3: ✅ / ⚠️ | Venus: ✅ / ✅; Aave V3: ✅ / ✅ | Lista / Binance ETH: ✅ / ❌ | Aster (APX): ✅ / ❌ | Element / OpenSea: ✅ / ⚠️ | PancakeSwap Prediction: ✅ / ❌ |
| Polygon | Uniswap V3/V4: ✅ / ✅; QuickSwap: ✅ / ⚠️ | Aave V3: ✅ / ✅; Morpho: ✅ / ❌ | Lido / Stader: ✅ / ❌ | gTrade: ✅ / ⚠️ | OpenSea (Seaport): ✅ / ✅ | Polymarket: ✅ / ✅ (Amoy) |
| Avalanche | LFJ (Trader Joe): ✅ / ⚠️; Uniswap V3: ✅ / ✅ | Aave V3: ✅ / ✅; Benqi: ✅ / ❌ | Benqi (sAVAX): ✅ / ❌ | GMX V2: ✅ / ✅ (Fuji) | Joepegs / OpenSea: ✅ / ⚠️ | — |
| Monad | WOOFi / Mento / Kuru: ✅ / ❌; Uniswap V3/V4: ✅ / ❌ | Aave V3 / Euler V2: ✅ / ❌; Curvance / Morpho: ✅ / ❌ | Kintsu / Magma: ✅ / ❌ | LeverUp: ✅ / ❌ | Magic Eden: ✅ / ❌ | — |
| HyperEVM | Project X / HyperSwap: ✅ / ❌; Uniswap V3: ✅ / ❌ | HyperLend / Morpho: ✅ / ❌; Felix: ✅ / ❌ | Kinetiq: ✅ / ❌ | Hyperliquid CoreWriter: ✅ / ✅ | Drip.Trade: ✅ / ❌ | Rysk: ✅ / ❌ |
| Lighter | Lighter Spot (CLOB): ✅ / ✅ | — (LLP liquidity vaults) | — | Lighter Perps (CLOB): ✅ / ✅ | — | — |

Added afterwards in chat: Opinion, a prediction market on BNB Chain.

## Non-EVM list as given

The owner’s 11-chain matrix, unedited. Its TVL, stablecoin and user figures are as given and not checked here.

| Chain | DeFi TVL | Stablecoins | Daily users | Core DeFi (lending / DEX / staking) | NFT marketplaces | Perps / Options / Prediction |
| --- | --- | --- | --- | --- | --- | --- |
| Solana | \~$4.05B | \~$12.62B | \~2.25M | Jupiter, Kamino, Save (lending); Orca, Raydium, Meteora (DEX); Jito, Marinade, Sanctum (staking) | Magic Eden, Tensor | Phoenix Perp (perps), Olive Exchange (options), world.xyz (prediction) |
| TRON | \~$3.99B | \~$90.90B | \~3.38M | JustLend (lending), SUN / SunSwap (DEX), USDD (CDP), TRONSAVE | APENFT | SunPerp / SUN.io |
| Sui | \~$354.3M | \~$573.1M | \~101.3K | Suilend, NAVI, Fluid (lending); DeepBook, Aftermath (DEX) | TradePort, Clutchy, KeepSake, Sui Gallery | Bluefin, Aftermath Finance |
| Stellar | \~$175.0M | \~$561.8M | \~40.9K | Blend (lending), Upshift (yield), Stellar DEX, Aquarius | Litemint | None |
| NEAR | \~$110.7M | \~$130.5M | \~84.0K | Rhea Finance (Ref + Burrow DEX/lending), Meta Pool, LiNEAR (staking) | Mintbase (Bitte), Paras, TradePort | Orderly Network |
| Algorand | \~$60.0M | \~$59.7M | \~48.6K | Folks Finance (lending), Tinyman, Pact (DEX), Lofty (RWA) | Rand Gallery, ALGOxNFT, Exa Market | None |
| Hedera | \~$33.6M | \~$25.6M | \~2.9K | Stader (staking), SaucerSwap (DEX), Bonzo Finance (lending) | SentX, HashAxis | None |
| TON | \~$31.4M | \~$537.4M | \~210.3K | Tonstakers (staking), STON.fi, DeDust (DEX), EVAA | Getgems, Fragment | Storm Trade, Tradoor |
| Cardano | \~$28.5M | \~$55.4M | \~11.4K | Minswap, SundaeSwap (DEX), Surf, FluidTokens, Liqwid | Wayup (jpg.store), CNFT.io, Book.io | Strike Finance |
| Canton | \~$12.9M | — | — | Temple (orderbook), Alpend (lending), Cantex, Tradecraft | None (institutional) | None |
| ICP | \~$5.7M | \~$3.5M | \~2.8K | WaterNeuron (staking), Liquidium (lending), ICPSwap | Toniq (Entrepot), Yuku | None |

XRPL, Bitcoin, Litecoin, Bitcoin Cash, Zcash and Dogecoin are in the chain structure but not in this matrix.

## Open questions

- [ ] Canton: find a P-256 or passkey path, or move Canton to the MCP chains
- [ ] TRON: confirm the P-256 precompile is active on Nile, and its address
- [ ] Stellar: confirm Soroban’s secp256r1 check on testnet
- [ ] TON: design a passkey wallet that verifies with `P256_CHKSIGNU`, since `P256_CHKSIGNS` reads only one cell (1,016 bits)
- [ ] Sui: design session rules as a Move package that holds the funds
- [ ] Polymarket, Limitless, Opinion: whether their exchanges accept smart-account (ERC-1271) order signatures
- [ ] Contract addresses for Limitless, Opinion, World, Kuru and PancakeSwap’s swap router
- [ ] ICP, Algorand, Hedera: build them on Chain Signatures
- [ ] Before mainnet: check every venue’s mainnet address on-chain before it goes into a policy

## Sources

Vendor packages read from npm: `@bgd-labs/aave-address-book`, `@uniswap/sdk-core`, `@morpho-org/blue-sdk`, `@gmx-io/sdk`, `@venusprotocol/venus-protocol`, `@pancakeswap/v3-sdk`, `@opensea/seaport-js`, `@polymarket/clob-client`, `@solana/web3.js` 1.98.0, `@swig-wallet/classic`. On-chain reads: each testnet’s public RPC, and Solana devnet and mainnet.

Named from search results, pages not opened:

- [World launches in Phantom (CoinMarketCap)](https://coinmarketcap.com/academy/en/article/world-solana-prediction-market-phantom-wallet-launch)
- [World opens to its waitlist (The Defiant)](https://thedefiant.io/news/markets/world-xyz-opens-solana-prediction-market-to-1m-person-waitlist-with-chainlink-powering-resolution)
- [Sui passkeys (Sui docs)](https://docs.sui.io/concepts/cryptography/passkeys)
- [Signing on TON (TON docs)](https://docs.ton.org/contract-dev/signing)
- [TRON P-256 upgrade (Yellow)](https://yellow.com/ru/news/tron-p256-passkey-block-history)
- [Canton external signing (Canton docs)](https://docs.canton.network/appdev/deep-dives/external-signing)
- [Limitless on Base (CCXT docs)](https://docs.ccxt.com/docs/prediction/limitless)
- [Opinion on BNB Chain (Cointelegraph)](https://cointelegraph.com/press-releases/opinion-the-yzi-labs-backed-prediction-market-announces-mainnet-launch-exclusively-on-bnb-chain)
- [Monad protocols (ChainTVL)](https://www.chaintvl.com/chain/monad)
