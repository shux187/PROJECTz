package ammlens

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"math/big"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// This file holds assets, amounts as the ledger holds them, and pools as amm_info describes them.

// Asset is XRP, or a token by its currency and issuer.
type Asset struct {
	Currency string
	Issuer   string
}

// XRP is the ledger's own asset.
var XRP = Asset{Currency: "XRP"}

// IsXRP says whether the asset is XRP.
func (a Asset) IsXRP() bool { return a == XRP }

// String writes XRP as XRP, and a token as CURRENCY.ISSUER.
func (a Asset) String() string {
	if a.IsXRP() {
		return "XRP"
	}
	return a.Currency + "." + a.Issuer
}

var (
	addressPattern  = regexp.MustCompile(`^r[1-9A-HJ-NP-Za-km-z]{24,34}$`)
	currencyPattern = regexp.MustCompile(`^([A-Za-z0-9?!@#$%^&*<>(){}\[\]|]{3}|[0-9A-Fa-f]{40})$`)
)

// ParseAsset reads XRP, or a token as CURRENCY.ISSUER.
func ParseAsset(s string) (Asset, error) {
	if s == "XRP" {
		return XRP, nil
	}
	currency, issuer, ok := strings.Cut(s, ".")
	a := Asset{Currency: currency, Issuer: issuer}
	if !ok || a.check() != nil {
		return Asset{}, fmt.Errorf("%.60q isn't XRP or CURRENCY.ISSUER", s)
	}
	return a, nil
}

func (a Asset) check() error {
	if a.IsXRP() {
		return nil
	}
	if a.Currency == "XRP" || !currencyPattern.MatchString(a.Currency) {
		return fmt.Errorf("%.60q isn't a token's currency code", a.Currency)
	}
	if !addressPattern.MatchString(a.Issuer) {
		return fmt.Errorf("%.60q isn't an address", a.Issuer)
	}
	return nil
}

// The bounds of a token amount's exponent, as the ledger has them.
const (
	minOffset = -96
	maxOffset = 80
	// maxDrops is all the XRP there is.
	maxDrops = 100_000_000_000_000_000
)

// Amount is an amount of an asset, held as the ledger holds it: whole drops for XRP, and a decimal
// with a 16-digit mantissa for a token.
type Amount struct {
	Asset Asset
	// Drops is the amount of XRP, in drops.
	Drops int64
	// Value is the amount of a token.
	Value Number
}

// Drops is an amount of XRP.
func Drops(d int64) Amount { return Amount{Asset: XRP, Drops: d} }

// Token is an amount of a token, as the ledger keeps it: a value too small for the ledger is 0,
// and one too large is an error.
func Token(a Asset, v Number) (Amount, error) {
	if a.IsXRP() {
		return Amount{}, errors.New("XRP isn't a token")
	}
	if v.mant != 0 && v.exp < minOffset {
		v = Zero
	}
	if v.mant != 0 && v.exp > maxOffset {
		return Amount{}, fmt.Errorf("%s %s: %w", v, a, ErrOverflow)
	}
	return Amount{Asset: a, Value: v}, nil
}

// number is the amount as a Number, rounded in mode if it's more drops than 16 digits hold.
func (a Amount) number(mode Mode) Number {
	if a.Asset.IsXRP() {
		return Int(a.Drops, mode)
	}
	return a.Value
}

// toAmount turns a Number into an amount of asset, as toSTAmount does: XRP is rounded to whole
// drops in mode, and a token keeps its 16 digits.
func toAmount(asset Asset, n Number, mode Mode) (Amount, error) {
	if !asset.IsXRP() {
		return Token(asset, n)
	}
	d, err := n.Int64(mode)
	if err != nil {
		return Amount{}, err
	}
	if d > maxDrops || d < -maxDrops {
		return Amount{}, fmt.Errorf("%d drops: %w", d, ErrOverflow)
	}
	return Drops(d), nil
}

// plus is a + b, as the ledger adds amounts: exactly for XRP, and to 16 digits in mode for tokens.
func (a Amount) plus(b Amount, mode Mode) (Amount, error) {
	if a.Asset != b.Asset {
		return Amount{}, fmt.Errorf("can't add %s to %s", b.Asset, a.Asset)
	}
	if a.Asset.IsXRP() {
		return Drops(a.Drops + b.Drops), nil
	}
	return Token(a.Asset, a.Value.Add(b.Value, mode))
}

// minus is a - b, as the ledger subtracts amounts.
func (a Amount) minus(b Amount, mode Mode) (Amount, error) {
	return a.plus(b.neg(), mode)
}

