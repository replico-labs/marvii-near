//! Marvii NEAR relayer (testnet). It pays gas and nothing else: every
//! request it forwards is checked again on-chain, by the wallet (the
//! passkey's signature) or the extension (the session rules). It only
//! relays for wallets built from our wallet code with our extension, so it
//! can't be used as a free relayer for other contracts.
//!
//! Environment:
//! - Hosted: `MARVII_RELAYER_SECRET_KEY` (`ed25519:…`, the paying account's
//!   key, the only secret), `MARVII_RELAYER_ACCOUNT`, `MARVII_NEAR_EXTENSION`,
//!   `MARVII_NEAR_KNOWN_EXTENSIONS` (comma-separated older versions) and
//!   `MARVII_NEAR_WALLET_CODE` (the wallet code new wallets use: our Global
//!   Deployer instance's account, so their code can be upgraded) and
//!   `MARVII_NEAR_WALLET_CODE_HASH` (hex: the fixed code of wallets created
//!   before it; either may be left out, not both); `BIND=0.0.0.0`.
//! - Local: `MARVII_NEAR_KEYS`, the directory the devtool writes
//!   (`deployer.json`, `extension*.json`, `wallet_code_hash.txt`, and
//!   `wallet_code.txt` once `devtool publish-deployer` has run).
//! - Keys are never printed.
//! - `MARVII_NEAR_RPC` (default `https://rpc.testnet.fastnear.com`; NEAR's own
//!   `rpc.testnet.near.org` is deprecated and refuses requests with HTTP 429),
//!   `MARVII_NEAR_CHAIN` (default `testnet`), `MARVII_NEAR_SIGNER` (default
//!   `v1.signer-prod.testnet`), `PORT` (default 8787),
//!   `MARVII_PAGE_ORIGIN` (default `http://localhost:5173`).
//! - `MARVII_NAMES_REGISTRY` (e.g. `marvii.testnet`; locally, `names.json`'s
//!   account): the name registry. The relayer forwards NEAR that lands on a
//!   name to its wallet, paying the gas. It holds no key for the registry.
//! - Token lists (`tokens.rs`): optional `MARVII_BLOCKSCOUT_<chain id>`,
//!   `MARVII_NEARBLOCKS`, `MARVII_SOLANA_RPC`, `MARVII_TRONGRID`,
//!   `MARVII_TRONSCAN_API`, `MARVII_TONCENTER_V3`, `MARVII_HORIZON`,
//!   `MARVII_XRPL`, `MARVII_KOIOS`, `MARVII_ETHERSCAN_API_<chain id>`,
//!   `MARVII_EVM_RPC_<chain id>` replace the testnet defaults.
//!   `MARVII_ETHERSCAN_KEY` (a secret, never printed) turns on Polygon,
//!   Monad and BNB Chain token lists.
//! - Spending limits (`limits.rs`): `MARVII_LIMIT_WALLET_DAY`,
//!   `MARVII_LIMIT_HOUR`, `MARVII_FUND_DAY`, `MARVII_FUND_RESERVE_NEAR`.

use anyhow::{Context, Result, anyhow};
use axum::{Json, Router, extract::{Path, Query, State}, http::{HeaderMap, HeaderValue, StatusCode}, routing::{get, post}};
use defuse_wallet::RequestMessage;
use defuse_wallet_sdk::relayer::{WalletRelayRequest, WalletRelayer};
use ed25519_dalek::{Signature, SigningKey, Verifier, VerifyingKey};
use near_kit::{
    Gas, Near, NearToken,
    rpc::{BlockReference, ExecutionStatus, FinalExecutionOutcome, Finality, RpcError},
    transaction::Final,
};
use serde::Deserialize;
use sha2::Digest;
use serde_json::{Value, json};
use std::{fs, path::PathBuf, sync::{Arc, Mutex}};
use tower_http::cors::CorsLayer;

mod chains;
mod evm;
mod limits;
mod solana;
mod tokens;

fn env_or(k: &str, d: &str) -> String {
    std::env::var(k).unwrap_or_else(|_| d.to_string())
}

/// What a new wallet gets once, towards grant deposits and storage.
const FUND: NearToken = NearToken::from_millinear(100);

struct App {
    near: Near,
    /// The paying account.
    payer: String,
    limits: limits::Limits,
    chain: String,
    rpc: String,
    signer: String,
    extension: String,
    /// The wallet code new wallets use (`marvii_near_core::code_id`).
    wallet_code: String,
    /// Every wallet code we accept, `wallet_code` first: a wallet's address
    /// comes from the code it was created with, which never changes.
    wallet_codes: Vec<String>,
    /// The fixed code hash of the first wallets, for pages that only know it.
    legacy_code_hash: Option<String>,
    /// Every extension we've deployed (`extension*.json`). A wallet's
    /// address comes from the one it was created with; it may have moved to
    /// a newer one since.
    known_extensions: Vec<String>,
    /// Agent requests the extension refused for being over the cap, waiting
    /// for the owner's passkey. In memory: a demo, not a queue.
    pending: Mutex<Vec<Value>>,
    /// Approved agent keys, for the SDK's waitForApproval: public key ->
    /// { wallet, key_id }, each checked on-chain before it is stored.
    connects: Mutex<Vec<(String, Value)>>,
    /// The name registry, if names are enabled.
    names: Option<String>,
}

