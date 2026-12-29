//! Testnet tool for the Marvii NEAR wallet (hackathon).
//!
//!   devtool publish-wallet <wallet.wasm>         deploy the wallet code as an immutable global contract (the first wallets)
//!   devtool publish-deployer <gd.wasm> <wallet.wasm>  our Global Deployer instance holding the wallet code (upgradable)
//!   devtool upgrade-wallet <wallet.wasm>         the owner approves new wallet code on the instance, then deploys it
//!   devtool wallet-code                          the instance's owner, current and approved code hashes
//!   devtool timelock-create <timelock.wasm> <account> <proposer> <guardian,...> <delay_ms>  a keyless time-lock account
//!   devtool upgrade-queue <wallet.wasm>          the proposer queues new wallet code on the time-lock (MARVII_TIMELOCK)
//!   devtool upgrade-execute <id> <wallet.wasm>   after the delay: run the approval, then deploy the code
//!   devtool timelock-e2e <gd.wasm> <v1.wasm> <v2.wasm> <timelock.wasm>  sandbox only: upgrades through the time-lock
//!   devtool upgrade-e2e <gd.wasm> <v1.wasm> <v2.wasm>  sandbox only: a wallet keeps its state across an upgrade
//!   devtool keys-e2e <gd.wasm> <v1.wasm> <marvii-v2.wasm>  sandbox only: upgrade to wallet v2, add a passkey, remove the first
//!   devtool deploy-extension <extension.wasm>    create the extension's account, deploy and initialize it
//!   devtool e2e                                  passkey wallet + agent session + Chain Signatures request
//!   devtool outlayer-upload <module.wasm>        publish the agent's OutLayer module on FastFS
//!   devtool outlayer-run <module.wasm> '<input>'  run it in OutLayer's TEE, from the `tee-operator` account
//!
//! Keys live in $MARVII_NEAR_KEYS (a directory outside the repo) and are
//! never printed. Testnet only.

use anyhow::{Context, Result, anyhow, bail};
use defuse_crypto::p256::p256::ecdsa::SigningKey as P256Key;
use defuse_wallet::{NearPromise, NearToken, Gas, actions::FunctionCall, GlobalContractId};
use defuse_wallet_sdk::{Wallet, WalletBuilder, mpc::kdf::{DeriveExt, crypto::secp256k1::{Secp256k1, Secp256k1UncompressedPublicKey}}};
use defuse_wallet_webauthn::{WalletWebauthn, mock::MockWalletWebauthnSigner, p256::P256, webauthn::IgnoreUserVerification};
use ed25519_dalek::{Signer as _, SigningKey};
use near_kit::{Near, rpc::ExecutionStatus, transaction::Final, protocol::PublishMode};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{fs, path::PathBuf};

/// Defaults are NEAR testnet; set MARVII_NEAR_RPC, MARVII_NEAR_CHAIN and
/// MARVII_NEAR_SIGNER to rehearse on a local sandbox first.
fn env_or(k: &str, d: &str) -> String { std::env::var(k).unwrap_or_else(|_| d.to_string()) }
fn rpc() -> String { env_or("MARVII_NEAR_RPC", "https://rpc.testnet.fastnear.com") }
fn chain() -> String { env_or("MARVII_NEAR_CHAIN", "testnet") }
fn signer() -> String { env_or("MARVII_NEAR_SIGNER", "v1.signer-prod.testnet") }
/// On a local sandbox there is no MPC network: stop once the sign request
/// reaches the signer's account.
/// How long requests to new recipients or venues wait (default 10 minutes
/// for the testnet demo; 24–48 hours in real use).
fn queue_delay_ms() -> u64 { env_or("MARVII_QUEUE_DELAY_MS", "600000").parse().expect("MARVII_QUEUE_DELAY_MS") }
fn sandbox() -> bool { std::env::var("MARVII_NEAR_SANDBOX").is_ok() }
const CHAIN_ID: u64 = 84532; // Base Sepolia: only signed here, never broadcast

fn keys_dir() -> Result<PathBuf> {
    Ok(PathBuf::from(std::env::var("MARVII_NEAR_KEYS").context("set MARVII_NEAR_KEYS")?))
}

struct Key { account_id: String, seed: [u8; 32] }

impl Key {
    fn load(name: &str) -> Result<Key> {
        let v: Value = serde_json::from_slice(&fs::read(keys_dir()?.join(format!("{name}.json")))?)?;
        let seed = hex::decode(v["seed_hex"].as_str().unwrap())?.try_into().map_err(|_| anyhow!("seed"))?;
        Ok(Key { account_id: v["account_id"].as_str().unwrap().to_string(), seed })
    }
    fn create(name: &str) -> Result<Key> {
        let path = keys_dir()?.join(format!("{name}.json"));
        if path.exists() {
            return Key::load(name);
        }
        let seed: [u8; 32] = rand_bytes();
        let pk = SigningKey::from_bytes(&seed).verifying_key().to_bytes();
        let account_id = hex::encode(pk);
        fs::write(&path, json!({ "account_id": account_id, "seed_hex": hex::encode(seed), "public_key_hex": hex::encode(pk) }).to_string())?;
        Ok(Key { account_id, seed })
    }
    fn secret(&self) -> String {
        let sk = SigningKey::from_bytes(&self.seed);
        let mut b = self.seed.to_vec();
        b.extend(sk.verifying_key().to_bytes());
        format!("ed25519:{}", bs58::encode(b).into_string())
    }
    fn near(&self) -> Result<Near> {
        Ok(Near::custom(rpc(), chain()).credentials(self.secret(), self.account_id.as_str())?.build())
    }
}

fn rand_bytes<const N: usize>() -> [u8; N] {
    let mut b = [0u8; N];
    getrandom::fill(&mut b).expect("random");
    b
}

fn code_hash(wasm: &[u8]) -> [u8; 32] {
    Sha256::digest(wasm).into()
}

#[tokio::main]
async fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("publish-wallet") => publish_wallet(&args[2]).await,
        Some("publish-deployer") => publish_deployer(args.get(2).context("global deployer wasm")?, args.get(3).context("wallet wasm")?).await.map(|_| ()),
        Some("upgrade-wallet") => upgrade_wallet(args.get(2).context("new wallet wasm")?).await,
        Some("wallet-code") => wallet_code_status().await,
        Some("timelock-create") => timelock_create(
            args.get(2).context("time-lock wasm")?,
            args.get(3).context("account")?,
            args.get(4).context("proposer")?,
            args.get(5).context("guardians (comma-separated, or -)")?,
            args.get(6).context("delay in ms")?.parse()?,
        )
        .await
        .map(|_| ()),
        Some("upgrade-queue") => upgrade_queue(args.get(2).context("wallet wasm")?).await.map(|_| ()),
        Some("upgrade-execute") => upgrade_execute(args.get(2).context("queued id")?.parse()?, args.get(3).context("wallet wasm")?).await,
        Some("timelock-e2e") => timelock_e2e(args.get(2).context("gd wasm")?, args.get(3).context("v1 wasm")?, args.get(4).context("v2 wasm")?, args.get(5).context("time-lock wasm")?).await,
        Some("keys-e2e") => keys_e2e(args.get(2).context("global deployer wasm")?, args.get(3).context("wallet v1 wasm")?, args.get(4).context("Marvii wallet v2 wasm")?).await,
        Some("upgrade-e2e") => upgrade_e2e(args.get(2).context("global deployer wasm")?, args.get(3).context("wallet v1 wasm")?, args.get(4).context("wallet v2 wasm")?).await,
        Some("rotate-key") => rotate_key(&args[2]).await,
        Some("deploy-extension") => deploy_extension(&args[2]).await,
        Some("upgrade-extension") => upgrade_extension(&args[2]).await,
        Some("deploy-names") => deploy_names(args.get(2).context("forwarder wasm")?, args.get(3).context("registry wasm")?, args.get(4).context("parent account")?, args.get(5).context("NEAR to fund it with")?).await,
        Some("demo-name") => {
            NAME.set(args.get(2).context("name")?.clone()).ok();
            demo(None, None, false, None).await
        }
        Some("e2e") => e2e().await,
        Some("outlayer-upload") => outlayer_upload(args.get(2).context("module wasm")?).await,
        Some("outlayer-run") => outlayer_run(args.get(2).context("module wasm")?, args.get(3).context("input JSON")?).await.map(|v| println!("{v}")),
        Some("lock") => lock(args.get(2).context("key file name, e.g. extension-v6")?).await,
        Some("reclaim") => reclaim(args.get(2).context("key file name, e.g. extension-a0d73493")?).await,
        Some("fund") => fund(args.get(2).context("account")?, args.get(3).context("NEAR amount")?).await,
        Some("demo-wallet") => demo_wallet(None, None, false).await,
        Some("demo-sign-solana") => {
            SOL_SEND.set((args.get(2).context("to")?.clone(), args.get(3).context("lamports")?.clone(), args.get(4).is_some_and(|a| a == "--broadcast"))).ok();
            demo(None, None, false, None).await
        }
        Some("demo-sign-bitcoin") => {
            BTC_DRY.set(()).ok();
            demo(None, None, false, None).await
        }
        Some("demo-cancel") => demo(None, None, false, Some(args.get(2).context("queued id")?.parse()?)).await,
        Some("demo-upgrade") => demo_wallet(None, None, true).await,
        Some("demo-grant") => demo_wallet(Some(args.get(2).context("agent public key hex")?.clone()), None, false).await,
        Some("demo-approve") => demo_wallet(None, Some(args.get(2).context("pending request id")?.parse()?), false).await,
        _ => bail!("usage: devtool fund <account> <near> | publish-wallet <wasm> | deploy-extension <wasm> | e2e | demo-wallet | demo-upgrade | demo-cancel <queued id> | demo-grant <agent pubkey hex> | demo-approve <pending id>"),
    }
}

/// Replaces an account's full-access key with a fresh one in a single
/// transaction (add the new key, delete the old), then rewrites its key
/// file. The account ID stays the same. Never prints either key.
async fn rotate_key(name: &str) -> Result<()> {
    let old = Key::load(name)?;
    let seed: [u8; 32] = rand_bytes();
    let new_pk = SigningKey::from_bytes(&seed).verifying_key().to_bytes();
    let old_pk = SigningKey::from_bytes(&old.seed).verifying_key().to_bytes();
    let out = old
        .near()?
        .transaction(old.account_id.as_str())
        .add_full_access_key(near_kit::signer::PublicKey::ed25519_from_bytes(new_pk)?)
        .delete_key(near_kit::signer::PublicKey::ed25519_from_bytes(old_pk)?)
        .wait_until::<Final>()
        .await?;
    if !out.is_success() {
        bail!("rotation failed: {:?}", out.failure_message());
    }
    let path = keys_dir()?.join(format!("{name}.json"));
    fs::write(&path, json!({ "account_id": old.account_id, "seed_hex": hex::encode(seed), "public_key_hex": hex::encode(new_pk) }).to_string())?;
    println!("rotated the key of {}, tx {}", old.account_id, out.transaction_hash());
    Ok(())
}

