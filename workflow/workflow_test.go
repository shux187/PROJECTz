package main

import (
	"bytes"
	"context"
	"errors"
	"log/slog"
	"math/big"
	"strconv"
	"strings"
	"testing"

	"github.com/ethereum/go-ethereum/common"
	"github.com/smartcontractkit/chainlink-protos/cre/go/values"
	"github.com/smartcontractkit/chainlink-protos/cre/go/values/pb"
	"github.com/smartcontractkit/cre-sdk-go/capabilities/blockchain/evm"
	evmmock "github.com/smartcontractkit/cre-sdk-go/capabilities/blockchain/evm/mock"
	"github.com/smartcontractkit/cre-sdk-go/cre"
	"github.com/smartcontractkit/cre-sdk-go/cre/testutils"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/anypb"
)

var (
	tracker  = common.HexToAddress("0x5615dEB798BB3E4dFa0139dFa1b3D433Cc23b72f")
	escrow   = common.HexToAddress("0xF62849F9A0B5Bf2913b396098F7c7019b51A820a")
	shipment = common.HexToHash("0x5a6f51f1fa345dca677c6d9e91fd4a9d193d98b6a4c8fe13c3eaa475ddf23eb0")
	txHash   = common.HexToHash("0x9a5b8f0e1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f")
)

func testConfig() *Config {
	return &Config{ChainName: "ethereum-testnet-sepolia", Tracker: tracker.Hex(), Escrow: escrow.Hex(), GasLimit: 400_000}
}

// failedLog is a DeliveryFailed event of the tracker's, for a shipment.
func failedLog(shipment common.Hash) *evm.Log {
	return &evm.Log{
		Address: tracker.Bytes(),
		Topics:  [][]byte{DeliveryFailedTopic.Bytes(), shipment.Bytes()},
		Data:    common.RightPadBytes([]byte("address unknown"), 32),
	}
}

// chain is a mock of the EVM capability, with an escrow that answers refundablePayment with due at
// the finalized block (-3) and with dueNow at the latest one (-2), and refuses a read that doesn't
// name one of them. Its forwarder answers each report with reply. It records the reads and the
// reports written.
type chain struct {
	due, dueNow *big.Int
	reply       *evm.WriteReportReply
	writeErr    error
	reads       []*evm.CallContractRequest
	written     []*evm.WriteReportRequest
}

func (c *chain) install(t *testing.T) {
	t.Helper()
	mock, err := evmmock.NewClientCapability(evm.EthereumTestnetSepolia, t)
	if err != nil {
		t.Fatal(err)
	}
	mock.CallContract = func(_ context.Context, input *evm.CallContractRequest) (*evm.CallContractReply, error) {
		c.reads = append(c.reads, input)
		if !bytes.Equal(input.GetCall().GetTo(), escrow.Bytes()) {
			return nil, errors.New("only the escrow is read")
		}
		want := append(bytes.Clone(RefundablePaymentSelector), shipment.Bytes()...)
		if !bytes.Equal(input.GetCall().GetData(), want) {
			return nil, errors.New("only refundablePayment(shipment) is called")
		}
		var due *big.Int
		switch {
		case isBlock(input, -3):
			due = c.due
		case isBlock(input, -2):
			due = c.dueNow
		default:
			return nil, errors.New("the escrow is read at the finalized block or the latest, named")
		}
		return &evm.CallContractReply{Data: common.LeftPadBytes(due.Bytes(), 32)}, nil
	}
	mock.WriteReport = func(_ context.Context, input *evm.WriteReportRequest) (*evm.WriteReportReply, error) {
		c.written = append(c.written, input)
		return c.reply, c.writeErr
	}
}

// isBlock says whether a read names the block number given: -3 for finalized, -2 for latest.
func isBlock(input *evm.CallContractRequest, number int64) bool {
	return input.GetBlockNumber() != nil && proto.Equal(input.GetBlockNumber(), pb.NewBigIntFromInt(big.NewInt(number)))
}

