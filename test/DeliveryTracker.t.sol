// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {DeliveryTracker} from "../src/DeliveryTracker.sol";
import {IDeliveryTracker} from "../src/IDeliveryTracker.sol";

/// @notice The carrier's tracker: only the carrier records, each outcome once, and the event the
/// workflow watches has the topic it expects.
contract DeliveryTrackerTest is Test {
    address internal carrier = makeAddr("carrier");
    DeliveryTracker internal tracker;

    function setUp() public {
        tracker = new DeliveryTracker(carrier);
    }

    /// @notice The carrier records each shipment's outcome once, with its event, and it never
    /// changes.
    function test_theCarrierRecordsEachOutcomeOnce() public {
        bytes32 delivered = keccak256("delivered");
        bytes32 failed = keccak256("failed");
        vm.startPrank(carrier);
        vm.expectEmit(address(tracker));
        emit IDeliveryTracker.Delivered(delivered);
        tracker.recordDelivered(delivered);
        vm.expectEmit(address(tracker));
        emit IDeliveryTracker.DeliveryFailed(failed, "damaged");
        tracker.recordFailed(failed, "damaged");

        vm.expectRevert(
            abi.encodeWithSelector(
                DeliveryTracker.AlreadyRecorded.selector, delivered, IDeliveryTracker.Status.Delivered
            )
        );
        tracker.recordFailed(delivered, "late");
        vm.expectRevert(
            abi.encodeWithSelector(DeliveryTracker.AlreadyRecorded.selector, failed, IDeliveryTracker.Status.Failed)
        );
        tracker.recordDelivered(failed);
        vm.expectRevert(
            abi.encodeWithSelector(DeliveryTracker.AlreadyRecorded.selector, failed, IDeliveryTracker.Status.Failed)
        );
        tracker.recordFailed(failed, "again");
        vm.stopPrank();

        assertEq(uint8(tracker.statusOf(delivered)), uint8(IDeliveryTracker.Status.Delivered));
        assertEq(uint8(tracker.statusOf(failed)), uint8(IDeliveryTracker.Status.Failed));
        assertEq(uint8(tracker.statusOf(keccak256("unknown"))), uint8(IDeliveryTracker.Status.Unknown));
    }

    /// @notice Nobody but the carrier can record an outcome.
    function testFuzz_onlyTheCarrierCanRecord(address caller, bytes32 shipment) public {
        vm.assume(caller != carrier && shipment != bytes32(0));
        vm.startPrank(caller);
        vm.expectRevert(abi.encodeWithSelector(DeliveryTracker.NotCarrier.selector, caller));
        tracker.recordDelivered(shipment);
        vm.expectRevert(abi.encodeWithSelector(DeliveryTracker.NotCarrier.selector, caller));
        tracker.recordFailed(shipment, "forged");
        vm.stopPrank();
        assertEq(uint8(tracker.statusOf(shipment)), uint8(IDeliveryTracker.Status.Unknown));
    }

    /// @notice A shipment's reference can't be zero, and the tracker needs a carrier.
    function test_aShipmentNeedsAReferenceAndTheTrackerACarrier() public {
        vm.startPrank(carrier);
        vm.expectRevert(DeliveryTracker.ZeroShipment.selector);
        tracker.recordDelivered(bytes32(0));
        vm.expectRevert(DeliveryTracker.ZeroShipment.selector);
        tracker.recordFailed(bytes32(0), "none");
        vm.stopPrank();
        vm.expectRevert(DeliveryTracker.ZeroAddress.selector);
        new DeliveryTracker(address(0));
        assertEq(tracker.carrier(), carrier);
    }

    /// @notice The event the workflow watches has the topic the workflow filters on.
    function test_theFailureEventsTopicIsTheWorkflows() public pure {
        assertEq(IDeliveryTracker.DeliveryFailed.selector, keccak256("DeliveryFailed(bytes32,bytes32)"));
        assertEq(
            IDeliveryTracker.DeliveryFailed.selector, 0xf6d57dbeba9a7e2ce77acbd5eb34259dfd382b20db67c5a3b9f70ad49339b4e9
        );
    }
}
