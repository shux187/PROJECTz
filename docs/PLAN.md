# Plan for XRPL Weighted Multi-Sign Treasury

A treasury on the XRP Ledger whose payments need enough weight of signers, with signatures collected offline and tickets so that payments can be made in any order.

## Built

- [x] Weighted signer lists, checked so a quorum is always reachable.
- [x] A proposal file that each signer checks and signs offline.
- [x] Combining signatures in the order the ledger requires.
- [x] Tickets, so a slow payment never blocks another.
- [x] Refusing a proposal that has changed since anyone signed it.

## Files

- [x] `src/signers.rs`: Signer lists and their weights
- [x] `src/proposal.rs`: A payment waiting for signatures
- [x] `src/tickets.rs`: Tickets, which free payments from sequence order
- [x] `src/ledger.rs`: Reading and sending to a server
- [x] `src/keys.rs` and `src/address.rs`: Keys, signatures and addresses
- [x] `src/main.rs`: The command
- [x] `examples/stage.rs`: The accounts for the README's example

## Tests

- [x] Signatures from a quorum are accepted by xrpld.
- [x] One weight short of the quorum is refused before sending.
- [x] Signers are put in the order the ledger requires.
- [x] A changed proposal invalidates its signatures.
- [x] Payments succeed out of order with tickets.
- [x] A ticket is never used twice.
- [x] An unreachable quorum is refused.

## Done when

- [ ] Tests pass locally and in CI, with coverage reported.
- [ ] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [x] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.

## Needed from the owner

- Docker, for a local xrpld.
