//! The `treasury` command, run as a user runs it: its errors with no ledger, and with XRPLD_URL set
//! to a standalone xrpld, a treasury set up, a payment proposed, signed by two signers, short of
//! the quorum and then not, and sent.

use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::time::Duration;

use serde_json::json;
use treasury::ledger::{Ledger, Wallet};

const GENESIS_SEED: &str = "snoPBrXtMeMyMHUVTgbuqAfg1SUTb";

fn treasury(dir: &Path, seed: Option<&str>, url: &str, args: &[&str]) -> Output {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_treasury"));
    cmd.current_dir(dir)
        .args(args)
        .env("XRPL_URL", url)
        .env_remove("XRPL_SEED");
    if let Some(s) = seed {
        cmd.env("XRPL_SEED", s);
    }
    cmd.output().unwrap()
}

fn text(o: &Output) -> String {
    format!(
        "{}{}",
        String::from_utf8_lossy(&o.stdout),
        String::from_utf8_lossy(&o.stderr)
    )
}

fn scratch(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("treasury-cli-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

#[test]
fn errors_without_a_ledger() {
    let dir = scratch("errors");
    let url = "http://127.0.0.1:9";
    let help = treasury(&dir, None, url, &["--help"]);
    assert!(help.status.success() && text(&help).contains("Seeds are read only from XRPL_SEED"));
    let cases: [(&[&str], Option<&str>, i32, &str); 8] = [
        (&["propose"], None, 2, "--treasury"),
        (&["setup", "--quorum", "1"], None, 2, "--signer"),
        (
            &[
                "setup",
                "--signer",
                "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY:1",
                "--quorum",
                "1",
            ],
            None,
            1,
            "XRPL_SEED must hold the seed",
        ),
        (
            &["setup", "--signer", "rBad:1", "--quorum", "1"],
            Some(GENESIS_SEED),
            1,
            "\"rBad\" isn't an address",
        ),
        (
            &[
                "setup",
                "--signer",
                "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY:1",
                "--quorum",
                "2",
            ],
            Some(GENESIS_SEED),
            1,
            "can't be reached",
        ),
        (
            &["sign", "missing.json"],
            Some(GENESIS_SEED),
            1,
            "missing.json",
        ),
        (&["show", "--treasury", "rBad"], None, 1, "isn't an address"),
        (
            &["show", "--treasury", "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY"],
            None,
            1,
            "ledger",
        ),
    ];
    for (args, seed, code, want) in cases {
        let o = treasury(&dir, seed, url, args);
        assert_eq!(o.status.code(), Some(code), "{args:?}: {}", text(&o));
        assert!(text(&o).contains(want), "{args:?}: {}", text(&o));
    }
    // A plan with no --send signs and sends nothing, and needs no ledger.
    let plan = treasury(
        &dir,
        Some(GENESIS_SEED),
        url,
        &[
            "setup",
            "--signer",
            "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY:1",
            "--quorum",
            "1",
            "--tickets",
            "2",
            "--disable-master",
        ],
    );
    let out = text(&plan);
    assert!(plan.status.success(), "{out}");
    assert!(
        out.contains("1. set the signer list")
            && out.contains("3. disable the master key")
            && out.contains("Not sent."),
        "{out}"
    );
    // A file that isn't a proposal isn't signed.
    std::fs::write(dir.join("bad.json"), "{\"transaction\": {}}").unwrap();
    let o = treasury(&dir, Some(GENESIS_SEED), url, &["sign", "bad.json"]);
    assert_eq!(o.status.code(), Some(1), "{}", text(&o));
}

#[test]
fn a_payment_from_proposal_to_ledger() {
    let Some(url) = std::env::var("XRPLD_URL").ok().filter(|u| !u.is_empty()) else {
        return;
    };
    let l =
        Ledger::new(&url, true).with_polling(Duration::from_millis(100), Duration::from_secs(60));
    let genesis = Wallet::from_seed(GENESIS_SEED).unwrap();
    let mut seeds = Vec::new();
    for xrp in [1_000u64, 20, 20, 20] {
        let seed = l.call("wallet_propose", json!({})).unwrap()["master_seed"]
            .as_str()
            .unwrap()
            .to_string();
        let w = Wallet::from_seed(&seed).unwrap();
        l.submit(&genesis, json!({ "TransactionType": "Payment", "Destination": w.address, "Amount": (xrp * 1_000_000).to_string() })).unwrap();
        seeds.push((w.address, seed));
    }
    let [(t, t_seed), (a, a_seed), (b, b_seed), (payee, _)] = &seeds[..] else {
        unreachable!()
    };
    let dir = scratch("payment");
    let run = |seed: Option<&str>, args: &[&str]| {
        let o = treasury(&dir, seed, &url, args);
        (o.status.code(), text(&o))
    };
    let (code, out) = run(
        Some(t_seed),
        &[
            "--standalone",
            "setup",
            "--signer",
            &format!("{a}:2"),
            "--signer",
            &format!("{b}:1"),
            "--quorum",
            "3",
            "--tickets",
            "2",
            "--disable-master",
            "--send",
        ],
    );
    assert_eq!(code, Some(0), "{out}");
    assert!(
        out.contains("master key disabled: only the signers can sign")
            && out.contains("quorum     3 of 3"),
        "{out}"
    );
    let (code, out) = run(
        None,
        &[
            "propose",
            "--treasury",
            t,
            "--pay",
            "2.5",
            "--to",
            payee,
            "--out",
            "pay.json",
        ],
    );
    assert_eq!(code, Some(0), "{out}");
    assert!(out.contains(&format!("pay 2.5 XRP to {payee}")), "{out}");
    // A second proposal takes the other ticket.
    let (code, out) = run(
        None,
        &[
            "propose",
            "--treasury",
            t,
            "--tickets",
            "5",
            "--out",
            "more.json",
        ],
    );
    assert_eq!(code, Some(0), "{out}");
    let (_, out) = run(
        None,
        &[
            "propose",
            "--treasury",
            t,
            "--pay",
            "1",
            "--to",
            payee,
            "--out",
            "third.json",
        ],
    );
    assert!(out.contains("every ticket is taken"), "{out}");
    // a alone weighs 2 of 3.
    let (code, out) = run(Some(a_seed), &["sign", "pay.json"]);
    assert_eq!(code, Some(0), "{out}");
    let (code, out) = run(None, &["status", "pay.json"]);
    assert_eq!(code, Some(1), "{out}");
    assert!(
        out.contains("weight     2 of the 3 needed: 1 more"),
        "{out}"
    );
    let (code, out) = run(None, &["--standalone", "submit", "pay.json", "--send"]);
    assert_eq!(code, Some(1), "{out}");
    assert!(out.contains("short of the quorum of 3"), "{out}");
    // b's signature makes 3, and signing again replaces, not adds.
    run(Some(b_seed), &["sign", "pay.json"]);
    run(Some(b_seed), &["sign", "pay.json"]);
    let (code, out) = run(None, &["status", "pay.json"]);
    assert_eq!(code, Some(0), "{out}");
    assert!(out.contains("ready to submit"), "{out}");
    // A proposal is never written over, and a failed write leaves nothing behind.
    let before = std::fs::read(dir.join("pay.json")).unwrap();
    let parsed: serde_json::Value = serde_json::from_slice(&before).unwrap();
    let ticket = parsed["transaction"]["TicketSequence"].to_string();
    let (code, out) = run(
        None,
        &[
            "propose",
            "--treasury",
            t,
            "--pay",
            "9",
            "--to",
            payee,
            "--ticket",
            &ticket,
            "--out",
            "pay.json",
        ],
    );
    assert_eq!(code, Some(1), "{out}");
    assert_eq!(std::fs::read(dir.join("pay.json")).unwrap(), before);
    assert!(!dir.join("pay.json.part").exists());
    // A signature of another proposal doesn't count, and status and submit agree the file isn't
    // ready until it's removed.
    run(Some(a_seed), &["sign", "more.json"]);
    let mut file: serde_json::Value =
        serde_json::from_slice(&std::fs::read(dir.join("more.json")).unwrap()).unwrap();
    let stale = file["signatures"][0].take();
    file = serde_json::from_slice(&before).unwrap();
    file["signatures"].as_array_mut().unwrap().push(stale);
    std::fs::write(dir.join("stale.json"), file.to_string()).unwrap();
    let (code, out) = run(None, &["status", "stale.json"]);
    assert_eq!(code, Some(1), "{out}");
    assert!(
        out.contains("it has changed since") && out.contains("Not ready"),
        "{out}"
    );
    let (code, out) = run(None, &["submit", "stale.json"]);
    assert_eq!(code, Some(1), "{out}");
    assert!(out.contains("it has changed since"), "{out}");
    std::fs::remove_file(dir.join("stale.json")).unwrap();
    // A fee too low for the signatures is refused before anything is sent, even signed.
    file = serde_json::from_slice(&before).unwrap();
    file["transaction"]["Fee"] = json!("10");
    file["signatures"] = json!([]);
    std::fs::write(dir.join("cheap.json"), file.to_string()).unwrap();
    run(Some(a_seed), &["sign", "cheap.json"]);
    run(Some(b_seed), &["sign", "cheap.json"]);
    let (code, out) = run(None, &["submit", "cheap.json"]);
    assert_eq!(code, Some(1), "{out}");
    assert!(
        out.contains("pays a fee of 10 drops, and 2 signatures need 30"),
        "{out}"
    );
    std::fs::remove_file(dir.join("cheap.json")).unwrap();
    let (code, out) = run(None, &["submit", "pay.json"]);
    assert!(code == Some(0) && out.contains("Not sent."), "{out}");
    let (code, out) = run(None, &["--standalone", "submit", "pay.json", "--send"]);
    assert_eq!(code, Some(0), "{out}");
    assert!(out.contains("validated  in ledger"), "{out}");
    // Sent once, it can't be sent again: its ticket is gone.
    let (code, out) = run(None, &["--standalone", "submit", "pay.json", "--send"]);
    assert_eq!(code, Some(1), "{out}");
    assert!(out.contains("no longer has ticket"), "{out}");
    let (code, out) = run(None, &["show", "--treasury", t]);
    assert!(code == Some(0) && out.contains("tickets    "), "{out}");
    let _ = std::fs::remove_dir_all(&dir);
}
