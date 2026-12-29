// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {MarviiPause} from "../src/MarviiPause.sol";
import {IEntryPoint} from "kernel/interfaces/IEntryPoint.sol";
import {PackedUserOperation} from "kernel/interfaces/PackedUserOperation.sol";
import {Execution} from "kernel/types/Structs.sol";
import {VenuePolicy, IVenueCalls} from "../src/VenuePolicy.sol";
import {SessionPolicyBase} from "../src/SessionPolicyBase.sol";
import {VenueTable, VenueKind} from "../src/VenueTable.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {UniswapChecker} from "../src/checkers/UniswapChecker.sol";
import {SwapChecker} from "../src/checkers/SwapChecker.sol";
import {PerpsChecker} from "../src/checkers/PerpsChecker.sol";
import {StakingChecker} from "../src/checkers/StakingChecker.sol";
import {NftChecker} from "../src/checkers/NftChecker.sol";
import {OrderChecker} from "../src/checkers/OrderChecker.sol";
import {SessionPolicyBase} from "../src/SessionPolicyBase.sol";
import {KernelFork, IKernel} from "./KernelFork.sol";

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

contract NewImplementation {}

/// Stand-ins for Venus on BNB testnet, etched at the real addresses.
contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mintTo(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockVToken {
    address public underlying;
    mapping(address => uint256) public supplied;
    mapping(address => uint256) public borrowed;

    function setUnderlying(address u) external {
        underlying = u;
    }

    function mint(uint256 amount) external returns (uint256) {
        MockERC20(underlying).transferFrom(msg.sender, address(this), amount);
        supplied[msg.sender] += amount;
        return 0;
    }

    function mintBehalf(address who, uint256 amount) external returns (uint256) {
        MockERC20(underlying).transferFrom(msg.sender, address(this), amount);
        supplied[who] += amount;
        return 0;
    }

    function borrow(uint256 amount) external returns (uint256) {
        borrowed[msg.sender] += amount;
        MockERC20(underlying).mintTo(msg.sender, amount);
        return 0;
    }
}

contract MockVBNB {
    mapping(address => uint256) public supplied;
    mapping(address => uint256) public borrowed;

    function mint() external payable {
        supplied[msg.sender] += msg.value;
    }

    function borrow(uint256 amount) external returns (uint256) {
        borrowed[msg.sender] += amount;
        payable(msg.sender).transfer(amount);
        return 0;
    }
}

/// Behaves as the Earn vault did on Moderato (scripts/src/prove-tempo-earn.ts):
/// deposit pulls exactly `assets`, redeem pulls exactly `earnShares`.
contract MockEarnVault {
    address public asset;
    address public earnShare;

    function setUp(address a, address s) external {
        asset = a;
        earnShare = s;
    }

    function deposit(uint256 assets, address receiver, uint256) external returns (uint256) {
        MockERC20(asset).transferFrom(msg.sender, address(this), assets);
        MockERC20(earnShare).mintTo(receiver, assets);
        return assets;
    }

    function redeem(uint256 shares, address receiver, uint256) external returns (uint256) {
        MockERC20(earnShare).transferFrom(msg.sender, address(this), shares);
        MockERC20(asset).transfer(receiver, shares);
        return shares;
    }
}

contract MockComptroller {
    mapping(address => address[]) public entered;

    function enterMarkets(address[] calldata markets) external returns (uint256[] memory r) {
        for (uint256 i; i < markets.length; ++i) {
            entered[msg.sender].push(markets[i]);
        }
        r = new uint256[](markets.length);
    }
}

struct RawExecution {
    uint256 target;
    uint256 value;
    bytes callData;
}

contract VenuePolicyTest is KernelFork {
    bytes4 constant PERMISSION = 0x7e4e0001;
    uint32 constant WINDOW = 90 days;

    // Base Sepolia, from VenueTable (read on-chain, docs/venues-v1.md)
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant AAVE_POOL = 0x8bAB6d1b75f19e9eD9fCe8b9BD338844fF79aE27;
    address constant ROUTER = 0x94cC0AaC535CCDB3C01d6787D6413C739ae12bc4;
    address constant AAVE_USDC = 0xba50Cd2A20f6DA35D788639E581bca8d0B5d4D5f;
    /// Circle's USDC on Base Sepolia: not on Marvii's list, so the grant adds it.
    /// It has a WETH pool with liquidity at the fork block (fee 3000).
    address constant CIRCLE_USDC = 0x036CbD53842c5426634e7929541eC2318f3dCF7e;

    // BNB testnet Venus, from VenueTable
    address constant VENUS_COMPTROLLER = 0x94d1820b2D1c7c7452A163983Dc888CEC546b77D;
    address constant VBNB = 0x2E7222e51c0f6e98610A1543Aa3836E092CDe62c;
    address constant VUSDC = 0xD5C4C2e2facBEB59D0216D0595d63FcDc6F9A1a7;
    address constant VENUS_USDC = 0x16227D60f7a0e586C66B005219dfc887D13C9531;

    VenueTable table;
    VenuePolicy policy;
    MarviiPause pause;
    address sessionKey;
    uint256 sessionPk;
    address friend = makeAddr("friend");
    bytes32 id = bytes32(PERMISSION);

    function setUp() public {
        setUpKernel();
        table = new VenueTable(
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
    }

    // --- Grants

    function bit(uint8 kind) internal pure returns (uint256) {
        return uint256(1) << kind;
    }

    function defaultGrant() internal view returns (VenuePolicy.Grant memory g) {
        g.venues = bit(VenueKind.WRAPPER) | bit(VenueKind.AAVE_POOL) | bit(VenueKind.V3_ROUTER);
        g.caps = new VenuePolicy.Cap[](3);
        g.caps[0] = VenuePolicy.Cap(WETH, 1 ether, 0);
        g.caps[1] = VenuePolicy.Cap(AAVE_USDC, 500e6, 100e6);
        g.caps[2] = VenuePolicy.Cap(CIRCLE_USDC, 500e6, 0);
        g.recipients = new address[](1);
        g.recipients[0] = friend;
    }

    function install(bytes4 permissionId, VenuePolicy.Grant memory g) internal {
        installPermission(permissionId, address(policy), abi.encodePacked(WINDOW, abi.encode(g)), sessionKey);
    }

    function installDefault() internal {
        install(PERMISSION, defaultGrant());
    }

    // --- Operations

    struct Charge {
        bytes32 meter;
        uint256 amount;
    }

    function spend(address token, uint256 amount) internal view returns (Charge memory) {
        return Charge(policy.meterOf(policy.SPEND(), token), amount);
    }

    function borrowed(address token, uint256 amount) internal view returns (Charge memory) {
        return Charge(policy.meterOf(policy.BORROW(), token), amount);
    }

    function noCharge() internal pure returns (Charge[] memory) {
        return new Charge[](0);
    }

    function one(Charge memory c) internal pure returns (Charge[] memory list) {
        list = new Charge[](1);
        list[0] = c;
    }

    function chargeCall(bytes4 permissionId, Charge[] memory charges) internal view returns (Execution memory) {
        bytes32[] memory meters = new bytes32[](charges.length);
        uint256[] memory amounts = new uint256[](charges.length);
        for (uint256 i; i < charges.length; ++i) {
            meters[i] = charges[i].meter;
            amounts[i] = charges[i].amount;
        }
        return Execution(address(policy), 0, abi.encodeCall(policy.charge, (bytes32(permissionId), meters, amounts)));
    }

    /// `calls`, then the charge (if anything is charged), then the closing touch.
    function op(bytes4 permissionId, Execution[] memory calls, Charge[] memory charges)
        internal
        view
        returns (bytes memory)
    {
        uint256 extra = charges.length > 0 ? 2 : 1;
        Execution[] memory all = new Execution[](calls.length + extra);
        for (uint256 i; i < calls.length; ++i) {
            all[i] = calls[i];
        }
        if (charges.length > 0) all[calls.length] = chargeCall(permissionId, charges);
        all[all.length - 1] = Execution(address(policy), 0, abi.encodeCall(policy.touch, (bytes32(permissionId))));
        return batch(all);
    }

    function send(Execution[] memory calls, Charge[] memory charges) internal returns (bool) {
        return handle(sessionOp(PERMISSION, sessionPk, op(PERMISSION, calls, charges)));
    }

    function expectRefused(bytes memory policyError) internal {
        vm.expectRevert(
            abi.encodeWithSelector(IEntryPoint.FailedOpWithRevert.selector, 0, "AA23 reverted", policyError)
        );
    }

    function refuse(Execution[] memory calls, Charge[] memory charges, bytes memory policyError) internal {
        PackedUserOperation memory userOp = sessionOp(PERMISSION, sessionPk, op(PERMISSION, calls, charges));
        expectRefused(policyError);
        submit(userOp);
    }

    function calls1(address t, uint256 v, bytes memory d) internal pure returns (Execution[] memory c) {
        c = new Execution[](1);
        c[0] = Execution(t, v, d);
    }

    function calls2(Execution memory a, Execution memory b) internal pure returns (Execution[] memory c) {
        c = new Execution[](2);
        c[0] = a;
        c[1] = b;
    }

    function calls3(Execution memory a, Execution memory b, Execution memory d)
        internal
        pure
        returns (Execution[] memory c)
    {
        c = new Execution[](3);
        c[0] = a;
        c[1] = b;
        c[2] = d;
    }

    function wrap(uint256 amount) internal pure returns (Execution memory) {
        return Execution(WETH, amount, abi.encodeCall(IVenueCalls.deposit, ()));
    }

    function approve(address token, address spender, uint256 amount) internal pure returns (Execution memory) {
        return Execution(token, 0, abi.encodeCall(IVenueCalls.approve, (spender, amount)));
    }

    function supply(address asset, uint256 amount, address onBehalfOf) internal pure returns (Execution memory) {
        return Execution(AAVE_POOL, 0, abi.encodeCall(IVenueCalls.supply, (asset, amount, onBehalfOf, 0)));
    }

    function exactIn(address tokenIn, address tokenOut, uint256 amountIn, address recipient)
        internal
        pure
        returns (Execution memory)
    {
        return Execution(
            ROUTER,
            0,
            abi.encodeCall(
                IVenueCalls.exactInputSingle,
                (IVenueCalls.ExactInputSingleParams(tokenIn, tokenOut, 3000, recipient, amountIn, 0, 0))
            )
        );
    }

    /// Wraps 1 ETH and supplies `amount` of it to Aave.
    function wrapOnly(uint256 amount) internal view returns (Execution[] memory c) {
        c = new Execution[](1);
        c[0] = wrap(amount);
    }

    function wrapAndSupply(uint256 amount) internal returns (bool) {
        return send(
            calls3(wrap(1 ether), approve(WETH, AAVE_POOL, amount), supply(WETH, amount, account)),
            one(spend(WETH, amount))
        );
    }

    // --- What the session may do

    /// EIP-170: a contract over 24,576 bytes can't be deployed. Foundry's
    /// tests lift the limit, so check it here.
    function test_PolicyFitsTheContractSizeLimit() public view {
        assertLe(address(policy).code.length, 24_576);
    }

    function test_WrapApproveAndSupplyToAave() public {
        installDefault();
        assertTrue(wrapAndSupply(0.4 ether));
        assertEq(IERC20(WETH).allowance(account, AAVE_POOL), 0, "approval fully used");
        assertEq(policy.usedToday(id, account, policy.meterOf(1, WETH)), 0.4 ether);
        assertEq(IERC20(WETH).balanceOf(account), 0.6 ether);
    }

    function test_BorrowUnderTheBorrowCap() public {
        installDefault();
        assertTrue(wrapAndSupply(0.5 ether));
        Execution[] memory c = calls1(
            AAVE_POOL,
            0,
            abi.encodeWithSignature(
                "borrow(address,uint256,uint256,uint16,address)", AAVE_USDC, 1e6, 2, uint16(0), account
            )
        );
        assertTrue(send(c, one(borrowed(AAVE_USDC, 1e6))), string(lastRevert));
        assertEq(IERC20(AAVE_USDC).balanceOf(account), 1e6);
    }

    function test_RevertWhen_BorrowOverTheBorrowCap() public {
        installDefault();
        assertTrue(wrapAndSupply(0.5 ether));
        Execution[] memory c = calls1(
            AAVE_POOL,
            0,
            abi.encodeWithSignature(
                "borrow(address,uint256,uint256,uint16,address)", AAVE_USDC, 101e6, 2, uint16(0), account
            )
        );
        bytes32 m = policy.meterOf(2, AAVE_USDC);
        refuse(
            c, one(borrowed(AAVE_USDC, 101e6)), abi.encodeWithSelector(VenuePolicy.OverCap.selector, m, 101e6, 100e6)
        );
    }

    function test_SwapIntoAddedToken() public {
        installDefault();
        assertTrue(policy.capOf(id, account, CIRCLE_USDC).added, "Circle USDC is an added token");
        uint256 amount = 0.001 ether;
        assertTrue(
            send(
                calls3(wrap(amount), approve(WETH, ROUTER, amount), exactIn(WETH, CIRCLE_USDC, amount, account)),
                one(spend(WETH, amount))
            )
        );
        assertGt(IERC20(CIRCLE_USDC).balanceOf(account), 0);
        assertEq(IERC20(WETH).allowance(account, ROUTER), 0);
    }

    function test_SwapToRouterCallerFlag() public {
        installDefault();
        uint256 amount = 0.001 ether;
        assertTrue(
            send(
                calls3(wrap(amount), approve(WETH, ROUTER, amount), exactIn(WETH, CIRCLE_USDC, amount, address(1))),
                one(spend(WETH, amount))
            )
        );
        assertGt(IERC20(CIRCLE_USDC).balanceOf(account), 0);
    }

    function exactOut(uint256 amountOut, uint256 amountInMax) internal pure returns (Execution memory) {
        return Execution(
            ROUTER,
            0,
            abi.encodeCall(
                IVenueCalls.exactOutputSingle,
                (IVenueCalls.ExactOutputSingleParams(WETH, CIRCLE_USDC, 3000, address(1), amountOut, amountInMax, 0))
            )
        );
    }

    function test_ExactOutputSwapResetsItsApproval() public {
        installDefault();
        Execution[] memory c = new Execution[](4);
        c[0] = wrap(0.5 ether);
        c[1] = approve(WETH, ROUTER, 0.5 ether);
        c[2] = exactOut(1e5, 0.5 ether);
        c[3] = approve(WETH, ROUTER, 0);
        assertTrue(send(c, one(spend(WETH, 0.5 ether))));
        assertEq(IERC20(CIRCLE_USDC).balanceOf(account), 1e5);
        assertEq(IERC20(WETH).allowance(account, ROUTER), 0);
    }

    function test_RevertWhen_ExactOutputSwapLeavesAnApproval() public {
        installDefault();
        refuse(
            calls3(wrap(0.5 ether), approve(WETH, ROUTER, 0.5 ether), exactOut(1e5, 0.5 ether)),
            one(spend(WETH, 0.5 ether)),
            abi.encodeWithSelector(VenuePolicy.ApprovalNotReset.selector)
        );
    }

    function test_TransferToGrantedRecipient() public {
        installDefault();
        Execution memory t = Execution(WETH, 0, abi.encodeCall(IVenueCalls.transfer, (friend, 0.1 ether)));
        assertTrue(send(calls2(wrap(0.1 ether), t), one(spend(WETH, 0.1 ether))));
        assertEq(IERC20(WETH).balanceOf(friend), 0.1 ether);
    }

    function test_RevertWhen_TransferToAnyoneElse() public {
        installDefault();
        address stranger = makeAddr("stranger");
        Execution memory t = Execution(WETH, 0, abi.encodeCall(IVenueCalls.transfer, (stranger, 0.1 ether)));
        refuse(
            calls2(wrap(0.1 ether), t),
            one(spend(WETH, 0.1 ether)),
            abi.encodeWithSelector(VenuePolicy.RecipientNotGranted.selector, 1, stranger)
        );
    }

    function test_WithdrawFromAaveAndUnwrap() public {
        installDefault();
        assertTrue(wrapAndSupply(0.5 ether));
        Execution[] memory c = new Execution[](2);
        c[0] = Execution(
            AAVE_POOL, 0, abi.encodeWithSignature("withdraw(address,uint256,address)", WETH, 0.1 ether, account)
        );
        c[1] = Execution(WETH, 0, abi.encodeWithSignature("withdraw(uint256)", 0.1 ether));
        uint256 before = account.balance;
        uint256 wethBefore = IERC20(WETH).balanceOf(account);
        assertTrue(send(c, noCharge()));
        // The account also pays this operation's gas (no paymaster in the tests).
        assertGt(account.balance, before + 0.099 ether);
        assertEq(IERC20(WETH).balanceOf(account), wethBefore);
    }

    // --- Daily caps

    function test_DailyCapAcrossOperations() public {
        installDefault();
        assertTrue(wrapAndSupply(0.6 ether));
        // Within the per-operation check, but over the day's total: the charge
        // reverts during execution and undoes the whole batch.
        uint256 balance = IERC20(WETH).balanceOf(account);
        assertFalse(
            send(
                calls2(approve(WETH, AAVE_POOL, 0.4 ether + 1), supply(WETH, 0.4 ether + 1, account)),
                one(spend(WETH, 0.4 ether + 1))
            )
        );
        assertEq(IERC20(WETH).balanceOf(account), balance, "nothing supplied");
        assertEq(policy.usedToday(id, account, policy.meterOf(1, WETH)), 0.6 ether);
        // Up to the cap is fine.
        assertTrue(
            send(
                calls2(approve(WETH, AAVE_POOL, 0.4 ether), supply(WETH, 0.4 ether, account)),
                one(spend(WETH, 0.4 ether))
            )
        );
        // A new UTC day starts from zero.
        vm.warp(block.timestamp + 1 days);
        assertEq(policy.usedToday(id, account, policy.meterOf(1, WETH)), 0);
        assertTrue(wrapAndSupply(0.5 ether));
    }

    function test_RevertWhen_OneOperationIsOverTheCap() public {
        installDefault();
        bytes32 m = policy.meterOf(1, WETH);
        refuse(
            calls3(wrap(1 ether), approve(WETH, AAVE_POOL, 1 ether + 1), supply(WETH, 1 ether + 1, account)),
            one(spend(WETH, 1 ether + 1)),
            abi.encodeWithSelector(VenuePolicy.OverCap.selector, m, 1 ether + 1, 1 ether)
        );
    }

    function test_RevertWhen_ChargeIsMissing() public {
        installDefault();
        refuse(
            calls3(wrap(1 ether), approve(WETH, AAVE_POOL, 0.1 ether), supply(WETH, 0.1 ether, account)),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.MissingCharge.selector)
        );
    }

    function test_RevertWhen_ChargeIsLessThanSpent() public {
        installDefault();
        refuse(
            calls3(wrap(1 ether), approve(WETH, AAVE_POOL, 0.1 ether), supply(WETH, 0.1 ether, account)),
            one(spend(WETH, 0.05 ether)),
            abi.encodeWithSelector(VenuePolicy.ChargeMismatch.selector)
        );
    }

    function test_RevertWhen_CallAfterCharge() public {
        installDefault();
        Execution[] memory c = new Execution[](5);
        c[0] = wrap(1 ether);
        c[1] = approve(WETH, AAVE_POOL, 0.1 ether);
        c[2] = supply(WETH, 0.1 ether, account);
        c[3] = chargeCall(PERMISSION, one(spend(WETH, 0.1 ether)));
        c[4] = Execution(WETH, 0, abi.encodeCall(IVenueCalls.transfer, (friend, 0.9 ether)));
        refuse(c, one(spend(WETH, 0.9 ether)), abi.encodeWithSelector(VenuePolicy.CallAfterCharge.selector, 4));
    }

    function test_ChargeByAnotherAccountDoesNothingHere() public {
        installDefault();
        vm.expectRevert(abi.encodeWithSelector(SessionPolicyBase.NotInstalled.selector, id, address(this)));
        bytes32[] memory meters = new bytes32[](0);
        policy.charge(id, meters, new uint256[](0));
    }

    // --- Exact approvals

    function test_RevertWhen_ApprovalIsNotUsedByTheNextCall() public {
        installDefault();
        refuse(
            calls2(wrap(1 ether), approve(WETH, AAVE_POOL, type(uint256).max)),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.ApprovalNotUsed.selector, type(uint256).max)
        );
    }

    function test_RevertWhen_ApprovalIsMoreThanTheSpend() public {
        installDefault();
        refuse(
            calls3(wrap(1 ether), approve(WETH, AAVE_POOL, 0.5 ether), supply(WETH, 0.1 ether, account)),
            one(spend(WETH, 0.1 ether)),
            abi.encodeWithSelector(VenuePolicy.ApprovalMismatch.selector, 2)
        );
    }

    function test_RevertWhen_ApprovalIsForAnotherVenue() public {
        installDefault();
        refuse(
            calls3(wrap(1 ether), approve(WETH, ROUTER, 0.1 ether), supply(WETH, 0.1 ether, account)),
            one(spend(WETH, 0.1 ether)),
            abi.encodeWithSelector(VenuePolicy.ApprovalMismatch.selector, 2)
        );
    }

    function test_RevertWhen_ApprovalIsToANonVenue() public {
        installDefault();
        address stranger = makeAddr("stranger");
        refuse(
            calls2(wrap(1 ether), approve(WETH, stranger, 1 ether)),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.VenueNotGranted.selector, 1, stranger)
        );
    }

    // --- Where the money goes

    function test_RevertWhen_SupplyOnBehalfOfSomeoneElse() public {
        installDefault();
        refuse(
            calls3(wrap(1 ether), approve(WETH, AAVE_POOL, 0.1 ether), supply(WETH, 0.1 ether, friend)),
            one(spend(WETH, 0.1 ether)),
            abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 2)
        );
    }

    function test_RevertWhen_WithdrawToSomeoneElse() public {
        installDefault();
        refuse(
            calls1(AAVE_POOL, 0, abi.encodeWithSignature("withdraw(address,uint256,address)", WETH, 1, friend)),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 0)
        );
    }

    function test_RevertWhen_BorrowOnBehalfOfSomeoneElse() public {
        installDefault();
        refuse(
            calls1(
                AAVE_POOL,
                0,
                abi.encodeWithSignature(
                    "borrow(address,uint256,uint256,uint16,address)", AAVE_USDC, 1e6, 2, uint16(0), friend
                )
            ),
            one(borrowed(AAVE_USDC, 1e6)),
            abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 0)
        );
    }

    function test_RevertWhen_SwapPaysSomeoneElse() public {
        installDefault();
        refuse(
            calls3(
                wrap(0.001 ether), approve(WETH, ROUTER, 0.001 ether), exactIn(WETH, CIRCLE_USDC, 0.001 ether, friend)
            ),
            one(spend(WETH, 0.001 ether)),
            abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 2)
        );
    }

    function test_RevertWhen_SwapLeavesOutputInTheRouter() public {
        installDefault();
        // address(2) is SwapRouter02's "keep it in the router", where anyone can sweep it.
        refuse(
            calls3(
                wrap(0.001 ether),
                approve(WETH, ROUTER, 0.001 ether),
                exactIn(WETH, CIRCLE_USDC, 0.001 ether, address(2))
            ),
            one(spend(WETH, 0.001 ether)),
            abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 2)
        );
    }

    function test_RevertWhen_SwapIntoTokenNotGranted() public {
        installDefault();
        address link = 0x810D46F9a9027E28F9B01F75E2bdde839dA61115;
        refuse(
            calls3(wrap(0.001 ether), approve(WETH, ROUTER, 0.001 ether), exactIn(WETH, link, 0.001 ether, account)),
            one(spend(WETH, 0.001 ether)),
            abi.encodeWithSelector(VenuePolicy.TokenNotGranted.selector, 2, link)
        );
    }

    function test_RevertWhen_SwapPathHopsThroughTokenNotGranted() public {
        installDefault();
        address link = 0x810D46F9a9027E28F9B01F75E2bdde839dA61115;
        bytes memory path = abi.encodePacked(WETH, uint24(3000), link, uint24(3000), CIRCLE_USDC);
        Execution memory s = Execution(
            ROUTER,
            0,
            abi.encodeCall(IVenueCalls.exactInput, (IVenueCalls.ExactInputParams(path, account, 0.001 ether, 0)))
        );
        refuse(
            calls3(wrap(0.001 ether), approve(WETH, ROUTER, 0.001 ether), s),
            one(spend(WETH, 0.001 ether)),
            abi.encodeWithSelector(VenuePolicy.TokenNotGranted.selector, 2, link)
        );
    }

    function test_RevertWhen_CollateralSwitchedOff() public {
        installDefault();
        bytes memory d = abi.encodeCall(IVenueCalls.setUserUseReserveAsCollateral, (WETH, false));
        refuse(
            calls1(AAVE_POOL, 0, d),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 0, AAVE_POOL, bytes4(d))
        );
    }

    function test_RevertWhen_FunctionNotInTheTable() public {
        installDefault();
        // flashLoanSimple(address,address,uint256,bytes,uint16)
        bytes memory d = abi.encodeWithSignature(
            "flashLoanSimple(address,address,uint256,bytes,uint16)", account, WETH, 1 ether, "", uint16(0)
        );
        refuse(
            calls1(AAVE_POOL, 0, d),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 0, AAVE_POOL, bytes4(d))
        );
    }

    // --- The grant picks the venues

    function test_RevertWhen_VenueNotInTheGrant() public {
        VenuePolicy.Grant memory g = defaultGrant();
        g.venues = bit(VenueKind.WRAPPER);
        install(PERMISSION, g);
        refuse(
            calls3(wrap(1 ether), approve(WETH, AAVE_POOL, 0.1 ether), supply(WETH, 0.1 ether, account)),
            one(spend(WETH, 0.1 ether)),
            abi.encodeWithSelector(VenuePolicy.VenueNotGranted.selector, 1, AAVE_POOL)
        );
    }

    function test_RevertWhen_VenueOnAnotherChain() public {
        // Same addresses, but the table is keyed by chain ID: on chain 1 they
        // aren't venues at all.
        vm.chainId(1);
        VenuePolicy.Grant memory g = defaultGrant();
        g.caps[1].dailyBorrow = 0; // not a listed asset on chain 1, so it can't be borrowed
        install(PERMISSION, g);
        assertTrue(policy.capOf(id, account, WETH).added, "not on chain 1's list");
        refuse(
            calls1(AAVE_POOL, 0, abi.encodeWithSignature("withdraw(address,uint256,address)", WETH, 1, account)),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 0, AAVE_POOL, bytes4(0))
        );
    }

    // --- Added tokens

    function test_RevertWhen_AddedTokenIsTheAccount() public {
        VenuePolicy.Grant memory g = defaultGrant();
        g.caps[2] = VenuePolicy.Cap(account, 1, 0);
        expectInstallFails(g, abi.encodeWithSelector(VenuePolicy.InvalidCap.selector, 2));
    }

    function test_RevertWhen_AddedTokenIsTheRootValidator() public {
        VenuePolicy.Grant memory g = defaultGrant();
        g.caps[2] = VenuePolicy.Cap(passkeyValidator, 1, 0);
        expectInstallFails(g, abi.encodeWithSelector(VenuePolicy.InvalidCap.selector, 2));
    }

    function test_RevertWhen_AddedTokenIsThePolicy() public {
        VenuePolicy.Grant memory g = defaultGrant();
        g.caps[2] = VenuePolicy.Cap(address(policy), 1, 0);
        expectInstallFails(g, abi.encodeWithSelector(VenuePolicy.InvalidCap.selector, 2));
    }

    function test_RevertWhen_AddedTokenIsAVenue() public {
        VenuePolicy.Grant memory g = defaultGrant();
        g.caps[2] = VenuePolicy.Cap(AAVE_POOL, 1, 0);
        expectInstallFails(g, abi.encodeWithSelector(VenuePolicy.InvalidCap.selector, 2));
    }

    function test_RevertWhen_AddedTokenIsBorrowed() public {
        VenuePolicy.Grant memory g = defaultGrant();
        g.caps[2] = VenuePolicy.Cap(CIRCLE_USDC, 1, 1);
        expectInstallFails(g, abi.encodeWithSelector(VenuePolicy.InvalidCap.selector, 2));
    }

    function test_RevertWhen_RecipientIsAVenue() public {
        VenuePolicy.Grant memory g = defaultGrant();
        g.recipients[0] = AAVE_POOL;
        expectInstallFails(g, abi.encodeWithSelector(VenuePolicy.InvalidRecipient.selector, 0));
    }

    function test_RevertWhen_SessionCallsSignerAsAddedToken() public {
        // The signer isn't known at install (Kernel installs it after the
        // policies), so the base refuses calls to it on every operation.
        VenuePolicy.Grant memory g = defaultGrant();
        g.caps[2] = VenuePolicy.Cap(ecdsaSigner, 1, 0);
        install(PERMISSION, g);
        refuse(
            calls1(ecdsaSigner, 0, abi.encodeCall(IVenueCalls.transfer, (friend, 1))),
            one(spend(ecdsaSigner, 1)),
            abi.encodeWithSelector(SessionPolicyBase.CallToModule.selector, 0, ecdsaSigner)
        );
    }

    function expectInstallFails(VenuePolicy.Grant memory g, bytes memory err) internal {
        // The install runs inside a passkey operation; its failure shows as a
        // failed operation, with the policy's error inside Kernel's revert.
        bytes[] memory parts = new bytes[](2);
        parts[0] = abi.encodePacked(bytes2(0), address(policy), abi.encodePacked(WINDOW, abi.encode(g)));
        parts[1] = abi.encodePacked(bytes2(0), ecdsaSigner, sessionKey);
        bytes21[] memory vIds = new bytes21[](1);
        vIds[0] = permissionVId(PERMISSION);
        IKernel.ValidationConfig[] memory configs = new IKernel.ValidationConfig[](1);
        configs[0] = IKernel.ValidationConfig({nonce: 1, hook: address(0)});
        bytes[] memory validationData = new bytes[](1);
        validationData[0] = abi.encode(parts);
        bytes memory callData = single(
            account, abi.encodeCall(IKernel.installValidations, (vIds, configs, validationData, new bytes[](1)))
        );
        assertFalse(sendAsPasskey(callData), "install should fail");
        assertEq(lastRevert, err);
        assertFalse(policy.isInitialized(account));
    }

    // --- The base rules still hold

    // --- Revoke

    function test_PasskeyRevokesTheSession() public {
        installDefault();
        assertTrue(wrapAndSupply(0.1 ether));
        assertTrue(revokePermission(PERMISSION, 1), string(lastRevert));
        assertFalse(policy.isInitialized(account), "policy uninstalled");

        // Kernel cleared the permission's signer: the session key can't validate.
        PackedUserOperation memory userOp =
            sessionOp(PERMISSION, sessionPk, op(PERMISSION, calls1(WETH, 0.1 ether, abi.encodeCall(IVenueCalls.deposit, ())), one(spend(WETH, 0.1 ether))));
        vm.expectRevert();
        submit(userOp);
    }

    function test_ReinstallAfterRevokeStartsFresh() public {
        installDefault();
        assertTrue(wrapAndSupply(0.3 ether));
        assertEq(policy.usedToday(id, account, policy.meterOf(1, WETH)), 0.3 ether);
        assertTrue(revokePermission(PERMISSION, 1));

        installDefault();
        assertEq(policy.usedToday(id, account, policy.meterOf(1, WETH)), 0, "the day's spend starts again");
        assertTrue(wrapAndSupply(0.2 ether), string(lastRevert));
    }

    function test_RevertWhen_SessionRevokesAnotherPermission() public {
        // A session can't uninstall anything: the call targets the account.
        installDefault();
        bytes[] memory parts = new bytes[](2);
        bytes memory d = abi.encodeCall(IKernel.uninstallValidation, (permissionVId(0x7e4e0002), abi.encode(parts), ""));
        refuse(calls1(account, 0, d), noCharge(), abi.encodeWithSelector(SessionPolicyBase.CallToAccount.selector, 0));
    }

    // --- Emergency pause (MarviiPause)

    function test_RevertWhen_SessionPaysItsOwnGas() public {
        installDefault();
        PackedUserOperation memory userOp =
            sessionOp(PERMISSION, sessionPk, op(PERMISSION, wrapOnly(0.1 ether), noCharge()));
        userOp.paymasterAndData = "";
        signSession(userOp, sessionPk);
        uint256 eth = account.balance;
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.SelfPaidGas.selector));
        submit(userOp);
        assertEq(account.balance, eth, "no gas paid");
    }

    function test_SessionWithoutFeeNeedsNoPaymaster() public {
        // Tempo: no native coin, so operations carry a zero gas price.
        installDefault();
        PackedUserOperation memory userOp =
            sessionOp(PERMISSION, sessionPk, op(PERMISSION, wrapOnly(0.1 ether), noCharge()));
        userOp.paymasterAndData = "";
        userOp.gasFees = bytes32(uint256(1 gwei) << 128);
        signSession(userOp, sessionPk);
        assertTrue(handle(userOp), string(lastRevert));
    }

    function test_PauseStopsEverySessionOperation() public {
        installDefault();
        uint256 before = IERC20(WETH).balanceOf(account);
        uint256 eth = account.balance;
        pause.setPaused(true);
        // Validation passes (it may not read the switch); the final touch
        // reverts, so the whole batch, wrap and supply included, is undone.
        assertFalse(wrapAndSupply(0.1 ether));
        assertEq(lastRevert, abi.encodeWithSelector(VenuePolicy.Paused.selector));
        assertEq(IERC20(WETH).balanceOf(account), before, "nothing moved");
        assertLe(account.balance, eth, "nothing wrapped back");
        assertGt(account.balance, eth - 0.1 ether, "nothing wrapped");
        assertEq(policy.usedToday(id, account, policy.meterOf(1, WETH)), 0, "nothing charged");
    }

    function test_PasskeyStillWorksWhilePaused() public {
        installDefault();
        pause.setPaused(true);
        assertTrue(revokePermission(PERMISSION, 1), string(lastRevert));
        address next = address(new NewImplementation());
        assertTrue(sendAsPasskey(single(account, abi.encodeCall(IKernel.upgradeTo, (next)))));
        assertEq(implementation(), next);
    }

    function test_UnpauseRestoresTheGrant() public {
        installDefault();
        pause.setPaused(true);
        assertFalse(wrapAndSupply(0.1 ether));
        pause.setPaused(false);
        assertTrue(wrapAndSupply(0.1 ether), string(lastRevert));
    }

    function test_RevertWhen_SomeoneElsePauses() public {
        vm.prank(friend);
        vm.expectRevert(MarviiPause.NotHolder.selector);
        pause.setPaused(true);
        vm.expectRevert(MarviiPause.NoHolder.selector);
        new MarviiPause(address(0));
    }

    function test_RevertWhen_TheSwitchHasNoCode() public {
        // Fails closed: a policy pointing at an empty address refuses every session.
        policy = new VenuePolicy(table, makeAddr("no switch"));
        installDefault();
        assertFalse(wrapAndSupply(0.1 ether));
    }

    function test_PasskeyCanStillUpgrade() public {
        installDefault();
        address next = address(new NewImplementation());
        assertTrue(sendAsPasskey(single(account, abi.encodeCall(IKernel.upgradeTo, (next)))));
        assertEq(implementation(), next);
    }

    function test_RevertWhen_SessionCallsAccount() public {
        installDefault();
        refuse(
            calls1(account, 0, abi.encodeCall(IKernel.upgradeTo, (address(0xbad)))),
            noCharge(),
            abi.encodeWithSelector(SessionPolicyBase.CallToAccount.selector, 0)
        );
    }

    function test_RevertWhen_SessionCallsRootValidator() public {
        installDefault();
        refuse(
            calls1(passkeyValidator, 0, abi.encodeWithSignature("onInstall(bytes)", "")),
            noCharge(),
            abi.encodeWithSelector(SessionPolicyBase.CallToModule.selector, 0, passkeyValidator)
        );
    }

    function test_RevertWhen_SessionDelegatecalls() public {
        installDefault();
        bytes memory callData = abi.encodeCall(
            IKernel.execute, (MODE_DELEGATECALL, abi.encodePacked(WETH, abi.encodeCall(IVenueCalls.deposit, ())))
        );
        PackedUserOperation memory userOp = sessionOp(PERMISSION, sessionPk, callData);
        expectRefused(abi.encodeWithSelector(SessionPolicyBase.UnexpectedExecMode.selector, MODE_DELEGATECALL));
        submit(userOp);
    }

    function test_RevertWhen_ValueSentToANonWrapper() public {
        installDefault();
        refuse(
            calls1(friend, 1 ether, ""),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 0, friend, bytes4(0))
        );
    }

    function test_RevertWhen_ValueSentToTheRouter() public {
        installDefault();
        Execution memory s = exactIn(WETH, CIRCLE_USDC, 0.001 ether, account);
        s.value = 0.001 ether;
        refuse(
            calls1(s.target, s.value, s.callData),
            one(spend(WETH, 0.001 ether)),
            abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 0, ROUTER, bytes4(s.callData))
        );
    }

    function test_RevertWhen_BatchHidesBadCallLater() public {
        installDefault();
        refuse(
            calls2(wrap(0.1 ether), Execution(account, 0, abi.encodeCall(IKernel.upgradeTo, (address(0xbad))))),
            noCharge(),
            abi.encodeWithSelector(SessionPolicyBase.CallToAccount.selector, 1)
        );
    }

    // --- Venus (BNB testnet), with stand-ins etched at the real addresses

    function setUpVenus() internal {
        vm.chainId(97);
        vm.etch(VENUS_USDC, type(MockERC20).runtimeCode);
        vm.etch(VUSDC, type(MockVToken).runtimeCode);
        vm.etch(VBNB, type(MockVBNB).runtimeCode);
        vm.etch(VENUS_COMPTROLLER, type(MockComptroller).runtimeCode);
        MockVToken(VUSDC).setUnderlying(VENUS_USDC);
        MockERC20(VENUS_USDC).mintTo(account, 1000e6);
        vm.deal(VBNB, 10 ether);

        VenuePolicy.Grant memory g;
        g.venues = bit(VenueKind.VENUS_MARKET) | bit(VenueKind.VENUS_NATIVE_MARKET) | bit(VenueKind.VENUS_COMPTROLLER);
        g.caps = new VenuePolicy.Cap[](2);
        g.caps[0] = VenuePolicy.Cap(VENUS_USDC, 500e6, 50e6);
        g.caps[1] = VenuePolicy.Cap(address(0), 1 ether, 0.1 ether);
        install(PERMISSION, g);
    }

    // --- Tempo Earn (Moderato addresses, mocks etched there)

    address constant PATHUSD = 0x20C0000000000000000000000000000000000000;
    address constant TSAVEE = 0x20C000000000000000000000F04907b5E12D93F1;
    address constant EARN = 0xa7DCD23AE79779e80bc5eEee23B224A76e17C7EF;

    function setUpEarn() internal {
        vm.chainId(42431);
        vm.etch(PATHUSD, type(MockERC20).runtimeCode);
        vm.etch(TSAVEE, type(MockERC20).runtimeCode);
        vm.etch(EARN, type(MockEarnVault).runtimeCode);
        MockEarnVault(EARN).setUp(PATHUSD, TSAVEE);
        MockERC20(PATHUSD).mintTo(account, 1000e6);

        VenuePolicy.Grant memory g;
        g.venues = bit(VenueKind.TEMPO_EARN);
        g.caps = new VenuePolicy.Cap[](2);
        g.caps[0] = VenuePolicy.Cap(PATHUSD, 500e6, 0);
        // the share token isn't on Marvii's list: the grant adds it
        g.caps[1] = VenuePolicy.Cap(TSAVEE, 500e6, 0);
        install(PERMISSION, g);
    }

    function earnDeposit(uint256 amount, address receiver) internal pure returns (Execution memory) {
        return Execution(EARN, 0, abi.encodeCall(MockEarnVault.deposit, (amount, receiver, 1)));
    }

    function earnRedeem(uint256 shares, address receiver) internal pure returns (Execution memory) {
        return Execution(EARN, 0, abi.encodeCall(MockEarnVault.redeem, (shares, receiver, 1)));
    }

    function test_EarnDepositAndRedeem() public {
        setUpEarn();
        assertTrue(
            send(calls2(approve(PATHUSD, EARN, 100e6), earnDeposit(100e6, account)), one(spend(PATHUSD, 100e6))),
            string(lastRevert)
        );
        assertEq(MockERC20(TSAVEE).balanceOf(account), 100e6);
        assertEq(policy.usedToday(id, account, policy.meterOf(1, PATHUSD)), 100e6);

        // redeeming spends nothing: no charge
        assertTrue(send(calls2(approve(TSAVEE, EARN, 100e6), earnRedeem(100e6, account)), noCharge()), string(lastRevert));
        assertEq(MockERC20(PATHUSD).balanceOf(account), 1000e6);
        assertEq(MockERC20(TSAVEE).allowance(account, EARN), 0, "share approval fully used");
    }

    function test_RevertWhen_EarnDepositOverTheCap() public {
        setUpEarn();
        refuse(
            calls2(approve(PATHUSD, EARN, 600e6), earnDeposit(600e6, account)),
            one(spend(PATHUSD, 600e6)),
            abi.encodeWithSelector(VenuePolicy.OverCap.selector, policy.meterOf(1, PATHUSD), 600e6, 500e6)
        );
    }

    function test_RevertWhen_EarnDepositForSomeoneElse() public {
        setUpEarn();
        refuse(
            calls2(approve(PATHUSD, EARN, 100e6), earnDeposit(100e6, friend)),
            one(spend(PATHUSD, 100e6)),
            abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 1)
        );
    }

    function test_RevertWhen_EarnRedeemsToSomeoneElse() public {
        setUpEarn();
        refuse(
            calls2(approve(TSAVEE, EARN, 100e6), earnRedeem(100e6, friend)),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 1)
        );
    }

    function test_RevertWhen_EarnShareApprovalIsMoreThanTheRedeem() public {
        setUpEarn();
        refuse(
            calls2(approve(TSAVEE, EARN, 200e6), earnRedeem(100e6, account)),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.ApprovalMismatch.selector, 1)
        );
    }

    function test_VenusSupplyEnterAndBorrow() public {
        setUpVenus();
        address[] memory markets = new address[](2);
        markets[0] = VUSDC;
        markets[1] = VBNB;
        Execution[] memory c = new Execution[](4);
        c[0] = approve(VENUS_USDC, VUSDC, 100e6);
        c[1] = Execution(VUSDC, 0, abi.encodeWithSignature("mint(uint256)", 100e6));
        c[2] = Execution(VENUS_COMPTROLLER, 0, abi.encodeCall(IVenueCalls.enterMarkets, (markets)));
        c[3] = Execution(VBNB, 0.5 ether, abi.encodeWithSignature("mint()"));
        Charge[] memory ch = new Charge[](2);
        ch[0] = spend(VENUS_USDC, 100e6);
        ch[1] = spend(address(0), 0.5 ether);
        assertTrue(send(c, ch), string(lastRevert));
        assertEq(MockVToken(VUSDC).supplied(account), 100e6);
        assertEq(MockVBNB(VBNB).supplied(account), 0.5 ether);

        Execution[] memory b = calls1(VBNB, 0, abi.encodeWithSignature("borrow(uint256)", 0.1 ether));
        assertTrue(send(b, one(borrowed(address(0), 0.1 ether))));
        assertEq(MockVBNB(VBNB).borrowed(account), 0.1 ether);
    }

    function test_RevertWhen_VenusMintBehalf() public {
        setUpVenus();
        bytes memory d = abi.encodeCall(MockVToken.mintBehalf, (friend, 100e6));
        refuse(
            calls2(approve(VENUS_USDC, VUSDC, 100e6), Execution(VUSDC, 0, d)),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 1, VUSDC, bytes4(d))
        );
    }

    function test_RevertWhen_VenusEntersUnlistedMarket() public {
        setUpVenus();
        address[] memory markets = new address[](1);
        markets[0] = friend;
        bytes memory d = abi.encodeCall(IVenueCalls.enterMarkets, (markets));
        refuse(
            calls1(VENUS_COMPTROLLER, 0, d),
            noCharge(),
            abi.encodeWithSelector(VenuePolicy.NotListed.selector, 0, friend)
        );
    }

    function test_RevertWhen_VenusBorrowOverCap() public {
        setUpVenus();
        bytes32 m = policy.meterOf(2, address(0));
        refuse(
            calls1(VBNB, 0, abi.encodeWithSignature("borrow(uint256)", 0.2 ether)),
            one(borrowed(address(0), 0.2 ether)),
            abi.encodeWithSelector(VenuePolicy.OverCap.selector, m, 0.2 ether, 0.1 ether)
        );
    }

    // --- Through a venue checker: Uniswap's Universal Router with Permit2 (Base Sepolia)

    address constant UNIVERSAL_ROUTER = 0x492E6456D9528771018DeB9E87ef7750EF184104;
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    function setUpUniversalRouter() internal {
        VenuePolicy.Grant memory g = defaultGrant();
        g.venues = bit(VenueKind.WRAPPER) | bit(VenueKind.UNIVERSAL_ROUTER);
        install(PERMISSION, g);
    }

    function permit2Approve(address token, address spender, uint256 amount, uint48 expiration)
        internal
        pure
        returns (Execution memory)
    {
        return Execution(
            PERMIT2,
            0,
            abi.encodeWithSignature("approve(address,address,uint160,uint48)", token, spender, uint160(amount), expiration)
        );
    }

    function urSwap(address recipient, uint256 amountIn) internal view returns (Execution memory) {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(recipient, amountIn, uint256(0), abi.encodePacked(WETH, uint24(3000), CIRCLE_USDC), true);
        return Execution(
            UNIVERSAL_ROUTER,
            0,
            abi.encodeWithSignature("execute(bytes,bytes[],uint256)", hex"00", inputs, block.timestamp + 60)
        );
    }

    function urOp(address recipient, uint48 expiration) internal pure returns (Execution[] memory c) {
        c = new Execution[](4);
        c[0] = wrap(0.1 ether);
        c[1] = approve(WETH, PERMIT2, 0.1 ether);
        c[2] = permit2Approve(WETH, UNIVERSAL_ROUTER, 0.1 ether, expiration);
        c[3] = Execution(address(0), 0, ""); // filled by the caller
        recipient;
    }

    function test_UniversalRouterSwapThroughPermit2() public {
        setUpUniversalRouter();
        Execution[] memory c = urOp(account, 0);
        c[3] = urSwap(address(1), 0.1 ether); // MSG_SENDER
        assertTrue(send(c, one(spend(WETH, 0.1 ether))), string(lastRevert));
        assertGt(IERC20(CIRCLE_USDC).balanceOf(account), 0, "got USDC");
        assertEq(IERC20(WETH).allowance(account, PERMIT2), 0, "ERC-20 approval used up");
        assertEq(policy.usedToday(id, account, policy.meterOf(1, WETH)), 0.1 ether);
    }

    function test_RevertWhen_UniversalRouterPaysSomeoneElse() public {
        setUpUniversalRouter();
        Execution[] memory c = urOp(account, 0);
        c[3] = urSwap(friend, 0.1 ether);
        refuse(c, one(spend(WETH, 0.1 ether)), abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 3));
    }

    function test_RevertWhen_Permit2ApprovalOutlivesTheOperation() public {
        setUpUniversalRouter();
        Execution[] memory c = urOp(account, uint48(block.timestamp + 1 days));
        c[3] = urSwap(address(1), 0.1 ether);
        refuse(
            c,
            one(spend(WETH, 0.1 ether)),
            abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 2, PERMIT2, bytes4(0x87517c45))
        );
    }

    function test_RevertWhen_UniversalRouterNotGranted() public {
        installDefault();
        Execution[] memory c = urOp(account, 0);
        c[3] = urSwap(address(1), 0.1 ether);
        refuse(c, one(spend(WETH, 0.1 ether)), abi.encodeWithSelector(VenuePolicy.VenueNotGranted.selector, 1, PERMIT2));
    }

    // --- Orders the session key signs (ERC-1271): Limitless on Base

    address constant LIMITLESS = 0x05c748E2f4DcDe0ec9Fa8DDc40DE6b867f923fa5;
    address constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    /// Limitless's own hashing (its Hashing.sol and OrderStructs.sol).
    function limitlessHash(OrderChecker.LimitlessOrder memory o) internal view returns (bytes32) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Limitless CTF Exchange"),
                keccak256("1"),
                block.chainid,
                LIMITLESS
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "Order(uint256 salt,address maker,address signer,address taker,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint256 expiration,uint256 nonce,uint256 feeRateBps,uint8 side,uint8 signatureType)"
                ),
                o
            )
        );
        return keccak256(abi.encodePacked(hex"1901", domain, structHash));
    }

    function limitlessOrder(uint256 makerAmount) internal view returns (OrderChecker.LimitlessOrder memory) {
        return OrderChecker.LimitlessOrder(
            1, account, account, address(0), 77, makerAmount, makerAmount * 2, block.timestamp + 1 days, 0, 0, 0, 3
        );
    }

    /// Kernel's ERC-1271 signature for the permission: no policy data (Kernel
    /// 3.3 passes none), then the session key's signature of Kernel's wrapped hash.
    function orderSignature(bytes32 hash, uint256 pk) internal view returns (bytes memory) {
        (, string memory name, string memory version, uint256 chainId, address verifying,,) =
            IEip712(account).eip712Domain();
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(name)),
                keccak256(bytes(version)),
                chainId,
                verifying
            )
        );
        bytes32 kernelWrapper = 0x1547321c374afde8a591d972a084b071c594c275e36724931ff96c25f2999c83;
        bytes32 wrapped = keccak256(abi.encodePacked(hex"1901", domain, keccak256(abi.encode(kernelWrapper, hash))));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, wrapped);
        return abi.encodePacked(bytes1(0x02), PERMISSION, bytes1(0xff), r, s, v);
    }

    function setUpLimitless(uint128 dailyUsdc) internal {
        vm.chainId(8453);
        vm.mockCall(
            address(table),
            abi.encodeCall(VenueTable.venue, (LIMITLESS)),
            abi.encode(VenueKind.LIMITLESS_EXCHANGE, address(0))
        );
        VenuePolicy.Grant memory g;
        g.venues = bit(VenueKind.WRAPPER) | bit(VenueKind.LIMITLESS_EXCHANGE);
        g.caps = new VenuePolicy.Cap[](1);
        g.caps[0] = VenuePolicy.Cap(BASE_USDC, dailyUsdc, 0);
        install(PERMISSION, g);
    }

    function registerCall(OrderChecker.LimitlessOrder memory o) internal view returns (Execution[] memory) {
        bytes[] memory list = new bytes[](1);
        list[0] = abi.encode(o);
        return calls1(address(policy), 0, abi.encodeCall(policy.registerOrders, (id, LIMITLESS, list)));
    }

    function register(OrderChecker.LimitlessOrder memory o) internal returns (bytes32 h) {
        assertTrue(send(registerCall(o), one(spend(BASE_USDC, o.makerAmount))), string(lastRevert));
        return limitlessHash(o);
    }

    function asExchange(bytes32 hash, bytes memory sig) internal returns (bytes4) {
        vm.prank(LIMITLESS);
        return IEip712(account).isValidSignature(hash, sig);
    }

    function expectOrderRefused(bytes32 h) internal {
        bytes memory sig = orderSignature(h, sessionPk);
        vm.expectRevert(abi.encodeWithSignature("PolicyFailed(uint256)", 0));
        asExchange(h, sig);
    }

    function test_LimitlessOrderRegisteredThenFilled() public {
        setUpLimitless(100e6);
        bytes32 h = register(limitlessOrder(50e6));
        assertEq(asExchange(h, orderSignature(h, sessionPk)), bytes4(0x1626ba7e));
        assertEq(policy.usedToday(id, account, policy.meterOf(1, BASE_USDC)), 50e6, "counted toward the daily cap");
    }

    function test_RevertWhen_OrderNotRegistered() public {
        setUpLimitless(100e6);
        assertTrue(send(new Execution[](0), noCharge()));
        expectOrderRefused(limitlessHash(limitlessOrder(50e6)));
    }

    function test_RevertWhen_OrdersOverTheDailyCap() public {
        setUpLimitless(100e6);
        register(limitlessOrder(60e6));
        OrderChecker.LimitlessOrder memory o = limitlessOrder(50e6);
        o.salt = 2;
        // The charge runs over the cap, so the whole operation fails and the
        // order is never registered.
        assertFalse(send(registerCall(o), one(spend(BASE_USDC, 50e6))));
        expectOrderRefused(limitlessHash(o));
    }

    function test_RevertWhen_OrderSells() public {
        setUpLimitless(100e6);
        OrderChecker.LimitlessOrder memory o = limitlessOrder(50e6);
        o.side = 1;
        refuse(registerCall(o), one(spend(BASE_USDC, 50e6)), abi.encodeWithSelector(OrderChecker.OrderRefused.selector, 3));
    }

    function test_RevertWhen_OrderForAnotherMaker() public {
        setUpLimitless(100e6);
        OrderChecker.LimitlessOrder memory o = limitlessOrder(50e6);
        o.maker = friend;
        refuse(registerCall(o), one(spend(BASE_USDC, 50e6)), abi.encodeWithSelector(OrderChecker.OrderRefused.selector, 2));
    }

    function test_RevertWhen_AnotherContractAsksAboutTheOrder() public {
        setUpLimitless(100e6);
        bytes32 h = register(limitlessOrder(50e6));
        bytes memory sig = orderSignature(h, sessionPk);
        vm.prank(friend);
        vm.expectRevert(abi.encodeWithSignature("PolicyFailed(uint256)", 0));
        IEip712(account).isValidSignature(h, sig);
    }

    function test_RevertWhen_OrderOlderThanItsMaxAge() public {
        setUpLimitless(100e6);
        bytes32 h = register(limitlessOrder(50e6));
        vm.warp(block.timestamp + 7 days + 1);
        expectOrderRefused(h);
    }

    function test_RevertWhen_OrderCancelled() public {
        setUpLimitless(100e6);
        bytes32 h = register(limitlessOrder(50e6));
        bytes32[] memory hashes = new bytes32[](1);
        hashes[0] = h;
        assertTrue(send(calls1(address(policy), 0, abi.encodeCall(policy.cancelOrders, (id, hashes))), noCharge()));
        expectOrderRefused(h);
    }

    function test_RevertWhen_OrderAfterTheSessionIsRevoked() public {
        setUpLimitless(100e6);
        bytes32 h = register(limitlessOrder(50e6));
        vm.prank(account);
        policy.onUninstall(abi.encodePacked(id));
        expectOrderRefused(h);
    }

    function test_PauseStopsFillsOfRegisteredOrders() public {
        setUpLimitless(100e6);
        bytes32 h = register(limitlessOrder(50e6));
        pause.setPaused(true);
        expectOrderRefused(h);
        pause.setPaused(false);
        assertEq(asExchange(h, orderSignature(h, sessionPk)), bytes4(0x1626ba7e), "fillable again");
    }

    function test_RevertWhen_OrderSignedByAnotherKey() public {
        setUpLimitless(100e6);
        bytes32 h = register(limitlessOrder(50e6));
        (, uint256 otherPk) = makeAddrAndKey("other key");
        assertTrue(asExchange(h, orderSignature(h, otherPk)) != bytes4(0x1626ba7e));
    }

    function test_RevertWhen_SessionApprovesTheExchange() public {
        setUpLimitless(100e6);
        // Only the passkey may set the order budget.
        Execution[] memory c = calls1(BASE_USDC, 0, abi.encodeCall(IVenueCalls.approve, (LIMITLESS, 100e6)));
        PackedUserOperation memory userOp = sessionOp(PERMISSION, sessionPk, op(PERMISSION, c, noCharge()));
        vm.expectRevert();
        submit(userOp);
    }

    function test_RevertWhen_SessionRegistersUnderAnotherPermission() public {
        setUpLimitless(100e6);
        bytes[] memory list = new bytes[](1);
        list[0] = abi.encode(limitlessOrder(50e6));
        Execution[] memory c =
            calls1(address(policy), 0, abi.encodeCall(policy.registerOrders, (bytes32(uint256(1)), LIMITLESS, list)));
        refuse(c, noCharge(), abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 0, LIMITLESS, bytes4(0)));
    }

    // --- Seaport bids the session key signs, filled for real on the fork

    address constant SEAPORT = 0x0000000000000068F116a894984e2DB1123eB395;

    function seaportBid(address nft, uint256 tokenId, uint256 price)
        internal
        view
        returns (OrderChecker.SeaportOrder memory o)
    {
        o.offerer = account;
        o.offer = new OrderChecker.OfferItem[](1);
        o.offer[0] = OrderChecker.OfferItem(1, WETH, 0, price, price);
        o.consideration = new OrderChecker.ConsiderationItem[](1);
        o.consideration[0] = OrderChecker.ConsiderationItem(2, nft, tokenId, 1, 1, account);
        o.startTime = block.timestamp;
        o.endTime = block.timestamp + 1 days;
        o.salt = 1;
        o.counter = ISeaport(SEAPORT).getCounter(account);
    }

    function setUpSeaport() internal returns (TestNft nft) {
        VenuePolicy.Grant memory g;
        g.venues = bit(VenueKind.WRAPPER) | bit(VenueKind.SEAPORT);
        g.caps = new VenuePolicy.Cap[](1);
        g.caps[0] = VenuePolicy.Cap(WETH, 1 ether, 0);
        install(PERMISSION, g);
        deal(WETH, account, 1 ether);
        // The order budget: only the passkey approves Seaport.
        assertTrue(sendAsPasskey(single(WETH, abi.encodeCall(IVenueCalls.approve, (SEAPORT, 0.5 ether)))));
        nft = new TestNft();
        nft.mint(friend, 42);
        vm.prank(friend);
        nft.setApprovalForAll(SEAPORT, true);
    }

    function registerSeaport(OrderChecker.SeaportOrder memory o) internal view returns (Execution[] memory) {
        bytes[] memory list = new bytes[](1);
        list[0] = abi.encode(o);
        return calls1(address(policy), 0, abi.encodeCall(policy.registerOrders, (id, SEAPORT, list)));
    }

    /// The seller accepts the bid with Seaport's fulfillOrder.
    function acceptBid(OrderChecker.SeaportOrder memory o) internal returns (bool ok) {
        bytes32 h = ISeaport(SEAPORT).getOrderHash(o);
        (, bytes32 domain,) = ISeaport(SEAPORT).information();
        ISeaport.Order memory order = ISeaport.Order(
            ISeaport.OrderParameters(
                o.offerer, o.zone, o.offer, o.consideration, o.orderType, o.startTime, o.endTime, o.zoneHash,
                o.salt, o.conduitKey, o.consideration.length
            ),
            orderSignature(keccak256(abi.encodePacked(hex"1901", domain, h)), sessionPk)
        );
        vm.prank(friend);
        try ISeaport(SEAPORT).fulfillOrder(order, bytes32(0)) returns (bool filled) {
            ok = filled;
        } catch {}
    }

    function test_SeaportBidSignedBySessionKeyIsFilled() public {
        TestNft nft = setUpSeaport();
        OrderChecker.SeaportOrder memory o = seaportBid(address(nft), 42, 0.3 ether);
        assertTrue(send(registerSeaport(o), one(spend(WETH, 0.3 ether))), string(lastRevert));
        assertTrue(acceptBid(o), "fill failed");
        assertEq(nft.ownerOf(42), account, "got the NFT");
        assertEq(IERC20(WETH).balanceOf(friend), 0.3 ether, "seller paid");
        assertEq(policy.usedToday(id, account, policy.meterOf(1, WETH)), 0.3 ether);
    }

    function test_RevertWhen_SeaportBidNotRegistered() public {
        TestNft nft = setUpSeaport();
        assertFalse(acceptBid(seaportBid(address(nft), 42, 0.3 ether)));
        assertEq(nft.ownerOf(42), friend);
    }

    function test_RevertWhen_SeaportBidAfterTheSessionIsRevoked() public {
        TestNft nft = setUpSeaport();
        OrderChecker.SeaportOrder memory o = seaportBid(address(nft), 42, 0.3 ether);
        assertTrue(send(registerSeaport(o), one(spend(WETH, 0.3 ether))));
        vm.prank(account);
        policy.onUninstall(abi.encodePacked(id));
        assertFalse(acceptBid(o));
    }

    function test_RevertWhen_SeaportBidAfterIncrementCounter() public {
        TestNft nft = setUpSeaport();
        OrderChecker.SeaportOrder memory o = seaportBid(address(nft), 42, 0.3 ether);
        assertTrue(send(registerSeaport(o), one(spend(WETH, 0.3 ether))));
        assertTrue(send(calls1(SEAPORT, 0, abi.encodeWithSelector(bytes4(0x5b34b966))), noCharge()), string(lastRevert));
        assertFalse(acceptBid(o));
    }

    function test_RevertWhen_SeaportListingSellsAnNft() public {
        TestNft nft = setUpSeaport();
        OrderChecker.SeaportOrder memory o = seaportBid(address(nft), 42, 0.3 ether);
        o.offer[0] = OrderChecker.OfferItem(2, address(nft), 7, 1, 1);
        refuse(registerSeaport(o), noCharge(), abi.encodeWithSelector(OrderChecker.OrderRefused.selector, 3));
    }

    function test_RevertWhen_SeaportNftGoesToSomeoneElse() public {
        TestNft nft = setUpSeaport();
        OrderChecker.SeaportOrder memory o = seaportBid(address(nft), 42, 0.3 ether);
        o.consideration[0].recipient = friend;
        refuse(registerSeaport(o), one(spend(WETH, 0.3 ether)), abi.encodeWithSelector(OrderChecker.OrderRefused.selector, 4));
    }

    function test_RevertWhen_SeaportBidForAnotherOfferer() public {
        TestNft nft = setUpSeaport();
        OrderChecker.SeaportOrder memory o = seaportBid(address(nft), 42, 0.3 ether);
        o.offerer = friend;
        refuse(registerSeaport(o), one(spend(WETH, 0.3 ether)), abi.encodeWithSelector(OrderChecker.OrderRefused.selector, 2));
    }

    function test_RevertWhen_SeaportBidOverTheDailyCap() public {
        TestNft nft = setUpSeaport();
        OrderChecker.SeaportOrder memory o = seaportBid(address(nft), 42, 1.1 ether);
        refuse(
            registerSeaport(o),
            one(spend(WETH, 1.1 ether)),
            abi.encodeWithSelector(VenuePolicy.OverCap.selector, policy.meterOf(1, WETH), 1.1 ether, 1 ether)
        );
    }

    function test_RevertWhen_SessionValidatesASeaportOrder() public {
        setUpSeaport();
        // validate() would make an order fillable without asking the account.
        Execution[] memory c = calls1(SEAPORT, 0, abi.encodeWithSelector(bytes4(0x88147732), new bytes(0)));
        refuse(c, noCharge(), abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 0, SEAPORT, bytes4(0x88147732)));
    }

    function test_RevertWhen_SessionApprovesSeaport() public {
        setUpSeaport();
        Execution[] memory c = calls1(WETH, 0, abi.encodeCall(IVenueCalls.approve, (SEAPORT, 1 ether)));
        PackedUserOperation memory userOp = sessionOp(PERMISSION, sessionPk, op(PERMISSION, c, noCharge()));
        vm.expectRevert();
        submit(userOp);
    }

}

