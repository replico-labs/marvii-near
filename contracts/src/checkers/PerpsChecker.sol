// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {CheckerBase} from "./CheckerBase.sol";
import {VenueKind} from "../VenueTable.sol";

/// Perps venues whose orders carry leverage as a field (docs/venues-evm.md,
/// section 3), plus Hyperliquid's CoreWriter. Signatures and struct layouts
/// are from each venue's own verified source or SDK:
///   - gTrade: GNSMultiCollatDiamond ABI in Gains Network's SDK (npm, 1.8.10)
///     (leverage with 3 decimals); collaterals read with getCollaterals().
///   - Avantis: TradingRouter on Base, verified on Sourcify (leverage and
///     prices with 10 decimals, collateral in USDC).
///   - Ostium: OstiumTrading on Arbitrum, verified on Sourcify (leverage
///     with 2 decimals, collateral in USDC).
///   - CoreWriter: Hyperliquid's docs, "Interacting with HyperCore".
///   - Aster: AstherusVault on BNB, Ethereum and Arbitrum, verified on
///     Sourcify. Deposits only: trading is on Aster's own chain, through the
///     NEAR extension (near/extension/src/aster.rs).
///
/// Every order is sized in USD (GMX's 30 decimals), checked against the
/// grant's order cap and highest leverage, and counted toward the day's perps
/// cap. Collateral is only a dollar stablecoin, so its USD value needs no
/// oracle. Calls that would raise a position's leverage without saying by
/// how much (removing collateral) are refused: they need the passkey.
contract PerpsChecker is CheckerBase {
    string public constant VERSION = "1.0.0";

    uint256 internal constant USD_DECIMALS = 30;

    function check(
        uint256 index,
        address account,
        address target,
        uint8 kind,
        uint256 value,
        bytes calldata data,
        Perps calldata limits
    ) external view returns (Effects memory) {
        if (kind == VenueKind.GTRADE) return _gtrade(index, account, target, value, data, limits);
        if (kind == VenueKind.AVANTIS) return _avantis(index, account, target, value, data, limits);
        if (kind == VenueKind.OSTIUM) return _ostium(index, account, target, value, data, limits);
        if (kind == VenueKind.CORE_WRITER) return _coreWriter(index, target, value, data, limits);
        if (kind == VenueKind.ASTER_VAULT) return _aster(index, account, target, value, data);
        if (kind == VenueKind.LEVERUP) return _leverUp(index, target, value, data, limits);
        if (kind == VenueKind.SYNTHETIX_DEPOSIT) return _synthetix(index, account, target, value, data);
        _deny(index, target, data);
    }

    // --- Aster

    /// AstherusVault's marker for the native coin: address(bytes20(keccak256("NATIVE"))).
    address internal constant ASTER_NATIVE = address(bytes20(keccak256("NATIVE")));

    function isAsterVault(address v) public view returns (bool) {
        uint256 id = block.chainid;
        if (id == BNB) return v == 0x128463A60784c4D3f46c23Af3f65Ed859Ba87974;
        if (id == ETHEREUM) return v == 0x604DD02d620633Ae427888d41bfd15e38483736E;
        if (id == ARBITRUM) return v == 0x9E36CB86a159d479cEd94Fa05036f235Ac40E1d5;
        return false;
    }

    /// Only `depositFor(currency, forAddress, amount, broker)` for a recipient
    /// the grant lists (the user's Aster account: the master key the NEAR
    /// extension uses, say), never for the account itself. Aster credits the
    /// address and then trades and withdraws only on that address's own
    /// off-chain signatures; whether it accepts a smart account's (ERC-1271)
    /// is unverified, so funds credited to the account could be stuck.
    /// `deposit`, `depositNative` and the converting deposits credit the
    /// caller, so they are refused.
    function _aster(uint256 index, address account, address target, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        if (!isAsterVault(target)) revert NotListed(index, target);
        if (_sel(data) != 0xcf4a0c5e || data.length != 132) _deny(index, target, data);
        (address currency, address forAddress, uint256 amount,) = abi.decode(data[4:], (address, address, uint256, uint256));
        if (forAddress == account || forAddress == address(0) || amount == 0) revert WrongRecipient(index);
        if (currency == ASTER_NATIVE) {
            if (value != amount) revert CallNotAllowed(index, target, 0xcf4a0c5e);
            e = _spendNative(amount);
        } else {
            if (value != 0) revert CallNotAllowed(index, target, 0xcf4a0c5e);
            e = _spend(target, currency, amount, true);
        }
        Meter[] memory m = new Meter[](e.meters.length + 1);
        for (uint256 i; i < e.meters.length; ++i) {
            m[i] = e.meters[i];
        }
        m[e.meters.length] = Meter(CREDIT, forAddress, 0);
        e.meters = m;
    }

    // --- Synthetix Exchange (Ethereum)
    //
    // From its developer docs (developers.synthetix.io/deposits and
    // /smart-contract-accounts) and the deposit contract's verified source;
    // selectors matched in the live implementations. Without a signature the
    // contract ignores the permit and pulls by transferFrom.
    // Trading is off-chain: the owner deposits on-chain, then a manager key
    // (added by the owner with PermissionsRegistry.addManager, which only the
    // passkey may do: the registry isn't in the table) signs requests, and
    // withdraws only to the owner. Deposits are metered as spending, since
    // the trades that follow aren't visible on-chain.

    address internal constant SYNTHETIX_DEPOSIT = 0xD62595c3c23B690BAEE0935e107A209Cb1Dbd37B;

    // The structs of its verified source (Sourcify, implementation
    // 0xff66…731f): DepositEntry, PermitDetails and Permit2's
    // PermitTransferFrom and TokenPermissions.
    struct SnxTokenPermissions {
        address token;
        uint256 amount;
    }

    struct SnxPermit {
        SnxTokenPermissions permitted;
        uint256 nonce;
        uint256 deadline;
    }

    struct SnxPermitDetails {
        SnxPermit permit;
        bytes signature;
    }

    struct SnxDeposit {
        address token;
        uint256 amount;
        address beneficiary;
        uint256 subAccountId;
        SnxPermitDetails permitDetails;
    }

    /// deposit((token, amount, beneficiary, subAccountId, (((token, amount),
    /// nonce, deadline), signature))[]): one entry, for the account's own
    /// master account (subAccountId 0), by ordinary exact approval. The Permit2
    /// form is refused: the account would have to sign it.
    function _synthetix(uint256 index, address account, address target, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory)
    {
        if (block.chainid != ETHEREUM || target != SYNTHETIX_DEPOSIT) revert NotListed(index, target);
        if (_sel(data) != 0xb5e45738 || value != 0) _deny(index, target, data);
        SnxDeposit[] memory d = abi.decode(data[4:], (SnxDeposit[]));
        if (d.length != 1) revert CallNotAllowed(index, target, 0xb5e45738);
        SnxDeposit memory x = d[0];
        if (x.beneficiary != account || x.subAccountId != 0) revert WrongRecipient(index);
        if (x.permitDetails.signature.length != 0 || x.amount == 0) {
            revert CallNotAllowed(index, target, 0xb5e45738);
        }
        return _spend(target, x.token, x.amount, true);
    }

    /// An order of `collateral` (a stablecoin with `decimals`) at `leverageBps`.
    function _order(
        uint256 index,
        address spender,
        address token,
        uint8 decimals,
        uint256 collateral,
        uint256 leverageBps,
        bool exact,
        Perps calldata limits
    ) private pure returns (Effects memory e) {
        if (collateral == 0) revert CallNotAllowed(index, spender, 0);
        if (leverageBps > limits.maxLeverageBps) revert OverLeverage(index);
        uint256 size = collateral * 10 ** (USD_DECIMALS - decimals) * leverageBps / BPS;
        if (size > limits.maxOrderUsd) revert OverOrderCap(index, size, limits.maxOrderUsd);
        e = _spend(spender, token, collateral, exact);
        e.meters = _withSize(e.meters, size);
    }

    function _withSize(Meter[] memory m, uint256 size) private pure returns (Meter[] memory n) {
        n = new Meter[](m.length + 1);
        for (uint256 i; i < m.length; ++i) {
            n[i] = m[i];
        }
        n[m.length] = Meter(PERP_SIZE, NATIVE, size);
    }

    // --- gTrade

    struct GTrade {
        address user;
        uint32 index;
        uint16 pairIndex;
        uint24 leverage;
        bool long;
        bool isOpen;
        uint8 collateralIndex;
        uint8 tradeType;
        uint120 collateralAmount;
        uint64 openPrice;
        uint64 tp;
        uint64 sl;
        bool isCounterTrade;
        uint160 positionSizeToken;
        uint24 placeholder;
    }

    function _gtrade(
        uint256 index,
        address account,
        address diamond,
        uint256 value,
        bytes calldata data,
        Perps calldata limits
    ) private view returns (Effects memory e) {
        if (!isGtrade(diamond) || value != 0) _deny(index, diamond, data);
        bytes4 sel = _sel(data);
        if (sel == 0x5bfcc4f8) {
            // openTrade(trade, maxSlippageP, referrer)
            (GTrade memory t,, address referrer) = abi.decode(data[4:], (GTrade, uint16, address));
            if (t.user != account) revert WrongRecipient(index);
            if (referrer != address(0) || t.isCounterTrade || t.tradeType > 2) revert CallNotAllowed(index, diamond, sel);
            (address token, uint8 decimals) = gtradeStable(t.collateralIndex);
            if (token == address(0)) revert NotListed(index, address(uint160(t.collateralIndex)));
            // gTrade's leverage has 3 decimals: 1000 = 1x = 10_000 bps.
            return _order(index, diamond, token, decimals, t.collateralAmount, uint256(t.leverage) * 10, true, limits);
        }
        if (sel == 0x0bce9aaa) {
            // updateLeverage(index, newLeverage): the size stays, collateral moves.
            (, uint24 newLeverage) = abi.decode(data[4:], (uint32, uint24));
            if (uint256(newLeverage) * 10 > limits.maxLeverageBps) revert OverLeverage(index);
            return _empty();
        }
        if (sel == 0xa7cac572) {
            // decreasePositionSize(index, collateralDelta, leverageDelta, expectedPrice):
            // only by size, which lowers leverage. Taking collateral out raises it.
            (, uint120 collateralDelta,,) = abi.decode(data[4:], (uint32, uint120, uint24, uint64));
            if (collateralDelta != 0) revert CallNotAllowed(index, diamond, sel);
            return _empty();
        }
        // The account's own trades only (gTrade uses the caller): closing,
        // stops and targets, limit orders and timeouts.
        if (
            sel == 0x36ce736b // closeTradeMarket
                || sel == 0xb5d9e9d0 // updateSl
                || sel == 0xf401f2bb // updateTp
                || sel == 0xa4bb127e // updateOpenOrder
                || sel == 0x85886333 // cancelOpenOrder
        ) return _empty();
        // Refused: openTradeNative (collateral not a stablecoin), increasePositionSize
        // (the trade's collateral isn't in the call), delegates and multicall.
        revert CallNotAllowed(index, diamond, sel);
    }

    function isGtrade(address d) public view returns (bool) {
        uint256 id = block.chainid;
        return (id == ARBITRUM && d == 0xFF162c694eAA571f685030649814282eA457f169)
            || (id == BASE && d == 0x6cD5aC19a07518A8092eEFfDA4f1174C72704eeb)
            || (id == POLYGON && d == 0x209A9A01980377916851af2cA075C2b170452018)
            || (id == ARBITRUM_SEPOLIA && d == 0xd659a15812064C79E189fd950A189b15c75d3186);
    }

    /// gTrade's dollar collaterals by index, read with getCollaterals() on
    /// 24 December 2026. WETH, GNS and BtcUSD collaterals are not dollars.
    function gtradeStable(uint8 i) public view returns (address, uint8) {
        uint256 id = block.chainid;
        if (id == ARBITRUM) {
            if (i == 1) return (0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1, 18); // DAI
            if (i == 3) return (0xaf88d065e77c8cC2239327C5EDb3A432268e5831, 6); // USDC
        } else if (id == BASE) {
            if (i == 1) return (0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913, 6); // USDC
        } else if (id == POLYGON) {
            if (i == 1) return (0x8f3Cf7ad23Cd3CaDbD9735AFf958023239c6A063, 18); // DAI
            if (i == 3) return (0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359, 6); // USDC
        } else if (id == ARBITRUM_SEPOLIA) {
            if (i == 1) return (0xfBb7E7FEE1525958bf5a4F04ed8D7be547AB6d27, 18); // GNS_DAI (test)
            if (i == 3) return (0x4cC7EbEeD5EA3adf3978F19833d2E1f3e8980cD6, 6); // GNS_USDC (test)
        }
        return (address(0), 0);
    }

    // --- Avantis

    struct AvantisTrade {
        address trader;
        uint256 pairIndex;
        uint256 index;
        uint256 initialPosToken;
        uint256 positionSizeUSDC;
        uint256 openPrice;
        bool buy;
        uint256 leverage;
        uint256 tp;
        uint256 sl;
        uint256 timestamp;
    }

    struct AvantisUpdate {
        address trader;
        uint256 pairIndex;
        uint256 index;
        uint256 openPrice;
        uint256 initialPosToken;
        uint256 leverage;
    }

    function _avantis(
        uint256 index,
        address account,
        address router,
        uint256 value,
        bytes calldata data,
        Perps calldata limits
    ) private view returns (Effects memory e) {
        (address storageT, address usdc) = avantis(router);
        if (storageT == address(0)) revert NotListed(index, router);
        bytes4 sel = _sel(data);
        // The native coin sent pays Avantis's execution and oracle fees.
        if (sel == 0x19cde9a1) {
            // openTrade(trade, type, slippageP): market, stop-limit or limit.
            (AvantisTrade memory t, uint8 orderType,) = abi.decode(data[4:], (AvantisTrade, uint8, uint256));
            if (t.trader != account) revert WrongRecipient(index);
            if (orderType > 2) revert CallNotAllowed(index, router, sel);
            // Leverage has 10 decimals: 1e10 = 1x = 10_000 bps.
            e = _order(index, storageT, usdc, 6, t.initialPosToken, _ceilDiv(t.leverage, 1e6), false, limits);
        } else if (sel == 0x7dbd3b48) {
            // increasePositionSize(update, slippageP): new collateral at its leverage.
            (AvantisUpdate memory u,) = abi.decode(data[4:], (AvantisUpdate, uint256));
            if (u.trader != account) revert WrongRecipient(index);
            e = _order(index, storageT, usdc, 6, u.initialPosToken, _ceilDiv(u.leverage, 1e6), false, limits);
        } else if (sel == 0xb9fe2af3) {
            // updateMargin(pair, index, type, amount, priceData, sourcing): deposits only.
            (,, uint8 updateType, uint256 amount,,) = abi.decode(data[4:], (uint256, uint256, uint8, uint256, bytes[], uint8));
            if (updateType != 0 || amount == 0) revert CallNotAllowed(index, router, sel);
            e = _spend(storageT, usdc, amount, false);
        } else if (
            sel == 0xe5a97c92 // closeTradeMarket
                || sel == 0xc641558e // updateOpenLimitOrder
                || sel == 0xb9b6573a // cancelOpenLimitOrder
                || sel == 0xc5ed6a08 // cancelPendingMarketOrder
        ) {
            e = _empty();
        } else {
            // Refused: delegates, coin-exposure orders, RFQ and TWAP orders,
            // and withdrawing margin.
            revert CallNotAllowed(index, router, sel);
        }
        if (value != 0) e = _withNative(e, value);
    }

    /// Avantis's trading proxy per chain, with its storage (the spender of
    /// USDC approvals) and USDC, read on-chain (storageT(), usdc()).
    function avantis(address router) public view returns (address storageT, address usdc) {
        if (block.chainid == BASE && router == 0x44914408af82bC9983bbb330e3578E1105e11d4e) {
            return (0x8a311D7048c35985aa31C131B9A13e03a5f7422d, 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913);
        }
    }

    // --- Ostium

    struct OstiumTrade {
        uint256 collateral;
        uint192 openPrice;
        uint192 tp;
        uint192 sl;
        address trader;
        uint32 leverage;
        uint16 pairIndex;
        uint8 index;
        bool buy;
        bool isDayTrade;
    }

    struct BuilderFee {
        address builder;
        uint32 builderFee;
    }

    function _ostium(
        uint256 index,
        address account,
        address trading,
        uint256 value,
        bytes calldata data,
        Perps calldata limits
    ) private view returns (Effects memory) {
        (address storageT, address usdc) = ostium(trading);
        if (storageT == address(0) || value != 0) revert NotListed(index, trading);
        bytes4 sel = _sel(data);
        if (sel == 0x1365e4e4) {
            // openTrade(t, builderFee, orderType, slippageP)
            (OstiumTrade memory t, BuilderFee memory bf,,) =
                abi.decode(data[4:], (OstiumTrade, BuilderFee, uint8, uint256));
            if (t.trader != account) revert WrongRecipient(index);
            if (bf.builder != address(0) || bf.builderFee != 0) revert CallNotAllowed(index, trading, sel);
            // Leverage has 2 decimals: 100 = 1x = 10_000 bps.
            return _order(index, storageT, usdc, 6, t.collateral, uint256(t.leverage) * 100, true, limits);
        }
        if (sel == 0x0a21b1a1) {
            // topUpCollateral(pair, index, amount): lowers leverage. Ostium may
            // round the amount, so the batch must reset the approval.
            (,, uint256 amount) = abi.decode(data[4:], (uint16, uint8, uint256));
            return _spend(storageT, usdc, amount, false);
        }
        if (
            sel == 0xefc10755 // closeTradeMarket
                || sel == 0xbe9267be // updateTp
                || sel == 0xe2441c04 // updateSl
                || sel == 0xc444e746 // cancelOpenLimitOrder
                || sel == 0x4f9a9e64 // updateOpenLimitOrder (price, tp, sl)
        ) return _empty();
        // Refused: removeCollateral (raises leverage), delegates, timeouts.
        revert CallNotAllowed(index, trading, sel);
    }

    /// Ostium's trading proxy per chain, with its trading storage (from its
    /// registry) and USDC (the storage's usdc()), read on-chain.
    function ostium(address trading) public view returns (address storageT, address usdc) {
        uint256 id = block.chainid;
        if (id == ARBITRUM && trading == 0x6D0bA1f9996DBD8885827e1b2e8f6593e7702411) {
            return (0xcCd5891083A8acD2074690F65d3024E7D13d66E7, 0xaf88d065e77c8cC2239327C5EDb3A432268e5831);
        }
        if (id == ARBITRUM_SEPOLIA && trading == 0x2A9B9c988393f46a2537B0ff11E98c2C15a95afe) {
            return (0x0b9F5243B29938668c9Cfbd7557A389EC7Ef88b8, 0xe73B11Fb1e3eeEe8AF2a23079A4410Fe1B370548);
        }
    }

    // --- LeverUp (Monad)
    //
    // One Diamond for every trading call (developer-docs.leverup.xyz; ABI
    // leverup-trading-abi.json, each selector found with the Diamond's
    // facetAddress). Positions belong to the caller. Allowed: market and limit
    // opens with USDC margin settling in LVUSD, adding USDC margin, closing,
    // and TP/SL and decrease orders, which only change when a position shuts.
    // Refused: removeMargin (raises leverage), other collateral (no price
    // without an oracle), extraFee (a surcharge to a broker), and the rest.
    //
    // Size is qty (1e10) × price (1e18). A long's price is the most it will
    // pay, so the size is never understated. A short's price is the least it
    // will take, so it could be: a short must set a stop-loss at or above its
    // price, and is sized at the stop-loss. The oracle fee sent as value is
    // metered as native spend.

    struct LeverUpOpen {
        address pairBase;
        bool isLong;
        address tokenIn;
        address lvToken;
        uint96 amountIn;
        uint128 qty;
        uint128 price;
        uint128 stopLoss;
        uint128 takeProfit;
        uint24 broker;
    }

    struct LeverUpOracle {
        bytes[] pyth;
        bytes[] pythPro;
    }

    address internal constant LEVERUP_USDC = 0x754704Bc059F8C67012fEd69BC8A327a5aafb603;
    address internal constant LEVERUP_LVUSD = 0xFD44B35139Ae53FFF7d8F2A9869c503D987f00d1;

    function _leverUp(uint256 index, address diamond, uint256 value, bytes calldata data, Perps calldata limits)
        private
        view
        returns (Effects memory e)
    {
        if (block.chainid != MONAD || diamond != 0xea1b8E4aB7f14F7dCA68c5B214303B13078FC5ec) {
            revert NotListed(index, diamond);
        }
        bytes4 sel = _sel(data);
        if (sel == 0xd10227eb || sel == 0xb9bfea2e) {
            // openMarketTradeV2, openLimitOrderV2
            (LeverUpOpen memory o,, uint96 extraFee) = abi.decode(data[4:], (LeverUpOpen, LeverUpOracle, uint96));
            if (o.tokenIn != LEVERUP_USDC || o.lvToken != LEVERUP_LVUSD || extraFee != 0 || o.amountIn == 0) {
                revert CallNotAllowed(index, diamond, sel);
            }
            uint256 at = o.price;
            if (!o.isLong) {
                if (o.stopLoss < o.price) revert CallNotAllowed(index, diamond, sel);
                at = o.stopLoss;
            }
            // USD in 30 decimals: qty × price / 1e28 dollars.
            uint256 size = uint256(o.qty) * at * 100;
            if (size == 0) revert CallNotAllowed(index, diamond, sel);
            uint256 margin = uint256(o.amountIn) * 10 ** (USD_DECIMALS - 6);
            if (_ceilDiv(size * BPS, margin) > limits.maxLeverageBps) revert OverLeverage(index);
            if (size > limits.maxOrderUsd) revert OverOrderCap(index, size, limits.maxOrderUsd);
            e = _also(_spend(diamond, LEVERUP_USDC, o.amountIn, true), LEVERUP_LVUSD);
            e.meters = _withSize(e.meters, size);
            return value == 0 ? e : _withNative(e, value);
        }
        if (value != 0) revert CallNotAllowed(index, diamond, sel);
        if (sel == 0xe1379570 && data.length == 100) {
            // addMargin(tradeHash, tokenIn, amount): lowers leverage
            (, address token, uint96 amount) = abi.decode(data[4:], (bytes32, address, uint96));
            if (token != LEVERUP_USDC) revert CallNotAllowed(index, diamond, sel);
            return _spend(diamond, LEVERUP_USDC, amount, true);
        }
        if (
            sel == 0x5177fd3b || sel == 0xd659cd30 || sel == 0xa5667dad // closeTrade
                || sel == 0xd8eb6e91 || sel == 0x5de2abc4 // batchCloseTrade
                || sel == 0x60087b7b || sel == 0x562639f2 || sel == 0x2f745df6 // updateTradeTp, Sl, TpAndSl
                || sel == 0xbd6c952f || sel == 0x03872201 || sel == 0x0193158e // updateOrderTp, Sl, TpAndSl
                || sel == 0x4584eff6 || sel == 0x54688625 // cancelLimitOrder, batchCancelLimitOrders
                || sel == 0xed9a38f1 || sel == 0x0ec5585f || sel == 0xa1bc736e // decrease orders: create, batch, update
                || sel == 0x9d47fc22 || sel == 0x5378c70a // cancelDecreaseOrder, cancelAllDecreaseOrders
        ) return _touch(LEVERUP_LVUSD);
        revert CallNotAllowed(index, diamond, sel);
    }

    // --- Hyperliquid CoreWriter

    address public constant CORE_WRITER = 0x3333333333333333333333333333333333333333;

    /// sendRawAction(bytes): version 1, a 3-byte action ID, then the fields.
    /// Allowed: limit orders (1), sized by price × size, both with 8 decimals;
    /// cancels (10, 11); moving USD between the account's own spot and perps
    /// balances (7). Everything that sends assets, approves an API wallet or a
    /// builder fee, stakes, delegates or changes the account is refused.
    /// HyperCore sets leverage with a separate action, so it isn't capped here.
    function _coreWriter(uint256 index, address target, uint256 value, bytes calldata data, Perps calldata limits)
        private
        view
        returns (Effects memory)
    {
        if (target != CORE_WRITER || value != 0 || (block.chainid != HYPEREVM && block.chainid != HYPEREVM_TESTNET)) {
            revert NotListed(index, target);
        }
        if (_sel(data) != 0x17938e13) _deny(index, target, data);
        bytes memory action = abi.decode(data[4:], (bytes));
        if (action.length < 4 || uint8(action[0]) != 1) revert CallNotAllowed(index, target, 0x17938e13);
        uint256 id = (uint256(uint8(action[1])) << 16) | (uint256(uint8(action[2])) << 8) | uint256(uint8(action[3]));
        bytes memory fields = new bytes(action.length - 4);
        for (uint256 i; i < fields.length; ++i) {
            fields[i] = action[i + 4];
        }
        if (id == 1) {
            if (fields.length != 7 * 32) revert CallNotAllowed(index, target, 0x17938e13);
            (,, uint64 limitPx, uint64 sz, bool reduceOnly,,) =
                abi.decode(fields, (uint32, bool, uint64, uint64, bool, uint8, uint128));
            Effects memory e = _empty();
            if (reduceOnly) return e;
            // px × sz has 16 decimals; USD here has 30.
            uint256 size = uint256(limitPx) * uint256(sz) * 1e14;
            if (size > limits.maxOrderUsd) revert OverOrderCap(index, size, limits.maxOrderUsd);
            e.meters = _withSize(e.meters, size);
            return e;
        }
        if (id == 7 && fields.length == 64) return _empty();
        if (id == 10 && fields.length == 64) return _empty();
        if (id == 11 && fields.length == 64) return _empty();
        revert CallNotAllowed(index, target, bytes4(uint32(id)));
    }

    /// Rounded up, so rounding can't take an order past the leverage cap.
    function _ceilDiv(uint256 a, uint256 b) private pure returns (uint256) {
        return (a + b - 1) / b;
    }

    function _withNative(Effects memory e, uint256 value) private pure returns (Effects memory) {
        e = _also(e, NATIVE);
        Meter[] memory n = new Meter[](e.meters.length + 1);
        for (uint256 i; i < e.meters.length; ++i) {
            n[i] = e.meters[i];
        }
        n[e.meters.length] = Meter(SPEND, NATIVE, value);
        e.meters = n;
        return e;
    }
}
