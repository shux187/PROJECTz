# Chainlink Stale Price Guard

> P113 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p113-chainlink-stale-price-guard`

**Status: skeleton.** The structure, types and test plan below are in place, and nothing works yet. Every function fails until it's built, and every planned test is skipped. The plan is in [docs/PLAN.md](docs/PLAN.md).

A Vyper contract that consumes a Chainlink price feed and refuses old, out of range or unfinished answers, and any answer while an L2's sequencer is down or only just back.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Features

Planned:

- Checks on an answer's age, sign, round and bounds.
- Scaling between a feed's decimals and eighteen.
- A check of the L2 sequencer's uptime feed, with a grace period.
- Hostile mock feeds for every way a feed can go wrong.

## Architecture

| File | What it will hold |
|---|---|
| [`contracts/StalePriceGuard.vy`](contracts/StalePriceGuard.vy) | A consumer that answers only with a price it can stand behind |
| [`contracts/MockFeed.vy`](contracts/MockFeed.vy) | A feed for tests, whose every field can be set |

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Language | Vyper | 0.4.3 or later in 0.4 |
| Tests | titanoboa with pytest and Hypothesis | pinned when built |
| Security | Slither, Echidna, hevm, pip-audit, OSV-Scanner, gitleaks | pinned when built |

## Prerequisites

- Language: Vyper, 0.4.3 or later in 0.4.
- Tests: titanoboa with pytest and Hypothesis.

## Installation

```bash
git clone -b p113-chainlink-stale-price-guard --single-branch https://github.com/shux187/projects.git p113-chainlink-stale-price-guard
cd p113-chainlink-stale-price-guard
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
uv run pytest
```

## Security considerations

To be written with the code, with each tool's findings reviewed. Until then, don't use any of it.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- It's a skeleton: nothing is built.
- Test networks only, with no funds of value.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p113-chainlink-stale-price-guard`.

## License

[MIT](LICENSE)
