//! Bitcoin's tree against real blocks: each root computed from the txids must equal the one in
//! the block's header, as Blockstream's API reported both.

use merkle_lab::bitcoin::{self, Proof};
use merkle_lab::hash::{Hash, from_display_hex, sha256d};
use merkle_lab::{openzeppelin, rfc6962};
use serde::Deserialize;

#[derive(Deserialize)]
struct Block {
    height: u64,
    merkle_root: String,
    txids: Vec<String>,
}

fn blocks() -> Vec<Block> {
    serde_json::from_str(include_str!("../testdata/bitcoin-blocks.json")).unwrap()
}

fn txids(block: &Block) -> Vec<Hash> {
    block.txids.iter().map(|t| from_display_hex(t).unwrap()).collect()
}

fn block(height: u64) -> Block {
    blocks().into_iter().find(|b| b.height == height).unwrap()
}

#[test]
fn every_root_matches_its_block_header() {
    let blocks = blocks();
    assert_eq!(blocks.len(), 7);
    for b in &blocks {
        let root = bitcoin::merkle_root(&txids(b));
        assert_eq!(
            root.root,
            from_display_hex(&b.merkle_root).unwrap(),
            "block {}",
            b.height
        );
        assert!(!root.mutated, "block {}", b.height);
    }
}

#[test]
fn the_blocks_have_odd_levels_to_pad() {
    // Without a level of odd length, the duplicated last node would go untested.
    let odd = blocks().iter().any(|b| {
        let mut n = b.txids.len();
        let mut found = false;
        while n > 1 {
            found |= n % 2 == 1;
            n = n.div_ceil(2);
        }
        found
    });
    assert!(odd);
}

#[test]
fn the_genesis_root_is_its_only_txid() {
    let genesis = block(0);
    let txids = txids(&genesis);
    assert_eq!(txids.len(), 1);
    assert_eq!(bitcoin::merkle_root(&txids).root, txids[0]);
}

#[test]
fn a_proof_for_every_transaction_verifies() {
    for b in blocks() {
        let txids = txids(&b);
        let root = from_display_hex(&b.merkle_root).unwrap();
        // Every transaction in the smaller blocks; in the larger, every 37th, and the last.
        let step = if txids.len() <= 400 { 1 } else { 37 };
        let mut indices: Vec<usize> = (0..txids.len()).step_by(step).collect();
        indices.push(txids.len() - 1);
        for i in indices {
            let proof = bitcoin::prove(&txids, i).unwrap();
            assert!(
                bitcoin::verify(&txids[i], &proof, &root),
                "block {} tx {i}",
                b.height
            );
            // Another transaction can't use it.
            let other = (i + 1) % txids.len();
            if other != i {
                assert!(!bitcoin::verify(&txids[other], &proof, &root));
            }
        }
        assert!(bitcoin::prove(&txids, txids.len()).is_none());
    }
}

#[test]
fn a_proof_with_a_changed_sibling_or_position_fails() {
    let b = block(300_000);
    let txids = txids(&b);
    let root = from_display_hex(&b.merkle_root).unwrap();
    let proof = bitcoin::prove(&txids, 100).unwrap();
    for level in 0..proof.siblings.len() {
        let mut bad = proof.clone();
        bad.siblings[level][0] ^= 1;
        assert!(!bitcoin::verify(&txids[100], &bad, &root));
    }
    for index in [99, 101, 228, 100 + 256] {
        let moved = Proof {
            index,
            siblings: proof.siblings.clone(),
        };
        assert!(!bitcoin::verify(&txids[100], &moved, &root), "index {index}");
    }
}

/// CVE-2012-2459: block 300,000 has 237 transactions, so its last is paired with itself. A list
/// with that transaction repeated has the same root, and only the mutation check tells them apart.
#[test]
fn a_repeated_last_transaction_keeps_the_root_but_is_caught() {
    let b = block(300_000);
    let mut txids = txids(&b);
    assert_eq!(txids.len() % 2, 1);
    let honest = bitcoin::merkle_root(&txids);
    txids.push(*txids.last().unwrap());
    let mutated = bitcoin::merkle_root(&txids);
    assert_eq!(mutated.root, honest.root);
    assert!(!honest.mutated);
    assert!(mutated.mutated);
}

