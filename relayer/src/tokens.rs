//! Token lists: every token an address holds on a chain, as that chain's
//! indexer or node reports it once confirmed, with the logo the token
//! publishes, where it publishes one. One shape for the page:
//!
//! `GET /tokens/{chain}/{address}` returns
//! `{ indexed, tokens: [{ id, symbol, name, decimals, raw, amount, logo, spam }] }`:
//! - `raw` (integer units, with `decimals`) or `amount` (a decimal string,
//!   for XRP Ledger and Stellar assets, which have no fixed decimals)
//! - `logo`: a `data:image/…` URI from the token's own on-chain metadata, or
//!   `/logo/{id}` on this relayer, or null
//! - `spam`: the source flagged it, or its name or symbol reads like an ad
//!   (a link, "claim", "airdrop"); anyone can send any token to any address
//! - `indexed: false`: there is no token source for that chain yet
//!
//! `GET /logo/{id}` serves a logo named in a recent token list. It's fetched
//! here, so the page never contacts a token's own servers: a token's logo URL
//! can track who looks at it. Only https on public addresses, at most 300 kB,
//! and only real PNG, JPEG, GIF, WebP or SVG (served with a sandbox policy;
//! the page shows logos with `<img>`, where SVG scripts never run).
//!
//! Sources (testnets): Blockscout (Base, Ethereum, Arbitrum, Optimism),
//! Routescan (Avalanche) and Etherscan V2 (Polygon, Monad, BNB Chain: needs
//! `MARVII_ETHERSCAN_KEY`) with balances read on-chain, NearBlocks (NEAR), the Solana RPC
//! with Metaplex and Token-2022 metadata, TronGrid and Tronscan (TRON),
//! TON Center v3 (TON), Horizon and each issuer's stellar.toml (Stellar),
//! `account_lines` (XRP Ledger), Koios and the token registry (Cardano).

use axum::{
    Json,
    extract::Path,
    http::{StatusCode, header},
    response::{IntoResponse, Response},
};
use serde_json::{Value, json};
use sha2::Digest;
use std::{
    collections::HashMap,
    net::{IpAddr, SocketAddr},
    sync::{LazyLock, Mutex},
    time::{Duration, Instant},
};
use tokio::task::JoinSet;

type Err = (StatusCode, Json<Value>);
type Reply = Result<Json<Value>, Err>;

fn bad(e: impl std::fmt::Display) -> Err {
    super::bad(e)
}

fn env_or(k: &str, d: &str) -> String {
    std::env::var(k).ok().filter(|v| !v.is_empty()).unwrap_or_else(|| d.to_string())
}

/// Token lists, kept 20 seconds.
static LISTS: LazyLock<Mutex<HashMap<String, (Instant, Value)>>> = LazyLock::new(Default::default);
/// Logo ids handed out in token lists, and the URL each stands for.
static LOGOS: LazyLock<Mutex<HashMap<String, String>>> = LazyLock::new(Default::default);
/// Logos already fetched.
static LOGO_BYTES: LazyLock<Mutex<HashMap<String, (&'static str, Vec<u8>)>>> = LazyLock::new(Default::default);
const LIST_TTL: Duration = Duration::from_secs(20);
const MAX_TOKENS: usize = 100;

// ---- Fetching from servers that tokens name ----

/// Not loopback, private, link-local, shared or reserved.
fn public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => {
            let o = v.octets();
            !(v.is_private()
                || v.is_loopback()
                || v.is_link_local()
                || v.is_broadcast()
                || v.is_documentation()
                || v.is_unspecified()
                || v.is_multicast()
                || o[0] == 0
                || (o[0] == 100 && (o[1] & 0xc0) == 64)
                || (o[0] == 198 && (o[1] & 0xfe) == 18)
                || o[0] >= 240)
        }
        IpAddr::V6(v) => {
            if let Some(m) = v.to_ipv4_mapped() {
                return public_ip(IpAddr::V4(m));
            }
            let s = v.segments();
            !(v.is_loopback() || v.is_unspecified() || v.is_multicast() || (s[0] & 0xfe00) == 0xfc00 || (s[0] & 0xffc0) == 0xfe80)
        }
    }
}

/// GET a URL that a token named (untrusted): https only, public addresses
/// only (checked on every redirect, and the connection is pinned to the
/// checked address), at most `max` bytes.
async fn fetch_public(url: &str, max: usize) -> Result<Vec<u8>, String> {
    let mut url = reqwest::Url::parse(url).map_err(|e| e.to_string())?;
    for _ in 0..4 {
        if url.scheme() != "https" {
            return Err("only https".into());
        }
        let host = url.host_str().ok_or("no host")?.to_string();
        let port = url.port_or_known_default().unwrap_or(443);
        let addrs: Vec<SocketAddr> = tokio::net::lookup_host((host.as_str(), port)).await.map_err(|e| e.to_string())?.collect();
        let addr = *addrs.first().ok_or("no address")?;
        if addrs.iter().any(|a| !public_ip(a.ip())) {
            return Err("not a public address".into());
        }
        let client = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .resolve(&host, addr)
            .timeout(Duration::from_secs(8))
            .build()
            .map_err(|e| e.to_string())?;
        let mut r = client.get(url.clone()).send().await.map_err(|e| e.to_string())?;
        if r.status().is_redirection() {
            let to = r.headers().get(header::LOCATION).and_then(|v| v.to_str().ok()).ok_or("redirect without a location")?;
            url = url.join(to).map_err(|e| e.to_string())?;
            continue;
        }
        if !r.status().is_success() {
            return Err(format!("HTTP {}", r.status()));
        }
        let mut body = Vec::new();
        while let Some(c) = r.chunk().await.map_err(|e| e.to_string())? {
            body.extend_from_slice(&c);
            if body.len() > max {
                return Err("too large".into());
            }
        }
        return Ok(body);
    }
    Err("too many redirects".into())
}

