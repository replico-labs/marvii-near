// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test, Vm} from "forge-std/Test.sol";
import {IEntryPoint} from "kernel/interfaces/IEntryPoint.sol";
import {IPaymaster} from "kernel/interfaces/IPaymaster.sol";
import {PackedUserOperation} from "kernel/interfaces/PackedUserOperation.sol";
import {Execution} from "kernel/types/Structs.sol";
import {Base64} from "solady/utils/Base64.sol";

/// The Kernel v3.3 functions the tests call (kernel/Kernel.sol).
interface IKernel {
    struct ValidationConfig {
        uint32 nonce;
        address hook;
    }

    function initialize(
        bytes21 rootValidator,
        address hook,
        bytes calldata validatorData,
        bytes calldata hookData,
        bytes[] calldata initConfig
    ) external;
    function execute(bytes32 mode, bytes calldata executionCalldata) external payable;
    function installValidations(
        bytes21[] calldata vIds,
        ValidationConfig[] memory configs,
        bytes[] calldata validationData,
        bytes[] calldata hookData
    ) external payable;
    function uninstallValidation(bytes21 vId, bytes calldata deinitData, bytes calldata hookDeinitData)
        external
        payable;
    function grantAccess(bytes21 vId, bytes4 selector, bool allow) external payable;
    function upgradeTo(address newImplementation) external payable;
    function rootValidator() external view returns (bytes21);
    function currentNonce() external view returns (uint32);
    function validationConfig(bytes21 vId) external view returns (ValidationConfig memory);
}

interface IKernelFactory {
    function createAccount(bytes calldata data, bytes32 salt) external payable returns (address);
}

/// Sponsors every operation, as ZeroDev's paymaster does for Marvii's.
contract TestPaymaster is IPaymaster {
    function validatePaymasterUserOp(PackedUserOperation calldata, bytes32, uint256)
        external
        pure
        returns (bytes memory, uint256)
    {
        return ("", 0);
    }

    function postOp(PostOpMode, bytes calldata, uint256, uint256) external {}
}

