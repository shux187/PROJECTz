# Changelog

All notable changes to Blockchain Merkle Tree Demonstrator are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/). Release tags are `p56-vX.Y.Z`.

## [1.0.0] - 2026-11-23

### Added

- `merkle_lab`, a Rust library with three Merkle trees and their proofs:
  - Bitcoin's block tree, with Bitcoin Core's check for the CVE-2012-2459 duplication;
  - Certificate Transparency's tree from RFC 6962, with inclusion and consistency proofs verified as RFC 9162 describes;
  - OpenZeppelin's `StandardMerkleTree`, with `address`, `uint256`, `bytes32` and `bool` values and EIP-55 checksums.
- The `merkle-lab` command, which builds each tree from a file of leaves, writes proofs as JSON and checks them.
- Tests against 7 real Bitcoin blocks, Go's `transparency-dev/merkle` and OpenZeppelin's `@openzeppelin/merkle-tree`, with the scripts that generate their data, plus property tests and tests that demonstrate each tree's weaknesses.
- Three cargo-fuzz targets, Kani proofs of the verifiers' arithmetic, and a security analysis in `docs/security-report.md`, with `scripts/security.sh` running Clippy, cargo-deny, cargo-audit, OSV-Scanner and gitleaks.
- Project scaffold: community files, CI and CodeQL workflows.
