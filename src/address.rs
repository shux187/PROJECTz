//! Classic addresses, and the account IDs they encode.

use xrpl::core::addresscodec::{decode_classic_address, encode_classic_address};

use crate::{Error, Result};

/// The 20-byte account ID a classic address encodes, if it's an address as the ledger writes it:
/// a valid checksum, and no extra leading `r`s, which would decode to the same account.
pub fn account_id(address: &str) -> Result<[u8; 20]> {
    let bad = || Error::Invalid(format!("{:.60?} isn't an address", address));
    if address.len() < 25 || address.len() > 35 || !address.starts_with('r') {
        return Err(bad());
    }
    let bytes = decode_classic_address(address).map_err(|_| bad())?;
    let id: [u8; 20] = bytes.as_slice().try_into().map_err(|_| bad())?;
    if encode_classic_address(&id).map_err(|_| bad())? != address {
        return Err(bad());
    }
    Ok(id)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses() {
        for good in [
            "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh",
            "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY",
            "rrrrrrrrrrrrrrrrrrrrrhoLvTp",
        ] {
            assert!(account_id(good).is_ok(), "{good}");
        }
        for bad in [
            "",
            "rHb9",
            "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTi",
            "rrHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh",
            "XVLhHMPHU98es4dbozjVtdWzVrDjtV18pX8yuPT",
            "snoPBrXtMeMyMHUVTgbuqAfg1SUTb",
            "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyT0",
        ] {
            assert!(account_id(bad).is_err(), "{bad:?}");
        }
        assert_eq!(
            account_id("rrrrrrrrrrrrrrrrrrrrBZbvji").unwrap()[19],
            1,
            "the account ID of ACCOUNT_ONE ends in 1"
        );
    }
}
