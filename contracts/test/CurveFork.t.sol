// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {SwapChecker} from "../src/checkers/SwapChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

/// Curve Router NG on an Ethereum fork, from an account with code: one swap
/// through each listed pool, each call checked first, with an exact approval
/// that is used up.
contract CurveForkTest is Test {
    address constant ROUTER = 0x45312ea0eFf7E09C83CBE249fa1d7598c4C8cd4e;
    address constant ETH = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
    address constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;
    address constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address constant STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;
    address constant WEETH = 0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee;
    address account = makeAddr("account");
    IVenueChecker.Perps noPerps;
    SwapChecker checker;

    function setUp() public {
        vm.createSelectFork(vm.envOr("ETHEREUM_RPC_URL", string("https://ethereum-rpc.publicnode.com")));
        checker = new SwapChecker();
        vm.etch(account, hex"00");
    }

    function swap(
        address pool,
        address from,
        address to,
        uint256 i,
        uint256 j,
        uint256 poolType,
        uint256 n,
        uint256 amount
    ) internal {
        address[11] memory route;
        route[0] = from;
        route[1] = pool;
        route[2] = to;
        uint256[5][5] memory params;
        params[0] = [i, j, 1, poolType, n];
        bytes memory data = abi.encodeWithSelector(0x371dc447, route, params, amount, uint256(1));
        uint256 value = from == ETH ? amount : 0;
        if (from == ETH) vm.deal(account, amount);
        else deal(from, account, amount);

        IVenueChecker.Effects memory e = checker.check(0, account, ROUTER, VenueKind.CURVE_ROUTER, value, data, noPerps);
        if (from != ETH) {
            assertEq(e.pulls[0].spender, ROUTER);
            assertEq(e.pulls[0].amount, amount);
            vm.prank(account);
            (bool okA,) = from.call(abi.encodeWithSignature("approve(address,uint256)", ROUTER, amount));
            assertTrue(okA);
        }
        uint256 before = to == ETH ? account.balance : IERC20(to).balanceOf(account);
        vm.prank(account);
        (bool ok, bytes memory ret) = ROUTER.call{value: value}(data);
        assertTrue(ok, string(ret));
        uint256 got = (to == ETH ? account.balance : IERC20(to).balanceOf(account)) - before;
        assertGt(got, 0);
        if (from != ETH) assertEq(IERC20(from).allowance(account, ROUTER), 0);
    }

    function test_EthStethNg() public {
        swap(0x21E27a5E5513D6e65C4f830167390997aA84843a, ETH, STETH, 0, 1, 1, 2, 1 ether);
    }

    function test_TricryptoUsdtWbtcWeth() public {
        swap(0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4, USDT, WETH, 0, 2, 30, 3, 1000e6);
    }

    function test_Tricrypto2() public {
        swap(0xD51a44d3FaE010294C616388b506AcdA1bfAAE46, USDT, WBTC, 0, 1, 3, 3, 1000e6);
    }

    function test_WethWeeth() public {
        swap(0xDB74dfDD3BB46bE8Ce6C33dC9D82777BCFc3dEd5, WETH, WEETH, 0, 1, 10, 2, 1 ether);
    }

    function test_UsdcUsdt() public {
        swap(0x4f493B7dE8aAC7d55F71853688b1F7C8F0243C85, USDC, USDT, 0, 1, 10, 2, 1000e6);
    }

    function test_TricryptoUsdcWbtcWeth() public {
        swap(0x7F86Bf177Dd4F3494b841a37e810A34dD56c829B, USDC, WETH, 0, 2, 30, 3, 1000e6);
    }

    function test_CbbtcWbtc() public {
        swap(0x839d6bDeDFF886404A6d7a788ef241e4e28F4802, CBBTC, WBTC, 0, 1, 10, 2, 0.01e8);
    }

    function test_ThreePoolAndSteth() public {
        swap(0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7, USDC, USDT, 1, 2, 1, 3, 1000e6);
        swap(0xDC24316b9AE028F1497c275EB9192a3Ea0f67022, ETH, STETH, 0, 1, 1, 2, 1 ether);
    }
}
