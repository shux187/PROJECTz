//! Properties that must hold for any leaves, checked with proptest on random trees, and the
//! verifiers fed arbitrary input to show they refuse it without panicking.

use std::collections::HashSet;

use merkle_lab::hash::Hash;
use merkle_lab::{bitcoin, openzeppelin, rfc6962};
use proptest::collection::vec;
use proptest::prelude::*;

/// 1 to 70 distinct leaves. Distinct, because equal neighbours are exactly the case the Bitcoin
/// tree can't tell apart, which `bitcoin_blocks.rs` covers.
fn distinct_leaves() -> impl Strategy<Value = Vec<Hash>> {
    vec(any::<[u8; 32]>(), 1..70).prop_map(|leaves| {
        let mut seen = HashSet::new();
        leaves.into_iter().filter(|leaf| seen.insert(*leaf)).collect()
    })
}

proptest! {
    #[test]
    fn bitcoin_proofs_verify_only_for_their_txid_and_position(
        txids in distinct_leaves(), pick in any::<prop::sample::Index>(), other in any::<prop::sample::Index>(),
    ) {
        let root = bitcoin::merkle_root(&txids);
        prop_assert!(!root.mutated);
        let i = pick.index(txids.len());
        let proof = bitcoin::prove(&txids, i).unwrap();
        prop_assert!(bitcoin::verify(&txids[i], &proof, &root.root));
        let j = other.index(txids.len());
        if j != i {
            prop_assert!(!bitcoin::verify(&txids[j], &proof, &root.root));
            let moved = bitcoin::Proof { index: j, siblings: proof.siblings.clone() };
            prop_assert!(!bitcoin::verify(&txids[i], &moved, &root.root));
        }
        for level in 0..proof.siblings.len() {
            let mut bad = proof.clone();
            bad.siblings[level][17] ^= 0x20;
            // This holds where the sibling is a copy of the node itself, a last node paired with
            // itself, too.
            prop_assert!(!bitcoin::verify(&txids[i], &bad, &root.root));
        }
    }

    #[test]
    fn a_repeated_tail_keeps_an_odd_lists_root_and_is_flagged(txids in distinct_leaves()) {
        // Repeating the last txid of an odd list (of more than one) keeps the root, and the
        // mutation check flags it. Repeating it in an even list changes the root.
        let n = txids.len();
        let mut padded = txids.clone();
        padded.push(*txids.last().unwrap());
        let (honest, mutated) = (bitcoin::merkle_root(&txids), bitcoin::merkle_root(&padded));
        prop_assert_eq!(mutated.root == honest.root, n % 2 == 1 && n > 1);
        if n % 2 == 1 {
            prop_assert!(mutated.mutated);
        }
    }

    #[test]
    fn ct_inclusion_proofs_verify_for_every_leaf(data in vec(vec(any::<u8>(), 0..40), 1..70), pick in any::<prop::sample::Index>()) {
        let leaves: Vec<Hash> = data.iter().map(|d| rfc6962::leaf_hash(d)).collect();
        let root = rfc6962::root(&leaves);
        let n = leaves.len() as u64;
        let i = pick.index(leaves.len());
        let proof = rfc6962::inclusion_proof(&leaves, i).unwrap();
        prop_assert!(rfc6962::verify_inclusion(i as u64, n, &leaves[i], &proof, &root));
        for k in 0..proof.len() {
            let mut bad = proof.clone();
            bad[k][3] ^= 1;
            prop_assert!(!rfc6962::verify_inclusion(i as u64, n, &leaves[i], &bad, &root));
        }
    }

    #[test]
    fn ct_consistency_proofs_verify_for_every_earlier_size(data in vec(vec(any::<u8>(), 0..8), 1..70), pick in any::<prop::sample::Index>()) {
        let leaves: Vec<Hash> = data.iter().map(|d| rfc6962::leaf_hash(d)).collect();
        let n = leaves.len();
        let m = pick.index(n) + 1;
        let proof = rfc6962::consistency_proof(&leaves, m).unwrap();
        let (first, second) = (rfc6962::root(&leaves[..m]), rfc6962::root(&leaves));
        prop_assert!(rfc6962::verify_consistency(m as u64, n as u64, &first, &second, &proof));
        // Rewriting any earlier leaf breaks it.
        let mut rewritten = leaves.clone();
        rewritten[pick.index(m)][0] ^= 1;
        let forged_first = rfc6962::root(&rewritten[..m]);
        if m < n {
            prop_assert!(!rfc6962::verify_consistency(m as u64, n as u64, &forged_first, &second, &proof));
        }
    }

    #[test]
    fn oz_proofs_verify_and_order_doesnt_matter(leaves in distinct_leaves(), pick in any::<prop::sample::Index>(), turn in any::<prop::sample::Index>()) {
        let hashes: Vec<Hash> = leaves.iter().map(|l| openzeppelin::leaf_hash(l)).collect();
        let tree = openzeppelin::Tree::new(&hashes).unwrap();
        let i = pick.index(hashes.len());
        let proof = tree.proof(i).unwrap();
        prop_assert!(openzeppelin::verify(&hashes[i], &proof, &tree.root()));
        // The value hashed once, as some older trees hash leaves, doesn't verify as this leaf.
        prop_assert!(!openzeppelin::verify(&merkle_lab::hash::keccak256(&[&leaves[i]]), &proof, &tree.root()));
        let mut turned = hashes.clone();
        turned.rotate_left(turn.index(hashes.len()));
        prop_assert_eq!(openzeppelin::Tree::new(&turned).unwrap().root(), tree.root());
    }

    #[test]
    fn verifiers_refuse_arbitrary_input_without_panicking(
        index in any::<u64>(), size in any::<u64>(), first in any::<u64>(),
        proof in vec(any::<[u8; 32]>(), 0..80), leaf in any::<[u8; 32]>(), root in any::<[u8; 32]>(),
    ) {
        let i = usize::try_from(index).unwrap_or(usize::MAX);
        let _ = bitcoin::verify(&leaf, &bitcoin::Proof { index: i, siblings: proof.clone() }, &root);
        let _ = rfc6962::verify_inclusion(index, size, &leaf, &proof, &root);
        let _ = rfc6962::verify_consistency(first, size, &leaf, &root, &proof);
        let _ = openzeppelin::verify(&leaf, &proof, &root);
    }
}
