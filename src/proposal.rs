//! A payment waiting for signatures.

use crate::Result;
use crate::signers::SignerList;

/// What's proposed, before anyone signs.
#[derive(Debug, Clone)]
pub struct Proposal {
    pub id: String,
    pub destination: String,
    pub drops: u64,
    pub ticket: u32,
    pub memo: String,
}

/// One signer's signature of a proposal.
#[derive(Debug, Clone)]
pub struct Signature {
    pub account: String,
    pub public_key: String,
    pub signature: String,
}

/// Signs a proposal, offline.
pub fn sign(proposal: &Proposal, seed: &str) -> Result<Signature> {
    todo!("not built yet")
}

/// The signed transaction, once the quorum is met.
pub fn combine(
    proposal: &Proposal,
    signatures: &[Signature],
    list: &SignerList,
) -> Result<Vec<u8>> {
    todo!("not built yet")
}

impl Proposal {
    /// What identifies the proposal, so a changed one is noticed.
    pub fn digest(&self) -> [u8; 32] {
        todo!("not built yet")
    }
}