/// Seaport 1.6 (seaport-types: ConsiderationStructs, SeaportInterface).
interface ISeaport {
    struct OrderParameters {
        address offerer;
        address zone;
        OrderChecker.OfferItem[] offer;
        OrderChecker.ConsiderationItem[] consideration;
        uint8 orderType;
        uint256 startTime;
        uint256 endTime;
        bytes32 zoneHash;
        uint256 salt;
        bytes32 conduitKey;
        uint256 totalOriginalConsiderationItems;
    }

    struct Order {
        OrderParameters parameters;
        bytes signature;
    }

    function fulfillOrder(Order calldata order, bytes32 fulfillerConduitKey) external payable returns (bool);
    function getOrderHash(OrderChecker.SeaportOrder calldata order) external view returns (bytes32);
    function getCounter(address offerer) external view returns (uint256);
    function information() external view returns (string memory, bytes32, address);
}

/// A bare ERC-721 for the seller's NFT.
contract TestNft {
    mapping(uint256 => address) public ownerOf;
    mapping(address => mapping(address => bool)) public isApprovedForAll;

    function mint(address to, uint256 tokenId) external {
        ownerOf[tokenId] = to;
    }

    function setApprovalForAll(address operator, bool approved) external {
        isApprovedForAll[msg.sender][operator] = approved;
    }

    function transferFrom(address from, address to, uint256 tokenId) external {
        require(ownerOf[tokenId] == from && (msg.sender == from || isApprovedForAll[from][msg.sender]), "not allowed");
        ownerOf[tokenId] = to;
    }
}

interface IEip712 {
    function eip712Domain()
        external
        view
        returns (bytes1, string memory, string memory, uint256, address, bytes32, uint256[] memory);
    function isValidSignature(bytes32 hash, bytes calldata sig) external view returns (bytes4);
}
