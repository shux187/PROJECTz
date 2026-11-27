# Plan for Chainlink Cross-Chain Governance Messenger

A vote passed on one test network is carried out on another through Chainlink CCIP, with failed messages kept so they can be retried.

## To build

- [ ] A proposal's actions encoded once, and checked on arrival.
- [ ] A delay on the far side before anything runs, in which it can be cancelled.
- [ ] Failed messages kept, and retried without voting again.
- [ ] Expiry, so an old decision can't surface later.

## Files

- [ ] `contracts/GovernanceSender.sol`: The side where votes are held
- [ ] `contracts/GovernanceReceiver.sol`: The side where decisions are carried out

## Tests

- [ ] A passed vote runs on the other chain.
- [ ] Nothing runs before its delay.
- [ ] A decision from a stranger is refused.
- [ ] A cancelled decision never runs.
- [ ] A failed decision can be retried.
- [ ] An executed decision can't run again.
- [ ] An expired decision never runs.

## Done when

- [ ] Tests pass locally and in CI, with coverage reported.
- [ ] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [ ] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.
