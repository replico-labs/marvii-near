// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// What kind of venue a contract is, for the policy's decoders.
library VenueKind {
    uint8 internal constant NONE = 0;
    /// WETH-style native wrapper: deposit() with value, withdraw(uint256).
    uint8 internal constant WRAPPER = 1;
    /// Aave V3 Pool.
    uint8 internal constant AAVE_POOL = 2;
    /// Uniswap SwapRouter02 or PancakeSwap SmartRouter (the same V3 swap structs).
    uint8 internal constant V3_ROUTER = 3;
    /// Venus vToken whose underlying is an ERC-20.
    uint8 internal constant VENUS_MARKET = 4;
    /// Venus vBNB, whose underlying is the native coin.
    uint8 internal constant VENUS_NATIVE_MARKET = 5;
    /// Venus Unitroller (comptroller).
    uint8 internal constant VENUS_COMPTROLLER = 6;
    /// GMX V2 ExchangeRouter.
    uint8 internal constant GMX_EXCHANGE_ROUTER = 7;
    /// GMX V2 Router: takes the ERC-20 approvals the ExchangeRouter spends.
    /// Never called directly; granted together with the ExchangeRouter.
    uint8 internal constant GMX_ROUTER = 8;
    /// The last kind the policy decodes itself; the kinds below go to checkers.
    uint8 internal constant LAST = 8;

    // UniswapChecker
    /// Uniswap Universal Router 2.0 (V3 and V4 swaps).
    uint8 internal constant UNIVERSAL_ROUTER = 16;
    /// Permit2: the spender of Universal Router approvals (granted with it).
    uint8 internal constant PERMIT2 = 17;

    // SwapChecker
    /// Curve Router NG.
    uint8 internal constant CURVE_ROUTER = 18;
    /// Aerodrome or Velodrome router (Solidly-style routes with a factory).
    uint8 internal constant SOLIDLY_ROUTER = 19;
    /// Aerodrome or Velodrome Slipstream SwapRouter (V3 structs with tickSpacing).
    uint8 internal constant SLIPSTREAM_ROUTER = 20;
    /// LFJ Liquidity Book router 2.2.
    uint8 internal constant LFJ_ROUTER = 21;
    /// Spark PSM3 (stablecoin swaps on L2s).
    uint8 internal constant PSM3 = 22;
    /// Tempo's Stablecoin DEX precompile.
    uint8 internal constant TEMPO_DEX = 23;

    // LendingChecker
    /// Morpho Blue.
    uint8 internal constant MORPHO = 24;
    /// An ERC-4626 vault (Spark savings, MetaMorpho).
    uint8 internal constant ERC4626_VAULT = 25;
    /// Euler V2's Ethereum Vault Connector.
    uint8 internal constant EULER_EVC = 26;
    /// An Euler V2 vault: reached through the EVC, the spender of its approvals.
    uint8 internal constant EULER_VAULT = 27;

    // PerpsChecker
    uint8 internal constant GTRADE = 28;
    uint8 internal constant AVANTIS = 29;
    uint8 internal constant OSTIUM = 30;
    uint8 internal constant SYNFUTURES_GATE = 31;
    /// A SynFutures instrument (one per market), granted with the Gate.
    uint8 internal constant SYNFUTURES_INSTRUMENT = 32;
    /// Hyperliquid's CoreWriter on HyperEVM.
    uint8 internal constant CORE_WRITER = 33;
    /// Avantis's and Ostium's trading storage: the spender of their approvals.
    uint8 internal constant AVANTIS_STORAGE = 34;
    uint8 internal constant OSTIUM_STORAGE = 35;

    // StakingChecker
    uint8 internal constant LIDO_STETH = 36;
    /// wstETH and Lido's withdrawal queue, granted with stETH.
    uint8 internal constant LIDO_WSTETH = 37;
    uint8 internal constant LIDO_QUEUE = 38;
    uint8 internal constant ETHERFI_POOL = 39;
    /// weETH, granted with ether.fi's pool.
    uint8 internal constant ETHERFI_WEETH = 40;
    uint8 internal constant STADER = 41;
    uint8 internal constant WBETH = 42;
    /// Rocket Pool's rETH (burn to redeem).
    uint8 internal constant RETH = 43;

    // NftChecker
    uint8 internal constant TREASURE = 44;
    uint8 internal constant ZORA_TIMED_SALE = 45;
    uint8 internal constant ZORA_SWAP = 46;

    // OrderChecker: orders the session key signs (ERC-1271), not calls
    uint8 internal constant POLYMARKET_EXCHANGE = 47;
    uint8 internal constant LIMITLESS_EXCHANGE = 48;
    /// Seaport 1.6: bids the session key signs (OrderChecker).
    uint8 internal constant SEAPORT = 49;
    /// Algebra SwapRouter, V1.9 or Integral (Camelot, QuickSwap); SwapChecker.
    uint8 internal constant ALGEBRA_ROUTER = 50;
    /// WOOFi WooRouterV2 (SwapChecker).
    uint8 internal constant WOOFI_ROUTER = 51;
    /// PancakeSwap Prediction (BTC and ETH rounds, bets in BNB); OrderChecker.
    uint8 internal constant PANCAKE_PREDICTION = 52;
    /// Lista's slisBNB StakeManager, BENQI's sAVAX and Kintsu's sMON (StakingChecker).
    uint8 internal constant LISTA = 53;
    uint8 internal constant SAVAX = 54;
    uint8 internal constant KINTSU = 55;
    /// Mento's router (Monad, Polygon): swapExactTokensForTokens over Mento pools.
    uint8 internal constant MENTO_ROUTER = 56;
    /// Aster's deposit vault (AstherusVault); PerpsChecker. Only deposits
    /// made for a recipient the grant lists.
    uint8 internal constant ASTER_VAULT = 57;
    /// A Tempo Earn vault (not ERC-4626); LendingChecker. Deposit and redeem
    /// for the account itself only.
    uint8 internal constant TEMPO_EARN = 58;
    /// FastLane's shMON on Monad (StakingChecker): native MON deposits.
    uint8 internal constant SHMONAD = 59;
    /// LeverUp's Diamond on Monad (PerpsChecker): USDC-margined perps.
    uint8 internal constant LEVERUP = 60;
    /// Felix's stability pools on HyperEVM (LendingChecker): feUSD deposits.
    uint8 internal constant FELIX_SP = 61;
    /// Uniswap V3's original SwapRouter (with deadlines), as Project X runs
    /// on HyperEVM (SwapChecker).
    uint8 internal constant V3_ROUTER_V1 = 62;
    /// Magma's gMON vault on Monad (StakingChecker).
    uint8 internal constant MAGMA = 63;
    /// Kinetiq's StakingManager on HyperEVM (StakingChecker): HYPE to kHYPE.
    uint8 internal constant KINETIQ = 64;
    /// Upshift's sAUSD vault on Monad (LendingChecker): epoch-queued redemptions.
    uint8 internal constant UPSHIFT = 65;
    /// Kuru on Monad (SwapChecker): its AccountCore custody, and its order books.
    uint8 internal constant KURU_CORE = 66;
    uint8 internal constant KURU_BOOK = 67;
    /// Synthetix Exchange's deposit contract on Ethereum (PerpsChecker).
    uint8 internal constant SYNTHETIX_DEPOSIT = 68;
}

