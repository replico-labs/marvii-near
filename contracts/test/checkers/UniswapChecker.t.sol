// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {UniswapChecker} from "../../src/checkers/UniswapChecker.sol";
import {IVenueChecker} from "../../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../../src/VenueTable.sol";

contract UniswapCheckerTest is Test {
    UniswapChecker checker = new UniswapChecker();
    address account = makeAddr("account");
    address friend = makeAddr("friend");
    IVenueChecker.Perps noPerps;

    address constant ROUTER = 0x6fF5693b99212Da76ad316178A184AB56D299b43; // Base
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant MSG_SENDER = address(1);
    address constant ADDRESS_THIS = address(2);
    uint256 constant CONTRACT_BALANCE = 1 << 255;

    function setUp() public {
        vm.chainId(8453);
    }

    function run(uint256 value, bytes memory commands, bytes[] memory inputs)
        internal
        view
        returns (IVenueChecker.Effects memory)
    {
        return checker.check(
            0,
            account,
            ROUTER,
            VenueKind.UNIVERSAL_ROUTER,
            value,
            abi.encodeWithSelector(0x3593564c, commands, inputs, block.timestamp),
            noPerps
        );
    }

    function expectRun(bytes memory err, uint256 value, bytes memory commands, bytes[] memory inputs) internal {
        vm.expectRevert(err);
        this.runExternal(value, commands, inputs);
    }

    function runExternal(uint256 value, bytes memory commands, bytes[] memory inputs)
        external
        view
        returns (IVenueChecker.Effects memory)
    {
        return run(value, commands, inputs);
    }

    function v3Path(address a, address b) internal pure returns (bytes memory) {
        return abi.encodePacked(a, uint24(500), b);
    }

    function one(bytes memory input) internal pure returns (bytes[] memory i) {
        i = new bytes[](1);
        i[0] = input;
    }

    function two(bytes memory a, bytes memory b) internal pure returns (bytes[] memory i) {
        i = new bytes[](2);
        i[0] = a;
        i[1] = b;
    }

    // --- V3 and V2

    function test_V3ExactInPaidByTheAccount() public view {
        IVenueChecker.Effects memory e =
            run(0, hex"00", one(abi.encode(MSG_SENDER, 100e6, 1, v3Path(USDC, WETH), true)));
        assertEq(e.pulls[0].spender, ROUTER);
        assertEq(e.pulls[0].token, USDC);
        assertEq(e.pulls[0].amount, 100e6);
        assertTrue(e.pulls[0].exact);
        assertEq(e.meters[0].amount, 100e6);
    }

    function test_V3ExactOutPullIsNotExact() public view {
        IVenueChecker.Effects memory e =
            run(0, hex"01", one(abi.encode(account, 1 ether, 4000e6, v3Path(WETH, USDC), true)));
        assertEq(e.pulls[0].token, USDC);
        assertEq(e.pulls[0].amount, 4000e6);
        assertFalse(e.pulls[0].exact);
    }

    function test_RevertWhen_V3PaysSomeoneElse() public {
        expectRun(
            abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0),
            0,
            hex"00",
            one(abi.encode(friend, 100e6, 1, v3Path(USDC, WETH), true))
        );
    }

    function test_RevertWhen_AllowRevertFlag() public {
        expectRun(
            abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, ROUTER, bytes4(uint32(0x80))),
            0,
            hex"80",
            one(abi.encode(MSG_SENDER, 100e6, 1, v3Path(USDC, WETH), true))
        );
    }

    function test_RevertWhen_OutputLeftInTheRouter() public {
        expectRun(
            abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, ROUTER, bytes4(0x3593564c)),
            0,
            hex"00",
            one(abi.encode(ADDRESS_THIS, 100e6, 1, v3Path(USDC, WETH), true))
        );
    }

    function test_SwapToNativeThroughUnwrap() public view {
        IVenueChecker.Effects memory e = run(
            0,
            hex"000c",
            two(abi.encode(ADDRESS_THIS, 100e6, 1, v3Path(USDC, WETH), true), abi.encode(MSG_SENDER, 1))
        );
        assertEq(e.tokens[e.tokens.length - 1], address(0));
    }

    function test_NativeInThroughWrap() public view {
        IVenueChecker.Effects memory e = run(
            1 ether,
            hex"0b00",
            two(abi.encode(ADDRESS_THIS, 1 ether), abi.encode(MSG_SENDER, CONTRACT_BALANCE, 1, v3Path(WETH, USDC), false))
        );
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 1 ether);
        assertEq(e.pulls.length, 0);
    }

    function test_RevertWhen_ValueNotWrapped() public {
        expectRun(
            abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, ROUTER, bytes4(0x3593564c)),
            1 ether,
            hex"00",
            one(abi.encode(MSG_SENDER, 100e6, 1, v3Path(USDC, WETH), true))
        );
    }

    function test_RevertWhen_RouterPaysWithoutABalance() public {
        expectRun(
            abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, ROUTER, bytes4(0)),
            0,
            hex"00",
            one(abi.encode(MSG_SENDER, CONTRACT_BALANCE, 1, v3Path(WETH, USDC), false))
        );
    }

    function test_V2ExactIn() public view {
        address[] memory path = new address[](2);
        path[0] = USDC;
        path[1] = WETH;
        IVenueChecker.Effects memory e = run(0, hex"08", one(abi.encode(account, 5e6, 1, path, true)));
        assertEq(e.pulls[0].amount, 5e6);
    }

    function test_RevertWhen_Transfer() public {
        expectRun(
            abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, ROUTER, bytes4(uint32(0x05))),
            0,
            hex"05",
            one(abi.encode(USDC, friend, 1))
        );
    }

    function test_RevertWhen_SweepToSomeoneElse() public {
        expectRun(
            abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0), 0, hex"04", one(abi.encode(USDC, friend, 0))
        );
    }

    // --- V4

    function v4Single(address hooks, uint128 amountIn, uint256 settleMax) internal pure returns (bytes memory) {
        UniswapChecker.V4Single memory s = UniswapChecker.V4Single(
            UniswapChecker.PoolKey(address(0), USDC, 500, 10, hooks), false, amountIn, 1, ""
        );
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(s);
        params[1] = abi.encode(USDC, settleMax);
        params[2] = abi.encode(address(0), uint256(1));
        return abi.encode(abi.encodePacked(uint8(0x06), uint8(0x0c), uint8(0x0f)), params);
    }

    function test_V4ExactInSingleToNative() public view {
        IVenueChecker.Effects memory e = run(0, hex"10", one(v4Single(address(0), 100e6, 100e6)));
        assertEq(e.pulls[0].token, USDC);
        assertEq(e.pulls[0].amount, 100e6);
        assertTrue(e.pulls[0].exact);
    }

    function test_RevertWhen_V4PoolHasHooks() public {
        expectRun(
            abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, friend),
            0,
            hex"10",
            one(v4Single(friend, 100e6, 100e6))
        );
    }

    function test_RevertWhen_V4SettleMoreThanTheSwap() public {
        expectRun(
            abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, ROUTER, bytes4(0)),
            0,
            hex"10",
            one(v4Single(address(0), 100e6, 200e6))
        );
    }

    function test_RevertWhen_V4OpenDelta() public {
        expectRun(
            abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, ROUTER, bytes4(0)),
            0,
            hex"10",
            one(v4Single(address(0), 0, 0))
        );
    }

    // --- Permit2

    function test_Permit2ApproveForThisBlock() public view {
        IVenueChecker.Effects memory e = checker.check(
            0,
            account,
            PERMIT2,
            VenueKind.PERMIT2,
            0,
            abi.encodeWithSelector(0x87517c45, USDC, ROUTER, uint160(100e6), uint48(0)),
            noPerps
        );
        assertEq(e.pulls[0].spender, PERMIT2);
        assertEq(e.approval.spender, ROUTER);
        assertEq(e.approval.amount, 100e6);
    }

    function test_RevertWhen_Permit2ApprovalOutlivesTheBlock() public {
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, PERMIT2, bytes4(0x87517c45)));
        checker.check(
            0,
            account,
            PERMIT2,
            VenueKind.PERMIT2,
            0,
            abi.encodeWithSelector(0x87517c45, USDC, ROUTER, uint160(100e6), uint48(block.timestamp + 1 days)),
            noPerps
        );
    }

    function test_RevertWhen_Permit2SpenderNotARouter() public {
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, friend));
        checker.check(
            0,
            account,
            PERMIT2,
            VenueKind.PERMIT2,
            0,
            abi.encodeWithSelector(0x87517c45, USDC, friend, uint160(100e6), uint48(0)),
            noPerps
        );
    }

    // --- Tempo

    function test_TempoRouterUsesTheRevertingWethStub() public {
        address tempoRouter = 0xA2Dc7d0266f0CC50b3eEaF36c9BFCeCFF1BEea91;
        assertEq(checker.routerWeth(tempoRouter), address(0));
        vm.chainId(4217);
        assertEq(checker.routerWeth(tempoRouter), 0xBbBcC62853a5fA27b93d6Bab3E6F7ce841E25Df2);
        assertEq(checker.routerWeth(ROUTER), address(0));
    }
}