/// ipfs:// and ar:// through public gateways; https as is; nothing else.
fn https_url(u: &str) -> Option<String> {
    let u = u.trim();
    if let Some(p) = u.strip_prefix("ipfs://") {
        return Some(format!("https://ipfs.io/ipfs/{}", p.trim_start_matches("ipfs/")));
    }
    if let Some(p) = u.strip_prefix("ar://") {
        return Some(format!("https://arweave.net/{p}"));
    }
    (u.starts_with("https://") && u.len() <= 2000).then(|| u.to_string())
}

/// What the page shows for a token's logo: an image data URI as is, or a
/// URL as `/logo/{id}` on this relayer.
fn logo_ref(src: Option<&str>) -> Option<String> {
    let s = src?.trim();
    if s.is_empty() {
        return None;
    }
    if let Some(rest) = s.strip_prefix("data:image/") {
        let ok = ["png", "jpeg", "jpg", "gif", "webp", "svg+xml"].iter().any(|t| rest.starts_with(&format!("{t};")) || rest.starts_with(&format!("{t},")));
        return (ok && s.len() <= 150_000).then(|| s.to_string());
    }
    let url = https_url(s)?;
    let id = hex::encode(&sha2::Sha256::digest(url.as_bytes())[..16]);
    let mut m = LOGOS.lock().unwrap();
    if m.len() > 20_000 {
        m.clear();
    }
    m.insert(id.clone(), url);
    Some(format!("/logo/{id}"))
}

fn image_type(b: &[u8]) -> Option<&'static str> {
    if b.starts_with(b"\x89PNG\r\n\x1a\n") {
        return Some("image/png");
    }
    if b.starts_with(&[0xff, 0xd8, 0xff]) {
        return Some("image/jpeg");
    }
    if b.starts_with(b"GIF87a") || b.starts_with(b"GIF89a") {
        return Some("image/gif");
    }
    if b.len() > 12 && &b[..4] == b"RIFF" && &b[8..12] == b"WEBP" {
        return Some("image/webp");
    }
    let head = String::from_utf8_lossy(&b[..b.len().min(1024)]).to_lowercase();
    let t = head.trim_start_matches('\u{feff}').trim_start();
    ((t.starts_with("<svg") || t.starts_with("<?xml") || t.starts_with("<!--")) && head.contains("<svg")).then_some("image/svg+xml")
}

