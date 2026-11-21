# Security analysis: btctx

The security analysis of the `btctx` library and its command-line tool at release `p55-v1.0.0`, made on 2026-11-15 with the tools below. It records what they reported and what was done about each finding. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

Every tool here was checked on GitHub as maintained, with releases or development in 2026, as the [portfolio's plan](https://github.com/shux187/projects/blob/main/docs/04-web3-plan.md#security-testing) requires.

## What's at risk

`btctx` parses bytes from anywhere: a transaction a user pastes, or one a program passes in. So the threats are to the program using it, not to any funds:

- **Panics** on malformed input, which would crash a service using the library.
- **Memory exhaustion,** from a length or count that claims far more data than there is.
- **Wrong answers** a user would rely on: a wrong txid, a wrong address, or a transaction called valid when Bitcoin Core would refuse it.

It holds no keys, signs nothing, makes no network calls and writes no files.

## Summary

| Tool | What it does | Result |
|---|---|---|
| golangci-lint 2.15.0 | staticcheck, errcheck, govet, gosec and 7 more linters | No findings, after the fixes below |
| gosec 2.30.0 | Go security analysis | No findings, after the fixes below |
| govulncheck 1.9.0 | Known vulnerabilities in code the program can reach | None |
| OSV-Scanner 2.7.1 | Known vulnerabilities in any dependency | One, in a dependency of a test dependency, fixed by an upgrade |
| gitleaks 8.30.1 | Secrets committed to the repository | One false positive, a public transaction id |
| Go fuzzing | Random inputs to the parser, scripts and lengths | About 4.5 million inputs over three targets, and no failure |
| Differential testing | Compares every result with btcd and with Blockstream's Esplora | 2,000 random and 9 real transactions agree, with two differences from btcd recorded, where this follows Bitcoin Core |

The outputs are in [docs/security/](security/).

## Findings and what was done

| ID | Tool | Finding | What was done |
|---|---|---|---|
| G-1 | golangci-lint (errcheck) | 7 writes in the command-line tool didn't check their errors | **Fixed.** Messages to standard error drop their errors on purpose, as there's nowhere left to report them. The report itself is written through a writer that keeps the first error, and the tool exits with 1 if writing fails |
| G-2 | gosec G115 | `byte(acc>>bits)&31` in Bech32's bit regrouping could overflow | **Fixed, and harmless before.** The mask now comes before the conversion, `byte((acc>>bits)&31)`, so the value is plainly 0 to 31 |
| G-3 | gosec G115 | `uint64(len(script)-i)` in the tokenizer | **Fixed.** The comparison is now done in `int64`, which holds both sides without conversion warnings. `len(script)-i` was never negative |
| G-4 | gosec G115 | `byte(version)` for an unknown witness version | **Fixed.** The version byte is now taken from the script's opcode directly |
| G-5 | gosec G115 | `byte(m)` for a multisig's required signatures | **Annotated.** `m` is checked to be 1 to 20 just before, so it fits. A `#nosec` comment says so |
| G-6 | gosec G115 | `uint64(r.remaining())` and `uint64(minItemSize)` in the count check | **Annotated.** Both are lengths, never negative, and the count is at most `MaxSize`, so the product can't overflow. A `#nosec` comment says so |
| G-7 | gosec G115 | `byte(rng.IntN(256))` in a test | **Fixed.** Now `byte(rng.Uint32() & 0xff)` |
| G-8 | staticcheck ST1023 | A type that could be inferred, in the tool | **Fixed** |
| O-1 | OSV-Scanner | GO-2026-5932 in `golang.org/x/crypto` 0.57.0: its `openpgp` package is unsafe and unmaintained | **Fixed by upgrading to v0.59.0.** It came in through btcd, used only in tests, and nothing here imports `openpgp`, which is why govulncheck, which checks what code can reach, reported nothing |
| L-1 | gitleaks | A "Coinbase access token" in `scripts/fetch-fixtures.py` | **False positive.** It's the public id of a Bitcoin transaction. The three ids on those lines are marked `gitleaks:allow` |

Every finding was fixed or explained, and the library's behaviour didn't change. The tests were run again afterwards, and all pass.

## Parsing as Bitcoin Core does

The parser follows Bitcoin Core's `UnserializeTransaction`, and `Check` its `CheckTransaction`. Where those rules matter for safety:

- **Lengths must be minimal.** A CompactSize that uses more bytes than its value needs is refused, as Core refuses it. Otherwise one transaction could have several encodings with different hashes.
- **Counts are bounded before allocating.** A count larger than `MaxSize`, 33,554,432 as in Core, is refused. So is one larger than the remaining bytes could hold, given each item's smallest size. Core would refuse those too, when the data ran out. This refuses them before allocating anything, which is what stops a few bytes from making it set aside room for a billion inputs.
- **Witnesses must mean something.** A witness flag with every witness empty is refused, as is any flag but `0x01`.
- **Nothing may follow the transaction.** Trailing bytes are refused, as `decoderawtransaction` refuses them.

Where btcd differs, this follows Core, and the tests record each difference: btcd refuses a legacy transaction with no inputs that Core reads, and leaves trailing data unread.

## Fuzzing

[docs/security/fuzz.txt](security/fuzz.txt) has the run. Each target ran for two minutes, with Go 1.27.4's fuzzer:

| Target | What it checks, for every input | Inputs |
|---|---|---|
| `FuzzParse` | No panic. Anything accepted serializes back to exactly the same bytes, and where btcd also accepts it, both ids match btcd's | 1,312,618 |
| `FuzzScript` | No panic. Tokenized instructions cover the whole script, and exactly the script types that should have an address get one | 1,080,485 |
| `FuzzCompactSize` | Every value's encoding decodes back to it | 2,086,827 |

The seeds include all 9 mainnet transactions. CI runs each target for 30 seconds on every change.

## Running the analysis

```bash
bash scripts/security.sh
go test -run='^$' -fuzz='^FuzzParse$' -fuzztime=2m .
```

`scripts/security.sh` runs golangci-lint, gosec, govulncheck, OSV-Scanner and gitleaks, writes each one's output to `docs/security/`, and fails if any reports a problem. CI runs the same tools on every change.
