// Command btctx parses a raw Bitcoin transaction, given in hex, and explains it.
//
//	btctx [--json] [--network mainnet|testnet|signet|regtest] [HEX | --file PATH]
//
// With neither HEX nor --file, it reads the hex from standard input.
package main

import (
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/shux187/btctx"
)

// maxHexBytes caps the input: twice the largest transaction any block could hold, plus room for
// whitespace, so a huge input can't exhaust memory before it's refused.
const maxHexBytes = 2*btctx.MaxBlockWeight + 1<<16

func main() {
	os.Exit(run(os.Args[1:], os.Stdin, os.Stdout, os.Stderr))
}

// complain writes a message to standard error. If even that fails, there's nowhere left to
// report it, so its error is dropped on purpose.
func complain(w io.Writer, a ...any) {
	_, _ = fmt.Fprintln(w, a...)
}

func run(args []string, stdin io.Reader, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("btctx", flag.ContinueOnError)
	fs.SetOutput(stderr)
	asJSON := fs.Bool("json", false, "print JSON instead of text")
	netName := fs.String("network", "mainnet", "network for addresses: mainnet, testnet, signet or regtest")
	file := fs.String("file", "", "read the hex from this file")
	fs.Usage = func() {
		complain(stderr, "usage: btctx [--json] [--network NAME] [HEX | --file PATH]")
		complain(stderr, "Parses a raw Bitcoin transaction given in hex. With no HEX or --file, reads standard input.")
		fs.PrintDefaults()
	}
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 2
	}
	net, err := btctx.NetworkByName(*netName)
	if err != nil {
		complain(stderr, "btctx:", err)
		return 2
	}
	if fs.NArg() > 1 || (fs.NArg() == 1 && *file != "") {
		complain(stderr, "btctx: give one transaction, as HEX or with --file, not both")
		return 2
	}

	src := stdin
	switch {
	case fs.NArg() == 1:
		src = strings.NewReader(fs.Arg(0))
	case *file != "":
		f, err := os.Open(*file)
		if err != nil {
			complain(stderr, "btctx:", err)
			return 1
		}
		// Only read, so closing can't lose anything.
		defer func() { _ = f.Close() }()
		src = f
	}
	text, err := io.ReadAll(io.LimitReader(src, maxHexBytes+1))
	if err != nil {
		complain(stderr, "btctx: reading the input:", err)
		return 1
	}
	if len(text) > maxHexBytes {
		complain(stderr, fmt.Sprintf("btctx: input larger than %d bytes, more than any transaction could need", maxHexBytes))
		return 1
	}
	raw, err := hex.DecodeString(strings.Join(strings.Fields(string(text)), ""))
	if err != nil {
		complain(stderr, "btctx: the input isn't hex:", err)
		return 1
	}
	tx, err := btctx.Parse(raw)
	if err != nil {
		complain(stderr, "btctx: not a valid transaction:", err)
		return 1
	}

	d := tx.Describe(net)
	if *asJSON {
		enc := json.NewEncoder(stdout)
		enc.SetIndent("", "  ")
		err = enc.Encode(d)
	} else {
		err = printText(stdout, d)
	}
	if err != nil {
		complain(stderr, "btctx: writing the output:", err)
		return 1
	}
	return 0
}

func yesNo(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}

// output writes to w, and remembers the first error, so a run of writes is checked once.
type output struct {
	w   io.Writer
	err error
}

func (o *output) printf(format string, a ...any) {
	if o.err == nil {
		_, o.err = fmt.Fprintf(o.w, format, a...)
	}
}

func printText(w io.Writer, d btctx.Description) error {
	o := &output{w: w}
	o.printf("txid      %s\n", d.TxID)
	o.printf("wtxid     %s\n", d.WTxID)
	o.printf("version   %d\n", d.Version)
	o.printf("size      %d bytes (%d without witnesses), weight %d, vsize %d\n",
		d.Size, d.StrippedSize, d.Weight, d.VSize)
	o.printf("segwit    %s, coinbase %s, signals RBF %s\n", yesNo(d.SegWit), yesNo(d.Coinbase), yesNo(d.RBF))
	o.printf("locktime  %s\n", d.LockTime.Text)
	o.printf("check     %s\n", d.Check)

	o.printf("\ninputs (%d)\n", len(d.Inputs))
	for i, in := range d.Inputs {
		if d.Coinbase {
			o.printf("  #%d  coinbase\n", i)
		} else {
			o.printf("  #%d  %s:%d\n", i, in.TxID, in.Vout)
		}
		if in.ScriptSigAsm != "" {
			o.printf("      scriptSig  %s\n", in.ScriptSigAsm)
		}
		for j, item := range in.Witness {
			o.printf("      witness %d  %s\n", j, item)
		}
		o.printf("      sequence   0x%08x, relative lock %s\n", in.Sequence, in.RelativeLock)
	}

	o.printf("\noutputs (%d)", len(d.Outputs))
	if d.TotalOutput != "" {
		o.printf(", %s BTC in all", d.TotalOutput)
	}
	o.printf("\n")
	for _, out := range d.Outputs {
		o.printf("  #%d  %s BTC  %s", out.N, out.Value, out.Type)
		if out.Address != "" {
			o.printf("  %s", out.Address)
		}
		o.printf("\n      %s\n", out.Asm)
	}
	return o.err
}
