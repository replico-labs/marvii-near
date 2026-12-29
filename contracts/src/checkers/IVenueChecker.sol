// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// A venue checker decodes calls to one family of venues and says what each
/// call does with the account's money. The policy (VenuePolicy) applies the
/// grant: the tokens must be granted, the pulls must match the approval just
/// before, and the meters count toward the day's caps.
///
/// Checkers hold no state and read only their own code (the venue lists per
/// chain are constants), so they are safe to call during ERC-4337 validation.
/// Like the policy, they are immutable and deployed by CREATE2 at one address
/// on every chain; a new venue is a new checker and a new policy version.
///
/// A checker reverts when the call isn't allowed. It must make sure every
/// recipient, beneficiary and owner in the call is `account`, or reports it
/// as a CREDIT meter (the policy then requires a recipient the grant lists), and that every
/// contract the call reaches (a pool, a market, a vault, a route's factory)
/// is on its own list for `block.chainid`.
interface IVenueChecker {
    /// `spender` takes up to `amount` of `token` from the account. `exact`:
    /// it takes exactly `amount` (otherwise the batch must reset the approval).
    struct Pull {
        address spender;
        address token;
        uint256 amount;
        bool exact;
    }

    /// Counts toward a daily cap: `kind` is the policy's meter kind (SPEND,
    /// BORROW, PERP_SIZE) and `token` the asset (zero: the native coin).
    /// Kind CREDIT (4) is no cap: `token` is an address other than the
    /// account that the call credits (a deposit made for someone), which must
    /// be a recipient the grant lists.
    struct Meter {
        uint8 kind;
        address token;
        uint256 amount;
    }

    /// An approval the call sets inside a venue (Permit2): the policy treats
    /// it like an ERC-20 `approve`, so the next call must use exactly it.
    struct Approval {
        address token;
        address spender;
        uint256 amount;
    }

    struct Effects {
        /// Tokens the call touches: each must be in the grant.
        address[] tokens;
        /// Tokens the call borrows: each must be granted and on Marvii's list.
        address[] listed;
        Pull[] pulls;
        Meter[] meters;
        Approval approval;
    }

    /// Perps limits from the grant, passed to perps checkers. USD amounts in
    /// GMX's 30-decimal USD, leverage in basis points (50_000 = 5x).
    struct Perps {
        uint256 maxOrderUsd;
        uint256 dailyUsd;
        uint256 maxLeverageBps;
    }

    error CallNotAllowed(uint256 index, address target, bytes4 selector);
    error WrongRecipient(uint256 index);
    error NotListed(uint256 index, address what);
    error OverLeverage(uint256 index);
    error OverOrderCap(uint256 index, uint256 amount, uint256 cap);

    /// Checks call `index` of the batch: `account` calls `target` (a venue of
    /// `kind` per the table) with `value` and `data`.
    function check(
        uint256 index,
        address account,
        address target,
        uint8 kind,
        uint256 value,
        bytes calldata data,
        Perps calldata perps
    ) external view returns (Effects memory);
}
