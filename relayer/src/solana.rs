//! Solana fees for the passkey's Swig wallet (docs/solana.md). The wallet page
//! builds each transaction with this relayer as its fee payer and sends the
//! message here; the relayer checks it, signs it as fee payer, simulates it
//! and sends it. Solana has no paymaster, so this is how users pay no fees.
//!
//! The fee payer signs every transaction, and a signer's signature carries
//! into the programs it calls, so the message is checked strictly:
//! - a legacy message, with the relayer as its only signer
//! - only Swig and the secp256r1 precompile are called, and the precompile
//!   with no accounts
//! - Swig instructions are only create, add authority, remove authority and
//!   SignV2; at most one create
//! - in create, add and remove the relayer is exactly the payer account
//!   (second), so it pays only the rent those instructions take
//! - SignV2 never names the relayer, so no call made from the wallet can
//!   spend from it
//!
//! Agents bound to a grant of Marvii's rules program (`docs/solana-policy.md`,
//! program id in `MARVII_SOLANA_RULES`) send their own transactions here, signed
//! by the agent, and the relayer pays for them too. Such a message has exactly
//! two signers (the relayer first, then the agent) and exactly two
//! instructions: the rules program's check, then Swig's SignV2; neither names
//! the relayer. Passkey transactions may also create a grant (the relayer is
//! its payer, first account) and close one (refunding the relayer).
//!
//! Transactions are capped per hour (`MARVII_SOLANA_HOUR`, default 200).
//! The key is `MARVII_SOLANA_PAYER_KEY` (the 32-byte seed, hex); the RPC is
//! `MARVII_SOLANA_RPC` (default devnet). What the wallet allows is checked
//! on-chain by Swig, not here.

use axum::{http::StatusCode, Json};
use base64::Engine;
use ed25519_dalek::{Signer, SigningKey};
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

pub const SWIG_PROGRAM: &str = "swigypWHEksbC64pWKwah1WTeh9JXwx8H1rJHLdbQMB";
pub const SECP256R1_PROGRAM: &str = "Secp256r1SigVerify1111111111111111111111111";
const MAX_MESSAGE: usize = 1232;
const MAX_INSTRUCTIONS: usize = 6;

type Reply = Result<Json<Value>, (StatusCode, Json<Value>)>;

fn refuse(status: StatusCode, e: impl std::fmt::Display) -> (StatusCode, Json<Value>) {
    (status, Json(json!({ "error": e.to_string() })))
}

fn key() -> Option<&'static SigningKey> {
    static KEY: OnceLock<Option<SigningKey>> = OnceLock::new();
    KEY.get_or_init(|| {
        let h = std::env::var("MARVII_SOLANA_PAYER_KEY").ok()?;
        let b: [u8; 32] = hex::decode(h.trim()).ok()?.try_into().ok()?;
        Some(SigningKey::from_bytes(&b))
    })
    .as_ref()
}

fn rpc_url() -> String {
    std::env::var("MARVII_SOLANA_RPC").ok().filter(|s| !s.is_empty()).unwrap_or_else(|| "https://api.devnet.solana.com".into())
}

fn b58(s: &str) -> [u8; 32] {
    bs58::decode(s).into_vec().ok().and_then(|v| v.try_into().ok()).expect("constant address")
}

fn shortvec(b: &[u8], o: &mut usize) -> Result<usize, String> {
    let mut n = 0usize;
    for i in 0..3 {
        let x = *b.get(*o).ok_or("message too short")?;
        *o += 1;
        n |= ((x & 0x7f) as usize) << (7 * i);
        if x & 0x80 == 0 {
            return Ok(n);
        }
    }
    Err("bad length".into())
}

fn take<'a>(b: &'a [u8], o: &mut usize, n: usize) -> Result<&'a [u8], String> {
    let s = b.get(*o..*o + n).ok_or("message too short")?;
    *o += n;
    Ok(s)
}

pub fn rules_program() -> Option<[u8; 32]> {
    let s = std::env::var("MARVII_SOLANA_RULES").ok()?;
    bs58::decode(s.trim()).into_vec().ok()?.try_into().ok()
}

