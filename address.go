package btctx

import (
	"crypto/sha256"
	"fmt"
	"math/big"
	"strings"
)

// Network holds the prefixes a network's addresses use.
type Network struct {
	Name string
	// PubKeyHashPrefix and ScriptHashPrefix are Base58Check version bytes.
	PubKeyHashPrefix byte
	ScriptHashPrefix byte
	// HRP is the human-readable part of Bech32 and Bech32m addresses.
	HRP string
}

// The networks Bitcoin Core knows. Signet shares testnet's prefixes.
var (
	Mainnet = Network{Name: "mainnet", PubKeyHashPrefix: 0x00, ScriptHashPrefix: 0x05, HRP: "bc"}
	Testnet = Network{Name: "testnet", PubKeyHashPrefix: 0x6f, ScriptHashPrefix: 0xc4, HRP: "tb"}
	Signet  = Network{Name: "signet", PubKeyHashPrefix: 0x6f, ScriptHashPrefix: 0xc4, HRP: "tb"}
	Regtest = Network{Name: "regtest", PubKeyHashPrefix: 0x6f, ScriptHashPrefix: 0xc4, HRP: "bcrt"}
)

// NetworkByName finds a network by its name, as the command-line tool's --network flag gives it.
func NetworkByName(name string) (Network, error) {
	for _, n := range []Network{Mainnet, Testnet, Signet, Regtest} {
		if n.Name == name {
			return n, nil
		}
	}
	return Network{}, fmt.Errorf("unknown network %q: use mainnet, testnet, signet or regtest", name)
}

// Address gives the address an output script pays to on net, or "" for a script that has none:
// bare keys, bare multisig, OP_RETURN data and non-standard scripts.
func Address(script []byte, net Network) string {
	kind, data := Classify(script)
	switch kind {
	case TypePubKeyHash:
		return Base58Check(net.PubKeyHashPrefix, data[0])
	case TypeScriptHash:
		return Base58Check(net.ScriptHashPrefix, data[0])
	case TypeWitnessV0Key, TypeWitnessV0Scr, TypeWitnessV1Tap, TypeWitnessUnknown, TypeAnchor:
		version, program, _ := WitnessProgram(script)
		addr, err := SegWitAddress(net.HRP, version, program)
		if err != nil {
			return ""
		}
		return addr
	}
	return ""
}

const base58Alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

// Base58Check encodes a version byte and payload with a four-byte checksum, the first four bytes
// of their double SHA-256, as legacy addresses are.
func Base58Check(version byte, payload []byte) string {
	b := append([]byte{version}, payload...)
	first := sha256.Sum256(b)
	second := sha256.Sum256(first[:])
	return base58(append(b, second[:4]...))
}

func base58(b []byte) string {
	var out []byte
	n := new(big.Int).SetBytes(b)
	radix, mod := big.NewInt(58), new(big.Int)
	for n.Sign() > 0 {
		n.DivMod(n, radix, mod)
		out = append(out, base58Alphabet[mod.Int64()])
	}
	// Each leading zero byte is written as a leading "1".
	for _, x := range b {
		if x != 0 {
			break
		}
		out = append(out, base58Alphabet[0])
	}
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return string(out)
}

const bech32Charset = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"

// The checksum constants: Bech32 for witness version 0 (BIP 173), and Bech32m for versions 1 to
// 16 (BIP 350).
const (
	bech32Const  = 1
	bech32mConst = 0x2bc830a3
)

func bech32Polymod(values []byte) uint32 {
	gen := [5]uint32{0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3}
	chk := uint32(1)
	for _, v := range values {
		top := chk >> 25
		chk = (chk&0x1ffffff)<<5 ^ uint32(v)
		for i := range gen {
			if (top>>i)&1 == 1 {
				chk ^= gen[i]
			}
		}
	}
	return chk
}

func hrpExpand(hrp string) []byte {
	out := make([]byte, 0, len(hrp)*2+1)
	for i := 0; i < len(hrp); i++ {
		out = append(out, hrp[i]>>5)
	}
	out = append(out, 0)
	for i := 0; i < len(hrp); i++ {
		out = append(out, hrp[i]&31)
	}
	return out
}

// convertBits regroups 8-bit bytes into 5-bit groups, padding the last group with zeros.
func convertBits(data []byte) []byte {
	var out []byte
	acc, bits := uint32(0), uint(0)
	for _, b := range data {
		acc = acc<<8 | uint32(b)
		bits += 8
		for bits >= 5 {
			bits -= 5
			out = append(out, byte((acc>>bits)&31))
		}
	}
	if bits > 0 {
		out = append(out, byte((acc<<(5-bits))&31))
	}
	return out
}

// SegWitAddress encodes a witness program as BIP 173 and BIP 350 define: Bech32 for version 0,
// Bech32m for versions 1 to 16. It refuses programs those BIPs don't allow.
func SegWitAddress(hrp string, version int, program []byte) (string, error) {
	if version < 0 || version > 16 {
		return "", fmt.Errorf("witness version %d isn't 0 to 16", version)
	}
	if len(program) < 2 || len(program) > 40 {
		return "", fmt.Errorf("witness program of %d bytes isn't 2 to 40", len(program))
	}
	if version == 0 && len(program) != 20 && len(program) != 32 {
		return "", fmt.Errorf("version 0 program of %d bytes isn't 20 or 32", len(program))
	}
	constant := uint32(bech32Const)
	if version != 0 {
		constant = bech32mConst
	}
	data := append([]byte{byte(version)}, convertBits(program)...)
	values := append(hrpExpand(hrp), data...)
	values = append(values, 0, 0, 0, 0, 0, 0)
	mod := bech32Polymod(values) ^ constant
	var sb strings.Builder
	sb.WriteString(hrp)
	sb.WriteByte('1')
	for _, d := range data {
		sb.WriteByte(bech32Charset[d])
	}
	for i := 0; i < 6; i++ {
		sb.WriteByte(bech32Charset[(mod>>(5*(5-i)))&31])
	}
	return sb.String(), nil
}
