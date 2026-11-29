//! Any JSON as a signer list from the ledger, and any text as a signer: reading never panics, and a
//! list that checks out can always reach its quorum, and writes back to itself.

#![no_main]

use libfuzzer_sys::fuzz_target;
use treasury::signers::{Signer, SignerList};

const OWNER: &str = "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh";

fuzz_target!(|data: &[u8]| {
    if let Ok(text) = std::str::from_utf8(data) {
        let _ = Signer::parse(text);
    }
    let Ok(v) = serde_json::from_slice::<serde_json::Value>(data) else {
        return;
    };
    let Ok(list) = SignerList::from_ledger(&v) else {
        return;
    };
    if list.check(OWNER).is_ok() {
        let all: Vec<&str> = list.signers.iter().map(|s| s.account.as_str()).collect();
        assert!(
            list.weight(&all) >= list.quorum,
            "a checked quorum is reachable"
        );
        let tx = list
            .set_tx(OWNER)
            .expect("a checked list makes its transaction");
        assert_eq!(
            SignerList::from_ledger(&tx).expect("its transaction reads back"),
            list
        );
    }
});
