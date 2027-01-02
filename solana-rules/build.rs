// The pause holder is fixed when the program is built: MARVII_PAUSE_HOLDER,
// a base58 Solana address (the multisig on mainnet). No default.
fn main() {
    println!("cargo:rerun-if-env-changed=MARVII_PAUSE_HOLDER");
    let s = std::env::var("MARVII_PAUSE_HOLDER").expect("set MARVII_PAUSE_HOLDER to the pause holder's Solana address");
    let b = bs58::decode(s.trim()).into_vec().expect("MARVII_PAUSE_HOLDER is not base58");
    assert_eq!(b.len(), 32, "MARVII_PAUSE_HOLDER must be a 32-byte address");
    let out = std::path::Path::new(&std::env::var("OUT_DIR").unwrap()).join("holder.rs");
    std::fs::write(out, format!("pub const PAUSE_HOLDER: [u8; 32] = {:?};\n", b)).unwrap();
}
