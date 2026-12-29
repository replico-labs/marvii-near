// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IEntryPoint} from "kernel/interfaces/IEntryPoint.sol";
import {PackedUserOperation} from "kernel/interfaces/PackedUserOperation.sol";
import {IModule} from "kernel/interfaces/IERC7579Modules.sol";
import {Execution} from "kernel/types/Structs.sol";
import {CallAllowlistPolicy} from "../src/CallAllowlistPolicy.sol";
import {SessionPolicyBase} from "../src/SessionPolicyBase.sol";
import {KernelFork, IKernel} from "./KernelFork.sol";

contract MockToken {
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => uint256) public balanceOf;

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[to] += amount;
        return true;
    }
}

contract MockDao {
    mapping(address => uint256) public staked;
    mapping(uint256 => mapping(address => uint8)) public votes;

    function stake(uint256 amount) external payable {
        staked[msg.sender] += amount;
    }

    function castVote(uint256 proposalId, uint8 support) external {
        votes[proposalId][msg.sender] = support + 1;
    }
}

contract NewImplementation {}

/// Same ABI layout as Execution, with the target as a full word.
struct RawExecution {
    uint256 target;
    uint256 value;
    bytes callData;
}

contract CallAllowlistPolicyTest is KernelFork {
    bytes4 constant PERMISSION = 0x5e551011;
    uint32 constant WINDOW = 90 days;

    CallAllowlistPolicy policy;
    MockToken token;
    MockDao dao;
    address sessionKey;
    uint256 sessionPk;

    function setUp() public {
        setUpKernel();
        policy = new CallAllowlistPolicy();
        token = new MockToken();
        dao = new MockDao();
        (sessionKey, sessionPk) = makeAddrAndKey("session key");

        CallAllowlistPolicy.Rule[] memory rules = new CallAllowlistPolicy.Rule[](3);
        rules[0] = CallAllowlistPolicy.Rule(address(token), MockToken.approve.selector, true, address(dao));
        rules[1] = CallAllowlistPolicy.Rule(address(dao), MockDao.stake.selector, false, address(0));
        rules[2] = CallAllowlistPolicy.Rule(address(dao), MockDao.castVote.selector, false, address(0));
        installPermission(PERMISSION, address(policy), abi.encodePacked(WINDOW, abi.encode(rules)), sessionKey);
        assertTrue(policy.isInitialized(account));
    }

    function touchCall(bytes4 permissionId) internal view returns (Execution memory) {
        return Execution(address(policy), 0, abi.encodeCall(policy.touch, (bytes32(permissionId))));
    }

    /// `calls` followed by the closing touch, as the API sends every operation.
    function withTouch(Execution[] memory calls) internal view returns (bytes memory) {
        Execution[] memory all = new Execution[](calls.length + 1);
        for (uint256 i; i < calls.length; ++i) {
            all[i] = calls[i];
        }
        all[calls.length] = touchCall(PERMISSION);
        return batch(all);
    }

    function vote(uint256 proposalId) internal view returns (bytes memory) {
        Execution[] memory calls = new Execution[](1);
        calls[0] = Execution(address(dao), 0, abi.encodeCall(MockDao.castVote, (proposalId, 1)));
        return withTouch(calls);
    }

    function sendAsSession(bytes memory callData) internal returns (bool) {
        return handle(sessionOp(PERMISSION, sessionPk, callData));
    }

    function expectRefused(bytes memory policyError) internal {
        vm.expectRevert(
            abi.encodeWithSelector(IEntryPoint.FailedOpWithRevert.selector, 0, "AA23 reverted", policyError)
        );
    }

    // --- What the session may do

    function test_SessionApprovesAndStakesInOneBatch() public {
        Execution[] memory calls = new Execution[](2);
        calls[0] = Execution(address(token), 0, abi.encodeCall(MockToken.approve, (address(dao), 100)));
        calls[1] = Execution(address(dao), 0, abi.encodeCall(MockDao.stake, (100)));
        assertTrue(sendAsSession(withTouch(calls)));
        assertEq(token.allowance(account, address(dao)), 100);
        assertEq(dao.staked(account), 100);
    }

    function test_SessionVotes() public {
        assertTrue(sendAsSession(vote(7)));
        assertEq(dao.votes(7, account), 2);
    }

    // --- The passkey keeps full control

    function test_PasskeyCanStillUpgrade() public {
        address next = address(new NewImplementation());
        assertTrue(sendAsPasskey(single(account, abi.encodeCall(IKernel.upgradeTo, (next)))));
        assertEq(implementation(), next);
    }

    // --- Rule 1: no call to the account itself

    function test_RevertWhen_SessionCallsAccount() public {
        bytes memory callData = single(account, abi.encodeCall(IKernel.upgradeTo, (address(0xbad))));
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, callData);
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.CallToAccount.selector, 0));
        submit(op);
    }

    // --- Rule 2: no delegatecall

    function test_RevertWhen_SessionDelegatecalls() public {
        bytes memory callData = abi.encodeCall(
            IKernel.execute, (MODE_DELEGATECALL, abi.encodePacked(address(dao), abi.encodeCall(MockDao.stake, (1))))
        );
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, callData);
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.UnexpectedExecMode.selector, MODE_DELEGATECALL));
        submit(op);
    }

    // --- Rule 3: every call in a batch is checked

    function test_RevertWhen_SessionHidesSelfCallInBatch() public {
        Execution[] memory calls = new Execution[](3);
        calls[0] = Execution(address(dao), 0, abi.encodeCall(MockDao.castVote, (1, 1)));
        calls[1] = Execution(address(dao), 0, abi.encodeCall(MockDao.castVote, (2, 1)));
        calls[2] = Execution(account, 0, abi.encodeCall(IKernel.upgradeTo, (address(0xbad))));
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, batch(calls));
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.CallToAccount.selector, 2));
        submit(op);
    }

    function test_RevertWhen_SessionHidesTransferInBatch() public {
        Execution[] memory calls = new Execution[](2);
        calls[0] = Execution(address(dao), 0, abi.encodeCall(MockDao.castVote, (1, 1)));
        calls[1] = Execution(address(token), 0, abi.encodeCall(MockToken.transfer, (address(0xbad), 1)));
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, batch(calls));
        expectRefused(
            abi.encodeWithSelector(
                CallAllowlistPolicy.CallNotAllowed.selector, 1, address(token), MockToken.transfer.selector
            )
        );
        submit(op);
    }

    function test_RevertWhen_BatchTargetHasJunkUpperBytes() public {
        // The EVM would call the low 20 bytes: the account itself.
        RawExecution[] memory calls = new RawExecution[](1);
        calls[0] = RawExecution(
            (uint256(1) << 160) | uint160(address(account)), 0, abi.encodeCall(IKernel.upgradeTo, (address(0xbad)))
        );
        bytes memory callData = abi.encodeCall(IKernel.execute, (MODE_BATCH, abi.encode(calls)));
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, callData);
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.MalformedCallData.selector));
        submit(op);
    }

    // --- Rule 4: only single and batch calls through execute

    function test_RevertWhen_SessionUsesOtherExecModes() public {
        bytes32[4] memory modes = [
            bytes32(bytes1(0xfe)), // static call
            bytes32(bytes2(0x0101)), // batch, try exec type
            bytes32(bytes2(0x0001)), // single, try exec type
            bytes32(uint256(1)) // single, with mode payload bits
        ];
        for (uint256 i; i < modes.length; ++i) {
            bytes memory callData = abi.encodeCall(
                IKernel.execute,
                (modes[i], abi.encodePacked(address(dao), uint256(0), abi.encodeCall(MockDao.stake, (1))))
            );
            PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, callData);
            expectRefused(abi.encodeWithSelector(SessionPolicyBase.UnexpectedExecMode.selector, modes[i]));
            submit(op);
        }
    }

    function test_RevertWhen_SessionCallsKernelAdminDirectly() public {
        bytes[3] memory callDatas = [
            abi.encodeCall(IKernel.upgradeTo, (address(0xbad))),
            abi.encodeCall(IKernel.grantAccess, (permissionVId(PERMISSION), IKernel.upgradeTo.selector, true)),
            // executeUserOp(userOp, hash) wrapping an execute call
            abi.encodePacked(bytes4(0x8dd7712f), single(address(dao), abi.encodeCall(MockDao.stake, (1))))
        ];
        for (uint256 i; i < callDatas.length; ++i) {
            PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, callDatas[i]);
            expectRefused(abi.encodeWithSelector(SessionPolicyBase.UnexpectedSelector.selector, bytes4(callDatas[i])));
            submit(op);
        }
    }

    function test_RevertWhen_ExecuteArgumentsAreNotStandardAbi() public {
        bytes memory inner = abi.encodePacked(address(dao), uint256(0), abi.encodeCall(MockDao.stake, (1)));
        // The bytes argument placed one word later than standard.
        bytes memory callData = abi.encodePacked(
            IKernel.execute.selector, MODE_SINGLE, uint256(0x60), uint256(0), uint256(inner.length), inner
        );
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, callData);
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.MalformedCallData.selector));
        submit(op);
    }

    // --- Native value and module targets

    function test_RevertWhen_SessionSendsValue() public {
        bytes memory callData = abi.encodeCall(
            IKernel.execute,
            (MODE_SINGLE, abi.encodePacked(address(dao), uint256(1), abi.encodeCall(MockDao.stake, (1))))
        );
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, callData);
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.ValueNotAllowed.selector, 0));
        submit(op);
    }

    function test_RevertWhen_SessionCallsPolicy() public {
        bytes memory callData = single(address(policy), abi.encodeCall(IModule.onUninstall, (abi.encode(PERMISSION))));
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, callData);
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.CallToModule.selector, 0, address(policy)));
        submit(op);
    }

    /// Even a permission whose rules wrongly list the passkey validator or the
    /// signer can't call them: uninstalling and reinstalling the validator from
    /// the account would replace the owner's passkey.
    function test_RevertWhen_SessionCallsValidatorOrSigner_EvenIfListed() public {
        bytes4 other = 0x0bad0bad;
        (address otherKey, uint256 otherPk) = makeAddrAndKey("other session key");
        CallAllowlistPolicy.Rule[] memory rules = new CallAllowlistPolicy.Rule[](2);
        rules[0] = CallAllowlistPolicy.Rule(passkeyValidator, IModule.onUninstall.selector, false, address(0));
        rules[1] = CallAllowlistPolicy.Rule(ecdsaSigner, IModule.onInstall.selector, false, address(0));
        installPermission(other, address(policy), abi.encodePacked(WINDOW, abi.encode(rules)), otherKey);

        address[2] memory targets = [passkeyValidator, ecdsaSigner];
        bytes4[2] memory selectors = [IModule.onUninstall.selector, IModule.onInstall.selector];
        for (uint256 i; i < 2; ++i) {
            bytes memory callData = single(targets[i], abi.encodeWithSelector(selectors[i], ""));
            PackedUserOperation memory op = sessionOp(other, otherPk, callData);
            expectRefused(abi.encodeWithSelector(SessionPolicyBase.CallToModule.selector, 0, targets[i]));
            submit(op);
        }
    }

    // --- The allowlist itself

    function test_RevertWhen_ApproveSpenderIsNotTheDao() public {
        bytes memory callData = single(address(token), abi.encodeCall(MockToken.approve, (address(0xbad), 100)));
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, callData);
        expectRefused(abi.encodeWithSelector(CallAllowlistPolicy.ArgumentNotAllowed.selector, 0));
        submit(op);
    }

    function test_RevertWhen_CallHasNoSelector() public {
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, single(address(dao), ""));
        expectRefused(abi.encodeWithSelector(CallAllowlistPolicy.CallNotAllowed.selector, 0, address(dao), bytes4(0)));
        submit(op);
    }

    function test_RevertWhen_EmptyBatch() public {
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, batch(new Execution[](0)));
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.MalformedCallData.selector));
        submit(op);
    }

    function test_SessionNeverSignsMessages() public view {
        assertEq(policy.checkSignaturePolicy(bytes32(PERMISSION), address(this), bytes32(0), ""), 1);
    }

    // --- Inactivity expiry

    function test_FirstOperationStartsTheClock() public {
        assertEq(policy.expiresAt(bytes32(PERMISSION), account), 0);
        assertTrue(sendAsSession(vote(1)));
        assertEq(policy.expiresAt(bytes32(PERMISSION), account), block.timestamp + WINDOW);
    }

    function test_RevertWhen_UnusedForTheWholeWindow() public {
        assertTrue(sendAsSession(vote(1)));
        vm.warp(block.timestamp + WINDOW + 1);
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, vote(2));
        vm.expectRevert(abi.encodeWithSelector(IEntryPoint.FailedOp.selector, 0, "AA22 expired or not due"));
        submit(op);
    }

    function test_UseKeepsTheSessionAlive() public {
        assertTrue(sendAsSession(vote(1)));
        vm.warp(block.timestamp + 80 days);
        assertTrue(sendAsSession(vote(2)));
        vm.warp(block.timestamp + 80 days);
        assertTrue(sendAsSession(vote(3)));
        assertEq(dao.votes(3, account), 2);
    }

    function test_PasskeyWorksAfterTheSessionExpired() public {
        assertTrue(sendAsSession(vote(1)));
        vm.warp(block.timestamp + WINDOW + 1);
        address next = address(new NewImplementation());
        assertTrue(sendAsPasskey(single(account, abi.encodeCall(IKernel.upgradeTo, (next)))));
        assertEq(implementation(), next);
    }

    function test_RevertWhen_OperationDoesNotTouch() public {
        Execution[] memory calls = new Execution[](1);
        calls[0] = Execution(address(dao), 0, abi.encodeCall(MockDao.castVote, (1, 1)));
        bytes[2] memory callDatas = [batch(calls), single(address(dao), abi.encodeCall(MockDao.castVote, (1, 1)))];
        for (uint256 i; i < 2; ++i) {
            PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, callDatas[i]);
            expectRefused(abi.encodeWithSelector(SessionPolicyBase.MissingTouch.selector));
            submit(op);
        }
    }

    function test_RevertWhen_TouchIsNotLast() public {
        Execution[] memory calls = new Execution[](2);
        calls[0] = touchCall(PERMISSION);
        calls[1] = Execution(address(dao), 0, abi.encodeCall(MockDao.castVote, (1, 1)));
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, batch(calls));
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.CallToModule.selector, 0, address(policy)));
        submit(op);
    }

    /// A session can't keep another permission (say, another app's) alive.
    function test_RevertWhen_TouchNamesAnotherPermission() public {
        Execution[] memory calls = new Execution[](2);
        calls[0] = Execution(address(dao), 0, abi.encodeCall(MockDao.castVote, (1, 1)));
        calls[1] = touchCall(0x0bad0bad);
        PackedUserOperation memory op = sessionOp(PERMISSION, sessionPk, batch(calls));
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.CallToModule.selector, 1, address(policy)));
        submit(op);
    }
}

