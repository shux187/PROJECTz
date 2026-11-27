# Chainlink Provably Fair Raffle

> P114 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p114-chainlink-fair-raffle`

**Status: skeleton.** The structure, types and test plan below are in place, and nothing works yet. Every function fails until it's built, and every planned test is skipped. The plan is in [docs/PLAN.md](docs/PLAN.md).

A raffle whose winner comes from Chainlink VRF, with statistical tests that its draws really are fair.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Features

Planned:

- Entries paid in test tokens, and a draw anyone can start once it's due.
- A winner drawn from VRF's random words without modulo bias.
- Prizes the winner withdraws, so nobody can block the next draw.
- Statistical tests over thousands of draws.

## Architecture

| File | What it will hold |
|---|---|
| [`src/IRandomness.sol`](src/IRandomness.sol) | What the raffle asks of a randomness coordinator |
| [`src/FairRaffle.sol`](src/FairRaffle.sol) | A raffle that draws its winner with VRF |
| [`src/MockCoordinator.sol`](src/MockCoordinator.sol) | A coordinator for tests, which answers when it's told to |

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Language | Solidity | 0.8.34 |
| Build and tests | Foundry | pinned when built |
| Security | Slither, Wake, Echidna, Medusa, hevm | pinned when built |

## Prerequisites

- Language: Solidity, 0.8.34.
- Build and tests: Foundry.

## Installation

```bash
git clone -b p114-chainlink-fair-raffle --single-branch https://github.com/shux187/projects.git p114-chainlink-fair-raffle
cd p114-chainlink-fair-raffle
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
forge test
```

## Security considerations

To be written with the code, with each tool's findings reviewed. Until then, don't use any of it.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- It's a skeleton: nothing is built.
- Test networks only, with no funds of value.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p114-chainlink-fair-raffle`.

## License

[MIT](LICENSE)
