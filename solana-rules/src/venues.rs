//! What an agent may do at each venue: the checks of the NEAR extension's
//! Solana rules (near/extension/src/sol.rs), ported to run on-chain before
//! Swig signs. Layouts, discriminators and addresses are the extension's,
//! each with its source noted there.
//!
//! What leaves the account is capped by Swig's own limits on the role, so
//! these checks are about where things go: a venue the grant lists, results
//! back to the account's own token accounts, no fee or referral to anyone
//! else, the account's own Kamino obligation, a Tensor listing never below
//! the floor, Kamino borrowing within its own daily cap.

use pinocchio::{program_error::ProgramError, pubkey::{find_program_address, Pubkey}};

use crate::{Error, Terms};

pub const SYSTEM: Pubkey = [0; 32];
pub const TOKEN: Pubkey = pinocchio_pubkey::pubkey!("TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA");
pub const TOKEN_2022: Pubkey = pinocchio_pubkey::pubkey!("TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb");
pub const ATA: Pubkey = pinocchio_pubkey::pubkey!("ATokenGPvbdGVxr1b2hvZbsiqW5xWH25efTNsLJA8knL");
pub const WSOL: Pubkey = pinocchio_pubkey::pubkey!("So11111111111111111111111111111111111111112");
pub const RENT_SYSVAR: Pubkey = pinocchio_pubkey::pubkey!("SysvarRent111111111111111111111111111111111");
pub const INSTRUCTIONS_SYSVAR: Pubkey = pinocchio_pubkey::pubkey!("Sysvar1nstructions1111111111111111111111111");

