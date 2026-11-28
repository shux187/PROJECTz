package ammlens

import (
	"encoding/json"
	"errors"
	"math"
	"math/big"
	"math/rand/v2"
	"strconv"
	"strings"
	"testing"
)

// An issuer and an AMM account with valid checksums, from the XRP Ledger's documentation.
const (
	issuer = "rvYAfWj5gh67oV6fW32ZzP3Aw4Eubs59B"
	ammAcc = "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh"
)

var (
	usd = Asset{Currency: "USD", Issuer: issuer}
	lpt = Asset{Currency: "03930D02208264E2E40EC1B0C09E4DB96EE197B1", Issuer: ammAcc}
)

func token(t testing.TB, a Asset, value string) Amount {
	t.Helper()
	v, err := parseValue(value)
	if err != nil {
		t.Fatal(err)
	}
	amount, err := Token(a, v)
	if err != nil {
		t.Fatal(err)
	}
	return amount
}

func testPool(t testing.TB, drops int64, dollars, tokens string, fee uint16) *Pool {
	t.Helper()
	return &Pool{
		Account: ammAcc, Asset: Drops(drops), Asset2: token(t, usd, dollars),
		LPTokens: token(t, lpt, tokens), TradingFee: fee,
	}
}

// exactOut is what a swap of in delivers with no rounding at all, and exactIn what a swap for out
// costs, from the constant product formula.
func exactOut(poolIn, poolOut, in *big.Rat, fee uint16) *big.Rat {
	f := new(big.Rat).Sub(big.NewRat(1, 1), big.NewRat(int64(fee), 100_000))
	denom := new(big.Rat).Add(poolIn, new(big.Rat).Mul(in, f))
	ratio := new(big.Rat).Quo(new(big.Rat).Mul(poolIn, poolOut), denom)
	return ratio.Sub(poolOut, ratio)
}

func exactIn(poolIn, poolOut, out *big.Rat, fee uint16) *big.Rat {
	f := new(big.Rat).Sub(big.NewRat(1, 1), big.NewRat(int64(fee), 100_000))
	ratio := new(big.Rat).Quo(new(big.Rat).Mul(poolIn, poolOut), new(big.Rat).Sub(poolOut, out))
	return ratio.Sub(ratio, poolIn).Quo(ratio, f)
}

// randomPool is a pool of XRP and USD of a random size, with a random fee.
func randomPool(t testing.TB, rng *rand.Rand) *Pool {
	drops := 1_000_000 + rng.Int64N(50_000_000_000_000)
	dollars := NewNumber(1_000_000_000_000_000+rng.Int64N(8_999_999_999_999_999), -12-rng.IntN(8), ToNearest)
	p := testPool(t, drops, "1", "1", uint16(rng.IntN(1001))) // #nosec G115 -- at most 1000
	p.Asset2 = Amount{Asset: usd, Value: dollars}
	product := new(big.Rat).Mul(p.Asset.Rat(), p.Asset2.Rat())
	root, _ := product.Float64()
	p.LPTokens = Amount{Asset: lpt, Value: NewNumber(int64(math.Sqrt(root)), 0, ToNearest)}
	return p
}

// randomShare is between a millionth of the balance and nine tenths of it.
func randomShare(t testing.TB, rng *rand.Rand, balance Amount) Amount {
	frac := math.Pow(10, -6*rng.Float64())
	if frac > 0.9 {
		frac = 0.9
	}
	if balance.Asset.IsXRP() {
		return Drops(max(1, int64(float64(balance.Drops)*frac)))
	}
	f := NewNumber(int64(frac*1e15), -15, ToNearest)
	a, err := Token(balance.Asset, balance.Value.Mul(f, ToNearest))
	if err != nil {
		t.Fatal(err)
	}
	return a
}