/// Below this, NEAR waiting on a name isn't worth a forward's gas yet.
const MIN_FORWARD: NearToken = NearToken::from_millinear(1);

type Shared = Arc<App>;
type Reply = Result<Json<Value>, (StatusCode, Json<Value>)>;

fn bad(e: impl std::fmt::Display) -> (StatusCode, Json<Value>) {
    // Logged so failures can be diagnosed from the host's logs. These are
    // validation and RPC messages; no key ever appears in them.
    let e = e.to_string();
    eprintln!("refused: {e}");
    (StatusCode::BAD_REQUEST, Json(json!({ "error": e })))
}

fn load_key(dir: &PathBuf, name: &str) -> Result<(String, String)> {
    let v: Value = serde_json::from_slice(&fs::read(dir.join(format!("{name}.json"))).with_context(|| format!("{name}.json"))?)?;
    let seed: [u8; 32] = hex::decode(v["seed_hex"].as_str().ok_or(anyhow!("seed_hex"))?)?
        .try_into()
        .map_err(|_| anyhow!("seed"))?;
    let mut b = seed.to_vec();
    b.extend(SigningKey::from_bytes(&seed).verifying_key().to_bytes());
    let account = v["account_id"].as_str().ok_or(anyhow!("account_id"))?.to_string();
    Ok((account, format!("ed25519:{}", bs58::encode(b).into_string())))
}

#[tokio::main]
async fn main() -> Result<()> {
    let rpc = env_or("MARVII_NEAR_RPC", "https://rpc.testnet.fastnear.com");
    let chain = env_or("MARVII_NEAR_CHAIN", "testnet");
    let mut names = std::env::var("MARVII_NAMES_REGISTRY").ok().filter(|s| !s.is_empty());
    let (payer, secret, extension, known_extensions, (code, legacy)) = match std::env::var("MARVII_RELAYER_SECRET_KEY") {
        // Hosted: one secret (the paying account's key); the rest is public.
        Ok(secret) => {
            let ext = std::env::var("MARVII_NEAR_EXTENSION").context("set MARVII_NEAR_EXTENSION")?;
            let mut known: Vec<String> = env_or("MARVII_NEAR_KNOWN_EXTENSIONS", "").split(',').map(str::trim).filter(|s| !s.is_empty()).map(String::from).collect();
            if !known.contains(&ext) {
                known.push(ext.clone());
            }
            (
                std::env::var("MARVII_RELAYER_ACCOUNT").context("set MARVII_RELAYER_ACCOUNT")?,
                secret,
                ext,
                known,
                (std::env::var("MARVII_NEAR_WALLET_CODE").ok().filter(|s| !s.is_empty()), std::env::var("MARVII_NEAR_WALLET_CODE_HASH").ok().filter(|s| !s.is_empty())),
            )
        }
        // Local: the keys directory the devtool writes.
        Err(_) => {
            let dir = PathBuf::from(std::env::var("MARVII_NEAR_KEYS").context("set MARVII_NEAR_KEYS or MARVII_RELAYER_SECRET_KEY")?);
            let (payer, secret) = load_key(&dir, "deployer")?;
            let (extension, _) = load_key(&dir, "extension")?;
            let mut known = vec![];
            for e in fs::read_dir(&dir)? {
                let name = e?.file_name().to_string_lossy().to_string();
                if let Some(stem) = name.strip_prefix("extension").and_then(|n| n.strip_suffix(".json")) {
                    if !stem.contains("broken") {
                        known.push(load_key(&dir, &format!("extension{stem}"))?.0);
                    }
                }
            }
            let read = |f: &str| fs::read_to_string(dir.join(f)).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
            let codes = (read("wallet_code.txt"), read("wallet_code_hash.txt"));
            if names.is_none() {
                names = load_key(&dir, "names").ok().map(|(account, _)| account);
            }
            (payer, secret, extension, known, codes)
        }
    };
    let wallet_code = code.clone().or(legacy.clone()).context("set MARVII_NEAR_WALLET_CODE or MARVII_NEAR_WALLET_CODE_HASH")?;
    let mut wallet_codes = vec![wallet_code.clone()];
    wallet_codes.extend(legacy.clone().filter(|l| *l != wallet_code));
    for c in &wallet_codes {
        marvii_near_core::code_id(c).map_err(|e| anyhow!("wallet code {c}: {e}"))?;
    }
    let near = Near::custom(rpc.clone(), chain.clone()).credentials(secret, payer.as_str())?.build();
    let app = Arc::new(App {
        near,
        payer: payer.clone(),
        limits: limits::Limits::from_env(),
        chain,
        rpc,
        signer: env_or("MARVII_NEAR_SIGNER", "v1.signer-prod.testnet"),
        extension,
        wallet_code,
        wallet_codes,
        legacy_code_hash: legacy,
        known_extensions,
        pending: Mutex::new(Vec::new()),
        connects: Mutex::new(Vec::new()),
        names,
    });
    if app.names.is_some() {
        tokio::spawn(forward_loop(app.clone()));
    }
    // One page origin, or several separated by commas (each page has its own passkeys).
    let origins = env_or("MARVII_PAGE_ORIGIN", "http://localhost:5173")
        .split(',')
        .map(|o| o.trim().parse::<HeaderValue>())
        .collect::<Result<Vec<_>, _>>()?;
    let cors = CorsLayer::new()
        .allow_origin(origins)
        .allow_methods([axum::http::Method::GET, axum::http::Method::POST])
        .allow_headers([axum::http::header::CONTENT_TYPE]);
    let router = Router::new()
        .route("/config", get(config))
        .route("/evm/{chain_id}/rpc", post(evm::rpc))
        .route("/solana/payer", get(solana::payer))
        .route("/solana/relay", post(solana::relay))
        .route("/wallet/relay", post(relay))
        .route("/wallet/fund", post(fund))
        .route("/wallet/keys", post(keys_execute))
        .route("/wallet/keys/apply", post(keys_apply))
        .route("/agent/execute", post(agent_execute))
        .route("/agent/propose", post(agent_propose))
        .route("/queued/{id}/execute", post(queued_execute))
        .route("/balance/cardano/{address}", get(cardano_balance))
        .route("/utxo/{chain}/address/{address}", get(utxo_address))
        .route("/utxo/{chain}/address/{address}/utxo", get(utxo_coins))
        .route("/utxo/{chain}/fees", get(utxo_fees))
        .route("/utxo/{chain}/tx", post(utxo_broadcast))
        .route("/chain/{chain}/utxos/{address}", get(chains::utxos))
        .route("/chain/{chain}/balance/{address}", get(chains::balance))
        .route("/chain/{chain}/info", get(chains::info))
        .route("/chain/{chain}/tx", post(chains::broadcast))
        .route("/tokens/{chain}/{address}", get(tokens::tokens))
        .route("/logo/{id}", get(tokens::logo))
        .route("/intents/tokens", get(chains::intents_tokens))
        .route("/intents/quote", post(chains::intents_quote))
        .route("/intents/deposit-quote", post(chains::intents_deposit_quote))
        .route("/intents/submit", post(chains::intents_submit))
        .route("/intents/status", get(chains::intents_status))
        .route("/names/forward", post(names_forward))
        .route("/connect", post(connect_report))
        .route("/connect/{public_key}", get(connect_get))
        .route("/pending", get(pending_list))
        .route("/pending/{id}", get(pending_get))
        .route("/pending/{id}/reject", post(pending_reject))
        .layer(cors)
        .with_state(app);
    let port = env_or("PORT", "8787");
    // Hosting platforms need 0.0.0.0; locally it stays on loopback.
    let host = env_or("BIND", "127.0.0.1");
    let listener = tokio::net::TcpListener::bind(format!("{host}:{port}")).await?;
    println!("relayer on 127.0.0.1:{port}, paying from {payer}");
    axum::serve(listener, router).await?;
    Ok(())
}