/// SPL stake pool programs: Jito's (mainnet, and Jito's devnet deployment) and
/// Sanctum's two forks (single- and multi-validator pools; executable on mainnet,
/// checked 1 January 2027). Each pool is listed in the grant by its address.
pub const STAKE_POOLS: [Pubkey; 4] = [
    pinocchio_pubkey::pubkey!("SPoo1Ku8WFXoNDMHPsrGSTSG1Y47rzgn41SLUNakuHy"),
    pinocchio_pubkey::pubkey!("DPoo15wWDqpPJJtS2MUZ49aRxqz5ZaaJCJP4z8bLuib"),
    pinocchio_pubkey::pubkey!("SP12tWFxD9oJsVWNavTTBZvMbA6gkAmxtVgxdqvyvhY"),
    pinocchio_pubkey::pubkey!("SPMBzsVUuoHA4Jm6KunbsotaahvVikZs1JyTW6iJvbn"),
];
// Swaps and staking added 1 January 2027, each from the program's own IDL:
// Orca, Meteora DLMM, Meteora DAMM v2 and Marinade from their Anchor IDL
// accounts on mainnet; Raydium's from raydium-io/raydium-idl. Program IDs
// checked executable on mainnet.
pub const ORCA: Pubkey = pinocchio_pubkey::pubkey!("whirLbMiicVdio4qvUfM5KAg6Ct8VwpYzGff3uctyCc");
pub const RAYDIUM_CLMM: Pubkey = pinocchio_pubkey::pubkey!("CAMMCzo5YL8w4VFF8KVHrK22GGUsp5VTaW7grrKgrWqK");
pub const RAYDIUM_CPMM: Pubkey = pinocchio_pubkey::pubkey!("CPMMoo8L3F4NbTegBCKVNunggL7H1ZpdTHKxQB5qKP1C");
pub const METEORA_DLMM: Pubkey = pinocchio_pubkey::pubkey!("LBUZKhRxPF3XUpBCjp4YzTKgLccjZhTSDM9YuVaPwxo");
pub const METEORA_DAMM2: Pubkey = pinocchio_pubkey::pubkey!("cpamdpZCGKUy5JxQXB4dcpGPiikHawvSWAd6mEn1sGG");
/// Phoenix perps ("Rise") and Ember, its USDC wrapper, from the NEAR extension
/// (near/extension/src/perps.rs: layouts from @ellipsis-labs/rise 0.6.2,
/// addresses read on mainnet).
pub const PERPS: Pubkey = pinocchio_pubkey::pubkey!("EtrnLzgbS7nMMy5fbD42kXiUzGg8XQzJ972Xtk1cjWih");
pub const EMBER: Pubkey = pinocchio_pubkey::pubkey!("EMBERpYNE6ehWmXymZZS2skiFmCa9V5dp14e1iduM5qy");
const PERPS_LOG_AUTHORITY: Pubkey = pinocchio_pubkey::pubkey!("GdxfTLSsdSY37G6fZoYtdGDSfgFnbT2EmRpuePZxWShS");
const PERPS_GLOBAL_CONFIG: Pubkey = pinocchio_pubkey::pubkey!("2zskx2iyCvb6Stg7RBZkt1f6MrF4dpYtMG3yMvKwqtUZ");
pub const EMBER_STATE: Pubkey = pinocchio_pubkey::pubkey!("6ur7v6AXNpnHeEb6xuk7PyezvZ1i5GrgYyWZkNCpzbRz");
const USDC: Pubkey = pinocchio_pubkey::pubkey!("EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v");
const PHUSD: Pubkey = pinocchio_pubkey::pubkey!("PhUsd11YkbjSaWjFncfAAmatntsjx3MgDR9B6g1ks3A");
const P_DEPOSIT_FUNDS: [u8; 8] = [0xca, 0x27, 0x34, 0xd3, 0x35, 0x14, 0xfa, 0x58];
const P_WITHDRAW_FUNDS: [u8; 8] = [0xf1, 0x24, 0x1d, 0x6f, 0xd0, 0x1f, 0x68, 0xd9];
const P_REGISTER_TRADER: [u8; 8] = [0x4b, 0xf3, 0xe0, 0xa7, 0x01, 0x05, 0x33, 0x20];
const P_DELEGATE_TRADER: [u8; 8] = [0x03, 0xa4, 0xc0, 0x6a, 0x77, 0x5b, 0x7a, 0xe0];
const P_TRANSFER_COLLATERAL: [u8; 8] = [0x9d, 0xa3, 0x3f, 0x1b, 0xf2, 0x48, 0xfb, 0x61];
const P_CHILD_TO_PARENT: [u8; 8] = [0x33, 0x64, 0xb1, 0x73, 0x8b, 0x87, 0xf7, 0x8b];
const P_SYNC_PARENT_TO_CHILD: [u8; 8] = [0xaf, 0x89, 0xd9, 0x0b, 0xeb, 0x27, 0x96, 0x13];
const EMBER_DEPOSIT: [u8; 8] = [242, 35, 198, 137, 82, 225, 242, 182];
const EMBER_WITHDRAW: [u8; 8] = [183, 18, 70, 156, 148, 109, 161, 34];
const PERPS_MAX_SUB: u8 = 31;
pub const MARINADE: Pubkey = pinocchio_pubkey::pubkey!("MarBmsSgKXdrN1egZf5sqe1TMai9K1rChYNDJgjq7aD");
const SWAP_V2: [u8; 8] = [43, 4, 237, 11, 26, 201, 30, 98]; // Orca and Raydium CLMM swap_v2
const CP_SWAP_IN: [u8; 8] = [143, 190, 90, 218, 196, 30, 51, 222];
const CP_SWAP_OUT: [u8; 8] = [55, 217, 98, 86, 163, 74, 180, 173];
const M_SWAP: [u8; 8] = [248, 198, 158, 145, 225, 117, 135, 200]; // Meteora DLMM and DAMM v2 swap
const M_SWAP2: [u8; 8] = [65, 75, 63, 76, 235, 91, 91, 136];
const M_SWAP_EXACT_OUT2: [u8; 8] = [43, 215, 247, 132, 137, 60, 243, 81];
const MAR_DEPOSIT: [u8; 8] = [242, 35, 198, 137, 82, 225, 242, 182];
const MAR_LIQUID_UNSTAKE: [u8; 8] = [30, 30, 119, 240, 191, 227, 12, 16];
pub const KAMINO: Pubkey = pinocchio_pubkey::pubkey!("KLend2g3cP87fffoy8q1mQqGKjrxjC8boSyAYavgmjD");
pub const JUPITER: Pubkey = pinocchio_pubkey::pubkey!("JUP6LkbZbjS1jKKwapdHNy74zcZ3tLUZoi5QNyVTaV4");
pub const PHOENIX: Pubkey = pinocchio_pubkey::pubkey!("PhoeNiXZ8ByJGLkxNfZRnkUfjvmuYqLR89jjFHGqdXY");
pub const TENSOR: Pubkey = pinocchio_pubkey::pubkey!("TCMPhJdwDryooaGtiocG1u3xcYbRpiJzb283XfCZsDp");

