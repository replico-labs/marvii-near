// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {CheckerBase} from "./CheckerBase.sol";
import {VenueKind} from "../VenueTable.sol";

/// Orders a session key signs for prediction-market exchanges that take
/// smart-account (ERC-1271) makers: Polymarket's CTF exchanges on Polygon and
/// Limitless's on Base (docs/venues-evm.md, section 7). Order structs, type
/// hashes and signature checks are from their verified source on Sourcify;
/// each domain was read on-chain with eip712Domain().
///
/// How an order gets signed (VenuePolicy, "Signed orders"):
///   1. The session registers the order with the policy in an operation.
///      Validation runs this checker on it and counts its spend toward the
///      day's cap, like any other spend.
///   2. When the exchange fills it, it asks the account (ERC-1271). The
///      policy approves only a registered order, for the exchange it was
///      registered with, at most MAX_AGE after registering, while the session
///      is still installed and unexpired. A revoked session fills nothing.
/// (Kernel 3.3 doesn't pass a policy any data of its own with an ERC-1271
/// check, only the hash, so the order can't ride along with the signature.)
///
/// The order budget: the exchange fills later, so it needs a standing
/// approval to take the account's collateral. Only the passkey sets it (a
/// session can't approve an exchange: an approval must be used up by the
/// next call). Its amount, chosen on the Confirm page, is the most the
/// session's open orders can take together.
///
/// One exception to checking at fill time: Polymarket's operator can
/// "preapprove" an order (checked once, filled later without asking again).
///
/// Per order, the checker requires:
///   - the exchange is one listed here for this chain (its domain is built
///     from the list, never from the order);
///   - the account is the maker and the signer, with the ERC-1271 type;
///   - it buys (selling outcome tokens needs the passkey: no oracle can say
///     a sale's price is fair).
contract OrderChecker is CheckerBase {
    string public constant VERSION = "1.0.0";

    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant POLY_ORDER_TYPEHASH = 0xbb86318a2138f5fa8ae32fbe8e659f8fcf13cc6ae4014a707893055433818589;
    bytes32 internal constant LIMITLESS_ORDER_TYPEHASH =
        0xa852566c4e14d00869b6db0220888a9090a13eccdaea03713ff0a3d27bf9767c;

    uint8 internal constant BUY = 0;
    uint8 internal constant SIG_1271 = 3;

    /// Polymarket's Order without its signature (the hashed fields).
    struct PolyOrder {
        uint256 salt;
        address maker;
        address signer;
        uint256 tokenId;
        uint256 makerAmount;
        uint256 takerAmount;
        uint8 side;
        uint8 signatureType;
        uint256 timestamp; // milliseconds
        bytes32 metadata;
        bytes32 builder;
    }

    /// Limitless's Order without its signature.
    struct LimitlessOrder {
        uint256 salt;
        address maker;
        address signer;
        address taker;
        uint256 tokenId;
        uint256 makerAmount;
        uint256 takerAmount;
        uint256 expiration;
        uint256 nonce;
        uint256 feeRateBps;
        uint8 side;
        uint8 signatureType;
    }

    /// Seaport 1.6's OrderComponents (seaport-types, ConsiderationStructs).
    struct OfferItem {
        uint8 itemType;
        address token;
        uint256 identifierOrCriteria;
        uint256 startAmount;
        uint256 endAmount;
    }

    struct ConsiderationItem {
        uint8 itemType;
        address token;
        uint256 identifierOrCriteria;
        uint256 startAmount;
        uint256 endAmount;
        address recipient;
    }

    struct SeaportOrder {
        address offerer;
        address zone;
        OfferItem[] offer;
        ConsiderationItem[] consideration;
        uint8 orderType;
        uint256 startTime;
        uint256 endTime;
        bytes32 zoneHash;
        uint256 salt;
        bytes32 conduitKey;
        uint256 counter;
    }

    /// Seaport 1.6 at one address on every chain (information() reads "1.6"
    /// on all nine checked, 24 December 2026).
    address public constant SEAPORT = 0x0000000000000068F116a894984e2DB1123eB395;

    // Type hashes from Seaport's ConsiderationBase type strings.
    bytes32 internal constant SEAPORT_OFFER_ITEM_TYPEHASH = keccak256(
        "OfferItem(uint8 itemType,address token,uint256 identifierOrCriteria,uint256 startAmount,uint256 endAmount)"
    );
    bytes32 internal constant SEAPORT_CONSIDERATION_ITEM_TYPEHASH = keccak256(
        "ConsiderationItem(uint8 itemType,address token,uint256 identifierOrCriteria,uint256 startAmount,uint256 endAmount,address recipient)"
    );
    bytes32 internal constant SEAPORT_ORDER_TYPEHASH = keccak256(
        "OrderComponents(address offerer,address zone,OfferItem[] offer,ConsiderationItem[] consideration,uint8 orderType,uint256 startTime,uint256 endTime,bytes32 zoneHash,uint256 salt,bytes32 conduitKey,uint256 counter)ConsiderationItem(uint8 itemType,address token,uint256 identifierOrCriteria,uint256 startAmount,uint256 endAmount,address recipient)OfferItem(uint8 itemType,address token,uint256 identifierOrCriteria,uint256 startAmount,uint256 endAmount)"
    );

    // Seaport's ItemType and OrderType.
    uint8 internal constant ITEM_ERC20 = 1;
    uint8 internal constant ITEM_ERC721 = 2;
    uint8 internal constant ITEM_ERC1155_WITH_CRITERIA = 5;
    uint8 internal constant ORDER_PARTIAL_RESTRICTED = 3; // CONTRACT (4) refused
    uint256 internal constant MAX_OFFER_ITEMS = 4;
    uint256 internal constant MAX_CONSIDERATION_ITEMS = 8;

    error OrderRefused(uint8 reason);

    // Reasons for OrderRefused
    uint8 internal constant WRONG_EXCHANGE = 1;
    uint8 internal constant NOT_MAKER = 2;
    uint8 internal constant NOT_A_BUY = 3;
    uint8 internal constant NO_NFT = 4;

    /// Calls to the exchanges themselves: only cancelling (Limitless's
    /// exchange checks the caller is the maker). Polymarket cancels off-chain.
    /// Never Seaport's validate (an order validated on-chain fills without
    /// asking the account, even after the session is revoked) or its fills.
    function check(
        uint256 index,
        address,
        address target,
        uint8 kind,
        uint256 value,
        bytes calldata data,
        Perps calldata
    ) external view returns (Effects memory) {
        bytes4 sel = _sel(data);
        if (
            kind == VenueKind.LIMITLESS_EXCHANGE && value == 0 && limitlessCollateral(target) != address(0)
                && (sel == 0xa6dfcf86 || sel == 0xfa950b48 || sel == 0x627cdcb9)
        ) return _empty();
        // Seaport: cancel (Seaport checks the caller is the offerer or zone)
        // and incrementCounter, which cancels every open order.
        if (kind == VenueKind.SEAPORT && target == SEAPORT && value == 0 && (sel == 0xfd9f1e10 || sel == 0x5b34b966)) {
            return _empty();
        }
        // PancakeSwap Prediction: a bet is the BNB sent (metered as spend);
        // claim pays the caller, and wraps to WBNB if the payment fails.
        if (kind == VenueKind.PANCAKE_PREDICTION && isPancakePrediction(target)) {
            if ((sel == 0x57fb096f || sel == 0xaa6b873a) && data.length == 36 && value != 0) return _spendNative(value);
            if (sel == 0x6ba4c138 && value == 0) return _empty();
        }
        revert CallNotAllowed(index, target, sel);
    }

    /// PancakeSwap's BTC and ETH prediction markets on BNB Chain
    /// (docs.pancake.xyz/play/prediction; source on Sourcify). The BNB market
    /// (0x18B2...49cdA) refuses contract callers (msg.sender == tx.origin), so
    /// it can't serve a smart account and isn't listed.
    function isPancakePrediction(address p) public view returns (bool) {
        return block.chainid == BNB
            && (p == 0x48781a7d35f6137a9135Bbb984AF65fd6AB25618 || p == 0x7451F994A8D510CBCB46cF57D50F31F188Ff58F5);
    }

    /// Checks an order the session registers for `exchange`. `data` is the
    /// order, abi-encoded without its signature. Returns its EIP-712 digest
    /// (what the exchange will ask about), the collateral it spends and the
    /// most it spends. Reads no clock: it runs during validation.
    function checkOrder(address account, address exchange, uint8 kind, bytes calldata data)
        external
        view
        returns (bytes32 hash, address token, uint256 amount)
    {
        if (kind == VenueKind.POLYMARKET_EXCHANGE) {
            token = polymarketCollateral(exchange);
            if (token == address(0)) revert OrderRefused(WRONG_EXCHANGE);
            PolyOrder memory o = abi.decode(data, (PolyOrder));
            if (o.maker != account || o.signer != account || o.signatureType != SIG_1271) {
                revert OrderRefused(NOT_MAKER);
            }
            if (o.side != BUY) revert OrderRefused(NOT_A_BUY);
            hash = _digest("Polymarket CTF Exchange", "2", exchange, keccak256(abi.encode(POLY_ORDER_TYPEHASH, o)));
            return (hash, token, o.makerAmount);
        }
        if (kind == VenueKind.LIMITLESS_EXCHANGE) {
            token = limitlessCollateral(exchange);
            if (token == address(0)) revert OrderRefused(WRONG_EXCHANGE);
            LimitlessOrder memory o = abi.decode(data, (LimitlessOrder));
            if (o.maker != account || o.signer != account || o.signatureType != SIG_1271) {
                revert OrderRefused(NOT_MAKER);
            }
            if (o.side != BUY) revert OrderRefused(NOT_A_BUY);
            hash = _digest("Limitless CTF Exchange", "1", exchange, keccak256(abi.encode(LIMITLESS_ORDER_TYPEHASH, o)));
            // A buy spends at most makerAmount; the fee is charged on what it
            // receives (Limitless's Order struct: "charged on proceeds").
            return (hash, token, o.makerAmount);
        }
        if (kind == VenueKind.SEAPORT) {
            if (exchange != SEAPORT) revert OrderRefused(WRONG_EXCHANGE);
            return _seaportBid(account, abi.decode(data, (SeaportOrder)));
        }
        revert OrderRefused(WRONG_EXCHANGE);
    }

    /// A Seaport bid: the account offers one ERC-20 (a fixed amount, no
    /// rising price) and gets at least one NFT. Whoever fills the order pays
    /// every consideration item, fees included, so other recipients cost the
    /// account nothing. Seaport asks ERC-1271 about the order's own digest,
    /// also for bulk signatures (Verifiers._verifySignature, originalDigest).
    function _seaportBid(address account, SeaportOrder memory o)
        private
        view
        returns (bytes32 hash, address token, uint256 amount)
    {
        uint256 n = o.offer.length;
        uint256 m = o.consideration.length;
        if (o.offerer != account) revert OrderRefused(NOT_MAKER);
        if (o.orderType > ORDER_PARTIAL_RESTRICTED || n == 0 || n > MAX_OFFER_ITEMS || m > MAX_CONSIDERATION_ITEMS) {
            revert OrderRefused(NOT_A_BUY);
        }
        token = o.offer[0].token;
        bytes32[] memory hashes = new bytes32[](n);
        for (uint256 i; i < n; ++i) {
            OfferItem memory it = o.offer[i];
            if (it.itemType != ITEM_ERC20 || it.token != token || token == address(0) || it.startAmount != it.endAmount)
            {
                revert OrderRefused(NOT_A_BUY);
            }
            amount += it.startAmount;
            hashes[i] = keccak256(abi.encode(SEAPORT_OFFER_ITEM_TYPEHASH, it));
        }
        bytes32 offerHash = keccak256(abi.encodePacked(hashes));
        bool nft;
        hashes = new bytes32[](m);
        for (uint256 i; i < m; ++i) {
            ConsiderationItem memory it = o.consideration[i];
            if (it.itemType >= ITEM_ERC721 && it.itemType <= ITEM_ERC1155_WITH_CRITERIA && it.recipient == account) {
                nft = true;
            }
            hashes[i] = keccak256(abi.encode(SEAPORT_CONSIDERATION_ITEM_TYPEHASH, it));
        }
        if (!nft) revert OrderRefused(NO_NFT);
        bytes32 orderHash = keccak256(
            abi.encode(
                SEAPORT_ORDER_TYPEHASH,
                o.offerer,
                o.zone,
                offerHash,
                keccak256(abi.encodePacked(hashes)),
                o.orderType,
                o.startTime,
                o.endTime,
                o.zoneHash,
                o.salt,
                o.conduitKey,
                o.counter
            )
        );
        hash = _digest("Seaport", "1.6", SEAPORT, orderHash);
    }

    function _digest(string memory name, string memory version, address exchange, bytes32 structHash)
        private
        view
        returns (bytes32)
    {
        bytes32 domain = keccak256(
            abi.encode(DOMAIN_TYPEHASH, keccak256(bytes(name)), keccak256(bytes(version)), block.chainid, exchange)
        );
        return keccak256(abi.encodePacked(hex"1901", domain, structHash));
    }

    /// Polymarket's exchange and neg-risk exchange on Polygon, both with pUSD
    /// as collateral (getCollateral() read on-chain).
    function polymarketCollateral(address exchange) public view returns (address) {
        if (
            block.chainid == POLYGON
                && (exchange == 0xE111180000d2663C0091e4f400237545B87B996B
                    || exchange == 0xe2222d279d744050d28e00520010520000310F59)
        ) return 0xC011a7E12a19f7B1f670d46F03B03f3342E82DFB;
        return address(0);
    }

    /// Limitless's CTF exchange v3 and neg-risk exchange on Base, with USDC.
    function limitlessCollateral(address exchange) public view returns (address) {
        if (
            block.chainid == BASE
                && (exchange == 0x05c748E2f4DcDe0ec9Fa8DDc40DE6b867f923fa5
                    || exchange == 0xe3E00BA3a9888d1DE4834269f62ac008b4BB5C47)
        ) return 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
        return address(0);
    }
}