fn image_reply(ct: &'static str, b: Vec<u8>) -> Response {
    (
        [
            (header::CONTENT_TYPE, ct),
            (header::CACHE_CONTROL, "public, max-age=86400"),
            (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
            (header::CONTENT_SECURITY_POLICY, "default-src 'none'; style-src 'unsafe-inline'; sandbox"),
        ],
        b,
    )
        .into_response()
}

pub async fn logo(Path(id): Path<String>) -> Response {
    if let Some((ct, b)) = LOGO_BYTES.lock().unwrap().get(&id).cloned() {
        return image_reply(ct, b);
    }
    let Some(url) = LOGOS.lock().unwrap().get(&id).cloned() else {
        return StatusCode::NOT_FOUND.into_response();
    };
    match fetch_public(&url, 300_000).await {
        Ok(b) => match image_type(&b) {
            Some(ct) => {
                let mut m = LOGO_BYTES.lock().unwrap();
                if m.len() > 500 {
                    m.clear();
                }
                m.insert(id, (ct, b.clone()));
                image_reply(ct, b)
            }
            None => StatusCode::NOT_FOUND.into_response(),
        },
        Err(e) => {
            eprintln!("logo {id}: {e}");
            StatusCode::NOT_FOUND.into_response()
        }
    }
}

// ---- One token ----

/// Plain text: no control characters, at most `max` characters.
fn clean(s: &str, max: usize) -> String {
    s.chars().filter(|c| !c.is_control()).collect::<String>().trim().chars().take(max).collect()
}

/// A name or symbol that reads like an ad: spam tokens carry links and
/// "claim your reward" in their names.
fn looks_spam(s: &str) -> bool {
    let l = s.to_lowercase();
    ["http", "www.", ".com", ".io", ".xyz", ".net", ".org", ".app", ".gift", "t.me", "claim", "visit", "reward", "airdrop", "voucher", "bonus"]
        .iter()
        .any(|w| l.contains(w))
}

struct Tok {
    id: String,
    symbol: String,
    name: String,
    decimals: Option<u32>,
    raw: Option<String>,
    amount: Option<String>,
    logo: Option<String>,
    flagged: bool,
}

impl Tok {
    fn json(self) -> Value {
        let symbol = clean(&self.symbol, 16);
        let name = clean(&self.name, 48);
        let spam = self.flagged || looks_spam(&symbol) || looks_spam(&name);
        json!({
            "id": self.id, "symbol": symbol, "name": name, "decimals": self.decimals,
            "raw": self.raw, "amount": self.amount, "logo": self.logo, "spam": spam,
        })
    }
}

/// A positive integer string.
fn positive(raw: &str) -> bool {
    !raw.is_empty() && raw.bytes().all(|b| b.is_ascii_digit()) && raw.bytes().any(|b| b != b'0')
}

/// A positive decimal string.
fn positive_decimal(s: &str) -> bool {
    !s.starts_with('-') && s.bytes().all(|b| b.is_ascii_digit() || b == b'.') && s.bytes().any(|b| (b'1'..=b'9').contains(&b))
}

fn num_u32(v: &Value) -> Option<u32> {
    v.as_u64().or_else(|| v.as_str().and_then(|s| s.parse().ok())).and_then(|n| u32::try_from(n).ok()).filter(|n| *n <= 36)
}

async fn get_json(url: &str) -> Result<Value, String> {
    let r = reqwest::Client::new().get(url).timeout(Duration::from_secs(10)).send().await.map_err(|e| e.without_url().to_string())?;
    if r.status() == StatusCode::NOT_FOUND {
        return Ok(Value::Null);
    }
    if !r.status().is_success() {
        return Err(format!("{} returned {}", reqwest::Url::parse(url).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default(), r.status()));
    }
    r.json().await.map_err(|e| e.without_url().to_string())
}

async fn post_json(url: &str, body: Value) -> Result<Value, String> {
    let r = reqwest::Client::new().post(url).json(&body).timeout(Duration::from_secs(10)).send().await.map_err(|e| e.without_url().to_string())?;
    if !r.status().is_success() {
        return Err(format!("{} returned {}", reqwest::Url::parse(url).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default(), r.status()));
    }
    r.json().await.map_err(|e| e.without_url().to_string())
}

// ---- EVM (Blockscout) ----

/// Blockscout instances for the EVM testnets that have one. Others (BNB
/// Chain, Polygon, Avalanche, Monad, HyperEVM testnets) have none we've
/// checked; `MARVII_BLOCKSCOUT_<chain id>` adds or replaces one.
fn blockscout(chain: &str) -> Option<String> {
    let known = match chain {
        "84532" => "https://base-sepolia.blockscout.com",
        "11155111" => "https://eth-sepolia.blockscout.com",
        "421614" => "https://arbitrum-sepolia.blockscout.com",
        "11155420" => "https://testnet-explorer.optimism.io",
        _ => "",
    };
    Some(env_or(&format!("MARVII_BLOCKSCOUT_{chain}"), known)).filter(|s| !s.is_empty())
}

async fn evm_tokens(base: &str, address: &str) -> Result<Vec<Tok>, String> {
    let list = get_json(&format!("{base}/api/v2/addresses/{address}/token-balances")).await?;
    let mut out = vec![];
    for t in list.as_array().into_iter().flatten() {
        let tk = &t["token"];
        let raw = t["value"].as_str().unwrap_or("");
        if tk["type"] != "ERC-20" || !positive(raw) {
            continue;
        }
        out.push(Tok {
            id: tk["address_hash"].as_str().unwrap_or("").to_lowercase(),
            symbol: tk["symbol"].as_str().unwrap_or("").into(),
            name: tk["name"].as_str().unwrap_or("").into(),
            decimals: num_u32(&tk["decimals"]),
            raw: Some(raw.into()),
            amount: None,
            logo: logo_ref(tk["icon_url"].as_str()),
            flagged: tk["reputation"].as_str().is_some_and(|r| r != "ok"),
        });
    }
    Ok(out)
}

// ---- EVM without a Blockscout (Etherscan-style transfer lists) ----

/// Etherscan-compatible APIs for EVM testnets without a Blockscout:
/// Avalanche Fuji on Routescan (no key); Polygon Amoy and Monad testnet on
/// Etherscan V2's free tier and BNB Chain testnet on its paid tier, both
/// with `MARVII_ETHERSCAN_KEY` (Etherscan's chain list, 19 December 2026).
/// `MARVII_ETHERSCAN_API_<chain id>` adds or replaces one.
fn etherscan_like(chain: &str) -> Option<String> {
    if let Some(u) = std::env::var(format!("MARVII_ETHERSCAN_API_{chain}")).ok().filter(|v| !v.is_empty()) {
        return Some(u);
    }
    match chain {
        "43113" => Some("https://api.routescan.io/v2/network/testnet/evm/43113/etherscan/api".into()),
        "80002" | "10143" | "97" => etherscan_key().map(|_| format!("https://api.etherscan.io/v2/api?chainid={chain}")),
        _ => None,
    }
}

fn etherscan_key() -> Option<String> {
    std::env::var("MARVII_ETHERSCAN_KEY").ok().filter(|k| !k.is_empty())
}

/// Each chain's public RPC (the wallet page's, from viem's chain
/// definitions); `MARVII_EVM_RPC_<chain id>` replaces one.
fn evm_rpc(chain: &str) -> Option<String> {
    let known = match chain {
        "97" => "https://data-seed-prebsc-1-s1.bnbchain.org:8545",
        "80002" => "https://polygon-amoy.drpc.org",
        "43113" => "https://api.avax-test.network/ext/bc/C/rpc",
        "10143" => "https://testnet-rpc.monad.xyz",
        _ => "",
    };
    Some(env_or(&format!("MARVII_EVM_RPC_{chain}"), known)).filter(|s| !s.is_empty())
}

/// A big-endian hex number (an EVM word) as a decimal string.
fn hex_to_dec(h: &str) -> Option<String> {
    let mut digits: Vec<u8> = vec![0]; // little-endian, base 10
    for c in h.trim_start_matches("0x").chars() {
        let mut carry = c.to_digit(16)? as u32;
        for d in digits.iter_mut() {
            let v = *d as u32 * 16 + carry;
            *d = (v % 10) as u8;
            carry = v / 10;
        }
        while carry > 0 {
            digits.push((carry % 10) as u8);
            carry /= 10;
        }
    }
    while digits.len() > 1 && *digits.last().unwrap() == 0 {
        digits.pop();
    }
    Some(digits.iter().rev().map(|d| (b'0' + d) as char).collect())
}

/// Tokens from the address's most recent 1,000 token transfers, each with
/// its balance read on-chain now (`balanceOf(address)`, selector 0x70a08231),
/// so only tokens still held show up.
async fn etherscan_tokens(base: &str, rpc: &str, address: &str) -> Result<Vec<Tok>, String> {
    let mut url = format!("{base}{}module=account&action=tokentx&address={address}&page=1&offset=1000&sort=desc", if base.contains('?') { '&' } else { '?' });
    if base.starts_with("https://api.etherscan.io/") {
        if let Some(k) = etherscan_key() {
            url.push_str(&format!("&apikey={k}"));
        }
    }
    let r = get_json(&url).await?;
    let list = match (r["status"].as_str(), r["result"].as_array()) {
        (Some("1"), Some(l)) => l.clone(),
        (_, Some(l)) if l.is_empty() => vec![],
        _ => return Err(format!("token transfers: {}", r["message"].as_str().unwrap_or("refused"))),
    };
    // The latest transfer of each token names it.
    let mut seen: Vec<(String, String, String, Option<u32>)> = vec![];
    for t in &list {
        let c = t["contractAddress"].as_str().unwrap_or("").to_lowercase();
        if c.len() == 42 && !seen.iter().any(|s| s.0 == c) {
            seen.push((c, t["tokenSymbol"].as_str().unwrap_or("").into(), t["tokenName"].as_str().unwrap_or("").into(), num_u32(&t["tokenDecimal"])));
        }
        if seen.len() >= MAX_TOKENS {
            break;
        }
    }
    let data = format!("0x70a08231{:0>64}", address.trim_start_matches("0x").to_lowercase());
    let mut out = vec![];
    for chunk in seen.chunks(20) {
        let calls: Vec<Value> = chunk
            .iter()
            .enumerate()
            .map(|(i, (c, ..))| json!({ "jsonrpc": "2.0", "id": i, "method": "eth_call", "params": [{ "to": c, "data": data }, "latest"] }))
            .collect();
        let res = post_json(rpc, Value::Array(calls)).await?;
        let res = res.as_array().ok_or("the RPC refused a batch")?;
        for (i, (c, symbol, name, decimals)) in chunk.iter().enumerate() {
            let Some(raw) = res.iter().find(|x| x["id"] == i).and_then(|x| x["result"].as_str()).filter(|h| h.len() == 66).and_then(hex_to_dec) else {
                continue;
            };
            if positive(&raw) {
                out.push(Tok { id: c.clone(), symbol: symbol.clone(), name: name.clone(), decimals: *decimals, raw: Some(raw), amount: None, logo: None, flagged: false });
            }
        }
    }
    Ok(out)
}

// ---- NEAR (NearBlocks) ----

async fn near_tokens(account: &str) -> Result<Vec<Tok>, String> {
    let base = env_or("MARVII_NEARBLOCKS", "https://api-testnet.nearblocks.io");
    let inv = get_json(&format!("{base}/v1/account/{account}/inventory")).await?;
    let mut out = vec![];
    for f in inv["inventory"]["fts"].as_array().into_iter().flatten() {
        let raw = f["amount"].as_str().unwrap_or("");
        if !positive(raw) {
            continue;
        }
        let m = &f["ft_meta"];
        out.push(Tok {
            id: f["contract"].as_str().unwrap_or("").into(),
            symbol: m["symbol"].as_str().unwrap_or("").into(),
            name: m["name"].as_str().unwrap_or("").into(),
            decimals: num_u32(&m["decimals"]),
            raw: Some(raw.into()),
            amount: None,
            logo: logo_ref(m["icon"].as_str()),
            flagged: false,
        });
    }
    Ok(out)
}

// ---- Solana (RPC, Metaplex and Token-2022 metadata) ----

// From @solana/spl-token 0.4.9 (TOKEN_PROGRAM_ID, TOKEN_2022_PROGRAM_ID) and
// @metaplex-foundation/mpl-token-metadata 3.4.0 (MPL_TOKEN_METADATA_PROGRAM_ID).
const SPL_TOKEN: &str = "TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA";
const TOKEN_2022: &str = "TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb";
const METAPLEX: &str = "metaqbxxUerdq28cj1RbAWkYQm3ybzjb6a8bt518x1s";

fn b58_32(s: &str) -> Option<[u8; 32]> {
    bs58::decode(s).into_vec().ok()?.try_into().ok()
}

/// Solana's program-derived address: the first bump, from 255 down, whose
/// hash is not a point on the curve.
fn pda(seeds: &[&[u8]], program: &[u8; 32]) -> Option<[u8; 32]> {
    for bump in (0u8..=255).rev() {
        let mut h = sha2::Sha256::new();
        for s in seeds {
            h.update(s);
        }
        h.update([bump]);
        h.update(program);
        h.update(b"ProgramDerivedAddress");
        let k: [u8; 32] = h.finalize().into();
        if ed25519_dalek::VerifyingKey::from_bytes(&k).is_err() {
            return Some(k);
        }
    }
    None
}

fn borsh_string(b: &[u8], at: &mut usize) -> Option<String> {
    let n = u32::from_le_bytes(b.get(*at..*at + 4)?.try_into().ok()?) as usize;
    *at += 4;
    let s = b.get(*at..*at + n)?;
    *at += n;
    Some(String::from_utf8_lossy(s).trim_end_matches('\0').trim().to_string())
}

/// Name, symbol and URI from a Metaplex metadata account (key, update
/// authority, mint, then three Borsh strings).
fn metaplex(data: &[u8]) -> Option<(String, String, String)> {
    let mut at = 1 + 32 + 32;
    Some((borsh_string(data, &mut at)?, borsh_string(data, &mut at)?, borsh_string(data, &mut at)?))
}

/// The `image` of a token's off-chain metadata JSON.
async fn metadata_image(uri: String) -> Option<String> {
    let body = fetch_public(&https_url(&uri)?, 64_000).await.ok()?;
    let v: Value = serde_json::from_slice(&body).ok()?;
    v["image"].as_str().map(str::to_string)
}

async fn solana_tokens(owner: &str) -> Result<Vec<Tok>, String> {
    let rpc = env_or("MARVII_SOLANA_RPC", "https://api.devnet.solana.com");
    let mut held: Vec<(String, String, Option<u32>)> = vec![];
    for program in [SPL_TOKEN, TOKEN_2022] {
        let r = post_json(&rpc, json!({ "jsonrpc": "2.0", "id": 1, "method": "getTokenAccountsByOwner", "params": [owner, { "programId": program }, { "encoding": "jsonParsed" }] })).await?;
        if let Some(e) = r.get("error") {
            return Err(format!("Solana RPC: {}", e["message"]));
        }
        for a in r["result"]["value"].as_array().into_iter().flatten() {
            let info = &a["account"]["data"]["parsed"]["info"];
            let raw = info["tokenAmount"]["amount"].as_str().unwrap_or("");
            if positive(raw) {
                held.push((info["mint"].as_str().unwrap_or("").into(), raw.into(), num_u32(&info["tokenAmount"]["decimals"])));
            }
        }
    }
    held.truncate(MAX_TOKENS);
    if held.is_empty() {
        return Ok(vec![]);
    }
    let mints: Vec<&str> = held.iter().map(|h| h.0.as_str()).collect();
    // Token-2022 mints carry their metadata themselves; others have a
    // Metaplex metadata account.
    let parsed = post_json(&rpc, json!({ "jsonrpc": "2.0", "id": 1, "method": "getMultipleAccounts", "params": [mints, { "encoding": "jsonParsed" }] })).await?;
    let metaplex_id = b58_32(METAPLEX).unwrap();
    let pdas: Vec<String> = mints
        .iter()
        .map(|m| b58_32(m).and_then(|k| pda(&[b"metadata", &metaplex_id, &k], &metaplex_id)).map(|p| bs58::encode(p).into_string()).unwrap_or_default())
        .collect();
    let meta = post_json(&rpc, json!({ "jsonrpc": "2.0", "id": 1, "method": "getMultipleAccounts", "params": [pdas, { "encoding": "base64" }] })).await?;
    let mut found: Vec<(String, String, String)> = vec![];
    for i in 0..held.len() {
        let ext = parsed["result"]["value"][i]["data"]["parsed"]["info"]["extensions"].as_array().and_then(|x| x.iter().find(|e| e["extension"] == "tokenMetadata").cloned());
        let from_2022 = ext.map(|e| {
            let s = &e["state"];
            (s["name"].as_str().unwrap_or("").to_string(), s["symbol"].as_str().unwrap_or("").to_string(), s["uri"].as_str().unwrap_or("").to_string())
        });
        let from_metaplex = || {
            use base64::Engine;
            let b64 = meta["result"]["value"][i]["data"][0].as_str()?;
            let data = base64::engine::general_purpose::STANDARD.decode(b64).ok()?;
            metaplex(&data)
        };
        found.push(from_2022.or_else(from_metaplex).unwrap_or_default());
    }
    let mut images = JoinSet::new();
    for (i, (_, _, uri)) in found.iter().enumerate() {
        if !uri.is_empty() {
            let uri = uri.clone();
            images.spawn(async move { (i, metadata_image(uri).await) });
        }
    }
    let mut logos: HashMap<usize, String> = HashMap::new();
    while let Some(Ok((i, img))) = images.join_next().await {
        if let Some(img) = img {
            logos.insert(i, img);
        }
    }
    Ok(held
        .into_iter()
        .zip(found)
        .enumerate()
        .map(|(i, ((mint, raw, decimals), (name, symbol, _)))| Tok {
            id: mint,
            symbol,
            name,
            decimals,
            raw: Some(raw),
            amount: None,
            logo: logo_ref(logos.get(&i).map(String::as_str)),
            flagged: false,
        })
        .collect())
}

// ---- TRON (TronGrid and Tronscan, Nile) ----

async fn tron_tokens(address: &str) -> Result<Vec<Tok>, String> {
    let grid = env_or("MARVII_TRONGRID", "https://nile.trongrid.io");
    let scan = env_or("MARVII_TRONSCAN_API", "https://nileapi.tronscan.org");
    let acct = get_json(&format!("{grid}/v1/accounts/{address}")).await?;
    let a = &acct["data"][0];
    let mut jobs = JoinSet::new();
    let mut n = 0;
    for entry in a["trc20"].as_array().into_iter().flatten() {
        for (contract, raw) in entry.as_object().into_iter().flatten() {
            let raw = raw.as_str().unwrap_or("").to_string();
            if !positive(&raw) || n >= MAX_TOKENS {
                continue;
            }
            n += 1;
            let (scan, contract) = (scan.clone(), contract.clone());
            jobs.spawn(async move {
                let m = get_json(&format!("{scan}/api/token_trc20?contract={contract}&showAll=1")).await.unwrap_or(Value::Null);
                let t = &m["trc20_tokens"][0];
                Tok {
                    id: contract,
                    symbol: t["symbol"].as_str().unwrap_or("").into(),
                    name: t["name"].as_str().unwrap_or("").into(),
                    decimals: num_u32(&t["decimals"]),
                    raw: Some(raw),
                    amount: None,
                    logo: logo_ref(t["icon_url"].as_str()),
                    flagged: false,
                }
            });
        }
    }
    for entry in a["assetV2"].as_array().into_iter().flatten() {
        let id = entry["key"].as_str().unwrap_or("").to_string();
        let raw = entry["value"].as_u64().unwrap_or(0).to_string();
        if !positive(&raw) || !id.bytes().all(|b| b.is_ascii_digit()) || n >= MAX_TOKENS {
            continue;
        }
        n += 1;
        let scan = scan.clone();
        jobs.spawn(async move {
            let m = get_json(&format!("{scan}/api/token?id={id}&showAll=1")).await.unwrap_or(Value::Null);
            let t = &m["data"][0];
            Tok {
                id: format!("trc10:{id}"),
                symbol: t["abbr"].as_str().unwrap_or("").into(),
                name: t["name"].as_str().unwrap_or("").into(),
                decimals: num_u32(&t["precision"]),
                raw: Some(raw),
                amount: None,
                logo: logo_ref(t["imgUrl"].as_str()),
                flagged: false,
            }
        });
    }
    let mut out = vec![];
    while let Some(Ok(t)) = jobs.join_next().await {
        out.push(t);
    }
    Ok(out)
}

// ---- TON (TON Center v3) ----

async fn ton_tokens(owner: &str) -> Result<Vec<Tok>, String> {
    let base = env_or("MARVII_TONCENTER_V3", "https://testnet.toncenter.com/api/v3");
    let w = get_json(&format!("{base}/jetton/wallets?owner_address={owner}&limit=100&exclude_zero_balance=true")).await?;
    let held: Vec<(String, String)> = w["jetton_wallets"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|j| Some((j["jetton"].as_str()?.to_string(), j["balance"].as_str()?.to_string())))
        .filter(|(_, raw)| positive(raw))
        .take(MAX_TOKENS)
        .collect();
    if held.is_empty() {
        return Ok(vec![]);
    }
    let q: Vec<String> = held.iter().map(|(j, _)| format!("address={j}")).collect();
    let meta = get_json(&format!("{base}/metadata?{}", q.join("&"))).await.unwrap_or(Value::Null);
    Ok(held
        .into_iter()
        .map(|(jetton, raw)| {
            let info = meta[&jetton]["token_info"].as_array().and_then(|x| x.iter().find(|t| t["type"] == "jetton_masters").cloned()).unwrap_or(Value::Null);
            Tok {
                symbol: info["symbol"].as_str().unwrap_or("").into(),
                name: info["name"].as_str().unwrap_or("").into(),
                decimals: num_u32(&info["extra"]["decimals"]).or(Some(9)),
                raw: Some(raw),
                amount: None,
                logo: logo_ref(info["image"].as_str()),
                flagged: info["is_scam"] == true,
                id: jetton,
            }
        })
        .collect())
}

// ---- Stellar (Horizon and stellar.toml) ----

/// The image a stellar.toml gives for one currency.
fn toml_image(toml: &str, code: &str, issuer: &str) -> Option<String> {
    let mut block: Option<HashMap<String, String>> = None;
    let matches = |b: &HashMap<String, String>| b.get("code").is_some_and(|c| c == code) && b.get("issuer").is_some_and(|i| i == issuer);
    for line in toml.lines().map(str::trim) {
        if line.starts_with('[') {
            if let Some(b) = block.take().filter(|b| matches(b)) {
                return b.get("image").cloned();
            }
            if line == "[[CURRENCIES]]" {
                block = Some(HashMap::new());
            }
            continue;
        }
        if let (Some(b), Some((k, v))) = (block.as_mut(), line.split_once('=')) {
            b.insert(k.trim().to_string(), v.trim().trim_matches('"').to_string());
        }
    }
    block.filter(|b| matches(b)).and_then(|b| b.get("image").cloned())
}

async fn stellar_logo(horizon: String, code: String, issuer: String) -> Option<String> {
    let a = get_json(&format!("{horizon}/accounts/{issuer}")).await.ok()?;
    let domain = a["home_domain"].as_str()?;
    if domain.is_empty() || !domain.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-') {
        return None;
    }
    let toml = fetch_public(&format!("https://{domain}/.well-known/stellar.toml"), 100_000).await.ok()?;
    toml_image(&String::from_utf8_lossy(&toml), &code, &issuer)
}

