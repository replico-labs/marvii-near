// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {MarviiPause} from "../src/MarviiPause.sol";
import {IEntryPoint} from "kernel/interfaces/IEntryPoint.sol";
import {PackedUserOperation} from "kernel/interfaces/PackedUserOperation.sol";
import {Execution} from "kernel/types/Structs.sol";
import {VenuePolicy, IVenueCalls, IGmxCalls} from "../src/VenuePolicy.sol";
import {VenueTable, VenueKind} from "../src/VenueTable.sol";
import {KernelFork} from "./KernelFork.sol";

interface IERC20Balance {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

/// GMX V2 on an Arbitrum Sepolia fork: the real ExchangeRouter, Router,
/// OrderVault and markets, with a real Kernel account.
contract VenuePolicyGmxTest is KernelFork {
    bytes4 constant PERMISSION = 0x7e4e0002;
    uint32 constant WINDOW = 90 days;
    uint256 constant ARB_SEPOLIA_BLOCK = 340_025_000;

    // From VenueTable (gmx-io/sdk 3.4.1, checked on-chain)
    address constant EXCHANGE_ROUTER = 0x3Fb6d5429612588510341eA60AacC282dB264295;
    address constant GMX_ROUTER = 0x72F13a44C8ba16a678CAD549F17bc9e06d2B8bD2;
    address constant ORDER_VAULT = 0x1b8AC606de71686fd2a1AEDEcb6E0EFba28909a2;
    address constant ETH_MARKET = 0xb6fC4C9eB02C35A134044526C62bb15014Ac0Bcc;
    address constant USDC = 0x3253a335E7bFfB4790Aa4C25C4250d206E9b9773; // USDC.SG
    address constant WETH = 0x980B62Da83eFf3D4576C647993b0c1D7faf17c73;

    uint256 constant USD = 1e30; // GMX's USD
    uint256 constant FEE = 0.01 ether;

    VenuePolicy policy;
    address sessionKey;
    uint256 sessionPk;
    bytes32 id = bytes32(PERMISSION);

    function setUp() public {
        string memory rpc = vm.envOr("ARBITRUM_SEPOLIA_RPC_URL", string("https://sepolia-rollup.arbitrum.io/rpc"));
        setUpKernelOn(rpc, ARB_SEPOLIA_BLOCK);
        policy = new VenuePolicy(
            new VenueTable(address(0), address(0), address(0), address(0), address(0), address(0), address(0)),
            address(new MarviiPause(address(this)))
        );
        (sessionKey, sessionPk) = makeAddrAndKey("session key");
        deal(USDC, account, 10_000e6);

        VenuePolicy.Grant memory g;
        g.venues = uint256(1) << VenueKind.GMX_EXCHANGE_ROUTER;
        g.caps = new VenuePolicy.Cap[](3);
        g.caps[0] = VenuePolicy.Cap(USDC, 1_000e6, 0);
        g.caps[1] = VenuePolicy.Cap(address(0), 0.1 ether, 0);
        g.caps[2] = VenuePolicy.Cap(WETH, 1 ether, 0);
        // $2,000 per order, $3,000 a day, 5x.
        g.perps = VenuePolicy.Perps(2_000 * USD, 3_000 * USD, 50_000);
        installPermission(PERMISSION, address(policy), abi.encodePacked(WINDOW, abi.encode(g)), sessionKey);
    }

    // --- Building operations

    struct Charge {
        bytes32 meter;
        uint256 amount;
    }

    function op(Execution[] memory calls, Charge[] memory charges) internal view returns (bytes memory) {
        Execution[] memory all = new Execution[](calls.length + 2);
        for (uint256 i; i < calls.length; ++i) {
            all[i] = calls[i];
        }
        bytes32[] memory meters = new bytes32[](charges.length);
        uint256[] memory amounts = new uint256[](charges.length);
        for (uint256 i; i < charges.length; ++i) {
            meters[i] = charges[i].meter;
            amounts[i] = charges[i].amount;
        }
        all[calls.length] = Execution(address(policy), 0, abi.encodeCall(policy.charge, (id, meters, amounts)));
        all[calls.length + 1] = Execution(address(policy), 0, abi.encodeCall(policy.touch, (id)));
        return batch(all);
    }

    /// A session operation with room for GMX's createOrder (well over the
    /// harness's 3M call gas).
    function gmxOp(bytes memory callData) internal view returns (PackedUserOperation memory userOp) {
        userOp = baseOp(entryPoint.getNonce(account, permissionNonceKey(PERMISSION)), callData);
        userOp.accountGasLimits = bytes32((uint256(3_000_000) << 128) | 15_000_000);
        sponsor(userOp);
        signSession(userOp, sessionPk);
    }

    function send(Execution[] memory calls, Charge[] memory charges) internal returns (bool) {
        return handle(gmxOp(op(calls, charges)));
    }

    function refuse(Execution[] memory calls, Charge[] memory charges, bytes memory err) internal {
        PackedUserOperation memory userOp = sessionOp(PERMISSION, sessionPk, op(calls, charges));
        vm.expectRevert(abi.encodeWithSelector(IEntryPoint.FailedOpWithRevert.selector, 0, "AA23 reverted", err));
        submit(userOp);
    }

    function order(uint8 orderType, uint256 sizeUsd, uint256 collateralOut)
        internal
        view
        returns (IGmxCalls.CreateOrderParams memory p)
    {
        p.addresses.receiver = account;
        p.addresses.cancellationReceiver = account;
        p.addresses.market = ETH_MARKET;
        p.addresses.initialCollateralToken = USDC;
        p.numbers.sizeDeltaUsd = sizeUsd;
        p.numbers.initialCollateralDeltaAmount = collateralOut;
        p.numbers.acceptablePrice = orderType == 2 ? type(uint256).max : 0;
        p.numbers.executionFee = FEE;
        p.orderType = orderType;
        p.isLong = true;
    }

    function createOrder(IGmxCalls.CreateOrderParams memory p) internal pure returns (Execution memory) {
        return Execution(EXCHANGE_ROUTER, 0, abi.encodeCall(IGmxCalls.createOrder, (p)));
    }

    /// approve the Router, send collateral and the fee to the OrderVault, create the order.
    function increaseCalls(uint256 collateral, IGmxCalls.CreateOrderParams memory p)
        internal
        pure
        returns (Execution[] memory c)
    {
        c = new Execution[](4);
        c[0] = Execution(USDC, 0, abi.encodeCall(IVenueCalls.approve, (GMX_ROUTER, collateral)));
        c[1] = Execution(EXCHANGE_ROUTER, 0, abi.encodeCall(IGmxCalls.sendTokens, (USDC, ORDER_VAULT, collateral)));
        c[2] = Execution(EXCHANGE_ROUTER, FEE, abi.encodeCall(IGmxCalls.sendWnt, (ORDER_VAULT, FEE)));
        c[3] = createOrder(p);
    }

    function increaseCharges(uint256 collateral, uint256 sizeUsd) internal view returns (Charge[] memory ch) {
        ch = new Charge[](3);
        ch[0] = Charge(policy.meterOf(policy.SPEND(), USDC), collateral);
        ch[1] = Charge(policy.meterOf(policy.SPEND(), address(0)), FEE);
        ch[2] = Charge(policy.meterOf(policy.PERP_SIZE(), address(0)), sizeUsd);
    }

    // --- Selectors match GMX's ABI (gmx-io/sdk 3.4.1)

    function test_SelectorsMatchGmx() public pure {
        assertEq(IGmxCalls.createOrder.selector, bytes4(0xf59c48eb));
        assertEq(IGmxCalls.sendWnt.selector, bytes4(0x7d39aaf1));
        assertEq(IGmxCalls.sendTokens.selector, bytes4(0xe6d66ac8));
        assertEq(IGmxCalls.cancelOrder.selector, bytes4(0x7489ec23));
        assertEq(IGmxCalls.claimFundingFees.selector, bytes4(0xc41b1ab3));
        assertEq(IGmxCalls.claimCollateral.selector, bytes4(0xe9249b57));
    }

    // --- What the session may do

    function test_OpenLongWithinSizeAndLeverage() public {
        // $400 collateral, $2,000 size: exactly 5x and the per-order cap.
        uint256 vaultBefore = IERC20Balance(USDC).balanceOf(ORDER_VAULT);
        assertTrue(
            send(increaseCalls(400e6, order(2, 2_000 * USD, 0)), increaseCharges(400e6, 2_000 * USD)),
            string(lastRevert)
        );
        assertEq(IERC20Balance(USDC).balanceOf(ORDER_VAULT), vaultBefore + 400e6, "collateral in the vault");
        assertEq(IERC20Balance(USDC).allowance(account, GMX_ROUTER), 0, "approval fully used");
        assertEq(policy.usedToday(id, account, policy.meterOf(3, address(0))), 2_000 * USD);
    }

    function test_DecreaseThatClosesEnoughSize() public {
        // Take $100 out while closing $500 of size: 5x of what leaves.
        Execution[] memory c = new Execution[](2);
        c[0] = Execution(EXCHANGE_ROUTER, FEE, abi.encodeCall(IGmxCalls.sendWnt, (ORDER_VAULT, FEE)));
        c[1] = createOrder(order(4, 500 * USD, 100e6));
        Charge[] memory ch = new Charge[](1);
        ch[0] = Charge(policy.meterOf(policy.SPEND(), address(0)), FEE);
        // GMX itself refuses a decrease with no position; the policy lets it through.
        PackedUserOperation memory userOp = sessionOp(PERMISSION, sessionPk, op(c, ch));
        handle(userOp);
    }

    // --- Size and leverage

    function test_RevertWhen_OverLeverage() public {
        // $300 collateral for $2,000 is 6.7x.
        refuse(
            increaseCalls(300e6, order(2, 2_000 * USD, 0)),
            increaseCharges(300e6, 2_000 * USD),
            abi.encodeWithSelector(VenuePolicy.OverLeverage.selector, 3)
        );
    }

    function test_RevertWhen_OrderOverSizeCap() public {
        bytes32 m = policy.meterOf(3, address(0));
        refuse(
            increaseCalls(1_000e6, order(2, 2_001 * USD, 0)),
            increaseCharges(1_000e6, 2_001 * USD),
            abi.encodeWithSelector(VenuePolicy.OverCap.selector, m, 2_001 * USD, 2_000 * USD)
        );
    }

    function test_DailySizeCap() public {
        assertTrue(send(increaseCalls(400e6, order(2, 2_000 * USD, 0)), increaseCharges(400e6, 2_000 * USD)));
        // $1,001 more passes the per-order checks but not the $3,000 day.
        assertFalse(send(increaseCalls(400e6, order(2, 1_001 * USD, 0)), increaseCharges(400e6, 1_001 * USD)));
        assertEq(policy.usedToday(id, account, policy.meterOf(3, address(0))), 2_000 * USD);
    }

    function test_RevertWhen_DecreaseTakesTooMuchCollateral() public {
        Execution[] memory c = new Execution[](2);
        c[0] = Execution(EXCHANGE_ROUTER, FEE, abi.encodeCall(IGmxCalls.sendWnt, (ORDER_VAULT, FEE)));
        c[1] = createOrder(order(4, 400 * USD, 100e6)); // closes 4x of what it takes
        Charge[] memory ch = new Charge[](1);
        ch[0] = Charge(policy.meterOf(policy.SPEND(), address(0)), FEE);
        refuse(c, ch, abi.encodeWithSelector(VenuePolicy.OverLeverage.selector, 1));
    }

    function test_RevertWhen_CollateralIsNotAStablecoin() public {
        Execution[] memory c = increaseCalls(400e6, order(2, 2_000 * USD, 0));
        c[0] = Execution(WETH, 0, abi.encodeCall(IVenueCalls.approve, (GMX_ROUTER, 0.1 ether)));
        c[1] = Execution(EXCHANGE_ROUTER, 0, abi.encodeCall(IGmxCalls.sendTokens, (WETH, ORDER_VAULT, 0.1 ether)));
        refuse(
            c,
            increaseCharges(400e6, 2_000 * USD),
            abi.encodeWithSelector(VenuePolicy.CollateralNotStable.selector, 1, WETH)
        );
    }

    // --- Where the money goes

    function test_RevertWhen_OrderPaysSomeoneElse() public {
        IGmxCalls.CreateOrderParams memory p = order(2, 2_000 * USD, 0);
        p.addresses.receiver = makeAddr("stranger");
        refuse(
            increaseCalls(400e6, p),
            increaseCharges(400e6, 2_000 * USD),
            abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 3)
        );
    }

