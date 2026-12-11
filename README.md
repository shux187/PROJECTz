# Chainlink Provably Fair Raffle

> P114 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p114-chainlink-fair-raffle`

`FairRaffle` is a Solidity raffle whose winner comes from Chainlink VRF v2.5. Players buy tickets with the network's native token while a round is open. Once it ends, anyone can start the draw, which asks VRF for one random word, and nobody can enter until it's answered. The word picks a ticket with no modulo bias, and the whole pot is credited to the ticket's holder, who withdraws it. If a round isn't drawn within a timeout, because VRF doesn't answer or its coordinator refuses the request, anyone can cancel it, and its players take back what they paid. The raffle has no owner, and its settings are checked against bounds when it's deployed. Statistical tests show ten thousand draws are uniform, hevm proves its key properties on the compiled bytecode, Echidna and Medusa fuzz whole lifetimes of rounds, and the demo has Chainlink's own coordinator on a fork of Sepolia take one raffle's request and refuse another's.

[![CI](https://github.com/shux187/projects/actions/workflows/ci.yml/badge.svg?branch=p114-chainlink-fair-raffle)](https://github.com/shux187/projects/actions/workflows/ci.yml?query=branch%3Ap114-chainlink-fair-raffle)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Solidity 0.8.34](https://img.shields.io/badge/solidity-0.8.34-363636)](foundry.toml)
[![Foundry 1.8.6](https://img.shields.io/badge/foundry-1.8.6-orange)](foundry.toml)

## Features

- **Randomness from Chainlink VRF v2.5,** requested with the coordinator's own ABI: one word, on a gas lane, paid from a subscription in LINK, after the confirmations asked for.
- **No modulo bias.** Plain modulo would give each of the lowest `2**256 % tickets` tickets one word more than the rest, so a word in that top tail of values is hashed again until it isn't. Every ticket is then picked by the same number of words below the tail, and taking keccak256's hashes to be as random as VRF's words, each ticket has the same chance. A bias of one word in 2\*\*256 is far too small for a statistical test to see, so the unit tests, the fuzz tests and hevm check the mapping itself, at the tail's edges.
- **Chainlink's VRF security advice, followed:** no entry is taken once randomness has been requested, randomness is never asked for again, only the coordinator can answer, and the answer to the request a round waits for can't revert. An answer it doesn't wait for is ignored.
- **Prizes and refunds are withdrawn,** never pushed, to any address their owner names. A winner that can't take the native token blocks nobody, and the next round starts as soon as a round is drawn.
- **A timeout.** If VRF hasn't answered a draw within it, anyone can cancel the round, and its players take back what they paid. So can a round that ended with tickets but hasn't been drawn, once the timeout has passed since it ended, as when the coordinator refuses the draw's request. The draw is never retried, as a second request would let whoever could delay the first choose between two outcomes.
- **A draw that fits its gas.** A round takes at most `MAX_ENTRIES` purchases, never more than 10,000, and the winner is found by binary search over them. With 10,000 purchases and the raffle's storage cold, as VRF finds it, the answer uses 134,510 gas, and the raffle asks VRF for at least 200,000.
- **Books that balance.** The raffle owes exactly the pot, the prizes not withdrawn and the refunds not taken, and always holds at least that.
- **No owner.** Every setting is fixed when it's deployed, and refused outside its bounds. The VRF subscription that pays for the draws has an owner, who can stop them but can't take the pot, as [Security considerations](#security-considerations) explains.

## Architecture

```mermaid
flowchart LR
  players[Players] -->|enter, withdraw, refund| raffle[FairRaffle.sol]
  anyone[Anyone] -->|draw, cancel| raffle
  raffle -->|requestRandomWords| vrf[(Chainlink VRF v2.5 coordinator)]
  vrf -->|rawFulfillRandomWords| raffle
