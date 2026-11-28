# Security analysis: ammlens

The security analysis of the `ammlens` library and command at release `p105-v1.0.0`, made on 2026-11-28 with the tools below. It records what they reported and what was done about each finding. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

Every tool comes from the [portfolio's plan](https://github.com/shux187/projects/blob/main/docs/04-web3-plan.md#security-testing), which allows only maintained tools, and each one's version is pinned in CI. The module's one direct dependency is `xrpl-go` 0.3.1, which signs votes.

## What's at risk

Money, through decisions made on a quote. `ammlens` itself only reads, apart from one transaction, a fee vote. The threats are:

- **A quote that's wrong in the trader's favour,** so that a trade, deposit or withdrawal made on it gets less than expected, or a provider misjudges a position.
- **A vote predicted wrongly,** or sent for an account other than the voter's, or with a fee the voter didn't choose.
- **A seed leaking,** through the command, an error or the network.
- **A hostile or broken server** sending malformed or enormous answers, or an answer about another pool or account.

## Summary

| Tool | What it does | Result |
|---|---|---|
| golangci-lint 2.15.0 | The standard linters, staticcheck among them, with gosec, errorlint, gocritic, misspell, nolintlint and unconvert, on the integration tests too | No findings, after the fixes below |
| gosec 2.30.0 | Go security analysis | No findings, after the fixes and annotations below |
| govulncheck 1.9.0 | Known vulnerabilities in code the program can reach, Go's standard library included | None |
| OSV-Scanner 2.7.1 | Known vulnerabilities in any dependency | None, in 9 packages |
| gitleaks 8.30.1 | Secrets in every commit on the branch, and in the files | None |
| Go fuzzing | Random input to the value parser, and random pools and amounts against the swap formulas | 1,059,921 inputs over two targets, a minute each, and no failure |
| Race detector | Every test, run with `-race` | No race |
| Integration tests | Every quote made on `xrpld` 3.4.1 with Mainnet's amendments, and compared with what the ledger did | All pass, to the drop |

Statement coverage of the library and the command, with every test against `xrpld`, is 87.5%. CI fails below 85%. The tools' outputs are in [docs/security/](security/).

## Findings and what was done

| ID | Source | Finding | What was done |
|---|---|---|---|
| L-1 | errorlint | Two errors were formatted with `%v` from an error that could be nil: an amount object naming XRP, and a vote whose fee came out of range. Each would have said `<nil>` instead of what was wrong | **Fixed.** Each case has its own message, and a real error is wrapped with `%w` |
| L-2 | ineffassign | `Root2` gave a variable a first value it never read | **Fixed** |
| L-3 | staticcheck QF1001 | A test's condition read more simply by De Morgan's law | **Fixed** |
| G-1 | gosec G115 | Seven integer conversions: a mantissa to `int64` and an `int64` to its magnitude, twice each, whole drops to `int64`, twice, and a test's random fee to `uint16` | **Annotated.** Each is safe by construction, and its `#nosec` says why: a mantissa is at most 10^16-1, drops are checked against `math.MaxInt64` before the conversion, the magnitude of `math.MinInt64` is worked out without overflow, and the fee is at most 1,000 |
| G-2 | gosec G704, G304, G404 | HTTP requests to a URL from a variable, the example's seed file opened by a path from a variable, and `math/rand` in tests | **Annotated.** The operator names the server and the file, and a test's inputs needn't be secret, with a fixed seed so they repeat |
| T-1 | Integration tests | A swap too small to deliver anything was quoted as delivering 0. A payment of 0 is malformed, so the quote was no use | **Fixed.** `SwapIn` returns `ErrTooSmall`. An integration test shows the ledger also delivers nothing for it, with `tecPATH_DRY`, and leaves the pool unchanged |
| T-2 | Property tests | Over random pools, a quote can favour the trader by less than one part in 10^15 of a pool's balance. `Number`'s division drops its remainder before it rounds, so even a step rounded upward can land a little below the exact value | **Explained, and kept.** It's xrpld's own arithmetic, reproduced, and a quote that rounded differently wouldn't be the ledger's. The tests check every quote is within that bound, and the README says so |
| R-1 | Review | Decoding an address of 35 characters that's too large to be one would have panicked, making a slice of negative length | **Fixed** before the first commit. It's refused as not an address, and a test covers it |
| A-1 | Audit | **Medium.** A vote paid whatever transaction fee the server suggested. A hostile server, or one reached over plain HTTP, could make a vote cost up to the voter's whole balance | **Fixed.** A vote pays at most `Ledger.MaxFee`, 0.1 XRP unless the caller says otherwise, and fails rather than pay more. A fee that isn't a whole number of drops is refused too. Tested |
| A-2 | Audit | **Medium, in the README.** It said fuzzing checked deposits and withdrawals too, where only swaps are fuzzed | **Fixed.** It says fuzzing checks swaps. The property test covers deposits and withdrawals |
| A-3 | Audit | **Low.** On a pool whose token balance is too small for the ledger to hold, a swap out could cost nothing, and working out its price would have divided by zero. Only a hostile `amm_info` could give such a pool | **Fixed.** Such a swap is refused as too small, and the swap fuzz target now covers the whole range of token values |
| A-4 | Audit | **Low.** An address with extra leading r's decodes to the same account and passed the checksum | **Fixed.** Only the form the ledger writes is accepted. Tested |
| A-5 | Audit | **Low, in this report.** It said the withdrawals compared the provider's LP tokens, and counted six conversions where there are seven | **Fixed** |
| A-7 | Fuzzing | **Medium.** Once the swap fuzz target covered every token value, it managed only 284 inputs in a minute. Turning a zero token amount into a fraction raised ten to the power of zero's exponent, which is meaningless, and -2^31. So printing or valuing any zero token amount, such as a position with nothing deposited of one asset, would have hung and exhausted memory | **Fixed.** Zero is handled first, and a test writes and values zero amounts. The fuzz target is back to its usual speed |
| A-6 | Audit | **Info.** The fee for the auction slot's authorized accounts wasn't the discounted one, as it is on the ledger | **Fixed.** `FeeFor` gives them the discounted fee too. The discounted fee is tested against `amm_info`'s answer, not on the ledger |

Every finding was fixed or explained, and the tests were run again afterwards. All pass.

## How the arithmetic is checked

The quotes are only worth having if they're the ledger's own, so each is checked against the ledger itself, not against a model of it. The integration tests make an AMM on `xrpld` 3.4.1, with Mainnet's 98 amendments, fixAMMv1_1 and fixAMMv1_3 among them, and for each quote:

- **Swaps:** they send the payment, and compare the delivered amount with the quote, and the pool's new balances with the old plus and minus the quote, added as the ledger adds amounts to a 16-digit balance. That's 11 swaps in and 8 out, both ways between XRP and a token, from one drop to a quarter of the pool.
- **Deposits and withdrawals of one asset:** they send the transaction, and compare the pool's balance and its LP tokens the same way, and for deposits the provider's LP tokens too. That's 6 of each.
- **Votes:** each is predicted from the pool's vote slots and every voter's LP tokens, then cast, and the fee the ledger sets compared. That's 65 votes, a full set of eight slots and their replacement included.

`Number` itself is ported from xrpld 3.4.1's source line by line, quirks included, such as subtraction rounded down taking one from the mantissa and shifting in a zero. Its own tests check each rounding mode against values worked out by hand from that source.

## The votes

- **Signed here, never by the server.** `XRPL_SEED` is read only from the environment, the vote is signed with `xrpl-go`, and only the signed transaction goes to the server.
- **xrpl-go signs with any key.** P104 found that `xrpl-rust` can't sign with about one secp256k1 key in 16. Here, votes from 48 new secp256k1 accounts and 14 Ed25519 ones were all signed and accepted. A failure as common as `xrpl-rust`'s would have shown with about 95% likelihood.
- **Checked after sending.** `vote --send` follows the vote until it's in a validated ledger, and fails unless the ledger set the fee predicted. A vote that's never validated is reported as expired once its last ledger has passed, after one more look.
- **Bounded:** a trading fee over 1% is refused before anything is signed, and so is a transaction fee over `Ledger.MaxFee`, 0.1 XRP unless the caller says otherwise, as the server suggests it.

## Talking to the server

- **Validated ledgers only.** Pools, LP holdings and ledger times are read from the latest validated ledger.
- **Checked answers.** An `amm_info` answer about another pool, or an `account_lines` answer about another account, is refused. So are a trading fee over 1%, amounts that aren't the ledger's forms, token values over 16 significant digits, and an AMM whose LP token isn't its own.
- **Bounded input.** Answers over 8 MiB, and more than 100 pages of trust lines, are refused.
- **The server is trusted to report the pool.** A dishonest server could still misreport balances consistently. Use a server you run or trust.

## Fuzzing

| Target | What it checks | Inputs |
|---|---|---|
| `FuzzParseValue` | Any text, as a token's value: none may panic, and anything accepted writes back to the same number | 642,909 |
| `FuzzSwapsFavourThePool` | Any pool and amount: no quote panics, and none favours the trader by more than the ledger's precision | 417,012 |

The run is in [docs/security/fuzz.txt](security/fuzz.txt). CI runs each target for 60 seconds on every change.

## What isn't covered

- **CodeQL is skipped** while the repository is private.
- **No live network.** Every test runs on a local standalone ledger with Mainnet's amendments.
- **Only what the README's limits allow:** single-asset deposits and withdrawals, direct swaps through the pool alone, and XRP and IOU tokens.

## Running the analysis

```bash
bash scripts/security.sh   # golangci-lint, gosec, govulncheck, OSV-Scanner and gitleaks
bash scripts/fuzz.sh 60    # each fuzz target for 60 seconds
```

Each writes its output to [docs/security/](security/), without this machine's paths. CI runs both on every change, and the integration tests against `xrpld` pinned by digest.
