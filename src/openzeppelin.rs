//! OpenZeppelin's `StandardMerkleTree`, the tree most Ethereum airdrops and allowlists use. It's
//! built off the chain by the `@openzeppelin/merkle-tree` library, and its proofs are checked on
//! the chain by `MerkleProof.verify` in OpenZeppelin's contracts.
//!
//! A leaf is a list of values, ABI-encoded and hashed twice with Keccak-256. The second hash is
//! what keeps an inner node from passing for a leaf: an inner node is the hash of 64 bytes, its two
//! children, while a leaf is the hash of a 32-byte hash. Each pair is sorted before it's hashed, so
//! a proof is only the list of siblings, without saying which side each is on. The price is that a
//! proof shows a leaf is in the tree but not where.
//!
//! The tree is a complete binary tree kept in an array. The root is node 0, node `i`'s children are
//! nodes `2i + 1` and `2i + 2`, and the leaves, sorted by hash, fill the end of the array from the
//! last node back. Sorting means the root doesn't depend on the order the values were given in.

use crate::hash::{Hash, keccak256};

/// The Solidity types a leaf's values can have here. Each is ABI-encoded as one 32-byte word, so a
/// leaf's encoding is just its words one after another.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Address,
    Uint256,
    Bytes32,
    Bool,
}

impl Kind {
    /// Parses a Solidity type name: `address`, `uint256`, `bytes32` or `bool`.
    pub fn parse(name: &str) -> Result<Kind, String> {
        match name.trim() {
            "address" => Ok(Kind::Address),
            "uint256" => Ok(Kind::Uint256),
            "bytes32" => Ok(Kind::Bytes32),
            "bool" => Ok(Kind::Bool),
            other => Err(format!(
                "{other:?} isn't a supported type: use address, uint256, bytes32 or bool"
            )),
        }
    }

    /// Parses a comma-separated list of type names, such as `address,uint256`.
    pub fn parse_list(names: &str) -> Result<Vec<Kind>, String> {
        let kinds: Vec<Kind> = names.split(',').map(Kind::parse).collect::<Result<_, _>>()?;
        Ok(kinds)
    }

    /// The type's Solidity name.
    pub fn name(self) -> &'static str {
        match self {
            Kind::Address => "address",
            Kind::Uint256 => "uint256",
            Kind::Bytes32 => "bytes32",
            Kind::Bool => "bool",
        }
    }

    /// Encodes one value of this type as its 32-byte ABI word.
    pub fn encode(self, value: &str) -> Result<[u8; 32], String> {
        let value = value.trim();
        match self {
            Kind::Address => {
                let address = parse_address(value)?;
                let mut word = [0u8; 32];
                word[12..].copy_from_slice(&address);
                Ok(word)
            }
            Kind::Uint256 => parse_uint256(value),
            Kind::Bytes32 => {
                let hex = strip_0x(value).ok_or_else(|| format!("{value:?} needs a 0x prefix"))?;
                if hex.len() != 64 {
                    return Err(format!("{value:?} isn't 32 bytes"));
                }
                let mut word = [0u8; 32];
                hex::decode_to_slice(hex, &mut word).map_err(|e| format!("{value:?} isn't hex: {e}"))?;
                Ok(word)
            }
            Kind::Bool => {
                let mut word = [0u8; 32];
                word[31] = match value {
                    "true" => 1,
                    "false" => 0,
                    _ => return Err(format!("{value:?} isn't true or false")),
                };
                Ok(word)
            }
        }
    }
}

fn strip_0x(s: &str) -> Option<&str> {
    s.strip_prefix("0x").or_else(|| s.strip_prefix("0X"))
}

/// Parses an address. Mixed-case addresses must carry a valid EIP-55 checksum, as wallets and
/// ethers.js insist. All-lowercase and all-uppercase ones carry none, and are taken as they are.
pub fn parse_address(s: &str) -> Result<[u8; 20], String> {
    let hex = strip_0x(s).ok_or_else(|| format!("{s:?} needs a 0x prefix"))?;
    if hex.len() != 40 {
        return Err(format!("{s:?} isn't 20 bytes"));
    }
    let mut address = [0u8; 20];
    hex::decode_to_slice(hex, &mut address).map_err(|e| format!("{s:?} isn't hex: {e}"))?;
    let has_lower = hex.bytes().any(|b| b.is_ascii_lowercase());
    let has_upper = hex.bytes().any(|b| b.is_ascii_uppercase());
    if has_lower && has_upper && checksummed(&address) != hex {
        return Err(format!("{s:?} has a bad EIP-55 checksum"));
    }
    Ok(address)
}

/// An address in EIP-55 form, without its `0x`: a hex letter is upper case when the matching
/// nibble of the Keccak-256 hash of the lowercase address is 8 or more.
pub fn checksummed(address: &[u8; 20]) -> String {
    let lower = hex::encode(address);
    let hash = keccak256(&[lower.as_bytes()]);
    lower
        .char_indices()
        .map(|(i, c)| {
            let nibble = (hash[i / 2] >> (if i % 2 == 0 { 4 } else { 0 })) & 0x0f;
            if c.is_ascii_alphabetic() && nibble >= 8 {
                c.to_ascii_uppercase()
            } else {
                c
            }
        })
        .collect()
}