/// Names: publishes the forwarder as an immutable global contract (by code
/// hash), creates the parent account (through the `testnet` registrar on
/// testnet, or with MARVII_NAMES_CREATOR_KEY's account on a sandbox), funds
/// it, and deploys the registry there. The parent's key goes to names.json.
async fn deploy_names(forwarder: &str, registry: &str, parent: &str, fund_near: &str) -> Result<()> {
    let deployer = Key::load("deployer")?;
    let near = deployer.near()?;
    let fwd = fs::read(forwarder)?;
    let hash = code_hash(&fwd);
    let hash_file = keys_dir()?.join("names_forwarder_hash.txt");
    if fs::read_to_string(&hash_file).ok().as_deref().map(str::trim) != Some(hex::encode(hash).as_str()) {
        let out = near.publish(fwd, PublishMode::Immutable).wait_until::<Final>().await?;
        if !out.is_success() {
            bail!("forwarder publish failed: {:?}", out.failure_message());
        }
        fs::write(&hash_file, hex::encode(hash))?;
        println!("forwarder published, hash {} (base58 {}), tx {}", hex::encode(hash), bs58::encode(hash).into_string(), out.transaction_hash());
    }
    let seed: [u8; 32] = rand_bytes();
    let pk = SigningKey::from_bytes(&seed).verifying_key().to_bytes();
    let pk_str = format!("ed25519:{}", bs58::encode(pk).into_string());
    let fund = NearToken::from_millinear((fund_near.parse::<f64>()? * 1000.0) as u128);
    let names_file = keys_dir()?.join("names.json");
    if names_file.exists() {
        bail!("names.json already exists; refusing to replace the parent's key");
    }
    fs::write(&names_file, json!({ "account_id": parent, "seed_hex": hex::encode(seed), "public_key_hex": hex::encode(pk) }).to_string())?;
    let out = if let Ok(creator_file) = std::env::var("MARVII_NAMES_CREATOR_KEY") {
        // Sandbox: the parent is a sub-account of an account we hold a key for.
        let c: Value = serde_json::from_slice(&fs::read(creator_file)?)?;
        let cn = Near::custom(rpc(), chain()).credentials(c["secret_key"].as_str().context("secret_key")?, c["account_id"].as_str().context("account_id")?)?.build();
        cn.transaction(parent).create_account().transfer(fund).add_full_access_key(pk_str.parse()?).send().wait_until::<Final>().await?
    } else {
        // Testnet: top-level `.testnet` names come from the `testnet` registrar.
        near.call("testnet", "create_account")
            .args(json!({ "new_account_id": parent, "new_public_key": pk_str }))
            .deposit(fund)
            .gas(Gas::from_tgas(100))
            .send()
            .wait_until::<Final>()
            .await?
    };
    if !out.is_success() {
        bail!("creating {parent} failed: {:?}", out.failure_message());
    }
    println!("{parent} created, tx {}", out.transaction_hash());
    let names = Key::load("names")?;
    let out = names
        .near()?
        .transaction(parent)
        .deploy(fs::read(registry)?)
        .call("new")
        .args(json!({ "forwarder_code_hash": bs58::encode(hash).into_string() }))
        .gas(Gas::from_tgas(30))
        .send()
        .wait_until::<Final>()
        .await?;
    if !out.is_success() {
        bail!("registry deploy failed: {:?}", out.failure_message());
    }
    println!("registry deployed at {parent}, tx {}", out.transaction_hash());
    Ok(())
}

/// Sends testnet NEAR from the deployer, e.g. to a hosted relayer's account.
async fn fund(account: &str, near: &str) -> Result<()> {
    let amount = NearToken::from_millinear((near.parse::<f64>()? * 1000.0) as u128);
    let out = Key::load("deployer")?.near()?.transfer(account, amount).wait_until::<Final>().await?;
    if !out.is_success() {
        bail!("transfer failed: {:?}", out.failure_message());
    }
    println!("sent {near} NEAR to {account}, tx {}", out.transaction_hash());
    Ok(())
}

/// OutLayer's contract and FastFS host on testnet.
fn outlayer() -> String { env_or("MARVII_OUTLAYER", "outlayer.testnet") }
fn fastfs() -> String { env_or("MARVII_FASTFS", "https://test.fastfs.io") }

/// The account that runs the OutLayer module. Its key is derived from this
/// account and the build, so it stays the same account; it holds only NEAR
/// for runs. Created and funded from the deployer on first use.
async fn tee_operator() -> Result<Key> {
    let k = Key::create("tee-operator")?;
    let r: Value = reqwest::Client::new()
        .post(rpc())
        .json(&json!({ "jsonrpc": "2.0", "id": 1, "method": "query", "params": { "request_type": "view_account", "finality": "final", "account_id": k.account_id } }))
        .send().await?.json().await?;
    if r.get("result").is_none() {
        fund(&k.account_id, "1").await?;
    }
    Ok(k)
}

fn module_url(operator: &str, hash: &str) -> String {
    format!("{}/{operator}/{}/{hash}.wasm", fastfs(), outlayer())
}

/// Publishes the module on FastFS: one transaction whose arguments are the
/// file (Borsh `FastfsData::Simple`). It runs out of gas on purpose; FastFS
/// indexes the arguments, not the outcome.
async fn outlayer_upload(path: &str) -> Result<()> {
    let wasm = fs::read(path)?;
    if wasm.len() > 1 << 20 {
        bail!("modules over 1 MB need chunked upload");
    }
    let hash = hex::encode(code_hash(&wasm));
    let op = tee_operator().await?;
    let le = |n: usize| (n as u32).to_le_bytes();
    let rel = format!("{hash}.wasm");
    let mime = "application/wasm";
    let mut payload = vec![0u8];
    payload.extend(le(rel.len()));
    payload.extend(rel.as_bytes());
    payload.push(1);
    payload.extend(le(mime.len()));
    payload.extend(mime.as_bytes());
    payload.extend(le(wasm.len()));
    payload.extend(&wasm);
    let out = op.near()?.call(&outlayer(), "__fastdata_fastfs").args_raw(payload).gas(Gas::from_ggas(1)).send().wait_until::<Final>().await?;
    println!("uploaded {} bytes, sha256 {hash}, tx {}", wasm.len(), out.transaction_hash());
    println!("url {}", module_url(&op.account_id, &hash));
    Ok(())
}

/// Runs the module once in OutLayer's TEE through `request_execution` and
/// returns its JSON output. The result arrives when a worker resumes the
/// yield, so this polls the transaction until it is final.
async fn outlayer_run(path: &str, input: &str) -> Result<Value> {
    let wasm = fs::read(path)?;
    let hash = hex::encode(code_hash(&wasm));
    serde_json::from_str::<Value>(input).context("input must be JSON")?;
    let op = tee_operator().await?;
    let limits = json!({ "max_instructions": 1_000_000_000u64, "max_memory_mb": 64, "max_execution_seconds": 20 });
    let near = op.near()?;
    let cost: String = near.view(&outlayer(), "estimate_execution_cost").args(json!({ "resource_limits": limits, "input_len": input.len() })).await?;
    // Plus 0.02 NEAR held for the run's output (refunded); without it the run ends output_storage_unpaid.
    let deposit = NearToken::from_yoctonear(cost.parse::<u128>()? + 20_000_000_000_000_000_000_000);
    let sent = near
        .call(&outlayer(), "request_execution")
        .args(json!({
            "source": { "WasmUrl": { "url": module_url(&op.account_id, &hash), "hash": hash, "build_target": "wasm32-wasip2" } },
            "resource_limits": limits,
            "input_data": input,
            "response_format": "Json",
        }))
        .deposit(deposit)
        .gas(Gas::from_tgas(150))
        .send()
        .wait_until::<near_kit::transaction::Included>()
        .await?;
    let tx = sent.transaction_hash.to_string();
    eprintln!("requested execution, tx {tx}");
    for _ in 0..60 {
        tokio::time::sleep(std::time::Duration::from_secs(3)).await;
        let r: Value = reqwest::Client::new()
            .post(rpc())
            .json(&json!({ "jsonrpc": "2.0", "id": 1, "method": "tx", "params": { "tx_hash": tx, "sender_account_id": op.account_id, "wait_until": "FINAL" } }))
            .send().await?.json().await?;
        let status = &r["result"]["status"];
        if let Some(v) = status.get("SuccessValue").and_then(Value::as_str) {
            let bytes = base64_decode(v)?;
            let out: Value = serde_json::from_slice(&bytes).context("output")?;
            if out.is_null() {
                let logs: Vec<String> = r["result"]["receipts_outcome"].as_array().into_iter().flatten()
                    .flat_map(|o| o["outcome"]["logs"].as_array().cloned().unwrap_or_default()).filter_map(|l| l.as_str().map(String::from)).collect();
                bail!("the run produced nothing; tx {tx}; logs: {}", logs.join(" | "));
            }
            return Ok(json!({ "near_tx": tx, "wasm_sha256": hash, "operator": op.account_id, "output": out }));
        }
        if let Some(f) = status.get("Failure") {
            bail!("request failed: {f}; tx {tx}");
        }
    }
    bail!("no result after 3 minutes; tx {tx}")
}

fn base64_decode(s: &str) -> Result<Vec<u8>> {
    const A: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = vec![];
    let (mut buf, mut bits) = (0u32, 0);
    for c in s.bytes().filter(|c| *c != b'=') {
        let v = A.iter().position(|x| *x == c).context("base64")? as u32;
        buf = buf << 6 | v;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((buf >> bits) as u8);
            buf &= (1 << bits) - 1;
        }
    }
    Ok(out)
}

async fn publish_wallet(path: &str) -> Result<()> {
    let wasm = fs::read(path)?;
    let hash = code_hash(&wasm);
    let deployer = Key::load("deployer")?;
    let out = deployer.near()?.publish(wasm, PublishMode::Immutable).wait_until::<Final>().await?;
    if !out.is_success() {
        bail!("publish failed: {:?}", out.failure_message());
    }
    fs::write(keys_dir()?.join("wallet_code_hash.txt"), hex::encode(hash))?;
    println!("wallet code published, hash {} (base58 {}), tx {}", hex::encode(hash), bs58::encode(hash).into_string(), out.transaction_hash());
    Ok(())
}

/// The wallet code new wallets use: our deployer instance (`wallet_code.txt`)
/// once `publish-deployer` has run, else the fixed code hash.
fn wallet_code() -> Result<String> {
    let dir = keys_dir()?;
    for f in ["wallet_code.txt", "wallet_code_hash.txt"] {
        if let Ok(s) = fs::read_to_string(dir.join(f)) {
            if !s.trim().is_empty() {
                return Ok(s.trim().to_string());
            }
        }
    }
    bail!("publish the wallet code first (publish-deployer or publish-wallet)")
}

