// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {CallAllowlistPolicy} from "../src/CallAllowlistPolicy.sol";

/// Deploys Marvii's policies by CREATE2 through the standard deterministic
/// deployer (0x4e59…956C, Foundry's default), so each lands at one address on
/// every chain (CLAUDE.md Section 9). The addresses depend on the exact
/// bytecode (pinned compiler settings in foundry.toml) and the salt.
///
///   forge script script/Deploy.s.sol --rpc-url <rpc> --broadcast --private-key ...
///
/// Without --broadcast it only prints the addresses. Already-deployed
/// contracts are checked and skipped, so a re-run is safe.
contract Deploy is Script {
    /// One salt per release. Changing it moves every address.
    bytes32 public constant SALT = keccak256("marvii.policies.v1");

    struct Deployment {
        CallAllowlistPolicy allowlistPolicy;
    }

    function run() external returns (Deployment memory d) {
        require(CREATE2_FACTORY.code.length > 0, "no CREATE2 deployer on this chain");
        d = predict();
        console.log("chain", block.chainid);

        vm.startBroadcast();
        if (address(d.allowlistPolicy).code.length == 0) {
            require(
                address(new CallAllowlistPolicy{salt: SALT}()) == address(d.allowlistPolicy), "allowlist policy address"
            );
        }
        vm.stopBroadcast();

        check(d);
        console.log("CallAllowlistPolicy  ", address(d.allowlistPolicy));
    }

    function predict() public pure returns (Deployment memory d) {
        d.allowlistPolicy =
            CallAllowlistPolicy(vm.computeCreate2Address(SALT, keccak256(type(CallAllowlistPolicy).creationCode)));
    }

    /// What a finished deployment must look like.
    function check(Deployment memory d) public view {
        if (address(d.allowlistPolicy).code.length == 0) return; // dry run
        require(keccak256(bytes(d.allowlistPolicy.VERSION())) == keccak256("1.0.0"), "allowlist policy version");
    }
}
