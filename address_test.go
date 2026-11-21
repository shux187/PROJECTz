package btctx

import (
	"bytes"
	"math/rand/v2"
	"testing"

	"github.com/btcsuite/btcd/address/v2"
	"github.com/btcsuite/btcd/address/v2/bech32"
	"github.com/btcsuite/btcd/chaincfg/v2"
)

// btcd's address package is the reference: every address here is also made by it, from the same
// random hash or program, on each network, and the two must be identical.

var btcdParams = map[string]*chaincfg.Params{
	"mainnet": &chaincfg.MainNetParams,
	"testnet": &chaincfg.TestNet3Params,
	"regtest": &chaincfg.RegressionNetParams,
	"signet":  &chaincfg.SigNetParams,
}

func TestAddressesMatchBtcd(t *testing.T) {
	rng := rand.New(rand.NewPCG(3, 4))
	for _, net := range []Network{Mainnet, Testnet, Signet, Regtest} {
		params := btcdParams[net.Name]
		for range 500 {
			h20, h32 := randomBytes(rng, 20), randomBytes(rng, 32)
			// Leading zero bytes become leading "1"s in Base58, so test some.
			if rng.IntN(4) == 0 {
				h20[0], h20[1] = 0, 0
			}
			check := func(kind string, script []byte, want address.Address, err error) {
				t.Helper()
				if err != nil {
					t.Fatal(err)
				}
				if got := Address(script, net); got != want.EncodeAddress() {
					t.Fatalf("%s %s: got %s, btcd says %s", net.Name, kind, got, want.EncodeAddress())
				}
			}
			a1, err := address.NewAddressPubKeyHash(h20, params)
			check("P2PKH", append(append([]byte{OpDup, OpHash160, 20}, h20...), OpEqualVerify, OpCheckSig), a1, err)
			a2, err := address.NewAddressScriptHashFromHash(h20, params)
			check("P2SH", append(append([]byte{OpHash160, 20}, h20...), OpEqual), a2, err)
			a3, err := address.NewAddressWitnessPubKeyHash(h20, params)
			check("P2WPKH", append([]byte{0x00, 20}, h20...), a3, err)
			a4, err := address.NewAddressWitnessScriptHash(h32, params)
			check("P2WSH", append([]byte{0x00, 32}, h32...), a4, err)
			a5, err := address.NewAddressTaproot(h32, params)
			check("P2TR", append([]byte{Op1, 32}, h32...), a5, err)
		}
		anchor, err := address.NewAddressPayToAnchor(params)
		if err != nil {
			t.Fatal(err)
		}
		if got := Address([]byte{Op1, 0x02, 0x4e, 0x73}, net); got != anchor.EncodeAddress() {
			t.Errorf("%s anchor: got %s, btcd says %s", net.Name, got, anchor.EncodeAddress())
		}
	}
}

func TestFutureWitnessVersionsUseBech32m(t *testing.T) {
	rng := rand.New(rand.NewPCG(5, 6))
	for version := 1; version <= 16; version++ {
		program := randomBytes(rng, 2+rng.IntN(39))
		got, err := SegWitAddress("bc", version, program)
		if err != nil {
			t.Fatal(err)
		}
		groups, err := bech32.ConvertBits(program, 8, 5, true)
		if err != nil {
			t.Fatal(err)
		}
		want, err := bech32.EncodeM("bc", append([]byte{byte(version)}, groups...))
		if err != nil {
			t.Fatal(err)
		}
		if got != want {
			t.Errorf("version %d: got %s, btcd says %s", version, got, want)
		}
	}
}

func TestSegWitAddressRefusesWhatTheBIPsForbid(t *testing.T) {
	for _, c := range []struct {
		version int
		size    int
	}{{-1, 20}, {17, 32}, {0, 21}, {0, 1}, {1, 1}, {1, 41}} {
		if _, err := SegWitAddress("bc", c.version, bytes.Repeat([]byte{1}, c.size)); err == nil {
			t.Errorf("version %d with %d bytes was accepted", c.version, c.size)
		}
	}
}

func TestScriptsWithoutAddressesGetNone(t *testing.T) {
	for _, h := range []string{"21" + key33 + "ac", "6a0401020304", "", "51" + "21" + key33 + "51ae", "0019" + h20 + "aabbccddee"} {
		if got := Address(mustHex(t, h), Mainnet); got != "" {
			t.Errorf("%s: got address %s", h, got)
		}
	}
}

func TestNetworkByName(t *testing.T) {
	for _, name := range []string{"mainnet", "testnet", "signet", "regtest"} {
		if n, err := NetworkByName(name); err != nil || n.Name != name {
			t.Errorf("%s: %v", name, err)
		}
	}
	if _, err := NetworkByName("litecoin"); err == nil {
		t.Error("an unknown network was accepted")
	}
}
