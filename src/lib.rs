//! Three Merkle trees that blockchains and logs use, side by side, with their proofs.
//!
//! - [`bitcoin`]: the tree in every Bitcoin block header, with its duplicated last node and the
//!   CVE-2012-2459 mutation it allows.
//! - [`rfc6962`]: Certificate Transparency's tree, from RFC 6962 and RFC 9162, with domain
//!   separation, inclusion proofs and consistency proofs.
//! - [`openzeppelin`]: OpenZeppelin's `StandardMerkleTree`, the tree Ethereum airdrops and
//!   allowlists check with `MerkleProof.verify`.
//!
//! Each is tested against another implementation: real Bitcoin blocks, Go's
//! `transparency-dev/merkle`, and OpenZeppelin's JavaScript library.

#![forbid(unsafe_code)]

pub mod bitcoin;
pub mod hash;
pub mod openzeppelin;
pub mod rfc6962;
