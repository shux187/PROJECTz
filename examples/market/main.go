// Command market stages an AMM pool on xrpld in standalone mode, for trying ammlens on. It makes
// an issuer of USD and a provider who creates a pool of 10,000 XRP and 25,000 USD at a fee of
// 0.5%, writes the provider's seed to a file only its owner can read, and prints the issuer.
//
//	go run ./examples/market --seed-file provider.seed
//
// The server makes the accounts and signs for them, with its admin-only wallet_propose and sign
// methods. That's only safe on a test server, so it refuses to run on any server that isn't in
// standalone mode. The accounts are funded from a standalone ledger's genesis account.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"time"
)

// The genesis account of a standalone ledger, with the seed the XRP Ledger's documentation gives
// for it. It exists only on standalone servers, never on Mainnet, Testnet or Devnet.
const (
	genesis     = "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh"
	genesisSeed = "snoPBrXtMeMyMHUVTgbuqAfg1SUTb"
)

// asfDefaultRipple lets an issuer's tokens move between its holders.
const asfDefaultRipple = 8

type account struct {
	address, seed string
}

type server struct {
	ctx  context.Context
	url  string
	http *http.Client
}

func main() {
	os.Exit(run())
}

func run() int {
	url := os.Getenv("XRPL_URL")
	if url == "" {
		url = "http://127.0.0.1:5005"
	}
	flag.StringVar(&url, "url", url, "a standalone xrpld's JSON-RPC URL")
	seedFile := flag.String("seed-file", "provider.seed", "where to write the provider's seed; it mustn't exist yet")
	flag.Parse()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	s := &server{ctx: ctx, url: url, http: &http.Client{Timeout: 30 * time.Second}}
	if err := stage(s, *seedFile, os.Stdout); err != nil {
		_, _ = fmt.Fprintln(os.Stderr, "market:", err)
		return 1
	}
	return 0
}

func stage(s *server, seedFile string, out io.Writer) error {
	// Only a standalone server closes a ledger when asked.
	if _, err := s.rpc("ledger_accept", map[string]any{}); err != nil {
		return fmt.Errorf("this needs xrpld in standalone mode: %w", err)
	}
	issuer, err := s.account(1_000)
	if err != nil {
		return err
	}
	provider, err := s.account(100_000)
	if err != nil {
		return err
	}
	usd := func(value string) map[string]any {
		return map[string]any{"currency": "USD", "issuer": issuer.address, "value": value}
	}
	steps := []struct {
		from   account
		fields map[string]any
	}{
		{issuer, map[string]any{"TransactionType": "AccountSet", "SetFlag": asfDefaultRipple}},
		{provider, map[string]any{"TransactionType": "TrustSet", "LimitAmount": usd("1000000000")}},
		{issuer, map[string]any{"TransactionType": "Payment", "Destination": provider.address, "Amount": usd("100000")}},
		// AMMCreate costs an owner reserve as its fee.
		{provider, map[string]any{"TransactionType": "AMMCreate", "Amount": "10000000000", "Amount2": usd("25000"), "TradingFee": 500, "Fee": "5000000"}},
	}
	for _, step := range steps {
		if err := s.must(step.from, step.fields); err != nil {
			return err
		}
	}
	if err := writeSeed(seedFile, provider.seed); err != nil {
		return err
	}
	_, _ = fmt.Fprintf(out, "issuer    %s\nprovider  %s, whose seed is in %s\npool      10000 XRP and 25000 USD.%s, at a fee of 0.5%%\n", issuer.address, provider.address, seedFile, issuer.address)
	return nil
}

// writeSeed writes the provider's seed to a new file only its owner can read.
func writeSeed(path, seed string) error {
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600) // #nosec G304 -- the path is the operator's own
	if err != nil {
		return err
	}
	_, err = f.WriteString(seed + "\n")
	return errors.Join(err, f.Close())
}

// rpc makes one request, admin ones included, and returns its result.
func (s *server) rpc(method string, params map[string]any) (map[string]any, error) {
	body, err := json.Marshal(map[string]any{"method": method, "params": []any{params}})
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(s.ctx, http.MethodPost, s.url, bytes.NewReader(body)) // #nosec G704 -- the operator names the server.
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := s.http.Do(req) // #nosec G704 -- the operator names the server.
	if err != nil {
		return nil, fmt.Errorf("%s: %w", method, err)
	}
	defer func() { _ = resp.Body.Close() }()
	var reply struct {
		Result map[string]any `json:"result"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&reply); err != nil {
		return nil, fmt.Errorf("%s: %w", method, err)
	}
	if reply.Result["status"] != "success" {
		return nil, fmt.Errorf("%s: %v", method, reply.Result["error_message"])
	}
	return reply.Result, nil
}

// must has the server sign and submit a transaction, closes the ledger, and fails unless the
// transaction succeeded.
func (s *server) must(from account, fields map[string]any) error {
	fields["Account"] = from.address
	kind := fields["TransactionType"]
	signed, err := s.rpc("sign", map[string]any{"secret": from.seed, "tx_json": fields, "fee_mult_max": 1000})
	if err != nil {
		return fmt.Errorf("%v: %w", kind, err)
	}
	if _, err := s.rpc("submit", map[string]any{"tx_blob": signed["tx_blob"]}); err != nil {
		return fmt.Errorf("%v: %w", kind, err)
	}
	if _, err := s.rpc("ledger_accept", map[string]any{}); err != nil {
		return err
	}
	txJSON, _ := signed["tx_json"].(map[string]any)
	tx, err := s.rpc("tx", map[string]any{"transaction": txJSON["hash"]})
	if err != nil {
		return fmt.Errorf("%v: %w", kind, err)
	}
	meta, _ := tx["meta"].(map[string]any)
	if result := meta["TransactionResult"]; result != "tesSUCCESS" {
		return fmt.Errorf("%v: %v", kind, result)
	}
	return nil
}

// account makes an account with xrp XRP, funded from the genesis account.
func (s *server) account(xrp int) (account, error) {
	made, err := s.rpc("wallet_propose", map[string]any{})
	if err != nil {
		return account{}, err
	}
	address, _ := made["account_id"].(string)
	seed, _ := made["master_seed"].(string)
	a := account{address, seed}
	err = s.must(account{genesis, genesisSeed}, map[string]any{
		"TransactionType": "Payment", "Destination": a.address, "Amount": fmt.Sprint(xrp * 1_000_000),
	})
	return a, err
}
