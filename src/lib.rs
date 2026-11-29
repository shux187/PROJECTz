//! A treasury on the XRP Ledger whose payments need enough weight of signers, with signatures
//! collected offline and tickets so that payments can be made in any order.
//!
//! - [`signers`]: weighted signer lists, checked as the ledger checks them, so a quorum is always
//!   reachable.
//! - [`proposal`]: a payment, or more tickets, waiting for signatures. Each signer signs it on
//!   their own machine, offline, and the signatures are combined in the order the ledger requires
//!   once their weight meets the quorum. A proposal changed after anyone signed it is refused.
//! - [`tickets`]: tickets, which free payments from the account's sequence, so one waiting for
//!   signatures never holds up another.
//! - [`ledger`]: reading the treasury from a server, and sending to it.

#![forbid(unsafe_code)]

pub mod address;
mod keys;
pub mod ledger;
pub mod proposal;
pub mod signers;
pub mod tickets;

pub use proposal::{Proposal, Signature};
pub use signers::{Signer, SignerList};

/// What can go wrong.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// Input that isn't valid: a seed, an address, a signer list, a proposal or a signature.
    #[error("{0}")]
    Invalid(String),
    /// The server couldn't be reached, or sent something unexpected.
    #[error("{0}")]
    Server(String),
    /// The server answered a request with an error.
    #[error("{method}: {code}{}", if .message.is_empty() { String::new() } else { format!(": {}", .message) })]
    Rpc {
        method: String,
        code: String,
        message: String,
    },
    /// The ledger refused a transaction, or included it with a failure code.
    #[error("{code}{}", if .message.is_empty() { String::new() } else { format!(": {}", .message) })]
    Refused { code: String, message: String },
}

/// This crate's results.
pub type Result<T> = std::result::Result<T, Error>;
