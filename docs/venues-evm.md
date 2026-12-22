# EVM venues: every venue in the owner's list

Research of 22 December 2026, covering every EVM venue in `docs/venues.md` (“EVM list as given”). The v1 venues (Aave V3, Uniswap SwapRouter02, PancakeSwap, GMX V2, Venus, wrappers) are in `docs/venues-v1.md`; this file adds the rest: perps, NFTs, prediction and options, and the remaining swap, lending and staking venues.

**Marks**
- **on-chain**: code checked at the address on that chain, in this session.
- **source**: from the vendor's own package, repository or verified source (Sourcify).

Every mainnet address in this file was checked on-chain on 22 December 2026 (104 addresses on the nine mainnets): all have code. So “source” below means the address is from the vendor and has code; “on-chain” marks where a testnet was checked too.
- **reported**: from a third-party page only.
- **not found**: no address from a source we can trust.

Selectors are from verified source (Sourcify) or the vendor's ABI, computed with keccak256.

## 1. Summary per chain

| Chain | Ready to build (address and functions from source) | Needs a decision | Not found yet |
| --- | --- | --- | --- |
| Ethereum | Uniswap V3/V4, Curve, Aave V3, Spark (sUSDS, sUSDC), Morpho, Euler V2, Lido, ether.fi, Stader, wBETH, Seaport | Blur (no smart-account orders), Panoptic (functions unread), Rocket Pool (moving deposit pool), cbETH (swap only), Synthetix perps (unread), Rysk (quotes) | SparkLend pool address (read on-chain later) |
| Base | Uniswap V3/V4, Aerodrome (both), Curve, Aave V3, Spark, Morpho, Euler V2, gTrade, Avantis/Veranta, SynFutures, Seaport, Zora | Limitless (orders signed through ERC-1271) | — |
| Arbitrum | Uniswap V3/V4, Curve, LFJ, Aave V3, Spark, Morpho, Euler V2, GMX V2, gTrade, Ostium, Seaport, Treasure (Trove) | Ostium (exploit, July 2026) | Camelot (reported only), Rysk V1 |
| Optimism | Uniswap V3/V4, Velodrome (both), Curve, Aave V3, Spark, Morpho, Seaport | Synthetix/Kwenta (closed on Optimism) | — |
| BNB Chain | Uniswap V3/V4, Curve, Aave V3, Venus, Morpho, Euler V2, wBETH, slisBNB token, Seaport | Opinion and Aster (through the NEAR extension) | Lista StakeManager (unconfirmed), PancakeSwap Prediction |
| Polygon | Uniswap V3/V4, Curve, Mento, Aave V3, Morpho, Euler V2, gTrade, Seaport | Polymarket (orders signed through ERC-1271) | QuickSwap V3 router |
| Avalanche | Uniswap V3/V4, LFJ, Curve, Aave V3, BENQI lending, Euler V2, GMX V2, Seaport | Joepegs (impl unverified) | sAVAX functions (impl unverified) |
| Monad | Uniswap V3/V4, LFJ, Mento, Morpho, Euler V2, Seaport | Kuru (router comes from its API) | WOOFi, Curvance, Kintsu, Magma, LeverUp |
| HyperEVM | Curve, Morpho, Euler V2, CoreWriter, Seaport | Kinetiq (address from its docs, functions unread), Rysk (quotes) | HyperSwap, Project X, HyperLend, Felix, Drip.Trade (no public source) |

Out of scope: Derive, Aevo and Lighter run on their own chains, not on any of the nine.

## 2. Three findings that change the design