async fn config(State(a): State<Shared>) -> Json<Value> {
    Json(json!({
        "chain_id": a.chain, "rpc": a.rpc, "signer": a.signer,
        "extension": a.extension, "names": a.names,
        // New wallets use `wallet_code`; `wallet_codes` lists every code a
        // wallet of ours may have been created with (recovery tries each).
        "wallet_code": a.wallet_code, "wallet_codes": a.wallet_codes,
        "wallet_code_hash": a.legacy_code_hash.as_ref().unwrap_or(&a.wallet_code),
        // Earlier Marvii extensions, which a wallet may still have: the page
        // offers to move it to the current one.
        "known_extensions": a.known_extensions,
    }))
}

/// Forwards the NEAR waiting on a name to its wallet, if enough is there.
/// Only names in our registry; the forwarder sends to its fixed wallet, so
/// this can only ever move a deposit to where it was going.
async fn forward_name(a: &App, name: &str) -> Result<Option<String>, String> {
    let registry = a.names.as_deref().ok_or("names are not enabled")?;
    if !name.strip_suffix(registry).is_some_and(|l| l.ends_with('.') && !l[..l.len() - 1].contains('.')) {
        return Err("not one of our names".into());
    }
    let wallet: Option<String> = a.near.view(registry, "wallet_of").args(json!({ "name": name })).await.map_err(|e| e.to_string())?;
    if wallet.is_none() {
        return Err("not one of our names".into());
    }
    let waiting: String = a.near.view(name, "pending").await.map_err(|e| e.to_string())?;
    if waiting.parse::<u128>().map_err(|e| e.to_string())? < MIN_FORWARD.as_yoctonear() {
        return Ok(None);
    }
    let out = a.near.call(name, "forward").gas(Gas::from_tgas(10)).send().wait_until::<Final>().await.map_err(|e| e.to_string())?;
    Ok(Some(out.transaction_hash().to_string()))
}

#[derive(Deserialize)]
struct NameBody {
    name: String,
}

