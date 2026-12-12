// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IERC165} from "./IERC165.sol";

/// @title IReceiver
/// @notice What a contract implements to take reports from Chainlink CRE workflows, with the same
/// ABI as Chainlink's own. CRE's forwarder checks that a report carries enough signatures from the
/// DON that ran the workflow, then calls onReport with the report's metadata and the workflow's
/// payload. It first checks, with ERC-165, that the contract supports this interface.
interface IReceiver is IERC165 {
    /// @notice Takes a report from a workflow.
    /// @param metadata Who sent the report, as the forwarder slices it from the report's header:
    /// the workflow's ID (32 bytes), its encoded name (10), its owner (20) and the report's ID (2).
    /// The first 62 bytes are abi.encodePacked(workflowId, workflowName, workflowOwner).
    /// @param report The workflow's payload.
    function onReport(bytes calldata metadata, bytes calldata report) external;
}
