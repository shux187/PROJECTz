// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @notice Builds reports as CRE's DON does: a 109-byte header, then the workflow's payload. The
/// header's layout is the one the CRE SDK's report parser reads: version (1 byte), execution ID
/// (32), timestamp (4), DON ID (4), DON config version (4), workflow ID (32), workflow name (10),
/// workflow owner (20) and report ID (2).
library Reports {
    /// @notice The workflow ID the tests use: CRE's is a hash of the workflow's binary and config.
    bytes32 internal constant WORKFLOW_ID = keccak256("p115 workflow, version 1");
    /// @notice The report ID the tests use.
    bytes2 internal constant REPORT_ID = 0x0001;

    /// @notice A refund's payload: the payment's number and its shipment.
    function refund(uint256 id, bytes32 shipment) internal pure returns (bytes memory) {
        return abi.encode(id, shipment);
    }

    /// @notice A report's header.
    function header(bytes32 executionId, bytes32 workflowId, bytes10 name, address owner, bytes2 reportId)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodePacked(
            uint8(1), executionId, uint32(1_765_500_000), uint32(1), uint32(1), workflowId, name, owner, reportId
        );
    }

    /// @notice A whole report, from the tests' workflow.
    function raw(bytes32 executionId, bytes10 name, address owner, bytes memory payload)
        internal
        pure
        returns (bytes memory)
    {
        return bytes.concat(header(executionId, WORKFLOW_ID, name, owner, REPORT_ID), payload);
    }

    /// @notice The metadata the forwarder passes the receiver: the header from the workflow's ID on.
    function metadata(bytes10 name, address owner) internal pure returns (bytes memory) {
        return abi.encodePacked(WORKFLOW_ID, name, owner, REPORT_ID);
    }
}
