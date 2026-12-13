// Package main is the Chainlink CRE workflow that refunds AutoRefund's payments by itself. It
// watches the carrier's DeliveryTracker for DeliveryFailed events, and for each one asks the escrow,
// with refundablePayment, whether an open payment of its own is due a refund for that shipment. If
// one is, it has the DON sign a report naming the payment and its shipment, and writes it to the
// escrow through Chainlink's forwarder. The escrow checks the report again on chain, so the
// workflow can only bring forward a refund the payer could claim themselves.
//
// It's built to WebAssembly for CRE, from main.go, with GOOS=wasip1 GOARCH=wasm. Nothing else is
// tied to WebAssembly, so the tests run with plain `go test` on any platform.
package main

import (
	"bytes"
	"errors"
	"fmt"
	"log/slog"
	"math/big"

	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/crypto"
	"github.com/smartcontractkit/chainlink-protos/cre/go/values/pb"
	"github.com/smartcontractkit/cre-sdk-go/capabilities/blockchain/evm"
	"github.com/smartcontractkit/cre-sdk-go/cre"
)

const (
	// MinGasLimit is the least gas a report's transaction may be given. Chainlink's forwarder
	// won't route a report with less than 160,000 gas left, and before that the transaction pays
	// for itself, its calldata and the check of the DON's signatures.
	MinGasLimit = 300_000
	// MaxGasLimit is the most gas a report's transaction may be given.
	MaxGasLimit = 2_000_000
)

var (
	// DeliveryFailedTopic is the topic of DeliveryTracker's DeliveryFailed(bytes32 indexed
	// shipment, bytes32 reason) event.
	DeliveryFailedTopic = crypto.Keccak256Hash([]byte("DeliveryFailed(bytes32,bytes32)"))
	// RefundablePaymentSelector is the selector of AutoRefund's refundablePayment(bytes32).
	RefundablePaymentSelector = crypto.Keccak256([]byte("refundablePayment(bytes32)"))[:4]

	// finalized is the block the workflow reads the escrow at: the latest finalized one, which
	// the event that triggered it is in. CRE's EVM client takes -3 for it.
	finalized = big.NewInt(-3)
	// latest is the block the workflow reads the escrow at again, when a report's result needs
	// checking: the latest mined one. CRE's EVM client takes -2 for it, as it does no number.
	latest = big.NewInt(-2)
)

// Config is the workflow's configuration, read from its config file.
type Config struct {
	// ChainName names the chain as Chainlink's chain selectors do, such as
	// "ethereum-testnet-sepolia".
	ChainName string `json:"chainName"`
	// Tracker is the carrier's DeliveryTracker, whose DeliveryFailed events trigger the workflow.
	Tracker string `json:"tracker"`
	// Escrow is the AutoRefund escrow whose payments the workflow refunds.
	Escrow string `json:"escrow"`
	// GasLimit is the gas each report's transaction is given.
	GasLimit uint64 `json:"gasLimit"`
}

// settings is a checked Config.
type settings struct {
	chainSelector uint64
	tracker       common.Address
	escrow        common.Address
	gasLimit      uint64
}

// check checks a Config, and returns its settings.
func (c *Config) check() (*settings, error) {
	if c == nil {
		return nil, errors.New("no config")
	}
	selector, err := evm.ChainSelectorFromName(c.ChainName)
	if err != nil {
		return nil, fmt.Errorf("chainName %q: %w", c.ChainName, err)
	}
	tracker, err := parseAddress("tracker", c.Tracker)
	if err != nil {
		return nil, err
	}
	escrow, err := parseAddress("escrow", c.Escrow)
	if err != nil {
		return nil, err
	}
	if tracker == escrow {
		return nil, errors.New("the tracker and the escrow must be different contracts")
	}
	if c.GasLimit < MinGasLimit || c.GasLimit > MaxGasLimit {
		return nil, fmt.Errorf("gasLimit %d must be from %d to %d", c.GasLimit, MinGasLimit, MaxGasLimit)
	}
	return &settings{chainSelector: selector, tracker: tracker, escrow: escrow, gasLimit: c.GasLimit}, nil
}

