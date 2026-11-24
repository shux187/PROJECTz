//! `merkle-lab`: builds the three trees from a file of leaves, writes proofs as JSON, and checks
//! them. `verify` exits with 0 for a valid proof, 1 for an invalid one, and 2 for bad input.

use std::fs;
use std::io::{self, Read, Write};
use std::process::ExitCode;

use clap::{Parser, Subcommand};
use serde::{Deserialize, Serialize};

use merkle_lab::hash::{self, Hash};
use merkle_lab::{bitcoin, openzeppelin as oz, rfc6962};

#[derive(Parser)]
#[command(
    name = "merkle-lab",
    version,
    about = "Builds Bitcoin, Certificate Transparency and OpenZeppelin Merkle trees, and makes and checks their proofs.",
    after_help = "LEAVES is a file with one leaf per line, or - for standard input. Blank lines and lines starting with # are skipped."
)]
struct Cli {
    #[command(subcommand)]
    scheme: Scheme,
}

#[derive(Subcommand)]
enum Scheme {
    /// Bitcoin's block tree. A leaf is a txid, as block explorers show it.
    Bitcoin {
        #[command(subcommand)]
        command: BitcoinCommand,
    },
    /// Certificate Transparency's tree, from RFC 6962. A leaf is its data in hex; 0x alone is no data.
    Ct {
        #[command(subcommand)]
        command: CtCommand,
    },
    /// OpenZeppelin's standard Merkle tree. A leaf is its values, separated by commas.
    Oz {
        #[command(subcommand)]
        command: OzCommand,
    },
}

#[derive(Subcommand)]
enum BitcoinCommand {
    /// Prints the root, and whether the txids show the CVE-2012-2459 duplication.
    Root { leaves: String },
    /// Writes the proof for the txid at --index.
    Prove {
        leaves: String,
        #[arg(long)]
        index: usize,
    },
    /// Checks a proof that `prove` wrote.
    Verify { proof: String },
}

#[derive(Subcommand)]
enum CtCommand {
    /// Prints the root.
    Root { leaves: String },
    /// Writes the inclusion proof for the leaf at --index.
    Prove {
        leaves: String,
        #[arg(long)]
        index: usize,
    },
    /// Checks an inclusion proof that `prove` wrote.
    Verify { proof: String },
    /// Writes the proof that the tree of the first --first leaves is the start of this one.
    Consistency {
        leaves: String,
        #[arg(long)]
        first: usize,
    },
    /// Checks a consistency proof that `consistency` wrote.
    VerifyConsistency { proof: String },
}

#[derive(Subcommand)]
enum OzCommand {
    /// Prints the root, and each leaf's hash and place in the tree.
    Root {
        leaves: String,
        /// The leaf's Solidity types, such as address,uint256.
        #[arg(long)]
        types: String,
    },
    /// Writes the proof for the leaf given --index-th, counting from 0 in the file's order.
    Prove {
        leaves: String,
        #[arg(long)]
        types: String,
        #[arg(long)]
        index: usize,
    },
    /// Checks a proof that `prove` wrote.
    Verify { proof: String },
}

/// A Bitcoin proof. Every hash is in the reversed order block explorers show.
#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct BitcoinProof {
    txid: String,
    index: usize,
    siblings: Vec<String>,
    root: String,
}

/// A Certificate Transparency inclusion proof.
#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct CtInclusion {
    leaf: String,
    index: u64,
    tree_size: u64,
    proof: Vec<String>,
    root: String,
}

/// A Certificate Transparency consistency proof.
#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct CtConsistency {
    first_size: u64,
    first_root: String,
    second_size: u64,
    second_root: String,
    proof: Vec<String>,
}

/// An OpenZeppelin proof, in the form `MerkleProof.verify` takes.
#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct OzProof {
    types: Vec<String>,
    value: Vec<String>,
    proof: Vec<String>,
    root: String,
}

#[derive(Serialize)]
struct OzLeaf {
    value: Vec<String>,
    hash: String,
    tree_index: usize,
}

/// What a command found: output to print, and whether a check passed.
enum Outcome {
    Print(String),
    Checked(bool),
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let result = run(cli).and_then(|outcome| {
        let (text, code) = match outcome {
            Outcome::Print(text) => (text, ExitCode::SUCCESS),
            Outcome::Checked(true) => ("valid".to_string(), ExitCode::SUCCESS),
            Outcome::Checked(false) => ("invalid".to_string(), ExitCode::from(1)),
        };
        writeln!(io::stdout().lock(), "{text}").map_err(|e| format!("can't write the output: {e}"))?;
        Ok(code)
    });
    match result {
        Ok(code) => code,
        Err(message) => {
            let _ = writeln!(io::stderr().lock(), "merkle-lab: {message}");
            ExitCode::from(2)
        }
    }
}

