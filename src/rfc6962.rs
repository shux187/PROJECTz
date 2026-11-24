//! The Merkle tree of Certificate Transparency, from RFC 6962 and its successor RFC 9162.
//!
//! It fixes the two weaknesses of Bitcoin's tree. Leaves and inner nodes are hashed with different
//! prefixes, `0x00` and `0x01`, so neither can pass for the other. And nothing is duplicated: a
//! tree of `n` leaves splits at the largest power of two below `n`, so every list of leaves has its
//! own root. Its proofs show that a leaf is in a tree (inclusion), and that a later tree contains
//! an earlier one unchanged (consistency), which is how a log proves it only ever appends.

use crate::hash::{Hash, sha256};

/// The hash of a leaf's data: SHA-256 of `0x00` followed by the data.
pub fn leaf_hash(data: &[u8]) -> Hash {
    sha256(&[&[0x00], data])
}

/// The hash of an inner node: SHA-256 of `0x01`, then its left and right children.
pub fn node_hash(left: &Hash, right: &Hash) -> Hash {
    sha256(&[&[0x01], left, right])
}

/// The largest power of two that's less than `n`, for `n` of 2 or more: where a tree of `n`
/// leaves splits.
pub(crate) fn split_point(n: usize) -> usize {
    debug_assert!(n >= 2);
    1 << (usize::BITS - 1 - (n - 1).leading_zeros())
}

/// The root of a tree whose leaves have these hashes. The empty tree's root is SHA-256 of nothing.
pub fn root(leaf_hashes: &[Hash]) -> Hash {
    match leaf_hashes.len() {
        0 => sha256(&[]),
        1 => leaf_hashes[0],
        n => {
            let k = split_point(n);
            node_hash(&root(&leaf_hashes[..k]), &root(&leaf_hashes[k..]))
        }
    }
}

/// The inclusion proof for the leaf at `index`, RFC 9162's `PATH`, or `None` if there's no such
/// leaf.
pub fn inclusion_proof(leaf_hashes: &[Hash], index: usize) -> Option<Vec<Hash>> {
    if index >= leaf_hashes.len() {
        return None;
    }
    let mut proof = Vec::new();
    path(index, leaf_hashes, &mut proof);
    Some(proof)
}

fn path(m: usize, d: &[Hash], proof: &mut Vec<Hash>) {
    let n = d.len();
    if n <= 1 {
        return;
    }
    let k = split_point(n);
    if m < k {
        path(m, &d[..k], proof);
        proof.push(root(&d[k..]));
    } else {
        path(m - k, &d[k..], proof);
        proof.push(root(&d[..k]));
    }
}

/// Checks an inclusion proof, following RFC 9162, section 2.1.3.2, step for step.
pub fn verify_inclusion(index: u64, size: u64, leaf_hash: &Hash, proof: &[Hash], root: &Hash) -> bool {
    if index >= size {
        return false;
    }
    let (mut f, mut s) = (index, size - 1);
    let mut r = *leaf_hash;
    for p in proof {
        if s == 0 {
            return false;
        }
        if f & 1 == 1 || f == s {
            r = node_hash(p, &r);
            if f & 1 == 0 {
                while f & 1 == 0 && f != 0 {
                    f >>= 1;
                    s >>= 1;
                }
            }
        } else {
            r = node_hash(&r, p);
        }
        f >>= 1;
        s >>= 1;
    }
    s == 0 && r == *root
}

/// The proof that the tree of the first `first` leaves is the start of this tree, RFC 9162's
/// `PROOF(m, D[n])`. It's empty when `first` is the whole tree, and `None` when `first` is 0 or
/// more than the tree holds.
pub fn consistency_proof(leaf_hashes: &[Hash], first: usize) -> Option<Vec<Hash>> {
    if first == 0 || first > leaf_hashes.len() {
        return None;
    }
    let mut proof = Vec::new();
    subproof(first, leaf_hashes, true, &mut proof);
    Some(proof)
}

