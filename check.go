package btctx

import "errors"

// Consensus limits, from Bitcoin Core's consensus/amount.h and consensus/consensus.h.
const (
	// Coin is one bitcoin, in satoshis.
	Coin = 100_000_000
	// MaxMoney is the most any amount can be: 21 million bitcoin.
	MaxMoney = 21_000_000 * Coin
	// MaxBlockWeight is the most a block can weigh, so no transaction can weigh more.
	MaxBlockWeight = 4_000_000
)

// Errors Check returns, named after the reject reasons Bitcoin Core gives for them.
var (
	ErrNoInputs        = errors.New("bad-txns-vin-empty: no inputs")
	ErrNoOutputs       = errors.New("bad-txns-vout-empty: no outputs")
	ErrOversize        = errors.New("bad-txns-oversize: too large for any block")
	ErrNegativeOutput  = errors.New("bad-txns-vout-negative: an output's value is negative")
	ErrOutputTooLarge  = errors.New("bad-txns-vout-toolarge: an output's value is more than 21 million bitcoin")
	ErrTotalTooLarge   = errors.New("bad-txns-txouttotal-toolarge: the outputs add up to more than 21 million bitcoin")
	ErrDuplicateInputs = errors.New("bad-txns-inputs-duplicate: two inputs spend the same output")
	ErrCoinbaseLength  = errors.New("bad-cb-length: a coinbase's scriptSig must be 2 to 100 bytes")
	ErrNullPrevOut     = errors.New("bad-txns-prevout-null: an input that isn't a coinbase spends the null outpoint")
)

// Check applies Bitcoin Core's CheckTransaction: the rules a transaction must meet whatever the
// chain holds. It returns the first rule broken, or nil. Passing doesn't make a transaction valid:
// its inputs must exist, be unspent, and be signed for, which needs the chain.
func (tx *Tx) Check() error {
	if len(tx.Inputs) == 0 {
		return ErrNoInputs
	}
	if len(tx.Outputs) == 0 {
		return ErrNoOutputs
	}
	if tx.StrippedSize()*WitnessScaleFactor > MaxBlockWeight {
		return ErrOversize
	}
	var total int64
	for _, out := range tx.Outputs {
		if out.Value < 0 {
			return ErrNegativeOutput
		}
		if out.Value > MaxMoney {
			return ErrOutputTooLarge
		}
		// Both are at most MaxMoney here, so the sum can't overflow.
		total += out.Value
		if total > MaxMoney {
			return ErrTotalTooLarge
		}
	}
	seen := make(map[OutPoint]struct{}, len(tx.Inputs))
	for _, in := range tx.Inputs {
		if _, dup := seen[in.PrevOut]; dup {
			return ErrDuplicateInputs
		}
		seen[in.PrevOut] = struct{}{}
	}
	if tx.IsCoinbase() {
		if n := len(tx.Inputs[0].ScriptSig); n < 2 || n > 100 {
			return ErrCoinbaseLength
		}
		return nil
	}
	for _, in := range tx.Inputs {
		if in.PrevOut.IsNull() {
			return ErrNullPrevOut
		}
	}
	return nil
}

// TotalOutput is the sum of the outputs' values, in satoshis. It's only meaningful once Check has
// passed, which rules out overflow.
func (tx *Tx) TotalOutput() int64 {
	var total int64
	for _, out := range tx.Outputs {
		total += out.Value
	}
	return total
}
