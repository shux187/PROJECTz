//! The `merkle-lab` command, run as a user would: build, prove, verify, and the exit codes.

use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

fn dir(name: &str) -> PathBuf {
    let dir = Path::new(env!("CARGO_TARGET_TMPDIR")).join(name);
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn run(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_merkle-lab"))
        .args(args)
        .output()
        .unwrap()
}

fn stdout(out: &Output) -> String {
    String::from_utf8(out.stdout.clone()).unwrap()
}

fn path(p: &Path) -> &str {
    p.to_str().unwrap()
}

/// Proves leaf `index` of the `scheme` tree, passing `extra` to `prove`, checks the proof, then
/// checks a copy with `from` changed to `to`.
fn round_trip(scheme: &str, extra: &[&str], leaves: &Path, index: &str, from: &str, to: &str) {
    let dir = leaves.parent().unwrap();
    let mut prove = vec![scheme, "prove", path(leaves), "--index", index];
    prove.extend(extra);
    let out = run(&prove);
    assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
    let proof = dir.join("proof.json");
    fs::write(&proof, &out.stdout).unwrap();

    let out = run(&[scheme, "verify", path(&proof)]);
    assert_eq!(out.status.code(), Some(0));
    assert_eq!(stdout(&out).trim(), "valid");

    let text = stdout(&run(&prove));
    assert!(text.contains(from), "{from} isn't in {text}");
    let bad = dir.join("bad.json");
    fs::write(&bad, text.replacen(from, to, 1)).unwrap();
    let out = run(&[scheme, "verify", path(&bad)]);
    assert_eq!(out.status.code(), Some(1));
    assert_eq!(stdout(&out).trim(), "invalid");
}

#[test]
fn bitcoin_block_100000() {
    let d = dir("bitcoin");
    let leaves = d.join("txids.txt");
    // Block 100,000's transactions, as explorers show them. These are public txids.
    fs::write(
        &leaves,
        "# block 100000\n\
         8c14f0db3df150123e6f3dbbf30f8b955a8249b62ac1d1ff16284aefa3d06d87\n\
         fff2525b8931402dd09222c50775608f75787bd2b87e56995a7bdd30f79702c4\n\
         6359f0868171b1d194cbee1af2f16ea598ae8fad666d9b012c8ed2b79a236ec4\n\
         e9a66845e05d5abc0ad04ec80f774a7e585c6e8db975962d069a522137b80c1d\n",
    )
    .unwrap();
    let out = run(&["bitcoin", "root", path(&leaves)]);
    assert!(out.status.success());
    let json: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
    assert_eq!(
        json["root"],
        "f3e94742aca4b5ef85488dc37c06c3282295ffec960994b2c0d5ac2a25a95766"
    );
    assert_eq!(json["mutated"], false);
    round_trip("bitcoin", &[], &leaves, "2", "\"index\": 2", "\"index\": 3");
}

#[test]
fn bitcoin_root_reports_the_duplication() {
    let d = dir("bitcoin-mutated");
    let leaves = d.join("txids.txt");
    let a = "11".repeat(32);
    let b = "22".repeat(32);
    let c = "33".repeat(32);
    fs::write(&leaves, format!("{a}\n{b}\n{c}\n{c}\n")).unwrap();
    let json: serde_json::Value =
        serde_json::from_slice(&run(&["bitcoin", "root", path(&leaves)]).stdout).unwrap();
    assert_eq!(json["mutated"], true);
    fs::write(&leaves, format!("{a}\n{b}\n{c}\n")).unwrap();
    let honest: serde_json::Value =
        serde_json::from_slice(&run(&["bitcoin", "root", path(&leaves)]).stdout).unwrap();
    assert_eq!(honest["mutated"], false);
    assert_eq!(honest["root"], json["root"]);
}

#[test]
fn ct_inclusion_and_consistency() {
    let d = dir("ct");
    let leaves = d.join("leaves.txt");
    fs::write(
        &leaves,
        "0x\n00\n10\n2021\n3031\n40414243\n5051525354555657\n606162636465666768696a6b6c6d6e6f\n",
    )
    .unwrap();
    let json: serde_json::Value =
        serde_json::from_slice(&run(&["ct", "root", path(&leaves)]).stdout).unwrap();
    // RFC 6962's reference root for these eight leaves.
    assert_eq!(
        json["root"],
        "5dc9da79a70659a9ad559cb701ded9a2ab9d823aad2f4960cfe370eff4604328"
    );
    assert_eq!(json["tree_size"], 8);
    round_trip(
        "ct",
        &[],
        &leaves,
        "6",
        "\"leaf\": \"5051525354555657\"",
        "\"leaf\": \"5051525354555658\"",
    );

    let out = run(&["ct", "consistency", path(&leaves), "--first", "3"]);
    assert!(out.status.success());
    let proof = d.join("consistency.json");
    fs::write(&proof, &out.stdout).unwrap();
    let out = run(&["ct", "verify-consistency", path(&proof)]);
    assert_eq!(out.status.code(), Some(0));
    let text = fs::read_to_string(&proof)
        .unwrap()
        .replace("\"first_size\": 3", "\"first_size\": 2");
    fs::write(&proof, text).unwrap();
    assert_eq!(
        run(&["ct", "verify-consistency", path(&proof)]).status.code(),
        Some(1)
    );
    assert_eq!(
        run(&["ct", "consistency", path(&leaves), "--first", "9"])
            .status
            .code(),
        Some(2)
    );
}

#[test]
fn an_openzeppelin_airdrop() {
    let d = dir("oz");
    let leaves = d.join("airdrop.csv");
    fs::write(
        &leaves,
        "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed, 5000000000000000000\n\
         0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359, 2500000000000000000\n\
         0xdbF03B407c01E7cD3CBea99509d93f8DDDC8C6FB, 0\n",
    )
    .unwrap();
    let out = run(&["oz", "root", path(&leaves), "--types", "address,uint256"]);
    assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
    let json: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
    assert_eq!(json["leaves"].as_array().unwrap().len(), 3);
    round_trip(
        "oz",
        &["--types", "address,uint256"],
        &leaves,
        "1",
        "\"2500000000000000000\"",
        "\"2500000000000000001\"",
    );
}

#[test]
fn bad_input_exits_with_2() {
    let d = dir("bad");
    let leaves = d.join("leaves.txt");
    fs::write(&leaves, "not hex\n").unwrap();
    for args in [
        vec!["bitcoin", "root", path(&leaves)],
        vec!["ct", "root", path(&leaves)],
        vec!["oz", "root", path(&leaves), "--types", "uint256"],
        vec!["bitcoin", "verify", path(&leaves)],
        vec!["ct", "verify", "missing-file.json"],
    ] {
        let out = run(&args);
        assert_eq!(out.status.code(), Some(2), "{args:?}");
        assert!(
            String::from_utf8_lossy(&out.stderr).starts_with("merkle-lab: "),
            "{args:?}"
        );
    }
    fs::write(&leaves, "# only a comment\n\n").unwrap();
    assert_eq!(run(&["ct", "root", path(&leaves)]).status.code(), Some(2));
    fs::write(&leaves, format!("{}\n", "ab".repeat(32))).unwrap();
    assert_eq!(
        run(&["bitcoin", "prove", path(&leaves), "--index", "1"])
            .status
            .code(),
        Some(2)
    );
    fs::write(&leaves, "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed\n").unwrap();
    assert_eq!(
        run(&["oz", "root", path(&leaves), "--types", "address,uint256"])
            .status
            .code(),
        Some(2)
    );
    // A proof with an extra field is refused, so one kind of proof can't pass for another.
    let proof = d.join("proof.json");
    fs::write(
        &proof,
        r#"{"txid":"00","index":0,"siblings":[],"root":"00","extra":1}"#,
    )
    .unwrap();
    assert_eq!(run(&["bitcoin", "verify", path(&proof)]).status.code(), Some(2));
}

#[test]
fn leaves_can_come_from_standard_input() {
    let mut child = Command::new(env!("CARGO_BIN_EXE_merkle-lab"))
        .args(["ct", "root", "-"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(b"0x\n00\n").unwrap();
    let out = child.wait_with_output().unwrap();
    assert!(out.status.success());
    let json: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
    // RFC 6962's reference root for its first two leaves.
    assert_eq!(
        json["root"],
        "fac54203e7cc696cf0dfcb42c92a1d9dbaf70ad9e621f4bd8d98662f00e3c125"
    );
}

#[test]
fn a_proof_whose_hashes_dont_parse_exits_with_2() {
    let d = dir("bad-hashes");
    let proof = d.join("proof.json");
    fs::write(&proof, r#"{"txid":"00","index":0,"siblings":["00"],"root":"00"}"#).unwrap();
    assert_eq!(run(&["bitcoin", "verify", path(&proof)]).status.code(), Some(2));
    let short = "11".repeat(32);
    fs::write(
        &proof,
        format!(r#"{{"txid":"{short}","index":0,"siblings":["00"],"root":"{short}"}}"#),
    )
    .unwrap();
    assert_eq!(run(&["bitcoin", "verify", path(&proof)]).status.code(), Some(2));
    fs::write(
        &proof,
        format!(r#"{{"types":["bool"],"value":["true"],"proof":["0x00"],"root":"0x{short}"}}"#),
    )
    .unwrap();
    assert_eq!(run(&["oz", "verify", path(&proof)]).status.code(), Some(2));
}
