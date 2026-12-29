// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {LendingChecker, IMorpho} from "../../src/checkers/LendingChecker.sol";
import {IVenueChecker} from "../../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../../src/VenueTable.sol";

contract LendingCheckerTest is Test {
    LendingChecker checker = new LendingChecker();
    address account = makeAddr("account");
    address friend = makeAddr("friend");
    IVenueChecker.Perps noPerps;

    // BNB mainnet Venus
    address constant VENUS_COMPTROLLER = 0xfD36E2c2a6789Db23113685031d7F16329158384;
    address constant VUSDC = 0xecA88125a5ADbe82614ffC12D0DB554E2e2867C8;
    address constant BNB_USDC = 0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d;
    address constant VBNB = 0xA07c5b74C9B40447a954e1466938b865b6BBea36;
    // Base Spark sUSDC
    address constant SUSDC = 0x3128a0F7f0ea68E7B7c9B00AFa7E41045828e858;
    address constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant MORPHO = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;

    function check(address target, uint8 kind, uint256 value, bytes memory data)
        internal
        view
        returns (IVenueChecker.Effects memory)
    {
        return checker.check(0, account, target, kind, value, data, noPerps);
    }

    // --- Venus / BENQI

    function test_VenusMintSpendsTheUnderlying() public {
        vm.chainId(56);
        IVenueChecker.Effects memory e =
            check(VUSDC, VenueKind.VENUS_MARKET, 0, abi.encodeWithSignature("mint(uint256)", 100e18));
        assertEq(e.tokens[0], BNB_USDC);
        assertEq(e.pulls[0].spender, VUSDC);
        assertEq(e.pulls[0].amount, 100e18);
        assertTrue(e.pulls[0].exact);
        assertEq(e.meters[0].kind, 1);
        assertEq(e.meters[0].amount, 100e18);
    }

    function test_VenusBorrowNeedsAListedAsset() public {
        vm.chainId(56);
        IVenueChecker.Effects memory e =
            check(VUSDC, VenueKind.VENUS_MARKET, 0, abi.encodeWithSignature("borrow(uint256)", 5e18));
        assertEq(e.listed[0], BNB_USDC);
        assertEq(e.meters[0].kind, 2);
    }

    function test_VenusNativeMintCountsTheValue() public {
        vm.chainId(56);
        IVenueChecker.Effects memory e =
            check(VBNB, VenueKind.VENUS_NATIVE_MARKET, 1 ether, abi.encodeWithSignature("mint()"));
        assertEq(e.tokens[0], address(0));
        assertEq(e.meters[0].amount, 1 ether);
    }

    function test_RevertWhen_VenusMarketNotOnThisChain() public {
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, VUSDC));
        check(VUSDC, VenueKind.VENUS_MARKET, 0, abi.encodeWithSignature("mint(uint256)", 1));
    }

    function test_RevertWhen_VenusMintBehalf() public {
        vm.chainId(56);
        bytes memory d = abi.encodeWithSignature("mintBehalf(address,uint256)", friend, 1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, VUSDC, bytes4(d)));
        check(VUSDC, VenueKind.VENUS_MARKET, 0, d);
    }

    function test_RevertWhen_LeavingAMarket() public {
        vm.chainId(56);
        bytes memory d = abi.encodeWithSignature("exitMarket(address)", VUSDC);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, VENUS_COMPTROLLER, bytes4(d)));
        check(VENUS_COMPTROLLER, VenueKind.VENUS_COMPTROLLER, 0, d);
    }

    function test_EnterListedMarkets() public {
        vm.chainId(56);
        address[] memory m = new address[](2);
        m[0] = VUSDC;
        m[1] = VBNB;
        check(VENUS_COMPTROLLER, VenueKind.VENUS_COMPTROLLER, 0, abi.encodeWithSignature("enterMarkets(address[])", m));
    }

    function test_RevertWhen_EnteringUnlistedMarket() public {
        vm.chainId(56);
        address[] memory m = new address[](1);
        m[0] = friend;
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, friend));
        check(VENUS_COMPTROLLER, VenueKind.VENUS_COMPTROLLER, 0, abi.encodeWithSignature("enterMarkets(address[])", m));
    }

    // --- ERC-4626

    function test_VaultDeposit() public {
        vm.chainId(8453);
        IVenueChecker.Effects memory e =
            check(SUSDC, VenueKind.ERC4626_VAULT, 0, abi.encodeWithSignature("deposit(uint256,address)", 50e6, account));
        assertEq(e.tokens[0], BASE_USDC);
        assertEq(e.pulls[0].spender, SUSDC);
        assertEq(e.meters[0].amount, 50e6);
    }

    function test_RevertWhen_VaultDepositForSomeoneElse() public {
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(SUSDC, VenueKind.ERC4626_VAULT, 0, abi.encodeWithSignature("deposit(uint256,address)", 50e6, friend));
    }

    function test_RevertWhen_VaultRedeemsToSomeoneElse() public {
        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(
            SUSDC,
            VenueKind.ERC4626_VAULT,
            0,
            abi.encodeWithSignature("redeem(uint256,address,address)", 1, friend, account)
        );
    }

    function test_RevertWhen_VaultMint() public {
        vm.chainId(8453);
        bytes memory d = abi.encodeWithSignature("mint(uint256,address)", 1, account);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, SUSDC, bytes4(d)));
        check(SUSDC, VenueKind.ERC4626_VAULT, 0, d);
    }

    // --- Tempo Earn

    address constant EARN_TESTNET = 0xa7DCD23AE79779e80bc5eEee23B224A76e17C7EF;
    address constant PATHUSD = 0x20C0000000000000000000000000000000000000;
    address constant TSAVEE = 0x20C000000000000000000000F04907b5E12D93F1;
    address constant EARN_OUSD = 0x770c011b436dE8f56a8667cC337aD98aae3ccBE7;

    function test_EarnSelectorsMatchViemsAbi() public pure {
        assertEq(bytes4(keccak256("deposit(uint256,address,uint256)")), bytes4(0xbc157ac1));
        assertEq(bytes4(keccak256("redeem(uint256,address,uint256)")), bytes4(0xd8780161));
    }

    function test_EarnDepositSpendsTheAsset() public {
        vm.chainId(42431);
        IVenueChecker.Effects memory e = check(
            EARN_TESTNET, VenueKind.TEMPO_EARN, 0, abi.encodeWithSignature("deposit(uint256,address,uint256)", 5e6, account, 1)
        );
        assertEq(e.tokens[0], PATHUSD);
        assertEq(e.pulls[0].spender, EARN_TESTNET);
        assertEq(e.pulls[0].token, PATHUSD);
        assertEq(e.pulls[0].amount, 5e6);
        assertTrue(e.pulls[0].exact);
        assertEq(e.meters[0].amount, 5e6);
    }

    function test_EarnRedeemPullsTheShareWithoutMetering() public {
        vm.chainId(42431);
        IVenueChecker.Effects memory e = check(
            EARN_TESTNET, VenueKind.TEMPO_EARN, 0, abi.encodeWithSignature("redeem(uint256,address,uint256)", 7e6, account, 1)
        );
        assertEq(e.tokens[0], TSAVEE);
        assertEq(e.tokens[1], PATHUSD);
        assertEq(e.pulls[0].token, TSAVEE);
        assertEq(e.pulls[0].spender, EARN_TESTNET);
        assertEq(e.pulls[0].amount, 7e6);
        assertEq(e.meters.length, 0);
    }

    function test_RevertWhen_EarnDepositForSomeoneElse() public {
        vm.chainId(42431);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(EARN_TESTNET, VenueKind.TEMPO_EARN, 0, abi.encodeWithSignature("deposit(uint256,address,uint256)", 5e6, friend, 1));
    }

    function test_RevertWhen_EarnRedeemsToSomeoneElse() public {
        vm.chainId(42431);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(EARN_TESTNET, VenueKind.TEMPO_EARN, 0, abi.encodeWithSignature("redeem(uint256,address,uint256)", 5e6, friend, 1));
    }

    function test_RevertWhen_EarnWithdrawExact() public {
        vm.chainId(42431);
        bytes memory d = abi.encodeWithSignature("withdrawExact(uint256,address,uint256)", 1e6, account, 2e6);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, EARN_TESTNET, bytes4(d)));
        check(EARN_TESTNET, VenueKind.TEMPO_EARN, 0, d);
    }

    function test_RevertWhen_EarnVaultOnTheWrongChain() public {
        vm.chainId(4217); // the testnet vault's address means nothing on mainnet
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, EARN_TESTNET));
        check(EARN_TESTNET, VenueKind.TEMPO_EARN, 0, abi.encodeWithSignature("deposit(uint256,address,uint256)", 5e6, account, 1));
    }

    function test_RevertWhen_EarnCallCarriesValue() public {
        vm.chainId(42431);
        bytes memory d = abi.encodeWithSignature("deposit(uint256,address,uint256)", 5e6, account, 1);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, EARN_TESTNET, bytes4(d)));
        check(EARN_TESTNET, VenueKind.TEMPO_EARN, 1, d);
    }

    function test_EarnMainnetVault() public {
        vm.chainId(4217);
        (address asset, address share) = checker.earnVault(EARN_OUSD);
        assertEq(asset, 0x20c0000000000000000000006a37DA5C996874BE);
        assertEq(share, 0x20c000000000000000000000FdC779bB824B4907);
    }

    // --- Morpho

    function test_RevertWhen_MorphoMarketNotChosen() public {
        vm.chainId(8453);
        IMorpho.MarketParams memory m = IMorpho.MarketParams(BASE_USDC, address(1), address(2), address(3), 0.86e18);
        bytes32 id = keccak256(abi.encode(m));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, address(uint160(uint256(id)))));
        check(
            MORPHO,
            VenueKind.MORPHO,
            0,
            abi.encodeWithSelector(0xa99aad89, m, uint256(1e6), uint256(0), account, bytes(""))
        );
    }

    function test_MorphoChosenMarketOnlyOnItsChain() public {
        // Base WETH/USDC, 86% (docs/venues-evm.md)
        IMorpho.MarketParams memory m = IMorpho.MarketParams(
            0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913,
            0x4200000000000000000000000000000000000006,
            0xFEa2D58cEfCb9fcb597723c6bAE66fFE4193aFE4,
            0x46415998764C29aB2a25CbeA6254146D50D22687,
            0.86e18
        );
        assertEq(keccak256(abi.encode(m)), 0x8793cf302b8ffd655ab97bd1c695dbd967807e8367a65cb2f4edaf1380ba1bda);
        bytes memory d = abi.encodeWithSelector(0x50d8cd4b, m, uint256(1000e6), uint256(0), account, account);
        vm.chainId(8453);
        assertTrue(checker.isMorphoMarket(0x8793cf302b8ffd655ab97bd1c695dbd967807e8367a65cb2f4edaf1380ba1bda));
        check(MORPHO, VenueKind.MORPHO, 0, d);
        vm.chainId(1);
        assertFalse(checker.isMorphoMarket(0x8793cf302b8ffd655ab97bd1c695dbd967807e8367a65cb2f4edaf1380ba1bda));
        vm.expectRevert(
            abi.encodeWithSelector(
                IVenueChecker.NotListed.selector,
                0,
                address(uint160(uint256(0x8793cf302b8ffd655ab97bd1c695dbd967807e8367a65cb2f4edaf1380ba1bda)))
            )
        );
        check(MORPHO, VenueKind.MORPHO, 0, d);
    }

    function test_RevertWhen_MorphoSupplyForSomeoneElse() public {
        IMorpho.MarketParams memory m = IMorpho.MarketParams(BASE_USDC, address(1), address(2), address(3), 0.86e18);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        check(
            MORPHO, VenueKind.MORPHO, 0, abi.encodeWithSelector(0xa99aad89, m, uint256(1e6), uint256(0), friend, bytes(""))
        );
    }

    function test_RevertWhen_MorphoSetAuthorization() public {
        bytes memory d = abi.encodeWithSignature("setAuthorization(address,bool)", friend, true);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, MORPHO, bytes4(d)));
        check(MORPHO, VenueKind.MORPHO, 0, d);
    }

    // --- Euler

    function test_RevertWhen_EulerVaultNotChosen() public {
        address evc = makeAddr("evc");
        LendingChecker.BatchItem[] memory items = new LendingChecker.BatchItem[](1);
        items[0] = LendingChecker.BatchItem(friend, account, 0, abi.encodeWithSignature("deposit(uint256,address)", 1, account));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, friend));
        check(evc, VenueKind.EULER_EVC, 0, abi.encodeWithSelector(0xc16ae7a4, items));
    }

    function test_RevertWhen_EulerSetOperator() public {
        address evc = makeAddr("evc");
        bytes memory d = abi.encodeWithSignature("setAccountOperator(address,address,bool)", account, friend, true);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, evc, bytes4(d)));
        check(evc, VenueKind.EULER_EVC, 0, d);
    }

    function test_RevertWhen_ValueToALendingVenue() public {
        vm.chainId(8453);
        bytes memory d = abi.encodeWithSignature("deposit(uint256,address)", 1, account);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, SUSDC, bytes4(d)));
        check(SUSDC, VenueKind.ERC4626_VAULT, 1, d);
    }

    // --- Felix stability pools

    address constant FELIX_SP_HYPE = 0x576c9c501473e01aE23748de28415a74425eFD6b;
    address constant FEUSD = 0x02c6a2fA58cC01A18B8D9E00eA48d65E4dF26c70;

    function test_FelixSelectorsMatchLiquity() public pure {
        assertEq(bytes4(keccak256("provideToSP(uint256,bool)")), bytes4(0xaeb4b970));
        assertEq(bytes4(keccak256("withdrawFromSP(uint256,bool)")), bytes4(0xcfddf5f5));
        assertEq(bytes4(keccak256("claimAllCollGains()")), bytes4(0x9288902d));
    }

    function test_FelixDepositIsMeteredWithoutAPull() public {
        vm.chainId(999);
        IVenueChecker.Effects memory e =
            check(FELIX_SP_HYPE, VenueKind.FELIX_SP, 0, abi.encodeWithSelector(0xaeb4b970, 100e18, true));
        assertEq(e.tokens[0], FEUSD);
        assertEq(e.tokens[1], 0x5555555555555555555555555555555555555555);
        assertEq(e.pulls.length, 0);
        assertEq(e.meters[0].token, FEUSD);
        assertEq(e.meters[0].amount, 100e18);
    }

    function test_FelixWithdrawAndClaimSpendNothing() public {
        vm.chainId(999);
        IVenueChecker.Effects memory e =
            check(FELIX_SP_HYPE, VenueKind.FELIX_SP, 0, abi.encodeWithSelector(0xcfddf5f5, 100e18, true));
        assertEq(e.meters.length, 0);
        e = check(FELIX_SP_HYPE, VenueKind.FELIX_SP, 0, abi.encodeWithSelector(0x9288902d));
        assertEq(e.meters.length, 0);
    }

    function test_RevertWhen_FelixOtherCall() public {
        vm.chainId(999);
        // openTrove: borrowing is not allowed
        bytes memory d = abi.encodeWithSelector(0x9cb90ba6, account, 0, 1e18, 2000e18, 0, 0, 5e16, 1e18, 0, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, FELIX_SP_HYPE, bytes4(d)));
        check(FELIX_SP_HYPE, VenueKind.FELIX_SP, 0, d);
    }

    function test_RevertWhen_FelixCarriesValue() public {
        vm.chainId(999);
        bytes memory d = abi.encodeWithSelector(0xaeb4b970, 100e18, false);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, FELIX_SP_HYPE, bytes4(d)));
        check(FELIX_SP_HYPE, VenueKind.FELIX_SP, 1, d);
    }

    function test_RevertWhen_FelixOnAnotherChain() public {
        vm.chainId(998);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.NotListed.selector, 0, FELIX_SP_HYPE));
        check(FELIX_SP_HYPE, VenueKind.FELIX_SP, 0, abi.encodeWithSelector(0x9288902d));
    }

    // --- Upshift sAUSD

    address constant UPSHIFT = 0xD793c04B87386A6bb84ee61D98e0065FdE7fdA5E;
    address constant AUSD = 0x00000000eFE302BEAA2b3e6e1b18d08D69a9012a;

    function test_UpshiftSelectorsMatchItsDocs() public pure {
        assertEq(bytes4(keccak256("deposit(uint256,address)")), bytes4(0x6e553f65));
        assertEq(bytes4(keccak256("requestRedeem(uint256,address,address)")), bytes4(0x7d41c86e));
        assertEq(bytes4(keccak256("instantRedeem(uint256,address,address)")), bytes4(0x77a84317));
        assertEq(bytes4(keccak256("claim(uint256,uint256,uint256,address)")), bytes4(0xb3c9e83d));
    }

    function test_UpshiftDepositRedeemAndClaim() public {
        vm.chainId(143);
        IVenueChecker.Effects memory e =
            check(UPSHIFT, VenueKind.UPSHIFT, 0, abi.encodeWithSelector(0x6e553f65, 50e6, account));
        assertEq(e.pulls[0].spender, UPSHIFT);
        assertEq(e.pulls[0].token, AUSD);
        assertEq(e.pulls[0].amount, 50e6);
        assertTrue(e.pulls[0].exact);
        e = check(UPSHIFT, VenueKind.UPSHIFT, 0, abi.encodeWithSelector(0x7d41c86e, 40e6, account, account));
        assertEq(e.meters[0].token, UPSHIFT);
        assertEq(e.meters[0].amount, 40e6);
        assertEq(e.pulls.length, 0);
        e = check(UPSHIFT, VenueKind.UPSHIFT, 0, abi.encodeWithSelector(0x77a84317, 1e6, account, account));
        assertEq(e.meters[0].amount, 1e6);
        e = check(UPSHIFT, VenueKind.UPSHIFT, 0, abi.encodeWithSelector(0xb3c9e83d, 2027, 1, 5, account));
        assertEq(e.meters.length, 0);
        assertEq(e.tokens[0], AUSD);
    }

    function test_RevertWhen_UpshiftPaysSomeoneElse() public {
        vm.chainId(143);
        address other = makeAddr("other");
        bytes[4] memory bad = [
            abi.encodeWithSelector(0x6e553f65, 50e6, other),
            abi.encodeWithSelector(0x7d41c86e, 40e6, other, account),
            abi.encodeWithSelector(0x77a84317, 40e6, account, other),
            abi.encodeWithSelector(0xb3c9e83d, 2027, 1, 5, other)
        ];
        for (uint256 i; i < 4; ++i) {
            vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
            this.external_check(UPSHIFT, VenueKind.UPSHIFT, 0, bad[i]);
        }
    }

    function test_RevertWhen_UpshiftOtherCallOrValue() public {
        vm.chainId(143);
        // ERC-4626 redeem and withdraw, and value, are refused.
        bytes memory d = abi.encodeWithSelector(0xba087652, 1e6, account, account);
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, UPSHIFT, bytes4(d)));
        this.external_check(UPSHIFT, VenueKind.UPSHIFT, 0, d);
        d = abi.encodeWithSelector(0x6e553f65, 50e6, account);
        vm.expectRevert();
        this.external_check(UPSHIFT, VenueKind.UPSHIFT, 1, d);
    }

    function external_check(address target, uint8 kind, uint256 value, bytes memory data)
        external
        view
        returns (IVenueChecker.Effects memory)
    {
        return check(target, kind, value, data);
    }

    // --- Morpho Vault V2 on Tempo

    function test_TempoMorphoVaultOnlyOnTempo() public {
        address v = 0x0D136e26B4D9e4836fc5cb202baeb49Cb6f5df48;
        address ousd = 0x20c0000000000000000000006a37DA5C996874BE;
        vm.chainId(1);
        assertEq(checker.vaultAsset(v), address(0));
        vm.chainId(4217);
        assertEq(checker.vaultAsset(v), ousd);
    }
}
