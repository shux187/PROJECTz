// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {AutoRefund} from "../src/AutoRefund.sol";
import {DeliveryTracker} from "../src/DeliveryTracker.sol";
import {IDeliveryTracker} from "../src/IDeliveryTracker.sol";
import {MockForwarder} from "./mocks/MockForwarder.sol";
import {Reports} from "./utils/Reports.sol";

/// @notice Checks the escrow, and the tests' report builder, against testdata/vectors.json, which
/// the workflow's Go tests check too: the encoded workflow name, the event's topic, the view's
/// selector, each refund's payload, and a whole report with its header. Then the vectors' own
/// report, delivered to an escrow at the vectors' address on Sepolia's chain ID, refunds its
/// payment, so the bytes the workflow sends are bytes the escrow takes.
contract VectorsTest is Test {
    string internal json;
    AutoRefund internal escrow;

    function setUp() public {
        json = vm.readFile("testdata/vectors.json");
        escrow = new AutoRefund(
            address(new MockForwarder()), new DeliveryTracker(address(this)), address(this), "any workflow"
        );
    }

    function _bytes(string memory key) internal view returns (bytes memory) {
        return vm.parseJsonBytes(json, key);
    }

    /// @notice The workflow's encoded name, the topic it filters on, the selector it reads and the
    /// workflow ID in the tests' reports are the vectors'.
    function test_theNameTopicSelectorAndWorkflowIdAreTheVectors() public view {
        bytes10 encoded = escrow.encodeWorkflowName(vm.parseJsonString(json, ".workflowName"));
        assertEq(abi.encodePacked(encoded), _bytes(".workflowNameEncoded"));
        assertEq(IDeliveryTracker.DeliveryFailed.selector, vm.parseJsonBytes32(json, ".deliveryFailedTopic"));
        assertEq(abi.encodePacked(AutoRefund.refundablePayment.selector), _bytes(".refundablePaymentSelector"));
        assertEq(Reports.WORKFLOW_ID, vm.parseJsonBytes32(json, ".workflowId"));
        assertEq(abi.encodePacked(Reports.REPORT_ID), _bytes(".reportId"));
    }

    /// @notice Each refund's payload is abi.encode(uint256 id, bytes32 shipment), as the escrow
    /// decodes it, up to the largest payment number.
    function test_eachRefundsPayloadIsTheVectors() public view {
        for (uint256 i = 0; i < 3; ++i) {
            string memory at = string.concat(".refunds[", vm.toString(i), "]");
            uint256 id = vm.parseJsonUint(json, string.concat(at, ".paymentId"));
            bytes32 shipment = vm.parseJsonBytes32(json, string.concat(at, ".shipment"));
            bytes memory payload = _bytes(string.concat(at, ".payload"));
            assertEq(Reports.refund(id, shipment), payload);
            assertEq(payload.length, 64);
            (uint256 decodedId, bytes32 decodedShipment) = abi.decode(payload, (uint256, bytes32));
            assertEq(decodedId, id);
            assertEq(decodedShipment, shipment);
        }
    }

    /// @notice A whole report, header and payload, and the metadata the forwarder slices from it,
    /// are built as the vectors say.
    function test_theReportAndItsMetadataAreTheVectors() public view {
        bytes10 encoded = bytes10(_bytes(".workflowNameEncoded"));
        address owner = vm.parseJsonAddress(json, ".workflowOwner");
        bytes memory raw = _bytes(".rawReport");
        bytes memory metadata = _bytes(".metadata");
        assertEq(
            Reports.raw(vm.parseJsonBytes32(json, ".executionId"), encoded, owner, _bytes(".refunds[0].payload")), raw
        );
        assertEq(Reports.metadata(encoded, owner), metadata);
        assertEq(metadata.length, 64);
        assertEq(this.slice(raw, 45, 109), metadata);
    }

    /// @notice The vectors' report refunds the vectors' first payment, at an escrow deployed at the
    /// vectors' address, on Sepolia's chain ID, so its shipments are the vectors' too.
    function test_theVectorsReportRefundsItsPayment() public {
        vm.chainId(vm.parseJsonUint(json, ".chainId"));
        address carrier = makeAddr("carrier");
        address payer = makeAddr("payer");
        DeliveryTracker tracker = new DeliveryTracker(carrier);
        MockForwarder forwarder = new MockForwarder();
        address at = vm.parseJsonAddress(json, ".escrow");
        deployCodeTo(
            "AutoRefund.sol:AutoRefund",
            abi.encode(
                address(forwarder),
                tracker,
                vm.parseJsonAddress(json, ".workflowOwner"),
                vm.parseJsonString(json, ".workflowName")
            ),
            at
        );
        AutoRefund vectorEscrow = AutoRefund(at);

        vm.deal(payer, 3 ether);
        vm.startPrank(payer);
        (, bytes32 first) = vectorEscrow.pay{value: 1 ether}(makeAddr("payee"));
        (, bytes32 second) = vectorEscrow.pay{value: 2 ether}(makeAddr("payee"));
        vm.stopPrank();
        assertEq(first, vm.parseJsonBytes32(json, ".refunds[0].shipment"));
        assertEq(second, vm.parseJsonBytes32(json, ".refunds[1].shipment"));

        vm.prank(carrier);
        tracker.recordFailed(first, "lost");
        forwarder.report(at, _bytes(".rawReport"), "", new bytes[](0));
        assertEq(uint8(vectorEscrow.paymentOf(1).state), uint8(AutoRefund.State.Refunded));
        assertEq(uint8(vectorEscrow.paymentOf(2).state), uint8(AutoRefund.State.Open));
        assertEq(payer.balance, 1 ether);
        assertEq(at.balance, 2 ether);
    }

    /// @dev Slices a byte array: external, so calldata slicing can do it.
    function slice(bytes calldata data, uint256 start, uint256 end) external pure returns (bytes memory) {
        return data[start:end];
    }
}