const K_REFRESH_RESERVE: [u8; 8] = [2, 218, 138, 235, 79, 201, 25, 102];
const K_DEPOSIT: [u8; 8] = [169, 201, 30, 126, 6, 205, 102, 68];
const K_REDEEM: [u8; 8] = [234, 117, 181, 125, 185, 142, 220, 29];
const K_INIT_USER_METADATA: [u8; 8] = [117, 169, 176, 69, 197, 23, 15, 162];
const K_INIT_OBLIGATION: [u8; 8] = [251, 10, 231, 76, 27, 11, 159, 96];
const K_REFRESH_OBLIGATION: [u8; 8] = [33, 132, 147, 228, 151, 192, 72, 89];
const K_DEPOSIT_COLLATERAL: [u8; 8] = [129, 199, 4, 2, 222, 39, 26, 46];
const K_BORROW: [u8; 8] = [121, 127, 18, 204, 73, 245, 225, 65];
const K_REPAY: [u8; 8] = [145, 178, 13, 225, 76, 240, 147, 72];
const K_WITHDRAW_COLLATERAL: [u8; 8] = [75, 93, 93, 220, 34, 150, 218, 196];
const J_ROUTE: [u8; 8] = [0xe5, 0x17, 0xcb, 0x97, 0x7a, 0xe3, 0xad, 0x2a];
const J_SHARED_ROUTE: [u8; 8] = [0xc1, 0x20, 0x9b, 0x33, 0x41, 0xd6, 0x9c, 0x81];
const T_LIST_LEGACY: [u8; 8] = [6, 110, 255, 18, 16, 36, 8, 30];
const T_BUY_LEGACY: [u8; 8] = [68, 127, 43, 8, 212, 31, 249, 114];
const T_DELIST_LEGACY: [u8; 8] = [88, 35, 231, 184, 110, 218, 149, 23];

/// Phoenix spot markets: market, base mint, quote mint (mainnet, read from
/// each market's header, 13 November 2026).
const PHOENIX_MARKETS: [(Pubkey, Pubkey, Pubkey); 1] = [(
    pinocchio_pubkey::pubkey!("4DoNfFBfF7UokCC2FQzriy7yHK6DY6NVdYpuekQ5pRgg"),
    WSOL,
    pinocchio_pubkey::pubkey!("EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"),
)];

/// The most slippage a Jupiter swap may allow, whatever the grant says.
const JUP_MAX_SLIPPAGE_BPS: u16 = 300;
const DAY: i64 = 86_400;

/// One call Swig will make for the agent.
pub struct Call<'a, 'k> {
    pub program: &'k Pubkey,
    pub acc: &'a dyn Fn(usize) -> Result<&'k Pubkey, ProgramError>,
    pub na: usize,
    pub data: &'a [u8],
    pub wallet: &'k Pubkey,
    /// PhUSD approved to Ember and not yet used by an unwrap in this batch.
    pub ember_approved: &'a core::cell::Cell<u64>,
}

impl<'a, 'k> Call<'a, 'k> {
    fn key(&self, i: usize) -> Result<&'k Pubkey, ProgramError> {
        (self.acc)(i)
    }
    fn n(&self, want: usize) -> Result<(), ProgramError> {
        if self.na == want { Ok(()) } else { Err(Error::NotAllowed.into()) }
    }
    fn at_least(&self, want: usize) -> Result<(), ProgramError> {
        if self.na >= want { Ok(()) } else { Err(Error::NotAllowed.into()) }
    }
    fn me(&self, i: usize) -> Result<(), ProgramError> {
        if self.key(i)? == self.wallet { Ok(()) } else { Err(Error::NotMine.into()) }
    }
    fn is(&self, i: usize, k: &Pubkey) -> Result<(), ProgramError> {
        if self.key(i)? == k { Ok(()) } else { Err(Error::NotAllowed.into()) }
    }
    /// The account's own token account for `mint`, under either token program.
    fn own(&self, i: usize, mint: &Pubkey) -> Result<(), ProgramError> {
        let k = self.key(i)?;
        for tp in [&TOKEN, &TOKEN_2022] {
            if &find_program_address(&[self.wallet, tp, mint], &ATA).0 == k {
                return Ok(());
            }
        }
        Err(Error::NotMine.into())
    }
    fn disc(&self) -> Result<[u8; 8], ProgramError> {
        self.data.get(..8).and_then(|b| b.try_into().ok()).ok_or(Error::NotAllowed.into())
    }
    fn u64_at(&self, at: usize) -> Result<u64, ProgramError> {
        self.data.get(at..at + 8).map(|b| u64::from_le_bytes(b.try_into().unwrap())).ok_or(Error::NotAllowed.into())
    }
}