func (a Amount) neg() Amount {
	a.Drops = -a.Drops
	a.Value = a.Value.Neg()
	return a
}

// Sign is -1, 0 or 1.
func (a Amount) Sign() int {
	if a.Asset.IsXRP() {
		switch {
		case a.Drops < 0:
			return -1
		case a.Drops > 0:
			return 1
		default:
			return 0
		}
	}
	return a.Value.Sign()
}

// Cmp compares two amounts of the same asset.
func (a Amount) Cmp(b Amount) int {
	if a.Asset.IsXRP() {
		switch {
		case a.Drops < b.Drops:
			return -1
		case a.Drops > b.Drops:
			return 1
		default:
			return 0
		}
	}
	return a.Value.Cmp(b.Value)
}

// Rat is the amount exactly, in drops for XRP.
func (a Amount) Rat() *big.Rat {
	if a.Asset.IsXRP() {
		return new(big.Rat).SetInt64(a.Drops)
	}
	return numberRat(a.Value)
}

func numberRat(n Number) *big.Rat {
	r := new(big.Rat).SetInt64(n.Mantissa())
	// Zero's exponent is meaningless, and far too large to raise ten to, so zero is done first.
	if n.mant == 0 {
		return r
	}
	ten := new(big.Int).Exp(big.NewInt(10), big.NewInt(int64(abs(n.exp))), nil)
	if n.exp >= 0 {
		return r.Mul(r, new(big.Rat).SetInt(ten))
	}
	return r.Quo(r, new(big.Rat).SetInt(ten))
}

func abs(i int) int {
	if i < 0 {
		return -i
	}
	return i
}

// String writes XRP in XRP, and a token's value in full.
func (a Amount) String() string {
	if a.Asset.IsXRP() {
		return decimal(new(big.Rat).SetFrac64(a.Drops, 1_000_000)) + " XRP"
	}
	return decimal(numberRat(a.Value)) + " " + a.Asset.String()
}

// Text is the value as the ledger's JSON writes it: drops for XRP, and mantissa e exponent for a
// token, which xrpld reads exactly.
func (a Amount) Text() string {
	if a.Asset.IsXRP() {
		return strconv.FormatInt(a.Drops, 10)
	}
	return a.Value.String()
}

// Decimal writes the number in full, with no exponent.
func (x Number) Decimal() string { return decimal(numberRat(x)) }

// decimal writes r in full, with no exponent. r's denominator is a power of ten.
func decimal(r *big.Rat) string {
	if r.IsInt() {
		return r.Num().String()
	}
	for places := 1; ; places++ {
		s := r.FloatString(places)
		if back, ok := new(big.Rat).SetString(s); ok && back.Cmp(r) == 0 {
			return s
		}
	}
}

// ParseAmount reads VALUE:ASSET, such as 10:XRP or 2.5:USD.rIssuer. XRP is given in XRP, to six
// decimal places, and a token's value to 16 significant digits.
func ParseAmount(s string) (Amount, error) {
	value, assetText, ok := strings.Cut(s, ":")
	if !ok {
		return Amount{}, fmt.Errorf("%.60q isn't VALUE:ASSET", s)
	}
	asset, err := ParseAsset(assetText)
	if err != nil {
		return Amount{}, err
	}
	if asset.IsXRP() {
		r, ok := new(big.Rat).SetString(value)
		if !ok || !decimalPattern.MatchString(value) {
			return Amount{}, fmt.Errorf("%.60q isn't an amount of XRP", value)
		}
		r.Mul(r, big.NewRat(1_000_000, 1))
		if !r.IsInt() || !r.Num().IsInt64() || r.Num().Int64() > maxDrops {
			return Amount{}, fmt.Errorf("%.60q isn't a whole number of drops of XRP", value)
		}
		return Drops(r.Num().Int64()), nil
	}
	n, err := parseValue(value)
	if err != nil {
		return Amount{}, err
	}
	return Token(asset, n)
}

var (
	decimalPattern = regexp.MustCompile(`^-?[0-9]{1,20}(\.[0-9]{1,20})?$`)
	valuePattern   = regexp.MustCompile(`^(-?)([0-9]{1,40})(?:\.([0-9]{1,100}))?(?:[eE]([+-]?[0-9]{1,3}))?$`)
)

