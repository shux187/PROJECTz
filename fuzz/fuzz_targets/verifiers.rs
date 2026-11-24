//! Any proof, of any size, for any position: the verifiers may refuse it, but must not panic, and
//! must refuse positions and sizes that can't exist.

#![no_main]

use libfuzzer_sys::fuzz_target;
use merkle_lab::{bitcoin, openzeppelin, rfc6962};

fuzz_target!(|input: (u64, u64, u64, Vec<[u8; 32]>, [u8; 32], [u8; 32])| {
    let (a, b, c, proof, leaf, root) = input;
    let index = usize::try_from(a).unwrap_or(usize::MAX);
    let valid = bitcoin::verify(&leaf, &bitcoin::Proof { index, siblings: proof.clone() }, &root);
    if proof.len() < 64 && index >> proof.len() != 0 {
        assert!(!valid);
    }
    if rfc6962::verify_inclusion(a, b, &leaf, &proof, &root) {
        assert!(a < b);
    }
    if rfc6962::verify_consistency(c, b, &leaf, &root, &proof) {
        assert!(c != 0 && c <= b);
    }
    let _ = openzeppelin::verify(&leaf, &proof, &root);
});
