// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {MarviiPause} from "../src/MarviiPause.sol";
import {VenuePolicy} from "../src/VenuePolicy.sol";
import {IVenueTable, VenueTable} from "../src/VenueTable.sol";
import {MainnetVenueTable} from "../src/MainnetVenueTable.sol";
import {UniswapChecker} from "../src/checkers/UniswapChecker.sol";
import {SwapChecker} from "../src/checkers/SwapChecker.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {PerpsChecker} from "../src/checkers/PerpsChecker.sol";
import {StakingChecker} from "../src/checkers/StakingChecker.sol";
import {NftChecker} from "../src/checkers/NftChecker.sol";
import {OrderChecker} from "../src/checkers/OrderChecker.sol";

/// Deploys session policy version 1 (VenuePolicy), its venue table, the seven
/// checker modules and the pause switch, by CREATE2 through the standard
/// deterministic deployer (0x4e59…956C), so each lands at one address on
/// every chain (CLAUDE.md Section 9). Nothing here has an owner or a proxy.
///
/// Settings (environment):
///   MARVII_PAUSE_HOLDER  required: the address that can switch sessions off
///                        (a multisig). It is part of the switch's address,
///                        and so of the policy's: the same holder on every chain.
///   MARVII_NETWORK       "testnet" (default: VenueTable) or "mainnet"
///                        (MainnetVenueTable). Each gives its own policy address.
///
///   forge script script/DeployVenues.s.sol --offline --rpc-url <rpc>            # dry run: prints addresses
///   forge script script/DeployVenues.s.sol --offline --rpc-url <rpc> --broadcast --private-key ...
///
/// A re-run skips what is already deployed. After deploying, each address is
/// checked for code and the policy's wiring (table, switch) is read back.
contract DeployVenues is Script {
    /// One salt per release. Changing it moves every address.
    bytes32 public constant SALT = keccak256("marvii.policies.venue.v1");

    struct Deployment {
        address uniswap;
        address swap;
        address lending;
        address perps;
        address staking;
        address nft;
        address order;
        address table;
        address pause;
        address policy;
    }

    function run() external returns (Deployment memory d) {
        require(CREATE2_FACTORY.code.length > 0, "no CREATE2 deployer on this chain");
        address holder = vm.envAddress("MARVII_PAUSE_HOLDER");
        bool mainnet = _mainnet();
        d = predict(holder, mainnet);
        console.log("chain", block.chainid, mainnet ? "mainnet table" : "testnet table");

        vm.startBroadcast();
        _create(d.uniswap, type(UniswapChecker).creationCode);
        _create(d.swap, type(SwapChecker).creationCode);
        _create(d.lending, type(LendingChecker).creationCode);
        _create(d.perps, type(PerpsChecker).creationCode);
        _create(d.staking, type(StakingChecker).creationCode);
        _create(d.nft, type(NftChecker).creationCode);
        _create(d.order, type(OrderChecker).creationCode);
        _create(d.table, _tableInit(d, mainnet));
        _create(d.pause, abi.encodePacked(type(MarviiPause).creationCode, abi.encode(holder)));
        _create(d.policy, abi.encodePacked(type(VenuePolicy).creationCode, abi.encode(d.table, d.pause)));
        vm.stopBroadcast();

        check(d, holder);
        console.log("UniswapChecker ", d.uniswap);
        console.log("SwapChecker    ", d.swap);
        console.log("LendingChecker ", d.lending);
        console.log("PerpsChecker   ", d.perps);
        console.log("StakingChecker ", d.staking);
        console.log("NftChecker     ", d.nft);
        console.log("OrderChecker   ", d.order);
        console.log(mainnet ? "MainnetVenueTable" : "VenueTable     ", d.table);
        console.log("MarviiPause    ", d.pause);
        console.log("VenuePolicy    ", d.policy);
    }

    function predict(address holder, bool mainnet) public pure returns (Deployment memory d) {
        d.uniswap = _at(type(UniswapChecker).creationCode);
        d.swap = _at(type(SwapChecker).creationCode);
        d.lending = _at(type(LendingChecker).creationCode);
        d.perps = _at(type(PerpsChecker).creationCode);
        d.staking = _at(type(StakingChecker).creationCode);
        d.nft = _at(type(NftChecker).creationCode);
        d.order = _at(type(OrderChecker).creationCode);
        d.table = _at(_tableInit(d, mainnet));
        d.pause = _at(abi.encodePacked(type(MarviiPause).creationCode, abi.encode(holder)));
        d.policy = _at(abi.encodePacked(type(VenuePolicy).creationCode, abi.encode(d.table, d.pause)));
    }

    /// What a finished deployment must look like; a dry run (no code yet) skips it.
    function check(Deployment memory d, address holder) public view {
        if (d.policy.code.length == 0) return;
        address[10] memory all =
            [d.uniswap, d.swap, d.lending, d.perps, d.staking, d.nft, d.order, d.table, d.pause, d.policy];
        for (uint256 i; i < all.length; ++i) {
            require(all[i].code.length > 0, "missing code");
        }
        require(address(VenuePolicy(d.policy).table()) == d.table, "policy table");
        require(VenuePolicy(d.policy).pauseSwitch() == d.pause, "policy switch");
        require(MarviiPause(d.pause).holder() == holder, "switch holder");
        require(keccak256(bytes(VenuePolicy(d.policy).VERSION())) == keccak256("1.0.0"), "policy version");
    }

    function _tableInit(Deployment memory d, bool mainnet) internal pure returns (bytes memory) {
        bytes memory args = abi.encode(d.uniswap, d.swap, d.lending, d.perps, d.staking, d.nft, d.order);
        return abi.encodePacked(mainnet ? type(MainnetVenueTable).creationCode : type(VenueTable).creationCode, args);
    }

    function _at(bytes memory init) internal pure returns (address) {
        return vm.computeCreate2Address(SALT, keccak256(init), CREATE2_FACTORY);
    }

    function _create(address expected, bytes memory init) internal {
        if (expected.code.length > 0) return;
        (bool ok, bytes memory out) = CREATE2_FACTORY.call(abi.encodePacked(SALT, init));
        require(ok && out.length == 20 && address(bytes20(out)) == expected, "CREATE2 deployment failed");
    }

    function _mainnet() internal view returns (bool) {
        bytes32 n = keccak256(bytes(vm.envOr("MARVII_NETWORK", string("testnet"))));
        require(n == keccak256("testnet") || n == keccak256("mainnet"), "MARVII_NETWORK is testnet or mainnet");
        return n == keccak256("mainnet");
    }
}
