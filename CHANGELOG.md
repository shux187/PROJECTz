# Changelog

All notable changes to Chainlink Stale Price Guard are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/). Release tags are `p113-vX.Y.Z`.

## [1.0.0] - 2026-12-04

### Added

- `StalePriceGuard`, a Vyper contract that consumes a Chainlink price feed and answers only with a price it can stand behind: from a finished round, positive, not from the future, no older than a maximum age, within the bounds it was given, and scaled exactly to eighteen decimals.
- A check of an L2's sequencer uptime feed, refusing any price while the sequencer is down, and until it has been back up for a grace period.
- `price()`, which reverts with the reason, and `try_price()` and `check()`, which don't revert, whatever the feeds answer: `check()` says why a price is refused, in one of ten codes.
- Feeds read with `raw_call`, so a feed that reverts, answers too little data or too much, answers words out of range, or spends all its gas is refused rather than breaking the caller.
- `MockFeed`, a feed for tests whose every field can be set, and which can revert.
- Tests with titanoboa, with Hypothesis properties, hostile feeds, and line coverage of the Vyper contracts themselves.
- A Solidity harness, in `harness/`, that deploys the guard's compiled bytecode, which hevm proves agrees with a reference model for any well-formed answer and any block time, and Echidna and Medusa fuzz. A canary shows the fuzzers reach every verdict, and five planted bugs show the proof can fail.
- `scripts/demo.py`, which runs every case on titanoboa's local EVM, and reads Chainlink's ETH/USD feed on a fork of Sepolia.
- A security analysis in `docs/security-report.md`, with `scripts/security.sh` running the compiler's checks, a count of the guard's calls, pip-audit, OSV-Scanner and gitleaks, and `scripts/properties.sh` running hevm, Echidna, Medusa, the canary and the planted bugs.
- Project scaffold: community files, CI and CodeQL workflows.
