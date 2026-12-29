//! Synthetix perpetuals (Ethereum mainnet): limit orders, cancels and
//! leverage signed by a trading key, and the account actions a manager key
//! signs for the account's smart account.
//!
//! From Synthetix's developer docs (developers.synthetix.io, read 28
//! December 2026): every request is EIP-712 in the domain `Synthetix`,
//! version 1, chain ID 1, verifying contract zero, with one type per action.
//! The `Order` field order is the one Synthetix's changelog of 31 December
//! 2025 gives as the backend's, and its JavaScript, Python and Go examples;
//! two older examples in the docs order it differently.
//!
//! The account's Synthetix owner is its Kernel smart account on Ethereum,
//! which deposits on-chain (the policy's `SYNTHETIX_DEPOSIT` venue). A smart
//! account can't sign Synthetix's requests, so the passkey adds a manager
//! on-chain (`PermissionsRegistry.addManager`). Two Chain Signatures keys:
//! - the manager (path `synthetix`) signs only: adding the trading key as a
//!   `session` delegate on the grant's sub-account, expiring within 90 days;
//!   removing it; and withdrawals to the owner (Synthetix itself refuses a
//!   manager's withdrawal anywhere else);
//! - the trading key (path `synthetix-trade`; Synthetix refuses delegating to
//!   oneself) signs only: limit orders on markets the grant lists, whose
//!   price × quantity counts against `synthetix:usd` (micro-USD); cancels by
//!   order ID or by listed market; and leverage up to the market's maximum.
//!
//! Refused: market, trigger and TWAP orders (no price for the cap), other
//! groupings, sub-accounts, transfers, referrals and delegate-level grants.
//! Each request must expire (`expiresAfter`, Unix seconds) within 5
//! minutes; the nonce only has to be positive and new, which Synthetix
//! checks. Unverified until a live mainnet test: that Synthetix accepts a
//! manager and session key for a Kernel account as it does for a Safe.

use near_sdk::env;

use crate::evm;
use crate::hl;

pub const CHAIN: u64 = 1;
pub const MANAGER_PATH: &str = "synthetix";
pub const TRADER_PATH: &str = "synthetix-trade";
pub const CAP: &str = "synthetix:usd";
pub const ORDER_TYPES: [&str; 3] = ["limitGtc", "limitIoc", "limitAlo"];
pub const EXPIRY_WINDOW_S: u64 = 300;
pub const MAX_DELEGATION_MS: u64 = 90 * 86_400_000;
pub const MAX_IDS: usize = 32;

const DOMAIN_TYPEHASH: &[u8] = b"EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)";
const ORDER: &str = "Order(string symbol,string side,string orderType,string price,string triggerPrice,string quantity,bool reduceOnly,bool isTriggerMarket,string clientOrderId,bool closePosition)";
const PLACE_ORDERS: &str = "PlaceOrders(uint256 subAccountId,Order[] orders,string grouping,uint256 nonce,uint256 expiresAfter)";
const CANCEL_ORDERS: &[u8] = b"CancelOrders(uint256 subAccountId,uint256[] orderIds,uint256 nonce,uint256 expiresAfter)";
const CANCEL_ALL: &[u8] = b"CancelAllOrders(uint256 subAccountId,string[] symbols,uint256 nonce,uint256 expiresAfter)";
const UPDATE_LEVERAGE: &[u8] = b"UpdateLeverage(uint256 subAccountId,string symbol,string leverage,uint256 nonce,uint256 expiresAfter)";
const WITHDRAW: &[u8] =
    b"WithdrawCollateral(uint256 subAccountId,string symbol,string amount,address destination,uint256 nonce,uint256 expiresAfter)";
const ADD_DELEGATE: &[u8] = b"AddDelegatedSigner(address delegateAddress,uint256 subAccountId,uint256 nonce,uint256 expiresAfter,uint256 expiresAt,string[] permissions)";
const REMOVE_DELEGATE: &[u8] = b"RemoveDelegatedSigner(uint256 subAccountId,address delegateAddress,uint256 nonce,uint256 expiresAfter)";

fn word(v: u128) -> [u8; 32] {
    let mut w = [0u8; 32];
    w[16..].copy_from_slice(&v.to_be_bytes());
    w
}

fn addr(a: &[u8; 20]) -> [u8; 32] {
    let mut w = [0u8; 32];
    w[12..].copy_from_slice(a);
    w
}

