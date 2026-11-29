# XRPL Weighted Multi-Sign Treasury

> P110 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p110-xrpl-multisig-treasury`

`treasury` runs an XRP Ledger account whose payments need enough weight of signers. Each signer signs on their own machine, with no network. The signatures are combined in the order the ledger requires once their weight meets the quorum, and anyone can then send the payment. Every payment uses a ticket, so one still waiting for signatures never holds up another, and they can be sent in any order. A signer list the ledger would refuse, or one whose quorum can't be reached, is refused before it's sent. So is a proposal changed after anyone signed it, and a set of signatures one weight short. It's a Rust library and a command, tested against a real `xrpld` 3.4.1 with Mainnet's amendments, which agrees with each of those refusals.

[![CI](https://github.com/shux187/projects/actions/workflows/ci.yml/badge.svg?branch=p110-xrpl-multisig-treasury)](https://github.com/shux187/projects/actions/workflows/ci.yml?query=branch%3Ap110-xrpl-multisig-treasury)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Rust 1.100](https://img.shields.io/badge/rust-1.100-DEA584)](Cargo.toml)
[![xrpld 3.4.1](https://img.shields.io/badge/xrpld-3.4.1-23292F)](testdata/xrpld-standalone.cfg)

## Features

- **Weighted signer lists, checked as the ledger checks them:** 1 to 32 signers, none twice, none the treasury itself, each weighing at least 1, and a quorum of at least 1 that all of them together can reach.
- **A treasury only its signers control.** `setup` gives the account its list, makes tickets, and disables its master key, signed with that key one last time.
- **Proposals in files:** a payment of XRP, with a destination tag if it needs one, or more tickets. `propose` gives each a ticket, and a fee covering every signer on the list, and `submit` refuses one whose fee is too low for its signatures. It's identified by the hash of everything signed, and holds nothing else, so a signer sees all they sign.
- **Signed offline.** `sign` reads the file, signs on this machine as xrpld's multi-signing defines, and writes the signature into the file. It never touches the network.
- **Combined in the ledger's order.** `submit` checks every signature against the proposal as it is now, adds up the weight, puts the signatures in order of account ID, and sends the transaction once the quorum is met.
- **Refused before it's sent:**
  - a set of signatures short of the quorum;
  - a signature from someone not on the list, or twice from one signer;
  - any signature of a proposal changed since, saying who signed what;
  - a proposal whose ticket is already used.
- **Tickets, so nothing waits on anything else.** Payments go in any order, and two proposals in one folder never get the same ticket.

## Architecture

```mermaid
flowchart LR
  signer[Each signer, offline] -->|sign| file[(proposal file)]
  propose[propose] -->|treasury, list, tickets, fee| ledger[ledger.rs: client]
  propose --> file
  file --> submit[submit: combine]
  submit --> proposal[proposal.rs: check, weigh, order]
  proposal --> signers[signers.rs: the list and its quorum]
  submit -->|multi-signed blob| ledger
  ledger --> server[(xrpld, JSON-RPC)]
