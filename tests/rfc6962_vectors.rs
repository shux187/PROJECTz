//! Certificate Transparency's tree against Go's `transparency-dev/merkle`: the same roots, and
//! the same proofs, byte for byte, for every tree of 1 to 20 leaves.

use merkle_lab::hash::{Hash, from_hex, sha256};
use merkle_lab::rfc6962::{
    consistency_proof, inclusion_proof, leaf_hash, root, verify_consistency, verify_inclusion,
};
use serde::Deserialize;

#[derive(Deserialize)]
struct Vectors {
    source: String,
    empty_root: String,
    leaves: Vec<String>,
    roots: Vec<String>,
    inclusion: Vec<Inclusion>,
    consistency: Vec<Consistency>,
}

#[derive(Deserialize)]
struct Inclusion {
    index: u64,
    size: u64,
    proof: Vec<String>,
}

#[derive(Deserialize)]
struct Consistency {
    first: u64,
    second: u64,
    proof: Vec<String>,
}

fn vectors() -> Vectors {
    serde_json::from_str(include_str!("../testdata/rfc6962.json")).unwrap()
}

fn leaf_hashes(v: &Vectors) -> Vec<Hash> {
    v.leaves
        .iter()
        .map(|l| leaf_hash(&hex::decode(l).unwrap()))
        .collect()
}

fn hashes(list: &[String]) -> Vec<Hash> {
    list.iter().map(|h| from_hex(h).unwrap()).collect()
}

fn index(n: u64) -> usize {
    usize::try_from(n).unwrap()
}

#[test]
fn the_vectors_come_from_the_go_library() {
    let v = vectors();
    assert!(v.source.starts_with("github.com/transparency-dev/merkle "));
    assert_eq!(v.leaves.len(), 20);
    assert_eq!(v.inclusion.len(), 20 * 21 / 2);
    assert_eq!(v.consistency.len(), 20 * 21 / 2);
}

#[test]
fn the_empty_tree_is_the_hash_of_nothing() {
    let v = vectors();
    assert_eq!(root(&[]), from_hex(&v.empty_root).unwrap());
    assert_eq!(root(&[]), sha256(&[]));
}

#[test]
fn every_root_matches() {
    let v = vectors();
    let leaves = leaf_hashes(&v);
    for (n, expected) in v.roots.iter().enumerate() {
        assert_eq!(root(&leaves[..=n]), from_hex(expected).unwrap(), "size {}", n + 1);
    }
    // The first reference root, of the one empty leaf, from RFC 6962's test suite.
    assert_eq!(
        hex::encode(root(&leaves[..1])),
        "6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d"
    );
}

#[test]
fn every_inclusion_proof_matches_and_verifies() {
    let v = vectors();
    let leaves = leaf_hashes(&v);
    for case in &v.inclusion {
        let (i, n) = (case.index, case.size);
        let tree = &leaves[..index(n)];
        let expected = hashes(&case.proof);
        assert_eq!(
            inclusion_proof(tree, index(i)).unwrap(),
            expected,
            "leaf {i} of {n}"
        );
        let r = root(tree);
        assert!(
            verify_inclusion(i, n, &leaves[index(i)], &expected, &r),
            "leaf {i} of {n}"
        );

        // The proof is for this leaf, at this position. It may also fit a larger tree, as
        // `a_size_is_only_as_good_as_its_root` shows.
        if i + 1 < n {
            assert!(!verify_inclusion(i + 1, n, &leaves[index(i)], &expected, &r));
            assert!(!verify_inclusion(i, n, &leaves[index(i + 1)], &expected, &r));
        }
        assert!(!verify_inclusion(n, n, &leaves[index(i)], &expected, &r));
        for k in 0..expected.len() {
            let mut bad = expected.clone();
            bad[k][31] ^= 0x80;
            assert!(!verify_inclusion(i, n, &leaves[index(i)], &bad, &r));
        }
        let mut longer = expected.clone();
        longer.push([0u8; 32]);
        assert!(!verify_inclusion(i, n, &leaves[index(i)], &longer, &r));
        if !expected.is_empty() {
            assert!(!verify_inclusion(i, n, &leaves[index(i)], &expected[1..], &r));
        }
    }
}

#[test]
fn every_consistency_proof_matches_and_verifies() {
    let v = vectors();
    let leaves = leaf_hashes(&v);
    for case in &v.consistency {
        let (m, n) = (case.first, case.second);
        let expected = hashes(&case.proof);
        let tree = &leaves[..index(n)];
        assert_eq!(consistency_proof(tree, index(m)).unwrap(), expected, "{m} to {n}");
        let (first_root, second_root) = (root(&leaves[..index(m)]), root(tree));
        assert!(
            verify_consistency(m, n, &first_root, &second_root, &expected),
            "{m} to {n}"
        );

        // Wrong roots and changed proofs fail.
        if m < n {
            assert!(!verify_consistency(m, n, &second_root, &second_root, &expected));
            assert!(!verify_consistency(m, n, &first_root, &first_root, &expected));
            for k in 0..expected.len() {
                let mut bad = expected.clone();
                bad[k][0] ^= 1;
                assert!(!verify_consistency(m, n, &first_root, &second_root, &bad));
            }
            assert!(!verify_consistency(m, n, &first_root, &second_root, &[]));
        } else {
            assert_eq!(expected, Vec::<Hash>::new());
        }
    }
}

#[test]
fn impossible_sizes_are_refused() {
    let v = vectors();
    let leaves = leaf_hashes(&v);
    let r = root(&leaves[..5]);
    assert!(inclusion_proof(&leaves[..5], 5).is_none());
    assert!(inclusion_proof(&[], 0).is_none());
    assert!(consistency_proof(&leaves[..5], 0).is_none());
    assert!(consistency_proof(&leaves[..5], 6).is_none());
    assert!(!verify_consistency(0, 5, &r, &r, &[]));
    assert!(!verify_consistency(6, 5, &r, &r, &[]));
    assert!(!verify_consistency(5, 5, &r, &r, &[r]));
    assert!(!verify_inclusion(0, 0, &leaves[0], &[], &r));
    assert!(!verify_inclusion(u64::MAX, u64::MAX, &leaves[0], &[], &r));
}

/// A proof for leaf 0 of a tree of 5 also verifies as leaf 0 of a tree of 6, when given the
/// 5-leaf root: its last sibling could stand for any subtree. A log signs each size together with
/// its root, so a reader never checks one without the other.
#[test]
fn a_size_is_only_as_good_as_its_root() {
    let v = vectors();
    let leaves = leaf_hashes(&v);
    let proof = inclusion_proof(&leaves[..5], 0).unwrap();
    let five = root(&leaves[..5]);
    assert!(verify_inclusion(0, 5, &leaves[0], &proof, &five));
    assert!(verify_inclusion(0, 6, &leaves[0], &proof, &five));
    assert!(!verify_inclusion(0, 6, &leaves[0], &proof, &root(&leaves[..6])));
}
