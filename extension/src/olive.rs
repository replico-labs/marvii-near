//! Olive options (Solana), through the account's Chain Signatures key.
//!
//! Olive's own service builds each trade: the agent asks Olive's API for a
//! quote and gets back a prepared v0 transaction (the account pays and is
//! the only signer; protocol and market accounts come through lookup
//! tables). A Swig account can't sign these, but this account's key can.
//! The extension never builds Olive's message itself: it decodes the exact
//! bytes the agent sends, checks every instruction, and signs only those
//! bytes. Olive's API also needs a sign-in, once: a fixed-format text the
//! account signs as a message, checked line by line here.
//!
//! Layouts are from Olive's own SDK (`@olive-so/solana-sdk` 5.6.0, its V14
//! schema and `taker/verify.js`), discriminators sha256("global:<name>")[..8]
//! as its `ixDiscriminator` computes them.
//!
//! Rules for a transaction:
//! - a legacy or v0 message with one signature, the account's, and the
//!   account as fee payer;
//! - only ComputeBudget (price at most `MAX_CU_PRICE`), the Ed25519
//!   signature check (the maker's quote and Pyth's price print), and Olive's
//!   taker instructions: `push_marks_lazer`, `accept_entry_quote` (buy),
//!   `accept_exit_quote` and `accept_sale_quote` (sell), `redeem_position`
//!   and `close_position`. Every other Olive instruction is refused,
//!   `transfer_position` included;
//! - every account that carries the account's identity or money is a static
//!   key of the message, never loaded through a table: the signer, the rent
//!   payer, and the USDC account money leaves from or returns to, which must
//!   be the account's own associated token account;
//! - a buy puts up no collateral, and counts its premium plus the largest fee
//!   the program can take (the quote's `fee_bps` of the premium) against
//!   `spl:<mint>`; the new position's rent and the network fee count against
//!   `sol`.
//!
//! What the extension can't see: the accounts Olive's tables load. None of
//! them can sign, and only Olive's instructions run with the account's
//! signature, so they can only name which of Olive's markets and makers a
//! trade uses. Olive's program checks those itself. A bad price is bounded
//! by the caps, as for the other venues.

use crate::rules::SolGrant;
use crate::sol::{self, b58, fmt};

/// Olive's options program on mainnet and on devnet (the SDK's
/// `program-id.js`; mainnet checked on Solana Explorer by the owner).
pub const OLIVE: [&str; 2] = ["xHLiWZQ6dPaw64JtygL1HkqPCRNBWKmmWwLUFv5PyKR", "DmG4uXAhnyoZ2ufV29v4NEhWrAMzjL4AoKJbUZpWFjJq"];
pub const ED25519: &str = "Ed25519SigVerify111111111111111111111111111";
/// The hosts Olive's sign-in text may name (the SDK's API URLs).
pub const API_HOSTS: [&str; 2] = ["api.olive.ag", "devnet-api.olive.ag"];

const PUSH_MARKS_LAZER: [u8; 8] = [0x68, 0x1a, 0xd4, 0x95, 0x2b, 0x4d, 0x82, 0x93];
const ACCEPT_ENTRY: [u8; 8] = [0x76, 0x80, 0x53, 0x87, 0xa6, 0x1c, 0x13, 0xb4];
const ACCEPT_EXIT: [u8; 8] = [0xd5, 0x3f, 0x64, 0x9f, 0x51, 0xc7, 0x67, 0x78];
const ACCEPT_SALE: [u8; 8] = [0xe7, 0x4c, 0xe4, 0xf7, 0x6c, 0x3c, 0x1d, 0x5b];
const REDEEM: [u8; 8] = [0x33, 0x8a, 0x31, 0xe5, 0x21, 0xd8, 0x13, 0x61];
const CLOSE: [u8; 8] = [0x7b, 0x86, 0x51, 0x00, 0x31, 0x44, 0x62, 0x62];

