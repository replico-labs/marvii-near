# Session policy v1: venues, functions and fund rules

22 December 2026. The call-level research for the first venue policy (CLAUDE.md, Section 2). It covers the venues `docs/venues.md` found live on our testnets, minus the three that use signed orders (below).

How each fact was checked:
- **Addresses** come from each vendor's own package: `@bgd-labs/aave-address-book` 4.44.22, `@uniswap/sdk-core` 7.22.1, `@gmx-io/sdk` 3.4.1, `@venusprotocol/venus-protocol` 10.4.2 and `@venusprotocol/isolated-pools`, `@pancakeswap/smart-router` 7.8.1 and `@pancakeswap/v3-sdk` 3.10.4.
- **On-chain checks** read each address's code through ZeroDev's RPC. Where the contract can describe its own wiring, that was read too (a router's `factory()` and `WETH9()`, GMX's `dataStore()` and `router()`, a vToken's `comptroller()`, Aave's `ADDRESSES_PROVIDER()` and the provider's `getPool()`).
- **Selectors** were computed from the vendors' compiled ABIs (`@aave/core-v3`, `@uniswap/swap-router-contracts`, the GMX SDK's `ExchangeRouter` and `ExchangeRouterV2_2_1`, Venus's `VBep20`, `VBNB` and `ComptrollerInterface` artifacts). Each one was then found in the deployed bytecode or proven by a call:
  - For contracts that aren't proxies, the selector was found in the bytecode.
  - Aave's pools and Arbitrum Sepolia's WETH are proxies whose implementation slot reads zero. So each function was called with a zero amount instead. Every pool answered with its own "invalid amount" error (`26`, or `InvalidAmount()` on Base Sepolia), while a made-up selector reverted with no data.
  - Venus's comptroller is a diamond: `facetAddress()` maps `enterMarkets` and `exitMarket` to facet `0x52f4c550a310340284e07B4A8A2722c20C71D39B`.

## Venues by chain

| Testnet (chain ID) | Aave V3 Pool | Swap router (SwapRouter02 interface) | Other | Native wrapper |
|---|---|---|---|---|
| Ethereum Sepolia (11155111) | `0x6Ae43d3271ff6888e7Fc43Fd7321a503ff738951` | Uniswap `0x3bFA4769FB09eefC5a80d6E87c3B9C650f7Ae48E` | | WETH `0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14` |
| Base Sepolia (84532) | `0x8bAB6d1b75f19e9eD9fCe8b9BD338844fF79aE27` | Uniswap `0x94cC0AaC535CCDB3C01d6787D6413C739ae12bc4` | | WETH `0x4200000000000000000000000000000000000006` |
| Arbitrum Sepolia (421614) | `0xBfC91D59fdAA134A4ED45f7B584cAf96D7792Eff` | Uniswap `0x101F443B4d1b059569D643917553c771E1b9663E` | GMX V2 ExchangeRouter `0x3Fb6d5429612588510341eA60AacC282dB264295` | WETH `0x980B62Da83eFf3D4576C647993b0c1D7faf17c73` |
| OP Sepolia (11155420) | `0xb50201558B00496A145fE76f7424749556E326D8` | Uniswap `0x94cC0AaC535CCDB3C01d6787D6413C739ae12bc4` | | WETH `0x4200000000000000000000000000000000000006` |
| Avalanche Fuji (43113) | `0x8B9b2AF4afB389b4a70A474dfD4AdCD4a302bb40` | none | GMX V2 ExchangeRouter `0x0a458C96Ac0B2a130DA4BdF1aAdD4cb7Be036d11` | WAVAX `0x1D308089a2D1Ced3f1Ce36B1FcaF815b07217be3` |
| BNB testnet (97) | none | PancakeSwap SmartRouter `0x9a489505a00cE272eAa5e07Dba6491314CaE3796` | Venus core pool (below) | WBNB `0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd` |
| Polygon Amoy (80002) | none | none | Polymarket (left for later, below) | not yet verified |
| Monad testnet (10143) | none | none found with code | | not yet verified |
| HyperEVM testnet (998) | none | none | CoreWriter (left for later, below) | not yet verified |

Every address above has code, and every wiring read matched the vendor's package. The exception is OP Sepolia, in Findings. Amoy, Monad and HyperEVM get only wrapping and capped transfers in v1, once their wrappers are verified.

**Supporting contracts** (the spenders that token approvals may name):

| Chain | Contract | Address |
|---|---|---|
| Arbitrum Sepolia | GMX Router (takes ERC-20 approvals) | `0x72F13a44C8ba16a678CAD549F17bc9e06d2B8bD2` |
| Arbitrum Sepolia | GMX OrderVault / DepositVault / WithdrawalVault | `0x1b8AC606de71686fd2a1AEDEcb6E0EFba28909a2` / `0x809Ea82C394beB993c2b6B0d73b8FD07ab92DE5A` / `0x7601c9dBbDCf1f5ED1E7Adba4EFd9f2cADa037A5` |
| Fuji | GMX Router | `0x5e7d61e4C52123ADF651961e4833aCc349b61491` |
| Fuji | GMX OrderVault / DepositVault / WithdrawalVault | `0x25D23e8E655727F2687CC808BB9589525A6F599B` / `0x2964d242233036C8BDC1ADC795bB4DeA6fb929f2` / `0x74d49B6A630Bf519bDb6E4efc4354C420418A6A2` |
| BNB testnet | Venus Unitroller (comptroller) | `0x94d1820b2D1c7c7452A163983Dc888CEC546b77D` |
| BNB testnet | Venus vBNB / vUSDC / vUSDT / vETH / vBTC | `0x2E7222e51c0f6e98610A1543Aa3836E092CDe62c` / `0xD5C4C2e2facBEB59D0216D0595d63FcDc6F9A1a7` / `0xb7526572FFE56AB9D7489838Bf2E18e3323b441A` / `0x162D005F0Fff510E54958Cfc5CF32A3180A84aab` / `0xb6e9322C49FD75a367Fcb17B0Fcd62C5070EbCBe` |

The Venus core pool on BNB testnet has 45 markets; the five above are a starting set, each with `comptroller()` checked.

**Aave's test assets** (`getReservesList()` read on-chain). Sepolia's and Arbitrum Sepolia's Aave markets use Aave's own faucet WETH, not the chain's WETH:

| Chain | Reserves |
|---|---|
| Sepolia | DAI `0xFF34…a357`, LINK `0xf8Fb…EBE5`, USDC `0x94a9…E4C8`, WBTC `0x29f2…5d03`, WETH (Aave's) `0xC558…9a3c`, USDT `0xaA8E…33D0`, AAVE `0x8854…AC9a`, EURS `0x6d90…278E`, GHO `0xc4bF…9c60` |
| Base Sepolia | USDC `0xba50…4D5f`, USDT `0x0a21…6E54`, WBTC `0x5411…45a4`, WETH `0x4200…0006`, cbETH `0xD171…5c4B`, LINK `0x810D…1115` |
| Arbitrum Sepolia | USDC `0x75fa…AA4d`, WETH (Aave's) `0x1dF4…053D` |
| OP Sepolia | USDC `0x5fd8…30D7`, WETH `0x4200…0006` |
| Fuji | USDC `0x5425…Bc65`, EURC `0x5E44…0c6B`, WAVAX (Aave's) `0xd00a…A48c`, USDX `0x2291…09a9` |

Full addresses are in the research output; they'll go into the policy's tests as constants.

## Functions and where the money goes

The policy's main rule: every function that names a recipient or a beneficiary must name the account itself. A session key can then move the user's money between venues, but never out of the account (transfers to the grant's listed recipients aside).

### Aave V3 Pool (all five chains)

| Selector | Function | Rule |
|---|---|---|
| `0x617ba037` | `supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode)` | `onBehalfOf` = account; `asset` listed; `amount` counts toward the cap |
| `0x69328dec` | `withdraw(address asset, uint256 amount, address to)` | `to` = account |
| `0x573ade81` | `repay(address asset, uint256 amount, uint256 interestRateMode, address onBehalfOf)` | `onBehalfOf` = account (otherwise it pays someone else's debt) |
| `0x2dad97d4` | `repayWithATokens(address asset, uint256 amount, uint256 interestRateMode)` | always the caller's own debt |
| `0xa415bcad` | `borrow(address asset, uint256 amount, uint256 interestRateMode, uint16 referralCode, address onBehalfOf)` | `onBehalfOf` = account; `asset` listed; `amount` counts toward the grant's daily borrow cap for that asset (decided 22 December 2026) |
| `0x5a3b74b9` | `setUserUseReserveAsCollateral(address asset, bool useAsCollateral)` | `asset` listed. Turning collateral on is allowed; turning it off can bring an open loan closer to liquidation, so it's left to the passkey (proposed, not yet confirmed) |

Refused: `deposit` (the old alias of `supply`), the `…WithPermit` variants (permits need ERC-1271, which OpenZeppelin's `ERC20Permit` doesn't accept), flash loans, `setUserEMode`, liquidations. The WETH gateway is left out: native ETH is wrapped with WETH in the same batch, as CLAUDE.md already plans.

### Swap routers: Uniswap SwapRouter02 (4 chains) and PancakeSwap SmartRouter (BNB testnet)

PancakeSwap's SmartRouter has the same V3 swap structs as SwapRouter02, so one rule set covers both. All ten selectors below were found in all five routers' bytecode.

| Selector | Function | Rule |
|---|---|---|
| `0x04e45aaf` | `exactInputSingle((tokenIn, tokenOut, fee, recipient, amountIn, amountOutMinimum, sqrtPriceLimitX96))` | `recipient` = account or `address(1)`; both tokens listed; `amountIn` counts toward the cap |
| `0x5023b4df` | `exactOutputSingle((tokenIn, tokenOut, fee, recipient, amountOut, amountInMaximum, sqrtPriceLimitX96))` | as above; `amountInMaximum` counts toward the cap |
| `0xb858183f` | `exactInput((bytes path, recipient, amountIn, amountOutMinimum))` | `recipient` as above; first and last tokens of `path` listed |
| `0x09b81346` | `exactOutput((bytes path, recipient, amountOut, amountInMaximum))` | as above. The path is reversed: its first token is the output |

Recipient flags (from `Constants.sol` in `@uniswap/swap-router-contracts`): `address(1)` means "the caller", so it's accepted. `address(2)` means "leave it in the router", where anyone can sweep it, so it's refused.

Refused: `msg.value` above zero (wrap with WETH in the batch instead), `multicall` (all three versions), `sweepToken`, `unwrapWETH9`, `pull`, `refundETH`, and the V2 swaps (`0x472b43f3`, `0x42712a67`, which could be added later with the same recipient rule).

### GMX V2 ExchangeRouter (Arbitrum Sepolia, Fuji)

A GMX trade is two steps in one transaction: first send the collateral and execution fee to a GMX vault, then create the order. The account's own batch does both steps, so the policy refuses GMX's `multicall` and checks each call separately.

| Selector | Function | Rule |
|---|---|---|
| `0x7d39aaf1` | `sendWnt(address receiver, uint256 amount)` | `receiver` = that chain's OrderVault, DepositVault or WithdrawalVault, and a matching `create…` follows later in the same batch |
| `0xe6d66ac8` | `sendTokens(address token, address receiver, uint256 amount)` | as above; `token` listed; counts toward the cap |
| `0xf59c48eb` | `createOrder(…)` | `receiver` and `cancellationReceiver` = account; `callbackContract` = zero; `uiFeeReceiver` = zero; `market` listed; size and leverage limits below |
| `0xc82aa41b` | `createDeposit(…)` | `receiver` = account; `callbackContract` = zero |
| `0xe78dc235` | `createWithdrawal(…)` | `receiver` = account; `callbackContract` = zero |
| `0x7489ec23` | `cancelOrder(bytes32)` | allowed (refunds go to the order's own receivers) |
| `0x31404484`, `0x7213c5a0` | `cancelDeposit`, `cancelWithdrawal` | allowed |
| `0xdd5baad2` on Fuji, `0xe7ce88c3` on Arbitrum Sepolia | `updateOrder` | allowed. The two chains run different GMX versions, so the selector differs (Findings) |
| `0xc41b1ab3` | `claimFundingFees(address[] markets, address[] tokens, address receiver)` | `receiver` = account |
| `0xe9249b57` | `claimCollateral(…, address receiver)` | `receiver` = account |

**Size and leverage** (decided 22 December 2026: both). The grant sets a largest size per order, a daily total of size opened, and a highest leverage. The policy can't read prices: it runs while the UserOperation is validated, where ERC-7562 forbids reading other contracts' storage, oracles included. So, proposed:
- Collateral must be a listed stablecoin, valued at face value. Then leverage = `sizeDeltaUsd` (GMX's 30-decimal USD) ÷ `initialCollateralDeltaAmount` (scaled to 30 decimals).
- **Increase orders:** `sizeDeltaUsd` ≤ the per-order cap, and `sizeDeltaUsd` ≤ highest leverage × collateral. Each order meets the ratio on its own, so the whole position does too.
- **Decrease orders** that take collateral out must close size at least the highest leverage × the collateral removed. So what stays open still meets the ratio.
- Losses can still raise a position's real leverage. That is GMX's liquidation risk, which no on-chain rule can prevent.
- Volatile collateral (ETH, BTC) would need a price. That means the signer checks it off-chain, or the order needs the passkey. Proposed: passkey.

Why "a matching create follows": tokens sent to a vault without an order in the same transaction can be taken by anyone's next order.

Refused: `multicall`, `makeExternalCalls`, `sendNativeToken`, `setSavedCallbackContract`, `createTwapOrder` (could come later), `createShift`, `executeAtomicWithdrawal`, `claimAffiliateRewards`, `claimUiFees`, `setUiFeeFactor`.

**As built in `VenuePolicy` v1.0.0 (22 December 2026)**, with these changes from the plan above:
- `updateOrder` is refused, not allowed: it can raise an order's size after the policy checked its leverage, and the policy can't read the order. To change an order, cancel it and create a new one.
- `createDeposit` and `createWithdrawal` (GM liquidity) are left for a later version.
- An increase order's collateral is what the batch sent to the OrderVault, not the order's `initialCollateralDeltaAmount`: GMX ignores that number for increase orders (`OrderUtils.createOrder` reads `orderVault.recordTransferIn`).
- `cancellationReceiver` may also be zero, which GMX treats as the order's account.
- Swap paths must be empty, and only market and limit increases and market, limit and stop-loss decreases may be created.
- **Arbitrum Sepolia's markets differ from GMX's SDK.** The SDK's [WETH-USDC] and [BTC-USDC] markets aren't in the DataStore (`createOrder` reverts with `EmptyMarket`). The Reader's `getMarkets()` lists [WETH-USDC.SG] `0xb6fC…0Bcc` and [BTC-USDC.SG] `0x3A83…bBCf`, with USDC.SG `0x3253…9773` as the stablecoin; those are in the table. Fuji's three markets (AVAX, ETH, BTC against USDC `0x3eBD…725F`) match the SDK.

### Venus core pool (BNB testnet)

Venus sends everything to the caller, so the plain functions are safe by construction. The "Behalf" variants are the ones that move money elsewhere.

| Selector | Function | Rule |
|---|---|---|
| `0xa0712d68` | `mint(uint256)` on a vToken | vToken listed; counts toward the cap |
| `0x1249c58b` | `mint()` payable on vBNB | counts toward the cap |
| `0xdb006a75`, `0x852a12e3` | `redeem(uint256)`, `redeemUnderlying(uint256)` | allowed |
| `0x0e752702` | `repayBorrow(uint256)`; `0x4e4d9fea` `repayBorrow()` payable on vBNB | allowed |
| `0xc5ebeaec` | `borrow(uint256)` | vToken listed; counts toward the daily borrow cap, as with Aave |
| `0xc2998238`, `0xede4edd0` | `enterMarkets(address[])`, `exitMarket(address)` on the Unitroller | markets listed. `enterMarkets` is allowed; `exitMarket` is left to the passkey, as with Aave's collateral switch (proposed) |

Refused: `mintBehalf`, `repayBorrowBehalf` (both pay for someone else), `borrowBehalf`, `redeemBehalf`, `redeemUnderlyingBehalf`.

### Every chain: wrapping, approvals and transfers

| Selector | Function | Rule |
|---|---|---|
| `0xd0e30db0` | WETH `deposit()` | only the listed wrapper |
| `0x2e1a7d4d` | WETH `withdraw(uint256)` | only the listed wrapper |
| `0x095ea7b3` | ERC-20 `approve(address spender, uint256 amount)` | token listed; `spender` is one of that chain's listed spenders: the Aave Pool, the swap router, the GMX Router or the Venus vToken for that underlying; exact amount only (decision 3): allowed only in a batch whose next call is to that spender and spends exactly `amount` of that token, and `approve(spender, 0)` is always allowed |
| `0xa9059cbb` | ERC-20 `transfer(address to, uint256 amount)` | `to` is one of the grant's recipients; counts toward the cap |

These sit on top of the rules in `SessionPolicyBase.sol`: no self-calls, no delegatecall, no calls to modules, every call in a batch checked.

## Findings

1. **OP Sepolia's Uniswap router is wired to a different factory than the SDK says.** The router at `0x94cC…2bc4` reports `factory()` = `0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24`. That's Base Sepolia's factory address, deployed on OP Sepolia too. The SDK lists `0x8CE1…f6aF`. Both factories have WETH/USDC pools, so the router works, but its quotes must come from the router's own factory. This doesn't affect the policy, which lists the router.
2. **GMX runs different versions on the two chains.** Fuji has the current ExchangeRouter; Arbitrum Sepolia has the older v2.2.1, whose `updateOrder` takes different arguments. So the venue table must stay per chain and per selector, never "GMX everywhere".
3. **Aave's Base Sepolia market is a newer Aave version** (custom errors such as `InvalidAmount()`). The functions above are the same there.
4. **Monad testnet has no usable swap venue yet.** Uniswap's SDK lists a router (`0x4c4e…a7`) and WMON (`0x760A…5701`), and PancakeSwap's package lists a router (`0xe27d…D9De`) and factory. None of them has code on Monad testnet.
5. **Venus has more testnets than `docs/venues.md` says.** Its isolated-pools package has lending pools on Sepolia, Base Sepolia, Arbitrum Sepolia and OP Sepolia too, with comptrollers and vTokens (for example the Core pool's vUSDC and vWETH). These have different contracts from the BNB core pool and weren't checked on-chain here. They could be a v2 addition.
6. **Aave's WETH gateway isn't needed.** Wrapping in the batch does the same job with one fewer contract to trust.

## Left for later

- **Seaport, Polymarket and Hyperliquid's CoreWriter**: their main actions are signed orders, or actions whose limits live off-chain, which a session policy can't check. Each needs its own design: what the session key may sign, and whether the venue accepts ERC-1271 signatures from a smart account.
- **Native wrappers on Amoy, Monad and HyperEVM**: not yet verified.

## Decisions for the owner

1. ~~**Borrowing**~~: decided 22 December 2026, session keys may borrow on Aave and Venus under a daily cap per asset, set by the passkey's grant, separate from the spending cap. Proposed with it: turning collateral on is silent, turning it off needs the passkey.
2. ~~**GMX limits**~~: decided 22 December 2026, both a size cap (per order and daily) and a highest leverage. Proposed with it: stablecoin collateral only for session keys, since the policy can't read prices.
3. ~~**Approvals**~~: decided 22 December 2026, exact amounts only. A session key may approve a listed spender only for the amount the next call in the same batch spends; unlimited or leftover approvals need the passkey. If a venue is hacked, no standing allowance is exposed. The cost is one extra call per trade, batched into the same operation.
4. ~~**The first asset list per chain**~~: approved 22 December 2026, in `docs/assets.md`.
