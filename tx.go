// Package btctx parses Bitcoin transactions from their raw serialization, legacy or SegWit,
// exactly as Bitcoin Core does, and explains their structure: identifiers, size and weight,
// scripts and their types, addresses, and lock times.
package btctx

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
)

// Hash is a double SHA-256 hash, in the byte order it's serialized in.
type Hash [32]byte

// String gives the hash in the reversed byte order Bitcoin shows it in, as block explorers and
// Bitcoin Core do.
func (h Hash) String() string {
	var r [32]byte
	for i := range h {
		r[i] = h[31-i]
	}
	return hex.EncodeToString(r[:])
}

// IsZero reports whether every byte of h is zero.
func (h Hash) IsZero() bool { return h == Hash{} }

func doubleSHA256(b []byte) Hash {
	first := sha256.Sum256(b)
	return Hash(sha256.Sum256(first[:]))
}

// OutPoint names an output of an earlier transaction.
type OutPoint struct {
	TxID  Hash
	Index uint32
}

// IsNull reports whether p is the null outpoint, which only a coinbase's input has.
func (p OutPoint) IsNull() bool { return p.TxID.IsZero() && p.Index == 0xffffffff }

// Input spends an earlier output.
type Input struct {
	PrevOut   OutPoint
	ScriptSig []byte
	Sequence  uint32
	// Witness is the input's witness stack, empty for an input with none.
	Witness [][]byte
}

// Output locks an amount to a script.
type Output struct {
	// Value is in satoshis. It's signed, as in Bitcoin Core, so a negative value can be parsed and
	// then refused by Check.
	Value        int64
	ScriptPubKey []byte
}

// Tx is a parsed transaction.
type Tx struct {
	// Version is unsigned, as Bitcoin Core has kept it since version 28.
	Version  uint32
	Inputs   []Input
	Outputs  []Output
	LockTime uint32
}

// Smallest possible serialized sizes, which bound how many items a count can claim.
const (
	minInputSize  = 32 + 4 + 1 + 4 // outpoint, empty scriptSig, sequence
	minOutputSize = 8 + 1          // value, empty scriptPubKey
)

// Parse decodes a transaction, following Bitcoin Core's UnserializeTransaction: a count of zero
// inputs followed by a non-zero byte means the SegWit serialization, with a marker and flag.
// Every byte must belong to the transaction.
func Parse(raw []byte) (*Tx, error) {
	r := &reader{data: raw}
	tx := &Tx{}
	var err error
	if tx.Version, err = r.uint32(); err != nil {
		return nil, err
	}
	if tx.Inputs, err = readInputs(r); err != nil {
		return nil, err
	}
	var flags byte
	if len(tx.Inputs) == 0 {
		// Either the SegWit marker, or a legacy transaction with no inputs. The next byte is the
		// flag, or that legacy transaction's output count, which must then be zero too.
		if flags, err = r.byte(); err != nil {
			return nil, err
		}
		if flags != 0 {
			if tx.Inputs, err = readInputs(r); err != nil {
				return nil, err
			}
			if tx.Outputs, err = readOutputs(r); err != nil {
				return nil, err
			}
		}
	} else if tx.Outputs, err = readOutputs(r); err != nil {
		return nil, err
	}
	if flags&1 != 0 {
		flags ^= 1
		for i := range tx.Inputs {
			if tx.Inputs[i].Witness, err = readWitness(r); err != nil {
				return nil, err
			}
		}
		if !tx.HasWitness() {
			return nil, r.fail(ErrSuperfluousWitness)
		}
	}
	if flags != 0 {
		return nil, r.fail(ErrUnknownFlag)
	}
	if tx.LockTime, err = r.uint32(); err != nil {
		return nil, err
	}
	if r.remaining() != 0 {
		return nil, r.fail(ErrTrailingData)
	}
	return tx, nil
}

func readInputs(r *reader) ([]Input, error) {
	n, err := r.count(minInputSize)
	if err != nil {
		return nil, err
	}
	inputs := make([]Input, n)
	for i := range inputs {
		in := &inputs[i]
		txid, err := r.bytes(32)
		if err != nil {
			return nil, err
		}
		copy(in.PrevOut.TxID[:], txid)
		if in.PrevOut.Index, err = r.uint32(); err != nil {
			return nil, err
		}
		if in.ScriptSig, err = r.varBytes(); err != nil {
			return nil, err
		}
		if in.Sequence, err = r.uint32(); err != nil {
			return nil, err
		}
	}
	return inputs, nil
}