// parseAddress parses a contract's address, which can't be zero.
func parseAddress(name, value string) (common.Address, error) {
	if !common.IsHexAddress(value) {
		return common.Address{}, fmt.Errorf("%s %q isn't an address", name, value)
	}
	address := common.HexToAddress(value)
	if address == (common.Address{}) {
		return common.Address{}, fmt.Errorf("%s can't be the zero address", name)
	}
	return address, nil
}

// InitWorkflow checks the config, and sets the workflow to run onDeliveryFailed for each
// DeliveryFailed event of the tracker's, once its block is finalized.
func InitWorkflow(config *Config, logger *slog.Logger, _ cre.SecretsProvider) (cre.Workflow[*Config], error) {
	s, err := config.check()
	if err != nil {
		return nil, fmt.Errorf("config: %w", err)
	}
	trigger := evm.LogTrigger(s.chainSelector, &evm.FilterLogTriggerRequest{
		Addresses:  [][]byte{s.tracker.Bytes()},
		Topics:     []*evm.TopicValues{{Values: [][]byte{DeliveryFailedTopic.Bytes()}}},
		Confidence: evm.ConfidenceLevel_CONFIDENCE_LEVEL_FINALIZED,
	})
	logger.Info("refunding failed deliveries", "chain", config.ChainName, "tracker", s.tracker.Hex(),
		"escrow", s.escrow.Hex())
	return cre.Workflow[*Config]{cre.Handler(trigger, onDeliveryFailed)}, nil
}

// Outcome is what the workflow did about one DeliveryFailed event.
type Outcome struct {
	// Shipment is the shipment whose delivery failed.
	Shipment string `json:"shipment"`
	// Payment is the number of the escrow's payment for it, if one was due a refund.
	Payment string `json:"payment,omitempty"`
	// Refunded says whether the workflow's report refunded the payment.
	Refunded bool `json:"refunded"`
	// TxHash is the hash of the report's transaction.
	TxHash string `json:"txHash,omitempty"`
	// Skipped says why nothing was refunded, if nothing was.
	Skipped string `json:"skipped,omitempty"`
}

// onDeliveryFailed handles one DeliveryFailed event: it refunds the escrow's payment for the
// shipment, if one is due. It returns an error only when something failed: a refund that isn't
// due is skipped.
func onDeliveryFailed(config *Config, runtime cre.Runtime, log *evm.Log) (*Outcome, error) {
	s, err := config.check()
	if err != nil {
		return nil, fmt.Errorf("config: %w", err)
	}
	shipment, err := FailedShipment(s.tracker, log)
	if err != nil {
		return nil, err
	}
	outcome := &Outcome{Shipment: shipment.Hex()}
	if log.GetRemoved() {
		outcome.Skipped = "the event was removed by a reorganisation"
		return outcome, nil
	}

	client := &evm.Client{ChainSelector: s.chainSelector}
	id, err := refundablePayment(runtime, client, s.escrow, shipment, finalized)
	if err != nil {
		return nil, err
	}
	if id.Sign() == 0 {
		outcome.Skipped = "no open payment of the escrow's is due a refund for this shipment"
		return outcome, nil
	}
	outcome.Payment = id.String()
	runtime.Logger().Info("refunding", "payment", id, "shipment", shipment.Hex())

	report, err := runtime.GenerateReport(&cre.ReportRequest{
		EncodedPayload: EncodeRefund(id, shipment),
		EncoderName:    "evm",
		SigningAlgo:    "ecdsa",
		HashingAlgo:    "keccak256",
	}).Await()
	if err != nil {
		return nil, fmt.Errorf("generating the report: %w", err)
	}
	reply, err := client.WriteReport(runtime, &evm.WriteCreReportRequest{
		Receiver:  s.escrow.Bytes(),
		Report:    report,
		GasConfig: &evm.GasConfig{GasLimit: s.gasLimit},
	}).Await()
	if err != nil {
		return nil, fmt.Errorf("writing the report: %w", err)
	}
	outcome.TxHash = common.BytesToHash(reply.GetTxHash()).Hex()

	if reply.GetTxStatus() != evm.TxStatus_TX_STATUS_SUCCESS {
		return nil, fmt.Errorf("the report's transaction %s failed (%s): %s", outcome.TxHash,
			reply.GetTxStatus(), reply.GetErrorMessage())
	}
	// The forwarder's transaction succeeds even when the escrow refuses the report, so the
	// escrow's own status says whether the refund happened.
	taken := reply.ReceiverContractExecutionStatus
	if taken != nil && *taken == evm.ReceiverContractExecutionStatus_RECEIVER_CONTRACT_EXECUTION_STATUS_SUCCESS {
		outcome.Refunded = true
		return outcome, nil
	}
	// The escrow refused the report, or the reply doesn't say. A refusal is expected only if the
	// payment was settled after the block the workflow read, by the payer's own claim, say: then
	// nothing is left to do. Either way, the escrow is asked again, and no refund is claimed.
	now, err := refundablePayment(runtime, client, s.escrow, shipment, latest)
	if err != nil {
		return nil, err
	}
	switch {
	case now.Sign() != 0 && taken == nil:
		return nil, fmt.Errorf("the report's transaction %s doesn't say whether the escrow took it, and payment %s is still due a refund",
			outcome.TxHash, id)
	case now.Sign() != 0:
		return nil, fmt.Errorf("the escrow refused the report in %s, and payment %s is still due a refund",
			outcome.TxHash, id)
	case taken == nil:
		outcome.Skipped = "the report's transaction doesn't say whether the escrow took it, and the payment is no longer due"
	default:
		outcome.Skipped = "the payment was settled before the report arrived"
	}
	return outcome, nil
}

