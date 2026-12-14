# Security analysis: Cross-Chain Governance Messenger

The security analysis of `GovernanceSender` and `GovernanceReceiver` for their first release, `p117-v1.0.0`, made on 2026-12-13 with the tools below. It records what they reported and what was done about each finding, and what an independent review found. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

Every tool comes from the [portfolio's plan](https://github.com/shux187/projects/blob/main/docs/04-web3-plan.md#security-testing), which allows only maintained tools, and each one's version is pinned in CI. The contracts use OpenZeppelin Contracts v5.7.0, for two-step ownership and a reentrancy guard, and CCIP's client library and interfaces v2.0.0, vendored unmodified. The tests and the demo use forge-std v1.17.0. Both libraries are git submodules.

## What's at risk

Whatever the receiver governs: it calls any contract with any data and ether a decision names. So the threats are:

- **A decision nobody voted for:** a message from anyone but CCIP's router, from a contract other than the sender, or from another chain; a proposal passing without its quorum, or approved by a stranger, twice by one voter, or after voting closed.
- **Other actions than those voted on:** actions swapped between the vote and the execution, or after arrival.
- **A decision run twice:** a message delivered again, a proposal sent twice, or an execution that runs again, from outside or from inside its own actions.
- **A decision run too early or too late:** before its delay, when the guardian could still stop it, or after it expired, long after the vote.
- **A cancellation that doesn't stick,** or a cancellation by someone other than the guardian.
- **A decision lost:** one whose call fails thrown away, or one CCIP can't deliver because it runs out of gas.
- **Fees:** the sender keeping overpaid ether, or a refund that fails silently.

## Summary

| Tool | What it does | Result |
|---|---|---|
| Foundry 1.8.6: unit and fuzz tests | Each rule of the sender and the receiver: the plan's seven tests, the settings' bounds, every refusal, all-or-nothing actions, reentrancy, self-government, ether in actions, the edges of a decision's window, and the largest decision within 70% of its gas limit | All 41 pass, with each fuzz test run 1,000 times locally and 5,000 in CI |
| Foundry 1.8.6: invariant tests | A handler that proposes, approves, sends, delivers in any order, executes, retries, cancels, fails the target at times, sends a rogue governance's messages and lets time pass | All four hold: 256 runs of 100 calls locally, and 512 of 150 in CI, none reverting |
| hevm 0.58.0, with Bitwuzla 0.9.1 | Proves seven properties on the compiled bytecode, for every input | All seven proved, in 40 seconds |
| Echidna 2.4.0 | Fuzzes whole histories, checking after every move that it was taken or refused exactly when it should be, and what must always hold | 100,000 calls, and no assertion broken, with Slither's analysis of the harness |
| Medusa 1.5.1 | Fuzzes the same harness again, with its own strategies | 317,633 calls, and no assertion broken |
| Slither 0.11.6 | Static analysis, with every detector, of `src/` without the vendored files | 12 findings, each reviewed below. None called for a change |
| Wake 4.22.2 | Static analysis, with every detector, of the same | One finding, reviewed below |
| forge lint 1.8.6 | Foundry's own linter, with every lint, on the same | 17 warnings and 13 notes, of the same kinds as Slither's and Wake's, and one lint turned off in the code, with its reason |
| OSV-Scanner 2.7.1 | Known vulnerabilities in forge-std and OpenZeppelin, at the commits they're pinned to | None (D-1) |
| gitleaks 8.30.1 | Secrets in the files, and in every commit on the branch | None, with the submodules' files left out (G-1) |

Coverage, with every test, is 100% of the receiver's 92 lines and 98.6% of the sender's 73, all but one, in [coverage.txt](security/coverage.txt). CI fails below 95% of either's lines.

The tools' outputs are in [docs/security/](security/), all made in Ubuntu under WSL, with the versions CI pins. Slither's, Wake's, forge lint's, OSV-Scanner's and gitleaks' come from a fresh clone of commit 412e628, and hevm's, Echidna's, Medusa's and the planted bugs' from a copy of its files. Coverage, and the demo's runs in [demo.txt](demo.txt), come from the same contracts and tests, before the fix to the fuzzing harness (F-2). CI run [49306231628](https://github.com/shux187/projects/actions/runs/49306231628) passed every job on commit 412e628, running all of it but the planted bugs, which aren't in CI. The release's commit differs from 412e628 only in its documentation.

## Findings and what was done

| ID | Source | Finding | What was done |
|---|---|---|---|
| S-1 | Slither (Medium) | `_run` writes the decision's status, `Failed`, after its call to `runActions` (`reentrancy-no-eth`) | **Intended.** The status is set to `Executed` before the call, so actions that call back can't run the decision again, and `execute` and `retry` are guarded against reentrancy. The write after the call happens only when the call reverted, undoing everything the actions did. A unit test has an action call back into `execute`: it's refused, and the decision fails |
| S-2 | Slither (Low), forge lint | `runActions` calls each action's target in a loop (`calls-loop`, `require-revert-in-loop`) | **Intended.** The actions are the decision, at most eight, and a failure of any must undo them all. A target that always fails only fails its own decision, which can be cancelled or left to expire |
| S-3 | Slither (Informational), forge lint (note) | Low-level calls in `runActions` and in `sendDecision`'s refund (`low-level-calls`) | **Intended.** An action is any call to any contract, with ether, so it needs a low-level call; its result is checked and a failure reverts with `ActionFailed`. The refund forwards all the gas, so a contract wallet can take it, and a failure reverts with `RefundFailed` |
| S-4 | Slither (Low), forge lint | The guardian, in the constructor and in `setGuardian`, isn't checked against the zero address (`missing-zero-check`) | **Intended.** The zero address means no guardian: then only a decision can cancel another |
| S-5 | Slither (Low), forge lint | Five functions compare times with `block.timestamp` (`timestamp`, `block-timestamp`) | **Accepted.** Voting, the delay and expiry last hours or days, and a validator can shift a block's time by seconds |
| S-6 | Slither (Informational), forge lint (note) | `GuardianSet`'s address isn't indexed (`unindexed-event-address`, `event-fields`) | **Kept.** It's emitted only when a decision changes the guardian, rarely enough to find without an index |
| W-1 | Wake (low confidence) | Possible reentrancy in `runActions` (`reentrancy`) | **Intended**, as S-1: only the receiver can call `runActions`, from `_run`, after the decision is marked executed, under the reentrancy guard |
| L-1 | forge lint | `runActions` sends ether to an address in calldata (`arbitrary-send-eth`) | **Intended.** The address and the amount are the actions the voters approved, checked against their hash. `runActions` refuses every caller but the receiver |
| L-2 | forge lint | `_run` emits `DecisionExecuted` and `DecisionFailed` after its call (`reentrancy-events`); the same lint is turned off at `sendDecision`'s `DecisionSent`, with its reason | **Intended.** Which event to emit depends on the call's result, and `DecisionSent` needs the message's ID the router returns. Neither call can re-enter to change what the event says: `_run` is guarded, and the router is fixed and the proposal marked sent first |
| L-3 | forge lint | `propose` and `ccipReceive` truncate `block.timestamp` to 64 bits (`unsafe-typecast`), and the constructor, `propose` and `runActions` revert inside loops (`require-revert-in-loop`) | **Accepted.** A 64-bit time lasts for 584 billion years. The loops check each action or voter, refusing the whole call on a bad one |
| L-4 | forge lint (notes) | Immutables in mixedCase (`screaming-snake-case-immutable`), a storage write in the constructor's loop (`costly-loop`), and `keccak256` in Solidity rather than assembly (`asm-keccak256`) | **Kept.** The immutables are read as functions, so they're named as such, as Slither prefers. The constructor writes each voter once. The hash is of calldata of any length, clearer in Solidity |
| G-1 | gitleaks | 180 well-known private keys of test accounts, all in OpenZeppelin's `test/` folder in the submodule | **Left out.** `.gitleaks.toml` leaves `lib/` out of the scan of the files: it holds only forge-std and OpenZeppelin at pinned commits. The scan of every commit covers this project's own history, which never holds a submodule's files |
| D-1 | OSV-Scanner | Walking `lib/`, it read OpenZeppelin's npm lockfile, for the tools its own repository is developed with, and reported their known vulnerabilities, among them three in `ws` 8.18.3, a development dependency | **Not applicable, and left out.** This project never installs them: it compiles OpenZeppelin's Solidity files only. `scripts/security.sh` leaves `lib/` out of the walk, and OSV-Scanner still looks up the submodules' commits, from this project's git records. It finds nothing for them |
| H-1 | hevm | `check_onlyTheGuardianCancels` failed, with the receiver itself as its counterexample | **The property was wrong.** By design the receiver can cancel a decision, through another decision, as a unit test shows. The property now allows the guardian or the receiver, and holds |
| H-2 | hevm | The first run stopped at its 20-minute limit with no result. Run alone, a property that sent a decision through the mock router, on symbolic votes and times, didn't finish in four minutes | **Replaced.** The property now checks the proposal's state, which `sendDecision` alone decides whether to send by, and is proved in 16 seconds. The unit and fuzz tests send decisions with and without a quorum |
| F-1 | Invariant tests | The handler's first version almost never carried a decision out: a proposal needed separate calls to propose, approve twice, send and deliver, so in a sample run no decision ran, and the invariants held vacuously. Its first fix overflowed on a large seed, a bug in the handler | **Fixed.** A proposal is approved by up to three voters when it's made, and half the decisions are delivered when sent. Each run now carries decisions out, and the seed is reduced first |
| F-2 | Echidna, Medusa | After R-9's fix, the harness still expected a queued or failed decision to be cancellable once it had expired. Both fuzzers broke its assertion on the unmodified contracts, so the run of the planted bugs made with it was void | **Fixed.** The harness expects a cancellation only before expiry, both fuzzers pass, and the planted bugs were run again |

Every finding was fixed or explained, and the tests were run again afterwards. All pass.

## Planted bugs

`scripts/mutants.sh` plants thirteen bugs, one at a time, in copies of the contracts, and runs the tests, each hevm property on its own, Echidna and Medusa against each. Every bug was caught by the tests, and by at least one of the other three. The whole run is in [mutants.txt](security/mutants.txt).

| Bug | Tests | hevm | Echidna | Medusa |
|---|---|---|---|---|
| Anyone, not only CCIP's router, can deliver a decision | Caught | Caught | Missed | Missed |
| A decision from any contract on the source chain is taken | Caught | Caught | Caught | Caught |
| A decision runs before its delay has passed | Caught | Caught | Caught | Caught |
| A queued or failed decision still runs after it expires | Caught | Caught | Caught | Caught |
| A decision isn't marked executed, so it can run again | Caught | Caught | Caught | Caught |
| Cancelling doesn't stick | Caught | Caught | Caught | Caught |
| Any actions run, not only the ones voted on | Caught | Caught | Missed | Missed |
| A failed decision isn't kept as failed, so it can't be retried | Caught | Missed | Caught | Caught |
| A decision runs a second before its delay has passed | Caught | Caught | Missed | Missed |
| A decision still runs in the second it expires | Caught | Caught | Missed | Missed |
| A decision too late to wait out its delay is queued, never to run | Caught | Missed | No result in 900 s | Caught |
| A proposal passes with one approval fewer than the quorum | Caught | Caught | Caught | Caught |
| A proposal isn't marked sent, so its decision can be sent again | Caught | Missed | Caught | Caught |

The fuzzers' harness only delivers through the router and always executes with the actions voted on, so it can't see the first and seventh bugs, and its random delays almost never land on the one second the window's edges move by: hevm's properties and the tests are written for those. No hevm property is about retrying, sending twice or arriving late, which the fuzzers and the tests check. On the late-arrival bug, Echidna hadn't finished when it was stopped after 900 seconds, and Medusa caught it.

## The independent review

An independent review, by a separate model working read-only from the code, the tests, the outputs and this report, at commit a9ba501, found no high-severity bug. It requested changes for two medium findings and six low ones, and noted three nits:

| ID | Severity | Finding | What was done |
|---|---|---|---|
| R-1 | Medium | CI ran the demo as `forge script … \| tee demo.txt` in a shell without `pipefail`, so a failing demo would have passed | **Fixed.** The step runs in `bash -eo pipefail` |
| R-2 | Medium | This report still had two sections to fill, while the plan ticked it as done | **Fixed.** Filled once the outputs they cite existed |
| R-3 | Low | A decision arriving with less than its delay left before it expired was queued, though it could never run; and a decision sent at the last moment is lost, as `Sent` is final | **Fixed, and documented.** The receiver records such a decision as expired, with `DecisionExpired`; a unit test, the fuzz harness and a planted bug check it. The README lists the late send as a known limitation |
| R-4 | Low | `ProposalCreated` didn't name the proposal's receiver, which the owner chooses | **Fixed.** It does, and the unit test checks it |
| R-5 | Low | The gas test showed only that the largest decision fits in `RECEIVE_GAS`, not by how much | **Fixed.** It measures 186,501 gas, 62% of the limit, and fails above 70% |
| R-6 | Low | hevm's quorum property never reached a passed proposal's expiry | **Fixed.** It lets any time pass after the votes, and checks a passed proposal is expired from its expiry on |
| R-7 | Low | `scripts/properties.sh` would pass a Medusa run cut short by its time limit, or an hevm run that checked no property | **Fixed.** It fails unless Medusa reaches its limit of calls, and hevm proves every `check_` property there is |
| R-8 | Low | An executor can give a decision gas enough for the receiver but not for an action, failing it on purpose | **Documented.** All-or-nothing actions and retry contain it; the README warns against targets that carry on when a call of their own runs out of gas |
| R-9 | Nit | A queued or failed decision could still be cancelled after it expired | **Fixed.** `cancel` refuses it, and a unit test shows it |
| R-10 | Nit | A voting period or validity near 2\*\*64 seconds would make every proposal overflow | **Fixed.** Each is at most a year, `MAX_PERIOD`, and a unit test takes a year and refuses a second more |
| R-11 | Nit | No planted bug, and no test, was at the exact edges of a decision's window | **Fixed.** A test runs a decision in the last second of its window and refuses it a second before; three planted bugs move the window's edges by a second, and skip the late arrival check |
| R-12 | Nit | A comment in the receiver was 123 characters long, over the formatter's limit of 120, which `forge fmt` doesn't apply to comments | **Kept.** `forge fmt --check` passes, and the release keeps the code exactly as the reviewer approved it |
| R-13 | Nit | On the late-arrival bug, Echidna hadn't finished when it was stopped after 900 seconds | **Kept, as recorded.** The tests and Medusa caught it |

The reviewer re-checked every fix at commit 412e628, and every figure in this report and the README against the outputs, and approved it. It found nothing new but R-12 and R-13, both nits.

## What isn't covered

- **No deployment.** The contracts have run against CCIP's routers only on forks: on Sepolia, the router took a decision, and on Base Sepolia, the router delivered it from its real OffRamp to the receiver. No decision has crossed between chains through CCIP's network, with its verifiers and executor.
- **CCIP is trusted.** Its routers, ramps, verifiers and executor are Chainlink's, and outside this analysis.
- **The voters and the guardian are trusted** as the README explains: a quorum can make the receiver do anything, and the guardian can cancel anything.
- **CodeQL** doesn't read Solidity, so there's no CodeQL workflow.

## Running the analysis

```bash
forge test                          # unit, fuzz and invariant tests
bash scripts/coverage.sh            # coverage, failing below 95% of either contract's lines
bash scripts/properties.sh          # hevm, Echidna and Medusa, on Linux or in WSL
bash scripts/properties.sh mutants  # the thirteen planted bugs
bash scripts/security.sh            # Slither, Wake, forge lint, OSV-Scanner and gitleaks
```

Each writes its output to [docs/security/](security/), without this machine's paths. CI runs all of it but the planted bugs on every change.
