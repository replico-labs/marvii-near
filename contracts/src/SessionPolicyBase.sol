// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IPolicy, ISigner} from "kernel/interfaces/IERC7579Modules.sol";
import {IERC7579Account} from "kernel/interfaces/IERC7579Account.sol";
import {PackedUserOperation} from "kernel/interfaces/PackedUserOperation.sol";
import {ValidationId, PermissionId, PassFlag, PolicyData} from "kernel/types/Types.sol";
import {MODULE_TYPE_POLICY, SIG_VALIDATION_FAILED_UINT} from "kernel/types/Constants.sol";
import {LibERC7579} from "solady/accounts/LibERC7579.sol";

/// Kernel v3.3's PermissionConfig (kernel/core/ValidationManager.sol), as its
/// `permissionConfig` getter returns it.
struct KernelPermissionConfig {
    PassFlag permissionFlag;
    ISigner signer;
    PolicyData[] policyData;
}

interface IKernelView {
    function rootValidator() external view returns (ValidationId);
    function permissionConfig(PermissionId pId) external view returns (KernelPermissionConfig memory);
}

/// Rules every Marvii session policy enforces (CLAUDE.md Section 9). Kernel's
/// admin functions accept any call from the account itself, so a session key
/// that can make the account call itself, or delegatecall, owns the account.
///
/// The user operation must call Kernel's `execute(ExecMode, bytes)` with a
/// single or batch call in the default exec type; anything else is refused.
/// Every call in a batch is checked, and a call is refused when it:
/// - targets the account itself
/// - targets this policy, the account's root validator or this permission's
///   signer (their install functions trust the account as caller, so such a
///   call could rewrite the owner or the session key)
/// - sends native value, unless the policy's `_checkValueCall` accepts it
/// Calls that pass go to `_checkCall` for the policy's own rules, and once
/// every call is checked, `_afterChecks` sees the whole operation.
///
/// Inactivity expiry: a permission stops working `window` seconds after it was
/// last used. Validation may not read the clock (ERC-7562 bans TIMESTAMP), so
/// every operation must end with a call to this policy's `touch(id)`, which
/// records the time during execution. Validation then returns
/// `validUntil = lastUsed + window`, and the EntryPoint refuses the operation
/// after that. Until the first operation runs, `lastUsed` is zero and there is
/// no deadline yet.
///
/// Policies are called from the account during validation, so all storage is
/// keyed with the account as the innermost mapping key (ERC-7562 associated
/// storage), and nothing reads the clock there.
///
/// Install data: `window` as 4 bytes (uint32 seconds), then the policy's own data.
abstract contract SessionPolicyBase is IPolicy {
    error NotInstalled(bytes32 id, address account);
    error AlreadyInstalled(bytes32 id, address account);
    error UnexpectedSelector(bytes4 selector);
    error UnexpectedExecMode(bytes32 mode);
    error MalformedCallData();
    error CallToAccount(uint256 index);
    error CallToModule(uint256 index, address target);
    error ValueNotAllowed(uint256 index);
    error MissingTouch();
    error SelfPaidGas();
    error InvalidWindow(uint32 window);

    event Touched(bytes32 indexed id, address indexed account, uint48 at);

    uint32 public constant MIN_WINDOW = 1 days;
    uint32 public constant MAX_WINDOW = 365 days;

    bytes32 internal constant MODE_SINGLE = bytes32(0);
    bytes32 internal constant MODE_BATCH = bytes32(bytes1(0x01));

    struct Install {
        bool installed;
        uint64 generation;
        uint32 window;
        uint48 lastUsed;
    }

    /// What a policy's checks get to know about the operation. `scratch` is
    /// per-operation memory for the policy's own use, e.g. to carry what an
    /// earlier call in the batch announced to later ones; `memo` is more of the
    /// same, `_memoSize()` words long.
    struct Context {
        bytes32 id;
        address account;
        uint64 generation;
        address rootValidator;
        address signer;
        uint256[6] scratch;
        uint256[] memo;
    }

    mapping(bytes32 id => mapping(address account => Install)) internal installs;
    mapping(address account => uint256) internal installedCount;

    // --- IModule

    function onInstall(bytes calldata data) external payable {
        bytes32 id = bytes32(data[0:32]);
        // forge-lint: disable-next-line(unsafe-typecast)
        uint32 window = uint32(bytes4(data[32:36]));
        if (window < MIN_WINDOW || window > MAX_WINDOW) revert InvalidWindow(window);
        Install storage install = installs[id][msg.sender];
        if (install.installed) revert AlreadyInstalled(id, msg.sender);
        install.installed = true;
        install.window = window;
        // Installing can happen inside validation (Kernel's enable mode), where
        // the clock can't be read; the first operation's touch sets it.
        install.lastUsed = 0;
        unchecked {
            install.generation++;
            installedCount[msg.sender]++;
        }
        _onInstall(id, msg.sender, install.generation, data[36:]);
    }

    function onUninstall(bytes calldata data) external payable {
        bytes32 id = bytes32(data[0:32]);
        Install storage install = installs[id][msg.sender];
        if (!install.installed) revert NotInstalled(id, msg.sender);
        // Rules are stored per generation, so the next install starts empty.
        install.installed = false;
        unchecked {
            installedCount[msg.sender]--;
        }
    }

    function isModuleType(uint256 moduleTypeId) external pure returns (bool) {
        return moduleTypeId == MODULE_TYPE_POLICY;
    }

    function isInitialized(address account) external view returns (bool) {
        return installedCount[account] > 0;
    }

    // --- Inactivity expiry

    /// Records that the calling account just used permission `id`. Runs as the
    /// last call of every session operation (during execution, so it may read
    /// the clock). An account can only touch its own permissions.
    function touch(bytes32 id) external {
        Install storage install = installs[id][msg.sender];
        if (!install.installed) revert NotInstalled(id, msg.sender);
        _onTouch(id, msg.sender);
        install.lastUsed = uint48(block.timestamp);
        emit Touched(id, msg.sender, uint48(block.timestamp));
    }

    /// When permission `id` of `account` stops working unless used again; 0
    /// before its first operation.
    function expiresAt(bytes32 id, address account) external view returns (uint48) {
        Install memory install = installs[id][account];
        if (!install.installed || install.lastUsed == 0) return 0;
        return install.lastUsed + install.window;
    }

    // --- IPolicy

    function checkUserOpPolicy(bytes32 id, PackedUserOperation calldata userOp) external payable returns (uint256) {
        address account = msg.sender;
        Install memory install = installs[id][account];
        if (!install.installed) revert NotInstalled(id, account);
        // A session key never spends the account's native coin on gas: the
        // operation names a paymaster, or offers no fee at all (Tempo, which
        // has no native coin, uses a zero gas price). Otherwise a session key
        // could bid any gas price and hand the account's balance to whoever
        // bundles it, outside every cap. The low 16 bytes are maxFeePerGas.
        if (userOp.paymasterAndData.length < 20 && uint128(uint256(userOp.gasFees)) != 0) revert SelfPaidGas();

        bytes calldata callData = userOp.callData;
        if (callData.length < 4) revert MalformedCallData();
        if (bytes4(callData[0:4]) != IERC7579Account.execute.selector) {
            revert UnexpectedSelector(bytes4(callData[0:4]));
        }
        (bytes32 mode, bytes calldata executionData) = _decodeExecute(callData);

        Context memory ctx = _context(id, account, install.generation);
        bool touched;
        if (mode == MODE_SINGLE) {
            (address target, uint256 value, bytes calldata data) = LibERC7579.decodeSingle(executionData);
            touched = _checkOne(ctx, 0, true, target, value, data);
        } else if (mode == MODE_BATCH) {
            bytes32[] calldata pointers = LibERC7579.decodeBatch(executionData);
            if (pointers.length == 0) revert MalformedCallData();
            uint256 last = pointers.length - 1;
            for (uint256 i; i < pointers.length; ++i) {
                (address target, uint256 value, bytes calldata data) = _batchExecution(pointers, i);
                touched = _checkOne(ctx, i, i == last, target, value, data);
            }
        } else {
            revert UnexpectedExecMode(mode);
        }
        if (!touched) revert MissingTouch();
        _afterChecks(ctx);
        if (install.lastUsed == 0) return 0;
        // ValidationData: validUntil sits in bits 160-207 (ERC-4337).
        return uint256(install.lastUsed + install.window) << 160;
    }

    /// Session keys sign no ERC-1271 messages for the account, unless a
    /// policy overrides this with rules of its own (VenuePolicy's orders).
    function checkSignaturePolicy(bytes32, address, bytes32, bytes calldata) external view virtual returns (uint256) {
        return SIG_VALIDATION_FAILED_UINT;
    }

    // --- For each policy

    function _onInstall(bytes32 id, address account, uint64 generation, bytes calldata data) internal virtual;

    /// Reverts unless the policy allows this call. `index` is its position in the batch.
    /// Validation may write only storage keyed by the account; most policies
    /// write nothing here and override it as `view`.
    function _checkCall(Context memory ctx, uint256 index, address target, bytes calldata data) internal virtual;

    /// Reverts unless the policy allows this call, which sends `value` of the
    /// native coin. Refused unless a policy overrides it.
    function _checkValueCall(Context memory, uint256 index, address, uint256, bytes calldata) internal virtual {
        revert ValueNotAllowed(index);
    }

    /// Whether the policy accepts this call to itself (other than the closing
    /// touch). Every other call to the policy is refused.
    function _checkPolicyCall(Context memory, uint256, bytes calldata) internal virtual returns (bool) {
        return false;
    }

    /// Runs once every call has passed, e.g. to refuse an operation that left
    /// something announced by one call unfinished.
    function _afterChecks(Context memory) internal virtual {}

    /// How many words of `Context.memo` the policy wants.
    function _memoSize() internal pure virtual returns (uint256) {
        return 0;
    }

    /// Runs inside `touch`, during execution: a revert here undoes the whole
    /// operation, so it can check what validation may not read.
    function _onTouch(bytes32 id, address account) internal virtual {}

    // --- Internals

    /// Returns true when the call is the operation's closing `touch(id)`.
    function _checkOne(
        Context memory ctx,
        uint256 index,
        bool isLast,
        address target,
        uint256 value,
        bytes calldata data
    ) private returns (bool) {
        if (isLast && target == address(this) && value == 0 && _isTouch(ctx.id, data)) return true;
        if (target == address(this) && value == 0 && !isLast && _checkPolicyCall(ctx, index, data)) return false;
        if (target == ctx.account) revert CallToAccount(index);
        if (target == address(this) || target == ctx.rootValidator || target == ctx.signer) {
            revert CallToModule(index, target);
        }
        if (value != 0) _checkValueCall(ctx, index, target, value, data);
        else _checkCall(ctx, index, target, data);
        return false;
    }

    function _isTouch(bytes32 id, bytes calldata data) private pure returns (bool) {
        return data.length == 36 && bytes4(data[0:4]) == this.touch.selector && bytes32(data[4:36]) == id;
    }

    /// Solady's `getExecution` loads the target as a full word and the EVM
    /// calls its low 20 bytes. Solidity 0.8.28 masks it before comparing, but
    /// the account check shouldn't rest on compiler cleanup of assembly
    /// values, so a target with junk in the upper bytes is refused outright.
    function _batchExecution(bytes32[] calldata pointers, uint256 i)
        private
        pure
        returns (address target, uint256 value, bytes calldata data)
    {
        (target, value, data) = LibERC7579.getExecution(pointers, i);
        uint256 raw;
        assembly {
            raw := target
        }
        if (raw >> 160 != 0) revert MalformedCallData();
    }

    /// Splits `execute(bytes32 mode, bytes executionData)` calldata. Only the
    /// standard ABI layout is accepted (the bytes argument right after the
    /// mode), so the bytes checked here are the bytes Kernel decodes.
    function _decodeExecute(bytes calldata callData) private pure returns (bytes32 mode, bytes calldata executionData) {
        if (callData.length < 100 || uint256(bytes32(callData[36:68])) != 0x40) revert MalformedCallData();
        uint256 length = uint256(bytes32(callData[68:100]));
        if (length > callData.length - 100) revert MalformedCallData();
        mode = bytes32(callData[4:36]);
        executionData = callData[100:100 + length];
    }

    /// Includes the account's root validator (when it is a plain validator)
    /// and this permission's signer, which calls may not target.
    function _context(bytes32 id, address account, uint64 generation) private view returns (Context memory ctx) {
        ctx.id = id;
        ctx.account = account;
        ctx.generation = generation;
        ctx.memo = new uint256[](_memoSize());
        // A ValidationId is 1 type byte then 20 identifier bytes; type 0x01 is a validator.
        bytes21 root = ValidationId.unwrap(IKernelView(account).rootValidator());
        // forge-lint: disable-next-line(unsafe-typecast)
        if (root[0] == 0x01) ctx.rootValidator = address(bytes20(root << 8));
        // Kernel passes the 4-byte permission id left-aligned in `id`.
        // forge-lint: disable-next-line(unsafe-typecast)
        ctx.signer = address(IKernelView(account).permissionConfig(PermissionId.wrap(bytes4(id))).signer);
    }
}
