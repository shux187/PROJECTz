// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title IRandomness
/// @notice What the raffle asks of a randomness coordinator.
interface IRandomness {
    /// @notice Asks for random words.
    function requestRandomWords(uint32 count) external returns (uint256 requestId);
}
