package ammlens

import (
	"errors"
	"fmt"
	"math"
)

// This file holds single-asset deposits and withdrawals as xrpld 3.4.1 works them out, with
// fixAMMv1_1 and fixAMMv1_3 enabled: lpTokensOut, ammAssetIn, lpTokensIn, ammAssetOut and the
// adjustments around them, in src/libxrpl/ledger/helpers/AMMHelpers.cpp, as AMMDeposit's
// singleDeposit and AMMWithdraw's singleWithdraw use them. It also compares a position with
// having kept the assets.

// txMode is the rounding mode a transaction runs in, outside the steps that choose their own.
const txMode = ToNearest

// ErrInvalidTokens is a deposit or withdrawal too small to come to any LP tokens, which the ledger
// refuses with tecAMM_INVALID_TOKENS.
var ErrInvalidTokens = errors.New("too small to come to any LP tokens")

// Deposit is what a single-asset deposit puts in, and the LP tokens it gets.
type Deposit struct {
	Amount Amount
	Tokens Amount
}

// Withdrawal is what a single-asset withdrawal takes out, and the LP tokens it gives back.
type Withdrawal struct {
	Amount Amount
	Tokens Amount
}

func feeMult(tfee uint16) Number {
	return Int(1, txMode).Sub(getFee(tfee, txMode), txMode)
}

func feeMultHalf(tfee uint16) Number {
	return Int(1, txMode).Sub(getFee(tfee, txMode).Div(Int(2, txMode), txMode), txMode)
}

// multiply is amount × frac, rounded in mode, as xrpld's multiply does.
func multiply(amount Amount, frac Number, mode Mode) (Amount, error) {
	return toAmount(amount.Asset, amount.number(mode).Mul(frac, mode), mode)
}

// adjustLPTokens cancels the precision lost in adding tokens to the LP balance, or taking them
// from it, by working out the change from the new balance, rounded down.
func adjustLPTokens(balance, tokens Amount, deposit bool) (Amount, error) {
	if deposit {
		sum, err := balance.plus(tokens, Downward)
		if err != nil {
			return Amount{}, err
		}
		return sum.minus(balance, Downward)
	}
	diff, err := tokens.minus(balance, Downward)
	if err != nil {
		return Amount{}, err
	}
	return diff.plus(balance, Downward)
}

// lpTokensOut is equation 3 of the AMM's specification: the LP tokens for depositing b of an asset
// whose balance is bal, with t LP tokens outstanding, rounded down.
func lpTokensOut(bal, b, t Amount, tfee uint16) (Amount, error) {
	m := txMode
	f1 := feeMult(tfee)
	f2 := feeMultHalf(tfee).Div(f1, m)
	r := b.number(m).Div(bal.number(m), m)
	c := f2.Mul(f2, m).Add(r.Div(f1, m), m).Root2(m).Sub(f2, m)
	frac := r.Sub(c, m).Div(Int(1, m).Add(c, m), m)
	return multiply(t, frac, Downward)
}

// ammAssetIn is equation 4, which solves equation 3 for the deposit: what must be deposited of an
// asset whose balance is bal for tokens LP tokens, rounded up.
func ammAssetIn(bal, t, tokens Amount, tfee uint16) (Amount, error) {
	m := txMode
	f1 := feeMult(tfee)
	f2 := feeMultHalf(tfee).Div(f1, m)
	t1 := tokens.number(m).Div(t.number(m), m)
	t2 := Int(1, m).Add(t1, m)
	d := f2.Sub(t1.Div(t2, m), m)
	a := Int(1, m).Div(t2.Mul(t2, m), m)
	b := Int(2, m).Mul(d, m).Div(t2, m).Sub(Int(1, m).Div(f1, m), m)
	c := d.Mul(d, m).Sub(f2.Mul(f2, m), m)
	frac := solveQuadratic(a, b, c)
	return multiply(bal, frac, Upward)
}