1. **Polymarket and Limitless can take orders from our account, but the policy can't see what is signed.** Polymarket's new exchanges (`CTFExchange` at `0xE111…996B` and the neg-risk one at `0xe222…0F59`, source on Sourcify) add a signature type `POLY_1271`: the maker must be a contract with code whose `isValidSignature` approves the order. Limitless's current exchange has the same thing (`ERC1271`). So a Kernel account can be the maker. The catch: an order is signed off-chain, so when a session key signs, the policy only sees a hash, not the market, side, price or size. Those checks must happen in Marvii's signer before it signs (decode the EIP-712 order, check the market list and caps), or each order needs the passkey. The old Polymarket exchange (`0x4bFb…982E`) and Opinion have no ERC-1271. **Decided 22 December 2026: Marvii's signer checks each order under a cap.** Before a session key signs, the signer decodes the EIP-712 order and checks that the exchange is listed, the maker is the account, the market is allowed, and the order's size fits the daily cap for that asset. An order outside those limits needs the passkey.
2. **Blur has no ERC-1271 either**, so our account can buy from listings but can't list or bid. Seaport (OpenSea) and Payment Processor do support ERC-1271. Treasure (Trove) keeps listings on-chain, which fits a policy best because the price is in the call.
3. **Router contracts that take a route or a batch need a decoder, not a selector list.** Universal Router (Uniswap V4), Curve's router, Euler's EVC and Aerodrome's router all carry the pool, factory or target inside the arguments. The policy has to decode each step and check it against the venue table, or the call could reach a contract we never listed. **Decided 22 December 2026: these go into v1.** The first policy version decodes Universal Router commands and V4 actions, Curve routes, Aerodrome and Velodrome routes (each route's factory must be the listed one) and Euler EVC batches, and refuses any command or step it doesn't recognise.

## 3. Perps

