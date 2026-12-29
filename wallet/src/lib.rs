//! Marvii wallet code v2 (`near/NEXT.md` task 2).
//!
//! It is near/intents' passkey wallet (`defuse-wallet-webauthn-p256` at
//! `32cd1f9`), unchanged, with one difference: the signature schema also
//! accepts other passkeys the wallet has added. It ships as an upgrade
//! through our Global Deployer instance, so every wallet on it keeps its
//! address, nonces and extensions, and reads v1's stored state as it is.
//!
//! What it adds, all under its own storage key (`KEYS_KEY`):
//! - More passkeys. A signed request (or NEP-641 message) may name the key
//!   that signed it: a `"key"` field (33-byte compressed P-256, hex) next to
//!   the WebAuthn proof. A proof without it means the first passkey, the one
//!   the address comes from, so v1's proofs work unchanged.
//! - Key changes, signed by any current passkey with a `KeyMessage`: add a
//!   passkey, remove one (the first included), or cancel a change. Adding
//!   and removing wait `delay_ms()` (2 days unless built otherwise) before
//!   anyone can apply them, and any current passkey can cancel them in the
//!   meantime. So a key someone adds behind the owner's back never works
//!   before the owner has had time to see and cancel it.
//! - The last passkey can't be removed.
//!
//! What it doesn't do: protect funds from a stolen passkey. Every current
//! key can sign requests at once, as in v1; the delay only guards the list
//! of keys. Recovery here is a second passkey the owner adds in advance; a
//! guardian recovery module is later work (CLAUDE.md Section 3).

use defuse_crypto::{Curve, p256::{P256CompressedPublicKey, P256Signature}};
use defuse_wallet::{RequestMessage, SignatureSchema, offchain::OffchainMessage, wallet};
use defuse_wallet_webauthn::WalletWebauthnProof;
use defuse_webauthn::{IgnoreUserVerification, Webauthn, p256::P256};
use near_sdk::{AccountId, borsh, env, near};

/// Where v2 keeps its keys. v1's state is under `b""` and is never touched.
pub const KEYS_KEY: &[u8] = b"marvii/keys";
/// At most this many passkeys at once (the first included).
pub const MAX_KEYS: usize = 8;
/// A key message must expire within an hour of the block.
pub const MAX_MESSAGE_MS: u64 = 3_600_000;
/// Prefix of the hash a passkey signs for a `KeyMessage`.
pub const KEY_DOMAIN: &[u8] = b"MARVII_WALLET_KEYS/V1";

/// How long a key change waits. A build input (`MARVII_KEY_DELAY_MS`), so a
/// reproducible build must record it; 2 days by default.
pub fn delay_ms() -> u64 {
    option_env!("MARVII_KEY_DELAY_MS").and_then(|s| s.parse().ok()).unwrap_or(2 * 86_400_000)
}

pub type Key = [u8; 33];

#[near(serializers = [borsh, json])]
#[derive(Clone, Debug, PartialEq, Eq)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum KeyChange {
    Add { key: String },
    Remove { key: String },
}

#[near(serializers = [borsh, json])]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Pending {
    pub id: u32,
    pub change: KeyChange,
    pub ready_at_ms: u64,
}

/// v2's own state.
#[near(serializers = [borsh])]
#[derive(Default, Clone, Debug)]
pub struct Keys {
    /// Passkeys added since creation.
    pub added: Vec<Key>,
    /// Whether the first passkey (v1's `public_key`) has been removed.
    pub first_removed: bool,
    /// The next `KeyMessage` nonce: each message must use exactly this.
    pub nonce: u64,
    pub pending: Vec<Pending>,
    pub next_id: u32,
}

impl Keys {
    pub fn load() -> Self {
        env::storage_read(KEYS_KEY).map(|b| borsh::from_slice(&b).unwrap_or_else(|_| env::panic_str("keys state"))).unwrap_or_default()
    }
    fn save(&self) {
        env::storage_write(KEYS_KEY, &borsh::to_vec(self).unwrap_or_else(|_| unreachable!()));
    }
    /// Every current passkey, the first one first.
    pub fn current(&self, first: &Key) -> Vec<Key> {
        let mut v = vec![];
        if !self.first_removed {
            v.push(*first);
        }
        v.extend(self.added.iter().copied());
        v
    }
}

