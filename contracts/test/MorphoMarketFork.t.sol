// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {LendingChecker, IMorpho} from "../src/checkers/LendingChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

/// Collateral in, borrow, repay, collateral out, on the listed Morpho Blue
/// markets, on forks of the latest block; the checker accepts each call first.
contract MorphoMarketForkTest is Test {
    address constant MORPHO = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;
    LendingChecker checker;

    function run(IMorpho.MarketParams memory m, uint256 collateral, uint256 debt) internal {
        checker = new LendingChecker();
        deal(m.collateralToken, account, collateral);
        deal(m.loanToken, account, 0);
        vm.startPrank(account);
        IERC20(m.collateralToken).approve(MORPHO, collateral);
        call(abi.encodeWithSelector(0x238d6579, m, collateral, account, bytes("")));
        call(abi.encodeWithSelector(0x50d8cd4b, m, debt, uint256(0), account, account));
        assertEq(IERC20(m.loanToken).balanceOf(account), debt);
        // repay what was borrowed: no interest accrues in the same block
        IERC20(m.loanToken).approve(MORPHO, debt);
        call(abi.encodeWithSelector(0x20b76e81, m, debt, uint256(0), account, bytes("")));
        // repaying by assets rounds the debt shares down, leaving a few wei of
        // debt, so a sliver of collateral stays behind it
        call(abi.encodeWithSelector(0x8720316d, m, collateral - collateral / 1e6, account, account));
        assertEq(IERC20(m.collateralToken).balanceOf(account), collateral - collateral / 1e6);
        vm.stopPrank();
    }

    function call(bytes memory d) internal {
        checker.check(0, account, MORPHO, VenueKind.MORPHO, 0, d, noPerps);
        (bool ok, bytes memory r) = MORPHO.call(d);
        if (!ok) assembly { revert(add(r, 32), mload(r)) }
    }

    function test_EthereumCbBtcUsdc() public {
        vm.createSelectFork(vm.envOr("ETH_RPC_URL", string("https://ethereum-rpc.publicnode.com")));
        run(
            IMorpho.MarketParams(
                0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48,
                0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf,
                0xA6D6950c9F177F1De7f7757FB33539e3Ec60182a,
                0x870aC11D48B15DB9a138Cf899d20F13F79Ba00BC,
                0.86e18
            ),
            1e8,
            10_000e6
        );
    }

    function test_EthereumWstEthUsdc() public {
        vm.createSelectFork(vm.envOr("ETH_RPC_URL", string("https://ethereum-rpc.publicnode.com")));
        run(
            IMorpho.MarketParams(
                0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48,
                0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0,
                0xe087AD7FE989cF63F8383579D160a20Ee7e69F9F,
                0x870aC11D48B15DB9a138Cf899d20F13F79Ba00BC,
                0.86e18
            ),
            10 ether,
            5_000e6
        );
    }

    function test_BaseWethUsdc() public {
        vm.createSelectFork(vm.envOr("BASE_RPC_URL", string("https://base-rpc.publicnode.com")));
        run(
            IMorpho.MarketParams(
                0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913,
                0x4200000000000000000000000000000000000006,
                0xFEa2D58cEfCb9fcb597723c6bAE66fFE4193aFE4,
                0x46415998764C29aB2a25CbeA6254146D50D22687,
                0.86e18
            ),
            10 ether,
            5_000e6
        );
    }
}
