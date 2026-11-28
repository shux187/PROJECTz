package ammlens

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/Peersyst/xrpl-go/xrpl/wallet"
)

// This file reads pools and LP holdings from a server over JSON-RPC, and casts a fee vote, signed
// on this machine.

const (
	// maxResponse bounds what's read from a server, so a hostile one can't exhaust memory.
	maxResponse = 8 << 20
	// maxPages bounds how many pages of trust lines are read, so a server can't page for ever.
	maxPages = 100
	// lastLedgerOffset is how many ledgers a vote may wait to be included.
	lastLedgerOffset = 20
)

// Ledger is an XRP Ledger server, over JSON-RPC.
type Ledger struct {
	url  string
	http *http.Client
	// Standalone closes a ledger after each submission, for a server run with --standalone.
	Standalone bool
	// Poll is how often to look for a vote's result, and Wait how long to keep looking.
	Poll time.Duration
	Wait time.Duration
	// MaxFee is the most a vote pays as its transaction fee, in drops. The server suggests the
	// fee, so this stops a hostile one making a vote cost more than it should.
	MaxFee int64
}

// DefaultMaxFee is the most a vote pays as its fee unless the caller says otherwise: 0.1 XRP, ten
// thousand times the ledger's base fee of 10 drops.
const DefaultMaxFee = 100_000

// Dial makes a client for the server at url.
func Dial(url string) *Ledger {
	return &Ledger{url: url, http: &http.Client{Timeout: 30 * time.Second}, Poll: time.Second, Wait: 2 * time.Minute, MaxFee: DefaultMaxFee}
}

// RPCError is an error the server answered with.
type RPCError struct {
	Method  string
	Code    string
	Message string
}

func (e *RPCError) Error() string {
	if e.Message != "" {
		return fmt.Sprintf("%s: %s: %s", e.Method, e.Code, e.Message)
	}
	return fmt.Sprintf("%s: %s", e.Method, e.Code)
}

// call makes one request, and decodes its result into out.
func (l *Ledger) call(ctx context.Context, method string, params map[string]any, out any) error {
	body, err := json.Marshal(map[string]any{"method": method, "params": []any{params}})
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, l.url, bytes.NewReader(body)) // #nosec G704 -- the operator names the server.
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := l.http.Do(req) // #nosec G704 -- the operator names the server.
	if err != nil {
		return fmt.Errorf("%s: %w", method, err)
	}
	defer func() { _ = resp.Body.Close() }()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, maxResponse+1))
	if err != nil {
		return fmt.Errorf("%s: %w", method, err)
	}
	if len(raw) > maxResponse {
		return fmt.Errorf("%s: the response is over %d bytes", method, maxResponse)
	}
	var reply struct {
		Result json.RawMessage `json:"result"`
	}
	if err := json.Unmarshal(raw, &reply); err != nil || reply.Result == nil {
		return fmt.Errorf("%s: the server's answer isn't JSON-RPC (HTTP %d)", method, resp.StatusCode)
	}
	var status struct {
		Status  string `json:"status"`
		Error   string `json:"error"`
		Message string `json:"error_message"`
	}
	if err := json.Unmarshal(reply.Result, &status); err != nil {
		return fmt.Errorf("%s: %w", method, err)
	}
	if status.Status != "success" {
		code := status.Error
		if code == "" {
			code = "unknown error"
		}
		return &RPCError{Method: method, Code: code, Message: status.Message}
	}
	if out == nil {
		return nil
	}
	if r, ok := out.(*json.RawMessage); ok {
		*r = reply.Result
		return nil
	}
	if err := json.Unmarshal(reply.Result, out); err != nil {
		return fmt.Errorf("%s: %w", method, err)
	}
	return nil
}

// Pool reads the pool of asset and asset2 in the latest validated ledger, with its balances in
// that order.
func (l *Ledger) Pool(ctx context.Context, asset, asset2 Asset) (*Pool, error) {
	if err := errors.Join(asset.check(), asset2.check()); err != nil {
		return nil, err
	}
	var raw json.RawMessage
	err := l.call(ctx, "amm_info", map[string]any{"asset": asset.issue(), "asset2": asset2.issue(), "ledger_index": "validated"}, &raw)
	if err != nil {
		return nil, err
	}
	p, err := ParsePool(raw)
	if err != nil {
		return p, err
	}
	if p.Asset.Asset != asset || p.Asset2.Asset != asset2 {
		return nil, errors.New("amm_info: the server answered about another pool")
	}
	return p, nil
}