```

| File | What it does |
|---|---|
| [`src/signers.rs`](src/signers.rs) | Signer lists, checked as xrpld checks a SignerListSet, and their weights |
| [`src/proposal.rs`](src/proposal.rs) | Proposals and their files, signing, checking, weighing and combining signatures |
| [`src/tickets.rs`](src/tickets.rs) | Tickets, and which one a new proposal takes |
| [`src/ledger.rs`](src/ledger.rs) | A JSON-RPC client that reads the treasury and sends transactions, and a wallet for its own setup |
| [`src/keys.rs`](src/keys.rs) | Deriving keys, signing and checking signatures |
| [`src/address.rs`](src/address.rs) | Addresses and their account IDs |
| [`src/main.rs`](src/main.rs) | The command |
| [`examples/stage.rs`](examples/stage.rs) | Makes a treasury, its signers and a payee on a standalone server, for the example below |

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Language | Rust, edition 2024 | 1.100.0 |
| Key derivation, addresses and the binary codec | [`xrpl-rust`](https://github.com/sephynox/xrpl-rust), its `core` feature only | 2.0.0-beta.1 |
| Signing and checking signatures | `secp256k1` and `ed25519-dalek` | 0.30.0, 2.2.0 |
| JSON-RPC client | `ureq` | 3.5.2 |
| Command line | `clap` | 4.6.9 |
| Test ledger | `xrpld` in standalone mode, XRPLF's `rippleci/xrpld` image, pinned by digest, with Mainnet's amendments | 3.4.1 |
| Fuzzing | `cargo-fuzz` | 0.13.2 |
| Security | Clippy, cargo-deny, cargo-audit, OSV-Scanner, gitleaks | 1.100.0, 0.22.0, 0.23.0, 2.7.1, 8.30.1 |

Nothing is signed or checked with `xrpl-rust`. Its signing strips every leading zero digit from a private key, so it can't sign with about one secp256k1 key in 16, and it panics on a malformed key. So [`src/keys.rs`](src/keys.rs), from P104, signs and checks with the crates it's built on. `xrpl-rust` encodes the transactions, and its multi-signing encoder panics on an account that isn't an address, so every address is checked before it's called.

## Prerequisites

- Rust 1.100 or later, from [rustup](https://rustup.rs).
- For the integration tests and a local ledger: Docker.
- For a real network: a treasury account and its signers' accounts. Use the XRP Ledger's Testnet or Devnet for trying it out, never an account that holds real XRP.

## Installation

```bash
git clone -b p110-xrpl-multisig-treasury --single-branch https://github.com/shux187/projects.git p110-xrpl-multisig-treasury
cd p110-xrpl-multisig-treasury
cargo build --release --locked   # target/release/treasury
```

A local standalone ledger, for trying it out without any network:

```bash
docker run -d --rm --name xrpld -p 127.0.0.1:5005:5005 \
  -v "$PWD/testdata/xrpld-standalone.cfg:/etc/xrpld/standalone.cfg:ro" \
  rippleci/xrpld@sha256:e77ed5a956a32842929d0a2f2c581cab88e2e72e1d9af7df7330938231364d03 \
  --standalone --start --conf /etc/xrpld/standalone.cfg
```

## Configuration

| Variable | Default | Description |
|---|---|---|
| `XRPL_URL` | `http://127.0.0.1:5005` | The server's JSON-RPC URL, or `--url` |
| `XRPL_SEED` | none | The treasury's seed for `setup`, or a signer's for `sign`. Only ever read from the environment |

`--standalone` closes a ledger after each transaction, for a standalone server. Exit codes: 0 on success, 1 on failure, or when `status` finds the quorum isn't met yet, and 2 for bad usage.

| Command | What it does |
|---|---|
| `setup --signer ADDRESS:WEIGHT ... --quorum N [--tickets N] [--disable-master] [--send]` | Gives the treasury its signer list, makes tickets, and disables its master key, signed with it |
| `show --treasury ADDRESS` | The treasury's balance, signer list, master key and tickets |
| `propose --treasury ADDRESS (--pay XRP --to ADDRESS [--tag N] \| --tickets N) [--ticket N] --out FILE` | Writes a proposal to a new file, with the lowest ticket no proposal beside it has, unless one's given |
| `sign FILE` | Signs the proposal, offline, as the signer whose seed is in `XRPL_SEED` |
| `status FILE` | Each signature's check, and the weight so far against the quorum |
| `submit FILE [--send]` | Combines the signatures, and with `--send`, sends the transaction |

## Usage

A real session on the local standalone ledger, as [scripts/demo.sh](scripts/demo.sh) runs it in CI. `examples/stage.rs` makes a treasury, four signers, two with Ed25519 keys, and a payee. Lines starting `# as` say whose seed is in `XRPL_SEED`, and the demo fails unless the payment one weight short is refused:

