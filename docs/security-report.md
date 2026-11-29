# Security analysis: treasury

The security analysis of the `treasury` library and command at release `p110-v1.0.0`, made on 2026-11-29 with the tools below. It records what they reported and what was done about each finding. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

Every tool comes from the [portfolio's plan](https://github.com/shux187/projects/blob/main/docs/04-web3-plan.md#security-testing), which allows only maintained tools, and each one's version is pinned in CI.

## What's at risk

A treasury's XRP, and its signers' control of it. The threats are:

- **A payment the quorum didn't agree to:** sent with too little weight, with a signature of something else, or with a signer counted twice or not on the list.
- **A signer misled** into signing a payment other than the one they were shown.
- **A treasury locked:** a signer list whose quorum can't be reached, or set before the master key is disabled.
- **A payment that can't be sent:** two proposals sharing a ticket, or a fee too low for the signers.
- **A seed leaking,** through the command, an error, a proposal file or the network.
- **A hostile or broken server** sending malformed or enormous answers, answers about another account, ledger or transaction, or a huge suggested fee.

## Summary

| Tool | What it does | Result |
|---|---|---|
| Clippy 1.100.0 | Rust's lints, with every warning an error, on the tests, examples and command too | No findings, after the fix below |
| cargo-deny 0.22.0 | Advisories, licences, banned crates and sources, on the feature-resolved build | Passes all four. It warns of eight crates built in two versions, all from dependencies, and that it doesn't encounter the nine `heapless` advisories below |
| cargo-audit 0.23.0 | RustSec advisories, against all 270 crates in `Cargo.lock` | No findings, with the advisories below explained |
| OSV-Scanner 2.7.1 | Known vulnerabilities, in both lock files: 270 and 248 packages | None, with the advisories below explained |
| gitleaks 8.30.1 | Secrets in every commit on the branch, and in the files | None, after the fix below |
| cargo-fuzz 0.13.2 | Random input to the proposal file reader and the signer list reader, and random payments signed | 6,257,477 inputs, 60 seconds a target, with no failure, after the fix below |
| Integration tests | Every rule against `xrpld` 3.4.1, with Mainnet's amendments, each refusal compared with the ledger's | All pass |

Line coverage, with every test against `xrpld`, is 94.0%. CI fails below 85%. The tools' outputs are in [docs/security/](security/).

## Findings and what was done

| ID | Source | Finding | What was done |
|---|---|---|---|
| D-1 | cargo-audit, cargo-deny, OSV-Scanner | RUSTSEC-2026-0543: `chrono` is unmaintained, with no fixed version. `xrpl-rust` needs it | **Accepted,** as in P104. It's an unmaintained notice, not a vulnerability, and this crate uses none of `chrono` itself. It's ignored by ID, with the reason, in `deny.toml`, `.cargo/audit.toml` and `osv-scanner.toml` |
| D-2 | cargo-audit, OSV-Scanner | RUSTSEC-2026-0574 to RUSTSEC-2026-0582: nine advisories for `heapless` 0.8, which `embassy-sync` brings in for `xrpl-rust`'s clients | **Accepted, as not built.** The clients need features this crate doesn't enable. cargo-deny resolves features, and reports each of the nine as not encountered, as its output shows. cargo-audit and OSV-Scanner read the lock file, which lists every optional crate, so they're ignored there by ID, with the reason |
| G-1 | gitleaks | The first run scanned the 100 MB of build output in `target/`, and found two strings that look like keys in compiled crates | **Fixed.** `.gitleaks.toml`, as in P104, leaves out build output and fuzzing data, none of which is committed. Every commit is scanned as well |
| L-1 | Clippy | A test's table of cases had a type too complex to read | **Fixed,** with a type of its own |
| T-1 | Integration tests | xrpld refuses a transaction whose signatures don't check, or are out of order, before it reaches the ledger: as an error from `submit`, not a ledger result. The client reported only the error's code, which says nothing | **Fixed.** The client reports xrpld's reason too, such as "Invalid signature on account" or "Unsorted Signers array", and the tests require it |
| R-1 | Review | `xrpl-rust`'s multi-signing encoder unwraps a signer's account, so it panics on one that isn't an address | **Prevented** before the first test: every address is checked before it's called, and the fuzz targets sign any payment |
| R-2 | Review | `sign` printed the proposal after it had signed it, where the README says before | **Fixed.** It prints the proposal, then signs |
| F-1 | CI | `scripts/fuzz.sh` wrote its summary into `docs/security/` without making the folder, which is only committed at release. In CI every write failed, the fuzzers still passed, and the job succeeded with no summary and nothing uploaded | **Fixed.** The script makes the folder, and fails if it can't write the summary |

Every finding was fixed or explained, and the tests were run again afterwards. All pass.

## How multi-signing is checked

Every rule is checked against `xrpld` 3.4.1 in standalone mode, with Mainnet's amendments. The tests make a treasury with four signers weighing 3, 2, 2 and 1, two with Ed25519 keys and two with secp256k1, a quorum of 5, five tickets, and its master key disabled. Then:

- **Weight:** signatures weighing exactly 5 are accepted, and so are all four. Two weighing 4 are refused here, and the ledger refuses them too, with `tefBAD_QUORUM`, when they're sent anyway.
- **Order:** signatures given in any order are put in order of account ID. Put in reverse by hand, xrpld refuses to send them: "Unsorted Signers array".
- **A changed proposal:** a payment signed and then changed is refused here, and xrpld refuses its signatures: "Invalid signature on account".
- **Tickets:** three payments go in the order of their tickets' last, first and middle. A second payment with a used ticket is refused with `tefNO_TICKET`, and `submit` refuses one whose ticket has gone before it sends.
- **The fee:** a proposal pays the base fee for each signer on the list and one more. A fee for one signer, with two signing, is refused.
- **The list:** a quorum the signers can't reach is refused here, and by the ledger with `temBAD_QUORUM`. With its master key disabled, the treasury can't sign alone: `tefMASTER_DISABLED`.

Each rule `SignerList::check` enforces was first tried on the ledger: a quorum over the total is `temBAD_QUORUM`, a weight of 0 `temBAD_WEIGHT`, the owner or a signer twice `temBAD_SIGNER`, and a quorum of 0 `temMALFORMED`.

## The keys

- **Signed and checked without `xrpl-rust`.** Its signing can't use about one secp256k1 key in 16, and it panics on a malformed key, so `src/keys.rs`, from P104, signs and checks with `secp256k1` and `ed25519-dalek`, at least as strictly as the ledger: one DER encoding per signature, no high S, and Ed25519's strict check.
- **What's signed** is xrpld's multi-signing data: `SMT\0`, the transaction with an empty `SigningPubKey`, and the signer's account ID, encoded by `xrpl-rust`. Its encoder panics on an account that isn't an address, so every address is checked first.
- **A signature names its signer, by its master key.** `check` refuses a key that isn't the named account's own.
- **Seeds stay local.** `XRPL_SEED` is read only from the environment. Nothing derived from it but the public key and the signature goes into a proposal file, and `sign` never touches the network.

## Proposal files

- **Trusted for nothing.** `from_file` checks the transaction again: a Payment of XRP or a TicketCreate, from a valid account, with a ticket, a fee of at most 1 XRP, an empty signing key, and no field but those a signer is shown. The proposal's ID is worked out again, and each signature records the ID it signed.
- **A changed proposal is refused,** saying who signed which proposal, before the ledger would refuse it.
- **Readable by anyone who has it.** A proposal holds no secret, but shows the payment.

## Talking to the server

- **Validated ledgers only.** The treasury, its signer list and its tickets are read from one validated ledger, named by index, and an answer about another account or ledger is refused. So is a transaction's result about another transaction, and a ledger answer that isn't validated, with an index and close time.
- **Bounded input.** Answers over 8 MiB and more than 10 pages of tickets are refused. Redirects aren't followed.
- **The fee is capped.** The server suggests the base fee, and one over 0.1 XRP is refused, so neither the setup nor a proposal pays what a hostile server asks.
- **The server is trusted to report the ledger.** A dishonest server could still misreport consistently. Use a server you run or trust.

## Fuzzing

Each target ran for 60 seconds in CI, from an empty corpus, with cargo-fuzz 0.13.2 on nightly Rust. None failed or panicked.

| Target | What it checks | Inputs |
|---|---|---|
| `proposals` | Any JSON as a proposal file. Reading it never panics, and a file it accepts writes back to the same proposal and signatures, and its signatures are checked without panicking | 2,835,294 |
| `signers` | Any text as a signer, and any JSON as the ledger's signer list. A list that passes `check` can always reach its quorum, and its `SignerListSet` reads back to the same list | 3,367,752 |
| `signing` | Any payment a proposal can hold, signed with a fixed key. The signature checks, and the same signature on another amount, or with one byte changed, is refused | 54,431 |

The `signing` target is slower because each input is a real secp256k1 signature, checked three times. The summary is in [docs/security/fuzz.txt](security/fuzz.txt).

## What isn't covered

- **CodeQL is skipped** while the repository is private.
- **No live network.** Every test runs on a local standalone ledger with Mainnet's amendments.
- **Only what the README's limits allow:** XRP payments and tickets, and master keys only.

## Running the analysis

```bash
bash scripts/security.sh   # Clippy, cargo-deny, cargo-audit, OSV-Scanner and gitleaks
bash scripts/fuzz.sh 60    # each fuzz target for 60 seconds, with a nightly toolchain
```

Each writes its output to [docs/security/](security/), without this machine's paths. CI runs both on every change, and the integration tests against `xrpld` pinned by digest.
