//go:build e2e

package main

import (
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"math/big"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/ethereum/go-ethereum"
	"github.com/ethereum/go-ethereum/accounts/abi"
	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/common/hexutil"
	"github.com/ethereum/go-ethereum/core/types"
	"github.com/ethereum/go-ethereum/crypto"
	"github.com/ethereum/go-ethereum/ethclient"
	"github.com/ethereum/go-ethereum/rpc"
	"github.com/smartcontractkit/chainlink-protos/cre/go/sdk"
	"github.com/smartcontractkit/chainlink-protos/cre/go/values/pb"
	"github.com/smartcontractkit/cre-sdk-go/capabilities/blockchain/evm"
	evmmock "github.com/smartcontractkit/cre-sdk-go/capabilities/blockchain/evm/mock"
	"github.com/smartcontractkit/cre-sdk-go/cre/testutils"
	consensusmock "github.com/smartcontractkit/cre-sdk-go/internal_testing/capabilities/consensus/mock"
)

const (
	// e2eName is the workflow's name, as the escrow is told it.
	e2eName = "p115-auto-refund"
	// e2eTimestamp is the time in each report's header, as the DON would set it.
	e2eTimestamp = 1_765_500_000
)

// local is a local chain, anvil, whose accounts are unlocked, so transactions are sent with
// eth_sendTransaction, and no key is needed.
type local struct {
	t        *testing.T
	rpc      *rpc.Client
	eth      *ethclient.Client
	accounts []common.Address
}

// contract is a deployed contract, with its ABI from Foundry's build.
type contract struct {
	address common.Address
	abi     abi.ABI
}

// artifact reads a contract's ABI and creation code from Foundry's build in ../out.
func artifact(t *testing.T, file, name string) (abi.ABI, []byte) {
	t.Helper()
	data, err := os.ReadFile(fmt.Sprintf("../out/%s/%s.json", file, name))
	if err != nil {
		t.Fatalf("%v: run forge build first", err)
	}
	var built struct {
		ABI      json.RawMessage `json:"abi"`
		Bytecode struct {
			Object string `json:"object"`
		} `json:"bytecode"`
	}
	if err := json.Unmarshal(data, &built); err != nil {
		t.Fatal(err)
	}
	parsed, err := abi.JSON(strings.NewReader(string(built.ABI)))
	if err != nil {
		t.Fatal(err)
	}
	return parsed, hexutil.MustDecode(built.Bytecode.Object)
}

// send sends a transaction from an unlocked account, and returns its receipt, failing the test
// unless it succeeded.
func (l *local) send(from common.Address, to *common.Address, data []byte, value *big.Int, gas uint64) *types.Receipt {
	l.t.Helper()
	receipt, err := l.trySend(from, to, data, value, gas)
	if err != nil {
		l.t.Fatal(err)
	}
	if receipt.Status != types.ReceiptStatusSuccessful {
		l.t.Fatalf("transaction %s reverted", receipt.TxHash.Hex())
	}
	return receipt
}

