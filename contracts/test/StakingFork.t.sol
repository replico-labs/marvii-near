// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {StakingChecker} from "../src/checkers/StakingChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

/// Stakes and asks to withdraw through the real Lista, sAVAX and Kintsu
/// contracts on forks of the latest block, after the checker accepts each
/// call, so the selectors, argument layouts and the token each one mints are
/// proved against the deployed code.
contract StakingForkTest is Test {
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;
    StakingChecker checker;

    function run(address target, uint8 kind, uint256 value, bytes memory data) internal {
        checker.check(0, account, target, kind, value, data, noPerps);
        vm.prank(account);
        (bool ok, bytes memory ret) = target.call{value: value}(data);
        assertTrue(ok, string(ret));
    }

    function fork(string memory name, string memory url) internal {
        vm.createSelectFork(vm.envOr(name, url));
        checker = new StakingChecker();
        vm.deal(account, 100 ether);
    }

    function test_Lista() public {
        fork("BSC_RPC_URL", "https://bsc-rpc.publicnode.com");
        address manager = 0x1adB950d8bB3dA4bE104211D5AB038628e477fE6;
        IToken slis = IToken(0xB0b84D294e0C75A6abe60171b70edEb2EFd14A1B);
        run(manager, VenueKind.LISTA, 1 ether, abi.encodeWithSelector(0xd0e30db0));
        uint256 got = slis.balanceOf(account);
        assertGt(got, 0);
        vm.prank(account);
        slis.approve(manager, got);
        run(manager, VenueKind.LISTA, 0, abi.encodeWithSelector(0x745400c9, got));
        assertEq(slis.balanceOf(account), 0);
    }

    function test_Savax() public {
        fork("AVALANCHE_RPC_URL", "https://avalanche-c-chain-rpc.publicnode.com");
        address savax = 0x2b2C81e08f1Af8835a78Bb2A90AE924ACE0eA4bE;
        run(savax, VenueKind.SAVAX, 1 ether, abi.encodeWithSelector(0x5bcb2fc6));
        uint256 got = IToken(savax).balanceOf(account);
        assertGt(got, 0);
        run(savax, VenueKind.SAVAX, 0, abi.encodeWithSelector(0xc9d2ff9d, got));
        assertEq(IToken(savax).balanceOf(account), 0);
    }

    function test_ShMonad() public {
        fork("MONAD_RPC_URL", "https://rpc.monad.xyz");
        vm.etch(account, hex"00"); // the account has code, as a smart account does
        address shmon = 0x1B68626dCa36c7fE922fD2d55E4f631d962dE19c;
        run(shmon, VenueKind.SHMONAD, 10 ether, abi.encodeWithSelector(0x6e553f65, 10 ether, account));
        uint256 got = IToken(shmon).balanceOf(account);
        assertGt(got, 0);
        // redeem half now (less the unstake fee), queue the rest
        uint256 before = account.balance;
        run(shmon, VenueKind.SHMONAD, 0, abi.encodeWithSelector(0x421c885d, got / 2, account, account, 1));
        assertGt(account.balance, before);
        run(shmon, VenueKind.SHMONAD, 0, abi.encodeWithSelector(0x23095721, got - got / 2));
        assertEq(IToken(shmon).balanceOf(account), 0);
    }

    function test_Kintsu() public {
        fork("MONAD_RPC_URL", "https://rpc.monad.xyz");
        address smon = 0xA3227C5969757783154C60bF0bC1944180ed81B9;
        run(smon, VenueKind.KINTSU, 10 ether, abi.encodeWithSelector(0x1c3477dd, uint96(0), account));
        uint256 got = IToken(smon).balanceOf(account);
        assertGt(got, 0);
        run(smon, VenueKind.KINTSU, 0, abi.encodeWithSelector(0x24f67e18, uint96(got), uint96(0)));
        assertEq(IToken(smon).balanceOf(account), 0);
    }

    function test_Magma() public {
        fork("MONAD_RPC_URL", "https://rpc.monad.xyz");
        vm.etch(account, hex"00");
        // Foundry has no Monad staking precompile: a stub at 0x1000 answers
        // true to everything, so this proves Magma's own calls, not staking.
        vm.etch(address(0x1000), hex"600160005260206000f3");
        address gmon = 0x8498312A6B3CbD158bf0c93AbdCF29E6e4F55081;
        run(gmon, VenueKind.MAGMA, 10 ether, abi.encodeWithSelector(0x5f3896d3, account, uint256(0)));
        uint256 got = IToken(gmon).balanceOf(account);
        assertGt(got, 0);
        run(gmon, VenueKind.MAGMA, 0, abi.encodeWithSelector(0x7d41c86e, got, account, account));
        assertEq(IToken(gmon).balanceOf(account), 0);
    }

    function test_Kinetiq() public {
        fork("HYPEREVM_RPC_URL", "https://rpc.hyperliquid.xyz/evm");
        vm.etch(account, hex"00");
        address manager = 0x393D0B87Ed38fc779FD9611144aE649BA6082109;
        IToken khype = IToken(0xfD739d4e423301CE9385c1fb8850539D657C296D);
        run(manager, VenueKind.KINETIQ, 10 ether, abi.encodeWithSelector(0x3a4b66f1));
        uint256 got = khype.balanceOf(account);
        assertGt(got, 0);
        vm.prank(account);
        khype.approve(manager, got);
        run(manager, VenueKind.KINETIQ, 0, abi.encodeWithSelector(0x6b174f35, got));
        assertEq(khype.balanceOf(account), 0);
    }

    function test_KintsuHype() public {
        fork("HYPEREVM_RPC_URL", "https://rpc.hyperliquid.xyz/evm");
        vm.etch(account, hex"00");
        address vault = 0xDDC126c12F9F8DF5a6fC273f6D43C1E21b4d2945;
        IToken shype = IToken(0xBeF0142A0955a7d5dcCe5C2A13Fb84E332669D2d);
        run(vault, VenueKind.KINTSU, 1 ether, abi.encodeWithSelector(0xf340fa01, account));
        uint256 got = shype.balanceOf(account);
        assertGt(got, 0);
        vm.prank(account);
        shype.approve(vault, got);
        run(vault, VenueKind.KINTSU, 0, abi.encodeWithSelector(0xb17033b6, uint96(got)));
        assertEq(shype.balanceOf(account), 0);
        run(vault, VenueKind.KINTSU, 0, abi.encodeWithSelector(0x1610247b, 0));
        assertEq(shype.balanceOf(account), got);
    }
}
