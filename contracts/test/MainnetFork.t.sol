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

/// The mainnet policy on a Base mainnet fork: a session key swaps WETH for
/// USDC through the Universal Router, the same way as on Base Sepolia.
contract MainnetForkTest is KernelFork {
    bytes4 constant PERMISSION = 0x7e4e0001;
    bytes32 constant ID = bytes32(PERMISSION);
    uint32 constant WINDOW = 90 days;
    /// The latest block, unless BASE_FORK_BLOCK pins one (that needs an
    /// archive node in BASE_RPC_URL).

    // Base, from MainnetVenueTable
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant UNIVERSAL_ROUTER = 0x6fF5693b99212Da76ad316178A184AB56D299b43;
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    VenuePolicy policy;
    uint256 sessionPk;

    function setUp() public {
        setUpKernelOn(
            vm.envOr("BASE_RPC_URL", string("https://base-rpc.publicnode.com")), vm.envOr("BASE_FORK_BLOCK", uint256(0))
        );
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
        g.venues = (uint256(1) << VenueKind.WRAPPER) | (uint256(1) << VenueKind.UNIVERSAL_ROUTER);
        g.caps = new VenuePolicy.Cap[](2);
        g.caps[0] = VenuePolicy.Cap(WETH, 1 ether, 0);
        g.caps[1] = VenuePolicy.Cap(USDC, 500e6, 0);
        installPermission(PERMISSION, address(policy), abi.encodePacked(WINDOW, abi.encode(g)), sessionKey);
    }

    function swapCalls(address recipient, uint256 amount) internal view returns (Execution[] memory c) {
        bytes[] memory inputs = new bytes[](1);
        // V3_SWAP_EXACT_IN through the WETH/USDC 0.05% pool, paid by the account
        inputs[0] = abi.encode(recipient, amount, uint256(1), abi.encodePacked(WETH, uint24(500), USDC), true);
        bytes32[] memory meters = new bytes32[](1);
        meters[0] = policy.meterOf(policy.SPEND(), WETH);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        c = new Execution[](6);
        c[0] = Execution(WETH, amount, abi.encodeCall(IVenueCalls.deposit, ()));
        c[1] = Execution(WETH, 0, abi.encodeCall(IVenueCalls.approve, (PERMIT2, amount)));
        c[2] = Execution(
            PERMIT2,
            0,
            abi.encodeWithSignature(
                "approve(address,address,uint160,uint48)", WETH, UNIVERSAL_ROUTER, uint160(amount), uint48(0)
            )
        );
        c[3] = Execution(
            UNIVERSAL_ROUTER,
            0,
            abi.encodeWithSignature("execute(bytes,bytes[],uint256)", hex"00", inputs, block.timestamp + 60)
        );
        c[4] = Execution(address(policy), 0, abi.encodeCall(policy.charge, (ID, meters, amounts)));
        c[5] = Execution(address(policy), 0, abi.encodeCall(policy.touch, (ID)));
    }

    function test_SessionSwapsOnBaseMainnet() public {
        assertTrue(
            handle(sessionOp(PERMISSION, sessionPk, batch(swapCalls(address(1), 0.1 ether)))), string(lastRevert)
        );
        assertGt(IERC20(USDC).balanceOf(account), 0, "got USDC");
        assertEq(policy.usedToday(ID, account, policy.meterOf(policy.SPEND(), WETH)), 0.1 ether);
    }

    function refuse(Execution[] memory c, bytes memory policyError) internal {
        PackedUserOperation memory userOp = sessionOp(PERMISSION, sessionPk, batch(c));
        vm.expectRevert(
            abi.encodeWithSelector(IEntryPoint.FailedOpWithRevert.selector, 0, "AA23 reverted", policyError)
        );
        submit(userOp);
    }

    function test_RevertWhen_SwapPaysSomeoneElse() public {
        refuse(swapCalls(makeAddr("thief"), 0.1 ether), abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 3));
    }

    function test_RevertWhen_TestnetVenueOnMainnet() public {
        // Base Sepolia's Universal Router isn't a venue on Base.
        address testnetRouter = 0x492E6456D9528771018DeB9E87ef7750EF184104;
        Execution[] memory c = swapCalls(address(1), 0.1 ether);
        c[3].target = testnetRouter;
        c[2] = Execution(
            PERMIT2,
            0,
            abi.encodeWithSignature(
                "approve(address,address,uint160,uint48)", WETH, testnetRouter, uint160(0.1 ether), uint48(0)
            )
        );
        // Permit2 may approve only a listed router.
        refuse(c, abi.encodeWithSelector(VenuePolicy.NotListed.selector, 2, testnetRouter));
    }
}
