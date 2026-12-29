// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IVenueChecker} from "./IVenueChecker.sol";

/// Shared helpers for venue checkers: building the Effects a call reports.
abstract contract CheckerBase is IVenueChecker {
    /// The policy's meter kinds (VenuePolicy.SPEND, BORROW, PERP_SIZE).
    uint8 internal constant SPEND = 1;
    uint8 internal constant BORROW = 2;
    uint8 internal constant PERP_SIZE = 3;
    /// Not a cap: the call credits `token`, an address that must be a
    /// recipient the grant lists (IVenueChecker.Meter).
    uint8 internal constant CREDIT = 4;

    /// The native coin, in tokens and meters.
    address internal constant NATIVE = address(0);
    uint256 internal constant BPS = 10_000;

    // Chain IDs
    uint256 internal constant ETHEREUM = 1;
    uint256 internal constant OPTIMISM = 10;
    uint256 internal constant BNB = 56;
    uint256 internal constant BNB_TESTNET = 97;
    uint256 internal constant POLYGON = 137;
    uint256 internal constant MONAD = 143;
    uint256 internal constant HYPEREVM = 999;
    uint256 internal constant HYPEREVM_TESTNET = 998;
    uint256 internal constant TEMPO_TESTNET = 42431;
    uint256 internal constant TEMPO = 4217;
    uint256 internal constant BASE = 8453;
    uint256 internal constant MONAD_TESTNET = 10143;
    uint256 internal constant ARBITRUM = 42161;
    uint256 internal constant AVALANCHE = 43114;
    uint256 internal constant FUJI = 43113;
    uint256 internal constant AMOY = 80002;
    uint256 internal constant BASE_SEPOLIA = 84532;
    uint256 internal constant ARBITRUM_SEPOLIA = 421614;
    uint256 internal constant SEPOLIA = 11155111;
    uint256 internal constant OP_SEPOLIA = 11155420;

    function _sel(bytes calldata data) internal pure returns (bytes4) {
        return data.length >= 4 ? bytes4(data[0:4]) : bytes4(0);
    }

    function _empty() internal pure returns (Effects memory e) {
        e.tokens = new address[](0);
        e.listed = new address[](0);
        e.pulls = new Pull[](0);
        e.meters = new Meter[](0);
    }

    /// The call only touches `token` (it must be granted), spending nothing.
    function _touch(address token) internal pure returns (Effects memory e) {
        e = _empty();
        e.tokens = new address[](1);
        e.tokens[0] = token;
    }

    function _touch2(address a, address b) internal pure returns (Effects memory e) {
        e = _empty();
        e.tokens = new address[](2);
        e.tokens[0] = a;
        e.tokens[1] = b;
    }

    /// `spender` takes `amount` of `token` from the account, which counts as spending.
    function _spend(address spender, address token, uint256 amount, bool exact)
        internal
        pure
        returns (Effects memory e)
    {
        e = _touch(token);
        e.pulls = new Pull[](1);
        e.pulls[0] = Pull(spender, token, amount, exact);
        e.meters = new Meter[](1);
        e.meters[0] = Meter(SPEND, token, amount);
    }

    /// The call sends `amount` of the native coin with it, which counts as spending.
    function _spendNative(uint256 amount) internal pure returns (Effects memory e) {
        e = _touch(NATIVE);
        e.meters = new Meter[](1);
        e.meters[0] = Meter(SPEND, NATIVE, amount);
    }

    /// `spender` takes up to `amount` of `token` to repay a debt: not spending,
    /// and the allowance may be left over, so the batch must reset it.
    function _repay(address spender, address token, uint256 amount, bool exact)
        internal
        pure
        returns (Effects memory e)
    {
        e = _touch(token);
        e.pulls = new Pull[](1);
        e.pulls[0] = Pull(spender, token, amount, exact);
    }

    /// The account borrows `amount` of `token` (a listed asset), counted
    /// toward the borrow cap.
    function _borrow(address token, uint256 amount) internal pure returns (Effects memory e) {
        e = _empty();
        e.listed = new address[](1);
        e.listed[0] = token;
        e.meters = new Meter[](1);
        e.meters[0] = Meter(BORROW, token, amount);
    }

    /// Adds a token the call touches to `e`.
    function _also(Effects memory e, address token) internal pure returns (Effects memory) {
        address[] memory t = new address[](e.tokens.length + 1);
        for (uint256 i; i < e.tokens.length; ++i) {
            t[i] = e.tokens[i];
        }
        t[e.tokens.length] = token;
        e.tokens = t;
        return e;
    }

    function _deny(uint256 index, address target, bytes calldata data) internal pure {
        revert CallNotAllowed(index, target, _sel(data));
    }
}
