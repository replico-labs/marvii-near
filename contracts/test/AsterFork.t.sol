// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {MarviiPause} from "../src/MarviiPause.sol";
import {Execution} from "kernel/types/Structs.sol";
import {IEntryPoint} from "kernel/interfaces/IEntryPoint.sol";
import {PackedUserOperation} from "kernel/interfaces/PackedUserOperation.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {VenuePolicy, IVenueCalls} from "../src/VenuePolicy.sol";
import {MainnetVenueTable} from "../src/MainnetVenueTable.sol";
import {VenueKind} from "../src/VenueTable.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {UniswapChecker} from "../src/checkers/UniswapChecker.sol";
import {SwapChecker} from "../src/checkers/SwapChecker.sol";
import {PerpsChecker} from "../src/checkers/PerpsChecker.sol";
import {StakingChecker} from "../src/checkers/StakingChecker.sol";
import {NftChecker} from "../src/checkers/NftChecker.sol";
import {OrderChecker} from "../src/checkers/OrderChecker.sol";
import {KernelFork} from "./KernelFork.sol";

/// Aster deposits on a BNB Chain fork, into the real AstherusVault: a
/// session key may deposit only for a recipient the grant lists (the user's
/// Aster account), never for the smart account itself.
contract AsterForkTest is KernelFork {
    bytes4 constant PERMISSION = 0x7e4e0002;
    bytes32 constant ID = bytes32(PERMISSION);
    uint32 constant WINDOW = 90 days;

    address constant VAULT = 0x128463A60784c4D3f46c23Af3f65Ed859Ba87974;
    address constant USDT = 0x55d398326f99059fF775485246999027B3197955;
    address constant ASTER_NATIVE = 0xfdAE1bA7C826aBDc4c99903c8056f82a1A04a615;

    event Deposit(address indexed account, address indexed currency, bool isNative, uint256 amount, uint256 broker);

    VenuePolicy policy;
    uint256 sessionPk;
    address asterAccount = makeAddr("the user's Aster account");

    function setUp() public {
        setUpKernelOn(vm.envOr("BNB_RPC_URL", string("https://bsc-rpc.publicnode.com")), vm.envOr("BNB_FORK_BLOCK", uint256(0)));
        MainnetVenueTable table = new MainnetVenueTable(
            address(new UniswapChecker()),
            address(new SwapChecker()),
            address(new LendingChecker()),
            address(new PerpsChecker()),
            address(new StakingChecker()),
            address(new NftChecker()),
            address(new OrderChecker())
        );
        policy = new VenuePolicy(table, address(new MarviiPause(address(this))));
        address sessionKey;
        (sessionKey, sessionPk) = makeAddrAndKey("session key");
        VenuePolicy.Grant memory g;
        g.venues = uint256(1) << VenueKind.ASTER_VAULT;
        g.caps = new VenuePolicy.Cap[](2);
        g.caps[0] = VenuePolicy.Cap(address(0), 2 ether, 0);
        g.caps[1] = VenuePolicy.Cap(USDT, 500e18, 0);
        g.recipients = new address[](1);
        g.recipients[0] = asterAccount;
        installPermission(PERMISSION, address(policy), abi.encodePacked(WINDOW, abi.encode(g)), sessionKey);
        deal(USDT, account, 1_000e18);
    }

    function charge(address token, uint256 amount) internal view returns (Execution memory) {
        bytes32[] memory meters = new bytes32[](1);
        meters[0] = policy.meterOf(policy.SPEND(), token);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        return Execution(address(policy), 0, abi.encodeCall(policy.charge, (ID, meters, amounts)));
    }

    function nativeDeposit(address forAddress, uint256 amount) internal view returns (Execution[] memory c) {
        c = new Execution[](3);
        c[0] = Execution(
            VAULT, amount, abi.encodeWithSignature("depositFor(address,address,uint256,uint256)", ASTER_NATIVE, forAddress, amount, uint256(0))
        );
        c[1] = charge(address(0), amount);
        c[2] = Execution(address(policy), 0, abi.encodeCall(policy.touch, (ID)));
    }

    function usdtDeposit(address forAddress, uint256 amount) internal view returns (Execution[] memory c) {
        c = new Execution[](4);
        c[0] = Execution(USDT, 0, abi.encodeCall(IVenueCalls.approve, (VAULT, amount)));
        c[1] = Execution(
            VAULT, 0, abi.encodeWithSignature("depositFor(address,address,uint256,uint256)", USDT, forAddress, amount, uint256(0))
        );
        c[2] = charge(USDT, amount);
        c[3] = Execution(address(policy), 0, abi.encodeCall(policy.touch, (ID)));
    }

    function refuse(Execution[] memory c, bytes memory policyError) internal {
        PackedUserOperation memory userOp = sessionOp(PERMISSION, sessionPk, batch(c));
        vm.expectRevert(abi.encodeWithSelector(IEntryPoint.FailedOpWithRevert.selector, 0, "AA23 reverted", policyError));
        submit(userOp);
    }

    function test_SessionDepositsBnbForTheUsersAsterAccount() public {
        uint256 before = VAULT.balance;
        vm.expectEmit(true, true, false, true, VAULT);
        emit Deposit(asterAccount, ASTER_NATIVE, true, 1 ether, 0);
        assertTrue(handle(sessionOp(PERMISSION, sessionPk, batch(nativeDeposit(asterAccount, 1 ether)))), string(lastRevert));
        assertEq(VAULT.balance - before, 1 ether);
        assertEq(policy.usedToday(ID, account, policy.meterOf(policy.SPEND(), address(0))), 1 ether);
    }

    function test_SessionDepositsUsdtForTheUsersAsterAccount() public {
        uint256 before = IERC20(USDT).balanceOf(VAULT);
        vm.expectEmit(true, true, false, true, VAULT);
        emit Deposit(asterAccount, USDT, false, 100e18, 0);
        assertTrue(handle(sessionOp(PERMISSION, sessionPk, batch(usdtDeposit(asterAccount, 100e18)))), string(lastRevert));
        assertEq(IERC20(USDT).balanceOf(VAULT) - before, 100e18);
        assertEq(IERC20(USDT).allowance(account, VAULT), 0);
    }

    function test_RevertWhen_DepositForSomeoneNotListed() public {
        address stranger = makeAddr("stranger");
        refuse(nativeDeposit(stranger, 1 ether), abi.encodeWithSelector(VenuePolicy.RecipientNotGranted.selector, 0, stranger));
        refuse(usdtDeposit(stranger, 1e18), abi.encodeWithSelector(VenuePolicy.RecipientNotGranted.selector, 1, stranger));
    }

    function test_RevertWhen_DepositCreditsTheSmartAccount() public {
        // Aster would credit the smart account, whose withdrawals need
        // signatures Aster may not accept (ERC-1271 unverified).
        refuse(nativeDeposit(account, 1 ether), abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 0));
    }

    function test_RevertWhen_DepositOverTheDailyCap() public {
        refuse(nativeDeposit(asterAccount, 3 ether), abi.encodeWithSelector(VenuePolicy.OverCap.selector, policy.meterOf(policy.SPEND(), address(0)), 3 ether, 2 ether));
    }
}
