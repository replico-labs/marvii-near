//! Opinion orders (BNB Chain): the agent asks for a CLOB order to be signed;
//! the extension checks it and builds the EIP-712 hash itself, which the
//! account's EVM key signs off-chain. Opinion's operator matches and settles
//! orders on its exchange.
//!
//! Opinion's exchange (`CTFExecutionEngine`, verified source on Sourcify) is
//! a fork of Polymarket's: the same `Order` struct and ORDER_TYPEHASH, the
//! domain `Hashing("OPINION CTF Exchange", "1")`. Its `domainSeparator()` and
//! `hashOrder()` on BNB Chain match ours (tests). It takes EOA, proxy-wallet
//! and Safe signatures but not ERC-1271, so a Chain Signatures key signs, as
//! the owner of the account's Opinion Safe.
//!
//! Opinion trades from a Gnosis Safe it creates for each user (its "trading
//! wallet", Safe 1.3.0, the user's key its only owner: read on-chain from
//! recent makers, 28 December 2026). Opinion's SDK (`opinion_clob_sdk`
//! 0.7.0, Opinion Labs) makes every order with maker = the Safe, signer =
//! the owner and signature type 2; the exchange then checks the owner's
//! ECDSA signature over the order hash and the Safe's own `checkSignatures`
//! (Signatures.sol, verified source). Approvals, paying out and redeeming
//! are Safe transactions the owner signs and Opinion submits, paying gas.
//!
//! Differences from Polymarket that shape the rules:
//! - no public cancel: a signed order stays fillable until it expires (its
//!   nonce isn't checked any more), so an order lives at most 7 days;
//! - fees are set by Opinion's fee manager, not the order, and come out of
//!   what the maker receives; the exchange only ever pulls `makerAmount`
//!   from the maker, so that is what counts against the cap.
//!
//! The grant names the Safe (`OpinionGrant`); the account's EVM key (path
//! `evm`, the grant's `evm_self`) is its owner and signs. The extension signs:
//! - orders on the exchange below (collateral USDT): maker the Safe, signer
//!   the account, type 2, open to any taker, fee field at most 2%, expiring
//!   within 7 days; a buy counts its USDT (`makerAmount`) against
//!   `evm:56:<USDT>`, a sell its shares against `opinion:sell`;
//! - Safe transactions it builds itself, plain calls only (no delegatecall),
//!   no value and no gas refund: USDT approved to the exchange, the shares
//!   approved to (or withdrawn from) the exchange, USDT paid to a recipient
//!   the grant lists (counted against the USDT cap), and redeeming resolved
//!   shares into the Safe;
//! - the message that asks Opinion for an API key (`OpinionApiKeyAuth`):
//!   it gives API access only; orders still need their own signature.

use crate::evm;
use near_sdk::{env, json_types::U128, near};

use crate::ctf_order::{addr_word, hash_for, u_word, PmOrder};
use crate::rules::Grant;

pub const BNB: u64 = 56;
pub const NAME: &[u8] = b"OPINION CTF Exchange";
/// Found as the operator users approve on Opinion's conditional tokens
/// (`0xAD1a…D774`, from Opinion's SDK); `getCtf()` is that contract and
/// `getCollateral()` is USDT (read 25 December 2026).
pub const EXCHANGES: [&str; 1] = ["0x5f45344126d6488025b0b84a3a8189f2487a7246"];
/// BNB Chain's USDT (BSC-USD), 18 decimals.
pub const USDT: &str = "0x55d398326f99059ff775485246999027b3197955";
pub const SELL_CAP: &str = "opinion:sell";
pub const MAX_FEE_BPS: u128 = 200;
pub const MAX_LIFETIME_S: u64 = 7 * 86_400;
/// `SignatureType.OLAB_GNOSIS_SAFE` (OrderStructs.sol).
pub const SAFE_SIGNATURE: u8 = 2;
/// Opinion's conditional tokens: Gnosis ConditionalTokens (solc 0.5.10,
/// verified on Sourcify, not a proxy), the exchange's `getCtf()`.
pub const CTF: &str = "0xad1a38cec043e70e83a3ec30443db285ed10d774";
/// Safe 1.3.0's EIP-712 type hashes, from its source; checked against a
/// user's Safe on BNB Chain (tests).
const SAFE_DOMAIN_TYPEHASH: &[u8] = b"EIP712Domain(uint256 chainId,address verifyingContract)";
const SAFE_TX_TYPEHASH: &[u8] = b"SafeTx(address to,uint256 value,bytes data,uint8 operation,uint256 safeTxGas,uint256 baseGas,uint256 gasPrice,address gasToken,address refundReceiver,uint256 nonce)";
/// `redeemPositions(address,bytes32,bytes32,uint256[])` (`cast sig`).
const SEL_REDEEM: [u8; 4] = [0x01, 0xb7, 0x03, 0x7c];
/// Most index sets one redeem may name.
pub const MAX_INDEX_SETS: usize = 8;
/// Opinion's API-key message (docs.opinion.trade, Authentication).
const API_DOMAIN_TYPEHASH: &[u8] = b"EIP712Domain(string name,string version,uint256 chainId)";
const API_TYPEHASH: &[u8] = b"OpinionApiKeyAuth(address walletAddress,string action,string timestamp)";
/// Opinion refuses an API-key signature older than 5 minutes.
pub const API_WINDOW_S: u64 = 300;

