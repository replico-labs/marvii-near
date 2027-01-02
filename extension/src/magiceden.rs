//! Magic Eden's M2 marketplace (Solana), through the account's Chain
//! Signatures key, like Olive and World.
//!
//! Magic Eden's API prepares each listing and buy; the account pays and signs
//! first, and Magic Eden's notary (`NTYeYJ…`) co-signs. Every M2 transaction
//! sampled on mainnet on 2 January 2027 had exactly those two signers. The
//! extension decodes the exact message, checks every instruction and signs
//! only it. Layouts come from M2's Anchor IDL, published on-chain for
//! `M2mx93…`; discriminators are sha256("global:<name>")[..8] and match the
//! mainnet transactions.
//!
//! Allowed, with the account as the wallet (and payer) in each:
//! - listings, at or above the grant's NFT floor, one NFT each, in SOL:
//!   `sell` (SPL NFTs), `mip1_sell` (programmable NFTs), `core_sell` (Core
//!   assets, uncompressed, priced in SOL visibly). The sale pays the listing's wallet, so proceeds
//!   reach only the account;
//! - cancels: `cancel_sell`, `core_cancel_sell`;
//! - buys: `deposit` (SOL into the account's own escrow, counted against
//!   `sol`), `buy_v2`, and `execute_sale_v2`, `mip1_execute_sale_v2` or
//!   `core_execute_sale_v2` with the account as buyer, the NFT into its own
//!   token account, and Core sales paid in SOL only;
//! - `withdraw` from the account's escrow, which pays the wallet back.
//!
//! A sale may list up to 8 more accounts after the IDL's (the real Core
//! sale sampled lists 2: the creators its royalties go to). The price, fees
//! and royalties of a SOL buy all come out of the escrow,
//! so the deposits bound what a buy can spend. A Core sale could instead pay
//! from a token account; Magic Eden loads those accounts from a lookup
//! table, which the extension can't read, so it requires the payment source
//! to be read-only in the message, which means nothing can be taken from it.
//! Rent for trade states and token accounts counts against `sol`, with the
//! network fee for every signature (the fee payer pays the notary's too).
//!
//! Not checked: which auction house a listing names. Magic Eden's
//! (`E8cU1W…`, SOL) is often loaded from a table; M2 keeps auction houses
//! under Magic Eden's own authority, unverified beyond the IDL.
//!
//! Not allowed: cancelling a programmable-NFT listing (`mip1_cancel_sell`;
//! which of its accounts receives the NFT isn't clear from the IDL alone),
//! MMM pools, and everything else.

use crate::olive::{at, compute_budget, decode, network_fee, sol_venue, u16_at, u64_at, Acct, Ix};
use crate::rules::SolGrant;
use crate::sol::{self, b58};

/// Magic Eden's M2 program.
pub const M2: &str = "M2mx93ekt1fmXSVkTrUL9xVFHkmME8HTUi5Cyc5aF7K";
/// Magic Eden's notary, the co-signer of every M2 transaction sampled.
pub const NOTARY: &str = "NTYeYJ1wr4bpM5xo6zx5En44SvJFAd35zTxxNoERYqd";
/// Metaplex Core, whose assets `core_*` trade.
pub const CORE: &str = "CoREENxT6tW1HoK8ypY1SxRMZTcVPm7R94rH4PZNhX7d";

const SELL: [u8; 8] = [0x33, 0xe6, 0x85, 0xa4, 0x01, 0x7f, 0x83, 0xad];
const MIP1_SELL: [u8; 8] = [0x3a, 0x32, 0xac, 0x6f, 0xa6, 0x97, 0x16, 0x5e];
const CORE_SELL: [u8; 8] = [0x1f, 0xf3, 0xf7, 0x3b, 0x86, 0x53, 0xa5, 0xda];
const CANCEL_SELL: [u8; 8] = [0xc6, 0xc6, 0x82, 0xcb, 0xa3, 0x5f, 0xaf, 0x4b];
const CORE_CANCEL_SELL: [u8; 8] = [0x42, 0x44, 0x27, 0xed, 0x09, 0xf7, 0x7a, 0xfd];
const DEPOSIT: [u8; 8] = [0xf2, 0x23, 0xc6, 0x89, 0x52, 0xe1, 0xf2, 0xb6];
const WITHDRAW: [u8; 8] = [0xb7, 0x12, 0x46, 0x9c, 0x94, 0x6d, 0xa1, 0x22];
const BUY_V2: [u8; 8] = [0xb8, 0x17, 0xee, 0x61, 0x67, 0xc5, 0xd3, 0x3d];
const EXECUTE_SALE_V2: [u8; 8] = [0x5b, 0xdc, 0x31, 0xdf, 0xcc, 0x81, 0x35, 0xc1];
const MIP1_EXECUTE_SALE_V2: [u8; 8] = [0xec, 0xa3, 0xcc, 0xad, 0x47, 0x90, 0xeb, 0x76];
const CORE_EXECUTE_SALE_V2: [u8; 8] = [0xd5, 0x62, 0xc5, 0x18, 0xf2, 0x35, 0x9a, 0x23];

