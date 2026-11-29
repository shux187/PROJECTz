# Security analysis: StalePriceGuard

The security analysis of the `StalePriceGuard` contract at release `p113-v1.0.0`, made on 2026-11-29 with the tools below. It records what they reported and what was done about each finding. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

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
| titanoboa, pytest and Hypothesis | Every way a feed's answer can be wrong, hostile feeds, the sequencer, every decimals value, and properties over random answers | 47 tests pass |
| hevm 0.58.0, with Bitwuzla 0.9.1 | Proves, on the compiled bytecode, that `check()`, `try_price()` and `price()` agree with a reference model, for every answer from both feeds and every block time | Proved, with no counterexample. Five bugs planted to test the proof were each found |
| Echidna 2.4.0 | Fuzzes the same property, and one whose times are near the block's | 100,000 calls, and no property broken |
| Medusa 1.5.1 | Fuzzes both again, with its own strategies | Over 200,000 calls, and no property broken |
| The Vyper 0.4.3 compiler | Its own type and range checks, on both contracts | No warnings |
| pip-audit 2.10.1 | Known vulnerabilities in every locked dependency, the Vyper compiler and titanoboa included | None in this project, after the fix and the two accepted below |
| gitleaks 8.30.1 | Secrets in the files, and in every commit on the branch up to the one the outputs come from | None, in all 3 commits up to the one the outputs come from, and in the files |
| Slither 0.11.6 | Static analysis | **Not run.** Its Vyper support can't read Vyper 0.4.3, as finding S-1 explains |

Line coverage of the two contracts, with every test, is 98%, 92 of 94 lines, in [coverage.txt](security/coverage.txt). CI fails below 85%. The tools' outputs are in [docs/security/](security/), from CI run 46283007131 on commit f55226c.

## Findings and what was done

| ID | Source | Finding | What was done |
|---|---|---|---|
| H-1 | hevm | The first symbolic run proved the property only at hevm's fixed block time, a time so early that no answer could be stale and no sequencer past its grace period. Two bugs planted to test it, `<=` made `<` in the grace period's check and `>` made `>=` in the age's, both passed | **Fixed.** The block's time is a free input, set with the `warp` cheat code. hevm then finds both planted bugs, each with a counterexample it replays to confirm |
| H-2 | hevm | hevm can't encode `10 ** (18 - decimals)`, a power with a symbolic exponent, so it couldn't explore the scaling | **Fixed.** The guard multiplies by a constant table of the 19 scales, from 10^18 to 1. It's as exact, and the tests check every decimals value |
| H-3 | hevm | The full property ran for 18 minutes and used up Ubuntu's 7 GB of memory. The harness's mock feed packed its fields into shared storage slots, and the guard's multiplication carried Vyper's own overflow check, which divides the product by the scale, both of which make hard problems for the solver | **Fixed.** The mock gives each field a slot of its own. The guard compares the answer with `MAX_PRICE // scale` first, as it did, so the product can't overflow, and then multiplies without a second check. The harness splits the decimals into their 19 values, so each scale is a constant on its own path |
| S-1 | Slither | Slither 0.11.6 crashes on Vyper 0.4.3. Its compile step, crytic-compile 0.4.2, reads the compiler's source map as text, and Vyper 0.4 gives an object | **Not run.** The compiler's own checks run instead, and hevm, Echidna and Medusa check the compiled bytecode itself |
| D-1 | pip-audit | Three advisories in documentation tools: one in mkdocs-material 9.5.41, a cross-site scripting bug in a docs site's search, and two in pymdown-extensions 10.21.3, a file disclosure and a slow regular expression in rendering Markdown. titanoboa 0.2.8 pins mkdocs-material, which it never imports, and that pins pymdown-extensions | **Fixed.** `pyproject.toml` overrides both to their fixed releases, mkdocs-material 9.8.2 and pymdown-extensions 13.1.2, and every test passes with them |
| D-2 | pip-audit | Two advisories against the Vyper compiler with no fixed version: PYSEC-2023-142, a re-entrancy lock bug, and PYSEC-2025-33, the success of calls to the ecrecover and identity precompiles going unchecked | **Accepted, as not applying.** The first is in Vyper 0.2.15 to 0.3.0 only, and the guard has no locks. For the second, the guard's bytecode makes exactly two calls, both `STATICCALL`s to its feeds, as its assembly shows. It copies memory with `MCOPY` instead of the identity precompile, and never recovers a signature. `scripts/security.sh` ignores both by ID, with the reason |
| C-1 | Coverage | titanoboa's coverage plugin matches its own file with a forward slash, so on Windows it measures nothing | **Worked around.** CI measures on Linux, where it works. Only line coverage is reported: the plugin's branch figures can't be relied on, as it never sees an `if` fall through to a line it has already counted |

Every finding was fixed or explained, and the tests were run again afterwards. All pass.

## How the answers are checked

