# Plan for XRPL AMM Pool Analyzer

Works out what trading with, and providing liquidity to, an XRP Ledger AMM pool costs and earns, exactly as the ledger does, and takes part in the pool's fee voting.

## Built

- [x] Exact quotes for swaps in both directions, with price impact and fees.
- [x] Single-asset deposits and withdrawals, as the ledger computes them.
- [ ] Proportional deposits and withdrawals: not built. The README lists it as a limitation.
- [x] A position's impermanent loss, and the fees earned against it.
- [x] Predicting the outcome of a fee vote, and casting one.
- [x] Every formula checked against a real xrpld with Mainnet's amendments.

## Files

- [x] `number.go`: xrpld's Number, which every formula needs
- [x] `pool.go`: Pools as amm_info describes them
- [x] `swap.go`: The constant product arithmetic of swaps
- [x] `liquidity.go`: Deposits, withdrawals and positions
- [x] `vote.go`: The trading fee's vote
- [x] `ledger.go`: Reading a server, and casting a vote

## Tests

- [x] Swaps in match xrpld to the drop.
- [x] Swaps out match xrpld to the drop.
- [x] Single asset deposits match xrpld.
- [x] Single asset withdrawals match xrpld.
- [x] A vote's predicted fee is the fee xrpld sets.
- [x] Impermanent loss is never positive without fees.
- [x] Rounding always favours the pool, to within the ledger's precision.
- [x] A pool with no liquidity is refused.

## Done when

- [x] Tests pass locally and in CI, with coverage reported.
- [ ] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [x] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.
