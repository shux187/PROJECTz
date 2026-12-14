# Chainlink Log-Triggered Auto-Refund

> P115 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p115-chainlink-auto-refund`

`AutoRefund` is a Solidity escrow for payments in the network's native token, and a Chainlink CRE workflow, written in Go, refunds a payment by itself when its delivery fails. Each payment gets a shipment reference, which the seller gives the carrier. The carrier records each delivery's outcome in its own contract, a `DeliveryTracker`, which knows nothing of the escrow. The workflow watches that contract's `DeliveryFailed` events with CRE's EVM log trigger, asks the escrow whether one of its payments is due a refund for the shipment, and if one is, has the DON sign a report that refunds it, written to the escrow through Chainlink's forwarder. The escrow takes nothing in a report on trust. It checks that the report came through the forwarder from the expected workflow and owner, that it names one of the escrow's own payments with that payment's shipment, and that the carrier recorded the failure. So the workflow can only bring forward a refund the payer could claim themselves. hevm proves the escrow's key properties on its compiled bytecode, Echidna and Medusa fuzz whole histories of payments, the workflow's own handler refunds a payment end to end on a local chain, and the demo has Chainlink's own forwarders on a fork of Sepolia take one report and refuse another.

[![CI](https://github.com/shux187/projects/actions/workflows/ci.yml/badge.svg?branch=p115-chainlink-auto-refund)](https://github.com/shux187/projects/actions/workflows/ci.yml?query=branch%3Ap115-chainlink-auto-refund)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Solidity 0.8.34](https://img.shields.io/badge/solidity-0.8.34-363636)](foundry.toml)
[![Foundry 1.8.6](https://img.shields.io/badge/foundry-1.8.6-orange)](foundry.toml)
[![Go 1.27.5](https://img.shields.io/badge/go-1.27.5-00ADD8)](workflow/go.mod)
[![CRE Go SDK 1.23.0](https://img.shields.io/badge/cre--sdk--go-1.23.0-375BD2)](workflow/go.mod)

## Features

- **A refund with nobody involved.** CRE's EVM log trigger runs the workflow for each `DeliveryFailed` event of the carrier's tracker, once its block is finalized. The workflow reads the escrow's `refundablePayment` at the finalized block, and if a payment is due, writes a report that refunds it, through Chainlink's forwarder, with the gas its config gives.
- **Nothing in a report taken on trust.** The escrow takes a report only from Chainlink's forwarder, only from the workflow of the owner and name it was deployed with, and only for one of its own payments named with that payment's shipment. It refunds the payment only if it's still open and the carrier has recorded the delivery as failed. A workflow's name is checked as CRE encodes it, the first ten hexadecimal digits of its SHA-256 hash, and its owner too, as CRE's docs advise, since ten digits can collide.
- **Reports that can't be replayed elsewhere.** Each shipment's reference is the hash of the chain's ID, the escrow's address and the payment's number. So a report for one escrow's payment names nothing at another escrow, or on another chain, which CRE's docs say a consumer must guard against, as the DON's signatures don't name a chain.
- **Each payment settled once.** A payment is refunded or released once, and never again. Chainlink's forwarder lets a report whose delivery reverted be sent again, and the escrow takes it then only if the refund is due by then.
- **Payouts nobody can block.** A refund or a release is pushed with 50,000 gas, and nothing it returns is copied. A payer or payee whose wallet refuses the payment, or burns the gas it's given, has it kept for them to withdraw, and nobody else is held up.
- **The payer isn't stuck if the workflow stops.** The payer can claim a refund once the carrier records a failure, and confirm a delivery to release the payment. The payee can claim it once the carrier records the delivery.
- **A workflow that checks what it's told.** Its config is checked when it starts: a chain Chainlink names, two different contracts, and a gas limit within bounds. It refuses a log that isn't a `DeliveryFailed` event of the tracker's, and skips one removed by a reorganisation. It counts a payment as refunded only when the forwarder's reply says the escrow took the report. If the escrow refused it, or the reply doesn't say, it reads the escrow again at the latest block, and skips a payment settled meanwhile.
- **One encoding, checked on both sides.** [testdata/vectors.json](testdata/vectors.json), computed with Foundry's `cast` and Python, holds a report's payload, header and metadata, the event's topic and the view's selector. The escrow's tests and the workflow's both check them, and the workflow's tests check them with the CRE SDK's own parser of reports.
- **Gas measured.** Through the tests' forwarder, a refund takes 97,646 gas. The least gas the forwarder routes a report with, by the real one's rules, is enough for the costliest refund, to a payer whose wallet burns the gas it's given. Both are in the tests' output, in [docs/security/forge-test.txt](docs/security/forge-test.txt).

## Architecture

```mermaid
flowchart LR
  payer[Payer] -->|pay, claimRefund, confirmDelivery| escrow[AutoRefund.sol]
  payee[Payee] -->|claimPayment| escrow
  carrier[Carrier] -->|recordDelivered, recordFailed| tracker[DeliveryTracker.sol]
  tracker -.->|DeliveryFailed event| workflow[CRE workflow, in Go]
  workflow -->|refundablePayment| escrow
  workflow -->|signed report| forwarder[(Chainlink KeystoneForwarder)]
  forwarder -->|onReport| escrow
  escrow -->|statusOf| tracker
