//! Tickets, which free payments from sequence order.

use crate::Result;

/// One ticket of the treasury's.
#[derive(Debug, Clone)]
pub struct Ticket {
    pub sequence: u32,
    pub used: bool,
}

/// Takes a ticket no proposal has.
pub fn reserve(available: &[Ticket]) -> Result<Ticket> {
    todo!("not built yet")
}
