//! Marvii's Solana rules (docs/solana-policy.md).
//!
//! An agent is a Swig "program authority" role: Swig lets it sign only when
//! the instruction just before its SignV2 is this program's `check`, naming
//! the agent's grant. `check` reads that SignV2 from the instructions sysvar
//! and refuses unless every call in it is one the grant allows. Swig's own
//! limits (daily SOL and token caps) stay on the role and are checked by Swig.
//!
//! Grants are content-addressed: a grant's address is derived from the hash
//! of its terms, and the passkey names that address when it adds the role,
//! so nobody can change what a role is bound to. The program has no upgrade
//! authority once deployed: a new rule or venue is a new program.
//!
//! Instructions (first byte):
//!   0 create_grant  [payer ws, grant w, system]          data: terms
//!   1 check         [swig, wallet, grant w, ix sysvar, pause, agent s]
//!                                                         data: grant address
//!   2 set_pause     [holder s, pause w, payer ws, system] data: on (u8)
//!   3 close_grant   [grant w, swig, refund w]             (once its role is gone)
#![no_std]

mod venues;

use pinocchio::{
    account_info::AccountInfo,
    instruction::{Seed, Signer},
    program_error::ProgramError,
    pubkey::{find_program_address, Pubkey},
    sysvars::{
        clock::Clock,
        instructions::{Instructions, INSTRUCTIONS_ID},
        rent::Rent,
        Sysvar,
    },
    ProgramResult,
};

include!(concat!(env!("OUT_DIR"), "/holder.rs"));

pinocchio::program_entrypoint!(process);
pinocchio::no_allocator!();
pinocchio::nostd_panic_handler!();

// ---- Programs this one knows (base58 decoded; checked against vendor sources) ----

/// swigypWHEksbC64pWKwah1WTeh9JXwx8H1rJHLdbQMB
const SWIG: Pubkey = pinocchio_pubkey::pubkey!("swigypWHEksbC64pWKwah1WTeh9JXwx8H1rJHLdbQMB");
const COMPUTE_BUDGET: Pubkey = pinocchio_pubkey::pubkey!("ComputeBudget111111111111111111111111111111");

/// Swig's SignV2 discriminator (u16 LE) and its fixed header: u16 disc,
/// u16 instruction payload length, u32 role id.
const SIGN_V2: [u8; 2] = [11, 0];
const SIGN_V2_HEADER: usize = 8;

// ---- Accounts ----------------------------------------------------------------------

const GRANT_TAG: u8 = 1;
const PAUSE_TAG: u8 = 2;
/// Grant account: tag, bump, 6 padding, payer (refund) 32, last used i64,
/// terms, then the mutable state (a borrow counter per borrow cap).
const GRANT_HEADER: usize = 48;

/// Terms, as the passkey approved them:
///   0 version u8 (2) · 1 recipients r (≤ 8) · 2 venues v (≤ 16) · 3 borrow caps b (≤ 4) · 4 zero ×4
///   8 swig · 40 agent · 72 expires at i64 (0: never) · 80 idle seconds i64 (0: no limit)
///   88 Tensor listing floor u64, lamports (0: no listings) · 96 max slippage bps u16 · 98 zero ×6
///   104 recipients (32 each) · venues (program 32, scope 32) · borrow caps (mint 32, per day u64)
const TERMS_MIN: usize = 104;
const MAX_RECIPIENTS: usize = 8;
const MAX_VENUES: usize = 16;
const MAX_BORROWS: usize = 4;
/// The most a compute-unit price may be (micro-lamports per unit): the relayer pays the fee.
const MAX_CU_PRICE: u64 = 1_000_000;

/// A grant's terms, read in place.
pub struct Terms<'a>(&'a [u8]);

