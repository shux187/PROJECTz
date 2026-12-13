// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title Target
/// @notice A contract for decisions to call: it counts each tag it's hit with, and when, and can be
/// set to fail.
contract Target {
    /// @notice Whether calls fail.
    bool public failing;
    /// @notice How many times each tag was hit.
    mapping(uint256 tag => uint256 count) public hits;
    /// @notice When each tag was last hit.
    mapping(uint256 tag => uint256 time) public hitAt;
    /// @notice The ether each tag brought.
    mapping(uint256 tag => uint256 amount) public paid;
    /// @notice How many hits there were in all.
    uint256 public total;

    /// @notice A call failed on purpose.
    error Failing(uint256 tag);

    /// @notice Sets whether calls fail.
    function setFailing(bool failing_) external {
        failing = failing_;
    }

    /// @notice Records a hit with a tag, or fails if set to.
    function hit(uint256 tag) external payable {
        if (failing) revert Failing(tag);
        ++hits[tag];
        hitAt[tag] = block.timestamp;
        paid[tag] += msg.value;
        ++total;
    }
}

/// @title Reenterer
/// @notice A target that calls back into the receiver while a decision runs.
contract Reenterer {
    /// @notice Calls a contract with the data given, and fails with what it returned if it fails.
    function call(address target, bytes calldata data) external {
        (bool ok, bytes memory reason) = target.call(data);
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(reason, 0x20), mload(reason))
            }
        }
    }
}

/// @title EtherRefuser
/// @notice Sends a decision, and refuses the ether returned to it.
contract EtherRefuser {
    /// @notice Sends a proposal's decision through a sender, paying what's given.
    function send(address sender, uint256 proposalId) external payable returns (bytes32 messageId) {
        (bool ok, bytes memory ret) =
            sender.call{value: msg.value}(abi.encodeWithSignature("sendDecision(uint256)", proposalId));
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(ret, 0x20), mload(ret))
            }
        }
        return abi.decode(ret, (bytes32));
    }
}
