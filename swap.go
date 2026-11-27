package ammlens

import "math/big"

// This file holds the constant product arithmetic of swaps.

// Quote is what a swap would cost and deliver.
type Quote struct {
	In             *big.Rat
	Out            *big.Rat
	Fee            *big.Rat
	EffectivePrice *big.Rat
	PriceImpact    *big.Rat
}

// SwapIn gives what a swap of exactly in would deliver, rounded down as the ledger does.
func SwapIn(p *Pool, in Amount) (*Quote, error) {
	panic("not built yet: SwapIn")
}

// SwapOut gives what a swap for exactly out would cost, rounded up as the ledger does.
func SwapOut(p *Pool, out Amount) (*Quote, error) {
	panic("not built yet: SwapOut")
}

// Depth quotes a range of sizes, to show how the price moves.
func Depth(p *Pool, steps []*big.Rat) ([]Quote, error) {
	panic("not built yet: Depth")
}