fn code_id(code: &str) -> Result<GlobalContractId> {
    marvii_near_core::code_id(code).map_err(|e| anyhow!(e))
}

/// Our deployer instance's account (`wallet_code.txt`).
fn deployer_instance() -> Result<String> {
    let s = fs::read_to_string(keys_dir()?.join("wallet_code.txt")).context("no wallet_code.txt: run publish-deployer first")?;
    Ok(s.trim().to_string())
}

/// How much NEAR to attach to `gd_deploy` (unused NEAR is refunded):
/// publishing global code burns NEAR per byte.
fn gd_deposit() -> NearToken {
    NearToken::from_near(env_or("MARVII_GD_DEPOSIT_NEAR", "50").parse().expect("MARVII_GD_DEPOSIT_NEAR"))
}

/// Our Global Deployer instance, holding the wallet code (near/NEXT.md task 1):
/// 1. near/intents' Global Deployer code, published by hash (immutable).
///    near/intents publishes v0.2.0 on testnet and mainnet itself; set
///    MARVII_GD_PUBLISHED=1 to skip this when our build's hash matches theirs.
/// 2. A deterministic account running it, with `owner_id` (the deployer
///    account, or MARVII_WALLET_CODE_OWNER, e.g. a time-lock), index 1 and
///    the wallet's hash pre-approved. Its account ID is the permanent name of
///    "Marvii wallet code": wallets point at it, not at a hash.
/// 3. `gd_deploy(<wallet wasm>)` on it (anyone may call it; the code must
///    match the approved hash).
async fn publish_deployer(gd_path: &str, wallet_path: &str) -> Result<String> {
    publish_deployer_at(gd_path, wallet_path, 1).await
}

/// `index` picks the instance (its address); 1 is ours. The sandbox test
/// uses a fresh one each run.
async fn publish_deployer_at(gd_path: &str, wallet_path: &str, index: u32) -> Result<String> {
    use defuse_global_deployer::{AsWrap, State as GdState, client::GlobalDeployerContract};
    use near_kit::protocol::{GlobalContractId as KitCode, StateInit, StateInitV1};
    let gd = fs::read(gd_path)?;
    let wallet = fs::read(wallet_path)?;
    let (gd_hash, wallet_hash) = (code_hash(&gd), code_hash(&wallet));
    let deployer = Key::load("deployer")?;
    let near = deployer.near()?;
    if std::env::var("MARVII_GD_PUBLISHED").is_err() {
        let out = near.publish(gd, PublishMode::Immutable).wait_until::<Final>().await?;
        if !out.is_success() {
            bail!("publishing the Global Deployer failed: {:?}", out.failure_message());
        }
        println!("Global Deployer code published, hash {} (base58 {})", hex::encode(gd_hash), bs58::encode(gd_hash).into_string());
    }
    let owner = env_or("MARVII_WALLET_CODE_OWNER", &deployer.account_id);
    let state = GdState::owner(owner.parse::<near_kit::AccountId>()?).with_index(index).pre_approve(wallet_hash);
    let si = StateInit::V1(StateInitV1 { code: KitCode::CodeHash(gd_hash.into()), data: state.as_storage() });
    let instance = si.derive_account_id();
    let out = near.state_init(si, NearToken::ZERO).send().wait_until::<Final>().await?;
    if !out.is_success() {
        bail!("creating the instance failed: {:?}", out.failure_message());
    }
    let out = near
        .transaction(instance.as_str())
        .add_action(GlobalDeployerContract::gd_deploy(AsWrap::new(wallet)).deposit(gd_deposit()).gas(Gas::from_tgas(290)))
        .wait_until::<Final>()
        .await?;
    if !out.is_success() {
        bail!("gd_deploy failed: {:?}", out.failure_message());
    }
    fs::write(keys_dir()?.join("wallet_code.txt"), instance.as_str())?;
    println!("wallet code {} on instance {instance} (owner {owner}), tx {}", hex::encode(wallet_hash), out.transaction_hash());
    Ok(instance.to_string())
}

/// Creates `account` (a sub-account of the deployer's) holding the
/// time-lock, in one transaction that adds no access key: nobody can ever
/// sign for it, so its code and state change only through its own methods.
/// It gets 2 NEAR: about 0.7 for its code's storage, the rest for its queue
/// and the 1 yoctoNEAR each deployer call needs.
async fn timelock_create(wasm: &str, account: &str, proposer: &str, guardians: &str, delay_ms: u64) -> Result<String> {
    let near = Key::load("deployer")?.near()?;
    let instance = deployer_instance()?;
    let guardians: Vec<&str> = if guardians == "-" { vec![] } else { guardians.split(',').collect() };
    let out = near
        .transaction(account)
        .create_account()
        .transfer(NearToken::from_near(2))
        .deploy(fs::read(wasm)?)
        .call("new")
        .args(json!({ "deployer": instance, "proposer": proposer, "guardians": guardians, "delay_ms": delay_ms }))
        .gas(Gas::from_tgas(30))
        .send()
        .wait_until::<Final>()
        .await?;
    if !out.is_success() {
        bail!("creating the time-lock failed: {:?}", out.failure_message());
    }
    let keys = near.rpc().view_access_key_list(&account.parse()?, near_kit::rpc::BlockReference::Finality(near_kit::rpc::Finality::Final)).await?;
    if !keys.keys.is_empty() {
        bail!("{account} has access keys: it must have none");
    }
    println!("time-lock {account} for {instance} (proposer {proposer}, {} guardians, delay {delay_ms} ms), no access keys, tx {}", guardians.len(), out.transaction_hash());
    println!("next: the instance's owner calls gd_transfer_ownership({account})");
    Ok(account.to_string())
}

fn timelock() -> Result<String> {
    std::env::var("MARVII_TIMELOCK").context("MARVII_TIMELOCK: the time-lock's account")
}

/// The proposer (the deployer key here; a multisig before mainnet) queues
/// approval of new wallet code. Returns the queued id.
async fn upgrade_queue(path: &str) -> Result<u64> {
    let new_hash = code_hash(&fs::read(path)?);
    let near = Key::load("deployer")?.near()?;
    let (_, old, _) = gd_hashes(&near, &deployer_instance()?).await?;
    let action = json!({ "type": "approve", "old_hash": old.trim_start_matches("0x"), "new_hash": hex::encode(new_hash) });
    let out = near.call(timelock()?.as_str(), "queue").args(json!({ "action": action })).deposit(NearToken::from_yoctonear(1)).gas(Gas::from_tgas(20)).send().wait_until::<Final>().await?;
    if !out.is_success() {
        bail!("queue failed: {:?}", out.failure_message());
    }
    let id: u64 = out.json()?;
    let q: Value = near.view::<Vec<Value>>(timelock()?.as_str(), "list").await?.into_iter().find(|q| q["id"] == id).context("queued")?;
    println!("queued {id}: wallet code {old} -> {}, ready at {} ms", hex::encode(new_hash), q["ready_at_ms"]);
    Ok(id)
}

/// After the delay: anyone runs the queued approval, then deploys the code.
async fn upgrade_execute(id: u64, path: &str) -> Result<()> {
    use defuse_global_deployer::{AsWrap, client::GlobalDeployerContract};
    let wasm = fs::read(path)?;
    let near = Key::load("deployer")?.near()?;
    let instance = deployer_instance()?;
    let out = near.call(timelock()?.as_str(), "execute").args(json!({ "id": id })).gas(Gas::from_tgas(60)).send().wait_until::<Final>().await?;
    let ok: bool = out.is_success() && out.json::<Option<bool>>().ok().flatten().unwrap_or(true);
    let (_, _, approved) = gd_hashes(&near, &instance).await?;
    if !ok || approved.trim_start_matches("0x") != hex::encode(code_hash(&wasm)) {
        bail!("the approval did not land: {:?}", out.failure_message());
    }
    let out = near
        .transaction(instance.as_str())
        .add_action(GlobalDeployerContract::gd_deploy(AsWrap::new(wasm)).deposit(gd_deposit()).gas(Gas::from_tgas(290)))
        .wait_until::<Final>()
        .await?;
    if !out.is_success() {
        bail!("gd_deploy failed: {:?}", out.failure_message());
    }
    println!("wallet code on {instance} is now {approved}, tx {}", out.transaction_hash());
    Ok(())
}

/// Sandbox only: our deployer instance owned by a time-lock. The old owner
/// can no longer approve; an approval waits the delay; a guardian cancels
/// one; after the delay anyone runs it and the code deploys.
async fn timelock_e2e(gd: &str, v1: &str, v2: &str, tl_wasm: &str) -> Result<()> {
    use defuse_global_deployer::{AsWrap, client::{GdApproveArgs, GlobalDeployerContract}};
    if !sandbox() {
        bail!("timelock-e2e changes the wallet code: run it on a local sandbox (MARVII_NEAR_SANDBOX=1)");
    }
    let check = |c: bool, what: &str| -> Result<()> {
        println!("  {} {what}", if c { "ok  " } else { "FAIL" });
        if c { Ok(()) } else { bail!("{what}") }
    };
    let instance = publish_deployer_at(gd, v1, u32::from_be_bytes(rand_bytes::<4>()) | 0x8000_0000).await?;
    let deployer = Key::load("deployer")?;
    let near = deployer.near()?;
    let tl = format!("tl{}.{}", hex::encode(rand_bytes::<4>()), deployer.account_id);
    // The deployer key proposes; guardian.<deployer> (never created) can't act here,
    // so the proposer cancels in this test.
    timelock_create(tl_wasm, &tl, &deployer.account_id, &format!("guardian.{}", deployer.account_id), 20_000).await?;
    // SAFETY of the env var: this process is single-purpose and sets it once.
    unsafe { std::env::set_var("MARVII_TIMELOCK", &tl) };
    let cfg: Value = near.view(tl.as_str(), "config").await?;
    check(cfg["min_delay_ms"].as_u64() == Some(20_000), "a test build with a short minimum delay")?;
    let out = near.transaction(instance.as_str()).add_action(GlobalDeployerContract::gd_transfer_ownership(defuse_global_deployer::client::GdTransferOwnershipArgs { receiver_id: std::borrow::Cow::Owned(tl.parse()?) }).deposit(NearToken::from_yoctonear(1)).gas(Gas::from_tgas(10))).wait_until::<Final>().await?;
    let (owner, old, _) = gd_hashes(&near, &instance).await?;
    check(out.is_success() && owner == tl, "the instance is handed to the time-lock")?;
    let old_hash: [u8; 32] = hex::decode(old.trim_start_matches("0x"))?.try_into().map_err(|_| anyhow!("code hash"))?;
    let new_hash = code_hash(&fs::read(v2)?);
    let out = near.transaction(instance.as_str()).add_action(GlobalDeployerContract::gd_approve(GdApproveArgs { old_hash, new_hash }).deposit(NearToken::from_yoctonear(1)).gas(Gas::from_tgas(10))).wait_until::<Final>().await?;
    check(!out.is_success(), "the old owner can no longer approve code")?;
    let cancelled = upgrade_queue(v2).await?;
    let out = near.call(tl.as_str(), "cancel").args(json!({ "id": cancelled })).deposit(NearToken::from_yoctonear(1)).gas(Gas::from_tgas(10)).send().wait_until::<Final>().await?;
    check(out.is_success() && near.view::<Vec<Value>>(tl.as_str(), "list").await?.is_empty(), "a queued approval can be cancelled")?;
    let id = upgrade_queue(v2).await?;
    let out = near.call(tl.as_str(), "execute").args(json!({ "id": id })).gas(Gas::from_tgas(60)).send().wait_until::<Final>().await?;
    check(!out.is_success(), "it can't run before the delay")?;
    let out = near.transaction(instance.as_str()).add_action(GlobalDeployerContract::gd_deploy(AsWrap::new(fs::read(v2)?)).deposit(gd_deposit()).gas(Gas::from_tgas(290))).wait_until::<Final>().await?;
    check(!out.is_success(), "nor can the new code be deployed")?;
    tokio::time::sleep(std::time::Duration::from_secs(23)).await;
    upgrade_execute(id, v2).await?;
    let (owner, code, _) = gd_hashes(&near, &instance).await?;
    check(code.trim_start_matches("0x") == hex::encode(new_hash) && owner == tl, "after the delay, anyone runs it and the code deploys; the time-lock stays owner")?;
    let tl_acc = near.rpc().view_account(&tl.parse()?, near_kit::rpc::BlockReference::Finality(near_kit::rpc::Finality::Final)).await?;
    println!("  time-lock balance after: {} yoctoNEAR", tl_acc.amount.as_yoctonear());
    println!("PASS: instance {instance} upgraded through time-lock {tl}");
    Ok(())
}

