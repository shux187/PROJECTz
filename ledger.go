package ammlens

import "context"

// This file holds reading a server, and casting a vote.

// Ledger is an XRP Ledger server, over JSON-RPC.
type Ledger struct {
	URL string
}

// Pool reads a pool as it is in the latest validated ledger.
func (l *Ledger) Pool(ctx context.Context, asset Amount, asset2 Amount) (*Pool, error) {
	panic("not built yet: Pool")
}

// CastVote signs and sends an AMMVote, and returns its hash.
func (l *Ledger) CastVote(ctx context.Context, seed string, p *Pool, feeUnits uint16) (string, error) {
	panic("not built yet: CastVote")
}
