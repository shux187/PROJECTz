# Changelog

All notable changes to Chainlink Provably Fair Raffle are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/). Release tags are `p114-vX.Y.Z`.

## [1.0.0] - 2026-12-05

### Added

- `FairRaffle`, a Solidity raffle whose winner comes from Chainlink VRF v2.5. Players buy tickets with the native token while a round is open. Once it ends, anyone can start the draw, which asks VRF for one word with the coordinator's own request, and no entry is taken until it's answered.
- A mapping from the word to a ticket with no modulo bias: a word in the biased tail is hashed again until it isn't. The ticket's holder is found by binary search over the round's purchases, so the answer's gas is bounded.
- Prizes and refunds withdrawn to any address their owner names, so a winner that can't take the native token blocks nobody.
- A timeout, after which anyone can cancel a draw VRF hasn't answered, and the round's players take back what they paid. The draw is never requested again.
- `MockCoordinator`, a coordinator for tests that answers when it's told to, with the word it's given.
- Unit, fuzz and invariant tests with Foundry, and chi-squared tests that ten thousand words, and a thousand whole rounds, are uniform.
- Properties hevm proves on the compiled bytecode, a harness Echidna and Medusa fuzz, and six planted bugs that show what catches each.
- `script/Demo.s.sol`, which runs whole rounds on a local chain, and has Chainlink's coordinator on a fork of Sepolia take the draw's request.
- A security analysis in `docs/security-report.md`, with `scripts/security.sh` running Slither, Wake, forge lint, OSV-Scanner and gitleaks, and `scripts/properties.sh` running hevm, Echidna, Medusa and the planted bugs.
- Project scaffold: community files and a CI workflow.
