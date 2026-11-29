//! Makes the accounts for trying `treasury` on xrpld in standalone mode: a treasury, four signers,
//! two with Ed25519 keys and two with secp256k1, and an account to pay. Their seeds go to a new file
//! only its owner can read, one "role address seed" a line.
//!
//!   cargo run --example stage -- http://127.0.0.1:5005 accounts.seeds
//!
//! The server makes the secp256k1 keys, with its admin-only wallet_propose, and the accounts are
//! funded from a standalone ledger's genesis account. That's only safe on a test server, so it
//! refuses any server that isn't in standalone mode.

use std::io::Write;
use std::time::Duration;

use serde_json::json;
use treasury::ledger::{Ledger, Wallet};

/// The documented seed of a standalone ledger's genesis account, which exists only there.
const GENESIS_SEED: &str = "snoPBrXtMeMyMHUVTgbuqAfg1SUTb";

fn main() {
    let mut args = std::env::args().skip(1);
    let url = args
        .next()
        .unwrap_or_else(|| "http://127.0.0.1:5005".into());
    let file = args.next().unwrap_or_else(|| "accounts.seeds".into());
    if let Err(e) = stage(&url, &file) {
        eprintln!("stage: {e}");
        std::process::exit(1);
    }
}

fn stage(url: &str, file: &str) -> Result<(), String> {
    let l =
        Ledger::new(url, true).with_polling(Duration::from_millis(100), Duration::from_secs(60));
    // Only a standalone server closes a ledger when asked.
    l.accept()
        .map_err(|e| format!("this needs xrpld in standalone mode: {e}"))?;
    let genesis = Wallet::from_seed(GENESIS_SEED).map_err(|e| e.to_string())?;
    let mut out = String::new();
    for (role, ed25519, xrp) in [
        ("treasury", false, 1_000u64),
        ("alice", false, 20),
        ("bob", true, 20),
        ("carol", false, 20),
        ("dave", true, 20),
        ("payee", false, 20),
    ] {
        let made = l
            .call(
                "wallet_propose",
                json!({ "key_type": if ed25519 { "ed25519" } else { "secp256k1" } }),
            )
            .map_err(|e| e.to_string())?;
        let seed = made["master_seed"]
            .as_str()
            .ok_or("wallet_propose gave no seed")?
            .to_string();
        let w = Wallet::from_seed(&seed).map_err(|e| e.to_string())?;
        l.submit(&genesis, json!({ "TransactionType": "Payment", "Destination": w.address, "Amount": (xrp * 1_000_000).to_string() }))
            .map_err(|e| e.to_string())?;
        println!(
            "{role:<10} {}{}",
            w.address,
            if ed25519 { ", with an Ed25519 key" } else { "" }
        );
        out.push_str(&format!("{role} {} {seed}\n", w.address));
    }
    let mut f = new_secret_file(file)?;
    f.write_all(out.as_bytes()).map_err(|e| e.to_string())?;
    println!("Their seeds are in {file}.");
    Ok(())
}

/// A new file only its owner can read.
fn new_secret_file(path: &str) -> Result<std::fs::File, String> {
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(path).map_err(|e| format!("{path}: {e}"))
}
