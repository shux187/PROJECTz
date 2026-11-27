//go:build integration

package ammlens

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"testing"
	"time"

	"github.com/Peersyst/xrpl-go/pkg/crypto"
	"github.com/Peersyst/xrpl-go/xrpl/wallet"
)

// These tests trade with, deposit to, withdraw from and vote on a real AMM, on xrpld in standalone
// mode with Mainnet's amendments, and check that every quote is what the ledger did, to the drop:
//
//	docker run -d --rm -p 127.0.0.1:5005:5005 -v "$PWD/testdata/xrpld-standalone.cfg:/etc/xrpld/standalone.cfg:ro" \
//	  rippleci/xrpld:3.4.1 --standalone --start --conf /etc/xrpld/standalone.cfg
//	XRPLD_URL=http://127.0.0.1:5005 go test -p 1 -tags integration ./...
//
// The server makes the test accounts and signs their setup for them, with its admin-only
// wallet_propose and sign. That's only safe on a test server. Votes are signed here, with CastVote.

// The genesis account of a standalone ledger, with the seed the XRP Ledger's documentation gives
// for it. It exists only on standalone servers, never on Mainnet, Testnet or Devnet.
const (
	genesis     = "rHb9CJAWyB4rj91VRWn96DkukG4bwdtyTh"
	genesisSeed = "snoPBrXtMeMyMHUVTgbuqAfg1SUTb"
)

const (
	asfDefaultRipple = 8
	tfPartialPayment = 0x00020000
	tfSingleAsset    = 0x00080000
)

type account struct{ address, seed string }

type server struct {
	t   *testing.T
	ctx context.Context
	*Ledger
}

func dial(t *testing.T) *server {
	t.Helper()
	url := os.Getenv("XRPLD_URL")
	if url == "" {
		t.Skip("set XRPLD_URL to a standalone xrpld's JSON-RPC URL")
	}
	l := Dial(url)
	l.Standalone = true
	l.Poll = 10 * time.Millisecond
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	t.Cleanup(cancel)
	s := &server{t, ctx, l}
	if err := l.Accept(ctx); err != nil {
		t.Fatalf("this needs xrpld in standalone mode: %v", err)
	}
	return s
}

// must has the server sign tx for from, submits it, closes the ledger, and returns its metadata. It
// fails the test unless the transaction succeeded.
func (s *server) must(from account, tx map[string]any) map[string]any {
	s.t.Helper()
	meta, err := s.send(from, tx)
	if err != nil {
		s.t.Fatalf("%v: %v", tx["TransactionType"], err)
	}
	return meta
}

func (s *server) send(from account, tx map[string]any) (map[string]any, error) {
	tx["Account"] = from.address
	var signed struct {
		Blob   string         `json:"tx_blob"`
		TxJSON map[string]any `json:"tx_json"`
	}
	if err := s.call(s.ctx, "sign", map[string]any{"secret": from.seed, "tx_json": tx, "fee_mult_max": 1000}, &signed); err != nil {
		return nil, err
	}
	var sub struct {
		Result  string `json:"engine_result"`
		Message string `json:"engine_result_message"`
	}
	if err := s.call(s.ctx, "submit", map[string]any{"tx_blob": signed.Blob}, &sub); err != nil {
		return nil, err
	}
	if err := s.Accept(s.ctx); err != nil {
		return nil, err
	}
	var res struct {
		Meta map[string]any `json:"meta"`
	}
	hash, _ := signed.TxJSON["hash"].(string)
	if err := s.call(s.ctx, "tx", map[string]any{"transaction": hash}, &res); err != nil {
		return nil, fmt.Errorf("%s: %w", sub.Result, err)
	}
	code, ok := res.Meta["TransactionResult"].(string)
	if !ok {
		return nil, &TxError{Code: sub.Result, Message: sub.Message}
	}
	if code != "tesSUCCESS" {
		return res.Meta, &TxError{Code: code}
	}
	return res.Meta, nil
}

