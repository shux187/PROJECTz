# Plan for Chainlink Stale Price Guard

A Vyper contract that consumes a Chainlink price feed and refuses old, out of range or unfinished answers, and any answer while an L2's sequencer is down or only just back.

## To build

- [ ] Checks on an answer's age, sign, round and bounds.
- [ ] Scaling between a feed's decimals and eighteen.
- [ ] A check of the L2 sequencer's uptime feed, with a grace period.
- [ ] Hostile mock feeds for every way a feed can go wrong.

## Files

- [ ] `contracts/StalePriceGuard.vy`: A consumer that answers only with a price it can stand behind
- [ ] `contracts/MockFeed.vy`: A feed for tests, whose every field can be set

## Tests

- [ ] A fresh answer is returned with eighteen decimals.
- [ ] A stale answer is refused.
- [ ] A zero or negative answer is refused.
- [ ] An unfinished round is refused.
- [ ] A feed that reverts is handled.
- [ ] A price is refused while the sequencer is down.
- [ ] A price is refused until the grace period ends.
- [ ] Every decimals value from 0 to 18 scales exactly.

## Done when

- [ ] Tests pass locally and in CI, with coverage reported.
- [ ] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [ ] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.