impl<'a> Terms<'a> {
    fn counts(&self) -> (usize, usize, usize) {
        (self.0[1] as usize, self.0[2] as usize, self.0[3] as usize)
    }
    fn len_for(t: &[u8]) -> usize {
        TERMS_MIN + 32 * t[1] as usize + 64 * t[2] as usize + 40 * t[3] as usize
    }
    fn valid(t: &[u8]) -> bool {
        t.len() >= TERMS_MIN
            && t[0] == 2
            && (t[1] as usize) <= MAX_RECIPIENTS
            && (t[2] as usize) <= MAX_VENUES
            && (t[3] as usize) <= MAX_BORROWS
            && t[4..8] == [0; 4]
            && t[98..104] == [0; 6]
            && t.len() == Self::len_for(t)
            // The agent can't be the account it acts for.
            && t[8..40] != t[40..72]
    }
    fn swig(&self) -> &[u8] {
        &self.0[8..40]
    }
    fn agent(&self) -> &[u8] {
        &self.0[40..72]
    }
    pub fn nft_floor(&self) -> u64 {
        u64::from_le_bytes(self.0[88..96].try_into().unwrap())
    }
    pub fn max_slippage_bps(&self) -> u16 {
        u16::from_le_bytes([self.0[96], self.0[97]])
    }
    pub fn recipients(&self) -> &[u8] {
        &self.0[TERMS_MIN..TERMS_MIN + 32 * self.counts().0]
    }
    fn venues(&self) -> &[u8] {
        let (r, v, _) = self.counts();
        let at = TERMS_MIN + 32 * r;
        &self.0[at..at + 64 * v]
    }
    fn borrows(&self) -> &[u8] {
        let (r, v, b) = self.counts();
        let at = TERMS_MIN + 32 * r + 64 * v;
        &self.0[at..at + 40 * b]
    }
    /// With no list, anyone (Swig's daily caps still apply).
    pub fn recipient_ok(&self, to: &Pubkey) -> bool {
        let r = self.recipients();
        r.is_empty() || r.chunks_exact(32).any(|x| x == to)
    }
    /// The grant lists this venue: a program and its pool, market or the program itself.
    pub fn venue(&self, program: &Pubkey, scope: &Pubkey) -> ProgramResult {
        if self.venues().chunks_exact(64).any(|v| &v[..32] == program && &v[32..] == scope) {
            Ok(())
        } else {
            Err(Error::NotVenue.into())
        }
    }
    pub fn has_program(&self, program: &Pubkey) -> bool {
        self.venues().chunks_exact(64).any(|v| &v[..32] == program)
    }
    /// Counts a borrow of `mint` against its daily cap (none listed: no borrowing).
    pub fn borrow(&self, state: &mut [u8], mint: &Pubkey, amount: u64, now: i64) -> ProgramResult {
        for (i, b) in self.borrows().chunks_exact(40).enumerate() {
            if &b[..32] == mint {
                let cap = u64::from_le_bytes(b[32..40].try_into().unwrap());
                return venues::borrow_update(cap, &mut state[16 * i..16 * i + 16], amount, now);
            }
        }
        Err(Error::OverBorrow.into())
    }
}

#[repr(u32)]
pub enum Error {
    BadInstruction = 1,
    BadTerms,
    WrongGrant,
    NotAgent,
    Paused,
    Expired,
    Idle,
    NotAlone,
    NotSignV2,
    WrongWallet,
    NotAllowed,
    NotRecipient,
    NotHolder,
    RoleStillThere,
    WrongRefund,
    NotMine,
    NotVenue,
    Slippage,
    BelowFloor,
    OverBorrow,
    SignerInCall,
    FeeTooHigh,
}
impl From<Error> for ProgramError {
    fn from(e: Error) -> Self {
        ProgramError::Custom(e as u32)
    }
}

fn process(program: &Pubkey, accounts: &[AccountInfo], data: &[u8]) -> ProgramResult {
    match data.first() {
        Some(0) => create_grant(program, accounts, &data[1..]),
        Some(1) => check(program, accounts, data),
        Some(2) => set_pause(program, accounts, &data[1..]),
        Some(3) => close_grant(program, accounts),
        _ => Err(Error::BadInstruction.into()),
    }
}

