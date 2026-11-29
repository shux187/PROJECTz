//! Any payment a proposal can hold, signed with a fixed key: the signature checks, and changing
//! the payment, or one byte of the signature, makes it fail.

#![no_main]

use libfuzzer_sys::fuzz_target;
use treasury::proposal::{self, Proposal, Signature};

const TREASURY: &str = "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY";
const DESTINATION: &str = "rrrrrrrrrrrrrrrrrrrrBZbvji";
/// The documented seed of a standalone ledger's genesis account, only for this test.
const SEED: &str = "snoPBrXtMeMyMHUVTgbuqAfg1SUTb";

fuzz_target!(|input: (u64, u32, u32, u16, Option<u32>, u8)| {
    let (amount, ticket, fee, flip, tag, mask) = input;
    let Ok(p) = Proposal::payment(TREASURY, DESTINATION, amount, tag, ticket, u64::from(fee))
    else {
        return;
    };
    let s = proposal::sign(&p, SEED).expect("a fixed key signs");
    proposal::check(&p, &s).expect("its own signature checks");
    // Another amount.
    if let Ok(other) = Proposal::payment(
        TREASURY,
        DESTINATION,
        amount ^ 1,
        tag,
        ticket,
        u64::from(fee),
    ) {
        assert!(
            proposal::check(&other, &s).is_err(),
            "a changed proposal's signature is refused"
        );
    }
    // One byte of the signature changed.
    let mut bytes = hex::decode(&s.signature).unwrap();
    let i = usize::from(flip) % bytes.len();
    bytes[i] ^= mask | 1;
    let forged = Signature {
        signature: hex::encode_upper(bytes),
        ..s
    };
    assert!(
        proposal::check(&p, &forged).is_err(),
        "a changed signature is refused"
    );
});