/// The page asks for its own name's deposits to be forwarded now.
async fn names_forward(State(a): State<Shared>, Json(b): Json<NameBody>) -> Reply {
    let tx = forward_name(&a, &b.name).await.map_err(bad)?;
    Ok(Json(json!({ "forwarded": tx.is_some(), "tx_hash": tx })))
}

/// Every 20 seconds, forwards deposits waiting on any name.
async fn forward_loop(a: Shared) {
    let registry = a.names.clone().unwrap();
    loop {
        tokio::time::sleep(std::time::Duration::from_secs(20)).await;
        let mut from = 0u32;
        loop {
            let page: Result<Vec<String>, _> = a.near.view(registry.as_str(), "names").args(json!({ "from_index": from, "limit": 100 })).await;
            let Ok(page) = page else { break };
            for name in &page {
                if let Ok(Some(tx)) = forward_name(&a, name).await {
                    println!("forwarded deposits on {name}, tx {tx}");
                }
            }
            if page.len() < 100 {
                break;
            }
            from += 100;
        }
    }
}

/// The state init that gives this wallet from the public key: one of our
/// wallet codes and one of our extension versions.
fn our_state_init(a: &App, public_key: &str, wallet: &str) -> Result<marvii_near_core::StateInit, String> {
    for code in &a.wallet_codes {
        for ext in &a.known_extensions {
            let si = marvii_near_core::state_init(code, public_key, ext)?;
            if si.derive_account_id().as_str() == wallet {
                return Ok(si);
            }
        }
    }
    Err("not a Marvii wallet".into())
}

/// Checks the public key gives this wallet with our code and extension.
fn our_wallet(a: &App, public_key: &str, wallet: &str) -> Result<(), String> {
    our_state_init(a, public_key, wallet).map(|_| ())
}

async fn initialized(a: &App, wallet: &str) -> Result<bool, String> {
    let id: near_kit::AccountId = wallet.parse().map_err(|_| "bad account id".to_string())?;
    match a.near.rpc().view_account(&id, BlockReference::Finality(Finality::Final)).await {
        // has_contract() only looks at code_hash; our wallets run global code.
        Ok(acc) => Ok(acc.has_contract() || acc.global_contract_hash.is_some() || acc.global_contract_account_id.is_some()),
        Err(RpcError::AccountNotFound { .. }) => Ok(false),
        Err(e) => Err(e.to_string()),
    }
}

/// Checks `key` (compressed hex) is one of the wallet's current passkeys.
/// Wallets still on v1 code have no `m_keys` and only their first passkey.
async fn on_wallet(a: &App, wallet: &str, key: &str) -> Result<(), (StatusCode, Json<Value>)> {
    let v: Value = a.near.view(wallet, "m_keys").await.map_err(|_| bad("this wallet has only its first passkey"))?;
    let listed = v["keys"].as_array().is_some_and(|ks| ks.iter().any(|k| k.as_str() == Some(key)));
    if listed { Ok(()) } else { Err(bad("that passkey is not on this wallet")) }
}

#[derive(Deserialize)]
struct KeysBody {
    /// The wallet's first passkey (its address comes from it), SEC1 or
    /// compressed hex.
    public_key: String,
    /// A wallet v2 `KeyMessage` (JSON).
    msg: Value,
    proof: String,
}

/// Relays a passkey-signed key change (add or remove a passkey, or cancel
/// one) to the wallet's `m_execute_keys`. The wallet checks it again; the
/// change itself waits the wallet's delay.
async fn keys_execute(State(a): State<Shared>, Json(b): Json<KeysBody>) -> Reply {
    let wallet = b.msg["signer_id"].as_str().ok_or_else(|| bad("signer_id"))?.to_string();
    our_wallet(&a, &b.public_key, &wallet).map_err(bad)?;
    if b.msg["chain_id"].as_str() != Some(a.chain.as_str()) {
        return Err(bad("wrong chain_id"));
    }
    if !marvii_near_core::verify_key_proof(&b.public_key, &b.msg.to_string(), &b.proof).map_err(bad)? {
        return Err(bad("passkey signature does not verify"));
    }
    let signer = match marvii_near_core::proof_key(&b.proof) {
        Some(k) => k,
        None => marvii_near_core::compress_public_key(&b.public_key).map_err(bad)?,
    };
    on_wallet(&a, &wallet, &signer).await?;
    a.limits.charge(&wallet).map_err(bad)?;
    let out = a
        .near
        .call(wallet.as_str(), "m_execute_keys")
        .args(json!({ "msg": b.msg, "proof": b.proof }))
        .gas(Gas::from_tgas(50))
        .send()
        .wait_until::<Final>()
        .await
        .map_err(bad)?;
    Ok(Json(summarize(&a, &out)))
}

#[derive(Deserialize)]
struct ApplyBody {
    wallet: String,
    id: u32,
}