// LPTokens is how many of the pool's LP tokens account holds in the latest validated ledger.
func (l *Ledger) LPTokens(ctx context.Context, account string, p *Pool) (Amount, error) {
	var marker any
	for page := 0; page < maxPages; page++ {
		params := map[string]any{"account": account, "peer": p.Account, "ledger_index": "validated", "limit": 400}
		if marker != nil {
			params["marker"] = marker
		}
		var res struct {
			Account string `json:"account"`
			Lines   []struct {
				Account  string `json:"account"`
				Currency string `json:"currency"`
				Balance  string `json:"balance"`
			} `json:"lines"`
			Marker any `json:"marker"`
		}
		if err := l.call(ctx, "account_lines", params, &res); err != nil {
			var rpc *RPCError
			if errors.As(err, &rpc) && rpc.Code == "actNotFound" {
				return Token(p.LPTokens.Asset, Zero)
			}
			return Amount{}, err
		}
		if res.Account != account {
			return Amount{}, errors.New("account_lines: the server answered about another account")
		}
		for _, line := range res.Lines {
			if line.Account == p.Account && line.Currency == p.LPTokens.Asset.Currency {
				v, err := parseValue(line.Balance)
				if err != nil {
					return Amount{}, fmt.Errorf("account_lines: %w", err)
				}
				return Token(p.LPTokens.Asset, v)
			}
		}
		if res.Marker == nil {
			return Token(p.LPTokens.Asset, Zero)
		}
		marker = res.Marker
	}
	return Amount{}, fmt.Errorf("account_lines: more than %d pages", maxPages)
}

// Holdings reads the LP tokens each account in the pool's vote slots holds, for PredictVote.
func (l *Ledger) Holdings(ctx context.Context, p *Pool) (map[string]Amount, error) {
	out := map[string]Amount{}
	for _, v := range p.Votes {
		lp, err := l.LPTokens(ctx, v.Account, p)
		if err != nil {
			return nil, err
		}
		out[v.Account] = lp
	}
	return out, nil
}

// Validated is the latest validated ledger's index and close time, in seconds since 2000.
func (l *Ledger) Validated(ctx context.Context) (uint32, uint32, error) {
	var res struct {
		Index  uint32 `json:"ledger_index"`
		Ledger struct {
			CloseTime uint32 `json:"close_time"`
		} `json:"ledger"`
	}
	if err := l.call(ctx, "ledger", map[string]any{"ledger_index": "validated"}, &res); err != nil {
		return 0, 0, err
	}
	if res.Index == 0 {
		return 0, 0, errors.New("ledger: no ledger index")
	}
	return res.Index, res.Ledger.CloseTime, nil
}

// Accept closes the current ledger on a standalone server.
func (l *Ledger) Accept(ctx context.Context) error {
	return l.call(ctx, "ledger_accept", map[string]any{}, nil)
}

// Account is the address a seed signs for.
func Account(seed string) (string, error) {
	w, err := wallet.FromSeed(strings.TrimSpace(seed), "")
	if err != nil {
		return "", errors.New("that isn't a valid seed")
	}
	return w.ClassicAddress.String(), nil
}

// TxError is a transaction the ledger refused, or included with a failure.
type TxError struct {
	Code    string
	Message string
}

func (e *TxError) Error() string {
	if e.Message != "" {
		return e.Code + ": " + e.Message
	}
	return e.Code
}

// CastVote signs an AMMVote for fee with seed, on this machine, sends it, and follows it until
// it's in a validated ledger. It returns the transaction's hash, or an error unless it succeeded.
// The seed is never sent anywhere.
func (l *Ledger) CastVote(ctx context.Context, seed string, p *Pool, fee uint16) (string, error) {
	if fee > maxTradingFee {
		return "", fmt.Errorf("a fee of %d is over the most, %d", fee, maxTradingFee)
	}
	w, err := wallet.FromSeed(strings.TrimSpace(seed), "")
	if err != nil {
		return "", errors.New("that isn't a valid seed")
	}
	tx := map[string]any{
		"TransactionType": "AMMVote",
		"Account":         w.ClassicAddress.String(),
		"Asset":           p.Asset.Asset.issue(),
		"Asset2":          p.Asset2.Asset.issue(),
		"TradingFee":      fee,
	}
	return l.submit(ctx, &w, tx)
}

