// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title IERC165
/// @notice ERC-165's interface detection. Chainlink's forwarder uses it to check that a contract
/// takes reports before it sends one any.
interface IERC165 {
    /// @notice Whether the contract implements an interface.
    /// @param interfaceId The interface's ERC-165 identifier.
    /// @return supported True if it does.
    function supportsInterface(bytes4 interfaceId) external view returns (bool supported);
}