```console
$ stage http://127.0.0.1:5005 accounts.seeds
treasury   rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F
alice      rEMYuYXnSUjyHuymFcR2rQPRYtKVycfuQx
bob        rwzzTb6dhDn9TSV95rPnEoavF587toZfhB, with an Ed25519 key
carol      rJ3yvnwfYWmC7Ptv9LvxESyiw8uPtMwdqc
dave       rf1fDsPUEeVLKtC5WYcYSfXU3u2jQ9hETf, with an Ed25519 key
payee      r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w
Their seeds are in accounts.seeds.

# as treasury
$ treasury --standalone setup --signer rEMYuYXnSUjyHuymFcR2rQPRYtKVycfuQx:3 --signer rwzzTb6dhDn9TSV95rPnEoavF587toZfhB:2 --signer rJ3yvnwfYWmC7Ptv9LvxESyiw8uPtMwdqc:2 --signer rf1fDsPUEeVLKtC5WYcYSfXU3u2jQ9hETf:1 --quorum 5 --tickets 3 --disable-master --send
treasury   rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F
1. set the signer list
   {"SignerEntries":[{"SignerEntry":{"Account":"rEMYuYXnSUjyHuymFcR2rQPRYtKVycfuQx","SignerWeight":3}},{"SignerEntry":{"Account":"rwzzTb6dhDn9TSV95rPnEoavF587toZfhB","SignerWeight":2}},{"SignerEntry":{"Account":"rJ3yvnwfYWmC7Ptv9LvxESyiw8uPtMwdqc","SignerWeight":2}},{"SignerEntry":{"Account":"rf1fDsPUEeVLKtC5WYcYSfXU3u2jQ9hETf","SignerWeight":1}}],"SignerQuorum":5,"TransactionType":"SignerListSet"}
2. make tickets
   {"TicketCount":3,"TransactionType":"TicketCreate"}
3. disable the master key
   {"SetFlag":4,"TransactionType":"AccountSet"}
1. validated, 1DD534DF4B9229FE2316B48CBFE3C5EBD88A41F119519303D5751A69D7387167
2. validated, 85834A73D4C7F0E9B8802929B0D089936C13BF307575C55447E7D2CAB43ADBA7
3. validated, F122A4DD6DAE8DEBF1D3162120209D1AA6BE746D0D3EF9F7CB640CB275D35118
treasury   rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F, in ledger 640
balance    999.99997 XRP
quorum     5 of 8
signer     rf1fDsPUEeVLKtC5WYcYSfXU3u2jQ9hETf, weighing 1
signer     rwzzTb6dhDn9TSV95rPnEoavF587toZfhB, weighing 2
signer     rEMYuYXnSUjyHuymFcR2rQPRYtKVycfuQx, weighing 3
signer     rJ3yvnwfYWmC7Ptv9LvxESyiw8uPtMwdqc, weighing 2
master key disabled: only the signers can sign
tickets    634, 635, 636

$ treasury propose --treasury rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F --pay 25 --to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w --out rent.json
proposal   2B1E729BF42EE230B8489030774E241BFB4BA00D2FF9A3481FA5C599A8484B27
           rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F pay 25 XRP to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w, with ticket 634, paying a fee of 0.00005 XRP
written to rent.json
quorum     5 of 8, from 4 signers

$ treasury propose --treasury rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F --pay 4.5 --to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w --tag 42 --out supplies.json
proposal   762B486206148394B4F158E826225232C0204C0E5FF722C9641DA14A141A3D65
           rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F pay 4.5 XRP to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w with destination tag 42, with ticket 635, paying a fee of 0.00005 XRP
written to supplies.json
quorum     5 of 8, from 4 signers

# as bob
$ treasury sign rent.json
proposal   2B1E729BF42EE230B8489030774E241BFB4BA00D2FF9A3481FA5C599A8484B27
           rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F pay 25 XRP to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w, with ticket 634, paying a fee of 0.00005 XRP
signed by  rwzzTb6dhDn9TSV95rPnEoavF587toZfhB

# as carol
$ treasury sign rent.json
proposal   2B1E729BF42EE230B8489030774E241BFB4BA00D2FF9A3481FA5C599A8484B27
           rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F pay 25 XRP to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w, with ticket 634, paying a fee of 0.00005 XRP
signed by  rJ3yvnwfYWmC7Ptv9LvxESyiw8uPtMwdqc

$ treasury --standalone submit rent.json --send
treasury: the signatures weigh 4, short of the quorum of 5
(exit status 1, as it should be)

# as dave
$ treasury sign rent.json
proposal   2B1E729BF42EE230B8489030774E241BFB4BA00D2FF9A3481FA5C599A8484B27
           rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F pay 25 XRP to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w, with ticket 634, paying a fee of 0.00005 XRP
signed by  rf1fDsPUEeVLKtC5WYcYSfXU3u2jQ9hETf

$ treasury status rent.json
proposal   2B1E729BF42EE230B8489030774E241BFB4BA00D2FF9A3481FA5C599A8484B27
           rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F pay 25 XRP to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w, with ticket 634, paying a fee of 0.00005 XRP
signature  rwzzTb6dhDn9TSV95rPnEoavF587toZfhB, weighing 2: valid
signature  rJ3yvnwfYWmC7Ptv9LvxESyiw8uPtMwdqc, weighing 2: valid
signature  rf1fDsPUEeVLKtC5WYcYSfXU3u2jQ9hETf, weighing 1: valid
weight     5 of the 5 needed: ready to submit

# as alice
$ treasury sign supplies.json
proposal   762B486206148394B4F158E826225232C0204C0E5FF722C9641DA14A141A3D65
           rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F pay 4.5 XRP to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w with destination tag 42, with ticket 635, paying a fee of 0.00005 XRP
signed by  rEMYuYXnSUjyHuymFcR2rQPRYtKVycfuQx

# as bob
$ treasury sign supplies.json
proposal   762B486206148394B4F158E826225232C0204C0E5FF722C9641DA14A141A3D65
           rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F pay 4.5 XRP to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w with destination tag 42, with ticket 635, paying a fee of 0.00005 XRP
signed by  rwzzTb6dhDn9TSV95rPnEoavF587toZfhB

$ treasury --standalone submit supplies.json --send
proposal   762B486206148394B4F158E826225232C0204C0E5FF722C9641DA14A141A3D65
           rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F pay 4.5 XRP to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w with destination tag 42, with ticket 635, paying a fee of 0.00005 XRP
signed by  2 signers, weighing 5 of the 5 needed
transaction 94732FA51EED3C5A33F8146CBECA0095229A85B8B64DA3ECB3DFF2DE3C66672C
validated  in ledger 641

$ treasury --standalone submit rent.json --send
proposal   2B1E729BF42EE230B8489030774E241BFB4BA00D2FF9A3481FA5C599A8484B27
           rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F pay 25 XRP to r3UU4PqY9aC87eKiJ3vynwFmYLHB9CLn5w, with ticket 634, paying a fee of 0.00005 XRP
signed by  3 signers, weighing 5 of the 5 needed
transaction E9853D925960AC197E7A3226FC0B890B2924B8CA7716F7365FCA74A086591B1A
validated  in ledger 642

$ treasury show --treasury rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F
treasury   rsBWHE6d6ut1X3jkssvi8bdPDRXcAm6q8F, in ledger 642
balance    970.49987 XRP
quorum     5 of 8
signer     rf1fDsPUEeVLKtC5WYcYSfXU3u2jQ9hETf, weighing 1
signer     rwzzTb6dhDn9TSV95rPnEoavF587toZfhB, weighing 2
signer     rEMYuYXnSUjyHuymFcR2rQPRYtKVycfuQx, weighing 3
signer     rJ3yvnwfYWmC7Ptv9LvxESyiw8uPtMwdqc, weighing 2
master key disabled: only the signers can sign
tickets    636
```