// trySend sends a transaction from an unlocked account, and returns its receipt.
func (l *local) trySend(from common.Address, to *common.Address, data []byte, value *big.Int, gas uint64) (*types.Receipt, error) {
	tx := map[string]any{"from": from, "data": hexutil.Bytes(data)}
	if to != nil {
		tx["to"] = *to
	}
	if value != nil {
		tx["value"] = (*hexutil.Big)(value)
	}
	if gas != 0 {
		tx["gas"] = hexutil.Uint64(gas)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	var hash common.Hash
	if err := l.rpc.CallContext(ctx, &hash, "eth_sendTransaction", tx); err != nil {
		return nil, fmt.Errorf("sending: %w", err)
	}
	for {
		receipt, err := l.eth.TransactionReceipt(ctx, hash)
		if err == nil {
			return receipt, nil
		}
		if !errors.Is(err, ethereum.NotFound) {
			return nil, err
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
	}
}

// deploy deploys a contract built by Foundry.
func (l *local) deploy(from common.Address, file, name string, args ...any) *contract {
	l.t.Helper()
	parsed, code := artifact(l.t, file, name)
	encoded, err := parsed.Pack("", args...)
	if err != nil {
		l.t.Fatal(err)
	}
	receipt := l.send(from, nil, append(code, encoded...), nil, 0)
	return &contract{address: receipt.ContractAddress, abi: parsed}
}

// call sends a transaction calling a contract's method, failing the test unless it succeeded.
func (l *local) call(from common.Address, c *contract, value *big.Int, method string, args ...any) *types.Receipt {
	l.t.Helper()
	data, err := c.abi.Pack(method, args...)
	if err != nil {
		l.t.Fatal(err)
	}
	return l.send(from, &c.address, data, value, 0)
}

// read calls a contract's view at the latest block, and returns what it answered.
func (l *local) read(c *contract, method string, args ...any) []any {
	l.t.Helper()
	data, err := c.abi.Pack(method, args...)
	if err != nil {
		l.t.Fatal(err)
	}
	answer, err := l.eth.CallContract(context.Background(), ethereum.CallMsg{To: &c.address, Data: data}, nil)
	if err != nil {
		l.t.Fatal(err)
	}
	values, err := c.abi.Unpack(method, answer)
	if err != nil {
		l.t.Fatal(err)
	}
	return values
}

// payment is a payment as the escrow's paymentOf gives it. Its state is 1 when open, 2 when
// released and 3 when refunded.
type payment struct {
	Payer    common.Address
	Amount   *big.Int
	Payee    common.Address
	State    uint8
	Shipment [32]byte
}

// payment reads one of the escrow's payments.
func (l *local) payment(escrow *contract, id int64) *payment {
	l.t.Helper()
	return abi.ConvertType(l.read(escrow, "paymentOf", big.NewInt(id))[0], new(payment)).(*payment)
}

// header builds a report's 109-byte header as a CRE DON does.
func header(executionID common.Hash, owner common.Address) []byte {
	hash := sha256.Sum256([]byte(e2eName))
	h := []byte{1}
	h = append(h, executionID.Bytes()...)
	h = binary.BigEndian.AppendUint32(h, e2eTimestamp)
	h = binary.BigEndian.AppendUint32(h, 1) // the DON's ID
	h = binary.BigEndian.AppendUint32(h, 1) // its config's version
	h = append(h, crypto.Keccak256([]byte("p115 workflow, version 1"))...)
	h = append(h, []byte(hex.EncodeToString(hash[:])[:10])...)
	h = append(h, owner.Bytes()...)
	return append(h, 0x00, 0x01) // the report's ID
}

// TestEndToEnd runs the workflow's handler on a local chain, anvil, with the escrow, the carrier's
// tracker and the mock forwarder deployed there. The carrier records three failed deliveries: one
// whose payment is due a refund, one the payer already took a refund for, and one for a shipment
// that isn't the escrow's, and one delivery. For each DeliveryFailed event, once finalized, the
// handler reads the escrow and, where a refund is due, writes its report through the forwarder,
// signed as a CRE DON would sign it, here by no one, as the mock forwarder checks no signatures.
// Run by scripts/e2e.sh, which starts anvil and builds the contracts, with E2E_RPC set.
func TestEndToEnd(t *testing.T) {
	url := os.Getenv("E2E_RPC")
	if url == "" {
		t.Skip("E2E_RPC isn't set: run scripts/e2e.sh")
	}
	client, err := rpc.Dial(url)
	if err != nil {
		t.Fatal(err)
	}
	l := &local{t: t, rpc: client, eth: ethclient.NewClient(client)}
	if err := client.Call(&l.accounts, "eth_accounts"); err != nil || len(l.accounts) < 5 {
		t.Fatalf("anvil's accounts: %v, %v", l.accounts, err)
	}
	deployer, alice, bob, carrier, owner := l.accounts[0], l.accounts[1], l.accounts[2], l.accounts[3], l.accounts[4]

	tracker := l.deploy(deployer, "DeliveryTracker.sol", "DeliveryTracker", carrier)
	forwarder := l.deploy(deployer, "MockForwarder.sol", "MockForwarder")
	escrow := l.deploy(deployer, "AutoRefund.sol", "AutoRefund", forwarder.address, tracker.address, owner, e2eName)
	t.Logf("deployed the tracker at %s, the mock forwarder at %s and the escrow at %s",
		tracker.address.Hex(), forwarder.address.Hex(), escrow.address.Hex())

	prices := []*big.Int{big.NewInt(5e16), big.NewInt(3e16), big.NewInt(2e16)}
	var shipments []common.Hash
	for i, price := range prices {
		l.call(alice, escrow, price, "pay", bob)
		shipments = append(shipments, common.Hash(l.payment(escrow, int64(i+1)).Shipment))
	}
	reason := func(s string) [32]byte {
		var r [32]byte
		copy(r[:], s)
		return r
	}
	foreign := crypto.Keccak256Hash([]byte("a shipment of no payment of the escrow's"))
	l.call(carrier, tracker, nil, "recordFailed", shipments[0], reason("address unknown"))
	l.call(carrier, tracker, nil, "recordDelivered", shipments[1])
	l.call(carrier, tracker, nil, "recordFailed", shipments[2], reason("damaged"))
	l.call(alice, escrow, nil, "claimRefund", big.NewInt(3))
	l.call(carrier, tracker, nil, "recordFailed", foreign, reason("lost"))
	t.Log("alice paid bob for three parcels. The carrier recorded parcels 1 and 3 as failed, parcel 2 as " +
		"delivered, and a failure for a shipment of no payment of the escrow's. alice took parcel 3's refund herself.")

	// Anvil finalizes a block 64 blocks on, so these are mined for the events to be final.
	if err := client.Call(nil, "anvil_mine", hexutil.Uint64(70)); err != nil {
		t.Fatal(err)
	}
	logs, err := l.eth.FilterLogs(context.Background(), ethereum.FilterQuery{
		FromBlock: big.NewInt(0),
		Addresses: []common.Address{tracker.address},
		Topics:    [][]common.Hash{{DeliveryFailedTopic}},
	})
	if err != nil || len(logs) != 3 {
		t.Fatalf("%d DeliveryFailed events, want 3 (%v)", len(logs), err)
	}

	config := &Config{ChainName: "ethereum-testnet-sepolia", Tracker: tracker.address.Hex(),
		Escrow: escrow.address.Hex(), GasLimit: 400_000}
	before, _ := l.eth.BalanceAt(context.Background(), alice, nil)
	refunded := 0
	for i, log := range logs {
		t.Run(fmt.Sprintf("event %d", i+1), func(t *testing.T) {
			outcome := l.run(t, config, forwarder, owner, deployer, log, i)
			t.Logf("DeliveryFailed for shipment %s…: %s", log.Topics[1].Hex()[:10], describe(outcome))
			switch log.Topics[1] {
			case shipments[0]:
				if !outcome.Refunded || outcome.Payment != "1" {
					t.Fatalf("payment 1 wasn't refunded: %+v", outcome)
				}
				refunded++
			case shipments[2], foreign:
				if outcome.Refunded || outcome.Skipped == "" {
					t.Fatalf("a shipment with nothing due got a refund: %+v", outcome)
				}
			default:
				t.Fatalf("an event for shipment %s", log.Topics[1].Hex())
			}
		})
	}
	after, _ := l.eth.BalanceAt(context.Background(), alice, nil)
	if refunded != 1 || l.payment(escrow, 1).State != 3 || after.Cmp(new(big.Int).Add(before, prices[0])) != 0 {
		t.Fatalf("alice wasn't refunded parcel 1's price by the workflow: %d refunds, balance %v then %v", refunded, before, after)
	}
	if l.payment(escrow, 2).State != 1 || l.payment(escrow, 3).State != 3 {
		t.Fatal("the other payments aren't as they should be")
	}
	held, _ := l.eth.BalanceAt(context.Background(), escrow.address, nil)
	if held.Cmp(prices[1]) != 0 {
		t.Fatalf("the escrow holds %v, not parcel 2's price", held)
	}
	t.Logf("alice has parcel 1's price back, from the workflow, and parcel 3's, from her own claim. " +
		"The escrow holds parcel 2's price, for bob to claim.")
}

// run runs the workflow's handler on one log, with the EVM capability answered by the local
// chain, and the consensus capability building the report as a DON would.
func (l *local) run(t *testing.T, config *Config, forwarder *contract, owner, transmitter common.Address,
	log types.Log, index int) *Outcome {
	consensus, err := consensusmock.NewConsensusCapability(t)
	if err != nil {
		t.Fatal(err)
	}
	consensus.Report = func(_ context.Context, request *sdk.ReportRequest) (*sdk.ReportResponse, error) {
		executionID := crypto.Keccak256Hash([]byte(fmt.Sprintf("e2e execution %d", index)))
		return &sdk.ReportResponse{RawReport: append(header(executionID, owner), request.GetEncodedPayload()...)}, nil
	}
	chain, err := evmmock.NewClientCapability(evm.EthereumTestnetSepolia, t)
	if err != nil {
		t.Fatal(err)
	}
	chain.CallContract = func(ctx context.Context, input *evm.CallContractRequest) (*evm.CallContractReply, error) {
		to := common.BytesToAddress(input.GetCall().GetTo())
		var block *big.Int
		if input.GetBlockNumber() != nil {
			block = pb.NewIntFromBigInt(input.GetBlockNumber())
		}
		data, err := l.eth.CallContract(ctx, ethereum.CallMsg{To: &to, Data: input.GetCall().GetData()}, block)
		if err != nil {
			return nil, err
		}
		return &evm.CallContractReply{Data: data}, nil
	}
	chain.WriteReport = func(_ context.Context, input *evm.WriteReportRequest) (*evm.WriteReportReply, error) {
		data, err := forwarder.abi.Pack("report", common.BytesToAddress(input.GetReceiver()),
			input.GetReport().GetRawReport(), []byte{}, [][]byte{})
		if err != nil {
			return nil, err
		}
		receipt, err := l.trySend(transmitter, &forwarder.address, data, nil, input.GetGasConfig().GetGasLimit())
		if err != nil {
			return nil, err
		}
		reply := &evm.WriteReportReply{TxHash: receipt.TxHash.Bytes(), TxStatus: evm.TxStatus_TX_STATUS_REVERTED}
		if receipt.Status != types.ReceiptStatusSuccessful {
			return reply, nil
		}
		reply.TxStatus = evm.TxStatus_TX_STATUS_SUCCESS
		status := evm.ReceiverContractExecutionStatus_RECEIVER_CONTRACT_EXECUTION_STATUS_REVERTED
		for _, entry := range receipt.Logs {
			if entry.Address == forwarder.address && entry.Topics[0] == forwarder.abi.Events["ReportProcessed"].ID {
				values, err := forwarder.abi.Unpack("ReportProcessed", entry.Data)
				if err == nil && values[0].(bool) {
					status = evm.ReceiverContractExecutionStatus_RECEIVER_CONTRACT_EXECUTION_STATUS_SUCCESS
				}
			}
		}
		reply.ReceiverContractExecutionStatus = &status
		return reply, nil
	}

	topics := make([][]byte, len(log.Topics))
	for i, topic := range log.Topics {
		topics[i] = topic.Bytes()
	}
	outcome, err := onDeliveryFailed(config, testutils.NewRuntime(t, nil), &evm.Log{
		Address:     log.Address.Bytes(),
		Topics:      topics,
		Data:        log.Data,
		TxHash:      log.TxHash.Bytes(),
		BlockHash:   log.BlockHash.Bytes(),
		BlockNumber: pb.NewBigIntFromInt(new(big.Int).SetUint64(log.BlockNumber)),
		TxIndex:     toUint32(t, log.TxIndex),
		Index:       toUint32(t, log.Index),
		Removed:     log.Removed,
	})
	if err != nil {
		t.Fatal(err)
	}
	return outcome
}

// toUint32 converts a log's index, which fits in 32 bits on any real chain, failing the test if it
// doesn't.
func toUint32(t *testing.T, n uint) uint32 {
	t.Helper()
	if n <= math.MaxUint32 {
		return uint32(n)
	}
	t.Fatalf("index %d doesn't fit in 32 bits", n)
	return 0
}

// describe says what the workflow did, in a line.
func describe(o *Outcome) string {
	if o.Refunded {
		return fmt.Sprintf("refunded payment %s, in transaction %s…", o.Payment, o.TxHash[:10])
	}
	return "skipped: " + o.Skipped
}
