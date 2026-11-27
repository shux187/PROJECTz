// Package ammlens works out what trading with, and providing liquidity to, an XRP Ledger AMM pool
// costs and earns, exactly as the ledger does, and takes part in the pool's fee voting.
//
// Its quotes match xrpld 3.4.1 to the drop, as the integration tests check, because it does the
// ledger's own arithmetic: Number, xrpld's 16-digit decimal type, with every step rounded in the
// mode xrpld rounds it in, and the AMM's formulas as xrpld writes them, with fixAMMv1_1 and
// fixAMMv1_3. It reads pools with amm_info and signs votes on this machine.
//
//   - SwapIn and SwapOut quote a swap, with its price impact and fee.
//   - DepositSingle and WithdrawSingle quote a deposit or withdrawal of one asset.
//   - Evaluate compares a position with having kept its assets.
//   - PredictVote gives the fee a vote leads to, and Ledger.CastVote casts it.
package ammlens
