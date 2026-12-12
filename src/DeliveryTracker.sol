// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IDeliveryTracker} from "./IDeliveryTracker.sol";

/// @title DeliveryTracker
/// @notice A carrier's record of its deliveries. The carrier records each shipment's outcome once,
/// delivered or failed with a reason, and the record never changes. Anyone can read it, and it
/// knows nothing of who does: escrows such as AutoRefund rely on its records, and CRE workflows
/// watch its events.
/// @dev A demo of a carrier's contract. The carrier, fixed when it's deployed, is the only address
/// that can record an outcome.
contract DeliveryTracker is IDeliveryTracker {
    /// @notice The only address that can record outcomes.
    address public immutable carrier;

    /// @notice Each shipment's outcome, as the carrier recorded it.
    mapping(bytes32 shipment => Status status) public statusOf;

    /// @notice The carrier can't be the zero address.
    error ZeroAddress();
    /// @notice Only the carrier can record an outcome.
    error NotCarrier(address caller);
    /// @notice A shipment's reference can't be zero.
    error ZeroShipment();
    /// @notice A shipment's outcome is recorded once, and never changes.
    error AlreadyRecorded(bytes32 shipment, Status status);

    /// @param carrier_ The only address that can record outcomes.
    constructor(address carrier_) {
        if (carrier_ == address(0)) revert ZeroAddress();
        carrier = carrier_;
    }

    /// @notice Records that a shipment was delivered.
    /// @param shipment The shipment's reference.
    function recordDelivered(bytes32 shipment) external {
        _checkUnrecorded(shipment);
        // statusOf records outcomes, not who may act, and the Delivered event below names the shipment.
        // forge-lint: disable-next-line(missing-events-access-control)
        statusOf[shipment] = Status.Delivered;
        emit Delivered(shipment);
    }

    /// @notice Records that a shipment couldn't be delivered.
    /// @param shipment The shipment's reference.
    /// @param reason Why, in the carrier's own short code.
    function recordFailed(bytes32 shipment, bytes32 reason) external {
        _checkUnrecorded(shipment);
        // statusOf records outcomes, not who may act, and the DeliveryFailed event below names the shipment.
        // forge-lint: disable-next-line(missing-events-access-control)
        statusOf[shipment] = Status.Failed;
        emit DeliveryFailed(shipment, reason);
    }

    /// @dev Checks that the carrier is the caller, and that the shipment has no outcome yet.
    function _checkUnrecorded(bytes32 shipment) private view {
        if (msg.sender != carrier) revert NotCarrier(msg.sender);
        if (shipment == bytes32(0)) revert ZeroShipment();
        Status recorded = statusOf[shipment];
        if (recorded != Status.Unknown) revert AlreadyRecorded(shipment, recorded);
    }
}
