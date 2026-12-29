// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {CheckerBase} from "./CheckerBase.sol";
import {VenueKind} from "../VenueTable.sol";

/// Buying NFTs (docs/venues-evm.md, section 4). Functions are from verified
/// source on Sourcify: TreasureMarketplace on Arbitrum, and Zora's
/// ZoraTimedSaleStrategyImpl and SecondarySwap on Base.
///
/// Only buying: listing, bidding and selling need an NFT approval
/// (setApprovalForAll on the collection) or a standing token approval, which
/// a session key can't give. Those need the passkey.
contract NftChecker is CheckerBase {
    string public constant VERSION = "1.0.0";

    uint256 internal constant MAX_ITEMS = 8;

    address public constant TREASURE = 0x09986B4e255B3c548041a30A2Ee312Fe176731c2; // Arbitrum
    address public constant ZORA_TIMED_SALE = 0x777777722D078c97c6ad07d9f36801e653E356Ae;
    address public constant ZORA_SWAP = 0x777777EDF27Ac61671e3D5718b10bf6a8802f9f1;

    struct BuyItem {
        address nftAddress;
        uint256 tokenId;
        address owner;
        uint64 quantity;
        uint128 maxPricePerItem;
        address paymentToken;
        bool usingEth;
    }

    function check(
        uint256 index,
        address account,
        address target,
        uint8 kind,
        uint256 value,
        bytes calldata data,
        Perps calldata
    ) external view returns (Effects memory) {
        bytes4 sel = _sel(data);
        if (kind == VenueKind.TREASURE) {
            if (block.chainid != ARBITRUM || target != TREASURE) revert NotListed(index, target);
            if (sel != 0xa07076b2) _deny(index, target, data);
            return _treasure(index, target, value, data);
        }
        if (kind == VenueKind.ZORA_TIMED_SALE || kind == VenueKind.ZORA_SWAP) {
            if (!zoraChain()) revert NotListed(index, target);
            if (target == ZORA_TIMED_SALE && sel == 0xa836f32f) {
                // mint(mintTo, quantity, collection, tokenId, mintReferral, comment):
                // the price is fixed per token, paid in the native coin.
                (address mintTo,,,,,) = abi.decode(data[4:], (address, uint256, address, uint256, address, string));
                if (mintTo != account) revert WrongRecipient(index);
                return _spendNative(value);
            }
            if (target == ZORA_SWAP && sel == 0xb3836da9) {
                // buy1155(erc20z, count, recipient, excessRefundRecipient, maxEth, priceLimit)
                (, , address recipient, address refund,,) =
                    abi.decode(data[4:], (address, uint256, address, address, uint256, uint160));
                if (recipient != account || refund != account) revert WrongRecipient(index);
                return _spendNative(value);
            }
            // Refused: sell1155 (needs the collection's approval) and the rest.
            revert CallNotAllowed(index, target, sel);
        }
        _deny(index, target, data);
    }

    /// buyItems(items): every item paid the same way, all in the native coin
    /// (the value, exactly) or all in one token, taken by the marketplace up
    /// to quantity × maxPricePerItem.
    function _treasure(uint256 index, address target, uint256 value, bytes calldata data)
        private
        pure
        returns (Effects memory)
    {
        BuyItem[] memory items = abi.decode(data[4:], (BuyItem[]));
        uint256 n = items.length;
        if (n == 0 || n > MAX_ITEMS) _deny(index, target, data);
        bool eth = items[0].usingEth;
        address token = items[0].paymentToken;
        uint256 total;
        for (uint256 i; i < n; ++i) {
            if (items[i].usingEth != eth || items[i].paymentToken != token) _deny(index, target, data);
            total += uint256(items[i].quantity) * items[i].maxPricePerItem;
        }
        if (eth) {
            if (value == 0) _deny(index, target, data);
            return _spendNative(value);
        }
        if (value != 0) _deny(index, target, data);
        // The batch must reset the approval: the price may be lower than the maximum.
        return _spend(target, token, total, false);
    }

    function zoraChain() public view returns (bool) {
        uint256 id = block.chainid;
        return id == BASE || id == ETHEREUM || id == ARBITRUM || id == OPTIMISM || id == BASE_SEPOLIA || id == SEPOLIA;
    }
}
