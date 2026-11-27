# Plan for Chainlink Provably Fair Raffle

A raffle whose winner comes from Chainlink VRF, with statistical tests that its draws really are fair.

## To build

- [ ] Entries paid in test tokens, and a draw anyone can start once it's due.
- [ ] A winner drawn from VRF's random words without modulo bias.
- [ ] Prizes the winner withdraws, so nobody can block the next draw.
- [ ] Statistical tests over thousands of draws.

## Files

- [ ] `src/IRandomness.sol`: What the raffle asks of a randomness coordinator
- [ ] `src/FairRaffle.sol`: A raffle that draws its winner with VRF
- [ ] `src/MockCoordinator.sol`: A coordinator for tests, which answers when it's told to

## Tests

- [ ] Only the coordinator can fulfil a request.
- [ ] A draw before it is due is refused.
- [ ] No entry is taken while drawing.
- [ ] The winner can always withdraw.
- [ ] A contract that refuses ether blocks nobody else.
- [ ] Draws over ten thousand words are uniform by chi squared.
- [ ] The mapping has no modulo bias.
- [ ] Tickets and prizes always balance.

## Done when

- [ ] Tests pass locally and in CI, with coverage reported.
- [ ] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [ ] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.
