// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function allowance(address, address) external view returns (uint256);
}

/// Upshift's sAUSD vault on a Monad fork, from an account with code: deposit
/// AUSD with an exact approval, then a requested and an instant redemption.
/// Each call passes the checker first. The vault's lag is 0 today, so a request
/// is paid at once; claim (for a queued request) is covered by the unit tests.
contract UpshiftForkTest is Test {
    address constant VAULT = 0xD793c04B87386A6bb84ee61D98e0065FdE7fdA5E;
    IToken constant AUSD = IToken(0x00000000eFE302BEAA2b3e6e1b18d08D69a9012a);
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;
    LendingChecker checker;

    function run(bytes memory data) internal returns (bytes memory ret) {
        checker.check(0, account, VAULT, VenueKind.UPSHIFT, 0, data, noPerps);
        bool ok;
        vm.prank(account);
        (ok, ret) = VAULT.call(data);
        assertTrue(ok, string(ret));
    }

    function test_DepositAndRedeem() public {
        vm.createSelectFork(vm.envOr("MONAD_RPC_URL", string("https://rpc.monad.xyz")));
        checker = new LendingChecker();
        vm.etch(account, hex"00");
        // AUSD's storage layout defeats deal(); fund from Curvance's cAUSD market.
        vm.prank(0x6E182EB501800C555bd5E662E6D350D627F504D8);
        (bool sent,) = address(AUSD).call(abi.encodeWithSignature("transfer(address,uint256)", account, 1000e6));
        assertTrue(sent);

        vm.prank(account);
        AUSD.approve(VAULT, 1000e6);
        run(abi.encodeWithSelector(0x6e553f65, 1000e6, account));
        assertEq(AUSD.allowance(account, VAULT), 0);
        uint256 shares = IToken(VAULT).balanceOf(account);
        assertGt(shares, 0);

        // With AUSD on hand the vault pays a request at once.
        run(abi.encodeWithSelector(0x7d41c86e, shares / 4, account, account));
        assertGt(AUSD.balanceOf(account), 0);
        assertEq(IToken(VAULT).balanceOf(account), shares - shares / 4);

        // instantRedeem pays at once too (its fee is 0 today).
        uint256 before = AUSD.balanceOf(account);
        run(abi.encodeWithSelector(0x77a84317, shares / 4, account, account));
        assertGt(AUSD.balanceOf(account), before);
        assertEq(IToken(VAULT).balanceOf(account), shares - shares / 4 - shares / 4);
    }
}