fn sha256(data: &[u8]) -> [u8; 32] {
    let mut out = [0u8; 32];
    #[cfg(target_os = "solana")]
    unsafe {
        let vals: [&[u8]; 1] = [data];
        pinocchio::syscalls::sol_sha256(vals.as_ptr() as *const u8, 1, out.as_mut_ptr());
    }
    #[cfg(not(target_os = "solana"))]
    let _ = data;
    out
}

fn read_i64(b: &[u8], at: usize) -> i64 {
    i64::from_le_bytes(b[at..at + 8].try_into().unwrap())
}

// ---- 0: create_grant ----------------------------------------------------------------

fn create_grant(program: &Pubkey, accounts: &[AccountInfo], terms: &[u8]) -> ProgramResult {
    let [payer, grant, _system, ..] = accounts else { return Err(ProgramError::NotEnoughAccountKeys) };
    if !Terms::valid(terms) {
        return Err(Error::BadTerms.into());
    }
    let hash = sha256(terms);
    let (address, bump) = find_program_address(&[b"grant", &hash], program);
    if grant.key() != &address {
        return Err(Error::WrongGrant.into());
    }
    if grant.is_owned_by(program) {
        // The same terms again: nothing to do.
        let d = grant.try_borrow_data()?;
        return if d.len() >= GRANT_HEADER + terms.len() && &d[GRANT_HEADER..GRANT_HEADER + terms.len()] == terms { Ok(()) } else { Err(Error::WrongGrant.into()) };
    }
    let space = GRANT_HEADER + terms.len() + 16 * terms[3] as usize;
    let b = [bump];
    let seeds = [Seed::from(b"grant"), Seed::from(&hash), Seed::from(&b)];
    pinocchio_system::instructions::CreateAccount { from: payer, to: grant, lamports: Rent::get()?.minimum_balance(space), space: space as u64, owner: program }
        .invoke_signed(&[Signer::from(&seeds)])?;
    let mut d = grant.try_borrow_mut_data()?;
    d[0] = GRANT_TAG;
    d[1] = bump;
    d[8..40].copy_from_slice(payer.key());
    d[40..48].copy_from_slice(&Clock::get()?.unix_timestamp.to_le_bytes());
    d[GRANT_HEADER..GRANT_HEADER + terms.len()].copy_from_slice(terms);
    Ok(())
}

// ---- 1: check -----------------------------------------------------------------------