/// Checks a legacy message against the rules above; returns how many signers it has.
pub fn check_message(msg: &[u8], payer: &[u8; 32], rules: Option<&[u8; 32]>) -> Result<usize, String> {
    if msg.len() > MAX_MESSAGE {
        return Err("message too large".into());
    }
    if msg.first().is_some_and(|b| b & 0x80 != 0) {
        return Err("only legacy messages".into());
    }
    let mut o = 0;
    let header = take(msg, &mut o, 3)?;
    let signers = header[0] as usize;
    if signers != 1 && (signers != 2 || rules.is_none()) {
        return Err("the relayer must be the only signer, or the first of the relayer and an agent".into());
    }
    let n = shortvec(msg, &mut o)?;
    let keys: Vec<&[u8]> = (0..n).map(|_| take(msg, &mut o, 32)).collect::<Result<_, _>>()?;
    if keys.first().copied() != Some(payer.as_slice()) {
        return Err("the relayer must pay the fee".into());
    }
    take(msg, &mut o, 32)?; // blockhash
    let count = shortvec(msg, &mut o)?;
    if count == 0 || count > MAX_INSTRUCTIONS {
        return Err("wrong number of instructions".into());
    }
    let (swig, secp) = (b58(SWIG_PROGRAM), b58(SECP256R1_PROGRAM));
    if signers == 2 && count != 2 {
        return Err("an agent transaction is the rules check, then SignV2".into());
    }
    let mut creates = 0;
    for ix in 0..count {
        let program = *take(msg, &mut o, 1)?.first().unwrap() as usize;
        let na = shortvec(msg, &mut o)?;
        let accounts = take(msg, &mut o, na)?;
        let nd = shortvec(msg, &mut o)?;
        let data = take(msg, &mut o, nd)?;
        let pid = *keys.get(program).ok_or("bad program index")?;
        if accounts.iter().any(|&i| i as usize >= keys.len()) {
            return Err("bad account index".into());
        }
        let is_payer = |i: &u8| *i == 0;
        if rules.is_some_and(|r| pid == r.as_slice()) {
            let payer_at: Vec<usize> = accounts.iter().enumerate().filter(|(_, i)| is_payer(i)).map(|(n, _)| n).collect();
            match (data.first(), signers) {
                // check, first in an agent transaction
                (Some(1), 2) if ix == 0 && payer_at.is_empty() => {}
                // create_grant: the relayer pays the rent, as the first account
                (Some(0), 1) if payer_at == [0] => {}
                // close_grant: the rent goes back to the relayer, or elsewhere
                (Some(3), 1) if payer_at.is_empty() || payer_at == [2] => {}
                _ => return Err("this rules instruction is not relayed".into()),
            }
            continue;
        }
        if signers == 2 && (ix != 1 || pid != swig.as_slice() || data.get(..2) != Some(&[11, 0][..])) {
            return Err("an agent transaction is the rules check, then SignV2".into());
        }
        if pid == secp.as_slice() {
            if na != 0 {
                return Err("the precompile takes no accounts".into());
            }
            continue;
        }
        if pid != swig.as_slice() {
            return Err("only Swig, the secp256r1 precompile and Marvii's rules".into());
        }
        let kind = u16::from_le_bytes(data.get(..2).ok_or("empty Swig instruction")?.try_into().unwrap());
        match kind {
            0 | 1 | 2 => {
                if kind == 0 {
                    creates += 1;
                }
                if accounts.get(1) != Some(&0) || accounts.iter().filter(|i| is_payer(i)).count() != 1 {
                    return Err("the relayer may only be the payer account".into());
                }
            }
            11 => {
                if accounts.iter().any(is_payer) {
                    return Err("a wallet call may not name the relayer".into());
                }
            }
            _ => return Err(format!("Swig instruction {kind} is not relayed")),
        }
    }
    if creates > 1 {
        return Err("one wallet at a time".into());
    }
    if o != msg.len() {
        return Err("trailing bytes".into());
    }
    Ok(signers)
}

static SENT: Mutex<(u64, u32)> = Mutex::new((0, 0));

fn take_slot(limit: u32, now_s: u64) -> Result<(), String> {
    let mut s = SENT.lock().unwrap();
    if s.0 != now_s / 3600 {
        *s = (now_s / 3600, 0);
    }
    if s.1 >= limit {
        return Err("too many Solana transactions this hour; try again later".into());
    }
    s.1 += 1;
    Ok(())
}

async fn call(method: &str, params: Value) -> Result<Value, (StatusCode, Json<Value>)> {
    let r = reqwest::Client::new()
        .post(rpc_url())
        .json(&json!({ "jsonrpc": "2.0", "id": 1, "method": method, "params": params }))
        .timeout(Duration::from_secs(20))
        .send()
        .await
        .map_err(|e| refuse(StatusCode::BAD_GATEWAY, e.without_url()))?;
    let v: Value = r.json().await.map_err(|e| refuse(StatusCode::BAD_GATEWAY, e.without_url()))?;
    if let Some(e) = v.get("error") {
        return Err(refuse(StatusCode::BAD_GATEWAY, e));
    }
    Ok(v["result"].clone())
}

