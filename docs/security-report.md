# Security analysis: merkle-lab

The security analysis of the `merkle_lab` library and its `merkle-lab` command at release `p56-v1.0.0`, made on 2026-11-23 with the tools below. It records what they reported and what was done about each finding. It isn't a professional security audit, and finding nothing doesn't prove there's nothing to find.

Every tool here was checked on GitHub as maintained, with development in 2026, as the [portfolio's plan](https://github.com/shux187/projects/blob/main/docs/04-web3-plan.md#security-testing) requires. The one exception is OpenZeppelin's `@openzeppelin/merkle-tree`, last changed in February 2025. It isn't archived, it's still the library OpenZeppelin documents for these trees, and it's used here only to generate test data, not at run time.

## What's at risk

`merkle-lab` builds trees and checks proofs over data anyone can supply: txids, log entries, airdrop lists, and proofs as JSON. It holds no keys, signs nothing, makes no network calls and writes no files. So the threats are:

- **A proof accepted that shouldn't be.** That's the one that matters: a verifier saying a leaf is in a tree when it isn't, or a tree consistent with another when it isn't.
- **Panics** on malformed input, such as an index past a tree, a size of zero, or a proof longer than any tree could need. A library that panics on input crashes the program using it.
- **Wrong trees,** a root or proof that differs from what Bitcoin, a Certificate Transparency log or OpenZeppelin's contracts compute, so that real proofs fail or the tool misleads.

## Summary

| Tool | What it does | Result |
|---|---|---|
| Clippy, Rust 1.100.0, with its pedantic lints | Lints for correctness, style and suspicious code | No warnings, after the fixes below |
| cargo-deny 0.22.0 | RustSec advisories, licenses, banned crates and sources | Every check passes: no advisories, permissive licenses only, crates.io only |
| cargo-audit 0.23.0 | RustSec advisories, including unmaintained and yanked crates | None, in 80 crates against 1,563 advisories |
| OSV-Scanner 2.7.1 | Known vulnerabilities in every lock file, including the fuzz targets' and the test-data generators' | One, in a dependency of the OpenZeppelin vector generator, fixed by an override |
| gitleaks 8.30.1 | Secrets committed to the repository | None |
| cargo-fuzz 0.13.2 | Random inputs to the parsers, the trees and the verifiers | About 1.28 million inputs over three targets, five minutes each, and no failure |
| Kani 0.68.0 | Proves properties of code for every input, within bounds | 6 harnesses, all proven: for proofs of up to three hashes, at any position and size, the verifiers can't overflow or panic, and the array arithmetic stays in bounds |
| proptest 1.12.0 | Properties checked on random trees in the test suite | 6 properties, 256 random cases each, all hold |
| Differential testing | Compares every root and proof with real blocks, Go and OpenZeppelin's library | Every root and proof agrees, byte for byte |
| cargo-llvm-cov 0.9.2 | Which lines the tests run | 98.0% of lines and 94.1% of regions, over 42 tests. CI fails below 90% of lines |

The outputs are in [docs/security/](security/).

## Findings and what was done

| ID | Tool | Finding | What was done |
|---|---|---|---|
| O-1 | OSV-Scanner | GHSA-w5hq-g745-h8pq, high, in `uuid` 9.0.1, which `@openzeppelin/merkle-tree` brings in through `@metamask/utils` | **Fixed by an override to 11.1.1,** the first fixed version, in [scripts/oz-vectors/package.json](../scripts/oz-vectors/package.json). The generator only writes test data, and nothing in it calls `uuid`. The vectors it writes are byte for byte the same as before |
| C-1 | Clippy (`doc_markdown`) | "OpenZeppelin" in the documentation without backticks | **Configured.** It's a name, not code, so [clippy.toml](../clippy.toml) lists it as one |
| C-2 | Clippy (`chunks_exact_to_as_chunks`) | `chunks_exact(2)` with a constant size, in the mutation check | **Fixed.** Now `as_chunks::<2>()`, whose pairs the compiler knows are pairs |
| C-3 | Clippy (`too_many_lines`) | The command's `run` function was 149 lines | **Fixed.** Split into one function per tree |
| R-1 | Review | `rfc6962::split_point` was public, and panics or returns nonsense below 2 | **Fixed.** It's now private to the crate, where every caller passes 2 or more, and Kani proves it correct for every size from 2 up |
| R-3 | Review | The evidence files held this machine's paths, with account names, from Clippy's and cargo-audit's output | **Fixed.** `scripts/security.sh` now writes the project's path as `.` and home directories as `~`, and the files were written again |
| R-4 | Review | The report said the tests demonstrate that a size is only as good as its root, but only a comment did | **Fixed.** The test `a_size_is_only_as_good_as_its_root` shows it |
| K-1 | Kani | The Bitcoin harness failed with an unwinding assertion in `memcmp` | **Fixed in the harness.** Comparing two hashes is a 32-step loop, past the bound of 5. With 34 it's proven. The code didn't change |
| R-2 | Review | The tests first claimed a CT inclusion proof fails for a larger tree size. It doesn't, if the root given is the smaller tree's | **Corrected,** and documented: a size is only as good as its root, which is why logs sign the two together |

Every finding was fixed or explained, and the trees' results didn't change.

## The trees: what each guarantees

The tests demonstrate each point below, and the property tests and fuzzing check them on random trees.

### Bitcoin

A Bitcoin block's Merkle root commits its header to its transactions. Its design has two weaknesses, the duplicated tail and leaves hashed like inner nodes, which this library reproduces, as it should, since it computes the roots Bitcoin uses. The first has two consequences:

- **CVE-2012-2459, the duplicated tail.** An odd level pairs its last node with itself, so a list ending in a repeated txid has the same root as the list without it. Bitcoin Core watches for two equal hashes paired on any level while computing a root, and refuses such a block. `merkle_root` does the same and reports it as `mutated`. The test `a_repeated_last_transaction_keeps_the_root_but_is_caught` shows it on block 300,000's 237 transactions.
- **Phantom positions.** The same duplication lets the last transaction's proof claim the position after it, which doesn't exist (`the_last_transactions_proof_also_fits_the_phantom_position_after_it`). `verify` refuses only positions past what the proof's depth could address.
- **Inner nodes as transactions.** Leaves and inner nodes are hashed alike, so the 64 bytes of two children, presented as a transaction, hash to their parent. An SPV client could be shown a "transaction" that's really an inner node (`an_inner_node_passes_for_a_transaction_only_in_bitcoins_tree`). Bitcoin Core treats a transaction of exactly 64 bytes without witnesses as non-standard, and won't relay it.

### Certificate Transparency (RFC 6962 and RFC 9162)

This tree was designed after Bitcoin's and fixes both weaknesses:

- **Domain separation.** A leaf is `SHA-256(0x00 ‖ data)` and a node `SHA-256(0x01 ‖ left ‖ right)`, so no leaf's hash can equal a node's. The same 64-byte forgery fails here.
- **No duplication.** A tree of `n` leaves splits at the largest power of two below `n`, so every list of leaves has its own root, and every position its own path.
- **Consistency proofs** show that a later tree contains an earlier one unchanged, so a log can't rewrite its history without being caught. Rewriting any earlier leaf breaks the proof (`ct_consistency_proofs_verify_for_every_earlier_size`).
- **A size is only as good as its root.** A proof for leaf 0 of a tree of 5 also verifies as leaf 0 of a tree of 6, if the root given is the 5-leaf root, since the last sibling could be any subtree's hash. Logs sign each size with its root, which closes this. The tests don't claim otherwise.

Both verifiers follow RFC 9162's algorithms step for step. Kani proves their arithmetic can't overflow or panic at any position and size, for proofs of up to three hashes.

### OpenZeppelin's `StandardMerkleTree`

- **The double hash.** A leaf is `keccak256(keccak256(abi.encode(values)))`. A node is the hash of 64 bytes, a leaf the hash of a 32-byte hash, so no node passes for a leaf. A single hash, as some older airdrops used, is only safe if no leaf's encoding is 64 bytes long.
- **Sorted pairs.** Each pair is sorted before hashing, so a proof has no left or right, and doesn't say where a leaf is. That's by design, and fine for "is this address on the list?", but a contract mustn't rely on a proof for a position.
- **Sorted leaves.** Leaves are sorted by hash before the tree is built, so the order of the list doesn't change the root (`the_order_of_the_values_doesnt_change_the_root`).
- **Equal leaves** are kept, in the order given, as the JavaScript library keeps them. A list with the same claim twice has both in the tree, so a contract must stop a second claim itself, as P47's does with its record of who voted.
- **EIP-55 checksums.** A mixed-case address must carry a valid checksum, or it's refused, as ethers.js refuses it. So a typo in a mixed-case address is almost always caught, rather than putting someone else on the list.

## Testing against other implementations

| Tree | Reference | What's compared |
|---|---|---|
| Bitcoin | 7 real blocks, from Blockstream's Esplora API: heights 0, 170, 100,000, 200,000, 300,000, 481,824 and 840,000, with 1 to 3,050 transactions | Each root computed from the txids equals the one in the block's header |
| Certificate Transparency | Go's `github.com/transparency-dev/merkle` v0.0.2, which Trillian and Sigstore use, through [scripts/ct-vectors](../scripts/ct-vectors/main.go) | Every root, all 210 inclusion proofs and all 210 consistency proofs for trees of 1 to 20 leaves, byte for byte. The generator checks each with the Go library's own verifier first |
| OpenZeppelin | `@openzeppelin/merkle-tree` 1.0.8, through [scripts/oz-vectors](../scripts/oz-vectors/generate.mjs) | Leaf hashes, positions in the array, proofs and roots for five trees, byte for byte. The generator checks each proof with the library's own verifier first |

## Fuzzing

Three cargo-fuzz targets, in [fuzz/fuzz_targets/](../fuzz/fuzz_targets/), each run for five minutes from an empty corpus. libFuzzer builds them with AddressSanitizer, so a memory error would stop the run as surely as a panic. The run is in [docs/security/fuzz.txt](security/fuzz.txt).

| Target | What it checks | Inputs |
|---|---|---|
| `parse_values` | Any text, through every parser in the library: OpenZeppelin values of each type, type lists, and hashes in both byte orders. None may panic. A parsed address gives the same bytes back in its EIP-55 form, and a decimal that fits in a `u128` parses to the same number | 790,771 |
| `trees` | Up to 300 leaves, equal ones allowed: in all three trees, a leaf's proof verifies, and flipping a bit in any hash of it makes it fail. The same for Certificate Transparency's consistency proofs | 90,475 |
| `verifiers` | Any position, size and proof, of any length: no verifier panics. It also asserts that none accepts a position or size that can't exist, but random roots almost never match, so it's Kani's proofs that show that | 397,890 |

CI runs each target for 60 seconds on every change.

## Proofs with Kani

Kani compiles Rust to a model and proves, with the CBMC model checker, that an assertion holds and that nothing overflows, panics or reads out of bounds, for every value of the inputs. Loops are unrolled to a stated bound, and Kani fails if a loop could run longer. The harnesses are in each module's `verification` block, and the run is in [docs/security/kani.txt](security/kani.txt).

| Harness | What's proven, for every input |
|---|---|
| `rfc6962::a_tree_splits_at_the_largest_power_of_two_below_its_size` | For every size from 2 to `usize::MAX`, the split is a power of two, below the size, and at least half of it |
| `rfc6962::verify_inclusion_never_panics_and_refuses_an_index_past_the_tree` | For any index and size, and any proof of up to three hashes, `verify_inclusion` doesn't overflow or panic, and refuses an index at or past the size |
| `rfc6962::verify_consistency_never_panics_and_refuses_impossible_sizes` | For any two sizes and roots, and any proof of up to three hashes, `verify_consistency` doesn't overflow or panic, and refuses a first size of 0 or one past the second |
| `bitcoin::verify_never_panics_and_refuses_a_position_past_the_tree` | For any position and any proof of up to three hashes, `verify` doesn't overflow or panic, and refuses a position past what the proof can address |
| `openzeppelin::every_inner_nodes_children_are_in_the_array` | For every tree of up to 2^20 leaves, building it reads only nodes in the array |
| `openzeppelin::a_leafs_proof_reads_only_nodes_in_the_array` | For every tree of up to 2^20 leaves and every leaf, its proof reads only nodes in the array |

The verifier harnesses replace the hash with a function that returns any value at all. That covers whatever SHA-256 or Keccak-256 returns, so the proofs hold for the real hashes, and keeps them small enough to finish. What they don't prove is that the hashes are collision-resistant, which every Merkle tree assumes.

The first run of the Bitcoin harness failed, on an unwinding bound rather than a bug: comparing two 32-byte hashes is a 32-step loop in `memcmp`, and the harness allowed 5. With 34, it's proven. The bound only limits the proof, not the code.

## Running the analysis

In WSL or Linux, with the tools in the summary on `PATH`:

```bash
bash scripts/security.sh   # Clippy, cargo-deny, cargo-audit, OSV-Scanner and gitleaks
bash scripts/fuzz.sh 300   # each fuzz target for 300 seconds
bash scripts/kani.sh       # the Kani proofs
```

Each writes its output to [docs/security/](security/). CI runs all of them on every change, the fuzz targets for 60 seconds each.