/// Checks one call. `state` is the grant's mutable part (borrow counters).
pub fn check_call(c: &Call, t: &Terms, state: &mut [u8], now: i64) -> Result<(), ProgramError> {
    let p = c.program;
    let d = c.data;
    if p == &SYSTEM {
        // Transfer: to a listed recipient, or wrapping SOL into the account's own wrapped-SOL account.
        if d.len() == 12 && d[0..4] == [2, 0, 0, 0] && c.na == 2 {
            c.me(0)?;
            if c.own(1, &WSOL).is_ok() || t.recipient_ok(c.key(1)?) {
                return Ok(());
            }
            return Err(Error::NotRecipient.into());
        }
    } else if p == &TOKEN || p == &TOKEN_2022 {
        match (d.first(), d.len()) {
            // TransferChecked: source, mint, destination, owner. Only to a recipient's own token account.
            (Some(12), 10) => {
                c.n(4)?;
                c.me(3)?;
                let (mint, dest) = (c.key(1)?, c.key(2)?);
                if t.recipients().is_empty() {
                    return Ok(());
                }
                for r in t.recipients().chunks_exact(32) {
                    if &find_program_address(&[r, p, mint], &ATA).0 == dest {
                        return Ok(());
                    }
                }
                return Err(Error::NotRecipient.into());
            }
            // SyncNative.
            (Some(17), 1) => return c.n(1),
            // Approve (source, delegate, owner): only the account's own PhUSD to Ember's
            // state, for exactly what an Ember unwrap later in the batch takes.
            (Some(4), 9) if p == &TOKEN => {
                c.n(3)?;
                c.own(0, &PHUSD)?;
                c.is(1, &EMBER_STATE)?;
                c.me(2)?;
                let amount = c.u64_at(1)?;
                if amount == 0 || c.ember_approved.get() != 0 {
                    return Err(Error::NotAllowed.into());
                }
                c.ember_approved.set(amount);
                return Ok(());
            }
            // CloseAccount: an account the wallet owns, its rent back to the wallet.
            (Some(9), 1) => {
                c.n(3)?;
                c.me(1)?;
                return c.me(2);
            }
            _ => {}
        }
    } else if p == &ATA {
        // Create (or idempotent): the wallet pays, for itself or a listed recipient.
        // [payer, account, owner, mint, system, token program]
        if (d.is_empty() || d == [0] || d == [1]) && c.na == 6 {
            c.me(0)?;
            let (owner, tp) = (c.key(2)?, c.key(5)?);
            if tp != &TOKEN && tp != &TOKEN_2022 {
                return Err(Error::NotAllowed.into());
            }
            if owner == c.wallet || (!t.recipients().is_empty() && t.recipient_ok(owner)) {
                return Ok(());
            }
            return Err(Error::NotRecipient.into());
        }
    } else if STAKE_POOLS.contains(p) {
        return stake_pool(c, t);
    } else if p == &KAMINO {
        return kamino(c, t, state, now);
    } else if p == &JUPITER {
        return jupiter(c, t);
    } else if p == &PHOENIX {
        return phoenix(c, t);
    } else if p == &TENSOR {
        return tensor(c, t);
    } else if p == &ORCA || p == &RAYDIUM_CLMM || p == &RAYDIUM_CPMM || p == &METEORA_DLMM || p == &METEORA_DAMM2 {
        return amm(c, t);
    } else if p == &MARINADE {
        return marinade(c, t);
    } else if p == &PERPS || p == &EMBER {
        return perps(c, t);
    }
    Err(Error::NotAllowed.into())
}

/// Direct pool swaps. Any pool of the program (the grant lists the program):
/// the account signs, both sides are its own token accounts, no host fee or
/// referral. What goes in is capped by Swig's limit for that token.
fn amm(c: &Call, t: &Terms) -> Result<(), ProgramError> {
    t.venue(c.program, c.program)?;
    let d = c.disc()?;
    let p = c.program;
    if p == &ORCA && d == SWAP_V2 {
        // token programs a, b, memo, authority, whirlpool, mint a, mint b, owner a, vault a, owner b, vault b, ticks ×3, oracle
        c.at_least(15)?;
        c.me(3)?;
        c.own(7, c.key(5)?)?;
        return c.own(9, c.key(6)?);
    }
    if p == &RAYDIUM_CLMM && d == SWAP_V2 {
        // payer, config, pool, input, output, input vault, output vault, observation, token, token-2022, memo, input mint, output mint
        c.at_least(13)?;
        c.me(0)?;
        c.own(3, c.key(11)?)?;
        return c.own(4, c.key(12)?);
    }
    if p == &RAYDIUM_CPMM && (d == CP_SWAP_IN || d == CP_SWAP_OUT) {
        // payer, authority, config, pool, input, output, vaults ×2, token programs ×2, input mint, output mint, observation
        c.n(13)?;
        c.me(0)?;
        c.own(4, c.key(10)?)?;
        return c.own(5, c.key(11)?);
    }
    if p == &METEORA_DLMM && (d == M_SWAP || d == M_SWAP2 || d == M_SWAP_EXACT_OUT2) {
        // pair, bitmap, reserves ×2, user in, user out, mint x, mint y, oracle, host fee (none), user, …
        c.at_least(13)?;
        c.me(10)?;
        c.is(9, p)?;
        return own_pair(c, 4, 5, 6, 7);
    }
    if p == &METEORA_DAMM2 && (d == M_SWAP || d == M_SWAP2) {
        // authority, pool, input, output, vaults ×2, mint a, mint b, payer, token programs ×2, referral (none), …
        c.at_least(14)?;
        c.me(8)?;
        c.is(11, p)?;
        return own_pair(c, 2, 3, 6, 7);
    }
    Err(Error::NotAllowed.into())
}

