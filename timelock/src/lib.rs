//! Marvii's upgrade time-lock: the owner of our Global Deployer instance
//! (the account every Marvii wallet takes its code from).
//!
//! The deployer lets its owner approve new code (`gd_approve`) and then
//! anyone deploy it, which changes every wallet at once. With this contract
//! as the owner, an approval is first queued in public, waits at least the
//! delay, and only then can anyone send it on. Users see what's coming
//! (`list`) and can move their funds out first; a guardian can cancel.
//!
//! - `proposer` (a multisig before mainnet) queues actions.
//! - `proposer` and the `guardians` can cancel a queued action.
//! - Anyone executes an action once it is ready, within its grace period.
//! - Changing the delay, the proposer or the guardians is itself a queued
//!   action, so none of it can be done quickly either. The delay can never
//!   go below the minimum this build was made with.
//! - The contract has no upgrade method. Deploy it on an account with no
//!   access keys left (or as a deterministic account), so nobody can replace it.

use near_sdk::{
    AccountId, Gas, NearToken, PanicOnDefault, Promise, env, near, require,
    serde_json::json,
};

#[cfg(test)]
mod tests;

/// The shortest delay this build allows: `MARVII_TIMELOCK_MIN_DELAY_MS` at
/// build time (only for local tests), otherwise 2 days.
pub fn min_delay_ms() -> u64 {
    match option_env!("MARVII_TIMELOCK_MIN_DELAY_MS") {
        Some(s) => parse_u64(s),
        None => 2 * 24 * 3_600_000,
    }
}

const fn parse_u64(s: &str) -> u64 {
    let b = s.as_bytes();
    let mut i = 0;
    let mut n = 0u64;
    while i < b.len() {
        n = n * 10 + (b[i] - b'0') as u64;
        i += 1;
    }
    n
}

/// How long a ready action can still be executed. After that it must be
/// queued again, so an old approval can't be sprung on users later.
pub const GRACE_MS: u64 = 14 * 24 * 3_600_000;
pub const MAX_GUARDIANS: usize = 10;
pub const MAX_QUEUED: usize = 20;
const CALL_GAS: Gas = Gas::from_tgas(20);
const CALLBACK_GAS: Gas = Gas::from_tgas(10);

#[near(serializers = [json, borsh])]
#[derive(Clone, Debug, PartialEq)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Action {
    /// `gd_approve(old_hash, new_hash)` on the deployer (hex SHA-256).
    Approve { old_hash: String, new_hash: String },
    /// `gd_transfer_ownership(receiver_id)`: hands the deployer to a new
    /// owner (a new time-lock version, say).
    TransferOwnership { receiver_id: AccountId },
    SetDelay { delay_ms: u64 },
    SetProposer { proposer: AccountId },
    SetGuardians { guardians: Vec<AccountId> },
}

#[near(serializers = [json, borsh])]
#[derive(Clone, Debug)]
pub struct Queued {
    pub id: u64,
    pub action: Action,
    pub queued_at_ms: u64,
    pub ready_at_ms: u64,
}

#[near(contract_state)]
#[derive(PanicOnDefault)]
pub struct Contract {
    deployer: AccountId,
    proposer: AccountId,
    guardians: Vec<AccountId>,
    delay_ms: u64,
    queue: Vec<Queued>,
    next_id: u64,
}

fn hash_hex(s: &str) -> [u8; 32] {
    let b = hex::decode(s).unwrap_or_else(|_| env::panic_str("hash: expected hex"));
    b.try_into().unwrap_or_else(|_| env::panic_str("hash: expected 32 bytes"))
}

fn check_guardians(g: &[AccountId]) {
    require!(g.len() <= MAX_GUARDIANS, "too many guardians");
    for (i, a) in g.iter().enumerate() {
        require!(!g[..i].contains(a), "a guardian is listed twice");
    }
}

fn event(name: &str, data: near_sdk::serde_json::Value) {
    env::log_str(&format!(
        "EVENT_JSON:{}",
        json!({ "standard": "marvii-timelock", "version": "1.0.0", "event": name, "data": [data] })
    ));
}

#[near]
impl Contract {
    #[init]
    pub fn new(deployer: AccountId, proposer: AccountId, guardians: Vec<AccountId>, delay_ms: u64) -> Self {
        require!(delay_ms >= min_delay_ms(), "delay is below this build's minimum");
        check_guardians(&guardians);
        Self { deployer, proposer, guardians, delay_ms, queue: vec![], next_id: 0 }
    }

