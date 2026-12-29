// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {CheckerBase} from "./CheckerBase.sol";
import {VenueKind} from "../VenueTable.sol";

/// Swap venues other than Uniswap (docs/venues-evm.md section 6): Curve
/// Router NG, Aerodrome and Velodrome (both router kinds), LFJ Liquidity Book,
/// Algebra routers (V1.9 and Integral), WOOFi, Spark PSM3 and Tempo's Stablecoin DEX.
///
/// Rules for every router: the output goes to the account; every token on the
/// route is granted (so a swap can't pass through a token the passkey didn't
/// approve); every pool or factory the route names is on this checker's list;
/// the native coin goes in only where the router wraps it itself.
/// Selectors are from each router's verified source (Sourcify).
contract SwapChecker is CheckerBase {
    string public constant VERSION = "1.0.0";

    uint256 internal constant MAX_HOPS = 3;
    /// Curve's and Aerodrome's marker for the native coin.
    address internal constant ETH_MARKER = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    struct Route {
        address from;
        address to;
        bool stable;
        address factory;
    }

    struct SlipSingle {
        address tokenIn;
        address tokenOut;
        int24 tickSpacing;
        address recipient;
        uint256 deadline;
        uint256 amount;
        uint256 limit;
        uint160 sqrtPriceLimitX96;
    }

    struct SlipPath {
        bytes path;
        address recipient;
        uint256 deadline;
        uint256 amount;
        uint256 limit;
    }

    /// Algebra V1.9 exactInputSingle.
    struct AlgSingle {
        address tokenIn;
        address tokenOut;
        address recipient;
        uint256 deadline;
        uint256 amount;
        uint256 limit;
        uint160 limitSqrtPrice;
    }

    /// Algebra V1.9 exactOutputSingle (the fee field is unused by the router).
    struct AlgOutSingle {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 deadline;
        uint256 amount;
        uint256 limit;
        uint160 limitSqrtPrice;
    }

    /// Algebra Integral exactInputSingle and exactOutputSingle.
    struct IntSingle {
        address tokenIn;
        address tokenOut;
        address deployer;
        address recipient;
        uint256 deadline;
        uint256 amount;
        uint256 limit;
        uint160 limitSqrtPrice;
    }

    struct LbPath {
        uint256[] pairBinSteps;
        uint8[] versions;
        address[] tokenPath;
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
        if (kind == VenueKind.CURVE_ROUTER) return _curve(index, account, target, value, data);
        if (kind == VenueKind.SOLIDLY_ROUTER) return _solidly(index, account, target, value, data);
        if (kind == VenueKind.SLIPSTREAM_ROUTER) return _slipstream(index, account, target, value, data, false);
        if (kind == VenueKind.V3_ROUTER_V1) return _slipstream(index, account, target, value, data, true);
        if (kind == VenueKind.KURU_CORE) return _kuruCore(index, account, target, value, data);
        if (kind == VenueKind.KURU_BOOK) return _kuruBook(index, target, value, data);
        if (kind == VenueKind.LFJ_ROUTER) return _lfj(index, account, target, value, data);
        if (kind == VenueKind.ALGEBRA_ROUTER) return _algebra(index, account, target, value, data);
        if (kind == VenueKind.WOOFI_ROUTER) return _woofi(index, account, target, value, data);
        if (value != 0) _deny(index, target, data);
        if (kind == VenueKind.MENTO_ROUTER) return _mento(index, account, target, data);
        if (kind == VenueKind.PSM3) return _psm3(index, account, target, data);
        if (kind == VenueKind.TEMPO_DEX) return _tempoDex(index, target, data);
        _deny(index, target, data);
    }

    // --- Curve Router NG
    //
    // exchange(route, swapParams, amount, minDy[, pools[, receiver]]). The
    // route is [token, pool, token, pool, ...] up to the first zero pool. Only
    // plain pool swaps (swap type 1) on listed pools; zaps are refused.

    function _curve(uint256 index, address account, address router, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        bytes4 sel = _sel(data);
        address receiver = account;
        if (sel == 0xc872a3c5) {
            (,,,, address[5] memory pools, address r) =
                abi.decode(data[4:], (address[11], uint256[5][5], uint256, uint256, address[5], address));
            _noPools(index, router, pools);
            receiver = r;
        } else if (sel == 0x5c9c18e2) {
            (,,,, address[5] memory pools) =
                abi.decode(data[4:], (address[11], uint256[5][5], uint256, uint256, address[5]));
            _noPools(index, router, pools);
        } else if (sel != 0x371dc447) {
            _deny(index, router, data);
        }
        if (receiver != account) revert WrongRecipient(index);
        (address[11] memory route, uint256[5][5] memory params, uint256 amount,) =
            abi.decode(data[4:4 + 11 * 32 + 25 * 32 + 64], (address[11], uint256[5][5], uint256, uint256));

        uint256 hops;
        while (hops < 5 && route[hops * 2 + 1] != address(0)) {
            address pool = route[hops * 2 + 1];
            if (!isCurvePool(pool)) revert NotListed(index, pool);
            if (params[hops][2] != 1) revert CallNotAllowed(index, pool, 0);
            ++hops;
        }
        if (hops == 0 || hops > MAX_HOPS) revert CallNotAllowed(index, router, sel);
        // Nothing may follow the last hop.
        for (uint256 i = hops * 2 + 1; i < 11; ++i) {
            if (route[i] != address(0)) revert CallNotAllowed(index, router, sel);
        }

        address input = route[0];
        if (input == ETH_MARKER) {
            if (value != amount) revert CallNotAllowed(index, router, sel);
            e = _spendNative(amount);
        } else {
            if (value != 0) revert CallNotAllowed(index, router, sel);
            e = _spend(router, input, amount, true);
        }
        for (uint256 i = 1; i <= hops; ++i) {
            address token = route[i * 2];
            e = _also(e, token == ETH_MARKER ? NATIVE : token);
        }
    }

    function _noPools(uint256 index, address router, address[5] memory pools) private pure {
        for (uint256 i; i < 5; ++i) {
            if (pools[i] != address(0)) revert CallNotAllowed(index, router, 0);
        }
    }

    /// Curve pools built into this version (coins() read on-chain).
    function isCurvePool(address p) public view returns (bool) {
        if (block.chainid == ETHEREUM) {
            // 3pool (DAI, USDC, USDT); stETH/ETH. Then, from Curve's API (28
            // December 2026), each pool over $1M whose coins are all listed:
            // ETH/stETH (factory), USDT/WBTC/WETH (tricrypto-ng and tricrypto2),
            // WETH/weETH, USDC/USDT, USDC/WBTC/WETH (tricrypto-ng), cbBTC/WBTC.
            return p == 0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7 || p == 0xDC24316b9AE028F1497c275EB9192a3Ea0f67022
                || p == 0x21E27a5E5513D6e65C4f830167390997aA84843a || p == 0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4
                || p == 0xD51a44d3FaE010294C616388b506AcdA1bfAAE46 || p == 0xDB74dfDD3BB46bE8Ce6C33dC9D82777BCFc3dEd5
                || p == 0x4f493B7dE8aAC7d55F71853688b1F7C8F0243C85 || p == 0x7F86Bf177Dd4F3494b841a37e810A34dD56c829B
                || p == 0x839d6bDeDFF886404A6d7a788ef241e4e28F4802;
        }
        return false;
    }

    // --- Aerodrome and Velodrome routers (Solidly-style)
    //
    // Each route's factory must be zero (the router's default factory) or the
    // default factory itself; other factories the registry approves are refused.

    function _solidly(uint256 index, address account, address router, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        bytes4 sel = _sel(data);
        (address factory, address weth) = solidlyRouter(router);
        if (factory == address(0)) revert NotListed(index, router);
        Route[] memory routes;
        address to;
        if (sel == 0xcac88ea9 || sel == 0xc6b7f1b6) {
            // swapExactTokensForTokens / swapExactTokensForETH(amountIn, min, routes, to, deadline)
            if (value != 0) _deny(index, router, data);
            uint256 amountIn;
            (amountIn,, routes, to,) = abi.decode(data[4:], (uint256, uint256, Route[], address, uint256));
            _routes(index, factory, routes);
            if (sel == 0xc6b7f1b6 && routes[routes.length - 1].to != weth) revert CallNotAllowed(index, router, sel);
            e = _spend(router, routes[0].from, amountIn, true);
            if (sel == 0xc6b7f1b6) e = _also(e, NATIVE);
        } else if (sel == 0x903638a4) {
            // swapExactETHForTokens(min, routes, to, deadline), payable
            (, routes, to,) = abi.decode(data[4:], (uint256, Route[], address, uint256));
            _routes(index, factory, routes);
            if (routes[0].from != weth) revert CallNotAllowed(index, router, sel);
            e = _spendNative(value);
        } else {
            // Refused: UNSAFE_swap (no slippage check), liquidity, zaps, fee-on-transfer variants.
            _deny(index, router, data);
        }
        if (to != account) revert WrongRecipient(index);
        for (uint256 i; i < routes.length; ++i) {
            e = _also(e, routes[i].from);
            e = _also(e, routes[i].to);
        }
    }

    function _routes(uint256 index, address factory, Route[] memory routes) private pure {
        if (routes.length == 0 || routes.length > MAX_HOPS) revert CallNotAllowed(index, address(0), 0);
        for (uint256 i; i < routes.length; ++i) {
            if (routes[i].factory != address(0) && routes[i].factory != factory) {
                revert NotListed(index, routes[i].factory);
            }
            if (i > 0 && routes[i].from != routes[i - 1].to) revert CallNotAllowed(index, address(0), 0);
        }
    }

    /// Each Solidly-style router's default factory and wrapped native coin
    /// (defaultFactory() and weth() read on-chain).
    function solidlyRouter(address r) public view returns (address factory, address weth) {
        uint256 id = block.chainid;
        if (id == BASE && r == 0xcF77a3Ba9A5CA399B7c97c74d54e5b1Beb874E43) {
            return (0x420DD381b31aEf6683db6B902084cB0FFECe40Da, 0x4200000000000000000000000000000000000006);
        }
        if (id == OPTIMISM && r == 0xa062aE8A9c5e11aaA026fc2670B0D65cCc8B2858) {
            return (0xF1046053aa5682b4F9a81b5481394DA16BE5FF5a, 0x4200000000000000000000000000000000000006);
        }
        return (address(0), address(0));
    }

    // --- Slipstream SwapRouter (Uniswap V3 periphery with tickSpacing)
    //
    // Pools come from the router's own factory, so only the tokens matter.
    // The native coin may go in on exact-input swaps whose first token is
    // WETH (the router wraps it); multicall, unwrap and sweep are refused.
    //
    // With `v1`, Uniswap V3's original SwapRouter: the same calls, with a fee
    // where Slipstream has tick spacing (one word either way), so only the
    // single-pool selectors differ.

    function _slipstream(uint256 index, address account, address router, uint256 value, bytes calldata data, bool v1)
        private
        view
        returns (Effects memory e)
    {
        address weth = v1 ? v3V1Weth(router) : slipstreamWeth(router);
        if (weth == address(0)) revert NotListed(index, router);
        bytes4 sel = _sel(data);
        address recipient;
        address tokenIn;
        uint256 amount;
        bool exactIn;
        // exactInputSingle, exactOutputSingle
        (bytes4 single, bytes4 singleOut) =
            v1 ? (bytes4(0x414bf389), bytes4(0xdb3e2198)) : (bytes4(0xa026383e), bytes4(0xc714e838));
        if (sel == single || sel == singleOut) {
            SlipSingle memory p = abi.decode(data[4:], (SlipSingle));
            recipient = p.recipient;
            exactIn = sel == single;
            tokenIn = p.tokenIn;
            // exact input: amountIn; exact output: amountInMaximum
            amount = exactIn ? p.amount : p.limit;
            e = _touch2(p.tokenIn, p.tokenOut);
        } else if (sel == 0xc04b8d59 || sel == 0xf28c0498) {
            SlipPath memory p = abi.decode(data[4:], (SlipPath));
            recipient = p.recipient;
            exactIn = sel == 0xc04b8d59;
            (address first, address last, address[] memory tokens) = _v3Path(index, p.path);
            // An exact-output path is reversed: it starts with the output token.
            tokenIn = exactIn ? first : last;
            amount = exactIn ? p.amount : p.limit;
            e = _empty();
            for (uint256 i; i < tokens.length; ++i) {
                e = _also(e, tokens[i]);
            }
        } else {
            _deny(index, router, data);
        }
        if (recipient != account) revert WrongRecipient(index);
        if (value != 0) {
            if (!exactIn || tokenIn != weth || value != amount) revert CallNotAllowed(index, router, sel);
            Effects memory n = _spendNative(value);
            n.tokens = e.tokens;
            return _also(n, NATIVE);
        }
        Effects memory s = _spend(router, tokenIn, amount, exactIn);
        s.tokens = e.tokens;
        return s;
    }

    /// A V3 path: token (20 bytes), then tick spacing or fee (3) and token (20) per hop.
    function _v3Path(uint256 index, bytes memory path)
        private
        pure
        returns (address first, address last, address[] memory tokens)
    {
        uint256 len = path.length;
        if (len < 43 || (len - 20) % 23 != 0 || (len - 20) / 23 > MAX_HOPS) {
            revert CallNotAllowed(index, address(0), 0);
        }
        tokens = new address[]((len - 20) / 23 + 1);
        for (uint256 offset; offset < len; offset += 23) {
            address token;
            assembly {
                token := shr(96, mload(add(add(path, 32), offset)))
            }
            tokens[offset / 23] = token;
        }
        first = tokens[0];
        last = tokens[tokens.length - 1];
    }

    /// Each Slipstream router's WETH9 (read on-chain; the router's factory()
    /// is fixed in its code).
    /// Original V3 SwapRouters and their WETH9(), read on-chain.
    function v3V1Weth(address r) public view returns (address) {
        // Project X (prjx.com's app config: SWAP_ROUTER; factory 0xFf7B…b072)
        if (block.chainid == HYPEREVM && r == 0x1EbDFC75FfE3ba3de61E7138a3E8706aC841Af9B) {
            return 0x5555555555555555555555555555555555555555;
        }
        // Capricorn CL (formerly aPriori; its docs' mainnet table; factory 0x6B5F…B7F3)
        if (block.chainid == MONAD && r == 0xdac97b6a3951641B177283028A8f428332333071) {
            return 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A;
        }
        return address(0);
    }

    function slipstreamWeth(address r) public view returns (address) {
        uint256 id = block.chainid;
        if (id == BASE && r == 0x698Cb2b6dd822994581fEa6eA4Fc755d1363A92F) {
            return 0x4200000000000000000000000000000000000006;
        }
        if (id == OPTIMISM && r == 0xbA3aEe516399388C779463183d00bB579f5041Ca) {
            return 0x4200000000000000000000000000000000000006;
        }
        return address(0);
    }

    // --- Algebra SwapRouter (V1.9 and Integral)
    //
    // Pools are computed from the router's own pool deployer, so only the
    // tokens matter. Integral routes name a custom pool deployer per hop; only
    // the base pools (deployer zero) are allowed. The native coin may go in on
    // exact-input swaps whose first token is the wrapped native coin; the
    // fee-on-transfer swap, multicall, unwrap and sweep are refused.
    // Selectors are from each router's verified ABI (Sourcify).

    function _algebra(uint256 index, address account, address router, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        (address weth, bool integral) = algebraRouter(router);
        if (weth == address(0)) revert NotListed(index, router);
        bytes4 sel = _sel(data);
        address recipient;
        address tokenIn;
        uint256 amount;
        bool exactIn = sel == 0xbc651188 || sel == 0x1679c792 || sel == 0xc04b8d59;
        if (!integral && (sel == 0xbc651188 || sel == 0xdb3e2198)) {
            address tokenOut;
            if (exactIn) {
                AlgSingle memory p = abi.decode(data[4:], (AlgSingle));
                (tokenIn, tokenOut, recipient, amount) = (p.tokenIn, p.tokenOut, p.recipient, p.amount);
            } else {
                AlgOutSingle memory p = abi.decode(data[4:], (AlgOutSingle));
                (tokenIn, tokenOut, recipient, amount) = (p.tokenIn, p.tokenOut, p.recipient, p.limit);
            }
            e = _touch2(tokenIn, tokenOut);
        } else if (integral && (sel == 0x1679c792 || sel == 0x1764babc)) {
            IntSingle memory p = abi.decode(data[4:], (IntSingle));
            if (p.deployer != address(0)) revert CallNotAllowed(index, router, sel);
            (tokenIn, recipient) = (p.tokenIn, p.recipient);
            // exact input: amountIn; exact output: amountInMaximum
            amount = exactIn ? p.amount : p.limit;
            e = _touch2(p.tokenIn, p.tokenOut);
        } else if (sel == 0xc04b8d59 || sel == 0xf28c0498) {
            SlipPath memory p = abi.decode(data[4:], (SlipPath));
            recipient = p.recipient;
            address[] memory tokens = _algebraPath(index, p.path, integral);
            // An exact-output path is reversed: it starts with the output token.
            tokenIn = exactIn ? tokens[0] : tokens[tokens.length - 1];
            amount = exactIn ? p.amount : p.limit;
            e = _empty();
            for (uint256 i; i < tokens.length; ++i) {
                e = _also(e, tokens[i]);
            }
        } else {
            _deny(index, router, data);
        }
        if (recipient != account) revert WrongRecipient(index);
        if (value != 0) {
            if (!exactIn || tokenIn != weth || value != amount) revert CallNotAllowed(index, router, sel);
            Effects memory n = _spendNative(value);
            n.tokens = e.tokens;
            return _also(n, NATIVE);
        }
        Effects memory s = _spend(router, tokenIn, amount, exactIn);
        s.tokens = e.tokens;
        return s;
    }

    /// An Algebra path: token (20 bytes), then per hop the next token (V1.9)
    /// or a pool deployer (20, must be zero) and the next token (Integral).
    function _algebraPath(uint256 index, bytes memory path, bool integral)
        private
        pure
        returns (address[] memory tokens)
    {
        uint256 hop = integral ? 40 : 20;
        uint256 len = path.length;
        if (len < 20 + hop || (len - 20) % hop != 0 || (len - 20) / hop > MAX_HOPS) {
            revert CallNotAllowed(index, address(0), 0);
        }
        tokens = new address[]((len - 20) / hop + 1);
        for (uint256 offset; offset < len; offset += hop) {
            address token;
            address deployer;
            assembly {
                token := shr(96, mload(add(add(path, 32), offset)))
            }
            if (integral && offset + 20 < len) {
                assembly {
                    deployer := shr(96, mload(add(add(path, 52), offset)))
                }
                if (deployer != address(0)) revert CallNotAllowed(index, address(0), 0);
            }
            tokens[offset / hop] = token;
        }
    }

    /// Each Algebra router's wrapped native coin (WNativeToken(), read
    /// on-chain) and whether it is Integral; the pool deployer is fixed in its code.
    function algebraRouter(address r) public view returns (address weth, bool integral) {
        uint256 id = block.chainid;
        if (id == ARBITRUM) {
            // Camelot AMMv3 (Algebra V1.9) and AMMv4 (Integral)
            if (r == 0x1F721E2E82F6676FCE4eA07A5958cF098D339e18) {
                return (0x82aF49447D8a07e3bd95BD0d56f35241523fBab1, false);
            }
            if (r == 0x4ee15342d6Deb297c3A2aA7CFFd451f788675F53) {
                return (0x82aF49447D8a07e3bd95BD0d56f35241523fBab1, true);
            }
        } else if (id == POLYGON) {
            // QuickSwap V3 (Algebra V1.9) and V4 (Integral)
            if (r == 0xf5b509bB0909a69B1c207E495f687a596C168E12) {
                return (0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270, false);
            }
            if (r == 0x96FeF39089380F4319e8eF01aA8338615C36f1BB) {
                return (0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270, true);
            }
        }
    }

    // --- Kuru (Monad)
    //
    // From Kuru's SDK ABI (@toxicflow-labs/ts-sdk 0.3.1, the package its docs
    // import) and its mainnet deployment page; selectors matched in the live
    // implementations, which have no verified source; the flow proved on a fork.
    //
    // Tokens sit in AccountCore's custody under the account's root ID, and the
    // order books trade that balance. Custody pays out only to the recipient the
    // root owner names, so a deposit stays the account's and isn't metered;
    // each swap is metered as spending its input, since trades never pass
    // through the account's own balance. Refused: signer grants (a WITHDRAW
    // signer is a way out), sub-accounts, internal transfers, builder fees and
    // referrals, packed replacements (replaceBySlotPacked) and passive liquidity.
    //
    // Limit orders go through batch(userId, orders, cancelSlotIdxs), the plain
    // overload only (the others add a builder fee). An order locks its input in
    // custody until it fills or is cancelled: a sell locks its size in the base
    // token, a buy locks size x limit price in USDC plus the maker fee (both
    // measured on a fork). Each is metered as spending that amount when placed;
    // buys get 0.1% on top for the fee, which was 0.015% (28 December 2026).
    // Cancels free funds and aren't metered. Each market's precision is built
    // in: a UserOperation's validation may not read the book's storage.

    address internal constant KURU_ACCOUNT_CORE = 0x264123a9B96Cc1193944cC25C188f1bD3dFa670e;
    address internal constant KURU_USDC = 0x754704Bc059F8C67012fEd69BC8A327a5aafb603;

    function _kuruCore(uint256 index, address account, address core, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        bytes4 sel = _sel(data);
        if (block.chainid != MONAD || core != KURU_ACCOUNT_CORE) revert NotListed(index, core);
        if (sel == 0x8340f549 && data.length == 100) {
            // deposit(rootOwner, token, amount)
            (address owner, address token, uint256 amount) = abi.decode(data[4:], (address, address, uint256));
            if (owner != account) revert WrongRecipient(index);
            if (value != (token == NATIVE ? amount : 0)) revert CallNotAllowed(index, core, sel);
            e = _touch(token);
            if (token != NATIVE) {
                e.pulls = new Pull[](1);
                e.pulls[0] = Pull(core, token, amount, true);
            }
            return e;
        }
        if (sel == 0x67f3e6c3 && data.length == 132 && value == 0) {
            // withdraw(rootAccountId, token, amount, recipient)
            if (abi.decode(data[100:132], (address)) != account) revert WrongRecipient(index);
            return _touch(abi.decode(data[36:68], (address)));
        }
        revert CallNotAllowed(index, core, sel);
    }

    function _kuruBook(uint256 index, address book, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        bytes4 sel = _sel(data);
        address base = kuruMarket(book);
        if (base == address(1)) revert NotListed(index, book);
        if (value != 0) revert CallNotAllowed(index, book, sel);
        e = _touch2(base, KURU_USDC);
        if (sel == 0x9d49a2c5 && data.length == 164) {
            // swap(userId, isBuy, amountIn, minAmountOut, deadline): buys spend
            // USDC for the base token, sells the reverse.
            (, bool isBuy, uint128 amountIn) = abi.decode(data[4:100], (uint40, bool, uint128));
            e.meters = new Meter[](1);
            e.meters[0] = Meter(SPEND, isBuy ? KURU_USDC : base, amountIn);
            return e;
        }
        if (sel == 0xfbe0be54 && data.length == 36) return e; // cancelAllOrders(userId)
        if (sel == 0x0a7e0c6f) return _kuruBatch(index, book, base, e, data);
        revert CallNotAllowed(index, book, sel);
    }

    struct KuruOrder {
        uint8 side; // 0 buy, 1 sell
        uint96 quantity;
        uint32 price;
        uint8 tif; // 0 GTC, 1 IOC, 2 FOK
        uint8 executionInstruction; // 0 none, 1 post-only
        uint32 minSizeAfterBlock;
    }

    uint256 internal constant KURU_MAX_ORDERS = 16;

    function _kuruBatch(uint256 index, address book, address base, Effects memory e, bytes calldata data)
        private
        pure
        returns (Effects memory)
    {
        (, KuruOrder[] memory orders, uint8[] memory cancels) = abi.decode(data[4:], (uint40, KuruOrder[], uint8[]));
        if (orders.length > KURU_MAX_ORDERS || cancels.length > 255) revert CallNotAllowed(index, book, 0x0a7e0c6f);
        (uint256 pp, uint256 sp, uint256 baseMul) = kuruPrecision(book);
        uint256 usdc;
        uint256 baseAmt;
        for (uint256 i; i < orders.length; ++i) {
            KuruOrder memory o = orders[i];
            if (o.side > 1 || o.tif > 2 || o.executionInstruction > 1 || o.quantity == 0 || o.price == 0) {
                revert CallNotAllowed(index, book, 0x0a7e0c6f);
            }
            if (o.side == 0) {
                uint256 n = (uint256(o.quantity) * o.price * 1e6 + sp * pp - 1) / (sp * pp);
                usdc += n + n / 1000 + 1;
            } else {
                baseAmt += uint256(o.quantity) * baseMul;
            }
        }
        uint256 m = (usdc == 0 ? 0 : 1) + (baseAmt == 0 ? 0 : 1);
        e.meters = new Meter[](m);
        if (usdc != 0) e.meters[--m] = Meter(SPEND, KURU_USDC, usdc);
        if (baseAmt != 0) e.meters[--m] = Meter(SPEND, base, baseAmt);
        return e;
    }

    /// Each Kuru market's price and size precision, and the factor from its
    /// size units to the base token's own units (10^decimals / sizePrecision),
    /// from getMarketParams() and the base token's decimals (28 December 2026).
    function kuruPrecision(address b) public pure returns (uint256 pp, uint256 sp, uint256 baseMul) {
        if (b == 0xc9dE998e272d59a19CEA3783C8dd44f87A86405D) return (1e8, 1e10, 1e8); // MON
        if (b == 0xAE8E0cf4A9ff696b5f6EC0B1339200EB4c09E422) return (1e3, 1e8, 1); // cbBTC
        if (b == 0x9d29630Ae2DCf02cB0Cf05e17F45D95f01f15798) return (1e4, 1e6, 1); // XAUt0
        return (1e4, 1e10, 1e8); // WETH and the xStocks
    }

    /// Each Kuru market's base token (all are quoted in USDC), from its
    /// baseToken() and AccountCore's record; address(1) if not a market.
    function kuruMarket(address b) public view returns (address) {
        if (block.chainid != MONAD) return address(1);
        if (b == 0xc9dE998e272d59a19CEA3783C8dd44f87A86405D) return NATIVE; // MON
        if (b == 0x8121EE960066e4344A213F9aC7502395502aEe7a) return 0xEE8c0E9f1BFFb4Eb878d8f15f368A02a35481242; // WETH
        if (b == 0xAE8E0cf4A9ff696b5f6EC0B1339200EB4c09E422) return 0xd18B7EC58Cdf4876f6AFebd3Ed1730e4Ce10414b; // cbBTC
        if (b == 0x9d29630Ae2DCf02cB0Cf05e17F45D95f01f15798) return 0x01bFF41798a0BcF287b996046Ca68b395DbC1071; // XAUt0
        if (b == 0xf3FB2ec6ffb2A24506769bfaA3aD9B1EeB7D41Eb) return 0xc845b2894dBddd03858fd2D643B4eF725fE0849d; // NVDAx
        if (b == 0xBb180c8B6D3eE0b4316B224C53B80dC4e354d24F) return 0x90A2a4c76b5D8c0bc892A69EA28Aa775a8f2dD48; // SPYx
        if (b == 0xEdf008258139ee23cf2bDB9C360f69131dC72708) return 0xa753A7395cAe905Cd615Da0B82A53E0560f250af; // QQQx
        if (b == 0xf884c7631a7150F28c139a3A9f8B669258b5b285) return 0x8aD3c73F833d3F9A523aB01476625F269aEB7Cf0; // TSLAx
        if (b == 0xED3727e833200c849fbd18e15eD0D091c9B0F3aF) return 0x299c95Eb52BFd5Bc98d924bCE17197b64864589B; // EWYx
        return address(1);
    }

    // --- WOOFi WooRouterV2
    //
    // Only swap(fromToken, toToken, fromAmount, minToAmount, to, rebateTo)
    // (0x7dc20382), which trades against the router's own WooPP pool; the
    // native coin is 0xEeee...EEeE. externalSwap calls any target, so it is
    // refused. A fee rebate may go only to the account. The router wraps all
    // of msg.value, so native in must equal fromAmount.

    function _woofi(uint256 index, address account, address router, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        if (wooWeth(router) == address(0)) revert NotListed(index, router);
        if (_sel(data) != 0x7dc20382 || data.length != 196) _deny(index, router, data);
        (address from, address to, uint256 amount,, address recipient, address rebateTo) =
            abi.decode(data[4:], (address, address, uint256, uint256, address, address));
        if (recipient != account) revert WrongRecipient(index);
        if (rebateTo != address(0) && rebateTo != account) _deny(index, router, data);
        if (to == ETH_MARKER) to = NATIVE;
        if (from == ETH_MARKER) {
            if (value != amount) _deny(index, router, data);
            return _also(_spendNative(value), to);
        }
        if (value != 0) _deny(index, router, data);
        e = _spend(router, from, amount, true);
        e.tokens = _touch2(from, to).tokens;
    }

    /// WOOFi's WooRouterV2, at one address on each chain (learn.woo.org); its
    /// WETH() (read on-chain) is the chain's wrapped native coin.
    function wooWeth(address r) public view returns (address) {
        if (r != 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7) return address(0);
        uint256 id = block.chainid;
        if (id == ARBITRUM) return 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
        if (id == BASE || id == OPTIMISM) return 0x4200000000000000000000000000000000000006;
        if (id == BNB) return 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
        if (id == POLYGON) return 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270;
        if (id == AVALANCHE) return 0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7;
        if (id == HYPEREVM) return 0x5555555555555555555555555555555555555555;
        if (id == MONAD) return 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A;
        return address(0);
    }

    // --- LFJ Liquidity Book router 2.2
    //
    // Pairs come from the router's own factories, so only the tokens matter.

    function _lfj(uint256 index, address account, address router, uint256 value, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        address wnative = lfjWnative(router);
        if (wnative == address(0)) revert NotListed(index, router);
        bytes4 sel = _sel(data);
        LbPath memory path;
        address to;
        if (sel == 0xb066ea7c || sel == 0x2075ad22) {
            // swapExactNATIVEForTokens(min, path, to, deadline) / swapNATIVEForExactTokens(out, path, to, deadline)
            (, path, to,) = abi.decode(data[4:], (uint256, LbPath, address, uint256));
            _lbPath(index, path);
            if (path.tokenPath[0] != wnative) revert CallNotAllowed(index, router, sel);
            // The exact-output variant refunds what it doesn't use to the caller.
            e = _spendNative(value);
        } else if (sel == 0x2a443fae || sel == 0x92fe8e70 || sel == 0x9ab6156b || sel == 0x3dc8f8ec) {
            if (value != 0) _deny(index, router, data);
            uint256 a;
            uint256 b;
            (a, b, path, to,) = abi.decode(data[4:], (uint256, uint256, LbPath, address, uint256));
            _lbPath(index, path);
            // Exact input: (amountIn, min); exact output: (amountOut, amountInMax).
            bool exactIn = sel == 0x2a443fae || sel == 0x9ab6156b;
            bool nativeOut = sel == 0x9ab6156b || sel == 0x3dc8f8ec;
            if (nativeOut && path.tokenPath[path.tokenPath.length - 1] != wnative) {
                revert CallNotAllowed(index, router, sel);
            }
            e = _spend(router, path.tokenPath[0], exactIn ? a : b, exactIn);
            if (nativeOut) e = _also(e, NATIVE);
        } else {
            // Refused: liquidity, sweeps, fee-on-transfer variants.
            _deny(index, router, data);
        }
        if (to != account) revert WrongRecipient(index);
        for (uint256 i; i < path.tokenPath.length; ++i) {
            e = _also(e, path.tokenPath[i]);
        }
    }

    function _lbPath(uint256 index, LbPath memory p) private pure {
        uint256 n = p.tokenPath.length;
        if (n < 2 || n > MAX_HOPS + 1 || p.pairBinSteps.length != n - 1 || p.versions.length != n - 1) {
            revert CallNotAllowed(index, address(0), 0);
        }
    }

    /// Each LFJ router's wrapped native coin (getWNATIVE() read on-chain).
    function lfjWnative(address r) public view returns (address) {
        uint256 id = block.chainid;
        if (r == 0x18556DA13313f3532c54711497A8FedAC273220E) {
            if (id == AVALANCHE) return 0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7;
            if (id == FUJI) return 0xd00ae08403B9bbb9124bB305C09058E32C39A48c;
            if (id == MONAD) return 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A; // WMON
        }
        if (id == ARBITRUM && r == 0x013e138EF6008ae5FDFDE29700e3f2Bc61d21E3a) {
            return 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
        }
        return address(0);
    }

    // --- Mento router (verified source on Polygon; the same bytecode on Monad)
    //
    // Only swapExactTokensForTokens(amountIn, amountOutMin, routes, to,
    // deadline). Every route uses the default factory (zero), the routes
    // chain token to token, and the output goes to the account. Liquidity and
    // zaps are refused.

    struct MentoRoute {
        address from;
        address to;
        address factory;
    }

    function _mento(uint256 index, address account, address router, bytes calldata data)
        private
        view
        returns (Effects memory e)
    {
        if (!isMentoRouter(router)) revert NotListed(index, router);
        if (_sel(data) != 0x3375aa2a) _deny(index, router, data);
        (uint256 amountIn,, MentoRoute[] memory routes, address to,) =
            abi.decode(data[4:], (uint256, uint256, MentoRoute[], address, uint256));
        uint256 n = routes.length;
        if (n == 0 || n > MAX_HOPS) revert CallNotAllowed(index, router, 0x3375aa2a);
        for (uint256 i; i < n; ++i) {
            if (routes[i].factory != address(0)) revert CallNotAllowed(index, router, 0x3375aa2a);
            if (i > 0 && routes[i].from != routes[i - 1].to) revert CallNotAllowed(index, router, 0x3375aa2a);
        }
        if (to != account) revert WrongRecipient(index);
        e = _spend(router, routes[0].from, amountIn, true);
        for (uint256 i; i < n; ++i) {
            e = _also(e, routes[i].to);
        }
    }

    function isMentoRouter(address r) public view returns (bool) {
        uint256 id = block.chainid;
        return (id == MONAD && r == 0x4861840C2EfB2b98312B0aE34d86fD73E8f9B6f6)
            || (id == POLYGON && r == 0x1Eb1D6692057949D6129ee7742C53be019b22408);
    }

    // --- Spark PSM3

    function _psm3(uint256 index, address account, address psm, bytes calldata data)
        private
        pure
        returns (Effects memory e)
    {
        bytes4 sel = _sel(data);
        if ((sel != 0x1a019e37 && sel != 0x051f86b5) || data.length != 196) _deny(index, psm, data);
        // swapExactIn(assetIn, assetOut, amountIn, minOut, receiver, referral)
        // swapExactOut(assetIn, assetOut, amountOut, maxIn, receiver, referral)
        (address assetIn, address assetOut, uint256 a, uint256 b, address receiver,) =
            abi.decode(data[4:], (address, address, uint256, uint256, address, uint256));
        if (receiver != account) revert WrongRecipient(index);
        bool exactIn = sel == 0x1a019e37;
        e = _spend(psm, assetIn, exactIn ? a : b, exactIn);
        e = _also(e, assetOut);
    }

    // --- Tempo Stablecoin DEX
    //
    // Swaps pay the caller. Orders are refused: an order's funds wait in the
    // DEX, outside the caps' view, until filled or cancelled.

    function _tempoDex(uint256 index, address dex, bytes calldata data) private pure returns (Effects memory e) {
        bytes4 sel = _sel(data);
        if ((sel == 0xf8856c0f || sel == 0xf0122b75) && data.length == 132) {
            // swapExactAmountIn(tokenIn, tokenOut, amountIn, minOut)
            // swapExactAmountOut(tokenIn, tokenOut, amountOut, maxIn)
            (address tokenIn, address tokenOut, uint128 a, uint128 b) =
                abi.decode(data[4:], (address, address, uint128, uint128));
            bool exactIn = sel == 0xf8856c0f;
            e = _spend(dex, tokenIn, exactIn ? a : b, exactIn);
            return _also(e, tokenOut);
        }
        if (sel == bytes4(keccak256("withdraw(address,uint128)")) && data.length == 68) {
            // Moves the account's own DEX balance back to it.
            (address token,) = abi.decode(data[4:], (address, uint128));
            return _touch(token);
        }
        _deny(index, dex, data);
    }
}