/// A real Kernel v3.3 account on a Base Sepolia fork: the vendor's EntryPoint
/// 0.7, Kernel factory, passkey validator 0.0.3 and ECDSA signer, at the
/// addresses in vendor-addresses.json (written by `pnpm vendor:addresses`).
/// The passkey is a P-256 key signing WebAuthn assertions the way a phone does.
abstract contract KernelFork is Test {
    // Pinned so runs are repeatable and Foundry can cache the fork. The public
    // node keeps only recent history, so this moves forward now and then.
    uint256 internal constant FORK_BLOCK = 70_000_000;
    bytes32 internal constant ERC1967_IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    uint256 internal constant P256_N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551;

    bytes32 internal constant MODE_SINGLE = bytes32(0);
    bytes32 internal constant MODE_BATCH = bytes32(bytes1(0x01));
    bytes32 internal constant MODE_DELEGATECALL = bytes32(bytes1(0xff));

    IEntryPoint internal entryPoint;
    IKernelFactory internal factory;
    address internal passkeyValidator;
    address internal ecdsaSigner;

    uint256 internal passkeyKey = 0x8f3c1e5b2a7d4f6091c3e8b5a2d7f4c6e1b3a5d7f9c2e4b6a8d0f1c3e5b7a9d1;
    address payable internal account;
    address payable internal bundler = payable(makeAddr("bundler"));
    address internal paymaster;
    /// The revert data of the last operation `handle` sent whose calls failed.
    bytes internal lastRevert;

    function setUpKernel() internal {
        setUpKernelOn(vm.envOr("BASE_SEPOLIA_RPC_URL", string("https://sepolia.base.org")), FORK_BLOCK);
    }

    /// The same, on another chain where the vendor contracts sit at the same
    /// addresses. Block 0 forks the latest block (public mainnet nodes serve
    /// only recent state).
    function setUpKernelOn(string memory rpc, uint256 forkBlock) internal {
        if (forkBlock == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, forkBlock);
        string memory json = vm.readFile("vendor-addresses.json");
        entryPoint = IEntryPoint(vm.parseJsonAddress(json, ".entryPoint07"));
        factory = IKernelFactory(vm.parseJsonAddress(json, ".kernel33Factory"));
        passkeyValidator = vm.parseJsonAddress(json, ".passkeyValidator003");
        ecdsaSigner = vm.parseJsonAddress(json, ".ecdsaSigner");
        assertGt(address(entryPoint).code.length, 0, "EntryPoint missing");
        assertGt(address(factory).code.length, 0, "Kernel factory missing");
        assertGt(passkeyValidator.code.length, 0, "passkey validator missing");
        assertGt(ecdsaSigner.code.length, 0, "ECDSA signer missing");
        paymaster = address(new TestPaymaster());
        entryPoint.depositTo{value: 100 ether}(paymaster);

        (uint256 x, uint256 y) = vm.publicKeyP256(passkeyKey);
        bytes memory initData = abi.encodeCall(
            IKernel.initialize,
            (
                bytes21(abi.encodePacked(bytes1(0x01), passkeyValidator)),
                address(0),
                abi.encode(x, y, keccak256("test authenticator id")),
                "",
                new bytes[](0)
            )
        );
        account = payable(factory.createAccount(initData, bytes32(0)));
        vm.deal(account, 10 ether);
    }

    // --- Permissions

    function permissionVId(bytes4 permissionId) internal pure returns (bytes21) {
        return bytes21(abi.encodePacked(bytes1(0x02), permissionId));
    }

    /// Installs a permission (one policy plus the ECDSA signer for `sessionKey`)
    /// with a passkey-signed operation, as the setup page does.
    function installPermission(bytes4 permissionId, address policy, bytes memory policyData, address sessionKey)
        internal
    {
        assertTrue(sendAsPasskey(installCallData(permissionId, policy, policyData, sessionKey)), "install failed");
    }

    /// The account call that installs the permission: Kernel's
    /// installValidations, then grantAccess to `execute`.
    function installCallData(bytes4 permissionId, address policy, bytes memory policyData, address sessionKey)
        internal
        view
        returns (bytes memory)
    {
        bytes[] memory parts = new bytes[](2);
        parts[0] = abi.encodePacked(bytes2(0), policy, policyData);
        parts[1] = abi.encodePacked(bytes2(0), ecdsaSigner, sessionKey);

        bytes21[] memory vIds = new bytes21[](1);
        vIds[0] = permissionVId(permissionId);
        IKernel.ValidationConfig[] memory configs = new IKernel.ValidationConfig[](1);
        configs[0] = IKernel.ValidationConfig({nonce: nextValidationNonce(vIds[0]), hook: address(0)});
        bytes[] memory validationData = new bytes[](1);
        validationData[0] = abi.encode(parts);
        bytes[] memory hookData = new bytes[](1);

        Execution[] memory calls = new Execution[](2);
        calls[0] = Execution(
            account, 0, abi.encodeCall(IKernel.installValidations, (vIds, configs, validationData, hookData))
        );
        calls[1] = Execution(account, 0, abi.encodeCall(IKernel.grantAccess, (vIds[0], IKernel.execute.selector, true)));
        return abi.encodeCall(IKernel.execute, (MODE_BATCH, abi.encode(calls)));
    }

    /// The nonce Kernel requires for installing `vId` now
    /// (ValidationManager._installValidation): the account's current nonce,
    /// plus one if `vId` was last installed at it, as after a revoke.
    function nextValidationNonce(bytes21 vId) internal view returns (uint32 n) {
        if (account.code.length == 0) return 1;
        n = IKernel(account).currentNonce();
        if (IKernel(account).validationConfig(vId).nonce == n) ++n;
    }

    /// Revokes a permission with a passkey-signed operation: Kernel's
    /// uninstallValidation, with one (empty) deinit entry per policy and one
    /// for the signer, encoded as a bytes[] (PermissionDisableDataFormat).
    function revokePermission(bytes4 permissionId, uint256 policies) internal returns (bool) {
        bytes[] memory parts = new bytes[](policies + 1);
        return sendAsPasskey(
            single(account, abi.encodeCall(IKernel.uninstallValidation, (permissionVId(permissionId), abi.encode(parts), "")))
        );
    }

    // --- Operations

    function baseOp(uint256 nonce, bytes memory callData) internal view returns (PackedUserOperation memory op) {
        op.sender = account;
        op.nonce = nonce;
        op.callData = callData;
        op.accountGasLimits = bytes32((uint256(3_000_000) << 128) | 1_000_000);
        op.preVerificationGas = 100_000;
        op.gasFees = bytes32((uint256(1 gwei) << 128) | 1 gwei);
    }

    /// Sends one operation; returns whether its calls succeeded. Reverts (as
    /// handleOps does) if validation fails.
    function handle(PackedUserOperation memory op) internal returns (bool success) {
        PackedUserOperation[] memory ops = new PackedUserOperation[](1);
        ops[0] = op;
        vm.recordLogs();
        vm.prank(bundler, bundler);
        entryPoint.handleOps(ops, bundler);
        bytes32 topic = keccak256("UserOperationEvent(bytes32,address,address,uint256,bool,uint256,uint256)");
        bytes32 revertTopic = keccak256("UserOperationRevertReason(bytes32,address,uint256,bytes)");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        delete lastRevert;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(entryPoint) && logs[i].topics[0] == revertTopic) {
                (, lastRevert) = abi.decode(logs[i].data, (uint256, bytes));
            }
            if (logs[i].emitter == address(entryPoint) && logs[i].topics[0] == topic) {
                (, success,,) = abi.decode(logs[i].data, (uint256, bool, uint256, uint256));
                return success;
            }
        }
        revert("no UserOperationEvent");
    }

    /// For operations expected to fail validation: just calls handleOps.
    function submit(PackedUserOperation memory op) internal {
        PackedUserOperation[] memory ops = new PackedUserOperation[](1);
        ops[0] = op;
        vm.prank(bundler, bundler);
        entryPoint.handleOps(ops, bundler);
    }

    function passkeyOp(bytes memory callData) internal view returns (PackedUserOperation memory op) {
        op = baseOp(entryPoint.getNonce(account, 0), callData);
        op.signature = passkeySignature(entryPoint.getUserOpHash(op));
    }

    function sendAsPasskey(bytes memory callData) internal returns (bool) {
        return handle(passkeyOp(callData));
    }

    function sessionOp(bytes4 permissionId, uint256 sessionKey, bytes memory callData)
        internal
        view
        returns (PackedUserOperation memory op)
    {
        op = baseOp(entryPoint.getNonce(account, permissionNonceKey(permissionId)), callData);
        sponsor(op);
        signSession(op, sessionKey);
    }

    /// Session operations are sponsored: the policy refuses one that would
    /// pay its own gas.
    function sponsor(PackedUserOperation memory op) internal view {
        op.paymasterAndData = abi.encodePacked(paymaster, uint128(100_000), uint128(0));
    }

    function signSession(PackedUserOperation memory op, uint256 sessionKey) internal view {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(sessionKey, entryPoint.getUserOpHash(op));
        // 0xff: no policy-specific signatures, then the signer's signature.
        op.signature = abi.encodePacked(bytes1(0xff), r, s, v);
    }

    /// Kernel's nonce key for a permission (ValidatorLib.encodeAsNonceKey):
    /// mode 0x00, type 0x02, the permission id, parallel key 0.
    function permissionNonceKey(bytes4 permissionId) internal pure returns (uint192) {
        return uint192((uint256(0x02) << 176) | (uint256(uint32(permissionId)) << 144));
    }

    // --- Passkey (WebAuthn) signatures in the passkey validator's format

    function passkeySignature(bytes32 challenge) internal view returns (bytes memory) {
        bytes memory authenticatorData = abi.encodePacked(sha256("wallet.marvii.xyz"), bytes1(0x05), bytes4(0));
        string memory clientDataJSON = string.concat(
            '{"type":"webauthn.get","challenge":"',
            Base64.encode(abi.encodePacked(challenge), true, true),
            '","origin":"https://wallet.marvii.xyz","crossOrigin":false}'
        );
        bytes32 digest = sha256(abi.encodePacked(authenticatorData, sha256(bytes(clientDataJSON))));
        (bytes32 r, bytes32 s) = vm.signP256(passkeyKey, digest);
        uint256 sNum = uint256(s);
        if (sNum > P256_N / 2) sNum = P256_N - sNum;
        return abi.encode(authenticatorData, clientDataJSON, uint256(1), uint256(r), sNum, false);
    }

    // --- Encoding helpers

    function single(address target, bytes memory data) internal pure returns (bytes memory) {
        return abi.encodeCall(IKernel.execute, (MODE_SINGLE, abi.encodePacked(target, uint256(0), data)));
    }

    function batch(Execution[] memory calls) internal pure returns (bytes memory) {
        return abi.encodeCall(IKernel.execute, (MODE_BATCH, abi.encode(calls)));
    }

    function implementation() internal view returns (address) {
        return address(uint160(uint256(vm.load(account, ERC1967_IMPLEMENTATION_SLOT))));
    }
}