/// Phoenix perps. The account's own (Swig) side only: wrap USDC into PhUSD with
/// Ember and back, move collateral between the account's own token and trader
/// accounts, open an isolated subaccount (one position), and delegate a
/// subaccount to the trading key the grant names (a venue entry: Phoenix perps
/// with that key) or back to itself. Orders are signed by that trading key
/// directly to Phoenix, which lets a position authority trade its subaccount
/// and never withdraw, so losses stop at the collateral the account moved in.
fn perps(c: &Call, t: &Terms) -> Result<(), ProgramError> {
    if !t.has_program(&PERPS) {
        return Err(Error::NotVenue.into());
    }
    let d = c.disc()?;
    if c.program == &EMBER {
        // owner, Ember state, USDC mint, PhUSD mint, USDC account, PhUSD account, vault, token program
        c.n(8)?;
        c.is(1, &EMBER_STATE)?;
        c.is(2, &USDC)?;
        c.is(3, &PHUSD)?;
        c.is(7, &TOKEN)?;
        c.me(0)?;
        c.own(4, &USDC)?;
        c.own(5, &PHUSD)?;
        if d == EMBER_DEPOSIT && c.data.len() == 16 {
            return Ok(());
        }
        // unwrap: with an amount (Option tag 1) it draws on the approval just given
        if d == EMBER_WITHDRAW && c.data.len() == 17 && c.data[8] == 1 {
            if c.u64_at(9)? != c.ember_approved.get() {
                return Err(Error::NotAllowed.into());
            }
            c.ember_approved.set(0);
            return Ok(());
        }
        if d == EMBER_WITHDRAW && c.data.len() == 9 {
            return Ok(());
        }
        return Err(Error::NotAllowed.into());
    }
    // program, log authority, global config, then the instruction's own accounts
    c.at_least(4)?;
    c.is(0, &PERPS)?;
    c.is(1, &PERPS_LOG_AUTHORITY)?;
    c.is(2, &PERPS_GLOBAL_CONFIG)?;
    match d {
        // trader (signer), PhUSD source, trader account, …
        P_DEPOSIT_FUNDS => { c.me(3)?; c.own(4, &PHUSD)?; trader_of(c, 5).map(|_| ()) }
        // trader (signer), trader account, asset map, vault, destination, …
        P_WITHDRAW_FUNDS => { c.me(3)?; trader_of(c, 4)?; c.own(7, &PHUSD) }
        // trader (signer), source, destination
        P_TRANSFER_COLLATERAL => { c.me(3)?; trader_of(c, 4)?; trader_of(c, 5).map(|_| ()) }
        // trader wallet, child, parent (or parent, child)
        P_CHILD_TO_PARENT | P_SYNC_PARENT_TO_CHILD => { c.me(3)?; trader_of(c, 4)?; trader_of(c, 5).map(|_| ()) }
        // payer (signer), authority, trader account, system; max positions u32 (1),
        // preferences u32, pda index (0), subaccount (1 to 31)
        P_REGISTER_TRADER => {
            c.me(3)?;
            c.me(4)?;
            let dd = c.data;
            if dd.len() != 18 || dd[8..12] != [1, 0, 0, 0] || dd[16] != 0 || dd[17] == 0 || dd[17] > PERPS_MAX_SUB {
                return Err(Error::NotAllowed.into());
            }
            if trader_of(c, 5)? != dd[17] {
                return Err(Error::NotMine.into());
            }
            Ok(())
        }
        // authority (signer), trader account, new position authority: the grant's trading key or the account
        P_DELEGATE_TRADER => {
            c.me(3)?;
            if trader_of(c, 4)? == 0 {
                return Err(Error::NotAllowed.into());
            }
            let to = c.key(5)?;
            if to == c.wallet { Ok(()) } else { t.venue(&PERPS, to) }
        }
        _ => Err(Error::NotAllowed.into()),
    }
}

/// The subaccount number of the account's own Phoenix trader account at `i`.
fn trader_of(c: &Call, i: usize) -> Result<u8, ProgramError> {
    let k = c.key(i)?;
    for sub in 0..=PERPS_MAX_SUB {
        if &find_program_address(&[b"trader", c.wallet, &[0], &[sub]], &PERPS).0 == k {
            return Ok(sub);
        }
    }
    Err(Error::NotMine.into())
}

/// `a` and `b` are the account's own token accounts for the pool's two mints, one each.
fn own_pair(c: &Call, a: usize, b: usize, mx: usize, my: usize) -> Result<(), ProgramError> {
    let (x, y) = (c.key(mx)?, c.key(my)?);
    if (c.own(a, x).is_ok() && c.own(b, y).is_ok()) || (c.own(a, y).is_ok() && c.own(b, x).is_ok()) {
        Ok(())
    } else {
        Err(Error::NotMine.into())
    }
}

