// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {CheckerBase} from "./CheckerBase.sol";
import {VenueKind} from "../VenueTable.sol";

interface IMorpho {
    struct MarketParams {
        address loanToken;
        address collateralToken;
        address oracle;
        address irm;
        uint256 lltv;
    }
}

/// Lending venues (docs/venues-v1.md, docs/venues-evm.md section 7): Venus
/// and its Compound forks (BENQI), Morpho Blue, ERC-4626 vaults (Spark
/// savings), Tempo Earn vaults and Euler V2 through its EVC.
///
/// Rules as decided for v1: supply and repay are silent; borrowing counts
/// toward the grant's daily borrow cap and is for listed assets only; turning
/// collateral on is silent, turning it off (leaving a market) needs the
/// passkey; every onBehalf, receiver and owner argument is the account.
///
/// Morpho markets and Euler vaults are lists per chain: a market with a bad
/// oracle could lend the account's supply against worthless collateral, so
/// only markets Marvii has chosen are allowed. Morpho markets chosen 28
/// December 2026 (docs/venues-evm.md); Euler vaults none yet.
contract LendingChecker is CheckerBase {
    string public constant VERSION = "1.0.0";

    function check(
        uint256 index,
        address account,
        address target,
        uint8 kind,
        uint256 value,
        bytes calldata data,
        Perps calldata
    ) external view returns (Effects memory) {
        account;
        if (kind == VenueKind.VENUS_MARKET || kind == VenueKind.VENUS_NATIVE_MARKET) {
            return _compound(index, target, kind == VenueKind.VENUS_NATIVE_MARKET, value, data);
        }
        if (kind == VenueKind.VENUS_COMPTROLLER && value == 0) return _comptroller(index, target, data);
        if (value != 0) _deny(index, target, data);
        if (kind == VenueKind.MORPHO) return _morpho(index, account, target, data);
        if (kind == VenueKind.ERC4626_VAULT) return _vault(index, account, target, data);
        if (kind == VenueKind.EULER_EVC) return _evc(index, account, target, data);
        if (kind == VenueKind.TEMPO_EARN) return _earn(index, account, target, data);
        if (kind == VenueKind.FELIX_SP) return _felix(index, target, value, data);
        if (kind == VenueKind.UPSHIFT && block.chainid == MONAD && target == UPSHIFT_SAUSD && value == 0) {
            return _upshift(index, account, target, data);
        }
        _deny(index, target, data);
    }

    // --- Morpho Blue
    //
    // Amounts are in assets, never shares, so the policy knows what moves.
    // Callback data must be empty: Morpho would call the account back.

    function _morpho(uint256 index, address account, address morpho, bytes calldata data)
        private
        view
        returns (Effects memory)
    {
        bytes4 sel = _sel(data);
        if (sel == 0xa99aad89) return _morphoSupply(index, account, morpho, data[4:], false);
        if (sel == 0x20b76e81) return _morphoSupply(index, account, morpho, data[4:], true);
        if (sel == 0x5c2bea49) return _morphoTake(index, account, data[4:], false);
        if (sel == 0x50d8cd4b) return _morphoTake(index, account, data[4:], true);
        if (sel == 0x238d6579) {
            // supplyCollateral(market, assets, onBehalf, data)
            (IMorpho.MarketParams memory m, uint256 assets, address onBehalf, bytes memory cb) =
                abi.decode(data[4:], (IMorpho.MarketParams, uint256, address, bytes));
            _morphoCommon(index, account, m, onBehalf, account, 0, cb);
            return _spend(morpho, m.collateralToken, assets, true);
        }
        if (sel == 0x8720316d) {
            // withdrawCollateral(market, assets, onBehalf, receiver)
            (IMorpho.MarketParams memory m,, address onBehalf, address receiver) =
                abi.decode(data[4:], (IMorpho.MarketParams, uint256, address, address));
            _morphoCommon(index, account, m, onBehalf, receiver, 0, "");
            return _touch(m.collateralToken);
        }
        // Refused: setAuthorization, setAuthorizationWithSig, flashLoan,
        // liquidate, createMarket and the owner functions.
        _deny(index, morpho, data);
    }

    /// supply or repay(market, assets, shares, onBehalf, data)
    function _morphoSupply(uint256 index, address account, address morpho, bytes calldata args, bool isRepay)
        private
        view
        returns (Effects memory)
    {
        (IMorpho.MarketParams memory m, uint256 assets, uint256 shares, address onBehalf, bytes memory cb) =
            abi.decode(args, (IMorpho.MarketParams, uint256, uint256, address, bytes));
        _morphoCommon(index, account, m, onBehalf, account, shares, cb);
        return isRepay ? _repay(morpho, m.loanToken, assets, true) : _spend(morpho, m.loanToken, assets, true);
    }

    /// withdraw or borrow(market, assets, shares, onBehalf, receiver). A
    /// withdrawal may be in shares: it pays the account either way.
    function _morphoTake(uint256 index, address account, bytes calldata args, bool isBorrow)
        private
        view
        returns (Effects memory)
    {
        (IMorpho.MarketParams memory m, uint256 assets, uint256 shares, address onBehalf, address receiver) =
            abi.decode(args, (IMorpho.MarketParams, uint256, uint256, address, address));
        _morphoCommon(index, account, m, onBehalf, receiver, isBorrow ? shares : 0, "");
        return isBorrow ? _borrow(m.loanToken, assets) : _touch(m.loanToken);
    }

    function _morphoCommon(
        uint256 index,
        address account,
        IMorpho.MarketParams memory m,
        address onBehalf,
        address receiver,
        uint256 shares,
        bytes memory cb
    ) private view {
        if (onBehalf != account || receiver != account) revert WrongRecipient(index);
        if (shares != 0 || cb.length != 0) revert CallNotAllowed(index, address(0), 0);
        bytes32 id = keccak256(abi.encode(m));
        if (!isMorphoMarket(id)) revert NotListed(index, address(uint160(uint256(id))));
    }

    /// Morpho Blue markets built into this version, by market ID and chain
    /// (docs/venues-evm.md, Morpho Blue): both tokens on our list, over $1M
    /// supplied, LLTV at most 86%, Morpho's Chainlink oracle reading Chainlink
    /// feeds (or the token's own exchange rate); parameters, rate model and
    /// feeds checked on-chain 28 December 2026.
    function isMorphoMarket(bytes32 m) public view returns (bool) {
        uint256 id = block.chainid;
        if (id == ETHEREUM) {
            if (m == 0x64d65c9a2d91c36d56fbc42d69e979335320169b3df63bf92789e2c8883fcc64) return true; // cbBTC/USDC, LLTV 86%
            if (m == 0x85252bb8485c99bba46fe149c7dd2aad83672640f53c630890673cf1848ba16e) return true; // weETH/USDC, LLTV 86%
            if (m == 0x7e585a933ffe8443c371b4f8cfeb4430f5f6a14c2f32a898c26662c67a1cb8b8) return true; // wstETH/USDC, LLTV 86%
            if (m == 0x94b823e6bd8ea533b4e33fbc307faea0b307301bc48763acc4d4aa4def7636cd) return true; // WETH/USDC, LLTV 86%
            if (m == 0xa1f52bbd8060469414c848a6570f418bd0b1271a2f291456ff3a834ff692da9f) return true; // wstETH/WBTC, LLTV 86%
            if (m == 0x0a15460ad263c2186fe0b5df20a8cf71d55f3cfa06de15edcf6138f6b8edd8bf) return true; // rETH/USDC, LLTV 86%
            if (m == 0x45671fb8d5dea1c4fbca0b8548ad742f6643300eeb8dbd34ad64a658b2b05bca) return true; // cbBTC/USDT, LLTV 86%
            if (m == 0x6a57d77b9a173c5ed10d432e7009dd1ee9a97fac62a7bc970b4bd715e2fff5c8) return true; // wstETH/USDT, LLTV 86%
            if (m == 0xa6a4c1f15490a1ff39d9de3a366b408dd5647a436d8b179726d3e0562aff1292) return true; // weETH/USDT, LLTV 86%
        } else if (id == BASE) {
            if (m == 0x9103c3b4e834476c9a62ea009ba2c884ee42e94e6e314a26f04d312434191836) return true; // cbBTC/USDC, LLTV 86%
            if (m == 0x8793cf302b8ffd655ab97bd1c695dbd967807e8367a65cb2f4edaf1380ba1bda) return true; // WETH/USDC, LLTV 86%
            if (m == 0x13c42741a359ac4a8aa8287d2be109dcf28344484f91185f9a79bd5a805a55ae) return true; // wstETH/USDC, LLTV 86%
        } else if (id == ARBITRUM) {
            if (m == 0xe6392ff19d10454b099d692b58c361ef93e31af34ed1ef78232e07c78fe99169) return true; // WBTC/USDC, LLTV 86%
        }
        return false;
    }

    // --- ERC-4626 vaults

    function _vault(uint256 index, address account, address vault, bytes calldata data)
        private
        view
        returns (Effects memory)
    {
        address asset = vaultAsset(vault);
        if (asset == address(0)) revert NotListed(index, vault);
        bytes4 sel = _sel(data);
        if (sel == 0x6e553f65 && data.length == 68) {
            (uint256 assets, address receiver) = abi.decode(data[4:], (uint256, address));
            if (receiver != account) revert WrongRecipient(index);
            return _spend(vault, asset, assets, true);
        }
        if ((sel == 0xb460af94 || sel == 0xba087652) && data.length == 100) {
            // withdraw(assets, receiver, owner) or redeem(shares, receiver, owner)
            (, address receiver, address owner) = abi.decode(data[4:], (uint256, address, address));
            if (receiver != account || owner != account) revert WrongRecipient(index);
            return _touch(asset);
        }
        // mint(shares) is refused: what it takes depends on the share price.
        _deny(index, vault, data);
    }

    /// The asset of each ERC-4626 vault built into this version (asset() read on-chain).
    function vaultAsset(address v) public view returns (address) {
        uint256 id = block.chainid;
        if (id == ETHEREUM) {
            if (v == 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD) return 0xdC035D45d973E3EC169d2276DDab16f1e407384F; // sUSDS: USDS
            if (v == 0xBc65ad17c5C0a2A4D159fa5a503f4992c7B545FE) return 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48; // sUSDC: USDC
            // Panoptic's ETH/USDC 5 bps pool (@panoptic-eng/sdk deployments,
            // its default "pool"): the collateral trackers, plain ERC-4626
            // deposit and redeem, tested on a fork
            if (v == 0x3E24E4Ab1e097F35C910eb9242a8C1530ee9C482) return 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48; // USDC
            if (v == 0xE1e01ac7E6b2671b82Aea4Db812a5c444523a039) return 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2; // WETH
            // Morpho curated vaults (docs/venues-evm.md, Morpho vaults): asset
            // on our list, over $5M, risky settings behind 3 days or abdicated,
            // no gates; the three largest per token, checked on-chain 28 Dec 2026
            if (v == 0xbeef088055857739C12CD3765F20b7679Def0f51) return 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48; // Steakhouse Prime USDC (V2)
            if (v == 0x8c106EEDAd96553e64287A5A6839c3Cc78afA3D0) return 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48; // Gauntlet USDC Prime (V2)
            if (v == 0xBEEF01735c132Ada46AA9aA4c54623cAA92A64CB) return 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48; // Steakhouse USDC
            if (v == 0xbEef047a543E45807105E51A8BBEFCc5950fcfBa) return 0xdAC17F958D2ee523a2206206994597C13D831ec7; // Steakhouse USDT
            if (v == 0xbeef003C68896c7D2c3c60d363e8d71a49Ab2bf9) return 0xdAC17F958D2ee523a2206206994597C13D831ec7; // Steakhouse Prime USDT (V2)
            if (v == 0xb0c424116172B55CbB6dD3136F5989F7959e5B91) return 0xdAC17F958D2ee523a2206206994597C13D831ec7; // Spark Blue Chip USDT (V2)
            if (v == 0xbeef0046fcab1dE47E41fB75BB3dC4Dfc94108E3) return 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2; // Steakhouse Prime ETH (V2)
            if (v == 0x5dbf760b4fd0cDdDe0366b33aEb338b2A6d77725) return 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2; // KPK ETH Yield (V2)
            if (v == 0x43fCd85E8D9D003D515f886891B7C742AC9f92da) return 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2; // Gauntlet WETH Prime (V2)
        } else if (id == BASE) {
            if (v == 0x3128a0F7f0ea68E7B7c9B00AFa7E41045828e858) return 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913; // sUSDC
            // Morpho curated vaults (docs/venues-evm.md, Morpho vaults): asset
            // on our list, over $5M, risky settings behind 3 days or abdicated,
            // no gates; the three largest per token, checked on-chain 28 Dec 2026
            if (v == 0xbeeff2490FEffa212faC2f6553682C219E6a8845) return 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913; // Steakhouse High Yield USDC Edition (V2)
            if (v == 0xbeef0e0834849aCC03f0089F01f4F1Eeb06873C9) return 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913; // Steakhouse Prime USDC (V2)
            if (v == 0xeE8F4eC5672F09119b96Ab6fB59C27E1b7e44b61) return 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913; // Gauntlet USDC Prime
        } else if (id == ARBITRUM) {
            if (v == 0x940098b108fB7D0a7E374f6eDED7760787464609) return 0xaf88d065e77c8cC2239327C5EDb3A432268e5831; // sUSDC
        } else if (id == OPTIMISM) {
            if (v == 0xCF9326e24EBfFBEF22ce1050007A43A3c0B6DB55) return 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85; // sUSDC
        } else if (id == MONAD) {
            // Curvance's DeFi Bluechip WMON markets (docs.curvance.com): plain
            // ERC-4626 deposit and redeem, tested on a fork
            if (v == 0x6E182EB501800C555bd5E662E6D350D627F504D8) return 0x00000000eFE302BEAA2b3e6e1b18d08D69a9012a; // cAUSD: AUSD
            if (v == 0xE01d426B589c7834a5F6B20D7e992A705d3c22ED) return 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A; // cWMON: WMON
            if (v == 0x8EE9FC28B8Da872c38A496e9dDB9700bb7261774) return 0x754704Bc059F8C67012fEd69BC8A327a5aafb603; // cUSDC: USDC
            // Morpho curated vaults (docs/venues-evm.md, Morpho vaults): asset
            // on our list, over $5M, risky settings behind 3 days or abdicated,
            // no gates; the three largest per token, checked on-chain 28 Dec 2026
            if (v == 0x80017bF0f793EBbE9679Cd61ff0e395B62CAbB59) return 0x754704Bc059F8C67012fEd69BC8A327a5aafb603; // August USDC (V2)
            if (v == 0xdE16452C1f8CC209D8E9b104b7F240D9A251768B) return 0x754704Bc059F8C67012fEd69BC8A327a5aafb603; // August USPC (V2)
        } else if (id == TEMPO) {
            // Morpho Vault V2 "Sentora OUSD Main", the vault behind Tempo's OUSD
            // Earn vault (its engine's vault()); no gates set, so any account
            // may deposit and hold its shares
            if (v == 0x0D136e26B4D9e4836fc5cb202baeb49Cb6f5df48) return 0x20c0000000000000000000006a37DA5C996874BE; // OUSD
        }
        return address(0);
    }

    // --- Tempo Earn vaults
    //
    // Tempo's own interface, not ERC-4626 (docs/tempo.md). Proved on Moderato
    // by scripts/src/prove-tempo-earn.ts: deposit pulls exactly `assets`;
    // redeem pulls exactly `earnShares` of the share token, which must be
    // approved to the vault first; the vault accepts any receiver, so it is
    // checked here. withdrawExact is refused: the shares it takes vary.

    function _earn(uint256 index, address account, address vault, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        (address asset, address share) = earnVault(vault);
        if (asset == address(0)) revert NotListed(index, vault);
        bytes4 sel = _sel(data);
        if ((sel == 0xbc157ac1 || sel == 0xd8780161) && data.length == 100) {
            // deposit(assets, receiver, minEarnShares) or redeem(earnShares, receiver, minAssets)
            (uint256 amount, address receiver) = abi.decode(data[4:], (uint256, address));
            if (receiver != account) revert WrongRecipient(index);
            if (sel == 0xbc157ac1) return _spend(vault, asset, amount, true);
            e = _touch2(share, asset);
            e.pulls = new Pull[](1);
            e.pulls[0] = Pull(vault, share, amount, true);
            return e;
        }
        _deny(index, vault, data);
    }

    /// The asset and share token of each Earn vault built into this version
    /// (asset() and earnShare() read on-chain).
    // --- Felix stability pools (HyperEVM)
    //
    // Liquity V2's code behind upgradeable proxies (addresses from
    // usefelix.xyz, checked against its collateral registry). The pool takes
    // feUSD with feUSD's sendToPool, not an allowance, so a deposit has no
    // pull: it is metered as spending feUSD. Withdrawals and collateral gains
    // go to the caller. Borrowing (troves) is not allowed.

    address internal constant FEUSD = 0x02c6a2fA58cC01A18B8D9E00eA48d65E4dF26c70;

    function _felix(uint256 index, address pool, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        address coll = felixPool(pool);
        if (coll == address(0)) revert NotListed(index, pool);
        bytes4 sel = _sel(data);
        if (value != 0) revert CallNotAllowed(index, pool, sel);
        e = _touch2(FEUSD, coll);
        if (sel == 0xaeb4b970 && data.length == 68) {
            // provideToSP(amount, doClaim)
            uint256 amount = abi.decode(data[4:36], (uint256));
            e.meters = new Meter[](1);
            e.meters[0] = Meter(SPEND, FEUSD, amount);
            return e;
        }
        // withdrawFromSP(amount, doClaim), claimAllCollGains()
        if ((sel == 0xcfddf5f5 && data.length == 68) || (sel == 0x9288902d && data.length == 4)) return e;
        revert CallNotAllowed(index, pool, sel);
    }

    // --- Upshift sAUSD (Monad)
    //
    // From Upshift's vault interface (docs.upshift.finance/contracts/vault-interface);
    // each selector matched in the live implementation 0xfd2f…e267, which has no
    // verified source. Withdrawals don't use ERC-4626 redeem: requestRedeem
    // burns the shares now and claim(year, month, day, receiver) pays AUSD once
    // that UTC day has come; instantRedeem pays at once, less a fee.

    address internal constant UPSHIFT_SAUSD = 0xD793c04B87386A6bb84ee61D98e0065FdE7fdA5E;
    address internal constant AUSD = 0x00000000eFE302BEAA2b3e6e1b18d08D69a9012a;

    function _upshift(uint256 index, address account, address vault, bytes calldata data)
        private
        pure
        returns (Effects memory e)
    {
        bytes4 sel = _sel(data);
        if (sel == 0x6e553f65 && data.length == 68) {
            // deposit(assets, receiver)
            (uint256 assets, address receiver) = abi.decode(data[4:], (uint256, address));
            if (receiver != account) revert WrongRecipient(index);
            return _also(_spend(vault, AUSD, assets, true), vault);
        }
        if ((sel == 0x7d41c86e || sel == 0x77a84317) && data.length == 100) {
            // requestRedeem(shares, receiver, holder), instantRedeem(shares, receiver, holder)
            (uint256 shares, address receiver, address holder) = abi.decode(data[4:], (uint256, address, address));
            if (receiver != account || holder != account) revert WrongRecipient(index);
            e = _touch2(vault, AUSD);
            e.meters = new Meter[](1);
            e.meters[0] = Meter(SPEND, vault, shares);
            return e;
        }
        if (sel == 0xb3c9e83d && data.length == 132) {
            // claim(year, month, day, receiver)
            if (abi.decode(data[100:132], (address)) != account) revert WrongRecipient(index);
            return _touch(AUSD);
        }
        revert CallNotAllowed(index, vault, sel);
    }

    /// Each Felix stability pool and the collateral its gains are paid in.
    function felixPool(address p) public view returns (address coll) {
        if (block.chainid != HYPEREVM) return address(0);
        if (p == 0x576c9c501473e01aE23748de28415a74425eFD6b) return 0x5555555555555555555555555555555555555555; // WHYPE
        if (p == 0xabF0369530205aE56dD4C49629474C65d1168924) return 0xEfBd9Cfe88235F0E648aEfb52c8E8dc152A9Ad6F; // feUBTC
        if (p == 0x56a346E0730cb209A93964C41CD36098030779ab) return 0xfD739d4e423301CE9385c1fb8850539D657C296D; // kHYPE
        if (p == 0xADfBa621a75bEceD7Dd1727B2067047b7EeedC8b) return 0x94e8396e0869c9F2200760aF0621aFd240E1CF38; // wstHYPE
    }

    function earnVault(address v) public view returns (address asset, address share) {
        uint256 id = block.chainid;
        if (id == TEMPO && v == 0x770c011b436dE8f56a8667cC337aD98aae3ccBE7) {
            // OUSD vault: OUSD, senOUSDmainE
            return (0x20c0000000000000000000006a37DA5C996874BE, 0x20c000000000000000000000FdC779bB824B4907);
        }
        if (id == TEMPO_TESTNET && v == 0xa7DCD23AE79779e80bc5eEee23B224A76e17C7EF) {
            // pathUSD, tSAVEE
            return (0x20C0000000000000000000000000000000000000, 0x20C000000000000000000000F04907b5E12D93F1);
        }
    }

    // --- Euler V2 (EVC)
    //
    // Every item acts for the account itself (no sub-accounts) on a listed
    // vault, or turns collateral or a controller on through the EVC.
    // Operators, permits and turning collateral off are refused.

    struct BatchItem {
        address targetContract;
        address onBehalfOfAccount;
        uint256 value;
        bytes data;
    }

    function _evc(uint256 index, address account, address evc, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        bytes4 sel = _sel(data);
        if (sel == 0xc16ae7a4) {
            BatchItem[] memory items = abi.decode(data[4:], (BatchItem[]));
            if (items.length == 0 || items.length > 4) _deny(index, evc, data);
            e = _empty();
            for (uint256 i; i < items.length; ++i) {
                e = _merge(e, _evcItem(index, account, evc, items[i]));
            }
        } else if (sel == 0x1f8b5215) {
            (address target, address onBehalf, uint256 value, bytes memory inner) =
                abi.decode(data[4:], (address, address, uint256, bytes));
            e = _evcItem(index, account, evc, BatchItem(target, onBehalf, value, inner));
        } else if (sel == 0xd44fee5a || sel == 0xc368516c) {
            (address who, address vault) = abi.decode(data[4:], (address, address));
            if (who != account) revert WrongRecipient(index);
            if (eulerVaultAsset(vault) == address(0)) revert NotListed(index, vault);
            e = _empty();
        } else {
            _deny(index, evc, data);
        }
    }

    function _evcItem(uint256 index, address account, address evc, BatchItem memory it)
        private
        view
        returns (Effects memory)
    {
        if (it.value != 0 || it.data.length < 4) revert CallNotAllowed(index, it.targetContract, 0);
        bytes4 sel = bytes4(it.data);
        bytes memory args = new bytes(it.data.length - 4);
        for (uint256 i; i < args.length; ++i) {
            args[i] = it.data[i + 4];
        }
        if (it.targetContract == evc) {
            // The EVC calling itself: only turning collateral or a controller on.
            if ((sel != 0xd44fee5a && sel != 0xc368516c) || it.data.length != 68) {
                revert CallNotAllowed(index, evc, sel);
            }
            (address who, address v) = abi.decode(args, (address, address));
            if (who != account) revert WrongRecipient(index);
            if (eulerVaultAsset(v) == address(0)) revert NotListed(index, v);
            return _empty();
        }
        address vault = it.targetContract;
        address asset = eulerVaultAsset(vault);
        if (asset == address(0)) revert NotListed(index, vault);
        if (it.onBehalfOfAccount != account) revert WrongRecipient(index);
        if (sel == 0x6e553f65 && it.data.length == 68) {
            (uint256 assets, address receiver) = abi.decode(args, (uint256, address));
            if (receiver != account) revert WrongRecipient(index);
            return _spend(vault, asset, assets, true);
        }
        if ((sel == 0xb460af94 || sel == 0xba087652) && it.data.length == 100) {
            (, address receiver, address owner) = abi.decode(args, (uint256, address, address));
            if (receiver != account || owner != account) revert WrongRecipient(index);
            return _touch(asset);
        }
        if (sel == 0x4b3fd148 && it.data.length == 68) {
            (uint256 assets, address receiver) = abi.decode(args, (uint256, address));
            if (receiver != account) revert WrongRecipient(index);
            return _borrow(asset, assets);
        }
        if (sel == 0xacb70815 && it.data.length == 68) {
            (uint256 assets, address receiver) = abi.decode(args, (uint256, address));
            if (receiver != account) revert WrongRecipient(index);
            return _repay(vault, asset, assets, assets != type(uint256).max);
        }
        revert CallNotAllowed(index, vault, sel);
    }

    /// The asset of each Euler V2 vault built into this version. None yet:
    /// the owner chooses them.
    function eulerVaultAsset(address v) public pure returns (address) {
        v;
        return address(0);
    }

    function _merge(Effects memory a, Effects memory b) private pure returns (Effects memory c) {
        c.tokens = new address[](a.tokens.length + b.tokens.length);
        c.listed = new address[](a.listed.length + b.listed.length);
        c.pulls = new Pull[](a.pulls.length + b.pulls.length);
        c.meters = new Meter[](a.meters.length + b.meters.length);
        for (uint256 i; i < a.tokens.length; ++i) c.tokens[i] = a.tokens[i];
        for (uint256 i; i < b.tokens.length; ++i) c.tokens[a.tokens.length + i] = b.tokens[i];
        for (uint256 i; i < a.listed.length; ++i) c.listed[i] = a.listed[i];
        for (uint256 i; i < b.listed.length; ++i) c.listed[a.listed.length + i] = b.listed[i];
        for (uint256 i; i < a.pulls.length; ++i) c.pulls[i] = a.pulls[i];
        for (uint256 i; i < b.pulls.length; ++i) c.pulls[a.pulls.length + i] = b.pulls[i];
        for (uint256 i; i < a.meters.length; ++i) c.meters[i] = a.meters[i];
        for (uint256 i; i < b.meters.length; ++i) c.meters[a.meters.length + i] = b.meters[i];
    }

    // --- Venus / Compound forks

    function _compound(uint256 index, address market, bool native, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory)
    {
        bytes4 sel = _sel(data);
        if (native && data.length == 4) {
            // vBNB takes the native coin with the call.
            if (sel == bytes4(keccak256("mint()"))) return _spendNative(value);
            if (sel == bytes4(keccak256("repayBorrow()"))) return _empty();
        }
        if (value != 0 || data.length != 36) _deny(index, market, data);
        uint256 amount = uint256(bytes32(data[4:36]));
        address underlying = native ? NATIVE : compoundUnderlying(market);
        if (!native && underlying == address(0)) revert NotListed(index, market);
        if (sel == bytes4(keccak256("mint(uint256)")) && !native) {
            return _spend(market, underlying, amount, true);
        }
        if (sel == bytes4(keccak256("redeem(uint256)")) || sel == bytes4(keccak256("redeemUnderlying(uint256)"))) {
            // The market pays the caller.
            return _empty();
        }
        if (sel == bytes4(keccak256("repayBorrow(uint256)")) && !native) {
            // type(uint256).max repays the whole debt, whatever it is by then.
            return _repay(market, underlying, amount, amount != type(uint256).max);
        }
        if (sel == bytes4(keccak256("borrow(uint256)"))) {
            if (!native) return _borrow(underlying, amount);
            // The native coin can't be on the asset list, so it is only granted.
            Effects memory e = _touch(NATIVE);
            e.meters = new Meter[](1);
            e.meters[0] = Meter(BORROW, NATIVE, amount);
            return e;
        }
        _deny(index, market, data);
    }

    function _comptroller(uint256 index, address comptroller, bytes calldata data)
        private
        view
        returns (Effects memory)
    {
        if (_sel(data) != bytes4(keccak256("enterMarkets(address[])"))) _deny(index, comptroller, data);
        address[] memory markets = abi.decode(data[4:], (address[]));
        for (uint256 i; i < markets.length; ++i) {
            if (!isCompoundMarket(comptroller, markets[i])) revert NotListed(index, markets[i]);
        }
        return _empty();
    }

    /// The ERC-20 a Compound-fork market lends (zero if not one of ours or native).
    function compoundUnderlying(address m) public view returns (address) {
        uint256 id = block.chainid;
        if (id == BNB_TESTNET) {
            // Venus core pool: vUSDC, vUSDT, vETH, vBTC (underlying() read on-chain)
            if (m == 0xD5C4C2e2facBEB59D0216D0595d63FcDc6F9A1a7) return 0x16227D60f7a0e586C66B005219dfc887D13C9531;
            if (m == 0xb7526572FFE56AB9D7489838Bf2E18e3323b441A) return 0xA11c8D9DC9b66E209Ef60F0C8D969D3CD988782c;
            if (m == 0x162D005F0Fff510E54958Cfc5CF32A3180A84aab) return 0x98f7A83361F7Ac8765CcEBAB1425da6b341958a7;
            if (m == 0xb6e9322C49FD75a367Fcb17B0Fcd62C5070EbCBe) return 0xA808e341e8e723DC6BA0Bb5204Bafc2330d7B8e4;
        } else if (id == BNB) {
            // Venus core pool, the markets whose asset is on docs/assets.md
            // (getAllMarkets() and underlying() read on-chain 24 December 2026)
            if (m == 0xecA88125a5ADbe82614ffC12D0DB554E2e2867C8) return 0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d; // vUSDC
            if (m == 0xfD5840Cd36d94D7229439859C0112a4185BC0255) return 0x55d398326f99059fF775485246999027B3197955; // vUSDT
            if (m == 0x882C173bC7Ff3b7786CA16dfeD3DFFfb9Ee7847B) return 0x7130d2A12B9BCbFAe4f2634d864A1Ee1Ce3Ead9c; // vBTC
            if (m == 0xf508fCD89b8bd15579dc79A6827cB4686A3592c8) return 0x2170Ed0880ac9A755fd29B2688956BD959F933F8; // vETH
            if (m == 0x6CFdEc747f37DAf3b87a35a1D9c8AD3063A1A8A0) return 0xa2E3356610840701BDf5611a53974510Ae27E2e1; // vWBETH
            if (m == 0x89c910Eb8c90df818b4649b508Ba22130Dc73Adc) return 0xB0b84D294e0C75A6abe60171b70edEb2EFd14A1B; // vslisBNB
            if (m == 0x6bCa74586218dB34cdB402295796b79663d816e9) return 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c; // vWBNB
        } else if (id == AVALANCHE) {
            // BENQI, the same way
            if (m == 0xB715808a78F6041E46d61Cb123C9B4A27056AE9C) return 0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E; // qiUSDCn
            if (m == 0xd8fcDa6ec4Bdc547C0827B8804e89aCd817d56EF) return 0x9702230A8Ea53601f5cD2dc00fDBc13d4dF4A8c7; // qiUSDTn
            if (m == 0x89a415b3D20098E6A6C8f7a59001C67BD3129821) return 0x152b9d0FdC40C096757F570A51E494bd4b943E50; // qiBTC.b
            if (m == 0x334AD834Cd4481BB02d09615E7c11a00579A7909) return 0x49D5c2BdFfac6CE2BFdB6640F4F80f226bc10bAB; // qiETH
            if (m == 0xF362feA9659cf036792c9cb02f8ff8198E21B4cB) return 0x2b2C81e08f1Af8835a78Bb2A90AE924ACE0eA4bE; // qisAVAX
        }
        return address(0);
    }

    /// Whether `m` is a market of `comptroller` built into this version.
    function isCompoundMarket(address comptroller, address m) public view returns (bool) {
        uint256 id = block.chainid;
        if (id == BNB_TESTNET && comptroller == 0x94d1820b2D1c7c7452A163983Dc888CEC546b77D) {
            return m == 0x2E7222e51c0f6e98610A1543Aa3836E092CDe62c || compoundUnderlying(m) != address(0);
        }
        if (id == BNB && comptroller == 0xfD36E2c2a6789Db23113685031d7F16329158384) {
            return m == 0xA07c5b74C9B40447a954e1466938b865b6BBea36 || compoundUnderlying(m) != address(0); // vBNB
        }
        if (id == AVALANCHE && comptroller == 0x486Af39519B4Dc9a7fCcd318217352830E8AD9b4) {
            return m == 0x5C0401e81Bc07Ca70fAD469b451682c0d747Ef1c || compoundUnderlying(m) != address(0); // qiAVAX
        }
        return false;
    }
}
