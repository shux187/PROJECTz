package btctx

import (
	"encoding/hex"
	"errors"
	"testing"
)

func TestCompactSizeDecodesEachWidth(t *testing.T) {
	cases := []struct {
		hex  string
		want uint64
	}{
		{"00", 0},
		{"fc", 0xfc},
		{"fdfd00", 0xfd},
		{"fdffff", 0xffff},
		{"fe00000100", 0x10000},
		{"feffffffff", 0xffffffff},
		{"ff0000000001000000", 0x100000000},
	}
	for _, c := range cases {
		b, _ := hex.DecodeString(c.hex)
		r := &reader{data: b}
		got, err := r.compactSize()
		if err != nil || got != c.want || r.remaining() != 0 {
			t.Errorf("%s: got %d, %v, %d left; want %d", c.hex, got, err, r.remaining(), c.want)
		}
		if again := hex.EncodeToString(appendCompactSize(nil, c.want)); again != c.hex {
			t.Errorf("encoding %d gave %s, want %s", c.want, again, c.hex)
		}
	}
}

func TestCompactSizeRefusesLongerEncodingsThanNeeded(t *testing.T) {
	// Each value would fit in a shorter encoding.
	for _, h := range []string{"fdfc00", "fd0000", "feffff0000", "ffffffffff00000000"} {
		b, _ := hex.DecodeString(h)
		_, err := (&reader{data: b}).compactSize()
		if !errors.Is(err, ErrNonCanonicalCompactSize) {
			t.Errorf("%s: got %v, want ErrNonCanonicalCompactSize", h, err)
		}
	}
}

func TestCompactSizeRefusesTruncatedData(t *testing.T) {
	for _, h := range []string{"", "fd", "fdff", "feffffff", "ff00000000000000"} {
		b, _ := hex.DecodeString(h)
		_, err := (&reader{data: b}).compactSize()
		if !errors.Is(err, ErrTruncated) {
			t.Errorf("%q: got %v, want ErrTruncated", h, err)
		}
	}
}

func TestCountRefusesSizesPastMaxSizeAndTheData(t *testing.T) {
	// MaxSize + 1 items.
	b := appendCompactSize(nil, MaxSize+1)
	if _, err := (&reader{data: b}).count(1); !errors.Is(err, ErrSizeTooLarge) {
		t.Errorf("MaxSize+1: got %v, want ErrSizeTooLarge", err)
	}
	// MaxSize itself is allowed by the size check, but these few bytes can't hold that many.
	b = appendCompactSize(nil, MaxSize)
	if _, err := (&reader{data: b}).count(1); !errors.Is(err, ErrTooManyItems) {
		t.Errorf("MaxSize with no data: got %v, want ErrTooManyItems", err)
	}
	// Exactly as many one-byte items as there are bytes left is fine.
	b = append(appendCompactSize(nil, 3), 1, 2, 3)
	if n, err := (&reader{data: b}).count(1); err != nil || n != 3 {
		t.Errorf("3 items in 3 bytes: got %d, %v", n, err)
	}
}