pub fn parse_key(h: &str) -> Result<Key, &'static str> {
    let b = hex::decode(h.trim_start_matches("0x")).map_err(|_| "key: not hex")?;
    let k: Key = b.try_into().map_err(|_| "key: expected 33 bytes (compressed P-256)")?;
    // Must be a point on the curve.
    <defuse_crypto::p256::P256 as Curve>::PublicKey::try_from(&P256CompressedPublicKey(k)).map_err(|_| "key: not a P-256 public key")?;
    Ok(k)
}

/// Checks a WebAuthn proof over `hash` by one of the wallet's current
/// passkeys: the one the proof names, or the first passkey if it names none.
pub fn verify(first: &Key, hash: &[u8; 32], proof: &str) -> bool {
    let Ok(serde_json::Value::Object(mut obj)) = serde_json::from_str::<serde_json::Value>(proof) else {
        return false;
    };
    let keys = Keys::load();
    let key = match obj.remove("key") {
        None => *first,
        Some(serde_json::Value::String(h)) => match parse_key(&h) {
            Ok(k) => k,
            Err(_) => return false,
        },
        Some(_) => return false,
    };
    if !keys.current(first).contains(&key) {
        return false;
    }
    let Ok(proof) = serde_json::from_value::<WalletWebauthnProof<P256Signature>>(serde_json::Value::Object(obj)) else {
        return false;
    };
    let Ok(pk) = <defuse_crypto::p256::P256 as Curve>::PublicKey::try_from(&P256CompressedPublicKey(key)) else {
        return false;
    };
    let Ok(sig) = <defuse_crypto::p256::P256 as Curve>::Signature::try_from(proof.signature) else {
        return false;
    };
    Webauthn::<P256, IgnoreUserVerification>::verify(&pk, hash, &proof.assertion, &sig)
}

/// v1's schema with more passkeys. The public key type, and so v1's stored
/// state, is the same.
pub struct MarviiKeys;

impl SignatureSchema for MarviiKeys {
    type PublicKey = P256CompressedPublicKey;

    fn verify_request_msg(public_key: &Self::PublicKey, msg: &RequestMessage, proof: &str) -> bool {
        verify(&public_key.0, &msg.hash(), proof)
    }

    fn verify_offchain_msg(public_key: &Self::PublicKey, msg: &OffchainMessage, proof: &str) -> bool {
        verify(&public_key.0, &msg.hash(), proof)
    }
}

wallet! {
    #[wallet(
        schema = MarviiKeys,
        metadata(
            standard(standard = "wallet-webauthn-p256", version = "1.0.0"),
            standard(standard = "marvii-wallet-keys", version = "1.0.0")
        )
    )]
    pub struct Contract(_);
}

/// What a passkey signs to change the keys.
#[near(serializers = [borsh, json])]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KeyMessage {
    pub chain_id: String,
    pub signer_id: AccountId,
    /// Must equal the wallet's next key nonce (`m_keys().nonce`).
    pub nonce: u64,
    pub expires_at_ms: u64,
    pub action: KeyAction,
}

#[near(serializers = [borsh, json])]
#[derive(Clone, Debug, PartialEq, Eq)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum KeyAction {
    /// Start a change; it can be applied once its delay has passed.
    Propose { change: KeyChange },
    /// Cancel a pending change.
    Cancel { id: u32 },
}

impl KeyMessage {
    /// The 32 bytes the passkey signs as its WebAuthn challenge:
    /// `SHA-256("MARVII_WALLET_KEYS/V1" || borsh(msg))`.
    pub fn hash(&self) -> [u8; 32] {
        let mut b = KEY_DOMAIN.to_vec();
        b.extend(borsh::to_vec(self).unwrap_or_else(|_| unreachable!()));
        env::sha256_array(&b)
    }
}

#[near(serializers = [json])]
pub struct KeysView {
    /// Every current passkey (hex, compressed), the first one first.
    pub keys: Vec<String>,
    pub first_removed: bool,
    pub nonce: u64,
    pub pending: Vec<Pending>,
    pub delay_ms: u64,
}

fn log(event: &str, data: serde_json::Value) {
    env::log_str(&format!("EVENT_JSON:{}", serde_json::json!({ "standard": "marvii-wallet-keys", "version": "1.0.0", "event": event, "data": data })));
}

