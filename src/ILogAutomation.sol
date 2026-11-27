// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title ILogAutomation
/// @notice The part of Chainlink Automation that watches logs.
interface ILogAutomation {
    struct Log {
        uint256 index;
        uint256 timestamp;
        bytes32 txHash;
        uint256 blockNumber;
        bytes32 blockHash;
        address source;
        bytes32[] topics;
        bytes data;
    }

    /// @notice Says whether a log needs acting on.
    function checkLog(Log calldata log, bytes memory checkData)
        external
        returns (bool upkeepNeeded, bytes memory performData);

    /// @notice Acts on it.
    function performUpkeep(bytes calldata performData) external;
}