/// Marinade: stake SOL for mSOL into the account's own mSOL account, or
/// unstake mSOL with the SOL back to the account. The grant lists Marinade's
/// state account (anyone can create another state with its own mint).
fn marinade(c: &Call, t: &Terms) -> Result<(), ProgramError> {
    t.venue(c.program, c.key(0)?)?;
    let d = c.disc()?;
    if d == MAR_DEPOSIT {
        // state, mSOL mint, sol leg, mSOL leg, leg authority, reserve, from, mint to, mint authority, system, token
        c.n(11)?;
        c.me(6)?;
        return c.own(7, c.key(1)?);
    }
    if d == MAR_LIQUID_UNSTAKE {
        // state, mSOL mint, sol leg, mSOL leg, treasury, mSOL from, its authority, SOL to, system, token
        c.n(10)?;
        c.own(5, c.key(1)?)?;
        c.me(6)?;
        return c.me(7);
    }
    Err(Error::NotAllowed.into())
}

fn stake_pool(c: &Call, t: &Terms) -> Result<(), ProgramError> {
    t.venue(c.program, c.key(0)?)?;
    match (c.data.first(), c.data.len()) {
        // DepositSol: pool, withdraw authority, reserve, from, pool tokens to,
        // manager fee, referrer, mint, system, token.
        (Some(14), 9) => {
            c.n(10)?;
            c.me(3)?;
            let mint = c.key(7)?;
            c.own(4, mint)?;
            // The referrer gets part of the fee: the account too.
            if c.key(6)? != c.key(4)? {
                return Err(Error::NotMine.into());
            }
            c.is(8, &SYSTEM)?;
            c.is(9, &TOKEN)
        }
        // WithdrawSol: pool, withdraw authority, owner, pool tokens from,
        // reserve, lamports to, manager fee, mint, clock, stake history,
        // stake program, token.
        (Some(16), 9) => {
            c.n(12)?;
            c.me(2)?;
            c.own(3, c.key(7)?)?;
            c.me(5)?;
            c.is(11, &TOKEN)
        }
        _ => Err(Error::NotAllowed.into()),
    }
}

