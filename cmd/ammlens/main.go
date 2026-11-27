// Command ammlens quotes trades with, and liquidity in, an XRP Ledger AMM pool exactly as the
// ledger works them out, and predicts and casts the pool's fee votes.
//
//	ammlens [--url URL] COMMAND ASSET ASSET2 [flags]
//
// ASSET and ASSET2 name the pool: XRP, or a token as CURRENCY.ISSUER. Amounts are VALUE:ASSET,
// with XRP in XRP, such as 10:XRP or 2.5:USD.rIssuer.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"math"
	"math/big"
	"os"
	"strings"
	"time"

	"github.com/shux187/ammlens"
)

const usage = `usage: ammlens [--url URL] COMMAND ASSET ASSET2 [flags]

Commands:
  pool                         the pool's balances, LP tokens, fee, price and votes
  swap --in AMOUNT             what swapping exactly AMOUNT in delivers
  swap --out AMOUNT            what swapping for exactly AMOUNT costs
  depth --sizes A,B,...        swaps of each size in, to show how the price moves
  deposit --in AMOUNT          the LP tokens a deposit of one asset gets
  withdraw --out AMOUNT        the LP tokens a withdrawal of one asset gives back
  position --deposited A,B --tokens N
                               a position compared with having kept the assets
  vote --fee N [--send]        the fee a vote for N leads to, and with --send, casts it

swap, depth, deposit and withdraw take --account ADDRESS, to quote at its fee. vote reads the
voter's seed from XRPL_SEED, and only --send signs and sends anything. The URL is XRPL_URL's,
or http://127.0.0.1:5005.
`

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr, os.Getenv))
}

type usageError string

func (e usageError) Error() string { return string(e) }

type command struct {
	ledger  *ammlens.Ledger
	pool    *ammlens.Pool
	out     io.Writer
	getenv  func(string) string
	ctx     context.Context
	account string
}

func run(args []string, stdout, stderr io.Writer, getenv func(string) string) int {
	err := dispatch(args, stdout, getenv)
	var u usageError
	switch {
	case err == nil:
		return 0
	case errors.As(err, &u):
		_, _ = fmt.Fprintf(stderr, "ammlens: %v\n\n%s", err, usage)
		return 2
	default:
		_, _ = fmt.Fprintf(stderr, "ammlens: %v\n", err)
		return 1
	}
}

