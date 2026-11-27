# Plan for XRPL Weighted Multi-Sign Treasury

A treasury on the XRP Ledger whose payments need enough weight of signers, with signatures collected offline and tickets so that payments can be made in any order.

## To build

- [ ] Weighted signer lists, checked so a quorum is always reachable.
- [ ] A proposal file that each signer checks and signs offline.
- [ ] Combining signatures in the order the ledger requires.
- [ ] Tickets, so a slow payment never blocks another.
- [ ] Refusing a proposal that has changed since anyone signed it.

## Files

- [ ] `src/signers.rs`: Signer lists and their weights
- [ ] `src/proposal.rs`: A payment waiting for signatures
- [ ] `src/tickets.rs`: Tickets, which free payments from sequence order
- [ ] `src/ledger.rs`: Reading and sending to a server

## Tests

- [ ] Signatures from a quorum are accepted by xrpld.
- [ ] One weight short of the quorum is refused before sending.
- [ ] Signers are put in the order the ledger requires.
- [ ] A changed proposal invalidates its signatures.
- [ ] Payments succeed out of order with tickets.
- [ ] A ticket is never used twice.
- [ ] An unreachable quorum is refused.

## Done when

- [ ] Tests pass locally and in CI, with coverage reported.
- [ ] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [ ] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.

## Needed from the owner

- Docker, for a local xrpld.