fn first_key() -> Key {
    // v1's state, read with its own type (the struct's other fields follow
    // the key; nothing is written back from here).
    let s = env::storage_read(defuse_wallet::STATE_KEY).unwrap_or_else(|| env::panic_str("no wallet state"));
    let state: defuse_wallet::State<P256CompressedPublicKey> =
        borsh::BorshDeserialize::deserialize(&mut &s[..]).unwrap_or_else(|_| env::panic_str("wallet state"));
    state.public_key.0
}

fn check_change(keys: &Keys, first: &Key, change: &KeyChange) -> Result<(), &'static str> {
    let current = keys.current(first);
    match change {
        KeyChange::Add { key } => {
            let k = parse_key(key)?;
            if current.contains(&k) || (k == *first && keys.first_removed) {
                return Err("that passkey is already on the wallet, or was removed");
            }
            if current.len() >= MAX_KEYS {
                return Err("the wallet already has the most passkeys allowed");
            }
        }
        KeyChange::Remove { key } => {
            let k = parse_key(key)?;
            if !current.contains(&k) {
                return Err("that passkey is not on the wallet");
            }
            if current.len() <= 1 {
                return Err("the wallet's last passkey can't be removed");
            }
        }
    }
    Ok(())
}

#[near]
impl Contract {
    /// Runs a key message signed by one of the wallet's passkeys (the proof
    /// names the key, as for requests).
    pub fn m_execute_keys(&mut self, msg: KeyMessage, proof: String) {
        let first = first_key();
        let mut keys = Keys::load();
        let now = env::block_timestamp_ms();
        if msg.chain_id != env::chain_id() {
            env::panic_str("wrong chain_id");
        }
        if msg.signer_id != env::current_account_id() {
            env::panic_str("wrong signer_id");
        }
        if msg.nonce != keys.nonce {
            env::panic_str("wrong key nonce");
        }
        if msg.expires_at_ms <= now || msg.expires_at_ms > now + MAX_MESSAGE_MS {
            env::panic_str("the key message has expired or expires too late");
        }
        if !verify(&first, &msg.hash(), &proof) {
            env::panic_str("invalid passkey signature");
        }
        keys.nonce += 1;
        match msg.action {
            KeyAction::Propose { change } => {
                check_change(&keys, &first, &change).unwrap_or_else(|e| env::panic_str(e));
                let p = Pending { id: keys.next_id, change, ready_at_ms: now + delay_ms() };
                keys.next_id += 1;
                log("key_change_proposed", serde_json::to_value(&p).unwrap_or_default());
                keys.pending.push(p);
            }
            KeyAction::Cancel { id } => {
                let i = keys.pending.iter().position(|p| p.id == id).unwrap_or_else(|| env::panic_str("no such pending change"));
                let p = keys.pending.remove(i);
                log("key_change_cancelled", serde_json::to_value(&p).unwrap_or_default());
            }
        }
        keys.save();
    }

    /// Applies a pending change once its delay has passed. Anyone may call it.
    pub fn m_apply_key_change(&mut self, id: u32) {
        let first = first_key();
        let mut keys = Keys::load();
        let i = keys.pending.iter().position(|p| p.id == id).unwrap_or_else(|| env::panic_str("no such pending change"));
        if env::block_timestamp_ms() < keys.pending[i].ready_at_ms {
            env::panic_str("the change's delay hasn't passed");
        }
        let p = keys.pending.remove(i);
        // The keys may have changed since it was proposed.
        check_change(&keys, &first, &p.change).unwrap_or_else(|e| env::panic_str(e));
        match &p.change {
            KeyChange::Add { key } => keys.added.push(parse_key(key).unwrap_or_else(|e| env::panic_str(e))),
            KeyChange::Remove { key } => {
                let k = parse_key(key).unwrap_or_else(|e| env::panic_str(e));
                if k == first {
                    keys.first_removed = true;
                } else {
                    keys.added.retain(|x| *x != k);
                }
            }
        }
        log("key_change_applied", serde_json::to_value(&p).unwrap_or_default());
        keys.save();
    }

    pub fn m_keys(&self) -> KeysView {
        let first = first_key();
        let keys = Keys::load();
        KeysView { keys: keys.current(&first).iter().map(hex::encode).collect(), first_removed: keys.first_removed, nonce: keys.nonce, pending: keys.pending, delay_ms: delay_ms() }
    }
}

#[cfg(test)]
mod tests;
