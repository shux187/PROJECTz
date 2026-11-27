# XRPL Weighted Multi-Sign Treasury

> P110 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p110-xrpl-multisig-treasury`

**Status: skeleton.** The structure, types and test plan below are in place, and nothing works yet. Every function fails until it's built, and every planned test is skipped. The plan is in [docs/PLAN.md](docs/PLAN.md).

A treasury on the XRP Ledger whose payments need enough weight of signers, with signatures collected offline and tickets so that payments can be made in any order.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Features

Planned:

- Weighted signer lists, checked so a quorum is always reachable.
- A proposal file that each signer checks and signs offline.
- Combining signatures in the order the ledger requires.
- Tickets, so a slow payment never blocks another.
- Refusing a proposal that has changed since anyone signed it.

## Architecture

| File | What it will hold |
|---|---|
| [`src/signers.rs`](src/signers.rs) | Signer lists and their weights |
| [`src/proposal.rs`](src/proposal.rs) | A payment waiting for signatures |
| [`src/tickets.rs`](src/tickets.rs) | Tickets, which free payments from sequence order |
| [`src/ledger.rs`](src/ledger.rs) | Reading and sending to a server |

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Language | Rust, edition 2024 | 1.100.0 |
| Tests and fuzzing | proptest, cargo-fuzz | pinned when built |
| Security | Clippy, cargo-deny, cargo-audit, OSV-Scanner, gitleaks | pinned when built |

## Prerequisites

- Language: Rust, edition 2024, 1.100.0.
- Tests and fuzzing: proptest, cargo-fuzz.
- Docker, for a local xrpld.

## Installation

```bash
git clone -b p110-xrpl-multisig-treasury --single-branch https://github.com/shux187/projects.git p110-xrpl-multisig-treasury
cd p110-xrpl-multisig-treasury
```

The build steps come with the code.

## Configuration

None yet. Any secret will come from the environment only.

## Usage

Nothing can be used yet.

## API documentation

The planned functions are in the files above, with their types and what each will do.

## Testing

The planned tests are in [docs/PLAN.md](docs/PLAN.md). When they're built, they'll run with:

```bash
cargo clippy --all-targets -- -D warnings && cargo test
```

## Security considerations

To be written with the code, with each tool's findings reviewed. Until then, don't use any of it.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- It's a skeleton: nothing is built.
- Seeds are read from the environment on the signing machine, and nowhere else.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p110-xrpl-multisig-treasury`.

## License

[MIT](LICENSE)
