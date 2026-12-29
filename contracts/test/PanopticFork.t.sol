// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IVault {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function allowance(address, address) external view returns (uint256);
    function asset() external view returns (address);
}

/// Supplies collateral to Panoptic's ETH/USDC pool on Ethereum and redeems it,
/// through the real collateral trackers on a fork of the latest block, after
/// the checker accepts each call. The account has code, so a tracker that
/// refused contract callers would fail here.
contract PanopticForkTest is Test {
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;
    LendingChecker checker;

    address constant USDC_TRACKER = 0x3E24E4Ab1e097F35C910eb9242a8C1530ee9C482;
    address constant WETH_TRACKER = 0xE1e01ac7E6b2671b82Aea4Db812a5c444523a039;

    function setUp() public {
        vm.createSelectFork(vm.envOr("ETHEREUM_RPC_URL", string("https://ethereum-rpc.publicnode.com")));
        checker = new LendingChecker();
        vm.etch(account, hex"00");
    }

    function run(address target, bytes memory data) internal {
        checker.check(0, account, target, VenueKind.ERC4626_VAULT, 0, data, noPerps);
        vm.prank(account);
        (bool ok, bytes memory ret) = target.call(data);
        assertTrue(ok, string(ret));
    }

    function supplyAndRedeem(address tracker, uint256 amount) internal {
        address asset = IVault(tracker).asset();
        deal(asset, account, amount);
        vm.prank(account);
        IVault(asset).approve(tracker, amount);
        run(tracker, abi.encodeWithSelector(0x6e553f65, amount, account)); // deposit(assets, receiver)
        assertEq(IVault(asset).allowance(account, tracker), 0, "the deposit took exactly the approval");
        uint256 shares = IVault(tracker).balanceOf(account);
        assertGt(shares, 0);
        run(tracker, abi.encodeWithSelector(0xba087652, shares, account, account)); // redeem(shares, receiver, owner)
        assertEq(IVault(tracker).balanceOf(account), 0);
        assertGt(IVault(asset).balanceOf(account), amount * 99 / 100);
    }

    function test_PanopticUsdcTracker() public {
        supplyAndRedeem(USDC_TRACKER, 100e6);
    }

    function test_PanopticWethTracker() public {
        supplyAndRedeem(WETH_TRACKER, 0.05 ether);
    }
}