// solveQuadratic is the larger root of a·x² + b·x + c, as solveQuadraticEq gives it.
func solveQuadratic(a, b, c Number) Number {
	m := txMode
	discriminant := b.Mul(b, m).Sub(Int(4, m).Mul(a, m).Mul(c, m), m)
	return b.Neg().Add(discriminant.Root2(m), m).Div(Int(2, m).Mul(a, m), m)
}

// lpTokensIn is equation 7: the LP tokens a withdrawal of b, from an asset whose balance is bal,
// gives back, rounded up.
func lpTokensIn(bal, b, t Amount, tfee uint16) (Amount, error) {
	m := txMode
	fr := b.number(m).Div(bal.number(m), m)
	f1 := getFee(tfee, m)
	c := fr.Mul(f1, m).Add(Int(2, m), m).Sub(f1, m)
	frac := c.Sub(c.Mul(c, m).Sub(Int(4, m).Mul(fr, m), m).Root2(m), m).Div(Int(2, m), m)
	return multiply(t, frac, Upward)
}

// ammAssetOut is equation 8, which solves equation 7 for the withdrawal: what tokens LP tokens
// withdraw of an asset whose balance is bal, rounded down.
func ammAssetOut(bal, t, tokens Amount, tfee uint16) (Amount, error) {
	m := txMode
	f := getFee(tfee, m)
	t1 := tokens.number(m).Div(t.number(m), m)
	frac := t1.Mul(t1, m).Sub(t1.Mul(Int(2, m).Sub(f, m), m), m).Div(t1.Mul(f, m).Sub(Int(1, m), m), m)
	return multiply(bal, frac, Downward)
}

// adjust is adjustAssetInByTokens, for a deposit, and adjustAssetOutByTokens, for a withdrawal:
// the amount the tokens really come to, and if rounding made that more than asked for, a little
// less asked for and the tokens worked out again.
func adjust(bal, amount, t, tokens Amount, tfee uint16, deposit bool) (Amount, Amount, error) {
	assetFor := ammAssetOut
	tokensFor := lpTokensIn
	if deposit {
		assetFor, tokensFor = ammAssetIn, lpTokensOut
	}
	assetAdj, err := assetFor(bal, t, tokens, tfee)
	if err != nil {
		return Amount{}, Amount{}, err
	}
	tokensAdj := tokens
	if assetAdj.Cmp(amount) > 0 {
		over, err := assetAdj.minus(amount, txMode)
		if err != nil {
			return Amount{}, Amount{}, err
		}
		less, err := amount.minus(over, txMode)
		if err != nil {
			return Amount{}, Amount{}, err
		}
		tk, err := tokensFor(bal, less, t, tfee)
		if err != nil {
			return Amount{}, Amount{}, err
		}
		if tokensAdj, err = adjustLPTokens(t, tk, deposit); err != nil {
			return Amount{}, Amount{}, err
		}
		if assetAdj, err = assetFor(bal, t, tokensAdj, tfee); err != nil {
			return Amount{}, Amount{}, err
		}
	}
	if assetAdj.Cmp(amount) > 0 {
		assetAdj = amount
	}
	return tokensAdj, assetAdj, nil
}

// DepositSingle works out a deposit of one asset, as the ledger's AMMDeposit with tfSingleAsset
// does it: the LP tokens it gets, and what it actually takes, which may be a little less than
// in. fee is the depositor's trading fee: p.TradingFee, or p.FeeFor its account.
func DepositSingle(p *Pool, in Amount, fee uint16) (*Deposit, error) {
	bal, _, err := liquid(p, in)
	if err != nil {
		return nil, err
	}
	tokens, err := lpTokensOut(bal, in, p.LPTokens, fee)
	if err != nil {
		return nil, err
	}
	if tokens, err = adjustLPTokens(p.LPTokens, tokens, true); err != nil {
		return nil, err
	}
	if tokens.Sign() <= 0 {
		return nil, ErrInvalidTokens
	}
	tokensAdj, amountAdj, err := adjust(bal, in, p.LPTokens, tokens, fee, true)
	if err != nil {
		return nil, err
	}
	if tokensAdj.Sign() <= 0 || amountAdj.Sign() <= 0 {
		return nil, ErrInvalidTokens
	}
	return &Deposit{Amount: amountAdj, Tokens: tokensAdj}, nil
}

