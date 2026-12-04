// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title IRandomness
/// @notice What the raffle asks of a randomness coordinator: Chainlink VRF v2.5's request for
/// random words, with the same ABI as its coordinator's, so a deployment names the real one. The
/// coordinator answers later, in a transaction of its own, by calling the consumer's
/// `rawFulfillRandomWords(uint256 requestId, uint256[] randomWords)`.
interface IRandomness {
    /// @notice A request, as VRF v2.5's coordinator takes it.
    /// @param keyHash The gas lane, which sets the most gas price the coordinator will pay.
    /// @param subId The subscription that pays for the request.
    /// @param requestConfirmations How many blocks the coordinator waits before answering.
    /// @param callbackGasLimit The most gas the answer's call may use.
    /// @param numWords How many random words to answer with.
    /// @param extraArgs VRF's extra arguments: a tag and whether to pay in the native token.
    struct RandomWordsRequest {
        bytes32 keyHash;
        uint256 subId;
        uint16 requestConfirmations;
        uint32 callbackGasLimit;
        uint32 numWords;
        bytes extraArgs;
    }

    /// @notice Asks for random words.
    /// @return requestId The request's identifier, which the answer names.
    function requestRandomWords(RandomWordsRequest calldata req) external returns (uint256 requestId);
}