```

A payment is **open** from `pay` until it's settled. It's **refunded** by the workflow's report, or by the payer, once the carrier records its delivery as failed. It's **released** to the payee when the payer confirms the delivery, or when the payee claims it once the carrier records the delivery. Either way it's settled once. The workflow runs in Chainlink's DON: its log trigger fires once the event's block is finalized, it reads the escrow, and the DON signs its report, which a node sends through the KeystoneForwarder. The forwarder checks the DON's signatures, and calls the escrow's `onReport` with the report's metadata and payload.

| File | What it does |
|---|---|
| [`src/AutoRefund.sol`](src/AutoRefund.sol) | The escrow, and the receiver of the workflow's reports |
| [`src/DeliveryTracker.sol`](src/DeliveryTracker.sol), [`src/IDeliveryTracker.sol`](src/IDeliveryTracker.sol) | The carrier's record of each delivery |
| [`src/IReceiver.sol`](src/IReceiver.sol), [`src/IERC165.sol`](src/IERC165.sol) | What Chainlink's forwarder calls, and checks a receiver supports |
| [`workflow/workflow.go`](workflow/workflow.go), [`workflow/main.go`](workflow/main.go) | The CRE workflow, built to WebAssembly from `main.go` |
| [`test/mocks/MockForwarder.sol`](test/mocks/MockForwarder.sol) | A stand-in for Chainlink's KeystoneForwarder 1.0.0, which routes reports as it does but checks no signatures |
| [`test/`](test), [`workflow/*_test.go`](workflow) | Unit, fuzz and invariant tests with Foundry; the workflow's tests, fuzzing and end-to-end test with Go |
| [`test/symbolic/RefundSymbolic.sol`](test/symbolic/RefundSymbolic.sol) | Properties hevm proves on the compiled bytecode |
| [`test/fuzz/RefundProperties.sol`](test/fuzz/RefundProperties.sol) | A harness Echidna and Medusa fuzz, which checks every move and keeps its own books |
| [`testdata/vectors.json`](testdata/vectors.json) | The report's encoding, which both sides' tests check |
| [`script/Demo.s.sol`](script/Demo.s.sol) | The demo below |

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Contracts | Solidity, for the Prague EVM, with the optimizer at 200 runs | 0.8.34 |
| Build, tests, coverage, linting and the demo | Foundry's forge, with forge-std | 1.8.6, 1.17.0 |
| Workflow | Go, with Chainlink's CRE Go SDK, its EVM capability, and go-ethereum | 1.27.5, 1.23.0, 0.10.0, 1.17.2 |
| Reports' route | Chainlink's KeystoneForwarder, and on test networks its MockKeystoneForwarder | 1.0.0 |
| End to end | anvil, from Foundry | 1.8.6 |
| Symbolic execution | hevm with Bitwuzla | 0.58.0, 0.9.1 |
| Fuzzing | Echidna and Medusa, compiling the harness with solc through crytic-compile, with Slither's analysis of it for Echidna; Go's own fuzzing | 2.4.0, 1.5.1, 0.8.34, 0.4.2, 0.11.6 |
| Static analysis | Slither, Wake, forge lint; golangci-lint, gosec | 0.11.6, 4.22.2, 1.8.6; 2.15.0, 2.30.0 |
| Dependencies and secrets | govulncheck, OSV-Scanner, gitleaks | 1.9.0, 2.7.1, 8.30.1 |
| The project report | Tectonic, which runs XeLaTeX and BibTeX | 0.17.0 |
| CI | GitHub Actions on Linux | |

The CRE Go SDK and its EVM capability are MIT-licensed. CRE's TypeScript SDK isn't open source, which is why the workflow is in Go.

## Prerequisites

- [Foundry](https://getfoundry.sh) 1.8.6, git for the forge-std submodule, and [Go](https://go.dev/dl/) 1.27.5.
- For the property tools: hevm, Bitwuzla, Echidna, Medusa, solc 0.8.34 and crytic-compile; for the static analysis: Slither, Wake, golangci-lint, gosec, govulncheck, OSV-Scanner and gitleaks, as in CI. They run on Linux, or in WSL.
- For the fork demo: a Sepolia RPC endpoint. The demo only reads from it.
- To build the project report: Tectonic 0.17.0.
- To deploy the workflow: a CRE account with access to deploy workflows, and the CRE CLI. This project was built without one, as [Known limitations](#known-limitations) explains. Use a test network, never Mainnet with real value.

## Installation

```bash
git clone -b p115-chainlink-auto-refund --single-branch --recurse-submodules https://github.com/shux187/projects.git p115-chainlink-auto-refund
cd p115-chainlink-auto-refund
forge build
cd workflow
GOOS=wasip1 GOARCH=wasm go build -trimpath -o autorefund.wasm .
```

The workflow builds to a WebAssembly module for CRE, from `main.go`, which builds only for WebAssembly. Nothing else is tied to it, so the tests run on any platform with plain `go test`.

## Configuration

The tracker and the escrow are configured once, when they're deployed, and have no owner to change them:

| Argument | What it is |
|---|---|
| `DeliveryTracker(carrier)` | The only address that can record a delivery's outcome |
| `AutoRefund(forwarder, tracker, workflowOwner, workflowName)` | Chainlink's forwarder on the chain, which must be a contract: on Sepolia, the KeystoneForwarder at `0xF8344CFd5c43616a4366C34E3EEE75af79a74482`. The carrier's tracker, also a contract. The address that owns the workflow, and the workflow's name in plain text, which the escrow encodes as CRE does |

The constructor refuses a forwarder or tracker without code, a zero owner and an empty name.

The workflow reads its config from JSON, as in [workflow/config.example.json](workflow/config.example.json):

| Field | What it is |
|---|---|
| `chainName` | The chain, as Chainlink's chain selectors name it, such as `ethereum-testnet-sepolia` |
| `tracker` | The carrier's DeliveryTracker, whose events trigger the workflow |
| `escrow` | The AutoRefund escrow whose payments it refunds |
| `gasLimit` | The gas each report's transaction is given, from 300,000 to 2,000,000. Chainlink's forwarder won't route a report with less than 160,000 gas left, after the transaction has paid for itself, its calldata and the check of the DON's signatures, so 400,000 leaves room |

The workflow refuses to start with a chain Chainlink doesn't name, an address that isn't one or is zero, the same contract twice, or a gas limit out of bounds.

## Usage

A real run of [script/Demo.s.sol](script/Demo.s.sol), first on a local chain with the mock forwarder, then on a fork of Sepolia with Chainlink's own forwarders. Nothing is broadcast: both are simulations on this machine. The script plays the workflow's part: it reads what the workflow reads, and builds its report as the DON does. It fails unless every outcome is what it says:

```console
$ forge script script/Demo.s.sol
No files changed, compilation skipped
Script ran successfully.
Gas used: 4024782

== Logs ==
  The escrow takes reports only through the forwarder, from workflow "p115-auto-refund" (encoded 0x63393634656632316264) of its owner 0x5D37CD7A847B15DE56B8c933A20bec4878903a3d.
  alice pays bob 0.05 ether, 0.03 ether and 0.02 ether for three parcels: payments 1 to 3. Parcel 1's shipment reference, which bob gives the carrier, is 0x338d51a12de354309604597708bc162386596598d981be6d5213c7eebdda732f.
  The carrier records parcel 1 as failed. The workflow, woken by the DeliveryFailed event, reads refundablePayment, which names payment 1, and sends its report through the forwarder: alice gets 0.05 ether back, and nobody else did anything.
  The same report again is refused by the forwarder with AlreadyAttempted, and another run's report by the escrow with NotOpen: the refund happens once.
  mallory's forged refunds of payment 2, whose parcel hasn't failed, are refused: sent straight to the escrow, with NotForwarder; from her own workflow, with WrongWorkflow; and even in the workflow's own name, which on a real chain only Chainlink's DON can sign for, with NotFailed, as the carrier hasn't recorded a failure.
  The carrier records parcel 2 as delivered, and bob claims its 0.03 ether.
  A report for parcel 3 that arrives before the carrier's record fails, and the forwarder marks it failed, not sent. Once the carrier records parcel 3 as failed, the same report is sent again, and alice gets 0.02 ether back.
  The escrow owes nothing, and holds nothing.

$ forge script script/Demo.s.sol --sig "fork()" --fork-url https://ethereum-sepolia-rpc.publicnode.com
No files changed, compilation skipped
Script ran successfully.

== Logs ==
  A fork of Sepolia at block 12327428. At 0xF8344CFd5c43616a4366C34E3EEE75af79a74482 is KeystoneForwarder 1.0.0, and at 0x15fC6ae953E024d975e77382eEeC56A9101f9F88 MockKeystoneForwarder 1.0.0.
  An escrow taking reports from the mock forwarder: alice pays 0.05 ether, the carrier records the parcel as failed, and the workflow's report goes through Chainlink's mock forwarder, which records it as delivered, with 196825168 gas allowed. alice is refunded. Sent again, the same report is routed again by the mock forwarder, which, unlike the KeystoneForwarder and the tests' forwarder, doesn't refuse a report it has delivered, and records it as failed: the escrow refuses it, and alice is refunded once.
  An escrow taking reports only from the KeystoneForwarder, as a deployed workflow's would: the same report, which the DON hasn't signed, is refused by Chainlink's KeystoneForwarder with InvalidSignatureCount, and through the mock forwarder by the escrow, with NotForwarder. The mock forwarder lets the refused report be sent again, as the tests' forwarder does, and the escrow refuses it again. The payment stays open, for the workflow's signed report or alice's own claim.
```

The same run is kept in [docs/demo.txt](docs/demo.txt). Chainlink's MockKeystoneForwarder, which CRE's simulations write through, checks no signatures, and routes a report it has already delivered again, where the KeystoneForwarder, which the tests' forwarder follows, refuses it. The escrow doesn't rely on either: it refuses a report for a payment that's no longer open. The KeystoneForwarder refuses the same report unsigned, as only the DON can sign one. The fork's block and gas will differ when you run it, and a public RPC sometimes drops the connection, so the fork may need running again.

The workflow itself, run end to end by [scripts/e2e.sh](scripts/e2e.sh): anvil starts, the contracts are deployed from anvil's unlocked accounts, and the workflow's own handler runs on each `DeliveryFailed` event once its block is finalized, reading the escrow over RPC and sending its report through the mock forwarder. Its report is built as the DON builds one, with the workflow's name and owner, but signed by no one, as the mock forwarder checks no signatures:

```console
$ bash scripts/e2e.sh
=== RUN   TestEndToEnd
    e2e_test.go:224: deployed the tracker at 0x5FbDB2315678afecb367f032d93F642f64180aa3, the mock forwarder at 0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512 and the escrow at 0x9fE46736679d2D9a65F0992F2272dE9f3c7fa6e0
    e2e_test.go:244: alice paid bob for three parcels. The carrier recorded parcels 1 and 3 as failed, parcel 2 as delivered, and a failure for a shipment of no payment of the escrow's. alice took parcel 3's refund herself.
=== RUN   TestEndToEnd/event_1
    e2e_test.go:267: DeliveryFailed for shipment 0x1465f478…: refunded payment 1, in transaction 0xce194137…
=== RUN   TestEndToEnd/event_2
    e2e_test.go:267: DeliveryFailed for shipment 0x4d3ab350…: skipped: no open payment of the escrow's is due a refund for this shipment
=== RUN   TestEndToEnd/event_3
    e2e_test.go:267: DeliveryFailed for shipment 0x371f1912…: skipped: no open payment of the escrow's is due a refund for this shipment
=== NAME  TestEndToEnd
    e2e_test.go:294: alice has parcel 1's price back, from the workflow, and parcel 3's, from her own claim. The escrow holds parcel 2's price, for bob to claim.
--- PASS: TestEndToEnd
    --- PASS: TestEndToEnd/event_1
    --- PASS: TestEndToEnd/event_2
    --- PASS: TestEndToEnd/event_3
PASS
ok  	github.com/shux187/autorefund
```

The same run is kept in [docs/workflow-e2e.txt](docs/workflow-e2e.txt).

## API documentation

`AutoRefund`:

| Function | What it does |
|---|---|
| `pay(address payee) payable returns (uint256 id, bytes32 shipment)` | Pays into the escrow, more than zero and at most 2\*\*96 - 1 wei, for goods the payee will send. Returns the payment's number and its shipment reference, for the carrier |
| `confirmDelivery(uint256 id)` | The payer releases the payment to the payee |
| `claimPayment(uint256 id)` | The payee takes the payment, once the carrier has recorded the delivery |
| `claimRefund(uint256 id)` | The payer takes a refund, once the carrier has recorded the delivery as failed |
| `onReport(bytes metadata, bytes report)` | A report from the workflow, through the forwarder only: `report` is `abi.encode(uint256 id, bytes32 shipment)`, and refunds that payment |
| `withdraw()` | Pays the caller what's kept for them from payouts that couldn't be pushed |
| `refundablePayment(bytes32 shipment) returns (uint256)` | The open payment for a shipment the carrier has recorded as failed, or 0: what the workflow reads |
| `paymentOf(uint256 id)` | A payment's payer, amount, payee, state and shipment |
| `paymentCount()`, `paymentIdOf(bytes32)`, `owed(address)` | How many payments there are, each shipment's payment, and what's kept for each account |
| `forwarder()`, `tracker()`, `workflowOwner()`, `workflowName()`, `PAYOUT_GAS` | Its settings |
| `encodeWorkflowName(string name) returns (bytes10)` | A workflow's name as CRE encodes it |
| `supportsInterface(bytes4)` | True for IReceiver and IERC165, which the forwarder checks |

Events: `Paid`, `Released`, `Refunded`, `RefundReported` (with the ID of the workflow's version that sent the report), `PayoutKept` and `Withdrawn`. Every refusal is a custom error with its values, among them `NotForwarder`, `WrongWorkflow`, `BadMetadata`, `BadReport`, `WrongShipment`, `NotOpen`, `NotFailed`, `NotDelivered`, `NotPayer` and `NotPayee`.

`DeliveryTracker`: `recordDelivered(bytes32 shipment)` and `recordFailed(bytes32 shipment, bytes32 reason)`, for the carrier only, once for each shipment; `statusOf(bytes32)`, which is `Unknown`, `Delivered` or `Failed`; and the events `Delivered(bytes32 indexed shipment)` and `DeliveryFailed(bytes32 indexed shipment, bytes32 reason)`.

The workflow: `InitWorkflow` checks the config and sets the log trigger; its handler returns an `Outcome`, with the shipment, the payment refunded and its transaction, or why nothing was refunded. It returns an error only when something failed: a read, the report's transaction, or the escrow refusing a report while the payment is still due.

## Testing

```bash
forge fmt --check
forge test                      # unit, fuzz and invariant tests
bash scripts/tests.sh           # both sides' tests, with their output kept in docs/security/
bash scripts/coverage.sh        # coverage, failing below 95% of either contract's lines
forge script script/Demo.s.sol  # the demo on a local chain
cd workflow && go test -race ./... && cd ..  # the workflow's tests
bash scripts/fuzz.sh 60         # Go's fuzzing, for 60 seconds a target
bash scripts/e2e.sh             # the workflow end to end on anvil
bash scripts/properties.sh      # hevm, Echidna and Medusa, on Linux or in WSL
bash scripts/properties.sh mutants  # the planted bugs
bash scripts/security.sh        # every static analyser, and the dependency and secret checks
tectonic -X compile docs/report/report.tex  # the project report
```

- **Unit and fuzz tests** ([test/AutoRefund.t.sol](test/AutoRefund.t.sol), 34 tests): a failed delivery is refunded by the workflow's report, with nobody else involved, and only once; only the forwarder can deliver a report, whoever sends it and whatever it says; a report from another workflow or owner, naming another payment's shipment, a payment that doesn't exist, or with the wrong length, refunds nothing, each with its own error; a report for a payment whose delivery hasn't failed, or was delivered, refunds nothing; a report for one escrow's payment refunds nothing at another escrow, nor one for the payment with the same number at the same address on another chain, as a shipment's reference names its chain, escrow and payment; a report whose delivery reverted can be sent again, and refunds the payment once it's due; the forwarder refuses a report with too little gas to route it, and records nothing; the least gas it routes a report with covers the costliest refund; metadata of 62 bytes is taken as well as 64, and any other length is refused; the payer can claim a refund and confirm a delivery, and the payee claim a payment, each only when they should; a payout a wallet refuses, or burns its gas on, is kept for it to withdraw; a payer reentering to take its refund twice can't, and reentering to settle another payment is harmless; and the settings, ERC-165, `refundablePayment` and the encoding of names, with CRE's docs' own example.
- **The tracker** ([test/DeliveryTracker.t.sol](test/DeliveryTracker.t.sol), 4 tests): only the carrier records, each outcome once, and `DeliveryFailed`'s topic is the one the workflow filters on.
- **The vectors** ([test/Vectors.t.sol](test/Vectors.t.sol), 4 tests): the escrow and the tests' report builder match [testdata/vectors.json](testdata/vectors.json), and the vectors' own report, delivered to an escrow at the vectors' address on Sepolia's chain ID, refunds its payment.
- **Invariants** ([test/Invariants.t.sol](test/Invariants.t.sol)): a handler pays, records outcomes, sends the workflow's reports and forged ones, confirms, claims and withdraws at random, with contract wallets that start and stop refusing payment or burning gas, and keeps its own books. The escrow holds exactly the open payments and the payouts it kept, payments and refunds balance, each payment is settled at most once and as its outcome allows, and no forged report is ever taken: 256 runs of 100 calls locally, and 512 of 150 in CI.
- **The workflow** ([workflow/workflow_test.go](workflow/workflow_test.go), [workflow/vectors_test.go](workflow/vectors_test.go), 18 tests, covering 97.9% of its statements, in [go-test.txt](docs/security/go-test.txt)): with the CRE SDK's test runtime and a mock of its EVM capability, a failed delivery's payment is refunded with a report naming the payment and its shipment, written to the escrow with the configured gas; a shipment with nothing due, or a removed log, is skipped; a log that isn't the tracker's `DeliveryFailed` is refused; a report refused because the payment was settled meanwhile is skipped, and one refused while it's still due is an error, as are a failed transaction and an escrow that can't be read; a reply that doesn't say whether the escrow took the report claims no refund, and is skipped or an error the same way; the handler `InitWorkflow` registers takes a log as CRE delivers it, and its outcome wraps and unwraps as CRE's runner wraps a result; the trigger watches the tracker's event, once finalized, on the configured chain; a bad config is refused; and the topic, the selector, each payload, the shipments' references, the encoded name, and a whole report read with the SDK's own parser, match the vectors.
- **Go's fuzzing** ([workflow/fuzz_test.go](workflow/fuzz_test.go)): every payment number and shipment encodes and decodes back; and whatever log the trigger hands it, and whatever the escrow answers, the handler doesn't panic, and writes a report only for a `DeliveryFailed` event of the tracker's, not removed, for a payment the escrow says is due.
- **End to end** ([workflow/e2e_test.go](workflow/e2e_test.go)): the workflow's handler, on anvil, refunds the payment that's due, and skips a payment the payer already took a refund for and a shipment of no payment, as [Usage](#usage) shows.
- **The compiled bytecode** ([test/symbolic/](test/symbolic)): hevm proves that a report from the workflow is taken exactly when it names the payment that failed with its own shipment, for every shipment; that only the forwarder can deliver a report, and only the workflow's are taken, for every sender, owner and name; that the payer is refunded only for the failure; that a refunded payment is never settled again, by any of four ways; and that only the payee takes the delivered payment, whoever claims it. Where a payout can be reached, a payment's number is one of 1, 2, 3 and 7, as hevm can't follow a payout to an address read with a symbolic number: [the security report](docs/security-report.md) explains, and the fuzz tests try every number.
- **Fuzzing** ([test/fuzz/](test/fuzz)): Echidna and Medusa run sequences of payments, the carrier's records, the workflow's and forged reports, confirmations, claims and withdrawals, with parties that start and stop refusing payment. After each move they check that it was taken or refused exactly when it should be, and that the escrow holds exactly what it owes, by the harness's own books.
- **Planted bugs** ([scripts/mutants.sh](scripts/mutants.sh)): ten bugs, planted one at a time, show which checks catch each. The tests, Echidna and Medusa catch all ten, and hevm seven, as [mutants.txt](docs/security/mutants.txt) shows.
- **The demo** runs in CI on a local chain, and the end-to-end test on anvil, each failing unless every outcome is what it says.

The security analysis, with every tool's output, is in [docs/security-report.md](docs/security-report.md). The project report, [docs/report/report.pdf](docs/report/report.pdf), sets out the requirements, the design and this evidence in full, with every test traced to the requirements it checks.

## Security considerations

- **A demonstration, not an audited escrow.** Use it on a test network or a local chain, never with real value.
- **The carrier is trusted.** Its records decide every payment: a failure it records refunds the payer, and a delivery it records lets the payee claim. Choose a carrier both sides trust, and a tracker whose carrier can't be changed, as this one's can't. Shipment references are predictable, as they hash the chain, the escrow and the next payment's number, so a carrier could even record an outcome for a payment before it's made, which would settle as soon as it's made. The escrow doesn't refuse such a payment: as payments are numbered in turn, one outcome recorded ahead would then block every payment after it, and the carrier can record any outcome anyway.
- **The workflow can only bring a refund forward.** The escrow refunds a payment only when the carrier has recorded the failure, which is when the payer could claim the refund anyway. So a compromised workflow, or DON, could refund nothing that wasn't due, and the payer, not the workflow, is who gets the money.
- **Reports are checked for where they came from.** The forwarder, the workflow's owner and its name are each checked. The workflow's ID isn't, as it changes with each version deployed, but each refund's event names it.
- **Same-chain replays.** Chainlink's forwarder doesn't mark a report whose delivery reverted as delivered, so it can be sent again. A payment is settled once, and a refund needs the carrier's record of the failure, which never changes, so a report sent again either refunds a payment that's due, once, or nothing.
- **Payouts with a fixed allowance of gas.** A caller who sends too little gas can make a contract's payout fail. The payout is then kept for it to withdraw, and nothing is lost.
- **Simulations don't carry the workflow's identity.** CRE's docs say its command-line simulation writes through a MockKeystoneForwarder without the workflow's name and owner. The escrow always checks both, so it refuses simulated reports. Deploy it with the KeystoneForwarder, for a deployed workflow.
- **The native token can be forced in.** A contract that self-destructs can send the escrow the native token. That's never paid out, and the escrow still holds what it owes.
- **No owner, and nothing to upgrade.** To change a setting, deploy another escrow.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- **Built without a CRE account.** The workflow has never run in Chainlink's DON. It was tested with the CRE SDK's test runtime, and end to end on anvil, through a forwarder that checks no signatures. CRE's command-line simulation needs an account, so it wasn't used.
- **No timeout.** A payment stays open until the carrier records an outcome or the payer confirms the delivery. If the carrier records nothing, only the payer can release the payment, and nobody can refund it.
- **The native token only,** in amounts up to 2\*\*96 - 1 wei. Payments in an ERC-20 token aren't taken.
- **One carrier for each escrow,** fixed when it's deployed.
- **Gas from the tests' forwarder.** Gas is measured through the tests' forwarder, which applies the real one's routing rules but checks no signatures, so a real report costs more by its signatures' checks.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p115-chainlink-auto-refund`.

## License

[MIT](LICENSE)