pub fn order_hash(o: &PmOrder) -> Result<[u8; 32], &'static str> {
    hash_for(NAME, BNB, o)
}

/// The grant's Opinion Safe and the account (its owner).
fn safe_and_owner(g: &Grant) -> Result<([u8; 20], [u8; 20]), &'static str> {
    let o = g.opinion.as_ref().ok_or("Opinion not allowed")?;
    let me = evm::parse_address(g.evm_self.as_deref().ok_or("this grant doesn't name the account's EVM address")?)?;
    Ok((evm::parse_address(&o.safe)?, me))
}

/// Checks an order against the grant; returns the hash to sign and the spends.
pub fn check(g: &Grant, o: &PmOrder, now_s: u64) -> Result<([u8; 32], Vec<(String, u128)>), &'static str> {
    let ex = evm::fmt_address(&evm::parse_address(&o.exchange)?);
    if !EXCHANGES.contains(&ex.as_str()) {
        return Err("not an Opinion exchange");
    }
    let (safe, me) = safe_and_owner(g)?;
    if evm::parse_address(&o.maker)? != safe || evm::parse_address(&o.signer)? != me {
        return Err("the maker must be the account's Opinion Safe and the signer the account");
    }
    if o.signature_type != SAFE_SIGNATURE {
        return Err("Safe orders only (signature type 2)");
    }
    if evm::parse_address(&o.taker)? != [0; 20] {
        return Err("only public orders");
    }
    if o.fee_rate_bps.0 > MAX_FEE_BPS {
        return Err("fee over 2%");
    }
    if o.expiration <= now_s || o.expiration > now_s + MAX_LIFETIME_S {
        return Err("an order expires within 7 days");
    }
    if o.maker_amount.0 == 0 || o.taker_amount.0 == 0 {
        return Err("amounts must be more than zero");
    }
    let spend = match o.side {
        0 => (format!("evm:{BNB}:{USDT}"), o.maker_amount.0),
        1 => (SELL_CAP.to_string(), o.maker_amount.0),
        _ => return Err("side is buy (0) or sell (1)"),
    };
    Ok((order_hash(o)?, vec![spend]))
}

/// A call the account's Opinion Safe may make; the extension builds its data.
#[near(serializers = [json])]
#[derive(Clone, Debug)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum SafeCall {
    /// USDT `approve(exchange, amount)`: the exchange pulls only what signed
    /// (and capped) orders give it, so the allowance itself isn't counted.
    ApproveUsdt { amount: U128 },
    /// The shares' `setApprovalForAll(exchange, approved)`.
    ApproveShares { approved: bool },
    /// USDT `transfer(to, amount)` to a recipient the grant lists on BNB
    /// Chain (the smart account), counted against the USDT cap.
    PayBack { to: String, amount: U128 },
    /// `redeemPositions(USDT, 0, condition_id, index_sets)`: resolved shares
    /// back to USDT, paid to the caller, the Safe.
    Redeem { condition_id: String, index_sets: Vec<U128> },
}