Leverage: gTrade, Avantis and Ostium carry leverage as a field, so the policy can cap it directly, with no oracle. SynFutures packs size and price into `bytes32`, so it gets a size cap only (oracles can't be read during validation).

| Venue | Chains | Address | Allow | Refuse | Mark |
| --- | --- | --- | --- | --- | --- |
| gTrade (Gains) | Polygon, Arbitrum, Base, Arbitrum Sepolia | Diamond: Polygon `0x209A9A01980377916851af2cA075C2b170452018`, Arbitrum `0xFF162c694eAA571f685030649814282eA457f169`, Base `0x6cD5aC19a07518A8092eEFfDA4f1174C72704eeb`, Arbitrum Sepolia `0xd659a15812064C79E189fd950A189b15c75d3186` | `openTrade` 0x5bfcc4f8 (`trade.user` = account; leverage and collateral fields capped), `openTradeNative` 0xc267d601, `closeTradeMarket` 0x36ce736b, `updateSl` 0xb5d9e9d0, `updateTp` 0xf401f2bb, `updateOpenOrder` 0xa4bb127e, `cancelOpenOrder` 0x85886333, `increasePositionSize` 0x24058ad3, `decreasePositionSize` 0xa7cac572, `updateLeverage` 0x0bce9aaa (capped) | `setTradingDelegate` 0x604755cf, `delegatedTradingAction` 0x737b84cd, `multicall` | Polygon and Arbitrum Sepolia on-chain; others source |
| Avantis (renamed Veranta) | Base | Trading proxy `0x44914408af82bC9983bbb330e3578E1105e11d4e` → TradingRouter `0x4a0d70ec00B708879530eEEaef2bb161551fDADc` | `openTrade` 0x19cde9a1 (`trade.trader` = account; leverage capped), `closeTradeMarket` 0xe5a97c92, `increasePositionSize` 0x7dbd3b48, `updateMargin` 0xb9fe2af3, `updateOpenLimitOrder` 0xc641558e, `cancelOpenLimitOrder` 0xb9b6573a, `cancelPendingMarketOrder` 0xc5ed6a08 | `setDelegate` 0xd6a510d9, `delegatedAction` 0x9a10cc32 | source; no public testnet |
| Ostium | Arbitrum, Arbitrum Sepolia | Trading proxy `0x6D0bA1f9996DBD8885827e1b2e8f6593e7702411` → OstiumTrading `0x8CBb5bd2b46f993078407CEa26704aF0A901515a`; Arbitrum Sepolia `0x2A9B9c988393f46a2537B0ff11E98c2C15a95afe` | `openTrade` 0x1365e4e4 (`t.trader` = account; leverage capped), `closeTradeMarket` 0xefc10755, `topUpCollateral` 0x0a21b1a1, `removeCollateral` 0x56ac637e, `updateTp` 0xbe9267be, `updateSl` 0xe2441c04, `cancelOpenLimitOrder` 0xc444e746 | `setDelegate` 0xca5eb5e1, `delegatedAction` 0x9a10cc32 | source; testnet on-chain. Reported exploit 15 July 2026: check before listing |
| SynFutures V3 | Base | Gate `0x208B443983D8BcC8578e9D86Db23FbA547071270`; one instrument per market | Gate `deposit` 0xb214faa5, `withdraw` 0x8e19899e (to caller); Instrument `trade` 0x50347fcb, `place` 0xe9544d84, `cancel` 0xc4d252f5 (size cap only) | liquidity functions until needed | source; no testnet of ours |
| GMX V2 | Arbitrum, Avalanche | In `docs/venues-v1.md` | | | on-chain (testnets) |
| Hyperliquid CoreWriter | HyperEVM | `0x3333333333333333333333333333333333333333`, `sendRawAction(bytes)`: version byte 1, 3-byte action ID, then the fields | Actions 1 (limit order; notional = price × size checkable), 10 and 11 (cancels), 7 (USD class transfer, own account) | 2, 3, 6, 9 (API wallet), 12 (builder fee), 13, 15, 16, 17 | on-chain (testnet and mainnet). Leverage is set by another Hyperliquid action, so a leverage cap isn't enforceable here yet |
| Synthetix / Kwenta | Optimism | — | — | — | Perps on Optimism closed 25 August 2025; relaunched on Ethereum mainnet, model unread |
| Aster | BNB, Ethereum, Arbitrum (deposits); trading on Aster Chain | Deposit vault (AstherusVault): BNB `0x128463A60784c4D3f46c23Af3f65Ed859Ba87974`, Ethereum `0x604DD02d620633Ae427888d41bfd15e38483736E`, Arbitrum `0x9E36CB86a159d479cEd94Fa05036f235Ac40E1d5` (its docs) | Trading moved to Aster's own chain (closed-source core), so no on-chain trade calls on our nine chains. On BNB: `deposit` 0x0efe6a8b, `depositNative` 0x608fc37a, `depositFor` 0xcf4a0c5e (`forAddress` = account). Withdrawals are signed by Aster's validators (2 of 3). Orders go to its API, signed by a plain-key API wallet: EIP-712 `Message{msg}` where `msg` is the order's query string (domain `AsterSignTransaction`, chain ID 1666). Fits the NEAR extension, like Opinion: a Chain Signatures key as the API wallet, the extension parses the query string and checks symbol, size and leverage before signing. The master wallet approves the API wallet with `POST /fapi/v3/registerAndApproveAgent`, an EIP-712 message signed “using the user's wallet private key” (chain ID 56), with an expiry and flags `canSpotTrade`, `canPerpTrade` and `canWithdraw`. Aster checks this off-chain and documents only key signatures, so plan on the Chain Signatures key as the master wallet too, and have the extension refuse `canWithdraw = true`. Only a live mainnet test, or Aster's support, could show whether an ERC-1271 master works | source; vault code checked on all three. Simple mode stopped new trades May 2026 |
| LeverUp | Monad | — | — | — | not found |

## 4. NFTs

| Venue | Chains | Address | Model | Mark |
| --- | --- | --- | --- | --- |
| Seaport 1.6 (OpenSea) | All nine | `0x0000000000000068F116a894984e2DB1123eB395` | Signed orders with ERC-1271, so our account can list and bid; buying is a transaction. The NEAR extension's `seaport.rs` has the listing rules to port | on-chain (all nine testnets) |
| Treasure (Trove) | Arbitrum, Ethereum | Arbitrum proxy `0x09986b4e255b3c548041a30a2ee312fe176731c2` → TreasureMarketplace; Ethereum `0x68d25992b1b04be8a70104de8cb598170ab9aad5` | On-chain listings: `createListing` 0xc5da1183, `createOrUpdateListing` 0x143f05e1, `updateListing` 0x9a867aab, `cancelListing` 0xb2ddee06, `buyItems` 0xa07076b2, `createOrUpdateTokenBid` 0x2c452098, `createOrUpdateCollectionBid` 0xc564e3a1, `acceptTokenBid` 0x84fa3146, `acceptCollectionBid` 0x656b67ad, `cancelManyBids` 0x4aecaa25 | source |
| Zora | Base, Ethereum, Arbitrum, Optimism, Base Sepolia, Sepolia | Timed sale `0x777777722d078c97c6ad07d9f36801e653e356ae`; secondary swap `0x777777edf27ac61671e3d5718b10bf6a8802f9f1` (testnets) | `mint` 0xa836f32f (`mintTo` = account); `buy1155` 0xb3836da9 and `sell1155` 0x55193c95 (recipients = account) | source |
| Blur | Ethereum | Proxy `0xb2ecfe4e4d61f8790bbb9de2d1259b9e2410cea5` | No ERC-1271: buy only, through Blur's API | source |
| Element | Ethereum, Base, Arbitrum, Optimism, BNB, Polygon, Avalanche | Per chain in `@reservoir0x/sdk` | 0x v4 fork; smart-account support unverified | source |
| Joepegs | Avalanche | Proxy `0xae079eda901f7727d0715aff8f82ba8295719977` | Implementation not verified | reported |
| Payment Processor | Seven mainnets, Sepolia | V2 `0x9a1d00bed7cd04bcda516d721a596eb22aac6834`, V2.1 `0x9a1d00828912f81f3fa34ca47c0bdb9c016856bf` | Has ERC-1271, but a flaw found in September 2026 exposed old listings: avoid | source |
| Magic Eden | — | — | EVM marketplace shut early 2026: drop | reported |
| Drip.Trade | HyperEVM | — | Source not public: can't verify | not found |

## 5. Prediction markets and options

| Venue | Chain | Address | Model | Mark |
| --- | --- | --- | --- | --- |
| Polymarket | Polygon, Amoy | Current (from `@polymarket/client` 0.24.0): exchange `0xE111180000d2663C0091e4f400237545B87B996B`, neg-risk exchange `0xe2222d279d744050d28e00520010520000310F59`, exchange V3 `0xe3333700cA9d93003F00f0F71f8515005F6c00Aa`, collateral pUSD `0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB`, collateral adapter `0xAdA100Db00Ca00073811820692005400218FcE1f`, conditional tokens `0x4D97DCd97eC945f40cF65F87097ACe5EA0476045`, neg-risk adapter `0xd91E80cF2E7be2e162c6513ceD06f1dD0dA35296`. Older: exchange `0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E`, neg-risk `0xC5d563A36AE78145C45a50134d48A1215220f80a`. Amoy (older version only): exchange `0xdFE02Eb6733538f8Ea35D585af8DE5958AD99E40`, conditional tokens `0x69308FB512518e39F9b16112fA8d994F4e2Bf8bB` | Orders through `POLY_1271` (finding 1); approvals of pUSD and conditional tokens to the exchange by transaction; split, merge and redeem by transaction. No current-version deployment on Amoy found | on-chain |
| Limitless | Base | Conditional tokens `0xC9c98965297Bc527861c898329Ee280632B76e18`; CTF exchange v3 `0x05c748E2f4DcDe0ec9Fa8DDc40DE6b867f923fa5` (v1 `0xa4409D988CA2218d956BeEFD3874100F444f0DC3`, v2 `0xF1De958F8641448A5ba78c01f434085385Af096D`); neg-risk exchange `0xe3E00BA3a9888d1DE4834269f62ac008b4BB5C47` (its docs) | Polymarket fork with an `ERC1271` signature type (finding 1) | source |
| Opinion | BNB | Conditional tokens `0xAD1a38cEc043e70E83a3eC30443dB285ED10D774` | Orders from a key or a Safe only. **Decided 22 December 2026: through the NEAR extension**, like Polymarket's design in `polymarket.rs`: a Chain Signatures key on BNB signs plain-key orders after the extension checks them | source |
| PancakeSwap Prediction | BNB | — | On-chain bets (`betBull`, `betBear`, `claim`) | not found (docs blocked) |
| Panoptic | Ethereum, Base, Sepolia | Factories: Ethereum `0xd5049B2647de57141dE7F65E5124707B99A452A3`, Base `0x9bE53b169a41030f1710A9B82e9eA6413f14D12E`, Sepolia `0x363a9d605ca45cBfF3b597350DeADb53cdC292c7` | Options on Uniswap pools; functions unread (not on Sourcify) | source |
| Rysk | HyperEVM, Ethereum | HyperEVM: Rysk `0x8C8bcb6D2c0E31c5789253EcC8431cA6209B4E35` (RyskHype), MarginPool `0x24a44f1dc25540c62c1196FfC297dFC951C91aB4`, MMarket `0x691a5fc3a81a144e36c6C4fBCa1fC82843c80d0d`. Ethereum: Rysk `0x7A3dDEac7A0AE6dfA9391C764499A3564F3c2AAd`, MarginPool `0x684404F2AEBAD87a6803F13741B1d638Bfe2C671` (its docs) | Quotes: trades go in through operator-only `ingresso_*` functions; the user approves the MarginPool and signs a quote off-chain. Whether it accepts ERC-1271 is unread | source |

## 6. Swaps

Approvals are exact amounts only (decided 22 December 2026, `docs/venues-v1.md`): each approval matches the amount the next call in the batch spends. For Uniswap V4 this applies to Permit2's `approve`, whose expiration must also be short.

Rule for every router: the recipient argument equals the account, every token or pool in the path is in the venue table, and native-currency variants are allowed only where the venue table says so.

| Venue | Chains | Address | Functions | Mark |
| --- | --- | --- | --- | --- |
| Uniswap V3 SwapRouter02 | Ethereum, Arbitrum, Optimism, Polygon `0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45`; Base `0x2626664c2603336E57B271c5C0b26F421741e481`; BNB `0xB971eF87ede563556b2ED4b1C0b0019111Dd85d2`; Avalanche `0xbb00FF08d01D300023C629E8fFfFcb65A5a578cE`; Monad `0xfe31f71c1b106eac32f1a19239c9a9a72ddfb900` | — | As in `docs/venues-v1.md` | source |
| Uniswap V4 (Universal Router 2.0) | Ethereum `0x66a9893cc07d91d95644aedd05d03f95e1dba8af`, Base `0x6ff5693b99212da76ad316178a184ab56d299b43`, Arbitrum `0xa51afafe0263b40edaef0df8781ea9aa03e381a3`, Optimism `0x851116d9223fabed8e56c0e6b8ad0c31d98b3507`, BNB `0x1906c1d672b88cd1b9ac7593301ca990f94eae07`, Polygon `0x1095692a6237d83c6a72f3f5efedb9a670c49223`, Avalanche `0x94b75331ae8d42c1b61065089b7d48fe14aa73b7`, Monad `0x0d97dc33264bfc1c226207428a79b26757fb9dc3`; Sepolia `0x3a9d48ab9751398bbfa63ad67599bb04e4bdf98b`, Base Sepolia `0x492e6456d9528771018deb9e87ef7750ef184104` | — | `execute(commands, inputs, deadline)`: decode each command and V4 action (finding 3). Approvals go through Permit2 `0x000000000022D473030F116dDEE9F6B43aC78BA3` (`approve(token, spender = router, amount, expiration)`). In v1 (finding 3) | Polygon, Sepolia, Base Sepolia on-chain; Monad testnet has no code |
| Aerodrome | Base | Router `0xcF77a3Ba9A5CA399B7c97c74d54e5b1Beb874E43` (pool factory `0x420DD381b31aEf6683db6B902084cB0FFECe40Da`); Slipstream SwapRouter `0x698Cb2b6dd822994581fEa6eA4Fc755d1363A92F` (latest of three) | `swapExactTokensForTokens` 0xcac88ea9, `swapExactETHForTokens` 0x903638a4, `swapExactTokensForETH` 0xc6b7f1b6; each route's `factory` must be the listed factory | source |
| Velodrome | Optimism | Router `0xa062aE8A9c5e11aaA026fc2670B0D65cCc8B2858` (pool factory `0xF1046053aa5682b4F9a81b5481394DA16BE5FF5a`); Slipstream SwapRouter `0xbA3aEe516399388C779463183d00bB579f5041Ca` (latest) | Same as Aerodrome | source |
| Curve Router NG | Ethereum `0x45312ea0eFf7E09C83CBE249fa1d7598c4C8cd4e`; Polygon, Avalanche, Optimism `0x0DCDED3545D565bA3B19E683431381007245d983`; Arbitrum `0x2191718CD32d02B8E60BAdFFeA33E4B5DD9A0A0D`; Base `0x4f37A9d177470499A2dD084621020b023fcffc1F`; BNB `0xA72C85C258A81761433B4e8da60505Fe3Dd551CC`; HyperEVM `0xd2002373543Ce3527023C75e7518C274A51ce712` | — | `exchange(route, swap_params, amount, min_dy, pools, receiver)`: receiver = account; every pool in the route listed | source |
| LFJ Liquidity Book 2.2 | Avalanche, Fuji, Monad `0x18556DA13313f3532c54711497A8FedAC273220E`; Arbitrum `0x013e138EF6008ae5FDFDE29700e3f2Bc61d21E3a` | — | `swapExactTokensForTokens` 0x2a443fae, `swapTokensForExactTokens` 0x92fe8e70, `swapExactNATIVEForTokens` 0xb066ea7c, `swapExactTokensForNATIVE` 0x9ab6156b, `swapNATIVEForExactTokens` 0x2075ad22, `swapTokensForExactNATIVE` 0x3dc8f8ec; `to` = account | Fuji on-chain (selectors in bytecode); Monad testnet has no code |
| Mento | Monad `0x4861840C2EfB2b98312B0aE34d86fD73E8f9B6f6`, Polygon `0x1Eb1D6692057949D6129ee7742C53be019b22408`; testnets (Monad, Base Sepolia, Amoy) `0xcf6cD45210b3ffE3cA28379C4683F1e60D0C2CCd` | — | Router ABI unread (not on Sourcify) | testnets on-chain |
| Spark PSM3 | Base `0x1601843c5E9bC251A3272907010AFa41Fa18347E`, Arbitrum `0x2B05F8e1cACC6974fD79A673a341Fe1f58d27266`, Optimism `0xe0F9978b907853F354d79188A3dEfbD41978af62` | — | `swap(assetIn, assetOut, amountIn, minOut, receiver, referral)`: receiver = account | source |
| Kuru | Monad | Router comes from its quote API | — | not confirmed |
| Camelot | Arbitrum | Candidate SwapRouter `0x4ee15342d6Deb297c3A2aA7CFFd451f788675F53` | — | reported only |
| QuickSwap V3, WOOFi, HyperSwap, Project X | — | — | — | not found (docs blocked) |

## 7. Lending

Rules as decided for v1: supply and repay are silent; borrow is silent under a daily cap per asset; turning collateral on is silent, turning it off needs the passkey; every `onBehalf`, `receiver` and `owner` argument equals the account.

| Venue | Chains | Address | Functions | Mark |
| --- | --- | --- | --- | --- |
| Aave V3 | Ethereum `0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2` (also Lido market `0x4e033931ad43597d96D6bcc25c280717730B58B1`); Base `0xA238Dd80C259a72e81d7e4664a9801593F98d1c5`; Arbitrum, Optimism, Polygon, Avalanche `0x794a61358D6845594F94dc1DB02A252b5b4814aD`; BNB `0x6807dc923806fE8Fd134338EABCA509979a7e0cB` | — | As in `docs/venues-v1.md` | source. No Monad or HyperEVM market in Aave's address book |
| SparkLend | Ethereum | Aave V3 fork, same functions; read the pool from its PoolAddressesProvider on-chain | — | not yet |
| Spark Savings (ERC-4626) | sUSDS: Ethereum `0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD`, Base `0x5875eEE11Cf8398102FdAd704C9E96607675467a`, Arbitrum `0xdDb46999F8891663a8F2828d25298f70416d7610`, Optimism `0xb5B2dc7fd34C249F4be7fB1fCea07950784229e0`. sUSDC: Ethereum `0xBc65ad17c5C0a2A4D159fa5a503f4992c7B545FE`, Base `0x3128a0F7f0ea68E7B7c9B00AFa7E41045828e858`, Arbitrum `0x940098b108fB7D0a7E374f6eDED7760787464609`, Optimism `0xCF9326e24EBfFBEF22ce1050007A43A3c0B6DB55` | — | `deposit`, `mint`, `withdraw`, `redeem` (receiver and owner = account) | source |
| Morpho Blue | Ethereum, Base `0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb`; Arbitrum `0x6c247b1F6182318877311737BaC0844bAa518F5e`; Optimism `0xce95AfbB8EA029495c66020883F87aaE8864AF92`; BNB `0x01b0Bd309AA75547f7a37Ad7B1219A898E67a83a`; Polygon `0x1bF0c2541F820E775182832f06c0B7Fc27A25f67`; Monad `0xD5D960E8C380B724a48AC59E2DfF1b2CB4a1eAee`; HyperEVM `0x68e37dE8d93d3496ae143F2E900490f6280C57cD` | — | `supply` 0xa99aad89, `withdraw` 0x5c2bea49, `borrow` 0x50d8cd4b, `repay` 0x20b76e81, `supplyCollateral` 0x238d6579, `withdrawCollateral` 0x8720316d; the market (oracle, rate model, LLTV) must be a listed market. Refuse `setAuthorization` 0xeecea000, `setAuthorizationWithSig`, `flashLoan`, `liquidate`. Vaults (MetaMorpho) are ERC-4626 | source. No Avalanche, no testnets |
| Euler V2 | EVC: Ethereum `0x0C9a3dd6b8F28529d72d7f9cE918D493519EE383`, Base `0x5301c7dD20bD945D2013b48ed0DEE3A284ca8989`, Arbitrum `0x6302ef0F34100CDDFb5489fbcB6eE1AA95CD1066`, BNB `0xb2E5a73CeE08593d1a076a2AE7A6e02925a640ea`, Polygon `0x90811DacA4BD23Fc79A87FBdff7522bED2d24B4B`, Avalanche `0xddcbe30A761Edd2e19bba930A977475265F36Fa1`, Monad `0x7a9324E8f270413fa2E458f5831226d99C7477CD`, HyperEVM `0xceAA7cdCD7dDBee8601127a9Abb17A974d613db4` | — | `batch` 0xc16ae7a4 and `call` 0x1f8b5215 (decode each item: listed vault, `onBehalfOfAccount` = the account exactly, no sub-accounts), `enableCollateral` 0xd44fee5a, `enableController` 0xc368516c; `disableCollateral` 0xe920e8e0 needs the passkey. Refuse `setOperator` 0xc14c11bf, `setAccountOperator` 0x9f5c462a, `permit` 0x5bedd1cd, `controlCollateral`, lockdown and nonce functions | source. No Optimism, no testnets |
| Venus | BNB | In `docs/venues-v1.md` | | on-chain (testnet) |
| BENQI | Avalanche | Comptroller `0x486Af39519B4Dc9a7fCcd318217352830E8AD9b4`; one qiToken per market | Compound fork: same rules as Venus | source |
| Curvance, HyperLend, Felix | Monad, HyperEVM | — | — | not found (docs blocked) |

## 8. Staking

| Venue | Chain | Address | Functions | Mark |
| --- | --- | --- | --- | --- |
| Lido | Ethereum, Sepolia | stETH `0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84`, wstETH `0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0`, withdrawal queue `0x889edC2eDab5f40e902b864aD4d7AdE8E412F9B1`. Sepolia (from its locator): stETH `0x3e3FE7dBc6B4C189E7128855dD526361c49b40Af`, withdrawal queue `0x1583C7b3f4C3B008720E6BcE5726336b0aB25fdd` | `submit` 0xa1903eab, wrap and unwrap, `requestWithdrawals` (owner = account), claim: same as the NEAR extension's `evm.rs` | Sepolia on-chain; mainnet source. On L2s wstETH is a bridged token: swap only |
| ether.fi | Ethereum | Liquidity pool `0x308861a430be4cce5502d0a12724771fc6daf216`, eETH `0x35fA164735182de50811E8e2E824cFb9B6118ac2`, weETH `0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee` | `deposit()` 0xd0e30db0, `deposit(referral)` 0xf340fa01, `deposit(user, referral)` 0xf9609f08 (user = account), `requestWithdraw` 0x397a1b28 (recipient = account); weETH `wrap` 0xea598cb0, `unwrap` 0xde0e9a3e | source |
| Stader | Ethereum | Manager `0xcf5EA1b38380f6aF39068375516Daf40Ed70D299`, ETHx `0xA35b1B31Ce002FBF2058D22F30f95D405200A15b` | `deposit(receiver)` 0xf340fa01, `deposit(receiver, referral)` 0xb7482509 (receiver = account) | source |
| Binance wBETH | Ethereum, BNB | `0xa2E3356610840701BDf5611a53974510Ae27E2e1` on both | Ethereum `deposit(referral)` 0xf340fa01 (pays ETH); BNB `deposit(amount, referral)` 0x6e553f65. The other BNB address in search results is the old BETH token | source |
| Rocket Pool | Ethereum | rETH `0xae78736Cd615f374D3085123A210448E74Fc6393`, RocketStorage `0x1d8f8f00cfa6758d7bE78336684788Fb0ee0Fa46` | `burn` 0x42966c68 to redeem. The deposit contract's address changes with each Rocket Pool upgrade, so suggest swapping for rETH instead | source |
| cbETH | Ethereum, Base | `0xBe9895146f7AF43049ca1c1AE358B0541Ea49704` (Ethereum) | Minted only by Coinbase: swap only | source |
| Lista (slisBNB) | BNB | slisBNB `0xB0b84D294e0C75A6abe60171b70edEb2EFd14A1B`; stake manager unconfirmed | — | token source |
| BENQI sAVAX | Avalanche | `0x2b2C81e08f1Af8835a78Bb2A90AE924ACE0eA4bE` | Implementation not verified, so functions unread | source (address) |
| Kinetiq | HyperEVM | StakingManager `0x393D0B87Ed38fc779FD9611144aE649BA6082109`, kHYPE `0xfD739d4e423301CE9385c1fb8850539D657C296D` | — | reported (its docs, via search) |
| Kintsu, Magma | Monad | — | — | not found |

## 9. What's left

1. **Still not found:** LeverUp, PancakeSwap Prediction (its docs moved to `docs.pancake.xyz`, still blocked), Panoptic's functions, Camelot, QuickSwap V3, WOOFi, HyperSwap, Project X, HyperLend, Felix, Curvance, Kintsu, Magma, the Lista stake manager, sAVAX's functions, and the SparkLend pool. Their docs sites aren't allowed from here yet, or have no machine-readable copy.
2. **Owner decisions:**