async fn gd_hashes(near: &Near, instance: &str) -> Result<(String, String, String)> {
    let owner: String = near.view(instance, "gd_owner_id").await?;
    let code: String = near.view(instance, "gd_code_hash").await?;
    let approved: String = near.view(instance, "gd_approved_hash").await?;
    Ok((owner, code, approved))
}

/// The instance's owner, its current code hash, and any approved (pending)
/// hash. Anyone can check these against a reproducible build of the source.
async fn wallet_code_status() -> Result<()> {
    let instance = deployer_instance()?;
    let (owner, code, approved) = gd_hashes(&Key::load("deployer")?.near()?, &instance).await?;
    println!("instance {instance}\n  owner    {owner}\n  code     {code}\n  approved {approved}");
    Ok(())
}

/// An upgrade of every wallet on the instance: the owner approves the new
/// code's hash (naming the current one, so a stale approval fails), then
/// `gd_deploy` publishes it. Each wallet runs it on its next call, with the
/// same address, passkey key, nonces and extensions. The new code must read
/// the old code's stored state exactly: no migration runs.
/// Testnet: the deployer account is the owner and does both. Before mainnet
/// the owner is a time-lock, and the deploy waits out its delay.
async fn upgrade_wallet(path: &str) -> Result<()> {
    use defuse_global_deployer::{AsWrap, client::{GdApproveArgs, GlobalDeployerContract}};
    let wasm = fs::read(path)?;
    let new_hash = code_hash(&wasm);
    let instance = deployer_instance()?;
    let near = Key::load("deployer")?.near()?;
    let (_, old, _) = gd_hashes(&near, &instance).await?;
    let old_hash: [u8; 32] = hex::decode(old.trim_start_matches("0x"))?.try_into().map_err(|_| anyhow!("code hash"))?;
    if old_hash == new_hash {
        bail!("the instance already runs this code");
    }
    let out = near
        .transaction(instance.as_str())
        .add_action(GlobalDeployerContract::gd_approve(GdApproveArgs { old_hash, new_hash }).deposit(NearToken::from_yoctonear(1)).gas(Gas::from_tgas(10)))
        .wait_until::<Final>()
        .await?;
    if !out.is_success() {
        bail!("gd_approve failed: {:?}", out.failure_message());
    }
    let out = near
        .transaction(instance.as_str())
        .add_action(GlobalDeployerContract::gd_deploy(AsWrap::new(wasm)).deposit(gd_deposit()).gas(Gas::from_tgas(290)))
        .wait_until::<Final>()
        .await?;
    if !out.is_success() {
        bail!("gd_deploy failed: {:?}", out.failure_message());
    }
    println!("wallet code on {instance}: {} -> {}, tx {}", hex::encode(old_hash), hex::encode(new_hash), out.transaction_hash());
    Ok(())
}

/// Sandbox only (MARVII_NEAR_SANDBOX): a wallet on the instance keeps its
/// address, passkey key, nonces and extensions across an upgrade, needs no
/// NEAR to be created (zero-balance account), and runs the new code at once.
async fn upgrade_e2e(gd: &str, v1: &str, v2: &str) -> Result<()> {
    use defuse_wallet::{Request, WalletOp};
    use defuse_wallet_sdk::relayer::{WalletRelayRequest, WalletRelayer};
    if !sandbox() {
        bail!("upgrade-e2e changes the wallet code: run it on a local sandbox (MARVII_NEAR_SANDBOX=1)");
    }
    let instance = publish_deployer_at(gd, v1, u32::from_be_bytes(rand_bytes::<4>()) | 0x8000_0000).await?;
    let near = Key::load("deployer")?.near()?;
    let ext: defuse_wallet::AccountId = "ext-a.test.near".parse()?;
    let extra: defuse_wallet::AccountId = "ext-b.test.near".parse()?;
    let passkey = P256Key::from_bytes(&rand_bytes::<32>().into())?;
    let sec1 = hex::encode(passkey.verifying_key().to_sec1_point(false).as_bytes());
    let wallet: Wallet<WalletWebauthn<P256, IgnoreUserVerification>> = WalletBuilder::new()
        .extension(ext.clone())
        .build(code_id(&instance)?, MockWalletWebauthnSigner::new(passkey))
        .with_chain_id(chain())
        .with_client(near.clone())
        .with_relayer(near.clone());
    let id = wallet.account_id().to_string();
    let check = |c: bool, what: &str| -> Result<()> {
        println!("  {} {what}", if c { "ok  " } else { "FAIL" });
        if c { Ok(()) } else { bail!("{what}") }
    };
    check(marvii_near_core::wallet_account_id(&instance, &sec1, ext.as_str()).map_err(|e| anyhow!(e))? == id, "core derives the same address as the SDK")?;
    wallet.initialize().await.context("initialize")?;
    let acc = near.rpc().view_account(&id.parse()?, near_kit::rpc::BlockReference::Finality(near_kit::rpc::Finality::Final)).await?;
    check(acc.global_contract_account_id.as_ref().map(|a| a.as_str()) == Some(instance.as_str()), "the wallet runs the instance's code (by account, not hash)")?;
    check(acc.amount.is_zero(), "created with no NEAR: fits the zero-balance account limit")?;
    let meta = |near: Near, id: String| async move { near.view::<Value>(id.as_str(), "contract_source_metadata").await.map(|v| v["standards"].to_string()) };
    let before = meta(near.clone(), id.clone()).await?;
    println!("  v1 standards {before}");
    // A passkey request on v1: add a second extension.
    let (m1, p1) = wallet.sign(Request { internal: vec![WalletOp::AddExtension { account_id: extra.clone() }], external: vec![] }).await?;
    let out = near.relay_wallet_msg(WalletRelayRequest::new(m1.clone(), p1.clone())).await?.status(&near).wait_until::<Final>().await?;
    check(out.is_success(), "a passkey request on v1")?;
    let pk1: String = near.view(id.as_str(), "w_public_key").await?;
    let exts1: Value = near.view(id.as_str(), "w_extensions").await?;
    // gd_deploy is open to anyone, but only for the hash the owner approved.
    {
        use defuse_global_deployer::{AsWrap, client::GlobalDeployerContract};
        let out = near
            .transaction(instance.as_str())
            .add_action(GlobalDeployerContract::gd_deploy(AsWrap::new(fs::read(v2)?)).deposit(gd_deposit()).gas(Gas::from_tgas(290)))
            .wait_until::<Final>()
            .await?;
        check(!out.is_success() && meta(near.clone(), id.clone()).await? == before, "code the owner hasn't approved can't be deployed")?;
    }
    upgrade_wallet(v2).await?;
    let after = meta(near.clone(), id.clone()).await?;
    println!("  v2 standards {after}");
    check(after != before, "the wallet runs the new code right away")?;
    let acc2 = near.rpc().view_account(&id.parse()?, near_kit::rpc::BlockReference::Finality(near_kit::rpc::Finality::Final)).await?;
    check(acc2.global_contract_account_id == acc.global_contract_account_id, "same address and code pointer")?;
    check(near.view::<String>(id.as_str(), "w_public_key").await? == pk1, "same passkey key")?;
    check(near.view::<Value>(id.as_str(), "w_extensions").await? == exts1, "same extensions")?;
    // The nonce used on v1 is still used: replaying that request fails.
    let replay = near.relay_wallet_msg(WalletRelayRequest::new(m1, p1)).await;
    let replayed = match replay {
        Ok(s) => s.status(&near).wait_until::<Final>().await.map(|o| o.is_success()).unwrap_or(false),
        Err(_) => false,
    };
    check(!replayed, "a request signed on v1 can't be replayed on v2 (nonces kept)")?;
    let (m2, p2) = wallet.sign(Request { internal: vec![WalletOp::RemoveExtension { account_id: extra }], external: vec![] }).await?;
    let out = near.relay_wallet_msg(WalletRelayRequest::new(m2, p2)).await?.status(&near).wait_until::<Final>().await?;
    check(out.is_success(), "a new passkey request on v2")?;
    check(near.view::<Value>(id.as_str(), "w_extensions").await? == json!([ext.as_str()]), "v2 changed the state v1 wrote")?;
    println!("PASS: wallet {id} upgraded on {instance}");
    Ok(())
}

