// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title GovernanceReceiver
/// @notice The side where decisions are carried out.
/// @dev A skeleton: every function reverts until it's built.
contract GovernanceReceiver {
    /// @notice It isn't built yet.
    error NotBuilt();

    /// @notice Where a decision stands.
    enum Status {
        Unknown,
        Queued,
        Executed,
        Failed,
        Cancelled,
        Expired
    }

    /// @notice Takes a decision from the router, and queues it.
    function receiveDecision(
        bytes32,
        /* messageId */
        uint64,
        /* chain */
        address,
        /* sender */
        bytes calldata /* data */
    )
        external
    {
        revert NotBuilt();
    }

    /// @notice Carries a decision out, once its delay has passed.
    function execute(
        bytes32 /* messageId */
    )
        external
    {
        revert NotBuilt();
    }

    /// @notice Cancels a queued decision.
    function cancel(
        bytes32 /* messageId */
    )
        external
    {
        revert NotBuilt();
    }

    /// @notice Tries a failed decision again.
    function retry(
        bytes32 /* messageId */
    )
        external
    {
        revert NotBuilt();
    }
}