// fund makes an account with xrp XRP from the genesis account. keyType is secp256k1 or ed25519.
func (s *server) fund(xrp int64, keyType string) account {
	s.t.Helper()
	var made struct {
		Account string `json:"account_id"`
		Seed    string `json:"master_seed"`
	}
	if err := s.call(s.ctx, "wallet_propose", map[string]any{"key_type": keyType}, &made); err != nil {
		s.t.Fatal(err)
	}
	a := account{made.Account, made.Seed}
	s.must(account{genesis, genesisSeed}, map[string]any{
		"TransactionType": "Payment", "Destination": a.address, "Amount": fmt.Sprint(xrp * 1_000_000),
	})
	return a
}

// market makes an issuer of USD, holders of it, and an AMM of XRP and USD with a fee of fee.
type market struct {
	*server
	usd     Asset
	lp, lp2 account
	trader  account
}

func newMarket(t *testing.T, fee uint16, xrpDrops int64, usdValue string) *market {
	s := dial(t)
	issuer := s.fund(1000, "secp256k1")
	m := &market{server: s, usd: Asset{Currency: "USD", Issuer: issuer.address}}
	m.lp, m.lp2, m.trader = s.fund(100_000, "secp256k1"), s.fund(100_000, "secp256k1"), s.fund(100_000, "secp256k1")
	s.must(issuer, map[string]any{"TransactionType": "AccountSet", "SetFlag": asfDefaultRipple})
	for _, holder := range []account{m.lp, m.lp2, m.trader} {
		s.must(holder, map[string]any{"TransactionType": "TrustSet", "LimitAmount": m.usdJSON("1000000000000")})
		s.must(issuer, map[string]any{"TransactionType": "Payment", "Destination": holder.address, "Amount": m.usdJSON("1000000000")})
	}
	// AMMCreate costs an owner reserve as its fee.
	s.must(m.lp, map[string]any{
		"TransactionType": "AMMCreate", "Amount": fmt.Sprint(xrpDrops), "Amount2": m.usdJSON(usdValue),
		"TradingFee": fee, "Fee": "5000000",
	})
	return m
}

func (m *market) usdJSON(value string) map[string]any {
	return map[string]any{"currency": "USD", "issuer": m.usd.Issuer, "value": value}
}

func (m *market) pool() *Pool {
	m.t.Helper()
	p, err := m.Pool(m.ctx, XRP, m.usd)
	if err != nil {
		m.t.Fatal(err)
	}
	return p
}

func (m *market) amount(text string) Amount {
	m.t.Helper()
	if text[len(text)-4:] == ":USD" {
		text += "." + m.usd.Issuer
	}
	a, err := ParseAmount(text)
	if err != nil {
		m.t.Fatal(err)
	}
	return a
}

// balanceOf is the pool's balance of a.
func balanceOf(p *Pool, a Asset) Amount {
	if p.Asset.Asset == a {
		return p.Asset
	}
	return p.Asset2
}

// moved checks that the pool's balance of an asset moved by delta, as the ledger adds amounts to a
// balance: exactly for XRP, and to the balance's 16 digits for a token.
func moved(t *testing.T, before, after, delta Amount) bool {
	t.Helper()
	want, err := before.plus(delta, ToNearest)
	if err != nil {
		t.Fatal(err)
	}
	return same(after, want)
}

func same(a, b Amount) bool { return a.Asset == b.Asset && a.Cmp(b) == 0 }

