# Plan for Chainlink Log-Triggered Auto-Refund

An escrow of test payments that Chainlink Automation refunds by itself when it sees the event that should trigger one, with nobody involved.

## To build

- [ ] Payments held until delivery is confirmed.
- [ ] A failure event that an upkeep watches for.
- [ ] A refund made once, whoever performs it and however often.
- [ ] Checks that a forged or replayed log can't trigger one.

## Files

- [ ] `src/ILogAutomation.sol`: The part of Chainlink Automation that watches logs
- [ ] `src/AutoRefund.sol`: Payments that refund themselves when delivery fails

## Tests

- [ ] A failed delivery is refunded.
- [ ] A refund happens only once.
- [ ] A log from another contract is ignored.
- [ ] A forged performData refunds nothing.
- [ ] A confirmed payment can't be refunded.
- [ ] Only the forwarder can perform when one is set.
- [ ] Payments and refunds always balance.

## Done when

- [ ] Tests pass locally and in CI, with coverage reported.
- [ ] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [ ] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.