/// The highest fee rate Olive's program can be set to (the SDK's
/// `MAX_PROTOCOL_FEE_CAP_BPS`).
pub const MAX_FEE_BPS: u16 = 1_250;
/// A quote has at most this many legs (the SDK's `MAX_QUOTE_LEGS` is 4).
const MAX_LEGS: usize = 4;
/// Rent for a new Position (324 bytes + the 8-byte discriminator).
pub const POSITION_RENT: u128 = (324 + 8 + 128) * 6960;
/// The longest sign-in text accepted.
const MAX_SIGN_IN: usize = 1024;

/// An account of the message: a static key, or one loaded through a table.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum Acct {
    Static([u8; 32]),
    Loaded,
}

pub(crate) struct Ix {
    pub program: [u8; 32],
    pub accounts: Vec<Acct>,
    /// Whether the message marks each account writable (a read-only
    /// account can't be debited).
    pub writable: Vec<bool>,
    pub data: Vec<u8>,
}

struct Reader<'a> {
    b: &'a [u8],
    at: usize,
}

impl<'a> Reader<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8], &'static str> {
        let end = self.at.checked_add(n).ok_or("bad message")?;
        let s = self.b.get(self.at..end).ok_or("message too short")?;
        self.at = end;
        Ok(s)
    }
    fn u8(&mut self) -> Result<u8, &'static str> {
        Ok(self.take(1)?[0])
    }
    /// Solana's compact-u16, in its shortest form only.
    fn len(&mut self) -> Result<usize, &'static str> {
        let mut v = 0usize;
        for i in 0..3 {
            let b = self.u8()?;
            v |= ((b & 0x7f) as usize) << (7 * i);
            if b & 0x80 == 0 {
                if i > 0 && b == 0 {
                    return Err("bad length");
                }
                return Ok(v);
            }
        }
        Err("bad length")
    }
    fn key(&mut self) -> Result<[u8; 32], &'static str> {
        Ok(self.take(32)?.try_into().unwrap())
    }
}

/// Decodes a legacy or v0 message. Returns its instructions with every
/// account resolved to a static key or marked as loaded. The account pays
/// and signs first; `cosigners` are the venue's own keys that must sign
/// after it (World's Lander, Magic Eden's notary), each exactly once.
pub(crate) fn decode(msg: &[u8], me: &[u8; 32], cosigners: &[[u8; 32]]) -> Result<Vec<Ix>, &'static str> {
    if msg.len() > sol::MAX_MESSAGE {
        return Err("transaction too large");
    }
    let mut r = Reader { b: msg, at: 0 };
    let first = r.u8()?;
    let v0 = first & 0x80 != 0;
    let signers = if v0 {
        if first != 0x80 {
            return Err("only legacy and v0 messages");
        }
        r.u8()?
    } else {
        first
    };
    let ro_signed = r.u8()?;
    let ro_unsigned = r.u8()? as usize;
    if signers as usize != 1 + cosigners.len() || ro_signed as usize > cosigners.len() {
        return Err("the account must be the only signer");
    }
    let n = r.len()?;
    if n == 0 || n > 64 {
        return Err("bad account list");
    }
    let mut keys = Vec::with_capacity(n);
    for _ in 0..n {
        keys.push(r.key()?);
    }
    if keys[0] != *me {
        return Err("the account must pay the fee");
    }
    // The other signers are exactly the venue's co-signers.
    let others = &keys[1..signers as usize];
    if cosigners.iter().any(|c| others.iter().filter(|k| *k == c).count() != 1) {
        return Err("the account must be the only signer");
    }
    let _blockhash = r.take(32)?;
    let count = r.len()?;
    if count == 0 || count > 12 {
        return Err("1 to 12 instructions");
    }
    let mut raw = vec![];
    for _ in 0..count {
        let p = r.u8()? as usize;
        let na = r.len()?;
        let accounts = r.take(na)?.to_vec();
        let nd = r.len()?;
        raw.push((p, accounts, r.take(nd)?.to_vec()));
    }
    let (mut loaded, mut loaded_writable) = (0usize, 0usize);
    if v0 {
        let tables = r.len()?;
        if tables > 2 {
            return Err("at most two lookup tables");
        }
        for _ in 0..tables {
            r.take(32)?;
            let w = r.len()?;
            r.take(w)?;
            let ro = r.len()?;
            r.take(ro)?;
            loaded += w + ro;
            loaded_writable += w;
        }
    }
    if r.at != msg.len() {
        return Err("trailing bytes");
    }
    if n + loaded > 256 {
        return Err("too many accounts");
    }
    let (signers, ro_signed) = (signers as usize, ro_signed as usize);
    if ro_unsigned > n - signers {
        return Err("bad account list");
    }
    // Static keys: signers, then the rest, each group writable first; then
    // every table's writable addresses, then every table's read-only ones.
    let writable = |i: usize| {
        if i < signers {
            i < signers - ro_signed
        } else if i < n {
            i < n - ro_unsigned
        } else {
            i - n < loaded_writable
        }
    };
    raw.into_iter()
        .map(|(p, accounts, data)| {
            // A program is always a static key (the runtime requires it).
            let program = *keys.get(p).ok_or("a program must be a static key")?;
            let accounts_idx = accounts.clone();
            let accounts = accounts
                .iter()
                .map(|&i| {
                    let i = i as usize;
                    if i < n {
                        Ok(Acct::Static(keys[i]))
                    } else if i < n + loaded {
                        Ok(Acct::Loaded)
                    } else {
                        Err("account index out of range")
                    }
                })
                .collect::<Result<_, &'static str>>()?;
            let writable = accounts_idx.iter().map(|&i| writable(i as usize)).collect();
            Ok(Ix { program, accounts, writable, data })
        })
        .collect()
}

