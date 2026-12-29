// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

/// Deposits feUSD into each Felix stability pool on a HyperEVM fork, from an
/// account with code and no approval, then withdraws half, after the checker
/// accepts each call.
contract FelixForkTest is Test {
    IToken constant FEUSD = IToken(0x02c6a2fA58cC01A18B8D9E00eA48d65E4dF26c70);
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;
    LendingChecker checker;

    function run(address pool, bytes memory data) internal {
        checker.check(0, account, pool, VenueKind.FELIX_SP, 0, data, noPerps);
        vm.prank(account);
        (bool ok, bytes memory ret) = pool.call(data);
        assertTrue(ok, string(ret));
    }

    function test_StabilityPools() public {
        vm.createSelectFork(vm.envOr("HYPEREVM_RPC_URL", string("https://rpc.hyperliquid.xyz/evm")));
        checker = new LendingChecker();
        vm.etch(account, hex"00");
        address[4] memory pools = [
            0x576c9c501473e01aE23748de28415a74425eFD6b,
            0xabF0369530205aE56dD4C49629474C65d1168924,
            0x56a346E0730cb209A93964C41CD36098030779ab,
            0xADfBa621a75bEceD7Dd1727B2067047b7EeedC8b
        ];
        deal(address(FEUSD), account, 400e18);
        for (uint256 i; i < 4; ++i) {
            run(pools[i], abi.encodeWithSelector(0xaeb4b970, 100e18, false));
            assertEq(FEUSD.allowance(account, pools[i]), 0);
        }
        assertEq(FEUSD.balanceOf(account), 0);
        run(pools[0], abi.encodeWithSelector(0xcfddf5f5, 50e18, true));
        run(pools[1], abi.encodeWithSelector(0xcfddf5f5, 100e18, true));
        assertEq(FEUSD.balanceOf(account), 150e18);
    }
}