fn check(program: &Pubkey, accounts: &[AccountInfo], data: &[u8]) -> ProgramResult {
    let [swig, wallet, grant, sysvar, pause, agent, ..] = accounts else { return Err(ProgramError::NotEnoughAccountKeys) };
    // The grant named in the data (which the role's prefix binds) is this account.
    if data.len() != 33 || &data[1..33] != grant.key() || !grant.is_owned_by(program) || !grant.is_writable() {
        return Err(Error::WrongGrant.into());
    }
    let now = Clock::get()?.unix_timestamp;
    let mut g = grant.try_borrow_mut_data()?;
    if g.len() < GRANT_HEADER + TERMS_MIN || g[0] != GRANT_TAG {
        return Err(Error::WrongGrant.into());
    }
    let (head, rest) = g.split_at_mut(GRANT_HEADER);
    let tl = Terms::len_for(rest);
    if rest.len() < tl {
        return Err(Error::WrongGrant.into());
    }
    let (terms, state) = rest.split_at_mut(tl);
    let t = Terms(terms);
    if t.swig() != swig.key() {
        return Err(Error::WrongGrant.into());
    }
    if t.agent() != agent.key() || !agent.is_signer() {
        return Err(Error::NotAgent.into());
    }
    let (pause_address, _) = find_program_address(&[b"pause"], program);
    if pause.key() != &pause_address {
        return Err(Error::Paused.into());
    }
    if pause.is_owned_by(program) {
        let p = pause.try_borrow_data()?;
        if p.len() >= 2 && p[0] == PAUSE_TAG && p[1] != 0 {
            return Err(Error::Paused.into());
        }
    }
    let (expires, idle) = (read_i64(terms, 72), read_i64(terms, 80));
    if expires != 0 && now >= expires {
        return Err(Error::Expired.into());
    }
    if idle != 0 && now - read_i64(head, 40) > idle {
        return Err(Error::Idle.into());
    }

    // The transaction: compute-budget instructions, this check, then the one SignV2.
    if sysvar.key() != &INSTRUCTIONS_ID {
        return Err(Error::NotAlone.into());
    }
    let sv = sysvar.try_borrow_data()?;
    let ixs = unsafe { Instructions::new_unchecked(&*sv) };
    let (n, here) = (ixs.num_instructions() as usize, ixs.load_current_index() as usize);
    for j in 0..n {
        if j == here || j == here + 1 {
            continue;
        }
        let ix = ixs.load_instruction_at(j)?;
        if ix.get_program_id() != &COMPUTE_BUDGET {
            return Err(Error::NotAlone.into());
        }
        // The relayer pays: a compute-unit price within MAX_CU_PRICE.
        let cd = ix.get_instruction_data();
        if cd.first() == Some(&3) && (cd.len() != 9 || u64::from_le_bytes(cd[1..9].try_into().unwrap()) > MAX_CU_PRICE) {
            return Err(Error::FeeTooHigh.into());
        }
    }
    let sign = ixs.load_instruction_at(here + 1).map_err(|_| Error::NotSignV2)?;
    let sd = sign.get_instruction_data();
    if sign.get_program_id() != &SWIG || sd.len() < SIGN_V2_HEADER || sd[0..2] != SIGN_V2 {
        return Err(Error::NotSignV2.into());
    }
    let key = |i: usize| -> Result<&Pubkey, ProgramError> { Ok(&sign.get_account_meta_at(i).map_err(|_| Error::NotSignV2)?.key) };
    if key(0)? != swig.key() || key(1)? != wallet.key() {
        return Err(Error::WrongWallet.into());
    }
    let len = u16::from_le_bytes([sd[2], sd[3]]) as usize;
    let calls = sd.get(SIGN_V2_HEADER..SIGN_V2_HEADER + len).ok_or(Error::NotSignV2)?;

    // Each call Swig will make for the agent.
    let count = *calls.first().ok_or(Error::NotSignV2)? as usize;
    let mut at = 1;
    let ember_approved = core::cell::Cell::new(0u64);
    for _ in 0..count {
        let head = calls.get(at..at + 2).ok_or(Error::NotSignV2)?;
        let (prog, na) = (head[0] as usize, head[1] as usize);
        let idx = calls.get(at + 2..at + 2 + na).ok_or(Error::NotSignV2)?;
        at += 2 + na;
        let dl = calls.get(at..at + 2).ok_or(Error::NotSignV2)?;
        let dl = u16::from_le_bytes([dl[0], dl[1]]) as usize;
        let cd = calls.get(at + 2..at + 2 + dl).ok_or(Error::NotSignV2)?;
        at += 2 + dl;
        // Swig signs only as the wallet; no other signer of the transaction (the
        // agent, the relayer) may be handed to a venue.
        for &i in idx {
            if sign.get_account_meta_at(i as usize).map_err(|_| Error::NotSignV2)?.is_signer() {
                return Err(Error::SignerInCall.into());
            }
        }
        let acc = |i: usize| -> Result<&Pubkey, ProgramError> { key(*idx.get(i).ok_or(Error::NotAllowed)? as usize) };
        let call = venues::Call { program: key(prog)?, acc: &acc, na, data: cd, wallet: wallet.key(), ember_approved: &ember_approved };
        venues::check_call(&call, &t, state, now)?;
    }
    if at != calls.len() {
        return Err(Error::NotSignV2.into());
    }
    // An approval to Ember must be used up by an unwrap in the same batch.
    if ember_approved.get() != 0 {
        return Err(Error::NotAllowed.into());
    }
    head[40..48].copy_from_slice(&now.to_le_bytes());
    Ok(())
}

