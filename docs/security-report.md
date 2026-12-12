# Security analysis: StreamingPayroll

The security analysis of the `StreamingPayroll` contract for its first release, `p93-v1.0.0`, made from 2026-11-29 to 2026-12-12 with the tools below. It records what they reported and what was done about each finding, and what an independent review found. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

Every tool comes from the [portfolio's plan](https://github.com/shux187/projects/blob/main/docs/04-web3-plan.md#security-testing), which allows only maintained tools, and each one's version is pinned in CI. The contract has no dependencies: it's Vyper 0.4.3 alone, and the tests use titanoboa.

## What's at risk

The pay the payroll holds: what each employer has paid in, and what each worker has earned. So the threats are:

- **A worker paid more than they've earned,** or more than their stream holds, which would pay them out of other streams' funds: pay rounded up, a cliff ignored, pay past the moment the funds run out, or a withdrawal counted twice.
- **A worker's earned pay taken away,** by the employer cancelling, or anyone else.
- **An employer losing more than their workers earned,** or not getting the rest back when they cancel.
- **Someone else acting on a stream:** withdrawing a worker's pay, or cancelling or topping up an employer's stream.
- **The payroll holding less than it owes,** from a token that delivers less than it's sent, answers false, or calls back into the payroll.
- **A worker stopping the employer cancelling,** by being someone the token won't pay.
- **An overflow,** wrapping a huge rate, sum or time into a small one.

## Summary

| Tool | What it does | Result |
|---|---|---|
| titanoboa, pytest and Hypothesis | Pay to the second, cliffs, later starts, cancelling at every stage, funds that run out, top ups one at a time and in batches, who may do what, every refusal, hostile tokens, a model of what a stream earns at any time, and a stateful model of the whole payroll | 56 tests pass, on Python 3.12 and 3.13 |
| `scripts/mutants.py` | Plants 22 bugs in copies of the payroll, one at a time, and runs the tests against each | All 22 found |
| hevm 0.58.0, with Bitwuzla 0.9.1 | Proves properties of the compiled bytecode, for four fixed streams, from the least rate and funds to the most, and any opening time below 2^40 seconds, delay below 2^32, and cliff and later time below 2^64 | Three of six proved. It can't settle the other three, findings H-2 and H-3, which the fuzzers and the Python tests check instead |
| Echidna 2.4.0 | Runs a stateful model of two employers paying two workers against the compiled bytecode, checking every stream after each call. A canary shows the run reaches every state it must | No assertion broken, in 100,020 calls, and all eleven states reached |
| Medusa 1.5.1 | Runs the same model again, with its own strategies | No assertion broken, in 205,042 calls |
| anvil and cast 1.8.6 | Measures the gas each transaction uses, from its receipt | The figures in [gas.txt](gas.txt), which CI checks |
| The Vyper 0.4.3 compiler | Its own type and range checks, on both contracts | No warnings |
| `scripts/calls.py` | Counts the call and create instructions in the payroll's runtime bytecode | Four: two `STATICCALL` and two `CALL`, all to the token, and no other |
| pip-audit 2.10.1 | Known vulnerabilities in every locked dependency, the Vyper compiler and titanoboa included | None in this project, after the fix and the two accepted below |
| OSV-Scanner 2.7.1 | The same, from OSV's database, which has GitHub's advisories as well as PyPI's | None in this project, after the same two accepted below |
| gitleaks 8.30.1 | Secrets in the files, and in every commit on the branch up to the one the outputs come from | None, in all 5 commits and the files |
| Slither 0.11.6 | Static analysis | **Not run.** Its Vyper support can't read Vyper 0.4.3, as finding S-1 explains |

Line coverage of the payroll, with every test, is 100%, all 88 of its lines, in [coverage.txt](security/coverage.txt). CI fails below 95%.

The tools' outputs are in [docs/security/](security/). They come from CI run 48934036351 on commit 77583e6, which passed every job, except three run on Windows from the same contract: [mutants.txt](security/mutants.txt), on 2026-12-11 with the tests as they are, which takes about four minutes, and on 2026-12-04, the example's run with the fork, in [demo.txt](demo.txt), and [scripts/on_base.py](../scripts/on_base.py)'s, in the README. The runs of the three `unproven_` properties, in [hevm-unproven.txt](security/hevm-unproven.txt), are from 2026-12-05.

## Findings and what was done

| ID | Source | Finding | What was done |
|---|---|---|---|
| G-1 | titanoboa | The gas titanoboa reports for a call isn't what a transaction would use. Its environment keeps the storage and accounts a call touched warm for the next, so a batch top up appeared to cost 14,436 gas, and a second withdrawal 7,387 | **Fixed.** The gas figures come from transactions' receipts on a local anvil chain, measured by `scripts/gas.sh`, and CI fails if they change without [gas.txt](gas.txt) |
| H-1 | hevm | With a stream's rate or funds unknown, hevm couldn't settle the payroll's arithmetic, which has the solver multiply and divide unknowns. Its solver answered "unknown" after 300 seconds a query, a run of the properties went on for over five hours without a result, and an unknown rate led it to a jump it couldn't follow | **Changed.** Each property takes one of four streams, from the least rate and funds there can be to the most, and leaves the times, delay and cliff unknown. The Hypothesis tests, Echidna and Medusa try rates and funds of every size |
| H-2 | hevm | Even so, hevm can't settle two properties: that a stream earns what `expected()` says at any time, where the solver answers "unknown" comparing two ways of working it out, and that every unit goes to the worker or back to the employer over a withdrawal, a cancel and another withdrawal, which it didn't settle in ten minutes. [hevm-unproven.txt](security/hevm-unproven.txt) records the runs | **Left to the fuzzers.** Both are kept as `unproven_` properties, for a later hevm to try, and CI doesn't run them. Echidna and Medusa check both after every call of the stateful model, and the Hypothesis tests compare what a stream earns with a model in whole numbers |
| H-3 | hevm | With the caller unknown, hevm meets a jump in the payroll's bytecode it can't follow, "Unexpected symbolic arguments to opcode: JUMP", so it can't explore `unproven_noOneElseCanActOnAStream` | **Left to the fuzzers and the tests.** Echidna and Medusa have someone other than the employer or worker try to act on a stream throughout the stateful run, and the Python tests check who may do what |
| S-1 | Slither | Slither 0.11.6 crashes on Vyper 0.4.3. Its compile step, crytic-compile 0.4.2, reads the compiler's source map as text, and Vyper 0.4 gives an object | **Not run.** The compiler's own checks run instead, and hevm, Echidna and Medusa check the compiled bytecode itself |
| D-1 | pip-audit | Three advisories in documentation tools: one in mkdocs-material 9.5.41, a cross-site scripting bug in a docs site's search, and two in pymdown-extensions 10.21.3, a file disclosure and a slow regular expression in rendering Markdown. titanoboa 0.2.8 pins mkdocs-material, which it never imports, and that pins pymdown-extensions | **Fixed.** `pyproject.toml` overrides both to their fixed releases, mkdocs-material 9.8.2 and pymdown-extensions 13.1.2, and every test passes with them |
| D-2 | pip-audit, OSV-Scanner | Two advisories against the Vyper compiler with no fixed version: PYSEC-2023-142, a re-entrancy lock bug, and PYSEC-2025-33, the success of calls to the ecrecover and identity precompiles going unchecked, which OSV-Scanner names by its other ID, GHSA-vgf2-gvx8-xwc3 | **Accepted, as not applying.** The first is in named locks in Vyper 0.2.15 to 0.3.0 only, and 0.4.3's `@nonreentrant` is one lock for the whole contract. For the second, the payroll's runtime bytecode has exactly four call instructions, as [calls.txt](security/calls.txt) records: two `STATICCALL`s, which read its own balance of the token before and after a deposit, and two `CALL`s, the token's `transferFrom` and `transfer`. It copies memory with `MCOPY` instead of the identity precompile, and never recovers a signature. pip-audit and OSV-Scanner ignore both by ID, with the reason, in `scripts/security.sh` and `osv-scanner.toml` |
| A-1 | Review | The proofs' scope read "every opening time, delay, cliff and later time", without the widths that bound them, or that the four streams are fixed | **Fixed.** The README, this report and the proofs' header give the widths, below 2^40 seconds for the opening time, 2^32 for the delay and 2^64 for the cliff and later time, and call the streams fixed |
| A-2 | Review | The proved properties hold the payroll to its own views, `withdrawable()` and `earned()`, so they don't show that what it earns follows the specification | **Fixed.** The README and this report say so, and that this rests on the Hypothesis tests, Echidna and Medusa, not on a proof |
| A-3 | Review | The report's finishing date and the review's section were still to be filled | **Fixed.** Both are filled, after the review's re-check |
| A-4 | Review | Re-entrancy was tested only by a token calling `withdraw` from inside `cancel`'s payment, and the planted bugs dropped only `withdraw`'s lock | **Fixed.** The hostile token can now call back with any call, from a payment out or in. A test has it call each of the five functions that change a stream from inside `withdraw`'s payment and `top_up`'s, as the stream's employer and worker, so only the lock stands in its way: each is refused, only the outer call takes effect, and each goes through on its own. Five planted bugs drop each function's lock in turn, and the test finds each |
| A-5 | Review | Medusa's `failOnArithmeticUnderflow` and `failOnDivideByZero` were off, so a check in the harness whose arithmetic underflowed, such as a balance that fell where the model says it rises, would only revert its call | **Fixed.** Both are on, so such a check fails the run |
| A-6 | Review | CI pins crytic-compile 0.4.2 and solc-select 1.2.0, but not the packages they install with them | **Accepted.** They only compile the harness for the fuzzers, in CI, and nothing they install reaches the payroll, its tests or a release |
| C-1 | Coverage | titanoboa's coverage plugin matches its own file with a forward slash, so on Windows it measures nothing | **Worked around.** It's measured on Linux, in CI, where it works. Only line coverage is reported: the plugin's branch figures can't be relied on, as it never sees an `if` fall through to a line it has already counted |

Every finding was fixed or explained, and the tests were run again afterwards. All pass.

## The independent review

An agent with no part in writing the payroll reviewed it on commit 2c893a7. It read the contract, every test, four of the five harness files, all but the generated `PayrollCode.sol`, the scripts `properties.sh`, `mutants.py`, which plants the bugs, `security.sh` and `calls.py`, CI, and the recorded outputs, and ran the Python tests on Windows, where 47 passed. It ran neither hevm, Echidna nor Medusa, whose results it took from the outputs here, and it had no network, so it checked neither the CI runs this report names, nor the digests of the tools CI downloads, nor the commits its actions are pinned to.

It found no defect in the payroll: in what a stream earns, which multiplies only while the product stays under the funds times 10^18; in cancelling, which fixes what's been earned; in a stream that doesn't exist; in top ups and batches; or in the lock, who may act, and the events. It found no false claim, though its notes A-1 and A-2 found the proofs' scope worded too broadly. Its verdict was **approve**, with six notes, A-1 to A-6 in the findings above, on the documents, the tests and CI. Commit 77583e6 dealt with each, and 0ad8db1 recorded that commit's CI outputs.

The reviewer re-checked 0ad8db1, ran the tests again on Windows, where 56 passed, and asked for three corrections: this report's counts of tests and of planted bugs, which still said 47 and 18, and this section and the report's finishing date, still to be filled. The commit after 0ad8db1 made them. The reviewer approved commit 79de5fe.

## How the payroll keeps its promises

- **What's earned is worked out, not added up.** `_earned()` compares the seconds since the start with how long the funds last, rounded up, before it multiplies: past that, the stream has earned all its funds, and before it, the product of the rate and the seconds is less than the funds times 10^18, so it can't overflow. Rounding happens once, on the total, so it never builds up, and always down, so a stream never pays more than its rate says.
- **The bounds keep every sum in range.** A stream holds at most 2^128 − 1 units, so its funds times 10^18 fit in 256 bits, and a start or cliff is at most 2^64 − 1 seconds, so adding them can't overflow. A batch of 100 such amounts can't overflow either. Vyper checks every operation anyway, and reverts rather than wrapping.
- **Cancelling pays nobody but the employer.** The worker's earned pay stays in the payroll, recorded as the stream's funds, for them to withdraw when they like. So a worker the token won't pay can't stop the employer cancelling, and nothing the employer does takes back pay that's been earned.
- **Only the employer and the worker.** Only a stream's employer can top it up or cancel it, and only its worker can withdraw from it, which is checked before anything else.
- **Effects before calls, and a lock.** Every function that changes a stream records the change before it calls the token, and each holds the payroll's re-entrancy lock, kept in transient storage. A token that calls back in is refused: the tests have one call each of these functions from inside a payment out and a payment in.
- **The token must deliver what's sent.** A deposit's amount is checked against the payroll's balance before and after, so a token that takes a fee is refused, and the payroll never holds less than it owes. A token that answers false is refused, and one that answers nothing is taken as having succeeded, as it would have reverted otherwise.
- **No owner.** Nothing can be paused, changed or taken by anyone but an employer and their workers, and only as the streams allow.

## The compiled bytecode

`harness/PayrollHarness.sol` deploys the payroll's bytecode, as the pinned Vyper compiles it, with a plain ERC-20 token. Its reference model, `expected()`, works out what a stream has earned from the specification, its own way: nothing before the cliff, then the rate times the seconds since the start, over 10^18 and rounded down, up to the funds.

`harness/PayrollProofs.sol` holds six properties of it. hevm proves three, for each of four fixed streams, opened at any time below 2^40 seconds, after any delay below 2^32 seconds, with any cliff and at any later time below 2^64 seconds, the widths the proofs give them. The four are the least rate there is, 10^-18 of a unit a second, with the least funds; 3,000 units of a 6-decimal token a month; a unit a second with the most a stream can hold; and the most rate there is. Each also shows that opening such a stream is never refused.

- A withdrawal pays the worker exactly what `withdrawable()` said, and leaves nothing more to withdraw.
- Cancelling goes through, returns to the employer exactly what the worker hasn't earned, as `earned()` said, and keeps the rest in the stream for the worker.
- A batch that names one stream twice and another once adds exactly each amount to its stream, for any amounts, and takes exactly their total from the employer, or, if either stream would hold too much, is refused whole.

These hold the payroll to its own views and the token's balances: they show it pays and returns exactly what `withdrawable()` and `earned()` say, not that those say what the specification does. That `earned()` follows the specification is the first of the properties hevm can't settle, so it rests on the Hypothesis tests, Echidna and Medusa, which compare it with a model at every rate and funds they try, not on a proof.

hevm can't settle the other three, findings H-2 and H-3: that a stream earns what `expected()` says, that every unit goes to the worker or back to the employer, and that no one else can act on a stream. They're kept as `unproven_` properties, and the fuzzers and the Python tests check each. The proofs' output is in [hevm.txt](security/hevm.txt), and the runs of all six in [hevm-unproven.txt](security/hevm-unproven.txt).

`scripts/harness.py` writes the bytecode into `harness/PayrollCode.sol`, and CI fails if it doesn't match the contract.

## Fuzzing

`harness/PayrollFuzz.sol` is a stateful model of the payroll: two employers pay two workers in up to eight streams, while the fuzzer moves the clock on, up to 30 days at a time. Each call opens a stream, tops one up, tops up a batch of one to four of an employer's streams, which may name one more than once, withdraws, cancels, or has someone other than the employer or the worker try to act on a stream. It asserts that the payroll did exactly what the model says, to the unit: who was paid what, and what was refused. Then it checks every stream: that what it has earned is what `expected()` gives, never goes down, and lies between what's been withdrawn and what's been funded; that its terms are stored as they were opened; that it runs out at the first second its funds are all earned; and that the payroll holds exactly what it owes, which is all that's been paid in less all that's been paid out.

Medusa fails the run on an assertion, and on any overflow, underflow or division by zero in the harness, so a check can't pass by reverting. Every division and modulo in the harness is by a constant or guarded, so only a broken check can trip them.

The fuzzer's rates are of four kinds: up to a million units a second, under one, any at all, and one that pays the funds out over up to a year. Its funds are up to 10^24 units, or, one time in eight, close to the most a stream can hold, so that top ups are refused for being too much.

| Tool | Calls | Result |
|---|---|---|
| Echidna 2.4.0 | 100,020, in sequences of up to 30 calls | No assertion broken |
| Medusa 1.5.1 | 205,042, with 4 workers and its own corpus | No assertion broken, nor any overflow, underflow or division by zero in the harness |
| Echidna 2.4.0, on the canary, `PayrollReach` | 50,040 | All eleven states reached |
| Hypothesis | In the Python tests: 300 examples of what a stream earns, and 60 runs of up to 40 steps of the stateful model | No property broken |

The canary asserts, for each of eleven states, that the run never reached it: a stream that starts later, a worker paid, pay held back by a cliff, a stream run dry, a top up of a dry stream, a batch of three or more, a stream cancelled partway, a top up or cancel refused because the stream is cancelled, a top up refused for being too much, a batch refused, and someone other than the employer or worker refused. Each assertion must break, or the run would prove little about that state. The outputs are in [echidna.txt](security/echidna.txt), [medusa.txt](security/medusa.txt) and [reach.txt](security/reach.txt).

## Planted bugs

Tests that pass prove little unless they'd fail on a bug, so `scripts/mutants.py` plants 22, one at a time, in copies of the payroll, and runs the tests against each. Every one was found, as [mutants.txt](security/mutants.txt) records, with the first test to fail:

| Bug planted | Found by |
|---|---|
| Pays from the start, through the cliff | `test_nothing_is_earned_before_the_cliff` |
| Rounds what's earned up | `test_a_worker_earns_exactly_the_seconds_elapsed` |
| Rounds how long the funds last down | `test_funds_last_until_runs_out_and_no_longer` |
| Works out what's earned past the funds running out | `test_funds_last_until_runs_out_and_no_longer` |
| Returns to the employer, on cancelling, what the worker has earned | `test_a_worker_the_token_blocks_can_t_stop_the_employer_cancelling` |
| Lets a stream be cancelled again | `test_a_stream_can_t_be_cancelled_twice` |
| Lets anyone withdraw a worker's pay | `test_only_the_worker_can_withdraw` |
| Lets anyone cancel a stream | `test_only_the_employer_can_cancel` |
| Lets anyone top up a stream | `test_a_batch_with_someone_else_s_stream_changes_nothing` |
| Lets a cancelled stream be topped up | `test_a_cancelled_stream_can_t_be_topped_up` |
| Refuses a top up to exactly the most a stream can hold | `test_a_top_up_must_add_something_and_not_too_much` |
| Lets a stream start in the past | `test_opening_refuses`, with a start in the past |
| Takes only a batch's first amount | `test_a_whole_payroll_is_topped_up_with_one_transfer` |
| Records only the latest withdrawal | `test_rounding_never_builds_up` |
| Accepts a token that delivers less than it's sent | `test_a_token_that_takes_a_fee_is_refused` |
| Ignores a token's refusal to pay out | `test_a_token_that_returns_false_is_refused` |
| Drops the lock on `open` | `test_a_token_that_calls_back_in_is_kept_out`, calling `open` from inside `withdraw` |
| Drops the lock on `top_up` | `test_a_token_that_calls_back_in_is_kept_out`, calling `top_up` from inside `withdraw` |
| Drops the lock on `top_up_many` | `test_a_token_that_calls_back_in_is_kept_out`, calling `top_up_many` from inside `withdraw` |
| Drops the lock on `withdraw` | `test_a_token_that_calls_back_in_is_kept_out`, calling `open` from inside `withdraw` |
| Drops the lock on `cancel` | `test_a_token_that_calls_back_in_is_kept_out`, calling `cancel` from inside `withdraw` |
| Says a cancelled stream runs out when its funds would have | `test_cancelling_before_the_start_returns_everything` |

The copies are made in a temporary directory, and nothing of them is kept in the repository.

## What isn't covered

- **Slither isn't run,** as finding S-1 explains.
- **Three of hevm's six properties aren't proved,** as findings H-2 and H-3 explain. The fuzzers and the Python tests check them, which shows they held in every case tried, not in every case.
- **CodeQL is skipped** while the repository is private.
- **The token is trusted.** The tests use a plain token and five hostile ones, and the fork uses Circle's test USDC, but a token that can freeze accounts or be paused, as USDC can, can stop a worker being paid, and that's outside what the payroll can check.
- **No deployment.** The payroll runs on Base Sepolia's state only on a fork, in the example, and on Base's nodes only by `eth_call`. It hasn't been deployed to a network.

## Running the analysis

```bash
uv run pytest --cov=                     # the tests, with coverage of the payroll
uv run python scripts/mutants.py         # the tests against the 22 planted bugs
uv run python scripts/harness.py --check # the harness has the current bytecode
bash scripts/gas.sh --check              # the gas figures, with anvil and cast
bash scripts/properties.sh               # hevm, Echidna, Medusa and the canary, on Linux or in WSL
bash scripts/security.sh                 # the compiler's checks, the payroll's calls, pip-audit, OSV-Scanner and gitleaks
```

Each writes its output to [docs/security/](security/), without this machine's paths. CI runs all of it but the planted bugs on every change.
