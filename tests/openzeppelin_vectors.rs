//! OpenZeppelin's tree against OpenZeppelin's own JavaScript library: the same leaf hashes,
//! positions, proofs and roots.

use merkle_lab::openzeppelin::{Kind, Tree, encode, from_0x, leaf_hash, to_0x, verify};
use serde::Deserialize;

#[derive(Deserialize)]
struct Vectors {
    source: String,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
struct Case {
    name: String,
    types: Vec<String>,
    root: String,
    leaves: Vec<Leaf>,
}

#[derive(Deserialize)]
struct Leaf {
    value: Vec<String>,
    hash: String,
    tree_index: usize,
    proof: Vec<String>,
}

fn vectors() -> Vectors {
    serde_json::from_str(include_str!("../testdata/openzeppelin.json")).unwrap()
}

fn build(case: &Case) -> (Tree, Vec<[u8; 32]>) {
    let kinds: Vec<Kind> = case.types.iter().map(|t| Kind::parse(t).unwrap()).collect();
    let hashes: Vec<[u8; 32]> = case
        .leaves
        .iter()
        .map(|leaf| {
            let values: Vec<&str> = leaf.value.iter().map(String::as_str).collect();
            leaf_hash(&encode(&kinds, &values).unwrap())
        })
        .collect();
    (Tree::new(&hashes).unwrap(), hashes)
}

#[test]
fn the_vectors_come_from_the_javascript_library() {
    let v = vectors();
    assert!(v.source.starts_with("@openzeppelin/merkle-tree "));
    let names: Vec<&str> = v.cases.iter().map(|c| c.name.as_str()).collect();
    assert_eq!(names, ["airdrop", "flags", "single", "duplicates", "mixed"]);
}

#[test]
fn every_leaf_root_position_and_proof_matches() {
    for case in vectors().cases {
        let (tree, hashes) = build(&case);
        assert_eq!(to_0x(&tree.root()), case.root, "{}", case.name);
        for (i, leaf) in case.leaves.iter().enumerate() {
            assert_eq!(to_0x(&hashes[i]), leaf.hash, "{} leaf {i}", case.name);
            assert_eq!(tree.position(i), Some(leaf.tree_index), "{} leaf {i}", case.name);
            let proof = tree.proof(i).unwrap();
            let expected: Vec<[u8; 32]> = leaf.proof.iter().map(|p| from_0x(p).unwrap()).collect();
            assert_eq!(proof, expected, "{} leaf {i}", case.name);
            assert!(verify(&hashes[i], &proof, &tree.root()));
        }
    }
}

#[test]
fn a_proof_fails_for_another_value_or_a_changed_sibling() {
    let v = vectors();
    let case = v.cases.iter().find(|c| c.name == "airdrop").unwrap();
    let (tree, hashes) = build(case);
    let proof = tree.proof(0).unwrap();
    // The same address with one more wei.
    let kinds = [Kind::Address, Kind::Uint256];
    let greedy =
        leaf_hash(&encode(&kinds, &[case.leaves[0].value[0].as_str(), "5000000000000000001"]).unwrap());
    assert!(!verify(&greedy, &proof, &tree.root()));
    for k in 0..proof.len() {
        let mut bad = proof.clone();
        bad[k][5] ^= 4;
        assert!(!verify(&hashes[0], &bad, &tree.root()));
    }
    assert!(!verify(&hashes[0], &proof[1..], &tree.root()));
}

/// Sorting the leaves and each pair means a proof doesn't say where its leaf is, and the order
/// the values come in doesn't change the root.
#[test]
fn the_order_of_the_values_doesnt_change_the_root() {
    let v = vectors();
    let case = v.cases.iter().find(|c| c.name == "mixed").unwrap();
    let (tree, mut hashes) = build(case);
    hashes.reverse();
    assert_eq!(Tree::new(&hashes).unwrap().root(), tree.root());
    hashes.rotate_left(5);
    assert_eq!(Tree::new(&hashes).unwrap().root(), tree.root());
}

#[test]
fn equal_leaves_keep_the_order_they_were_given_in() {
    let v = vectors();
    let case = v.cases.iter().find(|c| c.name == "duplicates").unwrap();
    assert_eq!(case.leaves[0].value, case.leaves[2].value);
    let (tree, _) = build(case);
    // Sorted by hash, with ties in the order given, the first copy sits further along the array.
    assert!(tree.position(0).unwrap() > tree.position(2).unwrap());
}