/// Applies a key change whose delay has passed (anyone may; we pay gas).
async fn keys_apply(State(a): State<Shared>, Json(b): Json<ApplyBody>) -> Reply {
    let v: Value = a.near.view(b.wallet.as_str(), "m_keys").await.map_err(bad)?;
    let p = v["pending"].as_array().and_then(|ps| ps.iter().find(|p| p["id"] == b.id).cloned()).ok_or_else(|| bad("no such pending change"))?;
    if p["ready_at_ms"].as_u64().unwrap_or(u64::MAX) > now_ms() {
        return Err(bad("still in its delay"));
    }
    a.limits.charge(&b.wallet).map_err(bad)?;
    let out = a
        .near
        .call(b.wallet.as_str(), "m_apply_key_change")
        .args(json!({ "id": b.id }))
        .gas(Gas::from_tgas(30))
        .send()
        .wait_until::<Final>()
        .await
        .map_err(bad)?;
    Ok(Json(summarize(&a, &out)))
}

/// What the page needs to show the result: success, failures, logs, and
/// any value the MPC signer returned.
fn summarize(a: &App, out: &FinalExecutionOutcome) -> Value {
    let mut failures = vec![];
    let mut logs = vec![];
    let mut mpc_signature = Value::Null;
    // A request can ask for several signatures (one per Bitcoin input).
    let mut mpc_signatures = vec![];
    for o in &out.receipts_outcome {
        logs.extend(o.outcome.logs.iter().cloned());
        match &o.outcome.status {
            ExecutionStatus::Failure(e) => failures.push(json!({ "on": o.outcome.executor_id.to_string(), "error": format!("{e:?}") })),
            ExecutionStatus::SuccessValue(v) if o.outcome.executor_id.as_str() == a.signer && !v.is_empty() => {
                mpc_signature = serde_json::from_slice(&v[..]).unwrap_or(Value::Null);
                mpc_signatures.push(mpc_signature.clone());
            }
            _ => {}
        }
    }
    json!({
        "tx_hash": out.transaction_hash().to_string(),
        "ok": failures.is_empty() && out.is_success(),
        "failures": failures,
        "logs": logs,
        "mpc_signature": mpc_signature,
        "mpc_signatures": mpc_signatures,
    })
}

#[derive(Deserialize)]
struct RelayBody {
    /// The passkey's P-256 public key, SEC1 hex.
    public_key: String,
    msg: RequestMessage,
    proof: String,
    /// Set when this request is the owner approving a pending agent request.
    #[serde(default)]
    pending_id: Option<u64>,
}

/// Relays a passkey-signed request to the wallet's `w_execute_signed`,
/// deploying the wallet first if needed.
async fn relay(State(a): State<Shared>, Json(b): Json<RelayBody>) -> Reply {
    our_wallet(&a, &b.public_key, b.msg.signer_id.as_str()).map_err(bad)?;
    if b.msg.chain_id != a.chain {
        return Err(bad("wrong chain_id"));
    }
    // Check the proof here too, so a bad one doesn't cost gas.
    let msg_json = serde_json::to_string(&b.msg).map_err(bad)?;
    if !marvii_near_core::verify_proof(&b.public_key, &msg_json, &b.proof).map_err(bad)? {
        return Err(bad("passkey signature does not verify"));
    }
    // Signed by another of the wallet's passkeys (wallet v2): only if the
    // wallet lists it, so a request that would fail costs no gas.
    if let Some(k) = marvii_near_core::proof_key(&b.proof) {
        on_wallet(&a, b.msg.signer_id.as_str(), &k).await?;
    }
    a.limits.charge(b.msg.signer_id.as_str()).map_err(bad)?;
    let mut req = WalletRelayRequest::new(b.msg.clone(), b.proof);
    if !initialized(&a, b.msg.signer_id.as_str()).await.map_err(bad)? {
        // The state the wallet was created with: the wallet code and
        // extension version whose state init gives this exact address.
        req = req.deterministic_state_init(our_state_init(&a, &b.public_key, b.msg.signer_id.as_str()).map_err(bad)?);
    }
    let sent = a.near.relay_wallet_msg(req).await.map_err(bad)?;
    let out = sent.status(&a.near).wait_until::<Final>().await.map_err(bad)?;
    let s = summarize(&a, &out);
    // The owner approved a pending request: hand the MPC signature to the
    // agent, which checks it against its own transaction before broadcasting.
    if let (Some(id), false) = (b.pending_id, s["mpc_signature"].is_null()) {
        let mut p = a.pending.lock().unwrap();
        if let Some(item) = p.iter_mut().find(|i| i["id"] == id && i["wallet"] == b.msg.signer_id.as_str()) {
            item["status"] = "approved".into();
            item["mpc_signature"] = s["mpc_signature"].clone();
            item["near_tx"] = s["tx_hash"].clone();
        }
    }
    Ok(Json(s))
}

#[derive(Deserialize)]
struct FundBody {
    public_key: String,
    wallet: String,
}

