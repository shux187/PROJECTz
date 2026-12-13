// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @notice One call for the receiver to make on its chain: the contract it calls, the ether it sends
/// with the call, and the call's data.
struct Action {
    address target;
    uint256 value;
    bytes data;
}

/// @dev The most actions one proposal may hold.
uint256 constant MAX_ACTIONS = 8;

/// @dev The longest a proposal's encoded actions may be, in bytes, so a decision always fits in the
/// gas the sender gives the receiver.
uint256 constant MAX_PAYLOAD = 4096;
