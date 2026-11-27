//! A treasury on the XRP Ledger whose payments need enough weight of signers, with signatures
//! collected offline and tickets so that payments can be made in any order.
//!
//! It's a skeleton: every function panics until it's built.

#![allow(unused_variables)]

pub mod ledger;
pub mod proposal;
pub mod signers;
pub mod tickets;

/// Why something failed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Error {
    /// The input isn't what it should be, and why.
    Invalid(String),
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Error::Invalid(why) => f.write_str(why),
        }
    }
}

impl std::error::Error for Error {}

/// This crate's results.
pub type Result<T> = std::result::Result<T, Error>;
