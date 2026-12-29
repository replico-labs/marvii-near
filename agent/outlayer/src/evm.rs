//! EVM session operations: the module's secp256k1 key is the ECDSA signer of
//! a Kernel permission whose policy is Marvii's `VenuePolicy`
//! (`contracts/`). The policy checks every call, cap and recipient on-chain;
//! this decides only which operations the key will sign at all.
//!
//! The key never signs a digest it's handed: it computes EntryPoint 0.7's
//! UserOperation hash itself from the operation's fields, so a signature is
//! only ever a signature over a session UserOperation on a listed chain, never
//! a transaction, a permit or a message. Refused before signing:
//! - a chain that isn't one of Marvii's testnets;
//! - a nonce that isn't a Kernel permission's (mode 0x00, type 0x02), so the
//!   signature can't be used as the account's root validator or in Kernel's
//!   enable mode, where a session would carry its own install;
//! - an operation that deploys an account (`initCode`): only the passkey does;
//! - calls other than Kernel's `execute`;
//! - an operation that would pay its own gas (the policy refuses it too).

use sha3::{Digest, Keccak256};

/// EntryPoint v0.7, the same address on every chain
/// (`contracts/vendor-addresses.json`, checked on all ten testnets).
pub const ENTRY_POINT: [u8; 20] = hex_literal("0000000071727de22e5e9d8baf0edac6f37da032");
/// Kernel's `execute(bytes32,bytes)`.
pub const EXECUTE: [u8; 4] = [0xe9, 0xae, 0x5c, 0x53];
/// Base Sepolia, Ethereum Sepolia, Arbitrum Sepolia, OP Sepolia, BNB testnet,
/// Polygon Amoy, Avalanche Fuji, Monad testnet, HyperEVM testnet, Tempo
/// Moderato.
pub const CHAINS: [u64; 10] = [84532, 11155111, 421614, 11155420, 97, 80002, 43113, 10143, 998, 42431];
/// The largest call data accepted (a batch of a dozen venue calls fits).
const MAX_CALL_DATA: usize = 32 * 1024;

const fn hex_literal(s: &str) -> [u8; 20] {
    let b = s.as_bytes();
    let mut out = [0u8; 20];
    let mut i = 0;
    while i < 20 {
        out[i] = (nibble(b[2 * i]) << 4) | nibble(b[2 * i + 1]);
        i += 1;
    }
    out
}

const fn nibble(c: u8) -> u8 {
    match c {
        b'0'..=b'9' => c - b'0',
        b'a'..=b'f' => c - b'a' + 10,
        _ => panic!("bad hex"),
    }
}

/// A PackedUserOperation for EntryPoint 0.7, without its signature. Every
/// field is 0x-prefixed hex; the fixed-size ones must have exactly their size.
#[derive(Debug, Clone, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct UserOp {
    pub sender: String,
    pub nonce: String,
    pub init_code: String,
    pub call_data: String,
    pub account_gas_limits: String,
    pub pre_verification_gas: String,
    pub gas_fees: String,
    pub paymaster_and_data: String,
}

fn bytes(field: &str, s: &str) -> Result<Vec<u8>, String> {
    let h = s.strip_prefix("0x").ok_or(format!("{field} must start with 0x"))?;
    hex::decode(h).map_err(|_| format!("{field} is not hex"))
}

fn fixed<const N: usize>(field: &str, s: &str) -> Result<[u8; N], String> {
    bytes(field, s)?.try_into().map_err(|_| format!("{field} must be {N} bytes"))
}

fn keccak(b: &[u8]) -> [u8; 32] {
    Keccak256::digest(b).into()
}

fn word_address(a: &[u8; 20]) -> [u8; 32] {
    let mut w = [0u8; 32];
    w[12..].copy_from_slice(a);
    w
}

/// The address of a secp256k1 key given as OutLayer returns it: 64 bytes,
/// `x ‖ y`.
pub fn address(public_key: &[u8]) -> Result<[u8; 20], String> {
    if public_key.len() != 64 {
        return Err("a secp256k1 public key is 64 bytes".into());
    }
    Ok(keccak(public_key)[12..].try_into().unwrap())
}

/// Checks the operation and returns EntryPoint 0.7's `getUserOpHash` for it.
pub fn user_op_hash(op: &UserOp, chain_id: u64) -> Result<[u8; 32], String> {
    if !CHAINS.contains(&chain_id) {
        return Err(format!("chain {chain_id} is not one Marvii signs for"));
    }
    let sender: [u8; 20] = fixed("sender", &op.sender)?;
    let nonce: [u8; 32] = fixed("nonce", &op.nonce)?;
    let init_code = bytes("initCode", &op.init_code)?;
    let call_data = bytes("callData", &op.call_data)?;
    let account_gas_limits: [u8; 32] = fixed("accountGasLimits", &op.account_gas_limits)?;
    let pre_verification_gas: [u8; 32] = fixed("preVerificationGas", &op.pre_verification_gas)?;
    let gas_fees: [u8; 32] = fixed("gasFees", &op.gas_fees)?;
    let paymaster_and_data = bytes("paymasterAndData", &op.paymaster_and_data)?;

    // Kernel's nonce key: mode (byte 0), validation type (byte 1), then the
    // permission ID. 0x00 is the default mode; 0x02 is a permission.
    if nonce[0] != 0x00 || nonce[1] != 0x02 {
        return Err("the nonce must be a Kernel permission's, in the default mode".into());
    }
    if !init_code.is_empty() {
        return Err("a session never deploys the account".into());
    }
    if call_data.len() < 4 || call_data[..4] != EXECUTE {
        return Err("a session calls only Kernel's execute".into());
    }
    if call_data.len() > MAX_CALL_DATA {
        return Err("call data too large".into());
    }
    if paymaster_and_data.len() < 20 && gas_fees[16..].iter().any(|b| *b != 0) {
        return Err("a session operation is sponsored or offers no fee".into());
    }

    let mut packed = Vec::with_capacity(8 * 32);
    packed.extend_from_slice(&word_address(&sender));
    packed.extend_from_slice(&nonce);
    packed.extend_from_slice(&keccak(&init_code));
    packed.extend_from_slice(&keccak(&call_data));
    packed.extend_from_slice(&account_gas_limits);
    packed.extend_from_slice(&pre_verification_gas);
    packed.extend_from_slice(&gas_fees);
    packed.extend_from_slice(&keccak(&paymaster_and_data));

    let mut outer = Vec::with_capacity(3 * 32);
    outer.extend_from_slice(&keccak(&packed));
    outer.extend_from_slice(&word_address(&ENTRY_POINT));
    let mut chain = [0u8; 32];
    chain[24..].copy_from_slice(&chain_id.to_be_bytes());
    outer.extend_from_slice(&chain);
    Ok(keccak(&outer))
}

/// The signature Kernel's permission validator takes for a policy with no
/// signature of its own: 0xff, then the ECDSA signer's `r ‖ s ‖ v` with `v`
/// 27 or 28. OutLayer returns `v` as 0 or 1.
pub fn kernel_signature(sig: &[u8]) -> Result<Vec<u8>, String> {
    if sig.len() != 65 || sig[64] > 1 {
        return Err("unexpected secp256k1 signature".into());
    }
    let mut out = Vec::with_capacity(66);
    out.push(0xff);
    out.extend_from_slice(&sig[..64]);
    out.push(sig[64] + 27);
    Ok(out)
}
