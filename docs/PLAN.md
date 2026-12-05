# Plan for Chainlink Provably Fair Raffle

A raffle whose winner comes from Chainlink VRF, with statistical tests that its draws really are fair.

## To build

- [x] Entries paid in the network's native token, test ether on a test network, and a draw anyone can start once it's due.
- [x] A winner drawn from VRF's random words without modulo bias.
- [x] Prizes the winner withdraws, so nobody can block the next draw.
- [x] Statistical tests over thousands of draws.

## Files

- [x] `src/IRandomness.sol`: What the raffle asks of a randomness coordinator
- [x] `src/FairRaffle.sol`: A raffle that draws its winner with VRF
- [x] `src/MockCoordinator.sol`: A coordinator for tests, which answers when it's told to

## Tests

- [x] Only the coordinator can fulfil a request.
- [x] A draw before it is due is refused.
- [x] No entry is taken while drawing.
- [x] The winner can always withdraw.
- [x] A contract that refuses ether blocks nobody else.
- [x] Draws over ten thousand words are uniform by chi squared.
- [x] The mapping has no modulo bias.
- [x] Tickets and prizes always balance.

## Done when

- [x] Tests pass locally and in CI, with coverage reported.
- [x] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [x] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.