```

A round is **open** until `roundEnds`. Then `draw()` asks VRF for a word and the round is **drawing**. VRF's answer picks the winner and opens the next round. If VRF hasn't answered `FULFIL_TIMEOUT` seconds after the request, `cancel()` opens the next round instead, and the cancelled round's players can be refunded. A round that ended with tickets but can't be drawn, because the coordinator refuses the request, stays open, and can be cancelled the same way once `FULFIL_TIMEOUT` seconds have passed since it ended. A round that ends with nobody in it starts again without asking VRF.

| File | What it does |
|---|---|
| [`src/FairRaffle.sol`](src/FairRaffle.sol) | The raffle |
| [`src/IRandomness.sol`](src/IRandomness.sol) | What the raffle asks of VRF's coordinator: its v2.5 request, with the coordinator's ABI |
| [`src/MockCoordinator.sol`](src/MockCoordinator.sol) | A coordinator for tests, which answers when it's told to, with the word it's given |
| [`test/`](test) | Unit, fuzz, invariant and statistical tests, with Foundry |
| [`test/symbolic/RaffleSymbolic.sol`](test/symbolic/RaffleSymbolic.sol) | Properties hevm proves on the compiled bytecode |
| [`test/fuzz/RaffleProperties.sol`](test/fuzz/RaffleProperties.sol) | A harness Echidna and Medusa fuzz, which checks every move and keeps its own books |
| [`script/Demo.s.sol`](script/Demo.s.sol) | The demo below |

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Contract | Solidity, for the Prague EVM, with the optimizer at 200 runs | 0.8.34 |
| Build, tests, coverage, linting and the demo | Foundry's forge, with forge-std | 1.8.6, 1.17.0 |
| Randomness | Chainlink VRF v2.5 | |
| Symbolic execution | hevm with Bitwuzla | 0.58.0, 0.9.1 |
| Fuzzing | Echidna and Medusa, compiling the harness with solc through crytic-compile, with Slither's analysis of it for Echidna | 2.4.0, 1.5.1, 0.8.34, 0.4.2, 0.11.6 |
| Static analysis | Slither, Wake, forge lint | 0.11.6, 4.22.2, 1.8.6 |
| Dependencies and secrets | OSV-Scanner, gitleaks | 2.7.1, 8.30.1 |
| CI | GitHub Actions on Linux | |

## Prerequisites

- [Foundry](https://getfoundry.sh) 1.8.6, and git, for the forge-std submodule.
- For the property tools: hevm, Bitwuzla, Echidna, Medusa, solc 0.8.34 and crytic-compile; for the static analysis: Slither, Wake, OSV-Scanner and gitleaks, as in CI. They run on Linux, or in WSL.
- For the fork demo: a Sepolia RPC endpoint. The demo only reads from it.
- For a real network: a VRF v2.5 subscription on Sepolia, funded with test LINK from Chainlink's faucet. Use a test network, never Mainnet with real value.

## Installation

```bash
git clone -b p114-chainlink-fair-raffle --single-branch --recurse-submodules https://github.com/shux187/projects.git p114-chainlink-fair-raffle
cd p114-chainlink-fair-raffle
forge build
```

## Configuration

The raffle is configured once, when it's deployed, and has no owner to change it:

| Argument | What it is |
|---|---|
| `coordinator` | Chainlink's VRF v2.5 coordinator for the network, which must be a contract. On Sepolia, `0x9DdfaCa8183c41ad55329BdeeD9F6A8d53168B1B` |
| `keyHash` | The gas lane, which sets the most gas price VRF pays to answer. On Sepolia, `0x787d74caea10b2b357790d5b5247c2f63d1d91572a9846f780606e4d953677ae`, registered for up to 500 gwei |
| `subscriptionId` | The VRF subscription that pays for requests |
| `requestConfirmations` | How many blocks VRF waits before answering: from 3, the raffle's minimum and Sepolia's, to 200, the coordinator's maximum |
| `callbackGasLimit` | The gas VRF gives its answer: at least 200,000, which a test shows is enough for 10,000 purchases with the raffle's storage cold. The coordinator refuses a request for more than its own maximum, 2,500,000 on Sepolia |
| `ticketPrice` | What a ticket costs, in wei |
| `roundLength` | How long a round takes entries, in seconds: at most 30 days |
| `fulfilTimeout` | How long after a draw's request the round may be cancelled, and how long after it ends if nobody has drawn it, in seconds: from an hour to 30 days |
| `maxEntries` | The most purchases of tickets in a round: at most 10,000 |

The constructor refuses a coordinator with no code, a setting outside its bounds, and a zero price. Once it's deployed, add it to the subscription as a consumer, and keep the subscription funded with LINK. Without the consumer, or the subscription, the coordinator refuses the draw's request, so the draw reverts and the round stays open, until it's cancelled once the timeout has passed since it ended. Without LINK enough, the coordinator takes the request, but VRF doesn't answer it until the subscription is topped up, and the round can be cancelled once the timeout has passed since the request.

## Usage

A real run of [script/Demo.s.sol](script/Demo.s.sol), first on a local chain with the mock coordinator answering as VRF would, then on a fork of Sepolia with Chainlink's own coordinator taking one raffle's request and refusing another's. Nothing is broadcast: both are simulations on this machine. It fails unless every outcome is what it says:

```console
$ forge script script/Demo.s.sol
No files changed, compilation skipped
Script ran successfully.
Gas used: 3935412

