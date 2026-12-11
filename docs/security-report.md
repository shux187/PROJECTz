# Security analysis: FairRaffle

The security analysis of the `FairRaffle` contract for its first release, `p114-v1.0.0`, made from 2026-11-29 to 2026-12-11 with the tools below. It records what they reported and what was done about each finding, and what an independent review found. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

Every tool comes from the [portfolio's plan](https://github.com/shux187/projects/blob/main/docs/04-web3-plan.md#security-testing), which allows only maintained tools, and each one's version is pinned in CI. The contract has no dependencies. The tests and the demo use forge-std v1.17.0, a git submodule.

## What's at risk

The pot, and the fairness of the draw. Players pay into a round trusting that each ticket has the same chance, and that the winner will be paid. So the threats are:

- **A winner someone chooses:** an answer from anyone but the coordinator, a second request to choose between two words, an entry made once the word could be known, or a mapping from words to tickets that favours some tickets over others.
- **The wrong winner:** a word's ticket credited to anyone but its holder, at the edges of a purchase's run of tickets.
- **Money stuck:** a winner who can't take the native token blocking the next draw or anyone else's payment, a draw VRF never answers or a round the coordinator won't draw holding the pot for good, or an answer that runs out of gas or reverts, so VRF can't deliver it.
- **Money paid twice, or lost:** a prize or a refund paid twice, a refund from a round that wasn't cancelled, or books that don't balance.
- **A draw too early, or a cancellation too soon.**
- **Settings that break the raffle:** an answer given too little gas to finish, a request the coordinator refuses, or a timeout too short for VRF to answer in.
- **Rounds shut to others:** one player taking every place in a round.

## Summary

| Tool | What it does | Result |
|---|---|---|
| Foundry 1.8.6: unit and fuzz tests | Each rule of a round, the request VRF v2.5 expects, the winner at both ends of every purchase, hostile winners, answers the round doesn't wait for, rounds the coordinator refuses to draw, the settings' bounds, the gas of an answer with the most purchases and the raffle's storage cold, and the mapping over every word and number of tickets | All 22 pass, with each fuzz test run 5,000 times in CI |
| Foundry 1.8.6: invariant tests | A handler that buys, draws, answers, answers late, cancels drawing rounds and rounds nobody has drawn, withdraws and refunds at random, and keeps its own books | All three hold, over 512 runs of 150 calls each, 76,800 calls in all, none of them reverting |
| Foundry 1.8.6: statistical tests | Pearson's chi-squared test of ten thousand words over six numbers of tickets, with three seeds each, and of a thousand whole rounds | All three pass: 18 sets of ten thousand words and a thousand whole rounds are uniform, and the biased mapping is rejected |
| hevm 0.58.0, with Bitwuzla 0.9.1 | Proves five properties on the compiled bytecode, for every input | All five proved, in 7 seconds. A sixth couldn't be, as finding H-1 explains |
| Echidna 2.4.0 | Fuzzes whole lifetimes of rounds, checking after every move that it was taken or refused exactly when it should be, and that the books balance, and the mapping at the biased tail's edges | 100,000 calls, and no assertion broken, with Slither's analysis of the harness |
| Medusa 1.5.1 | Fuzzes the same harness again, with its own strategies | 313,679 calls, and no assertion broken |
| Slither 0.11.6 | Static analysis, with every detector, of the raffle | 18 findings, each reviewed below. None called for a change, once a 19th was fixed (S-8) |
| Wake 4.22.2 | Static analysis, with every detector, of `src/` | One finding, in the test coordinator |
| forge lint 1.8.6 | Foundry's own linter, with every lint, on `src/` | Seven warnings, of the same kinds as Slither's and Wake's, and four notes |
| OSV-Scanner 2.7.1 | Known vulnerabilities in forge-std, at the commit it's pinned to | None, once it could see the commit (D-1) |
| gitleaks 8.30.1 | Secrets in the files, and in every commit on the branch | None, in all 16 commits up to the one the outputs come from, and in the files, after one public value was allowed (G-1) |

Coverage of the raffle, with every test, is 100%: all 122 of its lines, 150 statements, 38 branches and 13 functions, in [coverage.txt](security/coverage.txt). CI fails below 95% of its lines.

The tools' outputs are in [docs/security/](security/). They come from CI run [48759912361](https://github.com/shux187/projects/actions/runs/48759912361) on commit 1797992, which passed every job, except [mutants.txt](security/mutants.txt). The planted bugs aren't in CI: they were run from a fresh clone of the same commit, in Ubuntu under WSL, with the versions CI pins. The demo's run on the fork, in [demo.txt](demo.txt), was made in Ubuntu from the same contract and script.

## Findings and what was done

| ID | Source | Finding | What was done |
|---|---|---|---|
| S-1 | Slither (High), forge lint | `_pay` sends the native token to an address the caller chooses (`arbitrary-send-eth`) | **Intended.** It pays only what the caller is owed, their own prizes or their own refund, which is set to zero first, to the address they name, so a winner that can't take the native token can name another. Nobody can move anyone else's money |
| S-2 | Slither (High) | `entries` is never initialized (`uninitialized-state`) | **A false positive.** `enter()` writes it, through a storage reference, `list.push(...)`, which Slither doesn't follow. The unit tests read back every purchase |
| S-3 | Slither (Low), forge lint | `draw()` stores `pendingRequest` and emits `DrawRequested` after its call to the coordinator (`reentrancy-benign`, `reentrancy-events`) | **Intended.** Both need the request's ID, which the call returns. The round is drawing, and `requestedAt` set, before the call, so a coordinator that called back during it could change nothing: an entry and a second draw are refused, a cancellation isn't due, and an answer is ignored, as a unit test shows. The coordinator is fixed when the raffle is deployed, and Chainlink's doesn't call back during a request |
| S-4 | Slither (Low), forge lint | `enter()`, `draw()` and `cancel()` compare times with `block.timestamp` (`timestamp`, `block-timestamp`) | **Accepted.** Rounds and the timeout last hours or days, and a validator can shift a block's time by seconds. The README says so |
| S-5 | Slither (Informational), forge lint | `_pay` makes a low-level call (`low-level-calls`) | **Intended.** It forwards all the gas, so a contract wallet can take a prize, and its result is checked: a payment that fails reverts with `TransferFailed` |
| S-6 | Slither (Informational) | Nine immutables are named in capitals, not mixedCase (`naming-convention`) | **Kept.** forge lint asks for immutables in capitals, as for constants (`screaming-snake-case-immutable`), and the two tools can't both be satisfied |
| S-7 | Slither (Informational), forge lint (note) | The constructor's cyclomatic complexity is 12, above the tools' limit of 11 (`cyclomatic-complexity`) | **Accepted.** It's eleven checks of the settings, one after another, each refusing with its own message, as the independent review asked for (R-3). A unit test refuses each setting just past its bound, and takes each bound itself |
| S-8 | Slither (Informational) | A refusal's message, "the answer needs at least 200000 gas", was taken for a number with too many digits (`too-many-digits`). It came with the settings' bounds, before they were committed | **Fixed.** The messages write their numbers with commas: 200,000 gas and 10,000 purchases |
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

An agent with no part in writing the raffle reviewed it on commit 20624fc, reading every file. It ran the tests in Ubuntu, but not hevm, Echidna or Medusa, whose results it took from the outputs here. It found no defect in the order of a round's states at their edges, `pickWinner`'s arithmetic and loop, the binary search at every purchase's edges, the books and `_pay`, the VRF v2.5 request and its extra arguments, an answer during the request or after a cancellation, or the native token forced in, and the numbers in these documents matched the outputs. Its verdict was **changes requested**, for R-1 above all:

| ID | Severity | Finding | What was done |
|---|---|---|---|
| R-1 | High | A round could be stuck open for good. If the coordinator refused the draw's request, `draw()` reverted, and the round stayed open past its end: entries were refused, `cancel()` worked only on a drawing round, and refunds only for a cancelled one. Chainlink's coordinator refuses a request from a raffle that isn't its subscription's consumer, for a subscription that's gone, and for more confirmations or gas than it allows, and the subscription's owner can bring the first two about whenever no draw is waiting for VRF. The README said such a round would be cancelled | **Fixed.** `cancel()` also ends an open round with tickets, once `FULFIL_TIMEOUT` has passed since it ended. No word was asked for, so nobody knows who would have won. A unit test has a coordinator refuse the request with Chainlink's own error, `InvalidConsumer`: the round stays open, a cancellation a second early is refused, and at the timeout the round is cancelled and refunded. Another shows a round with nobody in it has nothing to cancel. In the demo, on the fork, Chainlink's coordinator refuses a raffle that isn't its consumer, and the round is cancelled a day after it ended. The invariant handler and the fuzz harness cancel such rounds too, and the README says what happens without a consumer, a subscription or LINK |
| R-2 | Medium | Anyone can take every place in a round, as each purchase takes one of its `MAX_ENTRIES`. Holding every ticket, they win their own money back, so shutting others out costs only gas | **Documented.** Joining a player's purchases in a row into one, as the review suggested, doesn't stop it, as two addresses taking turns get round that, and a cap of any kind can be filled the same way. The cap keeps the answer's gas within what a test measures, so it stays. The README explains the weakness, and that a larger `MAX_ENTRIES` makes it dearer |
| R-3 | Medium | The constructor checked the settings only for zero, so it took ones that break the draw: an answer with too little gas to finish, more confirmations than the coordinator allows, a timeout of a second, and any number of purchases | **Fixed.** It refuses fewer than 3 confirmations or more than 200, the coordinator's maximum; an answer given less than 200,000 gas; a round longer than 30 days; a timeout under an hour or over 30 days; and more than 10,000 purchases. A unit test tries each setting just past its bound, and each bound itself. The coordinator's gas maximum is its own, and can change, so a limit above it is still taken: its draws are refused, which R-1's fix now ends in a cancellation |
| T-1 | Low | The test of the winner at each purchase's edges counted each player's wins. A bug moving every edge by one ticket leaves the counts the same, so the test couldn't fail on one, though this report said it checked the edges | **Fixed.** It checks, for each word, the winner and ticket the `Drawn` event names, and that the winner's prizes grew by the pot |
| T-2 | Low | The test of the answer's gas ran in the same transaction as the purchases, so the raffle's storage was warm, as it isn't when VRF answers | **Fixed.** A test of its own fills a round with 10,000 purchases in its set-up, then answers in a transaction of its own, with the raffle's storage made cold and the least gas a raffle can ask for, 200,000. The answer uses 134,510 gas, and the test fails at 150,000 |
| T-3 | Low | `scripts/mutants.sh` read forge's output with a pattern that stops at the first `]`, so it would miss a failing fuzz test, whose counterexample has brackets | **Fixed.** It reads each test's result whole, and takes the test's name from it. It was checked against forge's output for a failing unit test, fuzz test and invariant, alone and beside other invariants |
| T-4 | Info | Echidna missed the winner bug, and this report's reason for it was a guess. With up to two days between calls and rounds of one, most purchases came after their round had ended | **Changed.** Echidna and Medusa wait up to an hour between calls, and the harness moves time on itself when it draws or cancels. Echidna now catches the winner bug |
| T-5 | Info | The fuzz harness and hevm take any revert as a refusal. No planted bug touched `_pay`, `owed`, the refusal of the zero address or `enter`'s `NotOpen`. The harness's reckoning of a refund could underflow, which Medusa wasn't set to count as a failure. Echidna ran without Slither | **Changed.** The harness reckons a refund from what it recorded for that player and round. Medusa now fails a call that underflows or overflows, and CI installs Slither, which Echidna uses. A new planted bug leaves a payment in what the raffle owes (`books`). Without `enter`'s `NotOpen`, an entry while drawing would still be refused, by `RoundOver`, as a round draws only once it has ended, so only the error would change, which a unit test checks. The fuzzers never pay the zero address, so a bug there is left to its unit test. Each refusal's error, with its values, is checked by the unit tests |
| T-6 | Info | The statistical tests can't see a modulo bias, which is one word in 2\*\*256, so the README's claim of no bias rests on the other tests | **Documented.** The README says the unit tests, the fuzz tests and hevm check the mapping, and what the statistical tests can't show |

It also noted three things about fairness and VRF, all now in the README's security considerations: once the timeout has passed, a player who sees VRF's late answer waiting to be mined, and would lose, can cancel the round first, which the timeout's floor of an hour makes rarer; VRF may still answer a cancelled round's request, and bill the subscription; and the raffle's lack of an owner left out the subscription's owner, who can stop the draws, but can't take the pot or choose a winner. It found the planted-bug script's account of hevm, and its time limits, correct.

## How the draw is checked

- **Only the coordinator answers, and only the answer the round waits for counts.** An answer from anyone else reverts. Answers from the coordinator for another request, with no words, a second time, for a draw already cancelled, or while the draw's own request is being made, are ignored, and change nothing. An answer with more words than asked for uses the first.
- **Nothing moves once the word could be known.** While a round draws, an entry and a second draw are both refused, and a draw before the round has ended is refused too.
- **The right winner at the edges.** In a round of four purchases, each word from 0 to 6 picks its own ticket, and the `Drawn` event names that ticket's holder, whose prizes grow by the whole pot, at the first and last ticket of every purchase.
- **The request is the one VRF v2.5 expects:** the gas lane, the subscription, three confirmations, the callback's gas, one word, and extra arguments tagged `VRF ExtraArgsV1` that pay in LINK. On a fork of Sepolia, Chainlink's own coordinator takes the request and commits to answering it, and refuses the same request with another tag, in the demo.
- **The answer fits its gas.** With the most purchases a raffle can take, 10,000, and its storage cold, as VRF's answer finds it, an answer given the least gas a raffle can ask for, 200,000, uses 134,510, with a word in the biased tail, which is hashed again. With 100 purchases, the test coordinator gives the answer only the 300,000 gas the raffle asked for, and it's enough.
- **A hostile winner blocks nobody.** A contract that refuses the native token wins a round. Nothing is pushed to it, so the next round starts at once, and other winners withdraw. Its prize stays owed to it until it names another address to be paid at.
- **The timeout.** A cancellation a second before the timeout is refused, and at the timeout anyone can cancel, whether the round is drawing or was never drawn, as when the coordinator refuses its request. A round with nobody in it has nothing to cancel. Each player is refunded once, and the answer that comes late is ignored.
- **No modulo bias.** With 17 tickets, `2**256 - 1` is the one word in the biased tail. It's hashed again, and picks the hash's ticket, while the word below it keeps its own. A fuzz test checks, for any word and number of tickets, that a word below the tail picks its own residue, and Echidna and Medusa check both edges of the tail, for any number of tickets. A bias of one word in 2\*\*256 is far beyond the statistical tests, so these checks are what show there's none.
- **Refusals.** Wrong payments, no tickets, a number of tickets whose cost overflows, too many purchases, a payment to the zero address, a coordinator with no code, and each setting just past its bound, are each refused, and each bound itself is taken.
- **Invariants.** A handler buys tickets, draws, answers, answers late, cancels drawing rounds and rounds nobody has drawn, withdraws and refunds at random, and keeps its own books. After every call, the raffle holds exactly what it owes, which is the pot, the prizes not withdrawn and the refunds not taken. Each prize is the whole pot of the round whose word picked its holder's ticket, and a drawing round waits for exactly one request, the coordinator's latest.
- **Statistics.** Pearson's chi-squared test, at a significance of 0.001, finds ten thousand words uniform over 2, 3, 4, 7, 10 and 100 tickets, with three seeds each, and a thousand whole rounds through the raffle uniform over four players, who take turns to buy first. The test can fail: it rejects a mapping that moves one word in fifty from one ticket to another. The words come from fixed seeds, so every run gives the same result.

## The compiled bytecode

`test/symbolic/RaffleSymbolic.sol` deploys the raffle beside the test coordinator, sells a round of eight tickets in four purchases, and starts its draw, so each property starts from a raffle waiting for VRF's answer. hevm 0.58.0 proves each of these for every input, on the bytecode solc 0.8.34 builds, in [hevm.txt](security/hevm.txt):

- `check_theWordsTicketHolderWinsThePot`: for any word, the answer doesn't revert, the holder of the ticket the word picks is credited the whole pot, nobody else is credited anything, and the next round starts, with the books still balanced. Eight divides 2\*\*256, so every word is its own ticket here.
- `check_onlyTheCoordinatorCanAnswer`: an answer from any address but the coordinator's reverts, and changes nothing.
- `check_anAnswerTheRaffleDoesntWaitForIsIgnored`: the coordinator's answer to any other request, or with no words, doesn't revert, and changes nothing.
- `check_noEntryAndNoSecondRequestWhileDrawing`: at any time, with any number of tickets and any payment under 100 ether, an entry and a second draw are both refused, and the coordinator has had only the one request.
- `check_aWordInTheTailIsHashedAgain`: for any number of tickets and any word in the biased tail, the word is never kept: it's hashed again, and a hash below the tail picks the hash's residue.

It took 7 seconds, with two Bitwuzla solvers. Finding H-1 explains why the sixth property, that a word below the tail keeps its residue, isn't among them.

A check that can't fail proves nothing, so eight bugs are planted in turn, each in a copy of the raffle, and the tests, hevm, Echidna and Medusa are run against each, as [mutants.txt](security/mutants.txt) records:

| Bug | What it does | forge test | hevm | Echidna | Medusa |
|---|---|---|---|---|---|
| `forged` | Anyone, not only the coordinator, can answer a request | Caught, by `test_only_the_coordinator_can_fulfil_a_request` | Caught, by `check_onlyTheCoordinatorCanAnswer` | Caught, by `forgedAnswer` | Caught, by `forgedAnswer` |
| `second` | The draw can ask VRF again while it waits for an answer | Caught, by `test_no_entry_is_taken_while_drawing` | Caught, by `check_noEntryAndNoSecondRequestWhileDrawing` | Caught, by `draw` | Caught, by `draw` |
| `winner` | The ticket at the end of each purchase goes to that purchase rather than the next | Caught, by `test_the_winner_is_the_holder_of_the_ticket_the_word_picks`, the invariant `invariant_each_prize_goes_to_the_ticket_the_word_picked`, and two more tests | Caught, by `check_theWordsTicketHolderWinsThePot` | Caught, by `answer` | Caught, by `answer` |
| `refund` | A refund leaves what was paid owed, so it can be taken again | Caught, by `test_an_unanswered_draw_is_cancelled_after_the_timeout_and_refunded` | Missed | Caught, by `refund` | Caught, by `refund` |
| `timeout` | A draw can be cancelled as soon as it has been requested | Caught, by `test_an_unanswered_draw_is_cancelled_after_the_timeout_and_refunded` | Missed | Caught, by `cancel` | Caught, by `cancel` |
| `undrawn` | A round nobody has drawn can be cancelled as soon as it ends, before anyone has had the timeout to draw it | Caught, by `test_an_undrawn_round_is_cancelled_only_with_tickets_and_after_the_timeout` and `test_a_round_the_coordinator_refuses_to_draw_is_cancelled_after_the_timeout` | Missed | Caught, by `cancel` | Caught, by `cancel` |
| `books` | A payment leaves what it paid in what the raffle owes | Caught, by the invariant `invariant_tickets_and_prizes_always_balance`, and five unit tests | Missed | Caught, by `refund` and `withdraw` | Caught, by `refund` and `withdraw` |
| `tail` | The biased tail is reckoned as `(2**256 - 1) % tickets` words, not `2**256 % tickets`: one too few, so its first word is kept, or, when the number of tickets divides `2**256`, a tail where there should be none | Caught, by `test_the_mapping_has_no_modulo_bias` and both fuzz tests of the mapping | Caught, by `check_aWordInTheTailIsHashedAgain` | Caught, by `tailEdges` | Caught, by `tailEdges` |

Every bug is caught by the tests, by Echidna and by Medusa. hevm misses the refund, timeout, undrawn and books bugs because none of its properties is about them: each starts from a draw in progress, and checks the answer, the mapping, entries or requests, while refunds, cancellations and the books are left to the unit tests, the invariants and the fuzzers. On the tail bug, two of hevm's other properties were inconclusive, and neither counts as a catch: `check_theWordsTicketHolderWinsThePot` was stopped at its 300 seconds, as finding H-3 explains, and `check_anAnswerTheRaffleDoesntWaitForIsIgnored` gave only a counterexample that didn't replay. The fuzzers caught the tail bug only once the harness checked the tail's edges (F-1). In the run before the independent review's changes, Echidna missed the winner bug, and the script named only two tests that caught it, and one that caught the tail bug, as it didn't read a failing fuzz test or invariant (T-3), and the test of each purchase's edges only counted wins (T-1).

The run took 24 minutes, from a fresh clone of commit 1797992, in Ubuntu 26.04 under WSL. Of the earlier runs, the first got no result from hevm (H-2), the second stopped at its two-hour limit (H-3), and the third, on commit 59a28fb, came before the independent review's changes.

## Fuzzing

Echidna and Medusa run the harness in `test/fuzz/RaffleProperties.sol`, in assertion mode: a call fails only if one of its assertions does. Each of its functions but one makes one move, and checks that the move was taken or refused exactly when it should be:

- a purchase, taken only while the round is open, before it ends, and with room;
- a draw, refused before the round ends and while drawing, so randomness is never asked for twice, and otherwise asking VRF for one word, or starting an empty round again;
- VRF's answer, which credits the holder of the ticket the word picks with the whole pot and starts the next round;
- a late answer to an earlier request, ignored without reverting, and a forged one, from anyone but the coordinator, always refused;
- a cancellation, refused for a round with nobody in it, and until the timeout has passed since the draw's request, or since the round ended if nobody has drawn it, and then refunding the round;
- a withdrawal and a refund, each paid once.

After every move, it checks that the raffle holds exactly what it owes, which is the pot, the prizes not withdrawn and the refunds not taken, each as the harness reckons it on its own, that a drawing round waits for a request, and that the coordinator has had exactly as many requests as the draws that asked. Its three players are contracts, and one refuses the native token, as some wallets do, so every run has a winner whose prize can't be pushed to it. Time moves forward by up to an hour between calls, so most purchases find their round open, and the harness moves it on itself when it draws or cancels, so rounds end, draws time out and new rounds start. Medusa also fails a call that underflows or overflows, so a slip in the harness's own reckoning can't hide behind a revert.

One more function makes no move. It checks the mapping from words to tickets at both edges of the biased tail, for any number of tickets: the last word below the tail keeps its residue, the tail's first and last words pick what their hashes pick, and with no tail even the largest word keeps its residue. A random word almost never lands at a tail's edge, so the harness builds these words from the number of tickets. It was added after the fuzzers missed a planted bug there, as finding F-1 records.

| Tool | Calls | Result |
|---|---|---|
| Echidna 2.4.0 | 100,000, in sequences of up to 50 | No assertion broken, with 11,869 instructions reached |
| Medusa 1.5.1 | 313,679, with 4 workers | No assertion broken |

Echidna, which now has Slither's analysis of the harness, warns that three of its assertions were never reached. Each is an `assert(false)` that only a bug can reach: a draw taken that should have been refused, a draw refused that should have been taken, and a ticket with no holder. The outputs are in [echidna.txt](security/echidna.txt) and [medusa.txt](security/medusa.txt).

## What isn't covered

- **No deployment.** The raffle has run against Chainlink's coordinator only on a fork of Sepolia, in the demo, where the coordinator takes its request. Only Chainlink's node can prove a word for the gas lane, so the answer on the fork is given from the coordinator's address, and a real answer, with its proof checked, hasn't been seen.
- **Chainlink is trusted.** The coordinator, and the proof it checks, are Chainlink's, and outside this analysis.
- **Rounds anyone can fill.** Taking every place in a round costs only gas (R-2). The README explains it; nothing prevents it.
- **CodeQL** doesn't read Solidity, so there's no CodeQL workflow.

## Running the analysis

```bash
forge test                          # unit, fuzz, invariant and statistical tests
bash scripts/coverage.sh            # coverage, failing below 95% of the raffle's lines
bash scripts/properties.sh          # hevm, Echidna and Medusa, on Linux or in WSL
bash scripts/properties.sh mutants  # the eight planted bugs
bash scripts/security.sh            # Slither, Wake, forge lint, OSV-Scanner and gitleaks
```

Each writes its output to [docs/security/](security/), without this machine's paths. CI runs all of it but the planted bugs on every change.