/// Rent, from the IDL's account sizes: SellerTradeStateV2 225 bytes,
/// BuyerTradeStateV2 195, and a token account 165.
pub const SELLER_STATE_RENT: u128 = (225 + 128) * 6960;
pub const BUYER_STATE_RENT: u128 = (195 + 128) * 6960;
pub const TOKEN_ACCOUNT_RENT: u128 = (165 + 128) * 6960;

/// Checks a message Magic Eden's API prepared and returns what it spends.
/// `nft_bump` is the bump of the account's own token account for the NFT a
/// buy receives (ignored otherwise).
pub fn check_tx(g: &SolGrant, msg: &[u8], nft_bump: u8, queued: bool) -> Result<Vec<(String, u128)>, &'static str> {
    let me = b58(&g.self_address)?;
    // The notary co-signs listings and buys; a cancel may come without it.
    let (ixs, signatures): (Vec<Ix>, u128) = match decode(msg, &me, &[b58(NOTARY)?]) {
        Err("the account must be the only signer") => (decode(msg, &me, &[])?, 1),
        r => (r?, 2),
    };
    sol_venue(g, M2, queued)?;
    let (cb, m2, core, system) = (b58(sol::COMPUTE_BUDGET)?, b58(M2)?, b58(CORE)?, b58(sol::SYSTEM)?);
    let mut spends: Vec<(String, u128)> = vec![];
    let mut add = |asset: &str, v: u128| match spends.iter_mut().find(|(a, _)| a == asset) {
        Some((_, x)) => *x += v,
        None => spends.push((asset.into(), v)),
    };
    let floor = |price: u64| {
        if g.nft_floor.0 == 0 || (price as u128) < g.nft_floor.0 {
            Err("listing price below the floor")
        } else {
            Ok(())
        }
    };
    let me_at = |ix: &Ix, idxs: &[usize]| -> Result<(), &'static str> {
        for i in idxs {
            if at(ix, *i)? != me {
                return Err("the account must be the wallet");
            }
        }
        Ok(())
    };
    // The NFT must land in the account's own token account for it.
    let own_ata = |ix: &Ix, acct: usize, mint: usize, program: usize| -> Result<(), &'static str> {
        if at(ix, acct)? != sol::ata(&me, &at(ix, mint)?, &at(ix, program)?, nft_bump) {
            return Err("the NFT must go to the account's own token account");
        }
        Ok(())
    };
    let (mut limit, mut price, mut m2_ixs) = (None, 0u64, 0);
    for ix in &ixs {
        if ix.program == cb {
            compute_budget(ix, &mut limit, &mut price)?;
            continue;
        }
        if ix.program != m2 {
            return Err("only Magic Eden's trades");
        }
        m2_ixs += 1;
        let d = &ix.data;
        let n = ix.accounts.len();
        match d.get(..8).ok_or("bad Magic Eden data")? {
            // seller_state_bump u8, program_as_signer_bump u8, buyer_price
            // u64, token_size u64, seller_state_expiry i64.
            x if x == SELL => {
                if n != 15 || d.len() != 34 || u64_at(d, 18)? != 1 {
                    return Err("unexpected Magic Eden listing");
                }
                me_at(ix, &[0])?;
                floor(u64_at(d, 10)?)?;
                add("nft:solana", 1);
                add("sol", SELLER_STATE_RENT + TOKEN_ACCOUNT_RENT);
            }
            // MIP1SellArgs { price u64, expiry i64 }
            x if x == MIP1_SELL => {
                if n != 22 || d.len() != 24 {
                    return Err("unexpected Magic Eden listing");
                }
                me_at(ix, &[0])?;
                floor(u64_at(d, 8)?)?;
                add("nft:solana", 1);
                add("sol", SELLER_STATE_RENT + TOKEN_ACCOUNT_RENT);
            }
            // CoreSellArgs { price u64, expiry i64, compression_proof None }.
            // payment_mint (9) must be the system program, i.e. SOL; a token
            // price would make the SOL floor meaningless. Magic Eden sometimes
            // loads it from a table (2 of 7 sampled), which is refused.
            x if x == CORE_SELL => {
                if n != 12 || d.len() != 25 || d[24] != 0 || ix.accounts[8] != Acct::Static(core) {
                    return Err("unexpected Magic Eden listing");
                }
                if ix.accounts[9] != Acct::Static(system) {
                    return Err("only SOL listings");
                }
                me_at(ix, &[0, 1])?;
                floor(u64_at(d, 8)?)?;
                add("nft:solana", 1);
                add("sol", SELLER_STATE_RENT);
            }
            // buyer_price u64, token_size u64, seller_state_expiry i64.
            x if x == CANCEL_SELL => {
                if n != 9 || d.len() != 32 {
                    return Err("unexpected Magic Eden cancel");
                }
                me_at(ix, &[0])?;
            }
            // CoreCancelSellArgs { compression_proof None }
            x if x == CORE_CANCEL_SELL => {
                if n != 10 || d.len() != 9 || d[8] != 0 {
                    return Err("unexpected Magic Eden cancel");
                }
                me_at(ix, &[0, 1])?;
            }
            // escrow_payment_bump u8, amount u64: wallet → its own escrow.
            x if x == DEPOSIT => {
                if n != 6 || d.len() != 17 {
                    return Err("unexpected Magic Eden deposit");
                }
                me_at(ix, &[0])?;
                add("sol", u64_at(d, 9)? as u128);
            }
            // escrow → the wallet.
            x if x == WITHDRAW => {
                if n != 6 || d.len() != 17 {
                    return Err("unexpected Magic Eden withdrawal");
                }
                me_at(ix, &[0])?;
            }
            // buyer_price u64, token_size u64, buyer_state_expiry i64,
            // buyer_creator_royalty_bp u16, extra_args bytes.
            x if x == BUY_V2 => {
                let extra = d.get(34..38).map(|b| u32::from_le_bytes(b.try_into().unwrap()) as usize);
                if n != 11 || extra.map_or(true, |e| d.len() != 38 + e) || u64_at(d, 16)? != 1 || u16_at(d, 32)? > 10_000 {
                    return Err("unexpected Magic Eden buy");
                }
                me_at(ix, &[0])?;
                add("sol", BUYER_STATE_RENT);
            }
            // buyer, seller, notary, token_account, token_mint, metadata,
            // escrow, buyer_receipt_token_account, … token_program (15).
            x if x == EXECUTE_SALE_V2 => {
                if !(20..=28).contains(&n) || d.len() != 46 {
                    return Err("unexpected Magic Eden sale");
                }
                me_at(ix, &[0])?;
                own_ata(ix, 7, 4, 15)?;
                add("sol", TOKEN_ACCOUNT_RENT);
            }
            // payer, buyer, seller, notary, program_as_signer, token_account,
            // buyer_receipt_token_account (6), token_mint (7), …
            // token_program (24). Args: price u64, maker_fee_bp i16,
            // taker_fee_bp u16.
            x if x == MIP1_EXECUTE_SALE_V2 => {
                if !(27..=35).contains(&n) || d.len() != 20 {
                    return Err("unexpected Magic Eden sale");
                }
                me_at(ix, &[0, 1])?;
                own_ata(ix, 6, 7, 24)?;
                add("sol", TOKEN_ACCOUNT_RENT);
            }
            // payer, buyer, …, payment_mint (16),
            // payment_source_token_account (17), … Args: price u64,
            // maker_fee_bp i16, taker_fee_bp u16, compression_proof None.
            // Paid from the escrow only: the payment source is read-only.
            x if x == CORE_EXECUTE_SALE_V2 => {
                if !(21..=29).contains(&n) || d.len() != 21 || d[20] != 0 {
                    return Err("unexpected Magic Eden sale");
                }
                if ix.writable[17] {
                    return Err("only SOL purchases");
                }
                me_at(ix, &[0, 1])?;
            }
            _ => return Err("a Magic Eden instruction the extension doesn't allow"),
        }
        // The account is always the first account; the rest are Magic
        // Eden's and the counterparty's.
        if ix.accounts.first() != Some(&Acct::Static(me)) {
            return Err("the account must be the wallet");
        }
    }
    if m2_ixs == 0 || m2_ixs > 4 {
        return Err("one Magic Eden trade per transaction");
    }
    add("sol", network_fee(limit, price, ixs.len(), signatures));
    Ok(spends)
}
