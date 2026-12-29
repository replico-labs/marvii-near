//! Aster perpetuals: orders, cancels and leverage signed by an API ("agent")
//! wallet, and the one master-wallet message that approves that agent.
//!
//! Aster's V3 API (asterdex/api-docs, `aster-finance-futures-api-v3.md`)
//! signs every request as EIP-712 `Message(string msg)` in the domain
//! `AsterSignTransaction`, version 1, verifying contract zero, where `msg` is
//! the request's URL-encoded parameters. Trading requests use chain ID 1666
//! and are signed by the agent; `registerAndApproveAgent` uses chain ID 56
//! and is signed by the master wallet.
//!
//! The signed string names no endpoint, so the extension never signs a
//! string it is handed: it builds each one itself from typed fields, with a
//! fixed set of parameters, so a signature can only mean that request.
//!
//! Two Chain Signatures keys: the account's EVM key (path `evm`) is Aster's
//! master wallet, and the key on path `aster` is the agent. The master signs
//! only the approval of that agent: perps only, never spot or withdrawals,
//! no IP list, expiring within 90 days. The agent signs:
//! - limit orders on markets the grant lists (Aster refuses a price on
//!   market orders, and the cap needs one; IOC gives a market-like order),
//!   whose price × quantity counts against `aster:usd` (micro-USD);
//! - cancels by order ID, and leverage up to the market's maximum.
//!
//! Every nonce (microseconds) must be within 5 minutes of the block's time;
//! Aster itself accepts a trading nonce only within 60 seconds of its clock.
//! Unverified until a live mainnet test: how Aster's server writes the
//! addresses and the empty `ipWhitelist` when it rebuilds the string (the
//! docs' examples use checksummed addresses, as here).

use near_sdk::env;

use crate::evm;
use crate::hl;

pub const ORDER_CHAIN: u64 = 1666;
pub const MASTER_CHAIN: u64 = 56;
/// The agent's Chain Signatures path.
pub const AGENT_PATH: &str = "aster";
pub const CAP: &str = "aster:usd";
pub const TIFS: [&str; 4] = ["GTC", "IOC", "FOK", "GTX"];
pub const NONCE_WINDOW_US: u64 = 5 * 60 * 1_000_000;
pub const MAX_AGENT_MS: u64 = 90 * 86_400_000;

const DOMAIN_TYPEHASH: &[u8] = b"EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)";
const MESSAGE_TYPEHASH: &[u8] = b"Message(string msg)";

/// The EIP-712 digest of `Message{msg}` on `chain`.
pub fn digest(chain: u64, msg: &str) -> [u8; 32] {
    let mut d = env::keccak256_array(DOMAIN_TYPEHASH).to_vec();
    d.extend(env::keccak256_array(b"AsterSignTransaction"));
    d.extend(env::keccak256_array(b"1"));
    let mut c = [0u8; 32];
    c[24..].copy_from_slice(&chain.to_be_bytes());
    d.extend(c);
    d.extend([0u8; 32]);
    let mut s = env::keccak256_array(MESSAGE_TYPEHASH).to_vec();
    s.extend(env::keccak256_array(msg.as_bytes()));
    let mut out = vec![0x19, 0x01];
    out.extend(env::keccak256_array(&d));
    out.extend(env::keccak256_array(&s));
    env::keccak256_array(&out)
}

/// An address in EIP-55 checksum form.
pub fn checksum(a: &[u8; 20]) -> String {
    let lower = hex::encode(a);
    let h = env::keccak256_array(lower.as_bytes());
    let mut out = String::from("0x");
    for (i, ch) in lower.chars().enumerate() {
        let nibble = (h[i / 2] >> (if i % 2 == 0 { 4 } else { 0 })) & 0xf;
        out.push(if ch.is_ascii_alphabetic() && nibble >= 8 { ch.to_ascii_uppercase() } else { ch });
    }
    out
}

/// A market symbol: capital letters and digits only, so it can't break the
/// parameter string.
fn symbol_ok(s: &str) -> bool {
    !s.is_empty() && s.len() <= 20 && s.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit())
}

fn nonce_ok(nonce_us: u64, now_ms: u64) -> Result<(), &'static str> {
    let now_us = now_ms.saturating_mul(1000);
    if nonce_us + NONCE_WINDOW_US < now_us || nonce_us > now_us + NONCE_WINDOW_US {
        return Err("Aster nonce must be within 5 minutes of now");
    }
    Ok(())
}