/// `GET /solana/payer`: the fee payer's address (the page builds messages with it).
pub async fn payer() -> Reply {
    let k = key().ok_or_else(|| refuse(StatusCode::SERVICE_UNAVAILABLE, "Solana is not set up on this relayer"))?;
    Ok(Json(json!({ "payer": bs58::encode(k.verifying_key().as_bytes()).into_string() })))
}

#[derive(Deserialize)]
pub struct RelayBody {
    /// The legacy message, base64.
    message: String,
    /// The agent's signature (base64), for an agent transaction.
    #[serde(default)]
    signatures: Vec<String>,
}

/// `POST /solana/relay`: check, sign as fee payer, simulate, send.
pub async fn relay(Json(b): Json<RelayBody>) -> Reply {
    let k = key().ok_or_else(|| refuse(StatusCode::SERVICE_UNAVAILABLE, "Solana is not set up on this relayer"))?;
    let msg = base64::engine::general_purpose::STANDARD.decode(b.message.trim()).map_err(|e| refuse(StatusCode::BAD_REQUEST, e))?;
    let rules = rules_program();
    let signers = check_message(&msg, k.verifying_key().as_bytes(), rules.as_ref()).map_err(|e| refuse(StatusCode::BAD_REQUEST, e))?;
    let others: Vec<Vec<u8>> = b.signatures.iter().map(|s| base64::engine::general_purpose::STANDARD.decode(s.trim())).collect::<Result<_, _>>().map_err(|e| refuse(StatusCode::BAD_REQUEST, e))?;
    if others.len() != signers - 1 || others.iter().any(|s| s.len() != 64) {
        return Err(refuse(StatusCode::BAD_REQUEST, "one 64-byte signature for each signer after the relayer"));
    }
    let limit = std::env::var("MARVII_SOLANA_HOUR").ok().and_then(|v| v.parse().ok()).unwrap_or(200);
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    take_slot(limit, now).map_err(|e| refuse(StatusCode::TOO_MANY_REQUESTS, e))?;
    let mut tx = vec![signers as u8];
    tx.extend_from_slice(&k.sign(&msg).to_bytes());
    for s in &others {
        tx.extend_from_slice(s);
    }
    tx.extend_from_slice(&msg);
    let wire = base64::engine::general_purpose::STANDARD.encode(&tx);
    // Simulate first: a transaction that fails on-chain still costs its fee.
    let sim = call("simulateTransaction", json!([wire, { "encoding": "base64", "sigVerify": true, "commitment": "confirmed" }])).await?;
    if !sim["value"]["err"].is_null() {
        let logs: Vec<&str> = sim["value"]["logs"].as_array().map(|l| l.iter().filter_map(Value::as_str).filter(|s| s.contains("rror") || s.contains("failed")).collect()).unwrap_or_default();
        return Err(refuse(StatusCode::BAD_REQUEST, json!({ "refused": sim["value"]["err"], "logs": logs })));
    }
    let sig = call("sendTransaction", json!([wire, { "encoding": "base64", "skipPreflight": true }])).await?;
    Ok(Json(json!({ "signature": sig })))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A legacy message from parts: keys[0] is the signer.
    fn message(keys: &[[u8; 32]], ixs: &[(u8, Vec<u8>, Vec<u8>)]) -> Vec<u8> {
        let mut m = vec![1, 0, 0, keys.len() as u8];
        for k in keys {
            m.extend_from_slice(k);
        }
        m.extend_from_slice(&[7; 32]);
        m.push(ixs.len() as u8);
        for (p, a, d) in ixs {
            m.push(*p);
            m.push(a.len() as u8);
            m.extend_from_slice(a);
            m.push(d.len() as u8);
            m.extend_from_slice(d);
        }
        m
    }

    #[test]
    fn relays_only_swig_with_the_relayer_as_payer() {
        let payer = [1u8; 32];
        let (swig, secp, system, other) = (b58(SWIG_PROGRAM), b58(SECP256R1_PROGRAM), [0u8; 32], [9u8; 32]);
        let keys = [payer, other, swig, secp, system];
        // create / add / remove: the relayer is the payer account.
        let add = message(&keys, &[(3, vec![], vec![1, 2]), (2, vec![1, 0, 4], vec![1, 0])]);
        assert!(check_message(&add, &payer, None).is_ok());
        let create = message(&keys, &[(2, vec![1, 0, 1, 4], vec![0, 0])]);
        assert!(check_message(&create, &payer, None).is_ok());
        // SignV2 that names the relayer (as a recipient, or anywhere): refused.
        let sign = |a: Vec<u8>| message(&keys, &[(3, vec![], vec![]), (2, a, vec![11, 0])]);
        assert!(check_message(&sign(vec![1, 1, 4]), &payer, None).is_ok());
        assert!(check_message(&sign(vec![1, 1, 4, 0]), &payer, None).is_err());
        // The relayer in another place than the payer slot.
        assert!(check_message(&message(&keys, &[(2, vec![0, 1, 4], vec![1, 0])]), &payer, None).is_err());
        assert!(check_message(&message(&keys, &[(2, vec![1, 0, 0], vec![1, 0])]), &payer, None).is_err());
        // Other programs and instructions.
        assert!(check_message(&message(&keys, &[(4, vec![0, 1], vec![2, 0, 0, 0])]), &payer, None).is_err());
        assert!(check_message(&message(&keys, &[(2, vec![1, 0, 4], vec![3, 0])]), &payer, None).is_err());
        assert!(check_message(&message(&keys, &[(3, vec![0], vec![])]), &payer, None).is_err());
        // Two creates, a second signer, another fee payer, versioned, trailing bytes.
        assert!(check_message(&message(&keys, &[(2, vec![1, 0, 4], vec![0, 0]), (2, vec![1, 0, 4], vec![0, 0])]), &payer, None).is_err());
        let mut two = add.clone();
        two[0] = 2;
        assert!(check_message(&two, &payer, None).is_err());
        assert!(check_message(&message(&[other, payer, swig], &[(2, vec![0, 1], vec![1, 0])]), &payer, None).is_err());
        let mut v0 = add.clone();
        v0.insert(0, 0x80);
        assert!(check_message(&v0, &payer, None).is_err());
        let mut extra = add;
        extra.push(0);
        assert!(check_message(&extra, &payer, None).is_err());
    }

    #[test]
    fn agent_transactions_and_grants() {
        let payer = [1u8; 32];
        let (swig, rules, agent, system) = (b58(SWIG_PROGRAM), [5u8; 32], [6u8; 32], [0u8; 32]);
        let keys = [payer, agent, swig, rules, system];
        let two = |ixs: &[(u8, Vec<u8>, Vec<u8>)]| {
            let mut m = message(&keys, ixs);
            m[0] = 2;
            m
        };
        let r = Some(&rules);
        // check (agent signs), then SignV2: relayed, only when the rules program is set.
        let ok = two(&[(3, vec![2, 4, 1], vec![1]), (2, vec![2, 4], vec![11, 0])]);
        assert_eq!(check_message(&ok, &payer, r), Ok(2));
        assert!(check_message(&ok, &payer, None).is_err());
        // Naming the relayer, the wrong order, a third instruction, no check.
        assert!(check_message(&two(&[(3, vec![2, 0], vec![1]), (2, vec![2, 4], vec![11, 0])]), &payer, r).is_err());
        assert!(check_message(&two(&[(3, vec![2], vec![1]), (2, vec![2, 0], vec![11, 0])]), &payer, r).is_err());
        assert!(check_message(&two(&[(2, vec![2, 4], vec![11, 0]), (3, vec![2], vec![1])]), &payer, r).is_err());
        assert!(check_message(&two(&[(3, vec![2], vec![1]), (2, vec![2], vec![11, 0]), (2, vec![2], vec![11, 0])]), &payer, r).is_err());
        assert!(check_message(&two(&[(3, vec![2], vec![1]), (2, vec![2], vec![1, 0])]), &payer, r).is_err());
        assert!(check_message(&two(&[(4, vec![0, 1], vec![2, 0, 0, 0]), (2, vec![2], vec![11, 0])]), &payer, r).is_err());
        // Passkey transactions: create a grant (relayer pays, first account), close one.
        assert!(check_message(&message(&keys, &[(3, vec![0, 2, 4], vec![0, 1])]), &payer, r).is_ok());
        assert!(check_message(&message(&keys, &[(3, vec![2, 0, 4], vec![0, 1])]), &payer, r).is_err());
        assert!(check_message(&message(&keys, &[(3, vec![2, 2, 0], vec![3])]), &payer, r).is_ok());
        assert!(check_message(&message(&keys, &[(3, vec![0, 2, 2], vec![3])]), &payer, r).is_err());
        // The check and set_pause are not relayed in passkey transactions.
        assert!(check_message(&message(&keys, &[(3, vec![2], vec![1])]), &payer, r).is_err());
        assert!(check_message(&message(&keys, &[(3, vec![0, 2, 4], vec![2, 1])]), &payer, r).is_err());
    }

    #[test]
    fn capped_per_hour() {
        let base = 2_000 * 3600;
        assert!(take_slot(1, base).is_ok());
        assert!(take_slot(1, base + 1).is_err());
        assert!(take_slot(1, base + 3600).is_ok());
    }
}