fn kamino(c: &Call, t: &Terms, state: &mut [u8], now: i64) -> Result<(), ProgramError> {
    // The account's default obligation in `market` (klend-sdk getObligationPdaWithArgs).
    let obligation = |i: usize, market: &Pubkey| -> Result<(), ProgramError> {
        let want = find_program_address(&[&[0], &[0], c.wallet, market, &[0; 32], &[0; 32]], &KAMINO).0;
        if c.key(i)? == &want { Ok(()) } else { Err(Error::NotMine.into()) }
    };
    let token_programs = |at: &[usize]| -> Result<(), ProgramError> {
        for &i in at {
            let k = c.key(i)?;
            if k != &TOKEN && k != &TOKEN_2022 {
                return Err(Error::NotAllowed.into());
            }
        }
        c.is(at[at.len() - 1] + 1, &INSTRUCTIONS_SYSVAR)
    };
    let d = c.data;
    match c.disc()? {
        // refresh_reserve: reserve, market, 4 oracle slots.
        K_REFRESH_RESERVE if d.len() == 8 => {
            c.n(6)?;
            t.venue(&KAMINO, c.key(1)?)
        }
        // deposit_reserve_liquidity: owner, reserve, market, authority, mint,
        // supply, collateral mint, source, collateral destination, 2 token programs, sysvar.
        K_DEPOSIT if d.len() == 16 => {
            c.n(12)?;
            c.me(0)?;
            t.venue(&KAMINO, c.key(2)?)?;
            c.own(7, c.key(4)?)?;
            c.own(8, c.key(6)?)
        }
        // redeem_reserve_collateral: owner, market, reserve, authority, mint,
        // collateral mint, supply, collateral source, liquidity destination, …
        K_REDEEM if d.len() == 16 => {
            c.n(12)?;
            c.me(0)?;
            t.venue(&KAMINO, c.key(1)?)?;
            c.own(7, c.key(5)?)?;
            c.own(8, c.key(4)?)
        }
        // init_user_metadata(no lookup table): owner, fee payer, metadata, referrer (none), rent, system.
        K_INIT_USER_METADATA if d.len() == 40 => {
            c.n(6)?;
            c.me(0)?;
            c.me(1)?;
            if !t.has_program(&KAMINO) || d[8..] != [0u8; 32] {
                return Err(Error::NotAllowed.into());
            }
            c.is(3, &KAMINO)?;
            c.is(4, &RENT_SYSVAR)?;
            c.is(5, &SYSTEM)
        }
        // init_obligation(tag 0, id 0): owner, fee payer, obligation, market, 2 seeds, metadata, rent, system.
        K_INIT_OBLIGATION if d.len() == 10 => {
            c.n(9)?;
            c.me(0)?;
            c.me(1)?;
            let market = c.key(3)?;
            t.venue(&KAMINO, market)?;
            if d[8..] != [0, 0] {
                return Err(Error::NotAllowed.into());
            }
            c.is(4, &[0; 32])?;
            c.is(5, &[0; 32])?;
            obligation(2, market)?;
            c.is(7, &RENT_SYSVAR)?;
            c.is(8, &SYSTEM)
        }
        // refresh_obligation: market, obligation, then its reserves.
        K_REFRESH_OBLIGATION if d.len() == 8 => {
            if c.na < 2 || c.na > 18 {
                return Err(Error::NotAllowed.into());
            }
            let market = c.key(0)?;
            t.venue(&KAMINO, market)?;
            obligation(1, market)
        }
        // deposit_reserve_liquidity_and_obligation_collateral: owner, obligation,
        // market, authority, reserve, mint, supply, collateral mint, vault, source,
        // placeholder, 2 token programs, sysvar.
        K_DEPOSIT_COLLATERAL if d.len() == 16 => {
            c.n(14)?;
            c.me(0)?;
            let market = c.key(2)?;
            t.venue(&KAMINO, market)?;
            obligation(1, market)?;
            c.own(9, c.key(5)?)?;
            c.is(10, &KAMINO)?;
            token_programs(&[11, 12])
        }
        // borrow_obligation_liquidity: owner, obligation, market, authority,
        // reserve, mint, supply, fee receiver, destination, referrer (none), token program, sysvar.
        K_BORROW if d.len() == 16 => {
            c.n(12)?;
            c.me(0)?;
            let market = c.key(2)?;
            t.venue(&KAMINO, market)?;
            obligation(1, market)?;
            let mint = c.key(5)?;
            c.own(8, mint)?;
            c.is(9, &KAMINO)?;
            token_programs(&[10])?;
            t.borrow(state, mint, c.u64_at(8)?, now)
        }
        // repay_obligation_liquidity: owner, obligation (the account's own: anyone
        // may repay any), market, reserve, mint, supply, source, token program, sysvar.
        K_REPAY if d.len() == 16 => {
            c.n(9)?;
            c.me(0)?;
            let market = c.key(2)?;
            t.venue(&KAMINO, market)?;
            obligation(1, market)?;
            c.own(6, c.key(4)?)?;
            token_programs(&[7])
        }
        // withdraw_obligation_collateral_and_redeem_reserve_collateral: owner,
        // obligation, market, authority, reserve, mint, vault, collateral mint,
        // supply, destination, placeholder, 2 token programs, sysvar.
        K_WITHDRAW_COLLATERAL if d.len() == 16 => {
            c.n(14)?;
            c.me(0)?;
            let market = c.key(2)?;
            t.venue(&KAMINO, market)?;
            obligation(1, market)?;
            c.own(9, c.key(5)?)?;
            c.is(10, &KAMINO)?;
            token_programs(&[11, 12])
        }
        _ => Err(Error::NotAllowed.into()),
    }
}

fn jupiter(c: &Call, t: &Terms) -> Result<(), ProgramError> {
    t.venue(&JUPITER, &JUPITER)?;
    let d = c.data;
    // The route plan varies in length; the fixed arguments end the data:
    // in_amount u64, quoted_out_amount u64, slippage_bps u16, platform_fee_bps u8.
    if d.len() < 8 + 4 + 19 {
        return Err(Error::NotAllowed.into());
    }
    let e = d.len() - 19;
    let slippage = u16::from_le_bytes([d[e + 16], d[e + 17]]);
    if d[e + 18] != 0 || slippage > JUP_MAX_SLIPPAGE_BPS || slippage > t.max_slippage_bps() {
        return Err(Error::Slippage.into());
    }
    // An optional account left out is Jupiter's own program ID.
    let none = |i: usize| -> Result<bool, ProgramError> { Ok(c.key(i)? == &JUPITER) };
    match c.disc()? {
        // route: token program, user, user source, user destination, destination (optional),
        // destination mint, platform fee (optional), event authority, program; then the route.
        J_ROUTE => {
            c.at_least(9)?;
            c.me(1)?;
            let mint = c.key(5)?;
            c.own(3, mint)?;
            if !none(4)? {
                c.own(4, mint)?;
            }
            if !none(6)? {
                return Err(Error::NotAllowed.into());
            }
            Ok(())
        }
        // shared_accounts_route: token program, program authority, user, source,
        // program source, program destination, destination, source mint,
        // destination mint, platform fee (optional), token-2022, event authority, program.
        J_SHARED_ROUTE => {
            c.at_least(13)?;
            c.me(2)?;
            c.own(3, c.key(7)?)?;
            c.own(6, c.key(8)?)?;
            if !none(9)? {
                return Err(Error::NotAllowed.into());
            }
            Ok(())
        }
        _ => Err(Error::NotAllowed.into()),
    }
}

