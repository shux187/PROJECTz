package btctx

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"os"
	"testing"

	"github.com/btcsuite/btcd/wire/v2"
)

// The fixtures are real mainnet transactions, with what Blockstream's Esplora API says about
// them. scripts/fetch-fixtures.py wrote them.
type fixtureOutput struct {
	Value        int64  `json:"value"`
	ScriptPubKey string `json:"scriptpubkey"`
	Type         string `json:"type"`
	Address      string `json:"address"`
}

type fixture struct {
	Name     string          `json:"name"`
	TxID     string          `json:"txid"`
	Hex      string          `json:"hex"`
	Version  uint32          `json:"version"`
	LockTime uint32          `json:"locktime"`
	Size     int             `json:"size"`
	Weight   int             `json:"weight"`
	Outputs  []fixtureOutput `json:"outputs"`
}

func loadFixtures(t testing.TB) []fixture {
	t.Helper()
	b, err := os.ReadFile("testdata/mainnet.json")
	if err != nil {
		t.Fatal(err)
	}
	var file struct {
		Fixtures []fixture `json:"fixtures"`
	}
	if err := json.Unmarshal(b, &file); err != nil {
		t.Fatal(err)
	}
	if len(file.Fixtures) < 10 {
		t.Fatalf("only %d fixtures", len(file.Fixtures))
	}
	return file.Fixtures
}

// Esplora names output types after rust-bitcoin. These are Bitcoin Core's names for the same.
var esploraTypes = map[string]ScriptType{
	"p2pk":      TypePubKey,
	"p2pkh":     TypePubKeyHash,
	"p2sh":      TypeScriptHash,
	"v0_p2wpkh": TypeWitnessV0Key,
	"v0_p2wsh":  TypeWitnessV0Scr,
	"v1_p2tr":   TypeWitnessV1Tap,
	"op_return": TypeNullData,
	"multisig":  TypeMultiSig,
}

func TestRealTransactionsMatchEsplora(t *testing.T) {
	for _, f := range loadFixtures(t) {
		t.Run(f.Name, func(t *testing.T) {
			raw, err := hex.DecodeString(f.Hex)
			if err != nil {
				t.Fatal(err)
			}
			tx, err := Parse(raw)
			if err != nil {
				t.Fatal(err)
			}
			if got := tx.TxID().String(); got != f.TxID {
				t.Errorf("txid %s, want %s", got, f.TxID)
			}
			if tx.Size() != f.Size || tx.Weight() != f.Weight {
				t.Errorf("size %d and weight %d, want %d and %d", tx.Size(), tx.Weight(), f.Size, f.Weight)
			}
			if tx.Version != f.Version || tx.LockTime != f.LockTime {
				t.Errorf("version %d and lock time %d, want %d and %d", tx.Version, tx.LockTime, f.Version, f.LockTime)
			}
			if !bytes.Equal(tx.Serialize(), raw) {
				t.Error("serializing it again gave different bytes")
			}
			if err := tx.Check(); err != nil {
				t.Errorf("a mined transaction failed Check: %v", err)
			}
			if len(tx.Outputs) != len(f.Outputs) {
				t.Fatalf("%d outputs, want %d", len(tx.Outputs), len(f.Outputs))
			}
			for i, want := range f.Outputs {
				out := tx.Outputs[i]
				if out.Value != want.Value || hex.EncodeToString(out.ScriptPubKey) != want.ScriptPubKey {
					t.Errorf("output %d: value or script differs", i)
				}
				kind, _ := Classify(out.ScriptPubKey)
				if expected, ok := esploraTypes[want.Type]; ok && kind != expected {
					t.Errorf("output %d: type %s, Esplora says %s", i, kind, want.Type)
				}
				if got := Address(out.ScriptPubKey, Mainnet); got != want.Address {
					t.Errorf("output %d: address %q, Esplora says %q", i, got, want.Address)
				}
			}
		})
	}
}

func TestRealTransactionsMatchBtcd(t *testing.T) {
	for _, f := range loadFixtures(t) {
		raw, _ := hex.DecodeString(f.Hex)
		tx, err := Parse(raw)
		if err != nil {
			t.Fatalf("%s: %v", f.Name, err)
		}
		var msg wire.MsgTx
		if err := msg.Deserialize(bytes.NewReader(raw)); err != nil {
			t.Fatalf("%s: btcd: %v", f.Name, err)
		}
		if tx.TxID() != Hash(msg.TxHash()) || tx.WTxID() != Hash(msg.WitnessHash()) {
			t.Errorf("%s: ids differ from btcd's", f.Name)
		}
		if tx.StrippedSize() != msg.SerializeSizeStripped() {
			t.Errorf("%s: stripped size differs from btcd's", f.Name)
		}
	}
}

func TestTheFixturesCoverWhatTheyShould(t *testing.T) {
	var segwit, legacy, coinbase, rbf bool
	types := map[ScriptType]bool{}
	for _, f := range loadFixtures(t) {
		raw, _ := hex.DecodeString(f.Hex)
		tx, err := Parse(raw)
		if err != nil {
			t.Fatal(err)
		}
		segwit = segwit || tx.HasWitness()
		legacy = legacy || !tx.HasWitness()
		coinbase = coinbase || tx.IsCoinbase()
		rbf = rbf || tx.SignalsRBF()
		for _, out := range tx.Outputs {
			kind, _ := Classify(out.ScriptPubKey)
			types[kind] = true
		}
	}
	if !segwit || !legacy || !coinbase {
		t.Errorf("segwit %v, legacy %v, coinbase %v", segwit, legacy, coinbase)
	}
	for _, want := range []ScriptType{TypePubKey, TypePubKeyHash, TypeScriptHash, TypeWitnessV0Key,
		TypeWitnessV0Scr, TypeWitnessV1Tap, TypeNullData} {
		if !types[want] {
			t.Errorf("no fixture pays to %s", want)
		}
	}
}
