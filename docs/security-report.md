# Security analysis: FairRaffle

The security analysis of the `FairRaffle` contract for its first release, `p114-v1.0.0`, made from 2026-11-29 to 2026-12-05 with the tools below. It records what they reported and what was done about each finding, and what an independent review found. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

Every tool comes from the [portfolio's plan](https://github.com/shux187/projects/blob/main/docs/04-web3-plan.md#security-testing), which allows only maintained tools, and each one's version is pinned in CI. The contract has no dependencies. The tests and the demo use forge-std v1.17.0, a git submodule.

## What's at risk

The pot, and the fairness of the draw. Players pay into a round trusting that each ticket has the same chance, and that the winner will be paid. So the threats are:

- **A winner someone chooses:** an answer from anyone but the coordinator, a second request to choose between two words, an entry made once the word could be known, or a mapping from words to tickets that favours some tickets over others.
- **The wrong winner:** a word's ticket credited to anyone but its holder, at the edges of a purchase's run of tickets.
- **Money stuck:** a winner who can't take the native token blocking the next draw or anyone else's payment, a draw VRF never answers holding the pot for good, or an answer that runs out of gas or reverts, so VRF can't deliver it.
- **Money paid twice, or lost:** a prize or a refund paid twice, a refund from a round that wasn't cancelled, or books that don't balance.
- **A draw too early, or a cancellation too soon.**

## Summary

| Tool | What it does | Result |
|---|---|---|
| Foundry 1.8.6: unit and fuzz tests | Each rule of a round, the request VRF v2.5 expects, the winner at both ends of every purchase, hostile winners, answers the round doesn't wait for, the gas of an answer with the most entries, and the mapping over every word and number of tickets | All 19 pass, with each fuzz test run 5,000 times in CI |
| Foundry 1.8.6: invariant tests | A handler that buys, draws, answers, answers late, cancels, withdraws and refunds at random, and keeps its own books | All three hold, over 512 runs of 150 calls each, 76,800 calls in all, none of them reverting |
| Foundry 1.8.6: statistical tests | Pearson's chi-squared test of ten thousand words over six numbers of tickets, with three seeds each, and of a thousand whole rounds | All three pass: 18 sets of ten thousand words and a thousand whole rounds are uniform, and the biased mapping is rejected |
| hevm 0.58.0, with Bitwuzla 0.9.1 | Proves five properties on the compiled bytecode, for every input | All five proved, in 6 seconds. A sixth couldn't be, as finding H-1 explains |
| Echidna 2.4.0 | Fuzzes whole lifetimes of rounds, checking after every move that it was taken or refused exactly when it should be, and that the books balance, and the mapping at the biased tail's edges | 100,000 calls, and no assertion broken |
| Medusa 1.5.1 | Fuzzes the same harness again, with its own strategies | 301,023 calls, and no assertion broken |
| Slither 0.11.6 | Static analysis, with every detector, of the raffle | 17 findings, each reviewed below. None called for a change |
| Wake 4.22.2 | Static analysis, with every detector, of `src/` | One finding, in the test coordinator |
| forge lint 1.8.6 | Foundry's own linter, with every lint, on `src/` | Seven warnings, of the same kinds as Slither's and Wake's, and three notes |
| OSV-Scanner 2.7.1 | Known vulnerabilities in forge-std, at the commit it's pinned to | None, once it could see the commit (D-1) |
| gitleaks 8.30.1 | Secrets in the files, and in every commit on the branch | None, in all 14 commits up to the one the outputs come from, and in the files, after one public value was allowed (G-1) |

Coverage of the raffle, with every test, is 100%: all 115 of its lines, 140 statements, 32 branches and 13 functions, in [coverage.txt](security/coverage.txt). CI fails below 95% of its lines.

The tools' outputs are in [docs/security/](security/). They come from CI run [47514289371](https://github.com/shux187/projects/actions/runs/47514289371) on commit 59a28fb, which passed every job, except [mutants.txt](security/mutants.txt). The planted bugs aren't in CI: they were run from a fresh clone of the same commit, in Ubuntu under WSL, with the versions CI pins. The demo's run on the fork, in [demo.txt](demo.txt), was made in Ubuntu from the same contract and script.

## Findings and what was done

| ID | Source | Finding | What was done |
|---|---|---|---|
| S-1 | Slither (High), forge lint | `_pay` sends the native token to an address the caller chooses (`arbitrary-send-eth`) | **Intended.** It pays only what the caller is owed, their own prizes or their own refund, which is set to zero first, to the address they name, so a winner that can't take the native token can name another. Nobody can move anyone else's money |
| S-2 | Slither (High) | `entries` is never initialized (`uninitialized-state`) | **A false positive.** `enter()` writes it, through a storage reference, `list.push(...)`, which Slither doesn't follow. The unit tests read back every purchase |
| S-3 | Slither (Low), forge lint | `draw()` stores `pendingRequest` and emits `DrawRequested` after its call to the coordinator (`reentrancy-benign`, `reentrancy-events`) | **Intended.** Both need the request's ID, which the call returns. The round is drawing, and `requestedAt` set, before the call, so a coordinator that called back during it could change nothing: an entry and a second draw are refused, a cancellation isn't due, and an answer is ignored, as a unit test shows. The coordinator is fixed when the raffle is deployed, and Chainlink's doesn't call back during a request |
| S-4 | Slither (Low), forge lint | `enter()`, `draw()` and `cancel()` compare times with `block.timestamp` (`timestamp`, `block-timestamp`) | **Accepted.** Rounds and the timeout last hours or days, and a validator can shift a block's time by seconds. The README says so |
| S-5 | Slither (Informational), forge lint | `_pay` makes a low-level call (`low-level-calls`) | **Intended.** It forwards all the gas, so a contract wallet can take a prize, and its result is checked: a payment that fails reverts with `TransferFailed` |
| S-6 | Slither (Informational) | Nine immutables are named in capitals, not mixedCase (`naming-convention`) | **Kept.** forge lint asks for immutables in capitals, as for constants (`screaming-snake-case-immutable`), and the two tools can't both be satisfied |
| W-1 | Wake (low confidence), forge lint | The test coordinator emits `RandomWordsFulfilled` after it calls the consumer (`reentrancy`, `reentrancy-events`) | **Accepted, in a test contract.** `MockCoordinator` only serves the tests and the demo, and nothing it does after the call depends on what the consumer did |
| L-1 | forge lint | The test coordinator calls the consumer with a low-level call, which has a gas limit and copies back whatever the consumer answers (`low-level-calls`, `return-bomb`) | **Accepted, in a test contract.** The low-level call lets it record a consumer that reverts, as a coordinator must, rather than revert itself. Its consumer is the raffle, whose `rawFulfillRandomWords` answers nothing |
| L-2 | forge lint (note) | `holderOf` is an internal function used only once (`internal-function-used-once`) | **Kept.** The binary search reads more clearly as a function of its own, with its own documentation |
| G-1 | gitleaks | The demo's `SEPOLIA_KEY_HASH` was taken for an API key (`generic-api-key`) | **A false positive.** It's the gas lane of Chainlink's coordinator on Sepolia, the hash of a public key, which Chainlink publishes. `.gitleaks.toml` allows that one value, and a test showed a real secret on the next line is still caught |
| D-1 | OSV-Scanner | It found nothing to scan, and failed. The project has no lockfile, and forge-std is a git submodule, whose commit OSV-Scanner reads from git's own records only when asked to | **Fixed.** `scripts/security.sh` runs it with `--include-git-root`. It looks up forge-std's commit, and this project's own, which OSV knows nothing of |
| H-1 | hevm | hevm couldn't prove that a word below the biased tail keeps its residue. On paths where such a word can't enter `pickWinner`'s rehashing loop, hevm followed the loop anyway, until its limit of 64 iterations, and gave up on the property without a counterexample. Four attempts failed: with the number of tickets free; split into tickets with a tail and without, which ran for over 18 minutes in CI until the run was cancelled; with 3, 100 and 2\*\*255 + 1 tickets, and its solver asked on a loop's first visit too, which hit the limit again; and with the word built as a seed modulo the tail's start, after which the CI job failed at 49 minutes without saving its logs or outputs | **Left to the tests.** The property was dropped, and nothing claims it's proved. Fuzz tests check it for random words and numbers of tickets, and for every power of two, which leaves no tail. A unit test checks the word just below the tail with 17 tickets. hevm still proves that a word in the tail is hashed again for any number of tickets, and that every word picks its holder's ticket with 8. `scripts/properties.sh` now stops hevm after 20 minutes, so a property it can't finish fails fast |
| H-2 | Planted bugs | The first run of the planted bugs got no result from hevm, for any bug. hevm reads every artifact in `out/`, and refuses one with no AST, and `scripts/mutants.sh` runs `forge test` first, which leaves such artifacts there. Anyone running the README's commands in order would have hit it too. CI didn't, as its hevm job starts from a clean checkout | **Fixed.** `scripts/symbolic.sh` runs `forge clean` before its build, and the planted bugs were run again, from a fresh clone of the fixed commit |
| H-3 | Planted bugs | The second run stopped at its two-hour limit, on the tail bug. hevm can't finish `check_theWordsTicketHolderWinsThePot` on it: with eight tickets, the bug makes a tail of seven words, which sends the answer through the rehashing loop on symbolic hashes. Its 40-minute limit didn't stop it, as Ubuntu 26.04's `timeout`, from uutils coreutils 0.10.0, signals only its own child, the shell that started hevm, and the run waited on hevm's output. And the script would have called a property inconclusive when an unreproducible counterexample came before a validated one, as hevm's tail property did on this bug, run on its own | **Fixed.** `scripts/mutants.sh` stops each check itself, with everything it started, and runs each hevm property on its own, for up to 300 seconds, so one hevm can't finish doesn't hide what the others find. A validated counterexample counts whatever comes before it. `scripts/symbolic.sh` execs hevm, so a timeout around it stops hevm itself. The planted bugs were run a third time, from a fresh clone of the fixed commit |
| F-1 | Planted bugs | Echidna and Medusa missed the tail bug, which keeps the biased tail's first word. The harness took each winner from `pickWinner` itself, and a random word almost never lands at a tail's edge | **Fixed.** The harness checks the mapping at both edges of the tail, with words it builds from the number of tickets |

Every finding was fixed or explained, and the tests were run again afterwards. All pass.

## The independent review

This section records what the independent review finds, once it's made.

## How the draw is checked

- **Only the coordinator answers, and only the answer the round waits for counts.** An answer from anyone else reverts. Answers from the coordinator for another request, with no words, a second time, for a draw already cancelled, or while the draw's own request is being made, are ignored, and change nothing. An answer with more words than asked for uses the first.
- **Nothing moves once the word could be known.** While a round draws, an entry and a second draw are both refused, and a draw before the round has ended is refused too.
- **The right winner at the edges.** For every purchase in a round, words picking its first ticket and its last credit its buyer with the whole pot, and nobody else with anything.
- **The request is the one VRF v2.5 expects:** the gas lane, the subscription, three confirmations, the callback's gas, one word, and extra arguments tagged `VRF ExtraArgsV1` that pay in LINK. On a fork of Sepolia, Chainlink's own coordinator takes the request and commits to answering it, and refuses the same request with another tag, in the demo.
- **The answer fits its gas.** With the most purchases a round takes, 100, the coordinator gives the answer only the 300,000 gas the raffle asked for, and it's enough.
- **A hostile winner blocks nobody.** A contract that refuses the native token wins a round. Nothing is pushed to it, so the next round starts at once, and other winners withdraw. Its prize stays owed to it until it names another address to be paid at.
- **The timeout.** A cancellation a second before the timeout is refused, and at the timeout anyone can cancel. Each player is refunded once, and the answer that comes late is ignored.
- **No modulo bias.** With 17 tickets, `2**256 - 1` is the one word in the biased tail. It's hashed again, and picks the hash's ticket, while the word below it keeps its own. A fuzz test checks, for any word and number of tickets, that a word below the tail picks its own residue, and Echidna and Medusa check both edges of the tail, for any number of tickets.
- **Refusals.** Wrong payments, no tickets, a number of tickets whose cost overflows, too many purchases, a payment to the zero address, and a coordinator with no code, fewer than three confirmations or a zero setting, are each refused.
- **Invariants.** A handler buys tickets, draws, answers, answers late, cancels, withdraws and refunds at random, and keeps its own books. After every call, the raffle holds exactly what it owes, which is the pot, the prizes not withdrawn and the refunds not taken. Each prize is the whole pot of the round whose word picked its holder's ticket, and a drawing round waits for exactly one request, the coordinator's latest.
- **Statistics.** Pearson's chi-squared test, at a significance of 0.001, finds ten thousand words uniform over 2, 3, 4, 7, 10 and 100 tickets, with three seeds each, and a thousand whole rounds through the raffle uniform over four players, who take turns to buy first. The test can fail: it rejects a mapping that moves one word in fifty from one ticket to another. The words come from fixed seeds, so every run gives the same result.

## The compiled bytecode

`test/symbolic/RaffleSymbolic.sol` deploys the raffle beside the test coordinator, sells a round of eight tickets in four purchases, and starts its draw, so each property starts from a raffle waiting for VRF's answer. hevm 0.58.0 proves each of these for every input, on the bytecode solc 0.8.34 builds, in [hevm.txt](security/hevm.txt):

- `check_theWordsTicketHolderWinsThePot`: for any word, the answer doesn't revert, the holder of the ticket the word picks is credited the whole pot, nobody else is credited anything, and the next round starts, with the books still balanced. Eight divides 2\*\*256, so every word is its own ticket here.
- `check_onlyTheCoordinatorCanAnswer`: an answer from any address but the coordinator's reverts, and changes nothing.
- `check_anAnswerTheRaffleDoesntWaitForIsIgnored`: the coordinator's answer to any other request, or with no words, doesn't revert, and changes nothing.
- `check_noEntryAndNoSecondRequestWhileDrawing`: at any time, with any number of tickets and any payment under 100 ether, an entry and a second draw are both refused, and the coordinator has had only the one request.
- `check_aWordInTheTailIsHashedAgain`: for any number of tickets and any word in the biased tail, the word is never kept: it's hashed again, and a hash below the tail picks the hash's residue.

It took 6 seconds, with two Bitwuzla solvers. Finding H-1 explains why the sixth property, that a word below the tail keeps its residue, isn't among them.

A check that can't fail proves nothing, so six bugs are planted in turn, each in a copy of the raffle, and the tests, hevm, Echidna and Medusa are run against each, as [mutants.txt](security/mutants.txt) records:

| Bug | What it does | forge test | hevm | Echidna | Medusa |
|---|---|---|---|---|---|
| `forged` | Anyone, not only the coordinator, can answer a request | Caught, by `test_only_the_coordinator_can_fulfil_a_request` | Caught, by `check_onlyTheCoordinatorCanAnswer` | Caught, by `forgedAnswer` | Caught, by `forgedAnswer` |
| `second` | The draw can ask VRF again while it waits for an answer | Caught, by `test_no_entry_is_taken_while_drawing` | Caught, by `check_noEntryAndNoSecondRequestWhileDrawing` | Caught, by `draw` | Caught, by `draw` |
| `winner` | The ticket at the end of each purchase goes to that purchase rather than the next | Caught, by `test_the_winner_can_always_withdraw` and `test_a_contract_that_refuses_ether_blocks_nobody_else` | Caught, by `check_theWordsTicketHolderWinsThePot` | Missed | Caught, by `answer` |
| `refund` | A refund leaves what was paid owed, so it can be taken again | Caught, by `test_an_unanswered_draw_is_cancelled_after_the_timeout_and_refunded` | Missed | Caught, by `refund` | Caught, by `refund` |
| `timeout` | A draw can be cancelled as soon as it has been requested | Caught, by `test_an_unanswered_draw_is_cancelled_after_the_timeout_and_refunded` | Missed | Caught, by `cancel` | Caught, by `cancel` |
| `tail` | The biased tail is one word too short, so its first word is kept | Caught, by `test_the_mapping_has_no_modulo_bias` | Caught, by `check_aWordInTheTailIsHashedAgain` | Caught, by `tailEdges` | Caught, by `tailEdges` |

Every bug is caught by the tests and by at least one of hevm, Echidna and Medusa. hevm misses the refund and timeout bugs because none of its properties is about them: each starts from a draw in progress, and checks the answer, the mapping, entries or requests, while refunds and cancellations are left to the unit tests and the fuzzers. Echidna misses the winner bug, which shows only when a word picks the first ticket of a purchase after the round's first. On the tail bug, two of hevm's other properties were inconclusive, and neither counts as a catch: `check_theWordsTicketHolderWinsThePot` was stopped at its 300 seconds, as finding H-3 explains, and `check_anAnswerTheRaffleDoesntWaitForIsIgnored` gave only a counterexample that didn't replay. The fuzzers caught the tail bug only once the harness checked the tail's edges (F-1).

The run took 26 minutes, from a fresh clone of commit 59a28fb, in Ubuntu 26.04 under WSL. It's the third: the first got no result from hevm (H-2), and the second stopped at its two-hour limit (H-3).

## Fuzzing

Echidna and Medusa run the harness in `test/fuzz/RaffleProperties.sol`, in assertion mode: a call fails only if one of its assertions does. Each of its functions but one makes one move, and checks that the move was taken or refused exactly when it should be:

- a purchase, taken only while the round is open, before it ends, and with room;
- a draw, refused before the round ends and while drawing, so randomness is never asked for twice, and otherwise asking VRF for one word, or starting an empty round again;
- VRF's answer, which credits the holder of the ticket the word picks with the whole pot and starts the next round;
- a late answer to an earlier request, ignored without reverting, and a forged one, from anyone but the coordinator, always refused;
- a cancellation, refused until the round has drawn for the whole timeout, and then refunding the round;
- a withdrawal and a refund, each paid once.

After every move, it checks that the raffle holds exactly what it owes, which is the pot, the prizes not withdrawn and the refunds not taken, each as the harness reckons it on its own, that a drawing round waits for a request, and that the coordinator has had exactly as many requests as the draws that asked. Its three players are contracts, and one refuses the native token, as some wallets do, so every run has a winner whose prize can't be pushed to it. Time moves forward by up to two days between calls, so rounds end, draws time out and new rounds start.

One more function makes no move. It checks the mapping from words to tickets at both edges of the biased tail, for any number of tickets: the last word below the tail keeps its residue, the tail's first and last words pick what their hashes pick, and with no tail even the largest word keeps its residue. A random word almost never lands at a tail's edge, so the harness builds these words from the number of tickets. It was added after the fuzzers missed a planted bug there, as finding F-1 records.

| Tool | Calls | Result |
|---|---|---|
| Echidna 2.4.0 | 100,000, in sequences of up to 50 | No assertion broken, with 11,540 instructions reached |
| Medusa 1.5.1 | 301,023, with 4 workers | No assertion broken |

The outputs are in [echidna.txt](security/echidna.txt) and [medusa.txt](security/medusa.txt).

## What isn't covered

- **No deployment.** The raffle has run against Chainlink's coordinator only on a fork of Sepolia, in the demo, where the coordinator takes its request. Only Chainlink's node can prove a word for the gas lane, so the answer on the fork is given from the coordinator's address, and a real answer, with its proof checked, hasn't been seen.
- **Chainlink is trusted.** The coordinator, and the proof it checks, are Chainlink's, and outside this analysis.
- **CodeQL** doesn't read Solidity, so there's no CodeQL workflow.

## Running the analysis

```bash
forge test                          # unit, fuzz, invariant and statistical tests
bash scripts/coverage.sh            # coverage, failing below 95% of the raffle's lines
bash scripts/properties.sh          # hevm, Echidna and Medusa, on Linux or in WSL
bash scripts/properties.sh mutants  # the six planted bugs
bash scripts/security.sh            # Slither, Wake, forge lint, OSV-Scanner and gitleaks
```

Each writes its output to [docs/security/](security/), without this machine's paths. CI runs all of it but the planted bugs on every change.