Bob and carol weighed 4, one short of the quorum of 5, so the rent couldn't go until dave signed. The supplies payment, on the later ticket, went first.

## API documentation

`cargo doc --open` documents all of it. In outline:

```rust
use treasury::ledger::Ledger;
use treasury::proposal::{self, Proposal, fee_for};

let l = Ledger::new(url, false);
let t = l.treasury(address)?;                               // t.signers, t.tickets, t.master_disabled
let list = t.signers.unwrap();
let fee = fee_for(l.base_fee()?, list.signers.len());
let p = Proposal::payment(address, payee, 25_000_000, None, t.tickets[0], fee)?;
let s = proposal::sign(&p, signer_seed)?;                   // offline
let (blob, hash) = proposal::combine(&p, &signatures, &list)?;  // checks, weighs, orders
let outcome = l.send(&blob, &hash, None)?;
```

`proposal::to_file` and `from_file` read and write a proposal file. `from_file` trusts nothing in it: it checks the transaction, and works its ID out again.

## Testing

```bash
cargo fmt --all --check
cargo clippy --all-targets --locked -- -D warnings
cargo test --locked
# With the local ledger above running, one at a time, as they fund accounts from one account:
XRPLD_URL=http://127.0.0.1:5005 cargo test --locked -- --test-threads 1
XRPL_URL=http://127.0.0.1:5005 bash scripts/demo.sh
bash scripts/security.sh
bash scripts/fuzz.sh 60
```