async fn stellar_tokens(address: &str) -> Result<Vec<Tok>, String> {
    let horizon = env_or("MARVII_HORIZON", "https://horizon-testnet.stellar.org");
    let a = get_json(&format!("{horizon}/accounts/{address}")).await?;
    let mut jobs = JoinSet::new();
    for b in a["balances"].as_array().into_iter().flatten().take(MAX_TOKENS) {
        let (Some(code), Some(issuer), Some(bal)) = (b["asset_code"].as_str(), b["asset_issuer"].as_str(), b["balance"].as_str()) else {
            continue;
        };
        if !positive_decimal(bal) {
            continue;
        }
        let (code, issuer, bal, horizon) = (code.to_string(), issuer.to_string(), bal.to_string(), horizon.clone());
        jobs.spawn(async move {
            let logo = stellar_logo(horizon, code.clone(), issuer.clone()).await;
            Tok {
                id: format!("{code}:{issuer}"),
                symbol: code.clone(),
                name: code,
                decimals: None,
                raw: None,
                amount: Some(bal),
                logo: logo_ref(logo.as_deref()),
                flagged: false,
            }
        });
    }
    let mut out = vec![];
    while let Some(Ok(t)) = jobs.join_next().await {
        out.push(t);
    }
    Ok(out)
}

