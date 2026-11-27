package ammlens

import (
	"errors"
	"fmt"
	"math"
	"math/bits"
	"strconv"
)

// This file ports xrpld's Number: a decimal floating-point number with a 16-digit mantissa, whose
// every operation rounds in a mode the caller chooses. The AMM's arithmetic is done in it, with
// the rounding mode switched from step to step, so matching the ledger to the drop means doing the
// same arithmetic, the same way. It follows xrpld 3.4.1's src/libxrpl/basics/Number.cpp, at the
// "small" mantissa scale, which the ledger uses unless SingleAssetVault or LendingProtocol is
// enabled. Mainnet has neither.

// Mode is how an operation rounds a result that doesn't fit in 16 digits.
type Mode int

const (
	// ToNearest rounds to the nearest, and a tie to an even mantissa.
	ToNearest Mode = iota
	// TowardsZero drops the extra digits.
	TowardsZero
	// Downward rounds towards minus infinity.
	Downward
	// Upward rounds towards plus infinity.
	Upward
)

const (
	minMantissa uint64 = 1_000_000_000_000_000
	maxMantissa uint64 = 9_999_999_999_999_999
	minExponent        = -32768
	maxExponent        = 32768
	maxRep      uint64 = math.MaxInt64
	// zeroExponent is zero's exponent, so that zero has one representation.
	zeroExponent = math.MinInt32
)

// ErrOverflow is a result too large for a Number, or for the amount it's turned into.
var ErrOverflow = errors.New("overflow")

// Number is a decimal number, sign × mantissa × 10^exponent, with the mantissa between 10^15 and
// 10^16-1, or zero.
type Number struct {
	neg  bool
	mant uint64
	exp  int
}

// Zero is the number 0.
var Zero = Number{exp: zeroExponent}

// one is 1, as Number::one() writes it.
var one = Number{mant: minMantissa, exp: -15}

// NewNumber is mantissa × 10^exponent, rounded to 16 digits in mode.
func NewNumber(mantissa int64, exponent int, mode Mode) Number {
	neg := mantissa < 0
	var m uint64
	if neg {
		// -(mantissa+1) is at least 0, and fits even for math.MinInt64.
		m = uint64(-(mantissa + 1)) + 1 // #nosec G115 -- non-negative, as above
	} else {
		m = uint64(mantissa) // #nosec G115 -- non-negative
	}
	return normalize(neg, u128{lo: m}, exponent, mode)
}

// Int is v, rounded to 16 digits in mode.
func Int(v int64, mode Mode) Number {
	return NewNumber(v, 0, mode)
}

// Mantissa and Exponent give the number as mantissa × 10^exponent, with a signed mantissa.
func (x Number) Mantissa() int64 {
	// A mantissa is at most 10^16-1, far inside int64.
	if x.neg {
		return -int64(x.mant) // #nosec G115 -- at most 10^16-1
	}
	return int64(x.mant) // #nosec G115 -- at most 10^16-1
}

// Exponent is the number's exponent, which is meaningless for zero.
func (x Number) Exponent() int { return x.exp }

// IsZero says whether the number is 0.
func (x Number) IsZero() bool { return x.mant == 0 }

// Sign is -1, 0 or 1.
func (x Number) Sign() int {
	switch {
	case x.neg:
		return -1
	case x.mant == 0:
		return 0
	default:
		return 1
	}
}

// Neg is -x.
func (x Number) Neg() Number {
	if x.mant != 0 {
		x.neg = !x.neg
	}
	return x
}

// Equal says whether x and y are the same number.
func (x Number) Equal(y Number) bool { return x == y }

// Less says whether x < y, as Number's operator< does.
func (x Number) Less(y Number) bool {
	if x.neg != y.neg {
		return x.neg
	}
	if x.mant == 0 {
		return y.mant > 0
	}
	if y.mant == 0 {
		return false
	}
	if x.exp > y.exp {
		return x.neg
	}
	if x.exp < y.exp {
		return !x.neg
	}
	if x.neg {
		return x.mant > y.mant
	}
	return x.mant < y.mant
}

// Cmp is -1, 0 or 1 as x is less than, equal to or greater than y.
func (x Number) Cmp(y Number) int {
	switch {
	case x.Less(y):
		return -1
	case y.Less(x):
		return 1
	default:
		return 0
	}
}

// String writes the number as mantissa e exponent, with the mantissa's trailing zeros dropped.
func (x Number) String() string {
	if x.mant == 0 {
		return "0"
	}
	m, e := x.mant, x.exp
	for m%10 == 0 {
		m /= 10
		e++
	}
	s := strconv.FormatUint(m, 10)
	if x.neg {
		s = "-" + s
	}
	if e != 0 {
		s += "e" + strconv.Itoa(e)
	}
	return s
}

// u128 is an unsigned 128-bit integer, for the products and sums that pass 64 bits.
type u128 struct{ hi, lo uint64 }

