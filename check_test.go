package btctx

import (
	"errors"
	"testing"
)

func validTx() *Tx {
	tx := handTx()
	tx.Outputs = append(tx.Outputs, Output{Value: 1_000, ScriptPubKey: []byte{OpReturn}})
	return tx
}

func TestCheckFollowsBitcoinCoresCheckTransaction(t *testing.T) {
	if err := validTx().Check(); err != nil {
		t.Fatalf("a valid transaction failed: %v", err)
	}
	coinbase := func(scriptSigSize int) *Tx {
		tx := validTx()
		tx.Inputs = []Input{{PrevOut: OutPoint{Index: 0xffffffff}, ScriptSig: make([]byte, scriptSigSize)}}
		return tx
	}
	cases := []struct {
		name   string
		change func(*Tx) *Tx
		want   error
	}{
		{"no inputs", func(tx *Tx) *Tx { tx.Inputs = nil; return tx }, ErrNoInputs},
		{"no outputs", func(tx *Tx) *Tx { tx.Outputs = nil; return tx }, ErrNoOutputs},
		{"a negative output", func(tx *Tx) *Tx { tx.Outputs[0].Value = -1; return tx }, ErrNegativeOutput},
		{"an output over 21 million bitcoin", func(tx *Tx) *Tx { tx.Outputs[0].Value = MaxMoney + 1; return tx }, ErrOutputTooLarge},
		{"outputs adding up to over 21 million", func(tx *Tx) *Tx {
			tx.Outputs[0].Value, tx.Outputs[1].Value = MaxMoney, 1
			return tx
		}, ErrTotalTooLarge},
		{"two inputs spending the same output", func(tx *Tx) *Tx {
			tx.Inputs = append(tx.Inputs, tx.Inputs[0])
			return tx
		}, ErrDuplicateInputs},
		{"a null outpoint outside a coinbase", func(tx *Tx) *Tx {
			tx.Inputs = append(tx.Inputs, Input{PrevOut: OutPoint{Index: 0xffffffff}})
			return tx
		}, ErrNullPrevOut},
		{"a coinbase with a 1-byte scriptSig", func(*Tx) *Tx { return coinbase(1) }, ErrCoinbaseLength},
		{"a coinbase with a 101-byte scriptSig", func(*Tx) *Tx { return coinbase(101) }, ErrCoinbaseLength},
		{"too large for any block", func(tx *Tx) *Tx {
			tx.Outputs[1].ScriptPubKey = make([]byte, MaxBlockWeight/WitnessScaleFactor)
			return tx
		}, ErrOversize},
	}
	for _, c := range cases {
		if err := c.change(validTx()).Check(); !errors.Is(err, c.want) {
			t.Errorf("%s: got %v, want %v", c.name, err, c.want)
		}
	}
	for _, size := range []int{2, 100} {
		if err := coinbase(size).Check(); err != nil {
			t.Errorf("a coinbase with a %d-byte scriptSig: %v", size, err)
		}
	}
	// Exactly 21 million in all is allowed.
	tx := validTx()
	tx.Outputs[0].Value, tx.Outputs[1].Value = MaxMoney-1, 1
	if err := tx.Check(); err != nil || tx.TotalOutput() != MaxMoney {
		t.Errorf("exactly MaxMoney: %v", err)
	}
}

// Exactly 4,000,000 weight units without witnesses is allowed, and one byte more isn't.
func TestOversizeBoundaryIsExact(t *testing.T) {
	sized := func(stripped int) *Tx {
		tx := validTx()
		script := make([]byte, 999_000)
		tx.Outputs[1].ScriptPubKey = script
		// The script is long enough that its length prefix keeps one width, so this lands exactly.
		tx.Outputs[1].ScriptPubKey = make([]byte, len(script)+stripped-tx.StrippedSize())
		return tx
	}
	at := sized(MaxBlockWeight / WitnessScaleFactor)
	if at.StrippedSize()*WitnessScaleFactor != MaxBlockWeight {
		t.Fatalf("built %d bytes", at.StrippedSize())
	}
	if err := at.Check(); err != nil {
		t.Errorf("exactly at the limit: %v", err)
	}
	if err := sized(MaxBlockWeight/WitnessScaleFactor + 1).Check(); !errors.Is(err, ErrOversize) {
		t.Errorf("one byte over: got %v, want ErrOversize", err)
	}
}