// precision is how far a quote may stray from the exact arithmetic in the trader's favour: one
// part in 10^15 of the pool's balance. Every step of the ledger's arithmetic rounds the pool's way,
// but Number's division drops its remainder before it rounds, and a token balance keeps 16 digits.
var precision = big.NewRat(1, 1_000_000_000_000_000)

// slack is precision's share of a balance.
func slack(balance Amount) *big.Rat { return new(big.Rat).Mul(balance.Rat(), precision) }

// Every quote rounds the pool's way, to within the ledger's precision: a swap delivers no more, and
// costs no less, than the exact constant product says, and a deposit or withdrawal doesn't lower
// what each LP token is worth.
func TestRoundingAlwaysFavoursThePool(t *testing.T) {
	rng := rand.New(rand.NewPCG(105, 187)) // #nosec G404 -- a test's inputs needn't be secret, and a fixed seed makes them repeat.
	checked := 0
	for range 4000 {
		p := randomPool(t, rng)
		for _, side := range []Amount{p.Asset, p.Asset2} {
			poolIn, poolOut, _ := p.balances(side.Asset)
			in := randomShare(t, rng, poolIn)
			if q, err := SwapIn(p, in, p.TradingFee); err == nil {
				if q.Out.Rat().Cmp(new(big.Rat).Add(exactOut(poolIn.Rat(), poolOut.Rat(), in.Rat(), p.TradingFee), slack(poolOut))) > 0 {
					t.Fatalf("%s into %s and %s delivers %s, more than exact", in, p.Asset, p.Asset2, q.Out)
				}
				checked++
			} else if !errors.Is(err, ErrTooSmall) {
				t.Fatal(err)
			}
			out := randomShare(t, rng, poolOut)
			if q, err := SwapOut(p, out, p.TradingFee); err == nil {
				if q.In.Rat().Cmp(new(big.Rat).Sub(exactIn(poolIn.Rat(), poolOut.Rat(), out.Rat(), p.TradingFee), slack(poolIn))) < 0 {
					t.Fatalf("%s out of %s and %s costs %s, less than exact", out, p.Asset, p.Asset2, q.In)
				}
				checked++
			} else {
				t.Fatal(err)
			}
			worth := func(balance, other, tokens *big.Rat) *big.Rat {
				// What each LP token is worth, squared: balance × other / tokens².
				r := new(big.Rat).Mul(balance, other)
				return r.Quo(r, new(big.Rat).Mul(tokens, tokens))
			}
			before := worth(poolIn.Rat(), poolOut.Rat(), p.LPTokens.Rat())
			floor := new(big.Rat).Mul(before, new(big.Rat).Sub(big.NewRat(1, 1), precision))
			if d, err := DepositSingle(p, in, p.TradingFee); err == nil {
				after := worth(new(big.Rat).Add(poolIn.Rat(), d.Amount.Rat()), poolOut.Rat(), new(big.Rat).Add(p.LPTokens.Rat(), d.Tokens.Rat()))
				if after.Cmp(floor) < 0 || d.Amount.Cmp(in) > 0 {
					t.Fatalf("depositing %s for %s lowers what an LP token is worth", d.Amount, d.Tokens)
				}
				checked++
			} else if !errors.Is(err, ErrInvalidTokens) {
				t.Fatal(err)
			}
			if w, err := WithdrawSingle(p, in, p.TradingFee); err == nil {
				after := worth(new(big.Rat).Sub(poolIn.Rat(), w.Amount.Rat()), poolOut.Rat(), new(big.Rat).Sub(p.LPTokens.Rat(), w.Tokens.Rat()))
				if after.Cmp(floor) < 0 || w.Amount.Cmp(in) > 0 {
					t.Fatalf("withdrawing %s for %s lowers what an LP token is worth", w.Amount, w.Tokens)
				}
				checked++
			} else if !errors.Is(err, ErrInvalidTokens) && !errors.Is(err, ErrTooLarge) {
				t.Fatal(err)
			}
		}
	}
	if checked < 20_000 {
		t.Fatalf("only %d quotes were checked, so the test says little", checked)
	}
}