- **Every refusal, in all three ways of asking.** For each way an answer can be wrong, the tests check that `check()` gives the right code, `try_price()` answers false, and `price()` reverts with the right reason.
- **The edges.** An answer exactly the maximum age old is taken, and a second older isn't. The sequencer is refused for its whole grace period, its last second included, and taken a second later.
- **Hostile feeds.** Vyper can only answer what a function declares, so the feeds that answer too little data, a round too wide for a `uint80`, or decimals too wide for a `uint8` are written in the tests as contracts of their own, declaring other types. A feed that spends all its gas is refused, and `try_price()` still answers, with the 64th of the gas it keeps.
- **Every decimals value.** Each from 0 to 18 scales an answer exactly, and decimals that change between calls are read each time.
- **Properties.** Hypothesis checks, over random answers, decimals and bounds, that a price is the answer scaled exactly to eighteen decimals if and only if it's within the bounds, and that an answer is taken if and only if it's within its age.

## The compiled bytecode

`harness/GuardProperties.sol` deploys the guard's bytecode, as the pinned Vyper compiles it, beside two mock feeds whose every field the property sets. Its reference model, `expected()`, works out the verdict from the guard's specification, in the guard's order: the sequencer first, then the feed's decimals, its round, the answer, its age and the bounds. The property asserts that, for any answer from each feed and any block time:

- `check()` doesn't revert, and answers the model's price and code;
- `try_price()` doesn't revert, and answers true and the price exactly when the model takes it;
- `price()` reverts exactly when the model refuses, and otherwise answers its price.

hevm proves it, with no counterexample and no warning, in [hevm.txt](security/hevm.txt). It took five and a half minutes in CI, with two Bitwuzla solvers. Getting there took the changes in findings H-1 to H-3.

A proof that can't fail proves nothing, so five bugs were planted in turn, each a boundary moved by one, and hevm run against each. It found every one, with a counterexample it replayed against the bytecode to confirm:

| Bug planted | What hevm's counterexample does |
|---|---|
| The grace period's check, `<=` made `<` | Puts the sequencer's last change exactly the grace period before the block, which the planted bug takes as past it |
| The age's check, `>` made `>=` | Gives an answer exactly the maximum age old, which the planted bug refuses |
| The upper bound's check, `>` made `>=` | Gives an answer of 1,000,000 with no decimals, a price of exactly the most allowed, which the planted bug refuses |
| The decimals' check, `>` made `>=` | Gives a feed of 18 decimals, which the planted bug refuses |
| The round's check, `<` made `<=` | Gives an answer computed in its own round, which the planted bug takes as unfinished |

The planted bugs were compiled from copies of the contract, and nothing of them is in the repository.

`scripts/harness.py` writes the bytecode into `harness/GuardCode.sol`, and CI fails if it doesn't match the contract.

## Reading the feeds

- **No call can break the caller.** Both feeds are read with `raw_call`, and a call that reverts, answers other than exactly the data expected, or answers a word out of its type's range is refused with a reason.
- **The order is Chainlink's advice.** The sequencer's uptime feed is read first, and while it's down, or back up for the grace period or less, no price is read at all.
- **No owner.** Every setting is fixed when the guard is deployed, so there's nothing to take over or misconfigure later.
- **The feed is trusted to report Chainlink's answer.** A feed that answers a plausible, fresh price within the bounds is taken. That's what the bounds are for, as far as they go.

## Fuzzing

Each fuzzer runs, in CI, against the compiled bytecode in the harness, in assertion mode: a call fails only if one of the property's assertions does.

| Tool | Properties | Calls | Result |
|---|---|---|---|
| Echidna 2.4.0 | `check_theGuardAnswersAsSpecified` and `fuzz_anAnswerNearNow`, in sequences of up to 10 calls, with up to a week between them | 100,000 | No property broken, with 4,368 instructions reached |
| Medusa 1.5.1 | The same, with 4 workers and its own corpus | Over 200,000 | No property broken |
| Hypothesis | In the Python tests: random answers, decimals and bounds, and random ages against random maximum ages | 200 examples each | No property broken |

`fuzz_anAnswerNearNow` builds answers whose times are a 32-bit number of seconds before the block, or up to two minutes after it, so random inputs land among fresh, stale and future answers, and sequencers in and past their grace period, which free 256-bit times almost never do. The outputs are in [echidna.txt](security/echidna.txt) and [medusa.txt](security/medusa.txt).

## What isn't covered

- **Slither isn't run,** as finding S-1 explains.
- **CodeQL is skipped** while the repository is private.
- **No deployment.** The guard reads a live feed only on a fork of Sepolia, in the example, and hasn't been deployed to a test network.

## Running the analysis

```bash
uv run pytest --cov=                     # the tests, with coverage of the contracts
uv run python scripts/harness.py --check # the harness has the current bytecode
bash scripts/properties.sh               # hevm, Echidna and Medusa, on Linux or in WSL
bash scripts/security.sh                 # the compiler's checks, pip-audit and gitleaks
```

Each writes its output to [docs/security/](security/), without this machine's paths. CI runs all of it on every change.
