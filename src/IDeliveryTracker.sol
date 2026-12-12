// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title IDeliveryTracker
/// @notice A carrier's on-chain record of how its deliveries went. The carrier records each
/// shipment's outcome once, and it never changes.
interface IDeliveryTracker {
    /// @notice A shipment's outcome, which is Unknown until the carrier records one.
    enum Status {
        Unknown,
        Delivered,
        Failed
    }

    /// @notice Emitted when the carrier records that a shipment was delivered.
    /// @param shipment The shipment's reference.
    event Delivered(bytes32 indexed shipment);

    /// @notice Emitted when the carrier records that a shipment couldn't be delivered.
    /// @param shipment The shipment's reference.
    /// @param reason Why, in the carrier's own short code.
    event DeliveryFailed(bytes32 indexed shipment, bytes32 reason);

    /// @notice A shipment's outcome, as the carrier recorded it.
    /// @param shipment The shipment's reference.
    /// @return status Unknown, Delivered or Failed.
    function statusOf(bytes32 shipment) external view returns (Status status);
}
