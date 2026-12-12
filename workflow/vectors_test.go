package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"math/big"
	"os"
	"strings"
	"testing"

	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/common/hexutil"
	"github.com/ethereum/go-ethereum/crypto"
	"github.com/smartcontractkit/chainlink-protos/cre/go/sdk"
	"github.com/smartcontractkit/cre-sdk-go/cre"
)

// vectors is testdata/vectors.json, which the escrow's tests (test/Vectors.t.sol) check too, so
// both sides agree on how a refund's report is encoded, and where its header's fields sit.
type vectors struct {
	WorkflowName              string `json:"workflowName"`
	WorkflowNameEncoded       string `json:"workflowNameEncoded"`
	WorkflowOwner             string `json:"workflowOwner"`
	WorkflowID                string `json:"workflowId"`
	ExecutionID               string `json:"executionId"`
	ReportID                  string `json:"reportId"`
	DeliveryFailedTopic       string `json:"deliveryFailedTopic"`
	RefundablePaymentSelector string `json:"refundablePaymentSelector"`
	ChainID                   string `json:"chainId"`
	Escrow                    string `json:"escrow"`
	Refunds                   []struct {
		PaymentID string `json:"paymentId"`
		Shipment  string `json:"shipment"`
		Payload   string `json:"payload"`
	} `json:"refunds"`
	RawReport string `json:"rawReport"`
	Metadata  string `json:"metadata"`
}

func loadVectors(t *testing.T) *vectors {
	t.Helper()
	data, err := os.ReadFile("../testdata/vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	v := &vectors{}
	if err := json.Unmarshal(data, v); err != nil {
		t.Fatal(err)
	}
	return v
}

func decimal(t *testing.T, s string) *big.Int {
	t.Helper()
	n, ok := new(big.Int).SetString(s, 10)
	if !ok {
		t.Fatalf("%q isn't a number", s)
	}
	return n
}

// The event topic the workflow filters on, and the selector it calls, are the vectors', which the
// escrow's tests check against the contracts.
func TestTheTopicAndSelectorAreTheVectors(t *testing.T) {
	v := loadVectors(t)
	if DeliveryFailedTopic.Hex() != v.DeliveryFailedTopic {
		t.Errorf("topic %s, want %s", DeliveryFailedTopic.Hex(), v.DeliveryFailedTopic)
	}
	if got := hexutil.Encode(RefundablePaymentSelector); got != v.RefundablePaymentSelector {
		t.Errorf("selector %s, want %s", got, v.RefundablePaymentSelector)
	}
}

// Each refund's report is encoded as the vectors say, up to the largest payment number.
func TestRefundReportsAreTheVectors(t *testing.T) {
	v := loadVectors(t)
	if len(v.Refunds) != 3 {
		t.Fatalf("%d refunds", len(v.Refunds))
	}
	for _, refund := range v.Refunds {
		id := decimal(t, refund.PaymentID)
		shipment := common.HexToHash(refund.Shipment)
		if got := hexutil.Encode(EncodeRefund(id, shipment)); got != refund.Payload {
			t.Errorf("payment %s: %s, want %s", refund.PaymentID, got, refund.Payload)
		}
	}
}

// A shipment's reference is keccak256(abi.encode(chain ID, escrow, payment number)), as the
// escrow makes it, for the vectors' escrow on Sepolia.
func TestShipmentReferencesAreTheVectors(t *testing.T) {
	v := loadVectors(t)
	chainID := decimal(t, v.ChainID)
	for _, refund := range v.Refunds[:2] {
		encoded := append(common.LeftPadBytes(chainID.Bytes(), 32), common.LeftPadBytes(common.HexToAddress(v.Escrow).Bytes(), 32)...)
		encoded = append(encoded, common.LeftPadBytes(decimal(t, refund.PaymentID).Bytes(), 32)...)
		if got := crypto.Keccak256Hash(encoded).Hex(); got != refund.Shipment {
			t.Errorf("payment %s's shipment %s, want %s", refund.PaymentID, got, refund.Shipment)
		}
	}
}

// The workflow's name is encoded as CRE encodes it: the first ten hexadecimal digits of its
// SHA-256 hash, as text.
func TestTheWorkflowsNameIsEncodedAsTheVectorsSay(t *testing.T) {
	v := loadVectors(t)
	hash := sha256.Sum256([]byte(v.WorkflowName))
	digits := hex.EncodeToString(hash[:])[:10]
	if got := hexutil.Encode([]byte(digits)); got != v.WorkflowNameEncoded {
		t.Errorf("%q encodes to %s, want %s", v.WorkflowName, got, v.WorkflowNameEncoded)
	}
	// And CRE's docs' own example.
	hash = sha256.Sum256([]byte("my_workflow"))
	if got := hex.EncodeToString(hash[:])[:10]; got != "b76f3ae1de" {
		t.Errorf("my_workflow encodes to %s", got)
	}
}

// The SDK's own parser reads the vectors' report as the escrow does: the workflow's ID, name and
// owner, the report's ID and its payload, at the offsets the escrow slices from its metadata.
func TestTheSDKReadsTheVectorsReportAsTheEscrowDoes(t *testing.T) {
	v := loadVectors(t)
	raw := hexutil.MustDecode(v.RawReport)
	report, err := cre.X_GeneratedCodeOnly_WrapReport(&sdk.ReportResponse{RawReport: raw})
	if err != nil {
		t.Fatal(err)
	}
	name := string(hexutil.MustDecode(v.WorkflowNameEncoded))
	checks := map[string][2]string{
		"execution ID":   {report.ExecutionID(), strings.TrimPrefix(v.ExecutionID, "0x")},
		"workflow ID":    {report.WorkflowID(), strings.TrimPrefix(v.WorkflowID, "0x")},
		"workflow name":  {report.WorkflowName(), name},
		"workflow owner": {report.WorkflowOwner(), strings.ToLower(strings.TrimPrefix(v.WorkflowOwner, "0x"))},
		"report ID":      {report.ReportID(), strings.TrimPrefix(v.ReportID, "0x")},
		"payload":        {hexutil.Encode(report.Body()), v.Refunds[0].Payload},
	}
	for field, pair := range checks {
		if pair[0] != pair[1] {
			t.Errorf("%s %s, want %s", field, pair[0], pair[1])
		}
	}
	// The metadata the forwarder hands the escrow is the header from the workflow's ID on.
	if got := hexutil.Encode(raw[45:cre.ReportMetadataHeaderLength]); got != v.Metadata {
		t.Errorf("metadata %s, want %s", got, v.Metadata)
	}
}