// With no fees, a pool's invariant stays put, and a position can only lose to holding, whichever
// way the price moves.
func TestImpermanentLossIsNeverPositiveWithoutFees(t *testing.T) {
	rng := rand.New(rand.NewPCG(1, 105)) // #nosec G404 -- a test's inputs needn't be secret, and a fixed seed makes them repeat.
	for range 2000 {
		b1 := 1e9 + rng.Float64()*1e13 // drops
		b2 := 1e3 + rng.Float64()*1e7  // dollars
		total := math.Sqrt(b1 * b2)
		share := rng.Float64() * 0.5
		pos := Position{
			Deposited:  Drops(int64(b1 * share)),
			Deposited2: token(t, usd, ftoa(b2*share)),
			Tokens:     token(t, lpt, ftoa(total*share)),
		}
		// The price moves by up to a hundred times either way, with the invariant kept.
		move := math.Pow(100, 2*rng.Float64()-1)
		k, price := b1*b2, b2/b1*move
		p := testPool(t, int64(math.Sqrt(k/price)), ftoa(math.Sqrt(k*price)), ftoa(total), 0)
		o, err := Evaluate(p, pos)
		if err != nil {
			t.Fatal(err)
		}
		if o.ImpermanentLoss > 1e-8 || math.Abs(o.FeesEarned) > 1e-8 {
			t.Fatalf("a price move of %g: loss %g, fees %g", move, o.ImpermanentLoss, o.FeesEarned)
		}
		// The textbook form: 2√r / (1 + r) - 1.
		if want := 2*math.Sqrt(move)/(1+move) - 1; math.Abs(o.ImpermanentLoss-want) > 1e-6 {
			t.Fatalf("a price move of %g: loss %g, want %g", move, o.ImpermanentLoss, want)
		}
	}
}

// ftoa writes f with 15 significant digits, as a token value.
func ftoa(f float64) string {
	return strconv.FormatFloat(f, 'e', 14, 64)
}

// Fees grow the invariant, and Evaluate counts them as earned.
func TestFeesEarnedAreCounted(t *testing.T) {
	pos := Position{Deposited: Drops(1_000_000_000), Deposited2: token(t, usd, "2500"), Tokens: token(t, lpt, "1581138.830084")}
	// The pool has grown by 1% on both sides, from fees, with no change in price or LP tokens.
	p := testPool(t, 1_010_000_000, "2525", "1581138.830084", 1000)
	o, err := Evaluate(p, pos)
	if err != nil {
		t.Fatal(err)
	}
	if math.Abs(o.FeesEarned-0.01) > 1e-9 || math.Abs(o.ImpermanentLoss) > 1e-9 || math.Abs(o.Change-0.01) > 1e-9 {
		t.Fatalf("got %+v", o)
	}
}

// A zero token amount is written, and turned into a fraction, at once. Zero's exponent is
// meaningless, and raising ten to it would take for ever.
func TestZeroIsWrittenAtOnce(t *testing.T) {
	zero := token(t, usd, "0")
	if zero.String() != "0 USD."+issuer || zero.Rat().Sign() != 0 || Zero.Decimal() != "0" {
		t.Fatalf("got %s", zero)
	}
	// A position with nothing deposited of one asset.
	p := testPool(t, 1_000_000_000, "2500", "1000", 0)
	o, err := Evaluate(p, Position{Deposited: Drops(1_000_000_000), Deposited2: zero, Tokens: token(t, lpt, "100")})
	if err != nil || o.Held != 1000 {
		t.Fatalf("got %+v, %v", o, err)
	}
}

