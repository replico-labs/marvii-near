// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {PackedUserOperation} from "kernel/interfaces/PackedUserOperation.sol";
import {Execution} from "kernel/types/Structs.sol";
import {VenuePolicy, IVenueCalls} from "../src/VenuePolicy.sol";
import {VenueTable, VenueKind} from "../src/VenueTable.sol";
import {MarviiPause} from "../src/MarviiPause.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {UniswapChecker} from "../src/checkers/UniswapChecker.sol";
import {SwapChecker} from "../src/checkers/SwapChecker.sol";
import {PerpsChecker} from "../src/checkers/PerpsChecker.sol";
import {StakingChecker} from "../src/checkers/StakingChecker.sol";
import {NftChecker} from "../src/checkers/NftChecker.sol";
import {OrderChecker} from "../src/checkers/OrderChecker.sol";
import {KernelFork, IKernel} from "./KernelFork.sol";

interface IKernelFactoryView {
    function getAddress(bytes calldata data, bytes32 salt) external view returns (address);
    function createAccount(bytes calldata data, bytes32 salt) external payable returns (address);
}

interface IERC20View {
    function balanceOf(address) external view returns (uint256);
}

/// The setup flow end to end on a Base Sepolia fork (CLAUDE.md Section 3,
/// steps 4 and 5), against the vendor's real EntryPoint 0.7, Kernel v3.3,
/// passkey validator 0.0.3 and ECDSA signer:
/// 1. one passkey-signed operation deploys the account (initCode) and
///    installs the session (VenuePolicy + the session key);
/// 2. the session key uses a venue, ending with the policy's touch;
/// 3. the pause switch stops it, and turning it off restores it;
/// 4. the passkey revokes the session, and the key stops validating.
contract SetupFlowForkTest is KernelFork {
    bytes4 constant PERMISSION = 0x7e4e0001;
    uint32 constant WINDOW = 90 days;
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address friend = makeAddr("friend");

    VenuePolicy policy;
    MarviiPause pause;
    address sessionKey;
    uint256 sessionPk;
    bytes initData;
    bytes32 constant SALT = bytes32(uint256(1));

    function setUp() public {
        setUpKernel();
        VenueTable table = new VenueTable(
            address(new UniswapChecker()),
            address(new SwapChecker()),
            address(new LendingChecker()),
            address(new PerpsChecker()),
            address(new StakingChecker()),
            address(new NftChecker()),
            address(new OrderChecker())
        );
        pause = new MarviiPause(address(this));
        policy = new VenuePolicy(table, address(pause));
        (sessionKey, sessionPk) = makeAddrAndKey("session key");

        // A second, not yet deployed account for the same passkey.
        (uint256 x, uint256 y) = vm.publicKeyP256(passkeyKey);
        initData = abi.encodeCall(
            IKernel.initialize,
            (
                bytes21(abi.encodePacked(bytes1(0x01), passkeyValidator)),
                address(0),
                abi.encode(x, y, keccak256("test authenticator id")),
                "",
                new bytes[](0)
            )
        );
        account = payable(IKernelFactoryView(address(factory)).getAddress(initData, SALT));
        vm.deal(account, 1 ether);
    }

    function grant() internal view returns (bytes memory) {
        VenuePolicy.Grant memory g;
        g.venues = uint256(1) << VenueKind.WRAPPER;
        g.caps = new VenuePolicy.Cap[](1);
        g.caps[0] = VenuePolicy.Cap(WETH, 0.5 ether, 0);
        g.recipients = new address[](1);
        g.recipients[0] = friend;
        return abi.encodePacked(WINDOW, abi.encode(g));
    }

    /// Wrap `amount` ETH (not charged: the value stays in the account), then
    /// the closing touch.
    function wrap(uint256 amount) internal view returns (PackedUserOperation memory) {
        Execution[] memory calls = new Execution[](2);
        calls[0] = Execution(WETH, amount, abi.encodeCall(IVenueCalls.deposit, ()));
        calls[1] = Execution(address(policy), 0, abi.encodeCall(policy.touch, (bytes32(PERMISSION))));
        return sessionOp(PERMISSION, sessionPk, batch(calls));
    }

    /// Pay `amount` WETH to the listed friend, charged against the WETH cap.
    function pay(uint256 amount) internal view returns (PackedUserOperation memory) {
        bytes32[] memory meters = new bytes32[](1);
        uint256[] memory amounts = new uint256[](1);
        meters[0] = policy.meterOf(policy.SPEND(), WETH);
        amounts[0] = amount;
        Execution[] memory calls = new Execution[](3);
        calls[0] = Execution(WETH, 0, abi.encodeWithSignature("transfer(address,uint256)", friend, amount));
        calls[1] = Execution(address(policy), 0, abi.encodeCall(policy.charge, (bytes32(PERMISSION), meters, amounts)));
        calls[2] = Execution(address(policy), 0, abi.encodeCall(policy.touch, (bytes32(PERMISSION))));
        return sessionOp(PERMISSION, sessionPk, batch(calls));
    }

    function test_SetupUseCapPauseRevoke() public {
        // 1. Deploy and install in one passkey-signed operation.
        assertEq(account.code.length, 0, "not deployed yet");
        PackedUserOperation memory op =
            baseOp(entryPoint.getNonce(account, 0), installCallData(PERMISSION, address(policy), grant(), sessionKey));
        op.initCode =
            abi.encodePacked(address(factory), abi.encodeCall(IKernelFactoryView.createAccount, (initData, SALT)));
        op.signature = passkeySignature(entryPoint.getUserOpHash(op));
        assertTrue(handle(op), string(lastRevert));
        assertGt(account.code.length, 0, "deployed");
        assertTrue(policy.isInitialized(account), "session installed");

        // 2. The session key wraps ETH and pays the listed friend within the cap.
        assertTrue(handle(wrap(0.8 ether)), string(lastRevert));
        assertGt(policy.expiresAt(bytes32(PERMISSION), account), 0, "touch recorded");
        assertTrue(handle(pay(0.3 ether)), string(lastRevert));
        assertEq(IERC20View(WETH).balanceOf(friend), 0.3 ether);
        // Over the day's 0.5 WETH cap: the charge reverts, nothing moves.
        assertFalse(handle(pay(0.3 ether)));
        assertEq(IERC20View(WETH).balanceOf(friend), 0.3 ether, "over the cap");

        // 3. The switch stops it; turning it off restores it.
        pause.setPaused(true);
        assertFalse(handle(pay(0.1 ether)));
        assertEq(IERC20View(WETH).balanceOf(friend), 0.3 ether, "nothing paid while paused");
        pause.setPaused(false);
        assertTrue(handle(pay(0.1 ether)), string(lastRevert));
        assertEq(IERC20View(WETH).balanceOf(friend), 0.4 ether);

        // 4. The passkey revokes; the session key can't validate any more.
        assertTrue(revokePermission(PERMISSION, 1), string(lastRevert));
        assertFalse(policy.isInitialized(account), "policy uninstalled");
        PackedUserOperation memory late = wrap(0.01 ether);
        vm.expectRevert();
        submit(late);
    }

    function test_OnePasskeySignatureIsForOneChainOnly() public {
        // The passkey validator 0.0.3 checks the WebAuthn challenge against
        // this operation's hash, which EntryPoint 0.7 builds with the chain
        // id: the same operation signed for another chain fails here.
        PackedUserOperation memory op =
            baseOp(entryPoint.getNonce(account, 0), installCallData(PERMISSION, address(policy), grant(), sessionKey));
        op.initCode =
            abi.encodePacked(address(factory), abi.encodeCall(IKernelFactoryView.createAccount, (initData, SALT)));
        bytes32 here = entryPoint.getUserOpHash(op);
        vm.chainId(10143);
        bytes32 monadHash = entryPoint.getUserOpHash(op);
        vm.chainId(84532); // literal: the compiler may re-read block.chainid
        assertEq(block.chainid, 84532);
        assertTrue(monadHash != here, "hash depends on the chain");
        op.signature = passkeySignature(monadHash);
        vm.expectRevert();
        submit(op);
    }
}
