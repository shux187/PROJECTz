package main

import (
	"bytes"
	"context"
	"math/big"
	"testing"

	"github.com/ethereum/go-ethereum/common"
	"github.com/smartcontractkit/cre-sdk-go/capabilities/blockchain/evm"
	evmmock "github.com/smartcontractkit/cre-sdk-go/capabilities/blockchain/evm/mock"
	"github.com/smartcontractkit/cre-sdk-go/cre"
	"github.com/smartcontractkit/cre-sdk-go/cre/testutils"
)

// Every payment number and shipment encodes to 64 bytes and decodes back, and any 64 bytes decode
// to a number and shipment that encode back to them.
func FuzzRefundReport(f *testing.F) {
	f.Add([]byte{7}, shipment.Bytes())
	f.Add(bytes.Repeat([]byte{0xff}, 32), make([]byte, 32))
	f.Add([]byte{}, bytes.Repeat([]byte{0xab}, 32))
	f.Fuzz(func(t *testing.T, number, shipmentBytes []byte) {
		if len(number) > 32 {
			number = number[:32]
		}
		id := new(big.Int).SetBytes(number)
		named := common.BytesToHash(shipmentBytes)
		payload := EncodeRefund(id, named)
		gotID, gotShipment, err := DecodeRefund(payload)
		if err != nil || gotID.Cmp(id) != 0 || gotShipment != named {
			t.Fatalf("%v, %s decodes to %v, %s, %v", id, named.Hex(), gotID, gotShipment.Hex(), err)
		}
		raw := append(common.LeftPadBytes(number, 32), common.LeftPadBytes(shipmentBytes, 32)[:32]...)
		gotID, gotShipment, err = DecodeRefund(raw)
		if err != nil || !bytes.Equal(EncodeRefund(gotID, gotShipment), raw) {
			t.Fatalf("%x doesn't round-trip", raw)
		}
	})
}

// Whatever log the trigger hands the workflow, and whatever the escrow answers, the handler
// doesn't panic, and writes a report only for a DeliveryFailed event of the tracker's, not
// removed, for a shipment the escrow says is due a refund: a report naming that payment and
// shipment.
func FuzzOnDeliveryFailed(f *testing.F) {
	failed := failedLog(shipment)
	f.Add(failed.Address, DeliveryFailedTopic.Bytes(), shipment.Bytes(), uint8(2), false, uint64(7))
	f.Add(failed.Address, DeliveryFailedTopic.Bytes(), shipment.Bytes(), uint8(2), true, uint64(7))
	f.Add(failed.Address, DeliveryFailedTopic.Bytes(), shipment.Bytes(), uint8(2), false, uint64(0))
	f.Add(escrow.Bytes(), DeliveryFailedTopic.Bytes(), shipment.Bytes(), uint8(2), false, uint64(7))
	f.Add(failed.Address, []byte{1}, []byte{}, uint8(1), false, uint64(1))
	f.Fuzz(func(t *testing.T, address, topic0, topic1 []byte, topics uint8, removed bool, due uint64) {
		var written []*evm.WriteReportRequest
		var askedAbout []byte
		mock, err := evmmock.NewClientCapability(evm.EthereumTestnetSepolia, t)
		if err != nil {
			t.Fatal(err)
		}
		mock.CallContract = func(_ context.Context, input *evm.CallContractRequest) (*evm.CallContractReply, error) {
			askedAbout = input.GetCall().GetData()
			return &evm.CallContractReply{Data: common.LeftPadBytes(new(big.Int).SetUint64(due).Bytes(), 32)}, nil
		}
		mock.WriteReport = func(_ context.Context, input *evm.WriteReportRequest) (*evm.WriteReportReply, error) {
			written = append(written, input)
			return success(), nil
		}
		log := &evm.Log{Address: address, Removed: removed}
		for i, topic := range [][]byte{topic0, topic1, topic1} {
			if i < int(topics%4) {
				log.Topics = append(log.Topics, topic)
			}
		}

		outcome, err := onDeliveryFailed(testConfig(), testutils.NewRuntime(t, nil), log)
		named, valid := FailedShipment(tracker, log)
		if (valid == nil) != (err == nil) {
			t.Fatalf("the log is valid: %v, but the handler's error is %v", valid == nil, err)
		}
		if err != nil {
			if len(written) != 0 || askedAbout != nil {
				t.Fatal("the chain was used for a log that isn't the tracker's DeliveryFailed")
			}
			return
		}
		if removed || due == 0 {
			if len(written) != 0 || outcome.Refunded || outcome.Skipped == "" {
				t.Fatalf("a report was written for a removed log or a shipment with nothing due: %+v", outcome)
			}
			return
		}
		if len(written) != 1 || !outcome.Refunded {
			t.Fatalf("%d reports for a payment due a refund: %+v", len(written), outcome)
		}
		id, reported, err := DecodeRefund(written[0].GetReport().GetRawReport()[cre.ReportMetadataHeaderLength:])
		if err != nil || id.Uint64() != due || reported != named || !bytes.Equal(askedAbout[4:], named.Bytes()) {
			t.Fatalf("the report names payment %v and shipment %s, for payment %d and shipment %s",
				id, reported.Hex(), due, named.Hex())
		}
	})
}
