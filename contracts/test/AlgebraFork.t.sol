// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {SwapChecker} from "../src/checkers/SwapChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IWrapped {
    function deposit() external payable;
    function approve(address, uint256) external returns (bool);
    function balanceOf(address) external view returns (uint256);
}

/// Sends calldata the checker accepts to the real Algebra routers on forks of
/// Arbitrum (Camelot) and Polygon (QuickSwap), so the structs and path
/// encodings are proved against the deployed code. Forks the latest block.
contract AlgebraForkTest is Test {
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;

    address constant ARB_WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address constant ARB_USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address constant WPOL = 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270;
    address constant POL_USDC = 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359;

    function swapOn(string memory rpc, address router, address weth, address out, bytes memory data, uint256 value)
        internal
    {
        vm.createSelectFork(rpc);
        SwapChecker checker = new SwapChecker();
        checker.check(0, account, router, VenueKind.ALGEBRA_ROUTER, value, data, noPerps);
        vm.deal(account, 2 ether);
        vm.startPrank(account);
        if (value == 0) {
            IWrapped(weth).deposit{value: 1 ether}();
            IWrapped(weth).approve(router, 1 ether);
        }
        uint256 before = IWrapped(out).balanceOf(account);
        (bool ok, bytes memory ret) = router.call{value: value}(data);
        vm.stopPrank();
        assertTrue(ok, string(ret));
        assertGt(IWrapped(out).balanceOf(account), before);
    }

    function arb() internal view returns (string memory) {
        return vm.envOr("ARBITRUM_RPC_URL", string("https://arbitrum-one-rpc.publicnode.com"));
    }

    function pol() internal view returns (string memory) {
        return vm.envOr("POLYGON_RPC_URL", string("https://polygon-bor-rpc.publicnode.com"));
    }

    function test_CamelotV3Single() public {
        SwapChecker.AlgSingle memory p = SwapChecker.AlgSingle(ARB_WETH, ARB_USDC, account, type(uint256).max, 0.01 ether, 1, 0);
        swapOn(arb(), 0x1F721E2E82F6676FCE4eA07A5958cF098D339e18, ARB_WETH, ARB_USDC, abi.encodeWithSelector(0xbc651188, p), 0);
    }

    function test_CamelotV3NativeIn() public {
        SwapChecker.AlgSingle memory p = SwapChecker.AlgSingle(ARB_WETH, ARB_USDC, account, type(uint256).max, 0.01 ether, 1, 0);
        swapOn(arb(), 0x1F721E2E82F6676FCE4eA07A5958cF098D339e18, ARB_WETH, ARB_USDC, abi.encodeWithSelector(0xbc651188, p), 0.01 ether);
    }

    function test_CamelotV4Path() public {
        SwapChecker.SlipPath memory p = SwapChecker.SlipPath(
            abi.encodePacked(ARB_WETH, address(0), ARB_USDC), account, type(uint256).max, 0.01 ether, 1
        );
        swapOn(arb(), 0x4ee15342d6Deb297c3A2aA7CFFd451f788675F53, ARB_WETH, ARB_USDC, abi.encodeWithSelector(0xc04b8d59, p), 0);
    }

    function test_QuickSwapV3Path() public {
        SwapChecker.SlipPath memory p =
            SwapChecker.SlipPath(abi.encodePacked(WPOL, POL_USDC), account, type(uint256).max, 1 ether, 1);
        swapOn(pol(), 0xf5b509bB0909a69B1c207E495f687a596C168E12, WPOL, POL_USDC, abi.encodeWithSelector(0xc04b8d59, p), 0);
    }

    function test_QuickSwapV4Single() public {
        SwapChecker.IntSingle memory p =
            SwapChecker.IntSingle(WPOL, POL_USDC, address(0), account, type(uint256).max, 1 ether, 1, 0);
        swapOn(pol(), 0x96FeF39089380F4319e8eF01aA8338615C36f1BB, WPOL, POL_USDC, abi.encodeWithSelector(0x1679c792, p), 0);
    }

    // WOOFi uses the same harness: the checker accepts the call, then the
    // real router runs it.
    function wooOn(string memory rpc, address weth, address out, bytes memory data, uint256 value) internal {
        address router = 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7;
        vm.createSelectFork(rpc);
        SwapChecker checker = new SwapChecker();
        checker.check(0, account, router, VenueKind.WOOFI_ROUTER, value, data, noPerps);
        vm.deal(account, 2 ether);
        vm.startPrank(account);
        if (value == 0) {
            IWrapped(weth).deposit{value: 1 ether}();
            IWrapped(weth).approve(router, 1 ether);
        }
        uint256 before = IWrapped(out).balanceOf(account);
        (bool ok, bytes memory ret) = router.call{value: value}(data);
        vm.stopPrank();
        assertTrue(ok, string(ret));
        assertGt(IWrapped(out).balanceOf(account), before);
    }

    // WOOFi's oracle had no live WETH price on Arbitrum or Monad when this was
    // written (its own querySwap reverts there), so the swaps run on OP.
    address constant OP_WETH = 0x4200000000000000000000000000000000000006;
    address constant OP_USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;

    function op() internal view returns (string memory) {
        return vm.envOr("OPTIMISM_RPC_URL", string("https://optimism-rpc.publicnode.com"));
    }

    function test_WoofiOptimism() public {
        bytes memory d = abi.encodeWithSelector(0x7dc20382, OP_WETH, OP_USDC, 0.01 ether, 1, account, address(0));
        wooOn(op(), OP_WETH, OP_USDC, d, 0);
    }

    function test_WoofiOptimismNativeIn() public {
        bytes memory d = abi.encodeWithSelector(
            0x7dc20382, 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE, OP_USDC, 0.01 ether, 1, account, account
        );
        wooOn(op(), OP_WETH, OP_USDC, d, 0.01 ether);
    }
}
