// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {SessionPolicyBase, IKernelView} from "./SessionPolicyBase.sol";
import {IVenueTable, VenueKind} from "./VenueTable.sol";
import {IVenueChecker} from "./checkers/IVenueChecker.sol";
import {IOrderChecker} from "./checkers/IOrderChecker.sol";
import {SIG_VALIDATION_FAILED_UINT} from "kernel/types/Constants.sol";
import {ValidationId} from "kernel/types/Types.sol";

/// The venue calls the policy decodes. Selectors are Solidity's, computed from
/// these signatures; docs/venues-v1.md lists them with the rules.
interface IVenueCalls {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    struct ExactOutputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountOut;
        uint256 amountInMaximum;
        uint160 sqrtPriceLimitX96;
    }

    struct ExactInputParams {
        bytes path;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
    }

    struct ExactOutputParams {
        bytes path;
        address recipient;
        uint256 amountOut;
        uint256 amountInMaximum;
    }

    // ERC-20 and wrappers
    function approve(address spender, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    /// TIP-20 (Tempo): a transfer carrying a 32-byte memo, e.g. an invoice number.
    function transferWithMemo(address to, uint256 amount, bytes32 memo) external;
    function deposit() external payable;
    function withdraw(uint256 amount) external;

    // Aave V3 Pool
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;
    function withdraw(address asset, uint256 amount, address to) external returns (uint256);
    function repay(address asset, uint256 amount, uint256 interestRateMode, address onBehalfOf)
        external
        returns (uint256);
    function repayWithATokens(address asset, uint256 amount, uint256 interestRateMode) external returns (uint256);
    function borrow(address asset, uint256 amount, uint256 interestRateMode, uint16 referralCode, address onBehalfOf)
        external;
    function setUserUseReserveAsCollateral(address asset, bool useAsCollateral) external;

    // SwapRouter02 / SmartRouter
    function exactInputSingle(ExactInputSingleParams calldata params) external payable returns (uint256);
    function exactOutputSingle(ExactOutputSingleParams calldata params) external payable returns (uint256);
    function exactInput(ExactInputParams calldata params) external payable returns (uint256);
    function exactOutput(ExactOutputParams calldata params) external payable returns (uint256);

    // Venus
    function mint(uint256 amount) external returns (uint256);
    function mint() external payable;
    function redeem(uint256 amount) external returns (uint256);
    function redeemUnderlying(uint256 amount) external returns (uint256);
    function repayBorrow(uint256 amount) external returns (uint256);
    function repayBorrow() external payable;
    function borrow(uint256 amount) external returns (uint256);
    function enterMarkets(address[] calldata markets) external returns (uint256[] memory);
}

/// The GMX V2 ExchangeRouter calls the policy decodes (the gmx-io/sdk 3.4.1 package's
/// ExchangeRouter ABI; the same for these functions in its v2.2.1 ABI, which
/// Arbitrum Sepolia runs, and matching gmx-synthetics' IBaseOrderUtils).
interface IGmxCalls {
    struct CreateOrderParamsAddresses {
        address receiver;
        address cancellationReceiver;
        address callbackContract;
        address uiFeeReceiver;
        address market;
        address initialCollateralToken;
        address[] swapPath;
    }

    struct CreateOrderParamsNumbers {
        uint256 sizeDeltaUsd;
        uint256 initialCollateralDeltaAmount;
        uint256 triggerPrice;
        uint256 acceptablePrice;
        uint256 executionFee;
        uint256 callbackGasLimit;
        uint256 minOutputAmount;
        uint256 validFromTime;
    }

    struct CreateOrderParams {
        CreateOrderParamsAddresses addresses;
        CreateOrderParamsNumbers numbers;
        uint8 orderType;
        uint8 decreasePositionSwapType;
        bool isLong;
        bool shouldUnwrapNativeToken;
        bool autoCancel;
        bytes32 referralCode;
        bytes32[] dataList;
    }

    function sendWnt(address receiver, uint256 amount) external payable;
    function sendTokens(address token, address receiver, uint256 amount) external payable;
    function createOrder(CreateOrderParams calldata params) external payable returns (bytes32);
    function cancelOrder(bytes32 key) external payable;
    function claimFundingFees(address[] memory markets, address[] memory tokens, address receiver)
        external
        payable
        returns (uint256[] memory);
    function claimCollateral(
        address[] memory markets,
        address[] memory tokens,
        uint256[] memory timeKeys,
        address receiver
    ) external payable returns (uint256[] memory);
}

/// Marvii venue policy, version 1 (CLAUDE.md Sections 2 and 9, docs/venues-v1.md).
///
/// The venues are built in (`table`, keyed by chain ID). The passkey's grant,
/// given at install, picks which kinds of venue the session may use, which
/// tokens it may touch with a daily cap for each, and who it may send tokens
/// to. A token not on Marvii's list may be added by the grant: the session may
/// then only `approve` and `transfer` it, and use it with listed venues.
///
/// Where the money goes: every function that names a recipient or beneficiary
/// must name the account, so a session can move the user's money between
/// venues but never out of the account, except by `transfer` to the grant's
/// recipients.
///
/// Approvals are exact: `approve(spender, amount)` is allowed only when the
/// next call is to that spender and takes exactly `amount` of that token. A
/// call that may take less (an exact-output swap, a repay) must be followed
/// later in the batch by `approve(spender, 0)`, so no allowance is left over.
///
/// Daily caps: validation may not read the clock, so the operation must carry
/// a `charge(id, meters, amounts)` call just before the closing touch, listing
/// exactly what the batch spends (and borrows) per token. Validation checks it
/// matches; during execution `charge` adds it to the day's totals and reverts,
/// undoing the whole batch, if a cap would be passed. Days are UTC.
///
/// Venue checkers: the venues added after the first five (kinds above
/// VenueKind.LAST) are decoded by checker contracts the table names
/// (src/checkers/). The policy applies what a checker reports: tokens must be
/// granted, pulls must use the approval just before, meters count toward the
/// day's caps. This keeps the policy under the contract size limit.
///
/// Install data: the inactivity window (4 bytes, see SessionPolicyBase), then
/// `abi.encode(Grant)`. Immutable: a new venue or chain is a new version.
interface IPauseSwitch {
    function paused() external view returns (bool);
}

