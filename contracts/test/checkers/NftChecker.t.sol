// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {NftChecker} from "../../src/checkers/NftChecker.sol";
import {IVenueChecker} from "../../src/checkers/IVenueChecker.sol";
import {VenueKind} from "../../src/VenueTable.sol";

contract NftCheckerTest is Test {
    NftChecker checker = new NftChecker();
    address account = makeAddr("account");
    address friend = makeAddr("friend");
    address magic = makeAddr("magic");
    address nft = makeAddr("nft");
    IVenueChecker.Perps noPerps;

    function call(address target, uint8 kind, uint256 value, bytes memory data)
        external
        view
        returns (IVenueChecker.Effects memory)
    {
        return checker.check(0, account, target, kind, value, data, noPerps);
    }

    function items(bool eth, address token2) internal view returns (NftChecker.BuyItem[] memory b) {
        b = new NftChecker.BuyItem[](2);
        b[0] = NftChecker.BuyItem(nft, 1, friend, 1, 10e18, eth ? address(0) : magic, eth);
        b[1] = NftChecker.BuyItem(nft, 2, friend, 3, 5e18, token2, eth);
    }

    function test_TreasureBuyInMagic() public {
        vm.chainId(42161);
        IVenueChecker.Effects memory e = this.call(
            checker.TREASURE(), VenueKind.TREASURE, 0, abi.encodeWithSelector(0xa07076b2, items(false, magic))
        );
        assertEq(e.pulls[0].token, magic);
        assertEq(e.pulls[0].amount, 25e18);
        assertFalse(e.pulls[0].exact);
    }

    function test_RevertWhen_TreasureMixesPayments() public {
        vm.chainId(42161);
        address t = checker.TREASURE();
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, t, bytes4(0xa07076b2)));
        this.call(t, VenueKind.TREASURE, 0, abi.encodeWithSelector(0xa07076b2, items(false, friend)));
    }

    function test_TreasureBuyInEth() public {
        vm.chainId(42161);
        IVenueChecker.Effects memory e = this.call(
            checker.TREASURE(), VenueKind.TREASURE, 1 ether, abi.encodeWithSelector(0xa07076b2, items(true, address(0)))
        );
        assertEq(e.meters[0].amount, 1 ether);
    }

    function test_ZoraMintToAccountOnly() public {
        vm.chainId(8453);
        address s = checker.ZORA_TIMED_SALE();
        this.call(s, VenueKind.ZORA_TIMED_SALE, 0.000111 ether, abi.encodeWithSelector(0xa836f32f, account, 1, nft, 1, friend, ""));
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(s, VenueKind.ZORA_TIMED_SALE, 0.000111 ether, abi.encodeWithSelector(0xa836f32f, friend, 1, nft, 1, friend, ""));
    }

    function test_RevertWhen_ZoraBuyRefundsSomeoneElse() public {
        vm.chainId(8453);
        address s = checker.ZORA_SWAP();
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.WrongRecipient.selector, 0));
        this.call(s, VenueKind.ZORA_SWAP, 1 ether, abi.encodeWithSelector(0xb3836da9, nft, 1, account, friend, 1 ether, 0));
    }

    function test_RevertWhen_ZoraSell() public {
        vm.chainId(8453);
        address s = checker.ZORA_SWAP();
        vm.expectRevert(abi.encodeWithSelector(IVenueChecker.CallNotAllowed.selector, 0, s, bytes4(0x55193c95)));
        this.call(s, VenueKind.ZORA_SWAP, 0, abi.encodeWithSelector(0x55193c95, nft, 1, account, 0, 0));
    }
}
