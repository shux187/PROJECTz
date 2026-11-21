package btctx

import (
	"encoding/hex"
	"fmt"
)

// Description is a transaction explained, ready to print as JSON.
type Description struct {
	TxID         string              `json:"txid"`
	WTxID        string              `json:"wtxid"`
	Version      uint32              `json:"version"`
	Size         int                 `json:"size"`
	StrippedSize int                 `json:"stripped_size"`
	VSize        int                 `json:"vsize"`
	Weight       int                 `json:"weight"`
	SegWit       bool                `json:"segwit"`
	Coinbase     bool                `json:"coinbase"`
	RBF          bool                `json:"rbf"`
	LockTime     LockTimeDescription `json:"locktime"`
	Inputs       []InputDescription  `json:"inputs"`
	Outputs      []OutputDescription `json:"outputs"`
	TotalOutput  string              `json:"total_output_btc"`
	// Check is "ok", or the first consensus rule the transaction breaks.
	Check string `json:"check"`
}

// LockTimeDescription is a lock time explained.
type LockTimeDescription struct {
	Value    uint32 `json:"value"`
	Kind     string `json:"kind"`
	Enforced bool   `json:"enforced"`
	Text     string `json:"text"`
}

// InputDescription is an input explained.
type InputDescription struct {
	TxID         string   `json:"txid,omitempty"`
	Vout         uint32   `json:"vout"`
	ScriptSigHex string   `json:"scriptsig_hex"`
	ScriptSigAsm string   `json:"scriptsig_asm"`
	Witness      []string `json:"witness,omitempty"`
	Sequence     uint32   `json:"sequence"`
	RelativeLock string   `json:"relative_lock"`
}

// OutputDescription is an output explained.
type OutputDescription struct {
	N       int        `json:"n"`
	Value   string     `json:"value_btc"`
	Sats    int64      `json:"value_sat"`
	Hex     string     `json:"scriptpubkey_hex"`
	Asm     string     `json:"scriptpubkey_asm"`
	Type    ScriptType `json:"type"`
	Address string     `json:"address,omitempty"`
}

// FormatBTC writes an amount of satoshis as bitcoin with all eight decimals, without going through
// a float, so no amount is ever rounded.
func FormatBTC(sats int64) string {
	sign := ""
	u := uint64(sats) // #nosec G115 -- the sign is handled below
	if sats < 0 {
		sign, u = "-", uint64(-sats) // #nosec G115 -- negated, so non-negative
	}
	return fmt.Sprintf("%s%d.%08d", sign, u/Coin, u%Coin)
}

// Describe explains tx, with addresses for net.
func (tx *Tx) Describe(net Network) Description {
	lt := tx.DescribeLockTime()
	d := Description{
		TxID:         tx.TxID().String(),
		WTxID:        tx.WTxID().String(),
		Version:      tx.Version,
		Size:         tx.Size(),
		StrippedSize: tx.StrippedSize(),
		VSize:        tx.VSize(),
		Weight:       tx.Weight(),
		SegWit:       tx.HasWitness(),
		Coinbase:     tx.IsCoinbase(),
		RBF:          tx.SignalsRBF(),
		LockTime:     LockTimeDescription{Value: lt.Value, Kind: lt.Kind, Enforced: lt.Enforced, Text: lt.String()},
		Check:        "ok",
	}
	if err := tx.Check(); err != nil {
		d.Check = err.Error()
	} else {
		d.TotalOutput = FormatBTC(tx.TotalOutput())
	}
	coinbase := tx.IsCoinbase()
	for _, in := range tx.Inputs {
		id := InputDescription{
			Vout:         in.PrevOut.Index,
			ScriptSigHex: hex.EncodeToString(in.ScriptSig),
			ScriptSigAsm: Asm(in.ScriptSig),
			Sequence:     in.Sequence,
			RelativeLock: "none",
		}
		if !coinbase {
			id.TxID = in.PrevOut.TxID.String()
			id.RelativeLock = RelativeLockOf(tx.Version, in.Sequence).String()
		}
		for _, item := range in.Witness {
			id.Witness = append(id.Witness, hex.EncodeToString(item))
		}
		d.Inputs = append(d.Inputs, id)
	}
	for i, out := range tx.Outputs {
		kind, _ := Classify(out.ScriptPubKey)
		d.Outputs = append(d.Outputs, OutputDescription{
			N:       i,
			Value:   FormatBTC(out.Value),
			Sats:    out.Value,
			Hex:     hex.EncodeToString(out.ScriptPubKey),
			Asm:     Asm(out.ScriptPubKey),
			Type:    kind,
			Address: Address(out.ScriptPubKey, net),
		})
	}
	return d
}
