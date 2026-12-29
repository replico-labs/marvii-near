// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface I4626 {
    function asset() external view returns (address);
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

/// Deposits into and redeems from Curvance's listed markets on a Monad fork
/// (latest block), after the checker accepts each call.
contract CurvanceForkTest is Test {
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;

    function roundTrip(LendingChecker checker, address vault, uint256 amount) internal {
        address asset = I4626(vault).asset();
        assertEq(checker.vaultAsset(vault), asset);
        // fund from the market's own cash: deal can't write every token's storage
        vm.prank(vault);
        I4626(asset).transfer(account, amount);
        bytes memory dep = abi.encodeWithSelector(0x6e553f65, amount, account);
        IVenueChecker.Effects memory e = checker.check(0, account, vault, VenueKind.ERC4626_VAULT, 0, dep, noPerps);
        assertEq(e.pulls[0].token, asset);
        vm.startPrank(account);
        I4626(asset).approve(vault, amount);
        (bool ok,) = vault.call(dep);
        assertTrue(ok);
        uint256 shares = I4626(vault).balanceOf(account);
        bytes memory red = abi.encodeWithSelector(0xba087652, shares, account, account);
        checker.check(0, account, vault, VenueKind.ERC4626_VAULT, 0, red, noPerps);
        vm.warp(block.timestamp + 1 days);
        (ok,) = vault.call(red);
        assertTrue(ok);
        vm.stopPrank();
        // ERC-4626 rounds down on deposit and on redeem
        assertGe(I4626(asset).balanceOf(account), amount - 10);
    }

    function test_CurvanceMarkets() public {
        vm.createSelectFork(vm.envOr("MONAD_RPC_URL", string("https://rpc.monad.xyz")));
        LendingChecker checker = new LendingChecker();
        roundTrip(checker, 0x6E182EB501800C555bd5E662E6D350D627F504D8, 1000e6);
        roundTrip(checker, 0x8EE9FC28B8Da872c38A496e9dDB9700bb7261774, 1000e6);
        roundTrip(checker, 0xE01d426B589c7834a5F6B20D7e992A705d3c22ED, 10 ether);
    }
}