pub(crate) fn at(ix: &Ix, i: usize) -> Result<[u8; 32], &'static str> {
    match ix.accounts.get(i).ok_or("missing account")? {
        Acct::Static(k) => Ok(*k),
        Acct::Loaded => Err("the account's identity and money accounts must be static keys"),
    }
}

pub(crate) fn u16_at(d: &[u8], o: usize) -> Result<u16, &'static str> {
    Ok(u16::from_le_bytes(d.get(o..o + 2).ok_or("bad Olive data")?.try_into().unwrap()))
}
pub(crate) fn u64_at(d: &[u8], o: usize) -> Result<u64, &'static str> {
    Ok(u64::from_le_bytes(d.get(o..o + 8).ok_or("bad Olive data")?.try_into().unwrap()))
}

/// The account's own associated token account for the mint at `mint_i`,
/// and the mint. The token program is the instruction's `token_i`.
fn own_usdc(me: &[u8; 32], ix: &Ix, mint_i: usize, token_i: usize, bump: u8) -> Result<([u8; 32], [u8; 32]), &'static str> {
    let mint = at(ix, mint_i)?;
    let tp = at(ix, token_i)?;
    if tp != b58(sol::TOKEN)? && tp != b58(sol::TOKEN_2022)? {
        return Err("unknown token program");
    }
    Ok((sol::ata(me, &mint, &tp, bump), mint))
}

/// The premium a buy pays and the largest fee on it: `ceil(premium × fill /
/// qty)` for a one-leg quote (the SDK's `fillPremium`), the whole premium
/// otherwise, plus `floor(that × fee_bps / 10,000)`.
fn entry_cost(d: &[u8]) -> Result<u128, &'static str> {
    // disc 8 | portfolio u16 | premium i64 | user_collateral u64 | fee_bps u16
    // | ref_price u64 | max_dev u16 | issued_at i64 | expiry i64 | nonce u64
    // | ext 16 | legs u32 + 26 each | fill_qty u64
    let premium = u64_at(d, 10)? as i64;
    let collateral = u64_at(d, 18)?;
    let fee_bps = u16_at(d, 26)?;
    let legs = u32::from_le_bytes(d.get(78..82).ok_or("bad Olive data")?.try_into().unwrap()) as usize;
    if premium < 0 || collateral != 0 || fee_bps > MAX_FEE_BPS || legs == 0 || legs > MAX_LEGS || d.len() != 82 + 26 * legs + 8 {
        return Err("a buy must be long, with no collateral and a fee within Olive's cap");
    }
    let fill = u64_at(d, 82 + 26 * legs)? as u128;
    let premium = premium as u128;
    let paid = if legs == 1 {
        // The leg: kind u8 | side u8 | maturity i64 | strike u64 | qty u64.
        let qty = u64_at(d, 82 + 18)? as u128;
        if qty == 0 || fill == 0 || fill > qty {
            return Err("fill above the quote's size");
        }
        (premium * fill).div_ceil(qty)
    } else {
        premium
    };
    Ok(paid + paid * fee_bps as u128 / 10_000)
}

