# Plan for Base Streaming Micro-Payroll

A Vyper contract that pays a test token by the second, cancellable at any time, which makes sense only where fees are as low as on Base.

## To build

- [x] Streams with a rate, a start and an optional cliff.
- [x] Withdrawals at any time, for exactly the seconds elapsed.
- [x] Cancelling that keeps what's earned for the worker and returns the rest.
- [x] Batched top-ups for a whole payroll.

## Files

- [x] `contracts/StreamingPayroll.vy`: Streams of a token from an employer to its workers

## Tests

- [x] A worker earns exactly the seconds elapsed.
- [x] Nothing is earned before the cliff.
- [x] Cancelling keeps what's earned for the worker and returns the rest.
- [x] A worker can't withdraw more than is funded.
- [x] A top up extends the stream.
- [x] Only the employer can cancel.
- [x] Tokens held always cover what's earned and unspent.

## Done when

- [x] Tests pass locally and in CI, with coverage reported.
- [x] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [x] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.
