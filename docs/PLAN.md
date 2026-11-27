# Plan for XRPL AMM Pool Analyzer

Works out what trading with, and providing liquidity to, an XRP Ledger AMM pool would cost and earn, checks its own arithmetic against xrpld, and takes part in the pool's fee voting.

## To build

- [ ] Exact quotes for swaps in both directions, with price impact and fees.
- [ ] Proportional and single-asset deposits and withdrawals, as the ledger computes them.
- [ ] A position's impermanent loss, and the fees earned against it.
- [ ] Predicting the outcome of a fee vote, and casting one.
- [ ] Every formula checked against a real xrpld with Mainnet's amendments.

## Files

- [ ] `pool.go`: Pools as amm_info describes them
- [ ] `swap.go`: The constant product arithmetic of swaps
- [ ] `liquidity.go`: Deposits, withdrawals and positions
- [ ] `vote.go`: The trading fee's vote
- [ ] `ledger.go`: Reading a server, and casting a vote

## Tests

- [ ] Swaps in match xrpld to the drop.
- [ ] Swaps out match xrpld to the drop.
- [ ] Single asset deposits match xrpld.
- [ ] Single asset withdrawals match xrpld.
- [ ] A vote's predicted fee is the fee xrpld sets.
- [ ] Impermanent loss is never positive without fees.
- [ ] Rounding always favours the pool.
- [ ] A pool with no liquidity is refused.

## Done when

- [ ] Tests pass locally and in CI, with coverage reported.
- [ ] The language's security tools run, with each finding reviewed in `docs/security-report.md`.
- [ ] All 16 README sections are complete, with real output in Usage.
- [ ] An independent audit has approved the exact commit.

## Needed from the owner

- Docker, for a local xrpld.