== Logs ==
  A raffle with tickets at 0.01 ether, rounds of a day, and a day for VRF to answer a draw.
  Round 0: alice buys tickets 0 and 1, bob 2 to 4, and carol 5. The pot is 0.06 ether.
  A draw before the round ends is refused.
  The round ends, and anyone starts the draw: request 1 asks VRF for 1 word, after 3 blocks, with 300000 gas for the answer.
  While it draws, bob can't buy another ticket, and nobody can ask VRF again.
  carol's own answer, with a word she likes, is refused: only the coordinator answers.
  VRF answers with a word that picks ticket 0, so alice wins the pot of 0.06 ether, and round 1 starts.
  alice withdraws the prize: 0.06 ether.
  Round 1: bob buys 1 ticket and carol 4.
  VRF doesn't answer request 2. A second before the day is up, cancelling is refused; at the day, anyone cancels round 1.
  Its answer comes late, and is ignored: nobody wins round 1.
  bob takes back 0.01 ether and carol 0.04 ether, what each paid in round 1.
  Round 2 ends with nobody in it, so the draw starts it again, without asking VRF.
  With 17 tickets, 2**256 leaves 1 over, so plain modulo would give ticket 0 one word more than the rest: 2**256 - 1. That word is hashed again, and picks ticket 11, while the word below it keeps its own residue, ticket 16.
  The raffle owes nothing, and holds nothing.

$ forge script script/Demo.s.sol --sig "fork()" --fork-url https://ethereum-sepolia-rpc.publicnode.com
No files changed, compilation skipped
Script ran successfully.

== Logs ==
  A fork of Sepolia at block 12314944. Chainlink's VRF v2.5 coordinator there waits at least 3 blocks, gives an answer at most 2500000 gas, and has the gas lane registered, for gas prices up to 500 gwei.
  A new subscription, funded with 5 test LINK made on the fork.
  The raffle is deployed with Chainlink's coordinator, and added as the subscription's consumer.
  alice buys 1 ticket and bob 3. The draw's request is taken by Chainlink's coordinator, as request 21319623764002286372971709516485325856935677096738632853222794589702344877987. It has committed to answering the raffle with 1 word and 300000 gas, paid in LINK.
  The same request with another tag in its extra arguments is refused with InvalidExtraArgsTag().
  Given a word for request 21319623764002286372971709516485325856935677096738632853222794589702344877987 from the coordinator's address, the raffle picks ticket 3: bob wins 0.04 ether.
  Another raffle, which isn't the subscription's consumer, can't draw: Chainlink's coordinator refuses its request with InvalidConsumer, and the round stays open. A day after it ended, anyone cancels it, and carol is refunded the 0.02 ether paid for 2 tickets.
