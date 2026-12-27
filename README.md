# Bitcoin Transaction Structure Parser

> P55 · part of the [shux187/PROJECTz](https://github.com/shux187/PROJECTz) engineering portfolio · branch `p55-bitcoin-tx-parser`

`btctx` is a Go library and command-line tool that takes a raw Bitcoin transaction, legacy or SegWit, and explains its structure: its ids, size and weight, each input and output, script types and addresses, and its lock times. It parses exactly as Bitcoin Core does, byte for byte, and applies Core's checks that need no chain. It's tested against btcd, an independent Go implementation of Bitcoin, on thousands of random transactions, and against real mainnet transactions, including the genesis block's coinbase and the first spend of a Taproot output. It reads transactions and never signs or sends anything.

[![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p55-bitcoin-tx-parser)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap55-bitcoin-tx-parser)
[![Go 1.27](https://img.shields.io/badge/Go-1.27-00ADD8?logo=go&logoColor=white)](go.mod)
[![Coverage 95%](https://img.shields.io/badge/coverage-95.6%25-brightgreen)](#testing)
[![gosec](https://img.shields.io/badge/gosec-0_issues-success)](docs/security-report.md)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Features

- **Bitcoin Core's parsing, exactly.** Its `UnserializeTransaction` rules: the SegWit marker and flag, the legacy form with no inputs, the refusal of a witness flag with only empty witnesses and of unknown flags, and lengths that must use their shortest encoding.
- **Hostile input can't exhaust memory.** No count is believed beyond what the remaining bytes could hold, so a few bytes can't make it set aside gigabytes, and every error says at which byte it was found.
- **Identifiers and sizes:** the txid and wtxid, shown in Bitcoin's reversed byte order, the size with and without witnesses, the BIP 141 weight, and the virtual size fees are paid on.
- **Core's validity checks** that need no chain, each refused with Core's own reason: no inputs or outputs, too large for a block, negative or over-21-million amounts, duplicate inputs, coinbase script length, and null outpoints.
- **Scripts:** every type Core's `Solver` recognises, from P2PKH to Taproot and pay-to-anchor, including bare multisig as Core matches it now, and disassembly in Core's own format.
- **Addresses** for mainnet, testnet, signet and regtest, with Base58Check and Bech32 and Bech32m written from scratch.
- **Lock times:** an absolute lock time as a block height or a date, whether it's enforced, replace-by-fee signalling (BIP 125), and each input's relative lock time (BIP 68).
- **A command-line tool** that reads hex from an argument, a file or standard input, and prints text or JSON.

## Architecture

```mermaid
flowchart LR
    hex[hex text] --> cli[cmd/btctx]
    cli --> parse[Parse: reader.go, tx.go]
    parse --> tx[Tx]
    tx --> check[Check: check.go]
    tx --> ids[TxID, WTxID, weight]
    tx --> script[Classify and Asm: script.go]
    script --> addr[Address: address.go]
    tx --> lock[Lock times: locktime.go]
    check & ids & addr & lock --> describe[Describe: describe.go]
    describe --> out[text or JSON]
```

| File | What it does |
|---|---|
| `reader.go` | Reads Bitcoin's serialization within bounds: CompactSize lengths, refused if not minimal, and counts bounded by the data left |
| `tx.go` | `Parse`, following Core's `UnserializeTransaction`, then serialization, txid, wtxid, size and weight |
| `check.go` | `Check`, following Core's `CheckTransaction` |
| `script.go` | `Tokenize`, `Asm`, and `Classify`, following Core's `Solver`, `MatchMultisig` and `ScriptToAsmStr` |
| `address.go` | Base58Check, Bech32 and Bech32m, and each network's prefixes |
| `locktime.go` | Absolute and relative lock times, and replace-by-fee signalling |
| `describe.go` | Everything above, gathered for printing |
| `cmd/btctx` | The command-line tool |

The library has no dependencies outside Go's standard library. btcd is used only by the tests, as an independent reference.

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Language | Go | 1.27.4 |
| Reference implementation, in tests only | btcd's `wire`, `chainhash` and `address` modules | v2.0.2, v2.0.0, v2.0.1 |
| Lint, with staticcheck and gosec | golangci-lint | 2.15.0 |
| Security analysis | gosec, standalone | 2.30.0 |
| Known vulnerabilities in dependencies | govulncheck, through Go's govulncheck-action in CI, and OSV-Scanner | 1.9.0 locally, 2.7.1 |
| Secrets in the repository | gitleaks | 8.30.1 |
| Fuzzing | Go's built-in fuzzing | 1.27.4 |
| Static analysis in CI | CodeQL, skipped while the repository is private | GitHub's current version |
| CI | GitHub Actions on Linux | |

## Prerequisites

- Go 1.27.4 or later.
- For the security tools only: golangci-lint 2.15.0, gosec 2.30.0, govulncheck 1.9.0, OSV-Scanner 2.7.1 and gitleaks 8.30.1. CI installs golangci-lint, gosec, OSV-Scanner and gitleaks from their official releases, each checked against its published digest, and runs govulncheck through Go's own govulncheck-action. govulncheck installs with `go install golang.org/x/vuln/cmd/govulncheck@v1.9.0`.
- For refreshing the mainnet fixtures only: Python 3, and internet access to Blockstream's public API.

## Installation

```bash
git clone -b p55-bitcoin-tx-parser --single-branch https://github.com/shux187/PROJECTz.git btctx
cd btctx
go build -o btctx ./cmd/btctx
```

## Configuration

There's nothing to configure: no environment variables, files or secrets. The tool's only settings are its flags.

| Flag | Default | Description |
|---|---|---|
| `--json` | off | Print JSON instead of text |
| `--network` | `mainnet` | The network for addresses: `mainnet`, `testnet`, `signet` or `regtest` |
| `--file` | | Read the hex from this file, instead of the argument or standard input |

## Usage

The first spend of a Taproot output, one of the test fixtures:

```bash
./btctx 01000000000101d1f1c1f8cdf6759167b90f52c9ad358a369f95284e841d7a2536cef31c0549580100000000fdffffff020000000000000000316a2f49206c696b65205363686e6f7272207369677320616e6420492063616e6e6f74206c69652e204062697462756734329e06010000000000225120a37c3903c8d0db6512e2b40b0dffa05e5a3ab73603ce8c9c4b7771e5412328f90140a60c383f71bac0ec919b1d7dbc3eb72dd56e7aa99583615564f9f99b8ae4e837b758773a5b2e4c51348854c8389f008e05029db7f464a5ff2e01d5e6e626174affd30a00
```

```text
txid      33e794d097969002ee05d336686fc03c9e15a597c1b9827669460fac98799036
wtxid     af2fdc4c54270adfb2a65987a79ed2f0e771a779ea48bb0ef06095b48395f74d
version   1
size      220 bytes (152 without witnesses), weight 676, vsize 169
segwit    yes, coinbase no, signals RBF yes
locktime  not before block 709631
check     ok

inputs (1)
  #0  5849051cf3ce36257a1d844e28959f368a35adc9520fb9679175f6cdf8c1f1d1:1
      witness 0  a60c383f71bac0ec919b1d7dbc3eb72dd56e7aa99583615564f9f99b8ae4e837b758773a5b2e4c51348854c8389f008e05029db7f464a5ff2e01d5e6e626174a
      sequence   0xfffffffd, relative lock none

outputs (2), 0.00067230 BTC in all
  #0  0.00000000 BTC  nulldata
      OP_RETURN 49206c696b65205363686e6f7272207369677320616e6420492063616e6e6f74206c69652e20406269746275673432
  #1  0.00067230 BTC  witness_v1_taproot  bc1p5d7rjq7g6rdk2yhzks9smlaqtedr4dekq08ge8ztwac72sfr9rusxg3297
      1 a37c3903c8d0db6512e2b40b0dffa05e5a3ab73603ce8c9c4b7771e5412328f9
```

Other ways to run it:

```bash
./btctx --json HEX                 # JSON, for other programs
./btctx --network testnet HEX      # testnet addresses
./btctx --file tx.hex              # hex in a file, split across lines if you like
echo HEX | ./btctx                 # hex on standard input
```

It exits with 0 once it has parsed the transaction, even if `check` reports a broken rule, which it prints. It exits with 1 if the input can't be read or isn't a transaction, and 2 for a usage error.

## API documentation

The package is `github.com/shux187/btctx`. The main functions and methods:

| Function or method | What it does |
|---|---|
| `Parse(raw []byte) (*Tx, error)` | Decodes a transaction, refusing anything Bitcoin Core wouldn't decode. Errors wrap sentinels such as `ErrTruncated` and `ErrNonCanonicalCompactSize`, for `errors.Is` |
| `(*Tx).Check() error` | Core's context-free checks, returning `ErrNoInputs`, `ErrOversize` and the like |
| `(*Tx).TxID()`, `WTxID()` | The ids, as a `Hash`, whose `String` gives Bitcoin's reversed hex |
| `(*Tx).Size()`, `StrippedSize()`, `Weight()`, `VSize()` | Sizes, as BIP 141 defines them |
| `(*Tx).Serialize()`, `SerializeNoWitness()` | Encodes the transaction again, with or without witnesses |
| `Classify(script []byte) (ScriptType, [][]byte)` | An output script's type, as Core names it, and the hash, key or program it pays to. For bare multisig it gives the required signatures and the keys, without the key count Core's `Solver` also lists |
| `Address(script []byte, net Network) string` | The address a script pays to, or `""` if it has none |
| `Asm(script []byte) string` | Disassembly in Core's format |
| `(*Tx).DescribeLockTime()`, `SignalsRBF()`, `RelativeLockOf(version, sequence)` | Lock times and replace-by-fee |
| `(*Tx).Describe(net Network) Description` | Everything above, as a struct ready for JSON |

Run `go doc github.com/shux187/btctx` for the full list.

## Testing

```bash
go vet ./...
go test -race ./...
go test -coverprofile=cover.out ./... && go tool cover -func=cover.out
go test -run='^$' -fuzz='^FuzzParse$' -fuzztime=2m .
bash scripts/security.sh
```

There are 44 tests, and all pass, with the race detector. Statement coverage is 95.6%, and CI fails below 90%.

- **Against btcd:** 2,000 random transactions, half with witnesses, with lengths that cross CompactSize's 1-, 3- and 5-byte widths, are built and serialized by btcd, then parsed here. Every field, both ids, both sizes and the serialization must match btcd exactly.
- **Against Bitcoin itself:** 9 real mainnet transactions from Blockstream's API, in 14 named roles, the genesis coinbase, the pizza payment and the first Taproot spend among them, plus samples from block 900,000 of every common output type. Their ids, sizes, weights, output values, types and addresses must match what Blockstream's Esplora reports, and btcd must agree on their ids. `scripts/fetch-fixtures.py` fetches them again.
- **Addresses:** 500 random hashes and programs on each of mainnet, testnet, signet and regtest, encoded as P2PKH, P2SH, P2WPKH, P2WSH and P2TR, must match btcd's address package, and every future witness version must match its Bech32m.
- **Bitcoin Core's rules,** each with its edge cases: non-minimal CompactSizes, truncation at every byte, trailing data, superfluous witnesses, unknown flags, a legacy transaction with no inputs, every `CheckTransaction` rule and its boundaries, the consensus constants' exact values, and 32 script classification cases, from hybrid keys to a 17-of-17 multisig. The 9-byte CompactSize width is tested on its own.
- **Where btcd and Core differ,** the tests record it: btcd refuses a legacy transaction with no inputs that Core reads, and leaves trailing data unread where Core's `decoderawtransaction` refuses it.
- **Fuzzing:** three targets, run for two minutes each, about 4.5 million inputs in all, with no failure. Anything `Parse` accepts must serialize back to exactly the same bytes, and agree with btcd on both ids wherever btcd accepts it too. The script and CompactSize targets check this package's own consistency and that it never panics, as there's no reference to compare them with.
- **The command-line tool:** text and JSON output on real transactions, standard input, files, networks, and every error and exit code.

## Security considerations

- **All input is untrusted.** Every length is checked against the data left before anything is read or allocated, so a malformed or hostile transaction gives an error, never a panic or a huge allocation. Fuzzing found none in about 4.5 million inputs. Memory still grows with the input: at worst, a witness of one-byte items takes about 24 times the input's size. The library leaves that limit to its caller, and the tool refuses any input larger than a transaction could be, which bounds it.
- **It only reads.** There are no keys, signatures, network calls or files written. It doesn't check signatures or scripts' execution, which need the spent outputs, so `check ok` means only that the transaction's structure is valid, not that it can be mined.
- **The security tools run in CI and before release:** golangci-lint with staticcheck and gosec, gosec standalone, govulncheck, OSV-Scanner and gitleaks, all passing. [docs/security-report.md](docs/security-report.md) reviews what they reported and what was done.
- **Dependencies:** the library has none outside Go's standard library. btcd and its dependencies are used only in tests. OSV-Scanner found an advisory in `golang.org/x/crypto`, which btcd pulls in, about its deprecated `openpgp` package, which nothing here uses. It was upgraded to v0.59.0, which has the fix.
- **Audit status:** this has tests against two independent references, fuzzing, static analysis and an independent review. It hasn't had a professional security audit.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- **No script execution or signature checks.** Those need the outputs being spent, and are what a full node does.
- **No fees.** A fee is the inputs' value minus the outputs', and the inputs' values aren't in the transaction.
- **ScriptSig disassembly doesn't decode signature hash types,** which Core's `decoderawtransaction` shows as `[ALL]` and the like.
- **One transaction at a time,** not blocks or PSBTs.
- **The fixtures are a sample.** They cover every common type, not every transaction ever mined.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p55-bitcoin-tx-parser`.

## License

[MIT](LICENSE)