fn phoenix(c: &Call, t: &Terms) -> Result<(), ProgramError> {
    // Swap (0) with an ImmediateOrCancel packet (2): phoenix program, log
    // authority, market, trader, base account, quote account, base vault, quote vault, token program.
    if c.data.first() != Some(&0) || c.data.get(1) != Some(&2) {
        return Err(Error::NotAllowed.into());
    }
    c.n(9)?;
    c.is(0, &PHOENIX)?;
    c.is(8, &TOKEN)?;
    let market = c.key(2)?;
    t.venue(&PHOENIX, market)?;
    let (_, base, quote) = PHOENIX_MARKETS.iter().find(|m| &m.0 == market).ok_or(Error::NotAllowed)?;
    c.me(3)?;
    // Both sides settle in the account's own token accounts.
    c.own(4, base)?;
    c.own(5, quote)
}

fn tensor(c: &Call, t: &Terms) -> Result<(), ProgramError> {
    t.venue(&TENSOR, &TENSOR)?;
    let d = c.data;
    let me_or_none = |i: usize| -> Result<(), ProgramError> {
        let k = c.key(i)?;
        if k == c.wallet || k == &TENSOR { Ok(()) } else { Err(Error::NotMine.into()) }
    };
    match c.disc()? {
        // buy_legacy(max_amount, optional_royalty_pct, None): fee vault, buyer,
        // buyer's token account, listing's token account, listing, mint, seller,
        // payer, taker broker, maker broker, …, cosigner at 23; then creators.
        T_BUY_LEGACY => {
            c.at_least(24)?;
            match &d[16..] {
                [0, 0] => {}
                [1, lo, hi, 0] if u16::from_le_bytes([*lo, *hi]) <= 100 => {}
                _ => return Err(Error::NotAllowed.into()),
            }
            c.me(1)?;
            c.me(7)?;
            c.own(2, c.key(5)?)?;
            me_or_none(8)?;
            c.is(23, &TENSOR)
        }
        // list_legacy(amount, expire_in_sec, currency, private_taker, maker_broker, authorization_data):
        // owner, owner's token account, listing, listing's token account, mint, payer, …
        T_LIST_LEGACY => {
            c.n(19)?;
            c.me(0)?;
            c.me(5)?;
            c.own(1, c.key(4)?)?;
            let price = c.u64_at(8)?;
            let mut i = 16;
            let mut opt = |len: usize| -> Result<Option<&[u8]>, ProgramError> {
                match d.get(i) {
                    Some(0) => {
                        i += 1;
                        Ok(None)
                    }
                    Some(1) => {
                        let v = d.get(i + 1..i + 1 + len).ok_or(Error::NotAllowed)?;
                        i += 1 + len;
                        Ok(Some(v))
                    }
                    _ => Err(Error::NotAllowed.into()),
                }
            };
            opt(8)?; // expiry: any
            let sol_only = opt(32)?.is_none();
            let public = opt(32)?.is_none();
            let broker_ok = match opt(32)? {
                None => true,
                Some(b) => b == c.wallet,
            };
            let no_auth = opt(0)?.is_none();
            if !(sol_only && public && broker_ok && no_auth) || i != d.len() {
                return Err(Error::NotAllowed.into());
            }
            let floor = t.nft_floor();
            if floor == 0 || price < floor {
                return Err(Error::BelowFloor.into());
            }
            Ok(())
        }
        // delist_legacy(None): owner, owner's token account (the NFT comes back here), listing, …, mint at 4.
        T_DELIST_LEGACY => {
            c.n(19)?;
            if d.len() != 9 || d[8] != 0 {
                return Err(Error::NotAllowed.into());
            }
            c.me(0)?;
            c.me(6)?;
            c.own(1, c.key(4)?)
        }
        _ => Err(Error::NotAllowed.into()),
    }
}

// Borrow counters live after the terms: per borrow cap, window start i64 and used u64.
pub fn borrow_update(cap: u64, slot: &mut [u8], amount: u64, now: i64) -> Result<(), ProgramError> {
    let start = i64::from_le_bytes(slot[0..8].try_into().unwrap());
    let mut used = u64::from_le_bytes(slot[8..16].try_into().unwrap());
    if now - start >= DAY {
        slot[0..8].copy_from_slice(&now.to_le_bytes());
        used = 0;
    }
    used = used.checked_add(amount).ok_or(Error::OverBorrow)?;
    if used > cap {
        return Err(Error::OverBorrow.into());
    }
    slot[8..16].copy_from_slice(&used.to_le_bytes());
    Ok(())
}
