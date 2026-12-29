use super::*;
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use defuse_crypto::p256::p256::ecdsa::{Signature, SigningKey, signature::Signer};
use defuse_wallet::{Request, State, Timestamp};
use near_sdk::test_utils::VMContextBuilder;
use near_sdk::testing_env;
use sha2::{Digest, Sha256};
use std::panic::{AssertUnwindSafe, catch_unwind};

const DAY: u64 = 86_400_000;
const T0: u64 = 1_800_000_000_000;

fn wallet_id() -> AccountId {
    "0s1111111111111111111111111111111111111111".parse().unwrap()
}

fn ctx(now_ms: u64) {
    testing_env!(VMContextBuilder::new().current_account_id(wallet_id()).block_timestamp(now_ms * 1_000_000).build());
}

fn key(seed: u8) -> SigningKey {
    SigningKey::from_slice(&[seed; 32]).unwrap()
}

fn compressed(k: &SigningKey) -> Key {
    k.verifying_key().to_sec1_point(true).as_bytes().try_into().unwrap()
}

/// What an authenticator does: DER-sign sha256(authData || sha256(clientDataJSON)).
fn proof(k: &SigningKey, hash: &[u8; 32], named: bool) -> String {
    let cdj = format!(r#"{{"type":"webauthn.get","challenge":"{}","origin":"https://wallet.marvii.xyz","crossOrigin":false}}"#, URL_SAFE_NO_PAD.encode(hash));
    let auth = [[0x11u8; 32].as_slice(), &[0x05, 0, 0, 0, 1]].concat();
    let signed = [auth.as_slice(), Sha256::digest(cdj.as_bytes()).as_slice()].concat();
    let sig: Signature = k.sign(&signed);
    let sig = sig.normalize_s();
    let mut v = serde_json::json!({
        "authenticator_data": URL_SAFE_NO_PAD.encode(&auth),
        "client_data_json": cdj,
        "signature": format!("p256:{}", bs58::encode(sig.to_bytes()).into_string()),
    });
    if named {
        v["key"] = hex::encode(compressed(k)).into();
    }
    v.to_string()
}

/// A wallet as v1 left it: its state under `b""`, nothing under v2's key.
fn setup(first: &SigningKey) {
    ctx(T0);
    let state = State::new(P256CompressedPublicKey(compressed(first))).extensions(["ext.testnet".parse::<AccountId>().unwrap()]);
    env::storage_write(defuse_wallet::STATE_KEY, &borsh::to_vec(&state).unwrap());
}

fn contract() -> Contract {
    borsh::from_slice(&env::storage_read(defuse_wallet::STATE_KEY).unwrap()).unwrap()
}

fn request_msg(nonce: u32) -> RequestMessage {
    RequestMessage {
        pay_for_gas: false,
        chain_id: "test".into(),
        signer_id: wallet_id(),
        nonce,
        created_at: Timestamp::now(),
        timeout: core::time::Duration::from_secs(600),
        request: Request::new(),
    }
}

fn request_ok(k: &SigningKey, named: bool) -> bool {
    let first = P256CompressedPublicKey(first_key());
    let m = request_msg(7);
    MarviiKeys::verify_request_msg(&first, &m, &proof(k, &m.hash(), named))
}

fn key_msg(nonce: u64, now: u64, action: KeyAction) -> KeyMessage {
    KeyMessage { chain_id: "test".into(), signer_id: wallet_id(), nonce, expires_at_ms: now + 60_000, action }
}

fn run(k: &SigningKey, m: KeyMessage) -> bool {
    let p = proof(k, &m.hash(), true);
    catch_unwind(AssertUnwindSafe(|| contract().m_execute_keys(m, p))).is_ok()
}

fn apply(id: u32) -> bool {
    catch_unwind(AssertUnwindSafe(|| contract().m_apply_key_change(id))).is_ok()
}

fn add(k: &SigningKey) -> KeyAction {
    KeyAction::Propose { change: KeyChange::Add { key: hex::encode(compressed(k)) } }
}
fn remove(k: &SigningKey) -> KeyAction {
    KeyAction::Propose { change: KeyChange::Remove { key: hex::encode(compressed(k)) } }
}

#[test]
fn v1_proofs_still_verify() {
    let a = key(1);
    setup(&a);
    assert!(request_ok(&a, false), "a v1 proof (no key named) means the first passkey");
    assert!(request_ok(&a, true), "naming the first passkey works too");
    assert!(!request_ok(&key(2), false), "another key's signature fails");
    assert!(!request_ok(&key(2), true), "a key that isn't on the wallet fails");
    assert_eq!(contract().m_keys().keys, vec![hex::encode(compressed(&a))]);
}

#[test]
fn add_a_second_passkey_then_remove_the_first() {
    let (a, b) = (key(1), key(2));
    setup(&a);
    assert!(run(&a, key_msg(0, T0, add(&b))));
    assert!(!request_ok(&b, true), "a proposed key doesn't work before its delay");
    ctx(T0 + DAY);
    assert!(!apply(0), "nor can it be applied early");
    ctx(T0 + 2 * DAY);
    assert!(apply(0));
    assert!(request_ok(&b, true), "the second passkey signs requests");
    assert!(!request_ok(&b, false), "it must name itself: an unnamed proof means the first passkey");
    // The second passkey removes the first (e.g. a lost phone).
    let now = T0 + 2 * DAY;
    assert!(run(&b, key_msg(1, now, remove(&a))));
    assert!(request_ok(&a, false), "the first still works during the delay");
    ctx(now + 2 * DAY);
    assert!(apply(1));
    assert!(!request_ok(&a, false) && !request_ok(&a, true), "the first passkey no longer works");
    assert!(request_ok(&b, true));
    let v = contract().m_keys();
    assert_eq!(v.keys, vec![hex::encode(compressed(&b))]);
    assert!(v.first_removed);
    // The last passkey stays.
    assert!(!run(&b, key_msg(2, now + 2 * DAY, remove(&b))));
}

#[test]
fn a_change_can_be_cancelled() {
    let (a, b, c) = (key(1), key(2), key(3));
    setup(&a);
    // Someone with the first passkey adds a key; the owner cancels it.
    assert!(run(&a, key_msg(0, T0, add(&c))));
    assert!(run(&a, key_msg(1, T0, KeyAction::Cancel { id: 0 })));
    ctx(T0 + 3 * DAY);
    assert!(!apply(0), "a cancelled change can't be applied");
    assert!(!request_ok(&c, true));
    assert!(!run(&b, key_msg(2, T0 + 3 * DAY, add(&c))), "only a current passkey can propose");
}

#[test]
fn key_messages_are_checked() {
    let (a, b) = (key(1), key(2));
    setup(&a);
    assert!(!run(&a, key_msg(1, T0, add(&b))), "wrong nonce");
    let mut m = key_msg(0, T0, add(&b));
    m.chain_id = "mainnet".into();
    assert!(!run(&a, m), "wrong chain");
    let mut m = key_msg(0, T0, add(&b));
    m.signer_id = "0s2222222222222222222222222222222222222222".parse().unwrap();
    assert!(!run(&a, m), "another wallet");
    let mut m = key_msg(0, T0, add(&b));
    m.expires_at_ms = T0 + 2 * MAX_MESSAGE_MS;
    assert!(!run(&a, m), "expires too late");
    let m = key_msg(0, T0, add(&b));
    let p = proof(&a, &key_msg(0, T0, add(&key(9))).hash(), true);
    assert!(catch_unwind(AssertUnwindSafe(|| contract().m_execute_keys(m.clone(), p))).is_err(), "a signature over another message");
    assert!(run(&a, m.clone()));
    assert!(!run(&a, m), "a message can't be replayed");
    assert!(!run(&a, key_msg(1, T0, add(&a))), "a key already on the wallet");
    assert!(!run(&a, key_msg(1, T0, KeyAction::Propose { change: KeyChange::Add { key: "02".to_string() + &"ff".repeat(32) } })), "not a curve point");
}

#[test]
fn v1_state_is_untouched() {
    let (a, b) = (key(1), key(2));
    setup(&a);
    let before = env::storage_read(defuse_wallet::STATE_KEY).unwrap();
    assert!(run(&a, key_msg(0, T0, add(&b))));
    ctx(T0 + 2 * DAY);
    assert!(apply(0));
    assert_eq!(env::storage_read(defuse_wallet::STATE_KEY).unwrap(), before);
}

/// The same vector is in `near/core` (`key_message_hash`), so the page signs
/// exactly what the wallet checks.
#[test]
fn key_message_hash_vector() {
    ctx(T0);
    let m = KeyMessage {
        chain_id: "testnet".into(),
        signer_id: wallet_id(),
        nonce: 3,
        expires_at_ms: 1_800_000_060_000,
        action: KeyAction::Propose { change: KeyChange::Add { key: hex::encode(compressed(&key(2))) } },
    };
    assert_eq!(hex::encode(m.hash()), "3396a010c285c8135f08a10f56032ddc502c02a9d29e54de50bc0077376f0c05");
    let c = KeyMessage { action: KeyAction::Cancel { id: 5 }, ..m };
    assert_eq!(hex::encode(c.hash()), "50141b46b5942bad834038abc0fdb7d6ab4c1921aac8668bb00162fc7f0ed2dd");
}
