//! SunX (perpetuals on TRON, sunx.io): the two messages its site asks the
//! wallet to sign over WalletConnect (`tron_signMessage`), signed with the
//! account's TRON key (Chain Signatures, path `tron`).
//!
//! SunX's site signs every message with TronWeb's `signMessageV2` (its
//! TronLink and other adapters call `tronWeb.trx.signMessageV2`; read in the
//! site's bundle on 2 January 2027). TronWeb 6.5.3 hashes it as
//! keccak256("\x19TRON Signed Message:\n" || decimal byte length || message)
//! and returns r ‖ s ‖ v (v = 27 or 28).
//!
//! Only two messages are signed:
//! - the login nonce SunX's `uc/open/wallet/nonce` returns: letters and
//!   digits only, 8 to 64 of them. It opens a SunX session, which can trade
//!   without further signatures, so the grant's `sunx` switch is the
//!   permission to trade there at all; what is at risk is what the agent
//!   was allowed to deposit (`trc20:` caps on the approve to the vault).
//! - a withdrawal SunX's `sunperp/dw/withdraw/apply` returns, exactly
//!   `address:<A>,currency:usdt,chain:trc20usdt,amount:<n>,fee:<n>,nonce:<n>`
//!   (SunX's API docs), only when `<A>` is the account's own address, so
//!   withdrawals can only come back to it. SunX's validators then pay it.
//!
//! Deposits are ordinary TronTx calls: USDT `approve` to the vault (counted
//! against the cap) and the vault's `deposit(address,uint256,uint256)`
//! (`0x0efe6a8b`), listed as a venue in the grant.
//!
//! Unverified until a live session: the login nonce's exact format (the
//! site's bundle passes it straight to the wallet; the withdrawal nonce in
//! SunX's docs is 16 letters and digits).

use near_sdk::env;

use crate::rules::TronGrant;

/// SunX's vault on TRON mainnet (SunX docs, "Contract Information";
/// `SunperpVault` behind an ERC-1967 proxy, read on-chain 2 January 2027).
pub const VAULT: &str = "TEubMt2TNag5NN1JXVaeysUk8GNTTYmtVX";
/// deposit(address,uint256,uint256)
pub const SEL_DEPOSIT: &str = "0x0efe6a8b";

const PREFIX: &[u8] = b"\x19TRON Signed Message:\n";

fn alnum(s: &str, min: usize, max: usize) -> bool {
    (min..=max).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_alphanumeric())
}

fn decimal(s: &str) -> bool {
    let mut parts = s.split('.');
    let whole = parts.next().unwrap_or("");
    let frac = parts.next();
    parts.next().is_none()
        && !whole.is_empty()
        && whole.len() <= 20
        && whole.bytes().all(|b| b.is_ascii_digit())
        && frac.map_or(true, |f| !f.is_empty() && f.len() <= 18 && f.bytes().all(|b| b.is_ascii_digit()))
}

/// Checks the message; returns the digest to sign.
pub fn check(g: &TronGrant, text: &str) -> Result<[u8; 32], &'static str> {
    if !g.sunx {
        return Err("SunX not allowed");
    }
    if !alnum(text, 8, 64) {
        check_withdrawal(g, text)?;
    }
    Ok(digest(text.as_bytes()))
}

fn check_withdrawal(g: &TronGrant, text: &str) -> Result<(), &'static str> {
    const KEYS: [&str; 6] = ["address", "currency", "chain", "amount", "fee", "nonce"];
    let parts: Vec<&str> = text.split(',').collect();
    if parts.len() != KEYS.len() {
        return Err("not a SunX login or withdrawal");
    }
    let mut v = [""; 6];
    for (i, p) in parts.iter().enumerate() {
        v[i] = p.strip_prefix(KEYS[i]).and_then(|r| r.strip_prefix(':')).ok_or("not a SunX login or withdrawal")?;
    }
    if crate::tron::address(v[0])? != crate::tron::address(&g.self_address)? {
        return Err("a SunX withdrawal must go to the account itself");
    }
    if v[1] != "usdt" || v[2] != "trc20usdt" {
        return Err("only USDT withdrawals on TRON");
    }
    if !decimal(v[3]) || !decimal(v[4]) || !alnum(v[5], 8, 64) {
        return Err("bad SunX withdrawal");
    }
    Ok(())
}

/// TronWeb's hashMessage (signMessageV2).
pub fn digest(msg: &[u8]) -> [u8; 32] {
    let mut b = PREFIX.to_vec();
    b.extend_from_slice(msg.len().to_string().as_bytes());
    b.extend_from_slice(msg);
    env::keccak256_array(&b)
}
