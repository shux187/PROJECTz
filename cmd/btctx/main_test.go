package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/shux187/btctx"
)

func fixtureHex(t *testing.T, name string) (string, string) {
	t.Helper()
	b, err := os.ReadFile("../../testdata/mainnet.json")
	if err != nil {
		t.Fatal(err)
	}
	var file struct {
		Fixtures []struct{ Name, TxID, Hex string } `json:"fixtures"`
	}
	if err := json.Unmarshal(b, &file); err != nil {
		t.Fatal(err)
	}
	for _, f := range file.Fixtures {
		if f.Name == name {
			return f.Hex, f.TxID
		}
	}
	t.Fatalf("no fixture %s", name)
	return "", ""
}

func runCLI(t *testing.T, stdin string, args ...string) (int, string, string) {
	t.Helper()
	var out, errOut bytes.Buffer
	code := run(args, strings.NewReader(stdin), &out, &errOut)
	return code, out.String(), errOut.String()
}

func TestJSONOutputDescribesARealTransaction(t *testing.T) {
	hexTx, txid := fixtureHex(t, "first_taproot_spend")
	code, out, errOut := runCLI(t, "", "--json", hexTx)
	if code != 0 {
		t.Fatalf("exit %d: %s", code, errOut)
	}
	var d btctx.Description
	if err := json.Unmarshal([]byte(out), &d); err != nil {
		t.Fatal(err)
	}
	if d.TxID != txid || !d.SegWit || d.Check != "ok" || len(d.Inputs) == 0 {
		t.Errorf("got %+v", d)
	}
}

func TestTextOutputReadsStdinAndFiles(t *testing.T) {
	hexTx, txid := fixtureHex(t, "genesis_coinbase")
	code, out, _ := runCLI(t, hexTx+"\n")
	if code != 0 || !strings.Contains(out, "txid      "+txid) || !strings.Contains(out, "coinbase yes") ||
		!strings.Contains(out, "50.00000000 BTC  pubkey") {
		t.Errorf("from stdin, exit %d:\n%s", code, out)
	}
	path := filepath.Join(t.TempDir(), "tx.hex")
	// Hex split across lines, as it's often pasted.
	if err := os.WriteFile(path, []byte(hexTx[:40]+"\n  "+hexTx[40:]+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	code, out, _ = runCLI(t, "", "--file", path)
	if code != 0 || !strings.Contains(out, txid) {
		t.Errorf("from a file, exit %d:\n%s", code, out)
	}
}

func TestAddressesFollowTheNetworkFlag(t *testing.T) {
	hexTx, _ := fixtureHex(t, "pays_p2wpkh")
	_, mainnet, _ := runCLI(t, "", hexTx)
	_, testnet, _ := runCLI(t, "", "--network", "testnet", hexTx)
	if !strings.Contains(mainnet, " bc1q") || !strings.Contains(testnet, " tb1q") {
		t.Errorf("mainnet:\n%s\ntestnet:\n%s", mainnet, testnet)
	}
}

func TestBadInputExitsWithAnError(t *testing.T) {
	cases := []struct {
		name string
		args []string
		in   string
		code int
		want string
	}{
		{"not hex", []string{"zz"}, "", 1, "isn't hex"},
		{"not a transaction", []string{"00"}, "", 1, "not a valid transaction"},
		{"two transactions", []string{"00", "11"}, "", 2, "give one transaction"},
		{"an unknown network", []string{"--network", "dogecoin", "00"}, "", 2, "unknown network"},
		{"a missing file", []string{"--file", "/does/not/exist"}, "", 1, "btctx:"},
		{"input too large", nil, strings.Repeat("0", maxHexBytes+1), 1, "larger than"},
	}
	for _, c := range cases {
		code, _, errOut := runCLI(t, c.in, c.args...)
		if code != c.code || !strings.Contains(errOut, c.want) {
			t.Errorf("%s: exit %d, %q", c.name, code, errOut)
		}
	}
	if code, _, _ := runCLI(t, "", "--help"); code != 0 {
		t.Errorf("--help: exit %d", code)
	}
}
