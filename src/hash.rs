//! The 32-byte hashes every tree here is made of, and the hash functions they use.

use sha2::{Digest, Sha256};
use sha3::Keccak256;

/// A 32-byte hash, in the byte order it's hashed in.
pub type Hash = [u8; 32];

/// SHA-256 of the concatenation of `parts`.
pub fn sha256(parts: &[&[u8]]) -> Hash {
    let mut h = Sha256::new();
    for part in parts {
        h.update(part);
    }
    let mut out = [0u8; 32];
    out.copy_from_slice(&h.finalize());
    out
}

/// SHA-256 applied twice, as Bitcoin hashes transactions and its Merkle tree.
pub fn sha256d(parts: &[&[u8]]) -> Hash {
    sha256(&[&sha256(parts)])
}

/// Keccak-256, as Ethereum hashes, of the concatenation of `parts`. It's the hash Ethereum calls
/// SHA-3, though the padding differs from the standard's.
pub fn keccak256(parts: &[&[u8]]) -> Hash {
    let mut h = Keccak256::new();
    for part in parts {
        h.update(part);
    }
    let mut out = [0u8; 32];
    out.copy_from_slice(&h.finalize());
    out
}

/// Parses 64 hex characters as a hash, in the order given.
pub fn from_hex(s: &str) -> Result<Hash, String> {
    let bytes = hex::decode(s.trim()).map_err(|e| format!("{s:?} isn't hex: {e}"))?;
    bytes
        .try_into()
        .map_err(|b: Vec<u8>| format!("{s:?} is {} bytes, not 32", b.len()))
}

/// Writes a hash as hex, in the order given.
pub fn to_hex(h: &Hash) -> String {
    hex::encode(h)
}

/// Parses a hash shown in Bitcoin's reversed byte order, as block explorers show txids.
pub fn from_display_hex(s: &str) -> Result<Hash, String> {
    let mut h = from_hex(s)?;
    h.reverse();
    Ok(h)
}

/// Writes a hash in Bitcoin's reversed byte order.
pub fn to_display_hex(h: &Hash) -> String {
    let mut r = *h;
    r.reverse();
    hex::encode(r)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hex_must_be_32_bytes_and_round_trips_in_both_orders() {
        let h = from_hex(&"0123456789abcdef".repeat(4)).unwrap();
        assert_eq!(from_hex(&to_hex(&h)), Ok(h));
        assert_eq!(from_display_hex(&to_display_hex(&h)), Ok(h));
        assert_eq!(to_display_hex(&h)[..2], to_hex(&h)[62..]);
        assert!(from_hex("00").unwrap_err().contains("1 bytes, not 32"));
        assert!(from_hex(&"zz".repeat(32)).unwrap_err().contains("isn't hex"));
    }
}
