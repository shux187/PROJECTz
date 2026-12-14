# Changelog

All notable changes to Chainlink Log-Triggered Auto-Refund are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/). Release tags are `p115-vX.Y.Z`.

## [1.0.0] - 2026-12-14

### Added

- `AutoRefund`, an escrow of payments in the native token that takes reports from Chainlink's forwarder. A report refunds a payment only if it comes from the expected workflow and owner, names one of the escrow's own payments with that payment's shipment, and the carrier has recorded the delivery as failed.
- `DeliveryTracker`, the carrier's record of each delivery, whose `DeliveryFailed` events trigger the workflow.
- A Chainlink CRE workflow in Go, with CRE's Go SDK, built to WebAssembly. It watches the tracker's `DeliveryFailed` events once finalized, asks the escrow which payment is due a refund, and writes a signed report that refunds it.
- `MockForwarder`, a stand-in for Chainlink's KeystoneForwarder 1.0.0 that routes reports as the real one does but checks no signatures.
- Unit, fuzz and invariant tests with Foundry, and the workflow's tests with the SDK's test runtime and Go's fuzzing.
- Test vectors that the Solidity and Go tests both check, so the escrow and the workflow agree on every byte of a report.
- An end-to-end test that runs the workflow's handler against the contracts on anvil.
- hevm properties, an Echidna and Medusa harness, and ten planted bugs, each caught by the tests and by Echidna and Medusa, and seven by hevm.
- A demo on a local chain, and on a fork of Sepolia with Chainlink's own forwarders.
- CI: the build and tests, coverage, the demo, the workflow's WebAssembly build, fuzzing, the end-to-end test, the property tools, and Slither, Wake, forge lint, golangci-lint, gosec, govulncheck, OSV-Scanner and gitleaks.
- The project report, in LaTeX, in `docs/report/`, with its PDF, which CI also builds and uploads as the `report` artifact.

### Changed

- The plan moved from Chainlink Automation to Chainlink's CRE, which replaced Automation and Functions in 2026.

### Removed

- The skeleton's `ILogAutomation` interface and its placeholder tests.
