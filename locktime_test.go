package btctx

import (
	"strings"
	"testing"
)

func TestLockTimeIsAHeightOrATime(t *testing.T) {
	cases := []struct {
		lockTime, sequence uint32
		kind               string
		enforced           bool
	}{
		{0, 0, "none", false},
		{1, 0, "height", true},
		{LockTimeThreshold - 1, 0, "height", true},
		{LockTimeThreshold, 0, "time", true},
		{1_700_000_000, SequenceFinal, "time", false},
	}
	for _, c := range cases {
		tx := handTx()
		tx.LockTime, tx.Inputs[0].Sequence = c.lockTime, c.sequence
		lt := tx.DescribeLockTime()
		if lt.Kind != c.kind || lt.Enforced != c.enforced {
			t.Errorf("lock time %d, sequence %#x: got %s, enforced %v", c.lockTime, c.sequence, lt.Kind, lt.Enforced)
		}
	}
	tx := handTx()
	tx.LockTime = 1_700_000_000
	if s := tx.DescribeLockTime().String(); !strings.Contains(s, "2023-11-14T22:13:20Z") {
		t.Errorf("got %q", s)
	}
}

func TestRBFSignallingFollowsBIP125(t *testing.T) {
	for _, c := range []struct {
		sequence uint32
		want     bool
	}{{0, true}, {0xfffffffd, true}, {SequenceMaxNonRBF, false}, {SequenceFinal, false}} {
		tx := handTx()
		tx.Inputs[0].Sequence = c.sequence
		if tx.SignalsRBF() != c.want {
			t.Errorf("sequence %#x: got %v", c.sequence, !c.want)
		}
	}
}

func TestRelativeLockFollowsBIP68(t *testing.T) {
	cases := []struct {
		version, sequence uint32
		want              RelativeLock
	}{
		{2, 10, RelativeLock{Kind: "blocks", Blocks: 10}},
		{2, 1<<22 | 3, RelativeLock{Kind: "time", Seconds: 3 * 512}},
		{2, 1<<31 | 10, RelativeLock{Kind: "none"}},
		{1, 10, RelativeLock{Kind: "none"}},
		// Bits outside the two flags and the low 16 are ignored. Bit 22 is the type flag.
		{2, 0x003f_0005, RelativeLock{Kind: "blocks", Blocks: 5}},
		{2, 0x007f_0005, RelativeLock{Kind: "time", Seconds: 5 * 512}},
	}
	for _, c := range cases {
		if got := RelativeLockOf(c.version, c.sequence); got != c.want {
			t.Errorf("version %d, sequence %#x: got %+v", c.version, c.sequence, got)
		}
	}
}

func TestFormatBTCNeverRounds(t *testing.T) {
	for sats, want := range map[int64]string{
		0: "0.00000000", 1: "0.00000001", Coin: "1.00000000", MaxMoney: "21000000.00000000",
		-150_000_000: "-1.50000000", 2_099_999_997_690_000: "20999999.97690000",
	} {
		if got := FormatBTC(sats); got != want {
			t.Errorf("%d: got %s, want %s", sats, got, want)
		}
	}
}

// The constants that BIPs and Bitcoin Core fix, pinned to their values, so a change to one
// can't pass unnoticed through tests that only use the names.
func TestConsensusConstantsHaveBitcoinsValues(t *testing.T) {
	if LockTimeThreshold != 500_000_000 || SequenceFinal != 0xffffffff || SequenceMaxNonRBF != 0xfffffffe ||
		SequenceGranularity != 512 || MaxMoney != 2_100_000_000_000_000 || MaxBlockWeight != 4_000_000 ||
		MaxSize != 0x02000000 || WitnessScaleFactor != 4 {
		t.Fatal("a consensus constant has the wrong value")
	}
	tx := handTx()
	tx.Inputs[0].Sequence = 0
	for lockTime, kind := range map[uint32]string{499_999_999: "height", 500_000_000: "time"} {
		tx.LockTime = lockTime
		if got := tx.DescribeLockTime().Kind; got != kind {
			t.Errorf("lock time %d: got %s, want %s", lockTime, got, kind)
		}
	}
	tx.Inputs[0].Sequence = 0xfffffffe
	if tx.SignalsRBF() {
		t.Error("sequence 0xfffffffe signals RBF")
	}
	tx.Inputs[0].Sequence = 0xfffffffd
	if !tx.SignalsRBF() {
		t.Error("sequence 0xfffffffd doesn't signal RBF")
	}
}