// submit fills in a transaction's sequence, fee and last ledger, signs it with w, sends it, and
// follows it to a validated ledger.
func (l *Ledger) submit(ctx context.Context, w *wallet.Wallet, tx map[string]any) (string, error) {
	var info struct {
		Data struct {
			Sequence uint32 `json:"Sequence"`
		} `json:"account_data"`
	}
	if err := l.call(ctx, "account_info", map[string]any{"account": tx["Account"], "ledger_index": "current"}, &info); err != nil {
		return "", err
	}
	var fees struct {
		Drops struct {
			Open string `json:"open_ledger_fee"`
		} `json:"drops"`
	}
	if err := l.call(ctx, "fee", map[string]any{}, &fees); err != nil {
		return "", err
	}
	var current struct {
		Index uint32 `json:"ledger_current_index"`
	}
	if err := l.call(ctx, "ledger_current", map[string]any{}, &current); err != nil {
		return "", err
	}
	if fees.Drops.Open == "" || current.Index == 0 {
		return "", errors.New("the server gave no fee or ledger index")
	}
	fee, err := strconv.ParseInt(fees.Drops.Open, 10, 64)
	if err != nil || fee <= 0 || strconv.FormatInt(fee, 10) != fees.Drops.Open {
		return "", fmt.Errorf("fee: %.40q isn't a number of drops", fees.Drops.Open)
	}
	if fee > l.MaxFee {
		return "", fmt.Errorf("the server asks a fee of %d drops, more than the most allowed, %d", fee, l.MaxFee)
	}
	last := current.Index + lastLedgerOffset
	tx["Sequence"] = info.Data.Sequence
	tx["Fee"] = fees.Drops.Open
	tx["LastLedgerSequence"] = last
	blob, hash, err := w.Sign(tx)
	if err != nil {
		return "", fmt.Errorf("signing: %w", err)
	}
	var sub struct {
		Result  string `json:"engine_result"`
		Message string `json:"engine_result_message"`
	}
	if err := l.call(ctx, "submit", map[string]any{"tx_blob": blob}, &sub); err != nil {
		return hash, err
	}
	// tes and ter results may still succeed, and tec ones are included with a failure. The rest
	// mean it won't be in any ledger.
	if !strings.HasPrefix(sub.Result, "tes") && !strings.HasPrefix(sub.Result, "ter") && !strings.HasPrefix(sub.Result, "tec") {
		return hash, &TxError{Code: sub.Result, Message: sub.Message}
	}
	code, err := l.follow(ctx, hash, last)
	if err != nil {
		return hash, err
	}
	if code != "tesSUCCESS" {
		return hash, &TxError{Code: code}
	}
	return hash, nil
}

// follow looks for a transaction until it's validated, or until its last ledger has passed.
func (l *Ledger) follow(ctx context.Context, hash string, last uint32) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, l.Wait)
	defer cancel()
	for {
		if l.Standalone {
			if err := l.Accept(ctx); err != nil {
				return "", err
			}
		}
		code, found, err := l.result(ctx, hash)
		if err != nil || found {
			return code, err
		}
		index, _, err := l.Validated(ctx)
		if err != nil {
			return "", err
		}
		if index > last {
			// It may have been validated in its last ledger, just after the look above.
			if code, found, err := l.result(ctx, hash); err != nil || found {
				return code, err
			}
			return "", &TxError{Code: "expired", Message: "its last ledger passed without it"}
		}
		select {
		case <-ctx.Done():
			return "", fmt.Errorf("transaction %s: %w", hash, ctx.Err())
		case <-time.After(l.Poll):
		}
	}
}

// result is a transaction's result, if it's in a validated ledger.
func (l *Ledger) result(ctx context.Context, hash string) (string, bool, error) {
	var tx struct {
		Validated bool `json:"validated"`
		Meta      struct {
			Result string `json:"TransactionResult"`
		} `json:"meta"`
	}
	err := l.call(ctx, "tx", map[string]any{"transaction": hash}, &tx)
	var rpc *RPCError
	switch {
	case errors.As(err, &rpc) && rpc.Code == "txnNotFound":
		return "", false, nil
	case err != nil:
		return "", false, err
	case !tx.Validated:
		return "", false, nil
	}
	return tx.Meta.Result, true, nil
}