func success() *evm.WriteReportReply {
	status := evm.ReceiverContractExecutionStatus_RECEIVER_CONTRACT_EXECUTION_STATUS_SUCCESS
	return &evm.WriteReportReply{
		TxStatus:                        evm.TxStatus_TX_STATUS_SUCCESS,
		ReceiverContractExecutionStatus: &status,
		TxHash:                          txHash.Bytes(),
	}
}

func refused() *evm.WriteReportReply {
	reply := success()
	status := evm.ReceiverContractExecutionStatus_RECEIVER_CONTRACT_EXECUTION_STATUS_REVERTED
	reply.ReceiverContractExecutionStatus = &status
	return reply
}

// A failed delivery whose payment is due a refund gets a report naming the payment and its
// shipment, written to the escrow with the configured gas.
func TestAFailedDeliveryIsRefunded(t *testing.T) {
	c := &chain{due: big.NewInt(7), dueNow: big.NewInt(7), reply: success()}
	c.install(t)
	runtime := testutils.NewRuntime(t, nil)

	outcome, err := onDeliveryFailed(testConfig(), runtime, failedLog(shipment))
	if err != nil {
		t.Fatal(err)
	}
	want := Outcome{Shipment: shipment.Hex(), Payment: "7", Refunded: true, TxHash: txHash.Hex()}
	if *outcome != want {
		t.Fatalf("outcome %+v, want %+v", *outcome, want)
	}
	if len(c.reads) != 1 || len(c.written) != 1 {
		t.Fatalf("%d reads and %d reports, want 1 of each", len(c.reads), len(c.written))
	}
	written := c.written[0]
	if !bytes.Equal(written.GetReceiver(), escrow.Bytes()) {
		t.Errorf("the report went to %x, not the escrow", written.GetReceiver())
	}
	if written.GetGasConfig().GetGasLimit() != 400_000 {
		t.Errorf("the report's gas limit is %d, not 400000", written.GetGasConfig().GetGasLimit())
	}
	raw := written.GetReport().GetRawReport()
	if len(raw) != cre.ReportMetadataHeaderLength+64 {
		t.Fatalf("the report is %d bytes, not a header and 64", len(raw))
	}
	id, named, err := DecodeRefund(raw[cre.ReportMetadataHeaderLength:])
	if err != nil || id.Int64() != 7 || named != shipment {
		t.Errorf("the report names payment %v and shipment %s (%v)", id, named.Hex(), err)
	}
}

// A shipment with nothing due a refund, because the escrow has no open payment for it, gets no
// report.
func TestAShipmentWithNothingDueIsSkipped(t *testing.T) {
	c := &chain{due: big.NewInt(0), dueNow: big.NewInt(0), reply: success()}
	c.install(t)
	outcome, err := onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), failedLog(shipment))
	if err != nil {
		t.Fatal(err)
	}
	if outcome.Refunded || outcome.Payment != "" || !strings.Contains(outcome.Skipped, "no open payment") {
		t.Errorf("outcome %+v", *outcome)
	}
	if len(c.written) != 0 {
		t.Error("a report was written")
	}
}

// A log removed by a reorganisation is skipped without reading the escrow.
func TestARemovedLogIsSkipped(t *testing.T) {
	c := &chain{due: big.NewInt(7), dueNow: big.NewInt(7), reply: success()}
	c.install(t)
	log := failedLog(shipment)
	log.Removed = true
	outcome, err := onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), log)
	if err != nil {
		t.Fatal(err)
	}
	if outcome.Refunded || !strings.Contains(outcome.Skipped, "reorganisation") {
		t.Errorf("outcome %+v", *outcome)
	}
	if len(c.reads)+len(c.written) != 0 {
		t.Error("the chain was used")
	}
}

