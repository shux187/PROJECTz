// Command ct-vectors writes testdata/rfc6962.json: roots, inclusion proofs and consistency
// proofs from github.com/transparency-dev/merkle, the Certificate Transparency tree that Trillian,
// Sigstore and Go's checksum database use. The Rust tests compare their own with these.
//
//	cd scripts/ct-vectors && go run . > ../../testdata/rfc6962.json
//
// Every proof is checked with the library's own verifier before it's written.
package main

import (
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log"
	"os"

	"github.com/transparency-dev/merkle/proof"
	"github.com/transparency-dev/merkle/rfc6962"
	"github.com/transparency-dev/merkle/testonly"
)

// size is how many leaves the largest tree has. Every smaller tree is a prefix of it.
const size = 20

type inclusion struct {
	Index uint64   `json:"index"`
	Size  uint64   `json:"size"`
	Proof []string `json:"proof"`
}

type consistency struct {
	First  uint64   `json:"first"`
	Second uint64   `json:"second"`
	Proof  []string `json:"proof"`
}

type vectors struct {
	Source      string        `json:"source"`
	EmptyRoot   string        `json:"empty_root"`
	Leaves      []string      `json:"leaves"`
	Roots       []string      `json:"roots"`
	Inclusion   []inclusion   `json:"inclusion"`
	Consistency []consistency `json:"consistency"`
}

func hexAll(nodes [][]byte) []string {
	out := make([]string, len(nodes))
	for i, n := range nodes {
		out[i] = hex.EncodeToString(n)
	}
	return out
}

func main() {
	// The eight leaves of the Certificate Transparency reference tests, then twelve more.
	leaves := []string{"", "00", "10", "2021", "3031", "40414243", "5051525354555657",
		"606162636465666768696a6b6c6d6e6f"}
	for i := len(leaves); i < size; i++ {
		leaves = append(leaves, hex.EncodeToString([]byte(fmt.Sprintf("leaf %d", i))))
	}

	h := rfc6962.DefaultHasher
	tree := testonly.New(h)
	v := vectors{
		Source:    "github.com/transparency-dev/merkle v0.0.2",
		EmptyRoot: hex.EncodeToString(h.EmptyRoot()),
		Leaves:    leaves,
	}
	for _, l := range leaves {
		data, err := hex.DecodeString(l)
		if err != nil {
			log.Fatal(err)
		}
		tree.AppendData(data)
		v.Roots = append(v.Roots, hex.EncodeToString(tree.Hash()))
	}

	for n := uint64(1); n <= size; n++ {
		root := tree.HashAt(n)
		for i := uint64(0); i < n; i++ {
			p, err := tree.InclusionProof(i, n)
			if err != nil {
				log.Fatal(err)
			}
			if err := proof.VerifyInclusion(h, i, n, tree.LeafHash(i), p, root); err != nil {
				log.Fatalf("inclusion %d in %d: %v", i, n, err)
			}
			v.Inclusion = append(v.Inclusion, inclusion{i, n, hexAll(p)})
		}
		for m := uint64(1); m <= n; m++ {
			p, err := tree.ConsistencyProof(m, n)
			if err != nil {
				log.Fatal(err)
			}
			if err := proof.VerifyConsistency(h, m, n, p, tree.HashAt(m), root); err != nil {
				log.Fatalf("consistency %d to %d: %v", m, n, err)
			}
			v.Consistency = append(v.Consistency, consistency{m, n, hexAll(p)})
		}
	}

	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", " ")
	if err := enc.Encode(v); err != nil {
		log.Fatal(err)
	}
}
