// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {StakingChecker} from "../../src/checkers/StakingChecker.sol";
import {IVenueChecker} from "../../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../../src/VenueTable.sol";

contract StakingCheckerTest is Test {
    StakingChecker checker = new StakingChecker();
    address account = makeAddr("account");
    address friend = makeAddr("friend");
    IVenueChecker.Perps noPerps;

    address constant STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;
    address constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    address constant QUEUE = 0x889edC2eDab5f40e902b864aD4d7AdE8E412F9B1;
    address constant POOL = 0x308861A430be4cce5502d0A12724771Fc6DaF216;
    address constant EETH = 0x35fA164735182de50811E8e2E824cFb9B6118ac2;
    address constant STADER = 0xcf5EA1b38380f6aF39068375516Daf40Ed70D299;
    address constant RETH = 0xae78736Cd615f374D3085123A210448E74Fc6393;

    function setUp() public {
        vm.chainId(1);
    }

    function call(address target, uint8 kind, uint256 value, bytes memory data)
        external
        view
        returns (IVenueChecker.Effects memory)
    {
        return checker.check(0, account, target, kind, value, data, noPerps);
    }

    function test_LidoSubmit() public view {
        IVenueChecker.Effects memory e =
            this.call(STETH, VenueKind.LIDO_STETH, 1 ether, abi.encodeWithSelector(0xa1903eab, friend));
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 1 ether);
        assertEq(e.tokens[1], STETH);
    }

    function test_LidoWrapPullsStEth() public view {
        IVenueChecker.Effects memory e =
            this.call(WSTETH, VenueKind.LIDO_WSTETH, 0, abi.encodeWithSelector(0xea598cb0, uint256(2 ether)));
        assertEq(e.pulls[0].spender, WSTETH);
        assertEq(e.pulls[0].token, STETH);
        assertEq(e.pulls[0].amount, 2 ether);
    }

    function test_LidoRequestWithdrawalsSumsAmounts() public view {
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1 ether;
        amounts[1] = 2 ether;
        IVenueChecker.Effects memory e =
            this.call(QUEUE, VenueKind.LIDO_QUEUE, 0, abi.encodeWithSelector(0xd6681042, amounts, account));
        assertEq(e.pulls[0].spender, QUEUE);
        assertEq(e.pulls[0].amount, 3 ether);
    }

    function test_RevertWhen_LidoRequestForSomeoneElse() public {
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1 ether;
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(QUEUE, VenueKind.LIDO_QUEUE, 0, abi.encodeWithSelector(0xd6681042, amounts, friend));
    }

    function test_LidoOnSepolia() public {
        vm.chainId(11155111);
        this.call(0x3e3FE7dBc6B4C189E7128855dD526361c49b40Af, VenueKind.LIDO_STETH, 1, abi.encodeWithSelector(0xa1903eab, address(0)));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, STETH, bytes4(0xa1903eab)));
        this.call(STETH, VenueKind.LIDO_STETH, 1, abi.encodeWithSelector(0xa1903eab, address(0)));
    }

    function test_RevertWhen_LidoStEthTransfer() public {
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, STETH, bytes4(0xa9059cbb)));
        this.call(STETH, VenueKind.LIDO_STETH, 0, abi.encodeWithSelector(0xa9059cbb, friend, uint256(1)));
    }

    function test_EtherfiDepositAndWithdraw() public view {
        this.call(POOL, VenueKind.ETHERFI_POOL, 1 ether, abi.encodeWithSelector(0xd0e30db0));
        IVenueChecker.Effects memory e =
            this.call(POOL, VenueKind.ETHERFI_POOL, 0, abi.encodeWithSelector(0x397a1b28, account, uint256(1 ether)));
        assertEq(e.pulls[0].spender, POOL);
        assertEq(e.pulls[0].token, EETH);
    }

    function test_RevertWhen_EtherfiWithdrawToSomeoneElse() public {
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(POOL, VenueKind.ETHERFI_POOL, 0, abi.encodeWithSelector(0x397a1b28, friend, uint256(1 ether)));
    }

    function test_RevertWhen_EtherfiMembershipDeposit() public {
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, POOL, bytes4(0xf9609f08)));
        this.call(POOL, VenueKind.ETHERFI_POOL, 1 ether, abi.encodeWithSelector(0xf9609f08, account, address(0)));
    }

    function test_StaderDepositToAccountOnly() public {
        this.call(STADER, VenueKind.STADER, 1 ether, abi.encodeWithSelector(0xf340fa01, account));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(STADER, VenueKind.STADER, 1 ether, abi.encodeWithSelector(0xf340fa01, friend));
    }

    function test_RethBurnIsMetered() public view {
        IVenueChecker.Effects memory e =
            this.call(RETH, VenueKind.RETH, 0, abi.encodeWithSelector(0x42966c68, uint256(5 ether)));
        assertEq(e.meters[0].token, RETH);
        assertEq(e.meters[0].amount, 5 ether);
    }

    function test_RevertWhen_StakingOffItsChain() public {
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, RETH));
        this.call(RETH, VenueKind.RETH, 0, abi.encodeWithSelector(0x42966c68, uint256(1)));
    }

    // --- Lista, sAVAX, Kintsu

    address constant LISTA = 0x1adB950d8bB3dA4bE104211D5AB038628e477fE6;
    address constant SLISBNB = 0xB0b84D294e0C75A6abe60171b70edEb2EFd14A1B;
    address constant SAVAX = 0x2b2C81e08f1Af8835a78Bb2A90AE924ACE0eA4bE;
    address constant SMON = 0xA3227C5969757783154C60bF0bC1944180ed81B9;

    function test_ListaDepositAndWithdraw() public {
        vm.chainId(56);
        IVenueChecker.Effects memory e = this.call(LISTA, VenueKind.LISTA, 1 ether, abi.encodeWithSelector(0xd0e30db0));
        assertEq(e.meters[0].amount, 1 ether);
        assertEq(e.tokens[1], SLISBNB);
        e = this.call(LISTA, VenueKind.LISTA, 0, abi.encodeWithSelector(0x745400c9, 5 ether));
        assertEq(e.pulls[0].spender, LISTA);
        assertEq(e.pulls[0].token, SLISBNB);
        assertEq(e.pulls[0].amount, 5 ether);
        e = this.call(LISTA, VenueKind.LISTA, 0, abi.encodeWithSelector(0xb13acedd, 0));
        assertEq(e.meters.length, 0);
    }

    function test_RevertWhen_ListaValueOnWithdraw() public {
        vm.chainId(56);
        bytes memory d = abi.encodeWithSelector(0x745400c9, 5 ether);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, LISTA, bytes4(d)));
        this.call(LISTA, VenueKind.LISTA, 1, d);
    }

    function test_SavaxSubmitUnlockRedeem() public {
        vm.chainId(43114);
        IVenueChecker.Effects memory e = this.call(SAVAX, VenueKind.SAVAX, 2 ether, abi.encodeWithSelector(0x5bcb2fc6));
        assertEq(e.meters[0].amount, 2 ether);
        e = this.call(SAVAX, VenueKind.SAVAX, 0, abi.encodeWithSelector(0xc9d2ff9d, 3 ether));
        assertEq(e.meters[0].token, SAVAX);
        assertEq(e.meters[0].amount, 3 ether);
        assertEq(e.pulls.length, 0);
        this.call(SAVAX, VenueKind.SAVAX, 0, abi.encodeWithSelector(0xdb006a75, 0));
        this.call(SAVAX, VenueKind.SAVAX, 0, abi.encodeWithSelector(0xbe040fb0));
    }

    function test_RevertWhen_SavaxOtherCall() public {
        vm.chainId(43114);
        bytes memory d = abi.encodeWithSignature("transferOwnership(address)", friend);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, SAVAX, bytes4(d)));
        this.call(SAVAX, VenueKind.SAVAX, 0, d);
    }

    function test_KintsuDepositUnlockRedeem() public {
        vm.chainId(143);
        IVenueChecker.Effects memory e =
            this.call(SMON, VenueKind.KINTSU, 10 ether, abi.encodeWithSelector(0x1c3477dd, uint96(1), account));
        assertEq(e.meters[0].amount, 10 ether);
        assertEq(e.tokens[1], SMON);
        e = this.call(SMON, VenueKind.KINTSU, 0, abi.encodeWithSelector(0x24f67e18, uint96(4 ether), uint96(1)));
        assertEq(e.meters[0].token, SMON);
        assertEq(e.meters[0].amount, 4 ether);
        this.call(SMON, VenueKind.KINTSU, 0, abi.encodeWithSelector(0x1610247b, 0));
        this.call(SMON, VenueKind.KINTSU, 0, abi.encodeWithSelector(0x7bde82f2, 0, account));
    }

    function test_RevertWhen_KintsuPaysSomeoneElse() public {
        vm.chainId(143);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(SMON, VenueKind.KINTSU, 10 ether, abi.encodeWithSelector(0x1c3477dd, uint96(1), friend));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(SMON, VenueKind.KINTSU, 0, abi.encodeWithSelector(0x7bde82f2, 0, friend));
    }

    function test_RevertWhen_StakingVenueOnAnotherChain() public {
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, LISTA));
        this.call(LISTA, VenueKind.LISTA, 1 ether, abi.encodeWithSelector(0xd0e30db0));
    }

    // --- wBETH on BNB Chain

    address constant WBETH_BNB = 0xa2E3356610840701BDf5611a53974510Ae27E2e1;
    address constant ETH_PEG = 0x2170Ed0880ac9A755fd29B2688956BD959F933F8;

    function test_WbethBnbDepositAndWithdraw() public {
        vm.chainId(56);
        IVenueChecker.Effects memory e =
            this.call(WBETH_BNB, VenueKind.WBETH, 0, abi.encodeWithSelector(0x6e553f65, 2 ether, address(0)));
        assertEq(e.pulls[0].spender, WBETH_BNB);
        assertEq(e.pulls[0].token, ETH_PEG);
        assertEq(e.pulls[0].amount, 2 ether);
        assertTrue(e.pulls[0].exact);
        e = this.call(WBETH_BNB, VenueKind.WBETH, 0, abi.encodeWithSelector(0xa0907283, 1 ether));
        assertEq(e.meters[0].token, WBETH_BNB);
        assertEq(e.meters[0].amount, 1 ether);
        assertEq(e.pulls.length, 0);
    }

    function test_RevertWhen_WbethBnbTakesValueOrOtherCalls() public {
        vm.chainId(56);
        bytes memory d = abi.encodeWithSelector(0x6e553f65, 2 ether, address(0));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, WBETH_BNB, bytes4(d)));
        this.call(WBETH_BNB, VenueKind.WBETH, 1, d);
        // the Ethereum form, deposit(referral) paying ETH, isn't the BNB one
        d = abi.encodeWithSelector(0xf340fa01, address(0));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, WBETH_BNB, bytes4(d)));
        this.call(WBETH_BNB, VenueKind.WBETH, 0, d);
        d = abi.encodeWithSignature("transfer(address,uint256)", friend, 1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, WBETH_BNB, bytes4(d)));
        this.call(WBETH_BNB, VenueKind.WBETH, 0, d);
    }

    // --- FastLane shMON

    address constant SHMON = 0x1B68626dCa36c7fE922fD2d55E4f631d962dE19c;

    function test_ShMonadSelectors() public pure {
        assertEq(bytes4(keccak256("deposit(uint256,address)")), bytes4(0x6e553f65));
        assertEq(bytes4(keccak256("redeemWithSlippageProtection(uint256,address,address,uint256)")), bytes4(0x421c885d));
        assertEq(bytes4(keccak256("requestUnstake(uint256)")), bytes4(0x23095721));
        assertEq(bytes4(keccak256("completeUnstake()")), bytes4(0x63803b23));
    }

    function test_ShMonadDepositSpendsMon() public {
        vm.chainId(143);
        IVenueChecker.Effects memory e =
            this.call(SHMON, VenueKind.SHMONAD, 2 ether, abi.encodeWithSelector(0x6e553f65, 2 ether, account));
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 2 ether);
        assertEq(e.tokens[1], SHMON);
    }

    function test_RevertWhen_ShMonadDepositForSomeoneElse() public {
        vm.chainId(143);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(SHMON, VenueKind.SHMONAD, 1 ether, abi.encodeWithSelector(0x6e553f65, 1 ether, friend));
    }

    function test_RevertWhen_ShMonadDepositValueDiffers() public {
        vm.chainId(143);
        bytes memory d = abi.encodeWithSelector(0x6e553f65, 5 ether, account);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, SHMON, bytes4(d)));
        this.call(SHMON, VenueKind.SHMONAD, 1 ether, d);
    }

    function test_RevertWhen_ShMonadRedeemsToSomeoneElse() public {
        vm.chainId(143);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(SHMON, VenueKind.SHMONAD, 0, abi.encodeWithSelector(0xba087652, 1 ether, friend, account));
    }

    function test_RevertWhen_ShMonadRedeemsFromSomeoneElse() public {
        vm.chainId(143);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(SHMON, VenueKind.SHMONAD, 0, abi.encodeWithSelector(0xba087652, 1 ether, account, friend));
    }

    function test_RevertWhen_ShMonadWithdraw() public {
        vm.chainId(143);
        bytes memory d = abi.encodeWithSignature("withdraw(uint256,address,address)", 1 ether, account, account);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, SHMON, bytes4(d)));
        this.call(SHMON, VenueKind.SHMONAD, 0, d);
    }

    function test_RevertWhen_ShMonadOnAnotherChain() public {
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, SHMON));
        this.call(SHMON, VenueKind.SHMONAD, 0, abi.encodeWithSelector(0x23095721, 1 ether));
    }

    // --- Magma

    address constant GMON = 0x8498312A6B3CbD158bf0c93AbdCF29E6e4F55081;
    address constant MONAD_WMON = 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A;

    function test_MagmaSelectorsMatchItsSource() public pure {
        assertEq(bytes4(keccak256("depositMON(address,uint256)")), bytes4(0x5f3896d3));
        assertEq(bytes4(keccak256("deposit(uint256,address)")), bytes4(0x6e553f65));
        assertEq(bytes4(keccak256("requestRedeem(uint256,address,address)")), bytes4(0x7d41c86e));
        assertEq(bytes4(keccak256("redeem(uint256,address,address)")), bytes4(0xba087652));
        assertEq(bytes4(keccak256("redeemMON(uint256,address,address)")), bytes4(0x54c8cbd2));
        assertEq(bytes4(keccak256("setOperator(address,bool)")), bytes4(0x558a7297));
    }

    function test_MagmaDepositsMonAndWmon() public {
        vm.chainId(143);
        IVenueChecker.Effects memory e =
            this.call(GMON, VenueKind.MAGMA, 5 ether, abi.encodeWithSelector(0x5f3896d3, account, uint256(7)));
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 5 ether);
        e = this.call(GMON, VenueKind.MAGMA, 0, abi.encodeWithSelector(0x6e553f65, 2 ether, account));
        assertEq(e.pulls[0].spender, GMON);
        assertEq(e.pulls[0].token, MONAD_WMON);
        assertEq(e.pulls[0].amount, 2 ether);
    }

    function test_RevertWhen_MagmaDepositsForSomeoneElse() public {
        vm.chainId(143);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(GMON, VenueKind.MAGMA, 5 ether, abi.encodeWithSelector(0x5f3896d3, makeAddr("friend"), uint256(0)));
    }

    function test_MagmaRequestAndClaim() public {
        vm.chainId(143);
        IVenueChecker.Effects memory e =
            this.call(GMON, VenueKind.MAGMA, 0, abi.encodeWithSelector(0x7d41c86e, 3 ether, account, account));
        assertEq(e.meters[0].token, GMON);
        assertEq(e.meters[0].amount, 3 ether);
        e = this.call(GMON, VenueKind.MAGMA, 0, abi.encodeWithSelector(0x54c8cbd2, 1, account, account));
        assertEq(e.meters.length, 0);
        assertEq(e.tokens[1], address(0));
        e = this.call(GMON, VenueKind.MAGMA, 0, abi.encodeWithSelector(0xba087652, 1, account, account));
        assertEq(e.tokens[1], MONAD_WMON);
    }

    function test_RevertWhen_MagmaRequestNamesAnotherController() public {
        vm.chainId(143);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(GMON, VenueKind.MAGMA, 0, abi.encodeWithSelector(0x7d41c86e, 3 ether, makeAddr("friend"), account));
    }

    function test_RevertWhen_MagmaClaimsToSomeoneElse() public {
        vm.chainId(143);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(GMON, VenueKind.MAGMA, 0, abi.encodeWithSelector(0x54c8cbd2, 1, account, makeAddr("friend")));
    }

    function test_RevertWhen_MagmaSetsAnOperator() public {
        vm.chainId(143);
        bytes memory d = abi.encodeWithSelector(0x558a7297, makeAddr("friend"), true);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, GMON, bytes4(d)));
        this.call(GMON, VenueKind.MAGMA, 0, d);
    }

    function test_RevertWhen_MagmaValueWithAnotherCall() public {
        vm.chainId(143);
        bytes memory d = abi.encodeWithSelector(0x6e553f65, 2 ether, account);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, GMON, bytes4(d)));
        this.call(GMON, VenueKind.MAGMA, 1, d);
    }

    function test_RevertWhen_MagmaOnAnotherChain() public {
        vm.chainId(10143);
        vm.expectRevert();
        this.call(GMON, VenueKind.MAGMA, 0, abi.encodeWithSelector(0x7d41c86e, 3 ether, account, account));
    }

    // --- Kinetiq

    address constant KINETIQ = 0x393D0B87Ed38fc779FD9611144aE649BA6082109;
    address constant KHYPE = 0xfD739d4e423301CE9385c1fb8850539D657C296D;

    function test_KinetiqSelectorsMatchItsSource() public pure {
        assertEq(bytes4(keccak256("stake()")), bytes4(0x3a4b66f1));
        assertEq(bytes4(keccak256("queueWithdrawal(uint256)")), bytes4(0x6b174f35));
        assertEq(bytes4(keccak256("confirmWithdrawal(uint256)")), bytes4(0xf3b38690));
        assertEq(bytes4(keccak256("batchConfirmWithdrawals(uint256[])")), bytes4(0x0e6d45ce));
    }

    function test_KinetiqStakeQueueAndConfirm() public {
        vm.chainId(999);
        IVenueChecker.Effects memory e = this.call(KINETIQ, VenueKind.KINETIQ, 10 ether, abi.encodeWithSelector(0x3a4b66f1));
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 10 ether);
        e = this.call(KINETIQ, VenueKind.KINETIQ, 0, abi.encodeWithSelector(0x6b174f35, 9 ether));
        assertEq(e.pulls[0].spender, KINETIQ);
        assertEq(e.pulls[0].token, KHYPE);
        assertEq(e.pulls[0].amount, 9 ether);
        assertTrue(e.pulls[0].exact);
        e = this.call(KINETIQ, VenueKind.KINETIQ, 0, abi.encodeWithSelector(0xf3b38690, 0));
        assertEq(e.meters.length, 0);
        uint256[] memory ids = new uint256[](2);
        e = this.call(KINETIQ, VenueKind.KINETIQ, 0, abi.encodeWithSelector(0x0e6d45ce, ids));
        assertEq(e.meters.length, 0);
    }

    function test_RevertWhen_KinetiqStakeByPlainTransfer() public {
        vm.chainId(999);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KINETIQ, bytes4(0)));
        this.call(KINETIQ, VenueKind.KINETIQ, 10 ether, "");
    }

    function test_RevertWhen_KinetiqValueWithAQueue() public {
        vm.chainId(999);
        bytes memory d = abi.encodeWithSelector(0x6b174f35, 9 ether);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KINETIQ, bytes4(d)));
        this.call(KINETIQ, VenueKind.KINETIQ, 1, d);
    }

    function test_RevertWhen_KinetiqOtherCall() public {
        vm.chainId(999);
        // processValidatorRedelegation(amount)
        bytes memory d = abi.encodeWithSignature("processValidatorRedelegation(uint256)", 1 ether);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KINETIQ, bytes4(d)));
        this.call(KINETIQ, VenueKind.KINETIQ, 0, d);
    }

    // --- Kintsu sHYPE

    address constant KINTSU_HYPE = 0xDDC126c12F9F8DF5a6fC273f6D43C1E21b4d2945;
    address constant SHYPE = 0xBeF0142A0955a7d5dcCe5C2A13Fb84E332669D2d;

    function test_KintsuHypeSelectorsMatchItsInterface() public pure {
        assertEq(bytes4(keccak256("deposit(address)")), bytes4(0xf340fa01));
        assertEq(bytes4(keccak256("requestUnlock(uint96)")), bytes4(0xb17033b6));
        assertEq(bytes4(keccak256("cancelUnlockRequest(uint256)")), bytes4(0x1610247b));
        assertEq(bytes4(keccak256("redeem(uint256,address)")), bytes4(0x7bde82f2));
    }

    function test_KintsuHypeDepositUnlockRedeem() public {
        vm.chainId(999);
        IVenueChecker.Effects memory e =
            this.call(KINTSU_HYPE, VenueKind.KINTSU, 1 ether, abi.encodeWithSelector(0xf340fa01, account));
        assertEq(e.meters[0].token, address(0));
        assertEq(e.meters[0].amount, 1 ether);
        e = this.call(KINTSU_HYPE, VenueKind.KINTSU, 0, abi.encodeWithSelector(0xb17033b6, uint96(0.9 ether)));
        assertEq(e.pulls[0].spender, KINTSU_HYPE);
        assertEq(e.pulls[0].token, SHYPE);
        assertEq(e.pulls[0].amount, 0.9 ether);
        assertTrue(e.pulls[0].exact);
        e = this.call(KINTSU_HYPE, VenueKind.KINTSU, 0, abi.encodeWithSelector(0x7bde82f2, 0, account));
        assertEq(e.meters.length, 0);
        e = this.call(KINTSU_HYPE, VenueKind.KINTSU, 0, abi.encodeWithSelector(0x1610247b, 0));
        assertEq(e.meters.length, 0);
    }

    function test_RevertWhen_KintsuHypePaysSomeoneElse() public {
        vm.chainId(999);
        address other = makeAddr("other");
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(KINTSU_HYPE, VenueKind.KINTSU, 1 ether, abi.encodeWithSelector(0xf340fa01, other));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(KINTSU_HYPE, VenueKind.KINTSU, 0, abi.encodeWithSelector(0x7bde82f2, 0, other));
    }

    function test_RevertWhen_KintsuHypeOtherCall() public {
        vm.chainId(999);
        bytes memory d = abi.encodeWithSelector(0x46115383); // submitBatch()
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, KINTSU_HYPE, bytes4(d)));
        this.call(KINTSU_HYPE, VenueKind.KINTSU, 0, d);
    }
}
