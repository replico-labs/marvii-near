// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {SwapChecker} from "../../src/checkers/SwapChecker.sol";
import {IVenueChecker} from "../../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../../src/VenueTable.sol";

contract SwapCheckerTest is Test {
    SwapChecker checker = new SwapChecker();
    address account = makeAddr("account");
    address friend = makeAddr("friend");
    IVenueChecker.Perps noPerps;

    address constant ETH_MARKER = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    address constant CURVE_ROUTER = 0x45312ea0eFf7E09C83CBE249fa1d7598c4C8cd4e;
    address constant THREE_POOL = 0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7;
    address constant STETH_POOL = 0xDC24316b9AE028F1497c275EB9192a3Ea0f67022;
    address constant DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;

    address constant AERO_ROUTER = 0xcF77a3Ba9A5CA399B7c97c74d54e5b1Beb874E43;
    address constant AERO_FACTORY = 0x420DD381b31aEf6683db6B902084cB0FFECe40Da;
    address constant SLIP_ROUTER = 0x698Cb2b6dd822994581fEa6eA4Fc755d1363A92F;
    address constant BASE_WETH = 0x4200000000000000000000000000000000000006;
    address constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    address constant LFJ_ROUTER = 0x18556DA13313f3532c54711497A8FedAC273220E;
    address constant FUJI_WAVAX = 0xd00ae08403B9bbb9124bB305C09058E32C39A48c;
    address constant FUJI_USDC = 0x5425890298aed601595a70AB815c96711a31Bc65;

    address constant TEMPO_DEX = 0xDEc0000000000000000000000000000000000000;
    address constant PATH_USD = 0x20C0000000000000000000000000000000000000;
    address constant OUSD = 0x20c0000000000000000000006a37DA5C996874BE;

    function check(address target, uint8 kind, uint256 value, bytes memory data)
        internal
        view
        returns (IVenueChecker.Effects memory)
    {
        return checker.check(0, account, target, kind, value, data, noPerps);
    }

    // --- Curve

    function curveRoute(address a, address pool, address b)
        internal
        pure
        returns (address[11] memory r, uint256[5][5] memory p)
    {
        r[0] = a;
        r[1] = pool;
        r[2] = b;
        p[0] = [uint256(0), 1, 1, 1, 3];
    }

    function test_CurveSwapOnAListedPool() public {
        vm.chainId(1);
        (address[11] memory r, uint256[5][5] memory p) = curveRoute(DAI, THREE_POOL, USDC);
        IVenueChecker.Effects memory e = check(
            CURVE_ROUTER,
            VenueKind.CURVE_ROUTER,
            0,
            abi.encodeWithSelector(0xc872a3c5, r, p, uint256(100e18), uint256(99e6), [address(0), address(0), address(0), address(0), address(0)], account)
        );
        assertEq(e.pulls[0].spender, CURVE_ROUTER);
        assertEq(e.pulls[0].token, DAI);
        assertEq(e.pulls[0].amount, 100e18);
        assertEq(e.tokens[1], USDC);
    }

    function test_CurveNativeIn() public {
        vm.chainId(1);
        (address[11] memory r, uint256[5][5] memory p) = curveRoute(ETH_MARKER, STETH_POOL, STETH);
        IVenueChecker.Effects memory e =
            check(CURVE_ROUTER, VenueKind.CURVE_ROUTER, 1 ether, abi.encodeWithSelector(0x371dc447, r, p, 1 ether, 0));
        assertEq(e.tokens[0], address(0));
        assertEq(e.meters[0].amount, 1 ether);
        assertEq(e.pulls.length, 0);
    }

    function test_RevertWhen_CurvePoolNotListed() public {
        vm.chainId(1);
        (address[11] memory r, uint256[5][5] memory p) = curveRoute(DAI, friend, USDC);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, friend));
        check(CURVE_ROUTER, VenueKind.CURVE_ROUTER, 0, abi.encodeWithSelector(0x371dc447, r, p, 1, 0));
    }

    function test_RevertWhen_CurveReceiverIsSomeoneElse() public {
        vm.chainId(1);
        (address[11] memory r, uint256[5][5] memory p) = curveRoute(DAI, THREE_POOL, USDC);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(
            CURVE_ROUTER,
            VenueKind.CURVE_ROUTER,
            0,
            abi.encodeWithSelector(0xc872a3c5, r, p, uint256(1), uint256(0), [address(0), address(0), address(0), address(0), address(0)], friend)
        );
    }

    function test_RevertWhen_CurveZapSwapType() public {
        vm.chainId(1);
        (address[11] memory r, uint256[5][5] memory p) = curveRoute(DAI, THREE_POOL, USDC);
        p[0][2] = 4; // add_liquidity
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, THREE_POOL, bytes4(0)));
        check(CURVE_ROUTER, VenueKind.CURVE_ROUTER, 0, abi.encodeWithSelector(0x371dc447, r, p, 1, 0));
    }

    function test_RevertWhen_CurveRouteHasTrailingEntries() public {
        vm.chainId(1);
        (address[11] memory r, uint256[5][5] memory p) = curveRoute(DAI, THREE_POOL, USDC);
        r[4] = friend; // a token after the last pool, which the router would ignore
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, CURVE_ROUTER, bytes4(0x371dc447)));
        check(CURVE_ROUTER, VenueKind.CURVE_ROUTER, 0, abi.encodeWithSelector(0x371dc447, r, p, 1, 0));
    }

    // --- Aerodrome

    function aeroRoutes(address factory) internal pure returns (SwapChecker.Route[] memory r) {
        r = new SwapChecker.Route[](1);
        r[0] = SwapChecker.Route(BASE_WETH, BASE_USDC, false, factory);
    }

    function test_AerodromeDefaultFactory() public {
        vm.chainId(8453);
        IVenueChecker.Effects memory e = check(
            AERO_ROUTER,
            VenueKind.SOLIDLY_ROUTER,
            0,
            abi.encodeWithSelector(0xcac88ea9, 1 ether, uint256(1), aeroRoutes(address(0)), account, block.timestamp)
        );
        assertEq(e.pulls[0].token, BASE_WETH);
        e = check(
            AERO_ROUTER,
            VenueKind.SOLIDLY_ROUTER,
            0,
            abi.encodeWithSelector(0xcac88ea9, 1 ether, uint256(1), aeroRoutes(AERO_FACTORY), account, block.timestamp)
        );
        assertEq(e.meters[0].amount, 1 ether);
    }

    function test_RevertWhen_AerodromeOtherFactory() public {
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, friend));
        check(
            AERO_ROUTER,
            VenueKind.SOLIDLY_ROUTER,
            0,
            abi.encodeWithSelector(0xcac88ea9, 1 ether, uint256(1), aeroRoutes(friend), account, block.timestamp)
        );
    }

    function test_RevertWhen_AerodromePaysSomeoneElse() public {
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(
            AERO_ROUTER,
            VenueKind.SOLIDLY_ROUTER,
            0,
            abi.encodeWithSelector(0xcac88ea9, 1 ether, uint256(1), aeroRoutes(address(0)), friend, block.timestamp)
        );
    }

    function test_AerodromeNativeIn() public {
        vm.chainId(8453);
        IVenueChecker.Effects memory e = check(
            AERO_ROUTER,
            VenueKind.SOLIDLY_ROUTER,
            0.5 ether,
            abi.encodeWithSelector(0x903638a4, uint256(1), aeroRoutes(address(0)), account, block.timestamp)
        );
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 0.5 ether);
    }

    function test_RevertWhen_AerodromeUnsafeSwap() public {
        vm.chainId(8453);
        bytes memory d = abi.encodeWithSignature(
            "UNSAFE_swapExactTokensForTokens(uint256[],(address,address,bool,address)[],address,uint256)",
            new uint256[](0),
            aeroRoutes(address(0)),
            account,
            block.timestamp
        );
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, AERO_ROUTER, bytes4(d)));
        check(AERO_ROUTER, VenueKind.SOLIDLY_ROUTER, 0, d);
    }

    // --- Slipstream

    function test_SlipstreamExactInputSingle() public {
        vm.chainId(8453);
        SwapChecker.SlipSingle memory p =
            SwapChecker.SlipSingle(BASE_USDC, BASE_WETH, 100, account, block.timestamp, 100e6, 1, 0);
        IVenueChecker.Effects memory e = check(SLIP_ROUTER, VenueKind.SLIPSTREAM_ROUTER, 0, abi.encodeWithSelector(0xa026383e, p));
        assertEq(e.pulls[0].token, BASE_USDC);
        assertTrue(e.pulls[0].exact);
        assertEq(e.tokens.length, 2);
    }

    function test_SlipstreamExactOutputLeavesAReset() public {
        vm.chainId(8453);
        SwapChecker.SlipSingle memory p =
            SwapChecker.SlipSingle(BASE_USDC, BASE_WETH, 100, account, block.timestamp, 1 ether, 4000e6, 0);
        IVenueChecker.Effects memory e = check(SLIP_ROUTER, VenueKind.SLIPSTREAM_ROUTER, 0, abi.encodeWithSelector(0xc714e838, p));
        assertEq(e.pulls[0].amount, 4000e6);
        assertFalse(e.pulls[0].exact);
    }

    function test_SlipstreamNativeIn() public {
        vm.chainId(8453);
        SwapChecker.SlipSingle memory p =
            SwapChecker.SlipSingle(BASE_WETH, BASE_USDC, 100, account, block.timestamp, 1 ether, 1, 0);
        IVenueChecker.Effects memory e =
            check(SLIP_ROUTER, VenueKind.SLIPSTREAM_ROUTER, 1 ether, abi.encodeWithSelector(0xa026383e, p));
        assertEq(e.meters[0].token, address(0));
        assertEq(e.pulls.length, 0);
    }

    function test_RevertWhen_SlipstreamPaysSomeoneElse() public {
        vm.chainId(8453);
        SwapChecker.SlipSingle memory p =
            SwapChecker.SlipSingle(BASE_USDC, BASE_WETH, 100, friend, block.timestamp, 100e6, 1, 0);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(SLIP_ROUTER, VenueKind.SLIPSTREAM_ROUTER, 0, abi.encodeWithSelector(0xa026383e, p));
    }

    function test_RevertWhen_SlipstreamMulticall() public {
        vm.chainId(8453);
        bytes memory d = abi.encodeWithSignature("multicall(bytes[])", new bytes[](0));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, SLIP_ROUTER, bytes4(d)));
        check(SLIP_ROUTER, VenueKind.SLIPSTREAM_ROUTER, 0, d);
    }

    // --- LFJ (Fuji)

    function lbPath() internal pure returns (SwapChecker.LbPath memory p) {
        p.pairBinSteps = new uint256[](1);
        p.pairBinSteps[0] = 20;
        p.versions = new uint8[](1);
        p.versions[0] = 3;
        p.tokenPath = new address[](2);
        p.tokenPath[0] = FUJI_WAVAX;
        p.tokenPath[1] = FUJI_USDC;
    }

    function test_LfjExactIn() public {
        vm.chainId(43113);
        IVenueChecker.Effects memory e = check(
            LFJ_ROUTER,
            VenueKind.LFJ_ROUTER,
            0,
            abi.encodeWithSelector(0x2a443fae, 1 ether, uint256(1), lbPath(), account, block.timestamp)
        );
        assertEq(e.pulls[0].token, FUJI_WAVAX);
        assertEq(e.pulls[0].spender, LFJ_ROUTER);
    }

    function test_LfjNativeIn() public {
        vm.chainId(43113);
        IVenueChecker.Effects memory e = check(
            LFJ_ROUTER,
            VenueKind.LFJ_ROUTER,
            2 ether,
            abi.encodeWithSelector(0xb066ea7c, uint256(1), lbPath(), account, block.timestamp)
        );
        assertEq(e.meters[0].amount, 2 ether);
    }

    function test_RevertWhen_LfjPaysSomeoneElse() public {
        vm.chainId(43113);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(
            LFJ_ROUTER,
            VenueKind.LFJ_ROUTER,
            0,
            abi.encodeWithSelector(0x2a443fae, 1 ether, uint256(1), lbPath(), friend, block.timestamp)
        );
    }

    function test_RevertWhen_LfjRouterNotOnThisChain() public {
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, LFJ_ROUTER));
        check(
            LFJ_ROUTER,
            VenueKind.LFJ_ROUTER,
            0,
            abi.encodeWithSelector(0x2a443fae, 1 ether, uint256(1), lbPath(), account, block.timestamp)
        );
    }

    // --- PSM3 and Tempo

    function test_Psm3ExactIn() public {
        address psm = 0x1601843c5E9bC251A3272907010AFa41Fa18347E;
        IVenueChecker.Effects memory e = check(
            psm,
            VenueKind.PSM3,
            0,
            abi.encodeWithSelector(0x1a019e37, BASE_USDC, friend, uint256(10e6), uint256(9e18), account, uint256(0))
        );
        assertEq(e.pulls[0].amount, 10e6);
        assertEq(e.tokens[1], friend);
    }

    function test_RevertWhen_Psm3PaysSomeoneElse() public {
        address psm = 0x1601843c5E9bC251A3272907010AFa41Fa18347E;
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(
            psm,
            VenueKind.PSM3,
            0,
            abi.encodeWithSelector(0x1a019e37, BASE_USDC, BASE_USDC, uint256(10e6), uint256(9e18), friend, uint256(0))
        );
    }

    function test_TempoDexSwap() public {
        IVenueChecker.Effects memory e = check(
            TEMPO_DEX,
            VenueKind.TEMPO_DEX,
            0,
            abi.encodeWithSelector(0xf8856c0f, PATH_USD, OUSD, uint128(5e6), uint128(4.9e6))
        );
        assertEq(e.pulls[0].spender, TEMPO_DEX);
        assertEq(e.pulls[0].amount, 5e6);
        assertEq(e.tokens[1], OUSD);
    }

    function test_RevertWhen_TempoDexOrder() public {
        bytes memory d = abi.encodeWithSignature("place(address,uint128,bool,int16)", PATH_USD, uint128(1), true, int16(0));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, TEMPO_DEX, bytes4(d)));
        check(TEMPO_DEX, VenueKind.TEMPO_DEX, 0, d);
    }

    // --- Algebra (Camelot on Arbitrum, QuickSwap on Polygon)

    address constant CAMELOT_V3 = 0x1F721E2E82F6676FCE4eA07A5958cF098D339e18;
    address constant CAMELOT_V4 = 0x4ee15342d6Deb297c3A2aA7CFFd451f788675F53;
    address constant ARB_WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address constant ARB_USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;

    function test_AlgebraV19ExactInputSingle() public {
        vm.chainId(42161);
        SwapChecker.AlgSingle memory p = SwapChecker.AlgSingle(ARB_USDC, ARB_WETH, account, block.timestamp, 100e6, 1, 0);
        IVenueChecker.Effects memory e = check(CAMELOT_V3, VenueKind.ALGEBRA_ROUTER, 0, abi.encodeWithSelector(0xbc651188, p));
        assertEq(e.pulls[0].token, ARB_USDC);
        assertEq(e.pulls[0].amount, 100e6);
        assertTrue(e.pulls[0].exact);
        assertEq(e.tokens.length, 2);
    }

    function test_AlgebraV19ExactOutputSingleLeavesAReset() public {
        vm.chainId(42161);
        SwapChecker.AlgOutSingle memory p =
            SwapChecker.AlgOutSingle(ARB_USDC, ARB_WETH, 0, account, block.timestamp, 1 ether, 4000e6, 0);
        IVenueChecker.Effects memory e = check(CAMELOT_V3, VenueKind.ALGEBRA_ROUTER, 0, abi.encodeWithSelector(0xdb3e2198, p));
        assertEq(e.pulls[0].amount, 4000e6);
        assertFalse(e.pulls[0].exact);
    }

    function test_AlgebraIntegralExactInputSingle() public {
        vm.chainId(42161);
        SwapChecker.IntSingle memory p =
            SwapChecker.IntSingle(ARB_USDC, ARB_WETH, address(0), account, block.timestamp, 100e6, 1, 0);
        IVenueChecker.Effects memory e = check(CAMELOT_V4, VenueKind.ALGEBRA_ROUTER, 0, abi.encodeWithSelector(0x1679c792, p));
        assertEq(e.pulls[0].token, ARB_USDC);
        assertTrue(e.pulls[0].exact);
    }

    function test_AlgebraIntegralPath() public {
        vm.chainId(42161);
        SwapChecker.SlipPath memory p = SwapChecker.SlipPath(
            abi.encodePacked(ARB_USDC, address(0), ARB_WETH), account, block.timestamp, 100e6, 1
        );
        IVenueChecker.Effects memory e = check(CAMELOT_V4, VenueKind.ALGEBRA_ROUTER, 0, abi.encodeWithSelector(0xc04b8d59, p));
        assertEq(e.pulls[0].token, ARB_USDC);
        assertEq(e.tokens.length, 2);
    }

    function test_AlgebraExactOutputPathPullsTheLastToken() public {
        vm.chainId(42161);
        SwapChecker.SlipPath memory p =
            SwapChecker.SlipPath(abi.encodePacked(ARB_WETH, ARB_USDC), account, block.timestamp, 1 ether, 4000e6);
        IVenueChecker.Effects memory e = check(CAMELOT_V3, VenueKind.ALGEBRA_ROUTER, 0, abi.encodeWithSelector(0xf28c0498, p));
        assertEq(e.pulls[0].token, ARB_USDC);
        assertEq(e.pulls[0].amount, 4000e6);
        assertFalse(e.pulls[0].exact);
    }

    function test_AlgebraNativeIn() public {
        vm.chainId(42161);
        SwapChecker.AlgSingle memory p = SwapChecker.AlgSingle(ARB_WETH, ARB_USDC, account, block.timestamp, 1 ether, 1, 0);
        IVenueChecker.Effects memory e =
            check(CAMELOT_V3, VenueKind.ALGEBRA_ROUTER, 1 ether, abi.encodeWithSelector(0xbc651188, p));
        assertEq(e.meters[0].token, address(0));
        assertEq(e.pulls.length, 0);
    }

    function test_RevertWhen_AlgebraNativeOnExactOutput() public {
        vm.chainId(42161);
        SwapChecker.AlgOutSingle memory p =
            SwapChecker.AlgOutSingle(ARB_WETH, ARB_USDC, 0, account, block.timestamp, 1000e6, 1 ether, 0);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, CAMELOT_V3, bytes4(0xdb3e2198)));
        check(CAMELOT_V3, VenueKind.ALGEBRA_ROUTER, 1 ether, abi.encodeWithSelector(0xdb3e2198, p));
    }

    function test_RevertWhen_AlgebraPaysSomeoneElse() public {
        vm.chainId(42161);
        SwapChecker.AlgSingle memory p = SwapChecker.AlgSingle(ARB_USDC, ARB_WETH, friend, block.timestamp, 100e6, 1, 0);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(CAMELOT_V3, VenueKind.ALGEBRA_ROUTER, 0, abi.encodeWithSelector(0xbc651188, p));
    }

    function test_RevertWhen_AlgebraCustomPoolDeployer() public {
        vm.chainId(42161);
        SwapChecker.IntSingle memory p =
            SwapChecker.IntSingle(ARB_USDC, ARB_WETH, friend, account, block.timestamp, 100e6, 1, 0);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, CAMELOT_V4, bytes4(0x1679c792)));
        check(CAMELOT_V4, VenueKind.ALGEBRA_ROUTER, 0, abi.encodeWithSelector(0x1679c792, p));
    }

    function test_RevertWhen_AlgebraPathCustomPoolDeployer() public {
        vm.chainId(42161);
        SwapChecker.SlipPath memory p =
            SwapChecker.SlipPath(abi.encodePacked(ARB_USDC, friend, ARB_WETH), account, block.timestamp, 100e6, 1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, address(0), bytes4(0)));
        check(CAMELOT_V4, VenueKind.ALGEBRA_ROUTER, 0, abi.encodeWithSelector(0xc04b8d59, p));
    }

    function test_RevertWhen_AlgebraV19SelectorOnIntegral() public {
        vm.chainId(42161);
        SwapChecker.AlgSingle memory p = SwapChecker.AlgSingle(ARB_USDC, ARB_WETH, account, block.timestamp, 100e6, 1, 0);
        bytes memory d = abi.encodeWithSelector(0xbc651188, p);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, CAMELOT_V4, bytes4(d)));
        check(CAMELOT_V4, VenueKind.ALGEBRA_ROUTER, 0, d);
    }

    function test_RevertWhen_AlgebraMulticallOrSweep() public {
        vm.chainId(42161);
        bytes memory d = abi.encodeWithSignature("multicall(bytes[])", new bytes[](0));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, CAMELOT_V3, bytes4(d)));
        check(CAMELOT_V3, VenueKind.ALGEBRA_ROUTER, 0, d);
        d = abi.encodeWithSignature("sweepToken(address,uint256,address)", ARB_USDC, 0, account);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, CAMELOT_V3, bytes4(d)));
        check(CAMELOT_V3, VenueKind.ALGEBRA_ROUTER, 0, d);
    }

    function test_RevertWhen_AlgebraRouterOnAnotherChain() public {
        vm.chainId(137);
        SwapChecker.AlgSingle memory p = SwapChecker.AlgSingle(ARB_USDC, ARB_WETH, account, block.timestamp, 100e6, 1, 0);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, CAMELOT_V3));
        check(CAMELOT_V3, VenueKind.ALGEBRA_ROUTER, 0, abi.encodeWithSelector(0xbc651188, p));
    }

    // --- WOOFi

    address constant WOO_ROUTER = 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7;
    address constant EEEE = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    function wooSwap(address from, address to, uint256 amount, address recipient, address rebateTo)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeWithSelector(0x7dc20382, from, to, amount, 1, recipient, rebateTo);
    }

    function test_WoofiSwap() public {
        vm.chainId(42161);
        IVenueChecker.Effects memory e =
            check(WOO_ROUTER, VenueKind.WOOFI_ROUTER, 0, wooSwap(ARB_USDC, ARB_WETH, 100e6, account, address(0)));
        assertEq(e.pulls[0].spender, WOO_ROUTER);
        assertEq(e.pulls[0].token, ARB_USDC);
        assertEq(e.pulls[0].amount, 100e6);
        assertEq(e.tokens.length, 2);
    }

    function test_WoofiNativeInAndOut() public {
        vm.chainId(42161);
        IVenueChecker.Effects memory e =
            check(WOO_ROUTER, VenueKind.WOOFI_ROUTER, 1 ether, wooSwap(EEEE, ARB_USDC, 1 ether, account, account));
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 1 ether);
        assertEq(e.pulls.length, 0);
        e = check(WOO_ROUTER, VenueKind.WOOFI_ROUTER, 0, wooSwap(ARB_USDC, EEEE, 100e6, account, address(0)));
        assertEq(e.tokens[1], address(0));
    }

    function test_RevertWhen_WoofiPaysSomeoneElse() public {
        vm.chainId(42161);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(WOO_ROUTER, VenueKind.WOOFI_ROUTER, 0, wooSwap(ARB_USDC, ARB_WETH, 100e6, friend, address(0)));
    }

    function test_RevertWhen_WoofiRebateToSomeoneElse() public {
        vm.chainId(42161);
        bytes memory d = wooSwap(ARB_USDC, ARB_WETH, 100e6, account, friend);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, WOO_ROUTER, bytes4(d)));
        check(WOO_ROUTER, VenueKind.WOOFI_ROUTER, 0, d);
    }

    function test_RevertWhen_WoofiNativeValueDiffers() public {
        vm.chainId(42161);
        bytes memory d = wooSwap(EEEE, ARB_USDC, 1 ether, account, address(0));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, WOO_ROUTER, bytes4(d)));
        check(WOO_ROUTER, VenueKind.WOOFI_ROUTER, 2 ether, d);
    }

    function test_RevertWhen_WoofiExternalSwap() public {
        vm.chainId(42161);
        bytes memory d = abi.encodeWithSignature(
            "externalSwap(address,address,address,address,uint256,uint256,address,bytes)",
            friend, friend, ARB_USDC, ARB_WETH, 100e6, 1, account, ""
        );
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, WOO_ROUTER, bytes4(d)));
        check(WOO_ROUTER, VenueKind.WOOFI_ROUTER, 0, d);
    }

    function test_RevertWhen_WoofiOnEthereum() public {
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, WOO_ROUTER));
        check(WOO_ROUTER, VenueKind.WOOFI_ROUTER, 0, wooSwap(ARB_USDC, ARB_WETH, 100e6, account, address(0)));
    }

    // --- Mento (Polygon)

    address constant MENTO = 0x1Eb1D6692057949D6129ee7742C53be019b22408;
    address constant P_USDC = 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359;
    address constant USDM = 0xBC69212B8E4d445b2307C9D32dD68E2A4Df00115;
    address constant EURM = 0x4D502d735B4C574B487Ed641ae87cEaE884731C7;

    function mentoSwap(SwapChecker.MentoRoute[] memory r, address to) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(0x3375aa2a, 100e6, 1, r, to, type(uint256).max);
    }

    function twoHops() internal pure returns (SwapChecker.MentoRoute[] memory r) {
        r = new SwapChecker.MentoRoute[](2);
        r[0] = SwapChecker.MentoRoute(P_USDC, USDM, address(0));
        r[1] = SwapChecker.MentoRoute(USDM, EURM, address(0));
    }

    function test_MentoTwoHops() public {
        vm.chainId(137);
        IVenueChecker.Effects memory e = check(MENTO, VenueKind.MENTO_ROUTER, 0, mentoSwap(twoHops(), account));
        assertEq(e.pulls[0].spender, MENTO);
        assertEq(e.pulls[0].token, P_USDC);
        assertEq(e.pulls[0].amount, 100e6);
        assertTrue(e.pulls[0].exact);
        assertEq(e.tokens[e.tokens.length - 1], EURM);
    }

    function test_RevertWhen_MentoPaysSomeoneElse() public {
        vm.chainId(137);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(MENTO, VenueKind.MENTO_ROUTER, 0, mentoSwap(twoHops(), friend));
    }

    function test_RevertWhen_MentoOtherFactoryOrBrokenChain() public {
        vm.chainId(137);
        SwapChecker.MentoRoute[] memory r = twoHops();
        r[1].factory = friend;
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, MENTO, bytes4(0x3375aa2a)));
        check(MENTO, VenueKind.MENTO_ROUTER, 0, mentoSwap(r, account));
        r = twoHops();
        r[1].from = P_USDC;
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, MENTO, bytes4(0x3375aa2a)));
        check(MENTO, VenueKind.MENTO_ROUTER, 0, mentoSwap(r, account));
    }

    function test_RevertWhen_MentoLiquidityValueOrOtherChain() public {
        vm.chainId(137);
        bytes memory d = abi.encodeWithSignature(
            "removeLiquidity(address,address,uint256,uint256,uint256,address,uint256)",
            P_USDC, USDM, 1, 0, 0, account, 1
        );
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, MENTO, bytes4(d)));
        check(MENTO, VenueKind.MENTO_ROUTER, 0, d);
        d = mentoSwap(twoHops(), account);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, MENTO, bytes4(d)));
        check(MENTO, VenueKind.MENTO_ROUTER, 1, d);
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, MENTO));
        check(MENTO, VenueKind.MENTO_ROUTER, 0, d);
    }

    // --- Kuru

    address constant KURU_CORE = 0x264123a9B96Cc1193944cC25C188f1bD3dFa670e;
    address constant KURU_MON = 0xc9dE998e272d59a19CEA3783C8dd44f87A86405D;
    address constant KURU_WETH = 0x8121EE960066e4344A213F9aC7502395502aEe7a;
    address constant MONAD_USDC = 0x754704Bc059F8C67012fEd69BC8A327a5aafb603;

    function test_KuruSelectorsMatchItsAbi() public pure {
        assertEq(bytes4(keccak256("deposit(address,address,uint256)")), bytes4(0x8340f549));
        assertEq(bytes4(keccak256("withdraw(uint40,address,uint256,address)")), bytes4(0x67f3e6c3));
        assertEq(bytes4(keccak256("swap(uint40,bool,uint128,uint128,uint64)")), bytes4(0x9d49a2c5));
        assertEq(bytes4(keccak256("cancelAllOrders(uint40)")), bytes4(0xfbe0be54));
        assertEq(
            bytes4(keccak256("batch(uint40,(uint8,uint96,uint32,uint8,uint8,uint32)[],uint8[])")), bytes4(0x0a7e0c6f)
        );
    }

    function kuruBatch(SwapChecker.KuruOrder[] memory orders, uint8[] memory cancels)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeWithSelector(0x0a7e0c6f, uint40(1053), orders, cancels);
    }

    function kuruOrders(uint8 side, uint96 qty, uint32 price) internal pure returns (SwapChecker.KuruOrder[] memory o) {
        o = new SwapChecker.KuruOrder[](1);
        o[0] = SwapChecker.KuruOrder(side, qty, price, 0, 1, 0);
    }

    function test_KuruLimitOrdersMeterWhatTheyLock() public {
        vm.chainId(143);
        // Buy 1,000 MON at 0.02 USDC (precision 1e10 size, 1e8 price): 20 USDC
        // plus 0.1% for the maker fee. On a fork this order locked 20.003 USDC.
        IVenueChecker.Effects memory e =
            check(KURU_MON, VenueKind.KURU_BOOK, 0, kuruBatch(kuruOrders(0, 1e13, 2e6), new uint8[](0)));
        assertEq(e.meters.length, 1);
        assertEq(e.meters[0].token, MONAD_USDC);
        assertEq(e.meters[0].amount, 20e6 + 20e3 + 1);
        assertEq(e.pulls.length, 0);
        // Sell 2 MON: locks 2 MON (size precision 1e10, 18 decimals).
        e = check(KURU_MON, VenueKind.KURU_BOOK, 0, kuruBatch(kuruOrders(1, 2e10, 4e9), new uint8[](0)));
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 2 ether);
        // cbBTC/USDC: size precision 1e8 and 8 decimals; price precision 1e3.
        e = check(
            0xAE8E0cf4A9ff696b5f6EC0B1339200EB4c09E422,
            VenueKind.KURU_BOOK,
            0,
            kuruBatch(kuruOrders(1, 1e6, 1e8), new uint8[](0))
        );
        assertEq(e.meters[0].amount, 1e6);
        // A buy of 0.01 BTC at 100,000 is 1,000 USDC.
        e = check(
            0xAE8E0cf4A9ff696b5f6EC0B1339200EB4c09E422,
            VenueKind.KURU_BOOK,
            0,
            kuruBatch(kuruOrders(0, 1e6, 1e8), new uint8[](0))
        );
        assertEq(e.meters[0].amount, 1000e6 + 1e6 + 1);
    }

    function test_KuruBatchSumsBuysAndSellsAndFreesCancels() public {
        vm.chainId(143);
        SwapChecker.KuruOrder[] memory o = new SwapChecker.KuruOrder[](3);
        o[0] = SwapChecker.KuruOrder(0, 1e13, 2e6, 0, 1, 0); // 20 USDC
        o[1] = SwapChecker.KuruOrder(0, 1e13, 3e6, 1, 0, 0); // 30 USDC, IOC
        o[2] = SwapChecker.KuruOrder(1, 3e10, 4e6, 2, 0, 0); // 3 MON, FOK
        uint8[] memory c = new uint8[](2);
        c[0] = 4;
        c[1] = 9;
        IVenueChecker.Effects memory e = check(KURU_MON, VenueKind.KURU_BOOK, 0, kuruBatch(o, c));
        assertEq(e.meters.length, 2);
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 3 ether);
        assertEq(e.meters[1].token, MONAD_USDC);
        assertEq(e.meters[1].amount, (20e6 + 20e3 + 1) + (30e6 + 30e3 + 1));
        // Cancels alone are free.
        e = check(KURU_MON, VenueKind.KURU_BOOK, 0, kuruBatch(new SwapChecker.KuruOrder[](0), c));
        assertEq(e.meters.length, 0);
        assertEq(e.tokens.length, 2);
    }

    function test_RevertWhen_KuruBatchIsMalformedOrUsesAnotherOverload() public {
        vm.chainId(143);
        uint8[] memory none = new uint8[](0);
        SwapChecker.KuruOrder[] memory o = kuruOrders(2, 1e10, 1e6); // side 2
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_MON, bytes4(0x0a7e0c6f)));
        check(KURU_MON, VenueKind.KURU_BOOK, 0, kuruBatch(o, none));
        o = kuruOrders(0, 0, 1e6); // zero size
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_MON, bytes4(0x0a7e0c6f)));
        check(KURU_MON, VenueKind.KURU_BOOK, 0, kuruBatch(o, none));
        o = kuruOrders(0, 1e10, 1e6);
        o[0].tif = 3;
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_MON, bytes4(0x0a7e0c6f)));
        check(KURU_MON, VenueKind.KURU_BOOK, 0, kuruBatch(o, none));
        o = new SwapChecker.KuruOrder[](17);
        for (uint256 i; i < 17; ++i) {
            o[i] = SwapChecker.KuruOrder(1, 1e10, 1e6, 0, 0, 0);
        }
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_MON, bytes4(0x0a7e0c6f)));
        check(KURU_MON, VenueKind.KURU_BOOK, 0, kuruBatch(o, none));
        // The builder-fee overload has its own selector.
        bytes memory builder = abi.encodeWithSignature(
            "batch(uint40,(uint8,uint96,uint32,uint8,uint8,uint32)[],uint8[],(address,uint32))",
            uint40(1),
            kuruOrders(1, 1e10, 1e6),
            none,
            makeAddr("b"),
            uint32(100)
        );
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_MON, bytes4(builder)));
        check(KURU_MON, VenueKind.KURU_BOOK, 0, builder);
        // Native value is refused.
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_MON, bytes4(0x0a7e0c6f)));
        check(KURU_MON, VenueKind.KURU_BOOK, 1, kuruBatch(kuruOrders(1, 1e10, 1e6), none));
    }

    function test_KuruDepositIsAnExactPullNotASpend() public {
        vm.chainId(143);
        IVenueChecker.Effects memory e =
            check(KURU_CORE, VenueKind.KURU_CORE, 0, abi.encodeWithSelector(0x8340f549, account, MONAD_USDC, 100e6));
        assertEq(e.tokens[0], MONAD_USDC);
        assertEq(e.pulls[0].spender, KURU_CORE);
        assertEq(e.pulls[0].amount, 100e6);
        assertTrue(e.pulls[0].exact);
        assertEq(e.meters.length, 0);
        // Native MON: value must equal the amount.
        e = check(KURU_CORE, VenueKind.KURU_CORE, 1 ether, abi.encodeWithSelector(0x8340f549, account, address(0), 1 ether));
        assertEq(e.pulls.length, 0);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_CORE, bytes4(0x8340f549)));
        check(KURU_CORE, VenueKind.KURU_CORE, 2 ether, abi.encodeWithSelector(0x8340f549, account, address(0), 1 ether));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_CORE, bytes4(0x8340f549)));
        check(KURU_CORE, VenueKind.KURU_CORE, 1, abi.encodeWithSelector(0x8340f549, account, MONAD_USDC, 100e6));
    }

    function test_RevertWhen_KuruDepositsForSomeoneElse() public {
        vm.chainId(143);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(KURU_CORE, VenueKind.KURU_CORE, 0, abi.encodeWithSelector(0x8340f549, makeAddr("other"), MONAD_USDC, 1e6));
    }

    function test_KuruWithdrawOnlyToTheAccount() public {
        vm.chainId(143);
        IVenueChecker.Effects memory e =
            check(KURU_CORE, VenueKind.KURU_CORE, 0, abi.encodeWithSelector(0x67f3e6c3, uint40(1053), MONAD_USDC, 5e6, account));
        assertEq(e.tokens[0], MONAD_USDC);
        assertEq(e.meters.length, 0);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(KURU_CORE, VenueKind.KURU_CORE, 0, abi.encodeWithSelector(0x67f3e6c3, uint40(1053), MONAD_USDC, 5e6, makeAddr("other")));
    }

    function test_RevertWhen_KuruGrantsTransfersOrSubaccounts() public {
        vm.chainId(143);
        bytes[4] memory bad = [
            abi.encodeWithSignature("authorizeAccountSigner(address,address,uint32,uint64)", account, makeAddr("x"), uint32(4), uint64(0)),
            abi.encodeWithSignature("transferBetweenAccounts(uint40,uint40,address,uint256)", uint40(1), uint40(2), MONAD_USDC, 1),
            abi.encodeWithSignature("createSubaccount(address)", account),
            abi.encodeWithSignature("approveBuilder(address,uint32,uint64)", makeAddr("b"), uint32(1000), uint64(0))
        ];
        for (uint256 i; i < 4; ++i) {
            vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_CORE, bytes4(bad[i])));
            check(KURU_CORE, VenueKind.KURU_CORE, 0, bad[i]);
        }
    }

    function test_KuruSwapMetersItsInput() public {
        vm.chainId(143);
        // Buy MON with USDC.
        IVenueChecker.Effects memory e = check(
            KURU_MON,
            VenueKind.KURU_BOOK,
            0,
            abi.encodeWithSelector(0x9d49a2c5, uint40(1053), true, uint128(50e6), uint128(1), uint64(1))
        );
        assertEq(e.tokens[0], address(0));
        assertEq(e.tokens[1], MONAD_USDC);
        assertEq(e.pulls.length, 0);
        assertEq(e.meters[0].token, MONAD_USDC);
        assertEq(e.meters[0].amount, 50e6);
        // Sell WETH for USDC.
        e = check(
            KURU_WETH,
            VenueKind.KURU_BOOK,
            0,
            abi.encodeWithSelector(0x9d49a2c5, uint40(1053), false, uint128(1e18), uint128(1), uint64(1))
        );
        assertEq(e.meters[0].token, 0xEE8c0E9f1BFFb4Eb878d8f15f368A02a35481242);
        assertEq(e.meters[0].amount, 1e18);
        e = check(KURU_MON, VenueKind.KURU_BOOK, 0, abi.encodeWithSelector(0xfbe0be54, uint40(1053)));
        assertEq(e.meters.length, 0);
    }

    function test_RevertWhen_KuruBuilderFeesPassiveLiquidityOrUnlistedBook() public {
        vm.chainId(143);
        bytes memory builderSwap = abi.encodeWithSignature(
            "swap(uint40,bool,uint128,uint128,uint64,(address,uint32))", uint40(1), true, uint128(1e6), uint128(1), uint64(1), makeAddr("b"), uint32(100)
        );
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_MON, bytes4(builderSwap)));
        check(KURU_MON, VenueKind.KURU_BOOK, 0, builderSwap);
        bytes memory mint = abi.encodeWithSignature("mintPassiveLiquidity(uint40,uint32,uint128,uint128)", uint40(1), uint32(1), uint128(1), uint128(1));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KURU_MON, bytes4(mint)));
        check(KURU_MON, VenueKind.KURU_BOOK, 0, mint);
        address fake = makeAddr("fakeBook");
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, fake));
        check(fake, VenueKind.KURU_BOOK, 0, abi.encodeWithSelector(0xfbe0be54, uint40(1)));
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, KURU_MON));
        check(KURU_MON, VenueKind.KURU_BOOK, 0, abi.encodeWithSelector(0xfbe0be54, uint40(1)));
    }
}