/// Parses an unsigned 256-bit integer, in decimal or as `0x` hex, into its big-endian word.
pub fn parse_uint256(s: &str) -> Result<[u8; 32], String> {
    let mut word = [0u8; 32];
    if let Some(hex) = strip_0x(s) {
        if hex.is_empty() || hex.len() > 64 {
            return Err(format!("{s:?} isn't a uint256"));
        }
        let padded = format!("{hex:0>64}");
        hex::decode_to_slice(&padded, &mut word).map_err(|e| format!("{s:?} isn't hex: {e}"))?;
        return Ok(word);
    }
    if s.is_empty() || !s.bytes().all(|b| b.is_ascii_digit()) {
        return Err(format!("{s:?} isn't a uint256"));
    }
    for digit in s.bytes().map(|b| b - b'0') {
        // word = word * 10 + digit, from the least significant byte up.
        let mut carry = u16::from(digit);
        for byte in word.iter_mut().rev() {
            let v = u16::from(*byte) * 10 + carry;
            *byte = (v & 0xff) as u8;
            carry = v >> 8;
        }
        if carry != 0 {
            return Err(format!("{s:?} is more than a uint256 holds"));
        }
    }
    Ok(word)
}

/// The ABI encoding of a leaf's values, as Solidity's `abi.encode` gives.
pub fn encode(kinds: &[Kind], values: &[&str]) -> Result<Vec<u8>, String> {
    if kinds.len() != values.len() {
        return Err(format!("{} values given for {} types", values.len(), kinds.len()));
    }
    let mut out = Vec::with_capacity(32 * kinds.len());
    for (kind, value) in kinds.iter().zip(values) {
        out.extend_from_slice(&kind.encode(value)?);
    }
    Ok(out)
}

/// A leaf's hash from its ABI encoding: `keccak256(bytes.concat(keccak256(encoded)))`.
pub fn leaf_hash(encoded: &[u8]) -> Hash {
    keccak256(&[&keccak256(&[encoded])])
}

/// The hash of two nodes, the smaller first, as `MerkleProof` hashes them. Comparing the bytes
/// in order is comparing them as big-endian numbers, as Solidity compares `bytes32`.
pub fn hash_pair(a: &Hash, b: &Hash) -> Hash {
    if a <= b {
        keccak256(&[a, b])
    } else {
        keccak256(&[b, a])
    }
}

/// A built tree.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Tree {
    nodes: Vec<Hash>,
    /// Where each leaf, in the order given, ended up in `nodes`.
    positions: Vec<usize>,
}

impl Tree {
    /// Builds the tree from its leaves' hashes, as `StandardMerkleTree.of` does with its default
    /// of sorting the leaves. `None` for no leaves, which the library refuses too.
    pub fn new(leaf_hashes: &[Hash]) -> Option<Tree> {
        let n = leaf_hashes.len();
        if n == 0 {
            return None;
        }
        let len = 2 * n - 1;
        // A stable sort, as JavaScript's is, so equal leaves keep the order they were given in.
        let mut order: Vec<usize> = (0..n).collect();
        order.sort_by(|&a, &b| leaf_hashes[a].cmp(&leaf_hashes[b]));

        let mut nodes = vec![[0u8; 32]; len];
        let mut positions = vec![0; n];
        for (i, &leaf) in order.iter().enumerate() {
            nodes[len - 1 - i] = leaf_hashes[leaf];
            positions[leaf] = len - 1 - i;
        }
        for i in (0..len - n).rev() {
            nodes[i] = hash_pair(&nodes[2 * i + 1], &nodes[2 * i + 2]);
        }
        Some(Tree { nodes, positions })
    }

    /// The root.
    pub fn root(&self) -> Hash {
        self.nodes[0]
    }

    /// How many leaves the tree has.
    pub fn len(&self) -> usize {
        self.positions.len()
    }

    /// Always false: a tree has at least one leaf.
    pub fn is_empty(&self) -> bool {
        self.positions.is_empty()
    }

    /// Where the leaf given `index`th sits in the array, as the library's `treeIndex`.
    pub fn position(&self, index: usize) -> Option<usize> {
        self.positions.get(index).copied()
    }

    /// The proof for the leaf given `index`th: its sibling, then each ancestor's sibling, up to
    /// the root. `None` if there's no such leaf.
    pub fn proof(&self, index: usize) -> Option<Vec<Hash>> {
        let position = self.position(index)?;
        Some(sibling_positions(position).map(|s| self.nodes[s]).collect())
    }
}