func TestSwapsInMatchXrpldToTheDrop(t *testing.T) {
	m := newMarket(t, 500, 10_000_000_000, "25000")
	ins := []string{
		"0.000001:XRP", "0.001:XRP", "1:XRP", "7.777777:XRP", "123.456789:XRP", "2500:XRP",
		"0.01:USD", "0.5:USD", "3.14159:USD", "777.7777777777:USD", "4321.123456789012:USD",
	}
	for _, text := range ins {
		in := m.amount(text)
		before := m.pool()
		q, err := SwapIn(before, in, before.TradingFee)
		if err != nil {
			t.Fatalf("%s: %v", text, err)
		}
		// A partial payment to itself, of up to twice the quote, with in as the most it may spend.
		twice, err := q.Out.plus(q.Out, ToNearest)
		if err != nil {
			t.Fatal(err)
		}
		meta := m.must(m.trader, map[string]any{
			"TransactionType": "Payment", "Destination": m.trader.address,
			"Amount": json.RawMessage(mustJSON(t, twice)), "SendMax": json.RawMessage(mustJSON(t, in)),
			"Flags": tfPartialPayment,
		})
		after := m.pool()
		if !moved(t, balanceOf(before, in.Asset), balanceOf(after, in.Asset), q.In) ||
			!moved(t, balanceOf(before, q.Out.Asset), balanceOf(after, q.Out.Asset), q.Out.neg()) {
			t.Errorf("%s: quoted %s for %s; the pool went from %s and %s to %s and %s", text, q.Out, q.In,
				balanceOf(before, in.Asset), balanceOf(before, q.Out.Asset), balanceOf(after, in.Asset), balanceOf(after, q.Out.Asset))
		}
		if d := delivered(t, meta); !same(d, q.Out) {
			t.Errorf("%s: delivered %s, quoted %s", text, d, q.Out)
		}
	}
}

// A swap SwapIn calls too small to deliver anything delivers nothing on the ledger either.
func TestASwapTooSmallToDeliverIsTooSmallOnTheLedger(t *testing.T) {
	m := newMarket(t, 500, 10_000_000_000, "25000")
	in := m.amount("0.000001:USD")
	p := m.pool()
	if _, err := SwapIn(p, in, p.TradingFee); !errors.Is(err, ErrTooSmall) {
		t.Fatalf("got %v", err)
	}
	_, err := m.send(m.trader, map[string]any{
		"TransactionType": "Payment", "Destination": m.trader.address, "Amount": "1",
		"SendMax": json.RawMessage(mustJSON(t, in)), "Flags": tfPartialPayment,
	})
	var txErr *TxError
	if !errors.As(err, &txErr) || txErr.Code != "tecPATH_DRY" {
		t.Fatalf("got %v", err)
	}
	if after := m.pool(); !same(after.Asset, p.Asset) || !same(after.Asset2, p.Asset2) {
		t.Fatal("the pool changed")
	}
}

func TestSwapsOutMatchXrpldToTheDrop(t *testing.T) {
	m := newMarket(t, 250, 20_000_000_000, "13579.24680")
	outs := []string{
		"0.000001:XRP", "0.5:XRP", "33.333333:XRP", "1234.567891:XRP",
		"0.000001:USD", "0.25:USD", "17.5:USD", "999.9999999999:USD",
	}
	for _, text := range outs {
		out := m.amount(text)
		before := m.pool()
		q, err := SwapOut(before, out, before.TradingFee)
		if err != nil {
			t.Fatalf("%s: %v", text, err)
		}
		// Exactly out, spending no more than twice the quote.
		limit, err := q.In.plus(q.In, ToNearest)
		if err != nil {
			t.Fatal(err)
		}
		meta := m.must(m.trader, map[string]any{
			"TransactionType": "Payment", "Destination": m.trader.address,
			"Amount": json.RawMessage(mustJSON(t, out)), "SendMax": json.RawMessage(mustJSON(t, limit)),
		})
		after := m.pool()
		if !moved(t, balanceOf(before, q.In.Asset), balanceOf(after, q.In.Asset), q.In) ||
			!moved(t, balanceOf(before, out.Asset), balanceOf(after, out.Asset), out.neg()) {
			t.Errorf("%s: quoted %s for %s; the pool went from %s and %s to %s and %s", text, q.In, q.Out,
				balanceOf(before, q.In.Asset), balanceOf(before, out.Asset), balanceOf(after, q.In.Asset), balanceOf(after, out.Asset))
		}
		if d := delivered(t, meta); !same(d, out) {
			t.Errorf("%s: delivered %s", text, d)
		}
	}
}