/// The same duplication lets the last transaction's proof claim the position after it, which
/// doesn't exist. A proof shows a transaction is in a block, and its position only up to that.
#[test]
fn the_last_transactions_proof_also_fits_the_phantom_position_after_it() {
    let b = block(300_000);
    let txids = txids(&b);
    let root = from_display_hex(&b.merkle_root).unwrap();
    let last = txids.len() - 1;
    let proof = bitcoin::prove(&txids, last).unwrap();
    let phantom = Proof {
        index: last + 1,
        siblings: proof.siblings.clone(),
    };
    assert!(bitcoin::verify(&txids[last], &phantom, &root));
}

/// Leaves and inner nodes are hashed alike, so an inner node, the hash of 64 bytes, passes for a
/// transaction one level up. Certificate Transparency's prefixes and OpenZeppelin's double hash
/// both refuse the same trick.
#[test]
fn an_inner_node_passes_for_a_transaction_only_in_bitcoins_tree() {
    let b = block(100_000);
    let txids = txids(&b);
    assert_eq!(txids.len(), 4);
    let root = bitcoin::merkle_root(&txids).root;
    let left = sha256d(&[&txids[0], &txids[1]]);
    let right = sha256d(&[&txids[2], &txids[3]]);
    let forged = Proof {
        index: 0,
        siblings: vec![right],
    };
    assert!(bitcoin::verify(&left, &forged, &root));

    // In the other trees, the forger presents the two children's 64 bytes as a leaf's data.
    let ct_leaves: Vec<Hash> = txids.iter().map(|t| rfc6962::leaf_hash(t)).collect();
    let ct_root = rfc6962::root(&ct_leaves);
    let ct_right = rfc6962::node_hash(&ct_leaves[2], &ct_leaves[3]);
    let inner = [ct_leaves[0], ct_leaves[1]].concat();
    assert!(!rfc6962::verify_inclusion(
        0,
        2,
        &rfc6962::leaf_hash(&inner),
        &[ct_right],
        &ct_root
    ));
    // The inner node itself does verify when presented as a node, so the forgery fails only
    // because a leaf's hash can't equal a node's.
    let ct_left = rfc6962::node_hash(&ct_leaves[0], &ct_leaves[1]);
    assert!(rfc6962::verify_inclusion(0, 2, &ct_left, &[ct_right], &ct_root));

    let oz_leaves: Vec<Hash> = txids.iter().map(|t| openzeppelin::leaf_hash(t)).collect();
    let tree = openzeppelin::Tree::new(&oz_leaves).unwrap();
    let proof = tree.proof(0).unwrap();
    let inner_node = openzeppelin::hash_pair(&oz_leaves[0], &proof[0]);
    assert!(openzeppelin::verify(&inner_node, &proof[1..], &tree.root()));
    let encoded_pair = {
        let (a, b) = if oz_leaves[0] <= proof[0] {
            (oz_leaves[0], proof[0])
        } else {
            (proof[0], oz_leaves[0])
        };
        [a, b].concat()
    };
    assert!(!openzeppelin::verify(
        &openzeppelin::leaf_hash(&encoded_pair),
        &proof[1..],
        &tree.root()
    ));
}

#[test]
fn an_empty_list_has_a_zero_root() {
    let root = bitcoin::merkle_root(&[]);
    assert_eq!(root.root, [0u8; 32]);
    assert!(!root.mutated);
    assert!(bitcoin::prove(&[], 0).is_none());
}

/// A position and a proof longer than any shift of a `usize`: `verify` refuses them without
/// panicking. The depth check itself is tested in `a_proof_with_a_changed_sibling_or_position_fails`.
#[test]
fn a_proof_longer_than_an_index_can_shift_doesnt_panic() {
    let txid = [7u8; 32];
    let proof = Proof {
        index: usize::MAX,
        siblings: vec![[1u8; 32]; 70],
    };
    assert!(!bitcoin::verify(&txid, &proof, &[0u8; 32]));
    let proof = Proof {
        index: 4,
        siblings: vec![[1u8; 32]; 2],
    };
    assert!(!bitcoin::verify(&txid, &proof, &[0u8; 32]));
}