/// The positions in the array of a node's sibling, then of each ancestor's sibling, up to the
/// root: an odd position's sibling is the next, an even one's the one before, and a node's parent
/// is at `(i - 1) / 2`.
fn sibling_positions(mut i: usize) -> impl Iterator<Item = usize> {
    std::iter::from_fn(move || {
        if i == 0 {
            return None;
        }
        let sibling = if i % 2 == 1 { i + 1 } else { i - 1 };
        i = (i - 1) / 2;
        Some(sibling)
    })
}

/// Checks a proof as `MerkleProof.verify` does: hash the leaf with each sibling in turn, and
/// compare the result with the root.
pub fn verify(leaf: &Hash, proof: &[Hash], root: &Hash) -> bool {
    proof
        .iter()
        .fold(*leaf, |node, sibling| hash_pair(&node, sibling))
        == *root
}

/// Writes a hash as Ethereum shows one: `0x` and lowercase hex.
pub fn to_0x(h: &Hash) -> String {
    format!("0x{}", hex::encode(h))
}

/// Parses a `0x`-prefixed 32-byte hash.
pub fn from_0x(s: &str) -> Result<Hash, String> {
    let word = Kind::Bytes32.encode(s)?;
    Ok(word)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn uint256_parses_decimal_and_hex_and_refuses_overflow() {
        let max = "115792089237316195423570985008687907853269984665640564039457584007913129639935";
        assert_eq!(parse_uint256(max).unwrap(), [0xff; 32]);
        assert!(parse_uint256(&format!("{max}0")).is_err());
        assert!(
            parse_uint256("115792089237316195423570985008687907853269984665640564039457584007913129639936")
                .is_err()
        );
        let mut thousand = [0u8; 32];
        thousand[30] = 0x03;
        thousand[31] = 0xe8;
        assert_eq!(parse_uint256("1000").unwrap(), thousand);
        assert_eq!(parse_uint256("0x3e8").unwrap(), thousand);
        assert_eq!(parse_uint256("0").unwrap(), [0u8; 32]);
        for bad in ["", "-1", "1.5", "0x", "12a", " 1"] {
            assert!(parse_uint256(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn addresses_with_a_bad_checksum_are_refused() {
        // The EIP-55 examples.
        for good in [
            "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed",
            "0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359",
            "0xdbF03B407c01E7cD3CBea99509d93f8DDDC8C6FB",
            "0xD1220A0cf47c7B9Be7A2E6BA89F429762e7b9aDb",
        ] {
            let address = parse_address(good).unwrap();
            assert_eq!(format!("0x{}", checksummed(&address)), good);
            assert!(parse_address(&good.to_lowercase()).is_ok());
            assert!(parse_address(&format!("0x{}", good[2..].to_uppercase())).is_ok());
        }
        assert!(parse_address("0x5aaeb6053F3E94C9b9A09f33669435E7Ef1BeAed").is_err());
        assert!(parse_address("5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed").is_err());
        assert!(parse_address("0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeA").is_err());
    }

    #[test]
    fn values_must_match_their_types() {
        let kinds = Kind::parse_list("address,uint256").unwrap();
        assert!(encode(&kinds, &["0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"]).is_err());
        assert!(encode(&kinds, &["1", "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"]).is_err());
        assert!(Kind::parse_list("address,string").is_err());
        assert!(Kind::Bool.encode("1").is_err());
        assert!(Kind::Bytes32.encode("0x00").is_err());
    }

    #[test]
    fn every_kind_parses_from_its_own_name() {
        for name in ["address", "uint256", "bytes32", "bool"] {
            assert_eq!(Kind::parse(name).unwrap().name(), name);
        }
    }

    #[test]
    fn a_tree_of_one_leaf_is_its_leaf() {
        let leaf = leaf_hash(&[0u8; 32]);
        let tree = Tree::new(&[leaf]).unwrap();
        assert_eq!(tree.root(), leaf);
        assert_eq!(tree.len(), 1);
        assert!(!tree.is_empty());
        assert_eq!(tree.proof(0).unwrap(), Vec::<Hash>::new());
        assert!(verify(&leaf, &[], &tree.root()));
        assert!(Tree::new(&[]).is_none());
        assert!(tree.proof(1).is_none());
    }
}

/// Kani proofs of the array arithmetic, for every tree of up to 2^20 leaves.
#[cfg(kani)]
mod verification {
    use super::*;

    #[kani::proof]
    fn every_inner_nodes_children_are_in_the_array() {
        let n: usize = kani::any();
        kani::assume(n >= 1 && n <= 1 << 20);
        let len = 2 * n - 1;
        let i: usize = kani::any();
        kani::assume(i < len - n);
        assert!(2 * i + 2 < len);
    }

    #[kani::proof]
    #[kani::unwind(23)]
    fn a_leafs_proof_reads_only_nodes_in_the_array() {
        let n: usize = kani::any();
        kani::assume(n >= 1 && n <= 1 << 20);
        let len = 2 * n - 1;
        let leaf: usize = kani::any();
        kani::assume(leaf >= len - n && leaf < len);
        for sibling in sibling_positions(leaf) {
            assert!(sibling < len);
        }
    }
}
