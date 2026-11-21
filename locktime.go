package btctx

import (
	"fmt"
	"time"
)

// LockTimeThreshold divides lock times that are block heights from those that are Unix times, as
// in Bitcoin Core's script/script.h.
const LockTimeThreshold = 500_000_000

// Sequence numbers with special meanings.
const (
	// SequenceFinal opts an input out of the lock time and of replacement.
	SequenceFinal = 0xffffffff
	// SequenceMaxNonRBF is the highest sequence that doesn't signal replace-by-fee (BIP 125).
	SequenceMaxNonRBF = 0xfffffffe

	sequenceDisableFlag = 1 << 31 // BIP 68: no relative lock time
	sequenceTypeFlag    = 1 << 22 // BIP 68: time in 512-second units, not blocks
	sequenceValueMask   = 0x0000ffff
	// SequenceGranularity is the length of BIP 68's time unit, in seconds.
	SequenceGranularity = 512
)

// LockTime explains a transaction's lock time.
type LockTime struct {
	// Kind is "none", "height" or "time".
	Kind string
	// Value is the block height, or the Unix time in seconds.
	Value uint32
	// Enforced is false when every input's sequence is final, which switches the lock time off.
	Enforced bool
}

// DescribeLockTime explains tx's lock time, as BIP 65 and Bitcoin Core's IsFinalTx read it.
func (tx *Tx) DescribeLockTime() LockTime {
	lt := LockTime{Kind: "none", Value: tx.LockTime}
	switch {
	case tx.LockTime == 0:
		return lt
	case tx.LockTime < LockTimeThreshold:
		lt.Kind = "height"
	default:
		lt.Kind = "time"
	}
	for _, in := range tx.Inputs {
		if in.Sequence != SequenceFinal {
			lt.Enforced = true
		}
	}
	return lt
}

// String describes a lock time in words.
func (lt LockTime) String() string {
	var s string
	switch lt.Kind {
	case "none":
		return "none"
	case "height":
		s = fmt.Sprintf("not before block %d", lt.Value)
	default:
		s = fmt.Sprintf("not before %s", time.Unix(int64(lt.Value), 0).UTC().Format(time.RFC3339))
	}
	if !lt.Enforced {
		s += ", but not enforced, as every input's sequence is final"
	}
	return s
}

// SignalsRBF reports whether tx opts in to replace-by-fee, as BIP 125 defines: some input's
// sequence is below 0xfffffffe.
func (tx *Tx) SignalsRBF() bool {
	for _, in := range tx.Inputs {
		if in.Sequence < SequenceMaxNonRBF {
			return true
		}
	}
	return false
}

// RelativeLock is an input's relative lock time, from BIP 68.
type RelativeLock struct {
	// Kind is "none", "blocks" or "time".
	Kind string
	// Blocks is the number of blocks, for "blocks".
	Blocks uint16
	// Seconds is the time, a multiple of 512 seconds, for "time".
	Seconds uint32
}

// RelativeLockOf explains an input's relative lock time. BIP 68 applies only from transaction
// version 2, and only when the sequence's disable flag is clear.
func RelativeLockOf(version, sequence uint32) RelativeLock {
	if version < 2 || sequence&sequenceDisableFlag != 0 {
		return RelativeLock{Kind: "none"}
	}
	value := uint16(sequence & sequenceValueMask) // #nosec G115 -- masked to 16 bits
	if sequence&sequenceTypeFlag != 0 {
		return RelativeLock{Kind: "time", Seconds: uint32(value) * SequenceGranularity}
	}
	return RelativeLock{Kind: "blocks", Blocks: value}
}

// String describes a relative lock time in words.
func (rl RelativeLock) String() string {
	switch rl.Kind {
	case "blocks":
		return fmt.Sprintf("%d blocks after the spent output's", rl.Blocks)
	case "time":
		return fmt.Sprintf("%d seconds after the spent output's block", rl.Seconds)
	}
	return "none"
}