func readOutputs(r *reader) ([]Output, error) {
	n, err := r.count(minOutputSize)
	if err != nil {
		return nil, err
	}
	outputs := make([]Output, n)
	for i := range outputs {
		value, err := r.uint64()
		if err != nil {
			return nil, err
		}
		outputs[i].Value = int64(value) // #nosec G115 -- a signed amount, as Bitcoin Core reads it
		if outputs[i].ScriptPubKey, err = r.varBytes(); err != nil {
			return nil, err
		}
	}
	return outputs, nil
}

func readWitness(r *reader) ([][]byte, error) {
	n, err := r.count(1)
	if err != nil {
		return nil, err
	}
	stack := make([][]byte, n)
	for i := range stack {
		if stack[i], err = r.varBytes(); err != nil {
			return nil, err
		}
	}
	return stack, nil
}

// HasWitness reports whether any input has a non-empty witness.
func (tx *Tx) HasWitness() bool {
	for _, in := range tx.Inputs {
		if len(in.Witness) != 0 {
			return true
		}
	}
	return false
}

// Serialize encodes tx, with its witnesses if it has any.
func (tx *Tx) Serialize() []byte { return tx.serialize(tx.HasWitness()) }

// SerializeNoWitness encodes tx without witnesses, as its txid is computed.
func (tx *Tx) SerializeNoWitness() []byte { return tx.serialize(false) }

func (tx *Tx) serialize(witness bool) []byte {
	b := binary.LittleEndian.AppendUint32(nil, tx.Version)
	if witness {
		b = append(b, 0x00, 0x01)
	}
	b = appendCompactSize(b, uint64(len(tx.Inputs)))
	for _, in := range tx.Inputs {
		b = append(b, in.PrevOut.TxID[:]...)
		b = binary.LittleEndian.AppendUint32(b, in.PrevOut.Index)
		b = appendVarBytes(b, in.ScriptSig)
		b = binary.LittleEndian.AppendUint32(b, in.Sequence)
	}
	b = appendCompactSize(b, uint64(len(tx.Outputs)))
	for _, out := range tx.Outputs {
		b = binary.LittleEndian.AppendUint64(b, uint64(out.Value)) // #nosec G115 -- written as read
		b = appendVarBytes(b, out.ScriptPubKey)
	}
	if witness {
		for _, in := range tx.Inputs {
			b = appendCompactSize(b, uint64(len(in.Witness)))
			for _, item := range in.Witness {
				b = appendVarBytes(b, item)
			}
		}
	}
	return binary.LittleEndian.AppendUint32(b, tx.LockTime)
}

// TxID is the double SHA-256 of the transaction without its witnesses, which is what inputs
// spending its outputs refer to.
func (tx *Tx) TxID() Hash { return doubleSHA256(tx.SerializeNoWitness()) }

// WTxID is the double SHA-256 of the full transaction, witnesses included. Without witnesses it
// equals the txid.
func (tx *Tx) WTxID() Hash { return doubleSHA256(tx.Serialize()) }

// Size is the full serialized size, in bytes.
func (tx *Tx) Size() int { return len(tx.Serialize()) }

// StrippedSize is the serialized size without witnesses.
func (tx *Tx) StrippedSize() int { return len(tx.SerializeNoWitness()) }

// WitnessScaleFactor is how much more a byte outside the witness weighs than one inside it, from
// BIP 141.
const WitnessScaleFactor = 4

// Weight is BIP 141's weight: three times the stripped size, plus the full size.
func (tx *Tx) Weight() int {
	return tx.StrippedSize()*(WitnessScaleFactor-1) + tx.Size()
}

// VSize is the virtual size, the weight divided by four and rounded up, which fees are paid on.
func (tx *Tx) VSize() int { return (tx.Weight() + WitnessScaleFactor - 1) / WitnessScaleFactor }

// IsCoinbase reports whether tx is a coinbase: a single input spending the null outpoint.
func (tx *Tx) IsCoinbase() bool {
	return len(tx.Inputs) == 1 && tx.Inputs[0].PrevOut.IsNull()
}