// A log that isn't a DeliveryFailed event of the tracker's is an error, and nothing is read or
// written.
func TestALogThatIsntTheTrackersIsRefused(t *testing.T) {
	other := common.HexToAddress("0x000000000000000000000000000000000000dEaD")
	cases := map[string]func(*evm.Log){
		"another contract":  func(l *evm.Log) { l.Address = other.Bytes() },
		"another event":     func(l *evm.Log) { l.Topics[0] = common.HexToHash("0x01").Bytes() },
		"no shipment topic": func(l *evm.Log) { l.Topics = l.Topics[:1] },
		"an extra topic":    func(l *evm.Log) { l.Topics = append(l.Topics, shipment.Bytes()) },
		"a short topic":     func(l *evm.Log) { l.Topics[1] = l.Topics[1][1:] },
		"a zero shipment":   func(l *evm.Log) { l.Topics[1] = make([]byte, 32) },
	}
	for name, change := range cases {
		t.Run(name, func(t *testing.T) {
			c := &chain{due: big.NewInt(7), dueNow: big.NewInt(7), reply: success()}
			c.install(t)
			log := failedLog(shipment)
			change(log)
			if _, err := onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), log); err == nil {
				t.Fatal("no error")
			}
			if len(c.reads)+len(c.written) != 0 {
				t.Error("the chain was used")
			}
		})
	}
	if _, err := FailedShipment(tracker, nil); err == nil {
		t.Error("no error for no log")
	}
}

// A report the escrow refuses, because the payment was settled after the block the workflow
// read, is skipped once the escrow says nothing is due any more.
func TestAReportForAPaymentSettledMeanwhileIsSkipped(t *testing.T) {
	c := &chain{due: big.NewInt(7), dueNow: big.NewInt(0), reply: refused()}
	c.install(t)
	outcome, err := onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), failedLog(shipment))
	if err != nil {
		t.Fatal(err)
	}
	if outcome.Refunded || outcome.Payment != "7" || !strings.Contains(outcome.Skipped, "settled") {
		t.Errorf("outcome %+v", *outcome)
	}
	if len(c.reads) != 2 || !isBlock(c.reads[1], -2) {
		t.Error("the escrow wasn't read again at the latest block")
	}
}

// A reply that doesn't say whether the escrow took the report claims no refund. The escrow is
// read again at the latest block: a payment no longer due is skipped, and one still due is an error.
func TestAReplyThatDoesntSayWhetherTheEscrowTookTheReportClaimsNoRefund(t *testing.T) {
	unsaid := func() *evm.WriteReportReply {
		reply := success()
		reply.ReceiverContractExecutionStatus = nil
		return reply
	}
	t.Run("no longer due", func(t *testing.T) {
		c := &chain{due: big.NewInt(7), dueNow: big.NewInt(0), reply: unsaid()}
		c.install(t)
		outcome, err := onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), failedLog(shipment))
		if err != nil {
			t.Fatal(err)
		}
		if outcome.Refunded || outcome.Payment != "7" || outcome.TxHash != txHash.Hex() ||
			!strings.Contains(outcome.Skipped, "doesn't say") {
			t.Errorf("outcome %+v", *outcome)
		}
		if len(c.reads) != 2 || !isBlock(c.reads[1], -2) {
			t.Error("the escrow wasn't read again at the latest block")
		}
	})
	t.Run("still due", func(t *testing.T) {
		c := &chain{due: big.NewInt(7), dueNow: big.NewInt(7), reply: unsaid()}
		c.install(t)
		_, err := onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), failedLog(shipment))
		if err == nil || !strings.Contains(err.Error(), "doesn't say") || !strings.Contains(err.Error(), "still due") {
			t.Fatalf("error %v", err)
		}
	})
}

// The handler InitWorkflow registers takes a log as CRE delivers a trigger's payload, and its
// outcome is wrapped as CRE's runner wraps a result before sending it back, and unwraps the same.
func TestTheRegisteredHandlerTakesCREsPayloadAndItsOutcomeIsWrapped(t *testing.T) {
	c := &chain{due: big.NewInt(7), dueNow: big.NewInt(7), reply: success()}
	c.install(t)
	workflow, err := InitWorkflow(testConfig(), slog.Default(), nil)
	if err != nil {
		t.Fatal(err)
	}
	payload, err := anypb.New(failedLog(shipment))
	if err != nil {
		t.Fatal(err)
	}
	result, err := workflow[0].Callback()(testConfig(), testutils.NewRuntime(t, nil), payload)
	if err != nil {
		t.Fatal(err)
	}
	wrapped, err := values.Wrap(result)
	if err != nil {
		t.Fatalf("the outcome can't be wrapped as CRE wraps a result: %v", err)
	}
	sent, err := values.FromProto(values.Proto(wrapped))
	if err != nil {
		t.Fatal(err)
	}
	var got Outcome
	if err := sent.UnwrapTo(&got); err != nil {
		t.Fatal(err)
	}
	want := Outcome{Shipment: shipment.Hex(), Payment: "7", Refunded: true, TxHash: txHash.Hex()}
	if got != want {
		t.Errorf("the wrapped outcome is %+v, want %+v", got, want)
	}
	if len(c.written) != 1 {
		t.Errorf("%d reports, want 1", len(c.written))
	}
}

