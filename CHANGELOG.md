# Changelog

All notable changes to XRPL Weighted Multi-Sign Treasury are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/). Release tags are `p110-vX.Y.Z`.

## [1.0.0] - 2026-11-29

### Added

- `treasury`, a Rust library for an XRP Ledger account whose payments need enough weight of signers.
- Weighted signer lists, checked as xrpld checks a SignerListSet, so a quorum is always reachable.
- Proposals, a payment or more tickets, each with a ticket and, from `propose`, a fee covering every signer, which `submit` checks against the signatures it sends, identified by the hash of what's signed, and read from files that are trusted for nothing.
- Signing offline as xrpld's multi-signing defines, and combining the signatures in the order of their account IDs once their weight meets the quorum, refusing any of a proposal changed since.
- Tickets, so payments go in any order, and two proposals in one folder never share one.
- A JSON-RPC client that reads the treasury and sends multi-signed transactions, and signs the treasury's own setup.
- The `treasury` command: `setup`, `show`, `propose`, `sign`, `status` and `submit`, with seeds read only from `XRPL_SEED`.
- `examples/stage.rs`, which makes a treasury, its signers and a payee on a standalone xrpld, and `scripts/demo.sh`, which runs every command on them.
- Unit, client and command tests, fuzz targets, and integration tests against xrpld 3.4.1 in standalone mode with Mainnet's amendments, each refusal checked against the ledger's.
- A security analysis in `docs/security-report.md`, with `scripts/security.sh` running Clippy, cargo-deny, cargo-audit, OSV-Scanner and gitleaks, and `scripts/fuzz.sh`.
- Project scaffold: community files, CI and CodeQL workflows.