fn run(cli: Cli) -> Result<Outcome, String> {
    match cli.scheme {
        Scheme::Bitcoin { command } => run_bitcoin(command),
        Scheme::Ct { command } => run_ct(command),
        Scheme::Oz { command } => run_oz(command),
    }
}

fn run_bitcoin(command: BitcoinCommand) -> Result<Outcome, String> {
    match command {
        BitcoinCommand::Root { leaves } => {
            let txids = bitcoin_leaves(&leaves)?;
            let root = bitcoin::merkle_root(&txids);
            json(&serde_json::json!({
                "root": hash::to_display_hex(&root.root),
                "leaves": txids.len(),
                "mutated": root.mutated,
            }))
        }
        BitcoinCommand::Prove { leaves, index } => {
            let txids = bitcoin_leaves(&leaves)?;
            let proof = bitcoin::prove(&txids, index).ok_or_else(|| no_leaf(index, txids.len()))?;
            json(&BitcoinProof {
                txid: hash::to_display_hex(&txids[index]),
                index,
                siblings: proof.siblings.iter().map(hash::to_display_hex).collect(),
                root: hash::to_display_hex(&bitcoin::merkle_root(&txids).root),
            })
        }
        BitcoinCommand::Verify { proof } => {
            let p: BitcoinProof = read_json(&proof)?;
            let txid = hash::from_display_hex(&p.txid)?;
            let siblings = p
                .siblings
                .iter()
                .map(|s| hash::from_display_hex(s))
                .collect::<Result<Vec<_>, _>>()?;
            let root = hash::from_display_hex(&p.root)?;
            let proof = bitcoin::Proof {
                index: p.index,
                siblings,
            };
            Ok(Outcome::Checked(bitcoin::verify(&txid, &proof, &root)))
        }
    }
}

fn run_ct(command: CtCommand) -> Result<Outcome, String> {
    match command {
        CtCommand::Root { leaves } => {
            let hashes = ct_leaf_hashes(&ct_leaves(&leaves)?);
            json(&serde_json::json!({
                "root": hash::to_hex(&rfc6962::root(&hashes)),
                "tree_size": hashes.len(),
            }))
        }
        CtCommand::Prove { leaves, index } => {
            let data = ct_leaves(&leaves)?;
            let hashes = ct_leaf_hashes(&data);
            let proof =
                rfc6962::inclusion_proof(&hashes, index).ok_or_else(|| no_leaf(index, hashes.len()))?;
            json(&CtInclusion {
                leaf: hex::encode(&data[index]),
                index: index as u64,
                tree_size: hashes.len() as u64,
                proof: proof.iter().map(hash::to_hex).collect(),
                root: hash::to_hex(&rfc6962::root(&hashes)),
            })
        }
        CtCommand::Verify { proof } => {
            let p: CtInclusion = read_json(&proof)?;
            let leaf = ct_data(&p.leaf)?;
            let proof = hashes(&p.proof, hash::from_hex)?;
            let root = hash::from_hex(&p.root)?;
            let leaf_hash = rfc6962::leaf_hash(&leaf);
            Ok(Outcome::Checked(rfc6962::verify_inclusion(
                p.index,
                p.tree_size,
                &leaf_hash,
                &proof,
                &root,
            )))
        }
        CtCommand::Consistency { leaves, first } => {
            let hashes = ct_leaf_hashes(&ct_leaves(&leaves)?);
            let proof = rfc6962::consistency_proof(&hashes, first).ok_or_else(|| {
                format!(
                    "--first must be from 1 to the tree's size, {}, not {first}",
                    hashes.len()
                )
            })?;
            json(&CtConsistency {
                first_size: first as u64,
                first_root: hash::to_hex(&rfc6962::root(&hashes[..first])),
                second_size: hashes.len() as u64,
                second_root: hash::to_hex(&rfc6962::root(&hashes)),
                proof: proof.iter().map(hash::to_hex).collect(),
            })
        }
        CtCommand::VerifyConsistency { proof } => {
            let p: CtConsistency = read_json(&proof)?;
            let first_root = hash::from_hex(&p.first_root)?;
            let second_root = hash::from_hex(&p.second_root)?;
            let proof = hashes(&p.proof, hash::from_hex)?;
            Ok(Outcome::Checked(rfc6962::verify_consistency(
                p.first_size,
                p.second_size,
                &first_root,
                &second_root,
                &proof,
            )))
        }
    }
}