func TestSingleAssetDepositsMatchXrpld(t *testing.T) {
	m := newMarket(t, 600, 5_000_000_000, "12345.6789")
	for _, text := range []string{"0.000123:XRP", "1:XRP", "250.000001:XRP", "1:USD", "0.000000123456:USD", "999.123456789:USD"} {
		in := m.amount(text)
		before := m.pool()
		q, err := DepositSingle(before, in, before.TradingFee)
		if err != nil {
			t.Fatalf("%s: %v", text, err)
		}
		held, err := m.LPTokens(m.ctx, m.lp2.address, before)
		if err != nil {
			t.Fatal(err)
		}
		m.must(m.lp2, map[string]any{
			"TransactionType": "AMMDeposit", "Asset": XRP.issue(), "Asset2": m.usd.issue(),
			"Amount": json.RawMessage(mustJSON(t, in)), "Flags": tfSingleAsset,
		})
		after := m.pool()
		now, err := m.LPTokens(m.ctx, m.lp2.address, after)
		if err != nil {
			t.Fatal(err)
		}
		if !moved(t, balanceOf(before, in.Asset), balanceOf(after, in.Asset), q.Amount) ||
			!moved(t, before.LPTokens, after.LPTokens, q.Tokens) || !moved(t, held, now, q.Tokens) {
			t.Errorf("%s: quoted %s for %s; the pool went from %s and %s to %s and %s, and the depositor from %s to %s", text, q.Tokens, q.Amount,
				balanceOf(before, in.Asset), before.LPTokens, balanceOf(after, in.Asset), after.LPTokens, held, now)
		}
	}
}

func TestSingleAssetWithdrawalsMatchXrpld(t *testing.T) {
	m := newMarket(t, 333, 8_000_000_000, "31415.9265")
	m.must(m.lp2, map[string]any{
		"TransactionType": "AMMDeposit", "Asset": XRP.issue(), "Asset2": m.usd.issue(),
		"Amount": "500000000", "Amount2": m.usdJSON("2000"), "Flags": 0x00100000, // tfTwoAsset
	})
	for _, text := range []string{"0.000777:XRP", "3:XRP", "123.456789:XRP", "0.5:USD", "0.000000987654321:USD", "250.25:USD"} {
		out := m.amount(text)
		before := m.pool()
		q, err := WithdrawSingle(before, out, before.TradingFee)
		if err != nil {
			t.Fatalf("%s: %v", text, err)
		}
		m.must(m.lp2, map[string]any{
			"TransactionType": "AMMWithdraw", "Asset": XRP.issue(), "Asset2": m.usd.issue(),
			"Amount": json.RawMessage(mustJSON(t, out)), "Flags": tfSingleAsset,
		})
		after := m.pool()
		if !moved(t, balanceOf(before, out.Asset), balanceOf(after, out.Asset), q.Amount.neg()) ||
			!moved(t, before.LPTokens, after.LPTokens, q.Tokens.neg()) {
			t.Errorf("%s: quoted %s for %s; the pool went from %s and %s to %s and %s", text, q.Amount, q.Tokens,
				balanceOf(before, out.Asset), before.LPTokens, balanceOf(after, out.Asset), after.LPTokens)
		}
	}
}

// provider funds an account, with an Ed25519 or a secp256k1 key made here, and deposits xrpDrops
// of XRP into the pool for LP tokens.
func (m *market) provider(ed25519 bool, xrpDrops int64) account {
	m.t.Helper()
	w, err := wallet.New(crypto.SECP256K1())
	if ed25519 {
		w, err = wallet.New(crypto.ED25519())
	}
	if err != nil {
		m.t.Fatal(err)
	}
	a := account{w.ClassicAddress.String(), w.Seed}
	m.must(account{genesis, genesisSeed}, map[string]any{
		"TransactionType": "Payment", "Destination": a.address, "Amount": "100000000000",
	})
	m.must(a, map[string]any{
		"TransactionType": "AMMDeposit", "Asset": XRP.issue(), "Asset2": m.usd.issue(),
		"Amount": fmt.Sprint(xrpDrops), "Flags": tfSingleAsset,
	})
	return a
}

