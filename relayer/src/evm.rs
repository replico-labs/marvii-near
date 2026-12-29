//! EVM UserOperations through ZeroDev: the wallet page sends the passkey's
//! operations here (account deployment, session installs and revokes), and
//! agents send session operations signed by the OutLayer module's EVM key.
//!
//! `POST /evm/{chain_id}/rpc` forwards one JSON-RPC request to ZeroDev's
//! bundler and paymaster for that chain, so the project ID stays on the
//! server (`ZERODEV_PROJECT_ID`, or `ZERODEV_PROJECT_ID_<chain id>`). Only the
//! methods a 4337 client needs are forwarded, only for EntryPoint 0.7, and
//! sponsorships are capped per hour (`MARVII_EVM_SPONSOR_HOUR`, default 300).
//! What a session may do is checked on-chain by its policy, not here.

use axum::{extract::Path, http::StatusCode, Json};
use serde_json::{json, Value};
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// EntryPoint v0.7 (`contracts/vendor-addresses.json`).
const ENTRY_POINT: &str = "0x0000000071727de22e5e9d8baf0edac6f37da032";
/// Marvii's EVM testnets (`docs/deploy-testnet.md`).
const CHAINS: [u64; 10] = [84532, 11155111, 421614, 11155420, 97, 80002, 43113, 10143, 998, 42431];
const METHODS: [&str; 10] = [
    "eth_chainId",
    "eth_supportedEntryPoints",
    "eth_estimateUserOperationGas",
    "eth_sendUserOperation",
    "eth_getUserOperationReceipt",
    "eth_getUserOperationByHash",
    "zd_getUserOperationGasPrice",
    "zd_sponsorUserOperation",
    "pm_getPaymasterStubData",
    "pm_getPaymasterData",
];
/// Methods whose second parameter names the EntryPoint.
const WITH_ENTRY_POINT: [&str; 4] = ["eth_estimateUserOperationGas", "eth_sendUserOperation", "pm_getPaymasterStubData", "pm_getPaymasterData"];
/// Methods that spend the paymaster's budget.
const SPONSORS: [&str; 2] = ["zd_sponsorUserOperation", "pm_getPaymasterData"];
const MAX_BODY: usize = 64 * 1024;

type Reply = Result<Json<Value>, (StatusCode, Json<Value>)>;

fn refuse(status: StatusCode, e: impl std::fmt::Display) -> (StatusCode, Json<Value>) {
    (status, Json(json!({ "error": e.to_string() })))
}

/// Sponsorships this hour, all chains together.
static SPONSORED: Mutex<(u64, u32)> = Mutex::new((0, 0));

fn take_sponsorship(limit: u32, now_s: u64) -> Result<(), String> {
    let mut s = SPONSORED.lock().unwrap();
    let hour = now_s / 3600;
    if s.0 != hour {
        *s = (hour, 0);
    }
    if s.1 >= limit {
        return Err("too many sponsored operations this hour; try again later".into());
    }
    s.1 += 1;
    Ok(())
}

/// Checks one JSON-RPC request; returns its method.
pub fn check_request(chain_id: u64, body: &Value) -> Result<String, String> {
    if !CHAINS.contains(&chain_id) {
        return Err(format!("chain {chain_id} is not one of Marvii's"));
    }
    let o = body.as_object().ok_or("one JSON-RPC request, not a batch")?;
    let method = o.get("method").and_then(Value::as_str).ok_or("missing method")?;
    if !METHODS.contains(&method) {
        return Err(format!("{method} is not forwarded"));
    }
    if WITH_ENTRY_POINT.contains(&method) {
        let ep = o.get("params").and_then(|p| p.get(1)).and_then(Value::as_str).unwrap_or("");
        if !ep.eq_ignore_ascii_case(ENTRY_POINT) {
            return Err("only EntryPoint 0.7".into());
        }
    }
    if method == "zd_sponsorUserOperation" {
        let ep = o.get("params").and_then(|p| p.get(0)).and_then(|p| p.get("entryPointAddress")).and_then(Value::as_str).unwrap_or("");
        if !ep.eq_ignore_ascii_case(ENTRY_POINT) {
            return Err("only EntryPoint 0.7".into());
        }
    }
    Ok(method.to_string())
}

