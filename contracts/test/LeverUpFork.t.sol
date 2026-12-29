// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {PerpsChecker} from "../src/checkers/PerpsChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

/// Opens a USDC long on LeverUp's Diamond on a Monad fork, from an account
/// with code, after the checker accepts the call. Pyth's price API needs a
/// key, so the call is a real one (transaction 0x76fd6ee2…c0a4, block
/// 134319013) replayed at the block before it: its oracle payload is still
/// fresh there.
contract LeverUpForkTest is Test {
    address constant DIAMOND = 0xea1b8E4aB7f14F7dCA68c5B214303B13078FC5ec;
    IToken constant USDC = IToken(0x754704Bc059F8C67012fEd69BC8A327a5aafb603);
    address account = makeAddr("account");

    bytes constant OPEN = hex"d10227eb000000000000000000000000aeb724422620edb430dcaf22aeeff2e9388a578c0000000000000000000000000000000000000000000000000000000000000001000000000000000000000000754704bc059f8c67012fed69bc8a327a5aafb603000000000000000000000000fd44b35139ae53fff7d8f2a9869c503d987f00d10000000000000000000000000000000000000000000000000000000005f5e100000000000000000000000000000000000000000000000000000007ea9ac9a9410000000000000000000000000000000000000000000000000b3fa65522bcad0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001319f481ecd900000000000000000000000000000000000000000000000000000000000000000001000000000000000000000000000000000000000000000000000000000000018000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000040000000000000000000000000000000000000000000000000000000000000006000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002000000000000000000000000000000000000000000000000000000000000004000000000000000000000000000000000000000000000000000000000000000e000000000000000000000000000000000000000000000000000000000000000702a22999ab0af03eb9455e1b98f2c6244b40aabe2d50fa4de11e31cae56cfb5d41d99f97a5716e22315e07cde107d3e3a8771ad6e83e9684e88fb54764423f4ca028fd5c000002993c7d37500066393d46e3a8001010000000e03000000000004c7f5ef0c0100066393d46e3a8004fff80000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000702a22999a24be13e5667a270212da64915f67bfeebb9b48f821645730aa7aca46b1f216f2701d86be95155648ebed5e3cc8205f46faf8a585038a5c57cf8b9490e88cd61600002993c7d37500066393d46512c004010000000703000000000005f58ef80c0100066393d46512c004fff800000000000000000000000000000000";

    function test_OpenUsdcLong() public {
        vm.createSelectFork(vm.envOr("MONAD_RPC_URL", string("https://rpc.monad.xyz")), 134319012);
        PerpsChecker checker = new PerpsChecker();
        vm.etch(account, hex"00");
        deal(address(USDC), account, 100e6);
        // a $100 margin, about $705 long: about 7x
        IVenueChecker.Perps memory limits = IVenueChecker.Perps(1000e30, 5000e30, 100_000);
        IVenueChecker.Effects memory e = checker.check(0, account, DIAMOND, VenueKind.LEVERUP, 0, OPEN, limits);
        assertEq(e.pulls[0].amount, 100e6);
        assertApproxEqRel(e.meters[1].amount, 705e30, 0.01e18);

        vm.startPrank(account);
        USDC.approve(DIAMOND, 100e6);
        (bool ok, bytes memory ret) = DIAMOND.call(OPEN);
        assertTrue(ok, string(ret));
        assertEq(USDC.balanceOf(account), 0);

        // more leverage than the grant allows is refused before it reaches LeverUp
        limits.maxLeverageBps = 50_000;
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.OverLeverage.selector, 0));
        checker.check(0, account, DIAMOND, VenueKind.LEVERUP, 0, OPEN, limits);
    }
}