fn text(s: &str) -> [u8; 32] {
    env::keccak256_array(s.as_bytes())
}

pub fn domain_separator() -> [u8; 32] {
    let mut d = env::keccak256_array(DOMAIN_TYPEHASH).to_vec();
    d.extend(text("Synthetix"));
    d.extend(text("1"));
    d.extend(word(CHAIN as u128));
    d.extend([0u8; 32]);
    env::keccak256_array(&d)
}

/// The EIP-712 digest of a struct whose type string is `ty` and whose
/// encoded fields (after the typehash) are `fields`.
fn digest(ty: &[u8], fields: &[[u8; 32]]) -> [u8; 32] {
    let mut s = env::keccak256_array(ty).to_vec();
    for f in fields {
        s.extend(f);
    }
    let mut out = vec![0x19, 0x01];
    out.extend(domain_separator());
    out.extend(env::keccak256_array(&s));
    env::keccak256_array(&out)
}

pub struct Checked {
    pub path: &'static str,
    pub hash: [u8; 32],
    pub spends: Vec<(String, u128)>,
}

/// A market symbol as Synthetix writes it, e.g. BTC-USDT.
pub fn symbol_ok(s: &str) -> bool {
    !s.is_empty() && s.len() <= 24 && s.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit() || b == b'-')
}

fn market<'a>(g: &'a crate::rules::SynthetixGrant, symbol: &str) -> Result<&'a crate::rules::SynthetixMarket, &'static str> {
    if !symbol_ok(symbol) {
        return Err("not a Synthetix symbol");
    }
    g.markets.iter().find(|m| m.symbol == symbol).ok_or("Synthetix market not allowed")
}

/// The request's nonce and expiry: a positive nonce, and an expiry in Unix
/// seconds after now and within 5 minutes.
fn window(nonce: u64, expires_after_s: u64, now_ms: u64) -> Result<(), &'static str> {
    let now_s = now_ms / 1000;
    if nonce == 0 {
        return Err("Synthetix nonce must be positive");
    }
    if expires_after_s <= now_s || expires_after_s > now_s + EXPIRY_WINDOW_S {
        return Err("Synthetix requests must expire within 5 minutes");
    }
    Ok(())
}

fn sub(g: &crate::rules::SynthetixGrant) -> [u8; 32] {
    word(g.sub_account_id.0 as u128)
}

/// A client order ID: empty, or 0x and 32 lowercase hex digits.
fn cloid_ok(s: &str) -> bool {
    s.is_empty() || (s.len() == 34 && s.starts_with("0x") && s[2..].bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)))
}

/// One limit order, `grouping` "na".
#[allow(clippy::too_many_arguments)]
pub fn order(
    g: &crate::rules::SynthetixGrant,
    symbol: &str,
    is_buy: bool,
    order_type: &str,
    quantity: &str,
    price: &str,
    reduce_only: bool,
    client_order_id: &str,
    nonce: u64,
    expires_after_s: u64,
    now_ms: u64,
) -> Result<Checked, &'static str> {
    market(g, symbol)?;
    window(nonce, expires_after_s, now_ms)?;
    if !ORDER_TYPES.contains(&order_type) {
        return Err("order type must be limitGtc, limitIoc or limitAlo");
    }
    if !cloid_ok(client_order_id) {
        return Err("client order ID must be empty or 0x and 32 hex digits");
    }
    let value = hl::notional_micro_usd(price, quantity)?;
    let mut o = env::keccak256_array(ORDER.as_bytes()).to_vec();
    o.extend(text(symbol));
    o.extend(text(if is_buy { "buy" } else { "sell" }));
    o.extend(text(order_type));
    o.extend(text(price));
    o.extend(text("")); // triggerPrice
    o.extend(text(quantity));
    o.extend(word(reduce_only as u128));
    o.extend(word(0)); // isTriggerMarket
    o.extend(text(client_order_id));
    o.extend(word(0)); // closePosition
    let orders = env::keccak256_array(env::keccak256_array(&o));
    let ty = format!("{PLACE_ORDERS}{ORDER}");
    let hash = digest(ty.as_bytes(), &[sub(g), orders, text("na"), word(nonce as u128), word(expires_after_s as u128)]);
    Ok(Checked { path: TRADER_PATH, hash, spends: vec![(CAP.to_string(), value)] })
}