// ---- 2: set_pause -------------------------------------------------------------------

fn set_pause(program: &Pubkey, accounts: &[AccountInfo], data: &[u8]) -> ProgramResult {
    let [holder, pause, payer, _system, ..] = accounts else { return Err(ProgramError::NotEnoughAccountKeys) };
    if holder.key() != &PAUSE_HOLDER || !holder.is_signer() {
        return Err(Error::NotHolder.into());
    }
    let on = match data {
        [0] => 0,
        [1] => 1,
        _ => return Err(Error::BadInstruction.into()),
    };
    let (address, bump) = find_program_address(&[b"pause"], program);
    if pause.key() != &address {
        return Err(Error::Paused.into());
    }
    if !pause.is_owned_by(program) {
        let b = [bump];
        let seeds = [Seed::from(b"pause"), Seed::from(&b)];
        pinocchio_system::instructions::CreateAccount { from: payer, to: pause, lamports: Rent::get()?.minimum_balance(8), space: 8, owner: program }
            .invoke_signed(&[Signer::from(&seeds)])?;
    }
    let mut p = pause.try_borrow_mut_data()?;
    p[0] = PAUSE_TAG;
    p[1] = on;
    Ok(())
}

// ---- 3: close_grant -----------------------------------------------------------------

/// Swig's wallet account: 48-byte header with the role count (u16) at 34; each
/// role is a 16-byte position (u16 type, u16 authority length, u16 actions,
/// 2 padding, u32 id, u32 end offset after the header), then its authority.
/// A program authority (type 7) is program id 32, prefix length u8, 7 padding, prefix 40.
fn role_bound_to(swig: &[u8], program: &Pubkey, grant: &Pubkey) -> bool {
    if swig.len() < 48 || swig[0] != 1 {
        return false;
    }
    let roles = u16::from_le_bytes([swig[34], swig[35]]) as usize;
    let mut at = 48;
    for _ in 0..roles {
        let Some(pos) = swig.get(at..at + 16) else { return false };
        let kind = u16::from_le_bytes([pos[0], pos[1]]);
        let end = 48 + u32::from_le_bytes(pos[12..16].try_into().unwrap()) as usize;
        if kind == 7 {
            if let Some(a) = swig.get(at + 16..at + 16 + 80) {
                if &a[0..32] == program && a[32] == 33 && a[40] == 1 && &a[41..73] == grant {
                    return true;
                }
            }
        }
        if end <= at {
            return false;
        }
        at = end;
    }
    false
}

fn close_grant(program: &Pubkey, accounts: &[AccountInfo]) -> ProgramResult {
    let [grant, swig, refund, ..] = accounts else { return Err(ProgramError::NotEnoughAccountKeys) };
    if !grant.is_owned_by(program) {
        return Err(Error::WrongGrant.into());
    }
    {
        let g = grant.try_borrow_data()?;
        if g.len() < GRANT_HEADER + TERMS_MIN || g[0] != GRANT_TAG || &g[GRANT_HEADER + 8..GRANT_HEADER + 40] != swig.key() {
            return Err(Error::WrongGrant.into());
        }
        if &g[8..40] != refund.key() {
            return Err(Error::WrongRefund.into());
        }
        if swig.is_owned_by(&SWIG) && role_bound_to(&swig.try_borrow_data()?, program, grant.key()) {
            return Err(Error::RoleStillThere.into());
        }
    }
    let lamports = grant.lamports();
    *refund.try_borrow_mut_lamports()? += lamports;
    *grant.try_borrow_mut_lamports()? = 0;
    grant.close()
}