fn subproof(m: usize, d: &[Hash], whole: bool, proof: &mut Vec<Hash>) {
    let n = d.len();
    if m == n {
        if !whole {
            proof.push(root(d));
        }
        return;
    }
    let k = split_point(n);
    if m <= k {
        subproof(m, &d[..k], whole, proof);
        proof.push(root(&d[k..]));
    } else {
        subproof(m - k, &d[k..], false, proof);
        proof.push(root(&d[..k]));
    }
}

/// Checks a consistency proof between a tree of `first` leaves and a later one of `second`,
/// following RFC 9162, section 2.1.4.2, step for step. Equal sizes need an empty proof and equal
/// roots. A first tree of no leaves, or one larger than the second, is refused.
pub fn verify_consistency(
    first: u64,
    second: u64,
    first_root: &Hash,
    second_root: &Hash,
    proof: &[Hash],
) -> bool {
    if first == 0 || first > second {
        return false;
    }
    if first == second {
        return proof.is_empty() && first_root == second_root;
    }
    if proof.is_empty() {
        return false;
    }
    let mut path: Vec<Hash> = Vec::with_capacity(proof.len() + 1);
    if first.is_power_of_two() {
        path.push(*first_root);
    }
    path.extend_from_slice(proof);
    let (mut f, mut s) = (first - 1, second - 1);
    while f & 1 == 1 {
        f >>= 1;
        s >>= 1;
    }
    let (mut fr, mut sr) = (path[0], path[0]);
    for c in &path[1..] {
        if s == 0 {
            return false;
        }
        if f & 1 == 1 || f == s {
            fr = node_hash(c, &fr);
            sr = node_hash(c, &sr);
            if f & 1 == 0 {
                while f & 1 == 0 && f != 0 {
                    f >>= 1;
                    s >>= 1;
                }
            }
        } else {
            sr = node_hash(&sr, c);
        }
        f >>= 1;
        s >>= 1;
    }
    fr == *first_root && sr == *second_root && s == 0
}

#[cfg(test)]
mod tests {
    use super::split_point;

    #[test]
    fn a_tree_splits_at_the_largest_power_of_two_below_its_size() {
        for (n, k) in [
            (2, 1),
            (3, 2),
            (4, 2),
            (5, 4),
            (8, 4),
            (9, 8),
            (20, 16),
            (usize::MAX, 1 << (usize::BITS - 1)),
        ] {
            assert_eq!(split_point(n), k, "{n}");
        }
    }
}

/// Kani proofs that the verifiers' arithmetic can't overflow or panic, for any sizes and proofs of
/// up to three hashes. The hash is replaced by one returning any value at all, which covers
/// whatever SHA-256 returns.
#[cfg(kani)]
mod verification {
    use super::*;

    fn any_hash(_parts: &[&[u8]]) -> Hash {
        kani::any()
    }

    #[kani::proof]
    fn a_tree_splits_at_the_largest_power_of_two_below_its_size() {
        let n: usize = kani::any();
        kani::assume(n >= 2);
        let k = split_point(n);
        assert!(k.is_power_of_two());
        assert!(k < n);
        assert!(n - k <= k);
    }

    #[kani::proof]
    #[kani::stub(crate::hash::sha256, any_hash)]
    #[kani::unwind(66)]
    fn verify_inclusion_never_panics_and_refuses_an_index_past_the_tree() {
        let (index, size): (u64, u64) = (kani::any(), kani::any());
        let (leaf, root): (Hash, Hash) = (kani::any(), kani::any());
        let proof: [Hash; 3] = kani::any();
        let len: usize = kani::any();
        kani::assume(len <= 3);
        let valid = verify_inclusion(index, size, &leaf, &proof[..len], &root);
        if index >= size {
            assert!(!valid);
        }
    }

    #[kani::proof]
    #[kani::stub(crate::hash::sha256, any_hash)]
    #[kani::unwind(66)]
    fn verify_consistency_never_panics_and_refuses_impossible_sizes() {
        let (first, second): (u64, u64) = (kani::any(), kani::any());
        let (first_root, second_root): (Hash, Hash) = (kani::any(), kani::any());
        let proof: [Hash; 3] = kani::any();
        let len: usize = kani::any();
        kani::assume(len <= 3);
        let valid = verify_consistency(first, second, &first_root, &second_root, &proof[..len]);
        if first == 0 || first > second {
            assert!(!valid);
        }
    }
}
