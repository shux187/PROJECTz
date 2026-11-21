package btctx

import (
	"bytes"
	"encoding/hex"
	"errors"
	"strings"
	"testing"
)

func mustHex(t *testing.T, s string) []byte {
	t.Helper()
	b, err := hex.DecodeString(strings.ReplaceAll(s, " ", ""))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

var (
	key33 = "02" + strings.Repeat("11", 32)
	key65 = "04" + strings.Repeat("22", 64)
	h20   = strings.Repeat("33", 20)
	h32   = strings.Repeat("44", 32)
)

func TestClassifyFollowsBitcoinCoresSolver(t *testing.T) {
	cases := []struct {
		name, script string
		want         ScriptType
	}{
		{"P2PKH", "76a914" + h20 + "88ac", TypePubKeyHash},
		{"P2SH", "a914" + h20 + "87", TypeScriptHash},
		{"P2WPKH", "0014" + h20, TypeWitnessV0Key},
		{"P2WSH", "0020" + h32, TypeWitnessV0Scr},
		{"P2TR", "5120" + h32, TypeWitnessV1Tap},
		{"pay-to-anchor", "51024e73", TypeAnchor},
		{"future witness version", "6010" + strings.Repeat("55", 16), TypeWitnessUnknown},
		{"version 1, but not 32 bytes", "5114" + h20, TypeWitnessUnknown},
		{"version 0 of a length BIP 141 doesn't allow", "0019" + strings.Repeat("66", 25), TypeNonStandard},
		{"compressed P2PK", "21" + key33 + "ac", TypePubKey},
		{"uncompressed P2PK", "41" + key65 + "ac", TypePubKey},
		{"hybrid P2PK, which Core still counts", "41" + "06" + strings.Repeat("22", 64) + "ac", TypePubKey},
		{"P2PK with a bad key prefix", "21" + "05" + strings.Repeat("11", 32) + "ac", TypeNonStandard},
		{"P2PK pushed with OP_PUSHDATA1", "4c21" + key33 + "ac", TypeNonStandard},
		{"1-of-2 multisig", "51" + "21" + key33 + "41" + key65 + "52ae", TypeMultiSig},
		{"multisig with a key pushed by OP_PUSHDATA1", "51" + "4c21" + key33 + "51ae", TypeMultiSig},
		{"multisig with m > n", "52" + "21" + key33 + "51ae", TypeNonStandard},
		{"multisig with n not matching the keys", "51" + "21" + key33 + "52ae", TypeNonStandard},
		{"multisig with m as a non-minimal push", "0101" + "21" + key33 + "51ae", TypeNonStandard},
		{"multisig with bytes after OP_CHECKMULTISIG", "51" + "21" + key33 + "51ae" + "00", TypeNonStandard},
		{"OP_RETURN with data", "6a0b68656c6c6f20776f726c64", TypeNullData},
		{"bare OP_RETURN", "6a", TypeNullData},
		{"OP_RETURN, then a non-push opcode", "6a76", TypeNonStandard},
		{"OP_RETURN, then OP_RESERVED, which counts as a push", "6a50", TypeNullData},
		{"empty", "", TypeNonStandard},
		{"truncated push", "4c05aabb", TypeNonStandard},
		{"P2SH with a byte after it", "a914" + h20 + "8700", TypeNonStandard},
		{"a 41-byte program, past BIP 141's 40", "0029" + strings.Repeat("77", 41), TypeNonStandard},
		{"witness version 2", "5214" + h20, TypeWitnessUnknown},
		{"multisig with m as -1, which OP_1NEGATE should push", "0181" + "21" + key33 + "51ae", TypeNonStandard},
		{"multisig with m in five bytes, past CScriptNum's four", "050100000000" + "21" + key33 + "51ae", TypeNonStandard},
		{"multisig with m as 1 with a needless zero byte", "020100" + "21" + key33 + "51ae", TypeNonStandard},
	}
	for _, c := range cases {
		got, _ := Classify(mustHex(t, c.script))
		if got != c.want {
			t.Errorf("%s: got %s, want %s", c.name, got, c.want)
		}
	}
}

func TestMultisigCountsCanBeMinimalPushesUpTo20(t *testing.T) {
	var keys strings.Builder
	for range 17 {
		keys.WriteString("21" + key33)
	}
	// 17 needs a push: 0x01 0x11. OP_16 is the highest small-number opcode.
	script := mustHex(t, "0111"+keys.String()+"0111"+"ae")
	kind, data := Classify(script)
	if kind != TypeMultiSig || data[0][0] != 17 || len(data) != 18 {
		t.Errorf("17-of-17: got %s with %d items", kind, len(data))
	}
}

func TestClassifyReturnsTheIdentifyingData(t *testing.T) {
	_, data := Classify(mustHex(t, "76a914"+h20+"88ac"))
	if hex.EncodeToString(data[0]) != h20 {
		t.Errorf("P2PKH hash: got %x", data[0])
	}
	_, data = Classify(mustHex(t, "5120"+h32))
	if hex.EncodeToString(data[0]) != h32 {
		t.Errorf("P2TR key: got %x", data[0])
	}
}

func TestAsmMatchesBitcoinCoresFormat(t *testing.T) {
	cases := []struct{ script, want string }{
		{"76a914" + h20 + "88ac", "OP_DUP OP_HASH160 " + h20 + " OP_EQUALVERIFY OP_CHECKSIG"},
		{"0014" + h20, "0 " + h20},
		{"5120" + h32, "1 " + h32},
		// Pushes of up to four bytes are shown as numbers: 0x81 is -1, 0xff00 is 255.
		{"6a01810002ff00", "OP_RETURN -1 0 255"},
		{"4f5060", "-1 OP_RESERVED 16"},
		{"b1b2ba", "OP_CHECKLOCKTIMEVERIFY OP_CHECKSEQUENCEVERIFY OP_CHECKSIGADD"},
		{"bbff", "OP_UNKNOWN OP_INVALIDOPCODE"},
		{"4c05aabb", "[error]"},
		{"76" + "4d0300aabbcc", "OP_DUP -5028778"},
	}
	for _, c := range cases {
		if got := Asm(mustHex(t, c.script)); got != c.want {
			t.Errorf("%s: got %q, want %q", c.script, got, c.want)
		}
	}
}

func TestTokenizeHandlesEveryPushForm(t *testing.T) {
	script := mustHex(t, "02aabb"+"4c02ccdd"+"4d0200eeff"+"4e020000001122"+"00")
	ins, err := Tokenize(script)
	if err != nil {
		t.Fatal(err)
	}
	want := [][]byte{{0xaa, 0xbb}, {0xcc, 0xdd}, {0xee, 0xff}, {0x11, 0x22}, {}}
	if len(ins) != len(want) {
		t.Fatalf("got %d instructions", len(ins))
	}
	for i := range want {
		if !bytes.Equal(ins[i].Data, want[i]) {
			t.Errorf("instruction %d: got %x", i, ins[i].Data)
		}
	}
	for _, bad := range []string{"4c", "4d01", "4e010000", "4effffffff00", "05aabb"} {
		if _, err := Tokenize(mustHex(t, bad)); !errors.Is(err, ErrBadPush) {
			t.Errorf("%s: got %v, want ErrBadPush", bad, err)
		}
	}
}

func TestOpNameNamesEveryOpcodeOrCallsItUnknown(t *testing.T) {
	named := 0
	for op := 0; op < 256; op++ {
		if name := OpName(byte(op)); name != "OP_UNKNOWN" {
			named++
		}
	}
	// OP_0, the three OP_PUSHDATA opcodes, 0x4f to 0xba, and 0xff. The direct pushes, 0x01 to
	// 0x4b, have no names of their own.
	if named != 1+3+(0xba-0x4f+1)+1 {
		t.Errorf("%d opcodes named", named)
	}
}
