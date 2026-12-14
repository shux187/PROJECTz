# Plan for Chainlink Auto-Refund

An escrow of test payments that a Chainlink CRE workflow refunds by itself when the carrier records a failed delivery, with nobody involved.

Chainlink's Runtime Environment (CRE) replaced Automation and Functions in 2026, so the refund is made by a CRE workflow, written in Go with CRE's Go SDK. It's built without a CRE account: the contracts are tested against a stand-in for Chainlink's forwarder, and the workflow with the SDK's test runtime, and end to end against the contracts on a local chain. CRE's command-line simulation needs an account, so it isn't used.

## To build

- [x] Payments held until delivery is confirmed, by the payer or by the carrier's record.
- [x] A failure event a workflow watches for: the carrier's DeliveryTracker emits DeliveryFailed.
- [x] A CRE workflow, in Go, that refunds a failed delivery's payment by itself, through Chainlink's forwarder.
- [x] A refund made once, however often a report for it is delivered.
- [x] Checks that a forged or replayed report can't trigger one.

## Files

- [x] `src/IERC165.sol` and `src/IReceiver.sol`: The interfaces Chainlink's forwarder calls
- [x] `src/IDeliveryTracker.sol` and `src/DeliveryTracker.sol`: The carrier's record of each delivery
- [x] `src/AutoRefund.sol`: Payments that refund themselves when delivery fails
- [x] `test/mocks/MockForwarder.sol`: A stand-in for Chainlink's KeystoneForwarder that checks no signatures
- [x] `workflow/workflow.go` and `workflow/main.go`: The CRE workflow, built to WebAssembly

## Tests

- [x] A failed delivery is refunded.
- [x] A refund happens only once.
- [x] A report from another workflow, or for another shipment, refunds nothing.
- [x] A forged report refunds nothing.
- [x] A confirmed payment can't be refunded.
- [x] Only the forwarder can deliver a report.
- [x] Payments and refunds always balance.
- [x] The workflow reports a refund only for a failure the escrow says is due.
- [x] End to end on a local chain, the workflow refunds a failed delivery by itself.

## Done when

- [x] Tests pass locally and in CI, with coverage reported.
- [x] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [x] All 16 README sections are complete, with real output in Usage.
- [x] An independent audit has approved the exact commit: c002ced, which the release changes only in its documentation.
