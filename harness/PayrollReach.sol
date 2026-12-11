// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {PayrollFuzz} from "./PayrollFuzz.sol";

/// A canary for the fuzzers: one function for each of eleven things the stateful run must reach,
/// asserting it never has. Each assertion must fail: a fuzzer that can't break one never reached
/// that state, and its passing run would prove little. scripts/properties.sh runs it with Echidna,
/// and fails unless all eleven are broken.
contract PayrollReach is PayrollFuzz {
    function reach_0_startedLater() external view {
        assert(!startedLater);
    }

    function reach_1_paidAWorker() external view {
        assert(!paidAWorker);
    }

    function reach_2_heldBackByACliff() external view {
        assert(!heldBackByACliff);
    }

    function reach_3_ranDry() external view {
        assert(!ranDry);
    }

    function reach_4_toppedUpADryStream() external view {
        assert(!toppedUpADryStream);
    }

    function reach_5_batchedThree() external view {
        assert(!batchedThree);
    }

    function reach_6_cancelledMidStream() external view {
        assert(!cancelledMidStream);
    }

    function reach_7_refusedACancelledStream() external view {
        assert(!refusedACancelledStream);
    }

    function reach_8_refusedTooMuch() external view {
        assert(!refusedTooMuch);
    }

    function reach_9_refusedABatch() external view {
        assert(!refusedABatch);
    }

    function reach_10_refusedTheWrongPerson() external view {
        assert(!refusedTheWrongPerson);
    }
}
