// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title GovernanceSender
/// @notice The side where votes are held.
/// @dev A skeleton: every function reverts until it's built.
contract GovernanceSender {
    /// @notice It isn't built yet.
    error NotBuilt();

    /// @notice One call to make on the other chain.
    struct Action {
        address target;
        uint256 value;
        bytes data;
    }

    /// @notice Emitted when a decision is sent.
    event DecisionSent(bytes32 indexed messageId, uint256 indexed proposalId, uint64 chain);

    /// @notice Sends a passed proposal's actions.
    function sendDecision(
        uint256,
        /* proposalId */
        uint64,
        /* chain */
        Action[] calldata /* actions */
    )
        external
        payable
        returns (
            bytes32 /* messageId */
        )
    {
        revert NotBuilt();
    }
}