```

The same run is kept in [docs/demo.txt](docs/demo.txt). On the fork, the coordinator checks the request and commits to answering it, but only Chainlink's node can prove a word for the gas lane, so the answer is given from the coordinator's address on the fork, as the coordinator gives it once it has checked the proof. The second raffle shows a draw the coordinator refuses, as it would for a raffle left off the subscription or a subscription that's gone: the round is cancelled once the timeout has passed since it ended, and nobody's money is stuck. The fork's block, request and winner will differ when you run it, and a public RPC sometimes drops the connection, so the fork may need running again.

## API documentation

| Function | What it does |
|---|---|
| `enter(uint256 tickets)` payable | Buys tickets in the current round, paying exactly `tickets * TICKET_PRICE` |
| `draw() returns (uint256 requestId)` | Once the round has ended, asks VRF for one word, or starts a round with nobody in it again and answers 0. Anyone can call it |
| `rawFulfillRandomWords(uint256 requestId, uint256[] words)` | VRF's answer, from the coordinator only. Picks the winner and opens the next round |
| `cancel()` | Cancels the round and opens the next, once `FULFIL_TIMEOUT` has passed since the draw's request, or, for a round with tickets that hasn't been drawn, since it ended. Anyone can call it |
| `withdraw(address to)` | Pays the caller's prizes to `to` |
| `refund(uint256 round, address to)` | Pays back to `to` what the caller paid in a cancelled round |
| `pickWinner(uint256 word, uint256 tickets) returns (uint256)` | The ticket a word picks, without bias |
| `currentRound() returns (uint256 tickets, uint256 purchases)` | The current round's tickets and purchases |
| `entryOf(uint256 round, uint256 index) returns (address player, uint256 end)` | A purchase: its buyer, and the end of its run of tickets |
| `round()`, `status()`, `roundEnds()`, `pendingRequest()`, `requestedAt()`, `owed()` | Where the raffle stands |
| `prizes(address)`, `paid(uint256 round, address)`, `cancelled(uint256 round)` | What each player is owed |
| `MAX_CONFIRMATIONS`, `MIN_CALLBACK_GAS`, `ENTRIES_CAP`, `MIN_FULFIL_TIMEOUT`, `MAX_PERIOD` | The bounds the settings are checked against |

Events: `Entered`, `Opened`, `Restarted`, `DrawRequested`, `Drawn`, `Cancelled` and `Paid`. A round cancelled without being drawn is `Cancelled` with request 0. Every refusal is a custom error with its values: `NotOpen`, `RoundOver`, `TooEarly`, `NoTickets`, `WrongPayment`, `TooManyEntries`, `NothingToCancel`, `NotTimedOut`, `NotCancelled`, `NothingToPay`, `TransferFailed`, `OnlyCoordinator` and `BadSetUp`.

## Testing

```bash
forge fmt --check
forge test                      # unit, fuzz, invariant and statistical tests
bash scripts/coverage.sh        # coverage, failing below 95% of the raffle's lines
forge script script/Demo.s.sol  # the demo on a local chain
bash scripts/properties.sh      # hevm, Echidna and Medusa, on Linux or in WSL
bash scripts/properties.sh mutants  # the planted bugs, about 25 minutes
bash scripts/security.sh        # Slither, Wake, forge lint, OSV-Scanner and gitleaks
```

- **Unit tests** ([test/FairRaffle.t.sol](test/FairRaffle.t.sol)): only the coordinator can answer; a draw before it's due is refused; no entry is taken once the round has ended or while drawing; for each word, the winner is the holder of the ticket it picks, at both ends of every purchase; the request is what VRF v2.5 expects, extra arguments' tag included; the winner can always withdraw, to any address; a contract that refuses the native token blocks nobody else; an unanswered draw is cancelled after the timeout and refunded once; a round whose draw the coordinator refuses, with Chainlink's own error, stays open, and is cancelled once the timeout has passed since it ended; a round with nobody in it has nothing to cancel; answers the round doesn't wait for, or that come during the request, are ignored; a round takes no more than its most purchases; the least gas the raffle allows is enough for the most purchases it allows, measured in a transaction of its own with the raffle's storage cold, as VRF's answer finds it; wrong payments, and each setting just past its bound, are refused, while each bound itself is taken; and the mapping has no modulo bias, with fuzz tests over every word and number of tickets, and every power of two.
- **Invariants** ([test/Invariants.t.sol](test/Invariants.t.sol)): a handler buys tickets, draws, answers, answers late, cancels drawing rounds and rounds nobody has drawn, withdraws and refunds at random, and keeps its own books. Tickets and prizes always balance, each prize goes to the ticket its word picked, and a draw waits for exactly one request.
- **Statistics** ([test/Statistics.t.sol](test/Statistics.t.sol)): Pearson's chi-squared test, at a significance of 0.001, finds ten thousand words uniform over 2, 3, 4, 7, 10 and 100 tickets, with three seeds each, and a thousand whole rounds uniform over four players. It also rejects a mapping biased by one word in fifty, so it can fail.
- **The compiled bytecode** ([test/symbolic/](test/symbolic)): hevm proves, for every input, that the holder of the ticket any word picks wins the whole pot; that only the coordinator can answer; that an answer the raffle doesn't wait for changes nothing; that no entry and no second request is taken while drawing, at any time and with any payment under 100 ether; and that a word in the biased tail is hashed again, for any number of tickets. That a word below the tail keeps its residue is left to the fuzz tests, over random numbers of tickets and every power of two: hevm couldn't finish that property, as [the security report](docs/security-report.md) explains.
- **Fuzzing** ([test/fuzz/](test/fuzz)): Echidna and Medusa run sequences of purchases, draws, answers, late and forged answers, cancellations of drawing rounds and of rounds nobody has drawn, withdrawals and refunds, and after each move check that it was taken or refused exactly when it should be, and that the books balance. They also check the mapping at both edges of the biased tail, with words built from any number of tickets.
- **Planted bugs** ([scripts/mutants.sh](scripts/mutants.sh)): eight bugs, planted one at a time, show which checks catch each.
- **The demo** runs in CI on a local chain, failing unless every outcome is what it says.

The security analysis, with every tool's output, is in [docs/security-report.md](docs/security-report.md).

## Security considerations

- **A demonstration, not an audited raffle.** Use it on a test network or a local chain, never with real value.
- **The coordinator is trusted.** It's fixed when the raffle is deployed, and whatever it answers picks the winner. Deploy with Chainlink's coordinator for the network, from Chainlink's VRF documentation, whose answers come with a proof it checks.
- **The subscription's owner can stop the draws.** The raffle has no owner, but the VRF subscription that pays for its draws does. Its owner can remove the raffle as a consumer, cancel the subscription, or let its LINK run out. The coordinator then refuses the draw's request, or VRF doesn't answer it, and each round is cancelled once the timeout has passed, its players refunded. The owner can't take the pot, or choose a winner, as nobody knows the word until VRF answers.
- **A late answer can be raced.** Once the timeout has passed, a drawing round can be cancelled even as VRF's answer arrives. A player who sees the answer waiting to be mined, and would lose, can get a cancellation in first, and be refunded instead. That needs VRF to be later than the timeout, at least an hour, when it usually answers within minutes, unless the subscription runs short of LINK, which its owner can arrange. So keep the subscription funded, choose a timeout well beyond VRF's usual time, and don't draw with the subscription of someone the players don't trust.
- **Someone must draw in time.** A round with tickets that nobody draws within `FULFIL_TIMEOUT` of its end can be cancelled by anyone, and its players are refunded, with nobody winning. So anyone who wants a round to fail has only to wait, if nobody else draws. `draw()` is open to anyone, so have a player or a keeper call it as soon as the round ends, and choose a timeout long enough for that, as well as for VRF's answer.
- **An answer after a cancellation still costs LINK.** VRF can still answer a cancelled round's request, and the subscription pays for it, though the raffle ignores the answer.
- **Anyone can fill a round.** Each purchase takes one of the round's `MAX_ENTRIES` places, whoever makes it, so anyone willing to pay the gas can buy one ticket at a time until the round is full, and keep everyone else out of it. Holding all its tickets, they'd win their own money back, so it costs them only gas, round after round. Joining a player's purchases in a row into one wouldn't stop it, as two addresses taking turns get round that. A larger `MAX_ENTRIES` makes it dearer. A fee would make it cost more than gas, and the raffle takes none.
- **Request confirmations protect against reorganisations.** VRF's word depends on the block the request lands in, and VRF waits that many blocks before answering, so a validator can't easily reorganise the chain to move the request and get another word. Use more than 3 on a chain whose blocks are reorganised more deeply.
- **Block times can be shifted by a few seconds.** Rounds and timeouts are measured with `block.timestamp`, which is fine for periods of hours or days, not seconds.
- **The native token can be forced in.** A contract that self-destructs can send it the native token. That's never paid out, and the raffle still holds at least what it owes.
- **No owner, and nothing to upgrade.** To change any setting, deploy another raffle.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- **One winner a round,** taking the whole pot, with no fee and no second prize.
- **The native token only.** Tickets aren't sold for an ERC-20 token.
- **The fork shows the request, not a proof.** The demo's answer on the fork is given from the coordinator's address, as only Chainlink's node can prove a word. The raffle hasn't been deployed to Sepolia, and a real answer, with its proof checked, hasn't been seen.
- **A cap on purchases, not tickets.** A round takes at most `MAX_ENTRIES` purchases, never more than 10,000, each of any number of tickets, and anyone can fill them, as [Security considerations](#security-considerations) explains.
- **Statistics show uniformity, they can't prove randomness.** The chi-squared tests show the mapping spreads words evenly, as far as ten thousand words can show: a bias as small as plain modulo's, one word in 2\*\*256, is far beyond them, and the unit tests, the fuzz tests and hevm check for it instead. That the words themselves are random is VRF's proof.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p114-chainlink-fair-raffle`.

## License

[MIT](LICENSE)
