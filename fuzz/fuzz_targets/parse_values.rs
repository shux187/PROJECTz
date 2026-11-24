//! Any text, through every parser: none may panic, and what parses must mean what it says.

#![no_main]

use libfuzzer_sys::fuzz_target;
use merkle_lab::hash;
use merkle_lab::openzeppelin::{Kind, checksummed, parse_address, parse_uint256};

fuzz_target!(|text: &str| {
    for kind in [Kind::Address, Kind::Uint256, Kind::Bytes32, Kind::Bool] {
        let _ = kind.encode(text);
    }
    let _ = Kind::parse_list(text);
    let _ = hash::from_hex(text);
    if let Ok(h) = hash::from_display_hex(text) {
        assert_eq!(hash::from_display_hex(&hash::to_display_hex(&h)), Ok(h));
    }
    // An address that parses gives the same bytes back in its EIP-55 form.
    if let Ok(address) = parse_address(text) {
        assert_eq!(parse_address(&format!("0x{}", checksummed(&address))), Ok(address));
    }
    // A decimal that fits in a u128 parses to the same number.
    if text.bytes().all(|b| b.is_ascii_digit()) {
        if let Ok(n) = text.parse::<u128>() {
            let word = parse_uint256(text).unwrap();
            assert_eq!(word[..16], [0u8; 16]);
            assert_eq!(u128::from_be_bytes(word[16..].try_into().unwrap()), n);
        }
    }
});
