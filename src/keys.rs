//! Deriving keys from seeds, signing with them, and checking signatures.
//!
//! Keys are derived with `xrpl-rust`, but nothing is signed or checked with it, for two reasons:
//!
//! - **Its `keypairs::sign` can't use one secp256k1 key in sixteen.** It strips every leading zero
//!   digit from a private key, where it should strip only the two-digit `00` prefix, so a key
//!   whose value starts with a zero digit loses a digit it needs. In P104, where this file comes
//!   from, 94 of 1,500 seeds from xrpld failed that way in 2.0.0-beta.1, and 92 of 1,500 in 1.3.0.
//!   Its `derive_keypair` signs a test message, so it fails for the same keys.
//! - **It panics on a malformed public or private key,** and a public key comes from a proposal
//!   file, which anyone may have written.
//!
//! So signing and checking use the crates `xrpl-rust` is built on, directly. Checking is at least
//! as strict as the ledger's, so a signature counted here is one the ledger accepts.

use ed25519_dalek::{Signer, SigningKey, VerifyingKey};
use secp256k1::ecdsa::Signature;
use secp256k1::{Message, PublicKey, Secp256k1, SecretKey};
use sha2::{Digest, Sha512};
use xrpl::constants::CryptoAlgorithm;
use xrpl::core::addresscodec::decode_seed;
use xrpl::core::keypairs::{self, CryptoImplementation};

use crate::Error;

/// What comes before a secp256k1 private key's 64 hex digits.
const SECP256K1_PREFIX: &str = "00";
/// What comes before an Ed25519 key's 64 hex digits, public or private.
const ED25519_PREFIX: &str = "ED";

/// Derives a seed's public and private keys, in hex with the ledger's prefixes. An `sEd...` seed
/// gives Ed25519 keys, and any other secp256k1 keys. Each key is checked by signing and verifying.
pub(crate) fn derive(seed: &str) -> Result<(String, String), Error> {
    // Nothing about the seed, not even why it failed, goes into the error.
    let invalid = || Error::Invalid("that isn't a valid seed".into());
    let (entropy, algorithm) = decode_seed(seed).map_err(|_| invalid())?;
    let (public, private) = match algorithm {
        CryptoAlgorithm::SECP256K1 => keypairs::Secp256k1.derive_keypair(&entropy, false),
        CryptoAlgorithm::ED25519 => keypairs::Ed25519.derive_keypair(&entropy, false),
    }
    .map_err(|_| invalid())?;
    let probe = b"treasury: does this key sign what it verifies?";
    if !verify(probe, &sign(probe, &private)?, &public) {
        return Err(invalid());
    }
    Ok((public, private))
}

/// The 32 bytes of a key's 64 hex digits, or `None` if they aren't that.
fn bytes32(digits: &str) -> Option<[u8; 32]> {
    let mut bytes = [0u8; 32];
    hex::decode_to_slice(digits, &mut bytes).ok()?;
    Some(bytes)
}

/// The digest secp256k1 signatures sign: the first half of SHA-512.
fn half(message: &[u8]) -> Message {
    let mut half = [0u8; 32];
    half.copy_from_slice(&Sha512::digest(message)[..32]);
    Message::from_digest(half)
}

/// Signs `message` as the ledger does, returning the signature in upper-case hex: a DER ECDSA
/// signature of its SHA-512Half for a `00...` key, and an Ed25519 signature of the message itself
/// for an `ED...` key.
pub(crate) fn sign(message: &[u8], private_key: &str) -> Result<String, Error> {
    let invalid = || Error::Invalid("the private key isn't valid".into());
    if let Some(digits) = private_key.strip_prefix(SECP256K1_PREFIX) {
        let key = bytes32(digits)
            .and_then(|b| SecretKey::from_byte_array(&b).ok())
            .ok_or_else(invalid)?;
        let signature = Secp256k1::signing_only().sign_ecdsa(&half(message), &key);
        Ok(hex::encode_upper(signature.serialize_der()))
    } else if let Some(digits) = private_key.strip_prefix(ED25519_PREFIX) {
        let key = SigningKey::from_bytes(&bytes32(digits).ok_or_else(invalid)?);
        Ok(hex::encode_upper(key.sign(message).to_bytes()))
    } else {
        Err(invalid())
    }
}

/// Whether `signature` is `public_key`'s signature of `message`, and one the ledger would accept.
/// A malformed key or signature is simply not valid.
pub(crate) fn verify(message: &[u8], signature: &str, public_key: &str) -> bool {
    let Ok(signature) = hex::decode(signature) else {
        return false;
    };
    if let Some(digits) = public_key.strip_prefix(ED25519_PREFIX) {
        // verify_strict also refuses the weak keys a plain check lets sign anything.
        let Some(Ok(key)) = bytes32(digits).map(|b| VerifyingKey::from_bytes(&b)) else {
            return false;
        };
        let Ok(signature) = ed25519_dalek::Signature::from_slice(&signature) else {
            return false;
        };
        key.verify_strict(message, &signature).is_ok()
    } else {
        // A compressed key only: 33 bytes starting 02 or 03.
        let Ok(key) = hex::decode(public_key) else {
            return false;
        };
        if key.len() != 33 {
            return false;
        }
        let (Ok(key), Ok(parsed)) = (PublicKey::from_slice(&key), Signature::from_der(&signature))
        else {
            return false;
        };
        // One encoding for each signature, and libsecp256k1 refuses one with a high S.
        parsed.serialize_der()[..] == signature[..]
            && Secp256k1::verification_only()
                .verify_ecdsa(&half(message), &parsed, &key)
                .is_ok()
    }
}