pub struct Checked {
    pub path: &'static str,
    pub msg: String,
    pub hash: [u8; 32],
    pub spends: Vec<(String, u128)>,
}

fn market<'a>(g: &'a crate::rules::AsterGrant, symbol: &str) -> Result<&'a crate::rules::AsterMarket, &'static str> {
    if !symbol_ok(symbol) {
        return Err("not an Aster symbol");
    }
    g.markets.iter().find(|m| m.symbol == symbol).ok_or("Aster market not allowed")
}

fn agent(g: &crate::rules::AsterGrant) -> Result<String, &'static str> {
    Ok(checksum(&evm::parse_address(&g.agent)?))
}

/// A limit order: `symbol, side, type=LIMIT, timeInForce, quantity, price,
/// reduceOnly, nonce, signer`, in that order.
#[allow(clippy::too_many_arguments)]
pub fn order(
    g: &crate::rules::AsterGrant,
    symbol: &str,
    is_buy: bool,
    tif: &str,
    quantity: &str,
    price: &str,
    reduce_only: bool,
    nonce: u64,
    now_ms: u64,
) -> Result<Checked, &'static str> {
    market(g, symbol)?;
    nonce_ok(nonce, now_ms)?;
    if !TIFS.contains(&tif) {
        return Err("time in force must be GTC, IOC, FOK or GTX");
    }
    // Plain decimals only (digits and one point), so they can't break the string either.
    let value = hl::notional_micro_usd(price, quantity)?;
    let side = if is_buy { "BUY" } else { "SELL" };
    let msg = format!(
        "symbol={symbol}&side={side}&type=LIMIT&timeInForce={tif}&quantity={quantity}&price={price}&reduceOnly={reduce_only}&nonce={nonce}&signer={}",
        agent(g)?
    );
    Ok(Checked { path: AGENT_PATH, hash: digest(ORDER_CHAIN, &msg), msg, spends: vec![(CAP.to_string(), value)] })
}

/// `symbol, orderId, nonce, signer`.
pub fn cancel(g: &crate::rules::AsterGrant, symbol: &str, order_id: u64, nonce: u64, now_ms: u64) -> Result<Checked, &'static str> {
    market(g, symbol)?;
    nonce_ok(nonce, now_ms)?;
    let msg = format!("symbol={symbol}&orderId={order_id}&nonce={nonce}&signer={}", agent(g)?);
    Ok(Checked { path: AGENT_PATH, hash: digest(ORDER_CHAIN, &msg), msg, spends: vec![] })
}

/// `symbol, leverage, nonce, signer`, up to the market's maximum.
pub fn leverage(g: &crate::rules::AsterGrant, symbol: &str, leverage: u32, nonce: u64, now_ms: u64) -> Result<Checked, &'static str> {
    let m = market(g, symbol)?;
    nonce_ok(nonce, now_ms)?;
    if leverage == 0 || leverage > m.max_leverage {
        return Err("leverage above what the grant allows");
    }
    let msg = format!("symbol={symbol}&leverage={leverage}&nonce={nonce}&signer={}", agent(g)?);
    Ok(Checked { path: AGENT_PATH, hash: digest(ORDER_CHAIN, &msg), msg, spends: vec![] })
}

/// The master wallet's `registerAndApproveAgent` for the grant's agent:
/// perps only, no spot, no withdrawals, no IP list, expiring within 90 days.
pub fn approve_agent(
    g: &crate::rules::AsterGrant,
    evm_self: Option<&str>,
    agent_name: &str,
    expired_ms: u64,
    nonce: u64,
    now_ms: u64,
) -> Result<Checked, &'static str> {
    nonce_ok(nonce, now_ms)?;
    if agent_name.is_empty() || agent_name.len() > 32 || !agent_name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-') {
        return Err("agent name: letters, digits, _ and - only");
    }
    if expired_ms <= now_ms || expired_ms > now_ms + MAX_AGENT_MS {
        return Err("the agent must expire within 90 days");
    }
    let user = checksum(&evm::parse_address(evm_self.ok_or("this grant doesn't name the account's EVM address")?)?);
    let msg = format!(
        "user={user}&nonce={nonce}&agentName={agent_name}&agentAddress={}&expired={expired_ms}&signatureChainId={MASTER_CHAIN}&canSpotTrade=false&canPerpTrade=true&canWithdraw=false&ipWhitelist=",
        agent(g)?
    );
    Ok(Checked { path: crate::rules::EVM_PATH, hash: digest(MASTER_CHAIN, &msg), msg, spends: vec![] })
}
