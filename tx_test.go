package btctx

import (
	"bytes"
	"encoding/hex"
	"errors"
	"testing"
)

// A small SegWit transaction built by hand: one input with a two-item witness, one P2WPKH
// output, lock time 0.
func handTx() *Tx {
	var prev Hash
	for i := range prev {
		prev[i] = byte(i + 1)
	}
	program := bytes.Repeat([]byte{0xab}, 20)
	return &Tx{
		Version: 2,
		Inputs: []Input{{
			PrevOut:  OutPoint{TxID: prev, Index: 1},
			Sequence: 0xfffffffd,
			Witness:  [][]byte{bytes.Repeat([]byte{0x30}, 71), bytes.Repeat([]byte{0x02}, 33)},
		}},
		Outputs: []Output{{Value: 50_000, ScriptPubKey: append([]byte{0x00, 0x14}, program...)}},
	}
}

func TestParseRoundTripsAHandBuiltSegWitTransaction(t *testing.T) {
	want := handTx()
	raw := want.Serialize()
	got, err := Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got.Serialize(), raw) {
		t.Fatal("serializing the parsed transaction gave different bytes")
	}
	if got.TxID() == got.WTxID() {
		t.Error("a SegWit transaction's txid and wtxid should differ")
	}
	// Stripped: 4 + 1 + 41 + 1 + 31 + 4 = 82. Full adds 2 for marker and flag, and the witness:
	// 1 + (1 + 71) + (1 + 33) = 107.
	if got.StrippedSize() != 82 || got.Size() != 191 {
		t.Errorf("sizes: stripped %d, full %d; want 82, 191", got.StrippedSize(), got.Size())
	}
	if got.Weight() != 82*3+191 || got.VSize() != (82*3+191+3)/4 {
		t.Errorf("weight %d, vsize %d", got.Weight(), got.VSize())
	}
}

func TestATransactionWithoutWitnessesHasEqualIDs(t *testing.T) {
	tx := handTx()
	tx.Inputs[0].Witness = nil
	tx.Inputs[0].ScriptSig = []byte{0x51}
	if tx.TxID() != tx.WTxID() || tx.Size() != tx.StrippedSize() || tx.Weight() != 4*tx.Size() {
		t.Error("without witnesses, the ids and sizes should agree")
	}
}

func TestParseRefusesEveryTruncation(t *testing.T) {
	raw := handTx().Serialize()
	for n := 0; n < len(raw); n++ {
		if _, err := Parse(raw[:n]); !errors.Is(err, ErrTruncated) && !errors.Is(err, ErrTooManyItems) {
			t.Fatalf("first %d of %d bytes: got %v, want a truncation error", n, len(raw), err)
		}
	}
}

func TestParseRefusesTrailingData(t *testing.T) {
	raw := append(handTx().Serialize(), 0x00)
	if _, err := Parse(raw); !errors.Is(err, ErrTrailingData) {
		t.Errorf("got %v, want ErrTrailingData", err)
	}
}

func TestParseRefusesAWitnessFlagWithOnlyEmptyWitnesses(t *testing.T) {
	tx := handTx()
	tx.Inputs[0].Witness = nil
	// Write the SegWit form by hand, with an empty witness for the one input.
	raw := tx.serialize(false)
	segwit := append(append(append([]byte{}, raw[:4]...), 0x00, 0x01), raw[4:len(raw)-4]...)
	segwit = append(segwit, 0x00)                // the input's empty witness
	segwit = append(segwit, raw[len(raw)-4:]...) // lock time
	if _, err := Parse(segwit); !errors.Is(err, ErrSuperfluousWitness) {
		t.Errorf("got %v, want ErrSuperfluousWitness", err)
	}
}

func TestParseRefusesUnknownFlags(t *testing.T) {
	raw := handTx().Serialize()
	for _, flag := range []byte{0x02, 0x03, 0x80} {
		b := append([]byte{}, raw...)
		b[5] = flag // the byte after the marker
		if _, err := Parse(b); !errors.Is(err, ErrUnknownFlag) {
			t.Errorf("flag %#x: got %v, want ErrUnknownFlag", flag, err)
		}
	}
}

func TestParseReadsALegacyTransactionWithNoInputsAsBitcoinCoreDoes(t *testing.T) {
	// Version 1, no inputs, then a zero byte: Core reads it as the flag, finds it zero, and so
	// takes it as a legacy transaction with no outputs either.
	raw, _ := hex.DecodeString("01000000" + "00" + "00" + "00000000")
	tx, err := Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	if len(tx.Inputs) != 0 || len(tx.Outputs) != 0 || !bytes.Equal(tx.Serialize(), raw) {
		t.Errorf("got %d inputs and %d outputs", len(tx.Inputs), len(tx.Outputs))
	}
	if err := tx.Check(); !errors.Is(err, ErrNoInputs) {
		t.Errorf("Check: got %v, want ErrNoInputs", err)
	}
}

func TestParseRefusesACountTheDataCantHold(t *testing.T) {
	// Version, then a claim of 1,000,000 inputs with nothing after it.
	raw := append([]byte{1, 0, 0, 0}, appendCompactSize(nil, 1_000_000)...)
	if _, err := Parse(raw); !errors.Is(err, ErrTooManyItems) {
		t.Errorf("got %v, want ErrTooManyItems", err)
	}
}

func TestErrorsSayWhereTheyHappened(t *testing.T) {
	raw := handTx().Serialize()
	_, err := Parse(raw[:10])
	if err == nil || !bytes.Contains([]byte(err.Error()), []byte("at byte")) {
		t.Errorf("error %v doesn't say where it happened", err)
	}
}
