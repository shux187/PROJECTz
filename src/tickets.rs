//! Tickets, which free transactions from the account's sequence. A transaction using a ticket has a
//! `Sequence` of 0 and the ticket's number as its `TicketSequence`, so it can be sent whenever its
//! signatures are ready, in any order with the others, and the ledger uses each ticket only once.

use std::collections::BTreeSet;

use crate::{Error, Result};

/// The most tickets one TicketCreate makes, and an account may hold.
pub const MAX_TICKETS: u32 = 250;

/// The lowest of the treasury's tickets that no proposal has taken, so two proposals never share
/// one, which would leave the second unusable once the first is sent.
pub fn reserve(available: &[u32], taken: &[u32]) -> Result<u32> {
    let taken: BTreeSet<u32> = taken.iter().copied().collect();
    available
        .iter()
        .copied()
        .filter(|t| !taken.contains(t))
        .min()
        .ok_or_else(|| {
            Error::Invalid(
                "every ticket is taken by a proposal: make more with a tickets proposal".into(),
            )
        })
}

/// Checks a number of tickets to make: 1 to 250.
pub fn check_count(count: u32) -> Result<()> {
    if count == 0 || count > MAX_TICKETS {
        return Err(Error::Invalid(format!(
            "a TicketCreate makes 1 to {MAX_TICKETS} tickets, not {count}"
        )));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_lowest_free_ticket_is_reserved() {
        assert_eq!(reserve(&[12, 10, 11], &[]).unwrap(), 10);
        assert_eq!(reserve(&[12, 10, 11], &[10, 99]).unwrap(), 11);
        assert!(reserve(&[10, 11], &[10, 11]).is_err());
        assert!(reserve(&[], &[]).is_err());
    }

    #[test]
    fn counts() {
        assert!(check_count(1).is_ok() && check_count(250).is_ok());
        assert!(check_count(0).is_err() && check_count(251).is_err());
    }
}
