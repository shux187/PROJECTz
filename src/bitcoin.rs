//! Bitcoin's Merkle tree, which commits a block's header to its transactions.
//!
//! Each level hashes pairs with double SHA-256. A level with an odd number of nodes pairs its last
//! node with itself. That's the root of CVE-2012-2459: a list of txids ending in a duplicated pair
//! has the same root as the list without it, so the root alone doesn't fix the transaction list.
//! Bitcoin Core watches for it while computing the root, and [`merkle_root`] does the same.
//!
//! The tree also hashes leaves and inner nodes the same way, so a 64-byte transaction could pass
//! for an inner node in a simplified payment verification proof. For that reason Bitcoin Core
//! treats a transaction of exactly 64 bytes, without witnesses, as non-standard, and won't relay
//! it.

use crate::hash::{Hash, sha256d};

/// A block's Merkle root, and whether the txids show the CVE-2012-2459 duplication.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Root {
    /// The root. All zeros for an empty list, as Bitcoin Core returns.
    pub root: Hash,
    /// Whether two equal hashes were paired at any level, as Bitcoin Core's `ComputeMerkleRoot`
    /// reports. A block whose txids do this is refused, whatever its root.
    pub mutated: bool,
}

fn hash_pair(left: &Hash, right: &Hash) -> Hash {
    sha256d(&[left, right])
}

/// The next level up: pairs hashed together, the last node paired with itself if it's alone.
fn parent_level(level: &[Hash]) -> Vec<Hash> {
    level
        .chunks(2)
        .map(|pair| hash_pair(&pair[0], pair.get(1).unwrap_or(&pair[0])))
        .collect()
}

/// Computes the Merkle root of a block's txids, in the byte order they're hashed in, following
/// Bitcoin Core's `ComputeMerkleRoot`. The mutation check looks at the pairs on each level before
/// an odd last node is paired with itself, as Core's does.
pub fn merkle_root(txids: &[Hash]) -> Root {
    let mut level = txids.to_vec();
    let mut mutated = false;
    while level.len() > 1 {
        if level.as_chunks::<2>().0.iter().any(|[left, right]| left == right) {
            mutated = true;
        }
        level = parent_level(&level);
    }
    Root {
        root: level.first().copied().unwrap_or([0u8; 32]),
        mutated,
    }
}

/// A proof that a txid is in a block: its position, and the sibling hash at each level up.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Proof {
    pub index: usize,
    pub siblings: Vec<Hash>,
}

/// Builds the proof that the txid at `index` is in the tree, or `None` if there's no such txid.
pub fn prove(txids: &[Hash], index: usize) -> Option<Proof> {
    if index >= txids.len() {
        return None;
    }
    let mut level = txids.to_vec();
    let mut i = index;
    let mut siblings = Vec::new();
    while level.len() > 1 {
        // A last node on its own is paired with itself.
        siblings.push(*level.get(i ^ 1).unwrap_or(&level[i]));
        level = parent_level(&level);
        i >>= 1;
    }
    Some(Proof { index, siblings })
}

/// Checks a proof that `txid` is in the block with this `root`. The position must fit the proof's
/// depth, so a proof can't be reused with a position past the tree's width.
pub fn verify(txid: &Hash, proof: &Proof, root: &Hash) -> bool {
    if proof.siblings.len() < usize::BITS as usize && proof.index >> proof.siblings.len() != 0 {
        return false;
    }
    let mut node = *txid;
    let mut i = proof.index;
    for sibling in &proof.siblings {
        node = if i & 1 == 1 {
            hash_pair(sibling, &node)
        } else {
            hash_pair(&node, sibling)
        };
        i >>= 1;
    }
    node == *root
}

/// Kani proofs that `verify` can't overflow or panic, and refuses a position past the tree, for
/// any position and proofs of up to three hashes. The hash is replaced by one returning any value
/// at all, which covers whatever double SHA-256 returns.
#[cfg(kani)]
mod verification {
    use super::*;

    fn any_hash(_parts: &[&[u8]]) -> Hash {
        kani::any()
    }

    #[kani::proof]
    #[kani::stub(crate::hash::sha256d, any_hash)]
    // 34: comparing two 32-byte hashes is a 32-step loop in memcmp.
    #[kani::unwind(34)]
    fn verify_never_panics_and_refuses_a_position_past_the_tree() {
        let (txid, root): (Hash, Hash) = (kani::any(), kani::any());
        let siblings: [Hash; 3] = kani::any();
        let len: usize = kani::any();
        kani::assume(len <= 3);
        let proof = Proof {
            index: kani::any(),
            siblings: siblings[..len].to_vec(),
        };
        let valid = verify(&txid, &proof, &root);
        if proof.index >> len != 0 {
            assert!(!valid);
        }
    }
}
