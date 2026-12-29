// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {UniswapChecker} from "../src/checkers/UniswapChecker.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {IVenueChecker} from "../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../src/VenueTable.sol";

interface IToken {
    function approve(address, uint256) external returns (bool);
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

interface IVault {
    function deposit(uint256, address) external returns (uint256);
    function redeem(uint256, address, address) external returns (uint256);
}

/// Proves Tempo venues on the live chain. Tempo's tokens are precompiles a
/// Foundry fork can't run, so script/prove-tempo-venues.sh places this code,
/// by an eth_call state override, at an address that already holds the
/// tokens. Each call passes our checker first, then runs for real inside the
/// eth_call. Nothing is sent.
contract TempoProbe {
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant ROUTER = 0xA2Dc7d0266f0CC50b3eEaF36c9BFCeCFF1BEea91;
    IVenueChecker.Perps noPerps;

    error Failed(string step, bytes reason);

    function _run(string memory step, address target, bytes memory data) private {
        (bool ok, bytes memory ret) = target.call(data);
        if (!ok) revert Failed(step, ret);
    }

    /// Deposits `amount` of the vault's asset into an ERC-4626 vault and
    /// redeems every share. Returns the shares, the assets back, and the
    /// allowance left after the deposit.
    function vault(address v, address asset, uint256 amount)
        external
        returns (uint256 shares, uint256 back, uint256 left)
    {
        LendingChecker checker = new LendingChecker();
        bytes memory dep = abi.encodeWithSelector(0x6e553f65, amount, address(this));
        IVenueChecker.Effects memory e =
            checker.check(0, address(this), v, VenueKind.ERC4626_VAULT, 0, dep, noPerps);
        require(e.pulls[0].token == asset && e.pulls[0].amount == amount, "deposit effects");
        IToken(asset).approve(v, amount);
        _run("deposit", v, dep);
        left = IToken(asset).allowance(address(this), v);
        shares = IToken(v).balanceOf(address(this));
        uint256 before = IToken(asset).balanceOf(address(this));
        bytes memory red = abi.encodeWithSelector(0xba087652, shares, address(this), address(this));
        checker.check(0, address(this), v, VenueKind.ERC4626_VAULT, 0, red, noPerps);
        _run("redeem", v, red);
        back = IToken(asset).balanceOf(address(this)) - before;
    }

    /// Swaps `amountIn` of currency0 for currency1 on a hookless V4 pool
    /// through Permit2 and the Universal Router. Returns what was spent and
    /// what was received.
    function swapV4(address c0, address c1, uint24 fee, int24 spacing, uint128 amountIn)
        external
        returns (uint256 spent, uint256 got)
    {
        UniswapChecker checker = new UniswapChecker();
        uint256 b0 = IToken(c0).balanceOf(address(this));
        uint256 b1 = IToken(c1).balanceOf(address(this));
        IToken(c0).approve(PERMIT2, amountIn);
        bytes memory p2 = abi.encodeWithSelector(0x87517c45, c0, ROUTER, uint160(amountIn), uint48(0));
        checker.check(0, address(this), PERMIT2, VenueKind.PERMIT2, 0, p2, noPerps);
        _run("permit2", PERMIT2, p2);

        UniswapChecker.V4Single memory s =
            UniswapChecker.V4Single(UniswapChecker.PoolKey(c0, c1, fee, spacing, address(0)), true, amountIn, 1, "");
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(s);
        params[1] = abi.encode(c0, uint256(amountIn));
        params[2] = abi.encode(c1, uint256(1));
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(abi.encodePacked(uint8(0x06), uint8(0x0c), uint8(0x0f)), params);
        bytes memory exec = abi.encodeWithSelector(0x3593564c, hex"10", inputs, block.timestamp + 600);
        IVenueChecker.Effects memory e =
            checker.check(0, address(this), ROUTER, VenueKind.UNIVERSAL_ROUTER, 0, exec, noPerps);
        require(e.pulls[0].token == c0 && e.pulls[0].amount == amountIn, "swap effects");
        _run("swap", ROUTER, exec);
        spent = b0 - IToken(c0).balanceOf(address(this));
        got = IToken(c1).balanceOf(address(this)) - b1;
    }
}
