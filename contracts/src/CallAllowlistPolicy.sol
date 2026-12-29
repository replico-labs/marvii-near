// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {SessionPolicyBase} from "./SessionPolicyBase.sol";

/// Marvii call allowlist policy, version 1. Replaces ZeroDev's call policy,
/// which is missing on HyperEVM testnet and at different versions on the other
/// chains (docs/phase0.md).
///
/// The passkey approves a fixed list of (target, function) pairs when it
/// installs the permission. A rule can also pin the first argument to one
/// address, e.g. `approve` only with the DAO's staked token as spender.
///
/// Install data: the inactivity window (4 bytes, see SessionPolicyBase), then
/// `abi.encode(Rule[])`. Immutable: a new version is a new contract.
contract CallAllowlistPolicy is SessionPolicyBase {
    string public constant VERSION = "1.0.0";
    uint256 public constant MAX_RULES = 32;

    struct Rule {
        address target;
        bytes4 selector;
        bool pinFirstArg;
        address firstArg;
    }

    struct StoredRule {
        bool allowed;
        bool pinFirstArg;
        address firstArg;
    }

    error NoRules();
    error TooManyRules();
    error InvalidRule(uint256 index);
    error DuplicateRule(uint256 index);
    error CallNotAllowed(uint256 index, address target, bytes4 selector);
    error ArgumentNotAllowed(uint256 index);

    // ruleKey = keccak256(id, generation, target, selector); the account is the innermost key.
    mapping(bytes32 ruleKey => mapping(address account => StoredRule)) internal rules;

    /// Whether `account` may call `selector` on `target` under permission `id`.
    function isAllowed(bytes32 id, address account, address target, bytes4 selector)
        external
        view
        returns (bool allowed, bool pinFirstArg, address firstArg)
    {
        Install memory install = installs[id][account];
        if (!install.installed) return (false, false, address(0));
        StoredRule memory rule = rules[_ruleKey(id, install.generation, target, selector)][account];
        return (rule.allowed, rule.pinFirstArg, rule.firstArg);
    }

    function _onInstall(bytes32 id, address account, uint64 generation, bytes calldata data) internal override {
        Rule[] memory list = abi.decode(data, (Rule[]));
        if (list.length == 0) revert NoRules();
        if (list.length > MAX_RULES) revert TooManyRules();
        for (uint256 i; i < list.length; ++i) {
            Rule memory r = list[i];
            if (r.target == address(0) || r.target == account || r.target == address(this)) revert InvalidRule(i);
            if (r.pinFirstArg == (r.firstArg == address(0))) revert InvalidRule(i);
            StoredRule storage stored = rules[_ruleKey(id, generation, r.target, r.selector)][account];
            if (stored.allowed) revert DuplicateRule(i);
            stored.allowed = true;
            stored.pinFirstArg = r.pinFirstArg;
            stored.firstArg = r.firstArg;
        }
    }

    function _checkCall(Context memory ctx, uint256 index, address target, bytes calldata data) internal view override {
        bytes4 selector = data.length >= 4 ? bytes4(data[0:4]) : bytes4(0);
        StoredRule memory rule = rules[_ruleKey(ctx.id, ctx.generation, target, selector)][ctx.account];
        if (data.length < 4 || !rule.allowed) revert CallNotAllowed(index, target, selector);
        if (rule.pinFirstArg) {
            if (data.length < 36 || bytes32(data[4:36]) != bytes32(uint256(uint160(rule.firstArg)))) {
                revert ArgumentNotAllowed(index);
            }
        }
    }

    function _ruleKey(bytes32 id, uint64 generation, address target, bytes4 selector) private pure returns (bytes32) {
        return keccak256(abi.encode(id, generation, target, selector));
    }
}
