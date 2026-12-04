# Security analysis: StalePriceGuard

The security analysis of the `StalePriceGuard` contract for its first release, `p113-v1.0.0`, made from 2026-11-29 to 2026-12-04 with the tools below. It records what they reported and what was done about each finding, and what an independent review found. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

Every tool comes from the [portfolio's plan](https://github.com/shux187/projects/blob/main/docs/04-web3-plan.md#security-testing), which allows only maintained tools, and each one's version is pinned in CI. The contract has no dependencies: it's Vyper 0.4.3 alone, and the tests use titanoboa.

## What's at risk

The price a protocol acts on. A lending market, a vault or an exchange that reads a price through the guard trusts it to refuse a price it shouldn't act on. So the threats are:

- **A bad price taken:** a stale answer, one from an unfinished round, one that's zero or negative, one from the future, one scaled wrongly, or one outside the bounds, answered as good.
- **A good price refused,** so a protocol stops when it needn't: an answer exactly at its age limit, or a sequencer just past its grace period.
- **A price taken while an L2's sequencer is down,** or before it has been back up long enough for the feed to catch up.
- **The caller broken by its feed:** a feed that reverts, answers malformed data, or spends all its gas, making `try_price()` or `check()` revert, where they promise not to.
- **An overflow,** making a huge answer wrap around into a plausible price.

## Summary

| Tool | What it does | Result |
|---|---|---|
| titanoboa, pytest and Hypothesis | Every way a feed's answer can be wrong, hostile feeds in the price feed's place and the sequencer's, answers of the wrong length, the edges of a `uint80` round, which refusal wins when several apply, every decimals value, and properties over random answers | 67 tests pass, on Python 3.12 and 3.13 |
| hevm 0.58.0, with Bitwuzla 0.9.1 | Proves, on the compiled bytecode, that `check()`, `try_price()`, `price()` and `sequencer_is_up()` agree with a reference model, for every well-formed answer from both feeds and every block time | Proved, with no counterexample, in 433 seconds. Five bugs planted to test the proof were each found |
| Echidna 2.4.0 | Fuzzes the same property, and one whose answers are realistic and near the block's time. A canary shows those answers reach every verdict | 100,000 calls, and no property broken. The canary's eleven assertions were all broken, as they must be |
| Medusa 1.5.1 | Fuzzes both properties again, with its own strategies | 202,032 calls, and no property broken |
| The Vyper 0.4.3 compiler | Its own type and range checks, on both contracts | No warnings |
| `scripts/calls.py` | Counts the call and create instructions in the guard's runtime bytecode | Two, both `STATICCALL`, and no other |
| pip-audit 2.10.1 | Known vulnerabilities in every locked dependency, the Vyper compiler and titanoboa included | None in this project, after the fix and the two accepted below |
| OSV-Scanner 2.7.1 | The same, from OSV's database, which has GitHub's advisories as well as PyPI's | None in this project, after the same two accepted below |
| gitleaks 8.30.1 | Secrets in the files, and in every commit on the branch up to the one the outputs come from | None, in all 6 commits up to the one the outputs come from, and in the files |
| Slither 0.11.6 | Static analysis | **Not run.** Its Vyper support can't read Vyper 0.4.3, as finding S-1 explains |

Line coverage of the two contracts, with every test, is 98% (97.87%), in [coverage.txt](security/coverage.txt): all of the mock's lines, and all of the guard's but two. Those two, lines 117 and 134, declare the buffers `raw_call` fills, and the compiler gives them no instructions of their own to count. CI fails below 85%.

The tools' outputs are in [docs/security/](security/). They come from CI run [47339911942](https://github.com/shux187/projects/actions/runs/47339911942) on commit fbb1162, which passed every job, except [mutants.txt](security/mutants.txt). The planted bugs take about 40 minutes, so they aren't in CI: they were run from a fresh clone of the same commit, in Ubuntu under WSL, with the versions CI pins. The example's run with the fork, in [demo.txt](demo.txt), was made on Windows from the same commit.

## Findings and what was done

| ID | Source | Finding | What was done |
|---|---|---|---|
| H-1 | hevm | The first symbolic run proved the property only at hevm's fixed block time, a time so early that no answer could be stale and no sequencer past its grace period. Two bugs planted to test it, `<=` made `<` in the grace period's check and `>` made `>=` in the age's, both passed | **Fixed.** The block's time is a free input, set with the `warp` cheat code. hevm then finds both planted bugs, each with a counterexample it replays to confirm |
| H-2 | hevm | hevm can't encode `10 ** (18 - decimals)`, a power with a symbolic exponent, so it couldn't explore the scaling | **Fixed.** The guard multiplies by a constant table of the 19 scales, from 10^18 to 1. It's as exact, and the tests check every decimals value |
| H-3 | hevm | The full property ran for 18 minutes and used up Ubuntu's 7 GB of memory. The harness's mock feed packed its fields into shared storage slots, and the guard's multiplication carried Vyper's own overflow check, which divides the product by the scale, both of which make hard problems for the solver | **Fixed.** The mock gives each field a slot of its own. The guard compares the answer with `MAX_PRICE // scale` first, as it did, so the product can't overflow, and then multiplies without a second check. The harness splits the decimals into their 19 values, so each scale is a constant on its own path |
| S-1 | Slither | Slither 0.11.6 crashes on Vyper 0.4.3. Its compile step, crytic-compile 0.4.2, reads the compiler's source map as text, and Vyper 0.4 gives an object | **Not run.** The compiler's own checks run instead, and hevm, Echidna and Medusa check the compiled bytecode itself |
| D-1 | pip-audit | Three advisories in documentation tools: one in mkdocs-material 9.5.41, a cross-site scripting bug in a docs site's search, and two in pymdown-extensions 10.21.3, a file disclosure and a slow regular expression in rendering Markdown. titanoboa 0.2.8 pins mkdocs-material, which it never imports, and that pins pymdown-extensions | **Fixed.** `pyproject.toml` overrides both to their fixed releases, mkdocs-material 9.8.2 and pymdown-extensions 13.1.2, and every test passes with them |
| D-2 | pip-audit, OSV-Scanner | Two advisories against the Vyper compiler with no fixed version: PYSEC-2023-142, a re-entrancy lock bug, and PYSEC-2025-33, the success of calls to the ecrecover and identity precompiles going unchecked, which OSV-Scanner names by its other ID, GHSA-vgf2-gvx8-xwc3 | **Accepted, as not applying.** The first is in Vyper 0.2.15 to 0.3.0 only, and the guard has no locks. For the second, the guard's runtime bytecode has exactly two call instructions, both `STATICCALL`: one reads either feed's latest round, and one the feed's decimals, as [calls.txt](security/calls.txt) records. It copies memory with `MCOPY` instead of the identity precompile, and never recovers a signature. pip-audit and OSV-Scanner ignore both by ID, with the reason, in `scripts/security.sh` and `osv-scanner.toml` |
| C-1 | Coverage | titanoboa's coverage plugin matches its own file with a forward slash, so on Windows it measures nothing | **Worked around.** It's measured on Linux, where it works. Only line coverage is reported: the plugin's branch figures can't be relied on, as it never sees an `if` fall through to a line it has already counted |

Every finding was fixed or explained, and the tests were run again afterwards. All pass.

## The independent review

An independent review read the contract, the tests, the harness and this report at commit 9dabd83, and ran the tests. It found no defect in the contract: every edge is right, comparing the answer with `MAX_PRICE // scale` first makes the multiplication safe, and the order of the refusals matches the reference model's. It found seven defects in the tests and the documentation, all of low severity, and made four suggestions. Commit 115c8cc deals with each:

| ID | Finding | What was done |
|---|---|---|
| F1 | The CHANGELOG said `scripts/security.sh` runs Slither, which it doesn't | **Fixed.** It says what the script does run |
| F2 | An answer longer than expected was taken on its first words. Vyper's `raw_call` copies at most `max_outsize` bytes, which was the expected length, so the length check caught only answers that were too short, though this report said an answer other than exactly the data expected is refused | **Fixed.** The guard reads a byte more than the expected length, so an answer that's too long shows as the wrong length too, and is refused. The tests give a round a sixth word, the decimals a second, and decimals that answer nothing |
| F3 | The README and this report said hevm proves the property for any answer. The harness's mock feed always answers well-formed data, so the proof never meets an answer of the wrong length, a round too wide for a `uint80`, decimals too wide for a `uint8`, or a feed that spends all its gas | **Fixed.** Both say what the proof covers, any well-formed answer, and this report lists what only the Python tests cover |
| F4 | Several claims had nothing in the repository behind them: the planted bugs, how long hevm took, the guard's two calls, the fork's output, and uv's version being pinned | **Fixed.** `bash scripts/properties.sh mutants` plants the bugs with `scripts/mutants.py`, and records what hevm finds in [mutants.txt](security/mutants.txt). Each tool's output says how long it took. `scripts/calls.py` counts the call instructions, in [calls.txt](security/calls.txt). The fork's run is in [demo.txt](demo.txt), and CI pins uv 0.13.6 |
| F5 | Nothing showed the fuzzers reach a price the guard takes, or each of its refusals | **Fixed.** The fuzz property's answers are now within two hours of the block's time, and a canary, `harness/GuardReach.sol`, asserts that each verdict never comes up. Echidna broke all eleven assertions, so its inputs reach every verdict, as [reach.txt](security/reach.txt) records |
| F6 | The hostile feeds were only ever the price feed. A `uint80`'s edges weren't tested, and nor was which refusal wins | **Fixed.** `tests/test_hostile.py` puts each hostile feed in the sequencer's place too, tests rounds at 2^80 − 1 and 2^80 in each field on its own, and, for each refusal, an answer wrong in that way and in every later one |
| F7 | The Hypothesis test of the bounds drew them independently of the price, so its in-bounds case could be rare, or not come up at all | **Fixed.** Each bound falls at or below the scaled price, or above it, as often as not, and the module fails unless both outcomes come up. The test of the age does the same |
| S1 | The constructor doesn't call the feed, so a guard pointed at the wrong contract, or given bounds in other units, deploys and then refuses every price | **Noted in the README.** It fails safe, and the README says to call `check()` after deploying |
| S2 | A fixed gas stipend for the calls to the feeds would let `check()` and `try_price()` promise not to revert on a smaller gas budget | **Not adopted.** A stipend would refuse a feed that legitimately needs more gas, a proxy after an upgrade for instance, and stop its prices for good. The guard forwards what the EVM allows, and the README says how much gas a caller must give it |
| S3 | The harness didn't check `sequencer_is_up()` | **Fixed.** The property asserts it's true exactly when none of the sequencer's three refusals applies |
| S4 | The plan's "Done when" boxes were unticked, and this report named a release that didn't exist yet | **Fixed.** This report is for the release to come, and the boxes are ticked when it's made |

The same reviewer then re-checked commit b18c4b6, with these fixes, OSV-Scanner and the tools' outputs. It checked each fix against the code and its evidence, ran the tests, `scripts/harness.py --check` and `scripts/calls.py`, and approved it, with three nits. Commit cdcdd4b fixed two of them: the planted bugs' time was given as both about an hour and about 38 minutes, and the property module's check failed when one of its tests was picked with `-k`. The third was that CI's runs, and the planted bugs' run in Ubuntu, can't be checked from the repository. The reviewer approved cdcdd4b, and the commit after it only records that approval.

## How the answers are checked

- **Every refusal, in all three ways of asking.** For each way an answer can be wrong, the tests check that `check()` gives the right code, `try_price()` answers false, and `price()` reverts with the right reason.
- **The edges.** An answer exactly the maximum age old is taken, and a second older isn't. The sequencer is refused for its whole grace period, its last second included, and taken a second later.
- **Hostile feeds, in both places.** Vyper can only answer what a function declares, so the feeds that answer too little data, too much, a round too wide for a `uint80`, or decimals too wide for a `uint8` are written in the tests as contracts of their own, declaring other types. Those whose round is wrong are tried as the sequencer's feed too. A feed that spends all its gas is refused, and `try_price()` still answers, with the 64th of the gas it keeps.
- **A `uint80`'s edges.** A round and an answer's round of 2^80 − 1 are taken, and 2^80, in either one on its own, is refused.
- **Which refusal wins.** For each refusal, an answer that's wrong in that way, and in every way after it in the guard's order, gets that refusal.
- **Every decimals value.** Each from 0 to 18 scales an answer exactly, and decimals that change between calls are read each time.
- **Properties.** Hypothesis checks, over random answers, decimals and bounds, that a price is the answer scaled exactly to eighteen decimals if and only if it's within the bounds, and that an answer is taken if and only if it's within its age. Each property's cases are drawn so both outcomes are common, and the tests fail unless each comes up.

## The compiled bytecode

`harness/GuardProperties.sol` deploys the guard's bytecode, as the pinned Vyper compiles it, beside two mock feeds whose every field the property sets. Its reference model, `expected()`, works out the verdict from the guard's specification, in the guard's order: the sequencer first, then the feed's decimals, its round, the answer, its age and the bounds. The property asserts that, for any well-formed answer from each feed and any block time:

- `check()` doesn't revert, and answers the model's price and code;
- `sequencer_is_up()` doesn't revert, and is true exactly when none of the sequencer's three refusals applies;
- `try_price()` doesn't revert, and answers true and the price exactly when the model takes it;
- `price()` reverts exactly when the model refuses, and otherwise answers its price.

hevm proves it, with no counterexample and no warning, in [hevm.txt](security/hevm.txt). It took 433 seconds, with two Bitwuzla solvers. Getting there took the changes in findings H-1 to H-3.

The mock feed answers what its Solidity types allow, so the proof covers every answer a well-formed feed can give. These are covered by the Python tests alone:

- answers of the wrong length, too short or too long, from either feed;
- a round, or an answer's round, too wide for a `uint80`, and decimals too wide for a `uint8`;
- a feed that spends all the gas it's given.

A proof that can't fail proves nothing, so five bugs are planted in turn, each a boundary moved by one, and hevm run against each. It found every one, with a counterexample it replayed against the bytecode to confirm, as [mutants.txt](security/mutants.txt) records:

| Bug planted | What hevm's counterexample does | Found in |
|---|---|---|
| The grace period's check, `<=` made `<` | Puts the sequencer's last change exactly the grace period before the block, which the planted bug takes as past it | 436 s |
| The age's check, `>` made `>=` | Gives an answer exactly the maximum age old, which the planted bug refuses | 446 s |
| The upper bound's check, `>` made `>=` | Gives a price of exactly the most allowed, which the planted bug refuses | 400 s |
| The decimals' check, `>` made `>=` | Gives a feed of 18 decimals, which the planted bug refuses | 450 s |
| The round's check, `<` made `<=` | Gives an answer computed in its own round, which the planted bug takes as unfinished | 501 s |

`scripts/mutants.py` compiles each planted bug from a copy of the contract, and nothing of them is kept in the repository. `bash scripts/properties.sh mutants` runs them, which takes about 40 minutes.

`scripts/harness.py` writes the bytecode into `harness/GuardCode.sol`, and CI fails if it doesn't match the contract.

## Reading the feeds

- **No call can break the caller.** Both feeds are read with `raw_call`, a byte more than the answer should be. A call that reverts, answers too little data or too much, or answers a word out of its type's range is refused with a reason.
- **The order is Chainlink's advice.** The sequencer's uptime feed is read first, and while it's down, or back up for the grace period or less, no price is read at all.
- **No owner.** Every setting is fixed when the guard is deployed, so there's nothing to take over or misconfigure later.
- **The feed is trusted to report Chainlink's answer.** A feed that answers a plausible, fresh price within the bounds is taken. That's what the bounds are for, as far as they go.

## Fuzzing

Each fuzzer runs against the compiled bytecode in the harness, in assertion mode: a call fails only if one of the property's assertions does.

| Tool | Properties | Calls | Result |
|---|---|---|---|
| Echidna 2.4.0 | `check_theGuardAnswersAsSpecified` and `fuzz_anAnswerNearNow`, in sequences of up to 10 calls, with up to a week between them | 100,000 | No property broken, with 5,028 instructions reached |
| Medusa 1.5.1 | The same, with 4 workers and its own corpus | 202,032 | No property broken |
| Echidna 2.4.0 | The canary, `GuardReach`: eleven assertions, each that one of the guard's verdicts never comes up, on the answers `fuzz_anAnswerNearNow` uses | 50,000 | All eleven broken, so the fuzz inputs reach every verdict |
| Hypothesis | In the Python tests: random answers, decimals and bounds, and random ages against random maximum ages | 200 examples each | No property broken |

`fuzz_anAnswerNearNow` builds answers whose age, and whose sequencer's last change, are each up to two hours before the block, either side of the maximum age and the grace period of an hour, and whose size for its decimals is up to twice the upper bound. Half its modes leave the answer at that. Each of the others makes one thing go wrong: the feed or its decimals fail, the sequencer's feed fails or says it's down, the answer isn't positive, the round is carried over, the answer is from the future, or the decimals are over 18. Free 256-bit inputs, as hevm's property takes, would almost never land near the block's time. The outputs are in [echidna.txt](security/echidna.txt), [medusa.txt](security/medusa.txt) and [reach.txt](security/reach.txt).

## What isn't covered

- **Slither isn't run,** as finding S-1 explains.
- **CodeQL is skipped** while the repository is private.
- **No deployment.** The guard reads a live feed only on a fork of Sepolia, in the example, and hasn't been deployed to a test network.

## Running the analysis

```bash
uv run pytest --cov=                     # the tests, with coverage of the contracts
uv run python scripts/harness.py --check # the harness has the current bytecode
bash scripts/properties.sh               # hevm, Echidna, Medusa and the canary, on Linux or in WSL
bash scripts/properties.sh mutants       # hevm against the five planted bugs
bash scripts/security.sh                 # the compiler's checks, the guard's calls, pip-audit, OSV-Scanner and gitleaks
```

Each writes its output to [docs/security/](security/), without this machine's paths. CI runs all of it but the planted bugs on every change.