/// A WebAuthn proof over `hash`, as an authenticator makes it (DER-signs
/// sha256(authData || sha256(clientDataJSON))), naming the key if asked.
fn webauthn_proof(k: &P256Key, hash: &[u8], named: bool) -> Result<String> {
    use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
    use defuse_crypto::p256::p256::ecdsa::{Signature, signature::Signer as _};
    let cdj = format!(r#"{{"type":"webauthn.get","challenge":"{}","origin":"https://wallet.marvii.xyz","crossOrigin":false}}"#, URL_SAFE_NO_PAD.encode(hash));
    let auth = [[0x11u8; 32].as_slice(), &[0x05, 0, 0, 0, 1]].concat();
    let signed = [auth.as_slice(), Sha256::digest(cdj.as_bytes()).as_slice()].concat();
    let sig: Signature = k.sign(&signed);
    let der = hex::encode(sig.to_der().as_bytes());
    let proof = marvii_near_core::make_proof(&hex::encode(&auth), &cdj, &der).map_err(|e| anyhow!(e))?;
    if !named {
        return Ok(proof);
    }
    let mut v: Value = serde_json::from_str(&proof)?;
    v["key"] = hex::encode(k.verifying_key().to_sec1_point(true).as_bytes()).into();
    Ok(v.to_string())
}

/// Sandbox only: a wallet created on near/intents' code moves to Marvii
/// wallet v2 (`near/wallet`) through the deployer, then adds a second
/// passkey and removes the first, each after the delay v2 was built with
/// (build it with a short MARVII_KEY_DELAY_MS for this).
async fn keys_e2e(gd: &str, v1: &str, v2: &str) -> Result<()> {
    use defuse_wallet::{Request, WalletOp};
    use defuse_wallet_sdk::relayer::{WalletRelayRequest, WalletRelayer};
    if !sandbox() {
        bail!("keys-e2e changes the wallet code: run it on a local sandbox (MARVII_NEAR_SANDBOX=1)");
    }
    let instance = publish_deployer_at(gd, v1, u32::from_be_bytes(rand_bytes::<4>()) | 0x8000_0000).await?;
    let near = Key::load("deployer")?.near()?;
    let ext: defuse_wallet::AccountId = "ext-a.test.near".parse()?;
    let (a, b) = (P256Key::from_bytes(&rand_bytes::<32>().into())?, P256Key::from_bytes(&rand_bytes::<32>().into())?);
    let hex_b = hex::encode(b.verifying_key().to_sec1_point(true).as_bytes());
    let hex_a = hex::encode(a.verifying_key().to_sec1_point(true).as_bytes());
    let wallet: Wallet<WalletWebauthn<P256, IgnoreUserVerification>> = WalletBuilder::new()
        .extension(ext.clone())
        .build(code_id(&instance)?, MockWalletWebauthnSigner::new(a.clone()))
        .with_chain_id(chain())
        .with_client(near.clone())
        .with_relayer(near.clone());
    let id = wallet.account_id().to_string();
    let check = |c: bool, what: &str| -> Result<()> {
        println!("  {} {what}", if c { "ok  " } else { "FAIL" });
        if c { Ok(()) } else { bail!("{what}") }
    };
    wallet.initialize().await.context("initialize")?;
    upgrade_wallet(v2).await?;
    // A request signed by `k` (named or not), sent as the relayer would.
    let request = |k: P256Key, named: bool, op: WalletOp| {
        let (near, wallet) = (near.clone(), &wallet);
        async move {
            let (msg, _) = wallet.sign(Request { internal: vec![op], external: vec![] }).await?;
            let hash = hex::decode(marvii_near_core::request_hash(&serde_json::to_string(&msg)?).map_err(|e| anyhow!(e))?)?;
            let proof = webauthn_proof(&k, &hash, named)?;
            let ok = match near.relay_wallet_msg(WalletRelayRequest::new(msg, proof)).await {
                Ok(s) => s.status(&near).wait_until::<Final>().await.map(|o| o.is_success()).unwrap_or(false),
                Err(_) => false,
            };
            anyhow::Ok(ok)
        }
    };
    let add_ext = |n: &str| WalletOp::AddExtension { account_id: format!("{n}.test.near").parse().unwrap() };
    check(request(a.clone(), false, add_ext("x1")).await?, "after the upgrade, the first passkey signs as before (v1 proof)")?;
    let keys: Value = near.view(id.as_str(), "m_keys").await?;
    println!("  v2 key delay {} ms", keys["delay_ms"]);
    check(keys["keys"] == json!([hex_a]), "the wallet lists one passkey")?;
    // A key message, signed by `k`, sent to m_execute_keys.
    let key_msg = |k: P256Key, action: Value| {
        let (near, id) = (near.clone(), id.clone());
        async move {
            let nonce = near.view::<Value>(id.as_str(), "m_keys").await?["nonce"].clone();
            let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_millis() as u64;
            let msg = json!({ "chain_id": chain(), "signer_id": id, "nonce": nonce, "expires_at_ms": now + 600_000, "action": action });
            let hash = hex::decode(marvii_near_core::key_message_hash(&msg.to_string()).map_err(|e| anyhow!(e))?)?;
            let proof = webauthn_proof(&k, &hash, true)?;
            let out = near.call(id.as_str(), "m_execute_keys").args(json!({ "msg": msg, "proof": proof })).gas(Gas::from_tgas(50)).send().wait_until::<Final>().await?;
            anyhow::Ok(out.is_success())
        }
    };
    let apply = |pid: u64| {
        let (near, id) = (near.clone(), id.clone());
        async move {
            let out = near.call(id.as_str(), "m_apply_key_change").args(json!({ "id": pid })).gas(Gas::from_tgas(30)).send().wait_until::<Final>().await?;
            anyhow::Ok(out.is_success())
        }
    };
    let wait = |ms: u64| tokio::time::sleep(std::time::Duration::from_millis(ms + 3000));
    let delay = keys["delay_ms"].as_u64().unwrap_or(0);
    check(delay <= 60_000, "a short delay for this test (MARVII_KEY_DELAY_MS)")?;
    check(!key_msg(b.clone(), json!({ "type": "propose", "change": { "type": "add", "key": hex_b } })).await?, "a passkey not on the wallet can't propose")?;
    check(key_msg(a.clone(), json!({ "type": "propose", "change": { "type": "add", "key": hex_b } })).await?, "the first passkey proposes a second")?;
    check(!request(b.clone(), true, add_ext("x2")).await?, "the second passkey doesn't work before the delay")?;
    check(!apply(0).await?, "nor can the change be applied early")?;
    wait(delay).await;
    check(apply(0).await?, "applied after the delay")?;
    check(request(b.clone(), true, add_ext("x3")).await?, "the second passkey signs a request")?;
    check(key_msg(b.clone(), json!({ "type": "propose", "change": { "type": "remove", "key": hex_a } })).await?, "the second passkey proposes removing the first")?;
    wait(delay).await;
    check(apply(1).await?, "applied after the delay")?;
    check(!request(a.clone(), false, add_ext("x4")).await?, "the first passkey no longer works")?;
    check(request(b.clone(), true, add_ext("x5")).await?, "the second still does")?;
    check(!key_msg(b.clone(), json!({ "type": "propose", "change": { "type": "remove", "key": hex_b } })).await?, "the last passkey can't be removed")?;
    let keys: Value = near.view(id.as_str(), "m_keys").await?;
    check(keys["keys"] == json!([hex_b]) && keys["first_removed"] == json!(true), "the wallet lists only the second passkey")?;
    let exts: Value = near.view(id.as_str(), "w_extensions").await?;
    check(exts.as_array().map(Vec::len) == Some(4), "extensions from both passkeys' requests are there")?;
    let acc = near.rpc().view_account(&id.parse()?, near_kit::rpc::BlockReference::Finality(near_kit::rpc::Finality::Final)).await?;
    check(acc.amount.is_zero(), "still no NEAR needed: v2's state fits the zero-balance limit")?;
    println!("PASS: wallet {id} on {instance}: first passkey replaced by a second");
    Ok(())
}

/// Deletes an account we no longer use (an abandoned extension), sending
/// its balance back to the deployer. Never the current `extension`.
/// Deletes an extension account's only key, so its code can never change
/// and the account can never be deleted. Irreversible.
async fn lock(name: &str) -> Result<()> {
    if !name.starts_with("extension") {
        bail!("only extension accounts are locked");
    }
    let k = Key::load(name)?;
    let pk = SigningKey::from_bytes(&k.seed).verifying_key().to_bytes();
    let out = k
        .near()?
        .transaction(k.account_id.as_str())
        .delete_key(near_kit::signer::PublicKey::ed25519_from_bytes(pk)?)
        .wait_until::<Final>()
        .await?;
    println!("locked {}: {}, tx {}", k.account_id, out.is_success(), out.transaction_hash());
    if !out.is_success() {
        bail!("lock failed: {:?}", out.failure_message());
    }
    fs::rename(keys_dir()?.join(format!("{name}.json")), keys_dir()?.join(format!("locked-{name}.json")))?;
    Ok(())
}

async fn reclaim(name: &str) -> Result<()> {
    if name == "extension" || name == "deployer" {
        bail!("refusing to delete {name}");
    }
    let deployer = Key::load("deployer")?;
    let k = Key::load(name)?;
    let out = k.near()?.transaction(k.account_id.as_str()).delete_account(deployer.account_id.as_str()).send().wait_until::<Final>().await?;
    println!("deleted {} (balance to the deployer): {}, tx {}", k.account_id, out.is_success(), out.transaction_hash());
    if out.is_success() {
        fs::rename(keys_dir()?.join(format!("{name}.json")), keys_dir()?.join(format!("deleted-{name}.json")))?;
    }
    Ok(())
}

async fn deploy_extension(path: &str) -> Result<()> {
    let wasm = fs::read(path)?;
    let deployer = Key::load("deployer")?;
    // A new extension is prepared under `extension-next` and only becomes
    // `extension` once its contract is live, so a failed deploy never
    // leaves the current one replaced by an empty account.
    let ext = Key::create("extension-next")?;
    let near = deployer.near()?;
    let out = near.transfer(ext.account_id.as_str(), NearToken::from_near(4)).wait_until::<Final>().await?;
    if !out.is_success() {
        bail!("funding failed: {:?}", out.failure_message());
    }
    let en = ext.near()?;
    let out = en
        .transaction(ext.account_id.as_str())
        .deploy(wasm)
        .call("new")
        .args(json!({ "owner": deployer.account_id, "signer": signer(), "queue_delay_ms": queue_delay_ms() }))
        .gas(Gas::from_tgas(30))
        .send()
        .wait_until::<Final>()
        .await?;
    if !out.is_success() {
        bail!("deploy failed: {:?}", out.failure_message());
    }
    let dir = keys_dir()?;
    if dir.join("extension.json").exists() {
        let old = Key::load("extension")?;
        fs::rename(dir.join("extension.json"), dir.join(format!("extension-{}.json", &old.account_id[..8])))?;
    }
    fs::rename(dir.join("extension-next.json"), dir.join("extension.json"))?;
    println!("extension {} deployed, tx {}", ext.account_id, out.transaction_hash());
    Ok(())
}

/// Testnet iteration only: replaces the dev extension's code in place, for
/// changes that keep its stored state's layout (rules, not structs). Costs
/// gas instead of a new account's 4 NEAR. A live extension is never
/// changed this way: each version is a new account.
async fn upgrade_extension(path: &str) -> Result<()> {
    let wasm = fs::read(path)?;
    let ext = Key::load("extension")?;
    let out = ext.near()?.transaction(ext.account_id.as_str()).deploy(wasm).send().wait_until::<Final>().await?;
    if !out.is_success() {
        bail!("upgrade failed: {:?}", out.failure_message());
    }
    println!("extension {} code replaced, tx {}", ext.account_id, out.transaction_hash());
    Ok(())
}

/// A demo wallet whose passkey key is kept in the keys directory
/// (`demo-passkey.json`), so it can be funded on other chains and used again.
/// A software P-256 key in real WebAuthn format, like `e2e`; testnet only.
async fn demo_wallet(grant_to: Option<String>, approve: Option<u64>, upgrade: bool) -> Result<()> {
    demo(grant_to, approve, upgrade, None).await
}

/// `demo-sign-solana <to> <lamports> [--broadcast]`.
static SOL_SEND: std::sync::OnceLock<(String, String, bool)> = std::sync::OnceLock::new();
/// `demo-sign-bitcoin`: a dry run with made-up coins (never broadcast), to
/// check one passkey approval gets a valid signature for every input.
static BTC_DRY: std::sync::OnceLock<()> = std::sync::OnceLock::new();
/// `demo-name <name>`: the passkey registers a name, then a deposit to the
/// name is forwarded to the wallet.
static NAME: std::sync::OnceLock<String> = std::sync::OnceLock::new();

async fn demo(grant_to: Option<String>, approve: Option<u64>, upgrade: bool, cancel: Option<u64>) -> Result<()> {
    let deployer = Key::load("deployer")?;
    let ext = Key::load("extension")?;
    let near = deployer.near()?;
    let path = keys_dir()?.join("demo-passkey.json");
    // The wallet's address comes from its first state, which names the
    // extension it was created with; later extensions are added by the
    // passkey (demo-upgrade), so that one is kept here.
    // The same for its wallet code: a demo wallet saved before the deployer
    // instance existed is on the fixed code hash.
    let (seed, created_ext, code): ([u8; 32], String, String) = if path.exists() {
        let v: Value = serde_json::from_slice(&fs::read(&path)?)?;
        let seed = hex::decode(v["seed_hex"].as_str().unwrap())?.try_into().map_err(|_| anyhow!("seed"))?;
        let code = match v["created_with_code"].as_str() {
            Some(c) => c.to_string(),
            None => fs::read_to_string(keys_dir()?.join("wallet_code_hash.txt"))?.trim().to_string(),
        };
        (seed, v["created_with_extension"].as_str().unwrap_or(&ext.account_id).to_string(), code)
    } else {
        let s = rand_bytes::<32>();
        let code = wallet_code()?;
        fs::write(&path, json!({ "seed_hex": hex::encode(s), "created_with_extension": ext.account_id, "created_with_code": code }).to_string())?;
        (s, ext.account_id.clone(), code)
    };
    let passkey = P256Key::from_bytes(&seed.into())?;
    let passkey_sec1 = hex::encode(passkey.verifying_key().to_sec1_point(false).as_bytes());
    let wallet: Wallet<WalletWebauthn<P256, IgnoreUserVerification>> = WalletBuilder::new()
        .extension(created_ext.parse::<defuse_wallet::AccountId>()?)
        .build(code_id(&code)?, MockWalletWebauthnSigner::new(passkey))
        .with_chain_id(chain())
        .with_mpc_contract_id(signer().parse::<defuse_wallet::AccountId>()?)
        .with_client(near.clone())
        .with_relayer(near.clone());
    let wallet_id = wallet.account_id().to_string();
    wallet.initialize().await.context("initialize wallet")?;
    // The extension to remove: the one it was created with, unless it has
    // moved since (MARVII_REMOVE_EXTENSION names the one it has now).
    let remove_ext = std::env::var("MARVII_REMOVE_EXTENSION").unwrap_or_else(|_| created_ext.clone());
    if upgrade && remove_ext != ext.account_id {
        // The passkey moves the wallet to the current extension: add it, and
        // remove the one it was created with. The address doesn't change.
        use defuse_wallet::{Request, WalletOp};
        let req = Request {
            internal: vec![
                WalletOp::AddExtension { account_id: ext.account_id.parse()? },
                WalletOp::RemoveExtension { account_id: remove_ext.parse()? },
            ],
            external: vec![],
        };
        let out = wallet.sign_and_send(req).await?.status(&near).wait_until::<Final>().await?;
        println!("  passkey moved the wallet to extension {}: {} (tx {})", ext.account_id, out.is_success(), out.transaction_hash());
    }
    let bal = near.balance(wallet_id.as_str()).await?;
    if bal.total < NearToken::from_millinear(100) {
        let out = near.transfer(wallet_id.as_str(), NearToken::from_millinear(200)).wait_until::<Final>().await?;
        if !out.is_success() {
            bail!("funding wallet failed");
        }
    }
    println!("demo wallet {wallet_id}");
    if !sandbox() {
        let mpc = wallet.mpc_signer::<Secp256k1>(0).await?;
        let k = Secp256k1UncompressedPublicKey::from(mpc.derive_public_key("evm")).to_string();
        let addr = marvii_near_core::evm_address(&k).map_err(|e| anyhow!(e))?;
        println!("  EVM address (every EVM chain): {addr}");
    }
    if let Some((to, lamports, broadcast)) = SOL_SEND.get() {
        // The owner sends SOL as the page does: core builds the message, the
        // passkey approves it through the relayer, the MPC signer signs it.
        let http = reqwest::Client::new();
        let rpc = "https://api.devnet.solana.com";
        let derived: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": "solana", "predecessor": wallet_id, "domain_id": 1 })).await?;
        let from = marvii_near_core::chain_address("solana", &derived).map_err(|e| anyhow!(e))?;
        let bh: Value = http.post(rpc).json(&json!({ "jsonrpc": "2.0", "id": 1, "method": "getLatestBlockhash", "params": [{ "commitment": "finalized" }] })).send().await?.json().await?;
        let bh = bh["result"]["value"]["blockhash"].as_str().context("blockhash")?;
        let message = marvii_near_core::solana_transfer_message(&from, to, lamports, bh).map_err(|e| anyhow!(e))?;
        println!("  from {from}: {}", marvii_near_core::describe_solana_message(&message).map_err(|e| anyhow!(e))?);
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_secs() as i64 - 60;
        let m = marvii_near_core::owner_eddsa_sign_message(&chain(), &wallet_id, rand_bytes::<4>().iter().fold(0u32, |a, b| a << 8 | *b as u32), now, &signer(), "solana", &message).map_err(|e| anyhow!(e))?;
        let msg: defuse_wallet::RequestMessage = serde_json::from_str(&m)?;
        let (msg, proof) = wallet.sign(msg.request).await?;
        let relayer = env_or("RELAYER", "http://localhost:8787");
        let out: Value = http.post(format!("{relayer}/wallet/relay")).json(&json!({ "public_key": passkey_sec1, "msg": msg, "proof": proof })).send().await?.json().await?;
        println!("  passkey approved: ok={} (NEAR tx {})", out["ok"], out["tx_hash"]);
        let tx = marvii_near_core::solana_signed_tx(&message, &out["mpc_signature"].to_string(), &from).map_err(|e| anyhow!(e))?;
        println!("  ed25519 signature verifies for {from}: true");
        if *broadcast {
            let r: Value = http.post(rpc).json(&json!({ "jsonrpc": "2.0", "id": 1, "method": "sendTransaction", "params": [tx, { "encoding": "base64" }] })).send().await?.json().await?;
            println!("  broadcast: {}", r);
        }
    }
    if BTC_DRY.get().is_some() {
        let derived: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": "bitcoin", "predecessor": wallet_id, "domain_id": 0 })).await?;
        let from = marvii_near_core::chain_address("bitcoin", &derived).map_err(|e| anyhow!(e))?;
        let utxos = json!([{ "txid": "aa".repeat(32), "vout": 0, "value": 30000 }, { "txid": "bb".repeat(32), "vout": 1, "value": 20000 }]).to_string();
        let plan = marvii_near_core::bitcoin_plan(&from, "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx", "40000", &utxos, 2).map_err(|e| anyhow!(e))?;
        let hashes: Value = serde_json::from_str::<Value>(&plan)?["sighashes"].clone();
        println!("  from {from}: {}", marvii_near_core::describe_bitcoin_plan(&plan).map_err(|e| anyhow!(e))?);
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_secs() as i64 - 60;
        let m = marvii_near_core::owner_ecdsa_multi_sign_message(&chain(), &wallet_id, rand_bytes::<4>().iter().fold(0u32, |a, b| a << 8 | *b as u32), now, &signer(), "bitcoin", &hashes.to_string()).map_err(|e| anyhow!(e))?;
        let msg: defuse_wallet::RequestMessage = serde_json::from_str(&m)?;
        let (msg, proof) = wallet.sign(msg.request).await?;
        let relayer = env_or("RELAYER", "http://localhost:8787");
        let out: Value = reqwest::Client::new().post(format!("{relayer}/wallet/relay")).json(&json!({ "public_key": passkey_sec1, "msg": msg, "proof": proof })).send().await?.json().await?;
        println!("  passkey approved: ok={} (NEAR tx {}), {} signatures", out["ok"], out["tx_hash"], out["mpc_signatures"].as_array().map_or(0, Vec::len));
        let signed = marvii_near_core::bitcoin_signed_tx(&plan, &out["mpc_signatures"].to_string()).map_err(|e| anyhow!(e))?;
        println!("  every input signed by {from}'s key; txid {} (dry run, not broadcast)", serde_json::from_str::<Value>(&signed)?["txid"]);
    }
    if let Some(name) = NAME.get() {
        let registry = Key::load("names")?.account_id;
        let req = NearPromise::new(registry.parse::<defuse_wallet::AccountId>()?)
            .function_call(FunctionCall::name("register").args_json(json!({ "name": name })).gas(Gas::from_tgas(60)));
        let out = wallet.sign_and_send(req).await?.status(&near).wait_until::<Final>().await?;
        println!("  passkey registered {name}: tx {} ({:?})", out.transaction_hash(), out.failure_message());
        let full: Option<String> = near.view(registry.as_str(), "name_of").args(json!({ "wallet": wallet_id })).await?;
        let full = full.context("no name registered")?;
        let target: String = near.view(full.as_str(), "target").await?;
        println!("  {full} forwards to {target} (the wallet: {})", target == wallet_id);
        let before = near.balance(wallet_id.as_str()).await?.total;
        let out = near.transfer(full.as_str(), NearToken::from_millinear(50)).wait_until::<Final>().await?;
        println!("  deposited 0.05 NEAR to {full}: {}", out.is_success());
        let out = near.call(full.as_str(), "forward").gas(Gas::from_tgas(10)).send().wait_until::<Final>().await?;
        let after = near.balance(wallet_id.as_str()).await?.total;
        println!("  forward: {} (tx {}); wallet balance {} → {}", out.is_success(), out.transaction_hash(), before, after);
    }
    if let Some(id) = cancel {
        let req = NearPromise::new(ext.account_id.parse::<defuse_wallet::AccountId>()?)
            .function_call(FunctionCall::name("cancel_queued").args_json(json!({ "id": id })).gas(Gas::from_tgas(20)));
        let out = wallet.sign_and_send(req).await?.status(&near).wait_until::<Final>().await?;
        let ok = out.receipts_outcome.iter().any(|o| o.outcome.logs.iter().any(|l| l.starts_with("queued_cancelled")));
        println!("  passkey cancelled queued request {id}: {ok} (tx {})", out.transaction_hash());
    }
    if let Some(id) = approve {
        // The owner approves a pending agent request, as the page does: the
        // message and its hash are built by near/core from the transaction,
        // and the relayer hands the MPC signature to the agent.
        let relayer = env_or("RELAYER", "http://localhost:8787");
        let http = reqwest::Client::new();
        let item: Value = http.get(format!("{relayer}/pending/{id}")).send().await?.json().await?;
        if item["status"] != "pending" || item["wallet"] != wallet_id.as_str() {
            bail!("not a pending request for this wallet: {item}");
        }
        let tx = item["tx"].to_string();
        println!("  approving: {}", marvii_near_core::describe_evm_tx(&tx).map_err(|e| anyhow!(e))?);
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_secs() as i64 - 60;
        let m = marvii_near_core::owner_evm_sign_message(&chain(), &wallet_id, rand_bytes::<4>().iter().fold(0u32, |a, b| a << 8 | *b as u32), now, &signer(), &tx).map_err(|e| anyhow!(e))?;
        let msg: defuse_wallet::RequestMessage = serde_json::from_str(&m)?;
        let (msg, proof) = wallet.sign(msg.request).await?;
        let out: Value = http
            .post(format!("{relayer}/wallet/relay"))
            .json(&json!({ "public_key": passkey_sec1, "msg": msg, "proof": proof, "pending_id": id }))
            .send().await?.json().await?;
        println!("  passkey approved: ok={} (NEAR tx {})", out["ok"], out["tx_hash"]);
    }
    if let Some(agent_pk) = grant_to {
        // Aave V3's test USDC on Base Sepolia (bgd-labs/aave-address-book,
        // AaveV3BaseSepolia.sol): what the agent may send back to the
        // owner's listed addresses. EVM venues are the smart account's.
        let usdc = "0xba50cd2a20f6da35d788639e581bca8d0b5d4d5f";
        let now_ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_millis() as u64;
        // MARVII_GRANT_KEY_ID names the session (default aave-agent; the
        // TEE agent uses tee-agent).
        let key_id = std::env::var("MARVII_GRANT_KEY_ID").unwrap_or_else(|_| "aave-agent".into());
        let evm_self = {
            let mpc = wallet.mpc_signer::<Secp256k1>(0).await?;
            let k = Secp256k1UncompressedPublicKey::from(mpc.derive_public_key("evm")).to_string();
            marvii_near_core::evm_address(&k).map_err(|e| anyhow!(e))?.to_lowercase()
        };
        // Payments: Bitcoin testnet4 and Zcash testnet, to one address each,
        // with change back to the account. Scripts from core.
        let mut utxo = vec![];
        // Dogecoin: a second address of the deployer's (its `dogecoin` path), as the listed recipient.
        let doge_friend = {
            let k: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": "dogecoin", "predecessor": deployer.account_id, "domain_id": 0 })).await?;
            marvii_near_core::chain_address("dogecoin", &k).map_err(|e| anyhow!(e))?
        };
        for (chain, to) in [("bitcoin", "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx"), ("zcash", "tmYjAZFpvdDXTaJrq2WikAntitBNJJo9VSo"), ("dogecoin", doge_friend.as_str())] {
            let k: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": chain, "predecessor": wallet_id, "domain_id": 0 })).await?;
            let own = marvii_near_core::chain_address(chain, &k).map_err(|e| anyhow!(e))?;
            println!("  {chain}: account {own}, listed recipient {to}");
            utxo.push(json!({
                "chain": chain,
                "self_script": marvii_near_core::utxo_script(chain, &own).map_err(|e| anyhow!(e))?,
                "recipients": [marvii_near_core::utxo_script(chain, to).map_err(|e| anyhow!(e))?],
            }));
        }
        // Cardano preprod: the account's address (ed25519, path `cardano`) and
        // a second address of the deployer's as the listed recipient.
        {
            let ada = |who: &str| {
                let who = who.to_string();
                let near = near.clone();
                async move {
                    let k: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": "cardano", "predecessor": who, "domain_id": 1 })).await?;
                    anyhow::Ok(marvii_near_core::chain_address("cardano", &k).map_err(|e| anyhow!(e))?)
                }
            };
            let (own, to) = (ada(wallet_id.as_str()).await?, ada(deployer.account_id.as_str()).await?);
            println!("  cardano: account {own}, listed recipient {to}");
            utxo.push(json!({
                "chain": "cardano",
                "self_script": marvii_near_core::cardano_address_hex(&own).map_err(|e| anyhow!(e))?,
                "recipients": [marvii_near_core::cardano_address_hex(&to).map_err(|e| anyhow!(e))?],
            }));
        }
        let grant = json!({
            "key_id": key_id,
            "grant": {
                "public_key": agent_pk,
                "label": "Aave and Hyperliquid agent",
                "expires_at_ms": now_ms + 7 * 86_400_000,
                "inactivity_ms": 3 * 86_400_000u64,
                // NEAR protocols (testnet, checked on-chain): wNEAR wrap and
                // unwrap; Ref Finance (metadata() 1.9.19) swaps through pool
                // 1084 (USDT/wNEAR) only, with registration on its USDT;
                // Meta Pool and LiNEAR staking (methods from their sources:
                // Narwallets/meta-pool, linear-protocol/LiNEAR). Each pays
                // the caller, the wallet.
                "near_venues": [
                    { "receiver_id": "wrap.testnet", "method": "near_deposit" },
                    { "receiver_id": "wrap.testnet", "method": "near_withdraw" },
                    { "receiver_id": "wrap.testnet", "method": "storage_deposit" },
                    { "receiver_id": "ref-finance-101.testnet", "method": "pool:1084" },
                    { "receiver_id": "usdt.itachicara.testnet", "method": "storage_deposit" },
                    { "receiver_id": "meta-v2.pool.testnet", "method": "deposit_and_stake" },
                    { "receiver_id": "meta-v2.pool.testnet", "method": "liquid_unstake" },
                    { "receiver_id": "linear-protocol.testnet", "method": "deposit_and_stake" },
                    { "receiver_id": "linear-protocol.testnet", "method": "unstake" },
                    { "receiver_id": "linear-protocol.testnet", "method": "withdraw" },
                    // Rhea Lending (formerly Burrow) on testnet, as
                    // rhea-finance/burrow-sdk-python names it (Pyth oracle
                    // enabled): registration, collateral and repay in by
                    // ft_transfer_call, borrow and withdraw by execute_with_pyth.
                    { "receiver_id": "contract.1689937928.burrow.testnet", "method": "storage_deposit" },
                    { "receiver_id": "contract.1689937928.burrow.testnet", "method": "execute_with_pyth" },
                    { "receiver_id": "usdc.fakes.testnet", "method": "storage_deposit" },
                    // Rhea's rNEAR (lst.ref-dev.testnet, rhea-finance/rnear-sdk
                    // TESTNET_CONFIG): staking-pool methods; pays the caller.
                    { "receiver_id": "lst.ref-dev.testnet", "method": "storage_deposit" },
                    { "receiver_id": "lst.ref-dev.testnet", "method": "deposit_and_stake" },
                    { "receiver_id": "lst.ref-dev.testnet", "method": "unstake" },
                    { "receiver_id": "lst.ref-dev.testnet", "method": "withdraw_all" },
                    // Stader's NearX (v2-nearx.staderlabs.testnet; methods from
                    // stader-labs/near-liquid-token, each for the caller only).
                    { "receiver_id": "v2-nearx.staderlabs.testnet", "method": "storage_deposit" },
                    { "receiver_id": "v2-nearx.staderlabs.testnet", "method": "deposit_and_stake" },
                    { "receiver_id": "v2-nearx.staderlabs.testnet", "method": "unstake" },
                    { "receiver_id": "v2-nearx.staderlabs.testnet", "method": "withdraw_all" }
                ],
                // EVM venues are the smart account's (contracts/); the
                // extension lists none.
                "evm_venues": [],
                "evm_self": evm_self,
                "near_recipients": [],
                "evm_recipients": [],
                // Hyperliquid testnet: ETH perps (asset 4, from the testnet
                // `meta`), at most 5x, up to 100 USD of orders a day.
                "caps": [{ "asset": format!("evm:{CHAIN_ID}:{usdc}"), "daily": "50000000" },
                    // Base Sepolia ETH sent to listed recipients.
                    { "asset": format!("evm:{CHAIN_ID}"), "daily": "10000000000000000" },
                    // NEAR attached to calls (staking, wrapping, storage) and
                    // wNEAR swapped: 3 a day each.
                    { "asset": "near", "daily": "3000000000000000000000000" },
                    { "asset": "nep141:wrap.testnet", "daily": "3000000000000000000000000" },
                    // Rhea Lending: 1 test USDC borrowed a day (its 18-decimal
                    // units), 1 repaid.
                    { "asset": "borrow:near:usdc.fakes.testnet", "daily": "1000000000000000000" },
                    // wNEAR, the one testnet asset Rhea can price (a default price;
                    // its Pyth feeds there are empty): 0.1 a day.
                    { "asset": "borrow:near:wrap.testnet", "daily": "100000000000000000000000" },
                    { "asset": "nep141:usdc.fakes.testnet", "daily": "1000000" }, { "asset": "hyperliquid:usd", "daily": "100000000" }, { "asset": "utxo:bitcoin", "daily": "100000" }, { "asset": "utxo:zcash", "daily": "2000000" }, { "asset": "utxo:dogecoin", "daily": "50000000000" }],
                "queue_new_targets": true,
                "hl_markets": [{ "asset": 4, "max_leverage": 5 }],
                "utxo": utxo
            }
        });
        // MARVII_GRANT_EXTRA: a JSON file of more grant fields (Solana and
        // other chains); its caps are added to the ones above, other fields
        // replace them. `{sol_self}` in it becomes the account's Solana address.
        let mut grant = grant;
        if let Ok(p) = std::env::var("MARVII_GRANT_EXTRA") {
            let mut text = fs::read_to_string(p)?;
            if text.contains("{sol_self}") {
                let k: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": "solana", "predecessor": wallet_id, "domain_id": 1 })).await?;
                text = text.replace("{sol_self}", &marvii_near_core::chain_address("solana", &k).map_err(|e| anyhow!(e))?);
            }
            for chain in ["tron"] {
                let ph = format!("{{{chain}_self}}");
                if text.contains(&ph) {
                    let k: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": chain, "predecessor": wallet_id, "domain_id": 0 })).await?;
                    text = text.replace(&ph, &marvii_near_core::chain_address(chain, &k).map_err(|e| anyhow!(e))?);
                }
                // A second address of the deployer's on that chain, as a listed recipient.
                let ph = format!("{{{chain}_friend}}");
                if text.contains(&ph) {
                    let k: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": chain, "predecessor": deployer.account_id, "domain_id": 0 })).await?;
                    text = text.replace(&ph, &marvii_near_core::chain_address(chain, &k).map_err(|e| anyhow!(e))?);
                }
            }
            for chain in ["stellar", "ton"] {
                let ph = format!("{{{chain}_self}}");
                if text.contains(&ph) {
                    let k: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": chain, "predecessor": wallet_id, "domain_id": 1 })).await?;
                    text = text.replace(&ph, &marvii_near_core::chain_address(chain, &k).map_err(|e| anyhow!(e))?);
                }
                let ph = format!("{{{chain}_friend}}");
                if text.contains(&ph) {
                    let k: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": chain, "predecessor": deployer.account_id, "domain_id": 1 })).await?;
                    text = text.replace(&ph, &marvii_near_core::chain_address(chain, &k).map_err(|e| anyhow!(e))?);
                }
            }
            if text.contains("{xrp_self}") || text.contains("{xrp_pk}") {
                let k: String = near.view(signer().as_str(), "derived_public_key").args(json!({ "path": "xrp", "predecessor": wallet_id, "domain_id": 0 })).await?;
                let xy = bs58::decode(k.trim_start_matches("secp256k1:")).into_vec()?;
                let mut pk = vec![if xy[63] & 1 == 0 { 2u8 } else { 3 }];
                pk.extend(&xy[..32]);
                text = text.replace("{xrp_self}", &marvii_near_core::chain_address("xrp", &k).map_err(|e| anyhow!(e))?).replace("{xrp_pk}", &hex::encode(pk));
            }
            let extra: Value = serde_json::from_str(&text)?;
            for (k, v) in extra.as_object().context("extra grant must be an object")? {
                if k == "caps" {
                    grant["grant"]["caps"].as_array_mut().unwrap().extend(v.as_array().cloned().unwrap_or_default());
                } else {
                    grant["grant"][k] = v.clone();
                }
            }
        }
        let req = NearPromise::new(ext.account_id.parse::<defuse_wallet::AccountId>()?).function_call(
            FunctionCall::name("grant_session").args_json(grant).attach_deposit(NearToken::from_millinear(100)).gas(Gas::from_tgas(20)),
        );
        let out = wallet.sign_and_send(req).await?.status(&near).wait_until::<Final>().await?;
        let granted = out.receipts_outcome.iter().any(|o| o.outcome.logs.iter().any(|l| l.starts_with("session_granted")));
        println!("  passkey granted {key_id}: {granted} (tx {})", out.transaction_hash());
        if !granted {
            bail!("grant failed: {:?}", out.failure_message());
        }
    }
    Ok(())
}

async fn e2e() -> Result<()> {
    let deployer = Key::load("deployer")?;
    let ext = Key::load("extension")?;
    let near = deployer.near()?;
    let code = wallet_code()?;

    // 1. A passkey wallet with our extension enabled from the start. The
    //    passkey here is a software P-256 key producing real WebAuthn
    //    assertions (the SDK's mock authenticator); the page uses a real one.
    let passkey = P256Key::from_bytes(&rand_bytes::<32>().into())?;
    let wallet: Wallet<WalletWebauthn<P256, IgnoreUserVerification>> = WalletBuilder::new()
        .extension(ext.account_id.parse::<defuse_wallet::AccountId>()?)
        .build(code_id(&code)?, MockWalletWebauthnSigner::new(passkey))
        .with_chain_id(chain())
        .with_mpc_contract_id(signer().parse::<defuse_wallet::AccountId>()?)
        .with_client(near.clone())
        .with_relayer(near.clone());
    let wallet_id = wallet.account_id().to_string();
    println!("wallet {wallet_id}");
    wallet.initialize().await.context("initialize wallet")?;
    println!("  initialized (state init + first passkey-signed request)");

    let out = near.transfer(wallet_id.as_str(), NearToken::from_millinear(200)).wait_until::<Final>().await?;
    if !out.is_success() {
        bail!("funding wallet failed");
    }

    // 2. The passkey grants an agent session: send USDC to one listed
    //    address only, up to 50 USDC a day, for 7 days. Addresses are
    //    placeholders: this run only signs, it doesn't broadcast to Base Sepolia.
    let agent = SigningKey::from_bytes(&rand_bytes());
    let friend = "0x2222222222222222222222222222222222222222";
    let usdc = "0x4444444444444444444444444444444444444444";
    let now_ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_millis() as u64;
    let grant = json!({
        "key_id": "agent-1",
        "grant": {
            "public_key": hex::encode(agent.verifying_key().to_bytes()),
            "label": "Trading agent",
            "expires_at_ms": now_ms + 7 * 86_400_000,
            "inactivity_ms": 3 * 86_400_000u64,
            "near_venues": [],
            "evm_venues": [],
            "near_recipients": [],
            "evm_recipients": [format!("{CHAIN_ID}:{friend}")],
            "caps": [{ "asset": format!("evm:{CHAIN_ID}:{usdc}"), "daily": "50000000" }]
        }
    });
    let req = NearPromise::new(ext.account_id.parse::<defuse_wallet::AccountId>()?).function_call(
        FunctionCall::name("grant_session")
            .args_json(grant)
            .attach_deposit(NearToken::from_millinear(10))
            .gas(Gas::from_tgas(20)),
    );
    let out = wallet.sign_and_send(req).await?.status(&near).wait_until::<Final>().await?;
    let granted = out.receipts_outcome.iter().any(|o| o.outcome.logs.iter().any(|l| l.starts_with("session_granted")));
    println!("  passkey granted agent-1: {granted} (tx {})", out.transaction_hash());
    if !granted {
        bail!("grant failed: {:?}", out.failure_message());
    }

    // 3. The agent asks for transfer(friend, 20 USDC) on Base Sepolia.
    let mut data = vec![0xa9, 0x05, 0x9c, 0xbb];
    data.extend([0u8; 12]);
    data.extend(hex::decode(&friend[2..])?);
    data.extend([0u8; 16]);
    data.extend(20_000_000u128.to_be_bytes());
    let tx = json!({
        "chain_id": CHAIN_ID, "nonce": 0, "max_priority_fee_per_gas": "1000000", "max_fee_per_gas": "2000000000",
        "gas_limit": 100000, "to": usdc, "value": "0", "data": format!("0x{}", hex::encode(&data))
    });
    let msg = json!({
        "domain": "marvii-session-v1", "extension": ext.account_id, "wallet": wallet_id, "key_id": "agent-1",
        "nonce": 1, "deadline_ms": now_ms + 300_000, "action": { "type": "evm_tx", "tx": tx }
    })
    .to_string();
    let sig = agent.sign(&Sha256::digest(msg.as_bytes()));
    let out = near
        .call(ext.account_id.as_str(), "execute")
        .args(json!({ "msg": msg, "signature": hex::encode(sig.to_bytes()) }))
        .deposit(NearToken::from_yoctonear(1))
        .gas(Gas::from_tgas(300))
        .send()
        .wait_until::<Final>()
        .await?;
    println!("  agent request sent (tx {})", out.transaction_hash());
    for o in &out.receipts_outcome {
        if let ExecutionStatus::Failure(e) = &o.outcome.status {
            println!("  receipt failed on {}: {e:?}", o.outcome.executor_id);
        }
    }
    if sandbox() {
        let reached = out.receipts_outcome.iter().any(|o| o.outcome.logs.iter().any(|l| l.starts_with("session_used")));
        println!("  sandbox: extension accepted the agent request: {reached}; receipts:");
        for o in &out.receipts_outcome {
            println!("    {} -> {:?}", o.outcome.executor_id, o.outcome.status);
        }
        return Ok(());
    }
    let response = out
        .receipts_outcome
        .iter()
        .filter(|o| o.outcome.executor_id.as_str() == signer())
        .find_map(|o| match &o.outcome.status {
            ExecutionStatus::SuccessValue(v) if !v.is_empty() => serde_json::from_slice::<Value>(&v[..]).ok(),
            _ => None,
        })
        .ok_or_else(|| anyhow!("no signature from the MPC signer"))?;
    println!("  MPC signature: {response}");

    // 4. Check it: the signature must recover to the wallet's derived key
    //    for path `evm` (one address on every EVM chain), over the hash the
    //    extension built.
    let signing_hash: String = near.view(ext.account_id.as_str(), "evm_signing_hash").args(json!({ "tx": tx })).await?;
    let mpc = wallet.mpc_signer::<Secp256k1>(0).await?;
    let derived = mpc.derive_public_key("evm");
    let derived_hex = Secp256k1UncompressedPublicKey::from(derived).to_string();
    let recovered = recover(&response, &hex::decode(&signing_hash)?)?;
    println!("  derived key  {derived_hex}");
    println!("  recovered    {recovered}");
    // The SDK prints the key as `secp256k1:<base58 of x||y>`; the recovered
    // key is hex `04||x||y`.
    let derived_xy = hex::encode(bs58::decode(derived_hex.trim_start_matches("secp256k1:")).into_vec()?);
    let ok = derived_xy == recovered[2..];
    println!("  signature matches the wallet's derived EVM key: {ok}");
    if !ok {
        bail!("signature does not match");
    }
    Ok(())
}

/// Recovers the uncompressed public key from an MPC secp256k1 response.
fn recover(resp: &Value, hash: &[u8]) -> Result<String> {
    use k256::ecdsa::{RecoveryId, Signature, VerifyingKey};
    let big_r = resp["big_r"]["affine_point"].as_str().ok_or_else(|| anyhow!("big_r"))?;
    let s = resp["s"]["scalar"].as_str().ok_or_else(|| anyhow!("s"))?;
    let rid = resp["recovery_id"].as_u64().ok_or_else(|| anyhow!("recovery_id"))? as u8;
    let r = hex::decode(&big_r[2..])?;
    let mut rs = r.clone();
    rs.extend(hex::decode(s)?);
    let sig = Signature::from_slice(&rs)?;
    let vk = VerifyingKey::recover_from_prehash(hash, &sig, RecoveryId::from_byte(rid).ok_or_else(|| anyhow!("rid"))?)?;
    Ok(hex::encode(vk.to_sec1_point(false).as_bytes()))
}
