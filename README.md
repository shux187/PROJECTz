# XRPL AMM Pool Analyzer

> P105 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p105-xrpl-amm-analyzer`

**Status: skeleton.** The structure, types and test plan below are in place, and nothing works yet. Every function fails until it's built, and every planned test is skipped. The plan is in [docs/PLAN.md](docs/PLAN.md).

Works out what trading with, and providing liquidity to, an XRP Ledger AMM pool would cost and earn, checks its own arithmetic against xrpld, and takes part in the pool's fee voting.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Features

Planned:

- Exact quotes for swaps in both directions, with price impact and fees.
- Proportional and single-asset deposits and withdrawals, as the ledger computes them.
- A position's impermanent loss, and the fees earned against it.
- Predicting the outcome of a fee vote, and casting one.
- Every formula checked against a real xrpld with Mainnet's amendments.

## Architecture

| File | What it will hold |
|---|---|
| [`pool.go`](pool.go) | Pools as amm_info describes them |
| [`swap.go`](swap.go) | The constant product arithmetic of swaps |
| [`liquidity.go`](liquidity.go) | Deposits, withdrawals and positions |
| [`vote.go`](vote.go) | The trading fee's vote |
| [`ledger.go`](ledger.go) | Reading a server, and casting a vote |

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Language | Go | 1.27.4 |
| Tests | Go's own, with the race detector and fuzzing | 1.27.4 |
| Security | golangci-lint with gosec and staticcheck, govulncheck, OSV-Scanner, gitleaks | pinned when built |

## Prerequisites

- Language: Go, 1.27.4.
- Tests: Go's own, with the race detector and fuzzing, 1.27.4.
- Docker, for a local xrpld.

## Installation

```bash
git clone -b p105-xrpl-amm-analyzer --single-branch https://github.com/shux187/projects.git p105-xrpl-amm-analyzer
cd p105-xrpl-amm-analyzer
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
go vet ./... && go test -race ./...
```

## Security considerations

To be written with the code, with each tool's findings reviewed. Until then, don't use any of it.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- It's a skeleton: nothing is built.
- Pools of multi-purpose tokens come later, if at all.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p105-xrpl-amm-analyzer`.

## License

[MIT](LICENSE)
