use super::*;

const EXT: &str = "d591504aa95d1d7164f11dfac2016363dd18788458040c7fc3ee32cd4344e0ec";
const WALLET: &str = "0s3465557e026f471c0e84898f799c8032f356c77a";

fn hl(a: HlAction) -> Action {
    Action::try_from(serde_json::to_value(a).unwrap()).unwrap()
}
fn order() -> Action {
    hl(HlAction::HlOrder { asset: 4, is_buy: true, price: "2100.5".into(), size: "0.01".into(), reduce_only: false, tif: "Gtc".into(), nonce: 1762700000000 })
}

#[test]
fn message_matches_the_node_agent() {
    // agent.mjs: JSON.stringify({ domain, extension, wallet, key_id, nonce, deadline_ms, action })
    let (msg, digest) = build_message(EXT, WALLET, "tee-agent", 8, 1_762_700_000_000, &order()).unwrap();
    assert_eq!(
        msg,
        format!(r#"{{"domain":"marvii-session-v1","extension":"{EXT}","wallet":"{WALLET}","key_id":"tee-agent","nonce":8,"deadline_ms":1762700300000,"action":{{"type":"hl_order","asset":4,"is_buy":true,"price":"2100.5","size":"0.01","reduce_only":false,"tif":"Gtc","nonce":1762700000000}}}}"#)
    );
    assert_eq!(digest, <[u8; 32]>::from(Sha256::digest(msg.as_bytes())));
}

#[test]
fn other_actions_and_fields_are_refused() {
    let bad: Result<Input, _> = serde_json::from_str(r#"{"operation":"sign","action":{"type":"evm_call","to":"0x0"}}"#);
    assert!(bad.is_err());
    let extra: Result<Input, _> = serde_json::from_str(r#"{"operation":"sign","message_hex":"00"}"#);
    assert!(extra.is_err());
    let extra_field: Result<Action, _> = serde_json::from_str(r#"{"type":"hl_cancel","asset":4,"oid":1,"nonce":1,"vault":"x"}"#);
    assert!(extra_field.is_err());
    // Other chains' actions are signed as the extension's JSON.
    let near: Action = serde_json::from_str(r#"{"type":"near_call","receiver_id":"wrap.testnet","method":"near_deposit","args":"{}","deposit":"1"}"#).unwrap();
    assert!(build_message(EXT, WALLET, "k", 1, 1, &near).is_ok());
    let unknown: Result<Action, _> = serde_json::from_str(r#"{"type":"raw_bytes","hex":"00"}"#);
    assert!(unknown.is_err());
}

#[test]
fn inputs_are_checked() {
    let b = 1_762_700_000_000;
    assert!(build_message("Bad\"ext", WALLET, "k", 1, b, &order()).is_err());
    assert!(build_message(EXT, "a..b", "k", 1, b, &order()).is_err());
    assert!(build_message(EXT, WALLET, "k\"", 1, b, &order()).is_err());
    let o = hl(HlAction::HlOrder { asset: 4, is_buy: true, price: "1e9".into(), size: "0.01".into(), reduce_only: false, tif: "Gtc".into(), nonce: 1 });
    assert!(build_message(EXT, WALLET, "k", 1, b, &o).is_err());
    let lev = hl(HlAction::HlLeverage { asset: 4, is_cross: true, leverage: 0, nonce: 1 });
    assert!(build_message(EXT, WALLET, "k", 1, b, &lev).is_err());
    let cancel = hl(HlAction::HlCancel { asset: 4, oid: 9, nonce: 1 });
    assert!(build_message(EXT, WALLET, "tee-agent", 1, b, &cancel).is_ok());
}

#[test]
fn top_up_carries_a_checked_deposit() {
    let ok = serde_json::json!({ "type": "intents_deposit", "quote": "{}", "signature": "ed25519:x", "action": { "type": "evm_tx", "tx": {} } });
    assert!(Action::try_from(ok).is_ok());
    let nested = serde_json::json!({ "type": "intents_deposit", "quote": "{}", "signature": "s", "action": { "type": "intents_deposit", "quote": "{}", "signature": "s", "action": { "type": "evm_tx" } } });
    assert!(Action::try_from(nested).is_err());
    let unknown = serde_json::json!({ "type": "intents_deposit", "quote": "{}", "signature": "s", "action": { "type": "raw_bytes" } });
    assert!(Action::try_from(unknown).is_err());
    let extra = serde_json::json!({ "type": "intents_deposit", "quote": "{}", "signature": "s", "action": { "type": "evm_tx" }, "sign_this": "00" });
    assert!(Action::try_from(extra).is_err());
}

// --- EVM session operations

fn sample_op() -> evm::UserOp {
    evm::UserOp {
        sender: "0x1111111111111111111111111111111111111111".into(),
        nonce: "0x0002deadbeef0000000000000000000000000000000000000000000000000005".into(),
        init_code: "0x".into(),
        call_data: "0xe9ae5c530100000000000000000000000000000000000000000000000000000000000000".into(),
        account_gas_limits: "0x00000000000000000000000000030d40000000000000000000000000002dc6c0".into(),
        pre_verification_gas: "0x00000000000000000000000000000000000000000000000000000000000186a0".into(),
        gas_fees: "0x000000000000000000000000003b9aca00000000000000000000000077359400".into(),
        paymaster_and_data: "0x2222222222222222222222222222222222222222000000000000000000000000000186a000000000000000000000000000000000".into(),
    }
}

#[test]
fn user_op_hash_matches_the_entry_point() {
    // EntryPoint 0.7's getUserOpHash for the same operation, read from Base
    // Sepolia (`cast call 0x0000000071727De22E5E9d8BAf0edAc6f37da032
    // "getUserOpHash(...)"`, 28 December 2026).
    let h = evm::user_op_hash(&sample_op(), 84532).unwrap();
    assert_eq!(hex::encode(h), "8986d76ab8e1a82acbe9432ac3da78581356e79905ff031ba94e01705f0ab631");
    // The chain ID is part of the hash.
    assert_ne!(evm::user_op_hash(&sample_op(), 10143).unwrap(), h);
}

#[test]
fn evm_address_from_the_public_key() {
    // Anvil's first test key (public): `cast wallet public-key` and `address`.
    let pk = hex::decode("8318535b54105d4a7aae60c08fc45f9687181b4fdfc625bd1a753fa7397fed753547f11ca8696646f2f3acb08e31016afac23e630c5d11f59f61fef57b0d2aa5").unwrap();
    assert_eq!(hex::encode(evm::address(&pk).unwrap()), "f39fd6e51aad88f6f4ce6ab8827279cfffb92266");
    assert!(evm::address(&pk[1..]).is_err());
}

#[test]
fn only_session_operations_are_signed() {
    let refused = |f: &dyn Fn(&mut evm::UserOp), chain: u64| {
        let mut op = sample_op();
        f(&mut op);
        evm::user_op_hash(&op, chain).unwrap_err()
    };
    assert!(refused(&|_| {}, 1).contains("not one Marvii signs for"));
    // The root validator's nonce (type 0x00), and Kernel's enable mode.
    assert!(refused(&|o| o.nonce.replace_range(2..6, "0000"), 84532).contains("permission"));
    assert!(refused(&|o| o.nonce.replace_range(2..6, "0102"), 84532).contains("permission"));
    assert!(refused(&|o| o.init_code = "0x5de4839a76cf55d0c90e2061ef4386d962e15ae3".into(), 84532).contains("deploys"));
    assert!(refused(&|o| o.call_data = "0x8dd7712f00".into(), 84532).contains("execute"));
    assert!(refused(&|o| o.call_data = "0x".into(), 84532).contains("execute"));
    assert!(refused(&|o| o.paymaster_and_data = "0x".into(), 84532).contains("sponsored"));
    assert!(refused(&|o| o.sender = "0x11".into(), 84532).contains("20 bytes"));
    assert!(refused(&|o| o.gas_fees = "0x00".into(), 84532).contains("32 bytes"));
    assert!(refused(&|o| o.call_data = "e9ae5c53".into(), 84532).contains("0x"));
    // No paymaster but no fee either (Tempo): signed.
    let mut tempo = sample_op();
    tempo.paymaster_and_data = "0x".into();
    tempo.gas_fees = format!("0x{}{}", "00".repeat(15) + "01", "00".repeat(16));
    assert!(evm::user_op_hash(&tempo, 42431).is_ok());
    // Fields the operation doesn't have are refused.
    let extra: Result<evm::UserOp, _> = serde_json::from_value(serde_json::json!({
        "sender": "0x", "nonce": "0x", "initCode": "0x", "callData": "0x", "accountGasLimits": "0x",
        "preVerificationGas": "0x", "gasFees": "0x", "paymasterAndData": "0x", "signature": "0x"
    }));
    assert!(extra.is_err());
}

#[test]
fn kernel_signature_format() {
    let mut sig = vec![7u8; 64];
    sig.push(1);
    let k = evm::kernel_signature(&sig).unwrap();
    assert_eq!(k.len(), 66);
    assert_eq!((k[0], k[65]), (0xff, 28));
    sig[64] = 27;
    assert!(evm::kernel_signature(&sig).is_err());
}
