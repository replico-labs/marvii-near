// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// A checker for orders a session key signs (ERC-1271). Reverts when the
/// order isn't allowed; otherwise returns the order's EIP-712 digest, the
/// collateral it spends and the most it spends.
interface IOrderChecker {
    function checkOrder(address account, address exchange, uint8 kind, bytes calldata data)
        external
        view
        returns (bytes32 hash, address token, uint256 amount);
}
