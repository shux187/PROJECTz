# Blockchain Merkle Tree Demonstrator

> P56 · part of the [shux187/projects](https://github.com/shux187/projects) engineering portfolio · branch `p56-merkle-tree-demonstrator`

`merkle-lab` is a Rust library and command-line tool that builds the three Merkle trees most worth knowing, side by side, and makes and checks their proofs. They are Bitcoin's block tree, Certificate Transparency's tree from RFC 6962, and OpenZeppelin's `StandardMerkleTree`, which Ethereum airdrops and allowlists use. Each is tested byte for byte against another implementation: the headers of real Bitcoin blocks, Go's `transparency-dev/merkle`, and OpenZeppelin's own JavaScript library. The tests also show where each design is weak and how the next one fixes it. It's for anyone who wants to see how these trees differ, and why. It reads public data only, and holds no keys or funds.

[![CI](https://github.com/shux187/projects/actions/workflows/ci.yml/badge.svg?branch=p56-merkle-tree-demonstrator)](https://github.com/shux187/projects/actions/workflows/ci.yml?query=branch%3Ap56-merkle-tree-demonstrator)
[![Rust 2024](https://img.shields.io/badge/Rust-2024_edition-000000?logo=rust)](Cargo.toml)
[![Coverage 98%](https://img.shields.io/badge/coverage-98%25_of_lines-brightgreen)](#testing)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Features

- **Bitcoin's tree,** as in every block header: double SHA-256, the last node of an odd level paired with itself, and Bitcoin Core's check for the CVE-2012-2459 duplication. Proofs of a transaction's inclusion, as SPV wallets use.
- **Certificate Transparency's tree,** from RFC 6962 and RFC 9162: leaves and nodes hashed with different prefixes, and no duplication. Inclusion proofs, and consistency proofs that a log only ever appended. Both verifiers follow RFC 9162's algorithms step for step.
- **OpenZeppelin's tree:** leaves ABI-encoded and hashed twice with Keccak-256, pairs sorted, and leaves sorted, exactly as `@openzeppelin/merkle-tree` builds it. Its proofs are what `MerkleProof.verify` checks on Ethereum, Base and other EVM chains. Values can be `address`, `uint256`, `bytes32` and `bool`, and mixed-case addresses must carry a valid EIP-55 checksum.
- **The weaknesses, demonstrated in tests:**
  - a repeated last transaction keeps a Bitcoin block's root;
  - a Bitcoin proof for the last transaction also fits a position past the end;
  - an inner node passes for a transaction in Bitcoin's tree, but not in the other two.
- **A command-line tool** that builds each tree from a file of leaves, writes proofs as JSON, and checks them, with exit codes a script can use.

## Architecture

```mermaid
flowchart LR
    F["file of leaves"] --> CLI["merkle-lab"]
    CLI --> B["bitcoin.rs"]
    CLI --> C["rfc6962.rs"]
    CLI --> O["openzeppelin.rs"]
    B --> H["hash.rs: SHA-256, double SHA-256, Keccak-256"]
    C --> H
    O --> H
    CLI --> J["proof as JSON"] --> V["merkle-lab ... verify"] --> R["valid: exit 0, invalid: exit 1"]
```

| Module | What it holds |
|---|---|
| [`src/hash.rs`](src/hash.rs) | The 32-byte hash type, SHA-256, double SHA-256, Keccak-256, and hex in both byte orders |
| [`src/bitcoin.rs`](src/bitcoin.rs) | `merkle_root`, with the mutation check, `prove` and `verify` |
| [`src/rfc6962.rs`](src/rfc6962.rs) | `root`, `inclusion_proof`, `verify_inclusion`, `consistency_proof` and `verify_consistency` |
| [`src/openzeppelin.rs`](src/openzeppelin.rs) | ABI encoding of leaf values, `leaf_hash`, `Tree` and `verify` |
| [`src/main.rs`](src/main.rs) | The `merkle-lab` command |

How the three differ:

| | Bitcoin | Certificate Transparency | OpenZeppelin |
|---|---|---|---|
| Hash | Double SHA-256 | SHA-256 | Keccak-256 |
| Leaf | The txid, as it is | `SHA-256(0x00 ‖ data)` | `keccak256(keccak256(abi.encode(values)))` |
| Inner node | `SHA-256d(left ‖ right)` | `SHA-256(0x01 ‖ left ‖ right)` | `keccak256(sorted pair)` |
| Odd level | The last node is paired with itself | Splits at the largest power of two below the size, so nothing is paired twice | A complete binary tree in an array; nothing is paired twice |
| Can an inner node pass for a leaf? | Yes, which is why Bitcoin Core won't relay 64-byte transactions | No: the prefixes differ | No: a leaf is hashed twice |
| Does a proof fix the position? | Only up to the duplicated tail | Yes, with the tree's size | No: pairs are sorted, so a proof has no left or right |
| Different lists with one root? | Yes, CVE-2012-2459, which `mutated` flags | No | Order doesn't matter, by design: leaves are sorted |
| Extra proofs | | Consistency between sizes | |

## Technology stack

| Purpose | Tool | Version |
|---|---|---|
| Language | Rust, edition 2024 | 1.100.0 |
| Hashes | `sha2`, `sha3` (RustCrypto) | 0.11.1, 0.12.0 |
| Command line | `clap` | 4.6.9 |
| JSON | `serde`, `serde_json` | 1.0.229, 1.0.154 |
| Property tests | `proptest` | 1.12.0 |
| Fuzzing | `cargo-fuzz`, with `libfuzzer-sys`, on nightly Rust | 0.13.2, 0.4.13 |
| Proofs | Kani | 0.68.0 |
| Reference for CT | Go, `github.com/transparency-dev/merkle` | 1.27.4, v0.0.2 |
| Reference for OpenZeppelin | Node, `@openzeppelin/merkle-tree` | 24.16.0, 1.0.8 |
| Reference for Bitcoin | Blockstream's Esplora API | |

## Prerequisites

- Rust with `cargo`, from [rustup](https://rustup.rs). The crate uses the 2024 edition, and is tested on Rust 1.100.
- Only to regenerate the test data: Python 3, Go 1.27 and Node 24, the versions the data was made with.
- Only for the security tools: see [Testing](#testing).

## Installation

```bash
git clone -b p56-merkle-tree-demonstrator --single-branch https://github.com/shux187/projects.git p56-merkle-tree-demonstrator
cd p56-merkle-tree-demonstrator
cargo build --release --locked
# The binary is target/release/merkle-lab. To put it on your PATH:
cargo install --path . --locked
```

## Configuration

None. There are no environment variables, files or network calls: `merkle-lab` reads the files it's given and writes to standard output.

## Usage

Each tree has its own subcommand, `bitcoin`, `ct` or `oz`. A file of leaves has one leaf per line; blank lines and lines starting with `#` are skipped, and `-` reads standard input. `verify` prints `valid` and exits with 0, or prints `invalid` and exits with 1. Bad input exits with 2, with a message on standard error. The examples use the files in [examples/](examples/).

**Bitcoin.** Block 100,000's root, from its four txids, equals the one in its header:

```console
$ merkle-lab bitcoin root examples/block-100000.txt
{
  "leaves": 4,
  "mutated": false,
  "root": "f3e94742aca4b5ef85488dc37c06c3282295ffec960994b2c0d5ac2a25a95766"
}
$ merkle-lab bitcoin prove examples/block-100000.txt --index 2 > proof.json
$ cat proof.json
{
  "txid": "6359f0868171b1d194cbee1af2f16ea598ae8fad666d9b012c8ed2b79a236ec4",
  "index": 2,
  "siblings": [
    "e9a66845e05d5abc0ad04ec80f774a7e585c6e8db975962d069a522137b80c1d",
    "ccdafb73d8dcd0173d5d5c3c9a0770d0b3953db889dab99ef05b1907518cb815"
  ],
  "root": "f3e94742aca4b5ef85488dc37c06c3282295ffec960994b2c0d5ac2a25a95766"
}
$ merkle-lab bitcoin verify proof.json
valid
```

Every hash is in the reversed byte order block explorers show.

**Certificate Transparency.** The eight leaves of RFC 6962's reference tests, an inclusion proof, and the proof that the tree of the first six is the start of the tree of eight:

```console
$ merkle-lab ct root examples/ct-leaves.txt
{
  "root": "5dc9da79a70659a9ad559cb701ded9a2ab9d823aad2f4960cfe370eff4604328",
  "tree_size": 8
}
$ merkle-lab ct prove examples/ct-leaves.txt --index 5
{
  "leaf": "40414243",
  "index": 5,
  "tree_size": 8,
  "proof": [
    "bc1a0643b12e4d2d7c77918f44e0f4f79a838b6cf9ec5b5c283e1f4d88599e6b",
    "ca854ea128ed050b41b35ffc1b87b8eb2bde461e9e3b5596ece6b9d5975a0ae0",
    "d37ee418976dd95753c1c73862b9398fa2a2cf9b4ff0fdfe8b30cd95209614b7"
  ],
  "root": "5dc9da79a70659a9ad559cb701ded9a2ab9d823aad2f4960cfe370eff4604328"
}
$ merkle-lab ct consistency examples/ct-leaves.txt --first 6 > consistency.json
$ cat consistency.json
{
  "first_size": 6,
  "first_root": "76e67dadbcdf1e10e1b74ddc608abd2f98dfb16fbce75277b5232a127f2087ef",
  "second_size": 8,
  "second_root": "5dc9da79a70659a9ad559cb701ded9a2ab9d823aad2f4960cfe370eff4604328",
  "proof": [
    "0ebc5d3437fbe2db158b9f126a1d118e308181031d0a949f8dededebc558ef6a",
    "ca854ea128ed050b41b35ffc1b87b8eb2bde461e9e3b5596ece6b9d5975a0ae0",
    "d37ee418976dd95753c1c73862b9398fa2a2cf9b4ff0fdfe8b30cd95209614b7"
  ]
}
$ merkle-lab ct verify-consistency consistency.json
valid
```

**OpenZeppelin.** An airdrop's tree, as `StandardMerkleTree.of(values, ["address", "uint256"])` builds it, and a claim. The `proof` and `root` are what a contract passes to `MerkleProof.verify`:

```console
$ merkle-lab oz root examples/airdrop.csv --types address,uint256
{
  "leaves": [
    {
      "hash": "0x22fdb4cf651c8253e3b9ea699b3e03620384a138aee6e4f6adf861b6365f9804",
      "tree_index": 6,
      "value": [
        "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed",
        "5000000000000000000"
      ]
    },
    ...
  ],
  "root": "0x94d2be65ce3f57ef219b4629be6483383707d11467701e2abdc28ef30c07252e",
  "types": [
    "address",
    "uint256"
  ]
}
$ merkle-lab oz prove examples/airdrop.csv --types address,uint256 --index 1 > claim.json
$ cat claim.json
{
  "types": [
    "address",
    "uint256"
  ],
  "value": [
    "0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359",
    "2500000000000000000"
  ],
  "proof": [
    "0x9d9ad91837f6b7a9650844f774f84c503e4895d2afaf0d74f87a1c4953a1ac5a",
    "0xaf42ac73980c353af0758078365c7e6491cba9a6b632245bcd724cc12fdee29d"
  ],
  "root": "0x94d2be65ce3f57ef219b4629be6483383707d11467701e2abdc28ef30c07252e"
}
$ sed -i 's/2500000000000000000/2500000000000000001/' claim.json   # claim one more
$ merkle-lab oz verify claim.json
invalid
```

**Errors:**

```console
$ merkle-lab ct root missing.txt
merkle-lab: can't read missing.txt: No such file or directory (os error 2)
$ echo $?
2
```

## API documentation

The library is the crate `merkle_lab`. `cargo doc --open` builds its documentation. In outline:

```rust
use merkle_lab::{bitcoin, hash, openzeppelin, rfc6962};

// Bitcoin: txids in the byte order they're hashed in; hash::from_display_hex reverses an explorer's.
let root: bitcoin::Root = bitcoin::merkle_root(&txids);          // .root, and .mutated
let proof: Option<bitcoin::Proof> = bitcoin::prove(&txids, index);
let ok: bool = bitcoin::verify(&txid, &proof, &root.root);

// Certificate Transparency: leaf_hash first, then the tree of leaf hashes.
let leaves: Vec<hash::Hash> = data.iter().map(|d| rfc6962::leaf_hash(d)).collect();
let root = rfc6962::root(&leaves);
let path = rfc6962::inclusion_proof(&leaves, index);              // Option<Vec<Hash>>
let ok = rfc6962::verify_inclusion(index as u64, leaves.len() as u64, &leaves[index], &path, &root);
let proof = rfc6962::consistency_proof(&leaves, first);            // Option<Vec<Hash>>
let ok = rfc6962::verify_consistency(first, second, &first_root, &second_root, &proof);

// OpenZeppelin: encode each leaf's values, hash it, build the tree.
let kinds = openzeppelin::Kind::parse_list("address,uint256")?;
let leaf = openzeppelin::leaf_hash(&openzeppelin::encode(&kinds, &["0x5aAe...", "5000"])?);
let tree = openzeppelin::Tree::new(&leaf_hashes);                  // None for no leaves
let proof = tree.proof(index);                                     // in the order given
let ok = openzeppelin::verify(&leaf, &proof, &tree.root());
```

Every function that takes an index or a size returns `None` or `false` for one that can't exist, rather than panicking.

## Testing

```bash
cargo fmt --check
cargo clippy --all-targets --locked -- -D warnings
cargo test --locked
cargo llvm-cov --summary-only   # coverage, with cargo-llvm-cov
```

There are 42 tests, and all pass. They cover 98.0% of the library's and the command's lines, and CI fails below 90%. What they leave out is a few error paths in the command, such as a failed read of standard input or a failed write of JSON.

The tests, in [tests/](tests/):

- **Against real blocks** ([bitcoin_blocks.rs](tests/bitcoin_blocks.rs)): 7 blocks from the genesis block to the fourth halving's, with 1 to 3,050 transactions. Each root computed from the txids equals the one in the block's header, and proofs verify. Block 300,000 shows the CVE-2012-2459 duplication and the position past the end. Block 100,000 shows an inner node passing for a transaction, and the other two trees refusing the same trick.
- **Against Go** ([rfc6962_vectors.rs](tests/rfc6962_vectors.rs)): every root, inclusion proof and consistency proof for trees of 1 to 20 leaves equals what `transparency-dev/merkle` produces.
- **Against OpenZeppelin** ([openzeppelin_vectors.rs](tests/openzeppelin_vectors.rs)): five trees, from one leaf to thirteen, with equal leaves among them. The leaf hashes, positions, proofs and roots equal what `@openzeppelin/merkle-tree` produces.
- **Properties** ([properties.rs](tests/properties.rs)): proptest checks, on random trees, that every proof verifies, that changed proofs and other leaves fail, and that the verifiers refuse arbitrary input without panicking.
- **The command** ([cli.rs](tests/cli.rs)): building, proving and verifying through the binary, and its exit codes.

The test data in [testdata/](testdata/) comes from three scripts, which can be run again:

```bash
python3 scripts/fetch-bitcoin-blocks.py                                      # Blockstream's API
(cd scripts/ct-vectors && go run . > ../../testdata/rfc6962.json)            # Go
(cd scripts/oz-vectors && npm ci && node generate.mjs > ../../testdata/openzeppelin.json)
```

The security tools, as CI runs them, are described in [docs/security-report.md](docs/security-report.md).

## Security considerations

`merkle-lab` reads public data: txids, log entries and airdrop lists. It holds no keys, signs nothing and makes no network calls. What matters is that a proof it accepts really proves what it claims, and that no input crashes it.

- **Untrusted input:** files of leaves and proofs. Every parser refuses what it doesn't understand, with exit code 2, and proofs with unknown fields are refused, so one kind of proof can't pass for another. Fuzzing checks that no input makes the library's parsers, trees or verifiers panic, and the command's tests try malformed files and proofs. Kani proves the verifiers' arithmetic can't overflow or panic, at any position and size, for proofs of up to three hashes.
- **A valid proof is only as good as its root.** Each verifier checks a proof against a root you give it, and the command's `verify` uses the root written in the proof's file. So `valid` means the proof matches that root. Check the root against one you trust, such as a block header you've checked or a log's signed tree head.
- **A size is only as good as its root.** In Certificate Transparency, a proof for a leaf in a tree of 5 can also verify as the same leaf in a tree of 6, if the root given is the 5-leaf root. Logs sign each size with its root, so the two can't be separated.
- **Bitcoin's weaknesses are demonstrated, not fixed.** `bitcoin::verify` behaves as an SPV client does, so a proof for the last transaction of an odd level also fits the position after it, and an inner node can pass for a 64-byte transaction. Bitcoin Core avoids both outside this library: it checks for mutation, and won't relay 64-byte transactions.
- **OpenZeppelin proofs don't say where a leaf is.** That's by design, but anything that depends on a leaf's position needs another check.

The [security report](docs/security-report.md) lists what the security tools found, and what was done about it. Automated scans in CI are not a security audit. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Known limitations

- **Single-leaf proofs only.** No multiproofs, which OpenZeppelin's library and Bitcoin's `CPartialMerkleTree` also support.
- **Four Solidity types.** OpenZeppelin trees here take `address`, `uint256`, `bytes32` and `bool` values, which cover most airdrops and allowlists. Other types, such as `string`, `bytes`, signed integers and arrays, aren't supported.
- **Unsorted OpenZeppelin trees aren't supported.** Only the library's default, `sortLeaves: true`.
- **Whole trees in memory.** Every command reads the full list of leaves and builds the tree from it, so a log of billions of entries is out of reach.
- **No signed tree heads.** Certificate Transparency logs sign each root and size. Checking those signatures is out of scope.
- **The trees are demonstrated, not deployed.** Nothing here runs on a chain. OpenZeppelin proofs are checked by contracts like the one in [P47](https://github.com/shux187/projects/tree/p47-solidity-voting-contract).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Pull requests go into `p56-merkle-tree-demonstrator`.

## License

[MIT](LICENSE)