/// Cancels orders by their IDs.
pub fn cancel(g: &crate::rules::SynthetixGrant, order_ids: &[u64], nonce: u64, expires_after_s: u64, now_ms: u64) -> Result<Checked, &'static str> {
    window(nonce, expires_after_s, now_ms)?;
    if order_ids.is_empty() || order_ids.len() > MAX_IDS {
        return Err("cancel 1 to 32 orders");
    }
    let mut ids = vec![];
    for id in order_ids {
        ids.extend(word(*id as u128));
    }
    let hash = digest(CANCEL_ORDERS, &[sub(g), env::keccak256_array(&ids), word(nonce as u128), word(expires_after_s as u128)]);
    Ok(Checked { path: TRADER_PATH, hash, spends: vec![] })
}

/// Cancels every order on the listed markets named (no wildcard).
pub fn cancel_all(g: &crate::rules::SynthetixGrant, symbols: &[String], nonce: u64, expires_after_s: u64, now_ms: u64) -> Result<Checked, &'static str> {
    window(nonce, expires_after_s, now_ms)?;
    if symbols.is_empty() || symbols.len() > g.markets.len() {
        return Err("name 1 to all of the grant's markets");
    }
    let mut s = vec![];
    for sym in symbols {
        market(g, sym)?;
        s.extend(text(sym));
    }
    let hash = digest(CANCEL_ALL, &[sub(g), env::keccak256_array(&s), word(nonce as u128), word(expires_after_s as u128)]);
    Ok(Checked { path: TRADER_PATH, hash, spends: vec![] })
}

/// Sets a market's leverage, up to the grant's maximum for it.
pub fn leverage(g: &crate::rules::SynthetixGrant, symbol: &str, leverage: u32, nonce: u64, expires_after_s: u64, now_ms: u64) -> Result<Checked, &'static str> {
    let m = market(g, symbol)?;
    window(nonce, expires_after_s, now_ms)?;
    if leverage == 0 || leverage > m.max_leverage {
        return Err("leverage above what the grant allows");
    }
    let hash = digest(
        UPDATE_LEVERAGE,
        &[sub(g), text(symbol), text(&leverage.to_string()), word(nonce as u128), word(expires_after_s as u128)],
    );
    Ok(Checked { path: TRADER_PATH, hash, spends: vec![] })
}

/// The manager's withdrawal of collateral, always to the owner.
pub fn withdraw(g: &crate::rules::SynthetixGrant, symbol: &str, amount: &str, nonce: u64, expires_after_s: u64, now_ms: u64) -> Result<Checked, &'static str> {
    window(nonce, expires_after_s, now_ms)?;
    if symbol.is_empty() || symbol.len() > 10 || !symbol.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()) {
        return Err("not a Synthetix collateral symbol");
    }
    hl::parse_decimal(amount)?;
    let owner = evm::parse_address(&g.owner)?;
    let hash = digest(
        WITHDRAW,
        &[sub(g), text(symbol), text(amount), addr(&owner), word(nonce as u128), word(expires_after_s as u128)],
    );
    Ok(Checked { path: MANAGER_PATH, hash, spends: vec![] })
}

/// The manager's grant of `session` (trading) rights on the sub-account to
/// the trading key, expiring within 90 days.
pub fn add_trader(g: &crate::rules::SynthetixGrant, expires_at_ms: u64, nonce: u64, expires_after_s: u64, now_ms: u64) -> Result<Checked, &'static str> {
    window(nonce, expires_after_s, now_ms)?;
    if expires_at_ms <= now_ms || expires_at_ms > now_ms + MAX_DELEGATION_MS {
        return Err("the trading key must expire within 90 days");
    }
    let trader = evm::parse_address(&g.trader)?;
    let permissions = env::keccak256_array(text("session"));
    let hash = digest(
        ADD_DELEGATE,
        &[addr(&trader), sub(g), word(nonce as u128), word(expires_after_s as u128), word(expires_at_ms as u128), permissions],
    );
    Ok(Checked { path: MANAGER_PATH, hash, spends: vec![] })
}

/// The manager's removal of the trading key.
pub fn remove_trader(g: &crate::rules::SynthetixGrant, nonce: u64, expires_after_s: u64, now_ms: u64) -> Result<Checked, &'static str> {
    window(nonce, expires_after_s, now_ms)?;
    let trader = evm::parse_address(&g.trader)?;
    let hash = digest(REMOVE_DELEGATE, &[sub(g), addr(&trader), word(nonce as u128), word(expires_after_s as u128)]);
    Ok(Checked { path: MANAGER_PATH, hash, spends: vec![] })
}