/// Testnet only: gives a new Marvii wallet 0.1 NEAR once, so it can pay
/// the extension's grant deposit.
async fn fund(State(a): State<Shared>, headers: HeaderMap, Json(b): Json<FundBody>) -> Reply {
    our_wallet(&a, &b.public_key, &b.wallet).map_err(bad)?;
    // Already holds NEAR (funded before, or by its owner): nothing to give.
    // Checked on-chain, so a relayer restart doesn't reopen it.
    if near_balance(&a, &b.wallet).await.map_err(bad)? >= FUND.as_yoctonear() / 2 {
        return Err(bad("already funded"));
    }
    let reserve = NearToken::from_near(a.limits.fund_reserve_near as u128).as_yoctonear();
    if near_balance(&a, &a.payer).await.map_err(bad)? < reserve + FUND.as_yoctonear() {
        return Err(bad("the relayer is low on NEAR; new-wallet NEAR is paused"));
    }
    let ip = client_ip(&headers);
    a.limits.take_fund(&ip).map_err(bad)?;
    match a.near.transfer(b.wallet.as_str(), FUND).wait_until::<Final>().await {
        Ok(out) => Ok(Json(summarize(&a, &out))),
        Err(e) => {
            a.limits.undo_fund(&ip);
            Err(bad(e))
        }
    }
}

/// The caller's address as the host's proxy saw it (Railway sets
/// X-Forwarded-For; its first entry is the client).
fn client_ip(headers: &HeaderMap) -> String {
    headers
        .get("x-forwarded-for")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.split(',').next())
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| "direct".into())
}

/// An account's NEAR balance in yoctoNEAR; 0 if it doesn't exist yet.
async fn near_balance(a: &App, account: &str) -> Result<u128, String> {
    let id: near_kit::AccountId = account.parse().map_err(|_| "bad account id".to_string())?;
    match a.near.rpc().view_account(&id, BlockReference::Finality(Finality::Final)).await {
        Ok(acc) => Ok(acc.amount.as_yoctonear()),
        Err(RpcError::AccountNotFound { .. }) => Ok(0),
        Err(e) => Err(e.to_string()),
    }
}

/// Checks an agent's message before paying gas for it: a live session, its
/// signature, the next nonce and an open deadline, the same checks the
/// extension makes. Junk is refused here for free. Returns the wallet.
async fn precheck_agent(a: &App, b: &AgentBody) -> Result<String, String> {
    let m: Value = serde_json::from_str(&b.msg).map_err(|_| "bad message".to_string())?;
    if m["extension"].as_str() != Some(a.extension.as_str()) {
        return Err("message is for another extension".into());
    }
    let wallet = m["wallet"].as_str().ok_or("bad message")?.to_string();
    let key_id = m["key_id"].as_str().ok_or("bad message")?;
    let session: Option<Value> = a.near.view(a.extension.as_str(), "get_session").args(json!({ "wallet": wallet, "key_id": key_id })).await.map_err(|e| e.to_string())?;
    let session = session.ok_or("unknown session")?;
    if session["revoked"].as_bool() == Some(true) {
        return Err("session revoked".into());
    }
    let pk: [u8; 32] = session["grant"]["public_key"].as_str().and_then(|h| hex::decode(h).ok()).and_then(|v| v.try_into().ok()).ok_or("bad session key")?;
    let sig: [u8; 64] = hex::decode(&b.signature).ok().and_then(|v| v.try_into().ok()).ok_or("signature must be 64 bytes hex")?;
    let digest = sha2::Sha256::digest(b.msg.as_bytes());
    VerifyingKey::from_bytes(&pk).map_err(|_| "bad session key")?.verify(&digest, &Signature::from_bytes(&sig)).map_err(|_| "bad signature")?;
    if m["nonce"].as_u64() != session["nonce"].as_u64().map(|n| n + 1) {
        return Err("wrong nonce".into());
    }
    if m["deadline_ms"].as_u64().unwrap_or(0) < now_ms() {
        return Err("deadline passed".into());
    }
    Ok(wallet)
}

fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

#[derive(Deserialize)]
struct AgentBody {
    msg: String,
    signature: String,
}

/// Forwards an agent's signed session message to the extension. The
/// extension checks the signature and every rule; this only pays the gas.
async fn agent_execute(State(a): State<Shared>, Json(b): Json<AgentBody>) -> Reply {
    let m: Value = serde_json::from_str(&b.msg).map_err(bad)?;
    let wallet = precheck_agent(&a, &b).await.map_err(bad)?;
    a.limits.charge(&wallet).map_err(bad)?;
    let out = a
        .near
        .call(a.extension.as_str(), "execute")
        .args(json!({ "msg": b.msg, "signature": b.signature }))
        .deposit(NearToken::from_yoctonear(1))
        .gas(Gas::from_tgas(300))
        .send()
        .wait_until::<Final>()
        .await
        .map_err(bad)?;
    let mut s = summarize(&a, &out);
    let reason = refusal(&s);
    // Over the cap: keep it for the owner to approve with the passkey.
    // A top-up wraps its deposit transaction: the EVM parts below are about that.
    let inner = if m["action"]["type"] == "intents_deposit" { &m["action"]["action"] } else { &m["action"] };
    if !s["ok"].as_bool().unwrap_or(false) && m["action"]["type"] == "evm_tx" && reason.as_deref() == Some("over the daily cap") {
        let mut p = a.pending.lock().unwrap();
        let id = p.len() as u64 + 1;
        p.push(json!({
            "id": id, "wallet": m["wallet"], "key_id": m["key_id"], "tx": m["action"]["tx"],
            "reason": reason, "status": "pending", "mpc_signature": null,
        }));
        s["pending_id"] = id.into();
    }
    s["reason"] = reason.map(Value::String).unwrap_or(Value::Null);
    // For an EVM transaction, also return the hash that was signed, so the
    // agent can attach the signature and broadcast.
    if inner["type"] == "evm_tx" {
        let h: Result<String, _> = a.near.view(a.extension.as_str(), "evm_signing_hash").args(json!({ "tx": inner["tx"] })).await;
        s["evm_signing_hash"] = h.map(Value::String).unwrap_or(Value::Null);
    }
    Ok(Json(s))
}

