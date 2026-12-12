# Changelog

All notable changes to Base Streaming Micro-Payroll are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/). Release tags are `p93-vX.Y.Z`.

## [1.0.0] - 2026-12-12

### Added

- `StreamingPayroll`, a Vyper contract that pays a token by the second, from employers to their workers: streams with a rate, a start and an optional cliff, withdrawals at any time, exact to the second and the unit, top ups one at a time or up to 100 in one transaction with one transfer, and cancelling at any time, which keeps what's earned for the worker and returns the rest to the employer.
- `rate_for()`, which works out a rate from a salary, and `earned()`, `withdrawable()` and `runs_out()`, which say where a stream stands.
- Tokens that take a fee or answer false refused, tokens that answer nothing accepted, and a re-entrancy lock on every function that moves tokens.
- `MockToken`, a plain ERC-20 token for the tests and the example.
- Tests with titanoboa, with hostile tokens, a Hypothesis model of what a stream earns and a stateful model of the whole payroll, line coverage of the payroll, and 22 planted bugs the tests must find, in `scripts/mutants.py`.
- A Solidity harness, in `harness/`, that deploys the payroll's compiled bytecode, which hevm proves properties of, and Echidna and Medusa run a stateful model against, with a canary that shows the run reaches every state it must.
- `scripts/demo.py`, which runs a payroll of three on titanoboa's local EVM, and streams Circle's test USDC on a fork of Base Sepolia.
- `scripts/gas.sh`, which measures each transaction's gas on a local anvil chain, and `scripts/on_base.py`, which runs the payroll's deployment on Base's nodes by `eth_call`.
- A security analysis in `docs/security-report.md`, with `scripts/security.sh` running the compiler's checks, a count of the payroll's calls, pip-audit, OSV-Scanner and gitleaks, and `scripts/properties.sh` running hevm, Echidna, Medusa and the canary.
- Project scaffold: community files, CI and CodeQL workflows.
