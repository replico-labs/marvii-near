# First asset list per chain

Approved by the owner on 22 December 2026, for the first policy version. A session key may touch a token if it's listed here for that chain, or if the passkey's grant added it. The grant picks which tokens a session gets and sets the daily cap for each.

**Tokens added by the grant** (decided 22 December 2026): the user can add a token that isn't on this list with the same passkey tap that sets up or changes the session. The policy stores it, with its cap, for that account. A session key may then only `approve` it (exact amount) and `transfer` it, for use with listed venues. The policy refuses a token that is the account itself, its passkey validator, the session signer or the policy. The Confirm page says plainly that the token isn't on Marvii's list.

**How each address was checked:** taken from a vendor package (Aave's address book, Morpho's address list, Uniswap's router SDK, Lido's SDK, Polymarket's client), then read on-chain on 22 December 2026: code present, `symbol()` and `decimals()` as shown. Caps are set in each token's own units, so the decimals column matters. **BNB Chain's USDT and USDC use 18 decimals, not 6.**

**What's in, and why:** the wrapped native coin (swaps wrap and unwrap inside the batch), the main dollar stablecoins, the main bitcoin and the main liquid-staked ETH or native coin on each chain. These are the assets the v1 venues (Aave, Morpho, Euler, Uniswap, Curve, the perps and the staking venues) need. Meme coins, governance tokens and thin markets are left out, because a session key's swap could be steered into a pool with no depth.

## Mainnets

| Chain | Token | Address | Decimals | Used by |
| --- | --- | --- | --- | --- |
| Ethereum | WETH | `0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2` | 18 | swaps, lending |
| | USDC | `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48` | 6 | swaps, lending, Spark sUSDC |
| | USDT | `0xdAC17F958D2ee523a2206206994597C13D831ec7` | 6 | swaps, lending |
| | WBTC | `0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599` | 8 | swaps, lending |
| | cbBTC | `0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf` | 8 | swaps, lending |
| | stETH | `0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84` | 18 | Lido |
| | wstETH | `0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0` | 18 | Lido, lending |
| | eETH | `0x35fA164735182de50811E8e2E824cFb9B6118ac2` | 18 | ether.fi |
| | weETH | `0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee` | 18 | ether.fi, lending |
| | rETH | `0xae78736Cd615f374D3085123A210448E74Fc6393` | 18 | swaps, Rocket Pool redeem |
| | cbETH | `0xBe9895146f7AF43049ca1c1AE358B0541Ea49704` | 18 | swaps |
| | ETHx | `0xA35b1B31Ce002FBF2058D22F30f95D405200A15b` | 18 | Stader |
| | wBETH | `0xa2E3356610840701BDf5611a53974510Ae27E2e1` | 18 | Binance staking |
| Base | WETH | `0x4200000000000000000000000000000000000006` | 18 | swaps, lending, perps |
| | USDC | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` | 6 | swaps, lending, perps, Limitless |
| | cbBTC | `0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf` | 8 | swaps, lending |
| | wstETH | `0xc1CBa3fCea344f92D9239c08C0568f6F2F0ee452` | 18 | swaps, lending |
| | weETH | `0x04C0599Ae5A44757c0af6F9eC3b93da8976c150A` | 18 | swaps, lending |
| Arbitrum | WETH | `0x82aF49447D8a07e3bd95BD0d56f35241523fBab1` | 18 | swaps, lending, GMX |
| | USDC | `0xaf88d065e77c8cC2239327C5EDb3A432268e5831` | 6 | swaps, lending, GMX, gTrade, Ostium |
| | USDT0 | `0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9` | 6 | swaps, lending |
| | WBTC | `0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f` | 8 | swaps, lending |
| | wstETH | `0x5979D7b546E38E414F7E9822514be443A4800529` | 18 | swaps, lending |
| | weETH | `0x35751007a407ca6FEFfE80b3cB397736D2cf4dbe` | 18 | swaps, lending |
| Optimism | WETH | `0x4200000000000000000000000000000000000006` | 18 | swaps, lending |
| | USDC | `0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85` | 6 | swaps, lending |
| | USDT | `0x94b008aA00579c1307B0EF2c499aD98a8ce58e58` | 6 | swaps, lending |
| | WBTC | `0x68f180fcCe6836688e9084f035309E29Bf0A2095` | 8 | swaps, lending |
| | wstETH | `0x1F32b1c2345538c0c6f582fCB022739c4A194Ebb` | 18 | swaps, lending |
| | rETH | `0x9Bcef72be871e61ED4fBbc7630889beE758eb81D` | 18 | swaps, lending |
| BNB Chain | WBNB | `0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c` | 18 | swaps, lending |
| | USDT | `0x55d398326f99059fF775485246999027B3197955` | **18** | swaps, lending |
| | USDC | `0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d` | **18** | swaps, lending |
| | BTCB | `0x7130d2A12B9BCbFAe4f2634d864A1Ee1Ce3Ead9c` | 18 | swaps, lending |
| | ETH (Binance-pegged) | `0x2170Ed0880ac9A755fd29B2688956BD959F933F8` | 18 | swaps, lending |
| | wBETH | `0xa2E3356610840701BDf5611a53974510Ae27E2e1` | 18 | swaps, lending |
| | slisBNB | `0xB0b84D294e0C75A6abe60171b70edEb2EFd14A1B` | 18 | swaps, lending |
| | wstETH | `0x26c5e01524d2E6280A48F2c50fF6De7e52E9611C` | 18 | swaps, lending |
| Polygon | WPOL | `0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270` | 18 | swaps, lending |
| | USDC | `0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359` | 6 | swaps, lending |
| | USDC.e (bridged) | `0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174` | 6 | older Polymarket markets, swaps |
| | pUSD | `0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB` | 6 | Polymarket's current collateral |
| | USDT0 | `0xc2132D05D31c914a87C6611C10748AEb04B58e8F` | 6 | swaps, lending |
| | WETH | `0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619` | 18 | swaps, lending |
| | WBTC | `0x1BFD67037B42Cf73acF2047067bd4F2C47D9BfD6` | 8 | swaps, lending |
| Avalanche | WAVAX | `0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7` | 18 | swaps, lending, GMX |
| | USDC | `0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E` | 6 | swaps, lending, GMX |
| | USDt | `0x9702230A8Ea53601f5cD2dc00fDBc13d4dF4A8c7` | 6 | swaps, lending |
| | BTC.b | `0x152b9d0FdC40C096757F570A51E494bd4b943E50` | 8 | swaps, lending |
| | WETH.e | `0x49D5c2BdFfac6CE2BFdB6640F4F80f226bc10bAB` | 18 | swaps, lending |
| | sAVAX | `0x2b2C81e08f1Af8835a78Bb2A90AE924ACE0eA4bE` | 18 | swaps, lending |
| Monad | WMON | `0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A` | 18 | swaps, lending |
| | USDC | `0x754704Bc059F8C67012fEd69BC8A327a5aafb603` | 6 | swaps, lending |
| HyperEVM | WHYPE | `0x5555555555555555555555555555555555555555` | 18 | swaps, lending |
| | USDC | `0xb88339CB7199b77E23DB6E890353E22632Ba630f` | 6 | swaps, lending |
| | kHYPE | `0xfD739d4e423301CE9385c1fb8850539D657C296D` | 18 | Kinetiq, lending |
| Tempo | pathUSD | `0x20c0000000000000000000000000000000000000` | 6 | DEX, payments, fees |
| | OUSD | `0x20c0000000000000000000006a37da5c996874be` | 6 | DEX, payments, fees, Earn |

This list and `MainnetVenueTable.isListed` were compared address by address on 26 December 2026: they match on all ten chains.

**Aster deposits** (built 26 December 2026, `docs/venues-evm.md`): on Ethereum, Arbitrum and BNB Chain a session may deposit a granted token, or the native coin, into Aster's vault, but only for a recipient the grant lists, never for the smart account. Which tokens the vault accepts is the vault's own list (`_supportCurrency`), not checked here; a token it doesn't take simply fails.

## Testnets

The test assets are the ones each testnet venue actually uses, listed in `docs/venues-v1.md`: the Aave reserves per testnet (Aave's own faucet tokens on Sepolia and Arbitrum Sepolia), the Venus markets on BNB testnet, and each chain's wrapper. New findings:
- **HyperEVM testnet:** WHYPE is at the same address as on mainnet, `0x5555…5555` (code, symbol WHYPE, 18 decimals).
- **Monad testnet:** the WMON address in Uniswap's router SDK (`0x760A…5701`) has no code, so Monad testnet still has no listed wrapper.
- **Tempo testnet (Moderato):** pathUSD and OUSD are at the same addresses as on mainnet (code, `symbol()` PathUSD and OUSD; 6 decimals per Tempo's docs); the faucet hands out both. Tempo has no native coin, so no wrapper. Details in `docs/tempo.md`.
- **Amoy:** Polymarket's test collateral `0x9c4e1703476e875070ee25b56a58b008cfb8fa78` (symbol USDC, 6 decimals). A WPOL at `0x360ad4f9a9A8EFe9A8DCB5f461c4Cc1047E1Dcf9` answers as WPOL with 18 decimals, but no vendor package lists it, so it's left out until one does.

## Left out on purpose

- **Bridged stablecoins where a native one exists:** USDC.e on Arbitrum (`0xFF97…5CC8`) and Optimism (`0x7F5c…1607`). Aave still lists them, but they're being wound down. Polygon's USDC.e stays only because older Polymarket markets settle in it.
- **DAI, GHO, EURC, LUSD, FDUSD, USDe and the restaked ETH tokens** (ezETH, rsETH, wrsETH): fine to add in a later version, but not needed by any v1 venue.

## For the owner

1. ~~The starting list~~: approved 22 December 2026.
2. ~~USDC.e on Polygon~~: decided 22 December 2026, it stays, for older Polymarket markets.
3. ~~Default daily caps~~: decided 22 December 2026, **$500 a day per asset** for a new session; the passkey's grant can raise or lower it. The policy can't read prices, so each cap is stored in the token's own units: 500 for each dollar stablecoin (in its own decimals, so 500 × 10¹⁸ on BNB Chain), and for every other token $500 converted at the price on the day the defaults are written, from a named price source, rounded down. These token amounts drift as prices move; the Confirm page shows the cap in both the token and dollars at the time of granting.