/// The extension's panic message, if a receipt failed with one.
fn refusal(s: &Value) -> Option<String> {
    let text = s["failures"].to_string();
    let i = text.find("panicked: ")? + "panicked: ".len();
    let rest = &text[i..];
    let end = rest.find(['\\', '"']).unwrap_or(rest.len());
    Some(rest[..end].to_string())
}

#[derive(Deserialize)]
struct WalletQuery {
    wallet: String,
}

async fn pending_list(State(a): State<Shared>, Query(q): Query<WalletQuery>) -> Json<Value> {
    let p = a.pending.lock().unwrap();
    Json(Value::Array(p.iter().filter(|i| i["wallet"] == q.wallet.as_str()).cloned().collect()))
}

async fn pending_get(State(a): State<Shared>, Path(id): Path<u64>) -> Reply {
    let p = a.pending.lock().unwrap();
    p.iter().find(|i| i["id"] == id).cloned().map(Json).ok_or_else(|| bad("no such request"))
}

#[derive(Deserialize)]
struct ConnectReport {
    wallet: String,
    key_id: String,
}

/// The page reports that its owner granted an agent's key (a permission
/// link). Nothing is taken on trust: the session is read from the
/// extension, and only its own public key is recorded, so anyone may call
/// this and it can only ever say what is on-chain.
async fn connect_report(State(a): State<Shared>, Json(b): Json<ConnectReport>) -> Reply {
    let s: Option<Value> = a.near.view(a.extension.as_str(), "get_session").args(json!({ "wallet": b.wallet, "key_id": b.key_id })).await.map_err(bad)?;
    let s = s.ok_or_else(|| bad("no such session"))?;
    if s["revoked"].as_bool() == Some(true) {
        return Err(bad("that session is revoked"));
    }
    let pk = s["grant"]["public_key"].as_str().ok_or_else(|| bad("session without a key"))?.to_string();
    let entry = json!({ "wallet": b.wallet, "key_id": b.key_id, "extension": a.extension });
    let mut c = a.connects.lock().unwrap();
    c.retain(|(k, _)| k != &pk);
    c.push((pk, entry.clone()));
    // A demo store: the most recent 1,000.
    let n = c.len();
    if n > 1000 {
        c.drain(..n - 1000);
    }
    Ok(Json(entry))
}

async fn connect_get(State(a): State<Shared>, Path(public_key): Path<String>) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    let c = a.connects.lock().unwrap();
    c.iter().rev().find(|(k, _)| *k == public_key.to_lowercase()).map(|(_, v)| Json(v.clone())).ok_or((StatusCode::NOT_FOUND, Json(json!({ "error": "not approved yet" }))))
}

/// Testnet demo: no auth on reject. Rejecting only drops the request; it
/// can't move anything.
async fn pending_reject(State(a): State<Shared>, Path(id): Path<u64>) -> Reply {
    let mut p = a.pending.lock().unwrap();
    let item = p.iter_mut().find(|i| i["id"] == id && i["status"] == "pending").ok_or_else(|| bad("no such pending request"))?;
    item["status"] = "rejected".into();
    Ok(Json(item.clone()))
}

/// Forwards an agent's proposal (a new recipient or venue) to the extension,
/// which queues it behind the delay. Returns the queue id and ready time.
async fn agent_propose(State(a): State<Shared>, Json(b): Json<AgentBody>) -> Reply {
    let wallet = precheck_agent(&a, &b).await.map_err(bad)?;
    a.limits.charge(&wallet).map_err(bad)?;
    let out = a
        .near
        .call(a.extension.as_str(), "propose")
        .args(json!({ "msg": b.msg, "signature": b.signature }))
        .gas(Gas::from_tgas(50))
        .send()
        .wait_until::<Final>()
        .await
        .map_err(bad)?;
    let mut s = summarize(&a, &out);
    s["reason"] = refusal(&s).map(Value::String).unwrap_or(Value::Null);
    // From the extension's log: `queued wallet=… key_id=… id=N ready_at_ms=M`.
    let line = s["logs"].as_array().and_then(|l| l.iter().filter_map(Value::as_str).find(|l| l.starts_with("queued ")).map(str::to_string));
    if let Some(l) = line {
        for part in l.split(' ') {
            if let Some(v) = part.strip_prefix("id=") {
                s["queue_id"] = v.parse::<u64>().map(Value::from).unwrap_or(Value::Null);
            }
            if let Some(v) = part.strip_prefix("ready_at_ms=") {
                s["ready_at_ms"] = v.parse::<u64>().map(Value::from).unwrap_or(Value::Null);
            }
        }
    }
    Ok(Json(s))
}