- **Against xrpld 3.4.1, with Mainnet's amendments** ([tests/ledger.rs](tests/ledger.rs)), with a treasury of four signers weighing 3, 2, 2 and 1, a quorum of 5, and its master key disabled:
  - the treasury is set up as asked, and can't sign alone, as the ledger refuses with `tefMASTER_DISABLED`;
  - signatures meeting the quorum exactly are accepted, and so are all four, with keys of both types;
  - one weight short is refused here, and by the ledger with `tefBAD_QUORUM`;
  - signatures out of order are put in order, where xrpld refuses them unsorted;
  - a proposal changed after it was signed is refused, and xrpld refuses its signatures;
  - three payments go in any order with tickets, and a ticket is never used twice, as the ledger refuses with `tefNO_TICKET`;
  - each signer list the ledger refuses is refused first, as the ledger then refuses it: an unreachable quorum with `temBAD_QUORUM`, a weight of 0 with `temBAD_WEIGHT`, the owner or a signer twice with `temBAD_SIGNER`, and a quorum of 0 with `temMALFORMED`;
  - a fee for one signer is too little for two, as the ledger refuses with `telINSUF_FEE_P`;
  - the signers can make more tickets.
- **The command** ([tests/cli.rs](tests/cli.rs)): `treasury` run as its own process, with its errors, and a payment from setup to the ledger, short of the quorum, then sent, then refused once its ticket is gone. On the way, `propose` refuses to write over a proposal, `status` and `submit` both refuse a file holding another proposal's signature, and `submit` refuses a fee too low for its signatures.
- **Signer lists, proposals and tickets** (in [src/](src)): each refusal, the ID changing with anything signed, signatures checked, weighed and put in order, and files read back trusting nothing.
- **Fuzzing:** any proposal file, any signer list, and signing any payment, where a changed payment or a changed byte of the signature is always refused.
- **The example** ([scripts/demo.sh](scripts/demo.sh)): every command on a standalone ledger.

CI runs the tests on Linux and Windows, and fails below 85% line coverage with the ledger.

The security analysis, with every tool's output, is in [docs/security-report.md](docs/security-report.md).

## Security considerations

- **A demonstration, not custody.** It shows the ledger's multi-signing working, with test accounts. It isn't a wallet for real funds. Use Testnet, Devnet or a local ledger.
- **Each signer must read what they sign.** `sign` prints the proposal in a sentence before it signs, and a proposal holds no field it doesn't show. A signer who signs without reading can still be asked to sign the wrong payment.
- **Disabling the master key is for good, as far as this tool goes.** Once it's disabled, only a quorum of signers can sign for the treasury. Turning the key back on, or changing the list, then takes a multi-signed `AccountSet` or `SignerListSet`, which this tool doesn't propose. Keep the quorum reachable: a list whose signers lose their keys locks the treasury.
- **Signatures are only valid for the proposal signed.** A changed proposal invalidates every signature of it, so a proposal file can travel by any means. Anyone who can read it can see the payment, though.
- **Tickets don't expire.** A proposal has no last ledger, so a signed one can be sent at any time while its ticket lasts. To cancel a signed proposal, use its ticket for something else.
- **Each signer signs with their master key.** A signer account's regular key isn't supported.
- **Seeds stay local.** `XRPL_SEED` is read only from the environment, and signing never touches the network. A proposal's fee is capped at 1 XRP, and the setup's at 0.1 XRP, as the server suggests it.
- **The server is trusted to report the ledger.** Its answers are checked, bounded at 8 MiB and refused when they're about another account, ledger or transaction, and redirects aren't followed.
- **The local ledger's config is for tests only.** Its admin port accepts any address, which is safe only in a container published on `127.0.0.1`. `examples/stage.rs` has the server make keys, and refuses any server that isn't standalone.

Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- **XRP payments and tickets only.** Other transactions, such as changing the signer list once the master key is disabled, aren't proposed here.
- **Master keys only,** for the treasury's setup and for each signer.
- **`propose` needs a file system with hard links,** as it links a finished file into place so it never writes over one. FAT and exFAT drives, and some network shares, have none.
- **Up to 4,000 tickets read:** 10 pages of 400. An account can hold 250.
- **`xrpl-rust` 2.0.0-beta.1 is a beta,** pinned exactly, as in P104.
- **Not yet run on Testnet or Devnet.** The tests run on a local standalone ledger with Mainnet's amendments.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p110-xrpl-multisig-treasury`.

## License

[MIT](LICENSE)
