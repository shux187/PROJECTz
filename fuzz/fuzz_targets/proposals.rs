//! Any JSON as a proposal file: reading it never panics, and one it accepts writes back to the
//! same proposal and signatures, has an ID, and is described.

#![no_main]

use libfuzzer_sys::fuzz_target;
use treasury::proposal;

fuzz_target!(|data: &[u8]| {
    let Ok(file) = serde_json::from_slice::<serde_json::Value>(data) else {
        return;
    };
    let Ok((p, sigs)) = proposal::from_file(&file) else {
        return;
    };
    let written = proposal::to_file(&p, &sigs).expect("an accepted proposal is written");
    let (again, sigs_again) = proposal::from_file(&written).expect("a written proposal is read");
    assert_eq!((again, sigs_again), (p.clone(), sigs.clone()));
    assert_eq!(p.id().unwrap().len(), 64);
    let _ = p.describe();
    // Its signatures, whatever they are, are checked without panicking.
    for s in &sigs {
        let _ = proposal::check(&p, s);
    }
});
