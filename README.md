# Chainlink Log-Triggered Auto-Refund

> P115 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p115-chainlink-auto-refund`

**Status: skeleton.** The structure, types and test plan below are in place, and nothing works yet. Every function fails until it's built, and every planned test is skipped. The plan is in [docs/PLAN.md](docs/PLAN.md).

An escrow of test payments that Chainlink Automation refunds by itself when it sees the event that should trigger one, with nobody involved.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Features

Planned:

- Payments held until delivery is confirmed.
- A failure event that an upkeep watches for.
- A refund made once, whoever performs it and however often.
- Checks that a forged or replayed log can't trigger one.

## Architecture

| File | What it will hold |
|---|---|
| [`src/ILogAutomation.sol`](src/ILogAutomation.sol) | The part of Chainlink Automation that watches logs |
| [`src/AutoRefund.sol`](src/AutoRefund.sol) | Payments that refund themselves when delivery fails |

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
git clone -b p115-chainlink-auto-refund --single-branch https://github.com/shux187/projects.git p115-chainlink-auto-refund
cd p115-chainlink-auto-refund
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

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p115-chainlink-auto-refund`.

## License

[MIT](LICENSE)
