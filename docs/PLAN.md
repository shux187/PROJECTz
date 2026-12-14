# Plan for Chainlink Cross-Chain Governance Messenger

A vote passed on one test network is carried out on another through Chainlink CCIP, with failed messages kept so they can be retried.

CCIP runs version 2.0.0 on the test networks, with its Router 1.2.0 on each chain. The contracts use CCIP's client library and interfaces, which are MIT-licensed, copied unmodified. Its Router and ramps are under the Business Source License, so the tests' router is written from scratch, after the Router's behaviour.

## To build

- [x] A proposal's actions encoded once, and checked on arrival.
- [x] A delay on the far side before anything runs, in which it can be cancelled.
- [x] Failed messages kept, and retried without voting again.
- [x] Expiry, so an old decision can't surface later.

## Files

- [x] `src/GovernanceSender.sol`: The side where votes are held
- [x] `src/GovernanceReceiver.sol`: The side where decisions are carried out
- [x] `src/Action.sol`: One call a decision makes, and the limits on a proposal
- [x] `src/vendor/ccip/`: CCIP's client library and interfaces, vendored
- [x] `test/mocks/MockRouter.sol`: A stand-in for CCIP's router, for the tests and the demo

## Tests

- [x] A passed vote runs on the other chain.
- [x] Nothing runs before its delay.
- [x] A decision from a stranger is refused.
- [x] A cancelled decision never runs.
- [x] A failed decision can be retried.
- [x] An executed decision can't run again.
- [x] An expired decision never runs.

## Done when

- [x] Tests pass locally and in CI, with coverage reported.
- [x] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [x] All 16 README sections are complete, with real output in Usage.
- [x] An independent audit has approved the exact commit: 412e628, which the release changes only in its documentation.