// ---- XRP Ledger (account_lines) ----

/// A currency code: three letters, or 40 hex digits holding up to 20 ASCII
/// characters.
fn xrpl_currency(c: &str) -> String {
    if c.len() == 40 {
        if let Ok(b) = hex::decode(c) {
            let s: String = b.iter().filter(|x| **x != 0).map(|x| *x as char).collect();
            if !s.is_empty() && s.chars().all(|ch| ch.is_ascii_graphic()) {
                return s;
            }
        }
    }
    c.to_string()
}

async fn xrpl_tokens(address: &str) -> Result<Vec<Tok>, String> {
    let node = env_or("MARVII_XRPL", "https://testnet.xrpl-labs.com");
    let r = post_json(&node, json!({ "method": "account_lines", "params": [{ "account": address, "ledger_index": "validated", "limit": 200 }] })).await?;
    let r = &r["result"];
    if r["error"] == "actNotFound" {
        return Ok(vec![]);
    }
    if let Some(e) = r["error"].as_str() {
        return Err(format!("XRPL: {e}"));
    }
    Ok(r["lines"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|l| l["balance"].as_str().is_some_and(positive_decimal))
        .take(MAX_TOKENS)
        .map(|l| {
            let code = xrpl_currency(l["currency"].as_str().unwrap_or(""));
            Tok {
                id: format!("{}:{}", l["currency"].as_str().unwrap_or(""), l["account"].as_str().unwrap_or("")),
                symbol: code.clone(),
                name: code,
                decimals: None,
                raw: None,
                amount: l["balance"].as_str().map(str::to_string),
                logo: None,
                flagged: false,
            }
        })
        .collect())
}

