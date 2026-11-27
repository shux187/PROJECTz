package ammlens

import "testing"

func num(t *testing.T, mantissa int64, exponent int) Number {
	t.Helper()
	return NewNumber(mantissa, exponent, ToNearest)
}

// Division keeps 16 digits, and each mode rounds the 17th its own way.
func TestDivisionRoundsInEachMode(t *testing.T) {
	third := map[Mode]string{
		ToNearest:   "3333333333333333e-16",
		TowardsZero: "3333333333333333e-16",
		Downward:    "3333333333333333e-16",
		Upward:      "3333333333333334e-16",
	}
	for mode, want := range third {
		if got := Int(1, mode).Div(Int(3, mode), mode).String(); got != want {
			t.Errorf("mode %d: 1/3 = %s, want %s", mode, got, want)
		}
	}
	// A negative quotient rounds the other way for Downward and Upward.
	if got := Int(-1, Downward).Div(Int(3, Downward), Downward).String(); got != "-3333333333333334e-16" {
		t.Errorf("-1/3 downward = %s", got)
	}
	if got := Int(-1, Upward).Div(Int(3, Upward), Upward).String(); got != "-3333333333333333e-16" {
		t.Errorf("-1/3 upward = %s", got)
	}
}

// A sum that needs 17 digits keeps 16, rounded in the mode asked for.
func TestAdditionRoundsTheDigitItDrops(t *testing.T) {
	big := num(t, 1, 16)
	cases := map[Mode]string{ToNearest: "1e16", Downward: "1e16", Upward: "1000000000000001e1"}
	for mode, want := range cases {
		if got := big.Add(Int(1, mode), mode).String(); got != want {
			t.Errorf("mode %d: 1e16 + 1 = %s, want %s", mode, got, want)
		}
	}
	// Subtracting a small amount from a large one. Rounding down takes one from the mantissa and
	// then shifts in a zero, not the digit dropped, so 10^16 - 1 comes to 9,999,999,999,999,990, as
	// it does in xrpld.
	cases = map[Mode]string{ToNearest: "1e16", Downward: "999999999999999e1", Upward: "1e16"}
	for mode, want := range cases {
		if got := big.Sub(Int(1, mode), mode).String(); got != want {
			t.Errorf("mode %d: 1e16 - 1 = %s, want %s", mode, got, want)
		}
	}
	if got := num(t, 5, 0).Add(num(t, -5, 0), ToNearest); !got.IsZero() {
		t.Errorf("5 - 5 = %s", got)
	}
}

func TestMultiplication(t *testing.T) {
	x := num(t, 3333333333333333, -16)
	if got := x.Mul(Int(3, ToNearest), ToNearest).String(); got != "9999999999999999e-16" {
		t.Errorf("got %s", got)
	}
	y := num(t, 1234567890123457, -15)
	if got := y.Mul(y, Downward).String(); got != "1524157875323884e-15" {
		t.Errorf("down: got %s", got)
	}
	if got := y.Mul(y, Upward).String(); got != "1524157875323885e-15" {
		t.Errorf("up: got %s", got)
	}
}

func TestSquareRoot(t *testing.T) {
	if got := Int(2, ToNearest).Root2(ToNearest).String(); got != "1414213562373095e-15" {
		t.Errorf("√2 = %s", got)
	}
	if got := Int(144, ToNearest).Root2(ToNearest).String(); got != "12" {
		t.Errorf("√144 = %s", got)
	}
	if got := num(t, 1, -6).Root2(ToNearest).String(); got != "1e-3" {
		t.Errorf("√1e-6 = %s", got)
	}
}

func TestConversionToAnInteger(t *testing.T) {
	cases := []struct {
		x    Number
		mode Mode
		want int64
	}{
		{num(t, 25, -1), ToNearest, 2},
		{num(t, 35, -1), ToNearest, 4},
		{num(t, 21, -1), Upward, 3},
		{num(t, 29, -1), Downward, 2},
		{num(t, -21, -1), Downward, -3},
		{num(t, -21, -1), Upward, -2},
		{num(t, 123, 2), ToNearest, 12300},
		{num(t, 1, -40), Upward, 1},
		{num(t, 1, -40), ToNearest, 0},
	}
	for _, c := range cases {
		if got, err := c.x.Int64(c.mode); err != nil || got != c.want {
			t.Errorf("%s in mode %d = %d, %v, want %d", c.x, c.mode, got, err, c.want)
		}
	}
	if _, err := num(t, 1, 19).Int64(ToNearest); err == nil {
		t.Error("1e19 fit in 63 bits")
	}
}

func TestComparison(t *testing.T) {
	ordered := []Number{num(t, -2, 0), num(t, -1, 0), Zero, num(t, 1, -20), num(t, 1, 0), num(t, 15, -1), num(t, 2, 0)}
	for i := range ordered {
		for j := range ordered {
			if got, want := ordered[i].Cmp(ordered[j]), compareInts(i, j); got != want {
				t.Errorf("%s vs %s: %d, want %d", ordered[i], ordered[j], got, want)
			}
		}
	}
}

func compareInts(a, b int) int {
	switch {
	case a < b:
		return -1
	case a > b:
		return 1
	default:
		return 0
	}
}
