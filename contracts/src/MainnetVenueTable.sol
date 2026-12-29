// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {CheckerRegistry, IVenueTable, VenueKind} from "./VenueTable.sol";

/// The venues and assets built into policy version 1 on the mainnets: the
/// same checkers as the testnet table, with the mainnet rows of
/// docs/venues-evm.md and the mainnet tokens of docs/assets.md. A VenuePolicy
/// deployed with this table is the mainnet policy; with VenueTable, the
/// testnet one. Each is one CREATE2 address on every chain it covers.
///
/// Every row was read on-chain on 24 December 2026: code present at each
/// address, each wrapper's symbol(), each SwapRouter02's WETH9(), each Aave
/// pool's ADDRESSES_PROVIDER().getPool(), each ERC-4626 vault's asset(), each
/// Venus and BENQI market's comptroller(), and for GMX each ExchangeRouter's
/// router(), dataStore() and orderHandler().orderVault(), each market in the
/// SyntheticsReader's getMarket(), and every selector the policy decodes found
/// in the ExchangeRouter's bytecode. Ostium: listed by the owner's decision on
/// 24 December 2026, with its trading proxy's implementation slot read.
///
/// Left out on purpose:
///   - Morpho Blue outside Ethereum, Base and Arbitrum, and Euler V2: no
///     market or vault there meets the rule (docs/venues-evm.md), so the
///     checker would refuse every call.
///   - Curve outside Ethereum: almost no liquidity in listed tokens there (Curve's
///     API, 28 December 2026: $0.2M to $8.9M per chain in all, under $0.6M in
///     listed tokens), so its routers there aren't listed.
///   - SynFutures: no verified source, so its checker refuses every call.
///   - Treasure on Ethereum: no trading there (none in ~20,000 blocks).
///   - (Tempo's OUSD Earn vault is listed, but its shares go only to an
///     allowlist, so it works only once Tempo allowlists the account.)
contract MainnetVenueTable is IVenueTable, CheckerRegistry {
    string public constant VERSION = "1.0.0";

    uint256 internal constant ETHEREUM = 1;
    uint256 internal constant OPTIMISM = 10;
    uint256 internal constant BNB = 56;
    uint256 internal constant POLYGON = 137;
    uint256 internal constant MONAD = 143;
    uint256 internal constant HYPEREVM = 999;
    uint256 internal constant BASE = 8453;
    uint256 internal constant ARBITRUM = 42161;
    uint256 internal constant AVALANCHE = 43114;
    uint256 internal constant TEMPO = 4217;

    constructor(
        address uniswap,
        address swap,
        address lending,
        address perps,
        address staking,
        address nft,
        address order
    ) CheckerRegistry(uniswap, swap, lending, perps, staking, nft, order) {}

    function checker(uint8 kind) external view returns (address, uint8) {
        return _checker(kind);
    }

    function venue(address t) external view returns (uint8, address) {
        uint256 id = block.chainid;
        if (id == ETHEREUM) {
            if (t == 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2) return (VenueKind.WRAPPER, address(0));
            if (t == 0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x4e033931ad43597d96D6bcc25c280717730B58B1) return (VenueKind.AAVE_POOL, address(0));
            // SparkLend Pool (spark-address-registry; the provider's getPool())
            if (t == 0xC13e21B648A5Ee794902342038FF3aDAB66BE987) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x66a9893cC07D91D95644AEDD05D03f95e1dBA8Af) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == 0x000000000022D473030F116dDEE9F6B43aC78BA3) return (VenueKind.PERMIT2, address(0));
            if (t == 0x45312ea0eFf7E09C83CBE249fa1d7598c4C8cd4e) return (VenueKind.CURVE_ROUTER, address(0));
            // Synthetix Exchange's deposit contract (developers.synthetix.io/deposits;
            // deposit() found in its implementation)
            if (t == 0xD62595c3c23B690BAEE0935e107A209Cb1Dbd37B) return (VenueKind.SYNTHETIX_DEPOSIT, address(0));
            if (t == 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD) return (VenueKind.ERC4626_VAULT, address(0));
            if (t == 0xBc65ad17c5C0a2A4D159fa5a503f4992c7B545FE) return (VenueKind.ERC4626_VAULT, address(0));
            // Morpho Blue (its address list; the chosen markets are in LendingChecker)
            if (t == 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb) return (VenueKind.MORPHO, address(0));
            // Panoptic ETH/USDC collateral trackers (USDC, WETH)
            if (t == 0x3E24E4Ab1e097F35C910eb9242a8C1530ee9C482) return (VenueKind.ERC4626_VAULT, address(0));
            if (t == 0xE1e01ac7E6b2671b82Aea4Db812a5c444523a039) return (VenueKind.ERC4626_VAULT, address(0));
            // Morpho curated vaults (docs/venues-evm.md, Morpho vaults): asset
            // on our list, over $5M, risky settings behind 3 days or abdicated,
            // no gates; the three largest per token, checked on-chain 28 Dec 2026
            if (t == 0xbeef088055857739C12CD3765F20b7679Def0f51) return (VenueKind.ERC4626_VAULT, address(0)); // Steakhouse Prime USDC (V2)
            if (t == 0x8c106EEDAd96553e64287A5A6839c3Cc78afA3D0) return (VenueKind.ERC4626_VAULT, address(0)); // Gauntlet USDC Prime (V2)
            if (t == 0xBEEF01735c132Ada46AA9aA4c54623cAA92A64CB) return (VenueKind.ERC4626_VAULT, address(0)); // Steakhouse USDC
            if (t == 0xbEef047a543E45807105E51A8BBEFCc5950fcfBa) return (VenueKind.ERC4626_VAULT, address(0)); // Steakhouse USDT
            if (t == 0xbeef003C68896c7D2c3c60d363e8d71a49Ab2bf9) return (VenueKind.ERC4626_VAULT, address(0)); // Steakhouse Prime USDT (V2)
            if (t == 0xb0c424116172B55CbB6dD3136F5989F7959e5B91) return (VenueKind.ERC4626_VAULT, address(0)); // Spark Blue Chip USDT (V2)
            if (t == 0xbeef0046fcab1dE47E41fB75BB3dC4Dfc94108E3) return (VenueKind.ERC4626_VAULT, address(0)); // Steakhouse Prime ETH (V2)
            if (t == 0x5dbf760b4fd0cDdDe0366b33aEb338b2A6d77725) return (VenueKind.ERC4626_VAULT, address(0)); // KPK ETH Yield (V2)
            if (t == 0x43fCd85E8D9D003D515f886891B7C742AC9f92da) return (VenueKind.ERC4626_VAULT, address(0)); // Gauntlet WETH Prime (V2)
            if (t == 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84) return (VenueKind.LIDO_STETH, address(0));
            if (t == 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0) return (VenueKind.LIDO_WSTETH, address(0));
            if (t == 0x889edC2eDab5f40e902b864aD4d7AdE8E412F9B1) return (VenueKind.LIDO_QUEUE, address(0));
            if (t == 0x308861A430be4cce5502d0A12724771Fc6DaF216) return (VenueKind.ETHERFI_POOL, address(0));
            if (t == 0x7d5706f6ef3F89B3951E23e557CDFBC3239D4E2c) return (VenueKind.ETHERFI_POOL, address(0));
            if (t == 0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee) return (VenueKind.ETHERFI_WEETH, address(0));
            if (t == 0xcf5EA1b38380f6aF39068375516Daf40Ed70D299) return (VenueKind.STADER, address(0));
            if (t == 0xa2E3356610840701BDf5611a53974510Ae27E2e1) return (VenueKind.WBETH, address(0));
            if (t == 0xae78736Cd615f374D3085123A210448E74Fc6393) return (VenueKind.RETH, address(0));
            if (t == 0x777777722D078c97c6ad07d9f36801e653E356Ae) return (VenueKind.ZORA_TIMED_SALE, address(0));
            if (t == 0x777777EDF27Ac61671e3D5718b10bf6a8802f9f1) return (VenueKind.ZORA_SWAP, address(0));
            if (t == 0x0000000000000068F116a894984e2DB1123eB395) return (VenueKind.SEAPORT, address(0));
            // Aster's deposit vault (proxy; implementation verified on Sourcify)
            if (t == 0x604DD02d620633Ae427888d41bfd15e38483736E) return (VenueKind.ASTER_VAULT, address(0));
        } else if (id == BASE) {
            // WOOFi WooRouterV2 (learn.woo.org)
            if (t == 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7) return (VenueKind.WOOFI_ROUTER, address(0));
            if (t == 0x4200000000000000000000000000000000000006) return (VenueKind.WRAPPER, address(0));
            if (t == 0xA238Dd80C259a72e81d7e4664a9801593F98d1c5) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x2626664c2603336E57B271c5C0b26F421741e481) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x6fF5693b99212Da76ad316178A184AB56D299b43) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == 0x000000000022D473030F116dDEE9F6B43aC78BA3) return (VenueKind.PERMIT2, address(0));
            if (t == 0xcF77a3Ba9A5CA399B7c97c74d54e5b1Beb874E43) return (VenueKind.SOLIDLY_ROUTER, address(0));
            if (t == 0x698Cb2b6dd822994581fEa6eA4Fc755d1363A92F) return (VenueKind.SLIPSTREAM_ROUTER, address(0));
            if (t == 0x1601843c5E9bC251A3272907010AFa41Fa18347E) return (VenueKind.PSM3, address(0));
            if (t == 0x3128a0F7f0ea68E7B7c9B00AFa7E41045828e858) return (VenueKind.ERC4626_VAULT, address(0));
            // Morpho Blue (its address list; the chosen markets are in LendingChecker)
            if (t == 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb) return (VenueKind.MORPHO, address(0));
            // Morpho curated vaults (docs/venues-evm.md, Morpho vaults): asset
            // on our list, over $5M, risky settings behind 3 days or abdicated,
            // no gates; the three largest per token, checked on-chain 28 Dec 2026
            if (t == 0xbeeff2490FEffa212faC2f6553682C219E6a8845) return (VenueKind.ERC4626_VAULT, address(0)); // Steakhouse High Yield USDC Edition (V2)
            if (t == 0xbeef0e0834849aCC03f0089F01f4F1Eeb06873C9) return (VenueKind.ERC4626_VAULT, address(0)); // Steakhouse Prime USDC (V2)
            if (t == 0xeE8F4eC5672F09119b96Ab6fB59C27E1b7e44b61) return (VenueKind.ERC4626_VAULT, address(0)); // Gauntlet USDC Prime
            if (t == 0x6cD5aC19a07518A8092eEFfDA4f1174C72704eeb) return (VenueKind.GTRADE, address(0));
            if (t == 0x44914408af82bC9983bbb330e3578E1105e11d4e) return (VenueKind.AVANTIS, address(0));
            if (t == 0x8a311D7048c35985aa31C131B9A13e03a5f7422d) return (VenueKind.AVANTIS_STORAGE, address(0));
            if (t == 0x777777722D078c97c6ad07d9f36801e653E356Ae) return (VenueKind.ZORA_TIMED_SALE, address(0));
            if (t == 0x777777EDF27Ac61671e3D5718b10bf6a8802f9f1) return (VenueKind.ZORA_SWAP, address(0));
            if (t == 0x05c748E2f4DcDe0ec9Fa8DDc40DE6b867f923fa5) return (VenueKind.LIMITLESS_EXCHANGE, address(0));
            if (t == 0xe3E00BA3a9888d1DE4834269f62ac008b4BB5C47) return (VenueKind.LIMITLESS_EXCHANGE, address(0));
            if (t == 0x0000000000000068F116a894984e2DB1123eB395) return (VenueKind.SEAPORT, address(0));
        } else if (id == ARBITRUM) {
            // Aster's deposit vault (proxy; implementation exact match on Sourcify)
            if (t == 0x9E36CB86a159d479cEd94Fa05036f235Ac40E1d5) return (VenueKind.ASTER_VAULT, address(0));
            // WOOFi WooRouterV2 (learn.woo.org)
            if (t == 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7) return (VenueKind.WOOFI_ROUTER, address(0));
            if (t == 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1) return (VenueKind.WRAPPER, address(0));
            // Camelot AMMv3 and AMMv4 SwapRouters (docs.camelot.exchange)
            if (t == 0x1F721E2E82F6676FCE4eA07A5958cF098D339e18) return (VenueKind.ALGEBRA_ROUTER, address(0));
            if (t == 0x4ee15342d6Deb297c3A2aA7CFFd451f788675F53) return (VenueKind.ALGEBRA_ROUTER, address(0));
            if (t == 0x794a61358D6845594F94dc1DB02A252b5b4814aD) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0xA51afAFe0263b40EdaEf0Df8781eA9aa03E381a3) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == 0x000000000022D473030F116dDEE9F6B43aC78BA3) return (VenueKind.PERMIT2, address(0));
            if (t == 0x013e138EF6008ae5FDFDE29700e3f2Bc61d21E3a) return (VenueKind.LFJ_ROUTER, address(0));
            if (t == 0x2B05F8e1cACC6974fD79A673a341Fe1f58d27266) return (VenueKind.PSM3, address(0));
            if (t == 0x940098b108fB7D0a7E374f6eDED7760787464609) return (VenueKind.ERC4626_VAULT, address(0));
            // Morpho Blue (its address list; the chosen markets are in LendingChecker)
            if (t == 0x6c247b1F6182318877311737BaC0844bAa518F5e) return (VenueKind.MORPHO, address(0));
            if (t == 0x6776c2b52179BC737193DE3bc75262681006AA27) return (VenueKind.GMX_EXCHANGE_ROUTER, address(0));
            if (t == 0x7452c558d45f8afC8c83dAe62C3f8A5BE19c71f6) return (VenueKind.GMX_ROUTER, address(0));
            if (t == 0xFF162c694eAA571f685030649814282eA457f169) return (VenueKind.GTRADE, address(0));
            // Ostium's trading proxy (implementation 0x8CBb…515a) and its trading storage
            if (t == 0x6D0bA1f9996DBD8885827e1b2e8f6593e7702411) return (VenueKind.OSTIUM, address(0));
            if (t == 0xcCd5891083A8acD2074690F65d3024E7D13d66E7) return (VenueKind.OSTIUM_STORAGE, address(0));
            if (t == 0x09986B4e255B3c548041a30A2Ee312Fe176731c2) return (VenueKind.TREASURE, address(0));
            if (t == 0x777777722D078c97c6ad07d9f36801e653E356Ae) return (VenueKind.ZORA_TIMED_SALE, address(0));
            if (t == 0x777777EDF27Ac61671e3D5718b10bf6a8802f9f1) return (VenueKind.ZORA_SWAP, address(0));
            if (t == 0x0000000000000068F116a894984e2DB1123eB395) return (VenueKind.SEAPORT, address(0));
        } else if (id == OPTIMISM) {
            // WOOFi WooRouterV2 (learn.woo.org)
            if (t == 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7) return (VenueKind.WOOFI_ROUTER, address(0));
            if (t == 0x4200000000000000000000000000000000000006) return (VenueKind.WRAPPER, address(0));
            if (t == 0x794a61358D6845594F94dc1DB02A252b5b4814aD) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x851116D9223fabED8E56C0E6b8Ad0c31d98B3507) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == 0x000000000022D473030F116dDEE9F6B43aC78BA3) return (VenueKind.PERMIT2, address(0));
            if (t == 0xa062aE8A9c5e11aaA026fc2670B0D65cCc8B2858) return (VenueKind.SOLIDLY_ROUTER, address(0));
            if (t == 0xbA3aEe516399388C779463183d00bB579f5041Ca) return (VenueKind.SLIPSTREAM_ROUTER, address(0));
            if (t == 0xe0F9978b907853F354d79188A3dEfbD41978af62) return (VenueKind.PSM3, address(0));
            if (t == 0xCF9326e24EBfFBEF22ce1050007A43A3c0B6DB55) return (VenueKind.ERC4626_VAULT, address(0));
            if (t == 0x777777722D078c97c6ad07d9f36801e653E356Ae) return (VenueKind.ZORA_TIMED_SALE, address(0));
            if (t == 0x777777EDF27Ac61671e3D5718b10bf6a8802f9f1) return (VenueKind.ZORA_SWAP, address(0));
            if (t == 0x0000000000000068F116a894984e2DB1123eB395) return (VenueKind.SEAPORT, address(0));
        } else if (id == BNB) {
            // Aster's deposit vault (proxy; implementation exact match on Sourcify)
            if (t == 0x128463A60784c4D3f46c23Af3f65Ed859Ba87974) return (VenueKind.ASTER_VAULT, address(0));
            // wBETH: deposit Binance-pegged ETH, request withdrawal
            if (t == 0xa2E3356610840701BDf5611a53974510Ae27E2e1) return (VenueKind.WBETH, address(0));
            // Lista slisBNB StakeManager (lista-dao/synclub-contracts)
            if (t == 0x1adB950d8bB3dA4bE104211D5AB038628e477fE6) return (VenueKind.LISTA, address(0));
            // PancakeSwap Prediction BTC and ETH (docs.pancake.xyz)
            if (t == 0x48781a7d35f6137a9135Bbb984AF65fd6AB25618) return (VenueKind.PANCAKE_PREDICTION, address(0));
            if (t == 0x7451F994A8D510CBCB46cF57D50F31F188Ff58F5) return (VenueKind.PANCAKE_PREDICTION, address(0));
            // WOOFi WooRouterV2 (learn.woo.org)
            if (t == 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7) return (VenueKind.WOOFI_ROUTER, address(0));
            if (t == 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c) return (VenueKind.WRAPPER, address(0));
            if (t == 0x6807dc923806fE8Fd134338EABCA509979a7e0cB) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0xB971eF87ede563556b2ED4b1C0b0019111Dd85d2) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x1906c1d672b88cD1B9aC7593301cA990F94Eae07) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == 0x000000000022D473030F116dDEE9F6B43aC78BA3) return (VenueKind.PERMIT2, address(0));
            if (t == 0xfD36E2c2a6789Db23113685031d7F16329158384) return (VenueKind.VENUS_COMPTROLLER, address(0));
            if (t == 0xA07c5b74C9B40447a954e1466938b865b6BBea36) return (VenueKind.VENUS_NATIVE_MARKET, address(0));
            if (t == 0xecA88125a5ADbe82614ffC12D0DB554E2e2867C8) {
                return (VenueKind.VENUS_MARKET, 0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d); // vUSDC
            }
            if (t == 0xfD5840Cd36d94D7229439859C0112a4185BC0255) {
                return (VenueKind.VENUS_MARKET, 0x55d398326f99059fF775485246999027B3197955); // vUSDT
            }
            if (t == 0x882C173bC7Ff3b7786CA16dfeD3DFFfb9Ee7847B) {
                return (VenueKind.VENUS_MARKET, 0x7130d2A12B9BCbFAe4f2634d864A1Ee1Ce3Ead9c); // vBTC
            }
            if (t == 0xf508fCD89b8bd15579dc79A6827cB4686A3592c8) {
                return (VenueKind.VENUS_MARKET, 0x2170Ed0880ac9A755fd29B2688956BD959F933F8); // vETH
            }
            if (t == 0x6CFdEc747f37DAf3b87a35a1D9c8AD3063A1A8A0) {
                return (VenueKind.VENUS_MARKET, 0xa2E3356610840701BDf5611a53974510Ae27E2e1); // vWBETH
            }
            if (t == 0x89c910Eb8c90df818b4649b508Ba22130Dc73Adc) {
                return (VenueKind.VENUS_MARKET, 0xB0b84D294e0C75A6abe60171b70edEb2EFd14A1B); // vslisBNB
            }
            if (t == 0x6bCa74586218dB34cdB402295796b79663d816e9) {
                return (VenueKind.VENUS_MARKET, 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c); // vWBNB
            }
            if (t == 0x0000000000000068F116a894984e2DB1123eB395) return (VenueKind.SEAPORT, address(0));
        } else if (id == POLYGON) {
            // Mento router
            if (t == 0x1Eb1D6692057949D6129ee7742C53be019b22408) return (VenueKind.MENTO_ROUTER, address(0));
            // WOOFi WooRouterV2 (learn.woo.org)
            if (t == 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7) return (VenueKind.WOOFI_ROUTER, address(0));
            if (t == 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270) return (VenueKind.WRAPPER, address(0));
            // QuickSwap V3 and V4 Algebra SwapRouters (docs.quickswap.exchange)
            if (t == 0xf5b509bB0909a69B1c207E495f687a596C168E12) return (VenueKind.ALGEBRA_ROUTER, address(0));
            if (t == 0x96FeF39089380F4319e8eF01aA8338615C36f1BB) return (VenueKind.ALGEBRA_ROUTER, address(0));
            if (t == 0x794a61358D6845594F94dc1DB02A252b5b4814aD) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x1095692A6237d83C6a72F3F5eFEdb9A670C49223) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == 0x000000000022D473030F116dDEE9F6B43aC78BA3) return (VenueKind.PERMIT2, address(0));
            if (t == 0x209A9A01980377916851af2cA075C2b170452018) return (VenueKind.GTRADE, address(0));
            if (t == 0xE111180000d2663C0091e4f400237545B87B996B) return (VenueKind.POLYMARKET_EXCHANGE, address(0));
            if (t == 0xe2222d279d744050d28e00520010520000310F59) return (VenueKind.POLYMARKET_EXCHANGE, address(0));
            if (t == 0x0000000000000068F116a894984e2DB1123eB395) return (VenueKind.SEAPORT, address(0));
        } else if (id == AVALANCHE) {
            // BENQI sAVAX (StakedAvax, verified source)
            if (t == 0x2b2C81e08f1Af8835a78Bb2A90AE924ACE0eA4bE) return (VenueKind.SAVAX, address(0));
            // WOOFi WooRouterV2 (learn.woo.org)
            if (t == 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7) return (VenueKind.WOOFI_ROUTER, address(0));
            if (t == 0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7) return (VenueKind.WRAPPER, address(0));
            if (t == 0x794a61358D6845594F94dc1DB02A252b5b4814aD) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0xbb00FF08d01D300023C629E8fFfFcb65A5a578cE) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x94b75331AE8d42C1b61065089B7d48FE14aA73b7) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == 0x000000000022D473030F116dDEE9F6B43aC78BA3) return (VenueKind.PERMIT2, address(0));
            if (t == 0x18556DA13313f3532c54711497A8FedAC273220E) return (VenueKind.LFJ_ROUTER, address(0));
            if (t == 0x486Af39519B4Dc9a7fCcd318217352830E8AD9b4) return (VenueKind.VENUS_COMPTROLLER, address(0));
            if (t == 0x5C0401e81Bc07Ca70fAD469b451682c0d747Ef1c) return (VenueKind.VENUS_NATIVE_MARKET, address(0));
            if (t == 0xB715808a78F6041E46d61Cb123C9B4A27056AE9C) {
                return (VenueKind.VENUS_MARKET, 0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E); // qiUSDCn
            }
            if (t == 0xd8fcDa6ec4Bdc547C0827B8804e89aCd817d56EF) {
                return (VenueKind.VENUS_MARKET, 0x9702230A8Ea53601f5cD2dc00fDBc13d4dF4A8c7); // qiUSDTn
            }
            if (t == 0x89a415b3D20098E6A6C8f7a59001C67BD3129821) {
                return (VenueKind.VENUS_MARKET, 0x152b9d0FdC40C096757F570A51E494bd4b943E50); // qiBTC.b
            }
            if (t == 0x334AD834Cd4481BB02d09615E7c11a00579A7909) {
                return (VenueKind.VENUS_MARKET, 0x49D5c2BdFfac6CE2BFdB6640F4F80f226bc10bAB); // qiETH
            }
            if (t == 0xF362feA9659cf036792c9cb02f8ff8198E21B4cB) {
                return (VenueKind.VENUS_MARKET, 0x2b2C81e08f1Af8835a78Bb2A90AE924ACE0eA4bE); // qisAVAX
            }
            if (t == 0x5b7693839ef8d767168891797B9d2f319e351672) return (VenueKind.GMX_EXCHANGE_ROUTER, address(0));
            if (t == 0x820F5FfC5b525cD4d88Cd91aCf2c28F16530Cc68) return (VenueKind.GMX_ROUTER, address(0));
            if (t == 0x0000000000000068F116a894984e2DB1123eB395) return (VenueKind.SEAPORT, address(0));
        } else if (id == MONAD) {
            // Mento router
            if (t == 0x4861840C2EfB2b98312B0aE34d86fD73E8f9B6f6) return (VenueKind.MENTO_ROUTER, address(0));
            // LFJ Liquidity Book router 2.2 (same address as on Avalanche)
            if (t == 0x18556DA13313f3532c54711497A8FedAC273220E) return (VenueKind.LFJ_ROUTER, address(0));
            // Curvance cAUSD, cWMON and cUSDC (docs.curvance.com)
            if (t == 0x6E182EB501800C555bd5E662E6D350D627F504D8) return (VenueKind.ERC4626_VAULT, address(0));
            if (t == 0xE01d426B589c7834a5F6B20D7e992A705d3c22ED) return (VenueKind.ERC4626_VAULT, address(0));
            if (t == 0x8EE9FC28B8Da872c38A496e9dDB9700bb7261774) return (VenueKind.ERC4626_VAULT, address(0));
            // Morpho curated vaults (docs/venues-evm.md, Morpho vaults): asset
            // on our list, over $5M, risky settings behind 3 days or abdicated,
            // no gates; the three largest per token, checked on-chain 28 Dec 2026
            if (t == 0x80017bF0f793EBbE9679Cd61ff0e395B62CAbB59) return (VenueKind.ERC4626_VAULT, address(0)); // August USDC (V2)
            if (t == 0xdE16452C1f8CC209D8E9b104b7F240D9A251768B) return (VenueKind.ERC4626_VAULT, address(0)); // August USPC (V2)
            // Kintsu sMON vault (docs.kintsu.xyz)
            if (t == 0xA3227C5969757783154C60bF0bC1944180ed81B9) return (VenueKind.KINTSU, address(0));
            // FastLane shMON (address from the curvance npm package; verified on Sourcify)
            if (t == 0x1B68626dCa36c7fE922fD2d55E4f631d962dE19c) return (VenueKind.SHMONAD, address(0));
            // Kuru AccountCore and its nine order books (docs.kuru.io/deployments/mainnet;
            // each book's baseToken() and AccountCore's record checked on-chain)
            if (t == 0x264123a9B96Cc1193944cC25C188f1bD3dFa670e) return (VenueKind.KURU_CORE, address(0));
            if (
                t == 0xc9dE998e272d59a19CEA3783C8dd44f87A86405D || t == 0x8121EE960066e4344A213F9aC7502395502aEe7a
                    || t == 0xAE8E0cf4A9ff696b5f6EC0B1339200EB4c09E422 || t == 0x9d29630Ae2DCf02cB0Cf05e17F45D95f01f15798
                    || t == 0xf3FB2ec6ffb2A24506769bfaA3aD9B1EeB7D41Eb || t == 0xBb180c8B6D3eE0b4316B224C53B80dC4e354d24F
                    || t == 0xEdf008258139ee23cf2bDB9C360f69131dC72708 || t == 0xf884c7631a7150F28c139a3A9f8B669258b5b285
                    || t == 0xED3727e833200c849fbd18e15eD0D091c9B0F3aF
            ) return (VenueKind.KURU_BOOK, address(0));
            // Upshift sAUSD vault (docs.upshift.finance; selectors matched on-chain)
            if (t == 0xD793c04B87386A6bb84ee61D98e0065FdE7fdA5E) return (VenueKind.UPSHIFT, address(0));
            // Capricorn CL's V3 SwapRouter (capricorn-1.gitbook.io; WETH9() is WMON)
            if (t == 0xdac97b6a3951641B177283028A8f428332333071) return (VenueKind.V3_ROUTER_V1, address(0));
            // Magma gMON (magmastaking.xyz's app; name() and asset() checked on-chain)
            if (t == 0x8498312A6B3CbD158bf0c93AbdCF29E6e4F55081) return (VenueKind.MAGMA, address(0));
            // LeverUp's Diamond (developer-docs.leverup.xyz, Networks & Contracts)
            if (t == 0xea1b8E4aB7f14F7dCA68c5B214303B13078FC5ec) return (VenueKind.LEVERUP, address(0));
            // WOOFi WooRouterV2 (learn.woo.org)
            if (t == 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7) return (VenueKind.WOOFI_ROUTER, address(0));
            if (t == 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A) return (VenueKind.WRAPPER, address(0));
            if (t == 0xfE31F71C1b106EAc32F1A19239c9a9A72ddfb900) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x0D97Dc33264bfC1c226207428A79b26757fb9dc3) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == 0x000000000022D473030F116dDEE9F6B43aC78BA3) return (VenueKind.PERMIT2, address(0));
            if (t == 0x0000000000000068F116a894984e2DB1123eB395) return (VenueKind.SEAPORT, address(0));
        } else if (id == HYPEREVM) {
            // WOOFi WooRouterV2 (learn.woo.org)
            if (t == 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7) return (VenueKind.WOOFI_ROUTER, address(0));
            if (t == 0x5555555555555555555555555555555555555555) return (VenueKind.WRAPPER, address(0));
            if (t == 0x3333333333333333333333333333333333333333) return (VenueKind.CORE_WRITER, address(0));
            // HyperLend Pool, an Aave V3 fork (its docs; the provider's getPool())
            if (t == 0x00A89d7a5A02160f20150EbEA7a2b5E4879A1A8b) return (VenueKind.AAVE_POOL, address(0));
            // Kintsu StakedHype vault (docs.kintsu.xyz; flow proved on a fork)
            if (t == 0xDDC126c12F9F8DF5a6fC273f6D43C1E21b4d2945) return (VenueKind.KINTSU, address(0));
            // Kinetiq StakingManager (its docs; stake and withdraw proved on a fork)
            if (t == 0x393D0B87Ed38fc779FD9611144aE649BA6082109) return (VenueKind.KINETIQ, address(0));
            // Felix stability pools (usefelix.xyz; its collateral registry)
            if (
                t == 0x576c9c501473e01aE23748de28415a74425eFD6b || t == 0xabF0369530205aE56dD4C49629474C65d1168924
                    || t == 0x56a346E0730cb209A93964C41CD36098030779ab || t == 0xADfBa621a75bEceD7Dd1727B2067047b7EeedC8b
            ) return (VenueKind.FELIX_SP, address(0));
            // HyperSwap V3 SwapRouter02 (its docs; WETH9() is WHYPE)
            if (t == 0x6D99e7f6747AF2cDbB5164b6DD50e40D4fDe1e77) return (VenueKind.V3_ROUTER, address(0));
            // Project X's V3 SwapRouter (prjx.com's app config; WETH9() is WHYPE)
            if (t == 0x1EbDFC75FfE3ba3de61E7138a3E8706aC841Af9B) return (VenueKind.V3_ROUTER_V1, address(0));
            if (t == 0x0000000000000068F116a894984e2DB1123eB395) return (VenueKind.SEAPORT, address(0));
        } else if (id == TEMPO) {
            // the Stablecoin DEX precompile (code present, as on Moderato)
            if (t == 0xDEc0000000000000000000000000000000000000) return (VenueKind.TEMPO_DEX, address(0));
            // Tempo's OUSD Earn vault (asset() and earnShare() read on-chain).
            // Its share token is allowlisted: deposits work only once the
            // vault's admin adds the account (docs/tempo.md).
            if (t == 0x770c011b436dE8f56a8667cC337aD98aae3ccBE7) return (VenueKind.TEMPO_EARN, address(0));
            // The Morpho Vault V2 behind it, which has no gates (docs/tempo.md)
            if (t == 0x0D136e26B4D9e4836fc5cb202baeb49Cb6f5df48) return (VenueKind.ERC4626_VAULT, address(0));
            // Uniswap's Universal Router 2.0 and Permit2 on Tempo (code present;
            // the router's poolManager() and embedded V3 factory read on-chain)
            if (t == 0xA2Dc7d0266f0CC50b3eEaF36c9BFCeCFF1BEea91) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == 0x000000000022D473030F116dDEE9F6B43aC78BA3) return (VenueKind.PERMIT2, address(0));
        }
        return (VenueKind.NONE, address(0));
    }

    function isListed(address t) external view returns (bool) {
        uint256 id = block.chainid;
        if (id == ETHEREUM) {
            // WETH, USDC, USDT, WBTC, cbBTC, stETH, wstETH, eETH, weETH, rETH, cbETH, ETHx, wBETH
            return t == 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2 || t == 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48
                || t == 0xdAC17F958D2ee523a2206206994597C13D831ec7 || t == 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599
                || t == 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf || t == 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84
                || t == 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0 || t == 0x35fA164735182de50811E8e2E824cFb9B6118ac2
                || t == 0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee || t == 0xae78736Cd615f374D3085123A210448E74Fc6393
                || t == 0xBe9895146f7AF43049ca1c1AE358B0541Ea49704 || t == 0xA35b1B31Ce002FBF2058D22F30f95D405200A15b
                || t == 0xa2E3356610840701BDf5611a53974510Ae27E2e1;
        } else if (id == BASE) {
            // WETH, USDC, cbBTC, wstETH, weETH
            return t == 0x4200000000000000000000000000000000000006 || t == 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
                || t == 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf || t == 0xc1CBa3fCea344f92D9239c08C0568f6F2F0ee452
                || t == 0x04C0599Ae5A44757c0af6F9eC3b93da8976c150A;
        } else if (id == ARBITRUM) {
            // WETH, USDC, USDT0, WBTC, wstETH, weETH
            return t == 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1 || t == 0xaf88d065e77c8cC2239327C5EDb3A432268e5831
                || t == 0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9 || t == 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f
                || t == 0x5979D7b546E38E414F7E9822514be443A4800529 || t == 0x35751007a407ca6FEFfE80b3cB397736D2cf4dbe;
        } else if (id == OPTIMISM) {
            // WETH, USDC, USDT, WBTC, wstETH, rETH
            return t == 0x4200000000000000000000000000000000000006 || t == 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85
                || t == 0x94b008aA00579c1307B0EF2c499aD98a8ce58e58 || t == 0x68f180fcCe6836688e9084f035309E29Bf0A2095
                || t == 0x1F32b1c2345538c0c6f582fCB022739c4A194Ebb || t == 0x9Bcef72be871e61ED4fBbc7630889beE758eb81D;
        } else if (id == BNB) {
            // WBNB, USDT, USDC, BTCB, ETH (Binance-pegged), wBETH, slisBNB, wstETH
            return t == 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c || t == 0x55d398326f99059fF775485246999027B3197955
                || t == 0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d || t == 0x7130d2A12B9BCbFAe4f2634d864A1Ee1Ce3Ead9c
                || t == 0x2170Ed0880ac9A755fd29B2688956BD959F933F8 || t == 0xa2E3356610840701BDf5611a53974510Ae27E2e1
                || t == 0xB0b84D294e0C75A6abe60171b70edEb2EFd14A1B || t == 0x26c5e01524d2E6280A48F2c50fF6De7e52E9611C;
        } else if (id == POLYGON) {
            // WPOL, USDC, USDC.e (bridged), pUSD, USDT0, WETH, WBTC
            return t == 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270 || t == 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359
                || t == 0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174 || t == 0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB
                || t == 0xc2132D05D31c914a87C6611C10748AEb04B58e8F || t == 0x7ceB23fD6bC0adD59E62ac25578270cFf1b9f619
                || t == 0x1BFD67037B42Cf73acF2047067bd4F2C47D9BfD6;
        } else if (id == AVALANCHE) {
            // WAVAX, USDC, USDt, BTC.b, WETH.e, sAVAX
            return t == 0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7 || t == 0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E
                || t == 0x9702230A8Ea53601f5cD2dc00fDBc13d4dF4A8c7 || t == 0x152b9d0FdC40C096757F570A51E494bd4b943E50
                || t == 0x49D5c2BdFfac6CE2BFdB6640F4F80f226bc10bAB || t == 0x2b2C81e08f1Af8835a78Bb2A90AE924ACE0eA4bE;
        } else if (id == MONAD) {
            // WMON, USDC
            return t == 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A || t == 0x754704Bc059F8C67012fEd69BC8A327a5aafb603;
        } else if (id == HYPEREVM) {
            // WHYPE, USDC, kHYPE
            return t == 0x5555555555555555555555555555555555555555 || t == 0xb88339CB7199b77E23DB6E890353E22632Ba630f
                || t == 0xfD739d4e423301CE9385c1fb8850539D657C296D;
        } else if (id == TEMPO) {
            // pathUSD, OUSD (symbol() and decimals() read on-chain)
            return t == 0x20C0000000000000000000000000000000000000 || t == 0x20c0000000000000000000006a37DA5C996874BE;
        }
        return false;
    }

    // GMX V2, from @gmx-io/sdk 3.4.1, checked on-chain (above).

    function gmx() external view returns (address, address, address) {
        uint256 id = block.chainid;
        if (id == ARBITRUM) {
            return (
                0x6776c2b52179BC737193DE3bc75262681006AA27,
                0x7452c558d45f8afC8c83dAe62C3f8A5BE19c71f6,
                0x31eF83a530Fde1B38EE9A18093A333D8Bbbc40D5
            );
        }
        if (id == AVALANCHE) {
            return (
                0x5b7693839ef8d767168891797B9d2f319e351672,
                0x820F5FfC5b525cD4d88Cd91aCf2c28F16530Cc68,
                0xD3D60D22d415aD43b7e64b510D86A30f19B1B12C
            );
        }
        return (address(0), address(0), address(0));
    }

    function isGmxMarket(address m) external view returns (bool) {
        uint256 id = block.chainid;
        // ETH/USD [WETH-USDC], BTC/USD [WBTC-USDC]
        if (id == ARBITRUM) {
            return m == 0x70d95587d40A2caf56bd97485aB3Eec10Bee6336 || m == 0x47c031236e19d024b42f8AE6780E44A573170703;
        }
        // AVAX/USD [WAVAX-USDC], ETH/USD [WETH.e-USDC], BTC/USD [BTC.b-USDC]
        if (id == AVALANCHE) {
            return m == 0x913C1F46b48b3eD35E7dc3Cf754d4ae8499F31CF || m == 0xB7e69749E3d2EDd90ea59A4932EFEa2D41E245d7
                || m == 0xFb02132333A79C8B5Bd0b64E3AbccA5f7fAf2937;
        }
        return false;
    }

    function gmxStableDecimals(address t) external view returns (uint8) {
        uint256 id = block.chainid;
        if (id == ARBITRUM && t == 0xaf88d065e77c8cC2239327C5EDb3A432268e5831) return 6; // USDC
        if (id == AVALANCHE && t == 0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E) return 6; // USDC
        return 0;
    }
}