// ---- Cardano (Koios, preprod) ----

async fn cardano_tokens(address: &str) -> Result<Vec<Tok>, String> {
    let koios = env_or("MARVII_KOIOS", "https://preprod.koios.rest/api/v1");
    let assets = post_json(&format!("{koios}/address_assets"), json!({ "_addresses": [address] })).await?;
    let held: Vec<(String, String, String)> = assets
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|a| Some((a["policy_id"].as_str()?.to_string(), a["asset_name"].as_str().unwrap_or("").to_string(), a["quantity"].as_str()?.to_string())))
        .filter(|(_, _, q)| positive(q))
        .take(MAX_TOKENS)
        .collect();
    if held.is_empty() {
        return Ok(vec![]);
    }
    let list: Vec<Value> = held.iter().map(|(p, n, _)| json!([p, n])).collect();
    let info = post_json(&format!("{koios}/asset_info"), json!({ "_asset_list": list })).await.unwrap_or(Value::Null);
    Ok(held
        .into_iter()
        .map(|(policy, name, raw)| {
            let i = info.as_array().and_then(|x| x.iter().find(|i| i["policy_id"] == policy.as_str() && i["asset_name"] == name.as_str()).cloned()).unwrap_or(Value::Null);
            let reg = &i["token_registry_metadata"];
            let ascii = i["asset_name_ascii"].as_str().map(str::to_string).or_else(|| hex::decode(&name).ok().map(|b| String::from_utf8_lossy(&b).into_owned())).unwrap_or_default();
            let logo = reg["logo"].as_str().filter(|l| !l.is_empty() && l.len() <= 150_000).map(|l| format!("data:image/png;base64,{l}"));
            Tok {
                id: format!("{policy}{name}"),
                symbol: reg["ticker"].as_str().map(str::to_string).unwrap_or_else(|| ascii.clone()),
                name: reg["name"].as_str().map(str::to_string).unwrap_or(ascii),
                decimals: num_u32(&reg["decimals"]).or(Some(0)),
                raw: Some(raw),
                amount: None,
                logo: logo_ref(logo.as_deref()),
                flagged: false,
            }
        })
        .collect())
}