// WithdrawSingle works out a withdrawal of out, of one asset, as the ledger's AMMWithdraw with
// tfSingleAsset does it: the LP tokens it gives back, and what it actually pays, which may be a
// little less than out.
func WithdrawSingle(p *Pool, out Amount, fee uint16) (*Withdrawal, error) {
	bal, _, err := liquid(p, out)
	if err != nil {
		return nil, err
	}
	if out.Cmp(bal) >= 0 {
		return nil, fmt.Errorf("%s: %w, %s", out, ErrTooLarge, bal)
	}
	tokens, err := lpTokensIn(bal, out, p.LPTokens, fee)
	if err != nil {
		return nil, err
	}
	if tokens, err = adjustLPTokens(p.LPTokens, tokens, false); err != nil {
		return nil, err
	}
	if tokens.Sign() <= 0 {
		return nil, ErrInvalidTokens
	}
	tokensAdj, amountAdj, err := adjust(bal, out, p.LPTokens, tokens, fee, false)
	if err != nil {
		return nil, err
	}
	if tokensAdj.Sign() <= 0 || amountAdj.Sign() <= 0 {
		return nil, ErrInvalidTokens
	}
	if tokensAdj.Cmp(p.LPTokens) >= 0 {
		return nil, fmt.Errorf("that would take every LP token: %w", ErrTooLarge)
	}
	return &Withdrawal{Amount: amountAdj, Tokens: tokensAdj}, nil
}

// Position is what a provider put into a pool, and the LP tokens it holds for it.
type Position struct {
	Deposited  Amount
	Deposited2 Amount
	Tokens     Amount
}

// Outcome compares a position with having kept what was deposited. Values are in units of the
// pool's first asset, at the pool's price now. These are estimates for reading, in floating point:
// unlike the quotes, the ledger doesn't compute them.
type Outcome struct {
	// Value is what the position's share of the pool is worth, and Held what the deposits would be
	// worth had they been kept.
	Value float64
	Held  float64
	// Change is Value over Held, less one: what providing liquidity gained or lost.
	Change float64
	// FeesEarned is how much the pool's invariant per LP token has grown since the deposit: what
	// fees added. ImpermanentLoss is what the price's move took away, which is never more than zero.
	// The two split Change exactly for a deposit made in the pool's proportions.
	FeesEarned      float64
	ImpermanentLoss float64
}

// Evaluate compares a position with having kept its deposits.
func Evaluate(p *Pool, pos Position) (*Outcome, error) {
	if err := p.usable(); err != nil {
		return nil, err
	}
	if pos.Deposited.Asset != p.Asset.Asset || pos.Deposited2.Asset != p.Asset2.Asset || pos.Tokens.Asset != p.LPTokens.Asset {
		return nil, errors.New("the position isn't in this pool's assets and LP token")
	}
	if pos.Tokens.Sign() <= 0 || pos.Tokens.Cmp(p.LPTokens) > 0 {
		return nil, errors.New("the position's LP tokens must be more than 0, and no more than the pool's")
	}
	f := func(a Amount) float64 { v, _ := units(a).Float64(); return v }
	b1, b2, total, tokens := f(p.Asset), f(p.Asset2), f(p.LPTokens), f(pos.Tokens)
	d1, d2 := f(pos.Deposited), f(pos.Deposited2)
	if d1 < 0 || d2 < 0 || d1+d2 == 0 {
		return nil, errors.New("the position's deposits must not be negative, and not both 0")
	}
	price := b2 / b1
	share := tokens / total
	o := &Outcome{Value: share * (b1 + b2/price), Held: d1 + d2/price}
	o.Change = o.Value/o.Held - 1
	if d1 > 0 && d2 > 0 {
		now := math.Sqrt(b1*b2) / total
		then := math.Sqrt(d1*d2) / tokens
		o.FeesEarned = now/then - 1
		o.ImpermanentLoss = (1+o.Change)/(1+o.FeesEarned) - 1
	} else {
		o.ImpermanentLoss = o.Change
	}
	return o, nil
}