#[derive(Deserialize)]
struct QueuedBody {
    /// The wallet the queued request belongs to.
    wallet: String,
}

/// Runs a queued request after its delay. The extension checks the delay
/// and the session again; this only pays the gas.
async fn queued_execute(State(a): State<Shared>, Path(id): Path<u64>, Json(b): Json<QueuedBody>) -> Reply {
    // Only a request that exists and is past its delay costs gas.
    let queued: Vec<(u64, Value)> = a.near.view(a.extension.as_str(), "list_queued").args(json!({ "wallet": b.wallet })).await.map_err(bad)?;
    let (_, q) = queued.iter().find(|(i, _)| *i == id).ok_or_else(|| bad("no such queued request for this wallet"))?;
    if q["ready_at_ms"].as_u64().unwrap_or(u64::MAX) > now_ms() {
        return Err(bad("still in its delay"));
    }
    a.limits.charge(&b.wallet).map_err(bad)?;
    let out = a
        .near
        .call(a.extension.as_str(), "execute_queued")
        .args(json!({ "id": id }))
        .deposit(NearToken::from_yoctonear(1))
        .gas(Gas::from_tgas(300))
        .send()
        .wait_until::<Final>()
        .await
        .map_err(bad)?;
    let mut s = summarize(&a, &out);
    s["reason"] = refusal(&s).map(Value::String).unwrap_or(Value::Null);
    Ok(Json(s))
}

/// Cardano preprod balance in lovelace. Koios answers browsers' preflight
/// but leaves the CORS header off its POST responses, so the page asks here.
/// Only testnet addresses, and only this one read.
/// Bitcoin testnet4 and Litecoin testnet go through here first: some
/// browsers can't reach the explorers directly (blockers, rate limits). The
/// page falls back to calling them itself. Only these four read-and-send
/// paths, for well-formed addresses.
fn utxo_api(chain: &str) -> Result<&'static str, (StatusCode, Json<Value>)> {
    match chain {
        "bitcoin" => Ok("https://mempool.space/testnet4/api"),
        "litecoin" => Ok("https://litecoinspace.org/testnet/api"),
        _ => Err(bad("unknown chain")),
    }
}

fn utxo_address_ok(a: &str) -> Result<(), (StatusCode, Json<Value>)> {
    if a.is_empty() || a.len() > 100 || !a.chars().all(|c| c.is_ascii_alphanumeric()) {
        return Err(bad("not an address"));
    }
    Ok(())
}

async fn utxo_get(url: String) -> Reply {
    let r = reqwest::Client::new().get(url).timeout(std::time::Duration::from_secs(10)).send().await.map_err(bad)?;
    if !r.status().is_success() {
        return Err(bad(format!("explorer returned {}", r.status())));
    }
    Ok(Json(r.json().await.map_err(bad)?))
}

async fn utxo_address(Path((chain, address)): Path<(String, String)>) -> Reply {
    utxo_address_ok(&address)?;
    utxo_get(format!("{}/address/{address}", utxo_api(&chain)?)).await
}

async fn utxo_coins(Path((chain, address)): Path<(String, String)>) -> Reply {
    utxo_address_ok(&address)?;
    utxo_get(format!("{}/address/{address}/utxo", utxo_api(&chain)?)).await
}

async fn utxo_fees(Path(chain): Path<String>) -> Reply {
    utxo_get(format!("{}/v1/fees/recommended", utxo_api(&chain)?)).await
}

/// Broadcasts a signed transaction (hex). The explorer checks it; the
/// relayer only passes it on.
async fn utxo_broadcast(Path(chain): Path<String>, body: String) -> Reply {
    let raw = body.trim();
    if raw.is_empty() || raw.len() > 200_000 || !raw.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err(bad("not a raw transaction"));
    }
    let r = reqwest::Client::new()
        .post(format!("{}/tx", utxo_api(&chain)?))
        .body(raw.to_string())
        .timeout(std::time::Duration::from_secs(15))
        .send()
        .await
        .map_err(bad)?;
    let ok = r.status().is_success();
    let text = r.text().await.map_err(bad)?.trim().to_string();
    if !ok {
        return Err(bad(text));
    }
    Ok(Json(json!({ "txid": text })))
}

async fn cardano_balance(Path(address): Path<String>) -> Reply {
    if !address.starts_with("addr_test1") || address.len() > 120 || !address.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') {
        return Err(bad("not a Cardano testnet address"));
    }
    let r: Value = reqwest::Client::new()
        .post("https://preprod.koios.rest/api/v1/address_info")
        .json(&json!({ "_addresses": [address] }))
        .timeout(std::time::Duration::from_secs(8))
        .send()
        .await
        .map_err(bad)?
        .json()
        .await
        .map_err(bad)?;
    let lovelace = r.get(0).and_then(|a| a["balance"].as_str()).unwrap_or("0").to_string();
    Ok(Json(json!({ "lovelace": lovelace })))
}
