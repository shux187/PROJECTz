// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title MockCoordinator
/// @notice A coordinator for tests, which answers when it's told to.
/// @dev A skeleton: every function reverts until it's built.
contract MockCoordinator {
    /// @notice It isn't built yet.
    error NotBuilt();

    /// @notice Answers a request with a chosen word.
    function fulfill(
        uint256,
        /* requestId */
        uint256 /* word */
    )
        external
    {
        revert NotBuilt();
    }
}