fn project_for(chain_id: u64) -> Option<String> {
    std::env::var(format!("ZERODEV_PROJECT_ID_{chain_id}"))
        .ok()
        .filter(|s| !s.is_empty())
        .or_else(|| std::env::var("ZERODEV_PROJECT_ID").ok().filter(|s| !s.is_empty()))
}

pub async fn rpc(Path(chain_id): Path<u64>, body: String) -> Reply {
    if body.len() > MAX_BODY {
        return Err(refuse(StatusCode::PAYLOAD_TOO_LARGE, "request too large"));
    }
    let req: Value = serde_json::from_str(&body).map_err(|e| refuse(StatusCode::BAD_REQUEST, e))?;
    let method = check_request(chain_id, &req).map_err(|e| refuse(StatusCode::BAD_REQUEST, e))?;
    let project = project_for(chain_id).ok_or_else(|| refuse(StatusCode::SERVICE_UNAVAILABLE, "EVM operations are not set up on this relayer"))?;
    if SPONSORS.contains(&method.as_str()) {
        let limit = std::env::var("MARVII_EVM_SPONSOR_HOUR").ok().and_then(|v| v.parse().ok()).unwrap_or(300);
        let now = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
        take_sponsorship(limit, now).map_err(|e| refuse(StatusCode::TOO_MANY_REQUESTS, e))?;
    }
    // The URL holds the project ID: never put it in a log or an error.
    let r = reqwest::Client::new()
        .post(format!("https://rpc.zerodev.app/api/v3/{project}/chain/{chain_id}"))
        .json(&req)
        .timeout(Duration::from_secs(30))
        .send()
        .await
        .map_err(|e| refuse(StatusCode::BAD_GATEWAY, e.without_url()))?;
    let v: Value = r.json().await.map_err(|e| refuse(StatusCode::BAD_GATEWAY, e.without_url()))?;
    Ok(Json(v))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_bundler_methods_for_entry_point_07() {
        let send = |ep: &str| json!({ "jsonrpc": "2.0", "id": 1, "method": "eth_sendUserOperation", "params": [{}, ep] });
        assert_eq!(check_request(84532, &send("0x0000000071727De22E5E9d8BAf0edAc6f37da032")).unwrap(), "eth_sendUserOperation");
        assert!(check_request(84532, &send("0x5FF137D4b0FDCD49DcA30c7CF57E578a026d2789")).is_err());
        assert!(check_request(1, &send(ENTRY_POINT)).is_err());
        let call = json!({ "jsonrpc": "2.0", "id": 1, "method": "eth_sendRawTransaction", "params": ["0x"] });
        assert!(check_request(84532, &call).is_err());
        assert!(check_request(84532, &json!([send(ENTRY_POINT)])).is_err());
        let sponsor = |ep: &str| json!({ "method": "zd_sponsorUserOperation", "params": [{ "chainId": 84532, "userOp": {}, "entryPointAddress": ep }] });
        assert!(check_request(84532, &sponsor(ENTRY_POINT)).is_ok());
        assert!(check_request(84532, &sponsor("0x0")).is_err());
        assert!(check_request(84532, &json!({ "method": "zd_getUserOperationGasPrice", "params": [] })).is_ok());
    }

    #[test]
    fn sponsorships_are_capped_per_hour() {
        let base = 1_000 * 3600;
        assert!(take_sponsorship(2, base).is_ok());
        assert!(take_sponsorship(2, base + 1).is_ok());
        assert!(take_sponsorship(2, base + 2).is_err());
        assert!(take_sponsorship(2, base + 3600).is_ok());
    }
}