fn run_oz(command: OzCommand) -> Result<Outcome, String> {
    match command {
        OzCommand::Root { leaves, types } => {
            let kinds = oz::Kind::parse_list(&types)?;
            let values = oz_leaves(&leaves, &kinds)?;
            let (tree, leaf_hashes) = oz_tree(&kinds, &values)?;
            let listed: Vec<OzLeaf> = values
                .iter()
                .enumerate()
                .map(|(i, value)| OzLeaf {
                    value: value.clone(),
                    hash: oz::to_0x(&leaf_hashes[i]),
                    tree_index: tree.position(i).unwrap_or_default(),
                })
                .collect();
            json(&serde_json::json!({
                "root": oz::to_0x(&tree.root()),
                "types": kinds.iter().map(|k| k.name()).collect::<Vec<_>>(),
                "leaves": listed,
            }))
        }
        OzCommand::Prove { leaves, types, index } => {
            let kinds = oz::Kind::parse_list(&types)?;
            let values = oz_leaves(&leaves, &kinds)?;
            let (tree, _) = oz_tree(&kinds, &values)?;
            let proof = tree.proof(index).ok_or_else(|| no_leaf(index, values.len()))?;
            json(&OzProof {
                types: kinds.iter().map(|k| k.name().to_string()).collect(),
                value: values[index].clone(),
                proof: proof.iter().map(oz::to_0x).collect(),
                root: oz::to_0x(&tree.root()),
            })
        }
        OzCommand::Verify { proof } => {
            let p: OzProof = read_json(&proof)?;
            let kinds = p
                .types
                .iter()
                .map(|t| oz::Kind::parse(t))
                .collect::<Result<Vec<_>, _>>()?;
            let values: Vec<&str> = p.value.iter().map(String::as_str).collect();
            let leaf = oz::leaf_hash(&oz::encode(&kinds, &values)?);
            let proof = hashes(&p.proof, oz::from_0x)?;
            let root = oz::from_0x(&p.root)?;
            Ok(Outcome::Checked(oz::verify(&leaf, &proof, &root)))
        }
    }
}

fn json<T: Serialize>(value: &T) -> Result<Outcome, String> {
    serde_json::to_string_pretty(value)
        .map(Outcome::Print)
        .map_err(|e| format!("can't write JSON: {e}"))
}

fn no_leaf(index: usize, len: usize) -> String {
    format!("there's no leaf {index}: the tree has {len}, counting from 0")
}

fn read_input(path: &str) -> Result<String, String> {
    if path == "-" {
        let mut text = String::new();
        io::stdin()
            .read_to_string(&mut text)
            .map_err(|e| format!("can't read standard input: {e}"))?;
        Ok(text)
    } else {
        fs::read_to_string(path).map_err(|e| format!("can't read {path}: {e}"))
    }
}

fn read_json<T: for<'de> Deserialize<'de>>(path: &str) -> Result<T, String> {
    serde_json::from_str(&read_input(path)?).map_err(|e| format!("{path} isn't a proof of this kind: {e}"))
}

/// The file's leaves: its lines, trimmed, without blanks and # comments. A tree needs at least one.
fn lines(path: &str) -> Result<Vec<String>, String> {
    let leaves: Vec<String> = read_input(path)?
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty() && !line.starts_with('#'))
        .map(str::to_string)
        .collect();
    if leaves.is_empty() {
        return Err(format!("{path} has no leaves"));
    }
    Ok(leaves)
}

fn hashes(list: &[String], parse: fn(&str) -> Result<Hash, String>) -> Result<Vec<Hash>, String> {
    list.iter().map(|s| parse(s)).collect()
}

fn bitcoin_leaves(path: &str) -> Result<Vec<Hash>, String> {
    lines(path)?.iter().map(|s| hash::from_display_hex(s)).collect()
}

fn ct_data(s: &str) -> Result<Vec<u8>, String> {
    let hex = s.strip_prefix("0x").unwrap_or(s);
    hex::decode(hex).map_err(|e| format!("{s:?} isn't hex: {e}"))
}

fn ct_leaves(path: &str) -> Result<Vec<Vec<u8>>, String> {
    lines(path)?.iter().map(|s| ct_data(s)).collect()
}

fn ct_leaf_hashes(data: &[Vec<u8>]) -> Vec<Hash> {
    data.iter().map(|d| rfc6962::leaf_hash(d)).collect()
}

fn oz_leaves(path: &str, kinds: &[oz::Kind]) -> Result<Vec<Vec<String>>, String> {
    lines(path)?
        .iter()
        .enumerate()
        .map(|(i, line)| {
            let values: Vec<String> = line.split(',').map(|v| v.trim().to_string()).collect();
            if values.len() != kinds.len() {
                return Err(format!(
                    "leaf {i} has {} values for {} types",
                    values.len(),
                    kinds.len()
                ));
            }
            Ok(values)
        })
        .collect()
}

fn oz_tree(kinds: &[oz::Kind], values: &[Vec<String>]) -> Result<(oz::Tree, Vec<Hash>), String> {
    let leaf_hashes = values
        .iter()
        .enumerate()
        .map(|(i, value)| {
            let refs: Vec<&str> = value.iter().map(String::as_str).collect();
            oz::encode(kinds, &refs)
                .map(|e| oz::leaf_hash(&e))
                .map_err(|e| format!("leaf {i}: {e}"))
        })
        .collect::<Result<Vec<_>, _>>()?;
    let tree = oz::Tree::new(&leaf_hashes).ok_or("a tree needs at least one leaf")?;
    Ok((tree, leaf_hashes))
}
