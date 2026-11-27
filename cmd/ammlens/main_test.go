package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

const (
	issuer = "rvYAfWj5gh67oV6fW32ZzP3Aw4Eubs59B"
	amm    = "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh"
	lp     = "03930D02208264E2E40EC1B0C09E4DB96EE197B1"
	// The standalone ledger's documented genesis seed, which signs for amm here.
	seed = "snoPBrXtMeMyMHUVTgbuqAfg1SUTb"
)

// server is a fake xrpld with one pool, of 10,000 XRP and 25,000 USD, and its LP holders.
func server(t *testing.T) string {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Method string           `json:"method"`
			Params []map[string]any `json:"params"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		var result map[string]any
		switch req.Method {
		case "amm_info":
			if req.Params[0]["asset"].(map[string]any)["currency"] != "XRP" {
				result = map[string]any{"status": "error", "error": "actNotFound", "error_message": "Account not found."}
				break
			}
			result = map[string]any{"status": "success", "amm": map[string]any{
				"account": amm, "amount": "10000000000",
				"amount2":      map[string]any{"currency": "USD", "issuer": issuer, "value": "25000"},
				"lp_token":     map[string]any{"currency": lp, "issuer": amm, "value": "15811388.30084"},
				"trading_fee":  500,
				"vote_slots":   []any{map[string]any{"account": issuer, "trading_fee": 500, "vote_weight": 100000}},
				"auction_slot": map[string]any{"account": issuer, "discounted_fee": 50, "expiration": "2030-01-01T00:00:00+0000"},
			}}
		case "account_lines":
			result = map[string]any{"status": "success", "account": req.Params[0]["account"],
				"lines": []any{map[string]any{"account": amm, "currency": lp, "balance": "1581138.830084"}}}
		case "ledger":
			result = map[string]any{"status": "success", "ledger_index": 5, "ledger": map[string]any{"close_time": 1000}}
		default:
			result = map[string]any{"status": "error", "error": "unknownCmd"}
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"result": result})
	}))
	t.Cleanup(srv.Close)
	return srv.URL
}

func runCLI(t *testing.T, env map[string]string, args ...string) (int, string, string) {
	t.Helper()
	var stdout, stderr bytes.Buffer
	code := run(args, &stdout, &stderr, func(k string) string { return env[k] })
	return code, stdout.String(), stderr.String()
}

func TestEveryCommand(t *testing.T) {
	env := map[string]string{"XRPL_URL": server(t), "XRPL_SEED": seed}
	pool := []string{"XRP", "USD." + issuer}
	cases := []struct {
		args []string
		want []string
	}{
		{[]string{"pool"}, []string{"balances   10000 XRP", "25000 USD." + issuer, "fee        500 (0.5%)", "price      1 XRP = 2.5000000000 USD", "for 500, with 100.000% of the LP tokens", "auction    " + issuer + " pays 50"}},
		{[]string{"swap", "--in", "10:XRP"}, []string{"in         10 XRP", "out        24.850", "impact     0.59"}},
		{[]string{"swap", "--out", "10:USD." + issuer}, []string{"out        10 USD", "in         4.0217"}},
		{[]string{"swap", "--in", "10:XRP", "--account", issuer}, []string{"at 0.05%"}},
		{[]string{"depth", "--sizes", "1:XRP, 100:XRP"}, []string{"1 XRP", "100 XRP"}},
		{[]string{"deposit", "--in", "100:XRP"}, []string{"deposit    99.999999 XRP", "LP tokens  78662.63685509"}},
		{[]string{"withdraw", "--out", "100:XRP"}, []string{"withdraw   100 XRP", "LP tokens  79"}},
		{[]string{"position", "--deposited", "1000:XRP,2500:USD." + issuer, "--tokens", "1581138.830084"}, []string{"worth      2000.000000 XRP", "change     +0.0000%"}},
		{[]string{"vote", "--fee", "100"}, []string{"voter      " + amm + ", with 1581138.830084 LP tokens", "fee        500 now, 300 after this vote"}},
	}
	for _, c := range cases {
		args := append(append([]string{}, c.args[0]), pool...)
		args = append(args, c.args[1:]...)
		code, out, errText := runCLI(t, env, args...)
		if code != 0 {
			t.Fatalf("%v: exit %d: %s", c.args, code, errText)
		}
		for _, w := range c.want {
			if !strings.Contains(out, w) {
				t.Errorf("%v: no %q in\n%s", c.args, w, out)
			}
		}
	}
}

func TestErrorsAreReported(t *testing.T) {
	env := map[string]string{"XRPL_URL": server(t)}
	usd := "USD." + issuer
	cases := []struct {
		args []string
		code int
		want string
	}{
		{[]string{}, 2, "a command and the pool's two assets"},
		{[]string{"pool", "XRP", "EUR"}, 2, "isn't XRP or CURRENCY.ISSUER"},
		{[]string{"pool", "US", usd}, 2, "isn't XRP"},
		{[]string{"nothing", "XRP", usd}, 2, "isn't a command"},
		{[]string{"swap", "XRP", usd}, 2, "one of --in or --out"},
		{[]string{"swap", "XRP", usd, "--in", "1:XRP", "--out", "1:XRP"}, 2, "one of --in or --out"},
		{[]string{"swap", "XRP", usd, "--in", "lots"}, 2, "isn't VALUE:ASSET"},
		{[]string{"swap", "XRP", usd, "--out", "10000:XRP"}, 1, "at least all the pool holds"},
		{[]string{"swap", "XRP", usd, "extra"}, 2, "isn't a flag"},
		{[]string{"swap", "XRP", usd, "--bogus"}, 2, "flag provided but not defined"},
		{[]string{"depth", "XRP", usd}, 2, "needs --sizes"},
		{[]string{"deposit", "XRP", usd}, 2, "deposit needs --in"},
		{[]string{"withdraw", "XRP", usd}, 2, "withdraw needs --out"},
		{[]string{"position", "XRP", usd, "--deposited", "1:XRP"}, 2, "--deposited A,B"},
		{[]string{"vote", "XRP", usd, "--fee", "100"}, 2, "XRPL_SEED"},
		{[]string{"vote", "XRP", usd, "--fee", "1001"}, 2, "at most 1000"},
		{[]string{"pool", usd, "XRP"}, 1, "actNotFound"},
	}
	for _, c := range cases {
		code, _, errText := runCLI(t, env, c.args...)
		if code != c.code || !strings.Contains(errText, c.want) {
			t.Errorf("%v: exit %d, %q", c.args, code, errText)
		}
	}
	if code, _, errText := runCLI(t, map[string]string{"XRPL_URL": "http://127.0.0.1:9"}, "pool", "XRP", usd); code != 1 || !strings.Contains(errText, "amm_info") {
		t.Errorf("an unreachable server: %d %s", code, errText)
	}
}