// FailedShipment checks that a log is a DeliveryFailed event of the tracker's, and returns the
// shipment it names.
func FailedShipment(tracker common.Address, log *evm.Log) (common.Hash, error) {
	if log == nil {
		return common.Hash{}, errors.New("no log")
	}
	if !bytes.Equal(log.GetAddress(), tracker.Bytes()) {
		return common.Hash{}, fmt.Errorf("the log is from %x, not the tracker", log.GetAddress())
	}
	topics := log.GetTopics()
	if len(topics) != 2 || !bytes.Equal(topics[0], DeliveryFailedTopic.Bytes()) || len(topics[1]) != common.HashLength {
		return common.Hash{}, errors.New("the log isn't a DeliveryFailed event")
	}
	shipment := common.BytesToHash(topics[1])
	if shipment == (common.Hash{}) {
		return common.Hash{}, errors.New("the event names no shipment")
	}
	return shipment, nil
}

// refundablePayment asks the escrow which of its payments is due a refund for a shipment, at a
// block: finalized or latest. It returns 0 if none is.
func refundablePayment(runtime cre.Runtime, client *evm.Client, escrow common.Address, shipment common.Hash,
	block *big.Int) (*big.Int, error) {
	request := &evm.CallContractRequest{
		Call:        &evm.CallMsg{To: escrow.Bytes(), Data: append(bytes.Clone(RefundablePaymentSelector), shipment.Bytes()...)},
		BlockNumber: pb.NewBigIntFromInt(block),
	}
	reply, err := client.CallContract(runtime, request).Await()
	if err != nil {
		return nil, fmt.Errorf("reading refundablePayment: %w", err)
	}
	if len(reply.GetData()) != 32 {
		return nil, fmt.Errorf("refundablePayment answered %d bytes, not 32: is the escrow's address right?",
			len(reply.GetData()))
	}
	return new(big.Int).SetBytes(reply.GetData()), nil
}

// EncodeRefund encodes a refund's report as the escrow decodes it: abi.encode(uint256 id,
// bytes32 shipment). The id must be from 0 to 2**256 - 1, as every payment's number is.
func EncodeRefund(id *big.Int, shipment common.Hash) []byte {
	if id.Sign() < 0 || id.BitLen() > 256 {
		panic(fmt.Sprintf("a payment's number is a uint256, and %s isn't", id))
	}
	payload := make([]byte, 64)
	id.FillBytes(payload[:32])
	copy(payload[32:], shipment.Bytes())
	return payload
}

// DecodeRefund decodes a refund's report, the inverse of EncodeRefund.
func DecodeRefund(payload []byte) (*big.Int, common.Hash, error) {
	if len(payload) != 64 {
		return nil, common.Hash{}, fmt.Errorf("a refund's report is 64 bytes, not %d", len(payload))
	}
	return new(big.Int).SetBytes(payload[:32]), common.BytesToHash(payload[32:]), nil
}
