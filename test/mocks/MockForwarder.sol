// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IERC165} from "../../src/IERC165.sol";
import {IReceiver} from "../../src/IReceiver.sol";

/// @title MockForwarder
/// @notice A stand-in for Chainlink's KeystoneForwarder 1.0.0, for the tests and the demo. Like
/// CRE's own MockKeystoneForwarder, it checks no signatures and no DON configuration, so anyone
/// can deliver any report: it is only for tests. Past that, it routes a report as the real
/// forwarder does (smartcontractkit/chainlink-evm, contracts/cre/src/v1/KeystoneForwarder.sol):
/// the same report() ABI, header slicing and transmission IDs; the same gas floor, and the same
/// gas kept back; the same ERC-165 checks of the receiver; and the same record of each attempt.
/// A report that reached its receiver can't be sent again, and nor can one sent to a contract
/// that doesn't take reports. One whose call to the receiver reverted can.
contract MockForwarder {
    /// @notice What became of a report sent to a receiver.
    enum TransmissionState {
        NOT_ATTEMPTED,
        SUCCEEDED,
        INVALID_RECEIVER,
        FAILED
    }

    /// @notice A report's transmission to a receiver, as getTransmissionInfo gives it.
    struct TransmissionInfo {
        bytes32 transmissionId;
        TransmissionState state;
        address transmitter;
        bool invalidReceiver;
        bool success;
        uint80 gasLimit;
    }

    /// @dev A transmission's record, packed in one slot, so that writing `success` after the
    /// receiver's call is a cheap write to a warm slot.
    struct Transmission {
        address transmitter;
        bool invalidReceiver;
        bool success;
        uint80 gasLimit;
    }

    /// @notice A raw report's header: version (1 byte), execution ID (32), timestamp (4), DON ID
    /// (4), DON config version (4), workflow ID (32), workflow name (10), workflow owner (20) and
    /// report ID (2). The workflow's payload follows it.
    uint256 public constant METADATA_LENGTH = 109;
    /// @notice Where the metadata the receiver gets starts in the header: at the workflow's ID.
    uint256 public constant FORWARDER_METADATA_LENGTH = 45;

    /// @dev The real forwarder's gas rules. Gas kept back from the receiver's call, to record
    /// its outcome.
    uint256 internal constant INTERNAL_GAS_REQUIREMENTS_AFTER_REPORT = 5000;
    /// @dev Gas for recording the transmission and the other checks.
    uint256 internal constant INTERNAL_GAS_REQUIREMENTS = 25_000 + INTERNAL_GAS_REQUIREMENTS_AFTER_REPORT;
    /// @dev The least gas a transmission may have, past INTERNAL_GAS_REQUIREMENTS: room for three
    /// supportsInterface calls of 30,000 gas each, and at least 10,000 for the receiver.
    uint256 internal constant MINIMUM_GAS_LIMIT = INTERNAL_GAS_REQUIREMENTS + 30_000 * 3 + 10_000;
    /// @dev Gas for each supportsInterface call, as in OpenZeppelin's ERC165Checker.
    uint256 private constant _ERC165_GAS = 30_000;
    /// @dev The interface ID no ERC-165 contract may claim.
    bytes4 private constant _INTERFACE_ID_INVALID = 0xffffffff;

    mapping(bytes32 transmissionId => Transmission transmission) internal s_transmissions;

    /// @notice Emitted for each report routed, with whether the receiver took it.
    event ReportProcessed(
        address indexed receiver, bytes32 indexed workflowExecutionId, bytes2 indexed reportId, bool result
    );

    /// @notice The report is shorter than its header.
    error InvalidReport();
    /// @notice route() was called by something other than this forwarder.
    error UnauthorizedForwarder();
    /// @notice The transmission had too little gas to be routed.
    error InsufficientGasForRouting(bytes32 transmissionId);
    /// @notice The report already reached this receiver, or the receiver doesn't take reports.
    error AlreadyAttempted(bytes32 transmissionId);

    /// @notice Delivers a report to a receiver. It doesn't revert if the receiver does, but
    /// records that the attempt failed, so the report can be sent again.
    /// @param receiver The contract the report is for.
    /// @param rawReport The report: its 109-byte header, then the workflow's payload.
    function report(
        address receiver,
        bytes calldata rawReport,
        bytes calldata, /* reportContext */
        bytes[] calldata /* signatures */
    )
        external
    {
        if (rawReport.length < METADATA_LENGTH) revert InvalidReport();
        bytes32 workflowExecutionId = bytes32(rawReport[1:33]);
        bytes2 reportId = bytes2(rawReport[107:109]);
        bool success = this.route(
            getTransmissionId(receiver, workflowExecutionId, reportId),
            msg.sender,
            receiver,
            rawReport[FORWARDER_METADATA_LENGTH:METADATA_LENGTH],
            rawReport[METADATA_LENGTH:]
        );
        emit ReportProcessed(receiver, workflowExecutionId, reportId, success);
    }

    /// @notice Routes a report to its receiver: only this forwarder may call it.
    /// @return success Whether the receiver took the report.
    function route(
        bytes32 transmissionId,
        address transmitter,
        address receiver,
        bytes calldata metadata,
        bytes calldata validatedReport
    ) external returns (bool success) {
        if (msg.sender != address(this)) revert UnauthorizedForwarder();
        uint256 gasLimit = gasleft() - INTERNAL_GAS_REQUIREMENTS;
        if (gasLimit < MINIMUM_GAS_LIMIT) revert InsufficientGasForRouting(transmissionId);

        Transmission memory transmission = s_transmissions[transmissionId];
        if (transmission.success || transmission.invalidReceiver) revert AlreadyAttempted(transmissionId);
        s_transmissions[transmissionId].transmitter = transmitter;
        // casting to uint80 is safe: no chain's block gas limit comes near 2^80
        // forge-lint: disable-next-line(unsafe-typecast)
        s_transmissions[transmissionId].gasLimit = uint80(gasLimit);

        if (!_takesReports(receiver)) {
            s_transmissions[transmissionId].invalidReceiver = true;
            return false;
        }

        bytes memory payload = abi.encodeCall(IReceiver.onReport, (metadata, validatedReport));
        uint256 remainingGas = gasleft() - INTERNAL_GAS_REQUIREMENTS_AFTER_REPORT;
        assembly ("memory-safe") {
            // The receiver gets all but the gas kept back, and its return data is ignored.
            success := call(remainingGas, receiver, 0, add(payload, 0x20), mload(payload), 0, 0)
        }
        if (success) s_transmissions[transmissionId].success = true;
    }

    /// @notice A report's transmission ID: its receiver, execution ID and report ID.
    function getTransmissionId(address receiver, bytes32 workflowExecutionId, bytes2 reportId)
        public
        pure
        returns (bytes32)
    {
        return keccak256(bytes.concat(bytes20(uint160(receiver)), workflowExecutionId, reportId));
    }

    /// @notice What became of a report sent to a receiver.
    function getTransmissionInfo(address receiver, bytes32 workflowExecutionId, bytes2 reportId)
        external
        view
        returns (TransmissionInfo memory info)
    {
        bytes32 transmissionId = getTransmissionId(receiver, workflowExecutionId, reportId);
        Transmission memory transmission = s_transmissions[transmissionId];
        TransmissionState state;
        if (transmission.transmitter == address(0)) state = TransmissionState.NOT_ATTEMPTED;
        else if (transmission.invalidReceiver) state = TransmissionState.INVALID_RECEIVER;
        else state = transmission.success ? TransmissionState.SUCCEEDED : TransmissionState.FAILED;
        info = TransmissionInfo({
            transmissionId: transmissionId,
            state: state,
            transmitter: transmission.transmitter,
            invalidReceiver: transmission.invalidReceiver,
            success: transmission.success,
            gasLimit: transmission.gasLimit
        });
    }

    /// @notice Who last sent a report to a receiver, or zero if nobody has.
    function getTransmitter(address receiver, bytes32 workflowExecutionId, bytes2 reportId)
        external
        view
        returns (address)
    {
        return s_transmissions[getTransmissionId(receiver, workflowExecutionId, reportId)].transmitter;
    }

    /// @dev Whether the receiver implements ERC-165 and says it takes reports, checked as
    /// OpenZeppelin's ERC165Checker.supportsInterface checks.
    function _takesReports(address receiver) private view returns (bool) {
        return _supports(receiver, type(IERC165).interfaceId) && !_supports(receiver, _INTERFACE_ID_INVALID)
            && _supports(receiver, type(IReceiver).interfaceId);
    }

    /// @dev Whether a supportsInterface call with 30,000 gas answers true.
    function _supports(address account, bytes4 interfaceId) private view returns (bool) {
        bytes memory params = abi.encodeCall(IERC165.supportsInterface, (interfaceId));
        bool ok;
        uint256 size;
        uint256 value;
        assembly ("memory-safe") {
            ok := staticcall(_ERC165_GAS, account, add(params, 0x20), mload(params), 0x00, 0x20)
            size := returndatasize()
            value := mload(0x00)
        }
        return ok && size >= 0x20 && value > 0;
    }
}
