//! Any leaves: every tree's proof for a leaf verifies, and changing any hash in it makes it fail.
//! Equal leaves are allowed here, unlike in the property tests, as none of this depends on them
//! being distinct.

#![no_main]

use libfuzzer_sys::fuzz_target;
use merkle_lab::hash::Hash;
use merkle_lab::{bitcoin, openzeppelin, rfc6962};

fuzz_target!(|input: (Vec<[u8; 32]>, u16, u8)| {
    let (leaves, pick, flip) = input;
    if leaves.is_empty() || leaves.len() > 300 {
        return;
    }
    let i = usize::from(pick) % leaves.len();
    let bit = 1u8 << (flip % 8);

    let root = bitcoin::merkle_root(&leaves).root;
    let proof = bitcoin::prove(&leaves, i).unwrap();
    assert!(bitcoin::verify(&leaves[i], &proof, &root));
    for level in 0..proof.siblings.len() {
        let mut bad = proof.clone();
        bad.siblings[level][0] ^= bit;
        assert!(!bitcoin::verify(&leaves[i], &bad, &root));
    }

    let hashes: Vec<Hash> = leaves.iter().map(|l| rfc6962::leaf_hash(l)).collect();
    let n = hashes.len() as u64;
    let root = rfc6962::root(&hashes);
    let proof = rfc6962::inclusion_proof(&hashes, i).unwrap();
    assert!(rfc6962::verify_inclusion(i as u64, n, &hashes[i], &proof, &root));
    for k in 0..proof.len() {
        let mut bad = proof.clone();
        bad[k][31] ^= bit;
        assert!(!rfc6962::verify_inclusion(i as u64, n, &hashes[i], &bad, &root));
    }
    let m = i + 1;
    let first = rfc6962::root(&hashes[..m]);
    let proof = rfc6962::consistency_proof(&hashes, m).unwrap();
    assert!(rfc6962::verify_consistency(m as u64, n, &first, &root, &proof));
    for k in 0..proof.len() {
        let mut bad = proof.clone();
        bad[k][7] ^= bit;
        assert!(!rfc6962::verify_consistency(m as u64, n, &first, &root, &bad));
    }

    let hashes: Vec<Hash> = leaves.iter().map(|l| openzeppelin::leaf_hash(l)).collect();
    let tree = openzeppelin::Tree::new(&hashes).unwrap();
    let proof = tree.proof(i).unwrap();
    assert!(openzeppelin::verify(&hashes[i], &proof, &tree.root()));
    for k in 0..proof.len() {
        let mut bad = proof.clone();
        bad[k][15] ^= bit;
        assert!(!openzeppelin::verify(&hashes[i], &bad, &tree.root()));
    }
});