/// Checks a message Olive prepared and returns what it spends.
pub fn check_tx(g: &SolGrant, msg: &[u8], usdc_bump: u8, queued: bool) -> Result<Vec<(String, u128)>, &'static str> {
    let me = b58(&g.self_address)?;
    let ixs = decode(msg, &me, &[])?;
    let mut spends: Vec<(String, u128)> = vec![];
    let mut add = |asset: String, v: u128| match spends.iter_mut().find(|(a, _)| *a == asset) {
        Some((_, x)) => *x += v,
        None => spends.push((asset, v)),
    };
    let (mut limit, mut price) = (None, 0u64);
    let mut trades = 0;
    let cb = b58(sol::COMPUTE_BUDGET)?;
    let ed = b58(ED25519)?;
    for ix in &ixs {
        if ix.program == cb {
            compute_budget(ix, &mut limit, &mut price)?;
            continue;
        }
        if ix.program == ed {
            if !ix.accounts.is_empty() {
                return Err("unexpected Ed25519 accounts");
            }
            continue;
        }
        let p = fmt(&ix.program);
        if !OLIVE.contains(&p.as_str()) {
            return Err("only Olive's program");
        }
        sol_venue(g, &p, queued)?;
        let disc: [u8; 8] = ix.data.get(..8).ok_or("bad Olive data")?.try_into().unwrap();
        // The positions of the accounts each instruction names (the V14
        // schema's order).
        match disc {
            PUSH_MARKS_LAZER if ix.accounts.len() == 3 && ix.data.len() == 8 => {}
            ACCEPT_ENTRY => {
                // user, rent_payer, protocol, fee_destination, market,
                // market_mark, market_exposure, maker, pool_vault, bucket,
                // usdc_mint, user_usdc_source, premium_receiver, position,
                // token_program, instructions, system_program
                if ix.accounts.len() != 17 || at(ix, 0)? != me || at(ix, 1)? != me {
                    return Err("the account must buy and pay the rent");
                }
                let (usdc, mint) = own_usdc(&me, ix, 10, 14, usdc_bump)?;
                if at(ix, 11)? != usdc {
                    return Err("the premium must come from the account's own USDC");
                }
                at(ix, 13)?;
                add(format!("spl:{}", fmt(&mint)), entry_cost(&ix.data)?);
                add("sol".into(), POSITION_RENT);
                trades += 1;
            }
            ACCEPT_EXIT if ix.data.len() == 72 => {
                // owner, protocol, position, maker, market, market_mark,
                // market_exposure, bucket, exit_delegate, usdc_mint,
                // exit_source, owner_usdc_destination, token_program,
                // instructions
                if ix.accounts.len() != 14 || at(ix, 0)? != me {
                    return Err("the account must own the position");
                }
                let (usdc, _) = own_usdc(&me, ix, 9, 12, usdc_bump)?;
                if at(ix, 11)? != usdc {
                    return Err("the proceeds must go to the account's own USDC");
                }
                trades += 1;
            }
            ACCEPT_SALE if ix.data.len() == 82 => {
                // owner, protocol, position, bucket, carrier, buyer,
                // buyer_exit_delegate, market_mark, usdc_mint,
                // buyer_funding_source, owner_usdc_destination,
                // fee_destination, insurance_fund, token_program,
                // instructions
                if ix.accounts.len() != 15 || at(ix, 0)? != me {
                    return Err("the account must own the position");
                }
                let (usdc, _) = own_usdc(&me, ix, 8, 13, usdc_bump)?;
                if at(ix, 10)? != usdc {
                    return Err("the proceeds must go to the account's own USDC");
                }
                trades += 1;
            }
            REDEEM if ix.data.len() == 8 => {
                // caller, protocol, position, bucket, record, claims_vault,
                // usdc_mint, destination, owner, token_program
                if ix.accounts.len() != 10 || at(ix, 0)? != me || at(ix, 8)? != me {
                    return Err("only the account's own positions");
                }
                let (usdc, _) = own_usdc(&me, ix, 6, 9, usdc_bump)?;
                if at(ix, 7)? != usdc {
                    return Err("the payout must go to the account's own USDC");
                }
            }
            CLOSE if ix.data.len() == 8 => {
                // position, recipient (the rent back)
                if ix.accounts.len() != 2 || at(ix, 1)? != me {
                    return Err("the rent must come back to the account");
                }
            }
            _ => return Err("an Olive instruction the extension doesn't allow"),
        }
    }
    if trades > 1 {
        return Err("one trade per transaction");
    }
    add("sol".into(), network_fee(limit, price, ixs.len(), 1));
    Ok(spends)
}

