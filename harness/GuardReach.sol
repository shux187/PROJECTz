// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {GuardHarness} from "./GuardProperties.sol";

/// A canary for the fuzzers: one function for each of the guard's eleven verdicts, asserting it's
/// never given, on the same realistic answers the fuzz property uses. Each assertion must fail: a
/// fuzzer that can't break one never reaches that verdict, and its passing run would prove little.
/// scripts/properties.sh runs it with Echidna, and fails unless all eleven are broken.
contract GuardReach is GuardHarness {
    function statusOf(
        uint80 roundId,
        uint256 rawAnswer,
        uint16 updatedAgo,
        uint8 decimals,
        uint16 sequencerUpAgo,
        uint8 mode
    ) internal returns (uint256 status) {
        setFeeds(nearNow(roundId, rawAnswer, updatedAgo, decimals, sequencerUpAgo, mode));
        (bool ok, bytes memory out) = guard.staticcall(abi.encodeWithSignature("check()"));
        require(ok && out.length == 64);
        (, status) = abi.decode(out, (uint256, uint256));
    }

    function reach_0_ok(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != OK);
    }

    function reach_1_feedFailed(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != FEED_FAILED);
    }

    function reach_2_decimalsFailed(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != DECIMALS_FAILED);
    }

    function reach_3_unfinished(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != UNFINISHED);
    }

    function reach_4_notPositive(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != NOT_POSITIVE);
    }

    function reach_5_fromTheFuture(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != FROM_THE_FUTURE);
    }

    function reach_6_stale(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != STALE);
    }

    function reach_7_outOfBounds(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != OUT_OF_BOUNDS);
    }

    function reach_8_sequencerFailed(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != SEQUENCER_FAILED);
    }

    function reach_9_sequencerDown(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != SEQUENCER_DOWN);
    }

    function reach_10_gracePeriod(uint80 a, uint256 b, uint16 c, uint8 d, uint16 e, uint8 f) external {
        assert(statusOf(a, b, c, d, e, f) != GRACE_PERIOD);
    }
}
