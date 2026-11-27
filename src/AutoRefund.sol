// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {ILogAutomation} from "./ILogAutomation.sol";

/// @title AutoRefund
/// @notice Payments that refund themselves when delivery fails.
/// @dev A skeleton: every function reverts until it's built.
contract AutoRefund {
    /// @notice It isn't built yet.
    error NotBuilt();

    /// @notice A payment being held.
    struct Payment {
        address payer;
        address payee;
        uint96 amount;
        bool settled;
    }

    /// @notice Emitted when a delivery fails.
    event DeliveryFailed(uint256 indexed paymentId, bytes32 reason);
    /// @notice Emitted when a payment is refunded.
    event Refunded(uint256 indexed paymentId, address indexed payer, uint256 amount);

    /// @notice Holds a payment.
    function pay(
        address /* payee */
    )
        external
        payable
        returns (
            uint256 /* paymentId */
        )
    {
        revert NotBuilt();
    }

    /// @notice Releases a payment to its payee.
    function confirmDelivery(
        uint256 /* paymentId */
    )
        external
    {
        revert NotBuilt();
    }

    /// @notice Reports that delivery failed, which triggers the refund.
    function reportFailure(
        uint256,
        /* paymentId */
        bytes32 /* reason */
    )
        external
    {
        revert NotBuilt();
    }

    /// @notice Says whether a log needs a refund.
    function checkLog(
        ILogAutomation.Log calldata,
        /* log */
        bytes calldata /* checkData */
    )
        external
        view
        returns (bool, bytes memory)
    {
        revert NotBuilt();
    }

    /// @notice Refunds a payment, once.
    function performUpkeep(
        bytes calldata /* performData */
    )
        external
    {
        revert NotBuilt();
    }
}
