//! Signer lists and their weights.

use crate::Result;

/// One signer, and how much they count.
#[derive(Debug, Clone)]
pub struct Signer {
    pub account: String,
    pub weight: u16,
}

/// Who can sign, and how much weight is needed.
#[derive(Debug, Clone)]
pub struct SignerList {
    pub signers: Vec<Signer>,
    pub quorum: u32,
}

impl SignerList {
    /// That the list is valid, and the quorum can be reached.
    pub fn check(&self) -> Result<()> {
        todo!("not built yet")
    }

    /// The combined weight of some signers.
    pub fn weight(&self, accounts: &[String]) -> u32 {
        todo!("not built yet")
    }
}