// A report the escrow refuses while the payment is still due is an error.
func TestAReportRefusedWhileStillDueIsAnError(t *testing.T) {
	c := &chain{due: big.NewInt(7), dueNow: big.NewInt(7), reply: refused()}
	c.install(t)
	_, err := onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), failedLog(shipment))
	if err == nil || !strings.Contains(err.Error(), "still due") {
		t.Fatalf("error %v", err)
	}
}

// A report whose transaction failed, or that couldn't be written, is an error.
func TestAFailedTransactionIsAnError(t *testing.T) {
	for _, status := range []evm.TxStatus{evm.TxStatus_TX_STATUS_FATAL, evm.TxStatus_TX_STATUS_REVERTED} {
		t.Run(status.String(), func(t *testing.T) {
			reply := success()
			reply.TxStatus = status
			message := "out of gas"
			reply.ErrorMessage = &message
			c := &chain{due: big.NewInt(7), dueNow: big.NewInt(7), reply: reply}
			c.install(t)
			_, err := onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), failedLog(shipment))
			if err == nil || !strings.Contains(err.Error(), "out of gas") {
				t.Fatalf("error %v", err)
			}
		})
	}
	t.Run("not written", func(t *testing.T) {
		c := &chain{due: big.NewInt(7), dueNow: big.NewInt(7), writeErr: errors.New("no route")}
		c.install(t)
		_, err := onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), failedLog(shipment))
		if err == nil || !strings.Contains(err.Error(), "writing the report") {
			t.Fatalf("error %v", err)
		}
	})
}

// An escrow that can't be read, or answers with something other than a number, is an error, and
// no report is written.
func TestAnEscrowThatCantBeReadIsAnError(t *testing.T) {
	t.Run("the read fails", func(t *testing.T) {
		mock, err := evmmock.NewClientCapability(evm.EthereumTestnetSepolia, t)
		if err != nil {
			t.Fatal(err)
		}
		mock.CallContract = func(context.Context, *evm.CallContractRequest) (*evm.CallContractReply, error) {
			return nil, errors.New("connection refused")
		}
		_, err = onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), failedLog(shipment))
		if err == nil || !strings.Contains(err.Error(), "refundablePayment") {
			t.Fatalf("error %v", err)
		}
	})
	t.Run("no contract there", func(t *testing.T) {
		mock, err := evmmock.NewClientCapability(evm.EthereumTestnetSepolia, t)
		if err != nil {
			t.Fatal(err)
		}
		mock.CallContract = func(context.Context, *evm.CallContractRequest) (*evm.CallContractReply, error) {
			return &evm.CallContractReply{}, nil
		}
		_, err = onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), failedLog(shipment))
		if err == nil || !strings.Contains(err.Error(), "0 bytes") {
			t.Fatalf("error %v", err)
		}
	})
}

