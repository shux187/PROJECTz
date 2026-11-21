# Changelog

All notable changes to Bitcoin Transaction Structure Parser are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/). Release tags are `p55-vX.Y.Z`.

## [1.0.0] - 2026-11-20

### Added

- `btctx`, a Go library that parses Bitcoin transactions, legacy and SegWit, exactly as Bitcoin Core does, and applies Core's context-free checks.
- Transaction ids, sizes, BIP 141 weight and virtual size.
- Script classification and disassembly, following Core's `Solver` and `ScriptToAsmStr`.
- Addresses for mainnet, testnet, signet and regtest, with Base58Check, Bech32 and Bech32m.
- Absolute and relative lock times, and replace-by-fee signalling.
- The `btctx` command-line tool, printing text or JSON.
- Tests against btcd and against 9 real mainnet transactions, three fuzz targets, and a security analysis in `docs/security-report.md`, with `scripts/security.sh` running golangci-lint, gosec, govulncheck, OSV-Scanner and gitleaks.
- Project scaffold: community files, CI and CodeQL workflows.