func TestAPoolWithNoLiquidityIsRefused(t *testing.T) {
	empty := testPool(t, 0, "100", "10", 500)
	one := Drops(1_000_000)
	if _, err := SwapIn(empty, one, 500); !errors.Is(err, ErrEmptyPool) {
		t.Errorf("SwapIn: %v", err)
	}
	if _, err := SwapOut(empty, token(t, usd, "1"), 500); !errors.Is(err, ErrEmptyPool) {
		t.Errorf("SwapOut: %v", err)
	}
	if _, err := DepositSingle(empty, one, 500); !errors.Is(err, ErrEmptyPool) {
		t.Errorf("DepositSingle: %v", err)
	}
	if _, err := WithdrawSingle(empty, one, 500); !errors.Is(err, ErrEmptyPool) {
		t.Errorf("WithdrawSingle: %v", err)
	}
	if _, err := Evaluate(empty, Position{}); !errors.Is(err, ErrEmptyPool) {
		t.Errorf("Evaluate: %v", err)
	}
	if _, err := PredictVote(empty, nil, issuer, token(t, lpt, "1"), 5); !errors.Is(err, ErrEmptyPool) {
		t.Errorf("PredictVote: %v", err)
	}
	var none *Pool
	if _, err := SwapIn(none, one, 0); !errors.Is(err, ErrEmptyPool) {
		t.Errorf("a nil pool: %v", err)
	}
	info := `{"amm":{"account":"` + ammAcc + `","amount":"0","amount2":{"currency":"USD","issuer":"` + issuer + `","value":"0"},
		"lp_token":{"currency":"` + lpt.Currency + `","issuer":"` + ammAcc + `","value":"0"},"trading_fee":10}}`
	if _, err := ParsePool([]byte(info)); !errors.Is(err, ErrEmptyPool) {
		t.Errorf("ParsePool: %v", err)
	}
}

func TestSwapsAreRefusedWhenTheyCantBeMade(t *testing.T) {
	p := testPool(t, 1_000_000_000, "2500", "1581138", 500)
	if _, err := SwapOut(p, Drops(1_000_000_000), 500); !errors.Is(err, ErrTooLarge) {
		t.Errorf("all the XRP: %v", err)
	}
	if _, err := SwapIn(p, token(t, Asset{Currency: "EUR", Issuer: issuer}, "1"), 500); err == nil {
		t.Error("a swap in another asset")
	}
	if _, err := SwapIn(p, Drops(0), 500); err == nil {
		t.Error("a swap of nothing")
	}
	if _, err := WithdrawSingle(p, Drops(1_000_000_000), 500); !errors.Is(err, ErrTooLarge) {
		t.Errorf("withdrawing everything: %v", err)
	}
	q, err := SwapIn(p, Drops(10_000_000), 500)
	if err != nil {
		t.Fatal(err)
	}
	// 10 XRP of 1,000 is a 1% swap, so the price is about 1% worse, plus the 0.5% fee.
	impact, _ := q.Impact.Float64()
	if impact < 0.0145 || impact > 0.0155 {
		t.Errorf("impact %g", impact)
	}
	if fee, _ := q.Fee.Float64(); fee != 0.05 {
		t.Errorf("fee %g XRP", fee)
	}
	quotes, err := Depth(p, []Amount{Drops(1_000_000), Drops(100_000_000)}, 500)
	if err != nil || len(quotes) != 2 || quotes[0].Impact.Cmp(quotes[1].Impact) >= 0 {
		t.Errorf("depth: %v, %v", quotes, err)
	}
}

