// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IRandomness} from "./IRandomness.sol";

/// @title MockCoordinator
/// @notice A VRF v2.5 coordinator for tests, which answers when it's told to, with the word it's
/// given, as Chainlink's coordinator answers with a word it has proved. It keeps each request as it
/// was made, so tests can check what the raffle asked for. Only for tests: anyone can answer.
contract MockCoordinator is IRandomness {
    /// @notice The consumer that made each request, and what it asked for.
    struct Request {
        address consumer;
        bytes32 keyHash;
        uint256 subId;
        uint16 requestConfirmations;
        uint32 callbackGasLimit;
        uint32 numWords;
        bytes extraArgs;
    }

    error UnknownRequest(uint256 requestId);

    event RandomWordsRequested(uint256 indexed requestId, address indexed consumer);
    event RandomWordsFulfilled(uint256 indexed requestId, bool success);

    /// @notice The last request's identifier. They start at 1, as a real coordinator's are never 0.
    uint256 public lastRequestId;
    mapping(uint256 requestId => Request) public requests;

    function requestRandomWords(RandomWordsRequest calldata req) external returns (uint256 requestId) {
        requestId = ++lastRequestId;
        requests[requestId] = Request({
            consumer: msg.sender,
            keyHash: req.keyHash,
            subId: req.subId,
            requestConfirmations: req.requestConfirmations,
            callbackGasLimit: req.callbackGasLimit,
            numWords: req.numWords,
            extraArgs: req.extraArgs
        });
        emit RandomWordsRequested(requestId, msg.sender);
    }

    /// @notice Answers a request with one chosen word, giving the consumer the gas it asked for, as
    /// the coordinator does. Like the coordinator, it doesn't revert if the consumer's callback does.
    function fulfill(uint256 requestId, uint256 word) external returns (bool success) {
        uint256[] memory words = new uint256[](1);
        words[0] = word;
        return fulfillWords(requestId, words);
    }

    /// @notice Answers a request with the words given, which may be more or fewer than asked for.
    function fulfillWords(uint256 requestId, uint256[] memory words) public returns (bool success) {
        Request storage r = requests[requestId];
        if (r.consumer == address(0)) revert UnknownRequest(requestId);
        bytes memory call = abi.encodeWithSignature("rawFulfillRandomWords(uint256,uint256[])", requestId, words);
        (success,) = r.consumer.call{gas: r.callbackGasLimit}(call);
        emit RandomWordsFulfilled(requestId, success);
    }
}
