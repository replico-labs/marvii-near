// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {PerpsChecker} from "../src/checkers/PerpsChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";
import {MainnetVenueTable} from "../src/MainnetVenueTable.sol";

interface IUsdt {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

/// Synthetix Exchange on an Ethereum fork, from an account with code: an
/// exact USDT approval, then a deposit to the account's own master account,
/// passed through the checker first. Adding a manager is the passkey's: the
/// PermissionsRegistry isn't in the table.
contract SynthetixForkTest is Test {
    address constant DEPOSIT = 0xD62595c3c23B690BAEE0935e107A209Cb1Dbd37B;
    address constant REGISTRY = 0x45F91031b33Da2585932c8f1cdFF0faa6cD329ae;
    address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;

    function test_DepositToOwnAccount() public {
        vm.createSelectFork(vm.envOr("ETH_RPC_URL", string("https://ethereum-rpc.publicnode.com")));
        PerpsChecker checker = new PerpsChecker();
        vm.etch(account, hex"00");
        // deal() doesn't find USDT's balance slot on this fork: fund the account
        // from a holder instead (the deposit contract holds USDT).
        vm.prank(DEPOSIT);
        (bool sent,) = USDT.call(abi.encodeWithSignature("transfer(address,uint256)", account, 100e6));
        assertTrue(sent);
        assertEq(IUsdt(USDT).balanceOf(account), 100e6);

        PerpsChecker.SnxDeposit[] memory d = new PerpsChecker.SnxDeposit[](1);
        d[0] = PerpsChecker.SnxDeposit(
            USDT,
            100e6,
            account,
            0,
            PerpsChecker.SnxPermitDetails(
                PerpsChecker.SnxPermit(PerpsChecker.SnxTokenPermissions(address(0), 0), 0, 0), ""
            )
        );
        bytes memory data = abi.encodeWithSelector(0xb5e45738, d);
        checker.check(0, account, DEPOSIT, VenueKind.SYNTHETIX_DEPOSIT, 0, data, noPerps);

        uint256 before = IUsdt(USDT).balanceOf(DEPOSIT);
        vm.startPrank(account);
        (bool ok,) = USDT.call(abi.encodeWithSignature("approve(address,uint256)", DEPOSIT, 100e6));
        assertTrue(ok);
        (bool done, bytes memory ret) = DEPOSIT.call(data);
        vm.stopPrank();
        assertTrue(done, string(ret));
        assertEq(IUsdt(USDT).balanceOf(account), 0);
        assertEq(IUsdt(USDT).allowance(account, DEPOSIT), 0);
        assertEq(IUsdt(USDT).balanceOf(DEPOSIT), before + 100e6);

        // The registry (addManager) isn't a venue: a session can't add a manager.
        MainnetVenueTable table = new MainnetVenueTable(
            address(1), address(1), address(1), address(1), address(1), address(1), address(1)
        );
        (uint8 kind,) = table.venue(REGISTRY);
        assertEq(kind, VenueKind.NONE);
    }
}
