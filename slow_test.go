package ammlens
import ("testing";"time")
func TestSlowSwap(t *testing.T) {
	for _, e := range []int{-120, -100, -96, -90, -80, 0, 40, 64} {
		start := time.Now()
		p := testPool(t, 10_000_000_000, "1", "1", 500)
		d, err := Token(usd, NewNumber(2_500_000_000_000_000, e, ToNearest))
		if err != nil { t.Log(e, err); continue }
		p.Asset2 = d
		in, _ := Token(usd, NewNumber(1_000_000, e, ToNearest))
		_, err1 := SwapIn(p, in, 500)
		_, err2 := SwapOut(p, Drops(1000), 500)
		t.Logf("exponent %d: %v, %v, %v", e, time.Since(start), err1, err2)
	}
}
