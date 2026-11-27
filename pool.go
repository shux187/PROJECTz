package ammlens

import "math/big"

// This file holds pools as amm_info describes them.

// Pool is a pool's balances, LP tokens and trading fee, in units of 1/100,000.
type Pool struct {
	Account  string
	Asset    Amount
	Asset2   Amount
	LPTokens *big.Rat
	FeeUnits uint16
	Votes    []Vote
}

// Amount is an exact amount of XRP, in drops, or of a token.
type Amount struct {
	Currency string
	Issuer   string
	Value    *big.Rat
}

// Vote is one account's standing vote on the fee.
type Vote struct {
	Account  string
	FeeUnits uint16
	Weight   uint32
}

// ParsePool reads a pool from amm_info's answer.
func ParsePool(data []byte) (*Pool, error) {
	panic("not built yet: ParsePool")
}

// SpotPrice gives the price of the second asset in the first, before any fee.
func (p *Pool) SpotPrice() *big.Rat {
	panic("not built yet: SpotPrice")
}
