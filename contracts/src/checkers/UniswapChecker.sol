// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {CheckerBase} from "./CheckerBase.sol";
import {VenueKind} from "../VenueTable.sol";

/// Uniswap's Universal Router 2.0 and Permit2 (docs/venues-evm.md, section 2
/// finding 3). Command codes, input layouts and V4 actions are from the
/// router's verified source (Commands.sol, Dispatcher.sol, V4Router.sol,
/// Actions.sol, ActionConstants.sol).
///
/// The router runs a plan of commands. The checker decodes every command and
/// allows only these, without the allow-revert flag:
///   - V3 and V2 swaps, exact input or output, paid by the account or from
///     what an earlier command left in the router;
///   - WRAP_ETH into the router (the native coin sent with the call), and
///     UNWRAP_WETH or SWEEP back to the account;
///   - V4_SWAP with exactly one swap action, then SETTLE_ALL of its input
///     and TAKE_ALL of its output, on pools without hooks.
/// Every output goes to the account. Anything a command leaves in the router
/// must be swept back to the account before the plan ends, so nothing is left
/// for the next caller to take. Every token on a path must be granted.
///
/// Permit2: a session key may only call `approve(token, router, amount, 0)`,
/// for this chain's router. Expiration 0 is Permit2's "this block only", so
/// no allowance outlives the operation even without reading the clock.
contract UniswapChecker is CheckerBase {
    string public constant VERSION = "1.0.0";

    address internal constant MSG_SENDER = address(1);
    address internal constant ADDRESS_THIS = address(2);
    uint256 internal constant CONTRACT_BALANCE = 1 << 255;
    uint256 internal constant MAX_COMMANDS = 6;
    uint256 internal constant MAX_HOPS = 3;
    uint256 internal constant MAX_OWED = 4;

    // Commands
    uint8 internal constant V3_SWAP_EXACT_IN = 0x00;
    uint8 internal constant V3_SWAP_EXACT_OUT = 0x01;
    uint8 internal constant SWEEP = 0x04;
    uint8 internal constant V2_SWAP_EXACT_IN = 0x08;
    uint8 internal constant V2_SWAP_EXACT_OUT = 0x09;
    uint8 internal constant WRAP_ETH = 0x0b;
    uint8 internal constant UNWRAP_WETH = 0x0c;
    uint8 internal constant V4_SWAP = 0x10;

    // V4 actions
    uint8 internal constant SWAP_EXACT_IN_SINGLE = 0x06;
    uint8 internal constant SWAP_EXACT_IN = 0x07;
    uint8 internal constant SWAP_EXACT_OUT_SINGLE = 0x08;
    uint8 internal constant SWAP_EXACT_OUT = 0x09;
    uint8 internal constant SETTLE_ALL = 0x0c;
    uint8 internal constant TAKE_ALL = 0x0f;

    address public constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    struct PathKey {
        address intermediateCurrency;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
        bytes hookData;
    }

    struct V4Single {
        PoolKey poolKey;
        bool zeroForOne;
        uint128 amount;
        uint128 limit;
        bytes hookData;
    }

    struct V4Multi {
        address currency;
        PathKey[] path;
        uint128 amount;
        uint128 limit;
    }

    /// What the plan has done so far.
    struct Plan {
        uint256 index;
        address account;
        address router;
        address weth;
        uint256 value;
        bool wrapped;
        /// Tokens left in the router that must go back to the account.
        address[] owed;
        uint256 nOwed;
        Effects e;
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
        if (kind == VenueKind.PERMIT2) return _permit2(index, target, value, data);
        if (kind != VenueKind.UNIVERSAL_ROUTER) _deny(index, target, data);
        address weth = routerWeth(target);
        if (weth == address(0)) revert NotListed(index, target);

        bytes4 sel = _sel(data);
        bytes memory commands;
        bytes[] memory inputs;
        if (sel == 0x3593564c) {
            (commands, inputs,) = abi.decode(data[4:], (bytes, bytes[], uint256));
        } else if (sel == 0x24856bc3) {
            (commands, inputs) = abi.decode(data[4:], (bytes, bytes[]));
        } else {
            _deny(index, target, data);
        }
        if (commands.length == 0 || commands.length > MAX_COMMANDS || commands.length != inputs.length) {
            revert CallNotAllowed(index, target, sel);
        }

        Plan memory p;
        p.index = index;
        p.account = account;
        p.router = target;
        p.weth = weth;
        p.value = value;
        p.owed = new address[](MAX_OWED);
        p.e = value != 0 ? _spendNative(value) : _empty();
        for (uint256 i; i < commands.length; ++i) {
            // The allow-revert flag (0x80) and anything else unknown is refused.
            _command(p, uint8(commands[i]), inputs[i]);
        }
        if (p.nOwed != 0) revert CallNotAllowed(index, target, sel);
        // The native coin sent must have been wrapped by the plan.
        if (value != 0 && !p.wrapped) revert CallNotAllowed(index, target, sel);
        return p.e;
    }

    function _command(Plan memory p, uint8 command, bytes memory input) private pure {
        if (command == V3_SWAP_EXACT_IN || command == V3_SWAP_EXACT_OUT) {
            (address recipient, uint256 a, uint256 b, bytes memory path, bool payerIsUser) =
                abi.decode(input, (address, uint256, uint256, bytes, bool));
            address[] memory tokens = _v3Path(p.index, path);
            bool exactIn = command == V3_SWAP_EXACT_IN;
            // An exact-output path is reversed: it starts with the output token.
            address tokenIn = exactIn ? tokens[0] : tokens[tokens.length - 1];
            address tokenOut = exactIn ? tokens[tokens.length - 1] : tokens[0];
            _swap(p, recipient, tokenIn, tokenOut, exactIn ? a : b, exactIn, payerIsUser, tokens);
        } else if (command == V2_SWAP_EXACT_IN || command == V2_SWAP_EXACT_OUT) {
            (address recipient, uint256 a, uint256 b, address[] memory path, bool payerIsUser) =
                abi.decode(input, (address, uint256, uint256, address[], bool));
            if (path.length < 2 || path.length > MAX_HOPS + 1) revert CallNotAllowed(p.index, p.router, 0);
            bool exactIn = command == V2_SWAP_EXACT_IN;
            _swap(p, recipient, path[0], path[path.length - 1], exactIn ? a : b, exactIn, payerIsUser, path);
        } else if (command == WRAP_ETH) {
            // Only the value sent with this call, into the router, once.
            (address recipient, uint256 amount) = abi.decode(input, (address, uint256));
            if (recipient != ADDRESS_THIS || p.wrapped || p.value == 0) revert CallNotAllowed(p.index, p.router, 0);
            if (amount != p.value && amount != CONTRACT_BALANCE) revert CallNotAllowed(p.index, p.router, 0);
            p.wrapped = true;
            _owe(p, p.weth);
        } else if (command == UNWRAP_WETH) {
            (address recipient,) = abi.decode(input, (address, uint256));
            _toAccount(p, recipient);
            _settleOwed(p, p.weth);
            p.e = _also(p.e, NATIVE);
        } else if (command == SWEEP) {
            (address token, address recipient,) = abi.decode(input, (address, address, uint256));
            _toAccount(p, recipient);
            _settleOwed(p, token);
        } else if (command == V4_SWAP) {
            _v4(p, input);
        } else {
            // Refused: TRANSFER, PAY_PORTION, Permit2 commands (permits are
            // signatures, which session keys never make), balance checks,
            // position managers, pool initialization and sub-plans.
            revert CallNotAllowed(p.index, p.router, bytes4(uint32(command)));
        }
    }

    function _swap(
        Plan memory p,
        address recipient,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        bool exactIn,
        bool payerIsUser,
        address[] memory tokens
    ) private pure {
        for (uint256 i; i < tokens.length; ++i) {
            p.e = _also(p.e, tokens[i]);
        }
        if (payerIsUser) {
            if (amountIn == CONTRACT_BALANCE) revert CallNotAllowed(p.index, p.router, 0);
            p.e = _addPull(p.e, Pull(p.router, tokenIn, amountIn, exactIn));
            p.e = _addMeter(p.e, Meter(SPEND, tokenIn, amountIn));
        } else {
            // Paid from what an earlier command left in the router (wrapped
            // native coin or an earlier swap's output), already counted.
            if (!_isOwed(p, tokenIn)) revert CallNotAllowed(p.index, p.router, 0);
            // An exact-input swap of the whole balance uses it up; anything
            // else leaves some behind, to be swept.
            if (exactIn && amountIn == CONTRACT_BALANCE) _settleOwed(p, tokenIn);
        }
        if (recipient == ADDRESS_THIS) _owe(p, tokenOut);
        else _toAccount(p, recipient);
    }

    // --- V4

    function _v4(Plan memory p, bytes memory input) private pure {
        (bytes memory actions, bytes[] memory params) = abi.decode(input, (bytes, bytes[]));
        // One swap, then SETTLE_ALL of its input and TAKE_ALL of its output.
        if (actions.length != 3 || params.length != 3) revert CallNotAllowed(p.index, p.router, 0);
        if (uint8(actions[1]) != SETTLE_ALL || uint8(actions[2]) != TAKE_ALL) {
            revert CallNotAllowed(p.index, p.router, 0);
        }
        uint8 action = uint8(actions[0]);
        address tokenIn;
        address tokenOut;
        uint256 amount;
        bool exactIn = action == SWAP_EXACT_IN_SINGLE || action == SWAP_EXACT_IN;
        if (action == SWAP_EXACT_IN_SINGLE || action == SWAP_EXACT_OUT_SINGLE) {
            V4Single memory s = abi.decode(params[0], (V4Single));
            _pool(p, s.poolKey.hooks, s.hookData);
            (tokenIn, tokenOut) = s.zeroForOne
                ? (s.poolKey.currency0, s.poolKey.currency1)
                : (s.poolKey.currency1, s.poolKey.currency0);
            amount = exactIn ? s.amount : s.limit;
        } else if (action == SWAP_EXACT_IN || action == SWAP_EXACT_OUT) {
            V4Multi memory m = abi.decode(params[0], (V4Multi));
            if (m.path.length == 0 || m.path.length > MAX_HOPS) revert CallNotAllowed(p.index, p.router, 0);
            for (uint256 i; i < m.path.length; ++i) {
                _pool(p, m.path[i].hooks, m.path[i].hookData);
                p.e = _also(p.e, _currency(m.path[i].intermediateCurrency));
            }
            // Exact input: currency is the input and the path ends at the
            // output; exact output: the reverse.
            address end = m.path[m.path.length - 1].intermediateCurrency;
            (tokenIn, tokenOut) = exactIn ? (m.currency, end) : (end, m.currency);
            amount = exactIn ? m.amount : m.limit;
        } else {
            revert CallNotAllowed(p.index, p.router, bytes4(uint32(action)));
        }
        // OPEN_DELTA (0) would take whatever the router holds: refused.
        if (amount == 0) revert CallNotAllowed(p.index, p.router, 0);

        (address settle, uint256 maxAmount) = abi.decode(params[1], (address, uint256));
        (address take,) = abi.decode(params[2], (address, uint256));
        if (settle != tokenIn || take != tokenOut || maxAmount != amount) revert CallNotAllowed(p.index, p.router, 0);
        // The native coin in goes through WRAP_ETH and V3 or V2 instead.
        if (tokenIn == address(0)) revert CallNotAllowed(p.index, p.router, 0);

        p.e = _also(p.e, tokenIn);
        p.e = _also(p.e, _currency(tokenOut));
        // SETTLE_ALL pays from the account through Permit2; TAKE_ALL pays the account.
        p.e = _addPull(p.e, Pull(p.router, tokenIn, amount, exactIn));
        p.e = _addMeter(p.e, Meter(SPEND, tokenIn, amount));
    }

    /// Pools with hooks run code we haven't reviewed: refused.
    function _pool(Plan memory p, address hooks, bytes memory hookData) private pure {
        if (hooks != address(0) || hookData.length != 0) revert NotListed(p.index, hooks);
    }

    /// V4's native currency is address(0), as in the policy.
    function _currency(address c) private pure returns (address) {
        return c;
    }

    // --- Where outputs go

    function _toAccount(Plan memory p, address recipient) private pure {
        if (recipient != p.account && recipient != MSG_SENDER) revert WrongRecipient(p.index);
    }

    function _owe(Plan memory p, address token) private pure {
        if (_isOwed(p, token)) return;
        if (p.nOwed == MAX_OWED) revert CallNotAllowed(p.index, p.router, 0);
        p.owed[p.nOwed++] = token;
    }

    function _isOwed(Plan memory p, address token) private pure returns (bool) {
        for (uint256 i; i < p.nOwed; ++i) {
            if (p.owed[i] == token) return true;
        }
        return false;
    }

    function _settleOwed(Plan memory p, address token) private pure {
        for (uint256 i; i < p.nOwed; ++i) {
            if (p.owed[i] == token) {
                p.owed[i] = p.owed[--p.nOwed];
                return;
            }
        }
    }

    // --- Permit2

    function _permit2(uint256 index, address permit2, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        // approve(token, spender, amount, expiration)
        if (permit2 != PERMIT2 || value != 0 || _sel(data) != 0x87517c45 || data.length != 132) {
            _deny(index, permit2, data);
        }
        (address token, address spender, uint160 amount, uint48 expiration) =
            abi.decode(data[4:], (address, address, uint160, uint48));
        if (routerWeth(spender) == address(0)) revert NotListed(index, spender);
        if (expiration != 0) revert CallNotAllowed(index, permit2, 0x87517c45);
        e = _touch(token);
        // The ERC-20 approval to Permit2 just before is used by this one.
        if (amount != 0) {
            e.pulls = new Pull[](1);
            e.pulls[0] = Pull(PERMIT2, token, amount, true);
        }
        e.approval = Approval(token, spender, amount);
    }

    // --- Paths and lists

    /// A V3 path: token (20 bytes), then fee (3) and token (20) per hop.
    function _v3Path(uint256 index, bytes memory path) private pure returns (address[] memory tokens) {
        uint256 len = path.length;
        if (len < 43 || (len - 20) % 23 != 0 || (len - 20) / 23 > MAX_HOPS) revert CallNotAllowed(index, address(0), 0);
        tokens = new address[]((len - 20) / 23 + 1);
        for (uint256 offset; offset < len; offset += 23) {
            address token;
            assembly {
                token := shr(96, mload(add(add(path, 32), offset)))
            }
            tokens[offset / 23] = token;
        }
    }

    /// Each Universal Router 2.0 built into this version, with the chain's
    /// WETH it wraps into (docs/venues-evm.md; WETH from the asset list).
    function routerWeth(address r) public view returns (address) {
        uint256 id = block.chainid;
        if (id == ETHEREUM && r == 0x66a9893cC07D91D95644AEDD05D03f95e1dBA8Af) {
            return 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
        }
        if (id == BASE && r == 0x6fF5693b99212Da76ad316178A184AB56D299b43) return 0x4200000000000000000000000000000000000006;
        if (id == ARBITRUM && r == 0xA51afAFe0263b40EdaEf0Df8781eA9aa03E381a3) {
            return 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
        }
        if (id == OPTIMISM && r == 0x851116D9223fabED8E56C0E6b8Ad0c31d98B3507) {
            return 0x4200000000000000000000000000000000000006;
        }
        if (id == BNB && r == 0x1906c1d672b88cD1B9aC7593301cA990F94Eae07) return 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
        if (id == POLYGON && r == 0x1095692A6237d83C6a72F3F5eFEdb9A670C49223) {
            return 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270;
        }
        if (id == AVALANCHE && r == 0x94b75331AE8d42C1b61065089B7d48FE14aA73b7) {
            return 0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7;
        }
        if (id == MONAD && r == 0x0D97Dc33264bfC1c226207428A79b26757fb9dc3) return 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A;
        // Tempo has no native coin: its "WETH9" is a stub that always reverts
        // (the position manager's WETH9(), also built into the router), so a
        // plan that wraps or unwraps fails there.
        if (id == TEMPO && r == 0xA2Dc7d0266f0CC50b3eEaF36c9BFCeCFF1BEea91) return 0xBbBcC62853a5fA27b93d6Bab3E6F7ce841E25Df2;
        if (id == SEPOLIA && r == 0x3A9D48AB9751398BbFa63ad67599Bb04e4BdF98b) {
            return 0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14;
        }
        if (id == BASE_SEPOLIA && r == 0x492E6456D9528771018DeB9E87ef7750EF184104) {
            return 0x4200000000000000000000000000000000000006;
        }
        return address(0);
    }

    // --- Effects helpers

    function _addPull(Effects memory e, Pull memory pl) private pure returns (Effects memory) {
        Pull[] memory n = new Pull[](e.pulls.length + 1);
        for (uint256 i; i < e.pulls.length; ++i) {
            n[i] = e.pulls[i];
        }
        n[e.pulls.length] = pl;
        e.pulls = n;
        return e;
    }

    function _addMeter(Effects memory e, Meter memory m) private pure returns (Effects memory) {
        Meter[] memory n = new Meter[](e.meters.length + 1);
        for (uint256 i; i < e.meters.length; ++i) {
            n[i] = e.meters[i];
        }
        n[e.meters.length] = m;
        e.meters = n;
        return e;
    }
}
