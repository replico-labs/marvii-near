// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {PerpsChecker} from "../../src/checkers/PerpsChecker.sol";
import {IVenueChecker} from "../../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../../src/VenueTable.sol";

contract PerpsCheckerTest is Test {
    PerpsChecker checker = new PerpsChecker();
    address account = makeAddr("account");
    address friend = makeAddr("friend");

    // $10,000 per order, 5x.
    IVenueChecker.Perps limits = IVenueChecker.Perps(10_000e30, 50_000e30, 50_000);

    address constant GTRADE_ARB = 0xFF162c694eAA571f685030649814282eA457f169;
    address constant USDC_ARB = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address constant AVANTIS = 0x44914408af82bC9983bbb330e3578E1105e11d4e;
    address constant AVANTIS_STORAGE = 0x8a311D7048c35985aa31C131B9A13e03a5f7422d;
    address constant OSTIUM = 0x6D0bA1f9996DBD8885827e1b2e8f6593e7702411;
    address constant OSTIUM_STORAGE = 0xcCd5891083A8acD2074690F65d3024E7D13d66E7;
    address constant CORE_WRITER = 0x3333333333333333333333333333333333333333;

    function call(address target, uint8 kind, uint256 value, bytes memory data)
        external
        view
        returns (IVenueChecker.Effects memory)
    {
        return checker.check(0, account, target, kind, value, data, limits);
    }

    // --- gTrade

    function gtrade(address user, uint24 leverage, uint8 collateralIndex, uint120 amount, address referrer)
        internal
        pure
        returns (bytes memory)
    {
        PerpsChecker.GTrade memory t =
            PerpsChecker.GTrade(user, 0, 1, leverage, true, true, collateralIndex, 0, amount, 2000e10, 0, 0, false, 0, 0);
        return abi.encodeWithSelector(0x5bfcc4f8, t, uint16(1000), referrer);
    }

    function test_GtradeOpenWithinTheCaps() public {
        vm.chainId(42161);
        // 1,000 USDC at 5x = $5,000.
        IVenueChecker.Effects memory e = this.call(GTRADE_ARB, VenueKind.GTRADE, 0, gtrade(account, 5000, 3, 1000e6, address(0)));
        assertEq(e.pulls[0].spender, GTRADE_ARB);
        assertEq(e.pulls[0].token, USDC_ARB);
        assertEq(e.pulls[0].amount, 1000e6);
        assertEq(e.meters[1].kind, 3);
        assertEq(e.meters[1].amount, 5000e30);
    }

    function test_RevertWhen_GtradeOverLeverage() public {
        vm.chainId(42161);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.OverLeverage.selector, 0));
        this.call(GTRADE_ARB, VenueKind.GTRADE, 0, gtrade(account, 5001, 3, 100e6, address(0)));
    }

    function test_RevertWhen_GtradeOverOrderCap() public {
        vm.chainId(42161);
        // 3,000 DAI at 4x = $12,000.
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.OverOrderCap.selector, 0, 12_000e30, 10_000e30));
        this.call(GTRADE_ARB, VenueKind.GTRADE, 0, gtrade(account, 4000, 1, 3000e18, address(0)));
    }

    function test_RevertWhen_GtradeForSomeoneElse() public {
        vm.chainId(42161);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(GTRADE_ARB, VenueKind.GTRADE, 0, gtrade(friend, 2000, 3, 100e6, address(0)));
    }

    function test_RevertWhen_GtradeCollateralNotADollar() public {
        vm.chainId(42161);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, address(2)));
        this.call(GTRADE_ARB, VenueKind.GTRADE, 0, gtrade(account, 2000, 2, 1 ether, address(0)));
    }

    function test_RevertWhen_GtradeReferrer() public {
        vm.chainId(42161);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, GTRADE_ARB, bytes4(0x5bfcc4f8)));
        this.call(GTRADE_ARB, VenueKind.GTRADE, 0, gtrade(account, 2000, 3, 100e6, friend));
    }

    function test_RevertWhen_GtradeOnAnotherChain() public {
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, GTRADE_ARB, bytes4(0x5bfcc4f8)));
        this.call(GTRADE_ARB, VenueKind.GTRADE, 0, gtrade(account, 2000, 1, 100e6, address(0)));
    }

    function test_GtradeLeverageAndClose() public {
        vm.chainId(42161);
        this.call(GTRADE_ARB, VenueKind.GTRADE, 0, abi.encodeWithSelector(0x0bce9aaa, uint32(0), uint24(5000)));
        this.call(GTRADE_ARB, VenueKind.GTRADE, 0, abi.encodeWithSelector(0x36ce736b, uint32(0), uint64(2000e10)));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.OverLeverage.selector, 0));
        this.call(GTRADE_ARB, VenueKind.GTRADE, 0, abi.encodeWithSelector(0x0bce9aaa, uint32(0), uint24(6000)));
    }

    function test_RevertWhen_GtradeDecreaseTakesCollateral() public {
        vm.chainId(42161);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, GTRADE_ARB, bytes4(0xa7cac572)));
        this.call(
            GTRADE_ARB,
            VenueKind.GTRADE,
            0,
            abi.encodeWithSelector(0xa7cac572, uint32(0), uint120(1e6), uint24(0), uint64(2000e10))
        );
    }

    function test_RevertWhen_GtradeDelegate() public {
        vm.chainId(42161);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, GTRADE_ARB, bytes4(0x604755cf)));
        this.call(GTRADE_ARB, VenueKind.GTRADE, 0, abi.encodeWithSelector(0x604755cf, friend));
    }

    // --- Avantis

    function avantisOpen(address trader, uint256 leverage, uint256 collateral) internal pure returns (bytes memory) {
        PerpsChecker.AvantisTrade memory t =
            PerpsChecker.AvantisTrade(trader, 0, 0, collateral, 0, 2000e10, true, leverage, 0, 0, 0);
        return abi.encodeWithSelector(0x19cde9a1, t, uint8(0), uint256(1e10));
    }

    function test_AvantisOpenPaysFeeInNative() public {
        vm.chainId(8453);
        IVenueChecker.Effects memory e =
            this.call(AVANTIS, VenueKind.AVANTIS, 0.0001 ether, avantisOpen(account, 3e10, 500e6));
        assertEq(e.pulls[0].spender, AVANTIS_STORAGE);
        assertFalse(e.pulls[0].exact);
        assertEq(e.meters[1].amount, 1500e30);
        assertEq(e.meters[2].token, address(0));
        assertEq(e.meters[2].amount, 0.0001 ether);
    }

    function test_RevertWhen_AvantisJustOverLeverage() public {
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.OverLeverage.selector, 0));
        this.call(AVANTIS, VenueKind.AVANTIS, 0, avantisOpen(account, 5e10 + 1, 100e6));
    }

    function test_RevertWhen_AvantisWithdrawsMargin() public {
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, AVANTIS, bytes4(0xb9fe2af3)));
        this.call(
            AVANTIS,
            VenueKind.AVANTIS,
            0,
            abi.encodeWithSelector(0xb9fe2af3, 0, 0, uint8(1), uint256(10e6), new bytes[](0), uint8(0))
        );
    }

    // --- Ostium

    function ostiumOpen(address trader, uint32 leverage, address builder) internal pure returns (bytes memory) {
        PerpsChecker.OstiumTrade memory t = PerpsChecker.OstiumTrade(200e6, 1e18, 0, 0, trader, leverage, 0, 0, true, false);
        return abi.encodeWithSelector(0x1365e4e4, t, PerpsChecker.BuilderFee(builder, 0), uint8(0), uint256(100));
    }

    function test_OstiumOpen() public {
        vm.chainId(42161);
        IVenueChecker.Effects memory e = this.call(OSTIUM, VenueKind.OSTIUM, 0, ostiumOpen(account, 250, address(0)));
        assertEq(e.pulls[0].spender, OSTIUM_STORAGE);
        assertEq(e.meters[1].amount, 500e30);
    }

    function test_RevertWhen_OstiumBuilderFee() public {
        vm.chainId(42161);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, OSTIUM, bytes4(0x1365e4e4)));
        this.call(OSTIUM, VenueKind.OSTIUM, 0, ostiumOpen(account, 250, friend));
    }

    function test_RevertWhen_OstiumRemovesCollateral() public {
        vm.chainId(42161);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, OSTIUM, bytes4(0x56ac637e)));
        this.call(OSTIUM, VenueKind.OSTIUM, 0, abi.encodeWithSelector(0x56ac637e, uint16(0), uint8(0), uint256(1e6)));
    }

    // --- CoreWriter

    function action(uint24 id, bytes memory fields) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(0x17938e13, abi.encodePacked(uint8(1), id, fields));
    }

    function test_CoreWriterLimitOrderSized() public {
        vm.chainId(999);
        // 0.5 at $3,000 = $1,500.
        bytes memory order = abi.encode(uint32(1), true, uint64(3000e8), uint64(0.5e8), false, uint8(2), uint128(0));
        IVenueChecker.Effects memory e = this.call(CORE_WRITER, VenueKind.CORE_WRITER, 0, action(1, order));
        assertEq(e.meters[0].amount, 1500e30);
    }

    function test_RevertWhen_CoreWriterOrderOverCap() public {
        vm.chainId(999);
        bytes memory order = abi.encode(uint32(1), true, uint64(3000e8), uint64(4e8), false, uint8(2), uint128(0));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.OverOrderCap.selector, 0, 12_000e30, 10_000e30));
        this.call(CORE_WRITER, VenueKind.CORE_WRITER, 0, action(1, order));
    }

    function test_RevertWhen_CoreWriterSpotSend() public {
        vm.chainId(999);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, CORE_WRITER, bytes4(uint32(6))));
        this.call(CORE_WRITER, VenueKind.CORE_WRITER, 0, action(6, abi.encode(friend, uint64(0), uint64(1e8))));
    }

    function test_RevertWhen_CoreWriterOffHyperEvm() public {
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, CORE_WRITER));
        this.call(CORE_WRITER, VenueKind.CORE_WRITER, 0, action(10, abi.encode(uint32(1), uint64(7))));
    }

    // --- Aster

    address constant ASTER_BNB = 0x128463A60784c4D3f46c23Af3f65Ed859Ba87974;
    address constant USDT_BNB = 0x55d398326f99059fF775485246999027B3197955;
    address constant ASTER_NATIVE = 0xfdAE1bA7C826aBDc4c99903c8056f82a1A04a615;

    function aster(address currency, address forAddress, uint256 amount) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("depositFor(address,address,uint256,uint256)", currency, forAddress, amount, uint256(0));
    }

    function test_AsterDepositForAListedRecipient() public {
        vm.chainId(56);
        IVenueChecker.Effects memory e = this.call(ASTER_BNB, VenueKind.ASTER_VAULT, 0, aster(USDT_BNB, friend, 100e18));
        assertEq(e.meters.length, 2);
        assertEq(e.meters[1].kind, 4, "CREDIT");
        assertEq(e.meters[1].token, friend);
        assertEq(e.pulls.length, 1);
        assertEq(e.pulls[0].spender, ASTER_BNB);
        assertEq(e.pulls[0].token, USDT_BNB);
        assertEq(e.pulls[0].amount, 100e18);
        assertTrue(e.pulls[0].exact);
        assertEq(e.meters[0].amount, 100e18);
    }

    function test_AsterDepositNative() public {
        vm.chainId(56);
        IVenueChecker.Effects memory e = this.call(ASTER_BNB, VenueKind.ASTER_VAULT, 1e18, aster(ASTER_NATIVE, friend, 1e18));
        assertEq(e.meters[1].kind, 4, "CREDIT");
        assertEq(e.meters[1].token, friend);
        assertEq(e.tokens[0], address(0));
        assertEq(e.meters[0].amount, 1e18);
        assertEq(e.pulls.length, 0);
    }

    function test_RevertWhen_AsterNativeValueMismatch() public {
        vm.chainId(56);
        vm.expectRevert();
        this.call(ASTER_BNB, VenueKind.ASTER_VAULT, 1, aster(ASTER_NATIVE, friend, 1e18));
        vm.expectRevert();
        this.call(ASTER_BNB, VenueKind.ASTER_VAULT, 1, aster(USDT_BNB, friend, 1e18));
    }

    function test_RevertWhen_AsterCreditsTheAccount() public {
        vm.chainId(56);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(ASTER_BNB, VenueKind.ASTER_VAULT, 0, aster(USDT_BNB, account, 1e18));
    }

    function test_RevertWhen_AsterDepositForTheCaller() public {
        vm.chainId(56);
        // deposit and depositNative credit msg.sender (the account).
        vm.expectRevert();
        this.call(ASTER_BNB, VenueKind.ASTER_VAULT, 0, abi.encodeWithSignature("deposit(address,uint256,uint256)", USDT_BNB, 1e18, 0));
        vm.expectRevert();
        this.call(ASTER_BNB, VenueKind.ASTER_VAULT, 1e18, abi.encodeWithSignature("depositNative(uint256)", 0));
    }

    function test_RevertWhen_AsterOnAnotherChain() public {
        vm.chainId(42161);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, ASTER_BNB));
        this.call(ASTER_BNB, VenueKind.ASTER_VAULT, 0, aster(USDT_BNB, friend, 1e18));
    }

    function test_RevertWhen_AsterTrailingBytes() public {
        vm.chainId(56);
        vm.expectRevert();
        this.call(ASTER_BNB, VenueKind.ASTER_VAULT, 0, abi.encodePacked(aster(USDT_BNB, friend, 1e18), uint256(1)));
    }

    // --- LeverUp

    address constant LEVERUP = 0xea1b8E4aB7f14F7dCA68c5B214303B13078FC5ec;
    address constant MONAD_USDC = 0x754704Bc059F8C67012fEd69BC8A327a5aafb603;
    address constant LVUSD = 0xFD44B35139Ae53FFF7d8F2A9869c503D987f00d1;
    address constant WMON = 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A;

    function leverUpOpen(bool isLong, address tokenIn, uint96 amountIn, uint128 qty, uint128 price, uint128 sl, uint96 extraFee)
        internal
        pure
        returns (bytes memory)
    {
        PerpsChecker.LeverUpOpen memory o =
            PerpsChecker.LeverUpOpen(WMON, isLong, tokenIn, LVUSD, amountIn, qty, price, sl, 0, 0);
        return abi.encodeWithSelector(0xd10227eb, o, PerpsChecker.LeverUpOracle(new bytes[](1), new bytes[](0)), extraFee);
    }

    function test_LeverUpSelectorsMatchItsAbi() public pure {
        assertEq(
            bytes4(keccak256("openMarketTradeV2((address,bool,address,address,uint96,uint128,uint128,uint128,uint128,uint24),(bytes[],bytes[]),uint96)")),
            bytes4(0xd10227eb)
        );
        assertEq(bytes4(keccak256("addMargin(bytes32,address,uint96)")), bytes4(0xe1379570));
        assertEq(bytes4(keccak256("closeTrade(bytes32)")), bytes4(0x5177fd3b));
        assertEq(bytes4(keccak256("removeMargin(bytes32,uint96,(bytes[],bytes[]))")), bytes4(0x938a562d));
    }

    function test_LeverUpLongWithinTheCaps() public {
        vm.chainId(143);
        // 100,000 MON at most $0.01 = $1,000 on $250 margin: 4x
        IVenueChecker.Effects memory e =
            this.call(LEVERUP, VenueKind.LEVERUP, 0.01 ether, leverUpOpen(true, MONAD_USDC, 250e6, 100_000e10, 0.01e18, 0, 0));
        assertEq(e.pulls[0].spender, LEVERUP);
        assertEq(e.pulls[0].amount, 250e6);
        assertEq(e.meters[0].amount, 250e6);
        assertEq(e.meters[1].kind, 3); // PERP_SIZE
        assertEq(e.meters[1].amount, 1000e30);
        assertEq(e.meters[2].token, address(0)); // the oracle fee
        assertEq(e.meters[2].amount, 0.01 ether);
    }

    function test_RevertWhen_LeverUpOverLeverage() public {
        vm.chainId(143);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.OverLeverage.selector, 0));
        this.call(LEVERUP, VenueKind.LEVERUP, 0, leverUpOpen(true, MONAD_USDC, 100e6, 100_000e10, 0.01e18, 0, 0));
    }

    function test_RevertWhen_LeverUpOverTheOrderCap() public {
        vm.chainId(143);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.OverOrderCap.selector, 0, 20_000e30, 10_000e30));
        this.call(LEVERUP, VenueKind.LEVERUP, 0, leverUpOpen(true, MONAD_USDC, 5000e6, 2_000_000e10, 0.01e18, 0, 0));
    }

    function test_LeverUpShortIsSizedAtItsStopLoss() public {
        vm.chainId(143);
        IVenueChecker.Effects memory e =
            this.call(LEVERUP, VenueKind.LEVERUP, 0, leverUpOpen(false, MONAD_USDC, 300e6, 100_000e10, 0.009e18, 0.012e18, 0));
        assertEq(e.meters[1].amount, 1200e30);
    }

    function test_RevertWhen_LeverUpShortUnderstatesItsSize() public {
        vm.chainId(143);
        // a tiny worst price with no stop-loss would size the short at almost nothing
        bytes memory d = leverUpOpen(false, MONAD_USDC, 10e6, 100_000e10, 1, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, LEVERUP, bytes4(d)));
        this.call(LEVERUP, VenueKind.LEVERUP, 0, d);
    }

    function test_RevertWhen_LeverUpOtherCollateral() public {
        vm.chainId(143);
        bytes memory d = leverUpOpen(true, WMON, 100e18, 1000e10, 0.01e18, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, LEVERUP, bytes4(d)));
        this.call(LEVERUP, VenueKind.LEVERUP, 0, d);
    }

    function test_RevertWhen_LeverUpExtraFee() public {
        vm.chainId(143);
        bytes memory d = leverUpOpen(true, MONAD_USDC, 100e6, 1000e10, 0.01e18, 0, 1e6);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, LEVERUP, bytes4(d)));
        this.call(LEVERUP, VenueKind.LEVERUP, 0, d);
    }

    function test_RevertWhen_LeverUpRemoveMargin() public {
        vm.chainId(143);
        bytes memory d = abi.encodeWithSelector(
            0x938a562d, bytes32(uint256(1)), uint96(1e6), PerpsChecker.LeverUpOracle(new bytes[](0), new bytes[](0))
        );
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, LEVERUP, bytes4(d)));
        this.call(LEVERUP, VenueKind.LEVERUP, 0, d);
    }

    function test_LeverUpAddMarginAndClose() public {
        vm.chainId(143);
        IVenueChecker.Effects memory e = this.call(
            LEVERUP, VenueKind.LEVERUP, 0, abi.encodeWithSelector(0xe1379570, bytes32(uint256(1)), MONAD_USDC, uint96(5e6))
        );
        assertEq(e.pulls[0].amount, 5e6);
        e = this.call(LEVERUP, VenueKind.LEVERUP, 0, abi.encodeWithSelector(0x5177fd3b, bytes32(uint256(1))));
        assertEq(e.tokens[0], LVUSD);
        assertEq(e.meters.length, 0);
    }

    function test_RevertWhen_LeverUpCloseCarriesValue() public {
        vm.chainId(143);
        bytes memory d = abi.encodeWithSelector(0x5177fd3b, bytes32(uint256(1)));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, LEVERUP, bytes4(d)));
        this.call(LEVERUP, VenueKind.LEVERUP, 1, d);
    }

    function test_RevertWhen_LeverUpOnAnotherChain() public {
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, LEVERUP));
        this.call(LEVERUP, VenueKind.LEVERUP, 0, abi.encodeWithSelector(0x5177fd3b, bytes32(uint256(1))));
    }

    // --- Synthetix Exchange

    address constant SNX_DEPOSIT = 0xD62595c3c23B690BAEE0935e107A209Cb1Dbd37B;
    address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;

    function snx(address token, uint256 amount, address beneficiary, uint256 sub, address permitToken, bytes memory sig)
        internal
        pure
        returns (bytes memory)
    {
        PerpsChecker.SnxDeposit[] memory d = new PerpsChecker.SnxDeposit[](1);
        d[0] = PerpsChecker.SnxDeposit(
            token,
            amount,
            beneficiary,
            sub,
            PerpsChecker.SnxPermitDetails(
                PerpsChecker.SnxPermit(PerpsChecker.SnxTokenPermissions(permitToken, 0), 0, 0), sig
            )
        );
        return abi.encodeWithSelector(0xb5e45738, d);
    }

    function _tail(bytes memory data) internal pure returns (bytes memory out) {
        out = new bytes(data.length - 4);
        for (uint256 i; i < out.length; ++i) {
            out[i] = data[i + 4];
        }
    }

    /// The encoding matches a real deposit (tx 0x5d54…9c00): 4.1 USDC, no permit.
    function test_SynthetixEncodingMatchesARealDeposit() public pure {
        bytes memory real = hex"b5e45738000000000000000000000000000000000000000000000000000000000000002000000000000000000000000000000000000000000000000000000000000000010000000000000000000000000000000000000000000000000000000000000020000000000000000000000000a0b86991c6218b36c1d19d4a2e9eb0ce3606eb4800000000000000000000000000000000000000000000000000000000003e8fa0000000000000000000000000f9b171adce7795556b3c35465d22b96d23f2e76c000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000a0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000a00000000000000000000000000000000000000000000000000000000000000000";
        assertEq(
            snx(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48, 4_100_000, 0xf9b171adce7795556B3c35465d22B96D23f2e76C, 0, address(0), ""),
            real
        );
    }

    function test_SynthetixDepositSelectorMatchesItsAbi() public pure {
        assertEq(
            bytes4(keccak256("deposit((address,uint256,address,uint256,(((address,uint256),uint256,uint256),bytes))[])")),
            bytes4(0xb5e45738)
        );
    }

    function test_SynthetixDepositIsAnExactSpend() public {
        vm.chainId(1);
        IVenueChecker.Effects memory e =
            this.call(SNX_DEPOSIT, VenueKind.SYNTHETIX_DEPOSIT, 0, snx(USDT, 1000e6, account, 0, address(0), ""));
        assertEq(e.tokens[0], USDT);
        assertEq(e.pulls[0].spender, SNX_DEPOSIT);
        assertEq(e.pulls[0].amount, 1000e6);
        assertTrue(e.pulls[0].exact);
        assertEq(e.meters[0].token, USDT);
        assertEq(e.meters[0].amount, 1000e6);
    }

    function test_RevertWhen_SynthetixDepositsForSomeoneElse() public {
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(SNX_DEPOSIT, VenueKind.SYNTHETIX_DEPOSIT, 0, snx(USDT, 1e6, friend, 0, address(0), ""));
        // A sub-account ID could be someone else's.
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(SNX_DEPOSIT, VenueKind.SYNTHETIX_DEPOSIT, 0, snx(USDT, 1e6, account, 7, address(0), ""));
    }

    function test_RevertWhen_SynthetixPermitBatchOrValue() public {
        vm.chainId(1);
        bytes4 sel = 0xb5e45738;
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, SNX_DEPOSIT, sel));
        this.call(SNX_DEPOSIT, VenueKind.SYNTHETIX_DEPOSIT, 0, snx(USDT, 1e6, account, 0, USDT, hex"01"));
        PerpsChecker.SnxDeposit[] memory two = new PerpsChecker.SnxDeposit[](2);
        PerpsChecker.SnxDeposit[] memory one = abi.decode(_tail(snx(USDT, 1e6, account, 0, address(0), "")), (PerpsChecker.SnxDeposit[]));
        two[0] = one[0];
        two[1] = one[0];
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, SNX_DEPOSIT, sel));
        this.call(SNX_DEPOSIT, VenueKind.SYNTHETIX_DEPOSIT, 0, abi.encodeWithSelector(sel, two));
        bytes memory dep = snx(USDT, 1e6, account, 0, address(0), "");
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, SNX_DEPOSIT, sel));
        this.call(SNX_DEPOSIT, VenueKind.SYNTHETIX_DEPOSIT, 1, dep);
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, SNX_DEPOSIT));
        this.call(SNX_DEPOSIT, VenueKind.SYNTHETIX_DEPOSIT, 0, dep);
    }
}
