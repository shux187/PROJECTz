# Chainlink Cross-Chain Governance Messenger

> P117 · part of the [shux187/PROJECTz](https://github.com/shux187/PROJECTz) engineering portfolio · branch `p117-chainlink-governance-messenger`

A vote held on one chain is carried out on another, over Chainlink CCIP. On the voting chain, `GovernanceSender` holds a fixed set of voters: one proposes actions for another chain, encoded there once, and once a quorum approves, anyone pays CCIP's fee to send the decision, once, before it expires. On the far chain, `GovernanceReceiver` takes a decision only from CCIP's router, only from that sender on that chain, and only once. It queues each decision for a delay, in which a guardian can cancel it; after it, anyone can carry it out, with exactly the actions voted on, all or none. A decision whose call fails is kept, and anyone can retry it without a new vote, until it expires, and an expired decision never runs. hevm proves who may deliver, when a decision may run and that a cancelled one never does on the compiled bytecode; Echidna and Medusa fuzz whole histories of votes, deliveries, executions, retries and cancellations; and the demo has CCIP's own routers on forks of Sepolia and Base Sepolia send a decision and deliver it.

[![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p117-chainlink-governance-messenger)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap117-chainlink-governance-messenger)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Solidity 0.8.34](https://img.shields.io/badge/solidity-0.8.34-363636)](foundry.toml)
[![Foundry 1.8.6](https://img.shields.io/badge/foundry-1.8.6-orange)](foundry.toml)
[![CCIP 2.0.0](https://img.shields.io/badge/CCIP-2.0.0-375BD2)](src/vendor/ccip/README.md)
[![OpenZeppelin 5.7.0](https://img.shields.io/badge/OpenZeppelin-5.7.0-4E5EE4)](.gitmodules)

## Features

- **Votes on one chain.** A fixed set of voters, and a quorum of more than half of them. A proposal names the chain it's for, and is tied to that chain's receiver when it's made. Voting lasts a set period, and a proposal passes as soon as the quorum approves.
- **Actions encoded once, and checked on arrival.** A proposal's actions, each a target, an amount of ether and call data, are ABI-encoded when it's made: those bytes are what the voters approve, what's sent, and what the receiver hashes on arrival. Only actions with that hash run.
- **Sent once, by anyone.** Anyone sends a passed proposal's decision, paying CCIP's fee in the native token, with anything over it refunded. A proposal is sent once.
- **A delay before anything runs.** The receiver queues each decision for its delay, between an hour and 30 days, in which its guardian can cancel it.
- **Failed decisions kept, and retried.** A decision's actions run all or none. If one fails, the decision is kept as failed, and anyone can retry it, with no new vote, until it expires.
- **Expiry.** A decision expires a set time after voting ends. An expired proposal can't be sent; one that arrives expired is recorded and never runs; and a queued or failed one stops running once it expires.
- **Self-governed.** The receiver's delay and guardian change only through a decision.

## Architecture

```mermaid
flowchart LR
  voters[Voters] -->|propose, approve| sender[GovernanceSender, voting chain]
  anyone1[Anyone] -->|sendDecision, with the native fee| sender
  sender -->|ccipSend| routerA[(CCIP router)]
  routerA -.->|CCIP: verified, then executed| routerB[(CCIP router)]
  routerB -->|ccipReceive| receiver[GovernanceReceiver, far chain]
  guardian[Guardian] -->|cancel, during the delay| receiver
  anyone2[Anyone] -->|execute, retry| receiver
  receiver -->|the actions voted on| targets[Contracts it governs]
```

A proposal's actions are encoded once, and the voters approve them. A passed decision goes to CCIP as one message: the proposal's number, when it expires, and the encoded actions, with no CCIP tokens and a gas limit for the receiver. CCIP's router quotes the fee, and its ramps carry the message. Once the voting chain is final, CCIP's verifiers attest to it, and its executor delivers it through the far chain's router. The receiver checks who sent it and from where, that it's new, and that its actions decode, and queues it. After the delay, anyone carries it out with the actions, which must hash to what arrived; the receiver calls itself to run them, so one failure undoes them all.

| File | What it does |
|---|---|
| [`src/GovernanceSender.sol`](src/GovernanceSender.sol) | The voting side: proposals, approvals, and sending decisions |
| [`src/GovernanceReceiver.sol`](src/GovernanceReceiver.sol) | The far side: taking decisions, the delay, cancelling, carrying out and retrying |
| [`src/Action.sol`](src/Action.sol) | One call a decision makes, and the limits on a proposal |
| [`src/vendor/ccip/`](src/vendor/ccip) | CCIP's client library and interfaces, vendored unmodified, with their source and hashes |
| [`test/mocks/MockRouter.sol`](test/mocks/MockRouter.sol) | A stand-in for CCIP on one chain, written from scratch after its Router 1.2.0 |
| [`test/`](test) | Unit, fuzz and invariant tests, with Foundry |
| [`test/symbolic/GovernanceSymbolic.sol`](test/symbolic/GovernanceSymbolic.sol) | Properties hevm proves on the compiled bytecode |
| [`test/fuzz/GovernanceProperties.sol`](test/fuzz/GovernanceProperties.sol) | A harness Echidna and Medusa fuzz, which checks every move |
| [`script/Demo.s.sol`](script/Demo.s.sol) | The demo below |

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Contracts | Solidity, for the Prague EVM, with the optimizer at 200 runs | 0.8.34 |
| Cross-chain messages | Chainlink CCIP: its client library and interfaces, and on Sepolia and Base Sepolia its Routers and ramps | 2.0.0; Router 1.2.0, OnRamp and OffRamp 2.0.0 |
| Ownership and reentrancy guard | OpenZeppelin Contracts | 5.7.0 |
| Build, tests, coverage, linting and the demo | Foundry's forge, with forge-std | 1.8.6, 1.17.0 |
| Symbolic execution | hevm with Bitwuzla | 0.58.0, 0.9.1 |
| Fuzzing | Echidna and Medusa, compiling the harness with solc through crytic-compile, with Slither's analysis of it for Echidna | 2.4.0, 1.5.1, 0.8.34, 0.4.2, 0.11.6 |
| Static analysis | Slither, Wake, forge lint | 0.11.6, 4.22.2, 1.8.6 |
| Dependencies and secrets | OSV-Scanner, gitleaks | 2.7.1, 8.30.1 |
| CI | GitHub Actions on Linux | |

CCIP's Router and ramps are under the Business Source License, so none of their code is copied: only the MIT-licensed client files are, and the tests' router is written from scratch.

## Prerequisites

- [Foundry](https://getfoundry.sh) 1.8.6, and git, for the forge-std and OpenZeppelin submodules.
- For the property tools: hevm, Bitwuzla, Echidna, Medusa, solc 0.8.34 and crytic-compile; for the static analysis: Slither, Wake, OSV-Scanner and gitleaks, as in CI. They run on Linux, or in WSL.
- For the fork demo: Sepolia and Base Sepolia RPC endpoints. The demo only reads from them, and uses public ones if none are given.
- To use it on test networks: test ETH on both chains, for gas and CCIP's fees, from a faucet. Use test networks, never Mainnet with real value.

## Installation

```bash
git clone -b p117-chainlink-governance-messenger --single-branch --recurse-submodules https://github.com/shux187/PROJECTz.git p117-chainlink-governance-messenger
cd p117-chainlink-governance-messenger
forge build
```

## Configuration

Deploy the sender on the voting chain first, with `GovernanceSender(router, voters, quorum, votingPeriod, validity, owner)`:

| Argument | What it is |
|---|---|
| `router` | CCIP's router on the chain, which must be a contract: on Sepolia `0x0BF3dE8c5D3e8A2B34D2BEeB17ABfCeBaf363A59`, and on Base Sepolia `0xD3b06cEbF099CE7DA4AcCf578aaebFDBd6e88a93`, from CCIP's directory |
| `voters` | The voters, each once, none the zero address. They're fixed |
| `quorum` | How many must approve a proposal: more than half the voters, and no more than all of them |
| `votingPeriod` | How long voting on a proposal lasts, in seconds, up to `MAX_PERIOD`, a year |
| `validity` | How long after voting ends a decision may still be sent and carried out, in seconds, up to a year |
| `owner` | Who names the receiver on each chain, in two-step ownership |

Then deploy the receiver on the far chain, with `GovernanceReceiver(router, sourceChain, sender, delay, guardian)`: CCIP's router there, the voting chain's CCIP selector (Sepolia's is `16015286601757825753`, and Base Sepolia's `10344971235874465080`), the sender's address, a delay between `MIN_DELAY`, an hour, and `MAX_DELAY`, 30 days, and a guardian, or the zero address for none. Finally the sender's owner calls `setReceiver(chain, receiver)`. Make `validity` longer than the delay, with room for CCIP's own time to deliver: a decision that arrives with its delay or less left before it expires could never run, so it's recorded as expired. Make the receiver the owner of whatever it governs, and fund it with ether if decisions are to send any.

Each message asks CCIP for `RECEIVE_GAS`, 300,000 gas, for the receiver. A proposal holds at most `MAX_ACTIONS`, 8, actions, and `MAX_PAYLOAD`, 4,096 bytes of them encoded, so the largest decision fits in that gas: taking it costs 186,501 gas, 62% of it, and a test fails above 70%.

## Usage

A real run of [script/Demo.s.sol](script/Demo.s.sol), first on a local chain with the tests' stand-in for CCIP's router on each of two chains, then on forks of Sepolia and Base Sepolia with CCIP's own routers. Nothing is broadcast: both are simulations on this machine. It fails unless every outcome is what it says. On the forks, the decision is made and sent on Sepolia; on Base Sepolia, the receiver and the Settings contract it owns are deployed where the decision expected them, with CREATE2, and CCIP's router delivers the same message, by its ID and with the data the sender sent, from its OffRamp for Sepolia. A fork can't watch CCIP's network carry it, so the delivery is made from the OffRamp's address:

```console
$ forge script script/Demo.s.sol
Compiling 30 files with Solc 0.8.34
Solc 0.8.34 finished in 2.98s
Compiler run successful!
Script ran successfully.
Gas used: 15165850

== Logs ==
  Votes are held on Sepolia by alice, bob and carol, two of whom must approve. Decisions are carried out on Base Sepolia by the receiver, which owns a Settings contract, after a delay of two days in which the guardian can cancel them.
  Proposal 1, to set the rate to 250 on Base Sepolia, is approved by alice and bob. bob sends it, paying 0.01 ether for CCIP's fee of 0.001000 ether: the rest is refunded. CCIP delivers it, and it's queued for two days.
  Carried out at once, it's refused with TooEarly. Two days later anyone can carry it out: mallory does, and the rate on Base Sepolia is 250.
  Proposal 2 grants bob 0.5 ether from the receiver. When it's carried out, the receiver holds no ether, so the call fails: the decision is kept as Failed. Once carol funds the receiver, anyone retries it, with no new vote, and bob is paid.
  Proposal 3 would set the rate to 9999. It passes, but the guardian cancels it during its delay, and it's refused when carried out: the rate stays 250.
  mallory deploys a governance of her own on Sepolia, votes alone to set the rate to 0, and sends it to the receiver. CCIP delivers it, and the receiver refuses it with UnknownSender, so the message fails. Handed to the receiver straight, it's refused with InvalidRouter.
  Proposal 1 can't run again: carried out again it's refused with WrongStatus, and delivered again with AlreadyReceived.
  Proposal 4 is sent an hour before it expires, ten days after it was made, and CCIP delivers it two hours later: the receiver records it as Expired, and it never runs. Proposal 5 is never sent, and once it expires it can't be. The rate stays 250.

$ forge script script/Demo.s.sol --sig "forks()"
No files changed, compilation skipped
Script ran successfully.
Gas used: 5057234

== Logs ==
  A fork of Sepolia at block 12329614. CCIP's router there is Router 1.2.0, and its ramp for Base Sepolia is OnRamp 2.0.0.
  The governance votes on Sepolia: proposal 1, to set the rate to 250 on Base Sepolia, passes. CCIP's router quotes 0.000344 ether to carry it, and takes it as 0xa240c8b1661c6f4f5a1dc46157554b25bd6185247340a2b17b4c07420961bea8.
  A fork of Base Sepolia at block 71251277. CCIP's router there is Router 1.2.0, and its ramp from Sepolia is OffRamp 2.0.0. From that ramp, the router delivers the decision to the receiver, which queues it; two days later it runs, and the rate is 250.
  mallory's copy of the decision is refused by CCIP's router with OnlyOffRamp, as only its ramps deliver messages, and handed to the receiver straight, by the receiver, with InvalidRouter.
```

The same output is in [docs/demo.txt](docs/demo.txt).

## API documentation

`GovernanceSender`:

| Function | What it does |
|---|---|
| `propose(uint64 chain, Action[] actions) returns (uint256 proposalId)` | A voter proposes actions for a chain with a receiver: one to eight, each with a target, within 4,096 bytes encoded |
| `approve(uint256 proposalId)` | A voter approves a proposal, once, while voting is open |
| `sendDecision(uint256 proposalId) payable returns (bytes32 messageId)` | Anyone sends a passed proposal's decision through CCIP, once, before it expires, paying the native fee, with anything over it refunded |
| `quote(uint256 proposalId) returns (uint256 fee)` | CCIP's native fee for sending it |
| `stateOf(uint256 proposalId) returns (State)` | `Unknown`, `Voting`, `Passed`, `Sent`, `Defeated` or `Expired` |
| `proposalOf(uint256 proposalId)`, `hasApproved(uint256, address)`, `isVoter(address)`, `receiverOf(uint64)`, `proposalCount()` | What's stored |
| `setReceiver(uint64 chain, address receiver)` | The owner names a chain's receiver, or removes it with the zero address. Proposals already made keep theirs |
| `router()`, `quorum()`, `voterCount()`, `votingPeriod()`, `validity()`, `RECEIVE_GAS`, `MAX_PERIOD` | The settings |

`GovernanceReceiver`:

| Function | What it does |
|---|---|
| `ccipReceive(Client.Any2EVMMessage message)` | A decision from CCIP's router only, from the sender on the source chain only, once: queued, or recorded as expired |
| `execute(bytes32 messageId, Action[] actions) returns (bool ok)` | Anyone carries out a queued decision after its delay, before it expires, with the actions voted on. False, with the decision kept as failed, if an action fails |
| `retry(bytes32 messageId, Action[] actions) returns (bool ok)` | Anyone tries a failed decision again, before it expires |
| `cancel(bytes32 messageId)` | The guardian, or the receiver through a decision, cancels a queued or failed decision that hasn't expired |
| `setDelay(uint64)`, `setGuardian(address)` | Only through a decision |
| `statusOf(bytes32 messageId) returns (Status)` | `Unknown`, `Queued`, `Executed`, `Failed`, `Cancelled` or `Expired`, counting a queued or failed decision past its expiry as expired |
| `decisionOf(bytes32)`, `messageOfProposal(uint256)`, `hashActions(Action[])` | What's stored, and the hash actions must have |
| `router()`, `sourceChain()`, `sender()`, `delay()`, `guardian()`, `MIN_DELAY`, `MAX_DELAY` | The settings |
| `supportsInterface(bytes4)` | True for CCIP's receiver interface and ERC-165, which CCIP checks before calling it |

The decision's actions are in the sender's `ProposalCreated` event and the receiver's `DecisionQueued` event. Events: `ReceiverSet`, `ProposalCreated`, `Approved`, `DecisionSent` (with CCIP's message ID and the fee), `DecisionQueued`, `DecisionExpired`, `DecisionExecuted`, `DecisionFailed` (with why), `DecisionCancelled`, `DelaySet` and `GuardianSet`. Every refusal is a custom error with its values, among them `NotVoter`, `VotingClosed`, `NotSendable`, `InvalidRouter`, `UnknownSender`, `AlreadyReceived`, `DuplicateProposal`, `WrongStatus`, `TooEarly`, `WrongActions` and `NotGuardian`.

## Testing

```bash
forge fmt --check
forge test                      # unit, fuzz and invariant tests
bash scripts/coverage.sh        # coverage, failing below 95% of either contract's lines
forge script script/Demo.s.sol  # the demo on a local chain
forge script script/Demo.s.sol --sig "forks()"  # the demo on forks of Sepolia and Base Sepolia
bash scripts/properties.sh      # hevm, Echidna and Medusa, on Linux or in WSL
bash scripts/properties.sh mutants  # the planted bugs
bash scripts/security.sh        # Slither, Wake, forge lint, OSV-Scanner and gitleaks
```

- **The sender** ([test/GovernanceSender.t.sol](test/GovernanceSender.t.sol), 14 tests): the settings are checked when it's deployed, with periods of up to a year; only the owner names a chain's receiver; a proposal is encoded once, as the event and the stored proposal show, and a proposal from a stranger, for a chain with no receiver, with no actions, too many, an action with no target or too long, is refused; each voter approves once, while voting is open; a proposal is voting, passed, sent, defeated or expired as the votes and the clock say, and a fuzz test checks it for every number of approvals and any time; a decision is sent only once passed, and only once, carrying the bytes voted on, from the sender; overpayment is refunded, underpayment refused, and a sender that can't take a refund can still pay exactly; and a proposal keeps its receiver when the owner changes it.
- **The receiver** ([test/GovernanceReceiver.t.sol](test/GovernanceReceiver.t.sol), 27 tests): the plan's seven: a passed vote runs on the other chain; nothing runs before its delay; a decision from a stranger, sent straight, from another chain, from another contract, or from a rogue governance through CCIP, is refused; a cancelled decision never runs; a failed decision is kept and retried without a new vote; an executed decision can't run again, from outside or from inside its own actions; and an expired decision never runs, whether it arrives expired or too late to wait out its delay, is left queued or is left failed, nor can it be cancelled. A decision queued with one second to run in runs in that second and not a second before. And: only the actions voted on run; a message and a proposal arrive once; a message with tokens, no actions or too many is refused; actions run all or none; only the guardian, or a decision, cancels, and a failed decision can be cancelled too; the delay and the guardian change only through a decision, and a decision can cancel another; actions can send ether; and the largest decision a proposal may hold costs under 70% of `RECEIVE_GAS`. Two are fuzz tests: a decision runs exactly between its delay and its expiry, at any time, and no caller but the router, and no sender but the governance's, gets one in.
- **Invariants** ([test/Invariants.t.sol](test/Invariants.t.sol)): a handler proposes, approves, sends, delivers in any order, executes, retries, cancels, makes the target fail at times, sends a rogue governance's messages and lets time pass. Each decision runs at most once; a stranger's never runs or is even taken in; what ran had passed, was sent, waited its delay and hadn't expired, and a decision is marked executed exactly when it ran; and a proposal is sent only once it passed, and arrives in one message at most: 256 runs of 100 calls locally, and 512 of 150 in CI.
- **The compiled bytecode** ([test/symbolic/](test/symbolic)): hevm proves that only the router delivers; that only the sender on its chain gets a decision in; that a decision runs exactly when its delay has passed and it hasn't expired, and only once; that a cancelled decision never runs, by execution or by retry, at any time; that only the guardian, or the receiver itself, cancels; that only the actions voted on run; and that a proposal passes only with a quorum, until it expires, and a voter approves only while voting is open.
- **Fuzzing** ([test/fuzz/](test/fuzz)): Echidna and Medusa run sequences of proposals, approvals, sends, deliveries in any order, executions, retries, cancellations and a rogue governance's messages, hours apart. After each move they check that it was taken or refused exactly when it should be, and what must always hold.
- **Planted bugs** ([scripts/mutants.sh](scripts/mutants.sh)): thirteen bugs, planted one at a time, each caught by the tests and by at least one of hevm, Echidna and Medusa, in [docs/security/mutants.txt](docs/security/mutants.txt).
- **The demo** runs in CI on a local chain, failing unless every outcome is what it says.

The security analysis, with every tool's output, is in [docs/security-report.md](docs/security-report.md).

## Security considerations

- **A demonstration, not audited governance.** Use it on test networks, never with real value.
- **CCIP is trusted.** A decision is taken only from CCIP's router on the receiver's chain, and CCIP's verifiers and executor decide what that router delivers. Deploy with the routers from CCIP's directory.
- **The voters are trusted, as a group.** A quorum of them can make the receiver call anything. The delay and the guardian are the check on that: watch `DecisionQueued`, and cancel what shouldn't run.
- **The guardian can only stop things.** It cancels decisions, and can't make one. A guardian that cancels everything blocks governance until a decision replaces it, which it can cancel too; set no guardian if that's a concern, and rely on the delay alone.
- **The sender's owner names receivers.** A malicious owner could name a receiver of their own for new proposals, but not change one already made, and `ProposalCreated` names each proposal's receiver, so voters see it before they approve. Use a multisig, and watch `ReceiverSet`.
- **Messages refused stay with CCIP.** A message from anyone but the sender, or from another chain, is refused, and CCIP records it as failed. It can never be taken later, as the receiver's sender and chain are fixed.
- **Anyone can carry out or retry a decision**, once its delay has passed. Someone could carry one out with gas enough for the receiver but too little for an action, so that the action fails and the decision is kept as failed: anyone then retries it, with no harm but the gas. Actions run all or none, but a target that itself carries on when a call of its own runs out of gas could be steered this way: give such actions a target that doesn't.
- **Actions run as the receiver.** They can call the receiver itself, to change its delay or guardian, or to cancel another decision, but can't carry out another decision while one runs.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- **Not deployed on test networks.** The fork demo shows CCIP's routers on Sepolia take a decision and on Base Sepolia deliver one, from their real ramps, but no decision has crossed between chains through CCIP's network: that needs both contracts deployed, and test ETH for gas and fees.
- **Approval voting by a fixed set of voters,** with one vote each: no token-weighted votes, no votes against, and no way to change the voters.
- **One voting chain for each receiver,** fixed when it's deployed.
- **Fees in the native token only,** not LINK.
- **A decision sent late can be lost.** Anyone can send a passed proposal up to the moment it expires, and `Sent` is final. If CCIP delivers it with less than the delay left, the receiver records it as expired, and the proposal can't be sent again: propose it again. The demo's proposal 4 shows it.
- **The executor supplies the actions,** from the `DecisionQueued` or `ProposalCreated` event: the receiver keeps only their hash.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p117-chainlink-governance-messenger`.

## License

[MIT](LICENSE)
