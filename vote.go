package ammlens

import (
	"bytes"
	"crypto/sha256"
	"errors"
	"fmt"
	"math/big"
	"strings"
)

// This file predicts the trading fee a vote leads to, as xrpld 3.4.1's AMMVote works it out in
// applyVote: the average of the votes in the pool's eight slots, weighted by each voter's LP
// tokens, rounded to the nearest unit.

// maxVoteSlots is how many votes a pool keeps.
const maxVoteSlots = 8

// ErrNoTokens is a vote from an account with no LP tokens, which the ledger refuses.
var ErrNoTokens = errors.New("only an account holding the pool's LP tokens can vote")

// PredictVote gives the trading fee the pool will have after voter, holding tokens LP tokens, votes
// for fee. holdings are the LP tokens each account in the pool's vote slots holds now. A voter whose
// holding is missing or zero no longer counts, as on the ledger.
func PredictVote(p *Pool, holdings map[string]Amount, voter string, tokens Amount, fee uint16) (uint16, error) {
	if err := p.usable(); err != nil {
		return 0, err
	}
	if fee > maxTradingFee {
		return 0, fmt.Errorf("a fee of %d is over the most, %d", fee, maxTradingFee)
	}
	if tokens.Asset != p.LPTokens.Asset || tokens.Sign() <= 0 {
		return 0, ErrNoTokens
	}
	voterID, err := accountID(voter)
	if err != nil {
		return 0, err
	}
	m := txMode
	num, den := Zero, Zero
	type slot struct {
		fee    uint16
		tokens Amount
	}
	var (
		slots      []slot
		minTokens  *Amount
		minFee     uint16
		minAccount []byte
		minPos     int
		found      bool
	)
	for _, v := range p.Votes {
		lp, ok := holdings[v.Account]
		if !ok || lp.Sign() == 0 {
			continue
		}
		if lp.Asset != p.LPTokens.Asset {
			return 0, fmt.Errorf("%s's holding isn't the pool's LP token", v.Account)
		}
		id, err := accountID(v.Account)
		if err != nil {
			return 0, err
		}
		feeVal := v.TradingFee
		if bytes.Equal(id, voterID) {
			lp, feeVal, found = tokens, fee, true
		}
		num = num.Add(Int(int64(feeVal), m).Mul(lp.number(m), m), m)
		den = den.Add(lp.number(m), m)
		if minTokens == nil || lp.Cmp(*minTokens) < 0 ||
			(lp.Cmp(*minTokens) == 0 && (feeVal < minFee || (feeVal == minFee && bytes.Compare(id, minAccount) < 0))) {
			held := lp
			minTokens, minPos, minAccount, minFee = &held, len(slots), id, feeVal
		}
		slots = append(slots, slot{feeVal, lp})
	}
	if !found {
		add := func() {
			num = num.Add(Int(int64(fee), m).Mul(tokens.number(m), m), m)
			den = den.Add(tokens.number(m), m)
		}
		switch {
		case len(slots) < maxVoteSlots:
			add()
		case tokens.Cmp(*minTokens) > 0 || (tokens.Cmp(*minTokens) == 0 && fee > minFee):
			// The vote takes the place of the one with the fewest tokens.
			num = num.Sub(Int(int64(slots[minPos].fee), m).Mul(minTokens.number(m), m), m)
			den = den.Sub(minTokens.number(m), m)
			add()
		}
	}
	if den.Sign() <= 0 {
		return 0, nil
	}
	f, err := num.Div(den, m).Int64(m)
	if err != nil {
		return 0, fmt.Errorf("the vote's fee: %w", err)
	}
	if f < 0 || f > maxTradingFee {
		return 0, fmt.Errorf("the vote comes to an impossible fee, %d", f)
	}
	return uint16(f), nil
}

// alphabet is the XRP Ledger's base58 alphabet.
const alphabet = "rpshnaf39wBUDNEGHJKLM4PQRST7VWXYZ2bcdeCg65jkm8oFqi1tuvAxyz"

// accountID decodes a classic address to its 20-byte account ID, checking its checksum.
func accountID(address string) ([]byte, error) {
	if !addressPattern.MatchString(address) {
		return nil, fmt.Errorf("%.60q isn't an address", address)
	}
	n := new(big.Int)
	for _, c := range address {
		i := bytes.IndexRune([]byte(alphabet), c)
		if i < 0 {
			return nil, fmt.Errorf("%.60q isn't an address", address)
		}
		n.Mul(n, big.NewInt(58)).Add(n, big.NewInt(int64(i)))
	}
	raw := n.Bytes()
	if len(raw) > 25 {
		return nil, fmt.Errorf("%.60q isn't an address", address)
	}
	// The leading r encodes the type prefix 0, which big.Int drops.
	decoded := append(make([]byte, 25-len(raw)), raw...)
	if decoded[0] != 0 {
		return nil, fmt.Errorf("%.60q isn't an address", address)
	}
	first := sha256.Sum256(decoded[:21])
	second := sha256.Sum256(first[:])
	if !bytes.Equal(second[:4], decoded[21:]) {
		return nil, fmt.Errorf("%.60q has a bad checksum", address)
	}
	// Base58 writes each leading zero byte as one leading r, so extra r's would spell the same
	// account another way. Only the one way the ledger writes it is accepted.
	zeros := 0
	for zeros < len(decoded) && decoded[zeros] == 0 {
		zeros++
	}
	if len(address)-len(strings.TrimLeft(address, "r")) != zeros {
		return nil, fmt.Errorf("%.60q isn't written as the ledger writes addresses", address)
	}
	return decoded[1:21], nil
}
