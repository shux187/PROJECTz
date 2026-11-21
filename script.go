package btctx

import (
	"encoding/binary"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

// Opcodes the parser and classifier refer to by name.
const (
	OpPushData1     = 0x4c
	OpPushData2     = 0x4d
	OpPushData4     = 0x4e
	Op1Negate       = 0x4f
	Op1             = 0x51
	Op16            = 0x60
	OpReturn        = 0x6a
	OpDup           = 0x76
	OpEqual         = 0x87
	OpEqualVerify   = 0x88
	OpHash160       = 0xa9
	OpCheckSig      = 0xac
	OpCheckMultiSig = 0xae
	opCheckSigAdd   = 0xba
	opInvalidOpcode = 0xff
	maxPushOpcode   = OpPushData4
	opLastNamedNop  = 0xb9

	// MaxPubKeysPerMultisig is the most keys a bare multisig output can list.
	MaxPubKeysPerMultisig = 20
)

var opNames = map[byte]string{
	0x00: "0", OpPushData1: "OP_PUSHDATA1", OpPushData2: "OP_PUSHDATA2", OpPushData4: "OP_PUSHDATA4",
	Op1Negate: "-1", 0x50: "OP_RESERVED",
	0x61: "OP_NOP", 0x62: "OP_VER", 0x63: "OP_IF", 0x64: "OP_NOTIF", 0x65: "OP_VERIF",
	0x66: "OP_VERNOTIF", 0x67: "OP_ELSE", 0x68: "OP_ENDIF", 0x69: "OP_VERIFY", OpReturn: "OP_RETURN",
	0x6b: "OP_TOALTSTACK", 0x6c: "OP_FROMALTSTACK", 0x6d: "OP_2DROP", 0x6e: "OP_2DUP", 0x6f: "OP_3DUP",
	0x70: "OP_2OVER", 0x71: "OP_2ROT", 0x72: "OP_2SWAP", 0x73: "OP_IFDUP", 0x74: "OP_DEPTH",
	0x75: "OP_DROP", OpDup: "OP_DUP", 0x77: "OP_NIP", 0x78: "OP_OVER", 0x79: "OP_PICK",
	0x7a: "OP_ROLL", 0x7b: "OP_ROT", 0x7c: "OP_SWAP", 0x7d: "OP_TUCK",
	0x7e: "OP_CAT", 0x7f: "OP_SUBSTR", 0x80: "OP_LEFT", 0x81: "OP_RIGHT", 0x82: "OP_SIZE",
	0x83: "OP_INVERT", 0x84: "OP_AND", 0x85: "OP_OR", 0x86: "OP_XOR", OpEqual: "OP_EQUAL",
	OpEqualVerify: "OP_EQUALVERIFY", 0x89: "OP_RESERVED1", 0x8a: "OP_RESERVED2",
	0x8b: "OP_1ADD", 0x8c: "OP_1SUB", 0x8d: "OP_2MUL", 0x8e: "OP_2DIV", 0x8f: "OP_NEGATE",
	0x90: "OP_ABS", 0x91: "OP_NOT", 0x92: "OP_0NOTEQUAL", 0x93: "OP_ADD", 0x94: "OP_SUB",
	0x95: "OP_MUL", 0x96: "OP_DIV", 0x97: "OP_MOD", 0x98: "OP_LSHIFT", 0x99: "OP_RSHIFT",
	0x9a: "OP_BOOLAND", 0x9b: "OP_BOOLOR", 0x9c: "OP_NUMEQUAL", 0x9d: "OP_NUMEQUALVERIFY",
	0x9e: "OP_NUMNOTEQUAL", 0x9f: "OP_LESSTHAN", 0xa0: "OP_GREATERTHAN", 0xa1: "OP_LESSTHANOREQUAL",
	0xa2: "OP_GREATERTHANOREQUAL", 0xa3: "OP_MIN", 0xa4: "OP_MAX", 0xa5: "OP_WITHIN",
	0xa6: "OP_RIPEMD160", 0xa7: "OP_SHA1", 0xa8: "OP_SHA256", OpHash160: "OP_HASH160",
	0xaa: "OP_HASH256", 0xab: "OP_CODESEPARATOR", OpCheckSig: "OP_CHECKSIG", 0xad: "OP_CHECKSIGVERIFY",
	OpCheckMultiSig: "OP_CHECKMULTISIG", 0xaf: "OP_CHECKMULTISIGVERIFY",
	0xb0: "OP_NOP1", 0xb1: "OP_CHECKLOCKTIMEVERIFY", 0xb2: "OP_CHECKSEQUENCEVERIFY", 0xb3: "OP_NOP4",
	0xb4: "OP_NOP5", 0xb5: "OP_NOP6", 0xb6: "OP_NOP7", 0xb7: "OP_NOP8", 0xb8: "OP_NOP9",
	opLastNamedNop: "OP_NOP10", opCheckSigAdd: "OP_CHECKSIGADD", opInvalidOpcode: "OP_INVALIDOPCODE",
}

// OpName gives an opcode's name as Bitcoin Core's GetOpName does: numbers for OP_0, OP_1NEGATE and
// OP_1 to OP_16, and OP_UNKNOWN for the opcodes Bitcoin doesn't define.
func OpName(op byte) string {
	if op >= Op1 && op <= Op16 {
		return strconv.Itoa(int(op) - Op1 + 1)
	}
	if name, ok := opNames[op]; ok {
		return name
	}
	return "OP_UNKNOWN"
}

// ErrBadPush means a push opcode claimed more data than the script holds.
var ErrBadPush = errors.New("push runs past the end of the script")

// Instruction is one opcode of a script, with the data it pushes, if any.
type Instruction struct {
	Op   byte
	Data []byte
}

// Tokenize splits a script into instructions, as Bitcoin Core's GetScriptOp does. On a push that
// runs past the end, it returns the instructions before it, and ErrBadPush.
func Tokenize(script []byte) ([]Instruction, error) {
	var out []Instruction
	for i := 0; i < len(script); {
		op := script[i]
		i++
		if op > maxPushOpcode {
			out = append(out, Instruction{Op: op})
			continue
		}
		var size int
		switch op {
		case OpPushData1:
			if i+1 > len(script) {
				return out, ErrBadPush
			}
			size = int(script[i])
			i++
		case OpPushData2:
			if i+2 > len(script) {
				return out, ErrBadPush
			}
			size = int(binary.LittleEndian.Uint16(script[i:]))
			i += 2
		case OpPushData4:
			if i+4 > len(script) {
				return out, ErrBadPush
			}
			n := binary.LittleEndian.Uint32(script[i:])
			i += 4
			if int64(n) > int64(len(script)-i) {
				return out, ErrBadPush
			}
			size = int(n)
		default:
			size = int(op)
		}
		if size > len(script)-i {
			return out, ErrBadPush
		}
		out = append(out, Instruction{Op: op, Data: script[i : i+size]})
		i += size
	}
	return out, nil
}

// scriptNum decodes up to four bytes as Bitcoin's script number: little-endian, with the top bit
// of the last byte as the sign.
func scriptNum(b []byte) int64 {
	if len(b) == 0 {
		return 0
	}
	var v int64
	for i, x := range b {
		v |= int64(x) << (8 * i)
	}
	if b[len(b)-1]&0x80 != 0 {
		return -(v & ^(int64(0x80) << (8 * (len(b) - 1))))
	}
	return v
}

// Asm disassembles a script as Bitcoin Core's ScriptToAsmStr does: pushes of up to four bytes as
// numbers, longer ones as hex, and opcodes by name. A push that runs past the end ends it with
// "[error]".
func Asm(script []byte) string {
	ins, err := Tokenize(script)
	parts := make([]string, 0, len(ins)+1)
	for _, in := range ins {
		switch {
		case in.Op <= maxPushOpcode && len(in.Data) <= 4:
			parts = append(parts, strconv.FormatInt(scriptNum(in.Data), 10))
		case in.Op <= maxPushOpcode:
			parts = append(parts, hex.EncodeToString(in.Data))
		default:
			parts = append(parts, OpName(in.Op))
		}
	}
	if err != nil {
		parts = append(parts, "[error]")
	}
	return strings.Join(parts, " ")
}

// ScriptType is a standard output script's type, named as Bitcoin Core names them.
type ScriptType string

// The script types Bitcoin Core's Solver recognises.
const (
	TypeNonStandard    ScriptType = "nonstandard"
	TypePubKey         ScriptType = "pubkey"
	TypePubKeyHash     ScriptType = "pubkeyhash"
	TypeScriptHash     ScriptType = "scripthash"
	TypeMultiSig       ScriptType = "multisig"
	TypeNullData       ScriptType = "nulldata"
	TypeWitnessV0Key   ScriptType = "witness_v0_keyhash"
	TypeWitnessV0Scr   ScriptType = "witness_v0_scripthash"
	TypeWitnessV1Tap   ScriptType = "witness_v1_taproot"
	TypeAnchor         ScriptType = "anchor"
	TypeWitnessUnknown ScriptType = "witness_unknown"
)

// WitnessProgram reports whether script is a witness program, as BIP 141 defines one: a version
// opcode, OP_0 or OP_1 to OP_16, then a single push of 2 to 40 bytes, and nothing else.
func WitnessProgram(script []byte) (version int, program []byte, ok bool) {
	if len(script) < 4 || len(script) > 42 {
		return 0, nil, false
	}
	if script[0] != 0 && (script[0] < Op1 || script[0] > Op16) {
		return 0, nil, false
	}
	if int(script[1])+2 != len(script) {
		return 0, nil, false
	}
	if script[0] != 0 {
		version = int(script[0]) - Op1 + 1
	}
	return version, script[2:], true
}

// isPushOnly reports whether a script only pushes data, as OP_RETURN outputs' remainder must.
// OP_RESERVED counts as a push here, as it does in Bitcoin Core.
func isPushOnly(script []byte) bool {
	ins, err := Tokenize(script)
	if err != nil {
		return false
	}
	for _, in := range ins {
		if in.Op > Op16 {
			return false
		}
	}
	return true
}

// validPubKeySize mirrors Bitcoin Core's CPubKey::ValidSize: 33 bytes for a compressed key, 65
// for an uncompressed or hybrid one, judged by the first byte.
func validPubKeySize(b []byte) bool {
	if len(b) == 0 {
		return false
	}
	switch b[0] {
	case 0x02, 0x03:
		return len(b) == 33
	case 0x04, 0x06, 0x07:
		return len(b) == 65
	}
	return false
}

// Classify gives an output script's type, as Bitcoin Core's Solver does, and the data that
// identifies its owner: the hash, key or program, or for bare multisig the required number of
// signatures followed by the keys.
func Classify(script []byte) (ScriptType, [][]byte) {
	// P2SH: OP_HASH160 <20 bytes> OP_EQUAL, exactly.
	if len(script) == 23 && script[0] == OpHash160 && script[1] == 20 && script[22] == OpEqual {
		return TypeScriptHash, [][]byte{script[2:22]}
	}
	if version, program, ok := WitnessProgram(script); ok {
		switch {
		case version == 0 && len(program) == 20:
			return TypeWitnessV0Key, [][]byte{program}
		case version == 0 && len(program) == 32:
			return TypeWitnessV0Scr, [][]byte{program}
		case version == 1 && len(program) == 32:
			return TypeWitnessV1Tap, [][]byte{program}
		case version == 1 && len(program) == 2 && program[0] == 0x4e && program[1] == 0x73:
			return TypeAnchor, nil
		case version != 0:
			return TypeWitnessUnknown, [][]byte{{script[0] - Op1 + 1}, program}
		}
		return TypeNonStandard, nil
	}
	if len(script) >= 1 && script[0] == OpReturn && isPushOnly(script[1:]) {
		return TypeNullData, nil
	}
	ins, err := Tokenize(script)
	if err != nil {
		return TypeNonStandard, nil
	}
	// P2PK: <key> OP_CHECKSIG.
	if len(ins) == 2 && ins[1].Op == OpCheckSig && ins[0].Op <= maxPushOpcode && validPubKeySize(ins[0].Data) &&
		len(script) == len(ins[0].Data)+2 {
		return TypePubKey, [][]byte{ins[0].Data}
	}
	// P2PKH: OP_DUP OP_HASH160 <20 bytes> OP_EQUALVERIFY OP_CHECKSIG, exactly.
	if len(script) == 25 && script[0] == OpDup && script[1] == OpHash160 && script[2] == 20 &&
		script[23] == OpEqualVerify && script[24] == OpCheckSig {
		return TypePubKeyHash, [][]byte{script[3:23]}
	}
	// Bare multisig: m <key>... n OP_CHECKMULTISIG, with 1 <= m <= n <= 20.
	if keys, m, ok := matchMultisig(ins); ok {
		return TypeMultiSig, append([][]byte{{byte(m)}}, keys...) // #nosec G115 -- m is 1 to 20
	}
	return TypeNonStandard, nil
}

// matchMultisig follows Bitcoin Core's MatchMultisig: m, then every push of a valid-sized key, in
// any push form, then n, which must equal the number of keys, then OP_CHECKMULTISIG as the last
// byte. m and n are OP_1 to OP_16, or minimally encoded pushes, up to 20.
func matchMultisig(ins []Instruction) ([][]byte, int, bool) {
	if len(ins) < 3 || ins[len(ins)-1].Op != OpCheckMultiSig {
		return nil, 0, false
	}
	m, ok := scriptNumber(ins[0], 1, MaxPubKeysPerMultisig)
	if !ok {
		return nil, 0, false
	}
	i := 1
	var keys [][]byte
	for i < len(ins) && validPubKeySize(ins[i].Data) {
		keys = append(keys, ins[i].Data)
		i++
	}
	if i != len(ins)-2 {
		return nil, 0, false
	}
	n, ok := scriptNumber(ins[i], m, MaxPubKeysPerMultisig)
	if !ok || n != len(keys) {
		return nil, 0, false
	}
	return keys, m, true
}

// scriptNumber reads a small number the way Bitcoin Core's GetScriptNumber does: OP_1 to OP_16,
// or a minimal push of a minimally encoded number, between low and high.
func scriptNumber(in Instruction, low, high int) (int, bool) {
	var n int64
	switch {
	case in.Op >= Op1 && in.Op <= Op16:
		n = int64(in.Op) - Op1 + 1
	case in.Op <= maxPushOpcode:
		if !minimalPush(in) || !minimalNumber(in.Data) {
			return 0, false
		}
		n = scriptNum(in.Data)
	default:
		return 0, false
	}
	if n < int64(low) || n > int64(high) {
		return 0, false
	}
	return int(n), true
}

// minimalPush mirrors Bitcoin Core's CheckMinimalPush: data must be pushed with the shortest
// opcode that can push it.
func minimalPush(in Instruction) bool {
	d := in.Data
	switch {
	case len(d) == 0:
		return in.Op == 0
	case len(d) == 1 && d[0] >= 1 && d[0] <= 16:
		return false // OP_1 to OP_16 would do
	case len(d) == 1 && d[0] == 0x81:
		return false // OP_1NEGATE would do
	case len(d) <= 75:
		return int(in.Op) == len(d)
	case len(d) <= 255:
		return in.Op == OpPushData1
	case len(d) <= 65535:
		return in.Op == OpPushData2
	}
	return true
}

// minimalNumber reports whether d is a script number of at most four bytes, minimally encoded,
// as CScriptNum requires when told to: no unneeded zero byte at the top.
func minimalNumber(d []byte) bool {
	if len(d) > 4 {
		return false
	}
	if len(d) > 0 && d[len(d)-1]&0x7f == 0 && (len(d) <= 1 || d[len(d)-2]&0x80 == 0) {
		return false
	}
	return true
}
