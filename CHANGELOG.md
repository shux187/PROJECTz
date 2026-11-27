# Changelog

All notable changes to XRPL AMM Pool Analyzer are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/). Release tags are `p105-vX.Y.Z`.

## [1.0.0] - 2026-11-28

### Added

- `ammlens`, a Go library that quotes swaps, single-asset deposits and withdrawals on an XRP Ledger AMM pool exactly as xrpld 3.4.1 works them out, compares a position with holding, and predicts the fee a vote leads to.
- A port of xrpld's `Number`, at the 16-digit scale Mainnet uses, with its four rounding modes, on which every formula runs.
- A JSON-RPC client that reads pools and LP holdings, and signs a fee vote on this machine and follows it to validation.
- The `ammlens` command: `pool`, `swap`, `depth`, `deposit`, `withdraw`, `position` and `vote`, with the voter's seed read only from `XRPL_SEED`.
- `examples/market`, which stages a pool on a standalone xrpld, and `scripts/demo.sh`, which runs every command on it.
- Unit, property and fuzz tests, and integration tests against xrpld 3.4.1 in standalone mode with Mainnet's amendments, comparing every quote with what the ledger did.
- A security analysis in `docs/security-report.md`, with `scripts/security.sh` running golangci-lint, gosec, govulncheck, OSV-Scanner and gitleaks, and `scripts/fuzz.sh`.
- Project scaffold: community files, CI and CodeQL workflows.
