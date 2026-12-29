// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {SwapChecker} from "../src/checkers/SwapChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

/// Swaps through Project X's V3 SwapRouter on a HyperEVM fork, from an
/// account with code, after the checker accepts each call.
contract ProjectXForkTest is Test {
    address constant ROUTER = 0x1EbDFC75FfE3ba3de61E7138a3E8706aC841Af9B;
    address constant WHYPE = 0x5555555555555555555555555555555555555555;
    IToken constant USDC = IToken(0xb88339CB7199b77E23DB6E890353E22632Ba630f);
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;
    SwapChecker checker;

    struct Single {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 deadline;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    struct Path {
        bytes path;
        address recipient;
        uint256 deadline;
        uint256 amountIn;
        uint256 amountOutMinimum;
    }

    function run(uint256 value, bytes memory data) internal returns (IVenueChecker.Effects memory e) {
        e = checker.check(0, account, ROUTER, VenueKind.V3_ROUTER_V1, value, data, noPerps);
        vm.prank(account);
        (bool ok, bytes memory ret) = ROUTER.call{value: value}(data);
        assertTrue(ok, string(ret));
    }

    function test_SelectorsMatchTheRouter() public pure {
        assertEq(
            bytes4(keccak256("exactInputSingle((address,address,uint24,address,uint256,uint256,uint256,uint160))")),
            bytes4(0x414bf389)
        );
        assertEq(
            bytes4(keccak256("exactOutputSingle((address,address,uint24,address,uint256,uint256,uint256,uint160))")),
            bytes4(0xdb3e2198)
        );
        assertEq(bytes4(keccak256("exactInput((bytes,address,uint256,uint256,uint256))")), bytes4(0xc04b8d59));
    }

    function test_SwapHypeForUsdcAndBack() public {
        vm.createSelectFork(vm.envOr("HYPEREVM_RPC_URL", string("https://rpc.hyperliquid.xyz/evm")));
        checker = new SwapChecker();
        vm.etch(account, hex"00");
        vm.deal(account, 10 ether);

        bytes memory buy = abi.encodeWithSelector(
            0x414bf389, Single(WHYPE, address(USDC), 500, account, block.timestamp, 1 ether, 1, 0)
        );
        IVenueChecker.Effects memory e = run(1 ether, buy);
        assertEq(e.meters[0].amount, 1 ether);
        uint256 got = USDC.balanceOf(account);
        assertGt(got, 0);

        bytes memory sell = abi.encodeWithSelector(
            0xc04b8d59, Path(abi.encodePacked(address(USDC), uint24(3000), WHYPE), account, block.timestamp, got, 1)
        );
        vm.prank(account);
        USDC.approve(ROUTER, got);
        e = run(0, sell);
        assertEq(e.pulls[0].amount, got);
        assertEq(USDC.balanceOf(account), 0);
        assertGt(IToken(WHYPE).balanceOf(account), 0);

        // to someone else: refused
        bytes memory away = abi.encodeWithSelector(
            0x414bf389, Single(WHYPE, address(USDC), 500, makeAddr("friend"), block.timestamp, 1 ether, 1, 0)
        );
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        checker.check(0, account, ROUTER, VenueKind.V3_ROUTER_V1, 1 ether, away, noPerps);

        // Slipstream's selector is not this router's
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, ROUTER, bytes4(0xa026383e)));
        checker.check(0, account, ROUTER, VenueKind.V3_ROUTER_V1, 0, abi.encodeWithSelector(0xa026383e), noPerps);
    }

    /// Capricorn CL on Monad runs the same router: MON to USDC and back.
    function test_CapricornSwapMonForUsdcAndBack() public {
        vm.createSelectFork(vm.envOr("MONAD_RPC_URL", string("https://rpc.monad.xyz")));
        checker = new SwapChecker();
        vm.etch(account, hex"00");
        vm.deal(account, 10 ether);
        address router = 0xdac97b6a3951641B177283028A8f428332333071;
        address wmon = 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A;
        IToken usdc = IToken(0x754704Bc059F8C67012fEd69BC8A327a5aafb603);

        bytes memory buy =
            abi.encodeWithSelector(0x414bf389, Single(wmon, address(usdc), 3000, account, block.timestamp, 0.1 ether, 1, 0));
        checker.check(0, account, router, VenueKind.V3_ROUTER_V1, 0.1 ether, buy, noPerps);
        vm.prank(account);
        (bool ok, bytes memory ret) = router.call{value: 0.1 ether}(buy);
        assertTrue(ok, string(ret));
        uint256 got = usdc.balanceOf(account);
        assertGt(got, 0);

        bytes memory sell = abi.encodeWithSelector(
            0xc04b8d59, Path(abi.encodePacked(address(usdc), uint24(3000), wmon), account, block.timestamp, got, 1)
        );
        checker.check(0, account, router, VenueKind.V3_ROUTER_V1, 0, sell, noPerps);
        vm.startPrank(account);
        usdc.approve(router, got);
        (ok, ret) = router.call(sell);
        vm.stopPrank();
        assertTrue(ok, string(ret));
        assertEq(usdc.balanceOf(account), 0);
    }
}
