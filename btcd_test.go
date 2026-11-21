package btctx

import (
	"bytes"
	"math/rand/v2"
	"testing"

	"github.com/btcsuite/btcd/chainhash/v2"
	"github.com/btcsuite/btcd/wire/v2"
)

// btcd is the reference these tests compare with: an independent Go implementation of Bitcoin,
// used by lnd among others. Every transaction here is built with btcd and serialized by it, then
// parsed by this package, and the two must agree on every field, both ids and every size.

func randomBytes(rng *rand.Rand, n int) []byte {
	b := make([]byte, n)
	for i := range b {
		b[i] = byte(rng.Uint32() & 0xff)
	}
	return b
}

// randomMsgTx builds a transaction with random contents. Sizes cross the CompactSize boundaries
// at 253 and 65,536 now and then, so every width of length is exercised.
func randomMsgTx(rng *rand.Rand, withWitness bool) *wire.MsgTx {
	msg := wire.NewMsgTx(int32(rng.Uint32())) // #nosec G115 -- any version, as Bitcoin allows
	size := func() int {
		switch rng.IntN(20) {
		case 0:
			return 253 + rng.IntN(300)
		case 1:
			return 65_536 + rng.IntN(100)
		default:
			return rng.IntN(80)
		}
	}
	for range 1 + rng.IntN(4) {
		var h chainhash.Hash
		copy(h[:], randomBytes(rng, 32))
		in := wire.NewTxIn(wire.NewOutPoint(&h, rng.Uint32()), randomBytes(rng, size()), nil)
		in.Sequence = rng.Uint32()
		if withWitness {
			for range rng.IntN(4) {
				in.Witness = append(in.Witness, randomBytes(rng, size()))
			}
		}
		msg.AddTxIn(in)
	}
	if withWitness && !msg.HasWitness() {
		msg.TxIn[0].Witness = wire.TxWitness{randomBytes(rng, 1+rng.IntN(70))}
	}
	for range rng.IntN(5) {
		msg.AddTxOut(wire.NewTxOut(int64(rng.Uint64()), randomBytes(rng, size()))) // #nosec G115 -- any value
	}
	msg.LockTime = rng.Uint32()
	return msg
}

func serializeWithBtcd(t *testing.T, msg *wire.MsgTx) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := msg.Serialize(&buf); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestEveryFieldMatchesBtcdForRandomTransactions(t *testing.T) {
	rng := rand.New(rand.NewPCG(1, 2))
	for i := range 2000 {
		msg := randomMsgTx(rng, i%2 == 0)
		raw := serializeWithBtcd(t, msg)
		tx, err := Parse(raw)
		if err != nil {
			t.Fatalf("transaction %d, which btcd serialized: %v", i, err)
		}
		if uint32(msg.Version) != tx.Version || msg.LockTime != tx.LockTime { // #nosec G115 -- same bits
			t.Fatalf("transaction %d: version or lock time differs", i)
		}
		if len(msg.TxIn) != len(tx.Inputs) || len(msg.TxOut) != len(tx.Outputs) {
			t.Fatalf("transaction %d: input or output count differs", i)
		}
		for j, in := range msg.TxIn {
			got := tx.Inputs[j]
			if got.PrevOut.TxID != Hash(in.PreviousOutPoint.Hash) || got.PrevOut.Index != in.PreviousOutPoint.Index ||
				!bytes.Equal(got.ScriptSig, in.SignatureScript) || got.Sequence != in.Sequence ||
				len(got.Witness) != len(in.Witness) {
				t.Fatalf("transaction %d, input %d differs", i, j)
			}
			for k := range in.Witness {
				if !bytes.Equal(got.Witness[k], in.Witness[k]) {
					t.Fatalf("transaction %d, input %d, witness item %d differs", i, j, k)
				}
			}
		}
		for j, out := range msg.TxOut {
			if tx.Outputs[j].Value != out.Value || !bytes.Equal(tx.Outputs[j].ScriptPubKey, out.PkScript) {
				t.Fatalf("transaction %d, output %d differs", i, j)
			}
		}
		if tx.TxID() != Hash(msg.TxHash()) || tx.WTxID() != Hash(msg.WitnessHash()) {
			t.Fatalf("transaction %d: ids differ from btcd's", i)
		}
		if tx.TxID().String() != msg.TxHash().String() {
			t.Fatalf("transaction %d: the txid is shown in a different byte order from btcd's", i)
		}
		if tx.Size() != msg.SerializeSize() || tx.StrippedSize() != msg.SerializeSizeStripped() {
			t.Fatalf("transaction %d: sizes differ from btcd's", i)
		}
		if !bytes.Equal(tx.Serialize(), raw) {
			t.Fatalf("transaction %d: serializing it again gave different bytes", i)
		}
	}
}

// Where this package and btcd disagree, it follows Bitcoin Core, which defines what's valid.
// These are the differences found, kept here so a change in either shows up.
func TestKnownDifferencesFromBtcd(t *testing.T) {
	t.Run("a legacy transaction with no inputs or outputs", func(t *testing.T) {
		// Bitcoin Core reads the zero after the empty input count as a zero flag, so as a legacy
		// transaction with no outputs. btcd expects the SegWit flag there, and refuses it.
		raw := []byte{1, 0, 0, 0, 0x00, 0x00, 0, 0, 0, 0}
		if _, err := Parse(raw); err != nil {
			t.Errorf("Parse: %v", err)
		}
		var msg wire.MsgTx
		if err := msg.Deserialize(bytes.NewReader(raw)); err == nil {
			t.Error("btcd now accepts it: this difference has gone")
		}
	})
	t.Run("trailing data", func(t *testing.T) {
		// btcd reads a transaction from a stream and leaves the rest unread. Parse is given exactly
		// one transaction, so anything after it is refused, as Bitcoin Core's decoderawtransaction
		// refuses it.
		raw := append(handTx().Serialize(), 0xff)
		if _, err := Parse(raw); err == nil {
			t.Error("Parse accepted trailing data")
		}
		var msg wire.MsgTx
		r := bytes.NewReader(raw)
		if err := msg.Deserialize(r); err != nil || r.Len() != 1 {
			t.Errorf("btcd: %v, %d bytes left; want it to read the transaction and leave 1", err, r.Len())
		}
	})
}

func TestBothRefuseAWitnessFlagWithOnlyEmptyWitnesses(t *testing.T) {
	tx := handTx()
	tx.Inputs[0].Witness = nil
	raw := tx.serialize(false)
	segwit := append(append(append([]byte{}, raw[:4]...), 0x00, 0x01), raw[4:len(raw)-4]...)
	segwit = append(append(segwit, 0x00), raw[len(raw)-4:]...)
	if _, err := Parse(segwit); err == nil {
		t.Error("Parse accepted it")
	}
	var msg wire.MsgTx
	if err := msg.Deserialize(bytes.NewReader(segwit)); err == nil {
		t.Error("btcd accepted it")
	}
}
