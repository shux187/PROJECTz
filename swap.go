package ammlens

import (
	"errors"
	"fmt"
	"math/big"
)

// This file holds the constant product arithmetic of swaps, as xrpld 3.4.1 does it with fixAMMv1_1
// enabled: swapAssetIn and swapAssetOut in include/xrpl/ledger/helpers/AMMHelpers.h. Each step
// rounds in the pool's favour, so a quote here is what the ledger delivers, to the drop.

// Quote is what a swap would cost and deliver.
type Quote struct {
	In  Amount
	Out Amount
	// Fee is the part of In that goes to the pool as its trading fee, exactly.
	Fee *big.Rat
	// Price is what the swap pays for each unit of In, in units of Out, and SpotPrice the pool's
	// price before it, before any fee. XRP counts in XRP, not drops.
	Price     *big.Rat
	SpotPrice *big.Rat
	// Impact is how much less Price is than SpotPrice, as a fraction: the cost of the swap's size
	// and its fee.
	Impact *big.Rat
}

// ErrTooLarge is a swap for at least all of the pool's balance of an asset.
var ErrTooLarge = errors.New("that's at least all the pool holds")

// ErrTooSmall is a swap that would deliver nothing: less than one drop of XRP, or less than the
// smallest token amount the ledger keeps.
var ErrTooSmall = errors.New("too small to deliver anything")

// getFee is the fee as a fraction: tfee / 100,000.
func getFee(tfee uint16, mode Mode) Number {
	return Int(int64(tfee), mode).Div(Int(100_000, mode), mode)
}

// swapAssetIn is what swapping exactly assetIn into the pool delivers of the other asset, rounded
// down, as xrpld's swapAssetIn does.
func swapAssetIn(poolIn, poolOut, assetIn Amount, tfee uint16) (Amount, error) {
	numerator := poolIn.number(Upward).Mul(poolOut.number(Upward), Upward)
	fee := getFee(tfee, Upward)
	denom := poolIn.number(Downward).Add(
		assetIn.number(Downward).Mul(Int(1, Downward).Sub(fee, Downward), Downward), Downward)
	if denom.Sign() <= 0 {
		return toAmount(poolOut.Asset, Zero, Downward)
	}
	ratio := numerator.Div(denom, Upward)
	swapOut := poolOut.number(Downward).Sub(ratio, Downward)
	if swapOut.Sign() < 0 {
		return toAmount(poolOut.Asset, Zero, Downward)
	}
	return toAmount(poolOut.Asset, swapOut, Downward)
}

// swapAssetOut is what swapping exactly assetOut out of the pool costs in the other asset,
// rounded up, as xrpld's swapAssetOut does.
func swapAssetOut(poolIn, poolOut, assetOut Amount, tfee uint16) (Amount, error) {
	numerator := poolIn.number(Upward).Mul(poolOut.number(Upward), Upward)
	denom := poolOut.number(Downward).Sub(assetOut.number(Downward), Downward)
	if denom.Sign() <= 0 {
		return Amount{}, ErrTooLarge
	}
	ratio := numerator.Div(denom, Upward)
	numerator2 := ratio.Sub(poolIn.number(Upward), Upward)
	fee := getFee(tfee, Upward)
	feeMult := Int(1, Downward).Sub(fee, Downward)
	swapIn := numerator2.Div(feeMult, Upward)
	if swapIn.Sign() < 0 {
		return toAmount(poolIn.Asset, Zero, Upward)
	}
	return toAmount(poolIn.Asset, swapIn, Upward)
}

// SwapIn quotes a swap of exactly in, at a trading fee of fee, in units of 1/100,000. The pool's
// own fee is p.TradingFee, and p.FeeFor gives the fee for a given account.
func SwapIn(p *Pool, in Amount, fee uint16) (*Quote, error) {
	poolIn, poolOut, err := liquid(p, in)
	if err != nil {
		return nil, err
	}
	out, err := swapAssetIn(poolIn, poolOut, in, fee)
	if err != nil {
		return nil, err
	}
	if out.Sign() <= 0 {
		return nil, fmt.Errorf("%s: %w", in, ErrTooSmall)
	}
	return quote(poolIn, poolOut, in, out, fee), nil
}

// SwapOut quotes a swap for exactly out, at a trading fee of fee.
func SwapOut(p *Pool, out Amount, fee uint16) (*Quote, error) {
	if err := p.usable(); err != nil {
		return nil, err
	}
	poolOut, poolIn, err := p.balances(out.Asset)
	if err != nil {
		return nil, err
	}
	if out.Sign() <= 0 {
		return nil, fmt.Errorf("%s isn't more than 0", out)
	}
	if out.Cmp(poolOut) >= 0 {
		return nil, fmt.Errorf("%s: %w, %s", out, ErrTooLarge, poolOut)
	}
	in, err := swapAssetOut(poolIn, poolOut, out, fee)
	if err != nil {
		return nil, err
	}
	// Only a pool with a balance too small for the ledger to hold could make a swap cost nothing.
	if in.Sign() <= 0 {
		return nil, fmt.Errorf("%s: %w", out, ErrTooSmall)
	}
	return quote(poolIn, poolOut, in, out, fee), nil
}

// Depth quotes swaps of each of sizes into the pool, to show how the price moves with size.
func Depth(p *Pool, sizes []Amount, fee uint16) ([]Quote, error) {
	quotes := make([]Quote, 0, len(sizes))
	for _, s := range sizes {
		q, err := SwapIn(p, s, fee)
		if err != nil {
			return nil, err
		}
		quotes = append(quotes, *q)
	}
	return quotes, nil
}

// liquid gives the pool's balances for a swap of in, checking the pool and the amount.
func liquid(p *Pool, in Amount) (Amount, Amount, error) {
	if err := p.usable(); err != nil {
		return Amount{}, Amount{}, err
	}
	poolIn, poolOut, err := p.balances(in.Asset)
	if err != nil {
		return Amount{}, Amount{}, err
	}
	if in.Sign() <= 0 {
		return Amount{}, Amount{}, fmt.Errorf("%s isn't more than 0", in)
	}
	return poolIn, poolOut, nil
}

// usable refuses a pool with nothing in it, or a fee no pool can have.
func (p *Pool) usable() error {
	if p == nil || p.Asset.Sign() <= 0 || p.Asset2.Sign() <= 0 || p.LPTokens.Sign() <= 0 {
		return ErrEmptyPool
	}
	return nil
}

func quote(poolIn, poolOut, in, out Amount, fee uint16) *Quote {
	q := &Quote{
		In: in, Out: out,
		Fee:       new(big.Rat).Mul(units(in), big.NewRat(int64(fee), 100_000)),
		SpotPrice: new(big.Rat).Quo(units(poolOut), units(poolIn)),
		Price:     new(big.Rat).Quo(units(out), units(in)),
	}
	ratio := new(big.Rat).Quo(q.Price, q.SpotPrice)
	q.Impact = new(big.Rat).Sub(big.NewRat(1, 1), ratio)
	return q
}