/// Install-time checks, called directly with a stand-in account.
contract CallAllowlistPolicyInstallTest is KernelFork {
    CallAllowlistPolicy policy;
    address fakeAccount = makeAddr("account");
    bytes32 constant ID = bytes32(bytes4(0x5e551011));

    function setUp() public {
        policy = new CallAllowlistPolicy();
    }

    function install(CallAllowlistPolicy.Rule[] memory rules) internal {
        vm.prank(fakeAccount);
        policy.onInstall(abi.encodePacked(ID, uint32(90 days), abi.encode(rules)));
    }

    function rule(address target) internal pure returns (CallAllowlistPolicy.Rule memory) {
        return CallAllowlistPolicy.Rule(target, bytes4(0x12345678), false, address(0));
    }

    function test_RevertWhen_WindowOutOfRange() public {
        uint32[2] memory bad = [uint32(1 days - 1), uint32(365 days + 1)];
        CallAllowlistPolicy.Rule[] memory rules = new CallAllowlistPolicy.Rule[](1);
        rules[0] = rule(address(0x1234));
        for (uint256 i; i < 2; ++i) {
            vm.prank(fakeAccount);
            vm.expectRevert(abi.encodeWithSelector(SessionPolicyBase.InvalidWindow.selector, bad[i]));
            policy.onInstall(abi.encodePacked(ID, bad[i], abi.encode(rules)));
        }
    }

    function test_RevertWhen_TouchedByAnAccountWithoutThePermission() public {
        vm.expectRevert(abi.encodeWithSelector(SessionPolicyBase.NotInstalled.selector, ID, address(this)));
        policy.touch(ID);
    }

    function test_RevertWhen_NoRules() public {
        vm.expectRevert(CallAllowlistPolicy.NoRules.selector);
        install(new CallAllowlistPolicy.Rule[](0));
    }

    function test_RevertWhen_TooManyRules() public {
        CallAllowlistPolicy.Rule[] memory rules = new CallAllowlistPolicy.Rule[](33);
        for (uint256 i; i < rules.length; ++i) {
            // forge-lint: disable-next-line(unsafe-typecast)
            rules[i] = CallAllowlistPolicy.Rule(address(uint160(i + 1)), bytes4(0x12345678), false, address(0));
        }
        vm.expectRevert(CallAllowlistPolicy.TooManyRules.selector);
        install(rules);
    }

    function test_RevertWhen_RuleTargetsAccountPolicyOrZero() public {
        address[3] memory bad = [fakeAccount, address(policy), address(0)];
        for (uint256 i; i < bad.length; ++i) {
            CallAllowlistPolicy.Rule[] memory rules = new CallAllowlistPolicy.Rule[](1);
            rules[0] = rule(bad[i]);
            vm.expectRevert(abi.encodeWithSelector(CallAllowlistPolicy.InvalidRule.selector, 0));
            install(rules);
        }
    }

    function test_RevertWhen_PinnedArgumentMissing() public {
        CallAllowlistPolicy.Rule[] memory rules = new CallAllowlistPolicy.Rule[](1);
        rules[0] = CallAllowlistPolicy.Rule(address(0x1234), bytes4(0x12345678), true, address(0));
        vm.expectRevert(abi.encodeWithSelector(CallAllowlistPolicy.InvalidRule.selector, 0));
        install(rules);
    }

    function test_RevertWhen_DuplicateRule() public {
        CallAllowlistPolicy.Rule[] memory rules = new CallAllowlistPolicy.Rule[](2);
        rules[0] = rule(address(0x1234));
        rules[1] = rule(address(0x1234));
        vm.expectRevert(abi.encodeWithSelector(CallAllowlistPolicy.DuplicateRule.selector, 1));
        install(rules);
    }

    function test_RevertWhen_InstalledTwice() public {
        CallAllowlistPolicy.Rule[] memory rules = new CallAllowlistPolicy.Rule[](1);
        rules[0] = rule(address(0x1234));
        install(rules);
        vm.expectRevert(abi.encodeWithSelector(SessionPolicyBase.AlreadyInstalled.selector, ID, fakeAccount));
        install(rules);
    }

    function test_UninstallClearsRules() public {
        CallAllowlistPolicy.Rule[] memory rules = new CallAllowlistPolicy.Rule[](1);
        rules[0] = rule(address(0x1234));
        install(rules);
        (bool allowed,,) = policy.isAllowed(ID, fakeAccount, address(0x1234), bytes4(0x12345678));
        assertTrue(allowed);

        vm.prank(fakeAccount);
        policy.onUninstall(abi.encodePacked(ID));
        assertFalse(policy.isInitialized(fakeAccount));

        // A new install with other rules doesn't bring the old ones back.
        rules[0] = rule(address(0x5678));
        install(rules);
        (allowed,,) = policy.isAllowed(ID, fakeAccount, address(0x1234), bytes4(0x12345678));
        assertFalse(allowed);
        (allowed,,) = policy.isAllowed(ID, fakeAccount, address(0x5678), bytes4(0x12345678));
        assertTrue(allowed);
    }

    function test_OtherAccountsAreSeparate() public {
        CallAllowlistPolicy.Rule[] memory rules = new CallAllowlistPolicy.Rule[](1);
        rules[0] = rule(address(0x1234));
        install(rules);
        (bool allowed,,) = policy.isAllowed(ID, makeAddr("someone else"), address(0x1234), bytes4(0x12345678));
        assertFalse(allowed);
    }
}
