//! World prediction markets (Solana), through the account's Chain
//! Signatures key, like Olive (olive.rs).
//!
//! World's `/order` API prepares each trade as a v0 transaction: the account
//! pays and signs, and World's Lander adds World's own signature before
//! sending it (docs.world.xyz, "Transaction Submission"). The extension
//! decodes those exact bytes, checks every instruction, and signs only them.
//!
//! A trade is DFlow's `swap_with_destination` (layout from DFlow's Anchor
//! IDL, published on-chain for `DF1ow4tspf…`; it decodes every World trade
//! sampled on mainnet on 2 January 2027 byte for byte) whose route is one
//! `WorldPredictionMarketSwap`, plus World's own user-settings instructions
//! (docs.world.xyz, "Onchain Reference"; discriminators
//! sha256("global:<name>")[..8], matching the mainnet trades).
//!
//! Rules:
//! - the account pays, signs first, and the only other signer is Lander;
//! - only ComputeBudget, that one DFlow instruction, and World's
//!   `create_user_settings_idempotent` and `update_user_settings_v2`;
//! - the swap: the account is the token authority and owns the destination,
//!   its own associated token account for the output mint; no platform fee
//!   (`platform_fee_bps` and the route's `platform_fee_scale` both zero, so
//!   no fee account of anyone's choosing is paid); DFlow's own fee at most
//!   `MAX_DFLOW_FEE_SCALE`; slippage at most `MAX_SLIPPAGE_BPS`;
//! - the settings: the account's own, and the payout receiver only cleared
//!   or set to the account. World pays every future auto-redemption to that
//!   receiver, so it is the one setting that could send winnings elsewhere;
//! - a buy (output not CASH) counts its input against `spl:<CASH>`; a sale
//!   (output CASH) spends outcome tokens and pays CASH back to the account.
//!   Rent for the outcome token account and the settings account counts
//!   against `sol`, with the network fee for both signatures.
//!
//! What the extension can't see: the accounts DFlow's route loads through
//! tables. None can sign, and the output goes only to the account, checked
//! against the quote and slippage by DFlow's program.

use crate::olive::{at, compute_budget, decode, network_fee, sol_venue, u16_at, u64_at, Ix};
use crate::rules::SolGrant;
use crate::sol::{self, b58};

/// World's prediction market program (docs.world.xyz, "Onchain Reference").
pub const WORLD: &str = "prediCtPZCttYMvm2W3PtxmMxLmT1dtN7riU6Cxh6tM";
/// CASH, World's settlement mint (a Token-2022 mint, checked on mainnet).
pub const CASH: &str = "CASHx9KJUStyftLFWGvEVf59SGeG9sh5FfcnZMVPCASH";
/// DFlow's router, which World's trades go through.
pub const DFLOW: &str = "DF1ow4tspfHX9JwWJsAb9epbkA8hmpSEAtxXy1V27QBH";
/// World's transaction submitter, the co-signer of every trade.
pub const LANDER: &str = "LanderCPY8SMqLtqft8QHJSWe1efUTo8BSsqyGM6jXA";

const SWAP_WITH_DESTINATION: [u8; 8] = [0xa8, 0xac, 0x18, 0x4d, 0xc5, 0x9c, 0x87, 0x65];
const CREATE_SETTINGS_IDEMPOTENT: [u8; 8] = [0x8e, 0x64, 0x3f, 0xfe, 0xcb, 0x32, 0x43, 0x61];
const UPDATE_SETTINGS_V2: [u8; 8] = [0x1c, 0xcb, 0xdc, 0x67, 0x77, 0x98, 0x5d, 0x72];

/// DFlow's `Action` variants a World trade uses (their index in the IDL).
const RECORD_ID: u8 = 37;
const INCLUDE_ACCOUNT: u8 = 45;
const WORLD_SWAP: u8 = 57;
const INIT_ATA_IDEMPOTENT: u8 = 60;

/// World's own slippage default (every sampled API trade used at most it
/// unless the caller raised it).
pub const MAX_SLIPPAGE_BPS: u16 = 1_000;
/// DFlow's fee scale (3 implied decimals; 10 on every sampled trade).
pub const MAX_DFLOW_FEE_SCALE: u16 = 50;
/// Rent for the outcome token account (a Token-2022 account with its
/// extensions, bounded at 200 bytes) and for UserSettings (8 + 32 + 1 + 32 +
/// 40 bytes).
pub const OUTCOME_ACCOUNT_RENT: u128 = (200 + 128) * 6960;
pub const SETTINGS_RENT: u128 = (113 + 128) * 6960;

struct Swap {
    amount: u64,
    init_ata: bool,
}

