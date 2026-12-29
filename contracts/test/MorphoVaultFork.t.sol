// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface I4626 {
    function asset() external view returns (address);
    function balanceOf(address) external view returns (uint256);
    function previewDeposit(uint256) external view returns (uint256);
}

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
}

interface IUSDT {
    function approve(address, uint256) external;
}

/// Deposits into and redeems from the listed Morpho vaults (MetaMorpho and
/// Vault V2) on forks of the latest block, after the checker accepts each
/// call: the deposit pulls exactly what the meter says.
contract MorphoVaultForkTest is Test {
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;

    function roundTrip(LendingChecker checker, address vault, uint256 amount) internal {
        address asset = I4626(vault).asset();
        assertEq(checker.vaultAsset(vault), asset);
        deal(asset, account, amount);
        bytes memory dep = abi.encodeWithSelector(0x6e553f65, amount, account);
        IVenueChecker.Effects memory e = checker.check(0, account, vault, VenueKind.ERC4626_VAULT, 0, dep, noPerps);
        assertEq(e.pulls[0].token, asset);
        assertEq(e.pulls[0].amount, amount);
        vm.startPrank(account);
        IUSDT(asset).approve(vault, amount); // USDT's approve returns nothing
        (bool ok,) = vault.call(dep);
        assertTrue(ok, "deposit");
        assertEq(IERC20(asset).balanceOf(account), 0, "pulled exactly");
        uint256 shares = I4626(vault).balanceOf(account);
        bytes memory red = abi.encodeWithSelector(0xba087652, shares, account, account);
        checker.check(0, account, vault, VenueKind.ERC4626_VAULT, 0, red, noPerps);
        (ok,) = vault.call(red);
        assertTrue(ok, "redeem");
        vm.stopPrank();
        // ERC-4626 rounds down on deposit and on redeem
        assertGe(IERC20(asset).balanceOf(account), amount - 10);
    }

    function test_EthereumVaults() public {
        vm.createSelectFork(vm.envOr("ETH_RPC_URL", string("https://ethereum-rpc.publicnode.com")));
        LendingChecker checker = new LendingChecker();
        roundTrip(checker, 0xbeef088055857739C12CD3765F20b7679Def0f51, 10_000e6); // Steakhouse Prime USDC (V2)
        roundTrip(checker, 0x8c106EEDAd96553e64287A5A6839c3Cc78afA3D0, 10_000e6); // Gauntlet USDC Prime (V2)
        roundTrip(checker, 0xBEEF01735c132Ada46AA9aA4c54623cAA92A64CB, 10_000e6); // Steakhouse USDC
        roundTrip(checker, 0xbEef047a543E45807105E51A8BBEFCc5950fcfBa, 10_000e6); // Steakhouse USDT
        roundTrip(checker, 0xbeef003C68896c7D2c3c60d363e8d71a49Ab2bf9, 10_000e6); // Steakhouse Prime USDT (V2)
        roundTrip(checker, 0xb0c424116172B55CbB6dD3136F5989F7959e5B91, 10_000e6); // Spark Blue Chip USDT (V2)
        roundTrip(checker, 0xbeef0046fcab1dE47E41fB75BB3dC4Dfc94108E3, 5 ether); // Steakhouse Prime ETH (V2)
        roundTrip(checker, 0x5dbf760b4fd0cDdDe0366b33aEb338b2A6d77725, 5 ether); // KPK ETH Yield (V2)
        roundTrip(checker, 0x43fCd85E8D9D003D515f886891B7C742AC9f92da, 5 ether); // Gauntlet WETH Prime (V2)
    }

    function test_BaseVaults() public {
        vm.createSelectFork(vm.envOr("BASE_RPC_URL", string("https://base-rpc.publicnode.com")));
        LendingChecker checker = new LendingChecker();
        roundTrip(checker, 0xbeeff2490FEffa212faC2f6553682C219E6a8845, 10_000e6); // Steakhouse High Yield USDC Edition (V2)
        roundTrip(checker, 0xbeef0e0834849aCC03f0089F01f4F1Eeb06873C9, 10_000e6); // Steakhouse Prime USDC (V2)
        roundTrip(checker, 0xeE8F4eC5672F09119b96Ab6fB59C27E1b7e44b61, 10_000e6); // Gauntlet USDC Prime
    }

    function test_MonadVaults() public {
        vm.createSelectFork(vm.envOr("MONAD_RPC_URL", string("https://rpc.monad.xyz")));
        LendingChecker checker = new LendingChecker();
        roundTrip(checker, 0x80017bF0f793EBbE9679Cd61ff0e395B62CAbB59, 10_000e6); // August USDC (V2)
        roundTrip(checker, 0xdE16452C1f8CC209D8E9b104b7F240D9A251768B, 10_000e6); // August USPC (V2)
    }
}