// parseValue reads a token's value exactly. It must have at most 16 significant digits, as the
// ledger keeps no more.
func parseValue(s string) (Number, error) {
	m := valuePattern.FindStringSubmatch(s)
	if m == nil {
		return Zero, fmt.Errorf("%.60q isn't a token value", s)
	}
	digits := strings.TrimLeft(m[2]+m[3], "0")
	exponent := -len(m[3])
	if m[4] != "" {
		e, _ := strconv.Atoi(m[4])
		exponent += e
	}
	trimmed := strings.TrimRight(digits, "0")
	exponent += len(digits) - len(trimmed)
	if len(trimmed) > 16 {
		return Zero, fmt.Errorf("%.60q has more than 16 significant digits", s)
	}
	if trimmed == "" {
		return Zero, nil
	}
	mantissa, _ := strconv.ParseInt(trimmed, 10, 64)
	if m[1] == "-" {
		mantissa = -mantissa
	}
	n := NewNumber(mantissa, exponent, ToNearest)
	if n.exp < minExponent+100 || n.exp > maxOffset {
		return Zero, fmt.Errorf("%.60q is out of range", s)
	}
	return n, nil
}

// jsonAmount is an amount as the ledger's JSON writes it: a string of drops, or an object.
type jsonAmount struct {
	Currency string `json:"currency"`
	Issuer   string `json:"issuer"`
	Value    string `json:"value"`
}

// UnmarshalJSON reads an amount as the ledger writes it.
func (a *Amount) UnmarshalJSON(data []byte) error {
	var drops string
	if err := json.Unmarshal(data, &drops); err == nil {
		d, err := strconv.ParseInt(drops, 10, 64)
		if err != nil || d < 0 || d > maxDrops || strconv.FormatInt(d, 10) != drops {
			return fmt.Errorf("%.60q isn't a number of drops", drops)
		}
		*a = Drops(d)
		return nil
	}
	var t jsonAmount
	if err := json.Unmarshal(data, &t); err != nil {
		return err
	}
	asset := Asset{Currency: t.Currency, Issuer: t.Issuer}
	if asset.IsXRP() {
		return errors.New("an amount of XRP is a string of drops, not an object")
	}
	if err := asset.check(); err != nil {
		return fmt.Errorf("the amount's asset: %w", err)
	}
	v, err := parseValue(t.Value)
	if err != nil {
		return err
	}
	parsed, err := Token(asset, v)
	if err != nil {
		return err
	}
	*a = parsed
	return nil
}

// MarshalJSON writes an amount as the ledger's JSON does.
func (a Amount) MarshalJSON() ([]byte, error) {
	if a.Asset.IsXRP() {
		return json.Marshal(a.Text())
	}
	return json.Marshal(jsonAmount{Currency: a.Asset.Currency, Issuer: a.Asset.Issuer, Value: a.Text()})
}

// issue is an asset as a transaction or amm_info names it.
func (a Asset) issue() map[string]any {
	if a.IsXRP() {
		return map[string]any{"currency": "XRP"}
	}
	return map[string]any{"currency": a.Currency, "issuer": a.Issuer}
}

// Pool is an AMM's balances, LP tokens, trading fee and votes, as amm_info gives them.
type Pool struct {
	// Account is the AMM's own account, which holds the pool.
	Account string
	Asset   Amount
	Asset2  Amount
	// LPTokens is all the LP tokens outstanding.
	LPTokens Amount
	// TradingFee is in units of 1/100,000: 1000 is 1%.
	TradingFee uint16
	Votes      []Vote
	// AuctionSlot is who holds the auction slot, if anyone, and the fee they pay.
	AuctionSlot *AuctionSlot
}

// Vote is one account's standing vote on the fee.
type Vote struct {
	Account    string
	TradingFee uint16
	// Weight is the voter's share of the LP tokens, in units of 1/100,000, when it last voted.
	Weight uint32
}

// AuctionSlot is the account that holds the pool's auction slot, the accounts it lets share it,
// and the discounted fee they pay.
type AuctionSlot struct {
	Account       string
	AuthAccounts  []string
	DiscountedFee uint16
	// Expiration is when the slot ends, in seconds since 2000.
	Expiration uint32
}

type ammInfo struct {
	AMM struct {
		Account    string  `json:"account"`
		Amount     *Amount `json:"amount"`
		Amount2    *Amount `json:"amount2"`
		LPToken    *Amount `json:"lp_token"`
		TradingFee uint16  `json:"trading_fee"`
		VoteSlots  []struct {
			Account    string `json:"account"`
			TradingFee uint16 `json:"trading_fee"`
			VoteWeight uint32 `json:"vote_weight"`
		} `json:"vote_slots"`
		AuctionSlot *struct {
			Account       string `json:"account"`
			DiscountedFee uint16 `json:"discounted_fee"`
			Expiration    string `json:"expiration"`
			AuthAccounts  []struct {
				Account string `json:"account"`
			} `json:"auth_accounts"`
		} `json:"auction_slot"`
	} `json:"amm"`
}

