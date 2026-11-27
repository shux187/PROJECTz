# Base Streaming Micro-Payroll

> P93 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p93-base-streaming-payroll`

**Status: skeleton.** The structure, types and test plan below are in place, and nothing works yet. Every function fails until it's built, and every planned test is skipped. The plan is in [docs/PLAN.md](docs/PLAN.md).

A Vyper contract that pays a test token by the second, cancellable at any time, which makes sense only where fees are as low as on Base.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Features

Planned:

- Streams with a rate, a start and an optional cliff.
- Withdrawals at any time, for exactly the seconds elapsed.
- Cancelling that pays what's earned and returns the rest.
- Batched top-ups for a whole payroll.

## Architecture

| File | What it will hold |
|---|---|
| [`contracts/StreamingPayroll.vy`](contracts/StreamingPayroll.vy) | Streams of a token from an employer to its workers |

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
git clone -b p93-base-streaming-payroll --single-branch https://github.com/shux187/projects.git p93-base-streaming-payroll
cd p93-base-streaming-payroll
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

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p93-base-streaming-payroll`.

## License

[MIT](LICENSE)
