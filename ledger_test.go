package ammlens

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// fakeServer answers JSON-RPC methods with canned results. A method missing from the map answers
// with an error.
func fakeServer(t *testing.T, answers map[string]func(params map[string]any) any) *Ledger {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Method string           `json:"method"`
			Params []map[string]any `json:"params"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		answer, ok := answers[req.Method]
		var result any = map[string]any{"status": "error", "error": "unknownCmd", "error_message": "Unknown method."}
		if ok {
			result = answer(req.Params[0])
		}
		if raw, isRaw := result.(string); isRaw {
			_, _ = w.Write([]byte(raw))
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"result": result})
	}))
	t.Cleanup(srv.Close)
	l := Dial(srv.URL)
	l.Poll = time.Millisecond
	l.Wait = 5 * time.Second
	return l
}

func ok(fields map[string]any) func(map[string]any) any {
	return func(map[string]any) any {
		out := map[string]any{"status": "success"}
		for k, v := range fields {
			out[k] = v
		}
		return out
	}
}

func ammInfoAnswer(fee int) func(map[string]any) any {
	return ok(map[string]any{"amm": map[string]any{
		"account": ammAcc, "amount": "10000000000",
		"amount2":     map[string]any{"currency": "USD", "issuer": issuer, "value": "25000"},
		"lp_token":    map[string]any{"currency": lpt.Currency, "issuer": ammAcc, "value": "15811388.30084"},
		"trading_fee": fee,
		"vote_slots":  []any{map[string]any{"account": issuer, "trading_fee": fee, "vote_weight": 100000}},
	}})
}

func TestTheClientReadsPoolsAndHoldings(t *testing.T) {
	pages := 0
	l := fakeServer(t, map[string]func(map[string]any) any{
		"amm_info": ammInfoAnswer(500),
		"account_lines": func(params map[string]any) any {
			pages++
			if params["marker"] == nil {
				return map[string]any{"status": "success", "account": params["account"], "marker": "next",
					"lines": []any{map[string]any{"account": issuer, "currency": "USD", "balance": "5"}}}
			}
			return map[string]any{"status": "success", "account": params["account"],
				"lines": []any{map[string]any{"account": ammAcc, "currency": lpt.Currency, "balance": "1234.5"}}}
		},
	})
	ctx := context.Background()
	p, err := l.Pool(ctx, XRP, usd)
	if err != nil {
		t.Fatal(err)
	}
	holdings, err := l.Holdings(ctx, p)
	if err != nil || pages != 2 || holdings[issuer].Value.String() != "12345e-1" {
		t.Fatalf("got %v after %d pages: %v", holdings, pages, err)
	}
	// The pool asked for in the other order is a different answer, and refused.
	if _, err := l.Pool(ctx, usd, XRP); err == nil {
		t.Fatal("an answer about another pool was accepted")
	}
	if _, err := l.Pool(ctx, Asset{Currency: "US", Issuer: issuer}, XRP); err == nil {
		t.Fatal("a bad currency was sent")
	}
}

func TestTheClientRefusesBadAnswers(t *testing.T) {
	cases := map[string]struct {
		answer func(map[string]any) any
		want   string
	}{
		"an error": {func(map[string]any) any {
			return map[string]any{"status": "error", "error": "actNotFound", "error_message": "Account not found."}
		}, "amm_info: actNotFound: Account not found."},
		"not JSON-RPC": {func(map[string]any) any { return "<html>" }, "isn't JSON-RPC"},
		"too large": {func(map[string]any) any {
			return `{"result":{"status":"success","x":"` + strings.Repeat("a", maxResponse) + `"}}`
		}, "over"},
		"no pool":      {ok(map[string]any{"amm": map[string]any{}}), "no pool"},
		"a bad amount": {ok(map[string]any{"amm": map[string]any{"account": ammAcc, "amount": "-5"}}), "drops"},
		"a bad error":  {func(map[string]any) any { return map[string]any{"status": "error"} }, "unknown error"},
	}
	for name, c := range cases {
		l := fakeServer(t, map[string]func(map[string]any) any{"amm_info": c.answer})
		if _, err := l.Pool(context.Background(), XRP, usd); err == nil || !strings.Contains(err.Error(), c.want) {
			t.Errorf("%s: got %v", name, err)
		}
	}
	// An account the ledger doesn't know holds nothing. Another account's answer is refused, and so
	// is paging for ever.
	p := testPool(t, 1, "1", "1", 0)
	l := fakeServer(t, map[string]func(map[string]any) any{
		"account_lines": func(params map[string]any) any {
			switch params["account"] {
			case issuer:
				return map[string]any{"status": "error", "error": "actNotFound"}
			case ammAcc:
				return map[string]any{"status": "success", "account": issuer}
			default:
				return map[string]any{"status": "success", "account": params["account"], "marker": "again"}
			}
		},
	})
	if lp, err := l.LPTokens(context.Background(), issuer, p); err != nil || lp.Sign() != 0 {
		t.Errorf("an unknown account: %s, %v", lp, err)
	}
	if _, err := l.LPTokens(context.Background(), ammAcc, p); err == nil {
		t.Error("another account's lines were accepted")
	}
	if _, err := l.LPTokens(context.Background(), "rPEPPER7kfTD9w2To4CQk6UCfuHM9c6GDY", p); err == nil || !strings.Contains(err.Error(), "pages") {
		t.Errorf("endless pages: %v", err)
	}
}

// A vote that's sent but never validated is reported as expired once its last ledger passes, and
// one the server refuses outright is reported with the server's reason.
func TestAVoteIsFollowedToTheEnd(t *testing.T) {
	const seed = "snoPBrXtMeMyMHUVTgbuqAfg1SUTb"
	p := testPool(t, 1_000_000_000, "2500", "1000", 0)
	validated := 100
	answers := map[string]func(map[string]any) any{
		"account_info":   ok(map[string]any{"account_data": map[string]any{"Sequence": 7}}),
		"fee":            ok(map[string]any{"drops": map[string]any{"open_ledger_fee": "10"}}),
		"ledger_current": ok(map[string]any{"ledger_current_index": 101}),
		"submit":         ok(map[string]any{"engine_result": "terQUEUED"}),
		"tx":             func(map[string]any) any { return map[string]any{"status": "error", "error": "txnNotFound"} },
		"ledger": func(map[string]any) any {
			validated += 10
			return map[string]any{"status": "success", "ledger_index": validated, "ledger": map[string]any{"close_time": 1}}
		},
	}
	l := fakeServer(t, answers)
	_, err := l.CastVote(context.Background(), seed, p, 100)
	var txErr *TxError
	if !errors.As(err, &txErr) || txErr.Code != "expired" {
		t.Fatalf("got %v", err)
	}
	answers["submit"] = ok(map[string]any{"engine_result": "temBAD_FEE", "engine_result_message": "Invalid fee."})
	if _, err := l.CastVote(context.Background(), seed, p, 100); err == nil || err.Error() != "temBAD_FEE: Invalid fee." {
		t.Fatalf("got %v", err)
	}
	// Validated with a failure.
	answers["submit"] = ok(map[string]any{"engine_result": "tesSUCCESS"})
	answers["tx"] = ok(map[string]any{"validated": true, "meta": map[string]any{"TransactionResult": "tecAMM_INVALID_TOKENS"}})
	if _, err := l.CastVote(context.Background(), seed, p, 100); !errors.As(err, &txErr) || txErr.Code != "tecAMM_INVALID_TOKENS" {
		t.Fatalf("got %v", err)
	}
	// A server asking a fee over the ceiling, or one that isn't a number of drops, gets no vote.
	for fee, want := range map[string]string{"5000000000": "more than the most allowed, 100000", "-1": "isn't a number of drops", "1.5": "isn't a number of drops"} {
		answers["fee"] = ok(map[string]any{"drops": map[string]any{"open_ledger_fee": fee}})
		if _, err := l.CastVote(context.Background(), seed, p, 100); err == nil || !strings.Contains(err.Error(), want) {
			t.Fatalf("a fee of %s: %v", fee, err)
		}
	}
	answers["fee"] = ok(map[string]any{"drops": map[string]any{"open_ledger_fee": "10"}})
	if _, err := l.CastVote(context.Background(), "not a seed", p, 100); err == nil {
		t.Fatal("a bad seed was accepted")
	}
	if _, err := l.CastVote(context.Background(), seed, p, 1001); err == nil {
		t.Fatal("a fee over 1% was sent")
	}
	if a, err := Account(seed); err != nil || a != genesisAddress {
		t.Fatalf("got %s, %v", a, err)
	}
}

// genesisAddress is the account the standalone ledger's documented genesis seed signs for.
const genesisAddress = "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh"