func (u u128) isZero() bool { return u.hi == 0 && u.lo == 0 }

// above says whether u > v.
func (u u128) above(v uint64) bool { return u.hi != 0 || u.lo > v }

// below says whether u < v.
func (u u128) below(v uint64) bool { return u.hi == 0 && u.lo < v }

// divmod10 divides u by 10, returning the remainder.
func (u *u128) divmod10() uint {
	hi, r := bits.Div64(0, u.hi, 10)
	lo, r := bits.Div64(r, u.lo, 10)
	u.hi, u.lo = hi, lo
	return uint(r)
}

// times10 multiplies u by 10.
func (u *u128) times10() {
	hi, lo := bits.Mul64(u.lo, 10)
	u.hi, u.lo = u.hi*10+hi, lo
}

// guard holds the digits an operation drops, up to sixteen of them, and whether any non-zero
// digit was dropped beyond those, to round the result as Number::Guard does.
type guard struct {
	digits uint64 // the dropped digits, most recently dropped in the top four bits
	xbit   bool   // a non-zero digit was shifted off the end
	sbit   bool   // the dropped digits belong to a negative number
}

func (g *guard) push(d uint) {
	g.xbit = g.xbit || g.digits&0xF != 0
	g.digits >>= 4
	g.digits |= uint64(d&0xF) << 60
}

func (g *guard) pop() uint64 {
	d := g.digits >> 60
	g.digits <<= 4
	return d
}

func (g *guard) unrecoverable() bool { return g.digits == 0 }

func (g *guard) empty() bool { return g.unrecoverable() && !g.xbit }

type rounding int

const (
	roundDown rounding = iota - 1
	roundEven
	roundUp
)

func (g *guard) round(mode Mode) rounding {
	switch {
	case mode == TowardsZero:
		return roundDown
	case (mode == Downward && !g.sbit) || (mode == Upward && g.sbit):
		return roundDown
	case mode == Downward || mode == Upward:
		if g.empty() {
			return roundDown
		}
		return roundUp
	case g.digits > 0x5000_0000_0000_0000:
		return roundUp
	case g.digits < 0x5000_0000_0000_0000:
		return roundDown
	case g.xbit:
		return roundUp
	default:
		return roundEven
	}
}

func (g *guard) dropDigit(m *u128, e *int) {
	g.push(m.divmod10())
	*e++
}

func (g *guard) dropDigit64(m *uint64, e *int) {
	g.push(uint(*m % 10))
	*m /= 10
	*e++
}

func (g *guard) dropDigitsTo(m *uint64, e *int, target int) {
	for *e < target {
		if *m == 0 && g.unrecoverable() {
			*e = target
			return
		}
		g.dropDigit64(m, e)
	}
}

// roundUp rounds m away from zero if the guard says so, as Guard::doRoundUp does.
func (g *guard) roundUp(neg *bool, m *uint64, e *int, mode Mode) {
	if r := g.round(mode); r == roundUp || (r == roundEven && *m&1 == 1) {
		*m++
		if *m > maxMantissa || *m > maxRep {
			*m /= 10
			*e++
		}
	}
	bringIntoRange(neg, m, e)
	if *e > maxExponent {
		panic(ErrOverflow)
	}
}

// roundDown rounds m towards zero if the guard says so, as Guard::doRoundDown does.
func (g *guard) roundDown(neg *bool, m *uint64, e *int, mode Mode) {
	if r := g.round(mode); r == roundUp || (r == roundEven && *m&1 == 1) {
		*m--
		if *m < minMantissa {
			*m *= 10
			*e--
		}
	}
	bringIntoRange(neg, m, e)
}

func bringIntoRange(neg *bool, m *uint64, e *int) {
	if *m < minMantissa {
		*m *= 10
		*e--
	}
	if *e < minExponent {
		*neg, *m, *e = false, 0, zeroExponent
	}
}

// normalize brings a sign, mantissa and exponent into range, rounding in mode, as doNormalize does.
func normalize(neg bool, mantissa u128, e int, mode Mode) Number {
	if mantissa.isZero() {
		return Zero
	}
	m := mantissa
	for m.below(minMantissa) && e > minExponent {
		m.times10()
		e--
	}
	g := guard{sbit: neg}
	for m.above(maxMantissa) {
		if e >= maxExponent {
			panic(ErrOverflow)
		}
		g.dropDigit(&m, &e)
	}
	if e < minExponent || m.below(minMantissa) {
		return Zero
	}
	small := m.lo
	g.roundUp(&neg, &small, &e, mode)
	if small == 0 {
		return Zero
	}
	return Number{neg: neg, mant: small, exp: e}
}

