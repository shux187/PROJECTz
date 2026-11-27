//! Reading and sending to a server.

use crate::Result;

/// An XRP Ledger server, over JSON-RPC.
#[derive(Debug, Clone)]
pub struct Ledger {
    pub url: String,
}

impl Ledger {
    /// Sends a signed transaction, and follows it until it's validated.
    pub fn submit(&self, blob: &[u8]) -> Result<String> {
        todo!("not built yet")
    }
}
