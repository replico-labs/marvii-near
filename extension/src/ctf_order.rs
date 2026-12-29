//! CTF exchange orders: the `Order` struct and EIP-712 hashing shared by
//! Polymarket's CTF exchange and its fork, Opinion's (opinion.rs), which is
//! the only one the extension signs for. Polymarket orders moved to the
//! smart account (ERC-1271, contracts/) on 28 December 2026.
//!
//! From Polymarket/ctf-exchange: `Order` and ORDER_TYPEHASH
//! (libraries/OrderStructs.sol), the domain `Hashing(name, "1")`
//! (CTFExchange.sol).

use near_sdk::{env, json_types::U128, near};

use crate::evm;

const ORDER_TYPEHASH: &[u8] = b"Order(uint256 salt,address maker,address signer,address taker,uint256 tokenId,uint256 makerAmount,uint256 takerAmount,uint256 expiration,uint256 nonce,uint256 feeRateBps,uint8 side,uint8 signatureType)";
const DOMAIN_TYPEHASH: &[u8] = b"EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)";
#[near(serializers = [json])]
#[derive(Clone, Debug)]
pub struct PmOrder {
    pub exchange: String,
    /// Decimal.
    pub salt: String,
    pub maker: String,
    pub signer: String,
    pub taker: String,
    /// The outcome token (decimal, up to 2^256 - 1).
    pub token_id: String,
    pub maker_amount: U128,
    pub taker_amount: U128,
    /// Unix seconds.
    pub expiration: u64,
    pub nonce: U128,
    pub fee_rate_bps: U128,
    /// 0 buy, 1 sell.
    pub side: u8,
    pub signature_type: u8,
}

pub(crate) fn u_word(v: u128) -> [u8; 32] {
    let mut w = [0u8; 32];
    w[16..].copy_from_slice(&v.to_be_bytes());
    w
}

pub(crate) fn addr_word(a: &[u8; 20]) -> [u8; 32] {
    let mut w = [0u8; 32];
    w[12..].copy_from_slice(a);
    w
}

/// The EIP-712 domain of a CTF exchange: its name, version "1", the chain
/// and the exchange. Opinion's fork uses the same layout (opinion.rs).
pub fn domain_for(name: &[u8], chain: u64, exchange: &[u8; 20]) -> [u8; 32] {
    let mut b = env::keccak256_array(DOMAIN_TYPEHASH).to_vec();
    b.extend(env::keccak256_array(name));
    b.extend(env::keccak256_array(b"1"));
    b.extend(u_word(chain as u128));
    b.extend(addr_word(exchange));
    env::keccak256_array(&b)
}

/// The EIP-712 digest of an order on a CTF exchange named `name` on `chain`.
pub fn hash_for(name: &[u8], chain: u64, o: &PmOrder) -> Result<[u8; 32], &'static str> {
    let mut s = env::keccak256_array(ORDER_TYPEHASH).to_vec();
    s.extend(dec_word(&o.salt)?);
    s.extend(addr_word(&evm::parse_address(&o.maker)?));
    s.extend(addr_word(&evm::parse_address(&o.signer)?));
    s.extend(addr_word(&evm::parse_address(&o.taker)?));
    s.extend(dec_word(&o.token_id)?);
    s.extend(u_word(o.maker_amount.0));
    s.extend(u_word(o.taker_amount.0));
    s.extend(u_word(o.expiration as u128));
    s.extend(u_word(o.nonce.0));
    s.extend(u_word(o.fee_rate_bps.0));
    s.extend(u_word(o.side as u128));
    s.extend(u_word(o.signature_type as u128));
    let mut d = vec![0x19, 0x01];
    d.extend(domain_for(name, chain, &evm::parse_address(&o.exchange)?));
    d.extend(env::keccak256_array(&s));
    Ok(env::keccak256_array(&d))
}

/// A decimal string as a 256-bit big-endian word.
pub fn dec_word(s: &str) -> Result<[u8; 32], &'static str> {
    if s.is_empty() || s.len() > 78 || !s.bytes().all(|b| b.is_ascii_digit()) {
        return Err("not a decimal number");
    }
    let mut w = [0u8; 32];
    for b in s.bytes() {
        // w = w * 10 + digit
        let mut carry = (b - b'0') as u32;
        for x in w.iter_mut().rev() {
            let v = *x as u32 * 10 + carry;
            *x = v as u8;
            carry = v >> 8;
        }
        if carry != 0 {
            return Err("number too large");
        }
    }
    Ok(w)
}