// A vote's fee is the average of the votes, weighted by LP tokens, rounded to the nearest unit.
func TestAVoteIsAWeightedAverage(t *testing.T) {
	p := testPool(t, 1_000_000_000, "2500", "1000", 0)
	a, b, c := "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY", "rvYAfWj5gh67oV6fW32ZzP3Aw4Eubs59B", "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh"
	p.Votes = []Vote{{Account: a, TradingFee: 1000}, {Account: b, TradingFee: 0}}
	holdings := map[string]Amount{a: token(t, lpt, "300"), b: token(t, lpt, "600")}
	// (1000×300 + 0×600 + 501×100) / 1000 = 350.1, so 350.
	if fee, err := PredictVote(p, holdings, c, token(t, lpt, "100"), 501); err != nil || fee != 350 {
		t.Fatalf("got %d, %v", fee, err)
	}
	// b changes its vote, with its holding as it is now.
	if fee, err := PredictVote(p, holdings, b, token(t, lpt, "600"), 600); err != nil || fee != 733 {
		t.Fatalf("got %d, %v", fee, err)
	}
	// A voter who's sold all its LP tokens no longer counts.
	holdings[a] = token(t, lpt, "0")
	if fee, err := PredictVote(p, holdings, c, token(t, lpt, "200"), 900); err != nil || fee != 225 {
		t.Fatalf("got %d, %v", fee, err)
	}
	if _, err := PredictVote(p, holdings, c, token(t, lpt, "1"), 1001); err == nil {
		t.Fatal("a fee over 1%")
	}
	if _, err := PredictVote(p, holdings, "rNotAnAddress", token(t, lpt, "1"), 1); err == nil {
		t.Fatal("a voter that isn't an address")
	}
}

func TestAmountsAreReadAndWrittenAsTheLedgerDoes(t *testing.T) {
	for text, want := range map[string]string{
		"1.5:XRP": "1.5 XRP", "0.000001:XRP": "0.000001 XRP", "12:USD." + issuer: "12 USD." + issuer,
		"0.000000000012345:USD." + issuer: "0.000000000012345 USD." + issuer,
	} {
		a, err := ParseAmount(text)
		if err != nil || a.String() != want {
			t.Errorf("%s: %s, %v", text, a, err)
		}
		raw, err := json.Marshal(a)
		if err != nil {
			t.Fatal(err)
		}
		var back Amount
		if err := json.Unmarshal(raw, &back); err != nil || back.Asset != a.Asset || back.Cmp(a) != 0 {
			t.Errorf("%s came back from %s as %s: %v", text, raw, back, err)
		}
	}
	for _, bad := range []string{
		"1", "1:EUR", "0.0000001:XRP", "1:USD.rNotAnAddress", "1.23456789012345678:USD." + issuer,
		"1e999:USD." + issuer, "abc:XRP", "1:XRP.r",
	} {
		if _, err := ParseAmount(bad); err == nil {
			t.Errorf("%s was accepted", bad)
		}
	}
	var a Amount
	for _, bad := range []string{`"-1"`, `"01"`, `"1.5"`, `{"currency":"XRP","value":"1"}`, `{"currency":"USD","issuer":"x","value":"1"}`} {
		if err := json.Unmarshal([]byte(bad), &a); err == nil {
			t.Errorf("%s was accepted", bad)
		}
	}
}

func TestPoolsAreReadFromAmmInfo(t *testing.T) {
	info := `{"amm":{"account":"` + ammAcc + `","amount":"10000000000","amount2":{"currency":"USD","issuer":"` + issuer + `","value":"25000"},
		"lp_token":{"currency":"` + lpt.Currency + `","issuer":"` + ammAcc + `","value":"15811388.30084"},"trading_fee":500,
		"vote_slots":[{"account":"` + issuer + `","trading_fee":500,"vote_weight":100000}],
		"auction_slot":{"account":"` + issuer + `","discounted_fee":50,"expiration":"2026-11-28T10:00:00+0000","auth_accounts":[{"account":"rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY"}],"price":{"currency":"` + lpt.Currency + `","issuer":"` + ammAcc + `","value":"0"},"time_interval":0}}}`
	p, err := ParsePool([]byte(info))
	if err != nil {
		t.Fatal(err)
	}
	if p.Asset.Drops != 10_000_000_000 || p.Asset2.String() != "25000 USD."+issuer || p.TradingFee != 500 || len(p.Votes) != 1 {
		t.Fatalf("got %+v", p)
	}
	if price, _ := p.SpotPrice().Float64(); price != 2.5 {
		t.Errorf("price %g", price)
	}
	expires := p.AuctionSlot.Expiration
	if p.FeeFor(issuer, expires-1) != 50 || p.FeeFor(issuer, expires) != 500 || p.FeeFor(ammAcc, 0) != 500 ||
		p.FeeFor("rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY", expires-1) != 50 || p.FeeFor("rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY", expires) != 500 {
		t.Error("the auction slot's fee")
	}
	for _, bad := range []string{`{}`, `{"amm":{}}`, strings.Replace(info, `"trading_fee":500,`, `"trading_fee":1001,`, 1), strings.Replace(info, `"account":"`+ammAcc+`"`, `"account":"x"`, 1)} {
		if _, err := ParsePool([]byte(bad)); err == nil {
			t.Errorf("%.60s was accepted", bad)
		}
	}
}