// The workflow runs one handler, for the tracker's DeliveryFailed events, once finalized, on the
// configured chain.
func TestInitWorkflowWatchesTheTrackersFailures(t *testing.T) {
	workflow, err := InitWorkflow(testConfig(), slog.Default(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(workflow) != 1 {
		t.Fatalf("%d handlers, want 1", len(workflow))
	}
	if id := workflow[0].CapabilityID(); !strings.Contains(id, strconv.FormatUint(evm.EthereumTestnetSepolia, 10)) {
		t.Errorf("the trigger's capability %q isn't Sepolia's", id)
	}
	request := &evm.FilterLogTriggerRequest{}
	if err := workflow[0].TriggerCfg().UnmarshalTo(request); err != nil {
		t.Fatal(err)
	}
	if len(request.GetAddresses()) != 1 || !bytes.Equal(request.GetAddresses()[0], tracker.Bytes()) {
		t.Errorf("the trigger watches %x, not the tracker", request.GetAddresses())
	}
	topics := request.GetTopics()
	if len(topics) != 1 || len(topics[0].GetValues()) != 1 || !bytes.Equal(topics[0].GetValues()[0], DeliveryFailedTopic.Bytes()) {
		t.Errorf("the trigger's topics are %v, not DeliveryFailed's", topics)
	}
	if request.GetConfidence() != evm.ConfidenceLevel_CONFIDENCE_LEVEL_FINALIZED {
		t.Errorf("the trigger waits for %s, not finalized blocks", request.GetConfidence())
	}
}

// A config that names an unknown chain, an address that isn't one, the zero address, the same
// contract twice, or a gas limit out of bounds is refused.
func TestABadConfigIsRefused(t *testing.T) {
	cases := map[string]func(*Config){
		"an unknown chain":       func(c *Config) { c.ChainName = "no-such-chain" },
		"a tracker that isn't":   func(c *Config) { c.Tracker = "0x1234" },
		"an escrow that isn't":   func(c *Config) { c.Escrow = "escrow" },
		"a zero tracker":         func(c *Config) { c.Tracker = common.Address{}.Hex() },
		"a zero escrow":          func(c *Config) { c.Escrow = common.Address{}.Hex() },
		"the same contract":      func(c *Config) { c.Escrow = c.Tracker },
		"too little gas":         func(c *Config) { c.GasLimit = MinGasLimit - 1 },
		"too much gas":           func(c *Config) { c.GasLimit = MaxGasLimit + 1 },
		"no gas limit at all":    func(c *Config) { c.GasLimit = 0 },
		"no chain name":          func(c *Config) { c.ChainName = "" },
		"an address in the name": func(c *Config) { c.Tracker = "tracker.eth" },
	}
	for name, change := range cases {
		t.Run(name, func(t *testing.T) {
			config := testConfig()
			change(config)
			if _, err := InitWorkflow(config, slog.Default(), nil); err == nil {
				t.Fatal("no error")
			}
			if _, err := onDeliveryFailed(config, testutils.NewRuntime(t, nil), failedLog(shipment)); err == nil {
				t.Fatal("the handler ran")
			}
		})
	}
	if _, err := InitWorkflow(nil, slog.Default(), nil); err == nil {
		t.Error("no error for no config")
	}
	config := testConfig()
	config.GasLimit = MinGasLimit
	if _, err := config.check(); err != nil {
		t.Errorf("the least gas limit is refused: %v", err)
	}
	config.GasLimit = MaxGasLimit
	if _, err := config.check(); err != nil {
		t.Errorf("the greatest gas limit is refused: %v", err)
	}
}

// A refund's report is the payment's number and its shipment, 32 bytes each, and decodes back.
func TestARefundsReportEncodesAndDecodes(t *testing.T) {
	largest := new(big.Int).Sub(new(big.Int).Lsh(big.NewInt(1), 256), big.NewInt(1))
	for _, id := range []*big.Int{big.NewInt(0), big.NewInt(1), big.NewInt(1 << 40), largest} {
		payload := EncodeRefund(id, shipment)
		if len(payload) != 64 {
			t.Fatalf("%d bytes", len(payload))
		}
		got, named, err := DecodeRefund(payload)
		if err != nil || got.Cmp(id) != 0 || named != shipment {
			t.Errorf("%v decodes to %v, %s, %v", id, got, named.Hex(), err)
		}
	}
	for _, bad := range []*big.Int{big.NewInt(-1), new(big.Int).Add(largest, big.NewInt(1))} {
		func() {
			defer func() {
				if recover() == nil {
					t.Errorf("%v was encoded", bad)
				}
			}()
			EncodeRefund(bad, shipment)
		}()
	}
	if _, _, err := DecodeRefund(make([]byte, 65)); err == nil {
		t.Error("65 bytes decoded")
	}
}
