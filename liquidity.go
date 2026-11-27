package ammlens

import "math/big"

// This file holds deposits, withdrawals and positions.

// Position is what a provider put in, and the LP tokens they hold.
type Position struct {
	Deposited  Amount
	Deposited2 Amount
	LPTokens   *big.Rat
}

// Outcome is a position compared with having kept the assets.
type Outcome struct {
	Value           *big.Rat
	Held            *big.Rat
	ImpermanentLoss *big.Rat
	FeesEarned      *big.Rat
}

// DepositSingle gives the LP tokens for a deposit of one asset.
func DepositSingle(p *Pool, in Amount) (*big.Rat, error) {
	panic("not built yet: DepositSingle")
}

// WithdrawSingle gives how much of one asset some LP tokens withdraw.
func WithdrawSingle(p *Pool, tokens *big.Rat, asset Amount) (*big.Rat, error) {
	panic("not built yet: WithdrawSingle")
}

// Evaluate compares a position with having kept the assets.
func Evaluate(p *Pool, position Position) (*Outcome, error) {
	panic("not built yet: Evaluate")
}
