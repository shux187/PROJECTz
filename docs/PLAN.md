# Plan for Chainlink Stale Price Guard

A Vyper contract that consumes a Chainlink price feed and refuses old, out of range or unfinished answers, and any answer while an L2's sequencer is down or only just back.

## To build

- [x] Checks on an answer's age, sign, round and bounds.
- [x] Scaling between a feed's decimals and eighteen.
- [x] A check of the L2 sequencer's uptime feed, with a grace period.
- [x] Hostile mock feeds for every way a feed can go wrong.

## Files

- [x] `contracts/StalePriceGuard.vy`: A consumer that answers only with a price it can stand behind
- [x] `contracts/MockFeed.vy`: A feed for tests, whose every field can be set

## Tests

- [x] A fresh answer is returned with eighteen decimals.
- [x] A stale answer is refused.
- [x] A zero or negative answer is refused.
- [x] An unfinished round is refused.
- [x] A feed that reverts is handled.
- [x] A price is refused while the sequencer is down.
- [x] A price is refused until the grace period ends.
- [x] Every decimals value from 0 to 18 scales exactly.

## Done when

- [x] Tests pass locally and in CI, with coverage reported.
- [x] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [x] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.