// ---- The endpoint ----

fn valid_address(chain: &str, a: &str) -> bool {
    let b58 = |a: &str| a.bytes().all(|b| b.is_ascii_alphanumeric() && !matches!(b, b'0' | b'O' | b'I' | b'l'));
    match chain {
        "near" => (2..=64).contains(&a.len()) && a.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(b, b'.' | b'_' | b'-')),
        "solana" => (32..=44).contains(&a.len()) && b58(a),
        "tron" => a.len() == 34 && a.starts_with('T') && b58(a),
        "ton" => (a.len() == 48 && a.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')) || (a.len() <= 70 && a.contains(':') && a.bytes().all(|b| b.is_ascii_hexdigit() || b == b':' || b == b'-')),
        "stellar" => a.len() == 56 && a.starts_with('G') && a.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()),
        "xrp" => (25..=35).contains(&a.len()) && a.starts_with('r') && b58(a),
        "cardano" => a.starts_with("addr_test1") && a.len() <= 120 && a.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_'),
        _ => a.len() == 42 && a.starts_with("0x") && a[2..].bytes().all(|b| b.is_ascii_hexdigit()),
    }
}

pub async fn tokens(Path((chain, address)): Path<(String, String)>) -> Reply {
    let evm = chain.bytes().all(|b| b.is_ascii_digit()) && !chain.is_empty() && chain.len() <= 12;
    if !evm && !["near", "solana", "tron", "ton", "stellar", "xrp", "cardano"].contains(&chain.as_str()) {
        // No tokens on the payment-only chains (Bitcoin, Litecoin, …) yet.
        return Ok(Json(json!({ "indexed": false, "tokens": [] })));
    }
    if !valid_address(&chain, &address) {
        return Err(bad(format!("not a {chain} address")));
    }
    let key = format!("{chain}/{address}");
    if let Some((at, v)) = LISTS.lock().unwrap().get(&key) {
        if at.elapsed() < LIST_TTL {
            return Ok(Json(v.clone()));
        }
    }
    let found = match chain.as_str() {
        "near" => near_tokens(&address).await,
        "solana" => solana_tokens(&address).await,
        "tron" => tron_tokens(&address).await,
        "ton" => ton_tokens(&address).await,
        "stellar" => stellar_tokens(&address).await,
        "xrp" => xrpl_tokens(&address).await,
        "cardano" => cardano_tokens(&address).await,
        _ => match (blockscout(&chain), etherscan_like(&chain), evm_rpc(&chain)) {
            (Some(base), ..) => evm_tokens(&base, &address).await,
            (None, Some(api), Some(rpc)) => etherscan_tokens(&api, &rpc, &address).await,
            _ => return Ok(Json(json!({ "indexed": false, "tokens": [] }))),
        },
    }
    .map_err(bad)?;
    let mut list: Vec<Value> = found.into_iter().take(MAX_TOKENS).map(Tok::json).collect();
    list.sort_by(|a, b| (a["spam"].as_bool(), a["symbol"].as_str().map(str::to_lowercase)).cmp(&(b["spam"].as_bool(), b["symbol"].as_str().map(str::to_lowercase))));
    let v = json!({ "indexed": true, "tokens": list });
    let mut m = LISTS.lock().unwrap();
    if m.len() > 5_000 {
        m.clear();
    }
    m.insert(key, (Instant::now(), v.clone()));
    Ok(Json(v))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn private_addresses_are_refused() {
        for ip in ["127.0.0.1", "10.1.2.3", "192.168.0.1", "172.16.5.5", "169.254.169.254", "100.64.0.1", "0.0.0.0", "::1", "fd00::1", "fe80::1", "::ffff:127.0.0.1"] {
            assert!(!public_ip(ip.parse().unwrap()), "{ip}");
        }
        for ip in ["1.1.1.1", "8.8.8.8", "2606:4700::1111"] {
            assert!(public_ip(ip.parse().unwrap()), "{ip}");
        }
    }

    #[test]
    fn logos() {
        assert_eq!(logo_ref(Some("data:image/svg+xml,%3Csvg%3E")).as_deref(), Some("data:image/svg+xml,%3Csvg%3E"));
        assert_eq!(logo_ref(Some("data:text/html,<script>")), None);
        assert_eq!(logo_ref(Some("http://example.com/a.png")), None);
        assert_eq!(logo_ref(Some("javascript:alert(1)")), None);
        let r = logo_ref(Some("ipfs://QmX")).unwrap();
        assert!(r.starts_with("/logo/"));
        assert_eq!(LOGOS.lock().unwrap()[&r[6..]], "https://ipfs.io/ipfs/QmX");
        assert_eq!(image_type(b"\x89PNG\r\n\x1a\n...."), Some("image/png"));
        assert_eq!(image_type(b"<?xml version=\"1.0\"?><svg></svg>"), Some("image/svg+xml"));
        assert_eq!(image_type(b"<html><svg></svg></html>"), None);
    }

    #[test]
    fn spam_names() {
        assert!(looks_spam("Visit usdc-claim.com to claim"));
        assert!(looks_spam("$ AIRDROP"));
        assert!(!looks_spam("USD Coin"));
        let t = Tok { id: "x".into(), symbol: "USDC\u{202e}".into(), name: "n".into(), decimals: Some(6), raw: Some("1".into()), amount: None, logo: None, flagged: false }.json();
        assert_eq!(t["symbol"], "USDC\u{202e}".chars().filter(|c| !c.is_control()).collect::<String>());
    }

    #[test]
    fn stellar_toml() {
        let t = "VERSION=\"2.0\"\n[[CURRENCIES]]\ncode=\"USDC\"\nissuer=\"GA\"\nimage=\"https://x.org/usdc.png\"\n[[CURRENCIES]]\ncode=\"EURC\"\nissuer=\"GB\"\nimage=\"https://x.org/eurc.png\"\n[DOCUMENTATION]\nORG_NAME=\"x\"\n";
        assert_eq!(toml_image(t, "USDC", "GA").as_deref(), Some("https://x.org/usdc.png"));
        assert_eq!(toml_image(t, "EURC", "GB").as_deref(), Some("https://x.org/eurc.png"));
        assert_eq!(toml_image(t, "USDC", "GB"), None);
    }

    #[test]
    fn metaplex_layout() {
        // key, update authority, mint, then name, symbol and URI as Borsh
        // strings padded with zeros (the layout USDC's mainnet account has).
        let mut d = vec![4u8; 65];
        for (s, pad) in [("USD Coin", 32), ("USDC", 10), ("https://x.org/m.json", 200)] {
            d.extend((pad as u32).to_le_bytes());
            d.extend(s.as_bytes());
            d.extend(vec![0u8; pad - s.len()]);
        }
        assert_eq!(metaplex(&d), Some(("USD Coin".into(), "USDC".into(), "https://x.org/m.json".into())));
        assert_eq!(metaplex(&d[..80]), None);
    }

    #[test]
    fn hex_words() {
        assert_eq!(hex_to_dec("0x0").as_deref(), Some("0"));
        assert_eq!(hex_to_dec("0x00000000000000000000000000000000000000000000000000000000000f4240").as_deref(), Some("1000000"));
        assert_eq!(hex_to_dec(&format!("0x{}", "f".repeat(64))).as_deref(), Some("115792089237316195423570985008687907853269984665640564039457584007913129639935"));
        assert_eq!(hex_to_dec("0xzz"), None);
    }

    #[test]
    fn xrpl_codes() {
        assert_eq!(xrpl_currency("USD"), "USD");
        assert_eq!(xrpl_currency("524C555344000000000000000000000000000000"), "RLUSD");
    }

    #[test]
    fn metaplex_pda() {
        // The Metaplex metadata account of USDC's mint, as @solana/web3.js
        // 1.98.0's findProgramAddressSync derives it.
        let program = b58_32(METAPLEX).unwrap();
        let mint = b58_32("EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v").unwrap();
        let p = pda(&[b"metadata", &program, &mint], &program).unwrap();
        assert_eq!(bs58::encode(p).into_string(), EXPECTED_USDC_METADATA);
    }
    const EXPECTED_USDC_METADATA: &str = "5x38Kp4hvdomTCnCrAny4UtMUt5rQBdB6px2K1Ui45Wq";
}