// vote predicts the fee who's vote leads to, casts it, signed here, and checks the ledger agrees.
func (m *market) vote(who account, fee uint16) {
	m.t.Helper()
	p := m.pool()
	holdings, err := m.Holdings(m.ctx, p)
	if err != nil {
		m.t.Fatal(err)
	}
	tokens, err := m.LPTokens(m.ctx, who.address, p)
	if err != nil {
		m.t.Fatal(err)
	}
	want, err := PredictVote(p, holdings, who.address, tokens, fee)
	if err != nil {
		m.t.Fatal(err)
	}
	if _, err := m.CastVote(m.ctx, who.seed, p, fee); err != nil {
		m.t.Fatalf("%s voting %d: %v", who.address, fee, err)
	}
	if got := m.pool().TradingFee; got != want {
		m.t.Errorf("%s voted %d: the fee is %d, predicted %d", who.address, fee, got, want)
	}
}

func TestAVotesPredictedFeeIsTheFeeXrpldSets(t *testing.T) {
	m := newMarket(t, 100, 3_000_000_000, "9000")
	ed := m.provider(true, 123_456_789)
	sec := m.provider(false, 7_654_321)
	m.must(m.lp2, map[string]any{
		"TransactionType": "AMMDeposit", "Asset": XRP.issue(), "Asset2": m.usd.issue(),
		"Amount": "200000000", "Amount2": m.usdJSON("600"), "Flags": 0x00100000, // tfTwoAsset
	})
	for _, v := range []struct {
		who account
		fee uint16
	}{{m.lp, 900}, {m.lp2, 50}, {ed, 1000}, {sec, 0}, {m.lp2, 500}, {m.lp, 1}, {ed, 333}} {
		m.vote(v.who, v.fee)
	}
	// Someone with no LP tokens can't vote.
	p := m.pool()
	if _, err := PredictVote(p, nil, m.trader.address, Amount{Asset: p.LPTokens.Asset}, 10); !errors.Is(err, ErrNoTokens) {
		t.Fatalf("got %v", err)
	}
}

// With all eight slots taken, a vote from a bigger holder takes the smallest one's place, and one
// from a smaller holder changes nothing.
func TestAFullSetOfVotesKeepsTheLargestHolders(t *testing.T) {
	m := newMarket(t, 0, 1_000_000_000, "1000")
	for i := range 8 {
		m.vote(m.provider(false, int64(10_000_000*(i+1))), uint16(100*(i+1)))
	}
	if got := len(m.pool().Votes); got != 8 {
		t.Fatalf("%d votes", got)
	}
	m.vote(m.provider(true, 1_000_000), 1000) // too small to count
	m.vote(m.provider(false, 500_000_000), 7) // replaces the smallest
	if got := len(m.pool().Votes); got != 8 {
		t.Fatalf("%d votes", got)
	}
}

// xrpl-go signs with every key, as some libraries can't: a vote from each of many new accounts,
// with keys of both types, is accepted.
func TestVotesAreSignedWithAnyKey(t *testing.T) {
	m := newMarket(t, 50, 500_000_000, "500")
	for i := range 48 {
		m.vote(m.provider(i%4 == 3, 1_000_000), uint16(i*20))
	}
}

func delivered(t *testing.T, meta map[string]any) Amount {
	t.Helper()
	raw, err := json.Marshal(meta["delivered_amount"])
	if err != nil {
		t.Fatal(err)
	}
	var a Amount
	if err := json.Unmarshal(raw, &a); err != nil {
		t.Fatalf("delivered_amount %s: %v", raw, err)
	}
	return a
}

func mustJSON(t *testing.T, a Amount) []byte {
	t.Helper()
	raw, err := json.Marshal(a)
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

func TestAPoolThatIsntThereIsRefused(t *testing.T) {
	s := dial(t)
	_, err := s.Pool(s.ctx, XRP, Asset{Currency: "EUR", Issuer: genesis})
	var rpc *RPCError
	if !errors.As(err, &rpc) || rpc.Code != "actNotFound" {
		t.Fatalf("got %v", err)
	}
}
