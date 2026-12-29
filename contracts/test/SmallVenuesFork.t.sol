// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {SwapChecker} from "../src/checkers/SwapChecker.sol";
import {StakingChecker} from "../src/checkers/StakingChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

/// LFJ on Monad and wBETH on BNB Chain, on forks of the latest block: each
/// call is accepted by its checker, then sent to the real contract.
contract SmallVenuesForkTest is Test {
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;

    struct LbPath {
        uint256[] pairBinSteps;
        uint8[] versions;
        address[] tokenPath;
    }

    function send(address target, uint256 value, bytes memory data) internal {
        vm.prank(account);
        (bool ok, bytes memory ret) = target.call{value: value}(data);
        assertTrue(ok, string(ret));
    }

    function test_LfjOnMonad() public {
        vm.createSelectFork(vm.envOr("MONAD_RPC_URL", string("https://rpc.monad.xyz")));
        SwapChecker checker = new SwapChecker();
        address router = 0x18556DA13313f3532c54711497A8FedAC273220E;
        address wmon = 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A;
        address usdc = 0x754704Bc059F8C67012fEd69BC8A327a5aafb603;
        LbPath memory p;
        p.pairBinSteps = new uint256[](1);
        p.pairBinSteps[0] = 10;
        p.versions = new uint8[](1);
        p.versions[0] = 3; // V2_2
        p.tokenPath = new address[](2);
        p.tokenPath[0] = wmon;
        p.tokenPath[1] = usdc;
        // LFJ's WMON/USDC pools hold almost no USDC (25 December), so sell
        // USDC first, funded from Curvance's cUSDC market, then buy some back.
        vm.prank(0x8EE9FC28B8Da872c38A496e9dDB9700bb7261774);
        (bool sent,) = usdc.call(abi.encodeWithSignature("transfer(address,uint256)", account, 100e6));
        require(sent);
        p.tokenPath[0] = usdc;
        p.tokenPath[1] = wmon;
        // token in, native out: USDC -> MON
        bytes memory d = abi.encodeWithSelector(0x9ab6156b, 100e6, 0, p, account, type(uint256).max);
        checker.check(0, account, router, VenueKind.LFJ_ROUTER, 0, d, noPerps);
        vm.prank(account);
        IToken(usdc).approve(router, 100e6);
        send(router, 0, d);
        uint256 got = account.balance;
        assertGt(got, 0);
        assertEq(IToken(usdc).balanceOf(account), 0);
        // native in: MON -> USDC
        p.tokenPath[0] = wmon;
        p.tokenPath[1] = usdc;
        d = abi.encodeWithSelector(0xb066ea7c, 0, p, account, type(uint256).max);
        checker.check(0, account, router, VenueKind.LFJ_ROUTER, got / 2, d, noPerps);
        send(router, got / 2, d);
        assertGt(IToken(usdc).balanceOf(account), 0);
    }

    function test_WbethOnBnb() public {
        vm.createSelectFork(vm.envOr("BSC_RPC_URL", string("https://bsc-rpc.publicnode.com")));
        StakingChecker checker = new StakingChecker();
        address wbeth = 0xa2E3356610840701BDf5611a53974510Ae27E2e1;
        address peg = 0x2170Ed0880ac9A755fd29B2688956BD959F933F8;
        deal(peg, account, 1 ether);
        bytes memory d = abi.encodeWithSelector(0x6e553f65, 1 ether, address(0));
        IVenueChecker.Effects memory e = checker.check(0, account, wbeth, VenueKind.WBETH, 0, d, noPerps);
        assertEq(e.pulls[0].token, peg);
        vm.prank(account);
        IToken(peg).approve(wbeth, 1 ether);
        send(wbeth, 0, d);
        uint256 got = IToken(wbeth).balanceOf(account);
        assertGt(got, 0);
        d = abi.encodeWithSelector(0xa0907283, got);
        checker.check(0, account, wbeth, VenueKind.WBETH, 0, d, noPerps);
        send(wbeth, 0, d);
        assertEq(IToken(wbeth).balanceOf(account), 0);
    }

    function test_MentoOnPolygon() public {
        vm.createSelectFork(vm.envOr("POLYGON_RPC_URL", string("https://polygon-bor-rpc.publicnode.com")));
        SwapChecker checker = new SwapChecker();
        address router = 0x1Eb1D6692057949D6129ee7742C53be019b22408;
        address usdc = 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359;
        address usdm = 0xBC69212B8E4d445b2307C9D32dD68E2A4Df00115;
        // One hop: Mento's EUR pools follow forex market hours and refuse
        // swaps when the market is closed (FXMarketClosed on 25 December).
        SwapChecker.MentoRoute[] memory r = new SwapChecker.MentoRoute[](1);
        r[0] = SwapChecker.MentoRoute(usdc, usdm, address(0));
        deal(usdc, account, 100e6);
        bytes memory d = abi.encodeWithSelector(0x3375aa2a, 100e6, 1, r, account, type(uint256).max);
        checker.check(0, account, router, VenueKind.MENTO_ROUTER, 0, d, noPerps);
        vm.prank(account);
        IToken(usdc).approve(router, 100e6);
        send(router, 0, d);
        assertEq(IToken(usdc).balanceOf(account), 0);
        assertGt(IToken(usdm).balanceOf(account), 0);
    }
}