/// One compute limit and one price at most, the price capped.
pub(crate) fn compute_budget(ix: &Ix, limit: &mut Option<u64>, price: &mut u64) -> Result<(), &'static str> {
    match ix.data.first() {
        Some(2) if ix.data.len() == 5 && ix.accounts.is_empty() && limit.is_none() => {
            *limit = Some(u32::from_le_bytes(ix.data[1..5].try_into().unwrap()) as u64)
        }
        Some(3) if ix.data.len() == 9 && ix.accounts.is_empty() && *price == 0 => {
            *price = u64::from_le_bytes(ix.data[1..9].try_into().unwrap());
            if *price > sol::MAX_CU_PRICE {
                return Err("priority fee too high");
            }
        }
        _ => return Err("only one compute limit and one price"),
    }
    Ok(())
}

/// What the account pays in fees, in lamports: 5,000 per signature the fee
/// payer covers, plus the priority fee (price × limit, rounded up).
pub(crate) fn network_fee(limit: Option<u64>, price: u64, ixs: usize, signatures: u128) -> u128 {
    let limit = limit.unwrap_or(200_000 * ixs as u64);
    5_000 * signatures + ((price as u128) * (limit as u128)).div_ceil(1_000_000)
}

pub(crate) fn sol_venue(g: &SolGrant, program: &str, queued: bool) -> Result<(), &'static str> {
    if queued || g.venues.iter().any(|v| v.program == program && v.scope == program) {
        Ok(())
    } else {
        Err("not an allowed venue")
    }
}

/// Checks Olive's sign-in text: printable ASCII lines, the header, the API
/// host, and exactly one `Wallet:` line naming the account. A `Program:`
/// line, if any, must name Olive's program.
///
/// Such text can never be a Solana transaction: its first byte, read as the
/// number of signatures (`O`, 79), needs 79 signatures and 79 keys, far more
/// than a transaction can hold.
pub fn check_sign_in(g: &SolGrant, text: &str) -> Result<(), &'static str> {
    if text.len() > MAX_SIGN_IN || !text.bytes().all(|c| c == b'\n' || (0x20..0x7f).contains(&c)) {
        return Err("not Olive's sign-in text");
    }
    if !OLIVE.iter().any(|p| g.venues.iter().any(|v| v.program == *p && v.scope == *p)) {
        return Err("not an allowed venue");
    }
    let lines: Vec<&str> = text.split('\n').collect();
    if lines.first() != Some(&"Olive API sign-in") || !API_HOSTS.iter().any(|h| lines.get(1) == Some(&format!("Domain: {h}").as_str())) {
        return Err("not Olive's sign-in text");
    }
    let one = |label: &str| -> Vec<&str> { lines.iter().filter_map(|l| l.strip_prefix(label)).collect() };
    if one("Wallet: ") != [g.self_address.as_str()] {
        return Err("the sign-in must name the account");
    }
    let programs = one("Program: ");
    if programs.len() > 1 || programs.iter().any(|p| !OLIVE.contains(p)) {
        return Err("the sign-in names another program");
    }
    Ok(())
}
