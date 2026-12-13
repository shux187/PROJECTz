// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import {IAny2EVMMessageReceiver} from "../../src/vendor/ccip/interfaces/IAny2EVMMessageReceiver.sol";
import {IRouterClient} from "../../src/vendor/ccip/interfaces/IRouterClient.sol";
import {Client} from "../../src/vendor/ccip/libraries/Client.sol";

/// @title MockRouter
/// @notice A stand-in for CCIP on one chain, for the tests and the demo: its router, and the ramps
/// that carry its messages. Written from scratch, it follows CCIP's Router 1.2.0 as its source and
/// CCIP's documentation describe it. Sending: a chain without a lane is refused, the fee is paid in
/// the native token, at least as much as getFee quotes, and anything paid over it is kept. Receiving:
/// a message waits on the destination chain's router until it's executed, which anyone can do, as
/// CCIP's manual execution allows. The receiver is called only if it has code and says through
/// ERC-165 that it's a CCIP receiver, with exactly the message's gas limit, and nothing it returns
/// is copied. A message that ran is SUCCESS, which is final, or FAILURE, which can be executed
/// again. There are no verifiers, and no tokens move with messages: it's only for tests.
contract MockRouter is IRouterClient {
    /// @notice Where a message stands on its destination chain, as CCIP's OffRamp records it.
    enum State {
        UNTOUCHED,
        IN_PROGRESS,
        SUCCESS,
        FAILURE
    }

    /// @notice A message waiting on, or run on, this chain.
    struct Inbound {
        uint64 sourceChainSelector;
        address receiver;
        uint256 gasLimit;
        State state;
        bytes sender;
        bytes data;
    }

    /// @notice The gas a receiver gets when a message names none, as CCIP's default.
    uint256 public constant DEFAULT_GAS_LIMIT = 200_000;
    /// @dev Gas kept back for the work around the receiver's call, as CCIP's exact-gas check does.
    uint256 private constant _GAS_FOR_CALL_EXACT_CHECK = 5_000;

    /// @notice This chain's CCIP selector.
    uint64 public immutable selector;
    /// @notice The flat native fee a message costs.
    uint256 public fee;
    /// @notice Each destination's router, by its selector.
    mapping(uint64 chain => MockRouter router) public remotes;
    /// @notice Messages sent from this chain, which number their IDs.
    uint256 public sent;
    /// @notice The messages waiting on, or run on, this chain.
    mapping(bytes32 messageId => Inbound message) internal _inbound;
    /// @notice The IDs of the messages that arrived on this chain, in order.
    bytes32[] public arrivals;

    /// @notice Emitted when a message is sent from this chain.
    event MessageSent(bytes32 indexed messageId, uint64 indexed destChainSelector, address indexed sender);
    /// @notice Emitted when a message runs on this chain, with its new state.
    event ExecutionStateChanged(bytes32 indexed messageId, State state, bytes returnData);

    /// @notice The fee isn't paid in the native token.
    error UnsupportedFeeToken(address feeToken);
    /// @notice The mock carries no tokens.
    error TokensNotSupported();
    /// @notice The extra arguments aren't a gas limit the mock reads.
    error UnsupportedExtraArgs(bytes extraArgs);
    /// @notice The receiver isn't one address.
    error InvalidReceiver(bytes receiver);
    /// @notice Only a router of a lane can hand this router a message.
    error NotARemote(address caller);
    /// @notice The message isn't waiting here, or has already succeeded.
    error NotExecutable(bytes32 messageId, State state);
    /// @notice The transaction doesn't have the gas to give the receiver its limit.
    error NotEnoughGasForCall(uint256 gasLimit, uint256 gasLeft);

    /// @param selector_ This chain's CCIP selector.
    /// @param fee_ The native fee a message costs.
    constructor(uint64 selector_, uint256 fee_) {
        selector = selector_;
        fee = fee_;
    }

    /// @notice Opens a lane to another chain's router, in this direction.
    function setRemote(uint64 chain, MockRouter router) external {
        remotes[chain] = router;
    }

    /// @notice Changes the fee.
    function setFee(uint256 fee_) external {
        fee = fee_;
    }

    // ---------------------------------------------------------------------------------------------
    // The router's client interface
    // ---------------------------------------------------------------------------------------------

    /// @inheritdoc IRouterClient
    function isChainSupported(uint64 destChainSelector) external view returns (bool) {
        return address(remotes[destChainSelector]) != address(0);
    }

    /// @inheritdoc IRouterClient
    function getFee(uint64 destinationChainSelector, Client.EVM2AnyMessage memory) external view returns (uint256) {
        if (address(remotes[destinationChainSelector]) == address(0)) {
            revert UnsupportedDestinationChain(destinationChainSelector);
        }
        return fee;
    }

    /// @inheritdoc IRouterClient
    function ccipSend(uint64 destinationChainSelector, Client.EVM2AnyMessage calldata message)
        external
        payable
        returns (bytes32 messageId)
    {
        MockRouter remote = remotes[destinationChainSelector];
        if (address(remote) == address(0)) revert UnsupportedDestinationChain(destinationChainSelector);
        if (message.feeToken != address(0)) revert UnsupportedFeeToken(message.feeToken);
        if (msg.value < fee) revert InsufficientFeeTokenAmount();
        if (message.tokenAmounts.length != 0) revert TokensNotSupported();
        if (message.receiver.length != 32) revert InvalidReceiver(message.receiver);
        address receiver = abi.decode(message.receiver, (address));
        messageId = keccak256(abi.encode(selector, destinationChainSelector, ++sent, msg.sender, message));
        remote.arrive(messageId, receiver, abi.encode(msg.sender), message.data, gasLimitOf(message.extraArgs));
        emit MessageSent(messageId, destinationChainSelector, msg.sender);
    }

    // ---------------------------------------------------------------------------------------------
    // The destination side
    // ---------------------------------------------------------------------------------------------

    /// @notice Takes a message sent to this chain, from a router of one of its lanes.
    function arrive(bytes32 messageId, address receiver, bytes calldata sender, bytes calldata data, uint256 gasLimit)
        external
    {
        uint64 source = MockRouter(msg.sender).selector();
        if (address(remotes[source]) != msg.sender) revert NotARemote(msg.sender);
        _inbound[messageId] = Inbound({
            sourceChainSelector: source,
            receiver: receiver,
            gasLimit: gasLimit,
            state: State.UNTOUCHED,
            sender: sender,
            data: data
        });
        arrivals.push(messageId);
    }

    /// @notice Runs a message that's waiting, or failed, with its own gas limit.
    function execute(bytes32 messageId) external returns (bool success) {
        return _execute(messageId, 0);
    }

    /// @notice Runs a message with more gas than its limit, as CCIP's manual execution allows.
    function executeWithGas(bytes32 messageId, uint256 gasLimitOverride) external returns (bool success) {
        return _execute(messageId, gasLimitOverride);
    }

    /// @notice A message's state on this chain.
    function stateOf(bytes32 messageId) external view returns (State) {
        return _inbound[messageId].state;
    }

    /// @notice How many messages have arrived on this chain.
    function arrivalCount() external view returns (uint256) {
        return arrivals.length;
    }

    /// @notice The message CCIP would hand its receiver.
    function messageOf(bytes32 messageId) public view returns (Client.Any2EVMMessage memory) {
        Inbound storage inbound = _inbound[messageId];
        return Client.Any2EVMMessage({
            messageId: messageId,
            sourceChainSelector: inbound.sourceChainSelector,
            sender: inbound.sender,
            data: inbound.data,
            destTokenAmounts: new Client.EVMTokenAmount[](0)
        });
    }

    /// @notice The gas limit a message's extra arguments give its receiver: CCIP's default if there
    /// are none, or the limit in its GenericExtraArgsV2 or EVMExtraArgsV1.
    function gasLimitOf(bytes calldata extraArgs) public pure returns (uint256) {
        if (extraArgs.length == 0) return DEFAULT_GAS_LIMIT;
        bytes4 tag = bytes4(extraArgs[:4]);
        if (tag == Client.GENERIC_EXTRA_ARGS_V2_TAG) {
            return abi.decode(extraArgs[4:], (Client.GenericExtraArgsV2)).gasLimit;
        }
        if (tag == Client.EVM_EXTRA_ARGS_V1_TAG) return abi.decode(extraArgs[4:], (Client.EVMExtraArgsV1)).gasLimit;
        revert UnsupportedExtraArgs(extraArgs);
    }

    function _execute(bytes32 messageId, uint256 gasLimitOverride) private returns (bool success) {
        Inbound storage inbound = _inbound[messageId];
        State state = inbound.state;
        bool waiting = inbound.receiver != address(0) && (state == State.UNTOUCHED || state == State.FAILURE);
        if (!waiting) revert NotExecutable(messageId, state);
        inbound.state = State.IN_PROGRESS;
        uint256 gasLimit = gasLimitOverride > inbound.gasLimit ? gasLimitOverride : inbound.gasLimit;
        bytes memory returnData;
        if (_isReceiver(inbound.receiver)) {
            bytes memory payload = abi.encodeCall(IAny2EVMMessageReceiver.ccipReceive, (messageOf(messageId)));
            (success, returnData) = _callWithExactGas(inbound.receiver, payload, gasLimit);
        } else {
            // A receiver with no code, or that isn't a CCIP receiver, only gets tokens, of which the
            // mock carries none.
            success = true;
        }
        inbound.state = success ? State.SUCCESS : State.FAILURE;
        emit ExecutionStateChanged(messageId, inbound.state, returnData);
    }

    /// @dev Whether an account has code, and says through ERC-165 that it's a CCIP receiver.
    function _isReceiver(address account) private view returns (bool) {
        if (account.code.length == 0) return false;
        try IERC165(account).supportsInterface{gas: 30_000}(type(IAny2EVMMessageReceiver).interfaceId) returns (
            bool supported
        ) {
            return supported;
        } catch {
            return false;
        }
    }

    /// @dev Calls the receiver with exactly gasLimit gas, or reverts if the transaction can't give
    /// it that much, as CCIP's CallWithExactGas does. Up to 4 KiB of what it returns is kept.
    function _callWithExactGas(address target, bytes memory payload, uint256 gasLimit)
        private
        returns (bool success, bytes memory returnData)
    {
        uint256 needed = gasLimit + gasLimit / 63 + _GAS_FOR_CALL_EXACT_CHECK;
        if (gasleft() < needed) revert NotEnoughGasForCall(gasLimit, gasleft());
        uint256 size;
        returnData = new bytes(4096);
        assembly ("memory-safe") {
            success := call(gasLimit, target, 0, add(payload, 0x20), mload(payload), 0, 0)
            size := returndatasize()
            if gt(size, 4096) { size := 4096 }
            returndatacopy(add(returnData, 0x20), 0, size)
            mstore(returnData, size)
        }
    }
}
