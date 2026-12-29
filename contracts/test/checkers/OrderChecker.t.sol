// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {OrderChecker} from "../../src/checkers/OrderChecker.sol";
import {VenueKind} from "../../src/VenueTable.sol";
import {IVenueChecker} from "../../src/checkers/IVenueChecker.sol";

contract OrderCheckerTest is Test {
    OrderChecker checker = new OrderChecker();
    address account = 0x50300F599A438dA7c43E82F820736145F52399D3;

    address constant POLY = 0xE111180000d2663C0091e4f400237545B87B996B;
    address constant LIMITLESS = 0x05c748E2f4DcDe0ec9Fa8DDc40DE6b867f923fa5;

    function poly() internal view returns (OrderChecker.PolyOrder memory) {
        return OrderChecker.PolyOrder(1, account, account, 77, 50e6, 100e6, 0, 3, 1766534400000, 0, 0);
    }

    function limitless() internal view returns (OrderChecker.LimitlessOrder memory) {
        return OrderChecker.LimitlessOrder(1, account, account, address(0), 77, 50e6, 100e6, 1767000000, 0, 0, 0, 3);
    }

    /// The same order hashed by Polymarket's exchange on Polygon:
    /// hashOrder(...) read with eth_call on 24 December 2026.
    function test_PolymarketHashMatchesTheExchange() public {
        vm.chainId(137);
        (bytes32 h, address token, uint256 amount) =
            checker.checkOrder(account, POLY, VenueKind.POLYMARKET_EXCHANGE, abi.encode(poly()));
        assertEq(h, 0xe9edf519aabb78f65968c66b94a29a3a8f4c7d369324b42c74ba3cf924e80e49);
        assertEq(token, 0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB);
        assertEq(amount, 50e6);
    }

    /// And by Limitless's exchange on Base.
    function test_LimitlessHashMatchesTheExchange() public {
        vm.chainId(8453);
        (bytes32 h, address token,) =
            checker.checkOrder(account, LIMITLESS, VenueKind.LIMITLESS_EXCHANGE, abi.encode(limitless()));
        assertEq(h, 0x1dbbbcfdc5f95d1682ab3c69fdb8722ee117d9c350d80cc90221c5e958930276);
        assertEq(token, 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913);
    }

    function test_RevertWhen_PolymarketOrderNotErc1271() public {
        vm.chainId(137);
        OrderChecker.PolyOrder memory o = poly();
        o.signatureType = 0;
        vm.expectRevert(abi.encodeWithSelector(OrderChecker.OrderRefused.selector, 2));
        checker.checkOrder(account, POLY, VenueKind.POLYMARKET_EXCHANGE, abi.encode(o));
    }

    function test_RevertWhen_PolymarketSells() public {
        vm.chainId(137);
        OrderChecker.PolyOrder memory o = poly();
        o.side = 1;
        vm.expectRevert(abi.encodeWithSelector(OrderChecker.OrderRefused.selector, 3));
        checker.checkOrder(account, POLY, VenueKind.POLYMARKET_EXCHANGE, abi.encode(o));
    }

    function test_RevertWhen_ExchangeOnAnotherChain() public {
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(OrderChecker.OrderRefused.selector, 1));
        checker.checkOrder(account, POLY, VenueKind.POLYMARKET_EXCHANGE, abi.encode(poly()));
    }

    /// A bid with an OpenSea-style fee item, hashed by Seaport 1.6 on Base
    /// with getOrderHash(...) on 24 December 2026; information() gave the
    /// domain separator.
    function test_SeaportHashMatchesSeaport() public {
        vm.chainId(8453);
        address weth = 0x4200000000000000000000000000000000000006;
        OrderChecker.SeaportOrder memory o;
        o.offerer = account;
        o.zone = 0x000056F7000000EcE9003ca63978907a00FFD100;
        o.offer = new OrderChecker.OfferItem[](1);
        o.offer[0] = OrderChecker.OfferItem(1, weth, 0, 1 ether, 1 ether);
        o.consideration = new OrderChecker.ConsiderationItem[](2);
        o.consideration[0] =
            OrderChecker.ConsiderationItem(2, 0x1111111111111111111111111111111111111111, 42, 1, 1, account);
        o.consideration[1] = OrderChecker.ConsiderationItem(
            1, weth, 0, 0.025 ether, 0.025 ether, 0x0000a26b00c1F0DF003000390027140000fAa719
        );
        o.orderType = 2;
        o.startTime = 1767000000;
        o.endTime = 1767600000;
        o.salt = 7;
        o.conduitKey = 0x0000007b02230091a7ed01230072f7006a004d60a8d4e71d599b8104250f0000;
        (bytes32 h, address token, uint256 amount) =
            checker.checkOrder(account, checker.SEAPORT(), VenueKind.SEAPORT, abi.encode(o));
        bytes32 domain = 0x1965c52d779fea3b2c530bc1bbedc135c9671ade2fa4748307d92dbcdb47b2e0;
        bytes32 orderHash = 0x990882e0341ab860301be392c1dc89aad2bef50d256b8e9c363482ac45abf6a1;
        assertEq(h, keccak256(abi.encodePacked(hex"1901", domain, orderHash)));
        assertEq(token, weth);
        assertEq(amount, 1 ether);
    }

    // --- PancakeSwap Prediction

    address constant PCS_BTC = 0x48781a7d35f6137a9135Bbb984AF65fd6AB25618;
    address constant PCS_BNB = 0x18B2A687610328590Bc8F2e5fEdDe3b582A49cdA;
    IVenueChecker.Perps noPerps;

    function predict(address target, uint256 value, bytes memory data) internal view returns (IVenueChecker.Effects memory) {
        return checker.check(0, account, target, VenueKind.PANCAKE_PREDICTION, value, data, noPerps);
    }

    function test_PredictionBetMetersTheBnb() public {
        vm.chainId(56);
        IVenueChecker.Effects memory e = predict(PCS_BTC, 0.01 ether, abi.encodeWithSelector(0x57fb096f, 7));
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 0.01 ether);
        e = predict(PCS_BTC, 0.02 ether, abi.encodeWithSelector(0xaa6b873a, 7));
        assertEq(e.meters[0].amount, 0.02 ether);
    }

    function test_PredictionClaim() public {
        vm.chainId(56);
        uint256[] memory epochs = new uint256[](2);
        IVenueChecker.Effects memory e = predict(PCS_BTC, 0, abi.encodeWithSelector(0x6ba4c138, epochs));
        assertEq(e.meters.length, 0);
    }

    function test_RevertWhen_PredictionBnbMarket() public {
        vm.chainId(56);
        bytes memory d = abi.encodeWithSelector(0x57fb096f, 7);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, PCS_BNB, bytes4(d)));
        predict(PCS_BNB, 0.01 ether, d);
    }

    function test_RevertWhen_PredictionAdminCall() public {
        vm.chainId(56);
        bytes memory d = abi.encodeWithSignature("claimTreasury()");
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, PCS_BTC, bytes4(d)));
        predict(PCS_BTC, 0, d);
    }

    function test_RevertWhen_PredictionBetWithoutValueOrOnAnotherChain() public {
        vm.chainId(56);
        bytes memory d = abi.encodeWithSelector(0x57fb096f, 7);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, PCS_BTC, bytes4(d)));
        predict(PCS_BTC, 0, d);
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, PCS_BTC, bytes4(d)));
        predict(PCS_BTC, 0.01 ether, d);
    }

    function test_RevertWhen_PredictionOrderRegistered() public {
        vm.expectRevert(abi.encodeWithSelector(OrderChecker.OrderRefused.selector, 1));
        checker.checkOrder(account, PCS_BTC, VenueKind.PANCAKE_PREDICTION, "");
    }
}
