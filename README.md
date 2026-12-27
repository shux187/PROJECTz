# PROJECTz

Ten of my most advanced projects: smart contracts, blockchain tools and a backend service, in Solidity, Vyper, Rust, Go and JavaScript.

**Choose a project to open it.** Each one is on its own branch, with its code, tests, documentation and CI.

| Project | Built with | What it does | CI |
|---|---|---|---|
| [**Chainlink Cross-Chain Governance Messenger**](https://github.com/shux187/PROJECTz/tree/p117-chainlink-governance-messenger) | Solidity, Foundry, Chainlink CCIP | Carries an approved vote from one chain to another, through a cancellable timelock, then runs it all-or-nothing | [![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p117-chainlink-governance-messenger)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap117-chainlink-governance-messenger) |
| [**Chainlink Log-Triggered Auto-Refund**](https://github.com/shux187/PROJECTz/tree/p115-chainlink-auto-refund) | Solidity, Go, Chainlink CRE | Refunds a payment automatically when a carrier records a failed delivery | [![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p115-chainlink-auto-refund)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap115-chainlink-auto-refund) |
| [**Chainlink Provably Fair Raffle**](https://github.com/shux187/PROJECTz/tree/p114-chainlink-fair-raffle) | Solidity, Foundry, Chainlink VRF v2.5 | Draws winners from verifiable randomness with no modulo bias | [![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p114-chainlink-fair-raffle)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap114-chainlink-fair-raffle) |
| [**Chainlink Stale Price Guard**](https://github.com/shux187/PROJECTz/tree/p113-chainlink-stale-price-guard) | Vyper, Chainlink Data Feeds | Accepts a price only when it is fresh, complete and within bounds | [![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p113-chainlink-stale-price-guard)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap113-chainlink-stale-price-guard) |
| [**Base Streaming Micro-Payroll**](https://github.com/shux187/PROJECTz/tree/p93-base-streaming-payroll) | Vyper, Base | Streams token pay by the second, exact to the smallest unit | [![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p93-base-streaming-payroll)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap93-base-streaming-payroll) |
| [**XRPL AMM Pool Analyzer**](https://github.com/shux187/PROJECTz/tree/p105-xrpl-amm-analyzer) | Go, XRP Ledger | Quotes liquidity pool trades exactly as the ledger works them out | [![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p105-xrpl-amm-analyzer)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap105-xrpl-amm-analyzer) |
| [**XRPL Weighted Multi-Sign Treasury**](https://github.com/shux187/PROJECTz/tree/p110-xrpl-multisig-treasury) | Rust, XRP Ledger | Payments that need a quorum of signer weight, signed offline | [![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p110-xrpl-multisig-treasury)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap110-xrpl-multisig-treasury) |
| [**Blockchain Merkle Tree Demonstrator**](https://github.com/shux187/PROJECTz/tree/p56-merkle-tree-demonstrator) | Rust | Builds and verifies Bitcoin, Certificate Transparency and OpenZeppelin Merkle proofs | [![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p56-merkle-tree-demonstrator)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap56-merkle-tree-demonstrator) |
| [**Bitcoin Transaction Structure Parser**](https://github.com/shux187/PROJECTz/tree/p55-bitcoin-tx-parser) | Go | Parses legacy and SegWit transactions exactly as Bitcoin Core does | [![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p55-bitcoin-tx-parser)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap55-bitcoin-tx-parser) |
| [**Node.js Event Processing API**](https://github.com/shux187/PROJECTz/tree/p16-nodejs-event-processing-api) | Node.js, SQLite | Stores events durably, in order, and detects patterns over time windows | [![CI](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml/badge.svg?branch=p16-nodejs-event-processing-api)](https://github.com/shux187/PROJECTz/actions/workflows/ci.yml?query=branch%3Ap16-nodejs-event-processing-api) |

To get one project on its own:

```bash
git clone -b p117-chainlink-governance-messenger --single-branch https://github.com/shux187/PROJECTz.git
```

These projects were tested on local chains, forks and test ledgers. None has had a professional audit, so don't use them with real funds.

## 21 more finished projects

The code for these is in my private repository.

| Project | Built with | What it does |
|---|---|---|
| XRPL Milestone Escrow Payments | Go | Milestone payments with the XRP Ledger's own escrows |
| XRPL Pay-Per-Call Metering | Rust | Meters API calls with signed payment-channel claims |
| XRPL Partial Payment Guard | Go | Credits deposits by what was delivered, which stops the partial payment exploit |
| XRPL Trust Line Risk Explorer | Rust | Shows what an account is exposed to through its trust lines |
| XRPL Regulated Token Issuer Kit | Go | Issues a token with authorised holders, freezes, clawback and a transfer fee |
| XRPL Credential-Gated Market | Go | A market that only holders of an accepted credential can trade in |
| XRPL NFT Royalty Engine | Go | Works out, then checks, how an NFT sale is split between seller, broker and issuer |
| Solidity Voting Contract | Solidity | Weighted votes from a Merkle voter list |
| Solidity Multisignature Wallet Demonstrator | Solidity | An M-of-N wallet with EIP-712 signatures gathered off-chain |
| Solidity Escrow System | Solidity | Milestone payments in any standard ERC-20 token |
| Solidity Escrow Contract | Solidity | Holds ether between a buyer and a seller, with a deadline |
| Solidity Token Contract | Solidity | A capped ERC-20 token with approvals by signature and an emergency pause |
| Hardhat Deployment Demonstrator | Solidity, TypeScript | Deploys a contract carefully behind an ERC-1967 proxy |
| Smart Contract Event Indexer | Node.js, SQLite | Indexes a token's transfers and every holder's balance |
| Django Inventory API | Python, Django | Stock control on an append-only ledger, correct when requests compete for the last item |
| FastAPI Authentication Demo | Python, FastAPI | Argon2id passwords, short-lived access tokens and rotating refresh tokens |
| TypeScript API Client | TypeScript | A typed client for the inventory API that checks every response |
| SQLite Offline Notes Engine | Python, SQLite | Offline notes with full-text search and a trash you can restore from |
| Secure Password Policy Validator | Python | Checks new passwords the way NIST SP 800-63B Rev. 4 says to |
| Python File Integrity Verifier | Python | Finds files added, removed or changed since a manifest was made |
| Python CLI Task Manager | Python | Command-line tasks with priorities, tags and due dates |

---

The branches here are copied from that private repository, so commit ids and CI run numbers quoted in a project's notes refer to it.