/// Which checker decodes each kind above VenueKind.LAST. The checkers are
/// immutable and sit at one CREATE2 address on every chain, so a table that
/// names them does too.
abstract contract CheckerRegistry {
    address public immutable uniswapChecker;
    address public immutable swapChecker;
    address public immutable lendingChecker;
    address public immutable perpsChecker;
    address public immutable stakingChecker;
    address public immutable nftChecker;
    address public immutable orderChecker;

    constructor(
        address uniswap,
        address swap,
        address lending,
        address perps,
        address staking,
        address nft,
        address order
    ) {
        uniswapChecker = uniswap;
        swapChecker = swap;
        lendingChecker = lending;
        perpsChecker = perps;
        stakingChecker = staking;
        nftChecker = nft;
        orderChecker = order;
    }

    function _checker(uint8 k) internal view returns (address, uint8) {
        if (k >= VenueKind.VENUS_MARKET && k <= VenueKind.VENUS_COMPTROLLER) return (lendingChecker, k);
        if (k == VenueKind.UNIVERSAL_ROUTER) return (uniswapChecker, k);
        if (k == VenueKind.PERMIT2) return (uniswapChecker, VenueKind.UNIVERSAL_ROUTER);
        if (k >= VenueKind.CURVE_ROUTER && k <= VenueKind.TEMPO_DEX) return (swapChecker, k);
        if (
            k == VenueKind.ALGEBRA_ROUTER || k == VenueKind.WOOFI_ROUTER || k == VenueKind.MENTO_ROUTER
                || k == VenueKind.V3_ROUTER_V1 || k == VenueKind.KURU_CORE || k == VenueKind.KURU_BOOK
        ) {
            return (swapChecker, k);
        }
        if (k == VenueKind.MORPHO || k == VenueKind.ERC4626_VAULT || k == VenueKind.EULER_EVC) {
            return (lendingChecker, k);
        }
        if (k == VenueKind.TEMPO_EARN || k == VenueKind.FELIX_SP || k == VenueKind.UPSHIFT) return (lendingChecker, k);
        if (k == VenueKind.EULER_VAULT) return (address(0), VenueKind.EULER_EVC);
        if (k == VenueKind.SYNFUTURES_INSTRUMENT) return (perpsChecker, VenueKind.SYNFUTURES_GATE);
        if (k == VenueKind.AVANTIS_STORAGE) return (address(0), VenueKind.AVANTIS);
        if (k == VenueKind.OSTIUM_STORAGE) return (address(0), VenueKind.OSTIUM);
        if (k >= VenueKind.GTRADE && k <= VenueKind.CORE_WRITER) return (perpsChecker, k);
        if (k == VenueKind.ASTER_VAULT || k == VenueKind.LEVERUP || k == VenueKind.SYNTHETIX_DEPOSIT) {
            return (perpsChecker, k);
        }
        if (k == VenueKind.LIDO_WSTETH || k == VenueKind.LIDO_QUEUE) return (stakingChecker, VenueKind.LIDO_STETH);
        if (k == VenueKind.ETHERFI_WEETH) return (stakingChecker, VenueKind.ETHERFI_POOL);
        if (k >= VenueKind.LIDO_STETH && k <= VenueKind.RETH) return (stakingChecker, k);
        if (k >= VenueKind.LISTA && k <= VenueKind.KINTSU) return (stakingChecker, k);
        if (k == VenueKind.SHMONAD || k == VenueKind.MAGMA || k == VenueKind.KINETIQ) return (stakingChecker, k);
        if (k >= VenueKind.TREASURE && k <= VenueKind.ZORA_SWAP) return (nftChecker, k);
        if (
            k == VenueKind.POLYMARKET_EXCHANGE || k == VenueKind.LIMITLESS_EXCHANGE || k == VenueKind.SEAPORT
                || k == VenueKind.PANCAKE_PREDICTION
        ) {
            return (orderChecker, k);
        }
        return (address(0), VenueKind.NONE);
    }
}