// Add is x + y, rounded in mode.
func (x Number) Add(y Number, mode Mode) Number {
	switch {
	case y.mant == 0:
		return x
	case x.mant == 0:
		return y
	case x == y.Neg():
		return Zero
	}
	xn, xm, xe := x.neg, x.mant, x.exp
	yn, ym, ye := y.neg, y.mant, y.exp
	var g guard
	if xe < ye {
		g.sbit = xn
		g.dropDigitsTo(&xm, &xe, ye)
	} else if xe > ye {
		g.sbit = yn
		g.dropDigitsTo(&ym, &ye, xe)
	}
	if xn == yn {
		xm += ym
		if xm > maxMantissa || xm > maxRep {
			g.dropDigit64(&xm, &xe)
		}
		g.roundUp(&xn, &xm, &xe, mode)
	} else {
		if xm > ym {
			xm -= ym
		} else {
			xm = ym - xm
			xe = ye
			xn = yn
		}
		for xm < minMantissa && xm*10 <= maxRep {
			xm = xm*10 - g.pop()
			xe--
		}
		g.roundDown(&xn, &xm, &xe, mode)
	}
	return normalize(xn, u128{lo: xm}, xe, mode)
}

// Sub is x - y, rounded in mode.
func (x Number) Sub(y Number, mode Mode) Number { return x.Add(y.Neg(), mode) }

// Mul is x × y, rounded in mode.
func (x Number) Mul(y Number, mode Mode) Number {
	if x.mant == 0 || y.mant == 0 {
		return Zero
	}
	hi, lo := bits.Mul64(x.mant, y.mant)
	zm := u128{hi, lo}
	ze := x.exp + y.exp
	zn := x.neg != y.neg
	g := guard{sbit: zn}
	for zm.above(maxMantissa) || zm.above(maxRep) {
		g.dropDigit(&zm, &ze)
	}
	m := zm.lo
	g.roundUp(&zn, &m, &ze, mode)
	return normalize(zn, u128{lo: m}, ze, mode)
}

// Div is x / y, rounded in mode. Like Number, it divides with 17 extra digits and drops the
// remainder, which the rounding never sees.
func (x Number) Div(y Number, mode Mode) Number {
	if y.mant == 0 {
		panic(errors.New("number: divide by 0"))
	}
	if x.mant == 0 {
		return Zero
	}
	const factor = 100_000_000_000_000_000 // 10^17
	hi, lo := bits.Mul64(x.mant, factor)
	q, _ := bits.Div64(hi, lo, y.mant)
	return normalize(x.neg != y.neg, u128{lo: q}, x.exp-y.exp-17, mode)
}

// shift is x × 10^delta, with the same mantissa.
func (x Number) shift(delta int) Number {
	if x.mant == 0 {
		return x
	}
	e := x.exp + delta
	if e >= maxExponent {
		panic(ErrOverflow)
	}
	if e < minExponent {
		return Zero
	}
	x.exp = e
	return x
}

// Root2 is the square root of x, worked out by Newton's method with every step rounded in mode,
// as root2 does.
func (x Number) Root2(mode Mode) Number {
	if x == one {
		return x
	}
	if x.neg {
		panic(errors.New("number: the square root of a negative number"))
	}
	if x.mant == 0 {
		return x
	}
	e := x.exp + 15 + 1
	if e%2 != 0 {
		e++
	}
	f := x.shift(-e)
	r := Int(-60, mode).Mul(f, mode).Add(Int(144, mode), mode).Mul(f, mode).Add(Int(18, mode), mode).Div(Int(105, mode), mode)
	rm1 := Zero
	var rm2 Number
	for {
		rm2 = rm1
		rm1 = r
		r = r.Add(f.Div(r, mode), mode).Div(Int(2, mode), mode)
		if r == rm1 || r == rm2 {
			break
		}
	}
	return r.shift(e / 2)
}

// Int64 rounds x to a whole number in mode, as Number's conversion to an integer does. It returns
// ErrOverflow if that doesn't fit in 63 bits.
func (x Number) Int64(mode Mode) (int64, error) {
	if x.mant == 0 {
		return 0, nil
	}
	drops, offset := x.mant, x.exp
	g := guard{sbit: x.neg}
	if offset < 0 {
		g.dropDigitsTo(&drops, &offset, 0)
	}
	for ; offset > 0; offset-- {
		if drops > maxRep/10 {
			return 0, fmt.Errorf("%s: %w", x, ErrOverflow)
		}
		drops *= 10
	}
	if r := g.round(mode); r == roundUp || (r == roundEven && drops&1 == 1) {
		if drops >= maxRep {
			return 0, fmt.Errorf("%s: %w", x, ErrOverflow)
		}
		drops++
	}
	// drops is at most maxRep, which is math.MaxInt64.
	if x.neg {
		return -int64(drops), nil // #nosec G115 -- at most math.MaxInt64, as checked above
	}
	return int64(drops), nil // #nosec G115 -- at most math.MaxInt64, as checked above
}
