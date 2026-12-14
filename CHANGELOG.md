# Changelog

All notable changes to Chainlink Cross-Chain Governance Messenger are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/). Release tags are `p117-vX.Y.Z`.

## [1.0.0] - 2026-12-14

### Added

- `GovernanceSender`, where a fixed set of voters approves proposals for another chain, each encoded once, and anyone sends a passed one through Chainlink CCIP, once, before it expires.
- `GovernanceReceiver`, which takes decisions only from CCIP's router, only from the sender on its chain, and only once; queues each for a delay in which a guardian can cancel it; carries out the actions voted on, all or none; keeps a failed decision for anyone to retry; and never runs an expired one. Its delay and guardian change only through a decision.
- CCIP's client library and interfaces, version 2.0.0, vendored unmodified from chainlink-ccip, and `MockRouter`, a stand-in for CCIP's router written after its Router 1.2.0.
- Unit, fuzz and invariant tests with Foundry, hevm properties, an Echidna and Medusa harness, and planted bugs that each check must catch.
- A demo on a local chain, and on forks of Sepolia and Base Sepolia with CCIP's own routers.
- CI: the build and tests, coverage, the demo, the property tools, and Slither, Wake, forge lint, OSV-Scanner and gitleaks.

### Removed

- The skeleton's Hardhat set-up and placeholder tests, and the CodeQL workflow, as CodeQL doesn't analyse Solidity.