interface IVenueTable {
    /// The venue `target` is on this chain; `underlying` is a Venus market's
    /// ERC-20 (zero otherwise).
    function venue(address target) external view returns (uint8 kind, address underlying);

    /// Whether `token` is on Marvii's asset list for this chain (docs/assets.md).
    /// Tokens the passkey's grant adds are not.
    function isListed(address token) external view returns (bool);

    /// This chain's GMX ExchangeRouter, its Router and its OrderVault (zero if none).
    function gmx() external view returns (address exchangeRouter, address router, address orderVault);

    /// Whether `market` is a GMX market built into this version.
    function isGmxMarket(address market) external view returns (bool);

    /// The decimals of `token` if it is a dollar stablecoin the policy may
    /// value at face value as GMX collateral; 0 otherwise.
    function gmxStableDecimals(address token) external view returns (uint8);

    /// For kinds above VenueKind.LAST: the checker contract that decodes calls
    /// to venues of `kind` (zero for a helper kind that is only a spender), and
    /// the kind whose grant bit covers it (itself, or the venue it serves).
    function checker(uint8 kind) external view returns (address checker, uint8 grantKind);
}

/// The venues and assets built into policy version 1, keyed by chain ID: the
/// testnets in docs/venues-v1.md. Mainnets come in a later version, once their
/// venues are verified on-chain the same way.
///
/// Every address was read on-chain on 22 December 2026: code present, each
/// Aave pool's `getReservesList()`, each router's `WETH9()`, each Venus
/// market's `underlying()`, and each token's symbol and decimals. Nothing here
/// can change: a new venue or chain is a new table and a new policy version.
contract VenueTable is IVenueTable, CheckerRegistry {
    string public constant VERSION = "1.0.0";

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

    uint256 internal constant SEPOLIA = 11155111;
    uint256 internal constant BASE_SEPOLIA = 84532;
    uint256 internal constant ARBITRUM_SEPOLIA = 421614;
    uint256 internal constant OP_SEPOLIA = 11155420;
    uint256 internal constant FUJI = 43113;
    uint256 internal constant BNB_TESTNET = 97;
    uint256 internal constant HYPEREVM_TESTNET = 998;
    uint256 internal constant TEMPO_TESTNET = 42431;

    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address internal constant ZORA_TIMED_SALE = 0x777777722D078c97c6ad07d9f36801e653E356Ae;
    address internal constant ZORA_SWAP = 0x777777EDF27Ac61671e3D5718b10bf6a8802f9f1;
    /// Seaport 1.6, the same address on every chain.
    address internal constant SEAPORT_16 = 0x0000000000000068F116a894984e2DB1123eB395;

    function venue(address t) external view returns (uint8, address) {
        uint256 id = block.chainid;
        if (id == SEPOLIA) {
            if (t == 0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14) return (VenueKind.WRAPPER, address(0));
            if (t == 0x6Ae43d3271ff6888e7Fc43Fd7321a503ff738951) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x3bFA4769FB09eefC5a80d6E87c3B9C650f7Ae48E) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x3A9D48AB9751398BbFa63ad67599Bb04e4BdF98b) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == PERMIT2) return (VenueKind.PERMIT2, address(0));
            // Lido (from its withdrawal queue's STETH() and WSTETH())
            if (t == 0x3e3FE7dBc6B4C189E7128855dD526361c49b40Af) return (VenueKind.LIDO_STETH, address(0));
            if (t == 0xB82381A3fBD3FaFA77B3a7bE693342618240067b) return (VenueKind.LIDO_WSTETH, address(0));
            if (t == 0x1583C7b3f4C3B008720E6BcE5726336b0aB25fdd) return (VenueKind.LIDO_QUEUE, address(0));
            if (t == ZORA_TIMED_SALE) return (VenueKind.ZORA_TIMED_SALE, address(0));
            if (t == ZORA_SWAP) return (VenueKind.ZORA_SWAP, address(0));
            if (t == SEAPORT_16) return (VenueKind.SEAPORT, address(0));
        } else if (id == BASE_SEPOLIA) {
            if (t == 0x4200000000000000000000000000000000000006) return (VenueKind.WRAPPER, address(0));
            if (t == 0x8bAB6d1b75f19e9eD9fCe8b9BD338844fF79aE27) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x94cC0AaC535CCDB3C01d6787D6413C739ae12bc4) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x492E6456D9528771018DeB9E87ef7750EF184104) return (VenueKind.UNIVERSAL_ROUTER, address(0));
            if (t == PERMIT2) return (VenueKind.PERMIT2, address(0));
            if (t == ZORA_TIMED_SALE) return (VenueKind.ZORA_TIMED_SALE, address(0));
            if (t == ZORA_SWAP) return (VenueKind.ZORA_SWAP, address(0));
            if (t == SEAPORT_16) return (VenueKind.SEAPORT, address(0));
        } else if (id == ARBITRUM_SEPOLIA) {
            if (t == 0x980B62Da83eFf3D4576C647993b0c1D7faf17c73) return (VenueKind.WRAPPER, address(0));
            if (t == 0xBfC91D59fdAA134A4ED45f7B584cAf96D7792Eff) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x101F443B4d1b059569D643917553c771E1b9663E) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x3Fb6d5429612588510341eA60AacC282dB264295) return (VenueKind.GMX_EXCHANGE_ROUTER, address(0));
            if (t == 0x72F13a44C8ba16a678CAD549F17bc9e06d2B8bD2) return (VenueKind.GMX_ROUTER, address(0));
            if (t == 0xd659a15812064C79E189fd950A189b15c75d3186) return (VenueKind.GTRADE, address(0));
            // Ostium's trading proxy and its trading storage (from its registry)
            if (t == 0x2A9B9c988393f46a2537B0ff11E98c2C15a95afe) return (VenueKind.OSTIUM, address(0));
            if (t == 0x0b9F5243B29938668c9Cfbd7557A389EC7Ef88b8) return (VenueKind.OSTIUM_STORAGE, address(0));
        } else if (id == OP_SEPOLIA) {
            if (t == 0x4200000000000000000000000000000000000006) return (VenueKind.WRAPPER, address(0));
            if (t == 0xb50201558B00496A145fE76f7424749556E326D8) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x94cC0AaC535CCDB3C01d6787D6413C739ae12bc4) return (VenueKind.V3_ROUTER, address(0));
        } else if (id == FUJI) {
            if (t == 0x1D308089a2D1Ced3f1Ce36B1FcaF815b07217be3) return (VenueKind.WRAPPER, address(0));
            if (t == 0x8B9b2AF4afB389b4a70A474dfD4AdCD4a302bb40) return (VenueKind.AAVE_POOL, address(0));
            if (t == 0x0a458C96Ac0B2a130DA4BdF1aAdD4cb7Be036d11) return (VenueKind.GMX_EXCHANGE_ROUTER, address(0));
            if (t == 0x5e7d61e4C52123ADF651961e4833aCc349b61491) return (VenueKind.GMX_ROUTER, address(0));
            if (t == 0x18556DA13313f3532c54711497A8FedAC273220E) return (VenueKind.LFJ_ROUTER, address(0));
        } else if (id == BNB_TESTNET) {
            if (t == 0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd) return (VenueKind.WRAPPER, address(0));
            if (t == 0x9a489505a00cE272eAa5e07Dba6491314CaE3796) return (VenueKind.V3_ROUTER, address(0));
            if (t == 0x94d1820b2D1c7c7452A163983Dc888CEC546b77D) return (VenueKind.VENUS_COMPTROLLER, address(0));
            if (t == 0x2E7222e51c0f6e98610A1543Aa3836E092CDe62c) return (VenueKind.VENUS_NATIVE_MARKET, address(0));
            // vUSDC, vUSDT, vETH, vBTC
            if (t == 0xD5C4C2e2facBEB59D0216D0595d63FcDc6F9A1a7) {
                return (VenueKind.VENUS_MARKET, 0x16227D60f7a0e586C66B005219dfc887D13C9531);
            }
            if (t == 0xb7526572FFE56AB9D7489838Bf2E18e3323b441A) {
                return (VenueKind.VENUS_MARKET, 0xA11c8D9DC9b66E209Ef60F0C8D969D3CD988782c);
            }
            if (t == 0x162D005F0Fff510E54958Cfc5CF32A3180A84aab) {
                return (VenueKind.VENUS_MARKET, 0x98f7A83361F7Ac8765CcEBAB1425da6b341958a7);
            }
            if (t == 0xb6e9322C49FD75a367Fcb17B0Fcd62C5070EbCBe) {
                return (VenueKind.VENUS_MARKET, 0xA808e341e8e723DC6BA0Bb5204Bafc2330d7B8e4);
            }
        } else if (id == HYPEREVM_TESTNET) {
            if (t == 0x5555555555555555555555555555555555555555) return (VenueKind.WRAPPER, address(0));
            if (t == 0x3333333333333333333333333333333333333333) return (VenueKind.CORE_WRITER, address(0));
        } else if (id == TEMPO_TESTNET) {
            if (t == 0xDEc0000000000000000000000000000000000000) return (VenueKind.TEMPO_DEX, address(0));
            // an Earn vault on pathUSD, open to anyone (share transfer policy 1);
            // deposit and redeem proved by scripts/src/prove-tempo-earn.ts
            if (t == 0xa7DCD23AE79779e80bc5eEee23B224A76e17C7EF) return (VenueKind.TEMPO_EARN, address(0));
        }
        return (VenueKind.NONE, address(0));
    }

    function isListed(address t) external view returns (bool) {
        uint256 id = block.chainid;
        if (id == SEPOLIA) {
            // the chain's WETH, then Aave's faucet tokens: DAI, LINK, USDC, WBTC, WETH (Aave's), USDT, AAVE, EURS, GHO
            return t == 0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14 || t == 0xFF34B3d4Aee8ddCd6F9AFFFB6Fe49bD371b8a357
                || t == 0xf8Fb3713D459D7C1018BD0A49D19b4C44290EBE5 || t == 0x94a9D9AC8a22534E3FaCa9F4e7F2E2cf85d5E4C8
                || t == 0x29f2D40B0605204364af54EC677bD022dA425d03 || t == 0xC558DBdd856501FCd9aaF1E62eae57A9F0629a3c
                || t == 0xaA8E23Fb1079EA71e0a56F48a2aA51851D8433D0 || t == 0x88541670E55cC00bEEFD87eB59EDd1b7C511AC9a
                || t == 0x6d906e526a4e2Ca02097BA9d0caA3c382F52278E || t == 0xc4bF5CbDaBE595361438F8c6a187bDc330539c60;
        } else if (id == BASE_SEPOLIA) {
            // USDC, USDT, WBTC, WETH, cbETH, LINK
            return t == 0xba50Cd2A20f6DA35D788639E581bca8d0B5d4D5f || t == 0x0a215D8ba66387DCA84B284D18c3B4ec3de6E54a
                || t == 0x54114591963CF60EF3aA63bEfD6eC263D98145a4 || t == 0x4200000000000000000000000000000000000006
                || t == 0xD171b9694f7A2597Ed006D41f7509aaD4B485c4B || t == 0x810D46F9a9027E28F9B01F75E2bdde839dA61115;
        } else if (id == ARBITRUM_SEPOLIA) {
            // the chain's WETH, USDC, WETH (Aave's), GMX's USDC.SG
            return t == 0x980B62Da83eFf3D4576C647993b0c1D7faf17c73 || t == 0x75faf114eafb1BDbe2F0316DF893fd58CE46AA4d
                || t == 0x1dF462e2712496373A347f8ad10802a5E95f053D || t == 0x3253a335E7bFfB4790Aa4C25C4250d206E9b9773;
        } else if (id == OP_SEPOLIA) {
            // USDC, WETH
            return t == 0x5fd84259d66Cd46123540766Be93DFE6D43130D7 || t == 0x4200000000000000000000000000000000000006;
        } else if (id == FUJI) {
            // the chain's WAVAX, then USDC, EURC, WAVAX (Aave's), USDX, GMX's USDC
            return t == 0x1D308089a2D1Ced3f1Ce36B1FcaF815b07217be3 || t == 0x5425890298aed601595a70AB815c96711a31Bc65
                || t == 0x5E44db7996c682E92a960b65AC713a54AD815c6B || t == 0xd00ae08403B9bbb9124bB305C09058E32C39A48c
                || t == 0x22913D4E21D44EF7662B118A6540450e25fE09a9 || t == 0x3eBDeaA0DB3FfDe96E7a0DBBAFEC961FC50F725F;
        } else if (id == BNB_TESTNET) {
            // WBNB, then Venus's USDC, USDT, ETH, BTCB
            return t == 0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd || t == 0x16227D60f7a0e586C66B005219dfc887D13C9531
                || t == 0xA11c8D9DC9b66E209Ef60F0C8D969D3CD988782c || t == 0x98f7A83361F7Ac8765CcEBAB1425da6b341958a7
                || t == 0xA808e341e8e723DC6BA0Bb5204Bafc2330d7B8e4;
        } else if (id == HYPEREVM_TESTNET) {
            return t == 0x5555555555555555555555555555555555555555;
        } else if (id == TEMPO_TESTNET) {
            // pathUSD, OUSD (same addresses as mainnet; symbol() read on-chain)
            return t == 0x20C0000000000000000000000000000000000000 || t == 0x20c0000000000000000000006a37DA5C996874BE;
        }
        return false;
    }

    // GMX V2: Arbitrum Sepolia runs v2.2.1, Fuji the current version; the
    // calls the policy allows have the same ABI on both (docs/venues-v1.md).
    // Addresses from @gmx-io/sdk 3.4.1, checked on-chain: each ExchangeRouter's
    // router() and dataStore(), each market in its Reader's getMarkets() with
    // the stablecoin as short token, each stablecoin's symbol and decimals.

    function gmx() external view returns (address, address, address) {
        uint256 id = block.chainid;
        if (id == ARBITRUM_SEPOLIA) {
            return (
                0x3Fb6d5429612588510341eA60AacC282dB264295,
                0x72F13a44C8ba16a678CAD549F17bc9e06d2B8bD2,
                0x1b8AC606de71686fd2a1AEDEcb6E0EFba28909a2
            );
        }
        if (id == FUJI) {
            return (
                0x0a458C96Ac0B2a130DA4BdF1aAdD4cb7Be036d11,
                0x5e7d61e4C52123ADF651961e4833aCc349b61491,
                0x25D23e8E655727F2687CC808BB9589525A6F599B
            );
        }
        return (address(0), address(0), address(0));
    }

    function isGmxMarket(address m) external view returns (bool) {
        uint256 id = block.chainid;
        // ETH/USD [WETH-USDC.SG], BTC/USD [BTC-USDC.SG]. The SDK also lists
        // [WETH-USDC] and [BTC-USDC], but the DataStore doesn't have them.
        if (id == ARBITRUM_SEPOLIA) {
            return m == 0xb6fC4C9eB02C35A134044526C62bb15014Ac0Bcc || m == 0x3A83246bDDD60c4e71c91c10D9A66Fd64399bBCf;
        }
        // AVAX/USD [WAVAX-USDC], ETH/USD [ETH-USDC], BTC/USD [WBTC-USDC]
        if (id == FUJI) {
            return m == 0xD996ff47A1F763E1e55415BC4437c59292D1F415 || m == 0xbf338a6C595f06B7Cfff2FA8c958d49201466374
                || m == 0x79E6e0E454dE82fA98c02dB012a2A69103630B07;
        }
        return false;
    }

    function gmxStableDecimals(address t) external view returns (uint8) {
        uint256 id = block.chainid;
        if (id == ARBITRUM_SEPOLIA && t == 0x3253a335E7bFfB4790Aa4C25C4250d206E9b9773) return 6; // USDC.SG
        if (id == FUJI && t == 0x3eBDeaA0DB3FfDe96E7a0DBBAFEC961FC50F725F) return 6; // USDC
        return 0;
    }
}
