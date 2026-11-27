# Plan for Base Streaming Micro-Payroll

A Vyper contract that pays a test token by the second, cancellable at any time, which makes sense only where fees are as low as on Base.

## To build

- [ ] Streams with a rate, a start and an optional cliff.
- [ ] Withdrawals at any time, for exactly the seconds elapsed.
- [ ] Cancelling that pays what's earned and returns the rest.
- [ ] Batched top-ups for a whole payroll.

## Files

- [ ] `contracts/StreamingPayroll.vy`: Streams of a token from an employer to its workers

## Tests

- [ ] A worker earns exactly the seconds elapsed.
- [ ] Nothing is earned before the cliff.
- [ ] Cancelling pays what's earned and returns the rest.
- [ ] A worker can't withdraw more than is funded.
- [ ] A top up extends the stream.
- [ ] Only the employer can cancel.
- [ ] Tokens held always cover what's earned and unspent.

## Done when

- [ ] Tests pass locally and in CI, with coverage reported.
- [ ] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [ ] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.
