# Chainlink Cross-Chain Governance Messenger

> P117 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p117-chainlink-governance-messenger`

**Status: skeleton.** The structure, types and test plan below are in place, and nothing works yet. Every function fails until it's built, and every planned test is skipped. The plan is in [docs/PLAN.md](docs/PLAN.md).

A vote passed on one test network is carried out on another through Chainlink CCIP, with failed messages kept so they can be retried.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Features

Planned:

- A proposal's actions encoded once, and checked on arrival.
- A delay on the far side before anything runs, in which it can be cancelled.
- Failed messages kept, and retried without voting again.
- Expiry, so an old decision can't surface later.

## Architecture

| File | What it will hold |
|---|---|
| [`contracts/GovernanceSender.sol`](contracts/GovernanceSender.sol) | The side where votes are held |
| [`contracts/GovernanceReceiver.sol`](contracts/GovernanceReceiver.sol) | The side where decisions are carried out |

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Language | Solidity | 0.8.34 |
| Build and tests | Hardhat 3 with viem | pinned when built |
| Security | Slither, Wake, Echidna, Medusa, hevm | pinned when built |

## Prerequisites

- Language: Solidity, 0.8.34.
- Build and tests: Hardhat 3 with viem.

## Installation

```bash
git clone -b p117-chainlink-governance-messenger --single-branch https://github.com/shux187/projects.git p117-chainlink-governance-messenger
cd p117-chainlink-governance-messenger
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
npm test
```

## Security considerations

To be written with the code, with each tool's findings reviewed. Until then, don't use any of it.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- It's a skeleton: nothing is built.
- Test networks only, with no funds of value.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p117-chainlink-governance-messenger`.

## License

[MIT](LICENSE)
