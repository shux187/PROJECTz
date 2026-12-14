# Security analysis: AutoRefund and its CRE workflow

The security analysis of the `AutoRefund` escrow, the `DeliveryTracker` it relies on, and the Chainlink CRE workflow that refunds its payments, for their first release, `p115-v1.0.0`, made on 2026-12-12 with the tools below. It records what they reported and what was done about each finding, and what an independent review found. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

Every tool comes from the [portfolio's plan](https://github.com/shux187/projects/blob/main/docs/04-web3-plan.md#security-testing), which allows only maintained tools, and each one's version is pinned in CI. The contracts have no dependencies. The tests and the demo use forge-std v1.17.0, a git submodule. The workflow is built with Chainlink's CRE Go SDK 1.23.0, its EVM capability 0.10.0, and go-ethereum 1.17.2, whose address and hash types and Keccak hashing the workflow uses, and whose RPC client and ABI encoding the end-to-end test uses. Each is pinned in [workflow/go.mod](../workflow/go.mod) and checked by `go.sum`.

## What's at risk

The payments the escrow holds. A payer pays trusting that a failed delivery will be refunded, and the payee ships trusting that a delivered one will be paid. So the threats are:

- **A refund that isn't due:** a report from anyone but Chainlink's forwarder, from a workflow other than the one the escrow was deployed for, or naming a payment whose delivery hasn't failed. A report replayed from another escrow or another chain, or a report for one payment that refunds another.
- **A payment settled twice:** a refund and a release, two refunds, or a report sent again after its delivery reverted.
- **Money stuck:** a payer or payee whose wallet refuses payment, or burns its gas, blocking a settlement, or a workflow that stops working with no other way to refund.
- **Money lost:** a payout that fails and isn't kept for its owner, a withdrawal paid twice, or books that don't balance.
- **A workflow that misbehaves:** a refund reported for a log that isn't the tracker's `DeliveryFailed`, a report written to the wrong contract or with too little gas, or a failed write taken for a success.
- **A refund the workflow misses:** a log it wrongly takes for another contract's or event's, a read of the escrow it gets wrong, or a refused report it takes for a refund.

## Summary

| Tool | What it does | Result |
|---|---|---|
| Foundry 1.8.6: unit and fuzz tests | The escrow's refunds, releases and claims; forged, malformed and replayed reports; payouts that are refused or burn their gas; reentrancy; the settings and ERC-165; a refund's gas; the tracker; and the shared vectors | All 42 pass, with each fuzz test run 1,000 times, and 5,000 times in CI, in [forge-test.txt](security/forge-test.txt) |
| Foundry 1.8.6: invariant tests | A handler that pays, records outcomes, sends the workflow's reports and forged ones, confirms, claims and withdraws at random, with contract wallets that refuse payment or burn gas, and keeps its own books | All four hold, over 256 runs of 100 calls, 25,600 calls in all, none reverting, and over 512 runs of 150 in CI |
| Go 1.27.5: the workflow's tests | The handler, with the CRE SDK's test runtime and a mock of its EVM capability; the config's checks; the trigger; and the shared vectors, read with the SDK's own parser of reports | All 18 pass with the race detector, and the two fuzz targets' seeds, covering 97.9% of the workflow's statements, in [go-test.txt](security/go-test.txt) |
| Go 1.27.5: fuzzing | Every refund's encoding, and the handler on any log and any answer from the escrow | 670,883 and 526,286 runs, for 60 seconds each, and no failing input, in [fuzz.txt](security/fuzz.txt) |
| End to end, on anvil | The workflow's handler against the contracts on a local chain | It refunds the payment that's due, and skips the two that aren't |
| hevm 0.58.0, with Bitwuzla 0.9.1 | Proves six properties on the compiled bytecode, for every input | All six proved, in 9 seconds, once three were changed (H-1) |
| Echidna 2.4.0 | Fuzzes whole histories of payments, checking after every move that it was taken or refused exactly when it should be, and that the books balance | 100,000 calls, and no assertion broken, with Slither's analysis of the harness |
| Medusa 1.5.1 | Fuzzes the same harness again, with its own strategies | 300,373 calls, and no assertion broken |
| Slither 0.11.6 | Static analysis, with every detector, of both contracts | Two informational findings, S-1 and S-2 |
| Wake 4.22.2 | Static analysis, with every detector, of `src/` | None |
| forge lint 1.8.6 | Foundry's own linter, with every lint, on `src/` | Seven notes, of the same kinds as Slither's and L-1, once L-2 was fixed, and six lints turned off in the code (L-3) |
| golangci-lint 2.15.0, with gosec | The workflow's code, with the standard linters, gosec among them | None, once G-1 was fixed |
| gosec 2.30.0 | The workflow's code, on its own | None |
| govulncheck 1.9.0 | Known vulnerabilities the workflow reaches, in its modules and in Go's standard library | None, once V-1 was fixed |
| OSV-Scanner 2.7.1 | Known vulnerabilities in forge-std, at the commit it's pinned to, and in the workflow's modules | None, once D-1 and D-2 were fixed |
| gitleaks 8.30.1 | Secrets in the files, and in every commit on the branch | None, in all 7 commits up to 217613b, and in the files |
| Planted bugs | Ten bugs, planted one at a time in a copy of the escrow, each leaving out or breaking one of its checks, and each run against the tests, hevm, Echidna and Medusa | The tests, Echidna and Medusa catch all ten, and hevm seven. The three it misses, anyone confirming a delivery, a payout lost rather than kept, and a withdrawal that can be taken again, break none of its six properties |

Coverage of the contracts, with every Foundry test, is 100% of their lines: all 89 of `AutoRefund.sol`'s and 16 of `DeliveryTracker.sol`'s, with 133 of 136 statements, 23 of 26 branches and all 18 functions, in [coverage.txt](security/coverage.txt). CI fails below 95% of either contract's lines.

The tools' outputs are in [docs/security/](security/). They come from runs in Ubuntu under WSL, with the versions CI pins. On 2026-12-13, from a fresh clone of commit 217613b, which has this release's code: `scripts/security.sh`, `scripts/tests.sh`, `scripts/coverage.sh`, Go's fuzzing, the end-to-end test and both demos. hevm, Echidna and Medusa ran on 2026-12-12 on a copy of commit 58f6f91, and the planted bugs, in [mutants.txt](security/mutants.txt), on a fresh clone of commit 23a78f6. Neither the contracts nor the properties, the fuzzing harness or their settings have changed since 58f6f91. CI ran every check on 217613b, in [run 49077508637](https://github.com/shux187/projects/actions/runs/49077508637), and each passed, with each fuzz test run 5,000 times.

## Findings and what was done

| ID | Source | Finding | What was done |
|---|---|---|---|
| T-1 | Foundry | The tests' first forwarder ran out of gas after a report reached the escrow. It recorded the delivery once the escrow's call returned, a fresh 20,000-gas write, with only 20,000 gas kept back for it and its event, so a test of a report sent with little gas reverted in the forwarder itself | **Fixed.** `MockForwarder` now routes as Chainlink's KeystoneForwarder 1.0.0 does, read from its source in `smartcontractkit/chainlink-evm`: it refuses a transmission with less than 160,000 gas, records the attempt before calling the receiver, so recording its success afterwards is a cheap write to a warm slot, keeps 5,000 gas back, and checks the receiver with ERC-165 as OpenZeppelin's checker does. A test shows the least gas it routes a report with covers the costliest refund |
| H-1 | hevm | Three properties were only partly explored. Each passed a symbolic payment number to a call that can reach a payout, and the payout's address is read from storage by that number, so it was symbolic, even on paths that can't be taken, and hevm doesn't follow a call to a symbolic address | **Changed.** Where a call can reach a payout, a property's payment number is one of 1, 2, 3 and 7, which no payment has, each concrete on a branch of its own, while the sender, shipment, owner and name stay symbolic. hevm then proved all six properties. The unit tests' fuzzing, the invariants, and Echidna and Medusa try every payment number |
| S-1 | Slither (Informational), forge lint (note) | `_payOut` uses inline assembly (`assembly`, `inline-assembly`) | **Intended.** It calls the account with a fixed allowance of gas and copies nothing it returns, so a payee can't make a payout cost more than its allowance, as it could by returning a large buffer to a Solidity call |
| S-2 | Slither (Informational), forge lint (note) | `withdraw` makes a low-level call (`low-level-calls`) | **Intended.** It forwards all the gas, so a contract wallet can take what it's owed, its result is checked, and what's owed is set to zero first |
| L-1 | forge lint (note) | Five immutables aren't named in capitals (`screaming-snake-case-immutable`) | **Kept.** Their names are their getters, `forwarder()`, `tracker()`, `workflowOwner()`, `workflowName()` and `carrier()`, which the workflow's tests, the demo and the README use |
| L-2 | forge lint (note) | The lengths of a report's metadata and payload were written as literals, more than once (`literal-instead-of-constant`) | **Fixed.** They're the constants `METADATA_LENGTH`, `SHORT_METADATA_LENGTH` and `REPORT_LENGTH` |
| L-3 | forge lint | Six lints don't apply where they're raised, and are turned off on those lines, each with the reason beside it: `missing-zero-check` on the forwarder, whose code-length check refuses the zero address; `unsafe-typecast` twice, for a payment's amount after it's checked to fit in 96 bits, and for exactly ten bytes cast to `bytes10`; `reentrancy-events` on `PayoutKept`, which follows the payout's call only when it failed, when everything the account did in it is undone; and `missing-events-access-control` twice in the tracker, whose `statusOf` records outcomes rather than who may act, with each change followed by an event naming the shipment | **Turned off in the code,** and listed in [forge-lint-findings.txt](security/forge-lint-findings.txt), which `scripts/security.sh` writes, so none is hidden |
| G-1 | golangci-lint (gosec) | Three integer conversions in the end-to-end test could overflow (`G115`): a timestamp to 32 bits, and a log's two indexes | **Fixed.** The report's header takes a fixed timestamp, and the indexes are checked to fit before they're converted |
| V-1 | govulncheck | GO-2026-7038, excessive memory use in `encoding/json`, in Go 1.27.4's standard library, which the workflow reaches through go-ethereum's `crypto` package | **Fixed.** The workflow is built with Go 1.27.5, which fixes it |
| D-1 | OSV-Scanner | GHSA-w67g-5rqw-f597, in gorilla/websocket 1.4.2, which go-ethereum's RPC client brings in for the end-to-end test | **Fixed.** `workflow/go.mod` requires 1.5.3, which fixes it |
| D-2 | OSV-Scanner | Once D-1 was fixed, GO-2026-5506 (GHSA-mh2q-q3fh-2475) and GO-2026-6975 in go.opentelemetry.io/otel 1.40.0, GO-2026-6974 (GHSA-q7gw-24fr-5p69) in its `trace` package, and GO-2026-5024 in golang.org/x/sys 0.40.0. go-ethereum's RPC client brings OpenTelemetry in, and its keccak package x/sys. govulncheck found that the workflow calls none of them | **Fixed anyway.** `workflow/go.mod` requires OpenTelemetry 1.47.0 and x/sys 0.44.0, which fix them all |
| E-1 | Echidna (warning) | The assertion at line 179 of the harness was never reached | **Expected.** It's the `assert(false)` a report sent straight to the escrow, not through the forwarder, would reach if the escrow took it, so it should never be reached |
| P-1 | Review of the design | Shipment references are predictable, as they hash the chain, the escrow and the next payment's number. So the carrier could record an outcome for a payment before it's made, which would settle as soon as it's made | **Documented, not refused.** Refusing a payment whose shipment already has an outcome would let one outcome recorded ahead block every payment after it, as payments are numbered in turn, and the carrier can record any outcome anyway. The README says so |

Every finding was fixed or explained, and the tests were run again afterwards. All pass.

## The independent review

An agent with no part in writing the escrow or the workflow reviewed them on b5dff37, read every file, and ran the Foundry tests and the workflow's tests with the race detector. It found nothing of high or medium severity, and approved the release once the low findings were acted on. A second agent, also with no part in writing them, then audited the code, every document and the project report. It confirmed each fix below, checked the project report's numbers, tests and design against the outputs, the code and the README, and checked the CI job that builds the report. It found nothing of high or medium severity, and approved commit c002ced once its low findings, in the project report, the README, the changelog and that CI job, were fixed.

| ID | What it found | What was done |
|---|---|---|
| R-1 | The workflow's second read of the escrow named no block, which CRE takes as the latest, while the first names the finalized block | **Fixed.** It names the latest block, -2, as it names the finalized one, -3, and the tests' mock refuses a read that names neither |
| R-2 | No test ran the handler as `InitWorkflow` registers it, from CRE's payload to its result wrapped as CRE's runner wraps it | **Fixed.** A test does |
| R-3 | A reply from the forwarder that doesn't say whether the escrow took the report was counted as a refund | **Fixed.** A refund is claimed only when the reply says the escrow took it. Otherwise the escrow is read again: a payment no longer due is skipped, and one still due is an error. Tested both ways |
| R-4 | The least gas limit the config took, 200,000, left little above the forwarder's floor of 160,000 once the transaction pays for itself, its calldata and the check of the DON's signatures | **Fixed.** It's 300,000 |
| R-5 | The fuzzing's record was made with Go 1.27.4 | **Fixed.** Recorded again with 1.27.5 |
| R-6 | A test's comment gave the workflow's gas limit as 300,000, and the example config 400,000 | **Fixed.** It says 300,000 is the least the config takes |
| R-7 | SECURITY.md said CI runs CodeQL, which this private repository doesn't | **Fixed.** It names the tools this report lists |
| R-8 | Some numbers had no output behind them: a refund's gas, the invariant tests' 25,600 calls, the workflow's coverage, and the WebAssembly module's size | **Fixed.** [scripts/tests.sh](../scripts/tests.sh) keeps both sides' test output in [forge-test.txt](security/forge-test.txt) and [go-test.txt](security/go-test.txt). The size is no longer given |
| R-9 | The tests' forwarder hadn't been compared with Chainlink's own MockKeystoneForwarder | **Done, and it differs.** On a fork of Sepolia, the MockKeystoneForwarder routes a report it has already delivered, and records the second delivery as failed, where the KeystoneForwarder, which the tests' forwarder follows, refuses it with `AlreadyAttempted`. The escrow refuses the second delivery itself, as the payment is no longer open, so a payment is refunded once either way. The fork demo shows it |
| R-10 | No test sent a report for the payment with the same number at the same escrow address on another chain | **Fixed.** A test does: it's refused with `WrongShipment` |
| R-11 | The end-to-end test never reaches the workflow's second read of the escrow | **Noted.** The unit tests reach it, with the mock of CRE's EVM capability |
| R-12 | The planted bugs are all in the escrow, and the hevm properties and the fuzzing harness count any revert as a refusal, without checking why | **Noted.** The unit tests check each refusal's error |
| R-13 | This report said go-ethereum was used only by the end-to-end test | **Fixed.** The workflow uses its address and hash types and its Keccak hashing too |
| R-14 | The README said the workflow builds on any platform, where `main.go` builds only for WebAssembly | **Fixed.** Only the tests are said to run anywhere |
| R-15 | A payee at a precompile's address accepts a payout, which is then lost | **Noted.** The payer names the payee, as with any address that can't spend what it's sent |