    /// Queues an action (proposer only, 1 yoctoNEAR so it needs a full-access
    /// key or a multisig's own call). It can run after the delay.
    #[payable]
    pub fn queue(&mut self, action: Action) -> u64 {
        near_sdk::assert_one_yocto();
        require!(env::predecessor_account_id() == self.proposer, "only the proposer can queue");
        require!(self.queue.len() < MAX_QUEUED, "too many queued actions");
        match &action {
            Action::Approve { old_hash, new_hash } => {
                hash_hex(old_hash);
                hash_hex(new_hash);
            }
            Action::SetDelay { delay_ms } => require!(*delay_ms >= min_delay_ms(), "delay is below this build's minimum"),
            Action::SetGuardians { guardians } => check_guardians(guardians),
            Action::TransferOwnership { .. } | Action::SetProposer { .. } => {}
        }
        let now = env::block_timestamp_ms();
        let q = Queued { id: self.next_id, action, queued_at_ms: now, ready_at_ms: now + self.delay_ms };
        self.next_id += 1;
        event("queued", json!(q));
        self.queue.push(q);
        self.next_id - 1
    }

    /// Cancels a queued action (the proposer or a guardian).
    #[payable]
    pub fn cancel(&mut self, id: u64) {
        near_sdk::assert_one_yocto();
        let by = env::predecessor_account_id();
        require!(by == self.proposer || self.guardians.contains(&by), "only the proposer or a guardian can cancel");
        let i = self.queue.iter().position(|q| q.id == id).unwrap_or_else(|| env::panic_str("no such action"));
        let q = self.queue.remove(i);
        event("cancelled", json!({ "id": q.id, "by": by }));
    }

    /// Runs a ready action (anyone). Deployer calls attach 1 yoctoNEAR from
    /// this contract's balance; if one fails, the action goes back in the queue.
    pub fn execute(&mut self, id: u64) -> Option<Promise> {
        let i = self.queue.iter().position(|q| q.id == id).unwrap_or_else(|| env::panic_str("no such action"));
        let now = env::block_timestamp_ms();
        let q = &self.queue[i];
        require!(now >= q.ready_at_ms, "still in its delay");
        require!(now <= q.ready_at_ms + GRACE_MS, "expired: queue it again");
        let q = self.queue.remove(i);
        event("executed", json!({ "id": q.id }));
        let (method, args) = match &q.action {
            Action::Approve { old_hash, new_hash } => ("gd_approve", json!({ "old_hash": old_hash, "new_hash": new_hash })),
            Action::TransferOwnership { receiver_id } => ("gd_transfer_ownership", json!({ "receiver_id": receiver_id })),
            Action::SetDelay { delay_ms } => {
                self.delay_ms = *delay_ms;
                return None;
            }
            Action::SetProposer { proposer } => {
                self.proposer = proposer.clone();
                return None;
            }
            Action::SetGuardians { guardians } => {
                self.guardians = guardians.clone();
                return None;
            }
        };
        Some(
            Promise::new(self.deployer.clone())
                .function_call(method.to_string(), args.to_string().into_bytes(), NearToken::from_yoctonear(1), CALL_GAS)
                .then(
                    Promise::new(env::current_account_id()).function_call(
                        "on_executed".to_string(),
                        near_sdk::serde_json::to_vec(&json!({ "queued": q })).unwrap(),
                        NearToken::from_yoctonear(0),
                        CALLBACK_GAS,
                    ),
                ),
        )
    }

    #[private]
    pub fn on_executed(&mut self, queued: Queued) -> bool {
        // The deployer's methods return nothing.
        let ok = env::promise_result_checked(0, 64).is_ok();
        if !ok {
            event("failed", json!({ "id": queued.id }));
            if self.queue.len() < MAX_QUEUED {
                self.queue.push(queued);
            }
        }
        ok
    }

    pub fn list(&self) -> Vec<Queued> {
        self.queue.clone()
    }

    pub fn config(&self) -> near_sdk::serde_json::Value {
        json!({
            "deployer": self.deployer, "proposer": self.proposer, "guardians": self.guardians,
            "delay_ms": self.delay_ms, "min_delay_ms": min_delay_ms(), "grace_ms": GRACE_MS,
        })
    }
}
