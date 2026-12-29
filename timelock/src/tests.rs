use super::*;
use near_sdk::test_utils::VMContextBuilder;
use near_sdk::testing_env;

const T0: u64 = 1_800_000_000_000;
const DAY: u64 = 24 * 3_600_000;

fn acc(s: &str) -> AccountId {
    s.parse().unwrap()
}

fn ctx(by: &str, now_ms: u64, yocto: u128) {
    testing_env!(VMContextBuilder::new()
        .current_account_id(acc("timelock.test"))
        .predecessor_account_id(acc(by))
        .block_timestamp(now_ms * 1_000_000)
        .attached_deposit(NearToken::from_yoctonear(yocto))
        .build());
}

fn contract() -> Contract {
    ctx("deployer.test", T0, 0);
    Contract::new(acc("gd.test"), acc("multisig.test"), vec![acc("guard.test")], 2 * DAY)
}

fn approve() -> Action {
    Action::Approve { old_hash: "11".repeat(32), new_hash: "22".repeat(32) }
}

fn panics(f: impl FnOnce() + std::panic::UnwindSafe) -> bool {
    std::panic::catch_unwind(f).is_err()
}

#[test]
fn delay_has_a_floor() {
    ctx("deployer.test", T0, 0);
    assert!(panics(|| {
        Contract::new(acc("gd.test"), acc("multisig.test"), vec![], DAY);
    }));
    let mut c = contract();
    ctx("multisig.test", T0, 1);
    assert!(panics(move || {
        c.queue(Action::SetDelay { delay_ms: DAY });
    }));
}

#[test]
fn only_the_proposer_queues_with_one_yocto() {
    let c = contract();
    for (by, yocto) in [("guard.test", 1), ("anyone.test", 1), ("multisig.test", 0), ("multisig.test", 2)] {
        let mut c = Contract { queue: c.queue.clone(), guardians: c.guardians.clone(), ..Contract::new(acc("gd.test"), acc("multisig.test"), vec![], 2 * DAY) };
        ctx(by, T0, yocto);
        assert!(panics(move || {
            c.queue(approve());
        }), "{by} {yocto}");
    }
}

#[test]
fn an_approval_waits_the_delay_then_anyone_runs_it() {
    let mut c = contract();
    ctx("multisig.test", T0, 1);
    let id = c.queue(approve());
    assert_eq!(c.list()[0].ready_at_ms, T0 + 2 * DAY);
    ctx("anyone.test", T0 + 2 * DAY - 1, 0);
    let mut early = Contract { queue: c.queue.clone(), guardians: c.guardians.clone(), ..Contract::new(acc("gd.test"), acc("multisig.test"), vec![], 2 * DAY) };
    ctx("anyone.test", T0 + 2 * DAY - 1, 0);
    assert!(panics(move || {
        early.execute(id);
    }));
    ctx("anyone.test", T0 + 2 * DAY, 0);
    assert!(c.execute(id).is_some(), "a call to the deployer");
    assert!(c.list().is_empty());
}

#[test]
fn bad_hashes_are_refused_when_queued() {
    let mut c = contract();
    ctx("multisig.test", T0, 1);
    assert!(panics(move || {
        c.queue(Action::Approve { old_hash: "11".repeat(31), new_hash: "22".repeat(32) });
    }));
}

#[test]
fn guardians_and_proposer_cancel_others_cannot() {
    let mut c = contract();
    ctx("multisig.test", T0, 1);
    let a = c.queue(approve());
    let b = c.queue(Action::SetProposer { proposer: acc("evil.test") });
    ctx("guard.test", T0 + 1, 1);
    c.cancel(b);
    assert_eq!(c.list().len(), 1);
    ctx("multisig.test", T0 + 1, 1);
    c.cancel(a);
    assert!(c.list().is_empty());
    ctx("multisig.test", T0, 1);
    let x = c.queue(approve());
    ctx("anyone.test", T0 + 1, 1);
    assert!(panics(move || c.cancel(x)));
}

#[test]
fn ready_actions_expire() {
    let mut c = contract();
    ctx("multisig.test", T0, 1);
    let id = c.queue(approve());
    ctx("anyone.test", T0 + 2 * DAY + GRACE_MS + 1, 0);
    assert!(panics(move || {
        c.execute(id);
    }));
}

#[test]
fn settings_change_only_through_the_queue() {
    let mut c = contract();
    ctx("multisig.test", T0, 1);
    let d = c.queue(Action::SetDelay { delay_ms: 5 * DAY });
    let p = c.queue(Action::SetProposer { proposer: acc("new-multisig.test") });
    let g = c.queue(Action::SetGuardians { guardians: vec![acc("g1.test"), acc("g2.test")] });
    ctx("anyone.test", T0 + 2 * DAY, 0);
    assert!(c.execute(d).is_none() && c.execute(p).is_none() && c.execute(g).is_none());
    let cfg = c.config();
    assert_eq!(cfg["delay_ms"], 5 * DAY);
    assert_eq!(cfg["proposer"], "new-multisig.test");
    assert_eq!(cfg["guardians"], json!(["g1.test", "g2.test"]));
    // The new delay applies to what's queued next.
    ctx("new-multisig.test", T0 + 2 * DAY, 1);
    c.queue(approve());
    assert_eq!(c.list()[0].ready_at_ms, T0 + 7 * DAY);
}

#[test]
fn duplicate_guardians_are_refused() {
    let mut c = contract();
    ctx("multisig.test", T0, 1);
    assert!(panics(move || {
        c.queue(Action::SetGuardians { guardians: vec![acc("g.test"), acc("g.test")] });
    }));
}
