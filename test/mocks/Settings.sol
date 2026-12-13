// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title Settings
/// @notice A contract the governance owns on the far chain, with one setting only its owner changes.
contract Settings {
    /// @notice Who may change the setting: the GovernanceReceiver.
    address public immutable owner;
    /// @notice The setting, a rate in basis points.
    uint256 public rate;

    /// @notice The caller isn't the owner.
    error NotOwner(address caller);

    constructor(address owner_) {
        owner = owner_;
    }

    /// @notice Sets the rate.
    function setRate(uint256 rate_) external {
        if (msg.sender != owner) revert NotOwner(msg.sender);
        rate = rate_;
    }
}
