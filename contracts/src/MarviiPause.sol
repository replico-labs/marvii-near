// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// Marvii's emergency switch for session keys (CLAUDE.md Section 9: the only
/// emergency control, held by a multisig, can restrict and never grant).
///
/// While `paused` is on, every operation signed by a session key under a
/// policy that reads this switch reverts at its final `touch` call, so the
/// whole batch does nothing. Operations the passkey signs never go through a
/// session policy and keep working, so the owner can always revoke, move
/// funds or upgrade. Turning the switch off only restores what each passkey
/// already granted.
///
/// Immutable, no owner change: the holder is fixed at deployment, so this
/// contract's CREATE2 address (and so every policy's that reads it) names
/// the holder. A new holder means a new switch and a new policy version.
contract MarviiPause {
    error NotHolder();
    error NoHolder();

    event PausedSet(bool paused);

    address public immutable holder;
    bool public paused;

    constructor(address holder_) {
        if (holder_ == address(0)) revert NoHolder();
        holder = holder_;
    }

    function setPaused(bool paused_) external {
        if (msg.sender != holder) revert NotHolder();
        paused = paused_;
        emit PausedSet(paused_);
    }
}