func dispatch(args []string, stdout io.Writer, getenv func(string) string) error {
	url := getenv("XRPL_URL")
	if url == "" {
		url = "http://127.0.0.1:5005"
	}
	global := flag.NewFlagSet("ammlens", flag.ContinueOnError)
	global.SetOutput(io.Discard)
	global.StringVar(&url, "url", url, "the server's JSON-RPC URL")
	standalone := global.Bool("standalone", false, "close a ledger after sending, for a standalone server")
	if err := global.Parse(args); err != nil {
		return usageError(err.Error())
	}
	rest := global.Args()
	if len(rest) < 3 {
		return usageError("a command and the pool's two assets are needed")
	}
	name, assets := rest[0], rest[1:3]
	asset, err := ammlens.ParseAsset(assets[0])
	if err != nil {
		return usageError(err.Error())
	}
	asset2, err := ammlens.ParseAsset(assets[1])
	if err != nil {
		return usageError(err.Error())
	}
	fs := flag.NewFlagSet(name, flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	in := fs.String("in", "", "the amount to put in")
	out := fs.String("out", "", "the amount to take out")
	sizes := fs.String("sizes", "", "the sizes to quote, separated by commas")
	deposited := fs.String("deposited", "", "what the position put in, of each asset")
	tokens := fs.String("tokens", "", "the position's LP tokens")
	fee := fs.Uint("fee", 0, "the fee to vote for, in units of 1/100,000")
	send := fs.Bool("send", false, "sign and send the vote")
	account := fs.String("account", "", "the account whose fee to quote at")
	if err := fs.Parse(rest[3:]); err != nil {
		return usageError(err.Error())
	}
	if fs.NArg() > 0 {
		return usageError(fmt.Sprintf("%q isn't a flag", fs.Arg(0)))
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	l := ammlens.Dial(url)
	l.Standalone = *standalone
	p, err := l.Pool(ctx, asset, asset2)
	if err != nil {
		return err
	}
	c := &command{ledger: l, pool: p, out: stdout, getenv: getenv, ctx: ctx, account: *account}
	switch name {
	case "pool":
		return c.show()
	case "swap":
		return c.swap(*in, *out)
	case "depth":
		return c.depth(*sizes)
	case "deposit":
		return c.deposit(*in)
	case "withdraw":
		return c.withdraw(*out)
	case "position":
		return c.position(*deposited, *tokens)
	case "vote":
		if *fee > 1000 {
			return usageError("--fee is at most 1000, which is 1%")
		}
		return c.vote(uint16(*fee), *send)
	default:
		return usageError(fmt.Sprintf("%q isn't a command", name))
	}
}

func (c *command) printf(format string, args ...any) {
	_, _ = fmt.Fprintf(c.out, format, args...)
}

// fee is the trading fee for --account, or the pool's own.
func (c *command) fee() (uint16, error) {
	if c.account == "" {
		return c.pool.TradingFee, nil
	}
	_, now, err := c.ledger.Validated(c.ctx)
	if err != nil {
		return 0, err
	}
	return c.pool.FeeFor(c.account, now), nil
}

func percent(units uint16) string {
	return fmt.Sprintf("%s%%", strings.TrimRight(strings.TrimRight(fmt.Sprintf("%.3f", float64(units)/1000), "0"), "."))
}

func ratio(r *big.Rat, places int) string { return r.FloatString(places) }

func (c *command) show() error {
	p := c.pool
	c.printf("pool       %s\n", p.Account)
	c.printf("balances   %s\n           %s\n", p.Asset, p.Asset2)
	c.printf("LP tokens  %s\n", p.LPTokens.Value.Decimal())
	c.printf("fee        %d (%s)\n", p.TradingFee, percent(p.TradingFee))
	c.printf("price      1 %s = %s %s\n", p.Asset.Asset, ratio(p.SpotPrice(), 10), p.Asset2.Asset)
	for _, v := range p.Votes {
		c.printf("vote       %s for %d, with %.3f%% of the LP tokens\n", v.Account, v.TradingFee, float64(v.Weight)/1000)
	}
	if s := p.AuctionSlot; s != nil {
		c.printf("auction    %s pays %d\n", s.Account, s.DiscountedFee)
	}
	return nil
}

func (c *command) printQuote(q *ammlens.Quote, fee uint16) {
	c.printf("in         %s\n", q.In)
	c.printf("out        %s\n", q.Out)
	c.printf("fee        %s %s, at %s\n", ratio(q.Fee, 6), q.In.Asset, percent(fee))
	c.printf("price      %s %s for each %s, against %s before\n", ratio(q.Price, 10), q.Out.Asset, q.In.Asset, ratio(q.SpotPrice, 10))
	c.printf("impact     %s%%\n", ratio(new(big.Rat).Mul(q.Impact, big.NewRat(100, 1)), 4))
}

func (c *command) swap(in, out string) error {
	if (in == "") == (out == "") {
		return usageError("swap needs one of --in or --out")
	}
	fee, err := c.fee()
	if err != nil {
		return err
	}
	var q *ammlens.Quote
	if in != "" {
		amount, err := ammlens.ParseAmount(in)
		if err != nil {
			return usageError(err.Error())
		}
		if q, err = ammlens.SwapIn(c.pool, amount, fee); err != nil {
			return err
		}
	} else {
		amount, err := ammlens.ParseAmount(out)
		if err != nil {
			return usageError(err.Error())
		}
		if q, err = ammlens.SwapOut(c.pool, amount, fee); err != nil {
			return err
		}
	}
	c.printQuote(q, fee)
	return nil
}

func (c *command) depth(sizes string) error {
	if sizes == "" {
		return usageError("depth needs --sizes")
	}
	var amounts []ammlens.Amount
	for _, s := range strings.Split(sizes, ",") {
		a, err := ammlens.ParseAmount(strings.TrimSpace(s))
		if err != nil {
			return usageError(err.Error())
		}
		amounts = append(amounts, a)
	}
	fee, err := c.fee()
	if err != nil {
		return err
	}
	quotes, err := ammlens.Depth(c.pool, amounts, fee)
	if err != nil {
		return err
	}
	for _, q := range quotes {
		c.printf("%-28s -> %-36s impact %s%%\n", q.In, q.Out, ratio(new(big.Rat).Mul(q.Impact, big.NewRat(100, 1)), 4))
	}
	return nil
}

func (c *command) deposit(in string) error {
	amount, err := ammlens.ParseAmount(in)
	if err != nil {
		return usageError("deposit needs --in: " + err.Error())
	}
	fee, err := c.fee()
	if err != nil {
		return err
	}
	d, err := ammlens.DepositSingle(c.pool, amount, fee)
	if err != nil {
		return err
	}
	c.printf("deposit    %s\nLP tokens  %s\n", d.Amount, d.Tokens.Value.Decimal())
	return nil
}

func (c *command) withdraw(out string) error {
	amount, err := ammlens.ParseAmount(out)
	if err != nil {
		return usageError("withdraw needs --out: " + err.Error())
	}
	fee, err := c.fee()
	if err != nil {
		return err
	}
	w, err := ammlens.WithdrawSingle(c.pool, amount, fee)
	if err != nil {
		return err
	}
	c.printf("withdraw   %s\nLP tokens  %s\n", w.Amount, w.Tokens.Value.Decimal())
	return nil
}

func (c *command) position(deposited, tokens string) error {
	parts := strings.Split(deposited, ",")
	if len(parts) != 2 || tokens == "" {
		return usageError("position needs --deposited A,B and --tokens N")
	}
	var pos ammlens.Position
	var err error
	if pos.Deposited, err = ammlens.ParseAmount(strings.TrimSpace(parts[0])); err != nil {
		return usageError(err.Error())
	}
	if pos.Deposited2, err = ammlens.ParseAmount(strings.TrimSpace(parts[1])); err != nil {
		return usageError(err.Error())
	}
	if pos.Tokens, err = ammlens.ParseAmount(tokens + ":" + c.pool.LPTokens.Asset.String()); err != nil {
		return usageError(err.Error())
	}
	o, err := ammlens.Evaluate(c.pool, pos)
	if err != nil {
		return err
	}
	unit := c.pool.Asset.Asset.String()
	c.printf("worth      %.6f %s, against %.6f %s held\n", o.Value, unit, o.Held, unit)
	c.printf("change     %s\n", signed(o.Change))
	c.printf("fees       %s\nprice      %s (impermanent loss)\n", signed(o.FeesEarned), signed(o.ImpermanentLoss))
	return nil
}

// signed writes a fraction as a signed percentage, with no -0.
func signed(f float64) string {
	v := 100 * f
	if math.Abs(v) < 0.00005 {
		v = 0
	}
	return fmt.Sprintf("%+.4f%%", v)
}

func (c *command) vote(fee uint16, send bool) error {
	seed := c.getenv("XRPL_SEED")
	if seed == "" {
		return usageError("XRPL_SEED must hold the voter's seed")
	}
	voter, err := ammlens.Account(seed)
	if err != nil {
		return err
	}
	tokens, err := c.ledger.LPTokens(c.ctx, voter, c.pool)
	if err != nil {
		return err
	}
	holdings, err := c.ledger.Holdings(c.ctx, c.pool)
	if err != nil {
		return err
	}
	predicted, err := ammlens.PredictVote(c.pool, holdings, voter, tokens, fee)
	if err != nil {
		return err
	}
	c.printf("voter      %s, with %s LP tokens\n", voter, tokens.Value.Decimal())
	c.printf("fee        %d now, %d after this vote\n", c.pool.TradingFee, predicted)
	if !send {
		return nil
	}
	hash, err := c.ledger.CastVote(c.ctx, seed, c.pool, fee)
	if err != nil {
		return err
	}
	after, err := c.ledger.Pool(c.ctx, c.pool.Asset.Asset, c.pool.Asset2.Asset)
	if err != nil {
		return err
	}
	c.printf("voted      %s\nfee        %d on the ledger\n", hash, after.TradingFee)
	if after.TradingFee != predicted {
		return fmt.Errorf("the ledger set a fee of %d, not the %d predicted", after.TradingFee, predicted)
	}
	return nil
}