contract VenuePolicy is SessionPolicyBase {
    string public constant VERSION = "1.0.0";

    uint256 public constant MAX_CAPS = 32;
    uint256 public constant MAX_RECIPIENTS = 16;
    /// The most distinct (meter) entries one operation may charge.
    uint256 internal constant MAX_METERS = 8;
    uint256 internal constant MAX_HOPS = 3;

    /// Meter kinds: what a daily cap counts.
    uint8 public constant SPEND = 1;
    uint8 public constant BORROW = 2;
    /// GMX position size opened, in GMX's 30-decimal USD (meter token: zero).
    uint8 public constant PERP_SIZE = 3;
    /// Not a cap: a checker's call credits this address, which must be a
    /// listed recipient (IVenueChecker.Meter).
    uint8 internal constant CREDIT = 4;

    /// GMX order types the session may create (gmx-synthetics Order.OrderType).
    uint8 internal constant GMX_MARKET_INCREASE = 2;
    uint8 internal constant GMX_LIMIT_INCREASE = 3;
    uint8 internal constant GMX_MARKET_DECREASE = 4;
    uint8 internal constant GMX_LIMIT_DECREASE = 5;
    uint8 internal constant GMX_STOP_LOSS_DECREASE = 6;
    uint256 internal constant GMX_USD_DECIMALS = 30;
    uint256 internal constant BPS = 10_000;

    /// The native coin, in caps and meters.
    address internal constant NATIVE = address(0);

    /// SwapRouter02's recipient flag for "the caller" (Constants.MSG_SENDER).
    address internal constant ROUTER_MSG_SENDER = address(1);

    struct Cap {
        address token;
        uint128 dailySpend;
        uint128 dailyBorrow;
    }

    /// GMX limits (decided 22 December 2026: size and leverage). USD amounts
    /// are GMX's 30-decimal USD.
    struct Perps {
        uint256 maxOrderUsd;
        uint256 dailyUsd;
        /// The highest leverage, in basis points of collateral (50_000 = 5x).
        uint256 maxLeverageBps;
    }

    struct Grant {
        /// Bit `1 << kind` for each VenueKind the session may use (not GMX_ROUTER,
        /// which comes with GMX_EXCHANGE_ROUTER).
        uint256 venues;
        Cap[] caps;
        address[] recipients;
        Perps perps;
    }

    struct StoredCap {
        bool granted;
        bool added;
        uint128 dailySpend;
        uint128 dailyBorrow;
    }

    struct Registered {
        address exchange;
        uint48 at;
    }

    struct Usage {
        uint64 day;
        uint192 amount;
    }

    error InvalidGrant();
    error TooManyCaps();
    error TooManyRecipients();
    error InvalidCap(uint256 index);
    error DuplicateCap(uint256 index);
    error InvalidRecipient(uint256 index);
    error VenueNotGranted(uint256 index, address target);
    error CallNotAllowed(uint256 index, address target, bytes4 selector);
    error TokenNotGranted(uint256 index, address token);
    error NotListed(uint256 index, address token);
    error WrongRecipient(uint256 index);
    error RecipientNotGranted(uint256 index, address to);
    error ApprovalNotUsed(uint256 index);
    error ApprovalMismatch(uint256 index);
    error ApprovalNotReset();
    error InvalidPath(uint256 index);
    error TooManyMeters();
    error OverCap(bytes32 meter, uint256 amount, uint256 cap);
    error MissingCharge();
    error ChargeMismatch();
    error CallAfterCharge(uint256 index);
    error OrderNotAllowed(uint256 index);
    error OverLeverage(uint256 index);
    error CollateralNotStable(uint256 index, address token);
    error SendWithoutOrder();
    error Paused();

    event Charged(bytes32 indexed id, address indexed account, bytes32 indexed meter, uint256 amount, uint256 dayTotal);

    IVenueTable public immutable table;
    /// The emergency switch (MarviiPause). Read in `touch`, during execution:
    /// validation may only read the account's own storage (ERC-7562).
    address public immutable pauseSwitch;

    // Keys hash (id, generation, ...); the account is always the innermost key.
    mapping(bytes32 key => mapping(address account => uint256)) internal venueBits;
    mapping(bytes32 key => mapping(address account => StoredCap)) internal caps;
    mapping(bytes32 key => mapping(address account => bool)) internal recipients;
    mapping(bytes32 key => mapping(address account => Usage)) internal usage;
    mapping(bytes32 key => mapping(address account => Perps)) internal perpsLimits;
    /// Orders the session registered (key: id, generation, order hash).
    mapping(bytes32 key => mapping(address account => Registered)) internal orders;

    // Context.scratch slots
    uint256 private constant PENDING_TOKEN = 0;
    uint256 private constant PENDING_SPENDER = 1;
    uint256 private constant PENDING_AMOUNT = 2;
    uint256 private constant RESET_TOKEN = 3;
    uint256 private constant RESET_SPENDER = 4;
    uint256 private constant CHARGED = 5;

    // Context.memo: [0] the number of meters, then (meter, amount) pairs, then GMX's
    uint256 private constant GMX_COLLATERAL_TOKEN = 1 + 2 * MAX_METERS;
    uint256 private constant GMX_COLLATERAL_AMOUNT = GMX_COLLATERAL_TOKEN + 1;
    /// 1 while tokens or a fee sent to the OrderVault wait for their order.
    uint256 private constant GMX_OPEN = GMX_COLLATERAL_TOKEN + 2;

    constructor(IVenueTable table_, address pauseSwitch_) {
        table = table_;
        pauseSwitch = pauseSwitch_;
    }

    /// While the switch is on, every session operation reverts at its final
    /// touch, so nothing in the batch happens. A switch with no code also
    /// reverts: sessions fail closed.
    function _onTouch(bytes32, address) internal view override {
        if (IPauseSwitch(pauseSwitch).paused()) revert Paused();
    }

    // --- Views for the wallet page and API

    function meterOf(uint8 kind, address token) public pure returns (bytes32) {
        return bytes32((uint256(kind) << 160) | uint256(uint160(token)));
    }

    function grantedVenues(bytes32 id, address account) external view returns (uint256) {
        return venueBits[_key(id, _gen(id, account))][account];
    }

    function capOf(bytes32 id, address account, address token) external view returns (StoredCap memory) {
        return caps[_key(id, _gen(id, account), token)][account];
    }

    function perpsOf(bytes32 id, address account) external view returns (Perps memory) {
        return perpsLimits[_key(id, _gen(id, account))][account];
    }

    function isRecipient(bytes32 id, address account, address to) external view returns (bool) {
        return recipients[_key(id, _gen(id, account), to)][account];
    }

    /// What `account` has charged today (UTC) to `meter` under `id`.
    function usedToday(bytes32 id, address account, bytes32 meter) external view returns (uint256) {
        Usage memory u = usage[_key(id, _gen(id, account), meter)][account];
        return u.day == block.timestamp / 1 days ? u.amount : 0;
    }

    // --- Charging the day's caps (during execution)

    /// Adds what this operation spends to today's totals. Runs as the call just
    /// before the closing touch; validation has checked the list matches the
    /// batch. An account can only charge its own permissions.
    function charge(bytes32 id, bytes32[] calldata meters, uint256[] calldata amounts) external {
        Install memory install = installs[id][msg.sender];
        if (!install.installed) revert NotInstalled(id, msg.sender);
        if (meters.length != amounts.length) revert ChargeMismatch();
        uint64 today = uint64(block.timestamp / 1 days);
        for (uint256 i; i < meters.length; ++i) {
            uint256 cap = _capFor(id, install.generation, msg.sender, meters[i]);
            Usage storage u = usage[_key(id, install.generation, meters[i])][msg.sender];
            uint256 total = (u.day == today ? uint256(u.amount) : 0) + amounts[i];
            if (total > cap) revert OverCap(meters[i], total, cap);
            u.day = today;
            // forge-lint: disable-next-line(unsafe-typecast)
            u.amount = uint192(total);
            emit Charged(id, msg.sender, meters[i], amounts[i], total);
        }
    }

    // --- Install

    function _onInstall(bytes32 id, address account, uint64 generation, bytes calldata data) internal override {
        Grant memory g = abi.decode(data, (Grant));
        uint256 builtIn = ((uint256(1) << (VenueKind.LAST + 1)) - 1) & ~uint256(1) & ~(uint256(1) << VenueKind.GMX_ROUTER);
        for (uint256 k = VenueKind.LAST + 1; k < 256; ++k) {
            if (g.venues & (uint256(1) << k) == 0) continue;
            // forge-lint: disable-next-line(unsafe-typecast)
            (address checker, uint8 grantKind) = table.checker(uint8(k));
            // Only a kind with its own checker is granted; helper kinds (a
            // spender such as Permit2) come with the kind they serve.
            if (checker == address(0) || grantKind != k) revert InvalidGrant();
        }
        if (g.venues & ~builtIn & ((uint256(1) << (VenueKind.LAST + 1)) - 1) != 0) revert InvalidGrant();
        if (g.caps.length > MAX_CAPS) revert TooManyCaps();
        if (g.recipients.length > MAX_RECIPIENTS) revert TooManyRecipients();
        venueBits[_key(id, generation)][account] = g.venues;
        perpsLimits[_key(id, generation)][account] = g.perps;

        address root = _rootValidator(account);
        for (uint256 i; i < g.caps.length; ++i) {
            Cap memory c = g.caps[i];
            StoredCap storage stored = caps[_key(id, generation, c.token)][account];
            if (stored.granted) revert DuplicateCap(i);
            bool added = c.token != NATIVE && !table.isListed(c.token);
            if (added) {
                // An added token is a call target the table doesn't vouch for:
                // never the account, its modules or a venue, and never borrowed.
                (uint8 kind,) = table.venue(c.token);
                if (
                    c.token == account || c.token == address(this) || c.token == root || kind != VenueKind.NONE
                        || c.dailyBorrow != 0
                ) revert InvalidCap(i);
            }
            stored.granted = true;
            stored.added = added;
            stored.dailySpend = c.dailySpend;
            stored.dailyBorrow = c.dailyBorrow;
        }
        for (uint256 i; i < g.recipients.length; ++i) {
            address to = g.recipients[i];
            (uint8 kind,) = table.venue(to);
            if (to == address(0) || to == account || to == address(this) || kind != VenueKind.NONE) {
                revert InvalidRecipient(i);
            }
            recipients[_key(id, generation, to)][account] = true;
        }
    }

    // --- Checks (during validation)

    function _memoSize() internal pure override returns (uint256) {
        return GMX_OPEN + 1;
    }

    function _checkValueCall(Context memory ctx, uint256 index, address target, uint256 value, bytes calldata data)
        internal
        view
        override
    {
        bool expecting = _begin(ctx, index);
        if (expecting) revert ApprovalNotUsed(index);
        bytes4 sel = _selector(data);
        uint8 kind = _venue(ctx, index, target);
        if (kind == VenueKind.WRAPPER && sel == IVenueCalls.deposit.selector && data.length == 4) {
            // Wrapping keeps the value in the account.
            return;
        }
        if (kind == VenueKind.GMX_EXCHANGE_ROUTER && sel == IGmxCalls.sendWnt.selector && data.length == 68) {
            // The execution fee: wrapped by GMX and sent to the OrderVault.
            (address receiver, uint256 amount) = abi.decode(data[4:], (address, uint256));
            (,, address orderVault) = table.gmx();
            if (receiver != orderVault || amount != value) revert WrongRecipient(index);
            _requireGranted(ctx, index, NATIVE);
            _meter(ctx, SPEND, NATIVE, value);
            ctx.memo[GMX_OPEN] = 1;
            return;
        }
        if (_isModule(kind)) {
            _checkModule(ctx, index, target, kind, value, data, false);
            return;
        }
        revert CallNotAllowed(index, target, sel);
    }

    function _checkPolicyCall(Context memory ctx, uint256 index, bytes calldata data)
        internal
        view
        override
        returns (bool)
    {
        bytes4 sel = _selector(data);
        if (sel == this.registerOrders.selector) {
            _checkOrders(ctx, index, data);
            return true;
        }
        if (sel == this.cancelOrders.selector) {
            if (_begin(ctx, index)) revert ApprovalNotUsed(index);
            (bytes32 cid,) = abi.decode(data[4:], (bytes32, bytes32[]));
            if (cid != ctx.id) revert CallNotAllowed(index, address(this), sel);
            return true;
        }
        if (sel != this.charge.selector) return false;
        if (_begin(ctx, index)) revert ApprovalNotUsed(index);
        (bytes32 id, bytes32[] memory meters, uint256[] memory amounts) =
            abi.decode(data[4:], (bytes32, bytes32[], uint256[]));
        uint256 n = ctx.memo[0];
        if (id != ctx.id || meters.length != n || amounts.length != n) revert ChargeMismatch();
        for (uint256 i; i < n; ++i) {
            if (meters[i] != bytes32(ctx.memo[1 + 2 * i]) || amounts[i] != ctx.memo[2 + 2 * i]) {
                revert ChargeMismatch();
            }
        }
        ctx.scratch[CHARGED] = 1;
        return true;
    }

    function _afterChecks(Context memory ctx) internal pure override {
        if (ctx.scratch[PENDING_TOKEN] != 0) revert ApprovalNotUsed(type(uint256).max);
        if (ctx.scratch[RESET_TOKEN] != 0) revert ApprovalNotReset();
        if (ctx.memo[0] != 0 && ctx.scratch[CHARGED] == 0) revert MissingCharge();
        if (ctx.memo[GMX_OPEN] != 0) revert SendWithoutOrder();
    }

    function _checkCall(Context memory ctx, uint256 index, address target, bytes calldata data) internal view override {
        bool expecting = _begin(ctx, index);
        bytes4 sel = _selector(data);

        // ERC-20 calls on a token the grant includes (listed or added).
        if (target != NATIVE && sel == IVenueCalls.transferWithMemo.selector && _cap(ctx, target).granted) {
            if (expecting) revert ApprovalNotUsed(index);
            if (data.length != 100) revert CallNotAllowed(index, target, sel);
            (address to, uint256 amount,) = abi.decode(data[4:], (address, uint256, bytes32));
            _checkTransfer(ctx, index, target, to, amount);
            return;
        }
        if (
            target != NATIVE && (sel == IVenueCalls.approve.selector || sel == IVenueCalls.transfer.selector)
                && _cap(ctx, target).granted
        ) {
            if (expecting) revert ApprovalNotUsed(index);
            if (data.length != 68) revert CallNotAllowed(index, target, sel);
            (address who, uint256 amount) = abi.decode(data[4:], (address, uint256));
            if (sel == IVenueCalls.approve.selector) _checkApprove(ctx, index, target, who, amount);
            else _checkTransfer(ctx, index, target, who, amount);
            return;
        }

        uint8 kind = _venue(ctx, index, target);
        if (_isModule(kind)) {
            _checkModule(ctx, index, target, kind, 0, data, expecting);
            return;
        }
        if (kind == VenueKind.WRAPPER) {
            if (sel != bytes4(keccak256("withdraw(uint256)")) || data.length != 36) {
                revert CallNotAllowed(index, target, sel);
            }
        } else if (kind == VenueKind.AAVE_POOL) {
            _checkAave(ctx, index, target, sel, data);
        } else if (kind == VenueKind.V3_ROUTER) {
            _checkSwap(ctx, index, target, sel, data);
        } else if (kind == VenueKind.GMX_EXCHANGE_ROUTER) {
            _checkGmx(ctx, index, target, sel, data);
        } else {
            revert CallNotAllowed(index, target, sel);
        }
        if (expecting && ctx.scratch[PENDING_TOKEN] != 0) revert ApprovalNotUsed(index);
    }

    // --- ERC-20

    function _checkApprove(Context memory ctx, uint256 index, address token, address spender, uint256 amount)
        private
        view
    {
        if (amount == 0) {
            // Always allowed; clears a reset the batch owes.
            if (ctx.scratch[RESET_TOKEN] == uint160(token) && ctx.scratch[RESET_SPENDER] == uint160(spender)) {
                ctx.scratch[RESET_TOKEN] = 0;
                ctx.scratch[RESET_SPENDER] = 0;
            }
            return;
        }
        (uint8 kind,) = table.venue(spender);
        // GMX takes approvals through its Router, granted with the ExchangeRouter.
        if (kind == VenueKind.GMX_ROUTER) kind = VenueKind.GMX_EXCHANGE_ROUTER;
        else if (kind > VenueKind.LAST) kind = _grantKind(kind);
        if (kind == VenueKind.NONE || venueBits[_key(ctx.id, ctx.generation)][ctx.account] & (uint256(1) << kind) == 0)
        {
            revert VenueNotGranted(index, spender);
        }
        ctx.scratch[PENDING_TOKEN] = uint160(token);
        ctx.scratch[PENDING_SPENDER] = uint160(spender);
        ctx.scratch[PENDING_AMOUNT] = amount;
    }

    function _checkTransfer(Context memory ctx, uint256 index, address token, address to, uint256 amount) private view {
        _requireRecipient(ctx, index, to);
        _meter(ctx, SPEND, token, amount);
    }

    function _requireRecipient(Context memory ctx, uint256 index, address to) private view {
        if (!recipients[_key(ctx.id, ctx.generation, to)][ctx.account]) revert RecipientNotGranted(index, to);
    }

    // --- Aave V3

    function _checkAave(Context memory ctx, uint256 index, address pool, bytes4 sel, bytes calldata data) private view {
        bytes calldata args = data[4:];
        if (sel == IVenueCalls.supply.selector) {
            (address asset, uint256 amount, address onBehalfOf,) = abi.decode(args, (address, uint256, address, uint16));
            if (onBehalfOf != ctx.account) revert WrongRecipient(index);
            _requireGranted(ctx, index, asset);
            _pull(ctx, index, pool, asset, amount, true);
            _meter(ctx, SPEND, asset, amount);
        } else if (sel == bytes4(keccak256("withdraw(address,uint256,address)"))) {
            (,, address to) = abi.decode(args, (address, uint256, address));
            if (to != ctx.account) revert WrongRecipient(index);
        } else if (sel == IVenueCalls.repay.selector) {
            (address asset, uint256 amount,, address onBehalfOf) =
                abi.decode(args, (address, uint256, uint256, address));
            if (onBehalfOf != ctx.account) revert WrongRecipient(index);
            _requireGranted(ctx, index, asset);
            // Aave takes at most the debt, so the allowance may not be used up.
            _pull(ctx, index, pool, asset, amount, false);
        } else if (sel == IVenueCalls.repayWithATokens.selector) {
            // Always the caller's own debt, paid from its own aTokens.
            abi.decode(args, (address, uint256, uint256));
        } else if (sel == bytes4(keccak256("borrow(address,uint256,uint256,uint16,address)"))) {
            (address asset, uint256 amount,,, address onBehalfOf) =
                abi.decode(args, (address, uint256, uint256, uint16, address));
            if (onBehalfOf != ctx.account) revert WrongRecipient(index);
            _requireListed(ctx, index, asset);
            _meter(ctx, BORROW, asset, amount);
        } else if (sel == IVenueCalls.setUserUseReserveAsCollateral.selector) {
            (address asset, bool useAsCollateral) = abi.decode(args, (address, bool));
            // Turning collateral off can bring a loan closer to liquidation: passkey only.
            if (!useAsCollateral) revert CallNotAllowed(index, pool, sel);
            _requireGranted(ctx, index, asset);
        } else {
            revert CallNotAllowed(index, pool, sel);
        }
    }

    // --- SwapRouter02 / SmartRouter

    function _checkSwap(Context memory ctx, uint256 index, address router, bytes4 sel, bytes calldata data)
        private
        view
    {
        bytes calldata args = data[4:];
        if (sel == IVenueCalls.exactInputSingle.selector) {
            IVenueCalls.ExactInputSingleParams memory p = abi.decode(args, (IVenueCalls.ExactInputSingleParams));
            _swapCommon(ctx, index, p.recipient, p.tokenIn, p.tokenOut);
            _pull(ctx, index, router, p.tokenIn, p.amountIn, true);
            _meter(ctx, SPEND, p.tokenIn, p.amountIn);
        } else if (sel == IVenueCalls.exactOutputSingle.selector) {
            IVenueCalls.ExactOutputSingleParams memory p = abi.decode(args, (IVenueCalls.ExactOutputSingleParams));
            _swapCommon(ctx, index, p.recipient, p.tokenIn, p.tokenOut);
            _pull(ctx, index, router, p.tokenIn, p.amountInMaximum, false);
            _meter(ctx, SPEND, p.tokenIn, p.amountInMaximum);
        } else if (sel == IVenueCalls.exactInput.selector) {
            IVenueCalls.ExactInputParams memory p = abi.decode(args, (IVenueCalls.ExactInputParams));
            (address first, address last) = _checkPath(ctx, index, p.path);
            _swapCommon(ctx, index, p.recipient, first, last);
            _pull(ctx, index, router, first, p.amountIn, true);
            _meter(ctx, SPEND, first, p.amountIn);
        } else if (sel == IVenueCalls.exactOutput.selector) {
            IVenueCalls.ExactOutputParams memory p = abi.decode(args, (IVenueCalls.ExactOutputParams));
            // The path is reversed: it starts with the output token.
            (address out, address tokenIn) = _checkPath(ctx, index, p.path);
            _swapCommon(ctx, index, p.recipient, tokenIn, out);
            _pull(ctx, index, router, tokenIn, p.amountInMaximum, false);
            _meter(ctx, SPEND, tokenIn, p.amountInMaximum);
        } else {
            revert CallNotAllowed(index, router, sel);
        }
    }

    function _swapCommon(Context memory ctx, uint256 index, address recipient, address tokenIn, address tokenOut)
        private
        view
    {
        if (recipient != ctx.account && recipient != ROUTER_MSG_SENDER) revert WrongRecipient(index);
        _requireGranted(ctx, index, tokenIn);
        _requireGranted(ctx, index, tokenOut);
    }

    /// A V3 path is token (20 bytes), then fee (3) and token (20) per hop.
    /// Every token on it must be granted, so a swap can't route through a
    /// token the passkey didn't approve.
    function _checkPath(Context memory ctx, uint256 index, bytes memory path)
        private
        view
        returns (address first, address last)
    {
        uint256 len = path.length;
        if (len < 43 || (len - 20) % 23 != 0 || (len - 20) / 23 > MAX_HOPS) revert InvalidPath(index);
        for (uint256 offset; offset < len; offset += 23) {
            address token;
            assembly {
                token := shr(96, mload(add(add(path, 32), offset)))
            }
            _requireGranted(ctx, index, token);
            if (offset == 0) first = token;
            last = token;
        }
    }

    // --- GMX V2 ExchangeRouter
    //
    // A GMX trade is: send the execution fee (sendWnt) and the collateral
    // (sendTokens) to the OrderVault, then createOrder, all in this batch;
    // tokens left in the vault without an order could be taken by anyone's next
    // order. GMX keepers execute the order later.
    //
    // Size and leverage: the policy can't read prices, so collateral must be a
    // stablecoin from the table, valued at face value. An increase order's
    // collateral is what this batch sent to the OrderVault (GMX ignores the
    // order's own number for increases), and its size must be within the
    // per-order cap and the highest leverage times that collateral, so the
    // position stays within the ratio too. A decrease that takes collateral out
    // must close at least the highest leverage times what it takes. Losses can
    // still raise a position's real leverage: that is GMX's liquidation risk.

    function _checkGmx(Context memory ctx, uint256 index, address exchangeRouter, bytes4 sel, bytes calldata data)
        private
        view
    {
        (, address gmxRouter, address orderVault) = table.gmx();
        if (sel == IGmxCalls.sendTokens.selector) {
            (address token, address receiver, uint256 amount) = abi.decode(data[4:], (address, address, uint256));
            if (receiver != orderVault) revert WrongRecipient(index);
            if (table.gmxStableDecimals(token) == 0) revert CollateralNotStable(index, token);
            _requireGranted(ctx, index, token);
            uint256 held = ctx.memo[GMX_COLLATERAL_TOKEN];
            if (held != 0 && held != uint160(token)) revert OrderNotAllowed(index);
            _pull(ctx, index, gmxRouter, token, amount, true);
            _meter(ctx, SPEND, token, amount);
            ctx.memo[GMX_COLLATERAL_TOKEN] = uint160(token);
            ctx.memo[GMX_COLLATERAL_AMOUNT] += amount;
            ctx.memo[GMX_OPEN] = 1;
        } else if (sel == IGmxCalls.createOrder.selector) {
            IGmxCalls.CreateOrderParams memory p = abi.decode(data[4:], (IGmxCalls.CreateOrderParams));
            _checkOrder(ctx, index, p);
        } else if (sel == IGmxCalls.cancelOrder.selector) {
            // Refunds go to the order's own receivers, which createOrder pinned to the account.
            if (data.length != 36) revert CallNotAllowed(index, exchangeRouter, sel);
        } else if (sel == IGmxCalls.claimFundingFees.selector) {
            (address[] memory markets,, address receiver) = abi.decode(data[4:], (address[], address[], address));
            if (receiver != ctx.account) revert WrongRecipient(index);
            _requireMarkets(index, markets);
        } else if (sel == IGmxCalls.claimCollateral.selector) {
            (address[] memory markets,,, address receiver) =
                abi.decode(data[4:], (address[], address[], uint256[], address));
            if (receiver != ctx.account) revert WrongRecipient(index);
            _requireMarkets(index, markets);
        } else {
            // Refused: multicall, makeExternalCalls, sendNativeToken, updateOrder (it
            // could raise an order's size past the leverage the policy checked),
            // deposits, withdrawals, shifts, TWAP orders and the rest.
            revert CallNotAllowed(index, exchangeRouter, sel);
        }
    }

    function _checkOrder(Context memory ctx, uint256 index, IGmxCalls.CreateOrderParams memory p) private view {
        IGmxCalls.CreateOrderParamsAddresses memory a = p.addresses;
        if (a.receiver != ctx.account) revert WrongRecipient(index);
        // Zero means "the order's account", which is the account.
        if (a.cancellationReceiver != ctx.account && a.cancellationReceiver != address(0)) {
            revert WrongRecipient(index);
        }
        if (a.callbackContract != address(0) || a.uiFeeReceiver != address(0) || p.numbers.callbackGasLimit != 0) {
            revert OrderNotAllowed(index);
        }
        if (!table.isGmxMarket(a.market) || a.swapPath.length != 0) revert OrderNotAllowed(index);
        if (ctx.memo[GMX_OPEN] == 0) revert OrderNotAllowed(index); // no execution fee sent

        Perps memory limits = perpsLimits[_key(ctx.id, ctx.generation)][ctx.account];
        uint256 size = p.numbers.sizeDeltaUsd;
        uint8 orderType = p.orderType;
        if (orderType == GMX_MARKET_INCREASE || orderType == GMX_LIMIT_INCREASE) {
            uint256 amount = ctx.memo[GMX_COLLATERAL_AMOUNT];
            if (amount == 0 || ctx.memo[GMX_COLLATERAL_TOKEN] != uint160(a.initialCollateralToken)) {
                revert OrderNotAllowed(index);
            }
            uint256 collateralUsd = _usd(index, a.initialCollateralToken, amount);
            if (size > limits.maxOrderUsd) revert OverCap(meterOf(PERP_SIZE, address(0)), size, limits.maxOrderUsd);
            if (size * BPS > limits.maxLeverageBps * collateralUsd) revert OverLeverage(index);
            _meter(ctx, PERP_SIZE, address(0), size);
        } else if (
            orderType == GMX_MARKET_DECREASE || orderType == GMX_LIMIT_DECREASE || orderType == GMX_STOP_LOSS_DECREASE
        ) {
            if (ctx.memo[GMX_COLLATERAL_AMOUNT] != 0) revert OrderNotAllowed(index);
            uint256 removed = p.numbers.initialCollateralDeltaAmount;
            if (removed != 0) {
                uint256 removedUsd = _usd(index, a.initialCollateralToken, removed);
                if (size * BPS < limits.maxLeverageBps * removedUsd) revert OverLeverage(index);
            }
        } else {
            // Swaps, stop-increase and the rest.
            revert OrderNotAllowed(index);
        }
        ctx.memo[GMX_COLLATERAL_TOKEN] = 0;
        ctx.memo[GMX_COLLATERAL_AMOUNT] = 0;
        ctx.memo[GMX_OPEN] = 0;
    }

    /// A stablecoin amount at face value, in GMX's 30-decimal USD.
    function _usd(uint256 index, address token, uint256 amount) private view returns (uint256) {
        uint8 decimals = table.gmxStableDecimals(token);
        if (decimals == 0) revert CollateralNotStable(index, token);
        return amount * 10 ** (GMX_USD_DECIMALS - decimals);
    }

    function _requireMarkets(uint256 index, address[] memory markets) private view {
        for (uint256 i; i < markets.length; ++i) {
            if (!table.isGmxMarket(markets[i])) revert OrderNotAllowed(index);
        }
    }

    // --- Signed orders (ERC-1271; OrderChecker explains the order budget)

    /// An order stays fillable this long after it is registered.
    uint256 internal constant ORDER_MAX_AGE = 7 days;
    uint256 internal constant MAX_ORDERS = 8;

    event OrderRegistered(bytes32 indexed id, address indexed account, address exchange, bytes32 hash);

    /// Registers orders the session key signs for `exchange`. Validation has
    /// checked each one and counted its spend; this records them.
    function registerOrders(bytes32 id, address exchange, bytes[] calldata list) external {
        Install memory install = installs[id][msg.sender];
        if (!install.installed) revert NotInstalled(id, msg.sender);
        (uint8 kind,) = table.venue(exchange);
        (address checker,) = table.checker(kind);
        for (uint256 i; i < list.length; ++i) {
            (bytes32 hash,,) = IOrderChecker(checker).checkOrder(msg.sender, exchange, kind, list[i]);
            orders[_key(id, install.generation, hash)][msg.sender] = Registered(exchange, uint48(block.timestamp));
            emit OrderRegistered(id, msg.sender, exchange, hash);
        }
    }

    /// Stops registered orders from being filled.
    function cancelOrders(bytes32 id, bytes32[] calldata hashes) external {
        uint64 generation = _gen(id, msg.sender);
        for (uint256 i; i < hashes.length; ++i) {
            delete orders[_key(id, generation, hashes[i])][msg.sender];
        }
    }

    /// An exchange (`sender`) asks the account whether the session key's
    /// signature on order `hash` is valid: only a registered order, for that
    /// exchange, not older than ORDER_MAX_AGE, while the session is live.
    function checkSignaturePolicy(bytes32 id, address sender, bytes32 hash, bytes calldata)
        external
        view
        override
        returns (uint256)
    {
        Install memory install = installs[id][msg.sender];
        Registered memory r = orders[_key(id, install.generation, hash)][msg.sender];
        if (
            !install.installed || install.lastUsed == 0 || r.exchange != sender
                || block.timestamp > uint256(r.at) + ORDER_MAX_AGE
                // The switch stops fills of orders already registered: an
                // exchange's ERC-1271 check is a plain call, not 4337 validation.
                || IPauseSwitch(pauseSwitch).paused()
        ) return SIG_VALIDATION_FAILED_UINT;
        return uint256(install.lastUsed + install.window) << 160;
    }

    function _checkOrders(Context memory ctx, uint256 index, bytes calldata data) private view {
        if (_begin(ctx, index)) revert ApprovalNotUsed(index);
        (bytes32 id, address exchange, bytes[] memory list) = abi.decode(data[4:], (bytes32, address, bytes[]));
        if (id != ctx.id || list.length == 0 || list.length > MAX_ORDERS) revert CallNotAllowed(index, exchange, 0);
        uint8 kind = _venue(ctx, index, exchange);
        (address checker,) = table.checker(kind);
        if (kind <= VenueKind.LAST || checker == address(0)) revert CallNotAllowed(index, exchange, 0);
        for (uint256 i; i < list.length; ++i) {
            (, address token, uint256 amount) = IOrderChecker(checker).checkOrder(ctx.account, exchange, kind, list[i]);
            _requireGranted(ctx, index, token);
            _meter(ctx, SPEND, token, amount);
        }
    }

    // --- Venue checkers

    function _checkModule(
        Context memory ctx,
        uint256 index,
        address target,
        uint8 kind,
        uint256 value,
        bytes calldata data,
        bool expecting
    ) private view {
        (address checker,) = table.checker(kind);
        if (checker == address(0)) revert CallNotAllowed(index, target, _selector(data));
        Perps memory p = perpsLimits[_key(ctx.id, ctx.generation)][ctx.account];
        IVenueChecker.Effects memory e = IVenueChecker(checker).check(
            index,
            ctx.account,
            target,
            kind,
            value,
            data,
            IVenueChecker.Perps(p.maxOrderUsd, p.dailyUsd, p.maxLeverageBps)
        );
        for (uint256 i; i < e.tokens.length; ++i) {
            _requireGranted(ctx, index, e.tokens[i]);
        }
        for (uint256 i; i < e.listed.length; ++i) {
            _requireListed(ctx, index, e.listed[i]);
        }
        for (uint256 i; i < e.pulls.length; ++i) {
            IVenueChecker.Pull memory pl = e.pulls[i];
            _pull(ctx, index, pl.spender, pl.token, pl.amount, pl.exact);
        }
        for (uint256 i; i < e.meters.length; ++i) {
            IVenueChecker.Meter memory m = e.meters[i];
            if (m.kind == CREDIT) {
                _requireRecipient(ctx, index, m.token);
                continue;
            }
            if (m.kind != SPEND && m.kind != BORROW && m.kind != PERP_SIZE) revert CallNotAllowed(index, target, 0);
            _meter(ctx, m.kind, m.kind == PERP_SIZE ? address(0) : m.token, m.amount);
        }
        if (expecting && ctx.scratch[PENDING_TOKEN] != 0) revert ApprovalNotUsed(index);
        if (e.approval.token != address(0)) {
            _requireGranted(ctx, index, e.approval.token);
            _checkApprove(ctx, index, e.approval.token, e.approval.spender, e.approval.amount);
        }
    }

    /// Kinds a checker decodes: those above VenueKind.LAST, and Venus.
    function _isModule(uint8 kind) private pure returns (bool) {
        return kind > VenueKind.LAST || (kind >= VenueKind.VENUS_MARKET && kind <= VenueKind.VENUS_COMPTROLLER);
    }

    function _grantKind(uint8 kind) private view returns (uint8 grantKind) {
        (, grantKind) = table.checker(kind);
    }

    // --- Shared rules

    /// Starts a call's checks: no call may follow the charge, and returns
    /// whether an approval from the previous call is waiting to be used.
    function _begin(Context memory ctx, uint256 index) private pure returns (bool) {
        if (ctx.scratch[CHARGED] != 0) revert CallAfterCharge(index);
        return ctx.scratch[PENDING_TOKEN] != 0;
    }

    /// The call makes `spender` take up to `amount` of `token` from the
    /// account. If the previous call approved, it must be this exact spend.
    function _pull(Context memory ctx, uint256 index, address spender, address token, uint256 amount, bool exact)
        private
        pure
    {
        if (ctx.scratch[PENDING_TOKEN] == 0) return; // an allowance the passkey set
        if (
            ctx.scratch[PENDING_TOKEN] != uint160(token) || ctx.scratch[PENDING_SPENDER] != uint160(spender)
                || ctx.scratch[PENDING_AMOUNT] != amount
        ) revert ApprovalMismatch(index);
        ctx.scratch[PENDING_TOKEN] = 0;
        ctx.scratch[PENDING_SPENDER] = 0;
        ctx.scratch[PENDING_AMOUNT] = 0;
        if (!exact) {
            if (ctx.scratch[RESET_TOKEN] != 0) revert ApprovalNotReset();
            ctx.scratch[RESET_TOKEN] = uint160(token);
            ctx.scratch[RESET_SPENDER] = uint160(spender);
        }
    }

    /// Adds `amount` to the operation's total for (kind, token), checked
    /// against the cap here so an operation over the cap fails early.
    function _meter(Context memory ctx, uint8 kind, address token, uint256 amount) private view {
        if (amount == 0) return;
        bytes32 m = meterOf(kind, token);
        uint256 n = ctx.memo[0];
        uint256 i;
        while (i < n && bytes32(ctx.memo[1 + 2 * i]) != m) ++i;
        if (i == n) {
            if (n == MAX_METERS) revert TooManyMeters();
            ctx.memo[0] = n + 1;
            ctx.memo[1 + 2 * i] = uint256(m);
        }
        uint256 total = ctx.memo[2 + 2 * i] + amount;
        uint256 cap = _capFor(ctx.id, ctx.generation, ctx.account, m);
        if (total > cap) revert OverCap(m, total, cap);
        ctx.memo[2 + 2 * i] = total;
    }

    function _capFor(bytes32 id, uint64 generation, address account, bytes32 m) private view returns (uint256) {
        // forge-lint: disable-next-line(unsafe-typecast)
        address token = address(uint160(uint256(m)));
        uint256 kind = uint256(m) >> 160;
        if (kind == PERP_SIZE) return perpsLimits[_key(id, generation)][account].dailyUsd;
        StoredCap memory c = caps[_key(id, generation, token)][account];
        if (!c.granted) return 0;
        if (kind == SPEND) return c.dailySpend;
        if (kind == BORROW) return c.dailyBorrow;
        return 0;
    }

    function _venue(Context memory ctx, uint256 index, address target) private view returns (uint8 kind) {
        (kind,) = table.venue(target);
        if (kind == VenueKind.NONE) revert CallNotAllowed(index, target, bytes4(0));
        uint8 grantKind = kind > VenueKind.LAST ? _grantKind(kind) : kind;
        if (grantKind == VenueKind.NONE || venueBits[_key(ctx.id, ctx.generation)][ctx.account] & (uint256(1) << grantKind) == 0) {
            revert VenueNotGranted(index, target);
        }
    }

    function _cap(Context memory ctx, address token) private view returns (StoredCap memory) {
        return caps[_key(ctx.id, ctx.generation, token)][ctx.account];
    }

    function _requireGranted(Context memory ctx, uint256 index, address token) private view {
        if (!_cap(ctx, token).granted) revert TokenNotGranted(index, token);
    }

    /// Borrowing is for listed assets only.
    function _requireListed(Context memory ctx, uint256 index, address token) private view {
        StoredCap memory c = _cap(ctx, token);
        if (!c.granted) revert TokenNotGranted(index, token);
        if (c.added) revert NotListed(index, token);
    }

    function _selector(bytes calldata data) private pure returns (bytes4) {
        return data.length >= 4 ? bytes4(data[0:4]) : bytes4(0);
    }

    function _rootValidator(address account) private view returns (address) {
        bytes21 root = ValidationId.unwrap(IKernelView(account).rootValidator());
        // forge-lint: disable-next-line(unsafe-typecast)
        return root[0] == 0x01 ? address(bytes20(root << 8)) : address(0);
    }

    function _gen(bytes32 id, address account) private view returns (uint64) {
        Install memory install = installs[id][account];
        return install.installed ? install.generation : 0;
    }

    function _key(bytes32 id, uint64 generation) private pure returns (bytes32) {
        return keccak256(abi.encode(id, generation));
    }

    function _key(bytes32 id, uint64 generation, address who) private pure returns (bytes32) {
        return keccak256(abi.encode(id, generation, who));
    }

    function _key(bytes32 id, uint64 generation, bytes32 meter) private pure returns (bytes32) {
        return keccak256(abi.encode(id, generation, meter));
    }
}
