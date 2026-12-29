// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {SwapChecker} from "../src/checkers/SwapChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function allowance(address, address) external view returns (uint256);
}

interface IAccountCore {
    function rootAccountIdOf(address) external view returns (uint40);
    function getBalance(uint40, address) external view returns (uint256);
    function getSpotReservedBalance(uint40, address) external view returns (uint256);
}

/// Kuru on a Monad fork, from an account with code: deposit USDC into
/// AccountCore with an exact approval, buy MON on the MON/USDC book with an
/// exact-input swap, cancel all orders, and withdraw both tokens back to the
/// account. Each call passes the checker first.
contract KuruForkTest is Test {
    IAccountCore constant CORE = IAccountCore(0x264123a9B96Cc1193944cC25C188f1bD3dFa670e);
    address constant MON_BOOK = 0xc9dE998e272d59a19CEA3783C8dd44f87A86405D;
    IToken constant USDC = IToken(0x754704Bc059F8C67012fEd69BC8A327a5aafb603);
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;
    SwapChecker checker;

    function run(address target, uint8 kind, uint256 value, bytes memory data) internal {
        checker.check(0, account, target, kind, value, data, noPerps);
        vm.prank(account);
        (bool ok, bytes memory ret) = target.call{value: value}(data);
        assertTrue(ok, string(ret));
    }

    function test_DepositSwapWithdraw() public {
        vm.createSelectFork(vm.envOr("MONAD_RPC_URL", string("https://rpc.monad.xyz")));
        checker = new SwapChecker();
        vm.etch(account, hex"00");
        deal(address(USDC), account, 100e6);

        vm.prank(account);
        USDC.approve(address(CORE), 100e6);
        run(address(CORE), VenueKind.KURU_CORE, 0, abi.encodeWithSelector(0x8340f549, account, address(USDC), 100e6));
        assertEq(USDC.allowance(account, address(CORE)), 0);
        uint40 id = CORE.rootAccountIdOf(account);
        assertEq(CORE.getBalance(id, address(USDC)), 100e6);

        // amountIn is in raw token units: exactly 50 USDC leaves custody.
        run(MON_BOOK, VenueKind.KURU_BOOK, 0, abi.encodeWithSelector(0x9d49a2c5, id, true, uint128(50e6), uint128(1), uint64(block.timestamp + 60)));
        assertEq(CORE.getBalance(id, address(USDC)), 50e6);
        uint256 mon = CORE.getBalance(id, address(0));
        assertGt(mon, 0);
        run(MON_BOOK, VenueKind.KURU_BOOK, 0, abi.encodeWithSelector(0xfbe0be54, id));

        run(address(CORE), VenueKind.KURU_CORE, 0, abi.encodeWithSelector(0x67f3e6c3, id, address(0), mon, account));
        assertEq(account.balance, mon);
        run(address(CORE), VenueKind.KURU_CORE, 0, abi.encodeWithSelector(0x67f3e6c3, id, address(USDC), uint256(50e6), account));
        assertEq(USDC.balanceOf(account), 50e6);

        // Native MON deposits carry their amount as value.
        run(address(CORE), VenueKind.KURU_CORE, mon, abi.encodeWithSelector(0x8340f549, account, address(0), mon));
        assertEq(CORE.getBalance(id, address(0)), mon);
    }

    function place(address book, uint40 id, uint8 side, uint96 qty, uint32 price) internal returns (uint256 metered) {
        SwapChecker.KuruOrder[] memory o = new SwapChecker.KuruOrder[](1);
        o[0] = SwapChecker.KuruOrder(side, qty, price, 0, 1, 0); // GTC, post-only
        bytes memory data = abi.encodeWithSelector(0x0a7e0c6f, id, o, new uint8[](0));
        IVenueChecker.Effects memory e = checker.check(0, account, book, VenueKind.KURU_BOOK, 0, data, noPerps);
        metered = e.meters[0].amount;
        vm.prank(account);
        (bool ok, bytes memory ret) = book.call(data);
        assertTrue(ok, string(ret));
    }

    /// Resting orders far from the market lock their input in custody; the
    /// checker's meter covers what is locked, within 0.1%.
    function test_LimitOrdersMeterWhatTheyLock() public {
        vm.createSelectFork(vm.envOr("MONAD_RPC_URL", string("https://rpc.monad.xyz")));
        checker = new SwapChecker();
        vm.etch(account, hex"00");
        address weth = 0xEE8c0E9f1BFFb4Eb878d8f15f368A02a35481242;
        deal(address(USDC), account, 1000e6);
        deal(weth, account, 1 ether);
        vm.deal(account, 10 ether);
        vm.startPrank(account);
        USDC.approve(address(CORE), 1000e6);
        IToken(weth).approve(address(CORE), 1 ether);
        vm.stopPrank();
        run(address(CORE), VenueKind.KURU_CORE, 0, abi.encodeWithSelector(0x8340f549, account, address(USDC), 1000e6));
        run(address(CORE), VenueKind.KURU_CORE, 0, abi.encodeWithSelector(0x8340f549, account, weth, 1 ether));
        run(
            address(CORE),
            VenueKind.KURU_CORE,
            10 ether,
            abi.encodeWithSelector(0x8340f549, account, address(0), 10 ether)
        );
        uint40 id = CORE.rootAccountIdOf(account);

        // Buy 4,321.5 MON at 0.0051 USDC.
        uint256 m = place(MON_BOOK, id, 0, 43215000000000, 510000);
        uint256 locked = CORE.getSpotReservedBalance(id, address(USDC));
        assertGt(locked, 0);
        assertGe(m, locked);
        assertLe(m, locked + locked / 1000 + 1);
        // Sell 2 MON at 40 USDC.
        m = place(MON_BOOK, id, 1, 2e10, 4e9);
        assertEq(m, 2 ether);
        assertEq(CORE.getSpotReservedBalance(id, address(0)), 2 ether);

        // WETH/USDC (price precision 1e4): sell 0.5 WETH at 100,000 USDC,
        // buy 0.1 WETH at 100 USDC.
        address wethBook = 0x8121EE960066e4344A213F9aC7502395502aEe7a;
        m = place(wethBook, id, 1, 5e9, 1e9);
        assertEq(m, 0.5 ether);
        assertEq(CORE.getSpotReservedBalance(id, weth), 0.5 ether);
        uint256 before = CORE.getSpotReservedBalance(id, address(USDC));
        m = place(wethBook, id, 0, 1e9, 100e4);
        locked = CORE.getSpotReservedBalance(id, address(USDC)) - before;
        assertGt(locked, 0);
        assertGe(m, locked);
        assertLe(m, locked + locked / 1000 + 1);

        // Cancelling everything frees all of it.
        run(MON_BOOK, VenueKind.KURU_BOOK, 0, abi.encodeWithSelector(0xfbe0be54, id));
        run(wethBook, VenueKind.KURU_BOOK, 0, abi.encodeWithSelector(0xfbe0be54, id));
        assertEq(CORE.getSpotReservedBalance(id, address(USDC)), 0);
        assertEq(CORE.getSpotReservedBalance(id, address(0)), 0);
        assertEq(CORE.getSpotReservedBalance(id, weth), 0);
        assertEq(CORE.getBalance(id, address(USDC)), 1000e6);
    }
}