/// Decodes `SwapParams` (the IDL's order: actions, quoted_out_amount u64,
/// slippage_bps u16, platform_fee_bps u16) and checks the route.
fn swap_params(d: &[u8]) -> Result<Swap, &'static str> {
    let bad = "a DFlow route the extension doesn't allow";
    let mut at = 8usize;
    let take = |at: &mut usize, n: usize| -> Result<usize, &'static str> {
        let s = *at;
        *at = at.checked_add(n).filter(|e| *e <= d.len()).ok_or("bad DFlow data")?;
        Ok(s)
    };
    let n = u32::from_le_bytes(d.get(8..12).ok_or("bad DFlow data")?.try_into().unwrap()) as usize;
    at += 4;
    if n == 0 || n > 8 {
        return Err(bad);
    }
    let (mut swap, mut init_ata, mut records) = (None, false, 0);
    for _ in 0..n {
        let v = d[take(&mut at, 1)?];
        match v {
            RECORD_ID => {
                take(&mut at, 76)?;
                records += 1;
            }
            INCLUDE_ACCOUNT => {}
            INIT_ATA_IDEMPOTENT => init_ata = true,
            WORLD_SWAP => {
                // candidate_actions (each a one-byte variant 0..=2 with a
                // one-byte option), amount u64, orchestrator flags u8,
                // platform_fee_scale u16, dflow_fee_scale u16.
                let c = u32::from_le_bytes(d[take(&mut at, 4)?..at].try_into().unwrap()) as usize;
                if c == 0 || c > 3 {
                    return Err(bad);
                }
                for _ in 0..c {
                    let i = take(&mut at, 2)?;
                    if d[i] > 2 {
                        return Err(bad);
                    }
                }
                let amount = u64_at(d, take(&mut at, 8)?)?;
                take(&mut at, 1)?;
                let platform = u16_at(d, take(&mut at, 2)?)?;
                let dflow = u16_at(d, take(&mut at, 2)?)?;
                if platform != 0 {
                    return Err("no platform fee");
                }
                if dflow > MAX_DFLOW_FEE_SCALE {
                    return Err("DFlow's fee is above its cap");
                }
                if swap.replace(amount).is_some() {
                    return Err(bad);
                }
            }
            _ => return Err(bad),
        }
    }
    let amount = swap.ok_or(bad)?;
    if records > 1 {
        return Err(bad);
    }
    let _quoted = u64_at(d, take(&mut at, 8)?)?;
    let slippage = u16_at(d, take(&mut at, 2)?)?;
    let fee = u16_at(d, take(&mut at, 2)?)?;
    if at != d.len() {
        return Err("bad DFlow data");
    }
    if fee != 0 {
        return Err("no platform fee");
    }
    if slippage > MAX_SLIPPAGE_BPS {
        return Err("slippage above the limit");
    }
    Ok(Swap { amount, init_ata })
}

/// Checks a message World's API prepared and returns what it spends.
/// `dest_bump` is the bump of the account's own token account for the
/// swap's output mint (Token-2022).
pub fn check_tx(g: &SolGrant, msg: &[u8], dest_bump: u8, queued: bool) -> Result<Vec<(String, u128)>, &'static str> {
    let me = b58(&g.self_address)?;
    let ixs: Vec<Ix> = decode(msg, &me, &[b58(LANDER)?])?;
    sol_venue(g, WORLD, queued)?;
    let (cb, dflow, world, cash, t22) = (b58(sol::COMPUTE_BUDGET)?, b58(DFLOW)?, b58(WORLD)?, b58(CASH)?, b58(sol::TOKEN_2022)?);
    let mut spends: Vec<(String, u128)> = vec![];
    let mut add = |asset: String, v: u128| match spends.iter_mut().find(|(a, _)| *a == asset) {
        Some((_, x)) => *x += v,
        None => spends.push((asset, v)),
    };
    let (mut limit, mut price, mut swaps) = (None, 0u64, 0);
    for ix in &ixs {
        if ix.program == cb {
            compute_budget(ix, &mut limit, &mut price)?;
        } else if ix.program == dflow {
            if ix.data.get(..8) != Some(&SWAP_WITH_DESTINATION[..]) {
                return Err("a DFlow instruction the extension doesn't allow");
            }
            // token_program, associated_token_program, system_program,
            // user_token_authority, destination_token_account,
            // destination_token_authority, destination_mint, event_authority,
            // program; then the route's accounts.
            if ix.accounts.len() < 9 || at(ix, 3)? != me || at(ix, 5)? != me {
                return Err("the account must trade and receive the output");
            }
            let mint = at(ix, 6)?;
            if at(ix, 4)? != sol::ata(&me, &mint, &t22, dest_bump) {
                return Err("the output must go to the account's own token account");
            }
            let s = swap_params(&ix.data)?;
            if mint != cash {
                add(format!("spl:{CASH}"), s.amount as u128);
            }
            if s.init_ata {
                add("sol".into(), OUTCOME_ACCOUNT_RENT);
            }
            swaps += 1;
        } else if ix.program == world {
            match ix.data.get(..8).ok_or("bad World data")? {
                d if d == CREATE_SETTINGS_IDEMPOTENT => {
                    // user, payer, user_settings, system_program
                    if ix.data.len() != 8 || ix.accounts.len() != 4 || at(ix, 0)? != me || at(ix, 1)? != me {
                        return Err("only the account's own settings");
                    }
                    add("sol".into(), SETTINGS_RENT);
                }
                d if d == UPDATE_SETTINGS_V2 => {
                    // user, user_settings; auto_redeem_disabled bool,
                    // payout_receiver Option<Pubkey>.
                    if ix.accounts.len() != 2 || at(ix, 0)? != me || ix.data.get(8).map_or(true, |b| *b > 1) {
                        return Err("only the account's own settings");
                    }
                    let ok = match ix.data.get(9) {
                        Some(0) => ix.data.len() == 10,
                        Some(1) => ix.data.len() == 42 && ix.data[10..42] == me,
                        _ => false,
                    };
                    if !ok {
                        return Err("winnings must be paid to the account");
                    }
                }
                _ => return Err("a World instruction the extension doesn't allow"),
            }
        } else {
            return Err("only World's trades");
        }
    }
    if swaps != 1 {
        return Err("one trade per transaction");
    }
    add("sol".into(), network_fee(limit, price, ixs.len(), 2));
    Ok(spends)
}