/// A Safe transaction for the account's Opinion Safe: the EIP-712 hash its
/// owner signs, and the spends. Plain call, no value, no gas refund.
pub fn safe_tx(g: &Grant, call: &SafeCall, safe_tx_gas: u64, nonce: u64) -> Result<([u8; 32], Vec<(String, u128)>), &'static str> {
    let (safe, _) = safe_and_owner(g)?;
    let usdt = evm::parse_address(USDT)?;
    let exchange = evm::parse_address(EXCHANGES[0])?;
    let mut spends = Vec::new();
    let (to, data) = match call {
        SafeCall::ApproveUsdt { amount } => (usdt, call_data(evm::SEL_APPROVE, &[addr_word(&exchange), u_word(amount.0)])),
        SafeCall::ApproveShares { approved } => {
            (evm::parse_address(CTF)?, call_data(evm::SEL_SET_APPROVAL_FOR_ALL, &[addr_word(&exchange), u_word(*approved as u128)]))
        }
        SafeCall::PayBack { to, amount } => {
            let r = evm::parse_address(to)?;
            if !g.evm_recipients.iter().any(|x| x.to_lowercase() == format!("{BNB}:{}", evm::fmt_address(&r))) {
                return Err("recipient not allowed");
            }
            spends.push((format!("evm:{BNB}:{USDT}"), amount.0));
            (usdt, call_data(evm::SEL_TRANSFER, &[addr_word(&r), u_word(amount.0)]))
        }
        SafeCall::Redeem { condition_id, index_sets } => {
            let c: [u8; 32] = evm::parse_hex(condition_id)?.try_into().map_err(|_| "condition_id must be 32 bytes")?;
            if index_sets.is_empty() || index_sets.len() > MAX_INDEX_SETS || index_sets.iter().any(|i| i.0 == 0) {
                return Err("1 to 8 non-zero index sets");
            }
            let mut w = vec![addr_word(&usdt), [0u8; 32], c, u_word(0x80), u_word(index_sets.len() as u128)];
            w.extend(index_sets.iter().map(|i| u_word(i.0)));
            (evm::parse_address(CTF)?, call_data(SEL_REDEEM, &w))
        }
    };
    let mut s = env::keccak256_array(SAFE_TX_TYPEHASH).to_vec();
    s.extend(addr_word(&to));
    s.extend(u_word(0)); // value
    s.extend(env::keccak256_array(&data));
    s.extend(u_word(0)); // operation: call, never delegatecall
    s.extend(u_word(safe_tx_gas as u128));
    s.extend(u_word(0)); // baseGas
    s.extend(u_word(0)); // gasPrice: no refund out of the Safe
    s.extend([0u8; 32]); // gasToken
    s.extend([0u8; 32]); // refundReceiver
    s.extend(u_word(nonce as u128));
    let mut dom = env::keccak256_array(SAFE_DOMAIN_TYPEHASH).to_vec();
    dom.extend(u_word(BNB as u128));
    dom.extend(addr_word(&safe));
    let mut d = vec![0x19, 0x01];
    d.extend(env::keccak256_array(&dom));
    d.extend(env::keccak256_array(&s));
    Ok((env::keccak256_array(&d), spends))
}

fn call_data(sel: [u8; 4], words: &[[u8; 32]]) -> Vec<u8> {
    let mut d = sel.to_vec();
    for w in words {
        d.extend(w);
    }
    d
}

/// The EIP-712 hash of Opinion's API-key request for the account: `action`
/// is create, get or delete; `timestamp` (Unix seconds, as Opinion takes
/// it) within 5 minutes of now.
pub fn api_key(g: &Grant, action: &str, timestamp: &str, now_s: u64) -> Result<[u8; 32], &'static str> {
    let (_, me) = safe_and_owner(g)?;
    if !["create", "get", "delete"].contains(&action) {
        return Err("action is create, get or delete");
    }
    if timestamp.is_empty() || timestamp.len() > 12 || !timestamp.bytes().all(|b| b.is_ascii_digit()) || timestamp.starts_with('0') {
        return Err("timestamp is Unix seconds");
    }
    let ts: u64 = timestamp.parse().map_err(|_| "timestamp is Unix seconds")?;
    if ts.abs_diff(now_s) > API_WINDOW_S {
        return Err("timestamp must be within 5 minutes");
    }
    let mut dom = env::keccak256_array(API_DOMAIN_TYPEHASH).to_vec();
    dom.extend(env::keccak256_array(b"Opinion OpenAPI"));
    dom.extend(env::keccak256_array(b"1"));
    dom.extend(u_word(BNB as u128));
    let mut s = env::keccak256_array(API_TYPEHASH).to_vec();
    s.extend(addr_word(&me));
    s.extend(env::keccak256_array(action.as_bytes()));
    s.extend(env::keccak256_array(timestamp.as_bytes()));
    let mut d = vec![0x19, 0x01];
    d.extend(env::keccak256_array(&dom));
    d.extend(env::keccak256_array(&s));
    Ok(env::keccak256_array(&d))
}
