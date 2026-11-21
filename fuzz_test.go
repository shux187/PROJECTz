package btctx

import (
	"bytes"
	"encoding/hex"
	"testing"

	"github.com/btcsuite/btcd/wire/v2"
)

// The fuzz tests run their seeds with `go test`, and search for new inputs with
// `go test -fuzz=FuzzParse` and the like.

func FuzzParse(f *testing.F) {
	for _, fx := range loadFixtures(f) {
		raw, _ := hex.DecodeString(fx.Hex)
		f.Add(raw)
	}
	f.Add(handTx().Serialize())
	f.Add([]byte{1, 0, 0, 0, 0, 0, 0, 0, 0, 0})
	f.Fuzz(func(t *testing.T, raw []byte) {
		tx, err := Parse(raw)
		if err != nil {
			return
		}
		// Every encoding Parse accepts is the only encoding of what it decoded.
		if !bytes.Equal(tx.Serialize(), raw) {
			t.Fatalf("serializing it again gave different bytes")
		}
		_ = tx.Check()
		_ = tx.Describe(Mainnet)

		// Where btcd also accepts it, the two must agree. They differ on what they accept, as
		// TestKnownDifferencesFromBtcd records, so that isn't checked here.
		var msg wire.MsgTx
		r := bytes.NewReader(raw)
		if msg.Deserialize(r) == nil && r.Len() == 0 {
			if tx.TxID() != Hash(msg.TxHash()) || tx.WTxID() != Hash(msg.WitnessHash()) {
				t.Fatalf("ids differ from btcd's")
			}
		}
	})
}

func FuzzScript(f *testing.F) {
	for _, s := range []string{"76a914" + h20 + "88ac", "5120" + h32, "6a0401020304", "4c05aabb", "51" + "21" + key33 + "51ae"} {
		b, _ := hex.DecodeString(s)
		f.Add(b)
	}
	f.Fuzz(func(t *testing.T, script []byte) {
		ins, err := Tokenize(script)
		// Without an error, the instructions are the whole script, re-encoded.
		if err == nil {
			total := 0
			for _, in := range ins {
				total++
				if in.Op <= maxPushOpcode {
					total += len(in.Data)
					switch in.Op {
					case OpPushData1:
						total++
					case OpPushData2:
						total += 2
					case OpPushData4:
						total += 4
					}
				}
			}
			if total != len(script) {
				t.Fatalf("instructions cover %d of %d bytes", total, len(script))
			}
		}
		_ = Asm(script)
		kind, _ := Classify(script)
		addr := Address(script, Mainnet)
		// Exactly these types have addresses.
		switch kind {
		case TypePubKeyHash, TypeScriptHash, TypeWitnessV0Key, TypeWitnessV0Scr, TypeWitnessV1Tap, TypeAnchor, TypeWitnessUnknown:
			if addr == "" {
				t.Fatalf("%s has no address", kind)
			}
		default:
			if addr != "" {
				t.Fatalf("%s has address %s", kind, addr)
			}
		}
	})
}

func FuzzCompactSize(f *testing.F) {
	f.Add(uint64(0))
	f.Add(uint64(0xfd))
	f.Add(uint64(0x10000))
	f.Add(uint64(0x100000000))
	f.Fuzz(func(t *testing.T, n uint64) {
		r := &reader{data: appendCompactSize(nil, n)}
		got, err := r.compactSize()
		if err != nil || got != n || r.remaining() != 0 {
			t.Fatalf("%d: got %d, %v", n, got, err)
		}
	})
}