    function test_RevertWhen_CancellationRefundsSomeoneElse() public {
        IGmxCalls.CreateOrderParams memory p = order(2, 2_000 * USD, 0);
        p.addresses.cancellationReceiver = makeAddr("stranger");
        refuse(
            increaseCalls(400e6, p),
            increaseCharges(400e6, 2_000 * USD),
            abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 3)
        );
    }

    function test_RevertWhen_OrderHasCallback() public {
        IGmxCalls.CreateOrderParams memory p = order(2, 2_000 * USD, 0);
        p.addresses.callbackContract = makeAddr("callback");
        refuse(
            increaseCalls(400e6, p),
            increaseCharges(400e6, 2_000 * USD),
            abi.encodeWithSelector(VenuePolicy.OrderNotAllowed.selector, 3)
        );
    }

    function test_RevertWhen_OrderOnUnlistedMarket() public {
        IGmxCalls.CreateOrderParams memory p = order(2, 2_000 * USD, 0);
        p.addresses.market = 0xAde9D177B9E060D2064ee9F798125e6539fDaA1c; // CRV/USD, not in the table
        refuse(
            increaseCalls(400e6, p),
            increaseCharges(400e6, 2_000 * USD),
            abi.encodeWithSelector(VenuePolicy.OrderNotAllowed.selector, 3)
        );
    }

    function test_RevertWhen_SwapOrder() public {
        refuse(
            increaseCalls(400e6, order(0, 0, 0)),
            increaseCharges(400e6, 0),
            abi.encodeWithSelector(VenuePolicy.OrderNotAllowed.selector, 3)
        );
    }

    function test_RevertWhen_TokensSentWithoutAnOrder() public {
        Execution[] memory c = new Execution[](2);
        c[0] = Execution(USDC, 0, abi.encodeCall(IVenueCalls.approve, (GMX_ROUTER, 100e6)));
        c[1] = Execution(EXCHANGE_ROUTER, 0, abi.encodeCall(IGmxCalls.sendTokens, (USDC, ORDER_VAULT, 100e6)));
        Charge[] memory ch = new Charge[](1);
        ch[0] = Charge(policy.meterOf(policy.SPEND(), USDC), 100e6);
        refuse(c, ch, abi.encodeWithSelector(VenuePolicy.SendWithoutOrder.selector));
    }

    function test_RevertWhen_TokensSentToAnotherReceiver() public {
        address stranger = makeAddr("stranger");
        Execution[] memory c = increaseCalls(400e6, order(2, 2_000 * USD, 0));
        c[1] = Execution(EXCHANGE_ROUTER, 0, abi.encodeCall(IGmxCalls.sendTokens, (USDC, stranger, 400e6)));
        refuse(c, increaseCharges(400e6, 2_000 * USD), abi.encodeWithSelector(VenuePolicy.WrongRecipient.selector, 1));
    }

    function test_RevertWhen_UpdateOrder() public {
        // v2.2.1's updateOrder(bytes32,uint256,uint256,uint256,uint256,uint256,uint8,bool)
        bytes memory d = abi.encodeWithSelector(bytes4(0xe7ce88c3), bytes32(0), 1e40, 0, 0, 0, 0, uint8(0), false);
        Execution[] memory c = new Execution[](1);
        c[0] = Execution(EXCHANGE_ROUTER, 0, d);
        refuse(
            c,
            new Charge[](0),
            abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 0, EXCHANGE_ROUTER, bytes4(d))
        );
    }

    function test_RevertWhen_Multicall() public {
        bytes[] memory inner = new bytes[](0);
        bytes memory d = abi.encodeWithSignature("multicall(bytes[])", inner);
        Execution[] memory c = new Execution[](1);
        c[0] = Execution(EXCHANGE_ROUTER, 0, d);
        refuse(
            c,
            new Charge[](0),
            abi.encodeWithSelector(VenuePolicy.CallNotAllowed.selector, 0, EXCHANGE_ROUTER, bytes4(d))
        );
    }

    function test_RevertWhen_CallsTheRouterDirectly() public {
        // pluginTransfer(address,address,address,uint256) moves tokens for plugins only; never a session target.
        bytes memory d = abi.encodeWithSignature(
            "pluginTransfer(address,address,address,uint256)", USDC, account, makeAddr("stranger"), 1
        );
        Execution[] memory c = new Execution[](1);
        c[0] = Execution(GMX_ROUTER, 0, d);
        refuse(c, new Charge[](0), abi.encodeWithSelector(VenuePolicy.VenueNotGranted.selector, 0, GMX_ROUTER));
    }
}