func TestAddressesAreChecked(t *testing.T) {
	if _, err := accountID(issuer); err != nil {
		t.Fatal(err)
	}
	// One character changed breaks the checksum.
	if _, err := accountID("rvYAfWj5gh67oV6fW32ZzP3Aw4Eubs59C"); err == nil {
		t.Fatal("a bad checksum was accepted")
	}
	if _, err := accountID("rzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"); err == nil {
		t.Fatal("an address too long to decode was accepted")
	}
	// An extra leading r spells the same account another way, which isn't how the ledger writes it.
	if _, err := accountID("r" + issuer); err == nil {
		t.Fatal("an address with an extra leading r was accepted")
	}
}

// Any text, as a token's value: none may panic, and anything accepted writes back to the same
// number.
func FuzzParseValue(f *testing.F) {
	for _, s := range []string{"1", "0.5", "1234567890123456e-96", "-7.5e80", "0", "00012.3400"} {
		f.Add(s)
	}
	f.Fuzz(func(t *testing.T, s string) {
		n, err := parseValue(s)
		if err != nil {
			return
		}
		back, err := parseValue(n.String())
		if err != nil || back != n {
			t.Fatalf("%q read as %s, which came back as %s: %v", s, n, back, err)
		}
	})
}

// Any pool and amounts: quotes never panic, and never favour the trader by more than the ledger's
// precision.
func FuzzSwapsFavourThePool(f *testing.F) {
	f.Add(int64(10_000_000_000), int64(2_500_000_000_000_000), -11, int64(1_000_000), uint16(500), true)
	f.Fuzz(func(t *testing.T, drops, mantissa int64, exponent int, size int64, fee uint16, xrpIn bool) {
		if drops <= 0 || drops > maxDrops || mantissa <= 0 || size <= 0 || exponent < -120 || exponent > 64 {
			return
		}
		p := testPool(t, drops, "1", "1", fee%1001)
		dollars, err := Token(usd, NewNumber(mantissa, exponent, ToNearest))
		if err != nil {
			return
		}
		p.Asset2 = dollars
		in := Drops(size % drops)
		if !xrpIn {
			if in, err = Token(usd, NewNumber(size, exponent, ToNearest)); err != nil {
				return
			}
		}
		poolIn, poolOut, _ := p.balances(in.Asset)
		if q, err := SwapIn(p, in, p.TradingFee); err == nil {
			if q.Out.Rat().Cmp(new(big.Rat).Add(exactOut(poolIn.Rat(), poolOut.Rat(), in.Rat(), p.TradingFee), slack(poolOut))) > 0 {
				t.Fatalf("%s delivers %s", in, q.Out)
			}
		}
		out := Amount{Asset: poolIn.Asset, Drops: in.Drops, Value: in.Value}
		if q, err := SwapOut(p, out, p.TradingFee); err == nil {
			poolOut, poolIn := poolIn, poolOut
			if q.In.Rat().Cmp(new(big.Rat).Sub(exactIn(poolIn.Rat(), poolOut.Rat(), out.Rat(), p.TradingFee), slack(poolIn))) < 0 {
				t.Fatalf("%s costs %s", out, q.In)
			}
		}
	})
}