// ErrEmptyPool is a pool with no liquidity, on one side or the other, or no LP tokens.
var ErrEmptyPool = errors.New("the pool has no liquidity")

// ParsePool reads a pool from amm_info's result.
func ParsePool(data []byte) (*Pool, error) {
	var info ammInfo
	if err := json.Unmarshal(data, &info); err != nil {
		return nil, fmt.Errorf("amm_info: %w", err)
	}
	a := info.AMM
	if a.Amount == nil || a.Amount2 == nil || a.LPToken == nil {
		return nil, errors.New("amm_info: no pool in the answer")
	}
	if !addressPattern.MatchString(a.Account) {
		return nil, fmt.Errorf("amm_info: %.60q isn't the AMM's account", a.Account)
	}
	if a.TradingFee > maxTradingFee {
		return nil, fmt.Errorf("amm_info: a trading fee of %d is over the most, %d", a.TradingFee, maxTradingFee)
	}
	p := &Pool{
		Account: a.Account, Asset: *a.Amount, Asset2: *a.Amount2, LPTokens: *a.LPToken,
		TradingFee: a.TradingFee,
	}
	if p.Asset.Asset == p.Asset2.Asset || p.LPTokens.Asset.Issuer != p.Account {
		return nil, errors.New("amm_info: the pool's assets or LP token don't make sense")
	}
	for _, v := range a.VoteSlots {
		p.Votes = append(p.Votes, Vote{Account: v.Account, TradingFee: v.TradingFee, Weight: v.VoteWeight})
	}
	if s := a.AuctionSlot; s != nil && s.Account != "" {
		slot := &AuctionSlot{Account: s.Account, DiscountedFee: s.DiscountedFee}
		for _, a := range s.AuthAccounts {
			slot.AuthAccounts = append(slot.AuthAccounts, a.Account)
		}
		if s.Expiration != "" {
			if t, err := parseRippleTime(s.Expiration); err == nil {
				slot.Expiration = t
			}
		}
		p.AuctionSlot = slot
	}
	if p.Asset.Sign() <= 0 || p.Asset2.Sign() <= 0 || p.LPTokens.Sign() <= 0 {
		return p, ErrEmptyPool
	}
	return p, nil
}

// maxTradingFee is the highest fee a pool can have: 1%.
const maxTradingFee = 1000

// balances gives the pool's balance of in, and of the other asset, or an error if in isn't one of
// its assets.
func (p *Pool) balances(in Asset) (Amount, Amount, error) {
	switch in {
	case p.Asset.Asset:
		return p.Asset, p.Asset2, nil
	case p.Asset2.Asset:
		return p.Asset2, p.Asset, nil
	default:
		return Amount{}, Amount{}, fmt.Errorf("%s isn't in the pool of %s and %s", in, p.Asset.Asset, p.Asset2.Asset)
	}
}

// SpotPrice is the price of one unit of the first asset in the second, before any fee: the second
// balance over the first. XRP counts in XRP, not drops.
func (p *Pool) SpotPrice() *big.Rat {
	price := new(big.Rat).Quo(units(p.Asset2), units(p.Asset))
	return price
}

// units is an amount exactly, in XRP for XRP.
func units(a Amount) *big.Rat {
	r := a.Rat()
	if a.Asset.IsXRP() {
		r.Quo(r, big.NewRat(1_000_000, 1))
	}
	return r
}

// FeeFor is the fee account pays to trade with the pool: the discounted fee if it holds the auction
// slot at the ledger time now, in seconds since 2000, or is one of the accounts the slot lets share
// it, and the trading fee otherwise.
func (p *Pool) FeeFor(account string, now uint32) uint16 {
	s := p.AuctionSlot
	if s == nil || now >= s.Expiration {
		return p.TradingFee
	}
	if s.Account == account || slices.Contains(s.AuthAccounts, account) {
		return s.DiscountedFee
	}
	return p.TradingFee
}

// rippleEpoch is the XRP Ledger's epoch, 2000-01-01T00:00:00Z, in Unix seconds.
const rippleEpoch = 946_684_800

// parseRippleTime reads a time as amm_info writes it, ISO 8601 with an offset, as seconds since
// 2000.
func parseRippleTime(s string) (uint32, error) {
	for _, layout := range []string{"2006-01-02T15:04:05-0700", time.RFC3339} {
		if t, err := time.Parse(layout, s); err == nil {
			secs := t.Unix() - rippleEpoch
			if secs < 0 || secs > math.MaxUint32 {
				return 0, fmt.Errorf("%.40q is out of range", s)
			}
			return uint32(secs), nil
		}
	}
	return 0, fmt.Errorf("%.40q isn't a time", s)
}
