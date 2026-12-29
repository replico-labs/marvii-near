// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {CheckerBase} from "./CheckerBase.sol";
import {VenueKind} from "../VenueTable.sol";

/// Liquid staking (docs/venues-evm.md, section 8). What each call produces
/// goes to the caller, the account, unless the call names a receiver, which
/// must then be the account. Staking, wrapping and withdrawing count toward
/// the day's spending cap of what goes in, as a swap does.
///
/// Addresses were read on-chain on 24 December 2026: Lido's from its
/// withdrawal queue (STETH(), WSTETH()), ether.fi's from weETH (eETH(),
/// liquidityPool()) and the pool (withdrawRequestNFT()), Stader's ETHx from
/// its config. Functions are from verified source (ether.fi's LiquidityPool
/// and Stader's StakePoolsManager on Sourcify; Lido as in the NEAR extension).
contract StakingChecker is CheckerBase {
    string public constant VERSION = "1.0.0";

    uint256 internal constant MAX_REQUESTS = 16;

    struct Lido {
        address stETH;
        address wstETH;
        address queue;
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
        if (kind == VenueKind.LIDO_STETH || kind == VenueKind.LIDO_WSTETH || kind == VenueKind.LIDO_QUEUE) {
            return _lido(index, account, target, value, data, sel);
        }
        if (kind == VenueKind.ETHERFI_POOL || kind == VenueKind.ETHERFI_WEETH) {
            return _etherfi(index, account, target, value, data, sel);
        }
        if (kind == VenueKind.STADER && block.chainid == ETHEREUM && target == 0xcf5EA1b38380f6aF39068375516Daf40Ed70D299) {
            // deposit(receiver) or deposit(receiver, referralId): ETH in, ETHx to receiver.
            if (sel != 0xf340fa01 && sel != 0xb7482509) _deny(index, target, data);
            if (abi.decode(data[4:36], (address)) != account) revert WrongRecipient(index);
            if (sel == 0xf340fa01 && data.length != 36) _deny(index, target, data);
            return _also(_spendNative(value), 0xA35b1B31Ce002FBF2058D22F30f95D405200A15b);
        }
        if (kind == VenueKind.WBETH && block.chainid == ETHEREUM && target == 0xa2E3356610840701BDf5611a53974510Ae27E2e1) {
            // deposit(referral): ETH in, wBETH to the caller. On BNB Chain wBETH
            // takes bridged ETH instead, not built yet.
            if (sel != 0xf340fa01 || data.length != 36) _deny(index, target, data);
            return _also(_spendNative(value), target);
        }
        if (kind == VenueKind.RETH && block.chainid == ETHEREUM && target == 0xae78736Cd615f374D3085123A210448E74Fc6393) {
            // burn(amount): rETH out of the account, ETH back to it.
            if (sel != 0x42966c68 || data.length != 36 || value != 0) _deny(index, target, data);
            Effects memory e = _touch2(target, NATIVE);
            e.meters = new Meter[](1);
            e.meters[0] = Meter(SPEND, target, abi.decode(data[4:], (uint256)));
            return e;
        }
        // shMON checks its own value: MON goes in only with a deposit.
        if (kind == VenueKind.SHMONAD && block.chainid == MONAD && target == 0x1B68626dCa36c7fE922fD2d55E4f631d962dE19c) {
            return _shMonad(index, account, target, data, sel, value);
        }
        if (kind == VenueKind.MAGMA && block.chainid == MONAD && target == 0x8498312A6B3CbD158bf0c93AbdCF29E6e4F55081) {
            return _magma(index, account, target, data, sel, value);
        }
        if (kind == VenueKind.KINETIQ && block.chainid == HYPEREVM && target == KINETIQ_MANAGER) {
            return _kinetiq(index, target, data, sel, value);
        }
        if (kind == VenueKind.KINTSU && block.chainid == HYPEREVM && target == KINTSU_HYPE_VAULT) {
            return _kintsuHype(index, account, target, data, sel, value);
        }
        if (value != 0 && sel != 0xd0e30db0 && sel != 0x5bcb2fc6 && sel != 0x1c3477dd) _deny(index, target, data);
        if (kind == VenueKind.WBETH && block.chainid == BNB && target == 0xa2E3356610840701BDf5611a53974510Ae27E2e1) {
            // WrapTokenV2BSC (verified source): deposit(amount, referral) pulls
            // Binance-pegged ETH and mints wBETH to the caller;
            // requestWithdrawEth(amount) burns the caller's wBETH and queues
            // the ETH for the caller. Claiming it is on another contract,
            // left to the passkey.
            address peg = 0x2170Ed0880ac9A755fd29B2688956BD959F933F8;
            if (sel == 0x6e553f65 && data.length == 68) {
                return _also(_spend(target, peg, abi.decode(data[4:36], (uint256)), true), target);
            }
            if (sel == 0xa0907283 && data.length == 36) {
                Effects memory e = _touch2(target, peg);
                e.meters = new Meter[](1);
                e.meters[0] = Meter(SPEND, target, abi.decode(data[4:], (uint256)));
                return e;
            }
            _deny(index, target, data);
        }
        if (kind == VenueKind.LISTA && block.chainid == BNB && target == 0x1adB950d8bB3dA4bE104211D5AB038628e477fE6) {
            return _lista(index, target, data, sel, value);
        }
        if (kind == VenueKind.SAVAX && block.chainid == AVALANCHE && target == 0x2b2C81e08f1Af8835a78Bb2A90AE924ACE0eA4bE) {
            // StakedAvax (verified source): submit() AVAX in, sAVAX to the caller;
            // requestUnlock(shares) locks the caller's own shares; redeem(index)
            // and redeem() pay the caller.
            if (sel == 0x5bcb2fc6 && data.length == 4) return _also(_spendNative(value), target);
            if (sel == 0xc9d2ff9d && data.length == 36) return _lock(target, abi.decode(data[4:], (uint256)));
            if ((sel == 0xdb006a75 && data.length == 36) || (sel == 0xbe040fb0 && data.length == 4)) return _touch(NATIVE);
            _deny(index, target, data);
        }
        if (kind == VenueKind.KINTSU && block.chainid == MONAD && target == 0xA3227C5969757783154C60bF0bC1944180ed81B9) {
            return _kintsu(index, account, target, data, sel, value);
        }
        revert NotListed(index, target);
    }

    // --- Lista slisBNB (BNB Chain; source in lista-dao/synclub-contracts,
    // ListaStakeManager.sol; selectors matched in the live implementation)
    //
    // deposit(): BNB in, slisBNB minted to the caller. requestWithdraw(amount)
    // pulls the caller's slisBNB by transferFrom, so it uses an exact approval.
    // claimWithdraw(index) pays the caller's own request.

    function _lista(uint256 index, address manager, bytes calldata data, bytes4 sel, uint256 value)
        private
        pure
        returns (Effects memory e)
    {
        address slisBnb = 0xB0b84D294e0C75A6abe60171b70edEb2EFd14A1B;
        if (sel == 0xd0e30db0 && data.length == 4) return _also(_spendNative(value), slisBnb);
        if (sel == 0x745400c9 && data.length == 36) {
            e = _spend(manager, slisBnb, abi.decode(data[4:], (uint256)), true);
            e.tokens = _touch2(slisBnb, NATIVE).tokens;
            return e;
        }
        if (sel == 0xb13acedd && data.length == 36) return _touch(NATIVE);
        _deny(index, manager, data);
    }

    // --- Kintsu sMON (Monad; docs.kintsu.xyz, the StakedMonad interface;
    // selectors matched in the live implementation)
    //
    // deposit(minShares, receiver): MON in, sMON to the receiver.
    // requestUnlock(shares, minSpotValue) moves the caller's shares into the
    // vault; cancelUnlockRequest gives them back; redeem(index, receiver) pays MON.

    function _kintsu(uint256 index, address account, address vault, bytes calldata data, bytes4 sel, uint256 value)
        private
        pure
        returns (Effects memory)
    {
        if ((sel == 0x1c3477dd || sel == 0x7bde82f2) && data.length == 68) {
            if (abi.decode(data[36:68], (address)) != account) revert WrongRecipient(index);
            return sel == 0x1c3477dd ? _also(_spendNative(value), vault) : _touch(NATIVE);
        }
        if (sel == 0x24f67e18 && data.length == 68) return _lock(vault, abi.decode(data[4:36], (uint96)));
        if (sel == 0x1610247b && data.length == 36) return _touch(vault);
        _deny(index, vault, data);
    }

    // --- Kintsu sHYPE (HyperEVM; docs.kintsu.xyz, the StakedHype interface;
    // selectors matched in the live implementation 0x5776…02cb, and the flow
    // proved on a fork)
    //
    // Unlike sMON, the vault and its token are separate contracts.
    // deposit(receiver): HYPE in, sHYPE to the receiver. requestUnlock(shares)
    // pulls the caller's sHYPE with transferFrom (an exact approval);
    // cancelUnlockRequest gives them back; redeem(index, receiver) pays HYPE.

    address internal constant KINTSU_HYPE_VAULT = 0xDDC126c12F9F8DF5a6fC273f6D43C1E21b4d2945;
    address internal constant SHYPE = 0xBeF0142A0955a7d5dcCe5C2A13Fb84E332669D2d;

    function _kintsuHype(uint256 index, address account, address vault, bytes calldata data, bytes4 sel, uint256 value)
        private
        pure
        returns (Effects memory)
    {
        if (sel == 0xf340fa01 && data.length == 36) {
            // deposit(receiver)
            if (abi.decode(data[4:36], (address)) != account) revert WrongRecipient(index);
            if (value == 0) _deny(index, vault, data);
            return _also(_spendNative(value), SHYPE);
        }
        if (value != 0) _deny(index, vault, data);
        if (sel == 0xb17033b6 && data.length == 36) {
            // requestUnlock(shares)
            return _also(_spend(vault, SHYPE, abi.decode(data[4:36], (uint96)), true), NATIVE);
        }
        if (sel == 0x7bde82f2 && data.length == 68) {
            // redeem(unlockIndex, receiver)
            if (abi.decode(data[36:68], (address)) != account) revert WrongRecipient(index);
            return _touch(NATIVE);
        }
        if (sel == 0x1610247b && data.length == 36) return _touch(SHYPE); // cancelUnlockRequest(unlockIndex)
        _deny(index, vault, data);
    }

    // --- FastLane shMON (Monad; verified source on Sourcify, ShMonad and
    // FLERC4626, implementation 0x8ee4…095f)
    //
    // deposit(assets, receiver): MON in (value must equal assets), shMON to
    // the receiver. redeem and redeemWithSlippageProtection burn the owner's
    // shares and pay MON at once, less the unstake fee. requestUnstake(shares)
    // burns the caller's shares into a queue; completeUnstake() pays the
    // caller. withdraw and mint are refused: their share amount varies.

    function _shMonad(uint256 index, address account, address vault, bytes calldata data, bytes4 sel, uint256 value)
        private
        pure
        returns (Effects memory)
    {
        if (sel == 0x6e553f65 && data.length == 68) {
            (uint256 assets, address receiver) = abi.decode(data[4:], (uint256, address));
            if (receiver != account) revert WrongRecipient(index);
            if (assets != value) _deny(index, vault, data);
            return _also(_spendNative(value), vault);
        }
        if (value != 0) _deny(index, vault, data);
        if ((sel == 0xba087652 && data.length == 100) || (sel == 0x421c885d && data.length == 132)) {
            (, address receiver, address owner) = abi.decode(data[4:100], (uint256, address, address));
            if (receiver != account || owner != account) revert WrongRecipient(index);
            return _touch2(vault, NATIVE);
        }
        if (sel == 0x23095721 && data.length == 36) return _lock(vault, abi.decode(data[4:], (uint256)));
        if (sel == 0x63803b23 && data.length == 4) return _touch(NATIVE);
        _deny(index, vault, data);
    }

    // --- Kinetiq (HyperEVM)
    //
    // StakingManager, from its audited source (code-423n4/2025-04-kinetiq,
    // src/StakingManager.sol); address and kHYPE from Kinetiq's docs, both
    // checked on a fork. Every call acts for the caller: stake() mints kHYPE
    // to it, queueWithdrawal pulls its kHYPE with transferFrom (an exact
    // approval), and the confirms pay HYPE to it after the delay. The live
    // implementation hands these calls to another module, so the selectors
    // were proved by real calls on a fork, not found in its bytecode.

    address internal constant KINETIQ_MANAGER = 0x393D0B87Ed38fc779FD9611144aE649BA6082109;
    address internal constant KHYPE = 0xfD739d4e423301CE9385c1fb8850539D657C296D;

    function _kinetiq(uint256 index, address manager, bytes calldata data, bytes4 sel, uint256 value)
        private
        pure
        returns (Effects memory)
    {
        if (sel == 0x3a4b66f1 && data.length == 4) {
            // stake()
            if (value == 0) _deny(index, manager, data);
            return _also(_spendNative(value), KHYPE);
        }
        if (value != 0) _deny(index, manager, data);
        if (sel == 0x6b174f35 && data.length == 36) {
            // queueWithdrawal(kHYPEAmount)
            return _also(_spend(manager, KHYPE, abi.decode(data[4:], (uint256)), true), NATIVE);
        }
        // confirmWithdrawal(id), batchConfirmWithdrawals(ids)
        if ((sel == 0xf3b38690 && data.length == 36) || sel == 0x0e6d45ce) return _touch2(KHYPE, NATIVE);
        _deny(index, manager, data);
    }

    // --- Magma (gMON)
    //
    // An ERC-4626 vault over WMON with ERC-7540 redeem requests
    // (github.com/magmastaking/contracts-public, src/Magma.sol; the address
    // from magmastaking.xyz's app, checked on-chain). Allowed: depositMON and
    // deposit for the account, a redeem request with the account as owner and
    // controller (it burns the shares, no approval), and claiming it to the
    // account. Refused: setOperator (an operator could claim to anyone), the
    // gVault calls that pick a validator, mint, and the rest.

    address internal constant WMON = 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A;

    function _magma(uint256 index, address account, address vault, bytes calldata data, bytes4 sel, uint256 value)
        private
        pure
        returns (Effects memory)
    {
        if (sel == 0x5f3896d3 && data.length == 68) {
            // depositMON(receiver, referralId)
            if (abi.decode(data[4:36], (address)) != account) revert WrongRecipient(index);
            if (value == 0) _deny(index, vault, data);
            return _also(_spendNative(value), vault);
        }
        if (value != 0) _deny(index, vault, data);
        if (sel == 0x6e553f65 && data.length == 68) {
            // deposit(assets, receiver): WMON in
            (uint256 assets, address receiver) = abi.decode(data[4:], (uint256, address));
            if (receiver != account) revert WrongRecipient(index);
            return _also(_spend(vault, WMON, assets, true), vault);
        }
        if (sel == 0x7d41c86e && data.length == 100) {
            // requestRedeem(shares, controller, owner)
            (uint256 shares, address controller, address owner) = abi.decode(data[4:], (uint256, address, address));
            if (controller != account || owner != account) revert WrongRecipient(index);
            Effects memory e = _lock(vault, shares);
            return _also(e, WMON);
        }
        if ((sel == 0xba087652 || sel == 0x54c8cbd2) && data.length == 100) {
            // redeem (WMON) or redeemMON (MON)(requestId, controller, receiver)
            (, address controller, address receiver) = abi.decode(data[4:], (uint256, address, address));
            if (controller != account || receiver != account) revert WrongRecipient(index);
            return _touch2(vault, sel == 0xba087652 ? WMON : NATIVE);
        }
        _deny(index, vault, data);
    }

    /// Shares of `token` the account locks in a withdrawal queue that sits in
    /// the token contract itself: no approval, metered as spend of the token.
    function _lock(address token, uint256 amount) private pure returns (Effects memory e) {
        e = _touch2(token, NATIVE);
        e.meters = new Meter[](1);
        e.meters[0] = Meter(SPEND, token, amount);
    }

    // --- Lido

    function _lido(uint256 index, address account, address target, uint256 value, bytes calldata data, bytes4 sel)
        private
        view
        returns (Effects memory)
    {
        Lido memory l = lido();
        if (l.stETH == address(0)) revert NotListed(index, target);
        if (target == l.stETH && sel == 0xa1903eab && data.length == 36) {
            // submit(referral): ETH in, stETH to the caller. The referral gets nothing.
            return _also(_spendNative(value), l.stETH);
        }
        if (value != 0) _deny(index, target, data);
        if (target == l.wstETH && data.length == 36) {
            uint256 amount = abi.decode(data[4:], (uint256));
            if (sel == 0xea598cb0) return _also(_spend(l.wstETH, l.stETH, amount, true), l.wstETH); // wrap
            if (sel == 0xde0e9a3e) {
                // unwrap: burns the account's own wstETH, no approval.
                Effects memory e = _touch2(l.wstETH, l.stETH);
                e.meters = new Meter[](1);
                e.meters[0] = Meter(SPEND, l.wstETH, amount);
                return e;
            }
        }
        if (target == l.queue) {
            if (sel == 0xd6681042 || sel == 0x19aa6257) {
                // requestWithdrawals(amounts, owner) and the wstETH form: the
                // queue takes the tokens; the request (an NFT) goes to owner.
                (uint256[] memory amounts, address owner) = abi.decode(data[4:], (uint256[], address));
                if (owner != account) revert WrongRecipient(index);
                uint256 n = amounts.length;
                if (n == 0 || n > MAX_REQUESTS || data.length != 4 + 32 * (3 + n)) _deny(index, target, data);
                uint256 total;
                for (uint256 i; i < n; ++i) {
                    total += amounts[i];
                }
                return _spend(l.queue, sel == 0xd6681042 ? l.stETH : l.wstETH, total, true);
            }
            // claimWithdrawal(id) and claimWithdrawals(ids, hints): ETH to the caller.
            if ((sel == 0xf8444436 && data.length == 36) || sel == 0xe3afe0a3) return _touch(NATIVE);
        }
        revert CallNotAllowed(index, target, sel);
    }

    function lido() public view returns (Lido memory) {
        if (block.chainid == ETHEREUM) {
            return Lido(
                0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84,
                0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0,
                0x889edC2eDab5f40e902b864aD4d7AdE8E412F9B1
            );
        }
        if (block.chainid == SEPOLIA) {
            return Lido(
                0x3e3FE7dBc6B4C189E7128855dD526361c49b40Af,
                0xB82381A3fBD3FaFA77B3a7bE693342618240067b,
                0x1583C7b3f4C3B008720E6BcE5726336b0aB25fdd
            );
        }
        return Lido(address(0), address(0), address(0));
    }

    // --- ether.fi (Ethereum)

    address internal constant ETHERFI_POOL = 0x308861A430be4cce5502d0A12724771Fc6DaF216;
    address internal constant EETH = 0x35fA164735182de50811E8e2E824cFb9B6118ac2;
    address internal constant WEETH = 0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee;
    address internal constant ETHERFI_WITHDRAW_NFT = 0x7d5706f6ef3F89B3951E23e557CDFBC3239D4E2c;

    function _etherfi(uint256 index, address account, address target, uint256 value, bytes calldata data, bytes4 sel)
        private
        view
        returns (Effects memory)
    {
        if (block.chainid != ETHEREUM) revert NotListed(index, target);
        if (target == ETHERFI_POOL) {
            // deposit() and deposit(referral): ETH in, eETH to the caller.
            // deposit(user, referral) is for ether.fi's membership manager only.
            if ((sel == 0xd0e30db0 && data.length == 4) || (sel == 0xf340fa01 && data.length == 36)) {
                return _also(_spendNative(value), EETH);
            }
            if (value != 0) _deny(index, target, data);
            if (sel == 0x397a1b28 && data.length == 68) {
                // requestWithdraw(recipient, amount): the pool takes the eETH
                // and gives recipient a withdrawal request (an NFT).
                (address recipient, uint256 amount) = abi.decode(data[4:], (address, uint256));
                if (recipient != account) revert WrongRecipient(index);
                return _spend(ETHERFI_POOL, EETH, amount, true);
            }
        } else if (target == ETHERFI_WITHDRAW_NFT) {
            // claimWithdraw(requestId): ETH to the request's owner.
            if (sel == 0xb13acedd && data.length == 36 && value == 0) return _touch(NATIVE);
        } else if (target == WEETH && value == 0 && data.length == 36) {
            uint256 amount = abi.decode(data[4:], (uint256));
            if (sel == 0xea598cb0) return _also(_spend(WEETH, EETH, amount, true), WEETH); // wrap
            if (sel == 0xde0e9a3e) {
                Effects memory e = _touch2(WEETH, EETH); // unwrap: burns its own weETH
                e.meters = new Meter[](1);
                e.meters[0] = Meter(SPEND, WEETH, amount);
                return e;
            }
        } else {
            revert NotListed(index, target);
        }
        revert CallNotAllowed(index, target, sel);
    }
}
